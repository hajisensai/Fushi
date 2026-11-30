import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:fushi_cli/fushi_cli.dart' show AgentAskState;
import 'package:fushi_core/fushi_core.dart' show AiAgentSessionSummary;
import 'package:fushi_engine/ai/agent/agent_session.dart';
import 'package:fushi_engine/ai/agent/agent_tool.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';

/// 附进上下文时用的键（模型在 `screenText` 下读到屏幕全文）。
const String kAiAgentScreenTextKey = 'screenText';

/// 随一句话提交的附件：屏幕文字（进上下文）与截图（作为这句的图片）。
typedef AiAgentScreenAttachments = ({String? text, Uint8List? image});

/// 用户交出去的一句话：文字加随它提交的附件。没进对话时原样还给输入栏。
typedef AiAgentDraft = ({String text, AiAgentScreenAttachments attachments});

/// 截图 → 发给模型的图片；没附图时为空表。
List<AiChatImage> aiAgentImagesFor(Uint8List? image) => image == null
    ? const <AiChatImage>[]
    : <AiChatImage>[AiChatImage(bytes: image)];

/// 把屏幕文字并进本句的上下文：[base] 为空（没有页面上下文 / 用户点掉了上下文
/// chip）时新起一份 `general` 上下文。[screenText] 为空时原样返回 [base]。
AgentUiContext? aiAgentContextWithScreenText(
  AgentUiContext? base,
  String? screenText,
) {
  if (screenText == null || screenText.isEmpty) return base;
  return AgentUiContext(
    scene: base?.scene ?? 'general',
    page: base?.page,
    itemKind: base?.itemKind,
    itemId: base?.itemId,
    itemTitle: base?.itemTitle,
    position: base?.position,
    extra: <String, Object?>{
      ...?base?.extra,
      kAiAgentScreenTextKey: screenText,
    },
  );
}

/// 一场对话此刻在不在忙。对话界面与会话列表都只看 [AiAgentActivityBusy.busy]
/// 这一个口径，不各自挑 [running] 或 [sending]。
abstract interface class AiAgentActivity {
  /// 一轮正在跑（模型请求 / 工具执行 / 等用户点卡片）。
  bool get running;

  /// 用户交出去的一句话还没有下场：从接下它到它那一轮跑完，含准备（解析 Profile /
  /// 连外部工具）、排在长任务续轮后面等、以及发往执行设备的请求在途。这段里
  /// [running] 可以是 false。
  bool get sending;
}

extension AiAgentActivityBusy on AiAgentActivity {
  /// 忙：此时不发下一句、不新建 / 切换对话、不切换执行端，输入栏给「停止」。
  bool get busy => running || sending;
}

/// 一句话的下场（[AiAgentConversationController.send]）。
enum AiAgentSendFate {
  /// 进了对话：用户条目与模型历史里都有了。它那一轮怎么停的看条目；之后收尾出的
  /// 错在 [AiAgentSendResult.error]。
  entered,

  /// 空白的一句，什么都没做。
  empty,

  /// 没进对话：还在准备 / 排队时用户按了停止。
  stopped,

  /// 没进对话：这场对话被换掉 / 删掉 / 关掉了。
  closed,

  /// 没进对话：本机没指派「AI 助手」提供商。
  noProvider,

  /// 没进对话：上一句还没有下场。
  busy,

  /// 没进对话：这一次没送到执行设备（远端会话没了 / 没连上 / 请求出错）。
  undelivered,

  /// 没进对话：准备这一轮时出了错（[AiAgentSendResult.error]）。
  failed;

  /// 会话给一次提问记的下场（[AgentAskState]）对应这句话的哪个下场；还没定
  /// （[AgentAskState.queued]）为 null。本机会话（经 `AgentSendOutcome.askState`）
  /// 与远端会话（读执行设备快照里的 `asks`）都从这里换算，命令行按同一个枚举的
  /// [AgentAskState.entered] 判——三个入口对「话有没有送到」是同一个答案。
  static AiAgentSendFate? ofAsk(AgentAskState state) => switch (state) {
    AgentAskState.queued => null,
    AgentAskState.running || AgentAskState.delivered => AiAgentSendFate.entered,
    AgentAskState.cancelled => AiAgentSendFate.stopped,
    AgentAskState.disposed => AiAgentSendFate.closed,
    AgentAskState.busy => AiAgentSendFate.busy,
    AgentAskState.failed => AiAgentSendFate.failed,
  };

