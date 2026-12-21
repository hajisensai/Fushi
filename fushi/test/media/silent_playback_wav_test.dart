import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import '../../integration_test/support/silent_playback_wav.dart';

void main() {
  for (final (int rate, int ms) in <(int, int)>[
    (8000, 600),
    (16000, 250),
    (22050, 600),
  ]) {
    test('BUG-6247: 自动播放的 WAV 保留 $rate Hz / $ms ms，所有 PCM 样本静音', () {
      final Uint8List wav = silentPlaybackWav(rate: rate, milliseconds: ms);
      final ByteData header = ByteData.sublistView(wav);
      expect(ascii.decode(wav.sublist(0, 4)), 'RIFF');
      expect(header.getUint32(4, Endian.little), wav.length - 8);
      expect(ascii.decode(wav.sublist(8, 16)), 'WAVEfmt ');
      expect(header.getUint16(20, Endian.little), 1);
      expect(header.getUint16(22, Endian.little), 1);
      expect(header.getUint32(24, Endian.little), rate);
      expect(header.getUint32(28, Endian.little), rate * 2);
      expect(header.getUint16(34, Endian.little), 16);
      expect(ascii.decode(wav.sublist(36, 40)), 'data');
      expect(header.getUint32(40, Endian.little), wav.length - 44);
      expect(wav.length - 44, rate * ms * 2 ~/ 1000);
      expect(wav.skip(44), everyElement(0));
    });
  }
}
