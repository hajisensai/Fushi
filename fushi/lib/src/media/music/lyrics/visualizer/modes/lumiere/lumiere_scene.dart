/// 绘光的场景：按节目单取当前镜头的光位，把体积光（烟雾网格 + 逐束光网格）、眩光、焦散 / 干涉、线稿、
/// 星空与光雨、浮尘、背景歌词、歌词窗口、十字爆闪、前景散景、画框与片尾卡画到一张画布上。
/// folia 用 Pixi + 片元着色器逐像素算光场；这里在 CPU 上按网格顶点算同一个光场公式，用 drawVertices 插值，
/// 小精灵（光点、星芒、散景、光丝）与字形都拼成图集用 drawRawAtlas 一次画完。
library;

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_runtime.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_theme.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/lumiere/lumiere_bloom.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/lumiere/lumiere_catalog.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/lumiere/lumiere_echo.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/lumiere/lumiere_glyph_atlas.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/lumiere/lumiere_light_field.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/lumiere/lumiere_line_art.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/lumiere/lumiere_math.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/lumiere/lumiere_profile.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/lumiere/lumiere_program.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/lumiere/lumiere_rig.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/lumiere/lumiere_text.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/lumiere/lumiere_theme_icons.dart';

// ---------------------------------------------------------------------------
// 调色
// ---------------------------------------------------------------------------

const Rgb _unlitCool = Rgb(0.62, 0.68, 0.8);

/// 主题色换算成光色：按最亮的通道拉满（太暗的颜色退回香槟金）。
Rgb _glowOf(Rgb c) {
  final double p = c.peak;
  return p < 0.04 ? kChampagne : c.scale(1 / p);
}

class LumierePalette {
  const LumierePalette({
    required this.light,
    required this.lit,
    required this.unlit,
    required this.field,
  });

  /// folia `resolveLumierePalette`：themeMix 为主题色占比。
  factory LumierePalette.resolve({
    required Color accent,
    required Color primary,
    required Color secondary,
    required Color background,
    required double themeMix,
  }) {
    final double mix = clamp01(themeMix);
    Rgb light = kChampagne
        .mix(Rgb.of(accent), 0.18)
        .mix(_glowOf(Rgb.of(accent)), mix);
    light = light.scale(1 / math.max(light.peak, 1e-3));
    final Rgb warmLit = light.mix(kWhite, 0.2);
    final Rgb lit = warmLit.mix(_glowOf(Rgb.of(primary)).mix(kWhite, 0.2), mix);
    final Rgb unlit = light
        .mix(_unlitCool, 0.55)
        .mix(_glowOf(Rgb.of(secondary)).mix(_unlitCool, 0.35), mix);
    return LumierePalette(
      light: light,
      lit: lit,
      unlit: unlit,
      field: Rgb.of(background),
    );
  }

  final Rgb light;
  final Rgb lit;
  final Rgb unlit;
  final Rgb field;
}

// ---------------------------------------------------------------------------
// 每帧参数
// ---------------------------------------------------------------------------

enum LumiereQuality { full, balanced, low }

class LumiereSettings {
  const LumiereSettings({
    this.lightIntensity = 1,
    this.audioResponse = 1,
    this.fogDensity = 1,
    this.darkField = 0.75,
    this.moteAmount = 1,
    this.bloom = 1,
    this.textBloom = 1,
    this.unlitOpacity = 0.22,
    this.neighbors = 2,
    this.decay = 1,
    this.echo = 1,
    this.fogOctaves = 5,
    this.lineArt = true,
    this.themeIcons = true,
    this.frontBokeh = true,
    this.trails = true,
    this.hideTrails = false,
    this.overlayFrame = true,
    this.textOnly = false,
    this.quality = LumiereQuality.full,
  });
  final double lightIntensity;
  final double audioResponse;
  final double fogDensity;
  final double darkField;
  final double moteAmount;
  final double bloom;
  final double textBloom;
  final double unlitOpacity;
  final int neighbors;
  final double decay;
  final double echo;
  final int fogOctaves;
  final bool lineArt;

  /// 主题图标（folia `themeIcons`，独立于线稿开关；只画文字时不画）。
  final bool themeIcons;
  final bool frontBokeh;
  final bool trails;
  final bool hideTrails;
  final bool overlayFrame;
  final bool textOnly;
  final LumiereQuality quality;
}

class LumiereFrame {
  const LumiereFrame({
    required this.time,
    required this.animTime,
    required this.motion,
    required this.palette,
    required this.settings,
    required this.fontScale,
    required this.lightBackground,
    this.bass = 0,
    this.treble = 0,
    this.power = 0,
    this.cameraMotion = 1,
    this.keywords,
    this.devicePixelRatio = 1,
  });

  /// 物理像素 / 逻辑像素：字形图集按物理字号选档。
  final double devicePixelRatio;

  /// 歌曲时间（秒）。
  final double time;

  /// 动画时间（秒）：开着动态效果时随墙钟走，关掉时为 0（静止画面）。
  final double animTime;
  final bool motion;

  /// 平滑后的音频（0..1，见 `LumiereAudioSampler`）：低频推光束、响度抬烟雾、高频点亮浮尘。
  final double bass;
  final double treble;
  final double power;

  /// 主题强度对运镜浮动的倍数（0.6 / 1 / 1.4）。
  final double cameraMotion;

  /// 按词着色的主题；null = 不着色（没有主题或关了「关键字着色」）。
  final LyricVisualizerTheme? keywords;
  final LumierePalette palette;
  final LumiereSettings settings;
  final double fontScale;
  final bool lightBackground;
}

// ---------------------------------------------------------------------------
// 关键字着色（folia `text/keywordColors.ts`）
// ---------------------------------------------------------------------------

/// 各处关键字色的占比（其余是光色）：字身、光晕、闪点、十字爆闪、背景碎片。
abstract final class LumiereKeywordMix {
  static const double glyph = 0.6;
  static const double halo = 0.75;
  static const double star = 0.55;
  static const double burst = 0.7;
  static const double echo = 0.3;
}

/// 闪点在关键字光色之上再掺多少白（普通字是 0.5）。
const double kLumiereKeywordStarWhite = 0.35;

/// 关键字的光晕比普通字亮一点，颜色才看得出来。
const double kLumiereKeywordHaloGain = 1.25;

/// 关键字色与光色按 [amount] 混合，最亮通道拉回光色的亮度：只取关键字的色相与饱和度，深色关键字
/// 照样能在光里读出颜色（folia `keywordLight`）。
Rgb lumiereKeywordLight(Rgb light, Rgb keyword, double amount) {
  final double kp = keyword.peak;
  final Rgb hue = kp > 1e-4 ? keyword.scale(1 / kp) : kWhite;
  final Rgb mixed = light.mix(hue, amount);
  final double peak = mixed.peak;
  return peak > 1e-4 ? mixed.scale(light.peak / peak) : light;
}

Rgb _tint(Rgb light, Rgb? keyword, double amount) =>
    keyword == null ? light : lumiereKeywordLight(light, keyword, amount);

/// 十字爆闪落在关键字上：以关键字光色为主，保留一点光位的 tint（folia `keywordBurstColor`）。
Rgb _burstColor(Rgb burst, Rgb light, Rgb? keyword) => keyword == null
    ? burst
    : burst.mix(
        lumiereKeywordLight(light, keyword, LumiereKeywordMix.burst),
        0.8,
      );

/// 一行逐字（[glyphs] 为字形文本，按 UTF-16 长度累计偏移）的关键字色；不是关键字为 null。
List<Rgb?> lumiereGlyphKeywordColors(
  List<String> glyphs,
  List<LyricVisualizerWordColorRange> ranges,
) {
  final List<Rgb?> out = List<Rgb?>.filled(glyphs.length, null);
  if (ranges.isEmpty) return out;
  int offset = 0;
  for (int i = 0; i < glyphs.length; i++) {
    final int end = offset + glyphs[i].length;
    if (glyphs[i].trim().isNotEmpty) {
      final Color? c = LyricVisualizerTheme.colorForSpan(ranges, offset, end);
      if (c != null) out[i] = Rgb.of(c);
    }
    offset = end;
  }
  return out;
}

// ---------------------------------------------------------------------------
// 精灵
// ---------------------------------------------------------------------------

const double _spriteCell = 128;

enum _Sprite { dot, star, bokeh, streak }

/// 程序生成的光学小贴图（folia `light/sprites.ts`，白色、着色靠逐点颜色）：柔光点、四芒星、散景圆斑、
/// 横向拉丝，每种一格拼成一张图集。
ui.Image _buildSprites() {
  final ui.PictureRecorder recorder = ui.PictureRecorder();
  final Canvas canvas = Canvas(recorder);
  const double r = _spriteCell / 2;
  Color white(double a) => Color.fromRGBO(255, 255, 255, a);
  // 柔光点
  const Offset dot = Offset(r, r);
  canvas.drawRect(
    Rect.fromCircle(center: dot, radius: r),
    Paint()
      ..shader = ui.Gradient.radial(
        dot,
        r,
        <Color>[white(1), white(0.72), white(0.2), white(0)],
        const <double>[0, 0.18, 0.45, 1],
      ),
  );
  // 四芒星：中心光晕 + 四条长芒 + 四条斜向短芒（叠加）
  const Offset star = Offset(_spriteCell + r, r);
  canvas
    ..save()
    ..clipRect(Rect.fromCircle(center: star, radius: r))
    ..drawRect(
      Rect.fromCircle(center: star, radius: r),
      Paint()
        ..shader = ui.Gradient.radial(
          star,
          r * 0.5,
          <Color>[white(1), white(0.8), white(0.14), white(0)],
          const <double>[0, 0.12, 0.4, 1],
        ),
    );
  void ray(double angle, double length, double thickness, double alpha) {
    canvas
      ..save()
      ..translate(star.dx, star.dy)
      ..rotate(angle);
    canvas.drawPath(
      Path()
        ..moveTo(0, -thickness)
        ..lineTo(length, 0)
        ..lineTo(0, thickness)
        ..close(),
      Paint()
        ..blendMode = BlendMode.plus
        ..shader = ui.Gradient.linear(Offset.zero, Offset(length, 0), <Color>[
          white(alpha),
          white(0),
        ]),
    );
    canvas.restore();
  }

  for (int i = 0; i < 4; i++) {
    ray(math.pi / 2 * i, r * 0.98, _spriteCell * 0.018, 0.95);
  }
  for (int i = 0; i < 4; i++) {
    ray(math.pi / 2 * i + math.pi / 4, r * 0.42, _spriteCell * 0.01, 0.45);
  }
  canvas.restore();
  // 散景：亮边的软圆盘
  const Offset bokeh = Offset(_spriteCell * 2 + r, r);
  canvas.drawCircle(
    bokeh,
    r * 0.96,
    Paint()
      ..shader = ui.Gradient.radial(
        bokeh,
        r * 0.96,
        <Color>[white(0.35), white(0.42), white(0.75), white(0)],
        const <double>[0, 0.78, 0.9, 1],
      ),
  );
  // 拉丝：横向渐变 × 纵向渐变（中间亮、四边透明）
  const Rect streak = Rect.fromLTWH(
    _spriteCell * 3,
    0,
    _spriteCell,
    _spriteCell,
  );
  canvas
    ..saveLayer(streak, Paint())
    ..drawRect(
      streak,
      Paint()
        ..shader = ui.Gradient.linear(
          streak.centerLeft,
          streak.centerRight,
          <Color>[white(0), white(1), white(0)],
          const <double>[0, 0.5, 1],
        ),
    )
    ..drawRect(
      streak,
      Paint()
        ..blendMode = BlendMode.dstIn
        ..shader = ui.Gradient.linear(
          streak.topCenter,
          streak.bottomCenter,
          <Color>[white(0), white(1), white(0)],
          const <double>[0, 0.5, 1],
        ),
    )
    ..restore();
  final ui.Picture picture = recorder.endRecording();
  final ui.Image image = picture.toImageSync(
    (_spriteCell * 4).toInt(),
    _spriteCell.toInt(),
  );
  picture.dispose();
  return image;
}

