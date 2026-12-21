/// 「导出有声书（M4B）」的交互流程：选保存位置 / 移动端分享、进度回调、成败提示。
///
/// 制作页与「已附加有声书」对话框共用这一份（界面是 `AudiobookM4bExportSection`）
/// ——导出能力对任何已入库的有声书都成立（TTS 制作的或用户导入的），不能只挂在
/// 制作页上，否则离开制作页就没有出口。
///
/// 音频文件不能直接拷贝拼接时（判定见 `audiobook_export_audio_plan.dart`），先弹
/// 确认框说明原因、目标参数、更慢且有损；用户取消就什么都不写。
library;

import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:fushi_engine/tts/render/tts_render_queue.dart'
    show TtsRenderCancelToken, TtsRenderCancelled;
import 'package:material_ui/material_ui.dart' show BuildContext, Text;
import 'package:fushi/src/storage/app_storage_areas.dart' show AppStorageArea;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_paths.dart'
    show appScratchDirectory;
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart' show XFile;

import 'package:fushi/src/media/audiobook/tts/studio/audiobook_export_audio_plan.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_audiobook_export.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_text.dart';
import 'package:fushi/src/utils/misc/fushi_share.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart'
    show showFushiConfirmDialog;
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';

/// 导出 [bookKey] 的有声书为 M4B：桌面选保存位置直接写；移动端写进 app 自管的
/// 暂存目录再走系统分享（暂存目录每次导出前清空，见
/// [prepareTtsAudiobookShareStagingDir]）。
///
/// [title] 为空时取库里的书名。用户取消保存框时不调 [onStart] 直接返回；否则先调
/// [onStart]，导出期间经 [onProgress] 报进度。要重新编码时在 [context] 上弹确认框
/// （[context] 已卸载按「不同意」处理）。[cancel] 触发时中止并提示已取消。失败只弹
/// 提示、不抛。
Future<void> runAudiobookM4bExport({
  required BuildContext context,
  required FushiDatabase database,
  required String bookKey,
  String? title,
  required void Function() onStart,
  bool aacCompatibility = false,
  required void Function(AudiobookExportProgress progress) onProgress,
  TtsRenderCancelToken? cancel,
}) async {
  final String bookTitle =
      title ?? (await database.getEpubBook(bookKey))?.title ?? '';
  final String fileName = ttsAudiobookExportFileName(bookTitle);
  final bool desktop = isDesktopPlatform;
  String? pickedPath;
  if (desktop) {
    // 只在桌面弹保存框（移动端走分享），默认文件名已带 .m4b；不传
    // FileType.custom 扩展名过滤（BUG-2099 的选择器纪律，同 collection_exporter）。
    final String? picked = await FilePicker.platform.saveFile(
      dialogTitle: t.audiobook_studio_export,
      fileName: fileName,
    );
    if (picked == null || picked.trim().isEmpty) return;
    pickedPath = picked;
  }
  onStart();
  try {
    final String outputPath = pickedPath ?? await _shareStagingPath(fileName);
    final String? written = await exportTtsAudiobookM4b(
      database: database,
      bookKey: bookKey,
      outputPath: outputPath,
      aacCompatibility: aacCompatibility,
      onProgress: onProgress,
      confirmReencode: (AudiobookExportReencode plan) async =>
          context.mounted && await _confirmReencode(context, plan),
      cancel: cancel,
    );
    if (written == null) return;
    if (desktop) {
      FushiToast.show(msg: t.audiobook_studio_export_done(path: written));
    } else {
      // 字幕与封面都封在 M4B 里（反馈 iUtGmIlZiD），只分享这一个文件。
      await FushiShare.shareFiles(<XFile>[
        XFile(written, mimeType: 'audio/mp4', name: p.basename(written)),
      ], subject: p.basename(written));
    }
  } on TtsRenderCancelled {
    FushiToast.show(msg: t.audiobook_export_cancelled);
  } on AudiobookExportFailure catch (failure) {
    FushiToast.show(
      msg: ttsAudiobookExportFailureText(failure.code, failure.message),
    );
  } on NativeLibraryUnavailableError {
    rethrow;
  } catch (e, stack) {
    ErrorLogService.instance.log('AudiobookExport', e, stack);
    FushiToast.show(
      msg: ttsAudiobookExportFailureText(
        'export_failed',
        t.audiobook_studio_failure_internal,
      ),
    );
  }
}

/// 重新编码确认框：原因逐条列出，说明目标参数、更慢、有损、不动原文件。
Future<bool> _confirmReencode(
  BuildContext context,
  AudiobookExportReencode plan,
) => showFushiConfirmDialog(
  context: context,
  icon: FushiIcons.warning,
  title: t.audiobook_export_reencode_title,
  content: Text(audiobookReencodeMessage(plan)),
  confirmLabel: t.audiobook_export_reencode_confirm,
);

/// 重新编码确认框的正文（原因每条一行 + 目标参数）。
String audiobookReencodeMessage(AudiobookExportReencode plan) =>
    t.audiobook_export_reencode_body(
      reasons: <String>[
        for (final AudiobookReencodeCause cause in plan.causes)
          '• ${audiobookReencodeCauseText(cause)}',
      ].join('\n'),
      format: audiobookReencodeTargetText(plan.target),
    );

/// 一条「为什么要重新编码」的文案。
String audiobookReencodeCauseText(AudiobookReencodeCause cause) {
  final String values = cause.values.join(', ');
  return switch (cause.reason) {
    AudiobookReencodeReason.aacCompatibility =>
      '${t.audiobook_export_aac_compatibility} ($values → AAC)',
    AudiobookReencodeReason.codecNotInM4b =>
      t.audiobook_export_reencode_reason_codec(codecs: values),
    AudiobookReencodeReason.mixedCodecs =>
      t.audiobook_export_reencode_reason_codecs(values: values),
    AudiobookReencodeReason.mixedQualifiers =>
      t.audiobook_export_reencode_reason_profiles(values: values),
    AudiobookReencodeReason.mixedSampleFormats =>
      t.audiobook_export_reencode_reason_sample_formats(values: values),
    AudiobookReencodeReason.mixedSampleRates =>
      t.audiobook_export_reencode_reason_sample_rates(
        values: cause.values.map((String v) => '$v Hz').join(', '),
      ),
    AudiobookReencodeReason.mixedChannelLayouts =>
      t.audiobook_export_reencode_reason_channels(values: values),
  };
}

/// 重新编码目标参数的文案（`44100 Hz, stereo, 128 kbps`）。
String audiobookReencodeTargetText(AudiobookReencodeTarget target) =>
    target.channels == 1
    ? t.audiobook_export_reencode_format_mono(
        rate: '${target.sampleRate}',
        kbps: '${target.bitrateKbps}',
      )
    : t.audiobook_export_reencode_format_stereo(
        rate: '${target.sampleRate}',
        kbps: '${target.bitrateKbps}',
      );

/// 移动端分享导出的输出路径：清掉上一次导出留下的暂存，再落在空的暂存目录里。
Future<String> _shareStagingPath(String fileName) async {
  final Directory staging = await prepareTtsAudiobookShareStagingDir(
    appScratchDirectory(AppStorageArea.ttsAudiobookShareStaging),
  );
  return p.join(staging.path, fileName);
}
