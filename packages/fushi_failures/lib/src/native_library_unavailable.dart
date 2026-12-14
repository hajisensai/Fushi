/// 原生库加载失败的唯一类型。
library;

/// 第一方原生库（`native/fushi_*` 产出的动态库、随包的原生模块）加载失败：文件不在 / 打不开、
/// ABI 不符、缺符号。
///
/// 原生库是硬依赖（根 CLAUDE.md「Rust 胖核心」：搬进原生的子系统删掉 Dart 版、不留回退），
/// 走到这里说明部署坏了（构建漏了库、架构不符、库比绑定旧），不是「这台机器没有这个功能」的
/// 运行期状态。所以它是 [Error] 不是 [Exception]：调用方不该把它当业务失败吞掉重试，它带库名与
/// 逐个候选的失败原因落到初始化失败屏 / 未处理异常报告。
///
/// 所有第一方库共用这一个类型：加载层（fushi_ffi_view 的 `NativeLibraryLoader`）构造它并再导出，
/// 各库不再派生自己的加载失败子类型。声明在本包而不在 fushi_ffi_view，是因为 fushi_lints 的
/// `fushi_boundary_failures_are_exceptions` 按**这个类型**（声明库 + 类名）认「原生库加载失败」
/// 是编程错误白名单里的一类，不按类名后缀：运行期状态起名带 `Unavailable` 很自然
/// （`SrsUnavailableException`），按名字认会让它们绕过守卫。
final class NativeLibraryUnavailableError extends Error {
  NativeLibraryUnavailableError(
    this.library,
    this.message, {
    this.attempts = const <String>[],
    this.hint,
  });

  /// 登记表里的库名（`NativeLibrarySpec.name`）。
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
