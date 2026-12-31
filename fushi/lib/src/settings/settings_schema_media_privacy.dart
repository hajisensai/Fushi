/// 「通用 › 作品隐私」：作品隐私分级（公开 / 私密 / 上锁）与 NSFW 的全局开关集中在
/// 这一个分区（拍板台 qiqSbvdxrk）。作品自己的分级与 NSFW 标记在作品菜单 › 隐私 里改
/// （`media_privacy_dialog.dart`），这里只放跨作品的开关：
/// - 显示已上锁的作品（本次会话，不持久化；打开要过口令 / 系统验证）；
/// - 解锁口令（设置 / 修改 / 删除；口令摘要随上锁标记同步，规则见
///   `media_lock_auth.dart`）；
/// - 清除已记住的压缩包密码（导入加密 zip / 7z / rar 时勾「记住密码」存下的口令，
///   拍板台 XjFxBeCmXV）；
/// - 模糊 NSFW 封面、制卡图片也模糊（原「外观 › NSFW 内容」两项，id 与偏好键不变）。
library;

import 'dart:async';

import 'package:fushi/src/media/privacy/media_backup_dialog.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';

import 'package:flutter/widgets.dart' show BuildContext, visibleForTesting;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/import/archive_password_prompt.dart';
import 'package:fushi/src/media/privacy/media_lock_dialogs.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/media/source_library/add_local_folder_source.dart';
import 'package:fushi/src/pages/implementations/secure_storage_unmerged_notice.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_page_reset.dart'
    show settingsSectionModifiedSummary;
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi_core/fushi_core.dart' show SourceLibraryKind;

SettingsSection buildMediaPrivacySection() => SettingsSection(
  id: 'general.section.media_privacy',
  presentation: SettingsSectionPresentation.collapsed,
  title: t.settings_media_privacy_section,
  footer: t.settings_media_privacy_footer,
  summaryBuilder: (SettingsContext c) =>
      settingsSectionModifiedSummary(buildMediaPrivacySection(), c),
  // 解锁状态是内存里的会话状态，不走偏好：本分组自己订阅，解锁 / 重新隐藏后
  // 开关立即跟上（另一处解锁也一样）。
  liveListenable: (SettingsContext _) => MediaLockSession.instance.unlocked,
  items: <SettingsItem>[
    SettingsSwitchItem(
      id: 'general.media_lock_show',
      title: t.settings_media_lock_show,
      subtitle: t.settings_media_lock_show_hint,
      icon: FushiIcons.lockOpen,
      // AI 助手拨不动：打开它等于替用户解锁。
      userOnly: true,
      value: (SettingsContext _) => MediaLockSession.instance.isUnlocked,
      onChanged: (SettingsContext settingsContext, bool value) async {
        if (!value) {
          MediaLockSession.instance.relock();
        } else {
          await unlockMediaLockSession(
            settingsContext.context,
            settingsContext.appModel.database,
          );
        }
        settingsContext.refresh();
      },
      defaultValue: false,
    ),
    SettingsActionItem(
      id: 'general.media_lock_passcode',
      title: t.settings_media_lock_passcode,
      subtitle: t.settings_media_lock_passcode_hint,
      icon: FushiIcons.lock,
      cli: const SettingsCliAction.unsupported(
        'The unlock passcode can only be set in the app (it must be verified '
        'and typed by the user).',
      ),
      // 改口令先验证机主（旧口令或系统验证），免得借手机的人顺手改掉；没口令但
      // 有同步来的锁时，没有系统验证就不许新设（否则就是后门）。
      onTap: (SettingsContext settingsContext) => unawaited(
        changeMediaLockPasscode(
          settingsContext.context,
          settingsContext.appModel.database,
        ),
      ),
    ),
    SettingsActionItem(
      id: 'general.media_lock_passcode_remove',
      title: t.settings_media_lock_passcode_remove,
      subtitle: t.settings_media_lock_passcode_remove_hint,
      icon: FushiIcons.delete,
      cli: const SettingsCliAction.unsupported(
        'The unlock passcode can only be removed in the app (the owner must '
        'verify first).',
      ),
      onTap: (SettingsContext settingsContext) => unawaited(
        removeMediaLockPasscode(
          settingsContext.context,
          settingsContext.appModel.database,
        ),
      ),
    ),
    for (final bool restore in <bool>[false, true])
      SettingsActionItem(
        id: restore
            ? 'general.media_backup_restore'
            : 'general.media_backup_create',
        visible: (_) => isDesktopPlatform,
        title: restore ? t.media_backup_restore : t.media_backup_create,
        subtitle: restore
            ? t.media_backup_restore_hint
            : t.media_backup_create_hint,
        icon: restore ? FushiIcons.importFile : FushiIcons.lock,
        cli: const SettingsCliAction.unsupported(
          'Requires local password entry and file selection.',
        ),
        onTap: (SettingsContext c) => unawaited(
          runMediaBackup(
            context: c.context,
            db: c.appModel.database,
            storage: c.appModel,
            restore: restore,
            addLockedMusicFolder: (String root) async =>
                (await addLocalFolderAsSource(
                  db: c.appModel.database,
                  transcribeAudiobook: null,
                  kind: SourceLibraryKind.music,
                  path: root,
                  locked: true,
                )).sourceId,
          ),
        ),
      ),
    SettingsActionItem(
      id: 'general.archive_passwords_clear',
      title: t.settings_archive_passwords_clear,
      subtitle: t.settings_archive_passwords_clear_hint,
      icon: FushiIcons.key,
      cli: SettingsCliAction(
        confirm: true,
        run: (SettingsContext _, Map<String, String> _) async {
          final ({int cleared, List<String> kept}) result =
              await forgetAllArchivePasswords();
          return <String, Object?>{
            'cleared': result.cleared,
            if (result.kept.isNotEmpty) 'not_cleared_files': result.kept,
          };
        },
      ),
      onTap: (SettingsContext settingsContext) =>
          unawaited(_clearArchivePasswords(settingsContext)),
    ),
    SettingsSwitchItem(
      id: 'appearance.nsfw_blur_covers',
      title: t.settings_nsfw_blur_covers,
      subtitle: t.settings_nsfw_blur_covers_hint,
      icon: FushiIcons.visibilityOff,
      value: (SettingsContext settingsContext) =>
          settingsContext.appModel.prefsRepo.blurNsfwCovers,
      onChanged: (SettingsContext settingsContext, bool value) async {
        await settingsContext.appModel.prefsRepo.setBlurNsfwCovers(value);
        settingsContext.refresh();
      },
      defaultValue: true,
    ),
    SettingsSwitchItem(
      id: 'appearance.nsfw_blur_card_images',
      title: t.settings_nsfw_blur_card_images,
      subtitle: t.settings_nsfw_blur_card_images_hint,
      icon: FushiIcons.ankiCard,
      value: (SettingsContext settingsContext) =>
          settingsContext.appModel.prefsRepo.blurNsfwCardImages,
      onChanged: (SettingsContext settingsContext, bool value) async {
        await settingsContext.appModel.prefsRepo.setBlurNsfwCardImages(value);
        settingsContext.refresh();
      },
      defaultValue: false,
    ),
  ],
);

