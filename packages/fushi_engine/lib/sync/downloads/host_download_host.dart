/// 互联 host 的「代下载」能力（设计 §3.3：下载 = 改变 host 的库）。
///
/// 客户端交一条磁链（或一份 .torrent），host 用自己的下载管线（qBittorrent /
/// 内置引擎）下到自己的库里；完成后经既有 `/api/library/videos` + `/stream` 消费。
/// 这里只定义接口与 wire 形状；实现有两份：无头服务端 `ServerDownloadHost`（视频 +
/// 小说 / 漫画 / 有声书；没有游戏库，也接不了 PDF）与 app 当 host 的
/// `AppDownloadHost`（视频 + 发现页四个非视频域）。两边完成后都走引擎的
/// `DiscoveryImportExecutor` 按域入库，差别只在各自装配了哪些域原语。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:fushi_engine/media/video/subtitle/video_subtitle_policy.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_config.dart'
    show kSelectableVideoMetadataProviders;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart'
    show DiscoveryMediaKind;
import 'package:fushi_engine/media/torrent/torrent_metainfo.dart';
import 'package:fushi_engine/media/video/download/video_download_backend_identity.dart'
    show VideoDownloadBackendTarget;
import 'package:fushi_engine/media/torrent/torrent_backend.dart'
    show TorrentFileEntry, TorrentSnapshot, torrentLegacyStateWord;
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart'
    show
        VideoDownloadJobDetails,
        VideoDownloadManualEnqueueRequest,
        VideoDownloadPipelineActionRequired,
        VideoDownloadPipelineService,
        buildPersistedVideoDownloadJobDetails;
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart'
    show VideoMetadataMediaKind;

/// `/api/downloads` POST 的 `discoveryKind` 可取值（`DiscoveryMediaKind.name`）。
/// 视频任务不带这个字段；host 在 `capability()['kinds']` 里宣告自己收哪些。
const Set<String> kHostDownloadDiscoveryKinds = <String>{
  'novel',
  'manga',
  'audiobook',
  'game',
};

/// 作品身份可直取的资料源（与刮削「可选主源」同一组）。
final Set<String> kHostDownloadMetadataProviders = Set<String>.unmodifiable(
  kSelectableVideoMetadataProviders.map((kind) => kind.name),
);

abstract interface class HostDownloadHost {
  /// `/api/capabilities` 的 `downloads` 字段：`{supported, backend, kinds}`。
  /// `kinds` 是 `video` 加上 host 能按域入库的 [kHostDownloadDiscoveryKinds] 子集。
  Future<Map<String, Object?>> capability();

  Future<List<VideoDownloadJobRow>> listJobs();

  /// 一个任务；不存在返回 null（操作层回 404）。
  Future<VideoDownloadJobRow?> getJob(String jobId);

  /// 投一条下载，返回 jobId。字段语义见 [HostDownloadAddRequest]。host 不收
  /// [HostDownloadAddRequest.discoveryKind] 那个域、或不认 [HostDownloadAddRequest.targetSourceId]
  /// 那个目标库时抛 [ArgumentError]（操作层映射成 400）。
  Future<String> add(HostDownloadAddRequest request);

  /// 任务的字幕行（`video_download_job_subtitles`）；任务不存在返回 null（路由 404）。
  Future<List<VideoDownloadJobSubtitleRow>?> listJobSubtitles(String jobId);

  /// 种子详情（文件清单、种子快照、落盘位置）；任务不存在返回 null。没有管线时退回
  /// 持久化的那一半（与下载页任务详情对话框同一份数据）。
  Future<HostDownloadJobDetails?> jobDetails(String jobId);

  /// 暂停（管线里名为 cancel：已下数据保留，[resumeJob] 续传）。
  Future<void> cancelJob(String jobId);

  Future<void> retryJob(String jobId);

  /// 恢复一个已暂停（`cancelled`）的任务。
  Future<void> resumeJob(String jobId);

  /// 排队优先级（数值越大越先取）。
  Future<void> setJobPriority(String jobId, int priority);

  /// 删除任务，返回实际是否连已下载数据一起删了。[deleteFiles] 是调用方的显式选择
  /// （`DELETE …?deleteFiles=`）：给了就按它删 / 留；null = 调用方没表态（旧客户端、
  /// WebUI），各 host 保持各自的历史缺省（app 当 host 只移出列表，无头服务端连数据
  /// 一起删，BUG-3437）。任务行已删、但有已下载文件被占用没删掉、或种子没能从下载
  /// 后端摘掉时抛管线的 `VideoDownloadJobDeleteIncomplete`；操作门面
  /// （`HostDownloadOpFacade.delete`）把它收成带没删掉的文件清单（BUG-5864）与
  /// `retainedTorrent` 的 200 回包，不当错误。
  Future<bool> deleteJob(String jobId, {bool? deleteFiles});
}

