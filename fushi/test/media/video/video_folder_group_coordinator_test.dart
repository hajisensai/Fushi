import 'dart:io' show Directory;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:test/test.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_folder_group_coordinator.dart';
import 'package:fushi_engine/media/video/video_path_migration.dart';
import 'package:path/path.dart' as p;
import 'package:fushi_engine/media/video/video_folder_collection_policy.dart';
import 'package:fushi_engine/media/video/video_filename_parser.dart';
import 'package:fushi_engine/media/video/metadata/video_source_work_planner.dart';
import 'package:fushi_core/fushi_core.dart';

import '../../helpers/video_progress_seed.dart';

void main() {
  late FushiDatabase db;
  late VideoBookRepository repository;
  late VideoFolderGroupCoordinator coordinator;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    repository = VideoBookRepository(db);
    coordinator = VideoFolderGroupCoordinator(
      database: db,
      repository: repository,
    );
  });

  tearDown(() => db.close());

  Future<int> addSource(String root) => db.insertMediaSource(
    MediaSourcesCompanion.insert(
      label: root,
      mediaKind: 'video',
      rootPath: root,
      createdAt: 1000,
    ),
  );

  Future<void> addVideo({
    required String uid,
    required String path,
    int? sourceId,
    int position = 0,
    String? coverPath,
    String? subtitlePath,
  }) async {
    await repository.database.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: Value<String>(uid),
        sourceId: Value<int?>(sourceId),
        title: Value<String>(path.split('/').last.split('.').first),
        videoPath: Value<StoredPath?>(rootRegistry.toStored(path)),
        coverPath: Value<StoredPath?>(rootRegistry.toStoredNullable(coverPath)),
        subtitleSource: Value<StoredSubtitleSource?>(
          storedSubtitleSourceOrNull(subtitlePath),
        ),
      ),
    );
    await seedVideoProgress(db, uid, positionMs: position);
  }

  test('一级难度目录的 1500 个不相关文件保持三个合集，重扫幂等且不生成刮削计划', () async {
    final int sourceId = await db.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: 'Lessons',
        mediaKind: 'video',
        rootPath: '/lessons',
        createdAt: 1000,
        videoGroupingMode: const Value('folder'),
      ),
    );
    final List<String> paths = <String>[];
    await db.transaction(() async {
      for (int folder = 0; folder < 3; folder++) {
        for (int index = 0; index < 500; index++) {
          final String path =
              '/lessons/level-$folder/${index.isEven ? 'nested/' : ''}clip-$index.mp4';
          paths.add(path);
          await addVideo(uid: '$folder-$index', path: path, sourceId: sourceId);
        }
      }
    });
    final VideoFolderGroupSummary first = await coordinator.groupPaths(
      videoPaths: paths,
      sourceId: sourceId,
      groupingMode: 'folder',
      sourceRoot: '/lessons',
    );
    expect(first.createdCollectionIds, hasLength(3));
    for (final int id in first.createdCollectionIds) {
      expect(await db.getCollectionItems(id), hasLength(500));
      expect(
        (await db.getMediaCollectionById(id))!.collectionType,
        'collection',
      );
    }
    final VideoFolderGroupSummary second = await coordinator.groupPaths(
      videoPaths: paths.reversed.toList(),
      sourceId: sourceId,
      groupingMode: 'folder',
      sourceRoot: '/lessons',
    );
    expect(second.createdCollectionIds, isEmpty);
    expect(second.updatedCollectionIds, isEmpty);
    expect(
      await VideoSourceWorkPlanner(
        db,
      ).plan((await db.getMediaSourceById(sourceId))!),
      isEmpty,
    );
  });

  test('目录名碰撞不认领手动合集，根直属文件也创建合集，展示优先目录归属', () async {
    final int manual = await db.createMediaCollection('easy');
    final int sourceId = await addSource('/lessons');
    await (db.update(db.mediaSources)..where((tbl) => tbl.id.equals(sourceId)))
        .write(const MediaSourcesCompanion(videoGroupingMode: Value('folder')));
    await addVideo(uid: 'one', path: '/lessons/easy/a.mp4', sourceId: sourceId);
    await addVideo(uid: 'root', path: '/lessons/b.mp4', sourceId: sourceId);
    await db.addToCollection(manual, MediaKind.video, 'one');
    final VideoFolderGroupSummary result = await coordinator.groupPaths(
      videoPaths: <String>['/lessons/easy/a.mp4', '/lessons/b.mp4'],
      sourceId: sourceId,
      groupingMode: 'folder',
      sourceRoot: '/lessons',
    );
    expect(result.createdCollectionIds, hasLength(2));
    expect((await db.getMediaCollectionById(manual))!.sourceFolderPath, isNull);
    final Map<String, int> display = applyVideoFolderCollectionPolicy(
      primary: await db.getPrimaryCollectionIdByEntry(),
      collections: await db.getAllMediaCollections(),
      items: await db.getAllCollectionItems(),
      books: await db.allVideoBooks(),
      sources: await db.getMediaSourcesByKind('video'),
    );
    expect(display['video|one'], isNot(manual));
    await (db.update(db.mediaSources)..where((tbl) => tbl.id.equals(sourceId)))
        .write(const MediaSourcesCompanion(videoGroupingMode: Value('series')));
    final Map<String, int> restored = applyVideoFolderCollectionPolicy(
      primary: await db.getPrimaryCollectionIdByEntry(),
      collections: await db.getAllMediaCollections(),
      items: await db.getAllCollectionItems(),
      books: await db.allVideoBooks(),
      sources: await db.getMediaSourcesByKind('video'),
    );
    expect(restored['video|one'], manual);
    expect(restored.containsKey('video|root'), isFalse);
    expect(
      videoSourceFolderPath(r'C:\Lessons\easy\deep\a.mp4', r'C:\Lessons'),
      'c:/lessons/easy',
    );
    expect(
      () => videoSourceFolderPath('/else/a.mp4', '/lessons'),
      throwsArgumentError,
    );
  });

  test('目录重扫保留用户移出墓碑且Windows根大小写不改变合集身份', () async {
    final int sourceId = await addSource('D:/Lessons');
    final List<String> paths = <String>[
      'D:/Lessons/Easy/one.mp4',
      'D:/Lessons/Easy/two.mp4',
    ];
    await addVideo(uid: 'one', path: paths[0], sourceId: sourceId);
    await addVideo(uid: 'two', path: paths[1], sourceId: sourceId);
    final VideoFolderGroupSummary first = await coordinator.groupPaths(
      videoPaths: paths,
      sourceId: sourceId,
      groupingMode: 'folder',
      sourceRoot: 'd:/lessons',
    );
    final int collectionId = first.createdCollectionIds.single;
    expect((await db.getMediaCollectionById(collectionId))!.name, 'Easy');
    // 合集身份是目录键的逻辑路径：按 StoredPath 比，不解析成本机文本再比。
    expect(
      (await db.getMediaCollectionById(collectionId))!.sourceFolderPath,
      rootRegistry.toStored('d:/lessons/easy'),
    );
    await db.removeFromCollection(collectionId, MediaKind.video, 'one');
    final VideoFolderGroupSummary second = await coordinator.groupPaths(
      videoPaths: paths,
      sourceId: sourceId,
      groupingMode: 'folder',
      sourceRoot: 'D:/LESSONS',
    );
    expect(second.createdCollectionIds, isEmpty);
    expect(
      (await db.getCollectionItems(
        collectionId,
      )).map((MediaCollectionItemRow row) => row.entryKey),
      <String>['two'],
    );
    expect(
      (await db.getAllCollectionMemberTombstones()).any(
        (CollectionMemberTombstoneRow row) => row.entryKey == 'one',
      ),
      isTrue,
    );
    await db.removeFromCollection(collectionId, MediaKind.video, 'two');
    final VideoFolderGroupSummary third = await coordinator.groupPaths(
      videoPaths: paths,
      sourceId: sourceId,
      groupingMode: 'folder',
      sourceRoot: 'D:/Lessons',
    );
    expect(third.createdCollectionIds, isEmpty, reason: '移空合集后不重新建立空容器或复活成员');
    expect(await db.getAllMediaCollections(), isEmpty);
    expect(
      videoSourceFolderPath(
        r'\\Server\Share\Root\Easy\one.mp4',
        r'\\server\share\root',
      ),
      '//server/share/root/easy',
    );
    expect(
      videoSourceFolderPath('/Library/Easy/a.mp4', '/Library'),
      '/Library/Easy',
    );
    expect(
      () => videoSourceFolderPath('/library/Easy/a.mp4', '/Library'),
      throwsArgumentError,
    );
  });

  test('截图 Fate 的 VCB 文件名当前解析合为同作品并保留集号', () {
    final List<VideoGroup> groups = groupVideosIntoPlaylists(<String>[
      for (int index = 0; index < 3; index++)
        '/anime/[VCB-Studio] Fate stay night Unlimited Blade Works [0$index][Ma10p_1080p][x265_flac].mkv',
    ]);
    expect(groups, hasLength(1));
    expect(
      groups.single.episodes.map((VideoEpisode episode) => episode.episode),
      <int>[0, 1, 2],
    );
  });

  test('散装分集原地归组、只回填空来源并保持用户数据', () async {
    final int sourceId = await addSource('/library');
    final int otherSourceId = await addSource('/other');
    await addVideo(
      uid: 'show-02',
      path: '/library/Show S01E02.mkv',
      sourceId: otherSourceId,
      position: 222,
    );
    await addVideo(
      uid: 'show-01',
      path: '/library/Show S01E01.mkv',
      position: 111,
      coverPath: '/covers/e01.jpg',
      subtitlePath: '/library/Show S01E01.srt',
    );

    final VideoFolderGroupSummary summary = await coordinator.groupPaths(
      videoPaths: <String>[
        '/library/Show S01E02.mkv',
        '/library/Show S01E01.mkv',
      ],
      sourceId: sourceId,
    );

    expect(summary.createdVideoUids, isEmpty);
    expect(summary.reusedVideoUids, <String>['show-01', 'show-02']);
    expect(summary.createdCollectionIds, hasLength(1));
    final int collectionId = summary.createdCollectionIds.single;
    expect(
      (await db.getCollectionItems(
        collectionId,
      )).map((MediaCollectionItemRow item) => item.entryKey),
      <String>['show-01', 'show-02'],
    );
    final VideoBookRow first = (await repository.getByBookUid('show-01'))!;
    final VideoBookRow second = (await repository.getByBookUid('show-02'))!;
    expect(first.sourceId, sourceId);
    expect(first.lastPositionMs, 111);
    expect(first.coverPath, rootRegistry.toStored('/covers/e01.jpg'));
    expect(
      localSubtitleSourceText(first.subtitleSource),
      '/library/Show S01E01.srt',
    );
    expect(second.sourceId, otherSourceId, reason: '不得抢占其它来源的既有归属');
    expect(second.lastPositionMs, 222);
    expect(
      (await db.getMediaCollectionById(collectionId))!.orderUpdatedAt,
      0,
      reason: '机器自然排序不得伪装成用户手动排序',
    );
  });

  test('BUG-1739 用户删除的合集不被重扫复活；显式重建后恢复归组', () async {
    final int sourceId = await addSource('/library');
    await addVideo(
      uid: 'show-01',
      path: '/library/Show S01E01.mkv',
      sourceId: sourceId,
    );
    await addVideo(
      uid: 'show-02',
      path: '/library/Show S01E02.mkv',
      sourceId: sourceId,
    );
    final List<String> paths = <String>[
      '/library/Show S01E01.mkv',
      '/library/Show S01E02.mkv',
    ];
    final VideoFolderGroupSummary first = await coordinator.groupPaths(
      videoPaths: paths,
      sourceId: sourceId,
    );
    final int collectionId = first.createdCollectionIds.single;
    final String name = (await db.getMediaCollectionById(collectionId))!.name;

    // 用户删除合集（保留条目）→ 成员文件仍在来源目录，重扫不得按自然键复活。
    // 没有这道门，deleteMediaCollection 写的墓碑会被 createMediaCollection
    // 清掉，删除永远不生效（用户报「合集无法删除」）。
    await db.deleteMediaCollection(collectionId);
    final VideoFolderGroupSummary rescan = await coordinator.groupPaths(
      videoPaths: paths,
      sourceId: sourceId,
    );
    expect(rescan.createdCollectionIds, isEmpty);
    expect(rescan.updatedCollectionIds, isEmpty);
    expect(await db.getMediaCollectionByNaturalKey(name, 'playlist'), isNull);
    expect(rescan.reusedVideoUids, <String>[
      'show-01',
      'show-02',
    ], reason: '只是不再归组，成员视频本身不受影响');

    // 用户显式重建同名合集 = 撤销删除（createMediaCollection 清墓碑），之后
    // 重扫恢复自动归组，把成员补回来。
    final int recreated = await db.createMediaCollection(
      name,
      collectionType: 'playlist',
    );
    await coordinator.groupPaths(videoPaths: paths, sourceId: sourceId);
    expect(
      (await db.getCollectionItems(
        recreated,
      )).map((MediaCollectionItemRow item) => item.entryKey),
      <String>['show-01', 'show-02'],
    );
  });

  test('BUG-3654 整批解散后普通重扫保持解散；恢复自动分组把每个系列归回', () async {
    final int sourceId = await addSource('/library');
    final List<String> paths = <String>[
      '/library/Alpha S01E01.mkv',
      '/library/Alpha S01E02.mkv',
      '/library/Beta S01E01.mkv',
      '/library/Beta S01E02.mkv',
    ];
    for (final String path in paths) {
      await addVideo(uid: path.split('/').last, path: path, sourceId: sourceId);
    }
    final VideoFolderGroupSummary first = await coordinator.groupPaths(
      videoPaths: paths,
      sourceId: sourceId,
    );
    expect(first.createdCollectionIds, hasLength(2));
    final List<String> names = <String>[
      for (final int id in first.createdCollectionIds)
        (await db.getMediaCollectionById(id))!.name,
    ];

    // 库页多选整批「删除」= 逐个解散，每个系列留下合集级墓碑。
    for (final int id in first.createdCollectionIds) {
      await db.deleteMediaCollection(id);
    }
    final VideoFolderGroupSummary rescan = await coordinator.groupPaths(
      videoPaths: paths,
      sourceId: sourceId,
    );
    expect(
      rescan.createdCollectionIds,
      isEmpty,
      reason: '普通重扫仍尊重用户的解散（BUG-1739）',
    );

    final VideoFolderGroupSummary restored = await coordinator.groupPaths(
      videoPaths: paths,
      sourceId: sourceId,
      restoreDissolvedGroups: true,
    );
    expect(restored.createdCollectionIds, hasLength(2));
    for (final String name in names) {
      final MediaCollectionRow? collection = await db
          .getMediaCollectionByNaturalKey(name, 'playlist');
      expect(collection, isNotNull, reason: '$name 应被重新归组');
      expect(await db.getCollectionItems(collection!.id), hasLength(2));
      expect(
        await db.hasCollectionDeletionTombstone(name, 'playlist'),
        isFalse,
        reason: '恢复后墓碑清掉，后续普通重扫不会再把它当解散',
      );
    }

    final VideoFolderGroupSummary after = await coordinator.groupPaths(
      videoPaths: paths,
      sourceId: sourceId,
    );
    expect(after.createdCollectionIds, isEmpty, reason: '恢复后重扫幂等');
    expect(after.updatedCollectionIds, isEmpty);
  });

  test('BUG-3654 文件夹模式恢复自动分组越过合集墓碑与成员墓碑', () async {
    final int sourceId = await addSource('/library');
    final List<String> paths = <String>[
      '/library/Show/Episode A.mkv',
      '/library/Show/Episode B.mkv',
    ];
    for (final String path in paths) {
      await addVideo(uid: path.split('/').last, path: path, sourceId: sourceId);
    }
    final VideoFolderGroupSummary first = await coordinator.groupPaths(
      videoPaths: paths,
      sourceId: sourceId,
      groupingMode: 'folder',
      sourceRoot: '/library',
    );
    final int collectionId = first.createdCollectionIds.single;
    final String name = (await db.getMediaCollectionById(collectionId))!.name;
    await db.removeFromCollection(
      collectionId,
      MediaKind.video,
      'Episode A.mkv',
    );
    await db.deleteMediaCollection(collectionId);
    // deleteMediaCollection 会清掉该名下的成员墓碑、只留合集级哨兵；成员墓碑
    // 仍可经同步落进来（对端清单带着它）。这里把两种墓碑都摆上，钉住「恢复」
    // 对新建的目录合集两种都越过——只越过建合集前的全员检查、加成员时却仍按
    // 成员墓碑跳过，会建出缺集甚至空的合集。
    for (final String uid in <String>['Episode A.mkv', 'Episode B.mkv']) {
      await db.upsertCollectionMemberTombstone(
        collectionName: name,
        collectionType: 'collection',
        mediaType: MediaKind.video.dbValue,
        entryKey: uid,
        deletedAt: DateTime.now().millisecondsSinceEpoch,
      );
    }

    final VideoFolderGroupSummary rescan = await coordinator.groupPaths(
      videoPaths: paths,
      sourceId: sourceId,
      groupingMode: 'folder',
      sourceRoot: '/library',
    );
    expect(rescan.createdCollectionIds, isEmpty);

    await coordinator.groupPaths(
      videoPaths: paths,
      sourceId: sourceId,
      groupingMode: 'folder',
      sourceRoot: '/library',
      restoreDissolvedGroups: true,
    );
    final MediaCollectionRow? restored = await db
        .getMediaCollectionByNaturalKey(name, 'collection');
    expect(restored, isNotNull);
    expect(
      (await db.getCollectionItems(
        restored!.id,
      )).map((MediaCollectionItemRow item) => item.entryKey).toSet(),
      <String>{'Episode A.mkv', 'Episode B.mkv'},
    );
  });

  test('重扫幂等；新增与暂缺分集都复用原合集并对全集排序', () async {
    final int sourceId = await addSource('/library');
    for (final ({String uid, String path}) item
        in <({String uid, String path})>[
          (uid: 'show-01', path: '/library/Show S01E01.mkv'),
          (uid: 'show-02', path: '/library/Show S01E02.mkv'),
        ]) {
      await addVideo(uid: item.uid, path: item.path, sourceId: sourceId);
    }
    final VideoFolderGroupSummary first = await coordinator.groupPaths(
      videoPaths: <String>[
        '/library/Show S01E01.mkv',
        '/library/Show S01E02.mkv',
      ],
      createdVideoPaths: <String>[
        '/library/Show S01E01.mkv',
        '/library/Show S01E02.mkv',
      ],
      sourceId: sourceId,
    );
    final int collectionId = first.createdCollectionIds.single;

    final VideoFolderGroupSummary unchanged = await coordinator.groupPaths(
      videoPaths: <String>[
        '/library/Show S01E02.mkv',
        '/library/Show S01E01.mkv',
      ],
      sourceId: sourceId,
    );
    expect(unchanged.createdCollectionIds, isEmpty);
    expect(unchanged.updatedCollectionIds, isEmpty);
    expect(await repository.listAll(), hasLength(2));
    expect(await db.getAllMediaCollections(), hasLength(1));

    await addVideo(
      uid: 'show-00',
      path: '/library/Show S01E00.mkv',
      sourceId: sourceId,
    );
    final VideoFolderGroupSummary expanded = await coordinator.groupPaths(
      videoPaths: <String>[
        '/library/Show S01E02.mkv',
        '/library/Show S01E00.mkv',
        '/library/Show S01E01.mkv',
      ],
      createdVideoPaths: <String>['/library/Show S01E00.mkv'],
      sourceId: sourceId,
    );
    expect(expanded.createdVideoUids, <String>['show-00']);
    expect(expanded.updatedCollectionIds, <int>[collectionId]);
    expect(
      (await db.getMediaCollectionById(collectionId))!.orderUpdatedAt,
      0,
      reason: '新增分集触发的自动重排不得 bump 手动序时钟',
    );

    // E00/E01/E02 全部暂缺，本轮只发现 E03：仍按作品身份加入旧合集，旧成员不删。
    await addVideo(
      uid: 'show-03',
      path: '/library/Show S01E03.mkv',
      sourceId: sourceId,
    );
    await coordinator.groupPaths(
      videoPaths: <String>['/library/Show S01E03.mkv'],
      createdVideoPaths: <String>['/library/Show S01E03.mkv'],
      sourceId: sourceId,
    );

    expect(
      (await db.getCollectionItems(
        collectionId,
      )).map((MediaCollectionItemRow item) => item.entryKey),
      <String>['show-00', 'show-01', 'show-02', 'show-03'],
    );
    expect(await repository.listAll(), hasLength(4));
    expect(await db.getAllMediaCollections(), hasLength(1));
  });

  // 刮削按 AniDB 作品把同一文件名系列拆成多个播放列表（Shoko 多 series）后，
  // 重扫不得按 overlap 把它们并回去；已在别的播放列表里的文件不再重新归组。
  test('已归属别的播放列表的文件重扫时不被并回同名系列合集', () async {
    final int sourceId = await addSource('/library');
    for (final ({String uid, String path}) item
        in <({String uid, String path})>[
          (uid: 'show-01', path: '/library/Show S01E01.mkv'),
          (uid: 'show-02', path: '/library/Show S01E02.mkv'),
          (uid: 'show-14', path: '/library/Show S01E14.mkv'),
        ]) {
      await addVideo(uid: item.uid, path: item.path, sourceId: sourceId);
    }
    // 模拟拆分结果：两个按 AniDB 作品命名的播放列表，原「Show」合集已删。
    final int first = await db.createMediaCollection(
      'Show Part 1',
      collectionType: 'playlist',
    );
    await db.addToCollection(first, MediaKind.video, 'show-01');
    await db.addToCollection(first, MediaKind.video, 'show-02');
    final int second = await db.createMediaCollection(
      'Show Part 2',
      collectionType: 'playlist',
    );
    await db.addToCollection(second, MediaKind.video, 'show-14');

    final VideoFolderGroupSummary rescan = await coordinator.groupPaths(
      videoPaths: <String>[
        '/library/Show S01E01.mkv',
        '/library/Show S01E02.mkv',
        '/library/Show S01E14.mkv',
      ],
      sourceId: sourceId,
    );
    expect(rescan.createdCollectionIds, isEmpty, reason: '不重建「Show」');
    expect(rescan.updatedCollectionIds, isEmpty, reason: '不把 E14 并进 Part 1');
    expect(
      (await db.getCollectionItems(
        first,
      )).map((MediaCollectionItemRow i) => i.entryKey),
      <String>['show-01', 'show-02'],
    );
    expect(
      (await db.getCollectionItems(
        second,
      )).map((MediaCollectionItemRow i) => i.entryKey),
      <String>['show-14'],
    );
    expect(await db.getAllMediaCollections(), hasLength(2));
  });

  // BUG-2835：VCB BD 包的 `CDs/` 里十几张专辑、一百多首 flac。按系列名归组时
  // 曲目名（`24. 悲愴.flac`）没有系列名 → 一首一个散片，全部平铺进「全部视频」。
  group('BUG-2835 纯音频按专辑目录成辑', () {
    const String root = '/anime/Mushoku Tensei S2';
    const String albumA =
        '$root/CDs/[230927] TVアニメ「無職転生Ⅱ」オリジナル・サウンドトラック [24bit_48kHz] (flac)';
    const String albumB = '$root/CDs/[230712] 聖域 (flac+webp)';
    final List<String> tracks = <String>[
      '$albumA/01. 異世界の朝.flac',
      '$albumA/24. 悲愴.flac',
      '$albumB/01. 聖域.flac',
      '$albumB/02. 聖域 (Instrumental).flac',
    ];
    final List<String> episodes = <String>[
      '$root/[VCB-Studio] Mushoku Tensei S2 [01][Ma10p_1080p][x265_flac].mkv',
      '$root/[VCB-Studio] Mushoku Tensei S2 [02][Ma10p_1080p][x265_flac].mkv',
    ];

    Future<int> seed() async {
      final int sourceId = await addSource(root);
      int i = 0;
      for (final String path in <String>[...tracks, ...episodes]) {
        await addVideo(uid: 'v${i++}', path: path, sourceId: sourceId);
      }
      return sourceId;
    }

    Future<Map<String, List<String>>> membersByName() async {
      return <String, List<String>>{
        for (final MediaCollectionRow c in await db.getAllMediaCollections())
          c.name: <String>[
            for (final MediaCollectionItemRow item
                in await db.getCollectionItems(c.id))
              item.entryKey,
          ],
      };
    }

    test('作品模式：一张专辑一个目录合集，正片照旧按系列归组', () async {
      final int sourceId = await seed();
      final VideoFolderGroupSummary first = await coordinator.groupPaths(
        videoPaths: <String>[...tracks, ...episodes],
        sourceId: sourceId,
      );
      expect(first.createdCollectionIds, hasLength(3));
      final Map<String, List<String>> byName = await membersByName();
      expect(byName['TVアニメ「無職転生Ⅱ」オリジナル・サウンドトラック'], <String>[
        'v0',
        'v1',
      ], reason: '剥掉发售日前缀与结尾规格标签；同专辑曲目进同一个合集');
      expect(byName['聖域'], <String>['v2', 'v3']);
      expect(
        byName.values.where(
          (List<String> m) => m.contains('v4') && m.contains('v5'),
        ),
        hasLength(1),
        reason: '正片仍走系列归组，且不与任何专辑混在一起',
      );
      for (final MediaCollectionRow c in await db.getAllMediaCollections()) {
        if (c.name == '聖域') {
          expect(c.collectionType, 'collection');
          expect(c.sourceFolderPath, rootRegistry.toStored(albumB));
        }
      }
      final VideoFolderGroupSummary rescan = await coordinator.groupPaths(
        videoPaths: <String>[...episodes, ...tracks].reversed.toList(),
        sourceId: sourceId,
      );
      expect(rescan.createdCollectionIds, isEmpty, reason: '重扫幂等');
      expect(rescan.updatedCollectionIds, isEmpty);
      expect(
        applyVideoFolderCollectionPolicy(
          primary: await db.getPrimaryCollectionIdByEntry(),
          collections: await db.getAllMediaCollections(),
          items: await db.getAllCollectionItems(),
          books: await db.allVideoBooks(),
          sources: await db.getMediaSourcesByKind('video'),
        ).keys,
        containsAll(<String>['video|v0', 'video|v1', 'video|v2', 'video|v3']),
        reason: '作品模式下专辑合集也必须是曲目的主归属，否则系列墙上仍是散片',
      );
    });

    test('目录模式：专辑不被并进 CDs 这一级目录合集', () async {
      final int sourceId = await seed();
      await coordinator.groupPaths(
        videoPaths: <String>[...tracks, ...episodes],
        sourceId: sourceId,
        groupingMode: 'folder',
        sourceRoot: root,
      );
      final Map<String, List<String>> byName = await membersByName();
      expect(byName['聖域'], <String>['v2', 'v3']);
      expect(
        byName.containsKey('CDs'),
        isFalse,
        reason: '一级目录口径会把所有专辑糊成一个「CDs」合集',
      );
      expect(
        byName.values.expand((List<String> m) => m),
        containsAll(<String>['v4', 'v5']),
        reason: '正片照旧进根目录合集',
      );
    });

    test('存量库：曲目早已在一级目录大合集里，主归属仍是专辑合集', () async {
      final int sourceId = await seed();
      await (db.update(
        db.mediaSources,
      )..where((tbl) => tbl.id.equals(sourceId))).write(
        const MediaSourcesCompanion(videoGroupingMode: Value('folder')),
      );
      // 修复前的目录模式产物：整个 `CDs` 一个合集（id 更小、先被遍历到）。
      final int legacy = await db.createMediaCollection(
        'CDs',
        collectionType: 'collection',
      );
      await (db.update(
        db.mediaCollections,
      )..where((tbl) => tbl.id.equals(legacy))).write(
        MediaCollectionsCompanion(
          sourceFolderPath: Value<StoredPath?>(
            rootRegistry.toStoredNullable('$root/CDs'),
          ),
        ),
      );
      for (final String uid in <String>['v0', 'v1', 'v2', 'v3']) {
        await db.addToCollection(legacy, MediaKind.video, uid);
      }

      await coordinator.groupPaths(
        videoPaths: <String>[...tracks, ...episodes],
        sourceId: sourceId,
        groupingMode: 'folder',
        sourceRoot: root,
      );
      final Map<String, int> primary = applyVideoFolderCollectionPolicy(
        primary: await db.getPrimaryCollectionIdByEntry(),
        collections: await db.getAllMediaCollections(),
        items: await db.getAllCollectionItems(),
        books: await db.allVideoBooks(),
        sources: await db.getMediaSourcesByKind('video'),
      );
      final MediaCollectionRow album = (await db.getAllMediaCollections())
          .singleWhere((MediaCollectionRow c) => c.name == '聖域');
      expect(
        primary['video|v2'],
        album.id,
        reason: '重扫只补不删，旧大合集仍含曲目——主归属不能取决于遍历先后',
      );
      expect(primary['video|v3'], album.id);
      expect(
        await db.getCollectionItems(legacy),
        hasLength(4),
        reason: '不动用户既有合集的成员',
      );
    });

    test('专辑名清洗：只剥首尾修饰，剥空退回原名', () async {
      expect(audioAlbumDisplayName('[230712] 聖域 (flac+webp)'), '聖域');
      expect(
        audioAlbumDisplayName('(20231025) Album [24bit_96kHz] [FLAC]'),
        'Album',
      );
      expect(
        audioAlbumDisplayName('Disc (Bonus) Mix'),
        'Disc (Bonus) Mix',
        reason: '中间的括号是名字的一部分',
      );
      expect(audioAlbumDisplayName('[FLAC]'), '[FLAC]');
      expect(
        audioAlbumDisplayName('Album (Disc 1) [FLAC]'),
        'Album (Disc 1)',
        reason: '分碟信息是名字的一部分，剥掉会让两张碟撞名',
      );
      expect(
        audioAlbumDisplayName('Symphony (Live) (24bit_96kHz)'),
        'Symphony (Live)',
      );
      expect(
        videoAudioAlbumFolderPath(r'D:\Anime\CDs\Album\01.flac'),
        'd:/anime/cds/album',
      );
    });
  });

  test('全新单片保持独立，不强制创建合集', () async {
    final int sourceId = await addSource('/movies');
    await addVideo(
      uid: 'movie',
      path: '/movies/Standalone Movie.mkv',
      sourceId: sourceId,
    );

    final VideoFolderGroupSummary summary = await coordinator.groupPaths(
      videoPaths: <String>['/movies/Standalone Movie.mkv'],
      createdVideoPaths: <String>['/movies/Standalone Movie.mkv'],
      sourceId: sourceId,
    );

    expect(summary.createdVideoUids, <String>['movie']);
    expect(summary.createdCollectionIds, isEmpty);
    expect(await db.getAllMediaCollections(), isEmpty);
  });

  group('BUG-4362 按文件夹改按作品后系列页散成每集（反馈 YUH015QaF2）', () {
    Future<Map<String, int>> folded() async => applyVideoFolderCollectionPolicy(
      primary: await db.getPrimaryCollectionIdByEntry(),
      collections: await db.getAllMediaCollections(),
      items: await db.getAllCollectionItems(),
      books: await db.allVideoBooks(),
      sources: await db.getMediaSourcesByKind('video'),
    );

    // 常见发布命名：中文剧名 + SxxEyy + 画质标签，整季放在剧名目录里。
    const List<String> episodes = <String>[
      '/tv/白莲花度假村/白莲花度假村.S01E01.2021.1080p.WEB-DL.mkv',
      '/tv/白莲花度假村/白莲花度假村.S01E02.2021.1080p.WEB-DL.mkv',
      '/tv/白莲花度假村/白莲花度假村.S01E03.2021.1080p.WEB-DL.mkv',
      '/tv/白莲花度假村/白莲花度假村.S01E04.2021.1080p.WEB-DL.mkv',
      '/tv/白莲花度假村/白莲花度假村.S01E05.2021.1080p.WEB-DL.mkv',
      '/tv/白莲花度假村/白莲花度假村.S01E06.2021.1080p.WEB-DL.mkv',
    ];

    test('复现命名按文件名解析为同一部作品', () {
      final List<VideoGroup> groups = groupVideosIntoPlaylists(episodes);
      expect(groups, hasLength(1));
      expect(groups.single.series, '白莲花度假村');
      expect(groups.single.episodes, hasLength(episodes.length));
    });

    test('只改模式不归组：每集一张散卡、每集一部刮削作品；按作品重扫后折回一部', () async {
      final int sourceId = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'TV',
          mediaKind: 'video',
          rootPath: '/tv',
          createdAt: 1000,
          videoGroupingMode: const Value('folder'),
        ),
      );
      for (int i = 0; i < episodes.length; i++) {
        await addVideo(uid: 'wl-$i', path: episodes[i], sourceId: sourceId);
      }
      await coordinator.groupPaths(
        videoPaths: episodes,
        sourceId: sourceId,
        groupingMode: 'folder',
        sourceRoot: '/tv',
      );
      final Map<String, int> folderFold = await folded();
      final Set<int> folderIds = <int>{
        for (int i = 0; i < episodes.length; i++) folderFold['video|wl-$i']!,
      };
      expect(folderIds, hasLength(1), reason: '文件夹模式：整部剧折成一张目录合集卡');

      // 来源设置里只把模式改成「按作品」（修复前保存设置只做这一步）。
      await (db.update(
        db.mediaSources,
      )..where((tbl) => tbl.id.equals(sourceId))).write(
        const MediaSourcesCompanion(videoGroupingMode: Value('series')),
      );
      final Map<String, int> scattered = await folded();
      expect(
        <String>[
          for (int i = 0; i < episodes.length; i++)
            if (scattered.containsKey('video|wl-$i')) 'wl-$i',
        ],
        isEmpty,
        reason: '按作品模式不再折进目录合集；没跟着归组时每集都是散卡——这就是反馈的现象',
      );
      expect(
        await VideoSourceWorkPlanner(
          db,
        ).plan((await db.getMediaSourceById(sourceId))!),
        hasLength(episodes.length),
        reason: '没跟着归组时刮削把每一集当一部作品去识别',
      );

      // 修复：模式变了立即走按作品的扫描归组（来源页 applyVideoGroupingMode → 重扫）。
      final VideoFolderGroupSummary regrouped = await coordinator.groupPaths(
        videoPaths: episodes,
        sourceId: sourceId,
        groupingMode: 'series',
        sourceRoot: '/tv',
      );
      expect(regrouped.createdCollectionIds, hasLength(1));
      final int playlistId = regrouped.createdCollectionIds.single;
      expect(
        (await db.getMediaCollectionById(playlistId))!.collectionType,
        'playlist',
      );
      final Map<String, int> seriesFold = await folded();
      for (int i = 0; i < episodes.length; i++) {
        expect(seriesFold['video|wl-$i'], playlistId);
      }
      final List<VideoSourceScrapeWork> works = await VideoSourceWorkPlanner(
        db,
      ).plan((await db.getMediaSourceById(sourceId))!);
      expect(works, hasLength(1), reason: '整部剧作为一部作品刮削');
      expect(works.single.members, hasLength(episodes.length));
      expect(works.single.collection?.id, playlistId);
    });

    test('「整理文件名」改名后重扫，成员仍在原作品合集、不新建合集', () async {
      final String root = p.join(Directory.systemTemp.path, 'bug4323_tv');
      final int sourceId = await addSource(root);
      final List<String> oldPaths = <String>[
        for (int i = 1; i <= 3; i++)
          p.join(root, '白莲花度假村', '白莲花度假村.S01E0$i.1080p.mkv'),
      ];
      for (int i = 0; i < oldPaths.length; i++) {
        await addVideo(uid: 'wl-$i', path: oldPaths[i], sourceId: sourceId);
      }
      final VideoFolderGroupSummary first = await coordinator.groupPaths(
        videoPaths: oldPaths,
        sourceId: sourceId,
        sourceRoot: root,
      );
      final int playlistId = first.createdCollectionIds.single;

      // 整理文件名：`标题 (年份)/Season 01/标题 (年份) - S01E0N.ext`，库内路径一处迁移。
      await repository.applyMediaFileMoves(
        moved: MovedMediaFiles(<String, String>{
          for (int i = 0; i < oldPaths.length; i++)
            oldPaths[i]: p.join(
              root,
              '白莲花度假村 (2021)',
              'Season 01',
              '白莲花度假村 (2021) - S01E0${i + 1}.mkv',
            ),
        }),
      );
      final List<String> newPaths = <String>[
        for (final VideoBookRow row in await repository.listAll())
          rootRegistry.localPathOrEmpty(row.videoPath),
      ];
      expect(newPaths, everyElement(contains('Season 01')));

      final VideoFolderGroupSummary rescan = await coordinator.groupPaths(
        videoPaths: newPaths,
        sourceId: sourceId,
        sourceRoot: root,
      );
      expect(rescan.createdCollectionIds, isEmpty, reason: '改名不得另起一个合集');
      expect(await db.getAllMediaCollections(), hasLength(1));
      expect(
        (await db.getCollectionItems(
          playlistId,
        )).map((MediaCollectionItemRow item) => item.entryKey).toSet(),
        <String>{'wl-0', 'wl-1', 'wl-2'},
      );
      final Map<String, int> fold = await folded();
      for (int i = 0; i < oldPaths.length; i++) {
        expect(fold['video|wl-$i'], playlistId);
      }
    });
  });

  test('从系列合集里移出的成员，重扫不按文件名并回去；恢复自动分组才并回', () async {
    final int sourceId = await addSource('/anime');
    final List<String> paths = <String>[
      '/anime/Show/Show - S01E01.mkv',
      '/anime/Show/Show - S01E02.mkv',
      '/anime/Show/Show - S00E01.mkv',
    ];
    for (int i = 0; i < paths.length; i++) {
      await addVideo(uid: 'v$i', path: paths[i], sourceId: sourceId);
    }
    final VideoFolderGroupSummary first = await coordinator.groupPaths(
      videoPaths: paths,
      sourceId: sourceId,
    );
    final int collectionId = first.createdCollectionIds.single;
    Future<Set<String>> members() async => <String>{
      for (final MediaCollectionItemRow item in await db.getCollectionItems(
        collectionId,
      ))
        item.entryKey,
    };
    expect(await members(), <String>{'v0', 'v1', 'v2'});

    // 「S00E01」其实是一部电影：从这部剧里拆出去（自动路径，不接手合集）。
    await db.removeFromCollectionRaw(
      collectionId,
      MediaKind.video.dbValue,
      'v2',
      userIntent: false,
    );
    final VideoFolderGroupSummary rescan = await coordinator.groupPaths(
      videoPaths: paths,
      sourceId: sourceId,
    );
    expect(rescan.updatedCollectionIds, isEmpty);
    expect(await members(), <String>{'v0', 'v1'});
    final SourceLibraryRow source = (await db.getMediaSourceById(sourceId))!;
    expect(
      (await VideoSourceWorkPlanner(
        db,
      ).plan(source)).map((VideoSourceScrapeWork w) => w.stableKey).toSet(),
      <String>{'collection:$collectionId', 'book:v2'},
    );

    await coordinator.groupPaths(
      videoPaths: paths,
      sourceId: sourceId,
      restoreDissolvedGroups: true,
    );
    expect(await members(), <String>{'v0', 'v1', 'v2'});
  });
}
