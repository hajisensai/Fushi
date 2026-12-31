/// 插件音源管理（曲库「来源」页添加菜单 / 服务器曲库页进，docs/specs/2026-10-28-music-plugins.md）：从 `.fushiplug` 文件
/// 安装（先校验、展示清单 / 权限 / 网络域名 / 签名，用户确认后按确认时的摘要安装）、启停、卸载。
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:fushi_music/fushi_music.dart';
import 'package:fushi_music/music_plugin_host.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/components/fushi_skin.dart';

import 'package:fushi/src/media/drag_drop/drop_classification.dart'
    show kPluginPackageExtensions;
import 'package:fushi/src/media/drag_drop/plugin_package_drop_target.dart';
import 'package:fushi/src/media/import/real_path_directory_picker.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/media/privacy/media_lock_dialogs.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/media/import/apple/apple_import_rows.dart'
    show AppleImportSectionAction;
import 'package:fushi/src/pages/implementations/music/apple/apple_music_list_layout.dart';
import 'package:fushi/src/media/music/plugin/music_plugin_uninstall.dart';
import 'package:fushi/src/pages/implementations/music/music_plugin_labels.dart';
import 'package:fushi/src/pages/implementations/music/music_plugin_login_entry.dart';
import 'package:fushi/src/pages/implementations/music/music_track_actions.dart'
    show MusicItemMenu, MusicMenuAction, MusicMenuAnchor, showMusicActionMenu;
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiAppleMetrics;
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart'
    show FushiSwitch;
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// 权限 → 用户看得懂的名字。
String musicPluginPermissionLabel(String permission) => switch (permission) {
  'network' => t.music_plugins_perm_network,
  'storage' => t.music_plugins_perm_storage,
  'insecureHttp' => t.music_plugins_perm_insecure_http,
  _ => permission,
};

/// 选 `.fushiplug` 文件 → [installMusicPluginPackage]。插件音源设置页与歌词来源页
/// 的安装按钮共用。返回是否真的装上了。
Future<bool> pickAndInstallMusicPlugin(
  BuildContext context,
  LocalMusicPluginManager manager,
) async {
  final FilePickerResult? picked = await pickFilesByExtensions(
    context: context,
    allowedExtensions: kPluginPackageExtensions.toList(),
    withData: true,
  );
  final PlatformFile? file = picked?.files.firstOrNull;
  if (file == null) return false;
  final Uint8List bytes;
  try {
    bytes = file.bytes ?? await File(file.path!).readAsBytes();
  } on Object catch (e) {
    _showInstallFailed(e);
    return false;
  }
  if (!context.mounted) return false;
  return installMusicPluginPackage(context, manager, bytes);
}

/// 一个插件包的字节 → 校验并展示清单 / 权限 / 签名 → 用户确认后按确认时的摘要安装。
/// 安装按钮（[pickAndInstallMusicPlugin]）与拖放落点（[MusicPluginDropTarget]）共用
/// 这一条流程（BUG-4712：此前它焊死在文件选择器里，拖放没有入口可接）。返回是否真的
/// 装上了。装上后由 [LocalMusicPluginManager.changes] 通知各列表刷新。
Future<bool> installMusicPluginPackage(
  BuildContext context,
  LocalMusicPluginManager manager,
  Uint8List bytes,
) async {
  try {
    final MusicPluginPackageInfo info = await manager.inspect(bytes);
    final bool signerChanged = await manager.signerChanged(info);
    if (!context.mounted) return false;
    final bool ok = await showFushiConfirmDialog(
      context: context,
      title: t.music_plugins_install_title,
      icon: FushiIcons.browserExtension,
      confirmLabel: t.music_plugins_install_action,
      content: MusicPluginPackageDetails(
        info: info,
        signerChanged: signerChanged,
      ),
    );
    if (!ok) return false;
    await manager.install(bytes, info.digest);
    FushiToast.show(
      msg: t.music_plugins_installed(name: info.manifest.name),
      severity: ToastSeverity.success,
    );
    return true;
  } on Object catch (e) {
    _showInstallFailed(e);
    return false;
  }
}

