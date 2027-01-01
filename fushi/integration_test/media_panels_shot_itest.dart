/// 漫画 / 视频 / 音乐侧板（导航、设置、统计、队列）的真 app 画面证据：逐块打开、逐页签
/// 截图。素材全部现场生成且静音；漫画是本地书，没有「章节」段（章节只属于在线条目）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show FlutterExceptionHandler;
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/reader/manga_fushi_page.dart';
import 'package:fushi/src/media/music/music_output_backend.dart';
import 'package:fushi/src/media/video/video_import_dialog.dart'
    show singleVideoBookUid;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/home_video_page.dart'
    show openLocalVideoBook;
import 'package:fushi/src/pages/implementations/music/music_playback_panels.dart';
import 'package:fushi/src/pages/implementations/video_fushi_page.dart';
import 'package:fushi/src/reader/reader_desktop_chrome.dart';
import 'package:fushi/src/reader/reader_panel_chrome_kit.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/ffmpeg_backend.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:window_manager/window_manager.dart';

import 'helpers/generate_test_image.dart';
import 'helpers/library_fixture.dart';
import 'helpers/observe_capture.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    '漫画 / 视频 / 音乐侧板逐页签截图',
    timeout: const Timeout(Duration(minutes: 8)),
    (WidgetTester tester) async {
      final FlutterExceptionHandler? onError = FlutterError.onError;
      await launchFushiTestApp();
      final bool home = await waitForHome(tester);
      FlutterError.onError = onError;
      expect(home, isTrue);
      final AppModel appModel = await readyAppModel(tester);
      final Size sizeBefore = await windowManager.getSize();
      final String localeBefore = appModel.appLocale.toLanguageTag();
      final bool floatingBefore = appModel.prefsRepo.mangaChromeFloating;
      final Directory dir = Directory.systemTemp.createTempSync('panel_shot_');
      await windowManager.setSize(const Size(1440, 920));
      await appModel.setAppLocale('zh-CN');
      await appModel.prefsRepo.setMangaChromeFloating(false);
      await tester.pump(const Duration(seconds: 3));
      try {
        // 只重截其中几块时：PANEL_SHOT_ONLY=video,music。
        final List<String> only =
            (Platform.environment['PANEL_SHOT_ONLY'] ?? 'manga,video,music')
                .split(',');
        if (only.contains('manga')) {
          await _shootManga(tester, appModel, dir);
        }
        if (only.contains('video')) {
          await _shootVideo(tester, appModel, dir);
        }
        if (only.contains('music')) {
          await _shootMusic(tester, appModel, dir);
        }
      } finally {
        await appModel.musicHost.musicSession.engine.pause();
        await appModel.prefsRepo.setMangaChromeFloating(floatingBefore);
        await appModel.setAppLocale(localeBefore);
        await windowManager.setSize(sizeBefore);
      }
    },
  );
}

Future<void> _shootManga(
  WidgetTester tester,
  AppModel appModel,
  Directory dir,
) async {
  const int pageCount = 12;
  const TestImageGenerator gen = TestImageGenerator();
  final Directory images = Directory(p.join(dir.path, 'manga', 'images'))
    ..createSync(recursive: true);
  final List<String> names = <String>[
    for (int i = 1; i <= pageCount; i++) 'p${'$i'.padLeft(3, '0')}.png',
  ];
  for (int i = 0; i < pageCount; i++) {
    File(
      p.join(images.path, names[i]),
    ).writeAsBytesSync(gen.pngBytes(width: 400, height: 600, seed: i + 1));
  }
  File(p.join(dir.path, 'manga', 'manga.json')).writeAsStringSync(
    jsonEncode(<String, Object?>{
      'pages': <Map<String, Object?>>[
        for (final String name in names)
          <String, Object?>{
            'url': name,
            'width': 400,
            'height': 600,
            'blocks': <Object?>[],
          },
      ],
    }),
  );
  const String bookKey = 'panel-shot-manga';
  await appModel.database.insertEpubBook(
    EpubBooksCompanion.insert(
      bookKey: bookKey,
      title: 'テスト漫画 第1巻',
      epubPath: 'manga.json',
      extractDir: rootRegistry.toStored(p.join(dir.path, 'manga')),
      chapterCount: pageCount,
      chaptersJson: '[]',
      importedAt: DateTime.now().millisecondsSinceEpoch,
      format: const Value<String>('manga'),
    ),
  );
  final NavigatorState nav = appModel.navigatorKey.currentState!;
  unawaited(
    nav.push(
      adaptivePageRoute<void>(
        context: nav.context,
        builder: (BuildContext context) => const FushiAppUiScaleNeutralizer(
          child: MangaFushiPage(item: null, bookKey: bookKey),
        ),
      ),
    ),
  );
  await _until(
    tester,
    () => find
        .byKey(const ValueKey<String>('manga_content_ready'))
        .evaluate()
        .isNotEmpty,
  );
  await _settle(tester);
  for (final (String name, String button) in const <(String, String)>[
    ('1-manga-nav', 'manga_reader_page_grid_button'),
    ('1-manga-settings', 'manga_reader_settings_button'),
    ('1-manga-stats', 'manga_reader_statistics_button'),
  ]) {
    _press(tester, ValueKey<String>(button));
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.byType(ReaderPanelHeader), findsWidgets, reason: name);
    await _shootTabs(tester, name);
    Navigator.of(tester.element(find.byType(ReaderPanelHeader).first)).pop();
    await _settle(tester);
  }
  nav.pop();
  await _settle(tester);
}

