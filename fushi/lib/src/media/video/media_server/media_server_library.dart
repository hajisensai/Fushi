/// 媒体服务器（Jellyfin / Emby / 飞牛 / Plex）条目的「加入媒体库」与从媒体库重开。
///
/// 2026-10-23：与在线视频源的入库（`anime_source_library.dart`）同一形态，**不升
/// schema**——
/// - 每个可播叶子（电影 / 集）一行 `VideoBooks`：`bookUid` = 服务器条目 id（分区里
///   直接播放时 `RemoteVideoInfo.id` 就是它，入库前后断点 / 字幕记忆连续）；
///   `videoPath` 是非 http 的 `media-server://` 标识（[mediaServerVideoPath]，所有
///   「按 http 判本地文件」的门都认它）；`streamSpecJson` 是重开规格
///   [MediaServerBookSpec]（服务器身份 + 条目快照），重开时按设置里同一台服务器的
///   配置现建客户端取流——流地址带令牌、换线路就变，不落库；
/// - 同一部剧的集经 [RemoteCollectionAdoptionService] 归进以剧名命名的 playlist
///   合集（与媒体服务器混排 / 互联下载入库同一条收养路径），合集与各集封面用剧的
///   海报；
/// - 作品资料（简介 / 评分 / 类型 / 背景 / 分集名与剧照）与服务器上的观看状态由
///   `media_server_metadata.dart` 在每次入库 / 后台补新集时同步（BUG-5477）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha1;
import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/tracking/remote_anime_link.dart';
import 'package:fushi_engine/media/video/library/video_library_projection.dart';
import 'package:fushi_engine/media/video/media_server_video_path.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_library_intake.dart';
import 'package:fushi_engine/media/video/video_cover_extractor.dart'
    show videoCoverFileName;
import 'package:fushi_engine/media/video/video_storage.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/media/collections/remote_series_overlay.dart';
import 'package:fushi_engine/sync/remote_collection_adoption_service.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/media_cover_service.dart';
import 'package:fushi/src/media/video/media_server/media_server_browser.dart';
import 'package:fushi/src/media/video/media_server/media_server_config.dart';
import 'package:fushi/src/media/video/media_server/media_server_metadata.dart';
import 'package:fushi/src/sync/remote_video_client.dart';
import 'package:fushi/src/utils/misc/dashboard_server_continue.dart'
    show mediaServerItemKey;
import 'package:fushi/src/utils/misc/error_log_service.dart';

export 'package:fushi/src/media/video/media_server/media_server_item_launch.dart';

/// 媒体服务器入库条目的重开规格（落 `VideoBooks.streamSpecJson`）。
@immutable
class MediaServerBookSpec {
  const MediaServerBookSpec({
    required this.serverId,
    required this.info,
    this.workId,
  });

  /// spec 的类型标记：与直链 spec / 在线视频源 spec 同列共存，互不误读。
  static const String kind = 'media-server';

  /// [MediaServerBrowser.serverId] / [MediaServerConfig.sourceId]（服务器 + 账号）。
  final String serverId;

  /// 条目快照（不含令牌：封面 URL 与断点在编码时剥掉，见 [encode]）。
  final RemoteVideoInfo info;

  /// 所属作品：集 = 剧 id，电影 = 自身 id。详情页按它判「这部作品在不在库」，
  /// 重开时按它挑同一部剧的连播成员。
  final String? workId;

  String get itemId => info.id;

  String encode() {
    // 封面 URL 可能带访问令牌（Jellyfin `api_key`），断点是入库那一刻的旧值：都不
    // 落库。重开时按服务器现取（见 [buildMediaServerLaunch]）。
    final Map<String, Object?> json = info.toJson()
      ..remove('coverUrl')
      ..remove('positionMs')
      ..remove('positionUpdatedAtMs');
    return jsonEncode(<String, Object?>{
      'kind': kind,
      'serverId': serverId,
      'workId': ?workId,
      'info': json,
    });
  }

