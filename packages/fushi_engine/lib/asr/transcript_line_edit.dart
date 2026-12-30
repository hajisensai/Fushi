/// 外部 AI 按行号改字幕稿 / 转录稿时两条写回路径共用的形状
/// （视频字幕稿 `subtitle_transcript_edit.dart`、语音转录稿 `asr_transcript_edit.dart`）。
///
/// 只改文字：行号就是稿里的下标，行数与时间轴不变；没提交的行就是不用改。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

/// 提交的一行。
typedef TranscriptLineEdit = ({int id, String text});

/// 没采用的一行与原因（稳定短码）。
class TranscriptLineRejection {
  const TranscriptLineRejection(this.id, this.reason, {this.detail});

  final int id;

  /// `unknown_id`、`duplicate_id`、`empty_text`、`setting_marker_mismatch`，或转录稿
  /// 整批放弃的原因（`reply_id_mismatch` 等，与 AI 回复同一套短码）。
  final String reason;
  final String? detail;
}

/// 一行的改动。
class TranscriptLineChange {
  const TranscriptLineChange({
    required this.id,
    required this.before,
    required this.after,
  });

  final int id;
  final String before;
  final String after;
}

/// 一次提交的判定：[changes] 是会写下去的，[unchanged] 是与现稿相同的行数。
class TranscriptEditPlan {
  const TranscriptEditPlan({
    required this.changes,
    required this.rejected,
    required this.unchanged,
  });

  final List<TranscriptLineChange> changes;
  final List<TranscriptLineRejection> rejected;
  final int unchanged;
}

/// 时间轴的指纹：行号对得上哪一句全看它。只改字不会变，所以分页提交互不冲突；稿子
/// 重新生成过就变，旧行号的提交与撤销据此拒绝。
String transcriptTimelineRevision(Iterable<(int, int)> spans) => sha1
    .convert(
      utf8.encode(
        <String>[for (final (int a, int b) in spans) '$a-$b'].join(','),
      ),
    )
    .toString()
    .substring(0, 16);

/// 一行提交的文字：换行换成空格并去首尾空白（与转录稿校验 AI 回复的口径相同）。
String normalizedTranscriptLine(String text) =>
    text.replaceAll(RegExp(r'\r\n|\r|\n'), ' ').trim();
