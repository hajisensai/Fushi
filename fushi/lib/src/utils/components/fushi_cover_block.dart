import 'dart:math' as math;

import 'package:flutter/gestures.dart'
    show PointerDeviceKind, PointerEnterEvent, PointerHoverEvent;
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart';
import 'package:fushi/src/utils/components/fushi_continue_card_row.dart';
import 'package:fushi/src/utils/components/fushi_fit_title.dart';
import 'package:fushi/src/utils/components/fushi_generated_cover.dart';
import 'package:fushi/src/utils/components/fushi_logo_title.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/nsfw_cover_blur.dart';
import 'package:fushi/src/utils/components/shelf_card_widgets.dart';
import 'package:fushi/src/utils/misc/backdrop_subject.dart';

// =============================================================================
// 封面色块卡（发现页 / 今日放送的媒体块、发现页首屏主推大卡、侧栏预览小卡）。
//
// 一块圆角色块，底色取封面色（[coverColorSchemeCache]，MD3 / Apple 都取），
// 文字区上半垫一层装满盒子的大字水印（[FushiFitTitle]：整段标题取放得下的最大
// 字号、可换行、完整显示，放不下最小字号就不画；只给有真封面的块），前景是倾斜的
// 封面（竖版海报 / 横版剧照 / 书封 / 方形专辑封面各一种摆法；没封面时按标题生成
// [FushiGeneratedCover]）+ 标题 + 副行 + 进度条。海报元数据层（设计稿 `.vb` 的
// 背景图 / logo / 状态 chip / 概览）都是可选参数：调用点只传已有的数据，没有的
// 那一项整行不画。
// 鼠标悬停时水印沿 X 轻移、封面各自换到悬停姿态，
// 离开弹回（弹簧）；触屏没有悬停。
//
// 本组件只管**视觉**：点击 / 长按 / 右键 / 焦点 / 多选 / 拖放等交互一律由调用点
// 原有的卡片外壳（`shelfCoverCard` 等）负责，色块只是外壳的 child。
// =============================================================================

/// 色块的尺寸档。
enum FushiCoverBlockSize {
  /// 普通块（高 204，窄窗 184）。
  regular,

  /// 主推大块。
  hero,

  /// 半高小块。
  half,
}

/// 前景封面的摆法。
enum FushiCoverBlockArt {
  /// 竖版海报斜放在起始侧，横版背景图（有的话）铺在结束侧。
  portrait,

  /// 横版剧照从右侧渐入。
  landscape,

  /// 倾斜书封。
  book,

  /// 方形专辑封面在左（音乐）。
  square,
}

/// 色块上的前景色：M3E 是块的配对前景 [FushiCoverBlockColors.onContainer]；Apple
/// 不画块色（色块在 Apple 下是 inset grouped 分组卡），返回 null，由文字 / 图标取
/// 系统标签色。
Color? fushiBlockForeground(
  BuildContext context,
  FushiCoverBlockColors colors,
) => isGlassDesign(context) ? null : colors.onContainer;

/// 按 [seed] 定形的装饰 glyph 外形：MD3 按 [seed] 哈希挑一个 M3E 多边形（同 seed
/// 恒同形）；Apple 是圆角方块（与发现页来源块同一套语言）。
ShapeBorder fushiSeededGlyphShape(
  BuildContext context,
  String seed,
  double size, {
  BorderSide side = BorderSide.none,
}) {
  if (isGlassDesign(context)) {
    return RoundedSuperellipseBorder(
      borderRadius: BorderRadius.circular(size * 0.3),
      side: side,
    );
  }
  return MaterialShapeBorder(
    side: side,
    shape: switch (fushiTitleHash(seed) % 8) {
      0 => MaterialShapes.cookie4Sided,
      1 => MaterialShapes.cookie6Sided,
      2 => MaterialShapes.cookie9Sided,
      3 => MaterialShapes.clover4Leaf,
      4 => MaterialShapes.pentagon,
      5 => MaterialShapes.sunny,
      6 => MaterialShapes.gem,
      _ => MaterialShapes.softBurst,
    },
  );
}

/// 色块配色：底色、前景文字色、强调色（进度条 / 水印），以及水印不透明度。
@immutable
class FushiCoverBlockColors {
  const FushiCoverBlockColors({
    required this.container,
    required this.onContainer,
    required this.accent,
    required this.watermarkOpacity,
    this.hue,
  });

  /// 由封面配色派生（设计稿 `fixed(h)` 同一套 HSL）：只取封面主色的色相，
  /// 饱和度 / 亮度钉死，保证各张色块明度一致、前景文字在两套主题下都可读：
  /// - 深色：底 hsl(h,32%,19%)、字 hsl(h,45%,92%)、强调 hsl(h,60%,76%)，水印 30%；
  /// - 浅色：底 hsl(h,45%,89%)、字与强调 hsl(h,50%,20%)，水印 13%。
  ///
  /// [cover] 为 null（没封面 / 还没算好 / 墨水屏）时取主题的中性色：
  /// 底 surfaceContainerHigh、字 onSurface、强调深色 primary / 浅色 onSurface。
  factory FushiCoverBlockColors.resolve(ThemeData theme, ColorScheme? cover) {
    final bool dark = theme.brightness == Brightness.dark;
    final double watermark = dark ? 0.3 : 0.13;
    if (cover != null) {
      return FushiCoverBlockColors.fromHue(
        theme,
        HSLColor.fromColor(cover.primary).hue,
      );
    }
    final ColorScheme s = theme.colorScheme;
    return FushiCoverBlockColors(
      container: s.surfaceContainerHigh,
      onContainer: s.onSurface,
      accent: dark ? s.primary : s.onSurface,
      watermarkOpacity: watermark,
    );
  }

  /// 按色相 [hue] 派生（[resolve] 的封面分支；没封面的块按标题哈希给色相，与
  /// [FushiGeneratedCover] 同色，见 [fushiGeneratedCoverHue]）。
  ///
  /// [depth] = 同色相的第几档底色（0 = 标准档）：同一个色块里要并排区分几块
  /// 子块（例如从色块弹出的二选一对话框里的两张选项卡）时用，只动底色明度，
  /// 前景 / 强调色不变。档位往远离前景的方向走（深色每档压暗 6%、浅色每档提亮
  /// 6%），与块里弹出的对话框面板（块底叠前景色、朝前景方向）拉开，前景对比度只升
  /// 不降。
  factory FushiCoverBlockColors.fromHue(
    ThemeData theme,
    double hue, {
    int depth = 0,
  }) {
    final bool dark = theme.brightness == Brightness.dark;
    final double watermark = dark ? 0.3 : 0.13;
    Color hsl(double s, double l) => HSLColor.fromAHSL(1, hue, s, l).toColor();
    if (dark) {
      return FushiCoverBlockColors(
        container: hsl(0.32, 0.19 - 0.06 * depth),
        onContainer: hsl(0.45, 0.92),
        accent: hsl(0.60, 0.76),
        watermarkOpacity: watermark,
        hue: hue,
      );
    }
    final Color on = hsl(0.50, 0.20);
    return FushiCoverBlockColors(
      container: hsl(0.45, 0.89 + 0.06 * depth),
      onContainer: on,
      accent: on,
      watermarkOpacity: watermark,
      hue: hue,
    );
  }

  final Color container;
  final Color onContainer;
  final Color accent;
  final double watermarkOpacity;

