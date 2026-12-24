import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:sqlite3/common.dart' show CommonDatabase;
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
      // 与生产开库一致：释义跟着历史行级联删。
      NativeDatabase.memory(
        setup: (CommonDatabase d) => d.execute('PRAGMA foreign_keys = ON'),
      ).interceptWith(recorder),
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
          createdAt: createdAt,
        ),
      );

  Future<int> add(String glossary, {String expression = ''}) async {
    await db.addMinedSentence(
      source: 'book',
      dateKey: '2026-01-01',
      expression: expression,
      glossary: glossary,
    );
    return (await db.getAllMinedSentences())
        .map((MinedSentenceRow r) => r.id)
        .reduce((int a, int b) => a > b ? a : b);
  }

  Future<List<int>> counts() async => <int>[
    for (final String t in <String>[
      'mined_glossaries',
      'mined_glossary_style_refs',
      'mined_glossary_styles',
    ])
      (await db.customSelect('SELECT count(*) AS n FROM $t').getSingle())
          .read<int>('n'),
  ];

  final String css = '.a{color:red}' * 40;
  final String other = '.𠮟>b::after{content:"雪𝄞"}' * 40;
  final Map<String, String> samples = <String, String>{
    '没有样式': '<b>cat</b> 雪𝄞',
    '短样式留在原处': '<style>x</style>cat',
    '长样式': '<style>$css</style>cat',
    '同一份样式出现两次': '<style>$css</style>𠮟<style data-x="1">$css</style>',
    '两份样式夹短样式': 'a<style>$other</style><style>x</style>𝄞<style>$css</style>z',
    '样式没闭合': '<style>$css',
    '标签没闭合': 'cat<style $css',
    '闭合后又开': '<style>$css</style><style>$css',
    '样式里写着开标签': '<style><style>$css</style></style>',
    '形似标签': '<styles>$css</style>z',
    '只有样式': '<style>$css</style>',
    '样式以 BOM 开头': '<style>\uFEFF$css</style>z',
  };

  test('释义拆开再拼回逐字节相同', () async {
    final Map<int, String> written = <int, String>{};
    for (final MapEntry<String, String> e in samples.entries) {
      final SplitMinedGlossary split = splitMinedGlossary(e.value);
      expect(joinMinedGlossary(split.markup, split.styles), e.value);
      written[await add(e.value)] = e.value;
    }
    expect(await db.minedGlossariesOf(written.keys), written);
    expect((await counts()).last, lessThanOrEqualTo(4), reason: '同一份样式只存一份');
  });

  test('整条以 BOM 开头：BOM 照旧读不回来，样式仍插回原位', () async {
    final int id = await add('\uFEFF<style>$css</style>cat');
    expect(
      (await db.minedGlossariesOf(<int>[id]))[id],
      '<style>$css</style>cat',
    );
  });

  test('列表、最近、出处判定不碰释义表；取释义的语句数与条数无关', () async {
    for (int i = 0; i < 20; i++) {
      await add('<style>$css</style>$i', expression: '$i');
    }
    recorder.selects.clear();
    final List<int> ids = <int>[
      for (final MinedSentenceRow r in await db.getAllMinedSentences()) r.id,
    ];
    await db.getRecentMinedSentences(12);
    await db.getMinedSentenceOrigins(<String>['a', 'b']);
    expect(recorder.selects, hasLength(3));
    expect(
      recorder.selects.where((String s) => s.contains('mined_glossar')),
      isEmpty,
    );

    recorder.selects.clear();
    expect((await db.minedGlossariesOf(ids)).length, 20);
    expect(recorder.selects, hasLength(3));

    recorder.selects.clear();
    expect(
      (await db.minedGlossaryMarkupsOf(ids.take(1))).values.single,
      '<style></style>19',
    );
    expect(recorder.selects.single, isNot(contains('style')));
  });

  test('删除 / 清空 / 超额修剪：释义与引用跟着删，没人用的样式回收', () async {
    final int a = await add('<style>$css</style>a');
    final int b = await add('<style>$css</style><style>$other</style>b');
    expect(await counts(), <int>[2, 3, 2]);
    await db.removeMinedSentence(b);
    expect(await counts(), <int>[1, 1, 1], reason: 'a 还在用的那份留着');
    expect((await db.minedGlossariesOf(<int>[a]))[a], '<style>$css</style>a');

    await add('<style>$other</style>c');
    await db.clearMinedSentences();
    expect(await counts(), <int>[0, 0, 0]);

    await add('<style>$css</style>最早的');
    await db.transaction(() async {
      for (int i = 0; i < FushiDatabase.kMinedSentenceHistoryLimit; i++) {
        await insertAt('$i', i);
      }
    });
    await db.addMinedSentence(source: 'book', dateKey: '2026-01-01');
    expect(await counts(), <int>[0, 0, 0], reason: '修剪掉的行不留孤儿');
  });

  test('历史行与释义同一事务：释义写不进去，历史行也不留', () async {
    await db.customStatement(
      'CREATE TRIGGER deny BEFORE INSERT ON mined_glossary_style_refs '
      "BEGIN SELECT RAISE(ABORT, 'deny'); END",
    );
    await expectLater(add('<style>$css</style>x'), throwsA(anything));
    expect(await db.getAllMinedSentences(), isEmpty);
    expect(await counts(), <int>[0, 0, 0]);
  });

  test('最近 N 条按制卡时刻，不按 id：备份合并进来的旧行 id 更大', () async {
    await insertAt('新', 3000);
    await insertAt('中', 2000);
    // 合并进来的旧历史：id 最大、时刻最早。
    await insertAt('旧', 1000);
    Iterable<String> words(List<MinedSentenceRow> rows) =>
        rows.map((MinedSentenceRow r) => r.expression);
    expect(words(await db.getRecentMinedSentences(2)), <String>['新', '中']);
    expect(words(await db.getAllMinedSentences()), <String>['新', '中', '旧']);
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
    final List<MinedSentenceRow> left = await db.getAllMinedSentences();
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
    await expectFires(
      () async =>
          db.removeMinedSentence((await db.getAllMinedSentences()).single.id),
    );
    await db.addMinedSentence(source: 'book', dateKey: '2026-01-01');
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
