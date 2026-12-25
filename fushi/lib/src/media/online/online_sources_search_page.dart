import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/media/online/host/online_source_attention.dart';
import 'package:fushi/src/media/online/online_source_browse_page.dart';
import 'package:fushi/src/media/online/online_source_error_text.dart';
import 'package:fushi/src/media/online/online_sources_search_runner.dart';
import 'package:fushi/src/media/online/online_work_card.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_flat_list.dart';
import 'package:fushi/src/utils/components/fushi_m3e_feedback.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/shelf_cover_material.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';

/// 宽到这个值就把来源名放左侧一列，结果在右侧横排；更窄时来源名在上、结果在下。
const double kOnlineSearchWideBreakpoint = 720;

/// 结果横条里一张卡的宽度（封面宽）。
const double kOnlineSearchCardWidth = 108;

/// 一次跨**所有已启用来源**搜索同一个名字（2026-12-25 重设计，板 s5 / q4），三域共用。
///
/// 每个来源一行：各自并发发起、各自更新，一个源慢或失败都不拖累其余；没搜成的写明原因和
/// 能做的事（去验证 / 登录 / 重试），验证、登录完自动再搜这一个来源。
///
/// 本页不自己发现来源：[catalogs] 每次搜索调一次，给出此刻已启用的来源。
///
/// 与设计系统无关：控件各自分外观，这里只排版。
class OnlineSourcesSearchPage extends StatefulWidget {
  const OnlineSourcesSearchPage({
    required this.catalogs,
    required this.keyPrefix,
    super.key,
    this.initialQuery,
    this.onOpenSources,
    this.noSourcesMessage,
    this.focusId,
  });

  final List<OnlineSourceCatalog<Object?>> Function() catalogs;

  /// 控件 key 前缀（`<prefix>_field` / `_open_sources` / `_row_<n>`）。
  final String keyPrefix;
  final String? initialQuery;

  /// 一个源都没有时空态按钮的去处。**弹掉本页由宿主自己做**，本页不碰导航栈。为 null
  /// 时只显示文案不显示按钮。
  final VoidCallback? onOpenSources;
  final String? noSourcesMessage;
  final FushiFocusId? focusId;

  @override
  State<OnlineSourcesSearchPage> createState() =>
      _OnlineSourcesSearchPageState();
}

typedef _Entry = ({
  OnlineSourceCatalog<Object?> catalog,
  OnlineSearchRun<OnlineSourceSession<Object?>> run,
});

class _OnlineSourcesSearchPageState extends State<OnlineSourcesSearchPage> {
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  List<_Entry> _entries = const <_Entry>[];
  int _generation = 0;

  /// 这一轮搜的词（重试单个来源也用它，不用搜索框里改到一半的字）。
  String? _query;

  @override
  void initState() {
    super.initState();
    _entries = _newEntries();
    final String? initial = widget.initialQuery?.trim();
    if (initial != null && initial.isNotEmpty) {
      _searchController.text = initial;
      _search();
    }
  }

