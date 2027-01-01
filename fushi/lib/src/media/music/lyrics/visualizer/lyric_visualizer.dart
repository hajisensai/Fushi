/// 全屏歌词动画（「歌词动画样式」）的共享契约：样式枚举、每帧输入、配色、可调参数与注册项。
///
/// 思路借鉴 folia-major 的 visualizer（`src/components/visualizer/definition.ts`）：一个宿主
/// 画背景 / 字幕 / 退出，样式只管把歌词画成动画；每个样式一个目录
/// （`modes/<样式>/`），在 `lyric_visualizer_registry.dart` 登记。样式只读这里的契约，不
/// 自己再扫歌词、不自己读偏好。
///
/// 点字查词由样式自己接（[LyricVisualizerContext.onLookup]，目前只有「群唱」，2026-12-24 群反馈
/// 改口）；其余样式仍是纯观赏，单击只唤出宿主的控制条。
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show mapEquals, setEquals;
import 'package:fushi_engine/media/music/music_cover_source.dart'
    show MusicCoverSource;
import 'package:fushi_music/fushi_music.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/music/lyrics/visualizer/book_reactions.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_font.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_audio.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_background.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_runtime.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_asset_placement.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_subtitle_settings.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_theme.dart';

// 音频契约（`LyricVisualizerAudio` / `LyricVisualizerAudioFrame`）与主题契约
// （`LyricVisualizerTheme` / `LyricVisualizerIntensity`）各在自己的文件里，这里一并导出：
// 样式与实现方只 import 本文件即可。
export 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_audio.dart';
export 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_font.dart';
export 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_background.dart';
export 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_asset_placement.dart';
export 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_subtitle_settings.dart';
export 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_theme.dart';

/// 播放位置读口（只读、无副作用）。框架契约自带这一个最小接口，不从 app 组件层引入时钟类型：
/// 否则契约文件会连带导入整个 app（含注册表与全部样式），任何一个样式编不过，所有样式的单测都零执行。
abstract interface class LyricVisualizerClock {
  /// 当前播放位置（逐帧连续）。
  Duration get position;

  /// 整首时长；未知为 [Duration.zero]。
  Duration get duration;
}

/// 样式清单。[prefValue] 是落库值（冻结）；与 folia 的模式 id 一致，便于对照源码。
enum LyricVisualizerMode {
  /// 流光（folia classic / Luminous）：逐词发光。
  luminous('classic'),

  /// 心象（folia cadenza / Mindscape）。
  mindscape('cadenza'),

  /// 浮名（folia fume）。
  fume('fume'),

  /// 云阶（folia partita）。
  partita('partita'),

  /// 群唱（folia cappella）：聊天气泡式。
  cappella('cappella'),

  /// 回环（folia claddagh）：环形歌词。
  claddagh('claddagh'),

  /// 莫奈（folia monet）。
  monet('monet'),

  /// 镜台（folia diorama）：3D 纵深。
  diorama('diorama'),

  /// 时计（folia pendolo）。
  pendolo('pendolo'),

  /// 商籁（folia sonnet）。
  sonnet('sonnet'),

  /// 凝彩（folia tempera）。
  tempera('tempera'),

  /// 绘光（folia lumiere）。
  lumiere('lumiere'),

  /// 雾笺（folia nebbia）。
  nebbia('nebbia'),

  /// 隐喻（folia metaphor）。
  metaphor('metaphor'),

  /// 花火（folia hanabi）。
  hanabi('hanabi'),

  /// 町景（folia machi）。
  machi('machi'),

  /// 倾诉（folia tilt）。
  tilt('tilt'),

  /// 静止（folia still）：静止低占用，不画共享背景。
  still('still');

  const LyricVisualizerMode(this.prefValue);

  /// 落库值（冻结）。
  final String prefValue;

  /// 出厂默认。
  static const LyricVisualizerMode defaultMode = luminous;

  /// 未知 / 缺省值回落 [defaultMode]。
  static LyricVisualizerMode fromPref(String? value) {
    for (final LyricVisualizerMode m in values) {
      if (m.prefValue == value) return m;
    }
    return defaultMode;
  }
}

/// 样式用的配色（取自封面主题；folia 里是 AI / 封面生成的 Theme）。
@immutable
class LyricVisualizerPalette {
  const LyricVisualizerPalette({
    required this.background,
    required this.primary,
    required this.secondary,
    required this.accent,
    required this.text,
    required this.dimText,
    required this.brightness,
  });

  /// 从封面配色推出来。
  factory LyricVisualizerPalette.fromScheme(ColorScheme s) =>
      LyricVisualizerPalette(
        background: s.surface,
        primary: s.primary,
        secondary: s.secondary,
        accent: s.tertiary,
        text: s.onSurface,
        dimText: s.onSurface.withValues(alpha: 0.45),
        brightness: s.brightness,
      );

