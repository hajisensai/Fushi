/// Settings › Media tracking › Tracking plugins (spec
/// `docs/specs/2026-11-10-tracking-plugins.md` §5): install from a file the
/// user trusts, enable / disable, remove, details and this device's sign-in.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/drag_drop/drop_classification.dart'
    show kPluginPackageExtensions;
import 'package:fushi/src/media/drag_drop/plugin_package_drop_target.dart';
import 'package:fushi/src/media/import/real_path_directory_picker.dart';
import 'package:fushi/src/media/tracking/bangumi_watched_dialog.dart';
import 'package:fushi/src/media/tracking/plugin/plugin_tracking_provider.dart';
import 'package:fushi/src/media/tracking/plugin/tracking_plugin_details.dart';
import 'package:fushi/src/media/tracking/plugin/tracking_plugin_labels.dart';
import 'package:fushi/src/media/tracking/plugin/tracking_plugin_login_dialog.dart';
import 'package:fushi/src/media/tracking/plugin/tracking_plugin_manager.dart';
import 'package:fushi/src/media/tracking/plugin/tracking_plugin_models.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_engine/media/tracking/media_tracking_service.dart';
import 'package:material_ui/material_ui.dart';

/// Picks a plugin package and returns its bytes; null when cancelled.
typedef TrackingPluginPackagePicker =
    Future<Uint8List?> Function(BuildContext context);

/// The file picker for `.fushiplug` / `.zip` packages.
Future<Uint8List?> pickTrackingPluginPackage(BuildContext context) async {
  final FilePickerResult? picked = await pickFilesByExtensions(
    context: context,
    allowedExtensions: kPluginPackageExtensions.toList(),
    withData: true,
  );
  final PlatformFile? file = picked?.files.firstOrNull;
  if (file == null) return null;
  return file.bytes ?? await File(file.path!).readAsBytes();
}

class TrackingPluginsSection extends StatefulWidget {
  const TrackingPluginsSection({
    required this.manager,
    required this.providers,
    required this.service,
    this.pickPackage = pickTrackingPluginPackage,
    this.openUrl,
    super.key,
  });

  final TrackingPluginManager manager;
  final PluginTrackingProviders providers;
  final MediaTrackingService service;
  final TrackingPluginPackagePicker pickPackage;

  /// "Open site" in the sign-in dialog; null = the external browser.
  final TrackingPluginUrlOpener? openUrl;

  @override
  State<TrackingPluginsSection> createState() => _TrackingPluginsSectionState();
}

class _TrackingPluginsSectionState extends State<TrackingPluginsSection> {
  TrackingPluginManager get _manager => widget.manager;

  /// The first [TrackingPluginManager.list] has not finished.
  bool _loading = true;

  /// An install, toggle or remove is running.
  bool _busy = false;

  /// Site ids the tracking service last saw rejected (unauthorized).
  Set<String> _rejectedSites = const <String>{};

  /// Plugin id -> why its account could not be read.
  final Map<String, Object> _accountErrors = <String, Object>{};

  @override
  void initState() {
    super.initState();
    _manager.changes.addListener(_changed);
    widget.service.statusRevision.addListener(_reloadStatuses);
    unawaited(_open());
  }

  @override
  void dispose() {
    _manager.changes.removeListener(_changed);
    widget.service.statusRevision.removeListener(_reloadStatuses);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _open() async {
    try {
      await _manager.list();
    } on Object catch (error, stack) {
      ErrorLogService.instance.log('TrackingPlugins.list', error, stack);
    }
    if (!mounted) return;
    setState(() => _loading = false);
    await Future.wait(<Future<void>>[
      for (final InstalledTrackingPlugin plugin in _manager.registered)
        _refreshAccount(plugin.id),
      _reloadStatuses(),
    ]);
  }

  /// Asks the plugin for its account (stored by the provider on this device).
  Future<void> _refreshAccount(String pluginId) async {
    final PluginTrackingProvider? provider = widget.providers.byPluginId(
      pluginId,
    );
    if (provider == null) return;
    if (_infoOf(pluginId)?.can(TrackingPluginCapability.account) != true) {
      return;
    }
    try {
      await provider.account();
      _accountErrors.remove(pluginId);
    } on Object catch (error) {
      _accountErrors[pluginId] = error;
    }
    if (mounted) setState(() {});
  }

  Future<void> _reloadStatuses() async {
    final List<MediaTrackingProviderStatus> statuses = await widget.service
        .loadProviderStatuses();
    if (!mounted) return;
    setState(() {
      _rejectedSites = <String>{
        for (final MediaTrackingProviderStatus status in statuses)
          if (status.unauthorized) status.providerId,
      };
    });
  }

  void _message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(FushiSnackBar(content: Text(text)));
  }

