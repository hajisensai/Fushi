import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/models/preferences_repository.dart'
    show PreferencesRepository;
import 'package:fushi/src/media/async_file_existence_cache.dart';
import 'package:fushi/src/utils/adaptive/fushi_page_backdrop.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/focus/fushi_focus_scroll.dart';
import 'package:fushi/src/media/tags/tag_picker_sheet.dart';
import 'package:fushi/src/utils/cover_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/shelf_cover_material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/prefs/pref_providers.dart'
    show activeStatCalendarProvider;
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/media/banner/banner_picker_sheet.dart'
    show BannerPickerTarget, showBannerPickerSheet;
import 'package:fushi/src/media/banner/game_banner_sources.dart'
    show loadGameBannerPickerTarget;
import 'package:fushi/src/media/collections/add_to_collection_dialog.dart';
import 'package:fushi/src/media/detail/item_scrape_detail.dart';
import 'package:fushi/src/media/detail/media_detail_kit.dart';
import 'package:fushi/src/media/detail/media_poster_detail.dart';
import 'package:fushi/src/mining/gal_hook_session_controller.dart';
import 'package:fushi/src/mining/galgame_library.dart';
import 'package:fushi/src/mining/galgame_repository.dart';
import 'package:fushi/src/mining/galgame_scrape_controller.dart';
import 'package:fushi/src/mining/galgame_scrape_dialog.dart';
import 'package:fushi/src/mining/metadata/galgame_metadata_draft.dart';
import 'package:fushi/src/mining/metadata/galgame_metadata_merge.dart';
import 'package:fushi_engine/mining/metadata/galgame_metadata_source.dart';
import 'package:fushi_engine/media/item_scrape/item_scrape_store.dart'
    show ItemScrapeKey;
import 'package:fushi/src/pages/implementations/game_shared.dart'
    show
        galHookAudioBackendLabel,
        galHookSessionPhaseLabel,
        galHookSessionRunsGame,
        openGameCaptureWorkbench;
import 'package:fushi/src/pages/implementations/games_library_page.dart'
    show
        formatGalgameDate,
        galgamePlayStatusLabel,
        isGameCollectionMemberVisible;
import 'package:fushi/src/pages/implementations/tag_filter_sheet.dart'
    show allTagsProvider, filteredGameIdsProvider, gameTagMapProvider;
import 'package:fushi/src/mining/gal_mining_settings.dart';
import 'package:fushi/src/pages/implementations/games/galgame_detail_route.dart'
    show galgameCoverFlightShuttle, galgameCoverHeroTag;
import 'package:fushi/src/pages/implementations/galgame_mining_overrides_section.dart';
import 'package:fushi/src/stats/stat_window.dart';
import 'package:fushi/src/pages/implementations/stat_charts.dart';
import 'package:fushi/src/pages/implementations/stat_chart_entrance.dart';
import 'package:fushi/src/pages/implementations/stat_shared.dart'
    show formatStatSessionRange, formatStatTime, statDayDataSignature;
import 'package:fushi_engine/utils/misc/fushi_time_format.dart';
import 'package:fushi/src/pages/fushi_page_placeholders.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/media/links/media_link_entries.dart'
    show MediaLinkEntry;
import 'package:fushi/src/media/links/media_link_inference_host.dart'
    show mediaLinkInferCallback;
import 'package:fushi/src/media/links/media_link_opener.dart'
    show mediaLinkRemoteVideoSources, mediaLinkSearchAction, openMediaLinkEntry;
import 'package:fushi/src/media/links/media_links_section.dart'
    show MediaLinksSection;
import 'package:fushi/src/media/people/person_entry_sections.dart'
    show GameVoiceCastSection;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show shellRedesignActive;
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_section_title.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_bars.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/components/shelf_card_widgets.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/components/fushi_text_selection.dart';

/// galgame 详情页（契约 §4.2）：头部常驻 + 统计 / 简介 / 编辑三个 tab。
///
/// 由游戏库页长按/右键菜单 push 进来（卡片点击仍是启动游戏）。数据全部走
/// [GalgameRepository]：条目本身读缓存，会话流水与每日聚合按需查 DB。
/// 启动按钮不自带启动逻辑——[onLaunch] 由库页传入，复用那边带再入守卫的
/// `_launchGame`，避免两处各写一套 helper 确认 / 注入流程。
/// 详情页「编辑」tab 的下标（文本处理 / 制卡覆盖都在这里；菜单的「文本 Hook 与
/// 制卡」工作台入口直达它）。
const int kGalgameDetailEditTab = 2;

class GalgameDetailPage extends ConsumerStatefulWidget {
  const GalgameDetailPage({
    required this.gameId,
    super.key,
    this.initialTab = 0,
    this.onLaunch,
    this.coverHeroTag,
  });

  /// `galgames.id`。
  final String gameId;

  /// 初始 tab（0=统计 / 1=简介 / 2=编辑）。库页「刮削元数据」直接落编辑 tab。
  final int initialTab;

  /// 启动游戏（null = 不显示启动按钮，如非 Windows 或独立打开）。
  final VoidCallback? onLaunch;

  /// 非 null = 封面挂同 tag 的 [Hero]，与发起放大的游戏首页首块封面配对飞行
  /// （[galgameCoverHeroTag]，GA24）。别处打开详情不传：首页常驻在 IndexedStack
  /// 里，藏着的首块封面也会被 HeroController 收集，不传才不会凭空飞一段。
  final String? coverHeroTag;

  @override
  ConsumerState<GalgameDetailPage> createState() => _GalgameDetailPageState();
}

