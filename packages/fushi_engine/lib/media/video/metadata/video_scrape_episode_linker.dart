/// 视频刮削的分集链接规则：AniDB 集号解析、Shoko 式来源池、UserVerified 剔除、
/// AniDB → TMDB 逐集链接落到成员（含一文件多集）、原盘按序集号、核对说明。
///
/// 全是纯计算：不读库、不联网、不碰文件；取数、落库与编排在
/// `video_source_scrape_coordinator.dart`。逐集打分在 `tmdb_episode_matcher.dart`。
library;

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/bluray/bluray_episode.dart'
    show isBlurayEpisodePath;
import 'package:fushi_engine/media/video/disc/disc_format.dart'
    show discRootForMemberPath;
import 'package:fushi_engine/media/video/metadata/assigned_directory_seasons.dart';
import 'package:fushi_engine/media/video/metadata/anidb_udp_file_client.dart';
import 'package:fushi_engine/media/video/metadata/tmdb_episode_matcher.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_database_store.dart'
    show AnidbAdditionalEpisodeBindings, AnidbEpisodeXref, localEpisodeKeyFor;
import 'package:fushi_engine/media/video/metadata/video_metadata_json.dart'
    show metadataUniqueStrings;
import 'package:fushi_engine/media/video/metadata/video_metadata_merge.dart'
    show AnidbTmdbEpisodeLink;
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_identity_policy.dart'
    show VideoScrapeHashEvidence;
import 'package:fushi_engine/media/video/metadata/video_source_scrape_task.dart';
import 'package:fushi_engine/media/video/metadata/video_source_work_planner.dart';
import 'package:fushi_engine/media/video/video_library_naming.dart'
    show videoEpisodeToken;
import 'package:path/path.dart' as p;

/// [collectAnidbLinkSources] 的结果：正片来源集（键 = AniDB 集号）与 `S` 型特典
/// 来源集（键 = 特典序号）。
class VideoScrapeAnidbLinkSources {
  const VideoScrapeAnidbLinkSources({
    required this.regular,
    required this.specials,
  });

  final List<TmdbEpisodeMatchSource> regular;
  final List<TmdbEpisodeMatchSource> specials;
  bool get isNotEmpty => regular.isNotEmpty || specials.isNotEmpty;
}

/// [applyAnidbEpisodeLinks] 的结果：成员 (季, 集) 覆盖 + 链接成功成员的交叉引用
/// （带评级）+ 一文件多集的额外绑定。
class VideoScrapeAppliedAnidbLinks {
  const VideoScrapeAppliedAnidbLinks(
    this.overrides,
    this.xrefs,
    this.additional,
  );

  final Map<String, (int, int)> overrides;
  final Map<String, AnidbEpisodeXref> xrefs;

  /// 一文件多集的额外绑定（bookUid → 额外卡片键 → 该集身份）。
  final AnidbAdditionalEpisodeBindings additional;
}

final RegExp _anidbSpecialPattern = RegExp(r'^S(\d+)$');

/// AniDB epno 文本 → 正片集号（`04` → 4）；特典 / 非法 → null。
int? parseAnidbRegularEpisode(String epno) {
  final int? number = int.tryParse(epno.trim());
  return number == null || number <= 0 ? null : number;
}

/// AniDB epno 文本 → `S` 型特典序号（`S3` → 3）；正片与 C/T/P/O → null。
/// Shoko 只把 Episode + Special 拿去和 TMDB 对，C/T/P/O 不进池。
int? parseAnidbSpecialEpisode(String epno) {
  final RegExpMatch? match = _anidbSpecialPattern.firstMatch(epno.trim());
  final int? number = match == null ? null : int.tryParse(match.group(1)!);
  return number == null || number <= 0 ? null : number;
}

/// AniDB 文件身份里的正片集号（`S1` / `C2` / `T1` 等特典前缀 → null）。
int? anidbIdentityRegularEpisode(AnidbFileIdentity? identity) =>
    identity == null ? null : parseAnidbRegularEpisode(identity.episodeNumber);

/// AniDB 文件身份里的 `S` 型特典序号（`S3` → 3）；正片与 C/T/P/O → null。
int? anidbIdentitySpecialEpisode(AnidbFileIdentity? identity) =>
    identity == null ? null : parseAnidbSpecialEpisode(identity.episodeNumber);

