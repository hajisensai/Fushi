import 'dart:async' show unawaited;
import 'dart:math' show max;

import 'package:collection/collection.dart' show mergeSort;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi_engine/media/audiobook/standalone_subtitle_book.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/media/audiobook/remote/jellyfin_audiobook_stream_service.dart'
    show JellyfinNoAudioTracks;
import 'package:fushi/src/media/discovery/discovery_download_inline_status.dart'
    show latestDiscoveryDownloadTask;
import 'package:fushi/src/media/discovery/discovery_download_tasks_section.dart'
    show discoveryDownloadProgress, discoveryDownloadStatusLabel;
import 'package:fushi/src/media/discovery/discovery_labels.dart';
import 'package:fushi/src/media/discovery/discovery_search_relevance.dart';
import 'package:fushi/src/media/discovery/download_gateway_challenge_page.dart'
    show openDownloadGatewayChallengeInBrowser;
import 'package:fushi/src/media/discovery/media_discovery_service.dart';
import 'package:fushi/src/media/discovery/media_discovery_source.dart';
import 'package:fushi/src/media/audiobook/remote/jellyfin_remote_playback.dart'
    show JellyfinSignedOutException;
import 'package:fushi/src/media/download_tasks/download_source_method.dart';
import 'package:fushi/src/media/download_tasks/download_start_result.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/media_source.dart' show MediaItemAppLookup;
import 'package:fushi/src/media/sources/reader_fushi_source.dart'
    show ReaderFushiSource;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/discovery_host.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_failure_notice.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_next_volumes.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_resource_row.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_shelf_snapshot.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_source_rail.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_widgets.dart';
import 'package:fushi/src/pages/implementations/download_actions.dart';
import 'package:fushi/src/sync/jellyfin_video_client.dart'
    show JellyfinApiException;
import 'package:fushi/src/sync/sync_error_messages.dart'
    show friendlySyncErrorDetail;
import 'package:fushi/src/utils/components/browse_rail.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_floating_chrome.dart'
    show FushiFloatingChromeInsetSpacer, FushiFloatingChromeOverlay;
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_load_more_footer.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart'
    show FushiProgressDialogHandle, showFushiProgressDialog;
import 'package:fushi/src/utils/components/fushi_m3e_feedback.dart'
    show FushiRefreshIndicator;
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_search.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_tag.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_bars.dart'
    show FushiShellTitleScope;
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/engine_listenable.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/net/app_http_image.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi_audio/fushi_audio.dart' show AudiobookStorage, SrtBook;
import 'package:fushi_engine/media/discovery/discovery_download_queue.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi_engine/media/external_provider.dart';

/// 统一发现页：书（小说 / 有声书）、游戏、自配服务器漫画目录共用的多源资源发现视图。
///
/// 结构：左栏是来源（[BrowseRailScaffold]，窄屏收成搜索框下的一排），正文是搜索框 +
/// 媒体域 / 汉化筛选 + 结果表（目录可下钻、资源可下载）。**「全部来源」只做搜索**：
/// 空查询时不发任何请求（聚合浏览没有语义，硬做只会退化成某个恰好支持浏览的源的
/// 根目录，见 BUG-1711），正文给大搜索框，书域再按书架进度列「接着往下找」。
/// 下载分流按条目 payloadKind：torrent → `pushGenericMagnet`（既有 torrent 后端 +
/// 自动入库），http 直链 → `DiscoveryHost.discoveryDownloadQueue`（下载完自动入库），
/// 进度就写在那一行里。
/// 单源失败不拖垮整页（`DiscoveryAggregateResult` 部分成功语义）：左栏那一行写
/// 「无法连接」并能只重试它。
///
/// 输入停顿 350ms 自动搜索、回车立即搜索；结果滚到离底 600 以内自动翻页（「加载
/// 更多」按钮留作键盘 / 手柄与首页不满一屏时的兜底）。
///
/// 与设计系统无关：两套外观同一份版面，差别都在所用的公共组件里（左栏、搜索框、
/// chip、可点面、按钮、提示块）。
class MediaDiscoveryPage extends ConsumerStatefulWidget {
  const MediaDiscoveryPage({
    required this.kinds,
    this.navigation,
    this.initialSourceId,
    this.onAiAcquire,
    this.onManageSources,
    this.shelfLoader,
    super.key,
  });

  /// 本页覆盖的媒体域（书域传 [novel, audiobook]，游戏域传 [game]）。多域时默认一起
  /// 查，chip 可收窄到其中一个。
  final List<DiscoveryMediaKind> kinds;

  /// 库页壳注入的分段导航（嵌在头部；游戏域自带段条时传 null 由外层包）。
  final Widget? navigation;

  /// 首帧就选中的来源 id（null = 「全部来源」引导态）。
  ///
  /// 用于从别处「点某个来源直接进它的目录」的入口（漫画发现页左栏的 OPDS 服务器）：
  /// 那种场景下用户已经点名了来源，再让他在引导态里挑一次是多余的一步。
  /// 只作用于**首帧**——之后用户换来源、下钻目录都以页内状态为准。
  final String? initialSourceId;

  /// 「AI 下载」入口（参数 = 搜索框当前文字）；null = 宿主没接线，按钮不渲染。
  final ValueChanged<String>? onAiAcquire;

  /// 「管理来源」去处（「⋯」里的一项、左栏的「添加来源」、没有来源时的「连接
  /// 服务器」）。null = 宿主没有去处，不渲染点了没反应的入口。
  final VoidCallback? onManageSources;

  /// 测试注入：书架快照的读法（null = [loadDiscoveryShelfSnapshot]）。
  final Future<DiscoveryShelfSnapshot> Function()? shelfLoader;

  @override
  ConsumerState<MediaDiscoveryPage> createState() => _MediaDiscoveryPageState();
}

/// 空查询时的页面态。只有 [none] 才该向源发请求——另外两态发出去要么无语义、
/// 要么必然失败，本页据此在首帧就分流（BUG-1711）。
enum _DiscoveryIdle {
  /// 有关键词，或单源且该源支持目录浏览：正常发请求。
  none,

  /// 「全部来源」+ 空查询：聚合没有浏览语义，先让用户选来源。
  pickSource,

  /// 单源 + 空查询，但该源只支持关键词搜索：请求必然收到 unsupported。
  queryRequired,
}

