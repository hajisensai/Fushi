import 'dart:async';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/download_center_host.dart';
import 'package:fushi_engine/media/torrent/anime_download_config.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/pages/implementations/download_backend_setup_dialog.dart';
import 'package:fushi/src/pages/implementations/torrent_settings_section.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:fushi/src/models/preferences_repository.dart';

import '../helpers/test_platform_services.dart';
import '../helpers/glass_unwrap.dart';
import '../helpers/theme_fixture.dart';
import '../helpers/memory_prefs.dart';
import '../support/fake_qb_connection_config_pref.dart';

/// 下载后端的**呈现顺序**与**配置引导**。
///
/// 断言的是真实渲染：段的先后用两个标签的实际横坐标比，不是「字符串存在」——
/// 把两段调换回去，本文件必须红。
/// [_TestAppModel] 的下载中心：配置只记在模型上（不落盘），就绪判据与启动是替身。
class _TestDownloadCenter extends DownloadCenterHost {
  _TestDownloadCenter(this._owner) : super(_owner);

  final _TestAppModel _owner;

  @override
  Future<void> setQbConnectionConfig(QbConnectionConfig? config) async {
    _owner.saved = config;
    if (config != null) _owner._config = config;
  }

  @override
  Future<void> reloadVideoDownloadPipelineRuntime() async =>
      _owner.pipelineReloads++;

  @override
  bool get supportsEmbeddedTorrent => true;

  @override
  bool get isEmbeddedTorrentReady => _owner.embeddedReady;

  @override
  bool get isEmbeddedTorrentRuntimeAvailable => _owner.embeddedRuntime;

  @override
  Future<void> ensureDownloadCenterRunning() async {
    _owner.serviceStartRequests++;
    final Completer<void>? pending = _owner.serviceStart;
    if (pending != null) await pending.future;
  }

  @override
  String get downloadSaveRoot => _owner.saveRoot;
}

class _TestAppModel extends AppModel {
  _TestAppModel({
    required QbConnectionConfig config,
    this.embeddedReady = true,
    this.embeddedRuntime = true,
  }) : _config = config,
       super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
  }

  QbConnectionConfig _config;

  /// 下载服务已备好内置引擎路径（= 可接任务）。
  bool embeddedReady;

  /// 本次安装的 DLL 能加载（与服务起没起无关）。
  final bool embeddedRuntime;

  /// 引导补起下载服务的次数；[serviceStart] 非 null 时启动挂在它上面。
  int serviceStartRequests = 0;
  Completer<void>? serviceStart;
  final String saveRoot = r'D:\downloads';

  /// 引导点「完成」时写进来的配置（断言真的落到了 AppModel）。
  QbConnectionConfig? saved;
  int pipelineReloads = 0;

  @override
  Locale get appLocale => const Locale('en', 'US');

  @override
  PackageInfo get packageInfo => PackageInfo(
    appName: 'Fushi',
    packageName: 'jp.fushi.test',
    version: '1.0.0',
    buildNumber: '1',
  );

  @override
  DownloadCenterHost createDownloadCenter() => _TestDownloadCenter(this);

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _TestAppModelPrefs
            ? prefsRepo
            : _TestAppModelPrefs(prefsRepo, this),
      );
}

/// [_TestAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _TestAppModelPrefs extends PreferencesRepository
    with FakeQbConnectionConfigPref {
  _TestAppModelPrefs(super.base, this._app) : super.sharing();

  final _TestAppModel _app;

  @override
  QbConnectionConfig? get fakeQbConnectionConfig => _app._config;
}

Future<Widget> _harness(
  WidgetTester tester,
  _TestAppModel appModel,
  Widget child, {
  bool scrollable = true,
}) async {
  // 页面读模块可见性等偏好：生产只在初始化完成后可达，那时偏好已装载。
  await ensureMemoryPrefs(appModel, tester: tester);
  final FushiDatabase db = FushiDatabase.forTesting(
    DatabaseConnection(NativeDatabase.memory()),
  );
  final ThemeNotifier themeNotifier = ThemeNotifier(db, () => const TextTheme())
    ..loadFromPrefsSnapshot(<String, String>{
      'design_system': PrefCodec.encode('material'),
      'app_theme_key': PrefCodec.encode('system-theme'),
      'brightness_mode': PrefCodec.encode('system'),
      'custom_theme_seed': PrefCodec.encode(0xFF1F4959),
    });
  appModel.themeNotifier = themeNotifier;
  addTearDown(() async {
    themeNotifier.dispose();
    await db.close();
  });

  return ProviderScope(
    overrides: <Override>[appProvider.overrideWith((Ref ref) => appModel)],
    child: MaterialApp(
      theme: ThemeData(
        useMaterial3: true,
        platform: TargetPlatform.android,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF386A58)),
      ),
      // 对话框走 Center：AlertDialog 自带 IntrinsicWidth，套进滚动视图会去问
      // FushiSegmentedStrip 的 LayoutBuilder 要固有高度而炸掉（生产路径是
      // showAppDialog，本来就不在滚动视图里）。
      home: Scaffold(
        body: SizedBox(
          width: 900,
          child: scrollable
              ? SingleChildScrollView(child: child)
              : Center(child: child),
        ),
      ),
    ),
  );
}