/// 一条 AniDB 文件身份 → 逐集匹配器的来源集（集号 + 三语集标题 + 播出日）。
TmdbEpisodeMatchSource buildAnidbMatchSource(
  AnidbFileIdentity identity,
  int epno,
) => TmdbEpisodeMatchSource(
  number: epno,
  titles: <String>[
    identity.episodeTitle,
    identity.episodeRomajiTitle,
    identity.episodeKanjiTitle,
  ].where((String title) => title.trim().isNotEmpty).toList(),
  airDate: identity.episodeAirDate,
);

/// 一文件多集里「其余集」（EPISODE 已答）→ 来源集。
TmdbEpisodeMatchSource buildAnidbShareMatchSource(
  AnidbEpisodeShare share,
  int epno,
) => TmdbEpisodeMatchSource(
  number: epno,
  titles: share.titles,
  airDate: share.airDate,
);

/// 有没有「映射表没切片、且分集还没挂 TMDB id」的 MAL 季要做逐集匹配。
bool videoWorkNeedsEpisodeMatch(VideoMetadataWork metadata, Set<int> sliced) =>
    metadata.seasons.any(
      (VideoMetadataSeason season) =>
          season.seasonNumber != 0 &&
          !sliced.contains(season.seasonNumber) &&
          season.episodes.any(
            (VideoMetadataEpisode episode) => !episode.ids.any(
              (VideoMetadataId id) => id.type.toLowerCase() == 'tmdb',
            ),
          ),
    );

/// 「卡片季号 → AniDB 来源集」：只收 (a) 该季在 [metadata] 里存在且一集都没有、
/// (b) 不在映射表切片里、(c) 成员有 AniDB 身份且是正片的成员。
Map<int, List<TmdbEpisodeMatchSource>> collectEmptySeasonAnidbSources(
  VideoSourceScrapeWork localWork,
  VideoScrapeHashEvidence evidence,
  Map<String, (int, int)> episodeOverrides,
  AssignedDirectorySeasons directorySeasons,
  VideoMetadataWork metadata,
  Set<int> slicedSeasons,
) {
  final Set<int> emptySeasons = <int>{
    for (final VideoMetadataSeason season in metadata.seasons)
      if (season.seasonNumber != 0 &&
          season.episodes.isEmpty &&
          !slicedSeasons.contains(season.seasonNumber))
        season.seasonNumber,
  };
  if (emptySeasons.isEmpty) {
    return const <int, List<TmdbEpisodeMatchSource>>{};
  }
  final Map<int, Map<int, TmdbEpisodeMatchSource>> result =
      <int, Map<int, TmdbEpisodeMatchSource>>{};
  for (final VideoBookRow member in localWork.members) {
    final AnidbFileIdentity? identity = evidence.identities[member.bookUid];
    final int? epno = anidbIdentityRegularEpisode(identity);
    final (int, int)? key = localEpisodeKeyFor(
      member,
      episodeOverrides,
      directorySeasons,
    )?.key;
    if (identity == null || epno == null || key == null) continue;
    if (!emptySeasons.contains(key.$1)) continue;
    (result[key.$1] ??= <int, TmdbEpisodeMatchSource>{})[epno] =
        buildAnidbMatchSource(identity, epno);
  }
  return <int, List<TmdbEpisodeMatchSource>>{
    for (final MapEntry<int, Map<int, TmdbEpisodeMatchSource>> entry
        in result.entries)
      entry.key: entry.value.values.toList(growable: false),
  };
}

