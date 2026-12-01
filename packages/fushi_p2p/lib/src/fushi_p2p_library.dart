import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:fushi_ffi_view/native_library_unavailable.dart';

import 'ffi/fushi_p2p_bindings.dart';

/// 环境变量：显式指定原生库绝对路径（测试 / harness / 手工部署）。
const String kFushiP2pLibEnv = 'FUSHI_P2P_LIB';

/// fushi_p2p 原生库加载失败（或缺符号）。
///
/// fushi_p2p 是**硬依赖**（native/crates.json：每个平台 `required: always`），五个平台 app 与
/// 无头服务端都随包。走到这里说明部署坏了（构建漏了库 / 架构不符 / 库比绑定旧），所以抛出带库名
/// 与逐个候选路径失败原因的异常，而不是把 P2P 判成「不可用」让功能悄悄消失。
///
/// 是 [Error] 而不是 [Exception]：这是部署缺陷，调用方不该把它当业务失败吞掉重试。
final class FushiP2pUnavailableError extends NativeLibraryUnavailableError {
  FushiP2pUnavailableError(this.message, [this.attempts = const <String>[]]);

  final String message;

  /// 逐个候选路径的失败原因。
  final List<String> attempts;

  @override
  String toString() {
    final StringBuffer out = StringBuffer('FushiP2pUnavailableError: $message');
    for (final String attempt in attempts) {
      out.write('\n  - $attempt');
    }
    out.write(
      '\n  (build it with native/fushi_p2p/build_*.{ps1,sh}, '
      'or set $kFushiP2pLibEnv to its absolute path)',
    );
    return out.toString();
  }
}

/// 已加载的 fushi_p2p 原生库。定位规则与 `FushiCompute` / `FushiFsrs` 一致。
class FushiP2p {
  FushiP2p._(this.bindings, this.libraryPath);

  /// 底层 FFI 绑定（高级封装之外的逃生口）。
  final FushiP2pBindings bindings;

  /// 实际加载的路径；按系统搜索路径裸名加载时为裸名，iOS 进程内静态链接时为 null。
  final String? libraryPath;

  static FushiP2p? _default;
  static FushiP2pUnavailableError? _defaultError;

  /// 按默认规则加载一次并缓存（见 [libraryCandidates]）；失败抛
  /// [FushiP2pUnavailableError]（之后每次访问都抛同一个）。
  static FushiP2p get instance {
    final FushiP2p? loaded = _default;
    if (loaded != null) return loaded;
    final FushiP2pUnavailableError? error = _defaultError;
    if (error != null) throw error;
    try {
      return _default = load();
    } on FushiP2pUnavailableError catch (e) {
      _defaultError = e;
      rethrow;
    }
  }

  /// 当前平台的裸库名。
  static String defaultLibraryName() {
    if (Platform.isWindows) return 'fushi_p2p.dll';
    if (Platform.isMacOS || Platform.isIOS) return 'libfushi_p2p.dylib';
    return 'libfushi_p2p.so';
  }

  /// 进程是不是测试宿主（`dart test` / `flutter test`）。只有它才去仓库里找 prebuilt：
  /// 正式 app 与服务端不能从当前目录的上级加载库（DLL 投毒面）。
  static bool isTestHost(String executablePath) {
    final String base = executablePath
        .split(RegExp(r'[\\/]'))
        .last
        .toLowerCase();
    return base == 'dart' ||
        base == 'dart.exe' ||
        base == 'flutter_tester' ||
        base == 'flutter_tester.exe';
  }

  /// 候选路径，按优先级：
  /// 1. 显式 [libraryPath]；
  /// 2. 环境变量 `FUSHI_P2P_LIB`；
  /// 3. 可执行文件同级（Windows / Linux 桌面包）；
  /// 4. `bin/../lib/<name>`（无头服务端 `dart build cli` bundle）；
  /// 5. 仅测试宿主（`dart` / `flutter_tester`，见 [isTestHost]）：从 [currentDirectory]
  ///    向上找到的本仓 `native/fushi_p2p/prebuilt/<平台>/<name>`（`tool/native_libs.ps1` /
  ///    `tool/bootstrap.sh` 按登记表编出的主机测试库）；
  /// 6. 裸名（系统搜索路径）。Android 从 APK 的 native lib 目录、macOS 从
  ///    `Contents/Frameworks`（Runner 的 `@executable_path/../Frameworks` rpath）、
  ///    Linux 桌面从 `bundle/lib/`（`$ORIGIN/lib`）加载都走这条。
  ///
  /// iOS 不走候选：静态库链进主二进制，见 [load]。
  static List<String> libraryCandidates({
    String? libraryPath,
    Map<String, String>? environment,
    String? executablePath,
    String? currentDirectory,
  }) {
    final String name = defaultLibraryName();
    final Map<String, String> env = environment ?? Platform.environment;
    final String exe = executablePath ?? Platform.resolvedExecutable;
    final String binDir = File(exe).parent.path;
    final String sep = Platform.pathSeparator;
    final String? fromEnv = env[kFushiP2pLibEnv];
    final String? prebuilt = isTestHost(exe)
        ? _findRepoPrebuilt(currentDirectory ?? Directory.current.path, name)
        : null;
    return <String>[
      if (libraryPath != null && libraryPath.isNotEmpty) libraryPath,
      if (fromEnv != null && fromEnv.isNotEmpty) fromEnv,
      '$binDir$sep$name',
      File('$binDir$sep..${sep}lib$sep$name').absolute.path,
      if (prebuilt != null) prebuilt,
      name,
    ];
  }

