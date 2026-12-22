// 作品级「NSFW」标记的读取口径（`media_nsfw_flags`，v156；拍板台 w04vrhUAaX）。
//
// NSFW 只管**显示**：「模糊 NSFW 封面」开着时封面消费端打模糊，「制卡图片也模糊」
// 开着时从它制的卡用模糊图。与私密（`media_privacy.dart`，管出站）互不蕴含。
//
// 判定口径（与私密同形）：
// - 书 / 漫画 / 在线漫画 / 在线小说（epub_books 行）：本书被标，或它所在的任一合集被标；
// - 字幕书 / 有声书（srt_books）：本书被标，或它所在的任一合集被标；
// - 视频文件：本集被标，或它所在的任一合集被标；
// - 合集：合集自己被标；
// - 游戏：所在的任一合集被标（游戏自己的成人向标记在 `GalgameCustomData.nsfw` /
//   刮削 `metadata.nsfw`，由调用方并入，见 app 端 `GalgameEntry.isNsfw`）；
// - 音乐专辑：专辑自己被标（专辑不进合集；DLsite 资料认出 R-18 作品时默认标上）。

import 'package:collection/collection.dart';
import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/music/server/music_server.dart'
    show parseFushiHostMusicCoverPath, parseMusicHostCoverRef;

/// 一次性读出的 NSFW 标记快照（几次批查）。只读，读完不随库变化——app 端按表变更
/// 重新加载。
class MediaNsfwSnapshot {
  MediaNsfwSnapshot._({
    required Set<String> books,
    required Set<String> srtBooks,
    required Set<String> videos,
    required Set<int> collections,
    required Map<String, Set<int>> collectionsOfEntry,
    required Set<String> musicAlbums,
    required Set<String> musicCoverSources,
  }) : _books = books,
       _srtBooks = srtBooks,
       _videos = videos,
       _musicAlbums = musicAlbums,
       _musicCoverSources = musicCoverSources,
       _collections = collections,
       _collectionsOfEntry = collectionsOfEntry;

  /// 没有任何 NSFW 标记（测试 / 未接库的调用方用）。
  static final MediaNsfwSnapshot none = MediaNsfwSnapshot._(
    books: const <String>{},
    srtBooks: const <String>{},
    videos: const <String>{},
    collections: const <int>{},
    collectionsOfEntry: const <String, Set<int>>{},
    musicAlbums: const <String>{},
    musicCoverSources: const <String>{},
  );

  static Future<MediaNsfwSnapshot> load(FushiDatabase db) async {
    final Set<int> collections = <int>{
      for (final String k in await db.nsfwEntryKeys(TagHostKind.collection))
        ?collectionIdOfTagEntryKey(k),
    };
    final Map<String, Set<int>> collectionsOfEntry = <String, Set<int>>{};
    final Set<String> books = await db.nsfwEntryKeys(TagHostKind.epub);
    if (collections.isNotEmpty) {
      // v83 起 EPUB 合集成员键是 `epub_books.uid`（旧行仍可能是 bookKey），判定按
      // bookKey 问：成员键先归一到 bookKey（同 MediaPrivacySnapshot）。
      final Map<String, String> bookKeyByUid = <String, String>{
        for (final TypedResult r
            in await (db.selectOnly(db.epubBooks)..addColumns(
                  <Expression<Object>>[db.epubBooks.uid, db.epubBooks.bookKey],
                ))
                .get())
          if (r.read(db.epubBooks.uid) case final String uid
              when uid.isNotEmpty)
            uid: r.read(db.epubBooks.bookKey)!,
      };
      for (final MediaCollectionItemRow item in await (db.select(
        db.mediaCollectionItems,
      )..where((t) => t.collectionId.isIn(collections))).get()) {
        final String entryKey = item.mediaType == MediaKind.epub.dbValue
            ? (bookKeyByUid[item.entryKey] ?? item.entryKey)
            : item.entryKey;
        // 归一后的 bookKey 与原始成员键（uid）都登记：书架按 bookKey 问，合集详情
        // 页按成员行的 entryKey（uid）问，两种都认。
        for (final String key in <String>{entryKey, item.entryKey}) {
          (collectionsOfEntry[_memberKey(item.mediaType, key)] ??= <int>{}).add(
            item.collectionId,
          );
        }
      }
    }
    // 被标的书也按 uid 登记（同上：合集成员行的 entryKey 是 uid）。
    final Set<String> bookUids = books.isEmpty
        ? const <String>{}
        : <String>{
            for (final TypedResult r
                in await (db.selectOnly(db.epubBooks)
                      ..addColumns(<Expression<Object>>[db.epubBooks.uid])
                      ..where(db.epubBooks.bookKey.isIn(books)))
                    .get())
              if (r.read(db.epubBooks.uid) case final String uid
                  when uid.isNotEmpty)
                uid,
          };
    final Set<String> musicAlbums = await db.nsfwEntryKeys(
      TagHostKind.musicAlbum,
    );
    return MediaNsfwSnapshot._(
      books: <String>{...books, ...bookUids},
      srtBooks: await db.nsfwEntryKeys(TagHostKind.srt),
      videos: await db.nsfwEntryKeys(TagHostKind.video),
      collections: collections,
      collectionsOfEntry: collectionsOfEntry,
      musicAlbums: musicAlbums,
      musicCoverSources: await _musicCoverSourcesOf(db, musicAlbums),
    );
  }

