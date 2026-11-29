/// Fushi 专属临时根（架构重构 D5）。
///
/// 临时文件以前由各处直接调 [Directory.systemTemp] 落盘。桌面的系统临时目录是全系统
/// 共享的（`%TEMP%` / `/tmp` / `$TMPDIR`），于是「哪些是 Fushi 的」无从分辨：存储页的
/// 缓存统计在桌面只能恒为 0，清理只能靠名字白名单。现在所有临时文件都落在
/// [scratchRootDirectory] 之下：
///
/// - **Windows / macOS**：系统临时目录（`%TEMP%` / `$TMPDIR`，本来就按用户分）下的
///   独占子目录 `fushi_scratch`。
/// - **Linux**：`/tmp` 是所有用户共用的，名字可预测的目录会被别的用户抢先建好（或建成
///   符号链接），所以不放那里，放用户自己的缓存目录 `$XDG_CACHE_HOME/fushi/scratch`
///   （缺省 `~/.cache`），建的时候收成 0700（[linuxScratchRootPath]）。
/// - **移动端**（iOS / Android）：系统临时目录本身。它已经在 app 沙盒里（iOS
///   `<沙盒>/tmp`、Android `code_cache`），由系统托管，不另套一层。
/// - **测试根**（`FUSHI_TEST_ROOT`）：`<测试根>/temp`，与 app 的临时根同一个目录。
///
/// 这里只用 `dart:io` 与进程环境，**同步、任何 isolate 里结果一致**：后台 isolate 里的
/// 解包 / 转码不需要宿主先装配任何东西。
///
/// 根下只有两种东西：
///
/// ```text
/// <专属临时根>/
///   <登记过的区域名>/…        ← 名字固定的缓存，同一个用户的各个 Fushi 进程共用
///   fushi_sessions/
///     p<pid>.lock             ← 宿主进程全程持有的排他锁
///     p<pid>/                 ← 这个进程的在途文件：一次性工作目录、导出 / 转码暂存
///     shared/                 ← 没认领会话的进程（单元测试、命令行小工具）
/// ```
///
/// 在途文件按**进程会话**分目录，是因为同一台机器上桌面 app、无头服务端、另一个数据根
/// 的开发版共用这一个根：「清除缓存」与残留回收只能动**持锁方已死**的会话
/// （[scratchSessionsSync]），活着的会话——别的进程的、自己的——都不能碰。
///
/// 本文件是全仓唯一允许出现 `Directory.systemTemp` 的地方（analyzer 规则
/// `fushi_platform_dirs_via_app_paths`）。入口：
///
/// - [createScratchTemp] / [createScratchTempSync]：一次性工作目录（名字带随机后缀，
///   用完自己删），建在本进程的会话目录里。
/// - [scratchSessionDirectory]：本进程的会话目录本身（落名字自定的在途文件）。
/// - `appScratchDirectory(purpose)`（fushi_engine `engine_paths.dart`）：名字固定的
///   临时目录，[purpose] 是登记过的存储区域。
/// - [systemTempRootDirectory]：操作系统的临时目录本身，只给「落点由外部约定」的调用方
///   （原生侧按 `GetTempPath` 落盘的文件、与旧版本进程互斥的锁文件、清扫旧版本留在共享
///   临时目录里的残留）。
library;

import 'dart:io';

import 'package:path/path.dart' as p;

const String _dartDefineTestRoot = String.fromEnvironment('FUSHI_TEST_ROOT');

/// 桌面端独占子目录的名字（冻结名：与登记表落地时的 `<临时根>/fushi_scratch` 同名）。
const String kScratchRootDirectoryName = 'fushi_scratch';

/// 测试根下临时根的目录名（与 app 的 `fushiTestDirectory('temp')` 同一个）。
const String kTestRootTempDirectoryName = 'temp';

/// 隔离测试根的绝对路径（dart-define `FUSHI_TEST_ROOT` 优先，其次同名环境变量）；
/// 没设返回 null。
String? fushiTestRootPath({
  Map<String, String>? environment,
  String dartDefineRoot = _dartDefineTestRoot,
}) {
  final String raw = dartDefineRoot.trim().isNotEmpty
      ? dartDefineRoot
      : (environment ?? Platform.environment)['FUSHI_TEST_ROOT'] ?? '';
  if (raw.trim().isEmpty) {
    return null;
  }
  return Directory(raw).absolute.path;
}

/// 单元测试用：把专属临时根换成 [debugScratchRootOverride]（只在设它的那个 isolate
/// 生效）。生产代码不设。
Directory? debugScratchRootOverride;

