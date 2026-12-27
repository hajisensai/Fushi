import 'dart:async';

import 'package:flutter/foundation.dart' show precisionErrorTolerance;
import 'package:flutter/rendering.dart'
    show
        RenderAbstractViewport,
        RenderSliverMultiBoxAdaptor,
        RenderViewport,
        ScrollDirection;

import 'package:material_ui/material_ui.dart';
import 'package:just_audio/just_audio.dart';
import 'package:fushi_asr_core/asr_core.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/linear_shuffle_order.dart';
import 'package:fushi/src/media/audiobook/live_transcript.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_hover_lift.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

Future<void> showLiveTranscript(
  BuildContext context,
  LiveTranscript source,
) async {
  await showAppDialog<void>(
    context: context,
    builder: (BuildContext context) => FushiDialogFrame(
      maxWidth: 680,
      scrollable: false,
      padding: const EdgeInsets.all(12),
      child: _Reader(source),
    ),
  );
}

/// 跟读窗口只持有试听播放器。关闭不终止转录，换稿也不重载播放源。
class _Reader extends StatefulWidget {
  const _Reader(this.source);
  final LiveTranscript source;

  @override
  State<_Reader> createState() => _ReaderState();
}

class _ReaderState extends State<_Reader> with StateResourceScope<_Reader> {
  final AudioPlayer _player = AudioPlayer();
  final TranscriptCursor _cursor = TranscriptCursor();
  bool _loading = false;
  bool _pending = false;

  /// 文稿与音频各自失败、各自恢复：一边成功不能抹掉另一边仍在的错误。
  bool _transcriptFailed = false;
  bool _audioFailed = false;
  bool _ready = false;
  bool _follow = true;
  int _active = -1;
  int _anchor = 0;
  bool _waiting = false;

  /// await 之后还能不能动界面与播放器：成了孤儿的 State `mounted` 恒为 true，只看它
  /// 挡不住（见 [StateResourceScope]）。
  bool get _live => mounted && !resourcesReleased;

  @override
  void initState() {
    super.initState();
    // 逆序撤销：先撤下面挂在播放器上的订阅，最后才释放播放器。
    onTeardown(() => unawaited(_player.dispose()));
    listenTo(widget.source, _refresh);
    ownSubscription(_player.positionStream.listen((Duration _) => _locate()));
    ownSubscription(_player.currentIndexStream.listen((int? _) => _locate()));
    ownSubscription(
      _player.playerStateStream.listen((PlayerState _) {
        if (_live) setState(() {});
      }),
    );
    _refresh();
    unawaited(_runAudio(_open));
  }

  Future<void> _open() async {
    final List<AudioSource> sources = widget.source.paths
        .map((String path) => AudioSource.file(path))
        .toList();
    await _player.setAudioSource(
      sources.length == 1
          ? sources.single
          : concatenateAudiobookSources(sources),
    );
    if (_live) setState(() => _ready = true);
  }

  /// 音频错误属于最近一次操作：每次操作开始时清掉，失败再置上。不能等操作成功才清，
  /// `play()` 在部分平台要到暂停或播完才返回，那样整段播放期间都会挂着旧错误。
  Future<void> _runAudio(Future<void> Function() action) async {
    if (_audioFailed) setState(() => _audioFailed = false);
    try {
      await action();
    } catch (error, stack) {
      debugPrint('Live audiobook audio: $error\n$stack');
      if (_live) setState(() => _audioFailed = true);
    }
  }

  void _refresh() {
    _pending = true;
    if (!_loading) unawaited(_drainRefreshes());
  }

  /// 逐轮处理失败：某一轮读取出错时，读取期间到达的通知（可能就是最后一次的完成通知）
  /// 仍要接着消费，否则完整稿永远换不上。
  Future<void> _drainRefreshes() async {
    _loading = true;
    while (_live && _pending) {
      _pending = false;
      try {
        await _cursor.refresh(widget.source);
        _transcriptFailed = false;
      } catch (error, stack) {
        debugPrint('Live audiobook transcript: $error\n$stack');
        _transcriptFailed = true;
      }
      _locate(force: true);
    }
    _loading = false;
  }

  void _locate({bool force = false}) {
    if (!_live) return;
    final int file = _player.currentIndex ?? 0;
    final int ms = _player.position.inMilliseconds;
    final int active = _cursor.active(file, ms);
    final AsrCue? last = _cursor.cues.lastOrNull;
    final bool waiting =
        last == null ||
        file > last.audioFileIndex ||
        (file == last.audioFileIndex && ms >= last.endMs);
    if (!force && active == _active && waiting == _waiting) return;
    setState(() {
      _active = active;
      _waiting = waiting;
      _anchor = transcriptIndexAt(_cursor.cues, file, ms);
    });
  }

