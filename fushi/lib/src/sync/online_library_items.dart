/// 在线源条目跨设备同步的 app 侧：读出本机清单、把别的设备的清单并进本机库
/// （拍板台 mY5VWg1nD-；清单与通道见 `fushi_engine/lib/sync/online_library_sync.dart`）。
///
/// 范围（所有者 2026-11-23：「不只是书库，媒体都弄上」）：
/// - 在线漫画书架条目（Mihon / 网页漫画 / Kavita；Aidoku 已移除、互联漫画指向的就是
///   对端自己的库，二者不同步）；
/// - 在线小说占位书（LNReader）；
/// - 网络视频行：在线视频源（`anime-source://`）、媒体服务器（`media-server://`）、
///   流媒体书（`video/stream/` 身份族的 http 地址）；
/// - 远程音乐曲目（YouTube / 插件 / 服务器，`music_remote_tracks`）。
///
/// 只同步条目，不传内容：漫画章表、小说正文、封面都由收到的设备按需从来源取。
/// 在线漫画的章表不进清单（上千话的作品一份描述符就几百 KB），收到的设备打开作品页
/// 时照常刷新章表（空章表的首次刷新不算「新章」，不会触发提醒与自动下载）。
///
/// 并入规则：
/// - 书 / 视频**只增不删**。本机账本记着「见过的条目 → 见过的最大 addedAt」：本机
///   没有、账本也没有 = 对端新加的，建；本机没有、账本有且对端的 addedAt 没变大 =
///   本机删掉的（「仅本机删除」不写墓碑），不建回；对端删了又重新加（addedAt 变大）
///   照常建。本机「从所有设备删除」留下的墓碑同样挡住删除之前就有的那条。跨设备删除
///   仍由既有的删除墓碑通道负责，这里不传播删除。
/// - 音乐曲目按 `updatedAt` 整行 LWW（表就是为备份合并按 LWW 设计的，「移出音乐库」
///   = 清 `libraryAddedAt`，照样随 LWW 传播）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/book_title_conflict.dart'
    show DuplicatePolicy;
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi_engine/media/import/generated_book_language.dart'
    show declaredLanguageTag;
import 'package:fushi_engine/media/manga/manga_storage.dart';
import 'package:fushi_engine/media/video/anime_source_video_path.dart';
import 'package:fushi_engine/media/video/media_server_video_path.dart';
import 'package:fushi_engine/media/video/stream_video_sync.dart';
import 'package:fushi_engine/media/video/video_library_intake.dart';
import 'package:fushi_engine/media/video/video_cover_extractor.dart'
    show downloadVideoCoverToPath, videoCoverFileName;
import 'package:fushi_engine/media/video/video_storage.dart';
import 'package:fushi_engine/sync/online_library_sync.dart';
import 'package:fushi_engine/sync/online_novel_book.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/library/online_manga_shelf_row.dart';
import 'package:fushi/src/media/novel/online/lnreader_book_download.dart'
    show lnReaderBookIdentifier, lnReaderSafeFileName, stripLnReaderHtml;
import 'package:fushi/src/media/novel/online/lnreader_models.dart'
    show LnReaderChapter;
import 'package:fushi/src/media/novel/online/lnreader_online_book.dart';
import 'package:fushi/src/models/preference_keys.dart'
    show kOnlineLibraryLedgerPrefKey;
import 'package:fushi/src/media/video/media_server/media_server_book_spec.dart'
    show
        MediaServerBookSpec,
        MediaServerEpisodeSlot,
        mediaServerEpisodeSlotOfSpec;
import 'package:fushi/src/media/video/online/anime_source_book_spec.dart';
import 'package:fushi/src/storage/download_layout.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/utils/misc/bounded_concurrency.dart';

/// 同步的在线漫画运行时（见库注释）。
bool isSyncableOnlineMangaRuntime(OnlineMangaRuntimeKind runtime) =>
    switch (runtime) {
      OnlineMangaRuntimeKind.mihon ||
      OnlineMangaRuntimeKind.web ||
      OnlineMangaRuntimeKind.kavita => true,
      OnlineMangaRuntimeKind.aidoku ||
      OnlineMangaRuntimeKind.interconnect => false,
    };

