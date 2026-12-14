import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/feedback/feedback_common.dart';
import 'package:fushi_engine/feedback/feedback_models.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('开发者回复带一键复制，反馈人自己的消息没有', (WidgetTester tester) async {
    String? clip;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (MethodCall call) async {
        if (call.method == 'Clipboard.setData') {
          clip = (call.arguments as Map<Object?, Object?>)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FeedbackTimeline(
            messages: const <FeedbackMessage>[
              FeedbackMessage(
                id: 1,
                fromDeveloper: false,
                body: '我的描述',
                createdAt: 1,
              ),
              FeedbackMessage(
                id: 2,
                fromDeveloper: true,
                body: '请更新到最新版',
                createdAt: 2,
                nickname: 'dev',
              ),
              FeedbackMessage(
                id: 3,
                fromDeveloper: true,
                body: '请\u200B更新\u202E到\u00AD最新版',
                createdAt: 3,
                nickname: 'dev',
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('feedback-reply-copy-1')),
      findsNothing,
    );
    final Finder copy = find.byKey(
      const ValueKey<String>('feedback-reply-copy-2'),
    );
    expect(copy, findsOneWidget);
    await tester.tap(copy);
    await tester.pump();
    expect(clip, '请更新到最新版');
    expect(find.text(t.feedback_reply_copied), findsOneWidget);

    // 带隐藏字符的正文：复制到的必须与屏幕显示一致（已剥掉）。
    await tester.tap(
      find.byKey(const ValueKey<String>('feedback-reply-copy-3')),
    );
    await tester.pump();
    expect(clip, '请更新到最新版');
    expect(clip, isNot(contains('\u200B')));
    expect(clip, isNot(contains('\u202E')));
    expect(clip, isNot(contains('\u00AD')));
  });
}
