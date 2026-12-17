// 作品级「私密」标记的读取口径（`media_privacy_flags`，v122）。
//
// 私密作品不进公开 / 绑定用户外部账户的出站路径：不上传排行榜（[buildLocalShelf]
// 跳过，已上传过的由书架同步自动从服务端删除），不推 Bangumi 进度、也不拿它的标题
// 去 Bangumi 搜自动映射（`MediaTrackingService`），不发 Discord 动态（`presence/`
// 的 Discord Rich Presence，被拦时立刻清空状态）。每日总字数只是「日期 → 字数」不带
// 作品身份，照常计入。**不**管的范围：互联（自己配对的设备照常看得到、标记本身也搭
// 标签清单同步过去）、备份 / 云盘、匿名元数据刮削请求、用户主动提交的反馈与日志。
//
// 判定口径（宁可多藏）：
// - 书 / 漫画 / 在线漫画 / 在线小说（epub_books 行）：本书被标，或它所在的任一合集被标；
// - 视频文件：本集被标，或它所在的任一合集被标；
// - 视频作品单元 / 合集级追踪：合集被标，或单元里任一集是私密的；
// - 游戏：本游戏被标，或它所在的任一合集被标（游戏也能加入合集）。
// - 字幕书 / 有声书（srt_books）：本书被标，或它所在的任一合集被标；按 uid 问，自身
//   或所在合集被标的也按它的 bookKey 认（收藏 / 统计 / 制卡行的来源键是 bookKey）。
//   配对字幕书与 EPUB 共用 bookKey、是同一本书：字幕书卡标了私密，按 bookKey 问的书
//   （[isBookPrivate]：排行榜 / Bangumi / 年度总结）也一并私密，宁可多藏。
// - 音乐：专辑只看专辑自己的标记（专辑不进合集）；曲目 = 所在专辑私密，或来自隐私
//   音乐来源（散曲没有专辑，只能靠来源级私密管）。
// - 所有宿主种类都有「私密」一级（拍板 pr4659：私密是所有种类都有的）：从前字幕书与
//   音乐专辑没有出站路径、只有「公开 / 上锁」两级，Discord 动态与年度总结是它们的
//   出站路径。
// - 隐私来源（`media_sources.is_private`，v140）：扫描根开了隐私开关，它产出的书 /
//   漫画（epub_books.source_id）与视频文件（video_books.source_id）一律当作被标——
//   与作品级标记同一口径，下游（排行榜 / Bangumi）不用各自再判来源。移除来源时
//   这些条目会被逐一补上作品级标记（`deleteMediaSource`），不会因此变回公开。
// - 上锁（`media_locked_flags`，v171，`media_lock.dart`）：作品隐私分级里上锁高于
//   私密、蕴含私密——上锁的书 / 字幕书 / 视频 / 游戏 / 合集 / 音乐专辑在这里一律当作
//   被标私密，下游（排行榜 / Bangumi / Discord 动态）不用另判上锁。

import 'dart:math' as math;

import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/privacy/music_plugin_privacy.dart';

/// 一次性读出的私密标记快照（几次批查，库规模几千行量级）。只读，读完不随库变化。
class MediaPrivacySnapshot {
  MediaPrivacySnapshot._({
    required Set<String> books,
    required Set<String> videos,
    required Set<int> collections,
    required Set<String> games,
    required Set<String> srtBooks,
    required Set<String> srtBookKeys,
    required Set<String> musicAlbums,
    required Set<String> musicTracks,
    required Map<String, Set<int>> collectionsOfEntry,
    required Set<int> collectionsWithPrivateVideo,
  }) : _books = books,
       _videos = videos,
       _collections = collections,
       _games = games,
       _srtBooks = srtBooks,
       _srtBookKeys = srtBookKeys,
       _musicAlbums = musicAlbums,
       _musicTracks = musicTracks,
       _collectionsOfEntry = collectionsOfEntry,
       _collectionsWithPrivateVideo = collectionsWithPrivateVideo;

  /// 没有任何私密标记（测试 / 未接库的调用方用）。
  static final MediaPrivacySnapshot none = MediaPrivacySnapshot._(
    books: const <String>{},
    videos: const <String>{},
    collections: const <int>{},
    games: const <String>{},
    srtBooks: const <String>{},
    srtBookKeys: const <String>{},
    musicAlbums: const <String>{},
    musicTracks: const <String>{},
    collectionsOfEntry: const <String, Set<int>>{},
    collectionsWithPrivateVideo: const <int>{},
  );

