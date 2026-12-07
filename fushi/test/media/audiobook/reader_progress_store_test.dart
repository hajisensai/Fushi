import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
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
    /// 小说阅读器的坐标：有精确锚给 exact，无锚行恢复走分数（unmeasured）。
    ReaderCharAnchor novelAnchor(ReaderPosition row) => row.charOffset == null
        ? ReaderCharAnchor.unmeasured
        : ReaderCharAnchor.exact(row.charOffset!);

    // BUG-5630：没有别的写者时，开书不翻页就关的 flush 不写、不换戳。戳同时是跨设备
    // 新者胜判据与「最近阅读」排序键，原样再存换新戳会让只打开过的设备盖掉别的设备
    // 更远的进度。首次打开（没有行）照常落库；真的动了照常写并换戳。
    test(
      'unmoved flush with no other writer keeps the row and its stamp',
      () async {
        final ReaderPosition opened = await seed('p', 3, 1000);
        final ReaderProgressSession session = repo.openSession(
          'p',
          opened: opened,
          anchorOf: novelAnchor,
        );
        final ReaderProgressOutcome flush = await session.commit(
          sectionIndex: 3,
          normCharOffset: 0,
          charAnchor: const ReaderCharAnchor.exact(7),
        );
        expect(flush, isA<ReaderProgressAligned>());
        expect(flush.written, isFalse);
        final ReaderPosition kept = (await repo.findByBookUid('p'))!;
        expect(kept.updatedAt, 1000);
        expect(kept.charOffset, 7);
        expect(session.base.updatedAt, 1000);

        final ReaderProgressOutcome moved = await session.commit(
          sectionIndex: 4,
          normCharOffset: 0,
          charAnchor: const ReaderCharAnchor.exact(7),
        );
        expect(moved.written, isTrue);
        expect((await repo.findByBookUid('p'))!.updatedAt, greaterThan(1000));
        await session.close();
      },
    );

    test('first open without a row still lands', () async {
      final ReaderProgressSession session = repo.openSession(
        'n',
        opened: null,
        anchorOf: novelAnchor,
      );
      final ReaderProgressOutcome first = await session.commit(
        sectionIndex: 0,
        normCharOffset: 0,
        charAnchor: const ReaderCharAnchor.exact(0),
      );
      expect(first.written, isTrue);
      expect(await repo.findByBookUid('n'), isNotNull);
      await session.close();
    });

    test(
      'measured anchor on an unanchored row fills only the anchor',
      () async {
        // 别的写者（同步 / Kavita）只给了分数，开书量出了精确锚：同一个位置多一项坐标，
        // 补上锚，戳原样。
        await repo.commit(
          const AdoptedProgressWrite(
            bookUid: 'u',
            sectionIndex: 3,
            normCharOffset: 500,
            charAnchor: ReaderCharAnchor.none,
            sourceStamp: 1000,
            guard: SourceNewer(),
          ),
        );
        final ReaderPosition opened = (await repo.findByBookUid('u'))!;
        expect(opened.charOffset, isNull);
        final ReaderProgressSession session = repo.openSession(
          'u',
          opened: opened,
          anchorOf: novelAnchor,
        );
        final ReaderProgressOutcome flush = await session.commit(
          sectionIndex: 3,
          normCharOffset: 500,
          charAnchor: const ReaderCharAnchor.exact(1234),
        );
        expect(flush, isA<ReaderProgressAligned>());
        final ReaderPosition filled = (await repo.findByBookUid('u'))!;
        expect(filled.charOffset, 1234);
        expect(filled.updatedAt, 1000);
        expect(session.base.charOffset, 1234);
        // 再关一次：锚已在，原样不写。
        final ReaderProgressOutcome again = await session.commit(
          sectionIndex: 3,
          normCharOffset: 500,
          charAnchor: const ReaderCharAnchor.exact(1234),
        );
        expect(again, isA<ReaderProgressAligned>());
        expect((await repo.findByBookUid('u'))!.updatedAt, 1000);
        await session.close();
      },
    );

    test('unmoved flush never overwrites a newer external landing', () async {
      final ReaderPosition opened = await seed('s', 3, 1000);
      final ReaderProgressSession session = repo.openSession(
        's',
        opened: opened,
        anchorOf: novelAnchor,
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
        anchorOf: novelAnchor,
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
        anchorOf: novelAnchor,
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
      final ReaderProgressMark base = ReaderProgressMark.of(
        ReaderPosition()
          ..bookUid = 's'
          ..sectionIndex = 3
          ..normCharOffset = 0
          ..updatedAt = 1000,
      );
      ReaderSessionVerdict at(int section) => reconcileSessionLanding(
        base: base,
        landed: landed,
        sectionIndex: section,
        normCharOffset: 0,
        charAnchor: ReaderCharAnchor.none,
        anchorOf: novelAnchor,
      );
      expect(at(3), ReaderSessionVerdict.keepCurrent);
      expect(at(5), ReaderSessionVerdict.keepSession);
      expect(at(8), ReaderSessionVerdict.aligned);
    });

    // BUG-5655 复审：会话写入判 aligned 时基线也要挪到现行行（与 reconcile 同一条规则），
    // 否则回到旧基线的位置会被当成「没动过」丢掉。
    test(
      'aligned commit moves the base; returning to the old place lands',
      () async {
        final ReaderPosition opened = await seed('s', 3, 1000);
        final ReaderProgressSession session = repo.openSession(
          's',
          opened: opened,
          anchorOf: novelAnchor,
        );
        await repo.commit(adopted('s', 8, 2000, const DecidedAgainst(1000)));
        final ReaderProgressOutcome aligned = await session.commit(
          sectionIndex: 8,
          normCharOffset: 0,
          charAnchor: ReaderCharAnchor.none,
        );
        expect(aligned, isA<ReaderProgressAligned>());
        expect(aligned.written, isFalse);
        expect(aligned.inPlace, isTrue);
        expect(session.base.updatedAt, 2000);
        expect(session.base.sectionIndex, 8);
        final ReaderProgressOutcome back = await session.commit(
          sectionIndex: 3,
          normCharOffset: 0,
          charAnchor: const ReaderCharAnchor.exact(7),
        );
        expect(back.written, isTrue, reason: '用户从外部落地的位置翻回旧处是新的动作');
        expect((await repo.findByBookUid('s'))!.sectionIndex, 3);
        await session.close();
      },
    );

    test('aligned commit still runs the alongside write', () async {
      final ReaderPosition opened = await seed('s', 3, 1000);
      final ReaderProgressSession session = repo.openSession(
        's',
        opened: opened,
        anchorOf: novelAnchor,
      );
      await repo.commit(adopted('s', 8, 2000, const DecidedAgainst(1000)));
      bool ran = false;
      final ReaderProgressOutcome outcome = await session.commit(
        sectionIndex: 8,
        normCharOffset: 0,
        charAnchor: ReaderCharAnchor.none,
        alongside: () async => ran = true,
      );
      expect(outcome, isA<ReaderProgressAligned>());
      expect(ran, isTrue, reason: '位置在位：章级进度 / 已读完照写');
      expect(
        (await repo.findByBookUid('s'))!.updatedAt,
        2000,
        reason: '同一位置不再写一遍',
      );
      await session.close();
    });

    // BUG-5655 复审：漫画 webtoon 的页内滚动只在精确锚上（分数恒 0）。同一张图里滚过
    // 也是动过：不跟外部落地、写入照常胜出。
    test(
      'moving within one page (exact anchor only) counts as moved',
      () async {
        final ReaderPosition opened = await seed('w', 3, 1000);
        final ReaderProgressSession session = repo.openSession(
          'w',
          opened: opened,
          anchorOf: novelAnchor,
        );
        final ReaderPosition landed = ReaderPosition()
          ..bookUid = 'w'
          ..sectionIndex = 5
          ..normCharOffset = 0
          ..charOffset = 0
          ..updatedAt = 2000;
        expect(
          session.reconcile(
            landed,
            sectionIndex: 3,
            normCharOffset: 0,
            charAnchor: const ReaderCharAnchor.exact(400),
          ),
          ReaderSessionVerdict.keepSession,
        );
        expect(
          session.reconcile(
            landed,
            sectionIndex: 3,
            normCharOffset: 0,
            charAnchor: const ReaderCharAnchor.exact(7),
          ),
          ReaderSessionVerdict.keepCurrent,
          reason: '真没动过（精确锚也还在开书处）才跟过去',
        );
        await repo.commit(adopted('w', 5, 2000, const DecidedAgainst(1000)));
        final ReaderProgressOutcome scrolled = await session.commit(
          sectionIndex: 3,
          normCharOffset: 0,
          charAnchor: const ReaderCharAnchor.exact(400),
        );
        expect(scrolled.written, isTrue);
        final ReaderPosition pos = (await repo.findByBookUid('w'))!;
        expect(pos.sectionIndex, 3);
        expect(pos.charOffset, 400);
        await session.close();
      },
    );
  });

  // BUG-5655 复审（第 3 轮）：云同步 / Kavita / 重置 / 外部导入写无锚行（char_offset
  // 为空），阅读器报告的却是它自己的锚（PDF 恒 exact(0)、漫画页内千分比、小说量出的
  // 精确偏移）。不换到阅读器坐标就拿库里的列比，开在无锚行上、一页没翻的会话会被判成
  // 「动过」：不跟外部落地，关书 flush 还把它盖回去。会话经 anchorOf 统一坐标后，四种
  // 阅读器在这种行上没动过都判 keepCurrent。
  // BUG-5630：裁决规则本身（纯函数）。
  group('decideSessionWrite', () {
    ReaderSessionVerdict decide({
      required int base,
      required int? current,
      required bool atBase,
      bool atCurrent = false,
    }) => decideSessionWrite(
      baseStamp: base,
      currentStamp: current,
      currentAtSession: () => atCurrent,
      baseAtSession: () => atBase,
    );

    test('no other writer, session unmoved: aligned (no write)', () {
      expect(
        decide(base: 1000, current: 1000, atBase: true, atCurrent: true),
        ReaderSessionVerdict.aligned,
      );
    });

    test('no other writer, session moved: keepSession', () {
      expect(
        decide(base: 1000, current: 1000, atBase: false),
        ReaderSessionVerdict.keepSession,
      );
    });

    test('no row yet (first open): keepSession even at the empty base', () {
      expect(
        decide(base: 0, current: null, atBase: true),
        ReaderSessionVerdict.keepSession,
      );
    });

    test('other writer: unchanged rules', () {
      expect(
        decide(base: 1000, current: 2000, atBase: true),
        ReaderSessionVerdict.keepCurrent,
      );
      expect(
        decide(base: 1000, current: 2000, atBase: false),
        ReaderSessionVerdict.keepSession,
      );
      expect(
        decide(base: 1000, current: 2000, atBase: true, atCurrent: true),
        ReaderSessionVerdict.aligned,
      );
    });
  });

  group('reader-domain anchors on an unanchored base row', () {
    int webtoonOffset(int? stored) =>
        stored == null || stored <= 0 ? 0 : stored.clamp(0, 1000);

    final List<_AnchorCase> cases = <_AnchorCase>[
      (
        name: 'pdf',
        anchorOf: (ReaderPosition _) => const ReaderCharAnchor.exact(0),
        norm: 0,
        unmoved: const ReaderCharAnchor.exact(0),
      ),
      (
        name: 'manga paged',
        anchorOf: (ReaderPosition _) => const ReaderCharAnchor.exact(0),
        norm: 0,
        unmoved: const ReaderCharAnchor.exact(0),
      ),
      (
        name: 'manga webtoon',
        anchorOf: (ReaderPosition row) =>
            ReaderCharAnchor.exact(webtoonOffset(row.charOffset)),
        norm: 0,
        unmoved: const ReaderCharAnchor.exact(0),
      ),
      (
        name: 'novel',
        anchorOf: (ReaderPosition row) => row.charOffset == null
            ? ReaderCharAnchor.unmeasured
            : ReaderCharAnchor.exact(row.charOffset!),
        norm: 500,
        unmoved: const ReaderCharAnchor.exact(1234),
      ),
    ];

    /// 别的写者（Kavita / 云同步）只给了分数：char_offset 落库为空。
    Future<ReaderPosition> openUnanchored(String uid, int norm) async {
      await repo.commit(
        AdoptedProgressWrite(
          bookUid: uid,
          sectionIndex: 3,
          normCharOffset: norm,
          charAnchor: ReaderCharAnchor.none,
          sourceStamp: 1000,
          guard: const SourceNewer(),
        ),
      );
      final ReaderPosition opened = (await repo.findByBookUid(uid))!;
      expect(opened.charOffset, isNull);
      return opened;
    }

    Future<void> land(String uid) => repo.commit(
      AdoptedProgressWrite(
        bookUid: uid,
        sectionIndex: 8,
        normCharOffset: 0,
        charAnchor: ReaderCharAnchor.none,
        sourceStamp: 2000,
        guard: const DecidedAgainst(1000),
      ),
    );

    for (final _AnchorCase c in cases) {
      test('${c.name}: unmoved session follows an external landing', () async {
        final ReaderProgressSession session = repo.openSession(
          c.name,
          opened: await openUnanchored(c.name, c.norm),
          anchorOf: c.anchorOf,
        );
        await land(c.name);
        final ReaderPosition landed = (await repo.findByBookUid(c.name))!;
        expect(
          session.reconcile(
            landed,
            sectionIndex: 3,
            normCharOffset: c.norm,
            charAnchor: c.unmoved,
          ),
          ReaderSessionVerdict.keepCurrent,
        );
        await session.close();
      });

      test('${c.name}: unmoved flush keeps the external landing', () async {
        final ReaderProgressSession session = repo.openSession(
          c.name,
          opened: await openUnanchored(c.name, c.norm),
          anchorOf: c.anchorOf,
        );
        await land(c.name);
        final ReaderProgressOutcome flush = await session.commit(
          sectionIndex: 3,
          normCharOffset: c.norm,
          charAnchor: c.unmoved,
        );
        expect(flush, isA<ReaderProgressKept>());
        final ReaderPosition pos = (await repo.findByBookUid(c.name))!;
        expect(pos.sectionIndex, 8);
        expect(pos.updatedAt, 2000);
        await session.close();
      });

      test('${c.name}: with no other writer the session lands', () async {
        final ReaderProgressSession session = repo.openSession(
          c.name,
          opened: await openUnanchored(c.name, c.norm),
          anchorOf: c.anchorOf,
        );
        final ReaderProgressOutcome written = await session.commit(
          sectionIndex: 4,
          normCharOffset: c.norm,
          charAnchor: c.unmoved,
        );
        expect(written.written, isTrue);
        await session.close();
      });
    }

    test('manga webtoon: scrolling within the opened page is moved', () async {
      final _AnchorCase webtoon = cases.firstWhere(
        (_AnchorCase c) => c.name == 'manga webtoon',
      );
      final ReaderProgressSession session = repo.openSession(
        'wt',
        opened: await openUnanchored('wt', 0),
        anchorOf: webtoon.anchorOf,
      );
      await land('wt');
      final ReaderProgressOutcome scrolled = await session.commit(
        sectionIndex: 3,
        normCharOffset: 0,
        charAnchor: const ReaderCharAnchor.exact(300),
      );
      expect(scrolled.written, isTrue);
      expect((await repo.findByBookUid('wt'))!.charOffset, 300);
      await session.close();
    });

    // BUG-5655 第 4 轮复审：基线的锚不能在建标记时就算死。漫画开书时阅读模式还没定下
    // （openSession 早于模式落定），会话中途也能切 webtoon / 翻页；anchorOf 读的是阅读器
    // 可变的模式。基线若存的是开会话那一刻算好的锚（翻页模式 = exact(0)），切到 webtoon
    // 后阅读器从这一行恢复报告的是 exact(500)，没动过的会话被判成动过：不跟外部落地，
    // 关书 flush 还把它盖回去。
    test(
      'the base row is re-anchored in the reader mode at compare time',
      () async {
        bool webtoon = false;
        ReaderCharAnchor mangaAnchor(ReaderPosition row) =>
            ReaderCharAnchor.exact(webtoon ? webtoonOffset(row.charOffset) : 0);
        await repo.commit(
          LocalProgressWrite(
            bookUid: 'mode',
            sectionIndex: 3,
            normCharOffset: 0,
            charAnchor: const ReaderCharAnchor.exact(500),
            atMs: 1000,
          ),
        );
        final ReaderPosition opened = (await repo.findByBookUid('mode'))!;
        expect(opened.charOffset, 500);
        final ReaderProgressSession session = repo.openSession(
          'mode',
          opened: opened,
          anchorOf: mangaAnchor,
        );
        webtoon = true;
        await land('mode');
        final ReaderPosition landed = (await repo.findByBookUid('mode'))!;
        expect(
          session.reconcile(
            landed,
            sectionIndex: 3,
            normCharOffset: 0,
            charAnchor: const ReaderCharAnchor.exact(500),
          ),
          ReaderSessionVerdict.keepCurrent,
          reason: '开书后才定下 webtoon：恢复到 500 千分比、一下没动',
        );
        final ReaderProgressOutcome flush = await session.commit(
          sectionIndex: 3,
          normCharOffset: 0,
          charAnchor: const ReaderCharAnchor.exact(500),
        );
        expect(flush, isA<ReaderProgressKept>());
        expect((await repo.findByBookUid('mode'))!.sectionIndex, 8);
        // 中途切回翻页：基线同样按翻页模式重算（exact(0)），没翻过的会话仍判没动过。
        webtoon = false;
        expect(
          session.reconcile(
            landed,
            sectionIndex: 3,
            normCharOffset: 0,
            charAnchor: const ReaderCharAnchor.exact(0),
          ),
          ReaderSessionVerdict.keepCurrent,
        );
        await session.close();
      },
    );

    test('anchors compare within one domain', () {
      const ReaderCharAnchor e0 = ReaderCharAnchor.exact(0);
      expect(e0.sameAs(const ReaderCharAnchor.exact(0)), isTrue);
      expect(e0.sameAs(const ReaderCharAnchor.exact(1)), isFalse);
      expect(e0.sameAs(ReaderCharAnchor.none), isFalse);
      expect(ReaderCharAnchor.none.sameAs(ReaderCharAnchor.none), isTrue);
      expect(ReaderCharAnchor.unmeasured.sameAs(e0), isTrue);
      expect(e0.sameAs(ReaderCharAnchor.unmeasured), isTrue);
    });
  });

  // BUG-5655 复审：外来时间戳的未来截断收进进度仓（BUG-3367 / BUG-5612 同一口径）。
  // 合并收口：书级进度仓对外只有一个入口，单章漫画（本地卷、互联单卷）的书级进度落它那
  // 一章的章状态（设计 §3.9），裁决 / 落地广播 / 阅读器会话与文字书同一套（BUG-5655 在
  // 漫画阅读器上的等价能力）；章节式漫画没有书级进度。
  group('single-volume manga lands on its chapter state', () {
    Future<String> insertManga(String key, {String? sourceMetadata}) async {
      await db
          .into(db.epubBooks)
          .insert(
            EpubBooksCompanion.insert(
              bookKey: key,
              uid: Value<String>('u-$key'),
              title: key,
              epubPath: 'manga.json',
              extractDir: StoredPath.external('/m/$key'),
              chapterCount: 1,
              chaptersJson: '[]',
              importedAt: 1,
              format: const Value<String>('manga'),
              sourceMetadata: Value<String?>(sourceMetadata),
            ),
          );
      return 'u-$key';
    }

    Future<MangaChapterStateRow?> volumeState(String uid) => db
        .getMangaChapterState(bookUid: uid, chapterKey: kLocalVolumeChapterKey);

    /// 漫画翻页模式的坐标：页就是位置。
    ReaderCharAnchor pagedAnchor(ReaderPosition _) =>
        const ReaderCharAnchor.exact(0);

    test(
      'adopted write lands on the chapter state, not reader_positions',
      () async {
        final String uid = await insertManga('vol');
        final ReaderProgressOutcome outcome = await repo.commit(
          AdoptedProgressWrite(
            bookUid: uid,
            sectionIndex: 7,
            normCharOffset: 0,
            charAnchor: const ReaderCharAnchor.exact(320),
            sourceStamp: 1000,
            guard: const SourceNewer(),
          ),
        );
        expect(outcome.written, isTrue);
        final MangaChapterStateRow row = (await volumeState(uid))!;
        expect(row.lastPage, 7);
        expect(row.lastFraction, 320);
        expect(row.updatedAt, 1000);
        expect(await db.getAllReaderPositions(), isEmpty);
        final ReaderPosition pos = (await repo.findByBookUid(uid))!;
        expect(pos.sectionIndex, 7);
        expect(pos.charOffset, 320);
      },
    );

    test(
      'unmoved reader flush keeps an external landing; the session hears it',
      () async {
        final String uid = await insertManga('vol');
        await repo.commit(
          LocalProgressWrite(
            bookUid: uid,
            sectionIndex: 3,
            normCharOffset: 0,
            charAnchor: const ReaderCharAnchor.exact(0),
            atMs: 1000,
          ),
        );
        final List<ReaderPosition> heard = <ReaderPosition>[];
        final ReaderProgressSession session = repo.openSession(
          uid,
          opened: await repo.findByBookUid(uid),
          anchorOf: pagedAnchor,
          onExternalLanding: heard.add,
        );
        // 会话开着时互联 / host 收 PUT 落了另一台设备读到的页。
        await repo.commit(
          AdoptedProgressWrite(
            bookUid: uid,
            sectionIndex: 9,
            normCharOffset: 0,
            charAnchor: const ReaderCharAnchor.exact(0),
            sourceStamp: 2000,
            guard: const DecidedAgainst(1000),
          ),
        );
        await Future<void>.delayed(Duration.zero);
        expect(heard.map((ReaderPosition p) => p.sectionIndex), <int>[9]);
        expect(
          session.reconcile(
            heard.single,
            sectionIndex: 3,
            normCharOffset: 0,
            charAnchor: const ReaderCharAnchor.exact(0),
          ),
          ReaderSessionVerdict.keepCurrent,
          reason: '没翻过的阅读器跟到外部落地',
        );
        bool extentWritten = false;
        final ReaderProgressOutcome flush = await session.commit(
          sectionIndex: 3,
          normCharOffset: 0,
          charAnchor: const ReaderCharAnchor.exact(0),
          alongside: () async => extentWritten = true,
        );
        expect(flush, isA<ReaderProgressKept>());
        expect(extentWritten, isFalse, reason: '位置被挡下时附带写入一并不写');
        expect((await volumeState(uid))!.lastPage, 9);
        await session.close();
      },
    );

    test(
      'a moved reader lands with its extent in the same transaction',
      () async {
        final String uid = await insertManga('vol');
        final ReaderProgressSession session = repo.openSession(
          uid,
          opened: null,
          anchorOf: pagedAnchor,
        );
        final ReaderProgressOutcome outcome = await session.commit(
          sectionIndex: 11,
          normCharOffset: 0,
          charAnchor: const ReaderCharAnchor.exact(0),
          alongside: () => db.updateMangaChapterExtent(
            bookUid: uid,
            chapterKey: kLocalVolumeChapterKey,
            pageCount: 12,
            readAt: 4242,
          ),
        );
        expect(outcome.written, isTrue);
        final MangaChapterStateRow row = (await volumeState(uid))!;
        expect(row.lastPage, 11);
        expect(row.pageCount, 12);
        expect(row.readAt, 4242);
        expect(row.viewedAt, row.updatedAt, reason: '阅读器落位置就是一次阅读');
        await session.close();
      },
    );

    test('interconnect volume lands on the peer book key chapter', () async {
      final String uid = await insertManga(
        'ic',
        sourceMetadata: _onlineDescriptor(runtime: 'interconnect', key: 'p-1'),
      );
      await repo.commit(
        AdoptedProgressWrite(
          bookUid: uid,
          sectionIndex: 2,
          normCharOffset: 0,
          charAnchor: ReaderCharAnchor.none,
          sourceStamp: 500,
          guard: const SourceNewer(),
        ),
      );
      final MangaChapterStateRow row = (await db.getMangaChapterState(
        bookUid: uid,
        chapterKey: 'p-1',
      ))!;
      expect(row.lastPage, 2);
      expect(row.lastFraction, -1, reason: 'none 写 -1（重置标记口径与文字书同列）');
    });

    test('chaptered manga has no book-level progress to commit', () async {
      final String uid = await insertManga(
        'ch',
        sourceMetadata: _onlineDescriptor(runtime: 'mihon', key: '/m/1'),
      );
      expect(await repo.findByBookUid(uid), isNull);
      await expectLater(
        repo.commit(
          AdoptedProgressWrite(
            bookUid: uid,
            sectionIndex: 1,
            normCharOffset: 0,
            charAnchor: ReaderCharAnchor.none,
            sourceStamp: 1,
            guard: const SourceNewer(),
          ),
        ),
        throwsArgumentError,
      );
    });
  });

  group('poisoned future stamps', () {
    final int year = const Duration(days: 365).inMilliseconds;

    Future<void> seedRaw(String uid, int section, int stamp) =>
        db.upsertReaderPosition(
          ReaderPositionsCompanion.insert(
            bookUid: uid,
            sectionIndex: section,
            normCharOffset: 0,
            updatedAt: stamp,
          ),
        );

    int now() => DateTime.now().millisecondsSinceEpoch;

    test('a poisoned local row counts as 0 for SourceNewer', () async {
      await seedRaw('p', 1, now() + year);
      final int at = now() - 1000;
      expect(
        (await repo.commit(adopted('p', 2, at, const SourceNewer()))).written,
        isTrue,
      );
      expect((await repo.findByBookUid('p'))!.updatedAt, at);
    });

    test(
      'a poisoned source is capped when landed and loses to a real row',
      () async {
        final int before = now();
        await repo.commit(adopted('q', 1, before + year, const SourceNewer()));
        final int landed = (await repo.findByBookUid('q'))!.updatedAt;
        expect(landed, lessThanOrEqualTo(now() + kSyncFutureStampToleranceMs));
        expect(landed, greaterThanOrEqualTo(before));

        await seed('r', 1, before - 1000);
        expect(
          (await repo.commit(
            adopted('r', 2, before + year, const SourceNewer()),
          )).written,
          isFalse,
          reason: '毒戳不压本机真实的较新值',
        );
      },
    );

    test('local and raised writes do not stack on a poisoned row', () async {
      await seedRaw('l', 1, now() + year);
      final int before = now();
      await repo.commit(
        const LocalProgressWrite(
          bookUid: 'l',
          sectionIndex: 0,
          normCharOffset: 0,
          charAnchor: ReaderCharAnchor.none,
        ),
      );
      final int local = (await repo.findByBookUid('l'))!.updatedAt;
      expect(local, inInclusiveRange(before, now()));

      await seedRaw('k', 1, now() + year);
      final int stored = (await repo.findByBookUid('k'))!.updatedAt;
      await repo.commit(
        adopted('k', 2, 500, DecidedAgainst(stored), raise: true),
      );
      expect(
        (await repo.findByBookUid('k'))!.updatedAt,
        500,
        reason: '毒戳按 0：来源时刻已新于可信本地戳，原样落，不在毒戳上 +1',
      );
    });
  });

  group('batch (backup merge)', () {
    test('commitAll lands newer / missing rows and counts them', () async {
      await seed('a', 1, 1000);
      await seed('b', 1, 3000);
      final List<ReaderProgressWrite> writes = <ReaderProgressWrite>[
        adopted('a', 2, 2000, const SourceNewer()),
        adopted('b', 2, 2000, const SourceNewer()),
        adopted('c', 2, 2000, const SourceNewer()),
      ];
      expect(await repo.countLandings(writes), 2);
      expect((await repo.findByBookUid('a'))!.sectionIndex, 1, reason: '预览不写');
      final List<String> seen = <String>[];
      final StreamSubscription<ReaderProgressLanding> sub = repo.landings
          .listen((ReaderProgressLanding l) => seen.add(l.position.bookUid));
      expect(await repo.commitAll(writes), 2);
      await pumpEventQueue();
      expect(seen, <String>['a', 'c']);
      expect((await repo.findByBookUid('b'))!.sectionIndex, 1);
      await sub.cancel();
    });

    test('AbsentLocally only fills books without a row', () async {
      await seed('a', 1, 1000);
      expect(
        await repo.commitAll(<ReaderProgressWrite>[
          adopted('a', 2, 9000, const AbsentLocally()),
          adopted('z', 2, 9000, const AbsentLocally()),
        ]),
        1,
      );
      expect((await repo.findByBookUid('a'))!.sectionIndex, 1);
      expect((await repo.findByBookUid('z'))!.sectionIndex, 2);
    });
  });

  // BUG-5655 复审：落库闭包交给数据库事务后，数据库对象就算截留了它（库外子类覆写
  // transaction——那是 `@nonVirtual` 的分析错误，这里故意压掉来造运行期截获），也只能在那次
  // 事务里跑一次，重放写不进库。
  group('transaction action is single-use', () {
    late _HoldingDatabase holding;
    late ReaderProgressStore held;

    setUp(() {
      holding = _HoldingDatabase();
      held = ReaderProgressStore(holding);
    });

    tearDown(() async {
      await holding.close();
    });

    LocalProgressWrite at(int section) => LocalProgressWrite(
      bookUid: 'held',
      sectionIndex: section,
      normCharOffset: 0,
      charAnchor: ReaderCharAnchor.unmeasured,
    );

    test('a held commit action cannot replay its write', () async {
      await held.commit(at(1));
      await held.commit(at(2));
      expect((await held.findByBookUid('held'))!.sectionIndex, 2);

      // 截留下来的是第一次提交（section 1）的 action：重放会把位置写回 1。
      await expectLater(
        holding.replay(0),
        throwsA(isA<ReaderProgressActionReplayed>()),
      );
      expect((await held.findByBookUid('held'))!.sectionIndex, 2);
    });

    test('a held commitAll action cannot replay its batch', () async {
      await held.commitAll(<ReaderProgressWrite>[at(1)]);
      await held.commit(at(2));
      await expectLater(
        holding.replay(0),
        throwsA(isA<ReaderProgressActionReplayed>()),
      );
      expect((await held.findByBookUid('held'))!.sectionIndex, 2);
    });
  });
}

