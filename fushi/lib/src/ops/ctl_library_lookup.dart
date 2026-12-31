import 'package:fushi_audio/fushi_audio_core.dart'
    show Audiobook, AudiobookRepository, SrtBook, SrtBookRepository;
import 'package:fushi_cli/fushi_cli.dart' show CtlFailure;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/audiobook/audiobook_transcribe_import_queue.dart'
    show AudiobookTranscribeJob;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_local_files.dart'
    show localVideoFileCandidates;
import 'package:fushi_engine/privacy/media_lock.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/ops/ctl_library_entries.dart';
import 'package:fushi/src/storage/storage_entity_identity.dart';

/// 控制通道 / AI 按键取作品（书、字幕书、视频、合集、曲目）的**唯一入口**：键 → 行，顺带判
/// 「上锁」。
///
/// 上锁且本次会话没解锁的作品（[MediaVisibility]）在这里就是「没有这一行」：返回 null，
/// `require*` 回与真不存在一字不差的 404——回别的话就等于说出它在库里。正文书与配对的字幕书
/// 任一上锁都算，换一种键的写法绕不过去。
///
/// `lib/src/ops/` 里不许直接调 `getEpubBook` / `findByUid` / `getByBookUid` 之类的按键读口，
/// 守卫 `ctl_library_lookup_guard_test.dart` 会红；撤销还原用 [CtlLibraryLookup.ignoringLock]。
///
/// 口径每次调用现读，实例可以长期持有；要对一批作品用同一份口径时先 [pinned]。
final class CtlLibraryLookup {
  const CtlLibraryLookup(this._db) : _fixed = null, _lockedFiles = null;

  const CtlLibraryLookup._(this._db, this._fixed, [this._lockedFiles]);

  /// 撤销还原专用：退回用户自己这边已经发生过的写入，不把作品内容给出去；动手之后又上了锁的
  /// 作品也要能还原。读取与新的写入一律不许用。
  const CtlLibraryLookup.ignoringLock(FushiDatabase db)
    : this._(db, MediaVisibility.all);

  /// 只看上锁标记、不看本次会话解没解锁：撤销要认出「动手那会儿看不见、所以没记进凭据」的
  /// 成员时用。
  static Future<CtlLibraryLookup> byMarks(FushiDatabase db) async =>
      CtlLibraryLookup._(
        db,
        MediaVisibility.fromSnapshot(await MediaLockSnapshot.load(db)),
      );

  final FushiDatabase _db;
  final MediaVisibility? _fixed;

  /// 口径固定时，上锁作品的文件只读一次（逐个问一批任务）。
  final _LockedFiles? _lockedFiles;

  Future<MediaVisibility> visibility() async =>
      _fixed ?? await MediaVisibility.load(_db);

  /// 口径固定在此刻的同一个入口（逐个查一批作品时不必每个都重读标记）。
  Future<CtlLibraryLookup> pinned() async =>
      CtlLibraryLookup._(_db, await visibility(), _LockedFiles());

  // ── 键 → 行（没有 / 上锁 = null）────────────────────────────────────────

  Future<EpubBookRow?> book(String bookKey) async {
    final EpubBookRow? row = await _db.getEpubBook(bookKey);
    return row == null || (await visibility()).hidesReading(bookKey: bookKey)
        ? null
        : row;
  }

  /// 书架上这本书的 [MediaItem]。
  Future<MediaItem?> bookItem(String bookKey) async =>
      (await visibility()).hidesReading(bookKey: bookKey)
      ? null
      : await ReaderFushiSource.instance.mediaItemForBookKey(bookKey);

  Future<SrtBook?> srt(String uid) async {
    final SrtBook? row = await SrtBookRepository(_db).findByUid(uid);
    return row == null ||
            (await visibility()).hidesReading(bookKey: row.bookKey, srtUid: uid)
        ? null
        : row;
  }

  Future<VideoBookRow?> video(String bookUid) async {
    final VideoBookRow? row = await _db.getVideoBookByBookUid(bookUid);
    return row == null || (await visibility()).hidesVideo(bookUid) ? null : row;
  }

  /// 一批视频，结果里没有的就是不存在或上锁。
  Future<Map<String, VideoBookRow>> videos(Iterable<String> bookUids) async {
    final Map<String, VideoBookRow> rows = await _db.videoBooksByUids(bookUids);
    final MediaVisibility v = await visibility();
    return <String, VideoBookRow>{
      for (final MapEntry<String, VideoBookRow> e in rows.entries)
        if (!v.hidesVideo(e.key)) e.key: e.value,
    };
  }

  Future<MediaCollectionRow?> collection(int id) async {
    final MediaCollectionRow? row = await _db.getMediaCollectionById(id);
    return row == null || (await visibility()).hidesCollection(id) ? null : row;
  }

  Future<MusicTrackRow?> musicTrack(String uid) async {
    final MusicTrackRow? row = await _db.getMusicTrack(uid);
    if (row == null || row.deletedAt != null) return null;
    final MediaVisibility v = await visibility();
    if (v.hidesMusicTrack(uid)) return null;
    final MediaSourceRow? source = row.sourceId == null
        ? null
        : await _db.getMediaSourceById(row.sourceId!);
    return source != null && v.hidesMusicSource(source) ? null : row;
  }

  // ── 必须有（没有 / 上锁 = 404）─────────────────────────────────────────

  Future<EpubBookRow> requireBook(String bookKey) async =>
      await book(bookKey) ??
      (throw notFound(LibraryCtlKey(LibraryCtlStore.book, bookKey)));

