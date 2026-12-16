/// 制卡此刻落到哪里：唯一的类型化答案（架构重构 K2，审计
/// `srs-dart-mining-anki/mining-destination-as-anki-decorator`）。
///
/// 此前「是不是发往复习」在 provider、AppModel、小组件、首页目标、弹窗、设置 schema
/// 里各手写一遍（`srsMiningTarget == srs` 的七八种写法），有的不看模块开关、有的不看
/// 「制卡到已配对设备」，和装饰链实际落卡去向对不上。现在只有 [resolveMiningDestination]
/// 一个解析函数，消费方读它的结果并按 sealed 分支 / 下面的 getter 判断；加一种目标只加一个
/// 分支，`switch` 在编译期逼出所有消费点。
///
/// 纯 Dart、无 Flutter 依赖：app 与 `fushi_server` 共用。
library;

import 'package:fushi_engine/srs/srs_mining_target.dart';

/// 制卡目标。四种互斥：本机 Anki 后端、本机 Fushi 复习、转发给已配对的互联主机，以及
/// 「这台互联 client 还没选过去向」（[ChoicePendingDestination]，拍板台 pr5045a）。
sealed class MiningDestination {
  const MiningDestination();

  /// 卡是否落进**本机**的 Fushi 复习（装饰链有复习层；「在 Anki 中打开」打开的是复习笔记；
  /// 只作用于 Anki 发送链路的设置不显示）。
  bool get landsInLocalReview => switch (this) {
    ReviewDestination() => true,
    AnkiDestination() || PairedHostDestination() => false,
    ChoicePendingDestination(:final MiningDestination fallback) =>
      fallback.landsInLocalReview,
  };

  /// 用户的复习数据在 Fushi 复习里（首页复习目标、小组件、伴屏读复习数的判据）。
  ///
  /// 转发给已配对设备时，卡落在主机（按主机的挖词目标 / 手机选的「保存到」），复习经复习
  /// 同步回到本机，所以这里沿用本机挖词目标给出的答案（[PairedHostDestination.reviewsInFushi]）。
  bool get reviewsInFushi => switch (this) {
    ReviewDestination() => true,
    AnkiDestination() => false,
    PairedHostDestination(:final bool reviewsInFushi) => reviewsInFushi,
    ChoicePendingDestination(:final MiningDestination fallback) =>
      fallback.reviewsInFushi,
  };
}

/// 本机 Anki 后端（AnkiConnect / AnkiDroid / AnkiMobile）。复习模块关着时恒为它——
/// 制卡链路与没有复习模块时逐字节一致。
final class AnkiDestination extends MiningDestination {
  const AnkiDestination();

  @override
  bool operator ==(Object other) => other is AnkiDestination;

  @override
  int get hashCode => (AnkiDestination).hashCode;

  @override
  String toString() => 'AnkiDestination';
}

/// 本机 Fushi 复习（复习模块开着且挖词目标 = Fushi 复习）。落进哪个牌组 / 笔记类型由
/// [SrsMiningDestination] 偏好每次制卡现读，不在这里固化。
final class ReviewDestination extends MiningDestination {
  const ReviewDestination();

  @override
  bool operator ==(Object other) => other is ReviewDestination;

  @override
  int get hashCode => (ReviewDestination).hashCode;

  @override
  String toString() => 'ReviewDestination';
}

/// 「制卡到已配对设备」开着：制卡与查重都转发给互联主机，落进主机的 Anki 还是复习由主机
/// 的挖词目标 / 手机选的「保存到」决定（§4.8），本机挖词目标不决定落卡去向。
final class PairedHostDestination extends MiningDestination {
  const PairedHostDestination({required this.reviewsInFushi});

  /// 本机挖词目标给出的「复习在 Fushi 复习里」（见 [MiningDestination.reviewsInFushi]）。
  @override
  final bool reviewsInFushi;

  @override
  bool operator ==(Object other) =>
      other is PairedHostDestination && other.reviewsInFushi == reviewsInFushi;

  @override
  int get hashCode => Object.hash(PairedHostDestination, reviewsInFushi);

  @override
  String toString() => 'PairedHostDestination(reviewsInFushi: $reviewsInFushi)';
}

/// 这台互联 client 还没选过制卡去向（拍板台 pr5045a）：首次制卡时由 app 让用户在「交给已配对
/// 主机 / 本机 Anki / Fushi 复习」里选一个并记住，**不**替用户静默选。
///
/// 选之前本机 Anki 若在（桌面开着 AnkiConnect、手机装了 AnkiDroid），制卡照 [fallback] 落卡、
/// 不问——与没有这道选择时逐字节一致；本机没有 Anki 才问（制卡链最外层的去向选择层）。
final class ChoicePendingDestination extends MiningDestination {
  const ChoicePendingDestination({
    required this.fallback,
    this.promptDue = false,
  }) : assert(
         fallback is AnkiDestination || fallback is ReviewDestination,
         'fallback is the local destination the stored prefs give',
       );

