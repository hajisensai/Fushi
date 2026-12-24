/// 视频「删除文件，保留记录与封面」（归档，用户 2026-12-17）：删掉本机原件（视频本体 +
/// 播放列表各集 + 跟着它走的 sidecar 外挂字幕），条目连同封面、刮削资料、观看记录、统计、
/// 合集成员关系原样留下，并标成「已归档」（`video_books.archived_at`）。
///
/// 与「删除条目」（[VideoBookRepository.deleteVideoBooksAndReclaimAssets]）共用同一套原件
/// 判据与护栏——[localVideoFileCandidates]、[localVideoSidecarSubtitleCandidates]、
/// [VideoLibraryFileReferences]、[deleteLocalVideoFiles]——以及
/// 同一对前后挂钩（[LocalVideoFileDeleteHooks]：先让播放器放句柄、让做种任务把文件标
/// skip，删完再对账下载任务），不另写一套删文件的规则。区别只在行不删、受管副本（封面等）
/// 不回收。
///
/// 标记只落在「原件此刻确实都不在盘上」的行：删除失败（句柄占用等）或原件仍被别的在库
/// 条目引用（护栏挡下、没删）的行不标，如实报回；本来就丢了文件的行可以直接标（用户确认
/// 那份文件不要了）。没有本机原件可删的行（远端流）不归档。
///
/// ## 音乐库还在用的不删
///
/// 音乐库会直接用视频文件与原盘：章节导成曲目、码流 / 视频文件绑成 MV、视频库的一集绑成
/// MV（[MusicLibraryVideoUses]）。归档会让那首歌失去它，所以这样的行整行不删、不标，报
/// [VideoArchiveResult.inUse]。
///
/// ## 删之前再核一次
///
/// 从读库到真正删，中间要等播放器放句柄、下载后端标 skip，期间后台可能刚好又绑了一条 MV、
/// 导入了同一张盘。等完之后重新读一遍引用（[_resolveArchive]），只删两次都判定可删的文件；
/// 宁可不删。没变过、又与要删的无关的路径不重新问盘（[RealPathResolver.recheck]）。
///
/// ## 同一个文件的两条路径
///
/// 映射盘、网络共享、符号链接能让同一个文件以两条路径入库，所以引用比的是文本路径与真实
/// 位置两样（BUG-6384）。在库引用的真实位置此刻解析不了（`Z:` 断开、而 `\\nas\share` 还通）
/// 时说不清它是不是要删的那份：末级名与要删的相同就按「还在用」处理（盘比根目录名与类型，
/// [mediaFileNameKey] / [discUnitNameKey]）；名字对不上的不挡，库里有失效引用不影响归档别的。
///
/// ## 原盘
///
/// 原盘标题归档 = 删掉整张盘的**码流**（蓝光 `BDMV/STREAM/*.m2ts` 与 `SSIF/*.ssif`、DVD
/// `VIDEO_TS/*.VOB`，见 `disc/disc_streams.dart`），别的一律不碰：盘内的 PLAYLIST /
/// CLIPINF / META / IFO（库里的封面、盘面图还引用着其中的文件）、`STREAM` 目录本身、盘外的
/// CD / 扫图 / 字幕都留着。镜像形态的盘就是一个 `.iso`，删的是它本身。
///
/// - **以整张盘为单位**：同盘的标题、特典共用码流。只有盘上所有未归档的条目都在本次请求
///   里才删，否则这些行不删、不标，报 [VideoArchiveResult.inUse]。界面用
///   [planVideoArchive] 先把同盘的条目补齐；盘外的东西（作品名下的普通特典视频）不会被
///   带进来，要删得用户自己选上。
/// - 码流常带着从光盘拷来的只读属性，只对它们去掉只读再删。
/// - 归档后重扫不会把盘认回来：扫描器读得出盘、但按「片段在不在」选不出标题，整盘跳过。
///   码流拷回来后重扫 / 重新导入照常取消归档（`video_library_intake.dart` 按码流在不在判）。
///
/// 「删除条目 + 同时删除本地文件」对原盘仍然什么都不删（[videoBookHasLocalFiles] 的语义
/// 不变）：那里没有逐盘确认，条目删掉后也没有记录说明盘为什么只剩空壳。
///
/// 标记默认只在本机；调用方传 `shareMark`（用户选了「同步到其他设备」）时另记进同步账本
/// （`video_archive_sync.dart`），那只同步标记，不删其他设备上的文件。
library;

