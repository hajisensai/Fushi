import 'ledger.dart';

/// `fushi_exit_code_from_table` 的账。规则说明见
/// `lib/src/rules/exit_code_from_table.dart`。
///
/// 2026-12-02 迁入（取代 `fushi_cli/test/cli_output_convention_guard_test.dart` 里按正则追
/// 写法的「伪造退出码」判据）时盘点：作用域内没有存量，没有豁免。
abstract final class ExitCodeFromTable {
  static const String ruleName = 'fushi_exit_code_from_table';

  /// 运行期类型检查把别的值认成 [exitCodeType]：`as` / `is`（提升）、模式里的类型
  /// （`ExitCode c`、`ExitCode()`、`ExitCode _`、`x as ExitCode`）、`on ExitCode` catch 子句。
  /// 检查的类型里任何一层含 [exitCodeType] 都算（`as List<ExitCode>`、经 typedef 别名）。
  static const String typeTest = 'type_test';

  /// 泛型实例化（显式写出或推断得出）把类型形参定成含 [exitCodeType] 的类型，而被调方
  /// 声明的值形参里这个类型形参一处都不当值出现：交出来的 [exitCodeType] 值不是从
  /// [exitCodeType] 类型的入参来的，只能是被调方内部未检查地转过去的（`List<ExitCode>.from`、
  /// `cast<ExitCode>()`、`Set.castFrom<int, ExitCode>`、`whereType<ExitCode>()`、
  /// `T id<T>(Object? x) => x as T` 的 `id<ExitCode>(70)` 与推断出的 `id(70)`）。
  static const String uncheckedInstantiation = 'unchecked_instantiation';

  /// 作用域内未检查地转成类型形参：运行期类型检查落在类型形参上（`x as T`、`x is T`、`T t`
  /// 模式……），或把类型形参交给不收它当值的泛型（`cast<T>()`、`List<T>.from`、
  /// `castFrom<_, T>`、`whereType<T>()`）。调用方把 T 定成 [exitCodeType] 就是一次伪造。
  /// 这条在声明处管，不论调用方怎么实例化（签名里另收 `T seed` 当幌子也一样）。
  static const String typeParameterTest = 'type_parameter_test';

  /// 绕过表直接给进程设退出码：`dart:io` 的 `exit(…)` / `exitCode = …` 的值静态类型不是
  /// [exitCodeType]（`exit(3)`、`exitCode = code.value`）。
  static const String processExit = 'process_exit';

  /// 退出码类型：`package:fushi_cli/src/cli_output.dart` 里构造函数私有的 extension type。
  static const String exitCodeLibrary = 'package:fushi_cli/src/cli_output.dart';
  static const String exitCodeType = 'ExitCode';

  static const List<Allowance> exemptions = <Allowance>[
    // ALLOWANCES-BEGIN
    // ALLOWANCES-END
  ];

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    // 全部 CLI 包（带 bin/、经 cli_output.dart 出退出码的包）的 lib/ 与 bin/。新的 CLI 包
    // 要在这里加上：`fushi_cli/test/cli_output_convention_guard_test.dart` 按「带 bin/ 且
    // import 了 cli_output.dart」盘点，漏登记就红。
    scope: <String>[
      'packages/fushi_cli/bin/',
      'packages/fushi_cli/lib/',
      'packages/fushi_server/bin/',
      'packages/fushi_server/lib/',
    ],
    kinds: <String>{
      typeTest,
      uncheckedInstantiation,
      typeParameterTest,
      processExit,
    },
    allowances: exemptions,
  );
}
