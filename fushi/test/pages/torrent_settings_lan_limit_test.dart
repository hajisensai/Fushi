// 「限速也作用于局域网」开关的 app 侧守卫。
//
// 两件必须守住的事：
//  1. 限速输入框下方那句说明**随开关变化**。开关打开后，「不作用于局域网」
//     就是一句和实际行为相反的假话；界面绝不能写假话。
//  2. 开关的值真的从 QbConnectionConfig 流到 EmbeddedTorrentHost.applyLimits
//     （AppModel 那一段是纯 native 下发，widget 测不到，用源码守卫兜）。

import 'dart:io';

import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/download_center_host.dart';
import 'package:fushi_engine/media/torrent/anime_download_config.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/pages/implementations/torrent_settings_section.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:fushi/src/models/preferences_repository.dart';

import '../helpers/source_guard.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/theme_fixture.dart';
import '../helpers/memory_prefs.dart';
import '../support/fake_qb_connection_config_pref.dart';

class _TestAppModel extends AppModel {
  _TestAppModel(this._config) : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
  }

  QbConnectionConfig _config;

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

/// prefs 未初始化的裸 AppModel：下载配置只在内存里记住，不落盘、不碰 native。
class _TestDownloadCenter extends DownloadCenterHost {
  _TestDownloadCenter(this._owner) : super(_owner);

  final _TestAppModel _owner;

  @override
  Future<void> setQbConnectionConfig(QbConnectionConfig? config) async {
    if (config != null) _owner._config = config;
  }
}

/// [_TestAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _TestAppModelPrefs extends PreferencesRepository
    with FakeQbConnectionConfigPref {
  _TestAppModelPrefs(super.base, this._app) : super.sharing();

  final _TestAppModel _app;

  @override
  QbConnectionConfig? get fakeQbConnectionConfig => _app._config;
}

Future<Widget> _harness(WidgetTester tester, QbConnectionConfig config) async {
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
  final AppModel appModel = _TestAppModel(config)
    ..themeNotifier = themeNotifier;
  // 页面读模块可见性等偏好：生产只在初始化完成后可达，那时偏好已装载。
  await wireMemoryPrefs(appModel, tester: tester, db: db);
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
      home: Scaffold(
        body: SizedBox(
          width: 900,
          child: SingleChildScrollView(child: TorrentSettingsSection()),
        ),
      ),
    ),
  );
}

const QbConnectionConfig _embedded = QbConnectionConfig(
  backend: QbConnectionConfig.backendEmbedded,
  downloadLimitKbps: 512,
);

void main() {
  const String exempt =
      'Does not apply within your local network; LAN transfers always run at '
      'full speed.';
  const String included = 'Also applies within your local network.';

  testWidgets('tracker subscription controls show the configured default URL', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1000, 3200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await _harness(tester, _embedded));
    await tester.pumpAndSettle();

    expect(find.text('Tracker subscription'), findsOneWidget);
    expect(
      find.text('Automatically add subscription trackers to new downloads'),
      findsOneWidget,
    );
    expect(find.text('https://cf.trackerslist.com/best.txt'), findsOneWidget);
    expect(find.text('Fetch trackers'), findsOneWidget);
  });

  testWidgets('开关关闭时说明写「不作用于局域网」', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await _harness(tester, _embedded));
    await tester.pumpAndSettle();

    expect(find.text(exempt), findsWidgets);
    expect(find.text(included), findsNothing);
  });

  testWidgets('开关打开时说明翻成「同时作用于局域网」，绝不留下假话', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      await _harness(tester, _embedded.copyWith(limitLocalPeers: true)),
    );
    await tester.pumpAndSettle();

    expect(find.text(included), findsWidgets);
    // 这条是整个文案改动的靶心：开关开着还显示「不作用于局域网」= 界面撒谎。
    expect(
      find.text(exempt),
      findsNothing,
      reason: 'helper must not assert LAN is exempt while the toggle is on',
    );
  });

  testWidgets('开关默认关，且渲染出来了', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await _harness(tester, _embedded));
    await tester.pumpAndSettle();

    expect(find.text('Apply limits to LAN peers'), findsOneWidget);
    expect(
      find.text(
        'Off by default: transfers with peers on your local network '
        'ignore the limits above.',
      ),
      findsOneWidget,
      reason: '副标题要讲清默认行为，用户才知道翻开关会改变什么',
    );
  });

  test('AppModel 把 limitLocalPeers 透传给 EmbeddedTorrentHost.applyLimits', () {
    // 源码守卫：这段是纯 native 下发（要真 DLL + 真局域网 peer 才看得见效果），
    // widget/单测都探不到。少了这一行，用户翻开关就完全没反应，而且**没有任何
    // 其它测试会红**——所以这条守卫是必要的，不是凑数。
    // BUG-5071 起下发序列收进 EmbeddedTorrentHostClient.postConfig（app 与无头服务端
    // 共用）；BUG-6236 起整套是一条命令：AppModel →
    // postConfig → _applyConfig 命令 → 工作 isolate 里的 EmbeddedTorrentHost.applyConfig
    // → applyLimits，各环各钉一处。
    final File f = File('lib/src/models/download_center_host.dart');
    expect(f.existsSync(), isTrue, reason: 'run from the fushi/ package root');
    final String app = maskComments(f.readAsStringSync());
    expect(
      methodBody(
        app,
        'void _applyEmbeddedTorrentLimits(QbConnectionConfig? config)',
      ),
      contains('host.postConfig(effectiveTorrentConfig(config))'),
      reason: 'AppModel must still apply limits to the embedded host',
    );
    final String client = maskComments(
      File(
        '../packages/fushi_engine/lib/media/torrent/'
        'embedded_torrent_host_client.dart',
      ).readAsStringSync(),
    );
    expect(
      methodBody(client, 'void postConfig(QbConnectionConfig config'),
      contains('_applyConfig(config,'),
      reason: 'postConfig 必须把整套配置作为一条命令投给工作 isolate',
    );
    final int command = client.indexOf(
      'EmbeddedTorrentCommand<void> _applyConfig(',
    );
    expect(command, greaterThanOrEqualTo(0), reason: '缺 _applyConfig 命令');
    expect(
      client.substring(command, client.indexOf(';', command)),
      contains('s.host.applyConfig(config,'),
      reason: '工作 isolate 里必须调 EmbeddedTorrentHost.applyConfig',
    );
    final String host = maskComments(
      File(
        '../packages/fushi_engine/lib/media/torrent/'
        'embedded_torrent_host.dart',
      ).readAsStringSync(),
    );
    final String apply = methodBody(
      host,
      'void applyConfig(QbConnectionConfig config',
    );
    final int call = apply.indexOf('applyLimits(');
    expect(call, greaterThanOrEqualTo(0), reason: 'applyConfig 必须下发限速');
    expect(
      apply.substring(call, apply.indexOf(');', call)),
      contains('limitLocalPeers: config.limitLocalPeers'),
      reason: 'the LAN toggle must reach native, or it silently does nothing',
    );
  });
}
