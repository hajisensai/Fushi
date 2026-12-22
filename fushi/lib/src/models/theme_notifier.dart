import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:dynamic_color/dynamic_color.dart';
import 'package:fushi_platform/fushi_channels.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/models/home_tab.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/adaptive/page_backdrop_style.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart';
import 'package:fushi/src/utils/components/accent_logo_image.dart'
    show appLogoFollowsAccent;
import 'package:fushi/src/utils/components/mascot_glow.dart'
    show mascotGlowEnabled;
import 'package:fushi/src/utils/misc/app_icon_preferences.dart'
    show AppIconSelection, currentAppIconSelection;
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/icon_seed_color.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/extension_popup_appearance.dart'
    show kFushiDefaultThemeSeedArgb;
import 'package:material_color_utilities/material_color_utilities.dart';

import 'package:fushi/src/utils/adaptive/design_system_preference.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/models/prefs_core_access.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/system_transparency.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';

/// 钉死色上的文字色：黑 / 白里取 WCAG 对比度更高的那个。
///
/// 以前用 `ThemeData.estimateBrightnessForColor`（相对亮度阈值 0.15）：亮度落在
/// 0.15..0.179 之间的中灰（如 #6E6E6E）会被判「亮」配黑字，对比度只有 ~4.1，
/// 不到 WCAG AA 的 4.5；黑白对比度相等的分界其实是 0.179。直接比对比度，任何
/// 钉死色都至少 4.58:1。
Color _readableOnColor(Color color) {
  final double l = color.computeLuminance();
  final double onBlack = (l + 0.05) / 0.05;
  final double onWhite = 1.05 / (l + 0.05);
  return onWhite >= onBlack ? Colors.white : Colors.black;
}

Color _deriveContainer(Color role, Brightness brightness) {
  final Color target = brightness == Brightness.dark
      ? Colors.black
      : Colors.white;
  return Color.lerp(role, target, brightness == Brightness.dark ? 0.7 : 0.85)!;
}

/// Resolve the `system-theme` [ColorScheme] from whatever the OS actually
/// exposed.
///
/// `DynamicColorPlugin.getCorePalette()` only returns a non-null [palette] on
/// Android (it reads `@android:color/system_*`). On Windows / macOS / Linux it
/// is always null, and the OS theme color is instead exposed through
/// `getAccentColor()`. The canonical dynamic_color path (see its own
/// `DynamicColorBuilder`) is therefore: prefer the full [palette]; otherwise
/// seed from the OS [accent]; and only when the OS exposes neither, fall back
/// to [fallbackSeed]. Missing this [accent] branch is exactly why `system-theme`
/// never followed the Windows accent color at startup (BUG-090).
ColorScheme buildSystemThemeColorScheme({
  required Brightness brightness,
  required Color fallbackSeed,
  CorePalette? palette,
  Color? accent,
}) {
  if (palette != null) {
    return palette.toColorScheme(brightness: brightness);
  }
  final Color seed = accent ?? fallbackSeed;
  return ColorScheme.fromSeed(
    seedColor: seed,
    brightness: brightness,
    // 灰色系统强调色（Windows「自动」灰 / 石墨）没有可信色相，vibrant 会把量化色相
    // 拉成鲜蓝；这类 seed 维持 tonalSpot 的低彩度结果。
    dynamicSchemeVariant: isAchromaticSeed(seed)
        ? DynamicSchemeVariant.tonalSpot
        : kFushiDefaultSchemeVariant,
  );
}

/// M3 Expressive 的默认方案变体：vibrant。
///
/// M3E 要「饱和的 container 色块」：tonalSpot 的 primary 彩度只有 36、容器偏灰，
/// vibrant 把 primary 调色板彩度拉满（同色相，品牌色不跑偏），secondary / tertiary
/// 容器也更鲜明；expressive 变体会把 primary 色相整体旋转（青色 seed 出紫粉主色），
/// 预设之间的色相区分与品牌色都会丢，所以不用作默认。角色色调（tone）与 tonalSpot
/// 同一套，on-色对比度由 DynamicScheme 保证（见 theme_contrast_test.dart）。
/// 中性灰预设仍用 neutral，无彩度 seed 仍走 monochrome，墨水屏不受影响。
const DynamicSchemeVariant kFushiDefaultSchemeVariant =
    DynamicSchemeVariant.vibrant;

/// [buildFushiColorScheme] 的纯函数 memo：`ColorScheme.fromSeed` 走 HCT 色调板
/// 生成、单次非平凡；阅读设置抽屉的主题选择器每次 rebuild 会对每张色卡各调一次
/// （系统 + 预设 7 + 自定义 N），拖字号 slider 时每个 tick 全表 setState 就是
/// 每 tick 一场 HCT 风暴（BUG-969）。入参→结果是纯映射，按参数键缓存即可整体
/// 消除。有界防自定义主题编辑时无限膨胀（编辑逐色微调会产生大量一次性键）。
typedef _FushiSchemeKey = (
  int seed,
  Brightness brightness,
  DynamicSchemeVariant variant,
  int? primary,
  int? secondary,
  int? tertiary,
  int? primaryContainer,
  int? surface,
  bool neutralDerived,
  bool pureBlack,
);
final Map<_FushiSchemeKey, ColorScheme> _fushiSchemeCache =
    <_FushiSchemeKey, ColorScheme>{};
const int _fushiSchemeCacheLimit = 64;

/// [surface]：用户钉死的界面底色（页面 / 卡片 / 菜单）。给了就用
/// [deriveSurfaceRolesFrom] 从它推出整套中性角色（容器梯度、文字、描边、反色），
/// 不再从 seed 的中性调色板取——那套永远带主题色相（tonalSpot neutral chroma 6），
/// 用户想要纯白 / 纯黑底色时没有别的路。
///
/// [pureBlack]：深色下表面走 [applyFushiPureBlackSurfaceLadder]（页面底真黑），
/// 内置「纯黑」预设用；亮色下不起作用。
ColorScheme buildFushiColorScheme({
  required Color seedColor,
  required Brightness brightness,
  DynamicSchemeVariant variant = kFushiDefaultSchemeVariant,
  Color? primary,
  Color? secondary,
  Color? tertiary,
  Color? primaryContainer,
  Color? surface,
  bool neutralDerived = false,
  bool pureBlack = false,
}) {
  final _FushiSchemeKey key = (
    seedColor.toARGB32(),
    brightness,
    variant,
    primary?.toARGB32(),
    secondary?.toARGB32(),
    tertiary?.toARGB32(),
    primaryContainer?.toARGB32(),
    surface?.toARGB32(),
    neutralDerived,
    pureBlack,
  );
  final ColorScheme? cached = _fushiSchemeCache[key];
  if (cached != null) return cached;
  // 中性派生：标签 / 选中项 / 菜单 / 表面这些「派生色」一律灰阶，只留主题色本身
  // 作强调（Windows 亮色主题那种观感）。两种情况走这条路：用户显式开了
  // [neutralDerived]；或 seed 本身无彩度（白 / 灰 / 黑，HCT chroma 极小）——这种
  // seed 在 HCT 里仍有一个随机色相（纯白 ≈ 209°，偏蓝），tonalSpot 又强制给中性色
  // 6 的彩度，结果「选了白色，界面却发蓝」。无彩度的 seed 没有任何色相可言，派生
  // 出带色相的界面只能算 bug。
  final bool neutral = neutralDerived || isAchromaticSeed(seedColor);
  final ColorScheme base = ColorScheme.fromSeed(
    seedColor: seedColor,
    brightness: brightness,
    dynamicSchemeVariant: neutral ? DynamicSchemeVariant.monochrome : variant,
  );
  // 中性派生下主色相关角色仍要来自 seed 自己的色调板（monochrome 会把 primary
  // 也压成灰）：没钉死主色时取 tonalSpot 的 primary / primaryContainer；钉死了主色
  // 但没钉控件底色时，控件底色从钉死的主色推。
  final ColorScheme? accentBase =
      neutral && (primary == null || primaryContainer == null)
      ? ColorScheme.fromSeed(
          seedColor: seedColor,
          brightness: brightness,
          // 无彩度 seed（白 / 灰 / 黑）只有 HCT 量化出的随机色相：vibrant 会把它
          // 拉成满彩度的蓝，选白色主题却得到鲜蓝强调色。这类 seed 的强调色沿用
          // tonalSpot 的低彩度版本（与 M3E 前一致）。
          dynamicSchemeVariant:
              isAchromaticSeed(seedColor) &&
                  variant == DynamicSchemeVariant.vibrant
              ? DynamicSchemeVariant.tonalSpot
              : variant,
        )
      : null;
  final Color? accent = neutral ? (primary ?? accentBase!.primary) : primary;
  final Color? accentContainer = neutral
      ? (primaryContainer ??
            (primary != null
                ? _deriveContainer(primary, brightness)
                : accentBase!.primaryContainer))
      : primaryContainer;
  final Color? secContainer = secondary != null
      ? _deriveContainer(secondary, brightness)
      : null;
  final Color? terContainer = tertiary != null
      ? _deriveContainer(tertiary, brightness)
      : null;
  if (_fushiSchemeCache.length >= _fushiSchemeCacheLimit) {
    _fushiSchemeCache.remove(_fushiSchemeCache.keys.first);
  }
  final SurfaceRoles? surfaceRoles = surface != null
      ? deriveSurfaceRolesFrom(surface)
      : null;
  final ColorScheme withRoles = base.copyWith(
    primary: accent ?? base.primary,
    onPrimary: accent != null ? _readableOnColor(accent) : base.onPrimary,
    // 钉死主色后，从主色派生的两个角色也必须跟着走：inversePrimary 是视频播放器
    // 浅色主题的控件强调色（video_chrome_colors.dart），surfaceTint 决定 M3 表面
    // 上叠的主题色——否则用户改了主题色，播放器仍是 seed 派生的旧色。
    inversePrimary: accent != null
        ? _inversePrimaryFor(accent, brightness)
        : base.inversePrimary,
    // 中性派生下表面不再被主题色叠层染回。
    surfaceTint: neutral ? Colors.transparent : (accent ?? base.surfaceTint),
    secondary: secondary ?? base.secondary,
    onSecondary: secondary != null
        ? _readableOnColor(secondary)
        : base.onSecondary,
    secondaryContainer: secContainer ?? base.secondaryContainer,
    onSecondaryContainer: secContainer != null
        ? _readableOnColor(secContainer)
        : base.onSecondaryContainer,
    tertiary: tertiary ?? base.tertiary,
    onTertiary: tertiary != null ? _readableOnColor(tertiary) : base.onTertiary,
    tertiaryContainer: terContainer ?? base.tertiaryContainer,
    onTertiaryContainer: terContainer != null
        ? _readableOnColor(terContainer)
        : base.onTertiaryContainer,
    primaryContainer: accentContainer ?? base.primaryContainer,
    onPrimaryContainer: accentContainer != null
        ? _readableOnColor(accentContainer)
        : base.onPrimaryContainer,
  );
  if (surfaceRoles == null) {
    return _fushiSchemeCache[key] = pureBlack
        ? applyFushiPureBlackSurfaceLadder(withRoles)
        : applyFushiSurfaceLadder(withRoles);
  }
  return _fushiSchemeCache[key] = withRoles.copyWith(
    surface: surfaceRoles.surface,
    surfaceDim: surfaceRoles.surfaceDim,
    surfaceBright: surfaceRoles.surfaceBright,
    surfaceContainerLowest: surfaceRoles.surfaceContainerLowest,
    surfaceContainerLow: surfaceRoles.surfaceContainerLow,
    surfaceContainer: surfaceRoles.surfaceContainer,
    surfaceContainerHigh: surfaceRoles.surfaceContainerHigh,
    surfaceContainerHighest: surfaceRoles.surfaceContainerHighest,
    onSurface: surfaceRoles.onSurface,
    onSurfaceVariant: surfaceRoles.onSurfaceVariant,
    outline: surfaceRoles.outline,
    outlineVariant: surfaceRoles.outlineVariant,
    inverseSurface: surfaceRoles.inverseSurface,
    onInverseSurface: surfaceRoles.onInverseSurface,
    // 用户钉了底色就不该再被 M3 的主题色叠层染回去。
    surfaceTint: Colors.transparent,
  );
}

/// seed 是否无彩度（白 / 灰 / 黑）：HCT chroma < 4。这种 seed 的「色相」只是浮点
/// 噪声，派生界面必须走中性灰阶。
bool isAchromaticSeed(Color seed) => Hct.fromInt(seed.toARGB32()).chroma < 4;

/// 钉死主色的反色主色：同色相/彩度，色调换到另一明暗档（M3 primary 亮 40 / 暗 80）。
Color _inversePrimaryFor(Color primary, Brightness brightness) {
  final Hct hct = Hct.fromInt(primary.toARGB32());
  final double tone = brightness == Brightness.dark ? 40 : 80;
  return Color(Hct.from(hct.hue, hct.chroma, tone).toInt());
}

/// 从一个用户指定的底色推出的整套中性角色（界面背景可钉死）。
typedef SurfaceRoles = ({
  Color surface,
  Color surfaceDim,
  Color surfaceBright,
  Color surfaceContainerLowest,
  Color surfaceContainerLow,
  Color surfaceContainer,
  Color surfaceContainerHigh,
  Color surfaceContainerHighest,
  Color onSurface,
  Color onSurfaceVariant,
  Color outline,
  Color outlineVariant,
  Color inverseSurface,
  Color onInverseSurface,
});

/// Fushi 的表面层级 tone 表（顺序：containerLowest / surface / containerLow /
/// container / containerHigh / containerHighest）。
///
/// M3 baseline 的六级容器色在亮色下是 tone 100/98/96/94/92/90——相邻只差 2
/// tone，折合 WCAG 对比度约 **1.05**，远低于大面积色块的可辨阈值。M3 本来指望
/// elevation 阴影与 surfaceTint 叠层承担层次，色差只作辅助；但 Fushi 是
/// 「扁平 + 描边」的视觉语言，全局 `elevation: 0` 且 surfaceTint 一律
/// [Colors.transparent]，阴影和叠层都不存在——层次就只剩这 1.05 的色差。
///
/// 更糟的是 [FushiSurfaceColors] 的映射恰好落在阶梯最挤的一段：
/// page=surface(98) / group=surfaceContainerLow(96) / card=surfaceContainer(94)，
/// 这三层是设置页、书架、媒体库里最常同屏出现的组合，总跨度却只有 1.11；而
/// 间距最大的 High / Highest 反倒给了搜索框和菜单这些小面积控件。结果就是页面
/// 底、导航窗格、卡片糊成一片，既不像分层也不像扁平。
///
/// 这里把六级重新排布：相邻层 ≥ 1.07、页面↔卡片 1.16（原 1.11），并把深色下
/// baseline 本身就不均匀的阶梯（1.079 / 1.045 / 1.147 / 1.167）拉齐。**只改
/// tone，色相与彩度沿用原方案**，所以每个主题的性格不变，只是层级看得见了。
///
/// 亮色下探到 93.5 就打住，是因为 tone 90 是 `secondaryContainer` 等
/// `*Container` 角色的地盘：卡片再往下压就会贴上选中态的明度，列表选中项反而
/// 糊掉（压到 92.5 时实测 secondaryContainer↔卡片从 1.109 掉到 1.069）。深色
/// 没有这个约束——那边 `secondaryContainer` 在 tone 30，离得远。
const List<double> _lightSurfaceTones = <double>[
  100,
  99.5,
  96.5,
  93.5,
  90.5,
  87,
];
const List<double> _darkSurfaceTones = <double>[3, 5, 9.5, 14, 19, 24];

/// 把 [scheme] 的六级表面按 [_lightSurfaceTones] / [_darkSurfaceTones] 重算。
///
/// 三条主题路径（系统取色 / 内置预设 / 自定义 seed）出口都过这一道，所以层级
/// 关系是全应用、全平台唯一的：Android 的 `CorePalette.toColorScheme()`（来自
/// 系统壁纸）与桌面的 `fromSeed(accent)` 原本会推出**间距不同**的两套阶梯，
/// 同一个「系统」主题在手机和桌面观感并不一致，收口后两端一致。
///
/// 两种情况不覆盖：墨水屏由 [buildEinkColorScheme] 全塌成纯黑白（层次改由描边
/// 承担），用户钉死底色则走 [deriveSurfaceRolesFrom] 从钉死的那个色推同比例
/// 阶梯——都在各自出口保持语义。
ColorScheme applyFushiSurfaceLadder(ColorScheme scheme) {
  final bool light = scheme.brightness == Brightness.light;
  final List<double> tones = light ? _lightSurfaceTones : _darkSurfaceTones;
  // 锚定原方案的中性色相 / 彩度：tonalSpot 给中性色 chroma 6、monochrome 给 0，
  // 取 surfaceContainer 的 HCT 就能原样继承，不必区分 variant。
  final Hct anchor = Hct.fromInt(scheme.surfaceContainer.toARGB32());
  Color at(double tone) => hctToneKeepingHue(anchor.hue, anchor.chroma, tone);
  return scheme.copyWith(
    surfaceContainerLowest: at(tones[0]),
    surface: at(tones[1]),
    surfaceContainerLow: at(tones[2]),
    surfaceContainer: at(tones[3]),
    surfaceContainerHigh: at(tones[4]),
    surfaceContainerHighest: at(tones[5]),
    // dim / bright 是页面底自己的暗 / 亮变体，必须跟着走：亮色把 highest 压到
    // tone 87 之后，baseline 的 dim(亮 87 / 暗 6) 不再比 highest 暗，语义就倒了。
    surfaceBright: at(light ? tones[1] : 26),
    surfaceDim: at(light ? 85 : 4),
  );
}

/// 深色「纯黑」阶梯（OLED 省电 / 纯黑阅读）：页面底与最低层都是真黑 #000，
/// 其余四级沿用与 [_darkSurfaceTones] 同样的间距往上推，卡片、菜单仍看得出层次。
const List<double> _pureBlackSurfaceTones = <double>[0, 0, 4.5, 9, 14, 19];

/// 深色下把 [scheme] 的表面换成 [_pureBlackSurfaceTones]；亮色原样走
/// [applyFushiSurfaceLadder]——纯黑只是深色的一个变体，用户把全局明暗切到浅色时
/// 这个预设就是一套普通的浅色方案。
ColorScheme applyFushiPureBlackSurfaceLadder(ColorScheme scheme) {
  if (scheme.brightness == Brightness.light) {
    return applyFushiSurfaceLadder(scheme);
  }
  const List<double> tones = _pureBlackSurfaceTones;
  final Hct anchor = Hct.fromInt(scheme.surfaceContainer.toARGB32());
  Color at(double tone) => hctToneKeepingHue(anchor.hue, anchor.chroma, tone);
  return scheme.copyWith(
    surfaceContainerLowest: at(tones[0]),
    surface: at(tones[1]),
    surfaceContainerLow: at(tones[2]),
    surfaceContainer: at(tones[3]),
    surfaceContainerHigh: at(tones[4]),
    surfaceContainerHighest: at(tones[5]),
    surfaceBright: at(24),
    surfaceDim: at(0),
  );
}