/// 两个后端标签的实际横坐标：内置引擎必须在外接 qb 左边。
void _expectEmbeddedRendersFirst(WidgetTester tester) {
  final Finder embedded = find
      .text(t.video_setting_torrent_backend_embedded)
      .last;
  final Finder qb = find.text(t.video_setting_torrent_backend_qb).last;
  expect(embedded, findsOneWidget);
  expect(qb, findsOneWidget);
  expect(
    tester.getTopLeft(embedded).dx,
    lessThan(tester.getTopLeft(qb).dx),
    reason: '内置引擎是开箱即用的默认后端，必须排在外接 qBittorrent 前面',
  );
}

void main() {
  testWidgets('下载设置：内置引擎段排在外接 qBittorrent 之前', (WidgetTester tester) async {
    final _TestAppModel appModel = _TestAppModel(
      config: const QbConnectionConfig(),
    );
    await tester.pumpWidget(
      await _harness(
        tester,
        appModel,
        const TorrentSettingsSection(embeddedSupportedOverride: true),
      ),
    );
    await tester.pump();
    _expectEmbeddedRendersFirst(tester);
  });

  testWidgets('引导：段序同上，且开屏即停在内置引擎', (WidgetTester tester) async {
    final _TestAppModel appModel = _TestAppModel(
      config: const QbConnectionConfig(),
    );
    await tester.pumpWidget(
      await _harness(
        tester,
        appModel,
        DownloadBackendSetupDialog(
          appModel: appModel,
          embeddedSupportedOverride: true,
        ),
        scrollable: false,
      ),
    );
    await tester.pump();

    _expectEmbeddedRendersFirst(tester);
    // 内置分支渲染的是「下载目录」，不是 qb 地址输入框：证明选中的是内置引擎，
    // 而不是只把标签画在了第一位。
    expect(find.text(appModel.saveRoot), findsOneWidget);
    expect(find.text(t.video_setting_qb_url), findsNothing);
  });

  testWidgets('引导：内置引擎一步落库，无需填任何字段', (WidgetTester tester) async {
    final _TestAppModel appModel = _TestAppModel(
      config: const QbConnectionConfig(),
    );
    await tester.pumpWidget(
      await _harness(
        tester,
        appModel,
        DownloadBackendSetupDialog(
          appModel: appModel,
          embeddedSupportedOverride: true,
        ),
        scrollable: false,
      ),
    );
    await tester.pump();

    await tester.tap(find.widgetWithText(FilledButton, t.dialog_done));
    await tester.pumpAndSettle();

    expect(appModel.saved?.backend, QbConnectionConfig.backendEmbedded);
    expect(
      appModel.pipelineReloads,
      1,
      reason: '后端刚配好，管线 runtime 必须重建，否则仍报「后端未配置」',
    );
  });

  testWidgets('引导：内置引擎运行库缺失时不让「完成」，并说清原因', (WidgetTester tester) async {
    final _TestAppModel appModel = _TestAppModel(
      config: const QbConnectionConfig(),
      embeddedReady: false,
      embeddedRuntime: false,
    );
    await tester.pumpWidget(
      await _harness(
        tester,
        appModel,
        DownloadBackendSetupDialog(
          appModel: appModel,
          embeddedSupportedOverride: true,
        ),
        scrollable: false,
      ),
    );
    await tester.pump();

    expect(find.text(t.download_backend_embedded_unavailable), findsOneWidget);
    final FilledButton done = tester.widget<FilledButton>(
      glassUnwrap<FilledButton>(
        find.widgetWithText(FilledButton, t.dialog_done),
      ),
    );
    expect(done.onPressed, isNull, reason: '缺 DLL 的包配了也下不了，不能让用户以为配好了');
  });

  testWidgets('引导：运行库在而下载服务没起时不报缺运行库，补起服务后可完成', (WidgetTester tester) async {
    // 反馈 cliIUL82nf：服务没起曾被误报成「本次安装缺少内置引擎运行库」。
    final _TestAppModel appModel = _TestAppModel(
      config: const QbConnectionConfig(),
      embeddedReady: false,
    )..serviceStart = Completer<void>();
    await tester.pumpWidget(
      await _harness(
        tester,
        appModel,
        DownloadBackendSetupDialog(
          appModel: appModel,
          embeddedSupportedOverride: true,
        ),
        scrollable: false,
      ),
    );
    await tester.pump();

    expect(appModel.serviceStartRequests, 1, reason: '运行库在就该当场补起下载服务');
    expect(find.text(t.download_backend_embedded_unavailable), findsNothing);
    expect(
      find.text(t.download_backend_embedded_service_starting),
      findsOneWidget,
    );
    FilledButton done() => tester.widget<FilledButton>(
      glassUnwrap<FilledButton>(
        find.widgetWithText(FilledButton, t.dialog_done),
      ),
    );
    expect(done().onPressed, isNull, reason: '服务没备好时推不了任务，不能先让用户「完成」');

    appModel.embeddedReady = true;
    appModel.serviceStart!.complete();
    await tester.pumpAndSettle();

    expect(
      find.text(t.download_backend_embedded_service_starting),
      findsNothing,
    );
    expect(find.text(appModel.saveRoot), findsOneWidget);
    expect(done().onPressed, isNotNull);
  });

  testWidgets('引导：服务补起失败时说「下载服务没有运行」，不说缺运行库', (WidgetTester tester) async {
    final _TestAppModel appModel = _TestAppModel(
      config: const QbConnectionConfig(),
      embeddedReady: false,
    );
    await tester.pumpWidget(
      await _harness(
        tester,
        appModel,
        DownloadBackendSetupDialog(
          appModel: appModel,
          embeddedSupportedOverride: true,
        ),
        scrollable: false,
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.text(t.download_backend_embedded_service_unavailable),
      findsOneWidget,
    );
    expect(find.text(t.download_backend_embedded_unavailable), findsNothing);
  });

  testWidgets('引导：内置引擎已就绪时不再去起服务', (WidgetTester tester) async {
    final _TestAppModel appModel = _TestAppModel(
      config: const QbConnectionConfig(),
    );
    await tester.pumpWidget(
      await _harness(
        tester,
        appModel,
        DownloadBackendSetupDialog(
          appModel: appModel,
          embeddedSupportedOverride: true,
        ),
        scrollable: false,
      ),
    );
    await tester.pump();

    expect(appModel.serviceStartRequests, 0);
  });

  testWidgets('引导：切到外接 qb 后地址是必填项', (WidgetTester tester) async {
    final _TestAppModel appModel = _TestAppModel(
      config: const QbConnectionConfig(),
    );
    await tester.pumpWidget(
      await _harness(
        tester,
        appModel,
        DownloadBackendSetupDialog(
          appModel: appModel,
          embeddedSupportedOverride: true,
        ),
        scrollable: false,
      ),
    );
    await tester.pump();

    await tester.tap(find.text(t.video_setting_torrent_backend_qb).last);
    await tester.pumpAndSettle();

    expect(find.text(t.video_setting_qb_url), findsOneWidget);
    FilledButton done() => tester.widget<FilledButton>(
      glassUnwrap<FilledButton>(
        find.widgetWithText(FilledButton, t.dialog_done),
      ),
    );
    expect(done().onPressed, isNull, reason: '地址空着的 qb 后端连不上');

    await tester.enterText(
      find.byType(TextField).first,
      'http://127.0.0.1:8080',
    );
    await tester.pump();
    expect(done().onPressed, isNotNull);

    await tester.tap(find.widgetWithText(FilledButton, t.dialog_done));
    await tester.pumpAndSettle();
    expect(appModel.saved?.backend, QbConnectionConfig.backendQbittorrent);
    expect(appModel.saved?.baseUrl, 'http://127.0.0.1:8080');
  });

  // 「非空」不是可用地址。qb 用户最常见的手输形式没有 scheme，而后端身份解析
  // （normalizeQbBackendAddress）要求 http/https + 非空 host。用「非空」放行的话，
  // 用户点完「完成」→ 落库 → 调用方解析身份抛 ArgumentError → 被当成「未配置」
  // 再弹一次本对话框，字段原样、没有任何提示，走不出去——正是本对话框要消灭的
  // 那种死路，被以模态弹窗的形式重造一遍。
  testWidgets('引导：缺 scheme 的地址被拒，且当场说明要填什么', (WidgetTester tester) async {
    final _TestAppModel appModel = _TestAppModel(
      config: const QbConnectionConfig(),
    );
    await tester.pumpWidget(
      await _harness(
        tester,
        appModel,
        DownloadBackendSetupDialog(
          appModel: appModel,
          embeddedSupportedOverride: true,
        ),
        scrollable: false,
      ),
    );
    await tester.pump();
    await tester.tap(find.text(t.video_setting_torrent_backend_qb).last);
    await tester.pumpAndSettle();

    FilledButton done() => tester.widget<FilledButton>(
      glassUnwrap<FilledButton>(
        find.widgetWithText(FilledButton, t.dialog_done),
      ),
    );

    for (final String bad in <String>[
      '127.0.0.1:8080',
      'localhost:8080',
      'qb.example.com',
    ]) {
      await tester.enterText(find.byType(TextField).first, bad);
      await tester.pump();
      expect(done().onPressed, isNull, reason: '「$bad」解析不出后端身份，放行就会让用户困在配置引导里');
      expect(
        find.text(t.download_backend_qb_url_invalid),
        findsOneWidget,
        reason: '拒绝必须当场告诉用户该填什么，否则和静默失败无异',
      );
      expect(appModel.saved, isNull, reason: '被拒的地址不得落库');
    }

    // 补全 scheme 后立刻可用，且错误提示消失（不是一直报红）。
    await tester.enterText(
      find.byType(TextField).first,
      'http://127.0.0.1:8080',
    );
    await tester.pump();
    expect(done().onPressed, isNotNull);
    expect(find.text(t.download_backend_qb_url_invalid), findsNothing);
  });
}
