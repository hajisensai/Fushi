// 反馈 NFZjAuqxza：快捷键呼出 AI 助手，对话列表停在第一条而不是最新一条。
//
// 断言：带着一长串历史消息打开对话界面后，列表已滚到末尾（最后一条可见、第一条不在）。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/ai/agent/ai_agent_conversation_controller.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/pages/implementations/ai_agent_page.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi_engine/ai/agent/agent_session.dart';
import 'package:fushi_engine/ai/agent/agent_tool.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:material_ui/material_ui.dart';

class _Controller extends ChangeNotifier
    with AiAgentSendOutbox
    implements AiAgentConversationController {
  _Controller(this.entries);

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

void main() {
  testWidgets('opening a long conversation lands on the latest message', (
    WidgetTester tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 700);
    addTearDown(tester.view.reset);

    final List<AgentEntry> entries = <AgentEntry>[
      for (int i = 0; i < 40; i++)
        AgentEntry.fromJson(<String, Object?>{
          'id': 's-$i',
          'kind': 'user',
          'createdAt': i,
          'text': 'message-$i',
          'status': 'none',
        }),
    ];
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
          body: AiAgentConversation(controller: _Controller(entries)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('message-39'), findsOneWidget, reason: '最新一条要在视野里');
    expect(find.text('message-0'), findsNothing, reason: '第一条不该还在视野里');
  });
}
