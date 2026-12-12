/// 卡片模板编辑器：可视化 / 正面模板 / 背面模板 / 共享样式（CSS）四个标签页 + 实时预览。
///
/// - 「可视化」页（[SrsVisualTemplatePanel]）按块拼一面卡，改动编译进正面 / 背面源码（布局以注释
///   形式写在源码开头，见 srs_visual_template.dart）：源码仍是唯一真相，预览、未保存判断、保存都
///   走同一条路径；「让 AI 帮忙」的结果也只进源码草稿。
/// - 编辑时模板按**字段名**显示（`{{Front}}`），保存时换回 fieldId 引用（铁律 D：改字段名不动模板）。
/// - 预览用本笔记类型的第一条笔记（没有笔记就用字段名当示例内容），经与复习页同一个卡面视图
///   （[srsCardFaceBuilderProvider]）渲染；模板有语法错误 / 引用了不存在的字段时显示错误、不许保存。
/// - 有未保存的修改时离开要确认。
library;

import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_anki/fushi_anki_core.dart'
    show
        AnkiCardSpecialFields,
        AnkiRenderedCard,
        AnkiTemplateError,
        ankiResolveTypeAnswer,
        FushiCardSide,
        fushiCardCssIsDefault,
        renderAnkiCard,
        templateIdsToNames,
        templateNamesToIds;
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_builtin_template_restore.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_note_type_store.dart';
import 'package:fushi_engine/srs/srs_template_duplicates.dart';
import 'package:fushi_srs/fushi_srs.dart';

import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/ai/ai_failure_text.dart';
import 'package:fushi/src/ai/ai_saved_prompt_picker.dart';
import 'package:fushi/src/ai/ai_saved_prompts.dart';
import 'package:fushi/src/ai/ai_srs_template_assistant.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_registry.dart';
import 'package:fushi/src/pages/implementations/srs/srs_builtin_template_restore_action.dart';
import 'package:fushi/src/pages/implementations/srs/srs_fushi_block_layout_panel.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_face.dart';
import 'package:fushi/src/srs/srs_card_face_route.dart'
    show srsNativeUnsupportedNotice;
import 'package:fushi/src/pages/implementations/srs/srs_load_error.dart';
import 'package:fushi/src/pages/implementations/srs/srs_note_preview.dart'
    show
        SrsPreviewNativeFushiCard,
        SrsStablePreviewFace,
        srsNotePreviewNativeFushiCard;
import 'package:fushi/src/pages/implementations/srs/srs_ui.dart';
import 'package:fushi/src/pages/implementations/srs/srs_visual_template_panel.dart';
import 'package:fushi/src/srs/srs_field_catalog.dart';
import 'package:fushi/src/srs/srs_native_template.dart'
    show srsForcedNativeHtmlCard, srsTemplateIsNative, srsWithTemplateNative;
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/srs/srs_visual_template.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show shellRedesignActive;
import 'package:fushi/src/pages/shared/library_section_tabs.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_page_masthead.dart'
    show FushiMastheadRole, FushiMastheadScope;
import 'package:fushi/src/utils/components/library_section_tab.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_floating_page_chrome.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/srs/srs_action_error_text.dart';

/// 模板编辑器的标签页。
enum SrsTemplateEditorTab { visual, front, back, styling }

/// 预览渲染结果（纯函数，便于测试）：成功给出卡面，模板错误给出错误文本。
class SrsTemplatePreview {
  const SrsTemplatePreview({this.card, this.error});

  final AnkiRenderedCard? card;
  final String? error;
}

/// 预览里没有样例内容时字段的占位值 `(字段名)`。字段名来自用户或导入的 Anki 牌组，
/// 是不可信文本：占位值会作为字段**内容**进卡面 HTML，必须转义成纯文本，否则名字里的
/// `<`、`&` 等会被当成标签（名字形如 `<img onerror=…>` 时还会在预览里执行）。
/// 模板编辑器与字段说明页的预览共用这一处。
String srsFieldPlaceholderHtml(String name) =>
    '(${const HtmlEscape(HtmlEscapeMode.element).convert(name)})';

/// 用名字形式的模板渲染一张示例卡。
SrsTemplatePreview srsRenderTemplatePreview({
  required String front,
  required String back,
  required Map<String, String> fieldsByName,
  required bool isCloze,
  required int cardOrd,
  AnkiCardSpecialFields specials = const AnkiCardSpecialFields(),
}) {
  try {
    final AnkiRenderedCard card = renderAnkiCard(
      questionTemplate: front,
      answerTemplate: back,
      noteFields: fieldsByName,
      cardOrd: cardOrd,
      isCloze: isCloze,
      specials: specials,
    );
    // 与复习页同一处理（SrsDbStore.renderCard）：打字输入答案的标记换成输入框 / 比对占位。
    final ({String question, String answer}) faces = ankiResolveTypeAnswer(
      question: card.question,
      answer: card.answer,
      fields: fieldsByName,
      cardOrd: cardOrd,
    );
    return SrsTemplatePreview(
      card: AnkiRenderedCard(
        question: faces.question,
        answer: faces.answer,
        isEmpty: card.isEmpty,
      ),
    );
  } on AnkiTemplateError catch (e) {
    return SrsTemplatePreview(error: e.message);
  }
}

class SrsTemplateEditorPage extends ConsumerStatefulWidget {
  const SrsTemplateEditorPage({
    super.key,
    required this.noteTypeId,
    required this.templateId,
    this.initialTab = SrsTemplateEditorTab.visual,
  });

