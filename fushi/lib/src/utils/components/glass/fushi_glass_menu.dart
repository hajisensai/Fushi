import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:fushi/src/shortcuts/gamepad_service.dart'
    show GamepadButtonIntent;
import 'package:fushi/src/shortcuts/input_binding.dart' show GamepadButton;
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_divider.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart'
    show fushiAppleCompact;
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiListTileControl, fushiAppleMacScale;
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/glass/fushi_menu_trigger_host.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

// Apple 菜单：面板、行、分隔线、小标题、子菜单与开合动效全部是
// liquid_glass_widgets 的 `GlassMenu` / `GlassMenuItem` / `GlassMenuDivider` /
// `GlassMenuLabel`（自由内容用 `GlassPopover`）。这里只做两件库不管的事：
// 1. 把仓库里两种菜单项写法（[PopupMenuEntry]、[MenuItemButton] 一族）翻译成库的
//    菜单项（[fushiGlassPopupItems] / [fushiGlassAnchorItems]）；
// 2. 菜单与按钮不在同一棵子树时，把真按钮交给形变（[FushiMenuTriggerHost]）。

/// 浮层面板（对话框 / 菜单 / 提示条）的玻璃参数。着色器档（standard /
/// premium）取库 iOS 27 预设（[fushiGlassSettings]），但对话框与菜单（[thick]）要承载
/// 文字、又常压在封面上，玻璃色更厚（深 #262626 @82% / 浅白 @72%）以保证可读；精简 / 实色档
/// 直接用作用域的玻璃。[tint] 为调用方显式背景色。
LiquidGlassSettings fushiOverlayGlassSettings(
  BuildContext context, {
  bool thick = false,
  Color? tint,
}) {
  // 浮层可能压在 WebView / 原生视图上（歌词模式的「⋯」菜单），采不到背景处
  // 用实色兜底（BUG-3055，见 [fushiGlassPlatformViewFallback]）。
  final LiquidGlassSettings base = fushiGlassSettings(context, tint: tint)
      .copyWith(
        platformViewFallbackColor: fushiGlassPlatformViewFallback(context),
      );
  if (tint != null || !thick || !glassMaterialOf(context).usesShader) {
    return base;
  }
  final bool dark = Theme.of(context).colorScheme.brightness == Brightness.dark;
  return base.copyWith(
    glassColor: dark
        ? const Color(0xFF262626).withValues(alpha: 0.82)
        : Colors.white.withValues(alpha: 0.72),
  );
}

/// 带结构化文案的菜单项（仓库的 FushiPopupMenuItem 实现它）：Apple 菜单据此
/// 直接生成 [GlassMenuItem]，不用 MD3 的 child。
abstract interface class FushiMenuItemData {
  String get label;
  IconData? get icon;

  /// 调用方给的前景色；给了就是破坏性 / 警示项（Apple 下统一画 destructive 红）。
  Color? get color;
  bool get selected;
}

/// 菜单项「可勾选」的标记（[MenuItemButton.leadingIcon]）：Apple 菜单据
/// [checked] 在行首画对勾、同组其余行让出同宽空位。
class FushiAppleMenuCheck extends StatelessWidget {
  const FushiAppleMenuCheck({super.key, required this.checked});

  final bool checked;

  @override
  Widget build(BuildContext context) {
    final _MenuMetrics m = _MenuMetrics.of(context);
    return SizedBox(
      width: m.check,
      child: checked
          ? FushiIcon(CupertinoIcons.checkmark, size: m.check * 0.8)
          : null,
    );
  }
}

/// Apple 菜单的分组小标题（库的 [GlassMenuLabel]）。
class FushiAppleMenuSectionHeader extends StatelessWidget {
  const FushiAppleMenuSectionHeader(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) =>
      ExcludeFocus(child: GlassMenuLabel(title: text));
}

/// Apple 菜单的组间分隔线（库的 [GlassMenuDivider]）。
class FushiAppleMenuDivider extends StatelessWidget {
  const FushiAppleMenuDivider({super.key});

  @override
  Widget build(BuildContext context) => const GlassMenuDivider();
}

/// 传给库的尺寸：触屏 / 窄窗用库默认值（iOS 27：行高 44、17 号字、宽 250），
/// 宽屏按 macOS 菜单收紧。
class _MenuMetrics {
  const _MenuMetrics({
    required this.rowHeight,
    required this.fontSize,
    required this.iconSize,
    required this.check,
    required this.minWidth,
    required this.maxWidth,
    required this.radius,
    required this.icons,
  });

