import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_sheet_header.dart';
import 'package:fushi/src/utils/own_route_exit.dart';
import 'package:fushi/src/media/drag_drop/drop_classification.dart';
import 'package:fushi/src/media/drag_drop/fushi_file_drop_target.dart';
import 'package:fushi/src/media/drag_drop/import_dialog_drop.dart';
import 'package:fushi/src/media/import/import_dialog_blocks.dart';
import 'package:fushi/src/media/import/import_dialog_frame.dart';
import 'package:fushi/src/media/import/import_surface_spec.dart';
import 'package:fushi/src/media/import/import_flow_mixin.dart';
import 'package:fushi/src/media/import/real_path_directory_picker.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi_engine/media/video/video_sidecar.dart'
    show findSidecarSubtitle;
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi_engine/media/video/m3u8_playlist.dart';
import 'package:fushi_engine/media/video/video_local_files.dart'
    show adoptPickedVideoCopy;
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/media/video/scraper/cover_meta_store.dart';
import 'package:fushi/src/media/video/url_stream_video.dart';
import 'package:fushi/src/media/video/video_playback_remote.dart'
    show videoPlaybackRemotes;
import 'package:fushi/src/media/video/video_subtitle_attach.dart';
import 'package:fushi/src/media/video/web_video_bridge.dart'
    show shouldOpenInWebVideoPlayer;
import 'package:fushi_engine/media/video/youtube_source_resolver.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';
import 'package:fushi_engine/stats/stat_facts.dart' show StatFactsService;
import 'package:fushi_engine/media/video/video_library_intake.dart';
import 'package:fushi_engine/media/video/video_storage.dart';
import 'package:fushi_engine/sync/ttu_filename.dart';
import 'package:fushi/src/media/media_cover_service.dart';
import 'package:fushi_engine/media/video/video_cover_extractor.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:path/path.dart' as p;
import 'package:fushi_engine/media/video/video_library_import.dart';
export 'package:fushi_engine/media/video/video_library_import.dart'
    show
        playlistBookUid,
        singleVideoBookUid,
        uniqueVideoBookUid,
        parseSubtitleCues;
// TODO-817 M1c → 审计 §1-A: videoCoverFileName / extractVideoCover 已下沉到
// media/video/video_cover_extractor.dart（视频封面抽取的归宿，使扫描器无需
// import UI 层）；从这里 re-export 让既有调用点（home_video_page /
// source_library_scanner / playlist_book_uid_test）零改动。
export 'package:fushi_engine/media/video/video_cover_extractor.dart'
    show videoCoverFileName, extractVideoCover, extractPlaylistCover;

/// 自动封面导入的统一锁顺序：operation lease -> 封面 mutation gate。
///
/// maintenance 已经开始时仍允许导入媒体行，但 [action] 必须按
/// `allowAutoCover == false` 跳过一切自动封面文件写入。这样 UID 确认、来源准入、
/// 文件发布、DB 指针和 provenance 提交在正常路径上共享同一个临界区。
Future<T> _runVideoImportCoverMutation<T>(
  Future<T> Function(bool allowAutoCover) action,
) async {
  final VideoScrapeOperationLease? lease =
      VideoScrapeOperationGate.tryEnterOperation();
  if (lease == null) return action(false);
  try {
    return await VideoCoverMutationGate.runExclusive<T>(() => action(true));
  } finally {
    lease.release();
  }
}

Future<CoverMetaStore?> _admitAutoFrameCoverWrite({
  required bool allowAutoCover,
  required String bookUid,
}) async {
  if (!allowAutoCover) return null;
  try {
    final CoverMetaStore store = CoverMetaStore(await VideoStorage.coversDir());
    return await store.allowsAutoFrameWrite(bookUid) ? store : null;
  } on Object catch (error) {
    // 元数据不可读时 fail closed：媒体仍可导入，但不得发布未受 provenance
    // 保护的自动封面。
    debugPrint('[video-import] cover provenance admission failed: $error');
    return null;
  }
}

Future<void> _commitAutoFrameCoverWrite({
  required CoverMetaStore? store,
  required String bookUid,
  required String? coverPath,
}) async {
  if (store == null || coverPath == null) return;
  try {
    final bool committed = await store.markAutoFrameAfterWrite(bookUid);
    if (!committed) {
      debugPrint(
        '[video-import] cover provenance changed during automatic write: '
        '$bookUid',
      );
    }
  } on Object catch (error) {
    debugPrint('[video-import] cover provenance commit failed: $error');
  }
}

/// 用用户挑选的图片 [pickedPath] 覆盖 [bookUid] 的封面：拷到持久化
/// `video_covers/<uid>.jpg` → **驱逐旧解码缓存** → 落库 `coverPath`，返回目标路径。
///
/// 书架/视频库长按菜单「设置封面」共用此入口（消除两处手抄），统一封面服务
/// `MediaCoverService.applyVideoCoverManual` 薄路由到这里。封面写到与导入
/// 时自动截图同一路径（同一 [videoCoverFileName]），所以 DB 里的 `coverPath`
/// 字符串不变；而 [FileImage] 按 `(path, scale)` 而非内容/mtime 缓存解码，覆盖
/// 同名文件后必须驱逐旧条目，否则 UI 重建时命中旧解码、用户重设封面后看到的
/// 还是旧图。写盘与双键驱逐（裸 FileImage 键 + ResizeImage 键）由统一收口
/// [MediaCoverService.applyCoverFile] 结构性保证。
///
/// [coversDirectory] 是测试接缝：默认经唯一入口 [AppPaths] 派生
/// `<documents>/video_covers`（TODO-935 E0），测试传临时目录即可断言真实落盘。
Future<String> setVideoCoverFromPickedFile({
  required VideoBookRepository repo,
  required String bookUid,
  required String pickedPath,
  Directory? coversDirectory,
}) async {
  final Directory coverDir =
      coversDirectory ?? await AppPaths.videoCoversDirectory();
  await coverDir.create(recursive: true);
  final String dest = p.join(coverDir.path, videoCoverFileName(bookUid));
  await MediaCoverService.applyCoverFile(
    source: File(pickedPath),
    destPath: dest,
  );
  await repo.updateCover(bookUid, rootRegistry.toStored(dest));
  return dest;
}

/// 复用已有条目时把这次填的字幕 / 请求头并进那一行的流规格：[before] 是并之前的落库
/// 字符串，[after] 是并之后的（撤销按它判断那一行之后有没有被别处改过）。
typedef StreamVideoSpecUpdate = ({String? before, String? after});

