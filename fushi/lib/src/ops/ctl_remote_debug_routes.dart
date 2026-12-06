import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/sync/remote_debug/remote_debug_inbox.dart';
import 'package:fushi_engine/sync/remote_debug/remote_debug_protocol.dart';

import 'package:fushi/src/ops/op_describe_kit.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/remote_debug_service.dart';
import 'package:fushi/src/sync/sync_repository.dart';

/// 限时远程调试的控制通道操作（拍板台 Q-VhIhw-1v；声明见
/// `packages/fushi_cli/lib/src/ops/specs/remote_debug_ops.dart`）。
///
/// 开 / 关只收用户本人的调用（设置页之外就是用户自己敲的 `fushi_cli debug open|close`）：
/// 模型调用一律拒绝——拍板原文是「用户手动打开」。看日志是只读的，助手可以帮着读。
List<FushiOp> buildRemoteDebugOps(OpDescribeKit kit) => buildRemoteDebugOpsFor(
  service: () => AppRemoteDebugService.instance,
  remote: () => InterconnectRemoteDebugReader(
    SyncRepository(kit.context.appModel.database),
  ),
  repo: () => SyncRepository(kit.context.appModel.database),
);

/// 读所连 host 的两次调用（生产 = 互联会话；测试给假件）。
abstract interface class RemoteDebugHostReader {
  Future<Map<String, Object?>> status();

  Future<RemoteDebugLogPage> logs({
    required int after,
    String? epoch,
    int? limit,
  });
}

/// 生产实现：打当前所连 host。
final class InterconnectRemoteDebugReader implements RemoteDebugHostReader {
  InterconnectRemoteDebugReader(this._repo);

  final SyncRepository _repo;

  @override
  Future<Map<String, Object?>> status() =>
      InterconnectSyncBackend.instance.getRemoteDebugHostStatus(repo: _repo);

  @override
  Future<RemoteDebugLogPage> logs({
    required int after,
    String? epoch,
    int? limit,
  }) => InterconnectSyncBackend.instance.getRemoteDebugHostLogs(
    repo: _repo,
    after: after,
    epoch: epoch,
    limit: limit,
  );
}

/// 操作本体：服务与远端按回调注入（测试给假件）。
List<FushiOp> buildRemoteDebugOpsFor({
  required AppRemoteDebugService Function() service,
  required RemoteDebugHostReader Function() remote,
  required SyncRepository? Function() repo,
}) => <FushiOp>[
  AppRemoteDebugOps.status.bind(
    handler: (OpArgs args) async => service().summaryJson(),
  ),
  AppRemoteDebugOps.open.bind(
    handler: (OpArgs args) async {
      _rejectModel(args);
      final int hours = args.integer(AppRemoteDebugOps.hours)!;
      final AppRemoteDebugService s = service();
      s.open(Duration(hours: hours), repo: repo());
      return s.summaryJson();
    },
  ),
  AppRemoteDebugOps.close.bind(
    handler: (OpArgs args) async {
      _rejectModel(args);
      final AppRemoteDebugService s = service();
      s.close();
      return s.summaryJson();
    },
  ),
  AppRemoteDebugOps.hostStatus.bind(
    handler: (OpArgs args) => _fromHost(() => remote().status()),
  ),
  AppRemoteDebugOps.hostLogs.bind(
    handler: (OpArgs args) => _fromHost(() async {
      final RemoteDebugLogPage page = await remote().logs(
        after: args.integer(RemoteDebugOps.after) ?? 0,
        epoch: args.text(RemoteDebugOps.epoch),
        limit: args.integer(RemoteDebugOps.limit),
      );
      return page.toJson();
    }),
  ),
  AppRemoteDebugOps.peers.bind(
    handler: (OpArgs args) async => <String, Object?>{
      'peers': service().inbox.summaryJson(),
    },
  ),
  AppRemoteDebugOps.peerLogs.bind(
    handler: (OpArgs args) async {
      final String id = args.requiredText(AppRemoteDebugOps.peer);
      final RemoteDebugPeerFeed? feed = service().inbox.byId(id);
      if (feed == null) {
        throw CtlFailure.notFound('没有这台设备推来的日志：$id');
      }
      return feed
          .read(
            after: args.integer(RemoteDebugOps.after) ?? 0,
            clientEpoch: args.text(RemoteDebugOps.epoch),
            limit: args.integer(RemoteDebugOps.limit),
          )
          .toJson();
    },
  ),
];

void _rejectModel(OpArgs args) {
  if (args.fromModel) {
    throw const CtlFailure.rejected('远程调试窗口只由用户本人打开 / 关闭，AI 不经手');
  }
}

/// 所连 host 没开调试窗口 / 不认识这些端点 → 409 `host_debug_unavailable`（CLI 给提示）。
Future<Object?> _fromHost(Future<Object?> Function() body) async {
  try {
    return await body();
  } on RemoteDebugUnavailable {
    throw const CtlFailure(
      409,
      'host_debug_unavailable',
      '所连主机没有打开远程调试（或版本太旧）',
    );
  }
}