/// [HostDownloadHost.jobDetails] 的结果。
typedef HostDownloadJobDetails = ({
  VideoDownloadJobDetails details,
  String? location,
});

/// 两个 host 实现（app 当 host 的 `AppDownloadHost`、无头服务端的 `ServerDownloadHost`）
/// 共用的任务操作：两边都是「一张 `video_download_jobs` 表 + 一条下载管线」，只差管线
/// 与后端落点从哪来。读任务、字幕、详情、暂停 / 重试 / 恢复 / 优先级只在这里写一份；
/// 新建（目标库与能收的域）和删除（文件去留的缺省）是各 host 自己的语义。
mixin PipelineHostDownloadJobs implements HostDownloadHost {
  /// 任务表所在的库。
  FushiDatabase get jobsDatabase;

  /// 现取的下载管线；null = 这台机器此刻没有可用的下载后端。
  VideoDownloadPipelineService? get jobsPipeline;

  /// 要动后端的操作必须有管线；没有就是要用户先配好下载后端（409 `action_required`）。
  VideoDownloadPipelineService get requireJobsPipeline =>
      jobsPipeline ??
      (throw const VideoDownloadPipelineActionRequired(
        'downloads are not configured on this host',
      ));

  @override
  Future<List<VideoDownloadJobRow>> listJobs() =>
      jobsDatabase.getVideoDownloadJobs();

  @override
  Future<VideoDownloadJobRow?> getJob(String jobId) =>
      jobsDatabase.getVideoDownloadJob(jobId);

  @override
  Future<List<VideoDownloadJobSubtitleRow>?> listJobSubtitles(
    String jobId,
  ) async {
    if (await getJob(jobId) == null) return null;
    return jobsDatabase.getVideoDownloadJobSubtitles(jobId);
  }

  @override
  Future<HostDownloadJobDetails?> jobDetails(String jobId) async {
    final VideoDownloadJobRow? job = await getJob(jobId);
    if (job == null) return null;
    final VideoDownloadPipelineService? pipeline = jobsPipeline;
    if (pipeline == null) {
      return (
        details: buildPersistedVideoDownloadJobDetails(
          job,
          await jobsDatabase.getVideoDownloadJobFiles(jobId),
        ),
        location: null,
      );
    }
    return (
      details: await pipeline.loadJobDetails(jobId),
      location: await pipeline.resolveJobLocation(jobId),
    );
  }

  @override
  Future<void> cancelJob(String jobId) => requireJobsPipeline.cancelJob(jobId);

  @override
  Future<void> retryJob(String jobId) => requireJobsPipeline.retryJob(jobId);

  @override
  Future<void> resumeJob(String jobId) => requireJobsPipeline.resumeJob(jobId);

  @override
  Future<void> setJobPriority(String jobId, int priority) =>
      requireJobsPipeline.setJobPriority(jobId, priority);
}

/// 能否恢复：`cancelled` 是**用户暂停**这一生命周期的冻结 DB 值（见
/// `VideoDownloadPipelineService.cancelJob`：它不删已下载数据、底层调 pauseTorrent），
/// 所以「已暂停」才是它的真实语义。下载页任务卡与下载操作同一条判据。
bool videoDownloadJobCanResume(VideoDownloadJobRow job) =>
    job.lifecycle == VideoDownloadJobLifecycle.cancelled;

/// 优先级只对「还会被取走」的任务有意义。已完成 / 已暂停的任务调了也不会重新
/// 排队，露出来只会让人以为能插队。下载页任务卡与下载操作同一条判据。
bool videoDownloadJobCanSetPriority(VideoDownloadJobRow job) =>
    job.lifecycle == VideoDownloadJobLifecycle.active ||
    job.lifecycle == VideoDownloadJobLifecycle.needsAttention;

/// `/api/capabilities` 的 downloads 段里声明「DELETE 认 deleteFiles 参数」的键。
/// 老 host 没有这个键 → 客户端不能让用户选，删除语义按 host 历史缺省。
const String kHostDownloadDeleteFilesParamCapability = 'deleteFilesParam';

