import 'dart:async';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:material_ui/material_ui.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/focus/fushi_focus_scroll.dart';
import 'package:fushi/src/focus/fushi_focus_target.dart';
import 'package:fushi/src/lookup/lookup_popup_panel_spec.dart';
import 'package:fushi/src/models/popup_header_buttons.dart';
import 'package:fushi/src/models/preferences_repository.dart'
    show PreferencesRepository;
import 'package:fushi/src/settings/popup_header_buttons_list.dart'
    show popupHeaderButtonTierLabel, popupHeaderSlotLabel;
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart'
    show adaptiveSegmentedButton;
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart'
    show isEinkTheme;
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/settings_shared.dart'
    show FushiAdjustableSegmented;
import 'package:fushi/src/utils/fushi_icons.dart';

/// 「弹窗设置」面板的按钮页：常驻 / 更多 / 隐藏三区，按钮拖到哪区就放哪、拖到谁前面就排在谁
/// 前面。点一下按钮，它下面出现三档分段与前后移两颗按钮——键盘、手柄和不想拖的人走这条。
///
/// 数据与设置页的 `PopupHeaderButtonsList` 是同一份排布（[PreferencesRepository.popupHeaderButtons]），
/// 额外制卡按钮的编辑仍在那里。拖动自己实现：浮层是本组件里的一层，不进路由也不进根 Overlay——
/// 面板叠在查词弹窗上，弹窗可能在根 Overlay 里，路由菜单会画到它下面去。
///
/// 与设计系统的关系：三套外观只换面色（[_ZonePalette]），分段与图标按钮走公共组件。
class PopupHeaderButtonZones extends StatefulWidget {
  const PopupHeaderButtonZones({
    required this.prefs,
    required this.onChanged,
    super.key,
  });

  final PreferencesRepository prefs;
  final VoidCallback onChanged;

  @override
  State<PopupHeaderButtonZones> createState() => _PopupHeaderButtonZonesState();
}

/// 正在拖的按钮与它此刻会落在哪。
typedef _Drop = ({PopupHeaderButtonTier tier, String? before});

class _PopupHeaderButtonZonesState extends State<PopupHeaderButtonZones> {
  /// 提交后、落库前先按新排布画，免得按钮弹回原位再跳过去。
  PopupHeaderButtonsConfig? _pending;

  /// 点开了档位选择的按钮。
  String? _selected;

  String? _dragging;
  Offset _pointer = Offset.zero;
  Offset _grab = Offset.zero;
  Size _chipSize = Size.zero;
  _Drop? _drop;

  final Map<String, GlobalKey> _chipKeys = <String, GlobalKey>{};
  final Map<PopupHeaderButtonTier, GlobalKey> _zoneKeys =
      <PopupHeaderButtonTier, GlobalKey>{
        for (final PopupHeaderButtonTier tier in PopupHeaderButtonTier.values)
          tier: GlobalKey(),
      };

  PopupHeaderButtonsConfig get _config =>
      _pending ?? widget.prefs.popupHeaderButtons;

  GlobalKey _chipKey(String slot) => _chipKeys.putIfAbsent(slot, GlobalKey.new);

  Future<void> _place(
    String slot,
    PopupHeaderButtonTier tier, {
    String? before,
  }) async {
    final PopupHeaderButtonsConfig next = _config.placed(
      slot,
      tier,
      before: before,
    );
    if (next == widget.prefs.popupHeaderButtons) return;
    setState(() => _pending = next);
    try {
      await widget.prefs.setPopupHeaderButtons(next);
    } finally {
      if (mounted) {
        setState(() => _pending = null);
        widget.onChanged();
      }
    }
  }

  /// 用分段换档：按钮连同它下面这排控件搬去了别的区，滚过去跟住它。
  Future<void> _changeTier(String slot, PopupHeaderButtonTier tier) async {
    await _place(slot, tier);
    if (!mounted) return;
    await WidgetsBinding.instance.endOfFrame;
    final BuildContext? chip = _chipKey(slot).currentContext;
    if (chip == null || !chip.mounted) return;
    await FushiFocusScroll.ensureVisible(
      chip,
      alignment: 0.4,
      duration: fushiMotionDuration(chip, FushiMotion.short),
      curve: FushiMotion.standard,
    );
  }

  Rect? _rectOf(GlobalKey key) {
    final RenderObject? box = key.currentContext?.findRenderObject();
    final RenderObject? root = context.findRenderObject();
    if (box is! RenderBox || root is! RenderBox || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero, ancestor: root) & box.size;
  }

