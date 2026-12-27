import 'package:fushi_cli/fushi_cli.dart' show CtlRoute, OpDescription;

import 'package:fushi/src/ops/ctl_online_routes.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_describe_kit.dart';
import 'package:fushi/src/ops/op_descriptions_online.dart';
import 'package:fushi/src/restricted/online_ops_feature.dart';
import 'package:fushi/src/ops/op_descriptions_online_downloads.dart';

/// 装扩展 / 在线源 / 发现的控制通道操作（[onlineOpsFeature]）。
void installOnlineOpsFeature() =>
    onlineOpsFeature.install(const _OnlineOpsFeature());

class _OnlineOpsFeature implements OnlineOpsFeature {
  const _OnlineOpsFeature();

  @override
  List<CtlRoute> routes(OpContext context) => buildOnlineCtlRoutes(context);

  @override
  List<OpDescription> descriptions(OpDescribeKit kit) => <OpDescription>[
    ...describeOnlineOps(kit),
    ...describeOnlineDownloadOps(kit),
  ];
}
