import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/jump_history.dart' show JumpSource;
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_engine/utils/misc/fushi_time_format.dart';

/// 手动跳转按整书时间轴，允许单填秒数或累计分钟，支持中文全角冒号。
int? audiobookJumpMs(String input, Duration total) {
  final List<String> parts = input.trim().replaceAll('：', ':').split(':');
  if (parts.length > 3 || total <= Duration.zero) return null;
  int seconds = 0;
  for (int i = 0; i < parts.length; i++) {
    final String part = parts[i];
    if (!RegExp(r'^\d+$').hasMatch(part)) return null;
    final int? value = int.tryParse(part);
    if (value == null || (i > 0 && (part.length > 2 || value >= 60))) {
      return null;
    }
    if (seconds > total.inSeconds ~/ 60 || value > total.inSeconds) return null;
    seconds = seconds * 60 + value;
    if (seconds > total.inSeconds) return null;
  }
  return seconds * 1000;
}

Future<void> showAudiobookTimeJump(
  BuildContext context,
  AudiobookPlayerController controller,
) async {
  final Audiobook? book = controller.audiobook;
  final Duration total = controller.totalDuration;
  if (total <= Duration.zero) return;
  final String? input = await showFushiTextInputDialog(
    context: context,
    title: t.audiobook_jump_time,
    icon: FushiIcons.schedule,
    initialValue: FushiTimeFormat.clock(
      Duration(milliseconds: controller.globalPosition.sinkMs),
    ),
    message: '0:00 – ${FushiTimeFormat.clock(total)}',
    hintText: t.audiobook_jump_time_hint,
    validator: (String value) => audiobookJumpMs(value, total) == null
        ? t.audiobook_jump_time_hint
        : null,
  );
  if (input == null || !context.mounted || !controller.canJumpIn(book)) return;
  final int? ms = audiobookJumpMs(input, controller.totalDuration);
  if (ms != null) {
    await controller.seekGlobalMs(ms, jumpSource: JumpSource.positionJump);
  }
}

/// 全书表按原句身份定位。音轨之间的毫秒会重新起算，不能按时间去重。
List<AudioCue> _jumpCues(AudiobookPlayerController controller) =>
    controller.allBookCuesSnapshot.isNotEmpty
    ? controller.allBookCuesSnapshot
    : controller.chapterCuesSnapshot;

Future<void> showAudiobookCueList(
  BuildContext context,
  AudiobookPlayerController controller,
) async {
  final Audiobook? book = controller.audiobook;
  final List<AudioCue> cues = _jumpCues(controller);
  if (cues.isEmpty) return;
  final int current = controller.allBookCuesSnapshot.isNotEmpty
      ? controller.lyricsCueAllBookIdx
      : controller.currentCueIdx;
  final AudioCue? cue = await showAppDialog<AudioCue>(
    context: context,
    builder: (BuildContext context) =>
        _CueDialog(controller: controller, cues: cues, current: current),
  );
  if (cue == null || !context.mounted || !controller.canJumpIn(book)) return;
  if (!_jumpCues(controller).contains(cue)) return;
  await controller.skipToCue(cue, revealReader: true);
}

class AudiobookJumpActions extends StatelessWidget {
  const AudiobookJumpActions({required this.controller, this.color, super.key});
  final AudiobookPlayerController controller;
  final Color? color;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: <Widget>[
      if (controller.totalDuration > Duration.zero)
        FushiIconButtonControl(
          key: const ValueKey<String>('audiobook_jump_time'),
          icon: const FushiIcon(FushiIcons.schedule),
          color: color,
          paddedTapTarget: true,
          tooltip: t.audiobook_jump_time,
          onPressed: () =>
              unawaited(showAudiobookTimeJump(context, controller)),
        ),
      if (_jumpCues(controller).isNotEmpty)
        FushiIconButtonControl(
          key: const ValueKey<String>('audiobook_jump_cues'),
          icon: const FushiIcon(FushiIcons.subtitles),
          color: color,
          paddedTapTarget: true,
          tooltip: t.video_subtitle_list,
          onPressed: () => unawaited(showAudiobookCueList(context, controller)),
        ),
    ],
  );
}

class _CueDialog extends StatefulWidget {
  const _CueDialog({
    required this.controller,
    required this.cues,
    required this.current,
  });
  final AudiobookPlayerController controller;
  final List<AudioCue> cues;
  final int current;
  @override
  State<_CueDialog> createState() => _CueDialogState();
}

class _CueDialogState extends State<_CueDialog> {
  static const double _minRowHeight = 76;
  ScrollController? _scroll;

  double _rowExtentFor(BuildContext context) {
    final TextScaler scaler = MediaQuery.textScalerOf(context);
    final TextStyle? titleStyle = Theme.of(context).textTheme.bodyLarge;
    final double fontSize = titleStyle?.fontSize ?? 16.0;
    final double lineHeight =
        scaler.scale(fontSize) * (titleStyle?.height ?? 1.4);
    return math.max(_minRowHeight, (lineHeight * 2 + 28.0).ceilToDouble());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_scroll == null) {
      final double extent = _rowExtentFor(context);
      _scroll = ScrollController(
        initialScrollOffset: widget.current > 0 ? widget.current * extent : 0,
        keepScrollOffset: false,
      );
    }
  }

  @override
  void dispose() {
    _scroll?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Size screen = MediaQuery.sizeOf(context);
    final double dialogWidth = math.min(
      540.0,
      math.max(240.0, screen.width - 32.0),
    );
    final double dialogHeight = math.min(
      600.0,
      math.max(240.0, screen.height - 32.0),
    );
    final double rowExtent = _rowExtentFor(context);
    return FushiDialog(
      insetPadding: const EdgeInsets.all(16),
      child: SizedBox(
        width: dialogWidth,
        height: dialogHeight,
        child: Column(
          children: <Widget>[
            Padding(
              padding: const EdgeInsetsDirectional.only(
                start: 20,
                end: 4,
                top: 4,
              ),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      t.video_subtitle_list,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  FushiIconButtonControl(
                    icon: const FushiIcon(FushiIcons.close),
                    tooltip: t.dialog_close,
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            Expanded(
              child: FushiEntranceScope(
                child: ListView.builder(
                  controller: _scroll,
                  itemExtent: rowExtent,
                  itemCount: widget.cues.length,
                  itemBuilder: fushiStaggeredItemBuilder((
                    BuildContext context,
                    int index,
                  ) {
                    final AudioCue cue = widget.cues[index];
                    final int ms = widget.controller.globalMsOfCue(cue);
                    return FushiPressScale(
                      child: FushiListTileControl(
                        key: ValueKey<String>('audiobook_jump_cue_$index'),
                        selected: index == widget.current,
                        leading: Text(
                          FushiTimeFormat.clock(Duration(milliseconds: ms)),
                        ),
                        title: Text(
                          cue.text,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onTap: () => Navigator.of(context).pop(cue),
                      ),
                    );
                  }),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
