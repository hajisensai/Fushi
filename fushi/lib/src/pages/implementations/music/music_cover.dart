import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show SynchronousFuture;

import 'package:material_ui/material_ui.dart';
import 'package:fushi_music/fushi_music.dart';

import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_cover.dart'
    show musicRemoteCoverProvider;
import 'package:fushi/src/media/music/server/interconnect_music_client.dart'
    show fushiHostMusicCoverProvider;
import 'package:fushi/src/media/nsfw/media_nsfw_cover.dart';

// 在线封面请求头定义在歌词动画框架的封面工具里（样式不 import 页面文件），这里转出给页面用。
export 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_cover.dart'
    show kMusicCoverRequestHeaders;
import 'package:fushi/src/pages/implementations/music/music_disc_face.dart';
import 'package:fushi/src/utils/components/fushi_generated_cover.dart';
import 'package:fushi/src/utils/components/fushi_hover_lift.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/shelf_card_widgets.dart';
import 'package:fushi/src/utils/components/shelf_cover_material.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;

/// 内嵌封面字节的进程内缓存（按音频路径）。取封面要读整个文件头里的图片块，放后台
/// isolate；同一张专辑的封面在网格 / 专辑页 / 播放条里会被要很多次，缓存最近 64 张。
class MusicEmbeddedCoverCache {
  MusicEmbeddedCoverCache._();

  static final MusicEmbeddedCoverCache instance = MusicEmbeddedCoverCache._();

  static const int _capacity = 64;
  final Map<String, Future<Uint8List?>> _cache = <String, Future<Uint8List?>>{};

