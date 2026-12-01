import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/backup_merge_engine.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import 'temp_dir_cleanup.dart';

/// 架构重构 B7 对拍：同一份备份、同一个本机库，旧的手写 SQL 合并与同步内核路径落出来的
/// 合集 / 标签 / 作品图谱逐项对照。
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

  Future<Map<String, Object?>> mergeAndProject({required bool legacy}) async {
    final String src = await buildSrc();
    final FushiDatabase t = await buildTarget();
    await t.customStatement(
      "ATTACH DATABASE '${src.replaceAll(r'\', '/')}' AS mergesrc",
    );
    await BackupMergeEngine(t, legacyRelationalKinds: legacy).merge();
    await t.customStatement('DETACH DATABASE mergesrc');
    return _project(t);
  }

  test('合集 / 标签 / 作品图谱：内核路径与旧 SQL 逐项对照', () async {
    final Map<String, Object?> legacy = await mergeAndProject(legacy: true);
    final Map<String, Object?> kernel = await mergeAndProject(legacy: false);
    const JsonEncoder enc = JsonEncoder.withIndent('  ');
    for (final String section in legacy.keys) {
      // ignore: avoid_print
      print(
        '== $section\nlegacy: ${enc.convert(legacy[section])}\n'
        'kernel: ${enc.convert(kernel[section])}',
      );
    }
    for (final String section in legacy.keys) {
      expect(kernel[section], legacy[section], reason: section);
    }
  });
}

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
