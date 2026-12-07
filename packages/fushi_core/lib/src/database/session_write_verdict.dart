/// 阅读器会话写入 / 外部落地的裁决规则（BUG-5655）的唯一定义。
///
/// 阅读器开着时，别的写者（互联、云同步、Kavita、host 收 PUT）会把同一份进度落进来；会话
/// 关书 flush 一个打开后没动过的位置时不能把它盖回去，没动过的会话应跟过去。两种进度共用
/// 这一条规则：书级进度（`ReaderProgressStore` 的会话，`fushi_audio`）与章节式漫画的章级
/// 进度（`MangaProgressStore` 的章会话，`fushi_engine`）。两处只各自定义「位置」怎么比，
/// 裁决只在 [decideSessionWrite]。
library;

/// 会话写入 / 外部落地的裁决结果。
enum ReaderSessionVerdict {
  /// 会话的位置是更新的用户事实：写入（或保持会话，不跟外部）。
  keepSession,

  /// 外部落地是更新的事实：会话的写入作废（或会话跟到外部位置）。
  keepCurrent,

  /// 两边已经是同一个位置（只是时间戳不同）：会话把基线挪到现行行，不写也不跳。
  aligned,
}

/// 会话写入的裁决。会话记着它最后看见的那一行的戳 [baseStamp]（没有行 = 0）；库里现行
/// 行的戳是 [currentStamp]（null = 没有行）。两个位置判据都在会话此刻的坐标里比较：
/// [currentAtSession] = 现行行是不是会话要写的位置，[baseAtSession] = 会话要写的位置是不是
/// 它最后看见的位置（会话里用户没动过）。
///
/// - 现行行仍是会话最后看见的那一行、会话也没动过（例如开书不翻页就关的 flush）：位置
///   在位，不写、保留现行行的戳（BUG-5630）。戳同时是跨设备的新者胜判据与「最近阅读」
///   排序键，原样再存换新戳会让只打开过的设备盖掉别的设备更远的进度。
/// - 现行行仍是会话最后看见的那一行、会话动过：没有别人写过，写。
/// - 别人写过，库里已经是会话的位置：已在位，不写，基线挪到现行行。
/// - 别人写过、会话没动过（例如关书 flush 一个打开后没翻过的位置）：外部落地是更新的
///   事实，不写。
/// - 别人写过、会话也动过：用户在本机的移动是最新的动作，写（戳严格新于现行行，按戳的
///   同步随之把它推出去）。
///
/// 外部落地到达开着的会话时用同一条规则（现行行 = 落地的那一行）：会话没动过 → 跟过去；
/// 动过 → 保持，下一次写入按同一规则胜出；已经同位 → 只挪基线。纯函数。
ReaderSessionVerdict decideSessionWrite({
  required int baseStamp,
  required int? currentStamp,
  required bool Function() currentAtSession,
  required bool Function() baseAtSession,
}) {
  if ((currentStamp ?? 0) == baseStamp) {
    // 没有行（首次打开）时 base 是空标记，照常落库。
    return currentStamp != null && baseAtSession()
        ? ReaderSessionVerdict.aligned
        : ReaderSessionVerdict.keepSession;
  }
  if (currentStamp != null && currentAtSession()) {
    return ReaderSessionVerdict.aligned;
  }
  return baseAtSession()
      ? ReaderSessionVerdict.keepCurrent
      : ReaderSessionVerdict.keepSession;
}