  final Color background;
  final Color primary;
  final Color secondary;
  final Color accent;

  /// 套上主题的配色覆盖（每项为 null 的沿用本配色）。改了正文色时 [dimText] 跟着按同样透明度重算，
  /// 改了背景时 [brightness] 按背景亮度重估。
  LyricVisualizerPalette applyOverride(LyricVisualizerPaletteOverride? o) {
    if (o == null || o.isEmpty) return this;
    final Color newText = o.text ?? text;
    final Color newBg = o.background ?? background;
    return LyricVisualizerPalette(
      background: newBg,
      primary: o.primary ?? primary,
      secondary: o.secondary ?? secondary,
      accent: o.accent ?? accent,
      text: newText,
      dimText: o.text == null ? dimText : newText.withValues(alpha: 0.45),
      brightness: o.background == null
          ? brightness
          : ThemeData.estimateBrightnessForColor(newBg),
    );
  }

  /// 正在唱 / 已唱的字色。
  final Color text;

  /// 未唱 / 非当前行的字色。
  final Color dimText;
  final Brightness brightness;

  @override
  bool operator ==(Object other) =>
      other is LyricVisualizerPalette &&
      other.background == background &&
      other.primary == primary &&
      other.secondary == secondary &&
      other.accent == accent &&
      other.text == text &&
      other.dimText == dimText &&
      other.brightness == brightness;

  @override
  int get hashCode => Object.hash(
    background,
    primary,
    secondary,
    accent,
    text,
    dimText,
    brightness,
  );
}

// ---------------------------------------------------------------------------
// 可调参数（folia 每个样式的 tuning.ts）
// ---------------------------------------------------------------------------

/// 一项可调参数的声明。样式在注册项里列出，宿主据此画通用的参数面板并落库；样式用
/// [LyricVisualizerTuning] 读取当前值。[key] 落库（冻结）。
sealed class LyricVisualizerTuningSpec {
  const LyricVisualizerTuningSpec({
    required this.key,
    required this.label,
    this.visibleWhen,
    this.section,
  });

  final String key;

  /// 显示名（i18n getter，面板构建时才取，跟随语言切换）。
  final String Function() label;

  /// 条件显隐（folia tuning 的 `visible`）：按面板里当前的值判断这一项要不要显示；null = 总显示。
  /// 隐藏的项照样落库、照样生效，只是不画。
  final bool Function(LyricVisualizerTuning values)? visibleWhen;

  /// 所属分组（可嵌套）；null = 顶层。面板把同一分组的项收进一个可折叠区块。
  final LyricVisualizerTuningSection? section;

  Object get defaultValue;

  /// 把落库值规整成合法值（类型不对 / 越界回落默认）。
  Object normalize(Object? raw);
}

/// 连续数值（滑杆）。
class LyricVisualizerSliderSpec extends LyricVisualizerTuningSpec {
  const LyricVisualizerSliderSpec({
    required super.key,
    required super.label,
    super.visibleWhen,
    super.section,
    required this.min,
    required this.max,
    required this.initial,
    this.divisions,
    this.format,
  });

  final double min;
  final double max;
  final double initial;
  final int? divisions;

  /// 读数格式（缺省两位小数）。
  final String Function(double value)? format;

  @override
  Object get defaultValue => initial;

  @override
  Object normalize(Object? raw) {
    if (raw is! num || raw.isNaN) return initial;
    return raw.toDouble().clamp(min, max);
  }
}

/// 开关。
class LyricVisualizerToggleSpec extends LyricVisualizerTuningSpec {
  const LyricVisualizerToggleSpec({
    required super.key,
    required super.label,
    super.visibleWhen,
    super.section,
    required this.initial,
  });

  final bool initial;

  @override
  Object get defaultValue => initial;

  @override
  Object normalize(Object? raw) => raw is bool ? raw : initial;
}

/// 单选（几个值里选一个）。
class LyricVisualizerChoiceSpec extends LyricVisualizerTuningSpec {
  const LyricVisualizerChoiceSpec({
    required super.key,
    required super.label,
    super.visibleWhen,
    super.section,
    required this.options,
    required this.initial,
  });

  /// 值 → 显示名。
  final List<(String, String Function())> options;
  final String initial;

  @override
  Object get defaultValue => initial;

  @override
  Object normalize(Object? raw) {
    for (final (String v, _) in options) {
      if (v == raw) return v;
    }
    return initial;
  }
}

