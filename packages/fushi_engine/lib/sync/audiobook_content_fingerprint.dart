/// EPUB 有声书的「内容指纹」：两台设备上同一份内容算出同一个值（BUG-6282）。
///
/// 内容版本（`audiobook_content_revision.dart`）含本机路径与修改时刻，只能跟本机自己
/// 上一次的值比。两台设备之间「是不是同一份」「谁是谁的扩充」要一个不含路径、不含修改
/// 时刻、也不随音频容器格式变的描述：
///
/// - 每个音频文件一个**签名**（[AudiobookContentFingerprint.audioSignatures]，按文件序）：
///   这个文件名下全部 cue 的「章节 href、句序、时长、句子文本」的哈希。cue 随同步包原样
///   落库，两端逐字节相同；收端把 AIFF 转成 FLAC（BUG-3312）不改 cue，所以签名也不变。
///   文件里换了一段音频（重新生成、重新对齐）cue 的时长 / 文本就变。没有 cue 的文件
///   退回到「扩展名 + 字节数」：各文件签名互不相同，扩充判定不会把无 cue 的文件当成同一份。
/// - **指纹**（[AudiobookContentFingerprint.fingerprint]）：签名序列，加上对齐文件、字幕、
///   token sidecar 的大小（同步包按原字节打包，落地不改字节）。
///
/// 互联 sweep 在内容版本说不清谁改过时用它：指纹相同 = 同一份；一端的签名多重集严格
/// 包含另一端的 = 那一端是另一端加了章节的扩充（判定见 `decideRemoteAudiobookUpdate`）。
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

/// 一本 EPUB 有声书的内容指纹与逐文件签名。
typedef AudiobookContentFingerprint = ({
  String fingerprint,
  List<String> audioSignatures,
});

/// 每个库各一份缓存：书的 bookKey → （算它时的内容版本, 结果）。
final Expando<Map<String, (String, AudiobookContentFingerprint)>> _cache =
    Expando<Map<String, (String, AudiobookContentFingerprint)>>(
      'audiobookContentFingerprint',
    );

/// 算 [audiobook]（与它的配对字幕行 [srtBook]）的内容指纹。[revision] 是它此刻的内容
/// 版本（`audiobookContentState`），只用作缓存键。
Future<AudiobookContentFingerprint> audiobookContentFingerprint(
  FushiDatabase db, {
  required AudiobookRow audiobook,
  required SrtBookRow srtBook,
  required String revision,
}) async {
  final Map<String, (String, AudiobookContentFingerprint)> byBook =
      _cache[db] ??= <String, (String, AudiobookContentFingerprint)>{};
  final (String, AudiobookContentFingerprint)? hit = byBook[audiobook.bookKey];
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
      cuesByFile[i] == null
          // 没有 cue 的文件（没对齐过）不能共用「空」签名，否则任何一份无 cue 的长版本
          // 都算任何一份短版本的扩充，会盖掉对端不同的内容。退回到它自己的格式与字节
          // 数：两端字节相同才相同（这时 AIFF → FLAC 转过的会被当成不同，宁可报冲突）。
          ? _digest(
              'a1-',
              'nocue ${p.extension(audio[i]).toLowerCase()} '
                  '${await _fileSize(audio[i])}',
            )
          : _digest('a1-', cuesByFile[i].toString()),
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
  final AudiobookContentFingerprint result = (
    fingerprint: _digest('f1-', sig.toString()),
    audioSignatures: List<String>.unmodifiable(signatures),
  );
  byBook[audiobook.bookKey] = (revision, result);
  return result;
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

/// [larger] 是否是 [smaller] 加了音频文件的扩充：[smaller] 的每个签名都在 [larger] 里
/// （按次数计，多重集包含），且 [larger] 严格多。顺序不论：在前面插入章节、调整文件序
/// 都还是扩充。
bool audiobookExtends(List<String> larger, List<String> smaller) {
  if (larger.length <= smaller.length) return false;
  final Map<String, int> available = <String, int>{};
  for (final String s in larger) {
    available[s] = (available[s] ?? 0) + 1;
  }
  for (final String s in smaller) {
    final int left = available[s] ?? 0;
    if (left == 0) return false;
    available[s] = left - 1;
  }
  return true;
}
