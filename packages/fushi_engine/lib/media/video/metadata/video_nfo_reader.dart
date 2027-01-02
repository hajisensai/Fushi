library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:fushi_engine/media/video/metadata/assigned_directory_seasons.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/scraper/sidecar_scanner.dart';
import 'package:fushi_engine/media/video/video_filename_parser.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

/// 完整 Kodi/MoviePilot NFO 读取器。只返回文件中确定存在的字段；在线资料可在上层补缺。
class VideoNfoReader {
  const VideoNfoReader({this.generatedArtifactChecker});

  final SidecarGeneratedArtifactChecker? generatedArtifactChecker;

  Future<VideoMetadataWork?> readForPaths({
    required String sourceRoot,
    required String fallbackTitle,
    required List<String> videoPaths,
    required AssignedDirectorySeasons directorySeasons,
  }) async {
    if (videoPaths.isEmpty) return null;
    final String root = p.normalize(p.absolute(sourceRoot));
    XmlDocument? workDocument;
    String? workPath;
    // 同目录的各集共用 `tvshow.nfo` / `movie.nfo` 候选：看过一次就不再探。
    final Set<String> tried = <String>{};
    for (final String videoPath in videoPaths) {
      for (final String candidate in _workNfoCandidates(root, videoPath)) {
        if (!tried.add(candidate)) continue;
        final XmlDocument? document = await _readExternal(candidate);
        if (document == null) continue;
        final String rootName = document.rootElement.name.local.toLowerCase();
        if (rootName == 'movie' || rootName == 'tvshow') {
          workDocument = document;
          workPath = candidate;
          break;
        }
      }
      if (workDocument != null) break;
    }

    final List<_EpisodeNfo> episodeNfos = <_EpisodeNfo>[];
    for (final String videoPath in videoPaths) {
      final XmlDocument? document = await _readExternal(
        p.setExtension(videoPath, '.nfo'),
      );
      if (document == null ||
          document.rootElement.name.local.toLowerCase() != 'episodedetails') {
        continue;
      }
      final int? assignedSeason = directorySeasons.seasonOfLocal(videoPath);
      final LocalEpisodeKey? local = localEpisodeOfPath(
        videoPath,
        directorySeason: assignedSeason,
      );
      // 用户给目录指定的季号压过旁边 NFO 写的：那份 NFO 可能就是按旧季号写出来的。
      final int? season =
          assignedSeason ??
          _int(document, 'season') ??
          parseVideoFilename(p.basename(videoPath)).season ??
          local?.statedSeason;
      final int? episode = _int(document, 'episode') ?? local?.episode;
      if (season == null || episode == null) continue;
      episodeNfos.add(
        _EpisodeNfo(
          seasonNumber: season,
          metadata: VideoMetadataEpisode(
            seasonNumber: season,
            episodeNumber: episode,
            title: _text(document, 'title') ?? '',
            plot: _text(document, 'plot') ?? _text(document, 'outline'),
            airDate: _text(document, 'aired'),
            year: _int(document, 'year'),
            rating: _double(document, 'rating'),
            runtimeMinutes: _int(document, 'runtime'),
            ids: _ids(document),
            credits: _credits(document),
          ),
        ),
      );
    }
    if (workDocument == null && episodeNfos.isEmpty) return null;

    final XmlDocument? doc = workDocument;
    final String rootName = doc?.rootElement.name.local.toLowerCase() ?? '';
    final VideoMetadataMediaKind kind = rootName == 'movie'
        ? VideoMetadataMediaKind.movie
        : VideoMetadataMediaKind.tv;
    final List<VideoMetadataId> ids = doc == null
        ? const <VideoMetadataId>[]
        : _ids(doc);
    final VideoMetadataProviderKind provider = _provider(ids);
    final Map<int, List<VideoMetadataEpisode>> bySeason =
        <int, List<VideoMetadataEpisode>>{};
    for (final _EpisodeNfo value in episodeNfos) {
      bySeason
          .putIfAbsent(value.seasonNumber, () => <VideoMetadataEpisode>[])
          .add(value.metadata);
    }
    return VideoMetadataWork(
      provider: provider,
      kind: kind,
      title: doc == null
          ? fallbackTitle
          : (_text(doc, 'title') ?? fallbackTitle),
      originalTitle: doc == null ? null : _text(doc, 'originaltitle'),
      tagline: doc == null ? null : _text(doc, 'tagline'),
      year: doc == null ? null : _int(doc, 'year'),
      premiered: doc == null
          ? null
          : (_text(doc, 'premiered') ?? _text(doc, 'aired')),
      plot: doc == null ? null : (_text(doc, 'plot') ?? _text(doc, 'outline')),
      rating: doc == null ? null : _double(doc, 'rating'),
      ratingVotes: doc == null ? null : _int(doc, 'votes'),
      runtimeMinutes: doc == null ? null : _int(doc, 'runtime'),
      contentRating: doc == null ? null : _text(doc, 'mpaa'),
      status: doc == null ? null : _text(doc, 'status'),
      genres: doc == null ? const <String>[] : _texts(doc, 'genre'),
      studios: doc == null ? const <String>[] : _texts(doc, 'studio'),
      countries: doc == null ? const <String>[] : _texts(doc, 'country'),
      keywords: doc == null ? const <String>[] : _texts(doc, 'tag'),
      ids: ids,
      credits: doc == null ? const <VideoMetadataCredit>[] : _credits(doc),
      seasons:
          <VideoMetadataSeason>[
            for (final MapEntry<int, List<VideoMetadataEpisode>> entry
                in bySeason.entries)
              VideoMetadataSeason(
                seasonNumber: entry.key,
                title: 'Season ${entry.key}',
                episodeCount: entry.value.length,
                episodes: entry.value
                  ..sort(
                    (VideoMetadataEpisode a, VideoMetadataEpisode b) =>
                        a.episodeNumber.compareTo(b.episodeNumber),
                  ),
              ),
          ]..sort(
            (VideoMetadataSeason a, VideoMetadataSeason b) =>
                a.seasonNumber.compareTo(b.seasonNumber),
          ),
      rawPayload: <String, Object?>{
        'source': 'nfo',
        if (workPath != null) 'path': workPath,
      },
    );
  }

