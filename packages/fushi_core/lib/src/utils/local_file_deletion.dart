/// 删除**用户自己的本机原始文件**（不是 app 复制进自己目录的副本）的共用原语。
///
/// 有声书原始音频与视频原件走同一条实现：删的范围必须逐条可解释，失败必须逐条
/// 回传。删除失败在这里是**常态**而不是异常——Windows 上正在播放的文件句柄被占用
/// 就会 errno 32，用户必须被告知「这 N 个没删掉」，而不是看到「删除成功」再回去
/// 发现盘上一个文件没少。所以本原语不吞异常、也不只打 debugPrint。
library;

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

/// 一个文件没删掉的原因。
class LocalFileDeleteFailure {
  const LocalFileDeleteFailure(this.path, this.error);

  final String path;
  final Object error;

  @override
  String toString() => '$path: $error';
}

/// 一次本机原件删除的逐条结果。
class LocalFileDeleteReport {
  const LocalFileDeleteReport({
    this.removed = const <String>[],
    this.failures = const <LocalFileDeleteFailure>[],
  });

  /// 真的从磁盘消失的路径（原样，未归一化）。
  final List<String> removed;

  /// 尝试删除但失败的路径 + 错误。**不含**本来就不存在的路径（那不是失败）。
  final List<LocalFileDeleteFailure> failures;

  bool get isEmpty => removed.isEmpty && failures.isEmpty;

  Set<String> get removedSet => removed.toSet();

  /// 合并两次删除的结果（一条记录可能同时挂有声书与配对字幕书两份原件）。
  LocalFileDeleteReport merge(LocalFileDeleteReport other) =>
      LocalFileDeleteReport(
        removed: <String>[...removed, ...other.removed],
        failures: <LocalFileDeleteFailure>[...failures, ...other.failures],
      );

  @override
  String toString() =>
      'LocalFileDeleteReport(removed: ${removed.length}, '
      'failed: ${failures.length})';
}

/// 删除 [paths] 中真实存在的**文件**（含符号链接），返回逐条结果。
///
/// - 目录一律跳过：原件删除只删文件，绝不递归删目录（`audioRoot` 可能就是用户的
///   音乐文件夹，`videoPath` 也不该是目录）；
/// - 不存在的路径既不算删掉也不算失败，直接跳过；
/// - 单条失败不中断后续，也绝不上抛。
///
/// [onPathDone] 每处理完一条路径（删掉 / 跳过 / 失败都算）回调一次，入参是已处理
/// 条数，给大批量删除的进度条用（35YfcYO-zR）。
///
/// [clearReadOnly]：删之前去掉文件的 Windows 只读属性（从光盘拷出来的文件常带着它，
/// `DeleteFileW` 对只读文件一律拒绝访问、errno 5）；没删成的把属性放回去。默认不去——
/// 只读可能是用户有意设的，只有调用方确知这批文件的只读来自光盘时才传 true。
Future<LocalFileDeleteReport> deleteLocalFiles(
  Iterable<String> paths, {
  void Function(int done)? onPathDone,
  bool clearReadOnly = false,
}) async {
  final List<String> removed = <String>[];
  final List<LocalFileDeleteFailure> failures = <LocalFileDeleteFailure>[];
  int done = 0;
  for (final String path in paths) {
    try {
      final FileSystemEntityType type = await FileSystemEntity.type(
        path,
        followLinks: false,
      );
      if (type == FileSystemEntityType.file) {
        if (clearReadOnly) {
          await _deleteClearingReadOnly(File(path));
        } else {
          await File(path).delete();
        }
      } else if (type == FileSystemEntityType.link) {
        await Link(path).delete();
      } else {
        continue;
      }
      removed.add(path);
    } on Object catch (error) {
      failures.add(LocalFileDeleteFailure(path, error));
    } finally {
      onPathDone?.call(++done);
    }
  }
  return LocalFileDeleteReport(removed: removed, failures: failures);
}

/// 去掉只读属性再删；没删成的把属性放回去，不留下「没删掉、属性却变了」的文件。
Future<void> _deleteClearingReadOnly(File file) async {
  final void Function()? restore = clearWindowsReadOnly(file.path);
  try {
    await file.delete();
  } on FileSystemException {
    restore?.call();
    rethrow;
  }
}

/// 去掉 [path] 的 Windows 只读属性，返回「放回去」；不是 Windows、不是只读或取不到属性时
/// 什么也不动、返回 null。
void Function()? clearWindowsReadOnly(String path) {
  final int? attributes = Platform.isWindows ? _windowsAttributes(path) : null;
  if (attributes == null || (attributes & _kFileAttributeReadOnly) == 0) {
    return null;
  }
  final int cleared = attributes & ~_kFileAttributeReadOnly;
  _setWindowsAttributes(path, cleared == 0 ? _kFileAttributeNormal : cleared);
  return () => _setWindowsAttributes(path, attributes);
}

const int _kFileAttributeReadOnly = 0x1;
const int _kFileAttributeNormal = 0x80;
const int _kInvalidFileAttributes = 0xFFFFFFFF;

final DynamicLibrary _kernel32 = DynamicLibrary.open('kernel32.dll');

final int Function(Pointer<Utf16>) _getFileAttributes = _kernel32
    .lookupFunction<
      Uint32 Function(Pointer<Utf16>),
      int Function(Pointer<Utf16>)
    >('GetFileAttributesW');

final int Function(Pointer<Utf16>, int) _setFileAttributes = _kernel32
    .lookupFunction<
      Int32 Function(Pointer<Utf16>, Uint32),
      int Function(Pointer<Utf16>, int)
    >('SetFileAttributesW');

/// 文件属性；取不到返回 null（随后的删除自己会给出真实的失败原因）。
int? _windowsAttributes(String path) {
  final Pointer<Utf16> native = windowsLiteralPath(path).toNativeUtf16();
  try {
    final int attributes = _getFileAttributes(native);
    return attributes == _kInvalidFileAttributes ? null : attributes;
  } finally {
    malloc.free(native);
  }
}

void _setWindowsAttributes(String path, int attributes) {
  final Pointer<Utf16> native = windowsLiteralPath(path).toNativeUtf16();
  try {
    _setFileAttributes(native, attributes);
  } finally {
    malloc.free(native);
  }
}

/// 带扩展长度前缀的绝对路径：原盘常埋在很深的发布目录里，不带前缀的 Win32 调用到
/// 260 字符为止，`dart:io` 自己的删除则没有这个限制。
String windowsLiteralPath(String path) {
  if (path.startsWith(r'\\?\')) return path;
  final String absolute = p.windows.normalize(File(path).absolute.path);
  return absolute.startsWith(r'\\')
      ? '\\\\?\\UNC\\${absolute.substring(2)}'
      : '\\\\?\\$absolute';
}
