import 'package:drift/drift.dart'
    show Value, OrderingTerm, BooleanExpressionOperators;
import 'package:fushi_engine/foundation/isolating_commit.dart';
import 'package:fushi_engine/media/media_extensions.dart'
    show isAudioOnlyMediaPath;
import 'package:fushi_engine/media/video/external_video.dart'
    show normalizeVideoPath;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_filename_parser.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

/// 一次文件夹视频分组的可核对结果。
typedef VideoFolderGroupSummary = ({
  List<String> createdVideoUids,
  List<String> reusedVideoUids,
  List<int> createdCollectionIds,
  List<int> updatedCollectionIds,
});

/// 把已经入库的视频路径整理成「作品合集 → 独立分集」。
///
/// 文件发现、字幕解析、封面抽取仍由调用方负责；本类只拥有来源回填、作品/分集归组
/// 与自然顺序这一条数据职责。来源扫描和兼容导入入口因此能共用同一套文件名解析、
/// 合集复用与保守重扫规则，而不复制媒体 IO。
class VideoFolderGroupCoordinator {
  const VideoFolderGroupCoordinator({
    required FushiDatabase database,
    required VideoBookRepository repository,
  }) : _database = database,
       _repository = repository;

  final FushiDatabase _database;
  final VideoBookRepository _repository;

