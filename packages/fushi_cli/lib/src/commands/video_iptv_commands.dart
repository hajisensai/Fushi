import 'package:args/args.dart';
import 'package:fushi_cli/src/ctl_commands.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';
import 'package:fushi_cli/src/ops/specs/video_iptv_ops.dart';

/// `fushi_cli video iptv-import`：导入 IPTV / M3U 频道列表。声明在 [VideoIptvOps]，app 侧
/// 实现见 `fushi/lib/src/ops/ctl_video_iptv_routes.dart`。
const List<CtlCommandSpec> videoIptvCommands = <CtlCommandSpec>[
  CtlCommandSpec(
    name: 'iptv-import',
    summary:
        '导入 IPTV / M3U 频道列表（本机文件或 http(s) 地址；同一列表再导入会删掉'
        '列表里已没有的频道，需 --yes，可撤销）',
    configure: _configureImport,
    usage: '<路径|URL>',
    op: VideoIptvOps.importList,
    call: _callImport,
    render: renderIptvImported,
  ),
];

void _configureImport(ArgParser parser) => parser.addFlag(
  'yes',
  abbr: 'y',
  negatable: false,
  help: '确认删掉列表里已没有的旧频道（不带时先列出要删什么，不改任何东西）',
);

CtlOpCall _callImport(CtlCommandContext c) {
  final Map<String, Object?> confirmed = <String, Object?>{
    if (c.confirmed) VideoIptvOps.removeMissing.name: true,
  };
  final String raw = c.positional(0, '路径|URL').trim();
  if (isHttpUrl(raw)) {
    return CtlOpCall(
      args: <String, Object?>{VideoIptvOps.url.name: raw, ...confirmed},
    );
  }
  final String path = ctlAbsolutePath(raw);
  if (raw.isEmpty || raw.contains('://')) {
    throw CtlUsageError('只认本机文件或 http(s) 地址：$raw');
  }
  return CtlOpCall(
    args: <String, Object?>{VideoIptvOps.path.name: path, ...confirmed},
  );
}

String renderIptvImported(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final Object? removed = data['removed'];
  return '已导入「${data['name']}」：${data['channels']} 个频道，新增 ${data['added']} 个，'
      '合集 ${(data['collectionIds'] as List<Object?>?)?.length ?? 0} 个'
      '${removed is int && removed > 0 ? '\n列表里已经没有的 $removed 个旧频道已删除' : ''}';
}
