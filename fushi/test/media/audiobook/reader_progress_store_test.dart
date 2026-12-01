import 'package:drift/native.dart';
import 'package:test/test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_audio/fushi_audio.dart';

void main() {
  late FushiDatabase db;
  late ReaderProgressStore repo;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    repo = ReaderProgressStore(db);
  });

  tearDown(() async {
    await db.close();
  });

  // TODO-1292（退出图1重进图2）：精确锚绝不能比分数陈旧。同 section 无新精确锚，但
  // norm_char_offset 变了 → 位置真的推进了、旧精确锚陈旧 → 必须失效，恢复回退到最新分数。
  test(
    'same-section null save with moved fraction invalidates stale charOffset',
    () async {
      await repo.commit(
        LocalProgressWrite(
          bookUid: 'book-42',
          sectionIndex: 3,
          normCharOffset: 100,
          charAnchor: ReaderCharAnchor.exact(500),
        ),
      );
      var pos = await repo.findByBookUid('book-42');
      expect(pos, isNotNull);
      expect(pos!.charOffset, equals(500));

      await repo.commit(
        LocalProgressWrite(
          bookUid: 'book-42',
          sectionIndex: 3,
          normCharOffset: 200,
          charAnchor: ReaderCharAnchor.unmeasured,
        ),
      );
      pos = await repo.findByBookUid('book-42');
      expect(pos, isNotNull);
      expect(pos!.sectionIndex, equals(3));
      expect(
        pos.normCharOffset,
        equals(200),
        reason: 'normCharOffset should update',
      );
      expect(
        pos.charOffset,
        isNull,
        reason:
            'position moved without a fresh precise anchor → stale '
            'charOffset must be invalidated so restore uses the fresh fraction',
      );
    },
  );

  // BUG-162 瞬态守护保留：同 section、分数不变（当帧测不到精确偏移但位置没动）→ 保留旧锚，
  // 避免一次性 caret 失败就丢掉精确恢复能力。
  test(
    'same-section null save with unchanged fraction preserves charOffset',
    () async {
      await repo.commit(
        LocalProgressWrite(
          bookUid: 'book-77',
          sectionIndex: 3,
          normCharOffset: 100,
          charAnchor: ReaderCharAnchor.exact(500),
        ),
      );
      await repo.commit(
        LocalProgressWrite(
          bookUid: 'book-77',
          sectionIndex: 3,
          normCharOffset: 100,
          charAnchor: ReaderCharAnchor.unmeasured,
        ),
      );
      final pos = await repo.findByBookUid('book-77');
      expect(pos, isNotNull);
      expect(pos!.normCharOffset, equals(100));
      expect(
        pos.charOffset,
        equals(500),
        reason: 'position unchanged (transient measure failure) → keep anchor',
      );
    },
  );

  test('cross-section null save invalidates local charOffset', () async {
    await repo.commit(
      LocalProgressWrite(
        bookUid: 'book-42',
        sectionIndex: 3,
        normCharOffset: 100,
        charAnchor: ReaderCharAnchor.exact(500),
      ),
    );

    await repo.commit(
      LocalProgressWrite(
        bookUid: 'book-42',
        sectionIndex: 4,
        normCharOffset: 200,
        charAnchor: ReaderCharAnchor.unmeasured,
      ),
    );
    final pos = await repo.findByBookUid('book-42');
    expect(pos, isNotNull);
    expect(pos!.sectionIndex, equals(4), reason: 'sectionIndex should update');
    expect(
      pos.normCharOffset,
      equals(200),
      reason: 'normCharOffset should update',
    );
    expect(
      pos.charOffset,
      isNull,
      reason: 'section-local charOffset must not survive section changes',
    );
  });

  test('save with charOffset then save with new value updates it', () async {
    await repo.commit(
      LocalProgressWrite(
        bookUid: 'book-42',
        sectionIndex: 3,
        normCharOffset: 100,
        charAnchor: ReaderCharAnchor.exact(500),
      ),
    );
    await repo.commit(
      LocalProgressWrite(
        bookUid: 'book-42',
        sectionIndex: 5,
        normCharOffset: 300,
        charAnchor: ReaderCharAnchor.exact(800),
      ),
    );
    final pos = await repo.findByBookUid('book-42');
    expect(pos!.charOffset, equals(800));
  });

  test('DB default -1 maps to model null for old data', () async {
    await db
        .into(db.readerPositions)
        .insert(
          ReaderPositionsCompanion.insert(
            bookUid: 'book-99',
            sectionIndex: 0,
            normCharOffset: 50,
            updatedAt: DateTime.now().millisecondsSinceEpoch,
          ),
        );
    final pos = await repo.findByBookUid('book-99');
    expect(pos, isNotNull);
    expect(pos!.charOffset, isNull, reason: 'DB -1 should map to model null');
  });

  test('findByTtuBookId returns null for absent book', () async {
    expect(await repo.findByBookUid('book-999'), isNull);
  });

  test('delete removes position', () async {
    await repo.commit(
      LocalProgressWrite(
        bookUid: 'book-10',
        sectionIndex: 1,
        normCharOffset: 500,
        charAnchor: ReaderCharAnchor.unmeasured,
      ),
    );
    await repo.delete('book-10');
    expect(await repo.findByBookUid('book-10'), isNull);
  });

  test('save→restore round-trip preserves all model fields', () async {
    await repo.commit(
      LocalProgressWrite(
        bookUid: 'book-7',
        sectionIndex: 5,
        normCharOffset: 3000,
        charAnchor: ReaderCharAnchor.exact(250),
      ),
    );
    final pos = await repo.findByBookUid('book-7');
    expect(pos, isNotNull);
    expect(pos!.bookUid, 'book-7');
    expect(pos.sectionIndex, 5);
    expect(pos.normCharOffset, 3000);
    expect(pos.charOffset, 250);
    expect(pos.updatedAt, greaterThan(0));
    expect(pos.id, isNotNull);
  });

  test('normCharOffset boundary: chapter start (0)', () async {
    await repo.commit(
      LocalProgressWrite(
        bookUid: 'book-1',
        sectionIndex: 0,
        normCharOffset: 0,
        charAnchor: ReaderCharAnchor.unmeasured,
      ),
    );
    final pos = await repo.findByBookUid('book-1');
    expect(pos!.normCharOffset, 0);
  });

  test('normCharOffset boundary: chapter end (10000)', () async {
    await repo.commit(
      LocalProgressWrite(
        bookUid: 'book-2',
        sectionIndex: 0,
        normCharOffset: 10000,
        charAnchor: ReaderCharAnchor.unmeasured,
      ),
    );
    final pos = await repo.findByBookUid('book-2');
    expect(pos!.normCharOffset, 10000);
  });

  test('multiple books have independent positions', () async {
    await repo.commit(
      LocalProgressWrite(
        bookUid: 'book-1',
        sectionIndex: 3,
        normCharOffset: 1000,
        charAnchor: ReaderCharAnchor.unmeasured,
      ),
    );
    await repo.commit(
      LocalProgressWrite(
        bookUid: 'book-2',
        sectionIndex: 7,
        normCharOffset: 5000,
        charAnchor: ReaderCharAnchor.unmeasured,
      ),
    );

    final pos1 = await repo.findByBookUid('book-1');
    final pos2 = await repo.findByBookUid('book-2');
    expect(pos1!.sectionIndex, 3);
    expect(pos2!.sectionIndex, 7);
  });

  test('first save with null charOffset keeps DB default', () async {
    await repo.commit(
      LocalProgressWrite(
        bookUid: 'book-50',
        sectionIndex: 0,
        normCharOffset: 100,
        charAnchor: ReaderCharAnchor.unmeasured,
      ),
    );
    final pos = await repo.findByBookUid('book-50');
    expect(
      pos!.charOffset,
      isNull,
      reason: 'first save without charOffset → DB default -1 → model null',
    );
  });

  // 书架列书一次取完（替代每本一查的 N+1）：批量读与单本读逐字段一致。
  test('findAllByBookUid matches per-book reads field by field', () async {
    await repo.commit(
      LocalProgressWrite(
        bookUid: 'a',
        sectionIndex: 3,
        normCharOffset: 1000,
        charAnchor: ReaderCharAnchor.exact(42),
      ),
    );
    await repo.commit(
      LocalProgressWrite(
        bookUid: 'b',
        sectionIndex: 7,
        normCharOffset: 5000,
        charAnchor: ReaderCharAnchor.unmeasured,
      ),
    );

    final Map<String, ReaderPosition> all = await repo.findAllByBookUid();

    expect(all.keys.toSet(), <String>{'a', 'b'});
    for (final String uid in all.keys) {
      final ReaderPosition? single = await repo.findByBookUid(uid);
      final ReaderPosition batch = all[uid]!;
      expect(batch.sectionIndex, single!.sectionIndex);
      expect(batch.normCharOffset, single.normCharOffset);
      expect(batch.charOffset, single.charOffset);
      expect(batch.updatedAt, single.updatedAt);
    }
    expect(all['a']!.charOffset, 42);
    expect(all['b']!.charOffset, isNull, reason: 'DB -1 哨兵 → 模型 null');
  });

  test('findAllByBookUid on empty table is empty', () async {
    expect(await repo.findAllByBookUid(), isEmpty);
  });

  // ── BUG-5655：单一进度仓的裁决（来源决定规则，一处判）──────────────────────

  Future<ReaderPosition> seed(String uid, int section, int at) async {
    await repo.commit(
      LocalProgressWrite(
        bookUid: uid,
        sectionIndex: section,
        normCharOffset: 0,
        charAnchor: const ReaderCharAnchor.exact(7),
        atMs: at,
      ),
    );
    return (await repo.findByBookUid(uid))!;
  }

  AdoptedProgressWrite adopted(
    String uid,
    int section,
    int at,
    ReaderProgressGuard guard, {
    bool raise = false,
  }) => AdoptedProgressWrite(
    bookUid: uid,
    sectionIndex: section,
    normCharOffset: 0,
    charAnchor: ReaderCharAnchor.none,
    sourceStamp: at,
    guard: guard,
    raiseAboveLocal: raise,
  );

  test('local write is strictly newer than the row it replaces', () async {
    await seed('b', 1, 5000);
    await repo.commit(
      const LocalProgressWrite(
        bookUid: 'b',
        sectionIndex: 0,
        normCharOffset: 0,
        charAnchor: ReaderCharAnchor.none,
        atMs: 4000,
      ),
    );
    final ReaderPosition pos = (await repo.findByBookUid('b'))!;
    expect(pos.updatedAt, 5001);
    expect(pos.charOffset, isNull, reason: 'none 写 -1，旧精确锚不残留');
  });

  test('local onlyIfPresent never creates a row', () async {
    final ReaderProgressOutcome outcome = await repo.commit(
      const LocalProgressWrite(
        bookUid: 'none',
        sectionIndex: 0,
        normCharOffset: 0,
        charAnchor: ReaderCharAnchor.none,
        onlyIfPresent: true,
      ),
    );
    expect(outcome.written, isFalse);
    expect(await repo.findByBookUid('none'), isNull);
  });

  test('DecidedAgainst lands only on the row the decision saw', () async {
    await seed('b', 1, 1000);
    final ReaderProgressOutcome stale = await repo.commit(
      adopted('b', 9, 900, const DecidedAgainst(999)),
    );
    expect(stale.written, isFalse);
    final ReaderProgressOutcome ok = await repo.commit(
      adopted('b', 9, 900, const DecidedAgainst(1000)),
    );
    expect(ok.written, isTrue);
    final ReaderPosition pos = (await repo.findByBookUid('b'))!;
    expect(pos.sectionIndex, 9);
    expect(pos.updatedAt, 900, reason: '来源时刻原样落（同步基线要对得上）');
    expect(pos.charOffset, isNull, reason: '旧精确锚不残留');
  });

  test('raiseAboveLocal keeps the new row strictly newer', () async {
    await seed('b', 1, 1000);
    await repo.commit(
      adopted('b', 4, 800, const DecidedAgainst(1000), raise: true),
    );
    expect((await repo.findByBookUid('b'))!.updatedAt, 1001);
  });

  test('SourceNewer writes only when the source is newer or no row', () async {
    expect(
      (await repo.commit(adopted('n', 2, 50, const SourceNewer()))).written,
      isTrue,
    );
    expect(
      (await repo.commit(adopted('n', 3, 50, const SourceNewer()))).written,
      isFalse,
      reason: '同一时刻不算更新',
    );
    expect(
      (await repo.commit(adopted('n', 3, 51, const SourceNewer()))).written,
      isTrue,
    );
  });

  test('alongside shares the transaction and rolls back with it', () async {
    await seed('b', 1, 1000);
    await expectLater(
      repo.commit(
        adopted('b', 5, 2000, const DecidedAgainst(1000)),
        alongside: () async => throw StateError('chapter write failed'),
      ),
      throwsStateError,
    );
    expect((await repo.findByBookUid('b'))!.sectionIndex, 1);
    bool ran = false;
    await repo.commit(
      adopted('b', 5, 2000, const DecidedAgainst(42)),
      alongside: () async => ran = true,
    );
    expect(ran, isFalse, reason: '被裁决挡下时附带写入不跑');
  });

  group('reader session', () {
    test('unmoved flush never overwrites a newer external landing', () async {
      final ReaderPosition opened = await seed('s', 3, 1000);
      final ReaderProgressSession session = repo.openSession(
        's',
        opened: opened,
      );
      // 会话开着时互联落地了另一台设备的位置。
      await repo.commit(adopted('s', 8, 2000, const DecidedAgainst(1000)));
      // 关书 flush：位置还是打开时的那一处。
      final ReaderProgressOutcome flush = await session.commit(
        sectionIndex: 3,
        normCharOffset: 0,
        charAnchor: ReaderCharAnchor.unmeasured,
      );
      expect(flush.written, isFalse);
      expect((await repo.findByBookUid('s'))!.sectionIndex, 8);
      // 同一个没动过的位置再写一次，仍然让位。
      final ReaderProgressOutcome again = await session.commit(
        sectionIndex: 3,
        normCharOffset: 0,
        charAnchor: ReaderCharAnchor.unmeasured,
      );
      expect(again.written, isFalse);
      await session.close();
    });

    test('a moved session wins over an earlier external landing', () async {
      final ReaderPosition opened = await seed('s', 3, 1000);
      final ReaderProgressSession session = repo.openSession(
        's',
        opened: opened,
      );
      await repo.commit(adopted('s', 8, 2000, const DecidedAgainst(1000)));
      final ReaderProgressOutcome moved = await session.commit(
        sectionIndex: 4,
        normCharOffset: 0,
        charAnchor: ReaderCharAnchor.unmeasured,
      );
      expect(moved.written, isTrue);
      final ReaderPosition pos = (await repo.findByBookUid('s'))!;
      expect(pos.sectionIndex, 4);
      expect(pos.updatedAt, greaterThan(2000));
      expect(session.base.sectionIndex, 4);
      await session.close();
    });

    test('external landings reach the session, its own do not', () async {
      final ReaderPosition opened = await seed('s', 3, 1000);
      final List<ReaderPosition> seen = <ReaderPosition>[];
      final ReaderProgressSession session = repo.openSession(
        's',
        opened: opened,
        onExternalLanding: seen.add,
      );
      await session.commit(
        sectionIndex: 4,
        normCharOffset: 0,
        charAnchor: ReaderCharAnchor.unmeasured,
      );
      await repo.commit(adopted('other', 1, 10, const SourceNewer()));
      await repo.commit(
        adopted('s', 9, 1, DecidedAgainst(session.base.updatedAt)),
      );
      await pumpEventQueue();
      expect(seen.map((ReaderPosition p) => p.sectionIndex), <int>[9]);
      await session.close();
    });

    test('reconcile follows only when the reader has not moved', () {
      final ReaderPosition landed = ReaderPosition()
        ..bookUid = 's'
        ..sectionIndex = 8
        ..normCharOffset = 0
        ..updatedAt = 2000;
      const ReaderProgressMark base = ReaderProgressMark(
        updatedAt: 1000,
        sectionIndex: 3,
        normCharOffset: 0,
      );
      ReaderSessionVerdict at(int section) => reconcileSessionLanding(
        base: base,
        landed: landed,
        sectionIndex: section,
        normCharOffset: 0,
      );
      expect(at(3), ReaderSessionVerdict.keepCurrent);
      expect(at(5), ReaderSessionVerdict.keepSession);
      expect(at(8), ReaderSessionVerdict.aligned);
    });
  });
}