/// drawRawAtlas 的一批（缓冲每帧复用）。
class _Batch {
  final List<double> _xf = <double>[];
  final List<double> _rects = <double>[];
  final List<int> _colors = <int>[];

  bool get isEmpty => _colors.isEmpty;

  void add(
    Rect source,
    double cx,
    double cy,
    double sizePx,
    double rotation,
    int argb, {
    double aspect = 1,
  }) {
    final double scale = sizePx / source.height;
    final double c = math.cos(rotation) * scale;
    final double s = math.sin(rotation) * scale;
    final double w = source.width;
    final double h = source.height;
    _xf
      ..add(c)
      ..add(s)
      ..add(cx - c * w / 2 + s * h / 2)
      ..add(cy - s * w / 2 - c * h / 2);
    _rects
      ..add(source.left)
      ..add(source.top)
      ..add(source.right)
      ..add(source.bottom);
    _colors.add(argb);
  }

  void flush(Canvas canvas, ui.Image image, Paint paint) {
    if (_colors.isEmpty) return;
    canvas.drawRawAtlas(
      image,
      Float32List.fromList(_xf),
      Float32List.fromList(_rects),
      Int32List.fromList(_colors),
      BlendMode.modulate,
      null,
      paint,
    );
    _xf.clear();
    _rects.clear();
    _colors.clear();
  }
}

/// 光（[hue] × [amount]）的逐点颜色：预乘后 alpha 取最大通道（folia 光场的输出，近似 screen）。
/// 光画进透明的离屏组时也不会把背景盖成黑的；不透明颜色字段按色相、只让 alpha 变，
/// 顶点之间插值不受预乘与否影响。
int lumiereLightArgb(Rgb hue, double amount) {
  final double p = hue.peak;
  if (p <= 1e-5) return 0;
  return hue.scale(1 / p).argb(amount * p);
}

/// 拉丝贴图中间一条横带（长宽比 [aspect]）：拖尾按它画成细长条。
Rect _streakRect(double aspect) {
  final double band = math.max(1, _spriteCell / math.max(aspect, 1));
  return Rect.fromCenter(
    center: Offset(
      _Sprite.streak.index * _spriteCell + _spriteCell / 2,
      _spriteCell / 2,
    ),
    width: _spriteCell,
    height: band,
  );
}

Rect _spriteRect(_Sprite s) =>
    Rect.fromLTWH(s.index * _spriteCell, 0, _spriteCell, _spriteCell);

// ---------------------------------------------------------------------------
// 每个镜头的光位实例
// ---------------------------------------------------------------------------

/// 闪点相对字心的偏移、转动与大小（以字号为单位）。
class _StarShape {
  const _StarShape(this.dx, this.dy, this.rotation, this.size);
  final double dx;
  final double dy;
  final double rotation;
  final double size;
}

class _ShotRig {
  _ShotRig(this.shot, this.profile, this.rig, this.art);
  final LumiereShot shot;
  final LumiereProfile profile;
  final LightRig rig;
  final LineArtSpec art;
}

// ---------------------------------------------------------------------------
// 每个单元只建一份的层（folia scene.ts：浮尘、前景散景、星空、背景碎片都按领头光位，整个单元一份）
// ---------------------------------------------------------------------------

/// 浮尘每颗的随机量：深度、基点 x / y、直径、两个涡动相位、两个涡动频率、闪烁相位、闪烁频率。
const int _moteStride = 10;

/// 星空每颗：亮星标记（>0）、x、落定 y、起始 y、延迟、下落时长、直径、闪烁相位、闪烁频率。
const int _starStride = 9;

/// 光雨每滴：x、周期、相位、直径、摆幅。
const int _dropStride = 5;

/// folia `createMotes` 的随机量（同一顺序抽）。
Float64List _motesOf(String key, MotesSpec spec, double aspect) {
  final LumiereRng rng = lumiereRng(key);
  const double margin = 0.08;
  final Float64List out = Float64List(spec.count * _moteStride);
  for (int i = 0; i < spec.count; i++) {
    final int o = i * _moteStride;
    final double depth = rng();
    out[o] = depth;
    out[o + 1] = rng() * (aspect + margin * 2) - margin;
    out[o + 2] = rng() * (1 + margin * 2) - margin;
    out[o + 3] = spec.sizeMin + (spec.sizeMax - spec.sizeMin) * depth * depth;
    out[o + 4] = rng() * math.pi * 2;
    out[o + 5] = rng() * math.pi * 2;
    out[o + 6] = 0.6 + rng() * 0.8;
    out[o + 7] = 0.5 + rng() * 0.9;
    out[o + 8] = rng() * math.pi * 2;
    out[o + 9] = 0.8 + rng() * 2.2;
  }
  return out;
}

/// folia `createStarfall` 的随机量（星在前、光雨在后，同一个随机流）。
(Float64List, Float64List) _starfallOf(
  String key,
  StarfallSpec spec,
  double aspect,
) {
  final LumiereRng rng = lumiereRng(key);
  final Float64List stars = Float64List(spec.stars * _starStride);
  for (int i = 0; i < spec.stars; i++) {
    final int o = i * _starStride;
    final bool bright = rng() < 0.08;
    stars[o] = bright ? 1 : 0;
    stars[o + 1] = rng() * aspect;
    // 上密下疏。
    stars[o + 2] = 0.02 + math.pow(rng(), 1.7) * 0.9;
    stars[o + 3] = -0.05 - rng() * 0.25;
    // 倾泻：大多数在开场前段落下，少数拖到后段。
    stars[o + 4] = spec.opening * (0.02 + 0.7 * math.pow(rng(), 1.4));
    stars[o + 5] = 0.45 + rng() * 0.7;
    stars[o + 6] = bright ? 0.018 + rng() * 0.02 : 0.003 + rng() * 0.006;
    stars[o + 7] = rng() * math.pi * 2;
    stars[o + 8] = 0.4 + rng() * 1.8;
  }
  final Float64List drops = Float64List(spec.rain * _dropStride);
  for (int i = 0; i < spec.rain; i++) {
    final int o = i * _dropStride;
    // 横向：集中在画面中线（光柱）附近，近似正态。
    final double spread = (rng() + rng() + rng() - 1.5) / 1.5;
    drops[o] = aspect * (0.5 + spread * spec.rainSpread * 0.5);
    drops[o + 1] =
        (1.25 / math.max(spec.rainSpeed, 0.01)) * (0.7 + rng() * 0.6);
    drops[o + 2] = rng();
    drops[o + 3] = 0.003 + rng() * 0.005;
    drops[o + 4] = (rng() - 0.5) * 0.02;
  }
  return (stars, drops);
}

double _wrap(double value, double min, double max) {
  final double span = max - min;
  return min + (((value - min) % span) + span) % span;
}

/// 一个单元（段落）里整份的层。
class _UnitLayers {
  _UnitLayers({
    required this.lead,
    required this.motesSpec,
    required this.motes,
    required this.frontSpec,
    required this.front,
    required this.starfall,
    required this.stars,
    required this.drops,
    required this.opening,
    required this.ignition,
    required this.starOffset,
    required this.echo,
  });

  /// 领头光位：第一个有歌词的镜头（folia `resolveLumiereLeadShot`）。
  final LumiereProfile lead;
  final MotesSpec motesSpec;
  final Float64List motes;
  final MotesSpec? frontSpec;
  final Float64List? front;
  final StarfallSpec? starfall;
  final Float64List stars;
  final Float64List drops;

  /// 这个单元播开场（星落 → 光柱点亮）。
  final bool opening;

  /// 主光柱点亮的时刻（相对单元开始）。
  final double ignition;

  /// 没有开场时星空的时间偏移（直接落定）。
  final double starOffset;
  final LumiereEcho? echo;

  void dispose() => echo?.dispose();
}

/// 单元 [shots] 的领头镜头：第一个有歌词的（都没有就第一个）。
LumiereShot lumiereLeadShot(List<LumiereShot> shots) => shots.firstWhere(
  (LumiereShot s) => s.lineIndices.isNotEmpty,
  orElse: () => shots.first,
);

// ---------------------------------------------------------------------------
// 场景
// ---------------------------------------------------------------------------

/// 场景图集要的字：整首歌词 + 标题 / 歌手 / 专辑（宿主预建图集与建场景用同一份字表）。
List<String> lumiereSceneChars(
  LyricVisualizerRuntime runtime, {
  String? title,
  String? artist,
  String? album,
}) => <String>[
  for (final LyricVisualizerLine l in runtime.lines)
    for (final LyricVisualizerGlyph g in l.glyphs) g.text,
  ...?title?.characters,
  ...?artist?.characters,
  ...?album?.characters,
];

class LumiereScene {
  LumiereScene({
    required this.runtime,
    required this.seed,
    required bool seamless,
    this.title,
    this.artist,
    this.album,
    LumiereGlyphStyle glyphStyle = const LumiereGlyphStyle(),
  }) : lines = <LumiereLine>[
         for (int i = 0; i < runtime.lines.length; i++)
           LumiereLine.of(
             runtime.lines[i],
             sourced: runtime.hasSourceSongParts,
             index: i,
           ),
       ] {
    program = compileLumiereProgram(lines, seed, seamless: seamless);
    glyphs = LumiereGlyphs(
      lumiereSceneChars(runtime, title: title, artist: artist, album: album),
      glyphStyle,
    );
    _sprites = _buildSprites();
    ensureLumiereLightFieldProgram();
  }

  final LyricVisualizerRuntime runtime;
  final String seed;
  final String? title;
  final String? artist;
  final String? album;
  final List<LumiereLine> lines;
  late final LumiereProgram program;

  /// 字形图集（按物理字号分档；补档 / 换字体都在后台，见 [LumiereGlyphs]）。
  late final LumiereGlyphs glyphs;

  /// 当前这套图集。
  LumiereGlyphAtlases get atlas => glyphs.current;
  late final ui.Image _sprites;

  final Map<String, _ShotRig> _rigs = <String, _ShotRig>{};
  double _rigAspect = -1;

  /// 主题图标（每帧由样式写入；变了清掉各镜头的落点）。
  List<IconData> _themeIcons = const <IconData>[];
  final Map<String, List<LumierePlacedIcon>> _iconsByShot =
      <String, List<LumierePlacedIcon>>{};
  double _iconAspect = -1;

  List<IconData> get themeIcons => _themeIcons;
  set themeIcons(List<IconData> icons) {
    if (listEquals(icons, _themeIcons)) return;
    _themeIcons = icons;
    _iconsByShot.clear();
  }

