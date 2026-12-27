/// MP4 / M4A 的播放时长：只读文件头，不解码。
library;

import 'dart:io';
import 'dart:typed_data';

/// mp4 / m4a 的播放时长（毫秒，按 `mvhd`——已扣掉编辑列表裁掉的 AAC 前导样本；
/// `mdhd` 的时长会多出那 1024 个样本）。
Future<int?> readMp4PresentationDurationMs(String path) =>
    _readMoovBoxDurationMs(path, 'mvhd');

/// `mvhd` 与 `mdhd` 的版本 0 / 1 布局在时长字段之前完全相同。
int? _boxDurationMs(Uint8List moov, String box) {
  final List<int> name = box.codeUnits;
  for (int i = 4; i + 4 <= moov.length; i++) {
    // `i` 是盒子类型所在位置（前 4 字节是盒子长度）。
    if (moov[i] != name[0] ||
        moov[i + 1] != name[1] ||
        moov[i + 2] != name[2] ||
        moov[i + 3] != name[3]) {
      continue;
    }
    final int body = i + 4;
    if (body + 24 > moov.length) return null;
    final ByteData d = ByteData.sublistView(moov, body);
    final int version = d.getUint8(0);
    final int scale;
    final int duration;
    if (version == 1) {
      if (body + 36 > moov.length) return null;
      scale = d.getUint32(20);
      duration = d.getUint64(24);
    } else {
      scale = d.getUint32(12);
      duration = d.getUint32(16);
    }
    if (scale <= 0) return null;
    return (duration * 1000 / scale).round();
  }
  return null;
}

Future<int?> _readMoovBoxDurationMs(String path, String box) async {
  final RandomAccessFile raf = await File(path).open();
  try {
    final int length = await raf.length();
    int offset = 0;
    while (offset + 8 <= length) {
      await raf.setPosition(offset);
      final Uint8List header = await raf.read(16);
      if (header.length < 8) return null;
      final ByteData h = ByteData.sublistView(header);
      int size = h.getUint32(0);
      final String type = String.fromCharCodes(header.sublist(4, 8));
      int headerLen = 8;
      if (size == 1) {
        if (header.length < 16) return null;
        size = h.getUint64(8);
        headerLen = 16;
      } else if (size == 0) {
        size = length - offset;
      }
      if (size < headerLen) return null;
      if (type == 'moov') {
        // 头部是按 16 字节读的，读 moov 内容前回到头部之后。
        await raf.setPosition(offset + headerLen);
        final Uint8List moov = await raf.read(size - headerLen);
        return _boxDurationMs(moov, box);
      }
      offset += size;
    }
    return null;
  } finally {
    await raf.close();
  }
}
