import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi/src/media/audiobook/audiobook_jump.dart';
import 'package:fushi/src/reader/reader_panel_chrome_kit.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_row_selector.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_engine/utils/misc/fushi_time_format.dart';
import 'package:material_ui/material_ui.dart';

/// 有声书列表此刻列什么。
enum ReaderAudiobookListTab { chapters, cues }

/// 当前句在 [audiobookListCues] 里的下标（-1 = 没有）。
int _currentCueOf(AudiobookPlayerController controller) =>
    controller.allBookCuesSnapshot.isNotEmpty
    ? controller.lyricsCueAllBookIdx
    : controller.currentCueIdx;

/// 有声书面板的「章节 | 字幕」列表，也单独给 PDF 阅读器的字幕列表用。
///
/// 一条滚动视图，[header] 是矮面板里与列表同滚的头部；切 [tab] 只换列表那一段
/// sliver，头部的状态不丢。两个页签各记各的滚动位置；字幕页第一次出现时直接停在
/// 当前句。当前行换了而旧的当前行正在视野里时跟过去，否则不动用户的位置。
///
/// 字幕行等高：一本书上万句，等高才能不逐句排版就跳到任意一句。
///
/// 行的外观是 [ReaderPanelListItem]（三种设计系统在那里分）。
class ReaderAudiobookList extends StatefulWidget {
  const ReaderAudiobookList({
    super.key,
    required this.tab,
    required this.controller,
    required this.onCue,
    this.chapterCount = 0,
    this.currentChapter = -1,
    this.chapterBuilder,
    this.header = const <Widget>[],
    this.padding = EdgeInsets.zero,
    this.entranceKey,
    this.emptyCues,
  });

  final ReaderAudiobookListTab tab;
  final AudiobookPlayerController? controller;
  final ValueChanged<AudioCue> onCue;

  final int chapterCount;

  /// 当前章在目录里的下标（-1 = 没有）。
  final int currentChapter;
  final IndexedWidgetBuilder? chapterBuilder;

  /// 列表之前的 sliver。
  final List<Widget> header;

  /// 列表行四周的留白（[header] 不受影响）。
  final EdgeInsets padding;

  /// 变化时重播一次错峰进场。
  final Object? entranceKey;

  /// 没有字幕时显示什么；null 用通用空状态。
  final Widget? emptyCues;

  @override
  State<ReaderAudiobookList> createState() => ReaderAudiobookListState();
}

