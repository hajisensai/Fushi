/// 书类进度同步的 Jellyfin 接口（[MediaServerBookGateway]）。
///
/// 读用条目自带的 `UserData`；写用 `POST /UserItems/{id}/UserData`（10.9 起；同期的旧路径
/// `/Users/{uid}/Items/{id}/UserData` 在 10.11 去掉，Emby 只有旧路径）。它直接改记录，
/// 不经播放会话，所以不触发服务器对有声书「头 5 分钟不记、剩不到 5 分钟算听完」的改写——
/// 我们写多少它就记多少。10.8 及更早两条路径都没有：只拉不推。
library;

import 'package:fushi_audio/fushi_audio_core.dart' show RemoteAudioTrack;
import 'package:fushi_engine/media/music/server/jellyfin_music_parse.dart'
    show jellyfinItemsOf;

import 'package:fushi/src/sync/jellyfin_video_client.dart';
import 'package:fushi/src/sync/media_server_books/jellyfin_book_items.dart';
import 'package:fushi/src/sync/media_server_books/media_server_book_position.dart';
import 'package:fushi/src/sync/media_server_books/media_server_book_progress_sync.dart';

/// 一次读多少个条目：id 拼在查询串里，太长会被反代拒掉。
const int _kIdsPerRequest = 50;

class JellyfinBookGateway implements MediaServerBookGateway {
  /// [api] 归调用方（`JellyfinAccountApis`）。
  JellyfinBookGateway(this.userId, this.api)
    : _items = JellyfinBookItems(api, userId);

  final String userId;
  final JellyfinApi api;
  final JellyfinBookItems _items;

  /// 这台服务器认哪条写路径；null = 还没试出来。
  bool? _legacyWrite;

  @override
  Future<List<RemoteAudioTrack>?> audioTracks(String itemId) =>
      _signedIn(() async {
        try {
          return await _items.audioTracks(itemId);
        } on JellyfinApiException catch (e) {
          if (e.statusCode == 404) return null;
          rethrow;
        }
      });

  /// 401 在这一处换成 [MediaServerSignInRejected]：它不是「这次没成」，再试多少次都一样。
  static Future<T> _signedIn<T>(Future<T> Function() request) async {
    try {
      return await request();
    } on JellyfinApiException catch (e) {
      if (e.statusCode == 401) throw MediaServerSignInRejected(e);
      rethrow;
    }
  }

  @override
  Future<Map<String, MediaServerBookState>> readStates(List<String> itemIds) =>
      _signedIn(() => _readStates(itemIds));

  Future<Map<String, MediaServerBookState>> _readStates(
    List<String> itemIds,
  ) async {
    final Set<String> wanted = itemIds.toSet();
    final List<String> ids = wanted.toList();
    final Map<String, MediaServerBookState> states =
        <String, MediaServerBookState>{};
    for (int i = 0; i < ids.length; i += _kIdsPerRequest) {
      final Object? json = await api
          .getDecodedJson('/Users/$userId/Items', <String, String>{
            'Ids': ids.skip(i).take(_kIdsPerRequest).join(','),
            'EnableUserData': 'true',
            'EnableImages': 'false',
          });
      for (final Map<String, Object?> item in jellyfinItemsOf(json)) {
        final String? id = jellyfinText(item['Id']);
        // 不认 `Ids` 的兼容层会回整个库：只收问过的。
        if (id == null || !wanted.contains(id)) continue;
        states[id] = _stateOf(id, item['UserData']);
      }
    }
    return states;
  }

  @override
  Future<MediaServerBookState> write(MediaServerBookWrite write) =>
      _signedIn(() => _write(write));

  Future<MediaServerBookState> _write(MediaServerBookWrite write) async {
    final Object? answer = await _post(write.itemId, <String, Object?>{
      'PlaybackPositionTicks': write.ticks,
      if (write.markPlayed) 'Played': true,
      if (write.playedAtMs case final int at)
        'LastPlayedDate': DateTime.fromMillisecondsSinceEpoch(
          at,
          isUtc: true,
        ).toIso8601String(),
    });
    if (answer is Map<String, Object?> &&
        answer.containsKey('PlaybackPositionTicks')) {
      return _stateOf(write.itemId, answer);
    }
    return (await _readStates(<String>[write.itemId]))[write.itemId] ??
        (throw const FormatException('the written item is gone'));
  }

  Future<Object?> _post(String itemId, Map<String, Object?> body) async {
    final String id = Uri.encodeComponent(itemId);
    for (final bool legacy in <bool>[
      if (_legacyWrite case final bool known) known else ...<bool>[false, true],
    ]) {
      try {
        final Object? answer = await api.sendJson(
          'POST',
          legacy
              ? '/Users/$userId/Items/$id/UserData'
              : '/UserItems/$id/UserData',
          query: legacy ? null : <String, String>{'userId': userId},
          body: body,
        );
        _legacyWrite = legacy;
        return answer;
      } on JellyfinApiException catch (e) {
        // 调用方刚读到过这个条目，404 / 405 就是没有这条路径。已经写成功过的路径突然 404
        // 则是条目没了，照常抛。
        final bool noSuchRoute = e.statusCode == 404 || e.statusCode == 405;
        if (!noSuchRoute || _legacyWrite != null) rethrow;
      }
    }
    throw const MediaServerProgressWriteUnsupported();
  }

  static MediaServerBookState _stateOf(String itemId, Object? userData) {
    final Map<String, Object?> data = userData is Map<String, Object?>
        ? userData
        : const <String, Object?>{};
    final Object? ticks = data['PlaybackPositionTicks'];
    return MediaServerBookState(
      itemId: itemId,
      ticks: ticks is num && ticks > 0 ? ticks.toInt() : 0,
      played: data['Played'] == true,
      playedAtMs:
          DateTime.tryParse(
            jellyfinText(data['LastPlayedDate']) ?? '',
          )?.millisecondsSinceEpoch ??
          0,
    );
  }
}
