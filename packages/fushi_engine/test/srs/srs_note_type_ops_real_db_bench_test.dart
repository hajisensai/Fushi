// 大库基准：笔记类型编辑器的各项写操作（加 / 改名 / 删字段、字段调序、改模板背面、浏览副字段、改名笔记类型、
// 改排序字段）在笔记最多的那个类型上各要多久，以及做完（改了行的都改回）之后笔记 / 卡片缓存表是否与做之前逐行相同。
//
// 手动跑（库目录复制一份再开，原件不动）：
//   FUSHI_SRS_NT_BENCH_DB=<新代库目录> FUSHI_SRS_NT_BENCH_TMP=<放副本的目录> FUSHI_SRS_NT_BENCH_PROFILE=<uid> \
//     dart tool/heavy.dart -- flutter test test/srs/srs_note_type_ops_real_db_bench_test.dart
// 不设环境变量时跳过。
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_note_type_store.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:test/test.dart';

import 'apkg/apkg_test_support.dart';
import 'support/srs_test_storage.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final String? src = Platform.environment['FUSHI_SRS_NT_BENCH_DB'];
  final String? tmpRoot = Platform.environment['FUSHI_SRS_NT_BENCH_TMP'];
  final String? uid = Platform.environment['FUSHI_SRS_NT_BENCH_PROFILE'];
  test(
    '基准：笔记类型编辑器的写操作',
    () async {
      final TestSrs srs = await openRealDataTestSrs(src!, tmpRoot: tmpRoot);
      final SrsDbStore store = await SrsDbStore.open(
        core: srs.core,
        profileUid: uid!,
        deviceId: 'dev',
        engine: const FakeFsrsEngine(),
        fallbackRolloverHour: () => 4,
      );
      final Map<String, int> counts = await store.noteCountsByType();
      final String typeId =
          (counts.entries.toList()..sort(
                (MapEntry<String, int> a, MapEntry<String, int> b) =>
                    b.value.compareTo(a.value),
              ))
              .first
              .key;
      Future<SrsNoteTypeView> type() async => (await store.noteType(typeId))!;
      final SrsNoteTypeView t0 = await type();
      stdout.writeln(
        'BENCH type "${t0.name}" notes=${counts[typeId]} '
        'fields=${t0.fields.length} templates=${t0.templates.length}',
      );
      final SrsFieldDef first = t0.fields.first;
      final List<String> notesBefore = derivedTableRows(srs.core, 'notes');
      final List<String> cardsBefore = derivedTableRows(srs.core, 'cards');

      Future<void> timed(String label, Future<void> Function() op) async {
        final Stopwatch sw = Stopwatch()..start();
        await op();
        stdout.writeln('BENCH $label ${sw.elapsedMilliseconds}ms');
      }

      // 对照：清掉笔记类型签名再做 = 改动前的行为（不知道签名，整类重算）。用户报的就是这三步。
      void forgetSignatures() => srs.core.debugExecRaw(
        "DELETE FROM derive_cfg WHERE key LIKE 'typeSig/%'",
      );
      late String probe;
      forgetSignatures();
      await timed('baseline addField', () async {
        probe = await store.addField(typeId, 'BenchProbe');
      });
      forgetSignatures();
      await timed(
        'baseline renameField',
        () => store.renameField(typeId, probe, 'BenchProbe2'),
      );
      forgetSignatures();
      await timed(
        'baseline deleteField',
        () => store.deleteField(typeId, probe),
      );
      await timed(
        'notesWithFieldContent (delete dialog)',
        () => store.notesWithFieldContent(typeId, first.id),
      );

      late String added;
      await timed('addField', () async {
        added = await store.addField(typeId, 'BenchExtra');
      });
      await timed(
        'renameField(new)',
        () => store.renameField(typeId, added, 'BenchExtra2'),
      );
      await timed('deleteField(new)', () => store.deleteField(typeId, added));
      // 首字段改名：这个牌组没显式设单词字段、按字段名认出 `Word`（BUG-5943），改名真改了每条笔记的 term_key——只有笔记
      // 部分签名变了，只重算笔记行里由类型派生的列，不写卡行、不重放、不重算统计。对照（清掉签名）= 整类重算。
      forgetSignatures();
      await timed(
        'baseline renameField(first, name-detected word field)',
        () => store.renameField(typeId, first.id, '${first.name}Bench'),
      );
      await timed(
        'renameField(first, back)',
        () => store.renameField(typeId, first.id, first.name),
      );
      await timed(
        'renameField(first, name-detected word field)',
        () => store.renameField(typeId, first.id, '${first.name}Bench'),
      );
      await timed(
        'renameField(first, back again)',
        () => store.renameField(typeId, first.id, first.name),
      );
      // 改排序字段：只改笔记行的 sort_field，同上只重算笔记行的这几列。
      final String second = t0.fields[1].id;
      forgetSignatures();
      await timed(
        'baseline setSortField',
        () => store.setSortField(typeId, second),
      );
      await timed(
        'setSortField(back)',
        () => store.setSortField(typeId, t0.sortFieldId),
      );
      await timed('setSortField', () => store.setSortField(typeId, second));
      await timed(
        'setSortField(back again)',
        () => store.setSortField(typeId, t0.sortFieldId),
      );
      // 正面按 ID 引用、又不是按名字认的角色字段：改名不改任何一行。
      final SrsFieldDef? plain = t0.fields
          .where((SrsFieldDef f) => f.name == 'Level')
          .firstOrNull;
      if (plain != null) {
        await timed(
          'renameField(referenced Level)',
          () => store.renameField(typeId, plain.id, 'LevelBench'),
        );
        await timed(
          'renameField(referenced Level, back)',
          () => store.renameField(typeId, plain.id, plain.name),
        );
      }
      final List<String> order = <String>[
        for (final SrsFieldDef f in t0.fields) f.id,
      ];
      final List<String> swapped = <String>[
        ...order.sublist(0, order.length - 2),
        order.last,
        order[order.length - 2],
      ];
      await timed(
        'reorderFields(last two)',
        () => store.reorderFields(typeId, swapped),
      );
      await timed(
        'reorderFields(back)',
        () => store.reorderFields(typeId, order),
      );
      final SrsTemplateDef tpl = t0.templates.first;
      await timed(
        'updateTemplate(back only)',
        () => store.updateTemplate(
          typeId,
          tpl.id,
          back: '${tpl.back}\n<!-- bench -->',
        ),
      );
      await timed(
        'setBrowseFields',
        () => store.setBrowseFields(typeId, <String>[t0.fields.last.id]),
      );
      await timed(
        'setBrowseFields(auto)',
        () => store.setBrowseFields(typeId, t0.browseFieldIds),
      );
      await timed(
        'renameNoteType',
        () => store.renameNoteType(typeId, '${t0.name} bench'),
      );
      // 编辑器每步写完重读（`_reload`）：这个类型 + 全部类型。写入让读缓存失效，第一次读走内核。
      await timed(
        'reload noteType (after write)',
        () => store.noteType(typeId),
      );
      await timed('reload noteTypes (after write)', () => store.noteTypes());
      await timed('noteType (cached)', () => store.noteType(typeId));

      // 做完（改了行的首字段改名、排序字段都已改回）之后笔记 / 卡片缓存行与做之前逐行相同（字段名 / 顺序 / 背面 / 副字段
      // 都不进行；调序只动了最后两个字段，首字段与排序字段没变）。
      expect(derivedTableRows(srs.core, 'notes'), notesBefore);
      expect(derivedTableRows(srs.core, 'cards'), cardsBefore);
      expect((await type()).fields.length, t0.fields.length);
    },
    skip: src == null || uid == null
        ? 'set FUSHI_SRS_NT_BENCH_DB and FUSHI_SRS_NT_BENCH_PROFILE'
        : false,
    timeout: const Timeout(Duration(hours: 1)),
  );
}
