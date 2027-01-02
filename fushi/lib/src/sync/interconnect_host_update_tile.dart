/// 互联 client 侧的「主机版本」行（反馈 Pp8XPyve0N）：显示已配对 host 的 app 版本、
/// 是否有新版本，提供「更新主机」按钮并跟踪 host 的更新进度，host 重启后自动重连并
/// 报出新版本号。
///
/// 远程调用经 [HostUpdateRemote] 注入（生产 = [InterconnectHostUpdateRemote]），
/// 行本身只管状态与展示，widget 测试可直接喂假 remote。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fushi_engine/sync/host_update/host_update_protocol.dart';

import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/sync_backend.dart'
    show SyncAuthError, SyncAuthFailureKind;
import 'package:fushi/src/sync/sync_error_messages.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/updates/host_self_update_service.dart'
    show kHostUpdateErrorCancelled, kHostUpdateErrorInstallPermission;
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// 主机版本行要用到的远程调用。
abstract interface class HostUpdateRemote {
  /// 是否至少配对好了一台已启用的主机（带配对凭据）。纯本地判定、不发网络请求；
  /// 未配对时（例如只填了地址但还没完成配对）界面直接提示先完成配对，不发起 [status]
  /// 查询也不写错误日志。
  Future<bool> isPaired();

  /// 此刻所连 host 的身份、版本与更新状态；`status == null` = 这台 host 不提供远程
  /// 更新（老 host / 无头服务端）。
  ///
  /// 已配对多台 host 时，前后两次调用可能问到不同的 host。[onlyHost] 非 null = 只认
  /// 这台：此刻连的是另一台时抛 [HostUpdateOtherHost]，不发请求。
  Future<HostUpdateAnswer> status({bool refresh = false, String? onlyHost});

  /// 让 [onlyHost] 这台 host 开始更新（[nonce] 来自刚拿到的 [status]）。此刻连的
  /// 是另一台时抛 [HostUpdateOtherHost]，不发请求。
  Future<HostUpdateStatus> trigger(String nonce, {required String onlyHost});
}

/// 生产实现：打当前已配对 host 的 `/api/host/update`。
class InterconnectHostUpdateRemote implements HostUpdateRemote {
  InterconnectHostUpdateRemote(this._repo, {InterconnectSyncBackend? backend})
    : _backend = backend ?? InterconnectSyncBackend.instance;

  final SyncRepository _repo;
  final InterconnectSyncBackend _backend;

  @override
  Future<bool> isPaired() => _repo.hasPairedInterconnectCredentials();

  @override
  Future<HostUpdateAnswer> status({bool refresh = false, String? onlyHost}) =>
      _backend.getRemoteHostUpdateStatus(
        repo: _repo,
        refresh: refresh,
        onlyHost: onlyHost,
      );

  @override
  Future<HostUpdateStatus> trigger(String nonce, {required String onlyHost}) =>
      _backend.triggerRemoteHostUpdate(
        repo: _repo,
        nonce: nonce,
        onlyHost: onlyHost,
      );
}

/// 主机拒绝原因 → 给用户的一句话。
String hostUpdateDenialText(HostUpdateDenial denial) => switch (denial) {
  HostUpdateDenial.disabled => t.interconnect_host_update_reason_disabled,
  HostUpdateDenial.unsupported => t.interconnect_host_update_reason_unsupported,
  HostUpdateDenial.zone => t.interconnect_host_update_reason_zone,
  HostUpdateDenial.peerTokenRequired =>
    t.interconnect_host_update_reason_pairing,
  HostUpdateDenial.invalidNonce => t.interconnect_host_update_reason_retry,
  HostUpdateDenial.busy => t.interconnect_host_update_reason_busy,
  HostUpdateDenial.noUpdate => t.interconnect_host_update_reason_no_update,
};

/// host 状态 → 副标题（纯函数，便于单测）。
String hostUpdateStatusText(HostUpdateStatus status) {
  final String? latest = status.latestVersion;
  switch (status.phase) {
    case HostUpdatePhase.downloading:
      final int percent = ((status.progress ?? 0) * 100).clamp(0, 100).round();
      return t.interconnect_host_update_downloading(percent: percent);
    case HostUpdatePhase.installing:
      return t.interconnect_host_update_installing;
    case HostUpdatePhase.awaitingHostConfirmation:
      return status.error == kHostUpdateErrorInstallPermission
          ? t.interconnect_host_update_awaiting_permission
          : t.interconnect_host_update_awaiting_confirm;
    case HostUpdatePhase.failed:
      if (status.error == kHostUpdateErrorCancelled) {
        return t.interconnect_host_update_cancelled;
      }
      return t.interconnect_host_update_failed(message: status.error ?? '');
    case HostUpdatePhase.idle:
      break;
  }
  if (!status.supported) return t.interconnect_host_update_reason_unsupported;
  if (latest == null) {
    return t.interconnect_host_update_up_to_date(
      version: status.currentVersion,
    );
  }
  final String available = t.interconnect_host_update_available(
    current: status.currentVersion,
    latest: latest,
  );
  return status.remoteUpdateAllowed
      ? available
      : '$available\n${t.interconnect_host_update_reason_disabled}';
}

