import 'package:fushi_engine/media/video/metadata/assigned_directory_seasons.dart';
import 'package:path/path.dart' as p;
import 'package:fushi/src/media/collections/add_to_collection_dialog.dart'
    show CollectionMemberVisibility;
import 'package:fushi/src/media/video/disc/remote_disc_actions.dart';
import 'package:fushi/src/media/video/media_server/media_server_browser.dart'
    show MediaServerBrowser;
import 'package:fushi_engine/media/collections/collection_season_groups.dart'
    show collectionGroupKeyForFilename, seasonNumberOfGroupKey;
import 'package:fushi_engine/media/collections/collection_section_loader.dart'
    show localVideoSeason;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_filename_parser.dart'
    show VideoNameInfo, parseVideoFilename, parsedEpisodeNumbersOf;
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show RemoteVideoInfo;
import 'package:fushi/src/sync/interconnect_download_manager.dart';
import 'package:fushi/src/sync/remote_cover_fetcher.dart';
import 'package:fushi/src/sync/remote_video_client.dart'
    show RemoteVideoPlayedMark;
import 'package:fushi_core/fushi_core.dart'
    show
        MediaCollectionItemRow,
        MediaCollectionRow,
        MediaKind,
        VideoBookRow,
        VideoMetadataEpisodeRow,
        rootRegistry;

/// 合集的一个**成员槽**：本地视频行 [local] 或「只在对端、本机没有」的远端占位
/// [remote]，二者恰一非空。
///
/// 为什么合集成员不能只是 [VideoBookRow]：合集清单是**跨端 union**
/// （`CollectionSyncEngine` / `applyCollectionLocalChanges`），互联客户端本地的
/// `media_collection_items` 里必然存在「entryKey 是 host 侧 bookUid、本机没有对应
/// 视频行」的成员行。把成员窄化成本地行，等于在客户端把整个合集判空
/// （BUG-1704：详情页显示「合集为空」）。库页早就用同构的 `_VideoSlot` 混排本地卡与
/// 远端占位卡，详情页沿用同一模型。
///
/// 能力边界与库页一致：远端槽只支持**流播 / 下载**，不参与任何写本地库的管理动作
/// （改集名、批量字幕、补缺集、删除本体）——那些动作的调用方取 [local] 子集。
class CollectionEpisodeSlot {
  const CollectionEpisodeSlot.local(
    VideoBookRow this.local, {
    this.remoteMirror,
  }) : remote = null;
  const CollectionEpisodeSlot.remote(RemoteVideoInfo this.remote)
    : local = null,
      remoteMirror = null;

  /// 本机视频行；null = 该集只在对端。
  final VideoBookRow? local;

  /// 对端下发的远端条目；null = 该集在本机。
  final RemoteVideoInfo? remote;

  /// 本机这一集在远端源上的**同一集**（BUG-2978：本地成员与远端成员各占一槽）。
  ///
  /// 合集清单是跨端 union：媒体服务器（Jellyfin/Emby）按剧名把单集收养进同名本地
  /// 合集、互联 host 的文件名与本机不同，都会让同一集以两个 entryKey 同时在
  /// `media_collection_items` 里——本地一行 + 远端一行。两行不是两集，解析成员时
  /// 由 [pairRemoteEpisodesWithLocal] 归并成一槽：本地优先（播放、刮削资料、管理
  /// 动作都认 [local]），远端那份挂在这里保留为同一集的第二播放来源，不再单独
  /// 出一张远端卡、也不再进「下载远端集」清单（本机已经有了）。
  final RemoteVideoInfo? remoteMirror;

  /// 该集只在对端（渲染云角标、禁用本地管理动作的唯一判据）。
  bool get isRemote => local == null;

  /// 成员键：本地是 `VideoBooks.bookUid`，远端是 host 侧的 video id——二者同域
  /// （host 下发的 id 就是它自己的 bookUid），故也正是本地 `media_collection_items`
  /// 里那一行的 `entryKey`。
  String get entryKey => local?.bookUid ?? remote!.id;

