/// 首页 / 视频库 / 书架只订自己画面用到的 AppModel 状态：别处改一个无关偏好，这三页一个
/// 组件都不重建；改了它们用到的，照样当场重建。
///
/// 数的是框架实际重建的元素个数（[debugOnRebuildDirtyWidget]），不是耗时。
library;

import 'dart:io';

import 'package:drift/drift.dart' show Batch, Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/src/leaderboard/leaderboard_service.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/home_tab.dart';
import 'package:fushi/src/models/home_widget_layout.dart';
import 'package:fushi/src/models/library_grid_columns.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/home_dashboard_page.dart';
import 'package:fushi/src/pages/implementations/home_video_page.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_history_page.dart';
import 'package:fushi/src/pages/implementations/tag_filter_sheet.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/stats/study_goal_record.dart';
import 'package:fushi/src/sync/remote_book_client.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/stats/study_goal_language.dart'
    show StudyGoalUnitChoice;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/book_stream_overrides.dart';
import '../helpers/fake_anki_repository.dart';
import '../helpers/shell_layout.dart';
import '../helpers/shell_tab.dart';
import '../helpers/shortcut_scope.dart';
import '../helpers/test_platform_services.dart';

typedef Change = Future<void> Function();

const int _kBooks = 120;

/// 互不成系列（书架不会把它们归成一组）。
String _bookTitle(int i) => '${String.fromCharCode(0x4e00 + i * 37)}の本';
const int _kVideos = 120;