/// 颜色（folia tuning 的 color）：面板里是配色色板 + 十六进制输入。落库为 ARGB 整数；也认
/// `#RRGGBB` / `#AARRGGBB` 字符串（AI 主题、手写 JSON）。
class LyricVisualizerColorSpec extends LyricVisualizerTuningSpec {
  const LyricVisualizerColorSpec({
    required super.key,
    required super.label,
    required this.initial,
    super.visibleWhen,
    super.section,
    this.swatches = const <Color>[],
    this.allowAlpha = false,
  });

  final Color initial;

  /// 额外的预置色（面板里排在配色色板后面）。
  final List<Color> swatches;

  /// false = 落库前把透明度钉到不透明。
  final bool allowAlpha;

  @override
  Object get defaultValue => initial.toARGB32();

  @override
  Object normalize(Object? raw) {
    int? v;
    if (raw is int) {
      v = raw & 0xFFFFFFFF;
    } else if (raw is String) {
      v = lyricVisualizerParseHexColor(raw)?.toARGB32();
    }
    if (v == null) return initial.toARGB32();
    return allowAlpha ? v : (v | 0xFF000000);
  }
}

/// `#RGB` / `#RRGGBB` / `#AARRGGBB`（`#` 可省）→ 颜色；格式不对为 null。
Color? lyricVisualizerParseHexColor(String raw) {
  String h = raw.trim();
  if (h.startsWith('#')) h = h.substring(1);
  if (h.length == 3) {
    h = h.split('').map((String c) => '$c$c').join();
  }
  if (h.length == 6) h = 'FF$h';
  if (h.length != 8) return null;
  final int? v = int.tryParse(h, radix: 16);
  return v == null ? null : Color(v);
}

/// 颜色 → `#RRGGBB`（不透明）或 `#AARRGGBB`。
String lyricVisualizerHexOf(Color c) {
  final int v = c.toARGB32();
  final String hex = v.toRadixString(16).padLeft(8, '0').toUpperCase();
  return (v >> 24) == 0xFF ? '#${hex.substring(2)}' : '#$hex';
}

/// 文本输入（folia tuning 的 text：如时计的自定义标题、群唱的昵称）。
class LyricVisualizerTextSpec extends LyricVisualizerTuningSpec {
  const LyricVisualizerTextSpec({
    required super.key,
    required super.label,
    this.initial = '',
    super.visibleWhen,
    super.section,
    this.maxLength = 120,
    this.hint,
  });

  final String initial;
  final int maxLength;

  /// 输入框占位提示。
  final String Function()? hint;

  @override
  Object get defaultValue => initial;

  @override
  Object normalize(Object? raw) {
    if (raw is! String) return initial;
    return raw.length > maxLength ? raw.substring(0, maxLength) : raw;
  }
}

/// 用户素材包（群唱头像 / 表情、凝彩图层、莫奈人像）：值是选中的素材包名；面板里能往包里加图、删图。
/// 文件在 app 数据目录 `visualizer_assets/<[style]>/<包名>/`（见 `lyric_visualizer_assets.dart`）。
class LyricVisualizerAssetPackSpec extends LyricVisualizerTuningSpec {
  const LyricVisualizerAssetPackSpec({
    required super.key,
    required super.label,
    required this.style,
    this.initial = 'default',
    super.visibleWhen,
    super.section,
    this.maxFiles = 64,
    this.placement,
  });

  /// 素材目录名（一般是样式的 `LyricVisualizerMode.name`）。
  final String style;
  final String initial;

  /// 非 null = 面板里能逐张设摆放（对齐 / 纵向对齐 / 缩放 / 透明度，folia 凝彩的图层摆放编辑器），
  /// 值是没设过的图用的默认摆放。存在包目录的 `placement.json`，样式用
  /// `LyricVisualizerAssetStore.loadPlacements` 读。
  final LyricVisualizerAssetPlacement? placement;

  /// 一个包最多几张图（导入时超出的丢掉）。
  final int maxFiles;

  @override
  Object get defaultValue => initial;

  @override
  Object normalize(Object? raw) =>
      raw is String && lyricVisualizerIsValidPackName(raw) ? raw : initial;
}

/// 素材包名只许字母数字、`_`、`-`（1–40 个），直接当目录名用。
bool lyricVisualizerIsValidPackName(String name) =>
    RegExp(r'^[A-Za-z0-9_-]{1,40}$').hasMatch(name);

/// 参数分组（可嵌套：[parent] 是上一层）。[key] 只用于识别，不落库。
@immutable
class LyricVisualizerTuningSection {
  const LyricVisualizerTuningSection({
    required this.key,
    required this.label,
    this.parent,
    this.initiallyExpanded = false,
  });

  final String key;
  final String Function() label;
  final LyricVisualizerTuningSection? parent;
  final bool initiallyExpanded;

  /// 从顶层到自己的分组链。
  List<LyricVisualizerTuningSection> get path {
    final List<LyricVisualizerTuningSection> out =
        <LyricVisualizerTuningSection>[];
    LyricVisualizerTuningSection? s = this;
    while (s != null) {
      out.insert(0, s);
      s = s.parent;
    }
    return out;
  }

