/// 「制卡到已配对设备」在这台设备上能不能起作用：开关显隐与制卡转发共用的唯一判据（#4911）。
///
/// 开关只在本机是互联 client（互联模块可见、互联开着、有已配对的 host）时才有意义——转发
/// 的落点就是那台 host。以前显隐（`buildMineToServerItems`）看「本机不是主机」，制卡去向只看
/// 存着的开关值：设置同步把手机上的 true 带到当主机的电脑上，电脑的卡全往外转、报「连不上
/// 互联服务端」，开关却藏着关不掉。现在它就是互联 client 角色的判据
/// （[kInterconnectClientApplicability]，`interconnect_role.dart`）：主机与 client 可并存
/// （拍板台 review-interconnect-role-single-source 选 B），一台只当主机、没配过别的 host 的
/// 电脑不是 client，存着的开关不起作用；它若也连着别的 host，就照开关转发过去。
library;

import 'package:fushi/src/models/module_id.dart' show ModuleVisibility;
import 'package:fushi/src/models/preferences_repository.dart'
    show PreferencesRepository;
import 'package:fushi/src/settings/setting_applicability.dart';
import 'package:fushi/src/sync/interconnect_role.dart'
    show kInterconnectClientApplicability;

/// 「制卡到已配对设备」的生效判据（[SettingApplicability]）：开关与「保存到」两行用
/// `applicability:` 声明它，制卡转发经 [mineToServerForwards] 读同一个对象。判据本体就是互联
/// client 角色（[kInterconnectClientApplicability]），从偏好缓存同步读（`SyncRepository`
/// 经库写入时缓存同一批更新，不会读到旧值）。
final SettingApplicability kMineToServerApplicability = SettingApplicability(
  id: 'mine_to_server',
  appliesWhen: kInterconnectClientApplicability.applies,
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