  factory _MenuMetrics.of(BuildContext context) {
    if (!fushiAppleCompact(context)) {
      return const _MenuMetrics(
        rowHeight: 44,
        fontSize: 17,
        iconSize: 20,
        check: 20,
        minWidth: 250,
        maxWidth: 300,
        radius: 32,
        icons: true,
      );
    }
    final double k = fushiAppleMacScale(context);
    return _MenuMetrics(
      rowHeight: 28 * k,
      fontSize: 13 * k,
      iconSize: 15 * k,
      check: 15 * k,
      minWidth: 200 * k,
      maxWidth: 300 * k,
      radius: 24,
      // 宽屏 macOS 菜单不画行内图标（用户 2026-11-24 拍板）。
      icons: false,
    );
  }

  final double rowHeight;
  final double fontSize;
  final double iconSize;
  final double check;
  final double minWidth;
  final double maxWidth;
  final double radius;
  final bool icons;
}

/// 从菜单项的 child 里读出来的内容。
class _RowContent {
  final List<String> texts = <String>[];
  final List<Widget> leading = <Widget>[];
  final List<Widget> trailing = <Widget>[];

  /// 第二段文字是换行的副标题（Column / ListTile.subtitle），否则在行尾。
  bool stacked = false;

  bool get hasText => texts.isNotEmpty;

  void read(Widget? w) {
    switch (w) {
      case null:
        return;
      case Text():
        texts.add(w.data ?? w.textSpan?.toPlainText() ?? '');
      case FushiListTileControl():
        read(w.leading);
        read(w.title);
        if (w.subtitle != null) stacked = true;
        read(w.subtitle);
        read(w.trailing);
      case ListTile():
        read(w.leading);
        read(w.title);
        if (w.subtitle != null) stacked = true;
        read(w.subtitle);
        read(w.trailing);
      case Flex():
        if (w.direction == Axis.vertical && w.children.length > 1) {
          stacked = true;
        }
        w.children.forEach(read);
      case Padding():
        read(w.child);
      case SizedBox():
        // 没有内容的定宽盒只是间距。
        read(w.child);
      case ConstrainedBox():
        read(w.child);
      case Align():
        read(w.child);
      case Flexible():
        read(w.child);
      case DefaultTextStyle():
        read(w.child);
      case IconTheme():
        read(w.child);
      case Semantics():
        read(w.child);
      case ExcludeSemantics():
        read(w.child);
      case KeyedSubtree():
        read(w.child);
      default:
        (hasText ? trailing : leading).add(w);
    }
  }
}

/// 是否为「勾」图标（MD3 菜单项用行尾勾表示选中）。
bool _isCheckGlyph(Widget? w) {
  final IconData? data = w is FushiIcon ? w.icon : (w is Icon ? w.icon : null);
  return data != null &&
      (data == FushiIcons.check ||
          data == CupertinoIcons.checkmark ||
          data == Icons.check);
}

bool _isIcon(Widget w) => w is FushiIcon || w is Icon;

class _ContentItem extends StatelessWidget implements PreferredSizeWidget {
  const _ContentItem({required this.height, required this.child, super.key});

  final double height;
  final Widget child;

  @override
  Size get preferredSize => Size.fromHeight(height);

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height,
    child: Material(type: MaterialType.transparency, child: child),
  );
}

/// 点了不关菜单的行（多选标签、逐步调偏移）。库的菜单会给直接子项里的
/// [GlassMenuItem] 接上「点完就收」，包一层就只剩行自己的点击。
class _KeepOpenItem extends StatelessWidget implements PreferredSizeWidget {
  const _KeepOpenItem({required this.item, super.key});

  final GlassMenuItem item;

  @override
  Size get preferredSize => Size.fromHeight(item.height);

  @override
  Widget build(BuildContext context) => item;
}

/// 一行 Apple 菜单项（库的 [GlassMenuItem]）：直接调用方（条目右键菜单、手机底部
/// 面板、对话框动作行）用它，尺寸与 [showFushiMenu] 的菜单同一份。
GlassMenuItem fushiGlassMenuRow(
  BuildContext context, {
  required String label,
  required VoidCallback? onTap,
  Key? key,
  IconData? icon,
  String? subtitle,
  bool checkColumn = false,
  bool checked = false,
  bool destructive = false,
  Widget? trailing,
  List<Widget>? submenu,
}) {
  final _RowContent content = _RowContent()..texts.add(label);
  if (icon != null) content.leading.add(FushiIcon(icon));
  if (subtitle != null && subtitle.isNotEmpty) {
    content.texts.add(subtitle);
    content.stacked = true;
  }
  if (trailing != null) content.trailing.add(trailing);
  return _item(
    context,
    key: key ?? ValueKey<String>(label),
    content: content,
    checkColumn: checkColumn || checked,
    checked: checked,
    destructive: destructive,
    submenu: submenu,
    onTap: onTap,
  );
}

