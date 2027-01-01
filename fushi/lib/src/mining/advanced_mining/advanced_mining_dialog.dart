import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_capabilities.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_controller.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_layout.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_layout_editor.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_manga_panels.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_mosaic.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_sections.dart';
import 'package:fushi/src/reader/reader_desktop_chrome.dart'
    show kReaderPanelExpandedWidth, showReaderSideSheet;
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_core/fushi_core.dart' show fushiDebugPrint;
import 'package:fushi_engine/mining/immersion_mining_request.dart'
    show VideoMiningImageMode;

/// 对话框可用宽度（屏宽扣掉两侧留白）达到这个值才排双栏：右栏 340–400 + 左栏至少
/// 能放下一句日文整行，再窄左栏的句子卡会被挤成一字一行。
const double kAdvancedMiningWideMinWidth = 840;

/// 双栏对话框的上限尺寸（交互稿 ① / ②）。
const double kAdvancedMiningWideMaxWidth = 968;
const double kAdvancedMiningWideMaxHeight = 656;

/// 「高级制卡」的呈现形态。
enum AdvancedMiningPresentation {
  /// 居中对话框（宽屏双栏；不够宽时单栏 + 折叠摘要行）。
  dialog,

  /// 手机全高底部面板（交互稿 ③）。
  sheet,

  /// 贴右的整高面板（拍板台 1svmxWOCYT-preview 方案 A）：画面让到左边完整露出，试听就在
  /// 原画面上放。单栏，与窄屏同一套内容。
  side,
}

/// 页面要露出自己的画面（[AdvancedMiningSections.onSidePanelChanged]）且窗口够宽、是横的时用贴右
/// 面板：面板之外还放得下一块看得清的画面。
bool advancedMiningUsesSidePanel(Size window) =>
    window.width >= kReaderPanelExpandedWidth && window.width > window.height;

/// 「高级制卡」对话框入口（契约见 [AdvancedMiningCapabilities]）。
///
/// 调用方负责在外面包 `runWithLookupPopupHidden`（查词弹窗是原生平台视图，会盖住
/// Flutter 对话框，BUG-797）。对话框关闭（确认或取消）后会调用
/// [AdvancedMiningSections.onClosed]。
///
/// 手机宽度（< [kFushiSheetWideBreakpoint]）走底部面板，其余走对话框——与全应用
/// `adaptiveModalSheet` 的断点一致，同一台设备上弹层形态不会因功能而异。页面声明要露出自己的
/// 画面时（视频），宽屏改用贴右面板（[advancedMiningUsesSidePanel]）。
///
/// 高级制卡是查词后制卡流程的一部分（与 `anki_mined_card_action_sheet.dart` 的
/// 操作单同族）：两种形态都在路由构造时声明豁免学习计时，盖在阅读器 / 漫画 / PDF
/// / 浏览器上照常计时；调用方不必各自包（BUG-3994）。
Future<void> showAdvancedMiningDialog({
  required BuildContext context,
  required AdvancedMiningCapabilities capabilities,
}) async {
  capabilities.handoff
    ?..holdDraft(capabilities.sections.sentence?.draft)
    ..dialogOpened();
  final void Function(bool open)? onSidePanelChanged =
      capabilities.sections.onSidePanelChanged;
  try {
    if (onSidePanelChanged != null &&
        advancedMiningUsesSidePanel(MediaQuery.sizeOf(context))) {
      onSidePanelChanged(true);
      try {
        await showReaderSideSheet<void>(
          context: context,
          dismissOnTapOutside: false,
          studyClockTransparentWhen: const AlwaysStoppedAnimation<bool>(true),
          builder: (_) => AdvancedMiningDialog(
            capabilities: capabilities,
            presentation: AdvancedMiningPresentation.side,
          ),
        );
      } finally {
        // 与面板滑出同时：画面回到整宽，不等后面的媒体交接。
        onSidePanelChanged(false);
      }
    } else if (MediaQuery.sizeOf(context).width < kFushiSheetWideBreakpoint) {
      await adaptiveModalSheet<void>(
        context: context,
        useSafeArea: true,
        studyClockTransparent: true,
        builder: (_) => AdvancedMiningDialog(
          capabilities: capabilities,
          presentation: AdvancedMiningPresentation.sheet,
        ),
      );
    } else {
      await showAppDialog<void>(
        context: context,
        studyClockTransparent: true,
        builder: (_) => AdvancedMiningDialog(capabilities: capabilities),
      );
    }
  } finally {
    // 先让路由消失。BUG-2627：回点与媒体交接结束之前不能拆掉原弹窗。
    try {
      await capabilities.handoff?.releaseAfterDismissal();
      await capabilities.sections.onClosed?.call();
    } finally {
      capabilities.handoff?.dialogFinished();
    }
  }
}

