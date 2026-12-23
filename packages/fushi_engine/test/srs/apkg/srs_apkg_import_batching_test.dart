// 导入分批落库（BUG-6382）：批数、叫停后重导与一次导完相同、前一批失败后一批不落、两批之间放行别处的写入。断言次数与内容，
// 不断言耗时。内核一侧「整批写与逐条写相同」在 native/fushi_fsrs/src/store/gen4/cmd/import_run_tests.rs。
import 'dart:convert' show JsonUnsupportedObjectError;
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:fushi_core/fushi_core.dart' show SrsCardCacheRow;
import 'package:fushi_engine/srs/apkg/srs_apkg_import.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_op_ledger.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:test/test.dart';

import 'apkg_test_support.dart';
import 'srs_apkg_import_test.dart'
    show
        crtSecs,
        kBasic,
        kDeckJp,
        kDeckLang,
        kFullOptions,
        legacyDconf,
        legacyDecks,
        legacyModels,
        ms;

const String _uid = '01928c3e-0000-7000-8000-0000000a6382';
const int _notes = 800;
const int _logsPerCard = 8;
final int _now = ms(2026, 7, 1);

/// [_notes] 条笔记、每条两张卡、每张 [_logsPerCard] 条日志：每条笔记二十条上下的事件，超过两批。
Uint8List _package() {
  final int base = ms(2026, 1, 1);
  return zipOf(<String, List<int>>{
    'collection.anki21': buildLegacyCollection(
      crtSecs: crtSecs,
      conf: <String, Object?>{'rollover': 4, 'localOffset': 0, 'fsrs': true},
      models: legacyModels(),
      decks: legacyDecks(),
      dconf: legacyDconf(),
      notes: <FxNote>[
        for (int i = 0; i < _notes; i++)
          FxNote(
            id: base + i,
            guid: 'batch-$i',
            mid: kBasic,
            fields: <String>['語$i', '意味$i'],
            tags: <String>['bench'],
            cards: <FxCard>[
              for (int ord = 0; ord < 2; ord++)
                FxCard(
                  id: (base + i) * 2 + ord,
                  ord: ord,
                  did: ord == 0 ? kDeckJp : kDeckLang,
                  type: 2,
                  queue: 2,
                  due: 300 + i % 60,
                  ivl: 30,
                  factor: 2500,
                  reps: _logsPerCard,
                  revlog: <FxRevlog>[
                    for (int k = 0; k < _logsPerCard; k++)
                      FxRevlog(
                        base + k * 86400000 + i * 40 + ord * 17,
                        type: k == 0 ? 0 : 1,
                        ease: 3,
                        ivl: k == 0 ? -600 : 3 * k,
                      ),
                  ],
                ),
            ],
          ),
      ],
    ),
    'media': '{}'.codeUnits,
  });
}

Future<SrsDbStore> _store() =>
    openTestStore(profileUid: _uid, deviceId: 'a', now: () => _now);

Future<SrsImportReport> _import(
  SrsDbStore s,
  Uint8List bytes, {
  bool Function()? shouldStop,
}) => importAnkiPackage(
  store: s,
  bytes: bytes,
  storeMedia: (String name, Uint8List _, String _) async => name,
  options: kFullOptions,
  zstdDecompress: (Uint8List _) => null,
  shouldStop: shouldStop,
);

/// 卡片缓存行与每条日志，排好序（两个库各导同一个包应当相同）。
Future<List<String>> _content(SrsDbStore s) async {
  final List<SrsCardCacheRow> cards = await s.allCardRows();
  final List<String> out = <String>[
    for (final SrsCardCacheRow c in cards) c.toString(),
    ...await s.entityIds(SrsEntityKind.note),
  ]..sort();
  return out;
}

int _batches() => SrsOpLedger.debugWindow()['core:import_drafts']?.count ?? 0;

