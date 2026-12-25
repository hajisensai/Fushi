/// `fushi_server.yaml` 怎么落盘。
///
/// 它装着 admin_token、密码与 AI key，但不像 [replaceOwnerOnlyFile] 的其他用户那样完全归程序所有：
/// 可能是符号链接、单独挂进容器的一个文件，属主 / 组 / ACL 也可能是用户为「服务用另一个账户跑」
/// 特意安排的。所以能原子替换就替换，换不了就地写，不把原来存得进去的配置变成存不进去。
library;

import 'dart:convert';
import 'dart:io';

import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_cli/owner_only_file.dart';
import 'package:fushi_core/entity_write_gate.dart';
import 'package:fushi_core/fushi_core.dart' show replaceWindowsFile;

/// 同一个文件的写入排队：临时文件同名，交错写会互删对方的。
final EntityWriteGate<String> _writes = EntityWriteGate<String>();

/// `ls -dn` 里与「替换后还能不能被原来的人读到」有关的几项。
typedef PosixFileOwnership = ({String mode, int links, int uid, int gid});

/// 解析 `ls -dn` 的一行；认不出返回 null。
PosixFileOwnership? parsePosixOwnership(String line) {
  final List<String> f = line.trimLeft().split(RegExp(r'\s+'));
  if (f.length < 4 || f[0].length < 10) return null;
  final int? links = int.tryParse(f[1]);
  final int? uid = int.tryParse(f[2]);
  final int? gid = int.tryParse(f[3]);
  if (links == null || uid == null || gid == null) return null;
  return (mode: f[0], links: links, uid: uid, gid: gid);
}

/// 要不要把已有的配置收成 0600：其他用户有权限，且看不出是特意安排的。
///
/// [serviceUid] 是数据目录的属主，也就是跑服务的账户。它不是文件属主时可能正靠「其他用户可读」
/// 或 ACL 读配置，收紧会让服务起不来，所以不动。`0640` 这类没给其他用户权限的也不动。
bool shouldRestrictServerConfig(
  PosixFileOwnership file, {
  required int? serviceUid,
}) =>
    file.mode.substring(7, 10) != '---' &&
    !file.mode.endsWith('+') &&
    file.uid == serviceUid;

/// 把 [path] 收成 0600，做不到（文件系统不支持权限位、不是属主）返回 false。Windows 靠 ACL，不动。
Future<bool> tryRestrictToOwner(String path) async =>
    Platform.isWindows || await _run('chmod', <String>['600', path]) != null;

/// 把配置 [contents] 写进 [file]；[dataDir] 用来认跑服务的账户。
///
/// 同目录写好临时文件再替换，中途失败原文件不动；属主、组、ACL 照旧，该收紧的收成 0600。替换不了
/// （目录不可写、单文件挂载、硬链接、保不住属主）时就地写。原本就不可写的文件仍然报错。
Future<void> writeServerConfigFile(
  File file,
  String contents, {
  required String dataDir,
}) async {
  // 先排队再看盘上的状态，否则后来的保存可能先写。
  await _writes.run(file.absolute.path, () async {
    await file.parent.create(recursive: true);
    final bool existed = await file.exists();
    // 链接指向的文件才是配置：换掉链接本身，用户那份就再也不更新了。
    final File target = existed
        ? File(await file.resolveSymbolicLinks())
        : file.absolute;
    if (existed) {
      // 只读的配置不能因为目录可写就被换掉。
      await (await target.open(mode: FileMode.writeOnlyAppend)).close();
    } else if (await FileSystemEntity.isLink(target.path)) {
      // 指向还不存在的文件的链接：让系统顺着它建。
      return _overwrite(target, contents, restrict: true);
    }
    final PosixFileOwnership? before = existed
        ? await _ownership(target.path)
        : null;
    final PosixFileOwnership? service =
        await _ownership(dataDir) ?? await _ownership(target.parent.path);
    final bool restrict =
        !existed ||
        (before != null &&
            shouldRestrictServerConfig(before, serviceUid: service?.uid));

    // 只有写内容那一步的失败（多半是盘满）要原样报出去；前后两步失败说明这里没法替换。
    bool writing = false;
    try {
      await replaceOwnerOnlyFile(
        target,
        contents,
        temporarySuffix: '.tmp-$pid',
        restrict: (File tmp) async {
          if (existed) await _copyOwnership(target, before, tmp);
          if (restrict && !await tryRestrictToOwner(tmp.path)) {
            throw FileSystemException('chmod 600', tmp.path);
          }
          writing = true;
        },
        install: (File tmp) async {
          writing = false;
          if (!existed && service != null) await _giveTo(service, tmp);
          if (Platform.isWindows && existed) {
            if (!replaceWindowsFile(target.path, tmp.path)) {
              throw FileSystemException('ReplaceFile', target.path);
            }
          } else {
            await tmp.rename(target.path);
          }
        },
      );
    } on FileSystemException {
      if (writing) rethrow;
      await _overwrite(target, contents, restrict: restrict);
    }
  });
}

