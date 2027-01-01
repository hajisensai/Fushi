import 'dart:async';

import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:fushi/src/anki/mine_failure_notice.dart';

/// 内容送到宿主手上的上限（查重 + 取音 + 组字段），怎么起算见 [MineDeliveryDeadline]，应用内弹窗、应用外查词窗与
/// 「高级制卡」回点共用。到点还没送来就不会来了：如实报失败，并放开为它留着的页面。
const Duration kMineDeliveryTimeout = Duration(seconds: 45);

/// 一次提交还能等多久内容（[kMineDeliveryTimeout]），应用内弹窗与应用外查词窗共用。
///
/// 弹窗还开着时不判失败：用户看得到按钮在转，也可能正在选覆盖哪张。从确定制卡（`commit`）或
/// 弹窗离开屏幕算起给足整段时限——从点下算的话，在弹窗上停得久了，剩下的几秒不够送，会误报。
final class MineDeliveryDeadline {
  /// [visible]：弹窗还开着、这一笔还没提前收起；[onExpired] 最多调一次。
  MineDeliveryDeadline({required this.visible, required this.onExpired}) {
    restart();
  }

  final bool Function() visible;
  final VoidCallback onExpired;
  Timer? _timer;
  bool _leaving = false;

  /// 从现在起重新给足时限。[gone]：已经确知弹窗离开了屏幕。
  void restart({bool gone = false}) {
    _leaving = gone || !visible();
    _timer?.cancel();
    _timer = Timer(kMineDeliveryTimeout, () {
      // 这一段里才离开屏幕的，不知道离开了多久：再给一整段。
      if (_leaving) {
        onExpired();
      } else {
        restart();
      }
    });
  }

  void cancel() => _timer?.cancel();
}

/// 查词弹窗发起的一次制卡怎样收尾：发起它的是哪一次查词、卡被收下后弹窗怎么办。
///
/// 制卡 / 覆写要等裁音频、截图、写 Anki，结果回来时用户可能已经关掉弹窗、查了下一个词
/// （BUG-6937）。所以收尾动作不能单独交出去：两个字段都必填，宿主接「制卡后行为」就必须
/// 同时回答「发起它的那次查词还在不在屏上」。app 内三个弹窗宿主与应用外查词窗共用
/// [begin] → [PendingMine] 这一条收尾。
final class MineSettlement {
  const MineSettlement({
    required this.captureOrigin,
    required this.onAccepted,
    this.settleOnSubmit,
  });

  /// 制卡发起那一刻调一次，记下此刻的查词身份，返回「那一次查词还在屏上吗」。
  ///
  /// 身份必须含查词代次，不能只比弹窗层对象：热槽复用、原地跳转都沿用同一层
  /// （见 `DictionaryPopupController.captureLookupOnScreen`）。
  final MineOriginOnScreen Function() captureOrigin;

  /// 「制卡后行为」（拍板台 8ldy3d8XFA）：卡被收下、且发起它的那次查词仍在屏上时调。
  /// null = 常驻面板，没有弹窗可关。
  final VoidCallback? onAccepted;

  /// 提交那一刻就执行 [onAccepted]，不等卡落地：卡的输入已经冻结、写卡不再需要这个弹窗，
  /// 而用户的偏好就是制卡后关掉它。提交时问一次。答 false（保留弹窗，或还得问用户：去向
  /// 没定、要框选画面）时照旧等结果；null = 恒等结果。
  final bool Function()? settleOnSubmit;

  /// 制卡发起：此刻的查词身份从这里起固定。
  ///
  /// [requestCurrent] 非 null = 请求自己还有比查词更细的身份（「高级制卡」的某一次开窗）：
  /// 查词还在屏上、但用户已经开了下一次，也按「不在」收尾。
  PendingMine begin({MineOriginOnScreen? requestCurrent}) {
    final MineOriginOnScreen origin = captureOrigin();
    return PendingMine._(
      requestCurrent == null ? origin : () => origin() && requestCurrent(),
      onAccepted,
      settleOnSubmit,
    );
  }
}

/// 一次在途的制卡（[MineSettlement.begin]）。
final class PendingMine {
  PendingMine._(this.originOnScreen, this._onAccepted, this._settleOnSubmit);

  /// 发起它的那次查词此刻还在不在屏上。
  final MineOriginOnScreen originOnScreen;

  final VoidCallback? _onAccepted;
  final bool Function()? _settleOnSubmit;
  bool _settled = false;

  /// 现在就能执行「制卡后行为」吗（[MineSettlement.settleOnSubmit]）。
  bool get settlesOnSubmit =>
      !_settled &&
      _onAccepted != null &&
      originOnScreen() &&
      (_settleOnSubmit?.call() ?? false);

  /// 卡被收下（或已提交且 [settlesOnSubmit]）；只生效一次。发起它的那次查词已经不在屏上就什么都不做：此刻屏上的弹窗是用户后来
  /// 打开的，不归这张卡关，播放也不由它续。
  void settleAccepted() {
    if (_settled || !originOnScreen()) return;
    _settled = true;
    _onAccepted?.call();
  }
}
