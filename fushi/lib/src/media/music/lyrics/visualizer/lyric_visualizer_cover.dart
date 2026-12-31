/// 封面图的共享加载：样式不再各自 import 歌词页的 `musicLyricsBackdropCoverProvider`，也不各写一遍
/// ImageStream 监听 / 释放。歌词页的同名函数委托到这里。
library;

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart'
    show SynchronousFuture, visibleForTesting;
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:fushi_engine/media/music/music_cover_source.dart'
    show MusicCoverSource;
import 'package:fushi_music/fushi_music.dart' show readMusicEmbeddedCover;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/music/server/interconnect_music_client.dart'
    show InterconnectMusicHosts, fushiHostMusicCoverProvider;
import 'package:fushi/src/utils/net/app_http_image.dart';

/// 在线封面请求头：部分音乐 CDN 对 `Dart/x (dart:io)` 这个默认 UA 一律回 403，
/// 浏览器形态的 UA 才放行（2026-10-29 实测）。
const Map<String, String> kMusicCoverRequestHeaders = <String, String>{
  'User-Agent': 'Mozilla/5.0',
};

/// 在线封面（插件 / 服务器曲库的 `http(s)://` 地址）的唯一 provider：走全应用代理、
/// 带 [kMusicCoverRequestHeaders]，**落磁盘缓存**（[AppCachedHttpImage]）。
///
/// 同一张封面会被播放条 / 列表（按显示尺寸 `ResizeImage`）、歌词背景（160px）、取色各要
/// 一份，`ResizeImage` 宽度不同 = 内存 ImageCache 的 key 不同；无字节缓存的 provider
/// 会让每个尺寸各下载一遍原图，切回听过的歌也重新下。磁盘缓存按 URL 存原图字节，
/// 各尺寸共用一次下载，之后切歌直接读盘。
///
/// 借用的上锁插件的封面例外：只留在内存里（拍板台 tDyEtCXue1）。
ImageProvider musicRemoteCoverProvider(String url) =>
    InterconnectMusicHosts.instance?.isGuestCover(url) == true
    ? AppHttpImage(url, headers: kMusicCoverRequestHeaders)
    : AppCachedHttpImage(url, headers: kMusicCoverRequestHeaders);

/// 内嵌封面字节的进程内缓存（按音频路径）。取封面要读整个文件头里的图片块，放后台
/// isolate；同一张专辑的封面在网格 / 专辑页 / 播放条里会被要很多次，缓存最近 64 张。
class MusicEmbeddedCoverCache {
  MusicEmbeddedCoverCache({
    @visibleForTesting Future<Uint8List?> Function(String audioPath)? read,
  }) : _read = read ?? _readInBackground;

  static final MusicEmbeddedCoverCache instance = MusicEmbeddedCoverCache();

  static Future<Uint8List?> _readInBackground(String audioPath) =>
      runIsolateWithRoots(() => readMusicEmbeddedCover(audioPath));

  final Future<Uint8List?> Function(String audioPath) _read;

  static const int _capacity = 64;
  final Map<String, Future<Uint8List?>> _cache = <String, Future<Uint8List?>>{};

  /// 测试：直接放一份字节，不经原生读标签。
  @visibleForTesting
  void debugPut(String audioPath, Uint8List? bytes) =>
      _cache[audioPath] = Future<Uint8List?>.value(bytes);

  Future<Uint8List?> load(String audioPath) {
    final Future<Uint8List?>? hit = _cache.remove(audioPath);
    if (hit != null) {
      _cache[audioPath] = hit; // 移到最近
      return hit;
    }
    return reload(audioPath);
  }

  /// 不看缓存、重新读一次标签并换掉缓存里那份。缓存只按路径认、不知道文件改没改过；按文件指纹
  /// 落盘的一方（`MusicEmbeddedCoverFiles`）要的是此刻文件里的那张，必须走这里。
  Future<Uint8List?> reload(String audioPath) {
    final Future<Uint8List?> loading = _read(audioPath);
    _cache.remove(audioPath);
    _cache[audioPath] = loading;
    while (_cache.length > _capacity) {
      _cache.remove(_cache.keys.first);
    }
    return loading;
  }
}

/// 曲目内嵌封面的 [ImageProvider]（字节来自 [MusicEmbeddedCoverCache]，与 [MusicCover]
/// 显示的同一份）：歌词页流体背景、封面取色这类只认 [ImageProvider] 的消费方用它接上
/// 只有内嵌封面的曲目。按音频路径判等，同一首不重复解码。
@immutable
class MusicEmbeddedCoverImage extends ImageProvider<MusicEmbeddedCoverImage> {
  const MusicEmbeddedCoverImage(this.audioPath);

  /// 带内嵌封面的音频文件路径。
  final String audioPath;

  @override
  Future<MusicEmbeddedCoverImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<MusicEmbeddedCoverImage>(this);

  @override
  ImageStreamCompleter loadImage(
    MusicEmbeddedCoverImage key,
    ImageDecoderCallback decode,
  ) => MultiFrameImageStreamCompleter(
    codec: _loadCodec(key, decode),
    scale: 1,
    debugLabel: 'MusicEmbeddedCoverImage(${key.audioPath})',
  );

  static Future<ui.Codec> _loadCodec(
    MusicEmbeddedCoverImage key,
    ImageDecoderCallback decode,
  ) async {
    final Uint8List? bytes = await MusicEmbeddedCoverCache.instance.load(
      key.audioPath,
    );
    if (bytes == null || bytes.isEmpty) {
      throw StateError('no embedded cover in ${key.audioPath}');
    }
    return decode(await ui.ImmutableBuffer.fromUint8List(bytes));
  }

