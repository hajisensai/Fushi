/// 互联 host 的「AI 助手」会话（spec `docs/specs/2026-10-26-ai-operations-agent-design.md`
/// §6.5）：手机没配 AI 时，整场 agent 会话交给已配对的电脑 / 服务端跑——用 host
/// **自己的** AI 指派、host 自己描述的操作目录，写操作的记账与撤销也落在 host 上。
///
/// 手机只收与语言无关的快照、只发动作：
///
/// ```
/// 快照  {entries: [AgentEntry.toJson…], running, tokens, undoable,
///        pending?: {kind: confirm|choice, entryId}, tools?: {source, count},
///        lastUndo?: {seq, results: [{entryId?, status, message?}]},
///        asks: [{id, state}]}
/// 动作  {type: text, text, context?, askId?}
///       {type: answerConfirm, approve, entryId?}
///       {type: answerChoice, choice?, entryId?}
///       {type: undo, entryId}
///       {type: undoAll}
///       {type: cancel}
/// ```
///
/// 作答带 `entryId` 时只答那一张卡片，与此刻待答的不符（晚到 / 点的是旧卡）即原样
/// 忽略；不带时答当前那张（旧客户端）。
///
/// `text` 动作带 `askId`（手机给这句话取的随机串）时，host 把这句话的下场记进快照的
/// `asks`（[AgentSession.asks]，短码见 `AgentAskState`）：接下了 / 进了对话 / 被停止
/// 作废 / 会话已关 / 上一句没跑完没接。手机据此把没进对话的话还回输入框。同一个
/// `askId` 再发一次（重发）什么都不做，下场照旧在 `asks` 里。不带 `askId` 的旧客户端
/// 照旧：不记账，上一句没跑完时再说的一句原样忽略。
///
/// 条目里没有 UI 文案（停止原因是短码、工具名是目录 id），手机按自己的语言渲染。
/// 确认卡片与候选卡片由一个 Completer 型 [AgentHost] 等手机作答；会话关闭 / 取消时
/// 一律按「拒绝 / 取消」收尾，**绝不替用户同意**。
///
/// 会话历史（BUG-4067，能力位 [kHostAssistantAgentHistoryKey] = 协议版本）：host 把远端
/// 会话按**发起设备**存档（[AgentSessionHistoryStore]），已配对设备能列出 / 续接 /
/// 改名 / 删除自己发起的那些（[HostAssistantHistoryProvider]）；共享口令开的会话认不出
/// 设备，不给任何设备列。同一场会话一个进程里只许一处打开（[AgentLiveSessions]）。
///
/// 另有 [CompositeHostAssistantProvider]：把多个 provider（AI 下视频、AI 助手…）按
/// feature 合成一个，让一台 host 同时宣告多种会话。
library;

import 'dart:async';
import 'dart:math';

import 'package:fushi_cli/fushi_cli.dart'
    show
        OpTaskStatus,
        OpTaskWatcher,
        kAgentAskIdKey,
        kAgentAsksKey,
        parseAgentAskId;
import 'package:fushi_core/fushi_core.dart' show AiAgentSessionSummary;
import 'package:fushi_engine/ai/agent/agent_op_task.dart';
import 'package:fushi_engine/ai/agent/agent_session.dart';
import 'package:fushi_engine/ai/agent/agent_session_archive.dart';
import 'package:fushi_engine/ai/agent/agent_tool.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/sync/assistant/host_assistant.dart';
import 'package:fushi_engine/sync/assistant/video_acquisition_assistant_host.dart'
    show kHostAssistantReasonDisabled;

/// 能力位里 AI 助手工具集的键：`{source, count}`。`source` = 谁描述的操作
/// （`app` / `server`），`count` = 当前可用的操作数（不含元工具）。
const String kHostAssistantAgentToolsKey = 'agentTools';

/// 能力位里按 feature 给的不可用短码：`{feature: reason}`。一台 host 可以 AI 下视频
/// 能开、AI 助手没指派提供商——顶层 `reason` 只在全部开不了时才有，客户端靠它分辨。
const String kHostAssistantReasonsKey = 'reasons';

/// 能力位里远端会话历史的协议版本键（BUG-4067）。没有这个键的 host（老版本 / 没有
/// 存档的装配）不支持 `/api/assistant/history` 与 `resume`。
const String kHostAssistantAgentHistoryKey = 'agentHistory';

