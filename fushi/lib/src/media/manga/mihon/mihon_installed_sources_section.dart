import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/media/manga/mihon/mihon_extension_uninstall.dart';
import 'package:fushi/src/media/manga/mihon/mihon_manager.dart';
import 'package:fushi/src/media/manga/mihon/mihon_preferences_dialog.dart';
import 'package:fushi/src/media/manga/mihon/mihon_source_browse_page.dart';
import 'package:fushi/src/media/manga/mihon/mihon_source_group.dart';
import 'package:fushi/src/media/online/host/online_installed_sources_section.dart';
import 'package:fushi/src/media/online/installed_online_source_row.dart';
import 'package:fushi/src/media/online/online_source_error_text.dart';
import 'package:fushi/src/media/online/online_source_notice.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_flat_list.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/media/manga/mihon/mihon_web_login.dart';

export 'package:fushi/src/media/manga/mihon/mihon_source_group.dart';

/// 扩展提供的在线源列表：「浏览 › 在线源 › 已装来源」的正文，漫画与视频共用。
///
/// 一行一个源（[InstalledOnlineSourceRow]）：名称、语言 ·（源名与扩展名不同时）扩展名；
/// 要登录 / 要验证时说明换成那句话、按钮直接在行上；行尾来源设置、「⋯」菜单（登录——
/// 宿主持有 cookie 的运行时才有、置顶、上移 / 下移、清数据、卸载扩展）与启停开关。
/// 列表机制（搜索 / 筛选 / 置顶分组 / 拖拽重排 / 空态）在 [OnlineInstalledSourcesSection]。
///
/// `build` 返回的是 **sliver**，由外层 `CustomScrollView` 直接消费。
class MihonInstalledSourcesSection extends StatefulWidget {
  const MihonInstalledSourcesSection({
    required this.manager,
    super.key,
    this.builtins = const <BuiltinOnlineSource>[],
    this.onSearchAll,
    this.onOpenSource,
    this.emptyLabel,
    this.onBrowseExtensions,
  });

  final MihonManager manager;

  /// 不靠宿主的源（漫画：Mokuro 目录），排在「其他」最前。
  final List<BuiltinOnlineSource> builtins;

  /// 「搜全部来源」；null 不画。
  final VoidCallback? onSearchAll;

  /// 点行进该源的浏览页；为 null 时行不可点。小说 / 漫画 / 视频三域都传。
  final void Function(MangaOnlineSourceRow source)? onOpenSource;

  /// 一个扩展源都没有时的提示；为 null 不提示（有不靠宿主的行时列表不算空）。
  final String? emptyLabel;

  /// 空态上「浏览扩展」按钮的去向（切到 / 打开本域「扩展」）；null 不画按钮。
  /// 新用户第一眼落在「来源」上，只给一句「先装扩展」却不给路，找不到扩展在哪。
  final VoidCallback? onBrowseExtensions;

  @override
  State<MihonInstalledSourcesSection> createState() =>
      _MihonInstalledSourcesSectionState();
}

