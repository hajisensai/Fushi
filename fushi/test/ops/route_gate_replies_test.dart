import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_routes.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart'
    show
        FushiDatabase,
        StorageReadonlyAuthority,
        StorageWriteAccess,
        StorageWriteGate;

/// 控制通道每条路由的**门的回包**逐字节对照（架构重构 C5）。
///
/// 模块门、只读门从处理器里的手写判断迁成了路由上的声明、由唯一入口执行；HTTP 面上
/// 既有的拒绝（状态码、`error` 短码、文案）是外部契约。对每条路由，在「模块全关」
/// 「存储只读」「两者同时」三种状态下各调一次，记下与「全开、可写」时不同的回包——也就是
/// 门造成的那些——写成 `goldens/route_gate_replies.json`。
///
/// **相对 develop 的对照是入库的测试数据、由本文件自己比**：
/// `goldens/route_gate_replies.develop.json` 是同一套请求在 develop（7f784b6536；
/// 6e1e4c3c50 上录出来逐字节相同）上录的基线，录制器入库在
/// `goldens/route_gate_replies_develop.dart.txt`（文件头写了怎么重录、与本文件只差哪三处、
/// 为什么不影响结果）。第二条用例逐条比两份：有差异的路由必须恰好是 [_intendedVsDevelop]
/// 登记的那些，且每条的差异形状符合它所属的那一组——
/// ① 描述里才有的模块门现在 HTTP 面也执行（有声书 tasks / jobs、漫画 OCR、TTS 漫画语音包
/// tasks、video jobs / mine-queue——此前 HTTP 直连能绕过模块开关，是 bug）；它在「两者同时」
/// 下的连带效果是模块门先于只读门；② 只读门先于查库与数据相关的参数检查（此前这些路由先
/// 查库，假库落成 `ERR`）。其余路由与 develop 逐字节一致。
///
/// 路由拿到的是一个只回答模块开关与只读状态、其它一律抛错的假 [AppModel]；文件与
/// 网络访问整个封死（[IOOverrides]），所以没过门的调用不会产生任何副作用，只会落成
/// `ERR`。参数按库种类各试一遍（`kind` / `key` 取各种类的值），覆盖按参数判的门。
/// 查库之后才能判的门（先按键读出条目再看它的种类）这里够不着，由各域自己的测试管。
///
/// 有意改动时重写：`FUSHI_ROUTE_GATE_REPLIES_WRITE=1 dart tool/heavy.dart --here --
/// flutter test test/ops/route_gate_replies_test.dart --no-pub`，并在 PR 里说明哪条
/// 线上回包变了、为什么；相对 develop 的新差异同时登记进 [_intendedVsDevelop]。
const String _goldenPath = 'test/ops/goldens/route_gate_replies.json';
const String _developPath = 'test/ops/goldens/route_gate_replies.develop.json';

/// 相对 develop 基线的有意变化属于哪一组（见文件头）。
enum _Change {
  /// ① 模块门在 HTTP 面执行：develop 在「模块全关」「两者同时」下没被门拦，现在两种状态都
  /// 回同一句模块关闭；「只读」不变。
  moduleOnHttp,

  /// ① 的连带效果：只在「两者同时」下不同——develop 先报只读，现在先报模块关闭（与
  /// 「模块全关」同一句）。
  moduleBeforeReadonly,

  /// ② 只读门先于查库：develop 在「只读」（及「两者同时」）下先查库落成 `ERR`、不进基线，
  /// 现在回只读；「模块全关」不变。
  readonlyBeforeLookup,

  /// ③ 迁到 OpSpec 的订阅操作先按声明校验参数（C3）：带未声明参数（本测试按库种类塞的
  /// `kind` / `key` 等）的调用在任何状态下都回 400，门只对参数合法的调用生效。不带额外
  /// 参数的那一次（`""`）与 develop 的回包逐字节相同，只是收拢形状从「各取值一样」变成
  /// 「只有 `""` 被门拦」。
  declaredParams,

