import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show RemoteCollectionMembership, RemoteVideoInfo;
import 'package:fushi/src/sync/remote_cover_fetcher.dart';
import 'package:fushi/src/sync/remote_video_client.dart';
import 'package:fushi_engine/media/video/video_library_naming.dart'
    show videoEpisodeToken;

/// 「可浏览的外部媒体服务器」契约（Jellyfin / Emby 是第一个实现；Plex 等之后照抄）。
///
/// **为什么不复用 [RemoteVideoSource.listRemoteVideos]**——那条契约是「一次性全量
/// 清单 → 混排占位卡」，它是互联 host 的形状：对端库就几百条，全量下发天经地义。
/// 媒体服务器不是：几十万条目的公共 Emby 服一进视频页就全库递归（BUG-1891），
/// 而且服务器自己有 媒体库 → 剧 → 季 → 集 的树，被拍平成叶子清单后剧的身份
/// （Series GUID）当场丢失，只能靠剧名字符串在客户端重新折叠。
///
/// 本接口把服务器的树**原样**暴露出来：每一层都是按父级分页的，客户端永远只持有
/// 当前屏幕那一页；播放仍走 [RemoteVideoClient] 既有的流播 / 字幕 / 断点契约，
/// 不另造播放路径。
///
/// 能力判据沿用本仓口径：`client is MediaServerBrowser` 是类型系统认可的判断，
/// 拿不到能力的源（互联 / 云盘 / URL 直链）根本调不出浏览方法。
///
/// **失败语义分两档**（实现按此口径，页面按此消费）：
/// - 主干导航（[listLibraries] / [listChildren] / [search] / [itemDetail]）走的
///   都是 `/Users/{uid}/Views` 与 `/Users/{uid}/Items` 这两条已在 Jellyfin / Emby /
///   飞牛影视三家验过的端点，失败就是真失败（断网 / 令牌失效 / 服务器 5xx），
///   **抛出**，页面据此显示错误与重试；
/// - 首页装饰行（[listResume] / [listNextUp] / [listLatest]）与剧集树
///   （[listSeasons] / [listEpisodes]）走的 `/Shows/*`、`/Items/Resume`、
///   `/Items/Latest` 在飞牛等兼容层上不保证存在。剧集树失败先回退到通用
///   `/Items?ParentId=` 树（那条三家都通），装饰行则**失败即空 + debugPrint**，
///   不把一条可有可无的行的失败抛成整页错误。
abstract interface class MediaServerBrowser implements RemoteCoverFetcher {
  /// 服务器身份（= [RemoteLibrarySource.remoteLibrarySourceId] 同口径：同 id 必须
  /// 意味着「问它要清单会得到同一份东西」）。页面用它做 PageStorage / 缓存键。
  String get serverId;

  /// 用户可见的服务器名（服务器自报名，缺省回落主机名）。
  String get displayName;

  /// 服务器根 URL（归一化后，无尾斜杠），只用于展示。
  String get serverUrl;

  /// 播放能力：把浏览到的叶子交给既有播放页（`VideoFushiPage.neutralizedRemote`）
  /// 时用的 client。对 Jellyfin 就是自己。
  RemoteVideoClient get playbackClient;

  /// 媒体库清单（Jellyfin `/Users/{uid}/Views`）。只返回视频域的库；音乐 / 图书 /
  /// 照片库在实现侧滤掉。
  Future<List<MediaServerLibrary>> listLibraries();

  /// 列 [parentId] 的直接子级，按父级分页（Jellyfin `/Users/{uid}/Items?ParentId=`）。
  ///
  /// [parentId] 可以是媒体库 id、文件夹 id、BoxSet id；null = 服务器根（一般不用，
  /// 页面从 [listLibraries] 进来）。返回的条目类型不限：剧集库返回 Series，电影库
  /// 返回 Movie，混合库两者都有。[sort] 缺省按名称。
  ///
  /// 非视频域类型（Audio / MusicAlbum / Book / Photo…）在实现侧滤掉，所以一页的
  /// `items.length` 可能小于服务器实际返回的行数——翻页**只认**
  /// [MediaServerPage.nextStartIndex]，别自己拿 `startIndex + items.length` 算。
  Future<MediaServerPage> listChildren({
    required String? parentId,
    int startIndex = 0,
    int limit = kMediaServerPageSize,
    MediaServerSort sort = MediaServerSort.name,
  });

  /// 一部剧的季清单（Jellyfin `/Shows/{seriesId}/Seasons`）。季通常个位数，不分页。
  Future<List<MediaServerItem>> listSeasons(String seriesId);

