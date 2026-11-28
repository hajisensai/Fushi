/// Discord 动态的总控（与设计系统无关）：把 [PresenceHub.current]、用户设置与三份隐私
/// 快照合成「现在该发什么」，交给原生传输层（`FfcPresenceClient`，Rust 持有连接 / 重连 /
/// 节流）。设计见 `docs/specs/2026-11-28-discord-presence.md`。
///
/// 判定顺序（任一不过就清空状态，不发泛化文案，D2）：
/// 1. 开关开着、本机是桌面端、配置了 Discord 应用 ID；
/// 2. hub 有当前动态，且这一类没被用户关掉；
/// 3. 隐私闸放行（`presenceSubjectBlocked`；快照没读完 = 拦）。
/// 只有内容变了才下发；同一份 payload 不重复发。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'package:fushi/src/presence/discord_presence_payload.dart';
import 'package:fushi/src/presence/presence_activity.dart';
import 'package:fushi/src/presence/presence_hub.dart';
import 'package:fushi/src/presence/presence_privacy.dart';

/// Fushi 在 Discord Developer Portal 注册的应用 ID（公开值，不是密钥）。空 = 本构建
/// 不提供 Discord 动态（设置分区也不显示）。构建时可用
/// `--dart-define=FUSHI_DISCORD_APP_ID=<id>` 覆盖，便于在正式 ID 落地前本机验证。
const String kFushiDiscordApplicationId = String.fromEnvironment(
  'FUSHI_DISCORD_APP_ID',
);

/// 本构建是否提供 Discord 动态。
bool get discordPresenceConfigured => kFushiDiscordApplicationId.isNotEmpty;

/// 原生传输层的最小接口（生产 = `FfcPresenceClient` 的适配，测试 = 假实现）。
abstract interface class DiscordPresenceTransport {
  void start(String applicationId);
  void setActivity(String activityJson);
  void clearActivity();
  void stop();

  /// Discord 确认收下了一条非空动态（一次性提示据此判断「真的发出去了」）。
  Stream<void> get activityApplied;
}

class DiscordPresenceController {
  DiscordPresenceController({
    required PresenceHub hub,
    required DiscordPresenceTransport transport,
    required ValueListenable<DiscordPresenceSettings> settings,
    required DiscordPresenceStrings Function() strings,
    required Stream<void> privacyChanges,
    required Future<PresencePrivacyView> Function() loadPrivacy,
    String applicationId = kFushiDiscordApplicationId,
    bool platformSupported = true,
    DateTime Function()? now,
    VoidCallback? onFirstApplied,
    Duration privacyReloadDebounce = const Duration(milliseconds: 300),
  }) : _hub = hub,
       _transport = transport,
       _settings = settings,
       _strings = strings,
       _privacyChanges = privacyChanges,
       _loadPrivacy = loadPrivacy,
       _applicationId = applicationId,
       _platformSupported = platformSupported,
       _now = now ?? DateTime.now,
       _onFirstApplied = onFirstApplied,
       _privacyReloadDebounce = privacyReloadDebounce;

  final PresenceHub _hub;
  final DiscordPresenceTransport _transport;
  final ValueListenable<DiscordPresenceSettings> _settings;
  final DiscordPresenceStrings Function() _strings;
  final Stream<void> _privacyChanges;
  final Future<PresencePrivacyView> Function() _loadPrivacy;
  final String _applicationId;
  final bool _platformSupported;
  final DateTime Function() _now;
  final VoidCallback? _onFirstApplied;
  final Duration _privacyReloadDebounce;

  bool _running = false;
  bool _disposed = false;
  PresencePrivacyView? _privacy;
  StreamSubscription<void>? _privacySub;
  StreamSubscription<void>? _appliedSub;
  Timer? _reloadDebounce;
  int _reloadGeneration = 0;

  /// 上一次下发的内容：null = 已清空（或从未发过）。
  String? _sent;

  /// 当前是否该工作（开关 × 平台 × 应用 ID）。
  bool get _shouldRun =>
      !_disposed &&
      _platformSupported &&
      _applicationId.isNotEmpty &&
      _settings.value.enabled;

  void start() {
    _hub.addListener(_recompute);
    _settings.addListener(_onSettingsChanged);
    _onSettingsChanged();
  }

  void _onSettingsChanged() {
    if (_shouldRun && !_running) {
      _running = true;
      _transport.start(_applicationId);
      _appliedSub = _transport.activityApplied.listen((_) {
        _onFirstApplied?.call();
      });
      _privacySub = _privacyChanges.listen((_) => _scheduleReload());
    } else if (!_shouldRun && _running) {
      _running = false;
      _send(null);
      _transport.stop();
      _sent = null;
      _builtFor = null;
      _built = null;
      unawaited(_appliedSub?.cancel());
      unawaited(_privacySub?.cancel());
      _appliedSub = null;
      _privacySub = null;
      _reloadDebounce?.cancel();
      _reloadGeneration++;
      _privacy = null;
      return;
    }
    _recompute();
  }

  void _scheduleReload() {
    _reloadDebounce?.cancel();
    // 首份不等：没有快照前一律被拦，越早读完越早能发。
    if (_privacy == null) {
      unawaited(_reload());
      return;
    }
    _reloadDebounce = Timer(_privacyReloadDebounce, () => unawaited(_reload()));
  }

  Future<void> _reload() async {
    final int generation = ++_reloadGeneration;
    final PresencePrivacyView view;
    try {
      view = await _loadPrivacy();
    } on Object catch (error, stack) {
      // 读不出快照 = 无法证明可以发：保持（或退回）被拦状态，清空并记一笔。
      debugPrint('[discord-presence] privacy load failed: $error\n$stack');
      if (generation != _reloadGeneration || !_running) return;
      _privacy = null;
      _recompute();
      return;
    }
    if (generation != _reloadGeneration || !_running) return;
    _privacy = view;
    _recompute();
  }

  void _recompute() {
    if (!_running) return;
    final PresenceActivity? activity = _hub.current;
    final DiscordPresenceSettings settings = _settings.value;
    if (activity == null ||
        settings.kindsOff.contains(activity.kind) ||
        presenceSubjectBlocked(activity.subject, _privacy)) {
      _send(null);
      return;
    }
    // 同一条动态 + 同一份设置只组装一次：播放类的时间戳按「组装那一刻 − 播放位置」
    // 算，位置是上报那一刻的；隐私快照重读等无关触发若重组，开始时间会往后漂。
    if (!identical(activity, _builtFor) || settings != _builtWith) {
      _builtFor = activity;
      _builtWith = settings;
      _built = jsonEncode(
        buildDiscordActivity(activity, settings, _strings(), now: _now()),
      );
    }
    _send(_built);
  }

  PresenceActivity? _builtFor;
  DiscordPresenceSettings? _builtWith;
  String? _built;

  /// 下发（null = 清空）。与上一次相同就不发；从没发过时的清空也不发。
  void _send(String? payload) {
    if (payload == _sent) return;
    if (payload == null) {
      _transport.clearActivity();
    } else {
      _transport.setActivity(payload);
    }
    _sent = payload;
  }

  void dispose() {
    if (_disposed) return;
    _hub.removeListener(_recompute);
    _settings.removeListener(_onSettingsChanged);
    _disposed = true;
    _onSettingsChanged();
  }
}