/// 这条视频行是否是同步的网络视频行（见库注释）。
bool isSyncableOnlineVideo({
  required String bookUid,
  required String videoPath,
}) =>
    isAnimeSourceVideoPath(videoPath) ||
    isMediaServerVideoPath(videoPath) ||
    isSyncableStreamVideo(bookUid: bookUid, videoPath: videoPath);

/// 在线小说的跨设备身份（bookKey 由书名派生、同名会加后缀，不能当身份）。
String onlineNovelItemKey(String pluginId, String novelPath) =>
    '$pluginId\u001f$novelPath';

/// 读出本机的在线源条目清单。
Future<OnlineLibraryManifest> buildLocalOnlineLibraryManifest(
  FushiDatabase db, {
  required String deviceId,
}) async {
  final List<OnlineLibraryItem> items = <OnlineLibraryItem>[];
  for (final EpubBookRow row in await _onlineBookRows(db)) {
    final OnlineLibraryItem? item = _mangaItemOf(row) ?? _novelItemOf(row);
    if (item != null) items.add(item);
  }
  for (final VideoBookRow row in await _networkVideoRows(db)) {
    if (!isSyncableOnlineVideo(
      bookUid: row.bookUid,
      videoPath: rootRegistry.localPathOrEmpty(row.videoPath),
    )) {
      continue;
    }
    items.add(
      OnlineLibraryItem(
        kind: OnlineLibraryItemKind.video,
        key: row.bookUid,
        title: row.title,
        addedAt: row.importedAt ?? 0,
        payloadJson: jsonEncode(<String, Object?>{
          'videoPath': rootRegistry.localPathOrEmpty(row.videoPath).trim(),
          if (row.streamSpecJson != null) 'spec': row.streamSpecJson,
        }),
      ),
    );
  }
  final List<MusicRemoteTrackRow> tracks =
      await (db.select(db.musicRemoteTracks)..where(
            ($MusicRemoteTracksTable t) =>
                t.libraryAddedAt.isNotNull() |
                t.updatedAt.equalsExp(t.createdAt).not(),
          ))
          .get();
  // 新增和移除都会带上完整的曲目元数据，不能只过滤当前仍在库中的曲目。
  final Set<String> lockedPlugins = db.lockedMusicPluginIds();
  for (final MusicRemoteTrackRow row in tracks) {
    if (row.kind == 'plugin' && lockedPlugins.contains(row.sourceKey)) continue;
    items.add(
      OnlineLibraryItem(
        kind: OnlineLibraryItemKind.music,
        key: row.trackUid,
        title: row.title,
        addedAt: row.libraryAddedAt ?? 0,
        updatedAt: row.updatedAt,
        payloadJson: jsonEncode(row.toJson()),
      ),
    );
  }
  return OnlineLibraryManifest(deviceId: deviceId, items: items);
}

/// 一次并入的结果。
class OnlineLibraryApplyResult {
  const OnlineLibraryApplyResult({
    required this.changed,
    required this.errors,
    required this.followUps,
  });

  /// 本机新建 / 改动的条目数。
  final int changed;

  /// 逐条失败（标题 + 原因），调用方记进同步报告；失败的条目下一轮重来。
  final List<String> errors;

  /// 要联网的收尾（封面）：调用方在**放开同步状态锁之后**跑，尽力而为。
  final List<Future<void> Function()> followUps;
}

/// 把别的设备的清单并进本机库（规则见库注释）。调用方持同步状态锁。
class OnlineLibraryApplier {
  OnlineLibraryApplier(
    this._db, {
    Future<DownloadLayout> Function()? downloadLayout,
    Future<Directory> Function()? videoCoversDir,
    String Function()? novelPendingText,
  }) : _downloadLayout = downloadLayout ?? DownloadRoot.current,
       _videoCoversDir = videoCoversDir ?? VideoStorage.coversDir,
       _novelPendingText =
           novelPendingText ?? (() => t.novel_online_chapter_pending);

  final FushiDatabase _db;
  final Future<DownloadLayout> Function() _downloadLayout;
  final Future<Directory> Function() _videoCoversDir;
  final String Function() _novelPendingText;