  /// 解析失败（不是本种 spec / 旧数据 / 坏 JSON）返回 null，**绝不抛**。
  static MediaServerBookSpec? tryParse(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! Map<String, Object?> || decoded['kind'] != kind) {
        return null;
      }
      final String serverId = decoded['serverId']?.toString() ?? '';
      final Object? info = decoded['info'];
      if (serverId.isEmpty || info is! Map) return null;
      final RemoteVideoInfo parsed = RemoteVideoInfo.fromJson(
        info.cast<String, Object?>(),
      );
      if (parsed.id.isEmpty) return null;
      final String? workId = decoded['workId']?.toString();
      return MediaServerBookSpec(
        serverId: serverId,
        info: parsed,
        workId: workId == null || workId.isEmpty ? null : workId,
      );
    } on Object {
      return null;
    }
  }
}

/// 一部入库的媒体服务器作品：服务器 + 作品 id（剧 id / 电影自身 id）。
typedef MediaServerLibraryWork = ({String serverId, String workId});

/// [row] 若是媒体服务器入库行，返回它所属的作品；否则 null。纯函数，不读库。
MediaServerLibraryWork? mediaServerWorkOfRow(VideoBookRow row) {
  if (!isMediaServerVideoPath(rootRegistry.tryResolveNullable(row.videoPath))) {
    return null;
  }
  final MediaServerBookSpec? spec = MediaServerBookSpec.tryParse(
    row.streamSpecJson,
  );
  if (spec == null) return null;
  return (serverId: spec.serverId, workId: spec.workId ?? spec.itemId);
}

/// [row] 若是媒体服务器入库行，返回它那一集的条目键（[mediaServerItemKey]）；否则
/// null。首页「继续」区与侧栏首页速览据此让已入库的服务器条目让位给本地卡。
String? localMediaServerItemKeyOfVideo(VideoBookRow row) {
  if (!isMediaServerVideoPath(rootRegistry.tryResolveNullable(row.videoPath))) {
    return null;
  }
  final MediaServerBookSpec? spec = MediaServerBookSpec.tryParse(
    row.streamSpecJson,
  );
  return spec == null ? null : mediaServerItemKey(spec.serverId, spec.itemId);
}

/// 一部作品在媒体库里的状态：已入库的叶子 id（有 `media-server://` 行的）。
@immutable
class MediaServerWorkLibraryStatus {
  const MediaServerWorkLibraryStatus(this.online);

  final Set<String> online;

  bool get inLibrary => online.isNotEmpty;
}

/// 媒体服务器条目的入库 / 移出。
class MediaServerVideoLibrary {
  MediaServerVideoLibrary({
    required this.database,
    VideoBookRepository? repository,
  }) : repository = repository ?? VideoBookRepository(database);

  final FushiDatabase database;
  final VideoBookRepository repository;

  /// 本作品（[work] 是剧或电影）已入库的叶子。纯读库，不联网。
  Future<MediaServerWorkLibraryStatus> statusOf(
    MediaServerBrowser browser,
    MediaServerItem work,
  ) async {
    final MediaServerLibraryWork target = (
      serverId: browser.serverId,
      workId: work.id,
    );
    final Set<String> online = <String>{
      for (final VideoBookRow row in await VideoLibraryProjection.of(
        database,
      ).rows())
        if (mediaServerWorkOfRow(row) == target) row.bookUid,
    };
    return MediaServerWorkLibraryStatus(online);
  }

  /// 入库行增删的信号（任何入口：服务器详情页、库页菜单、后台新集探针）。走书库行
  /// 读缓存：只在 uid 集合变了时发——在库与否只随行的增删变，播放进度等列更新不触发。
  /// 只发订阅**之后**的变化（不重放当前快照）：订阅方订阅时自己读一次当前在库状态
  /// （[statusOf]）。读缓存加载失败由它自己记日志，不作为错误事件送达。
  Stream<void> get membershipChanges => VideoLibraryProjection.of(database)
      .changes()
      .where((VideoLibrarySnapshot snapshot) => snapshot.uidSetChanged)
      .map((VideoLibrarySnapshot _) {});

