/// Hook 台词浮窗的配色（工具条主题色、查词命中底色、台词窗三色「跟随主题」）：纯函数，
/// 只依赖主题与偏好里的历史默认值。从 [GalHookTextOverlayController] 所在文件拆出，让
/// 悬浮字幕样式（`floating_lyric_style.dart`）等只要配色的地方不必 import 整个浮窗控制器
/// （它的 import 闭包连到 AppModel，见 `import_cycle_guard_test`）。
library;

import 'package:material_ui/material_ui.dart'
    show Color, ColorScheme, ThemeData;
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/platform/gal_hook_text_overlay_channel.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/fushi_color_roles.dart';

/// Hook 浮窗工具条与台词层的配色（native D2D 绘制，Dart 只下发 ARGB）。
///
/// `buttonTextColor` / `buttonBgColor` / `activeColor` 是台词正文窗自己用的
/// 历史三色（滚动条、非 hook 模式的窗内工具条），叠在游戏画面上，保持深底可读。
/// `toolbar*` 是独立工具条窗（M3E 浮动工具栏）的主题色；`toolbarBgColor` alpha
/// 为 0 时 native 走历史外观。`highlightColor` 是台词查词命中的底色块。
typedef GalHookToolbarPalette = ({
  int buttonTextColor,
  int buttonBgColor,
  int activeColor,
  int toolbarBgColor,
  int toolbarIconColor,
  int toolbarHoverColor,
  int toolbarActiveBgColor,
  int toolbarActiveIconColor,
  int toolbarTooltipBgColor,
  int toolbarTooltipTextColor,
  int highlightColor,
});

/// native 结构体默认的查词命中底色（琥珀 50%），没有主题时原样保留。
const int kGalHookTextLegacyHighlightColor = 0x80FFD54F;

int _argbWithAlpha(Color color, int alpha) =>
    (alpha << 24) | (color.toARGB32() & 0x00FFFFFF);

/// 查词命中底色：跨明暗恒定的 fixed 色阶，按台词填色的明暗取反差最大的一档——
/// 浅色字（默认白字）垫 `onPrimaryFixedVariant`（tone 30），深色字垫
/// `primaryFixed`（tone 90）。描边照旧画在其上，可读性不靠底色单独兜。
int _galHookHighlightColor(ColorScheme scheme, int textColor) {
  final double textLuminance = Color(textColor).computeLuminance();
  final Color fill = textLuminance > 0.4
      ? scheme.onPrimaryFixedVariant
      : scheme.primaryFixed;
  return _argbWithAlpha(fill, 0xC0);
}

/// M3E 重设计：工具条与查词高亮跟随 app 主题，不再写死紫色 / 琥珀。
///
/// - 独立工具条窗 = M3E 浮动工具栏：tonal `surfaceContainer` 全圆角胶囊、图标
///   `onSurfaceVariant`、激活态 `secondaryContainer` 圆底 + `onSecondaryContainer`
///   图标、悬停 = `onSurfaceVariant` 8% 状态层。随主题明暗变化（浅色主题就是浅色
///   工具栏），与主窗口的浮动工具栏同一副长相。
/// - 正文窗的历史三色（滚动条等）仍取跨明暗恒定的 fixed 角色，因为它们画在台词
///   底板 / 游戏画面上。
/// - Apple 设计系统：系统二级分组底 + label 图标、强调色淡底 + 强调色图标。
/// - 墨水屏：纯黑白。
///
/// [theme] 为 null（主窗口导航树尚未建好、或测试里的裸 AppModel）时回落到历史配色。
GalHookToolbarPalette galHookToolbarPalette(
  ThemeData? theme, {
  int textColor = 0xFFFFFFFF,
}) {
  if (theme == null) {
    return (
      buttonTextColor: kGalHookToolbarLegacyButtonTextColor,
      buttonBgColor: kGalHookToolbarLegacyButtonBgColor,
      activeColor: kGalHookToolbarLegacyActiveColor,
      toolbarBgColor: 0,
      toolbarIconColor: 0,
      toolbarHoverColor: 0,
      toolbarActiveBgColor: 0,
      toolbarActiveIconColor: 0,
      toolbarTooltipBgColor: 0,
      toolbarTooltipTextColor: 0,
      highlightColor: kGalHookTextLegacyHighlightColor,
    );
  }
  final bool eink = theme.extension<FushiEinkTheme>()?.einkMode ?? false;
  if (eink) {
    return (
      buttonTextColor: 0xFFFFFFFF,
      buttonBgColor: 0x55FFFFFF,
      activeColor: 0xFFFFFFFF,
      toolbarBgColor: 0xFFFFFFFF,
      toolbarIconColor: 0xFF000000,
      toolbarHoverColor: 0x29000000,
      toolbarActiveBgColor: 0xFF000000,
      toolbarActiveIconColor: 0xFFFFFFFF,
      toolbarTooltipBgColor: 0xFF000000,
      toolbarTooltipTextColor: 0xFFFFFFFF,
      highlightColor: 0x66808080,
    );
  }
  final ColorScheme scheme = theme.colorScheme;
  int argb(Color color) => color.toARGB32();
  final int bodyButtonBg =
      (kGalHookToolbarLegacyButtonBgColor & 0xFF000000) |
      (argb(scheme.secondaryFixedDim) & 0x00FFFFFF);
  final int bodyActive =
      0xFF000000 | (argb(scheme.primaryFixedDim) & 0x00FFFFFF);
  final int highlight = _galHookHighlightColor(scheme, textColor);
  // 槽位悬停提示气泡 = M3 plain tooltip：inverseSurface 底 + onInverseSurface 字。
  final int tooltipBg = _argbWithAlpha(scheme.inverseSurface, 0xFF);
  final int tooltipText = _argbWithAlpha(scheme.onInverseSurface, 0xFF);
  final _GalHookToolbarChrome chrome =
      fushiStyleBySkinTheme<_GalHookToolbarChrome>(
        theme,
        material: () => _GalHookToolbarChrome.material(scheme),
        apple: () => _GalHookToolbarChrome.apple(appleColorsOfTheme(theme)),
      );
  return (
    buttonTextColor: kGalHookToolbarLegacyButtonTextColor,
    buttonBgColor: bodyButtonBg,
    activeColor: bodyActive,
    toolbarBgColor: chrome.background,
    toolbarIconColor: chrome.icon,
    toolbarHoverColor: chrome.hover,
    toolbarActiveBgColor: chrome.activeBackground,
    toolbarActiveIconColor: chrome.activeIcon,
    toolbarTooltipBgColor: tooltipBg,
    toolbarTooltipTextColor: tooltipText,
    highlightColor: highlight,
  );
}

