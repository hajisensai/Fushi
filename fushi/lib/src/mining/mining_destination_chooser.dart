/// 制卡去向选择（拍板台 pr5045a）：没有本机 Anki 的互联 client 第一次制卡时，让用户在
/// 「交给已配对设备 / 本机 Anki / Fushi 复习」里选一个并记住。
///
/// - 数据模型：偏好 `mining_destination_choice` 的显式三态
///   （`PreferencesRepository.miningDestinationChoice`），由唯一的去向解析
///   [resolveMiningDestination] 消费，待选时解析成 [ChoicePendingDestination]；
/// - 在哪问：本机制卡链最外层的去向选择层（`MiningDestinationChoiceAnkiRepository`）调
///   [MiningDestinationChooser.chooseForMining]，所有制卡入口共用这一处；
/// - 能不能弹窗：只有主进程的前台界面能问（[MiningDestinationChooser.asker] 由 `main.dart`
///   用根 navigator 注册，此刻不在前台就回 [MiningDestinationUnasked]）；操作目录 / CLI /
///   AI 调用器 / 互联对端的路由调用（[CtlCall.current]）一律不问。问不了时记
///   [MiningDestinationChoiceState.promptDue]，这张卡由去向选择层冻结进待发队列的「待定去向」
///   （不丢卡，拍板台 pr5205b）；下次 app 回到前台由 [MiningDestinationChooser.promptIfDue]
///   主动问，选完队列放行那些卡。
library;

import 'dart:async';

import 'package:fushi_cli/fushi_cli.dart' show CtlCall;
import 'package:fushi_engine/mining/mining_destination.dart';
import 'package:fushi_engine/srs/srs_mining_target.dart' show SrsMiningTarget;

import 'package:fushi/src/anki/mining_destination_choice_anki_repository.dart'
    show MiningDestinationChoiceOutcome;
import 'package:fushi/src/platform/platform_services.dart';
import 'package:fushi/src/models/module_id.dart'
    show ModuleId, ModuleVisibility;
import 'package:fushi/src/models/preferences_repository.dart'
    show PreferencesRepository;
import 'package:fushi/src/utils/misc/error_log_service.dart'
    show ErrorLogService;

/// 去向选择里的三个选项。
enum MiningDestinationOption {
  /// 交给已配对的主机（「制卡到已配对设备」）。
  pairedHost,

  /// 本机 Anki（AnkiDroid / AnkiConnect / AnkiMobile，要用户自己去装、去配）。
  localAnki,

  /// 这台设备上的 Fushi 复习。
  review,
}

/// 问一次的回答。
sealed class MiningDestinationAnswer {
  const MiningDestinationAnswer();
}

/// 用户选了 [option]。
final class MiningDestinationPicked extends MiningDestinationAnswer {
  const MiningDestinationPicked(this.option);

  final MiningDestinationOption option;
}

/// 弹了窗，用户关掉了。
final class MiningDestinationDismissed extends MiningDestinationAnswer {
  const MiningDestinationDismissed();
}

/// 此刻没有能弹窗的前台界面，没问。
final class MiningDestinationUnasked extends MiningDestinationAnswer {
  const MiningDestinationUnasked();
}

/// 去向选择要从宿主读写的几样东西（AppModel 实现）：此刻的落点、探本机 Anki、复习模块开关。
///
/// 窄接口而不是整个 AppModel：本文件被制卡链（`anki_view_model`）import，直接读 AppModel 会把
/// 它连进 lib/ 的大 import 环（import_cycle_guard_test）。
abstract interface class MiningDestinationHost {
  /// 本机制卡此刻落到哪里。
  MiningDestination get miningDestination;

  /// 探本机 Anki 用的平台服务。
  PlatformServices get platformServices;

  /// 各模块此刻开没开。
  ModuleVisibility get moduleVisibility;

  /// 打开 / 关掉 [module]。
  Future<void> setModuleEnabled(ModuleId module, bool value);
}

/// 问用户去向的 UI（`main.dart` 注册）。
typedef MiningDestinationAsker = Future<MiningDestinationAnswer> Function();

/// 进程级的去向选择协调：同一时刻只问一次，并发 / 批量的制卡共用同一个答案。
final class MiningDestinationChooser {
  MiningDestinationChooser._();

  static final MiningDestinationChooser instance = MiningDestinationChooser._();

  /// 主进程前台界面的提问方；null = 这个进程没有能弹窗的 UI（`:popup`、无头宿主、启动早期）。
  MiningDestinationAsker? asker;

  Future<MiningDestinationAnswer>? _asking;