  /// 这句话没进对话，要连同附件还给用户。
  bool get returnsDraft => this != entered && this != empty;
}

/// [AiAgentConversationController.send] 的结果：话进没进对话（[fate]）与出没出错
/// （[error]）是两件事——进了对话之后才出的错（存档写库失败、那一轮里模型客户端
/// 以外的异常、紧跟的续轮出错）仍是 [AiAgentSendFate.entered]，不还回输入栏。
final class AiAgentSendResult {
  const AiAgentSendResult(this.fate, {this.error, this.stackTrace});

  final AiAgentSendFate fate;

  /// 出的错；null = 没出错。
  final Object? error;
  final StackTrace? stackTrace;

  bool get entered => fate == AiAgentSendFate.entered;
}

/// 界面经 [AiAgentConversationController.submit] 交出去的一句话的回执：没进对话
/// （草稿要还回输入栏），或进了对话之后出了错（只提示）。
final class AiAgentSendReport {
  const AiAgentSendReport(this.draft, this.result);

  final AiAgentDraft draft;
  final AiAgentSendResult result;
}

/// [AiAgentConversationController] 里「一句话在途 / 回执」那一半的唯一实现（本机
/// 控制器、远端会话共用）：一个控制器同一时刻只有一句话在途（[sending]），在途时
/// 再 [send] 回 [AiAgentSendFate.busy]；[submit] 把没顺利进对话的话记成回执，等
/// 此刻挂着的输入栏取走。实现方只写 [deliver]。
mixin AiAgentSendOutbox on ChangeNotifier {
  bool _sending = false;
  bool _outboxDisposed = false;
  final List<AiAgentSendReport> _reports = <AiAgentSendReport>[];

  /// 接手回执的控制器（[bequeathSendReports]）；null = 自己留着。
  AiAgentSendOutbox? _heir;

  /// 此刻挂着的输入栏，后挂的在后。
  final List<Object> _composers = <Object>[];

  bool get acceptsImages;

  bool get sending => _sending;

  /// 把这句话送进对话并给出准确的下场。**不抛错**：出的错放进结果。只在没有别的
  /// 话在途时被调用。[askId] 见 [AiAgentConversationController.send]。
  @protected
  Future<AiAgentSendResult> deliver(
    String text, {
    required AgentUiContext? context,
    required List<AiChatImage> images,
    required String? askId,
  });

  Future<AiAgentSendResult> send(
    String text, {
    AgentUiContext? context,
    List<AiChatImage> images = const <AiChatImage>[],
    String? askId,
  }) async {
    if (_sending) return const AiAgentSendResult(AiAgentSendFate.busy);
    _sending = true;
    _outboxChanged();
    try {
      return await deliver(
        text,
        context: context,
        images: images,
        askId: askId,
      );
    } finally {
      _sending = false;
      _outboxChanged();
    }
  }

  void submit(AiAgentDraft draft, {AgentUiContext? context}) =>
      unawaited(_submit(draft, context));

  Future<void> _submit(AiAgentDraft draft, AgentUiContext? context) async {
    final AiAgentSendResult result = await send(
      draft.text,
      context: aiAgentContextWithScreenText(context, draft.attachments.text),
      // 截图只在模型能收图时附上；发送前模型换成了不能收图的，图就不发。
      images: acceptsImages
          ? aiAgentImagesFor(draft.attachments.image)
          : const <AiChatImage>[],
    );
    final bool settled =
        result.fate == AiAgentSendFate.empty ||
        (result.entered && result.error == null);
    if (!settled) _report(AiAgentSendReport(draft, result));
  }

  /// 记一条回执。自己已经关掉也照记（不通知）：等 [bequeathSendReports] 交出去，
  /// 不因为控制器被换掉就把用户的字丢了。
  void _report(AiAgentSendReport report) {
    final AiAgentSendOutbox? heir = _heir;
    if (heir != null) return heir._report(report);
    _reports.add(report);
    _outboxChanged();
  }

  /// 这个控制器被换掉了（远端会话没了、换了执行设备）：还没人取的回执、连同此刻
  /// 在途那句话日后的回执，都改交给 [heir]——它的输入栏来取。
  void bequeathSendReports(AiAgentSendOutbox heir) {
    if (identical(heir, this)) return;
    _heir = heir;
    final List<AiAgentSendReport> pending = List<AiAgentSendReport>.of(
      _reports,
    );
    _reports.clear();
    pending.forEach(heir._report);
  }

  void attachComposer(Object composer) => _composers.add(composer);

  void detachComposer(Object composer) {
    _composers.remove(composer);
    // 回执改由前一个输入栏接：它要被叫醒。此刻可能正在拆组件树，不能同步通知。
    if (_reports.isNotEmpty && _composers.isNotEmpty) {
      scheduleMicrotask(_outboxChanged);
    }
  }

  List<AiAgentSendReport> takeSendReports(Object composer) {
    if (_reports.isEmpty ||
        _composers.isEmpty ||
        !identical(_composers.last, composer)) {
      return const <AiAgentSendReport>[];
    }
    final List<AiAgentSendReport> taken = List<AiAgentSendReport>.of(_reports);
    _reports.clear();
    return taken;
  }

  void _outboxChanged() {
    if (!_outboxDisposed) notifyListeners();
  }

  @override
  void dispose() {
    _outboxDisposed = true;
    super.dispose();
  }
}