  static Future<MediaPrivacySnapshot> load(FushiDatabase db) async {
    final Set<int> privateSources = await db.privateMediaSourceIds();
    final Set<String> books = await _privateOrLocked(db, TagHostKind.epub);
    final Set<String> videos = await _privateOrLocked(db, TagHostKind.video);
    final Set<String> srtUids = await _privateOrLocked(db, TagHostKind.srt);
    if (privateSources.isNotEmpty) {
      books.addAll(
        await (db.selectOnly(db.epubBooks)
              ..addColumns(<Expression<Object>>[db.epubBooks.bookKey])
              ..where(db.epubBooks.sourceId.isIn(privateSources)))
            .map((TypedResult r) => r.read(db.epubBooks.bookKey)!)
            .get(),
      );
      videos.addAll(
        await (db.selectOnly(db.videoBooks)
              ..addColumns(<Expression<Object>>[db.videoBooks.bookUid])
              ..where(db.videoBooks.sourceId.isIn(privateSources)))
            .map((TypedResult r) => r.read(db.videoBooks.bookUid)!)
            .get(),
      );
    }
    final Set<int> collections = <int>{
      for (final String k in await _privateOrLocked(db, TagHostKind.collection))
        ?collectionIdOfTagEntryKey(k),
    };
    // 只有私密 / 上锁合集的成员影响判定（[_inPrivateCollection] 只问这些合集），
    // 只读它们的成员行，同 [MediaLockSnapshot.load]。从前每次整表读合集成员：媒体
    // 服务器镜像的播放列表成员可达数万行，追踪补发一轮要读好几次，启动期间整段掉帧。
    final Map<String, Set<int>> collectionsOfEntry = <String, Set<int>>{};
    // 私密的视频文件：自身被标（含隐私来源），或在私密合集里。
    final Set<String> privateVideoUids = <String>{...videos};
    // 在私密合集里的字幕书 uid（下面补登 bookKey 别名用）。
    final Set<String> collectionSrtUids = <String>{};
    if (collections.isNotEmpty) {
      final List<MediaCollectionItemRow> items = await (db.select(
        db.mediaCollectionItems,
      )..where((t) => t.collectionId.isIn(collections))).get();
      // v83 起 EPUB 合集成员键是 `epub_books.uid`（旧行仍可能是 bookKey），而私密
      // 判定与排行榜 / 追踪都按 bookKey 问：成员键先归一到 bookKey，否则私密合集里
      // 的书一本都命不中（fail-open）。
      final Map<String, String> bookKeyByUid =
          items.any(
            (MediaCollectionItemRow i) => i.mediaType == MediaKind.epub.dbValue,
          )
          ? <String, String>{
              for (final TypedResult r
                  in await (db.selectOnly(db.epubBooks)
                        ..addColumns(<Expression<Object>>[
                          db.epubBooks.uid,
                          db.epubBooks.bookKey,
                        ]))
                      .get())
                if (r.read(db.epubBooks.uid) case final String uid
                    when uid.isNotEmpty)
                  uid: r.read(db.epubBooks.bookKey)!,
            }
          : const <String, String>{};
      for (final MediaCollectionItemRow item in items) {
        final String entryKey = item.mediaType == MediaKind.epub.dbValue
            ? (bookKeyByUid[item.entryKey] ?? item.entryKey)
            : item.entryKey;
        (collectionsOfEntry[_memberKey(item.mediaType, entryKey)] ??= <int>{})
            .add(item.collectionId);
        if (item.mediaType == MediaKind.video.dbValue) {
          privateVideoUids.add(item.entryKey);
        } else if (item.mediaType == MediaKind.srt.dbValue) {
          collectionSrtUids.add(item.entryKey);
        }
      }
    }
    // 字幕书：标记与合集成员键都是 uid，收藏 / 统计 / 制卡行的来源键却是 bookKey
    // （与 EPUB 共享 `hoshi://book/` 身份）——私密的字幕书按 bookKey 问也要认，同
    // [MediaLockSnapshot] 的字幕书登记。
    final Set<String> srtBooks = <String>{...srtUids};
    // 私密字幕书（自身或所在合集）的 bookKey：按 bookKey 问「书」时也认（配对字幕书与
    // EPUB 是同一本书）。
    final Set<String> srtBookKeys = <String>{};
    final Set<String> srtLookup = <String>{...srtUids, ...collectionSrtUids};
    final List<String> srtList = srtLookup.toList();
    for (int i = 0; i < srtList.length; i += 500) {
      for (final TypedResult r
          in await (db.selectOnly(db.srtBooks)
                ..addColumns(<Expression<Object>>[
                  db.srtBooks.uid,
                  db.srtBooks.bookKey,
                ])
                ..where(
                  db.srtBooks.uid.isIn(
                    srtList.sublist(i, math.min(i + 500, srtList.length)),
                  ),
                ))
              .get()) {
        final String uid = r.read(db.srtBooks.uid)!;
        final String bookKey = r.read(db.srtBooks.bookKey) ?? '';
        if (bookKey.isEmpty) continue;
        if (srtUids.contains(uid)) {
          srtBooks.add(bookKey);
          srtBookKeys.add(bookKey);
        }
        if (collectionsOfEntry[_memberKey(MediaKind.srt.dbValue, uid)]
            case final Set<int> ids) {
          srtBookKeys.add(bookKey);
          (collectionsOfEntry[_memberKey(MediaKind.srt.dbValue, bookKey)] ??=
                  <int>{})
              .addAll(ids);
        }
      }
    }
    // 合集级视频追踪要问「任一视频成员私密」：只取含私密视频的合集 id（隐私来源
    // 可能带上千部视频，按块查，免得撞 SQLite 变量上限）。
    final Set<int> collectionsWithPrivateVideo = <int>{};
    final List<String> privateVideoList = privateVideoUids.toList();
    for (int i = 0; i < privateVideoList.length; i += 500) {
      final List<String> chunk = privateVideoList.sublist(
        i,
        math.min(i + 500, privateVideoList.length),
      );
      collectionsWithPrivateVideo.addAll(
        await (db.selectOnly(db.mediaCollectionItems, distinct: true)
              ..addColumns(<Expression<Object>>[
                db.mediaCollectionItems.collectionId,
              ])
              ..where(
                db.mediaCollectionItems.mediaType.equals(
                      MediaKind.video.dbValue,
                    ) &
                    db.mediaCollectionItems.entryKey.isIn(chunk),
              ))
            .map(
              (TypedResult r) => r.read(db.mediaCollectionItems.collectionId)!,
            )
            .get(),
      );
    }
    // 音乐：私密 / 上锁专辑的曲目，加上隐私音乐来源的曲目（散曲只能靠来源管）。
    final Set<String> musicAlbums = await _privateOrLocked(
      db,
      TagHostKind.musicAlbum,
    );
    final Set<String> musicTracks = <String>{};
    final List<String> albumList = musicAlbums.toList();
    for (int i = 0; i < albumList.length; i += 500) {
      musicTracks.addAll(
        await (db.selectOnly(db.musicTracks)
              ..addColumns(<Expression<Object>>[db.musicTracks.trackUid])
              ..where(
                db.musicTracks.albumUid.isIn(
                  albumList.sublist(i, math.min(i + 500, albumList.length)),
                ),
              ))
            .map((TypedResult r) => r.read(db.musicTracks.trackUid)!)
            .get(),
      );
    }
    if (privateSources.isNotEmpty) {
      musicTracks.addAll(
        await (db.selectOnly(db.musicTracks)
              ..addColumns(<Expression<Object>>[db.musicTracks.trackUid])
              ..where(db.musicTracks.sourceId.isIn(privateSources)))
            .map((TypedResult r) => r.read(db.musicTracks.trackUid)!)
            .get(),
      );
    }
    await collectLockedPluginMusic(
      db,
      tracks: musicTracks,
      albums: musicAlbums,
    );
    return MediaPrivacySnapshot._(
      books: books,
      videos: videos,
      collections: collections,
      games: await _privateOrLocked(db, TagHostKind.game),
      srtBooks: srtBooks,
      srtBookKeys: srtBookKeys,
      musicAlbums: musicAlbums,
      musicTracks: musicTracks,
      collectionsOfEntry: collectionsOfEntry,
      collectionsWithPrivateVideo: collectionsWithPrivateVideo,
    );
  }

