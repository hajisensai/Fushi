import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/extension_catalog_controls.dart';
import 'package:fushi/src/media/manga/extension_management_tile.dart';
import 'package:fushi/src/media/manga/extension_store_list.dart';
import 'package:fushi/src/media/media_search_text.dart';
import 'package:fushi/src/media/online/host/online_host_load_error_notice.dart';
import 'package:fushi/src/media/online/installed_online_source_row.dart'
    show onlineSourceLanguageLabel;
import 'package:fushi/src/media/online/host/online_source_host.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi_engine/utils/net/extension_store_url.dart';
import 'package:fushi/src/utils/misc/error_details_dialog.dart';

/// 扩展目录的可见条目：仓库 + 语言（小写精确）+ 最低下载量门槛 + 统一归一化
/// 搜索（只搜条目自身字段，见 [ExtensionCatalogEntry.searchTerms]）。顺序交给
/// [buildExtensionCatalogRows] 在组内按下载量排。纯函数，便于测试。
///
/// 列表渲染与批量安装**必须**共用这一份判据：批量安装的语义就是「把你现在看见
/// 的这些装上」。
List<ExtensionCatalogEntry<C>> visibleExtensionCatalog<C>(
  List<ExtensionCatalogEntry<C>> catalog, {
  required String language,
  required String query,
  int minDownloads = 0,
  String store = '*',
}) => filterByMediaSearch<ExtensionCatalogEntry<C>>(
  catalog
      .where(
        (ExtensionCatalogEntry<C> entry) =>
            (store == '*' || entry.storeUrl == store) &&
            (language == '*' || entry.languageKey == language) &&
            // 下载量筛选只对**有数据**的条目成立（见 passesExtensionMinDownloads）。
            passesExtensionMinDownloads(entry.downloadCount, minDownloads),
      )
      .toList(growable: false),
  query,
  (ExtensionCatalogEntry<C> entry) => entry.searchTerms,
);

/// 扩展目录按仓库分组压平后的一行：仓库表头或一个扩展（整表交给
/// [SliverList.builder] 懒建，BUG-1441）。
sealed class ExtensionCatalogListRow<C> {
  const ExtensionCatalogListRow();
}

class ExtensionCatalogHeaderRow<C> extends ExtensionCatalogListRow<C> {
  const ExtensionCatalogHeaderRow({
    required this.indexUrl,
    required this.label,
    required this.count,
    required this.expanded,
  });

  final String indexUrl;
  final String label;
  final int count;
  final bool expanded;
}

class ExtensionCatalogEntryRow<C> extends ExtensionCatalogListRow<C> {
  const ExtensionCatalogEntryRow(this.entry);

  final ExtensionCatalogEntry<C> entry;
}

/// 把 [entries]（已按 [visibleExtensionCatalog] 筛选）按仓库分组：先按 [stores]
/// 的顺序发（顺序是用户排的），再兜底发仓库表里已经没有的孤儿分组（仓库刚被删，
/// 条目不能凭空消失）；收起的仓库只贡献一行表头。组内按公开下载量降序
/// （[sortExtensionsByDownloads]，没有数据的排最后、同档按名字）——下载量来自各
/// 仓库自己的 release 页，跨仓库横比没有意义。
///
/// **不要**改回「每个仓库一个 Column / ExpansionTile」：1900+ 扩展塞进 Column 会
/// 一次性构建全部子树（BUG-1441）。纯函数，便于测试。
List<ExtensionCatalogListRow<C>> buildExtensionCatalogRows<C>({
  required List<ExtensionStoreEntry> stores,
  required List<ExtensionCatalogEntry<C>> entries,
  required bool Function(String indexUrl, int count) expanded,
}) {
  final Map<String, List<ExtensionCatalogEntry<C>>> byStore =
      <String, List<ExtensionCatalogEntry<C>>>{};
  for (final ExtensionCatalogEntry<C> entry in entries) {
    byStore
        .putIfAbsent(entry.storeUrl, () => <ExtensionCatalogEntry<C>>[])
        .add(entry);
  }
  final List<ExtensionCatalogListRow<C>> rows = <ExtensionCatalogListRow<C>>[];
  void emit(String indexUrl, String label) {
    final List<ExtensionCatalogEntry<C>>? group = byStore.remove(indexUrl);
    if (group == null || group.isEmpty) return;
    final bool isExpanded = expanded(indexUrl, group.length);
    rows.add(
      ExtensionCatalogHeaderRow<C>(
        indexUrl: indexUrl,
        label: label,
        count: group.length,
        expanded: isExpanded,
      ),
    );
    if (!isExpanded) return;
    for (final ExtensionCatalogEntry<C> entry
        in sortExtensionsByDownloads<ExtensionCatalogEntry<C>>(
          group,
          downloads: (ExtensionCatalogEntry<C> e) => e.downloadCount,
          name: (ExtensionCatalogEntry<C> e) => e.name,
        )) {
      rows.add(ExtensionCatalogEntryRow<C>(entry));
    }
  }

  for (final ExtensionStoreEntry store in stores) {
    emit(store.indexUrl, store.name.isEmpty ? store.indexUrl : store.name);
  }
  for (final String orphan in byStore.keys.toList(growable: false)) {
    emit(orphan, orphan);
  }
  return rows;
}

