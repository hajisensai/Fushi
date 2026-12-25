import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show shellRedesignActive;
import 'package:fushi/src/utils/components/fushi_masthead_scaffold.dart'
    show FushiMastheadScaffold;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/media/manga/extension_catalog_controls.dart';
import 'package:fushi/src/media/manga/extension_management_tile.dart';
import 'package:fushi/src/media/manga/mihon/mihon_install_dialog.dart';
import 'package:fushi/src/media/manga/mihon/mihon_extension_store_client.dart';
import 'package:fushi/src/media/manga/mihon/mihon_extension_updates.dart';
import 'package:fushi/src/media/manga/mihon/mihon_extension_uninstall.dart';
import 'package:fushi/src/media/manga/mihon/mihon_manager.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/media/manga/mihon/mihon_models.dart';
import 'package:fushi/src/media/online/host/mihon_media_kind.dart';
import 'package:fushi/src/media/manga/mihon/mihon_source_browse_page.dart';
import 'package:fushi/src/media/online/host/online_extensions_section.dart';
import 'package:fushi/src/media/online/host/online_source_host.dart';
import 'package:fushi/src/media/online/installed_online_source_row.dart'
    show onlineSourceLanguageLabel;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/utils/components/fushi_bottom_action_bar.dart';
import 'package:fushi/src/utils/misc/error_details_dialog.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_flat_list.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/media/import/real_path_directory_picker.dart';

/// [MihonExtensionsPage] 内嵌时可单独渲染的两节。
enum MihonExtensionsSection {
  /// 扩展仓库：仓库卡（改地址 / 删除）+ 刷新 / 添加仓库动作。
  stores,

  /// 扩展目录：筛选 + 按仓库分组的可装扩展 + 只在本机的已装扩展 + 导入 APK。
  catalog,
}

/// Mihon 扩展仓库与安装管理。
///
/// **没有自己的顶层 tab**：用户口径是「漫画扩展不就是来源吗」，所以它作为
/// `MangaSourcesPage`（漫画库「来源」视图）里的一节存在，用 [embedded] 打开。
/// 独立页形态（[embedded] 为 false）只剩测试和将来可能的 push 路由在用。
///
/// [embedded] 为 true 时：
/// - 不再包 `DesktopContentLayout` / `FushiPageHeader`（外层已有一套 chrome），
///   页头那三个动作（刷新仓库 / 导入 APK / 添加仓库）降级成本节顶部的按钮行；
/// - `build` 返回的是**sliver**（[SliverMainAxisGroup]），由外层 `CustomScrollView`
///   直接消费。
///
/// 🔴 内嵌形态必须是 sliver，不能是 `Column`（BUG-1441）：keiyoushi 这类完整仓库
/// 有 1900+ 个扩展，塞进 `Column` 就是 1900 个 RenderObject 全部实体化——`Column`
/// 没有视口裁剪，每一帧都要布局并绘制全部条目，于是「语言下拉一展开就卡死」「改一
/// 次筛选卡几秒」。外层滚动容器换成 `CustomScrollView` 后，这里用 `SliverList`
/// 只建可见的那十几行。
///
/// [sections] 决定内嵌时渲染哪几节：「浏览 › 扩展」页签只要
/// [MihonExtensionsSection.catalog]，它的「仓库」动作 push 出的仓库页只要
/// [MihonExtensionsSection.stores]（两处各是一个实例）。传空集渲染空 sliver。
/// 扩展目录那个实例由浏览页按域保活（Offstage），筛选 / 折叠 / 批量安装进度这些
/// State 切页签域不丢（批量安装的进度框还握着本 State 的 notifier）。
class MihonExtensionsPage extends ConsumerStatefulWidget {
  const MihonExtensionsPage({
    super.key,
    this.navigation,
    this.manager,
    this.embedded = false,
    this.sections = MihonExtensionsSection.values,
    this.onOpenStores,
  });