  /// NSFW 专辑的封面图源：专辑封面文件（目录 / 缓存 / DLsite 主图 / 服务器地址）与
  /// 专辑下全部曲目的音频路径（内嵌封面从它们读）。音乐封面按图源画，判定也按图源。
  static Future<Set<String>> _musicCoverSourcesOf(
    FushiDatabase db,
    Set<String> albumUids,
  ) async {
    if (albumUids.isEmpty) return const <String>{};
    return <String>{
      for (final TypedResult r
          in await (db.selectOnly(db.musicAlbums)
                ..addColumns(<Expression<Object>>[db.musicAlbums.coverPath])
                ..where(db.musicAlbums.albumUid.isIn(albumUids)))
              .get())
        if (rootRegistry.tryResolveNullable(
              r.readWithConverter<StoredPath?, String>(
                db.musicAlbums.coverPath,
              ),
            )
            case final String path when path.isNotEmpty)
          path,
      for (final TypedResult r
          in await (db.selectOnly(db.musicTracks)
                ..addColumns(<Expression<Object>>[db.musicTracks.path])
                ..where(db.musicTracks.albumUid.isIn(albumUids)))
              .get())
        if (rootRegistry.tryResolveNullable(
              r.readWithConverter<StoredPath, String>(db.musicTracks.path),
            )
            case final String path when path.isNotEmpty)
          path,
    };
  }

  final Set<String> _books;
  final Set<String> _srtBooks;
  final Set<String> _videos;
  final Set<String> _musicAlbums;
  final Set<String> _musicCoverSources;
  final Set<int> _collections;

  /// `mediaType|entryKey` → 它所在的 NSFW 合集 id（只收 NSFW 合集的成员）。
  final Map<String, Set<int>> _collectionsOfEntry;

  static String _memberKey(String mediaType, String entryKey) =>
      '$mediaType|$entryKey';

  bool get isEmpty =>
      _books.isEmpty &&
      _srtBooks.isEmpty &&
      _videos.isEmpty &&
      _musicAlbums.isEmpty &&
      _collections.isEmpty;

  bool _inNsfwCollection(String mediaType, String entryKey) =>
      _collectionsOfEntry.containsKey(_memberKey(mediaType, entryKey));

  bool isCollectionNsfw(int collectionId) =>
      _collections.contains(collectionId);

  /// [bookKey] 也可以是 `epub_books.uid`（合集成员行的键），两种都认。
  bool isBookNsfw(String bookKey) =>
      _books.contains(bookKey) ||
      _inNsfwCollection(MediaKind.epub.dbValue, bookKey);

  bool isSrtBookNsfw(String uid) =>
      _srtBooks.contains(uid) || _inNsfwCollection(MediaKind.srt.dbValue, uid);

  bool isVideoNsfw(String bookUid) =>
      _videos.contains(bookUid) ||
      _inNsfwCollection(MediaKind.video.dbValue, bookUid);

  /// 音乐专辑只看自己的标记（专辑不进合集）。
  bool isMusicAlbumNsfw(String albumUid) => _musicAlbums.contains(albumUid);

