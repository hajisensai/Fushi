// tests-for-changes: docs/bugs/**

import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/backup_merge/backup_merge_engine.dart';
import 'package:fushi/src/sync/backup_merge_target.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/collection_manifest.dart';
import 'package:fushi_engine/sync/collection_sync_engine.dart';
import 'package:fushi_engine/sync/kinds/manifest_kind.dart';
import 'package:fushi_engine/sync/kinds/sync_kind.dart';
import 'package:fushi_engine/sync/media_link_sync.dart';
import 'package:fushi_engine/sync/sync_manifest_codec.dart'
    show CanonicalJsonManifest;
import 'package:fushi_engine/sync/tag_sync.dart';
import 'package:path/path.dart' as p;

import 'helpers/backup_merge_source.dart';
import 'temp_dir_cleanup.dart';

/// 架构重构 B7：合集 / 标签 / 作品图谱的备份合并走同步内核。
///
/// 期望投影是删掉旧手写 SQL 之前两条路径逐项对拍一致的结果（见提交 883adb984a 的
/// 对拍测试），删旧 SQL 后固定成期望值。
void main() {
  Future<String> buildSrc() async {
    final Directory dir = await Directory.systemTemp.createTemp('par_src_');
    addTearDown(() => cleanupTempDir(dir));
    final FushiDatabase s = FushiDatabase(dir.path);
    await s.insertEpubBook(_book('shared', 'src-uid'));
    await s.insertEpubBook(_book('only-src', 'src-only-uid'));
    await s.upsertVideoBook(_video('v-src'));
    await s.upsertVideoBook(_video('v-removed'));
    await s.upsertGalgame(_game('G1', r'D:\g1\g1.exe'));
    await s.upsertGalgameSource(_gameSource('G1', '100'));
    await s.upsertGalgame(_game('G2', r'D:\g2\g2.exe'));

    final int shared = await s.createMediaCollection('Shared');
    await s.addToCollection(shared, MediaKind.epub, 'src-uid');
    await s.addToCollection(shared, MediaKind.video, 'v-removed');
    await s.addToCollection(shared, MediaKind.video, 'v-src');
    await s.addToCollection(shared, MediaKind.game, 'G1');
    final int fresh = await s.createMediaCollection('New');
    await s.addToCollection(fresh, MediaKind.epub, 'src-only-uid');
    await s.addToCollection(fresh, MediaKind.game, 'G2');
    await s.updateMediaCollectionCover(fresh, 'epub|src-only-uid');
    final int gone = await s.createMediaCollection('Gone');
    await s.addToCollection(gone, MediaKind.video, 'v-src');
    final int empty = await s.createMediaCollection('Empty');

    final int ja = await s.createTag('日語', 1);
    await s.addTagToBook('shared', ja);
    final int n2 = await s.createTag('N2', 2);
    await s.addTagToGame('G1', n2);
    final int n3 = await s.createTag('N3', 3);
    await s.addTagToVideoBook('v-src', n3);
    final int n4 = await s.createTag('N4', 4);
    await s.addTagToCollection(fresh, n4);
    final int n1 = await s.createTag('N1', 5);
    await s.addTagToCollection(empty, n1);

    await s.upsertManualMediaLink(
      relation: MediaLinkRelation.adaptation,
      from: (kind: MediaLinkKind.book, key: 'shared'),
      to: (kind: MediaLinkKind.videoCollection, key: '$shared'),
      at: 100,
    );
    await s.upsertManualMediaLink(
      relation: MediaLinkRelation.sameWork,
      from: (kind: MediaLinkKind.game, key: 'G1'),
      to: (kind: MediaLinkKind.videoCollection, key: '$fresh'),
      at: 100,
    );
    await s.close();
    return p.join(dir.path, 'fushi.db');
  }

  Future<FushiDatabase> buildTarget() async {
    final Directory dir = await Directory.systemTemp.createTemp('par_tgt_');
    final FushiDatabase t = FushiDatabase(dir.path);
    addTearDown(() async {
      await t.close();
      await cleanupTempDir(dir);
    });
    await t.insertEpubBook(_book('shared', 'tgt-uid'));
    await t.upsertVideoBook(_video('v-local'));
    await t.upsertGalgame(_game('T1', r'E:\t1\t1.exe'));
    await t.upsertGalgameSource(_gameSource('T1', '100'));
    final int shared = await t.createMediaCollection('Shared');
    await t.addToCollection(shared, MediaKind.epub, 'tgt-uid');
    await t.addToCollection(shared, MediaKind.video, 'v-local');
    await t.addToCollection(shared, MediaKind.video, 'v-removed');
    await t.removeFromCollection(shared, MediaKind.video, 'v-removed');
    final int gone = await t.createMediaCollection('Gone');
    await t.deleteMediaCollection(gone);
    final int ja = await t.createTag('日語', 1);
    await t.addTagToBook('shared', ja);
    return t;
  }

  Future<void> mergeInto(
    FushiDatabase t,
    String src, {
    bool fillMissingOnly = false,
  }) async {
    await t.customStatement(
      "ATTACH DATABASE '${src.replaceAll(r'\', '/')}' AS mergesrc",
    );
    await BackupMergeEngine(
      BackupMergeTarget(t),
      source: await mergeSourceOf(t),
      fillMissingOnly: fillMissingOnly,
    ).merge();
    await t.customStatement('DETACH DATABASE mergesrc');
  }

  test('合集 / 标签 / 作品图谱经同步内核落地（与删除前的旧 SQL 对拍一致）', () async {
    final String src = await buildSrc();
    final FushiDatabase t = await buildTarget();
    await mergeInto(t, src);
    final Map<String, Object?> got = await _project(t);
    expect(got['collections'], <Object?>[
      _collection('Empty', cover: null, members: <String>[]),
      _collection(
        'New',
        cover: 'epub|src-only-uid',
        members: <String>['epub|src-only-uid|pinned', 'game|G2|pinned'],
      ),
      _collection(
        'Shared',
        cover: null,
        members: <String>[
          'epub|tgt-uid|pinned',
          'video|v-local|pinned',
          'video|v-src|pinned',
          'game|T1|pinned',
        ],
      ),
    ]);
    expect(got['collectionTombstones'], <Object?>[
      <String, Object?>{
        'collection_name': 'Gone',
        'collection_type': 'collection',
        'media_type': '',
        'entry_key': '',
      },
      <String, Object?>{
        'collection_name': 'Shared',
        'collection_type': 'collection',
        'media_type': 'video',
        'entry_key': 'v-removed',
      },
    ]);
    expect(got['tags'], <String>[
      'collection|collection:Empty|N1',
      'collection|collection:New|N4',
      'epub|shared|日語',
      'game|T1|N2',
      'video|v-src|N3',
    ]);
    expect(got['mediaLinks'], <String>[
      'book|shared adaptation video_collection|collection:Shared manual',
      'game|T1 same_work video_collection|collection:New manual',
    ]);
  });

  /// 备份里给 `shared` 这本书带上标签移除、私密 / NSFW / 上锁与解锁口令，都戳在 [at]。
  Future<String> buildSrcWithClocks(int at) async {
    final String src = await buildSrc();
    final FushiDatabase s = FushiDatabase(p.dirname(src));
    await s.mergeRemoteTagClocks(
      TagHostKind.epub,
      'shared',
      remoteAddedAt: const <String, int>{},
      remoteTombstones: <String, int>{'日語': at},
    );
    await s.setMediaPrivate(TagHostKind.epub, 'shared', true, at: at);
    await s.setMediaNsfw(TagHostKind.epub, 'shared', true, at: at);
    await s.setMediaLocked(TagHostKind.epub, 'shared', true, at: at);
    await s.setMediaLockCredential('backup-pass', at: at);
    await s.close();
    return src;
  }

  test('标签与在线同步同一语义：备份里较新的移除、私密 / NSFW / 上锁与口令按时钟并进本机', () async {
    final FushiDatabase t = await buildTarget();
    await t.setMediaLockCredential('mine');
    final String? mine = (await t.mediaLockCredential())!.verifier;
    expect(mine, isNotNull);
    // 本机的加入 / 口令都在这之前；备份那批戳严格更新，且在未来余量之内（不是毒戳）。
    await Future<void>.delayed(const Duration(milliseconds: 5));
    final String src = await buildSrcWithClocks(
      DateTime.now().millisecondsSinceEpoch + 60000,
    );
    await mergeInto(t, src);
    expect((await _project(t))['tags'], isNot(contains('epub|shared|日語')));
    expect(await t.isMediaPrivate(TagHostKind.epub, 'shared'), isTrue);
    expect(await t.isMediaNsfw(TagHostKind.epub, 'shared'), isTrue);
    expect(await t.isMediaLocked(TagHostKind.epub, 'shared'), isTrue);
    expect(
      (await t.mediaLockCredential())!.verifier,
      isNot(mine),
      reason: '备份的口令更新，取代本机的',
    );
  });

  test('备份里的毒戳（超出未来余量）压不住本机：移除 / 标记 / 口令都不生效', () async {
    final FushiDatabase t = await buildTarget();
    await t.setMediaLockCredential('mine');
    // 本机对三个标记都有真实的「取消」戳；毒戳按 0 比较，压不过它们（与在线同步
    // manifest_primitive_poison_stamp_test 同一纪律：本机没表过态时毒戳的设照样落地）。
    await t.setMediaPrivate(TagHostKind.epub, 'shared', false);
    await t.setMediaNsfw(TagHostKind.epub, 'shared', false);
    await t.setMediaLocked(TagHostKind.epub, 'shared', false);
    final String? before = (await t.mediaLockCredential())!.verifier;
    expect(before, isNotNull);
    final String src = await buildSrcWithClocks(
      DateTime.now().millisecondsSinceEpoch +
          const Duration(days: 1).inMilliseconds,
    );
    await mergeInto(t, src);
    expect((await _project(t))['tags'], contains('epub|shared|日語'));
    expect(await t.isMediaPrivate(TagHostKind.epub, 'shared'), isFalse);
    expect(await t.isMediaNsfw(TagHostKind.epub, 'shared'), isFalse);
    expect(await t.isMediaLocked(TagHostKind.epub, 'shared'), isFalse);
    expect((await t.mediaLockCredential())!.verifier, before);
  });

  test('只补缺：本机已有的标签知识不被备份的较新时钟改写', () async {
    final FushiDatabase t = await buildTarget();
    await Future<void>.delayed(const Duration(milliseconds: 5));
    final String src = await buildSrcWithClocks(
      DateTime.now().millisecondsSinceEpoch + 60000,
    );
    await mergeInto(t, src, fillMissingOnly: true);
    expect((await _project(t))['tags'], contains('epub|shared|日語'));
  });

  test('pinned 取或经应用器落地：任一侧 pinned 的成员结果都是 pinned', () async {
    final String src = await buildSrc();
    final FushiDatabase s = FushiDatabase(p.dirname(src));
    final int srcPins = await s.createMediaCollection('Pins');
    await s.addToCollectionRaw(
      srcPins,
      'video',
      'v-src',
      userIntent: false,
      pinnedByUser: true,
    );
    await s.addToCollectionRaw(
      srcPins,
      'video',
      'v-removed',
      userIntent: false,
      pinnedByUser: false,
    );
    await s.close();
    final FushiDatabase t = await buildTarget();
    final int tgtPins = await t.createMediaCollection('Pins');
    await t.addToCollectionRaw(
      tgtPins,
      'video',
      'v-src',
      userIntent: false,
      pinnedByUser: false,
    );
    await t.addToCollectionRaw(
      tgtPins,
      'video',
      'v-removed',
      userIntent: false,
      pinnedByUser: true,
    );
    await mergeInto(t, src);
    final Map<String, bool> pinned = <String, bool>{
      for (final MediaCollectionItemRow m in await t.getCollectionItems(
        tgtPins,
      ))
        m.entryKey: m.pinnedByUser,
    };
    expect(pinned, <String, bool>{'v-src': true, 'v-removed': true});
  });

  test('游戏按跨端身份对号（GameIdentityIndex）：同名改过名的游戏不再重复入库', () async {
    final String src = await buildSrc();
    final FushiDatabase s = FushiDatabase(p.dirname(src));
    // 备份里一款装在别的路径、没刮削，但标题与本机那款相同的游戏。
    await s.upsertGalgame(
      GalgamesCompanion.insert(
        id: 'G3',
        name: 'Same Title',
        exePath: rootRegistry.toStored(r'D:\elsewhere\start.exe'),
        workdir: rootRegistry.toStored(r'D:\elsewhere'),
        addedAt: 1,
      ),
    );
    final int c = await s.createMediaCollection('Games');
    await s.addToCollection(c, MediaKind.game, 'G3');
    await s.close();
    final FushiDatabase t = await buildTarget();
    await t.upsertGalgame(
      GalgamesCompanion.insert(
        id: 'T3',
        name: 'Same Title',
        exePath: rootRegistry.toStored(r'E:\games\start.exe'),
        workdir: rootRegistry.toStored(r'E:\games'),
        addedAt: 1,
      ),
    );
    await mergeInto(t, src);
    expect(
      (await t.getAllGalgames()).map((GalgameRow g) => g.id),
      isNot(contains('G3')),
      reason: '标题对上了本机唯一一款，不当新游戏插入',
    );
    final MediaCollectionRow games = (await t.getMediaCollectionByNaturalKey(
      'Games',
      'collection',
    ))!;
    expect(
      (await t.getCollectionItems(
        games.id,
      )).map((MediaCollectionItemRow m) => m.entryKey),
      <String>['T3'],
    );
  });

  test('同一份备份并两次与并一次落出同一个结果（幂等）', () async {
    final String src = await buildSrc();
    final FushiDatabase t = await buildTarget();
    await mergeInto(t, src);
    final Map<String, Object?> once = await _project(t);
    await mergeInto(t, src);
    expect(await _project(t), once);
  });

  test('只补缺：本机已有的合集成员与标签不被备份改写，缺的照补', () async {
    final String src = await buildSrc();
    final FushiDatabase t = await buildTarget();
    await mergeInto(t, src, fillMissingOnly: true);
    final Map<String, Object?> got = await _project(t);
    final List<Object?> collections = got['collections']! as List<Object?>;
    expect(
      collections.map((Object? c) => (c! as Map<String, Object?>)['name']),
      <String>['Empty', 'New', 'Shared'],
    );
    expect(got['tags'], contains('epub|shared|日語'));
    expect(got['tags'], contains('game|T1|N2'));
  });

  group('备份合并覆盖表', () {
    test('有清单的同步种类只能走内核或明确排除，不许自写一套 SQL', () {
      for (final SyncKind kind in kSyncKinds) {
        if (kind.manifest == null) continue;
        expect(
          backupMergeCoverageOf(kind.id),
          isNot(isA<BackupMergeOwnStep>()),
          reason: '${kind.id.name} has a manifest kind',
        );
      }
    });

    test('走内核的种类都有可在备份库上物化的宿主清单', () {
      for (final SyncKind kind in kSyncKinds) {
        if (backupMergeCoverageOf(kind.id) is! BackupMergeViaKernel) continue;
        expect(
          kind.manifest,
          isA<HostedManifestKind<CanonicalJsonManifest>>(),
          reason: kind.id.name,
        );
      }
    });

    test('有寄存器 / 聚合内核的种类走内核，或带着已登记的跟踪 BUG', () {
      // 同步侧已有寄存器内核（RegisterSyncKernel）或聚合合并内核
      // （AggregateMergeService）的种类。登记表还没有「数据形态」一列（BUG-5697），
      // 补上之后这份清单改从 kSyncKinds 派生。
      const Set<SyncKindId> kernelKinds = <SyncKindId>{
        SyncKindId.bookProgress,
        SyncKindId.videoProgress,
        SyncKindId.audiobookProgress,
        SyncKindId.mangaChapterProgress,
        SyncKindId.aggregate,
      };
      final Set<String> bugIds = <String>{
        for (final FileSystemEntity f in Directory('../docs/bugs').listSync())
          if (RegExp(r'BUG-(\d+)-').firstMatch(p.basename(f.path))
              case final RegExpMatch m)
            'BUG-${m.group(1)}',
      };
      for (final SyncKind kind in kSyncKinds) {
        final BackupMergeCoverage c = backupMergeCoverageOf(kind.id);
        if (c is BackupMergeOwnStep && c.kernelPending != null) {
          expect(bugIds, contains(c.kernelPending), reason: kind.id.name);
        }
        if (!kernelKinds.contains(kind.id)) continue;
        expect(
          c is BackupMergeViaKernel ||
              (c is BackupMergeOwnStep && c.kernelPending != null),
          isTrue,
          reason: '${kind.id.name} has a sync kernel',
        );
      }
    });
  });

  group('只并集 / 只补缺的纯函数', () {
    CollectionManifestMember m(String key, int i) => CollectionManifestMember(
      mediaType: 'video',
      entryKey: key,
      sortIndex: i,
    );

    test('mergeUnionOnly：对侧墓碑与删除不删本机内容，变更集里没有删除', () {
      const CollectionManifest local = CollectionManifest(
        collections: <CollectionManifestEntry>[
          CollectionManifestEntry(
            name: 'A',
            collectionType: 'collection',
            members: <CollectionManifestMember>[
              CollectionManifestMember(
                mediaType: 'video',
                entryKey: 'keep',
                sortIndex: 0,
              ),
            ],
          ),
          CollectionManifestEntry(
            name: 'B',
            collectionType: 'collection',
            members: <CollectionManifestMember>[
              CollectionManifestMember(
                mediaType: 'video',
                entryKey: 'b',
                sortIndex: 0,
              ),
            ],
          ),
        ],
      );
      final CollectionManifest remote = CollectionManifest(
        collections: <CollectionManifestEntry>[
          CollectionManifestEntry(
            name: 'A',
            collectionType: 'collection',
            members: <CollectionManifestMember>[m('added', 0)],
            memberTombstones: const <CollectionMemberTombstone>[
              CollectionMemberTombstone(
                mediaType: 'video',
                entryKey: 'keep',
                removedAt: 9999999999999,
              ),
            ],
          ),
          const CollectionManifestEntry(
            name: 'B',
            collectionType: 'collection',
            deletedAt: 9999999999999,
          ),
        ],
      );
      final CollectionSyncOutcome out = CollectionSyncEngine.mergeUnionOnly(
        local: local,
        remote: remote,
        adoptRemoteOrder: true,
      );
      expect(
        out.changes.entries.where(
          (CollectionManifestEntry e) => e.deletedAt != null,
        ),
        isEmpty,
      );
      final CollectionManifestEntry a = out.changes.entries.singleWhere(
        (CollectionManifestEntry e) => e.name == 'A',
      );
      expect(
        a.members.map((CollectionManifestMember x) => x.entryKey).toSet(),
        <String>{'keep', 'added'},
      );
      expect(
        out.changes.entries.any((CollectionManifestEntry e) => e.name == 'B'),
        isFalse,
      );
    });

    test('tagManifestMissingFrom：本机知道的名字（加过或删过）不再带，未知的补上', () {
      const TagManifest local = TagManifest(
        entries: <TagManifestEntry>[
          TagManifestEntry(
            kind: 'epub',
            key: 'k',
            addedAt: <String, int>{'kept': 1},
            tombstones: <String, int>{'removed': 2},
            privacy: (privateAt: 1, clearedAt: null),
          ),
        ],
      );
      const TagManifest remote = TagManifest(
        entries: <TagManifestEntry>[
          TagManifestEntry(
            kind: 'epub',
            key: 'k',
            addedAt: <String, int>{'removed': 9, 'fresh': 9},
            tombstones: <String, int>{'kept': 9},
            privacy: (privateAt: null, clearedAt: 9),
            nsfw: (nsfwAt: 9, clearedAt: null),
          ),
          TagManifestEntry(
            kind: 'video',
            key: 'new',
            addedAt: <String, int>{'x': 1},
          ),
        ],
      );
      final TagManifest missing = tagManifestMissingFrom(remote, local);
      final TagManifestEntry k = missing.entries.singleWhere(
        (TagManifestEntry e) => e.key == 'k',
      );
      expect(k.addedAt, <String, int>{'fresh': 9});
      expect(k.tombstones, isEmpty);
      expect(k.privacy, isNull);
      expect(k.nsfw, (nsfwAt: 9, clearedAt: null));
      expect(
        missing.entries
            .singleWhere((TagManifestEntry e) => e.key == 'new')
            .addedAt,
        <String, int>{'x': 1},
      );
    });

    test('mergeUnionOnly：对侧手动序严格更新才采纳，平手 / 只补缺保留本机', () {
      CollectionManifest one(List<String> order, int at) => CollectionManifest(
        collections: <CollectionManifestEntry>[
          CollectionManifestEntry(
            name: 'C',
            collectionType: 'collection',
            orderUpdatedAt: at,
            members: <CollectionManifestMember>[
              for (int i = 0; i < order.length; i++) m(order[i], i),
            ],
          ),
        ],
      );

      /// 合并结果的「成员序@手动序戳」（记录里的 List 不按值比较，拼成字符串比）。
      String run(int localAt, int remoteAt, {required bool adopt}) {
        final CollectionManifestEntry c = CollectionSyncEngine.mergeUnionOnly(
          local: one(<String>['a', 'b'], localAt),
          remote: one(<String>['b', 'a', 'c'], remoteAt),
          adoptRemoteOrder: adopt,
          nowMs: 1000,
        ).merged.collections.single;
        final String order = <String>[
          for (final CollectionManifestMember x in c.members) x.entryKey,
        ].join(',');
        return '$order@${c.orderUpdatedAt}';
      }

      expect(run(10, 20, adopt: true), 'b,a,c@20');
      expect(run(20, 20, adopt: true), 'a,b,c@20');
      expect(run(10, 20, adopt: false), 'a,b,c@10');
      // 备份里的毒戳序（超出未来余量）不压本机：按 0 比较。
      expect(
        run(10, 1000 + const Duration(days: 1).inMilliseconds, adopt: true),
        'a,b,c@10',
      );
    });

    test('mergeUnionOnly：备份里用户建的空合集建出来，本机移空得更晚的不复活', () {
      const CollectionManifest remote = CollectionManifest(
        collections: <CollectionManifestEntry>[
          CollectionManifestEntry(
            name: 'Fresh',
            collectionType: 'collection',
            createdEmptyAt: 50,
          ),
          CollectionManifestEntry(
            name: 'EmptiedHere',
            collectionType: 'collection',
            createdEmptyAt: 50,
          ),
        ],
      );
      const CollectionManifest local = CollectionManifest(
        collections: <CollectionManifestEntry>[
          CollectionManifestEntry(
            name: 'EmptiedHere',
            collectionType: 'collection',
            memberTombstones: <CollectionMemberTombstone>[
              CollectionMemberTombstone(
                mediaType: 'video',
                entryKey: 'v',
                removedAt: 60,
              ),
            ],
          ),
        ],
      );
      final CollectionSyncOutcome out = CollectionSyncEngine.mergeUnionOnly(
        local: local,
        remote: remote,
        adoptRemoteOrder: true,
        nowMs: 1000,
      );
      expect(
        out.changes.entries.map((CollectionManifestEntry e) => e.name),
        <String>['Fresh'],
      );
      expect(out.changes.entries.single.createdEmptyAt, 50);
    });

    test('mediaLinkManifestMissingFrom：本机已有的连接（无向关系两端互换也算）不带', () {
      MediaLinkManifestEntry link(String from, String to, String relation) =>
          MediaLinkManifestEntry(
            from: MediaLinkWireEndpoint(kind: 'book', key: from),
            relation: relation,
            to: MediaLinkWireEndpoint(kind: 'book', key: to),
            source: 'manual',
            createdAt: 1,
            updatedAt: 1,
          );
      final String undirected = MediaLinkRelation.values
          .firstWhere((MediaLinkRelation r) => !r.directed)
          .dbValue;
      final MediaLinkManifest local = MediaLinkManifest(
        links: <MediaLinkManifestEntry>[link('a', 'b', undirected)],
      );
      final MediaLinkManifest remote = MediaLinkManifest(
        links: <MediaLinkManifestEntry>[
          link('b', 'a', undirected),
          link('a', 'c', undirected),
        ],
      );
      expect(
        mediaLinkManifestMissingFrom(
          remote,
          local,
        ).links.map((MediaLinkManifestEntry e) => e.to.key),
        <String>['c'],
      );
    });
  });
}