/// AI 助手对话界面（`AiAgentConversation`）依赖的控制器面：本机会话
/// （`AiAgentController`）与远端会话（`RemoteAiAgentSession`，整场在已配对电脑 /
/// 服务端上跑，spec §6.5）各实现一份，界面不区分两者。
///
/// 监听约定：条目、运行状态（[running] / [sending]）、待答卡片、待取的发送回执
/// （[takeSendReports]）任何一样变了都要通知监听者（本机控制器把待答卡片的变化也
/// 并进来）。
abstract interface class AiAgentConversationController
    implements Listenable, AiAgentActivity {
  /// 当前对话的条目（没有会话时为空）。
  List<AgentEntry> get entries;

  /// 本场还能撤销的写操作数。
  int get undoableCount;

  /// 本场累计 token 用量。
  int get totalTokens;

  /// 本场累计 token 用量的分项（输入 / 输出 / 缓存读写）。
  AiChatUsage get usage;

  /// 本场累计费用（币种 → 金额）；执行设备的提供商没填单价时为空。
  Map<String, double> get cost;

  /// 有一张确认卡片 / 候选卡片在等用户点。
  bool get awaitingConfirm;
  bool get awaitingChoice;

  /// 作答确认卡片 / 候选卡片（null = 都不是）。[entryId] 是被点的那张卡片的
  /// 条目 id：给了就只答那一张，与此刻待答的不符（晚到 / 旧卡）即忽略。
  void answerConfirm(bool approved, {String? entryId});
  void answerChoice(String? id, {String? entryId});

  /// 执行这场对话的模型能不能收图（提供商勾了「支持图片输入」）。远端会话按
  /// 不能处理：截图只在本机发给本机配的模型。
  bool get acceptsImages;

  /// 说一句话并等它的下场；[images] 只在 [acceptsImages] 时才给。**不抛错**：话进没
  /// 进对话看 [AiAgentSendResult.fate]，出的错在 [AiAgentSendResult.error]——两者
  /// 互不推断（进了对话之后才出的错仍是 [AiAgentSendFate.entered]）。
  ///
  /// 远端会话的下场取自执行设备快照里按提问 id 记的那一项（`asks`），与本机同一
  /// 口径：在那边排队时被停止 / 会话被关、上一句没跑完没接，都如实回来。只有执行
  /// 设备是不回报下场的老版本时，才退回「接没接下这次动作」（接下即
  /// [AiAgentSendFate.entered]）。
  ///
  /// [askId]：这次提问的 id，下场按它记进会话的提问下场表（`AgentSession.asks`），
  /// 不等这次调用返回的调用方（控制通道）按它去读。不给时本机不记账，远端自己取
  /// 一个。
  ///
  /// 这是给不带输入栏的调用方（控制通道、无人值守复查）用的；界面一律走 [submit]。
  Future<AiAgentSendResult> send(
    String text, {
    AgentUiContext? context,
    List<AiChatImage> images = const <AiChatImage>[],
    String? askId,
  });

  /// 输入栏的发送入口：交出 [draft] 就返回，不等、不抛。屏幕文字并进 [context]，
  /// 截图只在 [acceptsImages] 时发给模型。
  ///
  /// 这句话的下场不归交出它的那个界面实例管（浮层展开成整页、关掉重开，实例就换
  /// 了）：没进对话的（[AiAgentSendFate.returnsDraft]）与进了对话之后出错的记成
  /// 回执留在控制器里，由此刻挂着的输入栏 [takeSendReports] 取走。
  void submit(AiAgentDraft draft, {AgentUiContext? context});

  /// 输入栏挂上 / 卸下时登记（[composer] 只当身份用）。回执只交给最后挂上、还
  /// 挂着的那一个；一个都没有时留着，等下一个挂上来的取。
  void attachComposer(Object composer);
  void detachComposer(Object composer);

  /// 取走待处理的回执（按交出的先后）。[composer] 不是该接的那一个时回空表。
  /// 有新回执、或该接的输入栏换了人时通知监听者。
  List<AiAgentSendReport> takeSendReports(Object composer);

  Future<AgentUndoResult> undoEntry(String entryId);

  Future<List<AgentUndoResult>> undoAll();

  /// 停止当前一轮；待答卡片按「拒绝 / 取消」收尾。
  void cancel();

  /// 开一场新对话。
  Future<void> newSession();

  /// 在哪台设备上执行（远端会话 = 那台设备的名字；本机 = null）。
  String? get executorLabel;

  /// 多会话管理（新建 / 切换 / 浏览历史 / 重命名 / 删除）。本机会话是本机存档；
  /// 远端会话是执行设备上「这台设备发起的」那些（互联 `/api/assistant/history`，
  /// BUG-4067）。执行设备是老版本、没宣告会话历史时为 null。
  AiAgentSessionLibrary? get sessionLibrary;
}