/// 「高级制卡」对话框本体（纯 UI，所有能力经 [capabilities] 注入）。
///
/// 句子部分从原「调整上下文」对话框（`SentenceContextDialog`）演进而来，保留它修过的
/// 全部行为：确认先落地再关窗、没点到如实提示（BUG-2627）；矮窗整体可滚动不塌
/// （BUG-922）；标题块与关闭键按各自高度居中（BUG-2033）；按钮折行不截字（BUG-3211）；
/// 取消时把上下文还原到打开时的快照；编辑态锁住外层控件；提交后可关窗但不取消制卡；
/// 试听在关窗 / 确认时停止。
class AdvancedMiningDialog extends StatefulWidget {
  const AdvancedMiningDialog({
    super.key,
    required this.capabilities,
    this.presentation = AdvancedMiningPresentation.dialog,
  });

  final AdvancedMiningCapabilities capabilities;
  final AdvancedMiningPresentation presentation;

  @override
  State<AdvancedMiningDialog> createState() => _AdvancedMiningDialogState();
}

/// 窄屏里折叠成摘要行的分区。
enum _Fold { deck, fields, wordAudio, audio, image }

class _AdvancedMiningDialogState extends State<AdvancedMiningDialog> {
  late final AdvancedMiningController _c = AdvancedMiningController(
    widget.capabilities,
  );

  /// 已经走完确认或取消（窗口由它们关闭）。没走完就被关掉（底部面板下拉、路由被
  /// 外部移除）时，dispose 里补做取消的收尾：停试听、还原句子快照。
  bool _finished = false;

  final Set<_Fold> _expanded = <_Fold>{};

  /// 分区布局（反馈 aZ99bm9R6K）：打开时取宿主记住的，在「自定义布局」里改了即时生效。
  late AdvancedMiningLayout _layout =
      widget.capabilities.layout ?? AdvancedMiningLayout.defaults;

  @override
  void initState() {
    super.initState();
    unawaited(_c.load());
  }

  @override
  void dispose() {
    if (!_finished && !_c.submitted) {
      unawaited(_c.stopPreview());
      unawaited(_c.stopWordAudioPreview());
      unawaited(_c.restoreSentenceSnapshot());
    }
    _c.dispose();
    super.dispose();
  }

  bool get _sheet => widget.presentation == AdvancedMiningPresentation.sheet;
  bool get _side => widget.presentation == AdvancedMiningPresentation.side;

  // ───────────────────────────── 动作 ─────────────────────────────

  Future<void> _cancel() async {
    if (_finished) return;
    if (_c.submitted) {
      _closeSubmitted();
      return;
    }
    if (_c.busy) return;
    if (_c.editing) {
      _c.cancelEdit();
      return;
    }
    _finished = true;
    _c.busy = true;
    // 关窗前先停试听：对话框没了但音频还在放，用户没有任何入口能停下来。
    await _c.stopPreview();
    await _c.stopWordAudioPreview();
    // 还原到打开时的上下文：取消不把半调整的草稿留给后续一键「+」。
    await _c.restoreSentenceSnapshot();
    if (!mounted) return;
    _c.busy = false;
    Navigator.of(context).pop();
  }

  void _closeSubmitted() {
    if (!mounted || _finished) return;
    final ModalRoute<Object?>? route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    _finished = true;
    // 在退出动画中 mounted 仍可为 true。绝不 pop 后来打开的窗口或操作单。
    if (route.isCurrent) {
      route.navigator!.pop();
    } else {
      route.navigator!.removeRoute(route);
    }
  }

