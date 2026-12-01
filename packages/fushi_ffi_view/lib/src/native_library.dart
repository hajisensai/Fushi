import 'dart:ffi';
import 'dart:io';

import 'native_call.dart';

/// 一个第一方原生库（Rust crate 或 C/C++ 模块）在 Dart 侧的唯一描述：叫什么、去哪找、
/// 怎么核对它是这份绑定要的那个版本。各绑定包只写一个 `const` 的 spec，加载一律经
/// [NativeLibraryLoader]（守卫 `fushi/test/build/native_library_loader_guard_test.dart`：
/// 第一方库的 `DynamicLibrary.open/process` 只许出现在本文件）。
///
/// 字段与登记表 `native/crates.json` 对应（同一个守卫逐项核对）：[name] = crate 名，[envVar] =
/// `<CRATE>_LIB`，[windows] / [macos] / [linux] / [android] = 各平台 `artifact`，[abiSymbol] =
/// `abi_symbol`，[required] = 各平台 `required` 是不是 `always` / `release`（不是 `optional`）。
final class NativeLibrarySpec {
  /// 通用形态（C/C++ 模块的产物名不按 Rust 的 `lib<name>` 规则）。
  const NativeLibrarySpec({
    required this.name,
    required this.envVar,
    required this.windows,
    required this.macos,
    required this.linux,
    required this.android,
    this.iosLinked = true,
    this.abiSymbol,
    this.abiVersion,
    this.commonSymbols = const <String>[],
    this.check,
    this.exportsPrefix,
    this.required = true,
    this.debugVariant,
    this.preloadSiblingsOnWindows = false,
    this.buildHint,
  }) : assert(
         (abiSymbol == null) == (abiVersion == null),
         'abiSymbol 与 abiVersion 要么都给要么都不给',
       );

  /// Rust crate：产物名按 cargo 的 cdylib 规则派生（`<name>.dll` / `lib<name>.dylib` / `lib<name>.so`），
  /// iOS 链进伞形静态库。
  const NativeLibrarySpec.rust({
    required this.name,
    required this.envVar,
    required String this.abiSymbol,
    required int this.abiVersion,
    this.commonSymbols = const <String>[],
    this.check,
    this.exportsPrefix,
    this.debugVariant,
  }) : windows = '$name.dll',
       macos = 'lib$name.dylib',
       linux = 'lib$name.so',
       android = 'lib$name.so',
       iosLinked = true,
       required = true,
       preloadSiblingsOnWindows = false,
       buildHint =
           'build it with native/$name/build_*.{ps1,sh} (tool/native_libs.ps1 / tool/bootstrap.sh run them)';

  /// 登记表里的名字（`native/<name>/prebuilt/<平台>/` 是测试宿主找主机测试库的目录）。
  final String name;

  /// 显式指定库文件绝对路径的环境变量（测试 / harness / 手工部署）。
  final String envVar;

  /// 各平台产物文件名；null = 该平台没有这个库。
  final String? windows;
  final String? macos;
  final String? linux;
  final String? android;

  /// iOS 是不是静态链进主二进制（`native/fushi_ios_umbrella` 或 Xcode 工程）：是就从
  /// `DynamicLibrary.process()` 取符号，否则该平台没有这个库。
  final bool iosLinked;

  /// ABI 握手：导出的版本函数（`int32_t <sym>(void)`）与绑定期望的版本。
  final String? abiSymbol;
  final int? abiVersion;

  /// 加载时必须查得到的公共符号（`<p>_free_bytes` 等）；缺了这个候选就不算可用。
  final List<String> commonSymbols;

  /// 额外核对（例如 ffigen 绑定表能否整份构造）：返回 null = 可用，否则是原因。
  final String? Function(DynamicLibrary library)? check;

  /// 接了 `fushi_ffi_core::ffi_exports!` 的 Rust crate 的导出前缀（`ffc` / `fcorp` / `ffm`）：加载器按它查齐
  /// `<p>_free_bytes` / `<p>_free_string` / `<p>_last_error`，[LoadedNativeLibrary.nativeCalls] 按它构造
  /// [NativeCalls]。没接的库为 null。
  final String? exportsPrefix;

