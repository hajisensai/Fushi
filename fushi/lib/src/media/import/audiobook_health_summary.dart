import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_engine/media/audiobook/audiobook_cue_file_split.dart'
    show CueFileSplitFailed;

/// 把 [AudiobookHealth] 压成一段 toast 尾巴；notApplicable/unrun/running 返回
/// null 省掉冗余提示。书/有声书两个导入对话框共用（原各持一份逐字相同副本，
/// 后寄生在 book_import_dialog.dart，迁出到共享目录——审计 §1-K）。
String? summarizeAudiobookHealth(AudiobookHealth h) {
  switch (h.kind) {
    case HealthKind.ok:
    case HealthKind.partial:
    case HealthKind.failed:
      final int pct = h.ratePct ?? 0;
      return t.health_match_summary(pct: pct);
    case HealthKind.notApplicable:
    case HealthKind.unrun:
    case HealthKind.running:
      return null;
  }
}

/// 导入 / 重新导入时单时间轴字幕的 cue 没能分到各音频文件（有文件探不出时长，
/// BUG-5957）给用户看的一句提示：书照常入库，但第 2 个文件起的句子对不上。
String summarizeCuesNotSplit(CueFileSplitFailed failure) =>
    t.audiobook_cue_split_failed(files: failure.unprobedFileNames.join(', '));