/// 截留每个事务 action 的库（运行期截获的样子），[replay] 在事务外重放第 [index] 个。
final class _HoldingDatabase extends FushiDatabase {
  _HoldingDatabase() : super.forTesting(NativeDatabase.memory());

  final List<Future<Object?> Function()> _held = <Future<Object?> Function()>[];

  // 故意造运行期截获：FushiDatabase.transaction 是 @nonVirtual，正常代码覆写它是分析错误。
  // 诊断报在成员名 token 上（analyzer 的 best_practices_verifier 用 `.at(nameToken)`），
  // ignore 只管紧接的下一行，所以写在签名行正上方而不是 `@override` 上方。
  @override
  // ignore: invalid_override_of_non_virtual_member
  Future<T> transaction<T>(
    Future<T> Function() action, {
    bool requireNew = false,
  }) {
    _held.add(action);
    return super.transaction<T>(action, requireNew: requireNew);
  }

  Future<Object?> replay(int index) async => _held[index]();
}

/// 一种阅读器的坐标：库里一行怎么换成它的锚、开书分数、没动过时它报告的锚。
typedef _AnchorCase = ({
  String name,
  ReaderAnchorOf anchorOf,
  int norm,
  ReaderCharAnchor unmoved,
});

/// 在线漫画描述符（`OnlineMangaLibraryEntry` 的落库形状，形态判据见 `BookProgressShape.of`）。
String _onlineDescriptor({required String runtime, required String key}) =>
    jsonEncode(<String, Object?>{
      'type': 'hibiki-online-manga',
      'version': 3,
      'runtime': runtime,
      'extensionPackage': 'pkg',
      'sourceId': 'src',
      'series': <String, Object?>{
        'key': key,
        'title': 'T',
        'raw': <String, Object?>{},
      },
      'chapters': <Object?>[
        <String, Object?>{'key': key, 'name': ''},
      ],
    });