  /// 加载时必须查得到的全部公共符号：[commonSymbols] 加上 [exportsPrefix] 派生的三个。
  List<String> get requiredSymbols => <String>[
    ...commonSymbols,
    if (exportsPrefix case final String prefix)
      ...NativeCalls.commonSymbolsOf(prefix),
  ];

  /// 硬依赖：加载失败只能抛 [NativeLibraryUnavailableError]，不能走 [NativeLibraryLoader.tryLoad]。
  final bool required;

  /// 调试构建 / 测试宿主优先加载的变体（fushi_fsrs 的 ID 审计库）。
  final NativeDebugVariant? debugVariant;

  /// Windows 上按绝对路径加载前先把同目录的依赖 DLL 预载进进程（`LoadLibrary` 不把目标 DLL 的目录
  /// 算进依赖搜索路径；打包后依赖在 exe 旁没有这个问题，独立产物目录 / harness 会 126）。
  final bool preloadSiblingsOnWindows;

  /// 错误信息末尾的构建提示。
  final String? buildHint;

  /// 当前平台的产物文件名；该平台没有这个库时为 null。
  String? get fileName => fileNameFor(Platform.operatingSystem);

  /// [os]（`Platform.operatingSystem` 的取值）上的产物文件名。
  String? fileNameFor(String os) => switch (os) {
    'windows' => windows,
    'macos' => macos,
    'linux' => linux,
    'android' => android,
    // iOS 不按文件名加载；给个名字只为报错可读。
    'ios' => iosLinked ? (macos ?? name) : null,
    _ => null,
  };

  /// 从 [path]（null = iOS 进程内静态链接）加载的这个库缺 [domain] 那组符号时抛的统一错误：库比绑定旧。
  /// 不持有 `DynamicLibrary` 的句柄类型（要随闭包发进 `Isolate.run`）用它；持有的用
  /// [LoadedNativeLibrary.missingSymbols]。
  NativeLibraryUnavailableError missingSymbols(
    String? path,
    String domain,
    Object error,
  ) => NativeLibraryUnavailableError(
    name,
    '$name at ${path ?? '<process>'} lacks the $domain symbols '
    '(library older than the Dart bindings?): $error',
    hint: buildHint,
  );

  @override
  String toString() => 'NativeLibrarySpec($name)';
}

/// 调试构建与测试宿主优先加载的库变体：`native/<crate>/prebuilt/<平台>/<dir>/<文件名>`。它不随包，
/// 发布 / profile 构建不找；环境变量 [optOutEnv] 设成 `0` 时也不找。
final class NativeDebugVariant {
  const NativeDebugVariant({required this.dir, required this.optOutEnv});

  final String dir;
  final String optOutEnv;
}

/// 第一方原生库加载失败（文件不在 / 打不开 / ABI 不符 / 缺符号）。
///
/// 硬依赖的库走到这里说明部署坏了（构建漏了库、架构不符、库比绑定旧），所以带库名与逐个候选的
/// 失败原因抛出，而不是返回 null 让功能悄悄失效。是 [Error] 而不是 [Exception]：调用方不该把部署
/// 缺陷当业务失败吞掉重试。所有第一方库共用这一个类型。
final class NativeLibraryUnavailableError extends Error {
  NativeLibraryUnavailableError(
    this.library,
    this.message, {
    this.attempts = const <String>[],
    this.hint,
  });

  /// 登记表里的库名（[NativeLibrarySpec.name]）。
  final String library;

  final String message;

  /// 逐个候选路径的失败原因。
  final List<String> attempts;

  /// 怎么补上这个库。
  final String? hint;

  @override
  String toString() {
    final StringBuffer out = StringBuffer(
      'NativeLibraryUnavailableError($library): $message',
    );
    for (final String attempt in attempts) {
      out.write('\n  - $attempt');
    }
    if (hint != null) out.write('\n  ($hint)');
    return out.toString();
  }
}

