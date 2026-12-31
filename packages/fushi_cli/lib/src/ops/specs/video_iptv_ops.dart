/// IPTV / M3U 频道列表导入的操作声明。实现在 app
/// `fushi/lib/src/ops/ctl_video_iptv_routes.dart`，CLI 命令在
/// `commands/video_iptv_commands.dart`，都引用这里的同一个对象。
library;

import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

abstract final class VideoIptvOps {
  static const OpParam path = OpParam.readPath(
    'path',
    description:
        'Absolute path of a local .m3u / .m3u8 channel list. Give exactly '
        'one of `path` / `url`.',
  );

  static const OpParam url = OpParam.remoteUrl(
    'url',
    description:
        'http(s) URL of a channel list. Give exactly one of `path` / `url`.',
    httpOnly: true,
  );

  /// 与视频页「导入播放列表」对话框同一条，只加不减。
  static const OpSpec importList = OpSpec(
    id: 'video.iptv.import',
    method: 'POST',
    pattern: '/api/admin/video/iptv-import',
    summary:
        'Import an IPTV / M3U channel list from a local file or an http(s) '
        'URL into the video library: one item per channel (streamed on open, '
        'nothing is downloaded) and one collection per group-title. '
        'Re-importing the same list only adds what is missing; channels no '
        'longer listed are kept and counted in `missing`. Channel logos are '
        'fetched in the background. A single HLS stream is not a channel list '
        '(`hls_stream`): use url.import. Undo removes only the channels and '
        'collections this import added and nobody has used since.',
    risk: OpRisk.write,
    confirm: true,
    params: <OpParam>[path, url],
  );
}
