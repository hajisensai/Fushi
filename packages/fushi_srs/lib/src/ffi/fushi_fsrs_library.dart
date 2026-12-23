import 'dart:ffi';

import 'package:fushi_ffi_view/native_library.dart';

import 'fushi_fsrs_bindings.dart';

export 'package:fushi_ffi_view/native_library.dart'
    show NativeLibraryUnavailableError;

/// 环境变量：显式指定原生库绝对路径（测试 / harness / 手工部署）。
const String kFushiFsrsLibEnv = 'FUSHI_FSRS_LIB';

/// 环境变量：设成 `0` 时调试构建 / 测试宿主不去找带 ID 审计的库（见 [kFushiFsrsIdAuditDir]），用随包 / 普通
/// prebuilt 那份——对着大库测性能、或要对照发布行为时用。CI 设 `1` 是另一回事：那里的库本身就是带审计编的，
/// 金丝雀测试据此断言审计开着。
const String kFushiFsrsIdAuditEnv = 'FUSHI_FSRS_ID_AUDIT';

/// 带 ID 审计（cargo feature `id_audit`，native/fushi_fsrs/src/store/ids.rs `audit`）的本机库所在的子目录：
/// `native/fushi_fsrs/prebuilt/<平台>/id_audit/<库名>`，由本机的备库脚本编出（tool/native_libs.ps1——Windows
/// 测试 worker 也走它——与 tool/bootstrap.sh；Mac / Linux 测试 worker 不编）。Dart 原生 SQL 漏写 `srs_id(?)` 在
/// 普通构建里只是静默查不到行，在这份库里那条语句直接报 `id audit: …`。它**不随包**：各平台的打包（CMake /
/// Xcode / Gradle）只认上一级目录里的普通库，发布流水线也不编它。
const String kFushiFsrsIdAuditDir = 'id_audit';

/// Dart 绑定期望的 C ABI 版本，与 native/fushi_fsrs/src/lib.rs 的 `ABI_VERSION` 一致。
/// 不一致的库不加载（请求 / 响应形状可能已变，不猜着调），按加载失败报错。
const int kFushiFsrsAbiVersion = 17;

/// fushi_fsrs 原生库的 spec（登记表 `native/crates.json`；加载规则见 [NativeLibraryLoader]）。
///
/// fushi_fsrs 是**硬依赖**（每个平台 `required: always`），五个平台 app 与无头服务端都随包，排程 / 复习库 /
/// ID 派生都没有 Dart 回退；加载失败抛 [NativeLibraryUnavailableError]。调试构建 / 测试宿主优先加载
/// [kFushiFsrsIdAuditDir] 下带 ID 审计的那份（[NativeDebugVariant]）。
const NativeLibrarySpec kFushiFsrsSpec = NativeLibrarySpec.rust(
  name: 'fushi_fsrs',
  envVar: kFushiFsrsLibEnv,
  abiSymbol: 'ffsrs_abi_version',
  abiVersion: kFushiFsrsAbiVersion,
  check: _checkBindings,
  debugVariant: NativeDebugVariant(
    dir: kFushiFsrsIdAuditDir,
    optOutEnv: kFushiFsrsIdAuditEnv,
  ),
);

/// 符号表能整份构造（缺符号抛 [ArgumentError]，加载器记成这个候选的失败原因）。
String? _checkBindings(DynamicLibrary lib) {
  FushiFsrsBindings(lib);
  return null;
}

/// 已加载的 fushi_fsrs 原生库（fsrs-rs 的 C ABI）。加载经 [NativeLibraryLoader]。
class FushiFsrs {
  FushiFsrs._(LoadedNativeLibrary loaded)
    : bindings = FushiFsrsBindings(loaded.library),
      libraryPath = loaded.path;

  /// 底层 FFI 绑定（高级封装之外的逃生口）。
  final FushiFsrsBindings bindings;

  /// 实际加载的路径；按系统搜索路径裸名加载时为裸名，iOS 进程内静态链接时为 null。后台 isolate 把它交给
  /// [load] 取回同一份库（[FushiFsrs] 不持有 `DynamicLibrary`，可随闭包发进 `Isolate.run`）。
  final String? libraryPath;

  /// 加载的是不是 [kFushiFsrsIdAuditDir] 下那份带 ID 审计的库（按路径判；`FUSHI_FSRS_LIB` 显式指到别处的
  /// 审计构建不算，那种情况由调用方自己知道）。
  bool get isIdAuditVariant => isIdAuditVariantPath(libraryPath);

  /// [path] 是不是落在 [kFushiFsrsIdAuditDir] 目录里的库文件。
  static bool isIdAuditVariantPath(String? path) =>
      NativeLibraryLoader.isVariantPath(path, kFushiFsrsSpec.debugVariant!);

  /// 某个域的绑定 lookup 失败时抛的统一错误（库比绑定旧）。
  NativeLibraryUnavailableError missingSymbols(String domain, Object error) =>
      kFushiFsrsSpec.missingSymbols(libraryPath, domain, error);

  static FushiFsrs? _default;

  /// 按默认规则加载一次并缓存；失败抛 [NativeLibraryUnavailableError]（之后每次访问都抛同一个）。
  static FushiFsrs get instance =>
      _default ??= FushiFsrs._(NativeLibraryLoader.instance(kFushiFsrsSpec));

  /// 加载原生库（[libraryPath] 显式给了就只试这一个：测试、harness、后台 isolate 取回主 isolate 那一份）；
  /// 失败抛 [NativeLibraryUnavailableError]。
  static FushiFsrs load({String? libraryPath}) => FushiFsrs._(
    NativeLibraryLoader.load(kFushiFsrsSpec, libraryPath: libraryPath),
  );
}