  /// 按现有 [groupVideosIntoPlaylists] 规则归组 [videoPaths]。
  ///
  /// [createdVideoPaths] 是调用方在同一批逐文件入库时真新建的路径，只用于形成准确
  /// 摘要；归组本身始终以数据库中的路径为准。
  ///
  /// - 全新单片不创建合集；命中旧 playlist 的单集重扫会补入旧合集；
  /// - 多集优先复用成员重叠或同作品的 playlist 合集；
  /// - 重扫只补成员并按全集自然顺序整理，不移除本轮未发现的旧成员；
  /// - [sourceId] 非空时，只把尚无来源的复用视频归到当前来源。
  /// - [restoreDissolvedGroups] 为 true 时不再尊重「用户解散过」的墓碑（BUG-1739
  ///   那道门），按规则把散开的成员重新归组；新建合集经 `createMediaCollection`
  ///   清掉同名墓碑、成员经 `addToCollection` 清成员墓碑。只给用户显式的「恢复
  ///   自动分组」用（BUG-3654），普通重扫一律 false。
  Future<VideoFolderGroupSummary> groupPaths({
    required List<String> videoPaths,
    List<String> createdVideoPaths = const <String>[],
    int? sourceId,
    String groupingMode = 'series',
    String? sourceRoot,
    bool restoreDissolvedGroups = false,
  }) async {
    final Map<String, String> uniquePaths = <String, String>{};
    for (final String path in videoPaths) {
      uniquePaths.putIfAbsent(normalizeVideoPath(path), () => path);
    }
    final List<String> paths = <String>[
      for (final String key in uniquePaths.keys.toList()..sort())
        uniquePaths[key]!,
    ];
    if (paths.isEmpty) return _emptySummary;

    final Set<String> createdPathKeys = createdVideoPaths
        .map(normalizeVideoPath)
        .toSet();
    List<VideoBookRow> books = await _repository.listAll();
    Map<String, VideoBookRow> booksByPath = <String, VideoBookRow>{
      for (final VideoBookRow row in books)
        normalizeVideoPath(rootRegistry.localPathOrEmpty(row.videoPath)): row,
    };
    final List<String> createdVideoUids = <String>[];
    final List<String> reusedVideoUids = <String>[];
    final List<String> unowned = <String>[];
    final List<String> regrouped = <String>[];
    for (final String path in paths) {
      final VideoBookRow? row = booksByPath[normalizeVideoPath(path)];
      if (row == null) continue;
      if (createdPathKeys.contains(normalizeVideoPath(path))) {
        createdVideoUids.add(row.bookUid);
      } else {
        reusedVideoUids.add(row.bookUid);
      }
      if (sourceId != null && row.sourceId == null) {
        unowned.add(row.bookUid);
      }
      // 一次性导入随后会删除临时来源，组织选择不能随 sourceId 一起丢失。
      if (row.videoGroupingMode != groupingMode) {
        regrouped.add(row.bookUid);
      }
    }
    if (sourceId != null) {
      await _repository.assignSourcesIfNull(unowned, sourceId);
    }
    await _database.setVideoBooksGroupingMode(regrouped, groupingMode);

    // 真回填了来源 / 组织方式才重读，让候选合集的来源判定与数据库一致；没写库时
    // 上面那份就是当前内容，不再整表读第二遍。
    if (unowned.isNotEmpty || regrouped.isNotEmpty) {
      books = await _repository.listAll();
      booksByPath = <String, VideoBookRow>{
        for (final VideoBookRow row in books)
          normalizeVideoPath(rootRegistry.localPathOrEmpty(row.videoPath)): row,
      };
    }
    final Map<String, VideoBookRow> booksByUid = <String, VideoBookRow>{
      for (final VideoBookRow row in books) row.bookUid: row,
    };

    final List<MediaCollectionRow> collections = await _database
        .getAllMediaCollections();
    final Map<int, List<MediaCollectionItemRow>> itemsByCollection =
        <int, List<MediaCollectionItemRow>>{};
    for (final MediaCollectionItemRow item
        in await _database.getAllCollectionItems()) {
      itemsByCollection
          .putIfAbsent(item.collectionId, () => <MediaCollectionItemRow>[])
          .add(item);
    }

    final List<int> createdCollectionIds = <int>[];
    final List<int> updatedCollectionIds = <int>[];
    if (groupingMode == 'folder' &&
        (sourceRoot == null || sourceRoot.isEmpty)) {
      throw ContractError('Folder grouping requires a source root');
    }
    // BUG-2835：纯音频按**所在目录**成辑（一张专辑一个合集），与分组模式无关。
    // 曲目文件名没有系列名（`24. 悲愴.flac`），交给按系列名归组只会一首一个散片；
    // 交给目录模式又会把 `CDs/` 下十几张专辑糊成一个合集。专辑目录才是曲目的
    // 天然归属单位。
    final List<String> audioPaths = <String>[
      for (final String path in paths)
        if (isAudioOnlyMediaPath(path)) path,
    ];
    final List<String> visualPaths = <String>[
      for (final String path in paths)
        if (!isAudioOnlyMediaPath(path)) path,
    ];
    await _groupIntoFolderCollections(
      folders: _bucketByFolder(
        audioPaths,
        booksByPath,
        keyOf: videoAudioAlbumFolderPath,
        displayOf: _audioAlbumDisplayPath,
      ),
      nameOf: (String displayPath) =>
          audioAlbumDisplayName(p.posix.basename(displayPath)),
      collections: collections,
      createdCollectionIds: createdCollectionIds,
      updatedCollectionIds: updatedCollectionIds,
      restoreDissolvedGroups: restoreDissolvedGroups,
    );
    if (groupingMode == 'folder') {
      final String root = sourceRoot!;
      await _groupIntoFolderCollections(
        folders: _bucketByFolder(
          visualPaths,
          booksByPath,
          keyOf: (String path) => videoSourceFolderPath(path, root),
          displayOf: (String path) => _videoSourceFolderDisplayPath(path, root),
        ),
        nameOf: p.posix.basename,
        collections: collections,
        createdCollectionIds: createdCollectionIds,
        updatedCollectionIds: updatedCollectionIds,
        restoreDissolvedGroups: restoreDissolvedGroups,
      );
      return (
        createdVideoUids: List<String>.unmodifiable(createdVideoUids),
        reusedVideoUids: List<String>.unmodifiable(reusedVideoUids),
        createdCollectionIds: List<int>.unmodifiable(createdCollectionIds),
        updatedCollectionIds: List<int>.unmodifiable(updatedCollectionIds),
      );
    }
    // 已经躺在某个播放列表里的文件不再按文件名重新归组：刮削按 AniDB 作品把
    // 「同一文件名系列、不同作品」拆成多个合集后（Shoko 多 series），重扫若再按
    // overlap 最多的候选把它们并回去，拆分就被撤销；用户手动拆的合集同理。
    final Set<String> alreadyInPlaylist = <String>{
      for (final MediaCollectionRow collection in collections)
        if (collection.collectionType == 'playlist')
          for (final MediaCollectionItemRow item
              in itemsByCollection[collection.id] ??
                  const <MediaCollectionItemRow>[])
            if (item.mediaType == MediaKind.video.dbValue) item.entryKey,
    };
    final List<({VideoGroup group, List<VideoBookRow> rows})> loose =
        <({VideoGroup group, List<VideoBookRow> rows})>[
          for (final VideoGroup group in groupVideosIntoPlaylists(visualPaths))
            if (<VideoBookRow>[
                  for (final VideoEpisode episode in group.episodes)
                    if (booksByPath[normalizeVideoPath(episode.path)]
                        case final VideoBookRow row
                        when !alreadyInPlaylist.contains(row.bookUid))
                      row,
                ]
                case final List<VideoBookRow> rows when rows.isNotEmpty)
              (group: group, rows: rows),
        ];
    // 只在真有散行要归组时才解析已有成员：重扫一个全部归好组的来源不付这笔钱。
    late final _PlaylistSeriesIndex index = _PlaylistSeriesIndex(
      collections: collections,
      itemsByCollection: itemsByCollection,
      booksByUid: booksByUid,
      joining: loose.expand((item) => item.rows),
    );
    // 单片没有合集可进、本批也不会新建同系列的合集：没有要写的，不为它开事务。
    final Set<String> creatable = <String>{
      for (final (:group, rows: _) in loose)
        if (group.isPlaylist) _seriesKey(group.series),
    };
    loose.removeWhere((({VideoGroup group, List<VideoBookRow> rows}) e) {
      final String key = _seriesKey(e.group.series);
      return !creatable.contains(key) &&
          index.collectionsFor(key, includeExactName: sourceId != null).isEmpty;
    });
    Future<void> groupOne(
      ({VideoGroup group, List<VideoBookRow> rows}) item,
    ) async {
      final (:VideoGroup group, rows: List<VideoBookRow> groupRows) = item;
      final String seriesKey = _seriesKey(group.series);
      // 不看「组内条目已在这个合集里」：组行已排除躺在任何播放列表里的（上面的
      // alreadyInPlaylist），各组之间按路径分桶也不相交。
      final List<_CollectionCandidate> candidates = <_CollectionCandidate>[
        for (final MediaCollectionRow collection in index.collectionsFor(
          seriesKey,
          includeExactName: group.isPlaylist || sourceId != null,
        ))
          _CollectionCandidate(
            collection: collection,
            sameSourceSeriesMembers: index.sameSourceSeriesMembers(
              collection.id,
              seriesKey,
              sourceId,
            ),
            sameSeriesMembers: index.sameSeriesMembers(
              collection.id,
              seriesKey,
            ),
            exactName: _seriesKey(collection.name) == seriesKey,
          ),
      ];
      candidates.sort(_compareCandidates);

      MediaCollectionRow? collection = candidates.isEmpty
          ? null
          : candidates.first.collection;
      if (collection == null && !group.isPlaylist) return;
      bool createdCollection = false;
      if (collection == null) {
        final MediaCollectionRow? natural = await _database
            .getMediaCollectionByNaturalKey(group.series, 'playlist');
        if (natural != null) {
          collection = natural;
        } else {
          // BUG-1739：用户删过的同名 playlist 合集不由重扫复活。没有这道门，
          // 「删除合集（保留条目）」会在成员文件仍在来源目录时被下一次扫描按
          // 自然键原样重建（createMediaCollection 还会清墓碑），删除永远不生效。
          // 成员视频本身照常入库/保留，只是不再被自动归组。
          if (!restoreDissolvedGroups &&
              await _database.hasCollectionDeletionTombstone(
                group.series,
                'playlist',
              )) {
            return;
          }
          // 成员全被用户移出过（合集已移空自删，只剩成员墓碑）就不建：先建行再逐个
          // 跳过会留下一行空的规则合集（BUG-5715 复审，与书系列归组器同一判据）。
          if (!restoreDissolvedGroups) {
            final Set<String> removed = await _removedFolderMembers(
              group.series,
              'playlist',
            );
            if (groupRows.every(
              (VideoBookRow row) => removed.contains(row.bookUid),
            )) {
              return;
            }
          }
          final int id = await _database.createMediaCollection(
            group.series,
            collectionType: 'playlist',
            // v124（AI 整理库 spec §6）：规则建的合集归整理器管。
            origin: CollectionOrigin.rule,
            organizeKey: titleOrganizeKey(
              CollectionShelfDomain.video.name,
              group.series,
            ),
          );
          collection = (await _database.getMediaCollectionById(id))!;
          createdCollection = true;
          createdCollectionIds.add(id);
        }
        index.addCollection(collection);
        itemsByCollection.putIfAbsent(
          collection.id,
          () => <MediaCollectionItemRow>[],
        );
      }

      List<MediaCollectionItemRow> current =
          itemsByCollection[collection.id] ?? <MediaCollectionItemRow>[];
      final Set<String> currentVideoUids = current
          .where(
            (MediaCollectionItemRow item) =>
                item.mediaType == MediaKind.video.dbValue,
          )
          .map((MediaCollectionItemRow item) => item.entryKey)
          .toSet();
      // 用户 / AI 从这个合集里移出过的成员不由重扫按文件名并回去（目录合集早有
      // 这道门；系列合集缺它时，把错挂在某部剧下的电影拆出去，下一次扫描就又被
      // 文件名里的系列名拉回来，`addToCollection` 还会顺手清掉墓碑）。刚新建的
      // 合集同样要过：`createMediaCollection` 只清合集级删除墓碑、不清成员墓碑，
      // 移空自删后重建的同名合集仍带着用户的移出知识。显式「恢复自动分组」照旧越过。
      final Set<String> removedMembers = restoreDissolvedGroups
          ? const <String>{}
          : await _removedFolderMembers(
              collection.name,
              collection.collectionType,
            );
      final List<CollectionMemberAddition> joining = <CollectionMemberAddition>[
        for (final VideoBookRow row in groupRows)
          if (!removedMembers.contains(row.bookUid) &&
              currentVideoUids.add(row.bookUid))
            CollectionMemberAddition.of(MediaKind.video, row.bookUid),
      ];
      await _database.addAllToCollection(
        collection.id,
        joining,
        userIntent: false,
      );
      bool changed = joining.isNotEmpty;

      current = await _database.getCollectionItems(collection.id);
      index.replaceMembers(collection.id, current);
      final List<MediaCollectionItemRow> currentVideos = current
          .where(
            (MediaCollectionItemRow item) =>
                item.mediaType == MediaKind.video.dbValue,
          )
          .toList();
      final List<MediaCollectionItemRow> orderedVideos =
          List<MediaCollectionItemRow>.of(currentVideos)..sort(
            (MediaCollectionItemRow a, MediaCollectionItemRow b) =>
                _compareVideoMembers(a, b, booksByUid, index.nameOf),
          );
      final bool orderChanged = !_sameMemberOrder(currentVideos, orderedVideos);
      if (orderChanged) {
        await _database.reorderCollectionItemsAutomatically(
          collection.id,
          <CollectionMemberKey>[
            for (final MediaCollectionItemRow item in orderedVideos)
              (mediaType: item.mediaType, entryKey: item.entryKey),
          ],
        );
        changed = true;
        current = await _database.getCollectionItems(collection.id);
      }
      itemsByCollection[collection.id] = current;
      if (!createdCollection && changed) {
        updatedCollectionIds.add(collection.id);
      }
    }

    await writeInBlocks(_database, loose, groupOne);

    return (
      createdVideoUids: List<String>.unmodifiable(createdVideoUids),
      reusedVideoUids: List<String>.unmodifiable(reusedVideoUids),
      createdCollectionIds: List<int>.unmodifiable(createdCollectionIds),
      updatedCollectionIds: List<int>.unmodifiable(updatedCollectionIds),
    );
  }