/// `POST /api/downloads` 的请求（字段与校验见 [HostDownloadAddRequest.fromJson]）。
///
/// 老客户端只发 `magnet / title / mediaKind / discoveryKind`，其余字段缺省即旧行为。
class HostDownloadAddRequest {
  HostDownloadAddRequest({
    required this.title,
    this.magnetUri,
    this.metainfo,
    this.selectedFileIndexes,
    this.mediaKind = 'movie',
    this.discoveryKind,
    this.year,
    this.metadataProvider,
    this.externalId,
    this.subtitlePolicy,
    this.targetSourceId,
  });

  /// 只有磁链的最简形状。
  HostDownloadAddRequest.magnet({
    required String this.magnetUri,
    required this.title,
    this.mediaKind = 'movie',
    this.discoveryKind,
  }) : metainfo = null,
       selectedFileIndexes = null,
       year = null,
       metadataProvider = null,
       externalId = null,
       subtitlePolicy = null,
       targetSourceId = null;

  /// 解析并校验 wire JSON；不合法抛 [FormatException]（路由映射成 400，消息即原因）：
  ///
  /// * `magnet` 与 `torrent`（.torrent 文件字节的 base64）恰好给一个；
  /// * `files`（旧名 `fileIndexes` 由参数声明归一，`OpParam.legacyNames`）：只下载这些
  ///   metainfo 文件下标（要求 `torrent`，下标必须存在）；选中全部文件 = 整颗 torrent（管线
  ///   `enqueueManual` 统一降级，单文件种子传 `[0]` 同理）；
  /// * `year`：作品年份；
  /// * `metadataProvider` + `externalId`：成对给出，可选主源 + 正整数
  ///   id；入库后按这个身份直接刮削，不再按标题搜。只用于视频任务；
  /// * `subtitlePolicy`：`none` | `bestEffort` | `required`（缺省 none）；
  /// * `title` 缺省取磁链的显示名（`dn`）或种子名，都没有才 400。
  ///
  /// [targetSourceId] 不在 wire 上，见 [HostDownloadAddRequest.targetSourceId]。
  factory HostDownloadAddRequest.fromJson(
    Map<Object?, Object?> json, {
    int? targetSourceId,
  }) {
    String? str(String key) {
      final Object? v = json[key];
      if (v == null) return null;
      final String t = v.toString().trim();
      return t.isEmpty ? null : t;
    }

    final String? magnet = str('magnet');
    final String? torrent = str('torrent');
    if (magnet == null && torrent == null) {
      throw const FormatException('Missing magnet');
    }
    if (magnet != null && torrent != null) {
      throw const FormatException('give either magnet or torrent, not both');
    }
    InspectedTorrentMetainfo? metainfo;
    if (torrent != null) {
      final Uint8List bytes;
      try {
        bytes = base64Decode(torrent);
      } on FormatException {
        throw const FormatException(
          'torrent must be the base64 of a .torrent file',
        );
      }
      metainfo = inspectTorrentMetainfo(bytes);
    }
    final String title =
        str('title') ??
        (magnet == null
            ? metainfo?.suggestedName?.trim()
            : magnetDisplayName(magnet)) ??
        (throw const FormatException(
          'Missing title (the magnet has no dn / the torrent has no name)',
        ));
    if (title.isEmpty) throw const FormatException('Missing title');
    final String mediaKind = str('mediaKind') ?? 'movie';
    if (mediaKind != 'movie' && mediaKind != 'tv') {
      throw const FormatException('mediaKind must be movie or tv');
    }
    final String? discoveryKind = str('discoveryKind');
    if (discoveryKind != null &&
        !kHostDownloadDiscoveryKinds.contains(discoveryKind)) {
      throw FormatException(
        'discoveryKind must be one of ${kHostDownloadDiscoveryKinds.join(', ')}',
      );
    }
    final Set<int>? files = _parseFileIndexes(json['files'], metainfo);
    final int? year = _parseYear(json['year']);
    final String? provider = str('metadataProvider')?.toLowerCase();
    final String? rawExternalId = str('externalId');
    if ((provider == null) != (rawExternalId == null)) {
      throw const FormatException(
        'metadataProvider and externalId must be given together',
      );
    }
    String? externalId;
    if (provider != null) {
      if (!kHostDownloadMetadataProviders.contains(provider)) {
        throw FormatException(
          'metadataProvider must be one of '
          '${kHostDownloadMetadataProviders.join(', ')}',
        );
      }
      final int? id = int.tryParse(rawExternalId!);
      if (id == null || id <= 0) {
        throw FormatException(
          'externalId must be a positive integer: $rawExternalId',
        );
      }
      externalId = '$id';
    }
    if (discoveryKind != null && (provider != null || year != null)) {
      throw const FormatException(
        'year / metadataProvider only apply to video tasks (no discoveryKind)',
      );
    }
    return HostDownloadAddRequest(
      title: title,
      magnetUri: magnet,
      metainfo: metainfo,
      selectedFileIndexes: files,
      mediaKind: mediaKind,
      discoveryKind: discoveryKind,
      year: year,
      metadataProvider: provider,
      externalId: externalId,
      subtitlePolicy: _parseSubtitlePolicy(str('subtitlePolicy')),
      targetSourceId: targetSourceId,
    );
  }

