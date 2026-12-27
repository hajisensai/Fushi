import 'package:fushi/src/ops/op_describe_kit.dart';
import 'package:fushi/src/restricted/restricted_slot.dart';
import 'package:fushi_cli/fushi_cli.dart';

/// 视频发现「搜作品 → 搜资源 → 入队下载」的操作（`VideoDiscoveryOps`）；搜资源与入队要内置
/// 索引器和下载中心。
final RestrictedSlot<List<FushiOp> Function(OpDescribeKit kit)>
videoDiscoveryOps = RestrictedSlot<List<FushiOp> Function(OpDescribeKit kit)>(
  'video discovery ops',
);