  /// 派生这套配色的色相；null = 主题中性色（没封面 / 墨水屏，见 [resolve]）。
  /// 色块给子树下发局部配色（`FushiBlockColorScope`）时据此判断是不是有彩块。
  final double? hue;
}

/// 色块投影：普通块 / 主推大块是偏下的大投影；半高小块只有一半高，同一个大投影
/// 压在下面显得又重又宽，换小一号——同色，偏移与模糊约减半。
List<BoxShadow> fushiCoverBlockShadows(FushiCoverBlockSize size) =>
    size == FushiCoverBlockSize.half
    ? const <BoxShadow>[
        BoxShadow(
          color: Color(0x42000000),
          offset: Offset(0, 5),
          blurRadius: 14,
        ),
      ]
    : const <BoxShadow>[
        BoxShadow(
          color: Color(0x42000000),
          offset: Offset(0, 10),
          blurRadius: 26,
        ),
      ];

/// 承载色块的**会裁切的视口**（横滑 ListView / PageView）要向四周外扩的量：投影
/// 越出块边的距离（模糊 26、下移 10：上 16、下 36、左右 26）连同悬停放大（1.05
/// 倍）都留在视口里，不被视口矩形裁成一圈带硬边的直角框（设计稿 11-20 #14「大卡
/// 外面有一圈框」）。左右取页边距 20：再宽就画进侧栏，投影尾巴那 1～2px 的淡影被
/// 页边裁掉看不出来。
const EdgeInsets kFushiCoverBlockRegularBleed = EdgeInsets.fromLTRB(
  20,
  22,
  20,
  42,
);

/// 让会裁切的滚动视口给投影留出空间：视口（[builder] 建的滚动件）向四周外扩
/// [bleed]、再把同样的量作为内边距交回给滚动件，内容起点与布局占位都不变，
/// 投影整段画在视口里。外扩区不参与命中测试（在本件尺寸之外）。
///
/// 带投影的色块放进横滑行 / 轮播时一律经它包，不要直接把 [ListView] /
/// [PageView] 卡在色块外框上（视口按自身矩形硬裁，柔和投影会被切成直角框）。
class FushiShadowBleedViewport extends StatelessWidget {
  const FushiShadowBleedViewport({
    required this.bleed,
    required this.builder,
    super.key,
  });

  final EdgeInsets bleed;

  /// 拿到内边距（= [bleed]）建滚动件：ListView 等直接给 `padding`，PageView 给
  /// 每页包一层 [Padding]。
  final Widget Function(BuildContext context, EdgeInsets padding) builder;

  @override
  Widget build(BuildContext context) => Stack(
    clipBehavior: Clip.none,
    children: <Widget>[
      Positioned(
        left: -bleed.left,
        top: -bleed.top,
        right: -bleed.right,
        bottom: -bleed.bottom,
        child: builder(context, bleed),
      ),
    ],
  );
}

/// 水印横滑弹簧（设计稿 k120 / c18：ζ ≈ 0.82，偏软）。
const FushiSpringSpec kFushiCoverBlockWatermarkSpring = FushiSpringSpec(
  dampingRatio: 0.82,
  stiffness: 120,
);

/// 封面进入悬停姿态（设计稿 k220 / c14）。
const FushiSpringSpec kFushiCoverBlockHoverSpring = FushiSpringSpec(
  dampingRatio: 0.47,
  stiffness: 220,
);

/// 封面回到静止姿态（设计稿 k300 / c20）。
const FushiSpringSpec kFushiCoverBlockRestSpring = FushiSpringSpec(
  dampingRatio: 0.58,
  stiffness: 300,
);

/// 从封面 widget 里取图源（`Image` / `FadeInImage`），给色块取色用；取不到为 null。
ImageProvider? fushiCoverImageOf(Widget cover) => switch (cover) {
  Image(:final ImageProvider image) => image,
  FadeInImage(:final ImageProvider image) => image,
  _ => null,
};

/// 前景封面槽按封面真实比例定宽时的夹取范围（宽 / 高）：超出的极端比例
/// （横幅图、超长条）仍按边界比例定槽，fitHeight 从两侧裁或露衬底，不让
/// 封面挤掉文字区。与合集详情页头部封面同一范围。
const double kFushiCoverBlockCoverAspectMin = 0.55;
const double kFushiCoverBlockCoverAspectMax = 0.85;

/// 色块圆角：普通块 / 主推大块 30，半高小块与窄窗（高 < 200）26。
double fushiCoverBlockRadius(FushiCoverBlockSize size, double height) =>
    size == FushiCoverBlockSize.half || height < 200 ? 26 : 30;

/// 色块的外形：与色块本身同一套外壳形状（[shellShape]：半径 ×
/// [kShellSmoothRadiusScale] 的超椭圆），半径按**实际绘制高度**取
/// [fushiCoverBlockRadius]。卡壳（`shelfCoverCard(shape: ...)` → `FushiCard`）的
/// 卡面 / 水波 / 按压 / 焦点层用它，与里面的色块严丝合缝；构建时不必知道高度。
@immutable
class FushiCoverBlockBorder extends OutlinedBorder {
  const FushiCoverBlockBorder({required this.size, super.side});

  final FushiCoverBlockSize size;

  OutlinedBorder _resolve(Rect rect) => shellShape(
    BorderRadius.circular(fushiCoverBlockRadius(size, rect.height)),
    side: side,
  );

  @override
  FushiCoverBlockBorder copyWith({BorderSide? side}) =>
      FushiCoverBlockBorder(size: size, side: side ?? this.side);

  @override
  ShapeBorder scale(double t) =>
      FushiCoverBlockBorder(size: size, side: side.scale(t));

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      _resolve(rect).getInnerPath(rect, textDirection: textDirection);

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) =>
      _resolve(rect).getOuterPath(rect, textDirection: textDirection);

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) =>
      _resolve(rect).paint(canvas, rect, textDirection: textDirection);

  @override
  bool operator ==(Object other) =>
      other is FushiCoverBlockBorder &&
      other.size == size &&
      other.side == side;

  @override
  int get hashCode => Object.hash(size, side);
}

/// [size] 档色块的外形（见 [FushiCoverBlockBorder]）。
OutlinedBorder fushiCoverBlockShape(FushiCoverBlockSize size) =>
    FushiCoverBlockBorder(size: size);

/// 封面色块卡。见文件头。
class FushiCoverBlock extends StatefulWidget {
  const FushiCoverBlock({
    required this.title,
    required this.cover,
    required this.art,
    this.tintImage,
    this.size = FushiCoverBlockSize.regular,
    this.subtitle,
    this.leadingIcon,
    this.progress,
    this.hoverEnabled = true,
    this.backdrop,
    this.logo,
    this.eyebrow,
    this.overview,
    this.backdropAspectRatio,
    super.key,
  });

  /// 标题：前景标题与大字水印同一份。
  final String title;

  /// 背景图（设计稿 `.vb .bd`：无字横版背景 / 剧照）：按图片原比例铺在右侧
  /// （槽宽 = 块高 × [backdropAspectRatio]，靠右对齐，不从两侧裁），左缘渐隐进
  /// 色块，底部再压一层封面色渐变（`.shade`）。只在
  /// [FushiCoverBlockArt.portrait] 下生效：封面斜放在起始侧（`.vb .ps`），文字
  /// 排在封面右侧、压在背景图上。null = 结束侧只留色块底。
  final Widget? backdrop;

  /// 标题 logo（透明底 PNG，`.vb .lg`）：有就代替标题文字放在标题位，左下对齐、
  /// 按尺寸档限高；解码失败回落标题文字。语义标签仍是 [title]。
  final ImageProvider? logo;

