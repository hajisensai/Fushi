/// 来源扫描用的内容指纹：只用列目录 / stat 就拿得到的元数据，不读内容。
///
/// 引擎扫描器（签名、负向表、换过没有）与删除事务（`source_entries` 的「已移除」标记，
/// 见 `database_source_dismissals.part.dart`）必须算出同一个值，两边都只用这里。
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:path/path.dart' as p;

import '../storage/root_registry.dart' show computeWithRoots;

/// 一个源文件的内容指纹：ETag 优先，否则「字节数 + 修改时刻」能拿到几样拼几样；
/// 一样都没有返回 null（调用方因此不缓存负向结果）。
///
/// 只拿传输**列目录时顺带给出**的元数据，不为算指纹多发请求 / 多读内容。
String? sourceContentFingerprint({
  int? sizeBytes,
  int? modifiedAt,
  String? etag,
}) {
  final String? tag = etag?.trim();
  if (tag != null && tag.isNotEmpty) return 'e:$tag';
  if (sizeBytes == null && modifiedAt == null) return null;
  return 's:${sizeBytes ?? '-'}|m:${modifiedAt ?? '-'}';
}

/// 本地文件 [path] 的内容指纹（字节数 + 修改时刻微秒）；stat 失败返回 null。
String? localSourceContentFingerprint(String path) {
  try {
    final FileStat stat = FileStat.statSync(path);
    if (stat.type == FileSystemEntityType.notFound) return null;
    return sourceContentFingerprint(
      sizeBytes: stat.size,
      modifiedAt: stat.modified.microsecondsSinceEpoch,
    );
  } catch (_) {
    return null;
  }
}

/// 本地归组单元 [path] 的指纹，用来认「挪了位置 / 改了名的同一个东西」：文件取
/// [localSourceContentFingerprint]；目录（一卷散图、一个游戏目录、一本有声书）取它**直接**
/// 含有的文件的「名字 + 字节数 + 修改时刻」之和。目录自己的名字不算进去，改名后仍认得出；
/// 只含子目录、列不出或不存在时为 null（认不出就按新的算，不凭空认）。
String? localSourceUnitFingerprint(String path) {
  try {
    if (FileSystemEntity.typeSync(path) != FileSystemEntityType.directory) {
      return localSourceContentFingerprint(path);
    }
    final List<String> files = <String>[
      for (final FileSystemEntity e in Directory(
        path,
      ).listSync(followLinks: false))
        if (e is File)
          '${p.basename(e.path)}\u0000'
              '${localSourceContentFingerprint(e.path) ?? '-'}',
    ]..sort();
    if (files.isEmpty) return null;
    return 'd:${sha256.convert(utf8.encode(files.join('\n')))}';
  } catch (_) {
    return null;
  }
}

/// [fingerprint] 是目录单元的（[localSourceUnitFingerprint]），不是单个文件的。
bool isDirectoryUnitFingerprint(String fingerprint) =>
    fingerprint.startsWith('d:');

/// [paths] 各自的 [localSourceUnitFingerprint]（路径 → 指纹），在后台 isolate 里取：一批散图卷
/// 要列目录并逐个 stat，网络盘断开时一次 stat 就能等上几十秒，不能占着界面或写事务。
Future<Map<String, String?>> localSourceUnitFingerprints(
  Iterable<String> paths,
) async {
  final List<String> wanted = paths.toSet().toList(growable: false);
  if (wanted.isEmpty) return const <String, String?>{};
  return computeWithRoots(
    _unitFingerprintsOf,
    wanted,
    debugName: 'source-unit-fingerprints',
  );
}

Map<String, String?> _unitFingerprintsOf(List<String> paths) =>
    <String, String?>{
      for (final String path in paths) path: localSourceUnitFingerprint(path),
    };
