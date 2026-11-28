// AI 助手对话界面消费「这句话的下场」（`AiAgentConversationController.send` 的
// 返回值）：输入框与附件在交出去时取走，没进对话的要原样还给输入栏。
//
// 原缺陷：`_send` 先清空输入框再 await、不看返回值——还在准备 / 排在续轮后面时
// 被停止、对话被换掉、远端没送到、没指派提供商，用户打的字（连同附上的屏幕文字 /
// 截图）无提示地消失。
//
// 断言（M3E 与 Cupertino 两套设计系统各跑一遍，逻辑只有 `_send` 一份）：
// - 排队中按停止 → 文字回到输入框；
// - 送达的不回填；
// - 输入框这期间已有新内容 → 两边都留（还回来的在前、新打的在后）；
// - 远端没送到（disposed）、没指派提供商（抛错）同样还回；
// - 附上的屏幕文字 / 截图随那句话一起还回，送达的不还；
// - 交出去的话还没有下场时给「停止」，不会再发第二句。
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/ai/agent/ai_agent_conversation_controller.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/ocr/screen_text_capture.dart';
import 'package:fushi/src/pages/implementations/ai_agent_page.dart';
import 'package:fushi/src/pages/implementations/ai_agent_screen_text.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi_engine/ai/agent/agent_session.dart';
import 'package:fushi_engine/ai/agent/agent_tool.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:material_ui/material_ui.dart';

typedef _Sent = ({String text, AgentUiContext? context, int images});

/// 下场由测试决定的控制器：[send] 挂着不回，直到测试 [settle] / [fail]，或界面
/// 调了 [cancel] / [newSession]（按真控制器的口径回 cancelled）。
class _GatedController extends ChangeNotifier
    implements AiAgentConversationController {
  _GatedController({this.queuedBehindTurn = false, this.acceptsImages = false});

  /// 接下一句话的同时有一轮自动续轮在跑（这句话排在它后面）。
  final bool queuedBehindTurn;

  final List<_Sent> sent = <_Sent>[];
  int cancels = 0;
  Completer<AgentSendOutcome>? _pending;
  bool _running = false;

  void settle(AgentSendOutcome outcome) {
    _running = false;
    _pending?.complete(outcome);
    _pending = null;
    notifyListeners();
  }

  void fail(Object error) {
    _pending?.completeError(error);
    _pending = null;
  }

  @override
  final bool acceptsImages;
  @override
  bool get running => _running;

  @override
  Future<AgentSendOutcome> send(
    String text, {
    AgentUiContext? context,
    List<AiChatImage> images = const <AiChatImage>[],
  }) {
    sent.add((text: text, context: context, images: images.length));
    final Completer<AgentSendOutcome> pending = Completer<AgentSendOutcome>();
    _pending = pending;
    if (queuedBehindTurn) {
      _running = true;
      notifyListeners();
    }
    return pending.future;
  }

  @override
  void cancel() {
    cancels++;
    if (_pending != null) settle(AgentSendOutcome.cancelled);
  }

  @override
  Future<void> newSession() async => cancel();

  @override
  List<AgentEntry> get entries => const <AgentEntry>[];
  @override
  int get undoableCount => 0;
  @override
  int get totalTokens => 0;
  @override
  AiChatUsage get usage => const AiChatUsage();
  @override
  Map<String, double> get cost => const <String, double>{};
  @override
  bool get awaitingConfirm => false;
  @override
  bool get awaitingChoice => false;
  @override
  void answerConfirm(bool approved, {String? entryId}) {}
  @override
  void answerChoice(String? id, {String? entryId}) {}
  @override
  Future<AgentUndoResult> undoEntry(String entryId) =>
      throw UnimplementedError();
  @override
  Future<List<AgentUndoResult>> undoAll() async => const <AgentUndoResult>[];
  @override
  String? get executorLabel => null;
  @override
  AiAgentSessionLibrary? get sessionLibrary => null;
}

const ValueKey<String> _inputKey = ValueKey<String>('ai-agent-input');
const ValueKey<String> _sendKey = ValueKey<String>('ai-agent-send');
const ValueKey<String> _stopKey = ValueKey<String>('ai-agent-stop');

/// 1×1 透明 PNG：截图 chip 的缩略图要能真解码。
final Uint8List _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA'
  '60e6kgAAAABJRU5ErkJggg==',
);

Future<void> _pump(
  WidgetTester tester,
  _GatedController controller, {
  required bool glass,
  bool compact = false,
  AiAgentScreenCapture? screenCapture,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(800, 1000);
  addTearDown(tester.view.reset);
  final ThemeData base = buildFushiThemeData(
    scheme: buildFushiColorScheme(
      seedColor: kFushiDefaultSeed,
      brightness: Brightness.light,
    ),
    designSystem: FushiDesignSystem.auto,
    glassDesign: glass,
    textTheme: FushiTypeScale.buildTextTheme(const TextStyle()),
  );
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: base.copyWith(
        platform: glass ? TargetPlatform.iOS : TargetPlatform.android,
      ),
      builder: (BuildContext context, Widget? app) =>
          FushiFocusRoot(child: app!),
      home: Scaffold(
        body: SizedBox(
          height: 900,
          child: AiAgentConversation(
            controller: controller,
            compact: compact,
            screenCapture: screenCapture,
          ),
        ),
      ),
    ),
  );
  await _frames(tester);
}

/// 运行中有进度动画，不能 pumpAndSettle。
Future<void> _frames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}

String _inputText(WidgetTester tester) => tester
    .widget<EditableText>(
      find.descendant(
        of: find.byKey(_inputKey),
        matching: find.byType(EditableText),
      ),
    )
    .controller
    .text;