  /// 一部剧（或其中一季）的集清单，按季集号升序，分页
  /// （Jellyfin `/Shows/{seriesId}/Episodes?SeasonId=`）。[seasonId] null = 整部剧。
  Future<MediaServerPage> listEpisodes({
    required String seriesId,
    String? seasonId,
    int startIndex = 0,
    int limit = kMediaServerEpisodePageSize,
  });

  /// 「继续观看」（Jellyfin `/Users/{uid}/Items/Resume`）：服务器端有断点的叶子。
  Future<List<MediaServerItem>> listResume({int limit = kMediaServerRowLimit});

  /// 「接下来看」（Jellyfin `/Shows/NextUp`）：每部在看的剧的下一集。
  Future<List<MediaServerItem>> listNextUp({int limit = kMediaServerRowLimit});

  /// 「最近添加」（Jellyfin `/Users/{uid}/Items/Latest`）。[libraryId] null = 全部。
  ///
  /// 服务器把剧集库的新集折成 Series 容器返回（Jellyfin `GroupItems` 缺省），所以
  /// 这里会混着 Series 与 Movie；null 时服务器还会把音乐 / 图书库的新条目一起给
  /// 出来再被实现侧滤掉，[limit] 会被它们吃掉一部分——想要每库准数就按库分别问。
  Future<List<MediaServerItem>> listLatest({
    String? libraryId,
    int limit = kMediaServerRowLimit,
  });

  /// 全服务器搜索（Jellyfin `/Users/{uid}/Items?SearchTerm=&Recursive=true`），
  /// 只搜 Movie / Series 两种（集在剧里下钻；单值 `IncludeItemTypes` 各一轮，
  /// BUG-2254），按「电影在前、剧在后」的拼接序分页。空白 [query] 不发请求，直接
  /// 空页。
  ///
  /// 服务器的 `SearchTerm` 语义各家不同（兼容层会按字模糊，BUG-2608），实现侧
  /// **必须**再按 `rankMediaServerSearchHits` 把关：只留标题 / 原名真含查询词的
  /// 条目，页内精确同名置顶。因此 [startIndex] / [MediaServerPage.nextStartIndex]
  /// 是**服务器行**偏移、[MediaServerPage.totalCount] 是两轮服务器总数（命中数的
  /// 上界，不是命中数）；一页的 `items.length` 可以少于 [limit]（甚至为 0）而
  /// [MediaServerPage.hasMore] 仍为 true——页面照常按 nextStartIndex 翻，也可以
  /// 略多于 [limit]（最后一发服务器页整页把关后全收）。
  Future<MediaServerPage> search(
    String query, {
    int startIndex = 0,
    int limit = kMediaServerPageSize,
  });

  /// 单条目详情（Jellyfin `/Users/{uid}/Items/{id}`，含简介 / 类型 / 评分）。
  /// 失败抛出；调用方拿着清单里的那条 best-effort 回退即可（与
  /// `RemoteVideoDetailFetch.remoteVideoDetail` 同款口径）。
  ///
  /// [forLaunch]：只有从媒体库重开条目的入口（`buildMediaServerLaunch`）传 true。
  /// 那一次紧跟着就是取流，所以连失败也留给取流直接抛（不再等第二轮超时）；别处
  /// 取详情的失败不影响随后的起播。
  Future<MediaServerItem> itemDetail(String itemId, {bool forLaunch = false});

  /// 条目封面 URL（带尺寸上限；服务器侧缩放，客户端不再解原图）。无图返回 null。
  /// [kind] 缺省主图；横版背景 / logo 由页面按需要求（分别按
  /// [MediaServerItem.hasBackdrop] / [MediaServerItem.hasThumb] /
  /// [MediaServerItem.hasLogo] 判有无）。
  String? coverUrl(
    MediaServerItem item, {
    int maxWidth = kMediaServerCoverMaxWidth,
    MediaServerImageKind kind = MediaServerImageKind.primary,
  });

  /// 媒体库自身的封面 URL（[MediaServerLibrary.hasCover] 为 false 时 null）。
  String? libraryCoverUrl(
    MediaServerLibrary library, {
    int maxWidth = kMediaServerCoverMaxWidth,
  });

  /// 把一个**可播放叶子**（Movie / Episode）适配成既有播放页消费的
  /// [RemoteVideoInfo]。非叶子抛 [ArgumentError]。
  ///
  /// 页面把当前季（或整部剧）的集清单逐条过这里，得到播放页的
  /// `remoteCollectionMembers`，剧集面板与上下集就都有了。
  RemoteVideoInfo toRemoteVideoInfo(MediaServerItem item);
}

