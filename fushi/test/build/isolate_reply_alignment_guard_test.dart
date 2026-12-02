// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/*
// tests-for-changes: packages/*/bin/**
// tests-for-changes: packages/*/lib/**
// 跨 isolate 请求 / 回信的错误信封只有一份实现：`packages/fushi_isolate_reply`（BUG-5640）。
//
// 不变式：worker 里一条请求的失败，到了宿主那边以**同一个错误对象**结束（原生库加载失败过了
// isolate 边界仍是 `Error`，调用方「只接业务异常」才不会把它当业务失败吞掉）；worker 死亡让在等的
// 请求失败。手写信封（`'$e'` 文本、`['unavailable', text]` 标签再重建、各写一份「发不过去退
// RemoteError」）会把这条不变式拆成 N 份各自漂移，所以：
//
// app 与各包 `lib/` / `bin/` 里**每一个** spawn 点——`Isolate.spawn(entry, …)` 与同参同义的
// `spawnOwnedIsolate(entry, …)`（`packages/fushi_core/lib/src/utils/owned_isolate.dart`：把被起的
// isolate 寿命绑到所有者上的那一个原语，它自己的 `Isolate.spawn` 起的是跳板、真正的入口是调用方
// 传进来的 `entry`，所以那个文件与共享包一样不扫）——按 spawn 点判：从入口函数
// `entry` 出发、沿同一个库（文件连同它的 part）里被它引用的函数体往下走，必须走到共享包的回信
// （`IsolateReply.send*` / `IsolateSoleReply.send*` / `IsolateFailure.send` / `runIsolateJob`）。
// 确实不是「请求 / 回信」的 isolate（没有失败要带回宿主）按 spawn 点（`文件#入口`）登记在 [_kNotRequestReply]，写明理由；登记项必须对上一个现存的、
// 仍然没走共享包的 spawn 点，只减不增。
//
// 看不见的（文本扫描的边界，靠各 worker 的行为测试兜底）：
// - 入口不是具名函数（`Isolate.spawn((x) { … }, …)` 这类闭包）时无从沿调用往下走，直接判红；
// - 「引用」按名字认：同库里同名的函数 / 方法都算可达（偏宽，不跨库），所以一个库里两个入口
//   恰好经同名方法互相「借」到共享回信时看不出来；
// - 只看 worker 一侧有没有走到共享回信，不看宿主一侧端口是不是交给了 PendingIsolateReplies。
//
// 请求编号只由 `PendingIsolateReplies.open` 发：编号的类型 `IsolateRequestId` 是构造函数库私有
// 的类，字面量 / 手挑的常量号（`-1` 当「整个 worker 失败」、`0` 当「唯一一条回信」）直接编不过，
// 把 `int` 转过去（含 `dynamic` 隐式下转）运行期就以 `TypeError` 失败。带编号的请求消息一律是字段
// 声明成 `IsolateRequestId` 的类，worker 按类收下（`is` / 对象模式不写编号的类型），编号原样交回。
// 第二组用例按语法树把「对编号做类型转换 / 类型测试」整类判红：`as` / `is` / 模式 / `cast<…>()`
// 里出现 `IsolateRequestId`（含提到它的 typedef——别的文件声明的公开 typedef 也算——与 record 类型）一律红，不逐个枚举字面量、常量、
// `?? -1`、局部变量中转这些形态——编号只该从 open() 来、从请求类的字段里取。
// worker 级失败走 `IsolateFailure`，单请求通道（回信端口本身就是那条请求）走
// `IsolateSoleReply`，都不占编号。
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../helpers/dart_decl_ast.dart';
import '../helpers/source_guard.dart';

/// 不走共享回信信封的 spawn 点（`相对仓库根的库文件#入口函数`）→ 理由。只减不增。
const Map<String, String> _kNotRequestReply = <String, String>{
  'fushi/lib/src/dictionary/dict_resource_materializer.dart#_materializeWorker':
      '逐目录「触读 1 字节」探测：回给宿主的本来就是每个目录的诊断文本（null = 可读），是结果不是'
      '失败信封；纯 Dart 文件 I/O，不碰原生库',
  'packages/fushi_engine/lib/media/video/bluray/aacs_stream_relay.dart#_serve':
      '有意脱敏：启动失败只回 AacsUnitDecryptException 原对象或「起不来」，路径、bearer URL、密钥'
      '字节都不许跨 error / log 边界（见文件内注释）；它是一个流中继，不是请求 / 回信',
};

