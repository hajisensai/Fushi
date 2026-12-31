/// 设置 › 在线服务 › 媒体服务器 › 服务器曲库（音乐方案 §13 P5；与 Jellyfin / Plex /
/// Audiobookshelf 同一节，树在 `buildMusicServersDestination`）：Jellyfin 家族（凭据就是视频的媒体服务器
/// 配置，这里只列出、不另登录）与 OpenSubsonic（这里增删），每台一个「显示在曲库里」开关
/// （显式 opt-in 混排）。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fushi_engine/media/music/apple_music/apple_music_catalog_client.dart'
    show kAppleMusicStorefrontChoices;
import 'package:fushi_engine/media/music/server/music_server.dart';
import 'package:fushi_engine/media/music/server/subsonic_music_client.dart';
import 'package:fushi_engine/media/music/server/subsonic_server_config.dart';

import 'package:fushi/src/media/music/apple_music/apple_music_account.dart';
import 'package:fushi/src/media/music/apple_music/apple_music_bridge.dart';
import 'package:fushi/src/media/music/music_online_sources.dart';
import 'package:fushi/src/media/music/music_preferences.dart';
import 'package:fushi/src/media/music/server/interconnect_music_catalog.dart';
import 'package:fushi/src/media/music/server/music_servers.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_store.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';

/// 服务器曲库设置页的正文。
class MusicServerSettingsBody extends StatefulWidget {
  const MusicServerSettingsBody({
    super.key,
    required this.appModel,
    required this.prefs,
  });

  final AppModel appModel;

  /// 本代的偏好仓库：由设置宿主传入。
  final PreferencesStore prefs;

  @override
  State<MusicServerSettingsBody> createState() =>
      _MusicServerSettingsBodyState();
}

class _MusicServerSettingsBodyState extends State<MusicServerSettingsBody> {
  MusicPreferences get _musicPrefs => MusicPreferences(widget.prefs);

  late Future<List<MusicServerBrowser>> _servers = loadMusicServerBrowsers(
    widget.appModel,
  );

  // setState 的回调不能返回 Future：赋值表达式的值就是那个 Future，箭头写法会被
  // 框架判成「async 回调」直接抛断言（偏好写完、组件已卸载时也不再重建）。
  void _reload() {
    if (!mounted) return;
    setState(() {
      _servers = loadMusicServerBrowsers(widget.appModel);
    });
  }

  Future<void> _toggleMix(MusicServerBrowser server, bool on) async {
    if (server.kind == MusicServerKind.fushiHost) {
      // 已配对设备默认并进曲库，这里存的是关掉的那些。
      final Set<String> hidden = <String>{
        ..._musicPrefs.musicDeviceLibraryHidden,
      };
      if (on) {
        hidden.remove(server.serverId);
      } else {
        hidden.add(server.serverId);
      }
      await _musicPrefs.setMusicDeviceLibraryHidden(hidden);
      final InterconnectMusicCatalog? catalog =
          InterconnectMusicCatalog.instance;
      if (catalog != null) unawaited(catalog.refresh(force: on));
      if (mounted) setState(() {});
      return;
    }
    final Set<String> mix = <String>{..._musicPrefs.musicServerLibraryMix};
    if (on) {
      mix.add(server.serverId);
    } else {
      mix.remove(server.serverId);
    }
    await _musicPrefs.setMusicServerLibraryMix(mix);
    if (mounted) setState(() {});
  }

  Future<void> _remove(MusicServerBrowser server) async {
    final bool ok = await showFushiConfirmDialog(
      context: context,
      title: t.music_server_remove,
      message: t.music_server_remove_confirm(name: server.displayName),
      destructive: true,
      nearTrigger: true,
    );
    if (!ok) return;
    await _musicPrefs.setMusicSubsonicServers(<SubsonicServerConfig>[
      for (final SubsonicServerConfig c in _musicPrefs.musicSubsonicServers)
        if (c.serverId != server.serverId) c,
    ]);
    // 明确删除才清它在「来源」页的顺序与开关（停用不清）。
    await forgetMusicOnlineSource(widget.prefs, musicServerSourceKey(server));
    await _toggleMix(server, false);
    _reload();
  }

  Future<void> _setAppleMusicEnabled(bool on) async {
    await _musicPrefs.setMusicAppleMusicEnabled(on);
    _reload();
  }

  Future<void> _setAppleMusicStorefront(String storefront) async {
    await _musicPrefs.setMusicAppleMusicStorefront(storefront);
    _reload();
  }

