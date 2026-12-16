import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/import/real_path_directory_picker.dart';
import 'package:fushi/src/media/privacy/media_lock_auth.dart';
import 'package:fushi/src/media/privacy/media_lock_dialogs.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/media/source_library/add_local_folder_source.dart';
import 'package:fushi/src/settings/settings_context.dart';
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

Future<void> runMediaBackup(
  SettingsContext settings, {
  required bool restore,
}) async {
  final BuildContext context = settings.context;
  final FushiDatabase db = settings.appModel.database;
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
            appModel: settings.appModel,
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
            appModel: settings.appModel,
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
            throw StateError('locked');
          }
          if (!restore) {
            if (await MediaLockAuth.forDatabase(db).passcode.verify(password)) {
              throw StateError('password reuse');
            }
            if (initiallyUnlocked && !MediaLockSession.instance.isUnlocked) {
              throw StateError('locked');
            }
            await LockedMusicBackup.create(
              db: db,
              archivePath: archive,
              passphrase: password,
            );
            return t.media_backup_created;
          }
          final String root = await LockedMusicBackup.restore(
            archivePath: archive,
            parentDirectory: parent,
            passphrase: password,
          );
          try {
            final AddLocalFolderResult added = await addLocalFolderAsSource(
              db: db,
              transcribeAudiobook: null,
              kind: SourceLibraryKind.music,
              path: root,
              locked: true,
            );
            final MediaSourceRow? row = added.sourceId == null
                ? null
                : await db.getMediaSourceById(added.sourceId!);
            if (row == null ||
                !row.isMusicLocked ||
                row.lastScanError != null) {
              return t.media_backup_partial;
            }
          } on Object {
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
  } on Object {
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
    if (!widget.restore && password.trim().runes.length < 12) {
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
    } on Object {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = t.media_backup_failed;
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
          child: SingleChildScrollView(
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
                  for (final bool repeat in <bool>[
                    false,
                    if (!widget.restore) true,
                  ])
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: FushiTextField(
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