void _showHostError(BuildContext context, Object error) => unawaited(
  showErrorDetails(context, title: t.mihon_extension_error, error: error),
);

/// 明文 http 仓库：两种宿主都要用户在确认框里显式同意（判据
/// [isInsecureExtensionStoreUrl]，与宿主校验同一次归一化）。返回 false = 不是
/// 明文地址，true = 用户同意，null = 用户拒绝。
Future<bool?> _approveInsecureStore(
  BuildContext context,
  String url, {
  required String trustWarning,
}) async {
  if (!isInsecureExtensionStoreUrl(url)) return false;
  final bool approved = await showFushiConfirmDialog(
    context: context,
    title: t.mihon_store_add,
    message: '$trustWarning\n\n$url',
    icon: FushiIcons.warning,
    confirmLabel: t.dialog_ok,
    destructive: true,
  );
  return approved ? true : null;
}

/// 「添加仓库」：地址输入框 → 明文 http 确认 → [OnlineSourceHost.addStore]，失败
/// 弹错误详情。扩展目录内的按钮与独立扩展页页头共用这一条。
Future<void> promptAddExtensionStore(
  BuildContext context,
  OnlineSourceHost<Object?, Object?> host, {
  required String keyPrefix,
  required String trustWarning,
  String? addStoreWarning,
}) async {
  final String? url = await showExtensionStoreUrlDialog(
    context: context,
    title: t.mihon_store_add,
    confirmLabel: t.mihon_store_add,
    warning: addStoreWarning,
    fieldKey: ValueKey<String>('${keyPrefix}_store_url_field'),
  );
  if (!context.mounted || url == null || url.trim().isEmpty) return;
  final bool? allowInsecure = await _approveInsecureStore(
    context,
    url,
    trustWarning: trustWarning,
  );
  if (allowInsecure == null || !context.mounted) return;
  try {
    await host.addStore(url, allowInsecure: allowInsecure);
  } on Object catch (error) {
    if (context.mounted) _showHostError(context, error);
  }
}

/// 在线源扩展的「仓库」与「扩展目录」两节（漫画 / 视频 / 小说共用），**返回
/// sliver**，由外层 `CustomScrollView` 消费。
///
/// 仓库增改删（明文 http 统一要确认）、仓库卡状态、目录筛选（仓库 / 语言 / 搜索 /
/// 最低下载量）、按仓库分组折叠、批量安装 / 一键更新、只在本机的已装扩展、读失败
/// 态全在这里只写一份；宿主专属的只剩目录条目卡（[catalogTile]：Mihon 的源列表 /
/// 预览 / 签名确认，LNReader 的插件卡）、本机条目卡（[localOnlyTile]）和额外目录
/// 动作（[catalogActions]：Mihon 的导入 APK）。
///
/// [showStores] / [showCatalog] 决定渲染哪几节；两节同在且 [storeToolbar] 为 true
/// 时顶部一行刷新 + 添加仓库（独立页把它们放在页头，传 false）。
///
/// 与设计系统无关：只组合已分 M3E / Cupertino 两套的公共组件，进场动效走
/// [FushiEntranceScope]。
class OnlineExtensionsSection<C, I> extends StatefulWidget {
  const OnlineExtensionsSection({
    required this.host,
    required this.keyPrefix,
    required this.showStores,
    required this.showCatalog,
    required this.trustWarning,
    required this.searchHint,
    required this.storesEmptyIcon,
    required this.storesEmptyMessage,
    required this.catalogTile,
    required this.localOnlyTile,
    super.key,
    this.addStoreWarning,
    this.onOpenStores,
    this.catalogActions = const <ExtensionCatalogAction>[],
    this.storesEmptyActions = const <Widget>[],
    this.storeToolbar = true,
    this.fillEmpty = false,
  });