/// 当前的会话历史协议版本：1 = 列表 / 续接 / 改名 / 删除。
const int kHostAssistantAgentHistoryVersion = 1;

/// 409 短码：要续接（或删除）的会话此刻正在别处打开着（host 本机 / 另一台设备）。
const String kHostAssistantReasonInUse = 'in_use';

/// 快照里待答卡片的种类。
const String kAgentPendingConfirm = 'confirm';
const String kAgentPendingChoice = 'choice';

/// 开一场 host 执行的 agent 会话要的零件：模型、工具箱、工具箱的长任务轮询、会话
/// 结束时释放什么。
class AgentSessionParts {
  const AgentSessionParts({
    required this.llm,
    required this.toolbox,
    this.tasks,
    this.release,
  });

  final AgentLlm llm;
  final AgentToolbox toolbox;

  /// 工具箱的长任务轮询（没有长任务的工具箱不给）。装配方只交出这个对象：结束通知
  /// 由 [AgentAssistantHost] 接到 [AgentAssistantHostSession.continueAfterOpTask]
  /// （只认本场会话、出错记日志、跑完存档）——装配方拿不到会话对象，绕不开这条路径。
  /// 续接存档会话时 host 也用它重新盯存档里仍是 running 的任务。
  final OpTaskWatcher? tasks;

  /// 会话关闭时调用（释放模型客户端、停任务轮询…）。
  final void Function()? release;
}

/// 按客户端语言开会话的零件（host 现取指派与工具箱）。
typedef AgentSessionOpener = Future<AgentSessionParts> Function(String locale);

/// 把一场 host 会话的快照存档（每轮之后、关闭时）。
typedef AgentSessionPersister = Future<void> Function(AgentSession session);