/// 点了不由库收菜单的行：动作自己决定关不关（多数会先 `Navigator.pop`）。
Widget fushiGlassMenuKeepOpen(GlassMenuItem item) =>
    _KeepOpenItem(key: item.key, item: item);

/// 菜单里的自由内容（头部、横排动作、会自己变状态的行），占 [height] 高。
Widget fushiGlassMenuContent({
  required double height,
  required Widget child,
  Key? key,
}) => _ContentItem(key: key, height: height, child: child);

/// 不是菜单项的自定义条目（分段控件等）：按它声明的高度原样放。
PreferredSizeWidget _custom(Widget child, double height) =>
    _ContentItem(height: height, child: child);

/// [style] 一行字的实际高度（中日文字形比西文高，按样字量）。
double _lineHeight(BuildContext context, TextStyle style) {
  final TextPainter painter = TextPainter(
    text: TextSpan(
      text: '国あg',
      style: DefaultTextStyle.of(context).style.merge(style),
    ),
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
  )..layout();
  final double height = painter.height;
  painter.dispose();
  return height.ceilToDouble();
}

GlassMenuItem _item(
  BuildContext context, {
  required Key key,
  required _RowContent content,
  required bool checkColumn,
  required bool checked,
  required VoidCallback? onTap,
  bool destructive = false,
  List<Widget>? submenu,
}) {
  final _MenuMetrics m = _MenuMetrics.of(context);
  final FushiAppleColors apple = appleColorsOf(context);
  final Color color = destructive ? apple.destructive : apple.label;
  final List<Widget> glyphs = <Widget>[
    for (final Widget w in content.leading)
      if (m.icons || !_isIcon(w))
        SizedBox.square(
          dimension: m.iconSize,
          child: Center(
            child: w is FushiIcon
                ? FushiIcon(w.icon, size: m.iconSize, color: color)
                : w,
          ),
        ),
  ];
  const double gap = 8;
  final int slots = glyphs.length + (checkColumn ? 1 : 0);
  Widget? icon;
  if (slots > 0) {
    icon = SizedBox(
      width:
          (checkColumn ? m.check : 0) +
          glyphs.length * m.iconSize +
          (slots - 1) * gap,
      height: m.iconSize,
      child: Row(
        spacing: gap,
        children: <Widget>[
          if (checkColumn)
            SizedBox(
              width: m.check,
              child: checked
                  ? FushiIcon(
                      CupertinoIcons.checkmark,
                      size: m.check * 0.8,
                      color: color,
                    )
                  : null,
            ),
          ...glyphs,
        ],
      ),
    );
  }
  final String? second = content.texts.length > 1
      ? content.texts.skip(1).join(' ')
      : null;
  final TextStyle secondary = TextStyle(
    fontSize: m.fontSize - 2,
    color: apple.secondaryLabel,
  );
  final List<Widget> tail = <Widget>[
    if (second != null && !content.stacked) Text(second, style: secondary),
    ...content.trailing,
  ];
  final TextStyle title = TextStyle(
    fontSize: m.fontSize,
    fontWeight: FontWeight.w400,
    color: color,
  );
  // 包在 [_KeepOpenItem] / 自由内容里的行，库只认这里报的高度：按真实文字量
  // （库的行上下各 8 内距），报矮了末行会被面板切掉。
  final double height = math.max(
    m.rowHeight,
    _lineHeight(context, title) +
        (content.stacked && second != null
            ? _lineHeight(context, secondary)
            : 0) +
        16,
  );
  return GlassMenuItem(
    key: key,
    title: content.texts.first,
    subtitle: content.stacked ? second : null,
    icon: icon,
    trailing: tail.isEmpty
        ? null
        : tail.length == 1
        ? tail.single
        : Row(mainAxisSize: MainAxisSize.min, spacing: 6, children: tail),
    height: height,
    iconSize: m.iconSize,
    maxLines: 2,
    isDestructive: destructive,
    titleStyle: title,
    subtitleStyle: secondary,
    semanticLabel: second != null && !content.stacked
        ? '${content.texts.first}, $second'
        : null,
    enabled: onTap != null || submenu != null,
    // macOS 的读屏只认单选的 checked，其余平台认 selected（见库的说明）。
    semanticsChecked:
        checkColumn && defaultTargetPlatform == TargetPlatform.macOS
        ? checked
        : null,
    semanticsSelected:
        checkColumn && defaultTargetPlatform != TargetPlatform.macOS
        ? checked
        : null,
    submenu: submenu,
    onTap: onTap ?? () {},
  );
}

