/// [AudiobookRemotePlayback] 的 Jellyfin 实现：每个文件一个服务器条目，按原文件流式取
/// （`/Audio/{id}/stream?static=true`，不转码）。
///
/// 进度不在这里同步：播放器照常把位置存进库，书类进度同步（`MediaServerBookProgressSync`）
/// 看着库推拉——在线播放与下载到本机的有声书是同一条路。
library;

import 'dart:io';

import 'package:just_audio/just_audio.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/audiobook/remote/audiobook_remote_playback.dart';
import 'package:fushi/src/media/audiobook/remote/http_range_audio_source.dart';
import 'package:fushi/src/sync/jellyfin_video_client.dart';
import 'package:fushi_audio/fushi_audio.dart';

/// 服务器账号已登出：音源请求到一半也可能发生。
class JellyfinSignedOutException implements Exception {
  const JellyfinSignedOutException();

  @override
  String toString() => 'the Jellyfin account of this audiobook is signed out';
}

class JellyfinRemotePlayback implements AudiobookRemotePlayback {
  /// [api] 每次请求现取：播放途中重新登录 / 换地址，下一次请求就走新会话；登出后为 null。
  JellyfinRemotePlayback({
    required JellyfinApi? Function() api,
    required this.binding,
  }) : _api = api;

  final JellyfinApi? Function() _api;
  final RemoteAudioBinding binding;

  List<RemoteAudioTrack> get tracks => binding.tracks;

  JellyfinApi _signedIn() =>
      _api() ?? (throw const JellyfinSignedOutException());

  static String _streamPath(RemoteAudioTrack track) =>
      '/Audio/${Uri.encodeComponent(track.ino)}/stream';
  static const Map<String, String> _original = <String, String>{
    'static': 'true',
  };

  @override
  int get trackCount => tracks.length;

  @override
  List<int> get trackDurationsMs => <int>[
    for (final RemoteAudioTrack t in tracks) t.durationMs,
  ];

  /// 占位路径不存在于磁盘，一眼能看出不是本机文件。
  @override
  late final List<File> placeholderFiles = <File>[
    for (final RemoteAudioTrack track in tracks)
      File(
        p.join(
          'jellyfin-remote',
          '${track.ino}${p.extension(track.filename ?? '')}',
        ),
      ),
  ];

  @override
  List<AudioSource> buildSources() => <AudioSource>[
    for (int i = 0; i < tracks.length; i++) buildTrackSource(i),
  ];

  @override
  AudioSource buildTrackSource(int index) {
    final RemoteAudioTrack track = tracks[index];
    return HttpRangeAudioSource(
      openRange: (int? start, int? end) => _signedIn().openRange(
        _streamPath(track),
        query: _original,
        start: start,
        end: end,
      ),
      mimeType: track.mimeType,
      sizeBytes: track.sizeBytes,
      tag: 'jellyfin:${track.ino}',
    );
  }

  @override
  Future<AudiobookTrackInput> trackInput(int index) async {
    final JellyfinApi api = _signedIn();
    return AudiobookTrackInput(
      input: Uri.parse(
        '${api.serverUrl}${_streamPath(tracks[index])}',
      ).replace(queryParameters: _original).toString(),
      headers: api.downloadHeaders,
    );
  }

  @override
  Future<void> attach(RemotePlaybackHost host) async {}

  @override
  Future<void> release() async {}
}