/// 远端 AI 助手的 provider：能力 / 前置短码 + 开 / 续接 [AgentAssistantHostSession]。
class AgentAssistantHost
    implements HostAssistantProvider, HostAssistantHistoryProvider {
  AgentAssistantHost({
    required Future<String?> Function() blocker,
    required AgentSessionOpener open,
    required String source,
    int Function()? toolCount,
    AgentSessionHistoryStore? history,
    AgentLiveSessions? live,
    AgentLimits limits = const AgentLimits(),
    DateTime Function()? clock,
    String Function()? newSessionId,
  }) : _blocker = blocker,
       _open = open,
       _source = source,
       _toolCount = toolCount,
       _history = history,
       _live = live ?? AgentLiveSessions(),
       _limits = limits,
       _clock = clock ?? DateTime.now,
       _newSessionId = newSessionId;

  /// null = 现在就能开；否则是缺什么（`no_provider` / `not_ready` / `disabled`）。
  final Future<String?> Function() _blocker;
  final AgentSessionOpener _open;
  final String _source;
  final int Function()? _toolCount;

  /// 远端会话存档（null = 不存档、不宣告会话历史）。
  final AgentSessionHistoryStore? _history;
  final AgentLiveSessions _live;
  final AgentLimits _limits;
  final DateTime Function() _clock;
  final String Function()? _newSessionId;

  /// 本 provider 开着的会话：agent 会话 id → (会话, 发起设备)。
  final Map<String, ({AgentAssistantHostSession session, String origin})>
  _hosted = <String, ({AgentAssistantHostSession session, String origin})>{};

  /// 已删掉存档的会话 id：还开着的那份收尾时不再写回。
  final Set<String> _deleted = <String>{};

  @override
  Future<Map<String, Object?>> capability() async {
    final String? reason = await _blocker();
    int? count;
    if (reason == null) {
      try {
        count = _toolCount?.call();
      } on Object catch (error, stack) {
        engineLog.log('AgentAssistantHost.toolCount', error, stack);
      }
    }
    return <String, Object?>{
      'supported': reason == null,
      'features': <String>[if (reason == null) kHostAssistantFeatureAgent],
      if (reason != null) 'reason': reason,
      if (reason == null)
        kHostAssistantAgentToolsKey: <String, Object?>{
          'source': _source,
          'count': ?count,
        },
      if (reason == null && _history != null)
        kHostAssistantAgentHistoryKey: kHostAssistantAgentHistoryVersion,
    };
  }

  void _checkFeature(String feature) {
    if (feature != kHostAssistantFeatureAgent) {
      throw ArgumentError.value(
        feature,
        'feature',
        'unknown assistant feature',
      );
    }
  }

  /// 发请求的设备在配对表里的稳定 id；认不出 → null。
  Future<String?> _originOf(HostAssistantCaller caller) async {
    final String? token = caller.peerToken;
    final AgentSessionHistoryStore? history = _history;
    if (token == null || history == null) return null;
    return history.peerIdForToken(token);
  }

  /// 历史操作的门：有存档、认得出设备。
  Future<(AgentSessionHistoryStore, String)> _historyFor(
    String feature,
    HostAssistantCaller caller,
  ) async {
    _checkFeature(feature);
    final AgentSessionHistoryStore? history = _history;
    if (history == null) throw const HostAssistantHistoryNotFound();
    final String? origin = await _originOf(caller);
    if (origin == null || origin.isEmpty) {
      throw const HostAssistantPeerRequired();
    }
    return (history, origin);
  }

  /// [id] 是 [origin] 发起的存档会话才返回它；不在 / 不是它的一律
  /// [HostAssistantHistoryNotFound]（不泄露别的设备有哪些会话）。
  Future<AgentArchivedSession> _owned(
    AgentSessionHistoryStore history,
    String id,
    String origin,
  ) async {
    final AgentArchivedSession? record = await history.load(id);
    if (record == null || record.originPeerId != origin) {
      throw const HostAssistantHistoryNotFound();
    }
    return record;
  }

  @override
  bool hasHistory(String feature) =>
      feature == kHostAssistantFeatureAgent && _history != null;

  @override
  Future<HostAssistantSession> open(
    String feature, {
    required String locale,
    HostAssistantCaller caller = HostAssistantCaller.anonymous,
  }) async {
    _checkFeature(feature);
    final String? reason = await _blocker();
    if (reason != null) throw HostAssistantUnavailable(reason);
    final String origin = await _originOf(caller) ?? '';
    final AgentSessionParts parts = await _open(locale);
    final AgentCompleterHost host = AgentCompleterHost();
    final AgentSession session = AgentSession(
      id: (_newSessionId ?? _defaultSessionId)(),
      llm: parts.llm,
      toolbox: parts.toolbox,
      host: host,
      limits: _limits,
      clock: _clock,
    );
    return _host(session, host: host, parts: parts, origin: origin);
  }

  @override
  Future<HostAssistantSession> resume(
    String feature,
    String id, {
    required String locale,
    required HostAssistantCaller caller,
  }) async {
    final (AgentSessionHistoryStore history, String origin) = await _historyFor(
      feature,
      caller,
    );
    await _owned(history, id, origin);
    final String? reason = await _blocker();
    if (reason != null) throw HostAssistantUnavailable(reason);
    // 先接管（旧连接 close() 会把尚未落盘的条目存进历史），再读存档：
    // 在接管前读到的是旧快照，用它建会话、下次保存就会盖掉那些条目。
    await _takeOver(id, origin);
    final AgentArchivedSession record = await _owned(history, id, origin);
    final AgentSessionParts parts = await _open(locale);
    final AgentCompleterHost host = AgentCompleterHost();
    final AgentSession session = AgentSession.fromJson(
      record.payload,
      llm: parts.llm,
      toolbox: parts.toolbox,
      host: host,
      limits: _limits,
      clock: _clock,
    );
    // 读 JSON 与开零件之间被别处抢先打开了：不开第二份。
    if (_live.contains(session.id)) {
      session.dispose();
      parts.release?.call();
      throw const HostAssistantUnavailable(kHostAssistantReasonInUse);
    }
    return _host(session, host: host, parts: parts, origin: origin);
  }

  /// [id] 正打开着时：是同一台设备在这里开着的那份（多半是断线遗孤 / 手机重开了
  /// app）就关掉它、由这次接管；别处开着的（host 本机 / 别的设备）→ `in_use`。
  Future<void> _takeOver(String id, String origin) async {
    if (!_live.contains(id)) return;
    final ({AgentAssistantHostSession session, String origin})? hosted =
        _hosted[id];
    if (hosted == null || hosted.origin != origin) {
      throw const HostAssistantUnavailable(kHostAssistantReasonInUse);
    }
    await hosted.session.close();
  }

  AgentAssistantHostSession _host(
    AgentSession session, {
    required AgentCompleterHost host,
    required AgentSessionParts parts,
    required String origin,
  }) {
    if (!_live.claim(session.id)) {
      session.dispose();
      parts.release?.call();
      throw const HostAssistantUnavailable(kHostAssistantReasonInUse);
    }
    int? count;
    try {
      count = _toolCount?.call();
    } on Object catch (error, stack) {
      engineLog.log('AgentAssistantHost.toolCount', error, stack);
    }
    final AgentSessionHistoryStore? history = _history;
    late final AgentAssistantHostSession hosted;
    hosted = AgentAssistantHostSession(
      session,
      host: host,
      tools: <String, Object?>{'source': _source, 'count': ?count},
      persist: history == null
          ? null
          : (AgentSession s) async {
              if (_deleted.contains(s.id)) return;
              await history.save(s, originPeerId: origin);
            },
      onClose: () {
        if (identical(_hosted[session.id]?.session, hosted)) {
          _hosted.remove(session.id);
          _live.release(session.id);
        }
        parts.release?.call();
      },
    );
    _hosted[session.id] = (session: hosted, origin: origin);
    parts.tasks?.onFinished =
        (String sessionId, String opId, String taskId, OpTaskStatus status) {
          if (sessionId != session.id) return;
          unawaited(
            hosted.continueAfterOpTask(
              opId: opId,
              taskId: taskId,
              status: status,
            ),
          );
        };
    final OpTaskWatcher? tasks = parts.tasks;
    // 续接的会话带着存档里仍是 running 的任务：重新盯（新开的会话没有，空转）。
    if (tasks != null) rewatchAgentSessionOpTasks(session, tasks);
    return hosted;
  }

  @override
  Future<List<Map<String, Object?>>> listHistory(
    String feature,
    HostAssistantCaller caller,
  ) async {
    final (AgentSessionHistoryStore history, String origin) = await _historyFor(
      feature,
      caller,
    );
    return <Map<String, Object?>>[
      for (final AiAgentSessionSummary s in await history.list(origin))
        <String, Object?>{
          'id': s.id,
          'title': s.title,
          'createdAt': s.createdAt,
          'updatedAt': s.updatedAt,
          'tokens': s.totalTokens,
        },
    ];
  }

  @override
  Future<void> renameHistory(
    String feature,
    String id,
    String title,
    HostAssistantCaller caller,
  ) async {
    final (AgentSessionHistoryStore history, String origin) = await _historyFor(
      feature,
      caller,
    );
    await _owned(history, id, origin);
    if (title.trim().isEmpty) {
      throw ArgumentError.value(title, 'title', 'empty');
    }
    await history.rename(id, title);
  }

  @override
  Future<void> deleteHistory(
    String feature,
    String id,
    HostAssistantCaller caller,
  ) async {
    final (AgentSessionHistoryStore history, String origin) = await _historyFor(
      feature,
      caller,
    );
    await _owned(history, id, origin);
    // host 本机 / 别的连接正开着这场：不删（那边收尾时会把它写回来）。
    if (_live.contains(id) && _hosted[id]?.origin != origin) {
      throw const HostAssistantUnavailable(kHostAssistantReasonInUse);
    }
    _deleted.add(id);
    await _hosted[id]?.session.close();
    await history.delete(id);
  }

  String _defaultSessionId() {
    final Random random = Random.secure();
    final String suffix = List<String>.generate(
      6,
      (_) => random.nextInt(36).toRadixString(36),
    ).join();
    // `rm` 前缀：操作记录里一眼看出是远端发起的会话。
    return 'rm${_clock().millisecondsSinceEpoch.toRadixString(36)}$suffix';
  }
}

