/// 删 Kavita 本地副本时，有的书进度永远同步不了（服务器章数与本机副本对不上，见
/// `KavitaLocalRemoval.keptUnsyncable`）：问用户要不要放弃这份进度、照样删。
///
/// 返回 true = 确认删；取消 / 点空白 / 返回键都按保留处理。
library;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';

Future<bool> confirmDiscardUnsyncableKavitaBooks(
  BuildContext context, {
  required int count,
}) async =>
    await showAppDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => FushiAlertDialog(
        key: const ValueKey<String>('kavita-discard-unsyncable'),
        title: Text(t.kavita_book_unsyncable_title),
        content: Text(t.kavita_book_unsyncable_body(count: count)),
        actions: <Widget>[
          FushiTextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(t.kavita_book_cancel),
          ),
          FushiTextButton(
            key: const ValueKey<String>('kavita-discard-unsyncable-ok'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(t.dialog_delete),
          ),
        ],
      ),
    ) ??
    false;