  Future<void> _add() async {
    final SubsonicServerConfig? added =
        await showAppDialog<SubsonicServerConfig>(
          context: context,
          builder: (_) => const _AddSubsonicDialog(),
        );
    if (added == null) return;
    await _musicPrefs.setMusicSubsonicServers(<SubsonicServerConfig>[
      ..._musicPrefs.musicSubsonicServers,
      added,
    ]);
    FushiToast.show(
      msg: t.music_server_added(name: added.displayName),
      severity: ToastSeverity.success,
    );
    _reload();
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return FutureBuilder<List<MusicServerBrowser>>(
      future: _servers,
      builder:
          (BuildContext context, AsyncSnapshot<List<MusicServerBrowser>> snap) {
            // 混排开关只列能混排的（Apple Music 只有热门榜，不混；它的开关在下面单列）。
            final List<MusicServerBrowser> servers = <MusicServerBrowser>[
              for (final MusicServerBrowser s
                  in snap.data ?? const <MusicServerBrowser>[])
                if (musicServerSupportsLibraryMix(s.kind)) s,
            ];
            final bool appleMusicOn = _musicPrefs.musicAppleMusicEnabled;
            return FushiEntranceScope(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: tokens.spacing.gap,
                children: <Widget>[
                  Text(
                    t.music_servers_settings_hint,
                    style: context.fushiType.bodySmall,
                  ),
                  if (snap.connectionState != ConnectionState.done)
                    const FushiLinearProgressIndicator()
                  else if (servers.isEmpty)
                    Text(
                      t.music_servers_empty,
                      style: context.fushiType.bodyMedium,
                    ),
                  for (int i = 0; i < servers.length; i++)
                    FushiStaggeredEntrance(
                      index: i,
                      child: AdaptiveSettingsSwitchRow(
                        key: ValueKey<String>(
                          'music-server-setting-${servers[i].serverId}',
                        ),
                        icon: FushiIcons.server,
                        showIcon: true,
                        title: servers[i].displayName,
                        subtitle: switch (servers[i].kind) {
                          MusicServerKind.jellyfin =>
                            t.music_server_jellyfin_subtitle,
                          MusicServerKind.subsonic =>
                            t.music_server_subsonic_subtitle,
                          MusicServerKind.appleMusic =>
                            t.music_server_apple_music_subtitle,
                          MusicServerKind.youtube =>
                            t.music_server_youtube_subtitle,
                          MusicServerKind.fushiHost =>
                            t.music_server_fushi_host_library_hint,
                        },
                        value: musicServerShownInLibrary(
                          widget.prefs,
                          servers[i],
                        ),
                        onChanged: (bool v) =>
                            unawaited(_toggleMix(servers[i], v)),
                      ),
                    ),
                  for (final MusicServerBrowser s in servers)
                    if (s.kind == MusicServerKind.subsonic)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: FushiPressScale(
                          child: FushiTextButton.icon(
                            onPressed: () => unawaited(_remove(s)),
                            icon: const FushiIcon(FushiIcons.delete),
                            label: Text(
                              '${t.music_server_remove} · ${s.displayName}',
                            ),
                          ),
                        ),
                      ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: FushiPressScale(
                      child: FushiFilledButton.icon(
                        key: const ValueKey<String>(
                          'music_server_add_subsonic',
                        ),
                        onPressed: () => unawaited(_add()),
                        icon: const FushiIcon(FushiIcons.add),
                        label: Text(t.music_server_add_subsonic),
                      ),
                    ),
                  ),
                  AdaptiveSettingsSwitchRow(
                    key: const ValueKey<String>('music_apple_music_enabled'),
                    icon: FushiIcons.music,
                    showIcon: true,
                    title: t.music_apple_music_enable,
                    subtitle: t.music_apple_music_enable_hint,
                    value: appleMusicOn,
                    onChanged: (bool v) => unawaited(_setAppleMusicEnabled(v)),
                  ),
                  if (appleMusicOn)
                    _AppleMusicAccountRow(
                      appModel: widget.appModel,
                      onChanged: _reload,
                    ),
                  if (appleMusicOn)
                    _AppleMusicStorefrontRow(
                      appModel: widget.appModel,
                      musicPrefs: _musicPrefs,
                      onChanged: (String v) =>
                          unawaited(_setAppleMusicStorefront(v)),
                    ),
                ],
              ),
            );
          },
    );
  }
}

/// Apple Music storefront：没整曲时可选浏览哪个区；整曲时 catalog 强制按账号所在地区浏览
/// （`buildMusicServers`），这里只说明跟随账号、不给一个改了也不生效的选择器。账号状态以
/// [AppleMusicAccount] 为唯一来源。
class _AppleMusicStorefrontRow extends StatelessWidget {
  const _AppleMusicStorefrontRow({
    required this.appModel,
    required this.musicPrefs,
    required this.onChanged,
  });

