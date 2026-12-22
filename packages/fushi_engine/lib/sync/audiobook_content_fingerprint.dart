/// EPUB 有声书的「内容指纹」：两台设备上同一份内容算出同一个值（BUG-6282）。
///
/// 内容版本（`audiobook_content_revision.dart`）含本机路径与修改时刻，只能跟本机自己
/// 上一次的值比。两台设备之间「是不是同一份」要一个不含路径、不含修改时刻的描述：
///
/// - 每个音频文件（按文件序）：这个文件名下全部 cue 的「章节 href、句序、时长、句子
///   文本」，加上文件的扩展名与字节数。同步包按原字节打包，落地不改字节，两端相同。
///   例外是收端把 AIFF 转成 FLAC（BUG-3312）：无损格式（AIFF / FLAC）的文件只记「无损」，
///   靠 cue 的时长与文本区分；没有 cue 可依据时仍记扩展名与字节数（宁可判成不同）。
/// - 对齐文件、字幕、token sidecar 的字节数。
///
/// 互联 sweep 只在内容版本说不清谁改过时用它，而且只用「相同」这一种结论（两端本来就是
/// 同一份，记下对齐点即可）；不同就交用户选，不据它判谁赢（`decideRemoteAudiobookUpdate`）。
///
/// 算一次要读这本书的全部 cue：按（本书, 内容版本）缓存。cue 只随文件一起换（导入、
/// 重新对齐、换字幕都会改文件，内容版本随之变），所以版本不变时缓存一定还对。
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_engine/sync/sync_asset_package_service.dart'
    show resolveAudiobookAudioFiles;

/// 收端可能改变容器、但内容不变的无损格式（AIFF → FLAC，BUG-3312）。
const Set<String> _losslessExtensions = <String>{'.aiff', '.aif', '.flac'};

/// 每个库各一份缓存：书的 bookKey → （算它时的内容版本, 结果）。
final Expando<Map<String, (String, String)>> _cache =
    Expando<Map<String, (String, String)>>('audiobookContentFingerprint');

/// 算 [audiobook]（与它的配对字幕行 [srtBook]）的内容指纹。[revision] 是它此刻的内容
/// 版本（`audiobookContentState`），只用作缓存键。
Future<String> audiobookContentFingerprint(
  FushiDatabase db, {
  required AudiobookRow audiobook,
  required SrtBookRow srtBook,
  required String revision,
}) async {
  final Map<String, (String, String)> byBook = _cache[db] ??=
      <String, (String, String)>{};
  final (String, String)? hit = byBook[audiobook.bookKey];
  if (hit != null && hit.$1 == revision) return hit.$2;

  final List<String> audio = await resolveAudiobookAudioFiles(
    audioPathsJson: audiobook.audioPathsJson,
    audioRoot: rootRegistry.tryResolveNullable(audiobook.audioRoot),
  );
  final Map<int, StringBuffer> cuesByFile = <int, StringBuffer>{};
  for (final AudioCueRow cue in await db.getCuesForBook(audiobook.bookKey)) {
    cuesByFile
        .putIfAbsent(cue.audioFileIndex, StringBuffer.new)
        .writeln(
          '${cue.chapterHref}\t${cue.sentenceIndex}\t'
          '${cue.endMs - cue.startMs}\t${cue.cueText}',
        );
  }
  final List<String> signatures = <String>[
    for (int i = 0; i < audio.length; i++)
      _digest(
        'a1-',
        '${await _audioFileMark(audio[i], hasCues: cuesByFile[i] != null)}\n'
            '${cuesByFile[i] ?? ''}',
      ),
  ];

  final String srtPath = rootRegistry.localPathOrEmpty(srtBook.srtPath);
  final StringBuffer sig = StringBuffer('audiobook-fingerprint-v1\n')
    ..writeln('audio ${signatures.length}')
    ..writeAll(signatures.map((String s) => '$s\n'))
    ..writeln(
      'alignment ${audiobook.alignmentFormat} '
      '${await _fileSize(rootRegistry.localPathOrEmpty(audiobook.alignmentPath))}',
    )
    ..writeln('srt ${await _fileSize(srtPath)}')
    ..writeln(
      'tokens ${srtPath.isEmpty ? '-' : await _fileSize(p.setExtension(srtPath, '.tokens.jsonl'))}',
    );
  final String result = _digest('f1-', sig.toString());
  byBook[audiobook.bookKey] = (revision, result);
  return result;
}

/// 音频文件本身在指纹里的记法（见库注释）。
Future<String> _audioFileMark(String path, {required bool hasCues}) async {
  final String ext = p.extension(path).toLowerCase();
  if (hasCues && _losslessExtensions.contains(ext)) return 'lossless';
  return '$ext ${await _fileSize(path)}';
}

/// [prefix] 加 [text] 的 SHA-256 前 16 字节（32 位十六进制）。
String _digest(String prefix, String text) {
  final List<int> digest = sha256.convert(utf8.encode(text)).bytes;
  final StringBuffer hex = StringBuffer(prefix);
  for (int i = 0; i < 16; i++) {
    hex.write(digest[i].toRadixString(16).padLeft(2, '0'));
  }
  return hex.toString();
}

/// 文件大小；不存在 / stat 失败为 `-`。
Future<String> _fileSize(String path) async {
  if (path.isEmpty) return '-';
  try {
    final FileStat stat = await File(path).stat();
    if (stat.type != FileSystemEntityType.file) return '-';
    return '${stat.size}';
  } on FileSystemException {
    return '-';
  }
}