import 'package:fushi_core/fushi_core.dart';

import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/video/disc/disc_streams.dart';
import 'package:fushi_engine/media/video/library/video_library_projection.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_local_files.dart';
import 'package:fushi_engine/media/video/video_music_uses.dart';
import 'package:fushi_engine/media/video/video_originals.dart';
import 'package:fushi_engine/storage/real_path_resolver.dart';

/// 一条没归档，因为它的原件（或所在的盘）还被别的东西用着。
class VideoArchiveUse {
  const VideoArchiveUse({
    this.otherEntries = const <String>[],
    this.musicTracks = 0,
  });

  /// 同一张盘上不在本次请求里、也没归档的条目。
  final List<String> otherEntries;

  /// 音乐库里用着它的曲目数：从盘的章节导进来的，或把它绑成 MV 的。
  final int musicTracks;
}

/// 一次归档的结果。
class VideoArchiveResult {
  const VideoArchiveResult({
    this.archived = const <String>[],
    this.alreadyArchived = const <String>[],
    this.notArchivable = const <String>[],
    this.filesRemain = const <String>[],
    this.inUse = const <String, VideoArchiveUse>{},
    this.localFiles = const LocalFileDeleteReport(),
  });

  /// 这次标成已归档的行。
  final List<String> archived;

  /// 之前就已归档的行（原样不动）。
  final List<String> alreadyArchived;

  /// 不在库里、或没有本机原件可删（远端流）的请求。
  final List<String> notArchivable;

  /// 原件没删干净（删除失败，或仍被别的在库条目引用而保留）的行：没有标归档。
  final List<String> filesRemain;

  /// 原件还被别的条目（同一张盘）/ 音乐库用着的行 → 用着它的是谁：什么都没删、没标归档。
  final Map<String, VideoArchiveUse> inUse;

  /// 本机原件的逐条删除结果。
  final LocalFileDeleteReport localFiles;

  Map<String, Object?> toJson() => <String, Object?>{
    'archived': archived,
    if (alreadyArchived.isNotEmpty) 'alreadyArchived': alreadyArchived,
    if (notArchivable.isNotEmpty) 'notArchivable': notArchivable,
    if (filesRemain.isNotEmpty) 'filesRemain': filesRemain,
    if (inUse.isNotEmpty)
      'inUse': <Map<String, Object?>>[
        for (final MapEntry<String, VideoArchiveUse> e in inUse.entries)
          <String, Object?>{
            'entry': e.key,
            if (e.value.otherEntries.isNotEmpty)
              'otherEntries': e.value.otherEntries,
            if (e.value.musicTracks > 0) 'musicTracks': e.value.musicTracks,
          },
      ],
    'removedFiles': localFiles.removed.length,
    if (localFiles.failures.isNotEmpty)
      'fileFailures': <String>[
        for (final LocalFileDeleteFailure f in localFiles.failures) f.path,
      ],
  };
}

/// 这一行能不能归档：在库、还没归档、有本机原件可删（普通文件，或原盘标题所在的盘）。
bool videoBookArchivable(VideoBookRow row) =>
    row.archivedAt == null && !VideoOriginals.of(row).isEmpty;

/// 归档一批条目前要告诉用户的事。
class VideoArchivePlan {
  const VideoArchivePlan({
    required this.bookUids,
    required this.sameDisc,
    required this.hasDiscs,
    required this.hasFiles,
    required this.musicInUse,
  });

  /// 要归档的全部条目：请求的那些，加上与它们同一张盘的。
  final List<String> bookUids;

  /// 请求里没有、因为与请求的条目同一张盘而一起归档的行。除了请求的和这些，不删任何东西。
  final List<VideoBookRow> sameDisc;

  /// 会删原盘的码流 / 镜像。
  final bool hasDiscs;

  /// 会删普通视频文件。
  final bool hasFiles;

  /// 音乐库还在用、所以不会删也不会归档的行。
  final List<VideoBookRow> musicInUse;
}

