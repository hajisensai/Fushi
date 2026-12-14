/// Apple（Cupertino）设计系统下「对话框级」工作面的呈现：macOS 档是窗口 sheet，
/// iOS 档是整页（用户 2026-11-24 拍板：捕获设置 / 校准这类工作面不在 Apple 下
/// 弹 MD3 式居中对话框）。档位判据只有 [fushiAppleUsesMacMetrics] 一处。
///
/// 用法：调用方用 [showAdaptiveDialogSurface]（M3E 仍是 [showAppDialog] 对话框）或
/// 直接 [showFushiAppleSurface] 推出去；被推出去的 widget 不判自己在哪种外壳里
/// （BUG-5875：判「在不在 Apple 工作面」就是判皮肤），外壳由组件给：
/// - 外壳只差在框上（标题 / 内容体 / 动作）：[FushiDialogSurfaceFrame]；
/// - 两种呈现的排法整块不同：[FushiDialogSurfaceSwitch] 给两套实现，Apple 那套
///   用 [FushiAppleSurfaceFrame]；
/// - 「关闭」这类只在有窗口外壳时才需要的动作包成 [FushiSurfaceDismissAction]：
///   整页的返回手势 / 返回键就是关闭，外壳在整页形态里不排它。
/// 呈现形态（sheet / 整页 / 对话框）只在本文件里读，形态 scope 是库私有的。
/// 内容体与状态只有一份，外壳按设计系统分派。
library;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart'
    show adaptiveModalSheet, adaptivePageRoute;
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_masthead_scaffold.dart'
    show FushiMastheadScaffold;
import 'package:fushi/src/utils/components/fushi_material_components.dart'
    show FushiModalSheetFrame;
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart'
    show FushiDialogActionScope;
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiDividerControl, fushiAppleUsesMacMetrics;
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart'
    show FushiAlertDialog;
import 'package:fushi/src/utils/misc/show_app_dialog.dart';

/// Apple 工作面的两种形态。
enum _SurfaceForm {
  /// macOS 档：窗口正中的 sheet（[adaptiveModalSheet] 的桌面分支）。
  sheet,

  /// iOS 档：推入的整页（[FushiMastheadScaffold]），返回 = 取消。
  page,
}

/// 标记「这棵子树是 Apple 工作面的内容」，并告诉它是 sheet 还是整页。形态在推出去
/// 那一刻定下，之后窗口再缩放也不在 sheet 里改画整页（反之亦然）。
///
/// 库私有（BUG-5875）：页面读它判 null 就等于判皮肤，所以只给本文件的外壳组件读。
class _SurfaceFormScope extends InheritedWidget {
  const _SurfaceFormScope({required this.form, required super.child});

  final _SurfaceForm form;

  /// 不在 Apple 工作面里（M3E 对话框、或直接嵌在页面里）时为 null。
  static _SurfaceForm? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_SurfaceFormScope>()?.form;

  @override
  bool updateShouldNotify(_SurfaceFormScope oldWidget) =>
      form != oldWidget.form;
}

