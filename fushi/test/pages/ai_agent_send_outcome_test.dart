// AI 助手对话界面与「这句话的下场」（`AiAgentConversationController.submit` /
// `takeSendReports`）：输入框与附件在交出去时取走，没进对话的要原样还给输入栏。
//
// 原缺陷：
// - `_send` 先清空输入框再 await、不看返回值——还在准备 / 排在续轮后面时被停止、
//   对话被换掉、远端没送到、没指派提供商，用户打的字（连同附上的屏幕文字 / 截图）
//   无提示地消失；
// - 「这句话还没有下场」只记在交出它的那个界面实例里：浮层展开成整页（同一个
//   控制器、新的界面实例）后停不掉它，它被作废时字也回不来；
// - 界面拿「抛没抛错」推断话进没进对话：已进对话后存档失败也回填一遍；
// - 「没指派提供商」以外的错成了未处理的异步异常，界面零提示。
//
// 断言（M3E 与 Cupertino 两套设计系统各跑一遍，逻辑只有一份）：
// - 假控制器（下场由测试决定）：停止 / 远端没送到 / 没指派提供商 / 准备出错 /
//   上一句没下场，都还回输入框，该提示的给提示，没有未处理异常；送达的不回填；
//   附件随那句话一起还回；
// - 真 `AiAgentController`（准备与模型请求由测试放行）：浮层发出后展开成整页再
//   停止 → 字回到整页的输入框；没有界面挂着时被作废 → 下一个挂上来的输入框取走；
//   准备期间「切换执行端」「新对话」「输入框」一起锁住；已进对话后存档失败不回填。
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/ai/agent/ai_agent_controller.dart';
import 'package:fushi/src/ai/agent/ai_agent_conversation_controller.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/ocr/screen_text_capture.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/pages/implementations/ai_agent_page.dart';
import 'package:fushi/src/pages/implementations/ai_agent_screen_text.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ai/agent/agent_session.dart';
import 'package:fushi_engine/ai/agent/agent_tool.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_model_pricing.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/ai/ai_settings.dart';
import 'package:fushi_engine/ai/mcp_client/mcp_client_config.dart';
import 'package:fushi_engine/ai/mcp_client/mcp_client_toolbox.dart';
import 'package:fushi_engine/ai/web_knowledge.dart';
import 'package:fushi_engine/ai/web_search.dart';
import 'package:material_ui/material_ui.dart';

typedef _Sent = ({String text, AgentUiContext? context, int images});

const AiAgentScreenAttachments _noAttachments = (text: null, image: null);

