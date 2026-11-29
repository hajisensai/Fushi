/// 绘光的光场着色器（`shaders/lumiere_light_field.frag`，folia `light/lightFieldShader.ts` 的移植）：
/// 在图形组离屏图的每个像素上算体积光 × 烟雾、焦散、干涉、烟雾底色与眩光，按最大通道压缩一次。
/// 着色器没加载成功时调用方退回 CPU 网格近似。纯渲染工具，与设计系统无关。
library;

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/music/lyrics/visualizer/modes/lumiere/lumiere_math.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/lumiere/lumiere_profile.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/lumiere/lumiere_rig.dart';

Future<ui.FragmentProgram?>? _load;
ui.FragmentProgram? _program;

/// 后台加载光场着色器（重复调用只加载一次）。
void ensureLumiereLightFieldProgram() {
  _load ??= ui.FragmentProgram.fromAsset('shaders/lumiere_light_field.frag')
      .then<ui.FragmentProgram?>(
        (ui.FragmentProgram p) => _program = p,
        onError: (Object e) {
          debugPrint('[lumiere] light field shader unavailable: $e');
          return null;
        },
      );
}

/// 着色器已就绪。
bool get lumiereLightFieldReady => _program != null;

/// 两套光位交接时的烟雾、眩光、焦散、干涉（folia scene.ts 的 `blendRig`）：烟雾按 [k] 插值，
/// 眩光走自己的缓动 [glareK]，焦散与干涉前半段是上一个光位的（渐弱）、后半段是新光位的（渐强）。
LightRig blendLumiereRig(LightRig from, LightRig to, double k, double glareK) {
  final GlareSpec? a = from.glare;
  final GlareSpec? b = to.glare;
  GlareSpec? glare;
  if (a != null && b != null) {
    glare = GlareSpec(
      x: lerpD(a.x, b.x, glareK),
      y: lerpD(a.y, b.y, glareK),
      radius: lerpD(a.radius, b.radius, glareK),
      intensity: lerpD(a.intensity, b.intensity, glareK),
      streak: lerpD(a.streak, b.streak, glareK),
    );
  } else if (k < 0.5) {
    glare = a?.copyWith(intensity: a.intensity * (1 - k * 2));
  } else {
    glare = b?.copyWith(intensity: b.intensity * (k * 2 - 1));
  }
  final CausticSpec? caustic = k < 0.5
      ? from.caustic?.faded(1 - k * 2)
      : to.caustic?.faded(k * 2 - 1);
  final WaveSpec? wave = k < 0.5
      ? from.wave?.withStrength((from.wave?.strength ?? 0) * (1 - k * 2))
      : to.wave?.withStrength((to.wave?.strength ?? 0) * (k * 2 - 1));
  return LightRig(
    beams: const <BeamSpec>[],
    fog: FogSpec.lerp(from.fog, to.fog, k),
    glare: glare,
    caustic: caustic,
    wave: wave,
  );
}