  Future<void> _install() async {
    final Uint8List? bytes = await widget.pickPackage(context);
    if (bytes == null || !mounted) return;
    await _installPackage(bytes);
  }

  /// Inspect, confirm, install: shared by the install button ([_install]) and
  /// files dropped on the section ([PluginPackageDropTarget], BUG-4712).
  Future<void> _installPackage(Uint8List bytes) async {
    if (!mounted) return;
    setState(() => _busy = true);
    try {
      final TrackingPluginInfo info = await _manager.inspect(bytes);
      final bool signerChanged = await _manager.signerChanged(info);
      final InstalledTrackingPlugin? previous = _manager.installed
          .where((InstalledTrackingPlugin p) => p.id == info.id)
          .firstOrNull;
      final bool update = previous != null;
      if (!mounted) return;
      // No spinner behind the (modal) confirmation.
      setState(() => _busy = false);
      final bool ok = await confirmTrackingPluginInstall(
        context,
        info: info,
        update: update,
        signerChanged: signerChanged,
        installedVersion: previous?.info?.version,
      );
      if (!ok || !mounted) return;
      setState(() => _busy = true);
      final TrackingPluginInfo installed = await _manager.install(
        bytes,
        info.digest,
      );
      _message(
        update
            ? t.media_tracking_plugins_updated_done(name: installed.name)
            : t.media_tracking_plugins_installed_done(name: installed.name),
      );
      unawaited(_refreshAccount(installed.id));
    } on TrackingPluginException catch (error) {
      _message(trackingPluginErrorText(error));
    } on Object catch (error, stack) {
      ErrorLogService.instance.log('TrackingPlugins.install', error, stack);
      _message(trackingPluginErrorText(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _run(Future<void> Function() action, String source) async {
    setState(() => _busy = true);
    try {
      await action();
    } on TrackingPluginException catch (error) {
      _message(trackingPluginErrorText(error));
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(source, error, stack);
      _message(trackingPluginErrorText(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setEnabled(InstalledTrackingPlugin plugin, bool on) async {
    await _run(() async {
      await _manager.setEnabled(plugin.id, on);
      if (on) unawaited(_refreshAccount(plugin.id));
    }, 'TrackingPlugins.setEnabled');
  }

  Future<void> _remove(InstalledTrackingPlugin plugin) async {
    final bool ok = await showFushiConfirmDialog(
      context: context,
      title: t.media_tracking_plugins_remove_title(name: _nameOf(plugin)),
      // Included with Fushi: the removal is remembered (no automatic
      // reinstall), and "Add back" appears in this section.
      message: _manager.isIncluded(plugin.id)
          ? t.media_tracking_plugins_remove_included_message
          : t.media_tracking_plugins_remove_message,
      confirmLabel: t.media_tracking_plugins_remove_action,
      cancelLabel: t.cancel,
      icon: FushiIcons.delete,
      destructive: true,
    );
    if (!ok || !mounted) return;
    await _run(() async {
      await _manager.uninstall(plugin.id);
      _accountErrors.remove(plugin.id);
    }, 'TrackingPlugins.uninstall');
  }

  /// Installs a removed plugin included with Fushi again.
  Future<void> _restore(TrackingPluginInfo info) async {
    await _run(() async {
      final TrackingPluginInfo installed = await _manager.restoreIncluded(
        info.id,
      );
      _message(t.media_tracking_plugins_installed_done(name: installed.name));
      unawaited(_refreshAccount(installed.id));
    }, 'TrackingPlugins.restoreIncluded');
  }

  /// A plugin included with Fushi that the user removed on this device.
  Widget _restoreRow(TrackingPluginInfo info) => AdaptiveSettingsRow(
    key: ValueKey<String>('tracking-plugin-removed-${info.id}'),
    icon: FushiIcons.browserExtension,
    showIcon: true,
    title: info.name,
    subtitle: t.media_tracking_plugins_removed_included_label,
    subtitleMaxLines: 3,
    trailing: FushiPressScale(
      child: FushiTextButton.icon(
        key: ValueKey<String>('tracking-plugin-restore-${info.id}'),
        onPressed: _busy ? null : () => unawaited(_restore(info)),
        icon: const FushiIcon(FushiIcons.add),
        label: Text(t.media_tracking_plugins_restore_action),
      ),
    ),
  );

  Future<void> _signIn(InstalledTrackingPlugin plugin) async {
    final PluginTrackingProvider? provider = widget.providers.byPluginId(
      plugin.id,
    );
    if (provider == null) return;
    final TrackingPluginAccount? account = await showTrackingPluginLoginDialog(
      context,
      provider: provider,
      manager: _manager,
      openUrl: widget.openUrl,
    );
    if (account == null || !mounted) return;
    _accountErrors.remove(plugin.id);
    _message(
      t.media_tracking_plugins_signed_in_done(
        name: account.name ?? _nameOf(plugin),
      ),
    );
    // Clears an earlier "rejected" state and sends what waited for the
    // sign-in at once (BUG-4610).
    unawaited(
      widget.service
          .resumeAfterSignIn(provider.id)
          .then<void>(
            (_) {},
            onError: (Object error, StackTrace stack) => ErrorLogService
                .instance
                .log('TrackingPlugins.syncAfterSignIn', error, stack),
          ),
    );
  }

  Future<void> _signOut(InstalledTrackingPlugin plugin) async {
    final PluginTrackingProvider? provider = widget.providers.byPluginId(
      plugin.id,
    );
    if (provider == null) return;
    final bool ok = await showFushiConfirmDialog(
      context: context,
      title: t.media_tracking_plugins_sign_out_title(name: _nameOf(plugin)),
      message: t.media_tracking_plugins_sign_out_message,
      confirmLabel: t.media_tracking_plugins_sign_out_action,
      cancelLabel: t.cancel,
      icon: FushiIcons.logout,
      destructive: true,
    );
    if (!ok || !mounted) return;
    await _run(provider.logout, 'TrackingPlugins.signOut');
  }

  static String _nameOf(InstalledTrackingPlugin plugin) =>
      plugin.info?.name ?? plugin.id;

  TrackingPluginInfo? _infoOf(String id) {
    for (final InstalledTrackingPlugin plugin in _manager.installed) {
      if (plugin.id == id) return plugin.info;
    }
    return null;
  }

  String _nameOfId(String id) {
    for (final InstalledTrackingPlugin plugin in _manager.installed) {
      if (plugin.id == id) return _nameOf(plugin);
    }
    return id;
  }

  /// The state part of a tile's subtitle.
  String _stateOf(InstalledTrackingPlugin plugin) {
    if (!plugin.valid) {
      return t.media_tracking_plugins_state_unusable(
        error: plugin.error ?? '—',
      );
    }
    if (!plugin.enabled) return t.media_tracking_plugins_state_disabled;
    if (plugin.reservedSite) return t.media_tracking_plugins_state_reserved;
    if (plugin.conflictsWith case final String owner) {
      return t.media_tracking_plugins_state_conflict(name: _nameOfId(owner));
    }
    // Nothing is sent before a sign-in (T1 F11 d: the bundled Bangumi said
    // "In use" while signed out).
    if (plugin.registered &&
        (plugin.info?.can(TrackingPluginCapability.login) ?? false) &&
        !_manager.accountOf(plugin.id).loggedIn) {
      return t.media_tracking_plugins_state_signed_out;
    }
    return t.media_tracking_plugins_state_active;
  }

  /// One card per plugin: name, facts and the on/off switch on top; a footer
  /// with this device's sign-in on the start side and the plugin's actions on
  /// the end side. One tile instead of three stacked rows (switch row, account
  /// row, an actions row that was empty but for buttons pushed to the edge).
  Widget _pluginCard(InstalledTrackingPlugin plugin) {
    final TrackingPluginInfo? info = plugin.info;
    final String id = plugin.id;
    final ValueChanged<bool>? onChanged = _busy
        ? null
        : (bool on) => unawaited(_setEnabled(plugin, on));
    return AdaptiveSettingsRow(
      key: ValueKey<String>('tracking-plugin-$id'),
      icon: plugin.valid ? FushiIcons.browserExtension : FushiIcons.warning,
      showIcon: true,
      title: _nameOf(plugin),
      subtitle: <String>[
        if (info != null)
          t.media_tracking_plugins_version_label(version: info.version),
        if (info?.site != null) info!.site!.siteHost,
        _stateOf(plugin),
        if (plugin.builtIn) t.media_tracking_plugins_built_in_label,
        if (plugin.included) t.media_tracking_plugins_included_label,
      ].join(' · '),
      subtitleMaxLines: 3,
      // The switch sits on the title line; the footer takes the full width.
      titleTrailing: Semantics(
        label: _nameOf(plugin),
        child: isGlassDesign(context) && !isCupertinoPlatform(context)
            ? glassSettingsSwitch(
                context: context,
                value: plugin.enabled,
                onChanged: onChanged,
              )
            : adaptiveSwitch(
                context: context,
                value: plugin.enabled,
                onChanged: onChanged,
              ),
      ),
      controlBelow: true,
      trailing: _pluginFooter(plugin),
    );
  }

  Widget _pluginFooter(InstalledTrackingPlugin plugin) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Widget? account = plugin.registered ? _accountStatus(plugin) : null;
    return SizedBox(
      width: double.infinity,
      child: Wrap(
        // Wide: sign-in state on the start side, actions on the end side.
        // Narrow: the actions wrap onto their own line.
        alignment: account == null
            ? WrapAlignment.end
            : WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: tokens.spacing.gap,
        runSpacing: tokens.spacing.gap / 2,
        children: <Widget>[
          ?account,
          Wrap(
            spacing: tokens.spacing.gap / 2,
            runSpacing: tokens.spacing.gap / 2,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: _actionsOf(plugin),
          ),
        ],
      ),
    );
  }

  Widget _accountStatus(InstalledTrackingPlugin plugin) {
    final String id = plugin.id;
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final TextTheme text = Theme.of(context).textTheme;
    final TrackingPluginAccount account = _manager.accountOf(id);
    final bool rejected = _rejectedSites.contains(plugin.info!.site!.siteId);
    final Object? error = _accountErrors[id];
    final String title = rejected
        ? t.media_tracking_plugins_account_rejected
        : account.loggedIn
        ? (account.name?.trim().isNotEmpty ?? false)
              ? t.media_tracking_plugins_account_signed_in(
                  name: account.name!.trim(),
                )
              : t.media_tracking_plugins_account_signed_in_no_name
        : t.media_tracking_plugins_account_signed_out;
    final Color tone = rejected
        ? scheme.error
        : account.loggedIn
        ? scheme.primary
        : scheme.onSurfaceVariant;
    return Row(
      key: ValueKey<String>('tracking-plugin-account-$id'),
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        FushiIcon(
          rejected ? FushiIcons.error : FushiIcons.account,
          size: 18,
          color: tone,
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: text.labelLarge?.copyWith(color: tone),
              ),
              if (error != null)
                Text(
                  trackingPluginErrorText(error),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodySmall?.copyWith(color: scheme.error),
                ),
            ],
          ),
        ),
      ],
    );
  }

  /// Details, watched list and remove, then the sign-in action last (the end
  /// edge, right after the sign-in state).
  List<Widget> _actionsOf(InstalledTrackingPlugin plugin) {
    final TrackingPluginInfo? info = plugin.info;
    final String id = plugin.id;
    final String? siteId = plugin.registered ? info?.site?.siteId : null;
    final bool loggedIn = _manager.accountOf(id).loggedIn;
    // The account's watched anime, for a signed-in site that lists entries
    // (`trackingList`): the bundled Bangumi plugin's former settings action.
    final bool canListWatched =
        siteId != null &&
        loggedIn &&
        widget.service.canListWatchedAnime(siteId);
    // A plugin without a sign-in capability only reports its account.
    final bool canSignIn =
        siteId != null && info!.can(TrackingPluginCapability.login);
    final bool signedIn = loggedIn && !_rejectedSites.contains(siteId);
    return <Widget>[
      if (info != null)
        FushiPressScale(
          child: FushiTextButton.icon(
            key: ValueKey<String>('tracking-plugin-details-$id'),
            onPressed: () => unawaited(
              showTrackingPluginDetails(
                context,
                info: info,
                builtIn: plugin.builtIn,
                included: plugin.included,
              ),
            ),
            icon: const FushiIcon(FushiIcons.info),
            label: Text(t.media_tracking_plugins_details_action),
          ),
        ),
      if (canListWatched)
        FushiPressScale(
          child: FushiTextButton.icon(
            key: ValueKey<String>('tracking-plugin-watched-$id'),
            onPressed: () => unawaited(
              showTrackingWatchedDialog(
                context,
                widget.service,
                providerId: siteId,
              ),
            ),
            icon: const FushiIcon(FushiIcons.visibility),
            label: Text(t.media_tracking_watched_show),
          ),
        ),
      // Built in: turned off with the switch, never removed.
      if (!plugin.builtIn)
        FushiPressScale(
          child: FushiTextButton.icon(
            key: ValueKey<String>('tracking-plugin-remove-$id'),
            onPressed: _busy ? null : () => unawaited(_remove(plugin)),
            icon: const FushiIcon(FushiIcons.delete),
            label: Text(t.media_tracking_plugins_remove_action),
          ),
        ),
      if (canSignIn)
        FushiPressScale(
          child: signedIn
              ? FushiTextButton.icon(
                  key: ValueKey<String>('tracking-plugin-sign-out-$id'),
                  onPressed: _busy ? null : () => unawaited(_signOut(plugin)),
                  icon: const FushiIcon(FushiIcons.logout),
                  label: Text(t.media_tracking_plugins_sign_out_action),
                )
              : FushiFilledButton.tonalIcon(
                  key: ValueKey<String>('tracking-plugin-sign-in-$id'),
                  onPressed: _busy ? null : () => unawaited(_signIn(plugin)),
                  icon: const FushiIcon(FushiIcons.login),
                  label: Text(t.media_tracking_plugins_sign_in_action),
                ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final List<InstalledTrackingPlugin> plugins = _manager.installed;
    final List<Widget> rows = <Widget>[
      if (_loading)
        const FushiLinearProgressIndicator()
      else if (plugins.isEmpty)
        AdaptiveSettingsRow(
          key: const ValueKey<String>('tracking-plugins-empty'),
          title: t.media_tracking_plugins_empty_label,
        ),
      for (final InstalledTrackingPlugin plugin in plugins) _pluginCard(plugin),
      if (!_loading)
        for (final TrackingPluginInfo info in _manager.removedIncluded)
          _restoreRow(info),
      // About installing a file, so it carries the install button, below
      // every installed plugin (T1 F11 a). One row: a separate row titled
      // "Install from file" only repeated its own button's label. The note
      // keeps the full width (beside the button it was cut off on a phone);
      // the button sits on the end side below it, like the plugin cards'
      // actions.
      AdaptiveSettingsRow(
        key: const ValueKey<String>('tracking-plugins-install-hint'),
        title: t.media_tracking_plugins_intro_hint,
        titleMaxLines: 8,
        icon: FushiIcons.info,
        showIcon: true,
        controlBelow: true,
        trailing: SizedBox(
          width: double.infinity,
          child: Align(
            alignment: AlignmentDirectional.centerEnd,
            child: _busy
                ? const SizedBox.square(
                    dimension: 22,
                    child: FushiCircularProgressIndicator(strokeWidth: 2),
                  )
                : FushiPressScale(
                    child: FushiFilledButton.tonalIcon(
                      key: const ValueKey<String>('tracking-plugins-install'),
                      onPressed: () => unawaited(_install()),
                      icon: const FushiIcon(FushiIcons.importFile),
                      label: Text(t.media_tracking_plugins_install_action),
                    ),
                  ),
          ),
        ),
      ),
    ];
    // Dropping a .fushiplug on the section installs it like the button does.
    return PluginPackageDropTarget(
      debugLabel: 'tracking-plugin',
      install: (BuildContext context, Uint8List bytes) =>
          _installPackage(bytes),
      child: FushiEntranceScope(
        child: AdaptiveSettingsSection(
          title: t.media_tracking_plugins_title,
          children: <Widget>[
            for (int i = 0; i < rows.length; i++)
              _EntranceRow(index: i, child: rows[i]),
          ],
        ),
      ),
    );
  }
}

/// A settings row entering with the list stagger. Reports the row's leading
/// icon so the Apple grouped separators keep their inset.
class _EntranceRow extends StatelessWidget implements SettingsRowIconProbe {
  const _EntranceRow({required this.index, required this.child});

  final int index;
  final Widget child;

  @override
  bool get settingsRowHasIcon => settingsRowHasLeadingIcon(child);

  @override
  Widget build(BuildContext context) =>
      FushiStaggeredEntrance(index: index, child: child);
}
