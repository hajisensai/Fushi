/// 视频库页的筛选状态与规格探测批队列（#5556 拆 `home_video_page.dart` 的第一块）。
///
/// 页面只负责把控件接到这里、监听后重建；筛选档位、它们在各分区的生效口径、条目判定、
/// 复位，以及「规格」筛选触发的批量补解析都只在本文件写一次。不读 `BuildContext` /
/// `Ref`，页面侧的输入（分区、搜索词、来源行、偏好）经构造时交入的读取口现读，不在
/// 这里存第二份。纯状态，与设计系统无关。
library;

import 'dart:async' show unawaited;
import 'dart:math' show min;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:fushi/src/media/video/video_home_layout.dart';
import 'package:fushi/src/media/video/video_library_section.dart';
import 'package:fushi/src/media/video/video_specs_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/disc/disc_format.dart';
import 'package:fushi_engine/media/video/video_duration_probe.dart'
    show VideoProbeFacts, VideoStreamFacts;

/// 「全部视频」分区的布局：封面网格 / 紧凑列表。
enum VideoAllVideosLayout { grid, list }

/// 视频库页筛选状态的唯一所有者。任何一档变化、或规格结论回来需要重筛时通知一次。
///
/// 除系列归属（[seriesFilter]，存在偏好里）外都不持久化——与搜索词同一决定：下次
/// 进库还挂着上次的筛选只会让人以为库空了。
class VideoLibraryFilterController extends ChangeNotifier {
  VideoLibraryFilterController({
    required VideoLibrarySection Function() section,
    required String Function() searchQuery,
    required Map<int, MediaSourceRow> Function() sourcesById,
    required VideoSeriesFilter Function() readSeriesFilter,
    required void Function(VideoSeriesFilter value) writeSeriesFilter,
    required DiscFormatResolver Function() discFormats,
    required VoidCallback Function(void Function(VideoSpecsService service))
    followSpecs,
  }) : _section = section,
       _searchQuery = searchQuery,
       _sourcesById = sourcesById,
       _readSeriesFilter = readSeriesFilter,
       _writeSeriesFilter = writeSeriesFilter,
       _discFormats = discFormats,
       _followSpecs = followSpecs;

  final VideoLibrarySection Function() _section;
  final String Function() _searchQuery;
  final Map<int, MediaSourceRow> Function() _sourcesById;
  final VideoSeriesFilter Function() _readSeriesFilter;
  final void Function(VideoSeriesFilter value) _writeSeriesFilter;

  final DiscFormatResolver Function() _discFormats;

  /// 跟随当前的规格服务：立即交出现在的实例，换库后再交出新的；返回停止跟随。
  final VoidCallback Function(void Function(VideoSpecsService service))
  _followSpecs;

  VideoAllVideosLayout _allVideosLayout = VideoAllVideosLayout.grid;
  VideoYearFilter _yearFilter = const VideoYearFilter.all();
  VideoWatchStatusFilter _watchStatusFilter = VideoWatchStatusFilter.all;
  VideoArchiveFilter _archiveFilter = VideoArchiveFilter.all;
  VideoMediaTypeFilter _mediaTypeFilter = VideoMediaTypeFilter.all;
  VideoExtrasFilter _extrasFilter = VideoExtrasFilter.all;
  int? _sourceFilter;
  Set<VideoSpecFilter> _specFilters = const <VideoSpecFilter>{};

  /// 规格筛选含 4K / HDR 时跟着的规格服务，与在它那里开的需求。三者同生同灭：
  /// 判定、交批、收结论（需求的回调）用的都是同一个实例。
  VoidCallback? _stopFollowingSpecs;
  VideoSpecsService? _specs;
  VideoSpecsDemand? _specsDemand;

  /// 规格筛选判过、但规格还没有结论的路径：攒成一批在帧后交给解析器 / 规格服务，
  /// 不在 build 里逐条发 IO。交过没有、要不要再探由需求（[_specsDemand]）记。
  final Set<String> _pendingDiscResolve = <String>{};
  final Set<String> _pendingSpecPrime = <String>{};

  /// 上次重筛之后：需求又推进了哪些文件（同一个反复搁下只算一个）、其中有没有命中
  /// 4K / HDR 的；攒到 [_refilterBatch] 个就重筛一次。
  final Set<String> _progressedSinceRefilter = <String>{};
  bool _hitSinceRefilter = false;
  int _refilterBatch = 1;