/// 先确认再清；结果（清了几个 / 本来就没有 / 安全存储读不了）用一条提示告诉用户。
Future<void> _clearArchivePasswords(SettingsContext settingsContext) async {
  final bool confirmed = await showFushiConfirmDialog(
    context: settingsContext.context,
    title: t.archive_password_clear_confirm_title,
    message: t.archive_password_clear_confirm_body,
    icon: FushiIcons.key,
    destructive: true,
    nearTrigger: true,
  );
  if (!confirmed) return;
  final ({int cleared, List<String> kept}) result;
  try {
    result = await forgetAllArchivePasswords();
  } catch (e) {
    FushiToast.show(
      msg: t.archive_password_clear_failed(reason: e),
      severity: ToastSeverity.error,
    );
    return;
  }
  if (!settingsContext.context.mounted) return;
  await showArchivePasswordsClearResult(settingsContext.context, result);
}

/// 有清不掉的旧文件时，不能说「没有记住的密码」：先前清了几个照说，那些文件单独列出来。
@visibleForTesting
Future<void> showArchivePasswordsClearResult(
  BuildContext context,
  ({int cleared, List<String> kept}) result,
) async {
  if (result.cleared > 0) {
    FushiToast.show(
      msg: t.archive_password_cleared_toast(count: result.cleared),
      severity: ToastSeverity.success,
    );
  } else if (result.kept.isEmpty) {
    FushiToast.show(
      msg: t.archive_password_none_remembered,
      severity: ToastSeverity.neutral,
    );
  }
  if (result.kept.isEmpty) return;
  await showStoragePathsDialog(
    context: context,
    title: t.archive_password_leftover_title,
    body: t.archive_password_leftover_body(items: result.kept.join('\n')),
  );
}
