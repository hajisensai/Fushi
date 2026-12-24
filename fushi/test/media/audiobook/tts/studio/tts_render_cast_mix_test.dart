import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_encode.dart';
import 'package:fushi_engine/media/audio/mp4_presentation_duration.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_voices.dart';
import 'package:fushi/src/media/audiobook/tts/tts_book_plan.dart';
import 'package:fushi_engine/media/video/ffmpeg_backend.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:fushi_engine/tts/render/tts_render_queue.dart';
import 'package:path/path.dart' as p;

TtsPlanSentence _s(int section, int matchStart) => TtsPlanSentence(
  section: section,
  href: 'ch$section.xhtml',
  text: 't$section:$matchStart',
  spokenText: 't$section:$matchStart',
  matchStart: matchStart,
  matchEnd: matchStart + 5,
  studyStart: 0,
  studyEnd: 0,
);

/// [rate] Hz 单声道 16-bit PCM WAV，[tone] 为方波（否则静音）。
Uint8List _wav(int ms, {int rate = 48000, bool tone = true}) {
  final int samples = rate * ms ~/ 1000;
  final ByteData b = ByteData(44 + samples * 2);
  void ascii(int at, String s) {
    for (int i = 0; i < s.length; i++) {
      b.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  ascii(0, 'RIFF');
  b.setUint32(4, 36 + samples * 2, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  b.setUint32(16, 16, Endian.little);
  b.setUint16(20, 1, Endian.little);
  b.setUint16(22, 1, Endian.little);
  b.setUint32(24, rate, Endian.little);
  b.setUint32(28, rate * 2, Endian.little);
  b.setUint16(32, 2, Endian.little);
  b.setUint16(34, 16, Endian.little);
  ascii(36, 'data');
  b.setUint32(40, samples * 2, Endian.little);
  if (tone) {
    for (int i = 0; i < samples; i++) {
      b.setInt16(44 + i * 2, (i ~/ 20).isEven ? 6000 : -6000, Endian.little);
    }
  }
  return b.buffer.asUint8List();
}

/// 0.6 s 静音、24 kHz 单声道、16 kbps 的 MP3（LAME，带 ID3 与 Info 帧），模拟
/// Edge 一类在线引擎的输出。由完整版 ffmpeg 生成：
/// `-f lavfi -i anullsrc=r=24000:cl=mono -t 0.6 -c:a libmp3lame -b:a 16k`。
final Uint8List _silenceMp3 = base64Decode(
  'SUQzBAAAAAAAIlRTU0UAAAAOAAADTGF2ZjYyLjEuMTAwAAAAAAAAAAAAAAD/84TAAAAAAAAA'
  'AAAASW5mbwAAAA8AAAAbAAAF0AApKSkxMTExOTk5OUJCQkpKSkpSUlJSWlpaY2NjY2tra2tz'
  'c3Nze3t7hISEhIyMjIyUlJScnJycpaWlpa2trbW1tbW9vb29xsbGxs7OztbW1tbe3t7e5+fn'
  '7+/v7/f39/f///8AAAAATGF2YzYyLjMuAAAAAAAAAAAAAAAAJAJAAAAAAAAABdA+n+8UAAAA'
  'AAAAAAAAAAAAAAAAAAAAAAAAAAD/8yTEAAAAA0gAAAAATEFNRTMuMTAwVVVVVVVVVVVVVVVV'
  'VVVVVUxBTUUzLjEwMFX/8yTEIwAAA0gAAAAAVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVUxB'
  'TUUzLjEwMFX/8yTERgAAA0gAAAAAVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVUxBTUUzLjEw'
  'MFX/8yTEaQAAA0gAAAAAVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVUxBTUUzLjEwMFX/8yTE'
  'jAAAA0gAAAAAVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVUxBTUUzLjEwMFX/8yTErwAAA0gA'
  'AAAAVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVUxBTUUzLjEwMFX/8yTE0gAAA0gAAAAAVVVV'
  'VVVVVVVVVVVVVVVVVVVVVVVVVVVVVUxBTUUzLjEwMFX/8yTE3AAAA0gAAAAAVVVVVVVVVVVV'
  'VVVVVVVVVVVVVVVVVVVVVUxBTUUzLjEwMFX/8yTE3AAAA0gAAAAAVVVVVVVVVVVVVVVVVVVV'
  'VVVVVVVVVVVVVUxBTUUzLjEwMFX/8yTE3AAAA0gAAAAAVVVVVVVVVVVVVVVVVVVVVVVVVVVV'
  'VVVVVUxBTUUzLjEwMFX/8yTE3AAAA0gAAAAAVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVUxB'
  'TUUzLjEwMFX/8yTE3AAAA0gAAAAAVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVUxBTUUzLjEw'
  'MFX/8yTE3AAAA0gAAAAAVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVUxBTUUzLjEwMFX/8yTE'
  '3AAAA0gAAAAAVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVUxBTUUzLjEwMFX/8yTE3AAAA0gA'
  'AAAAVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVUxBTUUzLjEwMFX/8yTE3AAAA0gAAAAAVVVV'
  'VVVVVVVVVVVVVVVVVVVVVVVVVVVVVUxBTUUzLjEwMFX/8yTE3AAAA0gAAAAAVVVVVVVVVVVV'
  'VVVVVVVVVVVVVVVVVVVVVUxBTUUzLjEwMFX/8yTE3AAAA0gAAAAAVVVVVVVVVVVVVVVVVVVV'
  'VVVVVVVVVVVVVUxBTUUzLjEwMFX/8yTE3AAAA0gAAAAAVVVVVVVVVVVVVVVVVVVVVVVVVVVV'
  'VVVVVUxBTUUzLjEwMFX/8yTE3AAAA0gAAAAAVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVUxB'
  'TUUzLjEwMFX/8yTE3AAAA0gAAAAAVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVV'
  'VVX/8yTE3AAAA0gAAAAAVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVX/8yTE'
  '3AAAA0gAAAAAVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVX/8yTE3AAAA0gA'
  'AAAAVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVX/8yTE3AAAA0gAAAAAVVVV'
  'VVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVX/8yTE3AAAA0gAAAAAVVVVVVVVVVVV'
  'VVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVX/8yTE3AAAA0gAAAAAVVVVVVVVVVVVVVVVVVVV'
  'VVVVVVVVVVVVVVVVVVVVVVVVVVU=',
);

/// 解码出的 mov（pcm_s16le 单声道）里的样本。
Int16List _movPcmSamples(Uint8List bytes) {
  final ByteData d = ByteData.sublistView(bytes);
  int offset = 0;
  while (offset + 8 <= bytes.length) {
    int size = d.getUint32(offset);
    final String type = String.fromCharCodes(
      bytes.sublist(offset + 4, offset + 8),
    );
    int header = 8;
    if (size == 1) {
      size = d.getUint64(offset + 8);
      header = 16;
    }
    if (type == 'mdat') {
      final int count = (size - header) ~/ 2;
      final Int16List out = Int16List(count);
      for (int i = 0; i < count; i++) {
        out[i] = d.getInt16(offset + header + i * 2, Endian.little);
      }
      return out;
    }
    offset += size;
  }
  throw StateError('no mdat');
}

/// 5 ms 窗 RMS 从静到响的时刻（毫秒）。
List<int> _toneOnsetsMs(Int16List samples, int rate) {
  final int window = rate * 5 ~/ 1000;
  final List<int> onsets = <int>[];
  bool loud = false;
  for (int start = 0; start + window <= samples.length; start += window) {
    double sum = 0;
    for (int i = start; i < start + window; i++) {
      sum += samples[i] * samples[i];
    }
    final bool nowLoud = sum / window > 2000 * 2000;
    if (nowLoud && !loud) onsets.add(start * 1000 ~/ rate);
    loud = nowLoud;
  }
  return onsets;
}

void main() {
  group('选角 → 每句声音', () {
    final List<TtsPlanSentence> plan = <TtsPlanSentence>[
      _s(1, 0),
      _s(1, 10),
      _s(1, 20),
      _s(2, 0),
    ];

    test('台词按角色取声音；旁白 / 没分配声音的角色 / 没标注的句用默认声音', () {
      final TtsCast cast = TtsCast(
        lines: <String, TtsCastLine>{
          ttsLineKey(1, 10): const TtsCastLine(
            speaker: 'Alice',
            source: TtsCastSource.llm,
          ),
          ttsLineKey(1, 20): const TtsCastLine(
            speaker: 'Bob',
            source: TtsCastSource.user,
          ),
          ttsLineKey(2, 0): const TtsCastLine(
            speaker: kTtsNarrator,
            source: TtsCastSource.llm,
          ),
        },
        voices: <String, String>{'Alice': 'voice_alice'},
      );
      expect(
        resolveTtsSentencePresets(
          sentences: plan,
          indices: <int>[0, 1, 2, 3],
          cast: cast,
          defaultPresetId: 'narrator',
        ),
        <int, String>{
          0: 'narrator',
          1: 'voice_alice',
          2: 'narrator',
          3: 'narrator',
        },
      );
    });

    test('旁白也能单独分配声音；只解析要求的下标', () {
      final TtsCast cast = TtsCast(
        voices: <String, String>{kTtsNarrator: 'voice_narr'},
      );
      expect(
        resolveTtsSentencePresets(
          sentences: plan,
          indices: <int>[3],
          cast: cast,
          defaultPresetId: 'default',
        ),
        <int, String>{3: 'voice_narr'},
      );
    });

    test('空选角表 = 全书默认声音', () {
      expect(
        resolveTtsSentencePresets(
          sentences: plan,
          indices: <int>[0, 1],
          cast: TtsCast(),
          defaultPresetId: 'd',
        ).values,
        everyElement('d'),
      );
    });
  });

  test('TtsRenderGate：同时持有不超过容量，释放后按先来后到放行', () async {
    final TtsRenderGate gate = TtsRenderGate(2);
    int active = 0;
    int peak = 0;
    final List<int> order = <int>[];
    Future<void> task(int id) async {
      await gate.acquire();
      active++;
      if (active > peak) peak = active;
      order.add(id);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      active--;
      gate.release();
    }

    await Future.wait(<Future<void>>[for (int i = 0; i < 6; i++) task(i)]);
    expect(peak, 2);
    expect(order, <int>[0, 1, 2, 3, 4, 5]);
  });
}