  /// 去向选择层在本机没有 Anki 时调：问用户并把选择写进 [prefs]（本机的偏好仓库）。
  Future<MiningDestinationChoiceOutcome> chooseForMining(
    MiningDestinationHost app,
    PreferencesRepository prefs,
  ) async {
    final MiningDestinationAnswer answer = CtlCall.current != null
        ? const MiningDestinationUnasked()
        : await _ask();
    switch (answer) {
      case MiningDestinationPicked(:final MiningDestinationOption option):
        await applyMiningDestinationOption(app, prefs, option);
        return MiningDestinationChoiceOutcome.chosen;
      case MiningDestinationDismissed():
        return MiningDestinationChoiceOutcome.dismissed;
      case MiningDestinationUnasked():
        if (prefs.miningDestinationChoice ==
            MiningDestinationChoiceState.unchosen) {
          await prefs.setMiningDestinationChoice(
            MiningDestinationChoiceState.promptDue,
          );
        }
        return MiningDestinationChoiceOutcome.cannotAsk;
    }
  }

  /// app 回到前台 / 初始化完成后调：之前有制卡因为问不了被拦下
  /// （[ChoicePendingDestination.promptDue]）就主动问一次（这次没有卡要落）。
  ///
  /// 这期间装好了本机 Anki 就不问，退回普通的待选：下次制卡照常先探测本机 Anki。用户关掉
  /// 提醒同样退回普通的待选，不在每次回前台时纠缠，下次制卡再问。
  Future<void> promptIfDue(
    MiningDestinationHost app,
    PreferencesRepository prefs,
  ) async {
    final MiningDestination destination = app.miningDestination;
    if (destination is! ChoicePendingDestination || !destination.promptDue) {
      return;
    }
    if (_asking != null || asker == null) return;
    if (await _localAnkiPresent(app)) {
      await prefs.setMiningDestinationChoice(
        MiningDestinationChoiceState.unchosen,
      );
      return;
    }
    switch (await _ask()) {
      case MiningDestinationPicked(:final MiningDestinationOption option):
        await applyMiningDestinationOption(app, prefs, option);
      case MiningDestinationDismissed():
        await prefs.setMiningDestinationChoice(
          MiningDestinationChoiceState.unchosen,
        );
      case MiningDestinationUnasked():
        break;
    }
  }

  Future<MiningDestinationAnswer> _ask() {
    final MiningDestinationAsker? ask = asker;
    if (ask == null) {
      return Future<MiningDestinationAnswer>.value(
        const MiningDestinationUnasked(),
      );
    }
    return _asking ??= ask().whenComplete(() => _asking = null);
  }

  static Future<bool> _localAnkiPresent(MiningDestinationHost app) async {
    try {
      return await app.platformServices
          .createAnkiRepository()
          .probeLocalAnkiPresent();
    } on Exception catch (e, st) {
      // 判断不了就照常问：问是用户看得见的结果，不会把卡送进连不上的后端。
      ErrorLogService.instance.log('MiningDestinationChooser.probe', e, st);
      return false;
    }
  }
}

/// 把 [option] 写进去向偏好并记「选过」。只动这个选项需要的键，而且**只写设备本地键**
/// （拍板台 pr5205a）——问的是「这台设备的卡存到哪里」，答案的作用域与「选过」标记一致，不落进
/// 作品会话那层、不随 Profile / 设置同步出境：
/// - 交给已配对设备：打开「制卡到已配对设备」；
/// - 本机 Anki：这台设备的本机落卡目标 = Anki（`PreferencesRepository.deviceMiningTarget`）；
/// - Fushi 复习：复习模块没开就打开，这台设备的本机落卡目标 = 复习。
///
/// 之后在设置里改的还是同一份值：「制卡到已配对设备」开关，以及挖词目标那一行
/// （`PreferencesRepository.setSrsMiningTarget` 在定过本机落卡目标的设备上改的就是它）。
/// 守卫：`mining_destination_choice_test.dart`「选择只写设备本地键」。
Future<void> applyMiningDestinationOption(
  MiningDestinationHost app,
  PreferencesRepository prefs,
  MiningDestinationOption option,
) async {
  switch (option) {
    case MiningDestinationOption.pairedHost:
      await prefs.setMineToServer(true);
      await prefs.setMiningDestinationChoice(
        MiningDestinationChoiceState.chosen,
      );
    case MiningDestinationOption.localAnki:
      await prefs.setDeviceMiningTarget(SrsMiningTarget.anki);
    case MiningDestinationOption.review:
      if (!app.moduleVisibility.isEnabled(ModuleId.srs)) {
        await app.setModuleEnabled(ModuleId.srs, true);
      }
      await prefs.setDeviceMiningTarget(SrsMiningTarget.srs);
  }
}
