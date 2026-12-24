/// 在线视频源的一集起播不了的两种结构化原因：播放页与收藏跳回按类型给提示 / 出路。
library;

/// 在线行重开不了：扩展被卸载 / 停用，或行上的规格坏了。
class AnimeSourceLaunchUnavailable implements Exception {
  const AnimeSourceLaunchUnavailable(this.message);

  final String message;

  @override
  String toString() => 'AnimeSourceLaunchUnavailable: $message';
}

/// 视频源扩展给这一集的候选是种子（磁力链接）：本宿主不做种子流播，取流 / 整片下载
/// 都不能拿它当 URL 用。播放页据 [magnetUri] / [title] 打开下载中心的「添加任务」
/// 预填（种子 / 下载管线），而不是把磁链当本地文件名交给 libmpv（反馈 xAeextyOV1）。
class AnimeSourceTorrentVideoException implements Exception {
  const AnimeSourceTorrentVideoException({
    required this.magnetUri,
    required this.title,
  });

  /// 扩展给的原始磁链（Aniyomi 约定可能带 `index=` 文件下标，原样保留）。
  final String magnetUri;

  /// 下载任务的默认标题（作品名 + 集名）。
  final String title;

  @override
  String toString() =>
      'AnimeSourceTorrentVideoException: the source returned a torrent '
      '(magnet link) for "$title", which cannot be streamed or downloaded '
      'over HTTP; add it to the torrent download pipeline instead';
}