/// 按 [hue] / [chroma] / [tone] 取色，但**不许色相漂移**。
///
/// HCT 在极亮 / 极暗端能容纳的彩度很小，请求的彩度超出色域时求解器会连色相一起
/// 漂走：米黄主题（色相 74°）在 tone 99.5 解出的是偏紫的 `#fffdff`（色相 252°），
/// 暖色主题的页面底成了冷白。这里逐级降彩度直到解出的色相落回 [hue] 附近；解出
/// 的彩度不再高于同 tone 纯灰时就退回纯灰。
///
/// 基准是「同 tone 纯灰在 HCT 里读出的彩度」而不是 0：HCT 在极亮端连纯灰都读出
/// 彩度 ~2.8，中性 / monochrome 方案的锚点彩度就落在这一带——它本来就是灰，没有
/// 色相可守，原样取解；否则往更低彩度试反而会解出 #fbfeff 这类更偏的颜色。
Color hctToneKeepingHue(double hue, double chroma, double tone) {
  final int gray = Hct.from(hue, 0, tone).toInt();
  final double grayChroma = Hct.fromInt(gray).chroma;
  if (chroma <= grayChroma + 0.5) {
    return Color(Hct.from(hue, chroma, tone).toInt());
  }
  double c = chroma;
  while (c > grayChroma) {
    final int argb = Hct.from(hue, c, tone).toInt();
    final Hct back = Hct.fromInt(argb);
    final double d = (back.hue - hue).abs() % 360;
    final double hueDistance = d > 180 ? 360 - d : d;
    if (hueDistance <= 10 && back.chroma <= chroma + 1.5) return Color(argb);
    c /= 2;
  }
  return Color(gray);
}

/// 以 [surface] 为页面底色，向对比端（底色偏亮 → 暗，偏暗 → 亮）逐级推出分组 /
/// 卡片 / 搜索框 / 菜单四级底色与文字、描边、反色。
///
/// 层级走 HCT **tone 增量**，间距与 [applyFushiSurfaceLadder] 同源，用户钉底色
/// 前后层次不会一跳。原先是按固定比例向黑 / 白 `Color.lerp`，有两个毛病：比例
/// 照抄 M3 baseline，比新阶梯挤将近一半；而且 sRGB 混色不是感知均匀的——同样
/// 4% 的比例，纯白底下推出的层次清晰可辨，纯黑底下只有 1.06 的对比度（gamma
/// 在暗端压得厉害），钉死纯黑的自定义主题层级基本是看不见的。
///
/// 编辑页预览与词典弹窗都复用它，保证所见即所得。
SurfaceRoles deriveSurfaceRolesFrom(Color surface) {
  final bool dark =
      ThemeData.estimateBrightnessForColor(surface) == Brightness.dark;
  final Color contrast = dark ? Colors.white : Colors.black;
  Color step(double t) => Color.lerp(surface, contrast, t)!;
  // 钉死的底色自己在 HCT 里的位置就是阶梯起点，其余各级按 tone 增量往对比端
  // 走；夹到 [0,100] 是为了钉纯白 / 纯黑这两个端点仍有层次可推。
  final Hct anchor = Hct.fromInt(surface.toARGB32());
  Color tone(double delta) {
    final double t = (anchor.tone + (dark ? delta : -delta))
        .clamp(0, 100)
        .toDouble();
    return Color(Hct.from(anchor.hue, anchor.chroma, t).toInt());
  }

  return (
    surface: surface,
    surfaceDim: dark ? tone(-1) : tone(14.5),
    surfaceBright: surface,
    surfaceContainerLowest: surface,
    surfaceContainerLow: tone(dark ? 4.5 : 3),
    surfaceContainer: tone(dark ? 9 : 6),
    surfaceContainerHigh: tone(dark ? 14 : 9),
    surfaceContainerHighest: tone(dark ? 19 : 12.5),
    onSurface: dark ? const Color(0xDEFFFFFF) : const Color(0xDE000000),
    onSurfaceVariant: dark ? const Color(0x99FFFFFF) : const Color(0x99000000),
    outline: step(0.5),
    outlineVariant: step(0.2),
    inverseSurface: step(0.85),
    onInverseSurface: surface,
  );
}

/// 自定义主题条目 [entry] 的配色——活跃主题、设置色卡与编辑草稿预览的**唯一**
/// 解析链（BUG-2988）。系统取色 / 纯黑 / 墨水屏这三样全局状态显式传入，
/// 调用方（[ThemeNotifier.buildCustomThemeColorScheme]、`AppModel` 的同名门面）
/// 各自取自己那份真值，算法只有这一份。
ColorScheme buildCustomThemeEntryColorScheme(
  CustomThemeEntry entry,
  Brightness brightness, {
  required bool einkMode,
  required bool pureBlack,
  required Color? systemPrimaryColor,
}) {
  if (einkMode) return buildEinkColorScheme(brightness);
  Color? role(int? value) => value == null ? null : Color(value);
  // 开了「跟随系统取色」且系统真有色时用系统色。
  final Color? systemAccent = entry.followSystemAccent
      ? systemPrimaryColor
      : null;
  return buildFushiColorScheme(
    seedColor: systemAccent ?? Color(entry.seed),
    brightness: brightness,
    primary: entry.primaryColor == null
        ? null
        : (systemAccent ?? Color(entry.primaryColor!)),
    secondary: role(entry.secondaryColor),
    tertiary: role(entry.tertiaryColor),
    primaryContainer: role(entry.containerColor),
    surface: role(entry.surfaceColor),
    neutralDerived: entry.neutralDerived,
    pureBlack: pureBlack,
  );
}

/// E-ink mode (墨水屏模式): a pure black-and-white [ColorScheme] built by hand
/// instead of `fromSeed` (any seed would leak hue into the neutral palette).
/// Light = black text on white; dark = white text on black. Every surface
/// container collapses to the background and every accent role collapses to
/// the foreground, so nothing renders as a mid-gray that an e-ink panel would
/// dither. Contrast between surfaces is re-introduced with explicit outlines
/// in `_buildThemeData` (cards/switch tracks get 1px borders when eink is on).
ColorScheme buildEinkColorScheme(Brightness brightness) {
  final Color bg = brightness == Brightness.light ? Colors.white : Colors.black;
  final Color fg = brightness == Brightness.light ? Colors.black : Colors.white;
  return ColorScheme(
    brightness: brightness,
    primary: fg,
    onPrimary: bg,
    primaryContainer: bg,
    onPrimaryContainer: fg,
    secondary: fg,
    onSecondary: bg,
    secondaryContainer: bg,
    onSecondaryContainer: fg,
    tertiary: fg,
    onTertiary: bg,
    tertiaryContainer: bg,
    onTertiaryContainer: fg,
    error: fg,
    onError: bg,
    errorContainer: bg,
    onErrorContainer: fg,
    surface: bg,
    onSurface: fg,
    onSurfaceVariant: fg,
    surfaceDim: bg,
    surfaceBright: bg,
    surfaceContainerLowest: bg,
    surfaceContainerLow: bg,
    surfaceContainer: bg,
    surfaceContainerHigh: bg,
    surfaceContainerHighest: bg,
    outline: fg,
    outlineVariant: fg,
    shadow: Colors.transparent,
    scrim: Colors.black,
    inverseSurface: fg,
    onInverseSurface: bg,
    inversePrimary: bg,
    surfaceTint: Colors.transparent,
  );
}

/// 一个内置主题预设：只有种子色 [seed] + M3 方案变体 [variant]。
///
/// 2026-10-06 用户：「切换主题的时候如果我是深色就要继续保持深色」——预设**只决定
/// 种子色，不决定明暗**：选任何预设都不改写 `brightness_mode`、不强制亮 / 暗，
/// app 与阅读器始终按当前明暗设置（亮 / 暗 / 跟随系统）从种子派生。旧预设带的
/// 「纯黑」语义改为明暗旁的独立开关（[ThemeNotifier.pureBlackDark]）。
typedef ThemePreset = ({Color seed, DynamicSchemeVariant variant});

/// 覆盖所选主题配色的取色来源（见 [ThemeNotifier.activeAccentOverrideSource]）。
enum ThemeAccentOverrideSource {
  /// 「从图片取色」：自定义背景图的颜色。
  pageBackdrop,

  /// 「主题色跟随图标」：自定义 app 图标的颜色。
  appIcon,
}

/// 2026-10 精简前的内置预设（已删）：只为存量 `app_theme_key` 的只读映射保留
/// 种子与语义——[neutral] = 中性灰变体、[dark] = 当年选中时写入的明暗（仅在
/// `brightness_mode` 从未写过时作只读兜底）、[pureBlack] = 纯黑底。
typedef LegacyThemePreset = ({
  Color seed,
  bool neutral,
  bool dark,
  bool pureBlack,
});

/// Default seed for a brand-new / unconfigured custom theme. Matches the legacy
/// `custom_theme_seed` default (the Fushi brand teal); used by migration to
/// decide whether a legacy custom theme was ever actually configured.
const int kCustomThemeDefaultSeed = kFushiDefaultThemeSeedArgb;

/// 品牌默认种子色（默认预设 / 自定义主题默认值 / 兜底主题共用）。
const Color kFushiDefaultSeed = Color(kCustomThemeDefaultSeed);

/// One self-contained custom theme. Replaces the old flat single-set
/// `custom_theme_*` prefs with a value type so the notifier can hold a list of
/// them (TODO-930). `null` on a role color means "not enabled" (the old flat
/// prefs used the `0 == null` sentinel; inside an entry we use real `null`).
class CustomThemeEntry {
  const CustomThemeEntry({
    required this.id,
    required this.name,
    required this.seed,
    this.fontColor,
    this.bgColor,
    this.selectionColor,
    this.selectionTextColor,
    this.primaryColor,
    this.secondaryColor,
    this.tertiaryColor,
    this.containerColor,
    this.sentenceAudioHighlightColor,
    this.linkColor,
    this.surfaceColor,
    this.followSystemAccent = false,
    this.neutralDerived = false,
  });

  final String id;
  final String name;
  final int seed;
  final int? fontColor;
  final int? bgColor;
  final int? selectionColor;

  /// 查词高亮里被选中文字的字色（拍板台 -8azTfJh_v）。null = 跟随正文字色；设了就
  /// 能做「白底黑字 → 选中黑底白字」这种反色高亮。
  final int? selectionTextColor;
  final int? primaryColor;
  final int? secondaryColor;
  final int? tertiaryColor;
  final int? containerColor;
  final int? sentenceAudioHighlightColor;
  final int? linkColor;

  /// 界面底色（页面 / 卡片 / 菜单），null = 由 seed 派生。见 [deriveSurfaceRolesFrom]。
  final int? surfaceColor;

  /// 主题色跟随系统取色（Android 壁纸 Material You / 桌面 OS 强调色）：为 true 时
  /// seed 与钉死的主色都取 [ThemeNotifier.systemPrimaryColor]，[seed] /
  /// [primaryColor] 只作系统不提供时的兜底。
  final bool followSystemAccent;

  /// 派生色中性灰：标签 / 选中项 / 菜单 / 表面不带主题色相，只留主题色作强调。
  final bool neutralDerived;

  CustomThemeEntry copyWith({String? id, String? name, int? seed}) {
    return CustomThemeEntry(
      id: id ?? this.id,
      name: name ?? this.name,
      seed: seed ?? this.seed,
      fontColor: fontColor,
      bgColor: bgColor,
      selectionColor: selectionColor,
      selectionTextColor: selectionTextColor,
      primaryColor: primaryColor,
      secondaryColor: secondaryColor,
      tertiaryColor: tertiaryColor,
      containerColor: containerColor,
      sentenceAudioHighlightColor: sentenceAudioHighlightColor,
      linkColor: linkColor,
      surfaceColor: surfaceColor,
      followSystemAccent: followSystemAccent,
      neutralDerived: neutralDerived,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'seed': seed,
    if (fontColor != null) 'fontColor': fontColor,
    if (bgColor != null) 'bgColor': bgColor,
    if (selectionColor != null) 'selectionColor': selectionColor,
    if (selectionTextColor != null) 'selectionTextColor': selectionTextColor,
    if (primaryColor != null) 'primaryColor': primaryColor,
    if (secondaryColor != null) 'secondaryColor': secondaryColor,
    if (tertiaryColor != null) 'tertiaryColor': tertiaryColor,
    if (containerColor != null) 'containerColor': containerColor,
    // JSON 键与字段同名；历史键 'sasayakiColor'（custom_themes 旧行）已由
    // v71 Drift 迁移一次性改写。分享码不含此键（用 'sk' 段），不受影响。
    if (sentenceAudioHighlightColor != null)
      'sentenceAudioHighlightColor': sentenceAudioHighlightColor,
    if (linkColor != null) 'linkColor': linkColor,
    if (surfaceColor != null) 'surfaceColor': surfaceColor,
    if (followSystemAccent) 'followSystemAccent': true,
    if (neutralDerived) 'neutralDerived': true,
  };

  factory CustomThemeEntry.fromJson(Map<String, dynamic> json) {
    int? asInt(Object? v) => v is int ? v : (v is num ? v.toInt() : null);
    return CustomThemeEntry(
      id: (json['id'] as String?) ?? '',
      name: (json['name'] as String?) ?? '',
      seed: asInt(json['seed']) ?? kCustomThemeDefaultSeed,
      fontColor: asInt(json['fontColor']),
      bgColor: asInt(json['bgColor']),
      selectionColor: asInt(json['selectionColor']),
      selectionTextColor: asInt(json['selectionTextColor']),
      primaryColor: asInt(json['primaryColor']),
      secondaryColor: asInt(json['secondaryColor']),
      tertiaryColor: asInt(json['tertiaryColor']),
      containerColor: asInt(json['containerColor']),
      sentenceAudioHighlightColor: asInt(json['sentenceAudioHighlightColor']),
      linkColor: asInt(json['linkColor']),
      surfaceColor: asInt(json['surfaceColor']),
      followSystemAccent: json['followSystemAccent'] == true,
      neutralDerived: json['neutralDerived'] == true,
    );
  }
}

/// Result of [migrateLegacyCustomTheme]. [shouldWrite] is false when nothing
/// needs persisting (already migrated, or a brand-new user with no legacy data).
class LegacyCustomThemeMigration {
  const LegacyCustomThemeMigration({
    required this.entries,
    required this.selectedId,
    required this.shouldWrite,
  });

  final List<CustomThemeEntry> entries;
  final String? selectedId;
  final bool shouldWrite;
}

/// Idempotent, pure migration of the legacy flat single-set custom theme into
/// the new list model (TODO-930).
///
/// - If [existing] (the `custom_themes` list) is already non-empty: parse and
///   return it, [shouldWrite] = false (idempotent — re-running is a no-op).
/// - Otherwise, if any legacy flat key is "configured" (seed differs from the
///   default, or any role color is non-zero): build exactly one entry from the
///   legacy values (id generated once, empty name → UI shows a default name) and
///   request a write of `custom_themes=[entry]` + `selected_custom_theme_id=id`.
/// - Otherwise (brand-new user, no legacy data): empty list, [shouldWrite] =
///   false.
///
/// Legacy role colors use the `0 == null` sentinel; this maps `0` back to null
/// inside the entry. The legacy flat keys are NOT deleted (kept as read-only
/// fallback, same as TODO-928's handling of custom_theme_dark).
LegacyCustomThemeMigration migrateLegacyCustomTheme({
  required List<String> existing,
  required int legacySeed,
  required int legacyFontColor,
  required int legacyBgColor,
  required int legacySelectionColor,
  required int legacyPrimaryColor,
  required int legacySecondaryColor,
  required int legacyTertiaryColor,
  required int legacyContainerColor,
  required int legacySentenceAudioHighlightColor,
  required int legacyLinkColor,
  required String Function() idGenerator,
}) {
  if (existing.isNotEmpty) {
    final List<CustomThemeEntry> parsed = <CustomThemeEntry>[];
    for (final String s in existing) {
      try {
        final dynamic decoded = jsonDecode(s);
        if (decoded is Map) {
          parsed.add(
            CustomThemeEntry.fromJson(
              decoded.map((k, v) => MapEntry(k.toString(), v)),
            ),
          );
        }
      } catch (_) {
        // Skip malformed rows.
      }
    }
    return LegacyCustomThemeMigration(
      entries: parsed,
      selectedId: parsed.isEmpty ? null : parsed.first.id,
      shouldWrite: false,
    );
  }

  final bool configured =
      legacySeed != kCustomThemeDefaultSeed ||
      legacyFontColor != 0 ||
      legacyBgColor != 0 ||
      legacySelectionColor != 0 ||
      legacyPrimaryColor != 0 ||
      legacySecondaryColor != 0 ||
      legacyTertiaryColor != 0 ||
      legacyContainerColor != 0 ||
      legacySentenceAudioHighlightColor != 0 ||
      legacyLinkColor != 0;

  if (!configured) {
    return const LegacyCustomThemeMigration(
      entries: <CustomThemeEntry>[],
      selectedId: null,
      shouldWrite: false,
    );
  }

  int? nz(int v) => v == 0 ? null : v;
  final CustomThemeEntry entry = CustomThemeEntry(
    id: idGenerator(),
    name: '',
    seed: legacySeed,
    fontColor: nz(legacyFontColor),
    bgColor: nz(legacyBgColor),
    selectionColor: nz(legacySelectionColor),
    primaryColor: nz(legacyPrimaryColor),
    secondaryColor: nz(legacySecondaryColor),
    tertiaryColor: nz(legacyTertiaryColor),
    containerColor: nz(legacyContainerColor),
    sentenceAudioHighlightColor: nz(legacySentenceAudioHighlightColor),
    linkColor: nz(legacyLinkColor),
  );
  return LegacyCustomThemeMigration(
    entries: <CustomThemeEntry>[entry],
    selectedId: entry.id,
    shouldWrite: true,
  );
}

class ThemeNotifier extends ChangeNotifier {
  ThemeNotifier(
    this._db,
    this._textThemeBuilder, {
    String Function()? customThemeIdGenerator,
  }) : _customThemeIdGenerator =
           customThemeIdGenerator ?? _defaultCustomThemeIdGenerator,
       _readOnlyView = false,
       _core = appPrefsCore(_db) {
    // 偏好快照被整体换掉（切 Profile、设置同步导入、别的进程改过、作品叠加层进出、备份
    // 恢复）时重推取色输入并重建主题：登记一次，没有「谁来记得刷新主题」的名单。
    _snapshotMirror = _core.registerMirror(
      PrefMirror(
        name: 'theme',
        causes: PrefsSnapshotCause.all,
        apply: _onPrefsSnapshotReplaced,
      ),
      applyNow: false,
    );
    // 系统「降低透明度」切换时玻璃要立刻回退 / 恢复：重建主题即可。
    SystemTransparency.reduceTransparency.addListener(notifyListeners);
    // 换图标（预设 ↔ 自定义、换自定义图）后「主题色跟随图标」要即时重取色。
    currentAppIconSelection.addListener(_onAppIconSelectionChanged);
  }

