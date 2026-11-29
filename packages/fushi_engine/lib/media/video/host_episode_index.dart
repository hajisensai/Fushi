/// host 那一侧的集序号（架构重构 H2）。
///
/// 远端视频有三种「第几集」：选集列表里的位置（客户端合集连播时是第几个成员）、断点 /
/// 字幕偏好键里的集号、向 host 请求流 / 字幕 / 断点时带的集序号
/// （`VideoBooks.playlistJson` 的下标，wire 上的 `?episode=`）。三者都是 `int` 时，
/// 把合集内位置当 host 集序号传出去只会静默 404（反馈 XmUBLYR1Ut、BUG-3804），此前
/// 只能靠扫源码的守卫兜底。
///
/// 现在 host 集序号是自己的类型：向 host 发的按集请求只收 [HostEpisodeIndex]，拿一个
/// 列表下标 / 偏好键集号去传编译不过；要从 `int` 得到它必须显式写
/// `HostEpisodeIndex(n)`，写的地方就是「这个数确实是 host 的集序号」的声明处。
///
/// wire 不变：序列化时取 [value]，解析时包一层。
library;

/// host 的集序号（`VideoBooks.playlistJson` 下标；单视频 / 合集成员恒 0）。
extension type const HostEpisodeIndex(int value) {
  /// 单视频 / 合集成员（每个成员在 host 上都是单视频）的那一集。
  static const HostEpisodeIndex single = HostEpisodeIndex(0);

  /// 播放列表里的某一集（[value] > 0），不是整书。
  bool get isPlaylistEpisode => value > 0;
}