/// 确认 / 候选由客户端动作作答的 [AgentHost]。同一时刻最多一张待答卡片（loop 串行）。
class AgentCompleterHost implements AgentHost {
  AgentCompleterHost({this.onChanged});

  /// 待答状态变化（开始等 / 已作答）时调用：会话据此推一版新快照。
  void Function()? onChanged;

  /// 开卡片时查这张卡片的条目 id（会话先把 pending 条目放进对话再调
  /// [confirm] / [askChoice]，此刻最后一张该类卡片就是它）；由会话注入。
  String? Function(AgentEntryKind kind)? pendingEntryOf;

  Completer<bool>? _confirm;
  Completer<String?>? _choice;
  Set<String> _choiceIds = const <String>{};
  String? _confirmEntryId;
  String? _choiceEntryId;
  bool _closed = false;

  bool get awaitingConfirm => _confirm != null;
  bool get awaitingChoice => _choice != null;

  @override
  Future<bool> confirm(AgentConfirmRequest request) {
    // 已关闭的会话不再开新卡片：直接按拒绝（不替用户同意）。
    if (_closed) return Future<bool>.value(false);
    final Completer<bool> completer = Completer<bool>();
    _confirm = completer;
    _confirmEntryId = pendingEntryOf?.call(AgentEntryKind.confirm);
    onChanged?.call();
    return completer.future;
  }

