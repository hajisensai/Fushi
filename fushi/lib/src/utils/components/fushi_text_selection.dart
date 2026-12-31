import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/rendering.dart' show SelectedContent;
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/apple/apple_text_context_menu.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show GlassTextMagnifier;

// 文本选区（长按 / 右键菜单、选区手柄、放大镜）的唯一外观分派。
//
// 拍板台 design-arch-b1-platform-look 选 a（2026-11-28）：外观只按设计系统
// （[isGlassDesign]）分——Apple 设计系统用 Cupertino 手柄与液态玻璃菜单 / 放大镜，
// MD3 一律 Material，不再因为跑在 iOS / macOS 上就换成 Cupertino。平台只决定**同一
// 外观下的形态**：桌面（macOS / Windows / Linux）是指针处弹出的上下文菜单、桌面
// 手柄、没有放大镜；其余是触屏工具条、触屏手柄与放大镜。
//
// Apple 触屏形态的菜单与放大镜是 `liquid_glass_widgets` 1.30 的 iOS 27 件
// （`GlassEditMenu`（见 [AppleTextContextMenu]）/ [GlassTextMagnifier]，用户 2026-12-16「液态玻璃新组件都用」），
// 画质跟 [FushiGlassScope] 给的 GlassTheme（唯一判据 `glassMaterialOf`），减弱动效
// 跟 [FushiGlassScope] 挂的 GlassAccessibilityScope。Apple 桌面形态仍是 macOS 的
// 纵向上下文菜单（库没有对应件：GlassEditMenu 是 iOS 的横向编辑胶囊）。
//
// SDK 的 TextField / TextFormField / CupertinoTextField / SelectableText /
// SelectionArea 不传这三样时各自按 `Theme.of(context).platform` 选外观
// （`AdaptiveTextSelectionToolbar`、`adaptiveMagnifierConfiguration`、平台手柄），
// 所以：页面代码用 [FushiSelectableText] / [FushiSelectionArea] 与 `FushiTextField`
// 系列，组件内部直接构造这些 SDK 控件时三个参数都由本文件给。守卫
// `test/widgets/glass/text_selection_design_dispatch_guard_test.dart`。

/// 桌面形态（指针 + 上下文菜单）还是触屏形态。只选形态，不选外观。
bool _desktopForm(BuildContext context) {
  switch (Theme.of(context).platform) {
    case TargetPlatform.macOS:
    case TargetPlatform.windows:
    case TargetPlatform.linux:
      return true;
    case TargetPlatform.android:
    case TargetPlatform.iOS:
    case TargetPlatform.fuchsia:
      return false;
  }
}

/// 文本长按 / 右键菜单，外观按 [isGlassDesign] 选。
///
/// 菜单项没给 label 的（SDK 默认项）按各自设计系统的本地化取名。
class FushiTextContextMenu extends StatelessWidget {
  const FushiTextContextMenu({
    super.key,
    required this.fieldContext,
    required this.anchors,
    required this.buttonItems,
  });

  /// 菜单属于哪个输入框 / 选区（`EditableTextState.context` /
  /// `SelectableRegionState.context`）：抵消 SDK 跟随层的位移要用它的坐标系，见
  /// [textContextMenuFollowerCompensation]。
  final BuildContext fieldContext;

  /// 窗口坐标的锚点。
  final TextSelectionToolbarAnchors anchors;
  final List<ContextMenuButtonItem> buttonItems;

  @override
  Widget build(BuildContext context) {
    if (buttonItems.isEmpty) return const SizedBox.shrink();
    final TextSelectionToolbarAnchors local = textContextMenuAnchorsInOverlay(
      context,
      anchors,
    );
    return Transform(
      transform: textContextMenuFollowerCompensation(context, fieldContext),
      child: isGlassDesign(context)
          ? AppleTextContextMenu(
              anchors: local,
              buttonItems: buttonItems,
              desktopForm: _desktopForm(context),
            )
          : _materialTextContextMenu(context, local, buttonItems),
    );
  }
}

