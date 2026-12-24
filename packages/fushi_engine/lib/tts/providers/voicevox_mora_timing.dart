/// VOICEVOX 系引擎的 AudioQuery → 合成文本的字边界（[TtsBoundary]）。
///
/// AudioQuery 里每个音拍（mora）带辅音 / 元音时长，引擎按它们排帧出音频，所以时刻能精确
/// 算出来；引擎不给音拍对应原文哪个字，由 [locateVoicevoxMoras] 按读音对回去。
library;

import 'dart:math' as math;

import 'package:fushi_engine/tts/tts_types.dart';

/// 一个音拍在成品音频里的时间。[isPause] = 标点产生的停顿。
typedef VoicevoxMora = ({String kana, int startMs, int endMs, bool isPause});

/// 引擎的帧率（24000 / 256）：每个音素的时长各自取整到帧。
const double _kFramesPerSecond = 93.75;

/// 疑问句句尾引擎自己加的升调音拍（`tts_engine._apply_interrogative_upspeak`）。
const double _kUpspeakSeconds = 0.15;

/// 按 VOICEVOX ENGINE `tts_engine._query_to_decoder_feature` 的步骤算每个音拍的时刻：
/// 疑问升调 → 首尾静音 → 停顿长度 / 倍率 → 语速 → 逐音素取整到帧。[query] 是实际交给
/// `/synthesis` 的那份。返回音拍与推算的总时长；形状不认识时音拍为空。
({List<VoicevoxMora> moras, int totalMs}) voicevoxMoraTimeline(
  Map<String, Object?> query,
) {
  const ({List<VoicevoxMora> moras, int totalMs}) none = (
    moras: <VoicevoxMora>[],
    totalMs: 0,
  );
  double? number(Object? raw) =>
      raw is num && raw.isFinite ? raw.toDouble() : null;
  final Object? phrases = query['accent_phrases'];
  final double speed = number(query['speedScale']) ?? 1;
  if (phrases is! List || speed <= 0) return none;
  final double? pauseLength = number(query['pauseLength']);
  final double pauseScale = number(query['pauseLengthScale']) ?? 1;
  int frames = 0;
  void advance(double seconds) =>
      frames += (seconds / speed * _kFramesPerSecond).round();
  int nowMs() => (frames / _kFramesPerSecond * 1000).round();

  final List<VoicevoxMora> moras = <VoicevoxMora>[];
  void add(Map<Object?, Object?> mora, {required bool isPause}) {
    final int startMs = nowMs();
    final double vowel = number(mora['vowel_length']) ?? 0;
    if (isPause) {
      advance((pauseLength ?? vowel) * pauseScale);
    } else {
      advance(number(mora['consonant_length']) ?? 0);
      advance(vowel);
    }
    moras.add((
      kana: '${mora['text'] ?? ''}',
      startMs: startMs,
      endMs: nowMs(),
      isPause: isPause,
    ));
  }

  advance(number(query['prePhonemeLength']) ?? 0);
  for (final Object? phrase in phrases) {
    if (phrase is! Map || phrase['moras'] is! List) return none;
    final List<Object?> list = phrase['moras'] as List<Object?>;
    for (final Object? mora in list) {
      if (mora is! Map) return none;
      add(mora, isPause: mora['vowel'] == 'pau');
    }
    final Object? last = list.isEmpty ? null : list.last;
    if (phrase['is_interrogative'] == true &&
        last is Map &&
        (number(last['pitch']) ?? 0) > 0) {
      // 升调拖的是最后一个音，算进它的时长。
      advance(_kUpspeakSeconds);
      final VoicevoxMora tail = moras.removeLast();
      moras.add((
        kana: tail.kana,
        startMs: tail.startMs,
        endMs: nowMs(),
        isPause: tail.isPause,
      ));
    }
    final Object? pause = phrase['pause_mora'];
    if (pause is Map) add(pause, isPause: true);
  }
  advance(number(query['postPhonemeLength']) ?? 0);
  return (moras: moras, totalMs: nowMs());
}

/// 一句的字边界。推算的总时长与实际音频 [audioMs] 对不上时为空：AivisSpeech 的音拍时长是
/// 占位的 0，别的兼容引擎也可能不按这些字段出音频，那时的时刻是假的。
List<TtsBoundary> voicevoxBoundaries({
  required String text,
  required Map<String, Object?> query,
  required int? audioMs,
}) {
  final ({List<VoicevoxMora> moras, int totalMs}) timeline =
      voicevoxMoraTimeline(query);
  if (audioMs == null ||
      timeline.moras.isEmpty ||
      (timeline.totalMs - audioMs).abs() > 60 + audioMs * 0.02) {
    return const <TtsBoundary>[];
  }
  return locateVoicevoxMoras(text, timeline.moras);
}

enum _UnitKind { kana, silent, other }

/// 原文里的一个对齐单位：一个假名（拗音连小假名）、一个标点，或一段连写的汉字 / 数字 / 拉丁字。
class _Unit {
  _Unit(this.kind, this.start, this.end, this.reading);

  final _UnitKind kind;
  final int start;
  int end;

  /// 平假名读音（只有 [_UnitKind.kana] 有）。
  String reading;

  int get length => end - start;
}

final RegExp _kana = RegExp(r'[ぁ-ゖァ-ヺー]');
final RegExp _smallKana = RegExp(r'[ぁぃぅぇぉゃゅょゎ]');
final RegExp _voiced = RegExp(r'[\p{L}\p{N}々〆%％&＆+＋=＝]', unicode: true);

