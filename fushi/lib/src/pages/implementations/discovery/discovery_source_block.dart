/// 来源的身份色与多边形标记（导入页的来源块、统计块共用）。
///
/// **同源同色**：取色顺序 源图标 → 封面条第一张 → 源名哈希（[fushiGeneratedCoverHue]）。
/// 取到的色相记在进程级的 [DiscoverySourceHues] 里，按来源 id 共享。取色失败退回
/// 源名哈希。「发现」各页已改用左栏，不再逐块上色。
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

/// 多边形 glyph 的边长。
const double kDiscoverySourceGlyphSize = 40;

/// 一个来源色相的出处，按优先级从低到高排（[DiscoverySourceHues] 只接受更高档
/// 的结果覆盖已有值）。
enum DiscoverySourceHueOrigin {
  /// 源名哈希（兜底，恒可用、无需计算）。
  nameHash,

  /// 封面条第一张封面的主色。
  cover,

  /// 源图标的主色。
  icon,
}

/// 按来源 id 共享的色相表：同一个来源在发现页各处同色（见文件头）。
///
/// 进程级单例：来源色是来源的身份属性，不随页面重建而变；切页 / 切域回来同一个
/// 源仍是同一颜色。只存 id → 色相，不持有图片。
class DiscoverySourceHues extends ChangeNotifier {
  DiscoverySourceHues._();

  /// 全局唯一实例。
  static final DiscoverySourceHues instance = DiscoverySourceHues._();

  final Map<String, ({double hue, DiscoverySourceHueOrigin origin})> _resolved =
      <String, ({double hue, DiscoverySourceHueOrigin origin})>{};

  /// 正在取色的来源与档位（同一来源同时只取一档：更高档到来时作废低档结果）。
  final Map<String, DiscoverySourceHueOrigin> _pending =
      <String, DiscoverySourceHueOrigin>{};

  /// 取色失败过的（来源, 档位）：不再重试同一档，下一档（封面）接着试。
  final Set<(String, DiscoverySourceHueOrigin)> _failed =
      <(String, DiscoverySourceHueOrigin)>{};

  /// [sourceId] 当前的色相：已取到图片主色就用它，否则 [name] 的哈希色相。
  double hueOf({required String sourceId, required String name}) =>
      _resolved[sourceId]?.hue ?? fushiGeneratedCoverHue(name);

  /// [sourceId] 当前色相的出处。
  DiscoverySourceHueOrigin originOf(String sourceId) =>
      _resolved[sourceId]?.origin ?? DiscoverySourceHueOrigin.nameHash;

  /// 提供一张可取色的图片（[origin] = 图标或封面）。只有比现有结果（含在途）更
  /// 高档、且这一档没失败过时才真的去取色；取到后通知全部监听者重画。
  void offer({
    required String sourceId,
    required ImageProvider image,
    required DiscoverySourceHueOrigin origin,
  }) {
    if (origin == DiscoverySourceHueOrigin.nameHash) return;
    if (originOf(sourceId).index >= origin.index) return;
    final DiscoverySourceHueOrigin? pending = _pending[sourceId];
    if (pending != null && pending.index >= origin.index) return;
    if (_failed.contains((sourceId, origin))) return;
    _pending[sourceId] = origin;
    unawaited(_extract(sourceId, image, origin));
  }

  Future<void> _extract(
    String sourceId,
    ImageProvider image,
    DiscoverySourceHueOrigin origin,
  ) async {
    // 与库页封面色块同一份取色（[coverColorSchemeCache]，Rust 内核、后台 isolate，
    // 透明像素不参与）。色相只看配色的 primary，与明暗无关，按浅色取。
    final ColorScheme? scheme = await coverColorSchemeCache.resolve(
      image,
      Brightness.light,
    );
    final double? hue = scheme == null
        ? null
        : HSLColor.fromColor(scheme.primary).hue;
    if (hue == null) {
      // 没有可用像素（全透明图标）/ 加载失败是设计稿明写的降级态（「取色失败：
      // 源名哈希兜底」），不是要上报的错误：记下这一档失败，下一档（图标失败 →
      // 封面）照常尝试，都失败就停在源名哈希色。
      _failed.add((sourceId, origin));
    }
    if (_pending[sourceId] != origin) return; // 已被更高档作废
    _pending.remove(sourceId);
    if (hue != null) {
      _resolved[sourceId] = (hue: hue, origin: origin);
    }
    notifyListeners();
  }

