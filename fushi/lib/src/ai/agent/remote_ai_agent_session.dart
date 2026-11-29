/// 「AI 助手」的远端会话（spec `docs/specs/2026-10-26-ai-operations-agent-design.md`
/// §6.5）：手机本机没指派提供商、「下载执行设备」指向一台宣告 `agent` 的已配对电脑 /
/// 服务端时，整场会话在那台设备上跑——用它的 AI 指派、它描述的操作、它那边记账与
/// 撤销。手机只长轮询与语言无关的快照、发动作，对话界面不区分本机与远端。
///
/// 断线时在条目里**固定位置**插一条本地提示（`errorCode` =
/// [kAiAgentRemoteUnavailableCode]），并把 running / 待答卡片放开，用户能重试或停止；
/// 恢复后提示留在原处。host 上的会话没了（闲置回收 / host 重启）或遇到再试也不会好
/// 的失败（凭据被拒 / 证书不符 / 已不在配对表 / 401、403，
/// [HostAssistantException.permanent]）就不再轮询，入口下次重新探测并说出具体原因。
/// 会话开成后接管 [InterconnectAssistantClient]，[dispose] 时关完 host 会话再释放它。
///
/// 会话历史（BUG-4067）：host 宣告了 `agentHistory`（[HostAssistantTarget.supportsAgentHistory]）
/// 时，本对象同时是会话库（[AiAgentSessionLibrary]）——列出 / 续接 / 改名 / 删除这台
/// 设备在 host 上发起的会话，界面与本机会话列表同一套。老 host 没有这一面，
/// [sessionLibrary] 为 null，行为同升级前。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:fushi_cli/fushi_cli.dart'
    show
        AgentAskReport,
        AgentAskState,
        kAgentAskIdKey,
        kAgentAsksKey,
        newAgentAskId;
import 'package:fushi_core/fushi_core.dart' show AiAgentSessionSummary;
import 'package:fushi_engine/ai/agent/agent_session.dart';
import 'package:fushi_engine/ai/agent/agent_tool.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/sync/assistant/agent_assistant_host.dart';
import 'package:fushi_engine/sync/assistant/host_assistant.dart';

import 'package:fushi/src/ai/agent/ai_agent_conversation_controller.dart';
import 'package:fushi/src/sync/interconnect_assistant_client.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 本地插入的「连不上执行设备」提示条目的停止码（界面按 i18n 渲染）。
const String kAiAgentRemoteUnavailableCode = 'remote_unavailable';

