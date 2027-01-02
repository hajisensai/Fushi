import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:fushi_engine/media/media_extensions.dart';
import 'package:fushi_engine/media/video/disc/disc_format.dart'
    show isDiscMemberPath;
import 'package:fushi_engine/media/video/disc/disc_release_set.dart'
    show isGenericDiscDirectoryName;
import 'package:fushi_engine/media/video/scraper/title_normalizer.dart';
import 'package:fushi_engine/media/video/external_video.dart'
    show decodedSourceBasename;
import 'package:fushi_engine/media/video/scraper/filename_parser.dart';
import 'package:fushi_engine/media/video/scraper/scraper_types.dart';
export 'package:fushi_engine/media/media_extensions.dart' show kVideoExtensions;
import 'package:fushi_engine/media/collections/shelf_sort.dart'
    show naturalCompare;
import 'package:fushi_engine/storage/long_path_tree.dart';

/// 从视频文件名解析出的元信息：系列名 + 季 + 集号（Jellyfin / anitomy 式轻量实现）。
///
/// [series] 永不为空（识别不出集号时整名作系列，按单片处理）。[season] / [episode]
/// 识别不出为 null。纯数据，便于单测。
class VideoNameInfo {
  const VideoNameInfo({
    required this.series,
    this.season,
    this.trailingSeason,
    this.episode,
    this.isMovieHint = false,
    this.movieOrdinal,
    this.year,
  });

  /// 系列/番剧名（去字幕组 tag / 画质 / 集号后的可读主干）。
  final String series;

  /// 季号（1-based）；未识别为 null。[parseVideoFilename] 给出的是文件名上**明写**的，
  /// [parseVideoPath] 还采纳了没核对过的线索。
  final int? season;

  /// 作品名末尾的裸数字（`Show 2 - 01` 的 2、`Babylon 5 - 01` 的 5）：是季号还是作品名的一部分，
  /// 光看文件名分不出来，只是线索（见 [ParsedMediaName.trailingSeason]）。[series] 里已经去掉它。
  final int? trailingSeason;

  /// 把线索当真的季号：只给没有资料可核对、又不会拿结果去绑分集 / 定存放位置的地方用（分组、
  /// 排序、与别的文件名互相比对）。
  int? get presumedSeason => season ?? trailingSeason;

  /// 不去掉末尾数字的作品名（`Babylon 5`）。
  String get numberedSeries =>
      trailingSeason == null ? series : '$series $trailingSeason';

  /// 集号；未识别为 null（此时分组按单片处理）。带电影提示的文件恒为 null（见
  /// [isMovieHint]），除非文件名用 `{[e=N]}` 显式指定了集号。
  final int? episode;

  /// 文件名带电影关键词（`Movie` / `劇場版` / `剧场版`…，引擎 [ParsedMediaName.isMovieHint]）。
  ///
  /// 「电影提示下的序号不是集号」只在这里判一次（BUG-6277）：`Doraemon Movie 01 (1980)`
  /// 里的 `01` 是第几部剧场版，引擎解成集号后放进 [movieOrdinal]，[episode] 留空。
  /// 分组（[groupVideosIntoPlaylists]）、刮削计划、刮削形态判据、下载整理都只看
  /// [episode]，不再各自补「除非带电影提示」的特例。
  final bool isMovieHint;

  /// 带电影提示时引擎解出的序号（第几部剧场版）；不是集号，只用来区分同一系列的
  /// 各部电影（[videoGroupingSeries]）。
  final int? movieOrdinal;

  /// 文件名里的年份（`(1980)`）。
  final int? year;

  @override
  String toString() =>
      'VideoNameInfo(series: $series, season: $season, '
      'trailingSeason: $trailingSeason, '
      'episode: $episode, isMovieHint: $isMovieHint, '
      'movieOrdinal: $movieOrdinal, year: $year)';
}

/// 归组用的系列名：剧集文件就是 [VideoNameInfo.series]；带电影提示的文件是独立的
/// 一部电影，系列名后接年份（没有年份时接剧场版序号）——同一目录里 `Doraemon Movie
/// 01 (1980)` … `Movie 30 (2010)` 是 16 部电影，不是一部剧的 16 集（BUG-6277）。
/// 年份和序号都没有的（`劇場版 Show 前編` / `後編` 这类分上下部的同一部电影）照旧
/// 按系列名归在一起。
String videoGroupingSeries(VideoNameInfo info) {
  if (!info.isMovieHint) return info.series;
  if (info.year case final int year) return '${info.series} ($year)';
  if (info.movieOrdinal case final int ordinal) {
    return '${info.series} #$ordinal';
  }
  return info.series;
}

/// 解析视频文件名（可带或不带扩展名）→ [VideoNameInfo]。纯函数，无 IO。
///
/// G10 第二步：本函数是刮削端规则引擎 [FilenameParser.parse] 的**窄化适配**——
/// 此前这里另持一套完整规则引擎，同一文件名两边可能解出不同集数（分组显示第 5
/// 集、刮削按第 3 集查）。现在单引擎单真相：[ParsedMediaName.title] 作系列名
/// （引擎解不出标题时退回整个 stem，保持「series 永不为空」契约），
/// season / episode 原样映射；副标题装饰（`～xxx～` / ` - xxx`）与电影关键词
/// （`Movie` / `剧场版`）由引擎剥离，不再留在系列名里。
VideoNameInfo parseVideoFilename(String filename) =>
    parseVideoFilenames(<String>[filename]).single;

/// 批量 [parseVideoFilename]：规则引擎只跨一次 FFI，结果与 [filenames] 一一对应。
List<VideoNameInfo> parseVideoFilenames(List<String> filenames) {
  if (filenames.isEmpty) return const <VideoNameInfo>[];
  return _parseVideoFilenamesWithRaw(filenames).infos;
}

