// 可展开的长文：「展开」接在收起后的末行，不另占一行；展开时已有的文字一个不动。
//
// 排布与淡出移植自 mochi-compose（Apache-2.0，https://github.com/feice11/mochi-compose）
// 的 effect/content/ExpandableTextLayout.kt。
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:fushi/src/focus/fushi_focus_scroll.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_text_selection.dart';
import 'package:material_ui/material_ui.dart';

/// 简介、说明这类长文。收起时留 [collapsedLines] 行，末行淡出、接上「展开」；展开后
/// 「收起」接在最后一行末尾，放不下才换行。
///
/// 不可选的文字整段可点；[selectable] 的只有「展开 / 收起」可点。键盘 / 手柄焦点落在
/// 「展开 / 收起」上，切换后还在原处。
///
/// 三种设计系统同一份：只有文字，没有控件外观。墨水屏直接换、末行硬切不淡出。
class FushiExpandableText extends StatefulWidget {
  const FushiExpandableText(
    this.text, {
    super.key,
    this.style,
    this.collapsedLines = 3,
    this.minHiddenLines = 1,
    this.textAlign = TextAlign.start,
    this.selectable = false,
    this.initiallyExpanded = false,
    this.expandLabel,
    this.collapseLabel,
    this.textKey,
    this.toggleKey,
  }) : assert(collapsedLines >= 1),
       assert(minHiddenLines >= 1);

  final String text;
  final TextStyle? style;
  final int collapsedLines;

  /// 至少藏得住这么多行才折叠。
  final int minHiddenLines;
  final TextAlign textAlign;
  final bool selectable;
  final bool initiallyExpanded;

  /// null = 通用的「展开」「收起」。
  final String? expandLabel;
  final String? collapseLabel;
  final Key? textKey;
  final Key? toggleKey;

  @override
  State<FushiExpandableText> createState() => FushiExpandableTextState();
}