/// 操作系统的临时目录本身——**不是** Fushi 的临时根，桌面上它是全系统共享的。
///
/// 只给落点由外部约定的调用方用：原生侧（hook DLL、runner、第二块屏的伴随进程）按
/// `GetTempPath` 自己拼路径落盘的文件、与旧版本进程互斥用的锁文件，以及清扫旧版本直接
/// 建在这里的残留。Fushi 自己决定落点的临时文件一律走 [createScratchTemp] /
/// `appScratchDirectory`。调用点由 `fushi/test/storage/scratch_root_guard_test.dart`
/// 逐个登记。
Directory systemTempRootDirectory() => Directory.systemTemp;

/// Linux 上专属临时根的绝对路径（纯函数，供测试核对）。
///
/// 只认绝对路径（XDG 规范：相对路径的值无效）。`XDG_RUNTIME_DIR` 排在最后：它是内存
/// 盘、通常只有内存的一成大，装不下整卷漫画 / apkg 解包。三个都没有就抛——退回 `/tmp`
/// 下的固定名等于把抢建的口子重新打开。
String linuxScratchRootPath(Map<String, String> environment) {
  String? absolute(String name) {
    final String value = environment[name] ?? '';
    return p.posix.isAbsolute(value) ? value : null;
  }

  final String? home = absolute('HOME');
  final String? cache =
      absolute('XDG_CACHE_HOME') ??
      (home == null ? null : p.posix.join(home, '.cache')) ??
      absolute('XDG_RUNTIME_DIR');
  if (cache == null) {
    throw StateError(
      'cannot place the Fushi scratch root: none of XDG_CACHE_HOME, HOME, '
      'XDG_RUNTIME_DIR is an absolute path',
    );
  }
  return p.posix.join(cache, 'fushi', 'scratch');
}

/// 专属临时根的路径（见库注释）。不碰盘、不保证存在：只要路径、自己在后台做 IO 的
/// 调用方（存储页的会话所有者）用它；要往里写东西用 [scratchRootDirectory]。
String scratchRootPath() {
  final Directory? override = debugScratchRootOverride;
  if (override != null) return override.path;
  final String? testRoot = fushiTestRootPath();
  if (testRoot != null) return p.join(testRoot, kTestRootTempDirectoryName);
  if (Platform.isLinux) return linuxScratchRootPath(Platform.environment);
  final String systemTemp = Directory.systemTemp.path;
  // 移动端：系统临时目录已经在 app 沙盒里，不另套一层。
  return Platform.isWindows || Platform.isMacOS
      ? p.join(systemTemp, kScratchRootDirectoryName)
      : systemTemp;
}

/// Fushi 专属临时根（见库注释），保证存在。同步、任何 isolate 里结果一致。
Directory scratchRootDirectory() {
  final Directory root = Directory(scratchRootPath());
  // 每次都看一眼：系统清理 / 用户「清除缓存」可能在会话中途把它删掉。
  if (root.existsSync()) return root;
  root.createSync(recursive: true);
  if (Platform.isLinux &&
      debugScratchRootOverride == null &&
      fushiTestRootPath() == null) {
    // 默认 umask 下新目录别的用户可读；临时文件里有解包的书、同步暂存。
    final ProcessResult chmod = Process.runSync('chmod', <String>[
      '700',
      root.path,
    ]);
    if (chmod.exitCode != 0) {
      throw FileSystemException(
        'cannot make the scratch root private: ${chmod.stderr}',
        root.path,
      );
    }
  }
  return root;
}

// ── 进程会话 ────────────────────────────────────────────────────────────────

/// 会话目录的父目录名（专属临时根下，冻结名）。
const String kScratchSessionsDirectoryName = 'fushi_sessions';

/// 没认领会话的进程共用的目录名。
const String kUnclaimedScratchSessionName = 'shared';

const String _sessionLockSuffix = '.lock';

String _ownSessionName() => 'p$pid';

/// [scratchRoot] 下放各个进程会话的目录（会话目录与它们的锁文件都在里面）。
String scratchSessionsRootPath(String scratchRoot) =>
    p.join(scratchRoot, kScratchSessionsDirectoryName);

/// 本进程会话的锁：句柄活到进程结束（不关 = 一直持锁）。只在认领的那个 isolate 里有值。
({String sessionsRoot, RandomAccessFile lock})? _claimed;

