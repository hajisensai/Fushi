import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:collection/collection.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_dialog_color_picker.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:fushi/src/utils/components/fushi_bottom_action_bar.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/ai/ai_saved_prompt_picker.dart';
import 'package:fushi/src/ai/ai_saved_prompts.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi/src/ai/ai_lapis_style_assistant.dart';
import 'package:fushi/src/anki/anki_view_model.dart' show AnkiViewModel;
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi/src/pages/implementations/ai_provider_settings_section.dart'
    show aiFailureText;
import 'package:fushi/src/webview/webview_death_guard.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_anki/fushi_anki.dart';

typedef LapisPreviewBuilder =
    Widget Function(
      BuildContext context,
      LapisVisualField selectedField,
      bool showBack,
    );

/// 解析「Lapis 卡片样式」功能当前可用的 AI 提供商。返回 null = 没配 / 配的那家
/// 已被删或没配全，页面据此提示去设置里配，而**不发请求**。
///
/// 做成回调而不是在页面内读偏好，是为了让本页保持零 Riverpod 依赖（widget 测试
/// 不必挂 `ProviderScope`）；生产路径由 `anki_settings_page.dart` 从 AppModel
/// 偏好里解析后传入。不传 = 视为没配。
typedef LapisStyleAiProviderResolver = AiProviderConfig? Function();

/// 造 AI 调用客户端。测试注入假 `http.Client` 走这条缝；生产路径恒是
/// [AiChatClient] 的默认构造。
typedef LapisStyleAiClientFactory = AiChatClient Function();

/// 选中某个 Anki 字段的占位符时弹选择器；返回 null = 用户取消。
typedef LapisHandlebarPicker =
    Future<String?> Function(String ankiField, String currentValue);

/// 可视化编辑器的保存结果。
///
/// 字段映射与 CSS 一起走「保存/取消」这一个闸门：映射如果边改边落盘，「取消」
/// 就只能撤回样式、撤不回映射，同一个页面出现两套生效语义。
class LapisVisualEditorResult {
  const LapisVisualEditorResult({
    required this.customCss,
    required this.fieldMappings,
    this.blocks = const <LapisCustomBlock>[],
  });

  final String customCss;

  /// Anki 字段名 → Fushi 占位符。只含**本次被改过**的字段，调用方逐条写回即可。
  final Map<String, String> fieldMappings;

  /// 自定义区域的**完整**列表（不是 diff）：区域的增删改都在这一份里表达，
  /// 调用方整份覆盖存回即可。
  final List<LapisCustomBlock> blocks;
}

/// 把编辑器的保存结果落盘（设置页保存与控制通道 `lapis_visual_editor` 共用）：
/// CSS、区域整份覆盖，字段映射逐条写回。只落 Fushi 偏好，推到 Anki 另走「应用样式」。
Future<void> applyLapisVisualEditorResult(
  AnkiViewModel vm,
  LapisVisualEditorResult result,
) async {
  await vm.setLapisCustomCss(result.customCss);
  await vm.setLapisCustomBlocks(result.blocks);
  for (final MapEntry<String, String> entry in result.fieldMappings.entries) {
    await vm.updateFieldMapping(entry.key, entry.value);
  }
}

/// Lapis 卡片的可视化编辑入口：样式 + 区块位置 + 字段映射。
///
/// 预览使用 vendored Lapis 原始 CSS 和与真实模板同名的 DOM selector；样式与布局
/// 只改 [lapisVisualCssBeginMarker] 托管区，完整手写 CSS 仍在「高级 CSS」中保留。
class LapisStyleEditorPage extends StatefulWidget {
  const LapisStyleEditorPage({
    required this.initialCustomCss,
    required this.fontScalePercent,
    this.noteTypeFields = const <String>[],
    this.initialFieldMappings = const <String, String>{},
    this.initialBlocks = const <LapisCustomBlock>[],
    this.baseCss,
    this.pickHandlebar,
    this.previewBuilder,
    this.resolveAiProvider,
    this.aiClientFactory,
    this.aiEnabled = true,
    this.savedPromptStoreOf,
    super.key,
  });

  final String initialCustomCss;
  final int fontScalePercent;

  /// 当前所选 Anki 卡型的字段名。字段映射区按它自我门控：卡型里没有的字段一律
  /// 不显示，所以用户选的不是 Lapis 时不会把映射写到别的卡型头上。
  final List<String> noteTypeFields;

  /// 当前 Anki 字段 → 占位符映射。
  final Map<String, String> initialFieldMappings;

  /// 已配置的自定义区域。
  final List<LapisCustomBlock> initialBlocks;

  /// 预览用的**基线样式**：用户 Anki 里现有的 Lapis CSS（剥掉 Fushi 托管区段）。
  ///
  /// null = 拿不到（未连接 Anki / 卡型不存在），退回 Fushi 内置的 vendored 副本。
  /// 传真实值才能让编辑器里看到的卡片与他真卡一致——用户反馈「调整器里默认的
  /// Lapis 和默认的 Lapis 不一样」正是因为这里一直注入内置副本。
  final String? baseCss;

  /// 为 null = 不提供映射编辑（例如未连接 Anki）。
  final LapisHandlebarPicker? pickHandlebar;

  /// Widget 测试用替身，避免测试环境创建原生 WebView。
  @visibleForTesting
  final LapisPreviewBuilder? previewBuilder;

  /// 「让 AI 帮忙」用的提供商解析；null = 没配。
  final LapisStyleAiProviderResolver? resolveAiProvider;

  /// 「让 AI 帮忙」区是否出现。调用方按 AI 模块开关（`isAiModuleEnabled`）求值后
  /// 传入——本页零 Riverpod 依赖，不自己读 AppModel；false 时整段不渲染。
  final bool aiEnabled;

  /// 「已保存的提示词」的存取（生产 = 应用偏好仓库，由调用方传入，理由同
  /// [aiEnabled]）；null = 不显示该按钮。
  final AiSavedPromptStore Function()? savedPromptStoreOf;

  @visibleForTesting
  final LapisStyleAiClientFactory? aiClientFactory;

  @override
  State<LapisStyleEditorPage> createState() => _LapisStyleEditorPageState();
}

class _LapisStyleEditorPageState extends State<LapisStyleEditorPage> {
  /// 窄屏下实时预览是否收起（页头「预览」开关）。宽屏恒显示。
  bool _previewCollapsed = false;

  /// 上一帧是否宽屏两栏（只驱动页头开关的显隐）。
  bool _wideLayout = true;

  late final TextEditingController _advancedCssController;
  late final String _initialComposedCss;
  late final Map<LapisVisualField, LapisVisualRule> _rules;
  late LapisVisualLayout _layout;
  late List<LapisCustomBlock> _blocks;
  late final String _initialBlocksJson;

  /// 非 null = 当前编辑的是这个自定义区域（与 [_selectedField] 互斥）。样式
  /// 控件读写它自己的 rule，所以区域不需要另一套样式 UI。
  String? _selectedBlockId;

  /// 本次改过的字段映射（Anki 字段名 → 占位符），保存时才回传。
  final Map<String, String> _mappingEdits = <String, String>{};

  /// 打开时托管区段相对用户自由 CSS 的位置，保存时原样写回（见
  /// [composeLapisVisualStyleSheet]）。托管区段整块 `!important`，把用户写在
  /// 它之后的覆盖搬到前面就等于静默推翻用户改动。
  late final bool _managedFirst;
  LapisVisualField _selectedField = LapisVisualField.expression;
  bool _showBack = true;
  bool _allowPop = false;
  InAppWebViewController? _previewController;

  final TextEditingController _aiRequestController = TextEditingController();

  /// AI 区的一句话状态（已填入 / 没配提供商 / 失败原因）。null = 还没跑过。
  String? _aiMessage;

  /// AI 对自己这组改动的说明，原样显示。
  String _aiExplanation = '';
  bool _aiBusy = false;

