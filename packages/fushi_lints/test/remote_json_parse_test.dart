import 'package:fushi_lints/src/rules/remote_json_parse.dart';

import 'rule_test_base.dart';

/// 引擎侧形状边界与资产层（结构与 `packages/fushi_engine/lib/sync/` 的真实文件一致）。
const String _remoteJson = '''
T parseRemoteJson<T>(String context, Object? document, T Function(Object? json) parse) =>
    parse(document);

const RemoteJsonParser remoteJsonParser = RemoteJsonParser._();

final class RemoteJsonParser {
  const RemoteJsonParser._();
}
''';

const String _assetStore = '''
import 'remote_json.dart';

abstract class SyncAssetStore {
  Future<Object?> getJsonAsset(String assetId);
}

extension SyncAssetJson on SyncAssetStore {
  Future<T?> readJsonAsset<T extends Object>(
    String assetId,
    T Function(Object? json) parse,
  ) async {
    final Object? document = await getJsonAsset(assetId);
    if (document == null) return null;
    return parseRemoteJson(assetId, document, parse);
  }
}
''';

const String _imports = '''
import 'package:fushi_engine/sync/remote_json.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart';

class Foo {
  Foo(this.n);
  final int n;
  static Foo fromJson(Object? json) => Foo((json as Map)['n'] as int);
}

// 两个 import 在每条用例里都用得上（否则 unused_import 混进期望）。
final Object keepParse = parseRemoteJson;
SyncAssetStore? keepStore;
''';

/// 应用包里的普通消费方文件。
const String _consumer = 'lib/src/sync/consumer.dart';