/// 宿主进程启动时在**根 isolate** 里调一次：认领本进程的会话（`p<pid>`），全程持有它
/// 的排他锁。之后任何 isolate 的 [scratchSessionDirectory] 都落在这个会话里；进程一死
/// （正常退出、闪退、被杀都一样）内核放锁，别的进程才把它当残留回收。
///
/// 必须是活到进程结束的 isolate：锁跟着打开它的句柄走，后台 isolate 退出后句柄被回收，
/// 锁就没了。POSIX 的记录锁还是按进程记的——同一进程里任何一处关掉这个文件的句柄都会
/// 放掉锁，所以别处只看锁文件在不在，从不打开自己进程的锁文件。
///
/// 没调过的进程（单元测试、不落在途文件的小工具）用共用的
/// [kUnclaimedScratchSessionName]：那里的东西没人能证明已经没人用，不自动回收。
void claimScratchSession() {
  final String sessionsRoot = scratchSessionsRootPath(
    scratchRootDirectory().path,
  );
  if (_claimed?.sessionsRoot == sessionsRoot) return;
  Directory(sessionsRoot).createSync(recursive: true);
  final RandomAccessFile lock = File(
    p.join(sessionsRoot, '${_ownSessionName()}$_sessionLockSuffix'),
  ).openSync(mode: FileMode.write);
  // 阻塞版：同一个 pid 的上一个进程留下的锁文件此刻可能正被回收方试锁，等它放手。
  lock.lockSync(FileLock.blockingExclusive);
  _claimed?.lock.closeSync();
  _claimed = (sessionsRoot: sessionsRoot, lock: lock);
}

/// 测试收尾：放掉 [claimScratchSession] 持的锁（Windows 上不关句柄删不掉临时根）。
void debugReleaseScratchSession() {
  _claimed?.lock.closeSync();
  _claimed = null;
}

/// 本进程的会话目录（见库注释），保证存在。同步、任何 isolate 里结果一致。
///
/// 在途文件——进行中的导出 / 转码 / 解包暂存、交给外部程序读的中间文件——都落在这里：
/// 进程活着时没人会清它，进程死后整个目录被回收。要跨进程、跨次启动留着的东西不是
/// 在途文件，登记成区域（`appScratchDirectory`）。
Directory scratchSessionDirectory() {
  final String sessionsRoot = scratchSessionsRootPath(
    scratchRootDirectory().path,
  );
  final String own = _ownSessionName();
  final bool claimed = File(
    p.join(sessionsRoot, '$own$_sessionLockSuffix'),
  ).existsSync();
  final Directory dir = Directory(
    p.join(sessionsRoot, claimed ? own : kUnclaimedScratchSessionName),
  );
  if (!dir.existsSync()) dir.createSync(recursive: true);
  return dir;
}

/// 在本进程的会话目录下建一个一次性工作目录（名字 = [prefix] + 随机后缀）。调用方用完
/// 自己删；删不到的情形（进程被杀）由 [reclaimDeadScratchSessionsSync] 回收。
Future<Directory> createScratchTemp(String prefix) =>
    scratchSessionDirectory().createTemp(prefix);

/// [createScratchTemp] 的同步版。
Directory createScratchTempSync(String prefix) =>
    scratchSessionDirectory().createTempSync(prefix);

/// 专属临时根下的一个会话。
class ScratchSession {
  const ScratchSession({
    required this.name,
    required this.directory,
    required this.lockFile,
    required this.inUse,
  });

  final String name;

  /// 会话目录的绝对路径（可能已不在盘上：只剩锁文件）。
  final String directory;

  /// 锁文件的绝对路径；null = 这个会话没有锁文件。
  final String? lockFile;

  /// 还有进程在用（或者没法证明没人在用）：只读，不许删。
  final bool inUse;

  /// 回收它要删的路径。
  List<String> get paths => <String>[directory, ?lockFile];
}

/// 试着给 [lockFile] 上锁：拿得到 = 持有者已死。拿到之后先跑 [whileHeld] 再放。
bool _holderIsDead(File lockFile, {void Function()? whileHeld}) {
  final RandomAccessFile handle;
  try {
    handle = lockFile.openSync(mode: FileMode.append);
  } on FileSystemException {
    // 刚被另一个回收方删掉 / 打不开：这一轮当它还活着。
    return false;
  }
  try {
    handle.lockSync(FileLock.exclusive);
  } on FileSystemException {
    handle.closeSync();
    return false;
  }
  try {
    whileHeld?.call();
    return true;
  } finally {
    // 关句柄即放锁；Windows 上不先关就删不掉锁文件。
    handle.closeSync();
  }
}