/// 「从 URL 导入」一次的结果：[created] 为 false 表示同一视频已在库、复用了已有条目（[title] 是
/// 那一行现有的标题）；复用时这次填了字幕 / 请求头且与原值不同，[specUpdate] 记下并进原行
/// 的前后值，否则为 null。
typedef StreamVideoUrlImport = ({
  String bookUid,
  String title,
  bool created,
  StreamVideoSpecUpdate? specUpdate,
});

/// 「从 URL 导入视频」的门面（导入对话框粘贴 URL 与控制通道 / AI 的
/// `POST /api/admin/url-import` 调同一个方法，不依赖 BuildContext）。
///
/// TODO-1157：把粘贴的流媒体 URL 当作一种视频源**导入**（像本地视频一样落 VideoBooks、
/// 进书架、可重复打开），而不再「即播不入库」。videoPath 存原始 URL（YouTube=watch URL、
/// 直链/HLS=直链），外挂字幕 URL + 防盗链 header 存进 [VideoBooks.streamSpecJson]；
/// 重开时由 [buildStreamVideoLaunch] 据此重建流客户端（YouTube 重解析）。身份就是
/// [streamVideoBookUid]（入库单一入口的 [VideoUidIdentity]，与网页视频站播起一集、浏览器
/// 「用 Fushi 播放」、YouTube 播放列表的选集同一身份；YouTube 的各种地址写法收敛到同一个
/// videoId）：同一视频再导入复用已有条目、不再建重复行。复用时标题不动；这次填了的
/// 字幕 / 请求头并进那一行的流规格（没填的保留原值），不悄悄丢掉用户这次的输入。不下载
/// 任何视频字节（不是下载中心的能力）。
class StreamVideoUrlImporter {
  StreamVideoUrlImporter(this.repo);

  final VideoBookRepository repo;

  /// 导入 [url]（须是 [isPlayableStreamUrl]），返回条目的 bookUid 与标题（同一视频已在库
  /// 时是已有条目，`created == false`，这次填了的字幕 / 请求头并进那一行）。
  /// [subtitleUrl] 不是 http(s) 时忽略；[referer] / [userAgent] 空串视为未填。原行的流
  /// 规格不是 JSON 对象、并不进去时抛 [FormatException]（调用方提示），不悄悄丢掉。
  Future<StreamVideoUrlImport> importUrl(
    String url, {
    String? subtitleUrl,
    String? referer,
    String? userAgent,
    void Function(Map<String, Object?> receipt)? onCreated,
  }) async {
    if (!isPlayableStreamUrl(url)) {
      throw ArgumentError.value(url, 'url', 'not an http(s) stream url');
    }
    late String bookUid;
    late String title;
    late bool created;
    StreamVideoSpecUpdate? specUpdate;
    await _runVideoImportCoverMutation((bool allowAutoCover) async {
      final String subtitleUrlRaw = (subtitleUrl ?? '').trim();
      final String? subtitle = isPlayableStreamUrl(subtitleUrlRaw)
          ? subtitleUrlRaw
          : null;
      final String refererValue = (referer ?? '').trim();
      final String userAgentValue = (userAgent ?? '').trim();
      final StreamVideoSpec spec = StreamVideoSpec(
        subtitleUrl: subtitle,
        subtitleFileName: subtitle == null
            ? null
            : _subtitleFileNameForUrl(subtitle),
        referer: refererValue.isEmpty ? null : refererValue,
        userAgent: userAgentValue.isEmpty ? null : userAgentValue,
      );
      // TODO-1281：YouTube 导入时用 watch URL 派生的标题恒是字面 "watch"（query 里的
      // ?v= 才是视频标识），且流媒体无本地文件可 ffmpeg 抽封面 → 名字错 + 无封面。故对
      // YouTube URL 轻量抓一次元数据（真实标题 + 缩略图 URL），落库真名 + 下载封面。
      // best-effort：抓取失败退回 URL 派生标题 + 无封面，导入不中止（见
      // [resolveYoutubeMetadata]）。直链/HLS 无此问题，保持原逻辑。
      title = _streamTitleForUrl(url);
      CoverMetaStore? coverMetaStore;
      String? coverPath;
      // 身份就是 streamVideoBookUid：同一视频已在库就复用那一行（身份与落库交给入库
      // 单一入口）。
      final VideoAdmitted admitted =
          (await VideoLibraryIntake(repo.database).admitRemoteReferences(
            <RemoteVideoReferenceAdmission>[
              RemoteVideoReferenceAdmission(
                path: url,
                identity: VideoUidIdentity(streamVideoBookUid(url)),
                prepare: (String uid, VideoBookRow? existing) async {
                  coverMetaStore = await _admitAutoFrameCoverWrite(
                    allowAutoCover: allowAutoCover,
                    bookUid: uid,
                  );
                  switch (streamImportCoverStrategy(url)) {
                    case StreamImportCoverStrategy.youtubeThumbnail:
                      coverPath = await _resolveYoutubeImportCover(
                        url,
                        uid,
                        (String resolved) => title = resolved,
                        downloadCover: coverMetaStore != null,
                      );
                    case StreamImportCoverStrategy.noAutomaticCover:
                      // BUG-1975：已知网页视频站的 URL 是 HTML 播放页，不是 ffmpeg 可解复用
                      // 的媒体输入。网页播放器仍照常导入/打开，封面用占位图。
                      coverPath = null;
                    case StreamImportCoverStrategy.ffmpegFrame:
                      // TODO-1304：直链/HLS 也出封面。videoPath 是可 seek 的流 URL → ffmpeg
                      // 抽一帧（桌面 CLI / 移动端 ffmpeg-kit，均支持 http 输入）。抽不到
                      // （无 ffmpeg / 流不可 seek）→ null，书架占位（不中止）。
                      if (coverMetaStore != null) {
                        coverPath = await extractVideoCover(
                          videoPath: url,
                          bookUid: uid,
                        );
                      }
                  }
                  return VideoRowDraft(
                    title: title,
                    fields: VideoBooksCompanion(
                      streamSpecJson: Value<String?>(spec.toStorageJson()),
                      coverPath: Value<StoredPath?>(
                        rootRegistry.toStoredNullable(coverPath),
                      ),
                    ),
                  );
                },
              ),
            ],
            atomicity: VideoAdmissionAtomicity.allOrNothing,
            // 只有准入在写事务里确认确实由本次新增，才签发撤销凭据。
            // 若另一个写手抢先创建，准入结果是 reused，不会获得凭据。
            alongside: onCreated == null
                ? null
                : (List<VideoAdmissionOutcome> outcomes) async {
                    final VideoAdmitted item = outcomes.single.admittedOrThrow;
                    if (!item.isNew) return;
                    final VideoBookRow? row = await repo.getByBookUid(
                      item.bookUid,
                    );
                    if (row == null) return;
                    onCreated(await videoCreationReceipt(repo.database, row));
                  },
          )).single.admittedOrThrow;
      bookUid = admitted.bookUid;
      created = admitted.isNew;
      if (!created) {
        // 复用：prepare 没跑，这次填的字幕 / 请求头并进原行（列级改，不是入库）。
        final ({String title, StreamVideoSpecUpdate? specUpdate}) reused =
            await _mergeIntoReused(bookUid, spec);
        title = reused.title;
        specUpdate = reused.specUpdate;
      }
      await _commitAutoFrameCoverWrite(
        store: coverMetaStore,
        bookUid: bookUid,
        coverPath: coverPath,
      );
    });
    // v49：用户明示导入流媒体成功 → 记一条 added 活动事件（title=解析出的流标题）。复用
    // 已有条目不是新入库，不记。
    if (created) {
      await repo.recordVideoImportActivity(bookUid: bookUid, title: title);
    }
    return (
      bookUid: bookUid,
      title: title,
      created: created,
      specUpdate: specUpdate,
    );
  }

