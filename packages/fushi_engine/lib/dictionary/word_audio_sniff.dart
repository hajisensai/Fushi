/// 「这段响应是不是音频」的判别（app 与无头服务端的远端发音源共用）。
library;

import 'dart:typed_data';

/// 远端响应是不是一段音频；是则返回落盘扩展名，不是返回 null。
///
/// 判据（确定性，不靠「先当 JSON 解析、失败再说」）：
/// 1. 文件魔数——最可靠，也给出准确扩展名；
/// 2. `Content-Type: audio/*`——服务器明说是音频（魔数没认出的编码，扩展名按
///    子类型给，认不出用 `mp3`，原生播放器按内容嗅探）。
///
/// `application/octet-stream` 这类不表态的类型只看魔数。
String? sniffWordAudioExtension(Uint8List bytes, {String? contentType}) {
  final String? magic = _audioExtensionByMagic(bytes);
  if (magic != null) return magic;
  final String mime = (contentType ?? '').split(';').first.trim().toLowerCase();
  if (!mime.startsWith('audio/')) return null;
  return _audioExtensionByMimeSubtype(mime.substring('audio/'.length));
}

String? _audioExtensionByMagic(Uint8List b) {
  bool ascii(int offset, String tag) {
    if (b.length < offset + tag.length) return false;
    for (int i = 0; i < tag.length; i++) {
      if (b[offset + i] != tag.codeUnitAt(i)) return false;
    }
    return true;
  }

  if (ascii(0, 'ID3')) return 'mp3';
  if (ascii(0, 'OggS')) return 'ogg';
  if (ascii(0, 'fLaC')) return 'flac';
  if (ascii(0, 'RIFF') && ascii(8, 'WAVE')) return 'wav';
  if (ascii(4, 'ftyp')) return 'm4a';
  if (b.length >= 4 &&
      b[0] == 0x1A &&
      b[1] == 0x45 &&
      b[2] == 0xDF &&
      b[3] == 0xA3) {
    return 'webm';
  }
  // MPEG 音频帧同步字 0xFFE/0xFFF：layer 位为 00 的是 ADTS（AAC），否则是 MP3
  // （无 ID3 头的裸 MP3 帧）。
  if (b.length >= 2 && b[0] == 0xFF && (b[1] & 0xE0) == 0xE0) {
    return (b[1] & 0x06) == 0 ? 'aac' : 'mp3';
  }
  return null;
}

String _audioExtensionByMimeSubtype(String subtype) {
  switch (subtype) {
    case 'aac':
    case 'aacp':
    case 'x-aac':
      return 'aac';
    case 'ogg':
    case 'opus':
    case 'vorbis':
      return 'ogg';
    case 'wav':
    case 'wave':
    case 'x-wav':
    case 'vnd.wave':
      return 'wav';
    case 'flac':
    case 'x-flac':
      return 'flac';
    case 'mp4':
    case 'm4a':
    case 'x-m4a':
      return 'm4a';
    case 'webm':
      return 'webm';
    default:
      return 'mp3';
  }
}
