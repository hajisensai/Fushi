// 复习库自己发的类型化变更流（SrsDbStore.changes，srs_store_change.dart）：
// - 本机写入：独占区收尾发一条，来源 local，带碰过的卡；一个独占区里的多次写入合成一条；
// - 读命令不发事件；
// - 别的副本对象写了同一个 profile：本副本 checkForChanges（或自己下一条命令之后）认出来，来源 external；
// - 副本作废时关流；绑定变化流（bindingChanges）是同一条流的子集；
// - 同步一轮拉进来的（真内核、两台设备经文件夹位置跑真的一轮）：来源 pulled，不触发推送（BUG-3823 / 反馈
//   I1Bg6uMZ32「同步自己唤醒自己」）；收段会话开着时本机自己的写入、知情方说明的本机写入仍是 local。
//
// 以前写入方各自记得递增 app 的修订号（srsRevisionProvider / bumpSrsRevision），漏一处就是列表不刷新。
import 'dart:async';
import 'dart:io';

import 'package:fushi_core/fushi_core.dart' show SrsCardCacheRow;
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_storage.dart';
import 'package:fushi_engine/srs/sync2/srs_folder_location.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'apkg/apkg_test_support.dart' show FakeFsrsEngine;
import 'support/srs_bulk_fixture.dart';
import 'support/srs_test_storage.dart';

const String _kSyncProfile = '01928c3e-0000-7000-8000-0000000000c7';

/// 等广播流把已经 add 的事件送完。
Future<void> _settle() => Future<void>.delayed(Duration.zero);