void _showInstallFailed(Object error) => FushiToast.show(
  msg: t.music_plugins_install_failed(error: musicPluginErrorText(error)),
  severity: ToastSeverity.error,
);

/// 音乐 / 歌词插件的拖放落点：拖入 `.fushiplug` 走 [installMusicPluginPackage]。
/// 挂在插件音源管理页、音乐来源页、设置里的歌词来源页的页面体上（每条路由只挂一层，
/// 不嵌套——desktop_drop 是全局广播，嵌套会装两遍）。
class MusicPluginDropTarget extends StatelessWidget {
  const MusicPluginDropTarget({
    super.key,
    required this.manager,
    required this.child,
  });

  final LocalMusicPluginManager manager;
  final Widget child;

  @override
  Widget build(BuildContext context) => PluginPackageDropTarget(
    debugLabel: 'music-plugin',
    install: (BuildContext context, Uint8List bytes) =>
        installMusicPluginPackage(context, manager, bytes),
    child: child,
  );
}

class MusicPluginSettingsBody extends StatefulWidget {
  const MusicPluginSettingsBody({super.key, required this.appModel});

  final AppModel appModel;

  @override
  State<MusicPluginSettingsBody> createState() =>
      _MusicPluginSettingsBodyState();
}

class _MusicPluginSettingsBodyState extends State<MusicPluginSettingsBody>
    with StateResourceScope<MusicPluginSettingsBody> {
  LocalMusicPluginManager get _manager =>
      localMusicPluginManagerOf(widget.appModel.musicHost.musicPluginManager);
  late Future<List<InstalledMusicPlugin>> _plugins = _manager.listInstalled();
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    // 安装 / 卸载 / 启停一律经 [LocalMusicPluginManager.changes] 刷新：安装可能来自本页的
    // 按钮，也可能来自页面上的拖放落点（[MusicPluginDropTarget]），列表不该只认其一。
    ownSubscription(_manager.changes.listen((_) => _reload()));
  }

  void _reload() {
    if (!mounted) return;
    setState(() {
      _plugins = _manager.listInstalled();
    });
  }

  Future<void> _install() async {
    setState(() => _busy = true);
    try {
      await pickAndInstallMusicPlugin(context, _manager);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _uninstall(InstalledMusicPlugin p) async {
    final String name = p.info?.manifest.name ?? p.id;
    final bool ok = await showFushiConfirmDialog(
      context: context,
      title: t.music_plugins_uninstall,
      message: t.music_plugins_uninstall_confirm(name: name),
      destructive: true,
      nearTrigger: true,
    );
    if (!ok) return;
    await uninstallMusicPlugin(_manager, widget.appModel.prefsRepo, p.id);
    _reload();
  }

  Future<void> _toggle(InstalledMusicPlugin p, bool on) async {
    await _manager.setEnabled(p.id, on);
    _reload();
  }

  /// Cupertino：与曲库「歌单」「来源」同一套 Apple Music 资料库式列表——首行强调色
  /// 「从文件安装…」动作行，其后每个插件一行（与封面同尺寸的图标方块 + 名称 +
  /// 版本 / id / 作者 + 行尾 Apple 开关；点行 / Enter / 右键弹「权限 · 卸载」菜单），
  /// 需要登录的插件下挂一条账号子行（状态 + 登录 / 退出文字按钮），末尾一行说明。
  /// 状态与动作与 M3E 同一份（[_install] / [_toggle] / [_uninstall]）。
  Widget _buildApple(
    BuildContext context,
    AsyncSnapshot<List<InstalledMusicPlugin>> snap,
    List<InstalledMusicPlugin> plugins,
  ) {
    final bool loading = snap.connectionState != ConnectionState.done || _busy;
    return FushiEntranceScope(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          FushiStaggeredEntrance(
            index: 0,
            child: AppleMusicListActionRow(
              key: const ValueKey<String>('music_plugin_install'),
              icon: FushiIcons.importFile,
              title: '${t.music_plugins_install}…',
              separator: plugins.isNotEmpty,
              onTap: _busy ? null : () => unawaited(_install()),
            ),
          ),
          if (loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: FushiLinearProgressIndicator(),
            ),
          for (int i = 0; i < plugins.length; i++)
            FushiStaggeredEntrance(
              index: i + 1,
              child: _ApplePluginRow(
                key: ValueKey<String>('music-plugin-setting-${plugins[i].id}'),
                plugin: plugins[i],
                appModel: widget.appModel,
                manager: _manager,
                last: i == plugins.length - 1,
                onToggle: (bool v) => unawaited(_toggle(plugins[i], v)),
                onUninstall: () => unawaited(_uninstall(plugins[i])),
              ),
            ),
          AppleMusicListNote(
            plugins.isEmpty && !loading
                ? '${t.music_plugins_empty}\n${t.music_plugins_hint}'
                : t.music_plugins_hint,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return FutureBuilder<List<InstalledMusicPlugin>>(
      key: ObjectKey(_plugins),
      future: _plugins,
      builder:
          (
            BuildContext context,
            AsyncSnapshot<List<InstalledMusicPlugin>> snap,
          ) {
            final List<InstalledMusicPlugin> plugins =
                snap.data ?? const <InstalledMusicPlugin>[];
            return FushiSkinSwitch(
              apple: (BuildContext context) {
                return _buildApple(context, snap, plugins);
              },
              material: (BuildContext context) {
                return FushiEntranceScope(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: tokens.spacing.gap,
                    children: <Widget>[
                      Text(
                        t.music_plugins_hint,
                        style: context.fushiType.bodySmall,
                      ),
                      if (snap.connectionState != ConnectionState.done || _busy)
                        const FushiLinearProgressIndicator()
                      else if (plugins.isEmpty)
                        Text(
                          t.music_plugins_empty,
                          style: context.fushiType.bodyMedium,
                        ),
                      for (int i = 0; i < plugins.length; i++)
                        FushiStaggeredEntrance(
                          index: i,
                          child: _PluginTile(
                            key: ValueKey<String>(
                              'music-plugin-setting-${plugins[i].id}',
                            ),
                            plugin: plugins[i],
                            appModel: widget.appModel,
                            manager: _manager,
                            onToggle: (bool v) =>
                                unawaited(_toggle(plugins[i], v)),
                            onUninstall: () =>
                                unawaited(_uninstall(plugins[i])),
                          ),
                        ),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: FushiPressScale(
                          child: FushiFilledButton.icon(
                            key: const ValueKey<String>('music_plugin_install'),
                            onPressed: _busy
                                ? null
                                : () => unawaited(_install()),
                            icon: const FushiIcon(FushiIcons.importFile),
                            label: Text(t.music_plugins_install),
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            );
          },
    );
  }
}

/// 插件行的副行：版本 · id · 作者（纯歌词插件再标「歌词搜索」）；包坏了说「已损坏」。
/// M3E 与 Apple 行同一份。
String _pluginSubtitle(InstalledMusicPlugin plugin) {
  final MusicPluginManifest? m = plugin.info?.manifest;
  if (m == null) return t.music_plugins_broken;
  return <String>[
    t.music_plugins_version(version: m.version),
    m.id,
    if (m.author != null) m.author!,
    // 纯歌词插件（没有任何音乐来源能力）标一个小标签。
    if (m.providesLyricsSource && !m.providesMusicSource)
      t.music_plugins_cap_lyrics_search,
  ].join(' · ');
}

/// 已装插件的详情（能力 / 权限 / 域名 / 签名）。M3E「权限」按钮与 Apple 行菜单同用。
Future<void> _showPluginDetails(
  BuildContext context,
  InstalledMusicPlugin plugin,
) async {
  final MusicPluginPackageInfo? info = plugin.info;
  if (info == null) return;
  await showFushiConfirmDialog(
    context: context,
    title: info.manifest.name,
    icon: FushiIcons.browserExtension,
    cancelLabel: MaterialLocalizations.of(context).closeButtonLabel,
    confirmLabel: MaterialLocalizations.of(context).okButtonLabel,
    content: MusicPluginPackageDetails(info: info),
  );
}

String _lockAction(
  LocalMusicPluginManager manager,
  InstalledMusicPlugin plugin,
) => manager.isLocked(plugin.id)
    ? t.media_privacy_level_public
    : t.media_privacy_level_locked;

Future<void> _changePluginLock(
  BuildContext context,
  AppModel app,
  LocalMusicPluginManager manager,
  InstalledMusicPlugin plugin,
) async {
  final bool lock = !manager.isLocked(plugin.id);
  final bool confirmed = await showFushiConfirmDialog(
    context: context,
    title: plugin.info?.manifest.name ?? plugin.id,
    message: lock
        ? t.media_privacy_level_locked_hint
        : t.media_privacy_level_public_hint,
    confirmLabel: _lockAction(manager, plugin),
    destructive: !lock,
  );
  if (!confirmed || !context.mounted) return;
  if (!await ensureMusicPasscode(context, app.database) || !context.mounted) {
    return;
  }
  if (!MediaLockSession.instance.isUnlocked &&
      !await verifyMediaLockOwner(
        context,
        app.database,
        title: t.media_privacy_action,
      )) {
    return;
  }
  try {
    if (context.mounted) await manager.setLocked(plugin.id, lock);
  } on Object catch (error) {
    FushiToast.show(
      msg: t.media_privacy_save_failed(reason: musicPluginErrorText(error)),
    );
  }
}

/// 「允许 / 不再允许我的设备临时用」：上了锁的插件才有（拍板台 tDyEtCXue1）。
String _guestAction(
  LocalMusicPluginManager manager,
  InstalledMusicPlugin plugin,
) => manager.isGuestAllowed(plugin.id)
    ? t.music_plugins_guest_deny
    : t.music_plugins_guest_allow;

Future<void> _changePluginGuest(
  BuildContext context,
  LocalMusicPluginManager manager,
  InstalledMusicPlugin plugin,
) async {
  final bool allow = !manager.isGuestAllowed(plugin.id);
  if (allow) {
    final bool confirmed = await showFushiConfirmDialog(
      context: context,
      title: plugin.info?.manifest.name ?? plugin.id,
      message: t.music_plugins_guest_hint,
      confirmLabel: t.music_plugins_guest_allow,
    );
    if (!confirmed) return;
  }
  try {
    await manager.setGuestAllowed(plugin.id, allow);
  } on Object catch (error) {
    FushiToast.show(
      msg: t.media_privacy_save_failed(reason: musicPluginErrorText(error)),
    );
  }
}

/// Apple 版的一个已装插件：[AppleMusicListRow]（行尾 Apple 开关）+ 需要登录时的账号
/// 子行。点行 / Enter / 右键都弹同一份菜单（权限 · 卸载），菜单锚在行上。
class _ApplePluginRow extends StatelessWidget {
  const _ApplePluginRow({
    super.key,
    required this.plugin,
    required this.appModel,
    required this.manager,
    required this.last,
    required this.onToggle,
    required this.onUninstall,
  });

  final InstalledMusicPlugin plugin;
  final AppModel appModel;
  final LocalMusicPluginManager manager;
  final bool last;
  final ValueChanged<bool> onToggle;
  final VoidCallback onUninstall;

  MusicItemMenu _menu(BuildContext context) => MusicItemMenu(
    buttonKey: ValueKey<String>('music-plugin-menu-${plugin.id}'),
    open: (MusicMenuAnchor? anchor) => unawaited(
      showMusicActionMenu(
        context,
        anchor: anchor,
        errorText: musicPluginErrorText,
        actions: <MusicMenuAction>[
          if (plugin.info != null)
            MusicMenuAction(
              id: 'details',
              label: t.music_plugins_permissions,
              icon: FushiIcons.info,
              run: (BuildContext c) => _showPluginDetails(c, plugin),
            ),
          MusicMenuAction(
            id: 'privacy',
            label: _lockAction(manager, plugin),
            icon: FushiIcons.lock,
            run: (BuildContext c) =>
                _changePluginLock(c, appModel, manager, plugin),
          ),
          if (manager.isLocked(plugin.id))
            MusicMenuAction(
              id: 'guest',
              label: _guestAction(manager, plugin),
              icon: FushiIcons.devices,
              run: (BuildContext c) => _changePluginGuest(c, manager, plugin),
            ),
          MusicMenuAction(
            id: 'uninstall',
            label: t.music_plugins_uninstall,
            icon: FushiIcons.delete,
            run: (_) async => onUninstall(),
          ),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final MusicPluginManifest? m = plugin.info?.manifest;
    final bool account = plugin.usable && m!.can(MusicPluginCapability.login);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Builder(
          builder: (BuildContext rowContext) {
            final MusicItemMenu menu = _menu(rowContext);
            return menu.contextMenu(
              child: AppleMusicListRow(
                key: ValueKey<String>('music-plugin-row-${plugin.id}'),
                icon: plugin.info == null
                    ? FushiIcons.warning
                    : FushiIcons.browserExtension,
                title: m?.name ?? plugin.id,
                subtitle: _pluginSubtitle(plugin),
                separator: account || !last,
                onTap: () => menu.open(null),
                opensMenu: true,
                trailing: FushiSwitch(
                  key: ValueKey<String>('music-plugin-toggle-${plugin.id}'),
                  value: plugin.enabled && plugin.info != null,
                  onChanged: plugin.info == null ? null : onToggle,
                ),
              ),
            );
          },
        ),
        if (account)
          AppleMusicListSubRow(
            separator: !last,
            child: _PluginAccountRow(
              key: ValueKey<String>('music-plugin-account-${plugin.id}'),
              appModel: appModel,
              manifest: m,
            ),
          ),
      ],
    );
  }
}

class _PluginTile extends StatelessWidget {
  const _PluginTile({
    super.key,
    required this.plugin,
    required this.appModel,
    required this.manager,
    required this.onToggle,
    required this.onUninstall,
  });

  final InstalledMusicPlugin plugin;
  final AppModel appModel;
  final LocalMusicPluginManager manager;
  final ValueChanged<bool> onToggle;
  final VoidCallback onUninstall;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final MusicPluginManifest? m = plugin.info?.manifest;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        AdaptiveSettingsSwitchRow(
          icon: plugin.info == null
              ? FushiIcons.warning
              : FushiIcons.browserExtension,
          showIcon: true,
          title: m?.name ?? plugin.id,
          subtitle: _pluginSubtitle(plugin),
          value: plugin.enabled && plugin.info != null,
          onChanged: plugin.info == null ? null : onToggle,
        ),
        if (plugin.usable && m!.can(MusicPluginCapability.login))
          _PluginAccountRow(
            key: ValueKey<String>('music-plugin-account-${plugin.id}'),
            appModel: appModel,
            manifest: m,
          ),
        Padding(
          padding: EdgeInsets.only(left: tokens.spacing.gap),
          child: Wrap(
            spacing: tokens.spacing.gap,
            children: <Widget>[
              if (plugin.info != null)
                FushiPressScale(
                  child: FushiTextButton.icon(
                    onPressed: () =>
                        unawaited(_showPluginDetails(context, plugin)),
                    icon: const FushiIcon(FushiIcons.info),
                    label: Text(t.music_plugins_permissions),
                  ),
                ),
              FushiPressScale(
                child: FushiTextButton.icon(
                  key: ValueKey<String>('music-plugin-lock-${plugin.id}'),
                  onPressed: () => unawaited(
                    _changePluginLock(context, appModel, manager, plugin),
                  ),
                  icon: const FushiIcon(FushiIcons.lock),
                  label: Text(_lockAction(manager, plugin)),
                ),
              ),
              if (manager.isLocked(plugin.id))
                FushiPressScale(
                  child: FushiTextButton.icon(
                    key: ValueKey<String>('music-plugin-guest-${plugin.id}'),
                    onPressed: () =>
                        unawaited(_changePluginGuest(context, manager, plugin)),
                    icon: const FushiIcon(FushiIcons.devices),
                    label: Text(_guestAction(manager, plugin)),
                  ),
                ),
              FushiPressScale(
                child: FushiTextButton.icon(
                  key: ValueKey<String>('music-plugin-uninstall-${plugin.id}'),
                  onPressed: onUninstall,
                  icon: const FushiIcon(FushiIcons.delete),
                  label: Text(t.music_plugins_uninstall),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 插件包详情（安装确认 / 已装插件详情共用）：名称版本、说明、能力、权限、网络域名、签名。
class MusicPluginPackageDetails extends StatelessWidget {
  const MusicPluginPackageDetails({
    super.key,
    required this.info,
    this.signerChanged = false,
  });

  final MusicPluginPackageInfo info;

  /// 待装包与已装的同 id 插件换了签名者（安装会清掉旧插件的登录与数据）。
  final bool signerChanged;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final MusicPluginManifest m = info.manifest;
    final TextStyle label = context.fushiType.labelLarge;
    final TextStyle body = context.fushiType.bodyMedium;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: tokens.spacing.gap * 0.5,
      children: <Widget>[
        Text(
          <String>[
            m.name,
            t.music_plugins_version(version: m.version),
            if (m.author != null) m.author!,
          ].join(' · '),
          style: context.fushiType.titleMedium,
        ),
        Text(m.id, style: context.fushiType.bodySmall),
        if (m.description != null) Text(m.description!, style: body),
        SizedBox(height: tokens.spacing.gap * 0.5),
        Text(t.music_plugins_capabilities, style: label),
        Text(
          m.capabilities.map(musicPluginCapabilityLabel).join('、'),
          style: body,
        ),
        Text(t.music_plugins_permissions, style: label),
        Text(
          m.permissions.isEmpty
              ? '—'
              : m.permissions.map(musicPluginPermissionLabel).join('、'),
          style: body,
        ),
        if (m.networkDomains.isNotEmpty) ...<Widget>[
          Text(t.music_plugins_domains, style: label),
          Text(m.networkDomains.join('\n'), style: body),
        ],
        // 歌词插件装上即默认启用（mergeLyricsProviders）：这里是启用前最后一道告知——它会收到
        // 每首查歌词的曲目信息，并可发往上面列出的域名。
        if (m.providesLyricsSource)
          Row(
            key: const ValueKey<String>('music-plugin-lyrics-privacy'),
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: tokens.spacing.gap * 0.5,
            children: <Widget>[
              const FushiIcon(FushiIcons.info, size: 18),
              Expanded(
                child: Text(
                  t.music_plugins_lyrics_privacy,
                  style: context.fushiType.bodySmall,
                ),
              ),
            ],
          ),
        SizedBox(height: tokens.spacing.gap * 0.5),
        Row(
          spacing: tokens.spacing.gap * 0.5,
          children: <Widget>[
            // 「已验证」只给受信公钥；自签名只说明包没被改过，不说明发布者可信。
            FushiIcon(
              info.trustedSigner ? FushiIcons.verified : FushiIcons.warning,
              size: 18,
            ),
            Expanded(
              child: Text(switch (info.signer) {
                null => t.music_plugins_unsigned,
                final String key when info.trustedSigner =>
                  t.music_plugins_signed(key: _shortKey(key)),
                final String key => t.music_plugins_self_signed(
                  key: _shortKey(key),
                ),
              }, style: context.fushiType.bodySmall),
            ),
          ],
        ),
        if (signerChanged)
          Row(
            spacing: tokens.spacing.gap * 0.5,
            children: <Widget>[
              const FushiIcon(FushiIcons.warning, size: 18),
              Expanded(
                child: Text(
                  t.music_plugins_signer_changed,
                  style: context.fushiType.bodySmall,
                ),
              ),
            ],
          ),
      ],
    );
  }

  static String _shortKey(String key) =>
      key.length <= 16 ? key : '${key.substring(0, 16)}…';
}

/// 插件账号：登录状态 + 登录 / 退出。账号状态每次进页都向插件现查（插件自己判断凭据是否失效）。
class _PluginAccountRow extends StatefulWidget {
  const _PluginAccountRow({
    super.key,
    required this.appModel,
    required this.manifest,
  });

  final AppModel appModel;
  final MusicPluginManifest manifest;

  @override
  State<_PluginAccountRow> createState() => _PluginAccountRowState();
}

class _PluginAccountRowState extends State<_PluginAccountRow> {
  MusicPluginSource get _source =>
      widget.appModel.musicHost.musicPluginManager.source(widget.manifest.id);
  late Future<MusicPluginAccount> _account = _source.account();

  void _reload() => setState(() {
    _account = _source.account();
  });

  Future<void> _login() async {
    if (await openMusicPluginLogin(
      context,
      appModel: widget.appModel,
      manifest: widget.manifest,
    )) {
      _reload();
    }
  }

  Future<void> _logout() async {
    final bool ok = await showFushiConfirmDialog(
      context: context,
      title: t.music_plugin_account_logout,
      message: t.music_plugin_logout_confirm(name: widget.manifest.name),
      destructive: true,
    );
    if (!ok) return;
    try {
      await _source.logout();
      widget.appModel.musicHost.onMusicPluginAccountChanged(widget.manifest.id);
    } on MusicPluginException catch (e) {
      FushiToast.show(
        msg: musicPluginErrorText(e),
        severity: ToastSeverity.error,
      );
    }
    _reload();
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return FutureBuilder<MusicPluginAccount>(
      future: _account,
      builder: (BuildContext context, AsyncSnapshot<MusicPluginAccount> snap) {
        final MusicPluginAccount? a = snap.data;
        final String status = snap.hasError
            ? musicPluginErrorText(snap.error!)
            : a == null
            ? '…'
            : a.loggedIn
            ? <String>[
                t.music_plugin_account_signed_in(name: a.name ?? '—'),
                ?a.badge,
              ].join(' · ')
            : t.music_plugin_account_anonymous;
        final bool login = a != null && !a.loggedIn || snap.hasError;
        final bool logout = a != null && a.loggedIn;
        return FushiSkinSwitch(
          apple: (BuildContext context) {
            // Apple：账号子行——状态一行脚注字 + 行尾强调色文字按钮（登录 / 退出）。
            final FushiAppleMetrics metrics = FushiAppleMetrics.of(context);
            return ConstrainedBox(
              constraints: BoxConstraints(minHeight: metrics.rowMinHeight),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      status,
                      key: ValueKey<String>(
                        'music-plugin-account-status-${widget.manifest.id}',
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: metrics.footnoteStyle(context),
                    ),
                  ),
                  if (login)
                    AppleImportSectionAction(
                      key: ValueKey<String>(
                        'music-plugin-login-${widget.manifest.id}',
                      ),
                      label: t.music_plugin_account_login,
                      onTap: () => unawaited(_login()),
                    ),
                  if (logout)
                    AppleImportSectionAction(
                      key: ValueKey<String>(
                        'music-plugin-logout-${widget.manifest.id}',
                      ),
                      label: t.music_plugin_account_logout,
                      onTap: () => unawaited(_logout()),
                    ),
                  SizedBox(width: 6 * metrics.scale),
                ],
              ),
            );
          },
          material: (BuildContext context) {
            return Padding(
              padding: EdgeInsets.only(left: tokens.spacing.gap),
              child: Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: tokens.spacing.gap,
                runSpacing: tokens.spacing.gap * 0.5,
                children: <Widget>[
                  FushiIcon(FushiIcons.account, size: 18),
                  Text(
                    status,
                    key: ValueKey<String>(
                      'music-plugin-account-status-${widget.manifest.id}',
                    ),
                    style: context.fushiType.bodyMedium,
                  ),
                  if (login)
                    FushiPressScale(
                      child: FushiTextButton.icon(
                        key: ValueKey<String>(
                          'music-plugin-login-${widget.manifest.id}',
                        ),
                        onPressed: () => unawaited(_login()),
                        icon: const FushiIcon(FushiIcons.login),
                        label: Text(t.music_plugin_account_login),
                      ),
                    ),
                  if (logout)
                    FushiPressScale(
                      child: FushiTextButton.icon(
                        key: ValueKey<String>(
                          'music-plugin-logout-${widget.manifest.id}',
                        ),
                        onPressed: () => unawaited(_logout()),
                        icon: const FushiIcon(FushiIcons.logout),
                        label: Text(t.music_plugin_account_logout),
                      ),
                    ),
                ],
              ),
            );
          },
        );
      },
    );
  }
}