  /// 加入媒体库：电影一行；剧把**全部季**的集逐页取回各落一行，归进剧名合集。
  /// 已在库的集跳过（再点一次只补新集，不动已看 / 已下载的行）。返回新加的条数。
  /// 之后服务器上新出的集由后台库更新探针补（`video_library_update_probe.dart`）。
  /// 用户亲手点的：用户删过的剧名合集就此重建（BUG-5014）。
  Future<int> addToLibrary(
    MediaServerBrowser browser,
    MediaServerItem work,
  ) async => (await addMissing(browser, work, userIntent: true)).length;

  /// 按服务器**叶子** id（集 / 电影）把它们所属的作品加入媒体库（BUG-5459）。
  ///
  /// 合集详情页里「只在服务器上、本机没有行」的远端成员只带叶子 id（清单条目
  /// [RemoteVideoInfo] 不含剧 id），入库却以作品为单位（[addToLibrary]：整部剧
  /// 全部季的集、剧名合集、剧海报——与服务器详情页的「加入媒体库」同一条路径）。
  /// 所以逐个叶子回溯作品：集 → [MediaServerItem.seriesId] 那部剧，电影 / 没有剧的
  /// 叶子 → 自身。一部剧加完，它的其余集已有行，后面同剧的叶子直接跳过、不再联网
  /// ——同一部剧只问两次详情（叶子 + 剧）。返回新加的条数。
  Future<int> addWorksOfItems(
    MediaServerBrowser browser,
    Iterable<String> itemIds,
  ) async {
    int added = 0;
    final Set<String> seen = <String>{};
    for (final String itemId in itemIds) {
      if (!seen.add(itemId)) continue;
      if (await repository.getByBookUid(itemId) != null) continue;
      final MediaServerItem item = await browser.itemDetail(itemId);
      final String? seriesId = item.seriesId;
      final MediaServerItem work =
          item.type == MediaServerItemType.episode &&
              seriesId != null &&
              seriesId.isNotEmpty
          ? await browser.itemDetail(seriesId)
          : item;
      added += await addToLibrary(browser, work);
    }
    return added;
  }

  /// [addToLibrary] 的本体：返回这次新加的条目（探针据此投递新集提醒）。探针是
  /// 被动刷新，[userIntent] 保持 false——用户删掉的合集不被它复活。
  ///
  /// 登记成库的后台工作（BUG-5387 审查遗留）：入库要逐页联网取集、逐集写行、下海报，
  /// 后台新集探针也走这里——换库时关库等它停稳，它的 SQL 与服务器请求随关库中断。
  Future<List<RemoteVideoInfo>> addMissing(
    MediaServerBrowser browser,
    MediaServerItem work, {
    bool userIntent = false,
  }) => database.runBackgroundWork<List<RemoteVideoInfo>>(
    'mediaServer.addToLibrary',
    (DatabaseWorkToken _) =>
        _addMissingInWork(browser, work, userIntent: userIntent),
  );

