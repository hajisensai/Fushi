import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:fushi/src/shortcuts/context_menu_trigger.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';

/// 装好平台默认键的快捷键注册表（[platform] 缺省取 [defaultTargetPlatform]）。
FushiShortcutRegistry defaultShortcutRegistry([TargetPlatform? platform]) =>
    FushiShortcutRegistry()..loadDefaults(platform ?? defaultTargetPlatform);

/// 组件测试的快捷键宿主：app 根部 `wrapWithGlobalNavigation` 恒挂
/// [ShortcutBindingScope]，直接挂卡片 / 页面的测试也得挂（BUG-5644：宿主缺席就抛，
/// 不再回落硬绑右键 / 平台默认键）。
Widget withShortcutScope(
  Widget child, {
  FushiShortcutRegistry? registry,
  TargetPlatform? platform,
}) => ShortcutBindingScope(
  registry: registry ?? defaultShortcutRegistry(platform),
  child: child,
);
