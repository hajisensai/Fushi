/// Discord 动态的 app 端装配：原生传输层适配、从偏好读设置、一次性提示，以及
/// app 根调用的 [startDiscordPresence]。判定与组装都在 `discord_presence_controller.dart`
/// / `discord_presence_payload.dart`，这里只接线。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:fushi_audio/fushi_audio.dart' show StudyClock;
import 'package:fushi_compute/fushi_compute.dart'
    show FfcPresenceClient, FfcPresenceEvent, FfcPresenceEventKind;
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/presence/discord_presence_controller.dart';
import 'package:fushi/src/presence/discord_presence_payload.dart';
import 'package:fushi/src/presence/presence_activity.dart';
import 'package:fushi/src/presence/presence_hub.dart';
import 'package:fushi/src/presence/presence_privacy.dart';
import 'package:fushi/src/settings/settings_schema_discord_presence.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart'
    show FushiSnackBar;
import 'package:fushi/src/utils/misc/platform_utils.dart';

/// [DiscordPresenceTransport] 的生产实现：Rust `ffc_presence_*`（`native/fushi_compute`）。
final class FfcDiscordPresenceTransport implements DiscordPresenceTransport {
  FfcDiscordPresenceTransport([FfcPresenceClient? client])
    : _client = client ?? FfcPresenceClient();

  final FfcPresenceClient _client;

  @override
  void start(String applicationId) => _client.start(applicationId);

  @override
  void setActivity(String activityJson) => _client.setActivity(activityJson);

  @override
  void clearActivity() => _client.clearActivity();

  @override
  void stop() => _client.stop();

  @override
  Stream<void> get activityApplied => _client.events
      .where(
        (FfcPresenceEvent e) => e.kind == FfcPresenceEventKind.activityApplied,
      )
      .map((FfcPresenceEvent _) {});
}

/// 把偏好里的 Discord 动态设置读成一个 [ValueListenable]；只有设置真的变了才通知
/// （偏好仓库任何一个键变都会 notify）。
final class DiscordPresenceSettingsSource extends ChangeNotifier
    implements ValueListenable<DiscordPresenceSettings> {
  DiscordPresenceSettingsSource(this._prefs) : _value = _read(_prefs) {
    _prefs.addListener(_onPrefs);
  }

  final PreferencesRepository _prefs;
  DiscordPresenceSettings _value;

  @override
  DiscordPresenceSettings get value => _value;

  static DiscordPresenceSettings _read(PreferencesRepository p) {
    final Set<String> off = p.discordPresenceKindsOff.toSet();
    return DiscordPresenceSettings(
      enabled: p.discordPresenceEnabled,
      detail: DiscordPresenceDetail.parse(p.discordPresenceDetail),
      name: DiscordPresenceName.parse(p.discordPresenceName),
      kindsOff: <PresenceKind>{
        for (final PresenceKind k in PresenceKind.values)
          if (off.contains(k.name)) k,
      },
      showCover: p.discordPresenceCover,
      showElapsed: p.discordPresenceElapsed,
    );
  }

  void _onPrefs() {
    final DiscordPresenceSettings next = _read(_prefs);
    if (next == _value) return;
    _value = next;
    notifyListeners();
  }

  @override
  void dispose() {
    _prefs.removeListener(_onPrefs);
    super.dispose();
  }
}

/// 第一次真的发出状态时弹一次（D1）：说明在显示什么、私密 / 上锁 / NSFW 不会显示，
/// 带「关闭」按钮；之后不再弹。messenger 还没挂上时这次先不弹、不记已弹，下一次
/// 发出时再试。
void showDiscordPresenceNoticeOnce({
  required PreferencesRepository prefs,
  required GlobalKey<ScaffoldMessengerState> messenger,
}) {
  if (prefs.discordPresenceNoticeShown) return;
  final ScaffoldMessengerState? state = messenger.currentState;
  if (state == null) return;
  unawaited(prefs.setDiscordPresenceNoticeShown(true));
  state.showSnackBar(
    FushiSnackBar(
      key: const ValueKey<String>('discord-presence-notice'),
      content: Text(discordPresenceNoticeText),
      persist: true,
      action: SnackBarAction(
        label: discordPresenceNoticeTurnOff,
        onPressed: () => unawaited(prefs.setDiscordPresenceEnabled(false)),
      ),
    ),
  );
}

/// app 根在初始化完成后调用一次；返回的句柄在 app 退出时 [DiscordPresenceHandle.dispose]。
/// 非桌面端 / 本构建没配应用 ID 时返回 null（什么都不接）。
DiscordPresenceHandle? startDiscordPresence(AppModel appModel) {
  if (!isDesktopPlatform || !discordPresenceConfigured) return null;
  final PresenceHub hub = PresenceHub.instance;
  final PreferencesRepository prefs = appModel.prefsRepo;
  StudyClock.activitySink = hub.touchStudy;
  hub.setIdleTimeout(appModel.readingIdleTimeout);
  void syncIdle() => hub.setIdleTimeout(appModel.readingIdleTimeout);
  prefs.addListener(syncIdle);
  final DiscordPresenceSettingsSource settings = DiscordPresenceSettingsSource(
    prefs,
  );
  final DiscordPresenceController controller = DiscordPresenceController(
    hub: hub,
    transport: FfcDiscordPresenceTransport(),
    settings: settings,
    strings: discordPresenceStrings,
    privacyChanges: presencePrivacyReloadTriggers(appModel.database),
    loadPrivacy: () => PresencePrivacyView.load(appModel.database),
    platformSupported: isDesktopPlatform,
    onFirstApplied: () => showDiscordPresenceNoticeOnce(
      prefs: prefs,
      messenger: appModel.scaffoldMessengerKey,
    ),
  )..start();
  return DiscordPresenceHandle._(() {
    controller.dispose();
    settings.dispose();
    prefs.removeListener(syncIdle);
    if (StudyClock.activitySink == hub.touchStudy) {
      StudyClock.activitySink = null;
    }
  });
}

/// [startDiscordPresence] 的释放句柄。
final class DiscordPresenceHandle {
  DiscordPresenceHandle._(this._dispose);
  final VoidCallback _dispose;
  bool _disposed = false;

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _dispose();
  }
}
