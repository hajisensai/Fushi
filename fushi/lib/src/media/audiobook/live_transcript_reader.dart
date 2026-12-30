import 'dart:async';

import 'package:flutter/rendering.dart' show ScrollDirection;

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

class _ReaderState extends State<_Reader> {
  final AudioPlayer _player = AudioPlayer();
  final TranscriptCursor _cursor = TranscriptCursor();
  final List<StreamSubscription<dynamic>> _subs =
      <StreamSubscription<dynamic>>[];
  bool _loading = false;
  bool _pending = false;
  bool _failed = false;
  bool _ready = false;
  bool _follow = true;
  int _recenter = 0;
  int _active = -1;
  int _anchor = 0;
  bool _waiting = false;

  @override
  void initState() {
    super.initState();
    widget.source.addListener(_refresh);
    _refresh();
    _subs.add(_player.positionStream.listen((Duration _) => _locate()));
    _subs.add(_player.currentIndexStream.listen((int? _) => _locate()));
    _subs.add(
      _player.playerStateStream.listen((PlayerState _) {
        if (mounted) setState(() {});
      }),
    );
    unawaited(_guard(_open));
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

  Future<void> _guard(Future<void> Function() action) async {
    try {
      await action();
    } catch (error, stack) {
      debugPrint('Live audiobook: $error\n$stack');
      if (mounted) setState(() => _failed = true);
    }
  }

  void _refresh() {
    _pending = true;
    if (_loading) return;
    _loading = true;
    unawaited(
      _guard(() async {
        try {
          while (mounted && _pending) {
            _pending = false;
            await _cursor.refresh(widget.source);
            if (mounted) _locate(force: true);
          }
        } finally {
          _loading = false;
        }
      }),
    );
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
    if (mounted) await _player.play();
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
    if (!_playing) await _player.play();
  }

  @override
  void dispose() {
    widget.source.removeListener(_refresh);
    for (final StreamSubscription<dynamic> sub in _subs) {
      unawaited(sub.cancel());
    }
    unawaited(_player.dispose());
    super.dispose();
  }

  String get _status {
    if (_failed) return t.audiobook_transcribe_preview_error;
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
                ? (AsrCue cue) => unawaited(_guard(() => _seek(cue)))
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
            onTap: () => unawaited(_guard(_toggle)),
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
                borderRadius: BorderRadius.circular(12),
                color: index == active
                    ? colors.primaryContainer
                    : hovering
                    ? colors.surfaceContainerHigh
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
