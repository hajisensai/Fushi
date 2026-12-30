import 'dart:async';

import 'package:flutter/widgets.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/online/host/online_source_attention.dart';
import 'package:fushi/src/media/online/installed_online_source_row.dart';
import 'package:fushi/src/media/online/online_source_browse_page.dart';
import 'package:fushi/src/media/online/online_source_error_text.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// 已装来源行上的「登录 / 去验证」：[attention] 为 null 时没有。动作就是 [catalog] 自己的
/// 解法（[OnlineSourceCatalog.resolveAttention]），做完即从记录里清掉。
InstalledSourceNotice? onlineSourceNotice(
  BuildContext context, {
  required OnlineSourceAttention? attention,
  required OnlineSourceCatalog<Object?> Function() catalog,
}) {
  if (attention == null) return null;
  final bool verify = attention.kind == OnlineSourceAttentionKind.verify;
  return InstalledSourceNotice(
    message: verify
        ? t.online_source_needs_verify
        : t.online_source_needs_login,
    actionLabel: verify ? t.online_source_verify : t.mihon_source_login,
    onAction: () => unawaited(_resolve(context, attention, catalog())),
  );
}

Future<void> _resolve(
  BuildContext context,
  OnlineSourceAttention attention,
  OnlineSourceCatalog<Object?> catalog,
) async {
  try {
    if (await catalog.resolveAttention(context, attention)) {
      catalog.attentionBoard?.clear(catalog.sourceKey);
    }
  } on Object catch (error, stack) {
    FushiToast.show(
      msg: describeOnlineSourceError(
        error,
        logTag: 'OnlineSourceNotice',
        stackTrace: stack,
      ),
      severity: ToastSeverity.error,
    );
  } finally {
    catalog.dispose();
  }
}
