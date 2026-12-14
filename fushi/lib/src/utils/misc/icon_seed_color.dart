/// 图片 → 主题种子色：「主题色跟随图标」、封面卡 / 详情页的封面取色、页面背景图
/// 取色候选共用。本文件只负责把图变成小尺寸像素（Flutter 图片管线）和把计算放进
/// 后台 isolate；取色本身（Celebi 量化 + Score，与 Flutter
/// `ColorScheme.fromImageProvider` 同一套流程）在 Rust 内核，只有那一份：
/// `FushiComputeImage.seedColors` → native/fushi_compute/src/image/seed_color.rs。
/// 与 `fromImageProvider` 的两点区别（口径在 Rust 侧）：透明像素不参与（自定义图标
/// 常是透明底，透明区的 RGB 是任意值，算进去会把种子拉偏）；整张图都是灰阶时得到
/// 灰种子而不是 Score 的谷歌蓝兜底。
library;

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:fushi_compute/fushi_compute.dart' show FushiComputeImage;
import 'package:fushi_core/fushi_core.dart' show computeWithRoots;

/// 取色解码边长：与 `ColorScheme.fromImageProvider` 的 112 同量级，够量化用。
const int kIconSeedDecodeWidth = 112;

/// 非预乘 RGBA8888 像素 → 种子色 ARGB；没有可用像素返回 null。
///
/// 有彩色时是评分最高的那个颜色；整张图都是灰阶时是灰——灰图标就该得到灰主题
/// （`buildFushiColorScheme` 对无彩度种子走 monochrome）。同步调 Rust 内核（约 8～18 ms），
/// UI isolate 上不要直接调，用下面的 `extract*`。
int? iconSeedFromRgba(Uint8List rgba) =>
    seedCandidatesFromRgba(rgba, 1).firstOrNull;

/// 一张图的多个候选种子色（ARGB，按适合程度排序，最多 [desired] 个）：给「页面
/// 背景图取色」让用户挑。候选之间色相错开，不会是同一种颜色的深浅；整张图都是
/// 灰阶时只有一个灰。没有可用像素返回空表。同步调 Rust 内核，同 [iconSeedFromRgba]。
List<int> seedCandidatesFromRgba(Uint8List rgba, int desired) =>
    FushiComputeImage.instance.seedColors(rgba, desired);

/// 解码图片字节（按 [kIconSeedDecodeWidth] 缩小）并在后台 isolate 取种子色；
/// 解不出来返回 null。
Future<int?> extractIconSeedArgb(Uint8List encoded) async {
  final ui.Codec codec = await ui.instantiateImageCodec(
    encoded,
    targetWidth: kIconSeedDecodeWidth,
  );
  final ui.Image image;
  try {
    image = (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
  try {
    final ByteData? raw = await image.toByteData(
      format: ui.ImageByteFormat.rawStraightRgba,
    );
    if (raw == null) return null;
    return await computeWithRoots(
      iconSeedFromRgba,
      raw.buffer.asUint8List(raw.offsetInBytes, raw.lengthInBytes),
    );
  } finally {
    image.dispose();
  }
}

/// 解码图片字节（按 [kIconSeedDecodeWidth] 缩小）并在后台 isolate 取最多
/// [desired] 个候选种子色；解不出来返回空表。
Future<List<int>> extractImageSeedCandidates(
  Uint8List encoded, {
  required int desired,
}) async {
  final ui.Codec codec = await ui.instantiateImageCodec(
    encoded,
    targetWidth: kIconSeedDecodeWidth,
  );
  final ui.Image image;
  try {
    image = (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
  try {
    final ByteData? raw = await image.toByteData(
      format: ui.ImageByteFormat.rawStraightRgba,
    );
    if (raw == null) return const <int>[];
    final Uint8List rgba = raw.buffer.asUint8List(
      raw.offsetInBytes,
      raw.lengthInBytes,
    );
    return await computeWithRoots(
      (Uint8List bytes) => seedCandidatesFromRgba(bytes, desired),
      rgba,
    );
  } finally {
    image.dispose();
  }
}

/// 把任意 [ImageProvider]（封面 / 剧照）解析成图后，缩到长边不超过
/// [kIconSeedDecodeWidth] 取非预乘 RGBA，在后台 isolate 跑 [iconSeedFromRgba]。
///
/// 取代 `ColorScheme.fromImageProvider` 做封面取色：那条路在 UI isolate 上同步跑
/// Celebi 量化，且透明 / 全灰阶图会落到 Score 的谷歌蓝兜底（无封面占位是透明
/// 1×1 图，整张卡会被染成蓝色）。这里透明像素不参与、灰阶图得到灰种子，没有可用
/// 像素返回 null（调用方退回中性色）。图片加载失败抛出错误。
///
/// [loadTimeout] 为 null 时不设超时：加载不完的请求一直挂着，不起定时器。
Future<int?> extractImageProviderSeedArgb(
  ImageProvider provider, {
  Duration? loadTimeout = const Duration(seconds: 10),
}) async {
  final ImageStream stream = provider.resolve(ImageConfiguration.empty);
  final Completer<ImageInfo> loaded = Completer<ImageInfo>();
  late final ImageStreamListener listener;
  listener = ImageStreamListener(
    (ImageInfo info, bool _) {
      stream.removeListener(listener);
      if (!loaded.isCompleted) loaded.complete(info);
    },
    onError: (Object error, StackTrace? stack) {
      stream.removeListener(listener);
      if (!loaded.isCompleted) loaded.completeError(error, stack);
    },
  );
  stream.addListener(listener);
  final ImageInfo info;
  try {
    info = loadTimeout == null
        ? await loaded.future
        : await loaded.future.timeout(loadTimeout);
  } on TimeoutException {
    stream.removeListener(listener);
    rethrow;
  }
  final ui.Image scaled;
  try {
    final ui.Image source = info.image;
    final int longest = source.width > source.height
        ? source.width
        : source.height;
    if (longest <= 0) return null;
    final double scale = longest > kIconSeedDecodeWidth
        ? kIconSeedDecodeWidth / longest
        : 1;
    final int w = (source.width * scale).round().clamp(1, kIconSeedDecodeWidth);
    final int h = (source.height * scale).round().clamp(
      1,
      kIconSeedDecodeWidth,
    );
    final ui.PictureRecorder recorder = ui.PictureRecorder();
    paintImage(
      canvas: ui.Canvas(recorder),
      rect: ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
      image: source,
      filterQuality: ui.FilterQuality.low,
    );
    final ui.Picture picture = recorder.endRecording();
    try {
      scaled = await picture.toImage(w, h);
    } finally {
      picture.dispose();
    }
  } finally {
    info.dispose();
  }
  try {
    final ByteData? raw = await scaled.toByteData(
      format: ui.ImageByteFormat.rawStraightRgba,
    );
    if (raw == null) return null;
    return await computeWithRoots(
      iconSeedFromRgba,
      raw.buffer.asUint8List(raw.offsetInBytes, raw.lengthInBytes),
    );
  } finally {
    scaled.dispose();
  }
}
