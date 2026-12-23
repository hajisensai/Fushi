/// 逐 token 时间（[CueTokenTiming]）→ 一句原文里每个字的时间。
///
/// token 文本与要显示的原文不一定逐字相同：识别产物没有标点、会把汉字写成假名（或反过来），
/// 合成用的文本把注音底本换成了读音。做法：两边归一化后按编辑距离对齐（原生批量接口），
/// 相同的字是锚点、直接取它的时间；两个锚点之间对不上的一段（「彼女」对「かのじょ」）整段
/// 对整段，在那段读音的时间里均分。标点 / 空白不发声，落在前一个字结束到后一个字开始之间
/// ——token 里的标点正是停顿的起点，停顿因此不会算到前一个字头上。
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:fushi_compute/fushi_compute.dart' show FushiComputeText;

import '../audiobook/audiobook_model.dart' show CueTokenTiming;
import 'audio_text_normalizer.dart';

/// 一个字的时间，相对 cue 起点的毫秒。
typedef CueCharTime = ({int startMs, int endMs});

/// 要算逐字时间的一句：原文、它的逐 token 时间、cue 时长。
typedef CueCharTimingRequest = ({
  String text,
  CueTokenTiming? timing,
  int durationMs,
});

/// 听写与原文至少要有这么大比例的字对得上，才认为 token 时间说的是这一句。
const double kCueCharTimingMinMatchRatio = 0.5;

/// 单句对齐的 DP 格子上限；超过的（上千字的一条）按对不上处理。
const int _kMaxAlignCells = 1 << 20;

/// 整批算逐字时间。结果与 [requests] 同序，第 k 项长度 = 那句原文的 UTF-16 码元数，起点单调
/// 不减、都在 `[0, durationMs]` 内；没有 token 时间、或对得上的字不到 [minMatchRatio] 的为 null
/// （调用方按整句处理）。
List<List<CueCharTime>?> cueCharTimesBatch(
  List<CueCharTimingRequest> requests, {
  double minMatchRatio = kCueCharTimingMinMatchRatio,
}) {
  final List<List<CueCharTime>?> out = List<List<CueCharTime>?>.filled(
    requests.length,
    null,
  );
  final List<int> timed = <int>[
    for (int i = 0; i < requests.length; i++)
      if (requests[i].timing case final CueTokenTiming t
          when !t.isEmpty &&
              requests[i].durationMs > 0 &&
              requests[i].text.isNotEmpty)
        i,
  ];
  if (timed.isEmpty) return out;
  final List<String> normTokens = AudioTextNormalizer.normalizeBatch(<String>[
    for (final int i in timed) ...requests[i].timing!.tokens,
  ]);
  final List<_HeardUnits> heard = <_HeardUnits>[];
  final List<NormalizedTextWithOffsets> texts = <NormalizedTextWithOffsets>[];
  int cursor = 0;
  for (final int i in timed) {
    final CueTokenTiming timing = requests[i].timing!;
    heard.add(
      _HeardUnits.of(
        normTokens.sublist(cursor, cursor + timing.length),
        timing.offsetsMs,
        requests[i].durationMs,
      ),
    );
    cursor += timing.length;
    texts.add(AudioTextNormalizer.normalizeWithOffsets(requests[i].text));
  }
  final List<Int32List> maps = FushiComputeText.instance.alignPositions(
    <String>[for (final _HeardUnits h in heard) h.text],
    <String>[for (final NormalizedTextWithOffsets t in texts) t.text],
    maxCells: _kMaxAlignCells,
  );
  for (int k = 0; k < timed.length; k++) {
    final CueCharTimingRequest request = requests[timed[k]];
    final List<CueCharTime>? units = _alignedUnitTimes(
      heard[k],
      texts[k].text,
      maps[k],
      minMatchRatio,
    );
    if (units == null) continue;
    out[timed[k]] = _spreadToText(request, texts[k], units);
  }
  return out;
}

/// 把 [timing] 改写成以 [text] 的字为 token 的时间（拼接即 [text]），落库用；对不上为 null。
CueTokenTiming? cueTokenTimingForText(
  String text,
  CueTokenTiming timing,
  int durationMs, {
  double minMatchRatio = kCueCharTimingMinMatchRatio,
}) {
  final List<CueCharTime>? times = cueCharTimesBatch(<CueCharTimingRequest>[
    (text: text, timing: timing, durationMs: durationMs),
  ], minMatchRatio: minMatchRatio).single;
  if (times == null) return null;
  final List<String> tokens = <String>[];
  final List<int> offsets = <int>[];
  int at = 0;
  for (final int rune in text.runes) {
    final String ch = String.fromCharCode(rune);
    tokens.add(ch);
    offsets.add(times[at].startMs);
    at += ch.length;
  }
  return CueTokenTiming(tokens: tokens, offsetsMs: offsets);
}

