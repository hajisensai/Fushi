/// 把一条字幕轨交给播放器时，这次是**谁**在选、什么情况下让位（BUG-6920）。
///
/// 选轨要等轨表（新开的流最长 5 秒）、要几次原生往返，途中常有另一次选轨同时在等：用户
/// 改选、断流恢复把原来的轨接回新流、起播自动挑轨。谁先被轨表唤醒是偶然的，所以让位规则
/// 按身份分，不按先后分：
/// - 用户 / 起播恢复记住的选择（[SubtitleTrackPick.chosen]）：只看自己的票。后一次选择、
///   关字幕都会作废票；「期间字幕源变过」说明不了什么——那多半正是后台那次先醒了。
/// - 后台代劳（[SubtitleTrackPick.background]）：期间字幕换过源、用户已经选进这条流、或
///   调用方说此刻选着的不是它，就让位。用户的选择**只是在途**（还在下载）不让：那次可能
///   失败，旧字幕得接得回来。
///
/// 两种身份收的参数类型不同（票 / 闭包），拿错编不过；控制器的选轨函数必须给一个。
library;

/// 一次用户选择的票：之后又选了别的 / 关了字幕 / 换了集即不再有效。
abstract interface class SubtitlePickTicket {
  bool get isCurrent;
}

/// 一次选轨的身份，见库注释。
sealed class SubtitleTrackPick {
  const SubtitleTrackPick();

  /// 用户选的，或起播时恢复他记住的选择。
  const factory SubtitleTrackPick.chosen(SubtitlePickTicket ticket) =
      ChosenSubtitlePick;

  /// 后台代劳：换流后接回原来的轨、控制器载入时自动挑轨。[stillSelected] 答「此刻选着的
  /// 还是不是这一条」。
  const factory SubtitleTrackPick.background({
    required bool Function() stillSelected,
  }) = BackgroundSubtitlePick;
}

final class ChosenSubtitlePick extends SubtitleTrackPick {
  const ChosenSubtitlePick(this.ticket);

  final SubtitlePickTicket ticket;
}

final class BackgroundSubtitlePick extends SubtitleTrackPick {
  const BackgroundSubtitlePick({required this.stillSelected});

  final bool Function() stillSelected;
}