  String get title => local?.title ?? remote!.title;

  /// 集号 / 分季解析的输入：本地用真实文件路径；远端用 host 下发的文件名
  /// （[RemoteVideoInfo.parseName]：host 刮削后标题已是分集名，按标题解析季号会
  /// 让几十集排成一列，BUG-3613；旧 host / 媒体服务器回落标题）。
  String get filename =>
      rootRegistry.tryResolveNullable(local?.videoPath) ?? remote!.parseName;

  /// 分栏键的底子：本地槽按文件路径派生（手动分栏 / 手动季集指定由调用方经
  /// `loadCollectionSections` 叠上去）；远端槽用 host 下发的生效分栏
  /// （[RemoteVideoInfo.collectionGroupKey]：host 的覆盖表本机没有，BUG-5084），
  /// 旧 host 不下发时按文件名派生。
  String get baseSectionKey => local != null
      ? collectionGroupKeyForFilename(
          rootRegistry.localPathOrEmpty(local!.videoPath),
        )
      : remote!.collectionGroupKey;

  int get positionMs => local?.lastPositionMs ?? remote!.positionMs;

  /// 看完：本地行或其远端同集任一标记看完即算——在媒体服务器上看完的那一集，
  /// 归并后不能因为「本地优先」就变回未看。
  bool get completed => local != null
      ? local!.completedAt != null || remoteMirror?.completedAt != null
      : remote!.completedAt != null;

  /// 最近播放时刻（epoch 毫秒）；远端的真相源是 host 下发的进度更新戳，与首页
  /// 「继续观看」行同一口径。
  int? get lastPlayedAtMs =>
      local != null ? local!.lastPlayedAt : remote!.positionUpdatedAtMs;

  int? get importedAt => local?.importedAt ?? remote?.importedAt;

  /// 封面本地路径（远端槽恒 null，封面走 [remoteCoverUrl]）。
  String? get coverPath => rootRegistry.tryResolveNullable(local?.coverPath);

  String? get remoteCoverUrl => remote?.coverUrl;
}