  @override
  Future<String?> askChoice(String prompt, List<AgentChoiceOption> options) {
    if (_closed) return Future<String?>.value();
    final Completer<String?> completer = Completer<String?>();
    _choice = completer;
    _choiceIds = <String>{for (final AgentChoiceOption o in options) o.id};
    _choiceEntryId = pendingEntryOf?.call(AgentEntryKind.choice);
    onChanged?.call();
    return completer.future;
  }

  /// 作答确认卡片；没有待答的确认卡片、或 [entryId] 不是待答的那张时返回 false
  /// （动作晚到 / 点的是旧卡，原样忽略）。
  bool answerConfirm(bool approved, {String? entryId}) {
    final Completer<bool>? completer = _confirm;
    if (completer == null) return false;
    if (entryId != null && entryId != _confirmEntryId) return false;
    _confirm = null;
    _confirmEntryId = null;
    if (!completer.isCompleted) completer.complete(approved);
    onChanged?.call();
    return true;
  }

  /// 作答候选卡片（null = 都不是）；[entryId] 不是待答的那张时返回 false（先于
  /// 选项校验：旧卡的晚到作答不因新卡选项不同而报错）；选了不在候选里的 id 抛
  /// [ArgumentError]。
  bool answerChoice(String? id, {String? entryId}) {
    final Completer<String?>? completer = _choice;
    if (completer == null) return false;
    if (entryId != null && entryId != _choiceEntryId) return false;
    if (id != null && !_choiceIds.contains(id)) {
      throw ArgumentError.value(id, 'choice', 'not one of the options');
    }
    _choice = null;
    _choiceIds = const <String>{};
    _choiceEntryId = null;
    if (!completer.isCompleted) completer.complete(id);
    onChanged?.call();
    return true;
  }

  /// 取消 / 关闭：待答卡片一律按「拒绝 / 取消」收尾。
  void cancelPending() {
    final Completer<bool>? confirm = _confirm;
    final Completer<String?>? choice = _choice;
    _confirm = null;
    _choice = null;
    _choiceIds = const <String>{};
    _confirmEntryId = null;
    _choiceEntryId = null;
    if (confirm != null && !confirm.isCompleted) confirm.complete(false);
    if (choice != null && !choice.isCompleted) choice.complete(null);
    if (confirm != null || choice != null) onChanged?.call();
  }

  /// 会话关闭：收尾待答卡片，之后的卡片一律直接拒绝。
  void close() {
    _closed = true;
    cancelPending();
  }
}

