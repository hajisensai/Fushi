/// 字幕工作台的桌面保存边界。选择已有文件只表示选中了路径，仍须确认并
/// 备份原始字节。备份保留在同目录，以 .bak 收尾，避免被识别为外挂字幕。
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:fushi_engine/utils/misc/atomic_text_file.dart';
import 'package:path/path.dart' as p;

typedef ConfirmSubtitleReplace =
    Future<bool> Function(String path, String backup);

/// 用户取消返回 false。未提供确认界面时禁止覆盖。
Future<bool> writeSubtitleExport({
  required File target,
  required String srt,
  ConfirmSubtitleReplace? confirm,
}) async {
  final String path = target.path;
  if (p.extension(path).toLowerCase() != '.srt' || srt.trim().isEmpty) {
    throw const FormatException('Expected a non-empty SRT export');
  }
  final FileSystemEntityType type = await FileSystemEntity.type(
    path,
    followLinks: false,
  );
  if (type == FileSystemEntityType.notFound) {
    // 保存框打开期间另一份导出可能抢先创建同名文件，不能静默替换它。
    await target.create(exclusive: true);
  } else {
    if (type != FileSystemEntityType.file) {
      throw FileSystemException('Expected a regular subtitle file', path);
    }
    if (confirm == null) return false;
    final File backup = File(
      '$path.${DateTime.now().microsecondsSinceEpoch}.bak',
    );
    final Uint8List original = await target.readAsBytes();
    if (!await confirm(path, backup.path)) return false;
    // 对话框停留或备份期间外部编辑器可能改了原文件，拒绝覆盖未确认的版本。
    Future<void> checkOriginal() async {
      if (await FileSystemEntity.type(path, followLinks: false) !=
              FileSystemEntityType.file ||
          !listEquals(original, await target.readAsBytes())) {
        throw FileSystemException('Subtitle changed before saving', path);
      }
    }

    await checkOriginal();
    await backup.create(exclusive: true);
    await backup.writeAsBytes(original, flush: true);
    await checkOriginal();
  }
  await writeTextFileAtomically(target, srt);
  return true;
}