/// 展示标题（各实现 [MediaServerBrowser.toRemoteVideoInfo] 共用）：单集拼
/// `剧名 S01E02 集名`，其余用条目名。播放页的合集面板 / 通知栏都吃它。
String mediaServerDisplayTitle(MediaServerItem item) {
  final String? series = item.seriesName;
  if (item.type != MediaServerItemType.episode ||
      series == null ||
      series.isEmpty) {
    return item.name;
  }
  final String code = item.episodeCode;
  return '$series${code.isEmpty ? '' : ' $code'} ${item.name}';
}

/// 合集槽位里一季占的宽度：`季号 × 本值 + 集号`。
const int kMediaServerSeasonSlotWidth = 10000;

/// 缺号槽：缺集号（`IndexNumber` / Plex `index` 为空）的集落在本季的最后一格，
/// 缺季号的集落在最后一季之后（VF5D4O_Tyx）。与客户端集清单比较器
/// （`_bySeasonThenEpisode`，缺号排在有号之后）同一口径。
const int kMediaServerUnnumberedSlot = kMediaServerSeasonSlotWidth - 1;

/// 单集在剧合集里的槽位（`MediaCollectionItems.sortIndex`）。
///
/// 缺号**不能**当 0：0 会把没编号的集排到全季最前（BUG-4243 遗留）。缺号的集一律
/// 排在同季有号的集之后；同槽位的几集之间由各消费方按条目身份（bookUid / entryKey）
/// 做确定性平局，跨入口、跨设备结果一致。服务器给的原序只在会话内的集清单
/// （详情页、播放页剧集面板）里保留——本函数是单条目纯函数，拿不到列表位置，
/// 也不该拿：入库、互联枚举、播放三条入口算出的槽位必须相同。
int mediaServerEpisodeSortIndex({int? seasonNumber, int? episodeNumber}) {
  final int season = seasonNumber ?? kMediaServerUnnumberedSlot;
  final int episode = episodeNumber == null
      ? kMediaServerUnnumberedSlot
      : episodeNumber.clamp(0, kMediaServerUnnumberedSlot - 1);
  return season * kMediaServerSeasonSlotWidth + episode;
}

/// 单集 → 按剧名归入 playlist 合集（库页折叠成一张剧卡）；电影独立。各实现
/// 共用，保证不同服务器类型的剧在播放页 / 库页的折叠口径一致。
RemoteCollectionMembership? mediaServerCollectionOf(MediaServerItem item) {
  final String? series = item.seriesName;
  if (item.type != MediaServerItemType.episode ||
      series == null ||
      series.isEmpty) {
    return null;
  }
  return RemoteCollectionMembership(
    collectionName: series,
    collectionType: 'playlist',
    sortIndex: mediaServerEpisodeSortIndex(
      seasonNumber: item.seasonNumber,
      episodeNumber: item.episodeNumber,
    ),
  );
}

/// 媒体服务器条目参与断点 LWW 时应携带的「位置更新时刻」（BUG-6246）。
///
/// Jellyfin / Emby 的 `UserData.LastPlayedDate` 与 Plex 的 `lastViewedAt` 会在起播、
/// 停播进度低于服务器最小续播门槛（Emby 默认 `MinResumePct = 5%`，长剧可达数分钟）
/// 丢弃 `PlaybackPositionTicks` / `viewOffset` 为 0、或取消已看时仍刷新为当前时间。
/// 若把「未看完且位置为 0」的 `0 @ LastPlayedDate` 送进位置 LWW，本机刚落下的真实断点
/// 会在下次打开时被时间戳更新的 0 覆盖，表现为「回不到上次进度」。
///
/// - 服务器有真实非零断点（[positionMs] > 0）：原样带 [lastPlayedAtMs]，跨端接力正常胜出；
/// - 服务器已判看完（[played] == true）：带 [lastPlayedAtMs]，另一端看完可归零；
/// - 未看完且断点为 0（[positionMs] <= 0 && ![played]）：时间戳记 0，不覆盖本机断点。
int mediaServerResumePositionUpdatedAtMs({
  required int positionMs,
  required bool played,
  required int lastPlayedAtMs,
}) {
  if (lastPlayedAtMs <= 0) return 0;
  if (positionMs > 0 || played) return lastPlayedAtMs;
  return 0;
}

