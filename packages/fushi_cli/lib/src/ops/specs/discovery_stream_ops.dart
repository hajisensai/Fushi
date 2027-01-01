/// 不下载就在线播放服务器上的有声书。实现在 app
/// `fushi/lib/src/ops/ctl_discovery_stream_routes.dart`，CLI 命令是 `fushi_cli discover stream`
/// （`commands/online_commands.dart`），都引用这里的同一个对象。
library;

import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

abstract final class DiscoveryStreamOps {
  static const OpParam id = OpParam.entityRef(
    'id',
    description: 'Result id from the discovery search (canStream = true).',
    required: true,
  );

  static const OpSpec stream = OpSpec(
    id: 'online.discovery.stream',
    method: 'POST',
    pattern: '/api/admin/discovery/stream',
    summary:
        'Put an audiobook of the user\'s own media server (Jellyfin) on the '
        'shelf without downloading it: the audio stays on the server and is '
        'streamed when the book is opened. Only for discovery results with '
        'canStream = true. Returns the book key to open; an item already on '
        'this device returns the existing book (created = false). Undo '
        'removes the book it added unless it was played or changed.',
    risk: OpRisk.write,
    params: <OpParam>[id],
  );
}