/// 解析一个合集的**有序**视频成员槽（本地行 + 只在对端的远端占位）。
///
/// 顺序即 `media_collection_items` 的落盘序（跨端 LWW 同步的合集序），远端成员天然
/// 落在它在 host 上的位置——「第 5 集只在 host、1~4 在本机」显示成连续的 1..5，而不是
/// 把远端集堆到末尾。
///
/// [loadRemoteMembers] = null（日历页一类没有远端上下文的调用方）或对端不可达时，
/// 解析不到本地行的成员**照旧丢弃**，与远端支持引入前逐字节同行为。远端只问
/// 「本机缺的那几集」的 id（[CollectionRemoteContext.loadRemoteMembers]），不要整份
/// 远端清单。
Future<List<CollectionEpisodeSlot>> loadCollectionEpisodeSlots({
  required VideoBookRepository repository,
  required int collectionId,
  Future<List<RemoteVideoInfo>> Function(List<String> ids)? loadRemoteMembers,
}) async {
  final List<MediaCollectionItemRow> items = await repository
      .getCollectionItems(collectionId);
  final List<String> videoKeys = <String>[
    for (final MediaCollectionItemRow item in items)
      if (item.mediaType == MediaKind.video.dbValue) item.entryKey,
  ];
  final Map<String, VideoBookRow> localByUid = <String, VideoBookRow>{
    for (final VideoBookRow row in await repository.getByBookUids(videoKeys))
      row.bookUid: row,
  };
  final List<String> missingKeys = <String>[
    for (final String key in videoKeys)
      if (!localByUid.containsKey(key)) key,
  ];
  Map<String, RemoteVideoInfo> remoteById = const <String, RemoteVideoInfo>{};
  // 全员本地时一次远端都不问：详情页是高频入口，没有缺口就没有理由付网络/缓存
  // 代价（有缓存也仍是一次 provider 往返）。有缺口也只问缺的那几个 id——远端成员
  // 只可能是它们（本地优先，下面归并也只在缺口集合里配对）。
  if (missingKeys.isNotEmpty && loadRemoteMembers != null) {
    try {
      final List<RemoteVideoInfo> remote = await loadRemoteMembers(missingKeys);
      remoteById = <String, RemoteVideoInfo>{
        for (final RemoteVideoInfo info in remote) info.id: info,
      };
    } catch (_) {
      // 离线 / 未配对 / 拉取失败：退化成「只有本地成员」，与库页远端占位卡的离线
      // 语义一致（不显示占位，绝不因为对端不可达就让页面报错）。
      remoteById = const <String, RemoteVideoInfo>{};
    }
  }
  // 同一集的本地成员与远端成员归并成一槽（本地优先），否则详情页每集出两张卡、
  // 「已看完 x/N」「选集 N」把同一集数两遍。
  final List<VideoBookRow> localMembers = <VideoBookRow>[
    for (final String key in videoKeys)
      if (localByUid[key] case final VideoBookRow local) local,
  ];
  final List<RemoteVideoInfo> remoteMembers = <RemoteVideoInfo>[
    for (final String key in videoKeys)
      if (!localByUid.containsKey(key))
        if (remoteById[key] case final RemoteVideoInfo info) info,
  ];
  final Map<String, String> localUidByRemoteId = pairRemoteEpisodesWithLocal(
    local: localMembers,
    remote: remoteMembers,
    // 只有真要配对时才查。
    scrapedSeasons: localMembers.isEmpty || remoteMembers.isEmpty
        ? const <String, int>{}
        : await repository.scrapedSeasons(<String>[
            for (final VideoBookRow row in localMembers) row.bookUid,
          ]),
    directorySeasons: localMembers.isEmpty || remoteMembers.isEmpty
        ? VideoEpisodeAssignments.none
        : await repository.assignedDirectorySeasons(),
  );
  final Map<String, RemoteVideoInfo> mirrorByLocalUid =
      <String, RemoteVideoInfo>{
        for (final MapEntry<String, String> pair in localUidByRemoteId.entries)
          pair.value: remoteById[pair.key]!,
      };
  final List<CollectionEpisodeSlot> slots = <CollectionEpisodeSlot>[];
  for (final String key in videoKeys) {
    final VideoBookRow? local = localByUid[key];
    if (local != null) {
      slots.add(
        CollectionEpisodeSlot.local(local, remoteMirror: mirrorByLocalUid[key]),
      );
      continue;
    }
    // 已并进本地同集的远端成员不再单独占槽。
    if (localUidByRemoteId.containsKey(key)) continue;
    if (remoteById[key] case final RemoteVideoInfo info) {
      slots.add(CollectionEpisodeSlot.remote(info));
    }
  }
  return slots;
}

/// 视频域合集成员行在详情页（[loadCollectionEpisodeSlots]）里是否占一槽的**同步**
/// 判据，交给「加入合集」弹窗计数（[CollectionMemberVisibility]，BUG-3361 跨域补漏）。
///
/// 与 [loadCollectionEpisodeSlots] 同一规则：
///  * 非 video 行（混合合集里的书 / 游戏）不占槽；
///  * 本机有这行视频（[localBookUids]）→ 占槽；
///  * 本机没有：只在远端清单里（[remoteOnlyIds]）且未被本机同一集归并
///    （[mirroredRemoteIds]，[remoteEpisodesMirroredLocally] 的结果）时才占槽——
///    离线 / 未配对 / 关掉「显示远端条目」时远端清单为空，占位行一律不数，与详情页
///    「解析不到本地行的成员照旧丢弃」一致；
///  * 已删除视频留下的孤儿行（两边都没有）不占槽。
CollectionMemberVisibility videoCollectionMemberVisibility({
  required Set<String> localBookUids,
  required Set<String> remoteOnlyIds,
  Set<String> mirroredRemoteIds = const <String>{},
}) {
  return (String mediaType, String entryKey) {
    if (mediaType != MediaKind.video.dbValue) return false;
    if (localBookUids.contains(entryKey)) return true;
    return remoteOnlyIds.contains(entryKey) &&
        !mirroredRemoteIds.contains(entryKey);
  };
}

