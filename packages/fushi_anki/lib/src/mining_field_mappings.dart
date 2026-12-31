import 'anki_models.dart';
import 'anki_note_handle.dart';

/// 一次制卡请求写进的那条**现存**笔记。新建一张卡时没有这个值（卡落进当前制卡落点）。
///
/// 覆写与「回到出处改卡」都按**被写的那条笔记自己的类型**渲染字段，所以「这张卡有没有
/// 字段要句子音频」「句子有没有字段接」也必须按它问，不能按当前制卡落点的笔记类型问
/// ——用户换过落点类型、或覆写范围为「全部」命中旧类型的卡时，两者不是同一种类型。
sealed class ExistingNoteTarget {
  const ExistingNoteTarget();

  /// 覆写：`updateMinedNote` 的笔记句柄。
  const factory ExistingNoteTarget.note(AnkiNoteHandle note) = ExistingNoteById;

  /// 回到出处改卡：带这个出处身份（`CardSourceLink.sourceId`）的那条笔记。
  const factory ExistingNoteTarget.source(String sourceId) =
      ExistingNoteBySource;
}

final class ExistingNoteById extends ExistingNoteTarget {
  const ExistingNoteById(this.note);

  final AnkiNoteHandle note;
}

final class ExistingNoteBySource extends ExistingNoteTarget {
  const ExistingNoteBySource(this.sourceId);

  final String sourceId;
}

/// 卡落进哪一处：映射从哪读、提示该指向哪里的设置，都由它定。
enum MiningCardStore {
  /// Anki（AnkiConnect / AnkiDroid / AnkiMobile / 内置同步客户端）。
  anki,

  /// Fushi 复习。
  review,
}

/// 一张卡实际要用的字段映射，连同它出自哪一处（两者由仓库一次答出，不会对不上）。
class MiningFieldMappings {
  const MiningFieldMappings({required this.store, required this.byField});

  final MiningCardStore store;

  /// 字段 → 模板（已叠上这一次的笔记类型 / 字段模板覆盖项）。键的口径归各后端
  /// （Anki 是字段名，复习是 fieldId），调用方只看值里的占位符。
  final Map<String, String> byField;

  bool get consumesSentence =>
      AnkiHandlebarOptions.anyFieldConsumesSentence(byField);

  bool get consumesCardImage =>
      AnkiHandlebarOptions.anyFieldConsumesCardImage(byField);

  bool get consumesSentenceAudio =>
      AnkiHandlebarOptions.anyFieldConsumesSentenceAudio(byField);
}
