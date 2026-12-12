/// 读所连 host 的远程调试两次调用（状态 / 日志页）。
///
/// 单独成文件、不依赖操作目录（`ctl_remote_debug_routes` → `op_describe_kit` →
/// AppModel）：设置页的来源列表也要读它，放在操作路由文件里会把设置 UI 与整个操作目录
/// 接进 import 大环（import_cycle_guard_test）。
library;

import 'package:fushi_engine/sync/remote_debug/remote_debug_protocol.dart';

import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/sync_repository.dart';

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