  /// [manifests] 里 [ownDeviceId] 的那份（本机自己上次发布的）不并。
  Future<OnlineLibraryApplyResult> apply(
    Iterable<OnlineLibraryManifest> manifests, {
    required String ownDeviceId,
  }) async {
    // 跨设备时间戳纪律（BUG-3367）的「现在」，整次应用同一口径。
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    final Map<String, int> ledger = await _loadLedger();
    final _LocalPresence local = await _LocalPresence.load(_db);
    // 本机现有的条目都算见过（含本机自己加的、已下载成本地视频的在线集）。
    final OnlineLibraryManifest own = await buildLocalOnlineLibraryManifest(
      _db,
      deviceId: ownDeviceId,
    );
    for (final OnlineLibraryItem item in own.items) {
      _remember(ledger, item.ledgerKey, item.addedAt);
    }

    // 同一条出现在多份清单里：书 / 视频取 addedAt 最新的，音乐取 updatedAt 最新的。「新」
    // 按 [compareSyncStamps]（毒戳按 0，BUG-3367）：时钟走快的设备那份不永远胜出。
    final Map<String, OnlineLibraryItem> incoming =
        <String, OnlineLibraryItem>{};
    for (final OnlineLibraryManifest m in manifests) {
      if (ownDeviceId.isNotEmpty && m.deviceId == ownDeviceId) continue;
      for (final OnlineLibraryItem item in m.items) {
        final OnlineLibraryItem? prev = incoming[item.ledgerKey];
        final bool newer =
            prev == null ||
            (item.kind == OnlineLibraryItemKind.music
                    ? compareSyncStamps(
                        item.updatedAt,
                        prev.updatedAt,
                        nowMs: nowMs,
                      )
                    : compareSyncStamps(
                        item.addedAt,
                        prev.addedAt,
                        nowMs: nowMs,
                      )) >
                0;
        if (newer) incoming[item.ledgerKey] = item;
      }
    }

    final Map<String, int> bookTombstones = await _db
        .getSyncDeletionDeletedAtByKey(SyncTombstoneKind.book.dbValue);
    final Map<String, int> videoTombstones = await _db
        .getSyncDeletionDeletedAtByKey(SyncTombstoneKind.video.dbValue);

    // BUG-6245：同一部媒体服务器剧的同一编号槽位在服务器重建索引后可能换掉 itemId；
    // 本机或较新的对端清单已持有该槽位更新的条目时，旧对端清单里的旧 id 不再带入本机，
    // 防止跨设备同步把已淘汰的重复集复活。
    final Map<_MediaServerSyncSlotKey, ({String itemKey, int addedAt})>
    newestMediaServerBySlot =
        <_MediaServerSyncSlotKey, ({String itemKey, int addedAt})>{};
    void recordMediaServerSlot(OnlineLibraryItem item) {
      final _MediaServerSyncSlotKey? slot = _mediaServerSyncSlotOf(item);
      if (slot == null) return;
      final ({String itemKey, int addedAt})? prev =
          newestMediaServerBySlot[slot];
      if (prev == null ||
          compareSyncStamps(item.addedAt, prev.addedAt, nowMs: nowMs) > 0) {
        newestMediaServerBySlot[slot] = (
          itemKey: item.key,
          addedAt: item.addedAt,
        );
      }
    }

    for (final OnlineLibraryItem item in own.items) {
      recordMediaServerSlot(item);
    }
    for (final OnlineLibraryItem item in incoming.values) {
      recordMediaServerSlot(item);
    }

    int changed = 0;
    bool musicChanged = false;
    final List<String> errors = <String>[];
    final List<Future<void> Function()> followUps = <Future<void> Function()>[];
    final List<OnlineLibraryItem> ordered = incoming.values.toList()
      ..sort(
        (OnlineLibraryItem a, OnlineLibraryItem b) =>
            a.ledgerKey.compareTo(b.ledgerKey),
      );
    for (final OnlineLibraryItem item in ordered) {
      try {
        if (item.kind == OnlineLibraryItemKind.music) {
          if (await _applyMusic(item, nowMs)) {
            changed++;
            musicChanged = true;
          }
          continue;
        }
        if (local.contains(item)) {
          _remember(ledger, item.ledgerKey, item.addedAt);
          continue;
        }
        final _MediaServerSyncSlotKey? mediaServerSlot = _mediaServerSyncSlotOf(
          item,
        );
        if (mediaServerSlot != null) {
          final ({String itemKey, int addedAt})? newest =
              newestMediaServerBySlot[mediaServerSlot];
          if (newest != null &&
              newest.itemKey != item.key &&
              compareSyncStamps(newest.addedAt, item.addedAt, nowMs: nowMs) >
                  0) {
            _remember(ledger, item.ledgerKey, item.addedAt);
            continue;
          }
        }
        final int? known = ledger[item.ledgerKey];
        if (known != null && item.addedAt <= known) continue;
        final int? deletedAt = switch (item.kind) {
          OnlineLibraryItemKind.manga => bookTombstones[item.key],
          OnlineLibraryItemKind.video => videoTombstones[item.key],
          _ => null,
        };
        if (deletedAt != null && deletedAt >= item.addedAt) continue;
        // 走到这里条目一定在库了：要么本次真新建（计入 changed），要么快照之后已被别的
        // 写手建出、入口原样复用（与上面 `local.contains` 同口径：只记账、不计变更）。
        final bool created = switch (item.kind) {
          OnlineLibraryItemKind.manga => await _createManga(item),
          OnlineLibraryItemKind.novel => await _createNovel(item),
          OnlineLibraryItemKind.video => await _createVideo(item, followUps),
          OnlineLibraryItemKind.music => throw InvariantError('handled above'),
        };
        local.add(item);
        _remember(ledger, item.ledgerKey, item.addedAt);
        if (created) changed++;
      } on Exception catch (e) {
        errors.add('"${item.title}" (${item.kind.wire}): $e');
      }
    }
    await _saveLedger(ledger);
    // 对端较新的曲目行可能清了入库时刻（那边移出了音乐库）：本机有离线副本（v175，设备
    // 本地的事实，下载 ⊂ 音乐库）的放回曲库，与备份合并导入同一个对账口；它不动
    // `updated_at`，所以不会反过来把「放回」当成新编辑传回对端。
    if (musicChanged) {
      await _db.reconcileMusicServerDownloadsIntoLibrary(
        at: DateTime.now().millisecondsSinceEpoch,
      );
    }
    return OnlineLibraryApplyResult(
      changed: changed,
      errors: errors,
      followUps: followUps,
    );
  }

