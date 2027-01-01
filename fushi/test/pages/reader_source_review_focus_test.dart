// 来源回看横幅的键盘可达性：焦点导航开着时，从正文按 Tab 走得到「返回」。
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/anki/source_review_draft_store.dart';
import 'package:fushi/src/anki/source_review_session.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/driven_reader_page.dart';
import '../helpers/fake_anki_repository.dart';

void main() {
  for (final bool swallows in <bool>[true, false]) {
    testWidgets('回看页从正文按 Tab 能走到「返回」（WebView 持焦时吞键：$swallows）', (
      WidgetTester tester,
    ) async {
      final Directory drafts = Directory.systemTemp.createTempSync('review_');
      addTearDown(() => drafts.deleteSync(recursive: true));
      final SourceReviewSession session = SourceReviewSession(
        link: CardSourceLink(
          kind: CardSourceKind.book,
          uid: 'u',
          sourceId: '01234567-89ab-4cde-8f01-23456789abcd',
          chapterIndex: 0,
          charOffset: 10,
          charLength: 5,
        ),
        repository: FakeAnkiRepository(),
        draftStore: SourceReviewDraftStore(drafts),
      );
      final DrivenReaderPage d = await DrivenReaderPage.pump(
        tester,
        wrapPage: (Widget page) =>
            SourceReviewScope(session: session, child: page),
        // 桌面 WebView 自带的焦点节点：Linux 持焦时把按键全交给网页，Windows 放行。
        webViewSurface: () => Focus(
          debugLabel: 'webview',
          onKeyEvent: (_, _) =>
              swallows ? KeyEventResult.handled : KeyEventResult.ignored,
          child: const SizedBox.expand(),
        ),
      );
      await d.finishLoad();
      await d.completeRestore();
      final Element target = tester.element(
        find.text(t.card_source_review_return),
      );
      bool reached() {
        final BuildContext? focused =
            FocusManager.instance.primaryFocus?.context;
        bool inside = false;
        target.visitAncestorElements((Element e) {
          if (e.widget is SourceReviewBanner) return false;
          inside |= identical(e, focused);
          return !inside;
        });
        return inside;
      }

      final List<String> seen = <String>[];
      for (int i = 0; i < 12 && !reached(); i++) {
        final FocusNode f = FocusManager.instance.primaryFocus!;
        seen.add('${f.debugLabel} ${f.context?.widget.runtimeType} ${f.rect}');
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
      }
      expect(reached(), isTrue, reason: seen.join('\n'));
      await d.close();
      session.dispose();
    });
  }
}