  /// 私密或上锁的 entryKey（上锁蕴含私密）。
  static Future<Set<String>> _privateOrLocked(
    FushiDatabase db,
    TagHostKind kind,
  ) async => <String>{
    ...await db.privateEntryKeys(kind),
    ...await db.lockedEntryKeys(kind),
  };

  final Set<String> _books;
  final Set<String> _videos;
  final Set<int> _collections;
  final Set<String> _games;

  /// 自身私密 / 上锁的字幕书：uid 与它的 bookKey 都登记。
  final Set<String> _srtBooks;

  /// 私密字幕书（自身或所在合集）的 bookKey（只 bookKey，不含 uid）。
  final Set<String> _srtBookKeys;

  /// 自身私密 / 上锁的音乐专辑 uid。
  final Set<String> _musicAlbums;

  /// 私密的音乐曲目 uid：所在专辑私密 / 上锁，或来自隐私音乐来源。
  final Set<String> _musicTracks;

  /// `mediaType|entryKey` → 它所在的**私密**合集 id（只登记私密合集的成员）。
  final Map<String, Set<int>> _collectionsOfEntry;

  /// 含私密视频成员（自身被标、隐私来源或在私密合集里）的合集 id。
  final Set<int> _collectionsWithPrivateVideo;

  static String _memberKey(String mediaType, String entryKey) =>
      '$mediaType|$entryKey';