/// 让 [host] 这台开始自更新：现取一张 nonce（单次有效、短 TTL，别用早先拿到的那张）
/// 再触发；两步都只认 [host]（会话换到另一台时抛 [HostUpdateOtherHost]，不发请求）。
/// 设置页「更新主机」按钮与 CLI 共用。
Future<HostUpdateStatus> startInterconnectHostUpdate(
  HostUpdateRemote remote, {
  required String host,
}) async {
  final HostUpdateStatus? fresh = (await remote.status(onlyHost: host)).status;
  final String? nonce = fresh?.nonce;
  if (fresh == null || nonce == null) {
    throw const HostUpdateRejected(HostUpdateDenial.unsupported);
  }
  return remote.trigger(nonce, onlyHost: host);
}

class InterconnectHostUpdateTile extends StatefulWidget {
  const InterconnectHostUpdateTile({
    super.key,
    required this.remote,
    this.pollInterval = const Duration(seconds: 2),
    this.reconnectWindow = const Duration(minutes: 5),
    this.now,
    this.pairingChanges,
  });

  final HostUpdateRemote remote;

  /// 触发后多久问一次 host 进度。
  final Duration pollInterval;

  /// host 断线（重启中）后最多等多久重新连上——从**断线那一刻**算起，与之前下载了
  /// 多久无关（慢网下载可以远超这个窗口）。
  final Duration reconnectWindow;

  /// 时钟（测试缝；null = [DateTime.now]）。
  final DateTime Function()? now;

  /// 配对列表变更通知（测试可注入；null = [SyncRepository.fushiClientUrlsRevision]）。
  /// 用户在「配对与设备」完成配对或清空凭据后，本行自动重判是否已配对。
  final Listenable? pairingChanges;

  @override
  State<InterconnectHostUpdateTile> createState() =>
      _InterconnectHostUpdateTileState();
}

