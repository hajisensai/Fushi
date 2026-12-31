// 高级制卡提交后马上关窗（#5991 / #6088）：阅读器宿主的真 app 取证。
//
// 真 app、真 WebView 查词弹窗、真 AnkiConnect 协议栈，对端是测试内的假 Anki
// （support/fake_ankiconnect.dart），用 holdNext 把 addNote 扣住，所以「关窗时卡还没制完」
// 是事实而不是碰运气：关窗断言时 anki.notes 必须仍是空的。
//
// 场景（失败信息带场景名）：
//   1. ×、系统返回、Esc、下滑（只有手机底部面板有）关窗，卡照样制成且只有一张；
//   2. 关窗后 Anki 拒绝 / 断线，仍有失败提示，之后能再制；
//   3. 第一张没制完就关窗再提交第二张，两张各用各的卡组与前文；
//   （4 = 视频宿主，见 advanced_mining_dismiss_video_test.dart）
//   5. 锁着上下文提交、关窗、解锁再查新词，第一张仍是锁住的那段。
//
// 跑法：Windows `.\tool\run_windows_itest.ps1 integration_test/advanced_mining_dismiss_reader_test.dart`；
// 安卓模拟器 / CI 见 docs/agent/integration-testing.md「在 GitHub 上跑指定的集成测试」。
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_dialog.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart'
    show DictionaryPopupWebViewState;
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart';
import 'package:fushi/src/utils/components/fushi_mine_notice_card.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_engine/epub/epub_importer.dart';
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

const Map<String, String> _kTerms = <String, String>{
  '猫': 'ねこ',
  '犬': 'いぬ',
  '鳥': 'とり',
  '魚': 'さかな',
  '馬': 'うま',
  '牛': 'うし',
  '学生': 'がくせい',
  '学': 'がく',
};

