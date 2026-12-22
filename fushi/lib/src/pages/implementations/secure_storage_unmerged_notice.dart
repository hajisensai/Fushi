/// 旧版数据根迁移误搬走的加密存储文件解不开、合并不回来时，告诉用户它在哪（BUG-6372）。
///
/// 启动时 `restorePlatformFixedEntriesAtStartup` 已经把能合并的合并了；剩下的（换过
/// Windows 用户、文件坏了）原样留在数据根里。里面可能有记住的压缩包密码，不说的话用户
/// 只会发现密码要重新输。
library;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/storage/platform_fixed_restore.dart';
import 'package:fushi/src/utils/components/fushi_text_selection.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';

/// 上次提示过的那些文件；同样几份不再重复提示。
@visibleForTesting
const String secureStorageUnmergedNoticeKey =
    'secure_storage_unmerged_notice_paths';

/// 首页首帧调用：有没合并的就弹一次。标记在弹框**之前**落，弹框期间杀进程不会再弹。
Future<void> maybeShowSecureStorageUnmergedNotice({
  required BuildContext context,
}) async {
  final List<String> paths = takeUnmergedSecretsAtStartup();
  if (paths.isEmpty) return;
  final SharedPreferences prefs = await SharedPreferences.getInstance();
  if (listEquals(prefs.getStringList(secureStorageUnmergedNoticeKey), paths)) {
    return;
  }
  await prefs.setStringList(secureStorageUnmergedNoticeKey, paths);
  if (!context.mounted) return;
  await showSecureStorageFilesDialog(
    context: context,
    title: t.data_storage_secrets_unmerged_title,
    body: t.data_storage_secrets_unmerged_body(items: paths.join('\n')),
  );
}

/// 告诉用户哪些旧密码文件还在盘上；路径可选中复制。
Future<void> showSecureStorageFilesDialog({
  required BuildContext context,
  required String title,
  required String body,
}) => showAppDialog<void>(
  context: context,
  builder: (BuildContext dialogContext) => FushiAlertDialog(
    key: const ValueKey<String>('secure_storage_unmerged_notice'),
    title: Text(title),
    content: FushiSelectableText(body),
    actions: <Widget>[
      FushiTextButton(
        key: const ValueKey<String>('secure_storage_unmerged_notice_ok'),
        onPressed: () => Navigator.of(dialogContext).pop(),
        child: Text(t.dialog_ok),
      ),
    ],
  ),
);
