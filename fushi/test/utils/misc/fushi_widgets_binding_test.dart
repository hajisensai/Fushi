import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fushi/src/diagnostics/fushi_binding.dart';
import 'package:fushi/src/utils/components/glass/fushi_menu_finger.dart';

/// 集成测试 / widget 测试先建自己的 binding 再调 `app.main()`：主入口的
/// [FushiWidgetsFlutterBinding.ensureInitialized] 必须沿用它，不能再构造第二个 binding
/// （BindingBase 断言失败 → 主入口中止、不 runApp → app_smoke 90 秒等不到 Scaffold）。
void main() {
  final TestWidgetsFlutterBinding testBinding =
      TestWidgetsFlutterBinding.ensureInitialized();

  test('已有 binding 时沿用它，不构造第二个', () {
    final WidgetsBinding binding =
        FushiWidgetsFlutterBinding.ensureInitialized();
    expect(identical(binding, testBinding), isTrue);
    expect(binding, isNot(isA<FushiWidgetsFlutterBinding>()));
    // 再调一次仍是同一个（幂等）。
    expect(
      identical(FushiWidgetsFlutterBinding.ensureInitialized(), testBinding),
      isTrue,
    );
  });

  test('主、副引擎的 binding 都给按住滑选供手指', () {
    // 一个 isolate 只能有一个 binding，这里不能真建：按构造器的返回类型判。
    // 少混一个，按住仍能开菜单，但滑不到选项。
    expect(
      FushiWidgetsFlutterBinding.new,
      isA<FushiHeldFingerBinding Function()>(),
    );
    expect(
      FushiSecondaryWidgetsFlutterBinding.new,
      isA<FushiHeldFingerBinding Function()>(),
    );
  });
}