  Future<List<RemoteVideoInfo>> _addMissingInWork(
    MediaServerBrowser browser,
    MediaServerItem work, {
    required bool userIntent,
  }) async {
    final List<MediaServerItem> leaves = await _playableLeavesOf(browser, work);
    final RemoteCollectionAdoptionService adoption =
        RemoteCollectionAdoptionService(database);
    final List<String> added = <String>[];
    final List<RemoteVideoInfo> addedInfos = <RemoteVideoInfo>[];
    final List<RemoteVideoInfo> infos = <RemoteVideoInfo>[];
    final List<MediaServerLeafRow> rows = <MediaServerLeafRow>[];
    for (final MediaServerItem leaf in leaves) {
      final RemoteVideoInfo info = browser.toRemoteVideoInfo(leaf);
      infos.add(info);
      rows.add((item: leaf, bookUid: info.id));
    }
    // 身份是服务器条目 id：已在库原样复用，缺的建（入库单一入口）。
    final List<VideoAdmissionOutcome> outcomes =
        await VideoLibraryIntake(
          database,
        ).admitRemoteReferences(<RemoteVideoReferenceAdmission>[
          for (final RemoteVideoInfo info in infos)
            RemoteVideoReferenceAdmission(
              path: mediaServerVideoPath(itemId: info.id, label: info.title),
              identity: VideoUidIdentity(info.id),
              prepare: videoRowDraft(
                VideoRowDraft(
                  title: info.title,
                  fields: VideoBooksCompanion(
                    streamSpecJson: Value<String?>(
                      MediaServerBookSpec(
                        serverId: browser.serverId,
                        info: info,
                        workId: work.id,
                      ).encode(),
                    ),
                  ),
                ),
              ),
            ),
        ], atomicity: VideoAdmissionAtomicity.allOrNothing);
    for (int i = 0; i < infos.length; i++) {
      if (!outcomes[i].admittedOrThrow.isNew) continue;
      added.add(infos[i].id);
      addedInfos.add(infos[i]);
    }
    // 已在库的集也重新收养一次：合集被用户删掉后重新加入能回到合集里；整部作品
    // 一起收养，整理记录只读一次（BUG-5518）。
    if (userIntent) {
      // 用户亲手「加入媒体库」：按剧物化并钉住成员（BUG-5601）——媒体服务器的剧名
      // 分组平时只是视频库里的临时叠加，这一下才成为用户的合集；钉住的成员随同步
      // 各端可见，存量清理据此保留它。
      await _materializeSeriesOf(infos);
    } else {
      await adoption.adoptVideos(infos, userIntent: false);
    }
    if (added.isNotEmpty) {
      await repository.recordVideoImportActivity(
        bookUid: added.first,
        title: work.name,
      );
      await _applyCovers(
        browser,
        work,
        added,
        collectionName: work.type == MediaServerItemType.series
            ? work.name
            : null,
      );
    }
    try {
      await importMediaServerProgress(database, rows);
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'MediaServerVideoLibrary.progress',
        error,
        stack,
      );
    }
    await MediaServerMetadataSync(
      database,
    ).sync(browser, work, rows, membership: mediaServerMembershipOf(infos));
    return addedInfos;
  }

  /// 库里全部「剧」类入库作品（服务器 + 剧 id），按入库行分组；电影没有新集可补，
  /// 不在其中。纯读库，后台库更新探针用。
  Future<List<({String serverId, String workId})>>
  seriesWorksInLibrary() async {
    final Set<({String serverId, String workId})> works =
        <({String serverId, String workId})>{};
    for (final VideoBookRow row in await VideoLibraryProjection.of(
      database,
    ).rows()) {
      if (!isMediaServerVideoPath(
        rootRegistry.tryResolveNullable(row.videoPath),
      )) {
        continue;
      }
      final MediaServerBookSpec? spec = MediaServerBookSpec.tryParse(
        row.streamSpecJson,
      );
      final String? workId = spec?.workId;
      if (spec == null || workId == null || workId == spec.itemId) continue;
      works.add((serverId: spec.serverId, workId: workId));
    }
    return works.toList(growable: false);
  }

  /// 用户「加入媒体库」：按剧把 [infos] 物化成真合集并钉住成员（BUG-5601）。
  Future<void> _materializeSeriesOf(List<RemoteVideoInfo> infos) async {
    final Map<String, List<RemoteSeriesEntry>> bySeries =
        <String, List<RemoteSeriesEntry>>{};
    for (final RemoteVideoInfo info in infos) {
      final RemoteCollectionMembership? m = info.collection;
      if (m == null) continue;
      (bySeries[remoteSeriesNaturalKey(m.collectionName, m.collectionType)] ??=
              <RemoteSeriesEntry>[])
          .add(
            RemoteSeriesEntry(
              entryKey: info.id,
              name: m.collectionName,
              collectionType: m.collectionType,
              sortIndex: m.sortIndex,
            ),
          );
    }
    for (final List<RemoteSeriesEntry> members in bySeries.values) {
      await materializeRemoteSeries(
        database,
        name: members.first.name,
        collectionType: members.first.collectionType,
        members: members,
      );
    }
  }

  /// 移出媒体库：删本作品的 `media-server://` 行。已下载到本机的集是普通本地视频，
  /// 不跟着移出。
  Future<int> removeFromLibrary(
    MediaServerBrowser browser,
    MediaServerItem work,
  ) => removeWorks(<MediaServerLibraryWork>{
    (serverId: browser.serverId, workId: work.id),
  });

  /// 按作品身份移出（库页菜单用：不联网、不需要服务器在线）。一次删掉这些作品的
  /// 全部 `media-server://` 行；被删空的剧名合集随之删除（见
  /// `FushiDatabase.deleteVideoBooks`）。返回删掉的行数。
  ///
  /// [afterDeleteBeforeReclaim] 透传给
  /// [VideoBookRepository.deleteVideoBooksAndReclaimAssets]：库页在这里让卡片先
  /// 卸载，再回收封面等 app 资产（与库页单删 / 批删同一顺序）。
  Future<int> removeWorks(
    Set<MediaServerLibraryWork> works, {
    Future<void> Function()? afterDeleteBeforeReclaim,
  }) async {
    if (works.isEmpty) return 0;
    final List<String> uids = <String>[];
    // 服务器 → 要回收资料图的条目（作品自身 + 各集）。
    final Map<String, Set<String>> imageItems = <String, Set<String>>{};
    for (final VideoBookRow row in await database.allVideoBooks()) {
      if (mediaServerWorkOfRow(row) case final MediaServerLibraryWork work
          when works.contains(work)) {
        uids.add(row.bookUid);
        (imageItems[work.serverId] ??= <String>{}).addAll(<String>[
          work.workId,
          ?MediaServerBookSpec.tryParse(row.streamSpecJson)?.itemId,
        ]);
      }
    }
    if (uids.isEmpty) return 0;
    final int deleted = await repository.deleteVideoBooksAndReclaimAssets(
      uids,
      afterDeleteBeforeReclaim: afterDeleteBeforeReclaim,
    );
    for (final MapEntry<String, Set<String>> entry in imageItems.entries) {
      await deleteMediaServerImageFiles(entry.key, entry.value);
    }
    return deleted;
  }

  /// 电影 = 自身；剧 = 整部剧的集（不带 SeasonId，按季集号升序，逐页取完）。
  Future<List<MediaServerItem>> _playableLeavesOf(
    MediaServerBrowser browser,
    MediaServerItem work,
  ) async {
    if (work.isPlayable) return <MediaServerItem>[work];
    final List<MediaServerItem> leaves = <MediaServerItem>[];
    int startIndex = 0;
    while (true) {
      final MediaServerPage page = await browser.listEpisodes(
        seriesId: work.id,
        startIndex: startIndex,
      );
      leaves.addAll(page.items.where((MediaServerItem e) => e.isPlayable));
      if (!page.hasMore || page.nextStartIndex <= startIndex) break;
      startIndex = page.nextStartIndex;
    }
    return leaves;
  }

  /// 作品海报**每部作品落一份**（[mediaServerWorkCoverFileName]），本作品各行的
  /// `coverPath` 都指向它；剧的合集还没有自有封面时再拷一份给合集。共用文件的回收
  /// 口径与在线视频源同款（删行只回收不再被引用的封面）。取不到 / 写不进封面不算
  /// 入库失败（库页退回占位），失败记错误日志。
  Future<void> _applyCovers(
    MediaServerBrowser browser,
    MediaServerItem work,
    List<String> bookUids, {
    String? collectionName,
  }) async {
    final String? coverUrl = browser.coverUrl(work);
    if (coverUrl == null || coverUrl.isEmpty || bookUids.isEmpty) return;
    try {
      final Directory covers = await VideoStorage.coversDir();
      final String workCover = p.join(
        covers.path,
        mediaServerWorkCoverFileName(browser.serverId, work.id),
      );
      if (await _pointAtWorkCover(bookUids, workCover, collectionName)) return;
      final Uint8List bytes = await browser.fetchRemoteCover(coverUrl);
      if (bytes.isEmpty) return;
      await _pointAtWorkCover(
        bookUids,
        workCover,
        collectionName,
        bytes: bytes,
      );
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'MediaServerVideoLibrary.cover',
        error,
        stack,
      );
    }
  }

  Future<bool> _pointAtWorkCover(
    List<String> bookUids,
    String workCover,
    String? collectionName, {
    Uint8List? bytes,
  }) async {
    final VideoScrapeOperationLease? lease =
        VideoScrapeOperationGate.tryEnterOperation();
    if (lease == null) throw VideoScrapeMaintenanceActiveError();
    try {
      return await VideoCoverMutationGate.runExclusive(() async {
        if (bytes != null) {
          await Directory(p.dirname(workCover)).create(recursive: true);
          await MediaCoverService.applyCoverBytes(
            bytes: bytes,
            destPath: workCover,
          );
        } else if (!await File(workCover).exists()) {
          return false;
        }
        for (final String uid in bookUids) {
          await repository.updateCover(uid, rootRegistry.toStored(workCover));
        }
        if (collectionName == null) return true;
        final MediaCollectionRow? collection = await database
            .getMediaCollectionByNaturalKey(collectionName, 'playlist');
        if (collection != null && collection.coverPath == null) {
          final Directory collectionCovers =
              await VideoStorage.collectionCoversDir();
          await collectionCovers.create(recursive: true);
          final String path = p.join(
            collectionCovers.path,
            videoCoverFileName('${collection.id}'),
          );
          await MediaCoverService.applyCoverFile(
            source: File(workCover),
            destPath: path,
          );
          await repository.updateMediaCollectionCoverPath(
            collection.id,
            rootRegistry.toStoredNullable(path),
          );
        }
        return true;
      });
    } finally {
      lease.release();
    }
  }
}

