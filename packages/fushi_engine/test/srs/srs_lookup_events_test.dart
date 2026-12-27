// 查词事件的 Dart 绑定（SrsDbStore.recordLookup / lookupEventsBetween / lookupEventsForWord / lookupEventsAll，
// 内核 native/fushi_fsrs/src/store/gen4/cmd/lookups.rs）经真实内核钉住：
//
// - 写进去什么读出来什么（全部字段、候选、卡 ID、各来源）；同一个事件 ID 再记返回 false、不多出一条；
// - 时间窗 [from, to)、词键（词头 + 读音 / 只给词头）；
// - 全量流式读跨多页不重不漏、顺序 = (时刻, 事件 ID)；
// - 记一条是本机写：发变更（同步据此推送），不推进本机修订号（缓存指纹不变）；坏的事件内核拒绝、什么都不写；
// - 线上值：来源 / 词键来源的线上值与内核冻结的表相同，认不得的新值按 other / local 读。
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_storage.dart';
import 'package:test/test.dart';

import 'apkg/apkg_test_support.dart' show FakeFsrsEngine;
import 'support/srs_test_storage.dart';

const String kUid = '01928c3e-0000-7000-8000-00000000d7a6';

Future<SrsDbStore> _open(SrsStorage storage) => SrsDbStore.open(
  core: storage.core,
  profileUid: kUid,
  deviceId: 'dev',
  engine: const FakeFsrsEngine(),
  fallbackRolloverHour: () => 4,
);

String _uuid(int n) =>
    '0193a1b2-0000-7000-8000-${n.toRadixString(16).padLeft(12, '0')}';