class _MediaDiscoveryPageState extends ConsumerState<MediaDiscoveryPage>
    with StateResourceScope<MediaDiscoveryPage> {
  /// 收窄到的媒体域；null = 本页全部域一起查（多域时的默认）。
  late DiscoveryMediaKind? _kind = widget.kinds.length > 1
      ? null
      : widget.kinds.single;

  List<DiscoveryMediaKind> get _activeKinds =>
      _kind == null ? widget.kinds : <DiscoveryMediaKind>[_kind!];

  bool get _isGame => widget.kinds.contains(DiscoveryMediaKind.game);

  /// 支持 [kinds] 里任一域的来源，按 priority 排。
  List<MediaDiscoverySource> _sourcesOf(List<DiscoveryMediaKind> kinds) =>
      <MediaDiscoverySource>[
        for (final MediaDiscoverySource source
            in _host.mediaDiscoveryService.sources)
          if (kinds.any(source.capabilities.kinds.contains)) source,
      ];

  /// 「全部来源」搜索实际会打到的来源数。
  int get _searchableCount => _sourcesOf(
    _activeKinds,
  ).where((MediaDiscoverySource s) => s.capabilities.supportsSearch).length;

  /// 书架快照（「接着往下找」与「已在书架」）。读到之前是空的，不挡结果上屏。
  DiscoveryShelfSnapshot _shelf = DiscoveryShelfSnapshot.empty;
  int _shelfSeq = 0;
  String _sourceId = kDiscoveryAllSourcesId;
  final TextEditingController _queryCtrl = TextEditingController();
  final FocusNode _searchFocus = FocusNode();

  /// 全局模型。本页只在初始化完成后的界面里出现，宿主必有 ProviderScope（测试同样
  /// 挂 ProviderScope 并注入偏好），取不到就抛，不退回默认值。
  late final AppModel _appModel = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(appProvider);

  /// 目录下钻栈（(源内路径, 显示名)）；进了某个来源的目录才非空。
  final List<(String, String)> _pathStack = <(String, String)>[];

  /// **已提交**的搜索词（`_queryCtrl` 是草稿，这里是真正发出去过的那一个）。
  ///
  /// BUG-1768：旧实现直接读 `_queryCtrl.text` 当「是不是搜索态」，而
  /// `_openFolder` 只压路径栈、不动搜索框，于是「进文件夹」这次请求仍带着
  /// 关键词 → `DiscoveryRequest.isSearch` 为真 → `path` 被静默丢弃 → 又发了
  /// 一次一模一样的全站搜索，同名目录把自己当子项列出来，可以无限点下去。
  /// 草稿与已提交分开后，「有没有在搜索」不再取决于用户此刻框里打了什么。
  String _query = '';

  final List<DiscoveryEntry> _entries = <DiscoveryEntry>[];

  /// 「已隐藏 N 条…」被用户点开后的临时显示态；每轮新加载重置。
  ///
  /// 点开**不改偏好**：用户是想看一眼这次被藏了什么，不是想永久关掉过滤。
  bool _revealHidden = false;

  /// 三个偏好的默认值只在 [PreferencesRepository] 一处定义；没装载就读抛。
  PreferencesRepository get _prefs => _appModel.prefsRepo;
  DiscoveryHost get _host => _appModel.discoveryHost;

  bool get _hideZeroSeeders => _prefs.discoveryHideZeroSeeders;

  bool get _hideSuspectedManga => _prefs.discoveryHideSuspectedManga;

  /// 当前结果里有没有种子类条目（带做种数）。做种相关的 chip / 灰显只对它们
  /// 有意义，OPDS / 直链源不该凭空多一排控件。
  bool get _hasSeederEntries => _entries.any(
    (DiscoveryEntry e) => e is DiscoveryResourceItem && e.seeders != null,
  );

  /// 当前结果里有没有跑过内容分类器的条目（只有 nyaa 小说域会打）。
  bool get _hasContentHints => _entries.any(
    (DiscoveryEntry e) =>
        e is DiscoveryResourceItem &&
        e.contentHint != DiscoveryContentHint.none,
  );

  /// 当前会打到的来源里第一个支持服务端质量过滤的源给的各档（没有即空）：过滤是请求参数，
  /// 只在它真会生效时露出。
  List<DiscoveryQualityFilter> get _qualityFilters {
    final MediaDiscoveryService service = _host.mediaDiscoveryService;
    if (_sourceId != kDiscoveryAllSourcesId) {
      return service.sourceById(_sourceId)?.qualityFilters ??
          const <DiscoveryQualityFilter>[];
    }
    for (final MediaDiscoverySource source in _sourcesOf(_activeKinds)) {
      final List<DiscoveryQualityFilter> filters = source.qualityFilters;
      if (filters.isNotEmpty) return filters;
    }
    return const <DiscoveryQualityFilter>[];
  }

  /// [filters] 里选中的一档；偏好值不在其中时是默认档（第一档）。
  int _selectedQualityFilter(List<DiscoveryQualityFilter> filters) {
    final int stored = _prefs.discoveryNyaaQualityFilter;
    return filters.any((DiscoveryQualityFilter f) => f.index == stored)
        ? stored
        : filters.first.index;
  }

  static int _seedersOf(DiscoveryEntry e) =>
      e is DiscoveryResourceItem ? (e.seeders ?? -1) : -1;

  /// 当前这批结果对应的搜索词：只有「搜索」请求的结果才谈得上相关度。下钻进
  /// 某个目录时 [_query] 仍保留（返回要回到那次搜索），但那时列表是目录内容，
  /// 拿搜索词去判它们只会把整个目录误折叠掉。
  String? get _activeSearchQuery =>
      _pathStack.isEmpty && _query.isNotEmpty ? _query : null;

  /// 源内**稳定**排序：先相关度（搜索时），再做种降序；跨源仍按 service 给出的
  /// priority 顺序串接。
  ///
  /// 服务层已经按相关度重排、Nyaa 服务端已经按做种排过（`s=seeders&o=desc`），
  /// 这里是本地兜底：翻页追加的条目要能插回正确位置，多个源混排时各自内部也要
  /// 有序。做种只对含做种数的源分组参与比较，OPDS / 直链源同档原序不动。
  /// `List.sort` 不稳定，用 [mergeSort]。
  static List<DiscoveryEntry> _sortWithinSource(
    List<DiscoveryEntry> entries,
    Map<DiscoveryEntry, DiscoverySearchRelevance>? relevance,
  ) {
    final Map<String, List<DiscoveryEntry>> groups =
        <String, List<DiscoveryEntry>>{};
    for (final DiscoveryEntry e in entries) {
      (groups[e.sourceId] ??= <DiscoveryEntry>[]).add(e);
    }
    final List<DiscoveryEntry> out = <DiscoveryEntry>[];
    for (final List<DiscoveryEntry> group in groups.values) {
      final bool bySeeders = group.any(
        (DiscoveryEntry e) => _seedersOf(e) >= 0,
      );
      if (bySeeders || relevance != null) {
        mergeSort<DiscoveryEntry>(
          group,
          compare: (DiscoveryEntry a, DiscoveryEntry b) {
            if (relevance != null) {
              final int byRelevance = relevance[b]!.compareTo(relevance[a]!);
              if (byRelevance != 0) return byRelevance;
            }
            return bySeeders ? _seedersOf(b).compareTo(_seedersOf(a)) : 0;
          },
        );
      }
      out.addAll(group);
    }
    return out;
  }

  bool _isHiddenZeroSeeders(DiscoveryEntry e) =>
      _hideZeroSeeders && e is DiscoveryResourceItem && e.seeders == 0;

  bool _isHiddenSuspectedManga(DiscoveryEntry e) =>
      _hideSuspectedManga &&
      e is DiscoveryResourceItem &&
      e.contentHint == DiscoveryContentHint.manga;

  /// 最终渲染集合 + 三类被隐藏的计数（一条只计一次：先算疑似不相关，再算无人
  /// 做种，最后疑似漫画）。
  ///
  /// 疑似不相关（反馈 80S7Esbdec）：源后端的匹配口径不可控（有的站是字符级
  /// 模糊匹配），判据见 `discovery_search_relevance.dart`。**折叠而不删**——源可能
  /// 按作者 / 系列这类聚合层看不到的字段命中，用户点计数行即可展开。不设偏好开关：
  /// 与死种 / 疑似漫画不同，它没有「我就是想看不相关结果」的长期需求。
  ({
    List<DiscoveryEntry> entries,
    int hiddenIrrelevant,
    int hiddenZeroSeeders,
    int hiddenManga,
  })
  get _visible {
    final List<DiscoveryEntry> filtered = _entries;
    final String? query = _activeSearchQuery;
    // 按条目身份记分（条目没有值相等语义），每条只算一次，排序比较直接查表。
    Map<DiscoveryEntry, DiscoverySearchRelevance>? relevance;
    if (query != null) {
      relevance = Map<DiscoveryEntry, DiscoverySearchRelevance>.identity();
      for (final DiscoveryEntry e in filtered) {
        relevance[e] = discoveryEntryRelevance(query, e);
      }
    }
    final List<DiscoveryEntry> sorted = _sortWithinSource(filtered, relevance);
    if (_revealHidden) {
      return (
        entries: sorted,
        hiddenIrrelevant: 0,
        hiddenZeroSeeders: 0,
        hiddenManga: 0,
      );
    }
    int hiddenIrrelevant = 0;
    int hiddenZeroSeeders = 0;
    int hiddenManga = 0;
    final List<DiscoveryEntry> shown = <DiscoveryEntry>[];
    for (final DiscoveryEntry e in sorted) {
      if (relevance != null && !relevance[e]!.isRelevant) {
        hiddenIrrelevant++;
      } else if (_isHiddenZeroSeeders(e)) {
        hiddenZeroSeeders++;
      } else if (_isHiddenSuspectedManga(e)) {
        hiddenManga++;
      } else {
        shown.add(e);
      }
    }
    return (
      entries: shown,
      hiddenIrrelevant: hiddenIrrelevant,
      hiddenZeroSeeders: hiddenZeroSeeders,
      hiddenManga: hiddenManga,
    );
  }

  void _setHideZeroSeeders(bool value) {
    unawaited(_prefs.setDiscoveryHideZeroSeeders(value));
    setState(() => _revealHidden = false);
  }

  void _setHideSuspectedManga(bool value) {
    unawaited(_prefs.setDiscoveryHideSuspectedManga(value));
    setState(() => _revealHidden = false);
  }

  /// 过滤三态是服务端参数：写穿偏好后必须重新请求（源在每次请求时读偏好）。
  void _setQualityFilter(int value) {
    if (value == _selectedQualityFilter(_qualityFilters)) return;
    unawaited(_prefs.setDiscoveryNyaaQualityFilter(value));
    setState(() {});
    unawaited(_load());
  }

  /// 本轮还有没有下一页。
  bool _hasMore = false;

  /// 首页一个来源都没成功且有失败：不是「没有结果」（BUG-1770）。
  bool _totalFailure = false;
  bool _loading = false;
  Object? _error;
  int _page = 1;

  /// CoreAudio 需要在点击后下载并解析 `.torrent`；按条目去重，避免连点产生多个
  /// 同 hash durable 任务。
  final Set<String> _resolvingTorrentIds = <String>{};

  /// 竞态哨兵：晚到的旧请求结果不覆盖新状态。
  int _loadSeq = 0;

  /// 列表的代次：只有换了一份列表（新搜索 / 换来源 / 清空）才变，翻页不变。单来源
  /// 重试据它判过期——跟着 [_loadSeq] 判的话，重试途中滚到底就会丢掉重试的结果。
  int _listGen = 0;

  /// 本轮首批结果上屏的时刻：此后 [_kResultsEntranceWindow] 内挂载的结果块播
  /// 错峰进场，之后滚动带出来的直接出现。
  DateTime? _firstBatchAt;

  /// 最近一次翻页追加的条目（按身份）与追加时刻：只给这些新块播进场。
  final Set<DiscoveryEntry> _appendedEntries = Set<DiscoveryEntry>.identity();
  DateTime? _appendedAt;

  /// 搜索框输入防抖：停顿后按「提交」语义发请求（见 [_scheduleSearch]）。
  final DiscoverySearchDebouncer _searchDebounce = DiscoverySearchDebouncer();

  /// 正在单独重试的来源。
  final Set<String> _retrying = <String>{};

  /// 每个来源在当前列表里没拿到的是哪几页：单独重试只补这几页，已列出的不动。
  /// 整页全失败不记在这里（页码退回，由 [_loadMoreFailed] 重试那一页）。
  final Map<String, Set<int>> _failedPages = <String, Set<int>>{};

  /// 本轮（首页 + 已追加的各页）累计的来源失败，去重后喂提示条与左栏。
  List<ExternalProviderFailure> _failures = const <ExternalProviderFailure>[];

  /// 追加页失败：保留已有条目，页尾换成重试，且不再自动翻页（否则每滚一下就
  /// 重打一次坏掉的那页）。下一轮非追加加载时复位。
  bool _loadMoreFailed = false;

  /// 结果列表的滚动：state 自己持有，不进 PageStorage（`keepScrollOffset: false`）。
  /// 书 / 游戏两域在同一路由下挂同一个页面类，PageStorageKey 会让两域互串偏移，
  /// 还会让每次非追加加载（换来源 / 新搜索）后的新列表恢复旧偏移；页面状态本身
  /// 靠宿主 Offstage 保活，不需要 PageStorage。
  final ScrollController _resultsScroll = ScrollController(
    keepScrollOffset: false,
  );

  @override
  void initState() {
    super.initState();
    _sourceId = widget.initialSourceId ?? kDiscoveryAllSourcesId;
    schedulePostFrame((_) {
      if (mounted) unawaited(_load());
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 页面在外壳里保活：读完书切回来时重读书架，进度与下一卷才是新的。
    if (TickerMode.valuesOf(context).enabled) {
      schedulePostFrame((_) {
        if (mounted) unawaited(_reloadShelf());
      });
    }
  }

  Future<void> _reloadShelf() async {
    if (_isGame) return;
    final int seq = ++_shelfSeq;
    final DiscoveryShelfSnapshot snapshot =
        await (widget.shelfLoader?.call() ??
            loadDiscoveryShelfSnapshot(
              ProviderScope.containerOf(context, listen: false),
              manga: widget.kinds.contains(DiscoveryMediaKind.manga),
            ));
    if (!mounted || seq != _shelfSeq) return;
    setState(() => _shelf = snapshot);
  }

  @override
  void dispose() {
    _searchDebounce.dispose();
    _queryCtrl.dispose();
    _searchFocus.dispose();
    _resultsScroll.dispose();
    super.dispose();
  }

  /// 当前（空查询下的）页面态，见 [_DiscoveryIdle]。
  _DiscoveryIdle _idleMode() {
    // 已下钻进某个目录：这是一次有明确位置的 browse，与关键词无关（BUG-1768）。
    if (_pathStack.isNotEmpty) return _DiscoveryIdle.none;
    if (_query.isNotEmpty) return _DiscoveryIdle.none;
    if (_sourceId == kDiscoveryAllSourcesId) return _DiscoveryIdle.pickSource;
    final MediaDiscoverySource? source = _host.mediaDiscoveryService.sourceById(
      _sourceId,
    );
    if (source != null && !source.capabilities.supportsBrowse) {
      return _DiscoveryIdle.queryRequired;
    }
    return _DiscoveryIdle.none;
  }

  Future<void> _load({bool append = false}) async {
    // 「空查询 = 目录浏览」是错的：聚合模式没有浏览语义（真发出去会被服务层
    // 挡下），只支持搜索的单源也只会换回一块 unsupported 牌坊。这两态一个请求
    // 都不发，正文改成引导态。
    if (_idleMode() != _DiscoveryIdle.none) {
      _loadSeq++; // 作废在途请求：晚到的结果不许回填引导态
      _listGen++;
      setState(() {
        _loading = false;
        _error = null;
        _page = 1;
        _entries.clear();
        _hasMore = false;
        _totalFailure = false;
        _retrying.clear();
        _failedPages.clear();
        _failures = const <ExternalProviderFailure>[];
        _loadMoreFailed = false;
      });
      return;
    }
    // 下钻比「产生这个目录的那次搜索」更具体：路径栈非空就必须走 browse。
    // 反过来（关键词压过路径，BUG-1768 的旧行为）会让「进文件夹」退化成重发
    // 同一次搜索。两者在这里就地互斥，请求出口只有这一个（`DiscoveryRequest`
    // 的断言把这条不变式钉死）。
    final String? path = _pathStack.isNotEmpty ? _pathStack.last.$1 : null;
    final String? query = path == null && _query.isNotEmpty ? _query : null;
    final int seq = ++_loadSeq;
    if (!append) _listGen++;
    // 新一轮（非追加）结果从顶部开始，不停在上一轮列表的位置。
    if (!append && _resultsScroll.hasClients) _resultsScroll.jumpTo(0);
    setState(() {
      _loading = true;
      _error = null;
      if (!append) {
        _page = 1;
        _entries.clear();
        _hasMore = false;
        _totalFailure = false;
        _retrying.clear();
        _failedPages.clear();
        _revealHidden = false;
        _failures = const <ExternalProviderFailure>[];
        _loadMoreFailed = false;
        _firstBatchAt = null;
        _appendedEntries.clear();
        _appendedAt = null;
      } else {
        // 上次整页没拿到的原因（没有记在 [_failedPages] 里）随这次重发作废。
        _failures = <ExternalProviderFailure>[
          for (final ExternalProviderFailure f in _failures)
            if (_failedPages.containsKey(f.providerId)) f,
        ];
      }
    });
    try {
      final int page = _page;
      // 追加页（加载更多）不做渐进：旧条目要保序，等整页齐了再接尾。
      final DiscoveryAggregateResult
      result = await _host.mediaDiscoveryService.loadKinds(
        _activeKinds,
        (DiscoveryMediaKind kind) =>
            DiscoveryRequest(kind: kind, query: query, path: path, page: page),
        preferKind: _preferredKind,
        sourceId: _sourceId == kDiscoveryAllSourcesId ? null : _sourceId,
        // 渐进交付：快源先上屏，不等慢源（模式与漫画全源搜索一致）。
        onUpdate: append
            ? null
            : (DiscoveryAggregateResult partial) {
                if (!mounted || seq != _loadSeq) return;
                setState(() {
                  _failures = deduplicateDiscoveryFailures(partial.failures);
                  _entries
                    ..clear()
                    ..addAll(partial.entries);
                  if (_entries.isNotEmpty) _firstBatchAt ??= DateTime.now();
                });
              },
      );
      if (!mounted || seq != _loadSeq) return;
      if (append && result.isTotalFailure) {
        // 没有一个来源答话，说不出「还有没有」：不当成到底，页码退回等用户重试。
        setState(() {
          _loading = false;
          _page--;
          _loadMoreFailed = true;
          _failures = deduplicateDiscoveryFailures(<ExternalProviderFailure>[
            ..._failures,
            ...result.failures,
          ]);
        });
        return;
      }
      // 现取而不是发请求前取：途中单来源重试可能又补了条目。
      final List<DiscoveryEntry> base = append
          ? List<DiscoveryEntry>.of(_entries)
          : const <DiscoveryEntry>[];
      // 几个域一起翻页时，已经到底的那个域会把最后一页再给一遍。
      final Set<String> known = <String>{
        for (final DiscoveryEntry e in base) _entryKey(e),
      };
      final List<DiscoveryEntry> fresh = <DiscoveryEntry>[
        for (final DiscoveryEntry e in result.entries)
          if (known.add(_entryKey(e))) e,
      ];
      setState(() {
        _hasMore = result.hasMore;
        _totalFailure = !append && result.isTotalFailure;
        _failures = deduplicateDiscoveryFailures(<ExternalProviderFailure>[
          if (append) ..._failures,
          ...result.failures,
        ]);
        if (!_totalFailure) {
          for (final ExternalProviderFailure f in result.failures) {
            (_failedPages[f.providerId] ??= <int>{}).add(page);
          }
        }
        _entries
          ..clear()
          ..addAll(base)
          ..addAll(fresh);
        _loading = false;
        if (append) {
          _appendedEntries
            ..clear()
            ..addAll(fresh);
          _appendedAt = DateTime.now();
        } else if (_entries.isNotEmpty) {
          _firstBatchAt ??= DateTime.now();
        }
      });
    } on Exception catch (e) {
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _loading = false;
        if (append) {
          // 追加页失败不推翻已经显示的结果：页码退回、页尾给重试。
          _page--;
          _loadMoreFailed = true;
        } else {
          _error = e;
        }
      });
    }
  }

  /// 翻下一页（滚到底自动触发 / 页尾按钮）。在途请求、没有下一页、上一次追加
  /// 失败未重试时都不发。
  void _loadMore() {
    if (_loading || _loadMoreFailed || !_hasMore) return;
    _page++;
    unawaited(_load(append: true));
  }

  void _retryLoadMore() {
    setState(() => _loadMoreFailed = false);
    _loadMore();
  }

  static String _entryKey(DiscoveryEntry e) => switch (e) {
    DiscoveryFolder() => '${e.sourceId}\u0000dir\u0000${e.path}',
    DiscoveryResourceItem() => '${e.sourceId}\u0000${e.id}\u0000${e.kind.name}',
  };

  /// 同一个文件被小说与有声书两个域都列出来时算哪个：看扩展名是不是音频。
  DiscoveryMediaKind _preferredKind(DiscoveryResourceItem item) {
    if (_kind != null || !widget.kinds.contains(DiscoveryMediaKind.audiobook)) {
      return item.kind;
    }
    return AudiobookStorage.isAudioFile(item.title) ||
            AudiobookStorage.isAudioFile(item.id)
        ? DiscoveryMediaKind.audiobook
        : DiscoveryMediaKind.novel;
  }

  /// 只重试一个连不上的来源：补上它没拿到的那几页，并回当前列表；已列出的条目不动，
  /// 别的来源不重拉。
  Future<void> _retrySource(String sourceId) async {
    final Set<int>? pages = _failedPages[sourceId];
    if (pages == null) {
      // 不是「某几页缺它」：要么整页没拿到，要么首屏一个来源都没答话。
      if (_loadMoreFailed) return _retryLoadMore();
      return _load();
    }
    if (!_retrying.add(sourceId)) return;
    final int gen = _listGen;
    final String? path = _pathStack.isNotEmpty ? _pathStack.last.$1 : null;
    final String? query = path == null && _query.isNotEmpty ? _query : null;
    setState(() {});
    List<ExternalProviderFailure> failures = const <ExternalProviderFailure>[];
    for (final int page in pages.toList()..sort()) {
      final DiscoveryAggregateResult result = await _host.mediaDiscoveryService
          .loadKinds(
            _activeKinds,
            (DiscoveryMediaKind kind) => DiscoveryRequest(
              kind: kind,
              query: query,
              path: path,
              page: page,
            ),
            sourceId: sourceId,
            preferKind: _preferredKind,
          );
      // 期间换了一份列表：那一轮自己会带上这个来源，[_retrying] 也已由它清掉。
      if (!mounted || gen != _listGen) return;
      setState(() => _mergeRetried(result, page));
      if (result.hasFailures) {
        failures = result.failures;
        break;
      }
      pages.remove(page);
    }
    setState(() {
      _retrying.remove(sourceId);
      if (pages.isEmpty) _failedPages.remove(sourceId);
      _failures = deduplicateDiscoveryFailures(<ExternalProviderFailure>[
        for (final ExternalProviderFailure f in _failures)
          if (f.providerId != sourceId) f,
        ...failures,
      ]);
    });
  }

  /// 把单来源重试拿到的第 [page] 页并进列表。只有首页时按来源次序归位；已经翻过页就
  /// 接在尾部，不打乱用户正在看的顺序。
  void _mergeRetried(DiscoveryAggregateResult result, int page) {
    // 更早的页还有没有下一页，后来翻的页已经回答过了。
    if (page == _page) _hasMore = _hasMore || result.hasMore;
    final Set<String> known = <String>{
      for (final DiscoveryEntry e in _entries) _entryKey(e),
    };
    final List<DiscoveryEntry> fresh = <DiscoveryEntry>[
      for (final DiscoveryEntry e in result.entries)
        if (known.add(_entryKey(e))) e,
    ];
    if (fresh.isEmpty) return;
    _entries.addAll(fresh);
    if (_page == 1) {
      final List<MediaDiscoverySource> sources =
          _host.mediaDiscoveryService.sources;
      final Map<String, int> order = <String, int>{
        for (int i = 0; i < sources.length; i++) sources[i].id: i,
      };
      mergeSort<DiscoveryEntry>(
        _entries,
        compare: (DiscoveryEntry a, DiscoveryEntry b) =>
            (order[a.sourceId] ?? 0).compareTo(order[b.sourceId] ?? 0),
      );
    }
    _appendedEntries
      ..clear()
      ..addAll(fresh);
    _appendedAt = DateTime.now();
  }

  void _retryFailedSources() {
    final List<String> partial = <String>[
      for (final String id in _failedSourceIds)
        if (_failedPages.containsKey(id)) id,
    ];
    if (_loadMoreFailed) {
      _retryLoadMore();
    } else if (partial.isEmpty) {
      unawaited(_load());
      return;
    }
    for (final String id in partial) {
      unawaited(_retrySource(id));
    }
  }

  /// 连不上、且此刻没在重试的来源。
  Set<String> get _failedSourceIds => <String>{
    for (final ExternalProviderFailure f in _failures)
      if (!_retrying.contains(f.providerId)) f.providerId,
  };

  void _selectKind(DiscoveryMediaKind? kind) {
    if (kind == _kind) return;
    setState(() {
      _kind = kind;
      _pathStack.clear();
      // 选中的来源没有这个域就回到「全部来源」。
      if (!_sourcesOf(
        _activeKinds,
      ).any((MediaDiscoverySource s) => s.id == _sourceId)) {
        _sourceId = kDiscoveryAllSourcesId;
      }
    });
    unawaited(_load());
  }

  void _selectSource(String sourceId) {
    // 在目录里再点一次本来源 = 回到它的根目录。
    if (sourceId == _sourceId && _pathStack.isEmpty) return;
    setState(() {
      _sourceId = sourceId;
      _pathStack.clear();
    });
    unawaited(_load());
  }

  void _openFolder(DiscoveryFolder folder) {
    setState(() {
      // 聚合模式下点进某源的目录 = 隐式切到该源（深层路径是源内语义）。
      _sourceId = folder.sourceId;
      _pathStack.add((folder.path, folder.title));
    });
    unawaited(_load());
  }

  /// 输入中：停顿 [kDiscoverySearchDebounce] 后按 [_submitSearch] 语义自动搜索。
  ///
  /// 输入一变就作废在途请求（与视频发现页 `_scheduleSearch` 同一条纪律）：等防抖
  /// 触发才作废的话，上一个关键词晚到的结果会在用户已经在打下一个词时顶掉列表。
  void _scheduleSearch(String _) {
    _loadSeq++;
    _listGen++;
    _searchDebounce.schedule(() {
      if (mounted) _submitSearch();
    });
  }

  /// 提交搜索/清空搜索：把草稿提交成 [_query]，路径栈属于上一轮浏览，必须先清掉。
  ///
  /// 防抖触发、回车、清空三条路都走这里，所以「输入停顿自动搜」同样会清路径栈
  /// （BUG-1768：搜索词与目录路径互斥）。
  void _submitSearch() {
    _searchDebounce.cancel();
    setState(() {
      _query = _queryCtrl.text.trim();
      _pathStack.clear();
    });
    unawaited(_load());
  }

  /// 退到面包屑的第 [depth] 级（0 = 根目录，或产生这些目录的那次搜索）。
  void _popTo(int depth) {
    if (depth >= _pathStack.length) return;
    setState(() => _pathStack.length = depth);
    unawaited(_load());
  }

  /// 「接着往下找」：把「作品名 + 卷号」填进搜索框并立即搜全部来源。
  void _searchFor(String query) {
    setState(() => _sourceId = kDiscoveryAllSourcesId);
    _queryCtrl.text = query;
    _submitSearch();
  }

  Future<void> _download(DiscoveryResourceItem item) async {
    final AppModel appModel = _appModel;
    if (!item.isDownloadable) return;
    // 「解析中」只对 torrent 有意义（要先向来源取种子）；直链直接入队。
    final bool torrent = item.payloadKind == DiscoveryPayloadKind.torrent;
    final String resolvingKey = '${item.sourceId}\u0000${item.id}';
    if (torrent) {
      if (!_resolvingTorrentIds.add(resolvingKey)) return;
      if (mounted) setState(() {});
    }
    try {
      showDownloadStartNotices(
        await startDiscoveryItemDownload(
          context: context,
          appModel: appModel,
          item: item,
        ),
      );
    } finally {
      if (torrent) {
        _resolvingTorrentIds.remove(resolvingKey);
        if (mounted) setState(() {});
      }
    }
  }

  bool _streaming = false;

  /// 在线播放：书架上没有就先建一本（音频留在服务器上），然后打开。
  Future<void> _stream(DiscoveryResourceItem item) async {
    if (_streaming) return;
    _streaming = true;
    final FushiProgressDialogHandle progress = showFushiProgressDialog(
      context: context,
      title: t.audiobookshelf_stream_preparing,
    );
    MediaItem? book;
    String? failure;
    try {
      final ({SrtBook book, StandaloneSubtitleBookImport? created}) opened =
          await _host.streamAudiobook(item);
      book = await ReaderFushiSource.instance.mediaItemForBookKey(
        opened.book.bookKey,
      );
      if (book == null) failure = t.srt_epub_not_ready;
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('MediaDiscoveryPage.stream', e, stack);
      failure = t.audiobookshelf_stream_failed(
        reason: switch (e) {
          JellyfinNoAudioTracks() => t.discovery_stream_no_audio,
          JellyfinSignedOutException() ||
          JellyfinApiException(
            statusCode: 401,
          ) => t.discovery_jellyfin_session_expired,
          _ => friendlySyncErrorDetail(e),
        },
      );
    } finally {
      _streaming = false;
      progress.close();
    }
    if (!mounted) return;
    if (failure != null) {
      FushiToast.show(msg: failure, severity: ToastSeverity.error);
      return;
    }
    await _appModel.openMedia(
      ref: ref,
      mediaSource: book!.getMediaSource(appModel: _appModel),
      item: book,
    );
  }

  String _sourceDisplayName(String sourceId) =>
      _host.mediaDiscoveryService.sourceById(sourceId)?.displayName ?? sourceId;

  /// 页面动作：AI 找资源 +「⋯」。在库页 / 浏览外壳里登记进外壳的动作槽（浮动
  /// 顶栏右侧，切域随之替换）；不在外壳里时排在搜索行末尾。
  List<Widget> _buildActions() => <Widget>[
    if (widget.onAiAcquire case final ValueChanged<String> onAiAcquire)
      DiscoveryAiAcquireButton(
        key: const ValueKey<String>('media-discovery-ai-acquire'),
        onPressed: () => onAiAcquire(_queryCtrl.text),
      ),
    _buildMoreMenu(),
  ];

  /// 「⋯」：刷新、管理来源、隐藏无做种、隐藏疑似漫画、Nyaa 质量过滤。后三项是持久化
  /// 偏好，各自只在对当前结果有意义时出现；被它们藏掉的条数在结果尾的「已隐藏 n 条」
  /// 行可见。
  Widget _buildMoreMenu() {
    final bool canRefresh = _idleMode() == _DiscoveryIdle.none;
    final bool mangaItem =
        _activeKinds.contains(DiscoveryMediaKind.novel) && _hasContentHints;
    final VoidCallback? manage = widget.onManageSources;
    final List<DiscoveryQualityFilter> qualityFilters = _qualityFilters;
    return FushiOverflowMenu<VoidCallback>(
      key: const ValueKey<String>('discovery_more_menu'),
      tooltip: t.common_more_actions,
      onSelected: (VoidCallback action) => action(),
      items: <PopupMenuEntry<VoidCallback>>[
        FushiPopupMenuItem<VoidCallback>(
          key: const ValueKey<String>('discovery_refresh'),
          label: t.refresh,
          icon: FushiIcons.refresh,
          enabled: canRefresh,
          value: () => unawaited(_load()),
        ),
        if (manage != null)
          FushiPopupMenuItem<VoidCallback>(
            key: const ValueKey<String>('discovery_manage_sources'),
            label: t.manga_discovery_empty_action,
            icon: FushiIcons.settings,
            value: manage,
          ),
        if (_hasSeederEntries)
          FushiPopupMenuItem<VoidCallback>(
            key: const ValueKey<String>('discovery_filter_hide_zero_seeders'),
            label: t.discovery_filter_hide_zero_seeders,
            icon: FushiIcons.filter,
            selected: _hideZeroSeeders,
            value: () => _setHideZeroSeeders(!_hideZeroSeeders),
          ),
        if (mangaItem)
          FushiPopupMenuItem<VoidCallback>(
            key: const ValueKey<String>(
              'discovery_filter_hide_suspected_manga',
            ),
            label: t.discovery_filter_hide_suspected_manga,
            icon: FushiIcons.filter,
            selected: _hideSuspectedManga,
            value: () => _setHideSuspectedManga(!_hideSuspectedManga),
          ),
        for (final DiscoveryQualityFilter f in qualityFilters)
          FushiPopupMenuItem<VoidCallback>(
            key: ValueKey<String>('discovery_nyaa_filter_${f.index}'),
            label: f.label,
            selected: _selectedQualityFilter(qualityFilters) == f.index,
            value: () => _setQualityFilter(f.index),
          ),
      ],
    );
  }

  // ───────────── 搜索框与筛选 ─────────────

  /// 搜索框。宽屏空闲（「全部来源」还没搜）时是整页的主角：大标题 + 大搜索框 + 里面
  /// 的主按钮；其余时候是一行普通搜索框。两种样子是同一个输入框，敲字不丢焦点。
  Widget _buildSearch(
    BuildContext context, {
    required bool rail,
    required bool actionsInShell,
  }) {
    final bool hero = rail && _idleMode() == _DiscoveryIdle.pickSource;
    final int count = _searchableCount;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (hero)
          Padding(
            key: const ValueKey<String>('discovery_idle_title'),
            padding: const EdgeInsets.only(top: 20, bottom: 18),
            child: Semantics(
              header: true,
              child: Text(
                _isGame
                    ? t.discovery_idle_title_games
                    : t.discovery_idle_title_books,
                style: context.fushiType.headlineMedium.copyWith(
                  height: 1.25,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ),
        Row(
          key: const ValueKey<String>('discovery_search_row'),
          spacing: 8,
          children: <Widget>[
            Expanded(
              child: FushiSearchBar(
                fieldKey: const ValueKey<String>('discovery_search_field'),
                clearButtonKey: const ValueKey<String>(
                  'discovery_search_clear',
                ),
                focusId: const FushiFocusId('discovery-search'),
                size: hero
                    ? FushiSearchFieldSize.hero
                    : FushiSearchFieldSize.page,
                controller: _queryCtrl,
                focusNode: _searchFocus,
                hintText: _sourceId != kDiscoveryAllSourcesId
                    ? t.discovery_search_hint_source(
                        source: _sourceDisplayName(_sourceId),
                      )
                    : widget.kinds.contains(DiscoveryMediaKind.novel)
                    ? t.discovery_search_hint_books
                    : t.discovery_search_hint,
                onQueryChanged: _scheduleSearch,
                onSubmitted: (String _) => _submitSearch(),
                onClear: _submitSearch,
                trailing: <Widget>[
                  if (hero && count > 0)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(
                        start: 4,
                        end: 4,
                      ),
                      child: FushiFilledButton(
                        key: const ValueKey<String>('discovery_search_submit'),
                        onPressed: _submitSearch,
                        child: Text(t.discovery_search_in_sources(n: count)),
                      ),
                    ),
                ],
              ),
            ),
            if (!actionsInShell) ..._buildActions(),
          ],
        ),
      ],
    );
  }

  /// 搜索框下一行：媒体域 chip（多域时常驻，决定查哪些来源），行尾是
  /// 「n 个来源 · 显示 m 条」；窄屏放不下两样，条数另起一行。
  Widget _buildFilterRow(
    BuildContext context, {
    required bool wide,
    required String? summary,
  }) {
    final List<Widget> chips = <Widget>[
      if (widget.kinds.length > 1) ...<Widget>[
        FushiSelectableChip(
          key: const ValueKey<String>('discovery_kind_all'),
          label: t.discovery_kind_all,
          selected: _kind == null,
          onSelected: (_) => _selectKind(null),
        ),
        for (final DiscoveryMediaKind kind in widget.kinds)
          FushiSelectableChip(
            key: ValueKey<String>('discovery_kind_${kind.name}'),
            label: discoveryMediaKindLabel(kind),
            selected: _kind == kind,
            onSelected: (_) => _selectKind(kind),
          ),
      ],
    ];
    if (chips.isEmpty && summary == null) return const SizedBox.shrink();
    final double page = FushiDesignTokens.of(context).spacing.page;
    final Widget chipBar = HorizontalDragScrollable(
      child: SingleChildScrollView(
        key: const ValueKey<String>('discovery_filter_bar'),
        scrollDirection: Axis.horizontal,
        primary: false,
        padding: EdgeInsets.symmetric(horizontal: page),
        child: Row(spacing: 8, children: chips),
      ),
    );
    final Widget? count = summary == null
        ? null
        : Text(
            summary,
            key: const ValueKey<String>('discovery_results_summary'),
            style: context.fushiType.bodyMedium.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          );
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: wide
          ? Row(
              children: <Widget>[
                Expanded(child: chipBar),
                if (count != null)
                  Padding(
                    padding: EdgeInsetsDirectional.only(end: page),
                    child: count,
                  ),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 8,
              children: <Widget>[
                if (chips.isNotEmpty) chipBar,
                if (count != null)
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: page),
                    child: count,
                  ),
              ],
            ),
    );
  }

  /// 面包屑：「根目录 › … › 当前目录」，每一级都能点回去；前面是「上一级」。从搜索
  /// 结果点进目录时，第一级是那次搜索。
  Widget _buildBreadcrumb(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final List<String> levels = <String>[
      _query.isEmpty
          ? t.discovery_breadcrumb_root
          : t.discovery_results_for_query(query: _query),
      for (final (String, String) e in _pathStack) e.$2,
    ];
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Wrap(
        key: const ValueKey<String>('discovery_breadcrumb'),
        crossAxisAlignment: WrapCrossAlignment.center,
        children: <Widget>[
          FushiIconButton(
            key: const ValueKey<String>('discovery_breadcrumb_up'),
            icon: FushiIcons.arrowUp,
            tooltip: t.discovery_breadcrumb_up,
            onTap: () => _popTo(_pathStack.length - 1),
          ),
          for (int i = 0; i < levels.length; i++) ...<Widget>[
            if (i > 0)
              FushiIcon(
                FushiIcons.chevronRight,
                size: 18,
                color: scheme.onSurfaceVariant,
              ),
            if (i < levels.length - 1)
              FushiTextButton(
                key: ValueKey<String>('discovery_breadcrumb_$i'),
                onPressed: () => _popTo(i),
                child: Text(levels[i]),
              )
            else
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text(
                  levels[i],
                  style: context.fushiType.titleSmall.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }

  // ───────────── 正文 ─────────────

  Widget _buildBody(BuildContext context) {
    final _DiscoveryIdle idle = _idleMode();
    // 整页一个滚动视图。搜索框、筛选、状态几段的 sliver 槽位恒定，搜索框不会因为
    // 状态切换被重挂（输入中丢焦点）。
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double page = FushiDesignTokens.of(context).spacing.page;
        final bool wide =
            constraints.maxWidth - page * 2 >= kDiscoveryTableBreakpoint;
        return FushiEntranceScope(
          replayKey: Object.hash(_kind, _sourceId, idle, _pathStack.length),
          child: NotificationListener<ScrollNotification>(
            onNotification: (ScrollNotification notification) {
              if (notification.metrics.axis == Axis.vertical &&
                  idle == _DiscoveryIdle.none &&
                  discoveryShouldLoadMore(notification.metrics)) {
                _loadMore();
              }
              return false;
            },
            // 手机下拉刷新：与「⋯ › 刷新」同一判据——空闲态没有可重拉的请求，下拉
            // 直接收起。
            child: FushiRefreshIndicator(
              onRefresh: () async {
                if (idle == _DiscoveryIdle.none) await _load();
              },
              child: CustomScrollView(
                key: const ValueKey<String>('discovery-results-scroll'),
                controller: _resultsScroll,
                slivers: <Widget>[
                  // 让出叠放在上面的浮动工具区（外壳页签 / 动作 / 来源条）。
                  const SliverToBoxAdapter(
                    child: FushiFloatingChromeInsetSpacer(),
                  ),
                  SliverToBoxAdapter(
                    key: const ValueKey<String>('discovery_controls_slot'),
                    child: BrowseRailHeaderSlot(
                      padding: EdgeInsets.fromLTRB(page, 8, page, 0),
                    ),
                  ),
                  ..._buildStateSlivers(context, idle, wide: wide, page: page),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _fill(Widget child) =>
      SliverFillRemaining(hasScrollBody: false, child: child);

  Widget _filterSlot(
    BuildContext context, {
    required bool wide,
    String? summary,
  }) => SliverToBoxAdapter(
    key: const ValueKey<String>('discovery_filter_slot'),
    child: _sourceHint == null
        ? _buildFilterRow(context, wide: wide, summary: summary)
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _buildFilterRow(context, wide: wide, summary: summary),
              Padding(
                padding: EdgeInsets.fromLTRB(
                  FushiDesignTokens.of(context).spacing.page,
                  12,
                  FushiDesignTokens.of(context).spacing.page,
                  0,
                ),
                child: Text(
                  _sourceHint!,
                  key: const ValueKey<String>('discovery_source_hint'),
                  style: context.fushiType.bodySmall.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
  );

  /// 点名了一个来源时它要先说清楚的限制（[MediaDiscoverySource.hintFor]）。
  String? get _sourceHint =>
      _host.mediaDiscoveryService.sourceById(_sourceId)?.hintFor(_activeKinds);

  /// 当前状态的 sliver：没有来源 / 空闲 / 只能搜索 / 失败 / 加载 / 空 / 结果。
  List<Widget> _buildStateSlivers(
    BuildContext context,
    _DiscoveryIdle idle, {
    required bool wide,
    required double page,
  }) {
    if (_sourcesOf(widget.kinds).isEmpty) {
      final VoidCallback? connect = widget.onManageSources;
      return <Widget>[
        _fill(
          FushiPlaceholderMessage(
            key: const ValueKey<String>('discovery_no_sources'),
            icon: FushiIcons.travelExplore,
            message: t.discovery_no_sources_title,
            detail: t.discovery_no_sources_hint,
            action: connect == null
                ? null
                : FushiFilledButton.icon(
                    key: const ValueKey<String>('discovery_guide_manage'),
                    onPressed: connect,
                    icon: const FushiIcon(FushiIcons.add),
                    label: Text(t.discovery_guide_connect_server),
                  ),
          ),
        ),
      ];
    }
    switch (idle) {
      case _DiscoveryIdle.pickSource:
        final List<DiscoveryNextVolumeEntry> next = _shelf.next;
        return <Widget>[
          _filterSlot(context, wide: wide),
          if (next.isNotEmpty &&
              widget.kinds.contains(DiscoveryMediaKind.novel))
            SliverSafeArea(
              top: false,
              sliver: SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(page, 28, page, 24),
                  child: DiscoveryNextVolumes(
                    entries: next,
                    twoColumns: wide,
                    onSearch: _searchFor,
                  ),
                ),
              ),
            )
          else
            _fill(
              FushiPlaceholderMessage(
                key: const ValueKey<String>('discovery_idle_hint'),
                icon: _isGame ? FushiIcons.games : FushiIcons.travelExplore,
                message: t.discovery_source_pick_hint,
              ),
            ),
        ];
      case _DiscoveryIdle.queryRequired:
        return <Widget>[
          _filterSlot(context, wide: wide),
          _fill(
            FushiPlaceholderMessage(
              icon: FushiIcons.search,
              message: t.discovery_source_query_required,
            ),
          ),
        ];
      case _DiscoveryIdle.none:
        return _buildResultSlivers(context, wide: wide, page: page);
    }
  }

  List<Widget> _buildResultSlivers(
    BuildContext context, {
    required bool wide,
    required double page,
  }) {
    if (_error != null) {
      return <Widget>[
        _filterSlot(context, wide: wide),
        _fill(
          FushiPlaceholderMessage(
            key: const ValueKey<String>('discovery_load_error'),
            icon: FushiIcons.cloudOff,
            tone: FushiPlaceholderTone.error,
            message: t.discovery_partial_failure,
            action: FushiFilledButton.icon(
              key: const ValueKey<String>('discovery_retry'),
              onPressed: () => unawaited(_load()),
              icon: const FushiIcon(FushiIcons.refresh),
              label: Text(t.retry),
            ),
          ),
        ),
      ];
    }
    final Widget breadcrumb = SliverToBoxAdapter(
      key: const ValueKey<String>('discovery_breadcrumb_slot'),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: page),
        child: _pathStack.isEmpty
            ? const SizedBox.shrink()
            : _buildBreadcrumb(context),
      ),
    );
    if (_loading && _entries.isEmpty) {
      return <Widget>[
        _filterSlot(context, wide: wide),
        breadcrumb,
        SliverToBoxAdapter(
          child: Padding(
            key: const ValueKey<String>('discovery_loading'),
            padding: EdgeInsets.fromLTRB(page, 20, page, 0),
            child: DiscoveryResourceSkeleton(wide: wide),
          ),
        ),
      ];
    }
    if (_entries.isEmpty) {
      return <Widget>[
        _filterSlot(context, wide: wide),
        breadcrumb,
        // BUG-1770：「一个源都没成功，而且有失败」不是「没有结果」——整源失败显示
        // 成「无结果」，用户会以为那个目录是空的。
        _fill(
          _totalFailure
              ? DiscoveryAllSourcesFailed(
                  key: const ValueKey<String>('discovery_sources_unavailable'),
                  names: <String>{
                    for (final ExternalProviderFailure f in _failures)
                      _sourceDisplayName(f.providerId),
                  },
                  retryKey: const ValueKey<String>('discovery_retry'),
                  onRetry: () => unawaited(_load()),
                )
              : _buildEmpty(),
        ),
      ];
    }

    final ({
      List<DiscoveryEntry> entries,
      int hiddenIrrelevant,
      int hiddenZeroSeeders,
      int hiddenManga,
    })
    visible = _visible;
    final List<DiscoveryFolder> folders = visible.entries
        .whereType<DiscoveryFolder>()
        .toList(growable: false);
    final List<DiscoveryResourceItem> items = visible.entries
        .whereType<DiscoveryResourceItem>()
        .toList(growable: false);
    final String summary = t.discovery_results_summary(
      sources: <String>{
        for (final DiscoveryEntry e in _entries) e.sourceId,
      }.length,
      n: visible.entries.length,
    );
    final EdgeInsets inset = EdgeInsets.symmetric(horizontal: page);
    final bool hasSize = items.any(
      (DiscoveryResourceItem e) => e.sizeBytes != null,
    );
    final bool hasSeeders = items.any(
      (DiscoveryResourceItem e) => e.seeders != null,
    );
    final bool hasDate = items.any(
      (DiscoveryResourceItem e) => e.dateText != null,
    );
    DiscoveryResourceColumns columns() => DiscoveryResourceColumns(
      size: hasSize,
      seeders: hasSeeders,
      date: hasDate,
      actionSlots: _actionSlotsFor(items),
    );
    return <Widget>[
      _filterSlot(context, wide: wide, summary: summary),
      breadcrumb,
      if (_failedSourceIds.isNotEmpty)
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(page, 16, page, 0),
            child: DiscoveryFailureNotice(
              key: const ValueKey<String>('discovery_provider_warning'),
              failures: <ExternalProviderFailure>[
                for (final ExternalProviderFailure f in _failures)
                  if (_failedSourceIds.contains(f.providerId)) f,
              ],
              displayNameFor: _sourceDisplayName,
              onRetry: _retryFailedSources,
            ),
          ),
        ),
      // 筛选把结果筛到 0 条：筛选行仍在（不把自己藏掉），这里说明没有结果。
      if (visible.entries.isEmpty)
        SliverToBoxAdapter(
          child: FushiPlaceholderMessage(
            key: const ValueKey<String>('discovery_filtered_empty'),
            icon: FushiIcons.searchOff,
            message: t.discovery_empty,
          ),
        ),
      if (folders.isNotEmpty)
        SliverPadding(
          padding: inset.copyWith(top: 16),
          sliver: _buildFolders(context, folders, columns: wide ? 2 : 1),
        ),
      if (items.isNotEmpty && wide)
        SliverToBoxAdapter(
          child: Padding(
            padding: inset.copyWith(top: folders.isEmpty ? 4 : 16),
            child: AnimatedBuilder(
              animation: EngineListenable(_host.discoveryDownloadQueue),
              builder: (BuildContext context, Widget? _) =>
                  DiscoveryResourceTableHeader(columns: columns()),
            ),
          ),
        ),
      SliverPadding(
        padding: inset.copyWith(top: wide ? 0 : 12),
        sliver: _buildResultsList(items, wide: wide, columns: columns),
      ),
      if (visible.hiddenIrrelevant +
              visible.hiddenZeroSeeders +
              visible.hiddenManga >
          0)
        SliverToBoxAdapter(
          child: Padding(
            padding: inset.copyWith(top: 12),
            child: _buildHiddenNotice(
              context,
              visible.hiddenIrrelevant,
              visible.hiddenZeroSeeders,
              visible.hiddenManga,
            ),
          ),
        ),
      _buildFooter(page),
    ];
  }

  Widget _buildEmpty() => FushiPlaceholderMessage(
    key: const ValueKey<String>('discovery_empty'),
    icon: FushiIcons.searchOff,
    message: t.discovery_empty,
  );

  /// 结果尾的「已隐藏 K 条疑似不相关 / N 条无人做种 / M 条疑似漫画 · 显示」行，
  /// 点一下临时显示全部（不改偏好）。
  Widget _buildHiddenNotice(
    BuildContext context,
    int hiddenIrrelevant,
    int hiddenZeroSeeders,
    int hiddenManga,
  ) {
    final String text = <String>[
      if (hiddenIrrelevant > 0)
        t.discovery_hidden_irrelevant_count(n: hiddenIrrelevant),
      if (hiddenZeroSeeders > 0)
        t.discovery_hidden_zero_seeders_count(n: hiddenZeroSeeders),
      if (hiddenManga > 0)
        t.discovery_hidden_suspected_manga_count(n: hiddenManga),
    ].join(' · ');
    return Row(
      children: <Widget>[
        Expanded(
          child: Text(
            text,
            style: context.fushiType.bodyMedium.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        FushiTextButton(
          key: const ValueKey<String>('discovery_hidden_reveal'),
          onPressed: () => setState(() => _revealHidden = true),
          child: Text(t.discovery_hidden_show),
        ),
      ],
    );
  }

  /// 页尾：翻页失败的重试、手动加载更多、加载中。玻璃设计下首页 extendBody，悬浮
  /// 导航胶囊的高度并进了 MediaQuery 底部 padding：垫到胶囊之上，否则最后几行被盖住。
  Widget _buildFooter(double page) => SliverSafeArea(
    top: false,
    sliver: SliverToBoxAdapter(
      child: Padding(
        padding: EdgeInsets.fromLTRB(page, 8, page, 24),
        child: FushiLoadMoreFooter(
          status: FushiLoadMoreStatus.of(
            hasMore: _hasMore,
            // 首页渐进交付也算：先到的来源已经上屏，还有来源没回来。
            loading: _loading,
            failed: _loadMoreFailed,
          ),
          // 自动翻页之外的兜底：键盘 / 手柄焦点走到页尾、或首页不满一屏没有滚动
          // 事件可等时，仍能手动拉下一页。
          onLoadMore: _loadMoreFailed ? _retryLoadMore : _loadMore,
          buttonKey: const ValueKey<String>('discovery_load_more'),
          retryKey: const ValueKey<String>('discovery_load_more_retry'),
        ),
      ),
    ),
  );

  // ───────────── 目录与结果行 ─────────────

  Widget _buildFolders(
    BuildContext context,
    List<DiscoveryFolder> folders, {
    required int columns,
  }) => SliverList.builder(
    itemCount: (folders.length / columns).ceil(),
    itemBuilder: (BuildContext context, int row) => IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 32,
        children: <Widget>[
          for (int c = 0; c < columns; c++)
            Expanded(
              child: row * columns + c < folders.length
                  ? _DiscoveryResultEntrance(
                      key: ObjectKey(folders[row * columns + c]),
                      batchAt: _firstBatchAt,
                      index: row * columns + c,
                      child: _buildFolder(context, folders[row * columns + c]),
                    )
                  : const SizedBox.shrink(),
            ),
        ],
      ),
    ),
  );

  Widget _buildFolder(BuildContext context, DiscoveryFolder folder) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final TextStyle small = context.fushiType.bodyMedium.copyWith(
      color: scheme.onSurfaceVariant,
    );
    // 「全部来源」的结果里，目录自己不带来源名，看不出是哪个站的。
    final String detail = <String>[
      if (_sourceId == kDiscoveryAllSourcesId)
        _sourceDisplayName(folder.sourceId),
      if (folder.note?.trim() case final String note when note.isNotEmpty) note,
    ].join(' · ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SizedBox(
          height: 1,
          child: ColoredBox(color: discoveryRuleColor(context)),
        ),
        Expanded(
          child: FushiCard(
            key: ValueKey<String>(
              'discovery_folder_${folder.sourceId}_${folder.path}',
            ),
            color: Colors.transparent,
            borderColor: discoveryFlatBorder(context),
            borderRadius: BorderRadius.circular(FushiRadii.controlValue),
            padding: const EdgeInsets.symmetric(vertical: 8),
            pressScale: false,
            onTap: () => _openFolder(folder),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 42),
              child: Row(
                spacing: 12,
                children: <Widget>[
                  FushiIcon(
                    FushiIcons.filled(FushiIcons.folder),
                    size: 22,
                    color: scheme.primary,
                  ),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          folder.title,
                          style: context.fushiType.titleMedium.copyWith(
                            height: 1.35,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (detail.isNotEmpty) Text(detail, style: small),
                      ],
                    ),
                  ),
                  if (folder.itemCount case final int count)
                    Text(t.series_item_count(n: count), style: small.tabular),
                  FushiIcon(
                    FushiIcons.chevronRight,
                    size: 20,
                    color: scheme.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// 结果表，长列表懒建。错峰进场——首批按可见序播一次；翻页追加的只给新行播（序号从
  /// 新一页的第一条算），已在屏上的旧行不重播；滚动带出来的行直接出现（不拖影）。
  Widget _buildResultsList(
    List<DiscoveryResourceItem> entries, {
    required bool wide,
    required DiscoveryResourceColumns Function() columns,
  }) {
    final DiscoveryDownloadQueue queue = _host.discoveryDownloadQueue;
    final Map<DiscoveryEntry, int> order = Map<DiscoveryEntry, int>.identity();
    int first = 0;
    int appended = 0;
    for (final DiscoveryEntry e in entries) {
      order[e] = _appendedEntries.contains(e) ? appended++ : first++;
    }
    return AnimatedBuilder(
      animation: EngineListenable(queue),
      builder: (BuildContext context, Widget? _) {
        final DiscoveryResourceColumns rowColumns = columns();
        return SliverList.builder(
          itemCount: entries.length,
          itemBuilder: (BuildContext context, int index) {
            final DiscoveryResourceItem entry = entries[index];
            // 窗口判定在行**挂载**那一刻做（[_DiscoveryResultEntrance] 只读一次）：
            // 懒列表滚动时才建出来的行要看「此刻」是否仍在窗口内，不能用整页 build
            // 时算好的布尔（那样页面不重建时滚出来的行全会补播进场）。
            return _DiscoveryResultEntrance(
              key: ObjectKey(entry),
              batchAt: _appendedEntries.contains(entry)
                  ? _appendedAt
                  : _firstBatchAt,
              index: order[entry] ?? index,
              child: _buildItem(
                context,
                entry,
                queue,
                wide: wide,
                columns: rowColumns,
              ),
            );
          },
        );
      },
    );
  }

  /// 行尾要留几格（取本表里最多的那一行）：EPUB / PDF 的行有「下载」+「按漫画导入」，
  /// 要人机验证的失败行有「在浏览器中打开」+「重试」，能在线播放的行再加一格
  /// （见 [_buildItemActions]）。
  int _actionSlotsFor(List<DiscoveryResourceItem> items) {
    final Set<(String, String)> challenged = <(String, String)>{
      for (final DiscoveryDownloadTask task
          in _host.discoveryDownloadQueue.tasks)
        if (task.challengeUrl != null) (task.item.sourceId, task.item.id),
    };
    int slots = 1;
    for (final DiscoveryResourceItem item in items) {
      final bool two =
          item.mangaOption != DiscoveryMangaOption.unavailable ||
          challenged.contains((item.sourceId, item.id));
      slots = max(slots, (two ? 2 : 1) + (_canStream(item) ? 1 : 0));
    }
    return slots;
  }

  /// 标题下的小标签：语义标签（信任 / 转载、疑似漫画、有声书）在前，下载方式
  /// （BT / 直链）+ 外部来源在后——发现源大多是第三方站点，用户要在点「下载」之前就
  /// 知道这条走 P2P 还是 HTTP（10-09 所有者）。用户自配的服务器不标外部来源。
  List<Widget> _buildTags(BuildContext context, DiscoveryResourceItem item) {
    final ({Color background, Color foreground}) tag = fushiNeutralTagColors(
      context,
    );
    Widget neutral(String text, {Key? key, FushiStatusTone? tone}) => FushiTag(
      key: key,
      text: text,
      dense: true,
      backgroundColor: tag.background,
      foregroundColor: tone == null
          ? tag.foreground
          : fushiStatusColor(context, tone),
    );
    return <Widget>[
      if (item.remake)
        neutral(
          t.discovery_badge_remake,
          key: const ValueKey<String>('discovery_badge_remake'),
          tone: FushiStatusTone.error,
        )
      else if (item.trusted)
        neutral(
          t.discovery_badge_trusted,
          key: const ValueKey<String>('discovery_badge_trusted'),
          tone: FushiStatusTone.success,
        ),
      if (item.contentHint == DiscoveryContentHint.manga)
        neutral(t.discovery_content_hint_manga, tone: FushiStatusTone.warning),
      if (_kind == null && item.kind == DiscoveryMediaKind.audiobook)
        neutral(t.discovery_kind_audiobook),
      if (item.isDownloadable)
        DownloadSourceTags(
          method: discoveryTransferMethodOf(item.payloadKind),
          external: isExternalDiscoverySource(
            _host.mediaDiscoveryService,
            item.sourceId,
          ),
        ),
    ];
  }

  Widget _buildItem(
    BuildContext context,
    DiscoveryResourceItem item,
    DiscoveryDownloadQueue queue, {
    required bool wide,
    required DiscoveryResourceColumns columns,
  }) {
    // 直链任务的状态写在行里；种子交给下载模块后不在这条队列里。
    final DiscoveryDownloadTask? latest =
        item.payloadKind == DiscoveryPayloadKind.httpFile
        ? latestDiscoveryDownloadTask(
            queue.tasks,
            sourceId: item.sourceId,
            id: item.id,
          )
        : null;
    final DiscoveryDownloadTask? task =
        latest?.status == DiscoveryDownloadStatus.cancelled ? null : latest;
    final bool running = task?.status == DiscoveryDownloadStatus.running;
    final bool failed = task?.status == DiscoveryDownloadStatus.failed;
    final bool onShelf = task == null && _shelf.index.contains(item);
    final String cover = item.coverUrl?.trim() ?? '';
    final String source = _sourceDisplayName(item.sourceId);
    final int? size = item.sizeBytes;
    final bool canDownload = item.isDownloadable && !queue.isPending(item);
    return DiscoveryResourceRow(
      key: ValueKey<String>('discovery_item_${item.sourceId}_${item.id}'),
      statusKey: task == null
          ? null
          : ValueKey<String>('discovery-inline-status-${task.status.name}'),
      title: item.title,
      source: source,
      wide: wide,
      columns: columns,
      // 窄屏把宽度让给标题，只有来源给了封面才占这一格。
      leading: wide || cover.isNotEmpty
          ? DiscoveryResourceLeading(
              // 私有目录（Komga 等）的封面要带源给的凭据头，否则 401 永远是
              // 占位图（BUG-3535）。头只由源按同源规则填。
              cover: cover.isEmpty
                  ? null
                  : discoveryCoverImage(cover, item.coverHeaders),
              source: source,
              shapeIndex: _sourcesOf(
                widget.kinds,
              ).indexWhere((MediaDiscoverySource s) => s.id == item.sourceId),
              square: item.kind == DiscoveryMediaKind.game,
            )
          : null,
      tags: _buildTags(context, item),
      notes: <String>[if (item.note != null) item.note!],
      sizeText: size == null ? null : formatDiscoveryBytes(size),
      seeders: item.seeders,
      leechers: item.leechers,
      dateText: item.dateText == null
          ? null
          : formatDiscoveryDate(item.dateText!),
      status: task != null
          ? discoveryDownloadStatusLabel(task, queue.maxAutoRetries)
          : onShelf
          ? t.discovery_on_shelf
          : null,
      statusIsError: failed,
      showProgress: running,
      progress: task == null ? null : discoveryDownloadProgress(task),
      // 未隐藏时无人做种的灰显：死种能看到，但一眼分得出。
      dimmed: item.seeders == 0,
      actions: _buildItemActions(
        context,
        item,
        queue,
        task: task,
        onShelf: onShelf,
        canDownload: canDownload,
      ),
      onTap: canDownload ? () => unawaited(_download(item)) : null,
    );
  }

  bool _canStream(DiscoveryResourceItem item) =>
      _host.mediaDiscoveryService.sourceById(item.sourceId)?.canStream(item) ??
      false;

  /// 行尾动作：来源支持在线播放时最前面放「在线播放」（正在下载 / 已在书架也照给，
  /// 点了就是打开），后面跟下载动作。
  List<Widget> _buildItemActions(
    BuildContext context,
    DiscoveryResourceItem item,
    DiscoveryDownloadQueue queue, {
    required DiscoveryDownloadTask? task,
    required bool onShelf,
    required bool canDownload,
  }) => <Widget>[
    if (_canStream(item))
      FushiIconButton(
        key: const ValueKey<String>('discovery-stream'),
        icon: FushiIcons.play,
        tooltip: t.discovery_stream_play,
        onTap: () => unawaited(_stream(item)),
      ),
    ..._buildDownloadActions(
      context,
      item,
      queue,
      task: task,
      onShelf: onShelf,
      canDownload: canDownload,
    ),
  ];

  /// 下载动作：解析种子中转圈 / 下载中取消 / 失败重试 / 下载完成 / 已在书架 / 下载。
  /// 已在书架的行点一下仍可再下一份。
  List<Widget> _buildDownloadActions(
    BuildContext context,
    DiscoveryResourceItem item,
    DiscoveryDownloadQueue queue, {
    required DiscoveryDownloadTask? task,
    required bool onShelf,
    required bool canDownload,
  }) {
    if (_resolvingTorrentIds.contains('${item.sourceId}\u0000${item.id}')) {
      return const <Widget>[
        SizedBox.square(
          dimension: 20,
          child: FushiCircularProgressIndicator(strokeWidth: 2),
        ),
      ];
    }
    if (task != null && !task.isFinished) {
      return <Widget>[
        FushiIconButton(
          key: const ValueKey<String>('discovery-inline-status-cancel'),
          icon: FushiIcons.close,
          tooltip: t.manga_chapter_download_cancel_action,
          onTap: () => queue.cancel(task),
        ),
      ];
    }
    if (task != null && task.status == DiscoveryDownloadStatus.failed) {
      final Uri? challenge = task.challengeUrl;
      return <Widget>[
        if (challenge != null)
          FushiIconButton(
            key: const ValueKey<String>(
              'discovery-inline-status-challenge-browser',
            ),
            icon: FushiIcons.openInNew,
            tooltip: t.discovery_download_challenge_open_browser,
            onTap: () =>
                unawaited(openDownloadGatewayChallengeInBrowser(challenge)),
          ),
        FushiIconButton(
          key: const ValueKey<String>('discovery-inline-status-retry'),
          icon: FushiIcons.refresh,
          tooltip: t.retry,
          onTap: () => queue.retry(task),
        ),
        // 当漫画导不进去，重试还是同一个结果：给出改当书导入。
        if (task.canRetryAsBook)
          FushiIconButton(
            key: const ValueKey<String>('discovery-inline-status-as-book'),
            icon: FushiIcons.books,
            tooltip: t.discovery_download_as_book,
            onTap: () => queue.retryAsBook(task),
          ),
      ];
    }
    if (task != null || onShelf) {
      return <Widget>[
        FushiTooltip(
          message: onShelf
              ? t.discovery_on_shelf
              : task?.importOutcome?.alreadyInLibrary ?? false
              ? t.download_task_already_in_library
              : t.download_task_status_completed,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: FushiIcon(
              FushiIcons.success,
              size: 22,
              color: Theme.of(context).colorScheme.primary,
            ),
          ),
        ),
      ];
    }
    if (!canDownload) return const <Widget>[];
    final Widget download = FushiIconButton(
      icon: FushiIcons.download,
      tooltip: t.anime_download_generic_download,
      onTap: () => unawaited(_download(item)),
    );
    if (item.mangaOption != DiscoveryMangaOption.offered) {
      return <Widget>[download];
    }
    return <Widget>[
      FushiIconButton(
        key: const ValueKey<String>('discovery-download-as-manga'),
        icon: FushiIcons.manga,
        tooltip: t.manga_import_detected_confirm,
        onTap: () => unawaited(_download(item.asManga())),
      ),
      download,
    ];
  }

  @override
  Widget build(BuildContext context) {
    // 「搜索 N 个来源」、「⋯」里的过滤选中项与结果的隐藏条件都跟着这几项偏好走。
    ref.watch(
      preferencesRepositoryProvider.select(
        (PreferencesRepository prefs) => (
          prefs.discoveryNyaaQualityFilter,
          prefs.discoveryHideZeroSeeders,
          prefs.discoveryHideSuspectedManga,
        ),
      ),
    );
    final Widget? navigation = widget.navigation;
    // 在库页 / 浏览外壳里：动作（AI / ⋯）登记进外壳的动作槽，画在浮动顶栏右侧
    // （[FushiPageHeader] 自己按可见性登记，切域随之替换）。外壳外排在搜索行末尾。
    final bool actionsInShell =
        FushiShellTitleScope.maybeActionsSlotOf(context) != null;
    final List<MediaDiscoverySource> sources = _sourcesOf(_activeKinds);
    // 一个来源都没有：左栏与搜索框都没有意义，整页只说怎么添加。
    final bool empty = _sourcesOf(widget.kinds).isEmpty;
    return DesktopContentLayout(
      kind: DesktopContentKind.readerShelf,
      child: FushiFloatingChromeOverlay(
        chrome: navigation != null || actionsInShell
            ? FushiPageHeader.customTitle(
                title: navigation ?? const SizedBox.shrink(),
                actions: actionsInShell ? _buildActions() : const <Widget>[],
              )
            : const SizedBox.shrink(),
        child: BrowseRailScaffold(
          focusIdPrefix: 'discovery-source-${widget.kinds.first.name}',
          compactStyle: BrowseRailCompactStyle.glyph,
          sections: empty
              ? const <BrowseRailSection>[]
              : mediaDiscoveryRailSections(
                  sources: sources,
                  selectedId: _sourceId,
                  onSelect: _selectSource,
                  failedIds: _failedSourceIds,
                  onRetry: (String id) => unawaited(_retrySource(id)),
                  onAdd: widget.onManageSources,
                ),
          headerBuilder: empty
              ? null
              : (BuildContext context, {required bool rail}) => _buildSearch(
                  context,
                  rail: rail,
                  actionsInShell: actionsInShell,
                ),
          child: Builder(builder: _buildBody),
        ),
      ),
    );
  }
}

/// 进场窗口：一批结果到达后多久之内挂载的块还播错峰进场。由动效令牌推出
/// （错峰排满一轮 + 一个 medium 时长），不另立时长常量。
final Duration _kResultsEntranceWindow =
    FushiMotion.staggerStep * FushiMotion.staggerMaxItems + FushiMotion.medium;

bool _withinEntranceWindow(DateTime? at) =>
    at != null && DateTime.now().difference(at) <= _kResultsEntranceWindow;

/// 一个结果块的进场：挂载时判一次「所属批次（首批 / 某次翻页追加）是否仍在
/// 进场窗口内」，之后不再改判——`enabled` 中途翻转会让 [FushiEntranceScope]
/// 换代、把正在播的进场直接跳到终态。
class _DiscoveryResultEntrance extends StatefulWidget {
  const _DiscoveryResultEntrance({
    required this.batchAt,
    required this.index,
    required this.child,
    super.key,
  });

  /// 所属批次上屏的时刻；null = 不播。
  final DateTime? batchAt;

  /// 批次内的错峰序号。
  final int index;
  final Widget child;

  @override
  State<_DiscoveryResultEntrance> createState() =>
      _DiscoveryResultEntranceState();
}

class _DiscoveryResultEntranceState extends State<_DiscoveryResultEntrance> {
  late final bool _open = _withinEntranceWindow(widget.batchAt);

  @override
  Widget build(BuildContext context) => FushiEntranceScope(
    enabled: _open,
    child: FushiStaggeredEntrance(index: widget.index, child: widget.child),
  );
}

/// 发现页资源行的封面 provider：把源给的封面请求头原样交给磁盘缓存图片加载器
/// （BUG-3535）。空表按「无头」处理——匿名封面不必因为一个空 Map 而换一种
/// provider 形态。
AppCachedHttpImage discoveryCoverImage(
  String url,
  Map<String, String>? headers,
) => AppCachedHttpImage(
  url,
  headers: headers == null || headers.isEmpty ? null : headers,
);
