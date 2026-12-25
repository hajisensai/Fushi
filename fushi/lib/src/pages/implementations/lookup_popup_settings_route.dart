import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/settings/settings_detail_page.dart';
import 'package:fushi/src/settings/settings_schema_lookup.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart'
    show adaptivePageRoute;

/// 推一页「查词弹窗」设置（与设置 › 查词 › 查词弹窗同一页），返回即回到查词弹窗。
/// 弹窗是原生平台视图，调用方要把它停靠到屏外（`runWithLookupPopupHidden`）。
Future<void> pushLookupPopupSettingsPage(BuildContext context) =>
    Navigator.of(context).push<void>(
      adaptivePageRoute<void>(
        context: context,
        builder: (BuildContext context) =>
            SettingsDetailPage(destination: buildLookupPopupDestination()),
      ),
    );
