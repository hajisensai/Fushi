/// 内置引擎 fast-resume 文件（libtorrent `write_resume_data_buf` 产出的 bencode
/// 字典，native `ht_save_resume_data` 落成 `<resumeDir>/<infohash>.resume`）里
/// 的 `save_path` 改写（BUG-3541）。
///
/// 为什么要改写：`ht_load_resume_dir` 用 `lt::read_resume_data` 原样读回 resume
/// 里记的**绝对** save_path。数据根迁移 / 沙箱重定位把默认下载根
/// `<documents>/anime_downloads/content` 连同文件一起搬走后，不改写的 resume
/// 会让种子指向已搬空的旧目录（续传从零开始、做种断）。
///
/// 只做字节级拼接：定位顶层字典里 `save_path` 的值区间、替换那一段，其余字节
/// 原样保留（不重新编码整份字典，libtorrent 的其它字段一个字节都不动）。
///
/// 挪动下载根的入口只有一套改写办法（[rebaseFastResumeDirectory]）：app 的数据根迁移 /
/// 沙箱重定位 / 散书合并，服务端的布局步骤 `d2/layout_server` 与整机备份还原到另一个
/// `data_dir`，都调它。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_engine/foundation/engine_log.dart';

/// resume 目录名（`<documents>/anime_downloads/<这个>`），app 侧派生内置引擎
/// resume 目录与数据根迁移改写 resume 时共用。
const String kEmbeddedTorrentFastResumeDirName = 'resume';

/// native `ht_save_resume_data` / `ht_load_resume_dir` 认的文件扩展名。
const String kEmbeddedTorrentFastResumeExtension = '.resume';

const int _d = 0x64; // 'd'
const int _e = 0x65; // 'e'
const int _i = 0x69; // 'i'
const int _l = 0x6c; // 'l'
const int _colon = 0x3a; // ':'
const int _zero = 0x30;
const int _nine = 0x39;

/// 读出 fast-resume 字节里顶层 `save_path`；不是合法 resume 字典或没有该键
/// 返回 null。
String? readFastResumeSavePath(Uint8List bytes) {
  final _SavePathSpan? span = _findSavePath(bytes);
  if (span == null) return null;
  return span.value;
}

/// 按 [rebase] 改写 fast-resume 字节里顶层 `save_path`。
///
/// 返回改写后的新字节；以下情况返回 null（调用方不写盘）：
/// - 不是合法的 bencode 字典 / 没有 `save_path` / 值不是 UTF-8 字符串；
/// - [rebase] 返回原值（作用域外路径，如用户自选的外部下载根）。
Uint8List? rebaseFastResumeSavePath(
  Uint8List bytes,
  String Function(String savePath) rebase,
) {
  final _SavePathSpan? span = _findSavePath(bytes);
  if (span == null) return null;
  final String rebased = rebase(span.value);
  if (rebased == span.value) return null;
  final List<int> encoded = utf8.encode(rebased);
  final BytesBuilder out = BytesBuilder(copy: false)
    ..add(Uint8List.sublistView(bytes, 0, span.start))
    ..add(ascii.encode('${encoded.length}:'))
    ..add(encoded)
    ..add(Uint8List.sublistView(bytes, span.end));
  return out.toBytes();
}

/// 把 [resumeDirectory] 下每个内置引擎 resume 文件（扩展名
/// [kEmbeddedTorrentFastResumeExtension]）里的 `save_path` 按 [rebase] 改写。
///
/// [rebase] 对作用域外的路径（用户自选的外部下载根、已改写过的新路径）必须返回原值：
/// 那样的文件原样跳过，所以对同一目录重复调用是空操作（可重入）。不是合法 resume 的文件
/// （libtorrent 本来也加载不了）原样跳过；目录不存在 = 什么都不改。
///
/// 先在内存里算好全部新字节，再逐个「写临时文件 → 同目录原子替换」；中途写失败就把已替换的
/// 文件写回原字节再抛出——要么全改、要么全不改。返回值可在后续步骤失败时
/// [FastResumeRebase.revert]。
///
/// 调用方必须保证引擎没有开着这个目录（否则引擎之后的落盘会把旧路径写回来）。
Future<FastResumeRebase> rebaseFastResumeDirectory(
  String resumeDirectory,
  String Function(String savePath) rebase, {
  Future<void> Function(File file, Uint8List originalBytes)? beforeWrite,
}) async {
  final Directory dir = Directory(resumeDirectory);
  if (!dir.existsSync()) return const FastResumeRebase._(<_FastResumeFile>[]);
  final List<_FastResumeFile> pending = <_FastResumeFile>[];
  for (final FileSystemEntity entity in dir.listSync(followLinks: false)) {
    if (entity is! File ||
        !entity.path.endsWith(kEmbeddedTorrentFastResumeExtension)) {
      continue;
    }
    final Uint8List original = entity.readAsBytesSync();
    final Uint8List? rebased = rebaseFastResumeSavePath(original, rebase);
    if (rebased == null) continue;
    pending.add(_FastResumeFile(entity, original, rebased));
  }
  final List<_FastResumeFile> written = <_FastResumeFile>[];
  try {
    for (final _FastResumeFile file in pending) {
      if (beforeWrite != null) {
        await beforeWrite(file.file, file.original);
      }
      _replaceFileBytes(file.file, file.rebased);
      written.add(file);
    }
  } catch (_) {
    await FastResumeRebase._(written).revert();
    rethrow;
  }
  return FastResumeRebase._(written);
}

