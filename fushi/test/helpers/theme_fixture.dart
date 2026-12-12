import 'package:fushi/src/models/theme_notifier.dart';

/// 只喂几行固定偏好的主题测试夹具。
///
/// 生产代码里没有「不装载、直接把几行塞进连接缓存」的口（`PrefsCore.seedRows` 在 lib 里
/// 的引用由 lint `fushi_preferences_via_prefs_core` 钉死为 0）；测试要一个只带这几行的
/// 主题，就在这里并入连接缓存（没提到的键不动）再跑载入期的归一。
extension ThemeNotifierFixture on ThemeNotifier {
  void loadFromPrefsSnapshot(Map<String, String> snapshot) {
    prefsCoreForTesting.seedRows(snapshot);
    onPreferencesLoaded();
  }
}