  bool get isEmpty =>
      _books.isEmpty &&
      _videos.isEmpty &&
      _collections.isEmpty &&
      _games.isEmpty &&
      _srtBooks.isEmpty &&
      _musicAlbums.isEmpty &&
      _musicTracks.isEmpty;

  bool _inPrivateCollection(String mediaType, String entryKey) =>
      (_collectionsOfEntry[_memberKey(mediaType, entryKey)] ?? const <int>{})
          .any(_collections.contains);

  bool isCollectionPrivate(int collectionId) =>
      _collections.contains(collectionId);

  /// 书（按 bookKey）：本书被标 / 在私密合集 / 来自隐私来源，或同 bookKey 的字幕书私密
  /// （配对字幕书与 EPUB 是同一本书，见文件头）。
  bool isBookPrivate(String bookKey) =>
      _books.contains(bookKey) ||
      _inPrivateCollection(MediaKind.epub.dbValue, bookKey) ||
      _srtBookKeys.contains(bookKey);

  bool isVideoPrivate(String bookUid) =>
      _videos.contains(bookUid) ||
      _inPrivateCollection(MediaKind.video.dbValue, bookUid);

  /// 视频作品单元（[collectionId] 为单元所属合集，按文件成单元时为 null）。
  bool isVideoUnitPrivate(Iterable<String> memberUids, {int? collectionId}) =>
      (collectionId != null && _collections.contains(collectionId)) ||
      memberUids.any(isVideoPrivate);

  /// 合集级视频追踪：合集被标，或任一视频成员是私密的。
  bool isVideoCollectionPrivate(int collectionId) =>
      _collections.contains(collectionId) ||
      _collectionsWithPrivateVideo.contains(collectionId);

  bool isGamePrivate(String gameId) =>
      _games.contains(gameId) ||
      _inPrivateCollection(MediaKind.game.dbValue, gameId);

  /// 活动域作品（统计事实 / 学习会话的 `mediaKind` + `mediaKey`）是否私密。空 key 不
  /// 对应任何作品。音乐的 key 是曲目 uid（[isMusicTrackPrivate]）。
  bool isActivityMediaPrivate(ActivityMediaKind kind, String mediaKey) {
    if (mediaKey.isEmpty) return false;
    return switch (kind) {
      ActivityMediaKind.book => isBookPrivate(mediaKey),
      ActivityMediaKind.video => isVideoPrivate(mediaKey),
      ActivityMediaKind.game => isGamePrivate(mediaKey),
      ActivityMediaKind.music => isMusicTrackPrivate(mediaKey),
    };
  }

  /// 字幕书 / 有声书（[uid] 是 `srt_books.uid`；按它的 bookKey 问也认）：本书被标，
  /// 或它所在的任一合集被标。
  bool isSrtBookPrivate(String uid) =>
      _srtBooks.contains(uid) ||
      _inPrivateCollection(MediaKind.srt.dbValue, uid);

  /// 音乐专辑只看自己的标记（专辑不进合集）。
  bool isMusicAlbumPrivate(String albumUid) => _musicAlbums.contains(albumUid);

  /// 音乐曲目：所在专辑私密 / 上锁，或来自隐私音乐来源。
  bool isMusicTrackPrivate(String trackUid) => _musicTracks.contains(trackUid);
}

