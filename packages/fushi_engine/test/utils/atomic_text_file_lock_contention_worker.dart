// atomic_text_file_lock_contention_windows_test.dart 起的子进程入口（不是测试
// 文件）。父进程把子进程的 TMP / TEMP 指到一个私有目录，所以这里的
// `Directory.systemTemp`——专属临时根（替换锁文件所在的目录）建在它下面——只属于这一次测试，
// 不碰整机共用的那一份。
//
// 用法：`dart <本文件> <角色> <期望的系统临时目录> <目标文件> <停止标记文件> [写入次数]`
//
// - `write`：对目标原子写「写入次数」次。
// - `read`：循环读目标直到停止标记出现。
// - `delete`：循环删替换锁文件直到停止标记出现（扮演临时目录清理工具）。
//
// 最后一行 stdout 是 `done <次数>`；出错时把异常写到 stderr 并以 1 退出。
import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/foundation/engine_paths.dart' show appScratchPath;
import 'package:fushi_engine/foundation/storage_area.dart'
    show EngineStorageArea;
import 'package:fushi_engine/utils/misc/atomic_text_file.dart';
import 'package:path/path.dart' as p;

const int _kPayloadLength = 2000;

Future<void> main(List<String> args) async {
  final String role = args[0];
  final String expectedTemp = args[1];
  final File target = File(args[2]);
  final File stop = File(args[3]);
  if (!p.equals(Directory.systemTemp.path, expectedTemp)) {
    stderr.writeln(
      'systemTemp is ${Directory.systemTemp.path}, expected $expectedTemp',
    );
    exit(2);
  }
  try {
    final int done = switch (role) {
      'write' => await _write(target, int.parse(args[4])),
      'read' => await _read(target, stop),
      'delete' => _delete(stop),
      _ => throw ArgumentError.value(role, 'role'),
    };
    stdout.writeln('done $done');
  } on Object catch (error, stack) {
    stderr.writeln('$role failed: $error\n$stack');
    exit(1);
  }
}

Future<int> _write(File target, int count) async {
  for (int i = 0; i < count; i++) {
    await writeTextFileAtomically(
      target,
      jsonEncode(List<int>.filled(_kPayloadLength, i)),
    );
  }
  return count;
}

Future<int> _read(File target, File stop) async {
  int reads = 0;
  while (!stop.existsSync()) {
    final Object? decoded = jsonDecode(
      await readAtomicallyWrittenTextFile(target),
    );
    if ((decoded! as List<Object?>).length != _kPayloadLength) {
      throw StateError('torn read');
    }
    reads += 1;
  }
  return reads;
}

/// 返回真正删掉的次数。删不掉（有人正开着、或已经不在）是清理工具的日常，不算错。
int _delete(File stop) {
  final File lock = File(
    appScratchPath(EngineStorageArea.atomicWriteReplaceLock),
  );
  int deleted = 0;
  while (!stop.existsSync()) {
    try {
      lock.deleteSync();
      deleted += 1;
    } on FileSystemException {
      // 见上。
    }
  }
  return deleted;
}
