/// 旧版（v182 及以前）留在 `<下载数据根>/plans/*.json` 与
/// `<下载数据根>/subscriptions/*.json` 里的番剧下载计划 / 订阅的**只读解码**。
///
/// 写这两种文件的代码（计划仓库、完成监听服务、旧订阅服务、选种对话框的落计划）
/// 已全部删除；这里只剩宿主步骤 `n1/legacy_plans_final`
/// （[VideoDownloadLegacyImportStep]）最后导入一次所需的字段。字段名与容错规则
/// 与旧版落盘格式逐字段对应，不要改；下一个正式版连同导入器一起删除。
library;

/// 旧计划里一条已暂存的字幕。
class LegacyPlanSubtitle {
  const LegacyPlanSubtitle({
    required this.fileName,
    required this.stagedPath,
    this.episode,
    this.language,
  });

  final int? episode;
  final String fileName;
  final String stagedPath;
  final String? language;
}

/// 旧番剧下载计划（一颗种子一个文件，id = infohash）。
class LegacyDownloadPlan {
  const LegacyDownloadPlan({
    required this.id,
    required this.createdAtMs,
    required this.seriesTitle,
    required this.torrentTitle,
    required this.magnet,
    required this.qbCategory,
    this.anilistId,
    this.coverUrl,
    this.subtitles = const <LegacyPlanSubtitle>[],
    this.status = statusDownloading,
    this.collectionId,
    this.contentKind = kindVideo,
    this.jimakuEntryId,
    this.subtitleStatus = subtitleNone,
  });

  static const String subtitleNone = 'none';
  static const String subtitlePending = 'pending';
  static const String subtitleResolved = 'resolved';
  static const String subtitleUnavailable = 'unavailable';

  static const String kindVideo = 'video';
  static const String kindBook = 'book';
  static const String kindAuto = 'auto';
  static const String kindAudiobook = 'audiobook';
  static const String kindGame = 'game';

  static const String statusDownloading = 'downloading';
  static const String statusImported = 'imported';
  static const String statusFailed = 'failed';

  final String id;
  final int createdAtMs;
  final int? anilistId;
  final String seriesTitle;
  final String? coverUrl;
  final String torrentTitle;
  final String magnet;
  final String qbCategory;
  final List<LegacyPlanSubtitle> subtitles;
  final String status;
  final int? collectionId;
  final String contentKind;
  final int? jimakuEntryId;
  final String subtitleStatus;
}

/// 解析旧计划 JSON。缺 `id` 返回 null；其余字段缺失 / 类型不对用旧版同一套
/// 安全默认值；`subtitles` 里坏条目逐条跳过。
LegacyDownloadPlan? decodeLegacyDownloadPlan(Map<dynamic, dynamic> raw) {
  try {
    final Object? id = raw['id'];
    if (id is! String || id.isEmpty) return null;
    final List<LegacyPlanSubtitle> subtitles = <LegacyPlanSubtitle>[];
    final Object? rawSubs = raw['subtitles'];
    if (rawSubs is List) {
      for (final Object? s in rawSubs) {
        if (s is! Map) continue;
        final Object? fileName = s['fileName'];
        final Object? stagedPath = s['stagedPath'];
        if (fileName is! String || stagedPath is! String) continue;
        final Object? episode = s['episode'];
        final Object? language = s['language'];
        subtitles.add(
          LegacyPlanSubtitle(
            episode: episode is int ? episode : null,
            fileName: fileName,
            stagedPath: stagedPath,
            language: language is String ? language : null,
          ),
        );
      }
    }
    final Object? status = raw['status'];
    final Object? contentKind = raw['contentKind'];
    final Object? subtitleStatus = raw['subtitleStatus'];
    return LegacyDownloadPlan(
      id: id,
      createdAtMs: _intOr(raw['createdAtMs'], 0),
      anilistId: _intOrNull(raw['anilistId']),
      seriesTitle: _stringOr(raw['seriesTitle'], ''),
      coverUrl: _stringOrNull(raw['coverUrl']),
      torrentTitle: _stringOr(raw['torrentTitle'], ''),
      magnet: _stringOr(raw['magnet'], ''),
      qbCategory: _stringOr(raw['qbCategory'], ''),
      subtitles: subtitles,
      status: status is String && status.isNotEmpty
          ? status
          : LegacyDownloadPlan.statusDownloading,
      collectionId: _intOrNull(raw['collectionId']),
      // 缺字段（更老的计划）→ 视频。
      contentKind: contentKind is String && contentKind.isNotEmpty
          ? contentKind
          : LegacyDownloadPlan.kindVideo,
      jimakuEntryId: _intOrNull(raw['jimakuEntryId']),
      // 缺字段（更老的计划）→ 字幕在选种时就下好了：有暂存条目即 resolved，否则 none。
      subtitleStatus: subtitleStatus is String && subtitleStatus.isNotEmpty
          ? subtitleStatus
          : (subtitles.isEmpty
                ? LegacyDownloadPlan.subtitleNone
                : LegacyDownloadPlan.subtitleResolved),
    );
  } on Object {
    return null;
  }
}

