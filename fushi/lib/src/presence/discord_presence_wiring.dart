/// Discord 动态的 app 端装配：原生传输层适配、从偏好读设置、「检测到 Discord 可以开启」
/// 的一次性提示（[DiscordPresenceOffer]），以及 app 根调用的 [startDiscordPresence]。判定与组装都在 `discord_presence_controller.dart`
/// / `discord_presence_payload.dart`，这里只接线。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:fushi_audio/fushi_audio.dart' show StudyClock;
import 'package:fushi_compute/fushi_compute.dart' show FfcPresenceClient;
import 'package:fushi_engine/leaderboard/local_shelf.dart' show LocalShelfKey;
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/leaderboard/leaderboard_service.dart';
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
  FfcDiscordPresenceTransport(this._client);

  final FfcPresenceClient _client;

  @override
  void start(String applicationId) => _client.start(applicationId);

  @override
  void setActivity(String activityJson) => _client.setActivity(activityJson);

  @override
  void clearActivity() => _client.clearActivity();

  @override
  void stop() => _client.stop();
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
      showButtons: p.discordPresenceButtons,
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

/// 默认关时的「检测到本机 Discord 在运行，可以开启」一次性提示（拍板 pr4659：默认关，
/// 自动检测后提醒用户可以开，不替用户开）。与设计系统无关，纯调度。
///
/// 只在「没开 × 没提示过」时工作：启动时探一次，之后每 [interval] 探一次（Discord 常在
/// Fushi 之后才打开）；探到就交 [show] 弹提示，弹出去了才记「已提示」并停表——messenger
/// 还没挂上时这次不记，下一轮再试。用户自己开了、或已提示过，就停表不再探。探测只看
/// IPC 端点在不在（`ffc_presence_discord_present`），不连接、不发任何东西。
final class DiscordPresenceOffer {
  DiscordPresenceOffer({
    required bool Function() discordPresent,
    required bool Function() enabled,
    required bool Function() offered,
    required Future<void> Function() markOffered,
    required bool Function() show,
    this.interval = const Duration(minutes: 2),
  }) : _discordPresent = discordPresent,
       _enabled = enabled,
       _offered = offered,
       _markOffered = markOffered,
       _show = show;

  final bool Function() _discordPresent;
  final bool Function() _enabled;
  final bool Function() _offered;
  final Future<void> Function() _markOffered;
  final bool Function() _show;

  /// 两次探测的间隔。
  final Duration interval;

  Timer? _timer;
  bool _done = false;

  /// 还在等着探（测试用）。
  @visibleForTesting
  bool get debugWatching => !_done && _timer != null;

  void start() {
    if (_done || _timer != null) return;
    if (_tick()) return;
    _timer = Timer.periodic(interval, (_) => _tick());
  }

  /// 探一次；本提示的使命结束（已开 / 已提示 / 刚弹出）时返回 true 并停表。
  bool _tick() {
    if (_done) return true;
    if (_enabled() || _offered()) return _finish();
    if (!_discordPresent()) return false;
    if (!_show()) return false;
    unawaited(_markOffered());
    return _finish();
  }

  bool _finish() {
    _done = true;
    _timer?.cancel();
    _timer = null;
    return true;
  }

  void dispose() => _finish();
}

/// 弹「检测到 Discord，可以开启」提示条，带「开启」按钮。messenger 还没挂上返回 false。
bool showDiscordPresenceOffer({
  required PreferencesRepository prefs,
  required GlobalKey<ScaffoldMessengerState> messenger,
}) {
  final ScaffoldMessengerState? state = messenger.currentState;
  if (state == null) return false;
  state.showSnackBar(
    FushiSnackBar(
      key: const ValueKey<String>('discord-presence-offer'),
      content: Text(discordPresenceOfferText),
      persist: true,
      action: SnackBarAction(
        label: discordPresenceOfferTurnOn,
        onPressed: () => unawaited(prefs.setDiscordPresenceEnabled(true)),
      ),
    ),
  );
  return true;
}

/// 按钮链接：自己的排行榜主页，以及当前作品在排行榜上的作品页（按书架身份
/// [LocalShelfKey] 反查上次同步落到的 workId）。书 / 漫画、单视频（电影）、galgame
/// 会上书架；剧集按合集上书架、这里只有单视频身份，反查不到时按钮退回刮削源条目页。
DiscordPresenceLinks discordPresenceLinksFor(
  LeaderboardService leaderboard,
  PresenceActivity activity,
) {
  final String? shelfKey = switch (activity.subject) {
    PresenceBookSubject(:final String bookKey) => LocalShelfKey.book(bookKey),
    PresenceVideoSubject(:final String bookUid) => LocalShelfKey.videoBook(
      bookUid,
    ),
    PresenceGameSubject(:final String gameId) => LocalShelfKey.game(gameId),
    _ => null,
  };
  return DiscordPresenceLinks(
    profile: leaderboard.publicProfileUrl,
    leaderboardWork: shelfKey == null
        ? null
        : leaderboard.publicWorkUrl(shelfKey),
  );
}

/// app 根在初始化完成后调用一次；返回的句柄在 app 退出时 [DiscordPresenceHandle.dispose]。
/// 非桌面端 / 本构建没配应用 ID 时返回 null（什么都不接）。[prefs] 由调用方从
/// `preferencesRepositoryProvider` 取来传入（不经 AppModel 直取域服务）。
DiscordPresenceHandle? startDiscordPresence(
  AppModel appModel, {
  required PreferencesRepository prefs,
  required LeaderboardService leaderboard,
}) {
  if (!isDesktopPlatform || !discordPresenceConfigured) return null;
  final PresenceHub hub = PresenceHub.instance;
  StudyClock.activitySink = hub.touchStudy;
  hub.setIdleTimeout(prefs.readingIdleTimeout);
  void syncIdle() => hub.setIdleTimeout(prefs.readingIdleTimeout);
  prefs.addListener(syncIdle);
  final DiscordPresenceSettingsSource settings = DiscordPresenceSettingsSource(
    prefs,
  );
  final FfcPresenceClient client = FfcPresenceClient();
  final DiscordPresenceOffer offer = DiscordPresenceOffer(
    discordPresent: client.discordPresent,
    enabled: () => prefs.discordPresenceEnabled,
    offered: () => prefs.discordPresenceOfferShown,
    markOffered: () => prefs.setDiscordPresenceOfferShown(true),
    show: () => showDiscordPresenceOffer(
      prefs: prefs,
      messenger: appModel.scaffoldMessengerKey,
    ),
  )..start();
  final DiscordPresenceController controller = DiscordPresenceController(
    hub: hub,
    transport: FfcDiscordPresenceTransport(client),
    settings: settings,
    strings: discordPresenceStrings,
    privacyChanges: presencePrivacyReloadTriggers(appModel.database),
    loadPrivacy: () => PresencePrivacyView.load(appModel.database),
    linksFor: (PresenceActivity activity) =>
        discordPresenceLinksFor(leaderboard, activity),
    linksChanged: leaderboard,
    platformSupported: isDesktopPlatform,
  )..start();
  return DiscordPresenceHandle._(() {
    offer.dispose();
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