  /// 测试替身用：与 [base] 同库、同文本主题与自定义主题 id 生成器的另一份主题（调用方
  /// 随后照常 `onPreferencesLoaded()`），子类只覆写个别成员。
  @visibleForTesting
  ThemeNotifier.sharing(ThemeNotifier base)
    : this(
        base._db,
        base._textThemeBuilder,
        customThemeIdGenerator: base._customThemeIdGenerator,
      );

  /// 反馈 biLEesNqWb：某个**非激活配置**的只读主题视图（浏览器扩展所选配置的查词弹窗
  /// 配色用）。[prefs] 是该配置合成后的整份偏好（`ProfileSettingsView.prefsMap`）。
  ///
  /// 设备侧的取色输入从 [live] 拷过来——系统调色板 / 系统强调色、自定义图标取出的种子都来自
  /// 这台设备（图标选择设备本地、不随配置走），而「用不用它们」的开关仍按 [prefs] 判。页面
  /// 背景图片按配置停放，[prefs] 里就是这份配置自己的图与取色缓存，按它算
  /// （[_profileViewPageBackdropSeeds]）。视图不订阅任何全局通知、不跑载入期迁移；任何
  /// 写入（`_set` / 自定义主题迁移回写）都不落库：设置器抛 [UnsupportedError]，读路径上
  /// 的旧自定义主题迁移只改本视图的内存副本。
  ThemeNotifier.profileView(ThemeNotifier live, Map<String, String> prefs)
    : _db = live._db,
      _textThemeBuilder = live._textThemeBuilder,
      _customThemeIdGenerator = live._customThemeIdGenerator,
      _readOnlyView = true,
      // 库页布局出厂值是设备本地键、不在配置快照里：没选过布局的配置按这台设备的
      // 出厂值读，与 live 一致。
      _core = live._db.fixedPrefsCore(<String, String>{
        ShellLayoutInstallDefault.prefKey: ?live._core.baseRawOf(
          ShellLayoutInstallDefault.prefKey,
        ),
        ...prefs,
      }) {
    _systemPalette = live._systemPalette;
    _systemPaletteIdentity = live._systemPaletteIdentity;
    _systemAccentColor = live._systemAccentColor;
    _appIconSeed = live._appIconSeed;
    // 背景图片按配置停放（`kPageBackdropProfileParkedPrefKeyPrefixes`）：[prefs] 里是这份配置
    // 自己的图片路径与取色缓存，样式也是它自己的。生效设置与种子按它算，不借激活配置发布到
    // 全局 [pageBackdropSettings] 的那份——否则浏览器扩展按别的配置查词时，弹窗配色取的是
    // 激活配置那张图的颜色。
    _pageBackdropImagePresence.addAll(live._pageBackdropImagePresence);
    _pageBackdropImageDirPath = live._pageBackdropImageDirPath;
    final PageBackdropSettings backdrop = _readPageBackdropSettings();
    _viewPageBackdropSettings = backdrop;
    _pageBackdropSeeds = _profileViewPageBackdropSeeds(live, backdrop);
  }

  /// 只读视图自己的页面背景生效设置（[ThemeNotifier.profileView] 建时算定）；live 实例为
  /// null，读全局 [pageBackdropSettings]。
  PageBackdropSettings? _viewPageBackdropSettings;

  /// 本实例的页面背景生效设置：只读视图用自己那份，live 用发布到全局的快照。
  PageBackdropSettings get _effectivePageBackdropSettings =>
      _viewPageBackdropSettings ?? pageBackdropSettings.value;

  /// 只读视图的背景图候选种子色：横屏图与激活配置同一张时沿用 live 已取到的颜色；否则用这份
  /// 配置停放的取色缓存（路径对得上才算）。视图不落库，也不在后台重新取色。
  List<Color> _profileViewPageBackdropSeeds(
    ThemeNotifier live,
    PageBackdropSettings backdrop,
  ) {
    if (!backdrop.hasCustomImage) return const <Color>[];
    final String path = backdrop.landscapeImagePath!;
    final PageBackdropSettings liveBackdrop = pageBackdropSettings.value;
    if (liveBackdrop.hasCustomImage &&
        liveBackdrop.landscapeImagePath == path) {
      return live._pageBackdropSeeds;
    }
    final ({String path, String stamp, List<int> seeds})? cache =
        _readPageBackdropSeedCache();
    return cache != null && _pageBackdropSeedCacheMatches(cache.path, path)
        ? cache.seeds.map(Color.new).toList(growable: false)
        : const <Color>[];
  }

  /// true = [ThemeNotifier.profileView] 建的只读视图。
  final bool _readOnlyView;

  /// 反馈 kEFPY4cuKZ：随配置（Profile）走的主题键——打开带作品级配置的作品时按作品配置读写
  /// （[WorkProfileScope]），离开作品读回全局。图标取色缓存与页面背景图片路径 / 取色缓存描述的
  /// 是这台设备（后者已由 `ProfileKeys.isExcludedPref` 排除），不在其列。
  ///
  /// 作品级归属还没迁进偏好键登记表（要先给 `PrefPolicy` 加作品级字段）：这份名单只减不增，
  /// 条数由 `preference_keys_guard_test.dart` 的棘轮盯着。
  static const Set<String> profileThemePrefKeys = <String>{
    'app_theme_key',
    'brightness_mode',
    kDesignSystemPrefKey,
    // 旧材质键：冻结不读（2026-11 起由 glass_quality 取代），仍随配置留存原值。
    'glass_material',
    kGlassQualityPrefKey,
    'pure_black_dark',
    // 阅读器纸色（拍板台 vJSj4RsKFt）：以前纸色随 app_theme_key 走配置，拆成独立
    // 偏好后照旧随配置 / 作品走，否则在书里改纸色会写穿到全局。
    readerPaperLightPrefKey,
    readerPaperDarkPrefKey,
    'shell_rail_style',
    'shell_content_layout',
    'shell_block_arrangement',
    'shell_smooth_corners',
    tintAppLogoPrefKey,
    mascotGlowPrefKey,
    followAppIconPrefKey,
    audioHighlightColorPrefKey,
    customThemesPrefKey,
    selectedCustomThemeIdPrefKey,
    kPageBackdropPresetPrefKey,
    kPageBackdropStrengthPrefKey,
    kPageBackdropMotionPrefKey,
    kPageBackdropImageBlurPrefKey,
    kPageBackdropImageScrimPrefKey,
    kPageBackdropFollowImageAccentPrefKey,
    kPageBackdropAccentIndexPrefKey,
    kPageBackdropModulePresetsPrefKey,
  };

  /// [key] 是否本类持有、随配置走的主题键（含旧的扁平自定义主题 `custom_theme_*`）。
  static bool isProfileThemePrefKey(String key) =>
      profileThemePrefKeys.contains(key) || key.startsWith('custom_theme_');

  /// 作品级配置会话是否接管 [key]（只读视图有自己那份配置的偏好，不叠会话）。
  bool _workScoped(String key) => _core.isOverlaid(key);

  /// [key] 当前生效的原始编码值：作品会话接管时取会话里的那份，否则取全局值。
  String? _raw(String key) => _core.rawOf(key);

  /// 偏好快照被整体换掉后（[PrefsCore] 按登记重放）：主题键的生效值可能换了一份。
  ///
  /// 作品叠加层进出时全局偏好没被写过，只重推取色输入并重建主题；全局表本身换了
  /// （切 Profile、设置同步导入、别的进程改过、备份恢复）时再跑一遍载入期的归一 / 判定。
  Future<void> _onPrefsSnapshotReplaced(PrefsSnapshotCause? cause) async {
    if (cause == PrefsSnapshotCause.workOverlay) {
      _onAppIconPreferencesLoaded();
      _onPageBackdropPreferencesLoaded();
      notifyListeners();
      return;
    }
    await _afterPreferencesReloaded();
  }

  void _ensureWritable(String operation) {
    if (_readOnlyView) {
      throw UnsupportedError(
        'ThemeNotifier.$operation on a read-only profile view',
      );
    }
  }

  @override
  void dispose() {
    _snapshotMirror?.dispose();
    SystemTransparency.reduceTransparency.removeListener(notifyListeners);
    currentAppIconSelection.removeListener(_onAppIconSelectionChanged);
    _appIconSeedGeneration++;
    // 载入后的背景图改写 / 取色还在路上：释放后不再发布、不再通知。
    _pageBackdropDisposed = true;
    _pageBackdropSeedGeneration++;
    super.dispose();
  }

  // ── 应用图标 ↔ 主题色（两个开关，默认都关）──────────────────────────

  /// 「图标跟随主题色」：内置吉祥物 logo 按当前强调色换色（关 = 始终原图）。
  static const String tintAppLogoPrefKey = 'theme_tint_app_logo';

  /// 「吉祥物光晕」：悬浮球上的吉祥物带一圈呼吸光晕，后台同步时更亮更快（默认关）。
  static const String mascotGlowPrefKey = 'theme_mascot_glow';

  /// 「主题色跟随图标」：用户设置了自定义图标图片时，从图标取种子色当强调色。
  /// 只是**覆盖**生效配色，不改写 `app_theme_key` / 自定义主题，关掉即回到原主题。
  static const String followAppIconPrefKey = 'theme_follow_app_icon';

  /// 取色缓存：`<路径>|<修改时间毫秒>:<字节数>|<ARGB>`。冷启动时先同步用它出首帧
  /// 配色（不闪一下原主题），再异步核对文件有没有换过。
  static const String appIconSeedCachePrefKey = 'theme_app_icon_seed_cache';

  /// 从图标文件取种子色（ARGB）。测试可替换。
  @visibleForTesting
  static Future<int?> Function(String path) appIconSeedExtractor =
      _extractAppIconSeedFromFile;

  static Future<int?> _extractAppIconSeedFromFile(String path) async {
    final Uint8List bytes = await File(path).readAsBytes();
    return extractIconSeedArgb(bytes);
  }

  bool get tintAppLogo => _prefOf<bool>(tintAppLogoPrefKey, false);

  Future<void> setTintAppLogo(bool value) async {
    await _set(tintAppLogoPrefKey, value);
    appLogoFollowsAccent.value = value;
    notifyListeners();
  }

  bool get mascotGlow => _prefOf<bool>(mascotGlowPrefKey, false);

  Future<void> setMascotGlow(bool value) async {
    await _set(mascotGlowPrefKey, value);
    mascotGlowEnabled.value = value;
    notifyListeners();
  }

  bool get followAppIconAccent => _prefOf<bool>(followAppIconPrefKey, false);

  Future<void> setFollowAppIconAccent(bool value) async {
    await _set(followAppIconPrefKey, value);
    notifyListeners();
    _persistSplashColor();
    await refreshAppIconSeed();
  }

  /// 当前自定义图标取出的种子色（最近一次取色结果，不看开关）。
  Color? _appIconSeed;
  int _appIconSeedGeneration = 0;

  /// 「主题色跟随图标」实际生效的种子：开关开着、当前图标是自定义图片、且已取到色。
  /// 没有自定义图标时恒为 null（开关形同关闭，回到原主题）。
  Color? get appIconAccentSeed {
    if (!followAppIconAccent) return null;
    if (!currentAppIconSelection.value.usesCustomFile) return null;
    return _appIconSeed;
  }

  void _onAppIconSelectionChanged() {
    if (!followAppIconAccent) return;
    unawaited(refreshAppIconSeed());
  }

  /// 偏好加载 / 刷新后：发布 logo 换色开关、按需取图标色。
  void _onAppIconPreferencesLoaded() {
    appLogoFollowsAccent.value = tintAppLogo;
    mascotGlowEnabled.value = mascotGlow;
    if (followAppIconAccent) unawaited(refreshAppIconSeed());
  }

  /// 按当前图标重取种子色（开关关着或不是自定义图标时什么都不取）。
  /// 先同步套用缓存，再核对文件修改时间 / 大小，变了才在后台重取。
  Future<void> refreshAppIconSeed() async {
    final int generation = ++_appIconSeedGeneration;
    final AppIconSelection selection = currentAppIconSelection.value;
    if (!followAppIconAccent || !selection.usesCustomFile) {
      // 生效种子随开关 / 图标类型已经变成 null：重建一次回到原主题。
      _onAppIconSeedChanged();
      return;
    }
    final String path = selection.customPath!;
    final List<String>? cache = _readAppIconSeedCache();
    final Color? before = appIconAccentSeed;
    _appIconSeed = cache != null && cache[0] == path
        ? Color(int.parse(cache[2]))
        : null;
    if (appIconAccentSeed != before) _onAppIconSeedChanged();
    String? stamp;
    int? seed;
    try {
      final FileStat stat = await File(path).stat();
      stamp = '${stat.modified.millisecondsSinceEpoch}:${stat.size}';
      if (generation != _appIconSeedGeneration) return;
      if (cache != null && cache[0] == path && cache[1] == stamp) return;
      seed = await appIconSeedExtractor(path);
    } catch (error) {
      debugPrint('[theme] app icon seed extraction failed: $error');
      seed = null;
    }
    if (generation != _appIconSeedGeneration) return;
    final Color? previous = appIconAccentSeed;
    _appIconSeed = seed == null ? null : Color(seed);
    if (appIconAccentSeed != previous) _onAppIconSeedChanged();
    if (seed != null && stamp != null) {
      await _set(appIconSeedCachePrefKey, '$path|$stamp|$seed');
    }
  }

  void _onAppIconSeedChanged() {
    notifyListeners();
    _persistSplashColor();
  }

  List<String>? _readAppIconSeedCache() {
    final Object? raw = _get(appIconSeedCachePrefKey);
    if (raw is! String) return null;
    final int last = raw.lastIndexOf('|');
    if (last <= 0) return null;
    final int mid = raw.lastIndexOf('|', last - 1);
    if (mid <= 0) return null;
    final String seed = raw.substring(last + 1);
    if (int.tryParse(seed) == null) return null;
    return <String>[raw.substring(0, mid), raw.substring(mid + 1, last), seed];
  }

  // ── 页面背景（预设 / 自定义图片 / 图片取色）────────────────────────────
  //
  // 样式类偏好随 Profile 走；图片文件路径与取色缓存设备本地（见
  // `kPageBackdropDeviceLocalPrefKeys`）。生效快照发布到全局
  // [pageBackdropSettings]，路由层背景监听它。

  /// 从背景图文件取候选种子色（ARGB）。测试可替换。
  @visibleForTesting
  static Future<List<int>> Function(String path) pageBackdropSeedExtractor =
      _extractPageBackdropSeedsFromFile;

  /// 背景图复制到的目录。测试可替换。
  @visibleForTesting
  static Future<Directory> Function() pageBackdropImageDirectory =
      _defaultPageBackdropImageDirectory;

  static Future<List<int>> _extractPageBackdropSeedsFromFile(
    String path,
  ) async {
    final Uint8List bytes = await File(path).readAsBytes();
    return extractImageSeedCandidates(
      bytes,
      desired: kPageBackdropSeedCandidates,
    );
  }

  static Future<Directory> _defaultPageBackdropImageDirectory() async {
    return AppPaths.areaDirectory(AppStorageArea.pageBackdrop);
  }

  /// 解析本机背景图目录（[pageBackdropImageDirectory]，测试可替换），交给
  /// [usePageBackdropImageDirectory] 用。
  static Future<Directory> resolvePageBackdropImageDirectory() =>
      pageBackdropImageDirectory();

  /// 本机背景图目录的绝对路径（[pageBackdropImageDirectory] 解析过一次后记下）；偏好里
  /// 存的是文件名，快照发布时同步拼成绝对路径（BUG-5370）。null = 还没解析：存文件名
  /// 的图先当作没有，[_healStoredPageBackdropImagePaths] 解析后重发布。
  String? _pageBackdropImageDirPath;

  Future<Directory> _resolvePageBackdropImageDirectory() async {
    final Directory dir = await pageBackdropImageDirectory();
    _pageBackdropImageDirPath = dir.path;
    return dir;
  }

  /// 在 [onPreferencesLoaded] 之前交给本实例已解析好的背景图目录
  /// （[pageBackdropImageDirectory] 的结果），冷启动第一帧就能把偏好里的文件名拼成
  /// 路径，不先闪一下默认背景。不给也行：载入后异步解析、重发布。
  void usePageBackdropImageDirectory(Directory dir) {
    _pageBackdropImageDirPath = dir.path;
  }

  String? _resolvePageBackdropImage(Object? raw) =>
      resolvePageBackdropImagePath(raw, directory: _pageBackdropImageDirPath);

  PageBackdropPreset get pageBackdropPreset =>
      PageBackdropPreset.fromWire(_get(kPageBackdropPresetPrefKey));

  PageBackdropStrength get pageBackdropStrength =>
      PageBackdropStrength.fromWire(_get(kPageBackdropStrengthPrefKey));

  bool get pageBackdropMotion =>
      _prefOf<bool>(kPageBackdropMotionPrefKey, false);

  PageBackdropBlur get pageBackdropBlur =>
      PageBackdropBlur.fromWire(_get(kPageBackdropImageBlurPrefKey));

  double get pageBackdropScrim =>
      clampPageBackdropScrim(_get(kPageBackdropImageScrimPrefKey));

  /// 「从图片取色」：默认开（选了自己的图，配色跟着图走是预期行为）。
  bool get followPageBackdropAccent =>
      _prefOf<bool>(kPageBackdropFollowImageAccentPrefKey, true);

  /// 用户在候选种子色里选的第几个（越界时夹到最后一个）。
  int get pageBackdropAccentIndex {
    final Object? raw = _get(kPageBackdropAccentIndexPrefKey, defaultValue: 0);
    return raw is int && raw >= 0 ? raw : 0;
  }

  /// 当前横屏图的候选种子色（最近一次取色结果；没有图时为空）。
  List<Color> get pageBackdropSeedCandidates =>
      List<Color>.unmodifiable(_pageBackdropSeeds);

  List<Color> _pageBackdropSeeds = const <Color>[];
  int _pageBackdropSeedGeneration = 0;

  /// 「从图片取色」实际生效的种子：选了自定义图片、图片在、开关开着、且已取到色。
  /// 只读已发布的快照，不碰文件系统（主题每次构建都会走到这里）。
  Color? get pageBackdropAccentSeed {
    if (!_effectivePageBackdropSettings.hasCustomImage) return null;
    if (!followPageBackdropAccent) return null;
    if (_pageBackdropSeeds.isEmpty) return null;
    return _pageBackdropSeeds[math.min(
      pageBackdropAccentIndex,
      _pageBackdropSeeds.length - 1,
    )];
  }

  /// 覆盖生效主题的种子：背景图取色优先，其次「主题色跟随图标」。两者都只是覆盖，
  /// 不改写主题偏好。
  Color? get _overrideAccentSeed => pageBackdropAccentSeed ?? appIconAccentSeed;

  /// 当前是谁在覆盖主题配色（没有覆盖时为 null）。主题选择行 / 自定义主题编辑页据此
  /// 提示「配色来自背景图 / 图标」——否则点色卡毫无反应、用户不知道为什么。与
  /// [_overrideAccentSeed] 同优先级。
  ThemeAccentOverrideSource? get activeAccentOverrideSource {
    if (pageBackdropAccentSeed != null) {
      return ThemeAccentOverrideSource.pageBackdrop;
    }
    if (appIconAccentSeed != null) return ThemeAccentOverrideSource.appIcon;
    return null;
  }

