import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show FontFeature, PathMetric;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/media/audiobook/mining_sentence_draft.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_audio_source.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_capabilities.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_controller.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_mosaic.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_dropdown.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_chips.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi_anki/fushi_anki_core.dart' show MiningMosaicRegion;
import 'package:fushi_engine/mining/immersion_mining_request.dart'
    show VideoMiningImageMode;

/// 制卡时间标签：`mm:ss.ss`（满一小时加 `h:`），与播放器 / 字幕时间轴同一读法。
String formatAdvancedMiningTime(int ms) {
  final int clamped = ms < 0 ? 0 : ms;
  final int hours = clamped ~/ 3600000;
  final int minutes = (clamped ~/ 60000) % 60;
  final double seconds = (clamped % 60000) / 1000;
  final String ss = seconds.toStringAsFixed(2).padLeft(5, '0');
  final String mm = minutes.toString().padLeft(2, '0');
  return hours > 0 ? '$hours:$mm:$ss' : '$mm:$ss';
}

/// 时长标签：`4.2 s`。
String formatAdvancedMiningDuration(int ms) =>
    '${(ms / 1000).toStringAsFixed(1)} s';

/// 微调按钮文案：`−0.25s` / `+0.1s`（用真正的减号，与「−」字形对齐）。
String formatAdvancedMiningStep(int ms, {required bool forward}) {
  final String value = formatAdvancedMiningStepSize(ms);
  return forward ? '+$value' : '−$value';
}

/// 步长文案：`0.05s` / `0.1s` / `0.25s` / `1s`（去掉多余的尾零）。
String formatAdvancedMiningStepSize(int ms) {
  String value = (ms / 1000).toStringAsFixed(2);
  if (value.contains('.')) {
    value = value
        .replaceFirst(RegExp(r'0+$'), '')
        .replaceFirst(RegExp(r'\.$'), '');
  }
  return '${value}s';
}

/// 视频图片方式的显示名。
String videoImageModeLabel(VideoMiningImageMode mode) {
  switch (mode) {
    case VideoMiningImageMode.gif:
      return t.popup_advanced_mining_image_mode_animated;
    case VideoMiningImageMode.videoClip:
      return t.popup_advanced_mining_image_mode_clip;
    case VideoMiningImageMode.currentFrame:
      return t.popup_advanced_mining_image_mode_lookup_frame;
    case VideoMiningImageMode.subtitleStart:
      return t.popup_advanced_mining_image_mode_subtitle_start;
  }
}

/// 漫画取景方式的显示名。[screenshot] = 框的是截屏识字的截图（「整页」叫「整张截图」）。
String mangaCropChoiceLabel(MangaCropChoice choice, {bool screenshot = false}) {
  switch (choice) {
    case MangaCropChoice.wholePage:
      return screenshot
          ? t.popup_advanced_mining_crop_whole_screenshot
          : t.popup_advanced_mining_crop_whole_page;
    case MangaCropChoice.panel:
      return t.popup_advanced_mining_crop_panel;
    case MangaCropChoice.textArea:
      return t.popup_advanced_mining_crop_text_area;
    case MangaCropChoice.custom:
      return t.popup_advanced_mining_crop_custom;
    case MangaCropChoice.none:
      return t.popup_advanced_mining_image_none;
  }
}

/// 句子分区标题行右侧的计数：`已选 3 句 · 4.2 s`（有音频区间时带时长）。
String advancedMiningSentenceSummary(AdvancedMiningController c) {
  final String count = t.popup_advanced_mining_sentence_count(
    count: c.sentenceCount,
  );
  final AdvancedMiningAudioWindow? w = c.audioWindow;
  if (w == null || c.omitAudio) return count;
  return '$count · ${formatAdvancedMiningDuration(w.durationMs)}';
}

// ───────────────────────────── 共用外壳 ─────────────────────────────

/// 一个分区的色块卡 + 标题行。[embedded] 时（窄屏摘要行展开后的内容）不画卡、不画
/// 标题——摘要行本身就是标题，再套一层卡会出现「卡里套卡」。
class AdvancedMiningSectionShell extends StatelessWidget {
  const AdvancedMiningSectionShell({
    super.key,
    required this.title,
    required this.child,
    this.trailing,
    this.embedded = false,
    this.expandChild = false,
  });

  final String title;
  final Widget? trailing;
  final Widget child;
  final bool embedded;

  /// 子内容是否撑满剩余高度（宽屏左栏的裁切工作区）。
  final bool expandChild;

  @override
  Widget build(BuildContext context) {
    if (embedded) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        child: child,
      );
    }
    final Widget header = Row(
      children: <Widget>[
        Expanded(
          child: Text(title, style: context.fushiType.titleSmallEmphasized),
        ),
        if (trailing != null) Flexible(child: trailing!),
      ],
    );
    return FushiCard(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      borderRadius: const BorderRadius.all(Radius.circular(20)),
      child: Column(
        mainAxisSize: expandChild ? MainAxisSize.max : MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          header,
          const SizedBox(height: 10),
          if (expandChild) Expanded(child: child) else child,
        ],
      ),
    );
  }
}

/// 分区里的选项胶囊（「跟随句子 / 不要」「动图 / 视频片段 …」）。按下回弹走
/// [FushiPressScale]，与卡片同一套按压语言。
class AdvancedMiningChoiceChip extends StatelessWidget {
  const AdvancedMiningChoiceChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onSelected,
  });

  final String label;
  final bool selected;

  /// null = 禁用（锁住 / 该方式此刻不可选）。
  final VoidCallback? onSelected;

  @override
  Widget build(BuildContext context) => FushiPressScale(
    enabled: onSelected != null,
    child: FushiChoiceChip(
      label: Text(label),
      selected: selected,
      showCheckmark: false,
      onSelected: onSelected == null ? null : (_) => onSelected!(),
    ),
  );
}

/// 「标签」小字（labelMedium + onSurfaceVariant）。
Widget _caption(BuildContext context, String text, {TextAlign? align}) => Text(
  text,
  textAlign: align,
  style: context.fushiType.labelMedium.copyWith(
    color: Theme.of(context).colorScheme.onSurfaceVariant,
  ),
);

/// 起止 / 首尾帧的小号微调按钮（tonal XS 胶囊）。[child] 是文案或图标。
Widget _nudgeButton({
  required Widget child,
  required String tooltip,
  required VoidCallback? onPressed,
}) => FushiTooltip(
  message: tooltip,
  child: FushiFilledButton.tonal(
    size: FushiButtonSize.xs,
    onPressed: onPressed,
    child: child,
  ),
);

// ───────────────────────────── 句子 ─────────────────────────────

/// 句子分区：前文 / 当前句 / 后文一句一卡，两端是「加前一句 / 加后一句」虚线按钮，
/// 每句右侧编辑与 ×（最外侧 × = 少要一句；中间 × = 移除，留删除线 + 恢复）。
///
/// 行为沿用原「调整上下文」对话框：当前句 primary 色块 + 查词高亮（offset 命中优先、
/// 失配回退 indexOf）、同一时刻只编辑一句、编辑态锁住外层控件。
class AdvancedMiningSentencePanel extends StatelessWidget {
  const AdvancedMiningSentencePanel({
    super.key,
    required this.controller,
    required this.matched,
    this.showShortcutHint = false,
    this.embedded = false,
  });

