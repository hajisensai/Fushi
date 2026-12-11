/// 「制卡到已配对设备」在这台设备上能不能起作用：开关显隐与制卡转发共用的唯一判据（#4911）。
///
/// 开关只在互联模块可见、互联开着、本机不是互联主机时才有意义（主机自己就是落卡端）。
/// 以前显隐（`buildMineToServerItems`）看这三条，制卡去向只看存着的开关值：设置同步把手机
/// 上的 true 带到当主机的电脑上，电脑的卡全往外转、报「连不上互联服务端」，开关却藏着关不掉。
/// 现在显隐与生效读同一个 [kMineToServerApplicability]（`setting_applicability.dart` 的通用
/// 机制），看不见的开关不会起作用。
library;

import 'package:fushi/src/models/module_id.dart' show ModuleVisibility;
import 'package:fushi/src/models/module_registry.dart'
    show isSettingsDestinationVisible;
import 'package:fushi/src/models/preferences_repository.dart'
    show PreferencesRepository;
import 'package:fushi/src/settings/setting_applicability.dart';
import 'package:fushi/src/settings/settings_destination_id.dart'
    show SettingsDestinationId;

/// 判据本体（纯函数，便于穷举测试）。
bool mineToServerAppliesFor({
  required bool interconnectModuleVisible,
  required bool interconnectEnabled,
  required bool serverEnabled,
}) {
  final bool hostingInterconnect = serverEnabled && interconnectEnabled;
  return interconnectModuleVisible &&
      interconnectEnabled &&
      !hostingInterconnect;
}

/// 「制卡到已配对设备」的生效判据（[SettingApplicability]）：开关与「保存到」两行用
/// `applicability:` 声明它，制卡转发经 [mineToServerForwards] 读同一个对象。互联开关与主机
/// 开关从偏好缓存同步读（`SyncRepository` 经库写入时缓存同一批更新，不会读到旧值）。
final SettingApplicability kMineToServerApplicability = SettingApplicability(
  id: 'mine_to_server',
  appliesWhen: (SettingApplicabilityInputs inputs) => mineToServerAppliesFor(
    interconnectModuleVisible: isSettingsDestinationVisible(
      SettingsDestinationId.interconnect,
      inputs.modules,
    ),
    interconnectEnabled: inputs.prefs.interconnectEnabledCached,
    serverEnabled: inputs.prefs.interconnectServerEnabledCached,
  ),
);

/// 这台设备此刻是否该显示、并让「制卡到已配对设备」生效（[kMineToServerApplicability]）。
bool mineToServerApplies(
  ModuleVisibility modules,
  PreferencesRepository prefs,
) => kMineToServerApplicability.applies(
  SettingApplicabilityInputs(modules: modules, prefs: prefs),
);

/// 制卡此刻是否真的转发给已配对主机：开关开着、且判据成立。制卡去向、查重来源、ctl
/// 一律读它，不读 [PreferencesRepository.mineToServerSwitch]。
bool mineToServerForwards(
  ModuleVisibility modules,
  PreferencesRepository prefs,
) => kMineToServerApplicability.effective<bool>(
  SettingApplicabilityInputs(modules: modules, prefs: prefs),
  stored: prefs.mineToServerSwitch,
  inert: false,
);
