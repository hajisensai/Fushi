import 'dart:async';

import 'package:flutter/rendering.dart' show ScrollDirection;

import 'package:material_ui/material_ui.dart';
import 'package:just_audio/just_audio.dart';
import 'package:fushi_asr_core/asr_core.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/linear_shuffle_order.dart';
import 'package:fushi/src/media/audiobook/live_transcript.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart';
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
  int _recenter = 0;
  int _active = -1;
  int _anchor = 0;
  bool _waiting = false;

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
        if (mounted) setState(() {});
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
    if (mounted) setState(() => _ready = true);
  }

  /// 音频错误属于最近一次操作：每次操作开始时清掉，失败再置上。不能等操作成功才清，
  /// `play()` 在部分平台要到暂停或播完才返回，那样整段播放期间都会挂着旧错误。
  Future<void> _runAudio(Future<void> Function() action) async {
    if (_audioFailed) setState(() => _audioFailed = false);
    try {
      await action();
    } catch (error, stack) {
      debugPrint('Live audiobook audio: $error\n$stack');
      if (mounted) setState(() => _audioFailed = true);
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
    while (mounted && _pending) {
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
    if (!mounted) return;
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
      if (_follow && active >= 0) _anchor = active;
      if (_anchor >= _cursor.cues.length) _anchor = 0;
    });
  }

  bool get _ended => _player.processingState == ProcessingState.completed;
  bool get _playing => _player.playing && !_ended;

  Future<void> _toggle() async {
    if (_playing) return _player.pause();
    if (_ended) await _player.seek(Duration.zero, index: 0);
    if (mounted) await _play();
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
    _follow = true;
    _recenter++;
    await _player.seek(
      Duration(milliseconds: cue.startMs),
      index: cue.audioFileIndex,
    );
    if (!mounted) return;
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
            key: ValueKey<int>(_recenter),
            cues: _cursor.cues,
            active: _active,
            anchor: _anchor,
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
              _recenter++;
              _locate(force: true);
            },
          ),
        ],
      ),
    ],
  );
}

/// 与外观无关的双向列表。以当前句为中心，无需提前测量长书中所有变高的句子。
class TranscriptLines extends StatelessWidget {
  const TranscriptLines({
    required this.cues,
    required this.active,
    required this.anchor,
    required this.onBrowse,
    required this.onSeek,
    super.key,
  });
  final List<AsrCue> cues;
  final int active;
  final int anchor;
  final VoidCallback onBrowse;
  final ValueChanged<AsrCue>? onSeek;

  @override
  Widget build(BuildContext context) {
    const Key center = ValueKey<String>('transcript-center');
    return NotificationListener<UserScrollNotification>(
      onNotification: (UserScrollNotification n) {
        if (n.direction != ScrollDirection.idle) onBrowse();
        return false;
      },
      child: CustomScrollView(
        key: ValueKey<int>(anchor),
        center: center,
        anchor: anchor == 0 ? 0 : 0.32,
        slivers: <Widget>[
          if (anchor > 0)
            SliverList.builder(
              itemCount: anchor,
              itemBuilder: (BuildContext context, int i) =>
                  _line(context, anchor - i - 1, i),
            ),
          SliverList.builder(
            key: center,
            itemCount: cues.length - anchor,
            itemBuilder: (BuildContext context, int i) =>
                _line(context, anchor + i, i),
          ),
        ],
      ),
    );
  }

  Widget _line(BuildContext context, int index, int order) {
    final AsrCue cue = cues[index];
    final ColorScheme colors = Theme.of(context).colorScheme;
    return FushiStaggeredEntrance(
      index: order,
      child: FushiHoverLift(
        builder: (BuildContext context, bool hovering) => FushiPressScale(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onSeek == null ? null : () => onSeek!(cue),
            child: Container(
              alignment: AlignmentDirectional.centerStart,
              constraints: const BoxConstraints(minHeight: 48),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                borderRadius: FushiM3eShape.smallRadius,
                color: index == active
                    ? colors.primaryContainer
                    : hovering
                    ? FushiDesignTokens.of(context).surfaces.search
                    : null,
              ),
              child: Text(
                cue.text,
                style: context.fushiType.bodyLarge.copyWith(
                  color: index == active
                      ? colors.onPrimaryContainer
                      : colors.onSurface,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