/// 加载成功的第一方原生库。
final class LoadedNativeLibrary {
  LoadedNativeLibrary._(this.spec, this.library, this.path);

  final NativeLibrarySpec spec;

  /// 底层动态库（绑定用它 lookup 自己的符号）。
  final DynamicLibrary library;

  /// 实际加载的路径；按系统搜索路径裸名加载时为裸名，iOS 进程内静态链接时为 null。后台 isolate
  /// 把它交给 [NativeLibraryLoader.load] 的 `libraryPath` 取回同一份库（`DynamicLibrary` 不能跨
  /// isolate 发送；对已加载的库再 open 只加引用计数）。
  final String? path;

  /// 库里是否导出了 [symbol]。
  bool providesSymbol(String symbol) => library.providesSymbol(symbol);

  /// 某个域的绑定 lookup 失败时抛的统一错误。
  NativeLibraryUnavailableError missingSymbols(String domain, Object error) =>
      spec.missingSymbols(path, domain, error);

  /// 这个库的公共导出与返回码判定（[NativeLibrarySpec.exportsPrefix] 的三个符号加载期已查齐）。
  NativeCalls nativeCalls() {
    final String? prefix = spec.exportsPrefix;
    if (prefix == null) {
      throw StateError(
        '${spec.name} does not use fushi_ffi_core::ffi_exports!',
      );
    }
    return NativeCalls(library, prefix);
  }
}

/// 一次加载的结果：成功时 [library]，失败时 [error]（恰有一个非空）。
typedef _Outcome = ({
  LoadedNativeLibrary? library,
  NativeLibraryUnavailableError? error,
});

_Outcome _failure(NativeLibraryUnavailableError error) =>
    (library: null, error: error);

/// 第一方原生库的唯一加载器：候选路径、iOS 进程内符号、ABI 握手、逐候选失败原因、按 isolate 缓存。
abstract final class NativeLibraryLoader {
  static final Map<String, LoadedNativeLibrary> _loaded =
      <String, LoadedNativeLibrary>{};
  static final Map<String, NativeLibraryUnavailableError> _failed =
      <String, NativeLibraryUnavailableError>{};

  /// 按默认规则加载一次并在本 isolate 缓存；失败抛 [NativeLibraryUnavailableError]（之后每次都抛
  /// 同一个）。
  static LoadedNativeLibrary instance(NativeLibrarySpec spec) {
    final LoadedNativeLibrary? loaded = _loaded[spec.name];
    if (loaded != null) return loaded;
    final NativeLibraryUnavailableError? failed = _failed[spec.name];
    if (failed != null) throw failed;
    try {
      return _loaded[spec.name] = load(spec);
    } on NativeLibraryUnavailableError catch (e) {
      _failed[spec.name] = e;
      rethrow;
    }
  }

  /// 可选库（[NativeLibrarySpec.required] 为 false）的入口：加载不了返回 null。硬依赖调它是编程
  /// 错误（抛 [StateError]）——哪个库能降级由 spec 决定，不由调用方挑。
  static LoadedNativeLibrary? tryLoad(
    NativeLibrarySpec spec, {
    String? libraryPath,
  }) {
    if (spec.required) {
      throw StateError(
        '${spec.name} is a hard dependency; load it with NativeLibraryLoader.load',
      );
    }
    return _open(spec, libraryPath: libraryPath).library;
  }

