import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/sync_backend_type.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/ops/ctl_settings_routes.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/settings/settings_cli_values.dart';
import 'package:fushi/src/sync/manual_sync_preflight.dart';
import 'package:fushi/src/sync/sync_auto_trigger.dart'
    show
        ManualSyncOutcome,
        SyncAssetChannelScope,
        SyncChannel,
        debugSyncChannelsOverride,
        syncInProgress;
import 'package:fushi/src/sync/sync_backend.dart' show SyncBackend;
import 'package:fushi/src/sync/sync_module_gate.dart'
    show resetSyncModuleGateForTest, syncModuleGate;
import 'package:fushi/src/sync/sync_repository.dart';

import '../helpers/test_platform_services.dart';

/// 只用来造 [SyncChannel]：前置检查只看通道属于哪一格，碰到后端任何成员就是测试假设错了。
class _NoBackend implements SyncBackend {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('unexpected ${invocation.memberName}');
}

const String _row = 'sync.local_audio_transfer';

/// 设置页「本地音频数据库 · 传输 ▾」这类自绘行经 `config run`（`settings.run`）
/// 的真实路由行为：索引里是可执行动作、参数先于 app 校验、开跑前与 `sync run`
/// 同一组前置检查（[startManualSyncWhenRunnable]，同条件同状态码）。
void main() {
  late AppModel appModel;
  late OpContext ops;
  late List<CtlRoute> routes;
  int focusCalls = 0;

  setUp(() async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    final Directory tempDir = Directory.systemTemp.createTempSync(
      'fushi_asset_transfer_cli_',
    );
    addTearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });
    appModel = AppModel(testPlatformServices())
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: tempDir)
      ..wireDatabaseForTesting(db);
    focusCalls = 0;
    addTearDown(() {
      debugSyncChannelsOverride = null;
      syncInProgress.value = false;
      resetSyncModuleGateForTest();
    });
  });

  // 不在 tearDown 里关库：建设置索引会求同步页各行的可见性，那会起一次全局同步设置
  // 状态的异步装载（`_syncSettings(ctx)..load()`，生命周期等于 app、没有可等的句柄），
  // 它在用例结束后仍在读写这份内存库；关了它就以 DatabaseWorkCancelledException 收场。
  // 内存库随用例对象回收，不落盘。

  Future<void> pumpApp(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[appProvider.overrideWith((Ref ref) => appModel)],
        child: MaterialApp(
          navigatorKey: appModel.navigatorKey,
          home: Consumer(
            builder: (BuildContext context, WidgetRef ref, _) {
              ops = OpContext(
                ref: ref,
                focusMainWindow: () async => focusCalls++,
              );
              routes = buildSettingsCtlRoutes(ops);
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
  }

  Future<Object?> invoke(
    WidgetTester tester,
    String method,
    String pattern, {
    Map<String, Object?> body = const <String, Object?>{},
  }) async {
    final CtlRoute route = routes.firstWhere(
      (CtlRoute r) => r.pattern == pattern && r.method == method,
    );
    Object? result;
    Object? error;
    StackTrace? errorStack;
    await tester.runAsync(() async {
      try {
        result = await route.invoke(
          CtlCall(
            method: method,
            path: pattern,
            params: const <String, String>{'key': _row},
            body: body,
          ),
        );
      } catch (e, st) {
        error = e;
        errorStack = st;
      }
    });
    if (error != null) Error.throwWithStackTrace(error!, errorStack!);
    return result;
  }

  Future<void> expectRunFails(
    WidgetTester tester,
    Map<String, Object?> args, {
    required int status,
    required String message,
  }) => expectLater(
    invoke(
      tester,
      'POST',
      '/api/admin/settings/:key/run',
      body: <String, Object?>{'args': args},
    ),
    throwsA(
      isA<CtlFailure>()
          .having((CtlFailure f) => f.status, 'status', status)
          .having((CtlFailure f) => f.message, 'message', contains(message)),
    ),
  );

  void enableChannels(List<SyncBackendType> types) {
    debugSyncChannelsOverride = (SyncRepository _) async => <SyncChannel>[
      for (final SyncBackendType type in types)
        SyncChannel(_NoBackend(), type: type),
    ];
  }

  testWidgets('索引里是可执行动作（kind=action、runnable），不标破坏性，带 direction / wait 参数', (
    WidgetTester tester,
  ) async {
    await pumpApp(tester);
    final Map<String, Object?> entry =
        (await invoke(tester, 'GET', '/api/admin/settings/:key'))!
            as Map<String, Object?>;
    expect(entry['kind'], 'action');
    expect(entry['runnable'], isTrue);
    expect(entry.containsKey('destructive'), isFalse);
    expect(
      '${entry['params']}',
      allOf(contains('direction'), contains('wait')),
    );
  });

  testWidgets('参数先于 app 校验：非法 direction / wait 都 400，不唤主窗口', (
    WidgetTester tester,
  ) async {
    await pumpApp(tester);
    enableChannels(<SyncBackendType>[SyncBackendType.webDav]);
    await expectRunFails(
      tester,
      <String, Object?>{'direction': 'bogus'},
      status: 400,
      message: 'direction',
    );
    await expectRunFails(
      tester,
      <String, Object?>{'direction': 'upload', 'wait': 'maybe'},
      status: 400,
      message: 'wait',
    );
    expect(focusCalls, 0);
  });

  testWidgets('模块关着 422（与 sync run 同一状态码），不唤主窗口', (WidgetTester tester) async {
    await pumpApp(tester);
    enableChannels(<SyncBackendType>[SyncBackendType.webDav]);
    syncModuleGate.setOpen(false);
    await expectRunFails(
      tester,
      <String, Object?>{'direction': 'upload'},
      status: 422,
      message: '已关闭',
    );
    expect(focusCalls, 0);
  });

  testWidgets('已有同步在跑 409，不唤主窗口', (WidgetTester tester) async {
    await pumpApp(tester);
    enableChannels(<SyncBackendType>[SyncBackendType.webDav]);
    syncInProgress.value = true;
    await expectRunFails(
      tester,
      <String, Object?>{'direction': 'download'},
      status: 409,
      message: '已有同步',
    );
    expect(focusCalls, 0);
  });

  testWidgets('这一行的通道（云备份）没启用 422，点名通道；只开了互联也一样', (WidgetTester tester) async {
    await pumpApp(tester);
    enableChannels(<SyncBackendType>[SyncBackendType.fushiServer]);
    await expectRunFails(
      tester,
      <String, Object?>{'direction': 'upload', 'wait': 'yes'},
      status: 422,
      message: 'cloud',
    );
    expect(focusCalls, 0);
  });

  group('startManualSyncWhenRunnable', () {
    testWidgets('通过时先唤主窗口，再把主导航器的 context 交给开跑回调', (WidgetTester tester) async {
      await pumpApp(tester);
      enableChannels(<SyncBackendType>[SyncBackendType.webDav]);
      BuildContext? ui;
      int focusCallsAtStart = -1;
      await tester.runAsync(() async {
        final StartedManualSync started = await startManualSyncWhenRunnable(
          appModel: () => appModel,
          focusMainWindow: ops.focusMainWindow,
          onlyChannels: <SyncAssetChannelScope>{SyncAssetChannelScope.cloud},
          start: (BuildContext context) {
            ui = context;
            focusCallsAtStart = focusCalls;
            return Future<ManualSyncOutcome>.value(ManualSyncOutcome.completed);
          },
        );
        expect(await started.outcome, ManualSyncOutcome.completed);
      });
      expect(focusCallsAtStart, 1);
      expect(ui, same(appModel.navigatorKey.currentContext));
    });

    testWidgets('onlyChannels = null 不查通道（sync run 缺省跑全部已启用通道）', (
      WidgetTester tester,
    ) async {
      await pumpApp(tester);
      enableChannels(const <SyncBackendType>[]);
      await tester.runAsync(
        () => startManualSyncWhenRunnable(
          appModel: () => appModel,
          focusMainWindow: ops.focusMainWindow,
          start: (BuildContext _) =>
              Future<ManualSyncOutcome>.value(ManualSyncOutcome.completed),
        ),
      );
      expect(focusCalls, 1);
    });
  });

  group('settingsCliFlag（动作的可选开关参数）', () {
    test('与 config set 的布尔同一张表；缺省 false', () {
      for (final String raw in <String>['true', '1', 'YES', ' on ']) {
        expect(settingsCliFlag(<String, String>{'wait': raw}, 'wait'), isTrue);
      }
      for (final String raw in <String>['false', '0', 'no', 'OFF']) {
        expect(settingsCliFlag(<String, String>{'wait': raw}, 'wait'), isFalse);
      }
      expect(settingsCliFlag(const <String, String>{}, 'wait'), isFalse);
    });

    test('不认识的值 FormatException（控制通道 400），不静默当 false', () {
      expect(
        () => settingsCliFlag(<String, String>{'dry_run': 'maybe'}, 'dry_run'),
        throwsFormatException,
      );
    });
  });
}
