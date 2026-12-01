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
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/media/manga/extension_store_list.dart';
import 'package:fushi/src/media/manga/mihon/mihon_extension_store_client.dart';
import 'package:fushi/src/media/manga/mihon/mihon_extension_updates.dart';
import 'package:fushi/src/media/manga/mihon/mihon_extension_uninstall.dart';
import 'package:fushi/src/media/manga/mihon/mihon_manager.dart';
import 'package:fushi/src/media/manga/mihon/mihon_models.dart';
import 'package:fushi/src/media/manga/mihon/mihon_source_browse_page.dart';
import 'package:fushi/src/media/online/host/online_extensions_section.dart';
import 'package:fushi/src/media/online/host/online_source_host.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/utils/components/fushi_bottom_action_bar.dart';
import 'package:fushi/src/utils/misc/error_details_dialog.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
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

class _MihonExtensionsPageState extends ConsumerState<MihonExtensionsPage> {
  MihonManager? _manager;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final MihonManager manager =
        widget.manager ?? ref.read(appProvider).mihonManager;
    if (identical(_manager, manager)) return;
    _manager?.removeListener(_onChanged);
    _manager = manager..addListener(_onChanged);
  }

  @override
  void dispose() {
    _manager?.removeListener(_onChanged);
    super.dispose();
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
      final MihonInstallProposal proposal = await _manager!.prepareLocalInstall(
        path,
      );
      await _confirmAndInstall(proposal);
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

  Future<void> _install(MihonAvailableExtension extension) async {
    try {
      final MihonInstallProposal proposal = await _manager!.prepareStoreInstall(
        extension,
      );
      await _confirmAndInstall(proposal);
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

  void _runExtensionAction(
    MihonAvailableExtension extension,
    Future<void> Function() action,
  ) {
    final String packageName = extension.packageName;
    if (!_manager!.tryBeginExtensionAction(packageName)) return;
    unawaited(() async {
      try {
        await action();
      } finally {
        _manager!.endExtensionAction(packageName);
      }
    }());
  }

  /// 「装之前先看看这个源有什么漫画」。
  ///
  /// 与 [_install] 共用同一个 proposal——下载、校验签名指纹、比对仓库元数据都已经
  /// 做完了，差别只在拿到 proposal 之后走 [MihonManager.beginPreview] 而不是直接
  /// commit：扩展代码会真跑起来（它是代码不是配置，不跑就没有任何内容可看），但
  /// **不写库、不进受信任签名表**。用户看完在预览页底部二选一：放弃（删干净）
  /// 或安装（走与直接安装完全相同的签名确认框）。
  Future<void> _preview(MihonAvailableExtension extension) async {
    MihonPreviewSession? session;
    MihonInstallProposal? proposal;
    try {
      proposal = await _manager!.prepareStoreInstall(extension);
      final MihonPreviewSession started = await _manager!.beginPreview(
        proposal,
      );
      session = started;
      final MihonSource? source = await _pickPreviewSource(started);
      if (source == null) {
        session = null;
        await _manager!.endPreview(started, keep: false);
        return;
      }
      final bool install = await _openPreviewBrowse(started, source);
      session = null;
      // keep 时落地的文件留给 commitInstall 复用，只清运行时缓存与崩溃标记。
      await _manager!.endPreview(started, keep: install);
      if (install) await _confirmAndInstall(started.proposal);
    } catch (error) {
      final MihonPreviewSession? pending = session;
      if (pending != null) {
        try {
          await _manager!.endPreview(pending, keep: false);
        } on Object {
          // 清理失败不能掩盖真正的错误，继续把原始错误报给用户。
        }
      } else if (proposal != null) {
        try {
          await _manager!.discardProposal(proposal);
        } on Object {
          // 同上：保留原始预览错误；残留 staging 会在下次启动清理。
        }
      }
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
  /// 用户点取消时把已下载的 APK 一并丢掉：走到这一步文件已经在 `tmp/` 里躺着了。
  Future<bool> _confirmAndInstall(MihonInstallProposal proposal) async {
    if (!mounted) {
      await _manager!.discardProposal(proposal);
      return false;
    }
    final bool? confirmed = await showAppDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => FushiAlertDialog(
        title: Text(t.mihon_signer_trust_title),
        content: SelectableText(
          '${t.mihon_extension_warning}\n\n'
          '${proposal.inspection.name} '
          '${proposal.inspection.versionName}\n'
          '${t.mihon_signer_fingerprint}:\n'
          '${proposal.inspection.signerSha256}',
        ),
        actions: <Widget>[
          adaptiveDialogAction(
            context: dialogContext,
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(t.dialog_cancel),
          ),
          adaptiveDialogAction(
            context: dialogContext,
            isDefaultAction: true,
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(
              proposal.current == null
                  ? t.mihon_extension_install
                  : t.mihon_extension_update,
            ),
          ),
        ],
      ),
    );
    if (confirmed != true) {
      await _manager!.discardProposal(proposal);
      return false;
    }
    try {
      await _manager!.commitInstall(proposal, trustSigner: true);
      return true;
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
      return false;
    }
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
  ) {
    final MihonAvailableExtension extension = entry.raw;
    final MangaExtensionRow? row = installedEntry?.raw;
    final bool busy = manager.isExtensionBusy(extension.packageName);
    return _AvailableExtensionTile(
      // 身份键，**必需**：这个 tile 是 StatefulWidget，自己持有
      // `_showAllSources`。SliverChildBuilderDelegate 按位置槽复用 Element，
      // 都是 null key 的话，折叠 / 筛选让行表一位移，另一个扩展会显示成「已展开
      // 全部源」。身份就是 packageName。
      key: ValueKey<String>(extension.packageName),
      extension: extension,
      installed: row,
      busy: busy,
      showPreview: row == null,
      onInstall: busy
          ? null
          : () => _runExtensionAction(extension, () => _install(extension)),
      // 只对未安装的开放：Android 的 native install 会覆盖 exts/ 里同包名的
      // 文件，对已装扩展预览等于拿未确认的版本顶掉用户正在用的那份。
      onPreview: row == null && !busy
          ? () => _runExtensionAction(extension, () => _preview(extension))
          : null,
      onUninstall: row == null ? null : () => unawaited(_uninstall(row)),
      onEnabledChanged: row == null
          ? null
          : (bool value) => unawaited(manager.setExtensionEnabled(row, value)),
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
      searchHint: t.search,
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
          ) => _catalogTile(manager, entry, installed),
      localOnlyTile:
          (
            BuildContext context,
            InstalledExtensionEntry<MangaExtensionRow> installed,
          ) => _InstalledExtensionTile(
            key: ValueKey<String>('mihon_local_${installed.id}'),
            extension: installed.raw,
            onUninstall: () => unawaited(_uninstall(installed.raw)),
            onEnabledChanged: (bool value) =>
                unawaited(manager.setExtensionEnabled(installed.raw, value)),
          ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final MihonManager manager =
        _manager ?? widget.manager ?? ref.read(appProvider).mihonManager;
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

/// 仓库里一条可用扩展。
///
/// 副标题不止版本号：仓库 index 里本来就带着**这个扩展装完会给你哪几个站**
/// （[MihonAvailableExtension.sources] 的名字 + 域名）和 NSFW 标记，以前这些数据
/// 只喂给搜索匹配，一个字都没显示，用户只能靠扩展名猜。安装前能看清装的是什么，
/// 是「预览」的第一层——不需要跑任何代码，也没有任何网络请求。
class _AvailableExtensionTile extends StatefulWidget {
  const _AvailableExtensionTile({
    super.key,
    required this.extension,
    required this.installed,
    required this.busy,
    required this.showPreview,
    required this.onInstall,
    required this.onPreview,
    required this.onUninstall,
    required this.onEnabledChanged,
  });

  final MihonAvailableExtension extension;
  final MangaExtensionRow? installed;
  final bool busy;
  final bool showPreview;
  final VoidCallback? onInstall;

  /// 未安装时才有：跑一次 staged 试用，看真实内容。
  final VoidCallback? onPreview;
  final VoidCallback? onUninstall;
  final ValueChanged<bool>? onEnabledChanged;

  @override
  State<_AvailableExtensionTile> createState() =>
      _AvailableExtensionTileState();
}

class _AvailableExtensionTileState extends State<_AvailableExtensionTile> {
  /// 「包含的源」收起时露出名字的前 [_sourcePreviewCount] 个。
  ///
  /// 截图里那一屏的主因就是这里：Akuma 一个扩展铺了 30 行
  /// `Akuma (xx) — https://akuma.moe`，把整页撑成一条看不到头的列表。拼贴改版
  /// （2026-11-16）起收起态只是一行「源名 · 源名 · 源名」（不带 URL），展开才逐行
  /// 列出「名称 (语言) — 地址」。
  static const int _sourcePreviewCount = 3;

  bool _showAllSources = false;

  @override
  Widget build(BuildContext context) {
    final MihonAvailableExtension extension = widget.extension;
    final MangaExtensionRow? installed = widget.installed;
    // 两侧同量（DB 列存的就是 APK 的 android:versionCode，索引给的是同一个数），
    // 比大小自洽。BUG-1996 一度改成 `versionName !=`，理由是「跨尺度比大小、角标
    // 永不亮」——前提已被实测证伪（见 [MihonExtensionInspection.apkVersionCode]），
    // 且 `!=` 会在**已装版本比仓库新**时（本地侧载 / 同包多仓库）误报「有更新」并
    // 顶掉下面的「卸载」按钮，点下去必得 DOWNGRADE_REJECTED。`>` 结构上不可能有
    // 这个假阳性，保留。
    // 判据本体收口在 mihon_extension_updates.dart：更新提醒（v101）与这里的角标
    // 必须是同一个答案，否则会出现「角标亮了但没提醒」这类不一致。
    final bool update = hasMihonExtensionUpdate(
      available: extension,
      installed: installed,
    );
    return MangaExtensionManagementTile(
      title: extension.name,
      iconUrl: extension.iconUrl,
      contentWarning: extension.contentWarning >= 3,
      updateAvailable: update,
      busy: widget.busy,
      enabled: installed?.enabled,
      onEnabledChanged: widget.onEnabledChanged,
      // 次要动作：未安装 = 预览；已安装且有更新 = 卸载——主按钮此时是「更新」，
      // 不另给卸载入口的话，不想更新的用户就卸不掉（应用内反馈）。
      secondaryLabel: widget.showPreview
          ? t.mihon_extension_preview
          : update && installed != null
          ? t.mihon_extension_uninstall
          : null,
      onSecondary: widget.showPreview
          ? widget.onPreview
          : update && installed != null
          ? widget.onUninstall
          : null,
      secondaryStyle: ExtensionTileActionStyle.text,
      // 一张卡至多一颗实心按钮：安装 / 更新 = filled（要做的事），卸载与预览
      // 一律文字按钮（不再 outlined / tonal 混搭）。
      primaryLabel: installed == null
          ? t.mihon_extension_install
          : update
          ? t.mihon_extension_update
          : t.mihon_extension_uninstall,
      primaryStyle: installed == null || update
          ? ExtensionTileActionStyle.filled
          : ExtensionTileActionStyle.text,
      onPrimary: installed == null || update
          ? widget.onInstall
          : widget.onUninstall,
      metaChips: <String>[
        extension.language.toUpperCase(),
        update && installed != null
            ? '${installed.versionName} → ${extension.versionName}'
            : extension.versionName,
        'lib ${extension.libVersion}',
      ],
      downloadsLabel: extensionDownloadCountLabel(extension.downloadCount),
      // 这一行的详情是可展开的「包含的源」。
      subtitleMaxLines: 2,
      details: extension.sources.isEmpty ? null : _sourcesDetails(context),
    );
  }

  Widget _sourcesDetails(BuildContext context) {
    final MihonAvailableExtension extension = widget.extension;
    final ThemeData theme = Theme.of(context);
    final FushiMotionScheme motion = context.fushiMotion;
    final Color muted = theme.colorScheme.onSurfaceVariant;
    final bool canToggle =
        extension.sources.length > _sourcePreviewCount || _showAllSources;
    final Widget body = _showAllSources
        ? Column(
            key: const ValueKey<String>('expanded'),
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              for (final MihonAvailableSource source in extension.sources)
                Text(
                  source.baseUrl.isEmpty
                      ? '· ${source.name} (${source.language})'
                      : '· ${source.name} (${source.language}) — '
                            '${source.baseUrl}',
                  style: theme.textTheme.bodySmall,
                ),
            ],
          )
        : Text(
            key: const ValueKey<String>('collapsed'),
            extension.sources
                .take(_sourcePreviewCount)
                .map((MihonAvailableSource source) => source.name)
                .join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(color: muted),
          );
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              FushiIcon(FushiIcons.hub, size: 14, color: muted),
              const SizedBox(width: 4),
              Text(
                t.mihon_extension_sources_included,
                style: theme.textTheme.labelSmall?.copyWith(color: muted),
              ),
              const SizedBox(width: 6),
              // 收起态只露名字；展开 / 收起走弹簧尺寸动画，不一帧跳变把下面的
              // 卡片顶走。
              Expanded(child: _showAllSources ? const SizedBox.shrink() : body),
            ],
          ),
          FushiAnimatedSize(
            duration: motion.spatialDefault.duration,
            curve: motion.spatialDefault.curve,
            alignment: AlignmentDirectional.topStart,
            child: _showAllSources
                ? Padding(padding: const EdgeInsets.only(top: 4), child: body)
                : const SizedBox(width: double.infinity),
          ),
          if (canToggle)
            FushiTextButton.icon(
              key: ValueKey<String>(
                'mihon-sources-toggle-${extension.packageName}',
              ),
              size: FushiButtonSize.xs,
              onPressed: () =>
                  setState(() => _showAllSources = !_showAllSources),
              icon: AnimatedRotation(
                turns: _showAllSources ? 0.5 : 0,
                duration: motion.spatialFast.duration,
                curve: motion.spatialFast.curve,
                child: const FushiIcon(FushiIcons.expandMore, size: 18),
              ),
              label: Text(
                _showAllSources
                    ? t.mihon_extension_sources_less
                    : t.mihon_extension_sources_more(
                        count: extension.sources.length,
                      ),
              ),
            ),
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

class _InstalledExtensionTile extends StatelessWidget {
  const _InstalledExtensionTile({
    required this.extension,
    required this.onUninstall,
    required this.onEnabledChanged,
    super.key,
  });

  final MangaExtensionRow extension;
  final VoidCallback onUninstall;
  final ValueChanged<bool> onEnabledChanged;

  @override
  Widget build(BuildContext context) => MangaExtensionManagementTile(
    title: extension.name,
    metaChips: <String>[
      extension.language.toUpperCase(),
      extension.versionName,
      'lib ${extension.libVersion}',
    ],
    enabled: extension.enabled,
    onEnabledChanged: onEnabledChanged,
    primaryLabel: t.mihon_extension_uninstall,
    primaryStyle: ExtensionTileActionStyle.text,
    onPrimary: onUninstall,
  );
}
