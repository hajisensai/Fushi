// BUG-5940：「更改笔记类型」在大选区上不整批物化笔记。
//
// 修前：浏览器里全选一万多条 Fushi 卡片笔记 → 更改笔记类型，认源类型（sourceTypeOf）与预演
// （previewNoteTypeChange）各把整批笔记连同全部修改记录物化一遍，页面每改一次映射再整批预演一遍（旧的不取消、
// 在读工作池里并行），执行（changeNoteType）再物化一遍并攒出整批修改记录——实测 1 万条笔记 6 次快速改映射涨到
// 5.4 GB，用户机上 8.7 GB 后闪退。修后：认源类型只读笔记缓存的类型列，预演只读卡片缓存的几列（只有计数），执行
// 由内核逐块读、算、写（writeRetype，同 BUG-5176）。这里钉住三条路径在 Dart 侧物化的笔记数为 0，分块结果与整块
// 相同；写入结果与修前算法逐条相同由 srs_bulk_ops_equivalence_test.dart「更改笔记类型」钉住。
import 'dart:io';
import 'dart:math';

import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_note_type_store.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:test/test.dart';

import 'apkg/apkg_test_support.dart' show FakeFsrsEngine;
import 'support/srs_test_storage.dart';

const String kUid = '01928c3e-0000-7000-8000-0000000b5650';

/// 跨内核换类型一块（200 条）的边界。
const int kNotes = 205;

Future<SrsDbStore> _open() async {
  final Directory tmp = Directory.systemTemp.createTempSync('srs_5650_');
  addTearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // 句柄晚释放。
    }
  });
  final TestSrs srs = openTestSrsIn(tmp.path);
  return SrsDbStore.open(
    core: srs.core,
    profileUid: kUid,
    deviceId: 'dev',
    engine: const FakeFsrsEngine(),
    trustedClock: SrsTrustedClock(
      wallClockMs: () => 1780272000000,
      bootClockMs: () => 1780272000000,
    ),
    fallbackRolloverHour: () => 4,
  );
}

Future<List<String>> _addNotes(
  SrsDbStore s,
  SrsNoteTypeView type,
  int n,
  String prefix,
) async {
  for (int i = 0; i < n; i += 100) {
    await s.importDrafts(<SrsEventDraft>[
      for (int j = i; j < min(i + 100, n); j++)
        ...s.newNoteDrafts(
          noteTypeId: type.id,
          fieldsById: <String, String>{
            type.fields[0].id: '$prefix front $j',
            type.fields[1].id: '$prefix back $j',
          },
          guid: '$prefix-$j',
        ),
    ]);
  }
  return s.noteIdsOfType(type.id);
}

void main() {
  late SrsDbStore s;
  late SrsNoteTypeView from;
  late SrsNoteTypeView to;
  late List<String> ids;

  setUp(() async {
    s = await _open();
    from = (await s.noteType(
      await s.createStockNoteType(SrsStockNoteType.basicReversed, 'Reversed'),
    ))!;
    to = (await s.noteType(
      await s.createStockNoteType(SrsStockNoteType.basic, 'Basic'),
    ))!;
    ids = await _addNotes(s, from, kNotes, 'r');
    expect(ids, hasLength(kNotes));
    srsDebugMaxNotesPerRead = 0;
  });

  test('认源类型：不物化笔记，分块与整块相同；类型不一 / 笔记不存在照旧抛 ArgumentError', () async {
    expect((await s.sourceTypeOf(ids)).id, from.id);
    expect((await s.storeSourceTypeOf(ids, chunk: 3)).id, from.id);
    expect(srsDebugMaxNotesPerRead, 0);

    final List<String> other = await _addNotes(s, to, 1, 'b');
    expect(
      () => s.sourceTypeOf(<String>[...ids, other.single]),
      throwsA(isA<ArgumentError>()),
    );
    expect(
      () => s.sourceTypeOf(<String>[ids.first, 'no-such-note']),
      throwsA(
        isA<ArgumentError>().having(
          (ArgumentError e) => e.invalidValue,
          'invalidValue',
          'no-such-note',
        ),
      ),
    );
    expect(() => s.sourceTypeOf(const <String>[]), throwsArgumentError);
  });

  test('预演：只有卡片计数、不物化笔记，与字段映射无关；分块与整块相同', () async {
    final Map<String, String?> templateMap = srsDefaultTemplateMap(from, to);
    final SrsNoteTypeChangePreview whole = await s.previewNoteTypeChange(
      noteIds: ids,
      targetTypeId: to.id,
      templateMap: templateMap,
    );
    // 正向卡接到 Basic 的唯一模板，反向卡无处可去。
    expect(whole.from.id, from.id);
    expect(whole.to.id, to.id);
    expect(whole.linkedCards, kNotes);
    expect(whole.droppedCards, kNotes);
    final SrsNoteTypeChangePreview chunked = await s.storePreviewNoteTypeChange(
      noteIds: ids,
      targetTypeId: to.id,
      templateMap: templateMap,
      chunk: 7,
    );
    expect(chunked.linkedCards, whole.linkedCards);
    expect(chunked.droppedCards, whole.droppedCards);
    expect(srsDebugMaxNotesPerRead, 0);
  });

  test('执行：内核逐块换类型，Dart 侧物化的笔记数为 0；字段与复习历史随迁', () async {
    final String firstCard = SrsIds.card(ids.first, from.templates[0].id, 0);
    await s.answer(firstCard, 3);
    final SrsNoteView before = (await s.note(ids.first))!;
    // 字段对调，确认换的是内核按映射搬的值。
    final Map<String, String?> fieldMap = <String, String?>{
      to.fields[0].id: from.fields[1].id,
      to.fields[1].id: from.fields[0].id,
    };
    srsDebugMaxNotesPerRead = 0;
    await s.changeNoteType(
      noteIds: ids,
      targetTypeId: to.id,
      fieldMap: fieldMap,
      templateMap: srsDefaultTemplateMap(from, to),
    );
    expect(srsDebugMaxNotesPerRead, 0);

    expect(await s.noteIdsOfType(from.id), isEmpty);
    expect((await s.noteIdsOfType(to.id)).toSet(), ids.toSet());
    final SrsNoteView first = (await s.note(ids.first))!;
    expect(first.noteTypeId, to.id);
    expect(first.field(to.fields[0].id), before.field(from.fields[1].id));
    expect(first.field(to.fields[1].id), before.field(from.fields[0].id));
    final String newCard = SrsIds.card(ids.first, to.templates[0].id, 0);
    expect((await s.history(newCard)).all, isNotEmpty);
  });
}