  /// renderer 死亡处置（救命动作 = 下面 [InAppWebView.onRenderProcessGone] 传了
  /// 非 null 回调，否则 Android 会连坐杀掉整个 app）。
  ///
  /// 这块预览是**纯只读渲染**：用户编辑的规则/布局/自由 CSS 全在本 State 的
  /// `_rules` / `_layout` / `_advancedCssController` 里，`_save()` 一个字节都不
  /// 从 WebView 取。所以重建零损失，flush 只需丢掉报废的 controller，
  /// `onLoadStop → _refreshPreview()` 会把预览自愈回来。
  late final WebViewDeathGuard _previewDeathGuard = WebViewDeathGuard(
    surface: 'lapis_style_preview',
    flushBeforeRebuild: () async => _previewController = null,
    afterRebuild: () {
      if (mounted) setState(() {});
    },
  );

  static const List<String> _colorChoices = <String>[
    '#2F6B5F',
    '#3D5A80',
    '#8A5A44',
    '#A13D63',
    '#C47F17',
  ];
  static const List<String> _highlightChoices = <String>[
    '#FFF0A6',
    '#D9EAD3',
    '#DDEBFF',
    '#F7D7E3',
    '#E8DDF5',
  ];

  @override
  void initState() {
    super.initState();
    final LapisVisualStyleSheet sheet = splitLapisVisualStyleSheet(
      widget.initialCustomCss,
    );
    _rules = Map<LapisVisualField, LapisVisualRule>.of(sheet.rules);
    _layout = sheet.layout;
    _blocks = List<LapisCustomBlock>.of(widget.initialBlocks);
    _initialBlocksJson = jsonEncode(lapisBlocksToJson(_blocks));
    _managedFirst = sheet.managedFirst;
    _advancedCssController = TextEditingController(text: sheet.freeformCss)
      ..addListener(_handleAdvancedCssChanged);
    _initialComposedCss = _composeCustomCss();
  }

  @override
  void dispose() {
    _previewController = null;
    _advancedCssController
      ..removeListener(_handleAdvancedCssChanged)
      ..dispose();
    _aiRequestController.dispose();
    super.dispose();
  }

  // ── AI 生成 ──────────────────────────────────────────────────────────────