  @override
  bool operator ==(Object other) =>
      other is MusicEmbeddedCoverImage && other.audioPath == audioPath;

  @override
  int get hashCode => audioPath.hashCode;
}

/// 封面来源 → ImageProvider（全 App 音乐封面唯一的取图规则）：`http(s)://` 走
/// [musicRemoteCoverProvider]，互联 host 占位经钉扎通道，本地文件存在才用 [FileImage]；没有封面
/// 文件（或文件已不在）时用内嵌封面（[MusicEmbeddedCoverImage]）；都没有为 null。
///
/// 参数是整份 [MusicCoverSource] 而不是一个路径：只有内嵌封面的曲目 `coverPath` 为空，消费方
/// 只拿路径就会当成「没有封面」（BUG 反馈 ZlmDvCTNKQ）。
ImageProvider? lyricVisualizerCoverProvider(MusicCoverSource? source) {
  if (source == null) return null;
  final ImageProvider? file = _coverPathProvider(source.coverPath);
  if (file != null) return file;
  final String? embedded = source.embeddedFromPath;
  return embedded == null || embedded.isEmpty
      ? null
      : MusicEmbeddedCoverImage(embedded);
}

ImageProvider? _coverPathProvider(String? coverPath) {
  if (coverPath == null || coverPath.isEmpty) return null;
  if (coverPath.startsWith('http://') || coverPath.startsWith('https://')) {
    return musicRemoteCoverProvider(coverPath);
  }
  // 互联 host 的封面占位：经钉扎通道取字节。
  final ImageProvider? host = fushiHostMusicCoverProvider(coverPath);
  if (host != null) return host;
  final File file = File(coverPath);
  return file.existsSync() ? FileImage(file) : null;
}

/// 封面来源 → 能直接读的本地图片文件（制卡这类只收文件的地方用）：本地封面文件原样给；只有
/// 内嵌封面时把图块写进 [workDir]（调用方负责清理）。在线封面 / 没有封面 / 没给 [workDir] 为 null。
Future<String?> musicCoverLocalFile(
  MusicCoverSource source, {
  required String? workDir,
}) async {
  final String? path = source.coverPath;
  if (path != null && File(path).existsSync()) return path;
  final String? embedded = source.embeddedFromPath;
  if (embedded == null || workDir == null) return null;
  final Uint8List? bytes = await MusicEmbeddedCoverCache.instance.load(
    embedded,
  );
  if (bytes == null || bytes.isEmpty) return null;
  final File file = File(
    p.join(workDir, 'cover.${musicCoverImageExtensionOf(bytes)}'),
  );
  await file.writeAsBytes(bytes, flush: true);
  return file.path;
}

/// 图片字节的扩展名（内嵌封面只会是 JPEG / PNG / WebP / GIF；认不出按 JPEG）。
String musicCoverImageExtensionOf(Uint8List b) {
  if (b.length > 12) {
    if (b[0] == 0x89 && b[1] == 0x50) return 'png';
    if (b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46) return 'gif';
    if (b[0] == 0x52 && b[1] == 0x49 && b[8] == 0x57 && b[9] == 0x45) {
      return 'webp';
    }
  }
  return 'jpg';
}

/// 把一张图（封面或用户素材）解成 `ui.Image` 交给画家：换地址时自动退订旧流、释放旧图；
/// [dispose] 后不再回调。图到手 / 换掉时通知监听者（画家 `repaint` 可直接挂它）。
class LyricVisualizerImageLoader extends ChangeNotifier {
  LyricVisualizerImageLoader();

  MusicCoverSource? _source;
  ImageStream? _stream;
  ImageStreamListener? _listener;
  ImageInfo? _info;
  bool _disposed = false;

  /// 当前图（还没加载完 / 没有为 null）。所有权归加载器，画家只借用。
  ui.Image? get image => _info?.image;

  /// 当前图的来源。
  MusicCoverSource? get source => _source;

  /// 加载封面（目录 / 在线 / 内嵌）；与当前来源相同时什么都不做。
  void load(MusicCoverSource? source, {ImageConfiguration? configuration}) {
    if (source == _source && (_stream != null || source == null)) return;
    loadProvider(
      lyricVisualizerCoverProvider(source),
      key: source,
      configuration: configuration,
    );
  }

  /// 加载任意 ImageProvider（用户素材等）。[key] 用来判断「同一张」。
  void loadProvider(
    ImageProvider? provider, {
    MusicCoverSource? key,
    ImageConfiguration? configuration,
  }) {
    if (_disposed) return;
    _source = key;
    _detach();
    final bool hadImage = _info != null;
    _info?.dispose();
    _info = null;
    if (hadImage) notifyListeners();
    if (provider == null) return;
    final ImageStream stream = provider.resolve(
      configuration ?? ImageConfiguration.empty,
    );
    final ImageStreamListener listener = ImageStreamListener(
      (ImageInfo info, bool _) {
        if (_disposed) {
          info.dispose();
          return;
        }
        _info?.dispose();
        _info = info;
        notifyListeners();
      },
      onError: (Object _, StackTrace? _) {
        // 封面坏了 / 网络失败：样式按「没有封面」画，不抛到框架层。
      },
    );
    _stream = stream;
    _listener = listener;
    stream.addListener(listener);
  }

  void _detach() {
    final ImageStreamListener? l = _listener;
    if (l != null) _stream?.removeListener(l);
    _stream = null;
    _listener = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _detach();
    _info?.dispose();
    _info = null;
    super.dispose();
  }
}
