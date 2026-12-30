/// Kavita 书的本机与服务器进度分叉（打开时，或读到一半被别的设备的进度挡下）：问用户保留
/// 哪一边。
///
/// 返回 [KavitaSyncAction.adoptServer] / [KavitaSyncAction.pushLocal]。点空白关不掉：读到
/// 一半弹出来时，用户正要翻页的那一下就会落在遮罩上。用返回键关掉没选的按
/// [KavitaSyncAction.none] 处理：两边进度都原样保留，这次打开期间不再推，下次打开再问；之后
/// 翻页不算选择，本机进度照常保存。不再推的这件事由 [showKavitaSyncPausedToast] 告诉用户。
library;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/kavita/kavita_progress_resolver.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';

/// 冲突没选（或选了 Kavita 却没跳成）：这次打开期间不再上传进度，说明一句。
void showKavitaSyncPausedToast() => FushiToast.show(
  msg: t.kavita_progress_conflict_paused,
  severity: ToastSeverity.warning,
);

Future<KavitaSyncAction> showKavitaProgressConflictDialog(
  BuildContext context, {
  required int localSection,
  required int serverSection,
}) async {
  final KavitaSyncAction? choice = await showAppDialog<KavitaSyncAction>(
    context: context,
    barrierDismissible: false,
    builder: (BuildContext dialogContext) => FushiAlertDialog(
      key: const ValueKey<String>('kavita-progress-conflict'),
      title: Text(t.kavita_progress_conflict_title),
      content: Text(
        t.kavita_progress_conflict_body(
          local: localSection + 1,
          server: serverSection + 1,
        ),
      ),
      actions: <Widget>[
        FushiTextButton(
          key: const ValueKey<String>('kavita-progress-conflict-local'),
          onPressed: () =>
              Navigator.of(dialogContext).pop(KavitaSyncAction.pushLocal),
          child: Text(t.kavita_progress_conflict_use_local),
        ),
        FushiTextButton(
          key: const ValueKey<String>('kavita-progress-conflict-server'),
          onPressed: () =>
              Navigator.of(dialogContext).pop(KavitaSyncAction.adoptServer),
          child: Text(t.kavita_progress_conflict_use_server),
        ),
      ],
    ),
  );
  return choice ?? KavitaSyncAction.none;
}
