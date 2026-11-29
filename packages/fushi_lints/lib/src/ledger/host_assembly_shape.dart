import 'ledger.dart';

/// `fushi_host_assembly_shape` 的账。规则说明见 `lib/src/rules/host_assembly_shape.dart`。
///
/// 迁入时（2026-11-29，架构重构 A4 第二轮返修）全仓没有存量违规：账是空的，也只许一直空着——
/// 「可以不给」的依赖只有 `HostSlot` 一种写法，不留豁免口。
abstract final class HostAssemblyShapes {
  static const String ruleName = 'fushi_host_assembly_shape';

  /// 参数可省略（命名参数没写 `required`，或 `[可选位置参数]`）。
  static const String optionalParameter = 'optional_parameter';

  /// 参数类型可空（含 `this.x` / `super.x` 取到的字段类型）。
  static const String nullableParameter = 'nullable_parameter';

  /// 参数带缺省值。
  static const String defaultValue = 'default_value';

  /// 工厂构造器（「只给用得到的」入口）。
  static const String factoryConstructor = 'factory_constructor';

  /// 公开的非 final 实例字段（构造之后谁都能改的钩子）。
  static const String publicMutableField = 'public_mutable_field';

  /// 公开的可空实例字段。
  static const String publicNullableField = 'public_nullable_field';

  /// 公开的实例 setter。
  static const String publicSetter = 'public_setter';

  /// 构造器收 `HostSlot` 却没标 `@hostAssembly` 的类：装配类不靠人记得加标记。
  static const String unmarkedAssembly = 'unmarked_assembly';

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    // 两个宿主与引擎的生产代码（测试夹具在 test/ 下，不归它管）。
    scope: <String>[
      'packages/fushi_engine/lib/',
      'packages/fushi_server/lib/',
      'fushi/lib/',
    ],
    kinds: <String>{
      optionalParameter,
      nullableParameter,
      defaultValue,
      factoryConstructor,
      publicMutableField,
      publicNullableField,
      publicSetter,
      unmarkedAssembly,
    },
    allowances: <Allowance>[],
  );
}