  @override
  bool operator ==(Object other) =>
      other is LyricVisualizerTuningSection && other.key == key;

  @override
  int get hashCode => key.hashCode;
}

/// 一组命名的参数值（folia 时计的「默认 / 预设 1–3」）。[values] 只需列与默认不同的项。
@immutable
class LyricVisualizerTuningPreset {
  const LyricVisualizerTuningPreset({
    required this.id,
    required this.label,
    required this.values,
    this.preserve = const <String>{},
  });

  final String id;
  final String Function() label;
  final Map<String, Object> values;

  /// 套用时保留用户当前值的参数（folia 时计的预设保留左右镜像：预设只换视角和轮盘）。
  final Set<String> preserve;

  /// 套用后的完整值：默认值叠上预设，[preserve] 里的键再换回 [current] 的值（[current] 为
  /// null 或缺这一项时取默认）。
  Map<String, Object> apply(
    List<LyricVisualizerTuningSpec> specs, {
    Map<String, Object?>? current,
  }) {
    if (preserve.isEmpty || current == null) {
      return LyricVisualizerTuning(specs, values).toMap();
    }
    return LyricVisualizerTuning(specs, <String, Object?>{
      ...values,
      for (final String k in preserve)
        if (current.containsKey(k)) k: current[k],
    }).toMap();
  }
}

/// 某个样式当前生效的参数（落库值按声明规整过，缺的取默认）。
@immutable
class LyricVisualizerTuning {
  LyricVisualizerTuning(
    List<LyricVisualizerTuningSpec> specs,
    Map<String, Object?> stored,
  ) : _values = <String, Object>{
        for (final LyricVisualizerTuningSpec s in specs)
          s.key: s.normalize(stored[s.key]),
      };

  /// 全默认。
  LyricVisualizerTuning.defaults(List<LyricVisualizerTuningSpec> specs)
    : this(specs, const <String, Object?>{});

  final Map<String, Object> _values;

  double number(String key, double fallback) {
    final Object? v = _values[key];
    return v is double ? v : fallback;
  }

  bool flag(String key, bool fallback) {
    final Object? v = _values[key];
    return v is bool ? v : fallback;
  }

  String choice(String key, String fallback) {
    final Object? v = _values[key];
    return v is String ? v : fallback;
  }

  /// 颜色参数（[LyricVisualizerColorSpec]）。
  Color color(String key, Color fallback) {
    final Object? v = _values[key];
    return v is int ? Color(v) : fallback;
  }

  /// 文本参数（[LyricVisualizerTextSpec]）。
  String text(String key, String fallback) {
    final Object? v = _values[key];
    return v is String ? v : fallback;
  }

  /// 素材包名（[LyricVisualizerAssetPackSpec]）。
  String assetPack(String key, String fallback) => text(key, fallback);

  Map<String, Object> toMap() => Map<String, Object>.unmodifiable(_values);

  @override
  bool operator ==(Object other) =>
      other is LyricVisualizerTuning && mapEquals(other._values, _values);

  @override
  int get hashCode => Object.hashAllUnordered(
    _values.entries.map(
      (MapEntry<String, Object> e) => Object.hash(e.key, e.value),
    ),
  );
}

// ---------------------------------------------------------------------------
// 每帧输入
// ---------------------------------------------------------------------------

/// 有声书里一张书中插画在时间轴上的位置。
@immutable
class LyricVisualizerIllustration {
  const LyricVisualizerIllustration({
    required this.id,
    required this.atMs,
    required this.image,
    required this.aspect,
  });

  /// 宿主的稳定编号（点开大图、查打码状态用）。
  final int id;

  /// 出现的时刻（歌词显示时间，毫秒）。
  final int atMs;
  final ImageProvider image;

  /// 宽 / 高。
  final double aspect;
}

/// 歌词动画里点中的一个字（查词用）。
@immutable
class LyricVisualizerTextHit {
  const LyricVisualizerTextHit({
    required this.timelineIndex,
    required this.text,
    required this.charIndex,
    required this.globalRect,
  });

  /// [LyricTimeline.lines] 下标。
  final int timelineIndex;

  /// 整句与被点的字在其中的 UTF-16 下标。
  final String text;
  final int charIndex;

  /// 被点的字的全局矩形（查词弹窗锚点）。
  final Rect globalRect;
}

/// 歌词动画里正在查的词：[LyricTimeline.lines] 下标与它在整句（[LyricVisualizerTextHit.text]）
/// 里的 UTF-16 区间。
@immutable
class LyricVisualizerTextMark {
  const LyricVisualizerTextMark({
    required this.timelineIndex,
    required this.start,
    required this.end,
  });