  /// 一批最多攒多少条。
  static const int _kMaxRefilterBatch = 32;

  /// 页面在不在用户眼前（[setActive]）；不在时要重筛只记一笔 [_refilterDeferred]。
  bool _active = true;
  bool _refilterDeferred = false;
  int _specResultsRevision = 0;

  bool _disposed = false;

  // ── 选中的档位 ────────────────────────────────────────────────────

  VideoAllVideosLayout get allVideosLayout => _allVideosLayout;

  void setAllVideosLayout(VideoAllVideosLayout value) {
    _allVideosLayout = value;
    notifyListeners();
  }

  /// TODO-2486：年份筛选（条目刮削年份）。
  VideoYearFilter get yearFilter => _yearFilter;

  void setYearFilter(VideoYearFilter value) {
    _yearFilter = value;
    notifyListeners();
  }

  VideoWatchStatusFilter get watchStatusFilter => _watchStatusFilter;

  void setWatchStatusFilter(VideoWatchStatusFilter value) {
    _watchStatusFilter = value;
    notifyListeners();
  }

  /// 归档筛选（已归档 = 删了原件、留下记录与封面）。
  VideoArchiveFilter get archiveFilter => _archiveFilter;

  void setArchiveFilter(VideoArchiveFilter value) {
    _archiveFilter = value;
    notifyListeners();
  }

  /// 系列归属筛选（只在「全部视频」露出）。「全部视频」把整库逐条平铺，系列的
  /// 每一集都混在里面；这个档位让用户把已归进系列的集数收掉、只看还没成系列的
  /// 散片（反过来也能只看系列内的集）。
  ///
  /// BUG-2835（用户拍板）：默认「非系列」并持久化上次选择（偏好
  /// `video_all_series_filter`）——合集成员已在系列页折成卡，平铺视图默认再铺一遍
  /// 只会把散片淹掉。与其余维度「不持久化」的理由不冲突：那些的默认是「全部」，
  /// 挂着上次的值会让人以为库空了；这一档本身就是常驻默认。值只存在偏好里，这里
  /// 不留镜像。
  VideoSeriesFilter get seriesFilter => _readSeriesFilter();

  void setSeriesFilter(VideoSeriesFilter value) {
    _writeSeriesFilter(value);
    notifyListeners();
  }

  /// BUG-2835：「全部视频」的媒体类型 / 正片特典 / 来源筛选。来源 null = 不限。
  VideoMediaTypeFilter get mediaTypeFilter => _mediaTypeFilter;

  void setMediaTypeFilter(VideoMediaTypeFilter value) {
    _mediaTypeFilter = value;
    notifyListeners();
  }

  VideoExtrasFilter get extrasFilter => _extrasFilter;

  void setExtrasFilter(VideoExtrasFilter value) {
    _extrasFilter = value;
    notifyListeners();
  }

  /// 选中的来源只以生效值（[effectiveSourceFilter]）读出：来源被删后残留的选择不该
  /// 被任何界面当真。
  void setSourceFilter(int? value) {
    _sourceFilter = value;
    notifyListeners();
  }

  /// 「规格」筛选（多选，2026-10-24 原盘交接第 9 项）：BD / UHD / DVD / 普通文件 +
  /// 4K / HDR。
  Set<VideoSpecFilter> get specFilters => _specFilters;

  /// 改「规格」筛选：含 4K / HDR 时跟随规格服务（探测陆续回来要重筛），不含时退订并
  /// 撤掉没探到的。用户动这一档就是明示要结果，之前没探成的再试一次。
  void setSpecFilters(Set<VideoSpecFilter> next) {
    _specFilters = next;
    _syncSpecsSubscription();
    _specsDemand?.retry();
    notifyListeners();
  }

  /// 规格结论（原盘 / 4K / HDR）的代次：每次因结论变化而重筛时加一。选了「规格」档位时
  /// 判定还取决于异步回来的结论，页面拿它当派生缓存键的一项——结论没变就不必对全库重判。
  int get specResultsRevision => _specResultsRevision;

