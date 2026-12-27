/// 数据目录排他锁：同一个 `<data>` 同一时刻只允许一个 fushi_server 进程打开数据库。
///
/// `serve` 与所有离线命令（`withServerRuntime` 的用户）都在打开数据库**之前**拿
/// 排他锁，拿不到就以 75 拒绝。POSIX 先 flock 数据目录（删除锁文件仍互斥），
/// 再拿旧服务端也认识的 fcntl 字节锁。Windows 只用原 LockFileEx，不能对数据根
/// 持有 DELETE 目录句柄，否则会与当前目录、文件移入等操作冲突（BUG-6007）。
/// 进程退出后内核自动释放，不按文件是否存在判断占用。
///
/// 为什么离线命令一律拒绝、连 `status` / `pair ls` 这类看着只读的也不放行：
/// SQLite WAL 本身允许跨进程「一写多读」，但 `withServerRuntime` 打开运行时这一步
/// 就不是只读的——Drift 打开即跑 schema 迁移、`ServerPrefs.open` /
/// `ServerIdentity.loadOrCreate` 会补写偏好行、缺 admin_token 时还会改写配置文件；
/// 迁移与 serve 的写事务并发是真实的损坏 / `SQLITE_BUSY` 风险。只读查询请走
/// `fushi_server ctl …`（经运行中 serve 的 admin API，读的是同一个连接）。
///
/// 锁住的是文件里远离内容的一个字节（[_kLockRegionStart]），持有者信息（pid / 模式 /
/// WebUI 地址）以一行 JSON 写在文件开头：Windows 的 LockFileEx 是强制锁，被锁的区间
/// 别的进程读不了，错开之后拿不到锁的一方仍能读出「谁占着」做提示。
library;

import 'dart:convert';
import 'dart:io';

import 'package:fushi_core/fushi_core.dart'
    show ProcessDirectoryLock, tryLockPosixDirectory;
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_server/src/server_paths.dart';

export 'package:fushi_server/src/server_paths.dart' show kServerLockFileName;

const int _kLockRegionStart = 1 << 20;

/// 锁文件里记录的持有者（读不出来的字段为 null）。
class ServerLockHolder {
  const ServerLockHolder({this.pid, this.mode, this.command, this.admin});

  final int? pid;

  /// `serve` 或 `offline`。
  final String? mode;

  /// 离线命令的命令行摘要（`audiobook align` …）。
  final String? command;

  /// serve 的 WebUI / admin API 地址。
  final String? admin;

  bool get isServe => mode == 'serve';

  static ServerLockHolder? parse(String content) {
    final String line = content.trim().split('\n').first.trim();
    if (line.isEmpty) return null;
    try {
      final Object? decoded = jsonDecode(line);
      if (decoded is! Map<String, Object?>) return null;
      return ServerLockHolder(
        pid: decoded['pid'] is int ? decoded['pid']! as int : null,
        mode: decoded['mode'] is String ? decoded['mode']! as String : null,
        command: decoded['command'] is String
            ? decoded['command']! as String
            : null,
        admin: decoded['admin'] is String ? decoded['admin']! as String : null,
      );
    } on FormatException {
      return null;
    }
  }
}

/// 数据目录被别的进程占着。
class ServerDataLockedException implements Exception {
  const ServerDataLockedException({
    required this.dataDir,
    required this.lockPath,
    this.holder,
  });

  final String dataDir;
  final String lockPath;
  final ServerLockHolder? holder;

