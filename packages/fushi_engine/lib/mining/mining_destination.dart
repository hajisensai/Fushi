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

/// 制卡目标。三种互斥：本机 Anki 后端、本机 Fushi 复习、转发给已配对的互联主机。
sealed class MiningDestination {
  const MiningDestination();

  /// 卡是否落进**本机**的 Fushi 复习（装饰链有复习层；「在 Anki 中打开」打开的是复习笔记；
  /// 只作用于 Anki 发送链路的设置不显示）。
  bool get landsInLocalReview => switch (this) {
    ReviewDestination() => true,
    AnkiDestination() || PairedHostDestination() => false,
  };

  /// 用户的复习数据在 Fushi 复习里（首页复习目标、小组件、伴屏读复习数的判据）。
  ///
  /// 转发给已配对设备时，卡落在主机（按主机的挖词目标 / 手机选的「保存到」），复习经复习
  /// 同步回到本机，所以这里沿用本机挖词目标给出的答案（[PairedHostDestination.reviewsInFushi]）。
  bool get reviewsInFushi => switch (this) {
    ReviewDestination() => true,
    AnkiDestination() => false,
    PairedHostDestination(:final bool reviewsInFushi) => reviewsInFushi,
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

/// [resolveMiningDestination] 的全部输入。
class MiningInputs {
  const MiningInputs({
    required this.srsModuleEnabled,
    required this.target,
    required this.forwardToPairedHost,
  });

  /// 复习模块此刻是否可见（模块开关是整台设备的）。
  final bool srsModuleEnabled;

  /// 挖词目标偏好（本机制卡读作品会话叠加后的值；替对端制卡读激活配置 / 所选配置的值）。
  final SrsMiningTarget target;

  /// 「制卡到已配对设备」是否开着。替别的设备 / 浏览器扩展制卡的主机侧链路恒为 false：
  /// 主机自己就是落卡端，不会再往外转发。
  final bool forwardToPairedHost;
}

/// 唯一的制卡目标解析函数。
///
/// 1. 开着「制卡到已配对设备」→ [PairedHostDestination]（开关承诺的是「卡交给已配对设备」，
///    查重与落卡都在主机）；
/// 2. 复习模块开着且挖词目标 = Fushi 复习 → [ReviewDestination]；
/// 3. 其余 → [AnkiDestination]。
MiningDestination resolveMiningDestination(MiningInputs inputs) {
  final bool review =
      inputs.srsModuleEnabled && inputs.target == SrsMiningTarget.srs;
  if (inputs.forwardToPairedHost) {
    return PairedHostDestination(reviewsInFushi: review);
  }
  return review ? const ReviewDestination() : const AnkiDestination();
}
