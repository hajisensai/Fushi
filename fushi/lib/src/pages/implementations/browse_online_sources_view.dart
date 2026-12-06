import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:fushi/src/media/manga/manga_online_sources_view.dart';
import 'package:fushi/src/media/manga/mihon/mihon_extensions_page.dart';
import 'package:fushi/src/media/manga/mihon/mihon_installed_sources_section.dart';
import 'package:fushi/src/media/manga/mihon/mihon_manager.dart';
import 'package:fushi/src/media/manga/mihon/mihon_source_browse_page.dart';
import 'package:fushi/src/media/novel/online/lnreader_extensions_section.dart';
import 'package:fushi/src/media/novel/online/lnreader_installed_sources_section.dart';
import 'package:fushi/src/media/novel/online/lnreader_manager.dart';
import 'package:fushi/src/media/novel/online/lnreader_models.dart';
import 'package:fushi/src/media/novel/online/lnreader_source_browse_page.dart';
import 'package:fushi/src/media/online/host/online_source_kind.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/pages/implementations/media_library_shell.dart';
import 'package:fushi/src/utils/components/fushi_floating_chrome.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi_core/fushi_core.dart' show MangaOnlineSourceRow;

/// 「浏览」模块里在线来源的三节（Mihon 的 Browse 形态：Sources / Extensions，
/// 扩展仓库挂在扩展页的工具栏上）。
enum OnlineSourcesSection {
  /// 已装扩展提供的在线源：点进源的浏览页（热门 / 最新 / 搜索）。
  sources,

  /// 可装扩展目录 + 已装扩展的启停 / 卸载 / 更新。
  extensions,

  /// 扩展仓库（添加 / 改地址 / 删除 / 刷新）。
  stores,
}

/// 此刻可见的在线域：模块开着、且这一域在本机可用（[OnlineSourceKind.isDomainAvailable]：
/// 宿主可用，或漫画域合规允许、靠内置的 mokuro.moe 出现）。
///
/// 「浏览」页签与各库页的来源 / 扩展子标签共用这一个判据。
List<OnlineSourceKind> visibleOnlineSourceKinds(
  ModuleVisibility visibility,
) => <OnlineSourceKind>[
  for (final OnlineSourceKind domain in OnlineSourceKind.values)
    if (visibility.isEnabled(domain.module) && domain.isDomainAvailable) domain,
];

/// 内容域的显示名（浏览页的域选择条、扩展仓库子页的标题）。
String onlineSourcesDomainLabel(OnlineSourceKind domain) => switch (domain) {
  OnlineSourceKind.novel => t.discovery_kind_novel,
  OnlineSourceKind.manga => t.manga_library,
  OnlineSourceKind.anime => t.nav_video,
};

/// push [domain] 的扩展仓库管理（与扩展目录同一组组件的仓库形态）。
///
/// 「浏览 › 扩展」与各库页「扩展」子标签的「仓库」动作共用这一处。
void openOnlineSourceStores(BuildContext context, OnlineSourceKind domain) {
  Navigator.of(context).push(
    adaptivePageRoute<void>(
      context: context,
      builder: (BuildContext context) => BrowseSubPage(
        title:
            '${t.media_import_segment_stores} · '
            '${onlineSourcesDomainLabel(domain)}',
        child: BrowseOnlineSourcesView(
          domain: domain,
          section: OnlineSourcesSection.stores,
        ),
      ),
    ),
  );
}

/// 从「来源」空态去 [domain] 的「扩展」。
///
/// 在库页壳里（壳声明了「扩展」视图）就地切过去，与库页顶栏点「扩展」等价；
/// 不在壳里（浏览模块、被单独 push 的来源页）push 一页扩展目录，不留死按钮。
void openOnlineSourceExtensions(BuildContext context, OnlineSourceKind domain) {
  final VoidCallback? select = MediaLibraryShellScope.maybeOf(
    context,
  )?.actionFor(MediaLibraryViewKind.extensions);
  if (select != null) {
    select();
    return;
  }
  Navigator.of(context).push(
    adaptivePageRoute<void>(
      context: context,
      builder: (BuildContext context) => BrowseSubPage(
        title:
            '${t.media_import_segment_extensions} · '
            '${onlineSourcesDomainLabel(domain)}',
        child: BrowseOnlineSourcesView(
          domain: domain,
          section: OnlineSourcesSection.extensions,
        ),
      ),
    ),
  );
}