final Directory _repo = Directory.current.parent;

/// 共享回信的用法：worker 一侧发回信 / worker 级失败信封，或整段交给一次性任务原语。
final RegExp _sharedReply = RegExp(
  r'(?<![A-Za-z0-9_$])(?:(?:IsolateReply|IsolateSoleReply|IsolateFailure)\s*\.\s*send\w*|runIsolateJob)\s*[<(]',
);

/// spawn 原语的名字（不论是否调用：`show spawnOwnedIsolate` 也命中，[_classify] 只数调用）。
final RegExp _spawn = RegExp(
  r'(?<![A-Za-z0-9_$.])(?:Isolate\s*\.\s*spawn|spawnOwnedIsolate)\b',
);

/// spawn 原语自己的实现：入口是调用方给的，扫调用点，不扫它。
const Set<String> _kSpawnPrimitiveFiles = <String>{
  'packages/fushi_core/lib/src/utils/owned_isolate.dart',
};

final RegExp _identifier = RegExp(
  r'(?<![A-Za-z0-9_$])[A-Za-z_$][A-Za-z0-9_$]*',
);

/// 不是函数名的关键字（`if (…) {` 之类会被 [topLevelFunctionBody] 当成「声明」）。
const Set<String> _keywords = <String>{
  'if', 'for', 'while', 'switch', 'catch', 'return', 'await', 'assert', //
  'super', 'this', 'new', 'const', 'final', 'var', 'async', 'sync', 'yield',
  'throw', 'rethrow', 'try', 'else', 'do', 'case', 'default', 'break',
  'continue', 'in', 'is', 'as', 'on', 'late', 'void', 'null', 'true',
  'false', 'when',
};

/// 一个 spawn 点：库、入口函数名（闭包入口为 null）、所在文件。
typedef _SpawnPoint = ({String library, String? entry, String file});

/// [afterSpawn] 处（原语名之后）是不是一次调用：跳过类型实参后紧跟 `(`。`show spawnOwnedIsolate;`、
/// tear-off 这类不是 spawn 点。
bool _isCallAt(String masked, int afterSpawn) {
  int i = _skipTypeArguments(masked, afterSpawn);
  while (i < masked.length && masked[i].trim().isEmpty) {
    i++;
  }
  return i < masked.length && masked[i] == '(';
}

int _skipTypeArguments(String masked, int from) {
  int i = from;
  while (i < masked.length && masked[i].trim().isEmpty) {
    i++;
  }
  if (i < masked.length && masked[i] == '<') {
    int depth = 0;
    for (; i < masked.length; i++) {
      if (masked[i] == '<') depth++;
      if (masked[i] == '>') {
        depth--;
        if (depth == 0) return i + 1;
      }
    }
  }
  return i;
}

/// `Isolate.spawn<T>(entry, …)` / `spawnOwnedIsolate<T>(entry, …)` 的入口：跳过类型实参、取第一个
/// 实参；`Cls.method` 取末段。第一个实参不是具名函数的引用（闭包、调用表达式）返回 null。
String? _entryAt(String masked, int afterSpawn) {
  final int i = _skipTypeArguments(masked, afterSpawn);
  final Match? m = RegExp(
    r'\s*\(\s*([A-Za-z_$][\w$]*(?:\s*\.\s*[A-Za-z_$][\w$]*)*)\s*(<[^()]*>)?\s*[,)]',
  ).matchAsPrefix(masked, i);
  if (m == null) return null;
  return m[1]!.split('.').last.trim();
}

