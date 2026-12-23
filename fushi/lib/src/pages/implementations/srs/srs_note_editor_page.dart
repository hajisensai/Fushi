/// 复习笔记编辑页（新建 / 编辑）。
///
/// - 新建：选笔记类型（默认 Lapis）与牌组，逐字段填写；添加后清空字段继续添加。
/// - 编辑：类型行进入「更改笔记类型」（[showSrsChangeNoteTypeFlow]）。字段有同步冲突（两台设备同时改了同一字段）时，在该字段下列出各候选值，
///   点选即写入一条新修改记录，冲突随之消失。笔记处于「删除与并发修改」待裁决时
///   顶部给出「恢复 / 确认删除」。
/// - 字段按内容类型可视化编辑（富文本 / 结构化预览 / 振假名 / 图片 / 音频 / 开关，见
///   srs_field_editors.dart），每个字段可切 HTML 源码（Ctrl+Shift+X）。
/// - Lapis 字段多：常用的 Expression / ExpressionReading / MainDefinition / Sentence
///   放前面，其余折进「更多字段」。Fushi 卡片按卡面区块（[FushiCardBlock]）分组，
///   常用字段在前，其余进「更多字段」（同样按区块分组）。
/// - 每组字段各成一张卡，组名在卡外；字段内容共用 [FushiFieldWell] 底框（拍板 Z58zEM6kX_）。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_anki/fushi_anki_core.dart'
    show
        FushiCardBlock,
        FushiCardFields,
        kFushiCardBackBlocks,
        kFushiCardSwitchFields;
import 'package:fushi_core/fushi_core.dart' show SrsCardCacheRow;
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_canonical_ids.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_mining_target.dart';
import 'package:fushi_engine/srs/srs_note_conflict_resolve.dart'
    show srsResolveNoteDeleteConflicts;
import 'package:fushi_srs/fushi_srs.dart';

import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/srs/srs_edit_history_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_field_ai_action.dart';
import 'package:fushi/src/pages/implementations/srs/srs_field_editors.dart';
import 'package:fushi/src/pages/implementations/srs/srs_field_label.dart';
import 'package:fushi/src/utils/components/fushi_field_well.dart';
import 'package:fushi/src/pages/implementations/srs/srs_fushi_block_layout_panel.dart'
    show srsFushiBlockLabel;
import 'package:fushi/src/pages/implementations/srs/srs_note_preview.dart';
import 'package:fushi/src/pages/implementations/srs/srs_ui.dart';
import 'package:fushi/src/srs/srs_change_note_type.dart';
import 'package:fushi_engine/srs/srs_miner.dart';
import 'package:fushi/src/srs/srs_field_speech.dart' show srsSpeechSourcesOf;
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show shellRedesignActive;
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/pages/implementations/srs/srs_load_error.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_chips.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/srs/srs_navigation.dart';
import 'package:fushi/src/srs/srs_action_error_text.dart';

class SrsNoteEditorPage extends ConsumerStatefulWidget {
  const SrsNoteEditorPage({
    super.key,
    this.noteId,
    this.initialDeckId,
    this.onSaved,
  });

  /// 非 null = 编辑已有笔记；null = 新建。
  final String? noteId;

  /// 新建时的初始牌组（null = 默认牌组）。
  final String? initialDeckId;

  /// 编辑已有笔记、保存成功后交回这次保存的撤销凭据（复习页压进撤销栈；没改动时凭据为空）。
  final void Function(SrsEditUndo undo)? onSaved;

  @override
  ConsumerState<SrsNoteEditorPage> createState() => _SrsNoteEditorPageState();
}

class _SrsNoteEditorPageState extends ConsumerState<SrsNoteEditorPage> {
  SrsCollection? _store;
  bool _loading = true;
  bool _saving = false;
  Object? _error;

  List<SrsNoteTypeView> _types = const <SrsNoteTypeView>[];
  List<SrsDeckChoice> _decks = const <SrsDeckChoice>[];
  SrsNoteTypeView? _type;
  String? _deckId;
  SrsNoteView? _note;

  /// fieldId → 字段值。换笔记类型时按字段名搬值。
  final Map<String, SrsFieldModel> _fields = <String, SrsFieldModel>{};
  final TextEditingController _tags = TextEditingController();

  bool get _editing => widget.noteId != null;

  /// fieldId → 制卡映射（ⓘ 里的「制卡时自动填入」）；按笔记类型缓存，换类型清空。
  Map<String, String>? _miningSlots;

