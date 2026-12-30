// 反馈 SCtEJeqCfO：每条 AI 回复下面有「复制回复」，一下复制整条原文。
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/ai/agent/ai_agent_conversation_controller.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/pages/implementations/ai_agent_page.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi_engine/ai/agent/agent_session.dart';
import 'package:fushi_engine/ai/agent/agent_tool.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:material_ui/material_ui.dart';

class _StaticController extends ChangeNotifier
    with AiAgentSendOutbox
    implements AiAgentConversationController {
  _StaticController(this.entries);

  @override
  final List<AgentEntry> entries;

  @override
  int get undoableCount => 0;
  @override
  int get totalTokens => 0;
  @override
  AiChatUsage get usage => const AiChatUsage();
  @override
  Map<String, double> get cost => const <String, double>{};
  @override
  bool get running => false;
  @override
  bool get awaitingConfirm => false;
  @override
  bool get awaitingChoice => false;
  @override
  void answerConfirm(bool approved, {String? entryId}) {}
  @override
  void answerChoice(String? id, {String? entryId}) {}
  @override
  bool get acceptsImages => false;
  @override
  Future<AiAgentSendResult> deliver(
    String text, {
    required AgentUiContext? context,
    required List<AiChatImage> images,
    required String? askId,
  }) async => const AiAgentSendResult(AiAgentSendFate.entered);
  @override
  Future<AgentUndoResult> undoEntry(String entryId) =>
      throw UnimplementedError();
  @override
  Future<List<AgentUndoResult>> undoAll() async => const <AgentUndoResult>[];
  @override
  void cancel() {}
  @override
  Future<void> newSession() async {}
  @override
  String? get executorLabel => null;
  @override
  AiAgentSessionLibrary? get sessionLibrary => null;
}

Future<void> _pump(WidgetTester tester, _StaticController controller) async {
  final ThemeData base = buildFushiThemeData(
    scheme: buildFushiColorScheme(
      seedColor: kFushiDefaultSeed,
      brightness: Brightness.light,
    ),
    glassDesign: false,
    textTheme: FushiTypeScale.buildTextTheme(const TextStyle()),
  );
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: base.copyWith(platform: TargetPlatform.android),
      builder: (BuildContext context, Widget? app) =>
          FushiFocusRoot(child: app!),
      home: Scaffold(
        body: SizedBox(
          height: 900,
          child: AiAgentConversation(controller: controller),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('点一下复制整条回复的原文；自己发的消息下没有这颗按钮', (WidgetTester tester) async {
    const String reply = '# 标题\n\n第一段\n\n1. 甲\n2. 乙\n\n- 丙';
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (MethodCall call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map<Object?, Object?>)['text'] as String?;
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
    await _pump(
      tester,
      _StaticController(<AgentEntry>[
        AgentEntry(
          id: 'u',
          kind: AgentEntryKind.user,
          createdAt: 1,
          text: '问题',
        ),
        AgentEntry(
          id: 'a',
          kind: AgentEntryKind.assistant,
          createdAt: 2,
          text: reply,
        ),
      ]),
    );

    expect(find.byKey(const ValueKey<String>('ai-agent-copy-u')), findsNothing);
    final Finder copy = find.byKey(const ValueKey<String>('ai-agent-copy-a'));
    final Size hit = tester.getSize(copy);
    expect(hit.width, greaterThanOrEqualTo(48));
    expect(hit.height, greaterThanOrEqualTo(48));
    await tester.tap(copy);
    await tester.pump();
    expect(copied, reply);
    await tester.pumpAndSettle(const Duration(seconds: 1));
  });
}
