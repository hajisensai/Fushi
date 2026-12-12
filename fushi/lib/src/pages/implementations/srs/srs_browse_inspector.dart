/// 浏览页的检查器（宽屏右栏；手机是全屏详情页 [SrsBrowseDetailPage]，同三页）：
///
/// - 预览：卡面（[SrsBrowsePreview]，与复习页同一个卡面视图）+ 例句上下文（被挖的词高亮）+ 原声片段 +「回到出处」。
/// - 编辑：字段原地编辑（复用笔记编辑器的 [SrsFieldEditor]，停笔后自动保存）+ 标签；写入走浏览页的批量改字段 /
///   改标签（条件写 + 进撤销栈），见 [SrsBrowseInspector.onSaveField] / [SrsBrowseInspector.onSaveTags]。
/// - 历史：下次复习 / 当前保持率 / 间隔·难度 / 复习·遗忘四格，保持率预测曲线（按复习记录分段的 FSRS 遗忘
///   曲线，可提取度一次批量算），逐次评分记录（[SrsDbStore.history]）。
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_anki/fushi_anki_core.dart'
    show CardSourceLink, FushiCardFields, kFushiCardSwitchFields;
import 'package:fushi_engine/srs/srs_browse.dart';
import 'package:fushi_engine/srs/srs_browse_ops.dart' show srsParseTags;
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/anki/card_source_origin.dart'
    show cardSourceLinkOfFields;
import 'package:fushi/src/anki/card_source_router.dart' show openCardSource;
import 'package:fushi/src/focus/focus_activation.dart';
import 'package:fushi/src/focus/page_focus_ownership.dart';
import 'package:fushi/src/pages/implementations/srs/srs_browse_card_tile.dart';
import 'package:fushi/src/pages/implementations/srs/srs_browse_preview.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_face.dart'
    show srsSoundPlayerProvider;
import 'package:fushi/src/pages/implementations/srs/srs_card_lookup.dart';
import 'package:fushi/src/pages/implementations/srs/srs_field_ai_action.dart';
import 'package:fushi/src/pages/implementations/srs/srs_field_editors.dart';
import 'package:fushi/src/srs/srs_fushi_card_fields.dart' show srsPlainText;
import 'package:fushi_engine/srs/srs_media_store.dart';
import 'package:fushi/src/srs/srs_field_speech.dart' show srsSpeechSourcesOf;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/srs/srs_sound_tag.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show shellRedesignActive;
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_backdrop_frost.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/pages/implementations/srs/srs_load_error.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_tag.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiGroupedListItem;
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/srs/srs_action_error_text.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';

/// 检查器的页签。
enum SrsBrowseInspectorTab { preview, edit, history }

/// 改一个字段（按字段名，条件写 + 进撤销栈；由浏览页实现）。
typedef SrsBrowseSaveField =
    Future<void> Function(String noteId, String fieldName, String value);

/// 改标签（[before] → [after]，由浏览页拆成加 / 删两步批量写）。
typedef SrsBrowseSaveTags =
    Future<void> Function(
      String noteId,
      List<String> before,
      List<String> after,
    );

/// 检查器底部的动作（暂停 / 旗标 / 更多，由浏览页给）。
class SrsBrowseInspectorActions {
  const SrsBrowseInspectorActions({
    required this.onSuspend,
    required this.onFlag,
    required this.onMore,
    required this.suspended,
  });

  final VoidCallback onSuspend;
  final VoidCallback onFlag;
  final VoidCallback onMore;
  final bool suspended;
}

/// 笔记里的例句字段：名字含 sentence / 例句（不是音频 / 翻译 / 注音那几个）的第一个字段 id。
String? srsBrowseSentenceFieldId(SrsNoteTypeView type) {
  for (final SrsFieldDef f in type.fields) {
    final String n = f.name.toLowerCase();
    if ((n.contains('sentence') || n.contains('例句')) &&
        !n.contains('audio') &&
        !n.contains('translation') &&
        !n.contains('furigana') &&
        !n.contains('reading')) {
      return f.id;
    }
  }
  return null;
}

/// 原声片段字段：名字同时含 sentence 与 audio 的第一个字段 id。
String? srsBrowseSentenceAudioFieldId(SrsNoteTypeView type) {
  for (final SrsFieldDef f in type.fields) {
    final String n = f.name.toLowerCase();
    if (n.contains('sentence') && n.contains('audio')) return f.id;
  }
  return null;
}

/// 检查器。
class SrsBrowseInspector extends ConsumerStatefulWidget {
  const SrsBrowseInspector({
    super.key,
    required this.row,
    required this.revision,
    required this.tab,
    required this.onTabChanged,
    required this.showAnswer,
    required this.onCommand,
    required this.onSaveField,
    required this.onSaveTags,
    required this.onOpenEditor,
    required this.actions,
    this.position,
    this.hasPrevious = false,
    this.hasNext = false,
    this.lookup,
    this.onLookupClosed,
  });

  final SrsBrowseRow row;
  final int revision;
  final SrsBrowseInspectorTab tab;
  final ValueChanged<SrsBrowseInspectorTab> onTabChanged;
  final bool showAnswer;
  final void Function(SrsPreviewCommand command) onCommand;
  final SrsBrowseSaveField onSaveField;
  final SrsBrowseSaveTags onSaveTags;
  final void Function(String noteId) onOpenEditor;
  final SrsBrowseInspectorActions actions;
  final String? position;
  final bool hasPrevious;
  final bool hasNext;
  final SrsCardLookupController? lookup;
  final VoidCallback? onLookupClosed;

  @override
  ConsumerState<SrsBrowseInspector> createState() => _SrsBrowseInspectorState();
}

class _SrsBrowseInspectorState extends ConsumerState<SrsBrowseInspector> {
  SrsCardDetail? _detail;
  int _seq = 0;

  /// 编辑页签发起了、还没写完（含排队中）的写入数（[_write]）；不为 0 时读回来的重读一律丢弃。
  int _writesInFlight = 0;

  /// 写入队尾：下一次写入等它完成才开写（[_write]），永远不以错误完成。
  Future<void> _writeTail = Future<void>.value();