/// 一次 [rebaseFastResumeDirectory] 落盘的文件清单（BUG-3541），供后续步骤失败时写回原字节。
final class FastResumeRebase {
  const FastResumeRebase._(this._files);

  final List<_FastResumeFile> _files;

  /// 本次真正改写了的 resume 文件数。
  int get rewrittenCount => _files.length;

  /// 把改写过的文件写回原字节（尽力而为：单个文件写不回不影响其它，记日志）。
  Future<void> revert() async {
    for (final _FastResumeFile file in _files) {
      try {
        _replaceFileBytes(file.file, file.original);
      } on FileSystemException catch (e, st) {
        engineLog.log(
          'rebaseFastResumeDirectory.revert ${file.file.path}',
          e,
          st,
        );
      }
    }
  }
}

final class _FastResumeFile {
  const _FastResumeFile(this.file, this.original, this.rebased);

  final File file;
  final Uint8List original;
  final Uint8List rebased;
}

/// 写临时文件再原子替换（同目录 rename），不留半截 resume。
void _replaceFileBytes(File file, Uint8List bytes) {
  final File temp = File('${file.path}.rebase-tmp');
  try {
    temp.writeAsBytesSync(bytes, flush: true);
    temp.renameSync(file.path);
  } catch (_) {
    if (temp.existsSync()) temp.deleteSync();
    rethrow;
  }
}

class _SavePathSpan {
  const _SavePathSpan(this.start, this.end, this.value);

  /// 值（含 `<len>:` 前缀）在原字节里的 [start, end) 区间。
  final int start;
  final int end;
  final String value;
}

_SavePathSpan? _findSavePath(Uint8List bytes) {
  try {
    if (bytes.isEmpty || bytes[0] != _d) return null;
    // 整份字典必须完整合法（顶层 `e` 恰好是最后一个字节）才改：截断 / 尾部带
    // 垃圾的文件 libtorrent 本来就加载不了，改写它只会把坏数据「修」成别的样子。
    if (_skipValue(bytes, 0) != bytes.length) return null;
    int pos = 1;
    while (bytes[pos] != _e) {
      final ({int start, int end, int next}) key = _readString(bytes, pos);
      final int valueStart = key.next;
      final int valueEnd = _skipValue(bytes, valueStart);
      if (_isSavePathKey(bytes, key.start, key.end)) {
        if (!_isDigit(bytes[valueStart])) return null;
        final ({int start, int end, int next}) value = _readString(
          bytes,
          valueStart,
        );
        final String decoded = utf8.decode(
          Uint8List.sublistView(bytes, value.start, value.end),
        );
        return _SavePathSpan(valueStart, valueEnd, decoded);
      }
      pos = valueEnd;
    }
    return null;
  } on FormatException {
    return null;
  } on RangeError {
    return null;
  }
}

const List<int> _savePathKey = <int>[
  0x73, 0x61, 0x76, 0x65, 0x5f, 0x70, 0x61, 0x74, 0x68, // save_path
];

bool _isSavePathKey(Uint8List bytes, int start, int end) {
  if (end - start != _savePathKey.length) return false;
  for (int k = 0; k < _savePathKey.length; k++) {
    if (bytes[start + k] != _savePathKey[k]) return false;
  }
  return true;
}

bool _isDigit(int byte) => byte >= _zero && byte <= _nine;

/// 读 `<len>:<bytes>`，返回内容区间与下一个位置。
({int start, int end, int next}) _readString(Uint8List bytes, int pos) {
  int length = 0;
  int cursor = pos;
  if (cursor >= bytes.length || !_isDigit(bytes[cursor])) {
    throw const FormatException('bencode string expected');
  }
  while (cursor < bytes.length && bytes[cursor] != _colon) {
    if (!_isDigit(bytes[cursor])) {
      throw const FormatException('bad bencode string length');
    }
    length = length * 10 + (bytes[cursor] - _zero);
    if (length > bytes.length) {
      throw const FormatException('bencode string overflows buffer');
    }
    cursor++;
  }
  if (cursor >= bytes.length) {
    throw const FormatException('unterminated bencode string length');
  }
  final int start = cursor + 1;
  final int end = start + length;
  if (end > bytes.length) {
    throw const FormatException('bencode string overflows buffer');
  }
  return (start: start, end: end, next: end);
}

/// 跳过 [pos] 处的一个值，返回它之后的位置。
int _skipValue(Uint8List bytes, int pos) {
  if (pos >= bytes.length) {
    throw const FormatException('bencode value expected');
  }
  final int tag = bytes[pos];
  if (_isDigit(tag)) return _readString(bytes, pos).next;
  if (tag == _i) {
    int cursor = pos + 1;
    while (cursor < bytes.length && bytes[cursor] != _e) {
      cursor++;
    }
    if (cursor >= bytes.length) {
      throw const FormatException('unterminated bencode integer');
    }
    return cursor + 1;
  }
  if (tag == _l) {
    int cursor = pos + 1;
    while (true) {
      if (cursor >= bytes.length) {
        throw const FormatException('unterminated bencode list');
      }
      if (bytes[cursor] == _e) return cursor + 1;
      cursor = _skipValue(bytes, cursor);
    }
  }
  if (tag == _d) {
    int cursor = pos + 1;
    while (true) {
      if (cursor >= bytes.length) {
        throw const FormatException('unterminated bencode dict');
      }
      if (bytes[cursor] == _e) return cursor + 1;
      cursor = _readString(bytes, cursor).next;
      cursor = _skipValue(bytes, cursor);
    }
  }
  throw const FormatException('unknown bencode tag');
}