  /// 按 [folders]（目录键 → 该目录成员 + 展示路径）建 / 补目录合集。
  ///
  /// 目录模式与音频专辑共用：合集身份是 `sourceFolderPath`（目录键），重名时追加
  /// 上一级目录名；用户删过的合集（墓碑）与移出的成员不由重扫复活；只补成员、
  /// 不移除本轮缺席的旧成员。
  Future<void> _groupIntoFolderCollections({
    required ({
      Map<String, List<VideoBookRow>> members,
      Map<String, String> displayPaths,
    })
    folders,
    required String Function(String displayPath) nameOf,
    required List<MediaCollectionRow> collections,
    required List<int> createdCollectionIds,
    required List<int> updatedCollectionIds,
    required bool restoreDissolvedGroups,
  }) async {
    await writeInBlocks(
      _database,
      folders.members.entries.toList(growable: false),
      (MapEntry<String, List<VideoBookRow>> entry) async {
        MediaCollectionRow? collection =
            await (_database.select(_database.mediaCollections)
                  ..where(
                    (tbl) => tbl.sourceFolderPath.equalsValue(
                      rootRegistry.toStored(entry.key),
                    ),
                  )
                  ..orderBy(<OrderingTerm Function(MediaCollections)>[
                    (tbl) => OrderingTerm.asc(tbl.id),
                  ])
                  ..limit(1))
                .getSingleOrNull();
        bool created = false;
        if (collection == null) {
          final String displayPath = folders.displayPaths[entry.key]!;
          final String baseName = nameOf(displayPath);
          String name = baseName;
          int suffix = 1;
          while (await _database.getMediaCollectionByNaturalKey(
                name,
                'collection',
              ) !=
              null) {
            name =
                '$baseName (${p.posix.basename(p.posix.dirname(displayPath))}${suffix == 1 ? '' : ' $suffix'})';
            suffix++;
          }
          if (!restoreDissolvedGroups &&
              await _database.hasCollectionDeletionTombstone(
                name,
                'collection',
              )) {
            return;
          }
          final Set<String> removed = restoreDissolvedGroups
              ? const <String>{}
              : await _removedFolderMembers(name, 'collection');
          if (entry.value.every(
            (VideoBookRow row) => removed.contains(row.bookUid),
          )) {
            return;
          }
          final int id = await _database.createMediaCollection(
            name,
            collectionType: 'collection',
            // v124：目录合集——整理器只把它当并入目标，不合并、不移出成员。
            origin: CollectionOrigin.folder,
          );
          await (_database.update(
            _database.mediaCollections,
          )..where((tbl) => tbl.id.equals(id))).write(
            MediaCollectionsCompanion(
              sourceFolderPath: Value<StoredPath?>(
                rootRegistry.toStoredNullable(entry.key),
              ),
            ),
          );
          collection = (await _database.getMediaCollectionById(id))!;
          collections.add(collection);
          createdCollectionIds.add(id);
          created = true;
        }
        final Set<String> members =
            (await _database.getCollectionItems(collection.id))
                .where(
                  (MediaCollectionItemRow item) =>
                      item.mediaType == MediaKind.video.dbValue,
                )
                .map((MediaCollectionItemRow item) => item.entryKey)
                .toSet();
        // 恢复自动分组新建的目录合集与上面建前检查同一口径越过成员墓碑：只在建前
        // 越过、这里仍按墓碑跳过，会建出缺集甚至空的合集（BUG-3654）。已存在的
        // 合集不是被解散的，用户从里面移出的集照旧尊重。
        final Set<String> removedMembers = created && restoreDissolvedGroups
            ? const <String>{}
            : await _removedFolderMembers(
                collection.name,
                collection.collectionType,
              );
        entry.value.sort(
          (VideoBookRow a, VideoBookRow b) => rootRegistry
              .localPathOrEmpty(a.videoPath)
              .compareTo(rootRegistry.localPathOrEmpty(b.videoPath)),
        );
        final List<CollectionMemberAddition> joining =
            <CollectionMemberAddition>[
              for (final VideoBookRow row in entry.value)
                if (!removedMembers.contains(row.bookUid) &&
                    members.add(row.bookUid))
                  CollectionMemberAddition.of(MediaKind.video, row.bookUid),
            ];
        await _database.addAllToCollection(
          collection.id,
          joining,
          userIntent: false,
        );
        if (!created && joining.isNotEmpty) {
          updatedCollectionIds.add(collection.id);
        }
      },
    );
  }