/// 用光场着色器在 [canvas]（离屏图的物理像素坐标，原点在画面左上角）上画满 [pixelWidth]×[pixelHeight]。
/// [inverse] 是像素 → 场景逻辑坐标的仿射 (a, b, c, d, e, f)：x = a·fx + b·fy + e，y = c·fx + d·fy + f。
/// 着色器未就绪返回 false。
bool paintLumiereLightField(
  Canvas canvas, {
  required int pixelWidth,
  required int pixelHeight,
  required Float64List inverse,
  required double width,
  required double height,
  required double time,
  required List<ResolvedBeam> beams,
  required LightRig rig,
  required double fogScale,
  required Rgb color,
  required double glareScale,
  required int octaves,
  TextRegion? textRegion,
}) {
  final ui.FragmentProgram? program = _program;
  if (program == null) return false;
  final double aspect = width / height;
  final List<ResolvedBeam> lit = beams.length <= kMaxBeams
      ? beams
      : (List<ResolvedBeam>.of(beams)..sort(
              (ResolvedBeam a, ResolvedBeam b) =>
                  b.intensity.compareTo(a.intensity),
            ))
            .take(kMaxBeams)
            .toList();
  final ui.FragmentShader shader = program.fragmentShader();
  int i = 0;
  void put(double v) => shader.setFloat(i++, v);
  for (int k = 0; k < 6; k++) {
    put(inverse[k]);
  }
  put(width);
  put(height);
  put(time);
  put(lit.length.toDouble());
  final FogSpec fog = rig.fog;
  put(fog.density * fogScale);
  put(fog.tyndallBase);
  put(fog.scale);
  put(fog.warp);
  put(fog.driftX);
  put(fog.driftY);
  put(fog.ambient * fogScale);
  put(octaves.toDouble());
  put(color.r);
  put(color.g);
  put(color.b);
  put(0);
  final GlareSpec? glare = rig.glare;
  put(glare == null ? 0 : glare.x * aspect);
  put(glare?.y ?? 0);
  put(glare?.radius ?? 0);
  put(glare == null ? 0 : glare.intensity * glareScale);
  put(glare?.streak ?? 0);
  put(0);
  put(0);
  put(0);
  put(color.r);
  put(color.g);
  put(color.b);
  put(0);
  final CausticSpec? caustic = rig.caustic;
  final CausticFloor? floor = caustic?.floor;
  put(caustic?.scale ?? 0);
  put(caustic?.speed ?? 0);
  put(caustic?.inBeam ?? 0);
  put(caustic == null ? 0 : 1);
  put((floor?.cx ?? 0) * aspect);
  put(floor?.cy ?? 0);
  put((floor?.rx ?? 0) * aspect);
  put(floor?.ry ?? 0);
  put((floor?.strength ?? 0) * glareScale);
  put(0);
  put(0);
  put(0);
  final WaveSpec? wave = rig.wave;
  put(wave == null ? 0 : wave.mode.index + 1.0);
  put(wave?.frequency ?? 0);
  put(wave?.speed ?? 0);
  put((wave?.strength ?? 0) * glareScale);
  put((wave?.cx ?? 0) * aspect);
  put(wave?.cy ?? 0);
  put(wave?.radius ?? 0);
  put(wave?.separation ?? 0);
  final TextRegion? region = textRegion;
  put(region == null ? 0 : region.cx * aspect);
  put(region?.cy ?? 0);
  put(region == null ? 1 : region.w * aspect / 2);
  put(region == null ? 1 : region.h / 2);
  put(region != null && wave != null ? wave.shield : 0);
  put(0);
  put(0);
  put(0);
  for (int k = 0; k < 6; k++) {
    if (k >= lit.length) {
      for (int z = 0; z < 24; z++) {
        put(0);
      }
      continue;
    }
    final ResolvedBeam b = lit[k];
    final GoboSpec? gobo = b.gobo;
    put(b.ox);
    put(b.oy);
    put(b.dx);
    put(b.dy);
    put(b.halfWidth);
    put(b.tanSpread);
    put(b.softness);
    put(b.length);
    put(b.intensity);
    put(b.streaks);
    put(b.streakFreq);
    put(b.streakPhase);
    put(b.color.r);
    put(b.color.g);
    put(b.color.b);
    put(b.core);
    put(gobo == null ? 0 : gobo.pattern.index + 1.0);
    put(gobo?.frequency ?? 0);
    put(gobo?.duty ?? 0);
    put(b.goboPhase);
    put(b.spectrum);
    put(b.reach);
    put(0);
    put(0);
  }
  canvas.drawRect(
    Rect.fromLTWH(0, 0, pixelWidth.toDouble(), pixelHeight.toDouble()),
    Paint()..shader = shader,
  );
  shader.dispose();
  return true;
}

/// 运镜（`translate(w/2, h/2) · rotate · scale · translate(−w/2 + tx, −h/2 + ty)`）在 [pixelRatio] 下的
/// 逆：离屏图物理像素 → 场景逻辑坐标，按 (a, b, c, d, e, f) 排。
Float64List lumiereInverseCamera({
  required double width,
  required double height,
  required double scale,
  required double rotation,
  required double tx,
  required double ty,
  required double pixelRatio,
}) {
  final double cr = math.cos(rotation);
  final double sr = math.sin(rotation);
  final double k = 1 / (scale * pixelRatio);
  final double cx = width / 2;
  final double cy = height / 2;
  final double t0x = -cx + tx;
  final double t0y = -cy + ty;
  return Float64List.fromList(<double>[
    cr * k,
    sr * k,
    -sr * k,
    cr * k,
    -(cr * cx + sr * cy) / scale - t0x,
    -(-sr * cx + cr * cy) / scale - t0y,
  ]);
}
