import 'package:fushi_cli/src/ctl_commands.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';
import 'package:fushi_cli/src/ops/specs/video_iptv_ops.dart';

/// `fushi_cli video iptv-import`：导入 IPTV / M3U 频道列表。声明在 [VideoIptvOps]，app 侧
/// 实现见 `fushi/lib/src/ops/ctl_video_iptv_routes.dart`。
const List<CtlCommandSpec> videoIptvCommands = <CtlCommandSpec>[
  CtlCommandSpec(
    name: 'iptv-import',
    summary: '导入 IPTV / M3U 频道列表（本机文件或 http(s) 地址；同一列表再导入只补新频道）',
    usage: '<路径|URL>',
    op: VideoIptvOps.importList,
    call: _callImport,
    render: renderIptvImported,
  ),
];

CtlOpCall _callImport(CtlCommandContext c) {
  final String raw = c.positional(0, '路径|URL').trim();
  if (isHttpUrl(raw)) {
    return CtlOpCall(args: <String, Object?>{VideoIptvOps.url.name: raw});
  }
  final String path = ctlAbsolutePath(raw);
  if (raw.isEmpty || raw.contains('://')) {
    throw CtlUsageError('只认本机文件或 http(s) 地址：$raw');
  }
  return CtlOpCall(args: <String, Object?>{VideoIptvOps.path.name: path});
}

String renderIptvImported(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final Object? missing = data['missing'];
  return '已导入「${data['name']}」：${data['channels']} 个频道，新增 ${data['added']} 个，'
      '合集 ${(data['collectionIds'] as List<Object?>?)?.length ?? 0} 个'
      '${missing is int && missing > 0 ? '\n列表里已经没有的 $missing 个旧频道保留未动' : ''}';
}