  bool get _ended => _player.processingState == ProcessingState.completed;
  bool get _playing => _player.playing && !_ended;

  Future<void> _toggle() async {
    if (_playing) return _player.pause();
    if (_ended) await _player.seek(Duration.zero, index: 0);
    if (_live) await _play();
  }

  /// just_audio 的平台播放请求失败后 `playing` 仍停在 true，不退回来的话按钮一直显示
  /// 「暂停」，点句跳播也会以为正在播而不再请求播放。
  Future<void> _play() async {
    try {
      await _player.play();
    } catch (_) {
      await _player.pause();
      rethrow;
    }
  }

  Future<void> _seek(AsrCue cue) async {
    await _player.seek(
      Duration(milliseconds: cue.startMs),
      index: cue.audioFileIndex,
    );
    if (!_live) return;
    _follow = true;
    _locate(force: true);
    if (!_playing) await _play();
  }

  String get _status {
    if (_transcriptFailed || _audioFailed) {
      return t.audiobook_transcribe_preview_error;
    }
    if (_cursor.complete) return t.audiobook_transcribe_final;
    if (widget.source.stopped) return t.audiobook_transcribe_stopped;
    if (_waiting) return t.audiobook_transcribe_waiting;
    return t.audiobook_transcribe_status_transcribing;
  }

  @override
  Widget build(BuildContext context) => Column(
    children: <Widget>[
      Row(
        children: <Widget>[
          Expanded(
            child: Text(
              t.audiobook_transcribe_read,
              style: context.fushiType.titleMedium,
            ),
          ),
          FushiIconButton(
            icon: FushiIcons.close,
            tooltip: t.dialog_close,
            onTap: () => Navigator.pop(context),
          ),
        ],
      ),
      Expanded(
        child: FushiEntranceScope(
          child: TranscriptLines(
            cues: _cursor.cues,
            active: _active,
            anchor: _anchor,
            follow: _follow,
            onBrowse: () {
              if (_follow) setState(() => _follow = false);
            },
            onSeek: _ready
                ? (AsrCue cue) => unawaited(_runAudio(() => _seek(cue)))
                : null,
          ),
        ),
      ),
      Row(
        children: <Widget>[
          FushiIconButton(
            icon: _playing ? FushiIcons.pause : FushiIcons.play,
            tooltip: _playing ? t.pause : t.play,
            enabled: _ready,
            onTap: () => unawaited(_runAudio(_toggle)),
          ),
          Expanded(child: Text(_status, style: context.fushiType.bodySmall)),
          FushiIconButton(
            icon: FushiIcons.sync,
            tooltip: t.audiobook_transcribe_follow,
            selected: _follow,
            onTap: () {
              _follow = true;
              _locate(force: true);
            },
          ),
        ],
      ),
    ],
  );
}

/// 双向列表：以一句为中心往两头排，无需提前测量长书中所有变高的句子。行的外观来自
/// [FushiListItem]，列表本身与设计系统无关。
///
/// 中心只在两种时候换：
/// - 跟随时换了句（或重新打开跟随）：正在读的一句居中；
/// - 稿子换了一份（插入新批次、换最终稿）而不必居中：以屏幕上最靠前的一句为中心、留在
///   原来的位置。同一个下标在新稿里可能已是别的句子，所以按时刻找回这一句，不沿用下标。
class TranscriptLines extends StatefulWidget {
  const TranscriptLines({
    required this.cues,
    required this.active,
    required this.anchor,
    required this.follow,
    required this.onBrowse,
    required this.onSeek,
    super.key,
  });

  /// 不就地修改：内容变了就是新的一份。
  final List<AsrCue> cues;

  /// 正在读的一句，-1 = 没有。
  final int active;

  /// 播放位置所在、或在它之前最近的一句。
  final int anchor;

  /// 正在读的一句是否保持居中。
  final bool follow;

  /// 列表被带离居中的位置（手指、滚轮、滚动条，或键盘焦点走到视口外）。
  final VoidCallback onBrowse;
  final ValueChanged<AsrCue>? onSeek;

  @override
  State<TranscriptLines> createState() => _TranscriptLinesState();
}

class _TranscriptLinesState extends State<TranscriptLines> {
  /// 中心句的下标，与它的顶边在视口里的比例位置。
  late int _center;
  late double _align;

  // 换中心就换一套 key：两段 sliver 记着按旧中心量出的偏移，不能沿用。句子行自己是
  // GlobalKey，跟着搬过去，焦点与悬停不丢。
  late GlobalKey _before;
  late GlobalKey _after;
  Key _view = UniqueKey();

