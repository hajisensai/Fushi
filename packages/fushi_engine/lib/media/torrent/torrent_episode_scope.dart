/// 一条种子发布的「集数身份」：只凭发布标题判它是单集、集号区间、整季包还是无集数概念。
///
/// 这是「这条发布是不是合集」「覆不覆盖第 N 集」的**唯一判据**：「下载动画」对话框的
/// 选种列表筛选与徽标、字幕匹配与覆盖度徽标（`anime_download_matching.dart`）、控制通道
/// 资源搜索的 `episode` / `pack` 过滤（`ctl_video_discovery_routes.dart`）都从这里取，
/// [NyaaTorrent.isBatch] 也是它的投影。以前对话框筛选用 `isBatch` / `episodeRange` 现推
/// 一套、字幕匹配用这里另一套，整季包（标题只写 `S2` / `Complete` / `全13話`）在前者里
/// 算「单集」、在后者里算「整季」（BUG-1189 同一类分叉）。
library;

import 'package:fushi_engine/media/torrent/nyaa_client.dart'
    show parseNyaaEpisodeRange;
import 'package:fushi_engine/media/video/video_filename_parser.dart';

/// 种子「集数身份」的类别。见 [TorrentEpisodeScope]。
enum TorrentEpisodeScopeKind {
  /// 标题写明集号区间（`01-13`）：按区间逐集对位。
  range,

  /// 单集（`- 07` / `第07話` / `S01E07`）。
  single,

  /// 整季 / 全集包：标了季号或 batch / Complete / BD-BOX / `全13話` 这类整季
  /// 标记，但既没有单集号也没写区间——**集号未知，但「这一包覆盖整季」是确定的**。
  season,

  /// 无集数概念（剧场版 / 单文件）。
  unknown,
}

/// 种子的「集数身份」。见库注释。
class TorrentEpisodeScope {
  const TorrentEpisodeScope._(this.kind, {this.range, this.episode});

  /// 集号区间已知（`01-13`）。
  const TorrentEpisodeScope.range((int, int) range)
    : this._(TorrentEpisodeScopeKind.range, range: range);

  /// 单集。
  const TorrentEpisodeScope.single(int episode)
    : this._(TorrentEpisodeScopeKind.single, episode: episode);

  /// 整季包（集号未知）。[episodeCount] 是标题自报的包内集数（`全13話`），
  /// 标题没写为 null。
  const TorrentEpisodeScope.season({int? episodeCount})
    : this._(TorrentEpisodeScopeKind.season, episode: episodeCount);

  /// 无集数概念。
  const TorrentEpisodeScope.unknown() : this._(TorrentEpisodeScopeKind.unknown);

  final TorrentEpisodeScopeKind kind;

  /// [TorrentEpisodeScopeKind.range] 时的集号区间，其余为 null。
  final (int, int)? range;

  /// [TorrentEpisodeScopeKind.single] 时的集号；[TorrentEpisodeScopeKind.season]
  /// 时是标题自报的包内集数（`全13話` → 13）。其余为 null。
  final int? episode;

  /// 整季包标题自报的包内集数（`全13話` → 13）；非 season 或标题没写为 null。
  int? get seasonEpisodeCount =>
      kind == TorrentEpisodeScopeKind.season ? episode : null;

  /// 多集包（集号区间或整季包）。
  bool get isPack =>
      kind == TorrentEpisodeScopeKind.range ||
      kind == TorrentEpisodeScopeKind.season;

  /// 这条发布是否覆盖第 [episodeNumber] 集：区间按区间、单集按相等；整季包覆盖整季，
  /// 无集数概念的发布判不出——两者都保守算覆盖，免得按集筛选时误杀。
  bool covers(int episodeNumber) => switch (kind) {
    TorrentEpisodeScopeKind.range =>
      range!.$1 <= episodeNumber && episodeNumber <= range!.$2,
    TorrentEpisodeScopeKind.single => episode == episodeNumber,
    TorrentEpisodeScopeKind.season || TorrentEpisodeScopeKind.unknown => true,
  };

  /// 线上形状（控制通道资源列表）：`kind` + 该类别才有的字段。
  Map<String, Object?> toJson() => <String, Object?>{
    'kind': kind.name,
    if (range case (final int from, final int to)) ...<String, Object?>{
      'from': from,
      'to': to,
    },
    if (kind == TorrentEpisodeScopeKind.single) 'episode': episode,
    if (seasonEpisodeCount case final int count) 'count': count,
  };
}

/// 整季包标记（标题里表明「这是整季/全集」但不写集号区间的写法）。季号（`S1` /
/// `Season 2` / `第二季`）由 [parseVideoFilename] 单独识别，此处只补 batch / 完结包关键词。
final RegExp _seasonPackMarker = RegExp(
  r'\b(complete(\s+series)?|batch|bd-?box)\b|全\s*\d{0,3}\s*[话話集]',
  caseSensitive: false,
);

/// 整季包标题自报的集数（`全13話` / `全 26 集` → 13 / 26）。`全話`（无数字）不算。
/// 这是**唯一关于「这一包里有几集」的自述信息**。
final RegExp _seasonPackEpisodeCount = RegExp(r'全\s*(\d{1,3})\s*[话話集]');

/// 判定发布标题 [title] 的集数身份。纯函数。
///
/// 优先级（区间 > 单集 > 整季 > 无）：合集标题常同时被解析出区间末位当「单集号」，
/// 区间存在时它才是真相；而 `S1 [BDRip]` 这类整季包解不出集号，必须落到
/// [TorrentEpisodeScopeKind.season] 而不是「无集数概念」，否则整季字幕全被丢弃。
TorrentEpisodeScope torrentEpisodeScopeOfTitle(String title) {
  final (int, int)? range = parseNyaaEpisodeRange(title);
  if (range != null) return TorrentEpisodeScope.range(range);
  final VideoNameInfo parsed = parseVideoFilename(title);
  final int? episode = parsed.episode;
  if (episode != null) return TorrentEpisodeScope.single(episode);
  if (parsed.season != null || _seasonPackMarker.hasMatch(title)) {
    final RegExpMatch? countMatch = _seasonPackEpisodeCount.firstMatch(title);
    return TorrentEpisodeScope.season(
      episodeCount: countMatch == null
          ? null
          : int.tryParse(countMatch.group(1)!),
    );
  }
  return const TorrentEpisodeScope.unknown();
}