  /// ③ 的连带效果：删除订阅的表态门（app 控制通道上约束每个调用方）由 [FushiOp.run] 在
  /// 模块门之后判，不再像 develop 那样写在处理器里、先于模块门回 400「需要确认」，于是
  /// 模块门在「模块全关」「两者同时」下露出来（只有 `""` 那一次，同 ③）；「只读」不变。
  moduleBeforeConfirm,
}

const Map<String, _Change> _intendedVsDevelop = <String, _Change>{
  'DELETE /api/admin/library/audiobook/jobs/:id': _Change.moduleOnHttp,
  'GET /api/admin/library/audiobook/jobs': _Change.moduleOnHttp,
  'GET /api/admin/library/audiobook/jobs/:id': _Change.moduleOnHttp,
  'GET /api/admin/library/audiobook/tasks': _Change.moduleOnHttp,
  'GET /api/admin/library/audiobook/tasks/:id': _Change.moduleOnHttp,
  'GET /api/admin/library/ocr': _Change.moduleOnHttp,
  'GET /api/admin/tts/manga-packages/tasks/:id': _Change.moduleOnHttp,
  'GET /api/admin/video/jobs': _Change.moduleOnHttp,
  'GET /api/admin/video/jobs/:id': _Change.moduleOnHttp,
  'GET /api/admin/video/mine-queue': _Change.moduleOnHttp,
  'POST /api/admin/library/audiobook/jobs': _Change.moduleBeforeReadonly,
  'POST /api/admin/library/audiobook/jobs/:id/cancel': _Change.moduleOnHttp,
  'POST /api/admin/library/audiobook/jobs/:id/retry': _Change.moduleOnHttp,
  'POST /api/admin/library/audiobook/tasks/:id/cancel': _Change.moduleOnHttp,
  'POST /api/admin/library/collections/:id/sort': _Change.readonlyBeforeLookup,
  'POST /api/admin/library/items/:key/audiobook': _Change.moduleBeforeReadonly,
  'POST /api/admin/library/items/:key/audiobook/rematch':
      _Change.moduleBeforeReadonly,
  'POST /api/admin/library/ocr/cancel': _Change.moduleOnHttp,
  'POST /api/admin/tts/manga-packages/tasks/:id/cancel': _Change.moduleOnHttp,
  'POST /api/admin/tts/manga/:key/annotate': _Change.readonlyBeforeLookup,
  'POST /api/admin/tts/manga/:key/characters/:name/regenerate':
      _Change.readonlyBeforeLookup,
  'POST /api/admin/tts/manga/:key/import': _Change.readonlyBeforeLookup,
  'POST /api/admin/tts/manga/:key/lines/:line/regenerate':
      _Change.readonlyBeforeLookup,
  'POST /api/admin/tts/manga/:key/lines/replace': _Change.readonlyBeforeLookup,
  'POST /api/admin/tts/manga/:key/render': _Change.readonlyBeforeLookup,
  'POST /api/admin/video/jobs/:id/cancel': _Change.moduleOnHttp,
  'POST /api/admin/video/mine-queue/:id/discard': _Change.moduleOnHttp,
  'POST /api/admin/video/mine-queue/commit': _Change.moduleOnHttp,
  'PUT /api/admin/library/collections/:id/order': _Change.readonlyBeforeLookup,
  'PUT /api/admin/tts/manga/:key/characters/:name':
      _Change.readonlyBeforeLookup,
  'PUT /api/admin/tts/manga/:key/lines/:line': _Change.readonlyBeforeLookup,
  'GET /api/admin/subscriptions': _Change.declaredParams,
  'GET /api/admin/subscriptions/:id': _Change.declaredParams,
  'GET /api/admin/subscriptions/:id/items': _Change.declaredParams,
  'POST /api/admin/subscriptions/:id/check': _Change.declaredParams,
  'POST /api/admin/subscriptions/check': _Change.declaredParams,
  'PUT /api/admin/subscriptions/:id': _Change.declaredParams,
  'DELETE /api/admin/subscriptions/:id': _Change.moduleBeforeConfirm,
};

