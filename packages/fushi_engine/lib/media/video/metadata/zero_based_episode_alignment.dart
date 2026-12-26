/// 0-based 本地集号对齐（如 `[00]..[11]` ↔ TMDB/MAL `1..12`）。
///
/// 部分番剧 / OAD（典型如《kiss×sis OAD》[00]..[11]）从第 0 话开始编号，而
/// TMDB/MAL 强制从 `episodeNumber = 1` 起编。直接按文件名集号匹配会导致 `00` 悬空、
/// `01..11` 全员错位一集、资料源最后一集 `12` 无文件可绑。
///
/// 本模块提供纯函数推断：只在有明确证据（资料源分集标题自带从 `0` 起步的前导
/// 集号，或无编号标题下存在严格的整季 `0..N-1` → `1..N` 双射且无特典季）时将
/// 整季未锁定成员统一 `+1` 偏移，对越界、显式 1-based 或已有第 0 集的情况一律
/// 保守退让。
library;

import 'package:fushi_compute/fushi_compute.dart'
    show fullwidthAsciiToHalfwidth;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/metadata/assigned_directory_seasons.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_database_store.dart'
    show localEpisodeKeyFor;
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';

final RegExp _leadingCnEpisodePattern = RegExp(
  r'^\s*第\s*(?:(\d{1,4})|([〇零]))\s*[話话集回](?!\d)',
);
final RegExp _leadingSuffixCnEpisodePattern = RegExp(
  r'^\s*(\d{1,4})\s*[話话集](?!\d)',
);
final RegExp _leadingAsciiEpisodePattern = RegExp(
  r'^\s*(?:episode|ep\.?|#)\s*(\d{1,4})(?=$|[^A-Za-z0-9])',
  caseSensitive: false,
);

/// 提取分集标题开头的显式集号；未命中返回 null。
///
/// 支持 `第0話`、`第０話`、`第零話`、`第〇話`、`0話`、`Episode 0`、`Ep.00`、
/// `#0` 等显式前缀，绝不匹配裸数字（如 `007`、`100日後に…`、`第1期`）。
int? extractLeadingEpisodeNumber(String title) {
  final String normalized = _normalizeFullwidthLeading(title.trimLeft());
  if (normalized.isEmpty) return null;

  final RegExpMatch? cnMatch = _leadingCnEpisodePattern.firstMatch(normalized);
  if (cnMatch != null) {
    final String? digits = cnMatch.group(1);
    return digits != null ? int.tryParse(digits) : 0;
  }

  final RegExpMatch? suffixMatch = _leadingSuffixCnEpisodePattern.firstMatch(
    normalized,
  );
  if (suffixMatch != null) {
    return int.tryParse(suffixMatch.group(1)!);
  }

  final RegExpMatch? asciiMatch = _leadingAsciiEpisodePattern.firstMatch(
    normalized,
  );
  if (asciiMatch != null) {
    return int.tryParse(asciiMatch.group(1)!);
  }

  return null;
}

String _normalizeFullwidthLeading(String input) =>
    String.fromCharCodes(input.codeUnits.map(fullwidthAsciiToHalfwidth));

