/// 用户给目录指定的季号（`video_directory_seasons`）的唯一读取口。
///
/// 一个目录指定了第几季，里面现有的和以后新增的文件就都是那一季（0 = 特别篇），集号照旧看
/// 文件名。先后：逐文件指定的季集 > 目录指定 > 文件名、目录名、资料源推断出的一切季号。目录
/// 嵌套时最近的一层说了算。
///
/// 解析季号的入口（`localEpisodeOfPath`、`parseVideoPath`、`localEpisodeKeyFor`）都要求把查到
/// 的季号交进去，所以刮削、绑定、分栏、下载、字幕问的是同一个答案。
library;

import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_engine/media/video/disc/disc_format.dart'
    show discRootForMemberPath;
import 'package:fushi_engine/media/video/external_video.dart'
    show normalizeVideoPath;

/// 与媒体服务器配对时，按单文件指定、目录指定的顺序确定本地身份。
final class VideoEpisodeAssignments {
  const VideoEpisodeAssignments(this.directories, this.pins);

  static const VideoEpisodeAssignments none = VideoEpisodeAssignments(
    AssignedDirectorySeasons.none,
    <String, (int, int)>{},
  );
  final AssignedDirectorySeasons directories;
  final Map<String, (int, int)> pins;

  static Future<VideoEpisodeAssignments> load(FushiDatabase db) async =>
      VideoEpisodeAssignments(
        await AssignedDirectorySeasons.load(db),
        await db.getAllPinnedVideoEpisodes(),
      );
}

/// 一个文件归哪条目录指定管。
typedef DirectorySeasonAssignment = ({StoredPath directory, int season});

/// 目录指定的一份快照。
final class AssignedDirectorySeasons {
  const AssignedDirectorySeasons._(this._byKey);

  /// 按库里的行构造。同一个目录有几种库内写法时，后写的算数。
  factory AssignedDirectorySeasons.of(Iterable<VideoDirectorySeasonRow> rows) {
    final List<VideoDirectorySeasonRow> ordered = rows.toList()
      ..sort(
        (VideoDirectorySeasonRow a, VideoDirectorySeasonRow b) =>
            a.updatedAt.compareTo(b.updatedAt),
      );
    final Map<String, List<VideoDirectorySeasonRow>> byKey =
        <String, List<VideoDirectorySeasonRow>>{};
    for (final VideoDirectorySeasonRow row in ordered) {
      final String? key = _keyOf(row.directoryPath);
      if (key == null) continue;
      (byKey[key] ??= <VideoDirectorySeasonRow>[]).add(row);
    }
    return byKey.isEmpty ? none : AssignedDirectorySeasons._(byKey);
  }

  /// 一条都没有。
  static const AssignedDirectorySeasons none = AssignedDirectorySeasons._(
    <String, List<VideoDirectorySeasonRow>>{},
  );

  /// 读库里现在的全部目录指定。
  static Future<AssignedDirectorySeasons> load(FushiDatabase database) async =>
      AssignedDirectorySeasons.of(await database.getVideoDirectorySeasons());

  final Map<String, List<VideoDirectorySeasonRow>> _byKey;

  bool get isEmpty => _byKey.isEmpty;

  /// [videoPath] 所在目录（最近的一层）指定的季号；没有指定为 null。
  int? seasonOf(StoredPath? videoPath) => assignmentFor(videoPath)?.season;

  /// 同 [seasonOf]，手里只有本机绝对路径时用。空串、网络地址返回 null。
  int? seasonOfLocal(String localPath) =>
      _byKey.isEmpty || localPath.isEmpty || StoredPath.looksLikeUri(localPath)
      ? null
      : _assignmentAbove(_keyOfText(localPath))?.season;

  /// [videoPath] 归哪条指定管；没有为 null。
  DirectorySeasonAssignment? assignmentFor(StoredPath? videoPath) =>
      _byKey.isEmpty || videoPath == null
      ? null
      : _assignmentAbove(_keyOf(videoPath));

  DirectorySeasonAssignment? _assignmentAbove(String? key) {
    while (key != null) {
      key = _parentKeyOf(key);
      if (_byKey[key]?.last case final VideoDirectorySeasonRow row) {
        return (directory: row.directoryPath, season: row.seasonNumber);
      }
    }
    return null;
  }

  /// [directory] 自己（不看外层）指定的季号；没有为 null。
  int? ownSeasonOf(StoredPath directory) =>
      _byKey[_keyOf(directory)]?.last.seasonNumber;

  /// 库里说的是 [directory] 这个目录的全部写法（改、取消时一并处理）。
  List<StoredPath> spellingsOf(StoredPath directory) => <StoredPath>[
    for (final VideoDirectorySeasonRow row
        in _byKey[_keyOf(directory)] ?? const <VideoDirectorySeasonRow>[])
      row.directoryPath,
  ];

  /// [videos] 里归本快照管的文件：`bookUid → 季号`。
  Map<String, int> seasonsOf(Iterable<VideoBookRow> videos) => _byKey.isEmpty
      ? const <String, int>{}
      : <String, int>{
          for (final VideoBookRow video in videos)
            video.bookUid: ?seasonOf(video.videoPath),
        };