  static void _remember(Map<String, int> ledger, String key, int addedAt) {
    final int? prev = ledger[key];
    if (prev == null || addedAt > prev) ledger[key] = addedAt;
  }

  Future<Map<String, int>> _loadLedger() async {
    final String? raw = await _db.getPref(kOnlineLibraryLedgerPrefKey);
    if (raw == null || raw.isEmpty) return <String, int>{};
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! Map) return <String, int>{};
      return <String, int>{
        for (final MapEntry<Object?, Object?> e in decoded.entries)
          if (e.key is String && e.value is num)
            e.key! as String: (e.value! as num).toInt(),
      };
    } on FormatException {
      // 坏账本当空：最坏是本机删过的条目被对端补回一次，不丢数据。
      return <String, int>{};
    }
  }

  Future<void> _saveLedger(Map<String, int> ledger) => _db.setPref(
    kOnlineLibraryLedgerPrefKey,
    jsonEncode(
      Map<String, int>.fromEntries(
        ledger.entries.toList()..sort(
          (MapEntry<String, int> a, MapEntry<String, int> b) =>
              a.key.compareTo(b.key),
        ),
      ),
    ),
  );

  /// 条目的种类专属载荷（[OnlineLibraryItem.payloadJson]）解成键值表，由各种类的
  /// 应用处按键校验着读。不是 JSON 对象 = 坏条目（[FormatException]，只丢这一条）。
  static Map<String, Object?> _payloadOf(OnlineLibraryItem item) {
    final Object? decoded = jsonDecode(item.payloadJson);
    if (decoded is! Map<String, Object?>) {
      throw const FormatException('bad online library payload');
    }
    return decoded;
  }

  /// 若 [item] 是媒体服务器剧集编号分集，返回它的 `(serverId, workId, slot)`；
  /// 非媒体服务器 / 电影 / 缺编号 / 坏载荷返回 null。
  static _MediaServerSyncSlotKey? _mediaServerSyncSlotOf(
    OnlineLibraryItem item,
  ) {
    if (item.kind != OnlineLibraryItemKind.video) return null;
    try {
      final Map<String, Object?> payload = _payloadOf(item);
      final Object? path = payload['videoPath'];
      final Object? rawSpec = payload['spec'];
      if (path is! String ||
          !isMediaServerVideoPath(path) ||
          rawSpec is! String) {
        return null;
      }
      final MediaServerBookSpec? spec = MediaServerBookSpec.tryParse(rawSpec);
      final String? workId = spec?.workId;
      if (spec == null || workId == null || workId == spec.itemId) return null;
      final MediaServerEpisodeSlot? slot = mediaServerEpisodeSlotOfSpec(spec);
      if (slot == null) return null;
      return (serverId: spec.serverId, workId: workId, slot: slot);
    } on FormatException {
      return null;
    }
  }

  Future<bool> _createManga(OnlineLibraryItem item) async {
    final Map<String, Object?> payload = _payloadOf(item);
    final Object? rawEntry = payload['entry'];
    final OnlineMangaLibraryEntry? entry = rawEntry is Map
        ? OnlineMangaLibraryEntry.tryParse(jsonEncode(rawEntry))
        : null;
    if (entry == null ||
        !isSyncableOnlineMangaRuntime(entry.runtime) ||
        onlineMangaBookKeyOf(entry) != item.key) {
      throw const FormatException('bad online manga descriptor');
    }
    final Directory directory = Directory(
      (await _downloadLayout()).mangaBookPath(item.key),
    );
    await Directory(p.join(directory.path, 'chapters')).create(recursive: true);
    final File placeholder = File(
      p.join(directory.path, MangaStorage.kMangaJsonFileName),
    );
    // 目录可能是本机「删书保留章节」留下的：已有的 manga.json 不覆盖。
    if (!await placeholder.exists()) {
      await placeholder.writeAsString('{"pages":[]}', flush: true);
    }
    // uid 跟着条目走，合集 / 标签 / 进度的跨端身份才对得上；本机已被别的书占用
    // （不该发生）时退回新生成。
    final Object? uid = payload['uid'];
    final bool uidFree =
        uid is String &&
        uid.isNotEmpty &&
        await _db.getEpubBookByUid(uid) == null;
    final Object? author = payload['author'];
    await insertOnlineMangaShelfRow(
      _db,
      entry: entry,
      title: item.title.isEmpty ? entry.series.title : item.title,
      author: author is String ? author : entry.series.byline,
      coverPath: null,
      epubPath: MangaStorage.kMangaJsonFileName,
      extractDir: directory.path,
      importedAt: item.addedAt,
      uid: uidFree ? uid : '',
    );
    return true;
  }

  Future<bool> _createNovel(OnlineLibraryItem item) async {
    final Map<String, Object?> payload = _payloadOf(item);
    final Object? rawDescriptor = payload['descriptor'];
    final LnReaderOnlineBookDescriptor? descriptor = rawDescriptor is Map
        ? LnReaderOnlineBookDescriptor.tryParse(jsonEncode(rawDescriptor))
        : null;
    if (descriptor == null ||
        descriptor.chapters.isEmpty ||
        onlineNovelItemKey(descriptor.pluginId, descriptor.novelPath) !=
            item.key) {
      throw const FormatException('bad online novel descriptor');
    }
    final Object? language = payload['language'];
    final String title = item.title.trim().isEmpty
        ? descriptor.chapters.first.name
        : item.title.trim();
    final String? summary = descriptor.details.summary;
    final Uint8List bytes = await buildLnReaderOnlineEpubInBackground(
      LnReaderOnlineEpubRequest(
        title: title,
        languageTag: language is String ? declaredLanguageTag(language) : null,
        identifier: lnReaderBookIdentifier(
          descriptor.pluginId,
          descriptor.novelPath,
        ),
        author: descriptor.details.author,
        description: summary == null ? null : stripLnReaderHtml(summary),
        chapters: <({String name, String path})>[
          for (final LnReaderChapter c in descriptor.chapters)
            (name: c.name, path: c.path),
        ],
        pendingText: _novelPendingText(),
      ),
    );
    final String bookKey = await EpubImporter.import(
      db: _db,
      bytes: bytes,
      fileName: '${lnReaderSafeFileName(title)}.epub',
      // 程序化入库：与同名书并存（加后缀），与在线小说首次入库同口径。
      policy: const DuplicatePolicy.suffix(),
    );
    await (_db.update(
      _db.epubBooks,
    )..where(($EpubBooksTable t) => t.bookKey.equals(bookKey))).write(
      EpubBooksCompanion(
        sourceMetadata: Value<String?>(descriptor.encode()),
        importedAt: Value<int>(item.addedAt),
      ),
    );
    return true;
  }

  /// 返回本次是否真新建了视频行：入口按外部 uid 认身份，已在库的行原样复用（不覆盖
  /// 标题 / 路径 / spec），复用时不算变更、也不补封面。
  Future<bool> _createVideo(
    OnlineLibraryItem item,
    List<Future<void> Function()> followUps,
  ) async {
    final Map<String, Object?> payload = _payloadOf(item);
    final Object? path = payload['videoPath'];
    final Object? spec = payload['spec'];
    if (path is! String ||
        !isSyncableOnlineVideo(bookUid: item.key, videoPath: path) ||
        (spec != null &&
            (spec is! String || spec.length > kStreamVideoSpecMaxChars * 4))) {
      throw const FormatException('bad online video entry');
    }
    final String? streamSpec = spec is String ? spec : null;
    final VideoAdmitted admitted =
        (await VideoLibraryIntake(_db).admitRemoteReferences(
          <RemoteVideoReferenceAdmission>[
            RemoteVideoReferenceAdmission(
              path: path,
              identity: VideoUidIdentity(item.key),
              prepare: videoRowDraft(
                VideoRowDraft(
                  title: item.title.isEmpty ? item.key : item.title,
                  fields: VideoBooksCompanion(
                    streamSpecJson: Value<String?>(streamSpec),
                    importedAt: Value<int?>(item.addedAt),
                  ),
                ),
              ),
            ),
          ],
        )).single.admittedOrThrow;
    if (!admitted.isNew) return false;
    final String uid = admitted.bookUid;
    followUps.add(() => _backfillVideoCover(uid, path, streamSpec));
    return true;
  }

  /// 封面尽力而为：在线视频源取作品缩略图，YouTube 取视频缩略图；媒体服务器的
  /// 图要带凭据现算，留给播放 / 刮削按本机配置补。
  Future<void> _backfillVideoCover(
    String bookUid,
    String path,
    String? spec,
  ) async {
    try {
      final Directory coversDir = await _videoCoversDir();
      if (isAnimeSourceVideoPath(path)) {
        final String? url = AnimeSourceBookSpec.tryParse(spec)?.anime.coverUrl;
        if (url == null || url.isEmpty) return;
        final VideoBookRow? row = await _db.getVideoBookByBookUid(bookUid);
        if (row == null ||
            (rootRegistry.tryResolveNullable(row.coverPath)?.isNotEmpty ??
                false)) {
          return;
        }
        final String? cover = await downloadVideoCoverToPath(
          coverUrl: url,
          outputPath: p.join(coversDir.path, videoCoverFileName(bookUid)),
        );
        if (cover != null) {
          await _db.updateVideoBookCover(bookUid, rootRegistry.toStored(cover));
        }
        return;
      }
      if (isSyncableStreamVideo(bookUid: bookUid, videoPath: path)) {
        await backfillStreamVideoThumbnailCover(
          _db,
          bookUid: bookUid,
          url: path,
          coversDir: coversDir,
        );
      }
    } catch (e) {
      debugPrint('[OnlineLibraryApplier] cover "$bookUid": $e');
    }
  }

  /// 音乐曲目整行 LWW。本机没有、对端也不在曲库里的行（只被对端歌单引用过）不建。
  Future<bool> _applyMusic(OnlineLibraryItem item, int nowMs) async {
    final MusicRemoteTrackRow remote = MusicRemoteTrackRow.fromJson(
      _payloadOf(item),
    );
    if (remote.trackUid != item.key) {
      throw const FormatException('bad music track entry');
    }
    final MusicRemoteTrackRow? local = await _db.getMusicRemoteTrack(item.key);
    if (local == null) {
      if (remote.libraryAddedAt == null) return false;
      await _db
          .into(_db.musicRemoteTracks)
          .insert(
            remote.copyWith(
              updatedAt: capFutureSyncStamp(remote.updatedAt, nowMs: nowMs),
            ),
          );
      return true;
    }
    // 对端严格新于本机才落地，两侧毒戳按 0、落地戳截到未来余量内（BUG-3367）。
    if (!syncStampNewer(remote.updatedAt, local.updatedAt, nowMs: nowMs)) {
      return false;
    }
    await _db
        .into(_db.musicRemoteTracks)
        // toCompanion(false)：显式写 null（移出音乐库 = libraryAddedAt 置空），
        // 数据类直插会把 null 当「不改」。
        .insertOnConflictUpdate(
          remote
              .copyWith(
                createdAt: local.createdAt,
                updatedAt: capFutureSyncStamp(remote.updatedAt, nowMs: nowMs),
              )
              .toCompanion(false),
        );
    return true;
  }
}