/// 把 [bookUids] 扩成能整张盘归档的集合：盘上没归档的条目一起带上（盘合集不收特典，从合集
/// 或单张卡片发起时请求里天然缺一部分），直到不再变大。只为整张盘补，盘外的特典视频不补
/// ——用户没选的普通文件不删。只读，不动任何文件；删之前 [archiveVideoBooks] 会再核一遍。
Future<VideoArchivePlan> planVideoArchive({
  required FushiDatabase database,
  required Iterable<String> bookUids,
}) async {
  final RealPathResolver resolver = RealPathResolver();
  final _LibraryView library = _LibraryView(
    await VideoLibraryProjection.of(database).rows(),
    resolver,
  );
  await library.resolveRealDiscKeys();
  final Set<String> uids = bookUids.toSet();
  final Set<String> sameDisc = <String>{};
  int before;
  do {
    before = uids.length;
    final Set<String> discs = <String>{
      for (final VideoBookRow row in library.rows)
        if (row.archivedAt == null && uids.contains(row.bookUid))
          ...library.titleDiscMatchKeysOf(row),
    };
    if (discs.isEmpty) break;
    for (final VideoBookRow row in library.rows) {
      if (row.archivedAt == null &&
          !uids.contains(row.bookUid) &&
          library.discMatchKeysOf(row).any(discs.contains)) {
        uids.add(row.bookUid);
        sameDisc.add(row.bookUid);
      }
    }
  } while (uids.length > before);
  final List<VideoBookRow> targets = <VideoBookRow>[
    for (final VideoBookRow row in library.rows)
      if (uids.contains(row.bookUid) &&
          row.archivedAt == null &&
          !library.originalsOf(row).isEmpty)
        row,
  ];
  await library.resolveRealFileKeys(targets);
  final Map<String, VideoArchiveUse> inUse = _withholdInUse(
    targets,
    library,
    await MusicLibraryVideoUses.load(database, resolver),
  );
  return VideoArchivePlan(
    bookUids: uids.toList(growable: false),
    sameDisc: <VideoBookRow>[
      for (final VideoBookRow row in targets)
        if (sameDisc.contains(row.bookUid)) row,
    ],
    hasDiscs: targets.any(
      (VideoBookRow row) => library.originalsOf(row).titleDiscs.isNotEmpty,
    ),
    hasFiles: targets.any(
      (VideoBookRow row) => library.originalsOf(row).files.isNotEmpty,
    ),
    musicInUse: <VideoBookRow>[
      for (final VideoBookRow row in library.rows)
        if (inUse.containsKey(row.bookUid)) row,
    ],
  );
}

/// 一次读出来的视频库全部行，各行的原件与真实物理位置只算一次（BUG-6384）。
class _LibraryView {
  _LibraryView(this.rows, this.resolver);

  final List<VideoBookRow> rows;
  final RealPathResolver resolver;
  final Expando<VideoOriginals> _originals = Expando<VideoOriginals>();

  VideoOriginals originalsOf(VideoBookRow row) =>
      _originals[row] ??= VideoOriginals.of(row);

  /// 解析没归档的各行用着的全部盘。
  Future<void> resolveRealDiscKeys() => resolver.resolveAll(<String>[
    for (final VideoBookRow row in rows)
      if (row.archivedAt == null)
        for (final DiscUnit disc in _discsOf(row)) disc.rootPath,
  ]);

  Future<void> resolveRealFileKeys(Iterable<VideoBookRow> targetRows) =>
      resolver.resolveAll(<String>[
        for (final VideoBookRow row in targetRows) ...originalsOf(row).files,
      ]);

  /// 盘的真实位置解析不了。
  bool discUnresolvable(DiscUnit disc) =>
      resolver.identityOf(disc.rootPath)?.kind == PathIdentityKind.unresolvable;

  /// 标题盘的匹配键：文本键 ∪ 已解析出的真实物理路径键。
  Set<String> titleDiscMatchKeysOf(VideoBookRow row) =>
      _discKeys(originalsOf(row).titleDiscs.values);

  /// 行引用到的全部盘（含旧码流行）的匹配键：文本键 ∪ 已解析出的真实物理路径键。
  Set<String> discMatchKeysOf(VideoBookRow row) => _discKeys(_discsOf(row));