/// [PopupMenuEntry] 列表 → 库的菜单项。[onSelected] 负责关菜单、派发值与回调。
List<Widget> fushiGlassPopupItems<T>(
  BuildContext context,
  List<PopupMenuEntry<T>> entries, {
  required ValueChanged<PopupMenuItem<T>> onSelected,
  T? initialValue,
}) {
  bool isChecked(PopupMenuItem<T> item) =>
      (item is CheckedPopupMenuItem<T> && item.checked) ||
      (item is FushiMenuItemData && (item as FushiMenuItemData).selected) ||
      (initialValue != null && item.represents(initialValue));
  // 整组有可勾选项时每行都让出对勾列，文字左缘对齐。
  final bool checkColumn = entries.any(
    (PopupMenuEntry<T> e) =>
        e is CheckedPopupMenuItem<T> || (e is PopupMenuItem<T> && isChecked(e)),
  );
  return <Widget>[
    for (final (int i, PopupMenuEntry<T> entry) in entries.indexed)
      if (entry is PopupMenuDivider)
        GlassMenuDivider(key: entry.key)
      else if (entry is PopupMenuItem<T>)
        _popupItem<T>(
          context,
          entry,
          index: i,
          checkColumn: checkColumn,
          checked: isChecked(entry),
          onSelected: onSelected,
        )
      else
        _custom(entry, entry.height),
  ];
}

Widget _popupItem<T>(
  BuildContext context,
  PopupMenuItem<T> item, {
  required int index,
  required bool checkColumn,
  required bool checked,
  required ValueChanged<PopupMenuItem<T>> onSelected,
}) {
  final Key key = item.key ?? ValueKey<int>(index);
  final VoidCallback? onTap = item.enabled ? () => onSelected(item) : null;
  final _RowContent content = _RowContent();
  bool destructive = false;
  if (item is FushiMenuItemData) {
    final FushiMenuItemData data = item as FushiMenuItemData;
    if (data.icon != null) content.leading.add(FushiIcon(data.icon));
    content.texts.add(data.label);
    destructive = data.color != null;
  } else {
    content.read(item.child);
  }
  if (!content.hasText) {
    // 整行自绘、读不出文字的菜单项：保留内容，点击用系统按钮承担。
    return _custom(
      CupertinoButton(
        key: key,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        onPressed: onTap,
        child: item.child ?? const SizedBox.shrink(),
      ),
      math.max(item.height, 44),
    );
  }
  return _item(
    context,
    key: key,
    content: content,
    checkColumn: checkColumn,
    checked: checked,
    destructive: destructive,
    onTap: onTap,
  );
}

/// 去掉只负责分派 / 按键的外壳，拿到真正的菜单项。
Widget _unwrap(BuildContext context, Widget child) => switch (child) {
  FushiSkinSwitch() => _unwrap(context, child.apple(context)),
  Actions() => _unwrap(context, child.child),
  _ => child,
};

bool _isMenuEntry(Widget w) =>
    w is MenuItemButton ||
    w is CheckboxMenuButton ||
    w is RadioMenuButton ||
    w is SubmenuButton ||
    w is FushiAppleMenuSectionHeader ||
    w is FushiAppleMenuDivider ||
    w is FushiDivider ||
    w is Divider;

/// [MenuItemButton] 一族 → 库的菜单项。
List<Widget> fushiGlassAnchorItems(
  BuildContext context,
  List<Widget> children,
) {
  final List<Widget> items = <Widget>[
    for (final Widget child in children) _unwrap(context, child),
  ];
  bool marked(MenuItemButton b) =>
      b.leadingIcon is FushiAppleMenuCheck || _isCheckGlyph(b.trailingIcon);
  final bool checkColumn = items.any(
    (Widget w) =>
        w is CheckboxMenuButton ||
        w is RadioMenuButton ||
        (w is MenuItemButton && marked(w)),
  );
  return <Widget>[
    for (final (int i, Widget w) in items.indexed)
      _anchorItem(context, w, index: i, checkColumn: checkColumn),
  ];
}