const Map<String, String> _kSentences = <String, String>{
  '猫': '庭に猫がいる。',
  '犬': '道を犬が走る。',
  '鳥': '空を鳥が飛ぶ。',
  '魚': '海を魚が泳ぐ。',
  '馬': '丘に馬が立つ。',
  '牛': '草を牛が食う。',
  '学生': '門に学生が来た。',
};

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    '阅读器高级制卡：提交后关窗，制卡在后台完成',
    timeout: const Timeout(Duration(minutes: 20)),
    (WidgetTester tester) async {
      final FlutterExceptionHandler? testErrorHandler = FlutterError.onError;
      await launchFushiTestApp();
      final bool homeReady = await waitForHome(tester);
      FlutterError.onError = testErrorHandler;
      expect(homeReady, isTrue, reason: '主页应出现');
      final AppModel appModel = await enableFocusNavigation(tester);
      await seedTermDictionary(tester, _kTerms);
      final FakeAnkiConnect anki = await FakeAnkiConnect.start();
      addTearDown(anki.close);
      await configureFakeAnkiConnect(tester, anki);

      await appModel.database.setPref(
        'src:reader_fushi:view_mode',
        'pagination',
      );
      await appModel.database.setPref(
        'src:reader_fushi:writing_mode',
        'horizontal-tb',
      );
      await ReaderFushiSource.readerSettings?.refreshFromDb();
      final List<String> sentences = _kSentences.values.toList();
      final String bookKey = await EpubImporter.import(
        db: appModel.database,
        bytes: await buildAudiobookEpubBytes(
          title: 'advanced-mining-dismiss',
          cues: <AudioCue>[
            for (final (int i, String text) in sentences.indexed)
              AudioCue()
                ..bookKey = 'advanced-mining-dismiss'
                ..chapterHref = kFixtureChapterHref
                ..sentenceIndex = i
                ..textFragmentId = '[data-cue-id="$i"]'
                ..text = text
                ..startMs = i * 5000
                ..endMs = i * 5000 + 2000
                ..audioFileIndex = 0,
          ],
        ),
        fileName: 'advanced_mining_dismiss.epub',
      );
      await openBookViaProductionPath(tester, bookKey);

      final AdvancedMiningDriver mining = AdvancedMiningDriver(tester, anki);
      await mining.until(
        () => find
            .byKey(const ValueKey<String>('fushi_content_ready'))
            .evaluate()
            .isNotEmpty,
        '阅读器正文应就绪',
        limit: const Duration(seconds: 90),
      );
      await tester.pump(const Duration(seconds: 2));
      final dynamic reader = tester.state(find.byType(ReaderFushiPage));

      Future<DictionaryPopupWebViewState> lookUp(String word) async {
        final Object? raw = await ReaderFushiPage.debugEvaluateJavascript!(
          _clickWordJs(word),
        );
        expect(raw, 'dispatched', reason: '正文里应能点到「$word」');
        return mining.popupFor(word);
      }

      Future<void> cleanUp() async {
        if (mining.dialogOpen) {
          Navigator.of(tester.element(AdvancedMiningDriver.dialog)).pop();
          await tester.pump(const Duration(seconds: 1));
        }
        reader.clearDictionaryResult();
        FushiToast.dismissCurrent();
        anki.notes.clear();
        // 同一个词 800 ms 内的重复查词会被去重，等过这段再查下一个。
        await tester.pump(const Duration(seconds: 1));
      }

      final ScenarioLog log = ScenarioLog(mining);

      // ── 1. 四种关窗方式 ──────────────────────────────────────────────
      const Map<AdvancedMiningDismissal, String> words =
          <AdvancedMiningDismissal, String>{
            AdvancedMiningDismissal.closeButton: '猫',
            AdvancedMiningDismissal.systemBack: '犬',
            AdvancedMiningDismissal.escape: '鳥',
            AdvancedMiningDismissal.dragDown: '魚',
          };
      for (final MapEntry<AdvancedMiningDismissal, String> round
          in words.entries) {
        final String word = round.value;
        await log.run('1 ${round.key.label}关窗后仍制成一张', () async {
          final DictionaryPopupWebViewState popup = await lookUp(word);
          await mining.openDialog(popup);
          final bool sheet =
              tester
                  .widget<AdvancedMiningDialog>(AdvancedMiningDriver.dialog)
                  .presentation ==
              AdvancedMiningPresentation.sheet;
          if (round.key == AdvancedMiningDismissal.dragDown && !sheet) {
            throw const ScenarioSkipped('宽屏是居中对话框，没有下滑关窗');
          }
          final int before = anki.requestsFor('addNote').length;
          final FakeAnkiHold hold = anki.holdNext('addNote');
          await mining.confirmInto(hold);
          await mining.dismiss(round.key);
          expect(anki.notes, isEmpty, reason: '关窗那一刻卡还没制完');
          expect(hold.settled, isFalse);
          hold.release();
          final List<Map<String, Object?>> notes = await mining.landed(1);
          expect(anki.requestsFor('addNote'), hasLength(before + 1));
          expect(noteField(notes.single, 'Expression'), word);
          expect(
            noteField(notes.single, 'Sentence'),
            contains(_kSentences[word]),
          );
          expect(notes.single['deckName'], anki.deckName);
        }, cleanUp: cleanUp);
      }

      // ── 2. 制卡途中 Anki 拒绝 / 断开 ─────────────────────────────────
      final Map<String, (String, void Function(FakeAnkiHold))> failures =
          <String, (String, void Function(FakeAnkiHold))>{
            '拒绝': ('馬', (FakeAnkiHold h) => h.reject('collection is not open')),
            '断线': ('牛', (FakeAnkiHold h) => h.disconnect()),
          };
      for (final MapEntry<String, (String, void Function(FakeAnkiHold))> f
          in failures.entries) {
        await log.run('2 关窗后 Anki ${f.key}：有提示、能再制', () async {
          final (String word, void Function(FakeAnkiHold) fail) = f.value;
          DictionaryPopupWebViewState popup = await lookUp(word);
          await mining.openDialog(popup);
          final FakeAnkiHold hold = anki.holdNext('addNote');
          await mining.confirmInto(hold);
          await mining.dismiss(AdvancedMiningDismissal.escape);
          fail(hold);
          await mining.until(
            () => _failureNotices().isNotEmpty,
            '窗口关了也要说这张没制成',
          );
          expect(_failureNotices(), hasLength(1), reason: '一次失败只说一遍');
          expect(
            find.byType(FushiMineNoticeCard),
            findsWidgets,
            reason: '失败提示应真的画在屏上',
          );
          expect(anki.notes, isEmpty);

          reader.clearDictionaryResult();
          await tester.pump(const Duration(seconds: 1));
          popup = await lookUp(word);
          await mining.openDialog(popup);
          await mining.confirm();
          final List<Map<String, Object?>> notes = await mining.landed(1);
          expect(noteField(notes.single, 'Expression'), word);
          await mining.until(() => !mining.dialogOpen, '制成后窗口自己关');
        }, cleanUp: cleanUp);
      }

      // ── 3. 连续两次提交，选项不同 ────────────────────────────────────
      await log.run('3 第一张没制完就提交第二张，选项不串', () async {
        final DictionaryPopupWebViewState popup = await lookUp('学生');
        final String previous = sentences[sentences.length - 2];
        await mining.openDialog(popup);
        await mining.selectDeck('Default');
        await mining.addPreviousSentence(previous);
        final FakeAnkiHold first = anki.holdNext('addNote');
        await mining.confirmInto(first);
        await mining.dismiss(AdvancedMiningDismissal.escape);

        await mining.openDialog(popup, entryIndex: 1);
        expect(first.settled, isFalse);
        expect(anki.notes, isEmpty, reason: '第一张此刻仍没制完');
        expect(
          mining.confirmTo(anki.deckName),
          findsOneWidget,
          reason: '第二次开窗应回到默认卡组',
        );
        expect(
          mining.showsSentence(previous),
          isFalse,
          reason: '第一次加的前文不该带进第二次',
        );
        await mining.confirm();
        await mining.dismiss(AdvancedMiningDismissal.escape);
        first.release();

        final List<Map<String, Object?>> notes = await mining.landed(2);
        final Map<String, Object?> a = notes.singleWhere(
          (Map<String, Object?> n) => noteField(n, 'Expression') == '学生',
        );
        final Map<String, Object?> b = notes.singleWhere(
          (Map<String, Object?> n) => noteField(n, 'Expression') == '学',
        );
        expect(a['deckName'], 'Default');
        expect(noteField(a, 'Sentence'), contains(previous));
        expect(b['deckName'], anki.deckName);
        expect(noteField(b, 'Sentence'), contains(_kSentences['学生']));
        expect(noteField(b, 'Sentence'), isNot(contains(previous)));
      }, cleanUp: cleanUp);

      // ── 5. 锁着上下文提交，关窗后解锁再查新词 ─────────────────────────
      await log.run('5 锁着提交、关窗、解锁再查新词，第一张仍是锁住的那段', () async {
        final String previous = _kSentences['猫']!;
        DictionaryPopupWebViewState popup = await lookUp('犬');
        await mining.openDialog(popup);
        await mining.addPreviousSentence(previous);
        await mining.setContextLocked(true);
        final FakeAnkiHold first = anki.holdNext('addNote');
        await mining.confirmInto(first);
        await mining.dismiss(AdvancedMiningDismissal.escape);

        await mining.openDialog(popup);
        await mining.setContextLocked(false);
        await mining.dismiss(AdvancedMiningDismissal.escape);
        reader.clearDictionaryResult();
        await tester.pump(const Duration(seconds: 1));

        popup = await lookUp('鳥');
        await mining.openDialog(popup);
        expect(
          mining.showsSentence(previous),
          isFalse,
          reason: '解锁后新词不该带着锁过的前文',
        );
        await mining.confirm();
        await mining.dismiss(AdvancedMiningDismissal.escape);
        expect(anki.notes, isEmpty, reason: '第一张此刻仍没制完');
        first.release();

        final List<Map<String, Object?>> notes = await mining.landed(2);
        final Map<String, Object?> a = notes.singleWhere(
          (Map<String, Object?> n) => noteField(n, 'Expression') == '犬',
        );
        final Map<String, Object?> b = notes.singleWhere(
          (Map<String, Object?> n) => noteField(n, 'Expression') == '鳥',
        );
        expect(noteField(a, 'Sentence'), contains(previous));
        expect(noteField(a, 'Sentence'), contains(_kSentences['犬']));
        expect(noteField(a, 'Sentence'), isNot(contains(_kSentences['鳥'])));
        expect(noteField(b, 'Sentence'), contains(_kSentences['鳥']));
        expect(noteField(b, 'Sentence'), isNot(contains(_kSentences['犬'])));
      }, cleanUp: cleanUp);

      log.finish();
    },
  );
}

