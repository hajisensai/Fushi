import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/home_tab.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/src/media/video/cover_ui/disc_format_badge.dart';
import 'package:fushi/src/media/video/video_specs_providers.dart';
import 'package:fushi/src/media/video/video_specs_service.dart';
import 'package:fushi_engine/media/video/disc/disc_format.dart';
import 'package:fushi_engine/media/video/video_duration_probe.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi/src/media/video/video_library_section.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/home_video_page.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/platform/platform_services.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_anki_repository.dart';
import '../helpers/pump_real_until.dart';
import '../helpers/shell_tab.dart';
import '../helpers/test_platform_services.dart';

/// 开着 4K 筛选的视频库页不在用户眼前时（被盖住 / 切走 tab / 退到后台）：不再出队探测、
/// 不重筛；回到眼前时补齐（`isShownToUser` 的约定，BUG-4895）。真页面 + 真规格服务 +
/// 真文件，只有探测器是假的。
void main() {
  setUp(() => showShellTabForTest(HomeTab.video));

  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  late Directory pathProviderDir;
  setUpAll(() {
    pathProviderDir = Directory.systemTemp.createTempSync('fushi_disc_spec_pp');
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
    try {
      pathProviderDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  late FushiDatabase db;
  late PreferencesRepository prefs;
  late PlatformServices platformServices;
  late FakeAnkiRepository ankiRepository;
  late AppModel appModel;
  late Directory storeDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    LocaleSettings.setLocale(AppLocale.zhCn);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    // 「全部视频」默认只看散片；这里把散片 / 合集都放出来。
    await prefs.setVideoAllSeriesFilterName('all');
    storeDir = Directory.systemTemp.createTempSync('fushi_disc_spec');
    platformServices = testPlatformServices();
    ankiRepository = FakeAnkiRepository();
    appModel = AppModel(platformServices)
      ..wireDatabaseForTesting(db)
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: storeDir);
  });

  tearDown(() async {
    await db.close();
    if (storeDir.existsSync()) storeDir.deleteSync(recursive: true);
  });

  Widget buildApp(
    VideoLibrarySection section, {
    List<Override> overrides = const <Override>[],
  }) => ProviderScope(
    overrides: <Override>[
      ...overrides,
      platformServicesProvider.overrideWithValue(platformServices),
      ankiRepositoryProvider.overrideWithValue(ankiRepository),
      appProvider.overrideWith((ref) => appModel),
      discFormatResolverProvider.overrideWithValue(
        DiscFormatResolver(
          readFormat: (String root) async => p.basename(root).contains('UHD')
              ? DiscFormat.uhdBluray
              : DiscFormat.bluray,
        ),
      ),
    ],
    child: TranslationProvider(
      child: MaterialApp(
        home: Scaffold(
          body: HomeVideoPage(repo: VideoBookRepository(db), section: section),
        ),
      ),
    ),
  );

  Future<void> pumpSection(
    WidgetTester tester,
    VideoLibrarySection section, {
    List<Override> overrides = const <Override>[],
  }) async {
    tester.view.physicalSize = const Size(1280, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(buildApp(section, overrides: overrides));
    await tester.pumpAndSettle();
  }

  Future<void> seedVideo(String uid, String title, String path) =>
      db.upsertVideoBook(
        VideoBooksCompanion(
          bookUid: Value<String>(uid),
          title: Value<String>(title),
          videoPath: Value<StoredPath?>(rootRegistry.toStored(path)),
          importedAt: Value<int>(DateTime(2026, 1, 4).millisecondsSinceEpoch),
        ),
      );

  /// 开筛选面板，点一下「规格」组里的 [label]，再关掉。
  Future<void> togglePanel(WidgetTester tester, String label) async {
    await tester.tap(
      find.byKey(const ValueKey<String>('video-library-filter-button')),
    );
    await tester.pumpAndSettle();
    final Finder section = find.byKey(
      const ValueKey<String>('video_filter_panel_spec'),
    );
    expect(section, findsOneWidget, reason: '「规格」组在看完状态之后');
    await tester.tap(find.descendant(of: section, matching: find.text(label)));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
  }

  Finder cards() => find.byWidgetPredicate(
    (Widget w) =>
        w.key is ValueKey<String> &&
        RegExp(
          r'^home_video_video/f\d+$',
        ).hasMatch((w.key! as ValueKey<String>).value),
    skipOffstage: false,
  );

  /// 12 个真文件，开着 4K 筛选，头两个正在探（卡在 gate 上）。
  Future<_Run> filtering(WidgetTester tester) async {
    final List<String> started = <String>[];
    final Completer<void> gate = Completer<void>();
    final VideoSpecsService service = VideoSpecsService(
      db,
      probe: (String path) async {
        started.add(path);
        await gate.future;
        return const VideoProbeFacts(
          video: VideoStreamFacts(width: 3840, height: 2160),
        );
      },
    );
    addTearDown(service.dispose);
    for (int i = 0; i < _files; i++) {
      final File file = File(p.join(storeDir.path, 'f$i.mkv'))
        ..writeAsStringSync('x');
      await seedVideo('video/f$i', '片 $i', file.path);
    }
    await pumpSection(
      tester,
      VideoLibrarySection.allVideos,
      overrides: <Override>[videoSpecsProvider.overrideWithValue(service)],
    );
    await togglePanel(tester, t.video_filter_spec_4k);
    await pumpRealUntil(tester, () => started.length == 2, what: '头两个开始探');
    expect(cards(), findsNothing);
    return (started: started, gate: gate, service: service);
  }

  /// 不在眼前时放行探测：在跑的两个可以收尾，不再起新的，也不重筛。
  Future<void> expectIdleWhileHidden(WidgetTester tester, _Run run) async {
    run.gate.complete();
    bool drained = false;
    unawaited(run.service.drain().then((_) => drained = true));
    // 屏障：drain 完 = 没有在跑也没有在排的探测；要是还在出队，它会一直等到全部探完。
    await pumpRealUntil(
      tester,
      () => drained,
      what: '在跑的探测收尾',
      pumpStep: const Duration(milliseconds: 20),
    );
    await tester.pump();
    expect(run.started.length, 2, reason: '看不见时不再出队');
    expect(cards(), findsNothing, reason: '看不见时不重筛');
  }

  Future<void> expectCatchesUp(WidgetTester tester, _Run run) async {
    await pumpRealUntil(
      tester,
      () => cards().evaluate().length == _files,
      what: '露出来后探完并全部上墙',
      pumpStep: const Duration(milliseconds: 20),
    );
    expect(run.started.toSet(), hasLength(_files));
  }

  testWidgets('BUG-6483 被不透明路由盖住：停止出队与重筛，露出来补齐', (WidgetTester tester) async {
    final _Run run = await filtering(tester);
    final NavigatorState navigator = tester.state(find.byType(Navigator).first);
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => const ColoredBox(color: Color(0xFF000000)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await expectIdleWhileHidden(tester, run);
    navigator.pop();
    await tester.pumpAndSettle();
    await expectCatchesUp(tester, run);
  });

  testWidgets('BUG-6483 切走 tab：停止出队与重筛，切回来补齐', (WidgetTester tester) async {
    final _Run run = await filtering(tester);
    homeShellTabNotifier.value = HomeTab.home;
    await expectIdleWhileHidden(tester, run);
    homeShellTabNotifier.value = HomeTab.video;
    await expectCatchesUp(tester, run);
  });

  testWidgets('BUG-6483 退到后台：停止出队与重筛，回前台补齐', (WidgetTester tester) async {
    final _Run run = await filtering(tester);
    void to(AppLifecycleState state) =>
        tester.binding.handleAppLifecycleStateChanged(state);
    addTearDown(() => to(AppLifecycleState.resumed));
    to(AppLifecycleState.inactive);
    to(AppLifecycleState.hidden);
    await expectIdleWhileHidden(tester, run);
    to(AppLifecycleState.inactive);
    to(AppLifecycleState.resumed);
    await expectCatchesUp(tester, run);
  });
}

const int _files = 12;

typedef _Run = ({
  List<String> started,
  Completer<void> gate,
  VideoSpecsService service,
});