  final OnlineSourceHost<C, I> host;

  /// 键前缀（`mihon` / `novel`）：仓库卡、筛选、动作按钮的 key 都由它派生。
  final String keyPrefix;
  final bool showStores;
  final bool showCatalog;

  /// 仓库页顶部的信任提示。
  final String trustWarning;

  /// 「添加仓库」输入框上方的提示；null 不显示。
  final String? addStoreWarning;
  final String searchHint;
  final IconData storesEmptyIcon;
  final String storesEmptyMessage;

  /// 目录里一个可装扩展的卡片。
  final Widget Function(
    BuildContext context,
    ExtensionCatalogEntry<C> entry,
    InstalledExtensionEntry<I>? installed,
  )
  catalogTile;

  /// 已装但目录里已经没有的扩展（仓库删了 / 下架了 / 本地导入）：仍要能启停、
  /// 卸载。
  final Widget Function(
    BuildContext context,
    InstalledExtensionEntry<I> installed,
  )
  localOnlyTile;

  /// 目录按钮行上的「扩展仓库」入口（push 仓库管理页）；null 不显示。页头那颗
  /// 同动作的图标没有字，新用户认不出来。
  final VoidCallback? onOpenStores;

  /// 接在「扩展仓库」后面的宿主专属目录动作。
  final List<ExtensionCatalogAction> catalogActions;

  /// 没有仓库时空态上「添加仓库」之外的出口。
  final List<Widget> storesEmptyActions;
  final bool storeToolbar;

  /// 独立页：空态撑满视口垂直居中；内嵌时它只是页面中的一节，撑满会把下面的
  /// 节顶出屏幕。
  final bool fillEmpty;

  @override
  State<OnlineExtensionsSection<C, I>> createState() =>
      _OnlineExtensionsSectionState<C, I>();
}

