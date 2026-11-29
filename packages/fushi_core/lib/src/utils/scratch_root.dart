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
///     p<pid>-<启动时刻>.<随机>.lock  ← 持有锁：进程里每个认领过的 isolate 一把，活多久持多久
///     p<pid>-<启动时刻>.gate         ← 闸门：认领与回收互斥
/// ```
///
/// 在途文件按**进程会话**分目录，是因为同一台机器上桌面 app、无头服务端、另一个数据根
/// 的开发版共用这一个根：「清除缓存」与残留回收只能动**持有锁全都没人持着**的会话
/// （[reclaimDeadScratchSessionsSync]），活着的会话——别的进程的、自己的——都不能碰。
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

import 'process_start_stamp.dart';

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
/// 换根（含设回 null）时，这个 isolate 挂在旧根上的持有锁随之放掉、文件删掉：它属于
/// 一个已经不是专属临时根的目录，留着只会让测试删不掉自己的临时目录（Windows 上开着
/// 的句柄挡删除）。
Directory? get debugScratchRootOverride => _scratchRootOverride;
set debugScratchRootOverride(Directory? value) {
  _scratchRootOverride = value;
  final String? heldRoot = _holder?.sessionsRoot;
  if (heldRoot != null &&
      heldRoot != scratchSessionsRootPath(scratchRootPath())) {
    debugReleaseScratchSession();
  }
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

const String _gateSuffix = '.gate';
const String _holderSuffix = '.lock';

/// 锁住的是文件末尾之外的这一个字节，不是文件正文：闸门正文里的记号要能被别的句柄
/// 读到（Windows 上被锁住的字节区间连读都不许）。
const int _lockOffset = 1 << 32;

/// 本进程的会话名：`p<pid>-<启动时刻>`（[processStartStamp]）。
///
/// 带上启动时刻，名字就只属于这个进程的这一生：进程死后 pid 被新进程复用，新进程的
/// 会话名也不同，不会把上一个进程留下的会话当成自己的。同一个进程里的每个 isolate、
/// 每个 engine 算出来的都是同一个名字。
String scratchSessionName() => 'p$pid-${processStartStamp().toRadixString(36)}';

/// [scratchRoot] 下放各个进程会话的目录（会话目录、闸门与持有锁都在里面）。
String scratchSessionsRootPath(String scratchRoot) =>
    p.join(scratchRoot, kScratchSessionsDirectoryName);

/// 这个 isolate 持有的持有锁。句柄活到 isolate 结束（不关 = 一直持锁）。
({String sessionsRoot, File file, RandomAccessFile handle})? _holder;

/// 进程入口（每个根 isolate：app 的每个 engine 入口、服务端的命令行入口）调一次：
/// 这个 isolate 在本进程的会话上挂一把**自己的**持有锁，活多久持多久。
///
/// 会话「在用」= 至少有一把持有锁还被持着。持有锁一人一个文件，所以同一个进程里的
/// 几个 engine（Android 主进程的主界面与无界面复习写入引擎、桌面的副窗口）各持各的，
/// 谁先退出都不影响别人；POSIX 的记录锁按进程记、关掉同一个文件的任何句柄都会放锁，
/// 一人一个文件也就不会互相放掉。进程一死（正常退出、闪退、被杀都一样）内核放掉全部
/// 持有锁，别的进程才把会话当残留回收。
///
/// 没调过的 isolate 第一次用会话时（[scratchSessionDirectory]）发现本进程还没有任何
/// 持有锁，会自己认领一把：在途文件永远落在有锁保护的会话里。入口仍然必须调——后台
/// isolate 认领的锁随它退出就没了，交回根 isolate 的在途文件要靠根 isolate 的锁。
/// 入口必经这里由 analyzer 规则 `fushi_process_entry_claims_scratch_session` 守。
void claimScratchSession() {
  final String sessionsRoot = scratchSessionsRootPath(
    scratchRootDirectory().path,
  );
  if (_holder?.sessionsRoot == sessionsRoot) return;
  _claimIn(sessionsRoot);
}

/// 测试收尾：放掉这个 isolate 的持有锁并删掉它的文件（Windows 上不关句柄删不掉临时
/// 根）。
void debugReleaseScratchSession() {
  final ({String sessionsRoot, File file, RandomAccessFile handle})? held =
      _holder;
  _holder = null;
  if (held == null) return;
  held.handle.closeSync();
  try {
    held.file.deleteSync();
  } on FileSystemException {
    // 测试自己已经把整个根删了。
  }
}

void _claimIn(String sessionsRoot) {
  final String session = scratchSessionName();
  final RandomAccessFile gate = _enterGate(
    sessionsRoot,
    p.join(sessionsRoot, '$session$_gateSuffix'),
  );
  try {
    final File file = File(
      p.join(sessionsRoot, '$session.${_randomToken()}$_holderSuffix'),
    );
    // 新文件、名字随机：没有别人知道它，加锁不会等。回收方要先进闸门才看得见它。
    final RandomAccessFile handle = file.openSync(mode: FileMode.write)
      ..lockSync(FileLock.exclusive, _lockOffset, _lockOffset + 1);
    final ({String sessionsRoot, File file, RandomAccessFile handle})?
    previous = _holder;
    _holder = (sessionsRoot: sessionsRoot, file: file, handle: handle);
    // 测试换了临时根：上一个根上的那把不再需要。
    previous?.handle.closeSync();
  } finally {
    gate.closeSync();
  }
}

/// 进会话的闸门：认领（挂持有锁）与回收（判死、删除）互斥，回收方删到一半时不会有
/// 新的持有锁挂上来，挂锁的也不会撞上删到一半的目录。
///
/// 回收方删完会把闸门文件也删掉（POSIX 上持着锁 unlink）。等锁期间闸门被删了的话，
/// 拿到的是一个已经没有名字的文件上的锁——所以拿到之后在正文里追加一个随机记号，再按
/// 路径读回来：读不到自己的记号就说明路径上已经不是这个文件，重开再等。
RandomAccessFile _enterGate(String sessionsRoot, String gatePath) {
  final String mark = _randomToken();
  while (true) {
    Directory(sessionsRoot).createSync(recursive: true);
    final RandomAccessFile gate = File(gatePath).openSync(mode: FileMode.append)
      ..lockSync(FileLock.blockingExclusive, _lockOffset, _lockOffset + 1);
    gate
      ..writeStringSync('$mark\n')
      ..flushSync();
    if (_fileContains(gatePath, mark)) return gate;
    gate.closeSync();
  }
}

bool _fileContains(String path, String mark) {
  try {
    return File(path).readAsStringSync().contains(mark);
  } on FileSystemException {
    return false;
  }
}

final Random _random = Random.secure();

String _randomToken() =>
    _random.nextInt(1 << 32).toRadixString(36).padLeft(7, '0');

/// 本进程是否已经有 isolate 在 [sessionsRoot] 上挂了持有锁。
///
/// 会话名只属于本进程这一生（[scratchSessionName]），所以带这个前缀的持有锁文件只可能
/// 是本进程的 isolate 建的，不用（POSIX 上也不能：同一个进程试锁总是成功，关掉试锁的
/// 句柄还会把那个 isolate 的锁放掉）去试锁。
bool _processHolds(String sessionsRoot) {
  final String prefix = '${scratchSessionName()}.';
  try {
    return Directory(sessionsRoot).listSync(followLinks: false).any((
      FileSystemEntity e,
    ) {
      final String base = p.basename(e.path);
      return e is File &&
          base.startsWith(prefix) &&
          base.endsWith(_holderSuffix);
    });
  } on FileSystemException {
    return false;
  }
}

/// 本进程的会话目录（见库注释），保证存在。同步、任何 isolate 里结果一致。
///
/// 本进程还没有任何持有锁时（入口之前就用到、单元测试、命令行小工具），这个 isolate
/// 先认领一把（[claimScratchSession]）：会话里的东西永远有锁保护，不存在「没法证明
/// 没人在用」的共用目录。
///
/// 在途文件——进行中的导出 / 转码 / 解包暂存、交给外部程序读的中间文件——都落在这里：
/// 进程活着时没人会清它，进程死后整个目录被回收。要跨进程、跨次启动留着的东西不是
/// 在途文件，登记成区域（`appScratchDirectory`）。
Directory scratchSessionDirectory() {
  final String sessionsRoot = scratchSessionsRootPath(
    scratchRootDirectory().path,
  );
  if (_holder?.sessionsRoot != sessionsRoot && !_processHolds(sessionsRoot)) {
    _claimIn(sessionsRoot);
  }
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

  /// 会话目录的绝对路径（可能已不在盘上：只剩锁文件 / 闸门）。
  final String directory;

  /// 属于这个会话的全部路径（会话目录、持有锁、闸门）；回收就是删掉它们。
  final List<String> paths;

  /// 还有 isolate 持着它的持有锁（或者此刻有人在闸门里）：只读，不许删。
  final bool inUse;
}

/// 一个会话在盘上的东西（按名字归拢：目录名就是会话名，文件名是 `<会话名>.<…>`）。
class _SessionFiles {
  bool directory = false;
  String? gate;
  final List<String> others = <String>[];
}

/// 试锁 [path] 的锁字节：拿得到 = 没人持着，句柄交给调用方（持着它判下去）；拿不到
/// 返回 null。[create] 为 false 时文件不在也返回 null。
RandomAccessFile? _tryLock(String path, {required bool create}) {
  final RandomAccessFile handle;
  try {
    if (!create && !File(path).existsSync()) return null;
    handle = File(path).openSync(mode: FileMode.append);
  } on FileSystemException {
    return null;
  }
  try {
    handle.lockSync(FileLock.exclusive, _lockOffset, _lockOffset + 1);
    return handle;
  } on FileSystemException {
    handle.closeSync();
    return null;
  }
}

/// [sessionsRoot] 里属于会话 [name] 的持有锁（此刻的盘面）。
List<String> _holdersOf(String sessionsRoot, String name) {
  final String prefix = '$name.';
  try {
    return <String>[
      for (final FileSystemEntity e in Directory(
        sessionsRoot,
      ).listSync(followLinks: false))
        if (e is File &&
            p.basename(e.path).startsWith(prefix) &&
            p.basename(e.path).endsWith(_holderSuffix))
          e.path,
    ]..sort();
  } on FileSystemException {
    return const <String>[];
  }
}

/// 有没有哪把持有锁还被持着。试锁拿到的随手放掉：判死期间新的持有锁挂不上来（闸门
/// 在调用方手里），放掉的锁也不会再有人去拿。
bool _anyHolderAlive(List<String> holders) {
  for (final String holder in holders) {
    if (!File(holder).existsSync()) continue;
    final RandomAccessFile? probe = _tryLock(holder, create: false);
    if (probe == null) {
      // 打不开 / 锁不上：有人持着（或此刻删不掉也锁不了），按在用算。
      return true;
    }
    probe.closeSync();
  }
  return false;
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
    } else if (e is File && base == '$name$_gateSuffix') {
      files.gate = e.path;
    } else if (!(e is File && base.endsWith(_holderSuffix))) {
      // 持有锁每次在闸门里现取；别的形状（半截的残留）跟着会话一起删。
      files.others.add(e.path);
    }
  }
  final String own = scratchSessionName();
  final bool reclaim = reclaimed != null;
  final List<ScratchSession> out = <ScratchSession>[];
  for (final MapEntry<String, _SessionFiles> entry in byName.entries) {
    final String name = entry.key;
    if (only != null && !only.contains(name)) continue;
    final _SessionFiles files = entry.value;
    final String directory = p.join(sessionsRoot, name);
    final String gatePath = p.join(sessionsRoot, '$name$_gateSuffix');
    List<String> pathsWith(List<String> holders) => <String>[
      if (files.directory) directory,
      ...holders,
      ?files.gate,
      ...files.others,
    ];
    if (name == own) {
      // 自己的会话：在用。**不**去试自己的持有锁（POSIX 上会把它放掉）。
      out.add(
        ScratchSession(
          name: name,
          directory: directory,
          paths: pathsWith(_holdersOf(sessionsRoot, name)),
          inUse: true,
        ),
      );
      continue;
    }
    // 回收时闸门不存在也要建一个来持：判死与删除期间不许有人挂持有锁。只看不删时
    // 没有闸门就不建（没有闸门 = 从没有人在这里认领过，或认领方已经走完了）。
    final RandomAccessFile? gate = files.gate != null || reclaim
        ? _tryLock(gatePath, create: reclaim)
        : null;
    final bool gateBusy = gate == null && (files.gate != null || reclaim);
    final List<String> holders = _holdersOf(sessionsRoot, name);
    bool closed = false;
    try {
      final bool inUse = gateBusy || _anyHolderAlive(holders);
      final List<String> paths = pathsWith(holders);
      out.add(
        ScratchSession(
          name: name,
          directory: directory,
          paths: paths,
          inUse: inUse,
        ),
      );
      if (inUse || !reclaim) continue;
      try {
        // 目录先删：删到一半失败时持有锁与闸门还在，下一轮照样认得出这是一个会话。
        for (final String path in paths) {
          if (path != gatePath) _deletePath(path);
        }
      } on FileSystemException catch (e) {
        failures?.add('$directory: $e');
        continue;
      }
      if (gate != null) {
        if (!Platform.isWindows) {
          // POSIX：持着锁 unlink，等在闸门上的人拿到锁后会发现路径上已不是它。
          _deletePath(gatePath);
        }
        gate.closeSync();
        closed = true;
        if (Platform.isWindows) {
          try {
            // Windows 不许删别人开着的文件：有人正等在闸门上就删不掉，留给它。
            _deletePath(gatePath);
          } on FileSystemException {
            // 见上。
          }
        }
      }
      reclaimed.add(directory);
    } finally {
      if (!closed) gate?.closeSync();
    }
  }
  return out;
}

/// 列出 [scratchRoot] 下的全部会话并判定各自是否还在用。同步 IO，调用方放后台。
///
/// - 本进程的会话：在用（**不**去试自己的持有锁，见 [_processHolds]）；
/// - 别的会话：此刻有人在它的闸门里，或者它有哪把持有锁还被持着，就是在用；否则持有
///   它的进程（或那几个 isolate）都已经不在了。
///
/// [only] 非 null 时只看这几个名字的会话（别的连锁都不去试）。
List<ScratchSession> scratchSessionsSync(
  Directory scratchRoot, {
  Set<String>? only,
}) => _surveySessions(scratchRoot, only: only);

/// 回收 [scratchRoot] 下**已经没人持有**的会话，返回回收掉的会话目录；删不掉的（文件
/// 被杀毒软件占着等）进 [failures]，留给下一次。判死与删除都在会话的闸门里做：期间
/// 本进程之外谁也挂不上新的持有锁。[only] 非 null 时只回收这几个名字的（存储页删某
/// 一条：删之前在闸门里重新判一次死活）。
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
