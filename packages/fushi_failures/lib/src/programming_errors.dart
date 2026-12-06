/// 编程错误的声明类型：抛它的地方断言「走到这里是本进程的代码写错了」，不是运行期状态。
///
/// 背景（BUG-5657）：接得住「没装载」的错误边界 2026-11-30 起收窄成 `on Exception`——编程
/// 错误（`Error`）不再被吞，落到未处理异常报告。这样一来 `Error` 的两种用法必须分开：
///
/// * **运行期失败**（库不可用、对端没回、文件 / 网络 / 源数据不合预期）该是领域 `Exception`，
///   边界接住、给用户错误态；
/// * **编程错误**（不变式被破坏、生命周期误用、参数违约）该穿过边界，不被吞成默认值。
///
/// `StateError` / `ArgumentError` 两边都有人用，名字表达不了是哪一种，所以 fushi_lints 的
/// `fushi_boundary_failures_are_exceptions` 把它们一律当运行期失败（下游可达就计数）；确属编程
/// 错误的改抛下面两个类型，规则按类型（声明库 + 类名）认它们是编程错误。它们分别继承
/// `StateError` / `ArgumentError`，既有的 `on StateError` / `on ArgumentError` 处理照旧。
///
/// 只用于真正的编程错误：输入 / 环境 / 对端决定的失败一律抛领域 `Exception`。
library;

/// 本进程的不变式被破坏：生命周期误用（初始化路径之前取库）、走到按构造不可能的分支、内部
/// 数据结构自相矛盾。
final class InvariantError extends StateError {
  InvariantError(super.message);
}

/// 调用方违反了参数契约（长度、取值范围、互斥参数）。参数来自外部输入时不是违约，
/// 要在入口校验、抛领域 `Exception`。
final class ContractError extends ArgumentError {
  ContractError(super.message, [super.name]);

  ContractError.value(super.value, [super.name, super.message]) : super.value();
}
