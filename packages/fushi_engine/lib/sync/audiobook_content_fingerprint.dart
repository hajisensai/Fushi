/// EPUB 有声书的「内容指纹」：两台设备上同一份内容算出同一个值（BUG-6374）。
///
/// 内容版本（`audiobook_content_revision.dart`）含本机路径与修改时刻，只能跟本机自己
/// 上一次的值比。两台设备之间「是不是同一份」要一个不含路径、不含修改时刻的描述：
///
/// - 每个音频文件（按文件序）：这个文件名下全部 cue 的每一个字段（章节 href、句序、正文
///   锚点、起止、文本、逐 token 时间），加上文件的扩展名、字节数与内容抽样（头 / 中 / 尾各
///   [_sampleBytes] 字节）。同步包按原字节打包，落地不改字节，两端相同。例外是收端把 AIFF
///   转成 FLAC（BUG-3312）：无损格式（AIFF / FLAC）的文件只记「无损」，靠 cue 区分；没有 cue
///   可依据时仍记文件本身（宁可判成不同）。
/// - 对齐文件、字幕、token sidecar 的完整内容哈希（都是小文本文件）。
///
/// 含「无损」记法的指纹是**近似**的（[audiobookFingerprintIsExact] 为 false）：它看不出只换了
/// 音频、cue 没动的改动。近似指纹相同只在「从没对齐过」时够用；已知有一端变过时，只有精确
/// 指纹相同才能断定内容没变、不必传输（`decideRemoteAudiobookUpdate`）。
///
/// 算一次要读这本书的全部 cue 与文件抽样：按（本书, 内容版本）缓存。文件与 cue 的任何改写
/// 都会让内容版本变（`audiobook_content_revision.dart`），所以版本不变时缓存一定还对。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:fushi_compute/fushi_compute.dart' show ffcSha256File;
import 'package:fushi_audio/fushi_audio_core.dart' show CueTokenTiming;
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
          '${cue.chapterHref}\t${cue.sentenceIndex}\t${cue.textFragmentId}\t'
          '${cue.startMs}\t${cue.endMs}\t${cue.cueText}\t'
          // 收端落库前过一遍同一个编解码，坏值不落：两端按规整后的写法比。
          '${CueTokenTiming.tryParseJson(cue.tokenTimingJson)?.toJson() ?? ''}',
        );
  }
  bool exact = true;
  for (int i = 0; i < audio.length; i++) {
    if (_isLossless(audio[i]) && cuesByFile[i] != null) exact = false;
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
  final StringBuffer sig = StringBuffer('audiobook-fingerprint-v2\n')
    ..writeln('audio ${signatures.length}')
    ..writeAll(signatures.map((String s) => '$s\n'))
    ..writeln(
      'alignment ${audiobook.alignmentFormat} '
      '${await _fileHash(rootRegistry.localPathOrEmpty(audiobook.alignmentPath))}',
    )
    ..writeln('srt ${await _fileHash(srtPath)}')
    ..writeln(
      'tokens ${srtPath.isEmpty ? '-' : await _fileHash(p.setExtension(srtPath, '.tokens.jsonl'))}',
    );
  final String result = _digest(
    exact ? _exactPrefix : _approximatePrefix,
    sig.toString(),
  );
  byBook[audiobook.bookKey] = (revision, result);
  return result;
}

const String _exactPrefix = 'f2-';
const String _approximatePrefix = 'f2w-';

/// [fingerprint] 是不是精确的：相同就能断定两份内容一样（见库注释）。
bool audiobookFingerprintIsExact(String fingerprint) =>
    !fingerprint.startsWith(_approximatePrefix);

bool _isLossless(String path) =>
    _losslessExtensions.contains(p.extension(path).toLowerCase());

/// 音频文件本身在指纹里的记法（见库注释）。
Future<String> _audioFileMark(String path, {required bool hasCues}) async {
  if (hasCues && _isLossless(path)) return 'lossless';
  return '${p.extension(path).toLowerCase()} ${await _fileSample(path)}';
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

const String _missing = '-';

/// 抽样每一段的字节数。
const int _sampleBytes = 16 * 1024;

/// 小文件的内容哈希；不存在 / 读不了为 [_missing]。
Future<String> _fileHash(String path) async {
  if (path.isEmpty) return _missing;
  try {
    return await ffcSha256File(path);
  } on FileSystemException {
    return _missing;
  }
}

/// 大文件的「字节数 + 头 / 中 / 尾抽样哈希」；不存在 / 读不了为 [_missing]。同样大小、内容
/// 不同的音频（同码率重新合成的一章）靠抽样认出来，不必把几百 MB 读一遍。
Future<String> _fileSample(String path) async {
  if (path.isEmpty) return _missing;
  RandomAccessFile? file;
  try {
    file = await File(path).open();
    final int length = await file.length();
    final BytesBuilder sample = BytesBuilder(copy: false);
    for (final int start in <int>{
      0,
      math.max(0, length ~/ 2 - _sampleBytes ~/ 2),
      math.max(0, length - _sampleBytes),
    }) {
      await file.setPosition(start);
      sample.add(await file.read(_sampleBytes));
    }
    return '$length:${sha256.convert(sample.takeBytes())}';
  } on FileSystemException {
    return _missing;
  } finally {
    await file?.close();
  }
}
