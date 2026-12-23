import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_controller.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_action_menu.dart';
import 'package:fushi/src/utils/components/fushi_deferred_loading.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_hover_lift.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart'
    show HorizontalDragScrollable;
import 'package:fushi/src/utils/state_resource_scope.dart';

// ── 词典标识 ────────────────────────────────────────────────────────────

/// 词典标识（设计稿里候选分组头、阅读区工具栏中间的那块小方标）：显示名的头一个字，
/// 底色按真名稳定取色（同一本词典在各处同色）。
class DictBrowseBadge extends StatelessWidget {
  const DictBrowseBadge({
    required this.dictionaryName,
    required this.displayName,
    super.key,
    this.size = 22,
  });

  final String dictionaryName;
  final String displayName;
  final double size;

  static String glyphOf(String displayName) {
    final String trimmed = displayName.trim();
    if (trimmed.isEmpty) return '?';
    return String.fromCharCodes(trimmed.runes.take(1));
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final List<(Color, Color)> palette = <(Color, Color)>[
      (scheme.primaryContainer, scheme.onPrimaryContainer),
      (scheme.secondaryContainer, scheme.onSecondaryContainer),
      (scheme.tertiaryContainer, scheme.onTertiaryContainer),
    ];
    int hash = 0;
    for (final int unit in dictionaryName.codeUnits) {
      hash = (hash * 31 + unit) & 0x7fffffff;
    }
    final (Color bg, Color fg) = palette[hash % palette.length];
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: FushiBorderRadius.chip,
      ),
      child: Text(
        glyphOf(displayName),
        style: FushiDesignTokens.of(context).type.metadata.copyWith(
          color: fg,
          height: 1,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// 阅读区工具栏中间：词典标识 + 词头（设计稿 ②）。
class DictBrowseArticleTitle extends StatelessWidget {
  const DictBrowseArticleTitle({
    required this.dictionaryName,
    required this.displayName,
    required this.title,
    super.key,
  });

  final String dictionaryName;
  final String displayName;
  final String title;

  @override
  Widget build(BuildContext context) {
    final TextTheme text = Theme.of(context).textTheme;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: <Widget>[
        FushiTooltip(
          message: displayName,
          child: DictBrowseBadge(
            dictionaryName: dictionaryName,
            displayName: displayName,
          ),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            title,
            key: const ValueKey<String>('dict_browse_article_title'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: text.titleMedium,
          ),
        ),
      ],
    );
  }
}

/// 阅读区底栏：上一条 / 下一条（带邻条词头，设计稿 ②）。
class DictBrowseNeighborBar extends StatelessWidget {
  const DictBrowseNeighborBar({
    required this.previous,
    required this.next,
    required this.onPrevious,
    required this.onNext,
    super.key,
  });

  final DictBrowseNeighbor? previous;
  final DictBrowseNeighbor? next;
  final VoidCallback onPrevious;
  final VoidCallback onNext;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    Widget side(DictBrowseNeighbor? n, {required bool forward}) {
      if (n == null) return const Spacer();
      final Widget label = Flexible(
        child: Text(
          n.label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          semanticsLabel:
              '${forward ? t.dict_browse_next : t.dict_browse_prev}: ${n.label}',
        ),
      );
      final Widget icon = Icon(
        forward ? FushiIcons.chevronRight : FushiIcons.chevronLeft,
        size: 18,
      );
      return Expanded(
        child: Align(
          alignment: forward
              ? AlignmentDirectional.centerEnd
              : AlignmentDirectional.centerStart,
          child: FushiPressScale(
            child: FushiTextButton(
              key: ValueKey<String>(
                forward ? 'dict_browse_next' : 'dict_browse_prev',
              ),
              onPressed: forward ? onNext : onPrevious,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: forward
                    ? <Widget>[label, const SizedBox(width: 4), icon]
                    : <Widget>[icon, const SizedBox(width: 4), label],
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      height: 48,
      padding: EdgeInsets.symmetric(horizontal: tokens.spacing.gap),
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(
            color: Theme.of(context).colorScheme.outlineVariant,
            width: 0.5,
          ),
        ),
      ),
      child: Row(
        children: <Widget>[
          side(previous, forward: false),
          side(next, forward: true),
        ],
      ),
    );
  }
}

// ── 检索栏（中栏 / 窄屏候选页） ─────────────────────────────────────────

/// 检索：搜索框 + 匹配方式（前方 / 后方 / 部分 / 完全一致、通配）+ 按词典分组的候选（设计稿 ②）。
class DictBrowseSearchPane extends StatefulWidget {
  const DictBrowseSearchPane({
    required this.controller,
    required this.onOpen,
    super.key,
    this.autofocus = false,
  });

  final DictBrowseController controller;

  /// 点了候选：（词典真名, 行）。
  final void Function(String dictionary, HeadwordRow row) onOpen;
  final bool autofocus;

  @override
  State<DictBrowseSearchPane> createState() => _DictBrowseSearchPaneState();
}

class _DictBrowseSearchPaneState extends State<DictBrowseSearchPane>
    with StateResourceScope<DictBrowseSearchPane> {
  static const Object _controllerSlot = #dictBrowseSearchPaneController;

  late final TextEditingController _text = TextEditingController(
    text: widget.controller.query,
  );
  final FocusNode _focus = FocusNode(debugLabel: 'dict-browse-search');

  @override
  void initState() {
    super.initState();
    listenTo(widget.controller, _onController, slot: _controllerSlot);
  }

  @override
  void didUpdateWidget(DictBrowseSearchPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      listenTo(widget.controller, _onController, slot: _controllerSlot);
    }
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onController() {
    if (!mounted) return;
    // 控制器的检索词被外部改了（查词页带词进来、桥定位）：同步进输入框。
    if (_text.text != widget.controller.query) {
      _text.value = TextEditingValue(
        text: widget.controller.query,
        selection: TextSelection.collapsed(
          offset: widget.controller.query.length,
        ),
      );
    }
    setState(() {});
  }

  /// 回车：等这个词的检索落定再开第一条（不拿上一次检索的结果，L1）；期间又输了别的
  /// 就作罢。
  Future<void> _submit(String value) async {
    final (String, HeadwordRow)? first = await widget.controller.submitQuery(
      value,
    );
    if (!mounted || first == null || _text.text != value) return;
    widget.onOpen(first.$1, first.$2);
  }

  @override
  Widget build(BuildContext context) {
    final DictBrowseController c = widget.controller;
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final double pad = tokens.spacing.gap;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: EdgeInsets.fromLTRB(pad, pad, pad, pad / 2),
          child: FushiSearchField(
            fieldKey: const ValueKey<String>('dict_browse_search_field'),
            controller: _text,
            focusNode: _focus,
            hintText: c.match == HeadwordMatch.pattern
                ? t.dict_browse_match_pattern_hint
                : t.dict_browse_search_hint,
            autofocus: widget.autofocus,
            onChanged: c.setQuery,
            onSubmitted: (String value) => unawaited(_submit(value)),
            onClear: () => c.setQuery(''),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(pad, 0, pad, pad / 2),
          // 五档在窄栏 / 小屏放不下时横向滚动，不换行占高度。
          child: HorizontalDragScrollable(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: adaptiveSegmentedButton<HeadwordMatch>(
                context: context,
                segments: <ButtonSegment<HeadwordMatch>>[
                  for (final (HeadwordMatch match, String label)
                      in <(HeadwordMatch, String)>[
                        (HeadwordMatch.prefix, t.dict_browse_match_prefix),
                        (HeadwordMatch.exact, t.dict_browse_match_exact),
                        (HeadwordMatch.suffix, t.dict_browse_match_suffix),
                        (HeadwordMatch.contains, t.dict_browse_match_contains),
                        (HeadwordMatch.pattern, t.dict_browse_match_pattern),
                      ])
                    ButtonSegment<HeadwordMatch>(
                      value: match,
                      label: Text(
                        label,
                        key: ValueKey<String>(
                          'dict_browse_match_${match.name}',
                        ),
                      ),
                    ),
                ],
                selected: <HeadwordMatch>{c.match},
                onSelectionChanged: (Set<HeadwordMatch> v) {
                  if (v.isNotEmpty) c.setMatch(v.first);
                },
              ),
            ),
          ),
        ),
        if (c.buildingDictionaries.isNotEmpty) const DictBrowseBuildingNotice(),
        Expanded(child: _buildResults(context)),
      ],
    );
  }

