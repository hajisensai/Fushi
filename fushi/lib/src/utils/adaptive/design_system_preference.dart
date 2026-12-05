import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/theme_notifier.dart' show ThemeNotifier;

/// 设计系统偏好（持久键 `design_system`）的唯一设置面：可选值、显示名与读写。
/// 外观设置里的分段行（`buildDesignSystemSelector`）与设置索引（AI / CLI 读写
/// `appearance.design_system`）都从这里派生，不各自抄一份取值表。
///
/// 只开放三档；早年的 cupertino / macos 等隐藏值由 [ThemeNotifier] 在读写边界
/// 归一成 auto，所以读到的值恒落在 [designSystemChoices] 里。
///
/// 读的是用户的**选择**（auto / material / glass），不是生效的皮肤——功能页要分
/// 两套设计系统走 `utils/components/fushi_skin.dart`，不读这里。
typedef DesignSystemChoice = ({String value, String label});

/// 设置页列出的设计系统选项（按显示顺序）。
List<DesignSystemChoice> designSystemChoices() => <DesignSystemChoice>[
  (value: 'auto', label: t.design_system_auto),
  (value: 'material', label: 'Material'),
  (value: 'glass', label: t.design_system_glass),
];

/// 当前持久化的设计系统选择（已归一，恒是 [designSystemChoices] 之一）。
String designSystemPreferenceOf(ThemeNotifier notifier) =>
    notifier.designSystem;

/// 写入设计系统选择（[ThemeNotifier] 负责归一与通知）。
Future<void> setDesignSystemPreference(ThemeNotifier notifier, String value) =>
    notifier.setDesignSystem(value);