  /// 不问时（本机有 Anki）照旧落到哪：存着的挖词目标给出的本机去向
  /// （[AnkiDestination] / [ReviewDestination]）。
  final MiningDestination fallback;

  /// 之前有一次制卡在没法弹窗的入口（应用外悬浮窗、后台、操作目录）没问成——那张卡冻结在
  /// 待发队列的「待定去向」里（拍板台 pr5205b）——下次打开 app 时要主动问
  /// （[MiningDestinationChoiceState.promptDue]）。
  final bool promptDue;

  @override
  bool operator ==(Object other) =>
      other is ChoicePendingDestination &&
      other.fallback == fallback &&
      other.promptDue == promptDue;

  @override
  int get hashCode =>
      Object.hash(ChoicePendingDestination, fallback, promptDue);

  @override
  String toString() =>
      'ChoicePendingDestination(fallback: $fallback, promptDue: $promptDue)';
}

/// 这台设备有没有做过「制卡去向」这个选择（拍板台 pr5045a）。显式三态，app 侧由偏好
/// `mining_destination_choice` 解码；该键缺失时按存量值判（见 app 的
/// `miningDestinationChoiceStateOf`）：存过「制卡到已配对设备」或挖词目标的老设备一律算选过。
enum MiningDestinationChoiceState {
  /// 从没选过。
  unchosen,

  /// 没选过，且有一次制卡在没法弹窗的入口没问成（卡冻结待定）：下次打开 app 时主动问。
  promptDue,

  /// 选过（在去向选择里选的，或升级前就存着去向偏好）。之后只在设置里改。选的若是本机落卡
  /// 目标（本机 Anki / Fushi 复习），app 把它与这个标记存在同一个设备本地键里
  /// （`PreferencesRepository.deviceMiningTarget`，拍板台 pr5205a），[MiningInputs.target]
  /// 读到的就是它。
  chosen;

  /// 还要问。
  bool get pending => this != MiningDestinationChoiceState.chosen;
}

/// [resolveMiningDestination] 的全部输入。
class MiningInputs {
  /// 本机制卡（用户自己在这台设备上制卡）的输入：去向选择参与解析。
  const MiningInputs({
    required this.srsModuleEnabled,
    required this.target,
    required this.forwardToPairedHost,
    required this.choice,
    required this.pairedClient,
  });

  /// 替别的设备 / 浏览器扩展 / 游戏串流接收端制卡、遥控本机制卡的输入：不转发、不问去向
  /// （落卡端就是这台，按它的挖词目标落）。
  const MiningInputs.landingHere({
    required this.srsModuleEnabled,
    required this.target,
  }) : forwardToPairedHost = false,
       choice = MiningDestinationChoiceState.chosen,
       pairedClient = false;

  /// 复习模块此刻是否可见（模块开关是整台设备的）。
  final bool srsModuleEnabled;

  /// 挖词目标偏好（本机制卡读作品会话叠加后的值；替对端制卡读激活配置 / 所选配置的值）。
  /// 这台设备在去向选择里定过本机落卡目标时，app 的偏好层读出来的就是那个设备本地值。
  final SrsMiningTarget target;

  /// 「制卡到已配对设备」是否开着。替别的设备 / 浏览器扩展制卡的主机侧链路恒为 false：
  /// 主机自己就是落卡端，不会再往外转发。
  final bool forwardToPairedHost;

  /// 这台设备有没有选过制卡去向。
  final MiningDestinationChoiceState choice;

  /// 这台设备此刻是互联 client（「制卡到已配对设备」能起作用，app 侧
  /// `mineToServerApplies`）。只有 client 才有「交给已配对主机」这个去向可选，也只有它会被问。
  final bool pairedClient;
}

/// 唯一的制卡目标解析函数。
///
/// 1. 开着「制卡到已配对设备」→ [PairedHostDestination]（开关承诺的是「卡交给已配对设备」，
///    查重与落卡都在主机）；
/// 2. 互联 client 还没选过去向 → [ChoicePendingDestination]，[ChoicePendingDestination.fallback]
///    是下面 3 / 4 给出的本机去向；
/// 3. 复习模块开着且挖词目标 = Fushi 复习 → [ReviewDestination]；
/// 4. 其余 → [AnkiDestination]。
MiningDestination resolveMiningDestination(MiningInputs inputs) {
  final bool review =
      inputs.srsModuleEnabled && inputs.target == SrsMiningTarget.srs;
  if (inputs.forwardToPairedHost) {
    return PairedHostDestination(reviewsInFushi: review);
  }
  final MiningDestination local = review
      ? const ReviewDestination()
      : const AnkiDestination();
  if (inputs.pairedClient && inputs.choice.pending) {
    return ChoicePendingDestination(
      fallback: local,
      promptDue: inputs.choice == MiningDestinationChoiceState.promptDue,
    );
  }
  return local;
}