/// 浏览页 / 库页 push 出来的二级页外壳：带返回键的统一门头 + 正文。
class BrowseSubPage extends StatelessWidget {
  const BrowseSubPage({required this.title, required this.child, super.key});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // 统一页面壳：页头浮在正文上（M3E 悬浮胶囊，滚动收起），正文从窗口顶端画
    // 起、内容滚到页头底下。这里的正文（在线来源面 / 扩展仓库）按库页浮动工具区
    // 的约定经 [FushiFloatingChromeInset] 让位，所以把脚手架下发的顶部让位
    // （状态栏 + 页头实测高度）转成同一个 inset；自己读 MediaQuery 的正文照常
    // 拿得到。返回键由脚手架默认插入。
    return FushiPageScaffold(
      title: title,
      body: Builder(
        builder: (BuildContext context) => FushiFloatingChromeInset(
          top: MediaQuery.paddingOf(context).top,
          child: child,
        ),
      ),
    );
  }
}

/// 一个内容域的一节在线来源面。
///
/// 书 / 视频两域的实现此前住在已删除的 `MediaSourcesPage`（书 / 视频「导入」视图的后三段），
/// 漫画在 `MangaSourcesPage`；2026-09-27 起三域统一搬进「浏览」，导入页只剩本地
/// 来源。漫画域原样委托给 [MangaOnlineSourcesView]。
///
/// 🔴 滚动容器是 [CustomScrollView]：扩展目录是按仓库分组懒建的 sliver
/// （1400+ 条不能一次全建，BUG-1441）。
class BrowseOnlineSourcesView extends ConsumerStatefulWidget {
  const BrowseOnlineSourcesView({
    required this.domain,
    required this.section,
    super.key,
  });

  final OnlineSourceKind domain;
  final OnlineSourcesSection section;

  @override
  ConsumerState<BrowseOnlineSourcesView> createState() =>
      _BrowseOnlineSourcesViewState();
}

