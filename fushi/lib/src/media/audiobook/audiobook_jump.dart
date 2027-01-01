import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/jump_history.dart' show JumpSource;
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

/// 字幕列表的数据：优先整书 cue，没有时退当前章。按原句对象认句——音轨之间的毫秒会
/// 重新起算，不能按时间认。
List<AudioCue> audiobookListCues(AudiobookPlayerController controller) =>
    controller.allBookCuesSnapshot.isNotEmpty
    ? controller.allBookCuesSnapshot
    : controller.chapterCuesSnapshot;

/// 字幕列表里点一句：音频跳过去，阅读器也翻到那里。列表关掉的那一拍控制器可能已换书
/// （或已释放），那时这一句不再属于它，不跳。
Future<void> jumpToAudiobookCue(
  AudiobookPlayerController controller,
  AudioCue cue,
) async {
  if (!controller.canJumpIn(controller.audiobook)) return;
  if (!audiobookListCues(controller).contains(cue)) return;
  await controller.skipToCue(cue, revealReader: true);
}

/// 贴边播放条上的两颗跳转键：按时间跳、打开字幕列表。
class AudiobookJumpActions extends StatelessWidget {
  const AudiobookJumpActions({
    required this.controller,
    this.onOpenCueList,
    this.color,
    super.key,
  });
  final AudiobookPlayerController controller;

  /// 打开字幕列表（EPUB 是有声书面板的「字幕」页，PDF 是弹层）；null 不画这颗键。
  final VoidCallback? onOpenCueList;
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
      if (onOpenCueList != null && audiobookListCues(controller).isNotEmpty)
        FushiIconButtonControl(
          key: const ValueKey<String>('audiobook_jump_cues'),
          icon: const FushiIcon(FushiIcons.subtitles),
          color: color,
          paddedTapTarget: true,
          tooltip: t.video_subtitle_list,
          onPressed: onOpenCueList,
        ),
    ],
  );
}
