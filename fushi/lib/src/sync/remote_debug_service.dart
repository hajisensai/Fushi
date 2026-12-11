/// 限时远程调试的 app 侧（拍板台 Q-VhIhw-1v）：本机调试窗口、给互联 host 用的日志源与
/// 收件箱、以及本机当 client 时的推送循环。
///
/// - 窗口（[RemoteDebugWindow]，engine）：用户在设置里或用自己的 CLI 打开，选 1–8 小时
///   （CLI 可到 24），到点强制关；只在内存里，app 重启 = 关。
/// - 本机当 host：互联模块（engine `remote_debug_module.dart`）经 [RemoteDebugHost] 读
///   本机状态与日志；窗口关着时端点 404。client 推来的日志进 [inbox]。
/// - 本机当 client：窗口开着就每 [pushInterval] 把新日志推给所连 host（没有新日志时
///   [heartbeatInterval] 推一次只带状态的批次，host 上能看到「还开着」）。host 不认识
///   这个端点（老版本 / 无头服务端）就停推，状态如实显示。
///
/// 出本机的日志一律过 [redactFeedbackLog]（与反馈上传同一道脱敏：家目录、令牌、
/// Authorization / Cookie、邮箱）——「日志离开本机」只有这一种出口形态。
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:fushi/src/feedback/feedback_diagnostics.dart'
    show collectFeedbackMeta;
import 'package:fushi/src/feedback/feedback_log_redaction.dart';
import 'package:fushi/src/sync/interconnect_role.dart'
    show kInterconnectRemoteDebugApplicability, loadSyncApplicabilityInputs;
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/sync_backend.dart'
    show SyncAuthError, SyncAuthFailureKind;
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/frame_safe_notifier.dart';
import 'package:fushi_engine/sync/remote_debug/remote_debug_inbox.dart';
import 'package:fushi_engine/sync/remote_debug/remote_debug_module.dart';
import 'package:fushi_engine/sync/remote_debug/remote_debug_protocol.dart';
import 'package:fushi_engine/sync/remote_debug/remote_debug_window.dart';

/// 本机当 client 时推送的状态（界面与 `debug.remote.status` 显示）。
enum RemoteDebugPushState {
  /// 窗口关着，不推。
  idle,

  /// 本机没有配对的 host（或互联没开）：没处可推，本机当 host 时照常被拉。
  noHost,

  /// 正在推。
  pushing,

  /// 所连 host 不收（老版本 / 无头服务端）。
  hostUnsupported,

  /// 上一次推失败（网络 / 凭据），下一轮重试。
  failing,
}

/// 推送用的 host 通道（生产 = [InterconnectSyncBackend.instance]；测试给假件）。
abstract interface class RemoteDebugPushChannel {
  Future<void> push(RemoteDebugPushBatch batch, {required bool reload});
}

final class _BackendPushChannel implements RemoteDebugPushChannel {
  _BackendPushChannel(this.repo);

  final SyncRepository repo;

  /// 窗口开着（存着的意图）也只在本机担任互联角色时才往外给日志：设置页「限时远程调试」区
  /// 随同一个判据（[kInterconnectRemoteDebugApplicability]）显隐。互联关掉之后窗口藏起来了，
  /// 不能还在往已配对的 host 推——按「没有 host 可推」处理。
  @override
  Future<void> push(RemoteDebugPushBatch batch, {required bool reload}) async {
    final bool windowApplies = kInterconnectRemoteDebugApplicability
        .effective<bool>(
          await loadSyncApplicabilityInputs(repo),
          stored: true,
          inert: false,
        );
    if (!windowApplies) {
      throw SyncAuthError(
        'interconnect role inactive',
        kind: SyncAuthFailureKind.pairingNotConfigured,
      );
    }
    await InterconnectSyncBackend.instance.pushRemoteDebugBatch(
      repo: repo,
      batch: batch,
      reload: reload,
    );
  }
}

/// 本机日志源（生产 = [ErrorLogService.instance]）。
typedef RemoteDebugLogReader =
    RemoteDebugLogPage Function({
      required int after,
      String? clientEpoch,
      int? limit,
    });

