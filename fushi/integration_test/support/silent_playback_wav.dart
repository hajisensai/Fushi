import 'dart:typed_data';

/// 能启动真实解码、计时、自动播放和设备恢复，但不会向扬声器送出音调。
/// 只测播放链路的用例在源头生成数字静音，避免音量恢复或切换设备时漏音。
Uint8List silentPlaybackWav({required int rate, required int milliseconds}) {
  final int samples = (rate * milliseconds / 1000).round();
  final ByteData bytes = ByteData(44 + samples * 2);
  void ascii(int offset, String value) {
    for (int i = 0; i < value.length; i++) {
      bytes.setUint8(offset + i, value.codeUnitAt(i));
    }
  }

  ascii(0, 'RIFF');
  bytes.setUint32(4, bytes.lengthInBytes - 8, Endian.little);
  ascii(8, 'WAVEfmt ');
  bytes.setUint32(16, 16, Endian.little);
  bytes.setUint16(20, 1, Endian.little);
  bytes.setUint16(22, 1, Endian.little);
  bytes.setUint32(24, rate, Endian.little);
  bytes.setUint32(28, rate * 2, Endian.little);
  bytes.setUint16(32, 2, Endian.little);
  bytes.setUint16(34, 16, Endian.little);
  ascii(36, 'data');
  bytes.setUint32(40, samples * 2, Endian.little);
  // 有符号 16-bit PCM 以全零表示静音，ByteData 构造时已清零。
  return bytes.buffer.asUint8List();
}
