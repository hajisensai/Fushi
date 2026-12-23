import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

class _SelectRecorder extends QueryInterceptor {
  final List<(String, List<Object?>)> selects = <(String, List<Object?>)>[];

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    selects.add((statement, List<Object?>.of(args)));
    return super.runSelect(executor, statement, args);
  }
}

/// `epub_books.uid` / `audiobooks.audiobook_id` 是 `WHERE … != ''` 的部分索引：按键查的
/// 读口真正发出的语句必须走得上它，不退回整表扫。
void main() {
  late FushiDatabase db;
  late _SelectRecorder recorder;

  setUp(() async {
    recorder = _SelectRecorder();
    db = FushiDatabase.forTesting(
      NativeDatabase.memory().interceptWith(recorder),
    );
    for (final (String key, String uid) in <(String, String)>[
      ('甲', 'uid-a'),
      ('乙', 'uid-b'),
      ('坏一', ''),
      ('坏二', ''),
    ]) {
      await db.customStatement(
        'INSERT INTO epub_books (book_key, uid, title, epub_path, extract_dir, '
        'chapter_count, chapters_json, toc_json, imported_at) '
        "VALUES (?, ?, ?, '', '', 0, '[]', '[]', 1)",
        <Object?>[key, uid, key],
      );
    }
  });

  tearDown(() => db.close());

  Future<String> planOf(Future<Object?> Function() read) async {
    recorder.selects.clear();
    await read();
    final (String sql, List<Object?> args) = recorder.selects.first;
    return (await db
            .customSelect(
              'EXPLAIN QUERY PLAN $sql',
              variables: <Variable<Object>>[
                for (final Object? a in args) Variable<Object>(a),
              ],
            )
            .get())
        .map((QueryRow r) => r.read<String>('detail'))
        .join(' / ');
  }

  test('按 uid 取书的读口都走部分索引', () async {
    final Map<String, Future<Object?> Function()> reads =
        <String, Future<Object?> Function()>{
          'getEpubBookByUid': () => db.getEpubBookByUid('uid-a'),
          'resolveEpubBookKeyByUid': () => db.resolveEpubBookKeyByUid('uid-a'),
          'bookProgressShapeOf': () => db.bookProgressShapeOf('uid-a'),
          'getEpubBookMetas(uids)': () =>
              db.getEpubBookMetas(uids: <String>['uid-a', 'uid-b']),
          'resolveEpubBookKeysForMembers': () =>
              db.resolveEpubBookKeysForMembers(<String>['uid-a', '乙']),
        };
    for (final MapEntry<String, Future<Object?> Function()> e
        in reads.entries) {
      final String plan = await planOf(e.value);
      expect(plan, contains('idx_epub_books_uid'), reason: '${e.key}: $plan');
      expect(plan, isNot(contains('SCAN epub_books')), reason: e.key);
    }
  });

  test('按 audiobook_id 取 audiobooks 行走部分索引', () async {
    final String plan = await planOf(
      () => (db.select(
        db.audiobooks,
      )..where((t) => t.audiobookId.equalsIndexedKey('bk:x'))).get(),
    );
    expect(plan, contains('idx_audiobooks_audiobook_id'));
  });

  test('空串不是键：查不到占位行', () async {
    expect(await db.getEpubBookByUid(''), isNull);
    expect(await db.getEpubBookMetas(uids: <String>['']), isEmpty);
  });

  test('成员键批量换算：uid 与旧行 bookKey 都认，不在本机的不出现，一条语句', () async {
    recorder.selects.clear();
    expect(
      await db.resolveEpubBookKeysForMembers(<String>['uid-a', '乙', '远端', '']),
      <String, String>{'uid-a': '甲', '乙': '乙'},
    );
    expect(recorder.selects, hasLength(1));
  });
}