List<Object> _failureNotices() => <Object>[
  for (final entry in FushiToast.debugMineNotices.entries)
    if (entry.notice.status == MineToastStatus.failed) entry,
];

/// 在正文里找到 [word]，派发一次真 DOM 单击（走生产查词链）。
String _clickWordJs(String word) =>
    '''
(function() {
  var word = ${jsonEncode(word)};
  var walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, null);
  var node;
  while ((node = walker.nextNode())) {
    var idx = (node.nodeValue || '').indexOf(word);
    if (idx < 0) continue;
    var range = document.createRange();
    range.setStart(node, idx);
    range.setEnd(node, idx + 1);
    var r = range.getBoundingClientRect();
    if (r.width < 2 || r.height < 2 || r.left < 0 || r.top < 0 ||
        r.right > window.innerWidth || r.bottom > window.innerHeight) continue;
    var x = (r.left + r.right) / 2, y = (r.top + r.bottom) / 2;
    var target = document.elementFromPoint(x, y) || document.body;
    var init = {bubbles: true, cancelable: true, view: window, clientX: x,
      clientY: y, button: 0};
    var pointer = Object.assign({pointerType: 'mouse', pointerId: 7,
      isPrimary: true}, init);
    target.dispatchEvent(new PointerEvent('pointerdown',
      Object.assign({buttons: 1}, pointer)));
    target.dispatchEvent(new PointerEvent('pointerup',
      Object.assign({buttons: 0}, pointer)));
    target.dispatchEvent(new MouseEvent('click', Object.assign({detail: 1}, init)));
    return 'dispatched';
  }
  return 'not-visible: ' + (document.body.textContent || '').slice(0, 80);
})()''';
