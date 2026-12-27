import 'package:flutter/widgets.dart';
import 'package:fushi/src/ops/ctl_settings_body_items.dart';
import 'package:fushi/src/restricted/restricted_slot.dart';
import 'package:fushi/src/settings/settings_context.dart';

/// 「设置 › 在线服务 › BT 站」页（`StoreRestrictedCapability.externalDiscovery`）。
abstract interface class BtSiteSettingsFeature {
  /// 分类页那一行的状态文字。
  String status(SettingsContext context);

  /// 页面正文。
  Widget body(SettingsContext context);

  /// 同一页在控制通道上的条目。
  CtlBodyPage ctlPage();
}

final RestrictedSlot<BtSiteSettingsFeature> btSiteSettingsFeature =
    RestrictedSlot<BtSiteSettingsFeature>('bt site settings');