  /// 文字区顶上的状态 chip（`.meta .chip`）。半高小块不画。
  final String? eyebrow;

  /// 概览行（`.vb.hero .ov`：类型 / 评分）。只在主推大块画。
  final String? overview;

  /// 背景图的宽高比；null = 从 [backdrop]（横版摆法是 [cover]）取图源
  /// 解码后的真实比例，取不到时按 16:9。
  final double? backdropAspectRatio;

  /// 前景封面。为 null 时画按标题生成的封面（[FushiGeneratedCover]），色块底色也取
  /// 同一色相。
  final Widget? cover;
  final FushiCoverBlockArt art;

  /// 取色用的封面图源（与 [cover] 同源）；null = 中性色。
  final ImageProvider? tintImage;
  final FushiCoverBlockSize size;

  /// 副行（集数 / 歌手 · 年份…）。
  final String? subtitle;

  /// 副行前导图标。
  final IconData? leadingIcon;

  /// 进度 0–1；null = 不画进度条。
  final double? progress;

  /// false = 不响应悬停（卡片不可点时）。
  final bool hoverEnabled;

  @override
  State<FushiCoverBlock> createState() => _FushiCoverBlockState();
}

class _FushiCoverBlockState extends State<FushiCoverBlock>
    with TickerProviderStateMixin {
  /// 封面姿态：0 静止、1 悬停（弹簧可过冲）。
  late final AnimationController _pose = AnimationController.unbounded(
    vsync: this,
  );

  /// 水印沿阅读方向的横移（逻辑像素，正 = 往末端）。
  late final AnimationController _watermark = AnimationController.unbounded(
    vsync: this,
  );

  bool _hovered = false;

  @override
  void dispose() {
    _backdropProbe.stop();
    _coverProbe.stop();
    _pose.dispose();
    _watermark.dispose();
    super.dispose();
  }

  /// 背景图 + 左侧斜放封面并存（设计稿 `.vb` 有 `bd` 又有 `ps` 的形态）。墨水屏
  /// 不画照片背景（色块本身已是中性色）。
  bool get _hasBackdrop =>
      widget.backdrop != null &&
      widget.art == FushiCoverBlockArt.portrait &&
      !isEinkTheme(context);

  /// 画大字水印：有真封面（生成封面不算）。
  bool get _showWatermark => widget.cover != null;

  FushiSpringSpec _spec(FushiSpringSpec spec) =>
      fushiMotionEnabled(context) ? spec : spec.reduced;

  void _setHover(bool hovered) {
    if (!widget.hoverEnabled && hovered) return;
    if (hovered == _hovered) return;
    _hovered = hovered;
    _pose.fushiSpringTo(
      hovered ? 1 : 0,
      _spec(hovered ? kFushiCoverBlockHoverSpring : kFushiCoverBlockRestSpring),
    );
    // 水印装在盒子里，只轻移一点，不滑出盒子被色块裁成半个字。
    _watermark.fushiSpringTo(
      hovered ? 6 : 0,
      _spec(kFushiCoverBlockWatermarkSpring),
    );
  }

  @override
  void didUpdateWidget(FushiCoverBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.hoverEnabled && _hovered) _setHover(false);
    _resolveTint();
    _resolveImageAspect();
  }

  void _onHover(PointerEvent event) {
    if (event.kind != PointerDeviceKind.mouse) return;
    _setHover(true);
  }

  /// 封面取色（[coverColorSchemeCache]，与「继续」取色卡同一份缓存）。不经
  /// [FushiCoverTint]：它在 Apple 设计系统下恒给 null，而色块在两套设计系统下都
  /// 要取封面色；只有墨水屏不取色（中性色）。
  ColorScheme? _scheme;
  ImageProvider? _tintFor;
  Brightness? _tintBrightness;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolveTint();
    _resolveImageAspect();
  }

  void _resolveTint() {
    final ImageProvider? image = isEinkTheme(context) ? null : widget.tintImage;
    final Brightness brightness = Theme.of(context).brightness;
    if (image == _tintFor && brightness == _tintBrightness) return;
    _tintFor = image;
    _tintBrightness = brightness;
    if (image == null) {
      _scheme = null;
      return;
    }
    // 换了封面：先取缓存里的（没有就 null = 中性色），不留上一张的配色。
    _scheme = coverColorSchemeCache.peek(image, brightness);
    if (_scheme != null) return;
    coverColorSchemeCache.resolve(image, brightness).then((ColorScheme? s) {
      if (!mounted || _tintFor != image || _tintBrightness != brightness) {
        return;
      }
      setState(() => _scheme = s);
    });
  }

  // ---- 图片的真实宽高比：横版背景图（V1：槽宽按原比例，不从两侧裁）与前景
  // 封面（封面槽按封面原比例定宽，fitHeight 铺满不裁、不露衬底） ----

  late final FushiImageAspectProbe _backdropProbe = FushiImageAspectProbe(
    _onAspect,
  );
  late final FushiImageAspectProbe _coverProbe = FushiImageAspectProbe(
    _onAspect,
  );

  void _onAspect() {
    if (mounted) setState(() {});
  }

  /// 背景槽里那张图的图源：背景图 + 海报摆法取 [FushiCoverBlock.backdrop]，
  /// 横版摆法取封面；只认 `Image` / `FadeInImage`（[fushiCoverImageOf]）。
  ImageProvider? _backdropImage() {
    final Widget? source = _hasBackdrop
        ? widget.backdrop
        : (widget.art == FushiCoverBlockArt.landscape ? widget.cover : null);
    return source == null ? null : fushiCoverImageOf(source);
  }

  /// 背景槽按图源探比例：调用方显式给了比例就不探。
  ImageProvider? _aspectSource() =>
      widget.backdropAspectRatio != null ? null : _backdropImage();

  /// 背景图里的主体位置（[backdropSubjectCache]）；null = 没有清楚的主体，背景图
  /// 按原样靠结束侧铺。
  BackdropSubject? _subject;
  ImageProvider? _subjectFor;

  /// 主体位置还没算出来：背景图先不显示（[_revealBackdrop]），算出来再淡入到
  /// 最终位置，不先按原摆法画一两帧再跳过去。分析要等的就是这张图解码，所以
  /// 只比原来晚一两帧出现；缓存里有的（第二次起）直接显示。
  bool _subjectPending = false;

  void _resolveSubject() {
    final ImageProvider? image = _backdropImage();
    if (image == _subjectFor) return;
    _subjectFor = image;
    // 换了图：先取缓存里的，不留上一张的位置。
    _subject = image == null ? null : backdropSubjectCache.peek(image);
    _subjectPending = image != null && !backdropSubjectCache.isResolved(image);
    if (!_subjectPending) return;
    backdropSubjectCache.resolve(image!).then((BackdropSubject? s) {
      if (!mounted || _subjectFor != image) return;
      setState(() {
        _subject = s;
        _subjectPending = false;
      });
    });
  }

  /// 背景图在主体位置算出来之前透明，之后淡入（见 [_subjectPending]）。
  Widget _revealBackdrop(Widget child) => AnimatedOpacity(
    opacity: _subjectPending ? 0 : 1,
    duration: fushiMotionDuration(context, FushiMotion.medium),
    curve: FushiMotion.standard,
    child: child,
  );

  /// 前景封面槽（海报 / 书封）按比例定宽用的图源。横版摆法的封面是背景剧照，不探。
  ImageProvider? _coverAspectSource() {
    final Widget? cover = widget.cover;
    if (cover == null || widget.art == FushiCoverBlockArt.landscape) {
      return null;
    }
    return fushiCoverImageOf(cover);
  }

  void _resolveImageAspect() {
    final ImageConfiguration config = createLocalImageConfiguration(context);
    _backdropProbe.track(_aspectSource(), config);
    _coverProbe.track(_coverAspectSource(), config);
    _resolveSubject();
  }

  /// 背景槽用的宽高比：调用方显式给的 → 解码出的 → 16:9。
  double get _backdropAspect =>
      widget.backdropAspectRatio ?? _backdropProbe.aspect ?? 16 / 9;

  /// 前景封面的真实宽高比（夹在 [kFushiCoverBlockCoverAspectMin] /
  /// [kFushiCoverBlockCoverAspectMax] 内）；null = 还没解出 / 取不到图源，
  /// 几何用各摆法的默认比例。
  double? get _coverAspect => _coverProbe.aspect
      ?.clamp(kFushiCoverBlockCoverAspectMin, kFushiCoverBlockCoverAspectMax)
      .toDouble();

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    // 没封面也没取色图：底色取生成封面同一色相（墨水屏仍是中性色）。
    final FushiCoverBlockColors colors =
        _scheme == null && widget.cover == null && !isEinkTheme(context)
        ? FushiCoverBlockColors.fromHue(
            theme,
            fushiGeneratedCoverHue(widget.title),
          )
        : FushiCoverBlockColors.resolve(theme, _scheme);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final Size size = constraints.biggest;
        return MouseRegion(
          opaque: false,
          onEnter: (PointerEnterEvent e) => _onHover(e),
          onHover: (PointerHoverEvent e) => _onHover(e),
          onExit: (_) => _setHover(false),
          child: _buildBlock(context, theme, colors, size),
        );
      },
    );
  }

  Widget _buildBlock(
    BuildContext context,
    ThemeData theme,
    FushiCoverBlockColors colors,
    Size size,
  ) {
    final double radius = fushiCoverBlockRadius(widget.size, size.height);
    final BorderRadius borderRadius = BorderRadius.circular(radius);
    final TextDirection direction = Directionality.of(context);
    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: shellShape(borderRadius),
        color: colors.container,
        shadows: fushiCoverBlockShadows(widget.size),
      ),
      child: ShellClip(
        radius: borderRadius,
        child: Stack(
          clipBehavior: Clip.hardEdge,
          children: _buildCoverBlock(context, colors, size, direction),
        ),
      ),
    );
  }

  /// 水印 → 封面 / 背景图 → 文字区。
  List<Widget> _buildCoverBlock(
    BuildContext context,
    FushiCoverBlockColors colors,
    Size size,
    TextDirection direction,
  ) {
    // 几何一律按 LTR（封面在左 / 在右与设计稿一致）算，RTL 整体水平镜像。图本身
    // 不镜像，所以主体位置先镜像进 LTR 坐标，镜像回来后正好落在 RTL 的空处。
    final BackdropSubject? ltrSubject = direction == TextDirection.rtl
        ? _subject?.mirrored
        : _subject;
    final _BlockGeometry ltrGeo = _BlockGeometry.of(
      widget.art,
      widget.size,
      size,
      backdropAspect: _backdropAspect,
      coverAspect: _coverAspect,
      backdropSubject: ltrSubject,
    );
    final _BlockGeometry geo = direction == TextDirection.rtl
        ? ltrGeo.mirrored(size.width)
        : ltrGeo;
    return <Widget>[
      if (_showWatermark) _buildWatermark(colors, size, ltrGeo.text, direction),
      ..._buildArt(context, colors, geo, direction),
      _buildText(context, colors, size, geo.text, geo.titleLines),
    ];
  }

  /// 文字区（标题 / 副行 / 进度 / chip 等，[_BlockText]）。
  Widget _buildText(
    BuildContext context,
    FushiCoverBlockColors colors,
    Size size,
    Rect rect,
    int titleLines,
  ) => Positioned.fromRect(
    rect: rect,
    child: _BlockText(
      title: widget.title,
      subtitle: widget.subtitle,
      leadingIcon: widget.leadingIcon,
      progress: widget.progress,
      colors: colors,
      size: widget.size,
      titleLines: titleLines,
      // logo 一律进固定标题槽（半高档 40 高，与两行标题文字同高），放不下时先丢
      // 次要行，不会压到副行 / 进度上。
      logo: isEinkTheme(context) ? null : widget.logo,
      // 海报元数据层（有 logo 或背景图）的标题走固定标题槽：有没有 logo、
      // logo 横长还是偏方，标题区都一样大（2026-11-21 用户拍板）。半高卡没有
      // logo 时仍按剩余高度排两行标题文字。
      titleSlot: widget.size == FushiCoverBlockSize.half
          ? widget.logo != null && !isEinkTheme(context)
          : widget.logo != null || widget.backdrop != null,
      eyebrow: widget.eyebrow,
      overview: widget.overview,
      // 窄窗：普通块 184、主推大块不足 260，标题与 logo 换小一号（设计稿
      // `.phone` 那组规则）。
      compact:
          size.height < 200 ||
          (widget.size == FushiCoverBlockSize.hero && size.height < 260),
    ),
  );

  /// 大字水印：纯装饰，不进语义、不参与命中。装在文字区上半的盒子里
  /// （[FushiFitTitle]：整段标题取放得下的最大字号、可换行、完整显示），连最小
  /// 字号都放不下就不画——不再出血裁成半个字（设计稿 G2）。[ltrText] 是未镜像的
  /// 文字区，盒子按 LTR 量出来再镜像。
  Widget _buildWatermark(
    FushiCoverBlockColors colors,
    Size size,
    Rect ltrText,
    TextDirection direction,
  ) {
    final double h = size.height;
    final Rect ltrBox = Rect.fromLTRB(
      ltrText.left,
      h * 0.05,
      ltrText.right,
      h * 0.62,
    );
    final Rect box = direction == TextDirection.rtl
        ? _mirrorRect(ltrBox, size.width)
        : ltrBox;
    return Positioned.fromRect(
      rect: box,
      child: FushiFitTitle(
        text: widget.title,
        color: colors.accent.withValues(alpha: colors.watermarkOpacity),
        maxSize: h * 0.5,
        minSize: math.max(22, h * 0.12),
        align: FushiFitTitleAlign.top,
        shift: _watermark,
        direction: direction,
      ),
    );
  }

  List<Widget> _buildArt(
    BuildContext context,
    FushiCoverBlockColors colors,
    _BlockGeometry geo,
    TextDirection direction,
  ) {
    final Widget cover =
        widget.cover ?? FushiGeneratedCover(title: widget.title);
    switch (widget.art) {
      case FushiCoverBlockArt.portrait:
        // 背景图在结束侧（slots[0]），封面斜放在起始侧（slots[1]）压在背景图与
        // 大字上；没有背景图时结束侧只留色块底。
        return <Widget>[
          if (_hasBackdrop) ...<Widget>[
            _posed(
              geo.slots.first,
              _revealBackdrop(_fadedBackdrop(widget.backdrop!, direction, geo)),
            ),
            _shade(colors),
          ],
          _posed(
            geo.slots[1],
            _CoverCard(radius: geo.coverRadius, child: cover),
          ),
        ];
      case FushiCoverBlockArt.landscape:
        return <Widget>[
          _posed(
            geo.slots.first,
            _revealBackdrop(_fadedBackdrop(cover, direction, geo)),
          ),
          _shade(colors),
        ];
      case FushiCoverBlockArt.book || FushiCoverBlockArt.square:
        return <Widget>[
          _posed(
            geo.slots.first,
            _CoverCard(radius: geo.coverRadius, child: cover),
          ),
        ];
    }
  }

  /// 横版背景图：起始缘（LTR 左 / RTL 右）渐隐进色块。图按原比例铺满槽、不裁，
  /// 渐隐从槽在色块里**露出来的**起始缘起，走露出段的 45% 到全显
  /// （[_BlockGeometry.backdropFadeStart] / [_BlockGeometry.backdropFadeEnd]）。
  Widget _fadedBackdrop(
    Widget image,
    TextDirection direction,
    _BlockGeometry geo,
  ) => ShaderMask(
    blendMode: BlendMode.dstIn,
    shaderCallback: (Rect r) => LinearGradient(
      begin: AlignmentDirectional.centerStart,
      end: AlignmentDirectional.centerEnd,
      colors: const <Color>[Color(0x00000000), Color(0xFF000000)],
      stops: <double>[geo.backdropFadeStart, geo.backdropFadeEnd],
    ).createShader(r, textDirection: direction),
    child: SizedBox.expand(child: image),
  );

  /// 自下而上的封面色渐变（`.vb .shade`），让压在背景图上的文字可读。
  Widget _shade(FushiCoverBlockColors colors) => Positioned.fill(
    child: IgnorePointer(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.bottomCenter,
            end: Alignment.topCenter,
            // 设计稿是 94% → 56% 处全透明的直线；真实剧照比稿子里的图杂，两行
            // 标题那一带（自下 30%～45%）只剩三成遮罩、字压在画面上读不清，
            // 中段垫一个停靠点把它托住。
            colors: <Color>[
              colors.container.withValues(alpha: 0.94),
              colors.container.withValues(alpha: 0.74),
              colors.container.withValues(alpha: 0),
            ],
            stops: const <double>[0, 0.34, 0.68],
          ),
        ),
      ),
    ),
  );

  /// 按 [_pose] 在静止 / 悬停两个姿态间插值（弹簧过冲照样外推）。
  Widget _posed(_CoverSlot slot, Widget child) {
    return Positioned.fromRect(
      rect: slot.rect,
      child: IgnorePointer(
        child: AnimatedBuilder(
          animation: _pose,
          builder: (BuildContext context, Widget? child) {
            final double t = _pose.value;
            double lerp(double a, double b) => a + (b - a) * t;
            final double rotation = lerp(
              slot.rest.rotation,
              slot.hover.rotation,
            );
            final double scale = lerp(slot.rest.scale, slot.hover.scale);
            return Transform(
              alignment: slot.origin,
              transform: Matrix4.identity()
                ..translateByDouble(
                  lerp(slot.rest.dx, slot.hover.dx),
                  lerp(slot.rest.dy, slot.hover.dy),
                  0,
                  1,
                )
                ..rotateZ(rotation * math.pi / 180)
                ..scaleByDouble(scale, scale, 1, 1),
              child: child,
            );
          },
          child: child,
        ),
      ),
    );
  }
}