  /// 用户选主题的唯一入口（设置页色卡、自定义主题编辑页「应用」、`config set
  /// appearance.theme`、控制通道 `select=true`，都经 [AppModel.pickAppThemeKey]）：
  /// 用户明确要这个主题，就关掉所有**正在生效**的取色覆盖，让所选主题真正显示。
  /// 背景图 / 自定义图标本身保留，只是不再取色；没生效的开关不动；两个都生效时都关，
  /// 否则关掉背景图取色后又落到图标取色上。
  ///
  /// 开关与主题键同一批落库、只通知一次：分步写会先按「关了取色、还没换主题」的
  /// 中间态重建一帧（闪一下旧主题色）。
  ///
  /// [setAppThemeKey] 是另一种写法：只换键、不碰取色开关，只给「不是用户在选主题」
  /// 的写入用（删掉当前自定义主题后指回剩余主题）。同步 / 恢复整份写偏好，取色开关
  /// 随同一份快照一起到位，不经这两个入口。
  Future<void> pickAppThemeKey(String key) async {
    final bool releaseBackdrop = pageBackdropAccentSeed != null;
    final bool releaseIcon = appIconAccentSeed != null;
    await _setAppThemeKeyKeepingEffective(
      key,
      extraWrites: <String, String>{
        if (releaseBackdrop)
          kPageBackdropFollowImageAccentPrefKey: PrefCodec.encode(false),
        if (releaseIcon) followAppIconPrefKey: PrefCodec.encode(false),
      },
    );
    // 作废还在跑的图标取色（开关已关，晚到的结果不该再套上）。
    if (releaseIcon) ++_appIconSeedGeneration;
    notifyListeners();
    _persistSplashColor();
  }

  /// 背景图文件是否存在的核对结果（路径 → 存在）。快照发布在 UI isolate 上、每次
  /// 改任何一项背景设置都会重读，所以这里**不碰文件系统**：没核对过的路径先按存在
  /// 发布（图片层自带 errorBuilder，读不到只是空白一帧），由
  /// [_verifyPageBackdropImages] 在 [refreshPageBackdropSeeds] 里异步核对，核出
  /// 不存在（换了设备 / 文件被删）再重发布、回落到默认样式。导入时自己复制的文件
  /// 直接记为存在。
  final Map<String, bool> _pageBackdropImagePresence = <String, bool>{};

  bool _pageBackdropImageKnownPresent(String path) =>
      _pageBackdropImagePresence[path] ?? true;

  PageBackdropSettings _readPageBackdropSettings() => PageBackdropSettings(
    preset: pageBackdropPreset,
    strength: pageBackdropStrength,
    motion: pageBackdropMotion,
    landscapeImagePath: existingPageBackdropImagePath(
      _resolvePageBackdropImage(_get(kPageBackdropLandscapeImagePrefKey)),
      exists: _pageBackdropImageKnownPresent,
    ),
    portraitImagePath: existingPageBackdropImagePath(
      _resolvePageBackdropImage(_get(kPageBackdropPortraitImagePrefKey)),
      exists: _pageBackdropImageKnownPresent,
    ),
    blur: pageBackdropBlur,
    scrim: pageBackdropScrim,
  );

  /// 各模块单独设的背景（[kPageBackdropModulePresetsPrefKey] +
  /// [kPageBackdropModuleImagesPrefKey]），图片路径按与全局同一份存在性核对过滤。
  Map<HomeTab, PageBackdropModuleOverride> _readPageBackdropModuleOverrides() =>
      _readPageBackdropOverrides<HomeTab>(
        decodePageBackdropModulePresets(
          _get(kPageBackdropModulePresetsPrefKey),
        ),
        decodePageBackdropModuleImages(_get(kPageBackdropModuleImagesPrefKey)),
      );

  /// 各页面单独设的背景（与模块同存在两个模块键里，键名是页面 wire）。
  Map<PageBackdropPage, PageBackdropModuleOverride>
  _readPageBackdropPageOverrides() =>
      _readPageBackdropOverrides<PageBackdropPage>(
        decodePageBackdropPagePresets(_get(kPageBackdropModulePresetsPrefKey)),
        decodePageBackdropPageImages(_get(kPageBackdropModuleImagesPrefKey)),
      );

  /// 模块 / 页面两层共用：预设 + 图片拼成覆盖，图片按存在性核对过滤。
  Map<K, PageBackdropModuleOverride> _readPageBackdropOverrides<K>(
    Map<K, PageBackdropPreset> presets,
    Map<K, PageBackdropModuleImages> images,
  ) {
    return Map<K, PageBackdropModuleOverride>.unmodifiable(
      <K, PageBackdropModuleOverride>{
        for (final MapEntry<K, PageBackdropPreset> e in presets.entries)
          e.key: PageBackdropModuleOverride(
            preset: e.value,
            landscapeImagePath: existingPageBackdropImagePath(
              _resolvePageBackdropImage(images[e.key]?.landscape),
              exists: _pageBackdropImageKnownPresent,
            ),
            portraitImagePath: existingPageBackdropImagePath(
              _resolvePageBackdropImage(images[e.key]?.portrait),
              exists: _pageBackdropImageKnownPresent,
            ),
          ),
      },
    );
  }

  /// 偏好里所有背景图（全局两张 + 各模块的）的本机绝对路径，供存在性核对。
  Iterable<String> _storedPageBackdropImagePaths() sync* {
    for (final String key in const <String>[
      kPageBackdropLandscapeImagePrefKey,
      kPageBackdropPortraitImagePrefKey,
    ]) {
      if (_resolvePageBackdropImage(_get(key)) case final String path) {
        yield path;
      }
    }
    for (final PageBackdropModuleImages images
        in decodePageBackdropScopedImages(
          _get(kPageBackdropModuleImagesPrefKey),
        ).values) {
      if (_resolvePageBackdropImage(images.landscape) case final String path) {
        yield path;
      }
      if (_resolvePageBackdropImage(images.portrait) case final String path) {
        yield path;
      }
    }
  }

  /// 异步核对偏好里的背景图（全局 + 各模块）在本机是否还在（每个路径只核一次）；
  /// 有不在的就重发布快照。
  Future<void> _verifyPageBackdropImages() async {
    bool missing = false;
    for (final String raw in _storedPageBackdropImagePaths().toList()) {
      if (_pageBackdropImagePresence.containsKey(raw)) continue;
      final bool present = await File(raw).exists();
      _pageBackdropImagePresence[raw] = present;
      if (!present) missing = true;
    }
    if (missing) _publishPageBackdrop();
  }

  /// 重读偏好发布快照；生效种子变了就重建主题。模块单独的设置一并发布（它们
  /// 不参与取色：配色只跟全局背景图走）。
  void _publishPageBackdrop() {
    final Color? before = pageBackdropAccentSeed;
    pageBackdropSettings.value = _readPageBackdropSettings();
    pageBackdropModuleOverrides.value = _readPageBackdropModuleOverrides();
    pageBackdropPageOverrides.value = _readPageBackdropPageOverrides();
    if (pageBackdropAccentSeed != before) _onAppIconSeedChanged();
  }

  void _onPageBackdropPreferencesLoaded() {
    _publishPageBackdrop();
    // 冷启动首帧就套上取色缓存（不等下面的异步改写 / 核对），不先闪一下原主题。
    final PageBackdropSettings settings = pageBackdropSettings.value;
    if (settings.hasCustomImage) {
      _applyPageBackdropSeedCache(settings.landscapeImagePath!);
    }
    final Future<void> settle = _settleStoredPageBackdropImages();
    _pageBackdropImagesSettled = settle;
    unawaited(settle);
  }

  Future<void> _pageBackdropImagesSettled = Future<void>.value();
  bool _pageBackdropDisposed = false;

  /// 最近一次载入后的「存量路径改写 + 取色核对」跑完（测试等它）。
  @visibleForTesting
  Future<void> get pageBackdropImagesSettled => _pageBackdropImagesSettled;

  /// 载入后：先把存量绝对路径改写成文件名（顺带解析背景图目录），再取色 + 核对存在性。
  Future<void> _settleStoredPageBackdropImages() async {
    // 这份配置没设任何背景图：不用解析目录、不用改写（别的配置停放的旧值切过来变成
    // live 时，那次载入再改写）。
    if (!_hasStoredPageBackdropImage()) {
      await refreshPageBackdropSeeds();
      return;
    }
    try {
      await _serializePageBackdropImageMutation(
        _healStoredPageBackdropImagePaths,
      );
    } catch (error, stack) {
      // 改写失败不影响能找到的图（读路径照常按文件名 / 原路径解析），下次载入再试；
      // 记应用日志以便排查。
      ErrorLogService.instance.log('page_backdrop.heal_paths', error, stack);
    }
    if (_pageBackdropDisposed) return;
    await refreshPageBackdropSeeds();
  }

  /// live 偏好里有没有设任何背景图（全局两张 + 各模块），不看文件在不在。
  bool _hasStoredPageBackdropImage() {
    for (final String key in const <String>[
      kPageBackdropLandscapeImagePrefKey,
      kPageBackdropPortraitImagePrefKey,
    ]) {
      final Object? raw = _get(key);
      if (raw is String && raw.isNotEmpty) return true;
    }
    return decodePageBackdropScopedImages(
      _get(kPageBackdropModuleImagesPrefKey),
    ).isNotEmpty;
  }

  /// BUG-5370：把偏好里早先写下的背景图绝对路径改写成文件名——live 的全局两张、
  /// 模块 JSON，以及各配置停放的值（`kPageBackdropProfileParkedPrefKeyPrefixes`）。
  /// 只在文件名确实在当前背景图目录里时改写（iOS 换了容器 UUID / 桌面换了数据根，文件
  /// 跟着目录搬过来了，旧路径却悬空）；找不到的原样留着，按不存在回落默认样式。幂等：
  /// 全是文件名时只列一次目录。只在 [_serializePageBackdropImageMutation] 里调用。
  Future<void> _healStoredPageBackdropImagePaths() async {
    final Directory dir = await _resolvePageBackdropImageDirectory();
    final Set<String> names = <String>{};
    try {
      await for (final FileSystemEntity entity in dir.list(
        followLinks: false,
      )) {
        if (entity is File) names.add(pageBackdropImageFileName(entity.path));
      }
    } on PathNotFoundException {
      // 目录还没建过：没有可找回的文件，只需按解析出的目录重发布。
    }
    if (_pageBackdropDisposed) return;
    if (names.isNotEmpty) {
      for (final String key in const <String>[
        kPageBackdropLandscapeImagePrefKey,
        kPageBackdropPortraitImagePrefKey,
      ]) {
        final String? healed = healPageBackdropImageRef(
          _get(key),
          inDirectory: names.contains,
        );
        if (healed != null) await _set(key, healed);
      }
      final String? modules = healPageBackdropModuleImagesValue(
        _get(kPageBackdropModuleImagesPrefKey),
        inDirectory: names.contains,
      );
      if (modules != null) {
        await _set(kPageBackdropModuleImagesPrefKey, modules);
      }
      final Map<String, String> all = await _db.getAllPrefs();
      for (final MapEntry<String, String> pref in all.entries) {
        final String? healed = _healParkedPageBackdropImagePref(
          pref.key,
          pref.value,
          names,
        );
        if (healed != null) {
          await _db.setPref(pref.key, PrefCodec.encode(healed));
        }
      }
    }
    if (_pageBackdropDisposed) return;
    _publishPageBackdrop();
  }

  /// 停放键 [key]（原始编码值 [raw]）里存量绝对路径的改写结果；不是图片停放键或不用改
  /// 返回 null。
  static String? _healParkedPageBackdropImagePref(
    String key,
    String raw,
    Set<String> names,
  ) {
    for (final MapEntry<String, String> e
        in kPageBackdropProfileParkedPrefKeyPrefixes.entries) {
      if (e.key == kPageBackdropSeedCachePrefKey) continue;
      if (!key.startsWith(e.value) || raw.isEmpty) continue;
      final Object? value = PrefCodec.decodeUntyped(raw);
      return e.key == kPageBackdropModuleImagesPrefKey
          ? healPageBackdropModuleImagesValue(
              value,
              inDirectory: names.contains,
            )
          : healPageBackdropImageRef(value, inDirectory: names.contains);
    }
    return null;
  }

  Future<void> setPageBackdropPreset(PageBackdropPreset preset) async {
    await _set(kPageBackdropPresetPrefKey, preset.wire);
    _publishPageBackdrop();
    await refreshPageBackdropSeeds();
  }

  Future<void> setPageBackdropStrength(PageBackdropStrength strength) async {
    await _set(kPageBackdropStrengthPrefKey, strength.wire);
    _publishPageBackdrop();
  }

  Future<void> setPageBackdropMotion(bool value) async {
    await _set(kPageBackdropMotionPrefKey, value);
    _publishPageBackdrop();
  }

  Future<void> setPageBackdropBlur(PageBackdropBlur blur) async {
    await _set(kPageBackdropImageBlurPrefKey, blur.wire);
    _publishPageBackdrop();
  }

  Future<void> setPageBackdropScrim(double scrim) async {
    await _set(kPageBackdropImageScrimPrefKey, clampPageBackdropScrim(scrim));
    _publishPageBackdrop();
  }

  Future<void> setFollowPageBackdropAccent(bool value) async {
    final Color? before = pageBackdropAccentSeed;
    await _set(kPageBackdropFollowImageAccentPrefKey, value);
    if (pageBackdropAccentSeed != before) _onAppIconSeedChanged();
  }

  Future<void> setPageBackdropAccentIndex(int index) async {
    final Color? before = pageBackdropAccentSeed;
    await _set(kPageBackdropAccentIndexPrefKey, math.max(0, index));
    if (pageBackdropAccentSeed != before) _onAppIconSeedChanged();
  }

  /// 把用户选的图片复制进 app 数据目录当背景（[portrait] = 竖屏单独用的那张），
  /// 并切到「自定义图片」预设。每次换图都写新文件名（[FileImage] 按路径缓存解码
  /// 结果，同名覆盖会继续显示旧图）；旧文件没有别的配置再用时随后删除
  /// （[_sweepUnreferencedPageBackdropImages]）。
  Future<void> importPageBackdropImage(File source, {required bool portrait}) =>
      _serializePageBackdropImageMutation(() async {
        final Directory dir = await _resolvePageBackdropImageDirectory();
        final String name = await _copyPageBackdropImage(
          source,
          dir,
          portrait ? 'portrait' : 'landscape',
        );
        final String key = portrait
            ? kPageBackdropPortraitImagePrefKey
            : kPageBackdropLandscapeImagePrefKey;
        await _set(key, name);
        if (!portrait) await _set(kPageBackdropPresetPrefKey, 'custom');
        await _sweepUnreferencedPageBackdropImages();
        _publishPageBackdrop();
        if (!portrait) {
          await _set(kPageBackdropAccentIndexPrefKey, 0);
          await refreshPageBackdropSeeds();
        }
      });

  /// 把 [source] 复制进 [dir]（文件名 `<slot>-<毫秒>.<扩展名>`，每次换图都是新名字），
  /// 记为存在，返回**文件名**（偏好只存文件名，BUG-5370）。
  Future<String> _copyPageBackdropImage(
    File source,
    Directory dir,
    String slot,
  ) async {
    await dir.create(recursive: true);
    final String name = source.path.split(RegExp(r'[\\/]')).last;
    final int dot = name.lastIndexOf('.');
    final String ext = dot > 0 ? name.substring(dot).toLowerCase() : '.img';
    final String fileName =
        '$slot-${DateTime.now().millisecondsSinceEpoch}$ext';
    final String target = resolvePageBackdropImagePath(
      fileName,
      directory: dir.path,
    )!;
    await source.copy(target);
    _pageBackdropImagePresence[target] = true;
    return fileName;
  }

  // ── 按模块 / 页面单独设置背景（反馈 DYI1IOZxSM、拍板台 xxbbL0j15l）──────────

  /// [tab] 单独设的背景；null = 跟随全局。
  PageBackdropModuleOverride? pageBackdropModuleOverride(HomeTab tab) =>
      pageBackdropModuleOverrides.value[tab];

  /// [page] 单独设的背景；null = 继承所属模块。
  PageBackdropModuleOverride? pageBackdropPageOverride(PageBackdropPage page) =>
      pageBackdropPageOverrides.value[page];

  /// [wire] 这一层（模块 / 页面）留着的横屏图是否在本机：只看图片表，不看这一层当前有没有
  /// 单独的预设——恢复跟随只删预设、图留着，之后切回「自定义图片」靠它判断不必重新选图。
  bool pageBackdropScopedHasLandscapeImage(String wire) =>
      existingPageBackdropImagePath(
        _resolvePageBackdropImage(
          decodePageBackdropScopedImages(
            _get(kPageBackdropModuleImagesPrefKey),
          )[wire]?.landscape,
        ),
        exists: _pageBackdropImageKnownPresent,
      ) !=
      null;

  /// 给 [tab] 单独设预设；[preset] 为 null = 恢复跟随全局。只删预设，这一模块的图片
  /// 留着（换图 / 清图才动图片文件），所以 `settings.set` 的回读式撤销能原样写回
  /// 「自定义图片」而不丢图。
  /// 选「自定义图片」但本模块还没有图时由调用方先走 [importPageBackdropModuleImage]。
  Future<void> setPageBackdropModulePreset(
    HomeTab tab,
    PageBackdropPreset? preset,
  ) => _setScopedPageBackdropPreset(pageBackdropModuleWire(tab), preset);

  /// 给 [page] 单独设预设；[preset] 为 null = 恢复继承所属模块（本页的图片留着，同上），
  /// [PageBackdropPreset.plain] = 在这一页关掉背景装饰。
  Future<void> setPageBackdropPagePreset(
    PageBackdropPage page,
    PageBackdropPreset? preset,
  ) => _setScopedPageBackdropPreset(page.wire, preset);

  /// 把用户选的图片复制进 app 数据目录当 [tab] 的背景（[portrait] = 竖屏单独用的
  /// 那张）。换横屏图同时把这个模块切到「自定义图片」。模块图片不参与取色。
  Future<void> importPageBackdropModuleImage(
    HomeTab tab,
    File source, {
    required bool portrait,
  }) => _importScopedPageBackdropImage(
    pageBackdropModuleWire(tab),
    'module',
    source,
    portrait: portrait,
  );

  /// [importPageBackdropModuleImage] 的页面版：换横屏图同时把 [page] 切到「自定义图片」。
  Future<void> importPageBackdropPageImage(
    PageBackdropPage page,
    File source, {
    required bool portrait,
  }) => _importScopedPageBackdropImage(
    page.wire,
    'page',
    source,
    portrait: portrait,
  );

  /// 去掉 [tab] 竖屏单独的那张图（竖屏回到与本模块横屏图共用）。
  Future<void> clearPageBackdropModulePortraitImage(HomeTab tab) =>
      _clearScopedPageBackdropPortraitImage(pageBackdropModuleWire(tab));