/// 抵消 SDK 选区菜单外面那层 `CompositedTransformFollower` 的位移，让菜单按 Overlay
/// 自己的坐标系画。
///
/// SDK（`SelectionOverlay.showToolbar`）把菜单挂在输入框的 LayerLink 上，偏移量写成
/// 「负的输入框**窗口坐标**」，假定输入框与 Overlay 之间没有缩放：那时两者抵消、菜单
/// 正好落在 Overlay 坐标系里。有整体界面缩放（`FushiAppUiScale`）时偏移量又被乘了一次
/// 缩放，菜单整体错开 `输入框位置 × (1 − 缩放)`——缩放 0.9 时往下错约 40dp，正好盖住
/// 正在编辑的字（反馈 i9wAZdYMUT）；锚点换算得再准也没用，屏幕边缘的避让也跟着失准。
///
/// 跟随层把内容画在「输入框坐标系再平移 −G」里（G = 输入框的窗口坐标），这里乘上它的逆，
/// 再接 Overlay 的变换；没有缩放时是单位阵。输入框滚动时菜单照旧跟着走。
Matrix4 textContextMenuFollowerCompensation(
  BuildContext menuContext,
  BuildContext fieldContext,
) {
  final RenderObject? overlay = Overlay.maybeOf(
    menuContext,
  )?.context.findRenderObject();
  final RenderObject? field = fieldContext.mounted
      ? fieldContext.findRenderObject()
      : null;
  if (overlay is! RenderBox ||
      field is! RenderBox ||
      !overlay.attached ||
      !field.attached) {
    return Matrix4.identity();
  }
  final Matrix4 windowToField =
      Matrix4.tryInvert(field.getTransformTo(null)) ?? Matrix4.identity();
  final Offset origin = field.localToGlobal(Offset.zero);
  return Matrix4.translationValues(origin.dx, origin.dy, 0)
    ..multiply(windowToField)
    ..multiply(overlay.getTransformTo(null));
}

/// 把 SDK 给的选区菜单锚点（`contextMenuAnchors`，**窗口坐标**）换算到菜单所在
/// Overlay 的本地坐标。
///
/// SDK 的 `ContextMenuController` 把菜单插进根 Overlay，工具条（桌面
/// `DesktopTextSelectionToolbar`、触屏 `TextSelectionToolbar`、Cupertino 各形态）
/// 都把锚点当成那个 Overlay 的本地坐标来排版。本应用的根 Overlay 在全局界面缩放
/// （`FushiAppUiScale` 的 FittedBox）之内，视频侧栏还有自己的一层缩放：直接把窗口
/// 坐标当本地坐标用，缩放 ≠ 1 时菜单就偏离鼠标 factor≈scale（反馈 LfgX1EKRTa：
/// 字幕查词卡片右键的「复制 / 全选」不在指针处）。与 `showFushiMenu` 的锚点同一
/// 口径：沿真实渲染变换链 `globalToLocal`，缩放 = 1 时是恒等变换。
///
/// [context] 是菜单 OverlayEntry 里的 context（`contextMenuBuilder` 收到的那个）。
TextSelectionToolbarAnchors textContextMenuAnchorsInOverlay(
  BuildContext context,
  TextSelectionToolbarAnchors anchors,
) {
  final RenderObject? overlay = Overlay.maybeOf(
    context,
  )?.context.findRenderObject();
  if (overlay is! RenderBox || !overlay.attached) return anchors;
  final Offset? secondary = anchors.secondaryAnchor;
  return TextSelectionToolbarAnchors(
    primaryAnchor: overlay.globalToLocal(anchors.primaryAnchor),
    secondaryAnchor: secondary == null
        ? null
        : overlay.globalToLocal(secondary),
  );
}