  Future<void> _runAi() async {
    if (_aiBusy) return;
    final String request = _aiRequestController.text.trim();
    if (request.isEmpty) return;
    final AiProviderConfig? provider = widget.resolveAiProvider?.call();
    if (provider == null) {
      // 没有可用提供商就**一个请求都不发**：发出去只会拿回一条脱敏错误码，用户
      // 还得自己猜「是 key 错了还是根本没配」。
      setState(() {
        _aiMessage = t.ai_assist_no_provider;
        _aiExplanation = '';
      });
      return;
    }
    setState(() {
      _aiBusy = true;
      _aiMessage = null;
      _aiExplanation = '';
    });
    final AiChatClient client =
        widget.aiClientFactory?.call() ??
        AiChatClient(feature: AiFeature.lapisStyle);
    try {
      final AiLapisStyleSuggestion suggestion = await requestAiLapisStyle(
        client: client,
        provider: provider,
        request: request,
        currentRules: _rules,
        currentCss: _advancedCssController.text,
      );
      if (!mounted) return;
      if (suggestion.isEmpty) {
        setState(() => _aiMessage = t.ai_assist_empty);
        return;
      }
      // 只进**草稿**：规则并进可视化规则表（同字段整条替换），CSS 追加到自由
      // CSS 之后；推送到 Anki 仍然只有「保存 → 应用」那一条路径。
      setState(() {
        _rules.addAll(suggestion.rules);
        _aiMessage = t.lapis_style_ai_applied;
        _aiExplanation = suggestion.explanation;
      });
      if (suggestion.css.isNotEmpty) {
        // controller 的 listener 会 setState + 刷预览。
        _advancedCssController.text = appendAiLapisCss(
          _advancedCssController.text,
          suggestion.css,
        );
      } else {
        _refreshPreview();
      }
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        FushiSnackBar(
          content: Text(
            suggestion.explanation.isEmpty
                ? t.lapis_style_ai_applied
                : '${t.lapis_style_ai_applied}\n${suggestion.explanation}',
          ),
        ),
      );
    } on AiChatFailure catch (failure) {
      if (!mounted) return;
      setState(
        () => _aiMessage = t.ai_assist_failed(
          reason: aiFailureText(failure.message),
        ),
      );
    } finally {
      client.close();
      if (mounted) setState(() => _aiBusy = false);
    }
  }

  /// 「让 AI 帮忙」区：输入框 + 生成按钮 + 状态行，与 gal 文本处理编辑器同款。
  Widget _buildAiSection(FushiDesignTokens tokens) {
    // M3E：AI 区是 tertiaryContainer 饱和色块（与普通控件组区分开）。
    // 色块上的文字跟卡片配对前景（tokens.type 自带页面前景，会盖掉卡片的
    // onTertiaryContainer，HBK-AUDIT-022）。
    final Color? onCard = fushiCardToneColors(
      context,
      FushiCardTone.tertiary,
    )?.onContainer;
    return FushiCard(
      key: const ValueKey<String>('lapis-ai-section'),
      tone: FushiCardTone.tertiary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            t.ai_assist_section,
            style: tokens.type.sectionLabel.copyWith(color: onCard),
          ),
          SizedBox(height: tokens.spacing.gap),
          FushiTextField(
            key: const ValueKey<String>('lapis-ai-request'),
            controller: _aiRequestController,
            hintText: t.lapis_style_ai_hint,
            minLines: 1,
            maxLines: 3,
          ),
          SizedBox(height: tokens.spacing.gap),
          Wrap(
            spacing: tokens.spacing.gap,
            runSpacing: tokens.spacing.gap / 2,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              FushiFilledButton.icon(
                key: const ValueKey<String>('lapis-ai-generate'),
                onPressed: _aiBusy ? null : () => unawaited(_runAi()),
                icon: _aiBusy
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: FushiCircularProgressIndicator(strokeWidth: 2),
                      )
                    : const FushiIcon(FushiIcons.ai),
                label: Text(
                  _aiBusy ? t.ai_assist_working : t.ai_assist_generate,
                ),
              ),
              if (widget.savedPromptStoreOf
                  case final AiSavedPromptStore Function() savedPromptStoreOf)
                AiSavedPromptButton(
                  scene: AiPromptScene.lapisStyle,
                  controller: _aiRequestController,
                  enabled: !_aiBusy,
                  showLabel: true,
                  storeOf: savedPromptStoreOf,
                ),
            ],
          ),
          if (_aiMessage != null) ...<Widget>[
            SizedBox(height: tokens.spacing.gap),
            Text(
              _aiMessage!,
              key: const ValueKey<String>('lapis-ai-message'),
              style: tokens.type.listSubtitle.copyWith(color: onCard),
            ),
          ],
          if (_aiExplanation.isNotEmpty) ...<Widget>[
            SizedBox(height: tokens.spacing.gap / 2),
            Text(
              _aiExplanation,
              key: const ValueKey<String>('lapis-ai-explanation'),
              style: tokens.type.listSubtitle.copyWith(color: onCard),
            ),
          ],
        ],
      ),
    );
  }

  String _composeCustomCss() => composeLapisVisualStyleSheet(
    freeformCss: _advancedCssController.text,
    rules: _rules,
    layout: _layout,
    extraManagedCss: buildLapisBlocksCss(_blocks),
    managedFirst: _managedFirst,
  );

  bool get _isDirty =>
      _composeCustomCss() != _initialComposedCss ||
      _mappingEdits.isNotEmpty ||
      jsonEncode(lapisBlocksToJson(_blocks)) != _initialBlocksJson;

  /// 当前选中的自定义区域；没选区域时为 null。
  LapisCustomBlock? get _selectedBlock => _selectedBlockId == null
      ? null
      : _blocks.firstWhereOrNull(
          (LapisCustomBlock b) => b.id == _selectedBlockId,
        );

  /// 字段当前占位符：本次改过的优先，否则取进页面时的值。
  String _mappingFor(String ankiField) =>
      _mappingEdits[ankiField] ?? widget.initialFieldMappings[ankiField] ?? '';

  LapisVisualRule get _selectedRule =>
      _selectedBlock?.rule ?? _rules[_selectedField] ?? const LapisVisualRule();

  /// 选中目标是不是一个「框」（能设边框/圆角/内外边距）。自定义区域本身就是个
  /// div，恒为 true。
  bool get _selectedSupportsBoxLayout =>
      _selectedBlockId != null || _selectedField.supportsBoxLayout;

  void _handleAdvancedCssChanged() {
    setState(() {});
    _refreshPreview();
  }

  void _selectField(LapisVisualField field) {
    if (_selectedField == field &&
        _selectedBlockId == null &&
        (_showBack || !field.backOnly)) {
      return;
    }
    setState(() {
      _selectedBlockId = null;
      _selectedField = field;
      if (field.backOnly) _showBack = true;
    });
    _refreshPreview();
  }

  void _updateSelectedRule(LapisVisualRule rule) {
    final String? blockId = _selectedBlockId;
    setState(() {
      if (blockId != null) {
        // 区域样式内嵌在区域自己身上——删区域时样式一起没，不留孤儿规则。
        _blocks = _blocks
            .map(
              (LapisCustomBlock b) =>
                  b.id == blockId ? b.copyWith(rule: rule) : b,
            )
            .toList();
      } else if (rule.isDefault) {
        _rules.remove(_selectedField);
      } else {
        _rules[_selectedField] = rule;
      }
    });
    _refreshPreview();
  }

  void _selectBlock(String id) {
    if (_selectedBlockId == id) return;
    setState(() {
      _selectedBlockId = id;
      _showBack = true; // 自定义区域只在背面。
    });
    _refreshPreview();
  }

  void _addBlock() {
    final String id = nextLapisBlockId(_blocks);
    setState(() {
      _blocks = <LapisCustomBlock>[
        ..._blocks,
        LapisCustomBlock(
          id: id,
          anchor: LapisBlockAnchor.belowDefinition,
          fields: const <String>[],
        ),
      ];
      _selectedBlockId = id;
      _showBack = true;
    });
    _refreshPreview();
  }

  void _removeBlock(String id) {
    setState(() {
      _blocks = _blocks.where((LapisCustomBlock b) => b.id != id).toList();
      if (_selectedBlockId == id) _selectedBlockId = null;
    });
    _refreshPreview();
  }

  void _updateBlock(String id, LapisCustomBlock Function(LapisCustomBlock) f) {
    setState(() {
      _blocks = _blocks
          .map((LapisCustomBlock b) => b.id == id ? f(b) : b)
          .toList();
    });
    _refreshPreview();
  }

  void _updateLayout(LapisVisualLayout layout) {
    setState(() => _layout = layout);
    _refreshPreview();
  }

  Future<void> _editMapping(String ankiField) async {
    final LapisHandlebarPicker? picker = widget.pickHandlebar;
    if (picker == null) return;
    final String current = _mappingFor(ankiField);
    final String? next = await picker(ankiField, current);
    if (next == null || !mounted || next == current) return;
    setState(() {
      // 改回进页面时的原值 = 没改过，从 diff 里撤掉，别让保存按钮假亮。
      if (next == (widget.initialFieldMappings[ankiField] ?? '')) {
        _mappingEdits.remove(ankiField);
      } else {
        _mappingEdits[ankiField] = next;
      }
    });
  }

  void _setShowBack(bool value) {
    if (_showBack == value) return;
    setState(() => _showBack = value);
    _refreshPreview();
  }

  Future<void> _refreshPreview() async {
    final InAppWebViewController? controller = _previewController;
    if (controller == null) return;
    final String css = _composePreviewCss();
    try {
      await controller.evaluateJavascript(
        source: buildLapisStylePreviewRefreshScript(
          css: css,
          selectedField: _selectedField,
          showBack: _showBack,
          selectedBlockId: _selectedBlockId,
        ),
      );
    } catch (_) {
      // 页面退出或平台 WebView 正在重建时的刷新是尽力而为；下一次 onLoadStop
      // 会用当前 Dart 状态完整重放。
    }
  }

  Future<void> _attemptClose() async {
    if (!_isDirty) {
      _pop();
      return;
    }
    final bool discard = await showFushiConfirmDialog(
      context: context,
      title: t.book_css_editor_unsaved_changes,
      message: t.book_css_editor_unsaved_changes_message,
      icon: FushiIcons.delete,
      confirmLabel: t.book_css_editor_discard,
      destructive: true,
    );
    if (discard) _pop();
  }

  void _save() => _pop(
    LapisVisualEditorResult(
      customCss: _composeCustomCss(),
      fieldMappings: Map<String, String>.of(_mappingEdits),
      blocks: List<LapisCustomBlock>.of(_blocks),
    ),
  );

  void _pop([LapisVisualEditorResult? result]) {
    if (!mounted) return;
    setState(() => _allowPop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).pop(result);
    });
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return PopScope(
      canPop: _allowPop,
      onPopInvokedWithResult: (bool didPop, _) {
        if (!didPop) unawaited(_attemptClose());
      },
      child: FushiToolScaffold(
        title: t.anki_lapis_visual_editor,
        actions: <Widget>[
          if (!_wideLayout)
            // 页头动作用 [FushiIconButton]（切换态走 selected）：收纳判据只认它。
            FushiIconButton(
              tooltip: t.anki_lapis_visual_preview,
              selected: !_previewCollapsed,
              icon: _previewCollapsed
                  ? FushiIcons.visibilityOff
                  : FushiIcons.visibility,
              onTap: () =>
                  setState(() => _previewCollapsed = !_previewCollapsed),
            ),
          FushiSegmentedButton<bool>(
            showSelectedIcon: false,
            segments: <ButtonSegment<bool>>[
              ButtonSegment<bool>(
                value: false,
                icon: const FushiIcon(FushiIcons.ankiCard),
                label: Text(t.anki_lapis_visual_front),
              ),
              ButtonSegment<bool>(
                value: true,
                icon: const FushiIcon(FushiIcons.swap),
                label: Text(t.anki_lapis_visual_back),
              ),
            ],
            selected: <bool>{_showBack},
            onSelectionChanged: (Set<bool> value) => _setShowBack(value.first),
          ),
        ],
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1180),
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                tokens.spacing.card,
                tokens.spacing.gap,
                tokens.spacing.card,
                0,
              ),
              child: LayoutBuilder(
                builder: (BuildContext context, BoxConstraints constraints) {
                  final Widget preview = _buildPreview(tokens);
                  final Widget controls = _buildControls(tokens);
                  final bool wide = constraints.maxWidth >= 820;
                  if (wide != _wideLayout) {
                    // 只给页头的「预览」开关读：宽屏恒显预览，开关不出现。
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (mounted) setState(() => _wideLayout = wide);
                    });
                  }
                  if (wide) {
                    // 宽屏两栏：左侧控件分组卡（自滚动），右侧实时卡片预览
                    // 钉在原位（sticky）。焦点顺序：左栏 → 预览。
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        SizedBox(
                          width: 380,
                          child: FocusTraversalGroup(child: controls),
                        ),
                        SizedBox(width: tokens.spacing.card),
                        Expanded(child: FocusTraversalGroup(child: preview)),
                      ],
                    );
                  }
                  // 窄屏：预览在上（页头开关可收起，弹簧尺寸动画），控件在下。
                  final FushiSpringSpec spring =
                      context.fushiMotion.spatialDefault;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      FushiAnimatedSize(
                        duration: spring.duration,
                        curve: spring.curve,
                        alignment: Alignment.topCenter,
                        child: _previewCollapsed
                            ? const SizedBox(width: double.infinity)
                            : Padding(
                                padding: EdgeInsets.only(
                                  bottom: tokens.spacing.card,
                                ),
                                // 键盘弹起、动作条跟着上移后可用高度会低于 320：
                                // 按比例让出控件区，不溢出。
                                child: SizedBox(
                                  height: math.min(
                                    320,
                                    constraints.maxHeight * 0.55,
                                  ),
                                  child: preview,
                                ),
                              ),
                      ),
                      Expanded(child: controls),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
        // 共享底部动作条：MD3 贴底 surfaceContainer 条，Apple 悬浮玻璃胶囊。
        bottomNavigationBar: FushiBottomActionBar(
          actions: <Widget>[
            FushiTextButton(
              onPressed: _attemptClose,
              child: Text(t.dialog_cancel),
            ),
            FushiFilledButton.icon(
              onPressed: _isDirty ? _save : null,
              icon: const FushiIcon(FushiIcons.save),
              label: Text(t.dialog_save),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPreview(FushiDesignTokens tokens) {
    final Widget? testPreview = widget.previewBuilder?.call(
      context,
      _selectedField,
      _showBack,
    );
    final Widget preview = testPreview ?? _buildWebPreview();
    return Semantics(
      label: t.anki_lapis_visual_preview,
      // 实时预览框：M3E 卡片圆角（20）+ outlineVariant 细边。
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: tokens.surfaces.page,
          borderRadius: FushiM3eShape.cardRadius,
          border: Border.all(
            color: Theme.of(context).colorScheme.outlineVariant,
          ),
        ),
        child: ClipRRect(
          borderRadius: FushiM3eShape.cardRadius,
          child: preview,
        ),
      ),
    );
  }

  /// 预览注入的完整样式 = 用户自己的基线 + 本次客制化。
  String _composePreviewCss() => composeLapisCssOnBase(
    baseCss: widget.baseCss ?? LapisNoteType.template.css,
    fontScalePercent: widget.fontScalePercent,
    customCss: _composeCustomCss(),
  );

  Widget _buildWebPreview() {
    final String css = _composePreviewCss();
    return KeyedSubtree(
      key: _previewDeathGuard.rebuildKey,
      child: _buildWebPreviewSurface(css),
    );
  }

  Widget _buildWebPreviewSurface(String css) {
    return InAppWebView(
      initialData: InAppWebViewInitialData(
        data: buildLapisStylePreviewHtml(
          css: css,
          selectedField: _selectedField,
          showBack: _showBack,
          darkMode: Theme.of(context).brightness == Brightness.dark,
          blocks: _blocks,
          selectedBlockId: _selectedBlockId,
        ),
        mimeType: 'text/html',
        encoding: 'utf-8',
      ),
      initialSettings: InAppWebViewSettings(
        javaScriptEnabled: true,
        supportZoom: false,
        disableContextMenu: true,
        horizontalScrollBarEnabled: false,
        transparentBackground: false,
      ),
      onWebViewCreated: (InAppWebViewController controller) {
        _previewController = controller;
        controller.addJavaScriptHandler(
          handlerName: 'selectLapisVisualField',
          callback: (List<dynamic> arguments) {
            final Object? raw = arguments.isEmpty ? null : arguments.first;
            if (raw is! String) return null;
            if (!mounted) return null;
            final String? blockId = lapisBlockIdFromPreviewTarget(raw);
            if (blockId != null) {
              if (_blocks.any((LapisCustomBlock b) => b.id == blockId)) {
                _selectBlock(blockId);
              }
              return null;
            }
            final LapisVisualField? field = LapisVisualField.fromWireName(raw);
            if (field != null) _selectField(field);
            return null;
          },
        );
      },
      onLoadStop: (_, __) => _refreshPreview(),
      // 非 null 本身就是救命动作：Java 侧据此 `return true`，不再连坐杀 app。
      onWebContentProcessDidTerminate: (InAppWebViewController _) =>
          unawaited(_previewDeathGuard.handleWebContentTerminated()),
      onRenderProcessGone:
          (InAppWebViewController _, RenderProcessGoneDetail detail) =>
              unawaited(
                _previewDeathGuard.handleDeath(
                  didCrash: detail.didCrash,
                  rendererPriorityAtExit: detail.rendererPriorityAtExit,
                ),
              ),
    );
  }

  Widget _buildControls(FushiDesignTokens tokens) {
    final LapisVisualRule rule = _selectedRule;
    // 左栏：每组控件一张 M3E 卡（圆角 20、组间 12），首屏错峰进场。
    final Widget gap = SizedBox(height: tokens.spacing.gap * 1.5);
    return FushiEntranceScope(
      child: SingleChildScrollView(
        padding: EdgeInsets.only(bottom: tokens.spacing.card),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            _controlGroup(0, <Widget>[
              Text(
                t.anki_lapis_visual_select_field,
                style: tokens.type.sectionLabel,
              ),
              SizedBox(height: tokens.spacing.gap / 2),
              // 「不知道怎么用」的正面回答：说清「选中的就是下面控件在改的东西」。
              Text(
                t.anki_lapis_visual_select_field_hint,
                style: tokens.type.listSubtitle,
              ),
              SizedBox(height: tokens.spacing.gap),
              // 当前目标做成一条实底横幅：原来只是一行细灰字的面包屑，在一排 chip
              // 里根本看不出「现在选的是哪个」（用户反馈「右排的不明显」）。
              _buildCurrentTargetBanner(tokens),
              SizedBox(height: tokens.spacing.card),
              _buildTargetGroup(
                tokens: tokens,
                label: t.anki_lapis_visual_target_card_content,
                fields: const <LapisVisualField>[
                  LapisVisualField.expression,
                  LapisVisualField.reading,
                  LapisVisualField.sentence,
                ],
              ),
              SizedBox(height: tokens.spacing.card),
              _buildTargetGroup(
                tokens: tokens,
                label: t.anki_lapis_visual_target_definition,
                fields: const <LapisVisualField>[
                  LapisVisualField.definitionBox,
                  LapisVisualField.definitionContent,
                  LapisVisualField.selectedDefinition,
                  LapisVisualField.primaryDefinition,
                  LapisVisualField.glossaries,
                ],
              ),
              FushiExpansionTile(
                tilePadding: EdgeInsets.zero,
                childrenPadding: EdgeInsets.only(bottom: tokens.spacing.gap),
                leading: const FushiIcon(FushiIcons.settings),
                title: Text(t.anki_lapis_visual_target_inside_definition),
                initiallyExpanded: _isDetailedDefinitionTarget(_selectedField),
                children: <Widget>[
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Wrap(
                      spacing: tokens.spacing.gap,
                      runSpacing: tokens.spacing.gap,
                      children: <Widget>[
                        for (final LapisVisualField field
                            in const <LapisVisualField>[
                              LapisVisualField.definitionInfo,
                              LapisVisualField.dictionaryEntry,
                              LapisVisualField.dictionaryName,
                              LapisVisualField.definitionExample,
                            ])
                          FushiSelectableChip(
                            label: _fieldLabel(field),
                            selected: field == _selectedField,
                            onSelected: (_) => _selectField(field),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ]),
            gap,
            _controlGroup(1, <Widget>[_buildLayoutSection(tokens)]),
            gap,
            _controlGroup(2, <Widget>[_buildBlocksSection(tokens)]),
            gap,
            _controlGroup(3, <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      _selectedTargetLabel,
                      style: tokens.type.listTitle,
                    ),
                  ),
                  FushiTextButton(
                    onPressed: rule.isDefault
                        ? null
                        : () => _updateSelectedRule(const LapisVisualRule()),
                    child: Text(t.anki_lapis_visual_reset_field),
                  ),
                ],
              ),
              if (_selectedFieldNote case final String note)
                Padding(
                  padding: EdgeInsets.only(bottom: tokens.spacing.gap),
                  // 统一提示块（MD3 中性填充 r12 / Apple tertiaryFill r10，单色
                  // 图标），与页内「正在编辑」横幅同一层级语言，不再是裸图标 + 灰字。
                  child: FushiInlineNotice(message: note),
                ),
              Text(
                t.anki_lapis_visual_font_size(percent: rule.fontScalePercent),
                style: tokens.type.listSubtitle,
              ),
              FushiSlider(
                value: rule.fontScalePercent.toDouble(),
                min: 70,
                max: 180,
                divisions: 22,
                label: '${rule.fontScalePercent}%',
                onChanged: (double value) => _updateSelectedRule(
                  rule.copyWith(fontScalePercent: value.round()),
                ),
              ),
              FushiSwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(t.anki_lapis_visual_bold),
                value: rule.bold,
                onChanged: (bool value) =>
                    _updateSelectedRule(rule.copyWith(bold: value)),
              ),
              SizedBox(height: tokens.spacing.gap),
              FushiDropdownMenu<int>(
                key: ValueKey<String>(
                  'line-height-${_selectedField.wireName}-'
                  '${rule.lineHeightPercent}',
                ),
                expandedInsets: EdgeInsets.zero,
                initialSelection: rule.lineHeightPercent ?? 0,
                label: Text(t.anki_lapis_visual_line_height),
                dropdownMenuEntries: <DropdownMenuEntry<int>>[
                  DropdownMenuEntry<int>(
                    value: 0,
                    label: t.anki_lapis_visual_default,
                  ),
                  const DropdownMenuEntry<int>(value: 120, label: '1.2'),
                  const DropdownMenuEntry<int>(value: 150, label: '1.5'),
                  const DropdownMenuEntry<int>(value: 175, label: '1.75'),
                  const DropdownMenuEntry<int>(value: 200, label: '2.0'),
                ],
                onSelected: (int? value) => _updateSelectedRule(
                  rule.copyWith(
                    lineHeightPercent: value == null || value == 0
                        ? null
                        : value,
                  ),
                ),
              ),
              SizedBox(height: tokens.spacing.gap),
              Text(
                t.anki_lapis_visual_alignment,
                style: tokens.type.listSubtitle,
              ),
              SizedBox(height: tokens.spacing.gap),
              FushiSegmentedButton<LapisVisualTextAlign?>(
                showSelectedIcon: false,
                segments: <ButtonSegment<LapisVisualTextAlign?>>[
                  ButtonSegment<LapisVisualTextAlign?>(
                    value: null,
                    label: Text(t.anki_lapis_visual_default),
                  ),
                  // 语义图标子集没有对齐字形：M3E 连接式按钮组直接用文字段。
                  ButtonSegment<LapisVisualTextAlign?>(
                    value: LapisVisualTextAlign.start,
                    label: Text(t.game_lookup_attached_align_left),
                  ),
                  ButtonSegment<LapisVisualTextAlign?>(
                    value: LapisVisualTextAlign.center,
                    label: Text(t.game_lookup_attached_align_center),
                  ),
                  ButtonSegment<LapisVisualTextAlign?>(
                    value: LapisVisualTextAlign.end,
                    label: Text(t.game_lookup_attached_align_right),
                  ),
                ],
                selected: <LapisVisualTextAlign?>{rule.alignment},
                onSelectionChanged: (Set<LapisVisualTextAlign?> value) =>
                    _updateSelectedRule(rule.copyWith(alignment: value.first)),
              ),
              SizedBox(height: tokens.spacing.card),
              FushiDropdownMenu<int>(
                key: ValueKey<String>(
                  'text-indent-${_selectedField.wireName}-'
                  '${rule.textIndentPercent}',
                ),
                expandedInsets: EdgeInsets.zero,
                initialSelection: rule.textIndentPercent ?? 0,
                label: Text(t.anki_lapis_visual_text_indent),
                dropdownMenuEntries: <DropdownMenuEntry<int>>[
                  DropdownMenuEntry<int>(
                    value: 0,
                    label: t.anki_lapis_visual_default,
                  ),
                  for (final int percent in _textIndentChoices)
                    DropdownMenuEntry<int>(
                      value: percent,
                      label: t.anki_lapis_visual_text_indent_chars(
                        count: _formatIndentChars(percent),
                      ),
                    ),
                ],
                onSelected: (int? value) => _updateSelectedRule(
                  rule.copyWith(
                    textIndentPercent: value == null || value == 0
                        ? null
                        : value,
                  ),
                ),
              ),
              SizedBox(height: tokens.spacing.card),
              _buildColorRow(
                tokens: tokens,
                label: t.anki_lapis_visual_color,
                selectedHex: rule.colorHex,
                presets: _colorChoices,
                onChanged: (String? colorHex) =>
                    _updateSelectedRule(rule.copyWith(colorHex: colorHex)),
              ),
              SizedBox(height: tokens.spacing.card),
              _buildColorRow(
                tokens: tokens,
                label: t.anki_lapis_visual_background_color,
                selectedHex: rule.backgroundColorHex,
                presets: _highlightChoices,
                onChanged: (String? colorHex) => _updateSelectedRule(
                  rule.copyWith(backgroundColorHex: colorHex),
                ),
              ),
              if (_selectedSupportsBoxLayout) ...<Widget>[
                SizedBox(height: tokens.spacing.card),
                FushiExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  childrenPadding: EdgeInsets.zero,
                  leading: const FushiIcon(FushiIcons.gridView),
                  title: Text(t.anki_lapis_visual_box_layout),
                  children: <Widget>[
                    _buildOptionalSlider(
                      title: t.anki_lapis_visual_border_width,
                      value: rule.borderWidthPx,
                      enabledValue: 1,
                      max: 8,
                      onChanged: (int? value) => _updateSelectedRule(
                        rule.copyWith(
                          borderWidthPx: value,
                          borderColorHex: value == null
                              ? null
                              : rule.borderColorHex,
                        ),
                      ),
                    ),
                    if (rule.borderWidthPx != null) ...<Widget>[
                      _buildColorRow(
                        tokens: tokens,
                        label: t.anki_lapis_visual_border_color,
                        selectedHex: rule.borderColorHex,
                        presets: _colorChoices,
                        onChanged: (String? colorHex) => _updateSelectedRule(
                          rule.copyWith(borderColorHex: colorHex),
                        ),
                      ),
                      SizedBox(height: tokens.spacing.gap),
                    ],
                    _buildOptionalSlider(
                      title: t.anki_lapis_visual_corner_radius,
                      value: rule.borderRadiusPx,
                      enabledValue: 8,
                      max: 32,
                      onChanged: (int? value) => _updateSelectedRule(
                        rule.copyWith(borderRadiusPx: value),
                      ),
                    ),
                    _buildOptionalSlider(
                      title: t.anki_lapis_visual_padding,
                      value: rule.paddingPx,
                      enabledValue: 12,
                      max: 32,
                      onChanged: (int? value) =>
                          _updateSelectedRule(rule.copyWith(paddingPx: value)),
                    ),
                    _buildOptionalSlider(
                      title: t.anki_lapis_visual_margin,
                      value: rule.marginBlockPx,
                      enabledValue: 8,
                      max: 32,
                      onChanged: (int? value) => _updateSelectedRule(
                        rule.copyWith(marginBlockPx: value),
                      ),
                    ),
                  ],
                ),
              ],
              _buildFieldMappingSection(tokens),
            ]),
            gap,
            if (widget.aiEnabled) ...<Widget>[
              FushiStaggeredEntrance(index: 4, child: _buildAiSection(tokens)),
              gap,
            ],
            _controlGroup(5, <Widget>[
              FushiExpansionTile(
                tilePadding: EdgeInsets.zero,
                childrenPadding: EdgeInsets.zero,
                leading: const FushiIcon(FushiIcons.keyboard),
                title: Text(t.anki_lapis_visual_advanced_css),
                subtitle: Text(t.anki_lapis_custom_css_hint),
                children: <Widget>[
                  FushiTextFieldControl(
                    controller: _advancedCssController,
                    minLines: 8,
                    maxLines: 16,
                    style: Theme.of(
                      context,
                    ).textTheme.bodyMedium?.copyWith(fontFamily: 'monospace'),
                    decoration: const InputDecoration(
                      hintText: '.front-vocab { color: #8ab4f8; }',
                    ),
                  ),
                ],
              ),
            ]),
          ],
        ),
      ),
    );
  }

  /// 左栏的一组控件：M3E 中性卡片 + 错峰进场（墨水屏 / 减弱动态效果下静止）。
  Widget _controlGroup(int index, List<Widget> children) =>
      FushiStaggeredEntrance(
        index: index,
        child: FushiCard(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      );

  /// 首行缩进档位（1 字 = 100）。半字给西文/数字开头的释义留余地。
  static const List<int> _textIndentChoices = <int>[50, 100, 200, 300, 400];

  static String _formatIndentChars(int percent) => percent % 100 == 0
      ? '${percent ~/ 100}'
      : (percent / 100).toStringAsFixed(1);

  String _fieldLabel(LapisVisualField field) => switch (field) {
    LapisVisualField.expression => t.anki_lapis_visual_field_expression,
    LapisVisualField.reading => t.anki_lapis_visual_field_reading,
    LapisVisualField.sentence => t.anki_lapis_visual_field_sentence,
    LapisVisualField.definitionInfo =>
      t.anki_lapis_visual_field_definition_info,
    LapisVisualField.definitionBox => t.anki_lapis_visual_field_definition_box,
    LapisVisualField.definitionContent =>
      t.anki_lapis_visual_field_definition_content,
    LapisVisualField.selectedDefinition =>
      t.anki_lapis_visual_field_selected_definition,
    LapisVisualField.primaryDefinition =>
      t.anki_lapis_visual_field_primary_definition,
    LapisVisualField.glossaries => t.anki_lapis_visual_field_glossaries,
    LapisVisualField.dictionaryEntry =>
      t.anki_lapis_visual_field_dictionary_entry,
    LapisVisualField.dictionaryName =>
      t.anki_lapis_visual_field_dictionary_name,
    LapisVisualField.definitionExample =>
      t.anki_lapis_visual_field_definition_example,
  };

  /// 字段在真卡上的可见性/结构限制。预览是理想卡，真卡不一定长这样——把差异
  /// 说清楚，别让用户以为改了没生效是 bug。
  String? _fieldNote(LapisVisualField field) => switch (field) {
    LapisVisualField.definitionInfo =>
      t.anki_lapis_visual_field_definition_info_note,
    LapisVisualField.dictionaryName =>
      t.anki_lapis_visual_field_dictionary_name_note,
    _ => null,
  };

  /// 当前编辑目标的面包屑。
  List<String> get _selectedTargetPath {
    final LapisCustomBlock? block = _selectedBlock;
    if (block == null) return _targetPath(_selectedField);
    return <String>[
      t.anki_lapis_visual_blocks,
      _blockAnchorLabel(block.anchor),
      _selectedTargetLabel,
    ];
  }

  List<String> _targetPath(LapisVisualField field) {
    if (const <LapisVisualField>{
      LapisVisualField.expression,
      LapisVisualField.reading,
      LapisVisualField.sentence,
    }.contains(field)) {
      return <String>[
        t.anki_lapis_visual_target_card_content,
        _fieldLabel(field),
      ];
    }
    if (_isDetailedDefinitionTarget(field)) {
      return <String>[
        t.anki_lapis_visual_target_definition,
        t.anki_lapis_visual_target_inside_definition,
        _fieldLabel(field),
      ];
    }
    return <String>[t.anki_lapis_visual_target_definition, _fieldLabel(field)];
  }

  bool _isDetailedDefinitionTarget(LapisVisualField field) =>
      const <LapisVisualField>{
        LapisVisualField.definitionInfo,
        LapisVisualField.dictionaryEntry,
        LapisVisualField.dictionaryName,
        LapisVisualField.definitionExample,
      }.contains(field);

  Widget _buildTargetGroup({
    required FushiDesignTokens tokens,
    required String label,
    required List<LapisVisualField> fields,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      Text(label, style: tokens.type.listSubtitle),
      SizedBox(height: tokens.spacing.gap),
      Wrap(
        spacing: tokens.spacing.gap,
        runSpacing: tokens.spacing.gap,
        children: <Widget>[
          for (final LapisVisualField field in fields)
            FushiSelectableChip(
              label: _fieldLabel(field),
              selected: field == _selectedField,
              onSelected: (_) => _selectField(field),
            ),
        ],
      ),
    ],
  );

  /// 当前编辑目标由哪些 Anki 字段填充。
  ///
  /// 「这块显示哪几个字段」（结构）与「某个字段里装什么内容」（来源）是**正交**
  /// 的两件事，不是会打架的两层：内置字段的结构由 Lapis 模板写死，所以只能问
  /// 模板；自定义区域的结构由用户自己挑，所以问区域。两种目标在这里收敛成同一个
  /// 答案，映射区因此不需要按目标类型分叉，也就没有「选中区域时把映射藏起来」
  /// 这种回避式特例。
  List<String> get _selectedTargetSources =>
      _selectedBlock?.fields ?? lapisVisualFieldSources(_selectedField);

  /// 「正在编辑 · <路径>」横幅。
  ///
  /// 选中态原本只体现在一排 chip 里某个的底色上，外加一行细灰字面包屑——在深色
  /// 主题下几乎看不出来（用户反馈「右排的不明显」）。用实底容器 + 主色把当前
  /// 目标单独拎出来，选中态就不再依赖用户去分辨哪个 chip 稍亮一点。
  Widget _buildCurrentTargetBanner(FushiDesignTokens tokens) {
    // 中性信息块 + 强调色图标 / 路径：醒目度靠强调色文字与粗体承担，
    // 不再整块 primaryContainer 彩底（与同页中性卡片、填充按钮抢视觉）。
    final Color accent = fushiAccentForeground(context);
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: tokens.spacing.gap,
        vertical: tokens.spacing.gap / 2,
      ),
      decoration: fushiNeutralBlockDecoration(context),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          FushiIcon(FushiIcons.edit, size: 16, color: accent),
          SizedBox(width: tokens.spacing.gap),
          Expanded(
            child: RichText(
              text: TextSpan(
                style: tokens.type.listSubtitle.copyWith(
                  color: fushiNeutralBlockForeground(context),
                ),
                children: <InlineSpan>[
                  TextSpan(text: '${t.anki_lapis_visual_editing_now}  '),
                  TextSpan(
                    text: _selectedTargetPath.join('  ›  '),
                    style: TextStyle(
                      color: accent,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 字段在真卡上的可见性说明——只对内置字段有意义，自定义区域没有这类限制。
  String? get _selectedFieldNote =>
      _selectedBlockId != null ? null : _fieldNote(_selectedField);

  /// 当前编辑目标的显示名：自定义区域优先。
  String get _selectedTargetLabel {
    final LapisCustomBlock? block = _selectedBlock;
    if (block == null) return _fieldLabel(_selectedField);
    return t.anki_lapis_visual_block_name(index: _blocks.indexOf(block) + 1);
  }

  String _blockAnchorLabel(LapisBlockAnchor anchor) => switch (anchor) {
    LapisBlockAnchor.top => t.anki_lapis_visual_block_anchor_top,
    LapisBlockAnchor.aboveSentence =>
      t.anki_lapis_visual_block_anchor_above_sentence,
    LapisBlockAnchor.aboveDefinition =>
      t.anki_lapis_visual_block_anchor_above_definition,
    LapisBlockAnchor.belowDefinition =>
      t.anki_lapis_visual_block_anchor_below_definition,
    LapisBlockAnchor.bottom => t.anki_lapis_visual_block_anchor_bottom,
  };

  /// 自定义区域：列表 + 新建 + （选中时）位置与字段编辑。
  ///
  /// 区域**只改显示**——它把卡型里已有的字段摆到另一个位置，不新增也不删除任何
  /// Anki 字段。所以新建/删除区域都不会让 Anki 要求 full sync，更不会删掉卡片
  /// 数据；这也是为什么这里没有「新建字段」入口。
  Widget _buildBlocksSection(FushiDesignTokens tokens) {
    final LapisCustomBlock? selected = _selectedBlock;
    return FushiExpansionTile(
      tilePadding: EdgeInsets.zero,
      childrenPadding: EdgeInsets.only(bottom: tokens.spacing.gap),
      leading: const FushiIcon(FushiIcons.widgets),
      title: Text(t.anki_lapis_visual_blocks),
      subtitle: Text(t.anki_lapis_visual_blocks_hint),
      initiallyExpanded: _blocks.isNotEmpty,
      children: <Widget>[
        for (final LapisCustomBlock block in _blocks)
          FushiListItem(
            padding: EdgeInsets.zero,
            selected: block.id == _selectedBlockId,
            leading: const FushiIcon(FushiIcons.gridView),
            title: Text(
              t.anki_lapis_visual_block_name(index: _blocks.indexOf(block) + 1),
            ),
            subtitle: Text(
              block.fields.isEmpty
                  ? t.anki_lapis_visual_block_no_fields
                  : '${_blockAnchorLabel(block.anchor)} · '
                        '${block.fields.join(' / ')}',
            ),
            trailing: FushiIconButtonControl(
              icon: const FushiIcon(FushiIcons.delete),
              tooltip: t.anki_lapis_visual_block_delete,
              onPressed: () => _removeBlock(block.id),
            ),
            onTap: () => _selectBlock(block.id),
          ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: FushiTextButton.icon(
            onPressed: _addBlock,
            icon: const FushiIcon(FushiIcons.add),
            label: Text(t.anki_lapis_visual_block_add),
          ),
        ),
        if (selected != null) ...<Widget>[
          SizedBox(height: tokens.spacing.gap),
          FushiDropdownMenu<String>(
            key: ValueKey<String>(
              'lapis-block-anchor-${selected.id}-${selected.anchor.wireName}',
            ),
            expandedInsets: EdgeInsets.zero,
            initialSelection: selected.anchor.wireName,
            label: Text(t.anki_lapis_visual_block_anchor),
            dropdownMenuEntries: <DropdownMenuEntry<String>>[
              for (final LapisBlockAnchor anchor in LapisBlockAnchor.values)
                DropdownMenuEntry<String>(
                  value: anchor.wireName,
                  label: _blockAnchorLabel(anchor),
                ),
            ],
            onSelected: (String? value) {
              final LapisBlockAnchor? anchor = value == null
                  ? null
                  : LapisBlockAnchor.fromWireName(value);
              if (anchor == null) return;
              _updateBlock(
                selected.id,
                (LapisCustomBlock b) => b.copyWith(anchor: anchor),
              );
            },
          ),
          SizedBox(height: tokens.spacing.card),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Text(
              t.anki_lapis_visual_block_fields,
              style: tokens.type.listSubtitle,
            ),
          ),
          SizedBox(height: tokens.spacing.gap),
          if (widget.noteTypeFields.isEmpty)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                t.anki_lapis_visual_block_needs_note_type,
                style: tokens.type.listSubtitle,
              ),
            )
          else
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Wrap(
                spacing: tokens.spacing.gap,
                runSpacing: tokens.spacing.gap,
                children: <Widget>[
                  // 候选只来自**当前卡型**：区域摆的是已有字段，列一个卡型里
                  // 不存在的名字只会生成一段永远为空的 handlebar。
                  for (final String field in widget.noteTypeFields)
                    FushiSelectableChip(
                      label: field,
                      selected: selected.fields.contains(field),
                      onSelected: (_) => _updateBlock(
                        selected.id,
                        (LapisCustomBlock b) => b.copyWith(
                          fields: b.fields.contains(field)
                              ? (b.fields
                                    .where((String f) => f != field)
                                    .toList())
                              : <String>[...b.fields, field],
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ],
    );
  }

  /// 卡片区块位置。三项都直接映射 vendored Lapis 自己的 user settings 变量
  /// （见 [LapisVisualLayout]）——空值 = 不覆写 = 保持出厂布局。
  Widget _buildLayoutSection(FushiDesignTokens tokens) => FushiExpansionTile(
    tilePadding: EdgeInsets.zero,
    // top 不能是 0：outline 输入框的浮动 label 竖直居中压在顶边框线上，约半个
    // 字高（实测 5.5px）画在自身 RenderBox **外面**，而 ExpansionTile 用
    // ClipRect + Align(heightFactor) 做展开动画，裁剪线正压在第一个子控件顶
    // 边——首个 `_buildLayoutPicker` 的「例句位置」会被削掉上半截（BUG-1677）。
    childrenPadding: EdgeInsets.only(
      top: tokens.spacing.gap,
      bottom: tokens.spacing.gap,
    ),
    leading: const FushiIcon(FushiIcons.dashboardCustomize),
    title: Text(t.anki_lapis_visual_layout),
    subtitle: Text(t.anki_lapis_visual_layout_hint),
    initiallyExpanded: !_layout.isDefault,
    children: <Widget>[
      _buildLayoutPicker(
        label: t.anki_lapis_visual_layout_sentence,
        selected: _layout.sentencePosition?.cssValue ?? '',
        options: <MapEntry<String, String>>[
          MapEntry<String, String>(
            LapisSentencePosition.above.cssValue,
            t.anki_lapis_visual_layout_sentence_above,
          ),
          MapEntry<String, String>(
            LapisSentencePosition.below.cssValue,
            t.anki_lapis_visual_layout_sentence_below,
          ),
        ],
        onSelected: (String value) => _updateLayout(
          _layout.copyWith(
            sentencePosition: LapisSentencePosition.fromCssValue(value),
          ),
        ),
      ),
      SizedBox(height: tokens.spacing.gap),
      _buildLayoutPicker(
        label: t.anki_lapis_visual_layout_picture,
        selected: _layout.picturePosition?.cssValue ?? '',
        options: <MapEntry<String, String>>[
          MapEntry<String, String>(
            LapisPicturePosition.right.cssValue,
            t.anki_lapis_visual_layout_picture_right,
          ),
          MapEntry<String, String>(
            LapisPicturePosition.left.cssValue,
            t.anki_lapis_visual_layout_picture_left,
          ),
          MapEntry<String, String>(
            LapisPicturePosition.alt.cssValue,
            t.anki_lapis_visual_layout_picture_alt,
          ),
        ],
        onSelected: (String value) => _updateLayout(
          _layout.copyWith(
            picturePosition: LapisPicturePosition.fromCssValue(value),
          ),
        ),
      ),
      SizedBox(height: tokens.spacing.gap),
      _buildLayoutPicker(
        label: t.anki_lapis_visual_layout_audio,
        selected: _layout.audioButtonsPosition?.cssValue ?? '',
        options: <MapEntry<String, String>>[
          MapEntry<String, String>(
            LapisAudioButtonsPosition.header.cssValue,
            t.anki_lapis_visual_layout_audio_header,
          ),
          MapEntry<String, String>(
            LapisAudioButtonsPosition.fixed.cssValue,
            t.anki_lapis_visual_layout_audio_fixed,
          ),
          MapEntry<String, String>(
            LapisAudioButtonsPosition.alt.cssValue,
            t.anki_lapis_visual_layout_audio_alt,
          ),
        ],
        onSelected: (String value) => _updateLayout(
          _layout.copyWith(
            audioButtonsPosition: LapisAudioButtonsPosition.fromCssValue(value),
          ),
        ),
      ),
    ],
  );

  /// 位置下拉。空串是「默认」的哨兵值——`DropdownMenu` 的 `initialSelection`
  /// 传 null 会显示成空输入框（看不出当前是默认还是没选），与「行高」同一处理。
  Widget _buildLayoutPicker({
    required String label,
    required String selected,
    required List<MapEntry<String, String>> options,
    required ValueChanged<String> onSelected,
  }) => FushiDropdownMenu<String>(
    key: ValueKey<String>('lapis-layout-$label-$selected'),
    expandedInsets: EdgeInsets.zero,
    initialSelection: selected,
    label: Text(label),
    dropdownMenuEntries: <DropdownMenuEntry<String>>[
      DropdownMenuEntry<String>(value: '', label: t.anki_lapis_visual_default),
      for (final MapEntry<String, String> option in options)
        DropdownMenuEntry<String>(value: option.key, label: option.value),
    ],
    onSelected: (String? value) => onSelected(value ?? ''),
  );

  /// 选中区域由哪些 Anki 字段填充。只列**当前卡型真有**的字段：用户选的不是
  /// Lapis 时这里自然空掉，不会把 Lapis 的字段名写到别的卡型头上。
  Widget _buildFieldMappingSection(FushiDesignTokens tokens) {
    if (widget.pickHandlebar == null || widget.noteTypeFields.isEmpty) {
      return const SizedBox.shrink();
    }
    final List<String> sources = _selectedTargetSources;
    final List<String> present = sources
        .where(widget.noteTypeFields.contains)
        .toList();
    // 有来源字段、但当前卡型一个都没有 = 用户选的不是 Lapis 系卡型。整块收起，
    // 而不是拿「这块没有字段」的说法糊过去——那是另一回事（下面那条分支）。
    if (sources.isNotEmpty && present.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SizedBox(height: tokens.spacing.card),
        Text(t.anki_field_mappings, style: tokens.type.sectionLabel),
        SizedBox(height: tokens.spacing.gap),
        Text(
          present.isNotEmpty
              ? t.anki_lapis_visual_mapping_hint
              // 「一个字段都没有」对两种目标是两回事：内置字段是模板自绘、
              // 天生没有字段；自定义区域是用户还没挑。用同一句话糊过去，
              // 用户会以为区域坏了。
              : _selectedBlockId != null
              ? t.anki_lapis_visual_block_no_fields
              : t.anki_lapis_visual_mapping_none,
          style: tokens.type.listSubtitle,
        ),
        for (final String ankiField in present)
          FushiListItem(
            padding: EdgeInsets.zero,
            title: Text(ankiField),
            subtitle: Text(
              _mappingFor(ankiField).isEmpty
                  ? t.anki_field_not_mapped
                  : _mappingFor(ankiField),
            ),
            trailing: const FushiIcon(FushiIcons.edit),
            onTap: () => unawaited(_editMapping(ankiField)),
          ),
      ],
    );
  }

  /// 一行色板：默认 + 预设 + 当前自定义色 + 取色器入口。
  Widget _buildColorRow({
    required FushiDesignTokens tokens,
    required String label,
    required String? selectedHex,
    required List<String> presets,
    required ValueChanged<String?> onChanged,
  }) {
    // 取色器选出来的色多半不在预设里。不单独补一颗的话，选完当前色就从盘上消失，
    // 用户看不出选中的是什么、也无从改回。
    final bool isCustom = selectedHex != null && !presets.contains(selectedHex);
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(label, style: tokens.type.listSubtitle),
          SizedBox(height: tokens.spacing.gap),
          Wrap(
            spacing: tokens.spacing.gap,
            runSpacing: tokens.spacing.gap,
            children: <Widget>[
              _LapisColorChoice(
                colorHex: null,
                selected: selectedHex == null,
                tooltip: t.anki_lapis_visual_default,
                onTap: () => onChanged(null),
              ),
              for (final String colorHex in presets)
                _LapisColorChoice(
                  colorHex: colorHex,
                  selected: selectedHex == colorHex,
                  tooltip: colorHex,
                  onTap: () => onChanged(colorHex),
                ),
              if (isCustom)
                _LapisColorChoice(
                  colorHex: selectedHex,
                  selected: true,
                  tooltip: selectedHex,
                  onTap: () =>
                      unawaited(_pickCustomColor(selectedHex, onChanged)),
                ),
              _LapisColorChoice(
                colorHex: selectedHex,
                selected: false,
                tooltip: t.anki_lapis_visual_color_custom,
                showPaletteIcon: true,
                onTap: () =>
                    unawaited(_pickCustomColor(selectedHex, onChanged)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 任意取色。卡片 CSS 只接受 `#RRGGBB`（[LapisVisualRule.fromJson] 的校验），
  /// 所以关掉 alpha 通道并强制不透明——半透明选出来也会在回读时被丢掉。
  Future<void> _pickCustomColor(
    String? initialHex,
    ValueChanged<String?> onChanged,
  ) async {
    final Color initial = initialHex == null
        ? Theme.of(context).colorScheme.primary
        : lapisColorFromHex(initialHex);
    Color picked = initial;
    final bool? confirmed = await showAppDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => FushiAlertDialog(
        title: Text(t.anki_lapis_visual_color_picker_title),
        content: FushiDialogColorPicker(
          pickerColor: initial,
          onColorChanged: (Color color) => picked = color,
          enableAlpha: false,
        ),
        actions: <Widget>[
          FushiTextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(t.dialog_cancel),
          ),
          FushiTextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(t.dialog_ok),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) onChanged(lapisHexFromColor(picked));
  }

  Widget _buildOptionalSlider({
    required String title,
    required int? value,
    required int enabledValue,
    required int max,
    required ValueChanged<int?> onChanged,
  }) => Column(
    children: <Widget>[
      FushiSwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(value == null ? title : '$title · ${value}px'),
        value: value != null,
        onChanged: (bool enabled) => onChanged(enabled ? enabledValue : null),
      ),
      if (value != null)
        FushiSlider(
          value: value.toDouble(),
          min: 0,
          max: max.toDouble(),
          divisions: max,
          label: '${value}px',
          onChanged: (double next) => onChanged(next.round()),
        ),
    ],
  );
}

class _LapisColorChoice extends StatelessWidget {
  const _LapisColorChoice({
    required this.colorHex,
    required this.selected,
    required this.tooltip,
    required this.onTap,
    this.showPaletteIcon = false,
  });

  final String? colorHex;
  final bool selected;
  final String tooltip;
  final VoidCallback onTap;

  /// 取色器入口：不代表某个具体色，只画调色板图标。
  final bool showPaletteIcon;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Color color = colorHex == null || showPaletteIcon
        ? tokens.surfaces.overlay
        : lapisColorFromHex(colorHex!);
    return FushiTooltip(
      message: tooltip,
      child: InkResponse(
        onTap: onTap,
        radius: 24,
        child: Semantics(
          button: true,
          selected: selected,
          label: tooltip,
          child: Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: color,
              border: Border.all(
                color: selected ? colors.primary : colors.outlineVariant,
                width: selected ? 3 : 1,
              ),
            ),
            child: switch ((showPaletteIcon, selected, colorHex)) {
              (true, _, _) => const FushiIcon(FushiIcons.appearance, size: 20),
              (_, true, _) => FushiIcon(
                FushiIcons.check,
                color: color.computeLuminance() > 0.55
                    ? colors.onSurface
                    : colors.surface,
              ),
              (_, _, null) => const FushiIcon(FushiIcons.block),
              _ => null,
            },
          ),
        ),
      ),
    );
  }
}

/// `#RRGGBB` → 不透明 [Color]。
Color lapisColorFromHex(String colorHex) =>
    Color(int.parse(colorHex.substring(1), radix: 16) | 0xFF000000);

/// [Color] → `#RRGGBB`（大写）。大写是硬要求：[LapisVisualRule.fromJson] 回读时
/// 统一大写，取色器若吐小写，同一个颜色在「选中判定」与「是否 dirty」上会被判成
/// 两个不同值。
String lapisHexFromColor(Color color) =>
    '#'
    '${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';
