import 'package:drift/drift.dart';

import 'tables.dart';

// ── 制卡历史的释义（schema v190）──────────────────────────────────────
//
// 一条制卡释义平均 86 KB，其中约八成是词典 `<style>` 正文，而不同的样式全库只有几份。
// 原来整份内嵌在 `mined_sentences.glossary`：读这张表的任何一列都要翻过它的溢出页。
// 现在 `mined_sentences` 只剩瘦列，释义拆成三张表，读写与拼回的唯一实现是
// `mined_glossary_store.dart`：
//
// - `mined_glossaries`：每条历史的释义标记，长样式的正文已抽走（标签留在原处）；
// - `mined_glossary_styles`：样式正文，按内容去重；
// - `mined_glossary_style_refs`：哪条释义的哪个位置插哪份样式。
//
// 生命周期全由库内约束保证，删除路径不用各自清理：删历史行（单删 / 清空 / 超额修剪 /
// 备份裁剪）级联删释义与引用，引用删光的样式由触发器回收
// （[kMinedGlossaryStyleGcTrigger]）。

/// 一条制卡历史的释义标记。没有行 = 这条历史没有释义（空串）。
@DataClassName('MinedGlossaryRow')
class MinedGlossaries extends Table {
  IntColumn get minedSentenceId =>
      integer().references(MinedSentences, #id, onDelete: KeyAction.cascade)();

  /// 释义 HTML，按 `mined_glossary_style_refs` 抽走长样式的正文；没有引用时就是原文。
  TextColumn get markup => text()();

  @override
  Set<Column> get primaryKey => <Column>{minedSentenceId};
}

/// 去重后的样式正文。
@DataClassName('MinedGlossaryStyleRow')
class MinedGlossaryStyles extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// 正文 UTF-8 的 SHA-256（十六进制）：去重键，也是跨库（备份合并）对齐的身份。
  TextColumn get contentHash => text().unique()();
  TextColumn get css => text()();
}

/// 释义标记里抽走的一段样式。
@DataClassName('MinedGlossaryStyleRefRow')
@TableIndex(
  name: 'idx_mined_glossary_style_refs_style',
  columns: <Symbol>{#styleId},
)
class MinedGlossaryStyleRefs extends Table {
  IntColumn get minedSentenceId => integer().references(
    MinedGlossaries,
    #minedSentenceId,
    onDelete: KeyAction.cascade,
  )();

  /// 样式正文插回 `markup` 的位置（UTF-16 码元下标，按抽走之后的标记算）。
  IntColumn get position => integer()();
  IntColumn get styleId => integer().references(MinedGlossaryStyles, #id)();

  @override
  Set<Column> get primaryKey => <Column>{minedSentenceId, position};

  @override
  bool get withoutRowId => true;
}

const String kMinedGlossaryStyleGcTriggerName = 'trg_mined_glossary_style_gc';

/// 最后一处引用删掉（含外键级联）时回收样式。
const String kMinedGlossaryStyleGcTrigger =
    'CREATE TRIGGER $kMinedGlossaryStyleGcTriggerName '
    'AFTER DELETE ON mined_glossary_style_refs '
    'WHEN NOT EXISTS (SELECT 1 FROM mined_glossary_style_refs '
    'WHERE style_id = OLD.style_id) '
    'BEGIN DELETE FROM mined_glossary_styles WHERE id = OLD.style_id; END';

/// 建释义表的触发器（新装库与 v190 共用；重跑幂等）。
Future<void> createMinedGlossaryTriggers(Migrator m) async {
  await m.database.customStatement(
    'DROP TRIGGER IF EXISTS $kMinedGlossaryStyleGcTriggerName',
  );
  await m.createTrigger(
    Trigger(kMinedGlossaryStyleGcTrigger, kMinedGlossaryStyleGcTriggerName),
  );
}
