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
/// 这里只用 `dart:io`、进程环境与读本进程启动时刻的系统调用（[processStartStamp]），
/// **同步、任何 isolate 里结果一致**：后台 isolate 里的解包 / 转码不需要宿主先装配任何
/// 东西。
///
/// 根下只有两种东西：
///
/// ```text
/// <专属临时根>/
///   <登记过的区域名>/…               ← 名字固定的缓存，同一个用户的各个 Fushi 进程共用
///   fushi_sessions/
///     p<pid>-<启动时刻>/             ← 这个进程的在途文件：一次性工作目录、导出 / 转码暂存
///     p<pid>-<启动时刻>.lock         ← 进程锁：进程活多久持多久（[ProcessFileLock]）
///     p<pid>-<启动时刻>.<随机>.claim ← 认领中的临时名（拿到锁后改名成 .lock）
/// ```
///
/// 在途文件按**进程会话**分目录，是因为同一台机器上桌面 app、无头服务端、另一个数据根
/// 的开发版共用这一个根：「清除缓存」与残留回收只能动**进程锁没人持着**的会话
/// （[reclaimDeadScratchSessionsSync]），活着的会话——别的进程的、自己的——都不能碰。
/// 进程锁属于进程而不属于 isolate：认领它的后台 isolate 退出了也还持着，进程一死内核就
/// 放掉，不会留下「进程已经没了、会话却还像活着」的假活会话。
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
import 'dart:math';

import 'package:path/path.dart' as p;

import 'process_file_lock.dart';
import 'process_start_stamp.dart';

export 'process_file_lock.dart' show ProcessFileLock, tryLockProcessFile;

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

/// 单元测试用：把专属临时根换成这个目录（只在设它的那个 isolate 生效）。生产代码不设。
///
/// 换根（含设回 null）时，这个 isolate 在旧根上建的进程锁随之放掉、文件删掉：它属于
/// 一个已经不是专属临时根的目录，留着只会让测试删不掉自己的临时目录（Windows 上开着
/// 的句柄挡删除）。
Directory? get debugScratchRootOverride => _scratchRootOverride;
set debugScratchRootOverride(Directory? value) {
  _scratchRootOverride = value;
  final String sessionsRoot = scratchSessionsRootPath(scratchRootPath());
  final ProcessFileLock? held = _ownLock;
  if (held != null && p.dirname(held.path) != sessionsRoot) {
    debugReleaseScratchSession();
  }
  if (_claimedSessionsRoot != sessionsRoot) _claimedSessionsRoot = null;
}

Directory? _scratchRootOverride;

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
  final Directory? override = _scratchRootOverride;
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
      _scratchRootOverride == null &&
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

const String _lockSuffix = '.lock';
const String _claimSuffix = '.claim';

/// 本进程的会话名：`p<pid>-<启动时刻>`（[processStartStamp]）。
///
/// 带上启动时刻，名字就只属于这个进程的这一生：进程死后 pid 被新进程复用，新进程的
/// 会话名也不同，不会把上一个进程留下的会话当成自己的。同一个进程里的每个 isolate、
/// 每个 engine 算出来的都是同一个名字。
String scratchSessionName() => 'p$pid-${processStartStamp().toRadixString(36)}';

/// [scratchRoot] 下放各个进程会话的目录（会话目录与进程锁都在里面）。
String scratchSessionsRootPath(String scratchRoot) =>
    p.join(scratchRoot, kScratchSessionsDirectoryName);

/// 这个 isolate 建的那把进程锁。只为测试收尾 / 换根时能放掉它：进程锁本身不属于
/// isolate，别的 isolate 认领过时这里是 null，锁照样持着。
ProcessFileLock? _ownLock;

/// 这个 isolate 已经确认本进程在这个会话根上持着进程锁（省掉每次取会话目录的盘 IO）。
String? _claimedSessionsRoot;

