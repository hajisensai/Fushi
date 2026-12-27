import 'package:fushi/app_main.dart';

/// iOS 的根库（`flutter build ios|ipa -t lib/main_ios.dart`；Runner 的构建阶段
/// `check_flutter_target.sh` 会拦下别的入口）。
///
/// 与 `main.dart` 的唯一区别是**不 import** `src/restricted/full/`：商店受限能力的实现因此
/// 不在 iOS 二进制里（App Store 2.5.19）。这里不许加任何受限实现的 import，守卫
/// `test/build/ios_import_graph_guard_test.dart` 从本文件遍历 import 图。
void main([List<String> args = const <String>[]]) {
  runFushiApp(args);
}