  /// 读这张卡失败（复习库打开失败原样抛出、或读的途中出错）：编辑 / 历史页签显示错误态 + 重试，不停在转圈。
  Object? _loadError;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(SrsBrowseInspector old) {
    super.didUpdateWidget(old);
    if (old.row.cardId != widget.row.cardId ||
        old.revision != widget.revision) {
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    final int seq = ++_seq;
    final SrsCardDetail? detail;
    try {
      final SrsCollection? store = await readSrsCollection(ref);
      if (store == null) return;
      detail = await store.cardDetail(widget.row.cardId);
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('SrsBrowseInspector.load', e, stack);
      if (_landable(seq)) {
        setState(() {
          _loadError = e;
          // 换了行：上一张卡的内容不能留在这一行的页签里，改显示错误态（同一张卡重读失败则照旧显示）。
          if (_detail?.card.id != widget.row.cardId) _detail = null;
        });
      }
      return;
    }
    if (!_landable(seq)) return;
    setState(() {
      _detail = detail;
      _loadError = null;
    });
  }

  /// 第 [seq] 次读的结果能不能落地：还挂着、是最新一次读、且此刻没有写入在途（见 [_write]）。
  bool _landable(int seq) => mounted && seq == _seq && _writesInFlight == 0;

  void _retryLoad() {
    retrySrsStoreOpen(ref);
    setState(() => _loadError = null);
    unawaited(_load());
  }

  /// 编辑页签的一次写入（改字段 / 改标签）：按发起顺序排队一次只写一个，写入从发起到写完都算在途。
  ///
  /// - 排队：同一字段先后两次停笔保存（W1 还没落库就发起 W2）若并发跑，W2 的条件写计划读的是 W1 落库前的值，
  ///   W1 一落库 W2 就算冲突不写——后发的值丢了，界面又被读回的 W1 换回去。排队后后发的值一定最后落库。
  /// - 在途期间读回来的重读一律丢弃（[_landable]）：写入途中库里只有前几次写入的值，编辑页签自己保存的回声只认
  ///   最近一次落库的值，认不出更早一次的，会当成「别处改了」把刚存的格子换回旧值、编辑器整块重建（输入框失焦、
  ///   刚打的字被换掉）。不管重读是写入前还是写入途中发出的（W1 落库引起的 revision 重读赶在 W2 落库之前读库），
  ///   都只看它读回来那一刻还有没有写入在途。
  /// - 最后一次写入结束时统一补读一次：这一次在所有写入落库之后才读，也让被丢弃的重读不把检查器停在旧数据上。
  Future<void> _write(Future<void> Function() write) async {
    final Future<void> previous = _writeTail;
    final Completer<void> done = Completer<void>();
    _writeTail = done.future;
    _writesInFlight++;
    try {
      await previous;
      await write();
    } finally {
      done.complete();
      _writesInFlight--;
      if (mounted && _writesInFlight == 0) unawaited(_load());
    }
  }

  Future<void> _saveField(String noteId, String fieldName, String value) =>
      _write(() => widget.onSaveField(noteId, fieldName, value));

  Future<void> _saveTags(
    String noteId,
    List<String> before,
    List<String> after,
  ) => _write(() => widget.onSaveTags(noteId, before, after));

  /// 编辑 / 历史页签在还没读到这张卡时的占位：读失败给错误态，否则转圈。
  Widget _pending() {
    final Object? error = _loadError;
    return error == null
        ? const FushiLoadingView()
        : SrsLoadErrorView(
            error: error,
            retryKey: const ValueKey<String>('srs-browse-inspector-load-retry'),
            onRetry: _retryLoad,
          );
  }

  CardSourceLink? get _link {
    final SrsCardDetail? d = _detail;
    return d == null ? null : cardSourceLinkOfFields(d.note.fields.values);
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final SrsCardDetail? detail = _detail;
    final Widget page = switch (widget.tab) {
      SrsBrowseInspectorTab.preview => _PreviewTab(
        key: const ValueKey<String>('srs-browse-inspector-preview'),
        inspector: widget,
        detail: detail,
      ),
      SrsBrowseInspectorTab.edit =>
        detail == null
            ? _pending()
            : _EditTab(
                key: ValueKey<String>(
                  'srs-browse-inspector-edit-${detail.note.id}',
                ),
                detail: detail,
                onSaveField: _saveField,
                onSaveTags: _saveTags,
                onOpenEditor: widget.onOpenEditor,
              ),
      SrsBrowseInspectorTab.history =>
        detail == null
            ? _pending()
            : _HistoryTab(
                key: ValueKey<String>(
                  'srs-browse-inspector-history-${detail.card.id}',
                ),
                row: widget.row,
                detail: detail,
                revision: widget.revision,
              ),
    };
    final CardSourceLink? link = _link;
    return Column(
      key: const ValueKey<String>('srs-browse-inspector'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacing.gap,
      children: <Widget>[
        adaptiveSegmentedButton<SrsBrowseInspectorTab>(
          context: context,
          segments: <ButtonSegment<SrsBrowseInspectorTab>>[
            ButtonSegment<SrsBrowseInspectorTab>(
              value: SrsBrowseInspectorTab.preview,
              label: Text(
                t.srs_browse_preview,
                key: const ValueKey<String>('srs-browse-tab-preview'),
              ),
            ),
            ButtonSegment<SrsBrowseInspectorTab>(
              value: SrsBrowseInspectorTab.edit,
              label: Text(
                t.srs_browse_tab_edit,
                key: const ValueKey<String>('srs-browse-tab-edit'),
              ),
            ),
            ButtonSegment<SrsBrowseInspectorTab>(
              value: SrsBrowseInspectorTab.history,
              label: Text(
                t.srs_browse_tab_history,
                key: const ValueKey<String>('srs-browse-tab-history'),
              ),
            ),
          ],
          selected: <SrsBrowseInspectorTab>{widget.tab},
          onSelectionChanged: (Set<SrsBrowseInspectorTab> v) =>
              widget.onTabChanged(v.first),
        ),
        Expanded(
          child: AnimatedSwitcher(
            duration: fushiMotionDuration(context, FushiMotion.short),
            switchInCurve: FushiMotion.enter,
            switchOutCurve: FushiMotion.exit,
            // 卡面要拿到紧约束（默认 Stack 只给宽松约束，WebView 会量成 0）。
            layoutBuilder: (Widget? current, List<Widget> previous) => Stack(
              fit: StackFit.expand,
              children: <Widget>[...previous, ?current],
            ),
            child: KeyedSubtree(
              key: ValueKey<SrsBrowseInspectorTab>(widget.tab),
              child: page,
            ),
          ),
        ),
        // 三个页签共用的底栏直接坐在页底上：自定义背景图时垫毛玻璃底（BUG-5920，
        // 只画不占位；没有背景图时原样），图标与停用的「回到出处」不糊进图里。
        FushiBackdropFrost(
          key: const ValueKey<String>('srs-browse-inspector-actions'),
          outset: const EdgeInsets.all(4),
          child: Row(
            spacing: tokens.spacing.gap,
            children: <Widget>[
              Expanded(
                child: FushiFilledButton.tonalIcon(
                  key: const ValueKey<String>('srs-browse-open-source'),
                  onPressed: link == null
                      ? null
                      : () => srsRunLogged(
                          'SrsBrowse.openSource',
                          () => openCardSource(ref: ref, link: link),
                        ),
                  icon: const FushiIcon(FushiIcons.openInNew),
                  label: Text(t.srs_browse_open_source),
                ),
              ),
              FushiIconButton(
                key: const ValueKey<String>('srs-browse-inspector-suspend'),
                icon: widget.actions.suspended
                    ? FushiIcons.play
                    : FushiIcons.pause,
                tooltip: widget.actions.suspended
                    ? t.srs_browse_swipe_unsuspend
                    : t.srs_browse_swipe_suspend,
                onTap: widget.actions.onSuspend,
              ),
              FushiIconButton(
                key: const ValueKey<String>('srs-browse-inspector-flag'),
                icon: FushiIcons.flag,
                tooltip: t.srs_card_flag,
                onTap: widget.actions.onFlag,
              ),
              FushiIconButton(
                key: const ValueKey<String>('srs-browse-inspector-more'),
                icon: FushiIcons.moreHoriz,
                tooltip: t.srs_browse_batch_actions,
                onTap: widget.actions.onMore,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------- 预览

class _PreviewTab extends ConsumerWidget {
  const _PreviewTab({super.key, required this.inspector, required this.detail});

  final SrsBrowseInspector inspector;
  final SrsCardDetail? detail;

  Future<void> _play(WidgetRef ref, String name) async {
    final SrsMediaStore? media = await ref.read(srsMediaStoreProvider.future);
    final File? file = media?.resolve(name);
    if (file == null || !await file.exists()) {
      FushiToast.show(msg: t.srs_media_missing(name: name));
      return;
    }
    await ref.read(srsSoundPlayerProvider)(file.path);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final SrsCardDetail? d = detail;
    String? sentence;
    String? clip;
    if (d != null) {
      final String? sid = srsBrowseSentenceFieldId(d.noteType);
      if (sid != null) {
        final String plain = srsPlainText(d.note.field(sid)).trim();
        if (plain.isNotEmpty) sentence = plain;
      }
      final String? aid = srsBrowseSentenceAudioFieldId(d.noteType);
      if (aid != null) {
        clip = srsSoundTagPattern.firstMatch(d.note.field(aid))?.group(1);
      }
    }
    final String term = inspector.row.sortText;
    final Color accent = FushiRoleColors.of(context).accent;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacing.gap,
      children: <Widget>[
        Expanded(
          child: SrsBrowsePreview(
            cardId: inspector.row.cardId,
            revision: inspector.revision,
            showAnswer: inspector.showAnswer,
            position: inspector.position,
            hasPrevious: inspector.hasPrevious,
            hasNext: inspector.hasNext,
            onCommand: inspector.onCommand,
            onEdit: () => inspector.onOpenEditor(inspector.row.noteId),
            lookup: inspector.lookup,
            onLookupClosed: inspector.onLookupClosed,
          ),
        ),
        if (sentence != null || clip != null)
          FushiCard(
            key: const ValueKey<String>('srs-browse-context'),
            pressScale: false,
            child: Row(
              spacing: tokens.spacing.gap,
              children: <Widget>[
                if (clip != null)
                  FushiPressScale(
                    child: FushiIconButton(
                      key: const ValueKey<String>('srs-browse-play-clip'),
                      icon: FushiIcons.volumeUp,
                      tooltip: t.srs_browse_source_play,
                      onTap: () => srsRunLogged(
                        'SrsBrowse.playClip',
                        () => _play(ref, clip!),
                      ),
                    ),
                  ),
                if (sentence != null)
                  Expanded(
                    child: Text.rich(
                      _highlight(
                        sentence,
                        term,
                        context.fushiType.bodyLarge,
                        accent,
                      ),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  /// 例句里被挖的词高亮（按原文相等匹配，不做任何读音推断）。
  static TextSpan _highlight(
    String text,
    String term,
    TextStyle style,
    Color accent,
  ) {
    if (term.isEmpty || !text.contains(term)) {
      return TextSpan(text: text, style: style);
    }
    final List<String> parts = text.split(term);
    return TextSpan(
      style: style,
      children: <InlineSpan>[
        for (int i = 0; i < parts.length; i++) ...<InlineSpan>[
          TextSpan(text: parts[i]),
          if (i < parts.length - 1)
            TextSpan(
              text: term,
              style: TextStyle(color: accent, fontWeight: FontWeight.w700),
            ),
        ],
      ],
    );
  }
}

// ---------------------------------------------------------------- 编辑

class _EditTab extends ConsumerStatefulWidget {
  const _EditTab({
    super.key,
    required this.detail,
    required this.onSaveField,
    required this.onSaveTags,
    required this.onOpenEditor,
  });

  final SrsCardDetail detail;
  final SrsBrowseSaveField onSaveField;
  final SrsBrowseSaveTags onSaveTags;
  final void Function(String noteId) onOpenEditor;

  @override
  ConsumerState<_EditTab> createState() => _EditTabState();
}

class _EditTabState extends ConsumerState<_EditTab> {
  final Map<String, SrsFieldModel> _models = <String, SrsFieldModel>{};

  /// 每个字段最近一次落库（或载入）的值：外部重读时只重置没在改的字段。
  final Map<String, String> _saved = <String, String>{};
  final Map<String, Timer> _pending = <String, Timer>{};
  late final TextEditingController _tags = TextEditingController(
    text: widget.detail.note.tags.join(' '),
  );

  /// 标签最近一次落库（或载入）的值：与字段同一套生命周期（失焦 / 回车 / 关掉时落库，外部重读时没在改才同步）。
  late List<String> _savedTags = _normalTags(widget.detail.note.tags);
  bool _justSaved = false;

  bool get _tagsDirty => !_sameTags(srsParseTags(_tags.text), _savedTags);

  /// 笔记上的标签按输入框的解析规则规整（去重同 [srsParseTags]），比较才与输入框同口径。
  static List<String> _normalTags(List<String> tags) =>
      srsParseTags(tags.join(' '));

  static bool _sameTags(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  void initState() {
    super.initState();
    for (final SrsFieldDef f in widget.detail.noteType.fields) {
      final String v = widget.detail.note.field(f.id);
      _saved[f.id] = v;
      _models[f.id] = SrsFieldModel(v)..addListener(() => _schedule(f));
    }
  }

  @override
  void didUpdateWidget(_EditTab old) {
    super.didUpdateWidget(old);
    // 只在库里读回了新数据时对账，且只认库这一侧真的变了的格子（反馈 a0lR-BHuJU）。
    //
    // 以前每次父级重建都拿 `widget.detail` 和「最近一次落库的值」比：停笔 800 ms 自动保存一开始就把
    // [_saved] 改成新值，而检查器在新数据读回之前会先带着旧的 detail 重建一次（写入后浏览页 revision +1、
    // setState），旧值 ≠ 新的 [_saved] 被当成「别处改了」，[SrsFieldModel.reset] 把字段换回旧值、编辑器按
    // generation 整块重建——输入框失焦、光标丢失、刚打的字被换掉，等读回新值又换一次。
    // 现在：detail 没换（同一份数据的重建）就什么都不做；换了也只看库里这一格相对上一份 detail 变没变，
    // 变成的正是自己刚存进去的值（自己保存的回声）不算外部修改。
    if (identical(old.detail, widget.detail)) return;
    // 同一条笔记被别处写了（批量操作 / 撤销）：没在改的字段换成新值。
    for (final SrsFieldDef f in widget.detail.noteType.fields) {
      final String v = widget.detail.note.field(f.id);
      if (v == old.detail.note.field(f.id) || v == _saved[f.id]) continue;
      final SrsFieldModel? m = _models[f.id];
      if (m == null || _pending.containsKey(f.id)) continue;
      if (m.value == _saved[f.id]) {
        _saved[f.id] = v;
        m.reset(v);
      }
    }
    // 标签同理：库里的标签变了、不是自己刚存的、这边也没有未保存的改动时换成新值。
    final List<String> tags = _normalTags(widget.detail.note.tags);
    if (!_sameTags(tags, _normalTags(old.detail.note.tags)) &&
        !_sameTags(tags, _savedTags) &&
        !_tagsDirty) {
      _savedTags = tags;
      _tags.text = tags.join(' ');
    }
  }

  @override
  void dispose() {
    // 关掉前把停笔前的改动落库（不丢字）。
    for (final MapEntry<String, Timer> e in _pending.entries) {
      e.value.cancel();
      final SrsFieldDef? f = widget.detail.noteType.fields
          .where((SrsFieldDef x) => x.id == e.key)
          .firstOrNull;
      if (f != null) unawaited(_save(f));
    }
    // [_saveTags] 在第一个 await 之前就读完了输入框，随后释放控制器不影响落库。
    if (_tagsDirty) unawaited(_saveTags());
    for (final SrsFieldModel m in _models.values) {
      m.dispose();
    }
    _tags.dispose();
    super.dispose();
  }

  void _schedule(SrsFieldDef f) {
    _pending[f.id]?.cancel();
    _pending[f.id] = Timer(const Duration(milliseconds: 800), () {
      _pending.remove(f.id);
      unawaited(_save(f));
    });
  }

  Future<void> _save(SrsFieldDef f) async {
    final String value = _models[f.id]!.value;
    if (value == _saved[f.id]) return;
    _saved[f.id] = value;
    try {
      await widget.onSaveField(widget.detail.note.id, f.name, value);
      if (mounted) setState(() => _justSaved = true);
    } catch (e, stack) {
      ErrorLogService.instance.log('SrsBrowse.inlineEdit', e, stack);
      FushiToast.show(
        msg: srsActionFailedText(e),
        severity: ToastSeverity.error,
      );
    }
  }

  Future<void> _saveTags() async {
    final List<String> after = srsParseTags(_tags.text);
    final List<String> before = _savedTags;
    if (_sameTags(after, before)) return;
    _savedTags = after;
    try {
      await widget.onSaveTags(widget.detail.note.id, before, after);
      if (mounted) setState(() => _justSaved = true);
    } catch (e, stack) {
      ErrorLogService.instance.log('SrsBrowse.inlineTags', e, stack);
      // 没写进去：仍算未保存，下次失焦 / 回车再写。
      if (_sameTags(_savedTags, after)) _savedTags = before;
      FushiToast.show(
        msg: srsActionFailedText(e),
        severity: ToastSeverity.error,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final SrsNoteTypeView type = widget.detail.noteType;
    final bool builtin = type.builtinKey == kSrsBuiltinFushiCardKey;
    final List<SrsFieldDef> fields = type.fields;
    // 字段坐在一张卡上（BUG-5920），与完整编辑页（字段在 FushiCard 里）、预览页签（卡面）、
    // 历史页签（卡片）同一层级：直接压在页底上时，字段名、提示小字与半透明输入框底
    // 都透出用户的自定义背景图，看不清。卡底走 FushiCard（MD3 分组色 / Apple 分组面），
    // 裁圆角，滚动内容不越出卡边。
    return FushiCard(
      key: const ValueKey<String>('srs-browse-edit-panel'),
      padding: EdgeInsets.zero,
      pressScale: false,
      child: FushiEntranceScope(
        replayKey: widget.detail.note.id,
        child: _buildFields(context, tokens, type, builtin, fields),
      ),
    );
  }

  Widget _buildFields(
    BuildContext context,
    FushiDesignTokens tokens,
    SrsNoteTypeView type,
    bool builtin,
    List<SrsFieldDef> fields,
  ) {
    return ListView.builder(
      key: const ValueKey<String>('srs-browse-edit-fields'),
      padding: EdgeInsets.all(tokens.spacing.card),
      itemCount: fields.length + 2,
      itemBuilder: fushiStaggeredItemBuilder((BuildContext context, int i) {
        if (i == fields.length) {
          return Padding(
            padding: EdgeInsets.only(top: tokens.spacing.gap),
            child: Focus(
              canRequestFocus: false,
              skipTraversal: true,
              onFocusChange: (bool focused) {
                if (!focused) unawaited(_saveTags());
              },
              child: FushiTextField(
                key: const ValueKey<String>('srs-browse-edit-tags'),
                controller: _tags,
                labelText: t.srs_browse_edit_tags,
                hintText: t.srs_note_tags_hint,
                onSubmitted: (_) => unawaited(_saveTags()),
              ),
            ),
          );
        }
        if (i == fields.length + 1) {
          return Padding(
            padding: EdgeInsets.only(top: tokens.spacing.gap),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: AnimatedOpacity(
                    opacity: _justSaved ? 1 : 0,
                    duration: fushiMotionDuration(context, FushiMotion.short),
                    child: Text(
                      t.srs_browse_edit_saved,
                      style: context.fushiType.bodySmall,
                    ),
                  ),
                ),
                FushiTextButton(
                  key: const ValueKey<String>('srs-browse-edit-full'),
                  onPressed: () => widget.onOpenEditor(widget.detail.note.id),
                  child: Text(t.srs_browse_edit_full),
                ),
              ],
            ),
          );
        }
        final SrsFieldDef f = fields[i];
        return Padding(
          padding: EdgeInsets.only(bottom: tokens.spacing.gap),
          child: Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onFocusChange: (bool focused) {
              if (!focused && _pending.containsKey(f.id)) {
                _pending.remove(f.id)?.cancel();
                unawaited(_save(f));
              }
            },
            child: SrsFieldEditor(
              key: ValueKey<String>('srs-browse-field-${f.name}'),
              name: f.name,
              model: _models[f.id]!,
              // 与编辑页同一个字段 AI 键（BUG-5470）：结果换进模型后照常停笔自动保存，经浏览页写入压进撤销栈。
              headerActions: srsFieldAiHeaderActions(
                this.context,
                moduleVisibility: ref.watch(
                  appProvider.select((AppModel app) => app.moduleVisibility),
                ),
                prefs: ref.watch(preferencesRepositoryProvider),
                logTag: 'SrsBrowse.inlineFieldAi',
                noteType: type,
                field: f,
                model: () => _models[f.id],
                valuesById: () => <String, String>{
                  for (final MapEntry<String, SrsFieldModel> e
                      in _models.entries)
                    e.key: e.value.value,
                },
              ),
              speechSources: srsSpeechSourcesOf<SrsFieldModel>(
                f.name,
                <({String name, SrsFieldModel value})>[
                  for (final SrsFieldDef g in fields)
                    (name: g.name, value: _models[g.id]!),
                ],
              ),
              toggle:
                  builtin &&
                  kFushiCardSwitchFields.contains(
                    FushiCardFields.canonical(f.name),
                  ),
              css: type.css,
              fushiCard: builtin,
            ),
          ),
        );
      }),
    );
  }
}

// ---------------------------------------------------------------- 历史

/// 曲线上的一段：某次复习后的记忆状态从 [fromMs] 起，到 [toMs] 止。
typedef _CurveSegment = ({int fromMs, int toMs, SrsMemory memory});

/// 一张卡的保持率预测曲线采样：按复习记录分段（每段用那次复习后的记忆状态），最后一段延到此刻之后
/// [futureDays] 天。可提取度一次批量算（[srsRetrievabilityBatch]）。没有记忆状态返回空表。
List<({int atMs, double r})> srsBrowseRetentionCurve({
  required FsrsEngine engine,
  required SrsAlgorithm algorithm,
  required List<double> params,
  required List<SrsReviewLog> logs,
  required int nowMs,
  required double futureDays,
  int samplesPerSegment = 24,
}) {
  final List<({int at, SrsMemory memory})> points =
      <({int at, SrsMemory memory})>[
        for (final SrsReviewLog l in logs)
          if (l.isRatingReview && l.result?.memory != null)
            (at: l.occurredAt, memory: l.result!.memory!),
      ]..sort((a, b) => a.at.compareTo(b.at));
  if (points.isEmpty) return const <({int atMs, double r})>[];
  final int end = nowMs + (futureDays * Duration.millisecondsPerDay).round();
  final List<_CurveSegment> segments = <_CurveSegment>[
    for (int i = 0; i < points.length; i++)
      (
        fromMs: points[i].at,
        toMs: i + 1 < points.length
            ? points[i + 1].at
            : math.max(end, points[i].at + 1),
        memory: points[i].memory,
      ),
  ];
  final List<int> at = <int>[];
  final List<SrsMemory> memories = <SrsMemory>[];
  final List<double> elapsed = <double>[];
  for (final _CurveSegment s in segments) {
    for (int k = 0; k <= samplesPerSegment; k++) {
      final int ms =
          s.fromMs + ((s.toMs - s.fromMs) * k / samplesPerSegment).round();
      at.add(ms);
      memories.add(s.memory);
      elapsed.add((ms - s.fromMs) / Duration.millisecondsPerDay);
    }
  }
  final List<double> r = srsRetrievabilityBatch(
    engine,
    algorithm: algorithm,
    params: params,
    memories: memories,
    elapsedDays: elapsed,
  );
  return <({int atMs, double r})>[
    for (int i = 0; i < at.length; i++) (atMs: at[i], r: r[i].clamp(0, 1)),
  ];
}

/// 「历史」页曲线从此刻往后画几天：间隔的 1.5 倍，至少 7 天。按 RWKV 回忆率排队的卡没有间隔（[SrsBrowseRow.intervalDays]
/// 为 null），改按离上次作答的天数；没复习过的卡按 1 天。
double srsBrowseCurveFutureDays({
  required SrsBrowseRow row,
  required int nowMs,
}) {
  final int? lastReviewAt = row.lastReviewAt;
  final int interval =
      row.intervalDays ??
      (lastReviewAt == null
          ? 1
          : math.max(1, (nowMs - lastReviewAt) ~/ Duration.millisecondsPerDay));
  return math.max(7, interval * 1.5);
}

/// 按 RWKV 回忆率排队的卡（[SrsBrowseRow.due] 是 [SrsBrowseDueByRecall]）的保持率曲线：上次作答 → 此刻之后
/// [futureDays] 天，等分 [samples] 段取 RWKV 回忆率（[SrsCollection.instantRecallAt]）。RWKV 的模型状态是最后一次
/// 作答之后的，更早几次复习之间的那几段画不出来，只画最后一段。不按 RWKV 排队、没复习过、打不了分时 null（调用方
/// 照旧画 FSRS 曲线 [srsBrowseRetentionCurve]）。
Future<List<({int atMs, double r})>?> srsBrowseRwkvCurve({
  required SrsCollection store,
  required SrsBrowseRow row,
  required int nowMs,
  required double futureDays,
  int samples = 48,
}) async {
  if (row.due is! SrsBrowseDueByRecall) return null;
  final int? from = row.lastReviewAt;
  if (from == null) return null;
  final int end = nowMs + (futureDays * Duration.millisecondsPerDay).round();
  if (end <= from) return null;
  final List<int> at = <int>[
    for (int k = 0; k <= samples; k++)
      from + ((end - from) * k / samples).round(),
  ];
  final List<double>? r = await store.instantRecallAt(row.cardId, at);
  if (r == null || r.length != at.length) return null;
  return <({int atMs, double r})>[
    for (int i = 0; i < at.length; i++)
      (atMs: at[i], r: r[i].clamp(0, 1).toDouble()),
  ];
}

class _HistoryData {
  const _HistoryData({
    required this.logs,
    required this.curve,
    required this.target,
    required this.nowMs,
  });

  final List<SrsReviewLog> logs;
  final List<({int atMs, double r})> curve;
  final double target;
  final int nowMs;
}

class _HistoryTab extends ConsumerStatefulWidget {
  const _HistoryTab({
    super.key,
    required this.row,
    required this.detail,
    required this.revision,
  });

  final SrsBrowseRow row;
  final SrsCardDetail detail;
  final int revision;

  @override
  ConsumerState<_HistoryTab> createState() => _HistoryTabState();
}

class _HistoryTabState extends ConsumerState<_HistoryTab> {
  _HistoryData? _data;

  /// 读复习历史失败：页签显示错误态 + 重试（不是空白曲线 + 未处理异常）。
  Object? _loadError;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(_HistoryTab old) {
    super.didUpdateWidget(old);
    if (old.revision != widget.revision) unawaited(_load());
  }

  Future<void> _load() async {
    try {
      await _read();
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('SrsBrowseInspector.history', e, stack);
      if (mounted) setState(() => _loadError = e);
    }
  }

  void _retryLoad() {
    retrySrsStoreOpen(ref);
    setState(() => _loadError = null);
    unawaited(_load());
  }

  Future<void> _read() async {
    final SrsCollection? store = await readSrsCollection(ref);
    if (store == null) return;
    final SrsCardHistory history = await store.history(widget.detail.card.id);
    final SrsDeckTree tree = await store.deckTree();
    final (int nowMs, _) = store.now();
    final String deck = tree.effectiveDeckOf(
      widget.detail.card.deckId,
      fallback: store.defaultDeckId,
    );
    final SrsSchedulingConfig config = tree[deck] == null
        ? const SrsSchedulingConfig()
        : tree.schedulingConfig(deck);
    final FsrsEngine engine = store.engine;
    final SrsAlgorithm alg = config.algorithm.memoryAlgorithm;
    final List<SrsReviewLog> logs = history.effective;
    final double futureDays = srsBrowseCurveFutureDays(
      row: widget.row,
      nowMs: nowMs,
    );
    // 按 RWKV 回忆率排队的卡画 RWKV 的回忆率（决定它出不出的那个数）；画不了时照旧 FSRS 曲线。
    final List<({int atMs, double r})> curve =
        await srsBrowseRwkvCurve(
          store: store,
          row: widget.row,
          nowMs: nowMs,
          futureDays: futureDays,
        ) ??
        srsBrowseRetentionCurve(
          engine: engine,
          algorithm: alg,
          params: config.params.length == alg.paramCount
              ? config.params
              : engine.defaultParams(alg),
          logs: logs,
          nowMs: nowMs,
          futureDays: futureDays,
        );
    if (!mounted) return;
    setState(() {
      _loadError = null;
      _data = _HistoryData(
        logs: <SrsReviewLog>[
          for (final SrsReviewLog l in logs.reversed)
            if (l.kind == SrsLogKind.review) l,
        ],
        curve: curve,
        target: config.desiredRetention,
        nowMs: nowMs,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final Object? loadError = _loadError;
    if (loadError != null) {
      return SrsLoadErrorView(
        error: loadError,
        retryKey: const ValueKey<String>('srs-browse-history-load-retry'),
        onRetry: _retryLoad,
      );
    }
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final SrsBrowseRow row = widget.row;
    final _HistoryData? data = _data;
    final double? retention = row.retention;
    final double? difficulty = row.difficulty;
    final List<(String, String)> stats = <(String, String)>[
      (t.srs_browse_history_next, srsBrowseDueText(row)),
      (
        t.srs_browse_history_retention,
        retention == null ? '—' : srsBrowsePercent(retention),
      ),
      (
        t.srs_browse_history_interval,
        '${row.intervalDays == null ? '—' : t.srs_browse_history_days(n: row.intervalDays!)}'
            ' · ${difficulty == null ? '—' : difficulty.toStringAsFixed(1)}',
      ),
      (t.srs_browse_history_reviews, '${row.reps} · ${row.lapses}'),
    ];
    final Color muted = FushiRoleColors.of(context).secondaryLabel;
    final List<Widget> children = <Widget>[
      LayoutBuilder(
        builder: (BuildContext context, BoxConstraints c) {
          final int perRow = c.maxWidth >= 420 ? 4 : 2;
          final double w =
              (c.maxWidth - tokens.spacing.gap * (perRow - 1)) / perRow;
          return Wrap(
            spacing: tokens.spacing.gap,
            runSpacing: tokens.spacing.gap,
            children: <Widget>[
              for (final (String label, String value) in stats)
                SizedBox(
                  width: w,
                  child: FushiCard(
                    pressScale: false,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 4,
                      children: <Widget>[
                        Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.fushiType.labelMedium.copyWith(
                            color: muted,
                          ),
                        ),
                        Text(
                          value,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.fushiType.titleMediumEmphasized,
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          );
        },
      ),
      if (data != null && data.curve.length > 1)
        FushiCard(
          key: const ValueKey<String>('srs-browse-retention-curve'),
          pressScale: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: tokens.spacing.gap,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      t.srs_browse_history_curve,
                      style: context.fushiType.titleSmall,
                    ),
                  ),
                  Text(
                    t.srs_browse_history_target(
                      p: srsBrowsePercent(data.target),
                    ),
                    style: context.fushiType.labelMedium.copyWith(color: muted),
                  ),
                ],
              ),
              SizedBox(
                height: 120,
                child: TweenAnimationBuilder<double>(
                  tween: Tween<double>(begin: 0, end: 1),
                  duration: fushiMotionDuration(context, FushiMotion.long),
                  curve: FushiMotion.enter,
                  builder: (BuildContext context, double p, Widget? _) =>
                      CustomPaint(
                        painter: _CurvePainter(
                          curve: data.curve,
                          target: data.target,
                          nowMs: data.nowMs,
                          progress: p,
                          line: FushiRoleColors.of(context).accent,
                          guide: muted.withValues(alpha: 0.4),
                        ),
                      ),
                ),
              ),
            ],
          ),
        ),
      // 直接压在页底上的说明小字：自定义背景图时垫毛玻璃底（BUG-5920）。
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: FushiBackdropFrost(
          key: const ValueKey<String>('srs-browse-history-added'),
          child: Text(
            t.srs_browse_history_added(
              date: MaterialLocalizations.of(context).formatShortDate(
                DateTime.fromMillisecondsSinceEpoch(row.addedAt),
              ),
            ),
            style: context.fushiType.bodySmall.copyWith(color: muted),
          ),
        ),
      ),
      if (data != null && data.logs.isEmpty)
        FushiPlaceholderMessage(
          icon: FushiIcons.history,
          message: t.srs_browse_history_empty,
        ),
    ];
    // 逐次评分记录读作一个分组列表（MD3 分段卡 / Apple inset grouped），与上面
    // 四格、曲线同为卡面，不再是直接压在页底（背景图）上的裸行（BUG-5920）；仍按行懒建。
    final List<SrsReviewLog> logs = data?.logs ?? const <SrsReviewLog>[];
    return FushiEntranceScope(
      replayKey: widget.detail.card.id,
      child: ListView.builder(
        key: const ValueKey<String>('srs-browse-history'),
        itemCount: children.length + logs.length,
        itemBuilder: fushiStaggeredItemBuilder((BuildContext context, int i) {
          if (i < children.length) {
            return Padding(
              padding: EdgeInsets.only(bottom: tokens.spacing.gap),
              child: children[i],
            );
          }
          final int j = i - children.length;
          return FushiGroupedListItem(
            key: ValueKey<String>('srs-browse-history-log-$j'),
            index: j,
            count: logs.length,
            child: _LogRow(log: logs[j]),
          );
        }),
      ),
    );
  }
}

class _LogRow extends StatelessWidget {
  const _LogRow({required this.log});

  final SrsReviewLog log;

  @override
  Widget build(BuildContext context) {
    final int? rating = log.rating;
    final String grade = switch (rating) {
      1 => t.srs_rating_again,
      2 => t.srs_rating_hard,
      3 => t.srs_rating_good,
      4 => t.srs_rating_easy,
      _ => '—',
    };
    final FushiTagTone tone = switch (rating) {
      1 => FushiTagTone.error,
      2 => FushiTagTone.warning,
      3 => FushiTagTone.success,
      4 => FushiTagTone.accent,
      _ => FushiTagTone.neutral,
    };
    final String type = switch (log.reviewType) {
      SrsReviewType.learn => t.srs_browse_history_learn,
      SrsReviewType.review => t.srs_browse_history_review,
      SrsReviewType.relearn => t.srs_browse_history_relearn,
      _ => t.srs_browse_history_other,
    };
    final int? days = log.result?.scheduledDays;
    final DateTime at = DateTime.fromMillisecondsSinceEpoch(log.occurredAt);
    return FushiListItem(
      density: FushiListDensity.compact,
      leading: FushiTag(text: grade, tone: tone, dense: true),
      title: Text(
        <String>[
          MaterialLocalizations.of(context).formatShortMonthDay(at),
          type,
          if (days != null && days > 0) t.srs_browse_history_days(n: days),
        ].join(' · '),
      ),
      trailing: srsCountedAnswerMs(log) > 0
          ? Text(
              t.srs_browse_history_seconds(
                n: (srsCountedAnswerMs(log) / 1000).round(),
              ),
            )
          : null,
    );
  }
}

class _CurvePainter extends CustomPainter {
  _CurvePainter({
    required this.curve,
    required this.target,
    required this.nowMs,
    required this.progress,
    required this.line,
    required this.guide,
  });

  final List<({int atMs, double r})> curve;
  final double target;
  final int nowMs;
  final double progress;
  final Color line;
  final Color guide;

  @override
  void paint(Canvas canvas, Size size) {
    final int t0 = curve.first.atMs;
    final int t1 = curve.last.atMs;
    final double span = math.max(1, t1 - t0).toDouble();
    Offset pos(int at, double r) =>
        Offset((at - t0) / span * size.width, (1 - r) * size.height);
    final Paint guidePaint = Paint()
      ..color = guide
      ..strokeWidth = 1;
    final double ty = (1 - target) * size.height;
    for (double x = 0; x < size.width; x += 8) {
      canvas.drawLine(Offset(x, ty), Offset(x + 4, ty), guidePaint);
    }
    if (nowMs > t0 && nowMs < t1) {
      final double nx = (nowMs - t0) / span * size.width;
      canvas.drawLine(Offset(nx, 0), Offset(nx, size.height), guidePaint);
    }
    final int n = math.max(2, (curve.length * progress).round());
    final Path path = Path()
      ..moveTo(
        pos(curve[0].atMs, curve[0].r).dx,
        pos(curve[0].atMs, curve[0].r).dy,
      );
    for (int i = 1; i < n && i < curve.length; i++) {
      final Offset p = pos(curve[i].atMs, curve[i].r);
      path.lineTo(p.dx, p.dy);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = line
        ..strokeWidth = 2
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_CurvePainter old) =>
      old.progress != progress ||
      old.curve != curve ||
      old.line != line ||
      old.target != target;
}

// ---------------------------------------------------------------- 手机详情页

/// 手机上点卡片进的全屏详情页：同三页，左右切换上一张 / 下一张（行按页向原生会话取）。
class SrsBrowseDetailPage extends ConsumerStatefulWidget {
  const SrsBrowseDetailPage({
    super.key,
    required this.result,
    required this.initialIndex,
    required this.onSaveField,
    required this.onSaveTags,
    required this.onOpenEditor,
    required this.actionsFor,
    required this.revision,
  });

  final SrsBrowseResult result;
  final int initialIndex;
  final SrsBrowseSaveField onSaveField;
  final SrsBrowseSaveTags onSaveTags;
  final Future<void> Function(String noteId) onOpenEditor;

  /// 第 i 行的底部动作（暂停 / 旗标 / 更多）。
  final SrsBrowseInspectorActions Function(SrsBrowseRow row) actionsFor;

  /// 浏览页写入后递增（这里据此重读卡面 / 历史）。
  final ValueListenable<int> revision;

  @override
  ConsumerState<SrsBrowseDetailPage> createState() =>
      _SrsBrowseDetailPageState();
}

class _SrsBrowseDetailPageState extends ConsumerState<SrsBrowseDetailPage>
    with StateResourceScope<SrsBrowseDetailPage> {
  final FocusNode _focusNode = FocusNode(debugLabel: 'srs-browse-detail');
  late final PageFocusOwnership _focusOwnership = PageFocusOwnership(
    node: _focusNode,
    canOwn: (FocusReclaimCause cause) =>
        mounted && (ModalRoute.of(context)?.isCurrent ?? false),
  );
  late int _index = widget.initialIndex.clamp(0, widget.result.length - 1);
  final SrsCardLookupController _lookupCtl = SrsCardLookupController();
  bool _showAnswer = false;
  SrsBrowseInspectorTab _tab = SrsBrowseInspectorTab.preview;

  @override
  void initState() {
    super.initState();
    listenTo(widget.revision, _onRevision);
  }

  @override
  void dispose() {
    _lookupCtl.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _onRevision() {
    if (mounted) setState(() {});
  }

  void _go(int delta) {
    final int next = _index + delta;
    if (next < 0 || next >= widget.result.length) return;
    setState(() {
      _index = next;
      _showAnswer = false;
    });
    if (widget.result.rowAt(next) == null) {
      srsRunLogged('SrsBrowseDetail.rows', () async {
        await widget.result.ensure(next, next + 1);
        if (mounted) setState(() {});
      });
    }
  }

  void _command(SrsPreviewCommand c) {
    switch (c) {
      case SrsPreviewCommand.flip:
        setState(() => _showAnswer = !_showAnswer);
      case SrsPreviewCommand.previous:
        _go(-1);
      case SrsPreviewCommand.next:
        _go(1);
      case SrsPreviewCommand.undo:
        break;
      case SrsPreviewCommand.escape:
        unawaited(Navigator.of(context).maybePop());
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final KeyEventResult? lookup = _lookupCtl.guardKey(event);
    if (lookup != null) return lookup;
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    // 焦点在页签 / 上一张下一张这类可激活子控件上：确认键归它，不当「翻面」吞掉。
    if (focusedDescendantClaimsActivation(node, event.logicalKey)) {
      return KeyEventResult.ignored;
    }
    if (FocusManager.instance.primaryFocus?.context
            ?.findAncestorStateOfType<EditableTextState>() !=
        null) {
      return KeyEventResult.ignored;
    }
    final HardwareKeyboard kb = HardwareKeyboard.instance;
    if (kb.isControlPressed || kb.isMetaPressed || kb.isAltPressed) {
      return KeyEventResult.ignored;
    }
    final SrsPreviewCommand? c = switch (event.logicalKey) {
      LogicalKeyboardKey.space ||
      LogicalKeyboardKey.enter ||
      LogicalKeyboardKey.numpadEnter ||
      LogicalKeyboardKey.gameButtonA => SrsPreviewCommand.flip,
      LogicalKeyboardKey.arrowLeft => SrsPreviewCommand.previous,
      LogicalKeyboardKey.arrowRight => SrsPreviewCommand.next,
      _ => null,
    };
    if (c == null) return KeyEventResult.ignored;
    _command(c);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final SrsBrowseRow? item = widget.result.rowAt(_index);
    final String title = item == null || item.sortText.isEmpty
        ? t.srs_browse_preview
        : item.sortText;
    final String position = '${_index + 1} / ${widget.result.length}';
    final NavigatorState? navigator = Navigator.maybeOf(context);
    final List<FushiToolbarItem> nav = <FushiToolbarItem>[
      FushiToolbarItem(
        key: const ValueKey<String>('srs-detail-prev'),
        icon: FushiIcons.chevronLeft,
        label: t.srs_browse_preview_prev,
        onPressed: _index > 0 ? () => _go(-1) : null,
      ),
      FushiToolbarItem(
        key: const ValueKey<String>('srs-detail-next'),
        icon: FushiIcons.chevronRight,
        label: t.srs_browse_preview_next,
        onPressed: _index < widget.result.length - 1 ? () => _go(1) : null,
      ),
    ];
    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: _onKey,
      child: FushiPageScaffold(
        title: title,
        subtitle: position,
        masthead: true,
        // Apple 必然是重设计外壳（墨水屏强制 M3E），所以只判外壳形态。
        actions: shellRedesignActive(context)
            ? <Widget>[
                for (final FushiToolbarItem i in nav)
                  FushiIconButton(
                    key: i.key,
                    icon: i.icon,
                    tooltip: i.label,
                    enabled: i.onPressed != null,
                    onTap: i.onPressed,
                  ),
              ]
            : const <Widget>[],
        materialHeader: Padding(
          padding: EdgeInsets.fromLTRB(
            tokens.spacing.page,
            tokens.spacing.gap,
            tokens.spacing.page,
            tokens.spacing.gap,
          ),
          child: FushiFloatingTopBar(
            title: title,
            subtitle: position,
            leading: <FushiToolbarItem>[
              if (navigator != null && navigator.canPop())
                FushiToolbarItem(
                  icon: FushiIcons.back,
                  label: MaterialLocalizations.of(context).backButtonTooltip,
                  onPressed: () => unawaited(navigator.maybePop()),
                ),
            ],
            actions: <List<FushiToolbarItem>>[nav],
          ),
        ),
        body: SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              tokens.spacing.page,
              tokens.spacing.gap,
              tokens.spacing.page,
              tokens.spacing.gap,
            ),
            child: item == null
                ? const FushiLoadingView()
                : SrsBrowseInspector(
                    row: item,
                    revision: widget.revision.value,
                    tab: _tab,
                    onTabChanged: (SrsBrowseInspectorTab v) =>
                        setState(() => _tab = v),
                    showAnswer: _showAnswer,
                    position: position,
                    hasPrevious: _index > 0,
                    hasNext: _index < widget.result.length - 1,
                    onCommand: _command,
                    onSaveField: widget.onSaveField,
                    onSaveTags: widget.onSaveTags,
                    onOpenEditor: (String noteId) => srsRunLogged(
                      'SrsBrowseDetail.edit',
                      () => _focusOwnership.guardOverlay(
                        () => widget.onOpenEditor(noteId),
                      ),
                    ),
                    actions: widget.actionsFor(item),
                    lookup: _lookupCtl,
                    onLookupClosed: () => _focusOwnership.reclaim(
                      FocusReclaimCause.overlayClosed,
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}
