import 'package:args/args.dart';

import 'package:fushi_cli/src/ctl_commands.dart';
import 'package:fushi_cli/src/ops/specs/remote_book_ops.dart';

/// `fushi_cli peer book-ls|book-download`：远端书库列书、下载一本（app 侧见
/// `fushi/lib/src/ops/ctl_remote_book_routes.dart`）。并进 `peer` 组。
const List<CtlCommandSpec> remoteBookCommands = <CtlCommandSpec>[
  CtlCommandSpec(
    name: 'book-ls',
    summary: '列出互联主机与云盘书库里的书（id 给 peer book-download 用）',
    configure: _configureSource,
    op: RemoteBookOps.list,
    call: _callList,
    render: _renderList,
  ),
  CtlCommandSpec(
    name: 'book-download',
    summary: '从互联主机 / 云盘书库下载一本书入库（可撤销；task get --wait 等结果，task cancel 取消）',
    usage: '<书 id>',
    configure: _configureSource,
    op: RemoteBookOps.download,
    call: _callDownload,
    render: _renderDownload,
  ),
];

void _configureSource(ArgParser parser) => parser.addOption(
  'source',
  help: '只看这个来源（interconnect = 互联主机，cloud:<后端> = 云盘书库）；缺省全部，主机优先',
);

Map<String, Object?> _source(CtlCommandContext c) => <String, Object?>{
  RemoteBookOps.source.name: ?c.option('source'),
};

CtlOpCall _callList(CtlCommandContext c) => CtlOpCall(args: _source(c));

CtlOpCall _callDownload(CtlCommandContext c) => CtlOpCall(
  recordUndo: true,
  args: <String, Object?>{
    RemoteBookOps.book.name: c.positional(0, '书 id'),
    ..._source(c),
  },
);

Map<Object?, Object?> _map(Object? raw) =>
    raw is Map ? raw : const <Object?, Object?>{};

List<Object?> _list(Object? raw) => raw is List ? raw : const <Object?>[];

String _renderList(Object? data) {
  final Map<Object?, Object?> json = _map(data);
  final List<String> lines = <String>[
    for (final Map<Object?, Object?> s in _list(json['sources']).map(_map))
      if (s['error'] != null) '${s['id'] ?? '来源'}：${s['error']}',
    for (final Map<Object?, Object?> b in _list(json['books']).map(_map))
      <Object?>[
        b['id'],
        b['title'],
        b['format'],
        if (b['hasAudiobook'] == true) '有声书',
        if (b['localKey'] != null) '本机已有 ${b['localKey']}',
        if (b['downloading'] == true) '下载中',
        if (b['unavailable'] != null) b['unavailable'],
        b['source'],
      ].join('\t'),
  ];
  return lines.isEmpty ? '（没有远端书）' : lines.join('\n');
}

String _renderDownload(Object? data) {
  final Map<Object?, Object?> task = _map(data);
  final Object? id = task['id'];
  return '已开始下载「${_map(task['detail'])['title']}」：任务 $id\n'
      '  看结果：fushi_cli task get $id --wait 600\n'
      '  取消：fushi_cli task cancel $id';
}