/// 合集成员的**展示集号**（BUG-1544 / BUG-2369 / BUG-4921）：[filenames] 按成员顺序
/// 给出（本地是视频路径，远端是 [RemoteVideoInfo.parseName]，即
/// [CollectionEpisodeSlot.filename]），**整批**解析出第 [index] 个成员的真实集号；
/// 解析不出才回落顺位号 `index + 1`。
///
/// 与合集详情页集卡序号同一判据：库页合集卡「继续看 第 N 集」走这里，不再用续播
/// 下标 +1——只导入后半季时顺位号与真实集号错位（第 151 集写成第 1 集）。
int collectionMemberEpisodeNumber(List<String> filenames, int index) =>
    parsedEpisodeNumbersOf(filenames)[index] ?? index + 1;

/// 跨来源的分集身份：季号（解析不出视作第 1 季，与分季分组同口径）+ 集号。
typedef CollectionEpisodeIdentity = ({int season, int episode});

/// 把**同一合集**里「本机有、远端也有」的同一集配对：返回 远端 id → 本地 bookUid。
///
/// 纯函数，合集详情页（[loadCollectionEpisodeSlots]）与库页混排（远端占位卡）
/// 共用同一判据，两处的集数口径因此一致。
///
/// 身份 = (季号, 集号)：本地从真实文件路径整批解析（与集卡序号同一个
/// [parsedEpisodeNumbersOf]，季号走 [localVideoSeason] 的父目录回落），远端从
/// [RemoteVideoInfo.parseName] 解析（互联 host 下发的文件名；媒体服务器 / 旧 host
/// 回落标题，媒体服务器标题是 `剧名 S01E02 集名`）。它不是路径，故走
/// [parseVideoFilename]——`Fate/Zero` 这种带斜杠的剧名不能被当成目录切开。季号只写在
/// host 目录上时文件名里没有，取 host 按完整路径算好下发的分栏
/// （[RemoteVideoInfo.sectionKey]），两侧才是同一把键（BUG-6820）。
///
/// host 的分栏跟着它的刮削结果走，本机也得一样：[scrapedSeasons] 是本机刮削后绑到的季号
/// （[FushiDatabase.getScrapedVideoSeasons]），目录上的季号只是线索时以它为准（BUG-6463）。
/// 用户给目录指定过季号的（[directorySeasons]）就是那一季。
/// 不能换成本机的生效分栏：那里面有用户手动拖过的分栏，说的是摆在哪，不是哪一集。
///
/// 只配**两边各自唯一**的身份：同一身份在本地或远端出现多次（多版本、解析撞号）
/// 时宁可不并，也不把两集错并成一集；解析不出集号的（PV / 特典 / 电影）一律不并。
Map<String, String> pairRemoteEpisodesWithLocal({
  required List<VideoBookRow> local,
  required List<RemoteVideoInfo> remote,
  required Map<String, int> scrapedSeasons,
  required VideoEpisodeAssignments directorySeasons,
}) {
  if (local.isEmpty || remote.isEmpty) return const <String, String>{};
  final List<int?> localEpisodes = parsedEpisodeNumbersOf(<String>[
    for (final VideoBookRow row in local)
      rootRegistry.localPathOrEmpty(row.videoPath),
  ]);
  final Map<CollectionEpisodeIdentity, String?> localByIdentity =
      <CollectionEpisodeIdentity, String?>{};
  for (int i = 0; i < local.length; i++) {
    final (int, int)? pin = directorySeasons.pins[local[i].bookUid];
    final int? episode = pin?.$2 ?? localEpisodes[i];
    if (episode == null) continue;
    final CollectionEpisodeIdentity identity = (
      season:
          pin?.$1 ??
          localVideoSeason(
            rootRegistry.localPathOrEmpty(local[i].videoPath),
            scrapedSeason: scrapedSeasons[local[i].bookUid],
            directorySeason: directorySeasons.directories.seasonOf(
              local[i].videoPath,
            ),
          ),
      episode: episode,
    );
    // 撞号 → 记 null（该身份作废），不按先来后到挑一个。
    localByIdentity[identity] = localByIdentity.containsKey(identity)
        ? null
        : local[i].bookUid;
  }
  if (localByIdentity.isEmpty) return const <String, String>{};
  final Map<CollectionEpisodeIdentity, String?> remoteByIdentity =
      <CollectionEpisodeIdentity, String?>{};
  for (final RemoteVideoInfo info in remote) {
    final VideoNameInfo parsed = parseVideoFilename(info.parseName);
    final int? episode = parsed.episode;
    if (episode == null) continue;
    final CollectionEpisodeIdentity identity = (
      season:
          parsed.season ??
          switch (info.sectionKey) {
            final String key => seasonNumberOfGroupKey(key),
            null => null,
          } ??
          // 来源没说在哪一季时才采纳末尾裸数字。
          parsed.trailingSeason ??
          1,
      episode: episode,
    );
    remoteByIdentity[identity] = remoteByIdentity.containsKey(identity)
        ? null
        : info.id;
  }
  final Map<String, String> pairs = <String, String>{};
  remoteByIdentity.forEach((CollectionEpisodeIdentity identity, String? id) {
    final String? uid = localByIdentity[identity];
    if (id != null && uid != null) pairs[id] = uid;
  });
  return pairs;
}

