// v187 段 7（外部 PR #4665）：互联 host 的 progress-only 记录两表 `progress_only_books` /
// `progress_only_positions`（设计稿 docs/specs/2026-11-28-progress-only-books-design.md）。
// 纯建表：186 形状（新装库删掉两表、user_version 置 186）升上来建表、存量数据原样；表已在时
// 重跑幂等；新库 onCreate 自带。
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

const List<String> _tables = <String>[
  'progress_only_books',
  'progress_only_positions',
];

Future<Set<String>> _tableNames(FushiDatabase db) async => <String>{
  for (final QueryRow r
      in await db
          .customSelect("SELECT name FROM sqlite_master WHERE type = 'table'")
          .get())
    r.read<String>('name'),
};

Future<int> _userVersion(FushiDatabase db) async =>
    (await db.customSelect('PRAGMA user_version').getSingle()).read<int>(
      'user_version',
    );

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('fushi_v187_po_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  FushiDatabase open() =>
      FushiDatabase(tmp.path, hostContext: DatabaseHostContext.forTests());

  test('新库 onCreate 自带两表', () async {
    final FushiDatabase db = open();
    addTearDown(db.close);
    expect(await _tableNames(db), containsAll(_tables));
  });

  test('v186 → v187 建表，存量记录之外的数据原样；之后记录可读写', () async {
    final FushiDatabase seed = open();
    await seed.setPref('kept', 'v');
    for (final String t in _tables) {
      await seed.customStatement('DROP TABLE $t');
    }
    await seed.customStatement('PRAGMA user_version = 186');
    await seed.close();

    final FushiDatabase db = open();
    addTearDown(db.close);
    expect(await _userVersion(db), kFushiDbSchemaVersion);
    expect(await _tableNames(db), containsAll(_tables));
    expect(await db.getPref('kept'), 'v');
    expect(await db.countProgressOnlyRecords(), 0);
    await db.upsertProgressOnlyPosition(
      kind: ProgressOnlyPositionKind.video,
      itemKey: 'video/x',
      positionMs: 3,
      updatedAtMs: 4,
      createdAtMs: 4,
    );
    expect(await db.countProgressOnlyRecords(), 1);
  });

  test('表已在时重跑 v187 不报错、不动记录', () async {
    final FushiDatabase seed = open();
    await seed.upsertProgressOnlyBook(
      ProgressOnlyBooksCompanion.insert(
        bookKey: 'vol 1',
        sectionIndex: 1,
        normCharOffset: 2,
        updatedAt: 3,
        createdAt: 3,
      ),
    );
    await seed.customStatement('PRAGMA user_version = 186');
    await seed.close();

    final FushiDatabase db = open();
    addTearDown(db.close);
    expect(await _userVersion(db), kFushiDbSchemaVersion);
    expect((await db.getProgressOnlyBook('vol 1'))!.sectionIndex, 1);
  });
}