  final AppModel appModel;
  final MusicPreferences musicPrefs;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: appModel.musicHost.appleMusicAccount,
    builder: (BuildContext context, Widget? _) {
      final AppleMusicAccount account = appModel.musicHost.appleMusicAccount;
      final String? accountStorefront = account.state.storefront;
      final bool followsAccount =
          account.canPlayFullTracks && accountStorefront != null;
      final String chosen = musicPrefs.musicAppleMusicStorefront;
      return AnimatedSwitcher(
        duration: fushiMotionDuration(context, FushiMotion.medium),
        child: followsAccount
            ? AdaptiveSettingsRow(
                key: const ValueKey<String>(
                  'music_apple_music_storefront_account',
                ),
                title: t.music_apple_music_storefront,
                subtitle: t.music_apple_music_storefront_follows_account(
                  storefront: accountStorefront.toUpperCase(),
                ),
              )
            : AdaptiveSettingsPickerRow<String>(
                key: const ValueKey<String>('music_apple_music_storefront'),
                title: t.music_apple_music_storefront,
                subtitle: t.music_apple_music_storefront_hint,
                options: <AdaptiveSettingsPickerOption<String>>[
                  for (final String sf in kAppleMusicStorefrontChoices)
                    AdaptiveSettingsPickerOption<String>(
                      value: sf,
                      label: sf.toUpperCase(),
                    ),
                ],
                selected: kAppleMusicStorefrontChoices.contains(chosen)
                    ? chosen
                    : kAppleMusicStorefrontChoices.first,
                onChanged: onChanged,
              ),
      );
    },
  );
}

/// Apple Music 账号：连接 / 断开 + 授权 / 订阅状态（MusicKit 方案 §4）。连接后整曲播放、
/// 按账号地区浏览并多出资料库来源；本平台没有 MusicKit 播放器（Linux、macOS 13）时只说明。
class _AppleMusicAccountRow extends StatefulWidget {
  const _AppleMusicAccountRow({
    required this.appModel,
    required this.onChanged,
  });

  final AppModel appModel;

  /// 连接状态变了（服务器清单要重载：catalog 切整曲、资料库出现 / 消失）。
  final VoidCallback onChanged;

  @override
  State<_AppleMusicAccountRow> createState() => _AppleMusicAccountRowState();
}