  Future<SrtBook> requireSrt(String uid) async =>
      await srt(uid) ??
      (throw notFound(LibraryCtlKey(LibraryCtlStore.srt, uid)));

  Future<VideoBookRow> requireVideo(String bookUid) async =>
      await video(bookUid) ??
      (throw notFound(LibraryCtlKey(LibraryCtlStore.video, bookUid)));

  Future<MusicTrackRow> requireMusicTrack(String uid) async =>
      await musicTrack(uid) ??
      (throw CtlFailure.notFound('曲库里没有曲目 $uid（见 music tracks）'));

  /// 不要行、只把键交给下游服务的操作在动手前问这一句。
  Future<void> rejectHidden(LibraryCtlKey key) async {
    if (await hides(key)) throw notFound(key);
  }

  static CtlFailure notFound(LibraryCtlKey key) =>
      CtlFailure.notFound(switch (key.store) {
        LibraryCtlStore.book || LibraryCtlStore.srt => '书架里没有 ${key.wire}',
        LibraryCtlStore.video => '视频库里没有 ${key.wire}',
        LibraryCtlStore.game => '游戏库里没有 ${key.wire}',
      });

  // ── 只问锁 ─────────────────────────────────────────────────────────────

  /// [key] 是不是一部上锁（未解锁）的作品；不管行在不在。
  Future<bool> hides(LibraryCtlKey key) async {
    final MediaVisibility v = await visibility();
    if (!v.hidesAnything) return false;
    return switch (key.store) {
      LibraryCtlStore.book => v.hidesReading(bookKey: key.id),
      LibraryCtlStore.srt => v.hidesReading(
        bookKey: (await SrtBookRepository(_db).findByUid(key.id))?.bookKey,
        srtUid: key.id,
      ),
      LibraryCtlStore.video => v.hidesVideo(key.id),
      LibraryCtlStore.game => v.hidesGame(key.id),
    };
  }

  /// 同 [hides]，收线上键（成员行的键）；认不出的键不算。
  Future<bool> hidesWire(String wire) async =>
      switch (LibraryCtlKey.tryParse(wire)) {
        final LibraryCtlKey key => await hides(key),
        null => false,
      };

  /// 有声书转录任务是不是一部上锁（未解锁）作品的：按它写进的书认，再按音频文件认。
  Future<bool> hidesTranscribeJob(AudiobookTranscribeJob job) async {
    final MediaVisibility v = await visibility();
    return <String?>[
          job.targetBookKey,
          job.resultKey,
        ].nonNulls.any((String key) => v.hidesWork(key: key)) ||
        await hidesFiles(job.audioPaths);
  }

  /// [paths] 里有没有哪个文件属于一部上锁（未解锁）的有声书 / 字幕书 / 视频。只拿着文件路径
  /// 或由文件认出来的产物（转录稿）时用。
  Future<bool> hidesFiles(Iterable<String> paths) async {
    final MediaVisibility v = await visibility();
    if (!v.hidesAnything || paths.isEmpty) return false;
    final Set<String> locked =
        await (_lockedFiles?.load(() => _filesOf(v)) ?? _filesOf(v));
    for (final String path in paths) {
      for (final String other in locked) {
        if (p.equals(other, path) || await isSameExistingEntity(other, path)) {
          return true;
        }
      }
    }
    return false;
  }

  /// [v] 藏掉的有声书 / 字幕书 / 视频的本机文件。
  Future<Set<String>> _filesOf(MediaVisibility v) async => <String>{
    for (final MapEntry<String, Audiobook> e in (await AudiobookRepository(
      _db,
    ).buildBookKeyMap()).entries)
      if (v.hidesReading(bookKey: e.key)) ...?e.value.audioPaths,
    for (final SrtBook s in await SrtBookRepository(_db).listAll())
      if (v.hidesReading(bookKey: s.bookKey, srtUid: s.uid)) ...?s.audioPaths,
    for (final VideoBookRow row in await VideoBookRepository(_db).listAll())
      if (v.hidesVideo(row.bookUid))
        ...localVideoFileCandidates(
          videoPath: rootRegistry.localPathOrEmpty(row.videoPath),
          playlistJson: row.playlistJson,
        ),
  };

  /// 不带前缀的作品键（作品配置的 `book`：正文书 bookKey / 字幕书 uid / 视频 uid）的标题；
  /// 三种都没有或上锁 = null。
  Future<String?> workTitle(String id) async =>
      (await video(id))?.title ??
      (await book(id))?.title ??
      (await srt(id))?.title;

  /// 作品图谱的端点（`<kind>:<key>`）是不是上锁的作品。
  Future<bool> hidesEndpoint(MediaLinkKind kind, String key) async {
    final MediaVisibility v = await visibility();
    return switch (kind) {
      MediaLinkKind.book ||
      MediaLinkKind.audiobook => v.hidesReading(bookKey: key),
      MediaLinkKind.videoEpisode => v.hidesVideo(key),
      MediaLinkKind.videoCollection => switch (collectionIdOfTagEntryKey(key)) {
        final int id => v.hidesCollection(id),
        null => false,
      },
      MediaLinkKind.game => v.hidesGame(key),
      MediaLinkKind.musicTrack => v.hidesMusicTrack(key),
      MediaLinkKind.musicAlbum => v.hidesMusicAlbum(key),
    };
  }
}

/// [CtlLibraryLookup.hidesFiles] 的一次性缓存，只随口径固定的实例存在。
final class _LockedFiles {
  Future<Set<String>>? _files;

  Future<Set<String>> load(Future<Set<String>> Function() read) =>
      _files ??= read();
}
