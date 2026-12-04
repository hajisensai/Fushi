import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/audiobook_session_launcher.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// 「登记的音频缺文件、有声书不起会话」给用户看的那一句话——所有起会话的入口
/// （阅读器开书、阅读器听书按钮 / B 键、书架「后台听书」）共用这一份，不各写各的。
///
/// 第一行说缺的是哪个文件（文件名 + 「第 N 个，共 M 个」），第二行说怎么修：书架卡
/// 菜单上有「音频文件丢失 · 重新定位文件」时指过去（动作名直接取那一项的文案，改名
/// 不会漂），否则只能重新导入音频。
String audiobookAudioIncompleteMessage(AudiobookLaunchAudioIncomplete refusal) {
  final AudiobookMissingFile first = refusal.missing.first;
  final String what = refusal.missing.length == 1
      ? t.audiobook_launch_file_missing(
          position: first.position,
          total: refusal.total,
          name: first.fileName,
        )
      : t.audiobook_launch_files_missing(
          count: refusal.missing.length,
          total: refusal.total,
          position: first.position,
          name: first.fileName,
        );
  final String fix = refusal.relocatableFromShelf
      ? t.audiobook_launch_missing_fix_relocate(
          action: '${t.audiobook_audio_missing} · ${t.audiobook_relocate}',
        )
      : t.audiobook_launch_missing_fix_reimport;
  return '$what\n$fix';
}

/// 弹出 [audiobookAudioIncompleteMessage]（错误语气的 toast，不挡操作）。
void showAudiobookAudioIncomplete(AudiobookLaunchAudioIncomplete refusal) {
  FushiToast.show(
    msg: audiobookAudioIncompleteMessage(refusal),
    severity: ToastSeverity.error,
  );
}
