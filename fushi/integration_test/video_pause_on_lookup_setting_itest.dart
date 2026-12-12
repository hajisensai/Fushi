// BUG-5934 真机取证：视频页查词遵守「查词时暂停」。
//
// 这一跑证明什么：在真 Windows runner 上（真 media_kit 播放器、真 WebView2 弹窗）
// seed 带 sidecar 字幕的视频 + 生成词典 → 开播放页 → 起播 →
// 1. 开关关：`debugLookupAt`（与字幕 overlay 点字同一条 `_lookupAt`）查词，弹窗出词条后
//    视频仍在播、播放头继续走；Esc 关弹窗后照常播。
// 2. 开关开：同样查词，视频暂停、播放头不动；Esc 关弹窗后续播。
// 开关原值在 finally 里还原。
//
// 运行（视频 media_kit 需 DWM 窗，必须 -Visible）：
//   fushi/ 下 .\tool\run_windows_itest.ps1 integration_test/video_pause_on_lookup_setting_itest.dart -Visible
import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart'
    show LogicalKeyboardKey, PhysicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/media/video/video_import_dialog.dart'
    show singleVideoBookUid;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart'
    show DictionaryPopupWebView, DictionaryPopupWebViewState;
import 'package:fushi/src/pages/implementations/video_fushi_page.dart'
    show VideoFushiPage, VideoFushiTestHooks;
import 'package:fushi_core/fushi_core.dart'
    show StoredPath, VideoBooksCompanion, rootRegistry;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit_video/media_kit_video.dart' show Video;

import 'helpers/focus_driver.dart';
import 'helpers/library_fixture.dart';
import 'helpers/media_fixtures.dart';
import 'helpers/observe_capture.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

const String _kSentence = '猫がいる';

void _note(String message) => debugPrint('[pause-probe] $message');

Future<Directory> _fixturesDir() async {
  const String testRoot = String.fromEnvironment('FUSHI_TEST_ROOT');
  final Directory dir = testRoot.isEmpty
      ? await Directory.systemTemp.createTemp('fushi_fixtures_')
      : Directory('$testRoot${Platform.pathSeparator}fixtures');
  await dir.create(recursive: true);
  return dir;
}

/// 播种一条 40s 视频 + 同名 sidecar .srt，每条 cue 都含生成词典里有的「猫」。
Future<String> _seedVideoWithSrt(VideoBookRepository repo) async {
  final Directory dir = await _fixturesDir();
  const String title = 'pause-on-lookup';
  final String videoPath = '${dir.path}${Platform.pathSeparator}$title.mp4';
  final File videoFile = await generateTestVideo(
    outPath: videoPath,
    duration: const Duration(seconds: 40),
  );
  final StringBuffer srt = StringBuffer();
  for (int i = 0; i < 19; i++) {
    final int start = i * 2000 + 200;
    final int end = start + 1700;
    String ts(int ms) {
      final Duration d = Duration(milliseconds: ms);
      String two(int n) => n.toString().padLeft(2, '0');
      return '00:${two(d.inMinutes)}:${two(d.inSeconds % 60)},'
          '${(ms % 1000).toString().padLeft(3, '0')}';
    }

    srt.write('${i + 1}\n${ts(start)} --> ${ts(end)}\n$_kSentence\n\n');
  }
  await File(
    '${dir.path}${Platform.pathSeparator}$title.srt',
  ).writeAsString(srt.toString());
  final String bookUid = singleVideoBookUid(videoFile.path);
  await repo.database.upsertVideoBook(
    VideoBooksCompanion(
      bookUid: Value<String>(bookUid),
      title: const Value<String>(title),
      videoPath: Value<StoredPath?>(
        rootRegistry.toStored(videoFile.absolute.path),
      ),
    ),
  );
  return bookUid;
}