/// 推断需要 `+1` 对齐的 0-based 本地集号覆盖：`bookUid -> (season, episode + 1)`。
///
/// [existingOverrides] 含上游（原盘序 / 识别词 / 多季展开 / AniDB 链接）已算出
/// 的覆盖；[lockedMembers] 中的成员保持原地不动；[reservedKeys] 记录已被锁定成员
/// 或 `UserVerified` 占用的 `(season, episode)` 槽位，避免偏移撞槽。
Map<String, (int, int)> resolveZeroBasedEpisodeOverrides({
  required List<VideoBookRow> members,
  required VideoMetadataWork metadata,
  Map<String, (int, int)> existingOverrides = const <String, (int, int)>{},
  Set<String> lockedMembers = const <String>{},
  Set<(int, int)> reservedKeys = const <(int, int)>{},
  AssignedDirectorySeasons directorySeasons = AssignedDirectorySeasons.none,
}) {
  if (metadata.kind != VideoMetadataMediaKind.tv ||
      members.isEmpty ||
      metadata.seasons.isEmpty) {
    return const <String, (int, int)>{};
  }

  final Map<int, VideoMetadataSeason> seasonsByNumber =
      <int, VideoMetadataSeason>{
        for (final VideoMetadataSeason season in metadata.seasons)
          season.seasonNumber: season,
      };
  final bool hasSpecialsSeason = seasonsByNumber.containsKey(0);

  final Map<int, Set<int>> occupiedBySeason = <int, Set<int>>{};
  for (final (int season, int episode) in reservedKeys) {
    (occupiedBySeason[season] ??= <int>{}).add(episode);
  }

  final Map<int, List<({String bookUid, int episode})>> candidatesBySeason =
      <int, List<({String bookUid, int episode})>>{};
  for (final VideoBookRow member in members) {
    if (lockedMembers.contains(member.bookUid)) continue;
    final (int, int)? key = localEpisodeKeyFor(
      member,
      existingOverrides,
      directorySeasons,
    )?.key;
    if (key == null) continue;
    (candidatesBySeason[key.$1] ??= <({String bookUid, int episode})>[]).add((
      bookUid: member.bookUid,
      episode: key.$2,
    ));
  }

  final Map<String, (int, int)> overrides = <String, (int, int)>{};
  for (final MapEntry<int, List<({String bookUid, int episode})>> entry
      in candidatesBySeason.entries) {
    final int seasonNumber = entry.key;
    final List<({String bookUid, int episode})> seasonCandidates = entry.value;
    final VideoMetadataSeason? season = seasonsByNumber[seasonNumber];
    if (season == null || season.episodes.isEmpty) continue;

    final Set<int> providerEpisodes = <int>{
      for (final VideoMetadataEpisode episode in season.episodes)
        episode.episodeNumber,
    };
    if (providerEpisodes.contains(0)) continue;

    final Set<int> localEpisodes = <int>{
      for (final ({String bookUid, int episode}) candidate in seasonCandidates)
        candidate.episode,
    };
    if (!localEpisodes.contains(0) || localEpisodes.any((int e) => e < 0)) {
      continue;
    }

    final Set<int> occupied = occupiedBySeason[seasonNumber] ?? const <int>{};
    final bool allTargetSlotsAvailable = localEpisodes.every(
      (int e) => providerEpisodes.contains(e + 1) && !occupied.contains(e + 1),
    );
    if (!allTargetSlotsAvailable) continue;

    VideoMetadataEpisode? ep1;
    VideoMetadataEpisode? ep2;
    int directTitleMatches = 0;
    int shiftedTitleMatches = 0;
    for (final VideoMetadataEpisode episode in season.episodes) {
      if (episode.episodeNumber == 1) ep1 = episode;
      if (episode.episodeNumber == 2) ep2 = episode;
      final int? titleNumber = extractLeadingEpisodeNumber(episode.title);
      if (titleNumber == null) continue;
      if (titleNumber == episode.episodeNumber) directTitleMatches++;
      if (titleNumber == episode.episodeNumber - 1) shiftedTitleMatches++;
    }

    final int? ep1TitleNum = ep1 == null
        ? null
        : extractLeadingEpisodeNumber(ep1.title);
    final int? ep2TitleNum = ep2 == null
        ? null
        : extractLeadingEpisodeNumber(ep2.title);
    if ((ep1TitleNum != null && ep1TitleNum != 0) ||
        (ep2TitleNum != null && ep2TitleNum != 1) ||
        directTitleMatches > 0) {
      continue;
    }

    final bool titleProven =
        ep1TitleNum == 0 || (ep1TitleNum == null && shiftedTitleMatches >= 2);

    final int n = season.episodes.length;
    final bool isContiguousOneToN =
        n >= 2 &&
        (season.episodeCount == null || season.episodeCount == n) &&
        providerEpisodes.length == n &&
        providerEpisodes.every((int e) => e >= 1 && e <= n);
    final Set<int> combined = <int>{
      ...occupied,
      for (final int e in localEpisodes) e + 1,
    };
    final bool bijectionProven =
        seasonNumber >= 1 &&
        !hasSpecialsSeason &&
        ep1TitleNum == null &&
        directTitleMatches == 0 &&
        isContiguousOneToN &&
        combined.length == n &&
        localEpisodes.length + occupied.length == n;

    if (titleProven || bijectionProven) {
      for (final ({String bookUid, int episode}) candidate
          in seasonCandidates) {
        overrides[candidate.bookUid] = (seasonNumber, candidate.episode + 1);
      }
    }
  }

  return overrides;
}
