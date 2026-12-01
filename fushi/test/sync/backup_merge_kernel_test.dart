import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/backup_merge_engine.dart';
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
    await BackupMergeEngine(t, fillMissingOnly: fillMissingOnly).merge();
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

  test('标签只并集：备份里的移除、私密 / NSFW / 上锁与口令不并进本机（拍板前）', () async {
    final String src = await buildSrc();
    final FushiDatabase s = FushiDatabase(p.dirname(src));
    final int future = DateTime.now().millisecondsSinceEpoch + 60000;
    await s.mergeRemoteTagClocks(
      TagHostKind.epub,
      'shared',
      remoteAddedAt: const <String, int>{},
      remoteTombstones: <String, int>{'日語': future},
    );
    await s.setMediaPrivate(TagHostKind.epub, 'shared', true, at: future);
    await s.setMediaNsfw(TagHostKind.epub, 'shared', true, at: future);
    await s.setMediaLocked(TagHostKind.epub, 'shared', true, at: future);
    await s.setMediaLockCredential('backup-pass', at: future);
    await s.close();
    final FushiDatabase t = await buildTarget();
    await t.setMediaLockCredential('mine');
    await mergeInto(t, src);
    expect((await _project(t))['tags'], contains('epub|shared|日語'));
    expect(await t.isMediaPrivate(TagHostKind.epub, 'shared'), isFalse);
    expect(await t.isMediaNsfw(TagHostKind.epub, 'shared'), isFalse);
    expect(await t.isMediaLocked(TagHostKind.epub, 'shared'), isFalse);
    expect((await t.mediaLockCredential())!.verifier, 'mine');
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

    test('备份合并引擎不碰内核表：不写 SQL、不用 drift 表对象、不调写它们的 DAO', () {
      final String raw = File(
        'lib/src/sync/backup_merge_engine.dart',
      ).readAsStringSync();
      // 相邻字面量拼接（'INSERT INTO ' 'media_links'）先并起来，再不分大小写地找表名：
      // 任何动词（INSERT / REPLACE / UPSERT / DELETE / UPDATE / SELECT）都不该出现——
      // 备份库上的读取也走清单 loader / DAO。
      final String joined = raw
          .replaceAll(RegExp('[\'"]\\s*[\'"]'), '')
          .toLowerCase();
      for (final String table in <String>[
        'media_collection_items',
        'collection_member_tombstones',
        'tag_assignments',
        'book_tags',
        'book_tag_membership_tombstones',
        'media_links',
      ]) {
        expect(RegExp('\\b$table\\b').hasMatch(joined), isFalse, reason: table);
      }
      // drift 表对象（`_db.mediaLinks`、`into(view.tagAssignments)` …）。
      expect(
        RegExp(
          r'\b(?:_db|view|db)\s*\.\s*(?:mediaCollectionItems|'
          r'collectionMemberTombstones|tagAssignments|bookTags|'
          r'bookTagMembershipTombstones|mediaLinks)\b',
        ).hasMatch(raw),
        isFalse,
      );
      // 写这些表的 DAO：只许经 applyCollectionLocalChanges / applyTagManifest /
      // applyMediaLinkManifest 落地。
      expect(
        RegExp(
          r'\b(?:_db|view|db)\s*\.\s*(?:add|remove|delete|upsert|create|set|'
          r'merge|insert|update|apply|rename|move|reorder|clear|purge|'
          r'retarget|enforce|write)\w*(?:Tag|CollectionItem|CollectionMember|'
          r'ToCollection|FromCollection|MediaLink)\w*\s*\(',
        ).allMatches(raw).map((RegExpMatch m) => m.group(0)).toList(),
        isEmpty,
      );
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

    test('mergeUnionOnly：对侧的手动序不采纳（拍板前保持旧 SQL 语义）', () {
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
      final CollectionSyncOutcome out = CollectionSyncEngine.mergeUnionOnly(
        local: one(<String>['a', 'b'], 10),
        remote: one(<String>['b', 'a', 'c'], 20),
      );
      expect(
        out.merged.collections.single.members.map(
          (CollectionManifestMember x) => x.entryKey,
        ),
        <String>['a', 'b', 'c'],
      );
      expect(out.merged.collections.single.orderUpdatedAt, 10);
    });

    test('tagManifestAddsOnly：只留加入知识，剥掉移除 / 标记时钟 / 口令', () {
      const TagManifest remote = TagManifest(
        lockCredential: (verifier: 'v', updatedAt: 9),
        entries: <TagManifestEntry>[
          TagManifestEntry(
            kind: 'epub',
            key: 'k',
            aliases: <String>['k2'],
            addedAt: <String, int>{'a': 1},
            tombstones: <String, int>{'b': 2},
            privacy: (privateAt: 3, clearedAt: null),
            nsfw: (nsfwAt: 3, clearedAt: null),
            locked: (lockedAt: 3, clearedAt: null),
          ),
          TagManifestEntry(
            kind: 'epub',
            key: 'only-flags',
            privacy: (privateAt: 3, clearedAt: null),
          ),
        ],
      );
      final TagManifest adds = tagManifestAddsOnly(remote);
      expect(adds.lockCredential, isNull);
      final TagManifestEntry k = adds.entries.single;
      expect(k.key, 'k');
      expect(k.aliases, <String>['k2']);
      expect(k.addedAt, <String, int>{'a': 1});
      expect(k.tombstones, isEmpty);
      expect(k.privacy, isNull);
      expect(k.nsfw, isNull);
      expect(k.locked, isNull);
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
  extractDir: '/fake/$key-$uid',
  chapterCount: 1,
  chaptersJson: '[]',
  importedAt: 1000,
);

VideoBooksCompanion _video(String uid) => VideoBooksCompanion.insert(
  bookUid: uid,
  title: uid,
  videoPath: 'https://media.example/$uid.mp4',
);

GalgamesCompanion _game(String id, String exe) => GalgamesCompanion.insert(
  id: id,
  name: 'Game $id',
  exePath: exe,
  workdir: p.dirname(exe),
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
