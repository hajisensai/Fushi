/// 「在线播放 Jellyfin 上的这本有声书」：不下载音频，在本机建一本音频留在服务器上的书。
///
/// 同一个条目已经建过（或已经下载到本机）就直接用那本，不重复建。服务器带同步歌词的单文件
/// 有声书把歌词当字幕挂上；没有字幕就是纯听书，之后可在阅读器里补。「整个文件夹当一本」不挂：
/// 各文件的歌词不是整本书的一条时间轴。
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/book_title_conflict.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/audiobook/audiobook_transcribe_import_queue.dart'
    show MediaServerItemOrigin;
import 'package:fushi_engine/media/audiobook/audiobookshelf/audiobookshelf_subtitle_book.dart'
    show importAudiobookshelfSubtitleBook;
import 'package:fushi_engine/media/audiobook/standalone_subtitle_book.dart'
    show StandaloneSubtitleBookImport, StandaloneSubtitleBookProgress;
import 'package:fushi_engine/media/import/generated_book_language.dart'
    show BookLanguageEvidence;
import 'package:fushi_engine/media/music/server/jellyfin_music_parse.dart'
    show parseJellyfinLyrics;
import 'package:fushi_engine/media/music/server/music_server.dart'
    show MusicServerLyrics;
import 'package:path/path.dart' as p;

import 'package:fushi/src/sync/jellyfin_video_client.dart';
import 'package:fushi/src/sync/media_server_books/jellyfin_book_items.dart';
import 'package:fushi/src/sync/media_server_books/media_server_book_link.dart';
import 'package:fushi/src/sync/media_server_books/media_server_book_registrar.dart';

/// 服务器给不出可播的音轨（空文件夹、还没扫描出时长）。
final class JellyfinNoAudioTracks implements Exception {
  const JellyfinNoAudioTracks(this.itemId);

  final String itemId;

  @override
  String toString() => 'Jellyfin item $itemId has no playable audio yet';
}

class JellyfinAudiobookStreamService {
  JellyfinAudiobookStreamService({
    required this.db,
    required this.api,
    required this.accountId,
    required this.registrar,
    Directory? tempDir,
  }) : _items = JellyfinBookItems(api, accountId),
       _tempDir = tempDir;

  final FushiDatabase db;

  /// 借用，不关。
  final JellyfinApi api;
  final String accountId;
  final MediaServerBookRegistrar registrar;
  final JellyfinBookItems _items;
  final Directory? _tempDir;

  SrtBookRepository get _books => SrtBookRepository(db);

  /// 这个条目在本机的那本书；没有为 null。
  Future<SrtBook?> findExisting(String itemId) async {
    final RemoteAudioBinding? binding = await RemoteAudioBindingRepository(
      db,
    ).findForItem(serverConfigId: accountId, itemId: itemId);
    if (binding != null) return _books.findByUid(binding.srtBookUid);
    for (final MediaServerBookLink link in await MediaServerBookLinkRepository(
      db,
    ).all()) {
      if (link.host == MediaServerLinkHost.audiobook &&
          link.accountId == accountId &&
          link.itemId == itemId) {
        return _books.findByUid(link.hostUid);
      }
    }
    return null;
  }

  /// 建书并登记归属。
  Future<StandaloneSubtitleBookImport> create(
    String itemId, {
    StandaloneSubtitleBookProgress? onProgress,
  }) async {
    final Map<String, Object?> item = await _items.item(itemId);
    final List<RemoteAudioTrack> tracks = await _items.audioTracks(itemId);
    if (tracks.isEmpty) throw JellyfinNoAudioTracks(itemId);
    final File? lyrics = await _stageLyrics(itemId, item);
    final StandaloneSubtitleBookImport imported;
    try {
      imported = await importAudiobookshelfSubtitleBook(
        db: db,
        repo: _books,
        bindings: RemoteAudioBindingRepository(db),
        provider: RemoteAudioBinding.providerJellyfin,
        serverConfigId: accountId,
        itemId: itemId,
        tracks: tracks,
        title: jellyfinText(item['Name']) ?? itemId,
        author: jellyfinText(item['AlbumArtist']),
        language: BookLanguageEvidence.none,
        subtitlePath: lyrics?.path,
        subtitleOrigin: lyrics == null
            ? RemoteAudioBinding.subtitleOriginNone
            : RemoteAudioBinding.subtitleOriginServer(itemId),
        policy: const DuplicatePolicy.suffix(),
        tempDir: _tempDir,
        persistCover: (Directory dir) => _persistCover(dir, item, tracks),
        onProgress: onProgress,
      );
    } finally {
      await _discard(lyrics?.parent);
    }
    await registrar.registerAudiobook(
      MediaServerItemOrigin(
        provider: MediaServerBookLink.providerJellyfin,
        accountId: accountId,
        itemId: itemId,
      ),
      imported.book.uid,
      tracks: tracks,
    );
    return imported;
  }

  /// 同步歌词 → 自己一个一次性目录里的 `.lrc`，用完连目录一起 [_discard]；没有 / 没有时间轴
  /// 为 null。取不到不挡播放。建书时复制进持久目录（几 KB），不要求与它同卷。
  Future<File?> _stageLyrics(String itemId, Map<String, Object?> item) async {
    if (item['IsFolder'] == true || item['HasLyrics'] != true) return null;
    Directory? work;
    try {
      final MusicServerLyrics? lyrics = parseJellyfinLyrics(
        await api.getDecodedJson(
          '/Audio/${Uri.encodeComponent(itemId)}/Lyrics',
        ),
      );
      if (lyrics == null || !lyrics.synced) return null;
      const String prefix = 'fushi_jellyfin_lyrics_';
      work = await (_tempDir?.createTemp(prefix) ?? createScratchTemp(prefix));
      return await File(
        p.join(work.path, 'lyrics.lrc'),
      ).writeAsString(lyrics.toRaw().text, flush: true);
    } on Exception catch (e, stack) {
      engineLog.log('JellyfinAudiobookStreamService.lyrics', e, stack);
      await _discard(work);
      return null;
    }
  }

  /// 删掉歌词的一次性目录；删不掉只记日志，不盖掉建书的结果。
  Future<void> _discard(Directory? work) async {
    if (work == null) return;
    try {
      await work.delete(recursive: true);
    } on FileSystemException catch (e, stack) {
      engineLog.log('JellyfinAudiobookStreamService.discard', e, stack);
    }
  }

  /// 条目自己的封面，文件夹没有就用第一个文件的。取不到照样能听。
  Future<String?> _persistCover(
    Directory dir,
    Map<String, Object?> item,
    List<RemoteAudioTrack> tracks,
  ) async {
    final String? owner = switch (item) {
      {'ImageTags': {'Primary': String _}, 'Id': final String id} => id,
      {'IsFolder': true} => tracks.first.ino,
      _ => null,
    };
    if (owner == null) return null;
    try {
      final Uint8List bytes = await api.fetchBytes(
        '${api.serverUrl}/Items/${Uri.encodeComponent(owner)}/Images/Primary'
        '?maxWidth=600&quality=90',
      );
      if (bytes.length < 4) return null;
      final String extension = bytes[0] == 0x89
          ? '.png'
          : bytes[0] == 0x52
          ? '.webp'
          : '.jpg';
      final File file = File(p.join(dir.path, 'cover$extension'));
      await file.writeAsBytes(bytes, flush: true);
      return file.path;
    } on Exception catch (e, stack) {
      engineLog.log('JellyfinAudiobookStreamService.cover', e, stack);
      return null;
    }
  }
}
