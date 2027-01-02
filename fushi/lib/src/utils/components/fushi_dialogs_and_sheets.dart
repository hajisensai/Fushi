import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_compact_landscape.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_glass_surface.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart'
    show FushiDialogHeroIcon;
import 'package:fushi/src/utils/components/glass/fushi_glass_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:material_ui/material_ui.dart';

/// 窗口高度低于此值时 MD3 对话框头部收紧（见 [FushiModalSheetFrame]）。
const double _kMd3DialogHeaderCompactHeight = 480;

class FushiModalSheetFrame extends StatelessWidget {
  const FushiModalSheetFrame({
    required this.body,
    super.key,
    this.title,
    this.subtitle,
    this.leadingIcon,
    this.footer,
    this.maxHeightFactor,
    this.bodyPadding,
    this.footerPadding,
    this.scrollable = false,
  });

  final Widget body;
  final String? title;
  final String? subtitle;
  final IconData? leadingIcon;
  final Widget? footer;
  final double? maxHeightFactor;
  final EdgeInsetsGeometry? bodyPadding;
  final EdgeInsetsGeometry? footerPadding;
  final bool scrollable;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme colors = Theme.of(context).colorScheme;
    final bool glassDesign = usesAppleControls(context);
    // 放在对话框面板里（FushiDialogFrame 包了 [FushiDialogScope]）时按对话框
    // 规范排：底部动作区不再压分隔线；底部区包 [FushiDialogActionScope]，
    // Apple 下取消类文字按钮画成系统灰胶囊。作底部 sheet 用时维持原样。
    final bool inDialog = FushiDialogScope.of(context);
    // Apple 不画 leadingIcon、MD3 对话框里没标题时也不画，只剩图标时就没有头部。
    final bool hasHeader = (glassDesign || inDialog)
        ? (title != null || subtitle != null)
        : _hasHeader;
    final List<Widget> children = <Widget>[
      if (hasHeader) _buildHeader(context, tokens, colors),
      _buildBody(tokens),
      if (footer != null) ...<Widget>[
        // 弹层统一（2026-10-04）：MD3 sheet 底部动作区不压分隔线（墨水屏保留，
        // 它靠线分区），四周 24、动作靠右（MD3 规范）；Apple 维持细分隔线。
        if (inDialog || (!glassDesign && !isEinkTheme(context)))
          const SizedBox.shrink()
        else if (glassDesign)
          const FushiDividerControl(height: 1)
        else
          Divider(height: 1, thickness: 1, color: tokens.surfaces.outline),
        Padding(
          padding:
              footerPadding ??
              (inDialog || glassDesign
                  ? EdgeInsets.fromLTRB(
                      tokens.spacing.page,
                      scrollable ? tokens.spacing.gap : 0,
                      tokens.spacing.page,
                      tokens.spacing.page,
                    )
                  : const EdgeInsets.fromLTRB(24, 16, 24, 24)),
          child: FushiDialogActionScope(
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: footer!,
            ),
          ),
        ),
      ],
    ];

    final Widget sheet = SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
    final double? heightFactor = maxHeightFactor;
    if (heightFactor == null) return sheet;
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * heightFactor,
      ),
      child: sheet,
    );
  }

  bool get _hasHeader =>
      title != null || subtitle != null || leadingIcon != null;

  Widget _buildHeader(
    BuildContext context,
    FushiDesignTokens tokens,
    ColorScheme colors,
  ) {
    if (usesAppleControls(context)) return _buildAppleHeader(context, tokens);
    final bool inDialog = FushiDialogScope.of(context);
    if (inDialog) return _buildMd3DialogHeader(context, tokens, colors);
    final Widget text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (title != null)
          Text(
            title!,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: tokens.type.listTitle.copyWith(fontWeight: FontWeight.w600),
          ),
        if (subtitle != null)
          Padding(
            padding: EdgeInsets.only(top: tokens.spacing.gap / 2),
            child: Text(
              subtitle!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: tokens.type.listSubtitle,
            ),
          ),
      ],
    );

    // MD3 sheet 头部左右 24（2026-10-04 弹层统一，MD3 规范内边距）；顶部已有
    // 拖动条的 48 交互区，不再叠 24。
    return Padding(
      padding: EdgeInsets.fromLTRB(
        24,
        tokens.spacing.gap,
        24,
        tokens.spacing.gap,
      ),
      child: Row(
        children: <Widget>[
          // 2026-10-04：去掉 primaryContainer 彩色底块——几乎所有弹层头部都顶着
          // 一枚彩色方块，用户点名嫌丑。MD3 的 sheet 头部图标是无底单色
          // （onSurfaceVariant），只做标题前的语义提示。
          if (leadingIcon != null) ...<Widget>[
            FushiIcon(leadingIcon, color: colors.onSurfaceVariant, size: 20),
            SizedBox(width: tokens.spacing.gap + 4),
          ],
          Expanded(child: text),
        ],
      ),
    );
  }

  /// Apple 头部（macOS 26 sheet）：标题 15 / 17 semibold label 靠左，可选
  /// 一行 13 号 secondaryLabel 说明。[leadingIcon] 不画——左上角的彩色图标
  /// 方块是 MD3 的语汇，Apple 的 sheet 只有文字标题。
  Widget _buildAppleHeader(BuildContext context, FushiDesignTokens tokens) {
    final FushiAppleColors apple = appleColorsOf(context);
    final bool compact = fushiAppleCompact(context);
    final double macScale = fushiAppleMacScale(context);
    final TextTheme tt = Theme.of(context).textTheme;
    final double pad = compact ? 20 * macScale : 24;
    return Padding(
      padding: EdgeInsets.fromLTRB(pad, pad, pad, tokens.spacing.gap),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (title != null)
            Text(
              title!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: (tt.titleMedium ?? const TextStyle()).copyWith(
                fontSize: compact ? 15 * macScale : 17,
                fontWeight: FontWeight.w600,
                height: 1.3,
                letterSpacing: 0,
                color: apple.label,
              ),
            ),
          if (subtitle != null)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text(
                subtitle!,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: (tt.bodySmall ?? const TextStyle()).copyWith(
                  fontSize: 13,
                  height: 1.35,
                  color: apple.secondaryLabel,
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// MD3 对话框头部：有图标且有标题时按规范把单色图标（24，secondary，无底
  /// 块）居中放在标题上方、标题随之居中；没有标题时不单独画图标（孤零零的
  /// 图标压在左对齐正文上方只是噪音）。标题 22 w600 onSurface，说明 14
  /// onSurfaceVariant，四周 24。
  Widget _buildMd3DialogHeader(
    BuildContext context,
    FushiDesignTokens tokens,
    ColorScheme colors,
  ) {
    final TextTheme tt = Theme.of(context).textTheme;
    // 矮窗口（桌面小窗 / 横屏手机）里规范头部（24 内边距 + 两行 22 号标题 +
    // 图标）能吃掉近百像素，把正文挤到放不下自身控件而溢出。矮于阈值时收紧
    // 内边距、标题只留一行、不画居中图标，把高度让回正文。
    final bool compactHeight =
        MediaQuery.sizeOf(context).height < _kMd3DialogHeaderCompactHeight;
    final bool hero = !compactHeight && leadingIcon != null && title != null;
    final CrossAxisAlignment align = hero
        ? CrossAxisAlignment.center
        : CrossAxisAlignment.start;
    final TextAlign textAlign = hero ? TextAlign.center : TextAlign.start;
    return Padding(
      padding: compactHeight
          ? const EdgeInsets.fromLTRB(24, 16, 24, 8)
          : const EdgeInsets.fromLTRB(24, 24, 24, 16),
      child: Column(
        crossAxisAlignment: align,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (hero) ...<Widget>[
            // M3E：图标 hero 带形状库装饰底（9 瓣饼干 + secondaryContainer）。
            FushiDialogHeroIcon(icon: leadingIcon, size: 56),
            const SizedBox(height: 16),
          ],
          if (title != null)
            Text(
              title!,
              maxLines: compactHeight ? 1 : 2,
              overflow: TextOverflow.ellipsis,
              textAlign: textAlign,
              style: (tt.headlineSmall ?? const TextStyle()).copyWith(
                fontSize: 22,
                fontWeight: FontWeight.w600,
                height: 1.27,
                color: colors.onSurface,
              ),
            ),
          if (subtitle != null)
            Padding(
              padding: EdgeInsets.only(top: title != null ? 8 : 0),
              child: Text(
                subtitle!,
                maxLines: compactHeight ? 1 : 3,
                overflow: TextOverflow.ellipsis,
                textAlign: textAlign,
                style: (tt.bodyMedium ?? const TextStyle()).copyWith(
                  fontSize: 14,
                  height: 1.5,
                  color: colors.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildBody(FushiDesignTokens tokens) {
    final Widget padded = Padding(
      padding: bodyPadding ?? EdgeInsets.zero,
      child: body,
    );
    // The body is always [Flexible] so it is bounded by the sheet's height
    // constraint rather than overflowing the Column. The only difference is who
    // provides the scroll viewport: with [scrollable] the frame wraps it in a
    // SingleChildScrollView; without it the caller supplies its own scroller
    // (ListView/SingleChildScrollView) which then scrolls within the bound.
    // Returning a non-flexible body here let a caller-scroller take its full
    // intrinsic height and overflow on short screens (HBK-AUDIT, switch dialog).
    return Flexible(
      child: scrollable ? SingleChildScrollView(child: padded) : padded,
    );
  }
}

class FushiDialogFrame extends StatelessWidget {
  const FushiDialogFrame({
    required this.child,
    super.key,
    this.maxWidth = 420,
    this.maxHeightFactor = 0.82,
    this.insetPadding,
    this.padding = EdgeInsets.zero,
    this.scrollable = true,
  });

  final Widget child;
  final double maxWidth;
  final double maxHeightFactor;

  /// 对话框与屏幕边缘的留白。null = 按屏宽自适应（见 [_resolveInsetPadding]）。
  ///
  /// BUG-1184：此前默认硬编码 `horizontal: 40`。窄屏上这 80px 是纯损失——320dp 的
  /// 手机上对话框正文只剩 240px，再扣掉 [FushiModalSheetFrame] 的头部内边距和
  /// 52px 的图标徽标，标题只剩约 144px，于是几乎所有对话框标题都被省略成「…」。
  /// 40 这个值只对宽屏合理（且宽屏本来就被 [maxWidth] 420 兜住，边距几乎不起作用），
  /// 真正需要它自适应的恰恰是窄屏。少数已经手动传 `tokens.spacing.card` 绕开该默认
  /// 值的调用点即是佐证——现在默认值自己就做对了，不必每处再记得覆盖。
  final EdgeInsets? insetPadding;
  final EdgeInsetsGeometry padding;
  final bool scrollable;

  /// 屏幕越窄，边距越小：320dp 上取 16（与卡片内边距同级），随屏宽线性放大到宽屏
  /// 的 40 为止。用比例而非断点，避免在某个宽度上突然跳变。
  ///
  /// 横屏矮窗口（横屏手机）再经 [fushiCompactLandscapeInset] 收紧（含调用方显式传的
  /// 边距），把高度还给内容（拍板台 MANKlxTTpV）。
  EdgeInsets _resolveInsetPadding(Size screenSize) {
    final double screenWidth = screenSize.width;
    final EdgeInsets base =
        insetPadding ??
        EdgeInsets.symmetric(
          horizontal: screenWidth.isFinite
              ? (screenWidth * 0.05).clamp(16.0, 40.0)
              : 40.0,
          vertical: 24,
        );
    return fushiCompactLandscapeInset(screenSize, base);
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Size screenSize = MediaQuery.sizeOf(context);
    final double screenHeight = screenSize.height;
    final Widget padded = Padding(padding: padding, child: child);
    // 横屏矮窗口：宽度上限放宽、屏高比例封顶取消（见 fushi_compact_landscape.dart）。
    final Widget body = ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: fushiCompactLandscapeMaxWidth(screenSize, maxWidth),
        maxHeight:
            screenHeight *
            fushiCompactLandscapeHeightFraction(screenSize, maxHeightFactor),
      ),
      child: scrollable ? SingleChildScrollView(child: padded) : padded,
    );
    if (isGlassDesign(context)) {
      // Apple 设计系统：Dialog 只剩布局职责（insetPadding、键盘避让、语义），
      // 自身完全透明无阴影；表面是玻璃面板（圆角 24，见
      // [FushiAppleDialogPanel]），面板内是菜单式列表选中。
      return Dialog(
        clipBehavior: Clip.none,
        insetPadding: _resolveInsetPadding(screenSize),
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        shadowColor: Colors.transparent,
        elevation: 0,
        child: FushiAppleDialogPanel(radius: 24, child: body),
      );
    }
    // MD3：surfaceContainerHigh 面板（主题给）、圆角 28、无 tint；墨水屏下
    // 补一圈实描边（面板与背景同为白，边是唯一的边界）。毛玻璃：Dialog 自己
    // 的底色与 tint 让位，表面交给 FushiGlassSurface 画。面板内包
    // [FushiDialogScope]，列表行改用圆角选中高亮。
    final bool glass = glassMaterialOf(context) != FushiGlassMaterial.off;
    final bool eink = isEinkTheme(context);
    return Dialog(
      clipBehavior: Clip.antiAlias,
      insetPadding: _resolveInsetPadding(screenSize),
      shape: RoundedRectangleBorder(
        borderRadius: tokens.radii.dialogRadius,
        side: eink
            ? BorderSide(color: Theme.of(context).colorScheme.outline)
            : BorderSide.none,
      ),
      backgroundColor: glass ? Colors.transparent : null,
      surfaceTintColor: Colors.transparent,
      child: FushiDialogScope(
        child: glass
            ? FushiGlassSurface(
                borderRadius: tokens.radii.dialogRadius,
                child: body,
              )
            : body,
      ),
    );
  }
}