  /// 去掉 [page] 竖屏单独的那张图（竖屏回到与本页横屏图共用）。
  Future<void> clearPageBackdropPagePortraitImage(PageBackdropPage page) =>
      _clearScopedPageBackdropPortraitImage(page.wire);

  /// 模块 / 页面两层共用的写入：两层存在同一对 JSON 键里，按 wire 整体读改写，
  /// 改一层不会丢掉另一层的设置。
  Future<void> _setScopedPageBackdropPreset(
    String wire,
    PageBackdropPreset? preset,
  ) => _serializePageBackdropImageMutation(() async {
    final Map<String, PageBackdropPreset> presets =
        decodePageBackdropScopedPresets(
          _get(kPageBackdropModulePresetsPrefKey),
        );
    if (preset == null) {
      presets.remove(wire);
    } else {
      presets[wire] = preset;
    }
    await _set(
      kPageBackdropModulePresetsPrefKey,
      encodePageBackdropScopedPresets(presets),
    );
    _publishPageBackdrop();
  });

  /// [slot] 只进复制件的文件名（`<slot>-<wire>-<朝向>-<毫秒>`），便于排查。
  Future<void> _importScopedPageBackdropImage(
    String wire,
    String slot,
    File source, {
    required bool portrait,
  }) => _serializePageBackdropImageMutation(() async {
    final Directory dir = await _resolvePageBackdropImageDirectory();
    final String name = await _copyPageBackdropImage(
      source,
      dir,
      '$slot-$wire-${portrait ? 'portrait' : 'landscape'}',
    );
    final Map<String, PageBackdropModuleImages> images =
        decodePageBackdropScopedImages(_get(kPageBackdropModuleImagesPrefKey));
    final PageBackdropModuleImages current =
        images[wire] ?? (landscape: null, portrait: null);
    images[wire] = portrait
        ? (landscape: current.landscape, portrait: name)
        : (landscape: name, portrait: current.portrait);
    await _set(
      kPageBackdropModuleImagesPrefKey,
      encodePageBackdropScopedImages(images),
    );
    if (!portrait) {
      final Map<String, PageBackdropPreset> presets =
          decodePageBackdropScopedPresets(
            _get(kPageBackdropModulePresetsPrefKey),
          );
      presets[wire] = PageBackdropPreset.custom;
      await _set(
        kPageBackdropModulePresetsPrefKey,
        encodePageBackdropScopedPresets(presets),
      );
    }
    await _sweepUnreferencedPageBackdropImages();
    _publishPageBackdrop();
  });

  Future<void> _clearScopedPageBackdropPortraitImage(String wire) =>
      _serializePageBackdropImageMutation(() async {
        final Map<String, PageBackdropModuleImages> images =
            decodePageBackdropScopedImages(
              _get(kPageBackdropModuleImagesPrefKey),
            );
        final PageBackdropModuleImages? current = images[wire];
        if (current == null || current.portrait == null) return;
        images[wire] = (landscape: current.landscape, portrait: null);
        await _set(
          kPageBackdropModuleImagesPrefKey,
          encodePageBackdropScopedImages(images),
        );
        await _sweepUnreferencedPageBackdropImages();
        _publishPageBackdrop();
      });

  /// 去掉竖屏单独的那张图（竖屏回到与横屏共用）。
  Future<void> clearPageBackdropPortraitImage() =>
      _serializePageBackdropImageMutation(() async {
        await _set(kPageBackdropPortraitImagePrefKey, '');
        await _sweepUnreferencedPageBackdropImages();
        _publishPageBackdrop();
      });

  /// 删掉背景图目录里已经没人引用的复制件（只扫 [pageBackdropImageDirectory]，绝不碰用户原图）。
  ///
  /// 背景图按配置记（[kPageBackdropProfileParkedPrefKeyPrefixes]）：同一个文件可能同时是几份配置的
  /// 背景——没停放过的配置沿用切换前的图，复制配置会共用同一路径——所以换图时不能直接删旧文件，
  /// 要看偏好表里 live 键与各配置的停放值还有没有人指着它。激活配置自己的停放值是旧值，不算
  /// （[pageBackdropReferencedImagePaths]）。删掉的配置留下的孤儿文件在下一次换图时一并收掉。
  /// 只在 [_serializePageBackdropImageMutation] 里调用：并发换图时别的调用刚复制、还没写进偏好的
  /// 新文件会被当成孤儿。
  Future<void> _sweepUnreferencedPageBackdropImages() async {
    final Directory dir = await _resolvePageBackdropImageDirectory();
    final Map<String, String> prefs = await _db.getAllPrefs();
    String? activeUid;
    try {
      activeUid = await _db.resolveActiveProfileUid();
    } on ProfileNotFoundException {
      // 激活配置行不在（只在纯 DB 测试里出现）：所有停放值都算引用，宁可多留。
      activeUid = null;
    }
    final Set<String> referenced = <String>{
      for (final String path in pageBackdropReferencedImagePaths(
        prefs,
        skipParkedUid: activeUid == null || activeUid.isEmpty
            ? null
            : activeUid,
      ))
        _pageBackdropNameKey(path),
    };
    final List<File> orphans = <File>[];
    try {
      await for (final FileSystemEntity entity in dir.list(
        followLinks: false,
      )) {
        if (entity is! File) continue;
        if (referenced.contains(_pageBackdropNameKey(entity.path))) continue;
        orphans.add(entity);
      }
    } on PathNotFoundException {
      // 目录还没建过：没有可收的文件。
      return;
    }
    for (final File file in orphans) {
      _pageBackdropImagePresence.remove(file.path);
      try {
        await file.delete();
      } on PathNotFoundException {
        // 已经不在了：要的结果就是「没有这个文件」。
        continue;
      } on FileSystemException catch (error, stack) {
        // 删不掉只是留下一个孤儿文件，不影响当前背景；记进应用日志以便排查。
        ErrorLogService.instance.log(
          'page_backdrop.cleanup_old_image',
          error,
          stack,
        );
      }
    }
  }

  /// 清扫比对用的键：文件名（偏好里存文件名，存量值是绝对路径也只看文件名——旧容器
  /// 路径悬空时按整条路径比，会把目录里正被引用的同名文件当孤儿删掉，BUG-5370）；
  /// Windows / macOS 默认文件系统不分大小写时统一小写。
  static String _pageBackdropNameKey(String path) {
    final String name = pageBackdropImageFileName(path);
    return Platform.isWindows || Platform.isMacOS ? name.toLowerCase() : name;
  }

  /// 取色缓存记的图与 [path] 是否同一张：按文件名比（缓存写文件名，存量缓存是绝对
  /// 路径；背景图文件名带毫秒时间戳，同名即同图）。
  static bool _pageBackdropSeedCacheMatches(String cached, String path) =>
      pageBackdropImageFileName(cached) == pageBackdropImageFileName(path);

  /// 背景图的写操作排队执行：一次换图的「复制 → 写偏好 → 收孤儿」不与另一次交错，
  /// 否则后者刚复制、还没写进偏好的文件会被前者的清扫当孤儿删掉。
  Future<void> _pageBackdropImageMutationTail = Future<void>.value();

  Future<void> _serializePageBackdropImageMutation(
    Future<void> Function() action,
  ) {
    final Future<void> run = _pageBackdropImageMutationTail.then(
      (_) => action(),
    );
    // 队尾吞掉失败只为不卡住后面的操作；失败本身照常从 [run] 抛给调用方。
    _pageBackdropImageMutationTail = run.then<void>(
      (_) {},
      onError: (Object _) {},
    );
    return run;
  }

  /// 按当前横屏图重取候选种子色（没选自定义图片时清空），并异步核对全局与各模块
  /// 的背景图还在不在。先同步套用缓存，再核对
  /// 文件修改时间 / 大小，变了才在后台重取（与「主题色跟随图标」同一做法）。
  Future<void> refreshPageBackdropSeeds() async {
    final int generation = ++_pageBackdropSeedGeneration;
    String? currentPath() {
      final PageBackdropSettings settings = pageBackdropSettings.value;
      return settings.hasCustomImage ? settings.landscapeImagePath : null;
    }

    void clearSeeds() {
      final Color? before = pageBackdropAccentSeed;
      _pageBackdropSeeds = const <Color>[];
      if (pageBackdropAccentSeed != before) _onAppIconSeedChanged();
    }

    final String? path = currentPath();
    if (path == null) {
      clearSeeds();
      // 全局没有图也要核对各模块单独的图（不在就让那个模块退回全局）。
      await _verifyPageBackdropImages();
      return;
    }
    // 同步段：先套缓存（冷启动首帧就是缓存里的颜色，不先闪一下原主题）。
    final ({String path, String stamp, List<int> seeds})? cache =
        _applyPageBackdropSeedCache(path);
    // 异步核对图片还在不在；不在会重发布快照（回落默认样式），取色随之作废。
    await _verifyPageBackdropImages();
    if (generation != _pageBackdropSeedGeneration) return;
    if (currentPath() != path) {
      clearSeeds();
      notifyListeners();
      return;
    }
    String? stamp;
    List<int> seeds;
    try {
      final FileStat stat = await File(path).stat();
      stamp = '${stat.modified.millisecondsSinceEpoch}:${stat.size}';
      if (generation != _pageBackdropSeedGeneration) return;
      if (cache != null &&
          _pageBackdropSeedCacheMatches(cache.path, path) &&
          cache.stamp == stamp) {
        return;
      }
      seeds = await pageBackdropSeedExtractor(path);
    } catch (error, stack) {
      // 取色失败（图片解码不了等）不影响背景本身，只是不覆盖配色；记应用日志。
      ErrorLogService.instance.log('page_backdrop.extract_seeds', error, stack);
      seeds = const <int>[];
    }
    if (generation != _pageBackdropSeedGeneration) return;
    final Color? previous = pageBackdropAccentSeed;
    _pageBackdropSeeds = seeds.map(Color.new).toList(growable: false);
    if (pageBackdropAccentSeed != previous) _onAppIconSeedChanged();
    // 设置页的候选色圆点要跟着变（种子没变也要通知一次）。
    notifyListeners();
    if (seeds.isNotEmpty) {
      await _set(
        kPageBackdropSeedCachePrefKey,
        '${pageBackdropImageFileName(path)}|$stamp|${seeds.join(',')}',
      );
    }
  }

  /// 按取色缓存套上 [path] 的候选色（缓存不是这张图就清空），返回读到的缓存。
  ({String path, String stamp, List<int> seeds})? _applyPageBackdropSeedCache(
    String path,
  ) {
    final Color? before = pageBackdropAccentSeed;
    final ({String path, String stamp, List<int> seeds})? cache =
        _readPageBackdropSeedCache();
    _pageBackdropSeeds =
        cache != null && _pageBackdropSeedCacheMatches(cache.path, path)
        ? cache.seeds.map(Color.new).toList(growable: false)
        : const <Color>[];
    if (pageBackdropAccentSeed != before) _onAppIconSeedChanged();
    return cache;
  }

  ({String path, String stamp, List<int> seeds})? _readPageBackdropSeedCache() {
    final Object? raw = _get(kPageBackdropSeedCachePrefKey);
    if (raw is! String) return null;
    final int last = raw.lastIndexOf('|');
    if (last <= 0) return null;
    final int mid = raw.lastIndexOf('|', last - 1);
    if (mid <= 0) return null;
    final List<int> seeds = <int>[];
    for (final String part in raw.substring(last + 1).split(',')) {
      final int? argb = int.tryParse(part);
      if (argb == null) return null;
      seeds.add(argb);
    }
    if (seeds.isEmpty) return null;
    return (
      path: raw.substring(0, mid),
      stamp: raw.substring(mid + 1, last),
      seeds: seeds,
    );
  }

  // Stable, testable id source. Defaults to epoch-millis + a monotonic counter
  // so two entries created in the same millisecond never collide. Tests can
  // inject a deterministic generator. (TODO-930)
  final String Function() _customThemeIdGenerator;
  static int _customThemeIdCounter = 0;
  static String _defaultCustomThemeIdGenerator() {
    final int n = _customThemeIdCounter++;
    return 'ct-${DateTime.now().millisecondsSinceEpoch}-$n';
  }

  static const String appUiScaleModeAuto = 'auto';
  static const String appUiScaleModeCustom = 'custom';

  final FushiDatabase _db;
  final TextTheme Function() _textThemeBuilder;

  /// 本连接唯一的偏好缓存（只读配置视图 = 那份配置快照上的固定实例）。本类不存偏好副本。
  final PrefsCore _core;

  /// 设计系统偏好（`design_system` / `glass_quality`）的持有方：读写、隐藏旧值归一、派生
  /// 进主题工厂的设计系统输入都在组件层的它那里，本类只持有、不判设计系统。与本实例同一份
  /// 偏好缓存（只读配置视图上同样只读）。
  late final DesignSystemPreference designSystemPreference =
      DesignSystemPreference(
        core: _core,
        db: _db,
        readOnly: _readOnlyView,
        onChanged: notifyListeners,
        isListening: () => hasListeners,
      );
  PrefMirrorRegistration? _snapshotMirror;
  // Invalidates an async migration reload whenever a newer local write or
  // full preference snapshot has taken ownership of the in-memory value.
  double _autoAppUiScale = FushiAppUiScale.defaultScale;
  // 当前视口下可生效的最大界面大小（见 FushiAppUiScale.maxScaleForViewport）；
  // 拿到真实视口前不设限。
  double _appUiScaleCap = FushiAppUiScale.maxScale;

  CorePalette? _systemPalette;
  String? _systemPaletteIdentity;
  // OS accent color, the only system-color signal Windows / macOS / Linux
  // expose (getCorePalette is Android-only there). Used to seed `system-theme`
  // when [_systemPalette] is null (BUG-090).
  Color? _systemAccentColor;

  Color? get systemPrimaryColor {
    if (_systemPalette != null) return Color(_systemPalette!.primary.get(40));
    return _systemAccentColor;
  }

  /// 两种明暗的 Android 壁纸方案是否同源；只作镜像缓存身份，不是可派生种子。
  /// 墨水屏覆盖了壁纸方案，切换时也必须淘汰另一明暗留下的彩色镜像。
  String? get activeSystemPaletteIdentity {
    final String? identity = _systemPaletteIdentity;
    if (appThemeKey != 'system-theme' || identity == null) return null;
    return einkMode ? '$identity:eink' : identity;
  }

  Future<void> refreshSystemPalette() async {
    CorePalette? palette;
    try {
      palette = await DynamicColorPlugin.getCorePalette();
    } catch (_) {
      palette = null;
    }
    // Android yields a full palette; elsewhere it is null, so fall back to the
    // OS accent color (the canonical dynamic_color path).
    Color? accent;
    if (palette == null) {
      try {
        accent = await DynamicColorPlugin.getAccentColor();
      } catch (_) {
        accent = null;
      }
    }
    // 值没变就不广播（BUG-2010）。本方法挂在 `AppLifecycleState.resumed` 上，而
    // 桌面端每次窗口激活都会走一遍 resumed，于是「无条件 notifyListeners」＝
    // 「每把 Fushi 拉到前台一次就让整棵树重建一次」。重建本身无害，但它会引爆
    // 任何把 FutureBuilder 的 future 写在 build 里的页面——那种页面会退回
    // waiting、内容整块消失一帧（用户报的「一拉到前台就闪」）。系统调色板本就
    // 极少变，这里只在真变了时才通知；订阅方少一次无谓重建，闪的放大器就没了。
    final bool unchanged =
        palette == _systemPalette && accent == _systemAccentColor;
    _systemPalette = palette;
    _systemAccentColor = accent;
    if (unchanged) return;
    // 固定宽度 ARGB 编码 + SHA-256：跨进程稳定，不能用对象 hashCode。
    // 只在系统颜色真变化时计算，重复 resumed 不重算、不额外广播。
    if (palette == null) {
      _systemPaletteIdentity = null;
    } else {
      final String colors = palette.asList().map((int argb) {
        return (argb & 0xFFFFFFFF).toRadixString(16).padLeft(8, '0');
      }).join();
      _systemPaletteIdentity =
          'android-v1:${sha256.convert(utf8.encode(colors))}';
    }
    // 自定义主题也可以显式跟随系统强调色，与系统主题消费同一份取色结果。
    if (appThemeKey == 'system-theme' ||
        (activeCustomThemeEntry?.followSystemAccent ?? false)) {
      notifyListeners();
    }
  }

  /// 测试夹具取本实例的偏好缓存用（`test/helpers/theme_fixture.dart` 的
  /// `loadFromPrefsSnapshot` 经它喂几行固定偏好）。生产代码一律经装载过的连接缓存读写。
  @visibleForTesting
  PrefsCore get prefsCoreForTesting => _core;

  /// 偏好装载完成后的载入期归一（同步）：重推取色输入、隐藏设计系统值归一、库页布局出厂值
  /// 判定。落盘是 fire-and-forget，各自带错误处理。
  void onPreferencesLoaded() {
    _ensureWritable('onPreferencesLoaded');
    _onAppIconPreferencesLoaded();
    _onPageBackdropPreferencesLoaded();
    // Initial snapshot loading is deliberately synchronous. The best-effort
    // migration owns all of its async errors so this fire-and-forget boundary
    // can never surface an unhandled Future during app startup.
    unawaited(
      designSystemPreference.normalizeHiddenValue(notifyOnReload: true),
    );
    final String? layoutInstallDefault = _settleShellLayoutInstallDefault();
    if (layoutInstallDefault != null) {
      // 与 design_system 迁移同一边界：载入是同步的，落盘自带错误处理。
      unawaited(_persistShellLayoutInstallDefault(layoutInstallDefault));
    }
  }

  /// 整表重读一次（直接改过 `preferences` 行之后用），再跑载入期的归一并重建主题。
  Future<void> refreshFromDb() async {
    _ensureWritable('refreshFromDb');
    await _core.load();
    await _afterPreferencesReloaded();
  }

  Future<void> _afterPreferencesReloaded() async {
    _onAppIconPreferencesLoaded();
    _onPageBackdropPreferencesLoaded();
    await designSystemPreference.normalizeHiddenValue(notifyOnReload: false);
    final String? layoutInstallDefault = _settleShellLayoutInstallDefault();
    if (layoutInstallDefault != null) {
      await _persistShellLayoutInstallDefault(layoutInstallDefault);
    }
    notifyListeners();
  }

  /// G1 新旧 UI 选择：本安装的库页布局出厂值还没判定过时，按偏好里的老用户信号
  /// 判一次（[ShellLayoutInstallDefault.settle]），先写进内存缓存，返回要落盘的
  /// 编码值；已判定过返回 null（幂等）。
  ///
  /// 老用户信号与 `PreferencesRepository.settleSrsMiningTargetInstallDefault` 同一
  /// 判据：首页首帧写的 `first_time_setup` / 新手引导写的 `onboarding_completed`
  /// 已落过盘。本方法在 `AppModel.initialise()` 载入主题偏好时跑，先于首页首帧，
  /// 全新安装此时两者都不存在。
  String? _settleShellLayoutInstallDefault() {
    if (ShellLayoutInstallDefault.fromPref(_shellLayoutInstallDefaultRaw) !=
        null) {
      return null;
    }
    final bool existingInstall =
        _core.baseRawOf('first_time_setup') != null ||
        _core.baseRawOf('onboarding_completed') != null;
    final String layoutRaw = _prefOf<String>('shell_content_layout', '');
    final ShellLayoutInstallDefault settled = ShellLayoutInstallDefault.settle(
      existingInstall: existingInstall,
      layoutChosen: layoutRaw.isNotEmpty,
    );
    return PrefCodec.encode(settled.prefValue);
  }

