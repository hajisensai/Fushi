import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_engine/media/video/host_episode_index.dart';
import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:fushi_engine/media/torrent/magnet_utils.dart' show isMagnetUri;
import 'package:fushi_engine/media/video/jimaku_client.dart'
    show detectSubtitleLanguage;
import 'package:fushi_engine/media/video/subtitle/subtitle_language_preference.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi/src/media/manga/mihon/mihon_manager.dart';
import 'package:fushi/src/media/video/anime_episode_downloader.dart';
import 'package:fushi/src/media/video/anime_source_book_spec.dart';
import 'package:fushi/src/media/video/online/anime_source_mpv_args.dart';
import 'package:fushi/src/media/video/session/video_quality_lock.dart';
import 'package:fushi/src/media/manga/mihon/mihon_models.dart';
import 'package:fushi/src/media/online/online_source_exception.dart';
import 'package:fushi/src/media/video/anime_source_models.dart';
import 'package:fushi/src/media/manga/mihon/mihon_runtime.dart';
import 'package:fushi/src/sync/remote_cover_fetcher.dart';
import 'package:fushi/src/sync/remote_video_client.dart';
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:fushi_engine/utils/net/deadline_get.dart';
import 'package:fushi/src/media/video/anime_source_launch_errors.dart';

/// 把一部在线作品（[MihonAnime] + 它的集列表）装成播放页能吃的 [RemoteVideoClient]。
///
/// 一集一条 [RemoteVideoInfo]，同一作品的集以 `playlist` 合集成员关联，播放页据
/// `remoteCollectionMembers` 建剧集列表并自动连播（换集 = 换成员 id）。取流走
/// 扩展的 `getVideoList`，选出的候选连同它的防盗链头一起记在本对象上，播放页紧
/// 接着的 load 经 [RemoteVideoStreamHeaders] 读到。
///
/// 本 client 不进库页的远端清单缓存（[listRemoteVideos] 只列本作品的集）。加入媒体库
/// 走 `anime_source_library.dart`（每集一行流媒体书，重开时按行里的规格重建本
/// client），整片下载走 [downloadRemoteVideo]。
class AnimeSourceVideoClient
    implements
        RemoteVideoClient,
        RemoteCoverFetcher,
        RemoteVideoStreamHeaders,
        RemoteVideoStreamVariants,
        RemoteVideoEpisodeNumber,
        RemoteVideoCollectionIsWork,
        RemoteVideoSubtitleAudioRefresh,
        RemoteVideoReopenSpec,
        RemoteVideoOnlineSourceOrigin,
        RemoteVideoClientConnections {
  AnimeSourceVideoClient({
    required this.manager,
    required this.context,
    required this.anime,
    required List<MihonEpisode> episodes,
    http.Client? httpClient,
    MihonVideo Function(List<MihonVideo> candidates)? chooseVideo,
    String? Function()? subtitleLanguageResolver,
    AnimeEpisodeDownloader? downloader,
    List<String>? episodeIds,
    this.subtitleFetchTimeout = kRemoteSubtitleFetchTimeout,
  }) : _subtitleLanguageResolver = subtitleLanguageResolver,
       _downloader = downloader ?? AnimeEpisodeDownloader(),
       episodes = List<MihonEpisode>.unmodifiable(episodes),
       _httpClient = httpClient ?? createAppHttpIoClient(),
       _chooseVideo = chooseVideo ?? chooseBestAnimeVideo {
    // [episodeIds]：从媒体库重开时用各行的 bookUid（入库时就是这里派生的 id）。
    // 重开只拿得到在线行这个子集，撞车去重的后缀依赖整份列表，按子集重算可能与
    // 入库时不同——id 一变断点 / 字幕记忆 / 行都对不上，所以直接沿用行上的身份。
    _episodeIds =
        episodeIds != null && episodeIds.length == this.episodes.length
        ? List<String>.unmodifiable(episodeIds)
        : _buildEpisodeIds();
  }

  final MihonManager manager;
  final MihonSourceContext context;
  final MihonAnime anime;

  /// 按播放顺序（集号升序）排好的集列表；[remoteVideos] 与它同序。
  final List<MihonEpisode> episodes;
  final http.Client _httpClient;
  final MihonVideo Function(List<MihonVideo> candidates) _chooseVideo;

  /// 整片下载（直链 / HLS 分片），见 [downloadRemoteVideo]。
  final AnimeEpisodeDownloader _downloader;

  /// 字幕下载（[getRemoteVideoSubtitle] 的 HTTP 分支）的总预算，测试可调短。
  final Duration subtitleFetchTimeout;

  /// 默认字幕轨的首选语言码（`resolveSubtitleDownloadLanguage` 的产物，可空）。
  ///
  /// 扩展一集常给七八条字幕轨（KickAssAnime 8 条），顺序是站点的顺序、多半英文在
  /// 前；此前盲取第一条。null = 不表态，保持扩展给的顺序（与自动下字幕同一条铁律：
  /// 不猜、只排序不过滤）。每次起播现问：用户在字幕工作台改了默认语言，下一集就跟上。
  final String? Function()? _subtitleLanguageResolver;

  String? get preferredSubtitleLanguage => _subtitleLanguageResolver?.call();

  /// 用户手动指定的线路（按集 id），优先于 [_chooseVideo]。
  ///
  /// 记的是**标签 + 下标**而不是候选对象：候选会被重新解析（见 [resolveVideos]），
  /// 重取后是一批新对象，按对象认的话要么认不出、要么认出的是上一轮那条已经过期的
  /// URL。标签是用户在菜单里看到的那个字面（画质 / 线路名），跨重取最稳。
  final Map<String, _PinnedVariant> _pinnedVideos = <String, _PinnedVariant>{};

  /// 下一次取流是否允许复用上一轮候选。
  ///
  /// 只有「同一集换线路」置真：那一刻候选是用户几秒前刚看到的菜单，重取既浪费一轮
  /// 网络往返，也可能把用户选中的那条洗没。其余入口（首开、连播下一集、失败后重试）
  /// 一律重新解析——见 [resolveVideos] 为什么不能留旧结果。
  bool _reuseCandidatesOnce = false;

  /// 每集最近一次解析出的全部候选，供作品页的「线路 / 画质」选择器复用而不重取。
  final Map<String, List<MihonVideo>> _resolvedCandidates =
      <String, List<MihonVideo>>{};

  /// 「最近一次」槽：最近一次 [remoteVideoStreamUrls] / [downloadRemoteVideo] 选中的
  /// 候选。只服务**不带集 id** 的入口——[httpHeaderFields]（播放页取当前流的头）与
  /// 线路菜单的高亮（[streamVariantIndex]）。凡是带集 id 的入口（字幕、默认字幕文件名、
  /// 字幕生成取音频）一律查 [_chosenByEpisode]，不读这个槽。
  MihonVideo? _currentVideo;

  /// 最近一次取流的集 id：播放页的线路菜单（[streamVariants]）列的就是这一集的候选。
  String? _currentEpisodeId;

  /// 每集最近一次选中的流 + 当时挑默认字幕轨用的语言（BUG：下载中心两集并发时，
  /// 先下完的那集收尾去下默认字幕，读到的「当前流」已被后开跑的那集覆盖，判成
  /// 「当前流不是这一集」→ 字幕静默丢失）。按集 id 存，谁也不覆盖谁。
  final Map<String, _ChosenStream> _chosenByEpisode = <String, _ChosenStream>{};

  /// 记下 [id] 这一集选中的 [chosen]：既进按集的表，也刷新「最近一次」槽。默认字幕
  /// 语言在此刻问一次并随集记下，[getRemoteVideoSubtitle] 下载默认轨时沿用它而不是
  /// 再问一次，保证下的就是报给播放页的那一条。
  void _recordChosen(String id, MihonVideo chosen) {
    _currentVideo = chosen;
    _currentEpisodeId = id;
    _chosenByEpisode[id] = _ChosenStream(
      video: chosen,
      subtitleLanguage: preferredSubtitleLanguage,
    );
  }

  AnimeMihonHostRuntime get _runtime => manager.animeRuntime;

  @override
  String get remoteLibrarySourceId =>
      'anime-source:${context.source.extensionPackage}:${context.source.id}';

  @override
  String get coverCacheNamespace => remoteLibrarySourceId;

  @override
  Map<String, String> get httpHeaderFields {
    final MihonVideo? video = _currentVideo;
    return video == null ? const <String, String>{} : streamHeadersFor(video);
  }

  /// 取流请求头：扩展 `mpvArgs` 白名单里的头（[AnimeSourceMpvArgs]）打底，
  /// `Video.headers` 显式给的覆盖它。播放、外挂音轨、下载、同站字幕共用。
  static Map<String, String> streamHeadersFor(MihonVideo video) {
    final AnimeSourceMpvArgs mpv = AnimeSourceMpvArgs.parse(video.mpvArgs);
    if (mpv.headers.isEmpty) return video.headers;
    return <String, String>{...mpv.headers, ...video.headers};
  }

  /// 下载 [video] 的字幕轨 [subtitleUri] 时带的请求头（kslC0cG1TS）。
  ///
  /// 上游 Aniyomi 把 `Video.headers` 设成 mpv 全局 `http-header-fields`，字幕
  /// `sub-add` 也吃同一份头，扩展按这个契约写：字幕放在第三方字幕站（mysubsplay 一类）
  /// 时，站点按 Referer / UA 防盗链，不带就回 403。旧实现照搬 `UrlStreamVideoClient`
  /// 「跨站一律不带」，可那条规则防的是**用户凭据**（WebDAV 账号密码）被发到外部内容
  /// 指定的主机；这里的头和字幕地址出自同一个扩展，不是用户凭据。
  ///
  /// 同站：全带。跨站：去掉凭据类头（Cookie / Authorization / Proxy-Authorization），
  /// 防盗链靠的 Referer / Origin / User-Agent 照带。
  @visibleForTesting
  static Map<String, String> subtitleRequestHeaders(
    MihonVideo video, {
    required Uri subtitleUri,
  }) {
    final Map<String, String> headers = streamHeadersFor(video);
    if (headers.isEmpty) return headers;
    final Uri? streamUri = Uri.tryParse(video.resolvedUrl);
    final bool sameSite =
        streamUri != null &&
        subtitleUri.scheme == streamUri.scheme &&
        subtitleUri.host == streamUri.host &&
        subtitleUri.port == streamUri.port;
    if (sameSite) return headers;
    return <String, String>{
      for (final MapEntry<String, String> e in headers.entries)
        if (!_credentialHeaderNames.contains(e.key.toLowerCase()))
          e.key: e.value,
    };
  }

  static const Set<String> _credentialHeaderNames = <String>{
    'cookie',
    'authorization',
    'proxy-authorization',
  };

  /// 候选的可选外挂音轨（EXlaIL2eKQ）：`Video.audioTracks` + `mpvArgs` 白名单里的
  /// `audio-file(s)`，按 URL 去重。语义与上游 Aniyomi 一致——播放器 `audio-add
  /// ... auto` 外挂、交给 mpv 默认选轨：流自带音轨时仍放原声（这些是替代配音），
  /// DASH 纯视频流没有自带音轨时自动选中外挂音频。
  static List<RemoteVideoExternalAudioTrack> externalAudioTracksFor(
    MihonVideo video,
  ) {
    final Set<String> seen = <String>{};
    return <RemoteVideoExternalAudioTrack>[
      for (final MihonVideoTrack track in video.audioTracks)
        if (seen.add(track.url))
          RemoteVideoExternalAudioTrack(
            url: track.url,
            label: track.lang.isEmpty ? null : track.lang,
          ),
      for (final String url in AnimeSourceMpvArgs.parse(
        video.mpvArgs,
      ).audioFiles)
        if (seen.add(url)) RemoteVideoExternalAudioTrack(url: url),
    ];
  }

  static void _logIgnoredMpvArgs(MihonVideo video) {
    final List<String> ignored = AnimeSourceMpvArgs.parse(
      video.mpvArgs,
    ).ignoredKeys;
    if (ignored.isEmpty) return;
    debugPrint(
      '[AnimeSourceVideoClient] ignoring non-whitelisted mpvArgs: '
      '${ignored.join(', ')}',
    );
  }

  /// 与 [episodes] 同序的集 id（见 [_buildEpisodeIds]）。
  late final List<String> _episodeIds;

  /// 本集在源内的稳定 id → 播放页 `bookUid`。
  String episodeVideoId(MihonEpisode episode) {
    final int index = episodes.indexOf(episode);
    return index >= 0 ? _episodeIds[index] : _baseEpisodeId(episode);
  }

  /// 收藏时记下的重开规格（[RemoteVideoReopenSpec]）：与入库在线行的
  /// `streamSpecJson` 同形，跳回时由 `buildAnimeSourceEpisodeLaunch` 重建本客户端。
  @override
  String? reopenSpecFor(String videoId) {
    final int index = _episodeIds.indexOf(videoId);
    if (index < 0) return null;
    return AnimeSourceBookSpec(
      extensionPackage: context.source.extensionPackage,
      sourceId: context.source.id,
      anime: anime,
      episode: episodes[index],
    ).encode();
  }

  String _baseEpisodeId(MihonEpisode episode) =>
      '$kAnimeSourceVideoIdPrefix'
      '${context.source.extensionPackage}:${context.source.id}:'
      '${episode.url}';

  /// 集 id 以 `episode.url` 为身份；有的扩展把身份放在集号 / 名字上而 url 相同（或
  /// 为空），那样整部作品所有集都解析成同一条 id：换哪一集都取回第一集的流、断点 /
  /// 字幕记忆互相覆盖，表现为「点下一集还是这一集」。撞车的 id 追加集号去重（集号
  /// 也撞再追加下标兜底），不撞的保持原样（既有断点键不变）。
  List<String> _buildEpisodeIds() {
    final List<String> base = <String>[
      for (final MihonEpisode episode in episodes) _baseEpisodeId(episode),
    ];
    final Map<String, int> baseCounts = <String, int>{};
    for (final String id in base) {
      baseCounts[id] = (baseCounts[id] ?? 0) + 1;
    }
    final List<String> ids = <String>[
      for (int i = 0; i < base.length; i++)
        baseCounts[base[i]]! > 1
            ? '${base[i]}#${episodes[i].number.toStringAsFixed(0)}'
            : base[i],
    ];
    final Map<String, int> counts = <String, int>{};
    for (final String id in ids) {
      counts[id] = (counts[id] ?? 0) + 1;
    }
    return <String>[
      for (int i = 0; i < ids.length; i++)
        counts[ids[i]]! > 1 ? '${ids[i]}/$i' : ids[i],
    ];
  }

  /// 下载用的独立副本：同一作品、同一份集 id（重开时沿用的行身份也跟着走），带上
  /// 用户在播放器里钉住的线路——下载拿到的就是他换过的那条。作品页退出时释放自己
  /// 的 client，下载不能跟着断，所以不共用。
  AnimeSourceVideoClient copyForDownload() {
    final AnimeSourceVideoClient copy = AnimeSourceVideoClient(
      manager: manager,
      context: context,
      anime: anime,
      episodes: episodes,
      episodeIds: _episodeIds,
      subtitleLanguageResolver: _subtitleLanguageResolver,
      chooseVideo: _chooseVideo,
      downloader: _downloader,
      subtitleFetchTimeout: subtitleFetchTimeout,
    );
    copy._pinnedVideos.addAll(_pinnedVideos);
    return copy;
  }

  MihonEpisode? episodeForVideoId(String id) {
    final int index = _episodeIds.indexOf(id);
    return index >= 0 ? episodes[index] : null;
  }

  /// BUG-2626：扩展给的集号（`episode_number`）。字幕检索按集号筛版本，而
  /// [RemoteVideoInfo.title]（= 分集标题，常是 `Episode 1`）与合集内 `sortIndex`
  /// （= 播放序）都不是集号。
  ///
  /// 只认**整集**：`1.5` 这类小数号是特别篇/总集篇，字幕站的 episode 字段放不下，
  /// 四舍五入会指到隔壁那一集去——宁可返回 null 让调用方按标题回落。
  @override
  int? remoteVideoEpisodeNumber(String id) {
    final double? number = episodeForVideoId(id)?.number;
    if (number == null || number <= 0) return null;
    return number == number.roundToDouble() ? number.round() : null;
  }

  /// 本作品全部集的播放页 DTO，与 [episodes] 同序；播放页拿它当
  /// `remoteCollectionMembers`。
  List<RemoteVideoInfo> get remoteVideos => <RemoteVideoInfo>[
    for (int index = 0; index < episodes.length; index++)
      _infoFor(episodes[index], index),
  ];

  RemoteVideoInfo _infoFor(MihonEpisode episode, int index) => RemoteVideoInfo(
    id: episodeVideoId(episode),
    title: episode.name.isNotEmpty ? episode.name : anime.title,
    hasCover: anime.coverUrl != null && anime.coverUrl!.isNotEmpty,
    coverUrl: anime.coverUrl,
    collection: RemoteCollectionMembership(
      collectionName: anime.title,
      collectionType: 'playlist',
      sortIndex: index,
    ),
  );

  @override
  Future<List<RemoteVideoInfo>> listRemoteVideos() async => remoteVideos;

  /// 解析一集的全部候选（缓存一份供选择器复用）。
  ///
  /// [refresh] 为真时无条件重问扩展。**起播路径一律传真**：hoster 给的地址普遍是
  /// 一次性 / 短 TTL 的签名链接（AnimeKai、MegaPlay 这类几分钟就作废），留着旧结果
  /// 会让「失败后点重试」重放同一条已经死掉的 URL——用户看到的是「重试多少次都超时」，
  /// 而扩展其实随时能给出一条新的（BUG-2617）。Aniyomi 同样不跨一次播放缓存取流结果。
  /// 缓存因此只服务于「同一集的线路菜单」（[streamVariants] / [_currentCandidates]）。
  Future<List<MihonVideo>> resolveVideos(
    MihonEpisode episode, {
    bool refresh = false,
  }) async {
    final String id = episodeVideoId(episode);
    final List<MihonVideo>? cached = _resolvedCandidates[id];
    if (!refresh && cached != null) return cached;
    final List<MihonVideo> videos = await _askExtension(episode);
    _resolvedCandidates[id] = videos;
    return videos;
  }

  /// 向扩展取这一集的候选（不进缓存）。
  Future<List<MihonVideo>> _askExtension(MihonEpisode episode) =>
      _runtime.getVideos(
        context.extension,
        context.source,
        episode,
        preferences: context.preferences,
      );

  /// 为某集钉住一条候选（线路 / 画质）：下一次取该集的流用它，不再走默认策略。
  void pinVideo(MihonEpisode episode, MihonVideo video) {
    final String id = episodeVideoId(episode);
    final List<MihonVideo> candidates =
        _resolvedCandidates[id] ?? const <MihonVideo>[];
    _pinnedVideos[id] = _PinnedVariant(
      label: streamVariantLabel(video),
      index: candidates.indexOf(video),
      height: video.resolutionHint,
    );
  }

  /// 把钉住的线路对到这一轮候选上：先认下标（同一轮菜单、或重取后位置没变），再认
  /// 标签（重取后位置变了，但用户选的那条「A · 1080p」还在）。那条线路没了、但知道它是
  /// 几线时，退到可串流候选里不高于它的最高一档（BUG-6920：锁了 480p 不能因为那家
  /// hoster 没了就跳回 1080p）。还对不上就返回 null，由默认策略接手——线路没了还硬播
  /// 上一轮的地址，就是在播一条已经作废的 URL。钉住的选择本身不变，它回来了仍认它。
  MihonVideo? _matchPinned(
    _PinnedVariant? pinned,
    List<MihonVideo> candidates,
  ) {
    if (pinned == null || candidates.isEmpty) return null;
    final int index = pinned.index;
    if (index >= 0 &&
        index < candidates.length &&
        streamVariantLabel(candidates[index]) == pinned.label) {
      return candidates[index];
    }
    for (final MihonVideo video in candidates) {
      if (streamVariantLabel(video) == pinned.label) return video;
    }
    final List<MihonVideo> streamable = <MihonVideo>[
      for (final MihonVideo video in candidates)
        if (!isTorrentAnimeVideo(video)) video,
    ];
    final int nearest = VideoQualityLock(height: pinned.height)
        .indexIn(<VideoQualityLock>[
          for (final MihonVideo video in streamable)
            VideoQualityLock(height: video.resolutionHint),
        ]);
    return pinned.height == null || nearest < 0 ? null : streamable[nearest];
  }

  /// 默认选流：先在**可串流**的候选里按 [_chooseVideo] 挑，一条都没有才退到全部候选
  /// （此时挑出来的必是磁链，由 [_rejectTorrent] 转成种子下载入口）。
  ///
  /// Torrentio 一类扩展（反馈 xAeextyOV1）给的候选是 `magnet:` 链接——Aniyomi 靠外挂
  /// TorrServer 把它变成本地 http 流，本宿主没有这一层，磁链交给 libmpv 只会被当成
  /// 相对文件名打开、45 秒后判超时。同一集同时有直链和磁链时，默认挑直链；用户在
  /// 线路菜单里明确钉住磁链那条，则照钉的走（[_matchPinned] 在前）。
  MihonVideo _chooseDefault(List<MihonVideo> candidates) {
    final List<MihonVideo> streamable = <MihonVideo>[
      for (final MihonVideo video in candidates)
        if (!isTorrentAnimeVideo(video)) video,
    ];
    return _chooseVideo(streamable.isNotEmpty ? streamable : candidates);
  }

  /// 选中的是磁链：它不是可串流地址，抛 [AnimeSourceTorrentVideoException] 交给调用方
  /// 走种子下载管线（播放页给「用种子下载」入口；批量整片下载如实失败），而不是把
  /// 磁链当 URL 交给播放器 / HTTP 下载器。
  void _rejectTorrent(MihonVideo chosen, MihonEpisode episode) {
    if (!isTorrentAnimeVideo(chosen)) return;
    throw AnimeSourceTorrentVideoException(
      magnetUri: chosen.resolvedUrl.trim(),
      title: torrentTaskTitle(anime, episode),
    );
  }

  /// 种子任务的默认标题：作品名 + 集名。Torrentio 的磁链 `dn` 就是 infoHash 本身，
  /// 拿来当标题用户认不出是哪一集。
  static String torrentTaskTitle(MihonAnime anime, MihonEpisode episode) {
    final String work = anime.title.trim();
    final String name = episode.name.trim();
    if (work.isEmpty) return name;
    if (name.isEmpty || name == work) return work;
    return '$work - $name';
  }

  /// 当前集已解析的候选；尚未取流为空。
  List<MihonVideo> get _currentCandidates {
    final String? id = _currentEpisodeId;
    return id == null
        ? const <MihonVideo>[]
        : _resolvedCandidates[id] ?? const <MihonVideo>[];
  }

  /// 播放页线路菜单：当前集的全部候选，按扩展给的顺序（它已按用户在扩展设置里
  /// 的画质 / 语言偏好排过）。
  @override
  List<RemoteVideoStreamVariant> get streamVariants =>
      <RemoteVideoStreamVariant>[
        for (final MihonVideo video in _currentCandidates)
          RemoteVideoStreamVariant(label: streamVariantLabel(video)),
      ];

  @override
  int get streamVariantIndex {
    final MihonVideo? current = _currentVideo;
    if (current == null) return -1;
    return _currentCandidates.indexOf(current);
  }

  /// 用户在播放页换线路：钉到当前集，播放页随后重新取流即播这一条。
  ///
  /// 同时放行一次候选复用（[_reuseCandidatesOnce]）：用户刚在菜单里看到的就是这批
  /// 候选，换一条线路不该再等一轮扩展取流，也不该让重取把他选中的那条洗掉。
  @override
  set streamVariantIndex(int index) {
    final String? id = _currentEpisodeId;
    final List<MihonVideo> candidates = _currentCandidates;
    if (id == null || index < 0 || index >= candidates.length) return;
    _pinnedVideos[id] = _PinnedVariant(
      label: streamVariantLabel(candidates[index]),
      index: index,
      height: candidates[index].resolutionHint,
    );
    _reuseCandidatesOnce = true;
  }

  /// 候选在菜单里的文案：扩展给的画质 / 线路名，没给就退到流的主机名（同一集多家
  /// hoster 时至少能分辨是哪一家）。
  static String streamVariantLabel(MihonVideo video) {
    if (video.quality.isNotEmpty) return video.quality;
    final String host = Uri.tryParse(video.resolvedUrl)?.host ?? '';
    return host.isNotEmpty ? host : video.resolvedUrl;
  }

  @override
  Future<RemoteVideoStreamUrls> remoteVideoStreamUrls(
    String id, {
    HostEpisodeIndex episodeIndex = HostEpisodeIndex.single,
  }) async {
    final MihonEpisode? episode = episodeForVideoId(id);
    if (episode == null) {
      throw ArgumentError.value(id, 'id', 'not an episode of this anime');
    }
    // 换线路复用刚才那批候选，其余入口（首开 / 连播 / 重试）都重新解析：hoster 的
    // 地址是一次性的，重放旧的等于必然再失败一次（见 [resolveVideos]）。
    final bool reuse = _reuseCandidatesOnce && _currentEpisodeId == id;
    _reuseCandidatesOnce = false;
    final List<MihonVideo> candidates = await resolveVideos(
      episode,
      refresh: !reuse,
    );
    if (candidates.isEmpty) {
      throw const MihonRuntimeException(
        'NO_VIDEOS',
        'Source did not return any playable video for this episode',
      );
    }
    final MihonVideo chosen =
        _matchPinned(_pinnedVideos[id], candidates) ??
        _chooseDefault(candidates);
    _recordChosen(id, chosen);
    _rejectTorrent(chosen, episode);
    final MihonVideoTrack? subtitle = defaultSubtitleTrack(
      chosen.subtitleTracks,
      _chosenByEpisode[id]!.subtitleLanguage,
    );
    final String streamUrl = chosen.resolvedUrl;
    _logIgnoredMpvArgs(chosen);
    return RemoteVideoStreamUrls(
      streamUrl: streamUrl,
      subtitleUrl: subtitle?.url,
      subtitleFileName: subtitle == null
          ? null
          : subtitleFileNameFor(subtitle, episode),
      // `Video.audioTracks` 不走 [RemoteVideoStreamUrls.audioStreamUrl]（那条是
      // 「必须选中」的 audio-only 分离流，播放页 `audio-add ... select`）：它既可能
      // 是替代配音（流自带原声），也可能是 DASH 分离流的唯一音频。两种语义都交给
      // [RemoteVideoStreamUrls.externalAudioTracks]（`audio-add ... auto`）由 mpv
      // 默认选轨决定（EXlaIL2eKQ）。
      audioStreamUrl: null,
      externalAudioTracks: externalAudioTracksFor(chosen),
      // 全部字幕轨交给播放页的字幕轨菜单（与媒体服务器同一条通路：选中即经
      // [getRemoteVideoSubtitle] 的 `embeddedStreamIndex` 下载那一条）。
      embeddedSubtitleTracks: subtitleTrackList(chosen.subtitleTracks, episode),
      // HLS 是转封装的分片流，不带原容器的内嵌字幕轨。
      streamIsOriginalContainer: !isHlsStreamUrl(streamUrl),
    );
  }

  /// 扩展字幕轨 → 播放页字幕轨菜单条目。[RemoteVideoEmbeddedSubtitleTrack.streamIndex]
  /// 就是轨在 `Video.subtitleTracks` 里的下标（本 client 自己回传自己解，不出进程；
  /// 空链接的轨在 [MihonVideo.fromJson] 已丢弃，不会让下标错位）；
  /// 都是独立字幕文件，标 [RemoteVideoEmbeddedSubtitleTrack.isExternalFile]——下载失败
  /// 时播放页不能把它当容器轨交给 libmpv。
  static List<RemoteVideoEmbeddedSubtitleTrack> subtitleTrackList(
    List<MihonVideoTrack> tracks,
    MihonEpisode episode,
  ) => <RemoteVideoEmbeddedSubtitleTrack>[
    for (int i = 0; i < tracks.length; i++)
      RemoteVideoEmbeddedSubtitleTrack(
        streamIndex: i,
        codec: p
            .extension(subtitleFileNameFor(tracks[i], episode))
            .substring(1),
        language: tracks[i].lang.isEmpty ? null : tracks[i].lang,
        url: tracks[i].url,
        fileName: subtitleFileNameFor(tracks[i], episode),
        isExternalFile: true,
      ),
  ];

  /// 起播默认挂哪条字幕轨：[preferred] 语言的第一条，没有就是扩展排的第一条。
  static MihonVideoTrack? defaultSubtitleTrack(
    List<MihonVideoTrack> tracks,
    String? preferred,
  ) => rankByPreferredLanguage<MihonVideoTrack>(
    tracks,
    preferred,
    (MihonVideoTrack track) => animeSubtitleLanguageCode(track.lang),
  ).firstOrNull;

  /// 外挂字幕落盘名：保留源给的扩展名（`.vtt` / `.srt` / `.ass`），缺省 `.vtt`
  /// （Aniyomi 生态的字幕轨绝大多数是 WebVTT）。
  static String subtitleFileNameFor(
    MihonVideoTrack track,
    MihonEpisode episode,
  ) {
    final String path = Uri.tryParse(track.url)?.path ?? '';
    final String extension = p.extension(path).toLowerCase();
    final String suffix =
        const <String>{'.vtt', '.srt', '.ass', '.ssa'}.contains(extension)
        ? extension
        : '.vtt';
    // `\w` 在 Dart 里只认 ASCII，源给的语言标签多半是「日本語」这类：按 Unicode
    // 字母/数字保留，其余（空格、斜杠、括号）折成下划线。
    final String lang = track.lang.replaceAll(
      RegExp(r'[^\p{L}\p{N}\-]+', unicode: true),
      '_',
    );
    return 'episode_${episode.number.toStringAsFixed(0)}'
        '${lang.isEmpty ? '' : '.$lang'}$suffix';
  }

  static bool isHlsStreamUrl(String url) {
    final String path = Uri.tryParse(url)?.path.toLowerCase() ?? '';
    return path.endsWith('.m3u8') || path.endsWith('.m3u');
  }

  /// 字幕请求带扩展给这条流的请求头（[subtitleRequestHeaders]）：同站全带，跨站去掉
  /// 凭据头、照带 Referer / User-Agent 等。
  @override
  Future<void> getRemoteVideoSubtitle(
    String id,
    File dest, {
    int? embeddedStreamIndex,
    HostEpisodeIndex episodeIndex = HostEpisodeIndex.single,
    void Function(double progress)? onProgress,
  }) async {
    // 按集 id 取这一集自己选中的流：「最近一次」槽可能已被另一集（下载中心并发的
    // 另一集、连播预取）覆盖。
    final _ChosenStream? chosen = _chosenByEpisode[id];
    if (chosen == null) return;
    final MihonVideo video = chosen.video;
    // 菜单里挑的那一条按下标取；没指定（起播默认字幕）与 [remoteVideoStreamUrls]
    // 同一个挑法，保证下载的就是它报给播放页的那一条。
    final List<MihonVideoTrack> tracks = video.subtitleTracks;
    final MihonVideoTrack? track = embeddedStreamIndex == null
        ? defaultSubtitleTrack(tracks, chosen.subtitleLanguage)
        : (embeddedStreamIndex >= 0 && embeddedStreamIndex < tracks.length
              ? tracks[embeddedStreamIndex]
              : null);
    if (track == null) {
      // 菜单点了一条已不存在的轨（换了线路、扩展换了轨序）：如实报错，播放页会
      // 提示加载失败；静默 return 会让它把一个空文件当字幕解析。
      if (embeddedStreamIndex != null) {
        throw RangeError.index(embeddedStreamIndex, tracks, 'subtitle track');
      }
      return;
    }
    final Uri subtitleUri = Uri.parse(track.url);
    // 扩展可以把字幕先落到宿主本机（Aniyomi 生态常见：解出 / 转换后写进
    // `cacheDir`，回一条 `file:///data/user/0/…/cache/subs….srt`）。那是本机文件，
    // 不是网络资源：直接拷，不交给 HTTP 客户端（BUG：`No host specified in URI
    // file:///…`，#o3voUUPYKz）。
    if (subtitleUri.isScheme('file')) {
      final List<int> bytes = await File.fromUri(subtitleUri).readAsBytes();
      await dest.parent.create(recursive: true);
      await dest.writeAsBytes(bytes);
      onProgress?.call(1.0);
      return;
    }
    // 起播时默认字幕挡在开流之前：第三方字幕站不回数据时必须有上限，否则页面永远
    // 停在「正在下载字幕」。到点抛 TimeoutException，播放页照常起播、不挂这条字幕。
    final http.Response response = await getWithDeadline(
      _httpClient,
      subtitleUri,
      timeout: subtitleFetchTimeout,
      headers: _nonEmptyOrNull(
        subtitleRequestHeaders(video, subtitleUri: subtitleUri),
      ),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw http.ClientException(
        'subtitle download failed: HTTP ${response.statusCode}',
        subtitleUri,
      );
    }
    await dest.parent.create(recursive: true);
    await dest.writeAsBytes(response.bodyBytes);
    onProgress?.call(1.0);
  }

  /// 字幕生成拉整集音频前现取地址：与 [downloadRemoteVideo] 一样**重新向扩展取流**
  /// （签名链接短 TTL，BUG-2617），挑法与起播同一套（钉住的线路 > 扩展排好的默认），
  /// 但不改当前流（[_currentVideo] 与播放用的请求头保持不动），也不写候选缓存——缓存
  /// 服务播放页的线路菜单，换成新一轮的候选对象会让菜单认不出当前在放的那一条。
  ///
  /// 播放器正从外挂音轨放声音（[currentAudioUrl] 是上一轮那条音轨的地址）时，在新
  /// 候选里挑同一位置的外挂音轨；否则取流本身（自带音轨）。
  @override
  Future<RemoteVideoSubtitleAudio> freshSubtitleAudio(
    String id, {
    String? currentAudioUrl,
  }) async {
    final MihonEpisode? episode = episodeForVideoId(id);
    if (episode == null) {
      throw ArgumentError.value(id, 'id', 'not an episode of this anime');
    }
    final MihonVideo? previous = _chosenByEpisode[id]?.video;
    final List<MihonVideo> candidates = await _askExtension(episode);
    if (candidates.isEmpty) {
      throw const MihonRuntimeException(
        'NO_VIDEOS',
        'Source did not return any playable video for this episode',
      );
    }
    final MihonVideo chosen =
        _matchPinned(_pinnedVideos[id], candidates) ??
        _chooseDefault(candidates);
    _rejectTorrent(chosen, episode);
    final Map<String, String> headers = streamHeadersFor(chosen);
    final int audioIndex = previous == null || currentAudioUrl == null
        ? -1
        : externalAudioTracksFor(previous).indexWhere(
            (RemoteVideoExternalAudioTrack t) => t.url == currentAudioUrl,
          );
    final List<RemoteVideoExternalAudioTrack> audio = externalAudioTracksFor(
      chosen,
    );
    // 认不出同一条（扩展这一轮换了音轨表）时取第一条外挂音轨：声音本来就从外挂音轨
    // 出，流本身多半是 DASH 纯视频。
    if (currentAudioUrl != null && audio.isNotEmpty) {
      return RemoteVideoSubtitleAudio(
        url:
            audio[audioIndex >= 0 && audioIndex < audio.length ? audioIndex : 0]
                .url,
        headers: headers,
        audioOnly: true,
      );
    }
    return RemoteVideoSubtitleAudio(url: chosen.resolvedUrl, headers: headers);
  }

  /// 下载一集到 [dest]：每次（重）跑都**重新向扩展取流**（签名链接短 TTL，重放旧
  /// URL 必然失败，BUG-2617），挑法与起播同一套（钉住的线路 > 扩展排好的默认）。
  /// 选中的候选记为当前流，随后 [getRemoteVideoSubtitle] 下的就是这条流的默认字幕。
  ///
  /// 扩展的 [MihonVideo.mpvArgs] 按白名单（[AnimeSourceMpvArgs]）翻译成请求头 /
  /// 外挂音轨，白名单外的选项没有下载器等价物：照常尝试，失败如实报错。
  @override
  Future<void> downloadRemoteVideo(
    String id,
    File dest, {
    void Function(double progress)? onProgress,
    void Function(int received, int? total)? onBytes,
    Future<void>? cancelSignal,
  }) async {
    final MihonEpisode? episode = episodeForVideoId(id);
    if (episode == null) {
      throw ArgumentError.value(id, 'id', 'not an episode of this anime');
    }
    final List<MihonVideo> candidates = await resolveVideos(
      episode,
      refresh: true,
    );
    if (candidates.isEmpty) {
      throw const MihonRuntimeException(
        'NO_VIDEOS',
        'Source did not return any playable video for this episode',
      );
    }
    final MihonVideo chosen =
        _matchPinned(_pinnedVideos[id], candidates) ??
        _chooseDefault(candidates);
    _recordChosen(id, chosen);
    _rejectTorrent(chosen, episode);
    _logIgnoredMpvArgs(chosen);
    final List<RemoteVideoExternalAudioTrack> audio = externalAudioTracksFor(
      chosen,
    );
    final Map<String, String> headers = streamHeadersFor(chosen);
    if (audio.isEmpty) {
      await _downloader.download(
        url: chosen.resolvedUrl,
        headers: headers,
        dest: dest,
        onProgress: onProgress,
        onBytes: onBytes,
        cancelSignal: cancelSignal,
      );
      return;
    }
    // DASH 分离流：只下画面会得到无声视频。外挂音轨一并下载、与画面合成一个文件
    // （画面自带音轨在前，外挂音轨按序跟在后面）。
    await _downloader.downloadWithExternalAudio(
      url: chosen.resolvedUrl,
      audioUrls: <String>[
        for (final RemoteVideoExternalAudioTrack track in audio) track.url,
      ],
      headers: headers,
      dest: dest,
      onProgress: onProgress,
      onBytes: onBytes,
      cancelSignal: cancelSignal,
    );
  }

  static Map<String, String>? _nonEmptyOrNull(Map<String, String> headers) =>
      headers.isEmpty ? null : headers;

  /// [id] 这一集最近一次取流 / 下载选中的那条流的默认字幕轨落盘文件名；这一集
  /// 还没取过流、或流没有字幕轨时返回 null。
  Future<String?> defaultSubtitleFileName(String id) async {
    final _ChosenStream? chosen = _chosenByEpisode[id];
    final MihonEpisode? episode = episodeForVideoId(id);
    if (chosen == null || episode == null) return null;
    final MihonVideoTrack? track = defaultSubtitleTrack(
      chosen.video.subtitleTracks,
      chosen.subtitleLanguage,
    );
    return track == null ? null : subtitleFileNameFor(track, episode);
  }

  /// 源站没有断点端点：断点走本地 prefs（播放页按 id 落），这里恒 (0, 0)。
  @override
  Future<({int positionMs, int updatedAtMs})> remoteVideoPosition(
    String id, {
    HostEpisodeIndex episodeIndex = HostEpisodeIndex.single,
  }) async => (positionMs: 0, updatedAtMs: 0);

  @override
  Future<void> putRemoteVideoPosition(
    String id,
    int positionMs,
    int updatedAtMs, {
    HostEpisodeIndex episodeIndex = HostEpisodeIndex.single,
  }) async {}

  /// 封面必须经扩展自己的 OkHttp 客户端取（站点 Referer / cookie / 拦截器），裸
  /// `Image.network` 在防盗链站点上是空图。
  @override
  Future<Uint8List> fetchRemoteCover(String coverUrl) =>
      manager.runtime.fetchSourceImage(
        context.extension,
        context.source,
        coverUrl,
        preferences: context.preferences,
      );

  void dispose() {
    _httpClient.close();
  }

  @override
  void close() => dispose();
}

