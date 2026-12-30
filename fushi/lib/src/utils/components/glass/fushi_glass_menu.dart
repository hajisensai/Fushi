import 'dart:async' show Timer;
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:fushi/src/shortcuts/gamepad_service.dart'
    show GamepadButtonIntent;
import 'package:fushi/src/shortcuts/input_binding.dart' show GamepadButton;
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_divider.dart';
import 'package:fushi/src/utils/components/fushi_haptics.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart'
    show FushiCupertinoButtonGate, fushiAppleCompact;
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiAppleMetrics, FushiListTileControl, fushiAppleMacScale;
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/glass/fushi_menu_finger.dart';
import 'package:fushi/src/utils/components/glass/fushi_menu_placement.dart';
import 'package:fushi/src/utils/components/glass/fushi_menu_trigger_host.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

// Apple 菜单：面板、行、分隔线、小标题、子菜单与开合动效全部是
// liquid_glass_widgets 的 `GlassMenu` / `GlassMenuItem` / `GlassMenuDivider` /
// `GlassMenuLabel`（自由内容用 `GlassPopover`）。这里只做两件库不管的事：
// 1. 把仓库里两种菜单项写法（[PopupMenuEntry]、[MenuItemButton] 一族）翻译成库的
//    菜单项（[fushiGlassPopupItems] / [fushiGlassAnchorItems]）；
// 2. 定菜单放在按钮哪一侧，任何情况都不挡住它（[fushiMenuPlacement]）。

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