  @override
  void initState() {
    super.initState();
    _centerPlaying();
  }

  @override
  void didUpdateWidget(TranscriptLines oldWidget) {
    super.didUpdateWidget(oldWidget);
    final bool changed = !identical(oldWidget.cues, widget.cues);
    final bool moved =
        widget.active >= 0 && (changed || widget.active != oldWidget.active);
    if (widget.follow && (moved || !oldWidget.follow)) {
      _centerPlaying();
    } else if (changed) {
      _holdVisible(oldWidget.cues);
    }
  }

  void _place(int center, double align) {
    _center = center;
    _align = align;
    _before = GlobalKey();
    _after = GlobalKey();
  }

  void _centerPlaying() {
    _place(widget.anchor, widget.anchor == 0 ? 0 : 0.32);
    // 新的滚动位置从 0 起：正在进行的惯性滚动到此为止。
    _view = UniqueKey();
  }

  /// 旧稿 [old] 还在屏幕上：量出最靠前的一句，让它在新稿里留在原处。
  void _holdVisible(List<AsrCue> old) {
    final RenderViewport view =
        RenderAbstractViewport.of(_sliver(_after)!) as RenderViewport;
    final double height = view.size.height;
    AsrCue? cue;
    double top = 0;
    for (final (int index, double rowTop) in _rows(view)) {
      if (rowTop >= height) break;
      cue = old[index];
      top = rowTop;
      // 到第一句露出开头的为止；一句就盖满视口时停在那一句，此时 top 为负。
      if (rowTop > -precisionErrorTolerance) break;
    }
    if (cue == null) return _place(0, 0);
    _place(
      transcriptIndexAt(widget.cues, cue.audioFileIndex, cue.startMs),
      top > 0 ? top / height : 0,
    );
    final double pixels = top < 0 ? -top : 0;
    if (pixels == 0 &&
        view.offset.userScrollDirection == ScrollDirection.idle) {
      // 没有人在拖：键盘焦点带起的滚动动画记着旧坐标里的终点，随旧位置一起丢掉。
      _view = UniqueKey();
    } else {
      // 手指或惯性还在带着列表走：平移坐标，滚动接着走。
      view.offset.correctBy(pixels - view.offset.pixels);
    }
  }

  RenderSliverMultiBoxAdaptor? _sliver(GlobalKey key) =>
      key.currentContext?.findRenderObject() as RenderSliverMultiBoxAdaptor?;

  /// 已经排好的句子：下标，与顶边到视口顶的距离，按下标升序。
  List<(int, double)> _rows(RenderViewport view) {
    List<(int, double)> of(GlobalKey key, int Function(int child) index) {
      final RenderSliverMultiBoxAdaptor? sliver = _sliver(key);
      return <(int, double)>[
        for (
          RenderBox? row = sliver?.firstChild;
          row != null;
          row = sliver!.childAfter(row)
        )
          (
            index(sliver!.indexOf(row)),
            row.localToGlobal(Offset.zero, ancestor: view).dy,
          ),
      ];
    }

    return <(int, double)>[
      ...of(_before, (int i) => _center - 1 - i).reversed,
      ...of(_after, (int i) => _center + i),
    ];
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollNotification>(
      onNotification: (ScrollNotification n) {
        if (n is ScrollUpdateNotification ||
            (n is UserScrollNotification &&
                n.direction != ScrollDirection.idle)) {
          widget.onBrowse();
        }
        return false;
      },
      child: CustomScrollView(
        key: _view,
        center: _after,
        anchor: _align,
        slivers: <Widget>[
          if (_center > 0)
            SliverList.builder(
              key: _before,
              itemCount: _center,
              itemBuilder: (BuildContext context, int i) =>
                  _line(_center - i - 1, i),
            ),
          SliverList.builder(
            key: _after,
            itemCount: widget.cues.length - _center,
            itemBuilder: (BuildContext context, int i) => _line(_center + i, i),
          ),
        ],
      ),
    );
  }

  Widget _line(int index, int order) {
    final AsrCue cue = widget.cues[index];
    return FushiStaggeredEntrance(
      key: GlobalObjectKey(cue),
      index: order,
      child: FushiHoverLift(
        scale: 1.01,
        builder: (BuildContext context, bool _) => FushiPressScale(
          child: FushiListItem(
            selected: index == widget.active,
            selectedShape: FushiListItemSelectedShape.tonalPill,
            titleMaxLines: null,
            title: Text(cue.text),
            onTap: widget.onSeek == null ? null : () => widget.onSeek!(cue),
          ),
        ),
      ),
    );
  }
}