/// 一张封面的姿态：位移（逻辑像素）、旋转（度）、缩放。
@immutable
class _Pose {
  const _Pose({this.dx = 0, this.dy = 0, this.rotation = 0, this.scale = 1});

  final double dx;
  final double dy;
  final double rotation;
  final double scale;

  /// 水平镜像：横移与旋转都翻符号。
  _Pose mirrored() => _Pose(dx: -dx, dy: dy, rotation: -rotation, scale: scale);
}

@immutable
class _CoverSlot {
  const _CoverSlot({
    required this.rect,
    required this.rest,
    required this.hover,
    this.origin = Alignment.center,
  });

  final Rect rect;
  final _Pose rest;
  final _Pose hover;
  final Alignment origin;

  /// 在宽 [width] 的色块里水平镜像。
  _CoverSlot mirrored(double width) => _CoverSlot(
    rect: _mirrorRect(rect, width),
    rest: rest.mirrored(),
    hover: hover.mirrored(),
    origin: Alignment(-origin.x, origin.y),
  );
}

/// [rect] 在宽 [width] 的容器里水平镜像。
Rect _mirrorRect(Rect rect, double width) =>
    Rect.fromLTRB(width - rect.right, rect.top, width - rect.left, rect.bottom);

/// 背景图 + 海报摆法里，斜放海报（静止 / 悬停姿态）的外接框离色块边缘的最小距离。
const double _kPosterEdgeMargin = 4;