  Future<Set<String>> _removedFolderMembers(String name, String type) async =>
      (await (_database.select(_database.collectionMemberTombstones)..where(
                (tbl) =>
                    tbl.collectionName.equals(name) &
                    tbl.collectionType.equals(type) &
                    tbl.mediaType.equals(MediaKind.video.dbValue),
              ))
              .get())
          .map((CollectionMemberTombstoneRow row) => row.entryKey)
          .toSet();
}

const VideoFolderGroupSummary _emptySummary = (
  createdVideoUids: <String>[],
  reusedVideoUids: <String>[],
  createdCollectionIds: <int>[],
  updatedCollectionIds: <int>[],
);

class _CollectionCandidate {
  const _CollectionCandidate({
    required this.collection,
    required this.sameSourceSeriesMembers,
    required this.sameSeriesMembers,
    required this.exactName,
  });

  final MediaCollectionRow collection;
  final int sameSourceSeriesMembers;
  final int sameSeriesMembers;
  final bool exactName;
}

/// 播放列表合集按系列的索引：系列键 → 有同系列成员的合集（及成员数）、合集名键 → 合集。
///
/// 一次归组里每个成员的文件名只解析一次（整批跨一次 FFI），各组按系列键查表；
/// 逐组重扫全部成员是「组数 × 成员数」次解析，几百部散片就要几秒。
class _PlaylistSeriesIndex {
  _PlaylistSeriesIndex({
    required List<MediaCollectionRow> collections,
    required Map<int, List<MediaCollectionItemRow>> itemsByCollection,
    required Map<String, VideoBookRow> booksByUid,
    required Iterable<VideoBookRow> joining,
  }) : _booksByUid = booksByUid {
    final Map<int, List<MediaCollectionItemRow>> members =
        <int, List<MediaCollectionItemRow>>{};
    for (final MediaCollectionRow collection in collections) {
      if (collection.collectionType != 'playlist') continue;
      addCollection(collection);
      members[collection.id] =
          itemsByCollection[collection.id] ?? const <MediaCollectionItemRow>[];
    }
    // 待归组的散行进了合集也要按名字比：与已有成员一起整批解析。
    _parse(<String>{
      for (final MediaCollectionItemRow item in members.values.expand(
        (List<MediaCollectionItemRow> e) => e,
      ))
        if (item.mediaType == MediaKind.video.dbValue)
          if (_booksByUid[item.entryKey] case final VideoBookRow row)
            _fileNameOf(row),
      ...joining.map(_fileNameOf),
    });
    members.forEach(replaceMembers);
  }