/// 菜单与弹层不画玻璃时的实色面与投影；null = 画玻璃。
///
/// Fushi 设计：同一套流体形变，面是不透明实色，没有玻璃。配色照 prism_ui 的菜单
/// （chen08209/prism_ui，GPL-3.0）：浅色取最亮的面、深色取 surfaceContainerHigh，
/// 靠一层柔和投影分层级，不描边；文字、图标、对勾一律 onSurface，不着强调色。
({Color color, List<BoxShadow> shadows})? fushiMenuSolid(BuildContext context) {
  final ColorScheme cs = Theme.of(context).colorScheme;
  final bool dark = cs.brightness == Brightness.dark;
  final Color color;
  if (!isGlassDesign(context)) {
    color = fushiOverlaySurface(cs);
  } else if (glassMaterialOf(context) == FushiGlassMaterial.off) {
    color = dark ? const Color(0xFF2C2C2E) : Colors.white;
  } else {
    return null;
  }
  return (
    color: color,
    shadows: <BoxShadow>[
      BoxShadow(
        color: cs.shadow.withValues(alpha: dark ? 0.177 : 0.118),
        blurRadius: 29,
        offset: const Offset(0, 8),
      ),
    ],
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

  /// 标题下面的第二行说明（例如不可用的原因）；没有为 null。
  String? get detail;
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

/// 库的分组小标题；库默认靠物理左侧，这里跟随文字方向。[verbatim]：库把标题一律转成
/// 大写，带单位的数值（`200 ms`）要原样显示。
GlassMenuLabel fushiGlassMenuLabel(
  BuildContext context,
  String text, {
  Key? key,
  bool verbatim = false,
}) => GlassMenuLabel(
  key: key,
  title: verbatim ? null : text,
  alignment: AlignmentDirectional.centerStart,
  child: verbatim ? Text(text, style: _secondaryStyle(context)) : null,
);

/// Apple 菜单的分组小标题（库的 [GlassMenuLabel]）。
class FushiAppleMenuSectionHeader extends StatelessWidget {
  const FushiAppleMenuSectionHeader(
    this.text, {
    super.key,
    this.verbatim = false,
  });

  final String text;

  /// 数值原样显示，不转大写。
  final bool verbatim;

  @override
  Widget build(BuildContext context) => ExcludeFocus(
    child: fushiGlassMenuLabel(context, text, verbatim: verbatim),
  );
}

/// Apple 菜单的组间分隔线（库的 [GlassMenuDivider]）。
class FushiAppleMenuDivider extends StatelessWidget {
  const FushiAppleMenuDivider({super.key});

  @override
  Widget build(BuildContext context) => const GlassMenuDivider();
}

/// 传给库的尺寸：触屏 / 窄窗用库默认值（iOS 27：行高 44、宽 250），宽屏按 macOS
/// 菜单收紧。字号与列表行同一份（[_titleStyle] / [_secondaryStyle]）。
class _MenuMetrics {
  const _MenuMetrics({
    required this.rowHeight,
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
      case final ListTile tile:
        read(tile.leading);
        read(tile.title);
        if (tile.subtitle != null) stacked = true;
        read(tile.subtitle);
        read(tile.trailing);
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
      (data == FushiIcons.check || data == CupertinoIcons.checkmark);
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
Widget fushiGlassMenuKeepOpen(GlassMenuItem item) => _KeepOpenItem(
  // 行自己已经带着调用方的 key，外层用派生的，按 key 才只找到一个。
  key: item.key == null ? null : ValueKey<Key>(item.key!),
  item: item,
);

/// 菜单里的自由内容（头部、横排动作、会自己变状态的行），占 [height] 高。
Widget fushiGlassMenuContent({
  required double height,
  required Widget child,
  Key? key,
}) => _ContentItem(key: key, height: height, child: child);

/// 不是菜单项的自定义条目（分段控件等）：按它声明的高度原样放。
PreferredSizeWidget _custom(Widget child, double height) =>
    _ContentItem(height: height, child: child);

/// 菜单项标题：列表行标题的字号（iOS 17 / macOS 13 × 放大系数），行高与字距沿用
/// 主题正文（库按这一行高排行）。
TextStyle _titleStyle(BuildContext context, Color color) {
  final TextStyle? body = Theme.of(context).textTheme.bodyLarge;
  return FushiAppleMetrics.of(context)
      .titleStyle(context)
      .copyWith(
        height: body?.height,
        letterSpacing: body?.letterSpacing,
        color: color,
      );
}

/// 副标题 / 行尾说明（iOS 15 / macOS 11 × 放大系数，secondaryLabel）。
TextStyle _secondaryStyle(BuildContext context) {
  final TextStyle? body = Theme.of(context).textTheme.bodyLarge;
  return FushiAppleMetrics.of(context)
      .subtitleStyle(context)
      .copyWith(height: body?.height, letterSpacing: body?.letterSpacing);
}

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
  final TextStyle secondary = _secondaryStyle(context);
  final List<Widget> tail = <Widget>[
    if (second != null && !content.stacked) Text(second, style: secondary),
    ...content.trailing,
  ];
  final TextStyle title = _titleStyle(context, color);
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
    if (data.detail case final String detail) {
      content
        ..texts.add(detail)
        ..stacked = true;
    }
    destructive = data.color != null;
  } else {
    content.read(item.child);
  }
  if (!content.hasText) {
    // 整行自绘、读不出文字的菜单项：保留内容，点击用系统按钮承担。
    return _custom(
      FushiCupertinoButtonGate(
        enabled: onTap != null,
        child: CupertinoButton(
          key: key,
          focusColor: appleColorsOf(context).accent,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          onPressed: onTap,
          child: item.child ?? const SizedBox.shrink(),
        ),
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

/// 这组菜单项是不是自由内容（滑杆、状态卡）：库的菜单只排得下菜单行。
bool fushiMenuIsFreeform(BuildContext context, List<Widget> children) =>
    children.isNotEmpty &&
    !children.any((Widget w) => _isMenuEntry(_unwrap(context, w)));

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
    return fushiGlassMenuLabel(
      context,
      w.text,
      key: w.key,
      verbatim: w.verbatim,
    );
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

/// 自带内容的指针菜单路由（条目右键）：Apple 下面板与形变由库的菜单画，本路由只给
/// 它一个点；M3E 下由子类画转场，时长 [materialOpen] / [materialClose]。
abstract class FushiAnchoredMenuRoute<T> extends PopupRoute<T>
    with FushiGlassMenuRouteMixin<T> {
  FushiAnchoredMenuRoute({
    required BuildContext context,
    required this.materialOpen,
    required this.materialClose,
  }) : usesGlassMenu = isGlassDesign(context);

  @override
  final bool usesGlassMenu;
  final Duration materialOpen;
  final Duration materialClose;

  /// M3E 转场。
  Widget buildMaterialTransitions(
    BuildContext context,
    Animation<double> animation,
    Widget child,
  );

  @override
  Duration get transitionDuration => fushiRouteMotionDuration(
    this,
    usesGlassMenu ? kFushiGlassMenuOpenDuration : materialOpen,
  );

  @override
  Duration get reverseTransitionDuration => fushiRouteMotionDuration(
    this,
    usesGlassMenu ? kFushiGlassMenuCloseDuration : materialClose,
  );

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => usesGlassMenu
      ? child
      : buildMaterialTransitions(context, animation, child);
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

/// 鼠标在带子菜单的行上停多久才展开。库的二级卡片盖在父菜单上（从父项那一行往下），
/// 一碰就开会让鼠标划向下面的项时被挡住，所以要停住才开。现有的悬停档只有 tooltip
/// 的 500 ms，对展开菜单太慢；动效时长（FushiMotion）说的是运动，不是等待。
const Duration kFushiGlassSubmenuHoverDelay = Duration(milliseconds: 250);

/// 键盘焦点的去处：第 [depth] 层的 [row]；[row] 为 null = 首项（根菜单先找当前项）。
/// [placed]：已经落过，之后只在库重挂行时还回去。
typedef _MenuFocus = ({int depth, Key? row, bool placed});

/// 一层打开着的子菜单：从哪一行进去的（指针点开的不知道，为 null）、进去时焦点在
/// 行上（退出要还给父项）、是不是悬停开的（移出就退回）。
typedef _MenuLevel = ({Key? row, bool keyboard, bool hover});

/// 库菜单 / 弹层的 `placement`：把真按钮与它所在的工具条换算到库给的坐标系，再交给
/// [fushiMenuPlacement]。[context] 是库当触发器的那一格。
GlassAnchorPlacementResolver _fushiPlacementOf(
  BuildContext context, {
  RenderBox? Function()? button,
  RenderBox? Function()? bar,
}) => ({required Rect trigger, required Size size, required Rect bounds}) {
  final RenderObject? cell = context.findRenderObject();
  final Rect real =
      fushiMenuRectIn(button?.call(), cell)?.shift(trigger.topLeft) ?? trigger;
  final Rect? region = fushiMenuRectIn(
    bar == null ? FushiMenuClearance.of(context) : bar(),
    cell,
  )?.shift(trigger.topLeft);
  return fushiMenuPlacement(
    trigger: real,
    size: size,
    bounds: bounds,
    region: region != null && region.contains(real.center) ? region : null,
  );
};

/// 库的 [GlassMenu]，从本组件所占的矩形长出。真按钮不在它里面（菜单是路由、或按钮
/// 在页头里），由 [host] 找到并交给形变。
class FushiGlassMenu extends StatefulWidget {
  const FushiGlassMenu({
    required this.items,
    super.key,
    this.trigger,
    this.region,
    this.constraints,
    this.minWidth = 0,
    this.maxHeight,
    this.semanticLabel,
    this.route,
    this.focusFirst = false,
    this.onClosed,
  });

  final WidgetBuilderList items;

  /// 菜单要让开的真按钮；null / 返回 null = 本组件所占的矩形就是按钮。
  final RenderBox? Function()? trigger;

  /// 按钮所在的工具条（[FushiMenuClearance]）；null = 按本组件所在处找。
  final RenderBox? Function()? region;

  /// 调用方显式要的宽度范围；null 用菜单默认。
  final BoxConstraints? constraints;

  /// 至少与触发器同宽（下拉）。
  final double minWidth;
  final double? maxHeight;
  final String? semanticLabel;

  /// 菜单自己是一条路由时传它：第一帧排好后自动打开，两边的关闭互相带上。
  final FushiGlassMenuRouteMixin<Object?>? route;

  /// [route] 自动打开时把焦点落到当前项 / 首项（键盘 / 手柄打开）。
  final bool focusFirst;
  final VoidCallback? onClosed;

  @override
  State<FushiGlassMenu> createState() => FushiGlassMenuState();
}

typedef WidgetBuilderList = List<Widget> Function(BuildContext context);

class FushiGlassMenuState extends State<FushiGlassMenu>
    with TickerProviderStateMixin, StateResourceScope<FushiGlassMenu> {
  final GlassMenuController _menu = GlassMenuController();

  /// 只在菜单开着时可聚焦。锚点菜单（[FushiGlassMenuAnchor]）合着时也一直挂在按钮
  /// 上，而空的焦点作用域自己就是一个 Tab 停靠点、进去后又没有下一项：键盘焦点会
  /// 困在里面，页面剩下的控件和主导航都走不到。
  late final FocusScopeNode _scope = FocusScopeNode(
    debugLabel: 'FushiGlassMenu',
    canRequestFocus: false,
    onKeyEvent: _onKey,
  );
  FocusNode? _returnFocus;

  bool _open = false;

  /// 打开着的各级子菜单。
  final List<_MenuLevel> _levels = <_MenuLevel>[];

  /// 正由悬停展开的行；[_levelChanged] 据此认出这一层是悬停开的。
  Key? _hoverPush;

  /// 指针所在的行：同一行只计一次停留（退出子菜单时指针常正压着父项，不再展开）。
  Key? _hoverRow;

  /// 指针点开的子菜单退出后不知道父项是哪行：下一次悬停只记行、不展开。
  bool _hoverAdopt = false;

  final Object _hoverSlot = Object();
  final Object _pointerSlot = Object();
  final Object _fingerSlot = Object();

  /// 指针进过当前这张子菜单卡片（进过才谈得上移出）。
  bool _hoverInCard = false;

  /// 打开时还按着的手指（长按打开）离开按下处之后的位置，抬起前由它滑选；还没挪动为
  /// null——原地抬手只是打开菜单。
  Offset? _fingerAt;

  /// 菜单压在原生平台视图上（见 [fushiPlatformViewOnScreen]），打开时定下。
  bool _overPlatformView = false;

  /// 键盘 / 手柄用着菜单时焦点该在哪一行；null = 菜单不管焦点（指针打开）。
  _MenuFocus? _keyboardFocus;
  bool _watchingFocus = false;

  @override
  void initState() {
    super.initState();
    final FushiGlassMenuRouteMixin<Object?>? route = widget.route;
    if (route == null) return;
    route._closeMorph = close;
    onTeardown(() {
      if (route._closeMorph == close) route._closeMorph = null;
    });
    schedulePostFrame((_) {
      if (!mounted || route.glassClosing.value) return;
      open(focusFirst: widget.focusFirst);
    });
  }

  /// 打开。[focusFirst]：键盘 / 手柄打开时把焦点放到当前项（没有就首项）。
  void open({bool focusFirst = false}) {
    if (_open || !mounted) return;
    _open = true;
    _levels.clear();
    _hoverRow = null;
    _hoverAdopt = false;
    _fingerAt = null;
    final FushiHeldFinger finger = FushiHeldFinger.instance;
    if (finger.follow(_followFinger)) {
      onTeardown(() => finger.unfollow(_followFinger), slot: _fingerSlot);
      // 菜单还没开，手指就已经滑出去停住了。
      if ((finger.position - finger.origin).distance > kTouchSlop) {
        _fingerAt = finger.position;
      }
    }
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
    onTeardown(
      () => GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer),
      slot: _pointerSlot,
    );
    _returnFocus = FocusManager.instance.primaryFocus;
    _scope.canRequestFocus = true;
    setState(() => _overPlatformView = fushiPlatformViewOnScreen(context));
    // 等这一帧把 platformViewBackdrop 与最新菜单项交给库再开。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_open) return;
      _menu.open();
      // 菜单还没出来时手指就滑到位、停住了：补上那一次。
      final Offset? finger = _fingerAt;
      if (finger != null) _menu.glideTo(finger);
      if (focusFirst) _requestFocus(0);
    });
  }

  void _requestFocus(int depth, {Key? row}) {
    _keyboardFocus = (depth: depth, row: row, placed: false);
    if (_watchingFocus) return;
    _watchingFocus = true;
    WidgetsBinding.instance.addPostFrameCallback(_watchFocus);
  }

  /// 库按形变进度挂行：展开的头几帧还没有行，动画停稳那一帧又换一次结构、所有行
  /// 重新挂载（焦点掉回外层作用域），退出子菜单还要等卡片飞回去；它不报「行已就绪」。
  /// 所以键盘用着菜单期间跟着已有的帧看：行挂上就落焦点，行被重挂就还给同一行。
  /// 这里不另外排帧，菜单收回即止。
  void _watchFocus(Duration _) {
    final _MenuFocus? target = _keyboardFocus;
    if (!mounted || !_open || target == null) {
      _watchingFocus = false;
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback(_watchFocus);
    if (_menu.submenuDepth != target.depth) return;
    if (target.placed) {
      if (_scope.hasFocus &&
          FocusManager.instance.primaryFocus is! FocusScopeNode) {
        final Key? row = _focusedRow?.key;
        if (row != null) {
          _keyboardFocus = (depth: target.depth, row: row, placed: true);
        }
        return;
      }
      // 焦点已经离开菜单（点进了别处）：不抢回来。
      if (!_scope.hasFocus) return;
    }
    final List<(GlassMenuItem?, FocusNode)> rows = _focusableRows();
    if (rows.isEmpty) return;
    // 子菜单卡片的第一行是库加的「返回上一层」标题行。
    final List<(GlassMenuItem?, FocusNode)> entries =
        target.depth > 0 && rows.length > 1 ? rows.sublist(1) : rows;
    // 勾着的只有一行才是「当前项」；多选菜单从首项开始。
    final Iterable<(GlassMenuItem?, FocusNode)> checked = entries.where(
      ((GlassMenuItem?, FocusNode) r) =>
          target.depth == 0 &&
          ((r.$1?.semanticsSelected ?? r.$1?.semanticsChecked) ?? false),
    );
    final (GlassMenuItem?, FocusNode) row =
        rows
            .where(
              ((GlassMenuItem?, FocusNode) r) =>
                  target.row != null && r.$1?.key == target.row,
            )
            .firstOrNull ??
        (checked.length == 1 ? checked.first : entries.first);
    _keyboardFocus = (depth: target.depth, row: row.$1?.key, placed: true);
    row.$2.requestFocus();
    // 只滚菜单自己的列表：锚点菜单的祖先里还有页面的滚动视图。
    final BuildContext context = row.$2.context!;
    Scrollable.maybeOf(
      context,
    )?.position.ensureVisible(context.findRenderObject()!, alignment: 0.5);
  }

  /// 现在能聚焦的行，从上到下；库的菜单项带上它的 widget，自定义内容为 null。
  List<(GlassMenuItem?, FocusNode)> _focusableRows() {
    final Map<Object, (GlassMenuItem?, FocusNode)> rows =
        <Object, (GlassMenuItem?, FocusNode)>{};
    for (final FocusNode node in _scope.traversalDescendants) {
      if (node is FocusScopeNode) continue;
      final GlassMenuItem? row = _rowOf(node);
      // 遍历序是先子后父：行内控件的节点被行自己的节点盖掉。
      rows[row ?? node] = (row, node);
    }
    // 遍历序按挂载先后，行重挂后不保证从上到下。
    return rows.values.toList()..sort(
      ((GlassMenuItem?, FocusNode) a, (GlassMenuItem?, FocusNode) b) =>
          a.$2.rect.top.compareTo(b.$2.rect.top),
    );
  }

  static GlassMenuItem? _rowOf(FocusNode? node) =>
      node?.context?.findAncestorWidgetOfExactType<GlassMenuItem>();

  /// 当前焦点所在的菜单行。
  GlassMenuItem? get _focusedRow =>
      _scope.hasFocus ? _rowOf(FocusManager.instance.primaryFocus) : null;

  /// 走库自己的键盘激活（带子菜单的行 = 展开）。
  static void _activate(FocusNode row) =>
      Actions.maybeInvoke<ActivateIntent>(row.context!, const ActivateIntent());

  /// 退一层子菜单：库把它接在自己的 Esc（[DismissIntent]）上。
  void _popLevel() {
    final (GlassMenuItem?, FocusNode)? header = _focusableRows().firstOrNull;
    if (header == null) return;
    Actions.maybeInvoke<DismissIntent>(
      header.$2.context!,
      const DismissIntent(),
    );
  }

  /// 前进键（LTR 的 →）展开焦点行的子菜单，后退键退回上一级；焦点不在菜单行上
  /// （横排动作、滑杆）或没有可去的层时不拦。
  bool _moveLevel(TraversalDirection direction) {
    final GlassMenuItem? row = _focusedRow;
    if (!_open || row == null) return false;
    final bool ltr = Directionality.of(context) == TextDirection.ltr;
    if (direction ==
        (ltr ? TraversalDirection.right : TraversalDirection.left)) {
      if (row.submenu == null) return false;
      _activate(FocusManager.instance.primaryFocus!);
      return true;
    }
    if (_levels.isEmpty) return false;
    _popLevel();
    return true;
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final TraversalDirection direction;
    if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
      direction = TraversalDirection.right;
    } else if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      direction = TraversalDirection.left;
    } else {
      return KeyEventResult.ignored;
    }
    return _moveLevel(direction)
        ? KeyEventResult.handled
        : KeyEventResult.ignored;
  }

  bool _onGamepad(GamepadButton button) {
    if (!_open) return false;
    switch (button) {
      case GamepadButton.b:
        _levels.isEmpty ? close() : _popLevel();
        return true;
      case GamepadButton.dpadLeft:
        return _moveLevel(TraversalDirection.left);
      case GamepadButton.dpadRight:
        return _moveLevel(TraversalDirection.right);
      default:
        return false;
    }
  }

  /// 按着打开菜单的那根手指：滑到哪行哪行高亮，抬起选中；没落在行上就让菜单开着。
  void _followFinger(PointerEvent event) {
    switch (event) {
      case PointerMoveEvent():
        if (_fingerAt == null &&
            (event.position - FushiHeldFinger.instance.origin).distance <=
                kTouchSlop) {
          return;
        }
        _fingerAt = event.position;
        _menu.glideTo(event.position);
      case PointerUpEvent():
        if (_fingerAt != null) _menu.endGlide();
      case PointerCancelEvent():
        if (_fingerAt != null) _menu.cancelGlide();
      default:
        break;
    }
  }

  /// 在带子菜单的行上停住就展开，移出悬停开的卡片就退回。库只收得下 [GlassMenuItem]
  /// 本身（会照抄成新的一行），行外包不了 [MouseRegion]，菜单又画在库自己的浮层里，
  /// 所以直接按行的矩形看指针落在哪。
  void _onPointer(PointerEvent event) {
    if (event is! PointerHoverEvent ||
        event.kind == PointerDeviceKind.touch ||
        !_open ||
        // 子菜单正在飞回去。
        _menu.submenuDepth != _levels.length) {
      return;
    }
    final List<(GlassMenuItem?, FocusNode)> rows = _focusableRows();
    if (rows.isEmpty) return;
    final Rect? list = _rectOf(
      Scrollable.maybeOf(rows.first.$2.context!)?.context,
    );
    final bool inside = list?.contains(event.position) ?? false;
    final (GlassMenuItem?, FocusNode)? hit = inside
        ? rows
              .where(
                ((GlassMenuItem?, FocusNode) r) =>
                    r.$1 != null &&
                    (_rectOf(r.$2.context)?.contains(event.position) ?? false),
              )
              .firstOrNull
        : null;
    if (_levels.lastOrNull?.hover ?? false) {
      if (inside) {
        _hoverInCard = true;
      } else if (_hoverInCard) {
        _popLevel();
        // 指针已经在卡片外：回到父项上算重新进入。
        _hoverRow = null;
        return;
      }
    }
    final Key? row = hit?.$1?.key;
    if (_hoverAdopt) {
      _hoverAdopt = false;
      _hoverRow = row;
    }
    if (row == _hoverRow) return;
    _hoverRow = row;
    releaseSlot(_hoverSlot);
    if (row == null || hit?.$1?.submenu == null) return;
    ownTimer(
      Timer(kFushiGlassSubmenuHoverDelay, () => _expandHovered(row)),
      slot: _hoverSlot,
    );
  }

  void _expandHovered(Key row) {
    if (!_open || _menu.submenuDepth != _levels.length) return;
    for (final (GlassMenuItem? item, FocusNode node) in _focusableRows()) {
      if (item?.key != row) continue;
      _hoverPush = row;
      _activate(node);
      _hoverPush = null;
      return;
    }
  }

  static Rect? _rectOf(BuildContext? context) {
    final RenderObject? box = context?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return null;
    return MatrixUtils.transformRect(
      box.getTransformTo(null),
      Offset.zero & box.size,
    );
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
    _keyboardFocus = null;
    FushiHeldFinger.instance.unfollow(_followFinger);
    releaseSlot(_pointerSlot);
    releaseSlot(_hoverSlot);
    final FocusNode? back = _returnFocus;
    _returnFocus = null;
    final bool hadFocus = _scope.hasFocus;
    // 先关作用域（焦点回到外层），再指定还给谁：反过来会把下面的请求顶掉。
    _scope.canRequestFocus = false;
    // 菜单路由取消时由 showFushiMenu 还焦点，选中一项时不抢。
    if (widget.route == null &&
        hadFocus &&
        back != null &&
        back.canRequestFocus &&
        (back.context?.mounted ?? false)) {
      back.requestFocus();
    }
    widget.route?._menuClosed();
    widget.onClosed?.call();
  }

  /// 库展开菜单、进出子菜单时回调。用键盘进出子菜单时焦点跟着走：进去落到子菜单的
  /// 首项，退出回到父项。
  void _levelChanged(int depth, double height) {
    releaseSlot(_hoverSlot);
    if (depth > _levels.length) {
      final GlassMenuItem? focused = _focusedRow;
      final Key? hovered = _hoverPush;
      _levels.add((
        row: hovered ?? focused?.key,
        keyboard: focused != null,
        hover: hovered != null,
      ));
      _hoverRow = null;
      _hoverAdopt = false;
      _hoverInCard = false;
      if (focused != null) _requestFocus(depth);
    } else if (depth < _levels.length) {
      final _MenuLevel level = _levels.removeLast();
      _hoverRow = level.row;
      _hoverAdopt = level.row == null;
      _hoverInCard = true;
      if (level.keyboard || _focusedRow != null) {
        _requestFocus(depth, row: level.row);
      }
    }
  }

  @override
  void dispose() {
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
    final double width = _width(context, items, m);
    final ({Color color, List<BoxShadow> shadows})? solid = fushiMenuSolid(
      context,
    );
    return Actions(
      actions: <Type, Action<Intent>>{
        // 手柄 B 先退子菜单再关菜单，不冒泡成全局「返回」把整页退掉；十字键左右与
        // 键盘左右键同义。
        GamepadButtonIntent: CallbackAction<GamepadButtonIntent>(
          onInvoke: (GamepadButtonIntent intent) =>
              _onGamepad(intent.button) ? true : null,
        ),
      },
      // 节点的属性由这里的状态自己管：普通构造会在挂载 / 重建时把「合着 = 子孙也
      // 不可聚焦」的派生值写回节点，之后打开了菜单行也拿不到焦点。
      child: FocusScope.withExternalFocusNode(
        focusScopeNode: _scope,
        child: FocusTraversalGroup(
          child: GlassMenu(
            controller: _menu,
            triggerBuilder: (BuildContext context, VoidCallback toggle) =>
                const SizedBox.expand(),
            morphFromZero: true,
            placement: _fushiPlacementOf(
              this.context,
              button: widget.trigger,
              bar: widget.region,
            ),
            showDismissBarrier: true,
            autoAdjustToScreen: true,
            menuPadding: EdgeInsets.fromLTRB(
              8,
              8,
              8,
              8 + MediaQuery.viewInsetsOf(context).bottom,
            ),
            menuWidth: width,
            settings: fushiOverlayGlassSettings(
              context,
              thick: true,
              tint: isGlassDesign(context) ? null : solid?.color,
            ),
            platformViewBackdrop: _overPlatformView,
            maxStackHeight: widget.maxHeight,
            menuBorderRadius: m.radius,
            menuSemanticLabel: widget.semanticLabel,
            quality: fushiGlassQuality(context, prominent: true),
            opaqueColor: solid?.color,
            opaqueShadows: solid?.shadows,
            morphSpeed: fushiMotionEnabled(context)
                ? MorphSpeed.normal
                : MorphSpeed.instant,
            onLevelChanged: _levelChanged,
            onClose: _closed,
            items: items,
          ),
        ),
      ),
    );
  }
}

/// 内容正画在 [FushiGlassPopover] 的面上：里面的面板不再自己铺底（见
/// `FushiFloatingPanelSurface`）。
class FushiPopoverSurfaceScope extends InheritedWidget {
  const FushiPopoverSurfaceScope({required super.child, super.key});

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<FushiPopoverSurfaceScope>() !=
      null;

  @override
  bool updateShouldNotify(FushiPopoverSurfaceScope oldWidget) => false;
}

/// 库的 [GlassPopover]（自由内容的弹层），在本组件所占的矩形旁边长出，与菜单同一套
/// 定位、形变、面与投影（[fushiMenuSolid]）。
class FushiGlassPopover extends StatefulWidget {
  const FushiGlassPopover({
    required this.width,
    required this.contentBuilder,
    super.key,
    this.trigger,
    this.region,
    this.route,
    this.onClose,
  });

  /// 同 [FushiGlassMenu.trigger]。
  final RenderBox? Function()? trigger;

  /// 同 [FushiGlassMenu.region]。
  final RenderBox? Function()? region;

  final double width;
  final Widget Function(BuildContext context, VoidCallback close)
  contentBuilder;

  /// 弹层自己是一条路由时传它：第一帧排好后自动打开，两边的关闭互相带上。
  final FushiGlassMenuRouteMixin<Object?>? route;
  final VoidCallback? onClose;

  @override
  State<FushiGlassPopover> createState() => FushiGlassPopoverState();
}

class FushiGlassPopoverState extends State<FushiGlassPopover>
    with StateResourceScope<FushiGlassPopover> {
  final GlassPopoverController _controller = GlassPopoverController();
  bool _open = false;

  /// 同 [FushiGlassMenuState._overPlatformView]。
  bool _overPlatformView = false;

  /// 按住打开时，那根手指在面板里滑选。
  late final FushiFingerGlide _glide = FushiFingerGlide(
    onTargetChanged: () => fushiSelectionHaptic(context),
  );

  @override
  void dispose() {
    _glide.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    final FushiGlassMenuRouteMixin<Object?>? route = widget.route;
    if (route == null) return;
    route._closeMorph = close;
    onTeardown(() {
      if (route._closeMorph == close) route._closeMorph = null;
    });
    schedulePostFrame((_) {
      if (mounted && !route.glassClosing.value) open();
    });
  }

  void open() {
    if (_open || !mounted) return;
    _open = true;
    _glide.start(context);
    setState(() => _overPlatformView = fushiPlatformViewOnScreen(context));
    // 等这一帧把 platformViewBackdrop 交给库再开。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _open) _controller.open();
    });
  }

  void close() {
    if (!_open || !mounted) return;
    if (_controller.isOpen) {
      _controller.close();
    } else {
      _closed();
    }
  }

  void _closed() {
    if (!_open) return;
    _open = false;
    _glide.stop();
    widget.route?._menuClosed();
    widget.onClose?.call();
  }

  @override
  Widget build(BuildContext context) {
    final ({Color color, List<BoxShadow> shadows})? solid = fushiMenuSolid(
      context,
    );
    return GlassPopover(
      controller: _controller,
      popoverWidth: widget.width,
      placement: _fushiPlacementOf(
        this.context,
        button: widget.trigger,
        bar: widget.region,
      ),
      platformViewBackdrop: _overPlatformView,
      settings: fushiOverlayGlassSettings(
        context,
        thick: true,
        tint: isGlassDesign(context) ? null : solid?.color,
      ),
      opaqueColor: solid?.color,
      opaqueShadows: solid?.shadows,
      quality: fushiGlassQuality(context, prominent: true),
      morphSpeed: fushiMotionEnabled(context)
          ? MorphSpeed.normal
          : MorphSpeed.instant,
      onClose: _closed,
      triggerBuilder: (BuildContext context, VoidCallback toggle) =>
          const SizedBox.expand(),
      contentBuilder: (BuildContext context, VoidCallback close) =>
          FushiPopoverSurfaceScope(
            child: FushiFingerGlideArea(
              glide: _glide,
              child: Builder(
                builder: (BuildContext context) =>
                    widget.contentBuilder(context, close),
              ),
            ),
          ),
    );
  }
}

/// 在锚点按钮旁边长出一块自由内容面板的路由（库页筛选、歌词倍速 / 文字 / 音画同步）：
/// 与菜单 / 下拉同一套流体形变；墨水屏不形变、没有时长。页面里摆
/// [FushiAnchoredPopover]。[context] 是锚点所在处（按它的主题定外观）。
class FushiAnchoredPopoverRoute<T> extends RawDialogRoute<T>
    with FushiGlassMenuRouteMixin<T> {
  FushiAnchoredPopoverRoute({
    required BuildContext context,
    required WidgetBuilder builder,
    super.traversalEdgeBehavior,
  }) : usesGlassMenu = usesFluidMenu(context),
       region = FushiMenuClearance.of(context),
       super(
         pageBuilder: (BuildContext context, _, _) => builder(context),
         // 锚定面板不压暗页面，点外部即关。
         barrierDismissible: true,
         barrierColor: Colors.transparent,
         barrierLabel: MaterialLocalizations.of(
           context,
         ).modalBarrierDismissLabel,
       );

  /// 锚点按钮所在的工具条，弹层整条让开。
  final RenderBox? region;

  @override
  final bool usesGlassMenu;

  @override
  Duration get transitionDuration => usesGlassMenu
      ? fushiRouteMotionDuration(this, kFushiGlassMenuOpenDuration)
      : Duration.zero;

  @override
  Duration get reverseTransitionDuration => usesGlassMenu
      ? fushiRouteMotionDuration(this, kFushiGlassMenuCloseDuration)
      : Duration.zero;

  /// 形变由弹层自己画，路由不再套对话框默认的淡入。
  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => child;
}

/// 墨水屏的锚定面板离屏幕边缘的最小留白。
const double _kFlatPopoverMargin = 12;

/// [FushiAnchoredPopoverRoute] 里的面板：流体外观从 [anchor]（路由坐标）长出，面与
/// 投影由弹层画；墨水屏由 [flatBuilder] 自己画底，位置同一条规则。
class FushiAnchoredPopover extends StatelessWidget {
  const FushiAnchoredPopover({
    required this.anchor,
    required this.width,
    required this.contentBuilder,
    required this.flatBuilder,
    super.key,
  });

  final Rect anchor;
  final double width;
  final WidgetBuilder contentBuilder;
  final WidgetBuilder flatBuilder;

  @override
  Widget build(BuildContext context) {
    final ModalRoute<Object?>? route = ModalRoute.of(context);
    if (route is! FushiAnchoredPopoverRoute<Object?> || !route.usesGlassMenu) {
      final RenderBox? region = route is FushiAnchoredPopoverRoute<Object?>
          ? route.region
          : null;
      return FushiHeldFingerSurface(
        child: CustomSingleChildLayout(
          delegate: FushiMenuPlacementLayout(
            trigger: anchor,
            width: width,
            padding:
                MediaQuery.paddingOf(context) +
                const EdgeInsets.all(_kFlatPopoverMargin),
            region: fushiMenuRectIn(
              region,
              Overlay.maybeOf(context)?.context.findRenderObject(),
            ),
          ),
          child: Builder(builder: flatBuilder),
        ),
      );
    }
    return Stack(
      children: <Widget>[
        Positioned.fromRect(
          rect: anchor,
          child: FushiGlassPopover(
            route: route,
            region: () => route.region,
            width: width,
            contentBuilder: (BuildContext context, VoidCallback _) =>
                contentBuilder(context),
          ),
        ),
      ],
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

  /// 真按钮不在 [builder] 里时（页头排序菜单），告诉菜单它是哪一枚。
  final BuildContext? Function()? trigger;
  final MenuAnchorChildBuilder? builder;
  final Widget? child;

  @override
  State<FushiGlassMenuAnchor> createState() => _FushiGlassMenuAnchorState();
}

class _FushiGlassMenuAnchorState extends State<FushiGlassMenuAnchor> {
  final MenuController _internal = MenuController();
  final GlobalKey<FushiGlassMenuState> _menu = GlobalKey<FushiGlassMenuState>();
  final GlobalKey<FushiGlassPopoverState> _popover =
      GlobalKey<FushiGlassPopoverState>();

  MenuController get _controller => widget.controller ?? _internal;

  bool _isPopover(BuildContext context) =>
      fushiMenuIsFreeform(context, widget.menuChildren);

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
      _popover.currentState?.open();
    } else {
      _menu.currentState?.open(focusFirst: keyboard);
    }
  }

  BuildContext get _button {
    final BuildContext? outside = widget.trigger?.call();
    return outside != null && outside.mounted ? outside : context;
  }

  /// 单按钮的胶囊整枚让开，否则就是按钮自己。
  RenderBox? _triggerBox() {
    final RenderObject? box = _button.findRenderObject();
    return FushiMenuTriggerHost.of(box) ?? (box is RenderBox ? box : null);
  }

  RenderBox? _region() => FushiMenuClearance.of(_button);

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
        _popover.currentState?.close();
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
                      trigger: _triggerBox,
                      region: _region,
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
    return FushiGlassPopover(
      key: _popover,
      trigger: _triggerBox,
      region: _region,
      // 自由内容用最外层 [SizedBox] 声明宽度。
      width: first is SizedBox ? first.width ?? 280 : 280,
      onClose: _controller.close,
      contentBuilder: (BuildContext context, VoidCallback close) => Material(
        type: MaterialType.transparency,
        // 按钮旁边放不下整块时在里面滚动。
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: widget.menuChildren,
          ),
        ),
      ),
    );
  }
}
