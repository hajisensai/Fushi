import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/aggregate_snapshot.dart';
import 'package:fushi_engine/sync/aggregate_web_browser.dart';
import 'package:fushi_engine/sync/collection_manifest.dart';
import 'package:fushi_engine/sync/collection_sync_engine.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show VideoPlaybackSyncState;
import 'package:fushi_engine/sync/tag_sync.dart';

/// 架构重构 B7 返修：清单类落地原语（标签时钟、私密 / NSFW / 上锁时钟、解锁口令、合集
/// 手动序、作品图谱）与 §6 同类的在线 LWW（书 CSS、网页书签、视频播放偏好）自己持有
/// 跨设备时间戳纪律（BUG-3367 毒戳）。在线同步与备份合并都经这些原语落地。
///
/// 每个原语两例：「对端毒戳压不住本机真实值」「本机已存的毒戳被对端正常值盖掉（自愈）」。
/// 本机毒戳用「把 nowMs 拨到毒戳之后」的方式原样写进库（模拟截断规则上线前落下的戳）。
void main() {
  const int year = 365 * 24 * 60 * 60 * 1000;
  const int now = 1800000000000;
  const int poison = now + year;
  const int real = now - 1000;
  const int older = now - 5000;
  const int cap = now + kSyncFutureStampToleranceMs;
  // 「毒戳还不是毒戳」的时刻：用它当 nowMs 落库，戳原样存下来。
  const int plantNow = poison + 1;

  FushiDatabase memoryDb() {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    return db;
  }

  group('判据', () {
    test('compareSyncStamps：可信值优先、平手比原始值', () {
      expect(compareSyncStamps(real, poison, nowMs: now), greaterThan(0));
      expect(compareSyncStamps(poison, 0, nowMs: now), greaterThan(0));
      expect(compareSyncStamps(real, real, nowMs: now), 0);
    });

    test('mergeSyncClockStamps：取新、毒戳落成 0（与顺序无关）', () {
      expect(mergeSyncClockStamps(null, poison, nowMs: now), 0);
      expect(mergeSyncClockStamps(poison, null, nowMs: now), 0);
      expect(mergeSyncClockStamps(real, poison, nowMs: now), real);
      expect(mergeSyncClockStamps(poison, real, nowMs: now), real);
      expect(mergeSyncClockStamps(older, real, nowMs: now), real);
      expect(mergeSyncClockStamps(null, null, nowMs: now), isNull);
    });

    test('syncStampCovers：对端毒戳不算覆盖本机真实戳', () {
      expect(syncStampCovers(poison, real, nowMs: now), isFalse);
      expect(syncStampCovers(real, poison, nowMs: now), isTrue);
      expect(syncStampCovers(null, null, nowMs: now), isTrue);
    });

    test('syncStampCovers：可信值平手时对端毒戳不算覆盖（本机已落 0 / 本机也是毒戳）', () {
      expect(syncStampCovers(poison, 0, nowMs: now), isFalse);
      expect(syncStampCovers(poison, poison + 1, nowMs: now), isFalse);
      expect(syncStampCovers(0, poison, nowMs: now), isTrue);
      expect(syncStampCovers(0, 0, nowMs: now), isTrue);
      expect(syncStampSupersedes(poison, 0, nowMs: now), isFalse);
      expect(syncStampSupersedes(real, 0, nowMs: now), isTrue);
    });

    test('成对时钟读路径：毒戳按 0 与另一只比', () {
      expect(
        isPrivateByClock((privateAt: poison, clearedAt: real), nowMs: now),
        isFalse,
      );
      expect(
        isNsfwByClock((nsfwAt: real, clearedAt: poison), nowMs: now),
        isTrue,
      );
      expect(
        isLockedByClock((lockedAt: poison, clearedAt: null), nowMs: now),
        isTrue,
      );
      expect(
        isLockedByClock((lockedAt: real, clearedAt: real), nowMs: now),
        isFalse,
      );
    });
  });

  group('标签时钟（mergeRemoteTagClocks）', () {
    test('对端毒戳墓碑删不掉本机真实的加入', () async {
      final FushiDatabase db = memoryDb();
      await db.mergeRemoteTagClocks(
        TagHostKind.video,
        'v1',
        remoteAddedAt: const <String, int>{'N1': real},
        nowMs: now,
      );
      await db.mergeRemoteTagClocks(
        TagHostKind.video,
        'v1',
        remoteAddedAt: const <String, int>{},
        remoteTombstones: const <String, int>{'N1': poison},
        nowMs: now,
      );
      final TagClockSet clocks = (await db.allTagClocksForKind(
        TagHostKind.video,
      ))['v1']!;
      expect(clocks.addedAt, <String, int>{'N1': real});
      expect(clocks.tombstones, isEmpty);
    });

    test('本机已存的毒戳墓碑被对端正常的加入盖掉', () async {
      final FushiDatabase db = memoryDb();
      await db.mergeRemoteTagClocks(
        TagHostKind.video,
        'v1',
        remoteAddedAt: const <String, int>{},
        remoteTombstones: const <String, int>{'N1': poison},
        nowMs: plantNow,
      );
      await db.mergeRemoteTagClocks(
        TagHostKind.video,
        'v1',
        remoteAddedAt: const <String, int>{'N1': real},
        nowMs: now,
      );
      final TagClockSet clocks = (await db.allTagClocksForKind(
        TagHostKind.video,
      ))['v1']!;
      expect(clocks.addedAt, <String, int>{'N1': real});
      expect(clocks.tombstones, isEmpty);
    });

    test('对端毒戳加入照样生效，但戳落成 0（之后任何真实的移除都压过它）', () async {
      final FushiDatabase db = memoryDb();
      await db.mergeRemoteTagClocks(
        TagHostKind.video,
        'v1',
        remoteAddedAt: const <String, int>{'N1': poison},
        nowMs: now,
      );
      expect(
        (await db.allTagClocksForKind(TagHostKind.video))['v1']!.addedAt,
        <String, int>{'N1': 0},
      );
      await db.mergeRemoteTagClocks(
        TagHostKind.video,
        'v1',
        remoteAddedAt: const <String, int>{},
        remoteTombstones: const <String, int>{'N1': older},
        nowMs: now,
      );
      expect(
        (await db.allTagClocksForKind(TagHostKind.video))['v1']!.tombstones,
        <String, int>{'N1': older},
      );
    });
  });

  group('作品级标记时钟', () {
    test('私密：对端毒戳设不压本机真实取消；本机毒戳设被对端正常取消盖掉', () async {
      final FushiDatabase db = memoryDb();
      await db.setMediaPrivate(TagHostKind.epub, 'a', false, at: real);
      await db.mergeRemotePrivacyClock(TagHostKind.epub, 'a', (
        privateAt: poison,
        clearedAt: null,
      ), nowMs: now);
      expect(await db.isMediaPrivate(TagHostKind.epub, 'a'), isFalse);

      await db.mergeRemotePrivacyClock(TagHostKind.epub, 'b', (
        privateAt: poison,
        clearedAt: null,
      ), nowMs: plantNow);
      await db.mergeRemotePrivacyClock(TagHostKind.epub, 'b', (
        privateAt: null,
        clearedAt: real,
      ), nowMs: now);
      expect(await db.isMediaPrivate(TagHostKind.epub, 'b'), isFalse);
    });

    test('NSFW：同一纪律', () async {
      final FushiDatabase db = memoryDb();
      await db.setMediaNsfw(TagHostKind.epub, 'a', false, at: real);
      await db.mergeRemoteNsfwClock(TagHostKind.epub, 'a', (
        nsfwAt: poison,
        clearedAt: null,
      ), nowMs: now);
      expect(await db.isMediaNsfw(TagHostKind.epub, 'a'), isFalse);

      await db.mergeRemoteNsfwClock(TagHostKind.epub, 'b', (
        nsfwAt: poison,
        clearedAt: null,
      ), nowMs: plantNow);
      await db.mergeRemoteNsfwClock(TagHostKind.epub, 'b', (
        nsfwAt: null,
        clearedAt: real,
      ), nowMs: now);
      expect(await db.isMediaNsfw(TagHostKind.epub, 'b'), isFalse);
    });

    test('上锁：同一纪律', () async {
      final FushiDatabase db = memoryDb();
      await db.setMediaLocked(TagHostKind.epub, 'a', false, at: real);
      await db.mergeRemoteLockClock(TagHostKind.epub, 'a', (
        lockedAt: poison,
        clearedAt: null,
      ), nowMs: now);
      expect(await db.isMediaLocked(TagHostKind.epub, 'a'), isFalse);

      await db.mergeRemoteLockClock(TagHostKind.epub, 'b', (
        lockedAt: poison,
        clearedAt: null,
      ), nowMs: plantNow);
      await db.mergeRemoteLockClock(TagHostKind.epub, 'b', (
        lockedAt: null,
        clearedAt: real,
      ), nowMs: now);
      expect(await db.isMediaLocked(TagHostKind.epub, 'b'), isFalse);
    });

    // 本机 setter 与读路径都按真实当前时刻判毒戳：毒戳相对真实时钟种下。
    group('本机已存毒戳 + 本机 setter 反向操作', () {
      final int wallPoison = DateTime.now().millisecondsSinceEpoch + year;
      final int wallPlant = wallPoison + 1;

      test('私密：已存毒戳设 → 本机取消生效；已存毒戳取消 → 本机设生效', () async {
        final FushiDatabase db = memoryDb();
        await db.mergeRemotePrivacyClock(TagHostKind.epub, 'a', (
          privateAt: wallPoison,
          clearedAt: null,
        ), nowMs: wallPlant);
        expect(await db.isMediaPrivate(TagHostKind.epub, 'a'), isTrue);
        await db.setMediaPrivate(TagHostKind.epub, 'a', false);
        expect(await db.isMediaPrivate(TagHostKind.epub, 'a'), isFalse);
        expect(
          (await db.mediaPrivacyClock(TagHostKind.epub, 'a')).privateAt,
          0,
        );

        await db.mergeRemotePrivacyClock(TagHostKind.epub, 'b', (
          privateAt: null,
          clearedAt: wallPoison,
        ), nowMs: wallPlant);
        await db.setMediaPrivate(TagHostKind.epub, 'b', true);
        expect(await db.isMediaPrivate(TagHostKind.epub, 'b'), isTrue);
        expect(await db.privateEntryKeys(TagHostKind.epub), <String>{'b'});
      });

      test('NSFW：同一纪律', () async {
        final FushiDatabase db = memoryDb();
        await db.mergeRemoteNsfwClock(TagHostKind.epub, 'a', (
          nsfwAt: wallPoison,
          clearedAt: null,
        ), nowMs: wallPlant);
        await db.setMediaNsfw(TagHostKind.epub, 'a', false);
        expect(await db.isMediaNsfw(TagHostKind.epub, 'a'), isFalse);
        expect((await db.mediaNsfwClock(TagHostKind.epub, 'a')).nsfwAt, 0);

        await db.mergeRemoteNsfwClock(TagHostKind.epub, 'b', (
          nsfwAt: null,
          clearedAt: wallPoison,
        ), nowMs: wallPlant);
        await db.setMediaNsfw(TagHostKind.epub, 'b', true);
        expect(await db.isMediaNsfw(TagHostKind.epub, 'b'), isTrue);
        expect(await db.nsfwEntryKeys(TagHostKind.epub), <String>{'b'});
      });

      test('上锁：同一纪律', () async {
        final FushiDatabase db = memoryDb();
        await db.mergeRemoteLockClock(TagHostKind.epub, 'a', (
          lockedAt: wallPoison,
          clearedAt: null,
        ), nowMs: wallPlant);
        await db.setMediaLocked(TagHostKind.epub, 'a', false);
        expect(await db.isMediaLocked(TagHostKind.epub, 'a'), isFalse);
        expect((await db.mediaLockClock(TagHostKind.epub, 'a')).lockedAt, 0);

        await db.mergeRemoteLockClock(TagHostKind.epub, 'b', (
          lockedAt: null,
          clearedAt: wallPoison,
        ), nowMs: wallPlant);
        await db.setMediaLocked(TagHostKind.epub, 'b', true);
        expect(await db.isMediaLocked(TagHostKind.epub, 'b'), isTrue);
        expect(await db.lockedEntryKeys(TagHostKind.epub), <String>{'b'});
      });
    });

    test('清单覆盖：client 已落 0、host 存毒戳 → 判没覆盖（推过去让 host 自愈）', () {
      TagManifest manifest({
        MediaPrivacyClock? privacy,
        MediaNsfwClock? nsfw,
        MediaLockClock? locked,
        Map<String, int> addedAt = const <String, int>{},
        Map<String, int> tombstones = const <String, int>{},
      }) => TagManifest(
        entries: <TagManifestEntry>[
          TagManifestEntry(
            kind: TagHostKind.epub.dbValue,
            key: 'a',
            addedAt: addedAt,
            tombstones: tombstones,
            privacy: privacy,
            nsfw: nsfw,
            locked: locked,
          ),
        ],
      );
      expect(
        tagManifestCovers(
          manifest(privacy: (privateAt: poison, clearedAt: null)),
          manifest(privacy: (privateAt: 0, clearedAt: null)),
          nowMs: now,
        ),
        isFalse,
      );
      expect(
        tagManifestCovers(
          manifest(nsfw: (nsfwAt: null, clearedAt: poison)),
          manifest(nsfw: (nsfwAt: null, clearedAt: 0)),
          nowMs: now,
        ),
        isFalse,
      );
      expect(
        tagManifestCovers(
          manifest(locked: (lockedAt: poison, clearedAt: null)),
          manifest(locked: (lockedAt: 0, clearedAt: null)),
          nowMs: now,
        ),
        isFalse,
      );
      expect(
        tagManifestCovers(
          manifest(addedAt: const <String, int>{'N1': poison}),
          manifest(addedAt: const <String, int>{'N1': 0}),
          nowMs: now,
        ),
        isFalse,
      );
      // host 自愈之后（也落成 0）两端平手，不再推：收敛。
      expect(
        tagManifestCovers(
          manifest(locked: (lockedAt: 0, clearedAt: null)),
          manifest(locked: (lockedAt: 0, clearedAt: null)),
          nowMs: now,
        ),
        isTrue,
      );
    });
  });

  group('解锁口令（mergeRemoteLockCredential）', () {
    test('对端毒戳口令替换不了本机口令', () async {
      final FushiDatabase db = memoryDb();
      await db.setMediaLockCredential('mine', at: real);
      await db.mergeRemoteLockCredential((
        verifier: 'evil',
        updatedAt: poison,
      ), nowMs: now);
      expect((await db.mediaLockCredential())!.verifier, 'mine');
    });

    test('本机已存的毒戳口令被对端正常的修改盖掉', () async {
      final FushiDatabase db = memoryDb();
      await db.mergeRemoteLockCredential((
        verifier: 'stale',
        updatedAt: poison,
      ), nowMs: plantNow);
      await db.mergeRemoteLockCredential((
        verifier: 'fresh',
        updatedAt: real,
      ), nowMs: now);
      expect(await db.mediaLockCredential(), (
        verifier: 'fresh',
        updatedAt: real,
      ));
    });

    test('清单覆盖判定同一口径：对端毒戳口令不算覆盖本机', () {
      const TagManifest local = TagManifest(
        lockCredential: (verifier: 'mine', updatedAt: real),
      );
      const TagManifest remote = TagManifest(
        lockCredential: (verifier: 'evil', updatedAt: poison),
      );
      expect(tagManifestCovers(remote, local, nowMs: now), isFalse);
      expect(tagManifestCovers(local, remote, nowMs: now), isTrue);
    });
  });

  group('合集手动序（CollectionSyncEngine）', () {
    CollectionManifest one(List<String> order, int at) => CollectionManifest(
      collections: <CollectionManifestEntry>[
        CollectionManifestEntry(
          name: 'C',
          collectionType: 'collection',
          orderUpdatedAt: at,
          members: <CollectionManifestMember>[
            for (int i = 0; i < order.length; i++)
              CollectionManifestMember(
                mediaType: 'video',
                entryKey: order[i],
                sortIndex: i,
              ),
          ],
        ),
      ],
    );
    List<String> orderOf(CollectionManifest m) => <String>[
      for (final CollectionManifestMember x in m.collections.single.members)
        x.entryKey,
    ];

    test('对端毒戳序钉不住本机较新的序', () {
      final CollectionSyncOutcome out = CollectionSyncEngine.merge(
        local: one(<String>['a', 'b'], real),
        remote: one(<String>['b', 'a'], poison),
        lastSyncedAtMs: 0,
        nowMs: now,
      );
      expect(orderOf(out.merged), <String>['a', 'b']);
      expect(out.merged.collections.single.orderUpdatedAt, real);
    });

    test('本机已存的毒戳序被对端正常的序盖掉、毒戳归零', () {
      final CollectionSyncOutcome out = CollectionSyncEngine.merge(
        local: one(<String>['a', 'b'], poison),
        remote: one(<String>['b', 'a'], real),
        lastSyncedAtMs: 0,
        nowMs: now,
      );
      expect(orderOf(out.merged), <String>['b', 'a']);
      expect(out.merged.collections.single.orderUpdatedAt, real);
    });

    test('多份对端折叠：毒戳那份不压正常的较新序', () {
      final CollectionManifest folded = CollectionSyncEngine.combinePeers(
        <CollectionManifest>[
          one(<String>['b', 'a'], poison),
          one(<String>['a', 'b'], real),
        ],
        nowMs: now,
      );
      expect(orderOf(folded), <String>['a', 'b']);
      expect(folded.collections.single.orderUpdatedAt, real);
    });
  });

  group('作品图谱（mergeRemoteMediaLink）', () {
    MediaLinkRow row({required int updatedAt, int? deletedAt}) => MediaLinkRow(
      fromKind: MediaLinkKind.book.dbValue,
      fromKey: 'b1',
      relation: MediaLinkRelation.adaptation.dbValue,
      toKind: MediaLinkKind.book.dbValue,
      toKey: 'b2',
      source: MediaLinkSource.manual,
      isUserConfirmed: true,
      createdAt: older,
      updatedAt: updatedAt,
      deletedAt: deletedAt,
    );

    test('对端毒戳否决压不住本机较新的连接', () async {
      final FushiDatabase db = memoryDb();
      await db.mergeRemoteMediaLink(row(updatedAt: real), nowMs: now);
      expect(
        await db.mergeRemoteMediaLink(
          row(updatedAt: poison, deletedAt: poison),
          nowMs: now,
        ),
        isFalse,
      );
      final MediaLinkRow got = (await db.allMediaLinks()).single;
      expect(got.deletedAt, isNull);
      expect(got.updatedAt, real);
    });

    test('本机已存的毒戳行被对端正常的否决盖掉；落地截戳', () async {
      final FushiDatabase db = memoryDb();
      await db.mergeRemoteMediaLink(row(updatedAt: poison), nowMs: plantNow);
      expect(
        await db.mergeRemoteMediaLink(
          row(updatedAt: real, deletedAt: real),
          nowMs: now,
        ),
        isTrue,
      );
      expect((await db.allMediaLinks()).single.deletedAt, real);

      final FushiDatabase fresh = memoryDb();
      await fresh.mergeRemoteMediaLink(row(updatedAt: poison), nowMs: now);
      expect((await fresh.allMediaLinks()).single.updatedAt, cap);
    });
  });

  group('§6 同类的在线 LWW', () {
    test('书自定义 CSS：对端毒戳不覆盖，本机毒戳自愈', () async {
      final FushiDatabase db = memoryDb();
      await db.mergeRemoteBookCss(
        'u',
        <String, ({String content, bool deleted, int updatedAt})>{
          'a.css': (content: 'mine', deleted: false, updatedAt: real),
          'b.css': (content: 'stale', deleted: false, updatedAt: poison),
        },
        nowMs: plantNow,
      );
      await db.mergeRemoteBookCss(
        'u',
        <String, ({String content, bool deleted, int updatedAt})>{
          'a.css': (content: 'evil', deleted: false, updatedAt: poison),
          'b.css': (content: 'fresh', deleted: false, updatedAt: real),
        },
        nowMs: now,
      );
      final Map<String, BookCustomCssRow> byPath = <String, BookCustomCssRow>{
        for (final BookCustomCssRow r in await db.getBookCssRows('u'))
          r.relativePath: r,
      };
      expect(byPath['a.css']!.content, 'mine');
      expect(byPath['b.css']!.content, 'fresh');
      expect(byPath['b.css']!.updatedAt, real);
    });

    test('网页书签落地：对端毒戳不覆盖，本机毒戳自愈，落地截戳', () async {
      final FushiDatabase db = memoryDb();
      Future<void> put(String uid, String title, int at, int nowMs) =>
          db.upsertWebBrowserBookmarkFromSync(
            uid: uid,
            title: title,
            url: 'https://x/$uid',
            parentUid: null,
            position: 0,
            createdAt: older,
            updatedAt: at,
            nowMs: nowMs,
          );
      await put('a', 'mine', real, now);
      await put('a', 'evil', poison, now);
      await put('b', 'stale', poison, plantNow);
      await put('b', 'fresh', real, now);
      await put('c', 'new', poison, now);
      final Map<String, WebBrowserBookmarkRow> byUid =
          <String, WebBrowserBookmarkRow>{
            for (final WebBrowserBookmarkRow r
                in await db.select(db.webBrowserBookmarks).get())
              r.uid: r,
          };
      expect(byUid['a']!.title, 'mine');
      expect(byUid['b']!.title, 'fresh');
      expect(byUid['c']!.updatedAt, cap);
    });

    test('网页书签并集与仲裁：毒戳修改 / 毒戳墓碑都不胜出，结果截戳', () {
      WebBookmarkRecord bm(String title, int at) => WebBookmarkRecord(
        uid: 'u',
        title: title,
        url: 'https://x',
        parentUid: null,
        position: 0,
        createdAt: older,
        updatedAt: at,
      );
      final List<WebBookmarkRecord> union = mergeWebBookmarks(
        <WebBookmarkRecord>[bm('mine', real)],
        <WebBookmarkRecord>[bm('evil', poison)],
        nowMs: now,
      );
      expect(union.single.title, 'mine');
      final ({
        List<WebBookmarkRecord> bookmarks,
        List<AggregateTombstoneRecord> tombstones,
      })
      arb = arbitrateWebBookmarks(
        union: union,
        tombstones: webTombstoneMap(<AggregateTombstoneRecord>[
          const AggregateTombstoneRecord(itemKey: 'u', deletedAt: poison),
        ], nowMs: now),
        nowMs: now,
      );
      expect(arb.bookmarks.single.title, 'mine');
      expect(arb.tombstones, isEmpty);

      final ({
        List<WebBookmarkRecord> bookmarks,
        List<AggregateTombstoneRecord> tombstones,
      })
      poisoned = arbitrateWebBookmarks(
        union: <WebBookmarkRecord>[bm('only', poison)],
        tombstones: const <String, int>{},
        nowMs: now,
      );
      expect(poisoned.bookmarks.single.updatedAt, cap);
    });

    test('视频播放偏好：对端毒戳不覆盖，已存毒戳被正常值盖掉，落地截戳', () {
      const VideoPlaybackSyncState held = VideoPlaybackSyncState(
        delayMs: 100,
        delayAt: real,
        audioTrackId: 'old',
        audioTrackAt: poison,
      );
      const VideoPlaybackSyncState incoming = VideoPlaybackSyncState(
        delayMs: 999,
        delayAt: poison,
        audioTrackId: 'new',
        audioTrackAt: real,
      );
      final VideoPlaybackSyncState merged = VideoPlaybackSyncState.merge(
        held,
        incoming,
        nowMs: now,
      );
      expect(merged.delayMs, 100);
      expect(merged.audioTrackId, 'new');
      expect(merged.audioTrackAt, real);
      final VideoPlaybackSyncState fresh = VideoPlaybackSyncState.merge(
        const VideoPlaybackSyncState(),
        const VideoPlaybackSyncState(delayMs: 5, delayAt: poison),
        nowMs: now,
      );
      expect(fresh.delayAt, cap);
    });
  });
}