class _GalgameDetailPageState extends ConsumerState<GalgameDetailPage>
    with
        SingleTickerProviderStateMixin,
        FushiPagePlaceholders<GalgameDetailPage>,
        StateResourceScope<GalgameDetailPage> {
  late final AppModel _appModel = ref.read(appProvider);
  late final GalgameRepository _repo = _appModel.galgameRepo;
  late final TabController _tabs = TabController(
    length: 3,
    vsync: this,
    initialIndex: widget.initialTab.clamp(0, 2),
  );

  GalgameEntry? _game;
  List<GalgameSessionRow> _sessions = const <GalgameSessionRow>[];
  List<GalgameSourceRow> _sources = const <GalgameSourceRow>[];

  /// 每日时长柱的时间窗口天数（含当天）：[_kRangeOptions] 两档，默认 14（设计稿
  /// 「近 14 天每日时长」）。
  int _rangeDays = 14;

  /// 每日时长柱可选的时间窗口。
  static const List<int> _kRangeOptions = <int>[14, 30];

  /// 当前时间窗口的每日秒数（dateKey → 秒）。
  Map<String, int> _dailyRange = const <String, int>{};

  /// 今日秒数（与 [_rangeDays] 无关，单独查一天）。
  int _todaySeconds = 0;

  /// 头部标签区本地选中集合（选中态 filled primary，对齐 ReinaManager）。
  final Set<String> _selectedTags = <String>{};

  /// 头部标签区是否展开（超过 [_kTagLimit] 时折叠，展开显示全部）。
  bool _tagsExpanded = false;

  /// 折叠前展示的标签上限（契约 §2）。
  static const int _kTagLimit = 40;

  /// 本游戏挂的共享用户标签，与 bgm/vndb 元数据标签分开。
  List<BookTagRow> _userTags = const <BookTagRow>[];

  /// 单条目刮削附加数据（v161 `item_scrape_meta` + `item_images`）：横版背景 /
  /// 艺术字进 hero，资料行只补游戏合并资料里缺的简介 / 评分。
  ItemScrapeDetail _scrapeDetail = ItemScrapeDetail.empty;

  bool _loading = true;

  @override
  void initState() {
    super.initState();
    listenTo(LocalCoverPresence.instance, _onCoverPresence);
    unawaited(_load());
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  /// 封面文件缺失是后台探到的：探到后换成无封面版式。
  void _onCoverPresence() {
    if (mounted) setState(() {});
  }

  Future<void> _load() async {
    final GalgameEntry? game =
        _repo.byId(widget.gameId) ??
        (await _repo.load())
            .where((GalgameEntry g) => g.id == widget.gameId)
            .firstOrNull;
    if (game == null) {
      if (!mounted) return;
      setState(() {
        _game = null;
        _loading = false;
      });
      return;
    }
    final List<GalgameSessionRow> sessions = await _repo.sessions(game.id);
    final List<GalgameSourceRow> sources = await _repo.sourcesOf(game.id);
    final List<BookTagRow> userTags = await _appModel.database.getTagsForGame(
      game.id,
    );
    final ItemScrapeDetail scrapeDetail = await ItemScrapeDetail.load(
      _appModel.database,
      ItemScrapeKey(MediaKind.game, game.id),
    );
    final Map<String, int> daily = await _loadRange(game.id, _rangeDays);
    // 会话行的 dateKey 是统计日（BUG-5700），「今日」也按统计日取。
    final String todayKey = StatWindow(
      DateTime.now(),
      ref.read(activeStatCalendarProvider),
    ).todayKey;
    final Map<String, int> today = await _repo.dailySeconds(
      game.id,
      fromDateKey: todayKey,
      toDateKey: todayKey,
    );
    if (!mounted) return;
    setState(() {
      _game = game;
      _sessions = sessions;
      _sources = sources;
      _userTags = userTags;
      _scrapeDetail = scrapeDetail;
      _dailyRange = daily;
      _todaySeconds = today[todayKey] ?? 0;
      _loading = false;
    });
  }

  /// 查最近 [days] 个统计日（含今日）的每日秒数。
  Future<Map<String, int>> _loadRange(String gameId, int days) {
    final List<String> keys = StatWindow(
      DateTime.now(),
      ref.read(activeStatCalendarProvider),
    ).lastDayKeys(days);
    return _repo.dailySeconds(
      gameId,
      fromDateKey: keys.first,
      toDateKey: keys.last,
    );
  }

  /// 切换每日时长柱的时间窗口（[_kRangeOptions]）。
  Future<void> _setRange(int days) async {
    final GalgameEntry? game = _game;
    if (game == null || days == _rangeDays) return;
    final Map<String, int> daily = await _loadRange(game.id, days);
    if (!mounted) return;
    setState(() {
      _rangeDays = days;
      _dailyRange = daily;
    });
  }

  /// 头部标签点击：本地选中态切换（对齐 ReinaManager 的可选标签）。
  void _toggleTag(String tag) {
    setState(() {
      if (!_selectedTags.remove(tag)) _selectedTags.add(tag);
    });
  }

  /// 删除单条游玩会话。
  ///
  /// 2026-10 体验优化：原先垃圾桶一点即删、不可撤销，会话又直接参与总时长 /
  /// 每日折线统计，误触就丢数据——先确认（标出是哪一次），删完给 Toast。
  Future<void> _deleteSession(GalgameSessionRow row) async {
    final bool confirmed = await showFushiConfirmDialog(
      context: context,
      title: t.game_stat_delete_session,
      message:
          '${formatGalgameSessionRange(row)}'
          ' · ${formatStatTime(row.durationSeconds * 1000)}',
      icon: FushiIcons.delete,
      confirmLabel: t.dialog_delete,
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    await _repo.deleteSession(row.id);
    await _load();
    if (!mounted) return;
    FushiToast.show(msg: t.storage_entry_delete_done);
  }

  /// 「加入合集」：mediaType=[MediaKind.game]、entryKey=`galgames.id`（本机局域
  /// 身份），与库页卡片菜单同一 DAO 路径；成员数与游戏库同一可见判据
  /// （[isGameCollectionMemberVisible]，BUG-3361 跨域补漏）。
  Future<void> _addToCollection(GalgameEntry game) async {
    await showAddToCollectionDialog(
      context: context,
      database: _appModel.database,
      mediaType: MediaKind.game,
      entryKey: game.id,
      defaultNewName: game.displayName,
      isMemberVisible: (String mediaType, String entryKey) =>
          isGameCollectionMemberVisible(
            games: _repo.games,
            mediaType: mediaType,
            entryKey: entryKey,
          ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final GalgameEntry? game = _game;
    final bool redesign = shellRedesignActive(context);
    if (_loading) {
      return _stateScaffold(context, redesign: redesign, body: buildLoading());
    }
    if (game == null) {
      return _stateScaffold(
        context,
        redesign: redesign,
        body: Center(
          child: FushiPlaceholderMessage(
            icon: FushiIcons.games,
            message: t.game_detail_missing,
          ),
        ),
      );
    }
    if (redesign) return _buildPosterPage(context, game);
    // 背景铺到窗口顶端：hero 的模糊 key art / 色晕从 y = 0 画起，浮动顶栏只是
    // 几颗胶囊。曾经正文从顶栏下沿开始，hero 背景（左上角散开的色晕）在栏
    // 下沿被齐刷刷切出一块发白的矩形色区（2026-10-06 用户截图）。hero 自己按
    // MediaQuery 顶部 padding 让开顶栏；页签与正文不再让。
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: FushiAppBar(
        title: Text(
          game.displayName,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: <Widget>[_addToCollectionAction(game)],
      ),
      // 与其它作品详情页同一套骨架（[MediaDetailLayout]）：窄屏 hero 在顶、页签
      // 吃掉剩余高度；横屏 / 宽屏两栏，左栏 hero、右栏页签。
      body: MediaDetailLayout(
        backdrop: _scrapeDetail.backdrop ?? _coverImage(game),
        header: _buildHero(context, game),
        body: Column(
          children: <Widget>[
            // 页签轨道与正文同一条页边（trackInset: 0，轨道不再自己多缩 12）。
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: FushiDesignTokens.of(context).spacing.page,
              ),
              child: FushiTabBar(
                controller: _tabs,
                trackInset: 0,
                tabs: <Widget>[
                  Tab(text: t.game_detail_tab_stats),
                  Tab(text: t.game_detail_tab_summary),
                  Tab(text: t.game_detail_tab_edit),
                ],
              ),
            ),
            Expanded(
              child: TabBarView(
                controller: _tabs,
                children: <Widget>[
                  _buildStatsTab(context, game),
                  _buildSummaryTab(context, game),
                  _GalgameEditTab(game: game, repo: _repo, onSaved: _load),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 「加入合集」页头动作：与库页卡片菜单同一入口语义（mediaType='game'，
  /// entryKey=galgames.id），落库同走 addToCollection DAO；库页返回后 _reload
  /// 刷新分组。两种版式（浮动顶栏 / 海报面板裸图标页头）共用。
  ///
  /// 页头动作用 [FushiIconButton]：放不下时才收得进「⋯」（BUG-5471）。
  Widget _addToCollectionAction(GalgameEntry game) => FushiIconButton(
    key: const ValueKey<String>('galgame_detail_add_to_collection'),
    tooltip: t.add_to_collection,
    icon: FushiIcons.collection,
    onTap: () => unawaited(_addToCollection(game)),
  );

  /// 加载中 / 找不到条目的页面外壳：重设计外壳下与加载完成后同一个裸图标页头
  /// （[MediaPosterDetailChrome]），顶栏不在加载完成时跳一下；墨水屏照旧挂
  /// [FushiAppBar]。
  Widget _stateScaffold(
    BuildContext context, {
    required bool redesign,
    required Widget body,
  }) {
    if (!redesign) return Scaffold(appBar: FushiAppBar(), body: body);
    return Scaffold(
      backgroundColor: fushiPageBackgroundColor(context),
      body: MediaPosterDetailChrome(child: body),
    );
  }

  /// 重设计外壳：海报面板版式（与漫画系列 / 视频作品详情同一套，见
  /// media_poster_detail.dart）。封面取色铺满整页，封面作斜放海报、同时重模糊
  /// 垫背景带（游戏没有横版 key art 字段）；标题 / 开发商在海报旁，状态 / 累计
  /// 游玩 / 发行日 / 评分进信息胶囊；「启动游戏」是主按钮（滚出视口后右下角
  /// 悬浮按钮接上）。页签与三个 tab 的内容接在 hero 下面、同一条滚动里（不再是
  /// 定高 TabBarView：tab 内容跟 hero 一起滚）。
  Widget _buildPosterPage(BuildContext context, GalgameEntry game) {
    final ImageProvider? cover = _coverImage(game);
    final VoidCallback? onLaunch = widget.onLaunch;
    return Scaffold(
      backgroundColor: fushiPageBackgroundColor(context),
      body: MediaPosterDetailTheme(
        image: cover,
        fallbackKey: game.displayName,
        child: MediaPosterDetailChrome(
          title: game.displayName,
          actions: <Widget>[_addToCollectionAction(game)],
          child: FushiEntranceScope(
            child: MediaPosterDetailLayout(
              bottomPadding: FushiDesignTokens.of(context).spacing.page,
              fab: onLaunch == null
                  ? null
                  : MediaDetailResumeFab(
                      buttonKey: const ValueKey<String>(
                        'galgame_detail_launch_fab',
                      ),
                      watching: false,
                      started: game.lastPlayedMs > 0,
                      labelOverride: t.game_launch,
                      icon: FushiIcons.play,
                      onPressed: onLaunch,
                    ),
              header: _buildPosterHero(context, game, cover),
              slivers: _buildPosterTabSlivers(context, game),
            ),
          ),
        ),
      ),
    );
  }

  /// 海报面板 hero：数据与 [_buildHero] 同源（同一个封面 / 开发商 / 状态 / 评分 /
  /// 主按钮 / 「⋯」），只换视觉；标题与开发商仍可选择复制、沿用原 key。
  Widget _buildPosterHero(
    BuildContext context,
    GalgameEntry game,
    ImageProvider? cover,
  ) {
    final String? release = game.effectiveReleaseDate;
    final ItemScrapeMetaRow? scrape = _scrapeDetail.meta;
    return MediaPosterDetailHero(
      title: game.displayName,
      titleKey: const ValueKey<String>('galgame-hero-title'),
      originalTitle: game.developer,
      originalTitleKey: const ValueKey<String>('galgame-hero-developer'),
      selectableHeading: true,
      poster: SizedBox.expand(child: _buildCover(context, game)),
      posterImage: cover,
      backdrop: _scrapeDetail.backdrop,
      backdropFallback: cover,
      logo: _scrapeDetail.logo,
      logoSemanticsName: game.displayName,
      pills: <MediaDetailChip>[
        MediaDetailChip(
          galgamePlayStatusLabel(game.playStatus),
          icon: FushiIcons.games,
          tone: MediaDetailChipTone.primary,
        ),
        if (game.totalPlaySeconds > 0)
          MediaDetailChip(
            formatStatTime(game.totalPlaySeconds * 1000),
            icon: FushiIcons.timer,
          ),
        if (release != null) MediaDetailChip(release),
        if (game.siteScore != null)
          MediaDetailChip(
            '${t.game_site_score} ${game.siteScore!.toStringAsFixed(1)}',
          )
        else if (scrape?.rating case final double rating when rating > 0)
          MediaDetailChip('${t.game_site_score} ${rating.toStringAsFixed(1)}'),
        if (game.userRating != null)
          MediaDetailChip(
            '${t.game_user_rating} ${game.userRating!.toStringAsFixed(1)}',
          ),
      ],
      summary:
          _displaySummary(game.metadata.summary) ??
          _displaySummary(scrape?.summary),
      summaryKey: const ValueKey<String>('galgame-hero-summary'),
      primaryAction: _primaryAction(game),
      secondaryActions: _secondaryActions(game),
      more: _moreButton(game),
    );
  }

  /// 页签轨道（海报面板版式）：「⋯ › 编辑」切 tab 时滚到它。
  final GlobalKey _posterTabsKey = GlobalKey(debugLabel: 'galgame-poster-tabs');

  /// 切到第 [index] 个 tab。海报面板版式下 tab 内容接在 hero 下面，可能在视口
  /// 外，顺手把页签滚进视口（否则「⋯ › 编辑」点了看不到变化）。
  void _showTab(int index) {
    _tabs.animateTo(index);
    final BuildContext? tabs = _posterTabsKey.currentContext;
    if (tabs == null) return;
    unawaited(
      // 程序化滚动只走 [FushiFocusScroll] 这一个实现者（守卫
      // focus_architecture_static_test）。顶对齐 = 原 ensureVisible 默认。
      FushiFocusScroll.ensureVisible(
        tabs,
        alignment: 0,
        duration: fushiMotionDuration(context, FushiMotion.medium),
        curve: FushiMotion.standard,
      ),
    );
  }

  /// hero 下面的页签 + 当前 tab 内容（海报面板版式）。内容不懒建（与原 tab 里
  /// 的 ListView 一样每段都是整块 widget），切 tab 时整段错峰重新入场。
  List<Widget> _buildPosterTabSlivers(BuildContext context, GalgameEntry game) {
    final double page = FushiDesignTokens.of(context).spacing.page;
    return <Widget>[
      SliverToBoxAdapter(
        child: Padding(
          key: _posterTabsKey,
          padding: EdgeInsets.fromLTRB(page, 8, page, 0),
          child: FushiTabBar(
            controller: _tabs,
            trackInset: 0,
            tabs: <Widget>[
              Tab(text: t.game_detail_tab_stats),
              Tab(text: t.game_detail_tab_summary),
              Tab(text: t.game_detail_tab_edit),
            ],
          ),
        ),
      ),
      ListenableBuilder(
        listenable: _tabs,
        builder: (BuildContext context, Widget? _) {
          final int index = _tabs.index;
          final Widget content = switch (index) {
            0 => _sectionColumn(_statsSections(context, game), gap: 0),
            1 => _sectionColumn(_summarySections(context, game), gap: 12),
            _ => _GalgameEditTab(
              game: game,
              repo: _repo,
              onSaved: _load,
              inline: true,
            ),
          };
          return SliverPadding(
            padding: EdgeInsets.fromLTRB(page, 12, page, 0),
            sliver: SliverToBoxAdapter(
              child: FushiEntranceScope(
                key: ValueKey<int>(index),
                child: content,
              ),
            ),
          );
        },
      ),
    ];
  }

  /// 把 tab 的分段排成一列并错峰入场（海报面板版式；原版式是 ListView）。
  Widget _sectionColumn(List<Widget> sections, {required double gap}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (int i = 0; i < sections.length; i++)
          Padding(
            padding: EdgeInsets.only(top: i == 0 ? 0 : gap),
            child: FushiStaggeredEntrance(index: i, child: sections[i]),
          ),
      ],
    );
  }

  /// 本地封面文件（两栏时垫在整页背景里）；没有 / 不存在为 null。
  ImageProvider? _coverImage(GalgameEntry game) =>
      presentCoverImage(game.coverPath);

  /// Hero 头：与其它作品详情页同一套紧凑排法（[MediaDetailCompactHero]）——小封面
  /// 旁放标题 / 开发商 / 状态·发行日·评分胶囊，按钮组（大号主按钮「启动游戏」+
  /// 次按钮「管理标签」+ 更多）与两行简介占满整宽。单列时自己画模糊 key art
  /// 背景（MD3 再叠一层 primaryContainer 色晕，墨水屏不画）；两栏左栏里背景由
  /// [MediaDetailLayout] 铺在整页后面。
  Widget _buildHero(BuildContext context, GalgameEntry game) {
    final String? summary = _displaySummary(game.metadata.summary);
    final Widget content = Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        MediaDetailLayout.heroTopInset(context) + 12,
        16,
        12,
      ),
      child: MediaDetailCompactHero(
        cover: _buildCover(context, game),
        // 与游戏库同一个透明卡盒（1:1.6）；比原 3:4 稍高，紧凑 hero 的封面行
        // 顶对齐、高度随内容，不撑破排版。
        coverAspectRatio: kShelfGameCaseAspectRatio,
        coverMaterial: ShelfCoverMaterial.gameCase,
        heading: _heroInfo(context, game),
        actions: _heroActions(context, game),
        footer: summary == null || summary.isEmpty
            ? null
            : MediaDetailSynopsis(
                key: const ValueKey<String>('galgame-hero-summary'),
                text: summary,
                selectable: true,
              ),
      ),
    );
    if (MediaDetailLayout.isSidePane(context)) return content;
    return Stack(
      children: <Widget>[
        Positioned.fill(child: _heroBackdrop(context, game)),
        content,
      ],
    );
  }

  /// Hero 背景：模糊封面（淡入）+ 融进页面底的渐变。树结构恒定——无封面 / 墨水屏
  /// 只把不透明度压到 0，不增删层。
  Widget _heroBackdrop(BuildContext context, GalgameEntry game) {
    final Color page = fushiOpaquePageColor(context);
    final String? cover = game.coverPath;
    final bool show =
        !isEinkTheme(context) && LocalCoverPresence.instance.mayExist(cover);
    final bool dark = Theme.of(context).brightness == Brightness.dark;
    // M3E 饱和色晕：Material 设计系统在模糊 key art 上再叠一层 primaryContainer
    // 从左上角散开的径向色块（无封面时它就是 hero 的底色）；Apple / 墨水屏透明。
    // 只换颜色不增删层，树结构恒定。
    final _HeroTintStyle tint = _HeroTintStyle.of(context, dark: dark);
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: Alignment.topLeft,
              radius: 1.4,
              colors: <Color>[tint.center, tint.middle, Colors.transparent],
              stops: const <double>[0, 0.55, 1],
            ),
          ),
        ),
        TweenAnimationBuilder<double>(
          tween: Tween<double>(begin: 0, end: show ? 1 : 0),
          duration: fushiMotionDuration(context, FushiMotion.long),
          curve: FushiMotion.enter,
          builder: (BuildContext context, double value, Widget? child) =>
              Opacity(opacity: value * (dark ? 0.6 : 0.5), child: child),
          child: ClipRect(
            child: ImageFiltered(
              imageFilter: ui.ImageFilter.blur(sigmaX: 40, sigmaY: 40),
              child: show
                  ? ShelfFileCover(
                      path: cover!,
                      placeholder: const SizedBox.shrink(),
                    )
                  : const SizedBox.shrink(),
            ),
          ),
        ),
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: <Color>[
                page.withValues(alpha: 0.15),
                page.withValues(alpha: 0.7),
                page,
              ],
              stops: const <double>[0, 0.62, 1],
            ),
          ),
        ),
      ],
    );
  }

  /// Hero 封面旁的信息：标题 + 开发商 + 胶囊行（状态 / 发行日 / 站点评分 / 我的
  /// 评分）。
  Widget _heroInfo(BuildContext context, GalgameEntry game) {
    final ThemeData theme = Theme.of(context);
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final String? developer = game.developer;
    final String? release = game.effectiveReleaseDate;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        // 标题 / 开发商是刮削来的资料，要能复制去编辑 tab（反馈 2DmrXg-wtD）。
        FushiSelectableText(
          game.displayName,
          key: const ValueKey<String>('galgame-hero-title'),
          style: MediaDetailCompactHero.titleStyleOf(context),
          maxLines: 2,
        ),
        if (developer != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: FushiSelectableText(
              developer,
              key: const ValueKey<String>('galgame-hero-developer'),
              maxLines: 1,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: tokens.surfaces.onVariant,
              ),
            ),
          ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: <Widget>[
            FushiTagChip(
              label: galgamePlayStatusLabel(game.playStatus),
              selected: true,
            ),
            if (release != null) FushiTagChip(label: release),
            ..._scoreChips(game),
          ],
        ),
      ],
    );
  }

  /// Hero 按钮组（共享 [MediaDetailActionBar]）：主按钮「启动游戏」（有
  /// [GalgameDetailPage.onLaunch] 时，否则「管理标签」顶上）+ 次按钮「管理标签」+
  /// 更多（刮削元数据 / 编辑 / 加入合集，放得下就平铺）。
  Widget _heroActions(BuildContext context, GalgameEntry game) {
    return MediaDetailActionBar(
      primary: _primaryAction(game),
      secondary: _secondaryActions(game),
      more: _moreButton(game),
    );
  }

  /// 主按钮：「启动游戏」（有 [GalgameDetailPage.onLaunch] 时），否则「管理标签」
  /// 顶上。两种版式共用。
  Widget _primaryAction(GalgameEntry game) {
    final VoidCallback? onLaunch = widget.onLaunch;
    return onLaunch != null
        ? MediaDetailPrimaryButton(
            buttonKey: const ValueKey<String>('galgame_detail_launch'),
            icon: FushiIcons.play,
            label: t.game_launch,
            onPressed: onLaunch,
          )
        : MediaDetailPrimaryButton(
            icon: FushiIcons.tag,
            label: t.tag_manage,
            onPressed: () => unawaited(_editUserTags(game)),
          );
  }

  /// 次按钮：有启动按钮时「管理标签」退到这里。
  List<Widget> _secondaryActions(GalgameEntry game) => <Widget>[
    if (widget.onLaunch != null)
      MediaDetailSecondaryButton(
        icon: FushiIcons.tag,
        label: t.tag_manage,
        onPressed: () => unawaited(_editUserTags(game)),
      ),
  ];

  /// 「⋯」：刮削元数据 / 编辑 / 加入合集。
  Widget _moreButton(GalgameEntry game) {
    return MediaDetailMoreButton(
      buttonKey: const ValueKey<String>('galgame_detail_more'),
      tooltip: t.common_more_actions,
      items: <MediaDetailMenuItem>[
        MediaDetailMenuItem(
          icon: FushiIcons.cloudDownload,
          label: t.game_scrape,
          onSelected: () => unawaited(_scrapeFromHero(game)),
        ),
        MediaDetailMenuItem(
          key: const ValueKey<String>('galgame_detail_banner'),
          icon: FushiIcons.image,
          label: t.media_banner_action,
          enabled: !_bannerOpen,
          onSelected: () => unawaited(_openBanner(game)),
        ),
        MediaDetailMenuItem(
          icon: FushiIcons.edit,
          label: t.game_detail_tab_edit,
          onSelected: () => _showTab(2),
        ),
        MediaDetailMenuItem(
          icon: FushiIcons.collection,
          label: t.add_to_collection,
          onSelected: () => unawaited(_addToCollection(game)),
        ),
      ],
    );
  }

  bool _bannerOpen = false;

  /// Hero「更多 › 横幅…」：给游戏挑横版背景（`item_images`，用户选的上来源锁，之后
  /// 的游戏刮削不覆盖）。在线来源跟刮削同一道「在线服务」模块门。
  Future<void> _openBanner(GalgameEntry game) async {
    if (_bannerOpen) return;
    setState(() => _bannerOpen = true);
    try {
      final BannerPickerTarget target = await loadGameBannerPickerTarget(
        db: _appModel.database,
        gameId: game.id,
        onlineEnabled: _appModel.moduleVisibility.isEnabled(ModuleId.services),
      );
      if (!mounted) return;
      final bool changed = await showBannerPickerSheet(
        context: context,
        target: target,
      );
      if (changed && mounted) await _load();
    } finally {
      if (mounted) setState(() => _bannerOpen = false);
    }
  }

  /// Hero「更多 › 刮削元数据」：与编辑 tab、库页卡菜单同一个统一刮削弹窗。
  Future<void> _scrapeFromHero(GalgameEntry game) async {
    final bool applied = await showGalgameScrapeDialog(
      context: context,
      game: game,
      repo: _repo,
    );
    if (!applied || !mounted) return;
    await _load();
  }

  /// 详情页内容分组：分组标题 + 内容层卡片（[FushiCard]：MD3 surfaceContainerLow
  /// 16 圆角的 tonal 卡 / Apple secondarySystemGroupedBackground 的 inset grouped
  /// 底）。两套设计系统同一棵树。
  Widget _sectionCard(
    BuildContext context, {
    required Widget child,
    String? title,
    Widget? trailing,
    EdgeInsetsGeometry padding = const EdgeInsets.all(16),
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (title != null)
          FushiSectionTitle(
            title,
            trailing: trailing,
            padding: const EdgeInsets.fromLTRB(4, 20, 4, 8),
          ),
        FushiCard(padding: padding, child: child),
      ],
    );
  }

  Widget _userTagsCell(BuildContext context, GalgameEntry game) {
    return _metaCell(
      context,
      t.game_user_tags_title,
      Wrap(
        spacing: 6,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: <Widget>[
          for (final BookTagRow tag in _userTags)
            FushiTagChip(
              label: tag.name,
              color: Color(tag.colorValue),
              tone: FushiTagChipTone.surface,
            ),
          FushiActionChip(
            label: t.tag_manage,
            icon: FushiIcons.tag,
            onPressed: () => unawaited(_editUserTags(game)),
          ),
        ],
      ),
    );
  }

  Future<void> _editUserTags(GalgameEntry game) async {
    await showTagPicker(
      context,
      targets: TagTargets(
        media: <MediaRef>[MediaRef(kind: MediaKind.game, entryKey: game.id)],
      ),
    );
    if (!mounted) return;
    final List<BookTagRow> tags = await _appModel.database.getTagsForGame(
      game.id,
    );
    if (!mounted) return;
    setState(() => _userTags = tags);
    ref.invalidate(allTagsProvider);
    ref.invalidate(gameTagMapProvider);
    ref.invalidate(filteredGameIdsProvider);
  }

  /// 元信息网格：每项「粗体 label + 下方 value」，flex-wrap（契约 §2）。
  Widget _metaGrid(BuildContext context, GalgameEntry game) {
    final GalgameMetadataDraft meta = game.metadata;
    final List<Widget> cells = <Widget>[
      if (_sources.isNotEmpty)
        _metaCell(context, t.game_meta_source, _sourceChips(context)),
      if (game.developer != null)
        _metaCell(
          context,
          t.game_edit_developer,
          FushiTagChip(label: game.developer!),
        ),
      if (game.effectiveReleaseDate != null)
        _metaTextCell(
          context,
          t.game_summary_release_date,
          game.effectiveReleaseDate!,
        ),
      _metaTextCell(
        context,
        t.game_meta_added,
        formatGalgameDate(game.addedAt),
      ),
      if (meta.averageHours != null)
        _metaTextCell(
          context,
          t.game_summary_average_hours,
          '${meta.averageHours!.toStringAsFixed(1)} h',
        ),
      if (meta.rank != null)
        _metaTextCell(context, t.game_meta_ranking, '#${meta.rank}'),
      _userTagsCell(context, game),
    ];
    return Wrap(runSpacing: 4, children: cells);
  }

  /// 一个「粗体 label + 值 widget」的网格单元。
  Widget _metaCell(BuildContext context, String label, Widget value) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Padding(
      padding: const EdgeInsets.only(right: 24, bottom: 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            label,
            style: tokens.type.metadata.copyWith(
              fontWeight: FontWeight.w700,
              color: tokens.surfaces.onSurface,
            ),
          ),
          const SizedBox(height: 2),
          value,
        ],
      ),
    );
  }

  /// 文本值的网格单元（值可选择复制，与简介 tab 的 `_summarySection` 一致）。
  Widget _metaTextCell(BuildContext context, String label, String value) {
    final ThemeData theme = Theme.of(context);
    return _metaCell(
      context,
      label,
      FushiSelectableText(value, style: theme.textTheme.bodyMedium),
    );
  }

  /// 数据来源 chips：可点者用 [FushiActionChip] 开外链，无链回落展示 chip。
  Widget _sourceChips(BuildContext context) {
    return Wrap(
      spacing: 6,
      runSpacing: 4,
      children: <Widget>[
        for (final GalgameSourceRow row in _sources)
          () {
            final String label =
                GalgameMetadataSource.fromKey(row.source)?.label ?? row.source;
            final String? url = GalgameScrapeController.instance.pageUrlOf(row);
            if (url == null) return FushiTagChip(label: label);
            return FushiActionChip(
              label: label,
              icon: FushiIcons.openInNew,
              onPressed: () => unawaited(_openUrl(url)),
            );
          }(),
      ],
    );
  }

  /// 评分胶囊：`站点 X.X`（默认）+ `我的 X.X`（选中态），放进 Hero 胶囊行。
  List<Widget> _scoreChips(GalgameEntry game) {
    return <Widget>[
      if (game.siteScore != null)
        FushiTagChip(
          label: '${t.game_site_score} ${game.siteScore!.toStringAsFixed(1)}',
        ),
      if (game.userRating != null)
        FushiTagChip(
          label: '${t.game_user_rating} ${game.userRating!.toStringAsFixed(1)}',
          selected: true,
        ),
    ];
  }

  /// 标签区（契约 §2）：标题行（"游戏标签" + 选中计数 + 清空）+ flex-wrap 标签
  /// chips（选中态 filled primary），上限 [_kTagLimit] + 展开/折叠。
  Widget _tagsSection(BuildContext context, GalgameEntry game) {
    final List<String> tags = game.tags;
    if (tags.isEmpty) return const SizedBox.shrink();
    final ThemeData theme = Theme.of(context);
    final bool overflowing = tags.length > _kTagLimit;
    final List<String> shown = (overflowing && !_tagsExpanded)
        ? tags.sublist(0, _kTagLimit)
        : tags;
    return Padding(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text(
                _selectedTags.isEmpty
                    ? t.game_tags_title
                    : '${t.game_tags_title} · ${_selectedTags.length}',
                style: theme.textTheme.titleSmall,
              ),
              const Spacer(),
              if (_selectedTags.isNotEmpty)
                FushiActionChip(
                  label: t.game_tags_clear,
                  icon: FushiIcons.close,
                  onPressed: () => setState(_selectedTags.clear),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: <Widget>[
              for (final String tag in shown)
                FushiTagChip(
                  label: tag,
                  tone: FushiTagChipTone.surface,
                  selected: _selectedTags.contains(tag),
                  onTap: () => _toggleTag(tag),
                ),
            ],
          ),
          if (overflowing)
            Align(
              alignment: Alignment.centerLeft,
              child: FushiTextButton.icon(
                onPressed: () => setState(() => _tagsExpanded = !_tagsExpanded),
                icon: FushiIcon(
                  _tagsExpanded ? FushiIcons.expandLess : FushiIcons.expandMore,
                ),
                label: Text(
                  _tagsExpanded
                      ? t.collection_collapse
                      : '${t.collection_expand} +${tags.length - _kTagLimit}',
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 已绑定的 VNDB VN id（配音表的取数键）；没绑 VNDB 返回 null。
  static String? _vndbIdOf(List<GalgameSourceRow> sources) {
    for (final GalgameSourceRow row in sources) {
      if (row.source != GalgameMetadataSource.vndb.key) continue;
      final String? id = row.externalId?.trim();
      if (id != null && id.isNotEmpty) return id;
    }
    return null;
  }

  Future<void> _openUrl(String url) async {
    final Uri? uri = Uri.tryParse(url);
    if (uri == null) return;
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  /// 封面：有 coverPath 且文件存在则经 [ShelfFileCover] 降采样加载（BUG-959 同类，
  /// 裸 Image.file 整帧解码包装图撑爆 ImageCache），否则共享占位件
  /// [ShelfCoverPlaceholder]（保持原 overlay 底色 + 手柄图标 40）。
  Widget _buildCover(BuildContext context, GalgameEntry game) {
    final Widget placeholder = ShelfCoverPlaceholder(
      icon: FushiIcons.games,
      iconSize: 40,
      backgroundColor: FushiDesignTokens.of(context).surfaces.overlay,
    );
    final String? cover = game.coverPath;
    final Widget art = LocalCoverPresence.instance.mayExist(cover)
        ? ShelfFileCover(path: cover!, placeholder: placeholder)
        : placeholder;
    final String? heroTag = widget.coverHeroTag;
    if (heroTag == null) return art;
    return Hero(
      tag: heroTag,
      flightShuttleBuilder: galgameCoverFlightShuttle,
      child: art,
    );
  }

  // ── 统计 tab ───────────────────────────────────────────────────────────

  /// 统计 tab（设计稿「游戏 · 详情 · 统计页签」GA8）：Hook 卡（只在运行中、
  /// Windows）→ 总时长块（大数字 + 每日时长柱）→ 会话 / 最后游玩两个统计块 →
  /// 会话列表块（按日分组）。各段在进场窗口内错峰淡入。不做「学习字数」块
  /// （GA15 拍板不做）。
  Widget _buildStatsTab(BuildContext context, GalgameEntry game) {
    final List<Widget> sections = _statsSections(context, game);
    return FushiEntranceScope(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: <Widget>[
          for (int i = 0; i < sections.length; i++)
            FushiStaggeredEntrance(index: i, child: sections[i]),
        ],
      ),
    );
  }

  /// 统计 tab 的分段（两种版式共用）。
  List<Widget> _statsSections(BuildContext context, GalgameEntry game) {
    final ThemeData theme = Theme.of(context);
    return <Widget>[
      // 只读 Hook 状态：本游戏正在捕获会话里时才出现（不改任何 hook 逻辑）。
      if (Platform.isWindows) _GalgameHookStatusCard(game: game),
      _buildTotalBlock(context, theme, game),
      Padding(
        padding: const EdgeInsets.only(top: 12),
        child: _buildStatBlocks(context, theme, game),
      ),
      // 会话列表：按日分组（日头 = 当日合计 · N 次会话），组内是 M3E 分段列表
      // 的单次会话（可删单条）。
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          FushiSectionTitle(
            t.game_stat_session_list,
            padding: const EdgeInsets.fromLTRB(4, 20, 4, 8),
          ),
          _buildSessionList(context, theme),
        ],
      ),
    ];
  }

  /// 总时长块：M3E 饱和 primary 色块，累计时长 Display 大数字 + 今日时长副行，
  /// 下面是近 [_rangeDays] 天的每日时长柱（14 / 30 天两档，默认 14），柱子经
  /// [StatChartEntrance] 从 0 长到满高。
  Widget _buildTotalBlock(
    BuildContext context,
    ThemeData theme,
    GalgameEntry game,
  ) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    const FushiCardTone tone = FushiCardTone.primary;
    final FushiCardColors? toned = fushiCardToneColors(context, tone);
    final Color? onTone = toned?.onContainer;
    final Color muted = onTone ?? theme.colorScheme.onSurfaceVariant;
    final List<StatDayData> points = buildGalgameRangeChartData(
      StatWindow(DateTime.now(), ref.read(activeStatCalendarProvider)),
      _rangeDays,
      _dailyRange,
    );
    return FushiCard(
      key: const ValueKey<String>('galgame_detail_total_block'),
      tone: tone,
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      t.game_stat_total_time,
                      style: context.fushiType.labelLarge.copyWith(
                        color: muted,
                      ),
                    ),
                    const SizedBox(height: 6),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: AlignmentDirectional.centerStart,
                      child: Text(
                        formatStatTime(game.totalPlaySeconds * 1000),
                        maxLines: 1,
                        style: context.fushiType.displaySmallEmphasized.tabular
                            .copyWith(color: onTone),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${t.game_stat_today} '
                      '${formatStatTime(_todaySeconds * 1000)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.fushiType.bodyMedium.tabular.copyWith(
                        color: muted,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              FushiSegmentedButton<int>(
                showSelectedIcon: false,
                segments: <ButtonSegment<int>>[
                  for (final int days in _kRangeOptions)
                    ButtonSegment<int>(
                      value: days,
                      label: Text(t.stat_format_days(n: days)),
                    ),
                ],
                selected: <int>{_rangeDays},
                onSelectionChanged: (Set<int> s) =>
                    unawaited(_setRange(s.first)),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            t.game_stat_daily,
            style: context.fushiType.labelMedium.copyWith(color: muted),
          ),
          const SizedBox(height: 6),
          SizedBox(
            height: 132,
            child: StatChartEntrance(
              replayKey: statDayDataSignature(points),
              builder: (BuildContext context, double progress) => CustomPaint(
                size: Size.infinite,
                painter: StatBarChartPainter(
                  textScaler: MediaQuery.textScalerOf(context),
                  data: points,
                  barColor: onTone ?? theme.colorScheme.primary,
                  barRadius: tokens.radii.chipCorner,
                  labelColor: muted,
                  labelStyle: tokens.type.metadata.copyWith(color: muted),
                  valueOf: statMsValue,
                  axisScaleOf: statDurationAxisScale,
                  labelEvery: _rangeDays <= 14 ? 2 : 5,
                  progress: progress,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 会话块（次数 + 平均每次时长）与最后游玩块（日期 + 时刻）：宽屏并排，窄屏
  /// 上下叠。值是 M3E headline 强调字重的等宽数字，窄格 `FittedBox` 兜底不截断。
  Widget _buildStatBlocks(
    BuildContext context,
    ThemeData theme,
    GalgameEntry game,
  ) {
    final int count = game.sessionCount;
    final int average = count <= 0 ? 0 : game.totalPlaySeconds ~/ count;
    final Widget sessions = _statBlock(
      context,
      theme,
      key: const ValueKey<String>('galgame_detail_sessions_block'),
      icon: FushiIcons.replay,
      label: t.game_stat_sessions,
      value: '$count',
      detail: count <= 0
          ? null
          : t.game_stat_session_average(time: formatStatTime(average * 1000)),
    );
    final DateTime? last = game.lastPlayedMs <= 0
        ? null
        : DateTime.fromMillisecondsSinceEpoch(game.lastPlayedMs);
    final Widget lastPlayed = _statBlock(
      context,
      theme,
      key: const ValueKey<String>('galgame_detail_last_played_block'),
      icon: FushiIcons.history,
      label: t.game_stat_last_played,
      value: last == null ? t.game_never_played : formatGalgameDate(last),
      detail: last == null ? null : FushiTimeFormat.hourMinute(last),
    );
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        if (constraints.maxWidth >= 480) {
          return IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Expanded(child: sessions),
                const SizedBox(width: 12),
                Expanded(child: lastPlayed),
              ],
            ),
          );
        }
        return Column(
          key: const ValueKey<String>('galgame_detail_stat_blocks_stacked'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[sessions, const SizedBox(height: 12), lastPlayed],
        );
      },
    );
  }

  /// 一个统计块：图标 + 标签行、headline 大数字、可选副行。
  Widget _statBlock(
    BuildContext context,
    ThemeData theme, {
    required Key key,
    required IconData icon,
    required String label,
    required String value,
    String? detail,
  }) {
    final Color muted = theme.colorScheme.onSurfaceVariant;
    return FushiCard(
      key: key,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              FushiIcon(icon, size: 18, color: theme.colorScheme.primary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.fushiType.labelLarge.copyWith(color: muted),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: Text(
              value,
              maxLines: 1,
              style: context.fushiType.headlineMediumEmphasized.tabular,
            ),
          ),
          if (detail != null) ...<Widget>[
            const SizedBox(height: 2),
            Text(
              detail,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.fushiType.bodyMedium.tabular.copyWith(
                color: muted,
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// 会话列表：按日分组（[groupGalgameSessionsByDay]，新 → 旧）。每组一个日头
  /// （日期 · 当日合计 · N 次会话），下面是 M3E 分段列表（[FushiGroupedList]）
  /// 的单次会话：行首时钟形状底图标，标题是时间范围、副标题是时长（等宽数字），
  /// 行尾删除钮。空态是一张中性卡。
  Widget _buildSessionList(BuildContext context, ThemeData theme) {
    if (_sessions.isEmpty) {
      return FushiCard(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        child: Row(
          children: <Widget>[
            FushiIcon(
              FushiIcons.history,
              size: 20,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                t.game_stat_no_sessions,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      );
    }
    final List<GalgameSessionDay> days = groupGalgameSessionsByDay(_sessions);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (int i = 0; i < days.length; i++) ...<Widget>[
          Padding(
            key: ValueKey<String>('galgame_session_day_${days[i].dateKey}'),
            padding: EdgeInsets.fromLTRB(4, i == 0 ? 0 : 14, 4, 6),
            child: Text(
              '${days[i].dateKey} · '
              '${formatStatTime(days[i].totalSeconds * 1000)} · '
              '${t.stat_sessions_count(n: days[i].sessions.length)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.fushiType.labelLargeEmphasized.tabular.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          FushiGroupedList(
            // 分隔线（Apple）从文字起点开始：行内边距 16 + 图标 36 + 间距 16。
            separatorIndent: 68,
            children: <Widget>[
              for (final GalgameSessionRow session in days[i].sessions)
                FushiListItem(
                  key: ValueKey<int>(session.id),
                  density: FushiListDensity.compact,
                  padding: const EdgeInsetsDirectional.only(start: 16, end: 4),
                  leading: const FushiListLeadingIcon(
                    FushiIcons.schedule,
                    size: 36,
                    iconSize: 20,
                  ),
                  title: Text(formatGalgameSessionRange(session)),
                  subtitle: Text(
                    formatStatTime(session.durationSeconds * 1000),
                    style: context.fushiType.bodyMedium.tabular.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  trailing: FushiIconButtonControl(
                    tooltip: t.game_stat_delete_session,
                    icon: const FushiIcon(FushiIcons.delete),
                    onPressed: () => unawaited(_deleteSession(session)),
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }

  // ── 简介 tab ───────────────────────────────────────────────────────────

  /// 简介 tab：简介正文卡 + 别名 / 全部标题 / 我的评价卡 + 资料卡（数据来源 /
  /// 开发商 / 发行日 / 添加时间 / 通关时长 / 排行 / 用户标签）+ 元数据标签卡。资料与
  /// 标签原先常驻在头部，Hero 收窄后移到这里（功能不变）。
  Widget _buildSummaryTab(BuildContext context, GalgameEntry game) {
    final List<Widget> sections = _summarySections(context, game);
    return FushiEntranceScope(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        children: <Widget>[
          for (int i = 0; i < sections.length; i++)
            Padding(
              padding: EdgeInsets.only(top: i == 0 ? 0 : 12),
              child: FushiStaggeredEntrance(index: i, child: sections[i]),
            ),
        ],
      ),
    );
  }

  /// 简介 tab 的分段（两种版式共用）。
  List<Widget> _summarySections(BuildContext context, GalgameEntry game) {
    final ThemeData theme = Theme.of(context);
    final GalgameMetadataDraft meta = game.metadata;
    final String? summary = _displaySummary(meta.summary);
    final List<Widget> details = <Widget>[
      if (meta.aliases.isNotEmpty)
        _summarySection(theme, t.game_summary_aliases, meta.aliases.join('、')),
      if (meta.allTitles.isNotEmpty)
        _summarySection(
          theme,
          t.game_summary_all_titles,
          meta.allTitles.join('\n'),
        ),
      if (game.effectiveReleaseDate != null)
        _summarySection(
          theme,
          t.game_summary_release_date,
          game.effectiveReleaseDate!,
        ),
      if (meta.averageHours != null)
        _summarySection(
          theme,
          t.game_summary_average_hours,
          '${meta.averageHours!.toStringAsFixed(1)} h',
        ),
      if (game.customData.userReview != null)
        _summarySection(
          theme,
          t.game_edit_user_review,
          game.customData.userReview!,
        ),
    ];
    return <Widget>[
      _sectionCard(
        context,
        // 刮削来的简介要能复制去编辑 tab 改写（反馈 2DmrXg-wtD）：用可选择文本。
        child: summary == null
            ? Text(
                t.game_summary_none,
                style: theme.textTheme.bodyMedium?.copyWith(height: 1.6),
              )
            : FushiSelectableText(
                summary,
                key: const ValueKey<String>('galgame-summary-text'),
                style: theme.textTheme.bodyMedium?.copyWith(height: 1.6),
              ),
      ),
      if (details.isNotEmpty)
        _sectionCard(
          context,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: details,
          ),
        ),
      _sectionCard(
        context,
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: _metaGrid(context, game),
      ),
      if (game.tags.isNotEmpty)
        _sectionCard(context, child: _tagsSection(context, game)),
      // 配音（作品图谱 L5）：VNDB 角色 + 声优，点声优进人物聚合页。
      GameVoiceCastSection(
        database: _appModel.database,
        gameId: game.id,
        vndbId: _vndbIdOf(_sources),
      ),
      // 跨模块「同一作品」（作品图谱 media_links）：改编动画 / 原作小说…
      MediaLinksSection(
        remoteVideoSources: mediaLinkRemoteVideoSources(ref: ref),
        database: _appModel.database,
        self: (kind: MediaLinkKind.game, key: game.id),
        onOpen: (MediaLinkEntry e) =>
            openMediaLinkEntry(context: context, ref: ref, entry: e),
        searchActionFor: (MediaLinkKind k) =>
            mediaLinkSearchAction(context: context, ref: ref, kind: k),
        onInfer: mediaLinkInferCallback(
          ref: ref,
          self: (kind: MediaLinkKind.game, key: game.id),
        ),
      ),
    ];
  }

  Widget _summarySection(ThemeData theme, String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            label,
            style: theme.textTheme.labelLarge?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 4),
          FushiSelectableText(value, style: theme.textTheme.bodyMedium),
        ],
      ),
    );
  }
}

/// 详情页统计 tab 顶部的**只读** Hook 会话状态卡（M3E 饱和色块）。
///
/// 只在 app 级捕获会话正在跑**这个游戏**（[galHookSessionRunsGame]：活动记账的
/// 游戏身份相同，或启动 exe 与本条目 exe 同路径）时出现：阶段 / 音频来源两枚
/// chip + 「已抓 N 行 · 打开捕获工作台 ›」（设计稿 GA8「Hook 卡只在运行中出现」）。
/// 整卡点进捕获工作台（[openGameCaptureWorkbench]）；除此之外纯展示——读
/// [GalHookSessionController.state]、监听其通知，不调用任何会话方法、不改 hook /
/// 注入 / 窗口逻辑。色块档：运行中 primary、降级 tertiary、其余（解析 / 启动 /
/// 注入 / 等信号 / 停止中）secondary。出现 / 消失走弹簧尺寸动画。
class _GalgameHookStatusCard extends StatelessWidget {
  const _GalgameHookStatusCard({required this.game});

  final GalgameEntry game;

  @override
  Widget build(BuildContext context) {
    final GalHookSessionController session = GalHookSessionController.instance;
    final FushiMotionScheme motion = context.fushiMotion;
    return ListenableBuilder(
      listenable: session,
      builder: (BuildContext context, Widget? _) {
        final GalHookSessionState state = session.state;
        final bool show = galHookSessionRunsGame(
          session,
          gameId: game.id,
          exePath: game.exePath,
        );
        return AnimatedSize(
          duration: motion.spatialDefault.duration,
          curve: motion.spatialDefault.curve,
          alignment: Alignment.topCenter,
          child: show
              ? Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: _buildCard(
                    context,
                    state,
                    session.selectedSessionLines.length,
                  ),
                )
              : const SizedBox(width: double.infinity),
        );
      },
    );
  }

  Widget _buildCard(
    BuildContext context,
    GalHookSessionState state,
    int lineCount,
  ) {
    final FushiCardTone tone = switch (state.phase) {
      GalHookSessionPhase.running => FushiCardTone.primary,
      GalHookSessionPhase.degraded => FushiCardTone.tertiary,
      _ => FushiCardTone.secondary,
    };
    final Color? onTone = fushiCardToneColors(context, tone)?.onContainer;
    return FushiCard(
      key: const ValueKey<String>('galgame_detail_hook_status'),
      focusId: const FushiFocusId('galgame-detail-hook-status'),
      tone: tone,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      onTap: () => openGameCaptureWorkbench(context),
      child: Row(
        children: <Widget>[
          FushiListLeadingIcon(
            FushiIcons.hub,
            shape: FushiLeadingShape.cookie,
            tone: tone == FushiCardTone.primary
                ? FushiCardTone.secondary
                : FushiCardTone.primary,
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  t.game_capture_running,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.fushiType.titleMediumEmphasized.copyWith(
                    color: onTone,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: <Widget>[
                    FushiTagChip(
                      label: galHookSessionPhaseLabel(state.phase),
                      selected: true,
                    ),
                    FushiTagChip(
                      label:
                          '${t.game_health_audio} · '
                          '${galHookAudioBackendLabel(state.audioBackend)}',
                      tone: FushiTagChipTone.surface,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  '${t.game_library_session_captured(n: lineCount)} · '
                  '${t.game_open_capture_workspace}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.fushiType.bodyMedium.tabular.copyWith(
                    color: onTone,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          FushiIcon(FushiIcons.chevronRight, size: 20, color: onTone),
        ],
      ),
    );
  }
}

/// 纯函数：把最近 [days] 个统计日（以窗口 [end] 的今日为最后一天，含当天；
/// [StatWindow.lastDayKeys]，与会话行 dateKey 同一语义，BUG-5700）的每日秒数铺成
/// 每日时长柱的数据点（缺省天为 0，保证整段区间都有点位）。值落 [StatDayData.ms]
/// （秒 × 1000），与视频统计同款走时长纵轴。返回顺序按日期升序（旧 → 新）。
List<StatDayData> buildGalgameRangeChartData(
  StatWindow end,
  int days,
  Map<String, int> secondsByDay,
) => <StatDayData>[
  for (final String key in end.lastDayKeys(days))
    StatDayData(dateKey: key)..ms = (secondsByDay[key] ?? 0) * 1000,
];

/// 一条会话的时间范围文案：`2026-07-24 21:03 → 22:41`（与统计页会话流同一口径，
/// [formatStatSessionRange]）。
String formatGalgameSessionRange(GalgameSessionRow row) =>
    formatStatSessionRange(row.startMs, row.endMs);

/// 会话列表的一天（[groupGalgameSessionsByDay]）：日期键、当日会话（新 → 旧）与
/// 当日合计秒数。
typedef GalgameSessionDay = ({
  String dateKey,
  List<GalgameSessionRow> sessions,
  int totalSeconds,
});

/// 纯函数：按 `dateKey`（`galgame_sessions.dateKey`：会话结束时刻所属的统计日）
/// 把会话分组。组按日期新 → 旧，组内按开始时刻新 → 旧；输入顺序无关。
List<GalgameSessionDay> groupGalgameSessionsByDay(
  List<GalgameSessionRow> sessions,
) {
  final Map<String, List<GalgameSessionRow>> byDay =
      <String, List<GalgameSessionRow>>{};
  for (final GalgameSessionRow row in sessions) {
    byDay.putIfAbsent(row.dateKey, () => <GalgameSessionRow>[]).add(row);
  }
  final List<String> keys = byDay.keys.toList()
    ..sort((String a, String b) => b.compareTo(a));
  return <GalgameSessionDay>[
    for (final String key in keys)
      (
        dateKey: key,
        sessions: byDay[key]!
          ..sort(
            (GalgameSessionRow a, GalgameSessionRow b) =>
                b.startMs.compareTo(a.startMs),
          ),
        totalSeconds: byDay[key]!.fold<int>(
          0,
          (int sum, GalgameSessionRow row) => sum + row.durationSeconds,
        ),
      ),
  ];
}

/// 编辑 tab：改显示名 / 简介 / 标签 / 开发商 / 日期 / NSFW / 我的评分 / 我的评价，
/// 改 exe 路径与工作目录，以及「刮削元数据」入口。
///
/// 全部用户输入落 `customDataJson`（覆盖层，契约 §1.3）；exe / workdir / 发行日
/// 是 `galgames` 自己的列。保存是一次整行 upsert。
class _GalgameEditTab extends StatefulWidget {
  const _GalgameEditTab({
    required this.game,
    required this.repo,
    required this.onSaved,
    this.inline = false,
  });

  final GalgameEntry game;
  final GalgameRepository repo;
  final Future<void> Function() onSaved;

  /// true = 排进外层滚动（海报面板版式：tab 内容接在 hero 下同一条滚动里），
  /// 返回不自滚的 Column；false = 原 TabBarView 页里自滚的 ListView。
  final bool inline;

  @override
  State<_GalgameEditTab> createState() => _GalgameEditTabState();
}

class _GalgameEditTabState extends State<_GalgameEditTab> {
  late final TextEditingController _name = TextEditingController(
    text: widget.game.customData.name ?? '',
  );
  late final TextEditingController _summary = TextEditingController(
    text: widget.game.customData.summary ?? '',
  );
  late final TextEditingController _tags = TextEditingController(
    text: widget.game.customData.tags.join(', '),
  );
  late final TextEditingController _developer = TextEditingController(
    text: widget.game.customData.developer ?? '',
  );
  late final TextEditingController _releaseDate = TextEditingController(
    text: widget.game.releaseDate ?? '',
  );
  late final TextEditingController _rating = TextEditingController(
    text: widget.game.customData.userRating?.toString() ?? '',
  );
  late final TextEditingController _review = TextEditingController(
    text: widget.game.customData.userReview ?? '',
  );
  late final TextEditingController _exePath = TextEditingController(
    text: widget.game.exePath,
  );
  late final TextEditingController _workdir = TextEditingController(
    text: widget.game.workdir,
  );
  late final TextEditingController _launchArgs = TextEditingController(
    text: widget.game.launchArgs,
  );
  // 显示有效值（覆盖层 ?? 刮削分级）：与卡菜单 NSFW 开关同一口径。
  late bool _nsfw = widget.game.isNsfw;

  @override
  void dispose() {
    for (final TextEditingController c in <TextEditingController>[
      _name,
      _summary,
      _tags,
      _developer,
      _releaseDate,
      _rating,
      _review,
      _exePath,
      _workdir,
      _launchArgs,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  /// 保存：组装覆盖层 + 整行 upsert。日期格式不合法直接拒绝（该列要拿去排序）。
  Future<void> _save() async {
    final String rawDate = _releaseDate.text.trim();
    final String? date = rawDate.isEmpty ? null : draftDate(rawDate);
    if (rawDate.isNotEmpty && date == null) {
      FushiToast.show(
        msg: t.game_edit_invalid_date,
        severity: ToastSeverity.error,
      );
      return;
    }
    final GalgameEntry game = widget.game;
    final GalgameCustomData custom = GalgameCustomData(
      name: _trimmedOrNull(_name.text),
      coverSource: game.customData.coverSource,
      aliases: game.customData.aliases,
      summary: _trimmedOrNull(_summary.text),
      tags: parseGalgameTagInput(_tags.text),
      developer: _trimmedOrNull(_developer.text),
      // 没动过就原样保留覆盖层（含 null = 跟随刮削）；动过写显式值，关掉能压过
      // 刮削源的成人向分级（与卡菜单 [GalgameRepository.setNsfw] 同一语义）。
      nsfw: _nsfw == game.isNsfw ? game.customData.nsfw : _nsfw,
      userRating: parseGalgameRating(_rating.text),
      userReview: _trimmedOrNull(_review.text),
    );
    final GalgameEntry next = GalgameEntry(
      id: game.id,
      name: game.name,
      exePath: _exePath.text.trim(),
      workdir: _workdir.text.trim(),
      // 这里是**逐字段重建**而非 copyWith：新增列必须在本列表里显式带上，漏一个就会
      // 每次保存静默清空该字段。改 GalgameEntry 字段时务必同步这里（有回归测试守着）。
      launchArgs: _launchArgs.text.trim(),
      // 编辑 Tab 不提供超分档位输入框（它在库页/详情页别处设），但这里必须原样透传：
      // 逐字段重建漏掉它 = 用户每次在编辑页保存都静默把超分设置清回默认。
      upscalingMode: game.upscalingMode,
      // 同上：日语区域档位也不在编辑 Tab 里设（在库页右键菜单），必须原样透传。
      japaneseLocaleMode: game.japaneseLocaleMode,
      coverPath: game.coverPath,
      coverOrigin: game.coverOrigin,
      addedAt: game.addedAt,
      playStatus: game.playStatus,
      primarySource: game.primarySource,
      releaseDate: date,
      customData: custom,
      metadata: game.metadata,
      sortOrder: game.sortOrder,
    );
    await widget.repo.updateEntry(next);
    await widget.onSaved();
    if (!mounted) return;
    FushiToast.show(msg: t.game_edit_saved, severity: ToastSeverity.success);
  }

  /// 刮削：打开统一刮削弹窗（与库页卡菜单「刮削元数据」同一个入口，
  /// [showGalgameScrapeDialog]）。搜索/候选/落库/封面全部在弹窗内闭环；
  /// 预填词取编辑框里的名字（用户可能刚改过）；没填或与当前显示名相同则不传，
  /// 让弹窗按缺省规则取显示名并回退到 exe 路径认 DLsite 编号
  /// （[galgameScrapeInitialQuery]）——显式传入的词会被当作用户手填、不再被覆盖。
  Future<void> _scrape() async {
    final String typed = _name.text.trim();
    final bool applied = await showGalgameScrapeDialog(
      context: context,
      game: widget.game,
      repo: widget.repo,
      initialQuery: typed.isEmpty || typed == widget.game.displayName
          ? null
          : typed,
    );
    if (!applied || !mounted) return;
    await widget.onSaved();
  }

  @override
  Widget build(BuildContext context) {
    final List<Widget> children = <Widget>[
      Row(
        children: <Widget>[
          Expanded(
            child: FushiFilledButton.tonalIcon(
              // 再入守卫在统一弹窗内（每行「使用」行内转圈），按钮无需禁用态。
              onPressed: () => unawaited(_scrape()),
              icon: const FushiIcon(FushiIcons.cloudDownload),
              label: Text(t.game_scrape),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: FushiFilledButton.icon(
              onPressed: () => unawaited(_save()),
              icon: const FushiIcon(FushiIcons.save),
              label: Text(t.game_edit_save),
            ),
          ),
        ],
      ),
      const SizedBox(height: 8),
      _field('name', _name, t.game_edit_display_name),
      _field('summary', _summary, t.game_edit_summary, maxLines: 4),
      _field('tags', _tags, t.game_edit_tags),
      _field('developer', _developer, t.game_edit_developer),
      _field('releaseDate', _releaseDate, t.game_edit_release_date),
      _field('rating', _rating, t.game_edit_user_rating),
      _field('review', _review, t.game_edit_user_review, maxLines: 3),
      AdaptiveSettingsSwitchRow(
        title: t.game_edit_nsfw,
        value: _nsfw,
        onChanged: (bool v) => setState(() => _nsfw = v),
      ),
      _field('exePath', _exePath, t.game_edit_exe_path),
      _field('workdir', _workdir, t.game_edit_workdir),
      _field(
        'launchArgs',
        _launchArgs,
        t.game_edit_launch_args,
        helperText: t.game_edit_launch_args_hint,
      ),
      // 本游戏制卡设置（反馈 3dRZdakRdJ）：gal 制卡只在 Windows 上有，其它端不显示。
      // 即时生效，不走上面的「保存」（覆盖层不在游戏条目上）。
      if (Platform.isWindows)
        _GalgameMiningOverridesHost(gameId: widget.game.id),
    ];
    if (widget.inline) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (int i = 0; i < children.length; i++)
            FushiStaggeredEntrance(index: i, child: children[i]),
        ],
      );
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: children,
    );
  }

  /// 一个带稳定 key 的编辑字段。key 形如 `galgame-edit-exePath`，供集成/widget
  /// 测试定位——按标签文案定位会随 17 语言翻译漂移。
  Widget _field(
    String fieldKey,
    TextEditingController controller,
    String label, {
    int maxLines = 1,
    String? helperText,
  }) {
    return Padding(
      key: ValueKey<String>('galgame-edit-$fieldKey'),
      padding: const EdgeInsets.only(top: 12),
      child: FushiTextFieldControl(
        controller: controller,
        maxLines: maxLines,
        decoration: InputDecoration(
          labelText: label,
          helperText: helperText,
          border: const OutlineInputBorder(),
          isDense: true,
        ),
      ),
    );
  }
}

/// 「本游戏制卡设置」的宿主：从 AppModel 读全局值与本游戏覆盖层、写回后重建。
/// 展示本体 [GalgameMiningOverridesSection] 不碰 AppModel。
class _GalgameMiningOverridesHost extends ConsumerStatefulWidget {
  const _GalgameMiningOverridesHost({required this.gameId});

  /// `galgames.id`。
  final String gameId;

  @override
  ConsumerState<_GalgameMiningOverridesHost> createState() =>
      _GalgameMiningOverridesHostState();
}

class _GalgameMiningOverridesHostState
    extends ConsumerState<_GalgameMiningOverridesHost> {
  Future<void> _save(GalGameMiningOverrides next) async {
    await ref
        .read(preferencesRepositoryProvider)
        .setGalMiningOverrides(widget.gameId, next);
    // 覆盖层落在偏好表，AppModel 不一定为它发通知：写完自己重建一次。
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final GalMiningSettings global = ref.watch(
      appProvider.select((AppModel m) => m.galMiningGlobalSettings),
    );
    final GalGameMiningOverrides overrides = ref.watch(
      preferencesRepositoryProvider.select(
        (PreferencesRepository p) => p.galMiningOverrides(widget.gameId),
      ),
    );
    return GalgameMiningOverridesSection(
      overrides: overrides,
      global: global,
      onChanged: (GalGameMiningOverrides next) => unawaited(_save(next)),
    );
  }
}

String? _trimmedOrNull(String raw) {
  final String trimmed = raw.trim();
  return trimmed.isEmpty ? null : trimmed;
}

/// 纯函数：把「逗号分隔标签」输入框解析成去重保序的标签表（半角/全角逗号都认）。
List<String> parseGalgameTagInput(String raw) {
  final List<String> out = <String>[];
  final Set<String> seen = <String>{};
  for (final String part in raw.split(RegExp(r'[,，、]'))) {
    final String tag = part.trim();
    if (tag.isNotEmpty && seen.add(tag)) {
      out.add(tag);
    }
  }
  return out;
}

/// 纯函数：解析「我的评分」输入。空 / 非数字 → null；越界 clamp 到 0-10。
double? parseGalgameRating(String raw) {
  final String trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final double? value = double.tryParse(trimmed);
  if (value == null || !value.isFinite) return null;
  return value.clamp(0, 10).toDouble();
}

// （旧 `_ScrapeQueryDialog` / `_SourcePickerDialog` 已被统一刮削弹窗
// `showGalgameScrapeDialog` 取代：单弹窗内搜索 + 带缩略图候选 + 行内应用。）

/// 去首尾空白后非空才返回（简介兜底：合并资料没有时退到刮削资料行）。
/// 简介显示文本：去掉 VNDB 格式码（[stripVndbMarkup]；旧库里已存的原文同样
/// 生效），空白 → null。
String? _displaySummary(String? s) {
  final String? v = _nonBlank(s);
  if (v == null) return null;
  return _nonBlank(stripVndbMarkup(v));
}

String? _nonBlank(String? s) {
  final String? v = s?.trim();
  return v == null || v.isEmpty ? null : v;
}

/// 详情页 hero 色晕的样式契约：M3E（非墨水屏）在模糊 key art 上叠饱和色晕；
/// Apple / 墨水屏透明。
@immutable
class _HeroTintStyle implements FushiSkinStyle {
  const _HeroTintStyle({required this.center, required this.middle});

  factory _HeroTintStyle.of(BuildContext context, {required bool dark}) =>
      fushiStyleBySkin<_HeroTintStyle>(
        context,
        material: () {
          if (isEinkTheme(context)) return _HeroTintStyle._clear;
          final ColorScheme cs = Theme.of(context).colorScheme;
          return _HeroTintStyle(
            center: cs.primaryContainer.withValues(alpha: dark ? 0.55 : 0.7),
            middle: cs.tertiaryContainer.withValues(alpha: 0.25),
          );
        },
        apple: () => _HeroTintStyle._clear,
      );

  static const _HeroTintStyle _clear = _HeroTintStyle(
    center: Colors.transparent,
    middle: Colors.transparent,
  );

  /// 径向色晕左上角圆心色（primaryContainer 饱和色晕）。
  final Color center;

  /// 色晕 55% 处的过渡色（tertiaryContainer 淡晕）。
  final Color middle;
}