/// 背景图里认出主体（[BackdropSubject]）时，主体重心要落到的位置（占色块宽，
/// 从起始侧量）：文字区从封面后起、左对齐排，结束侧那三成是色块里唯一不压字
/// 也不压封面的地方。
const double kFushiCoverBlockBackdropSubjectAnchor = 0.72;

/// 背景图起始缘渐隐的长度占**露在色块里那段**图宽的比例。
const double _kBackdropFadeShare = 0.45;

/// 横版背景图槽在宽 [width]、高 [height] 的色块里的位置（按 LTR 算）。
///
/// 图按原比例 [aspect] 铺满整高（槽宽 = 高 × 比例，不从上下裁）。默认靠结束侧
/// 铺：结束缘贴色块结束缘，槽比色块宽时起始段落在块外。认出主体时把图往结束侧
/// 挪，让主体重心落到 [kFushiCoverBlockBackdropSubjectAnchor]，代价是裁掉图的
/// 结束段；但只挪不缩：
/// - 结束缘永远盖住色块结束缘（不露出槽外的色块底）——所以只会往结束侧挪，主体
///   本来就在结束侧的图不动；
/// - 主体右缘（[BackdropSubject.end]）不出色块。
///
/// [fadeStart] / [fadeEnd] 是起始缘渐隐的起止（占槽宽的比例）：从槽在色块里
/// **露出来的**起始缘起，走露出段的 [_kBackdropFadeShare]。
@visibleForTesting
({Rect rect, double fadeStart, double fadeEnd})
fushiCoverBlockBackdropPlacement(
  double width,
  double height,
  double aspect, {
  BackdropSubject? subject,
}) {
  final double sw = height * (aspect > 0 ? aspect : 16 / 9);
  double left = width - sw;
  if (subject != null) {
    final double wanted =
        width * kFushiCoverBlockBackdropSubjectAnchor - subject.center * sw;
    final double keepSubject = width - subject.end * sw;
    left = math.max(left, math.min(wanted, keepSubject));
  }
  final double shownLeft = math.max(left, 0);
  final double shownRight = math.min(left + sw, width);
  final double fadeStart = (shownLeft - left) / sw;
  return (
    rect: Rect.fromLTWH(left, 0, sw, height),
    fadeStart: fadeStart,
    fadeEnd:
        fadeStart +
        math.max(0.0, shownRight - shownLeft) * _kBackdropFadeShare / sw,
  );
}

