import 'package:args/args.dart';

import 'package:fushi_cli/src/cli_output.dart';
import 'package:fushi_cli/src/ctl_commands.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';
import 'package:fushi_cli/src/ops/specs/remote_debug_ops.dart';

/// `fushi_cli debug …`：限时远程调试（拍板台 Q-VhIhw-1v；app 侧路由见
/// `fushi/lib/src/ops/ctl_remote_debug_routes.dart`）。
///
/// - `status` / `open --hours N` / `close`：本机的调试窗口（打开后已配对设备可只读看本机
///   日志，到点自动关）。
/// - `host-status` / `host-logs [--follow]`：看所连互联 host 的日志（它自己打开了窗口时）。
/// - `peers` / `peer-logs <id> [--follow]`：看推到本机（本机当 host）的各设备日志。
const List<CtlCommandGroup> remoteDebugCommandGroups = <CtlCommandGroup>[
  CtlCommandGroup(
    name: 'debug',
    summary: '限时远程调试：开关本机窗口 / 看所连主机或已配对设备的日志',
    errorHints: <String, String>{
      'host_not_paired': '还没有连接任何主机：先 fushi_cli peer pair，或在「设置 › 互联」里配对',
      'host_debug_unavailable': '所连主机没有打开远程调试：在主机的「设置 › 互联」里打开',
    },
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'status',
        summary: '本机调试窗口是否开着、何时自动关、是否在推给所连主机',
        op: AppRemoteDebugOps.status,
        call: _noArgs,
        render: _renderWindow,
      ),
      CtlCommandSpec(
        name: 'open',
        summary: '打开本机调试窗口 N 小时（1–24），到点自动关',
        configure: _configureOpen,
        op: AppRemoteDebugOps.open,
        call: _callOpen,
        render: _renderWindow,
      ),
      CtlCommandSpec(
        name: 'close',
        summary: '立刻关闭本机调试窗口',
        op: AppRemoteDebugOps.close,
        call: _noArgs,
        render: _renderWindow,
      ),
      CtlCommandSpec(
        name: 'host-status',
        summary: '所连主机的只读状态（版本、平台、错误数、窗口到期时刻）',
        op: AppRemoteDebugOps.hostStatus,
        call: _noArgs,
      ),
      CtlCommandSpec(
        name: 'host-logs',
        summary: '所连主机的日志（--follow 持续跟随新日志）',
        configure: _configurePage,
        op: AppRemoteDebugOps.hostLogs,
        call: _callPage,
        follow: _followHostLogs,
      ),
      CtlCommandSpec(
        name: 'peers',
        summary: '推到本机的设备（本机当互联主机时）',
        op: AppRemoteDebugOps.peers,
        call: _noArgs,
        render: _renderPeers,
      ),
      CtlCommandSpec(
        name: 'peer-logs',
        summary: '某台设备推到本机的日志（--follow 持续跟随）',
        usage: '<id>',
        configure: _configurePage,
        op: AppRemoteDebugOps.peerLogs,
        call: _callPeerPage,
        follow: _followPeerLogs,
      ),
    ],
  ),
];

CtlOpCall _noArgs(CtlCommandContext c) => const CtlOpCall();

void _configureOpen(ArgParser parser) {
  parser.addOption(
    'hours',
    valueHelp: 'N',
    defaultsTo: '1',
    help: '窗口时长（小时，1–24）',
  );
}

CtlOpCall _callOpen(CtlCommandContext c) {
  final int? hours = int.tryParse(c.option('hours') ?? '');
  if (hours == null || hours < 1) throw const CtlUsageError('--hours 要是正整数');
  return CtlOpCall(
    args: <String, Object?>{AppRemoteDebugOps.hours.name: hours},
  );
}

void _configurePage(ArgParser parser) {
  parser
    ..addOption('after', valueHelp: 'SEQ', help: '从这个游标之后读（上一页的 next）')
    ..addOption('epoch', help: '上一页的 epoch（对端重启过就从头读）')
    ..addOption('limit', valueHelp: 'N', help: '一页最多几条（默认 200，最多 500）')
    ..addFlag(
      'follow',
      abbr: 'f',
      negatable: false,
      help: '读完后持续跟随新日志（Ctrl+C 退出）',
    );
}

