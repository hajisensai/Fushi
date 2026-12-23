/// 收段每个写事务做多少项新工作（内核 `ingest` / `oldroot_ingest` 的 `maxItems`）：按上一片实际用时调，让一片的写锁
/// 时间贴着 [target]。
///
/// 切片只为一件事：两个事务之间让排着的作答先写。固定的条数要按最慢的手机定（256 项），快的机器上一片只有几十毫秒，
/// 每片的提交、checkpoint、派生层收尾反而成了大头——4000 条笔记的一次收段要切 349 片。用时直接就是作答要等的时间，
/// 按它定大小，快机器少切、慢机器照旧小片。切在哪里不影响结果（内核测试
/// `slicing_a_batch_does_not_change_the_result`）。
library;

class SrsIngestPace {
  SrsIngestPace({this.min = kSrsIngestSliceMin, this.max = kSrsIngestSliceMax})
    : _items = min;

  final int min;
  final int max;

  /// 一片想占写锁多久。
  static const Duration target = Duration(milliseconds: 400);

  int _items;

  /// 下一片最多做多少项。
  int get items => _items;

  /// 一片做了 [spent] 项、用了 [took]。没做满又没超时的片说明不了什么（批到头了）；其余按实测的速率折算到 [target]，
  /// 一次最多翻倍：片越大每项越贵（派生层收尾看的实体更多），按小片的速率一步放大会超出 [target] 几倍。
  void record({required int spent, required Duration took}) {
    if (spent <= 0) return;
    final bool over = took > target;
    if (spent < _items && !over) return;
    final int us = took.inMicroseconds < 1 ? 1 : took.inMicroseconds;
    final int fit = spent * target.inMicroseconds ~/ us;
    final int cap = _items * 2;
    _items = (fit < cap ? fit : cap).clamp(min, max);
  }
}

/// 起步与下限：手机按桌面慢 3～5 倍估，这么多项最多让一次作答等 1～2 s。
const int kSrsIngestSliceMin = 256;

/// 上限：一片的索引行与段的内容攒在内存里（内核 `receive.rs` `RUN_MAX`）。
const int kSrsIngestSliceMax = 16 * 1024;
