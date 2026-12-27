import 'package:flutter/widgets.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/sync/ssh_connection.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi_core/fushi_core.dart';

/// 跑用户亲手触发的一次连接 [run]；主机密钥变了就当场问要不要改信，确认后再试，不改信
/// 则原样抛出 [SshHostKeyChangedException]。后台流程不经这里，一律只拒绝。
Future<T> withSshHostKeyPrompt<T>({
  required BuildContext context,
  required FushiDatabase db,
  required Future<T> Function() run,
}) async {
  while (true) {
    try {
      return await run();
    } on SshHostKeyChangedException catch (e) {
      if (!context.mounted ||
          !await confirmTrustSshHostKey(context: context, db: db, change: e)) {
        rethrow;
      }
    }
  }
}

/// 主机密钥变了：把新旧指纹摆给用户，确认后改信新的。返回是否已改信。
Future<bool> confirmTrustSshHostKey({
  required BuildContext context,
  required FushiDatabase db,
  required SshHostKeyChangedException change,
}) async {
  final bool confirmed = await showFushiConfirmDialog(
    context: context,
    title: t.sync_host_key_changed_title,
    message: t.sync_host_key_changed_body(
      server: '${change.host}:${change.port}',
      trusted: change.trusted,
      offered: change.offered,
    ),
    confirmLabel: t.sync_host_key_trust,
    destructive: true,
  );
  if (!confirmed) return false;
  await trustSshHostKey(db, change.host, change.port, change.offered);
  return true;
}