/// 把一个 host 上的 [AgentSession] 暴露成互联会话。
class AgentAssistantHostSession
    implements HostAssistantSession, HostAssistantSessionLifecycle {
  AgentAssistantHostSession(
    this._session, {
    required AgentCompleterHost host,
    Map<String, Object?>? tools,
    AgentSessionPersister? persist,
    void Function()? onClose,
  }) : _host = host,
       _tools = tools,
       _persist = persist,
       _onClose = onClose {
    _host.onChanged = _bump;
    _host.pendingEntryOf = _lastPendingEntry;
    _subscription = _session.changes.listen((_) => _bump());
  }

  final AgentSession _session;
  final AgentCompleterHost _host;
  final Map<String, Object?>? _tools;
  final AgentSessionPersister? _persist;
  final void Function()? _onClose;
  final StreamController<void> _changes = StreamController<void>.broadcast();
  late final StreamSubscription<void> _subscription;
  int _revision = 0;
  int _undoSeq = 0;
  List<Map<String, Object?>>? _lastUndo;
  bool _closed = false;

  /// 包着的会话（测试 / 装配用）。
  AgentSession get session => _session;

  @override
  bool get isClosed => _closed;

  @override
  int get revision => _revision;

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Map<String, Object?> snapshot() {
    final String? pendingKind = _host.awaitingConfirm
        ? kAgentPendingConfirm
        : _host.awaitingChoice
        ? kAgentPendingChoice
        : null;
    final String? pendingEntry = pendingKind == null
        ? null
        : _lastPendingEntry(
            pendingKind == kAgentPendingConfirm
                ? AgentEntryKind.confirm
                : AgentEntryKind.choice,
          );
    return <String, Object?>{
      'id': _session.id,
      'entries': <Object?>[
        for (final AgentEntry entry in _session.entries) entry.toJson(),
      ],
      'running': _session.running,
      'tokens': _session.totalTokens,
      'usage': _session.usage.toJson(),
      if (_session.cost.isNotEmpty) 'cost': _session.cost,
      'undoable': _session.undoableCount,
      if (pendingKind != null && pendingEntry != null)
        'pending': <String, Object?>{
          'kind': pendingKind,
          'entryId': pendingEntry,
        },
      'tools': ?_tools,
      if (_lastUndo != null)
        'lastUndo': <String, Object?>{'seq': _undoSeq, 'results': _lastUndo},
      kAgentAsksKey: _session.asks.toWire(),
    };
  }

  String? _lastPendingEntry(AgentEntryKind kind) {
    final List<AgentEntry> entries = _session.entries;
    for (int i = entries.length - 1; i >= 0; i--) {
      final AgentEntry entry = entries[i];
      if (entry.kind == kind) {
        return entry.status == AgentEntryStatus.pending ? entry.id : null;
      }
    }
    return null;
  }

  /// 只校验形状（400）；「此刻能不能点」按会话状态判断，不合时宜的动作不执行
  /// （与本机页面同一口径：自己的上一句没跑完时再说一句、没有待答卡片时点确认）。
  /// 不执行不等于不回报：带 `askId` 的那句话记成 `busy`，客户端读得到；只有不带
  /// `askId` 的旧客户端没处回报，原样忽略。长任务结束后的自动续轮期间说的话不算
  /// 不合时宜：排在续轮后面。对话一轮与撤销在后台跑，不等它结束——那句话的下场
  /// 随后经 `asks`、撤销结果经 `lastUndo` 推给客户端。
  @override
  Future<void> act(Map<String, Object?> action) async {
    if (_closed) throw StateError('session closed');
    switch (action['type']) {
      case 'text':
        final Object? text = action['text'];
        if (text is! String || text.trim().isEmpty) {
          throw ArgumentError('text action needs non-empty text');
        }
        final Object? rawContext = action['context'];
        if (rawContext != null && rawContext is! Map) {
          throw ArgumentError('context must be an object');
        }
        final AgentUiContext? context = rawContext is Map
            ? AgentUiContext.fromJson(Map<String, Object?>.from(rawContext))
            : null;
        final String? askId = _actionAskId(action);
        // 重发（这个 id 已经接过）：什么都不做，它的下场照旧在快照的 asks 里。
        if (askId != null && _session.asks.stateOf(askId) != null) return;
        // 旧客户端（不带 id）在自己的上一句还没下场时再说一句：没处回报，原样
        // 忽略。带 id 的照常交给会话——它不接，把这句记成 busy。长任务结束后的
        // 自动续轮正在跑时都不算没下场：这句话排在它后面（AgentSession.send），
        // 与本机同一口径。
        if (askId == null && _session.sending) return;
        unawaited(
          _runGuarded(
            'send',
            () => _session.send(text, context: context, askId: askId),
          ),
        );
        // 这句话的下场已经记下（send 在第一个 await 之前记）：版本号当场进一，
        // 这次动作的回包就比动作之前发出去的任何一版快照新。
        if (askId != null) _bump();
      case 'answerConfirm':
        final Object? approve = action['approve'];
        if (approve is! bool) {
          throw ArgumentError('answerConfirm needs a bool approve');
        }
        _host.answerConfirm(approve, entryId: _actionEntryId(action));
      case 'answerChoice':
        final Object? choice = action['choice'];
        if (choice != null && (choice is! String || choice.isEmpty)) {
          throw ArgumentError('choice must be a non-empty string or null');
        }
        _host.answerChoice(choice as String?, entryId: _actionEntryId(action));
      case 'undo':
        final Object? entryId = action['entryId'];
        if (entryId is! String || entryId.isEmpty) {
          throw ArgumentError('undo needs an entryId');
        }
        unawaited(
          _runGuarded('undo', () async {
            final AgentUndoResult result = await _session.undoEntry(entryId);
            _recordUndo(<Map<String, Object?>>[
              _undoJson(result, entryId: entryId),
            ]);
          }),
        );
      case 'undoAll':
        unawaited(
          _runGuarded('undoAll', () async {
            final List<AgentUndoResult> results = await _session.undoAll();
            _recordUndo(<Map<String, Object?>>[
              for (final AgentUndoResult r in results) _undoJson(r),
            ]);
          }),
        );
      case 'cancel':
        // 先置取消标志再收尾待答卡片：被拒的卡片返回后 loop 直接停，不再发请求。
        _session.cancel();
        _host.cancelPending();
      default:
        throw ArgumentError('unknown action type: ${action['type']}');
    }
  }

  /// `text` 动作的可选提问 id：形状不对抛 [ArgumentError]（路由 400）。
  static String? _actionAskId(Map<String, Object?> action) {
    try {
      return parseAgentAskId(action[kAgentAskIdKey]);
    } on FormatException catch (error) {
      throw ArgumentError(error.message);
    }
  }

  /// 作答动作的可选卡片 id：缺省或非空字符串，否则 [ArgumentError]（路由 400）。
  static String? _actionEntryId(Map<String, Object?> action) {
    final Object? entryId = action['entryId'];
    if (entryId == null) return null;
    if (entryId is! String || entryId.isEmpty) {
      throw ArgumentError('entryId must be a non-empty string');
    }
    return entryId;
  }

  /// 长任务结束（[OpTaskWatcher] 的通知）：条目标成 done / failed、插通知、自动续
  /// 一轮，与 `send` / `undo` 同一条受保护路径——出错记日志，跑完存档。客户端此刻
  /// 连没连着都一样（盯几个小时的下载结束时多半没连着）。会话已关闭的不再续。
  Future<void> continueAfterOpTask({
    required String opId,
    required String taskId,
    required OpTaskStatus status,
  }) async {
    if (_closed) return;
    await _runGuarded(
      'taskFinished',
      () => continueAgentSessionAfterOpTask(
        _session,
        opId: opId,
        taskId: taskId,
        status: status,
      ),
    );
  }

  Future<void> _runGuarded(String what, Future<void> Function() run) async {
    try {
      await run();
    } on Object catch (error, stack) {
      engineLog.log('AgentAssistantHostSession.$what', error, stack);
    } finally {
      if (!_closed) await _save();
    }
  }

  Future<void> _save() async {
    final AgentSessionPersister? persist = _persist;
    if (persist == null || _session.entries.isEmpty) return;
    try {
      await persist(_session);
    } on Object catch (error, stack) {
      engineLog.log('AgentAssistantHostSession.persist', error, stack);
    }
  }

  static Map<String, Object?> _undoJson(
    AgentUndoResult result, {
    String? entryId,
  }) => <String, Object?>{
    'entryId': ?entryId,
    'status': result.status.name,
    'message': ?result.message,
  };

  void _recordUndo(List<Map<String, Object?>> results) {
    _undoSeq++;
    _lastUndo = results;
    _bump();
  }

  void _bump() {
    _revision++;
    if (!_changes.isClosed) _changes.add(null);
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    // 顺序同 cancel：先停 loop，再按拒绝收尾待答卡片（绝不替用户同意）。
    _session.cancel();
    _host.close();
    await _subscription.cancel();
    await _save();
    _session.dispose();
    _onClose?.call();
    await _changes.close();
  }
}

