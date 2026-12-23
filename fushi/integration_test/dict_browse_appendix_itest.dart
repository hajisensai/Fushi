import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueNotifier, debugPrint;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/dictionary_page_mode.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_controller.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_view.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/pages/implementations/home_dictionary_page.dart';
import 'package:fushi/src/pages/implementations/home_page.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:integration_test/integration_test.dart';

import 'helpers/focus_driver.dart';
import 'helpers/observe_capture.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

/// 翻阅里的付録与带读音的词典（spec docs/specs/2026-12-10-mdx-browse-mode.md 第 3 批）：
/// 导入 [_dictDir] 里的词典（一本带付録的 Yomitan 词典）→ 索引页列出付録、目录页在前 →
/// 打开目录页 → 点正文里的 `?query=` 链接落到那一页付録（不是弹查词）→ 后方一致检索 →
/// 打开一行，标题是「読み【表記】」。每一步抓 Flutter 图层与阅读区两张图。
///
/// 跑法（fushi/ 下）：
///   dart tool/heavy.dart -- powershell -ExecutionPolicy Bypass -File \
///     tool/run_windows_itest.ps1 -RunId dict-appendix \
///     -DartDefine FUSHI_DICT_APPENDIX_DIR=D:/dicts/yomitan \
///     integration_test/dict_browse_appendix_itest.dart
const String _dictDir = String.fromEnvironment('FUSHI_DICT_APPENDIX_DIR');
const String _suffix = String.fromEnvironment(
  'FUSHI_DICT_APPENDIX_SUFFIX',
  defaultValue: '言葉',
);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'browse a yomitan dictionary and its appendix',
    skip: _dictDir.isEmpty,
    timeout: const Timeout(Duration(minutes: 20)),
    (WidgetTester tester) async {
      await launchFushiTestApp();
      expect(await waitForHome(tester), isTrue);
      final AppModel appModel = await enableFocusNavigation(tester);
      Future<bool> waitFor(bool Function() ok, {int seconds = 60}) async {
        for (int i = 0; i < seconds * 10; i++) {
          if (ok()) return true;
          await tester.pump(const Duration(milliseconds: 100));
        }
        return ok();
      }

      expect(await waitFor(() => appModel.isInitialised), isTrue);
      final ValueNotifier<String> progress = ValueNotifier<String>('');
      final ValueNotifier<int?> count = ValueNotifier<int?>(null);
      final ValueNotifier<int?> total = ValueNotifier<int?>(null);
      await appModel.dictionaryMaintenance.importDictionaryFromDirectory(
        directory: Directory(_dictDir),
        progressNotifier: progress,
        countNotifier: count,
        totalNotifier: total,
        onImportSuccess: () {},
      );
      progress.dispose();
      count.dispose();
      total.dispose();

      HomePage.debugSelectTab!(HomeTab.dictionaries);
      DictBrowseSession.lastWideMode = DictionaryPageMode.browse;
      expect(
        await waitFor(
          () => find.byType(HomeDictionaryPage).evaluate().isNotEmpty,
        ),
        isTrue,
      );
      final Finder wide = find.byType(DictBrowseWideView);
      expect(await waitFor(() => wide.evaluate().isNotEmpty), isTrue);
      final DictBrowseSession session = tester
          .widget<DictBrowseWideView>(wide)
          .session;
      await session.refresh();
      final DictBrowseController c = session.controller;
      expect(await waitFor(() => c.readyDictionaries.isNotEmpty), isTrue);
      final String dict = c.readyDictionaries.first.name;

      final Finder articleView = find.byWidgetPredicate(
        (Widget w) => w is DictionaryPopupWebView && w.article != null,
      );
      Future<void> shot(String name) async {
        for (int i = 0; i < 15; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        await captureFlutterFrame(tester, name, settle: false);
        if (articleView.evaluate().isEmpty) return;
        final DictionaryPopupWebViewState s = tester.state(articleView.first);
        await captureWebViewWith('$name-article', () async {
          final List<int>? bytes = await s.debugCaptureWebView();
          return bytes == null ? null : Uint8List.fromList(bytes);
        });
      }

      Future<String> eval(String js) async {
        final DictionaryPopupWebViewState s = tester.state(articleView.first);
        return '${await s.debugEval(js)}';
      }

      Future<void> waitArticleText() async {
        for (int i = 0; i < 100; i++) {
          final String n = await eval(
            'String((document.getElementById("entries-container")||{innerText:""}).innerText.trim().length)',
          );
          if ((int.tryParse(n.replaceAll('"', '')) ?? 0) > 0) return;
          await tester.pump(const Duration(milliseconds: 100));
        }
        fail('reader stayed blank for ${c.article?.location}');
      }

      // ── 索引：付録，目录页在前 ─────────────────────────────────────────
      c
        ..setIndexDictionary(dict)
        ..setPanel(DictBrowsePanel.catalog);
      expect(await waitFor(() => c.specialKeys.isNotEmpty), isTrue);
      debugPrint(
        '[dict-appendix] $dict groups=${c.specialKeys.length} '
        '${jsonEncode(<String>[for (final SpecialKeyGroup g in c.specialKeys.take(12)) g.name])}',
      );
      expect(c.specialKeys.first.isContents, isTrue);
      await shot('apx-01-index');

      // ── 目录页 → 点里面的第一条链接 → 那一页付録 ──────────────────────
      await c.openSpecial(dict, c.specialKeys.first.pages.first);
      expect(await waitFor(() => articleView.evaluate().isNotEmpty), isTrue);
      await waitArticleText();
      await shot('apx-02-contents');
      final String contentsKey = c.article!.location.key;
      debugPrint(
        '[dict-appendix] link=${await eval('(function(){var a=document.querySelector(".glossary-content a[href]");if(!a)return "none";var h=a.getAttribute("href");a.click();return h;})()')}',
      );
      expect(
        await waitFor(() => c.article!.location.key != contentsKey),
        isTrue,
        reason: 'the contents link must open its page in the reader',
      );
      expect(c.article!.location.kind, DictBrowseArticleKind.special);
      await waitArticleText();
      debugPrint(
        '[dict-appendix] page=${c.article!.title} next=${c.article!.next?.label}',
      );
      await shot('apx-03-page');

      // ── 后方一致 → 打开第一行 ──────────────────────────────────────────
      c
        ..setPanel(DictBrowsePanel.search)
        ..setMatch(HeadwordMatch.suffix)
        ..setQuery(_suffix);
      expect(await waitFor(() => c.groups.isNotEmpty && !c.searching), isTrue);
      final HeadwordRow row = c.groups.first.rows.firstWhere(
        (HeadwordRow r) => r.reading != null,
      );
      debugPrint(
        '[dict-appendix] suffix total=${c.groups.first.total} '
        '${jsonEncode(<String>[for (final HeadwordRow r in c.groups.first.rows.take(8)) r.label])}',
      );
      await c.openRow(dict, row);
      await waitArticleText();
      expect(await waitFor(() => c.article!.next != null), isTrue);
      expect(c.article!.title, row.label);
      await shot('apx-04-suffix');
    },
  );
}
