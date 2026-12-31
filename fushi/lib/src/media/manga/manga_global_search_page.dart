import 'package:flutter/widgets.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/media/manga/mihon/mihon_manager.dart';
import 'package:fushi/src/media/manga/mihon/mihon_source_browse_page.dart';
import 'package:fushi/src/media/online/online_source_browse_page.dart';
import 'package:fushi/src/media/online/online_sources_search_page.dart';

/// 漫画域的搜全部来源：把已启用的 Mihon 来源交给三域共用的 [OnlineSourcesSearchPage]。
///
/// 与设计系统无关：只装配。
class MangaGlobalSearchPage extends StatelessWidget {
  const MangaGlobalSearchPage({
    required this.mihonManager,
    required this.mihonSources,
    super.key,
    this.initialQuery,
    this.onOpenSources,
  });

  /// Mihon 宿主。不支持的平台传 `null`（此时 [mihonSources] 必为空）。
  final MihonManager? mihonManager;

  /// 已启用、且扩展也启用的 Mihon 在线源。
  final List<MangaOnlineSourceRow> mihonSources;
  final String? initialQuery;

  /// 一个源都没有时空态按钮的去处：把用户带到「浏览 › 在线源 › 漫画」。弹掉本页由宿主
  /// 自己做；为 null 时只显示文案不显示按钮。
  final VoidCallback? onOpenSources;

  @override
  Widget build(BuildContext context) => OnlineSourcesSearchPage(
    keyPrefix: 'manga_global_search',
    focusId: const FushiFocusId('manga-global-search'),
    initialQuery: initialQuery,
    onOpenSources: onOpenSources,
    noSourcesMessage: t.manga_global_search_no_sources,
    catalogs: () => switch (mihonManager) {
      final MihonManager manager => mihonSearchCatalogs(manager, mihonSources),
      null => const <OnlineSourceCatalog<Object?>>[],
    },
  );
}
