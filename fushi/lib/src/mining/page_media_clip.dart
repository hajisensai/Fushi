import 'dart:io';

import 'package:fushi_engine/media/video/ffmpeg_backend.dart';
import 'package:fushi_engine/sync/immersion_mine_payload.dart';
import 'package:path/path.dart' as p;

/// 页面片段合成后的本地文件。[zeroMs] 是文件 0 点对应的视频时间
/// （`ImmersionMiningRequest.mediaTimeOffsetMs`）。
class PageClipFile {
  const PageClipFile(this.path, this.zeroMs);

  final String path;
  final int zeroMs;

  Future<void> delete() async {
    final Directory dir = File(path).parent;
    if (await dir.exists()) await dir.delete(recursive: true);
  }
}

/// 把 [clip] 的音轨和画面轨原样封进一个文件（不重编码），之后的裁切与本地视频相同。
///
/// 两条轨的分片起点相差可达数秒。ffmpeg 默认把每个输入各自归零，音画会错开这段差，所以用
/// `-copyts` 保留原时间戳，再统一减去 [PageMediaClip.mediaStartMs]。
///
/// 合成失败返回 null，原因给 [onFailure]；调用方改走服务端取流。
Future<PageClipFile?> muxPageMediaClip(
  PageMediaClip clip, {
  required String tempDir,
  void Function(String reason)? onFailure,
  FfmpegBackend? backend,
}) async {
  final Directory dir = await Directory(tempDir).createTemp('page_clip_');
  final File video = File(p.join(dir.path, 'video.bin'));
  final File audio = File(p.join(dir.path, 'audio.bin'));
  final PageClipFile out = PageClipFile(
    p.join(dir.path, 'clip.mkv'),
    clip.mediaStartMs,
  );
  try {
    await video.writeAsBytes(clip.video, flush: true);
    await audio.writeAsBytes(clip.audio, flush: true);
    final FfmpegRunResult result = await (backend ?? resolveFfmpegBackend())
        .run(<String>[
          '-y',
          '-copyts',
          '-i',
          video.path,
          '-i',
          audio.path,
          '-map',
          '0:v:0',
          '-map',
          '1:a:0',
          '-c',
          'copy',
          '-output_ts_offset',
          (-clip.mediaStartMs / 1000).toStringAsFixed(3),
          out.path,
        ], const Duration(seconds: 30));
    if (result.isSuccess && await File(out.path).exists()) return out;
    onFailure?.call('mux failed: ${result.failureSummary}');
  } on IOException catch (e) {
    onFailure?.call('mux failed: $e');
  }
  await out.delete();
  return null;
}