class _OnlineExtensionsSectionState<C, I>
    extends State<OnlineExtensionsSection<C, I>>
    with StateResourceScope<OnlineExtensionsSection<C, I>> {
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  String _language = '*';

  /// 仓库筛选（indexUrl；`'*'` = 全部仓库）。
  String _store = '*';

  /// 用户手动点过的仓库分组展开态（indexUrl → 展开）；没点过的按条数自适应。
  final Map<String, bool> _storeExpansionOverrides = <String, bool>{};

  /// 「最低下载量」筛选的当前档位（0 = 不筛）。
  int _minDownloads = 0;

  /// 批量安装 / 一键更新进行中：按钮置灰，防止连点重复排队。
  bool _bulkRunning = false;

  OnlineSourceHost<C, I> get _host => widget.host;
  String get _prefix => widget.keyPrefix;

  @override
  void initState() {
    super.initState();
    listenTo(_host, _changed, slot: #host);
    unawaited(_ensureLocalReady());
  }

  /// 只等本地状态（与已装源列表同一入口）；首轮仓库刷新由宿主的持有者
  /// （`AppModel` 建宿主时）发起，这里在构建期不触发网络与同步通知。失败已由
  /// 宿主自己记下（loadError / 错误日志），页面只需重建。
  Future<void> _ensureLocalReady() async {
    try {
      await _host.ensureLocalReady();
    } on Object {
      // 见方法注释。
    }
  }

  @override
  void didUpdateWidget(covariant OnlineExtensionsSection<C, I> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.host, widget.host)) return;
    listenTo(widget.host, _changed, slot: #host);
    unawaited(_ensureLocalReady());
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _showError(Object error) {
    if (mounted) _showHostError(context, error);
  }

  // ── 仓库 ────────────────────────────────────────────────────────────────

  Future<void> _addStore() => promptAddExtensionStore(
    context,
    _host,
    keyPrefix: _prefix,
    trustWarning: widget.trustWarning,
    addStoreWarning: widget.addStoreWarning,
  );

  /// 改仓库地址（BUG-1806）。输入框预填当前地址——改地址的典型场景是「同一个
  /// 仓库换了路径」，从零重打一遍长 URL 没有道理。
  Future<void> _editStore(ExtensionStoreEntry store) async {
    final String? url = await showExtensionStoreUrlDialog(
      context: context,
      title: t.mihon_store_edit,
      confirmLabel: t.mihon_store_edit,
      initial: store.indexUrl,
      fieldKey: ValueKey<String>('${_prefix}_store_url_field'),
    );
    if (!mounted ||
        url == null ||
        url.trim().isEmpty ||
        url.trim() == store.indexUrl) {
      return;
    }
    final bool? allowInsecure = await _approveInsecureStore(
      context,
      url,
      trustWarning: widget.trustWarning,
    );
    if (allowInsecure == null || !mounted) return;
    try {
      await _host.editStore(store.indexUrl, url, allowInsecure: allowInsecure);
    } on Object catch (error) {
      _showError(error);
    }
  }

  /// 删仓库也要确认（BUG-1716）：删掉仓库会让它提供的整页可装扩展从列表消失，
  /// 误触成本远高于一次确认。
  Future<void> _removeStore(ExtensionStoreEntry store) async {
    final bool confirmed = await showFushiConfirmDialog(
      context: context,
      title: t.mihon_store_remove,
      message: '${store.name}\n${store.indexUrl}',
      icon: FushiIcons.delete,
      confirmLabel: t.dialog_delete,
      destructive: true,
      nearTrigger: true,
    );
    if (!confirmed) return;
    try {
      await _host.removeStore(store.indexUrl);
    } on Object catch (error) {
      _showError(error);
    }
  }

  void _refresh() => unawaited(_refreshStores());

  Future<void> _refreshStores() async {
    try {
      await _host.refreshStores();
    } on Object catch (error) {
      _showError(error);
    }
  }

  // ── 目录筛选 ────────────────────────────────────────────────────────────

  /// 实际生效的仓库筛选：选中的仓库被删掉 / 目录里已没有它的扩展时退回「全部
  /// 仓库」——与 chip 行的选中态同一判据（chip 只列有扩展的仓库），不会让目录被
  /// 一个看不见的筛选条件筛成空表。
  String _effectiveStore() =>
      _store != '*' &&
          _host.extensionStores.any(
            (ExtensionStoreEntry store) => store.indexUrl == _store,
          ) &&
          _host.extensionCatalog.any(
            (ExtensionCatalogEntry<C> entry) => entry.storeUrl == _store,
          )
      ? _store
      : '*';

  List<ExtensionCatalogEntry<C>> _filteredCatalog() =>
      visibleExtensionCatalog<C>(
        _host.extensionCatalog,
        language: _language,
        query: _searchQuery,
        minDownloads: _minDownloads,
        store: _effectiveStore(),
      );

  /// 某个仓库当前是否展开：搜索态一律展开（结果躲在收起的分组里等于搜索失效）；
  /// 用户点过表头就听用户的；否则按条数自适应。
  bool _storeExpanded(String indexUrl, int count) {
    if (_searchQuery.trim().isNotEmpty) return true;
    return _storeExpansionOverrides[indexUrl] ??
        count <= kExtensionStoreAutoCollapseThreshold;
  }

  void _toggleStore(String indexUrl, int count) {
    setState(() {
      _storeExpansionOverrides[indexUrl] = !_storeExpanded(indexUrl, count);
    });
  }

  // ── 批量 ────────────────────────────────────────────────────────────────

  /// 把当前筛选结果里**还没装**的扩展一次装完。只装未安装的：升级会换掉正在用
  /// 的源的代码，那必须是逐条的、看得见版本号的决定。
  Future<void> _bulkInstall() async {
    final Set<String> installed = <String>{
      for (final InstalledExtensionEntry<I> e in _host.installedExtensions)
        e.id,
    };
    final List<ExtensionCatalogEntry<C>> targets = _filteredCatalog()
        .where(
          (ExtensionCatalogEntry<C> entry) => !installed.contains(entry.id),
        )
        .toList(growable: false);
    if (targets.isEmpty) {
      unawaited(
        showExtensionBulkNothing(
          context,
          title: t.mihon_extension_bulk_install,
          message: t.mihon_extension_bulk_install_nothing,
        ),
      );
      return;
    }
    final bool confirmed = await confirmExtensionBulk(
      context,
      title: t.mihon_extension_bulk_install,
      message: t.mihon_extension_bulk_install_confirm(count: targets.length),
      actionLabel: t.mihon_extension_install,
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    await _runBulk(targets, upgrade: false);
  }

  /// 「一键更新」（BUG-2481）：判据与角标 / 更新提醒同一处
  /// （[OnlineSourceHost.extensionUpdates]）。Mihon 签名换了的那条不顺手信任，
  /// 以 `SIGNER_NOT_TRUSTED` 进失败清单，让用户回到单条流程看着指纹确认。
  Future<void> _updateAll() async {
    final List<ExtensionCatalogEntry<C>> targets = _host.extensionUpdates;
    if (targets.isEmpty) {
      unawaited(
        showExtensionBulkNothing(
          context,
          title: t.mihon_extension_update_all,
          message: t.mihon_extension_update_all_nothing,
        ),
      );
      return;
    }
    final bool confirmed = await confirmExtensionBulk(
      context,
      title: t.mihon_extension_update_all,
      message: t.mihon_extension_update_all_confirm(count: targets.length),
      actionLabel: t.mihon_extension_update,
      destructive: false,
    );
    if (!confirmed || !mounted) return;
    await _runBulk(targets, upgrade: true);
  }

  /// 批量安装 / 一键更新共用的执行体：进度框 → [OnlineSourceHost.installMany]
  /// （每条之间读取消闸门，正在装的那条跑完）→ 结果框。
  Future<void> _runBulk(
    List<ExtensionCatalogEntry<C>> targets, {
    required bool upgrade,
  }) async {
    final String title = upgrade
        ? t.mihon_extension_update_all
        : t.mihon_extension_bulk_install;
    final Map<String, String> nameOf = <String, String>{
      for (final ExtensionCatalogEntry<C> entry in targets)
        entry.id: entry.name,
    };
    final Map<C, String> nameOfRaw = <C, String>{
      for (final ExtensionCatalogEntry<C> entry in targets)
        entry.raw: entry.name,
    };
    setState(() => _bulkRunning = true);
    final ExtensionBulkReport? report;
    try {
      report = await runExtensionBulkWithProgress<ExtensionBulkReport>(
        context,
        title: title,
        total: targets.length,
        firstName: targets.first.name,
        progressText: (int current, int total, String name) => upgrade
            ? t.mihon_extension_update_all_progress(
                current: current,
                total: total,
                name: name,
              )
            : t.mihon_extension_bulk_install_progress(
                current: current,
                total: total,
                name: name,
              ),
        run: (onProgress, isCancelled) => _host.installMany(
          <C>[for (final ExtensionCatalogEntry<C> entry in targets) entry.raw],
          upgrade: upgrade,
          onProgress: (int done, int total, C current) =>
              onProgress(done, total, nameOfRaw[current] ?? ''),
          isCancelled: isCancelled,
        ),
      );
    } finally {
      if (mounted) setState(() => _bulkRunning = false);
    }
    if (report == null || !mounted) return;
    unawaited(
      showExtensionBulkReport(
        context,
        title: title,
        summary: upgrade
            ? t.mihon_extension_update_all_done(
                installed: report.installed.length,
                skipped: report.skipped.length,
                failed: report.failed.length,
              )
            : t.mihon_extension_bulk_install_done(
                installed: report.installed.length,
                skipped: report.skipped.length,
                failed: report.failed.length,
              ),
        failures: <String, String>{
          for (final MapEntry<String, String> failure in report.failed.entries)
            nameOf[failure.key] ?? failure.key: failure.value,
        },
      ),
    );
  }

  // ── 构建 ────────────────────────────────────────────────────────────────

  /// 刷新中的波浪进度条：弹簧展开 / 收起，不一帧跳出来把列表顶下去。
  Widget _loadingSlot(bool loading) {
    final FushiSpringSpec spring = context.fushiMotion.spatialDefault;
    return FushiAnimatedSize(
      duration: spring.duration,
      curve: spring.curve,
      alignment: Alignment.topCenter,
      child: loading
          ? const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: FushiLinearProgressIndicator(),
            )
          : const SizedBox(width: double.infinity),
    );
  }

  /// 两节同在时顶部的动作行：刷新 + 添加仓库。
  Widget _storeActions() {
    final bool busy = _host.loading;
    return Align(
      alignment: AlignmentDirectional.centerEnd,
      child: Wrap(
        alignment: WrapAlignment.end,
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: <Widget>[
          FushiTextButton.icon(
            key: ValueKey<String>('${_prefix}_extension_refresh'),
            onPressed: busy ? null : _refresh,
            icon: const FushiIcon(FushiIcons.refresh),
            label: Text(t.mihon_store_refresh),
          ),
          FushiOutlinedButton.icon(
            onPressed: busy ? null : _addStore,
            icon: const FushiIcon(FushiIcons.link),
            label: Text(t.mihon_store_add),
          ),
        ],
      ),
    );
  }

  List<ExtensionCatalogAction> _catalogActions() => <ExtensionCatalogAction>[
    if (widget.onOpenStores case final VoidCallback openStores)
      ExtensionCatalogAction(
        key: ValueKey<String>('${_prefix}_extension_open_stores'),
        onPressed: openStores,
        icon: FushiIcons.hub,
        label: t.online_sources_stores_manage,
      ),
    ...widget.catalogActions,
  ];

  /// 没有仓库时的空态：添加仓库 + 宿主额外出口（统一占位，MD3 中性分组卡 /
  /// Apple ContentUnavailableView）。
  Widget _emptyStores() => FushiPlaceholderMessage(
    icon: widget.storesEmptyIcon,
    iconSize: 48,
    message: widget.storesEmptyMessage,
    action: Wrap(
      spacing: 12,
      runSpacing: 8,
      alignment: WrapAlignment.center,
      children: <Widget>[
        FushiFilledButton.icon(
          onPressed: _host.loading ? null : _addStore,
          icon: const FushiIcon(FushiIcons.link),
          label: Text(t.mihon_store_add),
        ),
        ...widget.storesEmptyActions,
      ],
    ),
  );

  Widget _storesSliver() {
    final List<ExtensionStoreEntry> stores = _host.extensionStores;
    final List<ExtensionCatalogEntry<C>> catalog = _host.extensionCatalog;
    return SliverList.builder(
      itemCount: stores.length,
      itemBuilder: fushiStaggeredItemBuilder((BuildContext context, int index) {
        final ExtensionStoreEntry store = stores[index];
        final int count = catalog
            .where((ExtensionCatalogEntry<C> e) => e.storeUrl == store.indexUrl)
            .length;
        // 「请求成功但目录为空」以前是一条完全无声的路径（BUG-1805）。判据必须
        // 带上「不在刷新中」：目录是纯内存的，进程重启后要等刷新，刷新窗口里给
        // 每张正常仓库卡挂「返回 0 个扩展」会把用户推去改一个没问题的地址。
        final bool returnedNothing =
            store.enabled &&
            !_host.loading &&
            store.lastError == null &&
            count == 0;
        final ExtensionStoreStatus? status = switch ((
          store.lastError,
          returnedNothing,
        )) {
          (final String error, _) => (text: error, tone: FushiStatusTone.error),
          (null, true) => (
            text: t.mihon_store_zero_extensions,
            tone: FushiStatusTone.warning,
          ),
          // 刷新中 / 停用的仓库没有可信的条数，只显示地址。
          (null, false) when count > 0 => (
            text: t.mihon_store_extension_count(count: count),
            tone: null,
          ),
          (null, false) => null,
        };
        // 仓库列表整段读作一个分组（MD3 分段 / Apple inset grouped）。
        return ExtensionStoreTile(
          index: index,
          count: stores.length,
          rowKey: ValueKey<String>('${_prefix}_store_${store.indexUrl}'),
          menuKey: ValueKey<String>('${_prefix}_store_menu_${store.indexUrl}'),
          name: store.name,
          url: store.indexUrl,
          status: status,
          actions: <ExtensionStoreRowAction>[
            extensionStoreCopyAction(store.indexUrl),
            ExtensionStoreRowAction(
              label: t.mihon_store_edit,
              icon: FushiIcons.edit,
              onTap: () => unawaited(_editStore(store)),
            ),
            ExtensionStoreRowAction(
              label: t.mihon_store_remove,
              icon: FushiIcons.delete,
              destructive: true,
              onTap: () => unawaited(_removeStore(store)),
            ),
          ],
        );
      }),
    );
  }

  /// 「仓库」页（「扩展仓库」动作 push 出的子页）：限宽居中的一列——顶部刷新 /
  /// 添加仓库、信任提示、加载条、仓库列表。
  Widget _buildStorePage() {
    final bool loading = _host.loading;
    return ExtensionStorePageSliver(
      slivers: <Widget>[
        SliverToBoxAdapter(
          child: ExtensionStoreToolbar(
            refreshLabel: t.mihon_store_refresh,
            addLabel: t.mihon_store_add,
            onRefresh: loading ? null : _refresh,
            onAdd: loading ? null : _addStore,
          ),
        ),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(top: 16),
            child: FushiInlineNotice(
              severity: FushiNoticeSeverity.warning,
              icon: FushiIcons.shield,
              message: widget.trustWarning,
            ),
          ),
        ),
        // 加载条占一条固定高度的槽：刷新开始 / 结束时列表不上下跳。
        SliverToBoxAdapter(
          child: SizedBox(
            height: 20,
            child: Center(
              child: loading
                  ? const FushiLinearProgressIndicator()
                  : const SizedBox.shrink(),
            ),
          ),
        ),
        if (_host.loadError != null)
          SliverToBoxAdapter(child: OnlineHostLoadErrorNotice(host: _host))
        else if (_host.extensionStores.isEmpty)
          SliverToBoxAdapter(child: _emptyStores())
        else
          _storesSliver(),
      ],
    );
  }

  /// [languageLabels]：语言比较键 → 显示写法（选项值是键，显示用写法）。
  Widget _buildFilters(Map<String, String> languageLabels) {
    // 只列出目录里真有扩展的仓库：停用 / 刷新失败的仓库选了也是空表。
    final Set<String> storesWithEntries = <String>{
      for (final ExtensionCatalogEntry<C> entry in _host.extensionCatalog)
        entry.storeUrl,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        ExtensionCatalogActions(
          keyPrefix: '${_prefix}_extension',
          onBulkInstall: _host.loading || _bulkRunning
              ? null
              : () => unawaited(_bulkInstall()),
          onUpdateAll: _host.loading || _bulkRunning
              ? null
              : () => unawaited(_updateAll()),
          updateCount: _host.extensionUpdates.length,
          extra: _catalogActions(),
        ),
        const SizedBox(height: 12),
        MangaExtensionFilters(
          keyPrefix: '${_prefix}_extension',
          stores: <ExtensionFilterOption<String>>[
            for (final ExtensionStoreEntry store in _host.extensionStores)
              if (storesWithEntries.contains(store.indexUrl))
                (
                  value: store.indexUrl,
                  label: store.name.isEmpty
                      ? mangaSourceHostLabel(store.indexUrl)
                      : store.name,
                ),
          ],
          selectedStore: _effectiveStore(),
          onStoreChanged: (String value) => setState(() => _store = value),
          languages: languageLabels.keys.toList()..sort(),
          languageLabelOf: (String key) =>
              onlineSourceLanguageLabel(languageLabels[key] ?? key),
          selectedLanguage: _language,
          languageLabel: t.mihon_extension_language_filter,
          allLanguagesLabel: t.mihon_extension_language_all,
          searchHint: widget.searchHint,
          searchController: _searchController,
          searchQuery: _searchQuery,
          onLanguageChanged: (String value) =>
              setState(() => _language = value),
          onSearchChanged: (String value) =>
              setState(() => _searchQuery = value),
          onSearchCleared: () {
            _searchController.clear();
            setState(() => _searchQuery = '');
          },
          extraFilters: <Widget>[
            ExtensionMinDownloadsFilter(
              keyPrefix: '${_prefix}_extension',
              minDownloads: _minDownloads,
              onMinDownloadsChanged: (int value) =>
                  setState(() => _minDownloads = value),
            ),
          ],
        ),
      ],
    );
  }

  List<Widget> _buildCatalog() {
    final List<ExtensionCatalogEntry<C>> catalog = _host.extensionCatalog;
    final List<InstalledExtensionEntry<I>> installed =
        _host.installedExtensions;
    final Map<String, InstalledExtensionEntry<I>> installedById =
        <String, InstalledExtensionEntry<I>>{
          for (final InstalledExtensionEntry<I> entry in installed)
            entry.id: entry,
        };
    // 选项值是比较键（小写）：大小写不统一时不分裂成两项；显示用该键第一次
    // 出现时的原样写法。`all`（多语言扩展）是一个普通语言项，不混进每一种语言
    // （BUG-1441）。
    final Map<String, String> languageLabels = <String, String>{};
    for (final ExtensionCatalogEntry<C> entry in catalog) {
      if (entry.languageKey.isEmpty) continue;
      languageLabels.putIfAbsent(entry.languageKey, () => entry.language);
    }
    final List<ExtensionCatalogEntry<C>> visible = _filteredCatalog();
    final List<ExtensionCatalogListRow<C>> rows = buildExtensionCatalogRows<C>(
      stores: _host.extensionStores,
      entries: visible,
      expanded: _storeExpanded,
    );
    // 只在本机的扩展不属于任何仓库：选了某个仓库时它们不在「当前看到的那批」里。
    final bool allStores = _effectiveStore() == '*';
    final Set<String> catalogIds = <String>{
      for (final ExtensionCatalogEntry<C> entry in catalog) entry.id,
    };
    final List<InstalledExtensionEntry<I>> localOnly =
        filterByMediaSearch<InstalledExtensionEntry<I>>(
          installed
              .where(
                (InstalledExtensionEntry<I> entry) =>
                    allStores &&
                    !catalogIds.contains(entry.id) &&
                    (_language == '*' || entry.languageKey == _language),
              )
              .toList(growable: false),
          _searchQuery,
          (InstalledExtensionEntry<I> entry) => entry.searchTerms,
        );
    final bool filtering =
        _searchQuery.trim().isNotEmpty ||
        _language != '*' ||
        !allStores ||
        _minDownloads > 0;
    final List<ExtensionCatalogAction> actions = _catalogActions();
    return <Widget>[
      if (catalog.isNotEmpty || installed.isNotEmpty)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: _buildFilters(languageLabels),
          ),
        )
      else if (actions.isNotEmpty)
        // 有仓库但目录一个扩展都没取到（刷新失败 / 仓库为空）：没有筛选区可挂，
        // 目录动作单独成行，入口不丢。
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                for (final ExtensionCatalogAction action in actions)
                  FushiFilledButton.tonalIcon(
                    key: action.key,
                    size: FushiButtonSize.s,
                    onPressed: action.onPressed,
                    icon: FushiIcon(action.icon),
                    label: Text(action.label),
                  ),
              ],
            ),
          ),
        ),
      const SliverToBoxAdapter(child: SizedBox(height: 8)),
      ExtensionCatalogSliver(
        isHeader: <bool>[
          for (final ExtensionCatalogListRow<C> row in rows)
            row is ExtensionCatalogHeaderRow<C>,
        ],
        itemBuilder: (BuildContext context, int index) => switch (rows[index]) {
          final ExtensionCatalogHeaderRow<C> header =>
            ExtensionStoreGroupHeader(
              keyPrefix: _prefix,
              indexUrl: header.indexUrl,
              label: header.label,
              count: header.count,
              expanded: header.expanded,
              // 搜索态是强制展开的，这时点表头没有意义。
              onTap: _searchQuery.trim().isNotEmpty
                  ? null
                  : () => _toggleStore(header.indexUrl, header.count),
            ),
          final ExtensionCatalogEntryRow<C> row => widget.catalogTile(
            context,
            row.entry,
            installedById[row.entry.id],
          ),
        },
      ),
      ExtensionCatalogSliver(
        isHeader: List<bool>.filled(localOnly.length, false),
        itemBuilder: (BuildContext context, int index) =>
            widget.localOnlyTile(context, localOnly[index]),
      ),
      // 搜索 / 筛选后一条都不剩：统一占位（M3E 色块图标 + 弹入）。
      if (filtering && visible.isEmpty && localOnly.isEmpty)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: FushiPlaceholderMessage(
              icon: FushiIcons.searchOff,
              message: t.no_search_results,
            ),
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final bool stores = widget.showStores;
    final bool catalog = widget.showCatalog;
    if (!stores && !catalog) {
      return const SliverMainAxisGroup(slivers: <Widget>[]);
    }
    if (stores && !catalog) {
      return FushiEntranceScope(child: _buildStorePage());
    }
    final bool empty =
        _host.extensionStores.isEmpty && _host.installedExtensions.isEmpty;
    // 进场窗口按筛选维度重开：换仓库 / 语言 / 下载量门槛时新的一屏也错峰进场；
    // 搜索逐字输入不重播。
    return FushiEntranceScope(
      replayKey: (_language, _store, _minDownloads),
      child: SliverMainAxisGroup(
        slivers: <Widget>[
          if (stores && widget.storeToolbar)
            SliverToBoxAdapter(child: _storeActions()),
          SliverToBoxAdapter(child: _loadingSlot(_host.loading)),
          if (_host.loadError != null)
            // 状态没读出来：目录每一行的「已装 / 可更新」都对着空占位算，装 / 卸
            // 也必然被拒——整段换成错误态。
            SliverToBoxAdapter(child: OnlineHostLoadErrorNotice(host: _host))
          else if (empty)
            if (widget.fillEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(child: _emptyStores()),
              )
            else
              SliverToBoxAdapter(child: _emptyStores())
          else ...<Widget>[if (stores) _storesSliver(), ..._buildCatalog()],
        ],
      ),
    );
  }
}
