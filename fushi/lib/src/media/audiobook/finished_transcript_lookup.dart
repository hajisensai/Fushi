/// 按「音频文件 + 语言」找转录引擎已经转完的字幕（还没挂到书上的也找得到）。
///
/// 产物目录按「文件名 + 字节数 + 引擎 / 模型 + 语言」派生，所以音频要还在原处、没换过。
/// 纯查找，不改任何东西；与设计系统无关。
library;

import 'dart:io';

import 'package:fushi_asr_core/asr_core.dart';

/// 一份转完的字幕：[srtPath] 是任务目录里的原始听写稿。
typedef FinishedTranscript = ({String srtPath, AsrLanguage language});

/// 在 [services]（设备端、系统语音、云端）里找 [audioPaths] 转完的字幕；没有为 null。
///
/// [language] 为 null 时看全部已登记的语言。有好几份时取最近转完的那份。
Future<FinishedTranscript?> findFinishedTranscript({
  required List<String> audioPaths,
  required Iterable<AsrTranscriptionService> services,
  AsrLanguage? language,
}) async {
  FinishedTranscript? newest;
  DateTime? newestAt;
  for (final AsrTranscriptionService service in services) {
    for (final AsrLanguage candidate
        in language == null
            ? AsrLanguage.registered
            : <AsrLanguage>[language]) {
      final String? srt = await service.finishedSrtPath(audioPaths, candidate);
      if (srt == null) continue;
      final DateTime at = await File(srt).lastModified();
      if (newestAt != null && !at.isAfter(newestAt)) continue;
      newest = (srtPath: srt, language: candidate);
      newestAt = at;
    }
  }
  return newest;
}
