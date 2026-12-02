import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ai/agent/agent_op_task.dart';
import 'package:fushi_engine/ai/agent/agent_session.dart';
import 'package:fushi_engine/ai/agent/agent_tool.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/ai/ai_settings.dart';
import 'package:fushi_engine/ai/mcp_client/mcp_client_config.dart';
import 'package:fushi_engine/ai/mcp_client/mcp_client_toolbox.dart';
import 'package:fushi_engine/foundation/engine_log.dart';

import 'package:fushi/src/ai/agent/ai_agent_conversation_controller.dart';
import 'package:fushi/src/ai/agent/ai_agent_in_process_ops.dart';
import 'package:fushi/src/ai/agent/ai_agent_session_archive.dart';
import 'package:fushi/src/ai/agent/ai_agent_toolbox.dart';
import 'package:fushi/src/ai/mcp_client/ai_mcp_client_runtime.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/ops/app_op_context.dart';
import 'package:fushi/src/ops/op_context.dart';

/// 本机没指派「AI 助手」提供商时 [AiAgentController.ensureSession] 抛出的
/// `StateError` 的 message（控制通道在调用前已用 `hasProvider` 挡掉）。
const String kAiAgentNoProviderError = 'ai_agent_no_provider';

/// 「AI 助手」当前可用的提供商；null = 未指派（不发任何请求，引导去设置）。
AiProviderConfig? resolveAiAgentProvider(AiSettingsSource settings) => settings
    .aiFeatureAssignments
    .resolve(AiFeature.agent, settings.aiProviders);

/// AI 页 / 浮层 / 终端共用的界面回调：确认卡片与候选卡片由用户在条目上点。
///
/// [AgentSession] 先把 pending 条目放进对话再调 [confirm] / [askChoice]，这里
/// 只挂一个 Completer，等界面调 [answerConfirm] / [answerChoice] 完成它。同一时刻
/// 最多一张待答卡片（loop 是串行的）。
class AiAgentUiHost implements AgentHost {
  Completer<bool>? _confirm;
  Completer<String?>? _choice;
  final ValueNotifier<int> pending = ValueNotifier<int>(0);

  bool get awaitingConfirm => _confirm != null;
  bool get awaitingChoice => _choice != null;

  @override
  Future<bool> confirm(AgentConfirmRequest request) {
    final Completer<bool> completer = Completer<bool>();
    _confirm = completer;
    pending.value++;
    return completer.future;
  }

  @override
  Future<String?> askChoice(String prompt, List<AgentChoiceOption> options) {
    final Completer<String?> completer = Completer<String?>();
    _choice = completer;
    pending.value++;
    return completer.future;
  }

  void answerConfirm(bool approved) {
    final Completer<bool>? completer = _confirm;
    _confirm = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete(approved);
    }
    pending.value++;
  }

  void answerChoice(String? id) {
    final Completer<String?>? completer = _choice;
    _choice = null;
    if (completer != null && !completer.isCompleted) completer.complete(id);
    pending.value++;
  }

  /// 会话被关掉 / 取消：待答卡片一律按「拒绝 / 取消」收尾，不替用户同意。
  void cancelPending() {
    answerConfirm(false);
    answerChoice(null);
  }
}

/// 没人看着的会话用的界面回调：要确认的一律拒绝，要选的一律取消（模型据此把那一处
/// 留给用户），立即返回、不挂起。
class AiAgentUnattendedHost extends AiAgentUiHost {
  @override
  Future<bool> confirm(AgentConfirmRequest request) async => false;

  @override
  Future<String?> askChoice(
    String prompt,
    List<AgentChoiceOption> options,
  ) async => null;
}

