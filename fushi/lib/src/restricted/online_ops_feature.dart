/// 扩展 / 在线源 / 发现的控制通道操作登记槽：操作目录（CLI、AI 助手）只在带这些能力的构建里
/// 有它们。
library;

import 'package:fushi_cli/fushi_cli.dart' show CtlRoute, OpDescription;

import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_describe_kit.dart';
import 'package:fushi/src/restricted/restricted_slot.dart';

final RestrictedSlot<OnlineOpsFeature> onlineOpsFeature =
    RestrictedSlot<OnlineOpsFeature>('online-ops');

abstract interface class OnlineOpsFeature {
  List<CtlRoute> routes(OpContext context);

  /// [routes] 的操作描述；两者成对出现，缺一组目录会抛。
  List<OpDescription> descriptions(OpDescribeKit kit);
}