class _AppleMusicAccountRowState extends State<_AppleMusicAccountRow> {
  AppleMusicAccount get _account => widget.appModel.musicHost.appleMusicAccount;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    if (_account.connected) {
      _busy = true;
      unawaited(
        _account.refresh(force: true).whenComplete(() {
          if (mounted) setState(() => _busy = false);
        }),
      );
    }
  }

  Future<void> _connect() async {
    setState(() => _busy = true);
    try {
      final AppleMusicAccountState s = await _account.connect(context);
      if (s.isAuthorized) widget.onChanged();
    } on Object catch (e) {
      FushiToast.show(
        msg: t.music_apple_music_connect_failed(error: '$e'),
        severity: ToastSeverity.error,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 断开只管 Apple Music：桥停掉自己的播放并发出「已断开」，Apple Music 播放后端据此把正在放的
  /// Apple Music 曲目判失败；本地 / 其它来源正在放的音乐不受影响（不停整个引擎）。
  Future<void> _disconnect() async {
    setState(() => _busy = true);
    await _account.disconnect();
    widget.onChanged();
    if (mounted) setState(() => _busy = false);
  }

  String _status(AppleMusicAccount a) {
    if (!a.platformSupported) return t.music_apple_music_account_unsupported;
    if (!a.connected) return t.music_apple_music_account_disconnected;
    final AppleMusicAccountState s = a.state;
    switch (s.status) {
      case AppleMusicAuthStatus.denied:
      case AppleMusicAuthStatus.restricted:
        return t.music_apple_music_account_denied;
      case AppleMusicAuthStatus.notDetermined:
        return a.lastError != null
            ? t.music_apple_music_account_error(error: '${a.lastError}')
            : t.music_apple_music_account_disconnected;
      case AppleMusicAuthStatus.authorized:
        final String sf = (s.storefront ?? '').toUpperCase();
        if (!s.canPlayCatalogContent) {
          return t.music_apple_music_account_no_subscription;
        }
        return sf.isEmpty
            ? t.music_apple_music_account_connected
            : '${t.music_apple_music_account_connected} · $sf';
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _account,
    builder: (BuildContext context, Widget? _) {
      final AppleMusicAccount a = _account;
      final bool connected = a.platformSupported && a.connected;
      return AdaptiveSettingsRow(
        key: const ValueKey<String>('music_apple_music_account'),
        icon: FushiIcons.person,
        showIcon: true,
        title: t.music_apple_music_account_title,
        subtitle: _status(a),
        trailing: !a.platformSupported
            ? null
            : AnimatedSwitcher(
                duration: fushiMotionDuration(context, FushiMotion.short),
                child: _busy
                    ? const SizedBox.square(
                        key: ValueKey<String>('music_apple_music_busy'),
                        dimension: 24,
                        child: FushiCircularProgressIndicator(strokeWidth: 2.5),
                      )
                    : FushiPressScale(
                        key: ValueKey<bool>(connected),
                        child: connected
                            ? FushiTextButton(
                                key: const ValueKey<String>(
                                  'music_apple_music_disconnect',
                                ),
                                onPressed: () => unawaited(_disconnect()),
                                child: Text(t.music_apple_music_disconnect),
                              )
                            : FushiFilledButton(
                                key: const ValueKey<String>(
                                  'music_apple_music_connect',
                                ),
                                onPressed: () => unawaited(_connect()),
                                child: Text(t.music_apple_music_connect),
                              ),
                      ),
              ),
      );
    },
  );
}

/// 添加 OpenSubsonic 服务器：填完先测连接（`ping`），通了才保存。
class _AddSubsonicDialog extends StatefulWidget {
  const _AddSubsonicDialog();

  @override
  State<_AddSubsonicDialog> createState() => _AddSubsonicDialogState();
}

class _AddSubsonicDialogState extends State<_AddSubsonicDialog> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _url = TextEditingController();
  final TextEditingController _user = TextEditingController();
  final TextEditingController _password = TextEditingController();
  final TextEditingController _apiKey = TextEditingController();
  bool _allowHttp = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    for (final TextEditingController c in <TextEditingController>[
      _name,
      _url,
      _user,
      _password,
      _apiKey,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final SubsonicServerConfig config;
    try {
      String raw = _url.text.trim();
      if (!raw.contains('://')) raw = 'https://$raw';
      config = SubsonicServerConfig(
        id: DateTime.now().microsecondsSinceEpoch.toRadixString(36),
        name: _name.text.trim(),
        serverUrl: Uri.parse(raw),
        username: _user.text.trim(),
        password: _password.text.isEmpty ? null : _password.text,
        apiKey: _apiKey.text.trim().isEmpty ? null : _apiKey.text.trim(),
        allowInsecureHttp: _allowHttp,
      );
    } on Object catch (e) {
      setState(() {
        _busy = false;
        _error = t.music_server_invalid(error: '$e');
      });
      return;
    }
    final SubsonicMusicClient client = SubsonicMusicClient(config);
    try {
      await client.ping();
      if (mounted) Navigator.of(context).pop(config);
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = t.music_server_connect_failed(
            error: redactSubsonicCredentials('$e'),
          );
        });
      }
    } finally {
      client.close();
    }
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return FushiAlertDialog(
      title: Text(t.music_server_add_subsonic),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: tokens.spacing.gap,
        children: <Widget>[
          SettingsFieldGroup(
            bottomSpacing: 0,
            fields: <Widget>[
              FushiTextField(
                controller: _url,
                labelText: t.music_server_field_url,
                hintText: 'https://music.example.com',
                keyboardType: TextInputType.url,
                autofocus: true,
              ),
              FushiTextField(
                controller: _name,
                labelText: t.music_server_field_name,
              ),
              FushiTextField(
                controller: _user,
                labelText: t.music_server_field_user,
              ),
              FushiTextField(
                controller: _password,
                labelText: t.music_server_field_password,
                obscureText: true,
              ),
              FushiTextField(
                controller: _apiKey,
                labelText: t.music_server_field_api_key,
                helperText: t.music_server_field_api_key_hint,
                obscureText: true,
              ),
              AdaptiveSettingsSwitchRow(
                title: t.music_server_allow_http,
                subtitle: t.music_server_allow_http_hint,
                value: _allowHttp,
                onChanged: (bool v) => setState(() => _allowHttp = v),
              ),
            ],
          ),
          if (_busy) const FushiLinearProgressIndicator(),
          if (_error != null)
            Text(
              _error!,
              style: context.fushiType.bodySmall.copyWith(
                color: Theme.of(context).colorScheme.error,
              ),
            ),
        ],
      ),
      actions: <Widget>[
        FushiDialogAction(
          label: t.dialog_cancel,
          onPressed: () => Navigator.of(context).pop(),
        ),
        FushiDialogAction(
          label: t.music_server_test_and_save,
          kind: FushiDialogActionKind.primary,
          onPressed: _busy ? null : () => unawaited(_submit()),
        ),
      ],
    );
  }
}
