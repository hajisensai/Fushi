import 'package:material_ui/material_ui.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';

/// 「从所有设备删除」的二次确认（反馈 _I3CLNpGmv）。
///
/// 勾选框的初值会沿用上次确认时的状态，用户一路点「删除」很容易在不知情下把别的设备
/// 上的副本也删掉，且墓碑一旦同步出去就收不回。所以**所有**带这个勾选框的删除确认框
/// （通用 `showDeleteScopeConfirm` 与书架专用 `ReaderHistoryDeleteDialog`）在最终
/// 结果为 syncEverywhere 时，都必须先过这一道；只勾「仅本机」的删除不受影响。
///
/// 设计系统：对话框本体走 [FushiAlertDialog]，两套设计系统由它自己分派。
/// 返回 true = 用户再次确认；取消 / 点外面关闭 = false（调用方应回到原对话框）。
Future<bool> confirmSyncEverywhereDeletion(BuildContext context) async {
  final bool? confirmed = await showAppDialog<bool>(
    context: context,
    builder: (BuildContext dialogContext) => FushiAlertDialog(
      key: const ValueKey<String>('delete_sync_everywhere_confirm'),
      title: Text(t.delete_scope_sync_everywhere),
      content: Text(t.delete_scope_sync_everywhere_confirm),
      actions: <Widget>[
        FushiTextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: Text(t.dialog_cancel),
        ),
        FushiTextButton(
          key: const ValueKey<String>('delete_sync_everywhere_confirm_ok'),
          onPressed: () => Navigator.pop(dialogContext, true),
          child: Text(t.delete_scope_sync_everywhere_confirm_action),
        ),
      ],
    ),
  );
  return confirmed == true;
}
