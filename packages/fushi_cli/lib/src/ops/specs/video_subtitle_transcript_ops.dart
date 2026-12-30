/// 字幕稿 / 语音转录稿的读写：「字幕校对」交给外部 AI 做时的那条路径。实现在 app
/// `fushi/lib/src/ops/ctl_video_subtitle_transcript_routes.dart`，CLI 命令
/// `video transcript` / `video transcript-set` 在 `commands/video_subtitle_commands.dart`，
/// 都引用这里的同一个对象。
///
/// 写回可撤销：执行时记下每一行改前改后的文字，撤销时这些行仍是那次写下的样子才放回。
library;

import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

abstract final class VideoSubtitleTranscriptOps {
  static const String root = '/api/admin/video/subtitle-transcript';

  /// 一页默认 / 最多几行。默认是转录稿批大小（40）的整数倍，读一页就能整批交回。
  static const int defaultLimit = 120;
  static const int maxLimit = 400;

  static const OpParam bookUid = OpParam.string(
    'bookUid',
    description:
        'Video bookUid (library item key without "video:"): its generated '
        'subtitle, or the speech transcript it currently shows. Give exactly '
        'one of bookUid, audiobookJobId and transcriptId.',
  );

  static const OpParam episode = OpParam.integer(
    'episode',
    description:
        'Which episode (from 1) when the bookUid is a multi-episode playlist.',
    min: 1,
  );

  static const OpParam language = OpParam.string(
    'language',
    description:
        'Language of the generated subtitle: ja (default) or zh. Ignored for '
        'speech transcripts.',
    enumValues: <String>['ja', 'zh'],
  );

  static const OpParam audiobookJobId = OpParam.string(
    'audiobookJobId',
    description:
        'Audiobook transcription job id (library.audiobook.jobs): the '
        'transcript that job produced.',
  );

  static const OpParam transcriptId = OpParam.string(
    'transcriptId',
    description: 'Speech transcript id, as returned by the read operation.',
  );

  static const OpParam offset = OpParam.integer(
    'offset',
    description: 'First line to return (default 0).',
    min: 0,
  );

  static const OpParam limit = OpParam.integer(
    'limit',
    description: 'Lines per page (default $defaultLimit, at most $maxLimit).',
    min: 1,
  );

  static const OpParam revision = OpParam.string(
    'revision',
    description:
        'The `revision` returned when the lines were read. It changes only '
        'when the transcript is regenerated, not when text is edited.',
    required: true,
  );

  static const OpParam lines = OpParam.objectList(
    'lines',
    description:
        'Edited lines [{"id": 12, "text": "..."}]; other keys are ignored. '
        'Lines left out stay as they are, except in a speech transcript, '
        'where every batch of 40 (ids 0-39, 40-79, ...) that is touched must '
        'be complete.',
    required: true,
  );

  static const OpParam dryRun = OpParam.boolean(
    'dryRun',
    description: 'Only check the lines; write nothing.',
  );

  static const OpSpec read = OpSpec(
    id: 'video.subtitle.transcript.get',
    method: 'GET',
    pattern: root,
    summary:
        'Read a subtitle that Fushi generated (video.subtitle.generate with '
        'proofread=false) or a speech transcript, page by page, to proofread '
        'it yourself. Lines carry id, times, text, other recognition '
        'candidates, `references` (lines of subtitles that came with the '
        'video) and `suspects` (spellings that may disagree with the '
        'glossary); the first page also has the glossary.',
    params: <OpParam>[
      bookUid,
      episode,
      language,
      audiobookJobId,
      transcriptId,
      offset,
      limit,
    ],
  );

  static const OpSpec write = OpSpec(
    id: 'video.subtitle.transcript.set',
    method: 'POST',
    pattern: root,
    summary:
        'Write proofread text back by line id. Only the text changes; the '
        'number of lines and their times stay. Checked by the same rules as '
        'built-in AI proofreading: `rejected` lists lines that were not used '
        'and why. Only files Fushi generated and nobody edited since are '
        'written. For an audiobook, attach the returned transcript again '
        '(library.audiobook.attach) to use the new text.',
    risk: OpRisk.write,
    params: <OpParam>[
      bookUid,
      episode,
      language,
      audiobookJobId,
      transcriptId,
      revision,
      lines,
      dryRun,
    ],
  );
}