Future<void> _type(WidgetTester tester, String text) async {
  await tester.enterText(find.byKey(_inputKey), text);
  await tester.pump();
}

Future<void> _submit(WidgetTester tester, String text) async {
  await _type(tester, text);
  await tester.tap(find.byKey(_sendKey));
  await _frames(tester);
}

void main() {
  for (final bool glass in <bool>[false, true]) {
    final String design = glass ? 'Cupertino' : 'M3E';

    group('AI 助手输入栏消费发送的下场（$design）', () {
      testWidgets('排队中按停止：这句话回到输入框', (WidgetTester tester) async {
        final _GatedController controller = _GatedController(
          queuedBehindTurn: true,
        );
        await _pump(tester, controller, glass: glass);

        await _submit(tester, '把这本书标成读完');
        expect(controller.sent.single.text, '把这本书标成读完');
        expect(_inputText(tester), isEmpty, reason: '交出去时输入框取走');

        await tester.tap(find.byKey(_stopKey));
        await _frames(tester);
        expect(controller.cancels, 1);
        expect(_inputText(tester), '把这本书标成读完');
        expect(find.byKey(_sendKey), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testWidgets('送达的不回填', (WidgetTester tester) async {
        final _GatedController controller = _GatedController();
        await _pump(tester, controller, glass: glass);

        await _submit(tester, '今天学了几张卡');
        controller.settle(AgentSendOutcome.delivered);
        await _frames(tester);
        expect(_inputText(tester), isEmpty);
        expect(find.byKey(_sendKey), findsOneWidget);
      });

      testWidgets('准备期间给「停止」、不发第二句；这期间新打的字与还回来的都留下', (
        WidgetTester tester,
      ) async {
        final _GatedController controller = _GatedController();
        await _pump(tester, controller, glass: glass);

        await _submit(tester, '第一句');
        // 还没有下场：控制器的 running 仍是 false（还在准备），输入栏给「停止」。
        expect(controller.running, isFalse);
        expect(find.byKey(_stopKey), findsOneWidget);
        expect(find.byKey(_sendKey), findsNothing);

        // 输入框这期间不锁：用户接着打字，回车也不会再发一句。
        await _type(tester, '接着想到的');
        await tester.testTextInput.receiveAction(TextInputAction.send);
        await _frames(tester);
        expect(controller.sent, hasLength(1));
        expect(_inputText(tester), '接着想到的');

        // 按停止把它作废：两边都不丢，还回来的在前。
        await tester.tap(find.byKey(_stopKey));
        await _frames(tester);
        expect(_inputText(tester), '第一句\n接着想到的');
        expect(find.byKey(_sendKey), findsOneWidget);
      });

      testWidgets('远端没送到（disposed）：还回输入框', (WidgetTester tester) async {
        final _GatedController controller = _GatedController();
        await _pump(tester, controller, glass: glass);

        await _submit(tester, '查一下这个词');
        controller.settle(AgentSendOutcome.disposed);
        await _frames(tester);
        expect(_inputText(tester), '查一下这个词');
      });

      testWidgets('没指派提供商（抛错）：还回输入框并引导去设置', (WidgetTester tester) async {
        final _GatedController controller = _GatedController();
        await _pump(tester, controller, glass: glass);

        await _submit(tester, '你好');
        controller.fail(StateError(kAiAgentNoProviderError));
        await _frames(tester);
        expect(_inputText(tester), '你好');
        expect(find.byType(SnackBar), findsOneWidget);
        expect(find.byKey(_sendKey), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testWidgets('附上的屏幕文字 / 截图随那句话一起还回；送达的不还', (WidgetTester tester) async {
        final _GatedController controller = _GatedController(
          acceptsImages: true,
        );
        await _pump(
          tester,
          controller,
          glass: glass,
          compact: true,
          screenCapture:
              ({bool keepImage = false, bool recognize = true}) async =>
                  ScreenTextCaptureResult(
                    ScreenTextCaptureStatus.ok,
                    text: '屏幕上的台词',
                    image: keepImage ? _png : null,
                  ),
        );

        await tester.tap(find.byKey(kAiAgentAttachScreenTextKey));
        await _frames(tester);
        expect(find.byKey(kAiAgentScreenTextChipKey), findsOneWidget);
        expect(find.byKey(kAiAgentScreenImageChipKey), findsOneWidget);

        await _submit(tester, '这句是什么意思');
        final _Sent first = controller.sent.single;
        expect(first.context?.extra[kAiAgentScreenTextKey], '屏幕上的台词');
        expect(first.images, 1);
        expect(find.byKey(kAiAgentScreenTextChipKey), findsNothing);
        expect(find.byKey(kAiAgentScreenImageChipKey), findsNothing);

        await tester.tap(find.byKey(_stopKey));
        await _frames(tester);
        expect(_inputText(tester), '这句是什么意思');
        expect(find.byKey(kAiAgentScreenTextChipKey), findsOneWidget);
        expect(find.byKey(kAiAgentScreenImageChipKey), findsOneWidget);

        // 原样再发一次：附件还在这句话上；这次送达，不再还回。
        await tester.tap(find.byKey(_sendKey));
        await _frames(tester);
        expect(controller.sent, hasLength(2));
        expect(
          controller.sent.last.context?.extra[kAiAgentScreenTextKey],
          '屏幕上的台词',
        );
        expect(controller.sent.last.images, 1);
        controller.settle(AgentSendOutcome.delivered);
        await _frames(tester);
        expect(_inputText(tester), isEmpty);
        expect(find.byKey(kAiAgentScreenTextChipKey), findsNothing);
        expect(find.byKey(kAiAgentScreenImageChipKey), findsNothing);
      });
    });
  }
}
