// SrsDbStore.attentionCounts（牌组列表顶栏的冲突角标）：一条读命令给出的各个数，与冲突页列出的五份清单逐份相同——
// 同步冲突、扣着的删除、待确认的设备、重复建议、待裁决的笔记。
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_devices.dart';
import 'package:fushi_engine/srs/srs_duplicate_notes.dart';
import 'package:fushi_engine/srs/srs_storage.dart';
import 'package:fushi_engine/srs/sync2/srs_location_store.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:test/test.dart';

import 'support/srs_query_counter.dart';
import 'support/srs_sync2_peers.dart';
import 'support/srs_test_storage.dart';

const String kProfile = '01928c3e-0000-7000-8000-0000000000af';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  Future<SrsDbStore> device(String id) async {
    final SrsStorage st = await openTestSrsStorage();
    return SrsDbStore.open(
      core: st.core,
      profileUid: kProfile,
      deviceId: id,
      engine: FfiFsrsEngine.create(),
    );
  }

  Future<String> addNote(SrsDbStore s, String expression) => s.createNote(
    noteTypeId: s.lapisNoteTypeId,
    fieldsById: <String, String>{
      srsLapisFieldId(kProfile, 'Expression'): expression,
      srsLapisReadingFieldId(kProfile): 'よみ$expression',
    },
  );

  /// 逐份清单取长度（冲突页读的就是它们）。
  Future<List<int>> listed(SrsDbStore s) async => <int>[
    (await s.syncConflicts()).length,
    (await s.sync2Conflicts()).length,
    srsDeviceViewsOf(
      await s.sync2Status(),
    ).where((SrsDeviceView d) => d.needsTrust).length,
    (await s.duplicateNoteGroups()).length,
    (await s.notesPendingDecision()).length,
  ];

  Future<List<int>> counted(SrsDbStore s) async {
    final SrsAttentionCounts c = await s.attentionCounts();
    final List<int> out = <int>[
      c.conflicts,
      c.held,
      c.devices,
      c.duplicates,
      c.pending,
    ];
    expect(c.total, out.fold<int>(0, (int a, int b) => a + b));
    return out;
  }

  test('五类都有时逐类与清单相同，且只发一条读命令；处理掉之后跟着变', () async {
    final SrsMemoryLocationStore loc = SrsMemoryLocationStore();
    final SrsDbStore a = await device('A');
    final SrsDbStore b = await device('B');
    final String deleted = await addNote(a, '魚');
    final String flagged = await addNote(a, '鳥');
    final String content = await addNote(a, '獣');
    await addNote(a, '雪');
    await addNote(b, '雪');
    expect(await counted(a), <int>[0, 0, 0, 0, 0]);
    await srsSyncPeers(<SrsDbStore>[a, b], loc);
    // 离线并发：删除撞修改、同一张卡各打各的标志、同一个字段各改各的。
    await a.deleteNote(deleted);
    await b.updateNote(
      deleted,
      fieldsById: <String, String>{srsLapisFieldId(kProfile, 'Sentence'): 'B'},
    );
    final String card = (await a.cardsOfNote(flagged)).first.id;
    await a.setFlag(card, 1);
    await b.setFlag(card, 2);
    for (final SrsDbStore s in <SrsDbStore>[a, b]) {
      await s.updateNote(
        content,
        fieldsById: <String, String>{
          srsLapisFieldId(kProfile, 'Sentence'): 'from ${s.sync2Device}',
        },
      );
    }
    await srsSyncPeers(<SrsDbStore>[a, b], loc);

    final List<int> want = await listed(a);
    expect(want, everyElement(greaterThan(0)), reason: '场景要覆盖每一类：$want');
    final SrsReadCounter reads = SrsReadCounter();
    expect(await counted(a), want);
    expect(reads.counts, <String, int>{'attention': 1});
    expect(await counted(b), await listed(b));

    await a.sync2Trust(b.sync2Device!, trust: true);
    await a.dismissDuplicates((await a.duplicateNoteGroups()).single.noteIds);
    final List<int> after = await listed(a);
    expect(after[2], 0);
    expect(after[3], 0);
    expect(await counted(a), after);
  });
}