  final int timelineIndex;
  final int start;
  final int end;

  @override
  bool operator ==(Object other) =>
      other is LyricVisualizerTextMark &&
      other.timelineIndex == timelineIndex &&
      other.start == start &&
      other.end == end;

  @override
  int get hashCode => Object.hash(timelineIndex, start, end);
}

/// 能逐字点的样式接给宿主的一头（见 [LyricVisualizerLookupLink]）。
abstract interface class LyricVisualizerLookupTarget {
  /// [globalPosition] 处有字就发起查词并返回 true。
  bool lookupAt(Offset globalPosition);

  /// 高亮正在查的词（null = 去掉），返回它的全局矩形（跨行取各行合起来的外框）；
  /// 这句不在画面上时为 null。
  Rect? markLookup(LyricVisualizerTextMark? mark);
}

/// 宿主与样式之间的查词通道。查词弹窗开着时整屏盖着一层遮罩，点按到不了样式，宿主把落点经
/// 这里转过来；查到词之后宿主再把命中的范围送回样式高亮，并拿词的位置摆弹窗。能逐字点的样式
/// 在场时 [attach]；没有样式接着时一律当作没点中字。
class LyricVisualizerLookupLink {
  LyricVisualizerLookupTarget? _target;

  void attach(LyricVisualizerLookupTarget target) => _target = target;

  /// 只撤自己那份：换样式的过渡期里新样式可能已经接上了。
  void detach(LyricVisualizerLookupTarget target) {
    if (identical(_target, target)) _target = null;
  }

  /// 见 [LyricVisualizerLookupTarget.lookupAt]（经 [LyricVisualizerContext.onLookup] 发起）。
  bool lookupAt(Offset globalPosition) =>
      _target?.lookupAt(globalPosition) ?? false;

  /// 见 [LyricVisualizerLookupTarget.markLookup]。
  Rect? markLookup(LyricVisualizerTextMark? mark) => _target?.markLookup(mark);
}

/// 宿主交给样式的全部输入（folia 的 `VisualizerSharedProps`）。时间不在这里：样式用
/// [LyricVisualizerFrame]（`lyric_visualizer_frame.dart`）逐帧读 [clock]。
@immutable
class LyricVisualizerContext {
  const LyricVisualizerContext({
    required this.timeline,
    required this.runtime,
    required this.clock,
    required this.offsetMs,
    required this.playing,
    required this.palette,
    required this.tuning,
    required this.seed,
    required this.motion,
    this.fontScale = 1,
    this.cover,
    this.title,
    this.artist,
    this.album,
    this.onSeek,
    this.intensity = LyricVisualizerIntensity.normal,
    this.theme,
    this.audio,
    this.subtitle = LyricVisualizerSubtitleSettings.defaults,
    this.leadAgents,
    this.illustrations = const <LyricVisualizerIllustration>[],
    this.lockedIllustrations = const <int>{},
    this.agentImages = const <int, ImageProvider>{},
    this.agentMembers = const <int, List<int>>{},
    this.lineMoods = const <int, BookMood?>{},
    this.hostFont = LyricVisualizerFont.none,
    this.onOpenIllustration,
    this.onOpenPicture,
    this.onLookup,
    this.lookupLink,
  });

  final LyricTimeline timeline;

  /// 预先算好的行 / 字时间线（按 [timeline] 缓存，样式不要自己再扫）。
  final LyricVisualizerRuntime runtime;

  /// 插值播放时钟（每帧连续）。
  final LyricVisualizerClock clock;

  /// 整首偏移：显示时间 = 播放位置 + [offsetMs]。
  final int offsetMs;
  final bool playing;

  /// 生效配色：封面取色，再套上 [theme] 的配色覆盖（宿主已经套好，样式直接用）。
  final LyricVisualizerPalette palette;
  final LyricVisualizerTuning tuning;

  /// 本首稳定的随机种子（同一首每次布局一致）。
  final int seed;

  /// false = 减弱动态效果 / 墨水屏：样式只画静态帧（不跑粒子 / 漂移），文字照常换行。
  final bool motion;

  /// 歌词字号倍数。
  final double fontScale;

  /// 本首封面的来源（目录 / 在线 / 内嵌）；null = 没有封面。
  final MusicCoverSource? cover;
  final String? title;
  final String? artist;
  final String? album;

  /// 跳到某个播放位置（毫秒，音频时间）。只有声明 `seeksOnLineTap` 的样式会用。
  final ValueChanged<int>? onSeek;

  /// 生效的动画强度（folia `theme.animationIntensity`）：[theme] 指定了就用主题的，否则全局偏好
  /// `music_visualizer_intensity`（宿主已经解析好）。
  final LyricVisualizerIntensity intensity;