  final Map<String, VideoBookRow> _booksByUid;

  /// 文件名 → 解析结果；同名文件（不同目录的 `01.mkv`）共用一份。
  final Map<String, VideoNameInfo> _infoByName = <String, VideoNameInfo>{};
  final Map<int, MediaCollectionRow> _collections = <int, MediaCollectionRow>{};
  final Map<String, Set<int>> _idsByName = <String, Set<int>>{};

  /// 系列键 → 合集 id → 该系列在这个合集里的成员来源（每个成员一项）。
  final Map<String, Map<int, List<int?>>> _sourcesBySeries =
      <String, Map<int, List<int?>>>{};
  final Map<int, Set<String>> _seriesByCollection = <int, Set<String>>{};

  static String _fileNameOf(VideoBookRow row) =>
      p.basename(storedPathNamingText(row.videoPath));

  VideoNameInfo nameOf(VideoBookRow row) =>
      _infoByName[_fileNameOf(row)] ??= parseVideoFilename(_fileNameOf(row));

  void _parse(Set<String> names) {
    if (names.isEmpty) return;
    final List<String> ordered = names.toList(growable: false);
    final List<VideoNameInfo> infos = parseVideoFilenames(ordered);
    for (int i = 0; i < ordered.length; i++) {
      _infoByName[ordered[i]] = infos[i];
    }
  }

