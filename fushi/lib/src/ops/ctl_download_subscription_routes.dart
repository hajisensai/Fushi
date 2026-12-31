/// data 域控制通道：视频下载订阅（CLI `fushi_cli sub`，命令见
/// `packages/fushi_cli/lib/src/commands/data_commands.dart`）。
///
/// 声明在 `packages/fushi_cli/lib/src/ops/specs/subscription_ops.dart`（[SubscriptionOpMount.app]），
/// 实现与撤销在 engine 的 `subscription_ops.dart`——无头服务端 admin 与互联
/// `/api/subscriptions` 挂的是同一份（架构重构 C3）。这里只注入本机的订阅门面
/// （[AppSubscriptionHost]，订阅页按钮背后的同一个对象）与下载中心的模块门。
library;

import 'package:fushi/src/models/download_center_host.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart' show VideoDownloadSubscriptionRow;
import 'package:fushi_engine/sync/subscriptions/subscription_ops.dart';

import 'package:fushi/src/ops/ctl_locked_downloads.dart';
import 'package:fushi/src/ops/op_context.dart';

/// 订阅操作（路由由 [FushiOp.route] 派生，挂在 `buildDomainOpRoutes` 下）。
List<FushiOp> buildDownloadSubscriptionOps(OpContext context) =>
    buildSubscriptionOps(
      SubscriptionOpMount.app,
      SubscriptionOpHost(
        host: () =>
            context.appModel.downloadCenter.full.appDownloadHost.subscriptions,
        availability: context.gates.downloadCenter,
        mask: () async {
          final CtlLockedDownloads locked = await CtlLockedDownloads.load(
            context.appModel.database,
          );
          return (
            VideoDownloadSubscriptionRow row,
            Map<String, Object?> wire,
          ) => locked.works.row(
            wire,
            hidden: locked.hidesSubscription(row.subscriptionId),
            keep: _lockedKeep,
          );
        },
      ),
    );

/// 上锁作品的订阅还给的字段：拿它停用、删除，看它还在不在检查。
const Set<String> _lockedKeep = <String>{
  'subscriptionId',
  'mediaKind',
  'mode',
  'enabled',
  'nextCheckAt',
  'lastCheckedAt',
  'lastMatchedAt',
  'fulfilledAt',
  'retryCount',
  'itemCounts',
};
