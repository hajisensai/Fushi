/// 「朗读声音」页的版面：声音列表（行首单选 = 设为使用中、行尾删除）+ 添加声音
/// + 缓存入口，按**可用宽度**分两形态（不按平台）：
/// - 宽（≥ [kTtsWideMinWidth]）：与制作台同一副双栏骨架 [TtsTwoPaneLayout]，左侧
///   侧栏列声音（选中项 pill 高亮），右侧直接是选中声音的编辑内容；缓存常驻侧栏底部。
/// - 窄：一条分组列表，点行推进该声音的编辑页。
///
/// 纯 widget：不读 AppModel / Riverpod，页面把声音数据、详情构建与回调交进来，
/// 单测可直接挂。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/audiobook/tts/tts_two_pane_layout.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_choice.dart';
import 'package:fushi/src/settings/settings_schema_widgets.dart'
    show SettingsSectionFooter;
import 'package:fushi/src/utils/components/batch_action_bar.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_choice_search.dart';
import 'package:fushi/src/utils/components/fushi_search.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';

/// 列表里一个声音的展示数据。
@immutable
class TtsVoiceListEntry {
  const TtsVoiceListEntry({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.icon,
    this.incomplete = false,
    this.searchTerms = const <String>[],
    this.group = '',
  });

  final String id;
  final String title;

  /// 一行说明（大类 · 引擎）。
  final String subtitle;
  final IconData icon;

  /// 配置不完整 / 引擎在本平台不可用：说明行后追加警示色的「未完成」。
  final bool incomplete;

  /// 除 [title] 外还能搜到它的词（引擎名）。
  final List<String> searchTerms;

  /// 所属分组；空串 = 未分组。
  final String group;
}

/// 删除声音前的确认（列表行与编辑页共用）。返回 true = 确认删除。
Future<bool> confirmTtsVoiceDelete(BuildContext context, String name) =>
    showFushiConfirmDialog(
      context: context,
      title: name,
      icon: FushiIcons.delete,
      confirmLabel: t.audiobook_tts_voice_delete,
      destructive: true,
    );

/// 一次删 [count] 个声音前的确认。
Future<bool> confirmTtsVoicesDelete(BuildContext context, int count) =>
    showFushiConfirmDialog(
      context: context,
      title: t.audiobook_tts_voice_delete_confirm_count(n: count),
      icon: FushiIcons.delete,
      confirmLabel: t.audiobook_tts_voice_delete_selected,
      destructive: true,
    );

/// 宽形态下右侧实际显示的声音：[selectedId] 不在列表里时退回使用中的声音，再退回
/// 第一个；列表为空返回 null。
String? resolveTtsVoiceSelection(
  List<TtsVoiceListEntry> voices, {
  required String? selectedId,
  required String? activeId,
}) {
  bool has(String? id) =>
      id != null && voices.any((TtsVoiceListEntry v) => v.id == id);
  if (has(selectedId)) return selectedId;
  if (has(activeId)) return activeId;
  return voices.isEmpty ? null : voices.first.id;
}

class TtsVoiceListLayout extends StatefulWidget {
  const TtsVoiceListLayout({
    required this.voices,
    required this.activeId,
    required this.selectedId,
    required this.onSelect,
    required this.onOpen,
    required this.onUse,
    required this.onDelete,
    required this.onMoveToGroup,
    required this.onAdd,
    required this.detailBuilder,
    required this.onClearCache,
    this.suggestedGroups = const <String>[],
    this.onGroupByName,
    this.cacheSubtitle,
    this.scrollController,
    super.key,
  });

  final List<TtsVoiceListEntry> voices;

  /// 使用中的声音（行首单选的选中项）。
  final String? activeId;

  /// 宽形态右侧显示的声音（见 [resolveTtsVoiceSelection]）。
  final String? selectedId;

  /// 宽形态点行：在右侧显示该声音。
  final ValueChanged<String> onSelect;

  /// 窄形态点行：推进该声音的编辑页。
  final ValueChanged<String> onOpen;

