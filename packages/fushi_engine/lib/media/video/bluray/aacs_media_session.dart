import 'package:fushi_engine/foundation/engine_host_bindings.dart'
    show blurayStreamDecryptionFactory;
import 'package:fushi_engine/media/video/bluray/bluray_encryption.dart';
import 'package:fushi_engine/media/video/bluray/bluray_source.dart';
import 'package:fushi_engine/media/video/bluray/bluray_stream_decryption.dart';

/// Native workers may report late errors after their owning session was closed.
/// Scrub this capability shape even when its original path is no longer known.
String redactAacsRelayUrls(String value) => value.replaceAll(
  RegExp(r'http://127\.0\.0\.1:\d+/[A-Za-z0-9_-]{43}=/stream\.m2ts'),
  '[decrypted Blu-ray]',
);

/// [AacsMediaSession.resolve] 在会话已关闭后（播放页 / FFmpeg 命令已收尾）被调用，
/// 或解析途中会话被关掉。是收尾与解析赛跑的正常结局，不是程序错误：调用方按
/// 「这次解析作废」处理。
class AacsMediaSessionClosedException implements Exception {
  const AacsMediaSessionClosedException();

  @override
  String toString() => 'AacsMediaSessionClosedException';
}

/// Owns decrypted inputs for one playback or FFmpeg command. Persistent media
/// identities stay on disk; loopback capabilities are never written to the DB.
class AacsMediaSession {
  final Map<String, Future<DecryptedBlurayStream?>> _streams =
      <String, Future<DecryptedBlurayStream?>>{};

  /// 装进来的解密实现；null = 本构建 / 本平台不解密。
  late final BlurayStreamDecryption? _decryption = blurayStreamDecryptionFactory
      ?.call();
  final Map<String, String> _resolvedUrls = {};
  Future<void>? _closing;
  bool _closed = false;
  bool _hasProtectedStreams = false;
  bool get hasProtectedStreams => _hasProtectedStreams;

  /// 关闭检查的唯一表达：会话关了（含解析途中被关），这次解析作废。
  void _ensureOpen() {
    if (_closed) throw const AacsMediaSessionClosedException();
  }

  Future<String> resolve(String path) async {
    _ensureOpen();
    if (!isBdavStreamPath(path)) return path;
    final Future<DecryptedBlurayStream?> pending = _streams.putIfAbsent(
      path,
      () => _open(path),
    );
    final DecryptedBlurayStream? relay = await pending;
    if (relay != null) {
      _hasProtectedStreams = true;
      _resolvedUrls[relay.url] = path;
    }
    if (_closed) await relay?.close();
    _ensureOpen();
    return relay?.url ?? path;
  }

  Future<DecryptedBlurayStream?> _open(String path) async {
    if (!await isAacsEncryptedStreamFile(path)) return null;
    final BlurayStreamDecryption? decryption = _decryption;
    if (decryption == null) throw BlurayEncryptedStreamException(path);
    return decryption.open(path, ensureOpen: _ensureOpen);
  }

  Future<String> playbackSource(BluraySource source) async {
    if (source.isPlainFile) return resolve(source.primaryStreamPath);
    String uri = source.uri;
    for (final String path in source.streamPaths) {
      final String resolved = await resolve(path);
      if (resolved != path) {
        uri = uri.replaceAll(encodeEdlField(path), encodeEdlField(resolved));
      }
    }
    return uri;
  }

  Future<List<String>> ffmpegInputs(
    List<String> args, {
    bool probe = false,
  }) async {
    final List<String> result = List<String>.of(args);
    for (int i = 0; i < result.length; i++) {
      if ((i > 0 && result[i - 1] == '-i') ||
          (probe && i == result.length - 1)) {
        result[i] = await resolve(result[i]);
      }
    }
    return result;
  }

  /// Scrub short-lived input URLs before logs or metadata can retain them.
  /// The replacement is JSON-safe for ffprobe's format.filename field.
  String redact(String value) {
    for (final entry in _resolvedUrls.entries) {
      value = value.replaceAll(entry.key, '[decrypted Blu-ray]');
    }
    return redactAacsRelayUrls(value);
  }

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    _closed = true;
    for (final Future<DecryptedBlurayStream?> pending in _streams.values) {
      DecryptedBlurayStream? relay;
      try {
        relay = await pending;
      } catch (_) {
        // A failed open has no retained stream; its caller receives the error.
        continue;
      }
      await relay?.close();
    }
    _streams.clear();
  }
}
