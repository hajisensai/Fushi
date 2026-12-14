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
///   [MiningDestinationChoiceState.promptDue]，这张卡返回可读错误、不保存；下次 app 回到前台
///   由 [MiningDestinationChooser.promptIfDue] 主动问。
library;

import 'dart:async';

import 'package:fushi_cli/fushi_cli.dart' show CtlCall;
import 'package:fushi_engine/mining/mining_destination.dart';
import 'package:fushi_engine/srs/srs_mining_target.dart' show SrsMiningTarget;

import 'package:fushi/src/anki/mining_destination_choice_anki_repository.dart'
    show MiningDestinationChoiceOutcome;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart' show ModuleId;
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

/// 问用户去向的 UI（`main.dart` 注册）。
typedef MiningDestinationAsker = Future<MiningDestinationAnswer> Function();

/// 进程级的去向选择协调：同一时刻只问一次，并发 / 批量的制卡共用同一个答案。
final class MiningDestinationChooser {
  MiningDestinationChooser._();

  static final MiningDestinationChooser instance = MiningDestinationChooser._();

  /// 主进程前台界面的提问方；null = 这个进程没有能弹窗的 UI（`:popup`、无头宿主、启动早期）。
  MiningDestinationAsker? asker;

  Future<MiningDestinationAnswer>? _asking;

  /// 去向选择层在本机没有 Anki 时调：问用户并把选择写进偏好。
  Future<MiningDestinationChoiceOutcome> chooseForMining(AppModel app) async {
    final MiningDestinationAnswer answer = CtlCall.current != null
        ? const MiningDestinationUnasked()
        : await _ask();
    switch (answer) {
      case MiningDestinationPicked(:final MiningDestinationOption option):
        await applyMiningDestinationOption(app, option);
        return MiningDestinationChoiceOutcome.chosen;
      case MiningDestinationDismissed():
        return MiningDestinationChoiceOutcome.dismissed;
      case MiningDestinationUnasked():
        final PreferencesRepository prefs = app.prefsRepo;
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
  Future<void> promptIfDue(AppModel app) async {
    final MiningDestination destination = app.miningDestination;
    if (destination is! ChoicePendingDestination || !destination.promptDue) {
      return;
    }
    if (_asking != null || asker == null) return;
    final PreferencesRepository prefs = app.prefsRepo;
    if (await _localAnkiPresent(app)) {
      await prefs.setMiningDestinationChoice(
        MiningDestinationChoiceState.unchosen,
      );
      return;
    }
    switch (await _ask()) {
      case MiningDestinationPicked(:final MiningDestinationOption option):
        await applyMiningDestinationOption(app, option);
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
    if (ask == null)
      return Future<MiningDestinationAnswer>.value(
        const MiningDestinationUnasked(),
      );
    return _asking ??= ask().whenComplete(() => _asking = null);
  }

  static Future<bool> _localAnkiPresent(AppModel app) async {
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

/// 把 [option] 写进去向偏好并记「选过」。只动这个选项需要的键：
/// - 交给已配对设备：打开「制卡到已配对设备」；
/// - 本机 Anki：挖词目标 = Anki；
/// - Fushi 复习：复习模块没开就打开，挖词目标 = 复习。
///
/// 写法与设置页同一组 setter（之后在设置里改的就是这些值）。
Future<void> applyMiningDestinationOption(
  AppModel app,
  MiningDestinationOption option,
) async {
  final PreferencesRepository prefs = app.prefsRepo;
  switch (option) {
    case MiningDestinationOption.pairedHost:
      await prefs.setMineToServer(true);
    case MiningDestinationOption.localAnki:
      await prefs.setSrsMiningTarget(SrsMiningTarget.anki);
    case MiningDestinationOption.review:
      if (!app.moduleVisibility.isEnabled(ModuleId.srs)) {
        await app.setModuleEnabled(ModuleId.srs, true);
      }
      await prefs.setSrsMiningTarget(SrsMiningTarget.srs);
  }
  await prefs.setMiningDestinationChoice(MiningDestinationChoiceState.chosen);
}
