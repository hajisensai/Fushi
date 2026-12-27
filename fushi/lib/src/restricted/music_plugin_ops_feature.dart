import 'package:fushi_cli/fushi_cli.dart';

import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_describe_kit.dart';
import 'package:fushi/src/restricted/restricted_slot.dart';

/// 本机插件管理的控制通道操作（`music plugin-*`）。
abstract interface class MusicPluginOpsFeature {
  List<CtlRoute> routes(OpContext context);

  List<OpDescription> describe(OpDescribeKit kit);
}

final RestrictedSlot<MusicPluginOpsFeature> musicPluginOpsFeature =
    RestrictedSlot<MusicPluginOpsFeature>('music plugin ops');