({List<VideoNameInfo> infos, List<ParsedMediaName> parsed})
_parseVideoFilenamesWithRaw(List<String> filenames) {
  if (filenames.isEmpty) {
    return (infos: const <VideoNameInfo>[], parsed: const <ParsedMediaName>[]);
  }
  // MoviePilot/Emby style identity blocks are matching directives, not part
  // of the display title. Keep the original path for the metadata resolver,
  // but strip the block before filename parsing and honor explicit S/E values.
  final List<String> stripped = <String>[
    for (final String filename in filenames)
      filename.replaceAll(_explicitIdentityBlock, ' '),
  ];
  final List<ParsedMediaName> parsed = FilenameParser.parseAll(stripped);
  return (
    infos: <VideoNameInfo>[
      for (int i = 0; i < filenames.length; i++)
        _videoNameInfoOf(filenames[i], stripped[i], parsed[i]),
    ],
    parsed: parsed,
  );
}

final RegExp _explicitIdentityBlock = RegExp(r'\{\[([^\]]+)\]\}');

VideoNameInfo _videoNameInfoOf(
  String filename,
  String parsedFilename,
  ParsedMediaName parsed,
) {
  final RegExpMatch? explicit = _explicitIdentityBlock.firstMatch(filename);
  int? explicitNumber(String shortName, String longName) {
    final String? body = explicit?.group(1);
    if (body == null) return null;
    return int.tryParse(
      RegExp(
            '(?:^|;)\\s*(?:$shortName|$longName)\\s*=\\s*(\\d+)',
            caseSensitive: false,
          ).firstMatch(body)?.group(1) ??
          '',
    );
  }

  return VideoNameInfo(
    series: parsed.title.isNotEmpty
        ? parsed.title
        : _fallbackSeries(parsedFilename),
    season: explicitNumber('s', 'season') ?? parsed.season,
    trailingSeason: parsed.trailingSeason,
    episode:
        explicitNumber('e', 'episode') ??
        (parsed.isMovieHint ? null : parsed.episode),
    isMovieHint: parsed.isMovieHint,
    movieOrdinal: parsed.isMovieHint ? parsed.episode : null,
    year: parsed.year,
  );
}

/// 解析**完整路径** → [VideoNameInfo]：文件名照旧走 [parseVideoFilename]，只在
/// 「解出了集号、但没解出季号」时把季号回落到目录名（BUG-1543）。纯函数，无 IO。
///
/// `Show/Season 2/Show - 01.mkv`、`Show/S02/01.mkv` 这类**季目录**布局里，季号只
/// 写在目录上、文件名一个字都没有；只看 basename 的旧口径把整部番全判成第 1 季，
/// 分季 tab 和「按季拆分」自然什么也分不出来。
///
/// 回落只在剧集文件上生效（`info.episode != null`）：电影目录 `Ip Man 2/xxx.mkv`
/// 没有集号，季语义不成立，保持原样不动。先取目录名上属于这部作品的季号，没有再取文件名末尾
/// 的裸数字，最后是父目录上的线索（规则见 [_directorySeasonOf]）。
///
/// 线索在这里不经核对就采纳，所以本函数只给没有刮削结果可问的显示 / 分组用：有结果的先问
/// 结果（分栏见 `loadCollectionSections`）；要拿季集去绑分集、比对库存的一律用
/// [localEpisodeOfPath]。
///
/// [directorySeason] 是用户给所在目录指定的季号（`AssignedDirectorySeasons.seasonOf`，没有为
/// null）：有集号的文件，季号就是它。
VideoNameInfo parseVideoPath(String path, {required int? directorySeason}) {
  final VideoNameInfo info = _fileNameInfoOf(path);
  if (info.episode == null) return info;
  if (directorySeason == null && info.season != null) return info;
  final int? season;
  if (directorySeason != null) {
    season = directorySeason;
  } else {
    final (:int? stated, :VideoSeasonHint? hint) = _directorySeasonOf(path);
    season =
        stated ??
        info.trailingSeason ??
        (hint != null && hint.adjacent ? hint.season : null);
  }
  if (season == null) return info;
  return VideoNameInfo(
    series: info.series,
    season: season,
    trailingSeason: info.trailingSeason,
    episode: info.episode,
    isMovieHint: info.isMovieHint,
    movieOrdinal: info.movieOrdinal,
    year: info.year,
  );
}

/// 季号线索：文件名或目录名上写着季号，但光看路径不能确定说的是**这部作品**的季。它是证据，不是
/// 结论：核对得上是季号，核对出反证的作废，两样都没有就一直是「未定」（见
/// [LocalEpisodeKey.undecided]），不能当成「没写」。
class VideoSeasonHint {
  const VideoSeasonHint({
    required this.title,
    required this.season,
    required this.marked,
    required this.written,
    required this.adjacent,
    this.fromFileName = false,
    this.outer,
  });

  /// 这个季号从属的名字；核对时看它是不是这部作品的名字。
  final String title;
  final int season;

  /// true = 有季标记（`Season 2` / `第2季`），只是从属的名字与文件上的作品名对不上
  /// （译名、缩写、归档目录），或文件名根本没写作品名；false = 名字末尾一个裸数字，可能就
  /// 是作品名的一部分。
  final bool marked;

  /// 写着季号的那一段名字，给说明文案用；写着同一段名字的文件一起判。
  final String written;

  /// true = 写在文件名上，false = 写在目录名上。
  final bool fromFileName;

  /// 这条核对不上时再看的下一条：文件名末尾有个裸数字，目录上还另写着季号。
  final VideoSeasonHint? outer;

  /// 连着末尾数字的整串名字（`Babylon 5`）：裸数字的线索说的也可能就是这个作品名。
  String get numberedTitle => '$title $season';

  /// 文件直接放在这个目录里。隔着一层盘目录的，没有资料可核对的显示 / 分组不采纳。
  final bool adjacent;
}

/// 目录名只写了年份（`2024年第2季` / `2024 Season 2`）：从属于年份的「第 N 季」是播出
/// 季度，不是任何作品的季号。
final RegExp _leadingYear = RegExp(r'^[\s\[(【（]*(?:19|20)\d{2}(?!\d)');
final RegExp _bareYear = RegExp(r'^(?:(?:19|20)\d{2}\s*年?)?$');