  /// 把判定写进全局偏好：乐观写，调用返回前（同步段）生效值就是它。
  Future<void> _persistShellLayoutInstallDefault(String encoded) async {
    try {
      await _core.setBaseRaw(ShellLayoutInstallDefault.prefKey, encoded);
    } catch (error, stackTrace) {
      // 没落盘：生效值退回「未判定」，下次读 / 下次启动按当时的偏好重判（老用户信号到那时
      // 已在，新安装会被判成升级——所以记进错误日志）。
      ErrorLogService.instance.log(
        'ThemeNotifier.persistShellLayoutInstallDefault',
        error,
        stackTrace,
      );
    }
  }

  // Pure read. Theme getters (theme/darkTheme/themeMode) run inside
  // MaterialApp.build(); previously an absent key triggered a fire-and-forget
  // DB write (_set) from the getter, a side effect on every first build
  // (HBK-AUDIT-022). Defaults are returned without persisting; writes happen
  // only at explicit setter or load/refresh migration boundaries, never here.
  Object? _get(String key, {Object? defaultValue}) {
    final String? raw = _raw(key);
    if (raw == null) return defaultValue;
    return PrefCodec.decode<Object?>(raw, defaultValue);
  }

  /// [key] 按 [T] 读（见 `PrefCodec.typed`：形状不符给 [defaultValue]）。
  T _prefOf<T extends Object>(String key, T defaultValue) =>
      PrefCodec.typed<T>(_get(key, defaultValue: defaultValue), defaultValue);

  /// 作品会话接管的键由 [PrefsCore] 改道写进作品配置自己的快照（内存同步改），全局偏好
  /// 不动；其余写全局。缓存在调用那一刻就是新值。
  Future<void> _set(String key, dynamic value) {
    _ensureWritable('_set');
    return _core.setRaw(key, PrefCodec.encode(value));
  }

  // ── Theme presets ──────────────────────────────────────────────────

  // 2026-10-06 用户「预设只留 M3E 谷歌经典配色」：Material Theme Builder 的经典
  // 种子（M3 基线紫 + Google 经典色板），一律由种子经 DynamicScheme 生成整套 tonal
  // 方案（M3E 默认 vibrant 变体，中性灰用 neutral），不手写任何槽位。顺序按色相。
  // 「跟随系统取色」（system-theme）、自定义主题、墨水屏开关不在此表，照旧保留。
  static const Map<String, ThemePreset> themePresets = {
    'm3-baseline': (
      seed: Color(0xFF6750A4),
      variant: kFushiDefaultSchemeVariant,
    ),
    'm3-indigo': (seed: Color(0xFF3F51B5), variant: kFushiDefaultSchemeVariant),
    'm3-blue': (seed: Color(0xFF0B57D0), variant: kFushiDefaultSchemeVariant),
    'm3-teal': (seed: Color(0xFF00796B), variant: kFushiDefaultSchemeVariant),
    'm3-green': (seed: Color(0xFF146C2E), variant: kFushiDefaultSchemeVariant),
    'm3-yellow': (seed: Color(0xFFFBBC04), variant: kFushiDefaultSchemeVariant),
    'm3-orange': (seed: Color(0xFFFF6D00), variant: kFushiDefaultSchemeVariant),
    'm3-red': (seed: Color(0xFFB3261E), variant: kFushiDefaultSchemeVariant),
    'm3-pink': (seed: Color(0xFFE91E63), variant: kFushiDefaultSchemeVariant),
    'm3-neutral': (
      seed: Color(0xFF5F6368),
      variant: DynamicSchemeVariant.neutral,
    ),
  };

  /// 中性灰预设 id（无彩度 / neutral 变体的旧预设映射到它）。
  static const String neutralPresetKey = 'm3-neutral';

  /// 已删除的旧预设（id 冻结在存量偏好 / 备份 / Profile 快照 / 阅读器设置里）。
  /// 读取时经 [legacyPresetReplacement] 映射到最接近的保留预设，**不改写偏好**；
  /// 阅读器的手调纸色（羊皮纸 / 水蓝 / 护眼 / 灰 / 深色 / 纯黑）仍按存量 id 生效
  /// （见 [storedAppThemeKey]），本次不动。
  static const Map<String, LegacyThemePreset> legacyThemePresets = {
    'light-theme': (
      seed: Color(0xFF1F4959),
      neutral: false,
      dark: false,
      pureBlack: false,
    ),
    'ecru-theme': (
      seed: Color(0xFF8B7355),
      neutral: false,
      dark: false,
      pureBlack: false,
    ),
    'water-theme': (
      seed: Color(0xFF3A6EA5),
      neutral: false,
      dark: false,
      pureBlack: false,
    ),
    'eyecare-theme': (
      seed: Color(0xFF5E8C63),
      neutral: false,
      dark: false,
      pureBlack: false,
    ),
    'gray-theme': (
      seed: Color(0xFF5C6B73),
      neutral: true,
      dark: true,
      pureBlack: false,
    ),
    'dark-theme': (
      seed: Color(0xFF1F4959),
      neutral: false,
      dark: true,
      pureBlack: false,
    ),
    'black-theme': (
      seed: Color(0xFF3F51B5),
      neutral: false,
      dark: true,
      pureBlack: true,
    ),
  };

  static final Map<String, String> _legacyReplacementCache = <String, String>{};

  /// 旧预设 [key] 的替代预设：中性 → [neutralPresetKey]；其余按种子 HCT 色相
  /// 环形距离最近的彩色预设。非旧预设 id 返回 null。
  static String? legacyPresetReplacement(String key) {
    final LegacyThemePreset? legacy = legacyThemePresets[key];
    if (legacy == null) return null;
    return _legacyReplacementCache.putIfAbsent(key, () {
      if (legacy.neutral || isAchromaticSeed(legacy.seed)) {
        return neutralPresetKey;
      }
      return nearestPresetForSeed(legacy.seed);
    });
  }

  /// 与 [seed] 色相最近的彩色预设（不含中性灰）。
  static String nearestPresetForSeed(Color seed) {
    final double hue = Hct.fromInt(seed.toARGB32()).hue;
    String best = 'm3-baseline';
    double bestDistance = double.infinity;
    for (final MapEntry<String, ThemePreset> entry in themePresets.entries) {
      if (entry.value.variant == DynamicSchemeVariant.neutral) continue;
      final double h = Hct.fromInt(entry.value.seed.toARGB32()).hue;
      final double d = (hue - h).abs() % 360;
      final double distance = d > 180 ? 360 - d : d;
      if (distance < bestDistance) {
        bestDistance = distance;
        best = entry.key;
      }
    }
    return best;
  }

  /// 预设 [preset] 在 [brightness] 下的 ColorScheme——设置页色卡与生效主题同源。
  static ColorScheme buildPresetColorScheme(
    ThemePreset preset,
    Brightness brightness, {
    bool pureBlack = false,
  }) {
    return buildFushiColorScheme(
      seedColor: preset.seed,
      brightness: brightness,
      variant: preset.variant,
      pureBlack: pureBlack,
    );
  }

  /// 主题名（设置页色卡下的名称）；旧预设 id 显示其替代预设的名字。
  static String themeLabel(String key) {
    switch (legacyPresetReplacement(key) ?? key) {
      case 'system-theme':
        return t.theme_preset_system;
      case 'm3-baseline':
        return t.theme_preset_baseline;
      case 'm3-indigo':
        return t.theme_preset_indigo;
      case 'm3-blue':
        return t.theme_preset_blue;
      case 'm3-teal':
        return t.theme_preset_teal;
      case 'm3-green':
        return t.theme_preset_green;
      case 'm3-yellow':
        return t.theme_preset_yellow;
      case 'm3-orange':
        return t.theme_preset_orange;
      case 'm3-red':
        return t.theme_preset_red;
      case 'm3-pink':
        return t.theme_preset_pink;
      case 'm3-neutral':
        return t.theme_preset_neutral;
      default:
        return key;
    }
  }

  // ── Theme getters ────────────────────────────────────────────────

  /// Prefix marking the active app theme as a custom theme. The stored value is
  /// either bare `'custom-theme'` (= whichever custom theme is currently
  /// selected, backward-compatible with the legacy single-set users) or
  /// `'custom-theme:<id>'` to pin a specific entry (TODO-930).
  static const String customThemeKeyPrefix = 'custom-theme';

  /// True when [key] selects a custom theme in either form.
  static bool isCustomThemeKey(String key) =>
      key == customThemeKeyPrefix || key.startsWith('$customThemeKeyPrefix:');

  /// The custom-theme id embedded in [key] (`custom-theme:<id>`), or null for
  /// the bare `custom-theme` form / non-custom keys.
  static String? customThemeIdFromKey(String key) {
    const String prefix = '$customThemeKeyPrefix:';
    if (key.startsWith(prefix)) return key.substring(prefix.length);
    return null;
  }

  /// 偏好里存的原始主题键（校验过：未知值 → `system-theme`），**可能是已删的
  /// 旧预设 id**。只给阅读器纸色（按存量 id 生效）与只读兜底用；其余一律读
  /// [appThemeKey]。
  String get storedAppThemeKey {
    final String key = _prefOf<String>('app_theme_key', '');
    if (key.isEmpty ||
        (!themePresets.containsKey(key) &&
            !legacyThemePresets.containsKey(key) &&
            !isCustomThemeKey(key) &&
            key != 'system-theme')) {
      return 'system-theme';
    }
    return key;
  }

  /// 生效的主题键：已删的旧预设 id 只读映射到最接近的保留预设
  /// （[legacyPresetReplacement]），偏好原值不改写。
  String get appThemeKey {
    final String key = storedAppThemeKey;
    return legacyPresetReplacement(key) ?? key;
  }

  /// 「跟随系统取色」时系统给的强调色原值，Apple 设计系统直接用它（用户 2026-12-22
  /// 「跟随系统色要真正跟随」），不经 M3 调色板改色。系统不给强调色时（iOS 没有全局
  /// 强调色）取 iOS 默认的系统蓝。选了别的主题、按图标 / 背景图取色、或系统给的是整套
  /// 调色板（Android 壁纸取色）时为 null，强调色从 [ColorScheme] 派生。
  Color? get exactSystemAccent {
    if (appThemeKey != 'system-theme' ||
        _systemPalette != null ||
        _overrideAccentSeed != null) {
      return null;
    }
    return _systemAccentColor ?? kAppleSystemBlue;
  }

  /// 主题色卡里「跟随系统取色」那张的颜色：与实际生效的一致。
  Color get systemThemeSwatchColor =>
      systemPrimaryColor ??
      (designSystemPreference.designSystemInputs.glassDesign
          ? kAppleSystemBlue
          : kFushiDefaultSeed);

  /// 「纯黑深色背景」：深色下页面底为真黑（OLED）。与预设 / 明暗正交的独立开关；
  /// 从没写过时，存量选了旧「纯黑」预设的用户默认开（保持原观感，不改写偏好）。
  bool get pureBlackDark => _prefOf<bool>(
    'pure_black_dark',
    legacyThemePresets[storedAppThemeKey]?.pureBlack ?? false,
  );

  Future<void> setPureBlackDark(bool value) async {
    await _set('pure_black_dark', value);
    notifyListeners();
    _persistSplashColor();
  }

  /// 阅读器浅色纸偏好键（拍板台 vJSj4RsKFt）：空 = 跟随 app 主题。
  static const String readerPaperLightPrefKey = 'reader_paper_light';

  /// 阅读器深色纸偏好键：空 = 跟随 app 主题。
  static const String readerPaperDarkPrefKey = 'reader_paper_dark';

  /// 浅色 app 下可直接选的阅读器纸色（渲染层手调预设 id，冻结名）。
  static const List<String> readerLightPaperKeys = <String>[
    'ecru-theme',
    'water-theme',
    'eyecare-theme',
  ];

  /// 深色 app 下可直接选的阅读器纸色。
  static const List<String> readerDarkPaperKeys = <String>[
    'gray-theme',
    'dark-theme',
    'black-theme',
  ];

  /// 某一明暗下可选的纸色 id。
  static List<String> readerPaperKeysFor({required bool dark}) =>
      dark ? readerDarkPaperKeys : readerLightPaperKeys;

  /// 用户为 [dark] 这一明暗显式选的阅读器纸色；null = 跟随 app 主题。
  ///
  /// 纸色按明暗各存一份：手调纸色只在明暗与 app 一致时生效（`readerPresetFor`
  /// 的不变式——浅纸不能铺在深色 app 上），所以「羊皮纸」只能是浅色时的选择、
  /// 「深灰」只能是深色时的选择，切明暗时自动换到对应那份。值不在该明暗的可选
  /// 集里（手改偏好 / 未来删掉的 id）一律当跟随。
  String? readerPaperFor({required bool dark}) {
    final Object? raw = _get(
      dark ? readerPaperDarkPrefKey : readerPaperLightPrefKey,
      defaultValue: '',
    );
    if (raw is! String) return null;
    return readerPaperKeysFor(dark: dark).contains(raw) ? raw : null;
  }

  /// 设置 [dark] 这一明暗的阅读器纸色；[key] 为 null = 回到跟随 app 主题。
  /// 不在该明暗可选集里的 id 抛 [ArgumentError]。
  Future<void> setReaderPaper({required bool dark, String? key}) async {
    if (key != null && !readerPaperKeysFor(dark: dark).contains(key)) {
      throw ArgumentError.value(key, 'key', 'not a reader paper id');
    }
    await _set(
      dark ? readerPaperDarkPrefKey : readerPaperLightPrefKey,
      key ?? '',
    );
    notifyListeners();
  }

  /// 阅读器纸色用的主题键：当前明暗下用户显式选的纸色优先，否则跟随 app 主题
  /// 偏好原值（可能是已删的旧预设 id，如 ecru-theme——存量用户的阅读器纸色照旧
  /// 生效，2026-10 预设精简时阅读器纸色不动）。
  String get readerThemeKey =>
      readerPaperFor(dark: isDarkMode) ?? storedAppThemeKey;

  /// Resolve the [CustomThemeEntry] the current [appThemeKey] points at, applying
  /// the documented fallback chain when the key is custom:
  /// explicit `custom-theme:<id>` → that id if it exists → otherwise
  /// [selectedCustomThemeId] → otherwise the first entry in the list. Returns
  /// null only when no custom theme is active or the list is empty (the caller
  /// then falls back to the legacy flat getters, keeping migrate-time behavior
  /// identical).
  CustomThemeEntry? get activeCustomThemeEntry {
    final String key = appThemeKey;
    if (!isCustomThemeKey(key)) return null;
    final List<CustomThemeEntry> list = customThemes;
    if (list.isEmpty) return null;
    final String? pinnedId = customThemeIdFromKey(key);
    if (pinnedId != null) {
      final CustomThemeEntry? byId = customThemeById(pinnedId);
      if (byId != null) return byId;
    }
    final String? selId = selectedCustomThemeId;
    if (selId != null) {
      final CustomThemeEntry? sel = customThemeById(selId);
      if (sel != null) return sel;
    }
    return list.first;
  }

  /// E-ink mode (墨水屏模式). A single app-global switch (excluded from the
  /// per-profile snapshot in ProfileKeys — it describes the physical display,
  /// not a reading preference) that overlays the active theme with a pure
  /// black-and-white scheme and disables page-transition animations. The
  /// user's chosen theme key / brightness mode are left untouched, so turning
  /// the switch off restores the previous colors exactly. Default OFF; getPref
  /// returns the default only when the key was never written.
  bool get einkMode => _prefOf<bool>('eink_mode', false);

  Future<void> setEinkMode(bool value) async {
    await _set('eink_mode', value);
    notifyListeners();
  }

  /// 外壳样式（侧栏样式 / 库页布局 / 平滑圆角），随 Profile 走，经
  /// [FushiShellTheme] 扩展随主题下发。
  FushiShellTheme get shellTheme => FushiShellTheme(
    railStyle: shellRailStyle,
    contentLayout: shellContentLayout,
    blockArrangement: _shellBlockArrangementPref,
    smoothCorners: shellSmoothCorners,
    pageTitle: pageTitleStyle,
  );

  ShellRailStyle get shellRailStyle =>
      ShellRailStyle.fromPref(_prefOf<String>('shell_rail_style', ''));

  Future<void> setShellRailStyle(ShellRailStyle value) async {
    await _set('shell_rail_style', value.prefValue);
    notifyListeners();
  }

  String? get _shellLayoutInstallDefaultRaw {
    final String? raw = _core.baseRawOf(ShellLayoutInstallDefault.prefKey);
    if (raw == null) return null;
    return PrefCodec.decode(raw, '');
  }

  /// 本安装的库页布局出厂判定；还没判定过（只读视图拿不到 live 的值时）按新安装算。
  ShellLayoutInstallDefault get shellLayoutInstallDefault =>
      ShellLayoutInstallDefault.fromPref(_shellLayoutInstallDefaultRaw) ??
      ShellLayoutInstallDefault.fresh;

  ShellContentLayout get shellContentLayout => ShellContentLayout.fromPref(
    _prefOf<String>('shell_content_layout', ''),
    fallback: designSystemPreference.shellContentLayoutDefault(
      shellLayoutInstallDefault,
    ),
  );

  /// 显式选库页布局（设置页 / 新手引导 / 选择框）。选过就等于回答了「选一种库页
  /// 布局」，待弹的选择框一并记成已处理——否则墨水屏期间留着的待处理状态会在
  /// 用户已经在设置里选过之后再弹一次。
  Future<void> setShellContentLayout(ShellContentLayout value) async {
    await _set('shell_content_layout', value.prefValue);
    await _markShellLayoutChoiceHandled();
    notifyListeners();
  }

  /// 首页是否还要弹「选一种库页布局」（升级上来、从没选过布局的老用户，弹一次）。
  bool get shellLayoutChoicePending =>
      !_readOnlyView && shellLayoutInstallDefault.choicePending;

  /// 处理「选一种库页布局」：[chosen] 非 null = 点了「用这个」，写入所选布局；
  /// null = 「稍后再说」，布局保持出厂值（封面网格）。两种都把弹窗记成已处理，
  /// 之后不再弹。
  Future<void> resolveShellLayoutChoice(ShellContentLayout? chosen) async {
    _ensureWritable('resolveShellLayoutChoice');
    if (chosen != null) {
      await setShellContentLayout(chosen);
      return;
    }
    await _markShellLayoutChoiceHandled();
    notifyListeners();
  }