/// 条目「作品级」背景图 / logo（[kind] 只认 [MediaServerImageKind.backdrop] /
/// [MediaServerImageKind.logo]）所在的条目 id：集先认所属剧的那张（上级 id，服务器
/// 报了才有）——集代表的是那部剧，系列色块 / hero 要的是剧的背景与艺术字，不是这
/// 一集；剧没有再退回集自己的。电影 / 剧 / 季先看自己，没有再借上级。都没有为
/// null。服务器页、首页「继续」与视频库的远端占位（`RemoteVideoInfo.workBackdropItemId`
/// / `workLogoItemId`）共用这一条判据。
String? mediaServerWorkImageItemId(
  MediaServerItem item,
  MediaServerImageKind kind,
) {
  final (String? parentId, bool own) = switch (kind) {
    MediaServerImageKind.backdrop => (
      item.parentBackdropItemId,
      item.hasBackdrop,
    ),
    MediaServerImageKind.logo => (item.parentLogoItemId, item.hasLogo),
    MediaServerImageKind.primary ||
    MediaServerImageKind.thumb => throw ArgumentError.value(
      kind,
      'kind',
      'only backdrop / logo have a work-level owner',
    ),
  };
  final bool hasParent = parentId != null && parentId.isNotEmpty;
  if (item.type == MediaServerItemType.episode && hasParent) return parentId;
  if (own) return item.id;
  return hasParent ? parentId : null;
}

/// 网格一页的条目数。桌面 6 列 × 10 行，移动端 3 列 × 20 行，都在一页内可滚一段。
const int kMediaServerPageSize = 60;

/// 集清单一页的条目数（横向轨道 / 列表，条目轻）。
const int kMediaServerEpisodePageSize = 100;

/// 首页横滚行（继续观看 / 接下来 / 最近添加）的条目上限。
const int kMediaServerRowLimit = 20;

/// 封面请求的宽度上限（像素）。与本地封面解码上限 `kLocalCoverDecodePixelWidth`
/// 同量级：网格卡最宽约 240 逻辑像素 × 3 倍 dpr。
const int kMediaServerCoverMaxWidth = 720;

/// 可选能力：「查看全部」按**库类型**列一个媒体库的作品（BUG-3198）。
///
/// [MediaServerBrowser.listChildren] 列的是库的**直接子级**——Emby 的库下面挂的是
/// 库路径对应的物理文件夹（一个库配了两条路径就是两个「动漫」文件夹），用户点
/// 「查看全部」看到的是文件夹而不是剧。Emby 官方客户端与 Jellyfin web 的做法是按
/// 库类型递归取作品：剧集库递归取 Series、电影库递归取 Movie；混合库没有单一作品
/// 类型，仍按文件夹树浏览。按文件夹浏览的入口保留（网格页头的切换）。
///
/// 能力判据沿用本仓口径 `browser is MediaServerLibraryItems`；不实现它的服务器
/// （Plex 的分区本来就直接是作品）照旧走 [MediaServerBrowser.listChildren]。
abstract interface class MediaServerLibraryItems {
  /// 列 [library] 的作品（翻页与 [MediaServerBrowser.listChildren] 同口径：只认
  /// [MediaServerPage.nextStartIndex]）。混合库等价于 `listChildren(library.id)`。
  Future<MediaServerPage> listLibraryItems({
    required MediaServerLibrary library,
    int startIndex = 0,
    int limit = kMediaServerPageSize,
    MediaServerSort sort = MediaServerSort.name,
  });
}

/// 可选能力：按条目取它的全部版本（BUG-3329 / mxYhpVcwOX）。
///
/// 清单不带 MediaSources（BUG-1891），所以详情页点某一集时要单独问这一集有几个
/// 版本，多于一个才先让用户选版本再播。能力判据 `browser is MediaServerItemVersions`：
/// 不实现它的服务器（Plex v1 只 direct play 服务器默认那一条）点集直接播。
abstract interface class MediaServerItemVersions {
  /// [item]（可播叶子）的全部版本，服务器默认那条在前；单版本返回一条或空表。
  /// 失败抛出（调用方记日志后按服务器默认版本播放，播放页画质菜单里照样能换）。
  Future<List<MediaServerVersion>> listItemVersions(MediaServerItem item);
}

/// 服务器上的一个媒体库（Jellyfin「视图」）。
class MediaServerLibrary {
  const MediaServerLibrary({
    required this.id,
    required this.name,
    required this.kind,
    this.hasCover = false,
  });

  final String id;
  final String name;
  final MediaServerLibraryKind kind;

  /// 库本身有没有主图（Jellyfin 库视图可以有封面）。
  final bool hasCover;
}

enum MediaServerLibraryKind {
  movies,
  tvShows,

  /// 混合 / 家庭视频 / 未标类型的视频库。
  mixed,
}

/// 条目类型。服务器的其它类型（Audio / Book / Photo…）在实现侧滤掉，不进来。
enum MediaServerItemType {
  movie,
  series,
  season,
  episode,

  /// BoxSet / Playlist / 普通文件夹：可继续下钻但本身不可播。
  folder,
}