/// 目录名上的季号。[stated] 是按路径结构看属于这部作品的季号；[hint] 是还要核对的线索。
/// 两者同时有 = 文件名没写作品名，「目录名就是作品名」只是推定，知道作品是谁之后要复核。
///
/// 目录名写着「第 2」只说明**某个东西**是第 2——可能是这部作品的季（`Show Season 2/`），
/// 也可能是播出季度、归档分卷、别的作品（`2024年第2季/`、`Part 2/`）。所以季号要看它从属于
/// 谁：季标记前后剩下的名字，剥完什么都不剩（`Season 2/`）时是上一层目录的名字。从属的名字
/// 就是文件上写的作品名才算数；对不上的只当线索。文件与写季号的目录之间隔着一层写了名字的
/// 目录时，那一层已经说明了作品是谁，外面的数字不是线索。
///
/// 文件名上的作品名末尾带裸数字时（`Babylon 5 - 01`），数字算不算在作品名里还不知道：从属的名字
/// 等于带数字的整串，或者等于去掉数字的、而且季号正好就是那个数字，都算对得上。
({int? stated, VideoSeasonHint? hint}) _directorySeasonOf(String path) {
  const ({int? stated, VideoSeasonHint? hint}) none = (
    stated: null,
    hint: null,
  );
  final List<String> segments = _pathSegments(path);
  if (segments.length < 2) return none;
  // 0 = 文件，1 = 父目录，2 = 祖父目录，3 = 曾祖父目录（只用来问名字）。
  final List<String> names = <String>[
    for (int up = 1; up <= 4 && up <= segments.length; up++)
      _decodedSegment(path, segments[segments.length - up]),
  ];
  final List<ParsedMediaName> parsed = FilenameParser.parseAll(names);
  final int level = parsed[1].season != null
      ? 1
      : (parsed.length > 2 && parsed[2].season != null ? 2 : 0);
  if (level == 0) {
    final TrailingSeason? trailing = FilenameParser.takeTrailingNumericSeason(
      parsed[1].title,
    );
    return trailing == null
        ? none
        : (
            stated: null,
            hint: VideoSeasonHint(
              title: trailing.title,
              season: trailing.season,
              marked: false,
              written: names[1],
              adjacent: true,
            ),
          );
  }
  final int season = parsed[level].season!;
  final String betweenTitle =
      level == 2 && !isGenericDiscDirectoryName(names[1])
      ? parsed[1].title.trim()
      : '';
  final String written = parsed[level].title.trim();
  final bool ownerIsAbove = written.isEmpty;
  final String owner = ownerIsAbove && parsed.length > level + 1
      ? parsed[level + 1].title.trim()
      : written;
  final String fileWork = parsed[0].title.trim();
  final String work = fileWork.isEmpty ? betweenTitle : fileWork;
  final int? number = fileWork.isEmpty ? null : parsed[0].trailingSeason;
  if (work.isNotEmpty) {
    final [
      String workKey,
      String numberedKey,
      String ownerKey,
      String directoryKey,
    ] = TitleNormalizer.normalizeAll(<String>[
      work,
      number == null ? '' : '$work $number',
      owner,
      names[level],
    ]);
    // 纯数字的作品名（`86 第2季/`）会被规则引擎连同季标记一起剥掉，从目录原名上认。
    bool owns(String key) =>
        key == ownerKey || (ownerIsAbove && directoryKey.startsWith('$key '));
    if ((numberedKey.isNotEmpty && owns(numberedKey)) ||
        ((number == null || number == season) && owns(workKey))) {
      return (stated: season, hint: null);
    }
    if (betweenTitle.isNotEmpty) return none;
  }
  if (_leadingYear.hasMatch(names[level]) && _bareYear.hasMatch(written)) {
    return none;
  }
  final VideoSeasonHint hint = VideoSeasonHint(
    title: owner,
    season: season,
    marked: true,
    written: names[level],
    adjacent: level == 1,
  );
  return (stated: work.isEmpty ? season : null, hint: hint);
}

/// 目录名上属于这部作品的季号，没有返回 null（规则见 [_directorySeasonOf]）。没有集号的文件也能问；
/// 有集号的一律用 [localEpisodeOfPath]，季号来源一并带出来。
int? directorySeasonOfVideoPath(String path) => _directorySeasonOf(path).stated;

/// [LocalEpisodeKey] 的季号从哪来。
enum VideoSeasonSource {
  /// 不是从路径解析的：用户指定，或刮削已经折算成卡片编号。
  assigned,

  /// 用户给所在目录指定的季号；集号还是从文件名来的。
  assignedDirectory,

  /// 文件名明写着，或文件名上的线索已经核对确认。
  fileName,

  /// 目录名写着这部作品的季号，或目录上的线索已经核对确认。
  directory,

  /// 未定：路径上只有一条没核对过的线索（[LocalEpisodeKey.hint]）。
  hint,

  /// 哪里都没写（或线索被反证推翻），缺省第 1 季。
  unspecified,
}

/// 一个本地文件的 (季, 集) 键，带着季号的来源。
///
/// 唯一的产出入口是 [localEpisodeOfPath]（刮削侧经 `localEpisodeKeyFor` 叠加覆盖）。来源
/// 跟着键走，下游不再拿路径或「有没有覆盖」去反推季号是哪来的。
///
/// 季号有三种状态：**确定**（[statedSeason] 非空、[hint] 为空）、**未定**
/// （[undecided]：有线索、没有结论，[season] 只是暂按的季号）、**确实没写**
/// （[VideoSeasonSource.unspecified]）。
class LocalEpisodeKey {
  const LocalEpisodeKey(this.season, this.episode, this.source, {this.hint});

  LocalEpisodeKey.assigned((int, int) key)
    : this(key.$1, key.$2, VideoSeasonSource.assigned);

