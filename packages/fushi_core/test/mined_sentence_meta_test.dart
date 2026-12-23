import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

class _SelectRecorder extends QueryInterceptor {
  final List<String> selects = <String>[];

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    selects.add(statement);
    return super.runSelect(executor, statement, args);
  }
}

void main() {
  late FushiDatabase db;
  late _SelectRecorder recorder;

  setUp(() {
    recorder = _SelectRecorder();
    db = FushiDatabase.forTesting(
      NativeDatabase.memory().interceptWith(recorder),
    );
  });

  tearDown(() => db.close());

  Future<void> insertAt(String expression, int createdAt) => db
      .into(db.minedSentences)
      .insert(
        MinedSentencesCompanion.insert(
          source: 'book',
          dateKey: '2026-01-01',
          expression: Value<String>(expression),
          glossary: Value<String>('释义 $expression'),
          createdAt: createdAt,
        ),
      );

  test('瘦投影 = 整行去掉释义：每一列都在、值一致，只多读不到 glossary', () async {
    await db.addMinedSentence(
      source: 'book',
      dateKey: '2026-01-01',
      expression: '猫',
      reading: 'ねこ',
      glossary: '<style>x</style>cat',
      sentence: '吾輩は猫である',
      documentTitle: '题',
      chapterLabel: '一',
      bookKey: 'k',
      sectionIndex: 1,
      normCharOffset: 2,
      normCharLength: 3,
      note: (noteId: 7, collection: 'c'),
    );
    await db.addMinedSentence(
      source: 'video',
      dateKey: '2026-01-02',
      positionMs: 4,
      durationMs: 5,
      pageIndex: 6,
    );
    final List<MinedSentenceRow> rows = await db.getAllMinedSentences();
    recorder.selects.clear();
    final List<MinedSentenceMeta> metas = await db.getMinedSentenceMetas();

    expect(recorder.selects, hasLength(1));
    expect(recorder.selects.single, isNot(contains('glossary')));
    for (final GeneratedColumn<Object> c in db.minedSentences.$columns) {
      if (c.name == 'glossary') continue;
      expect(
        recorder.selects.single,
        contains('"${c.name}"'),
        reason: '新增的列要进瘦投影（${c.name}）',
      );
    }
    List<Object?> ofRow(MinedSentenceRow r) => <Object?>[
      r.id, r.expression, r.reading, r.sentence, r.source, r.documentTitle, //
      r.chapterLabel, r.bookKey, r.sectionIndex, r.normCharOffset, //
      r.normCharLength, r.positionMs, r.durationMs, r.pageIndex, r.noteId, //
      r.ankiCollection, r.dateKey, r.createdAt,
    ];
    List<Object?> ofMeta(MinedSentenceMeta r) => <Object?>[
      r.id, r.expression, r.reading, r.sentence, r.source, r.documentTitle, //
      r.chapterLabel, r.bookKey, r.sectionIndex, r.normCharOffset, //
      r.normCharLength, r.positionMs, r.durationMs, r.pageIndex, r.noteId, //
      r.ankiCollection, r.dateKey, r.createdAt,
    ];
    expect(metas.map(ofMeta).toList(), rows.map(ofRow).toList());
  });

  test('最近 N 条按制卡时刻，不按 id：备份合并进来的旧行 id 更大', () async {
    await insertAt('新', 3000);
    await insertAt('中', 2000);
    // 合并进来的旧历史：id 最大、时刻最早。
    await insertAt('旧', 1000);
    final List<MinedSentenceRow> recent = await db.getRecentMinedSentences(2);
    expect(recent.map((MinedSentenceRow r) => r.expression), <String>[
      '新',
      '中',
    ]);
    expect(recent.first.glossary, '释义 新');
    expect(
      (await db.getMinedSentenceMetas()).map(
        (MinedSentenceMeta r) => r.expression,
      ),
      <String>['新', '中', '旧'],
    );
  });

  test('超额修剪删最早入库的行，且不把任何整行读回来', () async {
    const int limit = FushiDatabase.kMinedSentenceHistoryLimit;
    await db.transaction(() async {
      for (int i = 0; i < limit + 2; i++) {
        await insertAt('$i', i);
      }
    });
    recorder.selects.clear();
    await db.addMinedSentence(source: 'book', dateKey: '2026-01-01');
    expect(
      recorder.selects.where((String s) => s.startsWith('SELECT *')),
      isEmpty,
    );
    final List<MinedSentenceMeta> left = await db.getMinedSentenceMetas();
    expect(left, hasLength(limit));
    expect(left.last.expression, '3');
  });

  test('收藏句 / 收藏词 / 制卡历史有写入都发信号', () async {
    int fired = 0;
    final Stream<void> changes = db.watchSavedEntriesChanged();
    final sub = changes.listen((_) => fired++);
    Future<void> expectFires(Future<Object?> Function() write) async {
      final int before = fired;
      await write();
      await pumpEventQueue();
      expect(fired, greaterThan(before));
    }

    await expectFires(
      () => db.addMinedSentence(source: 'book', dateKey: '2026-01-01'),
    );
    await expectFires(db.clearMinedSentences);
    await expectFires(
      () => db.addFavoriteWord(
        expression: '猫',
        reading: 'ねこ',
        glossary: 'cat',
        sourceType: 'book',
        dateKey: '2026-01-01',
      ),
    );
    await expectFires(
      () => db
          .into(db.favoriteSentences)
          .insert(
            FavoriteSentencesCompanion.insert(
              id: 'f',
              sentence: '文',
              bookTitle: const Value<String>('题'),
              createdAtUs: 1,
            ),
          ),
    );
    await sub.cancel();
  });
}