/// 一条路由相对 develop 的差异不符合 [change] 那一组的形状时回原因。
String? _shapeMismatch(
  _Change change,
  Map<String, Object?> develop,
  Map<String, Object?> branch,
) {
  const String readonlyReply = '422 rejected $kReadonlyDirectMessage';
  bool isModuleOff(Object? reply) =>
      reply is String &&
      reply.startsWith('422 rejected ') &&
      reply != readonlyReply;
  switch (change) {
    case _Change.moduleOnHttp:
      if (develop['modulesOff'] != null || develop['both'] != null) {
        return 'develop 在模块全关时已被门拦';
      }
      if (!isModuleOff(branch['modulesOff']) ||
          branch['both'] != branch['modulesOff']) {
        return '分支在模块全关 / 两者同时下没回同一句模块关闭';
      }
      if (develop['readonly'] != branch['readonly']) return '只读状态的回包也变了';
    case _Change.moduleBeforeReadonly:
      if (develop['modulesOff'] != branch['modulesOff'] ||
          develop['readonly'] != branch['readonly']) {
        return '除「两者同时」外还有别的状态变了';
      }
      if (develop['both'] != readonlyReply ||
          branch['both'] != branch['modulesOff'] ||
          !isModuleOff(branch['both'])) {
        return '「两者同时」不是从只读变成模块关闭';
      }
    case _Change.readonlyBeforeLookup:
      if (develop['modulesOff'] != branch['modulesOff']) {
        return '模块全关的回包也变了';
      }
      for (final String state in <String>['readonly', 'both']) {
        if (develop[state] == branch[state]) continue;
        if (develop[state] != null || branch[state] != readonlyReply) {
          return '$state 不是从「先查库」变成只读';
        }
      }
      if (branch['readonly'] != readonlyReply) return '只读状态下没回只读';
    case _Change.declaredParams:
      for (final String state in <String>['modulesOff', 'readonly', 'both']) {
        final Object? d = develop[state];
        final Object? b = branch[state];
        if (d == null && b == null) continue;
        if (b is! Map || b.length != 1 || b[''] != d) {
          return '$state 不是「只有不带额外参数的那一次被门拦、回包同 develop」';
        }
      }
    case _Change.moduleBeforeConfirm:
      if (develop.isNotEmpty) return 'develop 已有门的回包';
      if (branch['readonly'] != null) return '只读状态的回包也变了';
      for (final String state in <String>['modulesOff', 'both']) {
        final Object? b = branch[state];
        if (b is! Map || b.length != 1 || !isModuleOff(b[''])) {
          return '$state 不是「只有不带额外参数的那一次回模块关闭」';
        }
      }
  }
  return null;
}

class _Unreached implements Exception {
  const _Unreached();
}

class _GateRef implements WidgetRef {
  _GateRef(this.app);

  final AppModel app;

  @override
  T read<T>(ProviderListenable<T> provider) {
    if (identical(provider, appProvider)) return app as T;
    throw const _Unreached();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw const _Unreached();
}

class _GateDb implements FushiDatabase {
  _GateDb(bool readonly)
    : writeGate = StorageWriteGate(
        StorageWriteAccess.gated(StorageReadonlyAuthority(() => readonly)),
      );

  @override
  final StorageWriteGate writeGate;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw const _Unreached();
}

class _GateApp implements AppModel {
  _GateApp({required this.modulesOn, required this.readonly})
    : database = _GateDb(readonly);

  final bool modulesOn;
  final bool readonly;

  @override
  final FushiDatabase database;

  @override
  bool get isInitialised => true;

  @override
  bool moduleEnabled(ModuleId module) => modulesOn;