  final int season;
  final int episode;
  final VideoSeasonSource source;

  /// 还没有结论的季号线索。来源是 [VideoSeasonSource.directory] 而仍带着它 = 文件名没写
  /// 作品名，「目录名就是作品名」是推定的，知道作品是谁之后要复核。
  final VideoSeasonHint? hint;

  /// [hint] 与它后面的各条（[VideoSeasonHint.outer]），按先后。
  Iterable<VideoSeasonHint> get hints sync* {
    for (VideoSeasonHint? next = hint; next != null; next = next.outer) {
      yield next;
    }
  }

  (int, int) get key => (season, episode);

  /// 季号还没有结论：[season] 是暂按的，可能是线索上的季号，也可能是缺省的第 1 季。
  bool get undecided => source == VideoSeasonSource.hint;

  /// 有依据的季号；季号是缺省值或未定时为 null。
  int? get statedSeason => switch (source) {
    VideoSeasonSource.assigned ||
    VideoSeasonSource.assignedDirectory ||
    VideoSeasonSource.fileName ||
    VideoSeasonSource.directory => season,
    VideoSeasonSource.hint || VideoSeasonSource.unspecified => null,
  };

  /// 换集号，季号与来源不变。
  LocalEpisodeKey withEpisode(int episode) =>
      LocalEpisodeKey(season, episode, source, hint: hint);

  /// 核对出 [confirmed]（[hints] 里的一条，缺省第一条）就是季号。
  LocalEpisodeKey confirmHint([VideoSeasonHint? confirmed]) =>
      switch (confirmed ?? hint) {
        null => this,
        final VideoSeasonHint hint => LocalEpisodeKey(
          hint.season,
          episode,
          hint.fromFileName
              ? VideoSeasonSource.fileName
              : VideoSeasonSource.directory,
        ),
      };

  /// 前面几条线索已被推翻，从 [open]（[hints] 里的一条）起还没有结论。
  LocalEpisodeKey keepHint(VideoSeasonHint open) =>
      LocalEpisodeKey(season, episode, source, hint: open);

  /// 核对出 [hint] 说的不是季号。
  LocalEpisodeKey rejectHint() => hint == null
      ? this
      : LocalEpisodeKey(1, episode, VideoSeasonSource.unspecified);

  /// 核对不出结论：线索留着，暂按第 [season] 季。
  LocalEpisodeKey leaveUndecided(int season) => hint == null
      ? this
      : LocalEpisodeKey(season, episode, VideoSeasonSource.hint, hint: hint);

  @override
  bool operator ==(Object other) =>
      other is LocalEpisodeKey &&
      other.season == season &&
      other.episode == episode &&
      other.source == source;

  @override
  int get hashCode => Object.hash(season, episode, source);

  @override
  String toString() => 'LocalEpisodeKey($key, ${source.name})';
}

/// 从完整路径解析本地文件的 (季, 集) 键；解不出集号返回 null。纯函数，无 IO。
///
/// 季号依次取：用户给所在目录指定的（[directorySeason]，`AssignedDirectorySeasons.seasonOf`，
/// 没有为 null）→ 文件名明写的 → 目录名明写的 → 缺省第 1 季（还要核对的线索作为
/// [LocalEpisodeKey.hint] 带出来，文件名末尾的裸数字在前、目录上的在后，核对规则见
/// `judgeVideoSeasons`）。
LocalEpisodeKey? localEpisodeOfPath(
  String path, {
  required int? directorySeason,
}) {
  final VideoNameInfo info = _fileNameInfoOf(path);
  final int? episode = info.episode;
  if (episode == null) return null;
  if (directorySeason != null) {
    return LocalEpisodeKey(
      directorySeason,
      episode,
      VideoSeasonSource.assignedDirectory,
    );
  }
  if (info.season case final int season) {
    return LocalEpisodeKey(season, episode, VideoSeasonSource.fileName);
  }
  final (:int? stated, hint: VideoSeasonHint? directoryHint) =
      _directorySeasonOf(path);
  if (stated != null) {
    return LocalEpisodeKey(
      stated,
      episode,
      VideoSeasonSource.directory,
      hint: directoryHint,
    );
  }
  final VideoSeasonHint? hint = switch (info.trailingSeason) {
    null => directoryHint,
    final int season => VideoSeasonHint(
      title: info.series,
      season: season,
      marked: false,
      written: info.numberedSeries,
      adjacent: true,
      fromFileName: true,
      outer:
          directoryHint != null &&
              directoryHint.season == season &&
              TitleNormalizer.normalize(directoryHint.title) ==
                  TitleNormalizer.normalize(info.series)
          ? null
          : directoryHint,
    ),
  };
  return LocalEpisodeKey(
    1,
    episode,
    hint == null ? VideoSeasonSource.unspecified : VideoSeasonSource.hint,
    hint: hint,
  );
}

/// 路径里的解码文件名（网络来源的 URL 段是百分号编码的，与
/// [groupVideosIntoPlaylists] 同口径先解码）。
String _decodedFileNameOf(String path) {
  final List<String> segments = _pathSegments(path);
  return _decodedSegment(path, segments.isEmpty ? path : segments.last);
}

/// 路径里的文件名解析结果。网络来源的 URL 段是百分号编码的，必须与
/// [groupVideosIntoPlaylists] 同口径先解码：`Show%20A%20S01E01` 里 `S` 前面是 `0`，
/// `SxxEyy` 的分隔边界不成立，不解码就整批解不出集号。
VideoNameInfo _fileNameInfoOf(String path) =>
    parseVideoFilename(_decodedFileNameOf(path));

