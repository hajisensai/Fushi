/// Fushi 专属临时根（架构重构 D5）。
///
/// 临时文件以前由各处直接调 [Directory.systemTemp] 落盘。桌面的系统临时目录是全系统
/// 共享的（`%TEMP%` / `/tmp` / `$TMPDIR`），于是「哪些是 Fushi 的」无从分辨：存储页的
/// 缓存统计在桌面只能恒为 0，清理只能靠名字白名单。现在所有临时文件都落在
/// [scratchRootDirectory] 之下：
///
/// - **桌面**（Windows / Linux / macOS）：系统临时目录下的独占子目录
///   `fushi_scratch`（Linux 上 `/tmp` 是多用户共享的，目录名带用户名后缀，别的用户建
///   的同名目录本用户写不进去）。里面的东西全是 Fushi 的。
/// - **移动端**（iOS / Android）：系统临时目录本身。它已经在 app 沙盒里（iOS
///   `<沙盒>/tmp`、Android `code_cache`），由系统托管，不另套一层。
/// - **测试根**（`FUSHI_TEST_ROOT`）：`<测试根>/temp`，与 app 的临时根同一个目录。
///
/// 这里只用 `dart:io` 与进程环境，**同步、任何 isolate 里结果一致**：后台 isolate 里的
/// 解包 / 转码不需要宿主先装配任何东西。
///
/// 本文件是全仓唯一允许出现 `Directory.systemTemp` 的地方（analyzer 规则
/// `fushi_platform_dirs_via_app_paths`）。三个入口：
///
/// - [createScratchTemp] / [createScratchTempSync]：一次性工作目录（名字带随机后缀，
///   用完自己删）。
/// - `appScratchDirectory(purpose)`（fushi_engine `engine_paths.dart`）：名字固定的
///   临时目录，[purpose] 是登记过的存储区域。
/// - [systemTempRootDirectory]：操作系统的临时目录本身，只给「落点由外部约定」的调用方
///   （原生侧按 `GetTempPath` 落盘的文件、清扫旧版本留在共享临时目录里的残留）。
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
/// `GetTempPath` 自己拼路径落盘的文件，以及清扫旧版本直接建在这里的残留。Fushi 自己
/// 决定落点的临时文件一律走 [createScratchTemp] / `appScratchDirectory`。调用点由
/// `fushi/test/storage/scratch_root_guard_test.dart` 逐个登记。
Directory systemTempRootDirectory() => Directory.systemTemp;

/// [platformIsDesktop] 的平台上专属临时根相对系统临时目录的位置；null = 就是系统临时
/// 目录本身（移动端）。纯函数，供测试逐平台核对。
String? scratchRootDirectoryNameFor({
  required bool isDesktop,
  required bool isLinux,
  required Map<String, String> environment,
}) {
  if (!isDesktop) return null;
  if (!isLinux) return kScratchRootDirectoryName;
  final String user = _sanitizeUserName(
    environment['USER'] ?? environment['LOGNAME'] ?? '',
  );
  return user.isEmpty
      ? kScratchRootDirectoryName
      : '$kScratchRootDirectoryName-$user';
}

String _sanitizeUserName(String raw) =>
    raw.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');

String _resolveScratchRootPath() {
  final Directory? override = debugScratchRootOverride;
  if (override != null) return override.path;
  final String? testRoot = fushiTestRootPath();
  if (testRoot != null) return p.join(testRoot, kTestRootTempDirectoryName);
  final String? name = scratchRootDirectoryNameFor(
    isDesktop: Platform.isWindows || Platform.isLinux || Platform.isMacOS,
    isLinux: Platform.isLinux,
    environment: Platform.environment,
  );
  final String systemTemp = Directory.systemTemp.path;
  return name == null ? systemTemp : p.join(systemTemp, name);
}

/// Fushi 专属临时根（见库注释），保证存在。同步、任何 isolate 里结果一致。
Directory scratchRootDirectory() {
  final Directory root = Directory(_resolveScratchRootPath());
  // 每次都看一眼：系统清理 / 用户「清除缓存」可能在会话中途把它删掉。
  if (!root.existsSync()) root.createSync(recursive: true);
  return root;
}

/// 在专属临时根下建一个一次性工作目录（名字 = [prefix] + 随机后缀）。调用方用完自己删。
Future<Directory> createScratchTemp(String prefix) =>
    scratchRootDirectory().createTemp(prefix);

/// [createScratchTemp] 的同步版。
Directory createScratchTempSync(String prefix) =>
    scratchRootDirectory().createTempSync(prefix);

/// 桌面端旧版本直接建在共享临时目录里的固定名目录现在在哪：
/// [legacyRoots]（操作系统临时目录、`path_provider` 的临时目录）下名字在 [names] 里的
/// 直接子项。专属临时根自己（及它里面的东西）不算。
///
/// 只认带 `fushi` / `hibiki` 字样的名字：共享目录里叫 `import_staging` 这类通用名字的
/// 可能是别的程序的东西，宁可留着不删。
List<Directory> legacySharedTempLeftovers({
  required Iterable<Directory> legacyRoots,
  required Iterable<String> names,
  required Directory scratchRoot,
}) {
  final String scratch = p.canonicalize(scratchRoot.path);
  final Set<String> seen = <String>{};
  final List<Directory> out = <Directory>[];
  for (final Directory root in legacyRoots) {
    final String rootPath = p.canonicalize(root.path);
    // 专属临时根就是这个目录（移动端 / 测试根）：里面的同名目录是现役的，不是残留。
    if (rootPath == scratch) continue;
    for (final String name in names) {
      final String lower = name.toLowerCase();
      if (!lower.contains('fushi') && !lower.contains('hibiki')) continue;
      final String path = p.join(rootPath, name);
      if (path == scratch || !seen.add(path)) continue;
      final Directory dir = Directory(path);
      if (dir.existsSync()) out.add(dir);
    }
  }
  return out;
}