  final AdvancedMiningController controller;
  final String matched;
  final bool showShortcutHint;
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final AdvancedMiningController c = controller;
    if (c.sentenceLoading) {
      return AdvancedMiningSectionShell(
        title: t.popup_advanced_mining_sentence_section,
        embedded: embedded,
        child: const SizedBox(
          height: 80,
          child: FushiLoadingView(compact: true),
        ),
      );
    }
    final List<Widget> cards = <Widget>[
      for (int i = 0; i < c.prev.length; i++)
        _sentenceCard(
          context,
          slot: SentenceContextSlot.prev,
          index: i,
          text: c.prev[i],
          removed: c.prevRemoved[i],
        ),
      _sentenceCard(
        context,
        slot: SentenceContextSlot.current,
        index: 0,
        text: c.current,
        removed: false,
      ),
      for (int i = 0; i < c.next.length; i++)
        _sentenceCard(
          context,
          slot: SentenceContextSlot.next,
          index: i,
          text: c.next[i],
          removed: c.nextRemoved[i],
        ),
    ];
    final List<Widget> column = <Widget>[
      Center(
        child: _DashedAddButton(
          label: t.popup_ctx_prev_plus,
          onPressed: c.sentencesFrozen || c.prevAtMax
              ? null
              : () => unawaited(c.adjustContext(prevDir: true, plus: true)),
        ),
      ),
    ];
    for (int i = 0; i < cards.length; i++) {
      column.add(const SizedBox(height: 8));
      // 首屏错峰进场；加减句后补进来的卡在进场窗口外，瞬间出现不拖影。
      column.add(FushiStaggeredEntrance(index: i + 1, child: cards[i]));
    }
    column
      ..add(const SizedBox(height: 8))
      ..add(
        Center(
          child: _DashedAddButton(
            label: t.popup_ctx_next_plus,
            onPressed: c.sentencesFrozen || c.nextAtMax
                ? null
                : () => unawaited(c.adjustContext(prevDir: false, plus: true)),
          ),
        ),
      );
    if (c.contextLocked case final bool contextLocked) {
      column
        ..add(const SizedBox(height: 12))
        ..add(
          Center(
            child: AdvancedMiningChoiceChip(
              label: t.popup_ctx_lock,
              selected: contextLocked,
              onSelected: c.locked
                  ? null
                  : () => unawaited(c.setContextLocked(!contextLocked)),
            ),
          ),
        )
        ..add(const SizedBox(height: 4))
        ..add(
          _caption(
            context,
            contextLocked ? t.popup_ctx_locked_hint : t.popup_ctx_lock_hint,
            align: TextAlign.center,
          ),
        );
    }
    if (showShortcutHint) {
      column
        ..add(const SizedBox(height: 12))
        ..add(
          _caption(
            context,
            t.popup_advanced_mining_sentence_shortcut_hint,
            align: TextAlign.center,
          ),
        );
    }
    return AdvancedMiningSectionShell(
      title: t.popup_advanced_mining_sentence_section,
      embedded: embedded,
      trailing: _caption(context, advancedMiningSentenceSummary(c)),
      // 加减句子时整列高度跟着长缩（M3E spatial 弹簧），而不是跳变。
      child: FushiAnimatedSize(
        duration: context.fushiMotion.spatialDefault.duration,
        curve: context.fushiMotion.spatialDefault.curve,
        alignment: Alignment.topCenter,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: column,
        ),
      ),
    );
  }

  Widget _sentenceCard(
    BuildContext context, {
    required SentenceContextSlot slot,
    required int index,
    required String text,
    required bool removed,
  }) {
    final AdvancedMiningController c = controller;
    final bool current = slot == SentenceContextSlot.current;
    final bool editingThis = c.editSlot == slot && c.editIndex == index;
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final String label = switch (slot) {
      SentenceContextSlot.prev => t.popup_ctx_box_prev,
      SentenceContextSlot.current => t.popup_ctx_box_current,
      SentenceContextSlot.next => t.popup_ctx_box_next,
    };
    final Color? onPrimary = fushiCardToneColors(
      context,
      FushiCardTone.primary,
    )?.onContainer;
    // 前文 / 后文清空了文字（只去字幕、保留这句音频）：显示占位说明，否则卡片正文
    // 是空的，用户看不出这句还占着音频。与「移除」正交：清空后又被移除的句子同样
    // 显示占位，再叠删除线——点「恢复」回到的正是这张占位卡。
    final bool textCleared = !current && text.trim().isEmpty;
    final Widget body = editingThis
        ? _SentenceEditor(controller: c)
        : current
        ? _highlightedCurrent(context)
        : textCleared
        ? Text(
            t.popup_ctx_sentence_text_cleared,
            style: context.fushiType.bodyMedium.copyWith(
              fontStyle: FontStyle.italic,
              decoration: removed ? TextDecoration.lineThrough : null,
              color: removed
                  ? scheme.onSurfaceVariant.withValues(alpha: 0.6)
                  : scheme.onSurfaceVariant,
            ),
          )
        : Text(
            text,
            style: removed
                ? context.fushiType.bodyMedium.copyWith(
                    decoration: TextDecoration.lineThrough,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
                  )
                : context.fushiType.bodyMedium.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
          );
    final List<Widget> actions = <Widget>[
      // 已移除的句子不给编辑——先恢复再改，免得改了一句看不见效果的文本。
      if (c.sentenceSection?.editSentence != null && !removed && !editingThis)
        _iconAction(
          context,
          tooltip: t.popup_ctx_edit_start,
          icon: FushiIcons.edit,
          onPressed: c.sentencesFrozen
              ? null
              : () => c.startEdit(slot, index, text),
        ),
      if (!current && !editingThis && removed)
        _iconAction(
          context,
          tooltip: t.popup_ctx_sentence_restore,
          icon: FushiIcons.undo,
          onPressed: c.sentencesFrozen
              ? null
              : () => unawaited(c.setSentenceRemoved(slot, index, false)),
        )
      else if (!current && !editingThis && c.canDismiss(slot, index))
        _iconAction(
          context,
          tooltip: t.popup_ctx_sentence_remove,
          icon: FushiIcons.close,
          onPressed: c.sentencesFrozen
              ? null
              : () => unawaited(c.dismissSentence(slot, index)),
        ),
    ];
    return FushiCard(
      padding: EdgeInsets.fromLTRB(16, current ? 12 : 10, 8, current ? 12 : 10),
      tone: current ? FushiCardTone.primary : FushiCardTone.neutral,
      // 句子卡嵌在分区卡里：取设计令牌的「分组里再嵌一层」面，与分区卡分得开。
      color: current ? null : FushiDesignTokens.of(context).surfaces.card,
      borderRadius: const BorderRadius.all(Radius.circular(14)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  label,
                  style: current
                      ? context.fushiType.labelMediumEmphasized.copyWith(
                          color: onPrimary,
                        )
                      : context.fushiType.labelSmall.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                ),
                const SizedBox(height: 4),
                // 进入 / 退出编辑态：输入框与正文之间做尺寸切换（M3E spring）。
                FushiAnimatedSize(
                  duration: context.fushiMotion.spatialDefault.duration,
                  curve: context.fushiMotion.spatialDefault.curve,
                  alignment: Alignment.topCenter,
                  child: body,
                ),
              ],
            ),
          ),
          ...actions,
        ],
      ),
    );
  }

  /// 句子卡右侧的小图标按钮：视觉取 M3E 图标按钮 XS 档（32），命中区补足到 48
  /// （命中区 ≥48dp 硬规则；× 是删整句的唯一入口，点不中就只能去清空文字）。
  /// 两套设计的命中区差异由 [FushiIconButtonControl.paddedTapTarget] 收着。
  Widget _iconAction(
    BuildContext context, {
    required String tooltip,
    required IconData icon,
    required VoidCallback? onPressed,
  }) {
    return FushiIconButtonControl(
      tooltip: tooltip,
      size: ButtonSizeVariant.xSmall,
      paddedTapTarget: true,
      onPressed: onPressed,
      icon: FushiIcon(icon, size: 18),
    );
  }

  /// 当前句里把查到的词高亮：offset 命中优先（offset 处正好是 matched），失配回退
  /// indexOf，再失配整句无高亮——与旧 popup.js `buildHighlightedCurrentText` 同容错。
  Widget _highlightedCurrent(BuildContext context) {
    final String text = controller.current;
    final ColorScheme scheme = Theme.of(context).colorScheme;
    // 当前句卡是 primary 色块：正文跟随卡片配对前景（bodyMedium 自带页面前景色，
    // 不覆盖会在自定义主题下深底黑字，HBK-AUDIT-022）。
    final TextStyle base = context.fushiType.bodyMedium.copyWith(
      fontWeight: FontWeight.w500,
      color: fushiCardToneColors(context, FushiCardTone.primary)?.onContainer,
    );
    // M3E：命中词用 tertiaryContainer 饱和色块，落在 primaryContainer 的当前句卡上
    // 仍分得清层次。
    final TextStyle hl = base.copyWith(
      color: scheme.onTertiaryContainer,
      fontWeight: FontWeight.w700,
      backgroundColor: scheme.tertiaryContainer,
    );
    int start = -1;
    if (matched.isNotEmpty && text.isNotEmpty) {
      final int? off = controller.currentOffset;
      if (off != null &&
          off >= 0 &&
          off + matched.length <= text.length &&
          text.substring(off, off + matched.length) == matched) {
        start = off;
      } else {
        start = text.indexOf(matched);
      }
    }
    if (start < 0) return Text(text, style: base);
    return Text.rich(
      TextSpan(
        style: base,
        children: <TextSpan>[
          TextSpan(text: text.substring(0, start)),
          TextSpan(
            text: text.substring(start, start + matched.length),
            style: hl,
          ),
          TextSpan(text: text.substring(start + matched.length)),
        ],
      ),
    );
  }
}

/// 编辑态的卡内容：多行输入框 + 「（恢复原文）/ 放弃修改 / 确认修改」。确认按钮独立
/// 于底部主按钮：用户要的是「先确认这一句改完了」，改完还能继续加减句子、再改别的句子。
///
/// 控制器只在状态变化时 notify，打字不会触发重建；清空提示与「恢复原文」都取决于
/// 输入框当前内容，故用 [ValueListenableBuilder] 直接监听输入框。
class _SentenceEditor extends StatelessWidget {
  const _SentenceEditor({required this.controller});

  final AdvancedMiningController controller;