  /// 一张音乐封面（[coverPath] 封面文件 / 地址，或从 [embeddedFromPath] 音频文件读的
  /// 内嵌封面）是否属于 NSFW 专辑。
  ///
  /// 互联设备上的封面不在本机曲库表里，按占位地址认：host 标了 NSFW（引用上带记号），或本机
  /// 把同一张专辑（两端 uid 一致）标了 NSFW——旧版本 host 不给标记时靠后一条。
  bool isMusicCoverNsfw({String? coverPath, String? embeddedFromPath}) {
    if (coverPath != null) {
      if (_musicCoverSources.contains(coverPath)) return true;
      final String? hostRef = parseFushiHostMusicCoverPath(coverPath)?.trackUid;
      if (hostRef != null) {
        final (:String? albumUid, trackUid: _, :bool nsfw) =
            parseMusicHostCoverRef(hostRef);
        if (nsfw || (albumUid != null && isMusicAlbumNsfw(albumUid))) {
          return true;
        }
      }
    }
    return embeddedFromPath != null &&
        _musicCoverSources.contains(embeddedFromPath);
  }

  /// 一首曲目 / 一张专辑的封面要不要按 NSFW 处理：所在专辑（[albumUid]）被标
  /// NSFW，或封面图源（[coverPath] / [embeddedFromPath]）属于 NSFW 专辑。服务器 /
  /// 插件曲目的专辑 uid 不在曲库表里，只能靠图源认。音乐的所有 NSFW 消费端（系统
  /// 媒体卡、侧栏速览）都问这一处，口径不分叉。
  bool isMusicItemNsfw({
    String? albumUid,
    String? coverPath,
    String? embeddedFromPath,
  }) =>
      (albumUid != null && isMusicAlbumNsfw(albumUid)) ||
      isMusicCoverNsfw(
        coverPath: coverPath,
        embeddedFromPath: embeddedFromPath,
      );

  static const DeepCollectionEquality _deep = DeepCollectionEquality();

  /// 内容相同（各宿主的标记与合集继承都一样）。app 端按表变更重读后用它判断要不要
  /// 广播新快照。
  bool sameAs(MediaNsfwSnapshot other) =>
      identical(this, other) ||
      (_deep.equals(_books, other._books) &&
          _deep.equals(_srtBooks, other._srtBooks) &&
          _deep.equals(_videos, other._videos) &&
          _deep.equals(_musicAlbums, other._musicAlbums) &&
          _deep.equals(_musicCoverSources, other._musicCoverSources) &&
          _deep.equals(_collections, other._collections) &&
          _deep.equals(_collectionsOfEntry, other._collectionsOfEntry));

  /// 游戏只看合集继承；游戏自己的成人向标记由调用方并入。
  bool isGameInNsfwCollection(String gameId) =>
      _inNsfwCollection(MediaKind.game.dbValue, gameId);

  /// 按标签宿主种类问（对话框 / 通用消费端用）。
  bool isNsfw(TagHostKind kind, String entryKey) => switch (kind) {
    TagHostKind.epub => isBookNsfw(entryKey),
    TagHostKind.srt => isSrtBookNsfw(entryKey),
    TagHostKind.video => isVideoNsfw(entryKey),
    TagHostKind.game => isGameInNsfwCollection(entryKey),
    TagHostKind.collection => switch (collectionIdOfTagEntryKey(entryKey)) {
      final int id => isCollectionNsfw(id),
      null => false,
    },
    TagHostKind.musicAlbum => isMusicAlbumNsfw(entryKey),
  };
}

/// [kind] / [entryKey] 宿主所在的、被标成 NSFW 的合集（按名字排序）。NSFW 开关用它
/// 说明「这部作品因所在合集 NSFW 而 NSFW」——只能到合集里取消。合集本身与音乐专辑
/// （不进合集）恒空。
/// EPUB 成员键 v83 起是 uid、旧行仍是 bookKey，两种都认。
Future<List<MediaCollectionRow>> nsfwCollectionsContaining(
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
  final Set<String> nsfwIds = await db.nsfwEntryKeys(TagHostKind.collection);
  if (nsfwIds.isEmpty) return const <MediaCollectionRow>[];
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
    if (!nsfwIds.contains(collectionTagEntryKey(item.collectionId))) continue;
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

/// 单个宿主的**有效** NSFW（自己被标，或所在任一 NSFW 合集），与
/// [MediaNsfwSnapshot.isNsfw] 同一口径、只查这一个宿主（制卡这类一次性判定用，
/// 不必读整张快照）。游戏自己的成人向标记不在这里，由调用方并入。
Future<bool> isMediaNsfwEffective(
  FushiDatabase db,
  TagHostKind kind,
  String entryKey,
) async {
  if (await db.isMediaNsfw(kind, entryKey)) return true;
  return (await nsfwCollectionsContaining(db, kind, entryKey)).isNotEmpty;
}