/// 独立工具条窗在两套设计系统下的五个颜色（ARGB）：M3E 浮动工具栏
/// （tonal `surfaceContainer` 胶囊、`onSurfaceVariant` 图标、`secondaryContainer`
/// 激活圆底、8% 悬停层）；Apple 系统二级分组底 + label 图标、强调色淡底 + 强调色
/// 图标。由 [fushiStyleBySkinTheme] 只建其中一套（墨水屏在此之前已单独处理）。
final class _GalHookToolbarChrome implements FushiSkinStyle {
  const _GalHookToolbarChrome({
    required this.background,
    required this.icon,
    required this.hover,
    required this.activeBackground,
    required this.activeIcon,
  });

  _GalHookToolbarChrome.material(ColorScheme scheme)
    : this(
        background: _argbWithAlpha(scheme.surfaceContainer, 0xFF),
        icon: _argbWithAlpha(scheme.onSurfaceVariant, 0xFF),
        hover: _argbWithAlpha(
          scheme.onSurfaceVariant,
          (FushiStateLayer.hover * 255).round(),
        ),
        activeBackground: _argbWithAlpha(scheme.secondaryContainer, 0xFF),
        activeIcon: _argbWithAlpha(scheme.onSecondaryContainer, 0xFF),
      );

  _GalHookToolbarChrome.apple(FushiAppleColors apple)
    : this(
        background: _argbWithAlpha(apple.secondaryGroupedBackground, 0xF2),
        icon: _argbWithAlpha(apple.label, 0xFF),
        hover: apple.fill.toARGB32(),
        activeBackground: _argbWithAlpha(apple.accent, 0x2E),
        activeIcon: _argbWithAlpha(apple.accent, 0xFF),
      );

  final int background;
  final int icon;
  final int hover;
  final int activeBackground;
  final int activeIcon;
}

/// 台词窗三色（字 / 底 / 描边）的取值。
typedef GalHookCaptionColors = ({int text, int background, int outline});

/// 台词窗三色「跟随主题」的判据：偏好**没写过**，或写的正是历史默认值。
///
/// 偏好键与历史默认值都不改（老配置照读）。历史上设置页的「恢复默认」写回的就是
/// 这个默认值，而且存量用户从没改过颜色时偏好表里要么没有这行、要么是它——两种都
/// 按「跟随主题」处理。代价：存量里**刻意**选了与历史默认逐位相同颜色的用户（纯黑
/// 底 / 纯白字 / 0xE0 黑描边）也会被当成跟随；这一位无法从存储里区分。
bool galHookCaptionColorFollowsTheme(int stored, int legacyDefault) =>
    (stored & 0xFFFFFFFF) == (legacyDefault & 0xFFFFFFFF);

/// 「跟随主题」时台词窗三色：底 = 强调色派生的 M3E 容器 `primaryContainer`，
/// 字 = 配对的 `onPrimaryContainer`，描边 = 同一容器色（0xE0），所以底板透明
/// （默认不透明度 0）时描边就是一圈主题色光晕，底板不透明时描边与底融为一体。
/// 随预设 / 明暗 / 纯黑 / 自定义主题变化（经 [GalHookOverlayThemeSync]）。
///
/// 墨水屏与无主题时回落历史黑底白字黑描边。
GalHookCaptionColors galHookThemeCaptionColors(ThemeData? theme) {
  const GalHookCaptionColors legacy = (
    text: PreferencesRepository.galHookTextColorDefault,
    background: PreferencesRepository.galHookTextBackgroundColorDefault,
    outline: PreferencesRepository.galHookTextOutlineColorDefault,
  );
  if (theme == null) return legacy;
  if (theme.extension<FushiEinkTheme>()?.einkMode ?? false) return legacy;
  final ColorScheme scheme = theme.colorScheme;
  return (
    text: _argbWithAlpha(scheme.onPrimaryContainer, 0xFF),
    background: _argbWithAlpha(scheme.primaryContainer, 0xFF),
    outline: _argbWithAlpha(scheme.primaryContainer, 0xE0),
  );
}