class _BrowseOnlineSourcesViewState
    extends ConsumerState<BrowseOnlineSourcesView> {
  /// BUG-513 同款纪律：AppModel 在 initState 捕获，async gap 之后不再 `ref.read`。
  late final AppModel _appModel = ref.read(appProvider);

  /// 视频源扩展（Aniyomi）的管理器：`OnlineSourcesHost.animeMihonManager` 在没有 Mihon
  /// 宿主的平台会抛 [UnsupportedError]，所以先过门再取。
  MihonManager? get _animeManager => OnlineSourceKind.anime.isAvailable
      ? _appModel.onlineSourcesHost.animeMihonManager
      : null;

  /// 小说源（LNReader 插件）的管理器：过了合规门 + 运行时平台门才取。
  LnReaderManager? get _novelManager => OnlineSourceKind.novel.isAvailable
      ? _appModel.onlineSourcesHost.lnReaderManager
      : null;

  /// 点已启用的视频源进它的浏览页（与漫画源同一个页面，按 manager.kind 分派）。
  void _openAnimeSource(MangaOnlineSourceRow source) {
    final MihonManager? manager = _animeManager;
    if (manager == null) return;
    Navigator.of(context).push(
      adaptivePageRoute<void>(
        context: context,
        builder: (BuildContext context) => MihonSourceBrowsePage(
          manager: manager,
          target: MihonInstalledTarget(source),
        ),
      ),
    );
  }

  /// 点已启用的小说源进它的浏览页。
  void _openNovelSource(LnReaderInstalledPlugin plugin) {
    final LnReaderManager? manager = _novelManager;
    if (manager == null) return;
    Navigator.of(context).push(
      adaptivePageRoute<void>(
        context: context,
        builder: (BuildContext context) =>
            LnReaderSourceBrowsePage(manager: manager, plugin: plugin),
      ),
    );
  }

  Widget _hint(String text) => SliverToBoxAdapter(
    child: Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Text(text, style: Theme.of(context).textTheme.bodySmall),
    ),
  );

  List<Widget> _videoSlivers(MihonManager manager) => <Widget>[
    // 仓库页顶部自带信任提示，不再叠这段域说明。
    if (widget.section != OnlineSourcesSection.stores)
      _hint(t.video_online_sources_hint),
    if (widget.section == OnlineSourcesSection.sources)
      MihonInstalledSourcesSection(
        key: const ValueKey<String>('video_mihon_sources'),
        manager: manager,
        onOpenSource: _openAnimeSource,
        emptyLabel: t.video_online_sources_empty,
        onBrowseExtensions: () =>
            openOnlineSourceExtensions(context, OnlineSourceKind.anime),
      )
    else
      MihonExtensionsPage(
        key: ValueKey<String>('video_mihon_extensions_${widget.section.name}'),
        manager: manager,
        embedded: true,
        onOpenStores: widget.section == OnlineSourcesSection.extensions
            ? () => openOnlineSourceStores(context, OnlineSourceKind.anime)
            : null,
        sections: <MihonExtensionsSection>[
          if (widget.section == OnlineSourcesSection.stores)
            MihonExtensionsSection.stores
          else
            MihonExtensionsSection.catalog,
        ],
      ),
  ];

  List<Widget> _novelSlivers(LnReaderManager manager) => <Widget>[
    // 仓库页顶部自带信任提示，不再叠这段域说明。
    if (widget.section != OnlineSourcesSection.stores)
      _hint(t.novel_online_sources_hint),
    if (widget.section == OnlineSourcesSection.sources)
      LnReaderInstalledSourcesSection(
        key: const ValueKey<String>('book_lnreader_sources'),
        manager: manager,
        onOpenSource: _openNovelSource,
        onBrowseExtensions: () =>
            openOnlineSourceExtensions(context, OnlineSourceKind.novel),
      )
    else
      LnReaderExtensionsSection(
        key: ValueKey<String>(
          'book_lnreader_extensions_${widget.section.name}',
        ),
        manager: manager,
        showStores: widget.section == OnlineSourcesSection.stores,
        showCatalog: widget.section == OnlineSourcesSection.extensions,
        onOpenStores: widget.section == OnlineSourcesSection.extensions
            ? () => openOnlineSourceStores(context, OnlineSourceKind.novel)
            : null,
      ),
  ];

  @override
  Widget build(BuildContext context) {
    if (widget.domain == OnlineSourceKind.manga) {
      return MangaOnlineSourcesView(
        key: ValueKey<String>('manga_online_${widget.section.name}'),
        section: widget.section,
      );
    }
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final List<Widget> slivers = switch (widget.domain) {
      OnlineSourceKind.anime => switch (_animeManager) {
        final MihonManager manager => _videoSlivers(manager),
        null => const <Widget>[],
      },
      OnlineSourceKind.novel => switch (_novelManager) {
        final LnReaderManager manager => _novelSlivers(manager),
        null => const <Widget>[],
      },
      OnlineSourceKind.manga => const <Widget>[],
    };
    return CustomScrollView(
      slivers: <Widget>[
        SliverPadding(
          // 顶部让出浮动工具区的实测高度（库页壳不再套固定下移；不在库页壳里
          // 时为 0）+ M3E 行内间距 8：内容滚到工具区底下，收起后不留空白。
          padding: EdgeInsets.fromLTRB(
            tokens.spacing.page,
            FushiFloatingChromeInset.of(context) + 8,
            tokens.spacing.page,
            tokens.spacing.page,
          ),
          sliver: SliverMainAxisGroup(slivers: slivers),
        ),
      ],
    );
  }
}