Widget _materialTextContextMenu(
  BuildContext context,
  TextSelectionToolbarAnchors anchors,
  List<ContextMenuButtonItem> buttonItems,
) {
  if (_desktopForm(context)) {
    return DesktopTextSelectionToolbar(
      anchor: anchors.primaryAnchor,
      children: <Widget>[
        for (final ContextMenuButtonItem item in buttonItems)
          DesktopTextSelectionToolbarButton.text(
            context: context,
            onPressed: item.onPressed,
            text: _materialButtonLabel(context, item),
          ),
      ],
    );
  }
  return TextSelectionToolbar(
    anchorAbove: anchors.primaryAnchor,
    anchorBelow: anchors.secondaryAnchor ?? anchors.primaryAnchor,
    children: <Widget>[
      for (int i = 0; i < buttonItems.length; i++)
        TextSelectionToolbarTextButton(
          padding: TextSelectionToolbarTextButton.getPadding(
            i,
            buttonItems.length,
          ),
          onPressed: buttonItems[i].onPressed,
          alignment: AlignmentDirectional.centerStart,
          child: Text(_materialButtonLabel(context, buttonItems[i])),
        ),
    ],
  );
}

/// 与 SDK `AdaptiveTextSelectionToolbar.getButtonLabel` 的 Material 分支同一映射，
/// 但不再按平台改用 Cupertino 的本地化。
String _materialButtonLabel(BuildContext context, ContextMenuButtonItem item) {
  final String? label = item.label;
  if (label != null) return label;
  final MaterialLocalizations loc = MaterialLocalizations.of(context);
  return switch (item.type) {
    ContextMenuButtonType.cut => loc.cutButtonLabel,
    ContextMenuButtonType.copy => loc.copyButtonLabel,
    ContextMenuButtonType.paste => loc.pasteButtonLabel,
    ContextMenuButtonType.selectAll => loc.selectAllButtonLabel,
    ContextMenuButtonType.delete => loc.deleteButtonTooltip.toUpperCase(),
    ContextMenuButtonType.lookUp => loc.lookUpButtonLabel,
    ContextMenuButtonType.searchWeb => loc.searchWebButtonLabel,
    ContextMenuButtonType.share => loc.shareButtonLabel,
    ContextMenuButtonType.liveTextInput => loc.scanTextButtonLabel,
    ContextMenuButtonType.custom => '',
  };
}

/// 输入框 / [SelectableText] 的默认菜单（`EditableText.contextMenuBuilder`）。
/// 包装组件「没给自定义菜单」时传它；传 null 等于不要菜单。
Widget fushiEditableTextContextMenuBuilder(
  BuildContext context,
  EditableTextState editableTextState,
) {
  return FushiTextContextMenu(
    fieldContext: editableTextState.context,
    anchors: editableTextState.contextMenuAnchors,
    buttonItems: editableTextState.contextMenuButtonItems,
  );
}

/// [SelectionArea] 的默认菜单。
Widget fushiSelectableRegionContextMenuBuilder(
  BuildContext context,
  SelectableRegionState selectableRegionState,
) {
  return FushiTextContextMenu(
    fieldContext: selectableRegionState.context,
    anchors: selectableRegionState.contextMenuAnchors,
    buttonItems: selectableRegionState.contextMenuButtonItems,
  );
}

/// 选区手柄（只画手柄，菜单走 contextMenuBuilder）。
TextSelectionControls fushiTextSelectionHandleControls(BuildContext context) {
  final bool desktop = _desktopForm(context);
  if (isGlassDesign(context)) {
    return desktop
        ? cupertinoDesktopTextSelectionHandleControls
        : cupertinoTextSelectionHandleControls;
  }
  return desktop
      ? desktopTextSelectionHandleControls
      : materialTextSelectionHandleControls;
}

