/// 导入对话框里的拼贴色块（2026-11 导入对话框统一第二版）：对话框是外层导入面
/// （[ImportGuideBlock] / [ImportMethodBlock]）的缩小版，同一套取色表
/// （[importToneColors]）、多边形 glyph（[ImportGlyph]）、色块外形
/// （[fushiCoverBlockShape]）与悬停浮起（[FushiHoverLift]），不另立视觉语言。
///
/// - [ImportPickBlock]：主选择块（选书 / 漫画 / 视频文件…）。模块色反色大块
///   （与外层主方式块同一个配色），glyph + 粗标题 + 格式行；装了落点时内缩虚线
///   框、拖文件悬停时浮起 + 实线（同外层引导块）。已选后 glyph 换对勾、标题换成
///   文件名，尾部给清除。
/// - [ImportPickTile]：次要选择（封面 / 字幕 / 音频…）。按外层方式块的钉色上底
///   （音频 = 有声书酒红、文件夹 = 绿…），小 glyph（封面已选时是缩略图）+ 名称 +
///   副行 + 底部圆形动作钮；由 [ImportPickTileGrid] 排成等高网格。
/// - [ImportSectionBlock]：表单分组色块（网络来源的连接 / 认证 / 位置、视频的在线
///   流…），色块就是分组卡，字段一行一个、行间分隔线（墨水屏是一列描边字段）。
///
/// 墨水屏：取色表退成主题中性色，块靠 [FushiCard] / 描边分界，不做浮起与淡入。
///
/// Apple（Cupertino，[isGlassDesign]）设计系统不画色块（用户 2026-11-24「不像
/// Cupertino」）：每个件换成 iOS 27 / macOS 27 的 inset grouped 表单——
/// [ImportPickBlock] 是独占一组的选择行（拖放说明是组尾脚注），
/// [ImportPickTileGrid] 是一组带分隔线的选择行，[ImportPickTile] 是其中一行
/// （行首强调色 SF 图标 / 缩略图、标题 + 当前值、行尾清除钮或 chevron），
/// [ImportSectionBlock] 是一组表单字段。配色一律系统灰 + 强调色，[ImportTone]
/// 不生效；度量（iOS 档 / macOS 档）取 [FushiAppleMetrics]。
library;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/media/drag_drop/fushi_file_drop_target.dart';
import 'package:fushi/src/media/import/import_glyph.dart';
import 'package:fushi/src/media/import/import_surface_spec.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_block_color_scope.dart';
import 'package:fushi/src/utils/components/fushi_cover_block.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_hover_lift.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/settings_shared.dart'
    show
        AdaptiveSettingsRow,
        AdaptiveSettingsSection,
        SettingsGroupField,
        SettingsGroupRows,
        SettingsRowIconProbe;
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart'
    show FushiAppleColors, appleColorsOf;
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiAppleChevron, FushiAppleMetrics;
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';

import 'package:fushi/src/utils/components/fushi_skin.dart';

/// 块内圆形动作钮（同外层方式块右下角的 → 钮：onContainer 16% 圆底）。只给
/// 意思一眼就懂的通用动作（清除）；有业务含义的来源 / 动作用带字的
/// [ImportTileActions]。
class ImportBlockIconButton extends StatelessWidget {
  const ImportBlockIconButton({
    required this.icon,
    required this.tooltip,
    required this.colors,
    this.onTap,
    this.enabled = true,
    super.key,
  });

  final IconData icon;
  final String tooltip;
  final FushiCoverBlockColors colors;
  final VoidCallback? onTap;
  final bool enabled;

  @override
  Widget build(BuildContext context) =>
      FushiSkinSwitch(apple: _buildApple, material: _buildMaterial);

  /// Apple：行尾的强调色图标钮，不画块色圆底。
  Widget _buildApple(BuildContext context) {
    final VoidCallback? tap = onTap;
    final FushiAppleColors apple = appleColorsOf(context);
    return FushiIconButton(
      icon: icon,
      tooltip: tooltip,
      size: FushiAppleMetrics.of(context).leadingIconSize,
      isWideTapArea: true,
      enabled: enabled && tap != null,
      enabledColor: apple.accent,
      disabledColor: apple.tertiaryLabel,
      onTap: tap == null ? null : () async => tap(),
    );
  }

  Widget _buildMaterial(BuildContext context) {
    final VoidCallback? tap = onTap;
    return FushiIconButton(
      icon: icon,
      tooltip: tooltip,
      size: 18,
      isWideTapArea: true,
      enabled: enabled && tap != null,
      enabledColor: colors.onContainer,
      disabledColor: colors.onContainer.withValues(alpha: 0.38),
      backgroundColor: colors.onContainer.withValues(alpha: 0.16),
      onTap: tap == null ? null : () async => tap(),
    );
  }
}

/// 导入对话框正文的统一节奏：主块、格子网格、表单块、提示之间的竖向间距，
/// 也是网格的格间距（2026-11 用户「排版得改一下」：间距忽大忽小）。
const double importDialogRhythm = 12;