/// 从 [entry] 出发沿 [library] 的函数体能不能走到共享回信。[bodyOf] 在库的各文件里找函数体。
bool _reachesSharedReply(String entry, String? Function(String name) bodyOf) {
  final Set<String> seen = <String>{};
  final List<String> work = <String>[entry];
  while (work.isNotEmpty) {
    final String name = work.removeLast();
    if (!seen.add(name)) continue;
    final String? body = bodyOf(name);
    if (body == null) continue;
    final String masked = maskCommentsAndStrings(body);
    if (_sharedReply.hasMatch(masked)) return true;
    for (final RegExpMatch m in _identifier.allMatches(masked)) {
      final String id = m[0]!;
      if (!_keywords.contains(id) && !seen.contains(id)) work.add(id);
    }
  }
  return false;
}

/// [library]（库文件 → 源码，含它的 part）里全部 spawn 点，以及哪些没走到共享回信。
({List<_SpawnPoint> all, List<_SpawnPoint> offenders}) _classify(
  String library,
  Map<String, String> files,
) {
  final Map<String, String?> bodies = <String, String?>{};
  String? bodyOf(String name) => bodies.putIfAbsent(name, () {
    for (final String src in files.values) {
      final String? body = topLevelFunctionBody(src, name);
      if (body != null) return body;
    }
    return null;
  });

  final List<_SpawnPoint> all = <_SpawnPoint>[];
  final List<_SpawnPoint> offenders = <_SpawnPoint>[];
  for (final MapEntry<String, String> f in files.entries) {
    final String masked = maskCommentsAndStrings(f.value);
    for (final RegExpMatch m in _spawn.allMatches(masked)) {
      if (!_isCallAt(masked, m.end)) continue;
      final String? entry = _entryAt(masked, m.end);
      final _SpawnPoint point = (library: library, entry: entry, file: f.key);
      all.add(point);
      if (entry == null || !_reachesSharedReply(entry, bodyOf)) {
        offenders.add(point);
      }
    }
  }
  return (all: all, offenders: offenders);
}

String _key(_SpawnPoint point) => '${point.library}#${point.entry ?? '<闭包>'}';

