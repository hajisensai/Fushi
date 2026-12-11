/// 设置项「显不显示」与「运行时生效不生效」的单一判据（拍板台
/// review-setting-visible-vs-effective，起因 #5045 / BUG-5970）。
///
/// 以前一个设置的显隐写在 schema 的 `visible:` 闭包里，运行时读存着的原值，两套判据各写各的：
/// 开关因为「互联没开 / 本机是主机 / 模块关着」被藏起来以后，存着的值照样起作用，用户看不见
/// 也关不掉（`mine_to_server` 跟着设置同步到当主机的电脑上，电脑的卡全往外转）。
///
/// 现在这类判据写成一个 [SettingApplicability]：
/// - schema 行 / 分组用 `applicability:` 声明它，显隐由它派生（再叠纯展示用的 `visible:`）；
/// - 运行时一律经 [SettingApplicability.effective] 读生效值，判据不成立就按「不起作用」的值。
///
/// 两边读的是同一个对象，「藏起来还在生效」写不出来。守卫
/// `test/settings/setting_applicability_guard_test.dart` 盯两件事：每个判据都同时接到了显隐与
/// 运行时；schema 里按设备角色 / 模块可见性直接写 `visible:` 的存量只减不增。
///
/// 只收**设备事实**（模块开没开、互联角色、本机能力）。「这个偏好只在另一个设置是某值时才有
/// 意义」（翻页动画只在翻页模式）不在这里：运行时本来就只在那种设置组合下读它，两边天然一致，
/// 用 `enabled:` 置灰即可。
library;

import 'package:fushi/src/models/module_id.dart' show ModuleVisibility;
import 'package:fushi/src/models/preferences_repository.dart'
    show PreferencesRepository;

/// 判据读的输入：只放能**同步**读到、设置页与运行时拿到的是同一份的生效状态。
final class SettingApplicabilityInputs {
  /// 构造输入。
  const SettingApplicabilityInputs({
    required this.modules,
    required this.prefs,
  });

  /// 功能模块可见性（`AppModel.moduleVisibility`）。
  final ModuleVisibility modules;

  /// 偏好缓存（`SyncRepository` 经库写入时同批更新，同步读不到旧值）。
  final PreferencesRepository prefs;
}

/// 一项设置在这台设备上此刻起不起作用。
final class SettingApplicability {
  /// [id] 是诊断用的稳定名字；[appliesWhen] 是判据本体。
  const SettingApplicability({required this.id, required this.appliesWhen});

  /// 诊断 / 守卫报告里用的名字。
  final String id;

  /// 判据本体：返回 false = 这项设置在这台设备上此刻不起作用，也不显示。
  final bool Function(SettingApplicabilityInputs inputs) appliesWhen;

  /// 这项设置此刻是否起作用（显隐也读它）。
  bool applies(SettingApplicabilityInputs inputs) => appliesWhen(inputs);

  /// 运行时读的生效值：判据成立取存着的 [stored]，不成立一律是 [inert]（「不起作用」时的值）。
  T effective<T>(
    SettingApplicabilityInputs inputs, {
    required T stored,
    required T inert,
  }) => applies(inputs) ? stored : inert;

  @override
  String toString() => 'SettingApplicability($id)';
}