  /// 这一行用着、但真实位置解析不了的盘的名字键（[titlesOnly] 时只看标题盘）。
  Set<String> unresolvableDiscNamesOf(
    VideoBookRow row, {
    bool titlesOnly = false,
  }) => <String>{
    for (final DiscUnit disc
        in titlesOnly ? originalsOf(row).titleDiscs.values : _discsOf(row))
      if (discUnresolvable(disc)) discUnitNameKey(disc),
  };

  /// 要归档的 [row] 的全部比较键；它的文件与盘须已解析过。
  VideoOriginalKeys keysOf(VideoBookRow row) {
    final VideoOriginals originals = originalsOf(row);
    return (
      files: <String>{
        for (final String path in originals.files) ...<String>[
          platformPathKey(path),
          if (resolver.identityOf(path)?.key case final String real) real,
        ],
      },
      fileNames: <String>{
        for (final String path in originals.files) ...fileNameKeys(path),
      },
      titleDiscs: titleDiscMatchKeysOf(row),
      titleDiscNames: _discNames(originals.titleDiscs.values),
      discs: discMatchKeysOf(row),
      discNames: _discNames(_discsOf(row)),
    );
  }

  /// [path] 的名字键：路径上写的名字，和（末级是链接时）真实文件的名字。
  Set<String> fileNameKeys(String path) => <String>{
    mediaFileNameKey(path),
    if (resolver.identityOf(path)?.key case final String real)
      mediaFileNameKey(real),
  };

  /// [disc] 的名字键，口径同 [fileNameKeys]。
  Set<String> discNameKeys(DiscUnit disc) => _discNames(<DiscUnit>[disc]);

  Iterable<DiscUnit> _discsOf(VideoBookRow row) => <DiscUnit>[
    ...originalsOf(row).titleDiscs.values,
    ...originalsOf(row).streamDiscs.values,
  ];

  Set<String> _discKeys(Iterable<DiscUnit> discs) => <String>{
    for (final DiscUnit disc in discs) ...<String>[
      discUnitKey(disc),
      if (_realDisc(disc) case final DiscUnit real) discUnitKey(real),
    ],
  };

  Set<String> _discNames(Iterable<DiscUnit> discs) => <String>{
    for (final DiscUnit disc in discs) ...<String>[
      discUnitNameKey(disc),
      if (_realDisc(disc) case final DiscUnit real) discUnitNameKey(real),
    ],
  };

  DiscUnit? _realDisc(DiscUnit disc) {
    final String? real = resolver.identityOf(disc.rootPath)?.key;
    return real == null ? null : (rootPath: real, isDvd: disc.isDvd);
  }
}

/// 从 [targets] 里拿掉原件还被别人用着的行，返回它们各自被谁用着。拿掉的行自己又成了
/// 「还在用盘」的条目，可能再挡住同盘别的行，所以做到不再变化为止。
Map<String, VideoArchiveUse> _withholdInUse(
  List<VideoBookRow> targets,
  _LibraryView library,
  MusicLibraryVideoUses music,
) {
  final Map<String, VideoArchiveUse> withheld = <String, VideoArchiveUse>{};
  int before;
  do {
    before = targets.length;
    final Set<String> targetUids = <String>{
      for (final VideoBookRow row in targets) row.bookUid,
    };
    final Map<String, List<String>> usedBy = <String, List<String>>{};
    // 解析不了的盘按名字记（库文档「同一个文件的两条路径」）。
    final Map<String, List<String>> usedByName = <String, List<String>>{};
    for (final VideoBookRow row in library.rows) {
      if (row.archivedAt != null || targetUids.contains(row.bookUid)) continue;
      for (final String discKey in library.discMatchKeysOf(row)) {
        (usedBy[discKey] ??= <String>[]).add(row.bookUid);
      }
      for (final String name in library.unresolvableDiscNamesOf(row)) {
        (usedByName[name] ??= <String>[]).add(row.bookUid);
      }
    }
    targets.removeWhere((VideoBookRow row) {
      final VideoOriginalKeys keys = library.keysOf(row);
      final Set<String> others = <String>{
        for (final String discKey in keys.titleDiscs) ...?usedBy[discKey],
        for (final String name in keys.titleDiscNames) ...?usedByName[name],
      };
      final int tracks = music.tracksUsing(row.bookUid, keys: keys).length;
      if (others.isEmpty && tracks == 0) return false;
      withheld[row.bookUid] = VideoArchiveUse(
        otherEntries: others.toList(growable: false),
        musicTracks: tracks,
      );
      return true;
    });
  } while (targets.length < before);
  return withheld;
}