  /// 复用已有条目：把 [overrides] 里填了的字段并进那一行的流规格（读、并、写在一个
  /// 事务里），返回那一行的标题与并进的前后值（没变化为 null）。
  Future<({String title, StreamVideoSpecUpdate? specUpdate})> _mergeIntoReused(
    String bookUid,
    StreamVideoSpec overrides,
  ) => repo.database.transaction(() async {
    final VideoBookRow? row = await repo.getByBookUid(bookUid);
    if (row == null) {
      throw StateError('reused stream video row vanished: $bookUid');
    }
    final String? before = row.streamSpecJson;
    final String? after = mergeStreamSpecStorageJson(before, overrides);
    if (after == before) return (title: row.title, specUpdate: null);
    await repo.updateStreamSpec(bookUid, after);
    return (title: row.title, specUpdate: (before: before, after: after));
  });

  /// 由实际新建行的事务签发。URL 与本地导入共用同一版本和播放状态判据。
  static Future<Map<String, Object?>> videoCreationReceipt(
    FushiDatabase db,
    VideoBookRow row,
  ) async {
    final VideoScrapeJournalCursor cursor = await db
        .videoScrapePresentationJournalCursor();
    return <String, Object?>{
      'epoch': cursor.epoch,
      'seq': cursor.seq,
      'digest': _creationDigest(row, cursor),
    };
  }

  /// 只在账本里保存摘要，绑定入库行的全部列和当时的日志游标，不泄露请求头。
  static String _creationDigest(
    VideoBookRow row,
    VideoScrapeJournalCursor cursor,
  ) {
    final String encoded = jsonEncode(
      <Object?>[cursor.epoch, cursor.seq, row.toJson()],
      toEncodable: (Object? value) => switch (value) {
        StoredPath path => path.encode(),
        StoredSubtitleSource source => source.encode(),
        _ => throw ArgumentError('无法校验 URL 视频行'),
      },
    );
    return sha256.convert(utf8.encode(encoded)).toString();
  }

  /// URL 新建撤销仅限本次新增、未播放、未改动的单条库记录。
  /// 与导入一样先拿维护和封面门再入事务。日志缺失或被裁剪时不猜测身份。
  /// 不调通用删除路由，不扩展关联文件，不做磁盘删除、整库压缩或跨端删除。
  Future<bool> revertCreationIfCurrent(String uid, Object? receipt) =>
      withVideoCreationLock(
        repo.database,
        <String>[uid],
        () => repo.database.transaction(
          () => revertVideoCreationInTransaction(uid, receipt, local: false),
        ),
      );

  /// 先等最后一拍进度，再依次取得维护和封面锁。批量撤销只拿一次锁，在内部开主库事务。
  static Future<bool> withVideoCreationLock(
    FushiDatabase db,
    Iterable<String> uids,
    Future<bool> Function() body,
  ) async {
    if (uids.isEmpty) return body();
    final VideoProgressStore progress = VideoProgressStore.of(db);
    for (final String uid in uids) {
      await progress.flush(VideoProgressKey(uid));
    }
    final VideoScrapeOperationLease? lease =
        VideoScrapeOperationGate.tryEnterOperation();
    if (lease == null) return false;
    try {
      return await VideoCoverMutationGate.runExclusive(body);
    } finally {
      lease.release();
    }
  }

  /// 仅在 [withVideoCreationLock] 下的主库事务中执行；检查和单行删除不可拆开。
  Future<bool> revertVideoCreationInTransaction(
    String uid,
    Object? receipt, {
    required bool local,
    int? sourceId,
  }) async {
    final FushiDatabase db = repo.database;
    final VideoProgressStore progress = VideoProgressStore.of(db);
    if (receipt is! Map ||
        receipt['epoch'] is! int ||
        receipt['seq'] is! int ||
        receipt['digest'] is! String) {
      return false;
    }
    final VideoScrapeJournalCursor cursor = VideoScrapeJournalCursor(
      epoch: receipt['epoch'] as int,
      seq: receipt['seq'] as int,
    );
    final VideoBookRow? row = await repo.getByBookUid(uid);
    final String? url = row?.videoPath?.encode();
    if (row == null ||
        url == null ||
        (local
            ? isPlayableStreamUrl(url)
            : !isPlayableStreamUrl(url) || streamVideoBookUid(url) != uid) ||
        row.localAddedAt == null ||
        row.playlistJson != null ||
        row.sourceId != sourceId ||
        row.completedAt != null ||
        row.lastPlayedAt != null ||
        row.lastPositionMs != 0 ||
        _creationDigest(row, cursor) != receipt['digest']) {
      return false;
    }
    final VideoBookRowChanges? changes = await db.readVideoBookRowChanges(
      cursor,
    );
    if (changes == null ||
        cursor.seq > changes.cursor.seq ||
        changes.bookUids.contains(uid)) {
      return false;
    }
    // 刮削资料、图组、季集绑定也属于用户此后可能补充的内容。
    final VideoScrapePresentationDelta? metadata = await db
        .readVideoScrapePresentationDelta(cursor);
    if (metadata == null ||
        metadata.bookUids.contains(uid) ||
        await db.getVideoEpisodeBindingOverride(uid) != null ||
        (await db.getVideoCollectionSectionOverrides(<String>[
          uid,
        ])).isNotEmpty ||
        (await db.getTagsForVideoBook(uid)).isNotEmpty ||
        (await (db.select(db.mediaCollectionItems)
                  ..where((t) => t.entryKey.equals(uid))
                  ..limit(1))
                .get())
            .isNotEmpty ||
        (await (db.select(db.collectionRelations)
                  ..where((t) => t.bookUid.equals(uid))
                  ..limit(1))
                .get())
            .isNotEmpty ||
        (await (db.select(db.collectionRelations)
                  ..where((t) => t.targetBookUid.equals(uid))
                  ..limit(1))
                .get())
            .isNotEmpty ||
        (await (db.select(db.videoPlaybackSettings)
                  ..where((t) => t.videoUid.equals(uid))
                  ..limit(1))
                .get())
            .isNotEmpty ||
        // 新建视频的触发器会补一行全零进度；只有实际进度或写入戳
        // 才算发生过播放 / 用户操作，同 uid 遗留的远端进度也要保留。
        (await progress.readMany(<String>[uid])).values.any(
          (VideoProgress p) =>
              p.positionMs != 0 ||
              p.positionAt != 0 ||
              p.playedAt != null ||
              p.durationMs != null ||
              p.completedAt != null ||
              p.completedStampAt != 0,
        ) ||
        await StatFactsService.of(db).hasRecordedVideoWatch(uid) ||
        videoPlaybackRemotes.current.value?.snapshot()?.bookUid == uid) {
      return false;
    }
    // 只撤销这一行。使用稳定主键，无资产回收或用户磁盘操作。
    final int removed = await (db.delete(
      db.videoBooks,
    )..where((t) => t.bookUid.equals(uid))).go();
    return removed == 1;
  }

