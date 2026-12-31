import 'package:args/args.dart';

import 'package:fushi_cli/src/commands/video_player_commands.dart'
    show parseCliVideoTimeMs;
import 'package:fushi_cli/src/ctl_commands.dart';
import 'package:fushi_cli/src/ops/specs/video_cover_ops.dart';

/// `fushi_cli video cover-frame`：取视频某一刻的画面当封面。声明在 [VideoCoverOps]，app 侧
/// 实现见 `fushi/lib/src/ops/ctl_video_cover_routes.dart`。
const List<CtlCommandSpec> videoCoverCommands = <CtlCommandSpec>[
  CtlCommandSpec(
    name: 'cover-frame',
    summary: '取本机视频某一刻的画面当封面',
    usage: '<bookUid> --at <时间>',
    configure: _configureFrame,
    op: VideoCoverOps.frame,
    call: _callFrame,
    render: renderVideoCoverFrame,
  ),
];

void _configureFrame(ArgParser parser) {
  parser.addOption('at', help: '时间：秒数，或 [hh:]mm:ss[.ms]（必填）');
}

CtlOpCall _callFrame(CtlCommandContext c) {
  final String? at = c.option('at');
  if (at == null) throw const CtlUsageError('要给 --at <时间>');
  return CtlOpCall(
    args: <String, Object?>{
      VideoCoverOps.uid.name: c.positional(0, 'bookUid'),
      VideoCoverOps.atMs.name: parseCliVideoTimeMs(at),
    },
  );
}

String renderVideoCoverFrame(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  return '已把 ${data['atMs']} ms 处的画面设为「${data['title']}」的封面';
}