/// [slot] 按姿态 [pose] 变换（绕 [_CoverSlot.origin] 旋转 / 缩放、再平移，与
/// `_posed` 的 [Transform] 同一算式）后四个角的外接框。
Rect _poseBounds(_CoverSlot slot, _Pose pose) {
  final Rect r = slot.rect;
  final Offset o = slot.origin.withinRect(r);
  final double theta = pose.rotation * math.pi / 180;
  final double c = math.cos(theta);
  final double sn = math.sin(theta);
  double l = double.infinity;
  double t = double.infinity;
  double rt = -double.infinity;
  double b = -double.infinity;
  for (final Offset p in <Offset>[
    r.topLeft,
    r.topRight,
    r.bottomLeft,
    r.bottomRight,
  ]) {
    final double x = (p.dx - o.dx) * pose.scale;
    final double y = (p.dy - o.dy) * pose.scale;
    final double px = o.dx + pose.dx + x * c - y * sn;
    final double py = o.dy + pose.dy + x * sn + y * c;
    l = math.min(l, px);
    t = math.min(t, py);
    rt = math.max(rt, px);
    b = math.max(b, py);
  }
  return Rect.fromLTRB(l, t, rt, b);
}

/// 一个槽在静止与悬停两个姿态下的总外接框。
Rect _slotBounds(_CoverSlot slot) =>
    _poseBounds(slot, slot.rest).expandToInclude(_poseBounds(slot, slot.hover));

/// 各摆法的几何（设计稿 `.vb` / `.bk` / `.ab` 换算）。
@immutable
class _BlockGeometry {
  const _BlockGeometry({
    required this.slots,
    required this.text,
    required this.coverRadius,
    required this.titleLines,
    this.backdropFadeStart = 0,
    this.backdropFadeEnd = _kBackdropFadeShare,
  });

  /// 横版背景图槽（V1）：位置见 [fushiCoverBlockBackdropPlacement]（按原比例铺满
  /// 整高，默认靠右，认出主体时往右挪到主体落进空处）。悬停只以右缘为轴放大，
  /// 不横移——横移会把右缘拉进来、露出槽外的色块底。
  static (_CoverSlot, double, double) _backdropSlot(
    double w,
    double h,
    double aspect,
    BackdropSubject? subject,
  ) {
    final ({Rect rect, double fadeStart, double fadeEnd}) placed =
        fushiCoverBlockBackdropPlacement(w, h, aspect, subject: subject);
    return (
      _CoverSlot(
        rect: placed.rect,
        rest: const _Pose(),
        hover: const _Pose(scale: 1.06),
        origin: Alignment.centerRight,
      ),
      placed.fadeStart,
      placed.fadeEnd,
    );
  }

  factory _BlockGeometry.of(
    FushiCoverBlockArt art,
    FushiCoverBlockSize size,
    Size box, {
    double backdropAspect = 16 / 9,
    double? coverAspect,
    BackdropSubject? backdropSubject,
  }) {
    final double w = box.width;
    final double h = box.height;
    final bool half = size == FushiCoverBlockSize.half;
    final bool hero = size == FushiCoverBlockSize.hero;
    final double pad = half ? 12 : 20;
    switch (art) {
      case FushiCoverBlockArt.portrait:
        return _BlockGeometry.poster(
          size,
          box,
          backdropAspect,
          coverAspect: coverAspect,
          backdropSubject: backdropSubject,
        );
      case FushiCoverBlockArt.landscape:
        // 横版剧照：按原比例靠右铺满整高，左缘渐隐；文字压在底部压暗上。
        final (_CoverSlot slot, double fade, double fadeEnd) = _backdropSlot(
          w,
          h,
          backdropAspect,
          backdropSubject,
        );
        return _BlockGeometry(
          slots: <_CoverSlot>[slot],
          text: Rect.fromLTRB(pad + 2, pad, w - pad, h - (half ? 10 : 16)),
          coverRadius: 0,
          titleLines: 2,
          backdropFadeStart: fade,
          backdropFadeEnd: fadeEnd,
        );
      case FushiCoverBlockArt.book:
        // 书：起始侧斜放的书封（设计稿 `.bk`），右侧文字。
        final double top0 = half ? 12 : 20;
        final double left0 = half ? 18 : (hero ? 34 : 26);
        final double maxW = w * (hero ? 0.38 : 0.44);
        // 书封槽按真实比例定宽（fitHeight 铺满、不裁不露衬底）；解出前按书封默认
        // 比例。
        _CoverSlot slotAt(double left, double top, double ch) => _CoverSlot(
          rect: Rect.fromLTWH(
            left + maxW * 0.08,
            top,
            math.min(ch * (coverAspect ?? kShelfBookCoverAspectRatio), maxW),
            ch,
          ),
          rest: const _Pose(rotation: -5),
          hover: const _Pose(rotation: -10, dy: -6, scale: 1.03),
          origin: Alignment.bottomCenter,
        );
        // 书封绕底边中点斜放，转角让封面的角探出槽外：块越高、书封越高，探出越多，
        // 角会被色块圆角裁掉（反馈 ONOhm9EOY3）。静止与悬停两个姿态的外接框都要落在
        // 色块里（离边 [_kPosterEdgeMargin]，同海报摆法）：高或宽放不下就按比例缩
        // 书封，再整体平移进来。
        double ch = h - top0 * 2;
        double top = top0;
        double left = left0;
        final double roomH = h - _kPosterEdgeMargin * 2;
        final double roomW = w - _kPosterEdgeMargin * 2;
        for (int pass = 0; pass < 8; pass++) {
          final Rect span = _slotBounds(slotAt(left, top, ch));
          final double k = math.min(roomH / span.height, roomW / span.width);
          if (k >= 1 - 1e-4) break;
          ch *= k;
        }
        final Rect bounds = _slotBounds(slotAt(left, top, ch));
        if (bounds.top < _kPosterEdgeMargin) {
          top += _kPosterEdgeMargin - bounds.top;
        } else if (bounds.bottom > h - _kPosterEdgeMargin) {
          top -= bounds.bottom - (h - _kPosterEdgeMargin);
        }
        if (bounds.left < _kPosterEdgeMargin) {
          left += _kPosterEdgeMargin - bounds.left;
        } else if (bounds.right > w - _kPosterEdgeMargin) {
          left -= bounds.right - (w - _kPosterEdgeMargin);
        }
        final _CoverSlot slot = slotAt(left, top, ch);
        // 半高小块的书封受块高限制很窄，按行宽比例定文字起点会在封面与书名之间
        // 空出一大块：文字紧跟封面。
        final double textLeft = half
            ? slot.rect.right + 16
            : math.max(w * (hero ? 0.44 : 0.53), slot.rect.right + 14);
        return _BlockGeometry(
          slots: <_CoverSlot>[slot],
          text: Rect.fromLTRB(
            math.min(textLeft, w - 80),
            half ? 10 : 18,
            w - pad,
            h - (half ? 12 : 16),
          ),
          coverRadius: 10,
          titleLines: half ? 2 : 3,
        );
      case FushiCoverBlockArt.square:
        // 专辑：起始侧方形封面（设计稿 `.ab .cv`），右侧文字。封面边长另限在块宽
        // 的 0.42 以内并垂直居中：普通块（约 470 × 280）按块高给封面会占掉近一半
        // 宽度，长专辑名只剩两三个词就被截断（2026-11-21 音乐页重做实测）。
        final double s = math.min(h - (half ? 24 : 40), w * 0.42);
        final double left = half ? 12 : 20;
        return _BlockGeometry(
          slots: <_CoverSlot>[
            _CoverSlot(
              rect: Rect.fromLTWH(left, (h - s) / 2, s, s),
              rest: const _Pose(rotation: -5),
              hover: const _Pose(rotation: -9, scale: 1.04),
            ),
          ],
          text: Rect.fromLTRB(
            math.min(left + s + 24, w - 80),
            half ? 12 : 22,
            w - (half ? 12 : 18),
            h - (half ? 10 : 14),
          ),
          coverRadius: 14,
          titleLines: half ? 2 : 3,
        );
    }
  }