/// 进程入口（每个根 isolate：app 的每个 engine 入口、服务端的命令行入口）调一次：
/// 本进程在自己的会话上持一把**进程级**的锁（[ProcessFileLock]），活多久持多久。
///
/// 会话「在用」= 它的进程锁还被持着。进程锁是原生句柄、不属于任何 isolate：哪个
/// isolate（根 isolate、后台 isolate、Android 主进程里的副 engine）先认领都一样，认领它的
/// isolate 退出了锁也还在；进程一死（正常退出、闪退、被杀都一样）内核放锁，别的进程才把
/// 会话当残留回收。同一个进程里重复调（别的 isolate、别的 engine）只确认一次锁在，不另
/// 挂。
///
/// 没调过的进程第一次用会话时（[scratchSessionDirectory]）也会走这里：在途文件永远落在
/// 有锁保护的会话里，命令行小工具、测试进程、后台 isolate 先用到都一样。入口照样必经这里
/// （analyzer 规则 `fushi_process_entry_claims_scratch_session` 守）：进程一起来锁就在，
/// 不靠「第一次写在途文件之前一定会经过会话目录」这条推断。
void claimScratchSession() {
  _ensureClaimed(scratchSessionsRootPath(scratchRootDirectory().path));
}

/// 测试收尾：放掉这个 isolate 建的进程锁并删掉锁文件（Windows 上不关句柄删不掉临时
/// 根）。
void debugReleaseScratchSession() {
  final ProcessFileLock? held = _ownLock;
  _ownLock = null;
  _claimedSessionsRoot = null;
  if (held == null) return;
  held.release();
  try {
    File(held.path).deleteSync();
  } on FileSystemException {
    // 测试自己已经把整个根删了。
  }
}

/// 认领协议：会话的锁文件 `<会话>.lock` 只以「已经被持着」的状态出现在盘上——先在一个
/// 随机临时名 `<会话>.<随机>.claim` 上拿锁，再改名到位。回收方看见的 `.lock` 一定有人
/// 持着（或持它的进程已死），看见没人持的 `.claim` 才敢删；认领方的临时名被删掉时改名
/// 失败，换一个名字重来。所以认领与回收之间不需要闸门。
void _ensureClaimed(String sessionsRoot) {
  if (_claimedSessionsRoot == sessionsRoot) return;
  final String session = scratchSessionName();
  final String lockPath = p.join(sessionsRoot, '$session$_lockSuffix');
  while (true) {
    Directory(sessionsRoot).createSync(recursive: true);
    if (File(lockPath).existsSync()) {
      final ProcessFileLock? probe = tryLockProcessFile(
        lockPath,
        create: false,
      );
      if (probe == null) {
        // 有人持着。会话名只属于本进程这一生，`.lock` 又只以持着的状态出现，持着它的只能
        // 是本进程（别的 isolate 先认领了）：试锁是按打开的文件对象判的，这里撞上的就是
        // 那把锁本身，不是在拿文件在不在当锁在不在。
        _claimedSessionsRoot = sessionsRoot;
        return;
      }
      // 文件在、却没人持着（测试放掉了本进程的锁）：拿到就是认领了。
      _adopt(sessionsRoot, probe);
      return;
    }
    final String claimPath = p.join(
      sessionsRoot,
      '$session.${_randomToken()}$_claimSuffix',
    );
    final ProcessFileLock? lock = tryLockProcessFile(claimPath, create: true);
    if (lock == null) {
      // 回收方此刻持着这个刚建的临时名（判它没人持、要删）：换个名字重来。
      _deleteQuietly(claimPath);
      continue;
    }
    try {
      File(claimPath).renameSync(lockPath);
    } on FileSystemException {
      // 拿锁之前临时名已经被回收方删了（锁拿在一个没有名字的文件上）：重来。
      lock.release();
      _deleteQuietly(claimPath);
      continue;
    }
    _adopt(sessionsRoot, ProcessFileLock.renamed(lock, lockPath));
    return;
  }
}

