/// 原生库加载失败的公共基类型。
library;

/// 原生库（`native/fushi_*` 产出的动态库、随包的原生模块）加载失败：文件缺失 / 损坏、缺符号、
/// ABI 不符。
///
/// 原生库是硬依赖（根 CLAUDE.md「Rust 胖核心」：搬进原生的子系统删掉 Dart 版、不留回退），
/// 走到这里说明部署坏了，不是「这台机器没有这个功能」的运行期状态。所以它是 [Error] 不是
/// [Exception]：调用方不该把它当业务失败吞掉重试，它落到初始化失败屏 / 未处理异常报告。
///
/// 各原生库自己的加载失败类型一律继承它（`FushiComputeUnavailableError` 等）。fushi_lints 的
/// `fushi_boundary_failures_are_exceptions` 按**这个类型**（声明库 + 类名）认「原生库加载失败」
/// 是编程错误白名单里的一类，不按类名后缀：运行期状态起名带 `Unavailable` 很自然
/// （`SrsUnavailableException`），按名字认会让它们绕过守卫。
abstract class NativeLibraryUnavailableError extends Error {
  NativeLibraryUnavailableError();
}