  void addCollection(MediaCollectionRow collection) {
    _collections[collection.id] = collection;
    _idsByName
        .putIfAbsent(_seriesKey(collection.name), () => <int>{})
        .add(collection.id);
  }

  /// 合集 [collectionId] 的成员现在是 [items]（归组往里加了成员之后调用）。
  void replaceMembers(int collectionId, List<MediaCollectionItemRow> items) {
    for (final String series
        in _seriesByCollection.remove(collectionId) ?? const <String>{}) {
      _sourcesBySeries[series]?.remove(collectionId);
    }
    final Set<String> seriesKeys = <String>{};
    for (final MediaCollectionItemRow item in items) {
      if (item.mediaType != MediaKind.video.dbValue) continue;
      final VideoBookRow? member = _booksByUid[item.entryKey];
      // 本机解析不出路径的成员不参与同系列判定（它的文件名只用来排序）。
      if (member == null ||
          rootRegistry.localPathOrEmpty(member.videoPath).isEmpty) {
        continue;
      }
      final String series = _seriesKey(videoGroupingSeries(nameOf(member)));
      seriesKeys.add(series);
      _sourcesBySeries
          .putIfAbsent(series, () => <int, List<int?>>{})
          .putIfAbsent(collectionId, () => <int?>[])
          .add(member.sourceId);
    }
    _seriesByCollection[collectionId] = seriesKeys;
  }