  static String? _findRepoPrebuilt(String start, String name) {
    final String? platformDir = Platform.isWindows
        ? 'windows-x64'
        : Platform.isMacOS
        ? 'macos'
        : Platform.isLinux
        ? 'linux-x64'
        : null;
    if (platformDir == null) return null;
    final String sep = Platform.pathSeparator;
    Directory dir = Directory(start).absolute;
    for (int depth = 0; depth < 8; depth++) {
      final File candidate = File(
        '${dir.path}${sep}native${sep}fushi_p2p${sep}prebuilt'
        '$sep$platformDir$sep$name',
      );
      if (candidate.existsSync()) return candidate.path;
      // 找到仓库根（worktree 的 `.git` 是文件）为止：本仓 worktree 嵌在主 checkout 里，
      // 再往上找会悄悄加载主 checkout 用别的分支编出的库，掩盖「本 worktree 缺库」。
      if (FileSystemEntity.typeSync('${dir.path}$sep.git') !=
          FileSystemEntityType.notFound) {
        break;
      }
      final Directory parent = dir.parent;
      if (parent.path == dir.path) break;
      dir = parent;
    }
    return null;
  }

  /// 按 [libraryCandidates] 顺序加载原生库；全部失败抛 [FushiP2pUnavailableError]，
  /// 带每个候选的失败原因。
  ///
  /// 显式给了 [libraryPath] 时**只试这一个**：调用方点名要某个文件，那个文件不能用就该报错，
  /// 而不是悄悄换成系统里别的副本。其余参数仅供测试覆盖定位输入。
  static FushiP2p load({
    String? libraryPath,
    Map<String, String>? environment,
    String? executablePath,
    String? currentDirectory,
  }) {
    if (Platform.isIOS && (libraryPath == null || libraryPath.isEmpty)) {
      // iOS 以静态库（native/fushi_ios_umbrella）链进主二进制。
      try {
        return FushiP2p._(FushiP2pBindings(DynamicLibrary.process()), null);
      } on ArgumentError catch (e) {
        throw FushiP2pUnavailableError(
          'fushi_p2p is not linked into this iOS binary '
          '(native/fushi_ios_umbrella): missing symbols (${e.message})',
        );
      }
    }
    final List<String> candidates =
        libraryPath != null && libraryPath.isNotEmpty
        ? <String>[libraryPath]
        : libraryCandidates(
            environment: environment,
            executablePath: executablePath,
            currentDirectory: currentDirectory,
          );
    final List<String> attempts = <String>[];
    for (final String candidate in candidates) {
      final bool isBareName =
          !candidate.contains('/') &&
          !candidate.contains(Platform.pathSeparator);
      if (!isBareName && !File(candidate).existsSync()) {
        attempts.add('$candidate: not found');
        continue;
      }
      final DynamicLibrary lib;
      try {
        lib = DynamicLibrary.open(candidate);
      } on ArgumentError catch (e) {
        // 打不开（架构不符 / 依赖缺失 / 系统路径没有）：记下原因，试下一个。
        attempts.add('$candidate: cannot open (${e.message})');
        continue;
      }
      try {
        return FushiP2p._(FushiP2pBindings(lib), candidate);
      } on ArgumentError catch (e) {
        // 缺符号：不是这个库 / 比绑定旧。
        attempts.add('$candidate: missing symbols (${e.message})');
        continue;
      }
    }
    throw FushiP2pUnavailableError(
      'cannot load ${defaultLibraryName()}',
      attempts,
    );
  }

  /// 原生库版本串。
  String version() => bindings.fp2p_version().cast<Utf8>().toDartString();
}