Future<void> _shootVideo(
  WidgetTester tester,
  AppModel appModel,
  Directory dir,
) async {
  final String path = p.join(dir.path, 'panel-shot.mp4');
  final File meta = File(p.join(dir.path, 'chapters.txt'))
    ..writeAsStringSync(
      ';FFMETADATA1\n${<String>[
        for (final (int i, String title) in <String>['アバン', 'オープニング', 'Aパート', 'Bパート', 'エンディング'].indexed) '[CHAPTER]\nTIMEBASE=1/1\nSTART=${i * 12}\nEND=${(i + 1) * 12}\ntitle=$title\n',
      ].join()}',
    );
  final FfmpegRunResult made = await resolveFfmpegBackend().run(<String>[
    '-y',
    ...<String>['-f', 'lavfi', '-i', 'testsrc2=size=1280x720:rate=24'],
    ...<String>['-f', 'lavfi', '-i', 'anullsrc=r=44100:cl=mono'],
    ...<String>['-i', meta.path, '-map_metadata', '2', '-map_chapters', '2'],
    ...<String>['-map', '0:v', '-map', '1:a', '-t', '60'],
    ...<String>['-c:v', 'mpeg4', '-q:v', '5', '-c:a', 'aac', path],
  ], const Duration(seconds: 120));
  if (!made.isSuccess) fail('ffmpeg 生成素材失败: ${made.failureSummary}');
  final VideoBookRepository repo = VideoBookRepository(appModel.database);
  final String uid = singleVideoBookUid(path);
  await repo.database.upsertVideoBook(
    VideoBooksCompanion(
      bookUid: Value(uid),
      title: const Value('テスト動画 第1話'),
      videoPath: Value(rootRegistry.toStored(path)),
    ),
  );
  final BuildContext context = appModel.navigatorKey.currentState!.context;
  if (!context.mounted) fail('navigator context unmounted');
  unawaited(openLocalVideoBook(context: context, repo: repo, bookUid: uid));
  await _until(tester, () => find.byType(VideoFushiPage).evaluate().isNotEmpty);
  final VideoFushiTestHooks hooks =
      tester.state<State<VideoFushiPage>>(find.byType(VideoFushiPage))
          as VideoFushiTestHooks;
  await _until(
    tester,
    () => hooks.debugPositionMs != null && hooks.debugChapterCount > 0,
  );
  await _settle(tester);
  hooks.debugShowChapterPanel();
  await _settle(tester);
  expect(tester.takeException(), isNull);
  await _shootTabs(tester, '2-video-chapters');
  for (final String id in <String>['settings', 'statistics']) {
    tester
        .widget<ReaderPanelSwitcherRail>(find.byType(ReaderPanelSwitcherRail))
        .switcher
        .onSelect(id);
    await _settle(tester);
    expect(tester.takeException(), isNull);
    await _shootTabs(tester, '2-video-$id');
  }
  hooks.debugHideSidePanel();
  await _settle(tester);
  appModel.navigatorKey.currentState!.pop();
  await _settle(tester);
}