/// 库页口径的同一判据：按**合集**分桶后，返回已被本机同一集覆盖的远端 id 集合
/// （库页据此不再出远端占位卡，与详情页归并后的集数一致）。
///
/// [collectionOfEntry] 给出视频条目（本地 bookUid / 远端 id）所在的合集；不在
/// 合集里的条目没有「同一部作品」的上下文，一律不判重。
Set<String> remoteEpisodesMirroredLocally({
  required List<VideoBookRow> local,
  required List<RemoteVideoInfo> remote,
  required Map<String, int> scrapedSeasons,
  required VideoEpisodeAssignments directorySeasons,
  required int? Function(String entryKey) collectionOfEntry,
}) {
  if (local.isEmpty || remote.isEmpty) return const <String>{};
  final Map<int, List<RemoteVideoInfo>> remoteByCollection =
      <int, List<RemoteVideoInfo>>{};
  for (final RemoteVideoInfo info in remote) {
    final int? cid = collectionOfEntry(info.id);
    if (cid != null) {
      (remoteByCollection[cid] ??= <RemoteVideoInfo>[]).add(info);
    }
  }
  if (remoteByCollection.isEmpty) return const <String>{};
  final Map<int, List<VideoBookRow>> localByCollection =
      <int, List<VideoBookRow>>{};
  for (final VideoBookRow row in local) {
    final int? cid = collectionOfEntry(row.bookUid);
    if (cid != null && remoteByCollection.containsKey(cid)) {
      (localByCollection[cid] ??= <VideoBookRow>[]).add(row);
    }
  }
  final Set<String> mirrored = <String>{};
  remoteByCollection.forEach((int cid, List<RemoteVideoInfo> members) {
    final List<VideoBookRow>? locals = localByCollection[cid];
    if (locals == null) return;
    mirrored.addAll(
      pairRemoteEpisodesWithLocal(
        local: locals,
        remote: members,
        scrapedSeasons: scrapedSeasons,
        directorySeasons: directorySeasons,
      ).keys,
    );
  });
  return mirrored;
}