/// 把多个 provider 按 feature 合成一个：能力位合并 features、按 feature 分派 open。
///
/// - `features` = 各 provider 当前能开的 feature 并集（按 [byFeature] 的顺序）；
/// - `supported` = 至少有一个能开；
/// - `reasons` = 每个开不了的 feature 的短码；顶层 `reason` 只在全部开不了时才给
///   （取 [byFeature] 里第一个 feature 的短码——老客户端只认它，第一个放 AI 下视频）；
/// - 其余字段（如 [kHostAssistantAgentToolsKey]）原样并入。
///
/// 会话历史（[HostAssistantHistoryProvider]）按 feature 转给实现了它的那个 provider。
class CompositeHostAssistantProvider
    implements HostAssistantProvider, HostAssistantHistoryProvider {
  CompositeHostAssistantProvider(Map<String, HostAssistantProvider> byFeature)
    : _byFeature = Map<String, HostAssistantProvider>.unmodifiable(byFeature);

  final Map<String, HostAssistantProvider> _byFeature;

  @override
  Future<Map<String, Object?>> capability() async {
    final Map<HostAssistantProvider, Map<String, Object?>> answers =
        <HostAssistantProvider, Map<String, Object?>>{};
    for (final HostAssistantProvider provider in _byFeature.values) {
      if (answers.containsKey(provider)) continue;
      try {
        answers[provider] = await provider.capability();
      } on Object catch (error, stack) {
        engineLog.log(
          'CompositeHostAssistantProvider.capability',
          error,
          stack,
        );
        answers[provider] = const <String, Object?>{
          'supported': false,
          'features': <String>[],
          'reason': kHostAssistantReasonDisabled,
        };
      }
    }
    final List<String> features = <String>[];
    final Map<String, String> reasons = <String, String>{};
    final Map<String, Object?> extra = <String, Object?>{};
    for (final MapEntry<String, HostAssistantProvider> e
        in _byFeature.entries) {
      final Map<String, Object?> answer = answers[e.value]!;
      final Object? offered = answer['features'];
      final bool open =
          answer['supported'] == true &&
          offered is List &&
          offered.contains(e.key);
      if (open) {
        features.add(e.key);
      } else {
        reasons[e.key] = '${answer['reason'] ?? kHostAssistantReasonDisabled}';
      }
    }
    for (final Map<String, Object?> answer in answers.values) {
      for (final MapEntry<String, Object?> field in answer.entries) {
        if (const <String>{
          'supported',
          'features',
          'reason',
          kHostAssistantReasonsKey,
        }.contains(field.key)) {
          continue;
        }
        extra[field.key] = field.value;
      }
    }
    return <String, Object?>{
      ...extra,
      'supported': features.isNotEmpty,
      'features': features,
      if (features.isEmpty && _byFeature.isNotEmpty)
        'reason':
            reasons[_byFeature.keys.first] ?? kHostAssistantReasonDisabled,
      if (reasons.isNotEmpty) kHostAssistantReasonsKey: reasons,
    };
  }

  HostAssistantProvider _providerFor(String feature) {
    final HostAssistantProvider? provider = _byFeature[feature];
    if (provider == null) {
      throw ArgumentError.value(
        feature,
        'feature',
        'unknown assistant feature',
      );
    }
    return provider;
  }

  HostAssistantHistoryProvider _historyFor(String feature) {
    if (_providerFor(feature) case final HostAssistantHistoryProvider history
        when history.hasHistory(feature)) {
      return history;
    }
    throw const HostAssistantHistoryNotFound();
  }

  @override
  Future<HostAssistantSession> open(
    String feature, {
    required String locale,
    HostAssistantCaller caller = HostAssistantCaller.anonymous,
  }) => _providerFor(feature).open(feature, locale: locale, caller: caller);

  @override
  bool hasHistory(String feature) {
    return switch (_byFeature[feature]) {
      final HostAssistantHistoryProvider history => history.hasHistory(feature),
      _ => false,
    };
  }

  @override
  Future<List<Map<String, Object?>>> listHistory(
    String feature,
    HostAssistantCaller caller,
  ) => _historyFor(feature).listHistory(feature, caller);

  @override
  Future<HostAssistantSession> resume(
    String feature,
    String id, {
    required String locale,
    required HostAssistantCaller caller,
  }) =>
      _historyFor(feature).resume(feature, id, locale: locale, caller: caller);

  @override
  Future<void> renameHistory(
    String feature,
    String id,
    String title,
    HostAssistantCaller caller,
  ) => _historyFor(feature).renameHistory(feature, id, title, caller);

  @override
  Future<void> deleteHistory(
    String feature,
    String id,
    HostAssistantCaller caller,
  ) => _historyFor(feature).deleteHistory(feature, id, caller);
}