void main() {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();
  const MethodChannel pathProvider = MethodChannel(
    'plugins.flutter.io/path_provider',
  );

  late Directory root;
  late FushiDatabase db;
  late PreferencesRepository prefs;
  late AppModel appModel;

  setUp(() async {
    root = Directory.systemTemp.createTempSync('fushi_rebuild_scope');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      pathProvider,
      (MethodCall call) async => root.path,
    );
    SharedPreferences.setMockInitialValues(<String, Object>{});
    LocaleSettings.setLocale(AppLocale.zhCn);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    appModel = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db)
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: root)
      ..forwardPreferenceChangesForTesting()
      ..populateLanguages()
      ..populateMediaTypes()
      ..populateMediaSources();
  });

  tearDown(() async {
    await db.close();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(pathProvider, null);
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 上封面解码句柄可能还没放，临时目录留给系统清理。
    }
  });

  List<MediaItem> books() => <MediaItem>[
    for (int i = 0; i < _kBooks; i++)
      MediaItem(
        mediaIdentifier: ReaderFushiSource.mediaIdentifierFor('b$i'),
        title: _bookTitle(i),
        mediaTypeIdentifier: ReaderFushiSource.instance.mediaType.uniqueKey,
        mediaSourceIdentifier: ReaderFushiSource.instance.uniqueKey,
        position: i.isEven ? 5 : 0,
        duration: 10,
        canDelete: false,
        canEdit: true,
      ),
  ];

  Future<void> seedBooks() => db.batch((Batch b) {
    for (int i = 0; i < _kBooks; i++) {
      b.insert(
        db.epubBooks,
        EpubBooksCompanion.insert(
          uid: Value<String>('u$i'),
          bookKey: 'b$i',
          title: _bookTitle(i),
          epubPath: '${root.path}/b$i.epub',
          extractDir: rootRegistry.toStored(root.path),
          chapterCount: 1,
          chaptersJson: '["a"]',
          importedAt: i,
        ),
      );
    }
  });

  Future<void> seedVideos() => db.batch((Batch b) {
    for (int i = 0; i < _kVideos; i++) {
      b.insert(
        db.videoBooks,
        VideoBooksCompanion.insert(
          bookUid: 'video/v$i',
          title: 'Show $i',
          videoPath: rootRegistry.toStored('${root.path}/v$i.mkv'),
          importedAt: Value<int>(1700000000000 + i),
        ),
      );
    }
  });

  Future<void> pumpPage(WidgetTester tester, Widget page) async {
    tester.view.physicalSize = const Size(1400, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          platformServicesProvider.overrideWithValue(appModel.platformServices),
          ankiRepositoryProvider.overrideWithValue(FakeAnkiRepository()),
          appProvider.overrideWith((Ref ref) => appModel),
          completedEpubBookKeysOneShotOverride(),
          fushiBooksProvider.overrideWith((ref, language) async => books()),
          srtBooksProvider.overrideWith((ref) async => const <SrtBook>[]),
          bookLastReadAtProvider.overrideWith(
            (ref) async => const <String, int>{},
          ),
          epubBookUidByKeyProvider.overrideWith(
            (ref) async => const <String, String>{},
          ),
          selectedTagIdsProvider.overrideWith((ref) => const <int>{}),
          leaderboardServiceProvider.overrideWith(
            (Ref _) => LeaderboardService(
              database: () => db,
              supportRoot: () async => root,
              profileId: () async => 1,
              httpClientFactory: () async => throw StateError('no network'),
            ),
          ),
        ],
        child: TranslationProvider(
          child: withShortcutScope(
            MaterialApp(
              theme: gridShellTheme(),
              home: Scaffold(body: page),
            ),
          ),
        ),
      ),
    );
    for (int i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  }

  /// 做完 [change] 后，[page] 的 State 有没有重建、整棵树一共重建了多少个元素。
  Future<({bool page, int total, Map<String, int> byType})> rebuildsAfter(
    WidgetTester tester,
    Type page,
    Future<void> Function() change,
  ) async {
    int notifies = 0;
    void onNotify() => notifies++;
    appModel.addListener(onNotify);
    int total = 0;
    bool pageRebuilt = false;
    final Map<String, int> byType = <String, int>{};
    debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
      // Riverpod 每次刷新 provider 都标脏它自己（子树不变，不往下重建），不是界面重建。
      if (e.widget is UncontrolledProviderScope) return;
      total++;
      pageRebuilt = pageRebuilt || e.widget.runtimeType == page;
      byType.update(
        '${e.widget.runtimeType}',
        (int n) => n + 1,
        ifAbsent: () => 1,
      );
    };
    try {
      await change();
      await tester.pump();
      await tester.pump();
    } finally {
      debugOnRebuildDirtyWidget = null;
      appModel.removeListener(onNotify);
    }
    expect(notifies, greaterThan(0), reason: '这次写入没有触发 AppModel 广播，测了个空');
    return (page: pageRebuilt, total: total, byType: byType);
  }

  Future<void> expectUnrelatedIgnored(
    WidgetTester tester,
    Type page,
    String label,
  ) async {
    final result = await rebuildsAfter(
      tester,
      page,
      () => prefs.setMangaPanelNavigation(!prefs.mangaPanelNavigation),
    );
    debugPrint('REBUILD $label unrelated pref -> ${result.total}');
    expect(result.byType, isEmpty, reason: '无关偏好不该让 $label 重建任何组件');
  }

  /// 整表换代（切配置 / 导入设置 / 恢复备份走的同一条路）：值一项没变也要重建。
  Future<void> replaceSnapshot() =>
      prefs.refreshFromDb(PrefsSnapshotCause.profileSwitch);

  /// 重新开库：偏好仓库换了一代，值全都一样。画着旧一代的页面也要重建。
  Future<void> reopenPrefs() async {
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    appModel
      ..wirePreferencesForTesting(prefs)
      ..notifyListeners();
  }

  Future<void> expectEachRebuilds(
    WidgetTester tester,
    Type page,
    Map<String, Change> changes,
  ) async {
    final List<String> stale = <String>[];
    for (final MapEntry<String, Change> e in changes.entries) {
      final result = await rebuildsAfter(tester, page, e.value);
      if (!result.page) stale.add(e.key);
      // 收尾：这次改动引起的动画 / 重取不算进下一项。
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
    }
    expect(stale, isEmpty, reason: '改了这些后 $page 没有重建，会停在旧值');
  }

  testWidgets('首页', (WidgetTester tester) async {
    await pumpPage(
      tester,
      HomeDashboardPage(videoRepo: VideoBookRepository(db)),
    );
    await expectUnrelatedIgnored(tester, HomeDashboardPage, 'home');
    await expectEachRebuilds(tester, HomeDashboardPage, <String, Change>{
      '功能模块': () => appModel.setModuleEnabled(ModuleId.games, false),
      '布局': () => prefs.setHomeWidgetLayout(
        const HomeWidgetLayout(wide: <HomeWidgetItem>[]),
      ),
      '面板': () => prefs.setHomeDashboardPanels('{"tracking":"hidden"}'),
      '新手引导卡': () => prefs.setOnboardingHomeCardDismissed(value: true),
      '新手引导完成': () => prefs.setOnboardingFinished(value: false),
      '学习目标': () => prefs.setStudyGoalDailyMinutes(77),
      '今日主目标': () => prefs.setHomeTodayMainGoal('goal-x'),
      '今日翻页': () => prefs.setHomeTodayPageGoal('goal-y'),
      '今日滑动范围': () => prefs.setHomeTodaySwipeGoals(
        StudyGoalSwipeScope.values.firstWhere(
          (StudyGoalSwipeScope v) => v != prefs.homeTodaySwipeGoals,
        ),
      ),
      '今日版式': () => prefs.setHomeTodayLayout(
        StudyGoalTodayLayout.values.firstWhere(
          (StudyGoalTodayLayout v) => v != prefs.homeTodayLayout,
        ),
      ),
      '阅读量单位': () => prefs.setReadingGoalTextUnit(
        StudyGoalUnitChoice.values.firstWhere(
          (StudyGoalUnitChoice v) => v != prefs.readingGoalTextUnit,
        ),
      ),
      '默认内容语言': () => prefs.setDefaultContentLanguage('en'),
      '每日起点': () => prefs.setStatDayResetHour(prefs.statDayResetHour + 1),
      '服务器继续': () => prefs.setAudiobookshelfShowInHome(true),
      '切换配置': replaceSnapshot,
    });
    await unmount(tester);
  });

  testWidgets('视频库', (WidgetTester tester) async {
    showShellTabForTest(HomeTab.video);
    await seedVideos();
    await pumpPage(tester, HomeVideoPage(repo: VideoBookRepository(db)));
    await expectUnrelatedIgnored(tester, HomeVideoPage, 'video');
    await expectEachRebuilds(tester, HomeVideoPage, <String, Change>{
      '显示远端条目': () => prefs.setShowRemoteEntries(!prefs.showRemoteEntries),
      '每行数量': () => prefs.setLibraryGridColumns(
        LibraryGridDomain.video,
        WindowSizeClass.expanded,
        5,
      ),
      '功能模块': () => appModel.setModuleEnabled(ModuleId.services, false),
      '排序方式': () => prefs.setVideoSortModeName('title'),
      '手动顺序': () => prefs.setLibraryManualOrder('video', '["x"]'),
      '系列归属筛选': () => prefs.setVideoAllSeriesFilterName('all'),
      '切换配置': replaceSnapshot,
      '重新开库': reopenPrefs,
    });
    await unmount(tester);
  });

  testWidgets('书架', (WidgetTester tester) async {
    await seedBooks();
    await pumpPage(
      tester,
      ReaderFushiHistoryPage(
        remoteBookSourcesLoader: () async => const <RemoteBookClient>[],
      ),
    );
    await expectUnrelatedIgnored(tester, ReaderFushiHistoryPage, 'shelf');
    await expectEachRebuilds(tester, ReaderFushiHistoryPage, <String, Change>{
      '显示远端条目': () => prefs.setShowRemoteEntries(!prefs.showRemoteEntries),
      '每行数量': () => prefs.setLibraryGridColumns(
        LibraryGridDomain.books,
        WindowSizeClass.expanded,
        5,
      ),
      '功能模块': () => appModel.setModuleEnabled(ModuleId.ai, false),
      '排序方式': () => prefs.setShelfSortModeName('title'),
      '手动顺序': () => prefs.setLibraryManualOrder('book', '["x"]'),
      '阅读状态筛选': () => prefs.setShelfReadStatusFilterName('reading'),
      '切换配置': replaceSnapshot,
    });
    await unmount(tester);
  });
}