  /// 撤销复用时并进的流规格：那一行还在、流规格仍是 [update] 的 `after` 时还原成
  /// `before`，返回 true；行已删或之后被别处改过返回 false（撤销记 superseded，不覆盖
  /// 后来的改动）。
  Future<bool> revertSpecUpdate(String bookUid, StreamVideoSpecUpdate update) =>
      repo.database.transaction(() async {
        final VideoBookRow? row = await repo.getByBookUid(bookUid);
        if (row == null || row.streamSpecJson != update.after) return false;
        await repo.updateStreamSpec(bookUid, update.before);
        return true;
      });

  /// TODO-1304：YouTube 导入封面 + 真实标题（best-effort，绝不阻断导入）。
  ///
  /// watch URL 派生的标题恒是字面 "watch"（`?v=` 才是标识）、且流媒体无本地文件可 ffmpeg
  /// 抽帧 → 用 [resolveYoutubeMetadata] 轻量抓一次真实标题（经 [onTitle] 回传）+ 缩略图
  /// URL，再 [downloadVideoCoverToPath] 落封面。缩略图下载失败（[downloadVideoCoverToPath]
  /// 返回 null）旧代码**完全静默**——无从区分「网络失败」与「没实现/URL 拼错」；这里**重试
  /// 一次并记日志**留证。metadata 抓取抛异常（超时/网络）→ 记日志、退回 URL 派生标题 +
  /// 无封面（导入仍成功）。
  Future<String?> _resolveYoutubeImportCover(
    String url,
    String bookUid,
    void Function(String title) onTitle, {
    required bool downloadCover,
  }) async {
    try {
      final YoutubeMetadata meta = await resolveYoutubeMetadata(url);
      if (meta.title.trim().isNotEmpty) onTitle(meta.title.trim());
      // maintenance 或受保护 provenance 下仍保留真实标题解析，但绝不派生/写入
      // 自动封面路径。正常下载路径由调用方的 operation -> mutation 临界区覆盖。
      if (!downloadCover) return null;
      final Directory coverDir = await AppPaths.videoCoversDirectory();
      final String outputPath = p.join(
        coverDir.path,
        videoCoverFileName(bookUid),
      );
      String? cover = await downloadVideoCoverToPath(
        coverUrl: meta.thumbnailUrl,
        outputPath: outputPath,
      );
      if (cover == null) {
        // 一次重试：区分瞬时网络失败（重试常成功）与持续失败（记日志留证）。
        debugPrint('[fushi][youtube] 缩略图下载失败，重试一次：${meta.thumbnailUrl}');
        cover = await downloadVideoCoverToPath(
          coverUrl: meta.thumbnailUrl,
          outputPath: outputPath,
        );
        if (cover == null) {
          debugPrint(
            '[fushi][youtube] 缩略图重试仍失败（网络/URL 问题），书架用占位：'
            '${meta.thumbnailUrl}',
          );
        }
      }
      return cover;
    } catch (e) {
      debugPrint('[fushi][youtube] import metadata resolve failed: $e');
      return null;
    }
  }

  /// 从字幕 URL 末段取文件名（保留扩展名给字幕格式路由）；取不到回退 `subtitle`。
  String _subtitleFileNameForUrl(String url) {
    final Uri? uri = Uri.tryParse(url);
    final String last = (uri != null && uri.pathSegments.isNotEmpty)
        ? uri.pathSegments.last
        : '';
    return last.isEmpty ? 'subtitle' : last;
  }

  /// 流标题：取 URL 末段文件名（无扩展名）；取不到回退 host；再不行回退原 URL。
  String _streamTitleForUrl(String url) {
    final Uri? uri = Uri.tryParse(url);
    if (uri == null) return url;
    if (uri.pathSegments.isNotEmpty && uri.pathSegments.last.isNotEmpty) {
      return p.basenameWithoutExtension(uri.pathSegments.last);
    }
    return uri.host.isNotEmpty ? uri.host : url;
  }
}

/// 导入按钮可用性的纯判定（抽出便于单测）。
///
/// Phase 0 放宽：只要求**选了视频**且非 busy 即可导入；外挂字幕可选——
/// 不选字幕时靠 libmpv 自动渲染视频内嵌默认字幕轨。
bool videoImportCanImport({
  required String? videoPath,
  required String? subtitlePath,
  required bool busy,
  String? streamUrl,
}) {
  if (busy) return false;
  // TODO-1157：粘贴了可播流 URL 即可导入（把流媒体当视频源之一，像本地视频一样入库）。
  if (streamUrl != null && isPlayableStreamUrl(streamUrl)) return true;
  if (videoPath == null) return false;
  // subtitlePath 可为 null：未选外挂字幕时用内嵌字幕轨。
  return true;
}

/// 视频导入对话框：选一个视频文件 + **可选**外挂字幕文件（srt/vtt/ass/ssa）。
///
/// - 选了字幕：解析为 cue 后写入 VideoBooks 与 audioCues 表（cue 级高亮/句导航
///   可用）。
/// - 未选字幕：仅写 VideoBooks（标记内嵌默认轨），cue 为空，字幕靠 libmpv 画面
///   渲染——cue 级功能（overlay 高亮/句导航）无数据，是 Phase 0 已知降级。
///
/// 身份：bookUid 由文件名经 [sanitizeTtuFilename] 派生（[playlistBookUid] /
/// [singleVideoBookUid]），跨设备/换目录稳定；同名碰撞导入时 [uniqueVideoBookUid]
/// 静默加后缀去重（对齐书的 name-PK 哲学）。
class VideoImportDialog extends StatefulWidget {
  const VideoImportDialog({
    required this.repo,
    this.initialVideo,
    this.initialSubtitlePath,
    this.initialPlaylistPath,
    this.initialStreamUrl,
    super.key,
  });