Widget _anchorItem(
  BuildContext context,
  Widget w, {
  required int index,
  required bool checkColumn,
}) {
  final Key key = w.key ?? ValueKey<int>(index);
  if (w is FushiDivider || w is Divider || w is FushiAppleMenuDivider) {
    return GlassMenuDivider(key: w.key);
  }
  if (w is FushiAppleMenuSectionHeader) {
    return GlassMenuLabel(key: w.key, title: w.text);
  }
  Widget build({
    required Widget? child,
    required VoidCallback? onTap,
    Widget? leading,
    Widget? trailing,
    bool checked = false,
    bool keepOpen = false,
    List<Widget>? submenu,
  }) {
    final _RowContent content = _RowContent();
    if (leading is! FushiAppleMenuCheck) content.read(leading);
    content.read(child);
    if (!_isCheckGlyph(trailing)) content.read(trailing);
    if (!content.hasText) content.texts.add('');
    final GlassMenuItem row = _item(
      context,
      key: key,
      content: content,
      checkColumn: checkColumn,
      checked: checked,
      submenu: submenu,
      onTap: onTap,
    );
    return keepOpen ? fushiGlassMenuKeepOpen(row) : row;
  }

  switch (w) {
    case MenuItemButton():
      final Widget? lead = w.leadingIcon;
      return build(
        child: w.child,
        leading: lead,
        trailing: w.trailingIcon,
        checked:
            (lead is FushiAppleMenuCheck && lead.checked) ||
            _isCheckGlyph(w.trailingIcon),
        keepOpen: !w.closeOnActivate,
        onTap: w.onPressed,
      );
    case CheckboxMenuButton():
      final ValueChanged<bool?>? onChanged = w.onChanged;
      final bool? value = w.value;
      return build(
        child: w.child,
        trailing: w.trailingIcon,
        checked: value ?? false,
        keepOpen: !w.closeOnActivate,
        onTap: onChanged == null
            ? null
            : () => onChanged(switch (value) {
                false => true,
                true => w.tristate ? null : false,
                null => false,
              }),
      );
    case RadioMenuButton<Object?>():
      // 只能把它当 `RadioMenuButton<dynamic>` 拿到，按静态类型读 `onChanged` 会触发
      // 协变检查而抛 TypeError；按 [Function] 取出、用实例自己的 value 调回去。
      final Function? onChanged = (w as dynamic).onChanged as Function?;
      final bool checked = w.value == w.groupValue;
      return build(
        child: w.child,
        trailing: w.trailingIcon,
        checked: checked,
        keepOpen: !w.closeOnActivate,
        onTap: onChanged == null
            ? null
            : () => Function.apply(onChanged, <Object?>[
                checked && w.toggleable ? null : w.value,
              ]),
      );
    case SubmenuButton():
      return build(
        child: w.child,
        leading: w.leadingIcon,
        submenu: fushiGlassAnchorItems(context, w.menuChildren),
        onTap: null,
      );
    default:
      return _custom(w, 44);
  }
}

/// 菜单 / 弹层自己就是一条路由时的收回配合：库的菜单一见祖先路由进入 reverse 就
/// 当场消失（它默认菜单属于被切走的页面），而这里收回形变要播完，所以不对外报
/// reverse；随之失效的「退场中不接收点击」由 [glassClosing] 接管。
mixin FushiGlassMenuRouteMixin<T> on PopupRoute<T> {
  /// 本次按库的菜单呈现（Apple）；false 时本 mixin 不改任何行为。
  bool get usesGlassMenu;

  /// 已开始收回：菜单与遮罩不再接收点击，页面立即可操作。
  final ValueNotifier<bool> glassClosing = ValueNotifier<bool>(false);

  VoidCallback? _closeMorph;

  /// 库的菜单自己开始收回（点外面、Esc）：把路由一起出栈。
  void _menuClosed() {
    if (!glassClosing.value && isCurrent) navigator?.pop();
  }

  @override
  Animation<double> createAnimation() => usesGlassMenu
      ? _NoReverseStatusAnimation(super.createAnimation())
      : super.createAnimation();

  @override
  bool didPop(T? result) {
    glassClosing.value = true;
    _closeMorph?.call();
    return super.didPop(result);
  }

  @override
  Widget buildModalBarrier() => ValueListenableBuilder<bool>(
    valueListenable: glassClosing,
    builder: (BuildContext context, bool closing, Widget? child) =>
        IgnorePointer(ignoring: closing, child: child),
    child: super.buildModalBarrier(),
  );

  @override
  void dispose() {
    glassClosing.dispose();
    super.dispose();
  }
}

/// 菜单路由的时长：真正的运动是库里的弹簧，这里只保证路由在它停稳前不被销毁
/// （库实测：打开约 440 ms 停稳；收回时面板约 283 ms 消失、按钮反冲约 550 ms
/// 停稳）。
const Duration kFushiGlassMenuOpenDuration = Duration(milliseconds: 480);
const Duration kFushiGlassMenuCloseDuration = Duration(milliseconds: 600);

/// 动画值原样转发，只是不对外报 [AnimationStatus.reverse]（收回期间仍报
/// forward，直到 dismissed）。用途见 [FushiGlassMenuRouteMixin]。
class _NoReverseStatusAnimation extends Animation<double>
    with
        AnimationLazyListenerMixin,
        AnimationLocalListenersMixin,
        AnimationLocalStatusListenersMixin {
  _NoReverseStatusAnimation(this._parent);

  final Animation<double> _parent;

  static AnimationStatus _map(AnimationStatus status) =>
      status == AnimationStatus.reverse ? AnimationStatus.forward : status;

  @override
  double get value => _parent.value;

  @override
  AnimationStatus get status => _map(_parent.status);

  void _onStatus(AnimationStatus status) {
    if (status != AnimationStatus.reverse) notifyStatusListeners(status);
  }

  @override
  void didStartListening() {
    _parent.addListener(notifyListeners);
    _parent.addStatusListener(_onStatus);
  }

  @override
  void didStopListening() {
    _parent.removeListener(notifyListeners);
    _parent.removeStatusListener(_onStatus);
  }
}