/// 拖动选区 / 光标时的放大镜：桌面没有；触屏下 Apple 是 iOS 27 液态玻璃放大镜
/// （[GlassTextMagnifier]，框内不画手柄），MD3 是 Material 放大镜。外观在构造处按
/// [context] 定死，放大镜浮层里的 context 不一定还在同一主题下。
TextMagnifierConfiguration fushiTextMagnifierConfiguration(
  BuildContext context,
) {
  if (_desktopForm(context)) return TextMagnifierConfiguration.disabled;
  final bool glass = isGlassDesign(context);
  return TextMagnifierConfiguration(
    shouldDisplayHandlesInMagnifier: false,
    magnifierBuilder:
        (
          BuildContext context,
          MagnifierController controller,
          ValueNotifier<MagnifierInfo> magnifierInfo,
        ) => glass
        ? GlassTextMagnifier(
            controller: controller,
            magnifierInfo: magnifierInfo,
          )
        : TextMagnifier(magnifierInfo: magnifierInfo),
  );
}

/// [SelectableText] 的设计系统版：菜单、手柄、放大镜按 [isGlassDesign] 分（见文件头）。
/// 只转发仓库用得到的参数；要更多参数就在这里补，不在页面里退回裸 [SelectableText]。
class FushiSelectableText extends StatelessWidget {
  const FushiSelectableText(
    String this.data, {
    super.key,
    this.focusNode,
    this.style,
    this.strutStyle,
    this.textAlign,
    this.textDirection,
    this.textScaler,
    this.showCursor = false,
    this.autofocus = false,
    this.minLines,
    this.maxLines,
    this.cursorWidth = 2.0,
    this.cursorHeight,
    this.cursorRadius,
    this.cursorColor,
    this.selectionColor,
    this.dragStartBehavior = DragStartBehavior.start,
    this.enableInteractiveSelection = true,
    this.selectionControls,
    this.onTap,
    this.scrollPhysics,
    this.semanticsLabel,
    this.textHeightBehavior,
    this.textWidthBasis,
    this.onSelectionChanged,
    this.contextMenuBuilder = fushiEditableTextContextMenuBuilder,
    this.magnifierConfiguration,
  }) : textSpan = null;

  const FushiSelectableText.rich(
    TextSpan this.textSpan, {
    super.key,
    this.focusNode,
    this.style,
    this.strutStyle,
    this.textAlign,
    this.textDirection,
    this.textScaler,
    this.showCursor = false,
    this.autofocus = false,
    this.minLines,
    this.maxLines,
    this.cursorWidth = 2.0,
    this.cursorHeight,
    this.cursorRadius,
    this.cursorColor,
    this.selectionColor,
    this.dragStartBehavior = DragStartBehavior.start,
    this.enableInteractiveSelection = true,
    this.selectionControls,
    this.onTap,
    this.scrollPhysics,
    this.semanticsLabel,
    this.textHeightBehavior,
    this.textWidthBasis,
    this.onSelectionChanged,
    this.contextMenuBuilder = fushiEditableTextContextMenuBuilder,
    this.magnifierConfiguration,
  }) : data = null;

  final String? data;
  final TextSpan? textSpan;
  final FocusNode? focusNode;
  final TextStyle? style;
  final StrutStyle? strutStyle;
  final TextAlign? textAlign;
  final TextDirection? textDirection;
  final TextScaler? textScaler;
  final bool showCursor;
  final bool autofocus;
  final int? minLines;
  final int? maxLines;
  final double cursorWidth;
  final double? cursorHeight;
  final Radius? cursorRadius;
  final Color? cursorColor;
  final Color? selectionColor;
  final DragStartBehavior dragStartBehavior;
  final bool enableInteractiveSelection;

  /// null = 按设计系统取手柄（[fushiTextSelectionHandleControls]）。
  final TextSelectionControls? selectionControls;
  final GestureTapCallback? onTap;
  final ScrollPhysics? scrollPhysics;
  final String? semanticsLabel;
  final TextHeightBehavior? textHeightBehavior;
  final TextWidthBasis? textWidthBasis;
  final SelectionChangedCallback? onSelectionChanged;

  /// 默认 [fushiEditableTextContextMenuBuilder]；null = 不要菜单。
  final EditableTextContextMenuBuilder? contextMenuBuilder;

  /// null = 按设计系统取放大镜（[fushiTextMagnifierConfiguration]）。
  final TextMagnifierConfiguration? magnifierConfiguration;

