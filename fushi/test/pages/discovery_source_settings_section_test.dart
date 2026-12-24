import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/src/media/discovery/media_discovery_source.dart';
import 'package:fushi_engine/media/torrent/bt_site_config.dart';
import 'package:fushi/src/media/discovery/opds_server_config.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/bt_site_preferences.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/discovery_source_settings_section.dart';

import '../helpers/test_platform_services.dart';
import '../helpers/glass_unwrap.dart';

/// 「发现来源」开关区：它是 `discovery_disabled_sources` 这个偏好的**唯一** UI，
/// 所以断言必须落到偏好本身（写穿），而不是 widget 的局部状态。
void main() {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  late Directory pathProviderDir;
  setUpAll(() {
    pathProviderDir = Directory.systemTemp.createTempSync(
      'fushi_discovery_settings_pp',
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async => pathProviderDir.path,
    );
  });
  tearDownAll(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    if (pathProviderDir.existsSync()) {
      pathProviderDir.deleteSync(recursive: true);
    }
  });

  late FushiDatabase db;
  late PreferencesRepository prefs;
  late Directory storeDir;
  late AppModel appModel;

  setUp(() async {
    db = FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    storeDir = Directory.systemTemp.createTempSync('fushi_discovery_settings');
    appModel = AppModel(testPlatformServices())
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: storeDir);
  });

  tearDown(() async {
    // prefs 归 AppModel 处置（ProviderScope 拆除时 AppModel.dispose 会 dispose
    // 它）；这里再 dispose 一次会撞 ChangeNotifier 的「已释放」断言。
    await db.close();
    if (storeDir.existsSync()) storeDir.deleteSync(recursive: true);
  });

  Widget harness() => ProviderScope(
    overrides: <Override>[appProvider.overrideWith((Ref ref) => appModel)],
    child: MaterialApp(
      theme: ThemeData(useMaterial3: true),
      home: Scaffold(
        body: SizedBox(
          width: 560,
          child: SingleChildScrollView(
            child: const DiscoverySourceSettingsSection(),
          ),
        ),
      ),
    ),
  );

  testWidgets(
    'lists every registered built-in discovery source, all on by default',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(harness());
      await tester.pumpAndSettle();

      // 遍历运行期注册表，不抄第二份 id 清单：新加一个 adapter 自动出现在这里。
      final List<MediaDiscoverySource> sources =
          appModel.discoveryHost.mediaDiscoveryService.sources;
      expect(sources, isNotEmpty);
      // Fushi 不内置任何 BT 站：注册表里不该再有旧的 nyaa / sukebei 内置源。
      expect(
        sources.map((MediaDiscoverySource s) => s.id),
        isNot(anyOf(contains('nyaa'), contains('sukebei'))),
      );
      for (final MediaDiscoverySource source in sources) {
        final Finder row = find.byKey(
          ValueKey<String>('discovery-source-${source.id}'),
        );
        expect(row, findsOneWidget, reason: 'missing row for ${source.id}');
        await tester.ensureVisible(row);
        await tester.pumpAndSettle();
        expect(
          tester.widget<SwitchListTile>(glassUnwrap<SwitchListTile>(row)).value,
          isTrue,
          reason: '${source.id} default',
        );
      }
    },
  );

  testWidgets('用户自配的 OPDS 服务器不进这一区（它自己带 enabled，两套开关会两头对不上）', (
    WidgetTester tester,
  ) async {
    // 在这里关掉只影响聚合扇出：OPDS 配置区仍显示「启用」、单选仍能用；
    // 反过来在配置区关掉，源直接离开注册表，停用清单里那条 id 就成了
    // 再没有 UI 能清的垃圾。分界同视频域的自配 Torznab。
    await prefs.setDiscoveryOpdsServers(<OpdsServerConfig>[
      OpdsServerConfig(
        id: 'srv',
        name: 'My Shelf',
        catalogUrl: Uri.parse('https://books.example.com/opds'),
      ),
    ]);
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();

    // 前提：这台服务器确实已经在运行期注册表里（否则这条断言是空转）。
    expect(
      appModel.discoveryHost.mediaDiscoveryService.sources.where(
        (MediaDiscoverySource s) => s.isUserConfigured,
      ),
      hasLength(1),
    );
    expect(
      find.byKey(const ValueKey<String>('discovery-source-opds-srv')),
      findsNothing,
    );
    // 内置源仍在。
    final MediaDiscoverySource builtin = appModel
        .discoveryHost
        .mediaDiscoveryService
        .sources
        .firstWhere((MediaDiscoverySource s) => !s.isUserConfigured);
    expect(
      find.byKey(ValueKey<String>('discovery-source-${builtin.id}')),
      findsOneWidget,
    );
  });

  testWidgets('用户添加的 BT 站不进这一区（启停在 BT 站设置区那条记录上）', (WidgetTester tester) async {
    await prefs.setBtSites(<BtSiteConfig>[
      BtSiteConfig(
        id: 'site1',
        baseUrl: Uri.parse('https://bt.example.com'),
        format: BtSiteFormat.nyaa,
        domains: const <BtSiteDomain>{BtSiteDomain.manga},
        nyaaCategories: const <BtSiteDomain, String>{BtSiteDomain.manga: '3_1'},
      ),
    ]);
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();

    // 前提：站点确实已作为自配源进了运行期注册表。
    expect(
      appModel.discoveryHost.mediaDiscoveryService.sources
          .where((MediaDiscoverySource s) => s.id == 'bt-site1')
          .single
          .isUserConfigured,
      isTrue,
    );
    expect(
      find.byKey(const ValueKey<String>('discovery-source-bt-site1')),
      findsNothing,
    );
  });

  testWidgets('toggling a source writes through to the shared preference', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();

    final String sourceId = appModel.discoveryHost.mediaDiscoveryService.sources
        .firstWhere((MediaDiscoverySource s) => !s.isUserConfigured)
        .id;
    final Finder row = find.byKey(
      ValueKey<String>('discovery-source-$sourceId'),
    );
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();

    // 停用清单是**唯一**状态：开关写的就是发现页聚合读的那个偏好。
    expect(
      appModel.discoveryHost.discoveryDisabledSourceIds,
      contains(sourceId),
    );
    expect(prefs.discoveryDisabledSources.split(','), contains(sourceId));
    expect(
      tester.widget<SwitchListTile>(glassUnwrap<SwitchListTile>(row)).value,
      isFalse,
    );

    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(
      appModel.discoveryHost.discoveryDisabledSourceIds,
      isNot(contains(sourceId)),
    );
    expect(
      tester.widget<SwitchListTile>(glassUnwrap<SwitchListTile>(row)).value,
      isTrue,
    );
  });

  testWidgets('停用清单被整表换掉（切配置 / 同步设置）时开关跟着变', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();
    final String sourceId = appModel.discoveryHost.mediaDiscoveryService.sources
        .firstWhere((MediaDiscoverySource s) => !s.isUserConfigured)
        .id;
    final Finder row = find.byKey(
      ValueKey<String>('discovery-source-$sourceId'),
    );
    bool shown() =>
        tester.widget<SwitchListTile>(glassUnwrap<SwitchListTile>(row)).value;
    expect(shown(), isTrue);

    // 只写偏好，不经发现域的写口（它才会发自己的通知）。
    await prefs.setDiscoveryDisabledSources(sourceId);
    await tester.pumpAndSettle();
    expect(shown(), isFalse);
  });
}
