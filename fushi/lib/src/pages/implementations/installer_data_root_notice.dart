import 'package:flutter/widgets.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/secure_storage_unmerged_notice.dart';
import 'package:fushi/src/storage/installer_data_root_bootstrap.dart';

/// 首页首帧调用：安装时选的数据目录没能用上，告诉用户数据现在在默认位置。
Future<void> maybeShowInstallerDataRootNotice({
  required BuildContext context,
}) async {
  final String? picked = takeInstallerDataRootFailure();
  if (picked == null) return;
  await showStoragePathsDialog(
    context: context,
    title: t.data_storage_installer_root_failed_title,
    body: t.data_storage_installer_root_failed_body(path: picked),
  );
}