  @override
  Widget build(BuildContext context) {
    final TextSelectionControls controls =
        selectionControls ?? fushiTextSelectionHandleControls(context);
    final TextMagnifierConfiguration magnifier =
        magnifierConfiguration ?? fushiTextMagnifierConfiguration(context);
    final TextSpan? span = textSpan;
    if (span != null) {
      return SelectableText.rich(
        span,
        focusNode: focusNode,
        style: style,
        strutStyle: strutStyle,
        textAlign: textAlign,
        textDirection: textDirection,
        textScaler: textScaler,
        showCursor: showCursor,
        autofocus: autofocus,
        minLines: minLines,
        maxLines: maxLines,
        cursorWidth: cursorWidth,
        cursorHeight: cursorHeight,
        cursorRadius: cursorRadius,
        cursorColor: cursorColor,
        selectionColor: selectionColor,
        dragStartBehavior: dragStartBehavior,
        enableInteractiveSelection: enableInteractiveSelection,
        selectionControls: controls,
        onTap: onTap,
        scrollPhysics: scrollPhysics,
        semanticsLabel: semanticsLabel,
        textHeightBehavior: textHeightBehavior,
        textWidthBasis: textWidthBasis,
        onSelectionChanged: onSelectionChanged,
        contextMenuBuilder: contextMenuBuilder,
        magnifierConfiguration: magnifier,
      );
    }
    return SelectableText(
      data!,
      focusNode: focusNode,
      style: style,
      strutStyle: strutStyle,
      textAlign: textAlign,
      textDirection: textDirection,
      textScaler: textScaler,
      showCursor: showCursor,
      autofocus: autofocus,
      minLines: minLines,
      maxLines: maxLines,
      cursorWidth: cursorWidth,
      cursorHeight: cursorHeight,
      cursorRadius: cursorRadius,
      cursorColor: cursorColor,
      selectionColor: selectionColor,
      dragStartBehavior: dragStartBehavior,
      enableInteractiveSelection: enableInteractiveSelection,
      selectionControls: controls,
      onTap: onTap,
      scrollPhysics: scrollPhysics,
      semanticsLabel: semanticsLabel,
      textHeightBehavior: textHeightBehavior,
      textWidthBasis: textWidthBasis,
      onSelectionChanged: onSelectionChanged,
      contextMenuBuilder: contextMenuBuilder,
      magnifierConfiguration: magnifier,
    );
  }
}

/// [SelectionArea] 的设计系统版（见文件头）。要拿 `SelectionAreaState` 时传
/// [selectionAreaKey]（落在内层 [SelectionArea] 上）。
class FushiSelectionArea extends StatelessWidget {
  const FushiSelectionArea({
    super.key,
    this.selectionAreaKey,
    this.focusNode,
    this.selectionControls,
    this.contextMenuBuilder = fushiSelectableRegionContextMenuBuilder,
    this.magnifierConfiguration,
    this.onSelectionChanged,
    required this.child,
  });

  final GlobalKey<SelectionAreaState>? selectionAreaKey;
  final FocusNode? focusNode;

  /// null = 按设计系统取手柄（[fushiTextSelectionHandleControls]）。
  final TextSelectionControls? selectionControls;

  /// 默认 [fushiSelectableRegionContextMenuBuilder]；null = 不要菜单。
  final SelectableRegionContextMenuBuilder? contextMenuBuilder;

  /// null = 按设计系统取放大镜（[fushiTextMagnifierConfiguration]）。
  final TextMagnifierConfiguration? magnifierConfiguration;
  final ValueChanged<SelectedContent?>? onSelectionChanged;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return SelectionArea(
      key: selectionAreaKey,
      focusNode: focusNode,
      selectionControls:
          selectionControls ?? fushiTextSelectionHandleControls(context),
      contextMenuBuilder: contextMenuBuilder,
      magnifierConfiguration:
          magnifierConfiguration ?? fushiTextMagnifierConfiguration(context),
      onSelectionChanged: onSelectionChanged,
      child: child,
    );
  }
}
