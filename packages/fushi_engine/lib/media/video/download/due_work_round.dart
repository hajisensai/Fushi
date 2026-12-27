/// 一轮「把到期的活领到空为止」，下载任务与订阅检查共用。
///
/// 一轮只认**本轮起点**之前到期的活：处理完又排到之后的（轮询中的下载、退避重试、
/// 下次检查）留给下一轮，所以每条排期到了的活一轮只轮到一次，条数没有上限也必然领得
/// 空。按「此刻」到期来领就得靠条数上限收尾，而处理过的活几秒后又到期、插回队首，
/// 排在后面的永远轮不到。
///
/// 立即可领的活（排期为空：刚入队、用户重试、推进到下一阶段）不受起点限制，轮中出现
/// 的当轮就领。
///
/// 系统时钟在轮中被拨回时起点跟着往回收：否则新排期会落在起点之前，同一条活会在本轮里
/// 反复领。
library;

/// 跑一轮。[claim] 按 `(nowAt, dueAt)`（毫秒）领取一条：`nowAt` 是此刻，用来记租约；
/// `dueAt` 是本轮起点，用来判到期与租约过期。领到就交给 [process]；领空或 [stopped]
/// 即止。
Future<void> runDueWorkRound<T extends Object>({
  required DateTime Function() now,
  required bool Function() stopped,
  required Future<T?> Function(int nowAt, int dueAt) claim,
  required Future<void> Function(T work) process,
}) async {
  int dueAt = now().millisecondsSinceEpoch;
  while (!stopped()) {
    final int nowAt = now().millisecondsSinceEpoch;
    if (nowAt < dueAt) dueAt = nowAt;
    final T? work = await claim(nowAt, dueAt);
    if (work == null) return;
    await process(work);
  }
}