void _adopt(String sessionsRoot, ProcessFileLock lock) {
  final ProcessFileLock? previous = _ownLock;
  _ownLock = lock;
  _claimedSessionsRoot = sessionsRoot;
  // 测试换了临时根：上一个根上的那把不再需要。
  if (previous != null && previous.path != lock.path) previous.release();
}

void _deleteQuietly(String path) {
  try {
    File(path).deleteSync();
  } on FileSystemException {
    // 不在 / 删不掉：留给回收方。
  }
}

final Random _random = Random.secure();

String _randomToken() =>
    _random.nextInt(1 << 32).toRadixString(36).padLeft(7, '0');

/// 本进程的会话目录（见库注释），保证存在。同步、任何 isolate 里结果一致。
///
/// 本进程还没持进程锁时（入口之前就用到、单元测试、命令行小工具），先认领
/// （[claimScratchSession]）：会话里的东西永远有锁保护，不存在「没法证明没人在用」的
/// 共用目录。
///
/// 在途文件——进行中的导出 / 转码 / 解包暂存、交给外部程序读的中间文件——都落在这里：
/// 进程活着时没人会清它，进程死后整个目录被回收。要跨进程、跨次启动留着的东西不是
/// 在途文件，登记成区域（`appScratchDirectory`）。
Directory scratchSessionDirectory() {
  final String sessionsRoot = scratchSessionsRootPath(
    scratchRootDirectory().path,
  );
  _ensureClaimed(sessionsRoot);
  final Directory dir = Directory(p.join(sessionsRoot, scratchSessionName()));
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
    required this.paths,
    required this.inUse,
  });

  final String name;

  /// 会话目录的绝对路径（可能已不在盘上：只剩锁文件）。
  final String directory;

  /// 属于这个会话的全部路径（会话目录、进程锁、认领中的临时名、别的残留）；回收就是
  /// 删掉它们。
  final List<String> paths;

  /// 它的进程还活着（进程锁或认领中的临时名还被持着；本进程自己的会话恒为 true）：
  /// 只读，不许删。
  final bool inUse;
}

/// 一个会话在盘上的东西（按名字归拢：目录名就是会话名，文件名是 `<会话名>.<…>`）。
class _SessionFiles {
  bool directory = false;
  String? lock;
  final List<String> claims = <String>[];
  final List<String> others = <String>[];
}

/// 删 [path]（文件或目录）；本来就不在算删掉了。
void _deletePath(String path) {
  switch (FileSystemEntity.typeSync(path, followLinks: false)) {
    case FileSystemEntityType.notFound:
      return;
    case FileSystemEntityType.directory:
      Directory(path).deleteSync(recursive: true);
    default:
      try {
        File(path).deleteSync();
      } on PathNotFoundException {
        // 另一个回收方先删了。
      }
  }
}