  /// 镜头 [shotIndex]（段内序号）的主题图标落点（folia `buildShotIconArts`：按
  /// `种子:镜头:光位:icons` 播种，各镜头从第 `序号 × 2` 个图标开始轮流取，避开该光位的文字区）。
  List<LumierePlacedIcon> _iconsOf(
    LumiereShot shot,
    int shotIndex,
    _ShotRig rig,
    double aspect,
  ) {
    if (_themeIcons.isEmpty) return const <LumierePlacedIcon>[];
    if ((aspect - _iconAspect).abs() > 1e-3) {
      _iconsByShot.clear();
      _iconAspect = aspect;
    }
    return _iconsByShot.putIfAbsent(shot.id, () {
      final TextRegion r = rig.profile.region;
      return placeLumiereThemeIcons(
        icons: _themeIcons,
        aspect: aspect,
        avoid: TextRegion(r.cx * aspect, r.cy, r.w * aspect, r.h),
        random: lumiereRng('$seed:$shotIndex:${shot.kind}:icons'),
        offset: shotIndex * 2,
      );
    });
  }

  final Map<int, (String, LineShape)> _shapes = <int, (String, LineShape)>{};
  final Map<int, List<double>> _scales = <int, List<double>>{};
  final Map<int, GlyphRandoms> _randoms = <int, GlyphRandoms>{};
  LyricVisualizerTheme? _keywordTheme;
  final Map<LyricVisualizerLine, List<Rgb?>> _keywordLines =
      Map<LyricVisualizerLine, List<Rgb?>>.identity();

  /// [line] 逐字的关键字色（不是关键字为 null）；按主题缓存。
  List<Rgb?> keywordColorsOf(
    LyricVisualizerTheme theme,
    LyricVisualizerLine line,
  ) {
    if (!identical(theme, _keywordTheme)) {
      _keywordTheme = theme;
      _keywordLines.clear();
    }
    return _keywordLines.putIfAbsent(
      line,
      () => lumiereGlyphKeywordColors(
        line.glyphs.map((LyricVisualizerGlyph g) => g.text).toList(),
        theme.colorRangesFor(line.text),
      ),
    );
  }

  Rgb? _keywordAt(LumiereFrame f, LyricVisualizerLine? line, int glyphIndex) {
    final LyricVisualizerTheme? theme = f.keywords;
    if (theme == null || line == null) return null;
    final List<Rgb?> colors = keywordColorsOf(theme, line);
    return glyphIndex >= 0 && glyphIndex < colors.length
        ? colors[glyphIndex]
        : null;
  }

  final _Batch _batch = _Batch();
  final LumiereGlyphBatch _glyphBatch = LumiereGlyphBatch();
  double _devicePixelRatio = 1;