Map<String, Object?> _collection(
  String name, {
  required String? cover,
  required List<String> members,
}) => <String, Object?>{
  'name': name,
  'type': 'collection',
  'cover': cover,
  'origin': 'user',
  'organizeKey': null,
  'members': members,
};

EpubBooksCompanion _book(String key, String uid) => EpubBooksCompanion.insert(
  bookKey: key,
  uid: Value(uid),
  title: key,
  epubPath: '/fake/$key.epub',
  extractDir: rootRegistry.toStored('/fake/$key-$uid'),
  chapterCount: 1,
  chaptersJson: '[]',
  importedAt: 1000,
);

VideoBooksCompanion _video(String uid) => VideoBooksCompanion.insert(
  bookUid: uid,
  title: uid,
  videoPath: rootRegistry.toStored('https://media.example/$uid.mp4'),
);

GalgamesCompanion _game(String id, String exe) => GalgamesCompanion.insert(
  id: id,
  name: 'Game $id',
  exePath: rootRegistry.toStored(exe),
  workdir: rootRegistry.toStored(p.dirname(exe)),
  addedAt: 1,
);

GalgameSourcesCompanion _gameSource(String id, String external) =>
    GalgameSourcesCompanion.insert(
      gameId: id,
      source: 'bgm',
      externalId: Value<String?>(external),
      dataJson: '{}',
      fetchedAt: 1,
    );