  /// 页面在不在用户眼前（[isShownToUser] 且 app 在前台，页面给）。不在时停止给筛选起新的
  /// 探测，结论回来只记一笔；回到眼前时没探成的再试一次，并补一次重筛（BUG-6483）。
  void setActive(bool value) {
    if (_active == value || _disposed) return;
    _active = value;
    if (!value) {
      _specsDemand?.pause();
      return;
    }
    final bool refilter = _refilterDeferred || _hitSinceRefilter;
    _refilterDeferred = false;
    _specsDemand?.resume();
    if (refilter) _refilter();
  }

  // ── 当前分区的生效口径 ──────────────────────────────────────────────

  /// 系列归属 / 媒体类型 / 正片特典 / 来源四档的控件只在「全部视频」露出，别的分区
  /// 必须恒按「全部」过滤——否则同一个页面 State 被 tab 复用时，上个分区留下的档位会
  /// 在没有任何控件可复位的页面上隐形吃掉条目。
  bool get _isAllVideosSection => _section() == VideoLibrarySection.allVideos;

  /// 有搜索词时不套系列归属这一档（用户拍板）：搜「悲愴」要能搜到合集里的曲目，
  /// 默认的「非系列」不该让搜索静默落空。
  ///
  /// 页面的分组映射未就位时**不**退回「全部」：默认档位是「非系列」后，退回「全部」
  /// 等于每次进页都先铺满整库再缩回散片。未就位期间整页画骨架，既不拿「还不知道」
  /// 当判据筛，也不闪。
  VideoSeriesFilter get effectiveSeriesFilter =>
      _isAllVideosSection && _searchQuery().trim().isEmpty
      ? _readSeriesFilter()
      : VideoSeriesFilter.all;

  VideoMediaTypeFilter get effectiveMediaTypeFilter =>
      _isAllVideosSection ? _mediaTypeFilter : VideoMediaTypeFilter.all;

  VideoExtrasFilter get effectiveExtrasFilter =>
      _isAllVideosSection ? _extrasFilter : VideoExtrasFilter.all;

  /// 来源档只在下拉露出（≥2 个来源）且选中的来源还在时生效：来源被删或只剩一个
  /// 时下拉隐藏，残留的选择不能在没有控件可复位的情况下隐形吃掉条目。
  int? get effectiveSourceFilter {
    if (!_isAllVideosSection) return null;
    final Map<int, MediaSourceRow> sources = _sourcesById();
    return sources.length >= 2 && sources.containsKey(_sourceFilter)
        ? _sourceFilter
        : null;
  }

  /// 系列归属偏离分区默认档（只在「全部视频」露出）。
  bool get seriesFilterIsNonDefault =>
      _isAllVideosSection && _readSeriesFilter() != kDefaultVideoSeriesFilter;

  /// 筛选面板里的维度当前有没有任何一档偏离**分区默认值**（页头「筛选」按钮亮
  /// 圆点）。默认值不算「用户主动生效的筛选」（2026-10-14 用户拍板）：多数维度
  /// 默认是「全部」，「全部视频」的系列归属默认是「非系列」
  /// （[kDefaultVideoSeriesFilter]）。口径与页面的生效 chip 一致：只算当前分区真
  /// 露出、真生效的维度。
  bool get hasActivePanelFilter =>
      !_yearFilter.isAll ||
      _watchStatusFilter != VideoWatchStatusFilter.all ||
      _archiveFilter != VideoArchiveFilter.all ||
      _specFilters.isNotEmpty ||
      seriesFilterIsNonDefault ||
      effectiveMediaTypeFilter != VideoMediaTypeFilter.all ||
      effectiveExtrasFilter != VideoExtrasFilter.all ||
      effectiveSourceFilter != null;

  /// 复位面板里的全部维度（搜索词与标签各有自己的入口，不归这里），一律回到**分区
  /// 默认值**——系列归属回「非系列」并写回偏好，否则下次进库又被旧档位筛空；清完
  /// 筛选按钮的圆点与 chip 一起消失。布局不是筛选，不动。
  void clearPanelFilters() {
    _yearFilter = const VideoYearFilter.all();
    _watchStatusFilter = VideoWatchStatusFilter.all;
    _archiveFilter = VideoArchiveFilter.all;
    _mediaTypeFilter = VideoMediaTypeFilter.all;
    _extrasFilter = VideoExtrasFilter.all;
    _sourceFilter = null;
    _specFilters = const <VideoSpecFilter>{};
    _syncSpecsSubscription();
    _writeSeriesFilter(kDefaultVideoSeriesFilter);
    notifyListeners();
  }