class RemoteAiAgentSession extends ChangeNotifier
    with AiAgentSendOutbox
    implements AiAgentConversationController, AiAgentSessionLibrary {
  RemoteAiAgentSession._({
    required InterconnectAssistantClient client,
    required HostAssistantTarget target,
    required String locale,
    required Duration retryDelay,
    required Duration longPollWait,
    required Duration undoTimeout,
  }) : _client = client,
       _target = target,
       _locale = locale,
       _retryDelay = retryDelay,
       _longPollWait = longPollWait,
       _undoTimeout = undoTimeout;

  /// 在 [target] 上开一场会话。失败原样抛 [HostAssistantException]（409 的 detail 是
  /// host 的 reason 短码），由入口翻成引导文案。
  static Future<RemoteAiAgentSession> open({
    required InterconnectAssistantClient client,
    required HostAssistantTarget target,
    required String locale,
    Duration retryDelay = const Duration(seconds: 3),
    Duration longPollWait = InterconnectAssistantClient.longPollWait,
    Duration undoTimeout = const Duration(seconds: 30),
  }) async {
    final RemoteAiAgentSession session = RemoteAiAgentSession._(
      client: client,
      target: target,
      locale: locale,
      retryDelay: retryDelay,
      longPollWait: longPollWait,
      undoTimeout: undoTimeout,
    );
    await session._start();
    return session;
  }

  /// 正在用的远端会话：浮层与整页拿同一个对象（展开 / 收回不丢对话）。入口
  /// （`openAiAgent` / `pushAiAgentPage`）按执行设备复用或换新。
  static RemoteAiAgentSession? active;

  final InterconnectAssistantClient _client;
  final HostAssistantTarget _target;
  final String _locale;
  final Duration _retryDelay;
  final Duration _longPollWait;
  final Duration _undoTimeout;

  String? _id;
  int _revision = 0;
  int _generation = 0;
  Map<String, Object?> _view = const <String, Object?>{};
  List<AgentEntry> _hostEntries = const <AgentEntry>[];

  /// 本地插入的断线提示：(插在 host 条目的第几条之后, 提示)。
  final List<(int, AgentEntry)> _notices = <(int, AgentEntry)>[];
  int _noticeSeq = 0;

  bool _unreachable = false;
  bool _lost = false;
  bool _disposed = false;

  /// 在途那句话在等的信号：来了新快照、连不上了、会话换了 / 没了、被放弃、本对象
  /// 被释放时都响一次（[_askFate] 醒来重新看）。
  Completer<void>? _askWake;

  /// 用户对在途那句话按了停止，而此刻连不上执行设备（停止发不过去）：不再等它的
  /// 下场，把话还给用户。
  bool _askAbandoned = false;

  /// 在途的「关 host 会话」请求：[dispose] 等它们发完再释放 client，换场时
  /// 关旧会话的请求不会被随后的 dispose 掐掉。
  final Set<Future<void>> _hostCloses = <Future<void>>{};

  /// 在途的「开 host 会话」请求（含开上后因已释放而补发的关会话）：开会话是
  /// 非幂等 POST，host 可能已经建好会话而应答还在路上；[dispose] 先等它们落地，
  /// 拿到 id 的补关掉，再释放 client——不然释放会把应答掐成 cancelled，host 上
  /// 留一场没人关的会话。
  final Set<Future<void>> _hostOpens = <Future<void>>{};

  HostAssistantTarget get target => _target;

  /// host 上的会话已经没了，或这台 host 永久拒绝了本机（凭据 / 证书 / 配对）：
  /// 入口据此重新探测、换一场新的。
  bool get isLost => _lost;

  bool get isDisposed => _disposed;

  /// 还能接着用（入口复用 [active] 的判据）：没释放、host 会话还在、已经开上了。
  bool get isUsable => !_disposed && !_lost && _id != null;

  bool get _offline => _unreachable || _lost;

  @override
  String? get executorLabel => _target.label;

  /// 执行设备宣告了会话历史才有会话库（列的是 host 上这台设备发起的会话）。
  @override
  AiAgentSessionLibrary? get sessionLibrary =>
      _target.supportsAgentHistory ? this : null;

  @override
  String? get storedOn => _target.label;

  final ValueNotifier<int> _sessionsRevision = ValueNotifier<int>(0);

  @override
  ValueListenable<int> get sessionsRevision => _sessionsRevision;

  /// host 上这一场的会话 id（快照 `id`）；还没开上时为 null。
  @override
  String? get currentSessionId {
    final Object? id = _view['id'];
    return id is String && id.isNotEmpty ? id : null;
  }

  /// 还没说过话：host 不落库空会话，列表里单独画一行「新对话」。
  @override
  bool get currentSessionUnsaved => _hostEntries.isEmpty;

  void _bumpSessions() {
    if (!_disposed) _sessionsRevision.value++;
  }

  @override
  Future<List<AiAgentSessionSummary>> listSessions() =>
      _client.listHistory(_target, feature: kHostAssistantFeatureAgent);

  /// 续接 host 上的一场存档会话：先在 host 上开成活的，开上了再关掉手上这场
  /// （续接失败时手上这场不动）。忙着时不切（与本机同一判据）。
  @override
  Future<bool> switchToSession(String sessionId) async {
    if (_disposed) return false;
    if (sessionId == currentSessionId) return true;
    if (busy) return false;
    final HostAssistantEnvelope envelope;
    try {
      envelope = await _openHost(resume: sessionId);
    } on Object catch (error) {
      ErrorLogService.instance.logDiagnostic(
        'RemoteAiAgent.resume',
        '${_target.label}: $error',
      );
      return false;
    }
    // 开上时已释放：[_openHost] 已补发关会话。
    if (_disposed) return false;
    final String? old = _id;
    final bool wasLost = _lost;
    _resetState();
    _id = envelope.id;
    _apply(envelope, force: true);
    unawaited(_pollLoop(_generation));
    if (old != null && !wasLost) await _closeHost(old);
    _bumpSessions();
    return true;
  }

  @override
  Future<void> renameSession(String sessionId, String title) async {
    final String trimmed = title.trim();
    if (trimmed.isEmpty) return;
    try {
      await _client.renameHistory(
        _target,
        sessionId,
        feature: kHostAssistantFeatureAgent,
        title: trimmed,
      );
    } on Object catch (error) {
      _logHistoryError('rename', error);
    }
    _bumpSessions();
  }

  /// 删的是手上这场：先换成一场新对话（等 host 把旧的关掉收尾），再删存档——不然
  /// 关闭时的收尾存档可能晚于删除把它写回来。
  @override
  Future<bool> deleteSession(String sessionId) async {
    if (sessionId == currentSessionId) await _reopen(awaitClose: true);
    try {
      await _client.deleteHistory(
        _target,
        sessionId,
        feature: kHostAssistantFeatureAgent,
      );
      return true;
    } on Object catch (error) {
      _logHistoryError('delete', error);
      return false;
    } finally {
      _bumpSessions();
    }
  }

  void _logHistoryError(String what, Object error) => ErrorLogService.instance
      .logDiagnostic('RemoteAiAgent.$what', '${_target.label}: $error');

  @override
  List<AgentEntry> get entries {
    if (_notices.isEmpty) return _hostEntries;
    final List<AgentEntry> merged = List<AgentEntry>.of(_hostEntries);
    for (final (int at, AgentEntry notice) in _notices.reversed) {
      merged.insert(at.clamp(0, merged.length), notice);
    }
    return merged;
  }

  @override
  bool get running => !_offline && _view['running'] == true;

  @override
  int get undoableCount => (_view['undoable'] as num?)?.toInt() ?? 0;

  @override
  int get totalTokens => (_view['tokens'] as num?)?.toInt() ?? 0;

  @override
  AiChatUsage get usage => _view['usage'] is Map
      ? AiChatUsage.fromJson(Map<String, Object?>.from(_view['usage'] as Map))
      : const AiChatUsage();

  @override
  Map<String, double> get cost => agentCostFromJson(_view['cost']);

  String? get _pendingKind {
    if (_offline) return null;
    final Object? pending = _view['pending'];
    return pending is Map ? '${pending['kind']}' : null;
  }

  /// 快照里待答卡片的条目 id；离线 / 没有待答卡片时为 null。
  String? get _pendingEntryId {
    if (_offline) return null;
    final Object? pending = _view['pending'];
    final Object? entryId = pending is Map ? pending['entryId'] : null;
    return entryId is String && entryId.isNotEmpty ? entryId : null;
  }

  @override
  bool get awaitingConfirm => _pendingKind == kAgentPendingConfirm;

  @override
  bool get awaitingChoice => _pendingKind == kAgentPendingChoice;

  /// 作答带上卡片 id（BUG-4458）：host 只答那一张，晚到的旧卡作答不落到下一张上。
  /// 调用方没给时取发送这一刻快照里的待答卡片；旧 host 不认这个键，照旧答当前那张。
  @override
  void answerConfirm(bool approved, {String? entryId}) => unawaited(
    _act(<String, Object?>{
      'type': 'answerConfirm',
      'approve': approved,
      'entryId': ?(entryId ?? _pendingEntryId),
    }),
  );

  @override
  void answerChoice(String? id, {String? entryId}) => unawaited(
    _act(<String, Object?>{
      'type': 'answerChoice',
      'choice': id,
      'entryId': ?(entryId ?? _pendingEntryId),
    }),
  );

  /// 截图不过线：远端用的是那台设备配的模型，本机不知道它能不能收图。
  @override
  bool get acceptsImages => false;

  /// [send] 的远端实现。这句话带一个提问 id 过线，下场取自执行设备快照里按这个
  /// id 记的那一项（[_askFate]）——与本机会话同一个判定：进了对话才回 entered；在
  /// 那边排队时被停止 / 会话被关、上一句没跑完没接，都如实回来，界面把话还给
  /// 输入框。等到它有定论（进了对话或作废）才返回，之后那一轮由快照的 `running`
  /// 接着表示在忙。
  ///
  /// 没送到（会话没了 / 这次请求没到执行设备）回 [AiAgentSendFate.undelivered]。
  /// 请求出错时不猜：等连上之后按 id 问执行设备收没收到，收到了就接着等它的
  /// 下场，没收到才还给用户——不会一边还给用户、那边又照常执行。执行设备是不回报
  /// 下场的老版本时退回升级前的口径：接下即 entered，请求出错即还给用户（那时对端
  /// 收没收到无从得知，宁可让用户看到两份也不丢他打的字）。截图不过线
  /// （[acceptsImages] 恒为 false）。
  @override
  Future<AiAgentSendResult> deliver(
    String text, {
    required AgentUiContext? context,
    required List<AiChatImage> images,
    required String? askId,
  }) async {
    final String trimmed = text.trim();
    if (trimmed.isEmpty) return const AiAgentSendResult(AiAgentSendFate.empty);
    final String id = askId ?? newAgentAskId();
    final int generation = _generation;
    // 发之前手上的快照说明执行设备回不回报下场（回报的每一版都带 asks）。
    final bool reports = AgentAskReport.fromWire(_view[kAgentAsksKey]) != null;
    _askAbandoned = false;
    final HostAssistantEnvelope? ack = await _actEnvelope(<String, Object?>{
      'type': 'text',
      'text': trimmed,
      if (context != null) 'context': context.toJson(),
      kAgentAskIdKey: id,
    });
    return AiAgentSendResult(
      await _askFate(id, ack: ack, reports: reports, generation: generation),
    );
  }

  /// 提问 [askId] 的下场。[ack] = 这次动作的回包（请求出错为 null）；[reports] =
  /// 执行设备回不回报下场。
  Future<AiAgentSendFate> _askFate(
    String askId, {
    required HostAssistantEnvelope? ack,
    required bool reports,
    required int generation,
  }) async {
    // 请求出了错：对端收没收到不知道。老版本没处问，照旧还给用户；回报下场的
    // 执行设备连上之后问一次——要的是出错**之后**发起的一次读，此前在途的长轮询
    // 应答可能生成于这句话到达之前。
    final HostAssistantEnvelope? first =
        ack ?? (reports ? await _confirmAsk(generation) : null);
    if (first == null) return AiAgentSendFate.undelivered;
    Map<String, Object?> view = first.view;
    while (true) {
      final AgentAskReport? report = AgentAskReport.fromWire(
        view[kAgentAsksKey],
      );
      // 老版本：动作被接下了（能走到这里就是有回包），按升级前的口径算进了对话。
      if (report == null) return AiAgentSendFate.entered;
      // 执行设备没见过这次提问：请求没到它那里。
      if (!report.knows(askId)) return AiAgentSendFate.undelivered;
      final AgentAskState? state = report.stateOf(askId);
      // 本端不认识的短码（更新的执行设备）：它接下了，按进了对话算。
      final AiAgentSendFate? fate = state == null
          ? AiAgentSendFate.entered
          : AiAgentSendFate.ofAsk(state);
      if (fate != null) return fate;
      // 还在那边排队 / 准备：等下一版快照。
      await (_askWake ??= Completer<void>()).future;
      // 会话换了 / 没了 / 本对象已释放：那边的会话随之关掉，这句话不会再进对话。
      // 用户在连不上时按了停止：不再等。
      if (_disposed || _lost || generation != _generation || _askAbandoned) {
        return AiAgentSendFate.undelivered;
      }
      // 只认不比 [first] 旧的快照：断线恢复时 [_apply] 会收下此前在途的旧应答，
      // 那一版生成于这句话到达之前，里面没有它。
      if (_revision >= first.revision) view = _view;
    }
  }

  /// 请求出错之后问执行设备一次现状（连不上就隔 [_retryDelay] 再问）；问不到
  /// （会话没了 / 换了 / 已释放 / 用户放弃）回 null。
  Future<HostAssistantEnvelope?> _confirmAsk(int generation) async {
    while (true) {
      final String? id = _id;
      if (_disposed ||
          _lost ||
          id == null ||
          generation != _generation ||
          _askAbandoned) {
        return null;
      }
      try {
        final HostAssistantEnvelope envelope = await _client.read(_target, id);
        if (generation != _generation) return null;
        _apply(envelope);
        return envelope;
      } on Object catch (error) {
        if (generation != _generation) return null;
        _onError(error, 'confirmAsk');
        if (_disposed || _lost) return null;
        await Future.any(<Future<void>>[
          Future<void>.delayed(_retryDelay),
          (_askWake ??= Completer<void>()).future,
        ]);
      }
    }
  }

  void _wakeAsk() {
    final Completer<void>? wake = _askWake;
    _askWake = null;
    wake?.complete();
  }

  @override
  void cancel() {
    // 连不上时停止发不过去：在途那句话不再等下场，还给用户（[_askFate]）。
    if (_offline && sending) {
      _askAbandoned = true;
      _wakeAsk();
    }
    unawaited(_act(const <String, Object?>{'type': 'cancel'}));
  }

  @override
  Future<AgentUndoResult> undoEntry(String entryId) async {
    final List<AgentUndoResult> results = await _undo(<String, Object?>{
      'type': 'undo',
      'entryId': entryId,
    });
    return results.isEmpty
        ? const AgentUndoResult(AgentUndoStatus.failed, 'no_result')
        : results.first;
  }

  @override
  Future<List<AgentUndoResult>> undoAll() =>
      _undo(const <String, Object?>{'type': 'undoAll'});

  /// 撤销在 host 后台跑：发动作后等快照里的 `lastUndo.seq` 越过发之前的值。
  Future<List<AgentUndoResult>> _undo(Map<String, Object?> action) async {
    final int before = _undoSeq;
    final int generation = _generation;
    await _act(action);
    if (_offline || generation != _generation) {
      return const <AgentUndoResult>[
        AgentUndoResult(AgentUndoStatus.failed, 'remote_unavailable'),
      ];
    }
    if (_undoSeq <= before) {
      final Completer<void> done = Completer<void>();
      void check() {
        if ((_undoSeq > before || _offline || generation != _generation) &&
            !done.isCompleted) {
          done.complete();
        }
      }

      addListener(check);
      try {
        await done.future.timeout(_undoTimeout);
      } on TimeoutException {
        return const <AgentUndoResult>[
          AgentUndoResult(AgentUndoStatus.failed, 'timeout'),
        ];
      } finally {
        removeListener(check);
      }
      if (_undoSeq <= before) {
        return const <AgentUndoResult>[
          AgentUndoResult(AgentUndoStatus.failed, 'remote_unavailable'),
        ];
      }
    }
    final Object? lastUndo = _view['lastUndo'];
    final Object? results = lastUndo is Map ? lastUndo['results'] : null;
    return <AgentUndoResult>[
      if (results is List)
        for (final Object? r in results)
          if (r is Map)
            AgentUndoResult(
              AgentUndoStatus.values.firstWhere(
                (AgentUndoStatus s) => s.name == r['status'],
                orElse: () => AgentUndoStatus.failed,
              ),
              r['message'] as String?,
            ),
    ];
  }

  int get _undoSeq {
    final Object? lastUndo = _view['lastUndo'];
    return lastUndo is Map ? (lastUndo['seq'] as num?)?.toInt() ?? 0 : 0;
  }

  /// 开一场新对话：关掉 host 上的旧会话，在同一台设备上再开一场。
  @override
  Future<void> newSession() => _reopen();

  /// 丢掉手上这一场的本地状态（换场 / 新对话之前）。
  void _resetState() {
    _generation++;
    _id = null;
    _revision = 0;
    _view = const <String, Object?>{};
    _hostEntries = const <AgentEntry>[];
    _notices.clear();
    _unreachable = false;
    _lost = false;
    _wakeAsk();
  }

  Future<void> _reopen({bool awaitClose = false}) async {
    if (_disposed) return;
    final String? old = _id;
    final bool wasLost = _lost;
    _resetState();
    notifyListeners();
    _bumpSessions();
    if (old != null && !wasLost) {
      if (awaitClose) {
        await _closeHost(old);
      } else {
        unawaited(_closeHost(old));
      }
    }
    try {
      await _start();
    } on Object catch (error) {
      _onError(error, 'reopen');
    }
  }

  Future<void> _start() async {
    // _reopen 等关旧会话期间可能已释放：不再开新的。
    if (_disposed) return;
    final HostAssistantEnvelope first = await _openHost();
    // 开上时已释放：[_openHost] 已补发关会话。
    if (_disposed) return;
    _id = first.id;
    _apply(first, force: true);
    unawaited(_pollLoop(_generation));
  }

  /// 把一个动作发给执行设备；返回对端有没有接下（应答回来了）。
  Future<bool> _act(Map<String, Object?> action) async =>
      await _actEnvelope(action) != null;

  /// 把一个动作发给执行设备；返回它的应答，没接下（会话没了 / 请求出错）为 null。
  Future<HostAssistantEnvelope?> _actEnvelope(
    Map<String, Object?> action,
  ) async {
    if (_disposed) return null;
    final String? id = _id;
    if (_lost || id == null) {
      _markUnavailable();
      return null;
    }
    try {
      final HostAssistantEnvelope envelope = await _client.act(
        _target,
        id,
        action,
      );
      _apply(envelope);
      // 应答属于已经换掉的那一场：不算数。
      return envelope.id == _id ? envelope : null;
    } on Object catch (error) {
      _onError(error, 'act');
      return null;
    }
  }

  Future<void> _pollLoop(int generation) async {
    while (!_disposed && !_lost && generation == _generation) {
      final String? id = _id;
      if (id == null) return;
      try {
        final HostAssistantEnvelope envelope = await _client.read(
          _target,
          id,
          after: _revision,
          wait: _longPollWait,
        );
        if (generation != _generation) return;
        _apply(envelope);
      } on Object catch (error) {
        if (generation != _generation) return;
        _onError(error, 'poll');
        if (_disposed || _lost) return;
        await Future<void>.delayed(_retryDelay);
      }
    }
  }

  void _apply(HostAssistantEnvelope envelope, {bool force = false}) {
    if (_disposed || envelope.id != _id) return;
    final bool recovered = _unreachable;
    _unreachable = false;
    if (!force && envelope.revision <= _revision && !recovered) return;
    // 一轮跑完 / 第一次落库：host 那边的存档变了，会话列表重读。
    final bool settled =
        (_view['running'] == true && envelope.view['running'] != true) ||
        (_hostEntries.isEmpty &&
            (envelope.view['entries'] as List? ?? const <Object?>[])
                .isNotEmpty);
    _revision = envelope.revision;
    _view = envelope.view;
    _hostEntries = <AgentEntry>[
      for (final Object? raw
          in (_view['entries'] as List? ?? const <Object?>[]))
        if (raw is Map) _liveEntry(Map<String, Object?>.from(raw)),
    ];
    _wakeAsk();
    notifyListeners();
    if (settled) _bumpSessions();
  }

  /// 这里是活的快照：不按存档的中断规则收尾，状态与错误码原样还原。
  static AgentEntry _liveEntry(Map<String, Object?> json) =>
      AgentEntry.fromJson(json, settleInterrupted: false);

  void _onError(Object error, String where) {
    if (_disposed) return;
    ErrorLogService.instance.logDiagnostic(
      'RemoteAiAgent.$where',
      '${_target.label}: $error',
    );
    // 会话没了 / 再试也不会好：停轮询、不再复用，dispose 也不再发关会话请求。
    if (error is HostAssistantException &&
        (error.sessionGone || error.permanent)) {
      _lost = true;
    }
    _markUnavailable();
  }

  void _markUnavailable() {
    _wakeAsk();
    if (_unreachable) {
      notifyListeners();
      return;
    }
    _unreachable = true;
    _notices.add((
      _hostEntries.length,
      AgentEntry(
        id: 'remote-notice-${++_noticeSeq}',
        kind: AgentEntryKind.notice,
        createdAt: DateTime.now().millisecondsSinceEpoch,
        errorCode: kAiAgentRemoteUnavailableCode,
      ),
    ));
    notifyListeners();
  }

  /// 开 host 会话并登记到 [_hostOpens]。应答回来时若已释放，就地补发关会话
  /// （与应答同一轮回调里判定，释放不会插在两者之间），[dispose] 等它一起落地。
  Future<HostAssistantEnvelope> _openHost({String? resume}) {
    final Future<HostAssistantEnvelope> opened = _client.open(
      _target,
      feature: kHostAssistantFeatureAgent,
      locale: _locale,
      resume: resume,
    );
    final Future<void> settled = opened.then<void>(
      (HostAssistantEnvelope envelope) {
        if (_disposed) return _closeHost(envelope.id);
      },
      // 开会话的失败由调用方处理；这里只关心它何时落地。
      onError: (Object _) {},
    );
    _hostOpens.add(settled);
    unawaited(settled.whenComplete(() => _hostOpens.remove(settled)));
    return opened;
  }

  Future<void> _closeHost(String id) {
    final Future<void> sent = _sendCloseHost(id);
    _hostCloses.add(sent);
    return sent.whenComplete(() => _hostCloses.remove(sent));
  }

  Future<void> _sendCloseHost(String id) async {
    try {
      await _client.close(_target, id);
    } on Object catch (error) {
      ErrorLogService.instance.logDiagnostic(
        'RemoteAiAgent.close',
        '${_target.label}: $error',
      );
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _wakeAsk();
    if (identical(active, this)) active = null;
    final String? hostSession = _lost ? null : _id;
    // 退出即关 host 上的会话（待答卡片在 host 上按拒绝收尾）；失败只记诊断，
    // host 闲置回收兜底。会话没了 / 永久失败时关会话也不会成功，不发。在途的开会话
    // 请求先等它落地（开上的由 [_openHost] 补关），连同换场时还在途的关旧会话请求
    // 全部发完再释放 client，在途的长轮询随之以 cancelled 收尾。
    unawaited(() async {
      if (hostSession != null) await _closeHost(hostSession);
      while (_hostOpens.isNotEmpty || _hostCloses.isNotEmpty) {
        await Future.wait(<Future<void>>[..._hostOpens, ..._hostCloses]);
      }
      _client.dispose();
    }());
    _sessionsRevision.dispose();
    super.dispose();
  }
}