/// 有词条的那层弹窗 WebView（DOM 里 `.entry` 数 > 0）。
Future<bool> _popupHasEntries(WidgetTester tester) async {
  for (int i = 0; i < 80; i++) {
    await tester.pump(const Duration(milliseconds: 250));
    for (final Element e
        in find
            .byType(DictionaryPopupWebView, skipOffstage: false)
            .evaluate()) {
      final DictionaryPopupWebViewState s =
          (e as StatefulElement).state as DictionaryPopupWebViewState;
      final Object? raw = await s.debugEval(
        "(window.__fushiRoot || document).querySelectorAll('.entry').length",
      );
      if (raw != null && (int.tryParse(raw.toString()) ?? 0) > 0) return true;
    }
  }
  return false;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('视频查词遵守「查词时暂停」（BUG-5934）', (WidgetTester tester) async {
    final ReaderFushiSource source = ReaderFushiSource.instance;
    bool? original;
    try {
      await launchFushiTestApp();
      expect(await waitForHome(tester), isTrue, reason: '主页应在 90s 内出现');
      await tester.pump(const Duration(seconds: 2));

      final AppModel appModel = await readyAppModel(tester);
      expect(await seedDictionary(tester), isTrue, reason: '生成词典须装上');
      original = source.pauseOnLookup;
      _note('pauseOnLookup original=$original');
      final VideoBookRepository repo = VideoBookRepository(appModel.database);
      final String uid = await _seedVideoWithSrt(repo);

      final NavigatorState navigator = tester.state<NavigatorState>(
        find.byType(Navigator).first,
      );
      unawaited(
        navigator.push<void>(
          MaterialPageRoute<void>(
            builder: (_) => VideoFushiPage(bookUid: uid, repo: repo),
          ),
        ),
      );
      VideoFushiTestHooks hooks() =>
          tester.state<State<VideoFushiPage>>(find.byType(VideoFushiPage))
              as VideoFushiTestHooks;
      for (int i = 0; i < 80; i++) {
        await tester.pump(const Duration(milliseconds: 250));
        if (find.byType(Video).evaluate().isNotEmpty &&
            find.byType(VideoFushiPage).evaluate().isNotEmpty &&
            hooks().debugPositionMs != null) {
          break;
        }
      }
      expect(find.byType(Video), findsOneWidget, reason: '播放页应在 20s 内就绪');
      for (int i = 0; i < 40 && hooks().debugCueCount == 0; i++) {
        await tester.pump(const Duration(milliseconds: 250));
      }
      _note('cueCount=${hooks().debugCueCount}');

      Future<bool> waitPlaying(bool want) async {
        for (int i = 0; i < 40; i++) {
          if (hooks().debugIsPlaying == want) return true;
          await tester.pump(const Duration(milliseconds: 250));
        }
        return hooks().debugIsPlaying == want;
      }

      Future<void> closePopupWithEsc() async {
        final FocusDriver driver = FocusDriver(tester);
        await driver.requestFocusInside(find.byType(Video));
        await tester.sendKeyEvent(
          LogicalKeyboardKey.escape,
          physicalKey: PhysicalKeyboardKey.escape,
        );
        await tester.pump(const Duration(seconds: 1));
        expect(
          find.byType(VideoFushiPage),
          findsOneWidget,
          reason: 'Esc 只该关弹窗，不该退出播放页',
        );
      }

      // ── 1. 开关关：查词不暂停 ─────────────────────────────────────────
      await source.setPauseOnLookup(value: false);
      await hooks().debugSeekMs(1000);
      await hooks().debugPlay();
      expect(await waitPlaying(true), isTrue, reason: '前提：视频在播');
      await tester.pump(const Duration(seconds: 1));
      await hooks().debugLookupAt(_kSentence, 0);
      expect(await _popupHasEntries(tester), isTrue, reason: '弹窗应出词条');
      final int offStart = hooks().debugPositionMs ?? 0;
      await tester.pump(const Duration(seconds: 2));
      final int offEnd = hooks().debugPositionMs ?? 0;
      final bool offPlaying = hooks().debugIsPlaying;
      _note(
        'OFF popup open: playing=$offPlaying '
        'position $offStart -> $offEnd (+${offEnd - offStart} ms)',
      );
      await captureFlutterFrame(tester, '01-off-popup-open');
      await tester.pump(const Duration(seconds: 2));
      await captureFlutterFrame(tester, '01b-off-popup-open-later');
      expect(offPlaying, isTrue, reason: '开关关着：查词不该暂停');
      expect(offEnd - offStart, greaterThan(1000), reason: '播放头应继续走');
      await closePopupWithEsc();
      final bool offAfterClose = hooks().debugIsPlaying;
      _note('OFF after Esc: playing=$offAfterClose');
      expect(offAfterClose, isTrue, reason: '关弹窗后照常播');

      // ── 2. 开关开：查词暂停，关弹窗续播 ───────────────────────────────
      await source.setPauseOnLookup(value: true);
      await hooks().debugSeekMs(1000);
      expect(await waitPlaying(true), isTrue, reason: '前提：视频在播');
      await tester.pump(const Duration(seconds: 1));
      await hooks().debugLookupAt(_kSentence, 0);
      expect(await _popupHasEntries(tester), isTrue, reason: '弹窗应出词条');
      expect(await waitPlaying(false), isTrue, reason: '开关开着：查词应暂停');
      final int onStart = hooks().debugPositionMs ?? 0;
      await tester.pump(const Duration(seconds: 2));
      final int onEnd = hooks().debugPositionMs ?? 0;
      _note(
        'ON popup open: playing=${hooks().debugIsPlaying} '
        'position $onStart -> $onEnd (+${onEnd - onStart} ms)',
      );
      await captureFlutterFrame(tester, '02-on-popup-open');
      expect(onEnd - onStart, lessThan(300), reason: '暂停时播放头不该走');
      await closePopupWithEsc();
      final bool resumed = await waitPlaying(true);
      _note('ON after Esc: playing=$resumed');
      await captureFlutterFrame(tester, '03-on-after-close');
      expect(resumed, isTrue, reason: '关弹窗后应续播');

      // ── 3. 再关一次开关查词（热槽已用过）：弹窗在视频播放时是否真的画出来 ──
      // 第 1 段的帧里弹窗只有外框没有词条：区分「首个弹窗还没画完」与「视频在播时
      // 弹窗 WebView 不刷新」。连抓几帧看词条是否出现。
      await source.setPauseOnLookup(value: false);
      await hooks().debugSeekMs(1000);
      expect(await waitPlaying(true), isTrue, reason: '前提：视频在播');
      await tester.pump(const Duration(seconds: 1));
      await hooks().debugLookupAt(_kSentence, 0);
      expect(await _popupHasEntries(tester), isTrue, reason: '弹窗应出词条');
      for (int i = 1; i <= 3; i++) {
        await tester.pump(const Duration(seconds: 1));
        _note(
          'OFF#2 +${i}s: playing=${hooks().debugIsPlaying} '
          'position=${hooks().debugPositionMs}',
        );
        await captureFlutterFrame(tester, '04-off2-popup-${i}s');
      }
      expect(hooks().debugIsPlaying, isTrue, reason: '开关关着：查词不该暂停');
      await closePopupWithEsc();
      _note('PASS');
    } finally {
      if (original != null) await source.setPauseOnLookup(value: original);
    }
  });
}
