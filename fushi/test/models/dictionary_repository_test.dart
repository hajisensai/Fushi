import 'dart:async';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi/src/models/dictionary_repository.dart';
import 'package:fushi/src/startup/exit_flush_registry.dart';

FushiDatabase _testDb() {
  return FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));
}

/// BUG-712 P2：数一数整表历史重写的真实次数，让 debounce 用例能断言
/// 「N 次连续变更 → 恰好 1 次 DB 写」，而不是只从时序侧面猜。
final class _CountingDb extends FushiDatabase {
  _CountingDb() : super.forTesting(DatabaseConnection(NativeDatabase.memory()));

  int replaceAllCalls = 0;

  /// 最近一次增量写的参数（BUG-4956）。
  List<DictionaryHistoryRetainedRow> lastRetained =
      const <DictionaryHistoryRetainedRow>[];
  List<DictionaryHistoryCompanion> lastInserted =
      const <DictionaryHistoryCompanion>[];

  @override
  Future<DictionaryHistorySyncResult> syncDictionaryHistory({
    required List<DictionaryHistoryRetainedRow> retained,
    required List<DictionaryHistoryCompanion> inserted,
  }) {
    replaceAllCalls++;
    lastRetained = retained;
    lastInserted = inserted;
    return super.syncDictionaryHistory(retained: retained, inserted: inserted);
  }
}

Dictionary _dict({
  String name = 'JMdict',
  String formatKey = 'yomichan',
  int order = 0,
  DictionaryType type = DictionaryType.term,
  Map<String, String> metadata = const {},
  List<String> hiddenLanguages = const [],
  List<String> collapsedLanguages = const [],
}) {
  return Dictionary(
    name: name,
    formatKey: formatKey,
    order: order,
    type: type,
    metadata: metadata,
    hiddenLanguages: hiddenLanguages,
    collapsedLanguages: collapsedLanguages,
  );
}

DictionarySearchResult _result({
  String searchTerm = '猫',
  int scrollPosition = 0,
}) {
  return DictionarySearchResult(
    searchTerm: searchTerm,
    entries: [DictionaryEntry(word: searchTerm, meaning: 'cat')],
    bestLength: searchTerm.length,
    scrollPosition: scrollPosition,
  );
}