  /// 按 [candidates] 顺序加载；全部失败抛 [NativeLibraryUnavailableError]，带每个候选的失败原因。
  ///
  /// 显式给了 [libraryPath] 时**只试这一个**：调用方点名要某个文件（测试、harness、后台 isolate
  /// 取回主 isolate 那一份），那个文件不能用就该报错，而不是悄悄换成系统里别的副本。其余参数仅供
  /// 测试覆盖定位输入。
  static LoadedNativeLibrary load(
    NativeLibrarySpec spec, {
    String? libraryPath,
    Map<String, String>? environment,
    String? executablePath,
    String? currentDirectory,
    bool? debugBuild,
  }) {
    final _Outcome outcome = _open(
      spec,
      libraryPath: libraryPath,
      environment: environment,
      executablePath: executablePath,
      currentDirectory: currentDirectory,
      debugBuild: debugBuild,
    );
    final NativeLibraryUnavailableError? error = outcome.error;
    if (error != null) throw error;
    return outcome.library!;
  }

  /// [load] 与 [tryLoad] 共用的加载过程：失败作为值返回（不抛），由入口决定抛还是给 null。
  static _Outcome _open(
    NativeLibrarySpec spec, {
    String? libraryPath,
    Map<String, String>? environment,
    String? executablePath,
    String? currentDirectory,
    bool? debugBuild,
  }) {
    final bool explicit = libraryPath != null && libraryPath.isNotEmpty;
    if (Platform.isIOS && !explicit) {
      if (!spec.iosLinked) {
        return _failure(
          NativeLibraryUnavailableError(
            spec.name,
            '${spec.name} is not built for iOS',
          ),
        );
      }
      final DynamicLibrary process = DynamicLibrary.process();
      final String? error = _validate(spec, process);
      if (error != null) {
        return _failure(
          NativeLibraryUnavailableError(
            spec.name,
            '${spec.name} is not linked into this iOS binary: $error',
            hint: spec.buildHint,
          ),
        );
      }
      return (library: LoadedNativeLibrary._(spec, process, null), error: null);
    }
    final String? fileName = spec.fileName;
    if (fileName == null && !explicit) {
      return _failure(
        NativeLibraryUnavailableError(
          spec.name,
          '${spec.name} is not built for ${Platform.operatingSystem}',
        ),
      );
    }
    final List<String> list = explicit
        ? <String>[libraryPath]
        : candidates(
            spec,
            environment: environment,
            executablePath: executablePath,
            currentDirectory: currentDirectory,
            debugBuild: debugBuild,
          );
    final List<String> attempts = <String>[];
    for (final String candidate in list) {
      final bool bare = isBareName(candidate);
      if (!bare && !File(candidate).existsSync()) {
        attempts.add('$candidate: not found');
        continue;
      }
      if (!bare && spec.preloadSiblingsOnWindows && Platform.isWindows) {
        _preloadSiblings(candidate);
      }
      final DynamicLibrary lib;
      try {
        lib = DynamicLibrary.open(candidate);
      } on ArgumentError catch (e) {
        attempts.add('$candidate: cannot open (${e.message})');
        continue;
      }
      final String? error = _validate(spec, lib);
      if (error != null) {
        attempts.add('$candidate: $error');
        continue;
      }
      return (
        library: LoadedNativeLibrary._(spec, lib, candidate),
        error: null,
      );
    }
    return _failure(
      NativeLibraryUnavailableError(
        spec.name,
        'cannot load ${fileName ?? spec.name}',
        attempts: attempts,
        hint:
            '${spec.buildHint ?? 'build native/${spec.name}'}, '
            'or set ${spec.envVar} to its absolute path',
      ),
    );
  }