void main() {
  test('本机写入：独占区收尾发一条 local 事件，带碰过的卡；读不发事件', () async {
    final BulkFixture f = await BulkFixture.open(notes: 4);
    final SrsDbStore s = f.store;
    final List<SrsCardCacheRow> cards = await s.allCardRows();
    final List<SrsStoreChange> seen = <SrsStoreChange>[];
    final StreamSubscription<SrsStoreChange> sub = s.changes.listen(seen.add);
    addTearDown(sub.cancel);

    // 读：没有事件。
    await s.deckTree();
    await s.allCardRows();
    await _settle();
    expect(seen, isEmpty);

    await s.editField(SrsEntityKind.card, cards.first.id, SrsFieldKeys.flag, 3);
    await _settle();
    expect(seen, hasLength(1), reason: '$seen');
    expect(seen.single.origin, SrsChangeOrigin.local);
    expect(seen.single.needsPush, isTrue);
    expect(seen.single.content, isTrue, reason: '${seen.single}');
    expect(seen.single.binding, isFalse);
    expect(seen.single.cards, contains(cards.first.id));

    // 值没变的写入不落库：没有事件。
    seen.clear();
    await s.editField(SrsEntityKind.card, cards.first.id, SrsFieldKeys.flag, 3);
    await _settle();
    expect(seen, isEmpty);
  });

  test('一个独占区里的多次写入合成一条事件', () async {
    final BulkFixture f = await BulkFixture.open(notes: 4);
    final SrsDbStore s = f.store;
    final List<SrsCardCacheRow> cards = await s.allCardRows();
    final List<SrsStoreChange> seen = <SrsStoreChange>[];
    final StreamSubscription<SrsStoreChange> sub = s.changes.listen(seen.add);
    addTearDown(sub.cancel);

    await s.runExclusive(() async {
      for (final SrsCardCacheRow c in cards.take(3)) {
        await s.editField(SrsEntityKind.card, c.id, SrsFieldKeys.flag, 2);
      }
      // 独占区里的读也不提前报。
      await s.deckTree();
      await _settle();
      expect(seen, isEmpty);
    });
    await _settle();
    expect(seen, hasLength(1), reason: '$seen');
    expect(seen.single.origin, SrsChangeOrigin.local);
    expect(
      seen.single.cards,
      containsAll(<String>[
        for (final SrsCardCacheRow c in cards.take(3)) c.id,
      ]),
    );
  });

  test('别的副本对象写了同一个 profile：本副本认成 external，不当成本机写入去推', () async {
    final BulkFixture f = await BulkFixture.open(notes: 4);
    final SrsDbStore a = f.store;
    final SrsDbStore b = await SrsDbStore.open(
      core: f.core,
      profileUid: kBulkUid,
      deviceId: 'dev',
      engine: const FakeFsrsEngine(),
      trustedClock: fixedTrustedClock(),
      fallbackRolloverHour: () => 4,
    );
    final List<SrsCardCacheRow> cards = await a.allCardRows();
    // 立基线：b 先发过命令。
    await b.deckTree();
    final List<SrsStoreChange> seenA = <SrsStoreChange>[];
    final List<SrsStoreChange> seenB = <SrsStoreChange>[];
    final StreamSubscription<SrsStoreChange> subA = a.changes.listen(seenA.add);
    final StreamSubscription<SrsStoreChange> subB = b.changes.listen(seenB.add);
    addTearDown(subA.cancel);
    addTearDown(subB.cancel);

    await a.editField(SrsEntityKind.card, cards.first.id, SrsFieldKeys.flag, 4);
    await _settle();
    expect(seenA.single.origin, SrsChangeOrigin.local);
    expect(seenB, isEmpty, reason: 'b 还没看过库');

    b.checkForChanges();
    await _settle();
    expect(seenB, hasLength(1), reason: '$seenB');
    expect(seenB.single.origin, SrsChangeOrigin.external);
    expect(seenB.single.needsPush, isFalse);
    expect(seenB.single.cards, isNull, reason: '别人写的说不清碰了哪些卡');

    // 没有新变化：再看一眼不重复报。
    b.checkForChanges();
    await _settle();
    expect(seenB, hasLength(1));

    // 知情方说明那是本机写的（后台 isolate 里的另一个副本对象）：按本机写入报，但说不清碰了哪些卡。
    await a.editField(SrsEntityKind.card, cards[1].id, SrsFieldKeys.flag, 2);
    b.checkForChanges(unattributed: SrsChangeOrigin.local);
    await _settle();
    expect(seenB, hasLength(2));
    expect(seenB.last.origin, SrsChangeOrigin.local);
    expect(seenB.last.cards, isNull);
    seenB.removeLast();

    // 本副本有写入在途时来问：不提前把「发过本机写入」的记号用掉，等独占区收尾一起报，来源仍是本机写入。
    seenA.clear();
    final Future<void> write = a.editField(
      SrsEntityKind.card,
      cards[2].id,
      SrsFieldKeys.flag,
      3,
    );
    a.checkForChanges();
    await write;
    await _settle();
    expect(seenA, hasLength(1), reason: '$seenA');
    expect(seenA.single.origin, SrsChangeOrigin.local);
    b.checkForChanges();
    await _settle();
    seenB.removeLast();

    // 不主动看，自己下一条内核命令（这里是重取身份）之后也会认出来。
    await a.editField(SrsEntityKind.card, cards.last.id, SrsFieldKeys.flag, 1);
    await b.refreshIdentity();
    await _settle();
    expect(seenB, hasLength(2));
    expect(seenB.last.origin, SrsChangeOrigin.external);
  });

  test('副本作废时关流；绑定变化是同一条流里带 binding 的事件', () async {
    final BulkFixture f = await BulkFixture.open(notes: 1);
    final SrsDbStore s = f.store;
    final List<SrsStoreChange> seen = <SrsStoreChange>[];
    final Completer<void> done = Completer<void>();
    final StreamSubscription<SrsStoreChange> sub = s.changes.listen(
      seen.add,
      onDone: done.complete,
    );
    addTearDown(sub.cancel);
    int bindings = 0;
    final StreamSubscription<void> bsub = s.bindingChanges.listen(
      (_) => bindings++,
    );
    addTearDown(bsub.cancel);

    s.onBindingChanged();
    await _settle();
    expect(seen.single.binding, isTrue);
    expect(seen.single.origin, SrsChangeOrigin.external);
    expect(bindings, 1);

    await s.retire<void>(() async {}, reason: 'test');
    await done.future.timeout(const Duration(seconds: 5));
  });

  group('同步一轮拉进来的变化（真内核，两台设备经文件夹位置）', () {
    late Directory tmp;
    int t = DateTime.utc(2026, 11, 29, 9).millisecondsSinceEpoch;

    setUp(() {
      t = DateTime.utc(2026, 11, 29, 9).millisecondsSinceEpoch;
      tmp = Directory.systemTemp.createTempSync('srs_changes_sync_');
    });
    tearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } on FileSystemException {
        // 句柄滞后（Windows）：留给系统清理。
      }
    });

    Future<SrsDbStore> replica(SrsStorage st, String id) => SrsDbStore.open(
      core: st.core,
      profileUid: _kSyncProfile,
      deviceId: id,
      engine: const FakeFsrsEngine(),
      trustedClock: SrsTrustedClock(wallClockMs: () => t, bootClockMs: () => t),
    );

    Future<(SrsStorage, SrsDbStore)> device(String id) async {
      final SrsStorage st = await openTestSrsStorage();
      st.core.sync2(SrsKernelOp.identity, <String, Object?>{
        'profile': _kSyncProfile,
        'now': t,
      });
      return (st, await replica(st, id));
    }

    Future<String> addNote(SrsDbStore s, String text) {
      t += 1000;
      return s.createNote(
        noteTypeId: s.lapisNoteTypeId,
        fieldsById: <String, String>{
          srsLapisFieldId(s.profileUid, 'Expression'): text,
        },
      );
    }

    Future<void> round(SrsFolderLocation loc, SrsDbStore s) async {
      t += 1000;
      final SrsFolderSyncReport r = await srsSyncFolderLocation(
        location: loc,
        store: s,
      );
      expect(r.ops?.error, isNull);
    }

    test('拉入报 pulled、不要推送；收段会话期间本机自己的写入与知情方说明的本机写入仍是 local', () async {
      final SrsFolderLocation loc = SrsFolderLocation(
        id: 'usb',
        path: (Directory(p.join(tmp.path, 'usb'))..createSync()).path,
        media: false,
      );
      final (_, SrsDbStore a) = await device('a');
      final (SrsStorage stB, SrsDbStore b) = await device('b');
      await addNote(a, '猫');
      await addNote(b, '犬');
      // 先收敛（b 并进 a 的集合 / 反过来，绑定变化都发生在这里）。
      for (int i = 0; i < 2; i++) {
        await round(loc, a);
        await round(loc, b);
      }
      await _settle();

      final List<SrsStoreChange> seen = <SrsStoreChange>[];
      final StreamSubscription<SrsStoreChange> sub = b.changes.listen(seen.add);
      addTearDown(sub.cancel);

      // a 写一条、发出去；b 这一轮只收：真内核的 ingest + ingest_finish 落到 b。
      final String note = await addNote(a, '鳥');
      await round(loc, a);
      expect(await b.note(note), isNull);
      await round(loc, b);
      await _settle();
      expect(await b.note(note), isNotNull, reason: '这一轮真的拉进来了');
      expect(seen, isNotEmpty, reason: '拉入要叫界面重读');
      expect(
        seen.any((SrsStoreChange c) => c.content),
        isTrue,
        reason: '$seen',
      );
      expect(
        seen.map((SrsStoreChange c) => c.origin).toSet(),
        <SrsChangeOrigin>{SrsChangeOrigin.pulled},
        reason: '同步一轮自己落的变化不是本机写入：$seen',
      );
      expect(seen.any((SrsStoreChange c) => c.needsPush), isFalse);

      // 收段会话开着时本机自己写：本机写入压过拉入，照样要推。
      seen.clear();
      final List<SrsCardCacheRow> cards = await b.cardsOfNote(note);
      await b.sync2IngestBegin();
      try {
        t += 1000;
        await b.editField(
          SrsEntityKind.card,
          cards.first.id,
          SrsFieldKeys.flag,
          3,
        );
        await _settle();
        expect(seen, hasLength(1), reason: '$seen');
        expect(seen.single.origin, SrsChangeOrigin.local);
        expect(seen.single.needsPush, isTrue);

        // 收段会话开着时另一个副本对象（后台 isolate 的导入 / 出处搬迁）落了库，知情方说明那是本机写入：
        // 同样报 local——报成 pulled 就少推一轮，别的位置要等下一次定时同步才拿到。
        seen.clear();
        final SrsDbStore other = await replica(stB, 'b');
        t += 1000;
        await other.editField(
          SrsEntityKind.card,
          cards.first.id,
          SrsFieldKeys.flag,
          4,
        );
        b.checkForChanges(unattributed: SrsChangeOrigin.local);
        await _settle();
        expect(seen, hasLength(1), reason: '$seen');
        expect(seen.single.origin, SrsChangeOrigin.local);
        expect(seen.single.needsPush, isTrue);

        // 不知情（缺省）时，收段会话期间认不出来源的变化按拉入报。
        seen.clear();
        t += 1000;
        await other.editField(
          SrsEntityKind.card,
          cards.first.id,
          SrsFieldKeys.flag,
          1,
        );
        b.checkForChanges();
        await _settle();
        expect(seen.single.origin, SrsChangeOrigin.pulled);
      } finally {
        await b.sync2IngestEnd();
      }
    });
  });
}
