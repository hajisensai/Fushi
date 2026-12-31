/// 谁在选轨、什么情况下谁让谁（BUG-6968）。
///
/// 选轨要等轨表（新开的流最长 5 秒）、要下载、要几次原生往返，途中常有另一次选轨同时在
/// 等。谁先醒是偶然的，所以让位按身份分，不按先后分。主字幕 / 副字幕 / 音轨各是一条**线**，
/// 互不相干；一条线上每个会改动选择的参与者都在下表里，不在表里的不许动它。
///
/// ## 三种身份
/// - **选择票**（`VideoTrackChoice`）：用户开工那一刻领，沿参数传到落定，中途不许再领。
///   开工即作废同一条线上先前没落定的选择票和起播恢复票。
/// - **起播恢复票**（`VideoTrackRestore`）：一次载入开工时领（远端换集在开这一集的同一刻；
///   带遮罩的重载在取流之前；本机起播在交给播放器之前——那时页面还没有播放器，用户没有
///   入口改选）。它不作废用户在途的选择。用户之后开工、或在途的选择落定，
///   都作废它。
/// - **没有票的后台**（[SubtitleTrackPick.background]）：只接回 / 补上，靠闭包答「还要不要」。
///
/// 票都属于「这一集」：换集 / 重试 / 光盘换标题 / 页面销毁时作废，同一集换流不作废。
///
/// ## 两段判定
/// 1. **占槽前**问 [SubtitlePickTicket.isCurrent]：被作废了就什么都不动。
/// 2. **占槽**（清掉旧字幕换上自己的那一刻）调 [SubtitlePickTicket.land]。之后只问
///    [SubtitlePickTicket.holds]：后来的选择只是开了工、还在下载时不让（它可能失败），它也
///    占了槽才让。选择态、记忆、提示都要还占着才写。
///
/// ## 参与者
/// | 参与者 | 身份从哪来 | 何时作废 | 让给谁 / 顶掉谁 |
/// |---|---|---|---|
/// | 用户主选（内嵌 / host 外挂 / 导入 / 下载 / YouTube / 生成产物落定） | 入口开工时的选择票 | 同一条线再选 / 关；换集 | 只让给后一次用户选择；顶掉其余全部 |
/// | 用户副选 | 同上，副字幕线 | 同上 | 同上 |
/// | 关字幕、删掉正在用的字幕档 | 选择票，开工即占槽 | 同上 | 同上；没有轨可等，立刻生效 |
/// | 原盘选字幕 / 关字幕 | 选择票 | 同上，加换标题 | 同上 |
/// | 用户选音轨 | 选择票，音轨线，开工即占槽 | 同上 | 同上 |
/// | 起播恢复（记住的选择、沿用兄弟集、语言偏好 / 服务器默认轨） | 这次载入的恢复票 | 用户在这条线上开工或落定；又一次带恢复的载入；换集 | 让给用户；从不写记忆 |
/// | 远端默认字幕（host 默认外挂、随流预解析的 YouTube 字幕） | 同一张恢复票，随载入一起交给播放器 | 同上 | 同上 |
/// | 控制器自动挑轨（内封文本轨 + 它的文本桥）、本机记住的图形轨 | 同一张恢复票，经载入参数传进控制器 | 同上 | 同上 |
/// | 副字幕起播恢复、按语言补默认副字幕 | 副字幕线的恢复票 | 同上 | 同上；默认副字幕另让给双语拆出来的那行 |
/// | 音轨起播恢复 | 音轨线的恢复票，只管把记住的写成「此刻选着的」；交给播放器与换流接回是同一步（见「重绑」） | 同上 | 同上 |
/// | 用户选内封轨时顶上的文本桥 | 那次选择的票 | 跟那次选择 | 跟那次选择；完整列表只补在桥还活着时 |
/// | 断流 / 切档重绑（主、副、音轨） | 无票：此刻选着的还是它 | 换了源；有票的已占这条流的槽；选择变了 | 让给所有有票的；用户只是在途时**不**让（旧字幕要接得回来） |
/// | 晚到的 YouTube 默认字幕 | 无票：这一集没人选过也没关过 | 用户占了槽 / 关了字幕；换流（新流自己再取一次） | 让给所有人 |
/// | 图形轨整轨转文字 | 无票：开工时的选择没变、之后用户没再开工 | 用户开工；换流 | 边识别边补时让给用户；识别完按「用户主选」落定 |
///
/// 两两并发由表推出：有票的一方开工晚，早的那张在占槽前就作废；两边都已占过槽，以后占的
/// 为准；一方有票一方没票，有票的赢，除非它还没占槽——那时后台先接上旧的，它占槽时再顶掉。
/// 用户的选择失败（下载不到、轨不在）时不回头找被它作废的起播恢复：画面上留着什么就是什么，
/// 记忆仍是原来的。
///
/// 网页档的字幕由站点轨表单独挑（`WebVideoTrackSelection`），不走载入恢复，也没有第二个
/// 参与者。
library;

/// 一次有身份的选轨，见库注释「两段判定」。
abstract interface class SubtitlePickTicket {
  /// 占槽之前：还没被别的选择作废。
  bool get isCurrent;

  /// 占槽之后：槽里仍是它，没有别的选择占上来。
  bool get holds;

  /// 占槽。由真正换掉字幕的那一处在换的同一刻调。
  void land();

  /// 占了槽却没选成：槽里什么都没有，不再挡后台把原来的接回来。
  void abandon();
}

/// 一次载入的起播恢复票，见库注释。
abstract interface class SubtitleRestoreTicket implements SubtitlePickTicket {
  /// 用户已经抢在恢复之前占了槽：载入要留着槽里的，不能换成恢复的、也不能清空。
  bool get yieldsToUser;
}

/// 随一次载入交给控制器的起播恢复票，主副字幕各一张。
typedef SubtitleRestoreTickets = ({
  SubtitleRestoreTicket primary,
  SubtitleRestoreTicket secondary,
});

/// 把一条轨交给播放器时，这次是谁在选，见库注释。控制器的选轨函数必须给一个；两种身份收的
/// 参数类型不同（票 / 闭包），拿错编不过。
sealed class SubtitleTrackPick {
  const SubtitleTrackPick();

  /// 有票的：用户的选择，或起播恢复。
  const factory SubtitleTrackPick.ticketed(SubtitlePickTicket ticket) =
      TicketedSubtitlePick;

  /// 没有票的后台。[stillSelected] 答「此刻选着的还是不是这一条」。
  const factory SubtitleTrackPick.background({
    required bool Function() stillSelected,
  }) = BackgroundSubtitlePick;
}

final class TicketedSubtitlePick extends SubtitleTrackPick {
  const TicketedSubtitlePick(this.ticket);

  final SubtitlePickTicket ticket;
}

final class BackgroundSubtitlePick extends SubtitleTrackPick {
  const BackgroundSubtitlePick({required this.stillSelected});

  final bool Function() stillSelected;
}
