part of '../video_fushi_page.dart';

/// 「打开就生成字幕」（[VideoFushiPage.subtitleGenerateLaunch]，浏览器扩展的深链，拍板台
/// Cw5paA2akm）：这一集一能跑字幕生成管线，就打开字幕工作台并开始拉整集音频，拉好后停在预填
/// 好的「生成字幕」面板上——之后与用户自己从「⋯ → 字幕工作台」进来完全同一条路。
///
/// 什么时候「能跑」由页面已有的唯一判据 [_VideoSubtitle._canRunSubtitlePipeline] 说了算：在线
/// 流要等这一集载入完、制卡 / 整集音频的流地址覆盖定下来（整集音频副本的身份按它算，早于
/// 这一刻打开面板，拉取会因身份变了而作废），网页档要等进了播放器档、这一集落了书、页面报了
/// 加密状态。所以判定只挂在这两处状态落定的地方（在线流载入完成、网页档页面快照），每次都按
/// 同一个判据再判一次，只跑一次。
///
/// 客观跑不了的说出来再放下：本机不能跑语音识别、页面主视频是 EME 加密流（DRM，音频拉不
/// 出来）。其余没就绪的（还在取流、站点首页还没播起一集）继续等，用户在本页播起一集也能接上。
extension _VideoSubtitleGenerateLaunch on _VideoFushiPageState {
  void _maybeRunSubtitleGenerateLaunch() {
    if (!mounted || _subtitleGenerateLaunchDone) return;
    if (widget.subtitleGenerateLaunch == null) return;
    final VideoPlayerController? controller = _controller;
    if (controller == null) return;
    if (!isAsrSupported) {
      _subtitleGenerateLaunchDone = true;
      _showOsd(
        t.video_subtitle_link_asr_unavailable,
        severity: ToastSeverity.warning,
      );
      return;
    }
    if (_driver.pageMediaEncrypted) {
      _subtitleGenerateLaunchDone = true;
      _showOsd(
        t.web_video_subtitle_media_encrypted,
        severity: ToastSeverity.warning,
      );
      return;
    }
    if (!_canRunSubtitlePipeline) return;
    _subtitleGenerateLaunchDone = true;
    // 通知 / 页面快照回调里不直接推路由：等这一帧画完再开工作台。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !identical(_controller, controller)) return;
      unawaited(_openSubtitleStudio(controller, autoFetchAudio: true));
    });
  }
}