Map<String, Object?> _pageArgs(CtlCommandContext c) {
  final int? after = int.tryParse(c.option('after') ?? '');
  final int? limit = int.tryParse(c.option('limit') ?? '');
  return <String, Object?>{
    if (after != null) RemoteDebugOps.after.name: after,
    if (c.option('epoch') != null) RemoteDebugOps.epoch.name: c.option('epoch'),
    if (limit != null) RemoteDebugOps.limit.name: limit,
  };
}

CtlOpCall _callPage(CtlCommandContext c) => CtlOpCall(args: _pageArgs(c));

CtlOpCall _callPeerPage(CtlCommandContext c) => CtlOpCall(
  pathArgs: <String, String>{
    AppRemoteDebugOps.peer.name: c.positional(0, '设备 id'),
  },
  args: _pageArgs(c),
);

Future<ExitCode> _followHostLogs(CtlFollowContext c, Object? first) =>
    _followPages(
      c,
      first,
      AppRemoteDebugOps.hostLogs,
      const <String, String>{},
    );

Future<ExitCode> _followPeerLogs(CtlFollowContext c, Object? first) =>
    _followPages(c, first, AppRemoteDebugOps.peerLogs, <String, String>{
      AppRemoteDebugOps.peer.name: c.command.positional(0, '设备 id'),
    });

/// 打印第一页；`--follow` 时按 next / epoch 接着拉，有新日志就打印。
Future<ExitCode> _followPages(
  CtlFollowContext c,
  Object? first,
  OpSpec op,
  Map<String, String> pathArgs,
) async {
  final bool follow = c.command.flag('follow');
  Object? page = first;
  final String path = op.fillPath(pathArgs);
  while (true) {
    if (page is! Map) {
      return c.io.fail(kExitProtocol, '回的不是一页日志：$page');
    }
    if (c.io.json) {
      c.io.writeJson(page);
    } else {
      final String text = renderRemoteDebugPage(page);
      if (text.isNotEmpty) c.io.out.writeln(text);
    }
    if (!follow) return kExitOk;
    final bool more = page['more'] == true;
    if (!more) await c.delay();
    page = await c.call(
      op.method,
      path,
      query: <String, String>{
        RemoteDebugOps.after.name: '${page['next']}',
        if (page['epoch'] case final String epoch)
          RemoteDebugOps.epoch.name: epoch,
      },
    );
  }
}

/// 一页日志的人读形态（空页回空串）。
String renderRemoteDebugPage(Map<Object?, Object?> page) {
  final StringBuffer b = StringBuffer();
  final Object? dropped = page['dropped'];
  if (dropped is int && dropped > 0) b.writeln('…（中间有 $dropped 条已被挤出日志环）');
  final Object? records = page['records'];
  if (records is List) {
    for (final Object? r in records) {
      if (r is! Map) continue;
      b.writeln(
        '[${r['at']}] ${'${r['kind']}'.toUpperCase()} ${r['source']}\n'
        '${r['message']}',
      );
      if (r['stack'] case final String stack) b.writeln(stack);
    }
  }
  return b.toString().trimRight();
}

String _renderWindow(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final String push = switch (data['push']) {
    'pushing' => '正在推给所连主机',
    'noHost' => '没有配对的主机（已配对设备可直接来拉）',
    'hostUnsupported' => '所连主机不收（版本太旧 / 无头服务端）',
    'failing' => '推送失败，稍后重试',
    _ => '不推送',
  };
  return <String>[
    data['open'] == true ? '远程调试：开着，${data['expiresAt']} 自动关' : '远程调试：关着',
    if (data['open'] == true) '推送：$push',
    '推到本机的设备：${data['inboxPeers'] ?? 0} 台',
  ].join('\n');
}

String _renderPeers(Object? data) {
  final Object? peers = data is Map ? data['peers'] : null;
  if (peers is! List || peers.isEmpty) return '还没有设备把日志推到本机';
  return <String>[
    for (final Object? p in peers)
      if (p is Map)
        '${p['id']}  ${p['device']}  ${p['open'] == true ? '开着' : '已关'}  '
            '${p['records']} 条  最后推送 ${p['lastPushAt']}',
  ].join('\n');
}