  Widget _buildResults(BuildContext context) {
    final DictBrowseController c = widget.controller;
    // 词典组读失败且手上没有可用的词典（首次就失败）：给错误与重试，不当作「没有词典」。
    // 之前读到过的话保留那一份接着用（读失败不清阅读位置，见 groupFailed）。
    if (c.groupFailed && c.readyDictionaries.isEmpty) {
      return DictBrowseErrorState(
        key: const ValueKey<String>('dict_browse_group_error'),
        onRetry: () => unawaited(c.retryGroup()),
      );
    }
    if (c.groupLoaded && c.readyDictionaries.isEmpty) {
      return Center(
        child: FushiPlaceholderMessage(
          icon: FushiIcons.books,
          message: c.buildingDictionaries.isEmpty
              ? t.dict_browse_no_dictionaries
              : t.dict_browse_index_building,
        ),
      );
    }
    if (c.query.trim().isEmpty) {
      return Center(
        child: FushiPlaceholderMessage(
          icon: FushiIcons.search,
          message: t.dict_browse_search_prompt,
        ),
      );
    }
    if (c.searchFailed) {
      return DictBrowseErrorState(
        key: const ValueKey<String>('dict_browse_search_error'),
        onRetry: c.retrySearch,
      );
    }
    final List<HeadwordGroup> groups = <HeadwordGroup>[
      for (final HeadwordGroup g in c.groups)
        if (g.rows.isNotEmpty) g,
    ];
    if (groups.isEmpty) {
      return Stack(
        children: <Widget>[
          if (!c.searching)
            Center(
              child: FushiPlaceholderMessage(
                icon: FushiIcons.searchOff,
                message: t.dict_browse_no_results,
              ),
            ),
          Positioned.fill(child: FushiDeferredLoading(active: c.searching)),
        ],
      );
    }
    // 拍平成「组头 + 行 + 更多」的序列，交给懒加载列表与错峰进场。
    final List<Widget Function(BuildContext)> items =
        <Widget Function(BuildContext)>[];
    final DictBrowseLocation? current = c.article?.location;
    for (final HeadwordGroup g in groups) {
      final String display = c.displayNameOf(g.dictionaryName);
      items.add(
        (BuildContext context) => DictBrowseGroupHeader(
          dictionaryName: g.dictionaryName,
          displayName: display,
          count: g.total,
          capped: g.totalCapped,
        ),
      );
      for (final HeadwordRow row in g.rows) {
        final bool selected =
            current != null &&
            current.dictionary == g.dictionaryName &&
            current.key == row.key &&
            (current.reading == null || current.reading == row.reading);
        items.add(
          (BuildContext context) => DictBrowseRowTile(
            key: ValueKey<String>(
              'dict_browse_row:${g.dictionaryName}:${row.label}',
            ),
            label: row.label,
            selected: selected,
            onTap: () => widget.onOpen(g.dictionaryName, row),
          ),
        );
      }
      final int more = g.total - g.rows.length;
      if (more > 0) {
        items.add(
          (BuildContext context) => Align(
            alignment: AlignmentDirectional.centerStart,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(start: 8, bottom: 4),
              child: FushiTextButton(
                key: ValueKey<String>('dict_browse_more:${g.dictionaryName}'),
                onPressed: () => unawaited(c.expandGroup(g.dictionaryName)),
                // 再取失败：同一颗按钮显示「加载失败，请重试」，点它重取。
                child: Text(
                  c.expandFailed(g.dictionaryName)
                      ? t.dict_browse_load_failed
                      : t.dict_browse_more_rows(
                          count: g.totalCapped ? '$more+' : '$more',
                        ),
                ),
              ),
            ),
          ),
        );
      }
    }
    return Stack(
      children: <Widget>[
        FushiEntranceScope(
          replayKey: c.query,
          child: ListView.builder(
            key: const ValueKey<String>('dict_browse_results'),
            padding: const EdgeInsets.only(bottom: 16),
            itemCount: items.length,
            itemBuilder: fushiStaggeredItemBuilder(
              (BuildContext context, int i) => items[i](context),
            ),
          ),
        ),
        Positioned.fill(child: FushiDeferredLoading(active: c.searching)),
      ],
    );
  }
}