/// 按此刻的库与盘算出来的一次归档：哪些行可以删、删哪些文件。
class _ArchiveWork {
  const _ArchiveWork({
    required this.resolver,
    this.targets = const <VideoBookRow>[],
    this.already = const <String>[],
    this.notArchivable = const <String>[],
    this.inUse = const <String, VideoArchiveUse>{},
    this.files = const <String>[],
    this.discStreams = const <String>[],
    this.stillReferenced = const <String>{},
    this.unresolvableUids = const <String>{},
  });

  /// 这一次用过的真实位置，给删之前那次复核沿用。
  final RealPathResolver resolver;

  final List<VideoBookRow> targets;
  final List<String> already;
  final List<String> notArchivable;
  final Map<String, VideoArchiveUse> inUse;

  /// 要删的普通视频文件与它们的外挂字幕。
  final List<String> files;

  /// 要删的原盘码流 / 镜像。
  final List<String> discStreams;

  /// 别的条目还引用着、绝不删的文件（[platformPathKey]）。
  final Set<String> stillReferenced;

  /// 路径无法解析（断链 / 挂载断开 / 权限不足）的目标行：不删也不标已归档。
  final Set<String> unresolvableUids;
}

Future<_ArchiveWork> _resolveArchive(
  FushiDatabase database,
  Iterable<String> bookUids,
  RealPathResolver resolver,
) async {
  final VideoLibraryFileReferences references = await VideoBookRepository(
    database,
  ).readFileReferences();
  final _LibraryView library = _LibraryView(references.library, resolver);
  await library.resolveRealDiscKeys();
  final Map<String, VideoBookRow> rows = <String, VideoBookRow>{
    for (final VideoBookRow row in library.rows) row.bookUid: row,
  };
  final List<String> already = <String>[];
  final List<String> notArchivable = <String>[];
  final List<VideoBookRow> targets = <VideoBookRow>[];
  for (final String uid in bookUids.toSet()) {
    final VideoBookRow? row = rows[uid];
    if (row == null) {
      notArchivable.add(uid);
    } else if (row.archivedAt != null) {
      already.add(uid);
    } else if (library.originalsOf(row).isEmpty) {
      notArchivable.add(uid);
    } else {
      targets.add(row);
    }
  }
  await library.resolveRealFileKeys(targets);
  final Map<String, VideoArchiveUse> inUse = targets.isEmpty
      ? const <String, VideoArchiveUse>{}
      : _withholdInUse(
          targets,
          library,
          await MusicLibraryVideoUses.load(database, resolver),
        );
  if (targets.isEmpty) {
    return _ArchiveWork(
      resolver: resolver,
      already: already,
      notArchivable: notArchivable,
      inUse: inUse,
    );
  }
  final Set<String> targetUids = <String>{
    for (final VideoBookRow row in targets) row.bookUid,
  };
  // 留下来的原盘标题还要播：直接指着码流 / 镜像文件的目标行不能把它的盘删掉（含真实路径别名，BUG-6384）。
  final Set<String> keptDiscs = <String>{
    for (final VideoBookRow row in library.rows)
      if (row.archivedAt == null && !targetUids.contains(row.bookUid))
        ...library.titleDiscMatchKeysOf(row),
  };
  final Set<String> keptDiscNames = <String>{
    for (final VideoBookRow row in library.rows)
      if (row.archivedAt == null && !targetUids.contains(row.bookUid))
        ...library.unresolvableDiscNamesOf(row, titlesOnly: true),
  };
  final List<String> ownFiles = <String>[
    for (final VideoBookRow row in targets) ...library.originalsOf(row).files,
  ];
  final Set<String> textProtected = references.protectedLocalPaths(
    archiving: targetUids,
  );
  // BUG-6384：除了路径文本相等，再解析真实物理路径（符号链接 / 目录链接 / 映射盘 / UNC）
  // 比一次；任一幸存引用与候选指向同一物理文件就护住不删。
  final Set<String> protectedRealKeys = <String>{};
  final Set<String> protectedNames = <String>{};
  await resolver.resolveAll(textProtected);
  for (final String refPath in textProtected) {
    final ResolvedPathIdentity id = await resolver.resolve(refPath);
    switch (id.kind) {
      case PathIdentityKind.resolved:
        protectedRealKeys.add(id.key!);
      case PathIdentityKind.unresolvable:
        protectedNames.add(mediaFileNameKey(refPath));
      case PathIdentityKind.missing:
        break;
    }
  }
  final Set<String> unresolvableUids = <String>{};

  Future<bool> isProtected(String path) async {
    if (textProtected.contains(platformPathKey(path))) return true;
    final ResolvedPathIdentity id = await resolver.resolve(path);
    return id.kind == PathIdentityKind.unresolvable ||
        protectedRealKeys.contains(id.key) ||
        library.fileNameKeys(path).any(protectedNames.contains);
  }

  for (final VideoBookRow row in targets) {
    final VideoOriginals originals = library.originalsOf(row);
    final bool badDisc = originals.titleDiscs.values.any(
      library.discUnresolvable,
    );
    if (badDisc) {
      unresolvableUids.add(row.bookUid);
      continue;
    }
    for (final String path in originals.files) {
      if ((await resolver.resolve(path)).kind ==
          PathIdentityKind.unresolvable) {
        unresolvableUids.add(row.bookUid);
        break;
      }
    }
  }

  final Set<String> stillReferenced = <String>{...textProtected};
  for (final String path in ownFiles) {
    if (await isProtected(path)) {
      stillReferenced.add(platformPathKey(path));
      continue;
    }
    if (discUnitForStreamFilePath(path) case final DiscUnit disc) {
      final ResolvedPathIdentity discId = await resolveDiscUnitRealKey(
        disc,
        resolver,
      );
      if (keptDiscs.contains(discUnitKey(disc)) ||
          discId.kind == PathIdentityKind.unresolvable ||
          (discId.key != null && keptDiscs.contains(discId.key)) ||
          library.discNameKeys(disc).any(keptDiscNames.contains)) {
        stillReferenced.add(platformPathKey(path));
      }
    }
  }
  final List<String> videoFiles = <String>[
    for (final String path in ownFiles)
      if (!stillReferenced.contains(platformPathKey(path))) path,
  ];
  final Map<String, DiscUnit> discs = <String, DiscUnit>{
    for (final VideoBookRow row in targets)
      ...library.originalsOf(row).titleDiscs,
  };
  // 码流按它自己是什么归组，不按哪种条目指着它：同一个码流既在标题的盘里、又有直接指着它的
  // 旧条目时也走码流那次删除（从光盘拷来的常带只读属性，只有那次会先去掉）。
  final Set<String> streamKeys = <String>{};
  final Set<String> streamRealKeys = <String>{};
  final List<String> discStreams = <String>[];
  for (final DiscUnit disc in discs.values) {
    if (library.discUnresolvable(disc)) continue;
    final List<String> streams =
        await listDiscStreamFiles(disc) ?? const <String>[];
    await resolver.resolveAll(streams);
    for (final String path in streams) {
      final String textKey = platformPathKey(path);
      if (await isProtected(path)) {
        stillReferenced.add(textKey);
        continue;
      }
      final String? realKey = resolver.identityOf(path)?.key;
      if (streamKeys.add(textKey) &&
          (realKey == null || streamRealKeys.add(realKey))) {
        discStreams.add(path);
      }
    }
  }
  final List<String> files = <String>[
    for (final String path in videoFiles)
      if (!streamKeys.contains(platformPathKey(path)) &&
          !streamRealKeys.contains(resolver.identityOf(path)?.key))
        path,
  ];
  final List<String> subtitles = await localVideoSidecarSubtitleCandidates(
    videoFiles,
  );
  await resolver.resolveAll(subtitles);
  for (final String path in subtitles) {
    if (await isProtected(path)) {
      stillReferenced.add(platformPathKey(path));
    } else {
      files.add(path);
    }
  }
  return _ArchiveWork(
    resolver: resolver,
    targets: targets,
    already: already,
    notArchivable: notArchivable,
    inUse: inUse,
    files: files,
    discStreams: discStreams,
    stillReferenced: stillReferenced,
    unresolvableUids: unresolvableUids,
  );
}