enum MediaServerSort { name, dateAdded, premiereDate, communityRating }

enum MediaServerImageKind { primary, backdrop, thumb, logo }

/// 服务器上的一个条目（电影 / 剧 / 季 / 集 / 文件夹）。
///
/// 字段只保留浏览与播放要用的；不带 MediaSources 这类重字段（那是
/// `RemoteVideoDetailFetch` 单条目按需补的，见 BUG-1891）。
class MediaServerItem {
  const MediaServerItem({
    required this.id,
    required this.name,
    required this.type,
    this.originalTitle,
    this.seriesId,
    this.seriesName,
    this.seasonId,
    this.seasonNumber,
    this.episodeNumber,
    this.productionYear,
    this.durationMs,
    this.positionMs = 0,
    this.lastPlayedAtMs = 0,
    this.played = false,
    this.playedPercentage,
    this.childCount,
    this.episodeCount,
    this.unplayedChildCount,
    this.hasCover = false,
    this.hasBackdrop = false,
    this.hasThumb = false,
    this.hasLogo = false,
    this.parentThumbItemId,
    this.parentBackdropItemId,
    this.parentLogoItemId,
    this.seriesCoverItemId,
    this.overview,
    this.communityRating,
    this.genres = const <String>[],
    this.providerIds = const <String, String>{},
    this.hasSubtitle = false,
    this.versions = const <MediaServerVersion>[],
    this.versionCount,
  });

  final String id;
  final String name;
  final MediaServerItemType type;

  /// 原名（Jellyfin / Emby `OriginalTitle`）：中文库里通常是外文原题。搜索把关
  /// （`media_server_search_match.dart`）拿它和 [name] 一起匹配，用户按原题搜也能命中。
  final String? originalTitle;

  /// 集 / 季所属的剧（Jellyfin `SeriesId` / `SeriesName`）。
  final String? seriesId;
  final String? seriesName;

  /// 集所属的季（Jellyfin `SeasonId`）。
  final String? seasonId;

  /// 季号（对 Season 是自身序号，对 Episode 是 `ParentIndexNumber`）。
  final int? seasonNumber;

  /// 集号（`IndexNumber` / Plex `index`）。服务器没给就是 null——**不要**拿列表
  /// 位置补：位置不是集号，显示成集号会误导（VF5D4O_Tyx）。
  final int? episodeNumber;
  final int? productionYear;
  final int? durationMs;

  /// 服务器端断点（`UserData.PlaybackPositionTicks` → ms）。0 = 无。
  final int positionMs;

  /// 断点更新时刻（`UserData.LastPlayedDate` → epoch ms）。0 = 无。
  final int lastPlayedAtMs;

  /// 服务器端标记为已看完（`UserData.Played`）。
  final bool played;
  final double? playedPercentage;

  /// 容器的子项数（剧的集数 / 季数、文件夹的条目数）。
  final int? childCount;

  /// 剧的总集数（Jellyfin `RecursiveItemCount`）。[childCount] 对剧是季数，
  /// 显示「全 N 话」必须用这个。
  final int? episodeCount;

  /// 容器的未看子项数（`UserData.UnplayedItemCount`）。
  final int? unplayedChildCount;
  final bool hasCover;

  final bool hasBackdrop;

  /// 横版缩略图 / logo 有无（Jellyfin `ImageTags.Thumb` / `ImageTags.Logo`）；
  /// [MediaServerBrowser.coverUrl] 按它们决定要不要给 URL，免得页面拿着一个
  /// 必 404 的地址去请求。
  final bool hasThumb;
  final bool hasLogo;

  /// 集 / 季可借用的上级横图所在条目 id（通常是剧）：Thumb 与 Backdrop 各一。
  /// 只在服务器确实报了对应图片 tag 时非 null。拿它们取图时把 id 当成一个
  /// `hasThumb` / `hasBackdrop` 的条目交给 [MediaServerBrowser.coverUrl] 即可。
  final String? parentThumbItemId;
  final String? parentBackdropItemId;

  /// 集 / 季可借用的上级 logo（标题艺术字）所在条目 id（通常是剧；Jellyfin / Emby
  /// `ParentLogoItemId` + `ParentLogoImageTag`，Plex 集的 `clearLogo` 图挂在剧上时
  /// 取剧的 ratingKey）。只在服务器确实报了 logo 时非 null，用法同
  /// [parentBackdropItemId]。
  final String? parentLogoItemId;

