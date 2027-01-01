/// 有声书「内容版本」：host 上这本书的音频或字幕一变，值就变；其余（标题、封面、
/// 断点、调轴、对齐健康度）变了不算。
///
/// 两个消费者，同一个值：
/// - 互联有声书清单的 `RemoteAudiobookInfo.contentRevision`：client 记下下载时的
///   值，之后清单里的值不同 = host 上换过内容，提示「有更新」；
/// - host 的导出包缓存（`ExportPackageCache.obtain` 的 `version`）：缓存的包只在
///   版本相同时命中，换过内容的书下一次普通下载就重新打包，不必等 15 分钟 TTL。
///
/// 从已有数据推导，不落库、不加列：DB 里登记的路径（音频清单、对齐 / 字幕路径）、这些
/// 文件的大小与修改时刻，再加这本书 cue 的代次（[FushiDatabase.cueGenerationOf]）。改内容的
/// 写入路径（服务端库根重扫、app 换字幕 / 换音频、对端推送的有声书包）会改前两项，只改库里
/// cue 而不碰文件的（「重新匹配字幕」）改第三项，所以不需要每条写入路径各自通知谁。
///
/// 路径取**库里的逻辑形态**（[StoredPath]），不取解析后的绝对路径：iOS 升级换容器、用户
/// 搬数据根都会让每个绝对路径变掉，而内容一字未改。
///
/// 值变了只说明「可能改过」：文件被重新拷贝（修改时刻变）、同样的 cue 重写一遍也会变。要不要
/// 传输由 `decideRemoteAudiobookUpdate` 再比内容指纹决定。
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_engine/sync/sync_asset_package_service.dart'
    show resolveAudiobookAudioFiles;

/// 一本有声书此刻的「音频是否完好」与「内容版本」，一次磁盘遍历同时得出。
typedef AudiobookContentState = ({bool hasAudio, String revision});

/// 算 [srtBook]（EPUB 有声书再加它的 [audiobook] 行）的 [AudiobookContentState]。
///
/// `hasAudio` 与 `audiobookAudioIsIntact` 同一判据（BUG-2551）：EPUB 有声书看
/// `audiobooks` 行的音频，独立字幕书看 `srt_books` 行的音频；至少一个文件且全部在盘上。
///
/// `revision` 是 `r2-` 加 32 位十六进制（SHA-256 前 16 字节），纯 ASCII。前缀是算法代数：
/// 不同代数的两个值不可比（[audiobookRevisionsComparable]）。
///
/// [files] 是逐文件大小 / 时刻的量过即用表：要在写锁里再核对一次的调用方先在锁外算一遍把它
/// 填满，锁里传同一张，库行与 cue 代数照样重读，只有锁外没见过的路径才碰盘——几十集音频放在
/// 断开的网络盘上时，逐个 stat 会把写锁占到别的进程报 locked。
Future<AudiobookContentState> audiobookContentState(
  FushiDatabase db, {
  Map<String, String>? files,
  required AudiobookRow? audiobook,
  required SrtBookRow srtBook,
}) async {
  final StringBuffer sig = StringBuffer('audiobook-content-v2\n');
  final Map<String, String> measured = files ?? <String, String>{};
  Future<String> signatureOf(String path) async =>
      measured[path] ??= await _fileSignature(path);

  Future<bool> addAudio(
    String label,
    List<StoredPathElement>? json,
    String? root,
  ) async {
    final List<String> paths = await resolveAudiobookAudioFiles(
      audioPathsJson: json,
      audioRoot: root,
    );
    sig.writeln('$label ${paths.length}');
    bool intact = paths.isNotEmpty;
    for (int i = 0; i < paths.length; i++) {
      final String stat = await signatureOf(paths[i]);
      if (stat == _missing) intact = false;
      // 清单与解析出的路径一一对应（解析不了的那格是空串，照样占位）。
      sig.writeln('${json?[i].jsonValue}\t$stat');
    }
    return intact;
  }

  bool hasAudio;
  if (audiobook != null) {
    hasAudio = await addAudio(
      'audiobook-audio',
      audiobook.audioPathsJson,
      rootRegistry.tryResolveNullable(audiobook.audioRoot),
    );
    sig
      ..writeln('alignment ${audiobook.alignmentFormat}')
      ..writeln(
        '${audiobook.alignmentPath?.encode()}\t'
        '${await signatureOf(rootRegistry.localPathOrEmpty(audiobook.alignmentPath))}',
      );
    // 配对 SrtBook 的音频也进包（`exportAudioDatabasePackage` 两行都读）。
    await addAudio(
      'srt-audio',
      srtBook.audioPathsJson,
      rootRegistry.tryResolveNullable(srtBook.audioRoot),
    );
  } else {
    hasAudio = await addAudio(
      'srt-audio',
      srtBook.audioPathsJson,
      rootRegistry.tryResolveNullable(srtBook.audioRoot),
    );
  }
  sig.writeln(
    'srt ${srtBook.srtPath?.encode()}\t${await signatureOf(rootRegistry.localPathOrEmpty(srtBook.srtPath))}',
  );
  // 逐 token 时间 sidecar 跟着字幕进包（BUG-3248），换了也算换字幕。
  if (rootRegistry.localPathOrEmpty(srtBook.srtPath).isNotEmpty) {
    final String sidecar = p.setExtension(
      rootRegistry.localPathOrEmpty(srtBook.srtPath),
      '.tokens.jsonl',
    );
    sig.writeln('tokens\t${await signatureOf(sidecar)}');
  }

  final String cueKey =
      audiobook?.bookKey ??
      bookKeyOfAudiobookId(srtBook.audiobookId) ??
      srtBook.uid;
  sig.writeln('cues ${await db.cueGenerationOf(cueKey)}');

  final List<int> digest = sha256.convert(utf8.encode(sig.toString())).bytes;
  final StringBuffer hex = StringBuffer('r2-');
  for (int i = 0; i < 16; i++) {
    hex.write(digest[i].toRadixString(16).padLeft(2, '0'));
  }
  return (hasAudio: hasAudio, revision: hex.toString());
}

/// 两个内容版本是不是同一代算法算的。换过算法的 host 报的值必然与旧记录不同，不能据此说
/// 「host 上换过内容」。
bool audiobookRevisionsComparable(String a, String b) =>
    _revisionScheme(a) == _revisionScheme(b);

final RegExp _revisionPrefix = RegExp(r'^r\d+-');

String _revisionScheme(String revision) =>
    _revisionPrefix.stringMatch(revision) ?? '';

const String _missing = '-';

/// `<size>:<mtimeMs>`；不存在 / stat 失败为 [_missing]。
Future<String> _fileSignature(String path) async {
  if (path.isEmpty) return _missing;
  try {
    final FileStat stat = await File(path).stat();
    if (stat.type != FileSystemEntityType.file) return _missing;
    return '${stat.size}:${stat.modified.millisecondsSinceEpoch}';
  } on FileSystemException {
    return _missing;
  }
}