/// 一场进行中的 AI 助手对话 + 它的存档。整页与浮层拿同一个对象，展开 / 收回
/// 都不丢对话（spec §6.4）。
///
/// 同时是本机的会话库（[AiAgentSessionLibrary]）：随时新建 / 切换 / 续接存档会话、
/// 重命名、删除。存档每轮对话后整场重存；标题与所属 Profile 首次落库时定下，之后
/// 不随重存改写（[FushiDatabase.saveAiAgentSessionSnapshot]）。
class AiAgentController extends ChangeNotifier
    with AiAgentSendOutbox
    implements AiAgentConversationController, AiAgentSessionLibrary {
  AiAgentController._({
    required this.database,
    required this.settings,
    required OpContext opContext,
    AgentLlm Function(AiProviderConfig provider)? llmFactory,
    DateTime Function()? clock,
    AgentLiveSessions? live,
    AiAgentUiHost? host,
    AgentLimits limits = const AgentLimits(),
    Duration taskPollInterval = OpTaskWatcher.defaultPollInterval,
  }) : _opContext = opContext,
       _llmFactory = llmFactory,
       _limits = limits,
       _taskPollInterval = taskPollInterval,
       _clock = clock ?? DateTime.now,
       _live = live ?? appAgentLiveSessions,
       host = host ?? AiAgentUiHost() {
    // 待答卡片的变化也通知监听者（[AiAgentConversationController] 的约定）。
    this.host.pending.addListener(notifyListeners);
  }

  /// app 内唯一实例（需要 [appOpContext] 已登记）。
  static AiAgentController? _instance;

  static AiAgentController? get instanceOrNull {
    final OpContext? context = appOpContext;
    if (context == null) return null;
    return _instance ??= AiAgentController._(
      database: context.appModel.database,
      settings: context.appModel.prefsRepo,
      opContext: context,
    );
  }

  /// 不挂界面的独立会话（`fushi_cli ai ask`）：自带一个 [host]，确认 / 候选由终端
  /// 经控制通道作答；与 app 内的 AI 浮层互不干扰。
  static AiAgentController headless(OpContext context) => AiAgentController._(
    database: context.appModel.database,
    settings: context.appModel.prefsRepo,
    opContext: context,
  );

  /// 没人看着的独立会话（AI 管库自动复查，spec
  /// `docs/specs/2026-11-22-ai-library-agent-design.md` §7）：确认卡一律按拒绝、候选卡
  /// 一律按取消收尾（[AiAgentUnattendedHost]），绝不替用户表态，也不会挂住等人。
  /// 对话照常存档，「AI 操作记录」里能看、能整场撤销。没人能按「停止」，[limits]
  /// 用来给这场对话设 token 上限（[AgentLimits.maxSessionTokens]，BUG-5365）。
  static AiAgentController unattended(
    OpContext context, {
    AgentLimits limits = const AgentLimits(),
  }) => AiAgentController._(
    database: context.appModel.database,
    settings: context.appModel.prefsRepo,
    opContext: context,
    host: AiAgentUnattendedHost(),
    limits: limits,
  );

  @visibleForTesting
  static AiAgentController forTesting({
    required FushiDatabase database,
    required AiSettingsSource settings,
    required OpContext opContext,
    required AgentLlm Function(AiProviderConfig provider) llmFactory,
    OpInvoker? invoker,
    DateTime Function()? clock,
    AgentLiveSessions? live,
    McpClientToolbox? mcpToolbox,
    AgentLimits limits = const AgentLimits(),
    Duration taskPollInterval = OpTaskWatcher.defaultPollInterval,
  }) =>
      AiAgentController._(
          database: database,
          settings: settings,
          opContext: opContext,
          llmFactory: llmFactory,
          clock: clock,
          live: live ?? AgentLiveSessions(),
          limits: limits,
          taskPollInterval: taskPollInterval,
        )
        .._invoker = invoker
        .._mcp = mcpToolbox;

  final FushiDatabase database;
  final AiSettingsSource settings;
  final OpContext _opContext;
  final AgentLlm Function(AiProviderConfig provider)? _llmFactory;
  final DateTime Function() _clock;
  final AiAgentUiHost host;

  /// 本控制器新开会话的运行时限额（无人值守的复查设 token 上限）。
  final AgentLimits _limits;

  /// 长任务轮询间隔（只给测试注入）。
  final Duration _taskPollInterval;

  /// 进程里正打开着的会话（与互联 host 的远端会话共用）：别处开着的不续接。
  final AgentLiveSessions _live;

  OpInvoker? _invoker;
  AiAgentToolbox? _toolbox;
  McpClientToolbox? _mcp;
  ComposedAgentToolbox? _sessionToolbox;
  AgentSession? _session;
  AiChatClient? _client;
  StreamSubscription<void>? _changes;
  String _scene = 'general';
  bool _pruned = false;

  /// 当前这场所属 Profile 的 uid：续接存档时取存档的，新会话在第一句话前按激活
  /// Profile 解析。null = 还没解析（新会话尚未说话）。
  String? _sessionProfileUid;

  /// 删掉的会话 id：在途一轮结束时的收尾存档不能把它写回来。
  final Set<String> _deletedSessionIds = <String>{};

  final ValueNotifier<int> _sessionsRevision = ValueNotifier<int>(0);
  bool _disposed = false;

  AgentSession? get session => _session;

  bool get hasProvider => resolveAiAgentProvider(settings) != null;

  @override
  bool get acceptsImages =>
      resolveAiAgentProvider(settings)?.acceptsImages ?? false;

  @override
  bool get running => _session?.running ?? false;

  @override
  List<AgentEntry> get entries => _session?.entries ?? const <AgentEntry>[];

  @override
  int get undoableCount => _session?.undoableCount ?? 0;

  @override
  int get totalTokens => _session?.totalTokens ?? 0;

  @override
  AiChatUsage get usage => _session?.usage ?? const AiChatUsage();

  @override
  Map<String, double> get cost => _session?.cost ?? const <String, double>{};

  @override
  bool get awaitingConfirm => host.awaitingConfirm;

  @override
  bool get awaitingChoice => host.awaitingChoice;

  @override
  void answerConfirm(bool approved, {String? entryId}) {
    if (!_answers(AgentEntryKind.confirm, entryId)) return;
    host.answerConfirm(approved);
  }

  @override
  void answerChoice(String? id, {String? entryId}) {
    if (!_answers(AgentEntryKind.choice, entryId)) return;
    host.answerChoice(id);
  }

  /// [entryId] 为空（不指定卡片）或正是此刻最后一张 [kind] 卡片且仍待答时才作答。
  bool _answers(AgentEntryKind kind, String? entryId) {
    if (entryId == null) return true;
    final List<AgentEntry> all = entries;
    for (int i = all.length - 1; i >= 0; i--) {
      final AgentEntry entry = all[i];
      if (entry.kind != kind) continue;
      return entry.id == entryId && entry.status == AgentEntryStatus.pending;
    }
    return false;
  }

  /// 本机执行。
  @override
  String? get executorLabel => null;

  @override
  AiAgentSessionLibrary get sessionLibrary => this;

  /// 本机存档。
  @override
  String? get storedOn => null;

  @override
  String? get currentSessionId => _session?.id;

  @override
  bool get currentSessionUnsaved => _session?.entries.isEmpty ?? true;

  @override
  ValueListenable<int> get sessionsRevision => _sessionsRevision;

  @writesSyncKernelTable
  AiAgentToolbox get toolbox => _toolbox ??= AiAgentToolbox(
    invoker: _invoker ??= buildAppInProcessOpInvoker(
      _opContext,
      extra: buildAiAgentInProcessOps(_opContext),
    ),
    database: database,
    clock: _clock,
    taskPollInterval: _taskPollInterval,
  )..tasks.onFinished = _onTaskFinished;

  /// 用户接入的外部 MCP server 的工具箱（spec
  /// `docs/specs/2026-11-05-ai-mcp-client-design.md`）。每轮对话前 [send] 先
  /// `prepare()`，按设置增量连接 / 断开。
  McpClientToolbox get mcpToolbox =>
      _mcp ??= buildAiMcpClientToolbox(_mcpServers);

  /// 设置里的 MCP server 清单。只有真实偏好库才有（测试替身的 [settings] 没有）。
  List<McpServerConfig> _mcpServers() => switch (settings) {
    final PreferencesRepository prefs => prefs.aiMcpClientServers,
    _ => const <McpServerConfig>[],
  };

  /// 交给会话的工具箱：操作目录 + 外部 MCP 工具。
  @writesSyncKernelTable
  AgentToolbox get _agentToolbox => _sessionToolbox ??= ComposedAgentToolbox(
    toolbox,
    <AgentToolbox>[mcpToolbox],
  );

  /// 长任务结束（spec §6.1）：在当前这场对话里报告并自动续一轮，跑完存档。
  ///
  /// 对话换掉时它的轮询随之停掉（[_detach]），存档里的条目留在 running；下次续接
  /// 那场对话时 [_attach] 重新盯——任务已结束 / 已不存在的当场进终态并续一轮。
  void _onTaskFinished(
    String sessionId,
    String opId,
    String taskId,
    OpTaskStatus status,
  ) {
    final AgentSession? session = _session;
    if (session == null || session.id != sessionId) return;
    unawaited(
      _continueAfterTask(session, opId: opId, taskId: taskId, status: status),
    );
  }

  /// 任务结束后的续轮：出错记日志，无论如何都存档（与互联 host 会话层的
  /// `continueAfterOpTask` 同一口径）。
  Future<void> _continueAfterTask(
    AgentSession session, {
    required String opId,
    required String taskId,
    required OpTaskStatus status,
  }) async {
    try {
      await continueAgentSessionAfterOpTask(
        session,
        opId: opId,
        taskId: taskId,
        status: status,
      );
    } on Object catch (error, stack) {
      engineLog.log('AiAgentController.taskFinished', error, stack);
    } finally {
      try {
        await _save(session);
      } on Object catch (error, stack) {
        engineLog.log('AiAgentController.taskFinished.save', error, stack);
      }
    }
  }

  /// 没有会话就开一场（[scene] 记进存档，便于操作记录页分组）。
  @writesSyncKernelTable
  AgentSession ensureSession({String scene = 'general'}) {
    final AgentSession? existing = _session;
    if (existing != null) return existing;
    final AiProviderConfig? provider = resolveAiAgentProvider(settings);
    if (provider == null) throw StateError(kAiAgentNoProviderError);
    _scene = scene;
    final AgentSession session = AgentSession(
      id: _newSessionId(),
      llm: _llm(provider),
      toolbox: _agentToolbox,
      host: host,
      limits: _limits,
      clock: _clock,
    );
    _attach(session);
    return session;
  }

  /// [send] 的本机实现。长任务结束后的自动续轮不算 [sending]——新的一句话排在
  /// 续轮后面，不必让调用方重试；排队本身在 [AgentSession.send] 里，各宿主同一口径。
  ///
  /// 下场取自会话本身，不靠「抛没抛错」推断：还在准备 / 排在收尾那一轮后面时被
  /// [cancel]、或这场对话被换掉（[newSession] / [resume] / 删除 / 控制器销毁），
  /// 这句话就不进对话、不发模型请求；[AgentSendFailedAfterEntry] 与收尾存档失败
  /// 都发生在进了对话之后，仍回 [AiAgentSendFate.entered]，错放进结果并记日志。
  @override
  @writesSyncKernelTable
  Future<AiAgentSendResult> deliver(
    String text, {
    required AgentUiContext? context,
    required List<AiChatImage> images,
    required String? askId,
  }) async {
    if (_session == null && !hasProvider) {
      return const AiAgentSendResult(AiAgentSendFate.noProvider);
    }
    final AgentSession session = ensureSession(scene: context?.scene ?? _scene);
    unawaited(_pruneOnce());
    AiAgentSendResult result;
    try {
      // 准备交给 session.send 自己等：从这里起这句话就算接下了，准备期间与排队
      // 期间（长任务刚结束、收尾那一轮正在跑，续接存档对话时几乎必然）同一口径，
      // 停止 / 换对话都能作废它。
      final AgentSendOutcome outcome = await session.send(
        text,
        context: context,
        images: images,
        prepare: () => _prepareTurn(session),
        askId: askId,
      );
      // 与过线的两个入口同一个换算：先成提问的下场，再成这句话的下场。空白的一句
      // 不是一次提问；send 返回时下场已定，不会是「还没定」。
      result = AiAgentSendResult(switch (outcome.askState) {
        null => AiAgentSendFate.empty,
        final AgentAskState state => AiAgentSendFate.ofAsk(state)!,
      });
    } on AgentSendFailedAfterEntry catch (failure) {
      result = AiAgentSendResult(
        AiAgentSendFate.entered,
        error: failure.error,
        stackTrace: failure.stackTrace,
      );
    } on Object catch (error, stack) {
      // 会话在起这一轮之前抛的（准备出错）：话没进对话。
      result = AiAgentSendResult(
        AiAgentSendFate.failed,
        error: error,
        stackTrace: stack,
      );
    }
    if (result.error != null) {
      engineLog.log('AiAgentController.send', result.error!, result.stackTrace);
    }
    // 没进对话的那句没给这场对话添任何东西，没有要存的：下场立刻交回去（被作废的
    // 话立刻回到输入框），不排在一次写库后面。它被作废时还在跑的那一轮（长任务结束
    // 后的续轮）由起它的一方收尾存档（[_continueAfterTask]）；换对话时各自存。
    if (!result.entered) return result;
    try {
      await _save(session);
    } on Object catch (error, stack) {
      engineLog.log('AiAgentController.send.save', error, stack);
      // 存档没写成不改变话进没进对话；它那一轮没出错时把存档的错报给调用方。
      if (result.error == null) {
        result = AiAgentSendResult(
          result.fate,
          error: error,
          stackTrace: stack,
        );
      }
    }
    return result;
  }

  /// 一轮开始前的准备：认下这场对话归哪个 Profile、按设置连外部 MCP server。
  Future<void> _prepareTurn(AgentSession session) async {
    if (_sessionProfileUid == null) {
      final String active = await database.resolveActiveProfileUid();
      // 解析期间对话换掉了：归属是那一场的事，不写到别的对话头上。
      if (identical(session, _session)) _sessionProfileUid ??= active;
    }
    // MCP 工具按需加载，工具箱接口是同步的：本轮的 search / describe 读这次
    // prepare 的结果。连不上的 server 只记状态，不挡对话。准备期间这句话被作废时
    // 会话不等它（AgentSession.send），连接留在后台做完；下一句话再调到这里时
    // 工具箱按在途去重，接着等同一次连接，不重连。
    await mcpToolbox.prepare();
  }

  @override
  void cancel() {
    _session?.cancel();
    host.cancelPending();
  }

  /// 开一场新对话（旧的已在存档里）。
  @override
  Future<void> newSession() async {
    final AgentSession? previous = _session;
    cancel();
    if (previous != null) await _save(previous);
    _detach();
    notifyListeners();
    _sessionsRevision.value++;
  }

  /// 续接一场存档对话（「AI 操作记录」页与控制通道 `ai.ask --resume` 也走这里）。
  /// 切走之前先把当前这场存好；切到的就是当前这场时什么都不做。
  @writesSyncKernelTable
  Future<bool> resume(String sessionId) async {
    final AgentSession? current = _session;
    if (current != null && current.id == sessionId) return true;
    // 已配对设备正经互联开着它（或另一个控制器开着）：不开第二份。
    if (_live.contains(sessionId)) return false;
    final AiProviderConfig? provider = resolveAiAgentProvider(settings);
    final AiAgentSessionRow? row = await database.getAiAgentSession(sessionId);
    if (provider == null || row == null) return false;
    final Object? json;
    try {
      json = jsonDecode(row.payloadJson);
    } on FormatException {
      return false;
    }
    if (json is! Map) return false;
    cancel();
    if (current != null) await _save(current);
    // 读存档 / 存当前这场的间隙被别处抢先打开了。
    if (_live.contains(sessionId)) return false;
    _detach();
    _scene = row.scene;
    _attach(
      AgentSession.fromJson(
        Map<String, Object?>.from(json),
        llm: _llm(provider),
        toolbox: _agentToolbox,
        host: host,
        clock: _clock,
      ),
    );
    _sessionProfileUid = row.profileUid;
    notifyListeners();
    _sessionsRevision.value++;
    return true;
  }

  @override
  @writesSyncKernelTable
  Future<bool> switchToSession(String sessionId) => resume(sessionId);

  /// 当前 Profile 的会话，含互联 host 替已配对设备跑的远端会话（BUG-4067：host 端
  /// 也能看、能续接），远端会话补上发起设备的名字（[AiAgentSessionSummary.originDeviceName]）。
  @override
  Future<List<AiAgentSessionSummary>> listSessions() async {
    final List<AiAgentSessionSummary> sessions = await database
        .listAiAgentSessionSummaries(
          profileUid: await database.resolveActiveProfileUid(),
        );
    if (sessions.every((AiAgentSessionSummary s) => s.originPeerId.isEmpty)) {
      return sessions;
    }
    final Map<String, String> names = <String, String>{
      for (final FushiPairedPeerRow peer in await database.getPairedPeers())
        if ((peer.deviceName ?? '').trim().isNotEmpty)
          peer.peerId: peer.deviceName!.trim(),
    };
    return <AiAgentSessionSummary>[
      for (final AiAgentSessionSummary s in sessions)
        s.originPeerId.isEmpty
            ? s
            : s.withOriginDeviceName(names[s.originPeerId]),
    ];
  }

  @override
  Future<void> renameSession(String sessionId, String title) async {
    final String trimmed = title.trim();
    if (trimmed.isEmpty) return;
    await database.renameAiAgentSession(sessionId, trimmed);
    _sessionsRevision.value++;
  }

  @override
  Future<bool> deleteSession(String sessionId) async {
    // 已配对设备正经互联开着它：那边收尾时会把它写回来，不删。
    if (_live.contains(sessionId) && _session?.id != sessionId) return false;
    _deletedSessionIds.add(sessionId);
    if (_session?.id == sessionId) {
      cancel();
      _detach();
      notifyListeners();
    }
    await database.deleteAiAgentSession(sessionId);
    _sessionsRevision.value++;
    return true;
  }

  /// 切过 Profile 之后再打开 AI 助手：手上这场属于别的 Profile（它不会出现在当前
  /// 会话列表里），不忙就换成一场新对话；归属不明的旧存档、还没说话的新会话不动。
  Future<void> syncWithActiveProfile() async {
    final AgentSession? session = _session;
    final String? owner = _sessionProfileUid;
    if (session == null || busy || owner == null || owner.isEmpty) return;
    final String active = await database.resolveActiveProfileUid();
    // 解析期间会话换了 / 开始跑了：以那边为准，不在这里抢着换。
    if (owner == active || !identical(session, _session) || busy) return;
    await newSession();
  }

  @override
  Future<AgentUndoResult> undoEntry(String entryId) async {
    final AgentSession? session = _session;
    if (session == null) {
      return const AgentUndoResult(AgentUndoStatus.notUndoable);
    }
    final AgentUndoResult result = await session.undoEntry(entryId);
    await _save(session);
    return result;
  }

  @override
  Future<List<AgentUndoResult>> undoAll() async {
    final AgentSession? session = _session;
    if (session == null) return const <AgentUndoResult>[];
    final List<AgentUndoResult> results = await session.undoAll();
    await _save(session);
    return results;
  }

  AgentLlm _llm(AiProviderConfig provider) {
    final AgentLlm Function(AiProviderConfig provider)? factory = _llmFactory;
    if (factory != null) return factory(provider);
    _client?.close();
    final AiChatClient client = AiChatClient();
    _client = client;
    return AiClientAgentLlm(client: client, provider: provider);
  }

  @writesSyncKernelTable
  void _attach(AgentSession session) {
    _live.claim(session.id);
    _session = session;
    _changes = session.changes.listen((_) => notifyListeners());
    // 续接的会话带着存档里仍是 running 的任务：重新盯（新开的会话没有，空转）。
    rewatchAgentSessionOpTasks(session, toolbox.tasks);
  }

  void _detach() {
    unawaited(_changes?.cancel());
    _changes = null;
    final AgentSession? session = _session;
    if (session != null) {
      _live.release(session.id);
      // 这场离开内存：停掉它的任务轮询，下次续接时重新盯。
      _toolbox?.tasks.release(session.id);
    }
    session?.dispose();
    _session = null;
    _sessionProfileUid = null;
  }

  /// 存 [session] 这一场（显式传入：在途一轮收尾时当前会话可能已经换成别的）。
  /// 删掉的会话不写回。已不是当前这场时只更新内容（标题 / 归属 / 场景首次落库时
  /// 已定，[FushiDatabase.saveAiAgentSessionSnapshot] 重存不改它们）。
  Future<void> _save(AgentSession session) async {
    if (session.entries.isEmpty || _deletedSessionIds.contains(session.id)) {
      return;
    }
    final bool current = identical(session, _session);
    await saveAiAgentSessionArchive(
      database,
      session,
      scene: current ? _scene : await _archivedSceneOf(session.id),
      now: _clock(),
      profileUid: current ? _sessionProfileUid : null,
    );
    // 控制器已销毁（在途一轮的收尾存档晚到）：存档照写，只是没人再听列表信号。
    if (!_disposed) _sessionsRevision.value++;
  }

  /// 已切走的会话收尾存档时沿用它存档里的场景（没有存档就是还没落过库的新会话）。
  Future<String> _archivedSceneOf(String sessionId) async =>
      (await database.getAiAgentSession(sessionId))?.scene ?? 'general';

  Future<void> _pruneOnce() async {
    if (_pruned) return;
    _pruned = true;
    await pruneAiAgentArchive(database, now: _clock());
  }

  String _newSessionId() {
    final Random random = Random.secure();
    final String suffix = List<String>.generate(
      6,
      (_) => random.nextInt(36).toRadixString(36),
    ).join();
    return 'ai${_clock().millisecondsSinceEpoch.toRadixString(36)}$suffix';
  }

  @override
  void dispose() {
    host.pending.removeListener(notifyListeners);
    _disposed = true;
    cancel();
    _detach();
    _sessionsRevision.dispose();
    _toolbox?.dispose();
    unawaited(_mcp?.close());
    _client?.close();
    super.dispose();
  }
}