  /// 集所属剧的竖版海报所在条目 id（Jellyfin / Emby `SeriesId` +
  /// `SeriesPrimaryImageTag`，Plex `grandparentThumb`）；只在服务器确实报了剧海报时
  /// 非 null。集自己的 Primary 是 16:9 截图：竖槽（条目卡 / 首页海报位）要「剧封面」
  /// 时用 [coverItem]，不要直接拿集去取图；横槽（服务器首页「继续观看」16:9 卡）反过来
  /// 集截图优先、剧海报垫底，见 `mediaServerContinueImages`。
  final String? seriesCoverItemId;
  final String? overview;
  final double? communityRating;
  final List<String> genres;

  /// 外部 ID（Jellyfin / Emby `ProviderIds`），键小写：`tmdb` / `imdb` / `tvdb` /
  /// `anidb` …；服务器没给（或该服务器类型不报）为空。入库时作为作品的非主交叉
  /// 引用落库（BUG-5477）。
  final Map<String, String> providerIds;

  /// 服务器粗粒度 `HasSubtitles`（图形轨也算 true；精确判断在播放页按详情取）。
  final bool hasSubtitle;

  /// 可播叶子的全部版本（Emby / Jellyfin `MediaSources[]`：同一部电影 / 同一集挂了
  /// 1080p 与 4K 两个文件时就有两条）。只有 [MediaServerBrowser.itemDetail] 填它，
  /// 清单条目恒空（BUG-1891：清单不带 MediaSources）。多于一条时详情页给「版本」
  /// 选择，选中的经 [rememberMediaServerVersion] 记住、播放取流时按它带
  /// `MediaSourceId`。
  final List<MediaServerVersion> versions;

  /// 清单条目上服务器报的版本数（Jellyfin / Emby `MediaSourceCount`：只在点名该
  /// 字段且版本数不为 1 时给出）。null = 清单没说（单版本或服务器不报），要准数得
  /// 走 [MediaServerItemVersions.listItemVersions]。只用来在集卡上提示「N 个版本」。
  final int? versionCount;

  /// 已知的版本数：详情带了 [versions] 以它为准，否则用清单的 [versionCount]；
  /// 都没有为 null。
  int? get knownVersionCount =>
      versions.isNotEmpty ? versions.length : versionCount;

  /// 展示用「封面条目」：集在服务器报了剧海报时返回一个只带主图旗子的剧条目
  /// （交给 [MediaServerBrowser.coverUrl] 即得剧海报）；其余（电影 / 剧 / 季 / 无剧
  /// 海报信息的集）就是自己，调用方对「没有剧图」自然回落到集自身的图。
  MediaServerItem get coverItem {
    final String? cover = seriesCoverItemId;
    if (type != MediaServerItemType.episode || cover == null || cover.isEmpty) {
      return this;
    }
    return MediaServerItem(
      id: cover,
      name: seriesName ?? '',
      type: MediaServerItemType.series,
      hasCover: true,
    );
  }

  /// 详情页、入库剧照与播放选集使用同一张集图。电影仍用主图。
  MediaServerImageKind get playbackImageKind =>
      type == MediaServerItemType.episode && hasThumb
      ? MediaServerImageKind.thumb
      : MediaServerImageKind.primary;

  bool get isPlayable =>
      type == MediaServerItemType.movie || type == MediaServerItemType.episode;

  bool get isContainer => !isPlayable;

  /// `S01E02` 形态的季集编码；缺号返回空串。
  String get episodeCode {
    if (type != MediaServerItemType.episode ||
        seasonNumber == null ||
        episodeNumber == null) {
      return '';
    }
    return videoEpisodeToken(seasonNumber!, episodeNumber!);
  }
}

/// 一页条目 + 服务器报的总数；[hasMore] 由页面决定要不要继续翻。
class MediaServerPage {
  const MediaServerPage({
    required this.items,
    required this.totalCount,
    required this.startIndex,
    int? nextStartIndex,
  }) : _nextStartIndex = nextStartIndex;

  const MediaServerPage.empty()
    : items = const <MediaServerItem>[],
      totalCount = 0,
      startIndex = 0,
      _nextStartIndex = null;

  final List<MediaServerItem> items;
  final int totalCount;
  final int startIndex;

  /// 实现在客户端滤掉了非视频域类型时显式给出的下一页起点（= 服务器实际返回的
  /// 行数 + [startIndex]）；null = 没滤，按 `items.length` 推。
  final int? _nextStartIndex;

  bool get hasMore => nextStartIndex < totalCount;

  /// 下一页起点（[hasMore] 为 false 时无意义）。翻页只认它：一页里被实现侧滤掉的
  /// 条目在服务器那边照样占着序号，拿 `startIndex + items.length` 会把下一页的
  /// 前几条重复取回来。
  int get nextStartIndex => _nextStartIndex ?? startIndex + items.length;
}