  /// 本首的歌词动画主题（AI 主题等）；null = 没有，配色照旧取封面。按词着色用
  /// `theme?.resolveWordColor` / `theme?.colorRangesFor`。
  final LyricVisualizerTheme? theme;

  /// 本首的音频分析；null = 没有（样式经 [audioFrameAt] 自动回落歌词包络）。
  final LyricVisualizerAudio? audio;

  /// 全局字幕偏好（副字幕内容 / 隐藏译文 / 字号 / 字体）。共享字幕与自己排译文的样式都读它。
  final LyricVisualizerSubtitleSettings subtitle;

  /// 念台词的有声书：这一章谁是「我」（[LyricTimeline.agents] 下标，可以不止一位），按说话人
  /// 分角色的样式把他们放在右侧，并给有名字的说话人标名字。null = 歌曲，照演唱者出场顺序分、不标名字。
  final Set<int>? leadAgents;

  /// 念台词的有声书：这一段里的书中插画，按时间排。同一段始终是同一个列表对象。
  final List<LyricVisualizerIllustration> illustrations;

  /// 还在打码（防剧透）的插画 id：样式只能画模糊后的样子。
  final Set<int> lockedIllustrations;

  /// 说话人（[LyricTimeline.agents] 下标）→ 用户给他设的头像；不在表里的由样式自己配。
  /// 同一段时间轴始终是同一个对象。
  final Map<int, ImageProvider> agentImages;

  /// 几个人一起说的说话人 → 里面的每个人（都是 [LyricTimeline.agents] 下标）：头像画这几个人的。
  /// 同一段时间轴始终是同一个对象。
  final Map<int, List<int>> agentMembers;

  /// 有声书里标注过情绪的句子：[LyricTimeline.lines] 下标 → 用哪张表情；值为 null = 标注过、
  /// 但没有对应的表情。不在表里的句子没有标注。同一段时间轴始终是同一个对象。
  final Map<int, BookMood?> lineMoods;

  /// 宿主处的字体（音乐 = 界面字体，有声书 = 正文字体）；样式取 [font]，不直接用它。
  final LyricVisualizerFont hostFont;

  /// 点插画看大图（参数是插画 id）；null = 不可点。
  final ValueChanged<int>? onOpenIllustration;

  /// 点画面里的小图（头像）看大图，参数是大图内容；null = 不可点。
  final ValueChanged<Widget>? onOpenPicture;

  /// 点字查词；null = 不可点。目前只有「群唱」把文字排成能逐字点的样子。
  final ValueChanged<LyricVisualizerTextHit>? onLookup;

  /// 宿主转交落点的通道（见 [LyricVisualizerLookupLink]）；null = 宿主不转交。
  final LyricVisualizerLookupLink? lookupLink;

  /// 当前帧的歌词显示时间（毫秒）。
  int displayTimeMs() => clock.position.inMilliseconds + offsetMs;

  /// 歌词显示时间 → 音频时间（减去整首偏移）。音频契约的时间都是音频时间。
  int audioTimeOf(int displayMs) => displayMs - offsetMs;

  /// 音频时间 → 歌词显示时间。
  int displayTimeOfAudio(int audioMs) => audioMs + offsetMs;

  /// 画歌词用的字体：主题指定的字族在前，宿主的字体（[hostFont]）接在后面。自己画字的样式
  /// 一律用它。
  LyricVisualizerFont get font => hostFont.withFamily(theme?.fontFamily);

  /// 主题指定的字重，已按 [font] 换算；null = 主题没指定，样式用自己的默认字重。
  FontWeight? get themeFontWeight {
    final FontWeight? w = theme?.fontWeight;
    return w == null ? null : font.weight(w);
  }

  /// 画歌词用的字重：主题指定的，没有就是样式自己的 [fallback]，都按 [font] 换算。
  FontWeight fontWeightOr(FontWeight fallback) =>
      themeFontWeight ?? font.weight(fallback);

  /// 主题字重 / 字体套到 [base] 上；[base] 没带字体、主题也没指定时用宿主的字体。字重按
  /// [font] 换算。
  TextStyle applyThemeFont(TextStyle base) {
    final TextStyle own = base.fontFamily == null
        ? base.merge(hostFont.style)
        : base;
    final LyricVisualizerTheme? t = theme;
    if (t == null || (t.fontWeight == null && t.fontFamily == null)) {
      return hostFont.applyWeight(own);
    }
    return font.applyWeight(
      own
          .copyWith(fontWeight: t.fontWeight)
          .merge(
            LyricVisualizerFont.ofStyle(own).withFamily(t.fontFamily).style,
          ),
    );
  }

