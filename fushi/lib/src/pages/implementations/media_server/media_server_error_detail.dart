import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/sync/jellyfin_video_client.dart'
    show JellyfinApiException, isJellyfinTransportFailure;
import 'package:fushi_engine/media/video/media_server/plex/plex_api.dart'
    show PlexApiException, isPlexTransportFailure;

/// 保留 API 诊断原文，并在上方解释可操作的失败原因。
String mediaServerErrorDetail(Object error) {
  final int? status = switch (error) {
    JellyfinApiException(:final statusCode) => statusCode,
    PlexApiException(:final statusCode) => statusCode,
    _ => null,
  };
  final String? hint = switch (status) {
    401 => t.media_server_sign_in_hint,
    403 => t.media_server_permission_hint,
    502 || 503 || 504 => t.media_server_connection_hint,
    _ when isJellyfinTransportFailure(error) || isPlexTransportFailure(error) =>
      t.media_server_connection_hint,
    _ => null,
  };
  return hint == null ? error.toString() : '$hint\n$error';
}