Future<void> _shootMusic(
  WidgetTester tester,
  AppModel appModel,
  Directory dir,
) async {
  final String path = p.join(dir.path, 'silence.flac');
  final FfmpegRunResult made = await resolveFfmpegBackend().run(<String>[
    ...<String>['-y', '-f', 'lavfi', '-i', 'anullsrc=r=44100:cl=stereo'],
    ...<String>['-t', '180', path],
  ], const Duration(seconds: 60));
  if (!made.isSuccess) fail('ffmpeg 生成素材失败: ${made.failureSummary}');
  await appModel.musicHost.musicSession.engine.playQueue(<MusicPlayItem>[
    for (int i = 1; i <= 8; i++)
      MusicPlayItem(
        trackUid: 'panel-shot-$i',
        path: path,
        title: 'テスト曲 $i',
        artist: 'テスト歌手',
        album: 'テストアルバム',
        durationMs: 180000,
      ),
  ], startIndex: 2);
  await _settle(tester);
  debugPrint('[media-panels] 队列已开始播放');
  final BuildContext context = appModel.navigatorKey.currentState!.context;
  if (!context.mounted) fail('navigator context unmounted');
  unawaited(
    showMusicPlaybackPanel(
      context,
      host: appModel.musicHost,
      prefs: appModel.prefsRepo,
      initial: kMusicPanelQueue,
    ),
  );
  await _settle(tester);
  expect(tester.takeException(), isNull);
  await _shootTabs(tester, '3-music-queue');
  tester
      .widget<ReaderPanelSwitcherRail>(find.byType(ReaderPanelSwitcherRail))
      .switcher
      .onSelect(kMusicPanelSound);
  await _settle(tester);
  await _shootTabs(tester, '3-music-sound');
  Navigator.of(tester.element(find.byType(ReaderPanelHeader).first)).pop();
  await _settle(tester);
}

/// 直接调 [key] 那枚按钮自己的点按回调（不走坐标点击）。
void _press(WidgetTester tester, Key key) {
  final Finder root = find.byKey(key);
  expect(root, findsWidgets, reason: '$key');
  final Finder candidates = find.descendant(
    of: root.first,
    matching: find.byWidgetPredicate(
      (Widget w) =>
          (w is InkResponse && w.onTap != null) ||
          (w is GestureDetector && w.onTap != null) ||
          (w is ButtonStyleButton && w.onPressed != null) ||
          (w is IconButton && w.onPressed != null),
    ),
    matchRoot: true,
  );
  expect(candidates, findsWidgets, reason: '$key 没有可按的控件');
  switch (tester.widget(candidates.first)) {
    case InkResponse(:final GestureTapCallback? onTap):
      onTap!();
    case GestureDetector(:final GestureTapCallback? onTap):
      onTap!();
    case ButtonStyleButton(:final VoidCallback? onPressed):
      onPressed!();
    case IconButton(:final VoidCallback? onPressed):
      onPressed!();
  }
}

/// 不等动画停：曲子在放时画面一直有动画，`pumpAndSettle` 永远等不到头。
Future<void> _shootTabs(WidgetTester tester, String panel) async {
  final Finder tabs = find.byWidgetPredicate(
    (Widget w) => w is ReaderPanelTabs,
  );
  if (tabs.evaluate().isEmpty) {
    expect(
      (await captureFlutterFrame(tester, panel, settle: false)).saved,
      isTrue,
    );
    return;
  }
  final int count = tester
      .widget<ReaderPanelTabs<dynamic>>(tabs.first)
      .tabs
      .length;
  for (int i = 0; i < count; i++) {
    final dynamic w = tester.widget(tabs.first);
    // ignore: avoid_dynamic_calls
    Function.apply(w.onChanged as Function, <Object?>[w.tabs[i].value]);
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(
      (await captureFlutterFrame(tester, '$panel-$i', settle: false)).saved,
      isTrue,
    );
  }
}

Future<void> _until(WidgetTester tester, bool Function() ready) async {
  for (int i = 0; i < 120 && !ready(); i++) {
    await tester.pump(const Duration(milliseconds: 250));
  }
  expect(ready(), isTrue, reason: '30 秒内没等到页面就绪');
}

Future<void> _settle(WidgetTester tester) async {
  for (int i = 0; i < 15; i++) {
    await tester
        .pump(const Duration(milliseconds: 100))
        .timeout(
          const Duration(seconds: 20),
          onTimeout: () {
            // 先打日志再失败：收尾动作也可能等帧，失败信息会被它拖住。
            final SchedulerBinding scheduler = SchedulerBinding.instance;
            final String state =
                '20 秒没出帧：phase=${scheduler.schedulerPhase} '
                'framesEnabled=${scheduler.framesEnabled} '
                'scheduled=${scheduler.hasScheduledFrame} '
                'lifecycle=${scheduler.lifecycleState} '
                'exception=${tester.takeException()}';
            debugPrint('[media-panels] $state');
            fail(state);
          },
        );
  }
}
