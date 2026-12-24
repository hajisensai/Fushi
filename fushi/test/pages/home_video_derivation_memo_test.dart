// 视频库页的派生记忆化必须真的命中：没有输入变化的重建一次都不重算。
//
// 上锁过滤此前每次 build 都新建一份列表，而下游每一级（筛选 / 折叠 / 继续观看 / 最近
// 添加）都按这份列表的身份记忆——于是整页记忆化全部落空，每帧对全库重算 4–6 次。
// 这里数 [DerivationMemo.debugComputeCount]，并反过来钉住：口径一变（上锁 / 解锁）、
// 库里一变，页面照样跟上。
import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/media/video/video_library_memo.dart';
import 'package:fushi/src/media/video/video_library_section.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/home_tab.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/home_video_page.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/platform/platform_services.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_anki_repository.dart';
import '../helpers/shell_layout.dart';
import '../helpers/shell_tab.dart';
import '../helpers/test_platform_services.dart';

void main() {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late FushiDatabase db;
  late AppModel appModel;
  late PlatformServices platformServices;
  late ValueNotifier<MediaVisibility> visibility;

  /// 「影片1号」上锁时的口径。
  late MediaVisibility v1Locked;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    LocaleSettings.setLocale(AppLocale.zhCn);
    showShellTabForTest(HomeTab.video);
    dir = Directory.systemTemp.createTempSync('fushi_video_memo');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async => dir.path,
    );
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    platformServices = testPlatformServices();
    appModel = AppModel(platformServices)
      ..wireDatabaseForTesting(db)
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: dir);
    visibility = ValueNotifier<MediaVisibility>(MediaVisibility.nothingLocked);
    for (int i = 0; i < 6; i++) {
      await db.upsertVideoBook(
        VideoBooksCompanion(
          bookUid: Value<String>('video/v$i'),
          title: Value<String>('影片$i号'),
          videoPath: Value<StoredPath?>(rootRegistry.toStored('/abs/v$i.mp4')),
          // 首页「最近添加」行按入库窗口收：用现在的时刻。
          importedAt: Value<int>(DateTime.now().millisecondsSinceEpoch - i),
        ),
      );
    }
    await db.setMediaLocked(TagHostKind.video, 'video/v1', true);
    v1Locked = await MediaVisibility.load(db);
  });

  tearDown(() async {
    visibility.dispose();
    await db.close();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<void> settle(WidgetTester tester) async {
    for (int i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pumpPage(
    WidgetTester tester,
    VideoLibrarySection section,
  ) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          platformServicesProvider.overrideWithValue(platformServices),
          ankiRepositoryProvider.overrideWithValue(FakeAnkiRepository()),
          appProvider.overrideWith((Ref ref) => appModel),
        ],
        child: TranslationProvider(
          child: ValueListenableBuilder<MediaVisibility>(
            valueListenable: visibility,
            builder: (BuildContext _, MediaVisibility value, Widget? child) =>
                MediaVisibilityScope(visibility: value, child: child!),
            child: MaterialApp(
              theme: gridShellTheme(),
              home: Scaffold(
                body: HomeVideoPage(
                  repo: VideoBookRepository(db),
                  section: section,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await settle(tester);
  }

  Future<int> computesOver(WidgetTester tester, int frames) async {
    final State<StatefulWidget> state = tester.state(
      find.byType(HomeVideoPage),
    );
    final int before = DerivationMemo.debugComputeCount;
    for (int i = 0; i < frames; i++) {
      // ignore: invalid_use_of_protected_member
      state.setState(() {});
      await tester.pump();
    }
    return DerivationMemo.debugComputeCount - before;
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  }

  for (final VideoLibrarySection section in <VideoLibrarySection>[
    VideoLibrarySection.home,
    VideoLibrarySection.series,
    VideoLibrarySection.allVideos,
  ]) {
    testWidgets('${section.name}：没有输入变化的重建不重算任何派生', (
      WidgetTester tester,
    ) async {
      await pumpPage(tester, section);
      expect(find.textContaining('影片1号'), findsWidgets);
      expect(await computesOver(tester, 10), 0);

      // 有上锁条目时同样只在口径换代时重筛一次，之后不再重算。
      visibility.value = v1Locked;
      await settle(tester);
      expect(await computesOver(tester, 10), 0);
      await unmount(tester);
    });
  }

  testWidgets('上锁 / 解锁立刻反映到墙上；新入库的条目照常出现', (WidgetTester tester) async {
    await pumpPage(tester, VideoLibrarySection.allVideos);
    expect(find.textContaining('影片1号'), findsWidgets);

    visibility.value = v1Locked;
    await settle(tester);
    expect(find.textContaining('影片1号'), findsNothing);
    expect(find.textContaining('影片2号'), findsWidgets);

    visibility.value = MediaVisibility.all;
    await settle(tester);
    expect(find.textContaining('影片1号'), findsWidgets);

    unawaited(
      db.upsertVideoBook(
        VideoBooksCompanion(
          bookUid: const Value<String>('video/new'),
          title: const Value<String>('新入库影片'),
          videoPath: Value<StoredPath?>(rootRegistry.toStored('/abs/new.mp4')),
          importedAt: Value<int>(DateTime.now().millisecondsSinceEpoch),
        ),
      ),
    );
    await settle(tester);
    expect(find.textContaining('新入库影片'), findsWidgets);
    await unmount(tester);
  });
}