/// 视频文件所属**作品的根目录**（小写、`/` 分隔，作比较键用）：父目录；父目录是
/// 纯季目录（`Season 01` / `S02` / `第2季` / `2nd Season`——规则引擎解出季号、
/// 且剥完季号没有标题）时再上一层。与 [parseVideoPath] 的季目录回落同一套规则：
/// `Show/Season 01/01.mkv` 与 `Show/Season 02/01.mkv` 同属 `…/show`。
///
/// 只剥纯季目录；`Hibike! Euphonium 2/` 这种带标题的续作目录本身就是一部作品的
/// 根，不往上走（往上走会把同一父目录下的不同作品并成一个根）。没有目录段的裸
/// 文件名返回空串。
String videoWorkRootDirectory(String path) {
  final List<String> segments = _pathSegments(path);
  if (segments.length < 2) return '';
  int end = segments.length - 1;
  if (end >= 2) {
    final ParsedMediaName dir = FilenameParser.parse(
      _decodedSegment(path, segments[end - 1]),
    );
    if (dir.season != null && dir.title.trim().isEmpty) end -= 1;
  }
  return segments
      .sublist(0, end)
      .map((String s) => _decodedSegment(path, s))
      .join('/')
      .toLowerCase();
}

/// 剧集卡片的**显示集号**（BUG-1544）：从路径/文件名解析出的**真实**集号；
/// 解析不出返回 null，由调用方回落到列表顺位号。
///
/// 顺位号在「前面几集没导入 / 缺集」时必然说谎——`S01E05` 排在列表第 3 位就被
/// 标成 `03`。集号是文件名里写着的事实，不是列表下标的函数，故一律现场解析。
int? parsedEpisodeNumberOf(String pathOrName) =>
    // 只要集号，季号（含目录季号回落）不影响集号，避免无谓解析父目录。
    _fileNameInfoOf(pathOrName).episode;

/// 一批路径的**显示集号**（BUG-2369）：先按单文件名规则解析，解不出的再用
/// 同目录兄弟文件的差分定号补齐。返回值与 [pathsOrNames] 同序、同长。
///
/// 显示侧（选集轨道 / 合集详情页）拿到的本来就是整批路径，没有理由退化成逐个
/// 文件猜——单文件名解不出时，兄弟集合往往一眼就能定号。
List<int?> parsedEpisodeNumbersOf(List<String> pathsOrNames) =>
    _resolveWithSiblings(pathsOrNames).episodes;

/// 一个目录的兄弟差分结论：路径 → 集号，外加公共前缀推出的系列名。
class SiblingEpisodeNumbering {
  const SiblingEpisodeNumbering({required this.numbers, required this.series});

  /// 路径 → 集号（覆盖该目录里的每一个文件）。
  final Map<String, int> numbers;

  /// 公共前缀过一遍 [FilenameParser] 后的系列名；推不出时为空串。
  final String series;
}

/// 兄弟集合差分定号（BUG-2369）：把**同一目录**下的一批文件名放在一起看，
/// 公共前后缀之外那段变化的数字就是集号。判据不成立时返回 null。
///
/// 单文件名解析必须在「`Show 2` 是第 2 季还是第 2 集」这种歧义上赌一把，
/// [FilenameParser] 的赌法是「尾部裸数字要两位或带前导零才算集号」
/// （`_bareTrailingEpisode`）——于是 `Show 1.mkv … Show 12.mkv` 这种不补零的
/// 目录里 `10/11/12` 赌赢、`1..9` 赌输：同一批文件一半有集号一半没有，排序、
/// 计数、角标、归组全跟着错。**而一批兄弟文件放在一起时这个歧义根本不存在**：
/// 它们只在集号那一段不同，那段就是集号。这是集合的性质，不是猜出来的。
///
/// 判据刻意收紧到「全成立才用」，任一条不成立就返回 null、调用方保持原行为：
/// - 至少 2 个文件，stem 两两不同；
/// - 公共前缀/后缀不得切断数字段（否则 `Show 10/11/12` 会被切成 `0/1/2`）；
/// - 每个文件去掉公共前后缀后**必须**只剩 1–3 位数字（4 位挡掉 `Movie (1979)`
///   这种按年份区分的目录），且各文件解出的数值两两不同。
SiblingEpisodeNumbering? resolveSiblingEpisodeNumbers(List<String> paths) {
  if (paths.length < 2) return null;
  final List<String> stems = <String>[
    for (final String path in paths)
      p.basenameWithoutExtension(decodedSourceBasename(path)),
  ];
  if (stems.toSet().length != stems.length) return null;

  final String first = stems.first;
  int prefixLen = first.length;
  int suffixLen = first.length;
  for (final String s in stems.skip(1)) {
    prefixLen = _commonPrefixLen(first, s, prefixLen);
    suffixLen = _commonSuffixLen(first, s, suffixLen);
  }
  // 公共前后缀不得切断数字段：`Show 10/11/12` 的公共前缀是 `Show 1`，不回退
  // 就会把集号切成 `0/1/2`。前缀退回数字段起点，后缀推过数字段。
  while (prefixLen > 0 && _isAsciiDigit(first.codeUnitAt(prefixLen - 1))) {
    prefixLen--;
  }
  while (suffixLen > 0 &&
      _isAsciiDigit(first.codeUnitAt(first.length - suffixLen))) {
    suffixLen--;
  }

  final Map<String, int> numbers = <String, int>{};
  final Set<int> seen = <int>{};
  for (int i = 0; i < paths.length; i++) {
    final String stem = stems[i];
    if (prefixLen + suffixLen > stem.length) return null;
    final String middle = stem.substring(prefixLen, stem.length - suffixLen);
    if (!_pureEpisodeDigits.hasMatch(middle)) return null;
    final int? value = int.tryParse(middle);
    if (value == null || !seen.add(value)) return null;
    numbers[paths[i]] = value;
  }
  // 系列名从公共前缀来，并过一遍同一个规则引擎剥字幕组/画质块；引擎给不出
  // 标题时退回清理后的原前缀（`第` / `EP` 这类残词由 [_trimSeriesEdges] 削掉）。
  final String rawPrefix = first.substring(0, prefixLen);
  final String parsed = FilenameParser.parse(rawPrefix).title.trim();
  final String series = _stripTrailingEpisodeMarker(
    parsed.isNotEmpty ? parsed : rawPrefix,
  );
  return SiblingEpisodeNumbering(numbers: numbers, series: series);
}