/// 有词典还在后台补建索引时的一行提示。不列词典名：词典多时会把检索结果挤出屏幕。
class DictBrowseBuildingNotice extends StatelessWidget {
  const DictBrowseBuildingNotice({super.key});

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Padding(
      key: const ValueKey<String>('dict_browse_building_notice'),
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Text(
        t.dict_browse_index_building,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// 候选分组头：词典标识 + 词典名 + 计数（设计稿 ②）。
class DictBrowseGroupHeader extends StatelessWidget {
  const DictBrowseGroupHeader({
    required this.dictionaryName,
    required this.displayName,
    required this.count,
    super.key,
    this.capped = false,
  });

  final String dictionaryName;
  final String displayName;
  final int count;
  final bool capped;

  @override
  Widget build(BuildContext context) {
    final TextTheme text = Theme.of(context).textTheme;
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Padding(
      key: ValueKey<String>('dict_browse_group:$dictionaryName'),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
      child: Row(
        children: <Widget>[
          DictBrowseBadge(
            dictionaryName: dictionaryName,
            displayName: displayName,
            size: 18,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              displayName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: text.labelLarge?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
          Text(
            capped ? '$count+' : '$count',
            style: text.labelMedium?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

/// 候选 / 分段列表的一行（键）。
class DictBrowseRowTile extends StatelessWidget {
  const DictBrowseRowTile({
    required this.label,
    required this.onTap,
    super.key,
    this.selected = false,
    this.subtitle,
  });

  final String label;
  final String? subtitle;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return FushiHoverLift(
      scale: 1.01,
      builder: (BuildContext context, bool _) => FushiPressScale(
        child: FushiListItem(
          density: FushiListDensity.compact,
          selected: selected,
          selectedShape: FushiListItemSelectedShape.pill,
          title: Text(label),
          subtitle: subtitle == null ? null : Text(subtitle!),
          onTap: onTap,
        ),
      ),
    );
  }
}

// ── 索引栏 ──────────────────────────────────────────────────────────────

/// 分段桶的显示名（あ / A / 記号…，spec §4.5 的桶名）。
String dictBrowseBucketLabel(String bucket) => switch (bucket) {
  'symbol' => t.dict_browse_bucket_symbol,
  '0-9' => t.dict_browse_bucket_digits,
  'han' => t.dict_browse_bucket_han,
  'katakana' => t.dict_browse_bucket_katakana,
  'hangul' => t.dict_browse_bucket_hangul,
  'latin' => t.dict_browse_bucket_latin,
  'greek' => t.dict_browse_bucket_greek,
  'cyrillic' => t.dict_browse_bucket_cyrillic,
  _ when bucket.length == 1 && RegExp('[a-z]').hasMatch(bucket) =>
    bucket.toUpperCase(),
  _ => bucket,
};

/// 索引：当前词典（换词典 ▾）→ 五十音 / A–Z / 记号分段 → 分段里的键；底部附录与
/// 「关于本词典」（设计稿 ③）。
class DictBrowseIndexPane extends StatefulWidget {
  const DictBrowseIndexPane({
    required this.controller,
    required this.onOpenHeadword,
    required this.onOpenSpecial,
    required this.onOpenAbout,
    super.key,
  });

  final DictBrowseController controller;
  final void Function(String dictionary, HeadwordRow row) onOpenHeadword;
  final void Function(String dictionary, SpecialKeyPage page) onOpenSpecial;
  final void Function(String dictionary) onOpenAbout;

  @override
  State<DictBrowseIndexPane> createState() => _DictBrowseIndexPaneState();
}

class _DictBrowseIndexPaneState extends State<DictBrowseIndexPane>
    with StateResourceScope<DictBrowseIndexPane> {
  static const Object _controllerSlot = #dictBrowseIndexPaneController;

  // 分段总览 / 分段列表每换进一次视图就换一个新的身份对象做键（ObjectKey）：
  // AnimatedSwitcher 里旧视图还在淡出时切回同一视图（总览 → 某段 → 总览），按视图名
  // 做键会在它的 Stack 里出现两次。身份对象只在本 State 里比较，不出进程、不拼字符串。
  String _view = '';
  Object _viewIdentity = Object();

  /// 付録超过这么多组就先折叠：有的书一页「難読語一覧」就有上千个入口键。
  static const int _appendixPreview = 8;

  /// 展开了全部付録的那本词典。
  String? _appendixExpanded;

  /// 折叠时露出的付録：有目录页就只给目录页（其余从目录里点），没有就给前几组。
  List<SpecialKeyGroup> _visibleAppendix(
    String dict,
    List<SpecialKeyGroup> groups,
  ) {
    if (groups.length <= _appendixPreview || _appendixExpanded == dict) {
      return groups;
    }
    final List<SpecialKeyGroup> contents = <SpecialKeyGroup>[
      for (final SpecialKeyGroup g in groups)
        if (g.isContents) g,
    ];
    return contents.isEmpty ? groups.take(_appendixPreview).toList() : contents;
  }

  Key _viewKey(String view) {
    if (view != _view) {
      _view = view;
      _viewIdentity = Object();
    }
    return ObjectKey(_viewIdentity);
  }

  @override
  void initState() {
    super.initState();
    listenTo(widget.controller, _onController, slot: _controllerSlot);
  }

  @override
  void didUpdateWidget(DictBrowseIndexPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      listenTo(widget.controller, _onController, slot: _controllerSlot);
    }
  }

  void _onController() {
    if (mounted) setState(() {});
  }

  /// 分段列表滚近底部：再取一页。用滚动通知而不是共用的 ScrollController——分段切换时
  /// 新旧两份列表在过渡里同时在场，一个控制器不能挂两个列表（L8）。
  bool _onRowsScroll(ScrollNotification n) {
    if (n.depth == 0 && n.metrics.pixels >= n.metrics.maxScrollExtent - 400) {
      unawaited(widget.controller.loadMoreSectionRows());
    }
    return false;
  }

  Future<void> _pickDictionary() async {
    final DictBrowseController c = widget.controller;
    final String? picked = await showFushiActionMenu<String>(
      context: context,
      title: t.dict_browse_change_dictionary,
      actions: <FushiMenuAction<String>>[
        for (final DictBrowseDictionary d in c.readyDictionaries)
          FushiMenuAction<String>(
            key: ValueKey<String>('dict_browse_pick:${d.name}'),
            value: d.name,
            icon: d.name == c.indexDictionary
                ? FushiIcons.check
                : FushiIcons.dictionary,
            label: d.displayName,
          ),
      ],
    );
    if (picked != null) c.setIndexDictionary(picked);
  }

  @override
  Widget build(BuildContext context) {
    final DictBrowseController c = widget.controller;
    final String? dict = c.indexDictionary;
    if (dict == null && c.groupFailed) {
      return DictBrowseErrorState(
        key: const ValueKey<String>('dict_browse_group_error'),
        onRetry: () => unawaited(c.retryGroup()),
      );
    }
    if (dict == null) {
      return Center(
        child: FushiPlaceholderMessage(
          icon: FushiIcons.books,
          message: c.groupLoaded && c.buildingDictionaries.isNotEmpty
              ? t.dict_browse_index_building
              : t.dict_browse_no_dictionaries,
        ),
      );
    }
    final HeadwordSection? open = c.openSection;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _DictionaryHeader(
          dictionaryName: dict,
          displayName: c.displayNameOf(dict),
          canChange: c.readyDictionaries.length > 1,
          onChange: () => unawaited(_pickDictionary()),
        ),
        Expanded(
          child: AnimatedSwitcher(
            duration: fushiMotionDuration(context, FushiMotion.short),
            child: open == null
                ? KeyedSubtree(
                    key: _viewKey('index:$dict'),
                    child: _buildSections(context, dict),
                  )
                : KeyedSubtree(
                    key: _viewKey('section:$dict:${open.bucket}'),
                    child: _buildSectionRows(context, dict, open),
                  ),
          ),
        ),
      ],
    );
  }

  Widget _buildSections(BuildContext context, String dict) {
    final DictBrowseController c = widget.controller;
    if (c.indexFailed) {
      return DictBrowseErrorState(
        key: const ValueKey<String>('dict_browse_index_error'),
        onRetry: c.retryIndex,
      );
    }
    final DictBrowseSectionLayout layout = c.sectionLayout;
    final TextTheme text = Theme.of(context).textTheme;
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final List<Widget> children = <Widget>[];

    void title(String label) {
      children.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Text(
            label,
            style: text.labelLarge?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ),
      );
    }

    void grid(List<HeadwordSection> sections, {required double cell}) {
      if (sections.isEmpty) return;
      children.add(
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            children: <Widget>[
              for (final HeadwordSection s in sections)
                _SectionCell(
                  // 桶名不唯一：同一种文字（记号、汉字……）在码点上分几段，引擎按连续的
                  // rank 区间各给一桶。
                  key: ValueKey<String>(
                    'dict_browse_section:${s.bucket}:${s.startRank}',
                  ),
                  label: dictBrowseBucketLabel(s.bucket),
                  width: cell,
                  onTap: () => unawaited(c.openIndexSection(s)),
                ),
            ],
          ),
        ),
      );
    }

    if (layout.kanaPrimary) {
      title(t.dict_browse_sections_kana);
      grid(layout.primary, cell: 44);
      if (layout.letters.isNotEmpty) {
        title(t.dict_browse_sections_letters);
        grid(layout.letters, cell: 36);
      }
    } else {
      title(t.dict_browse_sections_letters);
      grid(layout.primary, cell: 36);
    }
    if (layout.others.isNotEmpty) {
      title(t.dict_browse_sections_other);
      grid(layout.others, cell: 72);
    }
    final List<SpecialKeyGroup> appendix = _visibleAppendix(
      dict,
      c.specialKeys,
    );
    if (appendix.isNotEmpty) title(t.dict_browse_appendix_title);
    // 付録逐行懒建（展开后可能上千行）：插在 [children] 的这个位置。
    final int appendixAt = children.length;
    if (appendix.length < c.specialKeys.length) {
      children.add(
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: Padding(
            padding: const EdgeInsetsDirectional.only(start: 8),
            child: FushiTextButton(
              key: const ValueKey<String>('dict_browse_appendix_all'),
              onPressed: () => setState(() => _appendixExpanded = dict),
              child: Text(
                t.dict_browse_appendix_show_all(count: c.specialKeys.length),
              ),
            ),
          ),
        ),
      );
    }
    Widget appendixTile(SpecialKeyGroup g) => DictBrowseRowTile(
      key: ValueKey<String>('dict_browse_appendix:${g.name}'),
      label: g.name,
      subtitle: g.pages.length > 1
          ? t.dict_browse_appendix_pages(count: g.pages.length)
          : null,
      onTap: () => widget.onOpenSpecial(dict, g.pages.first),
    );
    // 空串 = 导入过、本来就没有简介，不列这一行；null = 老版本导入的，重新导入后才有。
    if (c.description?.isEmpty != true) {
      children.add(const SizedBox(height: 8));
      children.add(
        DictBrowseRowTile(
          key: const ValueKey<String>('dict_browse_about'),
          label: t.dict_browse_about,
          subtitle: c.description == null ? t.dict_browse_about_reimport : null,
          onTap: () => widget.onOpenAbout(dict),
        ),
      );
    }
    children.add(const SizedBox(height: 16));
    return Stack(
      children: <Widget>[
        FushiEntranceScope(
          replayKey: dict,
          child: ListView.builder(
            itemCount: children.length + appendix.length,
            itemBuilder: fushiStaggeredItemBuilder((
              BuildContext context,
              int i,
            ) {
              if (i < appendixAt) return children[i];
              final int page = i - appendixAt;
              return page < appendix.length
                  ? appendixTile(appendix[page])
                  : children[i - appendix.length];
            }),
          ),
        ),
        Positioned.fill(child: FushiDeferredLoading(active: c.indexLoading)),
      ],
    );
  }

  Widget _buildSectionRows(
    BuildContext context,
    String dict,
    HeadwordSection section,
  ) {
    final DictBrowseController c = widget.controller;
    final List<HeadwordRow> rows = c.sectionRows;
    final DictBrowseLocation? current = c.article?.location;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            children: <Widget>[
              FushiIconButton(
                key: const ValueKey<String>('dict_browse_section_back'),
                icon: FushiIcons.back,
                tooltip: t.dict_browse_section_back,
                onTap: c.closeIndexSection,
              ),
              Text(
                dictBrowseBucketLabel(section.bucket),
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const Spacer(),
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 12),
                child: Text(
                  '${section.count}',
                  style: Theme.of(context).textTheme.labelMedium,
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: FushiEntranceScope(
            replayKey: '$dict:${section.bucket}:${section.startRank}',
            child: NotificationListener<ScrollNotification>(
              onNotification: _onRowsScroll,
              child: ListView.builder(
                key: const ValueKey<String>('dict_browse_section_rows'),
                itemCount: rows.length + (c.sectionFailed ? 1 : 0),
                itemBuilder: fushiStaggeredItemBuilder((
                  BuildContext context,
                  int i,
                ) {
                  if (i >= rows.length) {
                    return Padding(
                      padding: const EdgeInsets.all(12),
                      child: Center(
                        child: FushiTextButton(
                          key: const ValueKey<String>(
                            'dict_browse_section_retry',
                          ),
                          onPressed: () => unawaited(c.retrySectionRows()),
                          child: Text(t.dict_browse_load_failed),
                        ),
                      ),
                    );
                  }
                  final HeadwordRow row = rows[i];
                  return DictBrowseRowTile(
                    key: ValueKey<String>(
                      'dict_browse_section_row:${row.label}',
                    ),
                    label: row.label,
                    selected:
                        current != null &&
                        current.dictionary == dict &&
                        current.key == row.key &&
                        (current.reading == null ||
                            current.reading == row.reading),
                    onTap: () => widget.onOpenHeadword(dict, row),
                  );
                }),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _DictionaryHeader extends StatelessWidget {
  const _DictionaryHeader({
    required this.dictionaryName,
    required this.displayName,
    required this.canChange,
    required this.onChange,
  });

  final String dictionaryName;
  final String displayName;
  final bool canChange;
  final VoidCallback onChange;

  @override
  Widget build(BuildContext context) {
    final TextTheme text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
      child: Row(
        children: <Widget>[
          DictBrowseBadge(
            dictionaryName: dictionaryName,
            displayName: displayName,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              displayName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: text.titleMedium,
            ),
          ),
          if (canChange)
            FushiTextButton(
              key: const ValueKey<String>('dict_browse_change_dictionary'),
              onPressed: onChange,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(t.dict_browse_change_dictionary),
                  const Icon(FushiIcons.expandMore, size: 18),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _SectionCell extends StatelessWidget {
  const _SectionCell({
    required this.label,
    required this.width,
    required this.onTap,
    super.key,
  });

  final String label;
  final double width;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    // 公共卡片：状态层 / 水波 / 按压下沉由 FushiCard 自己给（Apple 档走玻璃高亮）。
    return FushiHoverLift(
      builder: (BuildContext context, bool _) => FushiCard(
        borderRadius: FushiBorderRadius.card,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: BoxConstraints(minWidth: width, minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Center(
              widthFactor: 1,
              heightFactor: 1,
              child: Text(
                label,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ── 左栏 ────────────────────────────────────────────────────────────────

/// 宽屏左栏：顶部模式开关（宿主给）、功能入口（索引 / 检索）、底部词典组（设计稿 ②）。
///
/// 书签 / 历史属第 5 批：入口不画（不放假的「即将推出」），留 [extraEntries] 位。
class DictBrowseSidebar extends StatelessWidget {
  const DictBrowseSidebar({
    required this.panel,
    required this.onPanel,
    required this.groupLabel,
    required this.onPickGroup,
    super.key,
    this.header,
    this.extraEntries = const <Widget>[],
  });

  final DictBrowsePanel panel;
  final ValueChanged<DictBrowsePanel> onPanel;
  final String groupLabel;
  final VoidCallback? onPickGroup;
  final Widget? header;
  final List<Widget> extraEntries;

  @override
  Widget build(BuildContext context) {
    Widget entry(DictBrowsePanel p, IconData icon, String label) =>
        FushiPressScale(
          child: FushiListItem(
            key: ValueKey<String>('dict_browse_nav:${p.name}'),
            selected: panel == p,
            selectedShape: FushiListItemSelectedShape.pill,
            density: FushiListDensity.compact,
            leading: Icon(icon, size: 20),
            title: Text(label),
            onTap: () => onPanel(p),
          ),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (header != null)
          Padding(padding: const EdgeInsets.all(12), child: header),
        entry(DictBrowsePanel.catalog, FushiIcons.toc, t.dict_browse_nav_index),
        entry(
          DictBrowsePanel.search,
          FushiIcons.search,
          t.dict_browse_nav_search,
        ),
        ...extraEntries,
        const Spacer(),
        Padding(
          padding: const EdgeInsets.all(8),
          child: DictBrowseGroupButton(label: groupLabel, onPick: onPickGroup),
        ),
      ],
    );
  }
}

/// 词典组按钮「日语 · 9 本 ▾」（宽屏左栏底部 / 窄屏候选页页脚）。
class DictBrowseGroupButton extends StatelessWidget {
  const DictBrowseGroupButton({
    required this.label,
    required this.onPick,
    super.key,
  });

  final String label;
  final VoidCallback? onPick;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return FushiTextButton(
      key: const ValueKey<String>('dict_browse_group_button'),
      onPressed: onPick,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(FushiIcons.language, size: 18, color: scheme.primary),
          const SizedBox(width: 6),
          Flexible(
            child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
          if (onPick != null) const Icon(FushiIcons.expandMore, size: 18),
        ],
      ),
    );
  }
}

/// 翻阅里任何一块读取出错（检索、索引、正文）：错误色块的说明 + 重试。
class DictBrowseErrorState extends StatelessWidget {
  const DictBrowseErrorState({required this.onRetry, super.key});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: FushiPlaceholderMessage(
        icon: FushiIcons.error,
        tone: FushiPlaceholderTone.error,
        message: t.dict_browse_load_failed,
        action: FushiTextButton(
          key: const ValueKey<String>('dict_browse_retry'),
          onPressed: onRetry,
          child: Text(t.retry),
        ),
      ),
    );
  }
}