void main() {
  defineRuleTests<RemoteJsonParseTest>(RemoteJsonParseTest.new, <
    String,
    RuleCase<RemoteJsonParseTest>
  >{
    'readJsonAsset_typedParse_clean': (RemoteJsonParseTest t) async {
      final String path = t.writePackageFile(_consumer, '''
$_imports
/// 走 [SyncAssetJson.readJsonAsset]，不直接调 [SyncAssetStore.getJsonAsset]。
Future<Foo?> read(SyncAssetStore store) =>
    store.readJsonAsset('a', Foo.fromJson);
''');
      await t.assertNoDiagnosticsInFile(path);
    },
    'rawGetJsonAsset_inConsumer_reported': (RemoteJsonParseTest t) async {
      const String src =
          '''
$_imports
Future<int> read(SyncAssetStore store) async {
  final Object? json = await store.getJsonAsset('a');
  return (json as Map)['n'] as int;
}
''';
      final String path = t.writePackageFile(_consumer, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, "store.getJsonAsset('a')"),
      ]);
    },
    // 数据流：原语结果只隔着 await 直接交给 parseRemoteJson 的文档实参，不拦。
    'rawHandedStraightToParse_clean': (RemoteJsonParseTest t) async {
      final String path = t.writePackageFile(_consumer, '''
$_imports
Future<Foo> read(SyncAssetStore store) async =>
    parseRemoteJson('a', await store.getJsonAsset('a'), Foo.fromJson);
''');
      await t.assertNoDiagnosticsInFile(path);
    },
    // 先落进局部变量再交给 parse 也不行：中间什么都能做。
    'rawViaLocalThenParse_reported': (RemoteJsonParseTest t) async {
      const String src =
          '''
$_imports
Future<Foo> read(SyncAssetStore store) async {
  final Object? json = await store.getJsonAsset('a');
  return parseRemoteJson('a', json, Foo.fromJson);
}
''';
      final String path = t.writePackageFile(_consumer, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, "store.getJsonAsset('a')"),
      ]);
    },
    // 恒等回调把文档原样带出边界：按推断出的 T 认（Object、Map<dynamic, dynamic>、
    // 含原始 JSON 的记录）。
    'identityParse_rawResult_reported': (RemoteJsonParseTest t) async {
      const String src =
          '''
$_imports
Future<void> read(SyncAssetStore store) async {
  await store.readJsonAsset('a', (Object? j) => j!);
  await store.readJsonAsset('b', (Object? j) => j as Map);
  await store.readJsonAsset('c', (Object? j) => (n: 1, raw: j));
  parseRemoteJson('d', null, (Object? j) => j);
}
''';
      final String path = t.writePackageFile(_consumer, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, "store.readJsonAsset('a', (Object? j) => j!)"),
        t.lintAt(src, "store.readJsonAsset('b', (Object? j) => j as Map)"),
        t.lintAt(
          src,
          "store.readJsonAsset('c', (Object? j) => (n: 1, raw: j))",
        ),
        t.lintAt(src, "parseRemoteJson('d', null, (Object? j) => j)"),
      ]);
    },
    // wave1e 复审 high：漫画覆写 sidecar 的旧结果形状（记录里带原始 JSON Map）红；
    // 定型成 JSON 对象文本后不红。顶层解析函数拆下来交给 readJsonAsset。
    'mangaSidecarShape_oldRed_newClean': (RemoteJsonParseTest t) async {
      const String src =
          '''
$_imports
({Map<String, Object?> overrides, int updatedAt, bool deleted}) parseOld(
  Object? json,
) => (overrides: <String, Object?>{}, updatedAt: 1, deleted: false);

({String overridesJson, int updatedAt, bool deleted}) parseNew(Object? json) =>
    (overridesJson: '{}', updatedAt: 1, deleted: false);

Future<void> read(SyncAssetStore store) async {
  await store.readJsonAsset('a', parseOld);
  await store.readJsonAsset('b', parseNew);
}
''';
      final String path = t.writePackageFile(_consumer, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, "store.readJsonAsset('a', parseOld)"),
      ]);
    },
    // wave1e 复审 low：延迟求值的结果把取值推迟到边界外——惰性 Iterable、thunk；
    // 自拟同类：记录里的惰性字段（whereType）、Future。
    'deferredResults_reported': (RemoteJsonParseTest t) async {
      const String src =
          '''
$_imports
Future<void> read(SyncAssetStore store) async {
  await store.readJsonAsset(
    'a',
    (Object? j) => (j as List).map((Object? e) => (e as Map)['n'] as int),
  );
  await store.readJsonAsset('b', (Object? j) => () => (j as Map)['n'] as int);
  await store.readJsonAsset(
    'c',
    (Object? j) => (n: 1, later: (j as List).whereType<int>()),
  );
  await store.readJsonAsset(
    'd',
    (Object? j) => Future<int>.value((j as Map)['n'] as int),
  );
}
''';
      final String path = t.writePackageFile(_consumer, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintCall(src, "store.readJsonAsset(\n    'a',"),
        t.lintCall(src, "store.readJsonAsset('b',"),
        t.lintCall(src, "store.readJsonAsset(\n    'c',"),
        t.lintCall(src, "store.readJsonAsset(\n    'd',"),
      ]);
    },
    // 类型视图（cast / castFrom）的静态类型是急切集合，取值却在边界外：沿局部数据流
    // 认——直接返回、经局部变量返回、记录字段里、本库函数拆下来交进去。
    'castViews_viaLocalDataFlow_reported': (RemoteJsonParseTest t) async {
      const String src =
          '''
$_imports
({Set<int> ids}) _parseIds(Object? j) => (ids: Set.castFrom<Object?, int>(j as Set));

Future<void> read(SyncAssetStore store) async {
  await store.readJsonAsset('a', (Object? j) => (j as Map).cast<String, int>());
  await store.readJsonAsset('b', (Object? j) {
    Map<String, int> m = <String, int>{};
    if (j is Map) m = j.cast<String, int>();
    return m;
  });
  await store.readJsonAsset('c', _parseIds);
  final Set<int> Function(Object?) parse = (Object? j) => (j as Set).cast<int>();
  await store.readJsonAsset('d', parse);
}
''';
      final String path = t.writePackageFile(_consumer, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintCall(src, "store.readJsonAsset('a',"),
        t.lintCall(src, "store.readJsonAsset('b',"),
        t.lintAt(src, "store.readJsonAsset('c', _parseIds)"),
        t.lintAt(src, "store.readJsonAsset('d', parse)"),
      ]);
    },
    // wave1f 复审变异（判据二按数据流）：模型类持有收窄视图；直接调用（不是拆下来）
    // 本库 helper 返回视图再放进记录。
    'castView_heldByModelOrReturnedByHelper_reported':
        (RemoteJsonParseTest t) async {
          const String src =
              '''
$_imports
class Ids {
  Ids(this.ids);
  final Map<String, int> ids;
}

Map<String, int> _ids(Object? j) => (j as Map).cast<String, int>();

Future<void> read(SyncAssetStore store) async {
  await store.readJsonAsset('a', (Object? j) => Ids((j as Map).cast<String, int>()));
  await store.readJsonAsset('b', (Object? j) => (ids: _ids(j), n: 1));
}
''';
          final String path = t.writePackageFile(_consumer, src);
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintCall(src, "store.readJsonAsset('a',"),
            t.lintCall(src, "store.readJsonAsset('b',"),
          ]);
        },
    // 自拟同类：闭包捕获视图后进模型、视图塞进局部列表再返回、经本库 helper 形参进
    // 模型、惰性 map 进模型字段、MapEntry 留住视图后经 Map.fromEntries 带出、记录字段
    // 取出来再进模型、for-in 从装着视图的列表里取出来返回、异步 helper 的 Future 被丢弃。
    'lazyValues_escapeAlongDataFlow_reported': (RemoteJsonParseTest t) async {
      const String src =
          '''
$_imports
class Lazy {
  Lazy(this.read);
  final int Function() read;
}

class Ids {
  Ids(this.ids);
  final Map<String, int> ids;
}

class Tags {
  Tags(this.tags);
  final Iterable<String> tags;
}

Ids _wrap(Map<String, int> m) => Ids(m);

({Map<String, int> m}) _rec(Object? j) => (m: (j as Map).cast<String, int>());

Future<void> _later(Object? j) async {}

Future<void> read(SyncAssetStore store) async {
  await store.readJsonAsset('c', (Object? j) {
    final Set<int> xs = (j as Set).cast<int>();
    return Lazy(() => xs.first);
  });
  await store.readJsonAsset('d', (Object? j) {
    final List<Set<int>> out = <Set<int>>[];
    out.add((j as Set).cast<int>());
    return out;
  });
  await store.readJsonAsset('e', (Object? j) => _wrap((j as Map).cast<String, int>()));
  await store.readJsonAsset(
    'f',
    (Object? j) => Tags((j as List).map((Object? e) => e as String)),
  );
  await store.readJsonAsset(
    'g',
    (Object? j) => Map<String, Set<int>>.fromEntries(<MapEntry<String, Set<int>>>[
      MapEntry<String, Set<int>>('k', (j as Set).cast<int>()),
    ]),
  );
  await store.readJsonAsset('h', (Object? j) {
    final ({Map<String, int> m}) r = _rec(j);
    return Ids(r.m);
  });
  await store.readJsonAsset('i', (Object? j) {
    for (final Set<int> xs in <Set<int>>[(j as Set).cast<int>()]) {
      return xs;
    }
    return <int>{};
  });
  await store.readJsonAsset('k', (Object? j) {
    _later(j);
    return 1;
  });
}
''';
      final String path = t.writePackageFile(_consumer, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintCall(src, "store.readJsonAsset('c',"),
        t.lintCall(src, "store.readJsonAsset('d',"),
        t.lintCall(src, "store.readJsonAsset('e',"),
        t.lintCall(src, "store.readJsonAsset(\n    'f',"),
        t.lintCall(src, "store.readJsonAsset(\n    'g',"),
        t.lintCall(src, "store.readJsonAsset('h',"),
        t.lintCall(src, "store.readJsonAsset('i',"),
        t.lintCall(src, "store.readJsonAsset('k',"),
      ]);
    },
    // 反向：当场消费的不拦——拷贝后进模型、局部视图当场迭代、交给本库 helper 当场
    // 折叠、惰性链当场 toList、本库 helper 返回的惰性 Iterable 在调用处 toList。（非收窄
    // cast 进模型字段 `Map<String, Object?>` 是原始 JSON 进模型，wave1h 起红，见
    // rawJson_heldByModel_reported。）
    'lazyValues_consumedInPlace_clean': (RemoteJsonParseTest t) async {
      final String path = t.writePackageFile(_consumer, '''
$_imports
class Ids {
  Ids(this.ids);
  final List<int> ids;
}

int _sum(Set<int> xs) => xs.length;

Iterable<int> _ints(List<Object?> l) => l.map((Object? e) => e as int);

Future<void> read(SyncAssetStore store) async {
  await store.readJsonAsset('a', (Object? j) {
    final List<int> xs = List<int>.of((j as Set).cast<int>());
    return Ids(xs);
  });
  await store.readJsonAsset('c', (Object? j) {
    final Map<String, int> m = (j as Map).cast<String, int>();
    int sum = 0;
    for (final int v in m.values) {
      sum += v;
    }
    return sum;
  });
  await store.readJsonAsset('d', (Object? j) => _sum((j as Set).cast<int>()));
  await store.readJsonAsset(
    'e',
    (Object? j) => (j as List).map((Object? e) => e as int).toList(),
  );
  await store.readJsonAsset('f', (Object? j) => _ints(j as List).toList());
}
''');
      await t.assertNoDiagnosticsInFile(path);
    },
    // wave1g 复审变异（区域纳入构造函数）：factory 拆下来当回调；闭包里调 factory、
    // 工厂体里收窄视图进模型；初始化列表把视图存进字段。自拟同类：`this(...)` 重定向
    // 生成构造、重定向 factory（`= R._`）转给字段形参、`super.x` 形参转给父类字段
    // 形参、构造体里把形参赋给字段。
    'constructorScopes_reported': (RemoteJsonParseTest t) async {
      const String src =
          '''
$_imports
class Ids {
  Ids(this.ids);
  factory Ids.fromJson(Object? j) => Ids((j as Map).cast<String, int>());
  final Map<String, int> ids;
}

class Box {
  Box(this.ids);
  factory Box.fromJson(Map<String, Object?> m) =>
      Box((m['ids']! as Set<Object?>).cast<int>());
  final Set<int> ids;
}

class Pair {
  Pair.fromJson(Object? j) : ids = (j as Set).cast<int>();
  final Set<int> ids;
}

class Redirect {
  Redirect(this.ids);
  Redirect.fromJson(Object? j) : this((j as Set).cast<int>());
  final Set<int> ids;
}

class R {
  R._(this.s);
  factory R.of(Set<int> s) = R._;
  final Set<int> s;
}

class Base {
  Base(this.ids);
  final Set<int> ids;
}

class Child extends Base {
  Child(super.ids);
}

class Late {
  Late(Set<int> s) {
    ids = s;
  }
  late final Set<int> ids;
}

Future<void> read(SyncAssetStore store) async {
  await store.readJsonAsset('a', Ids.fromJson);
  await store.readJsonAsset('b', (Object? j) => Box.fromJson(j! as Map<String, Object?>));
  await store.readJsonAsset('c', Pair.fromJson);
  await store.readJsonAsset('d', (Object? j) => Redirect.fromJson(j));
  await store.readJsonAsset('e', (Object? j) => R.of((j as Set).cast<int>()));
  await store.readJsonAsset('f', (Object? j) => Child((j as Set).cast<int>()));
  await store.readJsonAsset('g', (Object? j) => Late((j as Set).cast<int>()));
}
''';
      final String path = t.writePackageFile(_consumer, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintCall(src, "store.readJsonAsset('a',"),
        t.lintCall(src, "store.readJsonAsset('b',"),
        t.lintCall(src, "store.readJsonAsset('c',"),
        t.lintCall(src, "store.readJsonAsset('d',"),
        t.lintCall(src, "store.readJsonAsset('e',"),
        t.lintCall(src, "store.readJsonAsset('f',"),
        t.lintCall(src, "store.readJsonAsset('g',"),
      ]);
    },
    // 反向：构造里当场消费的不拦——工厂体里 List.of 拷贝、初始化列表里拷贝、本库构造
    // 的形参只在初始化列表里折叠成长度。
    'constructorScopes_consumedInPlace_clean': (RemoteJsonParseTest t) async {
      final String path = t.writePackageFile(_consumer, '''
$_imports
class Ok {
  Ok(this.ids);
  factory Ok.fromJson(Object? j) => Ok(List<int>.of((j as Set).cast<int>()));
  final List<int> ids;
}

class Copy {
  Copy.fromJson(Object? j) : ids = List<int>.of((j as Set).cast<int>());
  final List<int> ids;
}

class Count {
  Count(Set<int> s) : n = s.length;
  final int n;
}

Future<void> read(SyncAssetStore store) async {
  await store.readJsonAsset('a', Ok.fromJson);
  await store.readJsonAsset('b', Copy.fromJson);
  await store.readJsonAsset('c', (Object? j) => Count((j as Set).cast<int>()));
}
''');
      await t.assertNoDiagnosticsInFile(path);
    },
    // wave1g 复审变异（接收者留住按声明签名）：视图 add 进 List<Object?> 后进模型。
    // 自拟同类：装着视图的映射 addAll 进 Map<String, Object?>、cascade `..add`、
    // List<Object?>.of 拷贝装着视图的列表（元素被结果留住）、从装着视图的异构列表
    // toList 后进模型。
    'heterogeneousContainers_retain_reported': (RemoteJsonParseTest t) async {
      const String src =
          '''
$_imports
class Bag {
  Bag(this.parts);
  final List<Object?> parts;
}

class Extras {
  Extras(this.map);
  final Map<String, Object?> map;
}

Future<void> read(SyncAssetStore store) async {
  await store.readJsonAsset('a', (Object? j) {
    final List<Object?> parts = <Object?>[];
    parts.add((j as Set).cast<int>());
    return Bag(parts);
  });
  await store.readJsonAsset('b', (Object? j) {
    final Map<String, Object?> extras = <String, Object?>{};
    extras.addAll(<String, Object?>{'k': (j as Set).cast<int>()});
    return Extras(extras);
  });
  await store.readJsonAsset('c', (Object? j) {
    final List<Object?> parts = <Object?>[]..add((j as Set).cast<int>());
    return Bag(parts);
  });
  await store.readJsonAsset(
    'd',
    (Object? j) => Bag(List<Object?>.of(<Object?>[(j as Set).cast<int>()])),
  );
  await store.readJsonAsset('e', (Object? j) {
    final List<Object?> parts = <Object?>[(j as Set).cast<int>()];
    return Bag(parts.toList());
  });
}
''';
      final String path = t.writePackageFile(_consumer, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintCall(src, "store.readJsonAsset('a',"),
        t.lintCall(src, "store.readJsonAsset('b',"),
        t.lintCall(src, "store.readJsonAsset('c',"),
        t.lintCall(src, "store.readJsonAsset(\n    'd',"),
        t.lintCall(src, "store.readJsonAsset('e',"),
      ]);
    },
    // 反向：签名上不留住实参的不拦——`contains(Object?)`；视图本身 addAll 进异构
    // 列表是当场遍历拷贝。
    'heterogeneousContainers_notRetained_clean': (RemoteJsonParseTest t) async {
      final String path = t.writePackageFile(_consumer, '''
$_imports
class Bag {
  Bag(this.parts);
  final List<Object?> parts;
}

Future<void> read(SyncAssetStore store) async {
  await store.readJsonAsset('a', (Object? j) {
    final Set<Object?> seen = <Object?>{1};
    final bool hit = seen.contains((j as Set).cast<int>());
    return Bag(<Object?>[...seen, hit]);
  });
  await store.readJsonAsset('b', (Object? j) {
    final List<Object?> parts = <Object?>[];
    parts.addAll((j as Set).cast<int>());
    return Bag(parts);
  });
}
''');
      await t.assertNoDiagnosticsInFile(path);
    },
    // wave1h 复审 medium（原始 JSON 进模型类字段）：probeA——包一层 json map 的模型；
    // 非收窄 cast（取值不失败、但仍是原始 JSON）进模型。自拟同类：子对象进 `Object?`
    // 字段、for-in 取出的元素 add 进 `List<Object?>` 后进模型、初始化列表存子 map、
    // 模式变量（无类型）进模型、`forEach` 回调形参 add 后进模型、别的库的模型类构造
    // （体不可见、字段装得下原始 JSON）、点简写构造 `.new(...)`、局部 helper 原样返回
    // 子对象再进模型、体不可见的实例方法（接收者可能留住）。
    'rawJson_heldByModel_reported': (RemoteJsonParseTest t) async {
      t.writePackageFile('lib/src/sync/doc_model.dart', '''
class Doc {
  Doc(this.m);
  final Map<String, Object?> m;
}

abstract class RawSink {
  void put(Object? json);
}

RawSink makeSink() => throw 0;
''');
      const String src =
          '''
import 'doc_model.dart';
$_imports
class Manifest {
  Manifest(this.raw);
  final Map<String, Object?> raw;
  int get version => raw['v']! as int;
}

class Raw {
  Raw(this.map);
  final Map<String, Object?> map;
}

class Wrap {
  Wrap(this.inner);
  final Object? inner;
}

class Bag {
  Bag(this.parts);
  final List<Object?> parts;
}

class Meta {
  Meta.fromJson(Map<String, Object?> m)
    : extra = m['extra']! as Map<String, Object?>;
  final Map<String, Object?> extra;
}

Object? _pick(Map<String, Object?> m) => m['inner'];

Future<void> read(SyncAssetStore store) async {
  await store.readJsonAsset('a', (Object? j) => Manifest(j! as Map<String, Object?>));
  await store.readJsonAsset('b', (Object? j) => Raw((j as Map).cast<String, Object?>()));
  await store.readJsonAsset('c', (Object? j) => Wrap((j as Map)['inner']));
  await store.readJsonAsset('d', (Object? j) {
    final List<Object?> parts = <Object?>[];
    for (final Object? e in j! as List<Object?>) {
      parts.add(e);
    }
    return Bag(parts);
  });
  await store.readJsonAsset('e', (Object? j) => Meta.fromJson(j! as Map<String, Object?>));
  await store.readJsonAsset('f', (Object? j) {
    if (j case {'inner': final inner}) return Wrap(inner);
    throw 0; // 测试 SDK 的 FormatException 没有 const 构造。
  });
  await store.readJsonAsset('g', (Object? j) {
    final List<Object?> parts = <Object?>[];
    (j! as Map<String, Object?>).forEach((String k, Object? v) => parts.add(v));
    return Bag(parts);
  });
  await store.readJsonAsset('h', (Object? j) => Doc(j! as Map<String, Object?>));
  await store.readJsonAsset('i', (Object? j) {
    final Manifest m = .new(j! as Map<String, Object?>);
    return m;
  });
  await store.readJsonAsset('k', (Object? j) => Wrap(_pick(j! as Map<String, Object?>)));
  await store.readJsonAsset('l', (Object? j) {
    makeSink().put(j);
    return 1;
  });
}
''';
      final String path = t.writePackageFile(_consumer, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintCall(src, "store.readJsonAsset('a',"),
        t.lintCall(src, "store.readJsonAsset('b',"),
        t.lintCall(src, "store.readJsonAsset('c',"),
        t.lintCall(src, "store.readJsonAsset('d',"),
        t.lintCall(src, "store.readJsonAsset('e',"),
        t.lintCall(src, "store.readJsonAsset('f',"),
        t.lintCall(src, "store.readJsonAsset('g',"),
        t.lintCall(src, "store.readJsonAsset('h',"),
        t.lintCall(src, "store.readJsonAsset('i',"),
        t.lintCall(src, "store.readJsonAsset('k',"),
        t.lintCall(src, "store.readJsonAsset('l',"),
      ]);
    },
    // 反向：逐字段定型后进模型不拦——`as` 成 int / String、`dynamic` 隐式向下转型到
    // 形参类型、带类型的模式变量、非收窄 cast 后逐字段取值、本库 helper 把字段定型后
    // 交出、`forEach` 回调里判型后累加、`jsonEncode` 成文本（按签名消费）、别的库标了
    // `@remoteJsonParser` 的解析函数（在它自己的库里查过）。
    'rawJson_typedFieldByField_clean': (RemoteJsonParseTest t) async {
      final String model = t.writePackageFile(
        'lib/src/sync/typed_model.dart',
        '''
import 'package:fushi_engine/sync/remote_json.dart';

class Typed {
  Typed(this.n);
  @remoteJsonParser
  factory Typed.fromJson(Map<String, Object?> m) => Typed(m['n']! as int);
  final int n;
}
''',
      );
      final String path = t.writePackageFile(_consumer, '''
import 'dart:convert';

import 'typed_model.dart';
$_imports
class Entry {
  Entry(this.name, this.size);
  final String name;
  final int size;
}

class Text {
  Text(this.text);
  final String text;
}

int _n(Map<String, Object?> m) => m['n']! as int;

Future<void> read(SyncAssetStore store) async {
  await store.readJsonAsset('a', (Object? j) {
    final Map<String, Object?> m = j! as Map<String, Object?>;
    return Entry(m['name']! as String, m['size']! as int);
  });
  await store.readJsonAsset('b', (Object? j) {
    final Map<String, dynamic> m = j! as Map<String, dynamic>;
    return Entry(m['name'], m['size']);
  });
  await store.readJsonAsset('c', (Object? j) {
    if (j case {'name': final String name, 'size': final int size}) {
      return Entry(name, size);
    }
    throw 0; // 测试 SDK 的 FormatException 没有 const 构造。
  });
  await store.readJsonAsset('d', (Object? j) {
    final Map<String, Object?> m = (j as Map).cast<String, Object?>();
    return Entry(m['name']! as String, _n(m));
  });
  await store.readJsonAsset('e', (Object? j) {
    int sum = 0;
    (j! as Map<String, Object?>).forEach((String k, Object? v) {
      if (v is int) sum += v;
    });
    return Entry('sum', sum);
  });
  await store.readJsonAsset('f', (Object? j) => Text(jsonEncode(j)));
  await store.readJsonAsset('g', (Object? j) => Typed.fromJson(j! as Map<String, Object?>));
}
''');
      await t.assertNoDiagnosticsInFile(path);
      await t.assertNoDiagnosticsInFile(model);
    },
    // wave1h 复审 low（体不可见的被调方）：probeG——抽象方法的空体不是「当场消费」。
    // 自拟同类：`external` 函数；具体实例方法被本库子类覆写、覆写把视图存进字段
    // （按静态目标与覆写的并集追）；点简写调 factory，工厂体里视图进模型。
    'invisibleOrOverriddenCallees_reported': (RemoteJsonParseTest t) async {
      const String src =
          '''
$_imports
abstract class IdSink {
  void put(Set<int> s);
  List<int> done();
}

IdSink make() => throw 0;

class Built {
  Built(this.ids);
  final List<int> ids;
}

external void stash(Set<int> s);

class Sink {
  void put(Set<int> s) {}
}

class Keeper extends Sink {
  Set<int>? kept;
  @override
  void put(Set<int> s) {
    kept = s;
  }
}

class Ids {
  Ids(this.ids);
  factory Ids.fromJson(Object? j) => Ids((j as Map).cast<String, int>());
  final Map<String, int> ids;
}

Future<void> read(SyncAssetStore store) async {
  await store.readJsonAsset('a', (Object? j) {
    final IdSink sink = make();
    sink.put((j as Set).cast<int>());
    return Built(sink.done());
  });
  await store.readJsonAsset('b', (Object? j) {
    stash((j as Set).cast<int>());
    return 1;
  });
  await store.readJsonAsset('c', (Object? j) {
    final Sink sink = Sink();
    sink.put((j as Set).cast<int>());
    return 1;
  });
  await store.readJsonAsset('d', (Object? j) {
    final Ids ids = .fromJson(j);
    return ids;
  });
}
''';
      final String path = t.writePackageFile(_consumer, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintCall(src, "store.readJsonAsset('a',"),
        t.lintCall(src, "store.readJsonAsset('b',"),
        t.lintCall(src, "store.readJsonAsset('c',"),
        t.lintCall(src, "store.readJsonAsset('d',"),
      ]);
    },
    // 转发解析回调的本库包装（派生取值入口）：它的调用处按取值入口查回调（恒等回调
    // 红），它里面把文档交给转发的回调、把回调转给取值入口都不算流出；派生入口里
    // 直接用原语照样红。派生入口的别的函数实参（返回 Future 的探针）不是解析回调，
    // 不按回调判（_putLive 的 read: 那类）。
    'forwardingWrapper_derivedFunnel': (RemoteJsonParseTest t) async {
      const String src =
          '''
import 'dart:convert';

$_imports
Future<T?> _readMirrored<T extends Object>(
  SyncAssetStore store,
  String? mirrored,
  T Function(Object? json) parse,
) async {
  if (mirrored != null) return parseRemoteJson('m', jsonDecode(mirrored), parse);
  String? text;
  final T? value = await store.readJsonAsset('a', (Object? json) {
    text = jsonEncode(json);
    return parse(json);
  });
  return text == null ? null : value;
}

Future<T?> _leaky<T extends Object>(
  SyncAssetStore store,
  T Function(Object? json) parse,
) async {
  final Object? raw = await store.getJsonAsset('b');
  return parseRemoteJson('b', raw, parse);
}

Future<T?> _withProbe<T extends Object>(
  SyncAssetStore store,
  Future<int> Function() probe,
  T Function(Object? json) parse,
) async {
  await probe();
  return store.readJsonAsset('p', parse);
}

Future<void> read(SyncAssetStore store) async {
  await _readMirrored(store, null, Foo.fromJson);
  await _readMirrored(store, null, (Object? j) => j!);
  await _leaky(store, Foo.fromJson);
  await _withProbe(store, () async => 1, Foo.fromJson);
  await _withProbe(store, () async => 1, (Object? j) => j!);
}
''';
      final String path = t.writePackageFile(_consumer, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, "store.getJsonAsset('b')"),
        t.lintAt(src, '_readMirrored(store, null, (Object? j) => j!)'),
        t.lintAt(src, '_withProbe(store, () async => 1, (Object? j) => j!)'),
      ]);
    },
    // wave1i 复审 medium（原始 JSON 的产出者含 dart:convert 新解出的值）：探针 (a)
    // `jsonDecode(jsonEncode(j))` 深拷贝、(b) 远端字段里套一层 JSON 文本，进模型的
    // `Map<String, Object?>` 字段。自拟同类：`json.decode`、`JsonDecoder().convert`、
    // 拆下来的解码器交给 `map` 后拷进 `List<Object?>`、存进局部变量后调用。
    'jsonDecodedRaw_heldByModel_reported': (RemoteJsonParseTest t) async {
      const String src =
          '''
import 'dart:convert';

$_imports
class Man {
  Man(this.m);
  final Map<String, Object?> m;
}

class Bag {
  Bag(this.parts);
  final List<Object?> parts;
}

Future<void> read(SyncAssetStore store) async {
  await store.readJsonAsset('a', (Object? j) => Man(jsonDecode(jsonEncode(j)) as Map<String, Object?>));
  await store.readJsonAsset('b', (Object? j) => Man(jsonDecode((j! as Map)['p'] as String) as Map<String, Object?>));
  await store.readJsonAsset('c', (Object? j) => Man(json.decode((j! as Map)['p'] as String) as Map<String, Object?>));
  await store.readJsonAsset('d', (Object? j) => Man(const JsonDecoder().convert((j! as Map)['p'] as String) as Map<String, Object?>));
  await store.readJsonAsset('e', (Object? j) {
    final List<String> texts = <String>[
      for (final Object? e in (j! as Map)['ps']! as List<Object?>) e! as String,
    ];
    return Bag(List<Object?>.of(texts.map(jsonDecode)));
  });
  await store.readJsonAsset('f', (Object? j) {
    final Object? Function(String) decode = jsonDecode;
    return Man(decode((j! as Map)['p'] as String) as Map<String, Object?>);
  });
}
''';
      final String path = t.writePackageFile(_consumer, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintCall(src, "store.readJsonAsset('a',"),
        t.lintCall(src, "store.readJsonAsset('b',"),
        t.lintCall(src, "store.readJsonAsset('c',"),
        t.lintCall(src, "store.readJsonAsset('d',"),
        t.lintCall(src, "store.readJsonAsset('e',"),
        t.lintCall(src, "store.readJsonAsset('f',"),
      ]);
    },
    // 反向：解出来当场逐字段定型的不拦；解出来再编码成文本（按签名消费）；集合 for
    // 逐元素定型。区域里与文档无关的 `<Object?>[...]` 字面量不是产出者（见
    // heterogeneousContainers_notRetained_clean）。
    'jsonDecodedRaw_typedInPlace_clean': (RemoteJsonParseTest t) async {
      final String path = t.writePackageFile(_consumer, '''
import 'dart:convert';

$_imports
class Entry {
  Entry(this.name, this.size);
  final String name;
  final int size;
}

Future<void> read(SyncAssetStore store) async {
  await store.readJsonAsset('a', (Object? j) {
    final Map<String, Object?> inner =
        jsonDecode((j! as Map)['p'] as String) as Map<String, Object?>;
    return Entry(inner['name']! as String, inner['size']! as int);
  });
  await store.readJsonAsset('b', (Object? j) => Entry(jsonEncode(jsonDecode(jsonEncode(j))), 1));
  await store.readJsonAsset('c', (Object? j) => <int>[
    for (final Object? e in jsonDecode((j! as Map)['p'] as String) as List<Object?>)
      e! as int,
  ]);
}
''');
      await t.assertNoDiagnosticsInFile(path);
    },
    // 生产误报（video_metadata_wire `.map(...).nonNulls.toList()`）：SDK 里声明在
    // `dart:core` 之外的扩展成员（`dart:collection` 的 `nonNulls`）按 SDK 成员签名
    // 判，不当「体不可见的别的库」——惰性视图上取 `nonNulls` 再 `toList()` 是当场
    // 消费；反向：`nonNulls` 的结果仍是惰性的，按自己的类型另判，进字段照红。
    // 同一处的第二个误报：`map(obj)` 交出的函数值（标了的 helper 拆下来、返回原始
    // JSON）——`map(T f(E e))` 的 `E` 只在函数形参里，是成员把元素交给函数，不是把
    // 函数存进接收者；函数的产出（`T`）随结果追：逐元素定型不红（c），原样进字段红（d）。
    'sdkExtension_onLazyView_judgedBySignature': (RemoteJsonParseTest t) async {
      t.writePackageFile('lib/src/sync/obj_model.dart', '''
import 'package:fushi_engine/sync/remote_json.dart';

@remoteJsonParser
Map<String, Object?>? obj(Object? value) =>
    value is Map<String, Object?> ? value : null;
''');
      const String src =
          '''
import 'obj_model.dart';
$_imports
class Maps {
  Maps(this.ms);
  final List<Map<String, Object?>> ms;
}

class Ids {
  Ids(this.ids);
  final List<int> ids;
}

class LazyIds {
  LazyIds(this.ids);
  final Iterable<int> ids;
}

int? _id(Object? e) => e is int ? e : null;

Future<void> read(SyncAssetStore store) async {
  await store.readJsonAsset('a', (Object? j) => Ids(
    (j! as List<Object?>).map(_id).nonNulls.toList(),
  ));
  await store.readJsonAsset('b', (Object? j) => LazyIds(
    (j! as List<Object?>).map(_id).nonNulls,
  ));
  await store.readJsonAsset('c', (Object? j) => Ids(
    (j! as List<Object?>)
        .map(obj)
        .nonNulls
        .map((Map<String, Object?> m) => m['n']! as int)
        .toList(),
  ));
  await store.readJsonAsset('d', (Object? j) => Maps(
    (j! as List<Object?>).map(obj).nonNulls.toList(),
  ));
}
''';
      final String path = t.writePackageFile(_consumer, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintCall(src, "store.readJsonAsset('b',"),
        t.lintCall(src, "store.readJsonAsset('d',"),
      ]);
    },
    // wave1i 复审 medium（别的库的解析回调体看不到）：探针 probeC——`Ids2.fromJson`
    // 在别的库、体里收窄视图进 `List<int>` 字段，拆下来当回调。按声明处判：没标
    // `@remoteJsonParser` 的别的库声明收到原始 JSON 在调用处红（拆下来、闭包里调用、
    // 实例字段里的函数值）；标了的在它自己的库里按解析回调查——违反在标记处红，
    // 干净的调用处放行（构造、扩展成员连同 `this`）；标了的 helper 校验后交回原始
    // JSON 不在声明处红，调用处把结果当原始 JSON 接着追（进模型红、逐字段定型不红）；
    // 标在抽象 / 可覆写实例成员上红。
    'crossLibraryParser_checkedAtDeclaration': (RemoteJsonParseTest t) async {
      const String model = '''
import 'package:fushi_engine/sync/remote_json.dart';

class Ids2 {
  Ids2(this.ids);
  factory Ids2.fromJson(Object? j) => Ids2((j! as Set).cast<int>());
  final Set<int> ids;
}

class Ids3 {
  Ids3(this.ids);
  @remoteJsonParser
  factory Ids3.fromJson(Object? j) => Ids3((j! as Set).cast<int>());
  final Set<int> ids;
}

class Ids4 {
  Ids4(this.ids);
  /// 文档注释里的 [j] 不是读：注释引用不流入任何东西。
  @remoteJsonParser
  factory Ids4.fromJson(Object? j) => Ids4(List<int>.of((j! as Set).cast<int>()));
  final List<int> ids;
}

class Raw2 {
  Raw2(this.m);
  final Map<String, Object?> m;
}

abstract class Codec4 {
  @remoteJsonParser
  Ids4 parse(Object? j);
}

class Holder {
  @remoteJsonParser
  Ids4 parse(Object? j) => Ids4.fromJson(j);
}

extension RawIds on Map<String, Object?> {
  @remoteJsonParser
  List<int> ids() => List<int>.of((this['ids']! as Set).cast<int>());

  @remoteJsonParser
  Raw2 keep() => Raw2(this);
}

@remoteJsonParser
Map<String, Object?> requireObject(Object? json) {
  if (json is! Map<String, Object?>) throw 0;
  return json;
}
''';
      final String modelPath = t.writePackageFile(
        'lib/src/sync/ids_model.dart',
        model,
      );
      const String src =
          '''
import 'ids_model.dart';
$_imports
class Reader {
  Reader(this.parse);
  final Ids4 Function(Object?) parse;

  Future<void> go(SyncAssetStore store) async {
    await store.readJsonAsset('f', parse);
  }
}

Future<void> read(SyncAssetStore store) async {
  await store.readJsonAsset('a', Ids2.fromJson);
  await store.readJsonAsset('b', (Object? j) => Ids2.fromJson(j));
  await store.readJsonAsset('c', Ids3.fromJson);
  await store.readJsonAsset('d', (Object? j) => Ids4.fromJson(j));
  await store.readJsonAsset('e', (Object? j) => (j! as Map<String, Object?>).ids());
  await store.readJsonAsset('g', (Object? j) => Raw2(requireObject(j)));
  await store.readJsonAsset('h', (Object? j) => Ids4(<int>[requireObject(j)['n']! as int]));
}
''';
      final String path = t.writePackageFile(_consumer, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, "store.readJsonAsset('f', parse)"),
        t.lintAt(src, "store.readJsonAsset('a', Ids2.fromJson)"),
        t.lintCall(src, "store.readJsonAsset('b',"),
        t.lintCall(src, "store.readJsonAsset('g',"),
      ]);
      await t.assertDiagnosticsInFile(modelPath, <ExpectedDiagnostic>[
        t.lintAt(model, '@remoteJsonParser'),
        t.lintAt(model, '@remoteJsonParser', occurrence: 2),
        t.lintAt(model, '@remoteJsonParser', occurrence: 3),
        t.lintAt(model, '@remoteJsonParser', occurrence: 5),
      ]);
    },
    // wave1i 复审 low（`[]=` 的键随接收者留住）：探针 probeA——原始 JSON 当键写进
    // `Map<Object?, int>` 后进模型。自拟同类：cascade `..[k] = v`、复合赋值 `??=`。
    'indexKey_retainedByReceiver_reported': (RemoteJsonParseTest t) async {
      const String src =
          '''
$_imports
class Seen {
  Seen(this.m);
  final Map<Object?, int> m;
}

Future<void> read(SyncAssetStore store) async {
  await store.readJsonAsset('a', (Object? j) {
    final Map<Object?, int> m = <Object?, int>{};
    m[(j! as Map)['id']] = 1;
    return Seen(m);
  });
  await store.readJsonAsset('b', (Object? j) => Seen(<Object?, int>{}..[(j! as Map)['id']] = 1));
  await store.readJsonAsset('c', (Object? j) {
    final Map<Object?, int> m = <Object?, int>{};
    m[(j! as Map)['id']] ??= 1;
    return Seen(m);
  });
}
''';
      final String path = t.writePackageFile(_consumer, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintCall(src, "store.readJsonAsset('a',"),
        t.lintCall(src, "store.readJsonAsset('b',"),
        t.lintCall(src, "store.readJsonAsset('c',"),
      ]);
    },
    // 反向：原始 JSON 当键读（`Map.[](Object? key)` 不留住）不拦。
    'indexKey_readOnly_clean': (RemoteJsonParseTest t) async {
      final String path = t.writePackageFile(_consumer, '''
$_imports
const Map<Object?, int> _known = <Object?, int>{'a': 1};

Future<void> read(SyncAssetStore store) async {
  await store.readJsonAsset('a', (Object? j) => _known[(j! as Map)['id']] ?? 0);
}
''');
      await t.assertNoDiagnosticsInFile(path);
    },
    // wave1i 复审 low（顶层 / static 变量里的闭包当回调）：探针 probeD——本库顶层
    // final 变量里的闭包体看得见，按初始化表达式展开。自拟同类：static final 字段、
    // 非 final 顶层变量连同本库里的赋值、被调用的顶层闭包变量把原始 JSON 原样返回；
    // 体里拷贝的、被调用时在体里定型的不拦。
    'closureVariables_expanded_reported': (RemoteJsonParseTest t) async {
      const String src =
          '''
$_imports
class Ids3 {
  Ids3(this.ids);
  final Set<int> ids;
}

class Bag {
  Bag(this.parts);
  final List<Object?> parts;
}

final Ids3 Function(Object?) parseIds = (Object? j) => Ids3((j! as Set).cast<int>());

class Parsers {
  static final Ids3 Function(Object?) parse =
      (Object? j) => Ids3((j! as Set).cast<int>());
}

Ids3 Function(Object?) mutable = (Object? j) => Ids3(<int>{});

void setMutable() {
  mutable = (Object? j) => Ids3((j! as Set).cast<int>());
}

final Ids3 Function(Object?) safe =
    (Object? j) => Ids3(<int>{...(j! as Set).cast<int>()});

final Object? Function(Object?) keepRaw = (Object? e) => e;

final int Function(Object?) toInt = (Object? e) => e! as int;

Future<void> read(SyncAssetStore store) async {
  await store.readJsonAsset('a', parseIds);
  await store.readJsonAsset('b', Parsers.parse);
  await store.readJsonAsset('c', mutable);
  await store.readJsonAsset('d', safe);
  await store.readJsonAsset('e', (Object? j) => Bag(<Object?>[keepRaw((j! as Map)['p'])]));
  await store.readJsonAsset('f', (Object? j) => toInt((j! as Map)['n']));
}
''';
      final String path = t.writePackageFile(_consumer, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, "store.readJsonAsset('a', parseIds)"),
        t.lintAt(src, "store.readJsonAsset('b', Parsers.parse)"),
        t.lintAt(src, "store.readJsonAsset('c', mutable)"),
        t.lintCall(src, "store.readJsonAsset('e',"),
      ]);
    },
    // 急切拷贝不拦：List.of、展开、集合 for、Map.of。
    'eagerCopies_clean': (RemoteJsonParseTest t) async {
      final String path = t.writePackageFile(_consumer, '''
$_imports
Future<void> read(SyncAssetStore store) async {
  await store.readJsonAsset(
    'a',
    (Object? j) => List<int>.of((j as List).map((Object? e) => e as int)),
  );
  await store.readJsonAsset(
    'b',
    (Object? j) => <String, int>{...(j as Map).cast<String, int>()},
  );
  await store.readJsonAsset(
    'c',
    (Object? j) => <int>[for (final Object? e in j as List) e as int],
  );
}
''');
      await t.assertNoDiagnosticsInFile(path);
    },
    // 覆写原语的实现里转发原语（后端 / 装饰器）不拦。
    'overrideForwardingRaw_clean': (RemoteJsonParseTest t) async {
      final String path = t.writePackageFile(_consumer, '''
$_imports
class Wrapping implements SyncAssetStore {
  Wrapping(this.inner);
  final SyncAssetStore inner;
  @override
  Future<Object?> getJsonAsset(String assetId) => inner.getJsonAsset(assetId);
}
''');
      await t.assertNoDiagnosticsInFile(path);
    },
    // 子类型上的调用、拆下来的原语都按解析出的元素认。
    'subtypeCallAndTearOff_reported': (RemoteJsonParseTest t) async {
      const String src =
          '''
$_imports
abstract class Backend implements SyncAssetStore {}

Future<Object?> a(Backend b) => b.getJsonAsset('a');

Future<Object?> Function(String) c(SyncAssetStore s) => s.getJsonAsset;
''';
      final String path = t.writePackageFile(_consumer, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, "b.getJsonAsset('a')"),
        t.lintAt(src, 'getJsonAsset', occurrence: 1),
      ]);
    },
    'fileTrioRaw_viaParse_clean_elseReported': (RemoteJsonParseTest t) async {
      const String src =
          '''
$_imports
mixin SyncBackendFileTrioMixin {
  Future<Object?> readJsonById(String fileId);

  Future<Foo> good(String id) async =>
      parseRemoteJson(id, await readJsonById(id), Foo.fromJson);

  Future<int> bad(String id) async =>
      ((await readJsonById(id)) as Map)['n'] as int;
}
''';
      final String path = t.writePackageFile(
        'lib/src/sync/sync_backend_file_trio_mixin.dart',
        src,
      );
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'readJsonById(id)', occurrence: 1),
      ]);
    },
    // 互联 host 后端库：原语 _decodeRemoteJson 的结果只能交给形状边界；_HostReply 的
    // decode* 不得交出原始 JSON。（同库里 dart:convert 的解码见下一条。）
    'interconnectLibrary_rawDecodeAndIdentity_reported':
        (RemoteJsonParseTest t) async {
          const String src =
              '''
$_imports
Object? _decodeRemoteJson(String text) => text;

T _readRemoteJson<T>(String text, T Function(Object? json) parse) =>
    parseRemoteJson('ctx', _decodeRemoteJson(text), parse);

final class _HostReply {
  _HostReply(this.text);
  final String text;
  T decode<T>(T Function(Object? json) parse) => _readRemoteJson(text, parse);
}

int sneaky(String text) => (_decodeRemoteJson(text) as Map)['n'] as int;

Foo good(_HostReply r) => r.decode(Foo.fromJson);

Object? leak(_HostReply r) => r.decode((Object? j) => j);
''';
          final String path = t.writePackageFile(
            'lib/src/sync/interconnect_sync_backend.dart',
            src,
          );
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(src, '_decodeRemoteJson(text)', occurrence: 1),
            t.lintAt(src, 'r.decode((Object? j) => j)'),
          ]);
        },
    // 互联 host 后端库里 dart:convert 的三种 JSON 解码都是原语（测试 SDK 已补真实
    // 签名）；直接交给 parseRemoteJson 的不拦。
    'interconnectLibrary_dartConvertDecoders_reported':
        (RemoteJsonParseTest t) async {
          const String src =
              '''
import 'dart:convert';

$_imports
int a(String text) => (jsonDecode(text) as Map)['n'] as int;

int b(String text) => (json.decode(text) as Map)['n'] as int;

int c(String text) => (const JsonDecoder().convert(text) as Map)['n'] as int;

Foo ok(String text) => parseRemoteJson('ctx', jsonDecode(text), Foo.fromJson);
''';
          final String path = t.writePackageFile(
            'lib/src/sync/interconnect_sync_backend.dart',
            src,
          );
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(src, 'jsonDecode(text)'),
            t.lintAt(src, 'json.decode(text)'),
            t.lintAt(src, 'const JsonDecoder().convert(text)'),
          ]);
        },
    // 别的库里 jsonDecode 不是远端原语（本地文件、偏好）。
    'dartConvertOutsideInterconnect_clean': (RemoteJsonParseTest t) async {
      final String path = t.writePackageFile(_consumer, '''
import 'dart:convert';

int local(String text) => (jsonDecode(text) as Map)['n'] as int;
''');
      await t.assertNoDiagnosticsInFile(path);
    },
    // 同名的私有函数在别的库里不是原语（按库认）。
    'decodeRemoteJsonOutsideInterconnect_clean': (RemoteJsonParseTest t) async {
      final String path = t.writePackageFile(_consumer, '''
Object? _decodeRemoteJson(String text) => text;

int local(String text) => (_decodeRemoteJson(text) as Map)['n'] as int;
''');
      await t.assertNoDiagnosticsInFile(path);
    },
    'outsideScope_clean': (RemoteJsonParseTest t) async {
      final String path = t.writePackageFile('test/consumer_test.dart', '''
$_imports
Future<Object?> read(SyncAssetStore store) => store.getJsonAsset('a');
''');
      await t.assertNoDiagnosticsInFile(path);
    },
  });
}

class RemoteJsonParseTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = RemoteJsonParseRule();
    newPackage('fushi_engine')
      ..addFile('lib/sync/remote_json.dart', _remoteJson)
      ..addFile('lib/sync/sync_asset_store.dart', _assetStore);
    super.setUp();
    patchSdkForAsyncAndJson();
    patchSdkForCollectionExtensions();
  }
}
