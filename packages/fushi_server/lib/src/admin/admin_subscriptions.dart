/// 订阅的 admin 端点（`/api/admin/subscriptions*`，WebUI 与 `fushi_server ctl sub …`）。
///
/// 路由、参数、回包与撤销是 app 控制通道、互联 `/api/subscriptions` 共用的同一份 engine
/// 实现（`packages/fushi_engine/lib/sync/subscriptions/subscription_ops.dart`，声明见
/// [SubscriptionOpMount.server]），这里只把它登记进 admin 路由表（拒绝编码成 admin 的
/// 错误体，[adminFailureReply]）。服务端 AI 助手的操作目录带的是同一批
/// 操作（`admin_ops.dart` 的 `buildServerAdminOpCatalog`）。
library;

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/sync/subscriptions/host_subscription_host.dart'
    show HostSubscriptionHost;
import 'package:fushi_engine/sync/subscriptions/subscription_ops.dart';
import 'package:fushi_server/src/admin/admin_wire.dart';

/// 把订阅端点登记进 [table]。[host] 现取订阅门面（下载后端没起来时为 null：列表回
/// `supported: false`，其余 400 `unsupported`）。
void registerAdminSubscriptions(
  AdminRouteTable table,
  HostSubscriptionHost? Function() host,
) => table.engineOps(
  buildSubscriptionOps(
    SubscriptionOpMount.server,
    SubscriptionOpHost(host: host),
  ),
);