  /// 测试用：清空全部记录。
  @visibleForTesting
  void resetForTest() {
    _resolved.clear();
    _pending.clear();
    _failed.clear();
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

/// 按来源身份色构建子树：把 [icon] / [cover] 交给 [DiscoverySourceHues] 取色，
/// 色相变了（取色完成）就用新配色重建。
class DiscoverySourceColorsBuilder extends StatefulWidget {
  const DiscoverySourceColorsBuilder({
    required this.sourceId,
    required this.name,
    required this.builder,
    this.icon,
    this.cover,
    super.key,
  });

  final String sourceId;
  final String name;

  /// 源图标（取色第一优先）。
  final ImageProvider? icon;

  /// 封面条第一张封面（取色第二优先）。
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
        oldWidget.icon != widget.icon ||
        oldWidget.cover != widget.cover) {
      _offer();
    }
  }

  void _changed() {
    if (!mounted) return;
    setState(() {});
    // 图标那一档失败后，封面这一档要接着试（offer 内部会跳过已失败 / 更低档）。
    _offer();
  }

  void _offer() {
    final ImageProvider? icon = widget.icon;
    final ImageProvider? cover = widget.cover;
    if (icon != null) {
      DiscoverySourceHues.instance.offer(
        sourceId: widget.sourceId,
        image: icon,
        origin: DiscoverySourceHueOrigin.icon,
      );
    }
    if (cover != null) {
      DiscoverySourceHues.instance.offer(
        sourceId: widget.sourceId,
        image: cover,
        origin: DiscoverySourceHueOrigin.cover,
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
ShapeBorder _glyphShape(
  BuildContext context,
  String sourceId,
  double size, {
  BorderSide side = BorderSide.none,
}) {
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
    side: side,
    appleRadiusFactor: 0.26,
  );
}

/// 来源 glyph：多边形底（来源身份色的前景色）里放源图标，没有图标时放名字首字
/// （[fushiGeneratedCoverInitials]）。纯装饰，不进语义树（名称在旁边另有一份）。
///
/// [colors] 为空时自己按来源取色（结果行行首用）；块里由块传入同一份配色。
class DiscoverySourceGlyph extends StatelessWidget {
  const DiscoverySourceGlyph({
    required this.sourceId,
    required this.name,
    this.icon,
    this.colors,
    this.size = kDiscoverySourceGlyphSize,
    super.key,
  });

  final String sourceId;
  final String name;
  final ImageProvider? icon;
  final FushiCoverBlockColors? colors;
  final double size;

  @override
  Widget build(BuildContext context) => FushiSkinSwitch(
    // Apple：中性灰圆角方块（拍板点 6，不按来源 id 取色）。
    apple: (BuildContext context) =>
        AppleDiscoverySourceGlyph(name: name, icon: icon, size: size),
    material: _buildMaterial,
  );

  Widget _buildMaterial(BuildContext context) {
    final FushiCoverBlockColors? given = colors;
    if (given == null) {
      return DiscoverySourceColorsBuilder(
        sourceId: sourceId,
        name: name,
        icon: icon,
        builder: (BuildContext context, FushiCoverBlockColors colors) =>
            _build(context, colors),
      );
    }
    return _build(context, given);
  }

  Widget _build(BuildContext context, FushiCoverBlockColors colors) {
    final ShapeBorder shape = _glyphShape(context, sourceId, size);
    final ImageProvider? image = icon;
    final String initials = fushiGeneratedCoverInitials(name);
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: size,
        child: DecoratedBox(
          decoration: ShapeDecoration(color: colors.onContainer, shape: shape),
          child: image != null
              ? ClipPath(
                  clipper: ShapeBorderClipper(shape: shape),
                  child: Image(
                    image: image,
                    fit: BoxFit.cover,
                    errorBuilder:
                        (BuildContext context, Object _, StackTrace? __) =>
                            _initials(context, initials, colors),
                  ),
                )
              : _initials(context, initials, colors),
        ),
      ),
    );
  }

  Widget _initials(
    BuildContext context,
    String initials,
    FushiCoverBlockColors colors,
  ) => Center(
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
