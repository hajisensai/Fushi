/// 配字幕的固定选项与核对报告的声明。实现在 app
/// `fushi/lib/src/ops/ctl_video_subtitle_choice_routes.dart`，CLI 命令在
/// `commands/video_subtitle_choice_commands.dart`，都引用这里的同一个对象。
library;

import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

/// 还没搜过在线字幕就要识别（HTTP 409）。
const String kSubtitleSearchRequiredCode = 'subtitle_search_required';

/// 搜过了，但要用户先在 Fushi 弹窗里选怎么办（HTTP 409）。
const String kSubtitleChoiceRequiredCode = 'subtitle_choice_required';

/// 弹窗没得到回答：用户点了取消、超时、没有窗口（HTTP 409）。
const String kSubtitleChoiceNotAnsweredCode = 'subtitle_choice_not_answered';

abstract final class VideoSubtitleChoiceOps {
  static const String formatQuestion = 'format';
  static const String missingQuestion = 'missing';

  static const OpParam question = OpParam.string(
    'question',
    description:
        'format = which file format to prefer, missing = what to do with '
        'videos that have no online subtitle.',
    required: true,
    enumValues: <String>[formatQuestion, missingQuestion],
  );

  static const OpParam bookUid = OpParam.string(
    'bookUid',
    description: 'Video bookUid (library item key without "video:").',
  );

  static const OpParam bookUids = OpParam.stringList(
    'bookUids',
    description:
        'question=missing only, required there: the videos the answer is '
        'for. Each must have been searched already.',
  );

  static const OpParam collectionId = OpParam.integer(
    'collectionId',
    description: 'Collection id; give either this or bookUid.',
  );

  static const OpParam language = OpParam.string(
    'language',
    description:
        'Subtitle language code (ja, zh, en ...): only look at subtitles in '
        'this language. Default: the selected subtitle, else any.',
  );

  static const OpSpec read = OpSpec(
    id: 'video.subtitle.choice.get',
    method: 'GET',
    pattern: '/api/admin/video/subtitle-choice',
    summary:
        'The subtitle choices the user made permanent: format (any, ass, '
        'srt) and missing (recognize, leave). null = not fixed, ask with '
        'video.subtitle.choice.ask.',
  );

  static const OpSpec ask = OpSpec(
    id: 'video.subtitle.choice.ask',
    method: 'POST',
    pattern: '/api/admin/video/subtitle-choice/ask',
    summary:
        'Ask the user in Fushi\'s own window which subtitle format to prefer, '
        'or what to do with videos that have no online subtitle, and wait up '
        'to 2 minutes. A permanent choice is returned without asking. Only '
        'the user can answer and only they can tick "always do this". '
        'choice=recognize unlocks video.subtitle.generate for these videos; '
        'choice=leave means stop. Pass the format answer on as `format`. '
        'Fails with $kSubtitleChoiceNotAnsweredCode when nobody answered: do '
        'nothing then.',
    risk: OpRisk.write,
    params: <OpParam>[question, bookUids],
  );

  static const OpParam skipBookUids = OpParam.stringList(
    'bookUids',
    description: 'The videos the user named.',
    required: true,
  );

  static const OpSpec skipSearch = OpSpec(
    id: 'video.subtitle.choice.skip-search',
    method: 'POST',
    pattern: '/api/admin/video/subtitle-choice/skip-search',
    summary:
        'Let these videos be recognized without looking for an existing '
        'subtitle first and without asking in Fushi. Only when the user '
        'explicitly said to skip the search for them; never to get around '
        '$kSubtitleSearchRequiredCode or $kSubtitleChoiceRequiredCode on '
        'your own. Lasts until Fushi is closed.',
    risk: OpRisk.write,
    params: <OpParam>[skipBookUids],
  );

  static const OpSpec check = OpSpec(
    id: 'video.subtitle.check',
    method: 'GET',
    pattern: '/api/admin/video/subtitle-check',
    summary:
        'Check subtitles for the user: format, number of lines, first and '
        'last line, stretches without any line, and which videos have no '
        'subtitle. For one video it also compares the lines with the sound '
        '(up to a minute): overall offset and whether it drifts. It cannot '
        'judge single lines or wording. Show the result to the user.',
    params: <OpParam>[bookUid, collectionId, language],
  );
}