class AppRemoteDebugService extends ChangeNotifier
    with FrameSafeNotifier
    implements RemoteDebugHost {
  AppRemoteDebugService({
    RemoteDebugWindow? window,
    RemoteDebugInbox? inbox,
    RemoteDebugLogReader? readLocalLog,
    Future<Map<String, Object?>> Function()? deviceMeta,
    DateTime Function()? now,
    this.pushInterval = const Duration(seconds: 3),
    this.heartbeatInterval = const Duration(seconds: 30),
  }) : window = window ?? RemoteDebugWindow(now: now),
       inbox = inbox ?? RemoteDebugInbox(now: now),
       _readLocalLog =
           readLocalLog ?? ErrorLogService.instance.readRemoteDebugLog,
       _deviceMeta = deviceMeta ?? collectFeedbackMeta,
       _now = now ?? DateTime.now,
       _startedAt = (now ?? DateTime.now)() {
    _windowSub = this.window.changes.listen(_onWindowChanged);
  }

  static final AppRemoteDebugService instance = AppRemoteDebugService();

  @override
  final RemoteDebugWindow window;

  @override
  final RemoteDebugInbox inbox;

  final RemoteDebugLogReader _readLocalLog;
  final Future<Map<String, Object?>> Function() _deviceMeta;
  final DateTime Function() _now;
  final DateTime _startedAt;
  final Duration pushInterval;
  final Duration heartbeatInterval;

  late final StreamSubscription<RemoteDebugWindowState> _windowSub;

  Future<Map<String, Object?>>? _meta;

  RemoteDebugPushChannel? _channel;
  Timer? _pushTimer;
  bool _pushing = false;
  bool _reloadNext = true;
  int _pushedAfter = 0;
  String? _pushedEpoch;
  DateTime? _lastPushAt;

  RemoteDebugPushState _pushState = RemoteDebugPushState.idle;
  RemoteDebugPushState get pushState => _pushState;

  /// 打开窗口 [duration]，并开始往所连 host 推（[channel] 缺省 = 互联会话，按 [repo] 取配对）。
  void open(
    Duration duration, {
    SyncRepository? repo,
    RemoteDebugPushChannel? channel,
  }) {
    _channel = channel ?? (repo == null ? null : _BackendPushChannel(repo));
    window.open(duration);
  }

  /// 立刻关。
  void close() => window.close();

  void _onWindowChanged(RemoteDebugWindowState state) {
    if (state.isOpen) {
      _startPushing();
    } else {
      _stopPushing();
    }
    notifyListenersFrameSafe();
  }

  void _startPushing() {
    _pushTimer?.cancel();
    _reloadNext = true;
    _pushedAfter = 0;
    _pushedEpoch = null;
    _lastPushAt = null;
    _meta = null;
    if (_channel == null) {
      _setPushState(RemoteDebugPushState.noHost);
      return;
    }
    _setPushState(RemoteDebugPushState.pushing);
    _pushTimer = Timer.periodic(pushInterval, (_) => unawaited(pushOnce()));
    unawaited(pushOnce());
  }

  void _stopPushing() {
    _pushTimer?.cancel();
    _pushTimer = null;
    _channel = null;
    _setPushState(RemoteDebugPushState.idle);
  }

  void _setPushState(RemoteDebugPushState s) {
    if (_pushState == s) return;
    _pushState = s;
    notifyListenersFrameSafe();
  }

  /// 推一轮（定时器调；测试直接调）。窗口已关（含到点）就什么也不推。
  Future<void> pushOnce() async {
    final RemoteDebugPushChannel? channel = _channel;
    if (_pushing || channel == null || !window.isOpen) return;
    _pushing = true;
    try {
      final RemoteDebugLogPage page = readLog(
        after: _pushedAfter,
        clientEpoch: _pushedEpoch,
        limit: kRemoteDebugPageMax,
      );
      final DateTime now = _now();
      final DateTime? last = _lastPushAt;
      final bool heartbeatDue =
          last == null || now.difference(last) >= heartbeatInterval;
      if (page.records.isEmpty && page.dropped == 0 && !heartbeatDue) return;
      final Map<String, Object?> status = await remoteDebugStatusOf(this);
      await channel.push(
        RemoteDebugPushBatch(
          epoch: page.epoch,
          device: '${status['device'] ?? status['platform'] ?? '?'}',
          status: status,
          records: page.records,
          dropped: page.dropped,
        ),
        reload: _reloadNext,
      );
      _reloadNext = false;
      _pushedAfter = page.next;
      _pushedEpoch = page.epoch;
      _lastPushAt = now;
      _setPushState(RemoteDebugPushState.pushing);
    } on RemoteDebugUnavailable {
      _pushTimer?.cancel();
      _pushTimer = null;
      _setPushState(RemoteDebugPushState.hostUnsupported);
    } on SyncAuthError catch (e) {
      // 没配对 host：没处可推（本机当 host 时照常被拉）。别的凭据问题下一轮重试。
      _reloadNext = true;
      _setPushState(
        e.kind == SyncAuthFailureKind.pairingNotConfigured
            ? RemoteDebugPushState.noHost
            : RemoteDebugPushState.failing,
      );
    } on Object {
      // 网络抖动 / host 暂时不在：下一轮重试，不刷错误日志（刷了又会被推，自激）。
      _reloadNext = true;
      _setPushState(RemoteDebugPushState.failing);
    } finally {
      _pushing = false;
    }
  }

  @override
  RemoteDebugLogPage readLog({
    required int after,
    String? clientEpoch,
    int? limit,
  }) {
    final RemoteDebugLogPage page = _readLocalLog(
      after: after,
      clientEpoch: clientEpoch,
      limit: limit,
    );
    return RemoteDebugLogPage(
      epoch: page.epoch,
      next: page.next,
      dropped: page.dropped,
      more: page.more,
      records: <RemoteDebugLogRecord>[
        for (final RemoteDebugLogRecord r in page.records)
          RemoteDebugLogRecord(
            seq: r.seq,
            at: r.at,
            kind: r.kind,
            source: r.source,
            message: redactFeedbackLog(r.message),
            stack: r.stack == null ? null : redactFeedbackLog(r.stack!),
          ),
      ],
    );
  }

  @override
  Future<Map<String, Object?>> status() async {
    final Map<String, Object?> meta = await (_meta ??= _deviceMeta());
    final ErrorLogService log = ErrorLogService.instance;
    return <String, Object?>{
      ...meta,
      'uptimeSeconds': _now().difference(_startedAt).inSeconds,
      'errorCount': log.entries.length,
      'diagnosticCount': log.diagnosticEntries.length,
    };
  }

  /// 控制通道 / 设置页用的本机摘要。
  Map<String, Object?> summaryJson() => <String, Object?>{
    'open': window.isOpen,
    if (window.expiresAt case final DateTime at)
      kRemoteDebugExpiresAtKey: at.toUtc().toIso8601String(),
    'push': pushState.name,
    'inboxPeers': inbox.peers.length,
  };

  @override
  void dispose() {
    _pushTimer?.cancel();
    unawaited(_windowSub.cancel());
    unawaited(window.dispose());
    super.dispose();
  }
}
