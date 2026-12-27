/// 只给属主读的凭据文件怎么落盘：命令行控制通道的 token 与服务端的各份凭据共用这一份。
library;

import 'dart:io';

import 'package:fushi_cli/cli_output.dart';

/// 原子写一份只给属主读的凭据文件：同目录临时文件先建成空的、收紧到 0600，再写内容、改名覆盖
/// （先写再收紧的话，中间那一刻其他用户读得到）。任何一步失败都不留临时文件，收紧失败就不落盘。
/// Windows 没有 chmod，靠用户目录 ACL。
///
/// 临时文件名是 [target] + [temporarySuffix]：会并发写同一个 [target] 的调用方要自己排队，
/// 或给出互不相同的后缀。
///
/// [restrict] 在写内容之前收紧空的临时文件（默认 0600）；[install] 把写好的临时文件换到 [target]
/// （默认改名覆盖）。要保住目标原有属主等属性的调用方换掉这两步，其余顺序与清理不变。
Future<File> replaceOwnerOnlyFile(
  File target,
  String contents, {
  String temporarySuffix = '.tmp',
  Future<void> Function(File tmp) restrict = _restrictToOwner,
  Future<void> Function(File tmp)? install,
}) async {
  await target.parent.create(recursive: true);
  final File tmp = File('${target.path}$temporarySuffix');
  try {
    // 上次写到一半留下的可能是宽权限的、或是条链接：重新建，不接着写。
    if (await FileSystemEntity.type(tmp.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      await tmp.delete();
    }
    await tmp.create(exclusive: true);
    await restrict(tmp);
    await tmp.writeAsString(contents, flush: true);
    if (install == null) return await tmp.rename(target.path);
    await install(tmp);
    return target;
  } catch (_) {
    try {
      await tmp.delete();
    } on FileSystemException {
      // 还没建出来，或已经改名到位。
    }
    rethrow;
  }
}

Future<void> _restrictToOwner(File file) async {
  if (Platform.isWindows) return;
  final ProcessResult r = await Process.run('chmod', <String>[
    '600',
    file.path,
  ]);
  if (r.exitCode != 0) {
    throw FileSystemException(
      tr('chmod 600 失败: ${r.stderr}', 'chmod 600 failed: ${r.stderr}'),
      file.path,
    );
  }
}
