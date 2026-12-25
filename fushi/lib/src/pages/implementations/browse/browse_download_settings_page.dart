import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/downloads/download_preferences.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/bt_site_preferences.dart';
import 'package:fushi/src/models/download_center.dart' show DownloadCenter;
import 'package:fushi/src/models/download_center_host.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/browse_online_sources_view.dart'
    show BrowseSubPage;
import 'package:fushi/src/pages/implementations/torrent_settings_section.dart';
import 'package:fushi/src/pages/implementations/video_download_resource_settings_section.dart';
import 'package:fushi/src/settings/settings_detail_page.dart';
import 'package:fushi/src/settings/settings_schema_services.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/browse_rail.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_floating_chrome.dart'
    show FushiFloatingChromeInset;
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/fushi_byte_format.dart';
import 'package:fushi_engine/media/torrent/anime_download_config.dart';

/// 下载设置页左栏的一类。
enum DownloadSettingsCategory {
  backend,
  execution,
  limits,
  location,
  trackers,
  indexers,
  advanced,
}

/// 下载设置页：左栏分类（带当前值），右侧一整条设置。「浏览 › 下载」的齿轮推出来。
///
/// 左栏是目录，不是互相替换的页：所有分类在同一条滚动里，点一类滚到那一节，滚动时
/// 选中项跟着走。各节就是设置页「下载」分类用的同一批组件（按 [TorrentSettingsScope]
/// 拆开），设置项与设置搜索的落点 id 都不另写一份。
///
/// @design dual
/// 自己只画节标题与布局；分类栏由 [BrowseRailScaffold]、设置行由设置组件按设计系统画。
class BrowseDownloadSettingsPage extends ConsumerStatefulWidget {
  const BrowseDownloadSettingsPage({super.key});

  @override
  ConsumerState<BrowseDownloadSettingsPage> createState() =>
      _BrowseDownloadSettingsPageState();
}