/// 库的 [GlassMenu]，从本组件所占的矩形长出。真按钮不在它里面（菜单是路由、或按钮
/// 在页头里），由 [host] 找到并交给形变。
class FushiGlassMenu extends StatefulWidget {
  const FushiGlassMenu({
    required this.items,
    required this.host,
    super.key,
    this.constraints,
    this.minWidth = 0,
    this.maxHeight,
    this.semanticLabel,
    this.route,
    this.focusFirst = false,
    this.onClosed,
  });

  final WidgetBuilderList items;

  /// 菜单从哪枚按钮长出；返回 null = 从零长出（右键点、列表行）。
  final RenderFushiMenuTriggerHost? Function() host;

  /// 调用方显式要的宽度范围；null 用菜单默认。
  final BoxConstraints? constraints;

  /// 至少与触发器同宽（下拉）。
  final double minWidth;
  final double? maxHeight;
  final String? semanticLabel;

  /// 菜单自己是一条路由时传它：第一帧排好后自动打开，两边的关闭互相带上。
  final FushiGlassMenuRouteMixin<Object?>? route;

  /// [route] 自动打开时把焦点落到首项（键盘 / 手柄打开）。
  final bool focusFirst;
  final VoidCallback? onClosed;

  @override
  State<FushiGlassMenu> createState() => FushiGlassMenuState();
}

typedef WidgetBuilderList = List<Widget> Function(BuildContext context);