/// 下场由测试决定的控制器：[deliver] 挂着不回，直到测试 [settle]，或界面调了
/// [cancel] / [newSession]（按真控制器的口径回 stopped）。在途 / 回执那一半是
/// 生产的 [AiAgentSendOutbox]。
class _GatedController extends ChangeNotifier
    with AiAgentSendOutbox
    implements AiAgentConversationController {
  _GatedController({this.queuedBehindTurn = false, this.acceptsImages = false});

  /// 接下一句话的同时有一轮自动续轮在跑（这句话排在它后面）。
  final bool queuedBehindTurn;

  final List<_Sent> sent = <_Sent>[];
  int cancels = 0;
  Completer<AiAgentSendResult>? _pending;
  bool _running = false;

  void settle(AiAgentSendFate fate, {Object? error}) {
    _running = false;
    _pending?.complete(AiAgentSendResult(fate, error: error));
    _pending = null;
    notifyListeners();
  }

  @override
  final bool acceptsImages;
  @override
  bool get running => _running;

  @override
  Future<AiAgentSendResult> deliver(
    String text, {
    required AgentUiContext? context,
    required List<AiChatImage> images,
    required String? askId,
  }) {
    sent.add((text: text, context: context, images: images.length));
    final Completer<AiAgentSendResult> pending = Completer<AiAgentSendResult>();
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
    if (_pending != null) settle(AiAgentSendFate.stopped);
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

// ---------------------------------------------------------------------------
// 真控制器的测试替身：准备（连外部 MCP）与模型请求都由测试放行。
// ---------------------------------------------------------------------------

class _UnusedRef implements WidgetRef {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('测试走注入的 invoker，不碰 ref');
}

class _Settings implements AiSettingsSource {
  @override
  final List<AiProviderConfig> aiProviders = <AiProviderConfig>[
    AiProviderConfig(
      id: 'p1',
      presetId: 'openai',
      name: 'test',
      baseUrl: Uri.parse('https://api.openai.com/v1'),
      apiKeys: const <AiApiKey>[AiApiKey('sk-test')],
      model: 'gpt-test',
      protocol: AiWireProtocol.openAiCompatible,
    ),
  ];

  @override
  AiFeatureAssignments get aiFeatureAssignments =>
      const AiFeatureAssignments(defaultProviderId: 'p1');

  @override
  List<WebKnowledgeSite> get aiWebKnowledgeSites => const <WebKnowledgeSite>[];

  @override
  WebSearchConfig? get aiWebSearch => null;
}

/// 每次模型请求等 [gate]（非空时）放开才答。
class _GatedLlm implements AgentLlm {
  Completer<void>? gate;
  int requests = 0;

  @override
  bool get supportsTools => true;

  @override
  AiModelPricing get pricing => const AiModelPricing();

  @override
  Future<AiChatTurn> chat(
    List<AiChatMessage> messages,
    List<AiChatToolSpec> tools, {
    Future<void>? cancelled,
  }) async {
    requests++;
    await gate?.future;
    return const AiChatTurn(text: '好的', toolCalls: <AiChatToolCall>[]);
  }
}

/// 没有 server 的 MCP 工具箱；[gate] 非空时 `prepare` 等它（= 连外部 server 的那
/// 几秒），[failure] 非空时 `prepare` 抛它。
class _GatedMcp extends McpClientToolbox {
  _GatedMcp()
    : super(
        servers: () => const <McpServerConfig>[],
        connect: (McpServerConfig _) => throw UnsupportedError('没有 server'),
      );

  Completer<void>? gate;
  StateError? failure;

  @override
  Future<void> prepare() async {
    await gate?.future;
    final StateError? error = failure;
    if (error != null) throw error;
  }
}

const ValueKey<String> _inputKey = ValueKey<String>('ai-agent-input');
const ValueKey<String> _sendKey = ValueKey<String>('ai-agent-send');
const ValueKey<String> _stopKey = ValueKey<String>('ai-agent-stop');
const ValueKey<String> _newSessionKey = ValueKey<String>(
  'ai-agent-new-session',
);

/// 1×1 透明 PNG：截图 chip 的缩略图要能真解码。
final Uint8List _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA'
  '60e6kgAAAABJRU5ErkJggg==',
);

Future<void> _pumpApp(
  WidgetTester tester,
  Widget body, {
  required bool glass,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(800, 1000);
  addTearDown(tester.view.reset);
  final ThemeData base = buildFushiThemeData(
    scheme: buildFushiColorScheme(
      seedColor: kFushiDefaultSeed,
      brightness: Brightness.light,
    ),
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
      home: Scaffold(body: SizedBox(height: 900, child: body)),
    ),
  );
  await _frames(tester);
}

Future<void> _pump(
  WidgetTester tester,
  AiAgentConversationController controller, {
  required bool glass,
  bool compact = false,
  String? initialPrompt,
  AiAgentScreenCapture? screenCapture,
}) => _pumpApp(
  tester,
  AiAgentConversation(
    controller: controller,
    compact: compact,
    initialPrompt: AiAgentInitialPrompt.of(initialPrompt),
    screenCapture: screenCapture,
  ),
  glass: glass,
);

/// 运行中有进度动画，不能 pumpAndSettle。
Future<void> _frames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}

EditableText _field(WidgetTester tester, [Finder? within]) =>
    tester.widget<EditableText>(
      find.descendant(
        of: within == null
            ? find.byKey(_inputKey)
            : find.descendant(of: within, matching: find.byKey(_inputKey)),
        matching: find.byType(EditableText),
      ),
    );

String _inputText(WidgetTester tester, [Finder? within]) =>
    _field(tester, within).controller.text;

/// 输入框锁着（忙着时禁用）。
bool _inputLocked(WidgetTester tester, [Finder? within]) =>
    _field(tester, within).readOnly;

Future<void> _type(WidgetTester tester, String text) async {
  await tester.enterText(find.byKey(_inputKey), text);
  await tester.pump();
}

Future<void> _submit(WidgetTester tester, String text) async {
  await _type(tester, text);
  await tester.tap(find.byKey(_sendKey));
  await _frames(tester);
}