/// 合集视图的**远端上下文**：让「只在对端」的成员能列出、能播、能取封面。
///
/// 三件事必然同生共死——有互联 client 才拿得到远端清单、才有带鉴权的封面链、才有
/// 流播入口，所以合成一个可空注入而不是三个各自为政的回调。null = 调用方没有远端
/// 上下文（如日历页），合集视图退化成纯本地，与远端支持引入前逐字节相同。
class CollectionRemoteContext {
  const CollectionRemoteContext({
    required this.loadRemoteMembers,
    required this.openEpisode,
    this.coverFetcherFor,
    this.downloadMembers,
    this.scrapeOnHost,
    this.scrapeForHost,
    this.chooseTmdbOrderingOnHost,
    this.downloads,
    this.deleteLocalCopy,
    this.discActions,
    this.playedMarkFor,
    this.onPlayedMarked,
    this.mediaServerFor,
  });

  /// 远端集 id → 它所在来源的媒体服务器浏览能力（Jellyfin / Emby / Plex）。远端来源
  /// 可以多个并存（反馈 k5Ey2AglAf），所以按集问；返回 null = 这一集的来源不是媒体
  /// 服务器（互联 host / 云盘）。详情页据它给「只在服务器上」的远端集出「加入媒体库」
  /// （BUG-6196）：远端成员只带叶子 id，要经它回溯所属作品再走
  /// `MediaServerVideoLibrary` 入库，与服务器详情页同一条路径。
  final MediaServerBrowser? Function(String remoteId)? mediaServerFor;

  /// 远端集 id → 它所在来源的「已播放」协议（媒体服务器 Jellyfin / Emby）。远端来源
  /// 可以多个并存（反馈 k5Ey2AglAf），所以按集问；返回 null = 这一集的来源不支持
  /// （互联 / 云盘的看完状态归对端），详情页不给这一集出标记菜单项。null 函数 = 都不
  /// 支持。落地统一走 `setVideosWatched`（本地行 + 服务器回写同一入口）。
  final RemoteVideoPlayedMark? Function(String remoteId)? playedMarkFor;

  /// 远端集被标记后通知调用方（作废该来源的清单缓存，之后重读拿到新的已播放）。
  final void Function()? onPlayedMarked;

  /// 查对端视频里 id 在 [ids] 中的那几条（合集成员行的 `entryKey` 就是远端视频
  /// id）；服务器上没有的 id 略去，顺序不保证。调用方走共享的 [RemoteLibraryCache]：
  /// 整份清单新鲜时从清单里挑，否则来源支持按 id 查（`RemoteVideoLookup`）就只问
  /// 这几个 id、不等整库枚举，不支持的来源退回整份清单。
  final Future<List<RemoteVideoInfo>> Function(List<String> ids)
  loadRemoteMembers;

  /// 打开一个远端成员：收到本合集**全部**远端成员与起播下标，播放器据此建剧集
  /// 列表并跨成员连播（与库页远端占位卡同一入口）。
  final void Function(
    RemoteVideoInfo episode,
    List<RemoteVideoInfo> members,
    int index,
  )
  openEpisode;

  /// 远端集的封面取数器（钉扎 HTTP 客户端），按集取——每集配着产出它的那个来源
  /// （多个远端来源并存，反馈 k5Ey2AglAf）；返回 null = 该集只画占位图标。
  final RemoteCoverFetcher? Function(RemoteVideoInfo video)? coverFetcherFor;

  /// 把本合集**只在对端**的成员整批下载到本机（串行排队，见
  /// `InterconnectDownloadManager.startBatch`）。null = 该远端源不支持下载
  /// 到本地库（详情页不出「下载远端集」入口）。
  final Future<void> Function(
    MediaCollectionRow collection,
    List<RemoteVideoInfo> members,
  )?
  downloadMembers;