/// 「关闭」这类动作：只在外壳有窗口边界时才排——M3E 对话框与 macOS 档 sheet 排它，
/// iOS 档整页不排（返回手势 / 返回键就是关闭）。放进 [FushiDialogSurfaceFrame] /
/// [FushiAppleSurfaceFrame] 的 `actions` 里，位置照写的顺序。
///
/// 本身与设计系统无关：只是给外壳认的标记，渲染出来就是 [child]。
class FushiSurfaceDismissAction extends StatelessWidget {
  const FushiSurfaceDismissAction({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}

/// 外壳要排的动作：整页形态丢掉 [FushiSurfaceDismissAction]，其余形态把它拆回原按钮
/// （对话框动作区按按钮类型排版，不能夹一层标记）。
List<Widget> _surfaceActions(List<Widget> actions, {required bool page}) =>
    <Widget>[
      for (final Widget action in actions)
        if (action is! FushiSurfaceDismissAction)
          action
        else if (!page)
          action.child,
    ];

/// 对话框级工作面整块排法的分派点：[dialog] 是 M3E 对话框里的实现，[appleSurface]
/// 是 Apple 工作面（[showAdaptiveDialogSurface] / [showFushiAppleSurface] 推出来的
/// sheet / 整页）里的实现，按这棵子树实际被怎样呈现只建其中一个——外壳必须和推它的
/// 路由一致（对话框路由里不画工作面外壳，反之亦然）。
///
/// 本身与设计系统无关的纯分派层（不渲染任何控件外观）。
class FushiDialogSurfaceSwitch extends StatelessWidget {
  const FushiDialogSurfaceSwitch({
    required this.dialog,
    required this.appleSurface,
    super.key,
  });

  /// M3E 对话框里的实现。
  final WidgetBuilder dialog;

  /// Apple 工作面里的实现（外壳用 [FushiAppleSurfaceFrame]）。
  final WidgetBuilder appleSurface;

  @override
  Widget build(BuildContext context) =>
      _SurfaceFormScope.maybeOf(context) == null
      ? dialog(context)
      : appleSurface(context);
}

/// 对话框级工作面的外壳：Apple 工作面里是 [FushiAppleSurfaceFrame]（sheet / 整页），
/// M3E 是 [FushiAlertDialog]（内容体套 [dialogWidth] × [dialogHeight]）。标题、内容体、
/// 动作只写一份；只在有窗口边界时才要的「关闭」包成 [FushiSurfaceDismissAction]。
///
/// 两套设计系统都有：Apple 分支即 [FushiAppleSurfaceFrame]，M3E 分支即
/// [FushiAlertDialog]，分派跟呈现走（[FushiDialogSurfaceSwitch]）。
class FushiDialogSurfaceFrame extends StatelessWidget {
  const FushiDialogSurfaceFrame({
    required this.title,
    required this.body,
    this.actions = const <Widget>[],
    this.scrollable = true,
    this.dialogWidth,
    this.dialogHeight,
    super.key,
  });

  final String title;
  final Widget body;
  final List<Widget> actions;

  /// Apple 工作面里内容体要不要外壳负责滚动（见 [FushiAppleSurfaceFrame.scrollable]）。
  final bool scrollable;

  /// M3E 对话框内容区的宽 / 高；null = 随内容。
  final double? dialogWidth;
  final double? dialogHeight;

  @override
  Widget build(BuildContext context) => FushiDialogSurfaceSwitch(
    dialog: (BuildContext context) => FushiAlertDialog(
      title: Text(title),
      content: SizedBox(width: dialogWidth, height: dialogHeight, child: body),
      actions: _surfaceActions(actions, page: false),
    ),
    appleSurface: (BuildContext context) => FushiAppleSurfaceFrame(
      title: title,
      scrollable: scrollable,
      actions: actions,
      body: body,
    ),
  );
}

/// 推出一个 Apple 工作面：macOS 档 sheet、iOS 档整页，返回值语义与对话框一致
/// （`Navigator.pop(result)`；整页的返回手势 / 返回键、sheet 的 Esc 都是 null）。
///
/// [dismissible] 为 false 对应对话框的 `barrierDismissible: false`：sheet 点外部
/// 不关（Esc 仍是明确的关闭意图，照常 pop）；整页本来就没有「外部」，返回即取消。
Future<T?> showFushiAppleSurface<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool dismissible = true,
}) {
  if (fushiAppleUsesMacMetrics(context)) {
    return adaptiveModalSheet<T>(
      context: context,
      isDismissible: dismissible,
      builder: (BuildContext sheetContext) => _SurfaceFormScope(
        form: _SurfaceForm.sheet,
        child: Builder(builder: builder),
      ),
    );
  }
  return Navigator.of(context).push<T>(
    adaptivePageRoute<T>(
      context: context,
      builder: (BuildContext pageContext) => _SurfaceFormScope(
        form: _SurfaceForm.page,
        child: Builder(builder: builder),
      ),
    ),
  );
}