class ReaderAudiobookListState extends State<ReaderAudiobookList>
    with StateResourceScope<ReaderAudiobookList> {
  /// 章节行高不定：目标行没被构建时最多估算几轮，收敛不了就放手。
  static const int _maxRevealAttempts = 12;

  final ScrollController _scroll = ScrollController();
  final GlobalKey _body = GlobalKey();

  /// 视野里（及缓存区内）的行，键带页签。
  final FushiMountedRows<(ReaderAudiobookListTab, int)> _rows =
      FushiMountedRows<(ReaderAudiobookListTab, int)>();

  /// 当前句换了：只有旧行与新行重建。
  final FushiRowSignal _cueSignal = FushiRowSignal();
  List<AudioCue> _cues = const <AudioCue>[];
  int _currentCue = -1;

  /// 各页签离开时的滚动位置。
  final Map<ReaderAudiobookListTab, double> _offsets =
      <ReaderAudiobookListTab, double>{};

  /// 递增即作废进行中的定位。
  int _revealRun = 0;

  @override
  void initState() {
    super.initState();
    onTeardown(_scroll.dispose);
    onTeardown(_cueSignal.dispose);
    _readCues();
    listenTo(widget.controller, _onController, slot: #controller);
    if (widget.tab == ReaderAudiobookListTab.cues) _reveal(animate: false);
  }

  @override
  void didUpdateWidget(ReaderAudiobookList oldWidget) {
    super.didUpdateWidget(oldWidget);
    final int oldCurrent = _currentIndex(oldWidget);
    final bool followed = _rowVisible(oldWidget.tab, oldCurrent);
    if (oldWidget.controller != widget.controller) {
      listenTo(widget.controller, _onController, slot: #controller);
    }
    _readCues();
    if (oldWidget.tab != widget.tab) {
      if (_scroll.hasClients) _offsets[oldWidget.tab] = _scroll.offset;
      final double? saved = _offsets[widget.tab];
      if (saved != null) {
        _afterLayout((ScrollPosition at) => at.jumpTo(_clamp(at, saved)));
      } else if (widget.tab == ReaderAudiobookListTab.cues) {
        _reveal(animate: false);
      } else {
        _afterLayout((ScrollPosition at) => at.jumpTo(at.minScrollExtent));
      }
    } else if (_currentIndex(widget) != oldCurrent && followed) {
      _reveal(animate: true);
    }
  }

  void _readCues() {
    final AudiobookPlayerController? ctrl = widget.controller;
    _cues = ctrl == null ? const <AudioCue>[] : audiobookListCues(ctrl);
    // 章节页不画当前句，不为它定位（整书没有当前句时那是一次逐句扫描）。
    _currentCue = ctrl == null || widget.tab != ReaderAudiobookListTab.cues
        ? -1
        : _currentCueOf(ctrl);
  }

  void _onController() {
    final List<AudioCue> cues = _cues;
    final int old = _currentCue;
    final bool followed =
        widget.tab == ReaderAudiobookListTab.cues &&
        _rowVisible(ReaderAudiobookListTab.cues, old);
    _readCues();
    if (!identical(cues, _cues)) {
      setState(() {});
      return;
    }
    if (_currentCue == old) return;
    _cueSignal.notify();
    if (followed) _reveal(animate: true);
  }

  int _currentIndex(ReaderAudiobookList from) => switch (from.tab) {
    ReaderAudiobookListTab.chapters => from.currentChapter,
    ReaderAudiobookListTab.cues => _currentCue,
  };

  /// 把当前章 / 当前句滚进视野。
  void revealCurrent() => _reveal(animate: true);

  bool _rowVisible(ReaderAudiobookListTab tab, int index) {
    if (index < 0 || !_scroll.hasClients) return false;
    final BuildContext? at = _rows.contextOf((tab, index));
    final RenderObject? row = at?.findRenderObject();
    if (row is! RenderBox || !row.attached || !row.hasSize) return false;
    final RenderAbstractViewport? viewport = RenderAbstractViewport.maybeOf(
      row,
    );
    if (viewport == null) return false;
    final ScrollPosition pos = _scroll.position;
    final double pinned = switch (_body.currentContext?.findRenderObject()) {
      final RenderSliver body => _pinnedBefore(viewport, body),
      _ => 0,
    };
    final double top = viewport.getOffsetToReveal(row, 0).offset - pos.pixels;
    return top < pos.viewportDimension - pinned && top + row.size.height > 0;
  }

  /// [body] 之前吸顶的头部有多高：那一段盖着列表，不算可视区。
  static double _pinnedBefore(
    RenderAbstractViewport viewport,
    RenderSliver body,
  ) {
    RenderObject sliver = body;
    while (sliver.parent != null && !identical(sliver.parent, viewport)) {
      sliver = sliver.parent!;
    }
    return viewport is RenderViewportBase && sliver is RenderSliver
        ? viewport.maxScrollObstructionExtentBefore(sliver)
        : 0;
  }

  static double _clamp(ScrollPosition at, double offset) =>
      offset.clamp(at.minScrollExtent, at.maxScrollExtent);

  void _afterLayout(void Function(ScrollPosition at) action) {
    final int run = ++_revealRun;
    schedulePostFrame((_) {
      if (!mounted || run != _revealRun || !_scroll.hasClients) return;
      action(_scroll.position);
    });
    // 减弱动态时没有别的东西请帧。
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _reveal({required bool animate}) {
    final int index = _currentIndex(widget);
    if (index < 0) return;
    _revealStep(index, 0, animate: animate);
  }

  void _revealStep(int index, int attempt, {required bool animate}) {
    _afterLayout((ScrollPosition pos) {
      final Duration duration = animate
          ? fushiMotionDuration(context, FushiMotion.medium)
          : Duration.zero;
      void moveTo(double offset) {
        final double target = _clamp(pos, offset);
        if (duration == Duration.zero) {
          pos.jumpTo(target);
        } else {
          unawaited(
            pos.animateTo(
              target,
              duration: duration,
              curve: FushiMotion.standard,
            ),
          );
        }
      }

      final RenderObject? body = _body.currentContext?.findRenderObject();
      if (body is! RenderSliver) return;
      final RenderAbstractViewport viewport = RenderAbstractViewport.of(body);
      final double pinned = _pinnedBefore(viewport, body);
      final double lead = math.max(pos.viewportDimension * 0.3, pinned + 8);
      final double start = body.constraints.precedingScrollExtent;
      if (widget.tab == ReaderAudiobookListTab.cues) {
        moveTo(start + index * _cueExtent(context) - lead);
        return;
      }
      final BuildContext? row = _rows.contextOf((widget.tab, index));
      if (row != null) {
        final RenderObject target = row.findRenderObject()!;
        // 只滚这条列表自己；沿祖先滚动会把整块面板一起推走。
        moveTo(viewport.getOffsetToReveal(target, 0).offset - (lead - pinned));
        return;
      }
      if (attempt >= _maxRevealAttempts || widget.chapterCount == 0) return;
      // 列表按已布局的行外推总高，跳过去后真实行参与平均，逐轮收敛。
      final double average =
          (body.geometry?.scrollExtent ?? 0) / widget.chapterCount;
      final double estimate = _clamp(pos, start + index * average - lead);
      if (attempt > 0 && (estimate - pos.pixels).abs() < 1) return;
      pos.jumpTo(estimate);
      _revealStep(index, attempt + 1, animate: animate);
    });
  }

  /// 字幕行高：两行正文 + 上下内距，随字号长高。
  double _cueExtent(BuildContext context) {
    final TextStyle? style = Theme.of(context).textTheme.bodyLarge;
    final double line =
        MediaQuery.textScalerOf(context).scale(style?.fontSize ?? 16) *
        (style?.height ?? 1.5);
    return math.max(
      readerPanelRowMinHeight(context),
      (line * 2 + 18).ceilToDouble(),
    );
  }

  Widget _row(int index, Widget child) => FushiStaggeredEntrance(
    index: index,
    child: FushiMountedRow<(ReaderAudiobookListTab, int)>(
      rows: _rows,
      row: (widget.tab, index),
      child: child,
    ),
  );

  Widget _cueRow(BuildContext context, int index) {
    final AudioCue cue = _cues[index];
    final int ms = widget.controller!.globalMsOfCue(cue);
    return _row(
      index,
      Center(
        child: FushiRowSelector<bool>(
          changes: _cueSignal,
          select: () => index == _currentCue,
          builder: (BuildContext context, bool current) => ReaderPanelListItem(
            key: ValueKey<String>('audiobook_jump_cue_$index'),
            title: cue.text,
            current: current,
            trailing: Text(
              FushiTimeFormat.clock(Duration(milliseconds: ms)),
              style: const TextStyle(
                fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
              ),
            ),
            onTap: () => widget.onCue(cue),
          ),
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    switch (widget.tab) {
      case ReaderAudiobookListTab.chapters:
        return SliverList.builder(
          key: _body,
          itemCount: widget.chapterCount,
          itemBuilder: (BuildContext context, int i) =>
              _row(i, widget.chapterBuilder!(context, i)),
        );
      case ReaderAudiobookListTab.cues:
        if (_cues.isEmpty) {
          return SliverToBoxAdapter(
            key: _body,
            child:
                widget.emptyCues ??
                ReaderPanelEmpty(
                  icon: FushiIcons.subtitles,
                  message: t.reader_audiobook_source_no_alignment,
                ),
          );
        }
        return SliverFixedExtentList.builder(
          key: _body,
          itemExtent: _cueExtent(context),
          itemCount: _cues.length,
          itemBuilder: _cueRow,
        );
    }
  }

  @override
  Widget build(BuildContext context) => CustomScrollView(
    key: const ValueKey<String>('fushi_audiobook_list'),
    controller: _scroll,
    slivers: <Widget>[
      ...widget.header,
      FushiEntranceScope(
        replayKey: (widget.tab, widget.entranceKey),
        child: SliverPadding(
          padding: widget.padding,
          sliver: _buildBody(context),
        ),
      ),
    ],
  );
}