/// 一个可播条目的一个版本（Emby / Jellyfin 的一条 `MediaSource`）。
class MediaServerVersion {
  const MediaServerVersion({
    required this.id,
    this.name,
    this.container,
    this.sizeBytes,
    this.bitrate,
    this.width,
    this.height,
    this.videoCodec,
    this.videoRange,
    this.audioTracks = const <MediaServerStreamTrack>[],
    this.subtitleTracks = const <MediaServerStreamTrack>[],
  });

  /// MediaSource id（取流时作 `MediaSourceId`；与条目 id 互相独立）。
  final String id;

  /// 服务器给的版本名（Emby 多版本时通常是文件名去掉公共前缀后的部分，如
  /// `1080p` / `4K HDR`）。
  final String? name;
  final String? container;
  final int? sizeBytes;

  /// 总码率（bps）。
  final int? bitrate;
  final int? width;
  final int? height;
  final String? videoCodec;

  /// `SDR` / `HDR10` / `DOVI` …；SDR 不显示。
  final String? videoRange;
  final List<MediaServerStreamTrack> audioTracks;
  final List<MediaServerStreamTrack> subtitleTracks;

  /// 分辨率档：按宽度判（宽银幕 1920×800 仍是 1080p），宽度缺失再看高度。
  String? get resolutionLabel {
    final int? w = width;
    final int? h = height;
    if (w != null && w > 0) {
      if (w >= 3800) return '2160p';
      if (w >= 2500) return '1440p';
      if (w >= 1900) return '1080p';
      if (w >= 1260) return '720p';
      if (w >= 950) return '540p';
      if (h != null && h > 0) return '${h}p';
      return '480p';
    }
    return h != null && h > 0 ? '${h}p' : null;
  }

  /// 规格摘要：`1080p H264 · 1.9 GB · 11.2 Mbps`（与主流 Emby 客户端版本菜单同
  /// 口径，纯数字与编码名，不进 i18n）。缺项省略。
  String get qualitySummary {
    final List<String> head = <String>[
      ?resolutionLabel,
      if (videoCodec case final String codec when codec.isNotEmpty)
        codec.toUpperCase(),
      if (videoRange case final String range
          when range.isNotEmpty && range.toUpperCase() != 'SDR')
        range,
    ];
    return <String>[
      if (head.isNotEmpty) head.join(' '),
      if (sizeBytes case final int size when size > 0)
        formatMediaServerBytes(size),
      if (bitrate case final int rate when rate > 0)
        formatMediaServerBitrate(rate),
    ].join(' · ');
  }

  /// 菜单 / 胶囊的主文案：有版本名用版本名，否则用规格摘要。
  String get title {
    final String? n = name?.trim();
    if (n != null && n.isNotEmpty) return n;
    final String summary = qualitySummary;
    return summary.isEmpty ? id : summary;
  }

  /// 「同一部剧换一集也选同类版本」的匹配签名（分辨率 + 编码 + 动态范围）。
  String get signature => <String>[
    resolutionLabel ?? '',
    (videoCodec ?? '').toLowerCase(),
    (videoRange ?? '').toLowerCase(),
  ].join('|');
}

/// 一个版本里的一条音轨 / 字幕轨（`MediaStreams[]`）。
class MediaServerStreamTrack {
  const MediaServerStreamTrack({
    required this.index,
    this.displayTitle,
    this.language,
    this.codec,
    this.isDefault = false,
    this.isExternal = false,
  });

  /// 服务器全局流号（`MediaStreams[].Index`）。
  final int index;

  /// 服务器拼好的展示名（`DisplayTitle`，如 `Japanese AAC stereo (默认)`）。
  final String? displayTitle;
  final String? language;
  final String? codec;
  final bool isDefault;
  final bool isExternal;

  String get label {
    final String? title = displayTitle?.trim();
    if (title != null && title.isNotEmpty) return title;
    return <String>[
      if (language case final String l when l.isNotEmpty) l,
      if (codec case final String c when c.isNotEmpty) c.toUpperCase(),
    ].join(' ');
  }
}

/// 版本的单行文案（播放页版本菜单）：`版本名 · 1080p H264 · 1.9 GB · 11.2 Mbps`；
/// 没有版本名只给规格摘要。
String mediaServerVersionLabel(MediaServerVersion version) {
  final String title = version.title;
  final String summary = version.qualitySummary;
  if (summary.isEmpty || summary == title) return title;
  return '$title · $summary';
}