class _BrowseDownloadSettingsPageState
    extends ConsumerState<BrowseDownloadSettingsPage> {
  final ScrollController _scroll = ScrollController();
  final Map<DownloadSettingsCategory, GlobalKey> _anchors =
      <DownloadSettingsCategory, GlobalKey>{
        for (final DownloadSettingsCategory category
            in DownloadSettingsCategory.values)
          category: GlobalKey(),
      };
  DownloadSettingsCategory _selected = DownloadSettingsCategory.backend;

  /// 点左栏触发的滚动正在进行：途中不跟着改选中项。
  bool _jumping = false;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// 某一节的标题滚到浮动页头下沿时的滚动位置；这一节没渲染时为 null。
  double? _offsetOf(DownloadSettingsCategory category, double topInset) {
    final RenderObject? render = _anchors[category]!.currentContext
        ?.findRenderObject();
    if (render == null || !render.attached || !_scroll.hasClients) return null;
    return RenderAbstractViewport.of(
          render,
        ).getOffsetToReveal(render, 0).offset -
        topInset;
  }

  Future<void> _open(
    BuildContext context,
    DownloadSettingsCategory category,
    double topInset,
  ) async {
    setState(() => _selected = category);
    final double? offset = _offsetOf(category, topInset);
    if (offset == null) return;
    final double target = offset.clamp(
      _scroll.position.minScrollExtent,
      _scroll.position.maxScrollExtent,
    );
    final Duration duration = fushiMotionDuration(context, FushiMotion.medium);
    if (duration == Duration.zero) {
      _jumping = true;
      _scroll.jumpTo(target);
      _jumping = false;
      return;
    }
    _jumping = true;
    await _scroll.animateTo(
      target,
      duration: duration,
      curve: FushiMotion.standard,
    );
    _jumping = false;
  }

  void _followScroll(double topInset) {
    if (_jumping) return;
    DownloadSettingsCategory current = DownloadSettingsCategory.backend;
    for (final DownloadSettingsCategory category
        in DownloadSettingsCategory.values) {
      final double? offset = _offsetOf(category, topInset);
      if (offset != null && offset <= _scroll.offset + 48) current = category;
    }
    if (current != _selected) setState(() => _selected = current);
  }

  static String _titleOf(DownloadSettingsCategory category) =>
      switch (category) {
        DownloadSettingsCategory.backend => t.download_settings_backend,
        DownloadSettingsCategory.execution => t.download_settings_execution,
        DownloadSettingsCategory.limits => t.download_settings_limits,
        DownloadSettingsCategory.location => t.download_settings_location,
        DownloadSettingsCategory.trackers => t.download_tracker_section,
        DownloadSettingsCategory.indexers => t.download_settings_indexers,
        DownloadSettingsCategory.advanced =>
          t.settings_downloads_advanced_title,
      };

  static IconData _iconOf(DownloadSettingsCategory category) =>
      switch (category) {
        DownloadSettingsCategory.backend => FushiIcons.download,
        DownloadSettingsCategory.execution => FushiIcons.devices,
        DownloadSettingsCategory.limits => FushiIcons.speed,
        DownloadSettingsCategory.location => FushiIcons.folder,
        DownloadSettingsCategory.trackers => FushiIcons.hub,
        DownloadSettingsCategory.indexers => FushiIcons.cloud,
        DownloadSettingsCategory.advanced => FushiIcons.settings,
      };

  /// 左栏副标题：这一类现在是什么值；说不出一个值的类不写。
  String? _valueOf(
    DownloadSettingsCategory category, {
    required QbConnectionConfig config,
    required String backend,
    required PreferencesRepository prefs,
    required String saveRoot,
  }) => switch (category) {
    DownloadSettingsCategory.backend => torrentBackendLabel(backend),
    DownloadSettingsCategory.execution =>
      prefs.downloadExecutionHostUrl.isEmpty
          ? t.download_target_local
          : Uri.tryParse(prefs.downloadExecutionHostUrl)?.host,
    DownloadSettingsCategory.limits =>
      config.downloadLimitKbps == 0
          ? t.download_settings_unlimited
          : FushiByteFormat.speed(config.downloadLimitKbps * 1024),
    DownloadSettingsCategory.location => saveRoot,
    DownloadSettingsCategory.trackers =>
      config.autoAddTrackerSubscription
          ? Uri.tryParse(config.trackerSubscriptionUrl)?.host
          : null,
    DownloadSettingsCategory.indexers => t.download_settings_indexer_count(
      n: prefs.btSites.length + prefs.videoResourceTorznabConfigs.length,
    ),
    DownloadSettingsCategory.advanced => null,
  };

  Widget _contentOf(DownloadSettingsCategory category) => switch (category) {
    DownloadSettingsCategory.backend => const TorrentSettingsSection(
      scope: TorrentSettingsScope.backend,
    ),
    DownloadSettingsCategory.execution => const TorrentSettingsSection(
      scope: TorrentSettingsScope.execution,
    ),
    DownloadSettingsCategory.limits => const TorrentSettingsSection(
      scope: TorrentSettingsScope.limits,
    ),
    DownloadSettingsCategory.location => const Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        DownloadLocationSection(),
        VideoDownloadResourceSettingsSection(
          scope: VideoDownloadResourceScope.downloadRouting,
        ),
      ],
    ),
    DownloadSettingsCategory.trackers => const TorrentSettingsSection(
      scope: TorrentSettingsScope.trackers,
    ),
    // 索引器 / 字幕来源 / 发现来源住在设置 → 在线服务（第三方凭据一个家），这里留
    // 一条跳转，番剧下载对话框「去设置」落到本页仍能一步到达。
    DownloadSettingsCategory.indexers => AdaptiveSettingsSection(
      children: <Widget>[
        Builder(
          builder: (BuildContext rowContext) => AdaptiveSettingsNavigationRow(
            title: t.settings_destination_services,
            subtitle: t.settings_services_link_subtitle,
            icon: FushiIcons.cloud,
            showIcon: true,
            onTap: () => unawaited(
              Navigator.of(rowContext).push(
                adaptivePageRoute<void>(
                  context: rowContext,
                  builder: (_) => SettingsDetailPage(
                    destination: buildServicesDestination(),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    ),
    DownloadSettingsCategory.advanced => const TorrentSettingsSection(
      scope: TorrentSettingsScope.advanced,
    ),
  };

  @override
  Widget build(BuildContext context) {
    // 「在线服务」分类被 [ModuleId.services] 关掉时索引器这一类不渲染：它指向的设置
    // 分类此刻已从设置页消失，留着就是一条通往不存在页面的死路。
    final bool servicesEnabled = ref.watch(
      appProvider.select(
        (AppModel m) => m.moduleVisibility.isEnabled(ModuleId.services),
      ),
    );
    final PreferencesRepository prefs = ref.watch(
      preferencesRepositoryProvider,
    );
    final DownloadCenter center = ref.watch(downloadCenterProvider);
    final AppModel appModel = ref.read(appProvider);
    final QbConnectionConfig config = currentTorrentConfig(appModel);
    final String backend = config.resolveBackend(
      embeddedSupported: center.full.supportsEmbeddedTorrent,
    );
    final List<DownloadSettingsCategory> categories =
        <DownloadSettingsCategory>[
          for (final DownloadSettingsCategory category
              in DownloadSettingsCategory.values)
            // 限速与做种是内置引擎的设置；外接下载器各管各的。
            if ((category != DownloadSettingsCategory.limits ||
                    backend == QbConnectionConfig.backendEmbedded) &&
                (category != DownloadSettingsCategory.indexers ||
                    servicesEnabled))
              category,
        ];
    return BrowseSubPage(
      title: t.download_settings,
      child: Builder(
        builder: (BuildContext context) {
          // 点左栏要知道正文里的让位高度，正文 build 时记下来。
          double topInset = 0;
          return BrowseRailScaffold(
            focusIdPrefix: 'browse-download-settings-rail',
            sections: <BrowseRailSection>[
              BrowseRailSection(
                id: 'category',
                items: <BrowseRailItem>[
                  for (final DownloadSettingsCategory category in categories)
                    BrowseRailItem(
                      id: category.name,
                      title: _titleOf(category),
                      icon: _iconOf(category),
                      subtitle: _valueOf(
                        category,
                        config: config,
                        backend: backend,
                        prefs: prefs,
                        saveRoot: center.downloadSaveRoot,
                      ),
                      selected: _selected == category,
                      onSelect: () =>
                          unawaited(_open(context, category, topInset)),
                    ),
                ],
              ),
            ],
            child: Builder(
              builder: (BuildContext context) {
                final FushiDesignTokens tokens = FushiDesignTokens.of(context);
                topInset = FushiFloatingChromeInset.of(context) + 8;
                return NotificationListener<ScrollUpdateNotification>(
                  onNotification: (ScrollUpdateNotification notification) {
                    if (notification.depth == 0) _followScroll(topInset);
                    return false;
                  },
                  child: SingleChildScrollView(
                    controller: _scroll,
                    padding: EdgeInsets.fromLTRB(
                      tokens.spacing.page,
                      topInset,
                      tokens.spacing.page,
                      tokens.spacing.page +
                          MediaQuery.paddingOf(context).bottom,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        for (final DownloadSettingsCategory category
                            in categories) ...<Widget>[
                          Padding(
                            key: _anchors[category],
                            padding: EdgeInsets.only(
                              top: category == categories.first ? 0 : 24,
                              bottom: 8,
                            ),
                            child: Semantics(
                              header: true,
                              child: Text(
                                category == DownloadSettingsCategory.backend
                                    ? t.download_backend_title
                                    : _titleOf(category),
                                style: context.fushiType.titleLargeEmphasized,
                              ),
                            ),
                          ),
                          KeyedSubtree(
                            key: ValueKey<String>(
                              'download-settings-${category.name}',
                            ),
                            child: _contentOf(category),
                          ),
                        ],
                      ],
                    ),
                  ),
                );
              },
            ),
          );
        },
      ),
    );
  }
}