/// 列出 [scratchRoot] 下的全部会话并判定各自是否还在用；[reclaimed] 非 null 时顺手
/// 回收已死的（见 [reclaimDeadScratchSessionsSync]）。同步 IO，调用方放后台。
List<ScratchSession> _surveySessions(
  Directory scratchRoot, {
  Set<String>? only,
  List<String>? reclaimed,
  List<String>? failures,
}) {
  final String sessionsRoot = scratchSessionsRootPath(scratchRoot.path);
  final List<FileSystemEntity> entries;
  try {
    entries = Directory(sessionsRoot).listSync(followLinks: false);
  } on FileSystemException {
    return const <ScratchSession>[];
  }
  final Map<String, _SessionFiles> byName = <String, _SessionFiles>{};
  for (final FileSystemEntity e in entries) {
    final String base = p.basename(e.path);
    final int dot = base.indexOf('.');
    final String name = dot < 0 ? base : base.substring(0, dot);
    final _SessionFiles files = byName.putIfAbsent(name, _SessionFiles.new);
    if (dot < 0 && e is Directory) {
      files.directory = true;
    } else if (e is File && base == '$name$_lockSuffix') {
      files.lock = e.path;
    } else if (e is File && base.endsWith(_claimSuffix)) {
      files.claims.add(e.path);
    } else {
      // 别的形状（半截的残留、旧布局的文件）跟着会话一起删。
      files.others.add(e.path);
    }
  }
  final String own = scratchSessionName();
  final List<ScratchSession> out = <ScratchSession>[];
  for (final MapEntry<String, _SessionFiles> entry in byName.entries) {
    final String name = entry.key;
    if (only != null && !only.contains(name)) continue;
    final _SessionFiles files = entry.value;
    final String directory = p.join(sessionsRoot, name);
    final List<String> locks = <String>[?files.lock, ...files.claims..sort()];
    final List<String> paths = <String>[
      if (files.directory) directory,
      ...locks,
      ...files.others..sort(),
    ];
    if (name == own) {
      // 自己的会话：做这次判定的进程就是它的进程，活着。
      out.add(
        ScratchSession(
          name: name,
          directory: directory,
          paths: paths,
          inUse: true,
        ),
      );
      continue;
    }
    // 试锁它的进程锁与认领中的临时名：哪一把拿不到，它的进程就还活着（或正在认领）。
    // 拿到的都持着，直到删完：期间那些文件不会被别人当成活的，也不会被别人删。
    final List<ProcessFileLock> probes = <ProcessFileLock>[];
    bool inUse = false;
    for (final String path in locks) {
      final ProcessFileLock? probe = tryLockProcessFile(path, create: false);
      if (probe != null) {
        probes.add(probe);
      } else if (File(path).existsSync()) {
        inUse = true;
        break;
      }
      // 不在了：认领方的临时名刚改名到位 / 另一个回收方刚删掉，这一把不算。
    }
    try {
      out.add(
        ScratchSession(
          name: name,
          directory: directory,
          paths: paths,
          inUse: inUse,
        ),
      );
      if (inUse || reclaimed == null) continue;
      try {
        // 目录与残留先删：删到一半失败时锁文件还在，下一轮照样认得出这是一个会话。
        for (final String path in paths) {
          if (!locks.contains(path)) _deletePath(path);
        }
        // 再删锁文件：持着锁删（Windows 上删除挂起到句柄关掉，见 [ProcessFileLock]）。
        for (final ProcessFileLock probe in probes) {
          _deletePath(probe.path);
        }
      } on FileSystemException catch (e) {
        failures?.add('$directory: $e');
        continue;
      }
      reclaimed.add(directory);
    } finally {
      for (final ProcessFileLock probe in probes) {
        probe.release();
      }
    }
  }
  return out;
}

/// 列出 [scratchRoot] 下的全部会话并判定各自是否还在用。同步 IO，调用方放后台。
///
/// - 本进程的会话：在用（做判定的进程自己活着）；
/// - 别的会话：它的进程锁（或认领中的临时名）还被持着就是在用；否则持有它的进程已经
///   不在了。
///
/// [only] 非 null 时只看这几个名字的会话（别的连锁都不去试）。
List<ScratchSession> scratchSessionsSync(
  Directory scratchRoot, {
  Set<String>? only,
}) => _surveySessions(scratchRoot, only: only);

/// 回收 [scratchRoot] 下**已经没人持有**的会话，返回回收掉的会话目录；删不掉的（文件
/// 被杀毒软件占着等）进 [failures]，留给下一次。判死与删除期间持着那个会话的全部锁
/// 文件：活着的进程不会在这期间「复活」它（会话名只属于一个进程的一生，进程死了就不会
/// 再有人认领这个名字）。[only] 非 null 时只回收这几个名字的（存储页删某一条：删之前
/// 重新判一次死活）。
List<String> reclaimDeadScratchSessionsSync(
  Directory scratchRoot, {
  List<String>? failures,
  Set<String>? only,
}) {
  final List<String> reclaimed = <String>[];
  _surveySessions(
    scratchRoot,
    only: only,
    reclaimed: reclaimed,
    failures: failures,
  );
  return reclaimed;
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
