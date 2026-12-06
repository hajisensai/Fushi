/// 限时远程调试（拍板台 Q-VhIhw-1v）的操作声明。协议、分页与窗口在 engine
/// `packages/fushi_engine/lib/sync/remote_debug/`。
///
/// 两个挂载面：
///
/// - 互联 host（[InterconnectRemoteDebugOps]，`/api/debug/*`）：已配对设备拉本机的状态与
///   日志、client 把自己的日志推进本机收件箱。实现只在 engine 写一份
///   （`remote_debug_module.dart` 的 `buildRemoteDebugInterconnectOps`）；这一面的操作不进
///   任何操作目录，id 只作诊断。
/// - app 控制通道（[AppRemoteDebugOps]，`/api/admin/debug/remote/*`）：本机窗口的状态 /
///   开 / 关，与在本机看「所连 host 的日志」「推到本机的各设备日志」。实现在 app
///   `fushi/lib/src/ops/ctl_remote_debug_routes.dart`，CLI 在
///   `commands/remote_debug_commands.dart`，都引用这里的同一个对象。
///
/// 开 / 关只由用户本人做（设置页、或用户自己敲的 CLI）：模型调用由实现直接拒绝——拍板
/// 原文是「用户手动打开」。看日志是只读的，助手可以帮着读。
library;

import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

/// 两个面共用的参数对象。
abstract final class RemoteDebugOps {
  static const OpParam after = OpParam.integer(
    'after',
    description:
        'Cursor: the "next" value of the previous page (0 = from the '
        'oldest kept record).',
    min: 0,
  );

  static const OpParam epoch = OpParam.string(
    'epoch',
    description:
        'The "epoch" of the previous page. If the source restarted since, '
        'the cursor is ignored and reading starts over.',
  );

  static const OpParam limit = OpParam.integer(
    'limit',
    description: 'Max records in this page (default 200, max 500).',
    min: 1,
  );

  static const List<OpParam> page = <OpParam>[after, epoch, limit];
}

/// 互联 host 这一面（门 = 已配对设备的专属凭据；拉日志另要本机窗口开着）。
abstract final class InterconnectRemoteDebugOps {
  static const String root = '/api/debug';

  static const OpSpec status = OpSpec(
    id: 'interconnect.debug.status',
    method: 'GET',
    pattern: '$root/status',
    summary:
        'Read-only status of this host while its remote debug window is '
        'open: app version, platform, uptime, error counts, window expiry.',
  );

  static const OpSpec logs = OpSpec(
    id: 'interconnect.debug.logs',
    method: 'GET',
    pattern: '$root/logs',
    summary:
        "One page of this host's error log and diagnostics ring, oldest "
        'first, while its remote debug window is open.',
    params: RemoteDebugOps.page,
  );

  static const OpParam pushEpoch = OpParam.string(
    'epoch',
    description: "The pushing device's run id.",
    required: true,
  );

  static const OpParam pushDevice = OpParam.string(
    'device',
    description: 'Display name of the pushing device.',
  );

  static const OpParam pushStatus = OpParam.object(
    'status',
    description: 'Read-only status of the pushing device.',
  );

  static const OpParam pushRecords = OpParam.objectList(
    'records',
    description: 'Log records (at most 500).',
    required: true,
  );

  static const OpParam pushDropped = OpParam.integer(
    'dropped',
    description: 'Records the pushing device lost before this batch.',
    min: 0,
  );

  /// 已配对 client 把自己的日志推进本机收件箱。风险级按「对 host 用户数据」算：只往
  /// 内存收件箱追加对端自己的日志，不碰 host 的任何用户数据。
  static const OpSpec inbox = OpSpec(
    id: 'interconnect.debug.inbox',
    method: 'POST',
    pattern: '$root/inbox',
    summary:
        'A paired client pushes its own log records into this host\'s '
        'in-memory remote debug inbox while its debug window is open.',
    params: <OpParam>[
      pushEpoch,
      pushDevice,
      pushStatus,
      pushRecords,
      pushDropped,
    ],
  );
}

/// app 控制通道这一面。
abstract final class AppRemoteDebugOps {
  static const String root = '/api/admin/debug/remote';

  static const OpSpec status = OpSpec(
    id: 'debug.remote.status',
    method: 'GET',
    pattern: root,
    summary:
        "This device's remote debug window (open or not, expiry), whether it "
        'is pushing to the connected host, and how many devices pushed logs '
        'here.',
  );

  static const OpParam hours = OpParam.integer(
    'hours',
    description: 'How long the window stays open (1-24 hours).',
    required: true,
    min: 1,
  );

  /// 打开 = 把本机日志交给已配对设备看：只由用户本人做，模型调用由实现拒绝。
  static const OpSpec open = OpSpec(
    id: 'debug.remote.open',
    method: 'POST',
    pattern: '$root/open',
    summary:
        'Open the remote debug window for N hours: paired devices may read '
        "this device's logs until it closes by itself. User only.",
    risk: OpRisk.irreversible,
    params: <OpParam>[hours],
  );

  static const OpSpec close = OpSpec(
    id: 'debug.remote.close',
    method: 'POST',
    pattern: '$root/close',
    summary: 'Close the remote debug window now. User only.',
    risk: OpRisk.irreversible,
  );

  static const OpSpec hostStatus = OpSpec(
    id: 'debug.remote.host-status',
    method: 'GET',
    pattern: '$root/host/status',
    summary:
        'Read-only status of the connected interconnect host, if its remote '
        'debug window is open.',
  );

  static const OpSpec hostLogs = OpSpec(
    id: 'debug.remote.host-logs',
    method: 'GET',
    pattern: '$root/host/logs',
    summary:
        "One page of the connected host's log, if its remote debug window is "
        'open.',
    params: RemoteDebugOps.page,
  );

  static const OpSpec peers = OpSpec(
    id: 'debug.remote.peers',
    method: 'GET',
    pattern: '$root/peers',
    summary:
        'Paired devices that pushed their logs to this host while their '
        'remote debug window was open.',
  );

  static const OpParam peer = OpParam.string(
    'peer',
    description: 'Device id from the peers list.',
    required: true,
    inPath: true,
  );

  static const OpSpec peerLogs = OpSpec(
    id: 'debug.remote.peer-logs',
    method: 'GET',
    pattern: '$root/peers/:peer/logs',
    summary: 'One page of the log a paired device pushed to this host.',
    params: <OpParam>[peer, ...RemoteDebugOps.page],
  );
}
