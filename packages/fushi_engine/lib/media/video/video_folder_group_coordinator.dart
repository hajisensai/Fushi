import 'package:drift/drift.dart' show OrderingTerm, TypedResult;
import 'package:fushi_engine/foundation/isolating_commit.dart';
import 'package:fushi_engine/media/media_extensions.dart'
    show isAudioOnlyMediaPath;
import 'package:fushi_engine/media/video/metadata/assigned_directory_seasons.dart';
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
  ///   那道门），按规则把散开的成员重新归组；新建合集经 `createMediaCollections`
  ///   清掉同名墓碑、成员经 `addAllToCollections` 清成员墓碑。只给用户显式的「恢复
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
    final List<String> sortedKeys = uniquePaths.keys.toList()..sort();
    final List<String> paths = <String>[
      for (final String key in sortedKeys) uniquePaths[key]!,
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
    for (final String key in sortedKeys) {
      final VideoBookRow? row = booksByPath[key];
      if (row == null) continue;
      if (createdPathKeys.contains(key)) {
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
    final List<String> audioPaths = <String>[];
    final List<String> visualPaths = <String>[];
    final List<String> visualPathKeys = <String>[];
    for (int i = 0; i < paths.length; i++) {
      final String path = paths[i];
      if (isAudioOnlyMediaPath(path)) {
        audioPaths.add(path);
      } else {
        visualPaths.add(path);
        visualPathKeys.add(sortedKeys[i]);
      }
    }
    await _groupIntoFolderCollections(
      folders: _bucketByFolder(
        audioPaths,
        booksByPath,
        keyOf: videoAudioAlbumFolderPath,
        displayOf: _audioAlbumDisplayPath,
      ),
      nameOf: (String displayPath) =>
          audioAlbumDisplayName(p.posix.basename(displayPath)),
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
    Future<_LibraryPlaylists> loadPlaylists() async => _LibraryPlaylists(
      collections: await _database.getAllMediaCollections(),
      items: await _database.getAllCollectionItems(),
      booksByUid: booksByUid,
    );
    final _LibraryPlaylists known = await loadPlaylists();
    // 已经躺在某个播放列表里的文件不再按文件名重新归组：刮削按 AniDB 作品把
    // 「同一文件名系列、不同作品」拆成多个合集后（Shoko 多 series），重扫若再按
    // overlap 最多的候选把它们并回去，拆分就被撤销；用户手动拆的合集同理。
    final Set<String> alreadyInPlaylist = known.memberUids;
    // 先筛掉已归属播放列表（或未入库）的目录，再做文件名归组：全部已归好组的重扫直接跳过
    // [groupVideosIntoPlaylists]；有散行待归组时保留其所在目录的全部同目录路径，确保
    // 兄弟集合差分定号（BUG-2369）与全量分组同解，其余已归组目录零解析。
    final List<String> groupingPaths = _pathsForPlaylistGrouping(
      visualPaths,
      visualPathKeys: visualPathKeys,
      booksByPath: booksByPath,
      alreadyInPlaylist: alreadyInPlaylist,
    );
    final List<_SeriesRows> loose = groupingPaths.isEmpty
        ? const <_SeriesRows>[]
        : <_SeriesRows>[
            for (final VideoGroup group in groupVideosIntoPlaylists(
              groupingPaths,
            ))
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
    if (loose.isNotEmpty &&
        (known.members.isNotEmpty ||
            loose.any((_SeriesRows e) => e.group.isPlaylist))) {
      _PlaylistSeriesIndex indexOf(_LibraryPlaylists library) =>
          _PlaylistSeriesIndex(
            library,
            joining: loose.expand((_SeriesRows e) => e.rows),
          );
      // 只在真有散行要归组时才解析已有成员：重扫一个全部归好组的来源不付这笔钱。
      _PlaylistSeriesIndex? index = indexOf(known);
      // 单片没有合集可进、本批也不会新建同系列的合集：没有要写的，不为它开事务。
      final Set<String> creatable = <String>{
        for (final _SeriesRows e in loose)
          if (e.group.isPlaylist) _seriesKey(e.group.series),
      };
      loose.removeWhere((_SeriesRows e) {
        final String key = _seriesKey(e.group.series);
        return !creatable.contains(key) &&
            index!
                .candidatesFor(key, includeExactName: sourceId != null)
                .isEmpty;
      });
      final List<({_Playlist playlist, bool changed})?> grouped =
          await commitInBlocks(
            loose,
            commit: (List<_SeriesRows> block) async {
              final _PlaylistSeriesIndex current = index ??= indexOf(
                await loadPlaylists(),
              );
              try {
                return await _database.transaction(
                  () => _groupIntoPlaylists(
                    block,
                    current,
                    booksByUid: booksByUid,
                    sourceId: sourceId,
                    restoreDissolvedGroups: restoreDissolvedGroups,
                  ),
                );
              } catch (_) {
                // 索引里已经记上了这块要写的归属，写却没落库：重来时按库里的重建。
                index = null;
                rethrow;
              }
            },
          );
      final Set<_Playlist> seen = <_Playlist>{};
      for (final ({_Playlist playlist, bool changed})? e in grouped) {
        if (e == null || !e.changed || !seen.add(e.playlist)) continue;
        (e.playlist.createdNow ? createdCollectionIds : updatedCollectionIds)
            .add(e.playlist.id!);
      }
    }

    return (
      createdVideoUids: List<String>.unmodifiable(createdVideoUids),
      reusedVideoUids: List<String>.unmodifiable(reusedVideoUids),
      createdCollectionIds: List<int>.unmodifiable(createdCollectionIds),
      updatedCollectionIds: List<int>.unmodifiable(updatedCollectionIds),
    );
  }

  /// 把 [block] 这些组各自归进一个播放列表合集（复用或新建），返回同序的归属：没归进任何
  /// 合集的为 null。调用方已开事务。
  ///
  /// 先在内存里按组依次定好归属——后面的组看得到前面的组刚归进去的成员——再一次写完：
  /// 语句数与组数、文件数无关。
  Future<List<({_Playlist playlist, bool changed})?>> _groupIntoPlaylists(
    List<_SeriesRows> block,
    _PlaylistSeriesIndex index, {
    required Map<String, VideoBookRow> booksByUid,
    required int? sourceId,
    required bool restoreDissolvedGroups,
  }) async {
    const String type = 'playlist';
    final Set<String> series = <String>{
      for (final _SeriesRows e in block) e.group.series,
    };
    // 建索引之后别的写手刚建的同名合集：认它，不另建。
    final Map<String, MediaCollectionRow> naturals = await _database
        .getMediaCollectionsByName(type, series);
    // 用户 / AI 从合集里移出过的成员不由重扫按文件名并回去（目录合集早有这道门；系列
    // 合集缺它时，把错挂在某部剧下的电影拆出去，下一次扫描就又被文件名里的系列名拉
    // 回来，加成员还会顺手清掉墓碑）。刚新建的合集同样要过：新建只清合集级删除墓碑、
    // 不清成员墓碑，移空自删后重建的同名合集仍带着用户的移出知识。显式「恢复自动
    // 分组」照旧越过。
    final Map<String, CollectionTombstones> tombstones = restoreDissolvedGroups
        ? const <String, CollectionTombstones>{}
        : await _database.getCollectionTombstonesOf(type, <String>{
            ...series,
            for (final _SeriesRows e in block)
              for (final _Playlist c in index.candidatesFor(
                _seriesKey(e.group.series),
                includeExactName: true,
              ))
                c.name,
          });
    bool removed(String collectionName, VideoBookRow row) =>
        tombstones[collectionName]?.removed.contains(_videoKey(row.bookUid)) ??
        false;

    final List<_Playlist?> targets = <_Playlist?>[];
    final Map<_Playlist, List<CollectionMemberAddition>> joining =
        <_Playlist, List<CollectionMemberAddition>>{};
    for (final _SeriesRows e in block) {
      final (:VideoGroup group, rows: List<VideoBookRow> groupRows) = e;
      final String seriesKey = _seriesKey(group.series);
      // 不看「组内条目已在这个合集里」：组行已排除躺在任何播放列表里的
      // （[_LibraryPlaylists.memberUids]），各组之间按路径分桶也不相交。
      _Playlist? playlist = index.bestCandidate(
        seriesKey,
        sourceId: sourceId,
        includeExactName: group.isPlaylist || sourceId != null,
      );
      if (playlist == null) {
        if (!group.isPlaylist) {
          targets.add(null);
          continue;
        }
        if (naturals[group.series] case final MediaCollectionRow row) {
          playlist = index.addExisting(row);
        } else {
          // BUG-1739：用户删过的同名 playlist 合集不由重扫复活。没有这道门，
          // 「删除合集（保留条目）」会在成员文件仍在来源目录时被下一次扫描按
          // 自然键原样重建（新建还会清墓碑），删除永远不生效。成员视频本身照常
          // 入库/保留，只是不再被自动归组。
          //
          // 成员全被用户移出过（合集已移空自删，只剩成员墓碑）也不建：先建行再逐个
          // 跳过会留下一行空的规则合集（BUG-5715 复审，与书系列归组器同一判据）。
          if ((tombstones[group.series]?.deleted ?? false) ||
              groupRows.every(
                (VideoBookRow row) => removed(group.series, row),
              )) {
            targets.add(null);
            continue;
          }
          playlist = index.addNew(group.series);
        }
      }
      targets.add(playlist);
      final List<CollectionMemberAddition> members = joining[playlist] ??=
          <CollectionMemberAddition>[];
      for (final VideoBookRow row in groupRows) {
        if (removed(playlist.name, row) || !index.join(playlist, row)) continue;
        members.add(CollectionMemberAddition.of(MediaKind.video, row.bookUid));
      }
    }

    final List<_Playlist> creating = <_Playlist>[
      for (final _Playlist c in joining.keys)
        if (c.id == null) c,
    ];
    final List<int> ids = await _database
        .createMediaCollections(<MediaCollectionDraft>[
          for (final _Playlist c in creating)
            MediaCollectionDraft(
              c.name,
              collectionType: type,
              // v124（AI 整理库 spec §6）：规则建的合集归整理器管。
              origin: CollectionOrigin.rule,
              organizeKey: titleOrganizeKey(
                CollectionShelfDomain.video.name,
                c.name,
              ),
            ),
        ]);
    for (int i = 0; i < creating.length; i++) {
      creating[i].id = ids[i];
    }
    await _database
        .addAllToCollections(<int, Iterable<CollectionMemberAddition>>{
          for (final MapEntry<_Playlist, List<CollectionMemberAddition>> e
              in joining.entries)
            e.key.id!: e.value,
        }, userIntent: false);

    // 全集自然顺序整理：只写顺序真变了的合集。
    final Map<String, (int, int?)> assigned =
        await episodesInAssignedDirectories(_database, booksByUid.values);
    final Map<int, List<CollectionMemberKey>> orders =
        <int, List<CollectionMemberKey>>{};
    for (final MapEntry<int, List<MediaCollectionItemRow>> e
        in (await _database.getItemsOfCollections(<int>{
          for (final _Playlist c in joining.keys) c.id!,
        })).entries) {
      final List<MediaCollectionItemRow> currentVideos =
          <MediaCollectionItemRow>[
            for (final MediaCollectionItemRow item in e.value)
              if (item.mediaType == MediaKind.video.dbValue) item,
          ];
      final List<MediaCollectionItemRow> orderedVideos =
          List<MediaCollectionItemRow>.of(currentVideos)..sort(
            (MediaCollectionItemRow a, MediaCollectionItemRow b) =>
                _compareVideoMembers(a, b, booksByUid, index.nameOf, assigned),
          );
      if (_sameMemberOrder(currentVideos, orderedVideos)) continue;
      orders[e.key] = <CollectionMemberKey>[
        for (final MediaCollectionItemRow item in orderedVideos)
          (mediaType: item.mediaType, entryKey: item.entryKey),
      ];
    }
    await _database.reorderCollectionsAutomatically(orders);

    return <({_Playlist playlist, bool changed})?>[
      for (final _Playlist? c in targets)
        if (c == null)
          null
        else
          (
            playlist: c,
            changed:
                c.createdNow ||
                joining[c]!.isNotEmpty ||
                orders.containsKey(c.id),
          ),
    ];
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
    required List<int> createdCollectionIds,
    required List<int> updatedCollectionIds,
    required bool restoreDissolvedGroups,
  }) async {
    final List<({int id, bool created, bool changed})?> grouped =
        await commitInBlocks(
          <_FolderRows>[
            for (final MapEntry<String, List<VideoBookRow>> e
                in folders.members.entries)
              (
                key: rootRegistry.toStored(e.key),
                displayPath: folders.displayPaths[e.key]!,
                rows: e.value,
              ),
          ],
          commit: (List<_FolderRows> block) => _database.transaction(
            () => _groupFolderBlock(
              block,
              nameOf: nameOf,
              restoreDissolvedGroups: restoreDissolvedGroups,
            ),
          ),
        );
    for (final ({int id, bool created, bool changed})? e in grouped) {
      if (e == null || !e.changed) continue;
      (e.created ? createdCollectionIds : updatedCollectionIds).add(e.id);
    }
  }

  /// [block] 这些目录各自的合集，返回同序的归属：不建合集的为 null。调用方已开事务；
  /// 语句数与目录数、文件数无关。
  Future<List<({int id, bool created, bool changed})?>> _groupFolderBlock(
    List<_FolderRows> block, {
    required String Function(String displayPath) nameOf,
    required bool restoreDissolvedGroups,
  }) async {
    const String type = 'collection';
    final Map<StoredPath, MediaCollectionRow> existing =
        <StoredPath, MediaCollectionRow>{};
    for (final MediaCollectionRow row
        in await (_database.select(_database.mediaCollections)
              ..where(
                (tbl) => tbl.sourceFolderPath.isInValues(<StoredPath>[
                  for (final _FolderRows e in block) e.key,
                ]),
              )
              ..orderBy(<OrderingTerm Function(MediaCollections)>[
                (tbl) => OrderingTerm.asc(tbl.id),
              ]))
            .get()) {
      existing.putIfAbsent(row.sourceFolderPath!, () => row);
    }
    final bool creating = block.any(
      (_FolderRows e) => !existing.containsKey(e.key),
    );
    // 重名时能追加几层后缀由现有名字决定，事先列不全：直接取这个类型的全部合集名。
    final Set<String> takenNames = <String>{
      if (creating)
        ...await (_database.selectOnly(_database.mediaCollections)
              ..addColumns([_database.mediaCollections.name])
              ..where(_database.mediaCollections.collectionType.equals(type)))
            .map((TypedResult r) => r.read(_database.mediaCollections.name)!)
            .get(),
    };
    String freeNameFor(_FolderRows e) {
      final String base = nameOf(e.displayPath);
      final String parent = p.posix.basename(p.posix.dirname(e.displayPath));
      String name = base;
      for (int suffix = 1; takenNames.contains(name); suffix++) {
        name = '$base ($parent${suffix == 1 ? '' : ' $suffix'})';
      }
      return name;
    }

    final Map<String, CollectionTombstones> tombstones =
        <String, CollectionTombstones>{};
    final Set<String> looked = <String>{};
    Future<void> loadTombstones(Iterable<String> names) async {
      final List<String> missing = <String>[
        for (final String name in names)
          if (looked.add(name)) name,
      ];
      tombstones.addAll(
        await _database.getCollectionTombstonesOf(type, missing),
      );
    }

    // 目录按次序占名：前面的占了基名，后面的同名目录才加后缀。
    final List<String> planned = <String>[];
    for (final _FolderRows e in block) {
      if (existing[e.key] case final MediaCollectionRow row) {
        planned.add(row.name);
      } else {
        planned.add(freeNameFor(e));
        takenNames.add(planned.last);
      }
    }
    await loadTombstones(planned);
    for (int i = 0; i < block.length; i++) {
      if (!existing.containsKey(block[i].key)) takenNames.remove(planned[i]);
    }

    final List<_FolderTarget?> targets = <_FolderTarget?>[];
    for (final _FolderRows e in block) {
      final MediaCollectionRow? row = existing[e.key];
      final String name = row?.name ?? freeNameFor(e);
      // 前面有目录因墓碑没建、让出了名字时，这里的名字才会与上面预取的不同。
      await loadTombstones(<String>[name]);
      final CollectionTombstones? tomb = tombstones[name];
      // 恢复自动分组新建的目录合集连成员墓碑一起越过：只在建前越过、加成员时仍按墓碑
      // 跳过，会建出缺集甚至空的合集（BUG-3654）。已存在的合集不是被解散的，用户从里面
      // 移出的集照旧尊重。
      final bool ignoreTombstones = row == null && restoreDissolvedGroups;
      final List<VideoBookRow> rows =
          <VideoBookRow>[
            for (final VideoBookRow r in e.rows)
              if (ignoreTombstones ||
                  !(tomb?.removed.contains(_videoKey(r.bookUid)) ?? false))
                r,
          ]..sort(
            (VideoBookRow a, VideoBookRow b) => rootRegistry
                .localPathOrEmpty(a.videoPath)
                .compareTo(rootRegistry.localPathOrEmpty(b.videoPath)),
          );
      if (row == null) {
        if ((!ignoreTombstones && (tomb?.deleted ?? false)) || rows.isEmpty) {
          targets.add(null);
          continue;
        }
        takenNames.add(name);
      }
      targets.add(
        _FolderTarget(
          rows: rows,
          id: row?.id,
          draft: row != null
              ? null
              : MediaCollectionDraft(
                  name,
                  collectionType: type,
                  // v124：目录合集——整理器只把它当并入目标，不合并、不移出成员。
                  origin: CollectionOrigin.folder,
                  sourceFolderPath: e.key,
                ),
        ),
      );
    }

    final Map<int, List<MediaCollectionItemRow>> current = await _database
        .getItemsOfCollections(<int>[
          for (final _FolderTarget? t in targets) ?t?.id,
        ]);
    final List<_FolderTarget> fresh = <_FolderTarget>[
      for (final _FolderTarget? t in targets)
        if (t != null && t.draft != null) t,
    ];
    final List<int> ids = await _database.createMediaCollections(
      <MediaCollectionDraft>[for (final _FolderTarget t in fresh) t.draft!],
    );
    for (int i = 0; i < fresh.length; i++) {
      fresh[i].id = ids[i];
    }
    final Map<int, List<CollectionMemberAddition>> joining =
        <int, List<CollectionMemberAddition>>{};
    for (final _FolderTarget t in targets.nonNulls) {
      final Set<CollectionMemberKey> members = <CollectionMemberKey>{
        for (final MediaCollectionItemRow item
            in current[t.id] ?? const <MediaCollectionItemRow>[])
          (mediaType: item.mediaType, entryKey: item.entryKey),
      };
      joining[t.id!] = <CollectionMemberAddition>[
        for (final VideoBookRow row in t.rows)
          if (members.add(_videoKey(row.bookUid)))
            CollectionMemberAddition.of(MediaKind.video, row.bookUid),
      ];
    }
    await _database.addAllToCollections(joining, userIntent: false);
    return <({int id, bool created, bool changed})?>[
      for (final _FolderTarget? t in targets)
        if (t == null)
          null
        else
          (
            id: t.id!,
            created: t.draft != null,
            changed: t.draft != null || joining[t.id]!.isNotEmpty,
          ),
    ];
  }
}

CollectionMemberKey _videoKey(String bookUid) =>
    (mediaType: MediaKind.video.dbValue, entryKey: bookUid);

/// 挑选需要送入 [groupVideosIntoPlaylists] 的路径：
/// - 全部视频均已在播放列表中（或不在库中）时返回空列表，直接跳过整批文件名解析；
/// - 存在未归组视频时，按 [videoParentDirectoryKey] 保留其所在目录的全部同目录路径，
///   让同目录兄弟集合差分（BUG-2369）与全量归组得到一致结果，其余已归组目录全部跳过。
List<String> _pathsForPlaylistGrouping(
  List<String> visualPaths, {
  required List<String> visualPathKeys,
  required Map<String, VideoBookRow> booksByPath,
  required Set<String> alreadyInPlaylist,
}) {
  final Set<String> looseDirs = <String>{};
  for (int i = 0; i < visualPaths.length; i++) {
    final VideoBookRow? row = booksByPath[visualPathKeys[i]];
    if (row == null || alreadyInPlaylist.contains(row.bookUid)) continue;
    looseDirs.add(videoParentDirectoryKey(visualPaths[i]));
  }
  if (looseDirs.isEmpty) return const <String>[];
  return <String>[
    for (final String path in visualPaths)
      if (looseDirs.contains(videoParentDirectoryKey(path))) path,
  ];
}

/// 一个系列与它里面还没进播放列表的行。
typedef _SeriesRows = ({VideoGroup group, List<VideoBookRow> rows});

/// 一个目录与它里面的行。
typedef _FolderRows = ({
  StoredPath key,
  String displayPath,
  List<VideoBookRow> rows,
});

/// 一个目录的合集：已有的（[id] 有值）或要新建的（[draft] 有值，建好后回填 [id]）。
class _FolderTarget {
  _FolderTarget({required this.rows, required this.id, required this.draft});

  /// 可以放进去的行（用户移出过的已去掉），按路径排好。
  final List<VideoBookRow> rows;
  final MediaCollectionDraft? draft;
  int? id;
}

const VideoFolderGroupSummary _emptySummary = (
  createdVideoUids: <String>[],
  reusedVideoUids: <String>[],
  createdCollectionIds: <int>[],
  updatedCollectionIds: <int>[],
);

/// 归组眼里的一个播放列表合集：库里已有的，或这一轮要新建、写完才有 [id] 的。
class _Playlist {
  _Playlist({required this.name, required this.rank, this.id})
    : createdNow = id == null;

  final String name;

  /// 先后次序（平票取小）：已有的按 id，本轮新建的排在它们后面、按新建次序。
  final int rank;
  final bool createdNow;
  int? id;
  final Set<String> memberUids = <String>{};
}

/// 库里的播放列表合集与各自的视频成员。
class _LibraryPlaylists {
  _LibraryPlaylists({
    required List<MediaCollectionRow> collections,
    required List<MediaCollectionItemRow> items,
    required this.booksByUid,
  }) {
    for (final MediaCollectionRow c in collections) {
      if (c.collectionType == 'playlist') {
        members[c] = <String>{};
      }
    }
    final Map<int, Set<String>> byId = <int, Set<String>>{
      for (final MapEntry<MediaCollectionRow, Set<String>> e in members.entries)
        e.key.id: e.value,
    };
    for (final MediaCollectionItemRow item in items) {
      if (item.mediaType != MediaKind.video.dbValue) continue;
      byId[item.collectionId]?.add(item.entryKey);
    }
  }

  final Map<String, VideoBookRow> booksByUid;
  final Map<MediaCollectionRow, Set<String>> members =
      Map<MediaCollectionRow, Set<String>>.identity();

  Set<String> get memberUids => <String>{
    for (final Set<String> uids in members.values) ...uids,
  };
}

/// 播放列表合集按系列的索引：系列键 → 有同系列成员的合集（及成员来源）、合集名键 → 合集。
///
/// 一次归组里每个成员的文件名只解析一次（整批跨一次 FFI），各组按系列键查表；
/// 逐组重扫全部成员是「组数 × 成员数」次解析，几百部散片就要几秒。
class _PlaylistSeriesIndex {
  _PlaylistSeriesIndex(
    _LibraryPlaylists library, {
    required Iterable<VideoBookRow> joining,
  }) {
    final List<VideoBookRow> known = <VideoBookRow>[
      for (final Set<String> uids in library.members.values)
        for (final String uid in uids) ?library.booksByUid[uid],
    ];
    // 待归组的散行进了合集也要按名字比：与已有成员一起整批解析。
    _parse(<String>{...known.map(_fileNameOf), ...joining.map(_fileNameOf)});
    library.members.forEach((MediaCollectionRow row, Set<String> uids) {
      final _Playlist playlist = addExisting(row);
      for (final String uid in uids) {
        final VideoBookRow? book = library.booksByUid[uid];
        if (book == null) {
          playlist.memberUids.add(uid);
        } else {
          join(playlist, book);
        }
      }
    });
  }

  /// 本轮新建的合集排在任何已有 id 之后。
  static const int _newRank = 1 << 62;
  int _created = 0;

  /// 文件名 → 解析结果；同名文件（不同目录的 `01.mkv`）共用一份。
  final Map<String, VideoNameInfo> _infoByName = <String, VideoNameInfo>{};
  final Map<String, Set<_Playlist>> _byName = <String, Set<_Playlist>>{};

  /// 系列键 → 合集 → 该系列在这个合集里的成员来源（每个成员一项）。
  final Map<String, Map<_Playlist, List<int?>>> _sourcesBySeries =
      <String, Map<_Playlist, List<int?>>>{};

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

  _Playlist addExisting(MediaCollectionRow row) =>
      _add(_Playlist(name: row.name, rank: row.id, id: row.id));

  _Playlist addNew(String name) =>
      _add(_Playlist(name: name, rank: _newRank + _created++));

  _Playlist _add(_Playlist playlist) {
    _byName
        .putIfAbsent(_seriesKey(playlist.name), () => <_Playlist>{})
        .add(playlist);
    return playlist;
  }

  /// [row] 归进 [playlist]；已经在里面返回 false。
  bool join(_Playlist playlist, VideoBookRow row) {
    if (!playlist.memberUids.add(row.bookUid)) return false;
    // 本机解析不出路径的成员不参与同系列判定（它的文件名只用来排序）。
    if (rootRegistry.localPathOrEmpty(row.videoPath).isNotEmpty) {
      _sourcesBySeries
          .putIfAbsent(
            _seriesKey(videoGroupingSeries(nameOf(row))),
            () => <_Playlist, List<int?>>{},
          )
          .putIfAbsent(playlist, () => <int?>[])
          .add(row.sourceId);
    }
    return true;
  }

  /// 有 [seriesKey] 系列成员的合集；[includeExactName] 时再加上名字就是这个系列的。
  Set<_Playlist> candidatesFor(
    String seriesKey, {
    required bool includeExactName,
  }) => <_Playlist>{
    ...?_sourcesBySeries[seriesKey]?.keys,
    if (includeExactName) ...?_byName[seriesKey],
  };

  /// [candidatesFor] 里最合适的一个：同来源的同系列成员最多 > 同系列成员最多 > 名字就是
  /// 这个系列 > 先有的。
  _Playlist? bestCandidate(
    String seriesKey, {
    required int? sourceId,
    required bool includeExactName,
  }) {
    final Map<_Playlist, List<int?>> members =
        _sourcesBySeries[seriesKey] ?? const <_Playlist, List<int?>>{};
    (int, int, int, int) scoreOf(_Playlist c) => (
      sourceId == null
          ? 0
          : members[c]?.where((int? source) => source == sourceId).length ?? 0,
      members[c]?.length ?? 0,
      _seriesKey(c.name) == seriesKey ? 1 : 0,
      -c.rank,
    );
    _Playlist? best;
    (int, int, int, int)? bestScore;
    for (final _Playlist c in candidatesFor(
      seriesKey,
      includeExactName: includeExactName,
    )) {
      final (int, int, int, int) score = scoreOf(c);
      if (bestScore != null && _compareScores(score, bestScore) <= 0) continue;
      best = c;
      bestScore = score;
    }
    return best;
  }

  static int _compareScores((int, int, int, int) a, (int, int, int, int) b) {
    int result = a.$1.compareTo(b.$1);
    if (result == 0) result = a.$2.compareTo(b.$2);
    if (result == 0) result = a.$3.compareTo(b.$3);
    return result == 0 ? a.$4.compareTo(b.$4) : result;
  }
}

int _compareVideoMembers(
  MediaCollectionItemRow a,
  MediaCollectionItemRow b,
  Map<String, VideoBookRow> booksByUid,
  VideoNameInfo Function(VideoBookRow row) nameOf,
  Map<String, (int, int?)> assigned,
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
  int seasonOf(VideoBookRow row, VideoNameInfo info) =>
      assigned[row.bookUid]?.$1 ?? info.presumedSeason ?? 1;
  int result = seasonOf(aRow, aInfo).compareTo(seasonOf(bRow, bInfo));
  if (result != 0) return result;
  int episodeOf(VideoBookRow row, VideoNameInfo info) =>
      assigned[row.bookUid]?.$2 ?? info.episode ?? (1 << 30);
  result = episodeOf(aRow, aInfo).compareTo(episodeOf(bRow, bInfo));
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
