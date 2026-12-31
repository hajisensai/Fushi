// 高级制卡提交后马上关窗（#5991 / #6088）：视频宿主的真 app 取证。
//
// 视频比阅读器多一层资源：句子音频与画面要从播放中的媒体裁，窗口先走之后弹窗 WebView 和
// 媒体会话必须留到引擎接管为止。断言落在成卡上：图片与句子音频都真的传进了假 Anki。
//
//   4a. 还在问 Anki 查重时就点 × 关窗：卡照样制成，媒体齐全；
//   4b. 写卡被扣住：窗口自己先关，关掉查词弹窗、退出播放页之后卡仍落地，媒体齐全。
//
// 跑法：`.\tool\run_windows_itest.ps1 integration_test/advanced_mining_dismiss_video_test.dart -Visible`。
import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_import_dialog.dart'
    show singleVideoBookUid;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart'
    show DictionaryPopupWebViewState;
import 'package:fushi/src/pages/implementations/video_fushi_page.dart'
    show VideoFushiPage, VideoFushiTestHooks;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/advanced_mining_driver.dart';
import 'helpers/focus_driver.dart';
import 'helpers/library_fixture.dart';
import 'helpers/media_fixtures.dart';
import 'support/fake_ankiconnect.dart';
import 'support/fake_ankiconnect_setup.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

Future<String> _seedVideo(VideoBookRepository repo) async {
  const String testRoot = String.fromEnvironment('FUSHI_TEST_ROOT');
  final Directory dir = testRoot.isEmpty
      ? await Directory.systemTemp.createTemp('fushi_fixtures_')
      : Directory('$testRoot${Platform.pathSeparator}fixtures');
  await dir.create(recursive: true);
  const String title = 'advanced-dismiss';
  final String base = '${dir.path}${Platform.pathSeparator}$title';
  final File video = await generateTestVideo(
    outPath: '$base.mp4',
    duration: const Duration(seconds: 6),
  );
  await File('$base.srt').writeAsString(
    '1\n00:00:00,500 --> 00:00:02,500\n猫がいる\n\n'
    '2\n00:00:02,600 --> 00:00:04,800\n犬が寝ている\n',
  );
  final String uid = singleVideoBookUid(video.path);
  await repo.database.upsertVideoBook(
    VideoBooksCompanion(
      bookUid: Value(uid),
      title: const Value(title),
      videoPath: Value(rootRegistry.toStored(video.absolute.path)),
    ),
  );
  return uid;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    '视频高级制卡：提交后关窗，媒体保留到制完',
    timeout: const Timeout(Duration(minutes: 15)),
    (WidgetTester tester) async {
      final FlutterExceptionHandler? testErrorHandler = FlutterError.onError;
      await launchFushiTestApp();
      final bool homeReady = await waitForHome(tester);
      FlutterError.onError = testErrorHandler;
      expect(homeReady, isTrue, reason: '主页应出现');
      final AppModel appModel = await enableFocusNavigation(tester);
      await seedTermDictionary(tester, const <String, String>{
        '猫': 'ねこ',
        '犬': 'いぬ',
      });
      final FakeAnkiConnect anki = await FakeAnkiConnect.start();
      addTearDown(anki.close);
      await configureFakeAnkiConnect(tester, anki);
      final VideoBookRepository repo = VideoBookRepository(appModel.database);
      final String uid = await _seedVideo(repo);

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
      final AdvancedMiningDriver mining = AdvancedMiningDriver(tester, anki);
      VideoFushiTestHooks hooks() =>
          tester.state<State<VideoFushiPage>>(find.byType(VideoFushiPage))
              as VideoFushiTestHooks;
      await mining.until(
        () =>
            find.byType(VideoFushiPage).evaluate().isNotEmpty &&
            hooks().debugPositionMs != null &&
            hooks().debugCueCount > 0,
        '播放页与字幕应就绪',
        limit: const Duration(seconds: 60),
      );
      await hooks().debugPause();

      void expectCard(Map<String, Object?> note, String word, String sentence) {
        expect(noteField(note, 'Expression'), word);
        expect(noteField(note, 'Sentence'), contains(sentence));
        final Map<String, Object?> fields =
            note['fields']! as Map<String, Object?>;
        final String picture = '${fields['Picture']}';
        final String audio = '${fields['SentenceAudio']}';
        expect(picture, contains('<img'), reason: '画面应随卡落地');
        expect(audio, contains('[sound:'), reason: '句子音频应随卡落地');
        for (final RegExpMatch m in RegExp(
          r'src="([^"]+)"|\[sound:([^\]]+)\]',
        ).allMatches('$picture$audio')) {
          final String name = m.group(1) ?? m.group(2)!;
          final File media = File(
            '${anki.mediaDirPath}${Platform.pathSeparator}$name',
          );
          expect(media.existsSync(), isTrue, reason: '$name 应已传进 Anki');
          expect(media.lengthSync(), greaterThan(0), reason: '$name 不能是空的');
        }
      }

      Future<void> cleanUp() async {
        if (mining.dialogOpen) {
          Navigator.of(tester.element(AdvancedMiningDriver.dialog)).pop();
          await tester.pump(const Duration(seconds: 1));
        }
        anki.notes.clear();
        await tester.pump(const Duration(seconds: 1));
      }

      final ScenarioLog log = ScenarioLog();
      await log.run('4a 查重途中 × 关窗，媒体保留到制完', () async {
        await hooks().debugSeekMs(1200);
        await tester.pump(const Duration(seconds: 1));
        await hooks().debugLookupAt('猫がいる', 0);
        final DictionaryPopupWebViewState popup = await mining.popupFor('猫');
        await mining.openDialog(popup);
        final FakeAnkiHold hold = anki.holdNext('canAddNotesWithErrorDetail');
        await mining.confirmInto(hold);
        await mining.dismiss(AdvancedMiningDismissal.closeButton);
        expect(anki.notes, isEmpty, reason: '关窗那一刻卡还没制完');
        expect(popup.mounted, isTrue, reason: '宿主接管前弹窗 WebView 不能拆');
        hold.release();
        expectCard((await mining.landed(1)).single, '猫', '猫がいる');
      }, cleanUp: cleanUp);

      await log.run('4b 写卡未完就退出播放页，卡与媒体仍落地', () async {
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await hooks().debugSeekMs(3200);
        await tester.pump(const Duration(seconds: 1));
        await hooks().debugLookupAt('犬が寝ている', 0);
        final DictionaryPopupWebViewState popup = await mining.popupFor('犬');
        await mining.openDialog(popup);
        final FakeAnkiHold hold = anki.holdNext('addNote');
        await mining.confirm();
        await mining.until(() => !mining.dialogOpen, '接管后窗口应自己关');
        expect(anki.notes, isEmpty, reason: '窗口关掉时卡还没制完');
        await mining.until(() => hold.arrived, 'addNote 应送到假 Anki');
        navigator.popUntil((Route<void> r) => r.isFirst);
        await mining.until(
          () => find.byType(VideoFushiPage).evaluate().isEmpty,
          '播放页应已退出',
        );
        expect(anki.notes, isEmpty);
        hold.release();
        expectCard((await mining.landed(1)).single, '犬', '犬が寝ている');
      }, cleanUp: cleanUp);
      log.finish();
    },
  );
}
