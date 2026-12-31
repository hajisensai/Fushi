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

  /// 不是表态门（`userGate`）：要不要删得读完列表、对过库才知道，由实现先不写库地回拒绝。
  static const OpParam removeMissing = OpParam.boolean(
    'removeMissing',
    description:
        'Set to true only after the user agreed to delete the channels / '
        'collections named in the `confirm_required` error of the same call '
        'without it.',
  );

  /// 与视频页「导入播放列表」对话框同一条；清单里已没有的旧频道要先表态才删。
  static const OpSpec importList = OpSpec(
    id: 'video.iptv.import',
    method: 'POST',
    pattern: '/api/admin/video/iptv-import',
    summary:
        'Import an IPTV / M3U channel list from a local file or an http(s) '
        'URL into the video library: one item per channel (streamed on open, '
        'nothing is downloaded) and one collection per group-title. '
        'Re-importing the same list also deletes the channels it no longer '
        'contains, with their tags (channels the user put in another '
        'collection stay): such a call first fails with `confirm_required`, '
        'naming them and changing nothing, until `removeMissing` is true. '
        'Channel logos are fetched in the background. A single HLS stream is '
        'not a channel list (`hls_stream`): use url.import. Undo puts deleted '
        'channels back with their tags and collections (within 30 days) and '
        'removes the channels and collections this import added and nobody '
        'has used since.',
    risk: OpRisk.write,
    confirm: true,
    params: <OpParam>[path, url, removeMissing],
  );
}