  /// 给用户的一句话提示。
  String describe() {
    final ServerLockHolder? h = holder;
    final String pid = h?.pid == null ? '' : 'pid ${h!.pid}';
    if (h != null && h.isServe) {
      final String detail = <String>[
        pid,
        if (h.admin != null) 'WebUI ${h.admin}',
      ].where((String s) => s.isNotEmpty).join(tr('，', ', '));
      return tr(
        'serve 正在运行（${detail.isEmpty ? '数据目录 $dataDir' : detail}），'
            '请改用 `fushi_server ctl …` 或先停止 serve',
        'serve is running (${detail.isEmpty ? 'data directory $dataDir' : detail}), '
            'use `fushi_server ctl …` instead or stop serve first',
      );
    }
    if (h != null && h.mode == 'offline') {
      final String detail = <String>[
        pid,
        ?h.command,
      ].where((String s) => s.isNotEmpty).join(tr('：', ': '));
      return tr(
        '另一条 fushi_server 离线命令正在使用数据目录 $dataDir'
            '${detail.isEmpty ? '' : '（$detail）'}，等它结束后再试',
        'Another fushi_server offline command is using the data directory $dataDir'
            '${detail.isEmpty ? '' : ' ($detail)'}; try again when it finishes',
      );
    }
    return tr(
      '数据目录 $dataDir 正被另一个 fushi_server 进程占用（锁文件 $lockPath），'
          '若是 serve 请改用 `fushi_server ctl …` 或先停止 serve',
      'The data directory $dataDir is in use by another fushi_server process (lock file $lockPath); '
          'if it is serve, use `fushi_server ctl …` instead or stop serve first',
    );
  }

  @override
  String toString() => describe();
}

/// 数据目录锁不了，但不是被占着：文件系统不支持锁（部分网络盘 / FUSE）、没权限打开……
/// 与 [ServerDataLockedException] 分开，不让用户去找一个不存在的占用进程。
class ServerDataLockUnavailableException implements Exception {
  const ServerDataLockUnavailableException({
    required this.dataDir,
    required this.cause,
  });

  final String dataDir;
  final FileSystemException cause;

  /// 给用户的一句话提示。
  String describe() {
    final String? path = cause.path;
    final String reason =
        '${path == null || path.isEmpty ? '' : '$path: '}'
        '${cause.osError ?? cause.message}';
    return tr(
      '锁不了数据目录 $dataDir（$reason）：所在的文件系统可能不支持文件锁，或本用户没有权限；'
          '没有锁就防不住两个进程同开一份库，请把 data_dir 放到支持锁的本地磁盘上，或修好权限',
      'Cannot lock the data directory $dataDir ($reason): its file system may not support file locks, '
          'or this user lacks permission; without the lock two processes could open the same library. '
          'Put data_dir on a local disk that supports locks, or fix the permissions',
    );
  }

  @override
  String toString() => describe();
}

/// 文件区间锁失败是不是因为别人持着：POSIX `fcntl(F_SETLK)` 是 `EACCES` 或 `EAGAIN`，Windows
/// `LockFileEx` 是 `ERROR_LOCK_VIOLATION`。
bool _heldByAnother(OSError? error) => switch (error?.errorCode) {
  33 => Platform.isWindows,
  13 => !Platform.isWindows,
  11 => Platform.isLinux,
  35 => Platform.isMacOS,
  _ => false,
};

/// 一把已持有的数据目录锁；[release] 之前本进程独占该数据目录。
class ServerDataLock {
  ServerDataLock._(
    this.file,
    this._raf,
    this._directory,
    this._hint,
    this.mode,
    this.command,
  );

  final File file;
  final RandomAccessFile _raf;
  final ProcessDirectoryLock? _directory;
  final File? _hint;
  final String mode;
  final String? command;
  bool _released = false;

  /// 非阻塞拿 `<dataDir>/fushi_server.lock` 的排他锁；被占时抛 [ServerDataLockedException]，
  /// 锁不了（不是被占）时抛 [ServerDataLockUnavailableException]。
  ///
  /// [mode] 是 `serve` 或 `offline`；[command] 写进锁文件给被拒的一方看。
  static Future<ServerDataLock> acquire(
    String dataDir, {
    required String mode,
    String? command,
  }) async {
    try {
      return await _acquire(dataDir, mode: mode, command: command);
    } on FileSystemException catch (e) {
      // 建目录、打开锁文件、加锁、写持有者提示，哪一步被系统拒绝都是锁不了（被占的已经在里面
      // 认出来了）；典型的是用 sudo 跑过一次，留下别的用户的锁文件。
      throw ServerDataLockUnavailableException(dataDir: dataDir, cause: e);
    }
  }

