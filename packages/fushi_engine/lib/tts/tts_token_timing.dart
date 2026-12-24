/// 合成引擎给的词边界（[TtsBoundary]，坐标是合成文本）→ 一句显示原文的逐字时间
/// （[CueTokenTiming]，随 cue 落库）。
library;

import 'package:fushi_audio/fushi_audio_core.dart';

import 'package:fushi_engine/tts/tts_types.dart';

/// [spokenText] 是送去合成的文本（注音底本换成了读音、套过发音词典），[text] 是显示原文；
/// [durationMs] 是这句音频的时长。没有边界时为 null。
///
/// 边界之间没被认领的文本（标点、引擎改写过的词）各成一个 token、起点是前一个词的终点：
/// 句中停顿落在标点上，不算进前一个词。
CueTokenTiming? ttsCueTokenTiming({
  required String text,
  required String spokenText,
  required List<TtsBoundary> boundaries,
  required int durationMs,
}) {
  if (boundaries.isEmpty || durationMs <= 0) return null;
  final List<String> tokens = <String>[];
  final List<int> offsets = <int>[];
  int cursor = 0;
  int endMs = 0;
  void token(int from, int to, int atMs) {
    if (to <= from) return;
    tokens.add(spokenText.substring(from, to));
    offsets.add(atMs);
  }

  for (final TtsBoundary b in boundaries) {
    final int stop = b.textOffset + b.textLength;
    // 与文本对不上的边界（越界 / 倒退）不可信，跳过。
    if (b.textLength <= 0 ||
        b.textOffset < cursor ||
        stop > spokenText.length) {
      continue;
    }
    token(cursor, b.textOffset, endMs);
    token(b.textOffset, stop, b.offsetMs);
    cursor = stop;
    endMs = b.offsetMs + b.durationMs;
  }
  if (tokens.isEmpty) return null;
  token(cursor, spokenText.length, endMs);
  // 说的是同一句（只是写法不同），不设对得上的下限：全句注音时一个字都不相同也照样成立。
  return cueTokenTimingForText(
    text,
    CueTokenTiming(tokens: tokens, offsetsMs: offsets),
    durationMs,
    minMatchRatio: 0,
  );
}
