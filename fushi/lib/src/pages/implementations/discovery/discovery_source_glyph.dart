/// 来源的身份色与多边形标记（导入页的来源块、统计块共用）。
///
/// **同源同色**：先用封面条第一张的主色，取不到就用源名哈希
/// （[fushiGeneratedCoverHue]）。取到的色相记在进程级的 [DiscoverySourceHues]
/// 里，按来源 id 共享。「发现」各页已改用左栏，不再逐块上色。
library;

import 'dart:async' show unawaited;
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/discovery/apple/apple_discovery_widgets.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_continue_card_row.dart'
    show coverColorSchemeCache;
import 'package:fushi/src/utils/components/fushi_cover_block.dart';
import 'package:fushi/src/utils/components/fushi_generated_cover.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

import 'package:fushi/src/utils/components/fushi_skin.dart';

/// 按来源 id 共享的色相表：同一个来源各处同色（见文件头）。
///
/// 进程级单例：来源色是来源的身份属性，不随页面重建而变；切页 / 切域回来同一个
/// 源仍是同一颜色。只存 id → 色相，不持有图片。
class DiscoverySourceHues extends ChangeNotifier {
  DiscoverySourceHues._();

  /// 全局唯一实例。
  static final DiscoverySourceHues instance = DiscoverySourceHues._();

  final Map<String, double> _resolved = <String, double>{};

  /// 取过色的来源（在途、已取到、已失败都算）：每个来源只取一次。
  final Set<String> _requested = <String>{};

  /// [sourceId] 当前的色相：已取到封面主色就用它，否则 [name] 的哈希色相。
  double hueOf({required String sourceId, required String name}) =>
      _resolved[sourceId] ?? fushiGeneratedCoverHue(name);

  /// 提供一张可取色的封面；这个来源还没取过色时才真的去取，取到后通知全部监听者
  /// 重画。
  void offer({required String sourceId, required ImageProvider cover}) {
    if (!_requested.add(sourceId)) return;
    unawaited(_extract(sourceId, cover));
  }

  Future<void> _extract(String sourceId, ImageProvider cover) async {
    // 与库页封面色块同一份取色（[coverColorSchemeCache]，Rust 内核、后台 isolate，
    // 透明像素不参与）。色相只看配色的 primary，与明暗无关，按浅色取。
    final ColorScheme? scheme = await coverColorSchemeCache.resolve(
      cover,
      Brightness.light,
    );
    // 没有可用像素 / 加载失败是设计稿明写的降级态（「取色失败：源名哈希兜底」），
    // 不是要上报的错误。
    if (scheme == null) return;
    _resolved[sourceId] = HSLColor.fromColor(scheme.primary).hue;
    notifyListeners();
  }

  /// 测试用：清空全部记录。
  @visibleForTesting
  void resetForTest() {
    _resolved.clear();
    _requested.clear();
  }
}

/// [sourceId] 此刻的色块配色（墨水屏退成主题中性色，与色块同一口径）。
FushiCoverBlockColors discoverySourceColors(
  BuildContext context, {
  required String sourceId,
  required String name,
}) {
  final ThemeData theme = Theme.of(context);
  if (isEinkTheme(context)) return FushiCoverBlockColors.resolve(theme, null);
  return FushiCoverBlockColors.fromHue(
    theme,
    DiscoverySourceHues.instance.hueOf(sourceId: sourceId, name: name),
  );
}

/// 按来源身份色构建子树：把 [cover] 交给 [DiscoverySourceHues] 取色，
/// 色相变了（取色完成）就用新配色重建。
class DiscoverySourceColorsBuilder extends StatefulWidget {
  const DiscoverySourceColorsBuilder({
    required this.sourceId,
    required this.name,
    required this.builder,
    this.cover,
    super.key,
  });

  final String sourceId;
  final String name;

  /// 封面条第一张封面。
  final ImageProvider? cover;

  final Widget Function(BuildContext context, FushiCoverBlockColors colors)
  builder;

  @override
  State<DiscoverySourceColorsBuilder> createState() =>
      _DiscoverySourceColorsBuilderState();
}

class _DiscoverySourceColorsBuilderState
    extends State<DiscoverySourceColorsBuilder>
    with StateResourceScope<DiscoverySourceColorsBuilder> {
  @override
  void initState() {
    super.initState();
    listenTo(DiscoverySourceHues.instance, _changed);
    _offer();
  }

  @override
  void didUpdateWidget(covariant DiscoverySourceColorsBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sourceId != widget.sourceId ||
        oldWidget.cover != widget.cover) {
      _offer();
    }
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _offer() {
    final ImageProvider? cover = widget.cover;
    if (cover != null) {
      DiscoverySourceHues.instance.offer(
        sourceId: widget.sourceId,
        cover: cover,
      );
    }
  }

  @override
  Widget build(BuildContext context) => widget.builder(
    context,
    discoverySourceColors(
      context,
      sourceId: widget.sourceId,
      name: widget.name,
    ),
  );
}

/// glyph 的形状：MD3 按来源 id 哈希挑一个 M3E 多边形（同源恒同形）；Apple 是
/// 圆角方块（DI16「iOS 改画 Cupertino（圆角方块 glyph）」）。
ShapeBorder _glyphShape(BuildContext context, String sourceId, double size) {
  final int pick = fushiTitleHash(sourceId) % 8;
  return fushiGlyphTileShape(
    context,
    switch (pick) {
      0 => MaterialShapes.cookie4Sided,
      1 => MaterialShapes.cookie6Sided,
      2 => MaterialShapes.cookie9Sided,
      3 => MaterialShapes.clover4Leaf,
      4 => MaterialShapes.pentagon,
      5 => MaterialShapes.sunny,
      6 => MaterialShapes.gem,
      _ => MaterialShapes.softBurst,
    },
    size,
    appleRadiusFactor: 0.26,
  );
}

/// 来源 glyph：多边形底（来源身份色的前景色）里放名字首字
/// （[fushiGeneratedCoverInitials]）。纯装饰，不进语义树（名称在旁边另有一份）。
class DiscoverySourceGlyph extends StatelessWidget {
  const DiscoverySourceGlyph({
    required this.sourceId,
    required this.name,
    required this.colors,
    required this.size,
    super.key,
  });

  final String sourceId;
  final String name;

  /// 所在块的配色（[DiscoverySourceColorsBuilder] 给的那一份）。
  final FushiCoverBlockColors colors;
  final double size;

  @override
  Widget build(BuildContext context) => FushiSkinSwitch(
    // Apple：中性灰圆角方块（拍板点 6，不按来源 id 取色）。
    apple: (BuildContext context) =>
        AppleDiscoverySourceGlyph(name: name, size: size),
    material: _buildMaterial,
  );

  Widget _buildMaterial(BuildContext context) {
    final String initials = fushiGeneratedCoverInitials(name);
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: size,
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: colors.onContainer,
            shape: _glyphShape(context, sourceId, size),
          ),
          child: _initials(context, initials),
        ),
      ),
    );
  }

  Widget _initials(BuildContext context, String initials) => Center(
    child: Padding(
      padding: EdgeInsets.all(size * 0.16),
      child: FittedBox(
        // 字号由 glyph 尺寸定：取排版角色后按盒子等比缩放（不另写字号）。
        fit: BoxFit.contain,
        child: Text(
          initials.isEmpty ? '?' : initials,
          maxLines: 1,
          textScaler: TextScaler.noScaling,
          style: context.fushiType.headlineMedium.copyWith(
            fontWeight: FontWeight.w900,
            height: 1,
            color: colors.container,
          ),
        ),
      ),
    ),
  );
}
