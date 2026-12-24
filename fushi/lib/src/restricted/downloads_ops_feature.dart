import 'package:fushi/src/ops/ctl_settings_body_items.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/restricted/restricted_slot.dart';
import 'package:fushi_cli/fushi_cli.dart';

/// 下载中心在控制通道上的操作与设置条目（`StoreRestrictedCapability.downloads`）。
abstract interface class DownloadsOpsFeature {
  /// 下载任务与订阅的操作。
  List<FushiOp> ops(OpContext context);

  /// 「下载设置」各页自绘正文的条目。
  List<CtlBodyPage> settingsBodyPages();

  /// 资源索引器与下载落盘管道两页的条目。
  List<CtlBodyPage> resourceSettingsBodyPages();
}

/// 见 [DownloadsOpsFeature]。
final RestrictedSlot<DownloadsOpsFeature> downloadsOpsFeature =
    RestrictedSlot<DownloadsOpsFeature>('downloads ops');