  /// 行首单选：设为使用中。
  final ValueChanged<String> onUse;

  /// 删除（已确认过）：行尾删一个，或多选后一起删。
  final ValueChanged<Set<String>> onDelete;

  /// 多选后「移到分组」；返回 false = 用户取消（留在多选里）。
  final Future<bool> Function(Set<String> ids) onMoveToGroup;

  /// 能按名字自动分出来的组；非空时列表开头出「按名字分组」。
  final List<String> suggestedGroups;
  final VoidCallback? onGroupByName;

  /// 「添加声音」；参数是当前是否双栏（双栏下新声音直接在右侧编辑，不推页）。
  final ValueChanged<bool> onAdd;

  /// 宽形态右侧的声音编辑内容（自带滚动视图）。
  final Widget Function(BuildContext context, String id) detailBuilder;

  /// 缓存大小说明；null = 还没量出来。
  final String? cacheSubtitle;

  /// 清空缓存；null = 没有缓存可清（行置灰）。
  final VoidCallback? onClearCache;

  /// 窄形态列表的滚动控制器（交给设置页壳做页头收展）。
  final ScrollController? scrollController;

  @override
  State<TtsVoiceListLayout> createState() => _TtsVoiceListLayoutState();
}

class _TtsVoiceListLayoutState extends State<TtsVoiceListLayout> {
  final TextEditingController _search = TextEditingController();
  String _query = '';

  /// 展开着的分组。声音不多时全展开；多时只展开使用中与正在看的声音所在的组。
  late final Set<String> _open = _initiallyOpen();

  /// 多选中勾上的声音；null = 不在多选。
  Set<String>? _checked;

  List<TtsVoiceListEntry> get voices => widget.voices;

  String? _groupOf(String? id) =>
      voices.where((TtsVoiceListEntry v) => v.id == id).firstOrNull?.group;

  Set<String> _initiallyOpen() {
    if (voices.length < kFushiChoiceSearchMinOptions) {
      return <String>{for (final TtsVoiceListEntry v in voices) v.group};
    }
    final Set<String> open = <String>{
      ?_groupOf(widget.activeId),
      ?_groupOf(widget.selectedId),
    };
    return open.isEmpty ? <String>{voices.first.group} : open;
  }

  @override
  void didUpdateWidget(TtsVoiceListLayout oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 换到别处的声音（新加的、从别的页面打开的）时，它的组要看得见。
    if (widget.selectedId != oldWidget.selectedId) {
      if (_groupOf(widget.selectedId) case final String group) _open.add(group);
    }
    final Set<String>? checked = _checked;
    if (checked != null) {
      checked.retainAll(<String>{
        for (final TtsVoiceListEntry v in voices) v.id,
      });
      if (voices.isEmpty) _checked = null;
    }
  }

  void _toggleChecked(Iterable<String> ids) => setState(() {
    final Set<String> checked = _checked!;
    if (checked.containsAll(ids)) {
      checked.removeAll(ids);
    } else {
      checked.addAll(ids);
    }
  });

  Future<void> _moveChecked() async {
    final Set<String> ids = <String>{..._checked!};
    if (await widget.onMoveToGroup(ids) && mounted) {
      setState(() => _checked = null);
    }
  }

  Future<void> _deleteChecked() async {
    final Set<String> ids = <String>{..._checked!};
    final bool confirmed = ids.length == 1
        ? await confirmTtsVoiceDelete(
            context,
            voices
                .firstWhere((TtsVoiceListEntry v) => v.id == ids.single)
                .title,
          )
        : await confirmTtsVoicesDelete(context, ids.length);
    if (!confirmed || !mounted) return;
    setState(() => _checked = null);
    widget.onDelete(ids);
  }

  /// 声音够多才出搜索框；已经输入了查询就一直留着，删到不够多时也能清掉它。
  bool get _searchable =>
      voices.length >= kFushiChoiceSearchMinOptions || _query.isNotEmpty;