/// 列出 [scratchRoot] 下的全部会话并判定各自是否还在用。同步 IO，调用方放后台。
///
/// - 本进程的会话：在用（**不**去碰自己的锁文件，见 [claimScratchSession]）；
/// - 有锁文件：试锁，拿得到 = 持有者已死；
/// - 没有锁文件的目录（[kUnclaimedScratchSessionName]、认领之前就被用过的）：没法证明
///   没人在用，按在用算。
///
/// [onDead] 在**持着那把锁**的时候对每个已死的会话调一次（回收用：期间同一个 pid 的新
/// 进程认领不进来）。[only] 非 null 时只看这几个名字的会话（别的连锁都不去试）。
List<ScratchSession> scratchSessionsSync(
  Directory scratchRoot, {
  void Function(ScratchSession session)? onDead,
  Set<String>? only,
}) {
  final String sessionsRoot = scratchSessionsRootPath(scratchRoot.path);
  final List<FileSystemEntity> entries;
  try {
    entries = Directory(sessionsRoot).listSync(followLinks: false);
  } on FileSystemException {
    return const <ScratchSession>[];
  }
  final String own = _ownSessionName();
  final Set<String> locked = <String>{
    for (final FileSystemEntity e in entries)
      if (e is File && e.path.endsWith(_sessionLockSuffix))
        p.basenameWithoutExtension(e.path),
  };
  final Set<String> names = <String>{
    ...locked,
    for (final FileSystemEntity e in entries)
      if (e is Directory) p.basename(e.path),
  };
  final List<ScratchSession> out = <ScratchSession>[];
  for (final String name in names) {
    if (only != null && !only.contains(name)) continue;
    final String? lockFile = locked.contains(name)
        ? p.join(sessionsRoot, '$name$_sessionLockSuffix')
        : null;
    ScratchSession session({required bool inUse}) => ScratchSession(
      name: name,
      directory: p.join(sessionsRoot, name),
      lockFile: lockFile,
      inUse: inUse,
    );
    final bool dead =
        name != own &&
        lockFile != null &&
        _holderIsDead(
          File(lockFile),
          whileHeld: onDead == null
              ? null
              : () => onDead(session(inUse: false)),
        );
    out.add(session(inUse: !dead));
  }
  return out;
}

/// 回收 [scratchRoot] 下**已死进程**留下的会话，返回回收掉的会话目录；删不掉的（文件被
/// 杀毒软件占着等）进 [failures]，留给下一次。活着的会话与没认领的共用目录不碰。
/// [only] 非 null 时只回收这几个名字的（存储页删某一条：删之前在锁里重新判一次死活，
/// 报告出来之后同一个 pid 的新进程认领走了就不删）。
List<String> reclaimDeadScratchSessionsSync(
  Directory scratchRoot, {
  List<String>? failures,
  Set<String>? only,
}) {
  final List<ScratchSession> reclaimed = <ScratchSession>[];
  scratchSessionsSync(
    scratchRoot,
    only: only,
    onDead: (ScratchSession session) {
      try {
        final Directory dir = Directory(session.directory);
        if (dir.existsSync()) dir.deleteSync(recursive: true);
        reclaimed.add(session);
      } on FileSystemException catch (e) {
        failures?.add('${session.directory}: $e');
      }
    },
  );
  for (final ScratchSession session in reclaimed) {
    try {
      // 目录已经没了才删锁文件：先删锁文件的话，半途失败留下的目录就成了「没有锁
      // 文件、没法证明没人在用」的永久残留。
      File(session.lockFile!).deleteSync();
    } on FileSystemException {
      // 同一个 pid 的新进程刚认领走，或另一个回收方先删了：都不用管。
    }
  }
  return <String>[
    for (final ScratchSession session in reclaimed) session.directory,
  ];
}

// ── 旧版本留在共享临时目录里的残留 ──────────────────────────────────────────

/// 桌面端旧版本直接建在共享临时目录里的固定名目录 / 文件现在在哪：
/// [legacyRoots]（操作系统临时目录、`path_provider` 的临时目录）下名字在 [names] 里的
/// 直接子项。专属临时根自己（及它里面的东西）不算。
///
/// 只认带 `fushi` / `hibiki` 字样的名字：共享目录里叫 `import_staging` 这类通用名字的
/// 可能是别的程序的东西，宁可留着不删。
List<FileSystemEntity> legacySharedTempLeftovers({
  required Iterable<Directory> legacyRoots,
  required Iterable<String> names,
  required Directory scratchRoot,
}) {
  final String scratch = p.canonicalize(scratchRoot.path);
  final Set<String> seen = <String>{};
  final List<FileSystemEntity> out = <FileSystemEntity>[];
  for (final Directory root in legacyRoots) {
    final String rootPath = p.canonicalize(root.path);
    // 专属临时根就是这个目录（移动端 / 测试根）：里面的同名目录是现役的，不是残留。
    if (rootPath == scratch) continue;
    for (final String name in names) {
      final String lower = name.toLowerCase();
      if (!lower.contains('fushi') && !lower.contains('hibiki')) continue;
      final String path = p.join(rootPath, name);
      if (path == scratch || !seen.add(path)) continue;
      switch (FileSystemEntity.typeSync(path, followLinks: false)) {
        case FileSystemEntityType.directory:
          out.add(Directory(path));
        case FileSystemEntityType.file:
          out.add(File(path));
        default:
        // 不在盘上，或是符号链接（不是 Fushi 建的形状）：不动。
      }
    }
  }
  return out;
}