/// Shoko 主路径的来源集：全部带 AniDB 身份的成员，正片按集号、`S` 型特典按
/// 特典序号各自去重（同一集的 v1/v2 两个文件是同一来源集），**不看文件名**。
/// C/T/P/O 型不进任何池（Shoko 同）。
VideoScrapeAnidbLinkSources collectAnidbLinkSources(
  VideoSourceScrapeWork localWork,
  VideoScrapeHashEvidence evidence,
) {
  final Map<int, TmdbEpisodeMatchSource> regular =
      <int, TmdbEpisodeMatchSource>{};
  final Map<int, TmdbEpisodeMatchSource> specials =
      <int, TmdbEpisodeMatchSource>{};
  for (final VideoBookRow member in localWork.members) {
    final AnidbFileIdentity? identity = evidence.identities[member.bookUid];
    if (identity == null) continue;
    if (anidbIdentityRegularEpisode(identity) case final int epno) {
      regular.putIfAbsent(epno, () => buildAnidbMatchSource(identity, epno));
    } else if (anidbIdentitySpecialEpisode(identity) case final int special) {
      specials.putIfAbsent(
        special,
        () => buildAnidbMatchSource(identity, special),
      );
    }
    // 一文件多集：其余集（集信息已问到的）与主集同池、同一条评分链。
    for (final AnidbEpisodeShare share in identity.otherEpisodes) {
      final String? epnoText = share.episodeNumber;
      if (epnoText == null) continue;
      if (parseAnidbRegularEpisode(epnoText) case final int epno) {
        regular.putIfAbsent(
          epno,
          () => buildAnidbShareMatchSource(share, epno),
        );
      } else if (parseAnidbSpecialEpisode(epnoText) case final int special) {
        specials.putIfAbsent(
          special,
          () => buildAnidbShareMatchSource(share, special),
        );
      }
    }
  }
  return VideoScrapeAnidbLinkSources(
    regular: regular.values.toList(growable: false),
    specials: specials.values.toList(growable: false),
  );
}

/// AniDB 资料里的一季 + 该季各集的全部语言集名（集号 → 集名）。
typedef AnidbWorkSeasonTitles = ({
  VideoMetadataSeason season,
  Map<int, List<String>> aliases,
});

/// AniDB 主源的来源池：文件身份给的集 [fromFiles] 并上 anime XML 里整部作品的集
/// （[seasons]：季 0 = `S` 型特典、季 1 = 正片）。同集号合并而不是二选一：FILE 只给
/// 三语集名、播出日常缺，XML 是同一集更全的一份。
VideoScrapeAnidbLinkSources mergeAnidbWorkLinkSources(
  VideoScrapeAnidbLinkSources fromFiles,
  List<AnidbWorkSeasonTitles> seasons,
) {
  final Map<int, TmdbEpisodeMatchSource> regular =
      <int, TmdbEpisodeMatchSource>{
        for (final TmdbEpisodeMatchSource source in fromFiles.regular)
          source.number: source,
      };
  final Map<int, TmdbEpisodeMatchSource> specials =
      <int, TmdbEpisodeMatchSource>{
        for (final TmdbEpisodeMatchSource source in fromFiles.specials)
          source.number: source,
      };
  for (final AnidbWorkSeasonTitles entry in seasons) {
    final Map<int, TmdbEpisodeMatchSource> pool = entry.season.seasonNumber == 0
        ? specials
        : regular;
    for (final VideoMetadataEpisode episode in entry.season.episodes) {
      final TmdbEpisodeMatchSource? fromFile = pool[episode.episodeNumber];
      pool[episode.episodeNumber] = TmdbEpisodeMatchSource(
        number: episode.episodeNumber,
        titles: metadataUniqueStrings(<String?>[
          ...?fromFile?.titles,
          episode.title,
          ...?entry.aliases[episode.episodeNumber],
        ]),
        airDate: fromFile?.airDate ?? episode.airDate,
      );
    }
  }
  return VideoScrapeAnidbLinkSources(
    regular: regular.values.toList(growable: false),
    specials: specials.values.toList(growable: false),
  );
}

/// 来源池剔除用户钉死成员（UserVerified）的 AniDB 集：主集与一文件多集的
/// 其余集都不再参与自动匹配（Shoko `TmdbLinkingService` 对 UserVerified 的
/// 集直接跳过）。
VideoScrapeAnidbLinkSources excludeUserVerifiedAnidbSources(
  VideoScrapeAnidbLinkSources sources,
  VideoSourceScrapeWork localWork,
  VideoScrapeHashEvidence evidence,
  Set<String> userVerified,
) {
  if (userVerified.isEmpty || !sources.isNotEmpty) return sources;
  final Set<int> regular = <int>{};
  final Set<int> specials = <int>{};
  void collect(String epnoText) {
    if (parseAnidbRegularEpisode(epnoText) case final int epno) {
      regular.add(epno);
    } else if (parseAnidbSpecialEpisode(epnoText) case final int special) {
      specials.add(special);
    }
  }

  for (final VideoBookRow member in localWork.members) {
    if (!userVerified.contains(member.bookUid)) continue;
    final AnidbFileIdentity? identity = evidence.identities[member.bookUid];
    if (identity == null) continue;
    collect(identity.episodeNumber);
    for (final AnidbEpisodeShare share in identity.otherEpisodes) {
      if (share.episodeNumber case final String epnoText) collect(epnoText);
    }
  }
  if (regular.isEmpty && specials.isEmpty) return sources;
  return VideoScrapeAnidbLinkSources(
    regular: <TmdbEpisodeMatchSource>[
      for (final TmdbEpisodeMatchSource source in sources.regular)
        if (!regular.contains(source.number)) source,
    ],
    specials: <TmdbEpisodeMatchSource>[
      for (final TmdbEpisodeMatchSource source in sources.specials)
        if (!specials.contains(source.number)) source,
    ],
  );
}