/// 对话框级工作面的唯一分派：Apple 设计系统走 [showFushiAppleSurface]（macOS 档
/// sheet / iOS 档整页），M3E 照旧 [showAppDialog]。
Future<T?> showAdaptiveDialogSurface<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
}) {
  if (isGlassDesign(context)) {
    return showFushiAppleSurface<T>(
      context: context,
      builder: builder,
      dismissible: barrierDismissible,
    );
  }
  return showAppDialog<T>(
    context: context,
    builder: builder,
    barrierDismissible: barrierDismissible,
  );
}

/// Apple 工作面的外壳：按推出来时定下的形态画成
/// - sheet：[FushiModalSheetFrame]（标题在头部，[actions] 右对齐排在底部动作区）；
/// - 整页：[FushiMastheadScaffold]（标题进大标题导航栏，[actions] 排在底部动作条，
///   返回 = 取消，所以 [FushiSurfaceDismissAction] 包着的「关闭」在整页里不排）。
///
/// [scrollable] 为 false 时内容体自己处理滚动并填满可用高度（双栏工作区等）。
///
/// Apple 专用件（@design cupertino）：只在 [showFushiAppleSurface] 推出来的子树里
/// 用；M3E 的对应物是 [FushiDialogSurfaceFrame] 的对话框分支，或
/// [FushiDialogSurfaceSwitch] 的 `dialog` 实现，本件不带 M3E 分支。
class FushiAppleSurfaceFrame extends StatelessWidget {
  const FushiAppleSurfaceFrame({
    required this.title,
    required this.body,
    this.actions = const <Widget>[],
    this.scrollable = true,
    this.bodyPadding,
    super.key,
  });

  final String title;
  final Widget body;
  final List<Widget> actions;
  final bool scrollable;

  /// 内容体四周留白；null = sheet 与头部同宽的页边、整页左右 16。整页另外叠加
  /// 页头让位与底部安全区。
  final EdgeInsets? bodyPadding;

  @override
  Widget build(BuildContext context) {
    final _SurfaceForm form =
        _SurfaceFormScope.maybeOf(context) ??
        (fushiAppleUsesMacMetrics(context)
            ? _SurfaceForm.sheet
            : _SurfaceForm.page);
    final List<Widget> shown = _surfaceActions(
      actions,
      page: form == _SurfaceForm.page,
    );
    final Widget? actionRow = shown.isEmpty
        ? null
        : Wrap(
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: shown,
          );
    if (form == _SurfaceForm.sheet) {
      final double pad = FushiDesignTokens.of(context).spacing.page;
      return FushiModalSheetFrame(
        title: title,
        scrollable: scrollable,
        bodyPadding: bodyPadding ?? EdgeInsets.fromLTRB(pad, 0, pad, pad),
        body: body,
        footer: actionRow,
      );
    }
    final EdgeInsets inset =
        bodyPadding ?? const EdgeInsets.fromLTRB(16, 8, 16, 16);
    return FushiMastheadScaffold(
      title: title,
      bottomNavigationBar: actionRow == null
          ? null
          : _PageActionBar(child: actionRow),
      body: Builder(
        builder: (BuildContext context) {
          // 大标题导航栏把页头高度注入成 MediaQuery.padding.top。
          final EdgeInsets safe = MediaQuery.paddingOf(context);
          final EdgeInsets padding = inset.copyWith(
            top: inset.top + safe.top,
            bottom: inset.bottom + safe.bottom,
          );
          if (scrollable) {
            return ListView(
              primary: false,
              padding: padding,
              children: <Widget>[body],
            );
          }
          return Padding(padding: padding, child: body);
        },
      ),
    );
  }
}

/// 整页底部动作条：细分隔线 + 右对齐的一排按钮（与 sheet 底部动作区同一种胶囊）。
class _PageActionBar extends StatelessWidget {
  const _PageActionBar({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final double pad = FushiDesignTokens.of(context).spacing.page;
    return SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          const FushiDividerControl(height: 1),
          Padding(
            padding: EdgeInsets.fromLTRB(pad, 10, pad, 10),
            child: FushiDialogActionScope(
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: child,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