SrsLookupEvent _event(
  int n,
  int at, {
  String headword = '鯨',
  String reading = 'くじら',
  SrsLookupSource source = SrsLookupSource.reader,
}) => SrsLookupEvent(
  id: _uuid(0x1000 + n),
  atMs: at,
  headword: headword,
  reading: reading,
  keySource: SrsLookupKeySource.jmdict,
  source: source,
  dwellMs: 100 + n,
);

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test('原句：写得进、要了才读得出，默认读（捐赠导出）里没有', () async {
    final SrsStorage storage = await openTestSrsStorage();
    final SrsDbStore s = await _open(storage);
    final SrsLookupEvent plain = _event(1, 5000);
    const SrsLookupContext context = SrsLookupContext(
      sentence: '鯨を見た',
      offset: 0,
      shownMs: 2400,
    );
    final SrsLookupEvent full = SrsLookupEvent.fromJson(<String, Object?>{
      ...plain.toJson(),
      'context': context.toJson(),
    });
    expect(full.context, context);
    expect(full.withCardId(_uuid(7)).context, context);
    expect(await s.recordLookup(full), isTrue);
    expect(await s.lookupEventsAll().toList(), <SrsLookupEvent>[plain]);
    expect(
      await s.lookupEventsAll(withContext: true).toList(),
      <SrsLookupEvent>[full],
    );
    expect(
      await s.lookupEventsAll(fromMs: 5001, withContext: true).toList(),
      isEmpty,
    );
  });

  test('写进去什么读出来什么；同一个事件 ID 只记一次；窗口与词键', () async {
    final SrsStorage storage = await openTestSrsStorage();
    final SrsDbStore s = await _open(storage);
    final int rev0 = s.revision;
    final SrsLookupEvent full = SrsLookupEvent(
      id: _uuid(1),
      atMs: 1000,
      headword: '鯨',
      reading: 'くじら',
      keySource: SrsLookupKeySource.local,
      source: SrsLookupSource.srsReview,
      dwellMs: 4321,
      cardId: _uuid(0xc0a7d),
      candidates: const <SrsLookupKey>[(headword: '勇魚', reading: 'いさな')],
    );
    final Future<SrsStoreChange> change = s.changes.first;
    expect(await s.recordLookup(full), isTrue);
    await change;
    // 发了变更（同步据此知道有东西要推），但不推进本机修订号：修订号只拼缓存指纹，查词不改任何缓存的投影。
    expect(s.revision, rev0, reason: '查词不让缓存重读');
    expect(await s.recordLookup(full), isFalse, reason: '同一个事件 ID 不再写');

    final List<SrsLookupSource> sources = SrsLookupSource.values;
    for (int i = 0; i < sources.length; i++) {
      expect(
        await s.recordLookup(
          _event(
            i,
            2000 + i * 1000,
            headword: i.isEven ? '猫' : '鯨',
            reading: i == 3 ? 'げい' : (i.isEven ? 'ねこ' : 'くじら'),
            source: sources[i],
          ),
        ),
        isTrue,
      );
    }
    final List<SrsLookupEvent> all = await s.lookupEventsBetween();
    expect(all.length, 1 + sources.length);
    expect(all.first, full);
    expect(<SrsLookupSource>[
      for (final SrsLookupEvent e in all.skip(1)) e.source,
    ], sources);

    final List<SrsLookupEvent> window = await s.lookupEventsBetween(
      fromMs: 3000,
      toMs: 5000,
    );
    expect(
      <int>[for (final SrsLookupEvent e in window) e.atMs],
      <int>[3000, 4000],
    );

    final List<SrsLookupEvent> kujira = await s.lookupEventsForWord(
      '鯨',
      reading: 'くじら',
    );
    expect(
      <int>[for (final SrsLookupEvent e in kujira) e.atMs],
      <int>[1000, 3000, 7000],
    );
    expect((await s.lookupEventsForWord('鯨')).length, 4);
    expect((await s.lookupEventsForWord('鯨', fromMs: 3500)).length, 2);
    expect(await s.lookupEventsForWord('無'), isEmpty);

    // 另开的副本对象读到同一份（落在库里、不在副本内存里）。
    final SrsDbStore other = await _open(storage);
    expect(await other.lookupEventsBetween(), all);
  });

  test('彻底清除：空条件拒绝，词头、时间窗和全库分别生效', () async {
    final SrsStorage storage = await openTestSrsStorage();
    final SrsDbStore s = await _open(storage);
    await s.recordLookup(_event(1, 1000));
    await s.recordLookup(_event(2, 2000, headword: '猫', reading: 'ねこ'));
    await s.recordLookup(_event(3, 3000, headword: '犬', reading: 'いぬ'));
    expect(
      () => s.purgeLookupWord('  ', kept: SrsPurgeKept.leave),
      throwsArgumentError,
    );
    expect(
      () => s.purgeLookupWindow(fromMs: 10, toMs: 10, kept: SrsPurgeKept.leave),
      throwsArgumentError,
    );
    expect((await s.purgeLookupWord('鯨', kept: SrsPurgeKept.leave)).cleared, 1);
    expect(
      (await s.purgeLookupWindow(
        fromMs: 2000,
        toMs: 3000,
        kept: SrsPurgeKept.leave,
      )).cleared,
      1,
    );
    expect((await s.lookupEventsAll().toList()).single.headword, '犬');
    expect((await s.purgeAllLookups(kept: SrsPurgeKept.leave)).cleared, 1);
    expect((await s.purgeAllLookups(kept: SrsPurgeKept.leave)).cleared, 0);
    expect(await (await _open(storage)).lookupEventsBetween(), isEmpty);
  });

  test('全量流式读跨多页不重不漏，同一时刻按事件 ID 排', () async {
    final SrsStorage storage = await openTestSrsStorage();
    final SrsDbStore s = await _open(storage);
    // 25 条，时刻成对相同，事件 ID 倒着记：读出的顺序仍是 (时刻, 事件 ID)。
    for (int n = 24; n >= 0; n--) {
      await s.recordLookup(_event(n, 1000 + (n ~/ 2) * 10));
    }
    final List<SrsLookupEvent> want = await s.lookupEventsBetween();
    expect(want.length, 25);
    for (int i = 1; i < want.length; i++) {
      final SrsLookupEvent a = want[i - 1];
      final SrsLookupEvent b = want[i];
      expect(
        a.atMs < b.atMs || (a.atMs == b.atMs && a.id.compareTo(b.id) < 0),
        isTrue,
        reason: '$a / $b',
      );
    }
    for (final int pageSize in <int>[1, 4, 25, 26, 2000]) {
      expect(
        await s.lookupEventsAll(pageSize: pageSize).toList(),
        want,
        reason: 'pageSize $pageSize',
      );
    }
  });

  test('坏的事件内核拒绝、什么都不写', () async {
    final SrsStorage storage = await openTestSrsStorage();
    final SrsDbStore s = await _open(storage);
    final List<SrsLookupEvent> bad = <SrsLookupEvent>[
      const SrsLookupEvent(
        id: 'not-a-uuid',
        atMs: 1,
        headword: '鯨',
        reading: '',
        keySource: SrsLookupKeySource.jmdict,
        source: SrsLookupSource.reader,
      ),
      SrsLookupEvent(
        id: _uuid(1),
        atMs: -1,
        headword: '鯨',
        reading: '',
        keySource: SrsLookupKeySource.jmdict,
        source: SrsLookupSource.reader,
      ),
      SrsLookupEvent(
        id: _uuid(2),
        atMs: 1,
        headword: '',
        reading: '',
        keySource: SrsLookupKeySource.jmdict,
        source: SrsLookupSource.reader,
      ),
      SrsLookupEvent(
        id: _uuid(3),
        atMs: 1,
        headword: '鯨',
        reading: '',
        keySource: SrsLookupKeySource.jmdict,
        source: SrsLookupSource.reader,
        cardId: 'card-1',
      ),
    ];
    for (final SrsLookupEvent e in bad) {
      await expectLater(s.recordLookup(e), throwsA(anything), reason: '$e');
    }
    expect(await s.lookupEventsBetween(), isEmpty);
  });

  test('线上值与内核冻结的表相同；认不得的新值按 other / local 读', () {
    expect(
      <String>[for (final SrsLookupSource v in SrsLookupSource.values) v.wire],
      <String>['reader', 'video', 'galgame', 'global', 'srs_review', 'other'],
    );
    expect(
      <String>[
        for (final SrsLookupKeySource v in SrsLookupKeySource.values) v.wire,
      ],
      <String>['jmdict', 'local'],
    );
    final SrsLookupEvent e = SrsLookupEvent.fromJson(<String, Object?>{
      'id': _uuid(9),
      'at': 5,
      'headword': '鯨',
      'reading': '',
      'keySrc': 'dictpack',
      'source': 'browser',
      'dwellMs': 0,
      'cardId': null,
      'candidates': <Object?>[],
    });
    expect(e.source, SrsLookupSource.other);
    expect(e.keySource, SrsLookupKeySource.local);
    expect(SrsLookupEvent.fromJson(_event(1, 2).toJson()), _event(1, 2));
  });
}