/// 媒体服务器剧集分集跨端去重槽位键（见 `OnlineLibraryApplier.apply`）。
typedef _MediaServerSyncSlotKey = ({
  String serverId,
  String workId,
  MediaServerEpisodeSlot slot,
});

/// app 当互联 host 时的本机参与方（装进 `LocalLibraryHostService`）。
class AppOnlineLibraryParticipant implements OnlineLibraryParticipant {
  AppOnlineLibraryParticipant(
    FushiDatabase Function() database, {
    OnlineLibraryApplier? applier,
  }) : _database = database,
       _fixedApplier = applier;

  /// 每次现取连接（互联 host 长活，库会换代）。
  final FushiDatabase Function() _database;
  FushiDatabase get _db => _database();
  final OnlineLibraryApplier? _fixedApplier;
  OnlineLibraryApplier get _applier =>
      _fixedApplier ?? OnlineLibraryApplier(_db);

  @override
  Future<String> onlineLibraryDeviceId() =>
      SyncRepository(_db).getOrCreateDeviceId();

  @override
  Future<OnlineLibraryManifest> loadLocalOnlineLibraryManifest() async =>
      buildLocalOnlineLibraryManifest(
        _db,
        deviceId: await onlineLibraryDeviceId(),
      );

  @override
  Future<int> applyOnlineLibraryManifests(
    List<OnlineLibraryManifest> manifests,
  ) async {
    final OnlineLibraryApplyResult result = await _applier.apply(
      manifests,
      ownDeviceId: await onlineLibraryDeviceId(),
    );
    for (final String error in result.errors) {
      debugPrint('[OnlineLibrary] host apply: $error');
    }
    // 封面要联网：不占着同步状态锁（host 端调用方持锁），放到后台尽力而为。
    unawaited(runCoverFollowUps(result.followUps));
    return result.changed;
  }
}