  @override
  ModuleVisibility get moduleVisibility => ModuleVisibility.resolve(
    prefOf: (ModuleId _) => modulesOn,
    isWindows: true,
    isDesktop: true,
    isIOS: false,
    isAndroid: false,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => throw const _Unreached();
}

/// 按库种类给参数取值：`kind` 类参数给种类名，键类参数给对应存储的键，其余给 `1`。
const Map<String, String> _kindStores = <String, String>{
  'book': 'book',
  'pdf': 'book',
  'manga': 'book',
  'audiobook': 'srt',
  'video': 'video',
  'game': 'game',
  'music': 'book',
};

CtlCall _callFor(CtlRoute route, String? kind) {
  final String key = kind == null ? '1' : '${_kindStores[kind]}:1';
  String valueOf(String name) {
    final String lower = name.toLowerCase();
    if (lower.contains('kind') || lower == 'type' || lower == 'format') {
      return kind ?? '1';
    }
    return lower.contains('key') ? key : '1';
  }

  final List<String> segments = route.pattern.split('/');
  final Map<String, String> params = <String, String>{
    for (final String segment in segments)
      if (segment.startsWith(':') || segment.startsWith('*'))
        segment.substring(1): valueOf(segment.substring(1)),
  };
  final String path = segments
      .map(
        (String s) => s.startsWith(':') || s.startsWith('*')
            ? Uri.encodeComponent(params[s.substring(1)]!)
            : s,
      )
      .join('/');
  return CtlCall(
    method: route.method,
    path: path,
    params: params,
    body: <String, Object?>{
      if (kind != null) ...<String, Object?>{
        'kind': kind,
        'mediaKind': kind,
        'key': key,
        'keys': <String>[key],
      },
    },
  );
}

Future<String> _reply(CtlRoute route, CtlCall call) async {
  final Completer<String> done = Completer<String>();
  void finish(String value) {
    if (!done.isCompleted) done.complete(value);
  }

  String describe(Object error) => error is CtlFailure
      ? '${error.status} ${error.code} ${error.message ?? ''}'.trimRight()
      : 'ERR';
  // 处理器里放出去不等的 Future 报错不算这次调用的结果。
  runZonedGuarded(() {
    IOOverrides.runZoned(
      () {
        try {
          route
              .invoke(call)
              .then<void>(
                (Object? _) => finish('OK'),
                onError: (Object error) => finish(describe(error)),
              );
        } on Object catch (error) {
          finish(describe(error));
        }
      },
      createFile: (String _) => throw const _Unreached(),
      createDirectory: (String _) => throw const _Unreached(),
      createLink: (String _) => throw const _Unreached(),
      socketConnect:
          (
            dynamic host,
            int port, {
            dynamic sourceAddress,
            int sourcePort = 0,
            Duration? timeout,
          }) => throw const _Unreached(),
    );
  }, (Object _, StackTrace _) {});
  return done.future.timeout(
    const Duration(seconds: 2),
    onTimeout: () => 'PENDING',
  );
}

const List<String?> _kinds = <String?>[null, ..._kindNames];
const List<String> _kindNames = <String>[
  'book',
  'pdf',
  'manga',
  'audiobook',
  'video',
  'game',
  'music',
];

List<CtlRoute> _routes({required bool modulesOn, required bool readonly}) {
  final OpContext context = OpContext(
    ref: _GateRef(_GateApp(modulesOn: modulesOn, readonly: readonly)),
  );
  return buildOpRoutes(context);
}

/// 一种状态下每条路由、每种参数取值的回包。
Future<Map<String, List<String>>> _replies({
  required bool modulesOn,
  required bool readonly,
}) async {
  final Map<String, List<String>> out = <String, List<String>>{};
  for (final CtlRoute route in _routes(
    modulesOn: modulesOn,
    readonly: readonly,
  )) {
    if (route.isRaw) continue;
    out['${route.method} ${route.pattern}'] = <String>[
      for (final String? kind in _kinds)
        await _reply(route, _callFor(route, kind)),
    ];
  }
  return out;
}

/// 与基准（全开、可写）不同的回包，按参数取值收拢：各取值都一样就只记一条。
Object? _fired(List<String> baseline, List<String> now) {
  final Map<String, String> byKind = <String, String>{
    for (int i = 0; i < _kinds.length; i++)
      if (now[i] != baseline[i]) _kinds[i] ?? '': now[i],
  };
  if (byKind.isEmpty) return null;
  final Set<String> distinct = byKind.values.toSet();
  return byKind.length == _kinds.length && distinct.length == 1
      ? distinct.single
      : byKind;
}

Future<String> _render() async {
  final Map<String, List<String>> baseline = await _replies(
    modulesOn: true,
    readonly: false,
  );
  final Map<String, Map<String, List<String>>> states =
      <String, Map<String, List<String>>>{
        'modulesOff': await _replies(modulesOn: false, readonly: false),
        'readonly': await _replies(modulesOn: true, readonly: true),
        'both': await _replies(modulesOn: false, readonly: true),
      };
  final Map<String, Object?> out = <String, Object?>{};
  for (final String route in baseline.keys.toList()..sort()) {
    final Map<String, Object?> fired = <String, Object?>{
      for (final MapEntry<String, Map<String, List<String>>> state
          in states.entries)
        if (_fired(baseline[route]!, state.value[route]!)
            case final Object reply)
          state.key: reply,
    };
    if (fired.isNotEmpty) out[route] = fired;
  }
  return '${const JsonEncoder.withIndent('  ').convert(out)}\n';
}

void main() {
  setUp(() => gameOpsPlatformSupported = () => true);
  tearDown(() => gameOpsPlatformSupported = () => Platform.isWindows);

  test('模块门 / 只读门的回包与迁移前逐字节一致', () async {
    final String actual = await _render();
    final File file = File(_goldenPath);
    if (Platform.environment['FUSHI_ROUTE_GATE_REPLIES_WRITE'] == '1') {
      file
        ..createSync(recursive: true)
        ..writeAsStringSync(actual);
      return;
    }
    expect(file.existsSync(), isTrue, reason: '缺基线 $_goldenPath（见本文件头）');
    expect(
      actual,
      file.readAsStringSync().replaceAll('\r\n', '\n'),
      reason: '某条路由的门的回包变了：状态码、error 短码、文案是 HTTP 面的既有契约',
    );
  }, timeout: const Timeout(Duration(minutes: 10)));

  test('相对 develop 基线的差异恰好是登记的两组', () {
    Map<String, Object?> load(String path) =>
        jsonDecode(File(path).readAsStringSync()) as Map<String, Object?>;
    final Map<String, Object?> develop = load(_developPath);
    final Map<String, Object?> branch = load(_goldenPath);
    const Map<String, Object?> none = <String, Object?>{};
    final Map<String, String> problems = <String, String>{};
    final Set<String> changed = <String>{};
    for (final String route in <String>{...develop.keys, ...branch.keys}) {
      final Map<String, Object?> d =
          (develop[route] as Map<String, Object?>?) ?? none;
      final Map<String, Object?> b =
          (branch[route] as Map<String, Object?>?) ?? none;
      if (jsonEncode(d) == jsonEncode(b)) continue;
      changed.add(route);
      final _Change? change = _intendedVsDevelop[route];
      final String? mismatch = change == null
          ? '没登记的差异'
          : _shapeMismatch(change, d, b);
      if (mismatch != null) problems[route] = mismatch;
    }
    expect(problems, isEmpty, reason: '相对 develop 的差异只允许登记的那几组');
    expect(
      changed,
      _intendedVsDevelop.keys.toSet(),
      reason: '登记了却与 develop 没有差异的条目要删掉',
    );
  });
}
