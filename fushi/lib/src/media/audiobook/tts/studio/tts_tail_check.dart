/// 有声书校对的声学补充。仅标记供试听，绝不按波形裁掉可能有意义的对白。
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:fushi_asr_core/asr_core.dart' show AsrPcmChunk;
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;

import 'package:fushi/src/media/audiobook/tts/studio/tts_render_verify.dart';

const int _rate = 16000;
const int _hop = _rate ~/ 100;
const int _history = 3 * _rate;

/// 句窗按时间升序。仅保留上一块末尾三秒，跨块的句子在句尾所在块检查一次。
Future<Set<int>> ttsVocalizationFlags(
  Stream<AsrPcmChunk> chunks,
  List<TtsVerifySentence> sentences, {
  required void Function() checkCancelled,
}) async {
  final Set<int> result = <int>{};
  Float32List carry = Float32List(0);
  int next = 0;
  int? previousEnd;
  await for (final AsrPcmChunk chunk in chunks) {
    checkCancelled();
    if (previousEnd != chunk.startSample) carry = Float32List(0);
    final int origin = chunk.startSample - carry.length;
    final Float32List pcm = Float32List(carry.length + chunk.samples.length)
      ..setAll(0, carry)
      ..setAll(carry.length, chunk.samples);
    final int first = next;
    while (next < sentences.length &&
        sentences[next].endMs * 16 <= chunk.endSample) {
      next++;
    }
    if (next > first) {
      result.addAll(
        await _checkBlock(pcm, origin, sentences.sublist(first, next)),
      );
      checkCancelled();
    }
    if (next == sentences.length) break;
    carry = pcm.sublist(math.max(0, pcm.length - _history));
    previousEnd = chunk.endSample;
  }
  // AAC 末帧可能比计划窗短几毫秒。只检查实际解出的部分，不补静音。
  if (previousEnd != null &&
      next < sentences.length &&
      sentences[next].startMs * 16 < previousEnd) {
    checkCancelled();
    result.addAll(
      await _checkBlock(carry, previousEnd - carry.length, <TtsVerifySentence>[
        sentences[next],
      ]),
    );
  }
  return result;
}

Future<Set<int>> _checkBlock(
  Float32List pcm,
  int origin,
  List<TtsVerifySentence> windows,
) => runIsolateWithRoots(() {
  final Set<int> hits = <int>{};
  for (final TtsVerifySentence line in windows) {
    final int end = math.min(pcm.length, line.endMs * 16 - origin);
    final int start = math.max(line.startMs * 16 - origin, end - _history);
    if (start >= 0 &&
        end > start &&
        _suspect(Float32List.sublistView(pcm, start, end))) {
      hits.add(line.planIndex);
    }
  }
  return hits;
});

bool _suspect(Float32List x) {
  final int n = x.length ~/ _hop;
  if (n < 48) return false;
  final List<double> rms = List<double>.generate(n, (int frame) {
    double sum = 0;
    for (int i = frame * _hop; i < (frame + 1) * _hop; i++) {
      sum += x[i] * x[i];
    }
    return math.sqrt(sum / _hop);
  });
  final double peak = rms.reduce(math.max);
  final double quiet = math.max(.004, peak * .035);
  final List<int> active = <int>[
    for (int i = 0; i < n; i++)
      if (rms[i] > quiet) i,
  ];
  if (active.length < 25) return false;
  final int end = active.last + 1;
  // 约 0.1 秒以上的静隙后重新起声，排除拖长尾音与轻微底噪。
  for (int i = active.length - 1; i > 0; i--) {
    final int start = active[i];
    if (end - start > 125) break;
    final int prior = active[i - 1] + 1;
    if (start - prior < 9 || prior < 23 || end - start < 16) continue;
    if (rms
            .getRange(prior, start)
            .where((double v) => v < math.max(.0014, peak * .009))
            .length <
        5) {
      continue;
    }
    final double before = rms.take(prior).reduce(math.max);
    final double after = rms.getRange(start, end).reduce(math.max);
    if (before < .015 || after < math.max(.032, before * .57)) continue;
    final bool sharp =
        rms.getRange(start, start + 4).reduce(math.max) >= before * .35;
    if (_burst(x, start, end, after, sharp)) return true;
  }
  return false;
}

// 30 ms 帧，10 ms 步长。周期性高音之后还要有明显非周期气声；
// 一阶差分能量占比用于排除低频静音波动和纯高频嘶声。
bool _burst(Float32List x, int start, int end, double peak, bool sharp) {
  int high = 0;
  int breath = 0;
  for (int frame = start; frame + 3 <= end; frame++) {
    final int begin = frame * _hop;
    final int limit = begin + 3 * _hop;
    double power = 0;
    double diff = 0;
    for (int i = begin; i < limit; i++) {
      power += x[i] * x[i];
      if (i > begin) {
        final double d = x[i] - x[i - 1];
        diff += d * d;
      }
    }
    if (power < 3 * _hop * math.pow(math.max(.006, peak * .2), 2)) continue;
    double best = 0;
    int period = 0;
    // 自相关只搜索人声基频范围（约 85–640 Hz）。
    for (int lag = 25; lag <= 188; lag++) {
      double dot = 0;
      for (int i = begin + lag; i < limit; i++) {
        dot += x[i] * x[i - lag];
      }
      if (dot > best) {
        best = dot;
        period = lag;
      }
    }
    if (best > .63 * power && period * 380 < _rate) high++;
    if (high >= 4 &&
        frame >= end - 36 &&
        best < .49 * power &&
        diff > .18 * power &&
        diff < 2.8 * power) {
      breath++;
    }
    if ((sharp && high >= 4 && breath >= 8) || (high >= 7 && breath >= 12)) {
      return true;
    }
  }
  return false;
}
