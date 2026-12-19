/// 有声书「内容版本」：host 上这本书的音频或字幕一变，值就变；其余（标题、封面、
/// 断点、调轴、对齐健康度）变了不算。
///
/// 两个消费者，同一个值：
/// - 互联有声书清单的 `RemoteAudiobookInfo.contentRevision`：client 记下下载时的
///   值，之后清单里的值不同 = host 上换过内容，提示「有更新」；
/// - host 的导出包缓存（`ExportPackageCache.obtain` 的 `version`）：缓存的包只在
///   版本相同时命中，换过内容的书下一次普通下载就重新打包，不必等 15 分钟 TTL。
///
/// 从已有数据推导，不落库、不加列：DB 里的路径（音频清单、对齐 / 字幕路径）加上这些
/// 文件的大小与修改时刻。所有改内容的写入路径（服务端库根重扫、app 换字幕 / 换音频、
/// 对端推送的有声书包）都会改其中至少一项，所以不需要每条写入路径各自通知谁。
///
/// 已知不覆盖：只改 DB 里 cue 而不碰字幕文件与音频的写入（目前没有这样的路径）。
///
/// 同一次遍历还得出「内容指纹」（[AudiobookContentState.fingerprint]）：只由各文件的
/// **大小**按顺序组成，不含路径与修改时刻，所以两台设备上同一份内容算出同一个值（同步
/// 包按原字节 STORE 打包，落地不改字节）。版本只能跟本机上一次的值比；两台设备之间
/// 「是不是同一份」只能比指纹——互联 sweep 在两端没有对齐记录时靠它分辨「本来就一样」
/// 与「早已分叉」（BUG-6282）。已知会误判「不同」：收端把 AIFF 转成 FLAC 的书（BUG-3312）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_engine/sync/sync_asset_package_service.dart'
    show resolveAudiobookAudioFiles;

/// 一本有声书此刻的「音频是否完好」「内容版本」与「内容指纹」，一次磁盘遍历同时得出。
typedef AudiobookContentState = ({
  bool hasAudio,
  String revision,
  String fingerprint,
});

/// 算 [srtBook]（EPUB 有声书再加它的 [audiobook] 行）的 [AudiobookContentState]。
///
/// `hasAudio` 与 `audiobookAudioIsIntact` 同一判据（BUG-2551）：EPUB 有声书看
/// `audiobooks` 行的音频，独立字幕书看 `srt_books` 行的音频；至少一个文件且全部在盘上。
///
/// `revision` 是 `r1-` 加 32 位十六进制（SHA-256 前 16 字节），纯 ASCII；`fingerprint`
/// 是 `f1-` 加同样长度的十六进制，见库注释。
Future<AudiobookContentState> audiobookContentState({
  required AudiobookRow? audiobook,
  required SrtBookRow srtBook,
}) async {
  final StringBuffer sig = StringBuffer('audiobook-content-v1\n');
  final StringBuffer fingerprint = StringBuffer('audiobook-fingerprint-v1\n');

  // [fingerprinted]：这组音频进不进指纹。EPUB 有声书只取 audiobooks 行那组：配对字幕行
  // 的音频列在收端落地时总被写成同一份清单，在原设备上却未必，进了指纹两端就永远不等。
  Future<bool> addAudio(
    String label,
    List<StoredPathElement>? json,
    String? root, {
    bool fingerprinted = true,
  }) async {
    final List<String> paths = await resolveAudiobookAudioFiles(
      audioPathsJson: json,
      audioRoot: root,
    );
    sig.writeln('$label ${paths.length}');
    if (fingerprinted) fingerprint.writeln('$label ${paths.length}');
    bool intact = paths.isNotEmpty;
    for (final String path in paths) {
      final _FileSignature stat = await _fileSignature(path);
      if (stat.missing) intact = false;
      sig.writeln('$path\t${stat.versioned}');
      if (fingerprinted) fingerprint.writeln(stat.size);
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
    final _FileSignature alignment = await _fileSignature(
      rootRegistry.localPathOrEmpty(audiobook.alignmentPath),
    );
    sig
      ..writeln('alignment ${audiobook.alignmentFormat}')
      ..writeln(
        '${rootRegistry.tryResolveNullable(audiobook.alignmentPath)}\t'
        '${alignment.versioned}',
      );
    fingerprint.writeln(
      'alignment ${audiobook.alignmentFormat} ${alignment.size}',
    );
    // 配对 SrtBook 的音频也进包（`exportAudioDatabasePackage` 两行都读）。
    await addAudio(
      'srt-audio',
      srtBook.audioPathsJson,
      rootRegistry.tryResolveNullable(srtBook.audioRoot),
      fingerprinted: false,
    );
  } else {
    hasAudio = await addAudio(
      'srt-audio',
      srtBook.audioPathsJson,
      rootRegistry.tryResolveNullable(srtBook.audioRoot),
    );
  }
  final _FileSignature srt = await _fileSignature(
    rootRegistry.localPathOrEmpty(srtBook.srtPath),
  );
  sig.writeln(
    'srt ${rootRegistry.tryResolveNullable(srtBook.srtPath)}\t${srt.versioned}',
  );
  fingerprint.writeln('srt ${srt.size}');
  // 逐 token 时间 sidecar 跟着字幕进包（BUG-3248），换了也算换字幕。
  if (rootRegistry.localPathOrEmpty(srtBook.srtPath).isNotEmpty) {
    final String sidecar = p.setExtension(
      rootRegistry.localPathOrEmpty(srtBook.srtPath),
      '.tokens.jsonl',
    );
    final _FileSignature tokens = await _fileSignature(sidecar);
    sig.writeln('tokens\t${tokens.versioned}');
    fingerprint.writeln('tokens ${tokens.size}');
  }

  return (
    hasAudio: hasAudio,
    revision: _digest('r1-', sig),
    fingerprint: _digest('f1-', fingerprint),
  );
}

/// [prefix] 加 [text] 的 SHA-256 前 16 字节（32 位十六进制）。
String _digest(String prefix, StringBuffer text) {
  final List<int> digest = sha256.convert(utf8.encode(text.toString())).bytes;
  final StringBuffer hex = StringBuffer(prefix);
  for (int i = 0; i < 16; i++) {
    hex.write(digest[i].toRadixString(16).padLeft(2, '0'));
  }
  return hex.toString();
}

/// 一个文件的 stat 结果：[versioned] 进内容版本（`<size>:<mtimeMs>`），[size] 进内容
/// 指纹（只有大小）。不存在 / stat 失败两者都是 `-`。
typedef _FileSignature = ({bool missing, String versioned, String size});

const _FileSignature _missingFile = (missing: true, versioned: '-', size: '-');

Future<_FileSignature> _fileSignature(String path) async {
  if (path.isEmpty) return _missingFile;
  try {
    final FileStat stat = await File(path).stat();
    if (stat.type != FileSystemEntityType.file) return _missingFile;
    return (
      missing: false,
      versioned: '${stat.size}:${stat.modified.millisecondsSinceEpoch}',
      size: '${stat.size}',
    );
  } on FileSystemException {
    return _missingFile;
  }
}