/// 块内带字动作的一项（见 [ImportTileActions]）。
class ImportTileAction {
  const ImportTileAction({
    required this.icon,
    required this.label,
    required this.onTap,
    this.selected = false,
    this.enabled = true,
    this.actionKey,
  });

  final IconData icon;

  /// 常显文字（不是只进 tooltip）：触屏上看得见、一眼知道这一格能做什么。
  final String label;
  final VoidCallback? onTap;

  /// 当前文件来自这条来源（实心反色）；再点一次 = 重新走这条来源。
  final bool selected;
  final bool enabled;
  final Key? actionKey;
}

/// 块里的带字动作行（2026-11 用户「这样看不出能够转录」）：一格有不止一种
/// 来源（选文件 / 设备端转录 / 从服务器取…）时，每种来源是一枚带图标 + 文字的
/// 色调胶囊，取块色（onContainer 16% 底；当前来源实心反色），不再是右上角一枚
/// 只有 tooltip 的图标。[note] 是动作下方的说明行（如「请先选择音频文件」——
/// 某个来源暂不可用时把原因写出来，而不是把按钮藏掉）。
class ImportTileActions extends StatelessWidget {
  const ImportTileActions({
    required this.colors,
    required this.actions,
    this.note,
    super.key,
  });

  final FushiCoverBlockColors colors;
  final List<ImportTileAction> actions;
  final String? note;