class _InterconnectHostUpdateTileState extends State<InterconnectHostUpdateTile>
    with StateResourceScope<InterconnectHostUpdateTile> {
  HostUpdateStatus? _status;

  /// [_status] 是哪台 host 答的（[HostUpdateAnswer.host]）。触发与跟踪只认这一台：
  /// 已配对多台 host 时会话可能换到另一台，它的版本号不是这一台的更新结果
  /// （BUG-4457）。
  String? _host;
  bool _loading = true;
  bool _notPaired = false;
  bool _hostLacksFeature = false;
  String? _message;

  /// 触发更新那一刻 host 的版本；非 null = 正在跟踪这一轮更新。
  String? _trackingFrom;

  /// 跟踪期间第一次连不上 host 的时刻；非 null = host 正在重启（[_reconnecting]），
  /// 重连窗口从这里起算，任何一次问到 host 就清掉。
  DateTime? _disconnectedSince;
  bool get _reconnecting => _disconnectedSince != null;
  Timer? _poll;

  /// 加载代数：并发的 [_load] / 配对变更只认最后发起的那一次，避免晚到的旧结果覆盖新状态。
  int _loadGeneration = 0;

  Listenable get _pairingChanges =>
      widget.pairingChanges ?? SyncRepository.fushiClientUrlsRevision;

  @override
  void initState() {
    super.initState();
    listenTo(_pairingChanges, _onPairingChanged, slot: #pairingChanges);
    unawaited(_load(refresh: true));
  }

  @override
  void didUpdateWidget(InterconnectHostUpdateTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    final Listenable oldListenable =
        oldWidget.pairingChanges ?? SyncRepository.fushiClientUrlsRevision;
    final Listenable nextListenable = _pairingChanges;
    if (!identical(oldListenable, nextListenable)) {
      listenTo(nextListenable, _onPairingChanged, slot: #pairingChanges);
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  void _onPairingChanged() {
    if (!mounted) return;
    unawaited(_syncPairingState());
  }

  Future<void> _syncPairingState() async {
    final bool paired;
    try {
      paired = await widget.remote.isPaired();
    } catch (e, stack) {
      ErrorLogService.instance.log('Interconnect.hostUpdate', e, stack);
      return;
    }
    if (!mounted) return;
    if (!paired) {
      _loadGeneration++;
      _markNotPaired();
      return;
    }
    // 从未配对变成已配对（或首载尚未出结果时配对已完成）：自动查一次主机版本；
    // 原本已配对且已加载时不因后台地址学习重复打 host。
    if (_trackingFrom == null &&
        (_notPaired || (_loading && _status == null))) {
      await _load(refresh: true);
    }
  }

  void _markNotPaired() {
    _poll?.cancel();
    _poll = null;
    setState(() {
      _notPaired = true;
      _loading = false;
      _status = null;
      _host = null;
      _hostLacksFeature = false;
      _message = null;
      _trackingFrom = null;
      _disconnectedSince = null;
    });
  }

  Future<void> _load({bool refresh = false}) async {
    final int generation = ++_loadGeneration;
    try {
      if (!await widget.remote.isPaired()) {
        if (!mounted || generation != _loadGeneration) return;
        _markNotPaired();
        return;
      }
      if (!mounted || generation != _loadGeneration) return;
      if (!_loading || _notPaired) {
        setState(() {
          _notPaired = false;
          _loading = true;
        });
      }
      final HostUpdateAnswer answer = await widget.remote.status(
        refresh: refresh,
      );
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _notPaired = false;
        _status = answer.status;
        _host = answer.host;
        _hostLacksFeature = answer.status == null;
        _message = null;
      });
    } on HostUpdateRejected catch (e) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _notPaired = false;
        _message = hostUpdateDenialText(e.denial);
      });
    } on SyncAuthError catch (e, stack) {
      if (e.kind == SyncAuthFailureKind.pairingNotConfigured) {
        // 并发清空凭据 / 取消配对：未配对是预期状态，不记错误日志。
        if (!mounted || generation != _loadGeneration) return;
        _markNotPaired();
        return;
      }
      ErrorLogService.instance.log('Interconnect.hostUpdate', e, stack);
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _notPaired = false;
        _message = friendlySyncErrorDetail(e);
      });
    } catch (e, stack) {
      ErrorLogService.instance.log('Interconnect.hostUpdate', e, stack);
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _notPaired = false;
        _message = friendlySyncErrorDetail(e);
      });
    } finally {
      if (mounted && generation == _loadGeneration && _loading) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _trigger() async {
    final HostUpdateStatus? current = _status;
    final String? latest = current?.latestVersion;
    final String? host = _host;
    if (current == null ||
        latest == null ||
        host == null ||
        _notPaired ||
        _trackingFrom != null) {
      return;
    }
    final bool confirmed = await showFushiConfirmDialog(
      context: context,
      title: t.interconnect_host_update_confirm_title,
      message: t.interconnect_host_update_confirm_body(version: latest),
      confirmLabel: t.interconnect_host_update_action,
      icon: FushiIcons.server,
    );
    if (!confirmed || !mounted) return;
    try {
      if (!await widget.remote.isPaired()) {
        if (mounted) _markNotPaired();
        return;
      }
      if (!mounted) return;
      setState(() => _loading = true);
      // 用户确认的是 [host] 这台的更新：现取 nonce 与触发都只认它（与 CLI 共用）。
      final HostUpdateStatus started = await startInterconnectHostUpdate(
        widget.remote,
        host: host,
      );
      if (!mounted) return;
      setState(() {
        _status = started;
        _message = null;
        _trackingFrom = started.currentVersion;
        _disconnectedSince = null;
      });
      _poll?.cancel();
      _poll = Timer.periodic(widget.pollInterval, (_) => _pollOnce());
    } on HostUpdateRejected catch (e) {
      if (mounted) setState(() => _message = hostUpdateDenialText(e.denial));
    } on HostUpdateOtherHost catch (e) {
      // 确认框弹着的时候会话换到了另一台 host：没有发起任何更新。把这一行换成
      // 现在连着的那台的状态并说明，用户核对后可以再点。
      ErrorLogService.instance.logDiagnostic('Interconnect.hostUpdate', e);
      await _load();
      if (mounted && !_notPaired) {
        setState(() => _message = t.interconnect_host_update_host_changed);
      }
    } on SyncAuthError catch (e) {
      if (e.kind == SyncAuthFailureKind.pairingNotConfigured) {
        if (mounted) _markNotPaired();
        return;
      }
      ErrorLogService.instance.logDiagnostic('Interconnect.hostUpdate', e);
      if (mounted) {
        setState(
          () => _message = t.interconnect_host_update_failed(
            message: friendlySyncErrorDetail(e),
          ),
        );
      }
    } catch (e) {
      ErrorLogService.instance.logDiagnostic('Interconnect.hostUpdate', e);
      if (mounted) {
        setState(
          () => _message = t.interconnect_host_update_failed(
            message: friendlySyncErrorDetail(e),
          ),
        );
      }
    } finally {
      if (mounted && _loading) setState(() => _loading = false);
    }
  }

  bool _polling = false;

  DateTime _now() => (widget.now ?? DateTime.now)();

  void _notePollDisconnect() {
    final DateTime now = _now();
    final DateTime since = _disconnectedSince ?? now;
    if (now.difference(since) > widget.reconnectWindow) {
      _stopTracking(t.interconnect_host_update_reconnect_timeout);
      return;
    }
    setState(() => _disconnectedSince = since);
  }

  Future<void> _pollOnce() async {
    final String? from = _trackingFrom;
    if (from == null || _polling) return;
    _polling = true;
    try {
      if (!await widget.remote.isPaired()) {
        if (mounted && _trackingFrom == from) _markNotPaired();
        return;
      }
      // 只认被更新的那台：它重启期间会话可能换到另一台已配对的 host，那台答的版本
      // 号与这一轮更新无关（[HostUpdateOtherHost] 走下面的 catch = 还没回来）。
      final HostUpdateStatus? status = (await widget.remote.status(
        onlyHost: _host,
      )).status;
      if (!mounted || _trackingFrom != from) return;
      if (status == null) {
        // host 回了 404：它回来了，却不再提供远程更新（降级 / 换成无头服务端）。
        // 这是明确应答、等下去不会变：结束这一轮跟踪，如实显示
        // 「主机不提供远程更新」，不当断连进重连窗。
        _stopTracking(null);
        setState(() {
          _status = null;
          _hostLacksFeature = true;
        });
        return;
      }
      if (status.currentVersion != from) {
        // host 重启回来、版本变了：这一轮结束。
        _stopTracking(
          t.interconnect_host_update_done(version: status.currentVersion),
        );
        setState(() => _status = status);
        return;
      }
      setState(() {
        _status = status;
        _disconnectedSince = null;
      });
      // 失败：本轮结束。等 host 上的人确认安装（Android）：host 这边已经没有在跑的
      // 东西了，结果取决于 host 上的人——不再每 2 秒问一次，按钮放回来；安装框被
      // 取消 / 没人点时，再点一次「更新主机」即可重新弹出安装确认。
      if (status.phase == HostUpdatePhase.failed ||
          status.phase == HostUpdatePhase.awaitingHostConfirmation) {
        _stopTracking(null);
      }
    } on SyncAuthError catch (e) {
      if (!mounted || _trackingFrom != from) return;
      if (e.kind == SyncAuthFailureKind.pairingNotConfigured) {
        _markNotPaired();
        return;
      }
      _notePollDisconnect();
    } catch (_) {
      // 桌面 host 由安装器接班后进程退出：连接失败 = 正在重启，继续等它回来。
      // 会话换到了另一台 host（[HostUpdateOtherHost]）同样是「这一台还没回来」。
      if (!mounted || _trackingFrom != from) return;
      _notePollDisconnect();
    } finally {
      _polling = false;
    }
  }

  void _stopTracking(String? message) {
    _poll?.cancel();
    _poll = null;
    setState(() {
      _trackingFrom = null;
      _disconnectedSince = null;
      _message = message;
    });
  }

  String _subtitle() {
    if (_notPaired) return t.sync_err_not_paired;
    if (_reconnecting) return t.interconnect_host_update_restarting;
    final String? message = _message;
    final HostUpdateStatus? status = _status;
    if (message != null) {
      return status == null
          ? message
          : '${hostUpdateStatusText(status)}\n$message';
    }
    if (_hostLacksFeature) return t.interconnect_host_update_reason_unavailable;
    if (status == null) return t.interconnect_host_update_checking;
    return hostUpdateStatusText(status);
  }

  bool get _busy =>
      _loading || _trackingFrom != null || (_status?.phase.isBusy ?? false);

  @override
  Widget build(BuildContext context) {
    final HostUpdateStatus? status = _status;
    final bool canTrigger =
        !_busy && !_notPaired && (status?.canTrigger ?? false);
    final double? progress = status?.phase == HostUpdatePhase.downloading
        ? status?.progress
        : null;
    final Widget trailing = _busy
        ? SizedBox(
            key: const ValueKey<String>('busy'),
            width: 20,
            height: 20,
            child: FushiCircularProgressIndicator(
              strokeWidth: 2,
              value: progress,
            ),
          )
        : FushiFilledButton.tonal(
            key: const ValueKey<String>('action'),
            onPressed: canTrigger ? _trigger : null,
            child: Text(t.interconnect_host_update_action),
          );
    return AdaptiveSettingsRow(
      title: t.interconnect_host_update_title,
      subtitle: _subtitle(),
      icon: FushiIcons.server,
      controlBelow: true,
      // 行级 onTap 让本行成为焦点目标（方向键 / 手柄 A 可触发），同配置搬运行。
      // 能更新时触发更新，否则重新问一次 host。
      onTap: _busy
          ? null
          : (canTrigger ? _trigger : () => _load(refresh: true)),
      trailing: AnimatedSwitcher(
        duration: fushiMotionDuration(context, FushiMotion.short),
        child: trailing,
      ),
    );
  }
}