  /// 有 [seriesKey] 系列成员的合集；[includeExactName] 时再加上名字就是这个系列的。
  Iterable<MediaCollectionRow> collectionsFor(
    String seriesKey, {
    required bool includeExactName,
  }) => <int>{
    ...?_sourcesBySeries[seriesKey]?.keys,
    if (includeExactName) ...?_idsByName[seriesKey],
  }.map((int id) => _collections[id]!);

  int sameSeriesMembers(int collectionId, String seriesKey) =>
      _sourcesBySeries[seriesKey]?[collectionId]?.length ?? 0;

  int sameSourceSeriesMembers(
    int collectionId,
    String seriesKey,
    int? sourceId,
  ) => sourceId == null
      ? 0
      : _sourcesBySeries[seriesKey]?[collectionId]
                ?.where((int? source) => source == sourceId)
                .length ??
            0;
}

int _compareCandidates(_CollectionCandidate a, _CollectionCandidate b) {
  int result = b.sameSourceSeriesMembers.compareTo(a.sameSourceSeriesMembers);
  if (result != 0) return result;
  result = b.sameSeriesMembers.compareTo(a.sameSeriesMembers);
  if (result != 0) return result;
  if (a.exactName != b.exactName) return a.exactName ? -1 : 1;
  return a.collection.id.compareTo(b.collection.id);
}

int _compareVideoMembers(
  MediaCollectionItemRow a,
  MediaCollectionItemRow b,
  Map<String, VideoBookRow> booksByUid,
  VideoNameInfo Function(VideoBookRow row) nameOf,
) {
  final VideoBookRow? aRow = booksByUid[a.entryKey];
  final VideoBookRow? bRow = booksByUid[b.entryKey];
  if (aRow == null || bRow == null) {
    if (aRow == null && bRow != null) return 1;
    if (aRow != null && bRow == null) return -1;
    return a.entryKey.compareTo(b.entryKey);
  }
  final VideoNameInfo aInfo = nameOf(aRow);
  final VideoNameInfo bInfo = nameOf(bRow);
  int result = (aInfo.season ?? 1).compareTo(bInfo.season ?? 1);
  if (result != 0) return result;
  result = (aInfo.episode ?? (1 << 30)).compareTo(bInfo.episode ?? (1 << 30));
  if (result != 0) return result;
  result = aRow.title.toLowerCase().compareTo(bRow.title.toLowerCase());
  if (result != 0) return result;
  result = normalizeVideoPath(rootRegistry.localPathOrEmpty(aRow.videoPath))
      .compareTo(
        normalizeVideoPath(rootRegistry.localPathOrEmpty(bRow.videoPath)),
      );
  if (result != 0) return result;
  return a.entryKey.compareTo(b.entryKey);
}

bool _sameMemberOrder(
  List<MediaCollectionItemRow> a,
  List<MediaCollectionItemRow> b,
) {
  if (a.length != b.length) return false;
  for (int i = 0; i < a.length; i++) {
    if (a[i].mediaType != b[i].mediaType || a[i].entryKey != b[i].entryKey) {
      return false;
    }
  }
  return true;
}

String _seriesKey(String value) => value.trim().toLowerCase();