/// 跑落地后要联网的封面收尾（各自已吞错）：时间全花在等外网，几张一起等，不逐张排队。
Future<void> runCoverFollowUps(List<Future<void> Function()> followUps) =>
    runBoundedTasks<Future<void> Function()>(
      followUps,
      maxConcurrent: kCoverFollowUpConcurrency,
      task: (Future<void> Function() job) => job(),
    );

/// [runCoverFollowUps] 同时在途的张数。
const int kCoverFollowUpConcurrency = 6;

Future<List<EpubBookRow>> _onlineBookRows(FushiDatabase db) =>
    (db.select(db.epubBooks)..where(
          ($EpubBooksTable t) =>
              t.sourceMetadata.like('%${OnlineMangaLibraryEntry.marker}%') |
              t.sourceMetadata.like(
                '%${OnlineMangaLibraryEntry.legacyMihonMarker}%',
              ) |
              t.sourceMetadata.like('%$kLnReaderOnlineBookMarker%'),
        ))
        .get();

/// 视频路径是 URL 的行（在线源 / 网络来源）。库内形态里受管根 `fushi-root://` 也带
/// `://`，先排除；来源形态 `fushi-src://` 留着（网络来源的行就是它），由调用方按解析后的
/// 本机值再判。
Future<List<VideoBookRow>> _networkVideoRows(FushiDatabase db) =>
    (db.select(db.videoBookEntries)..where(
          (VideoBookEntries t) =>
              t.videoPath.like('%://%') &
              t.videoPath.like('${StoredPath.rootPrefix}%').not(),
        ))
        .get();