  final String title;
  final String? magnetUri;
  final InspectedTorrentMetainfo? metainfo;

  /// null = 整颗 torrent。
  final Set<int>? selectedFileIndexes;

  /// `movie` | `tv`；[discoveryKind] 非空时无意义。
  final String mediaKind;

  /// 非视频内容（[kHostDownloadDiscoveryKinds]）；null = 视频任务。
  final String? discoveryKind;
  final int? year;
  final String? metadataProvider;
  final String? externalId;

  /// null = 管线缺省（none）。
  final VideoDownloadSubtitlePolicy? subtitlePolicy;

  /// 视频任务的目标库（受管视频来源 id）；null = host 按自己的缺省落地。不在 wire 上：
  /// 只有 app 控制通道（`dl add --source`）给，由操作层按名字取出后带进来
  /// （[hostDownloadAddRequestOf]）。
  final int? targetSourceId;

  /// 交给 `VideoDownloadPipelineService.enqueueManual` 的请求（两个 host 实现共用）。
  VideoDownloadManualEnqueueRequest toEnqueueRequest({
    required VideoDownloadBackendTarget backendTarget,
    required DiscoveryMediaKind? discoveryKind,
    required int? targetSourceId,
  }) => VideoDownloadManualEnqueueRequest(
    title: title,
    backendTarget: backendTarget,
    magnetUri: magnetUri,
    metainfo: metainfo,
    selectedFileIndexes: selectedFileIndexes,
    metadataProvider: metadataProvider,
    externalId: externalId,
    year: year,
    discoveryKind: discoveryKind,
    mediaKind: mediaKind == 'tv'
        ? VideoMetadataMediaKind.tv
        : VideoMetadataMediaKind.movie,
    targetSourceId: targetSourceId,
    subtitlePolicy: subtitlePolicy ?? VideoDownloadSubtitlePolicy.none,
  );
}

Set<int>? _parseFileIndexes(Object? raw, InspectedTorrentMetainfo? metainfo) {
  if (raw == null) return null;
  if (raw is! List || raw.isEmpty) {
    throw const FormatException(
      'files must be a non-empty list of file indexes',
    );
  }
  if (metainfo == null) {
    throw const FormatException(
      'files requires torrent (a magnet carries no file list)',
    );
  }
  final int count = metainfo.files.length;
  if (count == 0) {
    throw const FormatException(
      'this torrent exposes no stable file indexes (pure v2); download it whole',
    );
  }
  final Set<int> indexes = <int>{};
  for (final Object? value in raw) {
    // 操作层按字符串数组收（CLI `--files 0,2`、JSON 整数都行），这里统一成整数。
    final int? index = value is int
        ? value
        : value is String
        ? int.tryParse(value.trim())
        : null;
    if (index == null || index < 0 || index >= count) {
      throw FormatException(
        'file index $value is out of range 0..${count - 1}',
      );
    }
    indexes.add(index);
  }
  return indexes;
}

int? _parseYear(Object? raw) {
  if (raw == null) return null;
  final int? year = raw is int ? raw : int.tryParse('$raw'.trim());
  if (year == null || year < 1850 || year > 2200) {
    throw FormatException('year is not a plausible year: $raw');
  }
  return year;
}

VideoDownloadSubtitlePolicy? _parseSubtitlePolicy(String? name) {
  if (name == null) return null;
  final VideoDownloadSubtitlePolicy? policy = VideoDownloadSubtitlePolicy.values
      .asNameMap()[name];
  if (policy == null) {
    throw FormatException(
      'subtitlePolicy must be one of '
      '${VideoDownloadSubtitlePolicy.values.map((VideoDownloadSubtitlePolicy p) => p.name).join(', ')}',
    );
  }
  return policy;
}

