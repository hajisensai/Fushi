import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:fushi_compute/fushi_compute.dart';

import 'package:fushi/src/media/async_file_existence_cache.dart';
import 'package:fushi/src/media/video/cover_ui/cover_aspect_probe.dart';
import 'package:fushi/src/utils/components/prebaked_blur_image.dart';
import 'package:fushi/src/utils/misc/image_analysis_cache.dart';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;

/// BUG-959：本地媒体封面统一解码上限（物理像素宽）。
///
/// 封面卡槽最宽约 200 逻辑像素，最高 dpr(3) 下约 600 物理像素，720 仍有富余且清晰；
/// 而封面源常是视频原生分辨率（1080p/4K）或 EPUB 原始封面（常 1600×2400），不降采样
/// 会整帧解码进 Flutter ImageCache（默认 100MB/1000 张）——十几张 1080p 或 3 张 4K
/// 即撑爆上限，滚动时 LRU 反复淘汰→重解码全帧，产生持续卡顿与高内存。
const int kLocalCoverDecodePixelWidth = 720;

/// 有声书迷你条等极小封面（约 36 逻辑像素）的解码上限，进一步省内存。
const int kMiniCoverDecodePixelWidth = 144;

/// 首页活动时间轴缩略图（40×56 / 68×40）的解码上限。
///
/// 取 192 而非默认 720：覆盖 3x DPR 仍有余量，同时把活动列表中几十张封面的
/// 解码内存压到约 1/14，避免滚动时 ImageCache 淘汰与重解码抖动。
const int kActivityCoverDecodePixelWidth = 192;

/// 给本地文件封面 [ImageProvider] 套解码上限。
///
/// [ResizeImage] 只按 [width] 上限降采样（`allowUpscaling: false` 保证不放大、不裁切、
/// 小于上限的源原样解码），把「原生分辨率整帧」收敛到「卡槽够用的物理像素」。
/// 缺失文件由上层 `errorBuilder` / `frameBuilder` 兜底，不需要事先同步 `existsSync`。
///
/// `.avif`（漫画页图当封面、AVIF 封面）Flutter 自带 codec 在多数平台解不开，交给
/// [AvifFileImage] 走原生内核，同样按 [width] 只缩不放。
///
/// 用过的每个 [width] 都记进 [_resizedFileImageWidths]：解码宽度是 [ImageCache] 键的
/// 一部分，[evictLocalCoverCache] 要按这张表把同一路径的每个宽度键都清掉。
ImageProvider resizedFileImage(
  File file, {
  int width = kLocalCoverDecodePixelWidth,
}) {
  _resizedFileImageWidths.add(width);
  return isAvifPath(file.path)
      ? AvifFileImage(file, maxWidth: width)
      : ResizeImage(FileImage(file), width: width, allowUpscaling: false);
}

/// [path] 的封面图源（限尺寸解码）；没有路径或文件已知不在时为 null。可在 build 里调：
/// 存在性读 [LocalCoverPresence]，不做同步 IO。
ImageProvider? presentCoverImage(
  String? path, {
  int width = kLocalCoverDecodePixelWidth,
}) => LocalCoverPresence.instance.mayExist(path)
    ? resizedFileImage(File(path!), width: width)
    : null;

/// 把一张来路不明的封面换成按 [width] 解码：封面多半已包过一层 [ResizeImage]，而它
/// 不能嵌套（内层断言 `getTargetSize == null`，图直接加载失败），所以先剥掉再包；
/// [AvifFileImage] 自带宽度上限，换掉上限即可。
///
/// 与 [resizedFileImage] 一样把 [width] 记进 [_resizedFileImageWidths]：同路径覆盖写
/// 后这个宽度的旧解码也要清掉。
ImageProvider redecodedImage(ImageProvider source, {required int width}) {
  _resizedFileImageWidths.add(width);
  ImageProvider base = source;
  while (base is ResizeImage) {
    base = base.imageProvider;
  }
  return base is AvifFileImage
      ? AvifFileImage(base.file, maxWidth: width)
      : ResizeImage(base, width: width, allowUpscaling: false);
}

/// [source] 套着比 [width] 小的解码上限时换成按 [width] 解码；没有上限、或上限已够
/// 大的原样返回（多包一层就是多一次解码，远端图还会多一次下载）。
ImageProvider decodedAtLeast(ImageProvider source, {required int width}) {
  final int? cap = switch (source) {
    final ResizeImage image => image.width,
    final AvifFileImage image => image.maxWidth,
    _ => null,
  };
  return cap == null || cap >= width
      ? source
      : redecodedImage(source, width: width);
}

/// 整宽横幅的解码宽度档位（物理像素）。最高一档封顶内存：2560×1440 约 14 MB。
const List<int> _kBannerDecodeSteps = <int>[
  kLocalCoverDecodePixelWidth,
  1280,
  1920,
  2560,
];

/// 横幅画成 [physicalWidth] 物理像素宽时该用的解码宽度：取不小于它的最近一档。分档
/// 而不是逐像素跟随——宽度是 [ImageCache] 键的一部分，拖动窗口时每一帧都会是新键。
int bannerDecodeWidth(double physicalWidth) => _kBannerDecodeSteps.firstWhere(
  (int step) => step >= physicalWidth,
  orElse: () => _kBannerDecodeSteps.last,
);

/// 本进程里 [resizedFileImage] 出现过的全部解码宽度（含默认 720）。
///
/// 同一路径按不同宽度取图（作品详情页背景 1280 / logo 640、库页 720、迷你条 144……）
/// 在 [ImageCache] 里是不同的键；只驱逐默认宽度的话，同路径覆盖写（BUG-2737 重刮
/// 换身份写 `fanart.<ext>`）后非默认宽度的页面仍画旧图。
final Set<int> _resizedFileImageWidths = <int>{kLocalCoverDecodePixelWidth};

