import 'dart:typed_data';

import 'package:media_kit/media_kit.dart';

/// libmpv 拒绝了一次截帧：`screenshot-raw` 返回负的 `mpv_error`（没配好视频输出、
/// 硬解帧拷不回内存……）。上游 media_kit 把这个结果码丢了，截帧失败与「还没有帧」
/// 同是一个不声不响的 null，用户只看到空白缩略图 / 卡上换了一帧，日志里什么都没有
/// （BUG-6269）。
///
/// [hwdecCurrent] 是失败当时的 `hwdec-current`：硬解帧要先下载回内存才截得出来，
/// 这是平台之间差别最大的一环，排查先看它。
final class VideoFrameCaptureFailure implements Exception {
  const VideoFrameCaptureFailure({
    required this.error,
    required this.message,
    required this.hwdecCurrent,
    required this.subtitles,
  });

  /// libmpv 的 `mpv_error`（负数）。
  final int error;

  /// libmpv 对 [error] 的说明（`mpv_error_string`）。
  final String message;

  /// 失败当时的 `hwdec-current`；读不到时为空串。
  final String hwdecCurrent;

  /// 这次截帧是否要 libmpv 合成字幕（`screenshot-raw subtitles`）。
  final bool subtitles;

  @override
  String toString() =>
      'libmpv screenshot-raw failed: $message ($error); '
      'hwdec-current=${hwdecCurrent.isEmpty ? '?' : hwdecCurrent}; '
      'subtitles=$subtitles';
}

/// 截帧结果：[bytes] 为 null 而 [failure] 也为 null 表示 libmpv 照常执行、只是没有
/// 帧（或原始变换拒收了这一帧）。
typedef VideoFrameCapture = ({
  Uint8List? bytes,
  VideoFrameCaptureFailure? failure,
});

/// libmpv 截帧的唯一实现：读回 media_kit 补丁的结果码，被拒时带上 `hwdec-current`
/// 组成 [VideoFrameCaptureFailure]。参数含义同 `NativePlayer.screenshotWithResult`。
Future<VideoFrameCapture> captureNativeVideoFrame(
  NativePlayer native, {
  required String format,
  required bool synchronized,
  required bool includeLibassSubtitles,
  Uint8List? Function(int width, int height, int stride, Uint8List bgra)?
  rawTransform,
}) async {
  final NativeScreenshotResult result = await native.screenshotWithResult(
    format: format,
    synchronized: synchronized,
    includeLibassSubtitles: includeLibassSubtitles,
    fushiRawTransform: rawTransform,
  );
  if (result.error >= 0) return (bytes: result.bytes, failure: null);
  // 等结果期间播放器被销毁：原因照样报，只是缺这一项上下文（销毁后读属性会抛）。
  final String hwdec = native.disposed
      ? ''
      : (await native.getPropertyAsync('hwdec-current')).trim();
  return (
    bytes: null,
    failure: VideoFrameCaptureFailure(
      error: result.error,
      message: result.errorMessage ?? 'error',
      hwdecCurrent: hwdec,
      subtitles: includeLibassSubtitles,
    ),
  );
}