SrsEventDraft _deck(String id) => SrsReadyDraft(
  SrsEntityEvent(
    SrsEntityRecord(
      id: id,
      profileUid: _uid,
      kind: SrsEntityKind.deck,
      payload: const <String, Object?>{'createdAt': 0},
    ),
  ),
);

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test('按事件数分批，叫停后重导与一次导完相同', () async {
    final Uint8List bytes = _package();
    final SrsDbStore whole = await _store();
    SrsOpLedger.reset();
    final SrsImportReport rep = await _import(whole, bytes);
    expect(rep.notesAdded, _notes);
    expect(rep.cardsAdded, _notes * 2);
    final int batches = _batches();
    expect(batches, inInclusiveRange(2, 4), reason: '一条笔记二十来条事件，八千条事件一批');

    final SrsDbStore stopped = await _store();
    SrsOpLedger.reset();
    // 读到一半（第一批已经交去落库、第二批正在攒）叫停：攒着的完整笔记落下再停。
    int checks = 0;
    await expectLater(
      _import(stopped, bytes, shouldStop: () => ++checks >= _notes ~/ 2 + 50),
      throwsA(isA<SrsImportStopped>()),
    );
    final int landed = (await stopped.entityIds(SrsEntityKind.note)).length;
    expect(landed, inExclusiveRange(0, _notes));
    expect(
      (await stopped.allCardRows()).length,
      landed * 2,
      reason: '落下的都是完整的笔记',
    );
    final SrsImportReport again = await _import(stopped, bytes);
    expect(again.notesAdded, _notes - landed);
    expect(await _content(stopped), await _content(whole));
  });

  test('这一批编码失败：等前一批落完后原样抛出，这一批不落', () async {
    final SrsDbStore s = await _store();
    const String a = '0193a1b2-0000-7000-8000-00000000b001';
    const String b = '0193a1b2-0000-7000-8000-00000000b002';
    final SrsEventDraft unencodable = SrsEditDraft(
      SrsEntityKind.deck,
      b,
      'name',
      Object(),
    );
    final Future<void> first = s.importDrafts(<SrsEventDraft>[_deck(a)]);
    await expectLater(
      s.importDrafts(<SrsEventDraft>[_deck(b), unencodable], after: first),
      throwsA(isA<JsonUnsupportedObjectError>()),
    );
    final Set<String> decks = (await s.entityIds(SrsEntityKind.deck)).toSet();
    expect(decks, contains(a));
    expect(decks, isNot(contains(b)));

    // 两边都失败：只抛一个，另一个不成为没人接的异步错误（那会让本用例失败）。
    await expectLater(
      s.importDrafts(<SrsEventDraft>[
        unencodable,
      ], after: Future<void>.error(StateError('earlier batch'))),
      throwsA(anyOf(isStateError, isA<JsonUnsupportedObjectError>())),
    );
  });

  test('前一批失败，后一批不落；两批之间放行别处的写入', () async {
    final SrsDbStore s = await _store();
    const String a = '0193a1b2-0000-7000-8000-00000000a001';
    const String b = '0193a1b2-0000-7000-8000-00000000a002';
    const String c = '0193a1b2-0000-7000-8000-00000000a003';
    Future<bool> has(String id) async =>
        (await s.entityIds(SrsEntityKind.deck)).contains(id);

    await expectLater(
      s.importDrafts(<SrsEventDraft>[
        _deck(a),
      ], after: Future<void>.error(StateError('earlier batch'))),
      throwsStateError,
    );
    expect(await has(a), isFalse);

    // 先占着写队列，等三个都排上：第一批、别处的写入、第二批。
    final Future<void> first = s.importDrafts(<SrsEventDraft>[_deck(b)]);
    final Future<void> second = s.importDrafts(<SrsEventDraft>[
      _deck(c),
    ], after: first);
    final (bool, bool) seen = await s.runExclusive(
      () async => (await has(b), await has(c)),
    );
    await second;
    expect(seen, (true, false), reason: '别处的写入插在两批之间');
    expect(await has(c), isTrue);
  });
}