/// app 与各包 `lib/` / `bin/` 的全部 Dart 源码：相对仓库根的路径 → 源码。
Map<String, String> _libSources() {
  final Map<String, String> sources = <String, String>{};
  final List<Directory> roots = <Directory>[
    Directory(p.join(_repo.path, 'fushi', 'lib')),
    for (final Directory pkg in Directory(
      p.join(_repo.path, 'packages'),
    ).listSync().whereType<Directory>())
      for (final String sub in const <String>['lib', 'bin'])
        Directory(p.join(pkg.path, sub)),
  ];
  for (final Directory root in roots) {
    if (!root.existsSync()) continue;
    for (final File f in root.listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart')) continue;
      sources[p.relative(f.path, from: _repo.path).replaceAll(r'\', '/')] = f
          .readAsStringSync();
    }
  }
  return sources;
}

/// 请求编号的类型名。
const String _kRequestId = 'IsolateRequestId';

/// 定义请求编号的共享包：它自己的 `==` 里要测 `other is IsolateRequestId`，不扫。
const String _kRequestIdOwner =
    'packages/fushi_isolate_reply/lib/fushi_isolate_reply.dart';

/// 按类型参数做转换的集合 / 流方法（`list.cast<IsolateRequestId>()` 与 `as` 同义）。
const Set<String> _kCastingMethods = <String>{
  'cast',
  'castFrom',
  'whereType',
  'retype',
};

/// 全仓提到请求编号的**公开** typedef（传递地算，跨文件：A 文件的 `typedef OwnerMsg =
/// (IsolateRequestId, X);`、B 文件的 `typedef Wrapped = ({OwnerMsg m});` 都在内）。别的文件只写
/// `message as OwnerMsg`、源码里不出现 `IsolateRequestId` 字样时，靠它认出来。私有 typedef 只在
/// 声明它的文件里可见，归 [_requestIdTypeTests] 按文件解析。
Set<String> _publicRequestIdAliases(Iterable<String> sources) {
  // 每个文件的 typedef：名字 → 右边的类型原文。
  final List<Map<String, String>> perFile = <Map<String, String>>[
    for (final String source in sources)
      if (source.contains('typedef'))
        <String, String>{
          for (final GenericTypeAlias alias in nodesOf<GenericTypeAlias>(
            DartSource(source.replaceAll('\r\n', '\n')).unit,
          ))
            alias.name.lexeme: alias.type.toSource(),
        },
  ];
  final Set<String> public = <String>{};
  bool grew = true;
  while (grew) {
    grew = false;
    for (final Map<String, String> aliases in perFile) {
      for (final String name in _closeOver(aliases, <String>{
        _kRequestId,
        ...public,
      })) {
        if (name == _kRequestId || name.startsWith('_')) continue;
        if (public.add(name)) grew = true;
      }
    }
  }
  return public;
}

/// [seed] 加上 [aliases]（名字 → 类型原文）里提到其中某个名字的 typedef，到不动点。
Set<String> _closeOver(Map<String, String> aliases, Set<String> seed) {
  final Set<String> out = <String>{...seed};
  bool grew = true;
  while (grew) {
    grew = false;
    for (final MapEntry<String, String> alias in aliases.entries) {
      if (!out.contains(alias.key) && _mentionsAny(alias.value, out)) {
        out.add(alias.key);
        grew = true;
      }
    }
  }
  return out;
}

/// [source] 里对请求编号做类型转换 / 类型测试的地方（`行号: 原文`）：类型里提到
/// [_kRequestId]、别的文件里提到它的公开 typedef（[imported]，[_publicRequestIdAliases]），
/// 或本文件里提到它们的 typedef（传递地算）的
/// - `as` 转换、`is` / `is!` 测试；
/// - 模式里写明的类型：变量模式（`IsolateRequestId id`）、通配（`IsolateRequestId _`）、转换模式
///   （`x as IsolateRequestId`）、对象模式（`IsolateRequestId()`）；
/// - `cast` / `castFrom` / `whereType` / `retype` 的类型实参。
///
/// 编号只该从 `PendingIsolateReplies.open()` 来、从请求类的字段里原样取，这些写法一律不需要；
/// 出现就是在把别处来的值认成编号，被转 / 被测的是什么（字面量、`?? -1`、局部变量）不再区分。
List<String> _requestIdTypeTests(
  String source, {
  Set<String> imported = const <String>{},
}) {
  final String text = source.replaceAll('\r\n', '\n');
  final CompilationUnit unit = DartSource(text).unit;

  // 编号类型、别处的公开 typedef 与本文件里提到它们的 typedef（传递：`typedef _B = ({_A a});`
  // 里的 `_A` 也算）。
  final Set<String> requestTypes = _closeOver(
    <String, String>{
      for (final GenericTypeAlias alias in nodesOf<GenericTypeAlias>(unit))
        alias.name.lexeme: alias.type.toSource(),
    },
    <String>{_kRequestId, ...imported},
  );
  bool mentions(AstNode? type) =>
      type != null && _mentionsAny(type.toSource(), requestTypes);

  String at(AstNode node) =>
      '${unit.lineInfo.getLocation(node.offset).lineNumber}: ${node.toSource()}';

  final List<AstNode> hits = <AstNode>[
    for (final AsExpression e in nodesOf<AsExpression>(unit))
      if (mentions(e.type)) e,
    for (final IsExpression e in nodesOf<IsExpression>(unit))
      if (mentions(e.type)) e,
    for (final CastPattern e in nodesOf<CastPattern>(unit))
      if (mentions(e.type)) e,
    for (final DeclaredVariablePattern e in nodesOf<DeclaredVariablePattern>(
      unit,
    ))
      if (mentions(e.type)) e,
    for (final WildcardPattern e in nodesOf<WildcardPattern>(unit))
      if (mentions(e.type)) e,
    for (final ObjectPattern e in nodesOf<ObjectPattern>(unit))
      if (mentions(e.type)) e,
    for (final MethodInvocation e in nodesOf<MethodInvocation>(unit))
      if (_kCastingMethods.contains(e.methodName.name) &&
          mentions(e.typeArguments))
        e,
  ]..sort((AstNode a, AstNode b) => a.offset.compareTo(b.offset));
  return <String>[for (final AstNode node in hits) at(node)];
}

/// [type] 的原文里有没有 [names] 中的某个类型名（整词）。
bool _mentionsAny(String type, Set<String> names) => RegExp(
  r'[A-Za-z0-9_$]+',
).allMatches(type).any((Match m) => names.contains(m[0]));

void main() {
  test('判据自检：按 spawn 点判，同库第二个入口手写信封也红；经 helper 转手的不红', () {
    const String lib = 'packages/demo/lib/demo.dart';
    final ({List<_SpawnPoint> all, List<_SpawnPoint> offenders}) r =
        _classify(lib, <String, String>{
          lib: r'''
import 'package:fushi_core/fushi_core.dart' show spawnOwnedIsolate;
import 'package:fushi_isolate_reply/fushi_isolate_reply.dart';

Future<void> start() async {
  await Isolate.spawn<SendPort>(_viaShared, port.sendPort);
  await Isolate.spawn<SendPort>(_viaFailure, port.sendPort);
  await spawnOwnedIsolate<(SendPort, int)>(_ownedViaShared, (port.sendPort, 1));
  await spawnOwnedIsolate(_ownedHandRolled, port.sendPort);
  await Isolate.spawn<(SendPort, int)>(_viaHelper, (port.sendPort, 1));
  await Isolate.spawn(_Worker._handRolled, port.sendPort);
  await Isolate.spawn((SendPort p) { p.send(1); }, port.sendPort);
}

void _viaShared(SendPort reply) {
  try {
    IsolateReply.sendValue(reply, 0, work());
  } catch (e, s) {
    IsolateReply.sendError(reply, 0, e, s);
  }
}

// 流式 worker：结果走自己的消息，只有 worker 级失败走共享失败信封。
void _viaFailure(SendPort reply) {
  try {
    reply.send(work());
  } catch (e, s) {
    IsolateFailure.send(reply, e, s);
  }
}

void _viaHelper((SendPort, int) boot) => unawaited(_serve(boot.$1));

void _ownedViaShared((SendPort, int) boot) => unawaited(_serve(boot.$1));

void _ownedHandRolled(SendPort reply) => reply.send(work());

Future<void> _serve(SendPort reply) async =>
    IsolateReply.sendValue(reply, 0, null);

class _Worker {
  // 'IsolateReply.sendValue(' 只出现在字符串和注释里不算。
  static void _handRolled(SendPort reply) {
    try {
      reply.send(work());
    } catch (e) {
      reply.send(['error', '$e', 'IsolateReply.sendValue(']);
    }
  }
}
''',
        });
    expect(r.all.map(_key), <String>[
      '$lib#_viaShared',
      '$lib#_viaFailure',
      '$lib#_ownedViaShared',
      '$lib#_ownedHandRolled',
      '$lib#_viaHelper',
      '$lib#_handRolled',
      '$lib#<闭包>',
    ]);
    expect(r.offenders.map(_key), <String>[
      '$lib#_ownedHandRolled',
      '$lib#_handRolled',
      '$lib#<闭包>',
    ]);
  });

  test('每个 Isolate.spawn 点的回信都走 fushi_isolate_reply（登记项与现状相等）', () {
    final Map<String, String> sources = _libSources();
    // 共享包自己是那份实现；spawn 原语的实现只起跳板（入口在调用点）。
    sources.removeWhere(
      (String file, String _) =>
          file.startsWith('packages/fushi_isolate_reply/') ||
          _kSpawnPrimitiveFiles.contains(file),
    );
    for (final String file in _kSpawnPrimitiveFiles) {
      expect(
        File(p.join(_repo.path, file)).existsSync(),
        isTrue,
        reason: 'spawn 原语 $file 不在了：从 _kSpawnPrimitiveFiles 删掉，并改 _spawn',
      );
    }

    final RegExp partOf = RegExp(
      r'''^\s*part\s+of\s+['"]([^'"]+)['"]''',
      multiLine: true,
    );
    final RegExp part = RegExp(
      r'''^\s*part\s+['"]([^'"]+)['"]''',
      multiLine: true,
    );
    // 起了 isolate 的库 → 它的全部文件（库本身 + part）。
    final Map<String, Map<String, String>> libraries =
        <String, Map<String, String>>{};
    for (final MapEntry<String, String> e in sources.entries) {
      final String masked = maskCommentsAndStrings(e.value);
      if (!_spawn.hasMatch(masked)) continue;
      final RegExpMatch? owner = partOf.firstMatch(maskComments(e.value));
      final String library = owner == null
          ? e.key
          : p.posix.normalize(p.posix.join(p.posix.dirname(e.key), owner[1]!));
      final String? librarySource = sources[library];
      expect(
        librarySource,
        isNotNull,
        reason: '${e.key} 的 part of 指向 $library，找不到',
      );
      libraries.putIfAbsent(library, () {
        final Map<String, String> files = <String, String>{
          library: librarySource!,
        };
        for (final RegExpMatch m in part.allMatches(
          maskComments(librarySource),
        )) {
          final String file = p.posix.normalize(
            p.posix.join(p.posix.dirname(library), m[1]!),
          );
          final String? src = sources[file];
          if (src != null) files[file] = src;
        }
        return files;
      });
    }

    final Set<String> spawning = <String>{};
    final List<String> offenders = <String>[];
    for (final MapEntry<String, Map<String, String>> lib in libraries.entries) {
      final ({List<_SpawnPoint> all, List<_SpawnPoint> offenders}) r =
          _classify(lib.key, lib.value);
      spawning.addAll(r.all.map(_key));
      for (final _SpawnPoint point in r.offenders) {
        final String key = _key(point);
        if (_kNotRequestReply.containsKey(key)) continue;
        offenders.add('$key（${point.file}）');
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '这些 spawn 点起了 worker isolate，入口却没走到 package:fushi_isolate_reply 的回信：改用 '
          'IsolateReply / PendingIsolateReplies / runIsolateJob（失败带回原错误对象、worker 死亡让在等'
          '的请求失败）。\n${offenders.join('\n')}',
    );
    // 规模哨兵：确实扫到了已迁过去的 worker（engine_isolate.dart 是 fushidicts.dart 的 part，
    // 按所属库记）。
    expect(
      spawning,
      containsAll(<String>[
        'packages/fushi_dictionary/lib/src/engine/fushidicts.dart#_dictEngineMain',
        'packages/fushi_rwkv/lib/src/rwkv_worker.dart#_main',
        'packages/fushi_engine/lib/media/torrent/embedded_torrent_worker.dart#_workerMain',
      ]),
    );
    for (final String key in _kNotRequestReply.keys) {
      final String library = key.split('#').first;
      final ({List<_SpawnPoint> all, List<_SpawnPoint> offenders})? r =
          libraries[library] == null
          ? null
          : _classify(library, libraries[library]!);
      expect(
        r != null && r.offenders.map(_key).contains(key),
        isTrue,
        reason: '登记项 $key 已经没有不走共享包的 spawn 点了：删掉这一行（只减不增）。',
      );
    }
  });

  test('判据自检：对编号做类型转换 / 类型测试一律红（不分被转的是什么），按类收下不红', () {
    const String demo = r"""
import 'package:fushi_isolate_reply/fushi_isolate_reply.dart';

typedef _Msg = (IsolateRequestId, String);
typedef _Wrapped = ({_Msg msg});

final class _Req {
  const _Req(this.id, this.op);
  final IsolateRequestId id;
  final String op;
}

void host(SendPort worker, ({IsolateRequestId id, Future<Object?> result}) r) {
  // 宿主一侧：record 字面量里写 -1 编得过（send 收 Object?），但 worker 不按 record 收就到不了回信。
  worker.send((id: -1, op: 'exit'));
  worker.send(_Req(r.id, 'open'));
}

void worker(SendPort reply, Object? message, List<Object?> m) {
  // 反例：缺省给哨兵、局部变量中转、record / typedef、类型测试、模式、cast。
  final IsolateRequestId a = (message as int? ?? -1) as IsolateRequestId;
  final int raw = -1;
  final IsolateRequestId b = raw as IsolateRequestId;
  final (IsolateRequestId c, String op) = message! as _Msg;
  final _Wrapped w = message as _Wrapped;
  if (message is IsolateRequestId) IsolateReply.sendValue(reply, message, null);
  if (message case (IsolateRequestId d, String _)) {}
  if (message case (final e as IsolateRequestId, _)) {}
  if (message case (IsolateRequestId _, 'x')) {}
  final List<IsolateRequestId> ids = m.cast<IsolateRequestId>();
  // 正例：按类收下，编号从字段里原样取。
  if (message is! _Req) throw ArgumentError.value(message);
  final _Req(:id, :op) = message;
  IsolateReply.sendValue(reply, id, null);
  IsolateReply.sendError(reply, message.id, e, s);
  final ({IsolateRequestId id, Future<Object?> result}) opened = pending.open();
  IsolateFailure.send(reply, e, s);
  // 注释里的 message as IsolateRequestId 不算。
}
""";
    expect(_requestIdTypeTests(demo), <String>[
      '20: (message as int? ?? -1) as IsolateRequestId',
      '22: raw as IsolateRequestId',
      '23: IsolateRequestId c',
      '23: message! as _Msg',
      '24: message as _Wrapped',
      '25: message is IsolateRequestId',
      '26: IsolateRequestId d',
      '27: final e as IsolateRequestId',
      '28: IsolateRequestId _',
      '29: m.cast<IsolateRequestId>()',
    ]);
  });

  test('判据自检：别的文件声明的公开 typedef 也认（源码里不出现 IsolateRequestId 字样）', () {
    final Map<String, String> files = <String, String>{
      'a.dart': r'''
typedef OwnerMsg = (IsolateRequestId, String);
typedef _Private = (IsolateRequestId, int);
''',
      'b.dart': r'''
typedef Wrapped = ({OwnerMsg msg});
''',
      'c.dart': r'''
void worker(Object? message) {
  final (Object a, String op) = message! as OwnerMsg;
  final Wrapped w = message as Wrapped;
  final Object p = message as _Private;
}
''',
    };
    final Set<String> aliases = _publicRequestIdAliases(files.values);
    expect(aliases, <String>{'OwnerMsg', 'Wrapped'});
    expect(_requestIdTypeTests(files['c.dart']!, imported: aliases), <String>[
      '2: message! as OwnerMsg',
      '3: message as Wrapped',
    ]);
  });

  test('请求编号只由 PendingIsolateReplies.open 发：app 与各包里没有对编号的类型转换 / 测试', () {
    final Map<String, String> sources = _libSources();
    final Set<String> aliases = _publicRequestIdAliases(sources.values);
    final RegExp mentions = RegExp(
      '\\b(?:${<String>{_kRequestId, ...aliases}.map(RegExp.escape).join('|')})\\b',
    );
    final List<String> hits = <String>[
      for (final MapEntry<String, String> e in sources.entries)
        if (e.key != _kRequestIdOwner && mentions.hasMatch(e.value))
          for (final String hit in _requestIdTypeTests(
            e.value,
            imported: aliases,
          ))
            '${e.key}:$hit',
    ];
    expect(
      hits,
      isEmpty,
      reason:
          '带编号的请求消息写成字段声明为 IsolateRequestId 的类，worker 用 is / 对象模式按类收下、'
          '编号从字段原样交回；不要把别处来的值转成 / 测成编号。不属于请求的失败走 IsolateFailure，'
          '回信端口本身就是那条请求的单请求通道走 IsolateSoleReply。\n${hits.join('\n')}',
    );
    // 规模哨兵：确实扫到了按编号回信的 worker。
    expect(
      sources.entries.where(
        (MapEntry<String, String> e) =>
            e.value.contains('IsolateReply.sendValue('),
      ),
      hasLength(greaterThanOrEqualTo(8)),
    );
  });
}