  /// 歌词显示时间 [displayMs] 这一帧的音频信号：[audio] 包络就绪时是真音频；否则用歌词起字包络
  /// （`runtime.pulseAt`）合成一帧（`fallback = true`），样式只调这一个函数。节拍网格与包络分开
  /// 就绪：包络未就绪但拍点已就绪时，冲击量照样来自真拍点。
  LyricVisualizerAudioFrame audioFrameAt(int displayMs) {
    final LyricVisualizerAudio? a = audio;
    final int audioMs = audioTimeOf(displayMs);
    if (a != null && a.envelopeReady) return a.frameAt(audioMs);
    final LyricVisualizerAudioFrame lyric = lyricPulseAudioFrame(
      runtime,
      displayMs,
    );
    if (a == null || !a.beatsReady) return lyric;
    return LyricVisualizerAudioFrame(
      power: lyric.power,
      low: lyric.low,
      mid: lyric.mid,
      high: lyric.high,
      vocal: lyric.vocal,
      onset: lyric.onset,
      beatImpact: lyricVisualizerImpactAt(a.beatTimesMs, audioMs),
      downbeatImpact: lyricVisualizerImpactAt(
        a.downbeatTimesMs,
        audioMs,
        decayMs: 320,
      ),
      drumImpact: lyric.drumImpact,
      bpm: a.bpm,
      beatsReady: true,
      fallback: true,
    );
  }

  LyricVisualizerContext copyWith({
    LyricTimeline? timeline,
    LyricVisualizerRuntime? runtime,
    LyricVisualizerClock? clock,
    int? offsetMs,
    bool? playing,
    LyricVisualizerPalette? palette,
    LyricVisualizerTuning? tuning,
    int? seed,
    bool? motion,
    double? fontScale,
    MusicCoverSource? cover,
    String? title,
    String? artist,
    String? album,
    ValueChanged<int>? onSeek,
    LyricVisualizerIntensity? intensity,
    LyricVisualizerTheme? theme,
    LyricVisualizerAudio? audio,
    LyricVisualizerSubtitleSettings? subtitle,
    Set<int>? leadAgents,
    List<LyricVisualizerIllustration>? illustrations,
    Set<int>? lockedIllustrations,
    Map<int, ImageProvider>? agentImages,
    Map<int, List<int>>? agentMembers,
    Map<int, BookMood?>? lineMoods,
    LyricVisualizerFont? hostFont,
    ValueChanged<int>? onOpenIllustration,
    ValueChanged<Widget>? onOpenPicture,
    ValueChanged<LyricVisualizerTextHit>? onLookup,
    LyricVisualizerLookupLink? lookupLink,
    bool clearTheme = false,
    bool clearAudio = false,
  }) => LyricVisualizerContext(
    timeline: timeline ?? this.timeline,
    runtime: runtime ?? this.runtime,
    clock: clock ?? this.clock,
    offsetMs: offsetMs ?? this.offsetMs,
    playing: playing ?? this.playing,
    palette: palette ?? this.palette,
    tuning: tuning ?? this.tuning,
    seed: seed ?? this.seed,
    motion: motion ?? this.motion,
    fontScale: fontScale ?? this.fontScale,
    cover: cover ?? this.cover,
    title: title ?? this.title,
    artist: artist ?? this.artist,
    album: album ?? this.album,
    onSeek: onSeek ?? this.onSeek,
    intensity: intensity ?? this.intensity,
    theme: clearTheme ? null : (theme ?? this.theme),
    audio: clearAudio ? null : (audio ?? this.audio),
    subtitle: subtitle ?? this.subtitle,
    leadAgents: leadAgents ?? this.leadAgents,
    illustrations: illustrations ?? this.illustrations,
    lockedIllustrations: lockedIllustrations ?? this.lockedIllustrations,
    agentImages: agentImages ?? this.agentImages,
    agentMembers: agentMembers ?? this.agentMembers,
    lineMoods: lineMoods ?? this.lineMoods,
    hostFont: hostFont ?? this.hostFont,
    onOpenIllustration: onOpenIllustration ?? this.onOpenIllustration,
    onOpenPicture: onOpenPicture ?? this.onOpenPicture,
    onLookup: onLookup ?? this.onLookup,
    lookupLink: lookupLink ?? this.lookupLink,
  );