/// 把链接落成成员覆盖：有 AniDB 正片/特典身份的成员，卡片 (季, 集) 以链接为准；
/// 与文件名解出的键不同时记一条说明（Shoko：文件名不参与识别）。落不下来
/// （`cardKey == null`）的链接只记说明、保留原键。
///
/// 所在目录指定了季号的（[directorySeasons]），身份只能在那一季里定集：链到别的季的不采用，记
/// 一条说明。
VideoScrapeAppliedAnidbLinks applyAnidbEpisodeLinks(
  VideoSourceScrapeWork localWork,
  VideoScrapeHashEvidence evidence,
  Map<int, AnidbTmdbEpisodeLink> links,
  Map<int, AnidbTmdbEpisodeLink> specialLinks,
  Map<String, (int, int)> episodeOverrides,
  AssignedDirectorySeasons directorySeasons,
  List<SourceScrapeIssue> warnings, {
  Set<String> skipMembers = const <String>{},
}) {
  final Map<String, AnidbEpisodeXref> xrefs = <String, AnidbEpisodeXref>{};
  final Map<String, Map<(int, int), AnidbEpisodeXref>> additional =
      <String, Map<(int, int), AnidbEpisodeXref>>{};
  if (links.isEmpty && specialLinks.isEmpty) {
    return VideoScrapeAppliedAnidbLinks(episodeOverrides, xrefs, additional);
  }
  Map<String, (int, int)> result = episodeOverrides;
  int linkedCount = 0, corrected = 0, extraBindings = 0;
  final Map<TmdbEpisodeMatchRating, int> ratings =
      <TmdbEpisodeMatchRating, int>{};
  AnidbTmdbEpisodeLink? linkFor(String epnoText) {
    if (parseAnidbRegularEpisode(epnoText) case final int epno) {
      return links[epno];
    }
    if (parseAnidbSpecialEpisode(epnoText) case final int special) {
      return specialLinks[special];
    }
    return null;
  }

  for (final VideoBookRow member in localWork.members) {
    final AnidbFileIdentity? identity = evidence.identities[member.bookUid];
    if (identity == null) continue;
    // 用户手动钉死的成员（UserVerified）：主集与其余集都不由自动链接决定。
    if (skipMembers.contains(member.bookUid)) continue;
    final int? assignedSeason = directorySeasons.seasonOf(member.videoPath);
    bool isElsewhere((int, int) key) =>
        assignedSeason != null && key.$1 != assignedSeason;
    // 一文件多集：其余集各自成链、各自落成同一文件的额外绑定（Shoko
    // `CrossRef_File_Episode` 一文件多条）。主集没链上不影响其余集。
    for (final AnidbEpisodeShare share in identity.otherEpisodes) {
      final String? epnoText = share.episodeNumber;
      if (epnoText == null) continue;
      final AnidbTmdbEpisodeLink? extra = linkFor(epnoText);
      final (int, int)? extraKey = extra?.cardKey;
      if (extra == null || extraKey == null || isElsewhere(extraKey)) continue;
      final (int, int)? primaryKey =
          linkFor(identity.episodeNumber)?.cardKey ??
          localEpisodeKeyFor(member, result, directorySeasons)?.key;
      if (extraKey == primaryKey) continue;
      (additional[member.bookUid] ??=
          <(int, int), AnidbEpisodeXref>{})[extraKey] = AnidbEpisodeXref(
        episodeId: share.episodeId,
        episodeNumber: epnoText,
        matchRating: extra.rating.name,
      );
      extraBindings++;
      ratings[extra.rating] = (ratings[extra.rating] ?? 0) + 1;
      warnings.add(
        SourceScrapeIssue(
          workTitle: localWork.title,
          path: rootRegistry.tryResolveNullable(member.videoPath),
          message:
              '${p.basename(storedPathNamingText(member.videoPath))}：本文件还覆盖 AniDB 集 $epnoText（eid ${share.episodeId}），'
              '经 TMDB ${videoEpisodeToken(extra.tmdbEpisode.seasonNumber, extra.tmdbEpisode.episodeNumber)} 对应到第 ${extraKey.$1} 季第 ${extraKey.$2} 集'
              '（${videoEpisodeMatchRatingLabel(extra.rating)}），同一文件再绑一集。',
        ),
      );
    }
    final AnidbTmdbEpisodeLink? link = linkFor(identity.episodeNumber);
    if (link == null) continue;
    final VideoMetadataEpisode tmdb = link.tmdbEpisode;
    final (int, int)? cardKey = link.cardKey;
    if (cardKey == null) {
      warnings.add(
        SourceScrapeIssue(
          workTitle: localWork.title,
          path: rootRegistry.tryResolveNullable(member.videoPath),
          message:
              'AniDB 集 ${identity.episodeNumber}（eid ${identity.episodeId}）已对上 TMDB '
              '${videoEpisodeToken(tmdb.seasonNumber, tmdb.episodeNumber)}（${videoEpisodeMatchRatingLabel(link.rating)}），'
              '但本卡片没有对应季（映射表无该季切片），保留文件名解析的季集。',
        ),
      );
      continue;
    }
    if (isElsewhere(cardKey)) {
      warnings.add(
        SourceScrapeIssue(
          workTitle: localWork.title,
          path: rootRegistry.tryResolveNullable(member.videoPath),
          message:
              '${p.basename(storedPathNamingText(member.videoPath))}：AniDB 文件身份（集 ${identity.episodeNumber}）'
              '对应到第 ${cardKey.$1} 季第 ${cardKey.$2} 集，但所在目录由用户指定为第 $assignedSeason 季，按指定处理。',
        ),
      );
      continue;
    }
    linkedCount++;
    ratings[link.rating] = (ratings[link.rating] ?? 0) + 1;
    xrefs[member.bookUid] = AnidbEpisodeXref(
      episodeId: identity.episodeId,
      episodeNumber: identity.episodeNumber,
      matchRating: link.rating.name,
    );
    final (int, int)? current = localEpisodeKeyFor(
      member,
      result,
      directorySeasons,
    )?.key;
    if (current == cardKey) continue;
    corrected++;
    result = <String, (int, int)>{...result, member.bookUid: cardKey};
    warnings.add(
      SourceScrapeIssue(
        workTitle: localWork.title,
        path: rootRegistry.tryResolveNullable(member.videoPath),
        message:
            '${p.basename(storedPathNamingText(member.videoPath))}：文件名解析为 ${current == null ? '无季集' : '第 ${current.$1} 季第 ${current.$2} 集'}，'
            'AniDB 文件身份（集 ${identity.episodeNumber}${identity.episodeAirDate == null ? '' : '，播出 ${identity.episodeAirDate}'}）'
            '经 TMDB ${videoEpisodeToken(tmdb.seasonNumber, tmdb.episodeNumber)} 对应到第 ${cardKey.$1} 季第 ${cardKey.$2} 集'
            '（${videoEpisodeMatchRatingLabel(link.rating)}），按身份归位。',
      ),
    );
  }
  if (linkedCount > 0) {
    final String detail = <String>[
      for (final TmdbEpisodeMatchRating rating in TmdbEpisodeMatchRating.values)
        if (ratings[rating] case final int n)
          '${videoEpisodeMatchRatingLabel(rating)} $n',
    ].join('、');
    warnings.add(
      SourceScrapeIssue(
        workTitle: localWork.title,
        message:
            'AniDB 文件身份 → TMDB 集逐集链接（Shoko 式）：$linkedCount 个文件对上（$detail）'
            '${corrected == 0 ? '，与文件名一致' : '，其中 $corrected 个与文件名不符、已按身份归位'}'
            '${extraBindings == 0 ? '' : '；一文件多集额外绑定 $extraBindings 条'}。',
      ),
    );
  }
  return VideoScrapeAppliedAnidbLinks(result, xrefs, additional);
}

