/// 工作台「删除有声版本」：确认 → [deleteMangaAudioVersion] → toast。删除本体（范围、
/// 忙卷拒绝、时序）在 `manga_audio_delete.dart`，与控制通道共用；这里只有确认框与提示。
library;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_delete.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_volume_busy.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// 删除结果对应的提示文案与级别（[MangaAudioDeletion.failedDirs] 非空 = 登记已删、
/// 有文件被占用没删掉）。
({String msg, ToastSeverity severity}) mangaAudioDeleteFeedback(
  MangaAudioDeletion deletion,
) => deletion.failedDirs.isEmpty
    ? (msg: t.manga_audio_delete_done, severity: ToastSeverity.success)
    : (msg: t.manga_audio_delete_files_failed, severity: ToastSeverity.warning);

/// 确认后删除 [bookKey] 的有声版本。返回是否删了（取消 / 忙 / 失败为 false）。
Future<bool> confirmAndDeleteMangaAudioVersion(
  BuildContext context, {
  required AudioProductionHost host,
  required String bookKey,
  required Future<void> Function(List<String> bookKeys) stopPlayback,
  MangaVolumeBusyCheck? busy,
}) async {
  final bool ok = await showFushiConfirmDialog(
    context: context,
    title: t.manga_audio_delete_title,
    message: t.manga_audio_delete_body,
    confirmLabel: t.manga_audio_delete_action,
    icon: FushiIcons.delete,
    destructive: true,
  );
  if (!ok) return false;
  final MangaAudioDeletion deletion;
  try {
    deletion = await deleteMangaAudioVersion(
      host,
      bookKey,
      busy: busy,
      stopPlayback: stopPlayback,
    );
  } on MangaVolumeBusyException {
    FushiToast.show(
      msg: t.manga_audio_delete_busy,
      severity: ToastSeverity.warning,
    );
    return false;
  } catch (e, st) {
    ErrorLogService.instance.log('MangaAudio.deleteAudioVersion', e, st);
    FushiToast.show(
      msg: t.manga_audio_delete_failed,
      severity: ToastSeverity.error,
    );
    return false;
  }
  final ({String msg, ToastSeverity severity}) feedback =
      mangaAudioDeleteFeedback(deletion);
  FushiToast.show(msg: feedback.msg, severity: feedback.severity);
  return true;
}