  /// 起始侧封面 + 结束侧背景图（设计稿 `.vb` 的 `ps` + `bd`；没有背景图时封面几何
  /// 不变）：slots[0] = 右侧按原比例铺的背景图（[_backdropSlot]：槽宽 = 块高 ×
  /// [aspect]，悬停以右缘为轴只放大 1.06），slots[1] = 左侧封面（`r:-5` / `r:-10;x:-3;y:-3;s:1.04`）：槽宽 = 槽高 × 封面真实
  /// 比例 [coverAspect]（解出前 2:3）。封面图按 fitHeight 铺，槽比图窄就从两侧
  /// 裁、比图宽就露衬底，所以槽必须跟图同比例——漫画 / 轻小说封面多在
  /// 0.64～0.70，固定 2:3 会把竖排书名所在的左右边裁掉。文字从封面右侧起
  /// （`left: 16 + 封面宽 + 22`），压在背景图上。
  factory _BlockGeometry.poster(
    FushiCoverBlockSize size,
    Size box,
    double aspect, {
    double? coverAspect,
    BackdropSubject? backdropSubject,
  }) {
    final double w = box.width;
    final double h = box.height;
    final bool half = size == FushiCoverBlockSize.half;
    final bool compact = !half && h < 200;
    final double inset = half ? 10 : (compact ? 12 : 16);
    final double a = coverAspect ?? 2 / 3;
    const _Pose rest = _Pose(rotation: -5);
    const _Pose hover = _Pose(rotation: -10, dx: -3, dy: -3, scale: 1.04);
    // 斜放的海报绕中心转 θ、放大 s、再平移 (dx, dy) 后，外接框半高 =
    // s·(pw·|sinθ| + ph·|cosθ|)/2、半宽 = s·(pw·|cosθ| + ph·|sinθ|)/2。静止与
    // 悬停两个姿态都要整张落在色块里（离边 [_kPosterEdgeMargin]）：色块有大圆角
    // 并裁切，越界的那角 / 那条边会被裁掉（2026-11-16 用户截图：悬停时海报左上
    // 角探出色块、被圆角吃掉）。海报高取设计高（上下各让 inset）与两个姿态
    // 放得下的高里较小者，垂直居中；左缘取设计位与两个姿态不越左缘的位里较大者。
    double halfH(_Pose pose, double ph) {
      final double t = pose.rotation.abs() * math.pi / 180;
      return pose.scale * ph * (a * math.sin(t) + math.cos(t)) / 2;
    }

    double halfW(_Pose pose, double ph) {
      final double t = pose.rotation.abs() * math.pi / 180;
      return pose.scale * ph * (a * math.cos(t) + math.sin(t)) / 2;
    }

    double ph = h - inset * 2;
    for (final _Pose pose in const <_Pose>[rest, hover]) {
      // halfH 对 ph 线性：halfH(pose, ph) + |dy| ≤ h/2 − margin。
      final double room = h / 2 - _kPosterEdgeMargin - pose.dy.abs();
      ph = math.min(ph, room / halfH(pose, 1));
    }
    final double pw = ph * a;
    double left = half ? 12 : inset;
    for (final _Pose pose in const <_Pose>[rest, hover]) {
      // 中心 x = left + pw/2；外接框左缘 = 中心 + dx − halfW ≥ margin。
      left = math.max(
        left,
        _kPosterEdgeMargin - pose.dx + halfW(pose, ph) - pw / 2,
      );
    }
    final Rect poster = Rect.fromLTWH(left, (h - ph) / 2, pw, ph);
    final (_CoverSlot backdrop, double fade, double fadeEnd) = _backdropSlot(
      w,
      h,
      aspect,
      backdropSubject,
    );
    return _BlockGeometry(
      backdropFadeStart: fade,
      backdropFadeEnd: fadeEnd,
      slots: <_CoverSlot>[
        backdrop,
        _CoverSlot(rect: poster, rest: rest, hover: hover),
      ],
      text: Rect.fromLTRB(
        math.min(poster.right + 22, w - 80),
        half ? 10 : 16,
        w - (half ? 12 : 18),
        h - (half ? 12 : 16),
      ),
      coverRadius: half ? 10 : (compact ? 13 : 16),
      titleLines: 2,
    );
  }

  /// RTL 用：整块在宽 [width] 里水平镜像（封面换到另一侧、姿态反向）。
  _BlockGeometry mirrored(double width) => _BlockGeometry(
    slots: <_CoverSlot>[
      for (final _CoverSlot slot in slots) slot.mirrored(width),
    ],
    text: _mirrorRect(text, width),
    coverRadius: coverRadius,
    titleLines: titleLines,
    backdropFadeStart: backdropFadeStart,
    backdropFadeEnd: backdropFadeEnd,
  );

  /// 图槽：海报摆法是 [背景图, 封面]，其余只有一个。
  final List<_CoverSlot> slots;
  final Rect text;
  final double coverRadius;
  final int titleLines;

  /// 横版背景图渐隐的起点 / 全显点（占槽宽的比例，见
  /// [fushiCoverBlockBackdropPlacement]）。
  final double backdropFadeStart;
  final double backdropFadeEnd;
}

/// 带投影、裁圆角的一张封面。卡壳挂了要模糊的 [ShelfCoverNsfw] 时封面图打模糊。
class _CoverCard extends StatelessWidget {
  const _CoverCard({required this.radius, required this.child});

