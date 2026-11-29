import 'package:fushi_lints/src/rules/remote_json_parse.dart';

import 'rule_test_base.dart';

/// 引擎侧形状边界与资产层（结构与 `packages/fushi_engine/lib/sync/` 的真实文件一致）。
const String _remoteJson = '''
T parseRemoteJson<T>(String context, Object? document, T Function(Object? json) parse) =>
    parse(document);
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
  defineRuleTests<RemoteJsonParseTest>(
    RemoteJsonParseTest.new,
    <String, RuleCase<RemoteJsonParseTest>>{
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
      // decode* 不得交出原始 JSON。（同库里 dart:convert 的 jsonDecode / json.decode 同样
      // 是原语，测试 SDK 没有它们，按真实库验。）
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
      // 同名的私有函数在别的库里不是原语（按库认）。
      'decodeRemoteJsonOutsideInterconnect_clean':
          (RemoteJsonParseTest t) async {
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
    },
  );
}

class RemoteJsonParseTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = RemoteJsonParseRule();
    newPackage('fushi_engine')
      ..addFile('lib/sync/remote_json.dart', _remoteJson)
      ..addFile('lib/sync/sync_asset_store.dart', _assetStore);
    super.setUp();
  }
}