  /// 候选路径，按优先级：
  /// 1. 环境变量 [NativeLibrarySpec.envVar]；
  /// 2. 仅调试构建且没被关掉：[NativeLibrarySpec.debugVariant]（测试宿主从 [currentDirectory]、调试 app
  ///    从可执行文件目录向上找本仓 prebuilt）；
  /// 3. 可执行文件同级（Windows / Linux 桌面包）；
  /// 4. `<exe 目录>/lib/<名>`（Linux 桌面 bundle：runner 的 RUNPATH 管不到 Flutter 引擎发起的 dlopen）；
  /// 5. `<exe 目录>/../Frameworks/<名>`（macOS 包：dyld 对叶名 dlopen 不保证走 rpath）；
  /// 6. `<exe 目录>/../lib/<名>`（无头服务端 `dart build cli` bundle）；
  /// 7. 仅测试宿主（[isTestHost]）：从 [currentDirectory] 向上、到仓库根为止找到的
  ///    `native/<name>/prebuilt/<平台>/<名>`；
  /// 8. 裸名（系统搜索路径：Android APK native lib 目录、Windows exe 目录等）。
  ///
  /// 没有「当前目录」候选：正式 app 与服务端从启动目录加载同名库就是 DLL 投毒面。
  static List<String> candidates(
    NativeLibrarySpec spec, {
    Map<String, String>? environment,
    String? executablePath,
    String? currentDirectory,
    bool? debugBuild,
  }) {
    final String? name = spec.fileName;
    if (name == null) return const <String>[];
    final Map<String, String> env = environment ?? Platform.environment;
    final String exe = executablePath ?? Platform.resolvedExecutable;
    final String binDir = File(exe).parent.path;
    final String? fromEnv = env[spec.envVar]?.trim();
    final bool testHost = isTestHost(exe);
    final String cwd = currentDirectory ?? Directory.current.path;
    final NativeDebugVariant? variant = spec.debugVariant;
    final String? audited =
        variant != null &&
            (debugBuild ?? isDebugBuild) &&
            env[variant.optOutEnv] != '0'
        ? _findRepoPrebuilt(
            testHost ? cwd : binDir,
            spec.name,
            name,
            variant: variant.dir,
          )
        : null;
    final String? prebuilt = testHost
        ? _findRepoPrebuilt(cwd, spec.name, name)
        : null;
    final List<String> out = <String>[
      if (fromEnv != null && fromEnv.isNotEmpty) fromEnv,
      if (audited != null) audited,
      ...bundleCandidates(name, executablePath: exe),
      if (prebuilt != null) prebuilt,
      name,
    ];
    // 去重保序（环境变量可能就指向随包位置）。
    final Set<String> seen = <String>{};
    return <String>[
      for (final String c in out)
        if (seen.add(c)) c,
    ];
  }

  /// 随包位置（[candidates] 的 3～6 项，都是绝对路径）：可执行文件同级、Linux `<exe 目录>/lib/`、
  /// macOS `<exe 目录>/../Frameworks/`、无头服务端 `<exe 目录>/../lib/`。第三方随包库（onnxruntime）
  /// 的定位也只用这几处，同样没有「当前目录」。
  static List<String> bundleCandidates(
    String fileName, {
    String? executablePath,
  }) {
    final String exe = executablePath ?? Platform.resolvedExecutable;
    final String binDir = File(exe).parent.path;
    final String sep = Platform.pathSeparator;
    final String name = fileName;
    return <String>[
      '$binDir$sep$name',
      if (Platform.isLinux) '$binDir${sep}lib$sep$name',
      if (Platform.isMacOS)
        File('$binDir$sep..${sep}Frameworks$sep$name').absolute.path,
      File('$binDir$sep..${sep}lib$sep$name').absolute.path,
    ];
  }

  /// [bundleCandidates] 里第一个存在的文件；都不在返回 null。
  static String? locateBundled(String fileName, {String? executablePath}) {
    for (final String c in bundleCandidates(
      fileName,
      executablePath: executablePath,
    )) {
      if (File(c).existsSync()) return c;
    }
    return null;
  }

  /// 进程是不是测试宿主（`dart test` / `dart run` / `flutter test`）。只有它才去仓库里找 prebuilt：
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

  /// 本进程是不是调试构建（断言开着：`flutter run` 的 debug 模式、`dart test` / `flutter test`）。
  static bool get isDebugBuild {
    bool on = false;
    assert(() {
      on = true;
      return true;
    }());
    return on;
  }

  /// [candidate] 是不是裸库名（交给系统搜索路径）。
  static bool isBareName(String candidate) =>
      !candidate.contains('/') && !candidate.contains(Platform.pathSeparator);