/// 归档 [bookUids]（见库文档）。[localFileHooks] 由上层接线（engine 不认识播放器与下载
/// 管线）；[now] 是归档时刻（测试注入）。[shareMark] = 把「已归档」标记同步到其他设备：这次
/// 归档的行与请求里之前就已归档的行都算（只补同步、不必重来一遍归档）。
Future<VideoArchiveResult> archiveVideoBooks({
  required FushiDatabase database,
  required Iterable<String> bookUids,
  LocalVideoFileDeleteHooks? localFileHooks,
  DateTime Function() now = DateTime.now,
  bool shareMark = false,
}) async {
  final _ArchiveWork first = await _resolveArchive(
    database,
    bookUids,
    RealPathResolver(),
  );
  _ArchiveWork work = first;
  LocalFileDeleteReport report = const LocalFileDeleteReport();
  final List<String> announced = <String>[...first.files, ...first.discStreams];
  if (announced.isNotEmpty) {
    await _runHook(
      'beforeDelete',
      () => localFileHooks?.beforeDelete?.call(announced),
    );
    // 见库文档「删之前再核一次」。挂钩没通知过的文件（刚冒出来的码流）也不删。
    work = await _resolveArchive(
      database,
      first.targets.map((VideoBookRow row) => row.bookUid),
      first.resolver.recheck(<String>[
        ...announced,
        for (final VideoBookRow row in first.targets) ...<String>[
          ...VideoOriginals.of(row).files,
          for (final DiscUnit disc in VideoOriginals.of(row).titleDiscs.values)
            disc.rootPath,
        ],
      ]),
    );
    final Set<String> announcedKeys = announced.map(platformPathKey).toSet();
    bool stillAgreed(String path) =>
        announcedKeys.contains(platformPathKey(path));
    report =
        (await deleteLocalVideoFiles(
          candidates: work.files.where(stillAgreed),
          stillReferenced: work.stillReferenced,
        )).merge(
          await deleteLocalVideoFiles(
            candidates: work.discStreams.where(stillAgreed),
            stillReferenced: work.stillReferenced,
            clearReadOnly: true,
          ),
        );
    for (final LocalFileDeleteFailure failure in report.failures) {
      engineLog.log('VideoArchive.deleteLocalFile', failure);
    }
    await _runHook(
      'afterDelete',
      () => localFileHooks?.afterDelete?.call(report),
    );
  }
  // 标记以盘上实况为准：这一行自己的原件一个都不在了（且并非路径解析失败）才算归档。
  final List<String> archived = <String>[];
  final List<String> filesRemain = <String>[];
  for (final VideoBookRow row in work.targets) {
    final bool keep =
        work.unresolvableUids.contains(row.bookUid) ||
        await videoBookFilesOnDisk(row);
    (keep ? filesRemain : archived).add(row.bookUid);
  }
  final List<String> already = <String>{
    ...first.already,
    ...work.already,
  }.toList(growable: false);
  final List<String> marking = <String>[...archived, if (shareMark) ...already];
  if (marking.isNotEmpty) {
    await database.markVideoBooksArchived(
      marking,
      now().millisecondsSinceEpoch,
      share: shareMark,
    );
  }
  return VideoArchiveResult(
    archived: archived,
    alreadyArchived: already,
    notArchivable: <String>{
      ...first.notArchivable,
      ...work.notArchivable,
    }.toList(growable: false),
    filesRemain: filesRemain,
    inUse: <String, VideoArchiveUse>{...first.inUse, ...work.inUse},
    localFiles: report,
  );
}

/// 挂钩失败只记日志：文件已删是既成事实，不让对账失败把它翻成「没归档」。
Future<void> _runHook(String name, Future<void>? Function() run) async {
  try {
    await run();
  } catch (e, stack) {
    engineLog.log('VideoArchive.localFileHook.$name', e, stack);
  }
}