  /// [videos] 里在 [directory] 下面（不论隔几层）的文件数。
  static int videosUnder(StoredPath directory, Iterable<VideoBookRow> videos) {
    final String? prefix = _keyOf(directory);
    if (prefix == null) return 0;
    return videos
        .where(
          (VideoBookRow video) =>
              video.videoPath != null &&
              (_keyOf(video.videoPath!)?.startsWith('$prefix/') ?? false),
        )
        .length;
  }

  /// 比较用的键：同一个目录不论库里写成来源路径、受管路径还是外部路径都一样。本机解析不了的
  /// 按库内文本比；网络地址没有本机目录，返回 null。
  static String? _keyOf(StoredPath path) {
    if (path is UriPath) return null;
    return _keyOfText(rootRegistry.tryResolve(path) ?? path.encode());
  }

  static String _keyOfText(String path) {
    final String text = normalizeVideoPath(
      path,
    ).replaceFirst(_trailingSlashes, '');
    return _windowsPath.hasMatch(text) ? text.toLowerCase() : text;
  }

  static String? _parentKeyOf(String key) {
    final int slash = key.lastIndexOf('/');
    return slash < 0 ? null : key.substring(0, slash);
  }

  static final RegExp _trailingSlashes = RegExp(r'/+$');
  static final RegExp _windowsPath = RegExp(r'^(?:[A-Za-z]:(?:/|$)|//)');
}

/// [videoPath] 可以指定季号的那个目录：文件所在的目录；原盘成员是整张盘。网络地址、本机解析
/// 不了的路径没有，返回 null。
StoredPath? assignableDirectoryOf(StoredPath videoPath) {
  if (videoPath is UriPath) return null;
  final String? local = rootRegistry.tryResolve(videoPath);
  if (local == null) return null;
  final String directory = discRootForMemberPath(local) ?? p.dirname(local);
  return directory == local || directory == '.'
      ? null
      : rootRegistry.toStored(directory);
}

/// [videos] 里季号由目录指定决定的文件：`bookUid → 季号`。逐文件指定过季集的不在里面——那个更
/// 优先。没有任何目录指定时不查别的表。
Future<Map<String, int>> assignedDirectorySeasonsOf(
  FushiDatabase database,
  Iterable<VideoBookRow> videos,
) async {
  final Map<String, int> seasons = (await AssignedDirectorySeasons.load(
    database,
  )).seasonsOf(videos);
  if (seasons.isEmpty) return seasons;
  final Set<String> pinned = (await database.getVideoEpisodeBindingOverrides(
    seasons.keys,
  )).keys.toSet();
  return <String, int>{
    for (final MapEntry<String, int> entry in seasons.entries)
      if (!pinned.contains(entry.key)) entry.key: entry.value,
  };
}

/// 自动分组、排序和整理时，目录规则下的文件也要尊重优先级更高的逐文件指定。
/// 只有目录指定的仍从文件名读集号。一次批量查完，避免在排序比较器内反复解析路径。
Future<Map<String, (int, int?)>> episodesInAssignedDirectories(
  FushiDatabase database,
  Iterable<VideoBookRow> videos,
) async {
  final Map<String, int> seasons = (await AssignedDirectorySeasons.load(
    database,
  )).seasonsOf(videos);
  if (seasons.isEmpty) return const <String, (int, int?)>{};
  final Map<String, (int, int)> pins = await database.getPinnedVideoEpisodes(
    seasons.keys,
  );
  return <String, (int, int?)>{
    for (final MapEntry<String, int> entry in seasons.entries)
      entry.key: pins[entry.key] ?? (entry.value, null),
  };
}

/// 给 [directory] 指定季号；[seasonNumber] 为 null = 取消。返回因此换了季号的文件，它们已有的绑定
/// 要重新刮削才跟着更新。逐文件指定过季集的不在里面：那个更优先，目录怎么指定都不动它。
Future<List<String>> assignDirectorySeason(
  FushiDatabase database, {
  required StoredPath directory,
  required int? seasonNumber,
}) async {
  final List<String> changed = await database.transaction(() async {
    final AssignedDirectorySeasons before = await AssignedDirectorySeasons.load(
      database,
    );
    final List<StoredPath> spellings = before.spellingsOf(directory);
    if (seasonNumber == null) {
      await database.clearVideoDirectorySeasons(<StoredPath>[
        directory,
        ...spellings,
      ]);
    } else {
      await database.setVideoDirectorySeason(
        directory,
        seasonNumber: seasonNumber,
        aliases: spellings,
      );
    }
    final AssignedDirectorySeasons after = await AssignedDirectorySeasons.load(
      database,
    );
    final List<String> affected = <String>[
      for (final ({String bookUid, StoredPath? videoPath}) video
          in await database.videoBookStoredPaths())
        if (before.seasonOf(video.videoPath) != after.seasonOf(video.videoPath))
          video.bookUid,
    ];
    final Set<String> pinned = (await database.getVideoEpisodeBindingOverrides(
      affected,
    )).keys.toSet();
    return <String>[
      for (final String uid in affected)
        if (!pinned.contains(uid)) uid,
    ];
  });
  database.notifyVideoLibraryChanged();
  return changed;
}