  /// 待弹的选择框记成已处理（出厂值仍是封面网格）；不在待处理状态时什么都不做。
  Future<void> _markShellLayoutChoiceHandled() async {
    if (!shellLayoutInstallDefault.choicePending) return;
    final String encoded = PrefCodec.encode(
      ShellLayoutInstallDefault.upgrade.prefValue,
    );
    await _core.setBaseRaw(ShellLayoutInstallDefault.prefKey, encoded);
  }

  /// 落库的色块摆放；没选过为 null（跟着布局走）。
  ShellBlockArrangement? get _shellBlockArrangementPref {
    final String value = _prefOf<String>('shell_block_arrangement', '');
    for (final ShellBlockArrangement arrangement
        in ShellBlockArrangement.values) {
      if (arrangement.prefValue == value) return arrangement;
    }
    return null;
  }

  /// 生效的色块摆放：没选过时一律规整（[ShellBlockArrangement.defaultFor]）。
  ShellBlockArrangement get shellBlockArrangement =>
      _shellBlockArrangementPref ??
      ShellBlockArrangement.defaultFor(shellContentLayout);

  Future<void> setShellBlockArrangement(ShellBlockArrangement value) async {
    await _set('shell_block_arrangement', value.prefValue);
    notifyListeners();
  }

  /// 恢复默认：清掉落库的摆放（写空串，[_shellBlockArrangementPref] 读回 null），
  /// 回到「跟着布局走」，而不是把此刻布局下的默认值钉死。
  Future<void> resetShellBlockArrangement() async {
    await _set('shell_block_arrangement', '');
    notifyListeners();
  }

  bool get shellSmoothCorners => _prefOf<bool>('shell_smooth_corners', true);

  Future<void> setShellSmoothCorners(bool value) async {
    await _set('shell_smooth_corners', value);
    notifyListeners();
  }

  // ── 页面大标题样式（拍板台 DN2p82rNPg）──────────────────────────────

  /// 页面大标题三项的偏好键（登记在 [kPageTitlePrefKeyDefs]，随 Profile 走）。
  static const String pageTitleFontScalePrefKey = kPageTitleFontScalePrefKey;
  static const String pageTitleWeightPrefKey = kPageTitleWeightPrefKey;
  static const String pageTitleColorPrefKey = kPageTitleColorPrefKey;

  /// 三项合成的页面大标题样式，经 [FushiShellTheme.pageTitle] 随主题下发。
  FushiPageTitleStyle get pageTitleStyle => FushiPageTitleStyle(
    fontScale: pageTitleFontScale,
    weight: pageTitleWeight,
    color: pageTitleColor,
  );

  double get pageTitleFontScale => FushiPageTitleStyle.normalizeFontScale(
    _prefOf<double>(
      pageTitleFontScalePrefKey,
      FushiPageTitleStyle.defaultFontScale,
    ),
  );

  Future<void> setPageTitleFontScale(double value) async {
    await _set(
      pageTitleFontScalePrefKey,
      FushiPageTitleStyle.normalizeFontScale(value),
    );
    notifyListeners();
  }

  /// 选过的粗细；null = 没选过（各处用自己的出厂字重）。
  PageTitleWeight? get pageTitleWeight =>
      PageTitleWeight.fromPref(_prefOf<String>(pageTitleWeightPrefKey, ''));

  /// 偏好里是否存了显式粗细（设置页「恢复默认」据此删值回到跟出厂走）。
  bool get hasStoredPageTitleWeight => pageTitleWeight != null;

  Future<void> setPageTitleWeight(PageTitleWeight? value) async {
    await _set(pageTitleWeightPrefKey, value?.prefValue ?? '');
    notifyListeners();
  }

  PageTitleColor get pageTitleColor => PageTitleColor.fromPref(
    _prefOf<String>(
      pageTitleColorPrefKey,
      PageTitleColor.defaultColor.prefValue,
    ),
  );

  Future<void> setPageTitleColor(PageTitleColor value) async {
    await _set(pageTitleColorPrefKey, value.prefValue);
    notifyListeners();
  }

  String get brightnessMode {
    final String mode = _prefOf<String>('brightness_mode', '');
    if (mode.isNotEmpty) return mode;
    final String key = appThemeKey;
    if (key == 'system-theme') return 'system';
    if (isCustomThemeKey(key)) return customThemeDark ? 'dark' : 'light';
    // 只读兜底：老用户选旧预设时当年会顺带写 brightness_mode；万一没写过，按旧
    // 预设的明暗语义读出，不改写。新预设不带明暗 → 跟随系统。
    final LegacyThemePreset? legacy = legacyThemePresets[storedAppThemeKey];
    if (legacy != null) return legacy.dark ? 'dark' : 'light';
    return 'system';
  }

  static String normalizeAppUiScaleMode(String value) {
    return value == appUiScaleModeCustom
        ? appUiScaleModeCustom
        : appUiScaleModeAuto;
  }

  // TODO-374: 界面大小不再有「自动/自定义」模式开关，只有一个用户可拖的具体百分比
  // （持久值 `app_ui_scale`）。
  //
  // 「是否已经把合适值落盘」的判据是 [_isAppUiScaleSeeded]：只要存在一个非旧 auto
  // 模式下的 `app_ui_scale` 持久值，就认定用户面对的是一个具体可调数值，永不再自动
  // 改写它。首启（或旧 auto 用户首次进入）则由 [resolveAppUiScaleForViewport] 用当时
  // 视口算出的合适值落盘成 `app_ui_scale`，等价于他们原本看到的 auto 效果，不突变。
  //
  // 向后兼容（Never break userspace）：
  // - 旧 custom 用户（`app_ui_scale_mode='custom'` 或 legacy 只存过 `app_ui_scale`）：
  //   持久值就是他们手动选的值，保持不变、不重新种子。
  // - 旧 auto 用户（`app_ui_scale_mode='auto'`）：当时 auto 忽略任何 `app_ui_scale`
  //   旧值、按视口实时算；首次进入按当时屏幕算出合适值落盘成具体数值，覆盖那个被
  //   忽略的陈旧值（这才等价于他们原本看到的 auto 效果）。
  bool get _isAppUiScaleSeeded {
    if (_core.baseRawOf('app_ui_scale') == null) return false;
    // 旧 auto 用户的 app_ui_scale 是被忽略的陈旧值，视为「未种子」，首次进入重算落盘。
    final Object? mode = _get('app_ui_scale_mode');
    if (mode is String && normalizeAppUiScaleMode(mode) == appUiScaleModeAuto) {
      return false;
    }
    return true;
  }

  /// 当前持久化的界面大小（首启种子完成后此即唯一权威值）。
  double get customAppUiScale {
    return FushiAppUiScale.normalize(
      _prefOf<num>('app_ui_scale', FushiAppUiScale.defaultScale).toDouble(),
    );
  }

  /// 最近一次按视口算出的「合适」自动值，仅用作首启种子与种子前的临时显示，不再是
  /// 用户可见的独立模式。
  double get autoAppUiScale => _autoAppUiScale;

  /// 当前视口下界面大小的上限。持久值不会因此被改写（换到大屏 / 横屏后原值照常
  /// 生效），只是「生效值」被它封顶，任何持久值都不会把界面缩到够不着设置入口。
  double get appUiScaleCap => _appUiScaleCap;

  /// 生效中的界面大小 = 持久值 ∩ 视口上限。所有消费方（整树缩放、弹窗尺寸、设置页
  /// 读数）都读它，口径唯一。
  double get appUiScale {
    final double base = _isAppUiScaleSeeded
        // 种子前（首启 / 旧 auto 用户尚未拿到视口）：先按已算出的自动值显示，
        // resolveAppUiScaleForViewport 拿到真实视口后会把它落盘成具体数值。
        ? customAppUiScale
        : autoAppUiScale;
    return math.min(base, _appUiScaleCap);
  }

  /// 在拥有真实视口的渲染层调用：算出当时屏幕的「合适」缩放；若界面大小尚未种子
  /// （首启或旧 auto 用户），把该合适值落盘成具体可调的 `app_ui_scale`，此后界面大小
  /// 永远是一个用户可拖的数值。返回当前应生效的 [appUiScale]。
  double resolveAppUiScaleForViewport({
    required Size viewport,
    required TargetPlatform platform,
  }) {
    _autoAppUiScale = FushiAppUiScale.automaticScaleForViewport(
      viewport: viewport,
      platform: platform,
    );
    _appUiScaleCap = FushiAppUiScale.maxScaleForViewport(viewport);
    if (!_isAppUiScaleSeeded) {
      // 首启种子：把当时屏幕算出的合适值落盘成具体百分比并清掉旧模式键，转为纯具体值。
      // 写入同步进偏好缓存（见 _seedAppUiScale），使本帧 appUiScale 立刻返回种子值。
      unawaited(_seedAppUiScale(_autoAppUiScale));
      return _autoAppUiScale;
    }
    return appUiScale;
  }

  Future<void> _seedAppUiScale(double value) async {
    _ensureWritable('_seedAppUiScale');
    final double normalized = FushiAppUiScale.normalize(value);
    // 两笔写在调用那一刻就进了偏好缓存，同帧 _isAppUiScaleSeeded / appUiScale 反映已种子
    // （落盘是 async，不先进缓存本帧 / 下一帧会重复种子）。清掉旧 auto 模式键，避免下次
    // 启动又被判为未种子（旧 auto 用户路径）。
    final Future<void> seeded = _core.setBaseRaw(
      'app_ui_scale',
      PrefCodec.encode(normalized),
    );
    final Future<void> cleared = _core.removeBase('app_ui_scale_mode');
    await seeded;
    await cleared;
    notifyListeners();
  }

  Future<void> setAppUiScale(double value) async {
    await _set('app_ui_scale', FushiAppUiScale.normalize(value));
    // 用户显式拖动即落具体值；清掉任何残留旧模式键，确保此后判为已种子。
    await _core.removeBase('app_ui_scale_mode');
    notifyListeners();
  }

  bool get isDarkMode {
    switch (brightnessMode) {
      case 'light':
        return false;
      case 'dark':
        return true;
      default:
        return WidgetsBinding.instance.platformDispatcher.platformBrightness ==
            Brightness.dark;
    }
  }

  ThemeMode get themeMode {
    switch (brightnessMode) {
      case 'light':
        return ThemeMode.light;
      case 'dark':
        return ThemeMode.dark;
      default:
        return ThemeMode.system;
    }
  }

  Color get _seedColor {
    if (isCustomThemeKey(appThemeKey)) {
      final CustomThemeEntry? entry = activeCustomThemeEntry;
      if (entry != null) {
        return _followedSystemAccent(entry) ?? Color(entry.seed);
      }
      // No list entry yet (pre-migration race): fall back to the legacy flat
      // pref so behavior is identical to before TODO-930.
      return customThemeSeed;
    }
    return themePresets[appThemeKey]?.seed ?? kFushiDefaultSeed;
  }

  // The M3 scheme variant for the active preset. Presets differ here so the
  // three dark presets (gray/dark/black) stay visually distinct (TODO-100);
  // custom / system fall back to the M3E default variant (their own seed/role
  // overrides / OS palette already differentiate them).
  DynamicSchemeVariant get _variant {
    return themePresets[appThemeKey]?.variant ?? kFushiDefaultSchemeVariant;
  }

  /// 当前主题**实际生成方案所用**的种子色（浏览器扩展「跟随 Fushi」按同一种子派生另一明暗用）。
  ///
  /// HBK-AUDIT-030：系统取色（system-theme）与 [buildSystemThemeColorScheme] 同口径——桌面用
  /// 系统强调色、取不到才用兜底种子；Android 壁纸调色板（[_systemPalette]）不是由单个种子生成的，
  /// 返回 null（扩展收不到种子就不按种子派生）。以前这里恒为 [_seedColor]，系统取色下落成
  /// 默认种子，扩展派生的另一明暗与 app 实际配色对不上。
  Color? get activeSeedColor {
    final Color? overrideSeed = _overrideAccentSeed;
    if (overrideSeed != null) return overrideSeed;
    if (appThemeKey == 'system-theme') {
      if (_systemPalette != null) return null;
      return _systemAccentColor ?? _seedColor;
    }
    return _seedColor;
  }

  /// 当前主题的 M3 方案变体（同上）。系统取色与 [buildSystemThemeColorScheme] 同口径：
  /// 无彩度强调色用 tonalSpot，其余用默认变体。
  DynamicSchemeVariant get activeSchemeVariant {
    if (_overrideAccentSeed != null) return kFushiDefaultSchemeVariant;
    if (appThemeKey == 'system-theme') {
      final Color? seed = activeSeedColor;
      return seed != null && isAchromaticSeed(seed)
          ? DynamicSchemeVariant.tonalSpot
          : kFushiDefaultSchemeVariant;
    }
    return _variant;
  }

  ThemeData get theme => _buildThemeData(Brightness.light);
  ThemeData get darkTheme => _buildThemeData(Brightness.dark);

  ColorScheme buildColorScheme(Brightness brightness) {
    // E-ink overlays every theme path (system / preset / custom) with pure
    // black-and-white; the stored theme key is untouched so switching the
    // toggle off restores the previous colors without any migration.
    if (einkMode) {
      return buildEinkColorScheme(brightness);
    }
    // 「背景图取色」/「主题色跟随图标」：取出的种子覆盖当前主题（不改写主题
    // 偏好，关掉开关 / 换掉图片即回到原主题）。背景图取色优先。
    final Color? iconSeed = _overrideAccentSeed;
    if (iconSeed != null) {
      return buildFushiColorScheme(
        seedColor: iconSeed,
        brightness: brightness,
        pureBlack: pureBlackDark,
      );
    }
    if (appThemeKey == 'system-theme') {
      // 系统取色的中性阶梯有两个来源（Android 壁纸调色板 / 桌面 accent seed），
      // 间距各不相同；同预设与自定义主题一样收口到统一阶梯。
      final ColorScheme system = buildSystemThemeColorScheme(
        brightness: brightness,
        palette: _systemPalette,
        accent: _systemAccentColor,
        fallbackSeed: _seedColor,
      );
      return pureBlackDark
          ? applyFushiPureBlackSurfaceLadder(system)
          : applyFushiSurfaceLadder(system);
    }
    final CustomThemeEntry? custom = activeCustomThemeEntry;
    if (custom != null) return buildCustomThemeColorScheme(custom, brightness);
    return buildFushiColorScheme(
      seedColor: _seedColor,
      brightness: brightness,
      variant: _variant,
      primary: activeCustomThemePrimaryColor,
      secondary: _activeCustomRole(
        (CustomThemeEntry e) => e.secondaryColor,
        () => customThemeSecondaryColor,
      ),
      tertiary: _activeCustomRole(
        (CustomThemeEntry e) => e.tertiaryColor,
        () => customThemeTertiaryColor,
      ),
      primaryContainer: _activeCustomRole(
        (CustomThemeEntry e) => e.containerColor,
        () => customThemeContainerColor,
      ),
      surface: activeCustomThemeSurfaceColor,
      neutralDerived: activeCustomThemeNeutralDerived,
      pureBlack: pureBlackDark,
    );
  }

  /// 自定义条目在当前系统取色 / 纯黑 / 墨水屏设置下的配色。
  /// 活跃主题、设置色卡与编辑草稿共用此入口，不要求条目已经保存或选中。
  ColorScheme buildCustomThemeColorScheme(
    CustomThemeEntry entry,
    Brightness brightness,
  ) => buildCustomThemeEntryColorScheme(
    entry,
    brightness,
    einkMode: einkMode,
    pureBlack: pureBlackDark,
    systemPrimaryColor: systemPrimaryColor,
  );

  /// 当前生效自定义主题是否要求派生色中性灰。
  bool get activeCustomThemeNeutralDerived {
    if (!isCustomThemeKey(appThemeKey)) return false;
    return activeCustomThemeEntry?.neutralDerived ?? false;
  }

  /// [entry] 开了「跟随系统取色」且系统真有色时返回系统色，否则 null。
  Color? _followedSystemAccent(CustomThemeEntry entry) {
    if (!entry.followSystemAccent) return null;
    return systemPrimaryColor;
  }

  /// BUG-2187：「当前生效的自定义主题」里某个角色色的**唯一**解析链——
  /// 非自定义 key → null；自定义 key 且能解析到条目 → 条目字段（null = 跟随主题）；
  /// 自定义 key 但列表还没条目（迁移前竞态）→ 旧扁平偏好。
  ///
  /// 以前只有 [buildColorScheme] 走这条链，阅读器 chrome 直接读
  /// `customThemeFontColor` 等旧扁平 getter 并用 `== 'custom-theme'` 严格比较 key：
  /// TODO-930 之后编辑页写的是 `custom-theme:<id>`、且再也没人写扁平偏好，于是
  /// 正文/背景/选区/链接四色在阅读器里永远不生效。现在所有消费者都走这一个函数。
  Color? _activeCustomRole(
    int? Function(CustomThemeEntry entry) pick,
    Color? Function() legacy,
  ) {
    if (!isCustomThemeKey(appThemeKey)) return null;
    final CustomThemeEntry? entry = activeCustomThemeEntry;
    if (entry != null) {
      final int? value = pick(entry);
      return value == null ? null : Color(value);
    }
    return legacy();
  }

  /// 当前生效自定义主题钉死的主色（null = 由 seed 派生，即「按明暗自动调整色调」）。
  /// 跟随系统取色时，钉死的值换成系统色；是否钉死仍由 `primaryColor != null` 决定。
  Color? get activeCustomThemePrimaryColor {
    final Color? pinned = _activeCustomRole(
      (CustomThemeEntry e) => e.primaryColor,
      () => customThemePrimaryColor,
    );
    if (pinned == null) return null;
    final CustomThemeEntry? entry = activeCustomThemeEntry;
    if (entry == null) return pinned;
    return _followedSystemAccent(entry) ?? pinned;
  }

  /// 当前生效自定义主题钉死的界面底色（null = 由 seed 派生）。
  Color? get activeCustomThemeSurfaceColor =>
      _activeCustomRole((CustomThemeEntry e) => e.surfaceColor, () => null);

  /// 当前生效自定义主题的阅读器正文字色（null = 跟随主题）。
  Color? get activeCustomThemeFontColor => _activeCustomRole(
    (CustomThemeEntry e) => e.fontColor,
    () => customThemeFontColor,
  );

  /// 当前生效自定义主题的阅读器页面背景色（null = 跟随主题）。
  Color? get activeCustomThemeBackgroundColor => _activeCustomRole(
    (CustomThemeEntry e) => e.bgColor,
    () => customThemeBackgroundColor,
  );

  /// 当前生效自定义主题的查词选区高亮色（null = 跟随主题）。
  Color? get activeCustomThemeSelectionColor => _activeCustomRole(
    (CustomThemeEntry e) => e.selectionColor,
    () => customThemeSelectionColor,
  );

  /// 当前生效自定义主题的查词高亮文字色（null = 跟随正文字色）。新角色，没有旧扁平
  /// 偏好可兜底。
  Color? get activeCustomThemeSelectionTextColor => _activeCustomRole(
    (CustomThemeEntry e) => e.selectionTextColor,
    () => null,
  );

  /// 当前生效自定义主题的书内链接色（null = 跟随主题）。
  Color? get activeCustomThemeLinkColor => _activeCustomRole(
    (CustomThemeEntry e) => e.linkColor,
    () => customThemeLinkColor,
  );