/// [kind] / [entryKey] 宿主所在的、被标成私密的合集（按名字排序）。作品级私密开关
/// 用它说明「这部作品因所在合集私密而私密」——那份私密只能到合集里取消，作品自己
/// 的开关拨不掉它。合集本身（[TagHostKind.collection]）不会再被别的合集收容，恒空。
///
/// 判定口径与 [MediaPrivacySnapshot] 相同：EPUB 成员键 v83 起是 uid、旧行仍是
/// bookKey，两种都认。
Future<List<MediaCollectionRow>> privateCollectionsContaining(
  FushiDatabase db,
  TagHostKind kind,
  String entryKey,
) async {
  final String? mediaType = switch (kind) {
    TagHostKind.epub => MediaKind.epub.dbValue,
    TagHostKind.srt => MediaKind.srt.dbValue,
    TagHostKind.video => MediaKind.video.dbValue,
    TagHostKind.game => MediaKind.game.dbValue,
    TagHostKind.collection || TagHostKind.musicAlbum => null,
  };
  if (mediaType == null) return const <MediaCollectionRow>[];
  // 上锁蕴含私密：上锁合集的成员同样「因合集而私密」。
  final Set<String> privateIds = <String>{
    ...await db.privateEntryKeys(TagHostKind.collection),
    ...await db.lockedEntryKeys(TagHostKind.collection),
  };
  if (privateIds.isEmpty) return const <MediaCollectionRow>[];
  final String? uid = kind == TagHostKind.epub
      ? await db.resolveEpubBookUid(entryKey)
      : null;
  final Set<String> memberKeys = <String>{entryKey, ?uid};
  final List<MediaCollectionItemRow> items =
      await (db.select(db.mediaCollectionItems)..where(
            (t) => t.mediaType.equals(mediaType) & t.entryKey.isIn(memberKeys),
          ))
          .get();
  final List<MediaCollectionRow> result = <MediaCollectionRow>[];
  final Set<int> seen = <int>{};
  for (final MediaCollectionItemRow item in items) {
    if (!seen.add(item.collectionId)) continue;
    if (!privateIds.contains(collectionTagEntryKey(item.collectionId))) {
      continue;
    }
    final MediaCollectionRow? row = await db.getMediaCollectionById(
      item.collectionId,
    );
    if (row != null) result.add(row);
  }
  result.sort(
    (MediaCollectionRow a, MediaCollectionRow b) => a.name.compareTo(b.name),
  );
  return result;
}

/// [kind] / [entryKey] 宿主所属的、开着隐私开关的来源库（v140 `media_sources.is_private`；
/// 没有 = null）。作品级私密开关用它说明「这部作品因所在来源库私密而私密」——那份私密
/// 只能到来源库里取消。只有书 / 漫画（epub_books）与视频文件（video_books）挂来源库。
Future<MediaSourceRow?> privateSourceLibraryContaining(
  FushiDatabase db,
  TagHostKind kind,
  String entryKey,
) async {
  final int? sourceId = switch (kind) {
    TagHostKind.epub =>
      await (db.selectOnly(db.epubBooks)
            ..addColumns(<Expression<Object>>[db.epubBooks.sourceId])
            ..where(db.epubBooks.bookKey.equals(entryKey))
            ..limit(1))
          .map((TypedResult r) => r.read(db.epubBooks.sourceId))
          .getSingleOrNull(),
    TagHostKind.video =>
      await (db.selectOnly(db.videoBooks)
            ..addColumns(<Expression<Object>>[db.videoBooks.sourceId])
            ..where(db.videoBooks.bookUid.equals(entryKey))
            ..limit(1))
          .map((TypedResult r) => r.read(db.videoBooks.sourceId))
          .getSingleOrNull(),
    // 专辑的曲目可能散在几个来源：任一曲目来自隐私来源，专辑就继承私密下限。
    TagHostKind.musicAlbum => await _privateMusicSourceOfAlbum(db, entryKey),
    // 字幕书不挂来源外键（有声书来源的正文落 epub_books）；游戏行不挂来源外键；合集
    // 不属于来源。
    TagHostKind.srt || TagHostKind.game || TagHostKind.collection => null,
  };
  if (sourceId == null) return null;
  final MediaSourceRow? source = await db.getMediaSourceById(sourceId);
  return source != null && source.isPrivate ? source : null;
}

/// [albumUid] 的曲目来自的某个隐私来源 id；没有为 null。
Future<int?> _privateMusicSourceOfAlbum(
  FushiDatabase db,
  String albumUid,
) async {
  final Set<int> privateSources = await db.privateMediaSourceIds();
  if (privateSources.isEmpty) return null;
  return (db.selectOnly(db.musicTracks)
        ..addColumns(<Expression<Object>>[db.musicTracks.sourceId])
        ..where(
          db.musicTracks.albumUid.equals(albumUid) &
              db.musicTracks.sourceId.isIn(privateSources),
        )
        ..limit(1))
      .map((TypedResult r) => r.read(db.musicTracks.sourceId))
      .getSingleOrNull();
}
