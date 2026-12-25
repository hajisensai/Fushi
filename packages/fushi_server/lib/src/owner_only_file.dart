import 'dart:io';

import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_core/entity_write_gate.dart';

/// 同一个文件的写入排队：临时文件同名，交错写会互删对方的。
final EntityWriteGate<String> _writes = EntityWriteGate<String>();

/// 原子写一份只给属主读的凭据文件：同目录临时文件先建成空的、收紧到 0600，再写内容、改名覆盖
/// （先写再收紧的话，中间那一刻其他用户读得到）。任何一步失败都不留临时文件，收紧失败就不落盘。
/// Windows 没有 chmod，靠用户目录 ACL。
Future<void> writeOwnerOnlyFile(File target, String contents) =>
    _writes.run(target.absolute.path, () async {
      await target.parent.create(recursive: true);
      final File tmp = File('${target.path}.tmp');
      try {
        // 上次写到一半留下的可能是宽权限的、或是条链接：重新建，不接着写。
        if (await FileSystemEntity.type(tmp.path, followLinks: false) !=
            FileSystemEntityType.notFound) {
          await tmp.delete();
        }
        await tmp.create(exclusive: true);
        if (!Platform.isWindows) {
          final ProcessResult r = await Process.run('chmod', <String>[
            '600',
            tmp.path,
          ]);
          if (r.exitCode != 0) {
            throw FileSystemException(
              tr('chmod 600 失败: ${r.stderr}', 'chmod 600 failed: ${r.stderr}'),
              tmp.path,
            );
          }
        }
        await tmp.writeAsString(contents, flush: true);
        await tmp.rename(target.path);
      } catch (_) {
        try {
          await tmp.delete();
        } on FileSystemException {
          // 还没建出来，或已经改名到位。
        }
        rethrow;
      }
    });
