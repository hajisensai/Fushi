import 'dart:io';

import 'package:drift/drift.dart' show DatabaseConnection, Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/sync_orchestrator.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/collection_manifest.dart';
import 'package:fushi_engine/sync/collection_sync_engine.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/game_identity_index.dart';
import 'package:fushi_engine/sync/kinds/sync_kind.dart';
import 'package:fushi_engine/sync/tag_sync.dart';
import '../support/app_host_test_assembly.dart';

/// 互联标签同步：小说 / 漫画（epub）、字幕书、视频、合集、游戏的标签在两端保持一致
/// （加入 / 移除 / 改名 / 删标签都传播，不复活），游戏按跨端身份对号。
void main() {
  FushiDatabase memDb() {
    final FushiDatabase db = FushiDatabase.forTesting(
      DatabaseConnection(NativeDatabase.memory()),
    );
    addTearDown(db.close);
    return db;
  }

  Future<void> seedBook(
    FushiDatabase db,
    String bookKey, {
    String format = 'epub',
  }) => db.insertEpubBook(
    EpubBooksCompanion.insert(
      bookKey: bookKey,
      title: bookKey,
      epubPath: '/tmp/$bookKey.epub',
      extractDir: rootRegistry.toStored('/tmp/$bookKey'),
      chapterCount: 1,
      chaptersJson: '["ch1"]',
      importedAt: 0,
      format: Value(format),
    ),
  );

  Future<void> seedVideo(FushiDatabase db, String uid) => db.upsertVideoBook(
    VideoBooksCompanion(
      bookUid: Value(uid),
      title: Value(uid),
      videoPath: Value(rootRegistry.toStored('/abs/$uid.mp4')),
    ),
  );

  Future<void> seedSrt(FushiDatabase db, String uid) => db.upsertSrtBook(
    SrtBooksCompanion.insert(
      uid: uid,
      title: uid,
      srtPath: rootRegistry.toStored('/abs/$uid.srt'),
      importedAt: 1,
    ),
  );

  Future<void> seedGame(
    FushiDatabase db,
    String id, {
    String? name,
    String? exe,
    Map<String, String> sources = const {},
  }) async {
    await db.upsertGalgame(
      GalgamesCompanion.insert(
        id: id,
        name: name ?? id,
        exePath: rootRegistry.toStored(exe ?? 'Z:\\vn\\$id\\$id.exe'),
        workdir: rootRegistry.toStored('Z:\\vn\\$id'),
        addedAt: 1700000000000,
      ),
    );
    for (final MapEntry<String, String> s in sources.entries) {
      await db.upsertGalgameSource(
        GalgameSourcesCompanion.insert(
          gameId: id,
          source: s.key,
          externalId: Value(s.value),
          dataJson: '{}',
          fetchedAt: 1,
        ),
      );
    }
  }

  Future<int> tagId(FushiDatabase db, String name) =>
      db.getOrCreateTagByName(name);

  Future<Set<String>> names(Future<List<BookTagRow>> rows) async =>
      (await rows).map((BookTagRow t) => t.name).toSet();

  /// 模拟一轮 client ↔ host 标签同步（与 清单内核 manifest_sync.part.dart 同形）。
  Future<void> syncPair(FushiDatabase client, FushiDatabase host) async {
    final TagManifest remote = await loadLocalTagManifest(host);
    await applyTagManifest(client, remote);
    final TagManifest local = await loadLocalTagManifest(client);
    if (!tagManifestCovers(remote, local)) {
      await applyTagManifest(host, local);
    }
  }

  // 让墙钟严格前进，避免同一毫秒的加入 / 移除戳相等（相等时移除胜）。
  Future<void> tick() => Future<void>.delayed(const Duration(milliseconds: 3));

  group('五类宿主标签双向一致', () {
    test('书（小说）与漫画：client 加的标签到 host，host 移除后回到 client 也消失', () async {
      final FushiDatabase host = memDb();
      final FushiDatabase client = memDb();
      for (final FushiDatabase db in <FushiDatabase>[host, client]) {
        await seedBook(db, 'novel');
        await seedBook(db, 'manga', format: 'manga');
      }
      await client.addTagToBook('novel', await tagId(client, '在读'));
      await client.addTagToBook('manga', await tagId(client, '连载'));
      await syncPair(client, host);
      expect(await names(host.getTagsForBook('novel')), <String>{'在读'});
      expect(await names(host.getTagsForBook('manga')), <String>{'连载'});

      await tick();
      await host.removeTagFromBook('novel', await tagId(host, '在读'));
      await syncPair(client, host);
      expect(
        await names(client.getTagsForBook('novel')),
        isEmpty,
        reason: 'host 的移除墓碑晚于加入戳，传播到 client',
      );
      // 再同步一轮不会被 client 旧状态复活。
      await syncPair(client, host);
      expect(await names(host.getTagsForBook('novel')), isEmpty);
    });

    test('视频与字幕书标签双向传播', () async {
      final FushiDatabase host = memDb();
      final FushiDatabase client = memDb();
      for (final FushiDatabase db in <FushiDatabase>[host, client]) {
        await seedVideo(db, 'ep1');
        await seedSrt(db, 'srt1');
      }
      await host.addTagToVideoBook('ep1', await tagId(host, '番剧'));
      await client.addTagToSrtBook('srt1', await tagId(client, '有声书'));
      await syncPair(client, host);
      expect(await names(client.getTagsForVideoBook('ep1')), <String>{'番剧'});
      expect(await names(host.getTagsForSrtBook('srt1')), <String>{'有声书'});

      await tick();
      await client.removeTagFromSrtBook('srt1', await tagId(client, '有声书'));
      await syncPair(client, host);
      expect(
        await names(host.getTagsForSrtBook('srt1')),
        isEmpty,
        reason: '字幕书移除以前不写墓碑、不跨端；现在走同一 LWW',
      );
    });

    test('合集标签：增删都传播，合集清单的无时钟标签名不复活已移除的标签', () async {
      final FushiDatabase host = memDb();
      final FushiDatabase client = memDb();
      final int hc = await host.createMediaCollection('系列A');
      final int cc = await client.createMediaCollection('系列A');
      // 零成员合集在清单调和里按「移空自删」处理，给两端各挂同一个成员。
      await host.addToCollection(hc, MediaKind.video, 'ep1');
      await client.addToCollection(cc, MediaKind.video, 'ep1');
      await client.addTagToCollection(cc, await tagId(client, '追番'));
      await syncPair(client, host);
      expect(await names(host.getTagsForCollection(hc)), <String>{'追番'});

      await tick();
      await host.removeTagFromCollection(hc, await tagId(host, '追番'));
      // 合集清单（旧通道，只带名字）仍把 client 的旧标签名并过来：弱并入不复活。
      final CollectionManifest clientCollections =
          await loadLocalCollectionManifest(client);
      await applyCollectionLocalChanges(
        host,
        CollectionLocalChanges(
          clientCollections.collections
              .where((CollectionManifestEntry e) => e.name == '系列A')
              .toList(),
        ),
      );
      expect(
        await names(host.getTagsForCollection(hc)),
        isEmpty,
        reason: '有墓碑的名字不被合集清单的 addedAt=1 复活',
      );

      await syncPair(client, host);
      expect(await names(client.getTagsForCollection(cc)), isEmpty);
    });

    test('改名：对端旧名移除、新名出现，不被对端旧名推回', () async {
      final FushiDatabase host = memDb();
      final FushiDatabase client = memDb();
      for (final FushiDatabase db in <FushiDatabase>[host, client]) {
        await seedBook(db, 'b');
        await seedVideo(db, 'v');
      }
      final int ct = await tagId(client, '旧名');
      await client.addTagToBook('b', ct);
      await client.addTagToVideoBook('v', ct);
      await syncPair(client, host);
      expect(await names(host.getTagsForBook('b')), <String>{'旧名'});

      await tick();
      await host.updateTag(await tagId(host, '旧名'), name: '新名');
      await syncPair(client, host);
      expect(await names(client.getTagsForBook('b')), <String>{'新名'});
      expect(await names(client.getTagsForVideoBook('v')), <String>{'新名'});
      await syncPair(client, host);
      expect(await names(host.getTagsForBook('b')), <String>{
        '新名',
      }, reason: 'client 残留的旧名映射不得把旧名推回 host');
    });

    test('删标签：从所有宿主移除，对端不复活', () async {
      final FushiDatabase host = memDb();
      final FushiDatabase client = memDb();
      for (final FushiDatabase db in <FushiDatabase>[host, client]) {
        await seedBook(db, 'b');
      }
      await host.addTagToBook('b', await tagId(host, '临时'));
      await syncPair(client, host);
      expect(await names(client.getTagsForBook('b')), <String>{'临时'});

      await tick();
      await client.deleteTag(await tagId(client, '临时'));
      await syncPair(client, host);
      expect(await names(host.getTagsForBook('b')), isEmpty);
    });

    test('收敛后再同步：零改动、无需回写', () async {
      final FushiDatabase host = memDb();
      final FushiDatabase client = memDb();
      for (final FushiDatabase db in <FushiDatabase>[host, client]) {
        await seedBook(db, 'b');
        await seedVideo(db, 'v');
      }
      await client.addTagToBook('b', await tagId(client, 'x'));
      await host.addTagToVideoBook('v', await tagId(host, 'y'));
      await syncPair(client, host);

      final TagManifest remote = await loadLocalTagManifest(host);
      expect(
        await applyTagManifest(client, remote),
        0,
        reason: '已一致时不写库（否则表观察者会每个防抖窗自激一轮）',
      );
      expect(
        tagManifestCovers(remote, await loadLocalTagManifest(client)),
        isTrue,
      );
    });

    test('本机没有的宿主不落孤儿映射，到了之后下一轮补上', () async {
      final FushiDatabase host = memDb();
      final FushiDatabase client = memDb();
      await seedBook(host, 'only-host');
      await host.addTagToBook('only-host', await tagId(host, 't'));
      await syncPair(client, host);
      expect(await client.getAllTagAssignments(), isEmpty);

      await seedBook(client, 'only-host');
      await syncPair(client, host);
      expect(await names(client.getTagsForBook('only-host')), <String>{'t'});
    });
  });

  group('作品私密标记', () {
    test('TagManifestEntry JSON：privacy 两戳 / 仅 set / 缺省都往返；无 privacy 不出键', () {
      TagManifestEntry roundtrip(TagManifestEntry e) =>
          TagManifestEntry.fromJson(e.toJson());

      final TagManifestEntry both = roundtrip(
        const TagManifestEntry(
          kind: 'epub',
          key: 'k',
          privacy: (privateAt: 10, clearedAt: 20),
        ),
      );
      expect(both.privacy, (privateAt: 10, clearedAt: 20));

      const TagManifestEntry setOnly = TagManifestEntry(
        kind: 'epub',
        key: 'k',
        privacy: (privateAt: 10, clearedAt: null),
      );
      expect(roundtrip(setOnly).privacy, (privateAt: 10, clearedAt: null));
      expect(setOnly.toJson()['privacy'], <String, int>{'set': 10});

      const TagManifestEntry none = TagManifestEntry(kind: 'epub', key: 'k');
      expect(none.toJson().containsKey('privacy'), isFalse);
      expect(roundtrip(none).privacy, isNull);
    });

    test('只有私密标记（无标签）的书也进清单；到对端后私密，之后清除也传回', () async {
      final FushiDatabase a = memDb();
      final FushiDatabase b = memDb();
      await seedBook(a, 'novel');
      await seedBook(b, 'novel');
      await a.setMediaPrivate(TagHostKind.epub, 'novel', true, at: 1000);

      final TagManifest manifestA = await loadLocalTagManifest(a);
      final TagManifestEntry entry = manifestA.entries.singleWhere(
        (TagManifestEntry e) => e.kind == TagHostKind.epub.dbValue,
      );
      expect(entry.addedAt, isEmpty);
      expect(entry.tombstones, isEmpty);
      expect(entry.privacy, (privateAt: 1000, clearedAt: null));

      await syncPair(b, a);
      expect(await b.isMediaPrivate(TagHostKind.epub, 'novel'), isTrue);

      await b.setMediaPrivate(TagHostKind.epub, 'novel', false, at: 2000);
      await syncPair(a, b);
      expect(await a.isMediaPrivate(TagHostKind.epub, 'novel'), isFalse);
      expect(await b.isMediaPrivate(TagHostKind.epub, 'novel'), isFalse);
    });

    test('戳相等：清除胜，两端都不私密', () async {
      final FushiDatabase a = memDb();
      final FushiDatabase b = memDb();
      await seedBook(a, 'novel');
      await seedBook(b, 'novel');
      await a.setMediaPrivate(TagHostKind.epub, 'novel', true, at: 1500);
      await b.setMediaPrivate(TagHostKind.epub, 'novel', false, at: 1500);

      await syncPair(a, b);
      await syncPair(b, a);
      expect(await a.isMediaPrivate(TagHostKind.epub, 'novel'), isFalse);
      expect(await b.isMediaPrivate(TagHostKind.epub, 'novel'), isFalse);
    });

    test('tagManifestCovers：本机私密戳比远端新 → false，合并后 → true', () async {
      final FushiDatabase local = memDb();
      final FushiDatabase remote = memDb();
      await seedBook(local, 'novel');
      await seedBook(remote, 'novel');
      await remote.setMediaPrivate(TagHostKind.epub, 'novel', true, at: 1000);
      await local.setMediaPrivate(TagHostKind.epub, 'novel', true, at: 1000);
      await local.setMediaPrivate(TagHostKind.epub, 'novel', false, at: 3000);

      final TagManifest localManifest = await loadLocalTagManifest(local);
      expect(
        tagManifestCovers(await loadLocalTagManifest(remote), localManifest),
        isFalse,
      );

      await applyTagManifest(remote, localManifest);
      expect(
        tagManifestCovers(await loadLocalTagManifest(remote), localManifest),
        isTrue,
      );
    });
  });

  group('作品 NSFW 标记（拍板台 w04vrhUAaX）', () {
    test('TagManifestEntry JSON：nsfw 往返；缺省不出键；与 privacy 互不串', () {
      const TagManifestEntry both = TagManifestEntry(
        kind: 'video',
        key: 'v',
        nsfw: (nsfwAt: 10, clearedAt: 20),
      );
      final TagManifestEntry back = TagManifestEntry.fromJson(both.toJson());
      expect(back.nsfw, (nsfwAt: 10, clearedAt: 20));
      expect(back.privacy, isNull);
      expect(both.toJson()['nsfw'], <String, int>{'set': 10, 'cleared': 20});

      const TagManifestEntry none = TagManifestEntry(kind: 'video', key: 'v');
      expect(none.toJson().containsKey('nsfw'), isFalse);
      expect(TagManifestEntry.fromJson(none.toJson()).nsfw, isNull);
    });

    test('只有 NSFW 标记的视频 / 字幕书也进清单；到对端后生效，取消也传回', () async {
      final FushiDatabase a = memDb();
      final FushiDatabase b = memDb();
      await seedVideo(a, 'ep1');
      await seedVideo(b, 'ep1');
      await seedSrt(a, 'srt1');
      await seedSrt(b, 'srt1');
      await a.setMediaNsfw(TagHostKind.video, 'ep1', true, at: 1000);
      await a.setMediaNsfw(TagHostKind.srt, 'srt1', true, at: 1000);

      await syncPair(b, a);
      expect(await b.isMediaNsfw(TagHostKind.video, 'ep1'), isTrue);
      expect(await b.isMediaNsfw(TagHostKind.srt, 'srt1'), isTrue);
      expect(
        await b.isMediaPrivate(TagHostKind.video, 'ep1'),
        isFalse,
        reason: 'NSFW 不蕴含私密',
      );

      await b.setMediaNsfw(TagHostKind.video, 'ep1', false, at: 2000);
      await syncPair(a, b);
      expect(await a.isMediaNsfw(TagHostKind.video, 'ep1'), isFalse);
      expect(await a.isMediaNsfw(TagHostKind.srt, 'srt1'), isTrue);
    });

    test(
      '音乐专辑的 NSFW 标记（拍板台 NCzkl6oLnf-adult-cover）进清单、两端同 uid 时生效，取消也传回；对端没有的专辑跳过',
      () async {
        Future<void> seedAlbum(FushiDatabase db, String uid) =>
            db.writeMusicScanBatch(
              MusicScanBatchWrite(
                tracks: <MusicTracksCompanion>[
                  MusicTracksCompanion.insert(
                    trackUid: '$uid-t',
                    path: rootRegistry.toStored('/m/$uid/01.mp3'),
                    title: '01',
                    albumUid: Value<String?>(uid),
                    fileMtimeAt: 1,
                    fileSize: 1,
                    addedAt: 1,
                  ),
                ],
                albums: <MusicAlbumsCompanion>[
                  MusicAlbumsCompanion.insert(
                    albumUid: uid,
                    title: uid,
                    addedAt: 1,
                    updatedAt: 1,
                  ),
                ],
                artists: const <MusicArtistsCompanion>[],
                credits: const <MusicTrackCreditsCompanion>[],
              ),
            );
        final FushiDatabase a = memDb();
        final FushiDatabase b = memDb();
        await seedAlbum(a, 'alb');
        await seedAlbum(b, 'alb');
        await seedAlbum(a, 'only-a');
        await a.setMediaNsfw(TagHostKind.musicAlbum, 'alb', true, at: 1000);
        await a.setMediaNsfw(TagHostKind.musicAlbum, 'only-a', true, at: 1000);

        final TagManifest manifest = await loadLocalTagManifest(a);
        expect(
          manifest.entries
              .where((TagManifestEntry e) => e.kind == 'music_album')
              .map((TagManifestEntry e) => e.key)
              .toSet(),
          <String>{'alb', 'only-a'},
        );

        await syncPair(b, a);
        expect(await b.isMediaNsfw(TagHostKind.musicAlbum, 'alb'), isTrue);
        expect(
          await b.allNsfwClocksForKind(TagHostKind.musicAlbum),
          isNot(contains('only-a')),
          reason: '本机没有的专辑不落孤儿标记',
        );

        await b.setMediaNsfw(TagHostKind.musicAlbum, 'alb', false, at: 2000);
        await syncPair(a, b);
        expect(await a.isMediaNsfw(TagHostKind.musicAlbum, 'alb'), isFalse);
      },
    );

    test('tagManifestCovers：本机 NSFW 戳比远端新 → false，合并后 → true', () async {
      final FushiDatabase local = memDb();
      final FushiDatabase remote = memDb();
      await seedBook(local, 'novel');
      await seedBook(remote, 'novel');
      await local.setMediaNsfw(TagHostKind.epub, 'novel', true, at: 3000);

      final TagManifest localManifest = await loadLocalTagManifest(local);
      expect(
        tagManifestCovers(await loadLocalTagManifest(remote), localManifest),
        isFalse,
      );
      await applyTagManifest(remote, localManifest);
      expect(
        tagManifestCovers(await loadLocalTagManifest(remote), localManifest),
        isTrue,
      );
      expect(await remote.isMediaNsfw(TagHostKind.epub, 'novel'), isTrue);
    });
  });

  group('游戏跨设备身份', () {
    test('两台电脑各自入库的同一款游戏（id 不同）按 VNDB id 对号，标签双向一致', () async {
      final FushiDatabase host = memDb();
      final FushiDatabase client = memDb();
      await seedGame(
        host,
        '1700000000000001',
        name: 'WA2',
        sources: <String, String>{'vndb': 'v7771'},
      );
      await seedGame(
        client,
        '1800000000000009',
        name: 'white album 2',
        exe: 'D:\\games\\wa2\\wa2.exe',
        sources: <String, String>{'vndb': 'v7771', 'bgm': '12345'},
      );
      await host.addTagToGame('1700000000000001', await tagId(host, '神作'));
      await syncPair(client, host);
      expect(await names(client.getTagsForGame('1800000000000009')), <String>{
        '神作',
      });

      await tick();
      await client.removeTagFromGame(
        '1800000000000009',
        await tagId(client, '神作'),
      );
      await syncPair(client, host);
      expect(await names(host.getTagsForGame('1700000000000001')), isEmpty);
    });

    test('未刮削的游戏退到标题对号；本机同名两款则拒绝对号（不猜）', () async {
      final FushiDatabase host = memDb();
      final FushiDatabase client = memDb();
      await seedGame(host, 'h1', name: 'Sanoba Witch');
      await host.addTagToGame('h1', await tagId(host, '柚子社'));

      await seedGame(client, 'c1', name: 'sanoba  witch');
      await syncPair(client, host);
      expect(await names(client.getTagsForGame('c1')), <String>{
        '柚子社',
      }, reason: '标题归一化（大小写 / 连续空白）后唯一命中');

      final FushiDatabase ambiguous = memDb();
      await seedGame(ambiguous, 'a1', name: 'Sanoba Witch');
      await seedGame(ambiguous, 'a2', name: 'Sanoba Witch', exe: 'E:\\x.exe');
      await syncPair(ambiguous, host);
      expect(
        await ambiguous.getAllTagAssignments(),
        isEmpty,
        reason: '一个键在本机映射到两款游戏就是歧义，宁可不对号',
      );
    });

    test('合集里的游戏成员维持裸 galgames.id 上 wire（成员无别名，换键会并存 / 复活）', () async {
      final FushiDatabase host = memDb();
      await seedGame(host, 'h1', sources: <String, String>{'vndb': 'v11'});
      final int hc = await host.createMediaCollection('夏季');
      await host.addToCollection(hc, MediaKind.game, 'h1');

      final CollectionManifest remote = await loadLocalCollectionManifest(host);
      expect(
        remote.collections.single.members.single.entryKey,
        'h1',
        reason: '游戏成员与升级前 wire 同形：裸 id，不换成 vndb:/exe:/title: 身份',
      );
    });

    test('升级场景：host 存着旧裸 id 成员，同步后不重复；移出后再同步不复活', () async {
      final FushiDatabase host = memDb();
      final FushiDatabase client = memDb();
      // client 的游戏已刮削（有唯一跨端身份 vndb:v11）；host 上是升级前由 client
      // 推过去的裸 id 成员（host 没有这款游戏，透传保存）。
      await seedGame(client, 'c1', sources: <String, String>{'vndb': 'v11'});
      final int cc = await client.createMediaCollection('夏季');
      await client.addToCollection(cc, MediaKind.game, 'c1');
      final int hc = await host.createMediaCollection('夏季');
      await host.addToCollection(hc, MediaKind.game, 'c1');

      Future<void> round() async {
        final CollectionSyncOutcome outcome = CollectionSyncEngine.merge(
          local: await loadLocalCollectionManifest(client),
          remote: await loadLocalCollectionManifest(host),
          lastSyncedAtMs: 0,
        );
        await applyCollectionLocalChanges(client, outcome.changes);
        // host 侧收下合并结果（与 client POST 回写同形）。
        final CollectionSyncOutcome back = CollectionSyncEngine.merge(
          local: await loadLocalCollectionManifest(host),
          remote: outcome.merged,
          lastSyncedAtMs: 0,
        );
        await applyCollectionLocalChanges(host, back.changes);
      }

      Future<List<String>> members(FushiDatabase db, int id) async =>
          (await db.getCollectionItems(
            id,
          )).map((MediaCollectionItemRow m) => m.entryKey).toList();

      await round();
      expect(await members(client, cc), <String>['c1'], reason: '不出现第二个键');
      expect(await members(host, hc), <String>['c1']);

      await tick();
      await client.removeFromCollection(cc, MediaKind.game, 'c1');
      await round();
      await round();
      expect(await members(client, cc), isEmpty, reason: '移出不被 host 旧键并回来');
      expect(await members(host, hc), isEmpty);
    });

    test('无任何唯一身份时退回裸 id，本机裸 id 仍能解析回自己', () async {
      final FushiDatabase db = memDb();
      await seedGame(db, 'g1', name: 'dup', exe: 'X:\\a.exe');
      await seedGame(db, 'g2', name: 'dup', exe: 'X:\\a.exe');
      final GameIdentityIndex index = await GameIdentityIndex.load(db);
      expect(index.wireIdentity('g1').key, 'g1');
      expect(index.resolve(<String>['g1']).matchedId, 'g1');
    });
  });

  group('游戏对号的负向约束', () {
    test('外部 id 冲突时拒绝对号，不退到标题 / exe', () async {
      final FushiDatabase host = memDb();
      final FushiDatabase client = memDb();
      await seedGame(
        host,
        'h1',
        name: 'Clannad',
        sources: <String, String>{'vndb': 'v4'},
      );
      await host.addTagToGame('h1', await tagId(host, '原版'));
      // 同名、同 exe 路径，但 vndb 条目不同（另一款作品 / 复刻）。
      await seedGame(
        client,
        'c1',
        name: 'Clannad',
        exe: r'Z:\vn\h1\h1.exe',
        sources: <String, String>{'vndb': 'v999'},
      );
      await syncPair(client, host);
      expect(
        await client.getAllTagAssignments(),
        isEmpty,
        reason: '外部 id 是硬身份，冲突即不是同一款',
      );
      expect(
        (await GameIdentityIndex.load(
          client,
        )).resolve(<String>['vndb:v4', 'exe:z:/vn/h1/h1.exe', 'title:clannad']),
        isA<GameIdentityConflicting>().having(
          (GameIdentityConflicting r) => r.localId,
          'localId',
          'c1',
        ),
      );
    });

    // 拍板 design-b7-backup-game-identity：同 id 即同一款是第一级，在线同步同样适用——
    // 备份恢复出来的库保留原 id，之后一边重新刮削成另一个条目，仍是同一行。
    test('裸 id 命中但刮削 id 冲突：在线同步仍对上同一行', () async {
      final FushiDatabase host = memDb();
      final FushiDatabase client = memDb();
      await seedGame(
        host,
        '1700000000000001',
        name: 'Clannad',
        sources: <String, String>{'vndb': 'v4'},
      );
      await host.addTagToGame('1700000000000001', await tagId(host, '原版'));
      await seedGame(
        client,
        '1700000000000001',
        name: 'Clannad FV',
        sources: <String, String>{'vndb': 'v999'},
      );
      await syncPair(client, host);
      expect(await names(client.getTagsForGame('1700000000000001')), <String>{
        '原版',
      }, reason: 'id 是添加时刻铸出的行身份，比刮削 id 硬');
      expect(
        (await GameIdentityIndex.load(
          client,
        )).resolve(<String>['vndb:v4', '1700000000000001']),
        isA<GameIdentityMatched>().having(
          (GameIdentityMatched r) => r.id,
          'id',
          '1700000000000001',
        ),
      );
    });

    test('一边有外部 id、一边没有时仍可按标题对号（不算冲突）', () async {
      final FushiDatabase host = memDb();
      final FushiDatabase client = memDb();
      await seedGame(
        host,
        'h1',
        name: 'Clannad',
        sources: <String, String>{'vndb': 'v4'},
      );
      await host.addTagToGame('h1', await tagId(host, '原版'));
      await seedGame(client, 'c1', name: 'CLANNAD');
      await syncPair(client, host);
      expect(await names(client.getTagsForGame('c1')), <String>{'原版'});
    });

    test('未改名的默认名（= exe 文件名）不产 title 键、不参与对号', () async {
      final FushiDatabase host = memDb();
      final FushiDatabase client = memDb();
      await seedGame(host, 'h1', name: 'game', exe: r'C:\A\game.exe');
      await host.addTagToGame('h1', await tagId(host, 'A'));
      await seedGame(client, 'c1', name: 'game', exe: r'D:\B\game.exe');
      await syncPair(client, host);
      expect(
        await client.getAllTagAssignments(),
        isEmpty,
        reason: '两款不同游戏的启动器都叫 game.exe，不能按标题串号',
      );

      final GalgameRow row = (await host.getGalgame('h1'))!;
      expect(
        GameIdentityIndex.candidateKeys(row, const <GalgameSourceRow>[]),
        isNot(contains('title:game')),
      );
    });
  });

  group('互联端点全链路', () {
    test('client 加标签 → 经 /api/library/tags 到 host；host 改动回到 client', () async {
      final FushiDatabase hostDb = memDb();
      final FushiDatabase clientDb = memDb();
      for (final FushiDatabase db in <FushiDatabase>[hostDb, clientDb]) {
        await seedBook(db, 'b');
        await seedVideo(db, 'v');
      }
      const String token = 'tags-token';
      final FushiSyncServer server = partialSyncServer(
        syncDataDir: Directory.systemTemp.createTempSync('hbk_tags_srv').path,
        port: 0,
        token: token,
        allowLan: false,
        libraryService: partialLibraryHost(
          database: () => hostDb,
          dictionaryResourceRoot: Directory.systemTemp,
          refreshDictionaryCache: () async {},
          runExclusive: (Future<void> Function() body) => body(),
        ),
      );
      await server.start();
      addTearDown(server.stop);

      final SyncRepository repo = SyncRepository(clientDb);
      await repo.setFushiClientUrls(<FushiClientUrl>[
        FushiClientUrl(url: 'http://127.0.0.1:${server.port}', enabled: true),
      ]);
      await repo.applyManualFushiClientToken(token);
      final InterconnectSyncBackend backend = InterconnectSyncBackend.withProbe(
        (String url, String tok) async => true,
      );
      await backend.restoreAuth(repo);
      await backend.authenticate(repo: repo);
      final SyncOrchestrator orchestrator = SyncOrchestrator(
        db: clientDb,
        backend: backend,
        dictionaryResourceRoot: Directory.systemTemp,
        audioDatabaseRoot: Directory.systemTemp,
        tempDir: Directory.systemTemp,
        enabled: const <SyncToggle>{SyncToggle.favorites},
      );

      await clientDb.addTagToBook('b', await tagId(clientDb, '收藏'));
      await hostDb.addTagToVideoBook('v', await tagId(hostDb, '重温'));
      final SyncRunReport report = SyncRunReport();
      await orchestrator.runKinds(report, const <SyncKindId>{SyncKindId.tags});
      expect(report.errors, isEmpty);
      expect(report.tagsUpdated, 1);
      expect(await names(hostDb.getTagsForBook('b')), <String>{'收藏'});
      expect(await names(clientDb.getTagsForVideoBook('v')), <String>{'重温'});
    });
  });

  group('作品上锁标记（拍板台 qiqSbvdxrk）', () {
    test('TagManifestEntry JSON：locked 往返；缺省不出键', () {
      const TagManifestEntry e = TagManifestEntry(
        kind: 'game',
        key: 'g',
        locked: (lockedAt: 10, clearedAt: 20),
      );
      final TagManifestEntry back = TagManifestEntry.fromJson(e.toJson());
      expect(back.locked, (lockedAt: 10, clearedAt: 20));
      expect(back.nsfw, isNull);
      expect(e.toJson()['locked'], <String, int>{'set': 10, 'cleared': 20});
      const TagManifestEntry none = TagManifestEntry(kind: 'game', key: 'g');
      expect(none.toJson().containsKey('locked'), isFalse);
      expect(TagManifestEntry.fromJson(none.toJson()).locked, isNull);
    });

    test('只上锁的视频也进清单；到对端后生效，解锁也传回', () async {
      final FushiDatabase a = memDb();
      final FushiDatabase b = memDb();
      await seedVideo(a, 'ep1');
      await seedVideo(b, 'ep1');
      await a.setMediaLocked(TagHostKind.video, 'ep1', true, at: 1000);

      await syncPair(b, a);
      expect(await b.isMediaLocked(TagHostKind.video, 'ep1'), isTrue);

      await b.setMediaLocked(TagHostKind.video, 'ep1', false, at: 2000);
      await syncPair(a, b);
      expect(await a.isMediaLocked(TagHostKind.video, 'ep1'), isFalse);
      expect(
        tagManifestCovers(
          await loadLocalTagManifest(b),
          await loadLocalTagManifest(a),
        ),
        isTrue,
      );
    });

    test('口令摘要跟着上锁标记同步：没口令的设备收到摘要；LWW 新者胜；删除也传过去', () async {
      final FushiDatabase a = memDb();
      final FushiDatabase b = memDb();
      await seedVideo(a, 'ep1');
      await seedVideo(b, 'ep1');
      await a.setMediaLocked(TagHostKind.video, 'ep1', true, at: 1000);
      await a.setMediaLockCredential('digest-a', at: 1000);

      await syncPair(b, a);
      expect(await b.isMediaLocked(TagHostKind.video, 'ep1'), isTrue);
      expect(
        (await b.mediaLockCredential())?.verifier,
        'digest-a',
        reason: '锁到了、口令也到了——不能在 b 上新设口令打开',
      );

      // b 改口令（更新的戳）→ 回到 a。
      await b.setMediaLockCredential('digest-b', at: 2000);
      await syncPair(a, b);
      expect((await a.mediaLockCredential())?.verifier, 'digest-b');

      // a 上旧戳的改动不覆盖新者：setMediaLockCredential 给出的时间不晚于现有戳时
      // 顺延到现有戳 + 1，保证本机改动总是最新。
      await a.setMediaLockCredential(null, at: 10);
      expect((await a.mediaLockCredential())?.updatedAt, 2001);
      await syncPair(b, a);
      expect(await b.mediaLockCredential(), isNotNull);
      expect(
        (await b.mediaLockCredential())?.verifier,
        isNull,
        reason: '删除传过去',
      );
      expect(
        tagManifestCovers(
          await loadLocalTagManifest(b),
          await loadLocalTagManifest(a),
        ),
        isTrue,
      );
    });

    test('TagManifest lockCredential：JSON 往返；本机记录更新时 covers=false', () async {
      final FushiDatabase a = memDb();
      await a.setMediaLockCredential('v1', at: 5);
      final TagManifest local = await loadLocalTagManifest(a);
      final TagManifest back = TagManifest.fromJson(local.toJson());
      expect(back.lockCredential, (verifier: 'v1', updatedAt: 5));
      expect(tagManifestCovers(back, local), isTrue);
      await a.setMediaLockCredential('v2', at: 9);
      expect(tagManifestCovers(back, await loadLocalTagManifest(a)), isFalse);
      // 坏形状的 lockCredential 被丢弃而不是抛。
      final Map<String, dynamic> bad = local.toJson()
        ..['lockCredential'] = <String, Object>{'at': 'x'};
      expect(TagManifest.fromJson(bad).lockCredential, isNull);
      // 戳相等：摘要文本大的胜（null 视为空串），两端结果一致。
      expect(
        mergeLockCredentials(
          (verifier: 'b', updatedAt: 3),
          (verifier: 'a', updatedAt: 3),
          nowMs: 1000,
        ),
        (verifier: 'b', updatedAt: 3),
      );
      expect(
        mergeLockCredentials(
          (verifier: null, updatedAt: 3),
          (verifier: 'a', updatedAt: 3),
          nowMs: 1000,
        ),
        (verifier: 'a', updatedAt: 3),
      );
    });
  });
}