/// 归一化后的听写：逐码元的起止时间。
class _HeardUnits {
  const _HeardUnits(this.text, this.times);

  /// 每个 token 的终点取下一个 token 的起点（最后一个取 cue 终点），多字 token 内均分。
  factory _HeardUnits.of(
    List<String> normTokens,
    List<int> offsetsMs,
    int durationMs,
  ) {
    final StringBuffer text = StringBuffer();
    final List<CueCharTime> times = <CueCharTime>[];
    int floor = 0;
    for (int t = 0; t < normTokens.length; t++) {
      final int start = offsetsMs[t].clamp(floor, durationMs);
      final int end = t + 1 < offsetsMs.length
          ? offsetsMs[t + 1].clamp(start, durationMs)
          : durationMs;
      floor = start;
      final int n = normTokens[t].length;
      text.write(normTokens[t]);
      for (int u = 0; u < n; u++) {
        times.add(_slice(start, end, u, n));
      }
    }
    return _HeardUnits(text.toString(), times);
  }

  final String text;
  final List<CueCharTime> times;
}

/// `[start, end)` 均分成 [count] 份的第 [index] 份。
CueCharTime _slice(int start, int end, int index, int count) => (
  startMs: start + (end - start) * index ~/ count,
  endMs: start + (end - start) * (index + 1) ~/ count,
);

/// 归一化原文 [read] 逐码元的时间；对得上的不够为 null。
List<CueCharTime>? _alignedUnitTimes(
  _HeardUnits heard,
  String read,
  Int32List map,
  double minMatchRatio,
) {
  if (heard.text.isEmpty || read.isEmpty) return null;
  final List<int> anchorOf = List<int>.filled(read.length, -1);
  int matched = 0;
  for (int h = 0; h < heard.text.length; h++) {
    final int r = map[h];
    // 被删掉的听写字指向下一个对应位置：同一位置归最后指过来的那个（真正配对的）。
    if (r < read.length &&
        map[h + 1] > r &&
        heard.text.codeUnitAt(h) == read.codeUnitAt(r)) {
      anchorOf[r] = h;
      matched++;
    }
  }
  if (matched < read.length * minMatchRatio) return null;
  final List<CueCharTime> out = <CueCharTime>[];
  int heardCursor = 0;
  int r = 0;
  while (r < read.length) {
    if (anchorOf[r] >= 0) {
      out.add(heard.times[anchorOf[r]]);
      heardCursor = anchorOf[r] + 1;
      r++;
      continue;
    }
    int stop = r;
    while (stop < read.length && anchorOf[stop] < 0) {
      stop++;
    }
    final int heardStop = stop < read.length
        ? anchorOf[stop]
        : heard.times.length;
    final int start;
    final int end;
    if (heardStop > heardCursor) {
      start = heard.times[heardCursor].startMs;
      end = heard.times[heardStop - 1].endMs;
    } else {
      // 这几个字没被听到：没有自己的时间，夹在两个锚点之间。
      start = heardCursor == 0 ? 0 : heard.times[heardCursor - 1].endMs;
      end = heardStop < heard.times.length
          ? heard.times[heardStop].startMs
          : start;
    }
    for (int i = r; i < stop; i++) {
      out.add(_slice(start, math.max(start, end), i - r, stop - r));
    }
    r = stop;
  }
  return out;
}

/// 归一化码元的时间铺回原文：标点 / 空白均分前后两个字之间的空隙。
List<CueCharTime> _spreadToText(
  CueCharTimingRequest request,
  NormalizedTextWithOffsets norm,
  List<CueCharTime> units,
) {
  final int length = request.text.length;
  final List<CueCharTime?> own = List<CueCharTime?>.filled(length, null);
  for (int i = 0; i < units.length; i++) {
    for (int c = norm.starts[i]; c < norm.ends[i]; c++) {
      final CueCharTime? had = own[c];
      // 星光面的字占两个归一化码元、映到同一原文区间：并成一段。
      own[c] = had == null
          ? units[i]
          : (startMs: had.startMs, endMs: units[i].endMs);
    }
  }
  final List<CueCharTime> out = <CueCharTime>[];
  int prevEnd = 0;
  int c = 0;
  while (c < length) {
    final CueCharTime? time = own[c];
    if (time != null) {
      out.add(time);
      prevEnd = time.endMs;
      c++;
      continue;
    }
    int stop = c;
    while (stop < length && own[stop] == null) {
      stop++;
    }
    final int next = stop < length ? own[stop]!.startMs : request.durationMs;
    for (int i = c; i < stop; i++) {
      out.add(_slice(prevEnd, math.max(prevEnd, next), i - c, stop - c));
    }
    c = stop;
  }
  return out;
}
