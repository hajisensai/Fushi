import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/media/music/lyrics/karaoke/karaoke_lyrics_view.dart'
    show KaraokeLyricsAppearance;
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';

// 叶子库：Apple 歌词外观基准。原先在歌词页 part 里，设置页预览只为它 import 整个歌词页，
// 把设置 schema 与歌词页接成环；单独成件后两边都只依赖这里。

/// Apple 下歌词区的外观：左对齐大号粗体、当前行停在视口约 1/3 高处，已唱 = label、
/// 未唱 = label 35%，注音 / 罗马音 / 翻译副行 secondaryLabel；非当前行按与当前行的
/// 距离递增模糊、递减不透明度（[KaraokeLyricsView] 自己按距离分级）。这是 Apple 布局的
/// 基准外观；字号倍数、对齐、非当前行、逐字高亮与三条副行由调用方叠上用户的歌词显示
/// 偏好（[KaraokeLyricsAppearance.withDisplay]，与 M3E 同一组偏好）。
KaraokeLyricsAppearance musicAppleLyricsAppearance(FushiAppleColors apple) =>
    KaraokeLyricsAppearance(
      fontSize: 34,
      fontWeight: FontWeight.w800,
      activeColor: apple.label,
      inactiveColor: apple.label.withValues(alpha: 0.35),
      secondaryColor: apple.secondaryLabel,
      anchor: 1 / 3,
      rowSpacing: 38,
      horizontalPadding: 8,
      inactiveOpacity: 0.5,
    );