  /// 明 / 暗各一槽的 [ThemeData] 记忆：输入不变就返回同一个实例。
  ///
  /// 根 build 在每次 AppModel 通知时都读 [theme] / [darkTheme]；工厂里的
  /// `WidgetStateProperty.resolveWith` 闭包每次都是新对象，ThemeData 永远判不等，
  /// MaterialApp 便对任何偏好写入都播一遍 280ms 主题过渡（每帧 lerp + 全树重建，
  /// 设置页开关等处掉帧，BUG-3353）。工厂是参数的纯函数，按参数判等即可安全复用。
  final Map<Brightness, (FushiThemeDataInputs, ThemeData)> _themeDataCache =
      <Brightness, (FushiThemeDataInputs, ThemeData)>{};

  ThemeData _buildThemeData(Brightness brightness) {
    final FushiThemeDataInputs inputs = _themeDataInputsFor(
      buildColorScheme(brightness),
    );
    final (FushiThemeDataInputs, ThemeData)? cached =
        _themeDataCache[brightness];
    if (cached != null && cached.$1 == inputs) return cached.$2;
    final ThemeData built = inputs.build();
    _themeDataCache[brightness] = (inputs, built);
    return built;
  }

  /// 用当前主题的字体 / 墨水屏 / 设计系统，把任意 [scheme] 装成完整 ThemeData
  /// （[theme] / [darkTheme] 的唯一实现；工厂本体是 [buildFushiThemeData]）。
  ThemeData buildThemeDataFor(ColorScheme scheme) =>
      _themeDataInputsFor(scheme).build();

  FushiThemeDataInputs _themeDataInputsFor(ColorScheme scheme) =>
      designSystemPreference.themeDataInputs(
        scheme: scheme,
        textTheme: _textThemeBuilder(),
        eink: einkMode,
        shell: shellTheme,
        appleAccent: exactSystemAccent,
      );

  // ── Custom theme prefs ─────────────────────────────────────────────

  Color get customThemeSeed {
    final int v = _prefOf<int>('custom_theme_seed', kCustomThemeDefaultSeed);
    return Color(v);
  }

  Future<void> setCustomThemeSeed(Color color) async {
    await _set('custom_theme_seed', color.toARGB32());
  }

  bool get customThemeDark => _prefOf<bool>('custom_theme_dark', false);

  Future<void> setCustomThemeDark(bool dark) async {
    await _set('custom_theme_dark', dark);
  }

  Color? get customThemeFontColor => _colorPref('custom_theme_font_color');
  Future<void> setCustomThemeFontColor(Color? c) =>
      _setColorPref('custom_theme_font_color', c);

  Color? get customThemeBackgroundColor => _colorPref('custom_theme_bg_color');
  Future<void> setCustomThemeBackgroundColor(Color? c) =>
      _setColorPref('custom_theme_bg_color', c);

  Color? get customThemeSelectionColor =>
      _colorPref('custom_theme_selection_color');
  Future<void> setCustomThemeSelectionColor(Color? c) =>
      _setColorPref('custom_theme_selection_color', c);

  Color? get customThemePrimaryColor =>
      _colorPref('custom_theme_primary_color');
  Future<void> setCustomThemePrimaryColor(Color? c) =>
      _setColorPref('custom_theme_primary_color', c);

  Color? get customThemeSecondaryColor =>
      _colorPref('custom_theme_secondary_color');
  Future<void> setCustomThemeSecondaryColor(Color? c) =>
      _setColorPref('custom_theme_secondary_color', c);

  Color? get customThemeTertiaryColor =>
      _colorPref('custom_theme_tertiary_color');
  Future<void> setCustomThemeTertiaryColor(Color? c) =>
      _setColorPref('custom_theme_tertiary_color', c);

  Color? get customThemeContainerColor =>
      _colorPref('custom_theme_container_color');
  Future<void> setCustomThemeContainerColor(Color? c) =>
      _setColorPref('custom_theme_container_color', c);

  // 历史键 'custom_theme_sasayaki_color'（Drift preferences 表）已由 v71
  // Drift 迁移搬到本键。
  Color? get customThemeSentenceAudioHighlightColor =>
      _colorPref('custom_theme_sentence_audio_color');
  Future<void> setCustomThemeSentenceAudioHighlightColor(Color? c) =>
      _setColorPref('custom_theme_sentence_audio_color', c);

  Color? get customThemeLinkColor => _colorPref('custom_theme_link_color');
  Future<void> setCustomThemeLinkColor(Color? c) =>
      _setColorPref('custom_theme_link_color', c);

  /// TODO-977: 音频高亮（原 sasayaki 跟随高亮）颜色，**全局、与阅读器主题解耦**。
  ///
  /// 旧设计把该色绑死在 custom-theme 主题条目里（`customThemeSasayakiColor`），
  /// 非自定义主题时阅读器音频高亮恒用主题 primary（reader_fushi_page.dart:300），
  /// 用户无处改色——「一直用主色」。本偏好是单值全局色，置非空时由
  /// `resolveReaderThemeColors` 覆盖所有主题分支的 sasayaki 角色色；为 null 时
  /// 沿用旧的随主题取色行为（向后兼容，老用户不受影响）。
  static const String audioHighlightColorPrefKey = 'audio_highlight_color';
  Color? get audioHighlightColor => _colorPref(audioHighlightColorPrefKey);
  Future<void> setAudioHighlightColor(Color? c) =>
      _setColorPref(audioHighlightColorPrefKey, c);

  Color? _colorPref(String key) {
    final int v = _prefOf<int>(key, 0);
    if (v == 0) return null;
    return Color(v);
  }

  Future<void> _setColorPref(String key, Color? color) async {
    await _set(key, color?.toARGB32() ?? 0);
  }

  // ── Multi custom theme list (TODO-930) ────────────────────────────
  //
  // Storage: the new `custom_themes` pref holds a List<String>, each element a
  // JSON-encoded [CustomThemeEntry]; `selected_custom_theme_id` holds the
  // currently-selected entry id. Both are per-Profile (NOT in
  // 偏好键登记表 kFushiPrefRegistry) so the existing snapshot/apply/prune machinery
  // carries them, exactly like the legacy flat custom_theme_* keys.
  //
  // The legacy flat 11-key custom theme is migrated into a single list entry on
  // first read (idempotent). The flat keys are kept as read-only fallback and
  // never written again (same approach as TODO-928 stopping custom_theme_dark).
  static const String customThemesPrefKey = 'custom_themes';
  static const String selectedCustomThemeIdPrefKey = 'selected_custom_theme_id';

  bool _legacyCustomThemeMigrated = false;

  List<String> _rawCustomThemes() {
    return _prefOf<List<String>>(customThemesPrefKey, const <String>[]);
  }

  List<CustomThemeEntry> _decodeCustomThemes(List<String> raw) {
    final List<CustomThemeEntry> out = <CustomThemeEntry>[];
    for (final String s in raw) {
      try {
        final dynamic decoded = jsonDecode(s);
        if (decoded is Map<String, dynamic>) {
          out.add(CustomThemeEntry.fromJson(decoded));
        } else if (decoded is Map) {
          out.add(
            CustomThemeEntry.fromJson(
              decoded.map((k, v) => MapEntry(k.toString(), v)),
            ),
          );
        }
      } catch (_) {
        // Skip a malformed row rather than aborting the whole read.
      }
    }
    return out;
  }

  /// All custom themes. First read performs the idempotent legacy migration so
  /// pre-TODO-930 users transparently get a one-entry list pointing at their old
  /// flat custom theme.
  List<CustomThemeEntry> get customThemes {
    _ensureLegacyCustomThemeMigrated();
    return _decodeCustomThemes(_rawCustomThemes());
  }

  CustomThemeEntry? customThemeById(String id) {
    for (final CustomThemeEntry e in customThemes) {
      if (e.id == id) return e;
    }
    return null;
  }

  String? get selectedCustomThemeId {
    _ensureLegacyCustomThemeMigrated();
    final String v = _prefOf<String>(selectedCustomThemeIdPrefKey, '');
    return v.isEmpty ? null : v;
  }

  Future<void> _writeCustomThemes(List<CustomThemeEntry> entries) async {
    await _set(
      customThemesPrefKey,
      entries.map((CustomThemeEntry e) => jsonEncode(e.toJson())).toList(),
    );
  }

  Future<void> _writeSelectedCustomThemeId(String? id) async {
    await _set(selectedCustomThemeIdPrefKey, id ?? '');
  }

  /// Insert a new entry (and select it) or replace an existing one by id.
  Future<void> upsertCustomTheme(CustomThemeEntry entry) async {
    final List<CustomThemeEntry> list = List<CustomThemeEntry>.from(
      customThemes,
    );
    final int idx = list.indexWhere((CustomThemeEntry e) => e.id == entry.id);
    if (idx >= 0) {
      list[idx] = entry;
      await _writeCustomThemes(list);
    } else {
      list.add(entry);
      await _writeCustomThemes(list);
      await _writeSelectedCustomThemeId(entry.id);
    }
    notifyListeners();
  }

  /// Remove the entry with [id]. If it was selected, selection falls back to the
  /// first remaining entry (or clears when the list becomes empty).
  Future<void> deleteCustomTheme(String id) async {
    final List<CustomThemeEntry> list = customThemes
        .where((CustomThemeEntry e) => e.id != id)
        .toList();
    await _writeCustomThemes(list);
    if (selectedCustomThemeId == id) {
      await _writeSelectedCustomThemeId(list.isEmpty ? null : list.first.id);
    }
    notifyListeners();
  }

  /// Make [id] the selected custom theme (no-op for an unknown id).
  Future<void> selectCustomTheme(String id) async {
    if (customThemeById(id) == null) return;
    await _writeSelectedCustomThemeId(id);
    notifyListeners();
  }

  void _ensureLegacyCustomThemeMigrated() {
    if (_legacyCustomThemeMigrated) return;
    _legacyCustomThemeMigrated = true;
    final LegacyCustomThemeMigration result = migrateLegacyCustomTheme(
      existing: _rawCustomThemes(),
      legacySeed: _prefOf<int>('custom_theme_seed', kCustomThemeDefaultSeed),
      legacyFontColor: _prefOf<int>('custom_theme_font_color', 0),
      legacyBgColor: _prefOf<int>('custom_theme_bg_color', 0),
      legacySelectionColor: _prefOf<int>('custom_theme_selection_color', 0),
      legacyPrimaryColor: _prefOf<int>('custom_theme_primary_color', 0),
      legacySecondaryColor: _prefOf<int>('custom_theme_secondary_color', 0),
      legacyTertiaryColor: _prefOf<int>('custom_theme_tertiary_color', 0),
      legacyContainerColor: _prefOf<int>('custom_theme_container_color', 0),
      legacySentenceAudioHighlightColor: _prefOf<int>(
        'custom_theme_sentence_audio_color',
        0,
      ),
      legacyLinkColor: _prefOf<int>('custom_theme_link_color', 0),
      idGenerator: _customThemeIdGenerator,
    );
    if (!result.shouldWrite) return;
    // The write lands in the preference cache synchronously so the very same
    // read returns migrated data; the DB flush is fire-and-forget like other
    // seed paths.
    final List<String> encoded = result.entries
        .map((CustomThemeEntry e) => jsonEncode(e.toJson()))
        .toList();
    final Map<String, String> migrated = <String, String>{
      customThemesPrefKey: PrefCodec.encode(encoded),
      selectedCustomThemeIdPrefKey: PrefCodec.encode(result.selectedId ?? ''),
    };
    // 只读配置视图：迁移结果只留在本视图内存里，绝不写进 live 偏好（那是别的配置的值）。
    if (_readOnlyView) {
      _core.mergeIntoFixed(migrated);
      return;
    }
    // 迁移的输入是作品会话里那份配置的旧扁平键时，结果也写回那份配置（同步进会话内存，
    // 同一次读就拿到迁移后的值），绝不落进 live 偏好——[PrefsCore] 按键改道。
    unawaited(_core.setRawMany(migrated));
  }

  // ── Setters ───────────────────────────────────────────────────────

  /// 切主题只换配色：**不改写 `brightness_mode`、不强制亮 / 暗**（2026-10-06 用户
  /// 「切换主题的时候如果我是深色就要继续保持深色」）。此前选 `system-theme` 会把
  /// 明暗写成 system、选预设会写成该预设自带的 light / dark。
  ///
  /// 只换键、不碰取色覆盖：用户选主题走 [pickAppThemeKey]，这里只给非用户选择的写入。
  Future<void> setAppThemeKey(String key) async {
    await _setAppThemeKeyKeepingEffective(key);
    notifyListeners();
    _persistSplashColor();
  }

  /// HBK-AUDIT-035：换主题键前，把**只靠旧主题键兜底读出**、从没独立存过的明暗
  /// （[brightnessMode] 对旧预设 / `custom_theme_dark` 的回退）与纯黑（[pureBlackDark]
  /// 对旧「纯黑」预设的回退）按换键前的有效值补写成独立偏好，与新主题键同一批落库。
  /// 换掉主题键后那些兜底就读不到了：旧 black-theme 用户改个种子色纯黑消失、旧自定义深色
  /// 用户换预设变成跟随系统。已显式存过的键不动。
  /// [extraWrites]（已编码）与主题键同一批落库（[pickAppThemeKey] 关取色开关用）。
  Future<void> _setAppThemeKeyKeepingEffective(
    String key, {
    Map<String, String> extraWrites = const <String, String>{},
  }) async {
    final Map<String, String> writes = <String, String>{...extraWrites};
    if (_prefOf<String>('brightness_mode', '').isEmpty) {
      writes['brightness_mode'] = PrefCodec.encode(brightnessMode);
    }
    if (_raw('pure_black_dark') == null) {
      writes['pure_black_dark'] = PrefCodec.encode(pureBlackDark);
    }
    writes['app_theme_key'] = PrefCodec.encode(key);
    _ensureWritable('setAppThemeKey');
    // 作品会话接管的主题键整批写进作品配置（同步进会话内存），其余照旧一批落 live。
    final Map<String, String> scoped = <String, String>{
      for (final MapEntry<String, String> e in writes.entries)
        if (_workScoped(e.key)) e.key: e.value,
    };
    writes.removeWhere((String k, String _) => scoped.containsKey(k));
    if (scoped.isNotEmpty) await _core.setRawMany(scoped);
    if (writes.isEmpty) return;
    // live 这一批**提交成功后**才进偏好缓存（直接走连接的写入口，不是乐观写）：换主题键
    // 与它带出来的明暗 / 纯黑必须同时可见，事务失败就什么都不发布。缓存按库里的执行顺序
    // 推进（[PrefsCore.commitBaseWrites]），事务挂起期间用户又改的明暗 / 纯黑是在途的乐观写，
    // 盖在这批之上，落库也排在这批之后。
    await _db.setPrefs(writes);
  }

  Future<void> setBrightnessMode(String mode) async {
    await _set('brightness_mode', mode);
    notifyListeners();
    _persistSplashColor();
  }

  // TODO-928: 自定义主题不再拥有自己的明暗真值。删掉 `brightnessMode` 参数后，
  // applyCustomTheme 只落 seed + 角色色 + `app_theme_key='custom-theme'`，**不再写**
  // `custom_theme_dark`、**不再写** `brightness_mode`。切到自定义主题保留用户当前的
  // 全局明暗（浅色态切自定义=浅色，深色态=深色），明暗变体由
  // buildFushiColorScheme(seed, brightness) 在 light/dark 各自从 seed 派生。
  // 想改明暗用全局的 brightness 选择器，自带/自定义一视同仁。
  //
  // 向后兼容（Never break userspace）：老用户历史一直双写过 `brightness_mode`，故其
  // 全局明暗持久值仍在、不回归；`customThemeDark` getter + brightnessMode 的 custom
  // 回退（:260）保留为纯只读兜底，只是不再产生新值。
  Future<void> applyCustomTheme({
    required Color seed,
    Color? fontColor,
    Color? backgroundColor,
    Color? selectionColor,
    Color? primaryColor,
    Color? secondaryColor,
    Color? tertiaryColor,
    Color? containerColor,
    Color? sentenceAudioHighlightColor,
    Color? linkColor,
  }) async {
    // TODO-930: write the same values into the new list model so the share-code
    // import path keeps working: replace the currently-selected entry, or create
    // one when the list is empty. The legacy flat keys are still written so
    // pre-migration fallback and any code still reading them stays consistent.
    await setCustomThemeSeed(seed);
    await setCustomThemeFontColor(fontColor);
    await setCustomThemeBackgroundColor(backgroundColor);
    await setCustomThemeSelectionColor(selectionColor);
    await setCustomThemePrimaryColor(primaryColor);
    await setCustomThemeSecondaryColor(secondaryColor);
    await setCustomThemeTertiaryColor(tertiaryColor);
    await setCustomThemeContainerColor(containerColor);
    await setCustomThemeSentenceAudioHighlightColor(
      sentenceAudioHighlightColor,
    );
    await setCustomThemeLinkColor(linkColor);

    int? argb(Color? c) => c?.toARGB32();
    final CustomThemeEntry? current = activeCustomThemeEntry;
    final CustomThemeEntry entry = CustomThemeEntry(
      id: current?.id ?? _customThemeIdGenerator(),
      name: current?.name ?? '',
      seed: seed.toARGB32(),
      fontColor: argb(fontColor),
      bgColor: argb(backgroundColor),
      selectionColor: argb(selectionColor),
      primaryColor: argb(primaryColor),
      secondaryColor: argb(secondaryColor),
      tertiaryColor: argb(tertiaryColor),
      containerColor: argb(containerColor),
      sentenceAudioHighlightColor: argb(sentenceAudioHighlightColor),
      linkColor: argb(linkColor),
    );
    await upsertCustomTheme(entry);

    await _setAppThemeKeyKeepingEffective('custom-theme');
    notifyListeners();
    _persistSplashColor();
  }

  // ── Splash ────────────────────────────────────────────────────────

  static const _splashChannel = FushiChannels.splash;

  void _persistSplashColor() {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    final brightness = isDarkMode ? Brightness.dark : Brightness.light;
    final surface = buildColorScheme(brightness).surface;
    _splashChannel
        .invokeMethod('setSplashColor', {
          'color': surface.toARGB32(),
          'isDark': isDarkMode,
        })
        .catchError((Object e) {
          debugPrint('[theme] setSplashColor failed: $e');
        });
  }
}

/// 数据库就绪前（启动加载 / 初始化报错 / 降级拦截 / 数据目录迁移）与弹窗冷启动
/// 占位用的主题：读不到用户偏好，取默认种子色与系统默认字体，但组件主题与字号
/// 阶梯与主 app 同源（字号 / 圆角 / 组件形状一致；用户字体要等偏好加载后才有）。
ThemeData buildFushiFallbackTheme(Brightness brightness) => buildFushiThemeData(
  scheme: buildFushiColorScheme(
    seedColor: kFushiDefaultSeed,
    brightness: brightness,
  ),
  textTheme: FushiTypeScale.buildTextTheme(const TextStyle()),
);