/// 一部媒体服务器作品的共用封面文件名：`media_server_<sha1(服务器\n作品 id)>.jpg`。
String mediaServerWorkCoverFileName(String serverId, String workId) =>
    'media_server_${sha1.convert(utf8.encode('$serverId\n$workId'))}.jpg';

/// 重开入库条目时那台服务器已不在设置的登录列表里（登出 / 换账号），或行上的规格
/// 读不出。播放页据此给明确提示。
class MediaServerLaunchUnavailable implements Exception {
  const MediaServerLaunchUnavailable(this.message);

  final String message;

  @override
  String toString() => 'MediaServerLaunchUnavailable($message)';
}

/// 从媒体库重开一个媒体服务器入库条目：按行里的服务器身份在 [loadConfigs] 里找到
/// 同一台服务器的配置现建客户端，合集里同一部剧的其它入库行作为连播成员。
///
/// 起播那一条先向服务器取一次详情（服务器端断点 / 带令牌的封面），失败就用规格里
/// 的快照照常起播。这一次的结果由客户端留给随后的取流 / 取字幕
/// （`LaunchItemDetailMemo`）：成功则同一份详情不再重取，失败则取流立刻抛同一个
/// 错——这里不判失败，也就不用分辨「连不上」和「条目不可播」。
///
/// 换线路（gap-remote-7）不在这里做：客户端的请求漏斗在传输失败时经
/// `MediaServerRouteFailover` 换到另一条可达线路、把这次详情请求重试一遍，客户端
/// 自己改走新线路（之后取的流地址带新 host），起播用的就是它。
/// [playlistCollectionId] 为空时只有这一条。
Future<
  ({
    RemoteVideoClient client,
    RemoteVideoInfo info,
    List<RemoteVideoInfo> members,
    int startIndex,
  })