/// 逐集核对结果的一条说明（按季汇总评级），零命中不记。
void noteVideoEpisodeMatches(
  List<SourceScrapeIssue> warnings,
  String localTitle,
  Map<(int, int), TmdbEpisodeMatchRating> ratings, {
  required String how,
}) {
  if (ratings.isEmpty) return;
  final Map<int, Map<TmdbEpisodeMatchRating, int>> bySeason =
      <int, Map<TmdbEpisodeMatchRating, int>>{};
  for (final MapEntry<(int, int), TmdbEpisodeMatchRating> entry
      in ratings.entries) {
    final Map<TmdbEpisodeMatchRating, int> counts = bySeason[entry.key.$1] ??=
        <TmdbEpisodeMatchRating, int>{};
    counts[entry.value] = (counts[entry.value] ?? 0) + 1;
  }
  for (final int season in bySeason.keys.toList()..sort()) {
    final Map<TmdbEpisodeMatchRating, int> counts = bySeason[season]!;
    final String detail = <String>[
      for (final TmdbEpisodeMatchRating rating in TmdbEpisodeMatchRating.values)
        if (counts[rating] case final int n)
          '${videoEpisodeMatchRatingLabel(rating)} $n',
    ].join('、');
    warnings.add(
      SourceScrapeIssue(
        workTitle: localTitle,
        message:
            '第 $season 季 $how 在 TMDB 逐集核对（Shoko 式）：对上 ${counts.values.fold(0, (int a, int b) => a + b)} 集（$detail）。',
      ),
    );
  }
}