/// 用同目录兄弟文件的差分定号补齐 [perFile] 里的 null（BUG-2369）。
///
/// **只补 null、从不覆盖已解出的值**——零回归靠这条保证。补之前还要求差分结果
/// 与同目录每一个已解出的集号都对得上；对不上说明两套口径不同（例如绝对集号与
/// 分季集号混在一个目录里），此时整个目录放弃、保持原样。
List<int?> fillEpisodeNumbersFromSiblings(
  List<String> paths,
  List<int?> perFile,
) {
  if (paths.length != perFile.length) return perFile;
  if (!perFile.contains(null)) return perFile;
  final List<int?> out = List<int?>.of(perFile);
  final List<List<int>> candidateDirs = <List<int>>[];
  final List<int> toCheckMovieHint = <int>[];
  for (final List<int> indices in _byDirectory(paths).values) {
    if (indices.length < 2) continue;
    if (indices.every((int i) => perFile[i] != null)) continue;
    candidateDirs.add(indices);
    toCheckMovieHint.addAll(indices);
  }
  if (candidateDirs.isEmpty) return out;
  final List<VideoNameInfo> checked = parseVideoFilenames(<String>[
    for (final int i in toCheckMovieHint) decodedSourceBasename(paths[i]),
  ]);
  final Map<int, bool> movieHintByIndex = <int, bool>{
    for (int k = 0; k < toCheckMovieHint.length; k++)
      toCheckMovieHint[k]: checked[k].isMovieHint,
  };
  for (final List<int> indices in candidateDirs) {
    final SiblingEpisodeNumbering? sib = _acceptedSiblingNumbering(
      paths,
      perFile,
      indices,
      isMovieHint: (int i) => movieHintByIndex[i] ?? false,
    );
    if (sib == null) continue;
    for (final int i in indices) {
      out[i] ??= sib.numbers[paths[i]];
    }
  }
  return out;
}

/// [fillEpisodeNumbersFromSiblings] 的内部形态：集号之外再带上「该目录的兄弟
/// 差分系列名」，供 [groupVideosIntoPlaylists] 统一整个目录的分组键。
class _SiblingResolution {
  const _SiblingResolution(this.episodes, this.series);

  /// 与输入同序同长的集号（含兄弟补齐）。
  final List<int?> episodes;

  /// 与输入同序同长的系列名覆盖；无覆盖为 null。
  final List<String?> series;
}

_SiblingResolution _resolveWithSiblings(
  List<String> paths, {
  List<VideoNameInfo>? preParsedInfos,
}) {
  if (paths.isEmpty) {
    return const _SiblingResolution(<int?>[], <String?>[]);
  }
  final List<VideoNameInfo> infos =
      preParsedInfos ??
      parseVideoFilenames(<String>[
        for (final String path in paths) _decodedFileNameOf(path),
      ]);
  final List<int?> perFile = <int?>[
    for (final VideoNameInfo info in infos) info.episode,
  ];
  final List<int?> episodes = List<int?>.of(perFile);
  final List<String?> series = List<String?>.filled(paths.length, null);
  for (final List<int> indices in _byDirectory(paths).values) {
    final SiblingEpisodeNumbering? sib = _acceptedSiblingNumbering(
      paths,
      perFile,
      indices,
      isMovieHint: (int i) => infos[i].isMovieHint,
    );
    if (sib == null) continue;
    for (final int i in indices) {
      if (!sib.numbers.containsKey(paths[i])) continue;
      episodes[i] ??= sib.numbers[paths[i]];
      if (sib.series.isNotEmpty) series[i] = sib.series;
    }
  }
  return _SiblingResolution(episodes, series);
}

/// 某目录的兄弟差分结论，已过「值得用」的四道门：目录里至少 2 个文件、不是原盘
/// 成员、至少有一个文件单看文件名解不出集号（全解得出的目录一个字节都不动），
/// 差分结果与每个已解出的集号都对得上。
///
/// 原盘成员（`BDMV/PLAYLIST/00001.p02.mpls`、`VIDEO_TS/TITLE_03.dvdtitle`）的文件名
/// 是播放列表号 / PlayItem 序号 / title 号，不是集号：差分会把每卷盘的
/// `00001.p01` / `00001.p02` 都定成第 1、2 集，六卷剧集盘的集卡读成 1 2 1 2 …。
/// 盘作品的集号是成员在盘合集里的顺序（`discOrdinalEpisodeOverrides`），解析不出
/// 交给调用方回落顺位号，与刮削同一口径。
///
/// 带电影提示的文件（[VideoNameInfo.isMovieHint]）不参与差分：它们是各自独立的
/// 电影，彼此之间变化的那段数字是剧场版序号，差分会把它重新读成集号（BUG-6277）。
/// 返回的 `numbers` 只覆盖参与差分的文件，调用方据此只给它们补号、改系列名。
SiblingEpisodeNumbering? _acceptedSiblingNumbering(
  List<String> paths,
  List<int?> perFile,
  List<int> allIndices, {
  required bool Function(int index) isMovieHint,
}) {
  if (allIndices.length < 2) return null;
  if (allIndices.every((int i) => perFile[i] != null)) return null;
  final List<int> indices = <int>[
    for (final int i in allIndices)
      if (!isMovieHint(i)) i,
  ];
  if (indices.length < 2) return null;
  if (indices.any((int i) => isDiscMemberPath(paths[i]))) return null;
  if (indices.every((int i) => perFile[i] != null)) return null;
  final SiblingEpisodeNumbering? sib = resolveSiblingEpisodeNumbers(<String>[
    for (final int i in indices) paths[i],
  ]);
  if (sib == null) return null;
  final bool agrees = indices.every(
    (int i) => perFile[i] == null || perFile[i] == sib.numbers[paths[i]],
  );
  return agrees ? sib : null;
}

