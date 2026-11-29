import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/ops/op_gates.dart';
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
/// 既有的拒绝（状态码、`error` 短码、文案）是外部契约。基线
/// `goldens/route_gate_replies.json` 先在 `develop`（6e1e4c3c50，处理器直调——那时 HTTP
/// 分发就是直调处理器）上用同一套请求录、单独提交，再在本分支上重录：对每条路由，在
/// 「模块全关」「存储只读」「两者同时」三种状态下各调一次，记下与「全开、可写」时不同的
/// 回包——也就是门造成的那些。两次提交之间的 diff 就是**相对 develop 的有意变化，共两组**：
/// ① 描述里才有的模块门现在 HTTP 面也执行（有声书 tasks / jobs、漫画 OCR、TTS 漫画语音包
/// tasks、video jobs / mine-queue——此前 HTTP 直连能绕过模块开关，是 bug）；② 状态门
/// （模块 / 只读）先于查库与数据相关的参数检查（只在「两种故障同时成立」时回包不同）。
/// 其余路由与 develop 逐字节一致。
///
/// 路由拿到的是一个只回答模块开关与只读状态、其它一律抛错的假 [AppModel]；文件与
/// 网络访问整个封死（[IOOverrides]），所以没过门的调用不会产生任何副作用，只会落成
/// `ERR`。参数按库种类各试一遍（`kind` / `key` 取各种类的值），覆盖按参数判的门。
/// 查库之后才能判的门（先按键读出条目再看它的种类）这里够不着，由各域自己的测试管。
///
/// 有意改动时重写：`FUSHI_ROUTE_GATE_REPLIES_WRITE=1 dart tool/heavy.dart --here --
/// flutter test test/ops/route_gate_replies_test.dart --no-pub`，并在 PR 里说明哪条
/// 线上回包变了、为什么。
const String _goldenPath = 'test/ops/goldens/route_gate_replies.json';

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
}