/// `1.9 GB` / `850 MB`（1024 进制，与 Emby 客户端同口径）。
String formatMediaServerBytes(int bytes) {
  const int mib = 1024 * 1024;
  const int gib = 1024 * mib;
  if (bytes >= gib) return '${(bytes / gib).toStringAsFixed(1)} GB';
  if (bytes >= mib) return '${(bytes / mib).round()} MB';
  return '${(bytes / 1024).round()} KB';
}

/// `11.2 Mbps` / `640 kbps`。
String formatMediaServerBitrate(int bitsPerSecond) {
  if (bitsPerSecond >= 1000000) {
    return '${(bitsPerSecond / 1000000).toStringAsFixed(1)} Mbps';
  }
  return '${(bitsPerSecond / 1000).round()} kbps';
}

/// 「同一条目多版本选哪个」的记忆存储（键 → 值的字符串 KV）。
///
/// 进程级装配点：缺省是进程内 map（测试 / 弹窗入口），主进程在偏好装载时
/// （`PreferencesRepository.loadFromDb`）换成落偏好表的实现，重启后仍记得。
abstract interface class MediaServerVersionMemory {
  String? read(String key);
  void write(String key, String value);
}

class InMemoryMediaServerVersionMemory implements MediaServerVersionMemory {
  final Map<String, String> _values = <String, String>{};

  @override
  String? read(String key) => _values[key];

  @override
  void write(String key, String value) => _values[key] = value;
}

/// 全局装配点（见 [MediaServerVersionMemory]）。
MediaServerVersionMemory mediaServerVersionMemory =
    InMemoryMediaServerVersionMemory();

String _versionItemKey(String serverId, String itemId) =>
    '$serverId|item|$itemId';

String _versionSeriesKey(String serverId, String seriesId) =>
    '$serverId|series|$seriesId';

/// 记住用户给 [itemId] 选的版本；同时按剧记住签名，这部剧的其它集没单独选过时
/// 优先挑同名 / 同规格的版本（双版本剧不用每集重选）。
void rememberMediaServerVersion({
  required String serverId,
  required String itemId,
  required String? seriesId,
  required MediaServerVersion version,
}) {
  mediaServerVersionMemory.write(_versionItemKey(serverId, itemId), version.id);
  if (seriesId != null && seriesId.isNotEmpty) {
    mediaServerVersionMemory.write(
      _versionSeriesKey(serverId, seriesId),
      '${version.signature}\n${version.name ?? ''}',
    );
  }
}

/// 该条目此刻会播的版本在 [versions] 里的下标：本条目记住的选择 > 同剧记住的
/// 同名版本 > 同剧记住的同规格版本 > 0（服务器默认的第一条）。[versions] 为空
/// 返回 -1。
int resolveMediaServerVersionIndex({
  required String serverId,
  required String itemId,
  required String? seriesId,
  required List<MediaServerVersion> versions,
}) {
  if (versions.isEmpty) return -1;
  if (versions.length == 1) return 0;
  return matchRememberedMediaServerVersion(
        serverId: serverId,
        itemId: itemId,
        seriesId: seriesId,
        versions: versions,
      ) ??
      0;
}

/// 记住的选择能不能在 [versions] 里对上：本条目记住的 > 同剧记住的同名 > 同剧
/// 记住的同规格（分辨率 + 编码 + 动态范围，[MediaServerVersion.signature]）。
/// 对不上（没选过 / 这一集没有那种版本）返回 null——详情页点集时据此决定要不要
/// 先问用户（mxYhpVcwOX：同剧其它集默认同一版本规格，匹配不到再问）。
int? matchRememberedMediaServerVersion({
  required String serverId,
  required String itemId,
  required String? seriesId,
  required List<MediaServerVersion> versions,
}) {
  if (versions.isEmpty) return null;
  final String? pinned = mediaServerVersionMemory.read(
    _versionItemKey(serverId, itemId),
  );
  if (pinned != null) {
    final int index = versions.indexWhere(
      (MediaServerVersion v) => v.id == pinned,
    );
    if (index >= 0) return index;
  }
  if (seriesId != null && seriesId.isNotEmpty) {
    final String? raw = mediaServerVersionMemory.read(
      _versionSeriesKey(serverId, seriesId),
    );
    if (raw != null) {
      final int split = raw.indexOf('\n');
      final String signature = split < 0 ? raw : raw.substring(0, split);
      final String name = split < 0 ? '' : raw.substring(split + 1);
      if (name.isNotEmpty) {
        final int byName = versions.indexWhere(
          (MediaServerVersion v) => v.name == name,
        );
        if (byName >= 0) return byName;
      }
      final int bySignature = versions.indexWhere(
        (MediaServerVersion v) => v.signature == signature,
      );
      if (bySignature >= 0) return bySignature;
    }
  }
  return null;
}