  static Future<ServerDataLock> _acquire(
    String dataDir, {
    required String mode,
    required String? command,
  }) async {
    final File file = File(ServerStorageArea.dataLock.pathUnder(dataDir));
    await file.parent.create(recursive: true);
    ProcessDirectoryLock? directory;
    File? hint;
    if (!Platform.isWindows) {
      // 目录锁按 inode 判定，数据根可经符号链接配置。
      final String root = await file.parent.resolveSymbolicLinks();
      hint = File(ServerStorageArea.lockHolder.pathUnder(root));
      directory = tryLockPosixDirectory(root);
      if (directory == null) {
        // 不能打开旧锁文件读取提示：持有者可能就在同进程的另一个 isolate，
        // 关闭该文件的任何 fd 都会撤掉它与旧版互斥的 fcntl 锁。
        throw ServerDataLockedException(
          dataDir: dataDir,
          lockPath: file.path,
          holder: await readHolder(hint),
        );
      }
    }
    RandomAccessFile? raf;
    try {
      // append：打开不截断，保留旧版持有者信息。
      raf = await file.open(mode: FileMode.append);
      try {
        await raf.lock(
          FileLock.exclusive,
          _kLockRegionStart,
          _kLockRegionStart + 1,
        );
      } on FileSystemException catch (e) {
        if (!_heldByAnother(e.osError)) rethrow;
        throw ServerDataLockedException(
          dataDir: dataDir,
          lockPath: file.path,
          holder: await readHolder(file),
        );
      }
      final ServerDataLock lock = ServerDataLock._(
        file,
        raf,
        directory,
        hint,
        mode,
        command,
      );
      await lock.update();
      return lock;
    } catch (_) {
      // 打开、旧版锁竞争和首次写提示任一步失败都回滚，目录锁最后放。
      try {
        await raf?.close();
      } finally {
        directory?.release();
      }
      rethrow;
    }
  }

  /// 读锁文件开头的持有者信息（**不要**在持有锁的进程里调：POSIX 下关闭同一文件的
  /// 任意 fd 会释放本进程在该文件上的全部 fcntl 锁）。
  static Future<ServerLockHolder?> readHolder(File file) async {
    try {
      return ServerLockHolder.parse(await file.readAsString());
    } on FormatException {
      return null;
    } on FileSystemException {
      return null;
    }
  }

  /// 重写持有者信息（serve 起好 WebUI 后补上 [admin] 地址）。
  Future<void> update({String? admin}) async {
    if (_released) return;
    await _raf.truncate(0);
    await _raf.setPosition(0);
    final String info =
        '${jsonEncode(<String, Object?>{'pid': pid, 'mode': mode, 'command': ?command, 'admin': ?admin, 'startedAt': DateTime.now().toIso8601String()})}\n';
    await _raf.writeString(info);
    await _raf.flush();
    final File? hint = _hint;
    if (hint != null) {
      // 仅作提示。独占目录后重建，不能顺着已有链接覆盖别的文件。
      await _removeHint(hint);
      await hint.create(exclusive: true);
      await hint.writeAsString(info);
    }
  }

  static Future<void> _removeHint(File hint) async {
    try {
      await hint.delete();
    } on PathNotFoundException {
      // 初次启动或被外部清理。
    }
  }

  /// 清空持有者信息并放锁（关闭句柄即释放 OS 锁）。锁文件本身留着：删文件会和
  /// 正在 open 它的下一个进程竞争，拿到两把「不同文件」上的锁。
  Future<void> release() async {
    if (_released) return;
    _released = true;
    try {
      await _raf.truncate(0);
    } on FileSystemException {
      // 清不掉不要紧：信息只在锁被占时才被读。
    }
    try {
      final File? hint = _hint;
      if (hint != null) await _removeHint(hint);
    } finally {
      try {
        await _raf.close();
      } finally {
        _directory?.release();
      }
    }
  }
}