  final double radius;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final BorderRadius r = BorderRadius.circular(radius);
    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: shellShape(r),
        shadows: const <BoxShadow>[
          BoxShadow(
            color: Color(0x80000000),
            offset: Offset(0, 12),
            blurRadius: 28,
          ),
        ],
      ),
      child: ShellClip(
        radius: r,
        child: SizedBox.expand(
          child: ColoredBox(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: NsfwCoverBlur(
              blur: ShelfCoverNsfw.blurOf(context),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

/// 前景文字区（设计稿 `.vb .meta`），底对齐，自上而下：状态 chip → logo 或标题 →
/// 副行 → 概览 → 进度条。
///
/// 放不下时按优先级整行丢（概览 → 状态 chip → 副行），标题至少留一行、进度条恒在；
/// 剩下的高度全给标题（多行 / logo 放大到上限）。状态 chip 半高小块不画，概览只在
/// 主推大块画。
class _BlockText extends StatelessWidget {
  const _BlockText({
    required this.title,
    required this.subtitle,
    required this.leadingIcon,
    required this.progress,
    required this.colors,
    required this.size,
    required this.titleLines,
    required this.logo,
    required this.titleSlot,
    required this.eyebrow,
    required this.overview,
    required this.compact,
  });

  final String title;
  final String? subtitle;
  final IconData? leadingIcon;
  final double? progress;
  final FushiCoverBlockColors colors;
  final FushiCoverBlockSize size;
  final int titleLines;
  final ImageProvider? logo;

  /// 标题占固定标题槽（[FushiTitleSlot] / [FushiLogoTitle] 同高）。
  final bool titleSlot;
  final String? eyebrow;
  final String? overview;

  /// 窄窗档：标题与 logo 换小一号。
  final bool compact;

  static bool _has(String? s) => s != null && s.isNotEmpty;

  @override
  Widget build(BuildContext context) {
    final TextScaler scaler = MediaQuery.textScalerOf(context);
    final bool half = size == FushiCoverBlockSize.half;
    final bool hero = size == FushiCoverBlockSize.hero;
    final double titleSize = switch (size) {
      FushiCoverBlockSize.hero => compact ? 24 : 28,
      FushiCoverBlockSize.regular => compact ? 17 : 20,
      FushiCoverBlockSize.half => 16,
    };
    final double logoMaxHeight = fushiCoverBlockLogoMaxHeight(
      size,
      compact: compact,
    );
    final double subSize = half ? 11.5 : 12.5;
    final double gap = half ? 4 : (hero ? 10 : 7);
    final double? value = progress?.clamp(0.0, 1.0);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // 各行的估计高度（随文字缩放）。
        double textLine(double fontSize, double height) =>
            scaler.scale(fontSize) * height;
        final double chipHeight = textLine(11, 1.25) + 10;
        final double bottomHeight = value == null ? 0 : _kBlockProgressHeight;
        // 固定标题槽（有 logo 必走槽）：按槽高预算，空间不够先丢次要行——不然
        // 次要行按更小的估计留下来，Flexible 的标题被压得比槽矮，一排卡的槽高
        // 又错开。半高卡按标题行数留高（两行标题时先丢次要行，标题不被压成一行）。
        final double titleMin = titleSlot
            ? logoMaxHeight
            : textLine(titleSize, 1.15) * (half ? titleLines : 1);
        // 可丢的行，按丢弃顺序（先丢的在前）。
        final List<(String, double)> optional = <(String, double)>[
          if (hero && _has(overview)) ('overview', textLine(13, 1.4)),
          if (!half && _has(eyebrow)) ('eyebrow', chipHeight),
          if (_has(subtitle))
            ('subtitle', math.max(textLine(subSize, 1.25), 14)),
        ];
        double total(int dropped) {
          final int rows =
              1 + (bottomHeight > 0 ? 1 : 0) + optional.length - dropped;
          double sum = titleMin + bottomHeight;
          for (int i = dropped; i < optional.length; i++) {
            sum += optional[i].$2;
          }
          return sum + gap * (rows - 1);
        }

        int dropped = 0;
        while (dropped < optional.length &&
            total(dropped) > constraints.maxHeight) {
          dropped++;
        }
        final Set<String> shown = <String>{
          for (int i = dropped; i < optional.length; i++) optional[i].$1,
        };
        final TextStyle subStyle = TextStyle(
          fontSize: subSize,
          fontWeight: FontWeight.w700,
          height: 1.25,
          color: colors.onContainer.withValues(alpha: 0.85),
        );
        final TextStyle titleStyle = TextStyle(
          fontSize: titleSize,
          fontWeight: hero ? FontWeight.w900 : FontWeight.w800,
          height: 1.15,
          letterSpacing: hero ? -0.5 : 0,
          color: colors.onContainer,
        );
        return DefaultTextStyle.merge(
          style: TextStyle(color: colors.onContainer),
          child: IconTheme.merge(
            data: IconThemeData(color: colors.onContainer, size: 14),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.end,
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: gap,
              children: <Widget>[
                if (shown.contains('eyebrow'))
                  _BlockChip(label: eyebrow!, colors: colors),
                Flexible(
                  child: _BlockTitle(
                    title: title,
                    logo: logo,
                    style: titleStyle,
                    maxLines: titleLines,
                    logoMaxHeight: logoMaxHeight,
                    slotted: titleSlot,
                  ),
                ),
                if (shown.contains('subtitle'))
                  Row(
                    spacing: 4,
                    children: <Widget>[
                      if (leadingIcon != null)
                        Icon(leadingIcon, size: 14, color: colors.onContainer),
                      Flexible(
                        child: Text(
                          subtitle!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: subStyle,
                        ),
                      ),
                    ],
                  ),
                if (shown.contains('overview'))
                  Text(
                    overview!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: context.fushiType.bodySmall.fontSize,
                      fontWeight: FontWeight.w600,
                      height: 1.4,
                      color: colors.onContainer.withValues(alpha: 0.85),
                    ),
                  ),
                if (value != null) _BlockProgress(value: value, colors: colors),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 色块标题槽的档位高度（[fushiLogoSlotSize] / [FushiTitleSlot] 的槽高）：主推
/// 大块 84（窄窗 66）、普通块 64（窄窗 52）、半高小块 40。两行标题文字在各档都
/// 放得下。
double fushiCoverBlockLogoMaxHeight(
  FushiCoverBlockSize size, {
  required bool compact,
}) => switch (size) {
  FushiCoverBlockSize.hero => compact ? 66 : 84,
  FushiCoverBlockSize.regular => compact ? 52 : 64,
  FushiCoverBlockSize.half => 40,
};

/// 标题位：有 logo 画 logo（[FushiLogoTitle]：固定标题槽，解码失败回落文字），
/// 否则是标题文字——[slotted] 时占同一个槽（[FushiTitleSlot]，最多两行），不然按
/// 剩余高度定行数（最多 [maxLines] 行）。
class _BlockTitle extends StatelessWidget {
  const _BlockTitle({
    required this.title,
    required this.logo,
    required this.style,
    required this.maxLines,
    required this.logoMaxHeight,
    required this.slotted,
  });

  final String title;
  final ImageProvider? logo;
  final TextStyle style;
  final int maxLines;
  final double logoMaxHeight;
  final bool slotted;

  @override
  Widget build(BuildContext context) {
    final TextScaler scaler = MediaQuery.textScalerOf(context);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double lineHeight =
            scaler.scale(style.fontSize ?? 14) * (style.height ?? 1.15);
        final int lines = constraints.maxHeight.isFinite
            ? (constraints.maxHeight / lineHeight).floor().clamp(1, maxLines)
            : maxLines;
        final Widget text = slotted
            ? FushiTitleSlot(
                title: title,
                style: style,
                height: logoMaxHeight,
                maxLines: math.min(maxLines, 2),
              )
            : Text(
                title,
                maxLines: lines,
                overflow: TextOverflow.ellipsis,
                style: style,
              );
        final ImageProvider? image = logo;
        if (image == null) return text;
        return FushiLogoTitle(
          logo: image,
          title: title,
          maxHeight: logoMaxHeight,
          fallback: text,
        );
      },
    );
  }
}

/// 色块里的 chip（设计稿 `.chip`）：强调色底、色块色字。
class _BlockChip extends StatelessWidget {
  const _BlockChip({required this.label, required this.colors});

  final String label;
  final FushiCoverBlockColors colors;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: const StadiumBorder(),
        color: colors.accent,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: context.fushiType.labelSmall.fontSize,
            fontWeight: FontWeight.w800,
            height: 1.25,
            color: colors.container,
          ),
        ),
      ),
    );
  }
}

/// [_BlockProgress] 的高度。
const double _kBlockProgressHeight = 6;

/// 6px 圆头进度条：轨道 = 前景色 20%，填充 = 强调色。
class _BlockProgress extends StatelessWidget {
  const _BlockProgress({required this.value, required this.colors});

  final double value;
  final FushiCoverBlockColors colors;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(3),
      child: SizedBox(
        height: _kBlockProgressHeight,
        width: double.infinity,
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            ColoredBox(color: colors.onContainer.withValues(alpha: 0.2)),
            FractionallySizedBox(
              alignment: AlignmentDirectional.centerStart,
              widthFactor: value,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.accent,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
