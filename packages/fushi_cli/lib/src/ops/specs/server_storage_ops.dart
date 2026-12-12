/// 服务端存储占用的操作声明。实现在
/// `packages/fushi_server/lib/src/admin/admin_ops.dart`（转给 admin API 的
/// `GET /api/admin/storage/usage`）。
///
/// 路径与回包形状和 app 的 `storage.usage`（`/api/admin/storage/usage`）是同一个：两边
/// 用的是同一个扫描器与同一份占用快照服务（fushi_engine `storage/`）。
library;

import 'package:fushi_cli/src/ops/op_spec.dart';

abstract final class ServerStorageOps {
  /// 路由。
  static const String usagePath = '/api/admin/storage/usage';

  /// 各存储类目的占用与合计。
  static const OpSpec usage = OpSpec(
    id: 'server.storage.usage',
    method: 'GET',
    pattern: usagePath,
    summary:
        'Disk usage of the server data directory per storage category and '
        'the total. Read-only.',
  );
}