  /// [readForPaths] 可能读到的全部 NFO 里最新的修改时刻；一个都不存在返回 null。
  ///
  /// 只 stat、不解析、不算哈希：启动索引拿它判「NFO 自上次落库后改过没有」，
  /// 没改过就不必每次启动都把每集 NFO 解析一遍再整部重写。
  Future<DateTime?> newestModifiedAt({
    required String sourceRoot,
    required List<String> videoPaths,
  }) async {
    final String root = p.normalize(p.absolute(sourceRoot));
    final Set<String> candidates = <String>{
      for (final String videoPath in videoPaths)
        ..._workNfoCandidates(root, videoPath),
    };
    DateTime? newest;
    for (final String candidate in candidates) {
      final FileStat stat = await FileStat.stat(candidate);
      if (stat.type != FileSystemEntityType.file) continue;
      if (newest == null || stat.modified.isAfter(newest)) {
        newest = stat.modified;
      }
    }
    return newest;
  }

  /// 批量同步探测多部作品的外部 NFO 状态（设计为在后台 isolate 一次跑完，避免主 isolate
  /// 上对几千条候选路径逐条 `await FileStat.stat`）：
  /// - [newestModifiedMs]：每部作品关联 NFO 里的最新修改时刻（毫秒，无 NFO 为 null）；
  /// - [existingNfoPaths]：实际存在于磁盘上的关联 NFO 绝对路径集合（供后续仅针对真实存在
  ///   的文件查生成记录并做 XML 解析）。
  ///
  /// [knownExistingNfoPaths] 非空时（例如来源扫描刚列完整棵目录树）不再扫目录：空表直接零
  /// 系统调用返回，非空只 stat 这几条真实存在的 `.nfo` 路径。
  static ({List<int?> newestModifiedMs, List<String> existingNfoPaths})
  probeWorksNfoStateSync(
    List<({String sourceRoot, List<String> videoPaths})> works, {
    List<String>? knownExistingNfoPaths,
  }) {
    if (works.isEmpty) {
      return (
        newestModifiedMs: const <int?>[],
        existingNfoPaths: const <String>[],
      );
    }
    if (knownExistingNfoPaths != null && knownExistingNfoPaths.isEmpty) {
      return (
        newestModifiedMs: List<int?>.filled(works.length, null),
        existingNfoPaths: const <String>[],
      );
    }

    final bool isWindows = Platform.isWindows;
    String keyOfNormalized(String norm) =>
        isWindows ? norm.toLowerCase() : norm;

    final Map<String, String> normRootCache = <String, String>{};
    String normalizedRoot(String sourceRoot) => normRootCache.putIfAbsent(
      sourceRoot,
      () => p.normalize(p.absolute(sourceRoot)),
    );

    final Map<String, List<String>> ancestorDirsCache =
        <String, List<String>>{};
    List<String> ancestorDirs(String root, String rootKey, String dir) {
      final String cacheKey = '$rootKey\u0000${keyOfNormalized(dir)}';
      final List<String>? cached = ancestorDirsCache[cacheKey];
      if (cached != null) return cached;
      final List<String> chain = <String>[];
      String current = dir;
      while (_inside(root, current)) {
        chain.add(current);
        if (p.equals(current, root)) break;
        final String parent = p.dirname(current);
        if (p.equals(parent, current)) break;
        current = parent;
      }
      ancestorDirsCache[cacheKey] = chain;
      return chain;
    }

    final Map<String, ({String path, int modifiedMs})> existingByKey =
        <String, ({String path, int modifiedMs})>{};
    if (knownExistingNfoPaths != null) {
      final Set<String> dirsWithNfo = <String>{};
      for (final String nfoPath in knownExistingNfoPaths) {
        final String norm = p.normalize(p.absolute(nfoPath));
        final String key = keyOfNormalized(norm);
        if (existingByKey.containsKey(key)) continue;
        final FileStat stat = FileStat.statSync(norm);
        if (stat.type != FileSystemEntityType.file) continue;
        existingByKey[key] = (
          path: norm,
          modifiedMs: stat.modified.millisecondsSinceEpoch,
        );
        dirsWithNfo.add(keyOfNormalized(p.dirname(norm)));
      }
      if (existingByKey.isEmpty) {
        return (
          newestModifiedMs: List<int?>.filled(works.length, null),
          existingNfoPaths: const <String>[],
        );
      }
      final List<int?> newest = List<int?>.filled(works.length, null);
      final Map<String, String> hitPaths = <String, String>{};
      for (int i = 0; i < works.length; i++) {
        final ({String sourceRoot, List<String> videoPaths}) work = works[i];
        if (work.videoPaths.isEmpty) continue;
        final String root = normalizedRoot(work.sourceRoot);
        final String rootKey = keyOfNormalized(root);
        final Set<String> seenDirs = <String>{};
        int? maxMs;
        void checkCandidate(String candidate) {
          final String key = keyOfNormalized(candidate);
          final ({String path, int modifiedMs})? hit = existingByKey[key];
          if (hit == null) return;
          hitPaths.putIfAbsent(key, () => hit.path);
          final int? currentMax = maxMs;
          if (currentMax == null || hit.modifiedMs > currentMax) {
            maxMs = hit.modifiedMs;
          }
        }

        for (final String videoPath in work.videoPaths) {
          final String normVideo = p.normalize(p.absolute(videoPath));
          final String parentDir = p.dirname(normVideo);
          final String parentKey = keyOfNormalized(parentDir);
          if (dirsWithNfo.contains(parentKey)) {
            checkCandidate(p.setExtension(normVideo, '.nfo'));
          }
          if (seenDirs.add(parentKey)) {
            for (final String anc in ancestorDirs(root, rootKey, parentDir)) {
              if (!dirsWithNfo.contains(keyOfNormalized(anc))) continue;
              checkCandidate(p.join(anc, 'tvshow.nfo'));
              checkCandidate(p.join(anc, 'movie.nfo'));
            }
          }
        }
        newest[i] = maxMs;
      }
      return (
        newestModifiedMs: newest,
        existingNfoPaths: hitPaths.values.toList(growable: false),
      );
    }

    // 独立调用（无扫描清单）：先按唯一父目录聚合要探测的目录集合（视频所在目录需检测
    // 同名 `.nfo` / `tvshow.nfo` / `movie.nfo`，用一次 listSync；纯祖先目录只查
    // `tvshow.nfo` / `movie.nfo`，直接两次 statSync）。若盘上完全不存在 `.nfo` 文件，
    // 立即返回全 null，避免为成千上万条视频路径逐一拼装候选集。
    final Map<String, String> normDirCache = <String, String>{};
    String normalizedParentOf(String videoPath) {
      int sep = videoPath.lastIndexOf('/');
      if (isWindows) {
        final int back = videoPath.lastIndexOf(r'\');
        if (back > sep) sep = back;
      }
      final String rawDir = (sep > 0 && (!isWindows || sep > 2))
          ? videoPath.substring(0, sep)
          : p.dirname(videoPath);
      return normDirCache.putIfAbsent(
        rawDir,
        () => p.normalize(p.absolute(rawDir)),
      );
    }

    final Map<String, String> listDirs = <String, String>{};
    final Map<String, String> statOnlyDirs = <String, String>{};
    final List<Set<String>> workParentKeys = <Set<String>>[];
    final List<String> workRoots = <String>[];
    final List<String> workRootKeys = <String>[];
    for (final ({String sourceRoot, List<String> videoPaths}) work in works) {
      if (work.videoPaths.isEmpty) {
        workParentKeys.add(const <String>{});
        workRoots.add('');
        workRootKeys.add('');
        continue;
      }
      final String root = normalizedRoot(work.sourceRoot);
      final String rootKey = keyOfNormalized(root);
      workRoots.add(root);
      workRootKeys.add(rootKey);
      final Set<String> seenParents = <String>{};
      for (final String videoPath in work.videoPaths) {
        final String parentDir = normalizedParentOf(videoPath);
        final String parentKey = keyOfNormalized(parentDir);
        if (!seenParents.add(parentKey)) continue;
        listDirs.putIfAbsent(parentKey, () => parentDir);
        for (final String anc in ancestorDirs(root, rootKey, parentDir)) {
          final String ancKey = keyOfNormalized(anc);
          if (!listDirs.containsKey(ancKey)) {
            statOnlyDirs.putIfAbsent(ancKey, () => anc);
          }
        }
      }
      workParentKeys.add(seenParents);
    }

    final Set<String> dirsWithNfo = <String>{};
    for (final MapEntry<String, String> entry in listDirs.entries) {
      final Directory dir = Directory(entry.value);
      try {
        if (!dir.existsSync()) continue;
        for (final FileSystemEntity entity in dir.listSync(
          followLinks: false,
        )) {
          final String entityPath = entity.path;
          final int len = entityPath.length;
          if (len < 4 ||
              entityPath.substring(len - 4).toLowerCase() != '.nfo') {
            continue;
          }
          if (entity is! File) continue;
          final String norm = p.normalize(p.absolute(entityPath));
          final FileStat stat = FileStat.statSync(norm);
          if (stat.type != FileSystemEntityType.file) continue;
          existingByKey[keyOfNormalized(norm)] = (
            path: norm,
            modifiedMs: stat.modified.millisecondsSinceEpoch,
          );
          dirsWithNfo.add(entry.key);
        }
      } on FileSystemException {
        // 目录不可读或已删，视作无 NFO。
      }
    }
    for (final MapEntry<String, String> entry in statOnlyDirs.entries) {
      if (listDirs.containsKey(entry.key)) continue;
      for (final String name in const <String>['tvshow.nfo', 'movie.nfo']) {
        final String candidate = p.join(entry.value, name);
        final FileStat stat = FileStat.statSync(candidate);
        if (stat.type != FileSystemEntityType.file) continue;
        existingByKey[keyOfNormalized(candidate)] = (
          path: candidate,
          modifiedMs: stat.modified.millisecondsSinceEpoch,
        );
        dirsWithNfo.add(entry.key);
      }
    }

    if (existingByKey.isEmpty) {
      return (
        newestModifiedMs: List<int?>.filled(works.length, null),
        existingNfoPaths: const <String>[],
      );
    }

    final List<int?> newest = List<int?>.filled(works.length, null);
    final Map<String, String> hitPaths = <String, String>{};
    for (int i = 0; i < works.length; i++) {
      final ({String sourceRoot, List<String> videoPaths}) work = works[i];
      if (work.videoPaths.isEmpty) continue;
      final String root = workRoots[i];
      final String rootKey = workRootKeys[i];
      int? maxMs;
      void checkCandidate(String candidate) {
        final String key = keyOfNormalized(candidate);
        final ({String path, int modifiedMs})? hit = existingByKey[key];
        if (hit == null) return;
        hitPaths.putIfAbsent(key, () => hit.path);
        final int? currentMax = maxMs;
        if (currentMax == null || hit.modifiedMs > currentMax) {
          maxMs = hit.modifiedMs;
        }
      }

      for (final String parentKey in workParentKeys[i]) {
        final String parentDir = listDirs[parentKey]!;
        for (final String anc in ancestorDirs(root, rootKey, parentDir)) {
          if (!dirsWithNfo.contains(keyOfNormalized(anc))) continue;
          checkCandidate(p.join(anc, 'tvshow.nfo'));
          checkCandidate(p.join(anc, 'movie.nfo'));
        }
      }
      if (workParentKeys[i].any(dirsWithNfo.contains)) {
        for (final String videoPath in work.videoPaths) {
          final String parentDir = normalizedParentOf(videoPath);
          if (!dirsWithNfo.contains(keyOfNormalized(parentDir))) continue;
          final String normVideo = p.normalize(p.absolute(videoPath));
          checkCandidate(p.setExtension(normVideo, '.nfo'));
        }
      }
      newest[i] = maxMs;
    }
    return (
      newestModifiedMs: newest,
      existingNfoPaths: hitPaths.values.toList(growable: false),
    );
  }

  /// 同步读取一部作品的外部 NFO（供后台 isolate 调用）。[generatedSha256ByKey] 为
  /// 「归一路径键 → Fushi 生成该文件时的 SHA-256（小写）」，由调用方在主 isolate 预查。
  static VideoMetadataWork? readForPathsSync({
    required String sourceRoot,
    required String fallbackTitle,
    required List<String> videoPaths,
    required Map<String, int> assignedSeasonByPath,
    required Map<String, String> generatedSha256ByKey,
  }) {
    if (videoPaths.isEmpty) return null;
    final String root = p.normalize(p.absolute(sourceRoot));
    XmlDocument? workDocument;
    String? workPath;
    final Set<String> tried = <String>{};
    for (final String videoPath in videoPaths) {
      for (final String candidate in _workNfoCandidates(root, videoPath)) {
        if (!tried.add(candidate)) continue;
        final XmlDocument? document = _readExternalSync(
          candidate,
          generatedSha256ByKey,
        );
        if (document == null) continue;
        final String rootName = document.rootElement.name.local.toLowerCase();
        if (rootName == 'movie' || rootName == 'tvshow') {
          workDocument = document;
          workPath = candidate;
          break;
        }
      }
      if (workDocument != null) break;
    }

    final List<_EpisodeNfo> episodeNfos = <_EpisodeNfo>[];
    for (final String videoPath in videoPaths) {
      final XmlDocument? document = _readExternalSync(
        p.setExtension(videoPath, '.nfo'),
        generatedSha256ByKey,
      );
      if (document == null ||
          document.rootElement.name.local.toLowerCase() != 'episodedetails') {
        continue;
      }
      final int? assignedSeason = assignedSeasonByPath[videoPath];
      final LocalEpisodeKey? local = localEpisodeOfPath(
        videoPath,
        directorySeason: assignedSeason,
      );
      final int? season =
          assignedSeason ??
          _int(document, 'season') ??
          parseVideoFilename(p.basename(videoPath)).season ??
          local?.statedSeason;
      final int? episode = _int(document, 'episode') ?? local?.episode;
      if (season == null || episode == null) continue;
      episodeNfos.add(
        _EpisodeNfo(
          seasonNumber: season,
          metadata: VideoMetadataEpisode(
            seasonNumber: season,
            episodeNumber: episode,
            title: _text(document, 'title') ?? '',
            plot: _text(document, 'plot') ?? _text(document, 'outline'),
            airDate: _text(document, 'aired'),
            year: _int(document, 'year'),
            rating: _double(document, 'rating'),
            runtimeMinutes: _int(document, 'runtime'),
            ids: _ids(document),
            credits: _credits(document),
          ),
        ),
      );
    }
    if (workDocument == null && episodeNfos.isEmpty) return null;

    final XmlDocument? doc = workDocument;
    final String rootName = doc?.rootElement.name.local.toLowerCase() ?? '';
    final VideoMetadataMediaKind kind = rootName == 'movie'
        ? VideoMetadataMediaKind.movie
        : VideoMetadataMediaKind.tv;
    final List<VideoMetadataId> ids = doc == null
        ? const <VideoMetadataId>[]
        : _ids(doc);
    final VideoMetadataProviderKind provider = _provider(ids);
    final Map<int, List<VideoMetadataEpisode>> bySeason =
        <int, List<VideoMetadataEpisode>>{};
    for (final _EpisodeNfo value in episodeNfos) {
      bySeason
          .putIfAbsent(value.seasonNumber, () => <VideoMetadataEpisode>[])
          .add(value.metadata);
    }
    return VideoMetadataWork(
      provider: provider,
      kind: kind,
      title: doc == null
          ? fallbackTitle
          : (_text(doc, 'title') ?? fallbackTitle),
      originalTitle: doc == null ? null : _text(doc, 'originaltitle'),
      tagline: doc == null ? null : _text(doc, 'tagline'),
      year: doc == null ? null : _int(doc, 'year'),
      premiered: doc == null
          ? null
          : (_text(doc, 'premiered') ?? _text(doc, 'aired')),
      plot: doc == null ? null : (_text(doc, 'plot') ?? _text(doc, 'outline')),
      rating: doc == null ? null : _double(doc, 'rating'),
      ratingVotes: doc == null ? null : _int(doc, 'votes'),
      runtimeMinutes: doc == null ? null : _int(doc, 'runtime'),
      contentRating: doc == null ? null : _text(doc, 'mpaa'),
      status: doc == null ? null : _text(doc, 'status'),
      genres: doc == null ? const <String>[] : _texts(doc, 'genre'),
      studios: doc == null ? const <String>[] : _texts(doc, 'studio'),
      countries: doc == null ? const <String>[] : _texts(doc, 'country'),
      keywords: doc == null ? const <String>[] : _texts(doc, 'tag'),
      ids: ids,
      credits: doc == null ? const <VideoMetadataCredit>[] : _credits(doc),
      seasons:
          <VideoMetadataSeason>[
            for (final MapEntry<int, List<VideoMetadataEpisode>> entry
                in bySeason.entries)
              VideoMetadataSeason(
                seasonNumber: entry.key,
                title: 'Season ${entry.key}',
                episodeCount: entry.value.length,
                episodes: entry.value
                  ..sort(
                    (VideoMetadataEpisode a, VideoMetadataEpisode b) =>
                        a.episodeNumber.compareTo(b.episodeNumber),
                  ),
              ),
          ]..sort(
            (VideoMetadataSeason a, VideoMetadataSeason b) =>
                a.seasonNumber.compareTo(b.seasonNumber),
          ),
      rawPayload: <String, Object?>{
        'source': 'nfo',
        if (workPath != null) 'path': workPath,
      },
    );
  }

  static XmlDocument? _readExternalSync(
    String path,
    Map<String, String> generatedSha256ByKey,
  ) {
    final File file = File(path);
    if (!file.existsSync()) return null;
    try {
      final List<int> bytes = file.readAsBytesSync();
      final String norm = p.normalize(p.absolute(path));
      final String key = Platform.isWindows ? norm.toLowerCase() : norm;
      final String? recordedSha = generatedSha256ByKey[key];
      if (recordedSha != null &&
          sha256.convert(bytes).toString().toLowerCase() == recordedSha) {
        return null;
      }
      return XmlDocument.parse(utf8.decode(bytes));
    } on Object {
      return null;
    }
  }

  /// 同名 `.nfo`（作品级或 `episodedetails`）+ 自视频目录向上到来源根的
  /// `tvshow.nfo` / `movie.nfo`。
  static List<String> _workNfoCandidates(String root, String videoPath) {
    final List<String> candidates = <String>[p.setExtension(videoPath, '.nfo')];
    String directory = p.dirname(p.normalize(p.absolute(videoPath)));
    while (_inside(root, directory)) {
      candidates.add(p.join(directory, 'tvshow.nfo'));
      candidates.add(p.join(directory, 'movie.nfo'));
      if (p.equals(directory, root)) break;
      final String parent = p.dirname(directory);
      if (p.equals(parent, directory)) break;
      directory = parent;
    }
    return candidates;
  }

  Future<XmlDocument?> _readExternal(String path) async {
    final File file = File(path);
    if (!await file.exists()) return null;
    if (generatedArtifactChecker != null &&
        await generatedArtifactChecker!.isUnmodifiedGeneratedArtifact(
          p.normalize(p.absolute(path)),
        )) {
      return null;
    }
    try {
      return XmlDocument.parse(await file.readAsString());
    } on Object {
      return null;
    }
  }

  static bool _inside(String root, String candidate) =>
      p.equals(root, candidate) || p.isWithin(root, candidate);

  static String? _text(XmlDocument doc, String name) {
    for (final XmlElement element in doc.findAllElements(name)) {
      final String value = element.innerText.trim();
      if (value.isNotEmpty) return value;
    }
    return null;
  }

  static List<String> _texts(XmlDocument doc, String name) => <String>{
    for (final XmlElement element in doc.findAllElements(name))
      if (element.innerText.trim().isNotEmpty) element.innerText.trim(),
  }.toList(growable: false);

  static int? _int(XmlDocument doc, String name) =>
      int.tryParse(_text(doc, name) ?? '');

  static double? _double(XmlDocument doc, String name) =>
      double.tryParse(_text(doc, name) ?? '');

  static List<VideoMetadataId> _ids(XmlDocument doc) {
    final Map<String, VideoMetadataId> values = <String, VideoMetadataId>{};
    for (final XmlElement element in doc.findAllElements('uniqueid')) {
      final String? type = element.getAttribute('type')?.trim().toLowerCase();
      final String value = element.innerText.trim();
      if (type == null || type.isEmpty || value.isEmpty) continue;
      values[type] = VideoMetadataId(
        type: type,
        value: value,
        isDefault: element.getAttribute('default')?.toLowerCase() == 'true',
      );
    }
    for (final String type in const <String>[
      'anidb',
      'tmdb',
      'tvdb',
      'imdb',
      'bangumi',
      'anilist',
      'douban',
    ]) {
      final String? value = _text(doc, '${type}id');
      if (value != null) {
        values.putIfAbsent(
          type,
          () => VideoMetadataId(type: type, value: value),
        );
      }
    }
    return values.values.toList(growable: false);
  }

  static VideoMetadataProviderKind _provider(List<VideoMetadataId> ids) {
    for (final VideoMetadataId id in ids.where(
      (VideoMetadataId value) => value.isDefault,
    )) {
      if (id.type == VideoMetadataProviderKind.anidb.name) {
        return VideoMetadataProviderKind.anidb;
      }
    }
    if (ids.any(
      (VideoMetadataId id) => id.type == VideoMetadataProviderKind.anidb.name,
    )) {
      return VideoMetadataProviderKind.anidb;
    }
    // Other IDs remain readable cross references, but a local sidecar cannot
    // promote a supplemental or retired source to canonical identity owner.
    return VideoMetadataProviderKind.local;
  }

  static List<VideoMetadataCredit> _credits(XmlDocument doc) {
    final List<VideoMetadataCredit> result = <VideoMetadataCredit>[];
    for (final XmlElement element in doc.findAllElements('director')) {
      final String name = element.innerText.trim();
      if (name.isEmpty) continue;
      result.add(
        VideoMetadataCredit(
          kind: VideoMetadataCreditKind.director,
          person: VideoMetadataPerson(name: name),
          order: result.length,
        ),
      );
    }
    for (final XmlElement element in doc.findAllElements('credits')) {
      final String name = element.innerText.trim();
      if (name.isEmpty) continue;
      result.add(
        VideoMetadataCredit(
          kind: VideoMetadataCreditKind.writer,
          person: VideoMetadataPerson(name: name),
          order: result.length,
        ),
      );
    }
    for (final XmlElement actor in doc.findAllElements('actor')) {
      String? child(String name) {
        final Iterable<XmlElement> nodes = actor.findElements(name);
        return nodes.isEmpty ? null : nodes.first.innerText.trim();
      }

      final String? name = child('name');
      if (name == null || name.isEmpty) continue;
      final String type = child('type')?.toLowerCase() ?? '';
      final String? role = child('role');
      result.add(
        VideoMetadataCredit(
          kind: type.contains('voice')
              ? VideoMetadataCreditKind.voiceActor
              : type.contains('guest')
              ? VideoMetadataCreditKind.guest
              : VideoMetadataCreditKind.actor,
          person: VideoMetadataPerson(
            name: name,
            profileUrl: child('thumb'),
            ids: <VideoMetadataId>[
              if (child('tmdbid') case final String id when id.isNotEmpty)
                VideoMetadataId(type: 'tmdb', value: id),
            ],
          ),
          character: role == null || role.isEmpty
              ? null
              : VideoMetadataCharacter(name: role),
          language: child('language'),
          order: int.tryParse(child('order') ?? '') ?? result.length,
        ),
      );
    }
    return result;
  }
}

VideoMetadataWork mergeNfoAuthority(
  VideoMetadataWork nfo,
  VideoMetadataWork online,
) => online.copyWith(
  title: nfo.title,
  originalTitle: nfo.originalTitle ?? online.originalTitle,
  tagline: nfo.tagline ?? online.tagline,
  year: nfo.year ?? online.year,
  premiered: nfo.premiered ?? online.premiered,
  plot: nfo.plot ?? online.plot,
  rating: nfo.rating ?? online.rating,
  ratingVotes: nfo.ratingVotes ?? online.ratingVotes,
  runtimeMinutes: nfo.runtimeMinutes ?? online.runtimeMinutes,
  contentRating: nfo.contentRating ?? online.contentRating,
  status: nfo.status ?? online.status,
  genres: nfo.genres.isEmpty ? online.genres : nfo.genres,
  studios: nfo.studios.isEmpty ? online.studios : nfo.studios,
  countries: nfo.countries.isEmpty ? online.countries : nfo.countries,
  keywords: nfo.keywords.isEmpty ? online.keywords : nfo.keywords,
  ids: <VideoMetadataId>{
    for (final VideoMetadataId id in nfo.ids)
      if (id.type.trim().toLowerCase() != 'tmdb' || nfo.kind == online.kind) id,
    ...online.ids,
  }.toList(),
  credits: nfo.credits.isEmpty ? online.credits : nfo.credits,
  seasons: _mergeNfoSeasons(nfo.seasons, online.seasons),
);

List<VideoMetadataSeason> _mergeNfoSeasons(
  List<VideoMetadataSeason> nfoSeasons,
  List<VideoMetadataSeason> onlineSeasons,
) {
  if (nfoSeasons.isEmpty) return onlineSeasons;
  if (onlineSeasons.isEmpty) return nfoSeasons;

  final Map<int, VideoMetadataSeason> nfoByNumber = <int, VideoMetadataSeason>{
    for (final VideoMetadataSeason season in nfoSeasons)
      season.seasonNumber: season,
  };
  final List<VideoMetadataSeason> merged = <VideoMetadataSeason>[
    for (final VideoMetadataSeason online in onlineSeasons)
      if (nfoByNumber.remove(online.seasonNumber)
          case final VideoMetadataSeason nfo)
        online.copyWith(
          episodes: _mergeNfoEpisodes(nfo.episodes, online.episodes),
        )
      else
        online,
    ...nfoByNumber.values,
  ];
  merged.sort(
    (VideoMetadataSeason a, VideoMetadataSeason b) =>
        a.seasonNumber.compareTo(b.seasonNumber),
  );
  return merged;
}

List<VideoMetadataEpisode> _mergeNfoEpisodes(
  List<VideoMetadataEpisode> nfoEpisodes,
  List<VideoMetadataEpisode> onlineEpisodes,
) {
  if (nfoEpisodes.isEmpty) return onlineEpisodes;
  if (onlineEpisodes.isEmpty) return nfoEpisodes;

  final Map<int, VideoMetadataEpisode> nfoByNumber =
      <int, VideoMetadataEpisode>{
        for (final VideoMetadataEpisode episode in nfoEpisodes)
          episode.episodeNumber: episode,
      };
  final List<VideoMetadataEpisode> merged = <VideoMetadataEpisode>[
    for (final VideoMetadataEpisode online in onlineEpisodes)
      if (nfoByNumber.remove(online.episodeNumber)
          case final VideoMetadataEpisode nfo)
        online.copyWith(
          title: nfo.title.isEmpty ? online.title : nfo.title,
          plot: nfo.plot ?? online.plot,
          airDate: nfo.airDate ?? online.airDate,
          year: nfo.year ?? online.year,
          absoluteNumber: nfo.absoluteNumber ?? online.absoluteNumber,
          rating: nfo.rating ?? online.rating,
          ratingVotes: nfo.ratingVotes ?? online.ratingVotes,
          runtimeMinutes: nfo.runtimeMinutes ?? online.runtimeMinutes,
          ids: <VideoMetadataId>{...nfo.ids, ...online.ids}.toList(),
          credits: nfo.credits.isEmpty ? online.credits : nfo.credits,
          images: nfo.images.isEmpty ? online.images : nfo.images,
        )
      else
        online,
    ...nfoByNumber.values,
  ];
  merged.sort(
    (VideoMetadataEpisode a, VideoMetadataEpisode b) =>
        a.episodeNumber.compareTo(b.episodeNumber),
  );
  return merged;
}

class _EpisodeNfo {
  const _EpisodeNfo({required this.seasonNumber, required this.metadata});

  final int seasonNumber;
  final VideoMetadataEpisode metadata;
}