Future<Map<String, Object?>> _project(FushiDatabase db) async {
  Future<List<Map<String, Object?>>> rows(String sql) async =>
      <Map<String, Object?>>[
        for (final QueryRow r in await db.customSelect(sql).get()) r.data,
      ];
  final Map<int, String> collectionName = <int, String>{
    for (final MediaCollectionRow c in await db.getAllMediaCollections())
      c.id: '${c.collectionType}:${c.name}',
  };
  String host(String kind, String key) =>
      (kind == 'collection' || kind == 'video_collection')
      ? collectionName[int.tryParse(key)] ?? 'collection#$key'
      : key;
  return <String, Object?>{
    'collections': <Object?>[
      for (final MediaCollectionRow c
          in (await db.getAllMediaCollections()).toList()..sort(
            (MediaCollectionRow a, MediaCollectionRow b) =>
                a.name.compareTo(b.name),
          ))
        <String, Object?>{
          'name': c.name,
          'type': c.collectionType,
          'cover': c.coverSource,
          'origin': c.origin,
          'organizeKey': c.organizeKey,
          'members': <String>[
            for (final MediaCollectionItemRow m
                in (await db.getCollectionItems(c.id)).toList()..sort(
                  (MediaCollectionItemRow a, MediaCollectionItemRow b) =>
                      a.sortIndex.compareTo(b.sortIndex),
                ))
              '${m.mediaType}|${m.entryKey}${m.pinnedByUser ? '|pinned' : ''}',
          ],
        },
    ],
    'collectionTombstones': (await rows(
      'SELECT collection_name, collection_type, media_type, entry_key '
      'FROM collection_member_tombstones '
      'ORDER BY collection_name, media_type, entry_key',
    )),
    'tags': <String>[
      for (final Map<String, Object?> r in await rows(
        'SELECT a.media_kind AS k, a.entry_key AS e, t.name AS n '
        'FROM tag_assignments AS a JOIN book_tags AS t ON t.id = a.tag_id',
      ))
        '${r['k']}|${host(r['k']! as String, r['e']! as String)}|${r['n']}',
    ]..sort(),
    'mediaLinks': <String>[
      for (final Map<String, Object?> r in await rows(
        'SELECT from_kind, from_key, relation, to_kind, to_key, source, '
        'deleted_at FROM media_links',
      ))
        '${r['from_kind']}|${host(r['from_kind']! as String, r['from_key']! as String)}'
            ' ${r['relation']} '
            '${r['to_kind']}|${host(r['to_kind']! as String, r['to_key']! as String)}'
            ' ${r['source']}${r['deleted_at'] == null ? '' : ' deleted'}',
    ]..sort(),
  };
}