  @override
  Widget build(BuildContext context) {
    final TextEditingController edit = controller.editController!;
    final SentenceContextSlot? slot = controller.editSlot;
    // 清空提示与「恢复原文」同一口径：只有宿主支持「清空保留音频」语义才提示；旧宿主
    // 清空 = 还原原句，提示「音频仍会保留」会与实际结果不符。
    final bool clearKeepsAudioSlot =
        controller.clearKeepsAudio &&
        slot != null &&
        slot != SentenceContextSlot.current;
    final String? original = slot == null
        ? null
        : controller.originalOf(slot, controller.editIndex);
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: edit,
      builder: (BuildContext context, TextEditingValue value, Widget? _) {
        final bool empty = value.text.trim().isEmpty;
        final bool showRestore =
            original != null && original.trim() != value.text.trim();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            FushiTextFieldControl(
              controller: edit,
              autofocus: true,
              minLines: 2,
              maxLines: null,
              keyboardType: TextInputType.multiline,
              textInputAction: TextInputAction.newline,
              style: context.fushiType.bodyMedium,
              decoration: InputDecoration(
                border: const FushiOutlinedFieldBorder(),
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                // 正要清空前文 / 后文时提示：清空只去文字、音频保留，删整句走 ×。
                helperText: clearKeepsAudioSlot && empty
                    ? t.popup_ctx_edit_clear_keeps_audio_hint
                    : null,
                helperMaxLines: 3,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                if (showRestore)
                  FushiTextButton(
                    onPressed: controller.busy
                        ? null
                        : controller.restoreEditToOriginal,
                    child: Text(t.popup_ctx_edit_restore_original),
                  ),
                FushiTextButton(
                  onPressed: controller.busy ? null : controller.cancelEdit,
                  child: Text(t.popup_ctx_edit_cancel),
                ),
                FushiFilledButton(
                  onPressed: controller.busy
                      ? null
                      : () => unawaited(controller.commitEdit()),
                  child: Text(t.popup_ctx_edit_confirm),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}

/// 列表两端的「加前一句 / 加后一句」：虚线描边胶囊（交互稿 ①），表达「这里还能再接
/// 一句」的占位感，与实线的句子卡区分开。
class _DashedAddButton extends StatelessWidget {
  const _DashedAddButton({required this.label, required this.onPressed});

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool enabled = onPressed != null;
    return FushiPressScale(
      enabled: enabled,
      child: CustomPaint(
        painter: _DashedRRectPainter(
          color: enabled
              ? scheme.outline
              : scheme.outline.withValues(alpha: 0.38),
        ),
        child: FushiTextButton.icon(
          onPressed: onPressed,
          size: FushiButtonSize.xs,
          // BUG-3211：XS 档把高度钉死在 32，长文案一折行第二行就被裁掉。放开最大
          // 高度，单行时仍是 32 高，折行时跟着文字长。
          style: const ButtonStyle(
            maximumSize: WidgetStatePropertyAll<Size>(Size.infinite),
            padding: WidgetStatePropertyAll<EdgeInsetsGeometry>(
              EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            ),
          ),
          icon: const FushiIcon(FushiIcons.add, size: 18),
          label: Text(label, textAlign: TextAlign.center),
        ),
      ),
    );
  }
}

class _DashedRRectPainter extends CustomPainter {
  const _DashedRRectPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final Paint paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final Path path = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          Offset.zero & size,
          Radius.circular(math.min(size.height / 2, 16)),
        ),
      );
    const double dash = 4;
    const double gap = 3;
    for (final PathMetric metric in path.computeMetrics()) {
      double d = 0;
      while (d < metric.length) {
        canvas.drawPath(metric.extractPath(d, d + dash), paint);
        d += dash + gap;
      }
    }
  }

  @override
  bool shouldRepaint(_DashedRRectPainter oldDelegate) =>
      oldDelegate.color != color;
}

// ───────────────────────────── 卡组 ─────────────────────────────

/// 卡组分区：下拉（没连过 Anki 时只显示默认名 + 提示）、「同时设为默认卡组」、
/// 覆写提示。
class AdvancedMiningDeckPanel extends StatelessWidget {
  const AdvancedMiningDeckPanel({
    super.key,
    required this.controller,
    this.embedded = false,
  });

  final AdvancedMiningController controller;
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final AdvancedMiningController c = controller;
    final AdvancedMiningDeckSection deck = c.deckSection!;
    final List<String> options = <String>[
      ...deck.decks,
      if (c.deckName != null && !deck.decks.contains(c.deckName)) c.deckName!,
    ];
    final List<Widget> children = <Widget>[
      if (deck.decks.isEmpty) ...<Widget>[
        Text(c.deckName ?? '—', style: context.fushiType.bodyLargeEmphasized),
        const SizedBox(height: 4),
        _caption(context, t.popup_advanced_mining_deck_unavailable),
      ] else
        // 受控下拉（selected 跟着控制器走）：「恢复默认」后不用重建控件就能回到默认值。
        GamepadMenuDropdown<String>(
          entries: <GamepadDropdownEntry<String>>[
            for (final String name in options) (value: name, label: name),
          ],
          selected: c.deckName,
          enabled: !c.locked,
          onChanged: c.selectDeck,
        ),
      if (deck.setDefaultDeck != null && deck.decks.isNotEmpty)
        _DefaultDeckToggle(controller: c),
      const SizedBox(height: 4),
      _caption(context, t.popup_advanced_mining_deck_overwrite_hint),
    ];
    return AdvancedMiningSectionShell(
      title: t.popup_advanced_mining_deck_section,
      embedded: embedded,
      trailing: _caption(context, t.popup_advanced_mining_deck_scope_hint),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }
}

class _DefaultDeckToggle extends StatelessWidget {
  const _DefaultDeckToggle({required this.controller});

  final AdvancedMiningController controller;