/// 与 app 下载中心同一套字段名（`VideoDownloadJobLifecycle` / `VideoDownloadJobStage`
/// 的字符串值原样上线）。
Map<String, Object?> videoDownloadJobToWire(
  VideoDownloadJobRow row,
) => <String, Object?>{
  'jobId': row.jobId,
  'title': row.title,
  'lifecycle': row.lifecycle,
  'stage': row.stage,
  'stageProgress': row.stageProgress,
  'priority': row.priority,
  'torrentHash': row.torrentHash,
  'mediaKind': row.mediaKind,
  if (row.year != null) 'year': row.year,
  if (row.metadataProvider != null) 'metadataProvider': row.metadataProvider,
  if (row.externalId != null) 'externalId': row.externalId,
  if (row.lastError != null) 'lastError': row.lastError,
  'createdAt': row.createdAt,
  'updatedAt': row.updatedAt,
  if (row.completedAt != null) 'completedAt': row.completedAt,
};

/// `video_download_job_subtitles` 一行的 wire 形状
/// （`GET /api/downloads/<id>/subtitles`）。
Map<String, Object?> videoDownloadJobSubtitleToWire(
  VideoDownloadJobSubtitleRow row,
) => <String, Object?>{
  'subtitleId': row.subtitleId,
  'provider': row.provider,
  'status': row.status,
  if (row.language != null) 'language': row.language,
  if (row.season != null) 'season': row.season,
  if (row.episode != null) 'episode': row.episode,
  if (row.originalFileName != null) 'originalFileName': row.originalFileName,
  if (row.finalPath != null)
    'finalPath': rootRegistry.tryResolveNullable(row.finalPath),
  if (row.error != null) 'error': row.error,
  'createdAt': row.createdAt,
  'updatedAt': row.updatedAt,
};

/// 磁链里的显示名（`dn`）；没有返回 null。
String? magnetDisplayName(String magnet) {
  final Uri? uri = Uri.tryParse(magnet.trim());
  final String? dn = uri?.queryParameters['dn']?.trim();
  return (dn == null || dn.isEmpty) ? null : dn;
}

/// 操作层（三个宿主共用的 `buildDownloadOps`）收到的新建字段 → [HostDownloadAddRequest]：
/// 与互联 wire 同一份解析（[HostDownloadAddRequest.fromJson]），外加两处操作层的写法：
///
/// * `mediaKind` 直接给发现页类型（`dl add --kind novel`）= `discoveryKind`；
/// * `files` 可以是 `"0,2"` 这样逗号分隔的字符串（CLI 的多值选项原样转发）；
/// * `source`（app `dl add --source`）= 视频任务的目标库。
HostDownloadAddRequest hostDownloadAddRequestOf(Map<String, Object?> values) {
  final Map<String, Object?> wire = <String, Object?>{...values}
    ..remove('source');
  final Object? kind = wire['mediaKind'];
  if (kind is String &&
      wire['discoveryKind'] == null &&
      kHostDownloadDiscoveryKinds.contains(kind)) {
    wire['discoveryKind'] = kind;
    wire['mediaKind'] = 'movie';
  }
  final Object? files = wire['files'];
  if (files is List) wire['files'] = _splitCommaItems(files);
  final Object? source = values['source'];
  return HostDownloadAddRequest.fromJson(
    wire,
    targetSourceId: source is int ? source : null,
  );
}

List<Object?> _splitCommaItems(List<Object?> raw) {
  final List<Object?> out = <Object?>[];
  for (final Object? item in raw) {
    if (item is! String) {
      out.add(item);
      continue;
    }
    for (final String part in item.split(',')) {
      if (part.trim().isNotEmpty) out.add(part.trim());
    }
  }
  return out;
}

/// 下载任务详情：种子快照 + 文件清单 + 落盘位置（与下载页任务详情对话框同一份数据）。
Map<String, Object?> downloadJobDetailsToWire(HostDownloadJobDetails job) {
  final VideoDownloadJobDetails details = job.details;
  final TorrentSnapshot s = details.snapshot;
  return <String, Object?>{
    'backendOnline': details.backendOnline,
    'liveData': details.liveDataAbsence.name,
    'torrent': <String, Object?>{
      'hash': s.hash,
      'name': s.name,
      // 旧调用方只认 `state` 并按词表解读：继续发它能懂的词，新调用方读 `phase`。
      'state': torrentLegacyStateWord(s),
      'phase': s.phase.name,
      'progress': s.progress,
      if (s.totalSizeBytes >= 0) 'totalBytes': s.totalSizeBytes,
      if (s.amountLeft >= 0) 'leftBytes': s.amountLeft,
      'downRateBps': s.downRateBps,
      'upRateBps': s.upRateBps,
      if (s.savePath.isNotEmpty) 'savePath': s.savePath,
    },
    'location': ?job.location,
    'files': <Map<String, Object?>>[
      for (final TorrentFileEntry f in details.files)
        <String, Object?>{
          'index': f.index,
          'name': f.name,
          'bytes': f.size,
          'progress': f.progress,
        },
    ],
  };
}