/// 视频路径所属父目录的归一分桶键（无目录段的裸文件名返回空串）。
///
/// 同目录兄弟集合差分（[_byDirectory]）与归组前预过滤（`VideoFolderGroupCoordinator`）
/// 共用这一口径，保证含散片目录的兄弟集合划分完全一致。
String videoParentDirectoryKey(String path) {
  final List<String> segments = _pathSegments(path);
  return segments.length < 2
      ? ''
      : segments.sublist(0, segments.length - 1).join('/').toLowerCase();
}

/// 按父目录把下标分桶（无目录段的裸文件名归同一桶）。
Map<String, List<int>> _byDirectory(List<String> paths) {
  final Map<String, List<int>> byDir = <String, List<int>>{};
  for (int i = 0; i < paths.length; i++) {
    byDir.putIfAbsent(videoParentDirectoryKey(paths[i]), () => <int>[]).add(i);
  }
  return byDir;
}

/// 削掉公共前缀尾巴上的季/集标记残词再清理两端：公共前缀是按字符切的，
/// `Show S01E01/02` 的公共前缀会停在 `Show S01E`，直接拿去当系列名就会把
/// `S01E` 焊死进番名。这类残词一律削掉；削完为空就等于「推不出系列名」，
/// 由调用方回落既有行为（`第1话/第12话` 的公共前缀 `第` 就走这条）。
String _stripTrailingEpisodeMarker(String s) {
  final String out = _trimSeriesEdges(s).replaceFirst(
    RegExp(r'(?:^|[\s._-])(?:[Ss]\d{1,2}[\s._-]*)?(?:[Ee][Pp]?|#|第)$'),
    '',
  );
  return _trimSeriesEdges(out);
}