  Future<void> _confirm() async {
    if (_c.locked || _finished) return;
    final AdvancedMiningSubmission? handoff = widget.capabilities.handoff;
    unawaited(_c.stopPreview());
    unawaited(_c.stopWordAudioPreview());
    bool started = false;
    try {
      started = await _c.submit();
    } catch (e, stack) {
      fushiDebugPrint('AdvancedMiningDialog.confirm: $e\n$stack');
    } finally {
      handoff?.roundTripEnded();
    }
    // 仅报告没能启动的请求。真正的写卡结果由宿主和 MineFailureNotice 报告。
    if (!started) {
      handoff?.settled(landed: false);
      FushiToast.show(
        msg: t.popup_ctx_confirm_failed,
        severity: ToastSeverity.warning,
      );
    }
    _closeSubmitted();
  }

  Future<void> _togglePreview() async {
    final bool ok = await _c.togglePreview();
    if (!ok && mounted) {
      // 没有可试听的音频：如实说一声，不留一个「像在放但没声音」的按钮。
      FushiToast.show(
        msg: t.popup_ctx_preview_unavailable,
        severity: ToastSeverity.info,
      );
    }
  }

  Future<void> _previewWordAudio(int index) async {
    final bool ok = await _c.previewWordAudio(index);
    if (!ok && mounted) {
      FushiToast.show(
        msg: t.popup_advanced_mining_word_audio_preview_failed,
        severity: ToastSeverity.info,
      );
    }
  }

  void _toggleFold(_Fold fold) {
    setState(() {
      if (!_expanded.remove(fold)) _expanded.add(fold);
    });
  }

  /// `[` / `]` 增减前文，Shift+`[` / `]` 增减后文（`[` = 增、`]` = 减，与提示文案
  /// 「[ ] 增减」同序）。编辑态下不拦截：输入框里要能打出方括号。
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    // 贴右面板不许点画面关掉，路由自带的 Esc 关闭跟着「点外面关」一起没了，在这里补上。
    if (_side &&
        event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape) {
      unawaited(Navigator.of(context).maybePop());
      return KeyEventResult.handled;
    }
    if (_c.sentenceSection == null || _c.locked) return KeyEventResult.ignored;
    // 焦点在输入框里（卡片字段分区）：方括号是要打进字段的字，不是增减句子。
    final BuildContext? focused = FocusManager.instance.primaryFocus?.context;
    if (focused != null &&
        focused.findAncestorWidgetOfExactType<EditableText>() != null) {
      return KeyEventResult.ignored;
    }
    final HardwareKeyboard kb = HardwareKeyboard.instance;
    if (kb.isControlPressed || kb.isAltPressed || kb.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    // 认物理键：Shift+[ 在美式布局下的逻辑键是 `{`，各平台报法不一。
    final bool left =
        event.physicalKey == PhysicalKeyboardKey.bracketLeft ||
        event.logicalKey == LogicalKeyboardKey.bracketLeft ||
        event.logicalKey == LogicalKeyboardKey.braceLeft;
    final bool right =
        event.physicalKey == PhysicalKeyboardKey.bracketRight ||
        event.logicalKey == LogicalKeyboardKey.bracketRight ||
        event.logicalKey == LogicalKeyboardKey.braceRight;
    if (!left && !right) return KeyEventResult.ignored;
    unawaited(_c.adjustContext(prevDir: !kb.isShiftPressed, plus: left));
    return KeyEventResult.handled;
  }

