/// 复习出处的系列名来源（反馈 MCJLSBR5Wg，BUG-6332）。
///
/// 系列名的单一来源是宿主的视频库，不是卡上存的 `seriesTitle`（那只是制卡那一刻的快照）：[SrsDbStore] 把这份表随
/// 浏览 / 统计命令交给内核（native/fushi_fsrs/src/store/series.rs），内核读出处时按它定系列名，存量卡因此也归得进系列。
library;

/// 一份「媒体身份 → 系列名」。身份与内核 `series.rs` `media_id` 同一套：本地视频 = 整文件 sha256（小写十六进制，
/// 不带算法前缀）与库 uid；在线视频 = 库 uid。
class SrsSeriesIndex {
  const SrsSeriesIndex({required this.rev, required this.titles});

  /// 内容的版本：内容相同 = 相同。内核手上是同一版就不再要整表。
  final String rev;
  final Map<String, String> titles;
}

/// 给出此刻那份 [SrsSeriesIndex] 的宿主（app 与服务端：`VideoSeriesIndexSource`）。
abstract interface class SrsSeriesIndexSource {
  Future<SrsSeriesIndex> current();
}