void main() {
  late FushiDatabase db;
  late DictionaryRepository repo;
  int rebuildCount = 0;

  setUp(() async {
    db = _testDb();
    rebuildCount = 0;
    repo = DictionaryRepository(db, onCacheRebuild: () => rebuildCount++);
    await repo.loadFromDb();
  });

  tearDown(() async {
    repo.dispose();
    await db.close();
  });

  // ── 复合元数据写（控制通道 / 撤销）──────────────────────────────────

  group('withMetadataWrite', () {
    test('复合写占队列一个位置：段外的写排在它之后，排空会等它，段内写就地执行', () async {
      final Completer<void> inside = Completer<void>();
      final Completer<void> release = Completer<void>();
      final List<String> order = <String>[];
      final Future<void> composite = repo.withMetadataWrite(() async {
        await repo.persistDictionary(_dict(name: 'A', order: 0));
        order.add('composite:A');
        inside.complete();
        await release.future;
        // 段内排空不等自己（不死锁）。
        await repo.flushPendingWritesNow();
        await repo.persistDictionary(_dict(name: 'B', order: 1));
        order.add('composite:B');
      });
      await inside.future;
      final Future<void> outside = repo
          .persistDictionary(_dict(name: 'C', order: 2))
          .then((_) => order.add('outside:C'));
      bool drained = false;
      final Future<void> drain = repo.flushPendingWritesNow().then(
        (_) => drained = true,
      );
      await pumpEventQueue();
      expect(order, <String>['composite:A'], reason: '段外的写不能插进复合写中间');
      expect(drained, isFalse);
      release.complete();
      await composite;
      await outside;
      await drain;
      expect(order, <String>['composite:A', 'composite:B', 'outside:C']);
      expect(
        repo.dictionaries.map((Dictionary d) => d.name),
        containsAll(<String>['A', 'B', 'C']),
      );
    });

    test('每个仓库实例一条队列：另一实例卡住的复合写不挡本实例装载', () async {
      final DictionaryRepository other = DictionaryRepository(db);
      final Completer<void> release = Completer<void>();
      final Future<void> stuck = other.withMetadataWrite(() => release.future);
      await repo.loadFromDb();
      release.complete();
      await stuck;
      other.dispose();
    });
  });

  // ── loadFromDb ───────────────────────────────────────────────────────

  group('loadFromDb', () {
    test('empty DB yields empty caches', () {
      expect(repo.dictionaries, isEmpty);
      expect(repo.dictionaryHistory, isEmpty);
    });

    test('loads dictionary metadata from DB sorted by order', () async {
      await repo.persistDictionary(_dict(name: 'B', order: 2));
      await repo.persistDictionary(_dict(name: 'A', order: 1));

      final repo2 = DictionaryRepository(db);
      await repo2.loadFromDb();
      expect(repo2.dictionaries.map((d) => d.name), ['A', 'B']);
      repo2.dispose();
    });

    test('loads dictionary history from DB', () async {
      repo.addHistoryResult(_result(searchTerm: '猫'), 10);
      // BUG-712 P2：历史落库是 debounce 写穿，50ms 的 _settle 等不到 300ms
      // 的 trailing timer；显式 flush 使该用例确定性成立。
      await repo.flushDictionaryHistoryNow();

      final repo2 = DictionaryRepository(db);
      await repo2.loadFromDb();
      expect(repo2.dictionaryHistory.length, 1);
      expect(repo2.dictionaryHistory.first.searchTerm, '猫');
      repo2.dispose();
    });
  });

  // ── dispose：关库不是「词典变了」 ──────────────────────────────────────

  test('关库销毁仓库不报词典变更，重开后装载才报', () async {
    await repo.persistDictionary(_dict(name: 'A'));
    final DictionaryRepository closing = DictionaryRepository(db);
    await closing.loadFromDb();
    expect(closing.lookupFilters, isNotNull);

    int changes = 0;
    void onChanged() => changes++;
    DictionaryRepository.dictionariesRevision.addListener(onChanged);
    addTearDown(
      () => DictionaryRepository.dictionariesRevision.removeListener(onChanged),
    );

    closing.dispose();
    // 监听者（词典页的翻阅会话）收到就会去读仓库，而此刻这一代已经没有仓库了。
    expect(changes, 0);

    final DictionaryRepository reopened = DictionaryRepository(db);
    addTearDown(reopened.dispose);
    await reopened.loadFromDb();
    expect(changes, greaterThan(0));
    expect(reopened.dictionaries.map((Dictionary d) => d.name), <String>['A']);
  });

  // ── BUG-3662: cross-process metadata reload ─────────────────────────

  group('reloadMetadataIfChangedInDb (BUG-3662)', () {
    // `repo` 扮演主进程、`popupRepo` 扮演 Android `:popup` 查词进程：同一份
    // DB、各自的内存缓存。主进程改了顺序 / 折叠，热复用的 popup 必须在下一次
    // 查词前看见，而不是等进程被杀。
    test('no change in DB -> false, cache untouched', () async {
      await repo.persistDictionary(_dict(name: 'A', order: 0));
      final popupRepo = DictionaryRepository(db);
      await popupRepo.loadFromDb();
      expect(await popupRepo.reloadMetadataIfChangedInDb(), isFalse);
      expect(popupRepo.dictionaries.map((d) => d.name), ['A']);
      popupRepo.dispose();
    });

    test('order / collapse edited by another repo -> reloaded', () async {
      await repo.persistDictionary(_dict(name: 'A', order: 0));
      await repo.persistDictionary(_dict(name: 'B', order: 1));
      final popupRepo = DictionaryRepository(db);
      await popupRepo.loadFromDb();
      expect(popupRepo.termDictionaries.map((d) => d.name), ['A', 'B']);

      await repo.updateDictionaryOrder(<Dictionary>[
        for (final Dictionary d in repo.dictionaries)
          d..order = d.name == 'A' ? 1 : 0,
      ]);
      await repo.setDictionaryCollapseState(
        repo.dictionaries.firstWhere((d) => d.name == 'A'),
        'ja',
        DictionaryCollapseState.collapsed,
      );

      expect(await popupRepo.reloadMetadataIfChangedInDb(), isTrue);
      expect(popupRepo.termDictionaries.map((d) => d.name), ['B', 'A']);
      expect(popupRepo.lookupFilters.termDictionaryOrder, ['B', 'A']);
      expect(
        popupRepo.dictionaries
            .firstWhere((d) => d.name == 'A')
            .collapsedLanguages,
        repo.dictionaries.firstWhere((d) => d.name == 'A').collapsedLanguages,
      );
      // 已对账：再问一次不再重载。
      expect(await popupRepo.reloadMetadataIfChangedInDb(), isFalse);
      popupRepo.dispose();
    });

    test('dictionary deleted by another repo -> dropped', () async {
      await repo.persistDictionary(_dict(name: 'A', order: 0));
      await repo.persistDictionary(_dict(name: 'B', order: 1));
      final popupRepo = DictionaryRepository(db);
      await popupRepo.loadFromDb();

      await repo.deleteDictionaryMeta('A');

      expect(await popupRepo.reloadMetadataIfChangedInDb(), isTrue);
      expect(popupRepo.dictionaries.map((d) => d.name), ['B']);
      popupRepo.dispose();
    });
  });

  // ── dictionary getters ───────────────────────────────────────────────

  group('dictionary getters', () {
    test('termDictionaries filters by term type', () async {
      await repo.persistDictionary(
        _dict(name: 'term1', type: DictionaryType.term, order: 0),
      );
      await repo.persistDictionary(
        _dict(name: 'freq1', type: DictionaryType.frequency, order: 1),
      );
      expect(repo.termDictionaries.length, 1);
      expect(repo.termDictionaries.first.name, 'term1');
    });

    test('freqDictionaries filters by frequency type', () async {
      await repo.persistDictionary(
        _dict(name: 'freq1', type: DictionaryType.frequency, order: 0),
      );
      await repo.persistDictionary(
        _dict(name: 'term1', type: DictionaryType.term, order: 1),
      );
      expect(repo.freqDictionaries.length, 1);
      expect(repo.freqDictionaries.first.name, 'freq1');
    });

    test('pitchDictionaries filters by pitch type', () async {
      await repo.persistDictionary(
        _dict(name: 'p1', type: DictionaryType.pitch, order: 0),
      );
      expect(repo.pitchDictionaries.length, 1);
    });

    test('kanjiDictionaries filters by kanji type', () async {
      await repo.persistDictionary(
        _dict(name: 'k1', type: DictionaryType.kanji, order: 0),
      );
      expect(repo.kanjiDictionaries.length, 1);
    });

    test('dictionaries list is unmodifiable', () async {
      await repo.persistDictionary(_dict());
      expect(
        () => repo.dictionaries.add(_dict(name: 'x')),
        throwsUnsupportedError,
      );
    });

    test('dictionaryHistory list is unmodifiable', () {
      repo.addHistoryResult(_result(), 10);
      expect(
        () => repo.dictionaryHistory.add(_result(searchTerm: 'x')),
        throwsUnsupportedError,
      );
    });
  });

  // ── persistDictionary ────────────────────────────────────────────────

  group('persistDictionary', () {
    test('adds new dictionary to cache sorted by order', () async {
      await repo.persistDictionary(_dict(name: 'B', order: 2));
      await repo.persistDictionary(_dict(name: 'A', order: 1));
      expect(repo.dictionaries.map((d) => d.name), ['A', 'B']);
    });

    test('updates existing dictionary in cache by name', () async {
      await repo.persistDictionary(
        _dict(name: 'X', order: 0, metadata: {'v': '1'}),
      );
      await repo.persistDictionary(
        _dict(name: 'X', order: 0, metadata: {'v': '2'}),
      );
      expect(repo.dictionaries.length, 1);
      expect(repo.dictionaries.first.metadata['v'], '2');
    });

    test('calls onCacheRebuild callback', () async {
      await repo.persistDictionary(_dict());
      expect(rebuildCount, 1);
    });

    test('persists to DB', () async {
      await repo.persistDictionary(_dict(name: 'Test'));

      final repo2 = DictionaryRepository(db);
      await repo2.loadFromDb();
      expect(repo2.dictionaries.length, 1);
      expect(repo2.dictionaries.first.name, 'Test');
      repo2.dispose();
    });
  });

  // ── updateDictionaryOrder ────────────────────────────────────────────

  group('updateDictionaryOrder', () {
    test('reorders dictionaries in cache', () async {
      await repo.persistDictionary(_dict(name: 'A', order: 0));
      await repo.persistDictionary(_dict(name: 'B', order: 1));
      rebuildCount = 0;

      await repo.updateDictionaryOrder([
        _dict(name: 'B', order: 0),
        _dict(name: 'A', order: 1),
      ]);

      expect(repo.dictionaries.map((d) => d.name), ['B', 'A']);
      expect(rebuildCount, 1);
    });

    test('persists new order to DB', () async {
      await repo.persistDictionary(_dict(name: 'A', order: 0));
      await repo.persistDictionary(_dict(name: 'B', order: 1));

      await repo.updateDictionaryOrder([
        _dict(name: 'B', order: 0),
        _dict(name: 'A', order: 1),
      ]);

      final repo2 = DictionaryRepository(db);
      await repo2.loadFromDb();
      expect(repo2.dictionaries.map((d) => d.name), ['B', 'A']);
      repo2.dispose();
    });

    test(
      'clears stale search caches so next lookup re-merges (BUG-355)',
      () async {
        // Reordering changes the effective merge order of lookup results, so a
        // result cached under the old order must not survive — otherwise the next
        // (cache-hit) query replays the stale order until the app restarts.
        await repo.persistDictionary(_dict(name: 'A', order: 0));
        await repo.persistDictionary(_dict(name: 'B', order: 1));
        repo.cacheSearchResult('猫', _result(searchTerm: '猫'));
        expect(repo.getCachedSearch('猫'), isNotNull);
        expect(repo.lookupFilters.termDictionaryOrder, <String>['A', 'B']);
        final int epoch = repo.resultsCacheEpoch;

        await repo.updateDictionaryOrder([
          _dict(name: 'B', order: 0),
          _dict(name: 'A', order: 1),
        ]);

        expect(repo.getCachedSearch('猫'), isNull);
        expect(
          repo.resultsCacheEpoch,
          isNot(epoch),
          reason: '在飞的查词回来时不得把旧顺序的结果写回缓存',
        );
        expect(repo.lookupFilters.termDictionaryOrder, <String>[
          'B',
          'A',
        ], reason: '查词用的顺序快照必须随重排失效');
      },
    );
  });

  // ── 折叠三态 / Hidden ────────────────────────────────────────────────

  // BUG-2158：折叠有三个态，一个 collapsedLanguages 名单只装得下两个。
  // 旧的 toggleDictionaryCollapsed 双态入口已删除。
  group('setDictionaryCollapseState / cycleDictionaryCollapseState', () {
    test('三态循环：继承 → 显式展开 → 显式折叠 → 继承', () async {
      final d = _dict(name: 'D');
      await repo.persistDictionary(d);
      expect(
        d.collapseStateForCode('ja'),
        DictionaryCollapseState.inherit,
        reason: '存量词典两个名单都空 = 继承',
      );

      await repo.cycleDictionaryCollapseState(d, 'ja');
      expect(repo.dictionaries.first.expandedLanguages, contains('ja'));
      expect(repo.dictionaries.first.collapsedLanguages, isNot(contains('ja')));
      expect(
        d.collapseStateForCode('ja'),
        DictionaryCollapseState.expanded,
        reason: '第一次点下去必须是「显式展开」—— 那正是用户以为自己一直在做的事',
      );

      await repo.cycleDictionaryCollapseState(d, 'ja');
      expect(repo.dictionaries.first.collapsedLanguages, contains('ja'));
      expect(repo.dictionaries.first.expandedLanguages, isNot(contains('ja')));
      expect(d.collapseStateForCode('ja'), DictionaryCollapseState.collapsed);

      await repo.cycleDictionaryCollapseState(d, 'ja');
      expect(repo.dictionaries.first.collapsedLanguages, isNot(contains('ja')));
      expect(repo.dictionaries.first.expandedLanguages, isNot(contains('ja')));
      expect(d.collapseStateForCode('ja'), DictionaryCollapseState.inherit);
    });

    test('两个名单互斥：从显式折叠直接设成显式展开，不会两边都留', () async {
      final d = _dict(name: 'D', collapsedLanguages: ['ja']);
      await repo.persistDictionary(d);
      await repo.setDictionaryCollapseState(
        d,
        'ja',
        DictionaryCollapseState.expanded,
      );
      expect(repo.dictionaries.first.expandedLanguages, contains('ja'));
      expect(
        repo.dictionaries.first.collapsedLanguages,
        isNot(contains('ja')),
        reason: '同一语言同时出现在两个名单里 = 状态自相矛盾，写入点必须保证互斥',
      );
    });

    test('只动被指定的那个语言码，其它语言的表态不受影响', () async {
      final d = _dict(name: 'D', collapsedLanguages: ['ja', 'en']);
      await repo.persistDictionary(d);
      await repo.setDictionaryCollapseState(
        d,
        'ja',
        DictionaryCollapseState.inherit,
      );
      expect(repo.dictionaries.first.collapsedLanguages, <String>['en']);
      expect(repo.dictionaries.first.expandedLanguages, isEmpty);
    });

    test('重叠时读取仍是确定的：显式展开压过显式折叠', () {
      // 外部写入（同步落库 / 手改 DB）可能弄出重叠，读取侧不能因此未定义。
      final d = _dict(name: 'D', collapsedLanguages: ['ja']);
      d.expandedLanguages = <String>['ja'];
      expect(d.collapseStateForCode('ja'), DictionaryCollapseState.expanded);
    });
  });

  group('toggleDictionaryHidden', () {
    test('adds language code when not hidden', () async {
      final d = _dict(name: 'D');
      await repo.persistDictionary(d);
      await repo.toggleDictionaryHidden(d, 'en');
      expect(repo.dictionaries.first.hiddenLanguages, contains('en'));
    });

    test('removes language code when already hidden', () async {
      final d = _dict(name: 'D', hiddenLanguages: ['en']);
      await repo.persistDictionary(d);
      await repo.toggleDictionaryHidden(d, 'en');
      expect(repo.dictionaries.first.hiddenLanguages, isNot(contains('en')));
    });
  });

  // ── hasDictionaryNamed / remove / clear ──────────────────────────────

  group('cache helpers', () {
    test('hasDictionaryNamed returns true when present', () async {
      await repo.persistDictionary(_dict(name: 'Test'));
      expect(repo.hasDictionaryNamed('Test'), true);
      expect(repo.hasDictionaryNamed('Other'), false);
    });

    test('removeDictionaryFromCache removes by name', () async {
      await repo.persistDictionary(_dict(name: 'A'));
      await repo.persistDictionary(_dict(name: 'B', order: 1));
      repo.removeDictionaryFromCache('A');
      expect(repo.dictionaries.length, 1);
      expect(repo.dictionaries.first.name, 'B');
    });

    test('clearDictionariesCache empties the cache', () async {
      await repo.persistDictionary(_dict(name: 'A'));
      await repo.persistDictionary(_dict(name: 'B', order: 1));
      repo.clearDictionariesCache();
      expect(repo.dictionaries, isEmpty);
    });
  });

  // ── search cache ─────────────────────────────────────────────────────

  group('search cache', () {
    test('getCachedSearch returns null for missing key', () {
      expect(repo.getCachedSearch('missing'), isNull);
    });

    test('cacheSearchResult stores and retrieves result', () {
      final result = _result(searchTerm: '犬');
      repo.cacheSearchResult('犬/10/100', result);
      expect(repo.getCachedSearch('犬/10/100')?.searchTerm, '犬');
    });

    test('clearDictionaryResultsCache clears all lookup caches', () {
      repo.cacheSearchResult('key', _result());
      repo.cachePopupSearch('popup', (
        popupJson: '[{"expression":"猫"}]',
        bestLength: 1,
      ));
      final int epoch = repo.resultsCacheEpoch;
      repo.clearDictionaryResultsCache();
      expect(repo.getCachedSearch('key'), isNull);
      expect(repo.getCachedPopupSearch('popup'), isNull);
      expect(repo.resultsCacheEpoch, epoch + 1);
    });
  });

  // ── dictionary history ───────────────────────────────────────────────

  group('dictionary history', () {
    test('addHistoryResult adds to end of history', () {
      repo.addHistoryResult(_result(searchTerm: 'a'), 10);
      repo.addHistoryResult(_result(searchTerm: 'b'), 10);
      expect(repo.dictionaryHistory.map((r) => r.searchTerm), ['a', 'b']);
    });

    test('addHistoryResult deduplicates by searchTerm', () {
      repo.addHistoryResult(_result(searchTerm: 'a'), 10);
      repo.addHistoryResult(_result(searchTerm: 'b'), 10);
      repo.addHistoryResult(_result(searchTerm: 'a'), 10);
      expect(repo.dictionaryHistory.map((r) => r.searchTerm), ['b', 'a']);
    });

    test('addHistoryResult trims oldest when exceeding max', () {
      repo.addHistoryResult(_result(searchTerm: 'a'), 2);
      repo.addHistoryResult(_result(searchTerm: 'b'), 2);
      repo.addHistoryResult(_result(searchTerm: 'c'), 2);
      expect(repo.dictionaryHistory.map((r) => r.searchTerm), ['b', 'c']);
    });

    test('addHistoryResult skips empty entries', () {
      final empty = DictionarySearchResult(searchTerm: '猫');
      repo.addHistoryResult(empty, 10);
      expect(repo.dictionaryHistory, isEmpty);
    });

    test('addHistoryResult skips empty searchTerm', () {
      final empty = DictionarySearchResult(
        searchTerm: '',
        entries: [DictionaryEntry(word: 'x')],
      );
      repo.addHistoryResult(empty, 10);
      expect(repo.dictionaryHistory, isEmpty);
    });

    test('addHistoryResult persists to DB', () async {
      repo.addHistoryResult(_result(searchTerm: '犬'), 10);
      // BUG-712 P2：add 只改内存，落库走 debounce；显式 flush 后再验证。
      await repo.flushDictionaryHistoryNow();

      final repo2 = DictionaryRepository(db);
      await repo2.loadFromDb();
      expect(repo2.dictionaryHistory.length, 1);
      expect(repo2.dictionaryHistory.first.searchTerm, '犬');
      repo2.dispose();
    });

    test('updateDictionaryResultScrollIndex updates in place', () {
      repo.addHistoryResult(_result(searchTerm: '猫', scrollPosition: 0), 10);
      final result = repo.dictionaryHistory.first;
      repo.updateDictionaryResultScrollIndex(result: result, newIndex: 5);
      expect(repo.dictionaryHistory.first.scrollPosition, 5);
    });

    test('clearDictionaryHistory empties history and DB', () async {
      repo.addHistoryResult(_result(searchTerm: '猫'), 10);
      // BUG-712 P2：先真实落库再 clear，保住「DB 里有过这行、clear 删掉它」
      // 的原始意图（debounce 下 _settle 50ms 后 DB 本来就还是空的）。
      await repo.flushDictionaryHistoryNow();
      await repo.clearDictionaryHistory();

      expect(repo.dictionaryHistory, isEmpty);

      final repo2 = DictionaryRepository(db);
      await repo2.loadFromDb();
      expect(repo2.dictionaryHistory, isEmpty);
      repo2.dispose();
    });
  });

  // ── history persistence debounce (BUG-712 P2) ────────────────────────

  group('history persistence debounce (BUG-712 P2)', () {
    test(
      'addHistoryResult defers the DB write until flushDictionaryHistoryNow',
      () async {
        // 守回归：查词热路径不得回到「每次 add 同步整表序列化+重写」——add 只改
        // 内存，落库延后；flushDictionaryHistoryNow 把 pending 变更确定性写穿。
        repo.addHistoryResult(_result(searchTerm: '猫'), 10);
        expect(
          await db.getAllDictionaryHistory(),
          isEmpty,
          reason: 'add 后立即查 DB 必须为空（未同步落库）',
        );

        await repo.flushDictionaryHistoryNow();
        final rows = await db.getAllDictionaryHistory();
        expect(rows.length, 1);
        expect(
          DictionarySearchResult.fromJson(rows.single.resultJson).searchTerm,
          '猫',
        );
      },
    );

    test(
      'flushDictionaryHistoryNow without pending changes is a no-op',
      () async {
        // 守回归：无 pending 时不得触发整表重写（退出路径/loadFromDb 前置 flush
        // 高频调用，no-op 语义是公开契约）。
        final countingDb = _CountingDb();
        final repo2 = DictionaryRepository(countingDb);
        await repo2.loadFromDb();
        await repo2.flushDictionaryHistoryNow();
        expect(countingDb.replaceAllCalls, 0);
        repo2.dispose();
        await countingDb.close();
      },
    );

    test(
      'burst of adds inside the debounce window lands in a single DB write',
      () async {
        // 守回归：300ms trailing debounce——连续 add 多条只允许一次整表写，
        // 且最终 DB 内容为全量三条（顺序按 position）。
        final countingDb = _CountingDb();
        final repo2 = DictionaryRepository(countingDb);
        await repo2.loadFromDb();

        repo2.addHistoryResult(_result(searchTerm: 'a'), 10);
        repo2.addHistoryResult(_result(searchTerm: 'b'), 10);
        repo2.addHistoryResult(_result(searchTerm: 'c'), 10);
        expect(countingDb.replaceAllCalls, 0, reason: 'debounce 窗口内不得有任何同步落库');

        // 等真实时间越过 300ms 窗口（留余量），trailing timer 恰好触发一次。
        await Future<void>.delayed(const Duration(milliseconds: 600));
        expect(countingDb.replaceAllCalls, 1, reason: '3 次连续变更必须合并为恰好 1 次整表写');
        final rows = await countingDb.getAllDictionaryHistory();
        expect(
          rows.map(
            (r) => DictionarySearchResult.fromJson(r.resultJson).searchTerm,
          ),
          ['a', 'b', 'c'],
        );

        repo2.dispose();
        await countingDb.close();
      },
    );

    test(
      'clearDictionaryHistory cancels the pending flush (no resurrection)',
      () async {
        // 守回归：clear 前有 pending add，clear 必须先取消 pending 再删表；
        // 否则旧快照在 debounce 到期后写回，已清历史「复活」。
        repo.addHistoryResult(_result(searchTerm: '猫'), 10);
        await repo.clearDictionaryHistory();
        expect(repo.dictionaryHistory, isEmpty);

        // 越过 debounce 窗口后 DB 仍须为空。
        await Future<void>.delayed(const Duration(milliseconds: 450));
        expect(
          await db.getAllDictionaryHistory(),
          isEmpty,
          reason: 'clear 之后 pending 旧快照不得复活',
        );
      },
    );

    test(
      'scroll index update lands in persisted resultJson (memo invalidation)',
      () async {
        // 守回归：就地改 scrollPosition 后库里那份正文过期，下次 flush 必须重写；
        // 否则滚动位置永远停在旧值。
        repo.addHistoryResult(_result(searchTerm: '猫', scrollPosition: 0), 10);
        await repo.flushDictionaryHistoryNow(); // 第一次 flush 填充该条 memo
        final rows0 = await db.getAllDictionaryHistory();
        expect(
          DictionarySearchResult.fromJson(
            rows0.single.resultJson,
          ).scrollPosition,
          0,
        );

        final result = repo.dictionaryHistory.first;
        repo.updateDictionaryResultScrollIndex(result: result, newIndex: 5);
        await repo.flushDictionaryHistoryNow();

        final rows = await db.getAllDictionaryHistory();
        expect(
          DictionarySearchResult.fromJson(
            rows.single.resultJson,
          ).scrollPosition,
          5,
          reason: 'memo 未失效会把 stale 的 scrollPosition=0 写回 DB',
        );
      },
    );

    test(
      'ExitFlushRegistry.flushAll writes pending history through (exit path)',
      () async {
        // 守回归：构造函数必须向 ExitFlushRegistry 注册 flush——桌面点 X 快杀
        // （exit(0)）前靠 flushAll 把 debounce 中的历史写穿，删注册=退出丢历史。
        // 隔离进程级单例：先清空既有注册，测试后恢复 setUp repo 的注册
        // （同对象实例方法 tear-off 相等，re-register 与原注册等价，tearDown 里
        // dispose 的 unregister 仍能命中）。
        ExitFlushRegistry.instance.clear();
        addTearDown(() {
          ExitFlushRegistry.instance.register(repo.flushPendingWritesNow);
        });

        final db2 = _testDb();
        final repo2 = DictionaryRepository(db2);
        expect(
          ExitFlushRegistry.instance.callbackCount,
          1,
          reason: '构造函数必须注册退出 flush 回调',
        );

        repo2.addHistoryResult(_result(searchTerm: '退'), 10);
        expect(await db2.getAllDictionaryHistory(), isEmpty);

        await ExitFlushRegistry.instance.flushAll();

        final rows = await db2.getAllDictionaryHistory();
        expect(rows.length, 1);
        expect(
          DictionarySearchResult.fromJson(rows.single.resultJson).searchTerm,
          '退',
        );
        repo2.dispose();
        await db2.close();
      },
    );
  });

  // ── history incremental persistence (BUG-4956) ───────────────────────

  group('history incremental persistence (BUG-4956)', () {
    late _CountingDb countingDb;
    late DictionaryRepository repo2;

    setUp(() async {
      countingDb = _CountingDb();
      repo2 = DictionaryRepository(countingDb);
      await repo2.loadFromDb();
    });

    tearDown(() async {
      repo2.dispose();
      await countingDb.close();
    });

    Future<List<String>> persistedTerms() async => <String>[
      for (final DictionaryHistoryRow r
          in await countingDb.getAllDictionaryHistory())
        DictionarySearchResult.fromJson(r.resultJson).searchTerm,
    ];

    Future<Map<String, int>> rowIdsByTerm() async => <String, int>{
      for (final DictionaryHistoryRow r
          in await countingDb.getAllDictionaryHistory())
        DictionarySearchResult.fromJson(r.resultJson).searchTerm: r.id,
    };

    test('a new lookup inserts one row; unchanged rows only move', () async {
      // 守回归：每次查词不得再整表重写十份 MB 级 JSON——只插入新增那条，其余
      // 行保留原行（id 不变）、正文不重写。
      repo2.addHistoryResult(_result(searchTerm: 'a'), 10);
      repo2.addHistoryResult(_result(searchTerm: 'b'), 10);
      await repo2.flushDictionaryHistoryNow();
      final Map<String, int> before = await rowIdsByTerm();

      repo2.addHistoryResult(_result(searchTerm: 'c'), 10);
      await repo2.flushDictionaryHistoryNow();

      expect(countingDb.lastInserted, hasLength(1));
      expect(
        countingDb.lastRetained.map((r) => r.resultJson),
        everyElement(isNull),
        reason: '没变的条目不得重新序列化写入',
      );
      expect(await persistedTerms(), <String>['a', 'b', 'c']);
      final Map<String, int> after = await rowIdsByTerm();
      expect(after['a'], before['a']);
      expect(after['b'], before['b']);
    });

    test('re-looking up an existing term reorders without rewriting', () async {
      final DictionarySearchResult a = _result(searchTerm: 'a');
      repo2.addHistoryResult(a, 10);
      repo2.addHistoryResult(_result(searchTerm: 'b'), 10);
      await repo2.flushDictionaryHistoryNow();

      repo2.addHistoryResult(a, 10); // 缓存命中：同一个结果对象回到末尾
      await repo2.flushDictionaryHistoryNow();

      expect(countingDb.lastInserted, isEmpty);
      expect(
        countingDb.lastRetained.map((r) => r.resultJson),
        everyElement(isNull),
      );
      expect(await persistedTerms(), <String>['b', 'a']);
    });

    test('evicted entries are deleted from the table', () async {
      repo2.addHistoryResult(_result(searchTerm: 'a'), 2);
      repo2.addHistoryResult(_result(searchTerm: 'b'), 2);
      await repo2.flushDictionaryHistoryNow();
      repo2.addHistoryResult(_result(searchTerm: 'c'), 2);
      repo2.removeHistoryResult('b');
      await repo2.flushDictionaryHistoryNow();
      expect(await persistedTerms(), <String>['c']);
    });

    test('history loaded from the DB is not re-serialized', () async {
      repo2.addHistoryResult(_result(searchTerm: 'a'), 10);
      repo2.addHistoryResult(_result(searchTerm: 'b'), 10);
      await repo2.flushDictionaryHistoryNow();

      final DictionaryRepository reloaded = DictionaryRepository(countingDb);
      addTearDown(reloaded.dispose);
      await reloaded.loadFromDb();
      reloaded.addHistoryResult(_result(searchTerm: 'c'), 10);
      await reloaded.flushDictionaryHistoryNow();

      expect(countingDb.lastInserted, hasLength(1));
      expect(countingDb.lastRetained, hasLength(2));
      expect(
        countingDb.lastRetained.map((r) => r.resultJson),
        everyElement(isNull),
      );
      expect(await persistedTerms(), <String>['a', 'b', 'c']);
    });

    test('rows deleted behind the repository are written back', () async {
      // 行身份过期（表被别处整表替换 / 删掉）：保留行改 position 命中 0 行，
      // 这几条必须作为新行写回，不能静默丢掉。
      repo2.addHistoryResult(_result(searchTerm: 'a'), 10);
      repo2.addHistoryResult(_result(searchTerm: 'b'), 10);
      await repo2.flushDictionaryHistoryNow();
      await countingDb.clearDictionaryHistory();

      repo2.addHistoryResult(_result(searchTerm: 'c'), 10);
      await repo2.flushDictionaryHistoryNow();

      expect(await persistedTerms(), <String>['a', 'b', 'c']);
      repo2.addHistoryResult(_result(searchTerm: 'd'), 10);
      await repo2.flushDictionaryHistoryNow();
      expect(countingDb.lastInserted, hasLength(1));
      expect(await persistedTerms(), <String>['a', 'b', 'c', 'd']);
    });
  });

  // ── baseName / findUpdatable / deleteDictionaryMeta ──────────────────

  group('baseName', () {
    test('strips date suffix', () {
      expect(DictionaryRepository.baseName('JMdict [2026-05-17]'), 'JMdict');
    });

    test('strips date with leading space', () {
      expect(
        DictionaryRepository.baseName('KANJIDIC (English) [2026-01-01]'),
        'KANJIDIC (English)',
      );
    });

    test('returns name unchanged if no date suffix', () {
      expect(DictionaryRepository.baseName('JMdict'), 'JMdict');
      expect(DictionaryRepository.baseName('Pixiv'), 'Pixiv');
    });

    test('does not strip non-date brackets', () {
      expect(DictionaryRepository.baseName('dict [abc]'), 'dict [abc]');
    });
  });

  group('findUpdatable', () {
    test('finds older version with different date', () async {
      await repo.persistDictionary(
        _dict(name: 'JMdict [2026-05-17]', order: 0),
      );
      final result = repo.findUpdatable('JMdict [2026-05-19]');
      expect(result, isNotNull);
      expect(result!.name, 'JMdict [2026-05-17]');
    });

    test('returns null for exact same name', () async {
      await repo.persistDictionary(
        _dict(name: 'JMdict [2026-05-17]', order: 0),
      );
      expect(repo.findUpdatable('JMdict [2026-05-17]'), isNull);
    });

    test('returns null for two identical undated names', () async {
      await repo.persistDictionary(_dict(name: 'Pixiv', order: 0));
      expect(repo.findUpdatable('Pixiv'), isNull);
    });

    test('finds dated version when importing undated name', () async {
      await repo.persistDictionary(
        _dict(name: 'JMdict [2026-05-17]', order: 0),
      );
      final result = repo.findUpdatable('JMdict');
      expect(result, isNotNull);
      expect(result!.name, 'JMdict [2026-05-17]');
    });

    test('finds undated version when importing dated name', () async {
      await repo.persistDictionary(_dict(name: 'JMdict', order: 0));
      final result = repo.findUpdatable('JMdict [2026-05-19]');
      expect(result, isNotNull);
      expect(result!.name, 'JMdict');
    });

    test('returns null when no match exists', () async {
      await repo.persistDictionary(
        _dict(name: 'JMdict [2026-05-17]', order: 0),
      );
      expect(repo.findUpdatable('KANJIDIC [2026-05-19]'), isNull);
    });

    test('does not match different base names', () async {
      await repo.persistDictionary(
        _dict(name: 'JMdict (Dutch) [2026-05-17]', order: 0),
      );
      expect(repo.findUpdatable('JMdict [2026-05-19]'), isNull);
    });
  });

  group('deleteDictionaryMeta', () {
    test('removes from cache and DB', () async {
      await repo.persistDictionary(_dict(name: 'ToDelete', order: 0));
      expect(repo.hasDictionaryNamed('ToDelete'), true);

      await repo.deleteDictionaryMeta('ToDelete');
      expect(repo.hasDictionaryNamed('ToDelete'), false);

      final repo2 = DictionaryRepository(db);
      await repo2.loadFromDb();
      expect(repo2.hasDictionaryNamed('ToDelete'), false);
      repo2.dispose();
    });
  });

  // ── row conversion round-trip ────────────────────────────────────────

  group('row conversion round-trip', () {
    test('Dictionary metadata survives persist → loadFromDb', () async {
      final d = Dictionary(
        name: '明鏡国語辞典',
        formatKey: 'yomichan',
        order: 3,
        type: DictionaryType.frequency,
        metadata: {'version': '2.0', 'author': 'test'},
        hiddenLanguages: ['en', 'zh'],
        collapsedLanguages: ['ja'],
      );
      await repo.persistDictionary(d);

      final repo2 = DictionaryRepository(db);
      await repo2.loadFromDb();
      final loaded = repo2.dictionaries.first;
      expect(loaded.name, '明鏡国語辞典');
      expect(loaded.formatKey, 'yomichan');
      expect(loaded.order, 3);
      expect(loaded.type, DictionaryType.frequency);
      expect(loaded.metadata, {'version': '2.0', 'author': 'test'});
      expect(loaded.hiddenLanguages, ['en', 'zh']);
      expect(loaded.collapsedLanguages, ['ja']);
      repo2.dispose();
    });

    test('all DictionaryType values survive round-trip', () async {
      for (final type in DictionaryType.values) {
        await repo.persistDictionary(
          _dict(name: type.name, type: type, order: type.index),
        );
      }

      final repo2 = DictionaryRepository(db);
      await repo2.loadFromDb();
      for (final type in DictionaryType.values) {
        final d = repo2.dictionaries.firstWhere((d) => d.name == type.name);
        expect(d.type, type);
      }
      repo2.dispose();
    });
  });

  group('BUG-6429：元数据写队列与库事务隔离', () {
    test('从已结束的事务 Zone 里排的写照常完成，不堵后面的写', () async {
      await repo.persistDictionary(_dict(name: 'A', order: 0));
      final Completer<void> ended = Completer<void>();
      late final Future<void> escaped;
      await db.transaction(() async {
        escaped = ended.future.then((_) => repo.reloadRemoteDictionaries());
      });
      ended.complete();
      await escaped.timeout(const Duration(seconds: 5));
      await repo
          .persistDictionary(_dict(name: 'B', order: 1))
          .timeout(const Duration(seconds: 5));
      expect(repo.dictionaries.map((Dictionary d) => d.name), <String>[
        'A',
        'B',
      ]);
    });

    test('在还开着的事务里排写当场失败，不死锁，队列照常可用', () async {
      await db.transaction(() async {
        await expectLater(
          repo.reloadRemoteDictionaries(),
          throwsA(isA<DatabaseTransactionOpenException>()),
        );
      });
      await repo.reloadRemoteDictionaries().timeout(const Duration(seconds: 5));
    });
  });
}