  /// 值相等：时间线 / 运行时 / 时钟 / 音频按同一对象比（它们本身就是按首缓存的），其余按值。
  /// 宿主据此判断要不要重建样式。
  @override
  bool operator ==(Object other) =>
      other is LyricVisualizerContext &&
      identical(other.timeline, timeline) &&
      identical(other.runtime, runtime) &&
      identical(other.clock, clock) &&
      identical(other.audio, audio) &&
      other.offsetMs == offsetMs &&
      other.playing == playing &&
      other.palette == palette &&
      other.tuning == tuning &&
      other.seed == seed &&
      other.motion == motion &&
      other.fontScale == fontScale &&
      other.cover == cover &&
      other.title == title &&
      other.artist == artist &&
      other.album == album &&
      other.onSeek == onSeek &&
      other.intensity == intensity &&
      other.theme == theme &&
      other.subtitle == subtitle &&
      setEquals(other.leadAgents, leadAgents) &&
      identical(other.illustrations, illustrations) &&
      setEquals(other.lockedIllustrations, lockedIllustrations) &&
      identical(other.agentImages, agentImages) &&
      identical(other.agentMembers, agentMembers) &&
      identical(other.lineMoods, lineMoods) &&
      other.hostFont == hostFont &&
      other.onOpenIllustration == onOpenIllustration &&
      other.onOpenPicture == onOpenPicture &&
      other.onLookup == onLookup &&
      identical(other.lookupLink, lookupLink);

  @override
  int get hashCode => Object.hash(
    identityHashCode(timeline),
    identityHashCode(runtime),
    identityHashCode(clock),
    identityHashCode(audio),
    offsetMs,
    playing,
    palette,
    tuning,
    seed,
    motion,
    fontScale,
    cover,
    title,
    artist,
    album,
    intensity,
    theme,
    subtitle,
    leadAgents == null ? null : Object.hashAllUnordered(leadAgents!),
    identityHashCode(illustrations),
  );
}

/// 没有音频分析时的代用帧：全部由歌词起字包络合成（`fallback = true`）。各分量的衰减不同，让
/// 低频慢、高频快，样式拿频段做的效果不至于完全同相。
LyricVisualizerAudioFrame lyricPulseAudioFrame(
  LyricVisualizerRuntime runtime,
  int displayMs,
) {
  final double pulse = runtime.pulseAt(displayMs);
  if (pulse <= 0 && runtime.activeLineAt(displayMs) < 0) {
    return LyricVisualizerAudioFrame.silent;
  }
  final double slow = runtime.pulseAt(displayMs, decayMs: 480);
  final double fast = runtime.pulseAt(displayMs, decayMs: 110);
  final int li = runtime.activeLineAt(displayMs);
  final double lineOnset = li < 0
      ? 0
      : math.exp(-(displayMs - runtime.lines[li].startMs) / 400.0);
  return LyricVisualizerAudioFrame(
    power: pulse,
    low: slow,
    mid: pulse,
    high: fast,
    vocal: li < 0 ? 0 : 0.35 + 0.65 * pulse,
    onset: fast,
    beatImpact: runtime.pulseAt(displayMs, decayMs: 180),
    downbeatImpact: lineOnset,
    drumImpact: fast,
    fallback: true,
  );
}

/// 样式的注册项（folia `VisualizerRegistryEntry`）。
@immutable
class LyricVisualizerEntry {
  const LyricVisualizerEntry({
    required this.mode,
    required this.label,
    required this.icon,
    required this.builder,
    this.description,
    required this.background,
    this.tunings = const <LyricVisualizerTuningSpec>[],
    this.sharedSubtitle = true,
    this.tuningPresets = const <LyricVisualizerTuningPreset>[],
    this.prewarm,
  });

  final LyricVisualizerMode mode;
  final String Function() label;

  /// 一句话介绍（选择面板里显示）。
  final String Function()? description;
  final IconData icon;

  /// 画样式本体。宿主已经按 [background] 铺好背景；返回的 widget 填满约束。
  final Widget Function(LyricVisualizerContext context) builder;
  final List<LyricVisualizerTuningSpec> tunings;

  /// 按当前参数决定背景（folia 背景独立组合）：用户选的共享背景 / 不要 / 指定某个背景 / 透明。
  /// 每个样式都必须显式声明（守卫测试核对）。
  final LyricVisualizerBackgroundRequest Function(LyricVisualizerTuning tuning)
  background;

  /// 参数预设（面板顶部一排，点一下整组套用）。
  final List<LyricVisualizerTuningPreset> tuningPresets;

  /// 生效的背景请求。
  LyricVisualizerBackgroundRequest backgroundFor(
    LyricVisualizerTuning tuning,
  ) => background(tuning);

  /// true = 宿主在底部画共享的译文 / 下一句字幕；样式自己排译文时填 false。
  final bool sharedSubtitle;

  /// 宿主在歌词页上、当前不是这个样式时调用：在后台预备切进来那一帧的重活（如绘光的字形图集），
  /// 切过来时样式直接接手。[baseStyle] 是宿主处的 `DefaultTextStyle`。返回放掉预备物的回调；
  /// 输入没变时再调应返回 `==` 的回调（宿主据此只放掉不再需要的）。null = 不需要预备。
  final VoidCallback Function(
    LyricVisualizerContext context,
    TextStyle baseStyle,
  )?
  prewarm;
}