/// 把 [paths] 按 [keyOf] 分桶到已入库行（未入库的路径跳过）；[displayOf] 给出
/// 每个目录键第一次出现时的展示路径（`/` 分隔、保留大小写）。
({Map<String, List<VideoBookRow>> members, Map<String, String> displayPaths})
_bucketByFolder(
  List<String> paths,
  Map<String, VideoBookRow> booksByPath, {
  required String Function(String path) keyOf,
  required String Function(String path) displayOf,
}) {
  final Map<String, List<VideoBookRow>> members =
      <String, List<VideoBookRow>>{};
  final Map<String, String> displayPaths = <String, String>{};
  for (final String path in paths) {
    final VideoBookRow? row = booksByPath[normalizeVideoPath(path)];
    if (row == null) continue;
    final String key = keyOf(path);
    displayPaths.putIfAbsent(key, () => displayOf(path));
    members.putIfAbsent(key, () => <VideoBookRow>[]).add(row);
  }
  return (members: members, displayPaths: displayPaths);
}

/// 纯音频曲目所属专辑合集的目录键：曲目**所在目录**（BUG-2835）。Windows 路径
/// 按大小写不敏感归一，与 [videoSourceFolderPath] 同口径。
String videoAudioAlbumFolderPath(String audioPath) {
  final String display = _audioAlbumDisplayPath(audioPath);
  return _isWindowsSourcePath(audioPath) ? display.toLowerCase() : display;
}

String _audioAlbumDisplayPath(String audioPath) {
  final p.Context context = p.Context(
    style: _isWindowsSourcePath(audioPath) ? p.Style.windows : p.Style.posix,
  );
  return context.dirname(context.normalize(audioPath)).replaceAll('\\', '/');
}

final RegExp _albumReleaseDatePrefix = RegExp(r'^[\[(]\d{6,8}[\])]\s*');
// 结尾方括号块一律是发布组 / 规格标签；圆括号只在内容是格式 / 规格词时才剥
// ——`(Disc 1)`、`(Live)` 是专辑名的一部分，剥掉会让分碟撞名。
final RegExp _albumTrailingTag = RegExp(
  r'\s*(\[[^\[\]]*\]|\((?=[^()]*(?<![a-z])(?:flac|mp3|aac|alac|wav|ape|dsd|dsf|ogg|opus|m4a|webp|jpe?g|png|tiff?|bmp|cue|log|bk|scans?|hi-?res|\d+\s*bit|\d+(?:\.\d+)?\s*k?hz)(?![a-z]))[^()]*\))\s*$',
  caseSensitive: false,
);

/// 专辑目录名 → 合集显示名：剥掉开头的发售日块（`[230925]`）与结尾的规格
/// 标签（`[24bit_48kHz]`、`(flac+webp)`），剥空了就退回原目录名。
String audioAlbumDisplayName(String folderName) {
  String name = folderName.trim().replaceFirst(_albumReleaseDatePrefix, '');
  while (true) {
    final String next = name.replaceFirst(_albumTrailingTag, '').trim();
    if (next == name || next.isEmpty) break;
    name = next;
  }
  return name.isEmpty ? folderName : name;
}

/// 来源根直属文件放在根合集，深层文件归入第一级子目录。
String videoSourceFolderPath(String videoPath, String sourceRoot) {
  final String display = _videoSourceFolderDisplayPath(videoPath, sourceRoot);
  return _isWindowsSourcePath(sourceRoot) ? display.toLowerCase() : display;
}

bool _isWindowsSourcePath(String path) =>
    RegExp(r'^[a-zA-Z]:[/\\]').hasMatch(path) ||
    path.startsWith(r'\\') ||
    path.startsWith('//');

String _videoSourceFolderDisplayPath(String videoPath, String sourceRoot) {
  final p.Context context = p.Context(
    style: _isWindowsSourcePath(sourceRoot) ? p.Style.windows : p.Style.posix,
  );
  final String root = context.normalize(sourceRoot);
  final String path = context.normalize(videoPath);
  final String relative = context.relative(path, from: root);
  if (relative == '..' ||
      relative.startsWith('../') ||
      relative.startsWith(r'..\') ||
      context.isAbsolute(relative)) {
    throw ArgumentError.value(videoPath, 'videoPath', 'Outside source root');
  }
  final List<String> parts = context.split(relative);
  return (parts.length > 1 ? context.join(root, parts.first) : root).replaceAll(
    '\\',
    '/',
  );
}
