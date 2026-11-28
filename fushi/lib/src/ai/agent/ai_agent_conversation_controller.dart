import 'package:flutter/foundation.dart';
import 'package:fushi_core/fushi_core.dart' show AiAgentSessionSummary;
import 'package:fushi_engine/ai/agent/agent_session.dart';
import 'package:fushi_engine/ai/agent/agent_tool.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';

/// 本机没指派「AI 助手」提供商时 [AiAgentConversationController.send] 抛出的
/// `StateError` 的 message：界面只认这一条去引导用户配提供商，别的 `StateError`
/// 不是这回事。
const String kAiAgentNoProviderError = 'ai_agent_no_provider';

/// AI 助手对话界面（`AiAgentConversation`）依赖的控制器面：本机会话
/// （`AiAgentController`）与远端会话（`RemoteAiAgentSession`，整场在已配对电脑 /
/// 服务端上跑，spec §6.5）各实现一份，界面不区分两者。
///
/// 监听约定：条目、运行状态、待答卡片任何一样变了都要通知监听者（本机控制器把
/// 待答卡片的变化也并进来）。
abstract interface class AiAgentConversationController implements Listenable {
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

  /// 一轮正在跑（模型请求 / 工具执行 / 等用户点卡片）。
  bool get running;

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

  /// 说一句话；[images] 只在 [acceptsImages] 时才给。本机没指派提供商时抛
  /// `StateError(kAiAgentNoProviderError)`。
  ///
  /// 返回这句话的下场，**调用方必须消费**：不是 [AgentSendOutcome.delivered] /
  /// [AgentSendOutcome.empty] 就是没进对话（本机：还在准备 / 排队时被停止、或这场
  /// 对话被换掉、关掉；远端：这一次没送到执行设备——会话没了或没连上，回
  /// [AgentSendOutcome.disposed]），界面要把这句话连同随它提交的附件还给用户。
  Future<AgentSendOutcome> send(
    String text, {
    AgentUiContext? context,
    List<AiChatImage> images = const <AiChatImage>[],
  });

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
/// 存档列表的变化另走 [sessionsRevision]。
abstract interface class AiAgentSessionLibrary implements Listenable {
  /// 一轮正在跑：此时不切换 / 不新建（与「新对话」按钮同一判据），免得半截打断。
  bool get running;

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