  final String noteTypeId;
  final String templateId;
  final SrsTemplateEditorTab initialTab;

  @override
  ConsumerState<SrsTemplateEditorPage> createState() =>
      _SrsTemplateEditorPageState();
}

class _SrsTemplateEditorPageState extends ConsumerState<SrsTemplateEditorPage>
    with StateResourceScope<SrsTemplateEditorPage> {
  final TextEditingController _front = TextEditingController();
  final TextEditingController _back = TextEditingController();
  final TextEditingController _css = TextEditingController();
  late SrsTemplateEditorTab _tab = widget.initialTab;
  bool _previewAnswer = false;
  bool _loading = true;
  bool _saving = false;

  /// 在途保存的结束信号（[_saving] 期间非空）：返回时等它写完再判有没有未保存的修改，而不是把正在写入的
  /// 修改当成「未保存」问放弃（大库一次保存要好几秒，放弃也撤不回已发出的写入）。
  Completer<void>? _saveDone;

  /// 一次返回正在等在途保存：再按返回不重复排队（否则写完后连 pop 两次）。
  bool _popPending = false;
  Object? _error;

  SrsCollection? _store;
  SrsNoteTypeView? _type;
  SrsTemplateDef? _template;
  SrsNoteView? _sample;

  /// 示例笔记的字段值（fieldId → 值），释义样式去重的引用行已展开（预览与复习页同一份内容）。
  Map<String, String> _sampleValues = const <String, String>{};

  /// 载入时的三段原文（判断有没有未保存的修改）。
  String _savedFront = '';
  String _savedBack = '';
  String _savedCss = '';

  Timer? _debounce;
  SrsTemplatePreview _preview = const SrsTemplatePreview();

  /// 卡面上正显示的那张（最近一次能渲染的结果）：打字途中模板出错 / 为空时卡面不拆，
  /// 只盖一层提示，见 [SrsStablePreviewFace]。
  AnkiRenderedCard? _shown;
  SrsPreviewNativeFushiCard? _shownNative;

  /// AI 顺带写的字段说明（fieldId → 说明），保存模板时一起写入；放弃修改即丢弃。
  Map<String, String> _pendingDescriptions = const <String, String>{};

  /// 上一次 AI 给的说明文字。
  String _aiExplanation = '';

  @override
  void initState() {
    super.initState();
    for (final TextEditingController c in <TextEditingController>[
      _front,
      _back,
      _css,
    ]) {
      listenTo(c, _onEdited);
    }
    unawaited(_load());
  }

  @override
  void dispose() {
    _debounce?.cancel();
    // 先摘监听再释放输入框控制器。
    releaseResources();
    _front.dispose();
    _back.dispose();
    _css.dispose();
    super.dispose();
  }

  Map<String, String> get _idToName => <String, String>{
    for (final SrsFieldDef f in _type?.fields ?? const <SrsFieldDef>[])
      f.id: f.name,
  };

  Map<String, String> get _nameToId => <String, String>{
    for (final SrsFieldDef f in _type?.fields ?? const <SrsFieldDef>[])
      f.name: f.id,
  };

  void _retryLoad() {
    setState(() {
      _loading = true;
      _error = null;
    });
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final SrsCollection store = await requireSrsCollection(ref);
      final SrsNoteTypeView? type = await store.noteType(widget.noteTypeId);
      final SrsTemplateDef? tpl = type?.templates
          .where((SrsTemplateDef x) => x.id == widget.templateId)
          .firstOrNull;
      if (type == null || tpl == null) {
        throw SrsUnavailableException.missing('template ${widget.templateId}');
      }
      // 只要一条样本：走索引取第一条 id，不把整个类型的笔记都列出来。
      final List<String> notes = await store.noteIdsOfType(type.id, limit: 1);
      final SrsNoteView? sample = notes.isEmpty
          ? null
          : await store.note(notes.first);
      final Map<String, String> sampleValues = sample == null
          ? const <String, String>{}
          : await store.expandFields(sample.fields, dropMissing: true);
      if (!mounted) return;
      _store = store;
      _type = type;
      _template = tpl;
      _sample = sample;
      _sampleValues = sampleValues;
      _savedFront = templateIdsToNames(tpl.front, _idToName);
      _savedBack = templateIdsToNames(tpl.back, _idToName);
      _savedCss = type.css;
      _front.text = _savedFront;
      _back.text = _savedBack;
      _css.text = _savedCss;
      _debounce?.cancel();
      setState(() => _loading = false);
      _refreshPreview();
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('SrsTemplateEditor.load', e, stack);
      if (mounted) {
        setState(() {
          _loading = false;
          _error = e;
        });
      }
    }
  }

  /// 正面（编辑框里的当前内容）与这个笔记类型的哪些别的模板完全相同：相同 = 同一道题，每条笔记出两张
  /// 一样的卡、各自排期。
  List<SrsTemplateDef> get _sameFront {
    final SrsNoteTypeView? type = _type;
    final SrsTemplateDef? tpl = _template;
    if (type == null || tpl == null) return const <SrsTemplateDef>[];
    return srsTemplatesWithSameFront(
      type,
      tpl.id,
      front: templateNamesToIds(_front.text, _nameToId),
    );
  }

  bool get _dirty =>
      _front.text != _savedFront ||
      _back.text != _savedBack ||
      _css.text != _savedCss ||
      _pendingDescriptions.isNotEmpty;

  SrsVisualCompileContext? get _visualCtx {
    final SrsNoteTypeView? type = _type;
    return type == null ? null : SrsVisualCompileContext.of(type);
  }

  /// 把一面的块编译进对应源码（触发预览刷新与未保存判断）。
  void _setVisualSide({
    required bool back,
    required List<SrsVisualBlock> blocks,
  }) {
    final SrsVisualCompileContext? ctx = _visualCtx;
    if (ctx == null) return;
    final String compiled = srsCompileVisualSide(blocks, ctx);
    // 重编正面保住模板级原生渲染标记（[srsWithTemplateNative]）。
    if (back) {
      _back.text = compiled;
    } else {
      _front.text = srsWithTemplateNative(
        compiled,
        srsTemplateIsNative(_front.text),
      );
    }
  }

  /// 模板级「原生渲染」开关：标记写进正面源码草稿（保存时随模板落库）。
  void _setNative(bool native) {
    _front.text = srsWithTemplateNative(_front.text, native);
  }

  /// 按字段自动生成两面布局；当前模板有内容时先确认（会替换源码，保存前仍可放弃）。
  Future<void> _generateVisual() async {
    final SrsNoteTypeView? type = _type;
    if (type == null) return;
    final bool hasContent =
        _front.text.trim().isNotEmpty || _back.text.trim().isNotEmpty;
    if (hasContent) {
      final bool ok = await showFushiConfirmDialog(
        context: context,
        title: t.srs_visual_generate_confirm_title,
        message: t.srs_visual_generate_confirm_body,
        confirmLabel: t.srs_visual_generate,
        cancelLabel: t.cancel,
        icon: FushiIcons.warning,
      );
      if (!ok || !mounted) return;
    }
    final ({List<SrsVisualBlock> front, List<SrsVisualBlock> back}) layout =
        srsSuggestVisualLayout(type);
    _setVisualSide(back: false, blocks: layout.front);
    _setVisualSide(back: true, blocks: layout.back);
  }

  /// 跑一次 AI：结果并进源码草稿；返回要显示的提示（null = 成功）。
  Future<String?> _runAi(String request) async {
    final SrsNoteTypeView? type = _type;
    final SrsVisualCompileContext? ctx = _visualCtx;
    if (type == null || ctx == null) return null;
    final AiProviderConfig? provider = ref
        .read(preferencesRepositoryProvider)
        .resolveAiFeatureProvider(AiFeature.srsTemplate);
    // 没有可用提供商就一个请求都不发（BUG-2694）。
    if (provider == null) return t.ai_assist_no_provider;
    final AiChatClient client = AiChatClient();
    try {
      final AiSrsTemplateSuggestion s = await requestAiSrsTemplate(
        client: client,
        provider: provider,
        request: request,
        noteType: type,
        sampleByFieldId: _sampleValues,
        currentFront: srsReadVisualSide(_front.text, ctx).blocks,
        currentBack: srsReadVisualSide(_back.text, ctx).blocks,
      );
      if (!mounted) return null;
      if (s.isEmpty) return t.ai_assist_empty;
      // 要替换的一面是代码写的（Anki 导入 / 手写）或在代码页手改过：与「按字段生成」一样
      // 先确认，免得顺手保存就把原模板丢了。
      bool replacesCode(TextEditingController c) {
        if (c.text.trim().isEmpty) return false;
        final SrsVisualSideState state = srsReadVisualSide(c.text, ctx);
        return !state.isVisual || state.edited;
      }

      if ((s.front != null && replacesCode(_front)) ||
          (s.back != null && replacesCode(_back))) {
        final bool ok = await showFushiConfirmDialog(
          context: context,
          title: t.srs_visual_generate_confirm_title,
          message: t.srs_visual_ai_replace_body,
          confirmLabel: t.srs_visual_replace,
          cancelLabel: t.cancel,
          icon: FushiIcons.warning,
        );
        if (!ok || !mounted) return null;
      }
      if (s.front != null) _setVisualSide(back: false, blocks: s.front!);
      if (s.back != null) _setVisualSide(back: true, blocks: s.back!);
      setState(() {
        _pendingDescriptions = <String, String>{
          ..._pendingDescriptions,
          ...s.fieldDescriptions,
        };
        _aiExplanation = <String>[
          if (s.explanation.isNotEmpty) s.explanation,
          if (s.fieldDescriptions.isNotEmpty)
            t.srs_visual_ai_descriptions_pending(
              count: s.fieldDescriptions.length,
            ),
        ].join('\n');
      });
      return null;
    } on AiChatFailure catch (failure) {
      return t.ai_assist_failed(reason: aiFailureText(failure.message));
    } finally {
      client.close();
    }
  }

  void _onEdited() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), () {
      if (mounted) _refreshPreview();
    });
    if (mounted) setState(() {});
  }

  Map<String, String> get _sampleFields {
    final SrsNoteTypeView? type = _type;
    if (type == null) return const <String, String>{};
    final SrsNoteView? sample = _sample;
    return <String, String>{
      for (final SrsFieldDef f in type.fields)
        f.name: sample == null
            ? srsFieldPlaceholderHtml(f.name)
            : _sampleValues[f.id] ?? '',
    };
  }

  void _refreshPreview() {
    final SrsNoteTypeView? type = _type;
    final SrsTemplateDef? tpl = _template;
    if (type == null || tpl == null) return;
    final int ord = type.templates.indexWhere(
      (SrsTemplateDef x) => x.id == tpl.id,
    );
    setState(() {
      _preview = srsRenderTemplatePreview(
        front: _front.text,
        back: _back.text,
        fieldsByName: _sampleFields,
        isCloze: type.isCloze,
        // 填空类型预览 c1；普通类型按模板位置。
        cardOrd: type.isCloze ? 0 : (ord < 0 ? 0 : ord),
        specials: AnkiCardSpecialFields(
          tags: _sample?.tags ?? const <String>[],
          noteTypeName: type.name,
          cardName: tpl.name,
        ),
      );
      final AnkiRenderedCard? card = _preview.card;
      if (card != null && !card.isEmpty) {
        _shown = card;
        // 样式与内置一致、正背面认得出区块布局的 Fushi 卡片与复习页一样走原生混合渲染
        // （不建整面 WebView，判据在 srsNotePreviewNativeFushiCard 里）；改到原生画不了就是
        // 复习时的模板渲染，预览跟着换。
        // 共享样式按载入时的类型比对，样式框改过就按模板渲染。
        final Map<String, String> nameToId = _nameToId;
        _shownNative = _css.text == type.css
            ? srsNotePreviewNativeFushiCard(
                type: type,
                template: tpl.copyWith(
                  front: templateNamesToIds(_front.text, nameToId),
                  back: templateNamesToIds(_back.text, nameToId),
                ),
                valuesById: <String, String>{
                  for (final SrsFieldDef f in type.fields)
                    f.id: _sampleFields[f.name] ?? '',
                },
                tags: _sample?.tags ?? const <String>[],
                languageCode: ref.read(appProvider).defaultContentLanguage,
              )
            : null;
      }
    });
  }

  Future<void> _save() async {
    final SrsCollection? store = _store;
    final SrsNoteTypeView? type = _type;
    final SrsTemplateDef? tpl = _template;
    if (store == null || type == null || tpl == null || _saving) return;
    _refreshPreview();
    if (_preview.error != null) {
      FushiToast.show(
        msg: t.srs_note_types_template_error(error: _preview.error!),
        severity: ToastSeverity.error,
      );
      return;
    }
    // 写入的是点保存这一刻的内容：保存在途时编辑框还能继续改，写完只把这份快照记成「已保存」，
    // 途中再改的仍算未保存。
    final String front = _front.text;
    final String back = _back.text;
    final String css = _css.text;
    final Map<String, String> descriptions = _pendingDescriptions;
    final bool templateChanged = front != _savedFront || back != _savedBack;
    // 存下去会是重复模板：先说清楚后果，默认不存。
    final SrsTemplateDef? twin = templateChanged
        ? _sameFront.firstOrNull
        : null;
    if (twin != null) {
      final bool ok = await showFushiConfirmDialog(
        context: context,
        title: t.srs_template_duplicate_save_title,
        message: t.srs_template_duplicate_save_body(name: twin.name),
        confirmLabel: t.srs_template_duplicate_save_anyway,
        cancelLabel: t.cancel,
        icon: FushiIcons.warning,
        destructive: true,
      );
      if (!ok || !mounted) return;
    }
    final Completer<void> done = Completer<void>();
    _saveDone = done;
    setState(() => _saving = true);
    bool saved = false;
    try {
      final Map<String, String> nameToId = _nameToId;
      // 模板 / CSS / 字段说明一次写入（一个事务、一次缓存刷新），见 saveTemplateEdits。
      await store.saveTemplateEdits(
        type.id,
        tpl.id,
        front: templateChanged ? templateNamesToIds(front, nameToId) : null,
        back: templateChanged ? templateNamesToIds(back, nameToId) : null,
        css: css != _savedCss ? css : null,
        fieldDescriptions: descriptions,
      );
      if (!mounted) return;
      setState(() {
        _savedFront = front;
        _savedBack = back;
        _savedCss = css;
        // 途中 AI 又给了新说明（整份替换）就留着，等下次保存。
        if (identical(_pendingDescriptions, descriptions)) {
          _pendingDescriptions = const <String, String>{};
        }
      });
      saved = true;
    } catch (e, stack) {
      ErrorLogService.instance.log('SrsTemplateEditor.save', e, stack);
      FushiToast.show(
        msg: srsActionFailedText(e),
        severity: ToastSeverity.error,
      );
    } finally {
      _saveDone = null;
      if (mounted) setState(() => _saving = false);
      done.complete();
    }
    // 预览刷新在 catch-all 之外：它读偏好（卡面外观），不让「偏好没装载」被当成保存失败吞掉。
    if (!saved || !mounted) return;
    _refreshPreview();
    FushiToast.show(
      msg: t.srs_note_types_saved,
      severity: ToastSeverity.success,
    );
  }

  /// 返回被 [PopScope] 拦下时：保存在途就先等它写完；之后没有未保存的修改直接退出，有（保存失败 / 途中又改）
  /// 才问放弃。
  Future<void> _onPopBlocked() async {
    if (_popPending) return;
    _popPending = true;
    try {
      final NavigatorState navigator = Navigator.of(context);
      final Completer<void>? saving = _saveDone;
      if (saving != null) await saving.future;
      if (!mounted) return;
      // 放弃修改：Navigator.pop 不经 PopScope 拦截，直接退出。
      if (await _confirmDiscard() && mounted) navigator.pop();
    } finally {
      _popPending = false;
    }
  }

  /// 当前源码标签页的输入框；可视化页没有（返回 null）。
  TextEditingController? get _current => switch (_tab) {
    SrsTemplateEditorTab.visual => null,
    SrsTemplateEditorTab.front => _front,
    SrsTemplateEditorTab.back => _back,
    SrsTemplateEditorTab.styling => _css,
  };

  bool get _canInsertField =>
      _tab == SrsTemplateEditorTab.front || _tab == SrsTemplateEditorTab.back;

  /// 在光标处插入 `{{字段名}}`（背面多一个 FrontSide）。
  Future<void> _insertField() async {
    final SrsNoteTypeView? type = _type;
    if (type == null || !_canInsertField) return;
    final String? name = await showFushiChoiceDialog<String>(
      context: context,
      title: t.srs_note_types_insert_field,
      icon: FushiIcons.textFields,
      options: <FushiChoiceOption<String>>[
        if (_tab == SrsTemplateEditorTab.back)
          const FushiChoiceOption<String>(
            value: 'FrontSide',
            label: 'FrontSide',
          ),
        for (final SrsFieldDef f in type.fields)
          FushiChoiceOption<String>(
            value: type.isCloze && f.id == type.fields.first.id
                ? 'cloze:${f.name}'
                : f.name,
            label: f.name,
            subtitle: <String>[
              if (srsFieldDisplayName(f) != f.name) srsFieldDisplayName(f),
              if (srsFieldDisplayDescription(f).isNotEmpty)
                srsFieldDisplayDescription(f),
            ].join(' · '),
          ),
      ],
    );
    final TextEditingController? c = _current;
    if (name == null || c == null) return;
    final TextSelection sel = c.selection;
    final String insert = '{{$name}}';
    final int start = sel.isValid ? sel.start : c.text.length;
    final int end = sel.isValid ? sel.end : c.text.length;
    c.value = TextEditingValue(
      text: c.text.replaceRange(start, end, insert),
      selection: TextSelection.collapsed(offset: start + insert.length),
    );
  }

  Future<bool> _confirmDiscard() async {
    if (!_dirty) return true;
    return showFushiConfirmDialog(
      context: context,
      title: t.srs_note_types_discard_title,
      message: t.srs_note_types_discard_body,
      confirmLabel: t.srs_note_types_discard,
      cancelLabel: t.cancel,
      icon: FushiIcons.warning,
      destructive: true,
    );
  }

  /// 「恢复内置模板」：只在内置笔记类型的模板 / 样式偏离内置版本时出现（确认后写回，可撤销；
  /// 恢复后编辑框重读，未保存的改动随之放弃）。
  FushiToolbarItem? get _restoreItem {
    final SrsCollection? store = _store;
    final SrsNoteTypeView? type = _type;
    if (store == null || type == null || _saving) return null;
    if (!store.builtinTemplatesModified(type)) return null;
    return FushiToolbarItem(
      key: const ValueKey<String>('srs_template_restore_builtin'),
      icon: FushiIcons.refresh,
      label: t.srs_note_types_builtin_restore,
      onPressed: () => srsRunLogged(
        'SrsTemplateEditor.restoreBuiltin',
        () => confirmAndRestoreBuiltinTemplates(
          context,
          store: store,
          noteTypeId: type.id,
          onChanged: () {
            if (mounted) unawaited(_load());
          },
        ),
      ),
    );
  }

  FushiToolbarItem get _saveItem => FushiToolbarItem(
    key: const ValueKey<String>('srs_template_save'),
    icon: FushiIcons.save,
    label: t.srs_note_save,
    onPressed: _saving || !_dirty || _type == null
        ? null
        : () => unawaited(_save()),
  );

  /// 顶栏「AI 帮忙」：任何标签页都能用（不必先切到可视化页）。问一句要求 → 跑 AI → 切到
  /// 可视化页看结果（结果仍只进草稿）。AI 模块关着时没有这个按钮。
  FushiToolbarItem? get _aiItem {
    if (_type == null ||
        !isAiModuleEnabled(ref.watch(appProvider).moduleVisibility)) {
      return null;
    }
    return FushiToolbarItem(
      key: const ValueKey<String>('srs_template_ai'),
      icon: FushiIcons.aiAssistant,
      label: t.ai_assist_section,
      onPressed: () => srsRunLogged('SrsTemplateEditor.ai', _askAi),
    );
  }

  Future<void> _askAi() async {
    final String? request = await showFushiTextInputDialog(
      context: context,
      title: t.ai_assist_section,
      hintText: t.srs_visual_ai_hint,
      confirmLabel: t.srs_visual_ai_run,
      cancelLabel: t.cancel,
      icon: FushiIcons.aiAssistant,
      maxLines: 4,
      fieldAccessoryBuilder: (TextEditingController controller) =>
          AiSavedPromptButton(
            scene: AiPromptScene.srsTemplate,
            controller: controller,
            showLabel: true,
            storeOf: () =>
                ProviderScope.containerOf(context).read(appProvider).prefsRepo,
          ),
    );
    if (request == null || request.trim().isEmpty || !mounted) return;
    final String? message = await _runAi(request.trim());
    if (!mounted) return;
    if (message != null) {
      FushiToast.show(msg: message, severity: ToastSeverity.error);
      return;
    }
    setState(() => _tab = SrsTemplateEditorTab.visual);
  }

  FushiToolbarItem get _insertItem => FushiToolbarItem(
    key: const ValueKey<String>('srs_template_insert_field'),
    icon: FushiIcons.textFields,
    label: t.srs_note_types_insert_field,
    onPressed: _type == null || !_canInsertField
        ? null
        : () => srsRunLogged('SrsTemplateEditor.insert', _insertField),
  );

  @override
  Widget build(BuildContext context) {
    final bool masthead = shellRedesignActive(context);
    final String title = _template?.name ?? t.srs_note_types_template_edit;
    return PopScope<Object?>(
      canPop: !_dirty && !_saving,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (!didPop) unawaited(_onPopBlocked());
      },
      child: FushiPageScaffold(
        title: title,
        masthead: true,
        header: _buildTopBar(context, title),
        actions: masthead
            ? <Widget>[
                for (final FushiToolbarItem item in <FushiToolbarItem>[
                  ?_aiItem,
                  ?_restoreItem,
                  _insertItem,
                  _saveItem,
                ])
                  FushiIconButton(
                    key: item.key,
                    icon: item.icon,
                    tooltip: item.label,
                    enabled: item.onPressed != null,
                    onTap: item.onPressed,
                  ),
              ]
            : const <Widget>[],
        body: Builder(builder: _buildBody),
      ),
    );
  }

  Widget _buildTopBar(BuildContext context, String title) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final NavigatorState? navigator = Navigator.maybeOf(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        tokens.spacing.page,
        tokens.spacing.gap,
        tokens.spacing.page,
        tokens.spacing.gap,
      ),
      child: FushiFloatingTopBar(
        title: title,
        leading: <FushiToolbarItem>[
          if (navigator != null && navigator.canPop())
            FushiToolbarItem(
              icon: FushiIcons.back,
              label: MaterialLocalizations.of(context).backButtonTooltip,
              onPressed: () => unawaited(navigator.maybePop()),
            ),
        ],
        actions: <List<FushiToolbarItem>>[
          <FushiToolbarItem>[?_aiItem, ?_restoreItem, _insertItem, _saveItem],
        ],
      ),
    );
  }

  String _tabLabel(SrsTemplateEditorTab tab) => switch (tab) {
    SrsTemplateEditorTab.visual => t.srs_visual_tab,
    SrsTemplateEditorTab.front => t.srs_note_types_front,
    SrsTemplateEditorTab.back => t.srs_note_types_back,
    SrsTemplateEditorTab.styling => t.srs_note_types_styling,
  };

  Widget _buildBody(BuildContext context) {
    if (_loading) {
      return const SafeArea(bottom: false, child: FushiLoadingView());
    }
    final SrsNoteTypeView? type = _type;
    if (_error != null || type == null) {
      return SrsLoadErrorView(
        error: _error,
        retryKey: const ValueKey<String>('srs-template-editor-load-retry'),
        onRetry: _retryLoad,
      );
    }
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final String? error = _preview.error;
    // 重设计外壳（页头大字）：与库页二级页签同一组件——[LibrarySectionTabs] 在
    // secondary 页头作用域里画成连体按钮组（焦点 / 方向键 / Semantics 同库页）。
    // 仍留在正文原位（窄窗列表顶 / 宽窗左栏），只随左栏编辑区切换。墨水屏照旧。
    final Widget tabs = shellRedesignActive(context)
        ? FushiMastheadScope(
            role: FushiMastheadRole.secondary,
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: LibrarySectionTabs<SrsTemplateEditorTab>(
                key: const ValueKey<String>('srs-template-tabs'),
                tabs: <LibrarySectionTab<SrsTemplateEditorTab>>[
                  for (final SrsTemplateEditorTab tab
                      in SrsTemplateEditorTab.values)
                    LibrarySectionTab<SrsTemplateEditorTab>(
                      value: tab,
                      label: _tabLabel(tab),
                    ),
                ],
                selected: _tab,
                onChanged: (SrsTemplateEditorTab tab) =>
                    setState(() => _tab = tab),
                focusIdPrefix: 'srs-template-tab',
              ),
            ),
          )
        : FushiSegmentedButton<SrsTemplateEditorTab>(
            key: const ValueKey<String>('srs-template-tabs'),
            showSelectedIcon: false,
            segments: <ButtonSegment<SrsTemplateEditorTab>>[
              ButtonSegment<SrsTemplateEditorTab>(
                value: SrsTemplateEditorTab.visual,
                label: Text(t.srs_visual_tab),
              ),
              ButtonSegment<SrsTemplateEditorTab>(
                value: SrsTemplateEditorTab.front,
                label: Text(t.srs_note_types_front),
              ),
              ButtonSegment<SrsTemplateEditorTab>(
                value: SrsTemplateEditorTab.back,
                label: Text(t.srs_note_types_back),
              ),
              ButtonSegment<SrsTemplateEditorTab>(
                value: SrsTemplateEditorTab.styling,
                label: Text(t.srs_note_types_styling),
              ),
            ],
            selected: <SrsTemplateEditorTab>{_tab},
            onSelectionChanged: (Set<SrsTemplateEditorTab> s) =>
                setState(() => _tab = s.first),
          );
    Widget editor({required bool wide}) => AnimatedSwitcher(
      duration: fushiMotionDuration(context, FushiMotion.short),
      switchInCurve: FushiMotion.enter,
      switchOutCurve: FushiMotion.exit,
      child: _tab == SrsTemplateEditorTab.visual
          ? _buildVisual(context, type)
          : FushiTextField(
              key: ValueKey<String>('srs-template-${_tab.name}'),
              controller: _current,
              minLines: 8,
              // 宽窗左栏整栏都给源码，多放几行再滚。
              maxLines: wide ? 28 : 16,
              keyboardType: TextInputType.multiline,
              style: context.fushiType.bodyMedium.copyWith(
                fontFamily: 'monospace',
                fontFamilyFallback: const <String>['Consolas', 'Menlo'],
              ),
              helperText: _tab == SrsTemplateEditorTab.styling
                  ? t.srs_note_types_styling_hint
                  : null,
              errorText: _tab == SrsTemplateEditorTab.styling || error == null
                  ? null
                  : t.srs_note_types_template_error(error: error),
            ),
    );
    final SrsTemplateDef? twin = _sameFront.firstOrNull;
    final Widget? duplicate = twin == null
        ? null
        : Padding(
            padding: EdgeInsets.only(bottom: tokens.spacing.gap * 1.5),
            child: FushiCard(
              key: const ValueKey<String>('srs-template-duplicate-warning'),
              tone: FushiCardTone.error,
              child: Row(
                spacing: tokens.spacing.gap,
                children: <Widget>[
                  const FushiIcon(FushiIcons.warning),
                  Expanded(
                    child: Text(
                      t.srs_template_duplicate_warning(name: twin.name),
                      style: context.fushiType.bodyMedium,
                    ),
                  ),
                ],
              ),
            ),
          );
    final Widget? nativeToggle = _buildNativeToggle(context, type);
    final double top = tokens.spacing.gap + MediaQuery.paddingOf(context).top;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        if (!srsUsesTwoPane(constraints)) {
          return ListView(
            padding: withBottomSafeInset(
              context,
              EdgeInsets.fromLTRB(
                tokens.spacing.page,
                top,
                tokens.spacing.page,
                tokens.spacing.section,
              ),
            ),
            children: <Widget>[
              ?duplicate,
              tabs,
              SizedBox(height: tokens.spacing.gap * 1.5),
              ?nativeToggle,
              editor(wide: false),
              SizedBox(height: tokens.spacing.section),
              _buildPreview(context, type),
            ],
          );
        }
        // 宽窗（手机横屏 / 桌面）：左栏源码、右栏预览并排，改一行就能在旁边看到
        // 结果，不必上下来回滚；预览卡片撑满右栏高度。
        final double half = tokens.spacing.gap * 0.75;
        final EdgeInsets bottom = withBottomSafeInset(
          context,
          EdgeInsets.only(bottom: tokens.spacing.page),
        );
        return FushiEntranceScope(
          child: FushiPinnedPageChromeScope(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Expanded(
                  child: FocusTraversalGroup(
                    child: ListView(
                      key: SrsAdaptiveSections.primaryPaneKey,
                      padding: EdgeInsets.fromLTRB(
                        tokens.spacing.page,
                        top,
                        half,
                        bottom.bottom,
                      ),
                      children: <Widget>[
                        ?duplicate,
                        FushiStaggeredEntrance(index: 0, child: tabs),
                        SizedBox(height: tokens.spacing.gap * 1.5),
                        if (nativeToggle != null)
                          FushiStaggeredEntrance(index: 1, child: nativeToggle),
                        FushiStaggeredEntrance(
                          index: 2,
                          child: editor(wide: true),
                        ),
                      ],
                    ),
                  ),
                ),
                Expanded(
                  child: FocusTraversalGroup(
                    child: Padding(
                      key: SrsAdaptiveSections.secondaryPaneKey,
                      padding: EdgeInsets.fromLTRB(
                        half,
                        top,
                        tokens.spacing.page,
                        bottom.bottom,
                      ),
                      child: FushiStaggeredEntrance(
                        index: 3,
                        child: _buildPreview(context, type, fill: true),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// 模板级「原生渲染」开关（srs_native_template.dart）：打开后这个模板一律走原生卡面，原生
  /// 画不了的部分在卡面上就地提示；开着时按预览的示例笔记当场判一次，列出会被提示的写法。
  /// 内置 Fushi 卡片有自己的原生卡面（区块布局），不出这个开关。
  Widget? _buildNativeToggle(BuildContext context, SrsNoteTypeView type) {
    if (type.builtinKey == kSrsBuiltinFushiCardKey) return null;
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool native = srsTemplateIsNative(_front.text);
    final AnkiRenderedCard? shown = _shown;
    final String language = ref.read(appProvider).defaultContentLanguage;
    final List<String>? reasons = !native || shown == null
        ? null
        : srsForcedNativeHtmlCard(
            question: shown.question,
            answer: shown.answer,
            css: _css.text,
            languageCode: language.isEmpty ? null : language,
            notice: srsNativeUnsupportedNotice,
          ).reasons;
    return Padding(
      padding: EdgeInsets.only(bottom: tokens.spacing.gap * 1.5),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: tokens.spacing.gap,
        children: <Widget>[
          FushiSwitchListTile(
            key: const ValueKey<String>('srs-template-native'),
            title: Text(t.srs_template_native_title),
            subtitle: Text(t.srs_template_native_subtitle),
            value: native,
            onChanged: _setNative,
          ),
          FushiAnimatedSize(
            duration: fushiMotionDuration(context, FushiMotion.short),
            curve: FushiMotion.enter,
            alignment: Alignment.topCenter,
            child: reasons == null
                ? const SizedBox(width: double.infinity)
                : FushiInlineNotice(
                    key: const ValueKey<String>('srs-template-native-check'),
                    severity: reasons.isEmpty
                        ? FushiNoticeSeverity.success
                        : FushiNoticeSeverity.warning,
                    message: reasons.isEmpty
                        ? t.srs_template_native_all_ok
                        : t.srs_template_native_issues(
                            reasons: reasons.join('; '),
                          ),
                  ),
          ),
        ],
      ),
    );
  }

  /// 「可视化」页：编辑哪一面与预览显示哪一面是同一个开关。
  Widget _buildVisual(BuildContext context, SrsNoteTypeView type) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final SrsVisualCompileContext ctx = SrsVisualCompileContext.of(type);
    final bool back = _previewAnswer;
    final SrsVisualSideState side = srsReadVisualSide(
      back ? _back.text : _front.text,
      ctx,
    );
    final bool aiEnabled = isAiModuleEnabled(
      ref.watch(appProvider).moduleVisibility,
    );
    return Column(
      key: const ValueKey<String>('srs-template-visual'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacing.gap,
      children: <Widget>[
        FushiSegmentedButton<bool>(
          key: const ValueKey<String>('srs-visual-side'),
          showSelectedIcon: false,
          segments: <ButtonSegment<bool>>[
            ButtonSegment<bool>(
              value: false,
              label: Text(t.srs_note_types_side_front),
            ),
            ButtonSegment<bool>(
              value: true,
              label: Text(t.srs_note_types_side_back),
            ),
          ],
          selected: <bool>{back},
          onSelectionChanged: (Set<bool> s) =>
              setState(() => _previewAnswer = s.first),
        ),
        // 内置 Fushi 卡片的正面 / 背面：区块布局（排序、增删、内置区块选项、字段区块、HTML
        // 区块），写回这一面的模板，复习时仍走原生 Fushi 卡面；通用可视化块会把这一面重写成
        // 别的模板，原生卡面就画不了了。
        if (type.builtinKey == kSrsBuiltinFushiCardKey)
          SrsFushiBlockLayoutPanel(
            side: back ? FushiCardSide.back : FushiCardSide.front,
            template: back ? _back.text : _front.text,
            cssDefault: fushiCardCssIsDefault(_css.text),
            fieldNames: <String>[
              for (final SrsFieldDef f in type.fields) f.name,
            ],
            onChanged: (String v) => (back ? _back : _front).text = v,
          )
        else
          SrsVisualTemplatePanel(
            // 换面时面板重建：展开中的块、AI 输入框按面各自独立。
            key: ValueKey<String>('srs-visual-panel-$back'),
            type: type,
            back: back,
            blocks: side.blocks,
            edited: side.edited,
            onChanged: (List<SrsVisualBlock> blocks) =>
                _setVisualSide(back: back, blocks: blocks),
            onGenerate: () =>
                srsRunLogged('SrsTemplateEditor.generate', _generateVisual),
            onAi: aiEnabled ? _runAi : null,
            aiExplanation: _aiExplanation,
          ),
      ],
    );
  }

  /// [fill]：宽窗右栏里预览卡片撑满剩余高度（否则固定 280 高）。
  Widget _buildPreview(
    BuildContext context,
    SrsNoteTypeView type, {
    bool fill = false,
  }) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final AnkiRenderedCard? card = _preview.card;
    final AnkiRenderedCard? shown = _shown;
    final String language = ref.read(appProvider).defaultContentLanguage;
    final SrsNoteView? sample = _sample;
    final String sampleLabel = sample == null
        ? t.srs_note_types_preview_placeholder
        : t.srs_note_types_preview_sample(
            note: type.fields.isEmpty
                ? sample.id
                : sample
                      .field(type.fields.first.id)
                      .replaceAll(RegExp(r'<[^>]+>'), '')
                      .trim(),
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacing.gap,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                t.srs_note_types_preview,
                style: context.fushiType.titleSmall,
              ),
            ),
            FushiSegmentedButton<bool>(
              key: const ValueKey<String>('srs-template-preview-side'),
              showSelectedIcon: false,
              segments: <ButtonSegment<bool>>[
                ButtonSegment<bool>(
                  value: false,
                  label: Text(t.srs_note_types_side_front),
                ),
                ButtonSegment<bool>(
                  value: true,
                  label: Text(t.srs_note_types_side_back),
                ),
              ],
              selected: <bool>{_previewAnswer},
              onSelectionChanged: (Set<bool> s) =>
                  setState(() => _previewAnswer = s.first),
            ),
          ],
        ),
        Text(sampleLabel, style: context.fushiType.bodySmall),
        _sized(
          fill: fill,
          child: FushiCard(
            key: const ValueKey<String>('srs-template-preview'),
            padding: EdgeInsets.zero,
            pressScale: false,
            child: SrsStablePreviewFace(
              face: shown == null
                  ? null
                  : SrsCardFace(
                      cardId: 'preview-${widget.templateId}',
                      showingAnswer: _previewAnswer,
                      bodyHtml: _previewAnswer ? shown.answer : shown.question,
                      css: _css.text,
                      mediaAliases:
                          _type?.mediaAliases ?? SrsMediaAliases.empty,
                      languageCode: language.isEmpty ? null : language,
                      fushiCard: _type?.builtinKey == kSrsBuiltinFushiCardKey,
                      onBridgeKey: (_) {},
                    ),
              native: _shownNative,
              sides: shown == null
                  ? null
                  : (question: shown.question, answer: shown.answer),
              overlay: card == null
                  ? Center(
                      child: FushiPlaceholderMessage(
                        icon: FushiIcons.warning,
                        tone: FushiPlaceholderTone.error,
                        message: t.srs_note_types_template_error(
                          error: _preview.error ?? '',
                        ),
                      ),
                    )
                  : card.isEmpty
                  ? Center(
                      child: FushiPlaceholderMessage(
                        icon: FushiIcons.info,
                        message: t.srs_note_types_preview_empty,
                      ),
                    )
                  : null,
            ),
          ),
        ),
      ],
    );
  }

  Widget _sized({required bool fill, required Widget child}) =>
      fill ? Expanded(child: child) : SizedBox(height: 280, child: child);
}