class FushiExpandableTextState extends State<FushiExpandableText>
    with SingleTickerProviderStateMixin {
  late final AnimationController _progress = AnimationController(
    vsync: this,
    value: widget.initiallyExpanded ? 1 : 0,
  );
  late bool _expanded = widget.initiallyExpanded;
  bool _pressed = false;
  bool _focused = false;

  bool get expanded => _expanded;

  @override
  void didUpdateWidget(FushiExpandableText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      _expanded = false;
      _progress.value = 0;
    }
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  void toggle() {
    setState(() => _expanded = !_expanded);
    final Duration time = fushiMotionDuration(context, FushiMotion.medium);
    if (time == Duration.zero) {
      _progress.value = _expanded ? 1 : 0;
    } else {
      _progress.animateTo(
        _expanded ? 1 : 0,
        duration: time,
        curve: FushiMotion.standard,
      );
    }
    if (!_expanded) {
      // 从长文末尾收起时开头可能在屏幕外，把留下的几行带回来。
      FushiFocusScroll.ensureVisible(
        context,
        duration: time,
        curve: FushiMotion.standard,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final TextStyle style = DefaultTextStyle.of(
      context,
    ).style.merge(widget.style);
    final Color accent = Theme.of(context).colorScheme.primary;
    final TextStyle labelStyle = style.copyWith(
      color: accent,
      fontWeight: FontWeight.w500,
      decoration: TextDecoration.none,
    );
    final String expand = widget.expandLabel ?? t.collection_expand;
    final String collapse = widget.collapseLabel ?? t.collection_collapse;
    final _BodyText bodyText = _BodyText(selectable: widget.selectable);
    final Widget body = widget.selectable
        ? FushiSelectableText(
            widget.text,
            key: widget.textKey,
            style: style,
            textAlign: widget.textAlign,
            cursorWidth: _BodyText._cursorWidth,
          )
        : Text(
            widget.text,
            key: widget.textKey,
            style: style,
            textAlign: widget.textAlign,
          );
    _Plan? planAt(double maxWidth) => _Plan.of(
      context,
      text: widget.text,
      bodyText: bodyText,
      style: style,
      labelStyle: labelStyle,
      expand: expand,
      collapse: collapse,
      textAlign: widget.textAlign,
      collapsedLines: widget.collapsedLines,
      minHiddenLines: widget.minHiddenLines,
      maxWidth: maxWidth,
    );
    Size textAt(double maxWidth) {
      final TextPainter p = bodyText.measure(
        context,
        widget.text,
        style,
        maxWidth: maxWidth,
      );
      final Size size = Size(p.width + bodyText.inset, p.height);
      p.dispose();
      return size;
    }

    final bool eink = isEinkTheme(context);
    // 高度跟着宽度走，只能在布局时排版；固有尺寸查询由外层回答，放进对话框才不崩。
    return _ExpandableIntrinsics(
      naturalWidth: () => textAt(double.infinity).width.ceilToDouble(),
      heightAt: (double width) => switch (planAt(width)) {
        final _Plan plan => plan.heightAt(_progress.value),
        null => textAt(width).height,
      },
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final _Plan? plan = planAt(constraints.maxWidth);
          if (plan == null) return body;
          return AnimatedBuilder(
            animation: _progress,
            child: body,
            builder: (BuildContext context, Widget? body) => _paint(
              context,
              plan,
              _progress.value,
              body!,
              labelStyle,
              _expanded ? collapse : expand,
              eink: eink,
            ),
          );
        },
      ),
    );
  }

  Widget _paint(
    BuildContext context,
    _Plan plan,
    double p,
    Widget body,
    TextStyle labelStyle,
    String action, {
    required bool eink,
  }) {
    final double height = plan.heightAt(p);
    // 露出来的最下面一行边走边淡，收住时没有。
    final double edge = eink
        ? 0
        : math.max(
            0,
            math.min(
              plan.lineHeight,
              math.min(height - plan.collapsed, plan.textHeight - height),
            ),
          );
    // 「展开」淡到一半以后，被它挡住的正文才显现。
    final double tail = plan.masked ? 1 - _smooth((p - 0.25) / 0.75) : 0;
    // 墨水屏不淡出：从让位处直接切。
    final double fade = eink ? 0 : plan.fade;
    final Rect tailRect = plan.rtl
        ? Rect.fromLTRB(
            -plan.lineHeight,
            plan.lineTop,
            plan.maskEdge + fade,
            plan.collapsed,
          )
        : Rect.fromLTRB(
            plan.maskEdge - fade,
            plan.lineTop,
            plan.width + plan.lineHeight,
            plan.collapsed,
          );
    Widget content = _Erase(
      rect: tail > 0 ? tailRect : null,
      begin: plan.rtl ? Alignment.centerRight : Alignment.centerLeft,
      end: plan.rtl ? Alignment.centerLeft : Alignment.centerRight,
      stop: fade / tailRect.width,
      strength: tail,
      child: body,
    );
    content = _Erase(
      rect: edge > 0
          ? Rect.fromLTRB(
              -plan.lineHeight,
              height - edge,
              plan.width + plan.lineHeight,
              height,
            )
          : null,
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      stop: 1,
      strength: 1,
      child: content,
    );
    if (!widget.selectable) {
      content = GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTap: toggle,
        child: content,
      );
    }
    final _Label label = _expanded ? plan.collapseLabel : plan.expandLabel;
    // 刚展开时「收起」还没露出来，点击区先贴着底边。
    final double top = math.max(
      0,
      math.min(label.offset.dy, height - label.size.height),
    );
    return SizedBox(
      width: plan.width,
      height: height,
      child: Stack(
        clipBehavior: Clip.none,
        children: <Widget>[
          Positioned.fill(
            child: ClipRect(
              clipper: _VisibleLines(plan.lineHeight),
              child: OverflowBox(
                alignment: Alignment.topLeft,
                minHeight: 0,
                maxHeight: double.infinity,
                child: SizedBox(width: plan.width, child: content),
              ),
            ),
          ),
          for (final (_Label l, double alpha) in <(_Label, double)>[
            (plan.expandLabel, 1 - _smooth(p / 0.5)),
            (plan.collapseLabel, _smooth((p - 0.5) / 0.5)),
          ])
            if (alpha > 0)
              Positioned(
                left: l.offset.dx,
                top: l.offset.dy,
                child: ExcludeSemantics(
                  child: IgnorePointer(
                    child: Opacity(
                      opacity: alpha,
                      child: AnimatedScale(
                        scale: _pressed ? 0.96 : 1,
                        duration: fushiMotionDuration(
                          context,
                          FushiMotion.micro,
                        ),
                        child: Text(
                          l.text,
                          style: labelStyle,
                          maxLines: 1,
                          softWrap: false,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          // 「展开」和「收起」共用这一个点击区，切换后焦点还在原来的控件上。
          Positioned(
            left: label.offset.dx - 6,
            top: top,
            width: label.size.width + 12,
            height: label.size.height,
            child: Semantics(
              button: true,
              expanded: _expanded,
              label: action,
              onTap: toggle,
              child: FocusableActionDetector(
                key: widget.toggleKey,
                mouseCursor: SystemMouseCursors.click,
                onShowFocusHighlight: (bool v) => setState(() => _focused = v),
                shortcuts: const <ShortcutActivator, Intent>{
                  SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
                  SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
                },
                actions: <Type, Action<Intent>>{
                  ActivateIntent: CallbackAction<ActivateIntent>(
                    onInvoke: (_) {
                      toggle();
                      return null;
                    },
                  ),
                },
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  excludeFromSemantics: true,
                  onTapDown: (_) => setState(() => _pressed = true),
                  onTapUp: (_) => setState(() => _pressed = false),
                  onTapCancel: () => setState(() => _pressed = false),
                  onTap: toggle,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: FushiBorderRadius.chip,
                      border: _focused
                          ? Border.all(color: labelStyle.color!, width: 2)
                          : null,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  static double _smooth(double x) {
    final double v = x.clamp(0.0, 1.0);
    return v * v * (3 - 2 * v);
  }
}

/// 正文控件自己的排版参数。「展开 / 收起」的位置是按量出来的折行算的，量法必须和画法
/// 一致：[FushiSelectableText] 底下是可编辑文本，行尾给光标留位（窄 [inset]）、带 strut、
/// 不取界面语言；按 [Text] 去量，折行会差一两个字，「收起」就压在末行文字上。
class _BodyText {
  const _BodyText({required this.selectable});

  static const double _cursorWidth = 2;

  /// `RenderEditable` 在光标宽之外再留的间隙（SDK 私有常量 `_kCaretGap`）。
  static const double _caretGap = 1;

  final bool selectable;

  double get inset => selectable ? _cursorWidth + _caretGap : 0;

  /// [maxWidth] 是控件的宽，不是折行的宽。
  TextPainter measure(
    BuildContext context,
    String value,
    TextStyle style, {
    required double maxWidth,
    TextAlign align = TextAlign.start,
  }) => _measure(
    context,
    value,
    style,
    maxWidth: math.max(0, maxWidth - inset),
    align: align,
    strutStyle: selectable
        ? const StrutStyle().inheritFromTextStyle(style)
        : null,
    localized: !selectable,
  );
}

TextPainter _measure(
  BuildContext context,
  String value,
  TextStyle style, {
  required double maxWidth,
  TextAlign align = TextAlign.start,
  int? maxLines,
  StrutStyle? strutStyle,
  bool localized = true,
}) =>
    TextPainter(
      text: TextSpan(
        text: value,
        // 系统「粗体文字」：[Text] 与可选文字都会加粗，字宽跟着变。
        style: MediaQuery.boldTextOf(context)
            ? style.merge(const TextStyle(fontWeight: FontWeight.bold))
            : style,
      ),
      textAlign: align,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: localized ? Localizations.maybeLocaleOf(context) : null,
      strutStyle: strutStyle,
      maxLines: maxLines,
      textHeightBehavior: DefaultTextHeightBehavior.maybeOf(context),
    )..layout(
      minWidth: align == TextAlign.start ? 0 : maxWidth,
      maxWidth: maxWidth,
    );

/// 替里面的 [LayoutBuilder] 回答固有尺寸（同 `FushiIntrinsicSize`，只是高度随宽度变）。
class _ExpandableIntrinsics extends SingleChildRenderObjectWidget {
  const _ExpandableIntrinsics({
    required this.naturalWidth,
    required this.heightAt,
    required super.child,
  });

  /// 不折行时的宽。
  final double Function() naturalWidth;
  final double Function(double width) heightAt;

  @override
  _RenderExpandableIntrinsics createRenderObject(BuildContext context) =>
      _RenderExpandableIntrinsics(this);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderExpandableIntrinsics renderObject,
  ) => renderObject.config = this;
}

class _RenderExpandableIntrinsics extends RenderProxyBox {
  _RenderExpandableIntrinsics(this._config);

  _ExpandableIntrinsics _config;
  set config(_ExpandableIntrinsics value) {
    _config = value;
    markNeedsLayout();
  }

  // 能一直折行：最窄给 0，由同一列里别的内容决定宽度。
  @override
  double computeMinIntrinsicWidth(double height) => 0;

  @override
  double computeMaxIntrinsicWidth(double height) => _config.naturalWidth();

  @override
  double computeMinIntrinsicHeight(double width) => _config.heightAt(width);

  @override
  double computeMaxIntrinsicHeight(double width) => _config.heightAt(width);

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) {
    final double width = constraints.hasBoundedWidth
        ? constraints.maxWidth
        : _config.naturalWidth();
    return constraints.constrain(Size(width, _config.heightAt(width)));
  }
}

class _Label {
  const _Label(this.text, this.size, this.offset);

  final String text;
  final Size size;
  final Offset offset;
}

/// 一次排版算出来的位置；null = 不用折叠。
class _Plan {
  const _Plan({
    required this.width,
    required this.textHeight,
    required this.collapsed,
    required this.full,
    required this.lineTop,
    required this.lineHeight,
    required this.rtl,
    required this.masked,
    required this.maskEdge,
    required this.fade,
    required this.expandLabel,
    required this.collapseLabel,
  });

  final double width;
  final double textHeight;
  final double collapsed;
  final double full;
  final double lineTop;
  final double lineHeight;
  final bool rtl;

  /// 末行太满，要擦掉一段给「展开」让位。
  final bool masked;
  final double maskEdge;
  final double fade;
  final _Label expandLabel;
  final _Label collapseLabel;

  /// 展开进度 [p]（0–1）时的高度。
  double heightAt(double p) => ui.lerpDouble(collapsed, full, p)!;

  static _Plan? of(
    BuildContext context, {
    required String text,
    required _BodyText bodyText,
    required TextStyle style,
    required TextStyle labelStyle,
    required String expand,
    required String collapse,
    required TextAlign textAlign,
    required int collapsedLines,
    required int minHiddenLines,
    required double maxWidth,
  }) {
    if (!maxWidth.isFinite || maxWidth <= 0) return null;
    final TextDirection direction = Directionality.of(context);
    TextPainter measure(String value) =>
        _measure(context, value, labelStyle, maxLines: 1, maxWidth: maxWidth);

    final TextPainter body = bodyText.measure(
      context,
      text,
      style,
      align: textAlign,
      maxWidth: maxWidth,
    );
    final List<ui.LineMetrics> lines = body.computeLineMetrics();
    final double textHeight = body.height;
    body.dispose();
    if (lines.length < collapsedLines + minHiddenLines) return null;
    final TextPainter more = measure(expand);
    final TextPainter less = measure(collapse);
    final double moreBase = more.computeDistanceToActualBaseline(
      TextBaseline.alphabetic,
    );
    final double lessBase = less.computeDistanceToActualBaseline(
      TextBaseline.alphabetic,
    );
    final Size moreSize = more.size;
    final Size lessSize = less.size;
    more.dispose();
    less.dispose();

    final ui.LineMetrics line = lines[collapsedLines - 1];
    final ui.LineMetrics last = lines.last;
    final double lineTop = line.baseline - line.ascent;
    final double lineHeight = line.height;
    final double gap = lineHeight * 0.3;
    final bool rtl = direction == TextDirection.rtl;
    // 从起始边到这一行末尾；空行没有文字，也就不需要间隔。
    double endOf(ui.LineMetrics l) {
      if (l.width < 0.5) return rtl ? maxWidth - l.left : l.left;
      return (rtl ? maxWidth - l.left : l.left + l.width) + gap;
    }

    double labelX(double end, double width) {
      final double room = math.max(0, maxWidth - width);
      return (rtl ? maxWidth - end - width : end).clamp(0.0, room);
    }

    final double moreX = labelX(endOf(line), moreSize.width);
    final bool masked = endOf(line) + moreSize.width > maxWidth + 0.5;
    final bool sameLine = endOf(last) + lessSize.width <= maxWidth;
    final Offset lessAt = sameLine
        ? Offset(labelX(endOf(last), lessSize.width), last.baseline - lessBase)
        : Offset(
            textAlign == TextAlign.center
                ? (maxWidth - lessSize.width) / 2
                : labelX(0, lessSize.width),
            math.max(textHeight, last.baseline + last.height - lessBase),
          );
    return _Plan(
      width: maxWidth,
      textHeight: textHeight,
      collapsed: math.min(
        (line.baseline + line.descent).ceilToDouble(),
        textHeight,
      ),
      full: sameLine
          ? textHeight
          : (lessAt.dy + lessSize.height).ceilToDouble(),
      lineTop: lineTop,
      lineHeight: lineHeight,
      rtl: rtl,
      masked: masked,
      maskEdge: rtl ? moreX + moreSize.width + gap : moreX - gap,
      fade: lineHeight * 1.5,
      expandLabel: _Label(
        expand,
        moreSize,
        Offset(moreX, line.baseline - moreBase),
      ),
      collapseLabel: _Label(collapse, lessSize, lessAt),
    );
  }
}

/// 只按高度裁，左右各放宽一行，斜体和标点的出头不被切。
class _VisibleLines extends CustomClipper<Rect> {
  const _VisibleLines(this.overhang);

  final double overhang;

  @override
  Rect getClip(Size size) =>
      Rect.fromLTRB(-overhang, -overhang, size.width + overhang, size.height);

  @override
  bool shouldReclip(_VisibleLines old) => old.overhang != overhang;
}

/// 把 [rect] 里的内容沿 [begin]→[end] 渐渐擦掉，[stop] 之后全擦。[rect] = null 时
/// 不挂图层。
class _Erase extends SingleChildRenderObjectWidget {
  const _Erase({
    required this.rect,
    required this.begin,
    required this.end,
    required this.stop,
    required this.strength,
    required super.child,
  });

  final Rect? rect;
  final Alignment begin;
  final Alignment end;
  final double stop;
  final double strength;

  @override
  _RenderErase createRenderObject(BuildContext context) => _RenderErase(this);

  @override
  void updateRenderObject(BuildContext context, _RenderErase renderObject) =>
      renderObject.config = this;
}

class _RenderErase extends RenderProxyBox {
  _RenderErase(this._config);

  _Erase _config;

  set config(_Erase value) {
    final _Erase old = _config;
    _config = value;
    if ((old.rect == null) != (value.rect == null)) {
      markNeedsCompositingBitsUpdate();
    }
    if (old.rect != value.rect ||
        old.stop != value.stop ||
        old.strength != value.strength ||
        old.begin != value.begin) {
      markNeedsPaint();
    }
  }

  @override
  bool get alwaysNeedsCompositing => child != null && _config.rect != null;

  @override
  void paint(PaintingContext context, Offset offset) {
    final Rect? rect = _config.rect;
    if (child == null || rect == null) {
      layer = null;
      super.paint(context, offset);
      return;
    }
    final Color gone = Color.fromRGBO(0, 0, 0, _config.strength);
    final ShaderMaskLayer mask =
        (layer as ShaderMaskLayer?) ?? ShaderMaskLayer();
    layer = mask
      ..shader = LinearGradient(
        begin: _config.begin,
        end: _config.end,
        colors: <Color>[
          Color.fromRGBO(0, 0, 0, _config.stop == 0 ? _config.strength : 0),
          Color.fromRGBO(0, 0, 0, _config.strength / 2),
          gone,
          gone,
        ],
        stops: <double>[0, _config.stop / 2, _config.stop, 1],
      ).createShader(Offset.zero & rect.size)
      ..maskRect = rect.shift(offset)
      ..blendMode = BlendMode.dstOut;
    context.pushLayer(mask, super.paint, offset);
  }
}