class FushiGlassMenuState extends State<FushiGlassMenu>
    with TickerProviderStateMixin {
  final GlassMenuController _menu = GlassMenuController();
  final FocusScopeNode _scope = FocusScopeNode(debugLabel: 'FushiGlassMenu');
  late final FushiMenuTriggerMorph _trigger = FushiMenuTriggerMorph(
    vsync: this,
  );
  RenderFushiMenuTriggerHost? _host;
  FocusNode? _returnFocus;

  /// 从一个点（右键）打开时它的横坐标：菜单的一个上角贴住它，不居中。
  double? _pointX;
  bool _open = false;

  @override
  void initState() {
    super.initState();
    final FushiGlassMenuRouteMixin<Object?>? route = widget.route;
    if (route == null) return;
    route._closeMorph = close;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || route.glassClosing.value) return;
      open(focusFirst: widget.focusFirst);
    });
  }

  /// 打开。[focusFirst]：键盘 / 手柄打开时把焦点放到首项。
  void open({bool focusFirst = false}) {
    if (_open || !mounted) return;
    _open = true;
    _returnFocus = FocusManager.instance.primaryFocus;
    if (identical(_host?.morph, _trigger)) _host!.morph = null;
    final RenderObject? box = context.findRenderObject();
    setState(() {
      _host = widget.host();
      _pointX = box is RenderBox && box.hasSize && box.size.longestSide <= 2
          ? box.localToGlobal(Offset.zero).dx
          : null;
    });
    // 等这一帧把 morphFromZero 与最新菜单项交给库再开。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_open) return;
      _menu.open();
      if (!focusFirst) return;
      WidgetsBinding.instance.addPostFrameCallback((_) => _focusFirst());
    });
  }

  void _focusFirst() {
    if (!mounted || !_open) return;
    for (final FocusNode node in _scope.traversalDescendants) {
      node.requestFocus();
      return;
    }
  }

  void close() {
    if (!_open) return;
    if (_menu.isOpen) {
      _menu.close();
    } else {
      _closed();
    }
  }

  /// 库开始收回（点外面、Esc、选了一项、[close]）。
  void _closed() {
    if (!_open) return;
    _open = false;
    if (_host != null) _trigger.close();
    final FocusNode? back = _returnFocus;
    _returnFocus = null;
    // 菜单路由取消时由 showFushiMenu 还焦点，选中一项时不抢。
    if (widget.route == null &&
        _scope.hasFocus &&
        back != null &&
        back.canRequestFocus &&
        (back.context?.mounted ?? false)) {
      back.requestFocus();
    }
    widget.route?._menuClosed();
    widget.onClosed?.call();
  }

  /// 库算好菜单高度、准备展开时回调：按钮的反冲方向取决于菜单在它上面还是下面。
  void _opening(int depth, double height) {
    final RenderFushiMenuTriggerHost? host = _host;
    final RenderObject? box = context.findRenderObject();
    if (depth != 0 || host == null || box is! RenderBox) return;
    final Rect rect = MatrixUtils.transformRect(
      box.getTransformTo(null),
      Offset.zero & box.size,
    );
    final double below = MediaQuery.sizeOf(context).height - rect.bottom;
    final bool above = below < height && rect.top > height;
    host.morph = _trigger;
    _trigger.open(
      travelY: (height - rect.height) / 2 * (above ? -1 : 1),
      quality: fushiGlassQuality(context, prominent: true),
    );
  }

  @override
  void dispose() {
    widget.route?._closeMorph = null;
    if (identical(_host?.morph, _trigger)) _host!.morph = null;
    _trigger.dispose();
    _scope.dispose();
    super.dispose();
  }

  /// 库要定宽：按最长的标题取，夹在菜单的宽度范围里（更长的折成两行）。
  double _width(BuildContext context, List<Widget> items, _MenuMetrics m) {
    final BoxConstraints range =
        widget.constraints ??
        BoxConstraints(minWidth: m.minWidth, maxWidth: m.maxWidth);
    double widest = 0;
    for (final Widget w in items) {
      final GlassMenuItem? item = w is _KeepOpenItem
          ? w.item
          : (w is GlassMenuItem ? w : null);
      if (item == null) continue;
      final TextPainter text = TextPainter(
        text: TextSpan(
          text: item.title,
          style: DefaultTextStyle.of(context).style.merge(item.titleStyle),
        ),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout();
      final Widget? icon = item.icon;
      widest = math.max(
        widest,
        text.width +
            (icon is SizedBox ? icon.width! + 12 : 0) +
            (item.trailing != null || item.submenu != null ? 40 : 0),
      );
      text.dispose();
    }
    // 库的列表左右各 12、行内左右各 16；多 1 防取整折行。
    return math.max(
      widget.minWidth,
      range.constrainWidth((widest + 57).ceilToDouble()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final _MenuMetrics m = _MenuMetrics.of(context);
    final List<Widget> items = widget.items(context);
    final bool dark =
        Theme.of(context).colorScheme.brightness == Brightness.dark;
    final double width = _width(context, items, m);
    final double? pointX = _pointX;
    final bool solid = glassMaterialOf(context) == FushiGlassMaterial.off;
    return Actions(
      actions: <Type, Action<Intent>>{
        // 手柄 B 只关菜单，不冒泡成全局「返回」把整页退掉。
        GamepadButtonIntent: CallbackAction<GamepadButtonIntent>(
          onInvoke: (GamepadButtonIntent intent) {
            if (!_open || intent.button != GamepadButton.b) return null;
            close();
            return true;
          },
        ),
      },
      child: FocusScope(
        node: _scope,
        child: FocusTraversalGroup(
          child: GlassMenu(
            controller: _menu,
            triggerBuilder: (BuildContext context, VoidCallback toggle) =>
                const SizedBox.expand(),
            morphFromZero: _host == null,
            showDismissBarrier: true,
            autoAdjustToScreen: true,
            menuPadding: EdgeInsets.fromLTRB(
              8,
              8,
              8,
              8 + MediaQuery.viewInsetsOf(context).bottom,
            ),
            menuWidth: width,
            menuAlignment: pointX == null
                ? null
                : pointX + width + 8 <= MediaQuery.sizeOf(context).width
                ? GlassMenuAlignment.topLeft
                : GlassMenuAlignment.topRight,
            settings: fushiOverlayGlassSettings(context, thick: true),
            maxStackHeight: widget.maxHeight,
            menuBorderRadius: m.radius,
            menuSemanticLabel: widget.semanticLabel,
            quality: fushiGlassQuality(context, prominent: true),
            opaqueColor: solid
                ? (dark ? const Color(0xFF2C2C2E) : Colors.white)
                : null,
            morphSpeed: fushiMotionEnabled(context)
                ? MorphSpeed.normal
                : MorphSpeed.instant,
            onLevelChanged: _opening,
            onClose: _closed,
            items: items,
          ),
        ),
      ),
    );
  }
}

/// [MenuAnchor] 的 Apple 实现：菜单项走 [GlassMenu]，自由内容（滑杆、状态卡）走
/// [GlassPopover]；开合状态仍由调用方的 [MenuController] 持有。
class FushiGlassMenuAnchor extends StatefulWidget {
  const FushiGlassMenuAnchor({
    required this.menuChildren,
    super.key,
    this.controller,
    this.childFocusNode,
    this.style,
    this.useRootOverlay = false,
    this.onOpen,
    this.onClose,
    this.trigger,
    this.builder,
    this.child,
  });

  final List<Widget> menuChildren;
  final MenuController? controller;
  final FocusNode? childFocusNode;

  /// 只认尺寸上下限（下拉对齐触发器宽、长列表限高）。
  final MenuStyle? style;
  final bool useRootOverlay;
  final VoidCallback? onOpen;
  final VoidCallback? onClose;

  /// 真按钮不在 [builder] 里时（页头排序菜单），告诉形变它是哪一枚。
  final BuildContext? Function()? trigger;
  final MenuAnchorChildBuilder? builder;
  final Widget? child;

  @override
  State<FushiGlassMenuAnchor> createState() => _FushiGlassMenuAnchorState();
}

class _FushiGlassMenuAnchorState extends State<FushiGlassMenuAnchor> {
  final MenuController _internal = MenuController();
  final GlobalKey<FushiGlassMenuState> _menu = GlobalKey<FushiGlassMenuState>();
  final GlassPopoverController _popover = GlassPopoverController();

  MenuController get _controller => widget.controller ?? _internal;

  bool _isPopover(BuildContext context) =>
      widget.menuChildren.isNotEmpty &&
      !widget.menuChildren.any((Widget w) => _isMenuEntry(_unwrap(context, w)));

  void _show(VoidCallback showOverlay) {
    if (_controller.isOpen) return;
    final FocusNode? focus = FocusManager.instance.primaryFocus;
    final bool keyboard =
        FocusManager.instance.highlightMode == FocusHighlightMode.traditional &&
        focus != null &&
        focus is! FocusScopeNode;
    // [RawMenuAnchor] 的浮层只剩一张透明罩（见 build），菜单由库自己画。
    showOverlay();
    if (_isPopover(context)) {
      _popover.open();
    } else {
      _menu.currentState?.open(focusFirst: keyboard);
    }
  }

  RenderFushiMenuTriggerHost? _host() {
    final BuildContext? outside = widget.trigger?.call();
    final BuildContext target = outside != null && outside.mounted
        ? outside
        : context;
    return RenderFushiMenuTriggerHost.of(target.findRenderObject());
  }

  @override
  Widget build(BuildContext context) {
    final Size? min = widget.style?.minimumSize?.resolve(<WidgetState>{});
    final Size? max = widget.style?.maximumSize?.resolve(<WidgetState>{});
    final bool popover = _isPopover(context);
    return RawMenuAnchor(
      controller: _controller,
      childFocusNode: widget.childFocusNode,
      useRootOverlay: widget.useRootOverlay,
      onOpen: widget.onOpen,
      onClose: () {
        _menu.currentState?.close();
        _popover.close();
        widget.onClose?.call();
      },
      onOpenRequested: (Offset? position, VoidCallback show) => _show(show),
      // 库的菜单画在它自己的浮层里，[RawMenuAnchor] 会把点菜单项当成「点在外面」
      // 而先关掉菜单。这张不挡点击的罩把整屏都算作菜单组内，点外面关闭由库负责。
      overlayBuilder: (BuildContext context, RawMenuOverlayInfo info) =>
          TapRegion(
            groupId: info.tapRegionGroupId,
            behavior: HitTestBehavior.translucent,
            child: SizedBox.fromSize(size: info.overlaySize),
          ),
      builder: (BuildContext context, MenuController controller, Widget? _) {
        final Widget anchor =
            widget.builder?.call(context, controller, widget.child) ??
            widget.child ??
            const SizedBox.shrink();
        return Stack(
          fit: StackFit.passthrough,
          children: <Widget>[
            anchor,
            Positioned.fill(
              child: popover
                  ? _buildPopover(context)
                  : FushiGlassMenu(
                      key: _menu,
                      items: (BuildContext context) =>
                          fushiGlassAnchorItems(context, widget.menuChildren),
                      host: _host,
                      minWidth: min?.width ?? 0,
                      maxHeight: max != null && max.height.isFinite
                          ? max.height
                          : null,
                      onClosed: controller.close,
                    ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildPopover(BuildContext context) {
    final Widget first = widget.menuChildren.first;
    return GlassPopover(
      controller: _popover,
      // 自由内容用最外层 [SizedBox] 声明宽度。
      settings: fushiOverlayGlassSettings(context, thick: true),
      popoverWidth: first is SizedBox ? first.width ?? 280 : 280,
      quality: fushiGlassQuality(context, prominent: true),
      morphSpeed: fushiMotionEnabled(context)
          ? MorphSpeed.normal
          : MorphSpeed.instant,
      onClose: _controller.close,
      triggerBuilder: (BuildContext context, VoidCallback toggle) =>
          const SizedBox.expand(),
      contentBuilder: (BuildContext context, VoidCallback close) => Material(
        type: MaterialType.transparency,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: widget.menuChildren,
        ),
      ),
    );
  }
}
