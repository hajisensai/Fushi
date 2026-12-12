/// 绘光的整组 bloom（folia `pixi/bloomFilter.ts` + `lumiere/types.ts` 的 `LUMIERE_BLOOM`）：
/// 图形组（光场、背景碎片、星空、线稿、浮尘）与文字组（十字爆闪、歌词的径迹 / 光晕 / 字 / 闪点）
/// 各自原样画一遍，再把同一组的半分辨率快照按亮部阈值提取、用几条不同半径的高斯模糊加亮叠回去。
///
/// folia 的 dual filter 是「逐级半分辨率降采样 → 逐级上采样叠加同级」：第 k 级约等于 σ≈2^k 物理像素
/// 的高斯，上采样时同级乘 spread 叠加。这里把相邻两级并成一条带（[lumiereBloomBands]），每条带
/// 一次 Impeller 内置模糊（内部自己降采样），一组只要一张离屏快照。逐级用片元着色器照搬的版本
/// 每帧要 26 张离屏图，Windows Impeller 实测整帧 p50 39 ms / p95 260 ms（26 fps），本版 p50 3 ms。
/// 与 folia 的差别：阈值没有软膝（直接减阈值），合成是加亮混合、各通道到 1 截断，
/// folia 合成时按最大通道整体压回、只让一小部分变白——极亮处这里更偏白。纯渲染工具，与设计系统无关。
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

/// 一组的 bloom 参数（folia `BloomPreset`）。
@immutable
class LumiereBloomPreset {
  const LumiereBloomPreset({
    required this.strength,
    required this.threshold,
    required this.levels,
    required this.spread,
  });

  /// 叠加强度。
  final double strength;

  /// 亮部阈值（按最大通道，预乘颜色）。
  final double threshold;

  /// 降采样级数（1/2 .. 1/2^levels）。
  final int levels;

  /// 每级上采样时同级的权重。
  final double spread;
}

/// 图形组：阈值高一些，只让光源与光柱芯发晕（folia `LUMIERE_BLOOM.graphics`）。
const LumiereBloomPreset kLumiereGraphicsBloom = LumiereBloomPreset(
  strength: 1.5,
  threshold: 0.42,
  levels: 6,
  spread: 0.9,
);

/// 文字组（folia `LUMIERE_BLOOM.text`）。
const LumiereBloomPreset kLumiereTextBloom = LumiereBloomPreset(
  strength: 1.15,
  threshold: 0.12,
  levels: 5,
  spread: 0.95,
);

/// 一组 bloom 的模糊带：(σ 物理像素, 权重)。相邻两级并一条带，σ 取两级按权重的平均，
/// 权重是两级之和（最深一级权重 1，其余 spread，同 folia 上采样的叠加）。
List<(double, double)> lumiereBloomBands(LumiereBloomPreset preset) {
  final int levels = preset.levels.clamp(1, 8);
  final List<(double, double)> out = <(double, double)>[];
  for (int k = 1; k <= levels; k += 2) {
    double weight = 0;
    double sigma = 0;
    for (int j = k; j <= math.min(k + 1, levels); j++) {
      final double w = j == levels ? 1 : preset.spread;
      weight += w;
      sigma += w * math.pow(2, j).toDouble();
    }
    out.add((sigma / weight, weight));
  }
  return out;
}

/// 把一组（已按运镜画好、逻辑坐标铺满 [size] 的 [group]）带 bloom 画到 [canvas] 上。
/// [strength] 已乘上调参倍率；为 0 时原样画回。[pixelRatio] 是物理像素 / 逻辑像素，
/// 模糊半径按物理像素给（与 folia 的各级尺寸对应）。
void paintLumiereBloomGroup(
  Canvas canvas,
  ui.Picture group,
  Size size, {
  required LumiereBloomPreset preset,
  required double strength,
  required double pixelRatio,
}) {
  canvas.drawPicture(group);
  if (strength <= 0 || size.isEmpty) return;
  // 第一级本来就是半分辨率：快照直接按半分辨率画，模糊也从这里起。
  final int hw = math.max(1, (size.width * pixelRatio / 2).round());
  final int hh = math.max(1, (size.height * pixelRatio / 2).round());
  final ui.PictureRecorder recorder = ui.PictureRecorder();
  Canvas(recorder)
    ..scale(hw / size.width, hh / size.height)
    ..drawPicture(group);
  final ui.Picture scaled = recorder.endRecording();
  final ui.Image half = scaled.toImageSync(hw, hh);
  scaled.dispose();
  final Rect src = Rect.fromLTWH(0, 0, hw.toDouble(), hh.toDouble());
  final Rect dst = Offset.zero & size;
  for (final (double sigma, double weight) in lumiereBloomBands(preset)) {
    final double w = weight * strength;
    final double s = sigma / pixelRatio;
    canvas.drawImageRect(
      half,
      src,
      dst,
      Paint()
        ..blendMode = BlendMode.plus
        ..filterQuality = FilterQuality.low
        ..imageFilter = ui.ImageFilter.compose(
          outer: ui.ImageFilter.blur(
            sigmaX: s,
            sigmaY: s,
            tileMode: TileMode.decal,
          ),
          // 亮部提取：光与字的亮度都在 alpha 上（光场 alpha = 最大通道、未预乘的颜色是色相），
          // 所以只动 alpha：减阈值再乘带权重，色相不变（矩阵作用在未预乘颜色上，平移列按 0..255）。
          inner: ColorFilter.matrix(<double>[
            1, 0, 0, 0, 0, //
            0, 1, 0, 0, 0, //
            0, 0, 1, 0, 0, //
            0, 0, 0, w, -preset.threshold * w * 255,
          ]),
        ),
    );
  }
  // 图已录进显示列表（显示列表持有引用），这里只放掉 Dart 侧句柄。
  half.dispose();
}