String _hiragana(String s) => String.fromCharCodes(<int>[
  for (final int c in s.codeUnits) c >= 0x30A1 && c <= 0x30F6 ? c - 0x60 : c,
]);

List<_Unit> _unitsOf(String text) {
  final List<_Unit> out = <_Unit>[];
  int at = 0;
  for (final int rune in text.runes) {
    final String ch = String.fromCharCode(rune);
    final int end = at + ch.length;
    final _Unit? last = out.isEmpty ? null : out.last;
    if (_kana.hasMatch(ch)) {
      final String hira = _hiragana(ch);
      if (_smallKana.hasMatch(hira) && last?.kind == _UnitKind.kana) {
        last!
          ..end = end
          ..reading += hira;
      } else {
        out.add(_Unit(_UnitKind.kana, at, end, hira));
      }
    } else if (_voiced.hasMatch(ch)) {
      if (last?.kind == _UnitKind.other) {
        last!.end = end;
      } else {
        out.add(_Unit(_UnitKind.other, at, end, ''));
      }
    } else {
      out.add(_Unit(_UnitKind.silent, at, end, ''));
    }
    at = end;
  }
  return out;
}

/// 元音段：长音在引擎里写成前一个音的元音（「おう」→ オオ、「ー」→ 元音）。
const Map<String, String> _altReadings = <String, String>{
  'は': 'わ',
  'へ': 'え',
  'を': 'お',
  'う': 'お',
  'い': 'え',
  'づ': 'ず',
  'ぢ': 'じ',
};

double _kanaCost(String reading, String mora) {
  if (reading == mora) return 0;
  if (_altReadings[reading] == mora) return 0.2;
  if (reading == 'ー' && 'あいうえお'.contains(mora)) return 0;
  return 1.5;
}

/// 把音拍按顺序分给原文的各单位（整句最小代价的单调对齐）：假名认自己的读音，标点认停顿，
/// 汉字 / 数字 / 拉丁字吃掉两边假名之间剩下的读音。分不到音拍的单位没有边界。
List<TtsBoundary> locateVoicevoxMoras(String text, List<VoicevoxMora> moras) {
  final List<_Unit> units = _unitsOf(text);
  final int n = moras.length;
  if (units.isEmpty || n == 0) return const <TtsBoundary>[];
  final List<String> kana = <String>[
    for (final VoicevoxMora m in moras) _hiragana(m.kana),
  ];
  // pauses[j] = 前 j 个音拍里有几个停顿。
  final List<int> pauses = List<int>.filled(n + 1, 0);
  for (int j = 0; j < n; j++) {
    pauses[j + 1] = pauses[j] + (moras[j].isPause ? 1 : 0);
  }

  // 单位 u 认领音拍 [from, to) 的代价。
  double cost(_Unit u, int from, int to) {
    final int count = to - from;
    final int paused = pauses[to] - pauses[from];
    switch (u.kind) {
      case _UnitKind.silent:
        return count == 0 ? 0.1 : (paused == count ? 0 : 3.0 * count);
      case _UnitKind.kana:
        if (count == 0) return 1.5;
        final double head = _kanaCost(u.reading, kana[from]);
        // 「かぁ」这类小假名自成一拍时一个单位占两拍。
        return head + paused * 2 + (count - 1) * (u.length > 1 ? 0.2 : 1.5);
      case _UnitKind.other:
        if (count == 0) return 3;
        // 一个汉字多为两拍；只作平手时的偏好，不压过两侧假名的锚点。
        return (count - paused - 2 * u.length).abs() * 0.1 + paused * 2;
    }
  }

  int maxCount(_Unit u) => switch (u.kind) {
    _UnitKind.silent => 2,
    _UnitKind.kana => 2,
    _UnitKind.other => u.length * 8 + 4,
  };

  List<double> best = List<double>.filled(n + 1, double.infinity)..[0] = 0;
  final List<List<int>> from = <List<int>>[];
  for (final _Unit u in units) {
    final List<double> next = List<double>.filled(n + 1, double.infinity);
    final List<int> prev = List<int>.filled(n + 1, 0);
    final int limit = maxCount(u);
    for (int j = 0; j <= n; j++) {
      if (best[j] == double.infinity) continue;
      final int stop = math.min(n, j + limit);
      for (int to = j; to <= stop; to++) {
        final double c = best[j] + cost(u, j, to);
        if (c < next[to]) {
          next[to] = c;
          prev[to] = j;
        }
      }
    }
    best = next;
    from.add(prev);
  }
  if (best[n] == double.infinity) return const <TtsBoundary>[];
  final List<TtsBoundary> out = <TtsBoundary>[];
  int to = n;
  for (int k = units.length - 1; k >= 0; k--) {
    final int start = from[k][to];
    final List<VoicevoxMora> own = <VoicevoxMora>[
      for (int j = start; j < to; j++)
        if (!moras[j].isPause) moras[j],
    ];
    if (own.isNotEmpty && units[k].kind != _UnitKind.silent) {
      out.add(
        TtsBoundary(
          textOffset: units[k].start,
          textLength: units[k].length,
          offsetMs: own.first.startMs,
          durationMs: own.last.endMs - own.first.startMs,
        ),
      );
    }
    to = start;
  }
  return out.reversed.toList();
}