  final VideoBookRepository repo;

  /// 预填的视频（拖入 / 别的入口交来的文件），连同它的出处：选择器临时副本
  /// （[PickedFilePath.isRealPath] 为 false）落库前要收进持久目录，不能原样落库。
  final PickedFilePath? initialVideo;
  final String? initialSubtitlePath;

  /// 拖入 m3u8/m3u 播放列表时预填的路径。非空时对话框打开后自动走
  /// [_importPlaylistFromPath] 解析并导入（一次性，无需用户再点确认），与手动
  /// 点「播放列表」按钮的语义一致——播放列表无可附加的整本字幕/视频可调。
  final String? initialPlaylistPath;

  /// 拖入网络流 URL（浏览器地址栏/链接拖进来）时预填的 URL。非空且可播时对话框打开后
  /// 自动走 [_importStreamUrl] 导入（一次性、无需再点确认），与拖 m3u8 自动导入语义一致
  /// （TODO-1306）；非可播 URL 只预填到 URL 输入框、不自动导入。
  final String? initialStreamUrl;

  @override
  State<VideoImportDialog> createState() => _VideoImportDialogState();
}

class _VideoImportDialogState extends State<VideoImportDialog>
    with
        ImportFlowMixin<VideoImportDialog>,
        StateResourceScope<VideoImportDialog> {
  String? _videoPath;

  /// [_videoPath] 是不是用户原始位置的真实路径（出处跟着路径走：选择器 / 预填的
  /// [VideoImportDialog.initialVideo] 交来什么就是什么）。false = 选择器临时副本，落库前
  /// 必须经 [adoptPickedVideoCopy] 挪进持久目录。
  bool _videoPathIsRealPath = true;
  String? _subtitlePath;
  final TextEditingController _streamUrlController = TextEditingController();
  final TextEditingController _streamSubtitleUrlController =
      TextEditingController();
  final TextEditingController _streamRefererController =
      TextEditingController();
  final TextEditingController _streamUserAgentController =
      TextEditingController();
  bool _streamAdvancedExpanded = false;

  @override
  void initState() {
    super.initState();
    _videoPath = widget.initialVideo?.path;
    _videoPathIsRealPath = widget.initialVideo?.isRealPath ?? true;
    _subtitlePath = widget.initialSubtitlePath;
    // 拖入 m3u8：路径已知，跳过 FilePicker，开窗后直接解析导入（首帧后执行，
    // 避免在 initState 内同步 setState）。
    final String? dropped = widget.initialPlaylistPath;
    if (dropped != null) {
      schedulePostFrame((_) {
        if (mounted) _importPlaylistFromPath(dropped);
      });
    }
    // 拖入网络流 URL（TODO-1306）：预填 URL 输入框；可播则开窗后自动导入（首帧后执行，
    // 与拖 m3u8 一致），非可播只预填不导入（isPlayableStreamUrl 兜底非法 scheme）。
    final String? droppedUrl = widget.initialStreamUrl;
    if (droppedUrl != null) {
      _streamUrlController.text = droppedUrl;
      if (isPlayableStreamUrl(droppedUrl)) {
        schedulePostFrame((_) {
          if (mounted) _importStreamUrl(droppedUrl.trim());
        });
      }
    }
  }

  @override
  void dispose() {
    _streamUrlController.dispose();
    _streamSubtitleUrlController.dispose();
    _streamRefererController.dispose();
    _streamUserAgentController.dispose();
    super.dispose();
  }

  bool get _canImport => videoImportCanImport(
    videoPath: _videoPath,
    subtitlePath: _subtitlePath,
    streamUrl: _streamUrlController.text,
    busy: importing,
  );

  Future<void> _pickVideo() async {
    // 安卓：走真实路径浏览器拿绝对路径（不复制到 cache，清缓存不失效）；
    // 桌面/iOS 及安卓无全文件访问时回退 file_picker（board 1112）。
    // 视频不限扩展名（allowedExtensions:null），避免维护第二份视频扩展名清单。
    final AppModel appModel = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appProvider);
    // 必须带出处：iOS / 安卓降级给的是会被清掉的临时副本（反馈 HfXM-ECaE8），
    // 导入时要挪进持久目录，不能把副本路径原样落库。
    final PickedFilePath? picked;
    try {
      picked = await pickRealFilePathDetailed(
        context: context,
        appModel: appModel,
      );
    } on PickedFileWithoutPathException {
      // 与改动前 pickRealFilePath 的契约一致：平台没给 path 时按未选处理。
      return;
    }
    if (picked == null || !mounted) return;
    final String path = picked.path;
    final bool isRealPath = picked.isRealPath;
    setState(() {
      _videoPath = path;
      _videoPathIsRealPath = isRealPath;
    });
    await _autoAttachSubtitle(
      path,
      langCode: appModel.preferredSubtitleLanguageTag,
    );
  }

  /// 选中视频后扫同目录同名字幕自动填进字幕行（仅填空、不覆盖手选）。与来源扫描、播放器
  /// 同一条规则（[findSidecarSubtitle]：最长主干认领 + 按首选字幕语言 [langCode] 排语言档），
  /// 不另立一套。桌面端有效；移动端缓存副本目录扫不到兄弟文件，静默返回 null。
  Future<void> _autoAttachSubtitle(
    String videoPath, {
    required String langCode,
  }) async {
    final String? subtitlePath = await findSidecarSubtitle(
      videoPath,
      langCode: langCode,
    );
    if (!mounted || subtitlePath == null || _subtitlePath != null) return;
    setState(() => _subtitlePath = subtitlePath);
    FushiToast.show(
      msg: t.import_sidecar_subtitle(name: p.basename(subtitlePath)),
      severity: ToastSeverity.info,
    );
  }

  Future<void> _pickSubtitle() async {
    // 字幕在导入时即被解析成 cues 当场消费，不以绝对路径长期引用，故维持系统文件
    // 选择器（board 1360——用户报「导入选字幕文件的选择器变了」）：用户熟悉，且能触达
    // Downloads / 云盘 / 最近文件等真实路径浏览器覆盖不到的位置。视频本体仍走
    // 真实路径浏览器（绝对路径不复制、清缓存不失效），只有字幕回退系统选择器。扩展名
    // 集与 _autoAttachSubtitle / parseSubtitleCues 支持列表对齐。
    final String? path = await pickSystemFilePath(
      context: context,
      allowedExtensions: const <String>{'srt', 'vtt', 'ass', 'ssa'},
    );
    if (path == null || !mounted) return;
    setState(() => _subtitlePath = path);
  }

  /// 解析 [m3u8Path] 多集 → 建一个 playlist VideoBook（不复制视频，存绝对路径）→
  /// pop 回 bookUid。第一集作为初始 videoPath，sidecar 字幕在播放页按集动态加载
  /// （不在导入时解析全部 cue）。手动选择与拖入共用此路径。
  ///
  /// 错误处理（BUG-1117）走 [ImportFlowMixin.runImport] 模板：解析/落库异常
  /// 落 ErrorLogService + toast 提示，`importing` 在 finally 复位，不逃逸 zone。
  Future<void> _importPlaylistFromPath(String m3u8Path) {
    return runImport(
      logTag: 'VideoImportDialog.importPlaylist',
      debugMessage: (Object e) =>
          '[fushi-drop] [video-import] importPlaylist failed: $e',
      action: () async {
        final String content = await readTextWithEncoding(File(m3u8Path));
        final String baseDir = p.dirname(m3u8Path);
        final List<PlaylistEntry> entries = parseM3u8(
          content: content,
          baseDir: baseDir,
        );
        if (entries.isEmpty) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              FushiSnackBar(content: Text(t.video_file_error_content)),
            );
          }
          return;
        }

        // 统一合集 Phase 2：多集拆成 N 条独立 VideoBooks 行 + 一个 playlist 合集
        // （单一真相源 admitSplitPlaylist，与 v38 迁移落库形状对齐）。
        final SplitPlaylistImportResult result =
            await _runVideoImportCoverMutation((bool allowAutoCover) async {
              final SplitPlaylistImportResult imported =
                  await VideoLibraryIntake(
                    widget.repo.database,
                  ).admitSplitPlaylist(
                    collectionName: p.basenameWithoutExtension(m3u8Path),
                    entries: entries,
                  );
              final String firstUid = imported.episodeUids.first;
              final CoverMetaStore? coverMetaStore =
                  await _admitAutoFrameCoverWrite(
                    allowAutoCover: allowAutoCover,
                    bookUid: firstUid,
                  );
              // TODO-1237 ①：遍历各集取首个可用封面（首集缺失/远端占位时退到后续集）给首集
              // 承接（合集卡封面纯函数取首成员封面）。桌面 ffmpeg；移动端无 ffmpeg 时留空占位。
              final String? coverPath = coverMetaStore == null
                  ? null
                  : await extractPlaylistCover(
                      episodePaths: entries
                          .map((PlaylistEntry e) => e.path)
                          .toList(),
                      bookUid: firstUid,
                    );
              if (coverPath != null) {
                await widget.repo.updateCover(
                  firstUid,
                  rootRegistry.toStored(coverPath),
                );
              }
              await _commitAutoFrameCoverWrite(
                store: coverMetaStore,
                bookUid: firstUid,
                coverPath: coverPath,
              );
              return imported;
            });
        final String firstUid = result.episodeUids.first;

        // v49：手动选/拖入 m3u8 播放列表也是用户明示导入，整本只记 1 条 added 活动
        // 事件（title=合集名=m3u8 文件名、mediaKey=首集 uid）。
        await widget.repo.recordVideoImportActivity(
          bookUid: firstUid,
          title: p.basenameWithoutExtension(m3u8Path),
        );

        if (!mounted) return;
        debugPrint(
          '[fushi-drop] [video-import] importedPlaylist collection='
          '${result.collectionId} episodes=${result.episodeUids.length} '
          'playlist=${p.basename(m3u8Path)}',
        );
        closeOwnRoute(context, firstUid);
      },
    );
  }

  Future<void> _doImport() async {
    if (!_canImport) return;
    // TODO-1157：粘贴了可播流 URL 时优先把它当视频源导入（进书架、可重开）；无 URL 才走
    // 本地文件导入。流媒体与本地文件互斥填写，故 URL 有效即短路本地路径。
    final String streamUrl = _streamUrlController.text.trim();
    if (isPlayableStreamUrl(streamUrl)) {
      await _importStreamUrl(streamUrl);
      return;
    }
    final String pickedVideoPath = _videoPath!;
    final bool pickedIsRealPath = _videoPathIsRealPath;
    final String? subtitlePath = _subtitlePath;
    // 错误处理（BUG-1117）走 runImport 模板：字幕解析/封面抽取/落库异常落日志 +
    // toast 提示，`importing` 在 finally 复位，不逃逸 async zone。
    await runImport(
      logTag: 'VideoImportDialog.import',
      debugMessage: (Object e) =>
          '[fushi-drop] [video-import] import failed: $e',
      action: () async {
        late VideoAdmitted admitted;
        await _runVideoImportCoverMutation((bool allowAutoCover) async {
          CoverMetaStore? coverMetaStore;
          String? coverPath;
          // 行上存的视频路径：真实路径原样；选择器临时副本由入库按最终 uid 收进持久目录
          // 后改成新路径（反馈 HfXM-ECaE8）。
          String videoPath = pickedVideoPath;
          // 按内容认身份：同一路径 / 同一份内容（移动端选择器每次给的是路径不同的临时
          // 副本）已在库就复用那一行，不再每选一次建一行；身份与落库交给入库单一入口。
          admitted =
              (await VideoLibraryIntake(widget.repo.database).admitLocalFiles(
                <LocalVideoFileAdmission>[
                  LocalVideoFileAdmission(
                    path: pickedVideoPath,
                    identity: const VideoContentIdentity(),
                    transientCopy: pickedIsRealPath
                        ? null
                        : TransientVideoCopy(
                            adopt: (String uid) async {
                              videoPath = await adoptPickedVideoCopy(
                                pickedPath: pickedVideoPath,
                                isRealPath: false,
                                bookUid: uid,
                              );
                              if (mounted) {
                                // 源副本已被挪走：后续失败重试必须指向新位置。
                                setState(() {
                                  _videoPath = videoPath;
                                  _videoPathIsRealPath = true;
                                });
                              }
                              return videoPath;
                            },
                          ),
                    prepare: (String uid, VideoBookRow? existing) async {
                      String? format;
                      List<AudioCue> cues = const <AudioCue>[];
                      if (subtitlePath != null) {
                        // 选了外挂字幕：先解析 cue；封面文件只在其余输入已就绪后才发布。
                        format = p
                            .extension(subtitlePath)
                            .replaceFirst('.', '')
                            .toLowerCase();
                        final String content = await readTextWithEncoding(
                          File(subtitlePath),
                        );
                        cues = await parseSubtitleCues(
                          content: content,
                          format: format,
                          bookUid: uid,
                        );
                      }

                      coverMetaStore = await _admitAutoFrameCoverWrite(
                        allowAutoCover: allowAutoCover,
                        bookUid: uid,
                      );
                      // 抽一帧做书架封面（桌面 ffmpeg；移动端无 ffmpeg 时留空占位）。
                      coverPath = coverMetaStore == null
                          ? null
                          : await extractVideoCover(
                              videoPath: videoPath,
                              bookUid: uid,
                            );
                      return VideoRowDraft(
                        title: p.basenameWithoutExtension(videoPath),
                        cues: cues,
                        // 未选外挂字幕：标记用内嵌默认轨（track 0），不写 cue——字幕靠
                        // libmpv 画面渲染，cue 级功能（高亮/句导航）无数据（Phase 0 已知
                        // 降级）。
                        fields: VideoBooksCompanion(
                          subtitleSource: Value<StoredSubtitleSource?>(
                            subtitlePath == null
                                ? null
                                : StoredSubtitleSource.file(
                                    rootRegistry.toStored(subtitlePath),
                                  ),
                          ),
                          subtitleFormat: Value<String?>(format),
                          embeddedSubtitleTrack: subtitlePath == null
                              ? const Value<int?>(0)
                              : const Value<int?>.absent(),
                          coverPath: Value<StoredPath?>(
                            rootRegistry.toStoredNullable(coverPath),
                          ),
                        ),
                      );
                    },
                  ),
                ],
                atomicity: VideoAdmissionAtomicity.allOrNothing,
              )).single.admittedOrThrow;
          await _commitAutoFrameCoverWrite(
            store: coverMetaStore,
            bookUid: admitted.bookUid,
            coverPath: coverPath,
          );
        });
        final String bookUid = admitted.bookUid;
        if (mounted) {
          // 落成的行上存的才是之后能碰的文件：按内容认回别处的行时这次交来的临时副本
          // 已被入库删掉，后续（挂字幕失败后的重试）一律指向行上的路径。
          setState(() {
            _videoPath = admitted.videoPath;
            _videoPathIsRealPath = true;
          });
        }

        if (admitted.isNew) {
          // v49：用户明示导入单个视频成功 → 记一条 added 活动事件（喂首页 Activity
          // 时间轴）。best-effort（方法内吞异常只 log），不影响视频已导入。
          await widget.repo.recordVideoImportActivity(
            bookUid: bookUid,
            title: p.basenameWithoutExtension(pickedVideoPath),
          );
        } else if (subtitlePath != null) {
          // 复用已有行时选了外挂字幕：挂到那一行（与主页拖字幕到视频卡同一条原子链路），
          // 不另建条目。
          await _attachSubtitleToReused(bookUid, subtitlePath);
        }

        if (!mounted) return;
        debugPrint(
          '[fushi-drop] [video-import] imported bookUid=$bookUid '
          'video=${p.basename(pickedVideoPath)} subtitle=${subtitlePath == null ? 'none' : p.basename(subtitlePath)}',
        );
        closeOwnRoute(context, bookUid);
      },
    );
  }

  /// 把对话框里选的外挂字幕挂到复用的已有行。挂不上（格式 / 解析 / 落盘失败、多集
  /// 播放列表）抛出，交给 [runImport] 落日志 + 提示，不静默丢掉用户的选择。
  Future<void> _attachSubtitleToReused(
    String bookUid,
    String subtitlePath,
  ) async {
    final VideoBookRow? book = await widget.repo.getByBookUid(bookUid);
    if (book == null) {
      throw StateError('reused video row vanished: $bookUid');
    }
    final SubtitleAttachResult result = await attachSubtitleToVideoBook(
      repo: widget.repo,
      book: book,
      subtitlePath: subtitlePath,
    );
    if (result.outcome != SubtitleAttachOutcome.attached) {
      throw StateError(
        'subtitle attach to reused video failed: ${result.outcome.name}'
        '${result.cueFailure == null ? '' : ' (${result.cueFailure!.name})'}',
      );
    }
  }

  /// 当前粘贴的视频 URL 是否可播（http/https 直链）。空串/非法 scheme → false。
  bool get _streamUrlValid => isPlayableStreamUrl(_streamUrlController.text);

  /// TODO-1157：把粘贴的流媒体 URL 当作一种视频源**导入**（像本地视频一样落 VideoBooks、
  /// 进书架、可重复打开），而不再「即播不入库」。videoPath 存原始 URL（YouTube=watch URL、
  /// 直链/HLS=直链），外挂字幕 URL + 防盗链 header 存进 [VideoBooks.streamSpecJson]；
  /// 重开时由 [buildStreamVideoLaunch] 据此重建流客户端（YouTube 重解析）。导入后 pop 回
  /// bookUid（与本地导入一致，回书架而非立即播放），身份 [streamVideoBookUid] 稳定去重；
  /// 同一视频已在库时这次填的字幕 / 请求头并进原行（[StreamVideoUrlImporter.importUrl]）。
  Future<void> _importStreamUrl(String url) {
    // 错误处理（BUG-1117）走 runImport 模板：流解析/落库异常（拖 URL 自动导入是
    // fire-and-forget 调用，异常必然无人接）落日志 + toast 提示，不逃逸 zone。
    // 落库本体在 [StreamVideoUrlImporter.importUrl]（控制通道 / AI 同一个门面）。
    return runImport(
      logTag: 'VideoImportDialog.importStream',
      debugMessage: (Object e) =>
          '[fushi-drop] [video-import] importStream failed: $e',
      action: () async {
        final StreamVideoUrlImport imported =
            await StreamVideoUrlImporter(widget.repo).importUrl(
              url,
              subtitleUrl: _streamSubtitleUrlController.text,
              referer: _streamRefererController.text,
              userAgent: _streamUserAgentController.text,
            );
        if (!mounted) return;
        debugPrint(
          '[fushi-drop] [video-import] importedStream '
          'bookUid=${imported.bookUid} url=$url',
        );
        closeOwnRoute(context, imported.bookUid);
      },
    );
  }

  /// 拖文件进本对话框 → 有 m3u8/m3u 播放列表则走 [_importPlaylistFromPath]
  /// 一次性解析导入（与手动点「播放列表」一致，会关窗）；否则第一个视频写
  /// `_videoPath`、第一个字幕写 `_subtitlePath`。纯解析交给 [resolveVideoDialogDrop]。
  void _handleDialogDrop(List<String> paths, Offset _) {
    if (importing) return;
    final DroppedFiles files = classifyDroppedFiles(paths);
    final VideoDialogDropResult r = resolveVideoDialogDrop(files);
    if (r.isEmpty) return;
    final String? playlist = r.playlistPath;
    if (playlist != null) {
      _importPlaylistFromPath(playlist);
      return;
    }
    setState(() {
      if (r.videoPath != null) {
        _videoPath = r.videoPath;
        _videoPathIsRealPath = true;
      }
      if (r.subtitlePath != null) _subtitlePath = r.subtitlePath;
    });
  }

  @override
  Widget build(BuildContext context) {
    // 外框走统一 ImportDialogFrame（审计 §1-K：与书/有声书/漫画导入同一 chrome）；
    // 表单内容与动作按钮形态不变。
    // 导入进行中禁止返回键 / 点遮罩 / Esc 关闭（HBK-AUDIT-037，见 buildImportPopGuard）。
    return buildImportPopGuard(
      child: FushiFileDropTarget(
        enabled: !importing,
        debugLabel: 'video-import-dialog',
        onDrop: _handleDialogDrop,
        child: ImportDialogFrame(
          tone: ImportTone.cyan,
          title: t.video_import_title,
          body: _buildForm(context),
          actions: <Widget>[
            FushiSheetAction.cancel(
              child: FushiTextButton(
                onPressed: importing ? null : () => Navigator.pop(context),
                child: Text(t.dialog_cancel),
              ),
            ),
            FushiSheetAction.confirm(
              child: FushiFilledButton(
                onPressed: _canImport ? _doImport : null,
                child: importing
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: FushiCircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(t.video_import_confirm),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 表单（2026-11 导入对话框统一）：① 本地文件组（视频 / 外挂字幕两行，整组
  /// 是拖放落点）；② 在线流（视频流 URL、外挂字幕 URL、可折叠的防盗链请求头），
  /// 字段一律 M3E 填充式。旧「导入文件夹（自动分组剧集）」「选择 m3u8 播放列表」
  /// 按钮已删（用户 2026-08-19 指令）：文件夹导入统一走导入页「导入文件夹」，
  /// m3u8 保留拖入与来源扫描两条路；本对话框只管单件。
  Widget _buildForm(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final FushiMotionScheme motion = context.fushiMotion;
    final String? video = _videoPath;
    final String? subtitle = _subtitlePath;
    return FushiEntranceScope(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          FushiStaggeredEntrance(
            index: 0,
            child: ImportPickBlock(
              groupTitle: t.import_format_group_video,
              tone: ImportTone.cyan,
              icon: FushiIcons.video,
              title: video == null
                  ? t.video_import_pick_video
                  : p.basename(video),
              subtitle: video == null ? null : t.video_import_pick_video,
              dropHint: t.book_import_drop_hint,
              selected: video != null,
              enabled: !importing,
              onTap: importing ? null : _pickVideo,
              onClear: () => setState(() {
                _videoPath = null;
                _videoPathIsRealPath = true;
              }),
            ),
          ),
          SizedBox(height: tokens.spacing.gap * 1.5),
          FushiStaggeredEntrance(
            index: 1,
            child: ImportPickTileGrid(
              groupTitle: t.import_format_group_subtitles,
              children: <Widget>[
                ImportPickTile(
                  tone: ImportTone.cyan,
                  icon: FushiIcons.subtitles,
                  title: t.video_import_pick_subtitle,
                  subtitle: subtitle == null
                      ? t.video_import_subtitle_optional
                      : p.basename(subtitle),
                  selected: subtitle != null,
                  enabled: !importing,
                  droppable: true,
                  onTap: importing ? null : _pickSubtitle,
                  onClear: () => setState(() => _subtitlePath = null),
                ),
              ],
            ),
          ),
          SizedBox(height: tokens.spacing.card),
          // 粘贴 URL 在线流（TODO-850 阶段①）：直链/HLS/m3u8 即播 + 可选外挂字幕 +
          // 可选防盗链 header。与本地文件导入区分（独立分支，不走 _pickPlaylist）。
          FushiStaggeredEntrance(
            index: 2,
            child: ImportSectionBlock(
              tone: ImportTone.cyan,
              icon: FushiIcons.link,
              title: t.video_import_section_stream,
              trailing: FushiAnimatedSize(
                duration: motion.spatialDefault.duration,
                curve: motion.spatialDefault.curve,
                alignment: AlignmentDirectional.topStart,
                child: !_streamAdvancedExpanded
                    ? const SizedBox(width: double.infinity)
                    : Padding(
                        padding: EdgeInsets.only(top: tokens.spacing.gap * 1.5),
                        child: FushiFormSection(
                          children: <Widget>[
                            FushiTextField(
                              controller: _streamRefererController,
                              enabled: !importing,
                              autocorrect: false,
                              labelText: t.video_import_stream_referer,
                            ),
                            FushiTextField(
                              controller: _streamUserAgentController,
                              enabled: !importing,
                              autocorrect: false,
                              labelText: t.video_import_stream_user_agent,
                            ),
                          ],
                        ),
                      ),
              ),
              children: <Widget>[
                FushiTextField(
                  controller: _streamUrlController,
                  enabled: !importing,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  labelText: t.video_import_stream_url_field,
                  hintText: 'https://...',
                  helperText: t.video_import_stream_url_hint,
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (_) {
                    if (_streamUrlValid) _doImport();
                  },
                ),
                // 网页视频站软提示（kKnownWebPageVideoHosts 的文档承诺）：进得了内置
                // 网页播放器就说明会用它打开；否则（总开关关着 / 非 Windows）说明暂不
                // 可用但**不硬拒**导入。YouTube 不在此列：mpv 路径本来就经
                // youtube_explode 解析直播，提示「无法在应用内播放」是假话。
                if (isKnownWebPageVideoUrl(_streamUrlController.text) &&
                    !isYoutubeUrl(_streamUrlController.text))
                  FushiInlineNotice(
                    message:
                        shouldOpenInWebVideoPlayer(_streamUrlController.text)
                        ? t.web_video_import_hint
                        : t.web_video_player_unavailable,
                    icon: FushiIcons.globe,
                  ),
                FushiTextField(
                  controller: _streamSubtitleUrlController,
                  enabled: !importing,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  labelText: t.video_import_stream_subtitle_url_field,
                  hintText: 'https://...',
                ),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: FushiTextButton.icon(
                    onPressed: importing
                        ? null
                        : () => setState(
                            () => _streamAdvancedExpanded =
                                !_streamAdvancedExpanded,
                          ),
                    icon: AnimatedRotation(
                      turns: _streamAdvancedExpanded ? 0.5 : 0,
                      duration: motion.spatialFast.duration,
                      curve: motion.spatialFast.curve,
                      child: const FushiIcon(FushiIcons.expandMore),
                    ),
                    label: Text(t.video_import_stream_advanced),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