/// 候选的可播地址是磁力链接（种子），不是可串流的 URL。
bool isTorrentAnimeVideo(MihonVideo video) => isMagnetUri(video.resolvedUrl);

/// 用户钉住的线路：菜单上的标签 + 当时的下标 + 画面高度（知道时）。见 [AnimeSourceVideoClient._matchPinned]。
class _PinnedVariant {
  const _PinnedVariant({
    required this.label,
    required this.index,
    required this.height,
  });

  final String label;
  final int index;
  final int? height;
}

/// 某一集选中的流 + 当时挑默认字幕轨用的语言。见
/// [AnimeSourceVideoClient._chosenByEpisode]。
class _ChosenStream {
  const _ChosenStream({required this.video, required this.subtitleLanguage});

  final MihonVideo video;
  final String? subtitleLanguage;
}

/// 默认选流策略，与 Aniyomi 播放器的 `HosterLoader.selectBestVideo` 同口径：
/// 扩展标了 `preferred` 的第一条优先；否则取扩展给的第一条——宿主已经按扩展自己
/// 的 `sortVideos` / `sort`（用户在扩展设置里选的画质、语言偏好）排过序，第一条
/// 就是它认为最合适的。此前按「行数最高」硬选会把扩展设置里的画质偏好整个作废
/// （用户选 720p 省流量也永远被推成 1080p）。
MihonVideo chooseBestAnimeVideo(List<MihonVideo> candidates) {
  for (final MihonVideo candidate in candidates) {
    if (candidate.preferred) return candidate;
  }
  return candidates.first;
}

