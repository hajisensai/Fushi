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

  void add(AgentEntry entry) {
    entries.add(entry);
    notifyListeners();
  }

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

AgentEntry _entry(String id, String kind, String text) =>
    AgentEntry.fromJson(<String, Object?>{
      'id': id,
      'kind': kind,
      'createdAt': 0,
      'text': text,
      'status': 'none',
    });

void main() {
  Future<void> pumpConversation(
    WidgetTester tester,
    _Controller controller, {
    bool compact = false,
  }) async {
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
          body: AiAgentConversation(controller: controller, compact: compact),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('opening a long conversation lands on the latest message', (
    WidgetTester tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 700);
    addTearDown(tester.view.reset);

    await pumpConversation(
      tester,
      _Controller(<AgentEntry>[
        for (int i = 0; i < 40; i++) _entry('s-$i', 'user', 'message-$i'),
      ]),
    );

    expect(find.text('message-39'), findsOneWidget, reason: '最新一条要在视野里');
    expect(find.text('message-0'), findsNothing, reason: '第一条不该还在视野里');
  });

  // 开头几条很短、后面夹着很长的回复：按已建条目估出来的末尾离真正的末尾很远。
  final String long = <String>[
    for (int i = 0; i < 60; i++) '- 第 $i 项：这是一段比较长的说明文字',
  ].join('\n');
  List<AgentEntry> mixed() => <AgentEntry>[
    for (int i = 0; i < 12; i++) _entry('short-$i', 'user', 'short-$i'),
    for (int i = 0; i < 5; i++) ...<AgentEntry>[
      _entry('long-$i', 'assistant', long),
      _entry('q-$i', 'user', 'question-$i'),
    ],
  ];

  for (final (String shape, bool compact, Size size) in <(String, bool, Size)>[
    ('侧栏', true, const Size(420, 900)),
    ('底部面板', true, const Size(390, 420)),
    ('整页', false, const Size(900, 700)),
  ]) {
    testWidgets('夹着很长的回复，$shape打开也停在最新一条', (WidgetTester tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);

      await pumpConversation(tester, _Controller(mixed()), compact: compact);
      expect(find.text('question-4').hitTestable(), findsOneWidget);
    });
  }

  testWidgets('停在最新时新消息跟着露出来；翻上去看时不被拽回去', (WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 900);
    addTearDown(tester.view.reset);
    final _Controller controller = _Controller(<AgentEntry>[
      for (int i = 0; i < 40; i++) _entry('s-$i', 'user', 'message-$i'),
    ]);
    await pumpConversation(tester, controller, compact: true);

    controller.add(_entry('a', 'user', 'follow-me'));
    await tester.pumpAndSettle();
    expect(find.text('follow-me').hitTestable(), findsOneWidget);

    await tester.drag(
      find.byKey(const ValueKey<String>('ai-agent-transcript')),
      const Offset(0, 600),
    );
    await tester.pumpAndSettle();
    expect(find.text('follow-me'), findsNothing);
    final double y = tester.getTopLeft(find.text('message-25')).dy;
    controller.add(_entry('b', 'assistant', long));
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text('message-25')).dy,
      moreOrLessEquals(y, epsilon: 0.5),
    );
  });
}
