import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/audiobook/lyrics_player/lyrics_player_apple.dart';
import 'package:fushi/src/media/audiobook/lyrics_player/lyrics_player_contract.dart';
import 'package:fushi/src/media/audiobook/lyrics_player/lyrics_player_md3.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart'
    show rethemeFushiWithScheme;
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart'
    show FushiAppleDarkTier;

/// 歌词页按设计系统分的整页契约（O2：页面不读皮肤，两套实现经
/// [fushiContractBySkin] 选一套）：选哪套播放器外观、封面取色怎么用、整页主题
/// 与桌面标题栏接缝的顶边色。
///
/// - MD3：按封面动态取色（跟随 app 明暗）重走主题工厂，整页换成封面配色；
/// - Apple：歌词页恒深底（Apple Music 口径），整页用深色档主题、不吃封面色，
///   封面取色（恒深色）只用来定顶边色。
sealed class LyricsPageSkin implements FushiSkinContract {
  const LyricsPageSkin();

  /// 当前设计系统的歌词页契约。
  static LyricsPageSkin of(BuildContext context) =>
      fushiContractBySkin<LyricsPageSkin>(
        context,
        material: () => const _Md3LyricsPageSkin(),
        apple: () => const _AppleLyricsPageSkin(),
      );

  /// 按 `lyrics_controls_style` 选经典 / 新版布局的播放器外观。
  LyricsPlayerDesign design({
    required bool classic,
    required double mirrorProgress,
    required bool compactExpanded,
  });

  /// 封面动态取色用的明暗档。
  Brightness coverBrightness(ThemeData theme);

  /// 子树要换上的封面配色（不换时 null）。
  ColorScheme? subtreeScheme(ColorScheme? cover);

  /// 顶边底色：桌面自绘标题栏在 Navigator 外，只认页面上报的颜色（背景尚未画出
  /// 那一帧的兜底）。[scheme] 是子树实际用的配色。
  Color topEdge(ColorScheme? cover, ColorScheme scheme);

  /// 顶边上的前景（窗口按钮）。
  Color topEdgeForeground(ColorScheme scheme);

  /// 歌词模式开着时整页（连同弹出层）的主题；保持 [base] 原样时 null。
  ThemeData? pageTheme(ThemeData base, ColorScheme? cover);
}

final class _Md3LyricsPageSkin extends LyricsPageSkin {
  const _Md3LyricsPageSkin();

  @override
  LyricsPlayerDesign design({
    required bool classic,
    required double mirrorProgress,
    required bool compactExpanded,
  }) => classic
      ? Md3LyricsPlayerDesign(mirrorProgress: mirrorProgress)
      : Md3ModernLyricsPlayerDesign(compactExpanded: compactExpanded);

  @override
  Brightness coverBrightness(ThemeData theme) => theme.brightness;

  @override
  ColorScheme? subtreeScheme(ColorScheme? cover) => cover;

  /// 动态取色后的 surface（背景的渐变团是叠在 surface 上的）。
  @override
  Color topEdge(ColorScheme? cover, ColorScheme scheme) => scheme.surface;

  @override
  Color topEdgeForeground(ColorScheme scheme) => scheme.onSurface;

  @override
  ThemeData? pageTheme(ThemeData base, ColorScheme? cover) =>
      cover == null ? null : rethemeFushiWithScheme(base, cover);
}

final class _AppleLyricsPageSkin extends LyricsPageSkin {
  const _AppleLyricsPageSkin();

  @override
  LyricsPlayerDesign design({
    required bool classic,
    required double mirrorProgress,
    required bool compactExpanded,
  }) => classic
      ? AppleLyricsPlayerDesign(mirrorProgress: mirrorProgress)
      : AppleModernLyricsPlayerDesign(compactExpanded: compactExpanded);

  @override
  Brightness coverBrightness(ThemeData theme) => Brightness.dark;

  @override
  ColorScheme? subtreeScheme(ColorScheme? cover) => null;

  /// 封面深色方案里的 surfaceContainerHigh（带封面色相的深灰）；无封面时退回
  /// iOS 深色分组底。
  @override
  Color topEdge(ColorScheme? cover, ColorScheme scheme) =>
      cover?.surfaceContainerHigh ?? const Color(0xFF1C1C1E);

  @override
  Color topEdgeForeground(ColorScheme scheme) => Colors.white;

  @override
  ThemeData? pageTheme(ThemeData base, ColorScheme? cover) =>
      FushiAppleDarkTier.darkTierOf(base);
}