VoidCallback? _onPressed(WidgetTester tester, Finder button) =>
    tester.widget<FushiIconButtonControl>(button).onPressed;

void main() {
  test('控制器被换掉（远端会话没了）：没人取的回执、在途那句日后的回执都交给接手的控制器', () async {
    final _GatedController gone = _GatedController();
    final _GatedController heir = _GatedController();
    // 一句已经有了下场（没送到）、没人取；另一句还在途。
    gone.submit((text: '第一句', attachments: _noAttachments));
    gone.settle(AiAgentSendFate.undelivered);
    await pumpEventQueue();
    gone.submit((text: '第二句', attachments: (text: '屏幕文字', image: null)));

    gone.bequeathSendReports(heir);
    gone.settle(AiAgentSendFate.undelivered);
    await pumpEventQueue();

    final Object composer = Object();
    gone.attachComposer(composer);
    expect(gone.takeSendReports(composer), isEmpty, reason: '不留在被换掉的那个上');
    heir.attachComposer(composer);
    final List<AiAgentSendReport> taken = heir.takeSendReports(composer);
    expect(
      <String>[for (final AiAgentSendReport r in taken) r.draft.text],
      <String>['第一句', '第二句'],
    );
    expect(taken.last.draft.attachments.text, '屏幕文字');
    expect(heir.takeSendReports(composer), isEmpty, reason: '只交一次');
  });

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
        expect(find.byType(SnackBar), findsNothing, reason: '用户自己按的停止不另提示');
        expect(tester.takeException(), isNull);
      });

      testWidgets('送达的不回填', (WidgetTester tester) async {
        final _GatedController controller = _GatedController();
        await _pump(tester, controller, glass: glass);

        await _submit(tester, '今天学了几张卡');
        controller.settle(AiAgentSendFate.entered);
        await _frames(tester);
        expect(_inputText(tester), isEmpty);
        expect(find.byKey(_sendKey), findsOneWidget);
        expect(find.byType(SnackBar), findsNothing);
      });

      testWidgets('准备期间（running 仍为 false）整个输入栏按「忙」：给停止、输入框锁住、'
          '「新对话」点不动；按停止后这句话回到输入框', (WidgetTester tester) async {
        final _GatedController controller = _GatedController();
        await _pump(tester, controller, glass: glass, compact: true);

        await _submit(tester, '第一句');
        // 还没有下场：控制器的 running 仍是 false（还在准备）。
        expect((controller.running, controller.sending), (false, true));
        expect(find.byKey(_stopKey), findsOneWidget);
        expect(find.byKey(_sendKey), findsNothing);
        expect(_inputLocked(tester), isTrue);
        expect(_onPressed(tester, find.byKey(_newSessionKey)), isNull);

        await tester.tap(find.byKey(_stopKey));
        await _frames(tester);
        expect(_inputText(tester), '第一句');
        expect(_inputLocked(tester), isFalse);
        expect(find.byKey(_sendKey), findsOneWidget);
        expect(_onPressed(tester, find.byKey(_newSessionKey)), isNotNull);
      });

      testWidgets('远端没送到（undelivered）：还回输入框', (WidgetTester tester) async {
        final _GatedController controller = _GatedController();
        await _pump(tester, controller, glass: glass);

        await _submit(tester, '查一下这个词');
        controller.settle(AiAgentSendFate.undelivered);
        await _frames(tester);
        expect(_inputText(tester), '查一下这个词');
      });

      testWidgets('没指派提供商：还回输入框并引导去设置', (WidgetTester tester) async {
        final _GatedController controller = _GatedController();
        await _pump(tester, controller, glass: glass);

        await _submit(tester, '你好');
        controller.settle(AiAgentSendFate.noProvider);
        await _frames(tester);
        expect(_inputText(tester), '你好');
        expect(find.text(t.ai_agent_no_provider), findsOneWidget);
        expect(find.text(t.ai_agent_open_settings), findsOneWidget);
        expect(find.byKey(_sendKey), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testWidgets('准备出错（不是「没指派提供商」的 StateError）：还回输入框、说出原因，'
          '不成未处理的异步异常', (WidgetTester tester) async {
        final _GatedController controller = _GatedController();
        await _pump(tester, controller, glass: glass);

        await _submit(tester, '帮我查词');
        controller.settle(
          AiAgentSendFate.failed,
          error: StateError('mcp 连接失败'),
        );
        await _frames(tester);
        expect(_inputText(tester), '帮我查词');
        expect(find.textContaining('mcp 连接失败'), findsOneWidget);
        // 不是去设置的引导。
        expect(find.text(t.ai_agent_open_settings), findsNothing);
        expect(find.byKey(_sendKey), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testWidgets('上一句还没有下场时又交来一句：第二句还回输入框并提示，不抛、不进对话', (
        WidgetTester tester,
      ) async {
        final _GatedController controller = _GatedController();
        await _pump(tester, controller, glass: glass);

        await _submit(tester, '第一句');
        // 界面此刻锁着发不出第二句；别的入口（另一个界面实例的在途回调）交来时
        // 同样不许变成异常。
        controller.submit((text: '第二句', attachments: _noAttachments));
        await _frames(tester);
        expect(controller.sent, hasLength(1), reason: '第二句没有交给会话');
        expect(_inputText(tester), '第二句');
        expect(find.text(t.ai_agent_send_busy), findsOneWidget);
        expect(tester.takeException(), isNull);

        controller.settle(AiAgentSendFate.entered);
        await _frames(tester);
        expect(_inputText(tester), '第二句', reason: '第一句送达，不回填');
      });

      testWidgets('进了对话之后才出的错：不回填，只提示', (WidgetTester tester) async {
        final _GatedController controller = _GatedController();
        await _pump(tester, controller, glass: glass);

        await _submit(tester, '把字幕调大');
        controller.settle(AiAgentSendFate.entered, error: StateError('存档写不进去'));
        await _frames(tester);
        expect(_inputText(tester), isEmpty);
        expect(find.textContaining('存档写不进去'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testWidgets('没有界面挂着时留下的回执 + 随带的第一句：两边都留在输入框里', (
        WidgetTester tester,
      ) async {
        final _GatedController controller = _GatedController();
        // 上一个界面交出的话，在界面关掉之后才被作废。
        controller.submit((text: '旧的一句', attachments: _noAttachments));
        controller.cancel();
        await tester.pump();

        await _pump(tester, controller, glass: glass, initialPrompt: '新的一句');
        // 随带的第一句已发出（还没有下场）；留下的那句由这个输入框取走。
        expect(controller.sent.last.text, '新的一句');
        expect(_inputText(tester), '旧的一句');

        controller.settle(AiAgentSendFate.undelivered);
        await _frames(tester);
        expect(_inputText(tester), '新的一句\n旧的一句');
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
        controller.settle(AiAgentSendFate.entered);
        await _frames(tester);
        expect(_inputText(tester), isEmpty);
        expect(find.byKey(kAiAgentScreenTextChipKey), findsNothing);
        expect(find.byKey(kAiAgentScreenImageChipKey), findsNothing);
      });
    });

    group('真控制器：下场归控制器，不归界面实例（$design）', () {
      late FushiDatabase db;
      late _GatedLlm llm;
      late _GatedMcp mcp;

      setUp(() {
        db = FushiDatabase.forTesting(NativeDatabase.memory());
        llm = _GatedLlm();
        mcp = _GatedMcp();
      });

      tearDown(() => db.close());

      AiAgentController realController() {
        final AiAgentController controller = AiAgentController.forTesting(
          database: db,
          settings: _Settings(),
          opContext: OpContext(ref: _UnusedRef()),
          invoker: OpInvoker(
            OpCatalog.build(const <CtlRoute>[], const <OpDescription>[]),
          ),
          llmFactory: (AiProviderConfig _) => llm,
          mcpToolbox: mcp,
        );
        addTearDown(controller.dispose);
        return controller;
      }

      const ValueKey<String> overlayKey = ValueKey<String>('overlay');
      const ValueKey<String> pageKey = ValueKey<String>('page');

      /// 浮层（紧凑、随带第一句）与整页是同一个控制器上的两个界面实例；[shown]
      /// 决定此刻挂着哪几个。
      Widget shells(
        AiAgentController controller,
        ValueNotifier<List<ValueKey<String>>> shown, {
        String? overlayPrompt,
        VoidCallback? onSwitchExecutor,
      }) {
        final AiAgentInitialPrompt? prompt = AiAgentInitialPrompt.of(
          overlayPrompt,
        );
        return ValueListenableBuilder<List<ValueKey<String>>>(
          valueListenable: shown,
          builder: (BuildContext _, List<ValueKey<String>> keys, Widget? _) =>
              Column(
                children: <Widget>[
                  for (final ValueKey<String> key in keys)
                    Expanded(
                      key: key,
                      child: AiAgentConversation(
                        controller: controller,
                        compact: key == overlayKey,
                        initialPrompt: key == overlayKey ? prompt : null,
                        switchExecutorTooltip:
                            key == overlayKey && onSwitchExecutor != null
                            ? '换执行端'
                            : null,
                        onSwitchExecutor: onSwitchExecutor,
                      ),
                    ),
                ],
              ),
        );
      }

      testWidgets('浮层发出后展开成整页，在整页上按停止：这句话回到整页的输入框', (
        WidgetTester tester,
      ) async {
        mcp.gate = Completer<void>();
        final AiAgentController controller = realController();
        final ValueNotifier<List<ValueKey<String>>> shown =
            ValueNotifier<List<ValueKey<String>>>(<ValueKey<String>>[
              overlayKey,
            ]);
        addTearDown(shown.dispose);
        await _pumpApp(
          tester,
          shells(controller, shown, overlayPrompt: '把这本书标成读完'),
          glass: glass,
        );
        // 浮层的第一句在准备（连外部 MCP）：一轮还没起。
        expect((controller.running, controller.sending), (false, true));
        expect(_inputText(tester, find.byKey(overlayKey)), isEmpty);

        // 展开成整页：浮层退场动画期间两个实例同时挂着，随后浮层卸载。
        shown.value = <ValueKey<String>>[overlayKey, pageKey];
        await _frames(tester);
        shown.value = <ValueKey<String>>[pageKey];
        await _frames(tester);

        // 新实例从控制器知道那句话还没有下场：给「停止」、输入框锁着。
        final Finder page = find.byKey(pageKey);
        final Finder stop = find.descendant(
          of: page,
          matching: find.byKey(_stopKey),
        );
        expect(stop, findsOneWidget);
        expect(
          find.descendant(of: page, matching: find.byKey(_sendKey)),
          findsNothing,
        );
        expect(_inputLocked(tester, page), isTrue);

        await tester.tap(stop);
        // 停止作废了它：不等手上的准备（还卡着）收尾，话立刻回到输入框。
        await _frames(tester);
        expect(mcp.gate!.isCompleted, isFalse);
        expect(_inputText(tester, page), '把这本书标成读完');
        expect(_inputLocked(tester, page), isFalse);
        expect(
          find.descendant(of: page, matching: find.byKey(_stopKey)),
          findsNothing,
        );
        expect(controller.sending, isFalse);
        expect(controller.entries, isEmpty, reason: '没进对话');
        expect(llm.requests, 0);
        // 留在后台的准备之后收尾：什么都不再发生。
        mcp.gate!.complete();
        await _frames(tester);
        expect(_inputText(tester, page), '把这本书标成读完');
        expect((controller.entries.length, llm.requests), (0, 0));
        expect(tester.takeException(), isNull);
      });

      testWidgets('两个实例同时挂着时被作废：只还给后挂上的那个，不重复', (WidgetTester tester) async {
        mcp.gate = Completer<void>();
        final AiAgentController controller = realController();
        final ValueNotifier<List<ValueKey<String>>> shown =
            ValueNotifier<List<ValueKey<String>>>(<ValueKey<String>>[
              overlayKey,
            ]);
        addTearDown(shown.dispose);
        await _pumpApp(
          tester,
          shells(controller, shown, overlayPrompt: '第一句'),
          glass: glass,
        );
        shown.value = <ValueKey<String>>[overlayKey, pageKey];
        await _frames(tester);

        controller.cancel();
        await _frames(tester);
        expect(_inputText(tester, find.byKey(pageKey)), '第一句');
        expect(_inputText(tester, find.byKey(overlayKey)), isEmpty);
        mcp.gate!.complete();
      });

      testWidgets('浮层关掉后（没有界面挂着）才被作废：重开时这句话在输入框里', (WidgetTester tester) async {
        mcp.gate = Completer<void>();
        final AiAgentController controller = realController();
        final ValueNotifier<List<ValueKey<String>>> shown =
            ValueNotifier<List<ValueKey<String>>>(<ValueKey<String>>[
              overlayKey,
            ]);
        addTearDown(shown.dispose);
        await _pumpApp(
          tester,
          shells(controller, shown, overlayPrompt: '查一下这个词'),
          glass: glass,
        );
        expect(controller.sending, isTrue);

        shown.value = const <ValueKey<String>>[];
        await _frames(tester);
        // 别处把它作废（另一个终端的 cancel、删掉这场对话）。
        controller.cancel();
        await _frames(tester);
        expect(controller.sending, isFalse);
        mcp.gate!.complete();

        shown.value = <ValueKey<String>>[pageKey];
        await _frames(tester);
        expect(_inputText(tester, find.byKey(pageKey)), '查一下这个词');
        expect(tester.takeException(), isNull);
      });

      testWidgets('准备期间「切换执行端」「新对话」点不动（点了也不丢字）；准备完这句话照常进对话', (
        WidgetTester tester,
      ) async {
        mcp.gate = Completer<void>();
        final AiAgentController controller = realController();
        int switched = 0;
        final ValueNotifier<List<ValueKey<String>>> shown =
            ValueNotifier<List<ValueKey<String>>>(<ValueKey<String>>[
              overlayKey,
            ]);
        addTearDown(shown.dispose);
        await _pumpApp(
          tester,
          shells(
            controller,
            shown,
            overlayPrompt: '把字幕调大',
            onSwitchExecutor: () => switched++,
          ),
          glass: glass,
        );
        expect((controller.running, controller.sending), (false, true));

        expect(
          _onPressed(tester, find.byKey(kAiAgentExecutorSwitchKey)),
          isNull,
        );
        expect(_onPressed(tester, find.byKey(_newSessionKey)), isNull);
        await tester.tap(
          find.byKey(kAiAgentExecutorSwitchKey),
          warnIfMissed: false,
        );
        await tester.tap(find.byKey(_newSessionKey), warnIfMissed: false);
        await _frames(tester);
        expect(switched, 0);
        expect(controller.sending, isTrue, reason: '那句话没有被作废');

        mcp.gate!.complete();
        await _frames(tester);
        expect(controller.sending, isFalse);
        expect(
          controller.entries
              .where((AgentEntry e) => e.kind == AgentEntryKind.user)
              .single
              .text,
          '把字幕调大',
        );
        expect(_inputText(tester), isEmpty);
        expect(
          _onPressed(tester, find.byKey(kAiAgentExecutorSwitchKey)),
          isNotNull,
        );
        expect(_onPressed(tester, find.byKey(_newSessionKey)), isNotNull);
        expect(tester.takeException(), isNull);
      });

      testWidgets('已进对话后存档写库失败：不回填输入框，提示出错', (WidgetTester tester) async {
        llm.gate = Completer<void>();
        final AiAgentController controller = realController();
        await _pump(tester, controller, glass: glass);

        await _submit(tester, '把字幕调大');
        expect(controller.running, isTrue);
        expect(
          controller.entries.any((AgentEntry e) => e.text == '把字幕调大'),
          isTrue,
          reason: '已进对话',
        );

        // 这一轮跑着时库没了：收尾存档写不进去。
        await tester.runAsync(db.close);
        llm.gate!.complete();
        await _frames(tester);

        expect(controller.busy, isFalse);
        expect(_inputText(tester), isEmpty, reason: '话已在对话里，不再回到输入框');
        expect(
          controller.entries.any((AgentEntry e) => e.text == '把字幕调大'),
          isTrue,
        );
        expect(find.byType(SnackBar), findsOneWidget);
        expect(find.text(t.ai_agent_open_settings), findsNothing);
        expect(tester.takeException(), isNull);
      });

      testWidgets('准备出错（连外部工具抛 StateError）：话没进对话，回到输入框并说出原因', (
        WidgetTester tester,
      ) async {
        mcp.failure = StateError('mcp 握手失败');
        final AiAgentController controller = realController();
        await _pump(tester, controller, glass: glass);

        await _submit(tester, '帮我查词');
        expect(controller.busy, isFalse);
        expect(controller.entries, isEmpty);
        expect(llm.requests, 0);
        expect(_inputText(tester), '帮我查词');
        expect(find.textContaining('mcp 握手失败'), findsOneWidget);
        expect(find.byKey(_sendKey), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    });
  }
}