  /// 7a：让 host 用户选定的身份在 host 上重刮本合集（候选搜索也打到 host）。
  /// null = 对端不支持远程刮削。
  final Future<void> Function(MediaCollectionRow collection)? scrapeOnHost;

  /// 7b：本机刮削后把完整资料回写 host。null = 本机无刮削链或对端不支持。
  final Future<void> Function(MediaCollectionRow collection)? scrapeForHost;

  /// TMDB 备选排序（Shoko `PreferredAlternateOrderingID`）在 host 上选定并重刮。
  /// null = 对端不是互联 host。
  final Future<void> Function(MediaCollectionRow collection)?
  chooseTmdbOrderingOnHost;

  /// app 级互联下载管理器：详情页据它给**每一集**画下载进度 / 失败角标（任务键
  /// = 远端集 id = [CollectionEpisodeSlot.entryKey]，与库页远端占位卡同一张表）。
  /// 详情页是普通 StatefulWidget、既有测试不挂 `ProviderScope`，所以由库页注入
  /// 而不是页内取 provider；null = 集卡不画下载态（与注入前逐像素相同）。
  final InterconnectDownloadManager? downloads;

  /// 删掉一集**从配对设备下载到本机的副本**（本机行 + 下载下来的文件），合集成员
  /// 行保留，这一集退回远端集。自带确认框，返回是否真的删了。详情页只对 id 仍在
  /// 对端清单里的本机成员给这条动作（见详情页 `_peerCopyKeys`）。null = 不提供。
  final Future<bool> Function(VideoBookRow row)? deleteLocalCopy;

  /// 远端原盘（第二期）：流式原盘菜单、在 host 上打开。null = 这个远端来源给不出
  /// 原盘（云盘 / 媒体服务器），详情页按「远端资源」说明原因。
  final RemoteDiscActions? discActions;
}

/// 计算合集第一个缺集的 1-based 集号；没有缺集返回 null。
///
/// 对已有规范分集绑定（[canonicalEpisodesByUid]）的成员，优先使用绑定分集的正片
/// 集号（[canonicalSeasonNumberById] 判别非特典季 `seasonNumber > 0`），确保
/// 0-based 文件（`[00]..[11]` 绑到 `1..12`）、识别词偏移、手动钉选和原盘成员都
/// 不被误判缺集；未绑定成员与远端槽回落文件名解析集号。
int? firstMissingCollectionEpisode({
  required Iterable<CollectionEpisodeSlot> slots,
  required Map<String, List<VideoMetadataEpisodeRow>> canonicalEpisodesByUid,
  required Map<int, int> canonicalSeasonNumberById,
  int? scrapedEpisodeCount,
}) {
  final Set<int> present = <int>{};
  for (final CollectionEpisodeSlot slot in slots) {
    final List<VideoMetadataEpisodeRow>? bound =
        canonicalEpisodesByUid[slot.entryKey];
    if (bound != null && bound.isNotEmpty) {
      for (final VideoMetadataEpisodeRow episode in bound) {
        final int seasonNumber =
            canonicalSeasonNumberById[episode.seasonId] ?? 1;
        if (seasonNumber > 0 && episode.episodeNumber > 0) {
          present.add(episode.episodeNumber);
        }
      }
      continue;
    }
    final int? episode = parseVideoFilename(p.basename(slot.filename)).episode;
    if (episode != null && episode > 0) {
      present.add(episode);
    }
  }
  if (present.isEmpty) return null;
  final int maxEpisode = present.reduce((int a, int b) => a > b ? a : b);
  for (int i = 1; i <= maxEpisode; i++) {
    if (!present.contains(i)) return i;
  }
  final int episodeCount = scrapedEpisodeCount ?? 0;
  if (episodeCount > maxEpisode) return maxEpisode + 1;
  return null;
}