  // ───────────────────────────── 构建 ─────────────────────────────

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _c,
    builder: (BuildContext context, Widget? _) => PopScope(
      // 取消要还原草稿；提交后只退路由。系统手势直接出栈时同样记住已关闭。
      canPop: _c.submitted,
      onPopInvokedWithResult: (bool didPop, Object? _) {
        if (didPop) {
          if (_c.submitted) _finished = true;
        } else {
          unawaited(_cancel());
        }
      },
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _onKey,
        child: _buildFrame(context),
      ),
    ),
  );

  // ───────────────────────────── 布局 ─────────────────────────────

  /// 这个页面实际有的可摆放分区（布局编辑器只列这些）。
  Set<AdvancedMiningPanelId> get _present => <AdvancedMiningPanelId>{
    if (_c.deckSection != null) AdvancedMiningPanelId.deck,
    if (_c.fieldsSection != null) AdvancedMiningPanelId.fields,
    if (_c.wordAudioSection != null) AdvancedMiningPanelId.wordAudio,
    if (_c.audioSection != null) AdvancedMiningPanelId.sentenceAudio,
    if (_c.videoSection != null ||
        _c.stillSection != null ||
        _c.mangaSection != null)
      AdvancedMiningPanelId.image,
  };

  /// 用户改了布局：对话框即时重排，并经宿主记住（下次打开沿用）。
  void _setLayout(AdvancedMiningLayout next) {
    if (next == _layout) return;
    setState(() => _layout = next);
    unawaited(_persistLayout(next));
  }

  Future<void> _persistLayout(AdvancedMiningLayout next) async {
    final Future<void> Function(AdvancedMiningLayout)? persist =
        widget.capabilities.setLayout;
    if (persist == null) return;
    try {
      await persist(next);
    } catch (e, stack) {
      // 记不住只影响下次打开；这次的布局已经生效（与「显示哪些字段」同一处理）。
      fushiDebugPrint('AdvancedMiningDialog.setLayout: $e\n$stack');
    }
  }

  /// 栏位选择看「这块屏能不能排双栏」而不是「此刻排没排双栏」：把分区全摆到一栏
  /// 后对话框会退回单栏，这时仍要能把它们摆回去。漫画宽屏左栏整高是裁切工作区，
  /// 分区一律在右栏；手机底部面板只有一栏。
  Future<void> _editLayout(BuildContext context) =>
      showAdvancedMiningLayoutEditor(
        context: context,
        initial: _layout,
        present: _present,
        onChanged: _setLayout,
        showColumns:
            !_sheet &&
            !_side &&
            _c.mangaSection == null &&
            MediaQuery.sizeOf(context).width - 80 >=
                kAdvancedMiningWideMinWidth,
      );

  /// 宽屏双栏的判据：左栏有东西（句子 / 裁切工作区 / 被摆到左栏的分区）且右栏
  /// 也有东西。全摆到一栏时退回单栏（窄对话框），不留一整栏空白。
  bool _wideFits(Size screen) {
    if (screen.width - 80 < kAdvancedMiningWideMinWidth) return false;
    if (_c.mangaSection != null) return true;
    final Set<AdvancedMiningPanelId> present = _present;
    final bool hasLeft =
        _c.sentenceSection != null ||
        _layout.visible(present, column: AdvancedMiningColumn.left).isNotEmpty;
    final bool hasRight = _layout
        .visible(present, column: AdvancedMiningColumn.right)
        .isNotEmpty;
    return hasLeft && hasRight;
  }

  Widget _buildFrame(BuildContext context) {
    final Size screen = MediaQuery.sizeOf(context);
    if (_sheet || _side) return _narrowBody(context);
    if (!_wideFits(screen)) {
      return FushiDialogFrame(
        maxWidth: 560,
        maxHeightFactor: 0.92,
        scrollable: false,
        child: _narrowBody(context),
      );
    }
    return FushiDialogFrame(
      maxWidth: kAdvancedMiningWideMaxWidth,
      maxHeightFactor: 0.94,
      scrollable: false,
      child: SizedBox(
        height: math.min(
          kAdvancedMiningWideMaxHeight,
          screen.height * 0.94 - 48,
        ),
        child: _wideBody(context),
      ),
    );
  }

  Widget _header(BuildContext context) {
    final String term =
        widget.capabilities.expression ?? widget.capabilities.matched;
    // BUG-2033：控件（关闭键）与标题块按各自实际高度垂直居中，不顶对齐。
    return Padding(
      padding: EdgeInsets.fromLTRB(24, _sheet ? 0 : 20, 12, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  t.popup_advanced_mining_eyebrow(term: term),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.fushiType.labelMedium.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  t.popup_advanced_mining_title,
                  style: context.fushiType.headlineSmallEmphasized,
                ),
              ],
            ),
          ),
          if (_present.isNotEmpty)
            FushiIconButtonControl(
              key: const ValueKey<String>('advanced-mining-layout-button'),
              tooltip: t.popup_advanced_mining_layout_title,
              onPressed: _c.locked
                  ? null
                  : () => unawaited(_editLayout(context)),
              icon: const FushiIcon(FushiIcons.dashboardCustomize, size: 22),
            ),
          FushiIconButtonControl(
            tooltip: t.popup_ctx_cancel,
            onPressed: _c.locked && !_c.submitted
                ? null
                : () => unawaited(_cancel()),
            icon: const FushiIcon(FushiIcons.close, size: 22),
          ),
        ],
      ),
    );
  }

  String get _confirmLabel {
    final String? deck = _c.targetDeckName;
    return deck == null
        ? t.popup_ctx_confirm
        : t.popup_advanced_mining_confirm_to_deck(deck: deck);
  }

  /// 主按钮。BUG-3211：放开最大高度，长卡组名在按钮里折行、按钮跟着长高，绝不截字。
  Widget _confirmButton({bool large = false}) => FushiFilledButton(
    autofocus: true,
    onPressed: _c.locked ? null : () => unawaited(_confirm()),
    style: ButtonStyle(
      maximumSize: const WidgetStatePropertyAll<Size>(Size.infinite),
      minimumSize: WidgetStatePropertyAll<Size>(Size(0, large ? 52 : 44)),
      padding: const WidgetStatePropertyAll<EdgeInsetsGeometry>(
        EdgeInsets.symmetric(horizontal: 24, vertical: 8),
      ),
    ),
    child: Text(_confirmLabel, textAlign: TextAlign.center),
  );

  Widget _cancelButton({bool large = false}) => FushiOutlinedButton(
    onPressed: _c.locked ? null : () => unawaited(_cancel()),
    style: ButtonStyle(
      maximumSize: const WidgetStatePropertyAll<Size>(Size.infinite),
      minimumSize: WidgetStatePropertyAll<Size>(Size(0, large ? 52 : 44)),
    ),
    child: Text(t.popup_ctx_cancel, textAlign: TextAlign.center),
  );

  Widget _resetButton() => FushiTextButton(
    onPressed: _c.locked ? null : () => unawaited(_c.resetToDefaults()),
    style: const ButtonStyle(
      maximumSize: WidgetStatePropertyAll<Size>(Size.infinite),
    ),
    child: Text(t.popup_advanced_mining_reset),
  );

  /// 一个可摆放分区的完整卡片（宽屏两栏 / 窄屏整块展开时用）。图片分区按页面给出
  /// 视频 / 静态截图 / 漫画取景预览。
  List<Widget> _panelCards(
    AdvancedMiningPanelId id, {
    bool mangaPreview = true,
  }) => switch (id) {
    AdvancedMiningPanelId.deck => <Widget>[
      if (_c.deckSection != null) AdvancedMiningDeckPanel(controller: _c),
    ],
    AdvancedMiningPanelId.fields => <Widget>[
      if (_c.fieldsSection != null) AdvancedMiningFieldsPanel(controller: _c),
    ],
    AdvancedMiningPanelId.wordAudio => <Widget>[
      if (_c.wordAudioSection != null)
        AdvancedMiningWordAudioPanel(
          controller: _c,
          onPreview: (int i) => unawaited(_previewWordAudio(i)),
        ),
    ],
    AdvancedMiningPanelId.sentenceAudio => <Widget>[
      if (_c.audioSection != null)
        AdvancedMiningAudioPanel(
          controller: _c,
          onTogglePreview: () => unawaited(_togglePreview()),
        ),
    ],
    AdvancedMiningPanelId.image => <Widget>[
      if (_c.videoSection != null)
        AdvancedMiningVideoImagePanel(controller: _c),
      if (_c.stillSection != null)
        AdvancedMiningStillImagePanel(controller: _c),
      if (mangaPreview && _c.mangaSection != null)
        MangaCropPreviewPanel(controller: _c),
    ],
  };

  Widget _sentencePanel() => AdvancedMiningSentencePanel(
    controller: _c,
    matched: widget.capabilities.matched,
    showShortcutHint: true,
  );

  /// 一栏分区卡：间距 12、按 [firstIndex] 起错峰进场。
  Widget _columnOf(List<Widget> cards, {required int firstIndex}) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      for (int i = 0; i < cards.length; i++) ...<Widget>[
        if (i > 0) const SizedBox(height: 12),
        FushiStaggeredEntrance(index: firstIndex + i, child: cards[i]),
      ],
    ],
  );

  /// 宽屏双栏（交互稿 ① / ②）：左栏句子（或漫画裁切工作区），其余分区按用户布局
  /// 分到左右两栏（反馈 aZ99bm9R6K：默认句子音频在左栏、紧跟句子）。
  Widget _wideBody(BuildContext context) {
    final bool manga = _c.mangaSection != null;
    final Set<AdvancedMiningPanelId> present = _present;
    final Widget left;
    final List<Widget> right;
    if (manga) {
      // 漫画：左栏整高是裁切工作区，分区一律在右栏（只按布局排序 / 显隐）；句子卡
      // 跟它的音频走——排在句子音频的槽位上（音频隐藏时位置照旧）。
      left = AdvancedMiningSectionShell(
        title: t.popup_advanced_mining_image_section,
        expandChild: true,
        child: MangaCropWorkspace(
          header: MangaCropChoiceChips(controller: _c),
          controller: _c,
          onSubmit: () => unawaited(_confirm()),
        ),
      );
      right = <Widget>[
        for (final AdvancedMiningPanelSlot slot in _layout.slots) ...<Widget>[
          if (slot.id == AdvancedMiningPanelId.sentenceAudio &&
              _c.sentenceSection != null)
            AdvancedMiningSentencePanel(
              controller: _c,
              matched: widget.capabilities.matched,
            ),
          if (!slot.hidden && present.contains(slot.id))
            ..._panelCards(slot.id),
        ],
      ];
    } else {
      final List<Widget> leftCards = <Widget>[
        if (_c.sentenceSection != null) _sentencePanel(),
        for (final AdvancedMiningPanelId id in _layout.visible(
          present,
          column: AdvancedMiningColumn.left,
        ))
          ..._panelCards(id),
      ];
      left = SingleChildScrollView(child: _columnOf(leftCards, firstIndex: 0));
      right = <Widget>[
        for (final AdvancedMiningPanelId id in _layout.visible(
          present,
          column: AdvancedMiningColumn.right,
        ))
          ..._panelCards(id),
      ];
    }
    return FushiEntranceScope(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _header(context),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Expanded(
                    child: manga
                        ? FushiStaggeredEntrance(index: 0, child: left)
                        : left,
                  ),
                  const SizedBox(width: 16),
                  SizedBox(
                    width: manga ? 340 : 400,
                    child: SingleChildScrollView(
                      child: _columnOf(right, firstIndex: 1),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 20, 20),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: <Widget>[
                Flexible(child: _resetButton()),
                Flexible(
                  flex: 3,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      _cancelButton(),
                      const SizedBox(width: 8),
                      Flexible(child: _confirmButton()),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 窄屏（手机底部面板 / 窄对话框，交互稿 ③）：句子区常驻展开，卡组 / 音频 / 图片
  /// 折叠成摘要行、点开就地展开；主按钮通栏在底部。分区顺序与显隐跟用户布局走
  /// （栏位在单栏里没有意义）。
  ///
  /// BUG-922：中间整块是**一个**滚动区（句子卡、摘要行、恢复默认都在里面），头尾
  /// 固定。矮窗里只是滚动变长，句子卡始终保有真实高度，不会被固定区挤塌成 0。
  ///
  /// 贴右面板（[AdvancedMiningPresentation.side]）用同一套内容，撑满整高、按钮贴底。
  Widget _narrowBody(BuildContext context) {
    // 有句子区时它常驻展开，其余分区折叠成摘要行，句子才不会被挤到屏外；没有句子
    // 区（纯查词页只有卡组、或只有音频）时没什么可让位的，分区直接整块展开——把
    // 唯一的分区折起来只会多一次点击。漫画框选始终走全屏页。
    final bool fold = _c.sentenceSection != null;
    final List<AdvancedMiningPanelId> order = _layout.visible(_present);
    final List<Widget> rows = _foldRows(context, order, foldInline: fold);
    final List<Widget> sections = <Widget>[
      if (_c.sentenceSection != null)
        AdvancedMiningSentencePanel(
          controller: _c,
          matched: widget.capabilities.matched,
        ),
      if (!fold)
        for (final AdvancedMiningPanelId id in order)
          // 漫画取景预览在窄屏不展开（框选走全屏页，见摘要行）。
          ..._panelCards(id, mangaPreview: false),
      if (rows.isNotEmpty)
        ClipRRect(
          borderRadius: const BorderRadius.all(Radius.circular(20)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              for (final (int i, Widget row) in rows.indexed) ...<Widget>[
                if (i > 0) const SizedBox(height: 2),
                row,
              ],
            ],
          ),
        ),
      Center(child: _resetButton()),
    ];
    return FushiEntranceScope(
      child: Column(
        mainAxisSize: _side ? MainAxisSize.max : MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _header(context),
          Flexible(
            fit: _side ? FlexFit.tight : FlexFit.loose,
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  for (int i = 0; i < sections.length; i++) ...<Widget>[
                    if (i > 0) const SizedBox(height: 12),
                    FushiStaggeredEntrance(index: i, child: sections[i]),
                  ],
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
            child: Row(
              children: <Widget>[
                _cancelButton(large: true),
                const SizedBox(width: 10),
                Expanded(child: _confirmButton(large: true)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 摘要行（按 [order] 的布局顺序）。[foldInline] 为 false 时卡组 / 音频 / 视频图片
  /// 已整块展开，只剩漫画那一行（它点开的是全屏框选页）。
  List<Widget> _foldRows(
    BuildContext context,
    List<AdvancedMiningPanelId> order, {
    required bool foldInline,
  }) => <Widget>[
    for (final AdvancedMiningPanelId id in order)
      ..._foldRowsOf(context, id, foldInline: foldInline),
  ];

  List<Widget> _foldRowsOf(
    BuildContext context,
    AdvancedMiningPanelId id, {
    required bool foldInline,
  }) => switch (id) {
    AdvancedMiningPanelId.deck => <Widget>[
      if (foldInline && _c.deckSection != null)
        _FoldRow(
          label: t.popup_advanced_mining_deck_section,
          value: _c.deckName ?? '—',
          expanded: _expanded.contains(_Fold.deck),
          onTap: () => _toggleFold(_Fold.deck),
          child: AdvancedMiningDeckPanel(controller: _c, embedded: true),
        ),
    ],
    AdvancedMiningPanelId.fields => <Widget>[
      if (foldInline && _c.fieldsSection != null)
        _FoldRow(
          label: t.popup_advanced_mining_fields_section,
          value: _fieldsSummary(),
          expanded: _expanded.contains(_Fold.fields),
          onTap: () => _toggleFold(_Fold.fields),
          child: AdvancedMiningFieldsPanel(controller: _c, embedded: true),
        ),
    ],
    AdvancedMiningPanelId.wordAudio => <Widget>[
      if (foldInline && _c.wordAudioSection != null)
        _FoldRow(
          label: t.popup_advanced_mining_word_audio_section,
          value: advancedMiningWordAudioSummary(_c),
          expanded: _expanded.contains(_Fold.wordAudio),
          onTap: () => _toggleFold(_Fold.wordAudio),
          child: AdvancedMiningWordAudioPanel(
            controller: _c,
            embedded: true,
            onPreview: (int i) => unawaited(_previewWordAudio(i)),
          ),
        ),
    ],
    AdvancedMiningPanelId.sentenceAudio => <Widget>[
      if (foldInline && _c.audioSection != null)
        _FoldRow(
          label: t.popup_advanced_mining_audio_section,
          value: _audioSummary(),
          expanded: _expanded.contains(_Fold.audio),
          onTap: () => _toggleFold(_Fold.audio),
          trailing: _c.audioWindow != null && !_c.omitAudio
              ? AdvancedMiningPreviewButton(
                  previewing: _c.previewing,
                  size: 36,
                  onPressed: _c.locked
                      ? null
                      : () => unawaited(_togglePreview()),
                )
              : null,
          child: AdvancedMiningAudioPanel(
            controller: _c,
            embedded: true,
            onTogglePreview: () => unawaited(_togglePreview()),
          ),
        ),
    ],
    AdvancedMiningPanelId.image => <Widget>[
      if (foldInline && _c.videoSection != null)
        _FoldRow(
          label: t.popup_advanced_mining_image_section,
          value: _videoSummary(),
          expanded: _expanded.contains(_Fold.image),
          onTap: () => _toggleFold(_Fold.image),
          child: AdvancedMiningVideoImagePanel(controller: _c, embedded: true),
        ),
      if (foldInline && _c.stillSection != null)
        _FoldRow(
          label: t.popup_advanced_mining_image_section,
          value: advancedMiningStillSummary(_c),
          expanded: _expanded.contains(_Fold.image),
          onTap: () => _toggleFold(_Fold.image),
          child: AdvancedMiningStillImagePanel(controller: _c, embedded: true),
        ),
      // 漫画的框选需要整屏：摘要行点开进入全屏框选页，而不是在面板里挤一张小图。
      if (_c.mangaSection != null)
        _FoldRow(
          label: t.popup_advanced_mining_image_section,
          value: _c.mangaLoading ? '…' : mangaCropSummary(_c),
          expanded: false,
          opensPage: true,
          onTap: _c.locked || _c.mangaLoading
              ? null
              : () => unawaited(MangaCropFullscreenPage.open(context, _c)),
        ),
    ],
  };

  /// 显示中的字段名（「Sentence · MainDefinition」）；一个都没选时是「—」。
  String _fieldsSummary() {
    final List<String> names = <String>[
      for (final AdvancedMiningField f in _c.shownFields) f.name,
    ];
    return names.isEmpty ? '—' : names.join(' · ');
  }

  String _audioSummary() {
    if (_c.omitAudio) return t.popup_advanced_mining_audio_none;
    if (!(_c.audioSection?.adjustable ?? true)) {
      return t.popup_advanced_mining_audio_follow;
    }
    if (!_c.audioLoaded) return '…';
    final AdvancedMiningAudioWindow? w = _c.audioWindow;
    if (w == null) return t.popup_advanced_mining_audio_unavailable;
    return '${t.popup_advanced_mining_audio_follow} · '
        '${formatAdvancedMiningDuration(w.durationMs)}';
  }

  String _videoSummary() {
    final VideoMiningImageMode? mode = _c.videoImageMode;
    if (mode == null) return t.popup_advanced_mining_image_none;
    final String label = videoImageModeLabel(mode);
    if (mode.isStill) {
      final int? at = _c.stillFrameMs;
      return at == null ? label : '$label · ${formatAdvancedMiningTime(at)}';
    }
    final AdvancedMiningAudioWindow? w = _c.audioWindow;
    if (w == null) return label;
    return '$label · ${formatAdvancedMiningTime(w.startMs)} – '
        '${formatAdvancedMiningTime(w.endMs)}';
  }
}

/// 窄屏的一行摘要（「卡组　日语::挖矿　›」）；点开就地展开该分区的完整内容，
/// 展开 / 收起带尺寸补间与箭头旋转。[opensPage] 时箭头不旋转（点开的是另一页）。
class _FoldRow extends StatelessWidget {
  const _FoldRow({
    required this.label,
    required this.value,
    required this.expanded,
    required this.onTap,
    this.trailing,
    this.child,
    this.opensPage = false,
  });

  final String label;
  final String value;
  final bool expanded;
  final VoidCallback? onTap;
  final Widget? trailing;
  final Widget? child;
  final bool opensPage;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    // 摘要行与分区卡同一面（设计令牌的分组面，FushiCard 默认底）。
    final Color surface = FushiDesignTokens.of(context).surfaces.group;
    final Widget row = FushiPressScale(
      enabled: onTap != null,
      child: Material(
        color: surface,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                children: <Widget>[
                  SizedBox(
                    width: 72,
                    child: Text(
                      label,
                      style: context.fushiType.titleSmallEmphasized,
                    ),
                  ),
                  Expanded(
                    child: Text(
                      value,
                      style: context.fushiType.bodyMedium.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  if (trailing != null) ...<Widget>[
                    const SizedBox(width: 8),
                    trailing!,
                  ],
                  const SizedBox(width: 4),
                  AnimatedRotation(
                    turns: expanded ? 0.25 : 0,
                    duration: fushiMotionDuration(context, FushiMotion.short),
                    curve: FushiMotion.standard,
                    child: FushiIcon(
                      FushiIcons.chevronRight,
                      size: 20,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    return Semantics(
      expanded: opensPage ? null : expanded,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          row,
          if (child != null)
            FushiAnimatedSize(
              duration: context.fushiMotion.spatialDefault.duration,
              curve: context.fushiMotion.spatialDefault.curve,
              alignment: Alignment.topCenter,
              child: expanded
                  ? ColoredBox(color: surface, child: child)
                  : const SizedBox(width: double.infinity),
            ),
        ],
      ),
    );
  }
}