  Future<Uint8List?> load(String audioPath) {
    final Future<Uint8List?>? hit = _cache.remove(audioPath);
    if (hit != null) {
      _cache[audioPath] = hit; // 移到最近
      return hit;
    }
    final Future<Uint8List?> loading = runIsolateWithRoots(
      () => readMusicEmbeddedCover(audioPath),
    );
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

/// 音乐页的悬停不放大（用户 2026-10-29：「音乐这鼠标悬浮上去会放大，砍掉」），
/// 只留 3D 倾斜、扫光与投影。音乐里所有 [FushiHoverLift] 一律传它。
const double kMusicHoverLiftScale = 1;

/// 音乐封面统一套专辑「唱片」材质（[ShelfCoverMaterial.glossyAlbum]；用户
/// 2026-10-29：「音乐所有地方也得做材质」）。网格卡由卡壳自己包材质与
/// [FushiHoverLift]，这里管其余单独摆放的封面：
/// - [compact]：列表行 / 播放条的小缩略图，只留圆角、光泽与内描边；
/// - [tilt]：大图（详情页 / 歌词页）自带悬停抬升与 3D 倾斜视差。
Widget musicMaterialCover(
  Widget cover, {
  double? size,
  bool compact = false,
  bool tilt = false,
}) {
  final Widget frame = ShelfCoverMaterialScope(
    material: ShelfCoverMaterial.glossyAlbum,
    child: SizedBox(
      width: size,
      height: size,
      child: AspectRatio(
        aspectRatio: kShelfAlbumAspectRatio,
        child: ShelfCoverFrame(
          density: compact
              ? ShelfCoverDensity.compact
              : ShelfCoverDensity.regular,
          child: cover,
        ),
      ),
    ),
  );
  if (!tilt || compact) return frame;
  return FushiHoverLift(scale: kMusicHoverLiftScale, builder: (_, _) => frame);
}

/// 专辑 / 曲目封面：目录封面文件优先，其次曲目内嵌封面，都没有画音符占位。

class MusicCover extends StatelessWidget {
  const MusicCover({
    super.key,
    this.coverPath,
    this.embeddedFromPath,
    this.size,
    this.borderRadius,
    this.title,
    this.aspectRatio = 1,
    this.fit = BoxFit.cover,
  });

  /// 封面框宽高比（缺省方形）。宽封面卡（插件作品 4:3）传 4 / 3。
  final double aspectRatio;

  /// 图在框里的铺法：缺省铺满裁切；宽封面卡传 [BoxFit.contain] 完整保留原图。
  final BoxFit fit;

  /// 没有封面（或封面读不出）时按它生成封面（[FushiGeneratedCover]，设计稿 M2：
  /// 不放空 ♪ 方块）；null = 音符占位（不知道标题的小缩略图）。
  final String? title;

  /// 目录封面 / 缓存封面文件；服务器曲库的封面是 `http(s)://` 地址（服务器侧缩放）。
  final String? coverPath;

  /// 有内嵌封面的音频文件路径（[coverPath] 为空时用）。
  final String? embeddedFromPath;
  final double? size;

  /// 缺省 = 设计令牌的卡内小件圆角（与书架封面框同形）；祖先有
  /// [ShelfCoverMaterialScope]（如专辑网格的 [ShelfCoverMaterial.glossyAlbum]）时
  /// 取材质圆角，被 `ShelfCoverFrame` 包着时内外轮廓重合、角上不露衬底。
  final BorderRadius? borderRadius;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final String? generatedTitle = title;
    final Widget placeholder = generatedTitle != null
        ? FushiGeneratedCover(title: generatedTitle)
        : ColoredBox(
            color: scheme.secondaryContainer,
            child: Center(
              child: FushiIcon(
                FushiIcons.music,
                color: scheme.onSecondaryContainer,
                size: size == null ? 40 : size! * 0.4,
              ),
            ),
          );
    final String? file = coverPath;
    final ImageProvider? hostCover = fushiHostMusicCoverProvider(file);
    Widget child;
    if (hostCover != null) {
      // 互联 host 的封面占位：经钉扎通道取字节（自签证书不能走 AppHttpImage）。
      child = Image(
        image: ResizeImage.resizeIfNeeded(
          size == null ? 512 : (size! * 2).round(),
          null,
          hostCover,
        ),
        fit: fit,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => placeholder,
      );
    } else if (file != null &&
        (file.startsWith('http://') || file.startsWith('https://'))) {
      // 在线封面走全应用代理装配 + 磁盘缓存（裸 Image.network 会绕过代理）。
      child = Image(
        image: ResizeImage.resizeIfNeeded(
          size == null ? 512 : (size! * 2).round(),
          null,
          musicRemoteCoverProvider(file),
        ),
        fit: fit,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => placeholder,
      );
    } else if (file != null && File(file).existsSync()) {
      child = Image.file(
        File(file),
        fit: fit,
        cacheWidth: size == null ? 512 : (size! * 2).round(),
        errorBuilder: (_, _, _) => placeholder,
      );
    } else if (embeddedFromPath != null) {
      // 按音频路径判等的图源（[MusicEmbeddedCoverImage]）：解码结果进图片缓存、按
      // 显示尺寸解码；字节缓存淘汰后滚回来仍命中同一张，不再重读文件、重解码
      // （BUG-5897）。读到第一帧之前、或这首没有内嵌封面时画占位。
      child = Image(
        image: ResizeImage.resizeIfNeeded(
          size == null ? 512 : (size! * 2).round(),
          null,
          MusicEmbeddedCoverImage(embeddedFromPath!),
        ),
        fit: fit,
        gaplessPlayback: true,
        frameBuilder:
            (BuildContext context, Widget image, int? frame, bool sync) =>
                frame == null ? placeholder : image,
        errorBuilder: (_, _, _) => placeholder,
      );
    } else {
      child = placeholder;
    }
    final Widget sized = SizedBox(
      width: size,
      height: size,
      child: AspectRatio(
        aspectRatio: aspectRatio,
        // NSFW 专辑的封面按图源认（拍板台 NCzkl6oLnf-adult-cover）：网格、详情、
        // 曲目行、播放条、播放页、队列、艺人头像都经这里，不用逐处传专辑 uid。
        child: MusicNsfwCover(
          coverPath: file,
          embeddedFromPath: embeddedFromPath,
          // 列表行 / 播放条的小缩略图压不下「已隐藏」图标，只模糊。
          showIcon: size == null || size! >= 64,
          child: child,
        ),
      ),
    );
    final BorderRadius? explicit = borderRadius;
    if (explicit != null) {
      return ClipRRect(borderRadius: explicit, child: sized);
    }
    // 材质封面框里：与框同一外形裁切（Cupertino 专辑是按尺寸取半径的连续曲率），
    // 内外轮廓重合、角上不露衬底。
    final ShelfCoverShape? shape = shelfCoverShapeOf(context);
    if (shape != null) return shape.clip(child: sized);
    return ClipRRect(
      borderRadius: FushiDesignTokens.of(context).radii.cardRadius,
      child: sized,
    );
  }
}

/// 专辑盘面扫描图（[MusicDiscArtIndex] 认出的本地文件）画进唱片色块
/// （[FushiCoverBlock.disc]）的唱片：[MusicDiscFace] 按量出的印刷区对正、轮毂
/// 透明，自带投影（原型 `.dc`：`0 10px 26px rgba(0,0,0,.55)`；投影在轮毂处裁掉，
/// 所以不能由色块画整圆投影）。
Widget musicDiscArtImage(String path) => MusicDiscFace(
  path: path,
  shadows: const <BoxShadow>[
    BoxShadow(color: Color(0x8C000000), offset: Offset(0, 10), blurRadius: 26),
  ],
);

/// [MusicCover] 同一套来源规则下的封面 provider（取色用，[size] 同显示尺寸）：
/// `http(s)://` 走 [musicRemoteCoverProvider]（磁盘缓存），本地文件走 [FileImage]；没有封面文件时
/// 用 [embeddedFromPath] 的内嵌封面（[MusicEmbeddedCoverImage]）；都没有返回 null。
ImageProvider? musicCoverImageProvider(
  String? coverPath, {
  double size = 64,
  String? embeddedFromPath,
}) {
  final String? file = coverPath;
  final int width = (size * 2).round();
  if (file == null || file.isEmpty) {
    final String? embedded = embeddedFromPath;
    return embedded == null || embedded.isEmpty
        ? null
        : ResizeImage.resizeIfNeeded(
            width,
            null,
            MusicEmbeddedCoverImage(embedded),
          );
  }
  if (file.startsWith('http://') || file.startsWith('https://')) {
    return ResizeImage.resizeIfNeeded(
      width,
      null,
      musicRemoteCoverProvider(file),
    );
  }
  final ImageProvider? host = fushiHostMusicCoverProvider(file);
  if (host != null) return ResizeImage.resizeIfNeeded(width, null, host);
  // 封面文件不在了（移走 / 删了还没重扫）：与 [MusicCover] 同样退回内嵌封面。
  if (!File(file).existsSync()) {
    return musicCoverImageProvider(
      null,
      size: size,
      embeddedFromPath: embeddedFromPath,
    );
  }
  return ResizeImage.resizeIfNeeded(width, null, FileImage(File(file)));
}

/// 专辑有没有封面来源（目录 / 缓存封面文件，或曲目内嵌封面）。没有时色块不放
/// [MusicCover]，交给色块画生成封面（与块底同一色相，设计稿 M2）。
bool musicHasCoverSource(String? coverPath, String? embeddedFromPath) =>
    (coverPath != null && coverPath.isNotEmpty) || embeddedFromPath != null;

/// 取色图源，与 [MusicCover] 同一条来源链（[musicCoverImageProvider]）：目录 / 缓存
/// 封面文件优先；没有时取曲目内嵌封面。都没有才给 null（中性色）。
///
/// 内嵌封面走按音频路径判等、缩到取色尺寸解码的 [MusicEmbeddedCoverImage]，同步给出：
/// 旧实现先等字节（[FutureBuilder]，每张滚进视口的块先按无图建一遍、字节到了再整块
/// 重建一遍），再拿 `MemoryImage(原图字节)` 取色——原尺寸解码整张内嵌大图，且字节缓存
/// （64 张）一淘汰就换了 key，滚回来又重解码、重取色（BUG-5897）。
class MusicCoverTintSource extends StatelessWidget {
  const MusicCoverTintSource({
    required this.coverPath,
    required this.embeddedFromPath,
    required this.builder,
    super.key,
  });

  final String? coverPath;
  final String? embeddedFromPath;
  final Widget Function(BuildContext context, ImageProvider? tint) builder;

  @override
  Widget build(BuildContext context) => builder(
    context,
    musicCoverImageProvider(
      coverPath,
      size: 128,
      embeddedFromPath: embeddedFromPath,
    ),
  );
}