  /// 词形缓存按哪套图集的步进算的；图集换了（换字体）就作废。
  LumiereGlyphAtlases? _shapesAtlas;
  Float32List? _gridPositions;
  Uint16List? _gridIndices;
  String _gridKey = '';
  bool _disposed = false;

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    glyphs.dispose();
    _sprites.dispose();
    for (final _UnitLayers u in _units.values) {
      u.dispose();
    }
    _units.clear();
  }

  _ShotRig _rigOf(LumiereShot shot, double aspect) {
    if ((aspect - _rigAspect).abs() > 1e-3) {
      _rigs.clear();
      _rigAspect = aspect;
    }
    return _rigs.putIfAbsent(shot.id, () {
      final LumiereProfile profile = profileOf(shot.kind);
      final LightRig rig = profile.light(
        RigContext(aspect, lumiereRng('$seed:${shot.id}:rig')),
      );
      final LineArtSpec art = profile.lineArt(
        RigContext(aspect, lumiereRng('$seed:${shot.id}:art')),
      );
      return _ShotRig(shot, profile, rig, art);
    });
  }

  final Map<String, _UnitLayers> _units = <String, _UnitLayers>{};
  String _unitsKey = '';

  /// 单元 [unit] 整份的层（浮尘、前景散景、星空、背景碎片），按领头光位建；画质 / 浮尘量 / 画面比例
  /// 变了整批重建。
  _UnitLayers _unitLayersOf(
    LumiereParagraph unit,
    LumiereSettings s,
    double aspect,
  ) {
    final double quality = switch (s.quality) {
      LumiereQuality.full => 1,
      LumiereQuality.balanced => 0.75,
      LumiereQuality.low => 0.5,
    };
    final String key =
        '${aspect.toStringAsFixed(4)}:${s.moteAmount}:$quality:${s.textOnly}';
    if (key != _unitsKey) {
      for (final _UnitLayers u in _units.values) {
        u.dispose();
      }
      _units.clear();
      _unitsKey = key;
    }
    return _units.putIfAbsent('${unit.index}:${unit.start}', () {
      final LumiereProfile lead = profileOf(lumiereLeadShot(unit.shots).kind);
      final MotesSpec motes = lead.motes.copyWith(
        count: math.max(0, (lead.motes.count * s.moteAmount * quality).round()),
      );
      final MotesSpec? front = lead.front;
      // 开场最多占单元的 40%；单元太短（< 2 秒）不播开场，直接从星空已亮开始。
      final double duration = unit.end - unit.start;
      final bool canOpen = unit.opening && duration >= 2 && !s.textOnly;
      final StarfallSpec? base = lead.starfall;
      final StarfallSpec? starfall = base != null && canOpen
          ? base.copyWith(
              opening: math.min(base.opening, math.max(0.8, duration * 0.4)),
            )
          : base;
      final bool opening = canOpen && starfall != null;
      final (Float64List, Float64List) sky = starfall == null
          ? (Float64List(0), Float64List(0))
          : _starfallOf('$seed:${unit.index}:starfall', starfall, aspect);
      return _UnitLayers(
        lead: lead,
        motesSpec: motes,
        motes: _motesOf('$seed:${unit.index}:motes', motes, aspect),
        frontSpec: front,
        front: front == null
            ? null
            : _motesOf('$seed:${unit.index}:front', front, aspect),
        starfall: starfall,
        stars: sky.$1,
        drops: sky.$2,
        opening: opening,
        ignition: opening ? starfallIgnition(starfall) : 0,
        starOffset: starfall != null && !opening ? starfall.opening + 20 : 0,
        echo: s.textOnly || unit.lineIndices.isEmpty
            ? null
            : LumiereEcho(
                <LyricVisualizerLine>[
                  for (final int i in unit.lineIndices) runtime.lines[i],
                ],
                '$seed:${unit.index}',
                size: lead.echoSize,
              ),
      );
    });
  }

  /// bloom 离屏图的像素倍率：与屏幕像素一一对应。
  double get _bloomPixelRatio => _devicePixelRatio;

  // -------------------------------------------------------------------------
  // 帧
  // -------------------------------------------------------------------------

  void paint(Canvas canvas, Size size, LumiereFrame f) {
    if (_disposed || size.isEmpty || program.paragraphs.isEmpty) return;
    _devicePixelRatio = f.devicePixelRatio;
    if (!identical(_shapesAtlas, atlas)) {
      _shapesAtlas = atlas;
      _shapes.clear();
    }
    _paintFrame(canvas, size, f);
    // 这一帧出现了比已有各档都大的字：后台补那一档。
    glyphs.afterFrame();
  }

  void _paintFrame(Canvas canvas, Size size, LumiereFrame f) {
    final double w = size.width;
    final double h = size.height;
    final double aspect = w / h;
    final double t = f.time;
    final LumiereSettings s = f.settings;

    _paintDarkField(canvas, size, f);

    final int pi = program.paragraphIndexAt(t);
    final LumiereParagraph unit = program.paragraphs[pi];
    final List<LumiereShot> shots = unit.shots;
    int si = 0;
    for (int i = 0; i < shots.length; i++) {
      if (t >= shots[i].start) si = i;
    }
    final _ShotRig? cur = shots.isEmpty ? null : _rigOf(shots[si], aspect);
    final _ShotRig? prev = si > 0 ? _rigOf(shots[si - 1], aspect) : null;
    final double handoff = prev == null || !f.motion
        ? 1
        : smooth((t - shots[si].start) / 0.9);

    // 片尾卡：最后一行唱完之后
    final double? lyricEnd = program.lyricEnd;
    final bool hasCredits =
        lyricEnd != null &&
        (title?.trim().isNotEmpty ?? false) &&
        t > lyricEnd + 0.5;
    final double creditsAge = hasCredits
        ? (f.motion ? t - lyricEnd - 0.5 : 99)
        : -1;

    // 转场（按段落切单元时）
    LumiereTransitionFrame frame = LumiereTransitionFrame.identity;
    if (f.motion) {
      final LumiereTransitionOut? out = unit.transitionOut;
      if (out != null && t >= out.start) {
        frame = transitionFrame(
          out.kind,
          exit: true,
          progress: (t - out.start) / math.max(out.end - out.start, 1e-3),
        );
      } else if (pi > 0) {
        final LumiereTransitionOut? before =
            program.paragraphs[pi - 1].transitionOut;
        if (before != null) {
          final double enter = transitionEnterDuration(
            before.kind,
            before.start,
            before.end,
          );
          if (t < unit.start + enter) {
            frame = transitionFrame(
              before.kind,
              exit: false,
              progress: (t - unit.start) / enter,
            );
          }
        }
      }
    }

    final bool layered = frame.alpha < 0.999 || frame.blur > 0.3;
    if (layered) {
      final Paint layer = Paint()
        ..color = Color.fromRGBO(255, 255, 255, clamp01(frame.alpha));
      if (frame.blur > 0.3) {
        layer.imageFilter = ui.ImageFilter.blur(
          sigmaX: frame.blur,
          sigmaY: frame.blur,
        );
      }
      canvas.saveLayer(Offset.zero & size, layer);
    }
    final _UnitLayers? layers = shots.isEmpty
        ? null
        : _unitLayersOf(unit, s, aspect);
    final double unitT = t - unit.start;
    // 开场：光柱在星落到一半左右时升起（点亮前 0.4 秒开始、1.6 秒到满），点亮的一瞬光源处闪一下
    // （folia scene.ts 的 enter / ignite）；没有开场的单元一开始就是满光。
    final double ignition = layers?.ignition ?? 0;
    final bool opening = f.motion && (layers?.opening ?? false);
    final double enter = opening ? smooth((unitT - ignition + 0.4) / 1.6) : 1;
    final double ignite = opening && unitT >= ignition
        ? 1.8 * math.exp(-(unitT - ignition) / 0.35)
        : 0;

    // 片尾卡出现后光收暗。
    final double creditsDim = hasCredits
        ? 1 - 0.6 * smooth(creditsAge / 1.6)
        : 1;
    final ({double scale, double tx, double ty, double rotation}) cam =
        _cameraOf(size, f, cur, prev, handoff, si, frame.scale);

    // 光场：当前与上一个镜头按交接权重叠加
    final List<ResolvedBeam> beams = <ResolvedBeam>[];
    final List<(List<ResolvedBeam>, double)> beamSets =
        <(List<ResolvedBeam>, double)>[];
    for (final (_ShotRig rig, double weight) in <(_ShotRig, double)>[
      if (prev != null && handoff < 1) (prev, 1 - handoff),
      if (cur != null) (cur, handoff),
    ]) {
      final double gain = weight * s.lightIntensity * enter * creditsDim;
      final List<ResolvedBeam> resolved = resolveBeams(
        rig.rig,
        f.animTime,
        aspect,
        LightDrive(
          intensity: gain,
          bass: math.min(1, f.bass) * s.audioResponse,
          color: f.palette.light,
          local: f.motion ? t - rig.shot.start : null,
        ),
      );
      beams.addAll(resolved);
      beamSets.add((resolved, weight));
    }

    // 主光束：背景碎片沿它漂（folia 取光束列表的第一束；交接期间按强度排序后的第一束）。
    ResolvedBeam? mainBeam;
    if (beamSets.isNotEmpty && beamSets.last.$1.isNotEmpty) {
      mainBeam = beamSets.last.$1.first;
    }
    if (handoff < 1) {
      for (final ResolvedBeam b in beams) {
        if (mainBeam == null || b.intensity > mainBeam.intensity) mainBeam = b;
      }
    }

    // 图形组（folia scene.ts：光场 → 背景分词碎片 → 星空 → 线稿 → 浮尘），整组一个 bloom。
    if (!s.textOnly && cur != null && layers != null) {
      final ui.PictureRecorder recorder = ui.PictureRecorder();
      final Canvas g = Canvas(recorder);
      // 光场：着色器逐像素算（folia lightFieldShader.ts）；在离屏图的像素坐标里铺满，运镜由逆变换折进去。
      final double dpr = _bloomPixelRatio;
      final double glareK = prev != null && f.motion
          ? easeInOutCubic((t - cur.shot.start) / 1.6)
          : 1;
      final LightRig fieldRig = prev != null && (handoff < 1 || glareK < 1)
          ? blendLumiereRig(prev.rig, cur.rig, handoff, glareK)
          : cur.rig;
      g
        ..save()
        ..scale(1 / dpr);
      final bool shaderField = paintLumiereLightField(
        g,
        pixelWidth: math.max(1, (w * dpr).round()),
        pixelHeight: math.max(1, (h * dpr).round()),
        inverse: lumiereInverseCamera(
          width: w,
          height: h,
          scale: cam.scale,
          rotation: cam.rotation,
          tx: cam.tx,
          ty: cam.ty,
          pixelRatio: dpr,
        ),
        width: w,
        height: h,
        time: f.animTime,
        beams: beams,
        rig: fieldRig,
        fogScale:
            s.fogDensity * (1 + 0.2 * math.min(1, f.power) * s.audioResponse),
        color: f.palette.light,
        glareScale: s.lightIntensity * enter * (1 + ignite) * creditsDim,
        octaves: s.fogOctaves,
        textRegion: layers.lead.region,
      );
      g.restore();
      _applyCamera(g, size, cam);
      if (!shaderField) {
        // 着色器没加载成功（widget 测试没打包着色器）：CPU 网格近似。
        _paintField(g, size, f, cur, prev, handoff, beams);
        for (final (List<ResolvedBeam> set, double _) in beamSets) {
          for (final ResolvedBeam b in set) {
            _paintBeam(g, size, f, b, cur.rig.fog, cur.rig.caustic);
          }
        }
        _paintGlare(
          g,
          size,
          f,
          cur,
          prev,
          handoff,
          t,
          enter * (1 + ignite) * creditsDim,
        );
      }
      if (f.motion) {
        if (s.echo > 0) _paintEcho(g, size, f, layers, beams, mainBeam, unitT);
        _paintStars(g, size, f, layers, beams, unitT);
      }
      // 线稿 / 主题图标的时序（folia scene.ts）：单元第一个镜头从点亮前 0.6 秒开始描（与星落、光起
      // 交叠），其余镜头提前 0.6 秒；镜头结束后 0.8 秒淡出，与镜头交接权重无关。
      ({double weight, double local}) artTiming(int index, _ShotRig rig) {
        final double begin = index == 0
            ? unit.start + ignition - 0.6
            : rig.shot.start - 0.6;
        final double out = index == shots.length - 1
            ? 1
            : 1 - smooth((t - rig.shot.end) / 0.8);
        return (weight: out, local: t - begin - 0.6);
      }

      final ({double weight, double local})? prevArt = prev == null
          ? null
          : artTiming(si - 1, prev);
      final ({double weight, double local}) curArt = artTiming(si, cur);
      if (s.lineArt) {
        if (prev != null && prevArt != null) {
          _paintLineArt(g, size, f, prev, prevArt.weight, prevArt.local, beams);
        }
        _paintLineArt(g, size, f, cur, curArt.weight, curArt.local, beams);
      }
      if (s.themeIcons && _themeIcons.isNotEmpty) {
        if (prev != null && prevArt != null) {
          _paintThemeIcons(
            g,
            size,
            f,
            _iconsOf(shots[si - 1], si - 1, prev, aspect),
            prev,
            prevArt.weight,
            prevArt.local,
            beams,
          );
        }
        _paintThemeIcons(
          g,
          size,
          f,
          _iconsOf(shots[si], si, cur, aspect),
          cur,
          curArt.weight,
          curArt.local,
          beams,
        );
      }
      if (f.motion) _paintMotes(g, size, f, layers, beams, front: false);
      final ui.Picture picture = recorder.endRecording();
      paintLumiereBloomGroup(
        canvas,
        picture,
        size,
        preset: kLumiereGraphicsBloom,
        strength: kLumiereGraphicsBloom.strength * s.bloom,
        pixelRatio: _bloomPixelRatio,
      );
      picture.dispose();
    }

    // 文字组（十字爆闪在字下面、字、光晕、闪点），整组一个 bloom。
    final double textFade = hasCredits ? 1 - smooth(creditsAge / 1.6) : 1;
    if (cur != null && textFade > 0.002) {
      final ui.PictureRecorder recorder = ui.PictureRecorder();
      final Canvas g = Canvas(recorder);
      _applyCamera(g, size, cam);
      _paintWindow(g, size, f, unit, cur, prev, handoff, beams, textFade);
      final ui.Picture picture = recorder.endRecording();
      paintLumiereBloomGroup(
        canvas,
        picture,
        size,
        preset: kLumiereTextBloom,
        strength: kLumiereTextBloom.strength * s.textBloom,
        pixelRatio: _bloomPixelRatio,
      );
      picture.dispose();
    }

    // 前景散景（不进 bloom）
    if (!s.textOnly &&
        cur != null &&
        layers != null &&
        f.motion &&
        s.frontBokeh) {
      canvas.save();
      _applyCamera(canvas, size, cam);
      _paintMotes(canvas, size, f, layers, beams, front: true);
      canvas.restore();
    }
    if (layered) canvas.restore();

    if (!s.textOnly && s.overlayFrame) _paintOverlayFrame(canvas, size, f);
    if (hasCredits) _paintCredits(canvas, size, f, creditsAge);
  }

  // -------------------------------------------------------------------------
  // 暗场与运镜
  // -------------------------------------------------------------------------

  void _paintDarkField(Canvas canvas, Size size, LumiereFrame f) {
    double alpha = f.settings.darkField;
    if (f.lightBackground) alpha = math.max(alpha, 0.94);
    if (alpha <= 0) return;
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = f.palette.field.scale(0.06).toColor(alpha),
    );
  }

  /// 运镜的参数：缩放、平移、转动（只由时间决定）。
  ({double scale, double tx, double ty, double rotation}) _cameraOf(
    Size size,
    LumiereFrame f,
    _ShotRig? cur,
    _ShotRig? prev,
    double handoff,
    int shotIndex,
    double extraScale,
  ) {
    final double h = size.height;
    double scale = extraScale;
    double tx = 0;
    double ty = 0;
    double rotation = 0;
    if (f.motion && cur != null) {
      final LumiereShot shot = cur.shot;
      final double p = clamp01(
        (f.time - shot.start) / math.max(shot.end - shot.start, 0.1),
      );
      double k = easeInOutSine(p);
      // 相邻镜头推拉往返：镜头交界处连续
      if (shotIndex.isOdd) k = 1 - k;
      final CameraSpec a = cur.profile.camera;
      final CameraSpec b = prev?.profile.camera ?? a;
      final double push = lerpD(b.push, a.push, handoff);
      final double driftX = lerpD(b.driftX, a.driftX, handoff);
      final double driftY = lerpD(b.driftY, a.driftY, handoff);
      final double at = f.animTime;
      final double m = f.cameraMotion;
      scale *= 1 + push * k + 0.008 * m * math.sin(at * kTau / 9);
      tx = driftX * h * k * 4 + 0.006 * m * h * math.sin(at * kTau / 13);
      ty = driftY * h * k * 4 + 0.006 * m * h * math.cos(at * kTau / 17);
      rotation = 0.004 * m * math.sin(at * kTau / 21);
    }
    return (scale: scale, tx: tx, ty: ty, rotation: rotation);
  }

  void _applyCamera(
    Canvas canvas,
    Size size,
    ({double scale, double tx, double ty, double rotation}) cam,
  ) {
    if (cam.scale == 1 && cam.tx == 0 && cam.ty == 0 && cam.rotation == 0) {
      return;
    }
    final double w = size.width;
    final double h = size.height;
    canvas
      ..translate(w / 2, h / 2)
      ..rotate(cam.rotation)
      ..scale(cam.scale)
      ..translate(-w / 2 + cam.tx, -h / 2 + cam.ty);
  }

  // -------------------------------------------------------------------------
  // 光场
  // -------------------------------------------------------------------------

  (int, int) _gridSize(double aspect, LumiereQuality q) {
    final double cells = switch (q) {
      LumiereQuality.full => 3000,
      LumiereQuality.balanced => 1800,
      LumiereQuality.low => 900,
    };
    final int gx = math.max(8, math.sqrt(cells * aspect).round());
    final int gy = math.max(8, (cells / gx).round());
    return (gx, gy);
  }

  double _fogAt(FogSpec fog, double x, double y, double at, int octaves) {
    final double ux = (x - fog.driftX * at) * fog.scale;
    final double uy = (y - fog.driftY * at) * fog.scale;
    final double warp =
        fog.warp * 0.35 * (valueNoise2(ux * 0.5 + 5.2, uy * 0.5 + 1.3) - 0.5);
    final double n = fbm(ux + warp, uy - warp, octaves);
    return clamp01(0.3 + (n - 0.5) * 1.8);
  }

  double _causticAt(CausticSpec c, double x, double y, double at) {
    final double sx = x * c.scale * 3;
    final double sy = y * c.scale * 3;
    final double n = valueNoise2(sx + at * c.speed, sy - at * c.speed * 0.7);
    final double m = valueNoise2(
      sx * 1.7 - at * c.speed * 1.3 + 3.1,
      sy * 1.7 + 7.3,
    );
    final double ridge = 1 - (n + m - 1).abs();
    return math.pow(ridge, 6).toDouble();
  }

  double _waveAt(WaveSpec wv, double x, double y, double aspect, double at) {
    final double cx = wv.cx * aspect;
    final double dx = x - cx;
    final double dy = y - wv.cy;
    final double r = math.sqrt(dx * dx + dy * dy);
    if (r > wv.radius * 1.1) return 0;
    final double mask =
        (1 - smoothstep(wv.radius * 0.7, wv.radius, r)) *
        lerpD(1 - wv.shield, 1, smoothstep(0, wv.radius * 0.5, r));
    final double k = wv.frequency * kTau / math.max(wv.radius, 1e-3);
    final double phase = at * wv.speed * kTau;
    final double pattern = switch (wv.mode) {
      WaveMode.rings => 0.5 + 0.5 * math.cos(r * k * 1.6 - phase),
      WaveMode.slits =>
        (0.5 + 0.5 * math.cos(dx * k * 2 - phase * 0.3)) *
            smoothstep(-0.05, 0.1, dy + wv.radius * 0.6),
      WaveMode.sources => () {
        final double d1 = math.sqrt(
          (dx - wv.separation / 2) * (dx - wv.separation / 2) + dy * dy,
        );
        final double d2 = math.sqrt(
          (dx + wv.separation / 2) * (dx + wv.separation / 2) + dy * dy,
        );
        final double v =
            (math.cos(d1 * k * 1.6 - phase) + math.cos(d2 * k * 1.6 - phase)) /
            2;
        return v * v;
      }(),
      WaveMode.airy => () {
        final double c = math.cos(r * k);
        return c * c * math.exp(-r / math.max(wv.radius, 1e-3) * 2.5);
      }(),
    };
    return pattern * mask * wv.strength;
  }

  /// 全屏网格：烟里的环境光、地上的焦散光斑、干涉条纹。
  void _paintField(
    Canvas canvas,
    Size size,
    LumiereFrame f,
    _ShotRig cur,
    _ShotRig? prev,
    double handoff,
    List<ResolvedBeam> beams,
  ) {
    final double w = size.width;
    final double h = size.height;
    final double aspect = w / h;
    final LumiereSettings s = f.settings;
    final (int gx, int gy) = _gridSize(aspect, s.quality);
    final String key = '$w:$h:$gx:$gy';
    if (key != _gridKey) {
      _gridKey = key;
      final Float32List pos = Float32List((gx + 1) * (gy + 1) * 2);
      for (int j = 0; j <= gy; j++) {
        for (int i = 0; i <= gx; i++) {
          final int v = (j * (gx + 1) + i) * 2;
          pos[v] = i / gx * w;
          pos[v + 1] = j / gy * h;
        }
      }
      final Uint16List idx = Uint16List(gx * gy * 6);
      int n = 0;
      for (int j = 0; j < gy; j++) {
        for (int i = 0; i < gx; i++) {
          final int a = j * (gx + 1) + i;
          final int b = a + 1;
          final int c = a + gx + 1;
          final int d = c + 1;
          idx[n++] = a;
          idx[n++] = b;
          idx[n++] = c;
          idx[n++] = b;
          idx[n++] = d;
          idx[n++] = c;
        }
      }
      _gridPositions = pos;
      _gridIndices = idx;
    }
    final FogSpec fog = prev == null || handoff >= 1
        ? cur.rig.fog
        : FogSpec.lerp(prev.rig.fog, cur.rig.fog, handoff);
    final CausticSpec? caustic = cur.rig.caustic?.faded(handoff);
    final CausticSpec? prevCaustic = prev != null && handoff < 1
        ? prev.rig.caustic?.faded(1 - handoff)
        : null;
    final WaveSpec? wave = cur.rig.wave?.withStrength(
      (cur.rig.wave?.strength ?? 0) * handoff,
    );
    final WaveSpec? prevWave = prev != null && handoff < 1
        ? prev.rig.wave?.withStrength(
            (prev.rig.wave?.strength ?? 0) * (1 - handoff),
          )
        : null;
    final double at = f.animTime;
    final double density = fog.density * s.fogDensity;
    final Rgb light = f.palette.light;
    final double gain =
        s.lightIntensity * (1 + 0.2 * math.min(1, f.power) * s.audioResponse);
    final Int32List colors = Int32List((gx + 1) * (gy + 1));
    for (int j = 0; j <= gy; j++) {
      final double y = j / gy;
      for (int i = 0; i <= gx; i++) {
        final double x = i / gx * aspect;
        final double fogV = _fogAt(fog, x, y, at, s.fogOctaves) * density;
        double v = fog.ambient * fogV * 1.6 * gain;
        for (final CausticSpec? c in <CausticSpec?>[caustic, prevCaustic]) {
          final CausticFloor? floor = c?.floor;
          if (c == null || floor == null) continue;
          final double ex =
              (x - floor.cx * aspect) / math.max(floor.rx * aspect, 1e-3);
          final double ey = (y - floor.cy) / math.max(floor.ry, 1e-3);
          final double e = 1 - smoothstep(0.55, 1, ex * ex + ey * ey);
          if (e > 0) {
            v +=
                floor.strength *
                e *
                (0.25 + 1.4 * _causticAt(c, x * 0.6, y * 0.6, at)) *
                gain;
          }
        }
        for (final WaveSpec? wv in <WaveSpec?>[wave, prevWave]) {
          if (wv != null && wv.strength > 0) {
            v +=
                _waveAt(wv, x, y, aspect, at) *
                gain *
                (0.6 + 0.4 * lightAt(beams, x, y));
          }
        }
        colors[j * (gx + 1) + i] = lumiereLightArgb(light, compressLight(v));
      }
    }
    canvas.drawVertices(
      ui.Vertices.raw(
        ui.VertexMode.triangles,
        _gridPositions!,
        colors: colors,
        indices: _gridIndices,
      ),
      BlendMode.modulate,
      Paint()
        ..color = const Color(0xFFFFFFFF)
        ..blendMode = BlendMode.plus,
    );
  }

  /// 一束光：在光束自己的坐标里铺网格，逐顶点算截面强度 × 丁达尔（烟越浓越亮）× 焦散。
  void _paintBeam(
    Canvas canvas,
    Size size,
    LumiereFrame f,
    ResolvedBeam b,
    FogSpec fog,
    CausticSpec? caustic,
  ) {
    if (b.intensity <= 0.002) return;
    final double h = size.height;
    final LumiereSettings s = f.settings;
    final double q = switch (s.quality) {
      LumiereQuality.full => 1,
      LumiereQuality.balanced => 0.75,
      LumiereQuality.low => 0.5,
    };
    double maxAlong = math.min(b.length * 4, 2.6);
    if (b.reach > 0) maxAlong = math.min(maxAlong, b.reach + 0.02);
    int across = 9;
    if (b.streaks > 0) across = (b.streakFreq * 1.4 + 7).clamp(9, 33).round();
    final GoboSpec? gobo = b.gobo;
    if (gobo != null) {
      across = math.max(
        across,
        (gobo.frequency * 1.6 + 9).clamp(9, 41).round(),
      );
    }
    across = math.max(7, (across * q).round()) | 1;
    int along = math.max(10, (28 * q).round());
    if (gobo != null &&
        (gobo.pattern == GoboPattern.lattice ||
            gobo.pattern == GoboPattern.leaves)) {
      along = (along * 1.6).round();
    }
    final int count = (along + 1) * across;
    final Float32List pos = Float32List(count * 2);
    final Int32List colors = Int32List(count);
    final double at = f.animTime;
    final double density = fog.density * s.fogDensity;
    final double nx = -b.dy;
    final double ny = b.dx;
    for (int i = 0; i <= along; i++) {
      final double u = i / along;
      final double d = maxAlong * math.pow(u, 1.5);
      final double half = (b.halfWidth + d * b.tanSpread).abs() + 1e-4;
      for (int k = 0; k < across; k++) {
        final double sv = -1 + 2 * k / (across - 1);
        final double x = b.ox + b.dx * d + nx * sv * half;
        final double y = b.oy + b.dy * d + ny * sv * half;
        final int vi = i * across + k;
        pos[vi * 2] = x * h;
        pos[vi * 2 + 1] = y * h;
        double m = beamMaskAt(b, sv, d);
        if (m <= 0) {
          colors[vi] = lumiereLightArgb(b.color, 0);
          continue;
        }
        final double fogV =
            _fogAt(fog, x, y, at, math.max(2, s.fogOctaves - 1)) * density;
        m *= fog.tyndallBase + (1 - fog.tyndallBase) * fogV;
        if (caustic != null && caustic.inBeam > 0) {
          m *= 1 + caustic.inBeam * 1.6 * _causticAt(caustic, x, y, at);
        }
        Rgb color = b.color;
        if (b.spectrum > 0) {
          color = color.times(kWhite.mix(spectrumColor(sv), b.spectrum));
        }
        colors[vi] = lumiereLightArgb(color, compressLight(m));
      }
    }
    final Uint16List idx = Uint16List(along * (across - 1) * 6);
    int n = 0;
    for (int i = 0; i < along; i++) {
      for (int k = 0; k < across - 1; k++) {
        final int a = i * across + k;
        final int c = a + across;
        idx[n++] = a;
        idx[n++] = a + 1;
        idx[n++] = c;
        idx[n++] = a + 1;
        idx[n++] = c + 1;
        idx[n++] = c;
      }
    }
    canvas.drawVertices(
      ui.Vertices.raw(
        ui.VertexMode.triangles,
        pos,
        colors: colors,
        indices: idx,
      ),
      BlendMode.modulate,
      Paint()
        ..color = const Color(0xFFFFFFFF)
        ..blendMode = BlendMode.plus,
    );
  }

  /// 光源眩光（folia 光场着色器的 glare 项）：亮核 + 大半径柔光 + 横向拉丝，
  /// `I · (0.55·e^(−d/r) + e^(−d²/(0.03 r²)))`，按光场同一条压缩曲线换成颜色。
  void _paintGlare(
    Canvas canvas,
    Size size,
    LumiereFrame f,
    _ShotRig cur,
    _ShotRig? prev,
    double handoff,
    double t,
    double scale,
  ) {
    final GlareSpec? a = prev?.rig.glare;
    final GlareSpec? b = cur.rig.glare;
    GlareSpec? g;
    double weight = 1;
    if (b != null && a != null && f.motion) {
      final double k = easeInOutCubic((t - cur.shot.start) / 1.6);
      g = GlareSpec(
        x: lerpD(a.x, b.x, k),
        y: lerpD(a.y, b.y, k),
        radius: lerpD(a.radius, b.radius, k),
        intensity: lerpD(a.intensity, b.intensity, k),
        streak: lerpD(a.streak, b.streak, k),
      );
    } else if (b != null) {
      g = b;
      weight = prev == null ? 1 : handoff;
    } else if (a != null && handoff < 1) {
      g = a;
      weight = 1 - handoff;
    }
    if (g == null) return;
    final double h = size.height;
    final double aspect = size.width / h;
    final double intensity =
        g.intensity * weight * f.settings.lightIntensity * scale;
    if (intensity <= 0.002) return;
    final Offset c = Offset(g.x * aspect * h, g.y * h);
    final double r = math.max(g.radius, 1e-3);
    final Rgb light = f.palette.light;
    final Paint plus = Paint()..blendMode = BlendMode.plus;
    // 柔光 + 亮核：半径方向按非均匀间距取样成渐变。
    const int samples = 18;
    final double reach = r * 7;
    final List<Color> colors = <Color>[];
    final List<double> stops = <double>[];
    for (int i = 0; i <= samples; i++) {
      final double u = math.pow(i / samples, 2).toDouble();
      final double d = reach * u;
      final double v =
          (math.exp(-d / r) * 0.55 + math.exp(-(d * d) / (r * r * 0.03))) *
          intensity;
      colors.add(Color(lumiereLightArgb(light, compressLight(v))));
      stops.add(u);
    }
    plus.shader = ui.Gradient.radial(c, reach * h, colors, stops);
    canvas.drawCircle(c, reach * h, plus);
    if (g.streak > 0.01) {
      // 横向拉丝：e^(−|y|/(0.035 r)) · e^(−|x|/(7 r))，按 200:1 的椭圆近似。
      final double ry = r * 0.035;
      final List<Color> sc = <Color>[];
      final List<double> ss = <double>[];
      for (int i = 0; i <= 8; i++) {
        final double u = i / 8;
        final double v = math.exp(-u * 7) * g.streak * intensity;
        sc.add(Color(lumiereLightArgb(light, compressLight(v))));
        ss.add(u);
      }
      canvas
        ..save()
        ..translate(c.dx, c.dy)
        ..scale(200, 1);
      plus.shader = ui.Gradient.radial(Offset.zero, ry * 7 * h, sc, ss);
      canvas.drawCircle(Offset.zero, ry * 7 * h, plus);
      canvas.restore();
    }
  }

  // -------------------------------------------------------------------------
  // 线稿
  // -------------------------------------------------------------------------

  /// 线稿（folia `lineart/lineArt.ts`）：按描线进度一笔笔画出（缓出三次），光束外的线也看得见、
  /// 受光的再亮一截；节点闪点按受光与闪烁定亮度，刚出现时放大一下。
  void _paintLineArt(
    Canvas canvas,
    Size size,
    LumiereFrame f,
    _ShotRig rig,
    double weight,
    double local,
    List<ResolvedBeam> beams,
  ) {
    if (weight <= 0.01 || rig.art.paths.isEmpty && rig.art.nodes.isEmpty) {
      return;
    }
    final double h = size.height;
    // 镜头开始前 0.6 秒开始画，1.2 秒淡入，按 3.6 秒的进度一笔笔画出
    final double drawT = f.motion ? (local + 0.6) / 3.6 : 99;
    final double fade =
        (f.motion ? smooth((local + 0.6) / 1.2) * weight : 1) *
        rig.profile.artGain;
    final Rgb color = f.palette.light;
    final Paint core = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final Paint glow = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    for (final LinePath path in rig.art.paths) {
      final double p = clamp01(
        (drawT - path.delay) / math.max(path.span, 1e-3),
      );
      if (p <= 0 || path.points.length < 2) continue;
      final double eased = 1 - math.pow(1 - p, 3).toDouble();
      final Pt mid = path.midpoint;
      final double lit = compressLight(lightAt(beams, mid.$1, mid.$2));
      final double alpha = math.min(1, path.alpha * fade * (0.55 + 0.9 * lit));
      if (alpha <= 0.004) continue;
      final Path out = _partialPath(path, eased, h);
      final double width = math.max(0.6, path.width * h);
      glow
        ..strokeWidth = width * 3.2
        ..color = color.toColor(alpha * 0.12);
      canvas.drawPath(out, glow);
      core
        ..strokeWidth = width
        ..color = color.toColor(alpha);
      canvas.drawPath(out, core);
    }
    final double time = f.animTime;
    for (final LineNode node in rig.art.nodes) {
      final double appear = clamp01((drawT - node.delay) / 0.08);
      if (appear <= 0) continue;
      final double lit = compressLight(lightAt(beams, node.at.$1, node.at.$2));
      final double twinkle = f.motion
          ? 0.55 + 0.45 * math.sin(time * 2.3 + node.twinklePhase)
          : 0.8;
      final double alpha = appear * fade * (0.25 + 0.75 * lit) * twinkle;
      if (alpha <= 0.004) continue;
      final double pop = 1 + (1 - appear) * 1.5;
      _batch.add(
        _spriteRect(_Sprite.star),
        node.at.$1 * h,
        node.at.$2 * h,
        node.size * h * pop * (0.8 + 0.2 * twinkle),
        0,
        color.argb(clamp01(alpha)),
      );
    }
    _batch.flush(canvas, _sprites, Paint());
  }

  /// 主题图标：与线稿同色同节奏（镜头开始前 0.6 秒起、1.2 秒淡入），每枚错开 0.12 秒、0.32 秒
  /// 显出（folia `themeIconsArt` 的描线时序，这里画字形整枚淡入而非逐笔描），透明度 0.5。
  void _paintThemeIcons(
    Canvas canvas,
    Size size,
    LumiereFrame f,
    List<LumierePlacedIcon> icons,
    _ShotRig rig,
    double weight,
    double local,
    List<ResolvedBeam> beams,
  ) {
    if (weight <= 0.01 || icons.isEmpty) return;
    final double h = size.height;
    final double drawT = f.motion ? (local + 0.6) / 3.6 : 99;
    // 图标跟线稿同节奏，但不乘线稿的亮度倍率；光束外也看得见，受光的再亮一截（folia lineArt.ts）。
    final double fade = f.motion ? smooth((local + 0.6) / 1.2) * weight : 1;
    final Rgb color = f.palette.light;
    for (int i = 0; i < icons.length; i++) {
      final LumierePlacedIcon icon = icons[i];
      final double p = smooth((drawT - 0.18 - i * 0.12) / 0.32);
      final double lit = compressLight(lightAt(beams, icon.cx, icon.cy));
      final double alpha = clamp01(0.5 * fade * p * (0.55 + 0.9 * lit));
      if (alpha <= 0.004) continue;
      canvas.save();
      canvas.translate(icon.cx * h, icon.cy * h);
      canvas.rotate(icon.rotation);
      paintLyricVisualizerIconGlyph(
        canvas,
        icon.icon,
        Offset.zero,
        icon.size * h,
        color.toColor(alpha),
      );
      canvas.restore();
    }
  }

  Path _partialPath(LinePath path, double progress, double h) {
    final Path out = Path();
    final double limit = path.total * progress;
    final (double, double)? dash = path.dash;
    final List<Pt> pts = path.points;
    final List<double> lengths = path.lengths;
    if (dash == null) {
      out.moveTo(pts.first.$1 * h, pts.first.$2 * h);
      for (int i = 1; i < pts.length; i++) {
        if (lengths[i] <= limit) {
          out.lineTo(pts[i].$1 * h, pts[i].$2 * h);
        } else {
          final double seg = lengths[i] - lengths[i - 1];
          final double k = seg <= 0 ? 0 : (limit - lengths[i - 1]) / seg;
          out.lineTo(
            lerpD(pts[i - 1].$1, pts[i].$1, k) * h,
            lerpD(pts[i - 1].$2, pts[i].$2, k) * h,
          );
          break;
        }
      }
      return out;
    }
    final double period = math.max(dash.$1 + dash.$2, 1e-4);
    for (int i = 1; i < pts.length; i++) {
      final double l0 = lengths[i - 1];
      final double l1 = math.min(lengths[i], limit);
      if (l0 >= limit) break;
      final double seg = lengths[i] - l0;
      if (seg <= 0) continue;
      double d = l0;
      while (d < l1) {
        final double phase = d % period;
        final double end = phase < dash.$1
            ? math.min(l1, d + dash.$1 - phase)
            : math.min(l1, d + period - phase);
        if (phase < dash.$1) {
          final double k0 = (d - l0) / seg;
          final double k1 = (end - l0) / seg;
          out
            ..moveTo(
              lerpD(pts[i - 1].$1, pts[i].$1, k0) * h,
              lerpD(pts[i - 1].$2, pts[i].$2, k0) * h,
            )
            ..lineTo(
              lerpD(pts[i - 1].$1, pts[i].$1, k1) * h,
              lerpD(pts[i - 1].$2, pts[i].$2, k1) * h,
            );
        }
        d = end + 1e-6;
      }
    }
    return out;
  }

  // -------------------------------------------------------------------------
  // 星空、光雨、浮尘、背景歌词
  // -------------------------------------------------------------------------

  /// 星空点亮与光雨（folia `light/starfall.ts`）：整个单元一份，按领头光位的星空参数；开场时数百个
  /// 光点从画面上方倾泻、落定闪一下，之后留作闪烁的星空，光束里更亮；开场之后光雨沿光柱落下。
  void _paintStars(
    Canvas canvas,
    Size size,
    LumiereFrame f,
    _UnitLayers layers,
    List<ResolvedBeam> beams,
    double unitT,
  ) {
    final StarfallSpec? spec = layers.starfall;
    if (spec == null) return;
    final double h = size.height;
    final double local = unitT + layers.starOffset;
    final double time = f.animTime;
    final Rgb color = f.palette.light;
    final Float64List st = layers.stars;
    for (int i = 0; i < spec.stars; i++) {
      final int o = i * _starStride;
      final double progress = (local - st[o + 4]) / st[o + 5];
      if (progress <= 0) continue;
      final double x = st[o + 1];
      final double toY = st[o + 2];
      final double fromY = st[o + 3];
      final double y = fromY + (toY - fromY) * easeOutCubic(progress);
      final double speed = progress < 1
          ? (toY - fromY) * 3 * math.pow(1 - progress, 2) / st[o + 5]
          : 0;
      final double landedAt = st[o + 4] + st[o + 5];
      final double flash = local >= landedAt
          ? math.exp(-(local - landedAt) / 0.25)
          : 0;
      final double twinkle =
          0.55 + 0.45 * math.sin(time * st[o + 8] * kTau + st[o + 7]);
      final bool bright = st[o] > 0;
      final double lit = compressLight(lightAt(beams, x, y));
      final double base = progress < 1 ? 0.9 : (bright ? 0.7 : 0.45) * twinkle;
      final double alpha = clamp01(
        (base + lit * 0.8 + flash) * spec.brightness,
      );
      _placeStar(
        bright ? _Sprite.star : _Sprite.dot,
        x * h,
        y * h,
        st[o + 6] * (1 + flash * 1.5) * h,
        alpha,
        speed,
        color,
        h,
      );
    }
    // 光雨：开场之后才开始，渐强。
    final double rainIn = clamp01((local - spec.opening * 0.6) / 1.5);
    if (rainIn > 0) {
      final Float64List dr = layers.drops;
      for (int i = 0; i < spec.rain; i++) {
        final int o = i * _dropStride;
        final double period = dr[o + 1];
        final double phase = dr[o + 2];
        final double cycle = fract(time / period + phase);
        final double y = -0.1 + cycle * 1.25;
        final double x = dr[o] + math.sin(time * 0.7 + phase * 6) * dr[o + 4];
        final double lit = compressLight(lightAt(beams, x, y));
        final double edge = clamp01(cycle / 0.08) * clamp01((1 - cycle) / 0.15);
        final double alpha = clamp01(
          (0.18 + lit * 1.1) * edge * rainIn * spec.brightness,
        );
        _placeStar(
          _Sprite.dot,
          x * h,
          y * h,
          dr[o + 3] * h,
          alpha,
          1.25 / period,
          color,
          h,
        );
      }
    }
    _batch.flush(canvas, _sprites, Paint());
  }

  /// 一颗星 / 一滴光雨：光点 + 朝上的拖尾（长度随下落速度）。
  void _placeStar(
    _Sprite sprite,
    double x,
    double y,
    double sizePx,
    double alpha,
    double speed,
    Rgb color,
    double h,
  ) {
    if (alpha <= 0.004) return;
    if (speed > 0.05) {
      final double length = math.min(0.25, speed * 0.09) * h;
      final double thick = math.max(1.5, sizePx * 0.7);
      _batch.add(
        _streakRect(length / thick),
        x,
        y - length / 2,
        thick,
        math.pi / 2,
        color.argb(alpha * 0.6),
      );
    }
    _batch.add(_spriteRect(sprite), x, y, sizePx, 0, color.argb(alpha));
  }

  /// 浮尘（[front] 为假）与前景散景（folia `light/motes.ts`）：整个单元一份，按领头光位的参数；
  /// 位置是 (种子, t) 的闭式函数，亮度按光场取——进了光束才亮，出光束就熄。
  void _paintMotes(
    Canvas canvas,
    Size size,
    LumiereFrame f,
    _UnitLayers layers,
    List<ResolvedBeam> beams, {
    required bool front,
  }) {
    final MotesSpec? spec = front ? layers.frontSpec : layers.motesSpec;
    final Float64List? data = front ? layers.front : layers.motes;
    if (spec == null || data == null || spec.count <= 0) return;
    final double h = size.height;
    final double aspect = size.width / h;
    final double time = f.animTime;
    const double margin = 0.08;
    final double omega = kTau / math.max(spec.swirlPeriod, 0.1);
    // 高频让浮尘闪得更亮（最多 +50%；前景散景不随）。
    final double intensity = front
        ? 1
        : 1 + 0.5 * math.min(1, f.treble) * f.settings.audioResponse;
    final Rgb color = f.palette.light;
    final _Sprite sprite = front ? _Sprite.bokeh : _Sprite.dot;
    for (int i = 0; i < spec.count; i++) {
      final int o = i * _moteStride;
      final double depth = data[o];
      final double speed = 0.45 + depth * 0.9;
      final double swirl = spec.swirl * (0.5 + depth);
      final double x = _wrap(
        data[o + 1] +
            spec.driftX * speed * time +
            swirl * math.sin(time * omega * data[o + 6] + data[o + 4]),
        -margin,
        aspect + margin,
      );
      final double y = _wrap(
        data[o + 2] +
            spec.driftY * speed * time +
            swirl * math.cos(time * omega * data[o + 7] + data[o + 5]),
        -margin,
        1 + margin,
      );
      final double lit = compressLight(lightAt(beams, x, y)) * spec.gain;
      final double twinkle =
          1 -
          spec.twinkle +
          spec.twinkle *
              (0.5 + 0.5 * math.sin(time * data[o + 9] * kTau + data[o + 8]));
      final double alpha = math.min(
        1,
        (lit + spec.ambient) * twinkle * intensity,
      );
      if (alpha <= 0.004) continue;
      _batch.add(
        _spriteRect(sprite),
        x * h,
        y * h,
        data[o + 3] * h,
        0,
        color.argb(alpha),
      );
    }
    _batch.flush(canvas, _sprites, Paint());
  }

  /// 背景歌词（folia `text/lyricEcho.ts`）：每个词被唱到时，在主光源附近出现一个巨大的空心字碎片，
  /// 沿主光束缓慢漂下去，约 7 秒淡出；漂的过程中字彼此散开、转动、斜切。平时很淡，光束里被照亮。
  void _paintEcho(
    Canvas canvas,
    Size size,
    LumiereFrame f,
    _UnitLayers layers,
    List<ResolvedBeam> beams,
    ResolvedBeam? beam,
    double unitT,
  ) {
    final LumiereEcho? echo = layers.echo;
    if (echo == null) return;
    final double h = size.height;
    final double time = f.time;
    final double fontPx = echo.size * h;
    echo.prepare(
      time,
      fontPx: fontPx,
      pixelRatio: math.min(_devicePixelRatio, 1.5),
      style: atlas.style,
    );
    final double intensity = smooth(unitT / 1.2);
    final double opacity = f.settings.echo;
    final double ox = beam?.ox ?? size.width / h / 2;
    final double oy = beam?.oy ?? 0;
    final double bx = beam?.dx ?? 0;
    final double by = beam?.dy ?? 1;
    double halfAt(double distance) =>
        (beam == null ? 0.08 : beam.halfWidth + distance * beam.tanSpread) +
        0.04;
    final Rgb color = f.palette.light;
    final Paint paint = Paint()..filterQuality = FilterQuality.low;
    for (final LumiereEchoFragment fragment in echo.fragments) {
      final double age = time - fragment.birth;
      if (age < 0 || age > kLumiereEchoLife) continue;
      final LumiereEchoLine line = echo.lines[fragment.line];
      final LumiereEchoRaster? raster = line.raster;
      if (raster == null) continue;
      final double presence =
          smooth(age / 0.9) *
          (1 - smooth((age - (kLumiereEchoLife - 2.5)) / 2.5));
      final double alpha = presence * intensity * opacity;
      if (alpha <= 0.003) continue;
      final double distance =
          kLumiereEchoBirthDistance + kLumiereEchoSpeed * fragment.speed * age;
      final double across = fragment.across * halfAt(distance);
      final double x = (ox + bx * distance - by * across) * h;
      final double y = (oy + by * distance + bx * across) * h;
      final double lit = compressLight(lightAt(beams, x / h, y / h));
      final double glyphAlpha = clamp01(alpha * (0.05 + 0.4 * lit));
      if (glyphAlpha <= 0.002) continue;
      canvas
        ..save()
        ..transform(fragment.matrixAt(x, y, age));
      final double split = 0.05 * math.pow(age, 1.3);
      final double middle =
          (raster.left[fragment.start] + raster.right[fragment.end - 1]) / 2;
      for (int i = fragment.start; i < fragment.end; i++) {
        final Rect src = raster.cells[i];
        if (src.isEmpty) continue;
        final int k = i - fragment.start;
        final double gSpeed = fragment.glyphSpeed[k];
        final double gx =
            (raster.left[i] + raster.right[i]) / 2 -
            middle +
            fragment.glyphDx[k] * fontPx * split * gSpeed;
        final double gy = fragment.glyphDy[k] * fontPx * split * gSpeed;
        final Rgb tint = _tint(
          color,
          _keywordAt(f, line.line, i),
          LumiereKeywordMix.echo,
        );
        paint.colorFilter = ColorFilter.mode(
          tint.toColor(glyphAlpha),
          BlendMode.modulate,
        );
        final double w = src.width / raster.pixelRatio;
        final double hh = src.height / raster.pixelRatio;
        canvas
          ..save()
          ..translate(gx, gy)
          ..rotate(fragment.glyphSpin[k] * split * 4)
          ..drawImageRect(
            raster.image,
            src,
            Rect.fromCenter(center: Offset.zero, width: w, height: hh),
            paint,
          )
          ..restore();
      }
      canvas.restore();
    }
  }

  /// 字 [slot] 加进字形批（按物理字号选档）。
  void _glyph(
    int slot,
    double cx,
    double cy,
    double px,
    double rotation,
    int argb,
  ) => _glyphBatch.add(
    atlas,
    slot,
    cx,
    cy,
    px,
    rotation,
    argb,
    devicePixelRatio: _devicePixelRatio,
  );

  // -------------------------------------------------------------------------
  // 歌词窗口
  // -------------------------------------------------------------------------

  void _paintWindow(
    Canvas canvas,
    Size size,
    LumiereFrame f,
    LumiereParagraph unit,
    _ShotRig cur,
    _ShotRig? prev,
    double handoff,
    List<ResolvedBeam> beams,
    double textFade,
  ) {
    final double w = size.width;
    final double h = size.height;
    final LumiereSettings s = f.settings;
    final List<LyricVisualizerLine> unitLines = <LyricVisualizerLine>[
      for (final int i in unit.lineIndices) runtime.lines[i],
    ];
    if (unitLines.isEmpty) return;
    final LumiereProfile a = cur.profile;
    final LumiereProfile b = prev?.profile ?? a;
    final double k = handoff;
    final double rcx = lerpD(b.region.cx, a.region.cx, k) * w;
    final double rcy = lerpD(b.region.cy, a.region.cy, k) * h;
    final double rw = lerpD(b.region.w, a.region.w, k) * w;
    final double rh = lerpD(b.region.h, a.region.h, k) * h;
    double hero = lerpD(b.heroSize, a.heroSize, k) * h * f.fontScale;
    hero = math.min(hero, rw / 3.2);
    final WindowTypography typography = k < 0.5 ? b.typography : a.typography;
    final int focus = math.max(0, focusOf(unitLines, f.time));
    final bool vertical =
        typography == WindowTypography.vertical && lineIsCjk(unitLines[focus]);
    final List<LineShape> shapes = <LineShape>[];
    final List<GlyphRandoms> randoms = <GlyphRandoms>[];
    for (int i = 0; i < unitLines.length; i++) {
      final LyricVisualizerLine line = unitLines[i];
      final int gi = unit.lineIndices[i];
      final bool v =
          vertical ||
          (typography == WindowTypography.crossed &&
              i != focus &&
              lineIsCjk(line));
      final String key = '$v:${hero.round()}:${rw.round()}:${rh.round()}';
      final (String, LineShape)? cached = _shapes[gi];
      if (cached != null && cached.$1 == key) {
        shapes.add(cached.$2);
      } else {
        final List<double> scales = _scales.putIfAbsent(
          gi,
          () => glyphScalesOf(line, seed),
        );
        final LineShape shape = v
            ? shapeVertical(line, scales, rh / hero)
            : shapeHorizontal(line, atlas.advance, scales, rw / hero);
        _shapes[gi] = (key, shape);
        shapes.add(shape);
      }
      randoms.add(
        _randoms.putIfAbsent(
          gi,
          () => GlyphRandoms('$seed:$gi:glyphs', line.glyphs.length),
        ),
      );
    }
    final List<GlyphPlacement> glyphs = layoutWindow(
      WindowInput(
        lines: unitLines,
        shapes: shapes,
        randoms: randoms,
        time: f.time,
        animTime: f.animTime,
        motion: f.motion,
        typography: typography,
        regionCx: rcx,
        regionCy: rcy,
        regionW: rw,
        regionH: rh,
        heroPx: hero,
        neighbors: s.neighbors,
        unlitAlpha: s.unlitOpacity,
        decay: a.decay,
        decayGain: s.decay,
        trails: !s.hideTrails && f.motion,
        curvedSlides: s.trails,
      ),
      vertical: vertical,
    );
    if (glyphs.isEmpty) return;
    final LumierePalette pal = f.palette;
    // 十字爆闪在字的下面（字压在光上才读得清），与字同在文字组里吃 bloom。
    final BurstSpec? burst = a.burst;
    if (burst != null && f.motion && !s.textOnly) {
      _paintBursts(canvas, f, burst, unitLines, focus, glyphs, hero);
    }
    // 追字光斑：跟着正在唱的字，唱前 0.3 秒淡入、唱完 0.6 秒淡出（folia lyricWindow.ts 的 spot）。
    if (!s.textOnly) {
      GlyphPlacement? singing;
      for (final GlyphPlacement g in glyphs) {
        if (!g.current) continue;
        singing = g;
        if (g.lit < 1) break;
      }
      final LyricVisualizerLine focusLine = unitLines[focus];
      final double singStart = focusLine.startMs / 1000;
      final double singEnd = focusLine.endMs / 1000;
      final double spotAlpha =
          textFade *
          smooth((f.time - singStart + 0.3) / 0.3) *
          (1 - smooth((f.time - singEnd) / 0.6));
      if (singing != null && spotAlpha > 0.003) {
        final double sizePx = hero * 5;
        _batch.add(
          _spriteRect(_Sprite.dot),
          singing.x,
          singing.y,
          sizePx * (vertical ? 1.6 : 1),
          0,
          pal.lit.argb(clamp01(0.07 * spotAlpha * singing.alpha)),
        );
        _batch.flush(canvas, _sprites, Paint());
      }
    }
    // 径迹：飞得越远越亮，几乎不动的字不留径迹。
    if (!s.hideTrails && f.motion) {
      final Paint track = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      for (final GlyphPlacement g in glyphs) {
        final List<double>? xs = g.trackX;
        final List<double>? ys = g.trackY;
        if (xs == null || ys == null || g.flying <= 0) continue;
        final Path p = Path()..moveTo(xs.first, ys.first);
        double length = 0;
        for (int i = 1; i < xs.length; i++) {
          p.lineTo(xs[i], ys[i]);
          final double dx = xs[i] - xs[i - 1];
          final double dy = ys[i] - ys[i - 1];
          length += math.sqrt(dx * dx + dy * dy);
        }
        final double strength = math.min(1, length / (hero * 3));
        if (strength <= 0.05) continue;
        track.color = pal.lit.toColor(
          clamp01(0.55 * strength * g.alpha * textFade),
        );
        canvas.drawPath(p, track);
      }
    }
    // 光晕：唱到的字底下一团柔光（bloom 已经很强，只做「局部更亮」的那一点）。
    final List<double> illum = <double>[
      for (final GlyphPlacement g in glyphs)
        compressLight(lightAt(beams, g.x / h, g.y / h)),
    ];
    for (int i = 0; i < glyphs.length; i++) {
      final GlyphPlacement g = glyphs[i];
      final Rgb? kw = _keywordAt(f, g.line, g.glyphIndex);
      final double glyphAlpha = g.alpha * textFade;
      final double a0 =
          glyphAlpha *
          g.lit *
          (0.03 + 0.14 * illum[i] + 0.08 * g.flash) *
          (kw == null ? 1 : kLumiereKeywordHaloGain);
      if (a0 <= 0.003) continue;
      _batch.add(
        _spriteRect(_Sprite.dot),
        g.x,
        g.y,
        g.size * (2.2 + 0.8 * illum[i]) * 0.95,
        0,
        _tint(pal.lit, kw, LumiereKeywordMix.halo).argb(clamp01(a0)),
      );
    }
    _batch.flush(canvas, _sprites, Paint());
    // 字：没唱到的字也会被光柱照出来（冷色、半亮），唱到之后才是暖金色；飞行中的字发亮。
    final double unlitAlpha = s.unlitOpacity;
    for (int i = 0; i < glyphs.length; i++) {
      final GlyphPlacement g = glyphs[i];
      final int? slot = atlas.slotOf(g.char);
      if (slot == null) continue;
      final double ill = illum[i];
      final double revealed = math.min(
        1,
        unlitAlpha + ill * 0.45 + g.flying * 0.4,
      );
      final double heat = clamp01(ill * 1.3 + g.flash * 0.2);
      final double alpha =
          g.alpha *
          textFade *
          (revealed * (1 - g.lit) +
              g.lit * math.min(1, 0.55 + 0.4 * heat + 0.3 * g.flying));
      if (alpha <= 0.003) continue;
      final Rgb lit = _tint(
        pal.lit,
        _keywordAt(f, g.line, g.glyphIndex),
        LumiereKeywordMix.glyph,
      );
      final Rgb hot = lit.mix(
        kWhite,
        clamp01(0.08 * ill + 0.1 * g.flash + 0.25 * g.flying),
      );
      final Rgb cold = pal.unlit.mix(pal.lit, ill * 0.35);
      final Rgb color = cold.mix(hot, g.lit);
      _glyph(slot, g.x, g.y, g.size, g.rotation, color.argb(clamp01(alpha)));
    }
    _glyphBatch.flush(canvas);
    // 闪点：避开笔画中心、按种子上下错落的星形小亮点，闪的过程中略微转动。
    if (f.motion) {
      for (int i = 0; i < glyphs.length; i++) {
        final GlyphPlacement g = glyphs[i];
        final double starAlpha = g.alpha * textFade * g.flash * 0.55;
        if (starAlpha <= 0.003) continue;
        final _StarShape shape = _starShapeOf(g);
        final Rgb? kw = _keywordAt(f, g.line, g.glyphIndex);
        _batch.add(
          _spriteRect(_Sprite.star),
          g.x + g.size * shape.dx,
          g.y + g.size * shape.dy,
          g.size * shape.size * (0.8 + 0.5 * g.flash),
          shape.rotation * (1 + (1 - g.flash) * 0.6),
          (kw == null
                  ? pal.lit.mix(kWhite, 0.5)
                  : lumiereKeywordLight(
                      pal.lit,
                      kw,
                      LumiereKeywordMix.star,
                    ).mix(kWhite, kLumiereKeywordStarWhite))
              .argb(clamp01(starAlpha)),
        );
      }
      _batch.flush(canvas, _sprites, Paint());
    }
  }

  final Map<LyricVisualizerLine, List<_StarShape>> _starShapes =
      Map<LyricVisualizerLine, List<_StarShape>>.identity();

  /// 字 [g] 的闪点形状（folia windowLines.ts 的 starShape；按行播种，缓存）。
  _StarShape _starShapeOf(GlyphPlacement g) {
    final LyricVisualizerLine? line = g.line;
    if (line == null || g.glyphIndex < 0) {
      return const _StarShape(0, -0.3, 0, 1);
    }
    final List<_StarShape> shapes = _starShapes.putIfAbsent(line, () {
      final LumiereRng r = lumiereRng('$seed:${line.position}:stars');
      return <_StarShape>[
        for (int i = 0; i < line.glyphs.length; i++)
          _StarShape(
            -0.15 + r() * 0.5,
            -0.62 + math.pow(r(), 1.4) * 0.9,
            (r() - 0.5) * 0.5,
            0.65 + r() * 0.7,
          ),
      ];
    });
    return g.glyphIndex < shapes.length
        ? shapes[g.glyphIndex]
        : const _StarShape(0, -0.3, 0, 1);
  }

  void _paintBursts(
    Canvas canvas,
    LumiereFrame f,
    BurstSpec burst,
    List<LyricVisualizerLine> unitLines,
    int focus,
    List<GlyphPlacement> glyphs,
    double hero,
  ) {
    final LyricVisualizerLine line = unitLines[focus];
    final double t = f.time;
    final LumiereRng r = lumiereRng('$seed:${line.position}:burst');
    int shown = 0;
    int visible = 0;
    final List<GlyphPlacement> current = glyphs
        .where((GlyphPlacement g) => g.current)
        .toList();
    for (int g = 0; g < line.glyphs.length && shown < 14; g++) {
      final LyricVisualizerGlyph glyph = line.glyphs[g];
      final double roll = r();
      if (glyph.isSpace) continue;
      final int vi = visible++;
      if ((vi + burst.offset) % math.max(1, burst.every) != 0 ||
          roll > burst.density + 0.25) {
        continue;
      }
      final double at = burst.mode == BurstMode.sung
          ? glyph.startMs / 1000
          : line.startMs / 1000 + vi * 0.07;
      final double age = t - at;
      if (age < 0 || age > 0.6 || vi >= current.length) continue;
      final GlyphPlacement p = current[vi];
      final double alpha = math.exp(-age / 0.15) * 0.9;
      final double sz = hero * burst.size * 0.5 * (0.6 + age);
      _batch.add(
        _spriteRect(_Sprite.star),
        p.x,
        p.y,
        sz,
        0,
        _burstColor(
          burst.tint.times(f.palette.lit.mix(kWhite, 0.5)),
          f.palette.lit,
          _keywordAt(f, line, g),
        ).argb(clamp01(alpha)),
      );
      shown++;
    }
    _batch.flush(canvas, _sprites, Paint());
  }

  // -------------------------------------------------------------------------
  // 画框与片尾卡
  // -------------------------------------------------------------------------

  void _paintOverlayFrame(Canvas canvas, Size size, LumiereFrame f) {
    final double w = size.width;
    final double h = size.height;
    final double unit = math.min(w, h);
    final double arm = unit * 0.045;
    final double inset = unit * 0.05;
    final Paint p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = f.palette.lit.toColor(0.5);
    final Path path = Path();
    for (final (double x, double y, double sx, double sy)
        in <(double, double, double, double)>[
          (inset, inset, 1, 1),
          (w - inset, inset, -1, 1),
          (inset, h - inset, 1, -1),
          (w - inset, h - inset, -1, -1),
        ]) {
      path
        ..moveTo(x, y + sy * arm)
        ..lineTo(x, y)
        ..lineTo(x + sx * arm, y);
    }
    // 两侧十字准星
    for (final double x in <double>[inset, w - inset]) {
      path
        ..moveTo(x - arm * 0.3, h / 2)
        ..lineTo(x + arm * 0.3, h / 2)
        ..moveTo(x, h / 2 - arm * 0.3)
        ..lineTo(x, h / 2 + arm * 0.3);
    }
    // 顶部刻度
    for (int i = -3; i <= 3; i++) {
      final double x = w / 2 + i * arm * 0.6;
      path
        ..moveTo(x, inset)
        ..lineTo(x, inset + (i == 0 ? arm * 0.4 : arm * 0.2));
    }
    canvas.drawPath(path, p);
  }

  void _paintCredits(Canvas canvas, Size size, LumiereFrame f, double e) {
    final double w = size.width;
    final double h = size.height;
    final String name = title!.trim();
    final List<String> chars = name.characters.toList();
    final Rgb color = f.palette.lit;
    double widthEm = 0;
    for (final String c in chars) {
      widthEm += atlas.advance(c);
    }
    final double px = math.min(h * 0.07, w * 0.8 / math.max(widthEm, 1));
    final double poster = smooth((e - 0.5) / 1.4);
    if (poster <= 0) return;
    final double step = math.min(0.14, 2.4 / math.max(chars.length, 1));
    double x = w / 2 - widthEm * px / 2;
    final double y = h * 0.44;
    for (int i = 0; i < chars.length; i++) {
      final double adv = atlas.advance(chars[i]) * px;
      final int? slot = atlas.slotOf(chars[i]);
      final double a = smooth((e - 1.5 - i * step) / 0.4);
      if (slot != null && a > 0) {
        _glyph(slot, x + adv / 2, y + (1 - a) * px * 0.3, px, 0, color.argb(a));
      }
      x += adv;
    }
    final double after = 1.5 + chars.length * step;
    for (final (String? text, double scale, double dy, double delay)
        in <(String?, double, double, double)>[
          (artist, 0.42, 1.3, 0),
          (album, 0.34, 1.95, 0.3),
        ]) {
      final String? v = text?.trim();
      if (v == null || v.isEmpty) continue;
      final List<String> cs = v.characters.toList();
      final double sp = px * scale;
      double wEm = 0;
      for (final String c in cs) {
        wEm += atlas.advance(c);
      }
      final double a = smooth((e - after - delay) / 0.8) * 0.8;
      if (a <= 0) continue;
      double cx = w / 2 - wEm * sp / 2;
      for (final String c in cs) {
        final double adv = atlas.advance(c) * sp;
        final int? slot = atlas.slotOf(c);
        if (slot != null) {
          _glyph(
            slot,
            cx + adv / 2,
            y + px * dy,
            sp,
            0,
            f.palette.unlit.argb(a),
          );
        }
        cx += adv;
      }
    }
    _glyphBatch.flush(canvas);
    // 量角器光环 + 取景框
    final double aspect = w / h;
    final LineArtSpec art = mergeArt(<LineArtSpec>[
      protractorHalo(cx: aspect * 0.5, cy: 0.44, radius: 0.3, alpha: 0.4),
      viewfinderFrame(
        aspect: aspect,
        left: 0.12,
        top: 0.28,
        right: 0.88,
        bottom: 0.66,
        delay: 0.1,
        alpha: 0.3,
      ),
    ]);
    final Paint stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (final LinePath path in art.paths) {
      final double p = smooth(
        ((e - 0.5) / 3 - path.delay) / math.max(path.span, 0.01),
      );
      if (p <= 0 || path.points.length < 2) continue;
      stroke.color = color.toColor(clamp01(path.alpha * poster * 0.7));
      canvas.drawPath(_partialPath(path, p, h), stroke);
    }
  }
}