  final Widget? navigation;
  final MihonManager? manager;

  /// 作为「来源」视图的一节内嵌渲染（无 chrome、不自带滚动）。
  final bool embedded;

  /// 内嵌时渲染的节；独立页形态忽略它、恒渲染全部。
  final List<MihonExtensionsSection> sections;

  /// 内嵌目录按钮行上的「扩展仓库」入口（push 仓库管理页）；null 不显示。
  ///
  /// 页头动作组里同一动作只是一颗无字的图标，新用户认不出「加扩展先得加仓库」
  /// 的入口在哪，所以目录正文里再给一颗带字的按钮。
  final VoidCallback? onOpenStores;

  bool get _showStores => sections.contains(MihonExtensionsSection.stores);
  bool get _showCatalog => sections.contains(MihonExtensionsSection.catalog);

  @override
  ConsumerState<MihonExtensionsPage> createState() =>
      _MihonExtensionsPageState();
}

class _MihonExtensionsPageState extends ConsumerState<MihonExtensionsPage>
    with StateResourceScope<MihonExtensionsPage> {
  MihonManager? _manager;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final MihonManager manager =
        widget.manager ??
        ref.read(onlineSourcesHostProvider).mihonManager.manager;
    if (identical(_manager, manager)) return;
    _manager = manager;
    listenTo(manager, _onChanged, slot: #manager);
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _importApk() async {
    final String? path = await pickSystemFilePath(
      context: context,
      allowedExtensions: const <String>{'apk'},
    );
    if (!mounted || path == null) return;
    try {
      await _manager!.withLocalInstallProposal(path, _confirmAndInstall);
    } catch (error) {
      if (mounted) {
        unawaited(
          showErrorDetails(
            context,
            title: t.mihon_extension_error,
            error: error,
          ),
        );
      }
    }
  }

  /// 提案经作用域拿（[VerifiedInstallSourceHost.withStoreInstallProposal]）：占用
  /// 在入口原子地拿，作用域结束时提案一定结清（跨页面重建与导航，签名确认框期间
  /// 也一直占着）；这里不另外占、也不手动丢弃。连点时第二下撞上占用
  /// （[ExtensionBusyException]）静默忽略：第一下的流程还在走。
  Future<void> _install(MihonAvailableExtension extension) async {
    try {
      await _manager!.withStoreInstallProposal(
        extension,
        (MihonInstallProposal proposal) => _confirmAndInstall(
          proposal,
          // 只对未安装的开放：Android 的 native install 会覆盖 exts/ 里同包名的文件，
          // 对已装扩展预览等于拿未确认的版本顶掉用户正在用的那份。
          canPreview: proposal.current == null,
        ),
      );
    } on ExtensionBusyException {
      return;
    } catch (error) {
      if (mounted) {
        unawaited(
          showErrorDetails(
            context,
            title: t.mihon_extension_error,
            error: error,
          ),
        );
      }
    }
  }

  /// 「装之前先看看这个源有什么漫画」。
  ///
  /// 与 [_install] 共用同一个 proposal——下载、校验签名指纹、比对仓库元数据都已经
  /// 做完了，差别只在拿到 proposal 之后走 [MihonManager.previewInstallProposal] 而不是直接
  /// commit：扩展代码会真跑起来（它是代码不是配置，不跑就没有任何内容可看），但
  /// **不写库、不进受信任签名表**。用户看完在预览页底部二选一：放弃（删干净）
  /// 或安装（走与直接安装完全相同的签名确认框）。
  Future<void> _preview(MihonAvailableExtension extension) async {
    try {
      await _manager!.withStoreInstallProposal(
        extension,
        (MihonInstallProposal proposal) => _previewThenInstall(proposal),
      );
    } on ExtensionBusyException {
      // 同 [_install]：连点撞上占用，第一下的流程还在走。
      return;
    } catch (error) {
      if (mounted) {
        unawaited(
          showErrorDetails(
            context,
            title: t.mihon_extension_error,
            error: error,
          ),
        );
      }
    }
  }

  /// 试用 → 决定装就再过一次确认框。预览的开与收尾都在
  /// [MihonManager.previewInstallProposal] 里：决定装时暂存包留给 commit，放弃 / 出错时
  /// 删干净。
  Future<bool> _previewThenInstall(MihonInstallProposal proposal) async {
    final bool install = await _manager!.previewInstallProposal(proposal, (
      MihonPreviewSession session,
    ) async {
      final MihonSource? source = await _pickPreviewSource(session);
      return source != null && await _openPreviewBrowse(session, source);
    });
    return install && await _confirmAndInstall(proposal);
  }

  /// 一个扩展可能提供多个源（不同站点 / 不同语言），得先问预览哪一个。
  /// 只有一个就别多一次点击。
  Future<MihonSource?> _pickPreviewSource(MihonPreviewSession session) async {
    if (session.sources.length == 1) return session.sources.single;
    if (!mounted) return null;
    return showAppDialog<MihonSource>(
      context: context,
      builder: (BuildContext dialogContext) => FushiAlertDialog(
        title: Text(t.mihon_extension_preview_source_select),
        content: SizedBox(
          width: 420,
          child: ListView(
            shrinkWrap: true,
            children: <Widget>[
              for (final MihonSource source in session.sources)
                FushiListItem(
                  title: Text(source.name),
                  subtitle: Text(
                    source.baseUrl.isEmpty
                        ? source.language.toUpperCase()
                        : '${source.language.toUpperCase()} · '
                              '${source.baseUrl}',
                  ),
                  onTap: () => Navigator.pop(dialogContext, source),
                ),
            ],
          ),
        ),
        actions: <Widget>[
          adaptiveDialogAction(
            context: dialogContext,
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(t.dialog_cancel),
          ),
        ],
      ),
    );
  }

  /// 打开只读预览浏览页，返回用户是否选择了安装。
  /// 系统返回键 / 手势返回 pop 出 null，按「放弃」处理。
  Future<bool> _openPreviewBrowse(
    MihonPreviewSession session,
    MihonSource source,
  ) async {
    if (!mounted) return false;
    final bool? install = await Navigator.of(context).push<bool>(
      adaptivePageRoute<bool>(
        context: context,
        builder: (BuildContext pageContext) => MihonSourceBrowsePage(
          manager: _manager!,
          target: MihonPreviewTarget(session: session, source: source),
          footer: _PreviewFooter(
            onDiscard: () => Navigator.pop(pageContext, false),
            onInstall: () => Navigator.pop(pageContext, true),
          ),
        ),
      ),
    );
    return install ?? false;
  }

  /// 签名确认 + 落地安装。返回**是否真的装上了**。
  ///
  /// 只在提案作用域里调：用户点取消 / 页面已卸载时直接返回，作用域结束时把已经
  /// 躺在 `tmp/` 里的 APK 一并丢掉、放掉占用。
  Future<bool> _confirmAndInstall(
    MihonInstallProposal proposal, {
    bool canPreview = false,
  }) async {
    if (!mounted) return false;
    final MihonInstallDecision? decision = await showMihonInstallDialog(
      context,
      proposal: proposal,
      canPreview: canPreview,
      storeName: _storeNameOf(proposal.expected),
    );
    if (decision == MihonInstallDecision.preview) {
      return _previewThenInstall(proposal);
    }
    if (decision != MihonInstallDecision.install) return false;
    try {
      await _manager!.commitInstall(proposal, trustSigner: true);
      return true;
    } catch (error) {
      // commit 失败即结清（占用已放、`tmp/` 里的包已删），只报错。
      if (mounted) {
        unawaited(
          showErrorDetails(
            context,
            title: t.mihon_extension_error,
            error: error,
          ),
        );
      }
      return false;
    }
  }

  /// [extension] 来自哪个仓库（名字，没有名字用地址的 host）；本地文件为 null。
  String? _storeNameOf(MihonAvailableExtension? extension) {
    if (extension == null) return null;
    final MihonManager manager = _manager!;
    for (final ExtensionCatalogEntry<MihonAvailableExtension> entry
        in manager.extensionCatalog) {
      if (entry.id != extension.packageName) continue;
      for (final ExtensionStoreEntry store in manager.extensionStores) {
        if (store.indexUrl == entry.storeUrl && store.name.isNotEmpty) {
          return store.name;
        }
      }
      return mangaSourceHostLabel(entry.storeUrl);
    }
    return null;
  }

  /// 与来源页「卸载扩展」同一处确认 + 执行（确认框列出会一起移除的源）。
  Future<void> _uninstall(MangaExtensionRow extension) =>
      confirmAndUninstallMihonExtension(
        context,
        manager: _manager!,
        extension: extension,
      );

  /// 独立页页头三动作（刷新仓库 / 导入 APK / 添加仓库）。内嵌时它们分别落在
  /// 共用扩展节的动作行与目录按钮行上，能力一个不少。
  List<Widget> _actions(MihonManager manager) => <Widget>[
    FushiIconButton(
      tooltip: t.mihon_store_refresh,
      label: t.mihon_store_refresh,
      icon: FushiIcons.refresh,
      onTap: manager.loading ? null : () => unawaited(_refreshStores(manager)),
    ),
    FushiIconButton(
      tooltip: t.mihon_extension_import,
      label: t.mihon_extension_import,
      icon: FushiIcons.importFile,
      onTap: manager.loading ? null : _importApk,
    ),
    FushiIconButton(
      tooltip: t.mihon_store_add,
      label: t.mihon_store_add,
      icon: FushiIcons.link,
      onTap: manager.loading
          ? null
          : () => unawaited(
              promptAddExtensionStore(
                context,
                manager,
                keyPrefix: 'mihon',
                trustWarning: t.mihon_extension_warning,
              ),
            ),
    ),
  ];

  Future<void> _refreshStores(MihonManager manager) async {
    try {
      await manager.refreshStores();
    } on Object catch (error) {
      if (mounted) {
        unawaited(
          showErrorDetails(
            context,
            title: t.mihon_extension_error,
            error: error,
          ),
        );
      }
    }
  }

  /// 目录里一个可装扩展：Mihon 自己的卡（源列表、预览、签名确认安装）。
  Widget _catalogTile(
    MihonManager manager,
    ExtensionCatalogEntry<MihonAvailableExtension> entry,
    InstalledExtensionEntry<MangaExtensionRow>? installedEntry,
    ({int index, int count}) place,
  ) {
    final MihonAvailableExtension extension = entry.raw;
    final MangaExtensionRow? row = installedEntry?.raw;
    final bool busy = manager.isExtensionBusy(extension.packageName);
    // 判据本体收口在 mihon_extension_updates.dart：更新提醒（v101）与这里必须是同一个
    // 答案。`>` 不能改成 `!=`：已装版本比仓库新时（本地侧载 / 同包多仓库）会误报
    // 「有更新」，点下去必得 DOWNGRADE_REJECTED（BUG-1996）。
    final bool update = hasMihonExtensionUpdate(
      available: extension,
      installed: row,
    );
    final String language = onlineSourceLanguageLabel(extension.language);
    void setEnabled(bool value) =>
        unawaited(manager.setExtensionEnabled(row!, value));
    return MangaExtensionManagementTile(
      // 身份键，**必需**：这个 tile 自己持有展开态，SliverChildBuilderDelegate 按位置槽
      // 复用 Element，折叠 / 筛选让行表一位移，另一个扩展就会显示成「已展开」。
      key: ValueKey<String>(extension.packageName),
      toggleKey: ValueKey<String>(
        'mihon-sources-toggle-${extension.packageName}',
      ),
      index: place.index,
      count: place.count,
      title: extension.name,
      iconUrl: extension.iconUrl,
      contentWarning: extension.contentWarning >= 3,
      busy: busy,
      subtitle: update && row != null
          ? '${row.versionName} → ${extension.versionName}'
          : mangaSourceMetaLine(<String?>[
              language,
              extensionDownloadCountLabel(extension.downloadCount),
            ]),
      // 仓库 index 里本来就带着这个扩展装完会给你哪几个站：安装前能看清装的是什么，
      // 不需要跑任何代码，也没有任何网络请求。
      details: <String>[
        mangaSourceMetaLine(<String?>[
          language,
          extension.versionName,
          'lib ${extension.libVersion}',
          // 可更新的行把副标题让给版本跳变，下载量在这里看。
          if (update) extensionDownloadCountLabel(extension.downloadCount),
        ]),
        if (extension.sources.isNotEmpty) t.mihon_extension_sources_included,
        for (final MihonAvailableSource source in extension.sources)
          mangaSourceMetaLine(<String?>[
            source.name,
            onlineSourceLanguageLabel(source.language),
            mangaSourceHostLabel(source.baseUrl),
          ]),
      ],
      enabled: update ? null : row?.enabled,
      onEnabledChanged: row == null ? null : setEnabled,
      secondaryLabel: row == null ? t.mihon_extension_preview : null,
      onSecondary: row == null && !busy
          ? () => unawaited(_preview(extension))
          : null,
      primaryLabel: row == null
          ? t.mihon_extension_install
          : update
          ? t.mihon_extension_update
          : null,
      onPrimary: busy ? null : () => unawaited(_install(extension)),
      menuKey: ValueKey<String>(
        'mihon_extension_menu_${extension.packageName}',
      ),
      menuActions: <FushiFlatMenuAction>[
        if (row != null) ...<FushiFlatMenuAction>[
          if (update)
            extensionToggleAction(enabled: row.enabled, onChanged: setEnabled),
          extensionUninstallAction(() => unawaited(_uninstall(row))),
        ],
      ],
    );
  }

  /// 仓库扩展、共用的仓库 / 目录 / 批量机制都在 [OnlineExtensionsSection]；这里
  /// 只挂 Mihon 的扩展卡、导入 APK 与签名 / 预览流程。
  Widget _section(
    MihonManager manager, {
    required bool stores,
    required bool catalog,
  }) {
    final ExtensionCatalogAction importApk = ExtensionCatalogAction(
      key: const ValueKey<String>('mihon_extension_import_apk'),
      onPressed: manager.loading ? null : _importApk,
      icon: FushiIcons.importFile,
      label: t.mihon_extension_import,
    );
    return OnlineExtensionsSection<MihonAvailableExtension, MangaExtensionRow>(
      host: manager,
      keyPrefix: 'mihon',
      showStores: stores,
      showCatalog: catalog,
      trustWarning: t.mihon_extension_warning,
      storesEmptyIcon: FushiIcons.browserExtension,
      storesEmptyMessage: t.mihon_store_empty,
      storesEmptyActions: <Widget>[
        FushiOutlinedButton.icon(
          onPressed: _importApk,
          icon: const FushiIcon(FushiIcons.importFile),
          label: Text(t.mihon_extension_import),
        ),
      ],
      // 独立页的刷新 / 添加仓库 / 导入 APK 在页头；内嵌时落在正文里。
      storeToolbar: widget.embedded,
      fillEmpty: !widget.embedded,
      onOpenStores: widget.embedded ? widget.onOpenStores : null,
      catalogActions: widget.embedded
          ? <ExtensionCatalogAction>[importApk]
          : const <ExtensionCatalogAction>[],
      catalogTile:
          (
            BuildContext context,
            ExtensionCatalogEntry<MihonAvailableExtension> entry,
            InstalledExtensionEntry<MangaExtensionRow>? installed,
            ({int index, int count}) place,
          ) => _catalogTile(manager, entry, installed, place),
      localOnlyTile:
          (
            BuildContext context,
            InstalledExtensionEntry<MangaExtensionRow> installed,
            ({int index, int count}) place,
          ) => MangaExtensionManagementTile(
            key: ValueKey<String>('mihon_local_${installed.id}'),
            index: place.index,
            count: place.count,
            title: installed.name,
            subtitle: mangaSourceMetaLine(<String?>[
              onlineSourceLanguageLabel(installed.language),
              installed.version,
              'lib ${installed.raw.libVersion}',
            ]),
            enabled: installed.enabled,
            onEnabledChanged: (bool value) =>
                unawaited(manager.setExtensionEnabled(installed.raw, value)),
            menuActions: <FushiFlatMenuAction>[
              extensionUninstallAction(
                () => unawaited(_uninstall(installed.raw)),
              ),
            ],
          ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final MihonManager manager =
        _manager ??
        widget.manager ??
        ref.read(onlineSourcesHostProvider).mihonManager.manager;
    if (widget.embedded) {
      return _section(
        manager,
        stores: widget._showStores,
        catalog: widget._showCatalog,
      );
    }
    final String title = switch (manager.kind) {
      MihonMediaKind.manga => t.mihon_extensions_title,
      MihonMediaKind.anime => t.video_extensions_title,
    };
    Widget content(double top) => Stack(
      children: <Widget>[
        CustomScrollView(
          slivers: <Widget>[
            SliverPadding(
              padding: EdgeInsets.fromLTRB(16, top + 16, 16, 16),
              sliver: _section(manager, stores: true, catalog: true),
            ),
          ],
        ),
        if (manager.loading)
          const Positioned.fill(
            child: ColoredBox(
              color: Color(0x22000000),
              child: FushiLoadingView(),
            ),
          ),
      ],
    );
    // 重设计外壳（墨水屏除外）：独立路由进来时是二级页的页头大字（页名 + 平铺
    // 动作，导航条在页名下一行），正文铺到页头底下、按顶部让位加内边距。
    if (shellRedesignActive(context)) {
      return FushiMastheadScaffold(
        title: title,
        actions: _actions(manager),
        bottom: widget.navigation,
        body: Builder(
          builder: (BuildContext context) =>
              content(MediaQuery.paddingOf(context).top),
        ),
      );
    }
    return DesktopContentLayout(
      kind: DesktopContentKind.readerShelf,
      child: Column(
        children: <Widget>[
          FushiPageHeader(
            title: title,
            bottom: widget.navigation,
            actions: _actions(manager),
          ),
          Expanded(child: content(0)),
        ],
      ),
    );
  }
}

/// 预览页底部的操作条。
///
/// 两句说明不是装饰，是这个功能唯一诚实的地方：**预览已经在跑这个扩展的代码了**
/// （否则不可能有内容），它与安装的差别是「有没有写进你的库」，不是「有没有执行」。
/// 说清楚，用户才知道自己在同意什么。
class _PreviewFooter extends StatelessWidget {
  const _PreviewFooter({required this.onDiscard, required this.onInstall});

  final VoidCallback onDiscard;
  final VoidCallback onInstall;

  @override
  Widget build(BuildContext context) {
    // 共享底部动作条：MD3 贴底 surfaceContainer 条，Apple 悬浮液态玻璃面。
    return FushiBottomActionBar(
      message: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(t.mihon_extension_preview_warning),
          const SizedBox(height: 4),
          Text(t.mihon_extension_preview_read_only),
        ],
      ),
      actions: <Widget>[
        FushiTextButton(
          onPressed: onDiscard,
          child: Text(t.mihon_extension_preview_discard),
        ),
        FushiFilledButton(
          onPressed: onInstall,
          child: Text(t.mihon_extension_install),
        ),
      ],
    );
  }
}