  @override
  Widget build(BuildContext context) {
    final String? hint = note;
    return FushiSkinSwitch(
      apple: (BuildContext context) => _buildApple(context, hint),
      material: (BuildContext context) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            // 一行紧凑小片，放不下才折行（块真的太窄时）。
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: <Widget>[
                for (final ImportTileAction a in actions) _pill(context, a),
              ],
            ),
            // 说明只占一行小字（不再自成一大行把整排格子撑高）。
            if (hint != null && hint.isNotEmpty) ...<Widget>[
              const SizedBox(height: 4),
              Text(
                hint,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.fushiType.labelSmall.copyWith(
                  color: colors.onContainer.withValues(alpha: 0.8),
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  /// Apple：行下的强调色文字钮（当前来源换成实心对勾），说明是脚注字号的
  /// secondaryLabel。
  Widget _buildApple(BuildContext context, String? hint) {
    final FushiAppleMetrics metrics = FushiAppleMetrics.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Wrap(
          spacing: 4,
          runSpacing: 4,
          children: <Widget>[
            for (final ImportTileAction a in actions)
              FushiTextButton.icon(
                key: a.actionKey,
                onPressed: a.enabled ? a.onTap : null,
                icon: FushiIcon(
                  a.selected ? FushiIcons.success : a.icon,
                  fill: a.selected ? 1 : null,
                  size: metrics.leadingIconSize * 0.8,
                ),
                label: Text(
                  a.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
        ),
        if (hint != null && hint.isNotEmpty)
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 4, top: 2),
            child: Text(hint, style: metrics.footnoteStyle(context)),
          ),
      ],
    );
  }

  Widget _pill(BuildContext context, ImportTileAction a) {
    final VoidCallback? tap = a.onTap;
    final Color fill = a.selected
        ? colors.onContainer
        : colors.onContainer.withValues(alpha: 0.16);
    final Color ink = a.selected ? colors.container : colors.onContainer;
    return FushiFilledButton.tonalIcon(
      key: a.actionKey,
      onPressed: a.enabled ? tap : null,
      style: FilledButton.styleFrom(
        backgroundColor: fill,
        foregroundColor: ink,
        disabledBackgroundColor: colors.onContainer.withValues(alpha: 0.08),
        disabledForegroundColor: colors.onContainer.withValues(alpha: 0.45),
        // 紧凑小片（32 高）：格子里的次要来源，不是对话框主按钮。
        minimumSize: const Size(0, 32),
        padding: const EdgeInsetsDirectional.only(start: 10, end: 12),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        iconSize: 16,
        textStyle: context.fushiType.labelMedium.copyWith(
          fontWeight: FontWeight.w700,
        ),
      ),
      icon: FushiIcon(a.icon, size: 16),
      label: Text(a.label, maxLines: 1, overflow: TextOverflow.ellipsis),
    );
  }
}

/// glyph 槽：已选时弹簧换成对勾（同 seed，形状不变）。
class _PickGlyph extends StatelessWidget {
  const _PickGlyph({
    required this.icon,
    required this.colors,
    required this.seed,
    required this.size,
    required this.selected,
    required this.turns,
  });

  final IconData icon;
  final FushiCoverBlockColors colors;
  final String seed;
  final double size;
  final bool selected;
  final double turns;

  @override
  Widget build(BuildContext context) {
    final FushiMotionScheme motion = context.fushiMotion;
    return AnimatedSwitcher(
      duration: motion.spatialDefault.duration,
      switchInCurve: motion.spatialDefault.curve,
      switchOutCurve: motion.effectsFast.curve,
      transitionBuilder: (Widget child, Animation<double> animation) =>
          ScaleTransition(
            scale: animation,
            child: FadeTransition(
              opacity: fushiUnitClamped(animation),
              child: child,
            ),
          ),
      child: ImportGlyph(
        key: ValueKey<bool>(selected),
        icon: selected ? FushiIcons.success : icon,
        colors: colors,
        seed: seed,
        size: size,
        turns: turns,
      ),
    );
  }
}

/// 主选择块（见文件头）。
class ImportPickBlock extends StatelessWidget {
  const ImportPickBlock({
    required this.tone,
    required this.icon,
    required this.title,
    this.subtitle,
    this.dropHint,
    this.selected = false,
    this.busy = false,
    this.enabled = true,
    this.onTap,
    this.onClear,
    this.actions = const <Widget>[],
    this.below,
    this.focusId,
    this.groupTitle,
    super.key,
  });

  /// Apple（[isGlassDesign]）下这一组的 iOS 分组标题（分组卡上方的小号
  /// secondaryLabel 字，如「书籍文件」「信息」）；MD3 色块自带视觉分组，不画。
  final String? groupTitle;

  /// 模块色（书 coral / 漫画 violet / 视频 cyan…），取反色上底。
  final ImportTone tone;
  final IconData icon;

  /// 未选 = 动作名（「选择书籍文件」）；已选 = 文件名。
  final String title;

  /// 未选 = 格式行；已选 = 动作名 / 格式。
  final String? subtitle;

  /// 拖放说明；null = 本块不是落点（不画虚线）。只在桌面显示。
  final String? dropHint;
  final bool selected;

  /// 选中的东西还在后台定性（如漫画框读包判断是不是图片型 EPUB）：副标题前加一个
  /// 小转圈，表示「收到了、正在处理」，不是没选上。
  final bool busy;
  final bool enabled;
  final VoidCallback? onTap;

  /// 已选时的清除；null = 不给清除钮。
  final VoidCallback? onClear;

  /// 尾部额外动作（[ImportBlockIconButton]，如漫画的「选文件夹 / 选文件」）。
  final List<Widget> actions;

  /// 文字列下方的附加控件（带字动作行 [ImportTileActions]）。
  final Widget? below;
  final FushiFocusId? focusId;

  /// 块的配色（调用方给 actions 里的 [ImportBlockIconButton] 取色用）。
  static FushiCoverBlockColors colorsOf(
    BuildContext context,
    ImportTone tone,
  ) => importToneColors(context, tone, inverse: true);

  @override
  Widget build(BuildContext context) => FushiSkinSwitch(
    apple: (BuildContext context) => _buildApple(context),
    material: _buildMaterial,
  );

  Widget _buildMaterial(BuildContext context) {
    final FushiCoverBlockColors colors = colorsOf(context, tone);
    final bool eink = isEinkTheme(context);
    final bool motion = fushiMotionEnabled(context);
    final String? hint = dropHint;
    final bool droppable = hint != null && isDesktopPlatform;
    final bool dragging =
        droppable && FushiFileDropTarget.dragHoveringOf(context);
    final double radius = fushiCoverBlockRadius(
      FushiCoverBlockSize.regular,
      120,
    );
    final VoidCallback? clear = onClear;
    final String? sub = subtitle;
    final Widget? extra = below;
    return FushiBlockColorScope(
      colors: colors,
      child: FushiHoverLift(
        enabled: enabled && onTap != null,
        forceLifted: dragging && motion,
        builder: (BuildContext context, bool hovering) {
          final List<Widget> trailing = <Widget>[
            ...actions,
            if (selected && clear != null)
              ImportBlockIconButton(
                icon: FushiIcons.close,
                tooltip: t.dialog_clear,
                colors: colors,
                enabled: enabled,
                onTap: clear,
              )
            else if (!selected && actions.isEmpty && below == null)
              ExcludeSemantics(
                child: ImportGoArrow(colors: colors, nudge: hovering),
              ),
          ];
          final Widget text = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                dragging ? t.import_drop_release_title : title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: context.fushiType.titleLarge.copyWith(
                  height: 1.2,
                  fontWeight: FontWeight.w800,
                  color: colors.onContainer,
                ),
              ),
              if (sub != null && sub.isNotEmpty) ...<Widget>[
                const SizedBox(height: 6),
                Row(
                  children: <Widget>[
                    if (busy) ...<Widget>[
                      SizedBox.square(
                        dimension: 14,
                        child: adaptiveIndicator(
                          context: context,
                          strokeWidth: 2,
                          color: colors.onContainer,
                        ),
                      ),
                      const SizedBox(width: 8),
                    ],
                    Flexible(
                      child: Text(
                        sub,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: context.fushiType.bodySmall.copyWith(
                          height: 1.45,
                          fontWeight: FontWeight.w600,
                          color: colors.onContainer,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              if (droppable && !selected) ...<Widget>[
                const SizedBox(height: 4),
                Text(
                  hint,
                  style: context.fushiType.bodySmall.copyWith(
                    height: 1.45,
                    color: colors.onContainer.withValues(alpha: 0.8),
                  ),
                ),
              ],
              if (extra != null) ...<Widget>[const SizedBox(height: 12), extra],
            ],
          );
          return AnimatedOpacity(
            opacity: enabled ? 1 : 0.6,
            duration: fushiMotionDuration(context, FushiMotion.short),
            curve: FushiMotion.standard,
            child: Semantics(
              selected: selected,
              child: FushiCard(
                focusId: focusId,
                onTap: enabled ? onTap : null,
                color: colors.container,
                shape: fushiCoverBlockShape(
                  context,
                  FushiCoverBlockSize.regular,
                ),
                borderRadius: BorderRadius.circular(radius),
                padding: EdgeInsets.zero,
                child: CustomPaint(
                  foregroundPainter: droppable
                      ? ImportDashedBorderPainter(
                          color: dragging
                              ? colors.onContainer
                              : colors.onContainer.withValues(alpha: 0.3),
                          radius: radius,
                          dashed: !dragging && !eink,
                          strokeWidth: dragging ? 3 : 2,
                          inset: dragging ? 4 : 8,
                        )
                      : null,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 112),
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Row(
                        children: <Widget>[
                          _PickGlyph(
                            icon: icon,
                            colors: colors,
                            seed: 'import-pick-$icon',
                            size: 60,
                            selected: selected,
                            turns: (hovering || dragging) && motion
                                ? 14 / 360
                                : 0,
                          ),
                          const SizedBox(width: 18),
                          Expanded(child: text),
                          if (trailing.isNotEmpty) ...<Widget>[
                            const SizedBox(width: 12),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: trailing,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

extension on ImportPickBlock {
  /// Apple：独占一组的选择行；拖放说明是组尾脚注（桌面、未选时）。拖文件悬停
  /// 在对话框上时行换成「松手导入」并铺一层强调色。
  Widget _buildApple(BuildContext context) {
    final String? hint = dropHint;
    final bool droppable = hint != null && isDesktopPlatform;
    final bool dragging =
        droppable && FushiFileDropTarget.dragHoveringOf(context);
    final FushiAppleMetrics metrics = FushiAppleMetrics.of(context);
    return AdaptiveSettingsSection(
      title: groupTitle,
      footer: droppable && !selected
          ? Padding(
              padding: EdgeInsets.symmetric(horizontal: metrics.rowHorizontal),
              child: Text(hint, style: metrics.footnoteStyle(context)),
            )
          : null,
      children: <Widget>[
        _ImportAppleRow(
          icon: icon,
          title: dragging ? t.import_drop_release_title : title,
          subtitle: subtitle,
          busy: busy,
          selected: selected,
          enabled: enabled,
          dragging: dragging,
          onTap: onTap,
          onClear: onClear,
          actions: actions,
          below: below,
          showChevron: actions.isEmpty && below == null,
          focusId: focusId,
        ),
      ],
    );
  }
}

/// 外层方式块右下角的 → 圆钮（悬停右移 4）；装饰性，调用方自己包
/// [ExcludeSemantics]。Apple 下是 inset grouped 行尾的 chevron。
class ImportGoArrow extends StatelessWidget {
  const ImportGoArrow({required this.colors, this.nudge = false, super.key});

  final FushiCoverBlockColors colors;
  final bool nudge;

  static const double _size = 34;

  @override
  Widget build(BuildContext context) => FushiSkinSwitch(
    apple: (BuildContext context) => const FushiAppleChevron(),
    material: _buildMaterialSkin,
  );

  Widget _buildMaterialSkin(BuildContext context) {
    return AnimatedSlide(
      duration: fushiMotionDuration(context, FushiMotion.medium),
      curve: FushiMotion.release,
      offset: Offset(nudge && fushiMotionEnabled(context) ? 4 / _size : 0, 0),
      child: SizedBox.square(
        dimension: _size,
        child: DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: colors.onContainer.withValues(alpha: 0.16),
          ),
          child: Center(
            child: FushiIcon(
              FushiIcons.forward,
              size: 18,
              color: colors.onContainer,
            ),
          ),
        ),
      ),
    );
  }
}

/// 次要选择块（见文件头）。
class ImportPickTile extends StatelessWidget implements SettingsRowIconProbe {
  const ImportPickTile({
    required this.tone,
    required this.icon,
    required this.title,
    this.subtitle,
    this.thumbnail,
    this.below,
    this.selected = false,
    this.enabled = true,
    this.droppable = false,
    this.showGo = false,
    this.onTap,
    this.onClear,
    this.actions = const <Widget>[],
    this.focusId,
    super.key,
  });

  /// 外层方式块的钉色（[importMethodTone]）：音频 rose、文件夹 green…
  final ImportTone tone;
  final IconData icon;
  final String title;
  final String? subtitle;

  /// 代替 glyph 的预览（封面缩略图）。
  final Widget? thumbnail;

  /// 副行下的附加控件（如对齐文件格的「选文件 / 转录」分段）。
  final Widget? below;
  final bool selected;
  final bool enabled;

  /// 拖文件悬停在对话框上时描一圈实线（这一格也收拖进来的文件）。
  final bool droppable;

  /// 底部画外层方式块的 → 圆钮（选项块：点下去就走）。
  final bool showGo;
  final VoidCallback? onTap;
  final VoidCallback? onClear;
  final List<Widget> actions;
  final FushiFocusId? focusId;

  /// 块的配色（给 actions 取色）。
  static FushiCoverBlockColors colorsOf(
    BuildContext context,
    ImportTone tone,
  ) => importToneColors(context, tone);

  /// 头部格高：封面缩略图（34×48）与 48 触控区的清除钮都放得下。
  static const double _headerHeight = 48;

  /// Apple 行恒带行首图标（分组分隔线从文字起点开始）。
  @override
  bool get settingsRowHasIcon => true;

  @override
  Widget build(BuildContext context) {
    return FushiSkinSwitch(
      apple: (BuildContext context) => _buildApple(context),
      material: (BuildContext context) {
        final FushiCoverBlockColors colors = colorsOf(context, tone);
        final bool motion = fushiMotionEnabled(context);
        final bool dragging =
            droppable &&
            isDesktopPlatform &&
            FushiFileDropTarget.dragHoveringOf(context);
        final double radius = fushiCoverBlockRadius(
          FushiCoverBlockSize.half,
          0,
        );
        final VoidCallback? clear = onClear;
        final String? sub = subtitle;
        final Widget? thumb = thumbnail;
        final Widget? extra = below;
        return FushiBlockColorScope(
          colors: colors,
          child: FushiHoverLift(
            enabled: enabled && onTap != null,
            builder: (BuildContext context, bool hovering) {
              final List<Widget> trailing = <Widget>[
                ...actions,
                if (selected && clear != null)
                  ImportBlockIconButton(
                    icon: FushiIcons.close,
                    tooltip: t.dialog_clear,
                    colors: colors,
                    enabled: enabled,
                    onTap: clear,
                  ),
              ];
              final Widget lead =
                  thumb ??
                  _PickGlyph(
                    icon: icon,
                    colors: colors,
                    seed: 'import-tile-$icon',
                    size: 38,
                    selected: selected,
                    turns: hovering && motion ? -10 / 360 : 0,
                  );
              return AnimatedOpacity(
                opacity: enabled ? 1 : 0.6,
                duration: fushiMotionDuration(context, FushiMotion.short),
                curve: FushiMotion.standard,
                child: Semantics(
                  selected: selected,
                  child: FushiCard(
                    focusId: focusId,
                    onTap: enabled ? onTap : null,
                    color: colors.container,
                    shape: fushiCoverBlockShape(
                      context,
                      FushiCoverBlockSize.half,
                    ),
                    borderRadius: BorderRadius.circular(radius),
                    padding: EdgeInsets.zero,
                    child: CustomPaint(
                      foregroundPainter: dragging
                          ? ImportDashedBorderPainter(
                              color: colors.onContainer,
                              radius: radius,
                              dashed: false,
                              strokeWidth: 3,
                              inset: 4,
                            )
                          : null,
                      // 高度由紧凑内容决定（头部 48 + 标题 + 副行 + 可选动作行），
                      // 同一行各格由 [ImportPickTileGrid] 拉成等高。
                      child: SizedBox(
                        width: double.infinity,
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              // 头部定高（= 封面缩略图高）：图标 / 缩略图贴左、动作钮
                              // 贴右，都在这一格里居中——有没有动作钮、是不是缩略图，
                              // 同一行各格的标题与副行都对齐。
                              SizedBox(
                                height: _headerHeight,
                                child: Row(
                                  children: <Widget>[
                                    lead,
                                    const Spacer(),
                                    ...trailing,
                                  ],
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: context.fushiType.titleSmall.copyWith(
                                  height: 1.2,
                                  fontWeight: FontWeight.w800,
                                  color: colors.onContainer,
                                ),
                              ),
                              if (sub != null && sub.isNotEmpty) ...<Widget>[
                                const SizedBox(height: 4),
                                Text(
                                  sub,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: context.fushiType.bodySmall.copyWith(
                                    height: 1.4,
                                    fontWeight: FontWeight.w600,
                                    color: colors.onContainer,
                                  ),
                                ),
                              ],
                              if (extra != null) ...<Widget>[
                                const SizedBox(height: 10),
                                extra,
                              ],
                              if (showGo) ...<Widget>[
                                const SizedBox(height: 12),
                                Align(
                                  alignment: AlignmentDirectional.centerEnd,
                                  child: ExcludeSemantics(
                                    child: ImportGoArrow(
                                      colors: colors,
                                      nudge: hovering,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }
}

extension on ImportPickTile {
  /// Apple：一条 inset grouped 选择行；在 [ImportPickTileGrid] 里与同组各行共用
  /// 一张分组卡，单独使用时自成一组。
  Widget _buildApple(BuildContext context) {
    final bool dragging =
        droppable &&
        isDesktopPlatform &&
        FushiFileDropTarget.dragHoveringOf(context);
    final Widget row = _ImportAppleRow(
      icon: icon,
      thumbnail: thumbnail,
      title: title,
      subtitle: subtitle,
      selected: selected,
      enabled: enabled,
      dragging: dragging,
      onTap: onTap,
      onClear: onClear,
      actions: actions,
      below: below,
      showChevron: showGo || (actions.isEmpty && below == null),
      focusId: focusId,
    );
    if (_ImportAppleGroupScope.of(context)) return row;
    return AdaptiveSettingsSection(children: <Widget>[row]);
  }
}

/// [ImportPickTile] 的等高网格：宽 ≥ 480 时一行最多 3 格，否则 2 格；只有一格
/// 时占满一行。每格等宽（末行不满时留空位，不拉宽）、同一行等高。格间
/// [importDialogRhythm]，与对话框里块与块的竖向间距同一个值。
class ImportPickTileGrid extends StatelessWidget {
  const ImportPickTileGrid({
    required this.children,
    this.groupTitle,
    super.key,
  });

  final List<Widget> children;

  /// Apple（[isGlassDesign]）下这一组的 iOS 分组标题（分组卡上方的小号
  /// secondaryLabel 字，如「书籍文件」「信息」）；MD3 色块自带视觉分组，不画。
  final String? groupTitle;

  static const double _gap = importDialogRhythm;

  @override
  Widget build(BuildContext context) {
    return FushiSkinSwitch(
      // Apple：一组带分隔线的选择行（不排网格）。
      apple: (BuildContext context) => AdaptiveSettingsSection(
        title: groupTitle,
        children: <Widget>[
          for (final Widget child in children)
            _ImportAppleGroupScope(child: child),
        ],
      ),
      material: (BuildContext context) {
        return LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final int perRow = constraints.maxWidth >= 480 ? 3 : 2;
            final int columns = children.length < perRow
                ? children.length
                : perRow;
            final List<Widget> rows = <Widget>[];
            for (int start = 0; start < children.length; start += columns) {
              final int end = start + columns > children.length
                  ? children.length
                  : start + columns;
              rows.add(
                IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      for (int i = start; i < start + columns; i++) ...<Widget>[
                        if (i > start) const SizedBox(width: _gap),
                        Expanded(
                          child: i < end
                              ? children[i]
                              : const SizedBox.shrink(),
                        ),
                      ],
                    ],
                  ),
                ),
              );
            }
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                for (int i = 0; i < rows.length; i++) ...<Widget>[
                  if (i > 0) const SizedBox(height: _gap),
                  rows[i],
                ],
              ],
            );
          },
        );
      },
    );
  }
}

/// 表单分组色块（见文件头）：块头是小 glyph + 粗标题，下面一列字段
/// （[FushiFormSection] 的节奏）。
class ImportSectionBlock extends StatelessWidget {
  const ImportSectionBlock({
    required this.tone,
    required this.children,
    this.icon,
    this.title,
    this.moreFields = const <Widget>[],
    this.moreExpanded = false,
    this.groupTitle,
    super.key,
  });

  final ImportTone tone;
  final IconData? icon;

  /// 块头标题（MD3 块内粗标题；Apple 是分组标题）。
  final String? title;

  /// [title] 为空时 Apple（[isGlassDesign]）下这一组的 iOS 分组标题（分组卡上方的小号
  /// secondaryLabel 字，如「书籍文件」「信息」）；MD3 色块自带视觉分组，不画。
  final String? groupTitle;

  final List<Widget> children;

  /// 可折叠的次要字段，接在 [children] 下面；[moreExpanded] 为 false 时收起、不占
  /// 位也不留分隔线。
  final List<Widget> moreFields;
  final bool moreExpanded;

  @override
  Widget build(BuildContext context) =>
      FushiSkinSwitch(apple: _buildApple, material: _buildMaterial);

  /// Apple：一组表单行（分组外标题 + inset grouped 分组），不画块色与 glyph。
  Widget _buildApple(BuildContext context) => AdaptiveSettingsSection(
    title: title ?? groupTitle,
    children: _rows(context),
  );

  /// 每个字段一行：输入框 / 下拉由分组排成 iOS / macOS 表单行（无填充框），其余件
  /// （提示条、按钮、组合行）按行内边距排在自己的一行里。
  List<Widget> _rows(BuildContext context) {
    final FushiAppleMetrics metrics = FushiAppleMetrics.of(context);
    final EdgeInsets padding = EdgeInsets.symmetric(
      horizontal: metrics.rowHorizontal,
      vertical: metrics.rowHorizontal * 0.75,
    );
    final List<Widget> rows = <Widget>[
      for (final Widget child in children)
        SettingsGroupField.row(child, padding: padding),
    ];
    if (moreFields.isEmpty || rows.isEmpty) return rows;
    // 折叠段贴在最后一行下面，收起时不多出一行分隔。
    final Widget last = rows.removeLast();
    return <Widget>[
      ...rows,
      Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SettingsGroupRows(children: <Widget>[last]),
          _moreFields(
            context,
            SettingsGroupRows.fields(fields: moreFields, leadingDivider: true),
          ),
        ],
      ),
    ];
  }

  Widget _moreFields(BuildContext context, Widget child) {
    final FushiSpringSpec motion = context.fushiMotion.spatialDefault;
    return FushiAnimatedSize(
      duration: motion.duration,
      curve: motion.curve,
      alignment: AlignmentDirectional.topStart,
      child: moreExpanded ? child : const SizedBox(width: double.infinity),
    );
  }

  /// 内容层（非墨水屏的 Fushi 设计）：色块本身就是分组卡，字段排成无填充框的行；
  /// 墨水屏仍是一列描边字段。
  Widget _buildMaterial(BuildContext context) => FushiContentSkinSwitch(
    apple: (BuildContext context) => _buildBlock(context, rows: true),
    material: (BuildContext context) => _buildBlock(context, rows: false),
  );

  Widget _buildBlock(BuildContext context, {required bool rows}) {
    final FushiCoverBlockColors colors = importToneColors(context, tone);
    final bool eink = isEinkTheme(context);
    final IconData? glyph = icon;
    final String? head = title;
    final double fieldGap = FushiDesignTokens.of(context).spacing.gap * 1.5;
    // 行自带左右内边距，标题与它对齐。
    final double headInset = rows
        ? FushiAppleMetrics.of(context).rowHorizontal
        : 0;
    // 色块里的填充式字段（灰底压在彩色块上发脏）：经 FushiFieldFillScope 只改
    // 字段 / 下拉的配色。墨水屏块本身就是中性色。
    Widget fields = rows
        ? SettingsGroupRows(children: _rows(context))
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              FushiFormSection(children: children),
              if (moreFields.isNotEmpty)
                _moreFields(
                  context,
                  Padding(
                    padding: EdgeInsets.only(top: fieldGap),
                    child: FushiFormSection(children: moreFields),
                  ),
                ),
            ],
          );
    if (!eink) {
      fields = FushiFieldFillScope(
        // 块色上叠 8% 块前景：同一色相里高一级的填充，静止指示线 / 标题 /
        // 尾部钮取块前景（见 fushiMd3FieldDecoration）。
        color: Color.alphaBlend(
          colors.onContainer.withValues(alpha: 0.08),
          colors.container,
        ),
        foreground: colors.onContainer,
        child: fields,
      );
    }
    // 块里的字段 / 下拉 / 分段钮读主题色：不下发块配色就拿外层配色（从深色主
    // 方式块弹出的对话框里，浅色表单块上的输入字、下拉值、未选分段成了浅色字，
    // 看不见）。与 [ImportPickBlock] / [ImportPickTile] 同样包局部配色。
    final Widget block = DecoratedBox(
      decoration: ShapeDecoration(
        color: colors.container,
        shape: fushiCoverBlockShape(
          context,
          FushiCoverBlockSize.half,
        ).copyWith(side: eink ? BorderSide(color: colors.onContainer) : null),
      ),
      child: Padding(
        // 与 [ImportPickTile] 同内边距 / 同外形（half 档色块）；排成行时左右留白由
        // 行自己给，上下只留到标题 / 首尾行。
        padding: rows
            ? EdgeInsets.only(top: head == null ? 4 : 14, bottom: 4)
            : const EdgeInsets.all(14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (head != null) ...<Widget>[
              Padding(
                padding: EdgeInsets.symmetric(horizontal: headInset),
                child: Row(
                  children: <Widget>[
                    if (glyph != null) ...<Widget>[
                      ExcludeSemantics(
                        child: ImportGlyph(
                          icon: glyph,
                          colors: colors,
                          seed: 'import-section-$head',
                          size: 30,
                        ),
                      ),
                      const SizedBox(width: 10),
                    ],
                    Expanded(
                      child: Semantics(
                        header: true,
                        child: Text(
                          head,
                          style: context.fushiType.titleSmall.copyWith(
                            fontWeight: FontWeight.w800,
                            color: colors.onContainer,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(height: rows ? 4 : 12),
            ],
            fields,
          ],
        ),
      ),
    );
    return FushiBlockColorScope(colors: colors, child: block);
  }
}

/// Apple：[ImportPickTileGrid] 给组内各行的标记（行不再自成一组）。也替分组
/// 的分隔线回答「这一行带行首图标」。
class _ImportAppleGroupScope extends InheritedWidget
    implements SettingsRowIconProbe {
  const _ImportAppleGroupScope({required super.child});

  static bool of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_ImportAppleGroupScope>() != null;

  @override
  bool get settingsRowHasIcon => true;

  @override
  bool updateShouldNotify(_ImportAppleGroupScope oldWidget) => false;
}

/// Apple：导入对话框的一条 inset grouped 选择行（共享设置行
/// [AdaptiveSettingsRow] 的 Apple 外观：行高 / 字号 / 按下高亮随 iOS 档 /
/// macOS 档）。行首是强调色 SF 图标（已选换成实心对勾，弹簧淡入切换）或
/// 缩略图；标题下是当前值 / 说明；行尾是额外动作、清除钮（已选时）或 chevron。
/// [below] 排在文字列下方（与标题左对齐），如「转录」与它的不可用说明。
class _ImportAppleRow extends StatelessWidget {
  const _ImportAppleRow({
    required this.icon,
    required this.title,
    required this.selected,
    required this.enabled,
    required this.dragging,
    required this.actions,
    required this.showChevron,
    this.thumbnail,
    this.subtitle,
    this.busy = false,
    this.onTap,
    this.onClear,
    this.below,
    this.focusId,
  });

  final IconData icon;
  final Widget? thumbnail;
  final String title;
  final String? subtitle;
  final bool busy;
  final bool selected;
  final bool enabled;
  final bool dragging;
  final VoidCallback? onTap;
  final VoidCallback? onClear;
  final List<Widget> actions;
  final Widget? below;
  final bool showChevron;

  /// 行的焦点 id（[AdaptiveSettingsRow.focusId]）：色块分支 [FushiCard] 用的
  /// 同一个 id，Apple 分支不丢。
  final FushiFocusId? focusId;

  @override
  Widget build(BuildContext context) {
    final FushiAppleMetrics metrics = FushiAppleMetrics.of(context);
    final FushiAppleColors apple = appleColorsOf(context);
    final FushiMotionScheme motion = context.fushiMotion;
    final VoidCallback? clear = onClear;
    final String? sub = subtitle;
    final Widget? extra = below;
    final Widget lead =
        thumbnail ??
        SizedBox.square(
          dimension: metrics.iconTileSize,
          child: Center(
            child: AnimatedSwitcher(
              duration: motion.spatialDefault.duration,
              switchInCurve: motion.spatialDefault.curve,
              switchOutCurve: motion.effectsFast.curve,
              transitionBuilder: (Widget child, Animation<double> animation) =>
                  ScaleTransition(
                    scale: animation,
                    child: FadeTransition(
                      opacity: fushiUnitClamped(animation),
                      child: child,
                    ),
                  ),
              child: FushiIcon(
                selected ? FushiIcons.success : icon,
                key: ValueKey<bool>(selected),
                fill: selected ? 1 : null,
                size: metrics.leadingIconSize,
                color: apple.accent,
              ),
            ),
          ),
        );
    final List<Widget> trailing = <Widget>[
      ...actions,
      if (selected && clear != null)
        FushiIconButton(
          icon: FushiIcons.cancel,
          tooltip: t.dialog_clear,
          size: metrics.leadingIconSize * 0.9,
          isWideTapArea: true,
          enabled: enabled,
          enabledColor: apple.tertiaryLabel,
          disabledColor: apple.tertiaryLabel,
          onTap: () async => clear(),
        )
      else if (showChevron && onTap != null)
        const ExcludeSemantics(child: FushiAppleChevron()),
    ];
    Widget row = AdaptiveSettingsRow(
      title: title,
      subtitle: sub == null || sub.isEmpty ? null : sub,
      leading: lead,
      titleMaxLines: 2,
      subtitleMaxLines: 2,
      subtitleLeading: busy
          ? SizedBox.square(
              dimension: 14,
              child: adaptiveIndicator(context: context, strokeWidth: 2),
            )
          : null,
      trailing: trailing.isEmpty
          ? null
          : Row(mainAxisSize: MainAxisSize.min, children: trailing),
      onTap: enabled ? onTap : null,
      focusId: focusId,
    );
    if (extra != null) {
      final FushiDesignTokens tokens = FushiDesignTokens.of(context);
      row = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          row,
          Padding(
            padding: EdgeInsetsDirectional.only(
              start:
                  metrics.rowHorizontal +
                  metrics.iconTileSize +
                  tokens.spacing.gap +
                  4,
              end: metrics.rowHorizontal,
              bottom: metrics.rowVertical + 2,
            ),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: extra,
            ),
          ),
        ],
      );
    }
    return AnimatedOpacity(
      opacity: enabled ? 1 : 0.5,
      duration: fushiMotionDuration(context, FushiMotion.short),
      curve: FushiMotion.standard,
      child: Semantics(
        selected: selected,
        child: AnimatedContainer(
          duration: fushiMotionDuration(context, FushiMotion.short),
          curve: FushiMotion.standard,
          foregroundDecoration: BoxDecoration(
            color: dragging
                ? apple.accent.withValues(alpha: 0.14)
                : apple.accent.withValues(alpha: 0),
          ),
          child: row,
        ),
      ),
    );
  }
}