/// AI 助手的会话库：对话存档（本机 `ai_agent_sessions` 按当前 Profile 过滤；远端是
/// 执行设备上这台设备发起的会话）加上「正在说的是哪一场」。会话列表界面只依赖这一面。
///
/// 监听约定同 [AiAgentConversationController]：当前会话 / 运行状态变了通知监听者；
/// 存档列表的变化另走 [sessionsRevision]。忙着（[AiAgentActivityBusy.busy]）时界面
/// 不切换 / 不新建，免得半截打断。
abstract interface class AiAgentSessionLibrary
    implements Listenable, AiAgentActivity {
  /// 当前这场的 id；还没开过会话（或刚点了新对话、尚未说话）时为 null。
  String? get currentSessionId;

  /// 当前这场还没落库（新会话说第一句话之前）：列表里要单独画一行「新对话」。
  bool get currentSessionUnsaved;

  /// 会话列表需要重新读取的信号：存档写入 / 改名 / 删除 / 切换都会加一。
  ValueListenable<int> get sessionsRevision;

  /// 当前 Profile 的会话（最近更新的在前），含归属不明的旧存档。
  Future<List<AiAgentSessionSummary>> listSessions();

  /// 会话存在哪台设备上：null = 本机；远端会话库 = 执行设备的名字（列表的说明文字
  /// 据此说「保存在那台设备上」）。
  String? get storedOn;

  /// 切到一场存档会话（先把当前这场存好）。存档不在 / 读不出 / 没指派提供商时
  /// 返回 false，当前会话不动。
  Future<bool> switchToSession(String sessionId);

  /// 开一场新对话（当前这场已在存档里）。
  Future<void> newSession();

  /// 重命名；[title] 去首尾空白后为空则不改。
  Future<void> renameSession(String sessionId, String title);

  /// 删除一场会话的存档（操作记录保留，仍可在「AI 操作记录」里撤销）。删的是
  /// 当前这场时，先停下正在跑的一轮，再换成一场新对话。这场此刻正在别处打开着
  /// （已配对设备经互联续接着 / host 本机开着）→ 不删，返回 false。
  Future<bool> deleteSession(String sessionId);
}
