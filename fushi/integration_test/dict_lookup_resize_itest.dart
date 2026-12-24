import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/pages/implementations/home_dictionary_page.dart';
import 'package:fushi/src/pages/implementations/home_page.dart';
import 'package:integration_test/integration_test.dart';
import 'package:window_manager/window_manager.dart';

import 'helpers/library_fixture.dart';
import 'helpers/observe_capture.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

/// 查词结果区跟随窗口宽度（BUG：窗口宽 ⇄ 窄切换后网页停在上一次的宽度）。数据根要已经
/// 装好词典，用一份副本：
///   run_windows_itest.ps1 -RunId dict-resize \
///     -DartDefine FUSHI_TEST_ROOT=D:/copy,FUSHI_RESIZE_WORDS=take \
///     integration_test/dict_lookup_resize_itest.dart
/// 可选 `FUSHI_RESIZE_DUMP`：把每个词渲染用的 `lookupEntries` 与词典样式写到这个目录。
const String _words = String.fromEnvironment('FUSHI_RESIZE_WORDS');
const String _dump = String.fromEnvironment('FUSHI_RESIZE_DUMP');

/// 只导出、不改窗口的词（同样 `+` 分隔）：给目录推测规则做离线批量校验用。
const String _dumpWords = String.fromEnvironment('FUSHI_RESIZE_DUMP_WORDS');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'lookup result follows the window width',
    skip: _words.isEmpty,
    timeout: const Timeout(Duration(minutes: 15)),
    (WidgetTester tester) async {
      await launchFushiTestApp();
      expect(await waitForHome(tester), isTrue);
      await readyAppModel(tester);
      final Size original = await windowManager.getSize();
      addTearDown(() => windowManager.setSize(original));
      await windowManager.setSize(const Size(1440, 900));
      HomePage.debugSelectTab!(HomeTab.dictionaries);
      final Finder pageFinder = find.byType(HomeDictionaryPage);
      for (int i = 0; i < 100 && pageFinder.evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      final List<String> stuck = <String>[];
      final List<String> resizeWords = _words.split('+');
      for (final String word in <String>[
        ...resizeWords,
        if (_dumpWords.isNotEmpty) ..._dumpWords.split('+'),
      ]) {
        final bool resizes = resizeWords.contains(word);
        final HomeDictionarySearchDebug page =
            tester.state(pageFinder) as HomeDictionarySearchDebug;
        await page.debugSearch(word).timeout(const Duration(seconds: 60));
        final Finder view = find.byWidgetPredicate(
          (Widget w) =>
              w is DictionaryPopupWebView && w.result.searchTerm == word,
        );
        for (int i = 0; i < 300 && view.evaluate().isEmpty; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        Future<Object?> eval(String js) =>
            tester.state<DictionaryPopupWebViewState>(view.first).debugEval(js);
        for (int i = 0; i < 300; i++) {
          await tester.pump(const Duration(milliseconds: 100));
          // 上一个词导出完会在旧结果上留记号：只看有没有词条的话，旧页面还在也算「画好了」。
          if (await eval(
                '!!document.querySelector(".entry") && '
                '!(window.lookupEntries||{}).__dumped',
              ) ==
              true) {
            break;
          }
        }

        // 第一次不等尾批渲染完就改窗口，之后几次在渲染完的页面上改。
        for (final double width in <double>[
          if (resizes) ...<double>[430, 1440, 430, 1440],
        ]) {
          await windowManager.setSize(Size(width, 900));
          final Stopwatch clock = Stopwatch()..start();
          int? matchedAt;
          String last = '';
          while (clock.elapsedMilliseconds < 8000) {
            await tester.pump(const Duration(milliseconds: 50));
            final double expected = tester.getSize(view.first).width;
            final String raw =
                '${await eval('JSON.stringify([window.innerWidth,'
                'window.__fushiPopupViewportWidth,'
                'Math.round(document.getElementById("entries-container").getBoundingClientRect().right),'
                '!!window._renderInProgress])')}';
            final List<Object?> m = jsonDecode(raw) as List<Object?>;
            last = 'flutter=${expected.round()} js=$raw';
            final bool ok =
                ((m[0]! as num) - expected).abs() < 3 &&
                ((m[1]! as num) - expected).abs() < 3 &&
                (m[2]! as num) <= expected + 1 &&
                (m[2]! as num) > expected * 0.9;
            if (!ok) {
              matchedAt = null;
            } else {
              matchedAt ??= clock.elapsedMilliseconds;
              if (clock.elapsedMilliseconds - matchedAt > 1500) break;
            }
          }
          debugPrint(
            '[dict-resize] $word window=${width.round()} '
            'matched=${matchedAt ?? 'NEVER'}ms $last',
          );
          if (matchedAt == null) stuck.add('$word@${width.round()} $last');
        }
        if (resizes) {
          await captureWebViewWith('resize-$word', () async {
            final List<int>? png = await tester
                .state<DictionaryPopupWebViewState>(view.first)
                .debugCaptureWebView();
            return png == null ? null : Uint8List.fromList(png);
          });
        }
        if (_dump.isNotEmpty) {
          for (final (String name, String js) in <(String, String)>[
            ('entries', 'JSON.stringify(window.lookupEntries)'),
            if (word == resizeWords.first)
              ('styles', 'JSON.stringify(window.dictionaryStyles||{})'),
          ]) {
            File(
              '$_dump/$word.$name.json',
            ).writeAsStringSync('${await eval(js)}');
          }
          await eval('window.lookupEntries.__dumped = true');
        }
      }
      expect(stuck, isEmpty);
    },
  );
}