/// 逐集匹配评级的中文名。
String videoEpisodeMatchRatingLabel(TmdbEpisodeMatchRating rating) =>
    switch (rating) {
      TmdbEpisodeMatchRating.dateAndTitle => '标题+日期',
      TmdbEpisodeMatchRating.title => '标题',
      TmdbEpisodeMatchRating.dateAndTitleKinda => '近似标题+日期',
      TmdbEpisodeMatchRating.date => '日期',
      TmdbEpisodeMatchRating.titleKinda => '近似标题',
      TmdbEpisodeMatchRating.dateKinda => '最近日期',
      TmdbEpisodeMatchRating.firstAvailable => '顺序兜底',
      TmdbEpisodeMatchRating.none => '无',
    };

/// 按集展开 / 跨盘的原盘剧集作品的集号：`bookUid → (季, 那一季里的成员序号)`。季号是盘目录指定
/// 的那一季（[directorySeasons]），没指定的算第 1 季；各季自己从第 1 集数起。
///
/// 只有「全部播放」的剧集盘按 PlayItem 切成各集后，成员路径是 `00001.p03.mpls`——
/// 文件名里的数字是播放列表号与 PlayItem 序号，不是集号；同一发布的第二张盘更要接着
/// 第一张数下去（下巻的第 1 集是全剧第 7 集）。计划器已经把盘合集的成员按合集内顺序
/// 排好（入库时按盘序 × 盘内集序写进合集），这里照这个顺序编号。
///
/// 只作用于「含分集成员、或成员跨多张盘」的盘作品；单张逐集播放列表的盘维持按文件名
/// 解析的旧行为。不是这种作品返回空表。合集里混着用户自己加进来的普通视频时只给
/// 原盘成员编号（普通视频照旧按文件名定号，BUG-5391）。
Map<String, (int, int)> discOrdinalEpisodeOverrides(
  VideoSourceScrapeWork work,
  AssignedDirectorySeasons directorySeasons,
) {
  if (!work.isEpisodic) return const <String, (int, int)>{};
  final List<VideoBookRow> discMembers = <VideoBookRow>[];
  final Set<String> roots = <String>{};
  bool anyEpisode = false;
  for (final VideoBookRow member in work.members) {
    final String? root = discRootForMemberPath(
      rootRegistry.localPathOrEmpty(member.videoPath),
    );
    if (root == null) continue;
    discMembers.add(member);
    roots.add(root.toLowerCase());
    anyEpisode =
        anyEpisode ||
        isBlurayEpisodePath(rootRegistry.localPathOrEmpty(member.videoPath));
  }
  if (!anyEpisode && roots.length < 2) return const <String, (int, int)>{};
  final Map<int, int> counted = <int, int>{};
  return <String, (int, int)>{
    for (final VideoBookRow member in discMembers)
      member.bookUid: () {
        final int season = directorySeasons.seasonOf(member.videoPath) ?? 1;
        final int ordinal = (counted[season] ?? 0) + 1;
        counted[season] = ordinal;
        return (season, ordinal);
      }(),
  };
}
