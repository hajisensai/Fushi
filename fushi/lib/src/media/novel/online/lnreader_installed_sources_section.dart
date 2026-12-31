import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/extension_management_tile.dart';
import 'package:fushi/src/media/novel/online/lnreader_manager.dart';
import 'package:fushi/src/media/novel/online/lnreader_source_browse_page.dart';
import 'package:fushi/src/media/novel/online/lnreader_web_login.dart';
import 'package:fushi/src/media/novel/online_book/lnreader_installed.dart';
import 'package:fushi/src/media/online/host/online_installed_sources_section.dart';
import 'package:fushi/src/media/online/installed_online_source_row.dart';
import 'package:fushi/src/media/online/online_source_error_text.dart';
import 'package:fushi/src/media/online/online_source_notice.dart';
import 'package:fushi/src/utils/components/fushi_flat_list.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// 小说在线源列表：书的「来源」页签正文，**返回 sliver**。
///
/// 列表机制（搜索 / 筛选 / 置顶分组 / 拖拽重排 / 空态 / 读失败态）全在共用的
/// [OnlineInstalledSourcesSection]；这里只剩 LNReader 自己的东西：一个插件就是
/// 一个源（`G == T`），行尾「⋯」菜单里的登录、「合并段内换行」与清插件存储。
/// LNReader 插件没有偏好面，所以行上没有来源设置。点行进该源浏览页。
class LnReaderInstalledSourcesSection extends StatelessWidget {
  const LnReaderInstalledSourcesSection({
    required this.manager,
    required this.onOpenSource,
    this.onBrowseExtensions,
    this.onSearchAll,
    super.key,
  });

  final LnReaderManager manager;
  final void Function(LnReaderInstalledPlugin plugin) onOpenSource;

  /// 空态上「浏览扩展」按钮的去向（切到 / 打开本域「扩展」）；null 不画按钮。
  final VoidCallback? onBrowseExtensions;

  /// 「搜全部来源」；null 不画。
  final VoidCallback? onSearchAll;

  static void _toastError(Object error, StackTrace stack, String tag) =>
      FushiToast.show(
        msg: describeOnlineSourceError(error, logTag: tag, stackTrace: stack),
        severity: ToastSeverity.error,
      );

  Future<void> _clearData(
    BuildContext context,
    LnReaderInstalledPlugin plugin,
  ) async {
    final bool confirmed = await showFushiConfirmDialog(
      context: context,
      title: t.mihon_source_clear_data,
      message: t.novel_source_clear_data_hint,
      icon: FushiIcons.deleteSweep,
      confirmLabel: t.dialog_clear,
      destructive: true,
      nearTrigger: true,
    );
    if (!confirmed) return;
    try {
      await manager.clearData(plugin);
    } on Object catch (error, stack) {
      _toastError(error, stack, 'LnReaderInstalledSources.clearData');
    }
  }

  /// 切换「合并段内换行」；提示只对之后取的章节生效（已取过的章节是落盘的正文）。
  Future<void> _toggleMergeLineBreaks(LnReaderInstalledPlugin plugin) async {
    final bool merge = !plugin.mergeLineBreaks;
    try {
      await manager.setMergeLineBreaks(plugin, merge);
    } on Object catch (error, stack) {
      _toastError(error, stack, 'LnReaderInstalledSources.mergeLineBreaks');
      return;
    }
    FushiToast.show(
      msg: merge
          ? t.novel_source_merge_line_breaks_on_hint
          : t.novel_source_merge_line_breaks_off_hint,
    );
  }