OnlineLibraryItem? _mangaItemOf(EpubBookRow row) {
  final OnlineMangaLibraryEntry? entry = OnlineMangaLibraryEntry.tryParse(
    row.sourceMetadata,
  );
  if (entry == null || !isSyncableOnlineMangaRuntime(entry.runtime)) {
    return null;
  }
  return OnlineLibraryItem(
    kind: OnlineLibraryItemKind.manga,
    key: onlineMangaBookKeyOf(entry),
    title: row.title,
    addedAt: row.importedAt,
    payloadJson: jsonEncode(<String, Object?>{
      'entry': entry
          .copyWith(
            chapters: const <OnlineMangaChapter>[],
            clearCurrentChapter: true,
          )
          .toJson(),
      if (row.uid.isNotEmpty) 'uid': row.uid,
      if (row.author != null) 'author': row.author,
    }),
  );
}

OnlineLibraryItem? _novelItemOf(EpubBookRow row) {
  if (!isLnReaderOnlineBookMetadata(row.sourceMetadata)) return null;
  final LnReaderOnlineBookDescriptor? descriptor =
      LnReaderOnlineBookDescriptor.tryParse(row.sourceMetadata);
  if (descriptor == null || descriptor.chapters.isEmpty) return null;
  return OnlineLibraryItem(
    kind: OnlineLibraryItemKind.novel,
    key: onlineNovelItemKey(descriptor.pluginId, descriptor.novelPath),
    title: row.title,
    addedAt: row.importedAt,
    payloadJson: jsonEncode(<String, Object?>{
      'descriptor': jsonDecode(descriptor.encode()),
      if (row.language != null) 'language': row.language,
    }),
  );
}