  /// [path] 是不是落在 [variant] 目录里的库文件（`.../<variant>/<文件名>`）。
  static bool isVariantPath(String? path, NativeDebugVariant variant) {
    if (path == null) return false;
    final List<String> parts = path.split(RegExp(r'[\\/]'));
    return parts.length >= 2 && parts[parts.length - 2] == variant.dir;
  }

  /// 本仓构建脚本的产物子目录（`native/<crate>/prebuilt/<它>/`）；无对应时 null。
  static String? prebuiltPlatformDir() {
    if (Platform.isWindows) return 'windows-x64';
    if (Platform.isMacOS) return 'macos';
    if (Platform.isLinux) return 'linux-x64';
    return null;
  }

  /// 从 [start] 向上找本仓的 `native/<crate>/prebuilt/<平台>/[<variant>/]<fileName>`。层数上限按最深的
  /// 调试产物算（macOS 的 `fushi/build/macos/Build/Products/Debug/Fushi.app/Contents/MacOS` 离仓库根
  /// 9 层）；到仓库根（`.git` 存在，worktree 里它是文件）为止：本仓 worktree 嵌在主 checkout 里，再往上
  /// 找会悄悄加载主 checkout 用别的分支编出的库，掩盖「本 worktree 缺库」。
  static String? _findRepoPrebuilt(
    String start,
    String crate,
    String fileName, {
    String? variant,
  }) {
    final String? platformDir = prebuiltPlatformDir();
    if (platformDir == null) return null;
    final String sep = Platform.pathSeparator;
    final String leaf = variant == null ? fileName : '$variant$sep$fileName';
    Directory dir = Directory(start).absolute;
    for (int depth = 0; depth < 12; depth++) {
      final File candidate = File(
        '${dir.path}${sep}native$sep$crate${sep}prebuilt'
        '$sep$platformDir$sep$leaf',
      );
      if (candidate.existsSync()) return candidate.path;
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

  /// 库可用返回 null；否则返回原因（ABI 不符 / 缺公共符号 / [NativeLibrarySpec.check] 不过）。
  static String? _validate(NativeLibrarySpec spec, DynamicLibrary lib) {
    final String? abiSymbol = spec.abiSymbol;
    if (abiSymbol != null) {
      if (!lib.providesSymbol(abiSymbol)) return 'missing $abiSymbol';
      final int version = lib.lookupFunction<Int32 Function(), int Function()>(
        abiSymbol,
      )();
      if (version != spec.abiVersion) {
        return 'ABI version $version, bindings expect ${spec.abiVersion}';
      }
    }
    for (final String symbol in spec.requiredSymbols) {
      if (!lib.providesSymbol(symbol)) return 'missing symbol $symbol';
    }
    final String? Function(DynamicLibrary)? check = spec.check;
    if (check != null) {
      try {
        return check(lib);
      } on ArgumentError catch (e) {
        return 'missing symbols (${e.message})';
      }
    }
    return null;
  }

  /// 把 [libraryPath] 同目录里的其余 DLL 预载进进程；依赖间有先后（libssl 依赖 libcrypto），用
  /// 「有进展就再来一轮」消序。预载失败的（依赖未就绪或无关库）不算错：目标库自己的加载结果才算。
  static void _preloadSiblings(String libraryPath) {
    final Directory dir = File(libraryPath).parent;
    if (!dir.existsSync()) return;
    final String target = libraryPath.replaceAll('\\', '/').split('/').last;
    List<String> pending = dir
        .listSync()
        .whereType<File>()
        .map((File f) => f.path)
        .where((String path) {
          final String name = path.replaceAll('\\', '/').split('/').last;
          return name.toLowerCase().endsWith('.dll') && name != target;
        })
        .toList();
    bool progressed = true;
    while (progressed && pending.isNotEmpty) {
      progressed = false;
      final List<String> failed = <String>[];
      for (final String path in pending) {
        try {
          DynamicLibrary.open(path);
          progressed = true;
        } on ArgumentError {
          failed.add(path);
        }
      }
      pending = failed;
    }
  }
}