/// 播放顺序：集号升序（源多半新集在前），集号相同按上传时间，再按原顺序稳定。
List<MihonEpisode> sortEpisodesForPlayback(List<MihonEpisode> episodes) {
  final List<(int, MihonEpisode)> indexed = <(int, MihonEpisode)>[
    for (int i = 0; i < episodes.length; i++) (i, episodes[i]),
  ];
  indexed.sort(((int, MihonEpisode) a, (int, MihonEpisode) b) {
    final int byNumber = a.$2.number.compareTo(b.$2.number);
    if (byNumber != 0) return byNumber;
    final int byUpload = a.$2.uploadedAt.compareTo(b.$2.uploadedAt);
    if (byUpload != 0) return byUpload;
    return a.$1.compareTo(b.$1);
  });
  return <MihonEpisode>[
    for (final (int, MihonEpisode) item in indexed) item.$2,
  ];
}

/// Aniyomi `Track.lang` 标签 → 字幕域语言码；认不出返回 null。
///
/// 扩展给的是给人看的**标签**，不是 BCP-47：`English`、`Japanese`、`日本語`、
/// `Portuguese (Brazil)`、`Español - Latinoamérica`、`English [CC]`，少数才给
/// `ja` / `jpn`。取括号 / 连字符 / 逗号前的主名比英文名表，再退到母语写法
/// （[detectSubtitleLanguage] 那张表）与语言码（[normalizeSubtitleLanguageCode]）。
/// 只列常见语言：认不出宁可不排序（保持扩展的顺序），不瞎映射。
String? animeSubtitleLanguageCode(String label) {
  final String trimmed = label.trim();
  if (trimmed.isEmpty) return null;
  final String head = trimmed
      .split(RegExp(r'[\(\[\-,/]'))
      .first
      .trim()
      .toLowerCase();
  const Map<String, String> names = <String, String>{
    'japanese': 'ja',
    'english': 'en',
    'chinese': 'zh',
    'mandarin': 'zh',
    'cantonese': 'zh',
    'korean': 'ko',
    'spanish': 'es',
    'español': 'es',
    'espanol': 'es',
    'castilian': 'es',
    'portuguese': 'pt',
    'português': 'pt',
    'portugues': 'pt',
    'french': 'fr',
    'français': 'fr',
    'francais': 'fr',
    'german': 'de',
    'deutsch': 'de',
    'italian': 'it',
    'italiano': 'it',
    'russian': 'ru',
    'русский': 'ru',
    'arabic': 'ar',
    'العربية': 'ar',
    'indonesian': 'id',
    'thai': 'th',
    'vietnamese': 'vi',
    'turkish': 'tr',
    'polish': 'pl',
    'dutch': 'nl',
    'hindi': 'hi',
  };
  final String? byName = names[head];
  if (byName != null) return byName;
  final String? byNative = detectSubtitleLanguage(trimmed);
  if (byNative != null) return byNative;
  // 形如 `ja` / `jpn` / `pt-BR` 的码：只认 2~3 个字母的主标签，`Signs` 这类轨名
  // 不能被当成语言码。
  if (RegExp(r'^[a-z]{2,3}$').hasMatch(head)) {
    return normalizeSubtitleLanguageCode(head);
  }
  return null;
}