  /// 全局坐标 [global] 在本组件里的位置。拖动的两条手势（按下即拖、长按再拖）都直接报指针此刻在
  /// 哪，不报位移：拖动途中每一步都重建，位移没有可靠的地方累加。
  Offset? _localOf(Offset global) {
    final RenderObject? root = context.findRenderObject();
    return root is RenderBox ? root.globalToLocal(global) : null;
  }

  void _startDrag(String slot, Offset global) {
    final Rect? rect = _rectOf(_chipKey(slot));
    final Offset? pointer = _localOf(global);
    if (rect == null || pointer == null) return;
    setState(() {
      _dragging = slot;
      _selected = null;
      _grab = pointer - rect.topLeft;
      _chipSize = rect.size;
      _pointer = pointer;
      _drop = null;
    });
  }

  void _moveDrag(Offset global) {
    final String? slot = _dragging;
    final Offset? pointer = _localOf(global);
    if (slot == null || pointer == null) return;
    setState(() {
      _pointer = pointer;
      _drop = _dropAt(slot, pointer);
    });
  }

  /// [at] 处会落进哪区、排在谁前面；去不了的区返回 null。
  _Drop? _dropAt(String slot, Offset at) {
    for (final PopupHeaderButtonTier tier in PopupHeaderButtonTier.values) {
      final Rect? zone = _rectOf(_zoneKeys[tier]!);
      if (zone == null || at.dy < zone.top - 4 || at.dy > zone.bottom + 4) {
        continue;
      }
      if (tier != _config.tierOf(slot) &&
          !PopupHeaderButtonsConfig.tiersFor(slot).contains(tier)) {
        return null;
      }
      final bool rtl = Directionality.of(context) == TextDirection.rtl;
      for (final String peer in _config.zone(tier)) {
        if (peer == slot) continue;
        final Rect? chip = _rectOf(_chipKey(peer));
        if (chip == null) continue;
        final bool aboveRow = at.dy < chip.top;
        final bool sameRow = at.dy <= chip.bottom;
        final bool ahead = rtl
            ? at.dx > chip.center.dx
            : at.dx < chip.center.dx;
        if (aboveRow || (sameRow && ahead)) return (tier: tier, before: peer);
      }
      return (tier: tier, before: null);
    }
    return null;
  }

  void _endDrag({required bool commit}) {
    final String? slot = _dragging;
    final _Drop? drop = _drop;
    setState(() {
      _dragging = null;
      _drop = null;
    });
    if (commit && slot != null && drop != null) {
      unawaited(_place(slot, drop.tier, before: drop.before));
    }
  }