class _MihonInstalledSourcesSectionState
    extends State<MihonInstalledSourcesSection> {
  Future<void> _clearSourceData(MangaOnlineSourceRow source) async {
    final bool confirmed = await showFushiConfirmDialog(
      context: context,
      title: t.mihon_source_clear_data,
      message: t.mihon_source_clear_data_hint,
      icon: FushiIcons.deleteSweep,
      confirmLabel: t.dialog_clear,
      destructive: true,
      nearTrigger: true,
    );
    if (!confirmed) return;
    try {
      await widget.manager.clearSourceData(source);
    } on Object catch (error, stack) {
      if (mounted) {
        FushiToast.show(
          msg: describeOnlineSourceError(
            error,
            logTag: 'MihonInstalledSources',
            stackTrace: stack,
          ),
          severity: ToastSeverity.error,
        );
      }
    }
  }

  /// 该源所属的已安装扩展（按包名）；本地登记缺失时为 null（菜单不出「卸载扩展」）。
  MangaExtensionRow? _extensionOf(MangaOnlineSourceRow source) {
    for (final MangaExtensionRow extension in widget.manager.installed) {
      if (extension.packageName == source.extensionPackage) return extension;
    }
    return null;
  }

  /// 「卸载扩展」：在来源页确认完能不能放出内容后就地卸载，不必再跑去扩展页
  /// （用户反馈）。确认框列出会一起移除的源。
  Future<void> _uninstallExtension(MangaExtensionRow extension) =>
      confirmAndUninstallMihonExtension(
        context,
        manager: widget.manager,
        extension: extension,
      );

  /// 该源能不能在 app 里登录，以及登录页要打开哪个地址。
  ///
  /// 两个条件缺一不可：运行时是「宿主持有 cookie」那一类（桌面 sidecar；Android
  /// 由系统 `CookieManager` 拥有 cookie，不需要也不该走这条），以及该源报出了
  /// 可解析出 host 的 baseUrl（有些源的 baseUrl 是空串或相对地址）。
  Uri? _loginTargetFor(MangaOnlineSourceRow source) => mihonLoginTarget(
    runtime: widget.manager.runtime,
    baseUrl: source.baseUrl,
  );

  Future<void> _openWebLogin(MangaOnlineSourceRow source) async {
    final bool saved = await openMihonWebLogin(
      context,
      runtime: widget.manager.runtime,
      sourceName: source.name,
      baseUrl: source.baseUrl,
    );
    if (!mounted || !saved) return;
    FushiToast.show(msg: t.mihon_source_login_saved);
    // 登录态变了，源的章节归属会跟着变；让下一次进源重新取，而不是继续用锁着的
    // 那份缓存。
    setState(() {});
  }

  void _openPreferences(MangaOnlineSourceRow source) => unawaited(
    showMihonSourcePreferences(
      context,
      manager: widget.manager,
      source: source,
    ),
  );

  /// 「按下载量排序」（BUG-2481）：一次性按扩展下载量重写 sort_order。目录快照
  /// 还没刷出来时提示先刷新仓库，不偷偷按 null 排。
  Future<void> _sortSourcesByDownloads() async {
    try {
      final bool sorted = await widget.manager.sortSourcesByDownloads();
      if (!mounted) return;
      FushiToast.show(
        msg: sorted
            ? t.mihon_sources_sort_by_downloads_done
            : t.mihon_sources_sort_by_downloads_no_data,
        severity: sorted ? ToastSeverity.success : ToastSeverity.warning,
      );
    } on Object catch (error, stack) {
      if (mounted) {
        FushiToast.show(
          msg: describeOnlineSourceError(
            error,
            logTag: 'MihonInstalledSources',
            stackTrace: stack,
          ),
          severity: ToastSeverity.error,
        );
      }
    }
  }

  /// 组开关：把每个与目标不同的成员逐个写成 [value]。
  Future<void> _setGroupEnabled(MihonSourceGroup group, bool value) async {
    for (final MangaOnlineSourceRow source in group.members) {
      if (source.enabled == value) continue;
      await widget.manager.updateSourceSettings(source, enabled: value);
    }
  }

  /// 组置顶：所有成员同进同出，否则组会被拆到两段里。
  Future<void> _setGroupPinned(MihonSourceGroup group, bool value) async {
    for (final MangaOnlineSourceRow source in group.members) {
      if (source.pinned == value) continue;
      await widget.manager.updateSourceSettings(source, pinned: value);
    }
  }

  /// 多语言组先选语言：[candidates] 只有一个时直接返回它。
  Future<MangaOnlineSourceRow?> _pickLanguage(
    MihonSourceGroup group,
    List<MangaOnlineSourceRow> candidates,
  ) async {
    if (candidates.length == 1) return candidates.single;
    return showFushiChoiceDialog<MangaOnlineSourceRow>(
      context: context,
      title: group.lead.name,
      message: t.mihon_source_pick_language,
      icon: FushiIcons.language,
      options: <FushiChoiceOption<MangaOnlineSourceRow>>[
        for (final MangaOnlineSourceRow source in candidates)
          FushiChoiceOption<MangaOnlineSourceRow>(
            value: source,
            label: onlineSourceLanguageLabel(source.language),
          ),
      ],
    );
  }

  Future<void> _openGroup(MihonSourceGroup group) async {
    final void Function(MangaOnlineSourceRow source)? open =
        widget.onOpenSource;
    if (open == null) return;
    final MangaOnlineSourceRow? source = await _pickLanguage(
      group,
      group.openable,
    );
    if (source != null && mounted) open(source);
  }

  Future<void> _openGroupPreferences(MihonSourceGroup group) async {
    final MangaOnlineSourceRow? source = await _pickLanguage(
      group,
      group.members,
    );
    if (source != null && mounted) _openPreferences(source);
  }

  /// 「语言」：逐语言启停（多选，允许全关）。
  Future<void> _editGroupLanguages(MihonSourceGroup group) async {
    final Set<MangaOnlineSourceRow>? chosen =
        await showFushiMultiChoiceDialog<MangaOnlineSourceRow>(
          context: context,
          title: t.mihon_source_languages,
          message: group.lead.name,
          initial: <MangaOnlineSourceRow>{
            for (final MangaOnlineSourceRow source in group.members)
              if (source.enabled) source,
          },
          options: <FushiChoiceOption<MangaOnlineSourceRow>>[
            for (final MangaOnlineSourceRow source in group.members)
              FushiChoiceOption<MangaOnlineSourceRow>(
                value: source,
                label: onlineSourceLanguageLabel(source.language),
              ),
          ],
        );
    if (chosen == null) return;
    for (final MangaOnlineSourceRow source in group.members) {
      final bool want = chosen.contains(source);
      if (source.enabled == want) continue;
      await widget.manager.updateSourceSettings(source, enabled: want);
    }
  }

  Future<void> _clearGroupData(MihonSourceGroup group) async {
    if (!group.isMulti) return _clearSourceData(group.lead);
    final bool confirmed = await showFushiConfirmDialog(
      context: context,
      title: t.mihon_source_clear_data,
      message: t.mihon_source_clear_data_hint,
      icon: FushiIcons.deleteSweep,
      confirmLabel: t.dialog_clear,
      destructive: true,
      nearTrigger: true,
    );
    if (!confirmed) return;
    try {
      for (final MangaOnlineSourceRow source in group.members) {
        await widget.manager.clearSourceData(source);
      }
    } on Object catch (error, stack) {
      if (mounted) {
        FushiToast.show(
          msg: describeOnlineSourceError(
            error,
            logTag: 'MihonInstalledSources',
            stackTrace: stack,
          ),
          severity: ToastSeverity.error,
        );
      }
    }
  }

  /// 多语言组（[MihonSourceGroup.isMulti]）：语言是摘要、开关控整组、点行先选语言、来源
  /// 设置先选语言、菜单多一项「语言」逐语言启停；置顶 / 排序 / 清数据作用于整组。
  Widget _buildRow(
    BuildContext context,
    MihonSourceGroup group,
    InstalledSourceRowSlot slot,
  ) {
    final MangaOnlineSourceRow source = group.lead;
    final void Function(MangaOnlineSourceRow source)? open =
        widget.onOpenSource;
    final MangaExtensionRow? extension = _extensionOf(source);
    MangaOnlineSourceRow noticeSource = source;
    for (final MangaOnlineSourceRow member in group.members) {
      if (member.enabled &&
          widget.manager.attention[mihonSourceKey(member)] != null) {
        noticeSource = member;
        break;
      }
    }
    MangaOnlineSourceRow? loginSource;
    for (final MangaOnlineSourceRow member in group.members) {
      if (_loginTargetFor(member) != null) {
        loginSource = member;
        break;
      }
    }
    final List<FushiFlatMenuAction> actions = <FushiFlatMenuAction>[
      if (group.isMulti)
        FushiFlatMenuAction(
          key: ValueKey<String>(
            'mihon_source_languages_${source.extensionPackage}_'
            '${source.sourceId}',
          ),
          label: t.mihon_source_languages,
          icon: FushiIcons.language,
          onTap: () => unawaited(_editGroupLanguages(group)),
        ),
      if (loginSource case final MangaOnlineSourceRow login)
        FushiFlatMenuAction(
          key: ValueKey<String>('mihon_source_login_${login.sourceId}'),
          label: t.mihon_source_login,
          icon: FushiIcons.login,
          onTap: () => unawaited(_openWebLogin(login)),
        ),
      FushiFlatMenuAction(
        label: group.pinned ? t.mihon_source_unpin : t.mihon_source_pin,
        icon: group.pinned ? FushiIcons.filled(FushiIcons.pin) : FushiIcons.pin,
        onTap: () => unawaited(_setGroupPinned(group, !group.pinned)),
      ),
      ...slot.moveActions,
      FushiFlatMenuAction(
        label: t.mihon_source_clear_data,
        icon: FushiIcons.deleteSweep,
        destructive: true,
        onTap: () => unawaited(_clearGroupData(group)),
      ),
      if (extension != null)
        FushiFlatMenuAction(
          key: ValueKey<String>(
            'mihon_source_uninstall_${source.extensionPackage}_'
            '${source.sourceId}',
          ),
          label: t.mihon_source_uninstall_extension,
          icon: FushiIcons.delete,
          destructive: true,
          onTap: () => unawaited(_uninstallExtension(extension)),
        ),
    ];
    return InstalledOnlineSourceRow(
      index: slot.index,
      count: slot.count,
      rowKey: ValueKey<String>(
        'mihon_source_row_${source.extensionPackage}_${source.sourceId}',
      ),
      title: source.name,
      enabled: group.enabled,
      onEnabledChanged: (bool value) =>
          unawaited(_setGroupEnabled(group, value)),
      language: onlineSourceLanguageSummary(<String>[
        for (final MangaOnlineSourceRow member in group.members)
          member.language,
      ]),
      detail: mihonSourceExtensionLabel(
        sourceName: source.name,
        extensionName: extension?.name,
      ),
      pinned: group.pinned,
      onOpen: open == null
          ? null
          : group.isMulti
          ? () => unawaited(_openGroup(group))
          : () => open(source),
      notice: onlineSourceNotice(
        context,
        attention: widget.manager.attention[mihonSourceKey(noticeSource)],
        catalog: () => MihonSourceCatalog(
          manager: widget.manager,
          target: MihonInstalledTarget(noticeSource),
        ),
      ),
      settingsKey: ValueKey<String>(
        'mihon_source_settings_${source.extensionPackage}_${source.sourceId}',
      ),
      onSettings: group.isMulti
          ? () => unawaited(_openGroupPreferences(group))
          : () => _openPreferences(source),
      menuKey: ValueKey<String>(
        'mihon_source_menu_${source.extensionPackage}_${source.sourceId}',
      ),
      menuActions: actions,
    );
  }

  /// 列表机制（搜索 / 筛选 / 置顶分组 / 乐观拖拽重排 / 空态）全在共用的
  /// [OnlineInstalledSourcesSection]；这里只提供 Mihon 的合组、行与菜单。
  @override
  Widget build(BuildContext context) =>
      OnlineInstalledSourcesSection<MangaOnlineSourceRow, MihonSourceGroup>(
        host: widget.manager,
        builtins: widget.builtins,
        onSearchAll: widget.onSearchAll,
        action: InstalledSourcesAction(
          key: const ValueKey<String>('mihon_sources_sort_by_downloads'),
          label: t.mihon_sources_sort_by_downloads,
          icon: FushiIcons.sort,
          onTap: () => unawaited(_sortSourcesByDownloads()),
        ),
        onBrowseExtensions: widget.onBrowseExtensions,
        spec: InstalledSourcesSpec<MangaOnlineSourceRow, MihonSourceGroup>(
          keyPrefix: 'mihon',
          rows: () => widget.manager.sources,
          keyOf: mihonSourceKey,
          isPinned: (MangaOnlineSourceRow source) => source.pinned,
          isEnabled: (MangaOnlineSourceRow source) => source.enabled,
          languageOf: (MangaOnlineSourceRow source) => source.language,
          // 搜索按名称 / 语言 / 扩展名 / 扩展包名匹配。
          searchTermsOf: (MangaOnlineSourceRow source) => <String>[
            source.name,
            source.language,
            _extensionOf(source)?.name ?? '',
            source.extensionPackage,
          ],
          // 同扩展同名的语言版本合成一行。
          group: groupMihonSources,
          membersOf: (MihonSourceGroup group) => group.members,
          reorder: widget.manager.reorderSources,
          rowBuilder: _buildRow,
          emptyIcon: FushiIcons.browserExtension,
          emptyLabel: widget.emptyLabel,
        ),
      );
}
