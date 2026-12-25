import 'package:flutter/widgets.dart';
import 'package:fushi_core/fushi_core.dart' show MangaOnlineSourceRow;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/mihon/mihon_enabled_sources.dart';
import 'package:fushi/src/media/manga/mihon/mihon_extensions_page.dart';
import 'package:fushi/src/media/manga/mihon/mihon_installed_sources_section.dart';
import 'package:fushi/src/media/manga/mihon/mihon_manager.dart';
import 'package:fushi/src/media/manga/mihon/mihon_source_browse_page.dart';
import 'package:fushi/src/media/online/host/online_source_kind.dart';
import 'package:fushi/src/media/online/host/online_sources_section.dart';
import 'package:fushi/src/media/online/online_sources_search_page.dart';
import 'package:fushi/src/pages/implementations/browse_online_sources_view.dart'
    show
        OnlineSourcesSectionScope,
        openOnlineSourceExtensions,
        openOnlineSourceStores;
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';

/// 视频域（Aniyomi 扩展）的一节在线来源面：已启用的源 / 扩展目录 / 扩展仓库，嵌进
/// 「浏览」与视频库的滚动视图。只排现成的漫画源同款组件，不画系统控件。
class AnimeSourcesSliver extends StatelessWidget {
  const AnimeSourcesSliver({
    required this.section,
    required this.manager,
    super.key,
  });

  final OnlineSourcesSection section;
  final MihonManager manager;

  /// 点已启用的视频源进它的浏览页（与漫画源同一个页面，按 manager.kind 分派）。
  void _openSource(BuildContext context, MangaOnlineSourceRow source) {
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

  void _searchAll(BuildContext context) {
    Navigator.of(context).push(
      adaptivePageRoute<void>(
        context: context,
        builder: (BuildContext context) => OnlineSourcesSearchPage(
          keyPrefix: 'video_global_search',
          catalogs: () =>
              mihonSearchCatalogs(manager, enabledMangaOnlineSources(manager)),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => section == OnlineSourcesSection.sources
      ? MihonInstalledSourcesSection(
          key: const ValueKey<String>('video_mihon_sources'),
          manager: manager,
          onOpenSource: (MangaOnlineSourceRow source) =>
              _openSource(context, source),
          onSearchAll: () => _searchAll(context),
          emptyLabel:
              '${t.video_online_sources_empty}\n${t.video_online_sources_hint}',
          onBrowseExtensions: () =>
              openOnlineSourceExtensions(context, OnlineSourceKind.anime),
        )
      : MihonExtensionsPage(
          key: ValueKey<String>('video_mihon_extensions_${section.name}'),
          manager: manager,
          embedded: true,
          onOpenStores:
              section == OnlineSourcesSection.extensions &&
                  OnlineSourcesSectionScope.maybeOf(context) == null
              ? () => openOnlineSourceStores(context, OnlineSourceKind.anime)
              : null,
          sections: <MihonExtensionsSection>[
            if (section == OnlineSourcesSection.stores)
              MihonExtensionsSection.stores
            else
              MihonExtensionsSection.catalog,
          ],
        );
}