  @override
  Widget build(BuildContext context) {
    final PopupHeaderButtonsConfig config = _config;
    final String? dragging = _dragging;
    return Stack(
      clipBehavior: Clip.none,
      children: <Widget>[
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
              child: Text(
                t.popup_settings_panel_drag_hint,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: FushiRoleColors.of(context).secondaryLabel,
                ),
              ),
            ),
            for (final (int i, PopupHeaderButtonTier tier)
                in PopupHeaderButtonTier.values.indexed)
              FushiStaggeredEntrance(
                index: i,
                child: _buildZone(context, config, tier),
              ),
          ],
        ),
        if (dragging != null)
          Positioned(
            left: _pointer.dx - _grab.dx,
            top: _pointer.dy - _grab.dy,
            width: _chipSize.width,
            height: _chipSize.height,
            child: IgnorePointer(
              child: _ChipFace(
                label: popupHeaderSlotLabel(config, dragging),
                raised: true,
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildZone(
    BuildContext context,
    PopupHeaderButtonsConfig config,
    PopupHeaderButtonTier tier,
  ) {
    final _ZonePalette palette = _ZonePalette.of(context);
    final FushiRoleColors roles = FushiRoleColors.of(context);
    final List<String> slots = config.zone(tier);
    final bool target = _dragging != null && _drop?.tier == tier;
    final String? selected = _selected;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: AnimatedContainer(
        key: _zoneKeys[tier],
        duration: fushiMotionDuration(context, FushiMotion.short),
        curve: FushiMotion.standard,
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
        decoration: BoxDecoration(
          color: palette.zone,
          borderRadius: palette.radius,
          border: Border.all(
            color: target ? roles.accent : palette.zoneBorder,
            width: target ? 2 : 1,
            strokeAlign: BorderSide.strokeAlignInside,
          ),
        ),
        child: Column(
          key: ValueKey<String>('popup-button-zone-${tier.name}'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              lookupPopupPanelZoneLabel(tier),
              style: Theme.of(
                context,
              ).textTheme.labelMedium?.copyWith(color: roles.secondaryLabel),
            ),
            const SizedBox(height: 8),
            if (slots.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Text(
                  t.popup_settings_panel_zone_empty,
                  style: Theme.of(
                    context,
                  ).textTheme.bodySmall?.copyWith(color: roles.secondaryLabel),
                ),
              )
            else
              Wrap(
                spacing: 6,
                runSpacing: 0,
                children: <Widget>[
                  for (final String slot in slots)
                    _buildChip(context, config, slot),
                ],
              ),
            if (selected != null && slots.contains(selected))
              _buildEditor(context, config, tier, slots, selected),
          ],
        ),
      ),
    );
  }

  Widget _buildChip(
    BuildContext context,
    PopupHeaderButtonsConfig config,
    String slot,
  ) {
    final bool marked = _dragging != null && _drop?.before == slot;
    final Widget face = _ChipFace(
      label: popupHeaderSlotLabel(config, slot),
      selected: _selected == slot,
      insertBefore: marked,
    );
    return Opacity(
      opacity: _dragging == slot ? 0.35 : 1,
      child: FushiPressScale(
        child: _ChipGesture(
          key: _chipKey(slot),
          slot: slot,
          label: popupHeaderSlotLabel(config, slot),
          selected: _selected == slot,
          onTap: () =>
              setState(() => _selected = _selected == slot ? null : slot),
          onDragStart: (Offset global) => _startDrag(slot, global),
          onDragUpdate: _moveDrag,
          onDragEnd: () => _endDrag(commit: true),
          onDragCancel: () => _endDrag(commit: false),
          child: face,
        ),
      ),
    );
  }

  Widget _buildEditor(
    BuildContext context,
    PopupHeaderButtonsConfig config,
    PopupHeaderButtonTier tier,
    List<String> slots,
    String slot,
  ) {
    final List<PopupHeaderButtonTier> tiers = <PopupHeaderButtonTier>[
      for (final PopupHeaderButtonTier value in PopupHeaderButtonTier.values)
        if (PopupHeaderButtonsConfig.tiersFor(slot).contains(value) ||
            value == tier)
          value,
    ];
    final int at = slots.indexOf(slot);
    return Padding(
      key: ValueKey<String>('popup-button-editor-$slot'),
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        children: <Widget>[
          if (tiers.length > 1)
            Expanded(
              child: FushiAdjustableSegmented<PopupHeaderButtonTier>(
                values: tiers,
                selected: tier,
                onChanged: (PopupHeaderButtonTier value) =>
                    unawaited(_changeTier(slot, value)),
                child: adaptiveSegmentedButton<PopupHeaderButtonTier>(
                  context: context,
                  segments: <ButtonSegment<PopupHeaderButtonTier>>[
                    for (final PopupHeaderButtonTier value in tiers)
                      ButtonSegment<PopupHeaderButtonTier>(
                        value: value,
                        label: Text(popupHeaderButtonTierLabel(value)),
                      ),
                  ],
                  selected: <PopupHeaderButtonTier>{tier},
                  onSelectionChanged: (Set<PopupHeaderButtonTier> value) =>
                      unawaited(_changeTier(slot, value.single)),
                ),
              ),
            )
          else
            Expanded(
              child: Text(
                t.popup_header_button_fixed,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          FushiIconButton(
            key: ValueKey<String>('popup-button-earlier-$slot'),
            icon: FushiIcons.chevronLeft,
            tooltip: t.popup_settings_panel_move_earlier,
            isWideTapArea: true,
            enabled: at > 0,
            onTap: () => unawaited(_place(slot, tier, before: slots[at - 1])),
          ),
          FushiIconButton(
            key: ValueKey<String>('popup-button-later-$slot'),
            icon: FushiIcons.chevronRight,
            tooltip: t.popup_settings_panel_move_later,
            isWideTapArea: true,
            enabled: at < slots.length - 1,
            onTap: () => unawaited(
              _place(
                slot,
                tier,
                before: at + 2 < slots.length ? slots[at + 2] : null,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 一颗按钮的命中与手势：鼠标按下移动即拖，触屏长按才拖（短划留给面板滚动）。命中高 44。
class _ChipGesture extends StatelessWidget {
  const _ChipGesture({
    required this.slot,
    required this.label,
    required this.selected,
    required this.onTap,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
    required this.onDragCancel,
    required this.child,
    super.key,
  });

  final String slot;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  /// 指针此刻的全局坐标。
  final ValueChanged<Offset> onDragStart;
  final ValueChanged<Offset> onDragUpdate;
  final VoidCallback onDragEnd;
  final VoidCallback onDragCancel;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Actions(
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            onTap();
            return null;
          },
        ),
      },
      child: FushiFocusTarget(
        id: FushiFocusId('popup-button-chip-$slot'),
        child: MouseRegion(
          cursor: SystemMouseCursors.grab,
          child: Semantics(
            button: true,
            selected: selected,
            label: label,
            onTap: onTap,
            excludeSemantics: true,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onTap,
              onLongPressStart: (LongPressStartDetails d) =>
                  onDragStart(d.globalPosition),
              onLongPressMoveUpdate: (LongPressMoveUpdateDetails d) =>
                  onDragUpdate(d.globalPosition),
              onLongPressEnd: (_) => onDragEnd(),
              onLongPressCancel: onDragCancel,
              child: GestureDetector(
                supportedDevices: const <PointerDeviceKind>{
                  PointerDeviceKind.mouse,
                  PointerDeviceKind.stylus,
                },
                onPanStart: (DragStartDetails d) =>
                    onDragStart(d.globalPosition),
                onPanUpdate: (DragUpdateDetails d) =>
                    onDragUpdate(d.globalPosition),
                onPanEnd: (_) => onDragEnd(),
                onPanCancel: onDragCancel,
                child: SizedBox(
                  height: 44,
                  child: Center(widthFactor: 1, child: child),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 按钮的脸：胶囊 + 名字；[insertBefore] 时前沿画一道插入线。
class _ChipFace extends StatelessWidget {
  const _ChipFace({
    required this.label,
    this.selected = false,
    this.raised = false,
    this.insertBefore = false,
  });

  final String label;
  final bool selected;
  final bool raised;
  final bool insertBefore;

  @override
  Widget build(BuildContext context) {
    final _ZonePalette palette = _ZonePalette.of(context);
    final FushiRoleColors roles = FushiRoleColors.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        AnimatedContainer(
          duration: fushiMotionDuration(context, FushiMotion.micro),
          width: insertBefore ? 3 : 0,
          height: 28,
          margin: EdgeInsetsDirectional.only(end: insertBefore ? 5 : 0),
          color: roles.accent,
        ),
        Flexible(
          child: AnimatedContainer(
            duration: fushiMotionDuration(context, FushiMotion.short),
            height: 34,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: ShapeDecoration(
              color: selected ? roles.accent : palette.chip,
              shape: StadiumBorder(
                side: BorderSide(
                  color: raised || selected ? roles.accent : palette.chipBorder,
                ),
              ),
            ),
            child: Center(
              widthFactor: 1,
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelLarge?.copyWith(
                  color: selected ? roles.onAccent : roles.label,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 三区与按钮的面色。墨水屏走 Material 一支：纯白面、黑描边来自它的 ColorScheme。
@immutable
class _ZonePalette implements FushiSkinStyle {
  const _ZonePalette({
    required this.zone,
    required this.zoneBorder,
    required this.chip,
    required this.chipBorder,
    required this.radius,
  });

  factory _ZonePalette.of(BuildContext context) =>
      fushiStyleBySkin<_ZonePalette>(
        context,
        material: () {
          final ColorScheme scheme = Theme.of(context).colorScheme;
          final bool eink = isEinkTheme(context);
          return _ZonePalette(
            // 面板自己就是 surfaceContainer，分区要比它深一档才看得出来。
            zone: eink ? scheme.surface : scheme.surfaceContainerHighest,
            zoneBorder: eink ? scheme.outline : Colors.transparent,
            chip: scheme.surface,
            chipBorder: scheme.outlineVariant,
            radius: FushiDesignTokens.of(context).radii.cardRadius,
          );
        },
        apple: () {
          final FushiAppleColors apple = appleColorsOf(context);
          return _ZonePalette(
            zone: apple.tertiaryFill,
            zoneBorder: Colors.transparent,
            chip: apple.secondaryGroupedBackground,
            chipBorder: apple.separator,
            radius: const BorderRadius.all(Radius.circular(14)),
          );
        },
      );

  final Color zone;
  final Color zoneBorder;
  final Color chip;
  final Color chipBorder;
  final BorderRadius radius;
}