/// 让 [tmp] 的属主、组、权限位与 ACL 同 [target]；保不住就抛（换上去会让原来能读的账户读不到）。
Future<void> _copyOwnership(
  File target,
  PosixFileOwnership? before,
  File tmp,
) async {
  if (Platform.isWindows) return;
  // 有硬链接：替换只会换掉其中一个名字。
  if (before != null && before.links == 1) {
    // 连旧内容一起拷是 cp 的副作用，权限与原文件相同，随后被新内容覆盖。
    if (await _run('cp', <String>['-p', target.path, tmp.path]) != null) {
      final PosixFileOwnership? copied = await _ownership(tmp.path);
      if (copied != null &&
          copied.uid == before.uid &&
          copied.gid == before.gid &&
          copied.mode == before.mode) {
        return;
      }
    }
  }
  throw FileSystemException(
    tr('保不住原有属主与权限', 'Cannot keep the owner and permissions'),
    target.path,
  );
}

/// root 新建的配置交给跑服务的账户：0600 归 root 的话，`sudo … init` 之后服务读不了它。
/// 不是 root 时 chown 会失败，文件留在当前账户名下。
Future<void> _giveTo(PosixFileOwnership owner, File tmp) async {
  final PosixFileOwnership? now = await _ownership(tmp.path);
  if (now == null || now.uid == owner.uid) return;
  await _run('chown', <String>['-h', '${owner.uid}:${owner.gid}', tmp.path]);
}

/// 就地写：不先清空，写到一半失败就把旧内容写回去。
Future<void> _overwrite(
  File target,
  String contents, {
  required bool restrict,
}) async {
  final bool existed = await target.exists();
  if (!existed) await target.create();
  if (restrict) await tryRestrictToOwner(target.path);
  List<int>? old;
  try {
    if (existed) old = await target.readAsBytes();
  } on FileSystemException {
    // 只写不可读的文件：没有旧内容可还。
  }
  try {
    await _writeBytes(target, utf8.encode(contents));
  } on FileSystemException {
    try {
      if (!existed) {
        await target.delete();
      } else if (old != null) {
        await _writeBytes(target, old);
      }
    } on FileSystemException {
      // 抛出最初的错误。
    }
    rethrow;
  }
}

Future<void> _writeBytes(File target, List<int> bytes) async {
  final RandomAccessFile f = await target.open(mode: FileMode.writeOnlyAppend);
  try {
    await f.setPosition(0);
    await f.writeFrom(bytes);
    await f.truncate(bytes.length);
    await f.flush();
  } finally {
    await f.close();
  }
}

/// [path] 的属主与权限；不存在、或在 Windows 上返回 null。
Future<PosixFileOwnership?> _ownership(String path) async {
  if (Platform.isWindows) return null;
  // `-L`：数据目录可以是链接，要的是它指向的那个。
  final String? out = await _run('ls', <String>['-dnL', path]);
  return out == null ? null : parsePosixOwnership(out);
}

/// 跑一条系统命令，成功返回标准输出，失败（含系统里没有它）返回 null。
Future<String?> _run(String executable, List<String> arguments) async {
  try {
    final ProcessResult r = await Process.run(executable, arguments);
    return r.exitCode == 0 ? '${r.stdout}' : null;
  } on ProcessException {
    return null;
  }
}