  // ── 条目判定 ──────────────────────────────────────────────────────

  /// 本地条目过全部筛选维度（搜索、标签与分区准入由页面先做）。
  ///
  /// [isAudioOnly] 收本地路径、[isExtra] 收条目：两者要跑路径规则，只在前面的维度都
  /// 过了、且该档位用得上时才求值（每次重算都对全库求值）。
  bool matchesLocal(
    VideoBookRow book, {
    required int? airYear,
    required bool inSeries,
    required bool isAttachedExtra,
    required bool Function(String localPath) isAudioOnly,
    required bool Function(VideoBookRow book) isExtra,
  }) =>
      _yearFilter.matches(airYear) &&
      matchesVideoSeriesFilter(
        filter: effectiveSeriesFilter,
        inSeries: inSeries,
        isAttachedExtra: isAttachedExtra,
      ) &&
      matchesVideoWatchStatus(
        filter: _watchStatusFilter,
        completed: book.completedAt != null,
        lastPositionMs: book.lastPositionMs,
      ) &&
      matchesVideoArchive(
        filter: _archiveFilter,
        archived: book.archivedAt != null,
      ) &&
      matchesVideoMediaType(
        filter: effectiveMediaTypeFilter,
        isAudio: isAudioOnly(rootRegistry.localPathOrEmpty(book.videoPath)),
      ) &&
      // 特典判据要跑路径正则，「全部」档位不求值。
      (effectiveExtrasFilter == VideoExtrasFilter.all ||
          matchesVideoExtras(
            filter: effectiveExtrasFilter,
            isExtra: isExtra(book),
          )) &&
      matchesVideoSource(
        sourceFilter: effectiveSourceFilter,
        sourceId: book.sourceId,
      ) &&
      _matchesSpec(book);

  /// 远端占位条目与本地同规则过筛选。远端无刮削资料 = 未知年份桶；无完成标记按
  /// 未完成、进度取 [positionMs]；不是本机条目，谈不上归档。
  ///
  /// BUG-2835：占位 DTO 没有文件路径、不属于本机任何来源——判不出是不是音频 / 特典、
  /// 载体 / 画质，就只在这几档都「全部」时出现，不猜。
  bool matchesRemote({required bool inSeries, required int positionMs}) =>
      _yearFilter.matches(null) &&
      matchesVideoSeriesFilter(
        filter: effectiveSeriesFilter,
        inSeries: inSeries,
        // 远端占位不带本机刮削挂载信息，判不出是否特典。
        isAttachedExtra: false,
      ) &&
      matchesVideoWatchStatus(
        filter: _watchStatusFilter,
        completed: false,
        lastPositionMs: positionMs,
      ) &&
      matchesVideoArchive(filter: _archiveFilter, archived: false) &&
      effectiveMediaTypeFilter == VideoMediaTypeFilter.all &&
      effectiveExtrasFilter == VideoExtrasFilter.all &&
      effectiveSourceFilter == null &&
      _specFilters.isEmpty;

  /// 「规格」筛选判定。原盘规格（蓝光要读一次 `index.bdmv` 分 UHD）与 4K / HDR
  /// （规格服务的探测结果）都是纯读缓存；还没结论的路径攒批补解析，结论回来后重筛。
  /// 合集按成员逐条判、再折成合集卡，所以「合集里任一成员命中」即整张卡出现。
  bool _matchesSpec(VideoBookRow book) {
    if (_specFilters.isEmpty) return true;
    final String path = rootRegistry.localPathOrEmpty(book.videoPath);
    final DiscFormatResolver resolver = _discFormats();
    if (_specFilters.any(kVideoSpecCarrierFilters.contains) &&
        !resolver.isResolved(path)) {
      _queueDiscResolve(path);
    }
    // 只有含 4K / HDR 时才有。
    final VideoSpecsService? specs = _specs;
    if (specs != null &&
        !specs.isResolved(path) &&
        !_specsDemand!.contains(path)) {
      _queueSpecPrime(path);
    }
    final VideoStreamFacts? video = specs?.specsFor(path)?.video;
    return matchesVideoSpecFilter(
      selected: _specFilters,
      discFormat: resolver.peek(path),
      isDiscMember: isDiscMemberPath(path),
      is4k: _is4k(video),
      isHdr: _isHdr(video),
    );
  }