  @override
  void dispose() {
    _disposeEntries();
    _searchController.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  List<_Entry> _newEntries() => <_Entry>[
    for (final OnlineSourceCatalog<Object?> catalog in widget.catalogs())
      (
        catalog: catalog,
        run: OnlineSearchRun<OnlineSourceSession<Object?>>(
          session: catalog.session,
          name: catalog.title,
        ),
      ),
  ];

  void _disposeEntries() {
    for (final _Entry entry in _entries) {
      entry.catalog.dispose();
    }
  }

  void _search() {
    final String query = _searchController.text.trim();
    if (query.isEmpty) return;
    _generation++;
    _disposeEntries();
    _entries = _newEntries();
    _query = query;
    setState(() {});
    unawaited(_run(_entries, query));
  }

  Future<void> _run(List<_Entry> entries, String query) {
    final int generation = _generation;
    return searchOnlineSources<OnlineSourceSession<Object?>>(
      runs: <OnlineSearchRun<OnlineSourceSession<Object?>>>[
        for (final _Entry entry in entries) entry.run,
      ],
      query: query,
      isCancelled: () => !mounted || generation != _generation,
      onRunUpdated: (OnlineSearchRun<OnlineSourceSession<Object?>> run) {
        for (final _Entry entry in entries) {
          if (identical(entry.run, run)) entry.catalog.reportOutcome(run.error);
        }
        setState(() {});
      },
    );
  }

  Future<void> _retry(_Entry entry) async {
    final String? query = _query;
    if (!mounted || query == null || !_entries.contains(entry)) return;
    setState(() {
      entry.run
        ..status = OnlineSearchRunStatus.loading
        ..error = null;
    });
    await _run(<_Entry>[entry], query);
  }

  Future<void> _resolve(_Entry entry, OnlineSourceAttention attention) async {
    try {
      if (await entry.catalog.resolveAttention(context, attention)) {
        await _retry(entry);
      }
    } on Object catch (error, stack) {
      FushiToast.show(
        msg: describeOnlineSourceError(
          error,
          logTag: 'OnlineSearch',
          stackTrace: stack,
        ),
        severity: ToastSeverity.error,
      );
    }
  }

  @override
  Widget build(BuildContext context) => FushiPageScaffold(
    masthead: true,
    title: t.manga_global_search_title,
    headerBottom: Padding(
      padding: const EdgeInsets.only(top: 8),
      // 「提交才搜」：全源扇出代价高，不做边打边搜，onChanged 空转。
      child: FushiSearchField(
        fieldKey: ValueKey<String>('${widget.keyPrefix}_field'),
        size: FushiSearchFieldSize.page,
        focusId: widget.focusId,
        controller: _searchController,
        focusNode: _searchFocus,
        autofocus: widget.initialQuery == null,
        hintText: t.manga_global_search_hint,
        onChanged: (String _) {},
        onSubmitted: (String _) => _search(),
        onClear: _searchController.clear,
      ),
    ),
    // 页头浮在正文上（extendBodyBehindHeader 默认开）：正文用 body 子树里的
    // context 构建，才读得到脚手架下发的顶部让位。
    body: Builder(builder: _buildBody),
  );

  Widget _buildBody(BuildContext context) {
    if (_entries.isEmpty) {
      final VoidCallback? onOpenSources = widget.onOpenSources;
      return SafeArea(
        bottom: false,
        child: FushiPlaceholderMessage(
          icon: FushiIcons.travelExplore,
          message: widget.noSourcesMessage ?? t.online_search_no_sources,
          action: onOpenSources == null
              ? null
              : FushiFilledButton.tonalIcon(
                  key: ValueKey<String>('${widget.keyPrefix}_open_sources'),
                  onPressed: onOpenSources,
                  // 与「已装来源」同一个图标：去的是来源，不是扩展。
                  icon: const FushiIcon(FushiIcons.checklist),
                  label: Text(t.manga_global_search_open_sources),
                ),
        ),
      );
    }
    if (_query == null) {
      return SafeArea(
        bottom: false,
        child: FushiPlaceholderMessage(
          icon: FushiIcons.search,
          message: t.online_search_prompt,
        ),
      );
    }
    final double page = FushiDesignTokens.of(context).spacing.page;
    return FushiEntranceScope(
      replayKey: _generation,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final bool wide = constraints.maxWidth >= kOnlineSearchWideBreakpoint;
          return ListView.builder(
            // BUG-2440：scaffold 的 body 不再扣底部安全区，最后一行得靠这里补出
            // 手势条那一段。
            padding: withBottomSafeInset(
              context,
              EdgeInsets.fromLTRB(
                page,
                8 + MediaQuery.paddingOf(context).top,
                page,
                page,
              ),
            ),
            itemCount: _entries.length,
            itemBuilder: (BuildContext context, int index) =>
                FushiStaggeredEntrance(
                  index: index,
                  child: _buildRow(context, index, wide: wide),
                ),
          );
        },
      ),
    );
  }

  /// 状态小字：几部 / 正在搜索 / 没搜成 / 没有结果。
  String _statusText(OnlineSearchRun<OnlineSourceSession<Object?>> run) =>
      switch (run.status) {
        OnlineSearchRunStatus.loading => t.online_search_searching,
        OnlineSearchRunStatus.done => t.online_search_hit_count(
          n: run.items.length,
        ),
        OnlineSearchRunStatus.empty => t.online_search_no_result,
        OnlineSearchRunStatus.failed => t.online_search_failed,
      };

  Widget _buildRow(BuildContext context, int index, {required bool wide}) {
    final _Entry entry = _entries[index];
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool failed = entry.run.status == OnlineSearchRunStatus.failed;
    final TextStyle statusStyle = context.fushiType.bodyMedium.copyWith(
      color: failed ? scheme.error : scheme.onSurfaceVariant,
    );
    final Widget name = Text(
      entry.catalog.title,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: context.fushiType.titleMedium.copyWith(
        fontWeight: FontWeight.w700,
      ),
    );
    final Widget status = Text(
      _statusText(entry.run),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: statusStyle,
    );
    final Widget body = AnimatedSwitcher(
      duration: fushiMotionDuration(context, FushiMotion.short),
      layoutBuilder: (Widget? current, List<Widget> previous) => Stack(
        alignment: AlignmentDirectional.centerStart,
        children: <Widget>[...previous, ?current],
      ),
      child: KeyedSubtree(
        key: ValueKey<OnlineSearchRunStatus>(entry.run.status),
        child: _buildRowBody(context, entry),
      ),
    );
    return Semantics(
      key: ValueKey<String>('${widget.keyPrefix}_row_$index'),
      container: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: index == 0
              ? null
              : Border(top: BorderSide(color: scheme.outlineVariant)),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 14),
          child: wide
              ? Row(
                  children: <Widget>[
                    SizedBox(
                      width: 200,
                      child: Row(
                        spacing: 14,
                        children: <Widget>[
                          FushiPolygonMark(name: entry.catalog.title),
                          Expanded(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[name, status],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 24),
                    Expanded(child: body),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 10,
                  children: <Widget>[
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      spacing: 10,
                      children: <Widget>[
                        Flexible(child: name),
                        status,
                      ],
                    ),
                    body,
                  ],
                ),
        ),
      ),
    );
  }

  Widget _buildRowBody(BuildContext context, _Entry entry) =>
      switch (entry.run.status) {
        OnlineSearchRunStatus.loading => _buildStrip(
          context,
          entry.catalog,
          count: 6,
          itemBuilder: (BuildContext context, int _) =>
              const FushiSkeletonShimmer(
                child: FushiSkeleton(
                  borderRadius: BorderRadius.all(Radius.circular(12)),
                ),
              ),
        ),
        OnlineSearchRunStatus.done => _buildStrip(
          context,
          entry.catalog,
          count: entry.run.items.length,
          titleOf: (int index) => entry.catalog.titleOf(entry.run.items[index]),
          onTap: (int index) =>
              entry.catalog.open(context, entry.run.items[index]),
          itemBuilder: (BuildContext context, int index) =>
              entry.catalog.buildCover(context, entry.run.items[index]),
        ),
        OnlineSearchRunStatus.empty => _message(
          context,
          t.online_search_no_match,
        ),
        OnlineSearchRunStatus.failed => _buildFailure(context, entry),
      };

  Widget _message(BuildContext context, String text) => Text(
    text,
    style: context.fushiType.bodyMedium.copyWith(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    ),
  );

  Widget _buildFailure(BuildContext context, _Entry entry) {
    final Object error = entry.run.error!;
    final OnlineSourceAttention? attention = entry.catalog.attentionOf(error);
    final ({String message, String action, VoidCallback onTap}) view =
        switch (attention?.kind) {
          OnlineSourceAttentionKind.verify => (
            message: t.online_search_needs_verify,
            action: t.online_source_verify,
            onTap: () => unawaited(_resolve(entry, attention!)),
          ),
          OnlineSourceAttentionKind.login => (
            message: t.online_search_needs_login,
            action: t.mihon_source_login,
            onTap: () => unawaited(_resolve(entry, attention!)),
          ),
          null => (
            message: entry.catalog.describeError(error),
            action: t.retry,
            onTap: () => unawaited(_retry(entry)),
          ),
        };
    return Wrap(
      spacing: 16,
      runSpacing: 10,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        _message(context, view.message),
        FushiFilledButton.tonal(
          size: FushiButtonSize.s,
          onPressed: view.onTap,
          child: Text(view.action),
        ),
      ],
    );
  }

  /// 横滑的一排封面；[titleOf] 为 null 是骨架。
  Widget _buildStrip(
    BuildContext context,
    OnlineSourceCatalog<Object?> catalog, {
    required int count,
    required IndexedWidgetBuilder itemBuilder,
    String Function(int index)? titleOf,
    ValueChanged<int>? onTap,
  }) {
    final double aspect = onlineBrowseCoverShape(
      catalog.coverMaterial,
    ).aspectRatio;
    // 上下各留一点悬停抬升余量。
    const double liftRoom = kOnlineSearchCardWidth * 0.04;
    return SizedBox(
      height:
          OnlineWorkCard.heightFor(
            context,
            width: kOnlineSearchCardWidth,
            aspectRatio: aspect,
          ) +
          liftRoom * 2,
      child: ShelfCoverMaterialScope(
        material: catalog.coverMaterial,
        // 桌面端默认 dragDevices 不含 mouse，横向滚动区必须包这层才能用鼠标左键
        // 拖动平移（横向滚动守卫）。
        child: HorizontalDragScrollable(
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            physics: titleOf == null
                ? const NeverScrollableScrollPhysics()
                : null,
            padding: const EdgeInsets.symmetric(vertical: liftRoom),
            itemCount: count,
            separatorBuilder: (BuildContext context, int _) =>
                const SizedBox(width: 14),
            itemBuilder: (BuildContext context, int index) => SizedBox(
              width: kOnlineSearchCardWidth,
              child: titleOf == null
                  ? Align(
                      alignment: Alignment.topCenter,
                      child: AspectRatio(
                        aspectRatio: aspect,
                        child: itemBuilder(context, index),
                      ),
                    )
                  : OnlineWorkCard(
                      title: titleOf(index),
                      aspectRatio: aspect,
                      onTap: () => onTap?.call(index),
                      cover: itemBuilder(context, index),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
