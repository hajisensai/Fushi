import 'dart:convert';

import 'package:fushi_audio/fushi_audio.dart';

/// 「跟随音频」的领读方向偏好值（`audiobook_link_direction`）。
///
/// * [kAudiobookLinkDirectionAudio]：音频领读（原有行为）——音频往下播，文字翻页跟上。
/// * [kAudiobookLinkDirectionText]：文字领读——音频播到当前屏最后一句的句末就停，
///   用户翻到下一屏再从那一屏续播；手动翻屏把音频带到该屏。音频自己从不翻屏。
const String kAudiobookLinkDirectionAudio = 'audio';
const String kAudiobookLinkDirectionText = 'text';

/// reader 侧条件：选了「文字领读」且当前是 VN 模式。分页 / 连续模式没有逐屏上报，
/// 一律退回音频领读。
bool textLeadsRequestedFor({
  required String linkDirection,
  required bool vnMode,
}) => linkDirection == kAudiobookLinkDirectionText && vnMode;

/// 解析 VN 引擎 `onTextLeadsScreenCues` 回传的 JSON：
/// `{"type":"frag"|"sid"|"none","first":<id>,"last":<id>}`。
///
/// `frag` 按 textFragmentId（Sasayaki 原生 EPUB 的 cue），`sid` 按 sentenceIndex
/// （SRT / VTT / LRC 合成书的 `[data-cue-id]`），与 `cueForPointerPayload` 同一套
/// 身份约定。`none`（插图屏 / 本屏没有句子）、解析失败、找不到对应 cue 一律返回
/// null。
TextLeadsPageBounds? textLeadsBoundsFromPayload(
  String json,
  List<AudioCue> cues,
) {
  if (json.isEmpty || json == 'null' || cues.isEmpty) return null;
  final Object? decoded;
  try {
    decoded = jsonDecode(json);
  } on FormatException {
    return null;
  }
  if (decoded is! Map<String, dynamic>) return null;
  final Object? type = decoded['type'];
  AudioCue? find(Object? id) {
    if (id == null) return null;
    if (type == 'frag') {
      final String fragId = '$id';
      for (final AudioCue cue in cues) {
        if (cue.textFragmentId == fragId) return cue;
      }
      return null;
    }
    if (type == 'sid') {
      final int? sid = int.tryParse('$id');
      if (sid == null) return null;
      for (final AudioCue cue in cues) {
        if (cue.sentenceIndex == sid) return cue;
      }
      return null;
    }
    return null;
  }

  final AudioCue? first = find(decoded['first']);
  final AudioCue? last = find(decoded['last']);
  if (first == null || last == null) return null;
  // 防御：两端顺序颠倒（数据异常）时按播放顺序摆正，免得「末句」早于「首句」。
  final bool reversed =
      comparePlaybackPosition(
        fileA: last.audioFileIndex,
        msA: last.endMs,
        fileB: first.audioFileIndex,
        msB: first.startMs,
      ) <
      0;
  return reversed
      ? TextLeadsPageBounds(first: last, last: first)
      : TextLeadsPageBounds(first: first, last: last);
}
