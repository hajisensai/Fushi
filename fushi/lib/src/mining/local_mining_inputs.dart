/// 本机制卡的解析输入：[MiningInputs] 默认构造器在 app 里唯一的调用处（拍板台 pr5045a）。
///
/// 「本机用户自己制卡落到哪」由 [resolveMiningDestination] 一处解析，它的输入里有三样要从
/// 偏好派生：「制卡到已配对设备」是否生效、这台设备是不是互联 client、制卡去向选过没有。
/// 以前转发判据在 AppModel、provider、小组件各拼一遍；现在一律经 [localMiningInputs]，
/// 守卫 `mining_destination_single_resolver_guard_test.dart` 钉住别处不许再调
/// `MiningInputs(...)`（替别处落卡的链路用 [MiningInputs.landingHere]）。
library;

import 'package:fushi_engine/mining/mining_destination.dart';
import 'package:fushi_engine/srs/srs_mining_target.dart' show SrsMiningTarget;

import 'package:fushi/src/models/module_id.dart' show ModuleVisibility;
import 'package:fushi/src/models/preferences_repository.dart'
    show PreferencesRepository;
import 'package:fushi/src/sync/mine_to_server_gate.dart'
    show mineToServerApplies, mineToServerForwards;
import 'package:fushi/src/sync/sync_repository.dart' show SyncRepository;

/// 本机制卡的 [MiningInputs]。[srsModuleEnabled] / [target] 由调用方按自己的来源给（Riverpod
/// 侧读 provider、AppModel 侧读自己的模块可见性与叠作品会话的挖词目标），其余从 [prefs] 派生。
MiningInputs localMiningInputs({
  required bool srsModuleEnabled,
  required SrsMiningTarget target,
  required ModuleVisibility modules,
  required PreferencesRepository prefs,
}) => MiningInputs(
  srsModuleEnabled: srsModuleEnabled,
  target: target,
  forwardToPairedHost: mineToServerForwards(modules, prefs),
  choice: prefs.miningDestinationChoice,
  pairedClient: mineToServerApplies(modules, prefs),
);

/// [localMiningInputs] 从偏好读的键（挖词目标与模块开关之外）。Riverpod 侧按键监听它们：
/// 互联开关与配对列表经 `SyncRepository` 直接写库，不走 AppModel 的变更通知。
const List<String> localMiningInputPrefKeys = <String>[
  PreferencesRepository.mineToServerKey,
  PreferencesRepository.miningDestinationChoiceKey,
  ...SyncRepository.interconnectRolePrefKeys,
];