  @override
  Widget build(BuildContext context) {
    final AdvancedMiningController c = controller;
    // 选的就是当前默认卡组时这个选项没有意义（设成它自己），禁用而不是隐藏：
    // 隐藏会让控件在用户切换下拉时跳来跳去。
    final bool changed =
        c.deckName != null && c.deckName != c.deckSection?.defaultDeckName;
    final bool enabled = changed && !c.locked;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: MergeSemantics(
        child: InkWell(
          borderRadius: const BorderRadius.all(Radius.circular(8)),
          onTap: enabled
              ? () => c.toggleDeckAsDefault(!c.setDeckAsDefault)
              : null,
          child: Row(
            children: <Widget>[
              FushiCheckbox(
                value: changed && c.setDeckAsDefault,
                onChanged: enabled
                    ? (bool? v) => c.toggleDeckAsDefault(v ?? false)
                    : null,
              ),
              Flexible(
                child: Text(
                  t.popup_advanced_mining_deck_set_default,
                  style: context.fushiType.bodyMedium.copyWith(
                    color: enabled
                        ? null
                        : Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ───────────────────────────── 单词音频 ─────────────────────────────

/// 一条单词音频候选的显示名：「源名 · 变体」；两者都空（别的设备给的默认一条）时
/// 显示「默认音源」。
String advancedMiningWordAudioLabel(AdvancedMiningWordAudioChoice choice) {
  final String name = choice.name.trim();
  final String variant = choice.variant.trim();
  if (name.isEmpty && variant.isEmpty) {
    return t.popup_advanced_mining_word_audio_default_source;
  }
  if (name.isEmpty) return variant;
  if (variant.isEmpty) return name;
  return '$name · $variant';
}

/// 整列候选的显示名（与 [AdvancedMiningController.wordAudioChoices] 逐位对应）。
/// 显示名撞车的（没起名、同 host 的两个模板源都显示成 host）补上它在音频源设置里
/// 的序号「#n」；同一个源内仍撞车的再补出现次序，保证每行都分得出来。
List<String> advancedMiningWordAudioLabels(
  List<AdvancedMiningWordAudioChoice> choices,
) {
  List<String> labels = <String>[
    for (final AdvancedMiningWordAudioChoice c in choices)
      advancedMiningWordAudioLabel(c),
  ];
  Map<String, int> counts(List<String> xs) {
    final Map<String, int> m = <String, int>{};
    for (final String x in xs) {
      m[x] = (m[x] ?? 0) + 1;
    }
    return m;
  }

  Map<String, int> n = counts(labels);
  labels = <String>[
    for (final (int i, String l) in labels.indexed)
      (n[l] ?? 0) > 1 && choices[i].sourceIndex >= 0
          ? '$l · #${choices[i].sourceIndex + 1}'
          : l,
  ];
  n = counts(labels);
  final Map<String, int> seen = <String, int>{};
  return <String>[
    for (final String l in labels)
      if ((n[l] ?? 0) > 1) '$l (${seen[l] = (seen[l] ?? 0) + 1})' else l,
  ];
}

/// 窄屏摘要行的值：选中的源 / 「不要」/ 「暂无」。
String advancedMiningWordAudioSummary(AdvancedMiningController c) {
  if (c.omitWordAudio) return t.popup_advanced_mining_audio_none;
  if (!c.wordAudioLoaded) return '…';
  if (c.selectedWordAudio == null) {
    return t.popup_advanced_mining_word_audio_unavailable;
  }
  return advancedMiningWordAudioLabels(c.wordAudioChoices)[c.wordAudioIndex];
}

/// 单词音频分区：每个启用音频源解析出的候选一行一条（左侧试听钮、右侧选中标记），
/// 末尾一条「不要」。点行 = 选中并试听，与查词弹窗 ♪ 的「选择音频源」菜单同一份数据。
class AdvancedMiningWordAudioPanel extends StatelessWidget {
  const AdvancedMiningWordAudioPanel({
    super.key,
    required this.controller,
    required this.onPreview,
    this.embedded = false,
  });

  final AdvancedMiningController controller;

  /// 试听第 i 条（由对话框统一处理播放失败提示）。
  final ValueChanged<int> onPreview;
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final AdvancedMiningController c = controller;
    final List<String> labels = advancedMiningWordAudioLabels(
      c.wordAudioChoices,
    );
    final Widget body;
    if (!c.wordAudioLoaded) {
      body = const SizedBox(
        height: 56,
        child: Center(child: FushiLoadingView(compact: true)),
      );
    } else {
      body = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (c.wordAudioChoices.isEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: _caption(
                context,
                t.popup_advanced_mining_word_audio_unavailable,
              ),
            ),
          for (final (int i, String label) in labels.indexed)
            _WordAudioRow(
              label: label,
              selected: c.wordAudioIndex == i,
              loading: c.wordAudioPreviewing == i,
              onPreview: c.locked ? null : () => onPreview(i),
              onSelect: c.locked ? null : () => c.selectWordAudio(i),
            ),
          _WordAudioRow(
            label: t.popup_advanced_mining_audio_none,
            selected: c.omitWordAudio,
            onSelect: c.locked
                ? null
                : () => c.selectWordAudio(
                    AdvancedMiningController.kWordAudioOmitted,
                  ),
          ),
          if (c.wordAudioChoices.length > 1) ...<Widget>[
            const SizedBox(height: 6),
            _caption(context, t.popup_advanced_mining_word_audio_hint),
          ],
        ],
      );
    }
    return AdvancedMiningSectionShell(
      title: t.popup_advanced_mining_word_audio_section,
      embedded: embedded,
      child: FushiAnimatedSize(
        duration: context.fushiMotion.spatialDefault.duration,
        curve: context.fushiMotion.spatialDefault.curve,
        alignment: Alignment.topCenter,
        child: body,
      ),
    );
  }
}

/// 单词音频的一行：试听钮（「不要」那行没有）+ 源名 + 选中勾。点行选中并试听，
/// 点试听钮只试听（同样会选中，见 [AdvancedMiningController.previewWordAudio]）。
class _WordAudioRow extends StatelessWidget {
  const _WordAudioRow({
    required this.label,
    required this.selected,
    required this.onSelect,
    this.onPreview,
    this.loading = false,
  });

  final String label;
  final bool selected;
  final VoidCallback? onSelect;

  /// null = 这一行不能试听（「不要」）或已锁住。
  final VoidCallback? onPreview;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final VoidCallback? tap = onPreview ?? onSelect;
    return Semantics(
      selected: selected,
      button: true,
      label: label,
      excludeSemantics: true,
      onTap: tap,
      child: FushiPressScale(
        enabled: tap != null,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: const BorderRadius.all(Radius.circular(14)),
            onTap: tap,
            child: AnimatedContainer(
              duration: fushiMotionDuration(context, FushiMotion.short),
              curve: FushiMotion.standard,
              constraints: const BoxConstraints(minHeight: 48),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: selected
                    ? scheme.secondaryContainer
                    : Colors.transparent,
                borderRadius: const BorderRadius.all(Radius.circular(14)),
              ),
              child: Row(
                children: <Widget>[
                  SizedBox(
                    width: 36,
                    height: 36,
                    child: onPreview == null && !loading
                        ? FushiIcon(
                            FushiIcons.close,
                            size: 18,
                            color: scheme.onSurfaceVariant,
                          )
                        : loading
                        ? const Center(child: FushiLoadingView(compact: true))
                        : FushiIconButtonControl(
                            tooltip: t.popup_ctx_preview_audio,
                            padding: EdgeInsets.zero,
                            onPressed: onPreview,
                            icon: const FushiIcon(FushiIcons.play, size: 20),
                          ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: context.fushiType.bodyMedium.copyWith(
                        color: selected
                            ? scheme.onSecondaryContainer
                            : scheme.onSurface,
                      ),
                    ),
                  ),
                  AnimatedOpacity(
                    opacity: selected ? 1 : 0,
                    duration: fushiMotionDuration(context, FushiMotion.short),
                    child: FushiIcon(
                      FushiIcons.check,
                      size: 20,
                      color: scheme.onSecondaryContainer,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ───────────────────────────── 句子音频 ─────────────────────────────

/// 句子音频分区：「跟随句子 / 不要」、区间条、起止各 ±一步、时间标签、试听。
class AdvancedMiningAudioPanel extends StatelessWidget {
  const AdvancedMiningAudioPanel({
    super.key,
    required this.controller,
    required this.onTogglePreview,
    this.embedded = false,
  });

  final AdvancedMiningController controller;

  /// 试听 / 停止（由对话框统一处理「没有可试听的音频」提示）。
  final VoidCallback onTogglePreview;
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final AdvancedMiningController c = controller;
    final Widget choices = Wrap(
      spacing: 6,
      runSpacing: 6,
      alignment: WrapAlignment.end,
      children: <Widget>[
        AdvancedMiningChoiceChip(
          label: t.popup_advanced_mining_audio_follow,
          selected: !c.omitAudio,
          onSelected: c.locked ? null : () => c.setOmitAudio(false),
        ),
        AdvancedMiningChoiceChip(
          label: t.popup_advanced_mining_audio_none,
          selected: c.omitAudio,
          onSelected: c.locked ? null : () => c.setOmitAudio(true),
        ),
      ],
    );
    final Widget details;
    if (c.omitAudio || !(c.audioSection?.adjustable ?? true)) {
      details = const SizedBox.shrink();
    } else if (!c.audioLoaded) {
      details = const SizedBox(
        height: 56,
        child: Center(child: FushiLoadingView(compact: true)),
      );
    } else if (c.audioWindow == null) {
      details = Padding(
        padding: const EdgeInsets.only(top: 4),
        child: _caption(context, t.popup_advanced_mining_audio_unavailable),
      );
    } else {
      details = _AudioDetails(controller: c, onTogglePreview: onTogglePreview);
    }
    return AdvancedMiningSectionShell(
      title: t.popup_advanced_mining_audio_section,
      embedded: embedded,
      trailing: embedded ? null : choices,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (embedded) ...<Widget>[choices, const SizedBox(height: 10)],
          AdvancedMiningAudioSourceChips(controller: c),
          FushiAnimatedSize(
            duration: context.fushiMotion.spatialDefault.duration,
            curve: context.fushiMotion.spatialDefault.curve,
            alignment: Alignment.topCenter,
            child: details,
          ),
        ],
      ),
    );
  }
}

class _AudioDetails extends StatelessWidget {
  const _AudioDetails({
    required this.controller,
    required this.onTogglePreview,
  });

  final AdvancedMiningController controller;
  final VoidCallback onTogglePreview;

  @override
  Widget build(BuildContext context) {
    final AdvancedMiningController c = controller;
    final AdvancedMiningAudioWindow w = c.audioWindow!;
    final int step = c.audioNudgeStepMs;
    // 修饰键在按下那一刻读：Shift ×10、Ctrl / ⌘ 细调（反馈 66LR2RsYcl）。
    VoidCallback? nudge(bool start, bool forward) => c.locked
        ? null
        : () {
            final int s = scaleAdvancedMiningStepMs(
              step,
              currentAdvancedMiningStepScale(),
              minMs: kAdvancedMiningAudioDragSnapMs,
            );
            c.nudgeAudioEdge(start: start, deltaMs: forward ? s : -s);
          };
    Widget edge(String label, {required bool start}) => Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _caption(context, label),
        const SizedBox(width: 6),
        _nudgeButton(
          child: Text(formatAdvancedMiningStep(step, forward: false)),
          tooltip:
              '$label · ${t.popup_advanced_mining_audio_earlier} '
              '${formatAdvancedMiningStep(step, forward: false)}\n'
              '${t.popup_advanced_mining_step_modifier_hint}',
          onPressed: nudge(start, false),
        ),
        const SizedBox(width: 4),
        _nudgeButton(
          child: Text(formatAdvancedMiningStep(step, forward: true)),
          tooltip:
              '$label · ${t.popup_advanced_mining_audio_later} '
              '${formatAdvancedMiningStep(step, forward: true)}\n'
              '${t.popup_advanced_mining_step_modifier_hint}',
          onPressed: nudge(start, true),
        ),
      ],
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (c.previewLimitMs > 0)
          Row(
            children: <Widget>[
              Text(t.popup_ctx_preview_audio),
              Expanded(
                child: adaptiveSlider(
                  context: context,
                  max: c.previewLimitMs.toDouble(),
                  value: c.previewOffsetMs.toDouble(),
                  onChanged: c.locked
                      ? null
                      : (double ms) => c.setPreviewOffset(ms.round()),
                  onChangeEnd: c.locked
                      ? null
                      : (double ms) => unawaited(c.seekPreview(ms.round())),
                ),
              ),
              Text('${(c.previewOffsetMs / 1000).toStringAsFixed(2)} s'),
            ],
          ),
        Row(
          children: <Widget>[
            AdvancedMiningPreviewButton(
              previewing: c.previewing,
              onPressed: c.locked ? null : onTogglePreview,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: AdvancedMiningRangeBar(
                window: w,
                startDeltaMs: c.audioStartDeltaMs,
                endDeltaMs: c.audioEndDeltaMs,
                stepMs: step,
                onEdgeChanged: c.locked
                    ? null
                    : ({
                        required bool start,
                        required int deltaMs,
                        required bool live,
                      }) => c.setAudioEdgeDelta(
                        start: start,
                        deltaMs: deltaMs,
                        describe: !live,
                      ),
                onEdgeDragEnd: () => unawaited(c.refreshAudioWindow()),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          spacing: 12,
          runSpacing: 8,
          children: <Widget>[
            edge(t.popup_advanced_mining_audio_start, start: true),
            edge(t.popup_advanced_mining_audio_end, start: false),
          ],
        ),
        const SizedBox(height: 8),
        // 微调步长（反馈 3_VB7kAeHj）：0.05–1 s 五档，宿主记住上次选择。
        Row(
          children: <Widget>[
            _caption(context, t.popup_advanced_mining_audio_step),
            const SizedBox(width: 8),
            Expanded(
              child: adaptiveSegmentedButton<int>(
                context: context,
                segments: <ButtonSegment<int>>[
                  for (final int ms in kAdvancedMiningAudioNudgeStepsMs)
                    ButtonSegment<int>(
                      value: ms,
                      label: Text(formatAdvancedMiningStepSize(ms)),
                    ),
                ],
                selected: <int>{step},
                onSelectionChanged: (Set<int> v) {
                  if (c.locked || v.isEmpty) return;
                  c.setAudioNudgeStep(v.first);
                },
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          '${formatAdvancedMiningTime(w.startMs)} – '
          '${formatAdvancedMiningTime(w.endMs)} · '
          '${t.popup_advanced_mining_audio_range_hint}',
          style: context.fushiType.labelMedium.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
          ),
        ),
        // 区间是猜的（无字幕时间，拍板台 lmJyeqpCaO）：如实标出来源，截错了就在上面调。
        if (c.audioSection?.originNote case final String note) ...<Widget>[
          const SizedBox(height: 4),
          Text(
            note,
            style: context.fushiType.labelMedium.copyWith(
              color: Theme.of(context).colorScheme.tertiary,
            ),
          ),
        ],
      ],
    );
  }
}

/// 试听 / 停止圆钮。图标切换带缩放淡入（停止态一眼可辨，免得用户以为还没开始播）。
class AdvancedMiningPreviewButton extends StatelessWidget {
  const AdvancedMiningPreviewButton({
    super.key,
    required this.previewing,
    required this.onPressed,
    this.size = 40,
  });

  final bool previewing;
  final VoidCallback? onPressed;
  final double size;

  @override
  Widget build(BuildContext context) => FushiPressScale(
    enabled: onPressed != null,
    child: FushiIconButtonControl.filled(
      tooltip: previewing
          ? t.popup_ctx_preview_stop
          : t.popup_ctx_preview_audio,
      constraints: BoxConstraints.tightFor(width: size, height: size),
      padding: EdgeInsets.zero,
      onPressed: onPressed,
      icon: AnimatedSwitcher(
        duration: fushiMotionDuration(context, FushiMotion.short),
        switchInCurve: FushiMotion.enter,
        switchOutCurve: FushiMotion.exit,
        transitionBuilder: (Widget child, Animation<double> a) =>
            ScaleTransition(
              scale: a,
              child: FadeTransition(opacity: a, child: child),
            ),
        child: FushiIcon(
          previewing ? FushiIcons.stop : FushiIcons.play,
          key: ValueKey<bool>(previewing),
          size: 20,
        ),
      ),
    ),
  );
}

/// 端点改动回调：[deltaMs] 是该端点的**新偏移**（绝对值，不是增量）；[live] = true
/// 是拖动途中的一帧（宿主只做乐观更新），false 是一次完整的改动（方向键 / 读屏）。
typedef AdvancedMiningRangeEdgeChanged =
    void Function({
      required bool start,
      required int deltaMs,
      required bool live,
    });

/// 当前按住的修饰键对应的步长档位（Shift 粗调、Ctrl / ⌘ 细调）。按钮、区间条方向键
/// 与拖动都在动作发生那一刻读这一处，不各读各的（反馈 66LR2RsYcl）。
AdvancedMiningStepScale currentAdvancedMiningStepScale() {
  final HardwareKeyboard kb = HardwareKeyboard.instance;
  return advancedMiningStepScaleFor(
    shift: kb.isShiftPressed,
    control: kb.isControlPressed || kb.isMetaPressed,
  );
}

/// 区间条：没有波形数据，画一条「原区间 ± 余量」的轨道，高亮写进卡片的那一段，起止
/// 各一根标记。标记位置随偏移补间（M3E spatial），用户按 ±0.25s 时能看见它挪了多少。
///
/// 给了 [onEdgeChanged] 时起止标记可直接拖动（反馈 66LR2RsYcl）：
/// - 按下点离某个标记 ≤ 24dp（命中区 48dp）才开始拖，挪的是离按下点最近的那一个；
/// - 拖动途中轨道域冻结在按下那一刻，像素 ↔ 毫秒换算不随区间变化而漂；
/// - 默认吸附 [kAdvancedMiningAudioDragSnapMs]；按住 Shift 吸附到当前步长的整数倍，
///   按住 Ctrl / ⌘ 位移减速到 1/[kAdvancedMiningFineStepDivisor]（精调）；
/// - 两个标记各是一个焦点站点：←/→ 按当前步长微调（Shift / Ctrl 同上换档），读屏
///   按 slider 增减。最短区间 / 不倒挂由控制器统一夹取。
class AdvancedMiningRangeBar extends StatefulWidget {
  const AdvancedMiningRangeBar({
    super.key,
    required this.window,
    required this.startDeltaMs,
    required this.endDeltaMs,
    this.stepMs = kAdvancedMiningAudioNudgeStepDefaultMs,
    this.onEdgeChanged,
    this.onEdgeDragEnd,
  });

  final AdvancedMiningAudioWindow window;
  final int startDeltaMs;
  final int endDeltaMs;

  /// 当前微调步长（方向键一步、Shift 拖动的吸附格）。
  final int stepMs;

  /// null = 只画不交互（锁定 / 只读）。
  final AdvancedMiningRangeEdgeChanged? onEdgeChanged;

  /// 一次拖动结束（松手 / 取消）：宿主据此以真实区间为准重算一次。
  final VoidCallback? onEdgeDragEnd;

  /// 标记命中区半宽（总宽 48dp，满足最小触控目标）。
  static const double hitSlop = 24;

  /// 区间条高度（≥ 48dp：标记命中区是整条高）。
  static const double height = 48;

  @override
  State<AdvancedMiningRangeBar> createState() => _AdvancedMiningRangeBarState();
}

class _AdvancedMiningRangeBarState extends State<AdvancedMiningRangeBar>
    with StateResourceScope<AdvancedMiningRangeBar> {
  final FocusNode _startFocus = FocusNode(debugLabel: 'miningRangeStart');
  final FocusNode _endFocus = FocusNode(debugLabel: 'miningRangeEnd');

  /// 正在拖的端点（true = 起点）；null = 没在拖。
  bool? _dragging;

  /// 拖动期间冻结的轨道域（毫秒）。
  ({double start, double end})? _dragDomain;
  double _dragMsPerPx = 0;
  int _dragOriginDeltaMs = 0;
  double _dragAccumMs = 0;

  /// 鼠标悬停的端点。
  bool? _hovered;
  bool _startFocused = false;
  bool _endFocused = false;

  bool get _interactive => widget.onEdgeChanged != null;

  /// 焦点环只在键盘（traditional）高亮模式下画：触摸拖完把手也会拿到焦点（好让外接
  /// 键盘接着用方向键），但不能因此一直挂着放大 + 焦点环。
  bool _keyboardHighlight =
      FocusManager.instance.highlightMode == FocusHighlightMode.traditional;

  void _onHighlightModeChanged(FocusHighlightMode mode) {
    final bool next = mode == FocusHighlightMode.traditional;
    if (next == _keyboardHighlight || !mounted) return;
    setState(() => _keyboardHighlight = next);
  }

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addHighlightModeListener(_onHighlightModeChanged);
    onTeardown(
      () => FocusManager.instance.removeHighlightModeListener(
        _onHighlightModeChanged,
      ),
    );
  }

  @override
  void didUpdateWidget(AdvancedMiningRangeBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 拖到一半被锁（确认制卡 / 编辑句子）：放掉这次拖动，不留冻结的域。
    if (!_interactive && _dragging != null) {
      _dragging = null;
      _dragDomain = null;
    }
  }

  @override
  void dispose() {
    _startFocus.dispose();
    _endFocus.dispose();
    super.dispose();
  }

  /// 轨道域取「未偏移的原区间」外扩：域跟着原区间走、不跟着当前区间走，起止标记
  /// 才会在用户微调时真的移动（域若跟当前区间，标记永远停在同一位置）。
  ({double start, double end}) _domain() {
    final AdvancedMiningAudioWindow window = widget.window;
    final int baseStart = window.startMs - widget.startDeltaMs;
    final int baseEnd = window.endMs - widget.endDeltaMs;
    final int margin = math.max(
      1000,
      math.max(widget.startDeltaMs.abs(), widget.endDeltaMs.abs()) + 500,
    );
    return (
      start: (math.min(baseStart, window.startMs) - margin).toDouble(),
      end: (math.max(baseEnd, window.endMs) + margin).toDouble(),
    );
  }

  int _deltaOf(bool start) => start ? widget.startDeltaMs : widget.endDeltaMs;

  void _onDragStart(DragStartDetails d, double x0, double x1, double width) {
    if (!_interactive || width <= 0) return;
    final double px = d.localPosition.dx;
    final double d0 = (px - x0).abs();
    final double d1 = (px - x1).abs();
    if (math.min(d0, d1) > AdvancedMiningRangeBar.hitSlop) return;
    // 两个标记叠在一起时按按下点在哪一侧分：左侧是起点、右侧是终点。
    final bool start = d0 == d1 ? px <= x0 : d0 < d1;
    final ({double start, double end}) domain = _domain();
    setState(() {
      _dragging = start;
      _dragDomain = domain;
      _dragMsPerPx = math.max(1, domain.end - domain.start) / width;
      _dragOriginDeltaMs = _deltaOf(start);
      _dragAccumMs = 0;
    });
    (start ? _startFocus : _endFocus).requestFocus();
  }

  void _onDragUpdate(DragUpdateDetails d) {
    final bool? start = _dragging;
    final AdvancedMiningRangeEdgeChanged? onChanged = widget.onEdgeChanged;
    if (start == null || onChanged == null) return;
    final AdvancedMiningStepScale scale = currentAdvancedMiningStepScale();
    final double factor = scale == AdvancedMiningStepScale.fine
        ? 1 / kAdvancedMiningFineStepDivisor
        : 1;
    // 逐帧累加（而不是拿总位移一次乘）：拖到一半按下 / 松开 Ctrl 不会让端点跳。
    _dragAccumMs += d.delta.dx * _dragMsPerPx * factor;
    final double raw = _dragOriginDeltaMs + _dragAccumMs;
    final int grid = scale == AdvancedMiningStepScale.coarse
        ? widget.stepMs
        : kAdvancedMiningAudioDragSnapMs;
    final int next = (raw / grid).round() * grid;
    if (next == _deltaOf(start)) return;
    onChanged(start: start, deltaMs: next, live: true);
  }

  void _onDragEnd() {
    if (_dragging == null) return;
    setState(() {
      _dragging = null;
      _dragDomain = null;
    });
    widget.onEdgeDragEnd?.call();
  }

  void _step(bool start, bool forward, AdvancedMiningStepScale scale) {
    final AdvancedMiningRangeEdgeChanged? onChanged = widget.onEdgeChanged;
    if (onChanged == null) return;
    final int step = scaleAdvancedMiningStepMs(
      widget.stepMs,
      scale,
      minMs: kAdvancedMiningAudioDragSnapMs,
    );
    onChanged(
      start: start,
      deltaMs: _deltaOf(start) + (forward ? step : -step),
      live: false,
    );
  }

  KeyEventResult _onKey(bool start, KeyEvent event) {
    if (!_interactive) return KeyEventResult.ignored;
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final bool? forward = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowLeft => false,
      LogicalKeyboardKey.arrowRight => true,
      _ => null,
    };
    // ↑/↓ 不拦：留给方向焦点遍历，键盘用户才离得开区间条。
    if (forward == null) return KeyEventResult.ignored;
    _step(start, forward, currentAdvancedMiningStepScale());
    return KeyEventResult.handled;
  }

  Widget _handle(
    BuildContext context, {
    required bool start,
    required double x,
  }) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool focused =
        _keyboardHighlight && (start ? _startFocused : _endFocused);
    final bool active = _dragging == start || _hovered == start || focused;
    final Duration duration = fushiMotionDuration(context, FushiMotion.short);
    final int atMs = start ? widget.window.startMs : widget.window.endMs;
    final ({int increased, int decreased}) stepped =
        advancedMiningSteppedEdgeMs(
          window: widget.window,
          start: start,
          stepMs: widget.stepMs,
        );
    final String label = start
        ? t.popup_advanced_mining_audio_start
        : t.popup_advanced_mining_audio_end;
    return Positioned(
      left: x - AdvancedMiningRangeBar.hitSlop,
      top: 0,
      width: AdvancedMiningRangeBar.hitSlop * 2,
      height: AdvancedMiningRangeBar.height,
      child: Focus(
        focusNode: start ? _startFocus : _endFocus,
        onKeyEvent: (FocusNode _, KeyEvent e) => _onKey(start, e),
        onFocusChange: (bool v) => setState(() {
          if (start) {
            _startFocused = v;
          } else {
            _endFocused = v;
          }
        }),
        child: MouseRegion(
          cursor: SystemMouseCursors.resizeLeftRight,
          onEnter: (_) => setState(() => _hovered = start),
          onExit: (_) => setState(() {
            if (_hovered == start) _hovered = null;
          }),
          child: Semantics(
            key: ValueKey<String>(
              start ? 'advancedMiningRangeStart' : 'advancedMiningRangeEnd',
            ),
            slider: true,
            label: label,
            value: formatAdvancedMiningTime(atMs),
            // 带 increase / decrease 动作的节点必须同时给增减后的读数；按控制器同一套
            // 约束夹过，边界处不念一个到不了的时刻。
            increasedValue: formatAdvancedMiningTime(stepped.increased),
            decreasedValue: formatAdvancedMiningTime(stepped.decreased),
            hint:
                '${t.popup_advanced_mining_audio_drag_hint} · '
                '${t.popup_advanced_mining_step_modifier_hint}',
            onIncrease: () =>
                _step(start, true, AdvancedMiningStepScale.normal),
            onDecrease: () =>
                _step(start, false, AdvancedMiningStepScale.normal),
            child: Stack(
              alignment: Alignment.center,
              children: <Widget>[
                AnimatedContainer(
                  duration: duration,
                  curve: FushiMotion.standard,
                  width: active ? 5 : 3,
                  height: AdvancedMiningRangeBar.height,
                  decoration: BoxDecoration(
                    color: scheme.primary,
                    borderRadius: const BorderRadius.all(Radius.circular(3)),
                  ),
                ),
                // 把手圆点：一眼看得出「能拖」；悬停 / 拖动 / 聚焦时放大，聚焦再加
                // 一圈焦点环（键盘用户知道方向键会挪哪一个）。
                AnimatedContainer(
                  duration: duration,
                  curve: FushiMotion.standard,
                  width: active ? 20 : 14,
                  height: active ? 20 : 14,
                  decoration: BoxDecoration(
                    color: scheme.primary,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: focused ? scheme.onSurface : scheme.surface,
                      width: focused ? 3 : 2,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ({double start, double end}) domain = _dragDomain ?? _domain();
    final double span = math.max(1, domain.end - domain.start);
    final AdvancedMiningAudioWindow window = widget.window;
    final double a = ((window.startMs - domain.start) / span).clamp(0.0, 1.0);
    final double b = ((window.endMs - domain.start) / span).clamp(0.0, 1.0);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool interactive = _interactive;
    return SizedBox(
      height: AdvancedMiningRangeBar.height,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final double width = constraints.maxWidth;
          return TweenAnimationBuilder<Offset>(
            tween: Tween<Offset>(end: Offset(a, b)),
            // 拖动时标记要贴着手指走，不补间；松手后域重算，标记按 spatial 补间就位。
            duration: _dragging != null
                ? Duration.zero
                : context.fushiMotion.spatialFast.duration,
            curve: context.fushiMotion.spatialFast.curve,
            builder: (BuildContext context, Offset range, Widget? _) {
              final double x0 = range.dx * width;
              final double x1 = math.max(x0, range.dy * width);
              final Widget paint = CustomPaint(
                size: Size(width, AdvancedMiningRangeBar.height),
                painter: _RangeBarPainter(
                  start: range.dx,
                  end: range.dy,
                  track: scheme.outlineVariant,
                  fill: scheme.primary.withValues(alpha: 0.45),
                  marker: scheme.primary,
                  drawMarkers: !interactive,
                ),
              );
              if (!interactive) return paint;
              return GestureDetector(
                behavior: HitTestBehavior.translucent,
                dragStartBehavior: DragStartBehavior.down,
                onHorizontalDragStart: (DragStartDetails d) =>
                    _onDragStart(d, x0, x1, width),
                onHorizontalDragUpdate: _onDragUpdate,
                onHorizontalDragEnd: (_) => _onDragEnd(),
                onHorizontalDragCancel: _onDragEnd,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: <Widget>[
                    Positioned.fill(child: paint),
                    _handle(context, start: true, x: x0),
                    _handle(context, start: false, x: x1),
                  ],
                ),
              );
            },
          );
        },
      ),
    );
  }
}

class _RangeBarPainter extends CustomPainter {
  const _RangeBarPainter({
    required this.start,
    required this.end,
    required this.track,
    required this.fill,
    required this.marker,
    this.drawMarkers = true,
  });

  final double start;
  final double end;
  final Color track;
  final Color fill;
  final Color marker;

  /// 可交互时起止标记由把手 widget 画（带悬停 / 聚焦动效），这里只画轨道与高亮段。
  final bool drawMarkers;

  @override
  void paint(Canvas canvas, Size size) {
    final double cy = size.height / 2;
    final RRect trackRect = RRect.fromLTRBR(
      0,
      cy - 6,
      size.width,
      cy + 6,
      const Radius.circular(6),
    );
    canvas.drawRRect(trackRect, Paint()..color = track);
    final double x0 = start * size.width;
    final double x1 = math.max(x0, end * size.width);
    canvas.drawRRect(
      RRect.fromLTRBR(x0, cy - 10, x1, cy + 10, const Radius.circular(4)),
      Paint()..color = fill,
    );
    if (!drawMarkers) return;
    final Paint m = Paint()..color = marker;
    for (final double x in <double>[x0, x1]) {
      canvas.drawRRect(
        RRect.fromLTRBR(
          x - 1.5,
          0,
          x + 1.5,
          size.height,
          const Radius.circular(2),
        ),
        m,
      );
    }
  }

  @override
  bool shouldRepaint(_RangeBarPainter old) =>
      old.start != start ||
      old.end != end ||
      old.track != track ||
      old.fill != fill ||
      old.marker != marker ||
      old.drawMarkers != drawMarkers;
}

// ───────────────────────────── 视频图片 ─────────────────────────────

/// 视频图片分区：方式选项（动图 / 片段 / 查词时画面 / 字幕开头 / 不要），动图与片段
/// 显示首尾帧并可逐帧挪动（挪的是与音频共用的起止偏移），静态方式显示一帧并可挪动。
class AdvancedMiningVideoImagePanel extends StatelessWidget {
  const AdvancedMiningVideoImagePanel({
    super.key,
    required this.controller,
    this.embedded = false,
  });

  final AdvancedMiningController controller;
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final AdvancedMiningController c = controller;
    final List<VideoMiningImageMode> modes = c.availableImageModes;
    final VideoMiningImageMode? mode = c.videoImageMode;
    final bool clipBlocked =
        c.omitAudio && modes.contains(VideoMiningImageMode.videoClip);
    final Widget chips = Wrap(
      spacing: 6,
      runSpacing: 6,
      children: <Widget>[
        for (final VideoMiningImageMode m in modes)
          AdvancedMiningChoiceChip(
            label: videoImageModeLabel(m),
            selected: mode == m,
            onSelected: c.locked || !c.isImageModeEnabled(m)
                ? null
                : () => c.selectVideoImageMode(m),
          ),
        AdvancedMiningChoiceChip(
          label: t.popup_advanced_mining_image_none,
          selected: mode == null,
          onSelected: c.locked ? null : () => c.selectVideoImageMode(null),
        ),
      ],
    );
    return AdvancedMiningSectionShell(
      title: t.popup_advanced_mining_image_section,
      embedded: embedded,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          chips,
          if (clipBlocked) ...<Widget>[
            const SizedBox(height: 6),
            _caption(context, t.popup_advanced_mining_image_clip_needs_audio),
          ],
          FushiAnimatedSize(
            duration: context.fushiMotion.spatialDefault.duration,
            curve: context.fushiMotion.spatialDefault.curve,
            alignment: Alignment.topCenter,
            child: AnimatedSwitcher(
              duration: fushiMotionDuration(context, FushiMotion.short),
              switchInCurve: FushiMotion.enter,
              switchOutCurve: FushiMotion.exit,
              child: KeyedSubtree(
                key: ValueKey<VideoMiningImageMode?>(mode),
                child: _frames(context, mode),
              ),
            ),
          ),
          // 打码对着「会进卡的那一帧」框：静态方式 = 那一帧（挪了帧再打开，看到的就是
          // 新的那一帧）；动图 / 片段 = 降级后的字幕开头那一帧，并提示改出静图。
          if (c.mosaicApplicable) ...<Widget>[
            const SizedBox(height: 8),
            AdvancedMiningMosaicBar(
              controller: c,
              loadBytes: () async {
                final Future<Uint8List?> Function(int atMs)? frameAt =
                    c.videoSection?.frameAt;
                final int? at = c.mosaicFrameMs;
                return frameAt == null || at == null ? null : frameAt(at);
              },
              note: c.mosaicForcesStill
                  ? t.popup_advanced_mining_mosaic_forces_still
                  : null,
            ),
          ],
        ],
      ),
    );
  }

  Widget _frames(BuildContext context, VideoMiningImageMode? mode) {
    final AdvancedMiningController c = controller;
    final AdvancedMiningVideoImageSection section = c.videoSection!;
    if (mode == null) return const SizedBox(width: double.infinity);
    if (mode.isStill) {
      final int? at = c.stillFrameMs;
      if (at == null) return const SizedBox(width: double.infinity);
      final Future<Uint8List?> Function(int atMs)? frameAt = section.frameAt;
      return Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: AdvancedMiningFrameTile(
                    caption:
                        '${videoImageModeLabel(mode)} ${formatAdvancedMiningTime(at)}',
                    atMs: at,
                    frameAt: frameAt,
                    mosaic: c.mosaicRegions,
                    onBack: c.locked
                        ? null
                        : () => c.nudgeStillFrame(
                            forward: false,
                            scale: currentAdvancedMiningStepScale(),
                          ),
                    onForward: c.locked
                        ? null
                        : () => c.nudgeStillFrame(
                            forward: true,
                            scale: currentAdvancedMiningStepScale(),
                          ),
                  ),
                ),
                const Spacer(),
              ],
            ),
          ],
        ),
      );
    }
    final AdvancedMiningAudioWindow? w = c.audioWindow;
    if (w == null) return const SizedBox(width: double.infinity);
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Expanded(
            child: AdvancedMiningFrameTile(
              caption: t.popup_advanced_mining_image_first_frame(
                time: formatAdvancedMiningTime(w.startMs),
              ),
              atMs: w.startMs,
              frameAt: section.frameAt,
              onBack: c.locked
                  ? null
                  : () => c.nudgeVideoEdge(
                      first: true,
                      forward: false,
                      scale: currentAdvancedMiningStepScale(),
                    ),
              onForward: c.locked
                  ? null
                  : () => c.nudgeVideoEdge(
                      first: true,
                      forward: true,
                      scale: currentAdvancedMiningStepScale(),
                    ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: AdvancedMiningFrameTile(
              caption: t.popup_advanced_mining_image_last_frame(
                time: formatAdvancedMiningTime(w.endMs),
              ),
              atMs: w.endMs,
              frameAt: section.frameAt,
              onBack: c.locked
                  ? null
                  : () => c.nudgeVideoEdge(
                      first: false,
                      forward: false,
                      scale: currentAdvancedMiningStepScale(),
                    ),
              onForward: c.locked
                  ? null
                  : () => c.nudgeVideoEdge(
                      first: false,
                      forward: true,
                      scale: currentAdvancedMiningStepScale(),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 一帧缩略图 + 时间角标 + 「上一帧 / 下一帧」。
class AdvancedMiningFrameTile extends StatelessWidget {
  const AdvancedMiningFrameTile({
    super.key,
    required this.caption,
    required this.atMs,
    required this.frameAt,
    required this.onBack,
    required this.onForward,
    this.mosaic = const <MiningMosaicRegion>[],
  });

  final String caption;
  final int atMs;
  final Future<Uint8List?> Function(int atMs)? frameAt;

  /// 打码区域（静态封面帧）：缩略图按卡上的样子画出马赛克。
  final List<MiningMosaicRegion> mosaic;
  final VoidCallback? onBack;
  final VoidCallback? onForward;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        ClipRRect(
          borderRadius: const BorderRadius.all(Radius.circular(10)),
          child: SizedBox(
            height: 72,
            child: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                ColoredBox(
                  color: FushiDesignTokens.of(context).surfaces.overlay,
                ),
                if (frameAt != null)
                  AdvancedMiningFrameThumb(
                    atMs: atMs,
                    frameAt: frameAt!,
                    mosaic: mosaic,
                  ),
                Align(
                  alignment: AlignmentDirectional.bottomStart,
                  child: Padding(
                    padding: const EdgeInsets.all(6),
                    child: DecoratedBox(
                      decoration: const BoxDecoration(
                        color: Color(0x99000000),
                        borderRadius: BorderRadius.all(Radius.circular(4)),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1,
                        ),
                        child: Text(
                          caption,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.fushiType.labelSmall.copyWith(
                            color: Colors.white,
                            fontFeatures: const <FontFeature>[
                              FontFeature.tabularFigures(),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 4),
        Row(
          children: <Widget>[
            Expanded(
              child: _nudgeButton(
                tooltip:
                    '${t.popup_advanced_mining_image_frame_back}\n'
                    '${t.popup_advanced_mining_frame_modifier_hint}',
                child: const FushiIcon(FushiIcons.stepBackward, size: 16),
                onPressed: onBack,
              ),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: _nudgeButton(
                tooltip:
                    '${t.popup_advanced_mining_image_frame_forward}\n'
                    '${t.popup_advanced_mining_frame_modifier_hint}',
                child: const FushiIcon(FushiIcons.stepForward, size: 16),
                onPressed: onForward,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// 某一时刻的缩略图。请求**防抖约 100ms、只保留最新一次**：连按「下一帧」时每次都
/// 去解一帧会把宿主（mpv 截图 / ffmpeg）排成长队，而用户只关心停下来那一帧。
class AdvancedMiningFrameThumb extends StatefulWidget {
  const AdvancedMiningFrameThumb({
    super.key,
    required this.atMs,
    required this.frameAt,
    this.mosaic = const <MiningMosaicRegion>[],
  });

  static const Duration debounce = Duration(milliseconds: 100);

  final int atMs;
  final Future<Uint8List?> Function(int atMs) frameAt;
  final List<MiningMosaicRegion> mosaic;

  @override
  State<AdvancedMiningFrameThumb> createState() =>
      _AdvancedMiningFrameThumbState();
}

class _AdvancedMiningFrameThumbState extends State<AdvancedMiningFrameThumb>
    with StateResourceScope<AdvancedMiningFrameThumb> {
  Timer? _timer;
  int _gen = 0;
  Uint8List? _bytes;
  int? _bytesAt;

  /// 最近一次取帧落空（宿主返回 null / 抛错）。还没取到第一帧时既不是失败也不是
  /// 成功：显示进度条。
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  @override
  void didUpdateWidget(AdvancedMiningFrameThumb oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.atMs != widget.atMs) _schedule();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _schedule() {
    final int gen = ++_gen;
    _timer?.cancel();
    _timer = ownTimer(
      Timer(AdvancedMiningFrameThumb.debounce, () => _fetch(gen)),
      slot: #thumbTimer,
    );
  }

  Future<void> _fetch(int gen) async {
    final int at = widget.atMs;
    Uint8List? bytes;
    try {
      bytes = await widget.frameAt(at);
    } on Object catch (error, stack) {
      // 宿主的取帧抛了：原因进日志，缩略图显示「截不到」（BUG-6269）。
      ErrorLogService.instance.log('advancedMining.frameThumb', error, stack);
      bytes = null;
    }
    if (!mounted || gen != _gen) return;
    // 取到了换上新帧；没取到就明说截不到，不再把上一帧顶着新时间戳留在那里装作是
    // 这一帧（BUG-6269：Linux 上查词帧截不到时，空白的框什么也没说）。挪帧途中的
    // 请求在防抖里，等待期间仍显示上一帧，不闪白。
    setState(() {
      _bytes = bytes;
      _bytesAt = at;
      _failed = bytes == null;
    });
  }

  /// 取帧失败 / 解不开时的占位：图标 + 一行说明，避开左下角的时间角标。
  Widget _unavailable(BuildContext context) {
    final Color color = Theme.of(context).colorScheme.onSurfaceVariant;
    final String label = t.popup_advanced_mining_image_frame_unavailable;
    return Semantics(
      key: const ValueKey<String>('advanced-mining-frame-unavailable'),
      label: label,
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(6, 4, 6, 24),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              FushiIcon(FushiIcons.brokenImage, size: 18, color: color),
              const SizedBox(height: 2),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: context.fushiType.labelSmall.copyWith(color: color),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final Uint8List? bytes = _bytes;
    return AnimatedSwitcher(
      duration: fushiMotionDuration(context, FushiMotion.short),
      switchInCurve: FushiMotion.enter,
      switchOutCurve: FushiMotion.exit,
      child: bytes == null
          ? _failed
                ? _unavailable(context)
                : const Center(
                    key: ValueKey<String>('advanced-mining-frame-loading'),
                    child: SizedBox(
                      width: 48,
                      child: FushiLinearProgressIndicator(),
                    ),
                  )
          : widget.mosaic.isNotEmpty
          ? MiningMosaicImage(
              key: ValueKey<int?>(_bytesAt),
              bytes: bytes,
              regions: widget.mosaic,
              fit: BoxFit.cover,
            )
          : Image.memory(
              bytes,
              key: ValueKey<int?>(_bytesAt),
              fit: BoxFit.cover,
              gaplessPlayback: true,
              // 字节解不开（宿主交来的不是图）同样是「截不到」，不留一块空白。
              errorBuilder: (BuildContext context, Object _, StackTrace? _) =>
                  _unavailable(context),
            ),
    );
  }
}

// ───────────────────────────── 卡片字段 ─────────────────────────────

/// 卡片字段分区（反馈 -K86qlwBg6）：「选择字段」胶囊行挑出要在这里编辑的字段（记住
/// 选择），每个显示中的字段一个输入框；留空 = 照字段映射自动生成，填了就只替换这张卡
/// 的对应字段（[AdvancedMiningController.editedFieldValues]）。
class AdvancedMiningFieldsPanel extends StatelessWidget {
  const AdvancedMiningFieldsPanel({
    super.key,
    required this.controller,
    this.embedded = false,
  });

  final AdvancedMiningController controller;
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final AdvancedMiningController c = controller;
    final AdvancedMiningFieldsSection section = c.fieldsSection!;
    final List<AdvancedMiningField> shown = c.shownFields;
    return AdvancedMiningSectionShell(
      title: t.popup_advanced_mining_fields_section,
      embedded: embedded,
      trailing: Align(
        alignment: AlignmentDirectional.centerEnd,
        child: FushiIconButtonControl(
          tooltip: t.popup_advanced_mining_fields_choose,
          size: ButtonSizeVariant.xSmall,
          isSelected: c.choosingFields,
          onPressed: c.busy ? null : c.toggleChoosingFields,
          icon: const FushiIcon(FushiIcons.checklist, size: 18),
        ),
      ),
      // 显示 / 隐藏字段、展开「选择字段」时整块高度跟着补间，新出现的输入框错峰进场。
      child: FushiAnimatedSize(
        duration: context.fushiMotion.spatialDefault.duration,
        curve: context.fushiMotion.spatialDefault.curve,
        alignment: Alignment.topCenter,
        child: FushiEntranceScope(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              if (c.choosingFields || shown.isEmpty)
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: <Widget>[
                    for (final AdvancedMiningField f in section.fields)
                      AdvancedMiningChoiceChip(
                        key: ValueKey<String>(
                          'advanced-mining-field-chip-${f.name}',
                        ),
                        label: f.name,
                        selected: c.visibleFields.contains(f.name),
                        onSelected: c.busy
                            ? null
                            : () => unawaited(c.toggleFieldVisible(f.name)),
                      ),
                  ],
                ),
              if (shown.isEmpty) ...<Widget>[
                const SizedBox(height: 8),
                _caption(context, t.popup_advanced_mining_fields_empty),
              ] else ...<Widget>[
                if (c.previewLoading) ...<Widget>[
                  const SizedBox(height: 8),
                  const FushiLinearProgressIndicator(),
                  const SizedBox(height: 4),
                  _caption(context, t.popup_advanced_mining_fields_loading),
                ] else if (c.previewFailed) ...<Widget>[
                  const SizedBox(height: 8),
                  _caption(
                    context,
                    t.popup_advanced_mining_fields_preview_failed,
                  ),
                ],
                for (final (int i, AdvancedMiningField f) in shown.indexed)
                  FushiStaggeredEntrance(
                    key: ValueKey<String>('advanced-mining-field-${f.name}'),
                    index: i,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: f.generatedAtMining
                          ? _GeneratedFieldRow(field: f)
                          : _EditableFieldRow(controller: c, field: f),
                    ),
                  ),
                const SizedBox(height: 6),
                _caption(context, t.popup_advanced_mining_fields_hint),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 落卡时才生成的字段（媒体 / 出处 / 时间窗）：只读，写明它会在制卡时生成。
class _GeneratedFieldRow extends StatelessWidget {
  const _GeneratedFieldRow({required this.field});

  final AdvancedMiningField field;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
    child: Row(
      children: <Widget>[
        Flexible(
          child: Text(
            field.name,
            style: context.fushiType.bodyMediumEmphasized,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: _caption(
            context,
            '${t.popup_advanced_mining_fields_generated} · ${field.template}',
            align: TextAlign.end,
          ),
        ),
      ],
    ),
  );
}

/// 可编辑字段：**源码视图**——输入框里就是管线渲染出的原文（释义是 HTML 源码），
/// 提交时原样发出。选源码视图而不是纯文本视图：纯文本视图要把 HTML 拆成文字再拼回
/// 去，结构（列表 / 词典样式 / 外字图片占位）很难无损往返；源码视图没改就是逐字节
/// 原样，改了也只动用户动过的那几个字。释义很长时点右侧按钮展开成大编辑框。
class _EditableFieldRow extends StatelessWidget {
  const _EditableFieldRow({required this.controller, required this.field});

  final AdvancedMiningController controller;
  final AdvancedMiningField field;

  @override
  Widget build(BuildContext context) {
    final AdvancedMiningController c = controller;
    final bool expanded = c.expandedFields.contains(field.name);
    final bool markup = c.prefillOf(field.name).contains('<');
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Expanded(
          child: FushiTextFieldControl(
            key: ValueKey<String>('advanced-mining-field-input-${field.name}'),
            controller: c.fieldController(field.name),
            enabled: !c.busy,
            minLines: expanded ? 8 : 1,
            maxLines: expanded ? 20 : 4,
            keyboardType: TextInputType.multiline,
            textInputAction: TextInputAction.newline,
            style: markup
                ? context.fushiType.bodySmall.copyWith(
                    fontFamily: 'monospace',
                    fontFamilyFallback: const <String>['Consolas', 'Menlo'],
                  )
                : context.fushiType.bodyMedium,
            decoration: InputDecoration(
              border: const FushiOutlinedFieldBorder(),
              isDense: true,
              labelText: field.name,
              hintText: t.popup_advanced_mining_fields_auto_hint(
                template: field.template,
              ),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 10,
                vertical: 8,
              ),
            ),
          ),
        ),
        const SizedBox(width: 4),
        FushiIconButtonControl(
          tooltip: expanded
              ? t.popup_advanced_mining_fields_collapse
              : t.popup_advanced_mining_fields_expand,
          size: ButtonSizeVariant.xSmall,
          onPressed: () => c.toggleFieldExpanded(field.name),
          icon: FushiIcon(
            expanded ? FushiIcons.expandLess : FushiIcons.expandMore,
            size: 18,
          ),
        ),
      ],
    );
  }
}
