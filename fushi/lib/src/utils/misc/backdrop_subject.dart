/// 背景图（横版剧照 / 横幅）里主体的水平位置：色块按它把背景图挪开，让主体
/// 落在文字与封面之外的空处，而不是一律靠右铺。与设计系统无关（纯数据层）。
///
/// 为什么要它：色块的背景图槽按原比例靠右铺满整高（[FushiCoverBlock]）。这对
/// 16:9 剧照没问题（多数比色块窄，整张都露出来），但 MangaBaka / AniList 的横幅
/// 宽到 3:1～4.75:1、主体多在正中——靠右铺正好把人物压在起始侧渐隐与标题下面，
/// 右半边只剩纯色底（2026-12-12 用户：Horimiya 横幅）。
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:fushi_compute/fushi_compute.dart' show FushiComputeImage;

import 'package:fushi/src/utils/misc/image_analysis_cache.dart';
import 'package:fushi/src/utils/misc/image_provider_rgba.dart';

/// 主体分析的缩图长边：3:1 横幅约 160 × 54，够定位、量化开销可忽略。
const int kBackdropSubjectSampleSide = 160;

/// 主体在图里的水平位置（占图宽的比例，0 = 左缘，1 = 右缘）。
@immutable
class BackdropSubject {
  const BackdropSubject({
    required this.center,
    required this.start,
    required this.end,
  }) : assert(start <= center && center <= end);

  /// 前景质量的重心。
  final double center;

  /// 前景质量 5% 分位处（主体左缘）。
  final double start;

  /// 前景质量 95% 分位处（主体右缘）。
  final double end;

  /// 水平镜像（RTL：几何按 LTR 算再整体镜像，图本身不镜像）。
  BackdropSubject get mirrored =>
      BackdropSubject(center: 1 - center, start: 1 - end, end: 1 - start);

  @override
  bool operator ==(Object other) =>
      other is BackdropSubject &&
      other.center == center &&
      other.start == start &&
      other.end == end;

  @override
  int get hashCode => Object.hash(center, start, end);

  @override
  String toString() => 'BackdropSubject($start–$end, center $center)';
}

/// 缩图后交给 Rust 内核判主体（`FushiComputeImage.backdropSubject`，判据与阈值只在
/// native/fushi_compute/src/image/backdrop.rs 一份）：[backdropSubjectCache] 的分析
/// 实现。本文件只负责把 [ImageProvider] 变成像素（Flutter 图片管线）和承载结果。
/// 160 像素长边、最多约 2.5 万像素，内核远低于 1 ms，就在调用方 isolate 上同步调。
///
/// 没有清楚的主体 / 图读不出像素返回 null；图加载失败抛 [ImageLoadFailure]。
Future<BackdropSubject?> analyzeBackdropSubject(
  ImageProvider image,
  Duration? loadTimeout,
) async {
  final ImageRgba? sample = await sampleImageProviderRgba(
    image,
    maxSide: kBackdropSubjectSampleSide,
    loadTimeout: loadTimeout,
  );
  if (sample == null) return null;
  final ({double center, double start, double end})? found = FushiComputeImage
      .instance
      .backdropSubject(sample.pixels, sample.width, sample.height);
  return found == null
      ? null
      : BackdropSubject(
          center: found.center,
          start: found.start,
          end: found.end,
        );
}

/// 背景图 → 主体位置的进程内缓存（同一张背景图在首页 / 库页来回切换不重算；
/// 同路径换图后由 `evictLocalCoverCache` 清掉）。[FushiCoverBlock] 的背景图槽读它。
final ImageAnalysisCache<BackdropSubject> backdropSubjectCache =
    ImageAnalysisCache<BackdropSubject>(
      name: 'backdrop subject',
      analyze: analyzeBackdropSubject,
    );