/// 把三个偏好原值解析成实际下发的颜色：跟随主题的那几项换成 [theme] 配对色。
GalHookCaptionColors galHookResolveCaptionColors(
  ThemeData? theme, {
  required int text,
  required int background,
  required int outline,
}) {
  final GalHookCaptionColors themed = galHookThemeCaptionColors(theme);
  return (
    text:
        galHookCaptionColorFollowsTheme(
          text,
          PreferencesRepository.galHookTextColorDefault,
        )
        ? themed.text
        : text,
    background:
        galHookCaptionColorFollowsTheme(
          background,
          PreferencesRepository.galHookTextBackgroundColorDefault,
        )
        ? themed.background
        : background,
    outline:
        galHookCaptionColorFollowsTheme(
          outline,
          PreferencesRepository.galHookTextOutlineColorDefault,
        )
        ? themed.outline
        : outline,
  );
}

/// 台词浮窗上闪的提示胶囊的底色 / 字色（ARGB，native D2D 绘制）。
typedef GalHookNoticeColors = ({int background, int text});

/// 提示胶囊的语气：失败（错误色）/ 确认（中性的反色浮层，同 M3 snackbar）。
enum GalHookNoticeTone { error, confirm }

/// 提示胶囊的配色（拍板台 pr4413-mine-fail-closed-card）。胶囊叠在游戏画面上，底色
/// 一律不透明。
///
/// - [GalHookNoticeTone.error]：MD3 = `errorContainer` 底 + `onErrorContainer` 字；
///   Apple = 系统 destructive 红底 + 白字；拿不到主题时回落 M3 基线 error 红。
/// - [GalHookNoticeTone.confirm]：两套设计系统都取 `inverseSurface` /
///   `onInverseSurface`（MD3 snackbar；Apple 主题的 scheme 同样给出反色浮层）；
///   拿不到主题时回落 M3 基线 inverseSurface。
/// - 墨水屏：两种语气都是黑底白字。
GalHookNoticeColors galHookNoticeColors(
  ThemeData? theme, {
  GalHookNoticeTone tone = GalHookNoticeTone.error,
}) {
  final bool error = tone == GalHookNoticeTone.error;
  if (theme == null) {
    return error
        ? (background: 0xFFB3261E, text: 0xFFFFFFFF)
        : (background: 0xFF322F35, text: 0xFFF5EFF7);
  }
  if (theme.extension<FushiEinkTheme>()?.einkMode ?? false) {
    return (background: 0xFF000000, text: 0xFFFFFFFF);
  }
  final ColorScheme scheme = theme.colorScheme;
  if (!error) {
    return (
      background: _argbWithAlpha(scheme.inverseSurface, 0xFF),
      text: _argbWithAlpha(scheme.onInverseSurface, 0xFF),
    );
  }
  return fushiStyleBySkinTheme<_GalHookErrorNotice>(
    theme,
    material: () => _GalHookErrorNotice.material(scheme),
    apple: () => _GalHookErrorNotice.apple(appleColorsOfTheme(theme)),
  ).colors;
}

/// 失败胶囊在两套设计系统下的底色 / 字色：MD3 `errorContainer` / `onErrorContainer`；
/// Apple 系统 destructive 红底 + 白字。由 [fushiStyleBySkinTheme] 只建其中一套。
final class _GalHookErrorNotice implements FushiSkinStyle {
  const _GalHookErrorNotice(this.colors);

  _GalHookErrorNotice.material(ColorScheme scheme)
    : this((
        background: _argbWithAlpha(scheme.errorContainer, 0xFF),
        text: _argbWithAlpha(scheme.onErrorContainer, 0xFF),
      ));

  _GalHookErrorNotice.apple(FushiAppleColors apple)
    : this((
        background: _argbWithAlpha(apple.destructive, 0xFF),
        text: 0xFFFFFFFF,
      ));

  final GalHookNoticeColors colors;
}

/// 下发给 native `show` / `updateStyle` 的工具条主题字段（历史三色另走具名参数）。
Map<String, Object?> galHookToolbarThemeArgs(GalHookToolbarPalette palette) =>
    <String, Object?>{
      'toolbarBgColor': palette.toolbarBgColor,
      'toolbarIconColor': palette.toolbarIconColor,
      'toolbarHoverColor': palette.toolbarHoverColor,
      'toolbarActiveBgColor': palette.toolbarActiveBgColor,
      'toolbarActiveIconColor': palette.toolbarActiveIconColor,
      'toolbarTooltipBgColor': palette.toolbarTooltipBgColor,
      'toolbarTooltipTextColor': palette.toolbarTooltipTextColor,
      'highlightColor': palette.highlightColor,
    };