  List<TtsVoiceListEntry> get _visible => searchChoices(
    voices,
    _query,
    labelOf: (TtsVoiceListEntry v) => v.title,
    termsOf: (TtsVoiceListEntry v) => <String>[...v.searchTerms, v.group],
  );

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Widget _searchBar() => FushiSearchBar(
    key: const ValueKey<String>('tts-voice-search'),
    controller: _search,
    hintText: ttsVoiceChoiceSearch().hintText,
    onQueryChanged: (String q) => setState(() => _query = q),
  );

  /// 多选能做的事：窄形态的底栏与宽形态侧栏里的动作行共用。
  List<BatchAction> _batchActions(Set<String> checked) => <BatchAction>[
    BatchAction(
      key: 'tts-voice-move-selected',
      icon: FushiIcons.folder,
      label: t.audiobook_tts_voice_group_move,
      enabled: checked.isNotEmpty,
      onPressed: () => unawaited(_moveChecked()),
    ),
    BatchAction(
      key: 'tts-voice-delete-selected',
      icon: FushiIcons.delete,
      label: t.audiobook_tts_voice_delete_selected,
      enabled: checked.isNotEmpty,
      destructive: true,
      onPressed: () => unawaited(_deleteChecked()),
    ),
  ];

  /// 搜索 + 「选择」；宽形态（[selectionBar]）多选时下面多一条动作行。窄形态里这一
  /// 块随列表滚走，动作放页底的 [BatchActionBar]。
  Widget _tools(
    FushiDesignTokens tokens, {
    required bool selectionBar,
  }) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      Row(
        children: <Widget>[
          Expanded(child: _searchBar()),
          SizedBox(width: tokens.spacing.gap / 2),
          FushiIconButton(
            key: const ValueKey<String>('tts-voice-select'),
            icon: _checked == null ? FushiIcons.checklist : FushiIcons.close,
            tooltip: _checked == null ? t.batch_select : t.dialog_done,
            padTouchTarget: true,
            onTap: () =>
                setState(() => _checked = _checked == null ? <String>{} : null),
          ),
        ],
      ),
      if (selectionBar)
        FushiAnimatedSize(
          duration: fushiMotionDuration(context, FushiMotion.short),
          curve: FushiMotion.standard,
          alignment: Alignment.topCenter,
          child: _checked == null
              ? const SizedBox(width: double.infinity)
              : _selectionBar(tokens, _checked!),
        ),
    ],
  );

  Widget _selectionBar(FushiDesignTokens tokens, Set<String> checked) {
    return Row(
      key: const ValueKey<String>('tts-voice-selection-bar'),
      children: <Widget>[
        SizedBox(width: tokens.spacing.gap),
        Expanded(
          child: Semantics(
            liveRegion: true,
            child: Text(
              t.batch_selected_count(n: checked.length),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
        FushiIconButton(
          key: const ValueKey<String>('tts-voice-select-all'),
          icon: FushiIcons.selectAll,
          tooltip: t.batch_select_all,
          padTouchTarget: true,
          onTap: () =>
              _toggleChecked(_visible.map((TtsVoiceListEntry v) => v.id)),
        ),
        for (final BatchAction action in _batchActions(checked))
          FushiIconButton(
            key: ValueKey<String>(action.key),
            icon: action.icon,
            tooltip: action.label,
            padTouchTarget: true,
            enabled: action.enabled,
            onTap: action.onPressed,
          ),
      ],
    );
  }

  /// 声音列表的行，按分组分段：没有分组、或正在搜索时是一段没有表头的平铺。
  List<({String? group, List<Widget> rows})> _sections(
    BuildContext context, {
    required bool wide,
    required String? shown,
  }) {
    final List<TtsVoiceListEntry> visible = _visible;
    int index = 0;
    Widget row(TtsVoiceListEntry voice) => FushiStaggeredEntrance(
      key: ValueKey<String>('tts-voice-entrance-${voice.id}'),
      index: index++,
      child: _voiceRow(
        context,
        voice,
        wide: wide,
        selected: wide && _checked == null && voice.id == shown,
      ),
    );
    final List<FushiChoiceGroup<TtsVoiceListEntry>> groups = _query.isEmpty
        ? groupChoices(visible, groupOf: (TtsVoiceListEntry v) => v.group)
        : <FushiChoiceGroup<TtsVoiceListEntry>>[];
    if (groups.isEmpty) {
      return <({String? group, List<Widget> rows})>[
        (
          group: null,
          rows: <Widget>[for (final TtsVoiceListEntry v in visible) row(v)],
        ),
      ];
    }
    return <({String? group, List<Widget> rows})>[
      for (final FushiChoiceGroup<TtsVoiceListEntry> g in groups)
        (
          group: g.group,
          rows: <Widget>[
            _groupHeader(g),
            if (_open.contains(g.group))
              for (final TtsVoiceListEntry v in g.items) row(v),
          ],
        ),
    ];
  }

  Widget _groupHeader(FushiChoiceGroup<TtsVoiceListEntry> group) {
    final bool open = _open.contains(group.group);
    final Set<String>? checked = _checked;
    final List<String> ids = <String>[
      for (final TtsVoiceListEntry v in group.items) v.id,
    ];
    final int picked = checked == null ? 0 : ids.where(checked.contains).length;
    return Semantics(
      expanded: open,
      child: FushiListItem(
        key: ValueKey<String>('tts-voice-group-${group.group}'),
        leading: checked == null
            ? null
            : FushiCheckbox(
                key: ValueKey<String>('tts-voice-check-group-${group.group}'),
                tristate: true,
                value: picked == 0
                    ? false
                    : (picked == ids.length ? true : null),
                onChanged: (_) => _toggleChecked(ids),
              ),
        title: Text(
          group.group.isEmpty ? t.audiobook_tts_voice_group_other : group.group,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text('${ids.length}'),
            const SizedBox(width: 8),
            FushiDisclosureChevron(
              expanded: open,
              duration: FushiMotion.short,
              curve: FushiMotion.standard,
              materialSize: 22,
            ),
          ],
        ),
        onTap: () => setState(() {
          if (!_open.remove(group.group)) _open.add(group.group);
        }),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 多选里按返回 = 先退出多选。
    return PopScope(
      canPop: _checked == null,
      onPopInvokedWithResult: (bool didPop, Object? _) {
        if (!didPop) setState(() => _checked = null);
      },
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) =>
            ttsUsesWideLayout(constraints.maxWidth)
            ? _buildWide(context)
            : _buildNarrow(context),
      ),
    );
  }

  bool get _offersGroupByName =>
      widget.suggestedGroups.isNotEmpty &&
      widget.onGroupByName != null &&
      _query.isEmpty;

  Widget _voiceRow(
    BuildContext context,
    TtsVoiceListEntry voice, {
    required bool wide,
    required bool selected,
  }) => _TtsVoiceRow(
    key: ValueKey<String>('tts-voice-${voice.id}'),
    voice: voice,
    active: voice.id == widget.activeId,
    activeId: widget.activeId,
    wide: wide,
    selected: selected,
    checked: _checked?.contains(voice.id),
    subtitlePrefix: _query.isEmpty ? '' : voice.group,
    onTap: () => _checked != null
        ? _toggleChecked(<String>[voice.id])
        : wide
        ? widget.onSelect(voice.id)
        : widget.onOpen(voice.id),
    onUse: () => widget.onUse(voice.id),
    onDelete: () async {
      if (await confirmTtsVoiceDelete(context, voice.title)) {
        widget.onDelete(<String>{voice.id});
      }
    },
  );

  Widget _buildNarrow(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final double inset = settingsDetailHorizontalInset(context);
    final List<TtsVoiceListEntry> visible = _visible;
    final List<({String? group, List<Widget> rows})> sections = _sections(
      context,
      wide: false,
      shown: null,
    );
    final List<Widget> actions = <Widget>[
      AdaptiveSettingsRow(
        key: const ValueKey<String>('tts-voice-add'),
        icon: FushiIcons.add,
        showIcon: true,
        title: t.audiobook_tts_voice_add,
        onTap: () => widget.onAdd(false),
      ),
    ];
    final Set<String>? checked = _checked;
    // 分段全部建出来，不用懒加载的 ListView：页壳的分组跳转条只认已挂载的分组，
    // 「缓存」段懒加载时，跳转条在滚动途中出现 / 消失，又反过来改正文的让位。
    final Widget list = FushiEntranceScope(
      child: SingleChildScrollView(
        key: const ValueKey<String>('tts-voice-settings'),
        controller: widget.scrollController,
        padding: EdgeInsets.fromLTRB(
          inset,
          tokens.spacing.gap + MediaQuery.paddingOf(context).top,
          inset,
          // 多选时底部安全区归底栏。
          tokens.spacing.page +
              (checked == null ? bottomSafeInsetOf(context) : 0),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (_searchable) ...<Widget>[
              _tools(tokens, selectionBar: false),
              SizedBox(height: tokens.spacing.gap),
            ],
            // 放在声音前面：声音多到要分组时，列表底下的入口没人滚得到。
            if (_offersGroupByName)
              AdaptiveSettingsSection(
                key: const ValueKey<String>('tts-voice-group-offer'),
                children: <Widget>[
                  AdaptiveSettingsRow(
                    key: const ValueKey<String>('tts-voice-group-by-name'),
                    icon: FushiIcons.folder,
                    showIcon: true,
                    title: t.audiobook_tts_voice_group_by_name,
                    subtitle: widget.suggestedGroups.join(', '),
                    onTap: widget.onGroupByName,
                  ),
                ],
              ),
            for (final (int i, ({String? group, List<Widget> rows}) section)
                in sections.indexed)
              AdaptiveSettingsSection(
                key: ValueKey<String>(
                  section.group == null
                      ? 'tts-voice-list'
                      : 'tts-voice-section-${section.group}',
                ),
                title: i == 0 ? t.audiobook_tts_voices_section : null,
                children: <Widget>[
                  ...section.rows,
                  if (section.group == null) ...actions,
                ],
              ),
            if (sections.first.group != null)
              AdaptiveSettingsSection(
                key: const ValueKey<String>('tts-voice-actions'),
                children: actions,
              ),
            if (voices.isEmpty)
              SettingsSectionFooter(
                t.audiobook_tts_voice_empty,
                key: const ValueKey<String>('tts-voice-empty'),
              )
            else if (visible.isEmpty)
              SettingsSectionFooter(
                t.audiobook_tts_voice_search_empty,
                key: const ValueKey<String>('tts-voice-search-empty'),
              ),
            AdaptiveSettingsSection(
              key: const ValueKey<String>('tts-voice-cache'),
              title: t.audiobook_tts_cache_section,
              children: <Widget>[
                AdaptiveSettingsRow(
                  key: const ValueKey<String>('tts-voice-cache-clear'),
                  icon: FushiIcons.deleteSweep,
                  showIcon: true,
                  title: t.audiobook_tts_cache_clear,
                  subtitle: widget.cacheSubtitle,
                  onTap: widget.onClearCache,
                ),
              ],
            ),
          ],
        ),
      ),
    );
    // 列表始终在同一个位置上：进出多选只多 / 少底栏，滚动位置不丢。
    return Column(
      children: <Widget>[
        Expanded(child: list),
        if (checked != null)
          BatchActionBar(
            key: const ValueKey<String>('tts-voice-selection-bar'),
            selectedCount: checked.length,
            onSelectAll: () => setState(
              () => checked.addAll(visible.map((TtsVoiceListEntry v) => v.id)),
            ),
            onInvertSelection: () => setState(() {
              for (final TtsVoiceListEntry v in visible) {
                if (!checked.remove(v.id)) checked.add(v.id);
              }
            }),
            actions: batchActionButtons(context, _batchActions(checked)),
          ),
      ],
    );
  }

  Widget _buildWide(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final String? shown = resolveTtsVoiceSelection(
      voices,
      selectedId: widget.selectedId,
      activeId: widget.activeId,
    );
    final TextStyle? sectionStyle = Theme.of(
      context,
    ).textTheme.labelLarge?.copyWith(color: tokens.surfaces.onVariant);
    // 设置页壳把页头让位放在 padding.top 里（bodyConsumesTopPadding）：双栏不滚到
    // 页头底下，整体让开，两栏内部不再重复让位。
    return Padding(
      padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
      child: MediaQuery.removePadding(
        context: context,
        removeTop: true,
        child: _twoPane(context, tokens, shown, sectionStyle),
      ),
    );
  }

  /// 侧栏：搜索框固定在顶上，只滚下面的列表。
  Widget _withSearchOnTop(FushiDesignTokens tokens, Widget list) {
    if (!_searchable) return list;
    final double gap = tokens.spacing.gap;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: EdgeInsets.fromLTRB(gap, gap, gap, 0),
          child: _tools(tokens, selectionBar: true),
        ),
        Expanded(child: list),
      ],
    );
  }

  Widget _twoPane(
    BuildContext context,
    FushiDesignTokens tokens,
    String? shown,
    TextStyle? sectionStyle,
  ) {
    final double gap = tokens.spacing.gap;
    final List<TtsVoiceListEntry> visible = _visible;
    return TtsTwoPaneLayout(
      key: const ValueKey<String>('tts-voice-layout-wide'),
      sidebarKey: const ValueKey<String>('tts-voice-sidebar'),
      sidebar: _withSearchOnTop(
        tokens,
        FushiEntranceScope(
          child: ListView(
            key: const ValueKey<String>('tts-voice-sidebar-list'),
            padding: EdgeInsets.symmetric(vertical: gap),
            children: <Widget>[
              if (_offersGroupByName)
                FushiListItem(
                  key: const ValueKey<String>('tts-voice-group-by-name'),
                  leading: FushiIcon(
                    FushiIcons.folder,
                    size: 22,
                    color: tokens.surfaces.onVariant,
                  ),
                  title: Text(t.audiobook_tts_voice_group_by_name),
                  subtitle: Text(widget.suggestedGroups.join(', ')),
                  onTap: widget.onGroupByName,
                ),
              Padding(
                padding: EdgeInsets.fromLTRB(
                  tokens.spacing.card,
                  gap / 2,
                  tokens.spacing.card,
                  gap / 2,
                ),
                child: Text(
                  t.audiobook_tts_voices_section,
                  style: sectionStyle,
                ),
              ),
              for (final ({String? group, List<Widget> rows}) section
                  in _sections(context, wide: true, shown: shown))
                for (final Widget row in section.rows)
                  Padding(
                    key: row.key,
                    padding: EdgeInsets.only(bottom: gap / 4),
                    child: row,
                  ),
              FushiListItem(
                key: const ValueKey<String>('tts-voice-add'),
                leading: FushiIcon(
                  FushiIcons.add,
                  size: 22,
                  color: tokens.surfaces.onVariant,
                ),
                title: Text(t.audiobook_tts_voice_add),
                onTap: () => widget.onAdd(true),
              ),
              if (visible.isEmpty)
                Padding(
                  key: ValueKey<String>(
                    voices.isEmpty
                        ? 'tts-voice-empty'
                        : 'tts-voice-search-empty',
                  ),
                  padding: EdgeInsets.all(tokens.spacing.card),
                  child: Text(
                    voices.isEmpty
                        ? t.audiobook_tts_voice_empty
                        : t.audiobook_tts_voice_search_empty,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: tokens.surfaces.onVariant,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      sidebarFooter: FushiListItem(
        key: const ValueKey<String>('tts-voice-cache-clear'),
        leading: FushiIcon(
          FushiIcons.deleteSweep,
          size: 22,
          color: tokens.surfaces.onVariant,
        ),
        title: Text(t.audiobook_tts_cache_clear),
        subtitle: widget.cacheSubtitle == null
            ? null
            : Text(widget.cacheSubtitle!),
        onTap: widget.onClearCache,
      ),
      content: AnimatedSwitcher(
        duration: fushiMotionDuration(context, FushiMotion.medium),
        switchInCurve: FushiMotion.standard,
        switchOutCurve: FushiMotion.standard,
        child: shown == null
            ? Center(
                key: const ValueKey<String>('tts-voice-detail-empty'),
                child: Padding(
                  padding: EdgeInsets.all(tokens.spacing.page),
                  child: Text(
                    t.audiobook_tts_voice_empty,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                      color: tokens.surfaces.onVariant,
                    ),
                  ),
                ),
              )
            : KeyedSubtree(
                key: ValueKey<String>('tts-voice-detail-$shown'),
                child: widget.detailBuilder(context, shown),
              ),
      ),
    );
  }
}

/// 一个声音行：行首单选（设为使用中；多选时换成勾选框、不出行尾动作）+ 名称 / 说明 + 行尾删除（窄形态再加进入
/// 箭头）。整行、单选、删除各自可聚焦，Enter 触发。
class _TtsVoiceRow extends StatelessWidget {
  const _TtsVoiceRow({
    required this.voice,
    required this.active,
    required this.activeId,
    required this.wide,
    required this.selected,
    required this.checked,
    required this.subtitlePrefix,
    required this.onTap,
    required this.onUse,
    required this.onDelete,
    super.key,
  });

  final TtsVoiceListEntry voice;
  final bool active;
  final String? activeId;
  final bool wide;
  final bool selected;

  /// 多选中是否勾上；null = 不在多选（行首是「设为使用中」的单选）。
  final bool? checked;

  /// 说明行前面加的组名（搜索结果不分段，靠它分辨同名的声音）。
  final String subtitlePrefix;
  final VoidCallback onTap;
  final VoidCallback onUse;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final TextStyle warning = TextStyle(
      color: fushiStatusColor(context, FushiStatusTone.warning),
    );
    return FushiListItem(
      selected: selected,
      selectedShape: FushiListItemSelectedShape.pill,
      onTap: onTap,
      leading: checked != null
          ? FushiCheckbox(
              key: ValueKey<String>('tts-voice-check-${voice.id}'),
              value: checked,
              onChanged: (_) => onTap(),
              semanticLabel: voice.title,
            )
          : FushiTooltip(
              message: active
                  ? t.audiobook_tts_voice_active
                  : t.audiobook_tts_voice_use,
              child: Semantics(
                label: t.audiobook_tts_voice_use,
                child: FushiRadio<String>(
                  key: ValueKey<String>('tts-voice-use-${voice.id}'),
                  value: voice.id,
                  groupValue: activeId,
                  onChanged: (String? _) {
                    if (!active) onUse();
                  },
                ),
              ),
            ),
      title: Text(voice.title),
      subtitle: Text.rich(
        TextSpan(
          children: <InlineSpan>[
            TextSpan(
              text: subtitlePrefix.isEmpty
                  ? voice.subtitle
                  : '$subtitlePrefix · ${voice.subtitle}',
            ),
            if (voice.incomplete)
              TextSpan(
                text: ' · ${t.audiobook_tts_voice_incomplete_status}',
                style: warning,
              )
            else if (active)
              TextSpan(text: ' · ${t.audiobook_tts_voice_active}'),
          ],
        ),
      ),
      trailing: checked != null
          ? null
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                FushiIconButton(
                  key: ValueKey<String>('tts-voice-delete-${voice.id}'),
                  icon: FushiIcons.delete,
                  tooltip: t.audiobook_tts_voice_delete,
                  onTap: onDelete,
                ),
                if (!wide) const FushiRowChevron(),
              ],
            ),
    );
  }
}
