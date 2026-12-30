import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/extension_catalog_controls.dart';
import 'package:fushi/src/media/manga/extension_management_tile.dart';
import 'package:fushi/src/media/novel/online/lnreader_manager.dart';
import 'package:fushi/src/media/novel/online/lnreader_models.dart';
import 'package:fushi/src/media/novel/online_book/lnreader_installed.dart';
import 'package:fushi/src/media/online/host/online_extensions_section.dart';
import 'package:fushi/src/media/online/host/online_source_host.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/error_details_dialog.dart';

/// 小说插件（LNReader）的「仓库」段与「扩展」段正文，**返回 sliver**。
///
/// 仓库 / 目录 / 筛选 / 批量 / 读失败态全在共用的 [OnlineExtensionsSection]；这里
/// 只剩 LNReader 自己的插件卡：一个插件就是一个源、纯 JS 没有签名，单条安装就是
/// 下载落盘（[DirectInstallSourceHost.install]），没有预览 / 签名确认环节。
class LnReaderExtensionsSection extends StatelessWidget {
  const LnReaderExtensionsSection({
    required this.manager,
    required this.showStores,
    required this.showCatalog,
    this.onOpenStores,
    super.key,
  });

  final LnReaderManager manager;
  final bool showStores;
  final bool showCatalog;

  /// 插件目录按钮行上的「扩展仓库」入口（push 仓库管理页）；null 不显示。
  final VoidCallback? onOpenStores;

  Future<void> _install(BuildContext context, LnReaderRepoPlugin plugin) async {
    try {
      await manager.install(plugin);
    } on Object catch (error) {
      if (context.mounted) {
        await showErrorDetails(
          context,
          title: t.mihon_extension_error,
          error: error,
        );
      }
    }
  }

  Future<void> _uninstall(
    BuildContext context,
    LnReaderInstalledPlugin plugin,
  ) async {
    final bool confirmed = await showFushiConfirmDialog(
      context: context,
      title: t.mihon_extension_uninstall,
      message: plugin.name,
      icon: FushiIcons.delete,
      confirmLabel: t.mihon_extension_uninstall,
      destructive: true,
      nearTrigger: true,
    );
    if (!confirmed) return;
    try {
      await manager.uninstallExtension(plugin);
    } on Object catch (error) {
      if (context.mounted) {
        await showErrorDetails(
          context,
          title: t.mihon_extension_error,
          error: error,
        );
      }
    }
  }

  Widget _pluginTile(
    BuildContext context,
    ExtensionCatalogEntry<LnReaderRepoPlugin> entry,
    InstalledExtensionEntry<LnReaderInstalledPlugin>? installedEntry,
  ) {
    final LnReaderRepoPlugin plugin = entry.raw;
    final LnReaderInstalledPlugin? installed = installedEntry?.raw;
    final bool update = manager.hasUpdate(plugin);
    final bool busy = manager.isExtensionBusy(plugin.id);
    return MangaExtensionManagementTile(
      key: ValueKey<String>('novel_extension_${plugin.id}'),
      title: plugin.name,
      iconUrl: plugin.iconUrl,
      busy: busy,
      updateAvailable: update,
      subtitleMaxLines: 2,
      metaChips: <String>[
        plugin.lang,
        update && installed != null
            ? '${installed.version} → ${plugin.version}'
            : plugin.version,
        mangaSourceHostLabel(plugin.site),
      ],
      downloadsLabel: extensionDownloadCountLabel(plugin.downloadCount),
      enabled: installed?.enabled,
      onEnabledChanged: installed == null
          ? null
          : (bool value) =>
                unawaited(manager.setExtensionEnabled(installed, value)),
      secondaryLabel: installed != null && update
          ? t.mihon_extension_uninstall
          : null,
      secondaryStyle: ExtensionTileActionStyle.text,
      onSecondary: installed != null && update
          ? () => unawaited(_uninstall(context, installed))
          : null,
      primaryLabel: installed == null
          ? t.mihon_extension_install
          : update
          ? t.mihon_extension_update
          : t.mihon_extension_uninstall,
      // 一张卡至多一颗实心按钮：安装 / 更新 = filled，卸载 = 文字按钮（与漫画 /
      // 视频扩展卡同一口径）。
      primaryStyle: installed == null || update
          ? ExtensionTileActionStyle.filled
          : ExtensionTileActionStyle.text,
      onPrimary: busy
          ? null
          : installed == null || update
          ? () => unawaited(_install(context, plugin))
          : () => unawaited(_uninstall(context, installed)),
    );
  }

  /// 已装但仓库目录里已经没有的插件（仓库删了 / 下架了）：仍要能卸载。
  Widget _localTile(
    BuildContext context,
    InstalledExtensionEntry<LnReaderInstalledPlugin> entry,
  ) {
    final LnReaderInstalledPlugin plugin = entry.raw;
    return MangaExtensionManagementTile(
      key: ValueKey<String>('novel_extension_local_${plugin.id}'),
      title: plugin.name,
      iconUrl: plugin.iconUrl,
      metaChips: <String>[
        plugin.lang,
        plugin.version,
        mangaSourceHostLabel(plugin.site),
      ],
      enabled: plugin.enabled,
      onEnabledChanged: (bool value) =>
          unawaited(manager.setExtensionEnabled(plugin, value)),
      primaryLabel: t.mihon_extension_uninstall,
      primaryStyle: ExtensionTileActionStyle.text,
      onPrimary: () => unawaited(_uninstall(context, plugin)),
    );
  }

  @override
  Widget build(BuildContext context) =>
      OnlineExtensionsSection<LnReaderRepoPlugin, LnReaderInstalledPlugin>(
        host: manager,
        keyPrefix: 'novel',
        showStores: showStores,
        showCatalog: showCatalog,
        trustWarning: t.novel_store_add_warning,
        // 添加时把「插件是第三方脚本」的信任提示放在输入框上方。
        addStoreWarning: t.novel_store_add_warning,
        searchHint: t.novel_extensions_search_hint,
        storesEmptyIcon: FushiIcons.hub,
        storesEmptyMessage: t.novel_store_empty,
        onOpenStores: onOpenStores,
        catalogTile: _pluginTile,
        localOnlyTile: _localTile,
      );
}
