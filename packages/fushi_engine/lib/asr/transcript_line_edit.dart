/// 外部 AI 按行号改字幕稿 / 转录稿 / 图形字幕识别稿时三条写回路径共用的判定
/// （视频字幕稿 `subtitle_transcript_edit.dart`、语音转录稿 `asr_transcript_edit.dart`、识别稿
/// `image_subtitle_transcript.dart`）。
///
/// 只改文字：行号就是稿里的下标，行数与时间轴不变；没提交的行就是不用改。
///
/// **不盖别人改过的字**：读取时每行带一个指纹（[transcriptLineRev]），提交时逐行带回来，
/// 写入的锁里对着现稿核对。读取之后被改过的行单独退回（`changed_since_read`，附现在的文字），
/// 其余照写；交回来的字与读到的一样就是没打算改，不写，也就不会用旧字盖掉后来的改动。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:fushi_engine/foundation/private_fingerprint.dart';
import 'package:fushi_engine/text/setting_map.dart';

/// 提交的一行。[rev] 是读这一行时给的指纹。
typedef TranscriptLineEdit = ({int id, String text, String rev});

/// 没采用的一行与原因（稳定短码）。
class TranscriptLineRejection {
  const TranscriptLineRejection(this.id, this.reason, {this.current});

  final int id;

  /// `unknown_id`、`duplicate_id`、`changed_since_read`、`empty_text`、
  /// `setting_marker_mismatch`。
  final String reason;

  /// `changed_since_read` 时这一行现在的文字（没换过词的原文，给出去之前要过换词表）。
  final String? current;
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

/// 一次提交的判定：[changes] 是会写下去的，[unchanged] 是没打算改或与现稿相同的行数。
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

String _shortHash(String text) =>
    sha1.convert(utf8.encode(text)).toString().substring(0, 8);

/// 一行现在的指纹：前半认稿里的原文（改了一个空格也算变过），后半认给出去的样子（换过词、
/// 按 [normalize] 规整过），据此分得清「没打算改」和「改成了这样」。原文可能含换词表遮住的词，
/// 前半用本机密钥算（[PrivateFingerprint]）；后半的文字对方本来就看得到。
String transcriptLineRev(
  String text, {
  required SettingMap settings,
  required PrivateFingerprint fingerprint,
  required String Function(String text) normalize,
}) =>
    fingerprint.of(text, length: 8) +
    _shortHash(normalize(settings.mask(text)));

/// 判定一次提交。[current] 是现稿逐行的文字；[accept] 把规整过的提交文字定成要写的样子
/// （标点等），占位标记写坏时返回 null。
TranscriptEditPlan planTranscriptEdits(
  List<String> current,
  List<TranscriptLineEdit> edits, {
  required SettingMap settings,
  required PrivateFingerprint fingerprint,
  required String Function(String text) normalize,
  required String? Function(String masked, String text) accept,
}) {
  final List<TranscriptLineChange> changes = <TranscriptLineChange>[];
  final List<TranscriptLineRejection> rejected = <TranscriptLineRejection>[];
  final Set<int> seen = <int>{};
  int unchanged = 0;
  for (final TranscriptLineEdit e in edits) {
    void reject(String reason, {String? current}) =>
        rejected.add(TranscriptLineRejection(e.id, reason, current: current));
    if (e.id < 0 || e.id >= current.length) {
      reject('unknown_id');
      continue;
    }
    if (!seen.add(e.id)) {
      reject('duplicate_id');
      continue;
    }
    final String text = normalize(e.text);
    // 与读到的一样：没打算改这一行。哪怕现稿已经变了也不动它。
    if (e.rev.length == 16 && e.rev.endsWith(_shortHash(text))) {
      unchanged++;
      continue;
    }
    final String before = current[e.id];
    if (e.rev !=
        transcriptLineRev(
          before,
          settings: settings,
          fingerprint: fingerprint,
          normalize: normalize,
        )) {
      reject('changed_since_read', current: before);
      continue;
    }
    if (text.isEmpty) {
      reject('empty_text');
      continue;
    }
    final String? accepted = accept(settings.mask(before), text);
    if (accepted == null) {
      reject('setting_marker_mismatch');
      continue;
    }
    final String after = settings.isEmpty
        ? accepted
        : settings.restore(accepted);
    if (after == before) {
      unchanged++;
    } else {
      changes.add(TranscriptLineChange(id: e.id, before: before, after: after));
    }
  }
  return TranscriptEditPlan(
    changes: changes,
    rejected: rejected,
    unchanged: unchanged,
  );
}

/// 时间轴的指纹：行号对得上哪一句全看它。只改字不会变，所以分页提交互不冲突；稿子
/// 重新生成过就变，旧行号的提交与撤销据此拒绝。某一行的字变没变另看 [transcriptLineRev]。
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
