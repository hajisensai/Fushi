/// 制卡去向选择的对话框（拍板台 pr5045a）与主进程前台界面的提问方。
///
/// 外观走公共组件 [showFushiChoiceDialog]（M3E 与 Cupertino / 玻璃两套都由它分支，动效也在
/// 它里面），本文件只组织三项文案与「此刻能不能问」的判断。
library;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/mining/mining_destination_chooser.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// 弹「这台设备的卡存到哪里」，返回选中的项；关掉返回 null。
Future<MiningDestinationOption?> showMiningDestinationChoiceDialog(
  BuildContext context,
) => showFushiChoiceDialog<MiningDestinationOption>(
  context: context,
  title: t.card_destination_choice_title,
  message: t.card_destination_choice_message,
  icon: FushiIcons.ankiCard,
  options: <FushiChoiceOption<MiningDestinationOption>>[
    FushiChoiceOption<MiningDestinationOption>(
      value: MiningDestinationOption.pairedHost,
      label: t.card_destination_paired_host_label,
      subtitle: t.card_destination_paired_host_subtitle,
      icon: FushiIcons.devices,
    ),
    FushiChoiceOption<MiningDestinationOption>(
      value: MiningDestinationOption.localAnki,
      label: t.card_destination_local_anki_label,
      subtitle: t.card_destination_local_anki_subtitle,
      icon: FushiIcons.ankiCard,
    ),
    FushiChoiceOption<MiningDestinationOption>(
      value: MiningDestinationOption.review,
      label: t.card_destination_review_label,
      subtitle: t.card_destination_review_subtitle,
      icon: FushiIcons.repeat,
    ),
  ],
);

/// 主进程前台界面的提问方：用 [navigatorKey] 的上下文弹 [showMiningDestinationChoiceDialog]。
///
/// app 不在前台（Android 原生悬浮窗、galgame 浮窗盖在游戏上、窗口最小化……）或根 navigator
/// 还没起来时不弹，回 [MiningDestinationUnasked]：用户看不见的对话框只会让制卡卡住。选了
/// 「本机 Anki」再提示一句去哪里配置。
MiningDestinationAsker miningDestinationAskerFor(
  GlobalKey<NavigatorState> navigatorKey,
) => () async {
  final AppLifecycleState? lifecycle = WidgetsBinding.instance.lifecycleState;
  if (lifecycle != null && lifecycle != AppLifecycleState.resumed) {
    return const MiningDestinationUnasked();
  }
  final BuildContext? context = navigatorKey.currentContext;
  if (context == null || !context.mounted) {
    return const MiningDestinationUnasked();
  }
  final MiningDestinationOption? picked =
      await showMiningDestinationChoiceDialog(context);
  if (picked == null) return const MiningDestinationDismissed();
  if (picked == MiningDestinationOption.localAnki) {
    FushiToast.show(msg: t.card_destination_local_anki_hint);
  }
  return MiningDestinationPicked(picked);
};