>
buildMediaServerLaunch({
  required VideoBookRow row,
  required FushiDatabase database,
  required VideoBookRepository repository,
  required Future<List<MediaServerConfig>> Function() loadConfigs,
  int? playlistCollectionId,
}) async {
  final MediaServerBookSpec? spec = MediaServerBookSpec.tryParse(
    row.streamSpecJson,
  );
  if (spec == null) {
    throw const MediaServerLaunchUnavailable('missing media-server spec');
  }
  MediaServerConfig? config;
  for (final MediaServerConfig candidate in await loadConfigs()) {
    if (candidate.sourceId == spec.serverId) {
      config = candidate;
      break;
    }
  }
  if (config == null) {
    throw const MediaServerLaunchUnavailable('media server is not signed in');
  }
  final List<RemoteVideoInfo> members = <RemoteVideoInfo>[];
  if (playlistCollectionId != null && spec.workId != null) {
    final List<MediaCollectionItemRow> items = await database
        .getCollectionItems(playlistCollectionId);
    items.sort(
      (MediaCollectionItemRow a, MediaCollectionItemRow b) =>
          a.sortIndex != b.sortIndex
          ? a.sortIndex.compareTo(b.sortIndex)
          // 缺集号的几集同槽（[mediaServerEpisodeSortIndex]）：按条目身份平局，
          // 与 getCollectionItems / 库页 / 继续观看同口径。List.sort 不稳定，
          // 没有这一段时同槽的集超过 32 条就会被打乱。
          : a.entryKey.compareTo(b.entryKey),
    );
    for (final MediaCollectionItemRow item in items) {
      if (item.mediaType != MediaKind.video.dbValue) continue;
      final VideoBookRow? member = item.entryKey == row.bookUid
          ? row
          : await repository.getByBookUid(item.entryKey);
      if (member == null ||
          !isMediaServerVideoPath(
            rootRegistry.tryResolveNullable(member.videoPath),
          )) {
        continue;
      }
      final MediaServerBookSpec? memberSpec = MediaServerBookSpec.tryParse(
        member.streamSpecJson,
      );
      if (memberSpec == null ||
          memberSpec.serverId != spec.serverId ||
          memberSpec.workId != spec.workId) {
        continue;
      }
      members.add(memberSpec.info);
    }
  }
  if (!members.any((RemoteVideoInfo m) => m.id == spec.itemId)) {
    members
      ..clear()
      ..add(spec.info);
  }
  final MediaServerBrowser browser = config.buildBrowser();
  int startIndex = members.indexWhere(
    (RemoteVideoInfo m) => m.id == spec.itemId,
  );
  if (startIndex < 0) startIndex = 0;
  Future<void> fetchLaunchDetail(MediaServerBrowser from) async {
    final MediaServerItem detail = await from.itemDetail(
      spec.itemId,
      forLaunch: true,
    );
    if (detail.isPlayable) {
      members[startIndex] = from.toRemoteVideoInfo(detail);
    }
  }

  try {
    await fetchLaunchDetail(browser);
  } on Object catch (error) {
    debugPrint('[media-server-library] detail ${spec.itemId} failed: $error');
  }
  return (
    client: browser.playbackClient,
    info: members[startIndex],
    members: List<RemoteVideoInfo>.unmodifiable(members),
    startIndex: startIndex,
  );
}

/// The media tracking identity of library row [row] added from a media
/// server, asked from that server (the row itself keeps no ids): what a hand
/// "watched" mark reports, like playing it to the end does. Null when [row]
/// is not such a row, its server is not signed in on this device, or the
/// server has no tracking identity for it (not an episode or a movie, or a
/// server type without one).
Future<RemoteAnimeEpisode?> mediaServerTrackingEpisodeOf({
  required VideoBookRow row,
  required Future<List<MediaServerConfig>> Function() loadConfigs,
}) async {
  if (!isMediaServerVideoPath(rootRegistry.tryResolveNullable(row.videoPath))) {
    return null;
  }
  final MediaServerBookSpec? spec = MediaServerBookSpec.tryParse(
    row.streamSpecJson,
  );
  if (spec == null) return null;
  for (final MediaServerConfig config in await loadConfigs()) {
    if (config.sourceId != spec.serverId) continue;
    final RemoteVideoClient client = config.buildBrowser().playbackClient;
    if (client is! RemoteVideoTrackingEpisodeFetch) return null;
    return (client as RemoteVideoTrackingEpisodeFetch)
        .remoteVideoTrackingEpisode(spec.itemId);
  }
  return null;
}
