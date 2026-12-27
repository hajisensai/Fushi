import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/lookup/lookup_popup_size_preview.dart';
import 'package:fushi/src/models/app_model.dart'
    show popupDictionaryEntryProvider;
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/settings/settings_context.dart';

/// 设置表里这一行的 id。
const String kLookupPopupPreviewItemId = 'lookup.popup_size_preview';

/// 接上设置读写的缩小版弹窗预览：设置页、小说阅读器快捷设置与「弹窗设置」面板同一个入口。
///
/// [module] 是弹窗所在的媒体模块，决定画底部停靠还是跟着词；null = 没有模块的宿主。
/// [sharedHint] 见 [LookupPopupSizePreview.sharedHint]。
Widget buildLookupPopupPreview(
  SettingsContext settingsContext, {
  required ModuleId? module,
  bool sharedHint = false,
  double maxFrameHeight = 200,
}) {
  final double uiScale = settingsContext.theme.appUiScale;
  return LookupPopupSizePreview(
    maxWidth: settingsContext.prefs.popupMaxWidth * uiScale,
    maxHeight: settingsContext.prefs.popupMaxHeight * uiScale,
    uiScale: uiScale,
    bottomDocked: module == null
        ? settingsContext.prefs.popupBottomDocked
        : settingsContext.prefs.popupBottomDockedIn(module),
    verticalWriting:
        module == ModuleId.books &&
        settingsContext.readerSource.readerWritingMode.startsWith('vertical'),
    look: LookupPopupPreviewLook.of(
      settingsContext.prefs,
      columns: settingsContext.ref
          .read(popupDictionaryEntryProvider)
          .popupDictionaryColumns,
      background: settingsContext.appModel.overrideDictionaryColor,
    ),
    sharedHint: sharedHint,
    maxFrameHeight: maxFrameHeight,
    onResized: ({double? width, double? height}) {
      if (width != null) settingsContext.prefs.setPopupMaxWidth(width);
      if (height != null) settingsContext.prefs.setPopupMaxHeight(height);
      settingsContext.refresh();
    },
  );
}