/// 旧番剧订阅（AniList 作品 + 字幕组 + 分辨率的严格追更规则）。
class LegacyDownloadSubscription {
  const LegacyDownloadSubscription({
    required this.id,
    required this.createdAtMs,
    required this.anilistId,
    required this.seriesTitle,
    required this.nyaaQuery,
    required this.category,
    required this.releaseGroup,
    required this.startAfterEpisode,
    this.coverUrl,
    this.resolution,
    this.jimakuEntryId,
    this.jimakuEntryName,
    this.jimakuLanguage,
    this.trustedOnly = false,
    this.enabled = true,
    this.processedEpisodes = const <int>{},
    this.lastCheckedAtMs,
    this.lastMatchedAtMs,
    this.lastError,
  });

  final String id;
  final int createdAtMs;
  final int anilistId;
  final String seriesTitle;
  final String? coverUrl;
  final String nyaaQuery;
  final String category;
  final bool trustedOnly;
  final String releaseGroup;
  final String? resolution;
  final int? jimakuEntryId;
  final String? jimakuEntryName;
  final String? jimakuLanguage;
  final int startAfterEpisode;
  final Set<int> processedEpisodes;
  final bool enabled;
  final int? lastCheckedAtMs;
  final int? lastMatchedAtMs;
  final String? lastError;
}

/// 解析旧订阅 JSON。身份字段（id / AniList id / 标题 / 搜索词 / 字幕组 / 起点集）
/// 缺一不可，缺了返回 null；其余字段用旧版同一套默认值。
LegacyDownloadSubscription? decodeLegacyDownloadSubscription(
  Map<dynamic, dynamic> raw,
) {
  try {
    final Object? id = raw['id'];
    final Object? anilistId = raw['anilistId'];
    final Object? title = raw['seriesTitle'];
    final Object? query = raw['nyaaQuery'];
    final Object? group = raw['releaseGroup'];
    final Object? anchor = raw['startAfterEpisode'];
    if (id is! String ||
        id.isEmpty ||
        anilistId is! int ||
        title is! String ||
        query is! String ||
        group is! String ||
        group.trim().isEmpty ||
        anchor is! int) {
      return null;
    }
    final Set<int> processed = <int>{};
    final Object? rawProcessed = raw['processedEpisodes'];
    if (rawProcessed is List) {
      processed.addAll(rawProcessed.whereType<int>().where((int e) => e > 0));
    }
    final Object? category = raw['category'];
    return LegacyDownloadSubscription(
      id: id,
      createdAtMs: _intOr(raw['createdAtMs'], 0),
      anilistId: anilistId,
      seriesTitle: title,
      coverUrl: _stringOrNull(raw['coverUrl']),
      nyaaQuery: query,
      category: category is String && category.trim().isNotEmpty
          ? category
          : '1_0',
      trustedOnly: raw['trustedOnly'] == true,
      releaseGroup: group.trim(),
      resolution: _stringOrNull(raw['resolution']),
      jimakuEntryId: _intOrNull(raw['jimakuEntryId']),
      jimakuEntryName: _stringOrNull(raw['jimakuEntryName']),
      jimakuLanguage: _stringOrNull(raw['jimakuLanguage']),
      startAfterEpisode: anchor,
      processedEpisodes: processed,
      enabled: raw['enabled'] != false,
      lastCheckedAtMs: _intOrNull(raw['lastCheckedAtMs']),
      lastMatchedAtMs: _intOrNull(raw['lastMatchedAtMs']),
      lastError: _stringOrNull(raw['lastError']),
    );
  } on Object {
    return null;
  }
}

int _intOr(Object? value, int fallback) => value is int ? value : fallback;

int? _intOrNull(Object? value) => value is int ? value : null;

String _stringOr(Object? value, String fallback) =>
    value is String ? value : fallback;

String? _stringOrNull(Object? value) => value is String ? value : null;