/// 削掉系列名两端的分隔残渣（`Show - ` / `Show_` / `[组] Show.`）。
String _trimSeriesEdges(String s) {
  String out = s.replaceAll('_', ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  out = out.replaceFirst(RegExp(r'^[\s\-_.·\[(【]+'), '');
  out = out.replaceFirst(RegExp(r'[\s\-_.·\[(【]+$'), '');
  return out.trim();
}

/// 集号中段：1–3 位数字（含前导零）。4 位挡掉按年份区分的目录。
final RegExp _pureEpisodeDigits = RegExp(r'^\d{1,3}$');

bool _isAsciiDigit(int codeUnit) => codeUnit >= 0x30 && codeUnit <= 0x39;

/// [a] 与 [b] 的公共前缀长度，上限 [cap]。
int _commonPrefixLen(String a, String b, int cap) {
  int n = cap < b.length ? cap : b.length;
  if (n > a.length) n = a.length;
  int i = 0;
  while (i < n && a.codeUnitAt(i) == b.codeUnitAt(i)) {
    i++;
  }
  return i;
}

/// [a] 与 [b] 的公共后缀长度，上限 [cap]。
int _commonSuffixLen(String a, String b, int cap) {
  int n = cap < b.length ? cap : b.length;
  if (n > a.length) n = a.length;
  int i = 0;
  while (i < n &&
      a.codeUnitAt(a.length - 1 - i) == b.codeUnitAt(b.length - 1 - i)) {
    i++;
  }
  return i;
}

/// 路径切段（平台无关：同时认 `/` 与 `\`，与 [FilenameParser.candidatesForPath]
/// 同口径）。`p.basename` 在 Linux 上不认 `\`，而库里存的可能是 Windows 路径。
List<String> _pathSegments(String path) => path
    .split(RegExp(r'[\\/]+'))
    .map((String s) => s.trim())
    .where((String s) => s.isNotEmpty)
    .toList(growable: false);

/// 引擎解不出标题（纯日期/设备命名、全括号无标题块、纯集数名等）时的系列名
/// 兜底：剥视频扩展名后的原始 stem（下划线转空格、折叠空白），保证「series
/// 永不为空、按单片分组」的既有契约。
String _fallbackSeries(String filename) {
  String stem = filename;
  final String ext = p.extension(filename).toLowerCase();
  if (kVideoExtensions.contains(ext)) {
    stem = filename.substring(0, filename.length - ext.length);
  }
  stem = stem.replaceAll('_', ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  return stem.isEmpty ? filename.trim() : stem;
}

/// 分组里的一集：源文件绝对路径 + 显示标题 + 季/集（用于排序）。
class VideoEpisode {
  const VideoEpisode({
    required this.path,
    required this.title,
    this.season,
    this.episode,
  });

  final String path;
  final String title;
  final int? season;
  final int? episode;
}

/// 同系列的一组（≥1 集）。[episodes] 已按 季→集→标题 升序排好。
class VideoGroup {
  const VideoGroup({required this.series, required this.episodes});

  final String series;
  final List<VideoEpisode> episodes;

  /// 多集 → 作为播放列表导入；单集 → 作为单片导入。
  bool get isPlaylist => episodes.length > 1;
}

/// 分组用的系列名。
///
/// 文件名解得出标题就用它（既有行为）。**文件名只剩集号**时（`01.mp4`、
/// `第01集.mp4`、`S01E01.mkv`——番名写在目录上是常见整理方式）按 stem 分组会
/// 让每一集各成一个单集组、各成一张卡，用户看到的就是「整部番被拆成一堆分开
/// 的条目」；这时回落到父目录名，与 [parseVideoPath] 把季号回落到父目录同源。
///
/// 父目录名同样过一遍规则引擎剥掉字幕组/画质块；父目录自己也解不出标题时
/// （`Season 1`、`01`）用父目录原名——它至少能把同一目录的文件归到一起，且
/// 不会把两个季目录并成一组（并了会让 S1E01 与 S2E01 撞键丢文件）。
String _groupingSeries(
  String path,
  String name,
  VideoNameInfo info, {
  required String parsedTitle,
  required Map<String, String> parsedParentCache,
}) {
  if (info.episode == null) return videoGroupingSeries(info);
  if (parsedTitle.trim().isNotEmpty) return info.series;
  final List<String> segments = _pathSegments(path);
  if (segments.length < 2) return info.series;
  final String parent = _decodedSegment(path, segments[segments.length - 2]);
  final String parsed = parsedParentCache.putIfAbsent(
    parent,
    () => FilenameParser.parse(parent).title.trim(),
  );
  if (parsed.isNotEmpty) return parsed;
  final String raw = parent.trim();
  return raw.isEmpty ? info.series : raw;
}

/// 网络来源的 URL 段是百分号编码的，与 [decodedSourceBasename] 同口径解码。
String _decodedSegment(String path, String segment) {
  if (!path.startsWith('http://') && !path.startsWith('https://')) {
    return segment;
  }
  try {
    return Uri.decodeComponent(segment);
  } catch (_) {
    return segment;
  }
}

/// 把一批视频文件路径按解析出的系列名分组成 [VideoGroup]，组内按 季→集→标题 排序，
/// 组间按系列名（不区分大小写）稳定排序。纯函数（只读文件名，不碰磁盘），便于单测。
List<VideoGroup> groupVideosIntoPlaylists(List<String> paths) {
  if (paths.isEmpty) return const <VideoGroup>[];
  final Map<String, List<VideoEpisode>> byKey = <String, List<VideoEpisode>>{};
  final Map<String, String> displaySeries = <String, String>{};

  // 解码后的文件名参与解析/展示（decodedSourceBasename）：网络来源的
  // http(s) URL 段是百分号编码的，不解码会把 %20 之类渗进系列名与集标题；
  // 本地路径原样返回，行为不变。整批只跨一次 FFI，后续兄弟差分与系列名回落
  // 共用这一份解析结果。
  final List<String> names = <String>[
    for (final String path in paths) decodedSourceBasename(path),
  ];
  final (:List<VideoNameInfo> infos, :List<ParsedMediaName> parsed) =
      _parseVideoFilenamesWithRaw(names);

  // 集号与系列名都先过一遍**兄弟集合差分**（BUG-2369）：同目录里只要有文件
  // 单看文件名解不出集号，就用「公共前后缀之外那段数字」定号，并让整个目录
  // 共用同一个系列名——否则 `Show 1.mkv … Show 12.mkv` 里 1..9 的集号留在系列
  // 名里（`Show 1` / `Show 2`），同一部番会被拆成一堆单集卡。
  // 目录里每个文件都自带集号时差分不介入，行为与修复前逐字相同。
  final _SiblingResolution sib = _resolveWithSiblings(
    paths,
    preParsedInfos: infos,
  );
  final Map<String, String> parsedParentCache = <String, String>{};

  for (int i = 0; i < paths.length; i++) {
    final String path = paths[i];
    final String name = names[i];
    final VideoNameInfo info = infos[i];
    final String series =
        sib.series[i] ??
        _groupingSeries(
          path,
          name,
          info,
          parsedTitle: parsed[i].title,
          parsedParentCache: parsedParentCache,
        );
    final String key = series.toLowerCase();
    displaySeries.putIfAbsent(key, () => series);
    byKey
        .putIfAbsent(key, () => <VideoEpisode>[])
        .add(
          VideoEpisode(
            path: path,
            title: p.basenameWithoutExtension(name),
            season: info.presumedSeason,
            episode: sib.episodes[i],
          ),
        );
  }

  final List<VideoGroup> groups = <VideoGroup>[];
  for (final MapEntry<String, List<VideoEpisode>> e in byKey.entries) {
    final List<VideoEpisode> eps = e.value..sort(_compareEpisodes);
    groups.add(VideoGroup(series: displaySeries[e.key]!, episodes: eps));
  }
  groups.sort(
    (VideoGroup a, VideoGroup b) =>
        a.series.toLowerCase().compareTo(b.series.toLowerCase()),
  );
  return groups;
}

/// 排序：季升序（null 视作 1）→ 集升序（null 排末尾）→ 标题**自然序**。
///
/// 末位判据用 [naturalCompare]（与书架「按名称」同一套）而不是裸字符串序：
/// 集号真的解不出时（特典/PV 混排、兄弟差分不成立），裸字符串序会排成
/// `1, 10, 11, 12, 2, …`——数字段该按数值比，这是显示层的最低要求（BUG-2369）。
int _compareEpisodes(VideoEpisode a, VideoEpisode b) {
  final int sa = a.season ?? 1;
  final int sb = b.season ?? 1;
  if (sa != sb) return sa.compareTo(sb);
  final int ea = a.episode ?? (1 << 30);
  final int eb = b.episode ?? (1 << 30);
  if (ea != eb) return ea.compareTo(eb);
  return naturalCompare(a.title, b.title);
}

/// 递归扫描 [directory] 及其所有子目录里的视频文件，返回绝对路径列表
/// （按名称排序）。仅此函数碰磁盘。
///
/// 「导入文件夹」的用户心智模型是「找出这个文件夹里的所有视频」，而视频通常
/// 按 `番剧名/Season X/E01.mkv`、`电影合集/某电影/movie.mkv` 这类结构组织——
/// 顶层只有文件夹、没有视频文件。早期只扫顶层（非递归）会让这类目录恒返回空
/// 列表，导入对话框据此误报「无视频」。改递归遍历后任意嵌套深度的视频都能找到。
///
/// [followLinks] 关闭，避免符号链接成环导致无限递归；listSync 自身对无法
/// 访问的子目录会抛 [FileSystemException]，逐项跳过而非整体失败。
List<String> listVideoFilesInDirectory(String directory) {
  final Directory dir = Directory(directory);
  if (!dir.existsSync()) return const <String>[];
  final List<String> out = <String>[];
  for (final FileSystemEntity entity in listTreeSync(dir.path)) {
    if (entity is! File) continue;
    final String ext = p.extension(entity.path).toLowerCase();
    if (kVideoExtensions.contains(ext)) out.add(entity.path);
  }
  out.sort();
  return out;
}
