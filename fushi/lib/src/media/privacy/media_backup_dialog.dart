import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/import/external_storage_access.dart';
import 'package:fushi/src/media/import/real_path_directory_picker.dart';
import 'package:fushi/src/media/privacy/media_lock_auth.dart';
import 'package:fushi/src/media/privacy/media_lock_dialogs.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi_engine/sync/locked_music_backup.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:fushi/src/utils/components/settings_shared.dart'
    show SettingsFieldGroup;

/// 不把明文恢复到现有扫描根里，否则普通扫描可能比上锁登记更早发现文件。
Future<bool> isSeparateBackupDestination(FushiDatabase db, String path) async {
  if (path.replaceAll(r'\', '/').startsWith('//')) return false;
  final String parent = await Directory(path).resolveSymbolicLinks();
  if (parent.replaceAll(r'\', '/').startsWith('//')) return false;
  for (final MediaSourceRow row in await db.select(db.mediaSources).get()) {
    if (row.transport != 'local') continue;
    final Directory root = Directory(row.rootPath);
    final String source = await root.exists()
        ? await root.resolveSymbolicLinks()
        : root.absolute.path;
    if (p.equals(source, parent) || p.isWithin(source, parent)) return false;
  }
  return true;
}

/// 备份 / 恢复的业务中止（本次验证后会话被锁上、口令与上锁口令相同）：都是 [Exception]，
/// 与包内容 / 读写 / 口令错误一起由对话框显示成失败。
final class _MediaBackupRefused implements Exception {
  const _MediaBackupRefused(this.reason);

  final String reason;

  @override
  String toString() => 'MediaBackupRefused($reason)';
}

/// 备份 / 恢复失败给用户看的一句话。认得出的原因各说各的；其余（读写失败等）不带系统
/// 报错原文，只给通用提示。出问题的文件只写文件名，不写完整目录。
@visibleForTesting
String mediaBackupFailureMessage(Exception error) {
  if (error is! LockedMusicBackupException) return t.media_backup_failed;
  final String name = p.basename(error.path ?? '');
  return switch (error.failure) {
    LockedMusicBackupFailure.weakPassphrase => t.media_backup_password_hint,
    LockedMusicBackupFailure.noLockedFolders ||
    LockedMusicBackupFailure.noFiles => t.media_backup_failed,
    LockedMusicBackupFailure.pathTooLong => t.media_backup_error_path_too_long(
      name: name,
    ),
    LockedMusicBackupFailure.sourceChanged =>
      t.media_backup_error_source_changed(name: name),
    LockedMusicBackupFailure.unrecognized => t.media_backup_error_unrecognized,
    LockedMusicBackupFailure.newerFormat => t.media_backup_error_newer_format,
    LockedMusicBackupFailure.truncated => t.media_backup_error_truncated,
    LockedMusicBackupFailure.wrongPassphrase =>
      t.media_backup_error_wrong_password,
    LockedMusicBackupFailure.corrupt => t.media_backup_error_corrupt,
  };
}

/// 加密音乐备份的入口。[addLockedMusicFolder] 把恢复出来的目录登记成上锁的本地音乐来源，
/// 回新来源的 id（没登记成回 null）；由设置页注入，本文件不依赖来源库与设置装配。
Future<void> runMediaBackup({
  required BuildContext context,
  required FushiDatabase db,
  required ExternalStorageAccess storage,
  required Future<int?> Function(String root) addLockedMusicFolder,
  required bool restore,
}) async {
  try {
    // 只验证这一次操作，不改变曲库、历史、播放队列或其它窗口的可见性。
    if (!context.mounted ||
        !await ensureMediaLockMethod(context, db) ||
        !context.mounted) {
      return;
    }
    if (!await verifyMediaLockOwner(
          context,
          db,
          title: restore ? t.media_backup_restore : t.media_backup_create,
        ) ||
        !context.mounted) {
      return;
    }
    final bool initiallyUnlocked = MediaLockSession.instance.isUnlocked;
    final String? path = restore
        ? await pickRealFilePath(
            context: context,
            appModel: storage,
            allowedExtensions: const <String>{'fmbak'},
          )
        : await FilePicker.platform.saveFile(
            dialogTitle: t.media_backup_create,
            fileName: 'backup-${DateTime.now().millisecondsSinceEpoch}.fmbak',
            type: FileType.custom,
            allowedExtensions: const <String>['fmbak'],
          );
    if (path == null || !context.mounted) return;
    final String archive = restore || path.toLowerCase().endsWith('.fmbak')
        ? path
        : '$path.fmbak';
    final String? parent = restore
        ? await pickRealDirectoryPath(
            context: context,
            appModel: storage,
            dialogTitle: t.media_backup_destination,
          )
        : p.dirname(archive);
    if (parent == null || !context.mounted) return;
    if (!await isSeparateBackupDestination(db, parent)) {
      FushiToast.show(
        msg: t.media_backup_destination,
        severity: ToastSeverity.warning,
      );
      return;
    }
    if (!context.mounted ||
        (initiallyUnlocked && !MediaLockSession.instance.isUnlocked)) {
      return;
    }
    final String? result = await showAppDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => MediaBackupDialog(
        restore: restore,
        run: (String password) async {
          if (initiallyUnlocked && !MediaLockSession.instance.isUnlocked) {
            throw const _MediaBackupRefused('locked');
          }
          if (!restore) {
            if (await MediaLockAuth.forDatabase(db).passcode.verify(password)) {
              throw const _MediaBackupRefused('password reuse');
            }
            if (initiallyUnlocked && !MediaLockSession.instance.isUnlocked) {
              throw const _MediaBackupRefused('locked');
            }
            final LockedMusicBackupReport report =
                await LockedMusicBackup.create(
                  db: db,
                  archivePath: archive,
                  passphrase: password,
                );
            return report.skipped == 0
                ? t.media_backup_created
                : t.media_backup_created_skipped(n: report.skipped);
          }
          final String root = await LockedMusicBackup.restore(
            archivePath: archive,
            parentDirectory: parent,
            passphrase: password,
          );
          // 文件已解出来；登记 / 扫描失败只算部分完成（明文在用户选的目录里，不回滚）。
          try {
            final int? sourceId = await addLockedMusicFolder(root);
            final MediaSourceRow? row = sourceId == null
                ? null
                : await db.getMediaSourceById(sourceId);
            if (row == null ||
                !row.isMusicLocked ||
                row.lastScanError != null) {
              return t.media_backup_partial;
            }
          } on Exception {
            return t.media_backup_partial;
          }
          return t.media_backup_restored;
        },
      ),
    );
    if (result != null) {
      FushiToast.show(
        msg: result,
        severity: result == t.media_backup_partial
            ? ToastSeverity.warning
            : ToastSeverity.success,
      );
    }
  } on Exception {
    FushiToast.show(msg: t.media_backup_failed, severity: ToastSeverity.error);
  }
}

class MediaBackupDialog extends StatefulWidget {
  const MediaBackupDialog({
    super.key,
    required this.restore,
    required this.run,
  });
  final bool restore;
  final Future<String> Function(String password) run;
  @override
  State<MediaBackupDialog> createState() => _MediaBackupDialogState();
}

class _MediaBackupDialogState extends State<MediaBackupDialog> {
  final TextEditingController _password = TextEditingController();
  final TextEditingController _confirm = TextEditingController();
  bool _busy = false;
  String? _error;
  @override
  void dispose() {
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final String password = _password.text;
    if (!widget.restore && !LockedMusicBackup.acceptsPassphrase(password)) {
      setState(() => _error = t.media_backup_password_hint);
      return;
    }
    if (!widget.restore && password != _confirm.text) {
      setState(() => _error = t.media_lock_passcode_mismatch);
      return;
    }
    if (password.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    _password.clear();
    _confirm.clear();
    try {
      final String result = await widget.run(password);
      if (mounted) Navigator.of(context).pop(result);
    } on Exception catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = mediaBackupFailureMessage(error);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final String title = widget.restore
        ? t.media_backup_restore
        : t.media_backup_create;
    return PopScope<String>(
      canPop: !_busy,
      child: FushiAlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (_busy) ...<Widget>[
                const FushiLinearProgressIndicator(),
                Text(t.media_backup_busy),
              ] else ...<Widget>[
                Text(
                  widget.restore
                      ? t.media_backup_restore_hint
                      : t.media_backup_password_hint,
                ),
                const SizedBox(height: 12),
                SettingsFieldGroup(
                  bottomSpacing: 0,
                  fields: <Widget>[
                    for (final bool repeat in <bool>[
                      false,
                      if (!widget.restore) true,
                    ])
                      FushiTextField(
                        key: ValueKey<String>(
                          repeat ? 'backup-confirm' : 'backup-password',
                        ),
                        controller: repeat ? _confirm : _password,
                        labelText: repeat
                            ? t.media_lock_passcode_confirm_label
                            : t.media_backup_password,
                        obscureText: true,
                        autocorrect: false,
                        showInputAssist: false,
                        autofocus: !repeat,
                        textInputAction: repeat || widget.restore
                            ? TextInputAction.done
                            : TextInputAction.next,
                        onSubmitted: repeat || widget.restore
                            ? (_) => unawaited(_submit())
                            : null,
                      ),
                  ],
                ),
                if (_error != null)
                  Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
              ],
            ],
          ),
        ),
        actions: <Widget>[
          adaptiveDialogAction(
            context: context,
            onPressed: _busy ? null : () => Navigator.of(context).pop(),
            child: Text(t.dialog_cancel),
          ),
          adaptiveDialogAction(
            context: context,
            isDefaultAction: true,
            onPressed: _busy ? null : () => unawaited(_submit()),
            child: Text(title),
          ),
        ],
      ),
    );
  }
}