/// 本机已有哪些条目（按 DB 判，不按清单：下载成本地视频的在线集、描述符坏了的书
/// 都不在清单里，但同一身份的行在，不能再建一条）。
class _LocalPresence {
  _LocalPresence(this._bookKeys, this._videoUids, this._novelKeys);

  final Set<String> _bookKeys;
  final Set<String> _videoUids;
  final Set<String> _novelKeys;

  static Future<_LocalPresence> load(FushiDatabase db) async {
    final Set<String> bookKeys = <String>{
      for (final TypedResult r in await (db.selectOnly(
        db.epubBooks,
      )..addColumns(<Expression<Object>>[db.epubBooks.bookKey])).get())
        r.read(db.epubBooks.bookKey)!,
    };
    final Set<String> videoUids = <String>{
      for (final TypedResult r in await (db.selectOnly(
        db.videoBooks,
      )..addColumns(<Expression<Object>>[db.videoBooks.bookUid])).get())
        r.read(db.videoBooks.bookUid)!,
    };
    final Set<String> novelKeys = <String>{};
    for (final EpubBookRow row in await _onlineBookRows(db)) {
      final LnReaderOnlineBookDescriptor? d =
          LnReaderOnlineBookDescriptor.tryParse(row.sourceMetadata);
      if (d != null) novelKeys.add(onlineNovelItemKey(d.pluginId, d.novelPath));
    }
    return _LocalPresence(bookKeys, videoUids, novelKeys);
  }

  bool contains(OnlineLibraryItem item) => switch (item.kind) {
    OnlineLibraryItemKind.manga => _bookKeys.contains(item.key),
    OnlineLibraryItemKind.video => _videoUids.contains(item.key),
    OnlineLibraryItemKind.novel => _novelKeys.contains(item.key),
    OnlineLibraryItemKind.music => false,
  };

  void add(OnlineLibraryItem item) {
    switch (item.kind) {
      case OnlineLibraryItemKind.manga:
        _bookKeys.add(item.key);
      case OnlineLibraryItemKind.video:
        _videoUids.add(item.key);
      case OnlineLibraryItemKind.novel:
        _novelKeys.add(item.key);
      case OnlineLibraryItemKind.music:
        break;
    }
  }
}