/// 路径扩展名是不是 `.avif`（大小写不敏感）。导入 / 下载 / 直读缓存都按真实字节定
/// 扩展名，所以扩展名就是格式。
bool isAvifPath(String path) => path.toLowerCase().endsWith('.avif');

/// 本地 AVIF 文件的 [ImageProvider]：后台 isolate 里用原生内核（native/fushi_compute 的
/// image/avif.rs）解成 RGBA，再经 [ui.ImageDescriptor.raw] 交给引擎；[maxWidth] 与
/// `ResizeImage(width:, allowUpscaling: false)` 同义（只缩不放、按宽等比）。
///
/// 不能套 [ResizeImage]：它只会把缩放参数塞进「编码字节 → codec」的 decode 回调，而
/// AVIF 正是那个 codec 解不开的格式。
@immutable
class AvifFileImage extends ImageProvider<AvifFileImage> {
  const AvifFileImage(this.file, {this.maxWidth});

  final File file;

  /// 解码宽度上限（物理像素）；null = 原尺寸。
  final int? maxWidth;

  @override
  Future<AvifFileImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<AvifFileImage>(this);

  @override
  ImageStreamCompleter loadImage(
    AvifFileImage key,
    ImageDecoderCallback decode,
  ) => MultiFrameImageStreamCompleter(
    codec: _loadCodec(key),
    scale: 1,
    debugLabel: key.file.path,
    informationCollector: () => <DiagnosticsNode>[
      ErrorDescription('Path: ${file.path}'),
    ],
  );

  Future<ui.Codec> _loadCodec(AvifFileImage key) async {
    final Uint8List bytes = await key.file.readAsBytes();
    final ({Uint8List rgba, int width, int height})? decoded =
        await runIsolateWithRoots(() => decodeAvifToRgba(bytes));
    if (decoded == null) {
      // 与 FileImage 处理空文件同理：坏图不留在缓存里，换好文件后能重新加载。
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(key));
      throw StateError('${key.file.path} could not be decoded as AVIF.');
    }
    final ui.ImmutableBuffer buffer = await ui.ImmutableBuffer.fromUint8List(
      decoded.rgba,
    );
    final ui.ImageDescriptor descriptor = ui.ImageDescriptor.raw(
      buffer,
      width: decoded.width,
      height: decoded.height,
      pixelFormat: ui.PixelFormat.rgba8888,
    );
    final int? limit = key.maxWidth;
    return descriptor.instantiateCodec(
      targetWidth: limit != null && limit < decoded.width ? limit : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AvifFileImage &&
      other.file.path == file.path &&
      other.maxWidth == maxWidth;

  @override
  int get hashCode => Object.hash(file.path, maxWidth);

  @override
  String toString() =>
      '${objectRuntimeType(this, 'AvifFileImage')}("${file.path}", maxWidth: $maxWidth)';
}

/// AVIF 字节 → RGBA8888（原生解码 + 3 通道补 alpha，两次 FFI）；解不开返回 null。
/// 顶层函数：给 [Isolate.run] 用，闭包只捕获字节。
({Uint8List rgba, int width, int height})? decodeAvifToRgba(Uint8List bytes) {
  final FfcDecodedImage? d = FushiComputeImage.instance.decode(bytes);
  if (d == null) return null;
  final Uint8List rgba = d.channels == 4
      ? d.pixels
      : FushiComputeImage.instance.toRgba8(
          d.pixels,
          d.channels,
          d.width,
          d.height,
        );
  return (rgba: rgba, width: d.width, height: d.height);
}

/// 换封面（同路径覆盖写）后驱逐该路径的**全部**旧解码缓存条目。
///
/// [ImageCache] 按 provider key 存条目：裸 [FileImage] 与 [resizedFileImage]
/// （[ResizeImage] 包装键）是**两个不同的 key**——只驱逐 FileImage 的话，走降采样
/// 渲染的卡片重建时仍命中旧解码，用户看到的还是换之前那张图（游戏封面卡与视频
/// 封面同坑，见 `setVideoCoverFromPickedFile` 注释）。两个键都清才干净。
///
/// 同理清掉按 provider 记忆的派生结果（宽高比 / 垫底主色、预烘焙模糊），否则换了
/// 封面卡片仍按旧图的槽向与底色画。
Future<void> evictLocalCoverCache(String path) async {
  final File file = File(path);
  for (final ImageProvider provider in <ImageProvider>[
    FileImage(file),
    // 每个用过的解码宽度各是一个键（见 [_resizedFileImageWidths]），都要清。
    for (final int width in _resizedFileImageWidths.toList())
      resizedFileImage(file, width: width),
  ]) {
    // 先清 ImageCache 再推进代际号：反过来的话，两步之间 resolve 到的仍是旧
    // completer（旧字节），却记下了新代际号，旧图结果就能通过代际校验进缓存。
    // 这个顺序下夹缝里 resolve 到的是新 completer + 旧代际号，最坏只是新图结果
    // 不进缓存（下次重挂再算一次），不会错。
    await provider.evict();
    CoverProbeMemo.evict(provider);
    evictPrebakedBlur(provider);
    // 取色种子、背景图主体位置等按图缓存的分析结果（代际号已由上面推进）。
    ImageAnalysisCache.evictEverywhere(provider);
  }
  // 这条路径上的文件刚写好或刚删掉。只探它自己：批量刮削逐张走到这里。
  LocalCoverPresence.instance.recheck(path);
}
