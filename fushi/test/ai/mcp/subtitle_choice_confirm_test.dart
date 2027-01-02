// 弹窗没弹出来时用例会一直等，别占着测试槽。
@Timeout(Duration(seconds: 60))
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/ai/mcp/ai_mcp_tool_host.dart';
import 'package:fushi/src/ai/mcp/external_ai_confirm.dart';
import 'package:fushi/src/ai/mcp/subtitle_choice_confirm.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_user_choices.dart';
import 'package:material_ui/material_ui.dart';

/// 配字幕的选择弹窗：「以后都这样」默认不勾，只有用户勾了才算永久。
void main() {
  Future<SubtitleChoiceAnswer? Function()> open(
    WidgetTester tester,
    SubtitleChoiceQuestion question,
  ) async {
    final GlobalKey<NavigatorState> nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        home: const Scaffold(body: SizedBox.expand()),
      ),
    );
    SubtitleChoiceAnswer? answer;
    unawaited(
      showSubtitleChoiceDialog(
        nav.currentContext!,
        question: question,
        client: 'Claude',
      ).then((SubtitleChoiceAnswer a) => answer = a),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));
    return () => answer;
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Finder key(String name) =>
      find.byKey(ValueKey<String>('subtitle-choice-$name'));

  // 走完兜底计时器，别留悬挂的 Timer。
  Future<void> drain(WidgetTester tester) =>
      tester.pump(kExternalAiConfirmTimeout + const Duration(seconds: 2));

  for (final bool always in <bool>[false, true]) {
    testWidgets('选 ASS，${always ? '勾' : '不勾'}「以后都这样」', (
      WidgetTester tester,
    ) async {
      final SubtitleChoiceAnswer? Function() answer = await open(
        tester,
        const SubtitleFormatQuestion(),
      );
      expect(find.textContaining('Claude'), findsOneWidget);
      await tap(tester, key('ass'));
      if (always) await tap(tester, key('always'));
      await tap(tester, find.text(t.video_subtitle_choice_confirm));
      expect(answer(), (
        outcome: AiMcpConfirmOutcome.approved,
        choice: 'ass',
        always: always,
      ));
      await drain(tester);
    });
  }

  testWidgets('找不到时：列出每集的搜索结果，默认先空着；取消 = 没有回答', (WidgetTester tester) async {
    const SubtitleMissingQuestion question =
        SubtitleMissingQuestion(<SubtitleMissingItem>[
          (bookUid: 'a', title: 'EP1', finding: SubtitleSearchFinding.none),
          (bookUid: 'b', title: 'EP2', finding: SubtitleSearchFinding.failed),
        ]);
    SubtitleChoiceAnswer? Function() answer = await open(tester, question);
    expect(
      find.textContaining(t.video_subtitle_choice_found_failed),
      findsOneWidget,
    );
    await tap(tester, find.text(t.video_subtitle_choice_confirm));
    expect(answer()!.choice, 'leave');
    await drain(tester);

    answer = await open(tester, question);
    await tap(tester, key('recognize'));
    await tap(tester, find.text(t.dialog_cancel));
    expect(answer(), (
      outcome: AiMcpConfirmOutcome.declined,
      choice: null,
      always: false,
    ));
    await drain(tester);
  });
}
