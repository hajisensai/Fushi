/// 从媒体服务器下载 / 在线播放的书入库之后，把归属记到书架条目上。
library;

import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/book_content_restore.dart'
    show findBookByTitleIdentity;
import 'package:fushi_engine/media/audiobook/audiobook_transcribe_import_queue.dart'
    show MediaServerItemOrigin;
import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi_engine/media/discovery/import/discovery_engine_importers.dart'
    show discoveryProposedTitle;

import 'package:fushi/src/sync/media_server_books/media_server_book_link.dart';
import 'package:fushi/src/sync/media_server_books/media_server_book_position.dart';

class MediaServerBookRegistrar {
  const MediaServerBookRegistrar(this._db, {required this.accountSignedIn});

  final FushiDatabase _db;

  /// 某个账号此刻还登录着：已有归属的账号登出了，新的来源才接得过去。
  final bool Function(String accountId) accountSignedIn;

  /// 下载入库完成。[key] 是导入器给的身份键；null = 同名书已在库、导入被跳过——同名在本机
  /// 就是同一本（全仓判重口径），归属记到已有的那本上。
  Future<void> registerDownload(
    MediaServerItemOrigin origin, {
    required DiscoveryMediaKind kind,
    required String filePath,
    required String? key,
  }) async {
    if (kind == DiscoveryMediaKind.audiobook) {
      if (key != null) await registerAudiobook(origin, key);
      return;
    }
    final EpubBookMeta? book = key == null
        ? await findBookByTitleIdentity(
            _db,
            await discoveryProposedTitle(filePath),
          )
        : null;
    final String uid =
        book?.uid ??
        (key == null ? null : await _db.getEpubBook(key))?.uid ??
        '';
    if (uid.isEmpty) return;
    await _claim(
      origin,
      host: MediaServerLinkHost.book,
      hostUid: uid,
      unit: mediaServerPositionUnitOfFile(filePath),
    );
  }

  /// 有声书入库完成（下载、转录后入库、在线播放建书）。[key] 是正文 bookKey 或字幕书 uid。
  Future<void> registerAudiobook(
    MediaServerItemOrigin origin,
    String key, {
    List<RemoteAudioTrack> tracks = const <RemoteAudioTrack>[],
  }) async {
    final SrtBook? book =
        await SrtBookRepository(_db).findByUid(key) ??
        (await AudiobookRepository(_db).resolveReaderBook(key))?.srtBook;
    if (book == null) return;
    await _claim(
      origin,
      host: MediaServerLinkHost.audiobook,
      hostUid: book.uid,
      unit: MediaServerPositionUnit.audio,
      tracks: tracks,
    );
  }

  Future<void> _claim(
    MediaServerItemOrigin origin, {
    required MediaServerLinkHost host,
    required String hostUid,
    required MediaServerPositionUnit unit,
    List<RemoteAudioTrack> tracks = const <RemoteAudioTrack>[],
  }) => MediaServerBookLinkRepository(_db).claim(
    MediaServerBookLink(
      host: host,
      hostUid: hostUid,
      provider: origin.provider,
      accountId: origin.accountId,
      itemId: origin.itemId,
      unit: unit,
      tracks: tracks,
      createdAt: DateTime.now().millisecondsSinceEpoch,
    ),
    accountAvailable: (MediaServerBookLink existing) =>
        accountSignedIn(existing.accountId),
  );
}
