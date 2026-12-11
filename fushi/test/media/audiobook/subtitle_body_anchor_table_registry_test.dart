import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/audiobook/subtitle_body_anchor_remap.dart';
import 'package:test/test.dart';

/// 守卫：库里每张带书内锚点（`section_index` 列）的表都登记在字幕书正文重建的锚点迁移
/// 里——要么是 [SubtitleBodyAnchorTable] 的一项（`remapSubtitleBodyAnchors` 的 `switch`
/// 穷尽，处理器漏了编译不过），要么写进 [kSubtitleBodyAnchorTablesNotRemapped] 并写明
/// 为什么不迁。新增锚点表没登记，正文重建后它的锚点就随章号漂移（拍板台
/// design-srtbook-body-rebuild-anchor-remap），这里红。
void main() {
  test('带 section_index 列的表都登记了「按句子迁移」或不迁的原因', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final Set<String> anchorTables = <String>{
      for (final TableInfo<Table, Object?> table in db.allTables)
        if (table.$columns.any(
          (GeneratedColumn<Object> c) => c.$name == 'section_index',
        ))
          table.actualTableName,
    };
    final Set<String> remapped = <String>{
      for (final SubtitleBodyAnchorTable t in SubtitleBodyAnchorTable.values)
        t.sqlName,
    };
    final Set<String> exempt = kSubtitleBodyAnchorTablesNotRemapped.keys
        .toSet();

    expect(
      anchorTables.difference(remapped.union(exempt)),
      isEmpty,
      reason:
          '这些表有书内锚点却没登记：给 SubtitleBodyAnchorTable 加一项与处理器，'
          '或写进 kSubtitleBodyAnchorTablesNotRemapped 说明原因',
    );
    expect(
      remapped.union(exempt).difference(anchorTables),
      isEmpty,
      reason: '登记的表已不存在或没有 section_index 列：删掉这条登记',
    );
    expect(remapped.intersection(exempt), isEmpty);
    for (final String reason in kSubtitleBodyAnchorTablesNotRemapped.values) {
      expect(reason.trim(), isNotEmpty);
    }
  });
}
