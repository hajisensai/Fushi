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
  const MediaServerBookRegistrar(
    this._db, {
    required this.accountSignedIn,
    required this.onClaimed,
  });

  final FushiDatabase _db;

  /// 某个账号此刻还登录着：已有归属的账号登出了，新的来源才接得过去。
  final bool Function(String accountId) accountSignedIn;

  /// 记下了一条新归属：进度同步要当场单本对一次，不能等用户打开它——本机的戳那时已经是
  /// 新的，服务器上读到的位置会输。
  final void Function(MediaServerBookLink link) onClaimed;

  /// 下载入库完成。[key] 是导入器给的身份键：新建的行，或内容换进去的原有行
  /// （`BookImportLanding.restored`）——两种都说明那一行的正文就是这个条目，归属以它为准。
  ///
  /// null = 同名书已在库、导入被跳过。书名相同不等于同一本（一套书各卷常写同一个
  /// `dc:title`），不据此记归属；只有那本原本就归这个条目（服务器登出过、换了账号标识）时
  /// 才接回来。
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
    final String uid;
    if (key != null) {
      uid = (await _db.getEpubBook(key))?.uid ?? '';
    } else {
      final String? held = (await findBookByTitleIdentity(
        _db,
        await discoveryProposedTitle(filePath),
      ))?.uid;
      final MediaServerBookLink? link = held == null
          ? null
          : await MediaServerBookLinkRepository(
              _db,
            ).get(MediaServerLinkHost.book, held);
      uid = link?.provider == origin.provider && link?.itemId == origin.itemId
          ? held ?? ''
          : '';
    }
    if (uid.isEmpty) return;
    await _claim(
      origin,
      host: MediaServerLinkHost.book,
      hostUid: uid,
      unit: mediaServerPositionUnitOfFile(filePath),
      contentFromOrigin: key != null,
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

  /// [contentFromOrigin]：那一行的正文就是刚从 [origin] 拿到的，原有归属（就地恢复的旧行）
  /// 说的是旧正文，让位。
  Future<void> _claim(
    MediaServerItemOrigin origin, {
    required MediaServerLinkHost host,
    required String hostUid,
    required MediaServerPositionUnit unit,
    List<RemoteAudioTrack> tracks = const <RemoteAudioTrack>[],
    bool contentFromOrigin = false,
  }) async {
    final MediaServerBookLink link = MediaServerBookLink(
      host: host,
      hostUid: hostUid,
      provider: origin.provider,
      accountId: origin.accountId,
      itemId: origin.itemId,
      unit: unit,
      tracks: tracks,
      createdAt: DateTime.now().millisecondsSinceEpoch,
    );
    final bool claimed = await MediaServerBookLinkRepository(_db).claim(
      link,
      accountAvailable: (MediaServerBookLink existing) =>
          !contentFromOrigin && accountSignedIn(existing.accountId),
    );
    if (claimed) onClaimed(link);
  }
}
