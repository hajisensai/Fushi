/// 发现页共享的封面件：封面比例与圆角、封面占位、[DiscoveryImageCover]，以及行头的
/// 「查看全部」。
///
/// 只吃纯值（ImageProvider / 标题 / 回调），数据、请求、缓存、合规门都留在各页。
library;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/video/cover_ui/portrait_cover_image.dart';
import 'package:fushi/src/pages/implementations/discovery/apple/apple_discovery_widgets.dart'
    show AppleShelfViewAllButton;
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_generated_cover.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';

/// 书 / 漫画封面的宽高比：与书架书卡封面区同一口径（约 1:1.42，见
/// `kShelfBookCardAspectRatio` 的推导——那个常量是**整张卡槽**的比例，封面区
/// 本身是 1:1.42）。
const double kDiscoveryBookCoverAspectRatio = 1 / 1.42;

/// 封面形状：竖版海报 2:3 / 书封 1:1.42 / 方形专辑 1:1。
enum DiscoveryCoverShape {
  portrait(2 / 3),
  book(kDiscoveryBookCoverAspectRatio),
  square(1);

  const DiscoveryCoverShape(this.aspectRatio);

  /// 宽 / 高。
  final double aspectRatio;
}

/// 封面圆角：MD3 16（与 galgame 海报卡 / Expressive 卡片同档）；Apple 12、
/// 桌面 10（Apple TV / Music 封面圆角）。
BorderRadius discoveryCoverRadius(BuildContext context) =>
    _DiscoverySkin.of(context).coverRadius;

/// 发现页的样式契约：封面圆角与占位色。
///
/// - 封面圆角：MD3 16（与 galgame 海报卡 / Expressive 卡片同档）；Apple 12、桌面
///   10（Apple TV / Music 封面圆角）。
/// - 占位：MD3 分组底 + onVariant 图标；Apple tertiaryFill + tertiaryLabel。
@immutable
class _DiscoverySkin implements FushiSkinStyle {
  const _DiscoverySkin({
    required this.coverRadius,
    required this.placeholderBackground,
    required this.placeholderForeground,
  });

  factory _DiscoverySkin.of(BuildContext context) =>
      fushiStyleBySkin<_DiscoverySkin>(
        context,
        material: () {
          final FushiSurfaceColors surfaces = FushiDesignTokens.of(
            context,
          ).surfaces;
          return _DiscoverySkin(
            coverRadius: BorderRadius.circular(FushiRadii.posterValue),
            placeholderBackground: surfaces.group,
            placeholderForeground: surfaces.onVariant,
          );
        },
        apple: () {
          final bool desktop = FushiAppleMetrics.of(context).desktop;
          final double mac = fushiAppleMacScale(context);
          final FushiAppleColors apple = appleColorsOf(context);
          return _DiscoverySkin(
            coverRadius: BorderRadius.circular(desktop ? 10 * mac : 12),
            placeholderBackground: apple.tertiaryFill,
            placeholderForeground: apple.tertiaryLabel,
          );
        },
      );

  final BorderRadius coverRadius;
  final Color placeholderBackground;
  final Color placeholderForeground;
}

/// 统一的封面占位：分组底色 + 居中单色图标。
class DiscoveryCoverPlaceholder extends StatelessWidget {
  const DiscoveryCoverPlaceholder({
    this.icon = Icons.image_outlined,
    super.key,
  });

  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final _DiscoverySkin skin = _DiscoverySkin.of(context);
    final Color background = skin.placeholderBackground;
    final Color foreground = skin.placeholderForeground;
    return ColoredBox(
      color: background,
      child: Center(child: FushiIcon(icon, size: 28, color: foreground)),
    );
  }
}

/// 网络 / 磁盘封面：有图走 [PortraitCoverImage]。
///
/// 无图 / 解码失败：给了 [title] 就画按标题生成的封面（[FushiGeneratedCover]，
/// 设计稿 M2：不放空图标方块），否则落 [DiscoveryCoverPlaceholder]。放进
/// `DiscoveryPosterCard` 时卡片会自动补上 [title]。
class DiscoveryImageCover extends StatelessWidget {
  const DiscoveryImageCover({
    required this.image,
    this.placeholderIcon = Icons.image_outlined,
    this.title,
    super.key,
  });

  final ImageProvider? image;
  final IconData placeholderIcon;

  /// 生成封面用的标题；null = 无图时退回图标占位。
  final String? title;

  /// 补上 [title] 的副本（卡片给没带标题的封面兜底用）。
  DiscoveryImageCover withTitle(String value) => DiscoveryImageCover(
    key: key,
    image: image,
    placeholderIcon: placeholderIcon,
    title: value,
  );

  Widget _fallback(IconData icon) {
    final String? label = title?.trim();
    if (label != null && label.isNotEmpty) {
      return FushiGeneratedCover(title: label);
    }
    return DiscoveryCoverPlaceholder(icon: icon);
  }

  @override
  Widget build(BuildContext context) {
    final ImageProvider? provider = image;
    if (provider == null) return _fallback(placeholderIcon);
    return PortraitCoverImage(
      image: provider,
      errorBuilder: (_) => _fallback(Icons.broken_image_outlined),
    );
  }
}

/// 行头「查看全部」：文字按钮 + 尾侧小 chevron（Apple「See All ›」/ MD3
/// Expressive 的文字按钮）。文案沿用 `manga_discovery_view_all`（各语言已有）。
class DiscoveryViewAllButton extends StatelessWidget {
  const DiscoveryViewAllButton({required this.onPressed, super.key});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    // Apple：「查看全部 ›」强调色文字钮。
    return FushiSkinSwitch(
      apple: (BuildContext context) =>
          AppleShelfViewAllButton(onPressed: onPressed),
      material: (BuildContext context) {
        return FushiTextButton.icon(
          onPressed: onPressed,
          iconAlignment: IconAlignment.end,
          icon: const FushiIcon(Icons.chevron_right_rounded, size: 18),
          label: Text(t.manga_discovery_view_all),
        );
      },
    );
  }
}