  Widget _buildRow(
    BuildContext context,
    LnReaderInstalledPlugin plugin,
    InstalledSourceRowSlot slot,
  ) {
    final List<FushiFlatMenuAction> actions = <FushiFlatMenuAction>[
      FushiFlatMenuAction(
        label: plugin.pinned ? t.mihon_source_unpin : t.mihon_source_pin,
        icon: plugin.pinned
            ? FushiIcons.filled(FushiIcons.pin)
            : FushiIcons.pin,
        onTap: () => unawaited(manager.setPinned(plugin, !plugin.pinned)),
      ),
      ...slot.moveActions,
      // 能在 app 里登录的源（有 jar、site 解析得出 host）才给「登录」，与漫画 /
      // 视频源列表同一位置。
      if (lnReaderLoginTarget(cloudflare: manager.cloudflare, site: plugin.site)
          case Uri _)
        FushiFlatMenuAction(
          label: t.mihon_source_login,
          icon: FushiIcons.login,
          onTap: () => unawaited(
            loginToLnReaderSource(context, manager: manager, plugin: plugin),
          ),
        ),
      // 源级开关「合并段内换行」（拍板台 zCkIxtnwcV，默认关）。
      FushiFlatMenuAction(
        key: ValueKey<String>('novel_source_merge_line_breaks_${plugin.id}'),
        label: plugin.mergeLineBreaks
            ? t.novel_source_merge_line_breaks_off
            : t.novel_source_merge_line_breaks,
        icon: plugin.mergeLineBreaks ? FushiIcons.check : FushiIcons.merge,
        onTap: () => unawaited(_toggleMergeLineBreaks(plugin)),
      ),
      FushiFlatMenuAction(
        label: t.mihon_source_clear_data,
        icon: FushiIcons.deleteSweep,
        destructive: true,
        onTap: () => unawaited(_clearData(context, plugin)),
      ),
    ];
    return InstalledOnlineSourceRow(
      index: slot.index,
      count: slot.count,
      rowKey: ValueKey<String>('novel_source_row_${plugin.id}'),
      title: plugin.name,
      enabled: plugin.enabled,
      onEnabledChanged: (bool value) =>
          unawaited(manager.setExtensionEnabled(plugin, value)),
      language: onlineSourceLanguageLabel(plugin.lang),
      detail: mangaSourceHostLabel(plugin.site),
      pinned: plugin.pinned,
      onOpen: () => onOpenSource(plugin),
      notice: onlineSourceNotice(
        context,
        attention: manager.attention[plugin.id],
        catalog: () => LnReaderSourceCatalog(manager: manager, plugin: plugin),
      ),
      menuKey: ValueKey<String>('novel_source_menu_${plugin.id}'),
      menuActions: actions,
    );
  }

  @override
  Widget build(BuildContext context) =>
      OnlineInstalledSourcesSection<
        LnReaderInstalledPlugin,
        LnReaderInstalledPlugin
      >(
        host: manager,
        onBrowseExtensions: onBrowseExtensions,
        onSearchAll: onSearchAll,
        spec:
            InstalledSourcesSpec<
              LnReaderInstalledPlugin,
              LnReaderInstalledPlugin
            >(
              keyPrefix: 'novel',
              // 列表只在就绪态上（[LnReaderState]）；加载中 / 读取失败由共用段按
              // isLocalReady / loadError 画骨架或错误态，不读这里。
              rows: () => switch (manager.state) {
                final LnReaderReady ready => ready.installed,
                LnReaderLoading() ||
                LnReaderLoadFailed() => const <LnReaderInstalledPlugin>[],
              },
              keyOf: (LnReaderInstalledPlugin plugin) => plugin.id,
              isPinned: (LnReaderInstalledPlugin plugin) => plugin.pinned,
              isEnabled: (LnReaderInstalledPlugin plugin) => plugin.enabled,
              languageOf: (LnReaderInstalledPlugin plugin) => plugin.lang,
              searchTermsOf: (LnReaderInstalledPlugin plugin) => <String>[
                plugin.name,
                plugin.lang,
                plugin.id,
              ],
              group: (List<LnReaderInstalledPlugin> plugins) => plugins,
              membersOf: (LnReaderInstalledPlugin plugin) =>
                  <LnReaderInstalledPlugin>[plugin],
              reorder: (List<LnReaderInstalledPlugin> ordered) =>
                  manager.reorder(<String>[
                    for (final LnReaderInstalledPlugin plugin in ordered)
                      plugin.id,
                  ]),
              rowBuilder: _buildRow,
              emptyIcon: FushiIcons.books,
              emptyLabel:
                  '${t.novel_online_sources_empty}\n${t.novel_online_sources_hint}',
            ),
      );
}