  /// 制卡落点换成规范 ID 之后的样子（G9-6，载入时问一次）：字段映射按规范的 type.id 查。
  SrsMiningDestination _mining = const SrsMiningDestination();

  /// 预览常驻在宽窗右栏、且一屏看得到（不是横屏手机那种矮窗）；否则顶栏多一个「预览」
  /// 打开底部抽屉。
  bool _inlinePreview = false;

  /// 「更多字段」展开。
  bool _moreOpen = false;
  final FocusNode _tagsFocus = FocusNode(debugLabel: 'srs-note-tags');

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    for (final SrsFieldModel m in _fields.values) {
      m.dispose();
    }
    _tags.dispose();
    _tagsFocus.dispose();
    super.dispose();
  }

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
      final List<SrsNoteTypeView> types = await store.noteTypes();
      // 只取牌组名：deckSummaries 会对 RWKV 牌组全量推理，编辑页打开会很慢。
      final List<SrsDeckChoice> decks = await srsDeckChoices(store);
      SrsNoteView? note;
      SrsNoteTypeView? type;
      String deckId = widget.initialDeckId ?? store.defaultDeckId;
      if (widget.noteId != null) {
        note = await store.note(widget.noteId!);
        if (note == null) {
          throw SrsUnavailableException.missing('note ${widget.noteId}');
        }
        type = await store.noteType(note.noteTypeId);
        deckId = note.deckId ?? store.defaultDeckId;
      } else {
        type =
            types
                .where((SrsNoteTypeView v) => v.id == store.lapisNoteTypeId)
                .firstOrNull ??
            types.firstOrNull;
      }
      final SrsMiningDestination mining =
          await srsCanonicalizeMiningDestination(
            ref.read(appProvider).srsMiningDestination,
            srsStoreCanonicalIds(store),
          );
      if (!mounted) return;
      setState(() {
        _store = store;
        _mining = mining;
        _types = types;
        _decks = decks;
        _note = note;
        _deckId = deckId;
        _loading = false;
        _applyType(type, from: note);
        if (note != null) _tags.text = note.tags.join(' ');
      });
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('SrsNoteEditorPage.load', e, stack);
      if (mounted) {
        setState(() {
          _loading = false;
          _error = e;
        });
      }
    }
  }

  /// 换成 [type] 的字段集合；同名字段带着已填的值过去。
  void _applyType(SrsNoteTypeView? type, {SrsNoteView? from}) {
    final Map<String, String> byName = <String, String>{
      if (_type != null)
        for (final SrsFieldDef f in _type!.fields)
          f.name: _fields[f.id]?.value ?? '',
    };
    final List<SrsFieldModel> old = _fields.values.toList();
    // 旧字段的编辑器本帧还在树上（换下来时要摘监听）：下一帧再释放。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final SrsFieldModel m in old) {
        m.dispose();
      }
    });
    _fields.clear();
    _type = type;
    _miningSlots = null;
    if (type == null) return;
    for (final SrsFieldDef f in type.fields) {
      _fields[f.id] = SrsFieldModel(from?.field(f.id) ?? byName[f.name] ?? '');
    }
  }

  /// 常用字段在前，其余进「更多字段」。返回两组（各自按小标题分组；标题 null = 不分组）。
  ///
  /// - Fushi 卡片：按卡面区块（[FushiCardBlock]，与复习页 / 导出模板同一真相源）分组，
  ///   [kSrsFushiCardPrimaryFields] 在前；卡型开关与其余字段放「更多字段」末尾。
  /// - Lapis：[kSrsLapisPrimaryFields] 在前，其余按字段顺序。
  /// - 其它类型：全部按字段顺序，不折叠。
  (List<_FieldGroup>, List<_FieldGroup>) _splitFields(SrsNoteTypeView type) {
    if (type.builtinKey == kSrsBuiltinFushiCardKey) {
      final List<_FieldGroup> groups = <_FieldGroup>[];
      final Set<String> placed = <String>{};
      // 按改名后的字段键分组：字段定义修改记录（调序 / 改名）里存的还是旧名（Expression /
      // Picture …）时也落到同一组，不被甩进「更多字段」。
      String key(SrsFieldDef f) => FushiCardFields.canonical(f.name);
      List<SrsFieldDef> named(Iterable<String> names) => <SrsFieldDef>[
        for (final String name in names)
          ...type.fields.where((SrsFieldDef f) => key(f) == name),
      ];
      for (final FushiCardBlock b in kFushiCardBackBlocks) {
        final List<SrsFieldDef> fields = named(b.fields);
        placed.addAll(b.fields);
        if (fields.isNotEmpty) groups.add((_blockLabel(b), fields));
      }
      final List<SrsFieldDef> switches = named(kFushiCardSwitchFields);
      placed.addAll(kFushiCardSwitchFields);
      final List<SrsFieldDef> others = type.fields
          .where((SrsFieldDef f) => !placed.contains(key(f)))
          .toList();
      final List<_FieldGroup> primary = <_FieldGroup>[];
      final List<_FieldGroup> rest = <_FieldGroup>[];
      for (final _FieldGroup g in groups) {
        final List<SrsFieldDef> head = g.$2
            .where(
              (SrsFieldDef f) => kSrsFushiCardPrimaryFields.contains(key(f)),
            )
            .toList();
        final List<SrsFieldDef> tail = g.$2
            .where(
              (SrsFieldDef f) => !kSrsFushiCardPrimaryFields.contains(key(f)),
            )
            .toList();
        if (head.isNotEmpty) primary.add((g.$1, head));
        if (tail.isNotEmpty) rest.add((g.$1, tail));
      }
      if (switches.isNotEmpty) {
        rest.add((t.srs_note_block_card_type, switches));
      }
      if (others.isNotEmpty) rest.add((t.srs_note_block_other, others));
      return (primary, rest);
    }
    if (type.builtinKey != kSrsBuiltinLapisKey) {
      return (<_FieldGroup>[(null, type.fields)], const <_FieldGroup>[]);
    }
    final List<SrsFieldDef> primary = <SrsFieldDef>[
      for (final String name in kSrsLapisPrimaryFields)
        ...type.fields.where((SrsFieldDef f) => f.name == name),
    ];
    final List<SrsFieldDef> rest = type.fields
        .where((SrsFieldDef f) => !kSrsLapisPrimaryFields.contains(f.name))
        .toList();
    return (
      <_FieldGroup>[(null, primary)],
      <_FieldGroup>[if (rest.isNotEmpty) (null, rest)],
    );
  }

  static String _blockLabel(FushiCardBlock b) => srsFushiBlockLabel(b);

  /// 分组字段：每组一张卡，组名（有的话）在卡外；[entranceFrom] 起逐组错峰进场。
  Widget _groupCards(
    BuildContext context,
    SrsNoteTypeView type,
    List<_FieldGroup> groups, {
    required int entranceFrom,
  }) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacing.gap * 1.5,
      children: <Widget>[
        for (final (int g, (String?, List<SrsFieldDef>) group)
            in groups.indexed)
          FushiStaggeredEntrance(
            index: entranceFrom + g,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                if (group.$1 != null)
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      4,
                      tokens.spacing.gap,
                      4,
                      tokens.spacing.gap,
                    ),
                    child: Text(
                      group.$1!,
                      key: ValueKey<String>('srs-note-group-${group.$1}'),
                      style: context.fushiType.titleSmall.copyWith(
                        color: Theme.of(context).colorScheme.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                FushiCard(
                  key: ValueKey<String>(
                    'srs-note-group-card-${group.$1 ?? ''}',
                  ),
                  color: fushiFieldGroupCardColor(context),
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 18,
                    children: <Widget>[
                      for (final SrsFieldDef f in group.$2)
                        _buildField(context, type, f),
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  /// 「更多字段」：一行开关，展开后各组同样各成一张卡排在下面。
  Widget _moreFields(
    BuildContext context,
    SrsNoteTypeView type,
    List<_FieldGroup> rest,
    int restCount, {
    required int entranceFrom,
  }) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        FushiStaggeredEntrance(
          index: entranceFrom,
          child: FushiCard(
            padding: EdgeInsets.zero,
            child: FushiExpansionTile(
              key: const ValueKey<String>('srs-note-more-fields'),
              leading: const FushiIcon(FushiIcons.expandMore),
              title: Text(t.srs_note_more_fields(n: restCount)),
              initiallyExpanded: _moreOpen,
              onExpansionChanged: (bool open) =>
                  setState(() => _moreOpen = open),
            ),
          ),
        ),
        FushiAnimatedSize(
          duration: fushiMotionDuration(context, FushiMotion.short),
          curve: FushiMotion.standard,
          alignment: Alignment.topCenter,
          child: SizedBox(
            width: double.infinity,
            // 折起来的字段也要保住输入框状态（光标 / 撤销栈）。
            child: Visibility(
              visible: _moreOpen,
              maintainState: true,
              child: Padding(
                padding: EdgeInsets.only(top: tokens.spacing.gap * 1.5),
                // 展开是新的一屏内容：重开进场窗口，各组卡错峰进来。
                child: FushiEntranceScope(
                  replayKey: _moreOpen,
                  enabled: _moreOpen,
                  child: _groupCards(context, type, rest, entranceFrom: 0),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// 标签：与字段同一套「字段名 + 底框」。
  Widget _tagsCard(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return FushiCard(
      child: ListenableBuilder(
        listenable: _tagsFocus,
        builder: (BuildContext context, _) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: tokens.spacing.gap * 0.75,
          children: <Widget>[
            ExcludeSemantics(
              child: AnimatedDefaultTextStyle(
                duration: fushiMotionDuration(context, FushiMotion.short),
                curve: FushiMotion.standard,
                style: fushiFieldTitleStyle(
                  context,
                  editing: _tagsFocus.hasFocus,
                ),
                child: Text(t.srs_note_tags),
              ),
            ),
            FushiFieldWell(
              editing: _tagsFocus.hasFocus,
              padding: EdgeInsets.zero,
              child: Semantics(
                label: t.srs_note_tags,
                child: FushiTextField(
                  key: const ValueKey<String>('srs-note-tags'),
                  controller: _tags,
                  focusNode: _tagsFocus,
                  variant: FushiTextFieldVariant.embedded,
                  contentPadding: fushiFieldContentPadding(context),
                  style: fushiFieldInputStyle(context),
                ),
              ),
            ),
            Text(
              t.srs_note_tags_hint,
              style: context.fushiType.bodySmall.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<String> _parseTags() => _tags.text
      .split(RegExp(r'\s+'))
      .map((String s) => s.trim())
      .where((String s) => s.isNotEmpty)
      .toSet()
      .toList();

  bool get _hasContent =>
      _fields.values.any((SrsFieldModel m) => m.value.trim().isNotEmpty);

  Future<void> _save() async {
    final SrsCollection? store = _store;
    final SrsNoteTypeView? type = _type;
    if (store == null || type == null || _saving || !_hasContent) return;
    setState(() => _saving = true);
    try {
      final Map<String, String> values = <String, String>{
        for (final MapEntry<String, SrsFieldModel> e in _fields.entries)
          e.key: e.value.value,
      };
      if (_editing) {
        final String noteId = widget.noteId!;
        final String? deck = _deckId != null && _deckId != _note?.deckId
            ? _deckId
            : null;
        // 一次可撤销写入：字段、标签；笔记的首选牌组改了时只改「之后生成的卡」的初始牌组，已有卡片按卡移动。
        final SrsEditUndo undo = await store.editFieldsUndoable(
          <SrsFieldChange>[
            for (final MapEntry<String, String> e in values.entries)
              SrsFieldChange(
                SrsEntityKind.note,
                noteId,
                SrsFieldKeys.noteField(e.key),
                e.value,
              ),
            SrsFieldChange(
              SrsEntityKind.note,
              noteId,
              SrsFieldKeys.noteTags,
              _parseTags(),
            ),
            if (deck != null) ...<SrsFieldChange>[
              SrsFieldChange(
                SrsEntityKind.note,
                noteId,
                SrsFieldKeys.noteDeck,
                deck,
              ),
              for (final SrsCardCacheRow card in await store.cardsOfNote(
                noteId,
              ))
                SrsFieldChange(
                  SrsEntityKind.card,
                  card.id,
                  SrsFieldKeys.cardDeck,
                  deck,
                ),
            ],
          ],
        );
        widget.onSaved?.call(undo);
        if (!mounted) return;
        await Navigator.of(context).maybePop();
        return;
      }
      await store.createNote(
        noteTypeId: type.id,
        fieldsById: values,
        deckId: _deckId,
        tags: _parseTags(),
      );
      if (!mounted) return;
      FushiToast.show(msg: t.srs_note_added, severity: ToastSeverity.success);
      // 连续添加：清空字段，保留牌组 / 类型 / 标签。
      for (final SrsFieldModel m in _fields.values) {
        m.reset('');
      }
    } catch (e, stack) {
      ErrorLogService.instance.log('SrsNoteEditorPage.save', e, stack);
      FushiToast.show(
        msg: srsActionFailedText(e),
        severity: ToastSeverity.error,
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// 冲突候选点选：写一条覆盖全部候选的新记录，然后重读笔记。
  Future<void> _pickCandidate(SrsFieldDef field, String value) async {
    final SrsCollection? store = _store;
    final String? noteId = widget.noteId;
    if (store == null || noteId == null) return;
    await store.updateNote(
      noteId,
      fieldsById: <String, String>{field.id: value},
    );
    await _reloadNote();
  }

  Future<void> _reloadNote() async {
    final SrsCollection? store = _store;
    final String? noteId = widget.noteId;
    if (store == null || noteId == null) return;
    final SrsNoteView? note = await store.note(noteId);
    if (!mounted || note == null) return;
    setState(() => _note = note);
    for (final MapEntry<String, SrsFieldModel> e in _fields.entries) {
      e.value.reset(note.field(e.key));
    }
  }

  Future<void> _restore() async {
    await _store?.restoreNote(widget.noteId!);
    await _reloadNote();
  }

  /// 「删除与并发修改」待裁决项的「确认删除」：与冲突中心「全部以删除为准」同一份裁决（遗留的字段冲突一并落定，
  /// 否则带字段冲突的已删笔记点了也消不掉，拍板 d6njR3G6zE）。
  ///
  /// 只管已删除、待裁决的笔记（[srsResolveNoteDeleteConflicts] 只动这类）；没删的笔记从顶栏删走 [_deleteNote]。
  Future<void> _confirmDelete() async {
    final SrsCollection? store = _store;
    if (store == null) return;
    await srsResolveNoteDeleteConflicts(store, <String>[
      widget.noteId!,
    ], delete: true);
    if (!mounted) return;
    await Navigator.of(context).maybePop();
  }

  /// 顶栏「删除」：没删的笔记直接删除（[_canDelete]）。
  Future<void> _deleteNote() async {
    final SrsCollection? store = _store;
    if (store == null) return;
    await store.deleteNote(widget.noteId!);
    if (!mounted) return;
    await Navigator.of(context).maybePop();
  }

  Future<void> _pickType() async {
    final String? id = await showFushiChoiceDialog<String>(
      context: context,
      title: t.srs_note_type,
      icon: FushiIcons.ankiCard,
      selected: _type?.id,
      options: <FushiChoiceOption<String>>[
        for (final SrsNoteTypeView v in _types)
          FushiChoiceOption<String>(value: v.id, label: v.name),
      ],
    );
    if (id == null || id == _type?.id || !mounted) return;
    setState(
      () => _applyType(
        _types.where((SrsNoteTypeView v) => v.id == id).firstOrNull,
      ),
    );
  }

  /// 已有笔记换类型：先保存未保存的字段修改（换类型按已存的值搬字段），再走映射流程，完成后重读。
  Future<void> _changeType() async {
    final String? noteId = widget.noteId;
    final SrsCollection? store = _store;
    if (noteId == null || store == null) return;
    // 只存真改过的字段：没动过的字段若有并发冲突，照原样留给用户裁决，不被这次保存顺手覆盖。
    final SrsNoteView? note = _note;
    final Map<String, String> values = <String, String>{
      for (final MapEntry<String, SrsFieldModel> e in _fields.entries)
        if (e.value.value != (note?.field(e.key) ?? '')) e.key: e.value.value,
    };
    final List<String> tags = _parseTags();
    final bool tagsChanged = tags.join(' ') != (note?.tags.join(' ') ?? '');
    if (values.isNotEmpty || tagsChanged) {
      await store.updateNote(
        noteId,
        fieldsById: values,
        tags: tagsChanged ? tags : null,
      );
    }
    if (!mounted) return;
    final bool changed = await showSrsChangeNoteTypeFlow(context, <String>[
      noteId,
    ]);
    if (!changed || !mounted) return;
    setState(() => _loading = true);
    await _load();
  }

  Future<void> _pickDeck() async {
    final String? id = await pickSrsDeckChoice(
      context,
      decks: _decks,
      selected: _deckId,
      title: t.srs_note_deck,
    );
    if (id == null || !mounted) return;
    setState(() => _deckId = id);
  }

  String get _title => _editing ? t.srs_note_edit : t.srs_note_add;

  Future<Map<String, String>> _expandForPreview(
    Map<String, String> values,
  ) async {
    final SrsCollection? store = _store;
    if (store == null) return values;
    return store.expandFields(values, dropMissing: true);
  }

  Future<void> _openPreview() async {
    final SrsNoteTypeView? type = _type;
    if (type == null) return;
    await showSrsNotePreviewSheet(
      context,
      type: type,
      fields: Map<String, SrsFieldModel>.of(_fields),
      expand: _expandForPreview,
      tags: _parseTags(),
    );
  }

  /// 窄窗 / 矮窗顶栏的「预览」（宽窗预览常驻右栏，不需要）。
  FushiToolbarItem? get _previewItem => _inlinePreview || _type == null
      ? null
      : FushiToolbarItem(
          key: const ValueKey<String>('srs_note_preview'),
          icon: FushiIcons.visibility,
          label: t.srs_note_types_preview,
          onPressed: () => srsRunLogged('SrsNoteEditor.preview', _openPreview),
        );

  /// 已有的笔记：顶栏「修改历史」（每个字段的每次修改，哪台设备、何时）。
  FushiToolbarItem? get _historyItem => !_editing || _note == null
      ? null
      : FushiToolbarItem(
          key: const ValueKey<String>('srs_note_history'),
          icon: FushiIcons.history,
          label: t.srs_note_history,
          onPressed: () => srsRunLogged(
            'SrsNoteEditor.history',
            () => srsPushPage<void>(
              context,
              (_) => SrsEditHistoryPage(noteId: _note!.id),
            ),
          ),
        );

  /// 已有、且没在待删除状态的笔记可以从顶栏删除。
  bool get _canDelete => _editing && _note != null && _note!.deletedAt == null;

  Future<void> _deleteWithConfirm() async {
    if (!await confirmSrsNoteDelete(context)) return;
    await _deleteNote();
  }

  FushiToolbarItem? get _deleteItem => !_canDelete
      ? null
      : FushiToolbarItem(
          key: const ValueKey<String>('srs_note_delete'),
          icon: FushiIcons.delete,
          label: t.srs_note_delete,
          onPressed: _saving || _store == null
              ? null
              : () => srsRunLogged(
                  'SrsNoteEditor.deleteFromTopBar',
                  _deleteWithConfirm,
                ),
        );

  static const Key _saveItemKey = ValueKey<String>('srs_note_save');

  FushiToolbarItem get _saveItem => FushiToolbarItem(
    key: _saveItemKey,
    icon: _editing ? FushiIcons.save : FushiIcons.add,
    label: _editing ? t.srs_note_save : t.srs_note_add_action,
    onPressed: _saving || _type == null ? null : () => unawaited(_save()),
  );

  @override
  Widget build(BuildContext context) {
    final bool masthead = shellRedesignActive(context);
    return FushiPageScaffold(
      title: _title,
      masthead: true,
      header: _buildTopBar(context),
      actions: masthead
          ? <Widget>[
              for (final FushiToolbarItem item in <FushiToolbarItem>[
                ?_previewItem,
                ?_historyItem,
                ?_deleteItem,
                _saveItem,
              ])
                FushiIconButton(
                  key: item.key,
                  icon: item.icon,
                  tooltip: item.label,
                  enabled: item.onPressed != null,
                  // 保存 / 添加是编辑器的主操作，恒外露：Apple iOS 档顶栏最多
                  // 平铺 3 颗（kFushiAppleIosHeaderMaxActions），同优先级按
                  // 列表位置从后往前收，不标的话排在最后的它最先进「⋯」。
                  alwaysVisible: item.key == _saveItemKey,
                  onTap: item.onPressed,
                ),
            ]
          : const <Widget>[],
      body: Builder(builder: _buildBody),
    );
  }

  Widget _buildTopBar(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        tokens.spacing.page,
        tokens.spacing.gap,
        tokens.spacing.page,
        tokens.spacing.gap,
      ),
      child: FushiFloatingTopBar(
        title: _title,
        leading: fushiRouteBackLeading(context),
        actions: <List<FushiToolbarItem>>[
          <FushiToolbarItem>[
            ?_previewItem,
            ?_historyItem,
            ?_deleteItem,
            _saveItem,
          ],
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading) {
      return const SafeArea(bottom: false, child: FushiLoadingView());
    }
    final Object? error = _error;
    final SrsNoteTypeView? type = _type;
    if (error != null || type == null) {
      return SrsLoadErrorView(
        error: error,
        retryKey: const ValueKey<String>('srs-note-editor-load-retry'),
        onRetry: _retryLoad,
      );
    }
    final (List<_FieldGroup> primary, List<_FieldGroup> rest) = _splitFields(
      type,
    );
    final int restCount = rest.fold(
      0,
      (int n, _FieldGroup g) => n + g.$2.length,
    );
    final SrsNoteView? note = _note;
    // 宽窗（手机横屏 / 桌面）：左栏字段（正文），右栏实时预览、删除提示、类型 / 牌组与标签；
    // 窄窗仍按 删除提示 → 类型 / 牌组 → 字段 → 更多字段 → 标签 单列，预览走顶栏抽屉。
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool wide = srsUsesTwoPane(constraints);
        final bool inline = wide && !srsIsShortLandscape(constraints);
        if (inline != _inlinePreview) {
          // 顶栏的「预览」按钮跟着变：下一帧再改，不在 build 里 setState。
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _inlinePreview != inline) {
              setState(() => _inlinePreview = inline);
            }
          });
        }
        return _buildSections(
          context,
          type,
          note,
          primary,
          rest,
          restCount,
          wide,
        );
      },
    );
  }

  Widget _buildSections(
    BuildContext context,
    SrsNoteTypeView type,
    SrsNoteView? note,
    List<_FieldGroup> primary,
    List<_FieldGroup> rest,
    int restCount,
    bool wide,
  ) {
    // 单列时类型 / 牌组卡（与删除提示）排在字段前面，字段卡接着它们错峰。
    final bool deleted = note != null && note.deletedAt != null;
    final int entranceFrom = wide ? 0 : (deleted ? 2 : 1);
    final List<SrsSection> sections = <SrsSection>[
      if (deleted)
        SrsSection(pane: SrsPane.secondary, _buildDeletedBanner(note)),
      SrsSection(pane: SrsPane.secondary, _buildPickers(context, type)),
      SrsSection(
        ownEntrance: true,
        _groupCards(context, type, primary, entranceFrom: entranceFrom),
      ),
      if (restCount > 0)
        SrsSection(
          ownEntrance: true,
          _moreFields(
            context,
            type,
            rest,
            restCount,
            entranceFrom: entranceFrom + primary.length,
          ),
        ),
      SrsSection(pane: SrsPane.secondary, _tagsCard(context)),
      // 宽窗：右栏末尾常驻实时预览（类型 / 牌组 / 标签在上，横屏手机一屏仍看得到），
      // 左栏改字段右栏立即反映。
      if (wide)
        SrsSection(
          pane: SrsPane.secondary,
          FushiCard(
            child: SrsNotePreview(
              key: ValueKey<String>('srs-note-preview-${type.id}'),
              type: type,
              fields: _fields,
              expand: _expandForPreview,
              tags: _parseTags(),
              // 背面常含词典释义，固定 360 只露出头一段；随窗口高度放长。
              height: (MediaQuery.sizeOf(context).height * 0.72).clamp(
                360.0,
                780.0,
              ),
            ),
          ),
        ),
    ];
    return SrsAdaptiveSections(
      sections: sections,
      primaryFlex: 3,
      secondaryFlex: 2,
    );
  }

  Widget _buildDeletedBanner(SrsNoteView note) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool pending = note.hasPendingDecision;
    return FushiCard(
      key: const ValueKey<String>('srs-note-deleted-banner'),
      tone: FushiCardTone.error,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: tokens.spacing.gap,
        children: <Widget>[
          Text(
            pending ? t.srs_note_delete_conflict : t.srs_note_deleted,
            style: context.fushiType.bodyLargeEmphasized,
          ),
          Wrap(
            spacing: tokens.spacing.gap,
            runSpacing: tokens.spacing.gap,
            alignment: WrapAlignment.end,
            children: <Widget>[
              FushiFilledButton.tonalIcon(
                key: const ValueKey<String>('srs-note-restore'),
                onPressed: () =>
                    srsRunLogged('SrsNoteEditor.restore', _restore),
                icon: const FushiIcon(FushiIcons.restoreBackup),
                label: Text(t.srs_note_restore),
              ),
              if (pending)
                FushiOutlinedButton.icon(
                  key: const ValueKey<String>('srs-note-confirm-delete'),
                  onPressed: () =>
                      srsRunLogged('SrsNoteEditor.delete', _confirmDelete),
                  icon: const FushiIcon(FushiIcons.delete),
                  label: Text(t.srs_note_confirm_delete),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildPickers(BuildContext context, SrsNoteTypeView type) {
    final String deckName =
        _decks
            .where((SrsDeckChoice d) => d.id == _deckId)
            .firstOrNull
            ?.fullName ??
        '';
    return FushiCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: <Widget>[
          FushiListItem(
            key: const ValueKey<String>('srs-note-type-row'),
            leading: const FushiListLeadingIcon(FushiIcons.ankiCard),
            title: Text(t.srs_note_type),
            subtitle: Text(type.name),
            // 已有笔记：走「更改笔记类型」（字段 / 卡片映射，卡片带着复习历史过去）。
            onTap: _editing
                ? () => srsRunLogged('SrsNoteEditor.changeType', _changeType)
                : () => unawaited(_pickType()),
            trailing: const FushiIcon(FushiIcons.chevronRight),
          ),
          FushiListItem(
            key: const ValueKey<String>('srs-note-deck-row'),
            leading: const FushiListLeadingIcon(FushiIcons.collection),
            title: Text(t.srs_note_deck),
            subtitle: Text(deckName),
            onTap: () => unawaited(_pickDeck()),
            trailing: const FushiIcon(FushiIcons.chevronRight),
          ),
        ],
      ),
    );
  }

  Map<String, String> _miningSlotsOf(SrsNoteTypeView type) {
    final SrsCollection? store = _store;
    if (store == null) return const <String, String>{};
    return _miningSlots ??= srsMiningFieldMappingsFor(
      type: type,
      builtinKey: type.builtinKey,
      profileUid: store.profileUid,
      stored: _mining.fieldMappingsByType[type.id],
    );
  }

  Widget _buildField(
    BuildContext context,
    SrsNoteTypeView type,
    SrsFieldDef field,
  ) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final SrsRegister? reg = _note?.edits[SrsFieldKeys.noteField(field.id)];
    final List<String> candidates = reg == null || !reg.conflicted
        ? const <String>[]
        : <String>{
            for (final SrsFieldEdit e in reg.live)
              e.value is String ? e.value! as String : '',
          }.toList();
    final bool builtin = srsBuiltinNoteTypeSpec(type.builtinKey) != null;
    final Widget? conflicts = candidates.isEmpty
        ? null
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: tokens.spacing.gap / 2,
            children: <Widget>[
              Text(
                t.srs_note_field_conflict,
                style: context.fushiType.labelMedium.copyWith(
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
              Wrap(
                spacing: tokens.spacing.gap,
                runSpacing: tokens.spacing.gap / 2,
                children: <Widget>[
                  for (final String value in candidates)
                    FushiChoiceChip(
                      label: Text(
                        value.isEmpty ? '—' : value,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      selected: false,
                      tooltip: t.srs_note_use_candidate,
                      onSelected: (_) => srsRunLogged(
                        'SrsNoteEditor.candidate',
                        () => _pickCandidate(field, value),
                      ),
                    ),
                ],
              ),
            ],
          );
    return SrsFieldEditor(
      key: ValueKey<String>('srs-field-${field.name}'),
      name: field.name,
      help: SrsFieldHelp.of(field, miningSlot: _miningSlotsOf(type)[field.id]),
      headerActions: srsFieldAiHeaderActions(
        this.context,
        moduleVisibility: ref.watch(
          appProvider.select((AppModel app) => app.moduleVisibility),
        ),
        prefs: ref.watch(preferencesRepositoryProvider),
        logTag: 'SrsNoteEditor.fieldAi',
        noteType: type,
        field: field,
        model: () => _fields[field.id],
        valuesById: () => <String, String>{
          for (final MapEntry<String, SrsFieldModel> e in _fields.entries)
            e.key: e.value.value,
        },
      ),
      model: _fields[field.id]!,
      speechSources: srsSpeechSourcesOf<SrsFieldModel>(
        field.name,
        <({String name, SrsFieldModel value})>[
          for (final SrsFieldDef f in type.fields)
            (name: f.name, value: _fields[f.id]!),
        ],
      ),
      toggle: builtin && kFushiCardSwitchFields.contains(field.name),
      css: type.css,
      fushiCard: type.builtinKey == kSrsBuiltinFushiCardKey,
      footer: conflicts,
    );
  }
}

/// 编辑页的一组字段：组标题（null = 不显示）+ 字段。
typedef _FieldGroup = (String?, List<SrsFieldDef>);
