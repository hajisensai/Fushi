/// 「制卡到已配对设备」在这台设备上能不能起作用：开关显隐与制卡转发共用的唯一判据（#4911）。
///
/// 开关只在互联模块可见、互联开着、本机不是互联主机时才有意义（主机自己就是落卡端）。
/// 以前显隐（`buildMineToServerItems`）看这三条，制卡去向只看存着的开关值：设置同步把手机
/// 上的 true 带到当主机的电脑上，电脑的卡全往外转、报「连不上互联服务端」，开关却藏着关不掉。
/// 现在显隐与生效读同一个 [mineToServerApplies]，看不见的开关不会起作用。
library;

import 'package:fushi/src/models/module_id.dart' show ModuleVisibility;
import 'package:fushi/src/models/module_registry.dart'
    show isSettingsDestinationVisible;
import 'package:fushi/src/models/preferences_repository.dart'
    show PreferencesRepository;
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

/// 这台设备此刻是否该显示、并让「制卡到已配对设备」生效。互联开关与主机开关从偏好缓存
/// 同步读（`SyncRepository` 经库写入时缓存同一批更新，不会读到旧值）。
bool mineToServerApplies(
  ModuleVisibility modules,
  PreferencesRepository prefs,
) => mineToServerAppliesFor(
  interconnectModuleVisible: isSettingsDestinationVisible(
    SettingsDestinationId.interconnect,
    modules,
  ),
  interconnectEnabled: prefs.interconnectEnabledCached,
  serverEnabled: prefs.interconnectServerEnabledCached,
);

/// 制卡此刻是否真的转发给已配对主机：开关开着、且判据成立。制卡去向、查重来源、ctl
/// 一律读它，不读 [PreferencesRepository.mineToServerSwitch]。
bool mineToServerForwards(
  ModuleVisibility modules,
  PreferencesRepository prefs,
) => prefs.mineToServerSwitch && mineToServerApplies(modules, prefs);
