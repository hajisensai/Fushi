/// 视频封面的操作声明。实现在 app `fushi/lib/src/ops/ctl_video_cover_routes.dart`，
/// CLI 命令在 `commands/video_cover_commands.dart`，都引用这里的同一个对象。
library;

import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

abstract final class VideoCoverOps {
  static const OpParam uid = OpParam.entityRef(
    'uid',
    description: 'Video uid (the part after `video:` in library ls keys).',
    required: true,
  );

  static const OpParam atMs = OpParam.integer(
    'atMs',
    description: 'Position in the video, in milliseconds.',
    required: true,
    min: 0,
  );

  /// 与单集菜单「从视频画面选取封面」同一条，只是时刻由参数给。
  static const OpSpec frame = OpSpec(
    id: 'video.cover.frame',
    method: 'POST',
    pattern: '/api/admin/video/cover-frame',
    summary:
        'Use the frame at `atMs` of a local video as its cover (marked as '
        'chosen by hand, so automatic scraping leaves it alone). Streams, '
        'playlists and Blu-ray titles have no local file to read '
        '(`not_local_video`). Undo puts the previous cover back unless it was '
        'changed again.',
    risk: OpRisk.write,
    params: <OpParam>[uid, atMs],
  );
}