  // ── 规格探测批队列与订阅 ────────────────────────────────────────────

  bool get _wantsQuality =>
      _specFilters.contains(VideoSpecFilter.uhd4k) ||
      _specFilters.contains(VideoSpecFilter.hdr);

  void _queueDiscResolve(String path) {
    final bool first = _pendingDiscResolve.isEmpty;
    _pendingDiscResolve.add(path);
    if (!first) return;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      final List<String> batch = _pendingDiscResolve.toList();
      _pendingDiscResolve.clear();
      if (_disposed || batch.isEmpty) return;
      unawaited(_discFormats().resolveAll(batch).then((_) => _refilter()));
    });
  }

  void _queueSpecPrime(String path) {
    final bool first = _pendingSpecPrime.isEmpty;
    _pendingSpecPrime.add(path);
    if (!first) return;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      final List<String> batch = _pendingSpecPrime.toList();
      _pendingSpecPrime.clear();
      if (_disposed || batch.isEmpty) return;
      final VideoSpecsDemand? demand = _specsDemand;
      if (demand != null) unawaited(demand.want(batch));
    });
  }

  void _syncSpecsSubscription() {
    if (_wantsQuality) {
      _stopFollowingSpecs ??= _followSpecs(_bindSpecs);
    } else {
      _unfollowSpecs();
    }
  }

  void _unfollowSpecs() {
    _stopFollowingSpecs?.call();
    _stopFollowingSpecs = null;
    _bindSpecs(null);
  }

  /// 换到 [service]（null = 不要了）：旧实例上的订阅与需求一起撤掉。换成另一个实例时
  /// 通知重筛——旧库的规格不作数了，条目要在新服务上重新判、重新交。
  void _bindSpecs(VideoSpecsService? service) {
    final VideoSpecsService? previous = _specs;
    if (identical(previous, service)) return;
    _specsDemand?.close();
    _specs = service;
    _specsDemand = service?.openDemand(
      onSettled: _onSpecsSettled,
      onDeferred: (String path) => _onSpecsProgressed(<String>[path]),
      onInvalidated: _refilter,
    );
    if (!_active) _specsDemand?.pause();
    _refilterBatch = 1;
    _progressedSinceRefilter.clear();
    _hitSinceRefilter = false;
    if (previous != null && service != null) _refilter();
  }

  void _onSpecsSettled(Map<String, VideoProbeFacts?> settled) {
    _hitSinceRefilter |= settled.values.any(
      (VideoProbeFacts? facts) => _isQualityHit(facts?.video),
    );
    _onSpecsProgressed(settled.keys);
  }

  /// 需求推进了一步。没有结论的条目本来就不命中，所以只有新命中才需要重筛；命中也成批
  /// 地筛：头几条立刻上墙，之后每批翻倍到 [_kMaxRefilterBatch]，这一轮收尾时把零头也筛掉。
  /// 每条都筛一次，千来个文件就是千来次整页重建加全库重判（BUG-6483）。
  void _onSpecsProgressed(Iterable<String> paths) {
    _progressedSinceRefilter.addAll(paths);
    if (!_hitSinceRefilter) return;
    if (_progressedSinceRefilter.length < _refilterBatch &&
        !(_specsDemand?.isIdle ?? true)) {
      return;
    }
    _refilterBatch = min(_refilterBatch * 2, _kMaxRefilterBatch);
    _refilter();
  }

  bool _isQualityHit(VideoStreamFacts? video) =>
      (_specFilters.contains(VideoSpecFilter.uhd4k) && _is4k(video)) ||
      (_specFilters.contains(VideoSpecFilter.hdr) && _isHdr(video));

  static bool _is4k(VideoStreamFacts? video) => video?.resolutionLabel == '4K';

  static bool _isHdr(VideoStreamFacts? video) =>
      video?.dynamicRange.isHdr ?? false;

  /// 规格结论变了：重筛。不在用户眼前就只记一笔；解析在途时页面可能已经销毁。
  void _refilter() {
    if (_disposed) return;
    if (!_active) {
      _refilterDeferred = true;
      return;
    }
    _progressedSinceRefilter.clear();
    _hitSinceRefilter = false;
    _specResultsRevision++;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _unfollowSpecs();
    super.dispose();
  }
}
