import 'package:fushi_engine/media/video/library/video_download_job_records.dart';
import 'package:drift/drift.dart' show Value;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart'
    show
        VideoDownloadJobDeleteIncomplete,
        VideoDownloadRetainedBackendTorrent,
        buildPersistedVideoDownloadJobDetails;
import 'package:fushi_engine/sync/downloads/host_download_host.dart';

/// 内存里的代下载 host：任务按 `j1`、`j2`… 发号，状态转移与管线同口径（暂停 =
/// `cancelled`，重试 / 恢复回 `active`），记下每次写操作。下载操作的三个宿主（admin、
/// 互联、agent 目录）挂的是同一份 engine 实现，测试只换这个门面。
class FakeDownloadHost implements HostDownloadHost {
  final Map<String, VideoDownloadJobRow> jobs = <String, VideoDownloadJobRow>{};
  final List<HostDownloadAddRequest> added = <HostDownloadAddRequest>[];

  /// 写操作的记录：`add j1`、`cancel j1`、`delete j1 files=true`…
  final List<String> calls = <String>[];

  /// [getJob] 被读了几次（长任务轮询的读数）。
  int getJobCalls = 0;

  /// 删除时缺省删不删文件（无头服务端缺省删，app 当 host 缺省留）。
  bool deleteFilesByDefault = true;

  /// 非 null 时 [add] 直接抛它（模拟管线 / 后端的类型化拒绝）。
  Exception? addError;

  /// 删除时被占用、删不掉的已下载文件（按任务 id）：与管线同口径，任务行照删，再抛
  /// [VideoDownloadJobDeleteIncomplete]（只在实际删文件时）。
  final Map<String, List<String>> lockedFiles = <String, List<String>>{};

  /// 删除时没能从下载后端摘掉的种子（任务 id → info hash）：与管线同口径，任务行照删，
  /// 再抛带 [VideoDownloadJobDeleteIncomplete.retainedTorrent] 的
  /// [VideoDownloadJobDeleteIncomplete]。
  final Map<String, String> retainedTorrents = <String, String>{};

  int _seq = 0;

  /// 清空任务表、记录与发号（同一个 host 换一个宿主再跑一遍用例时）。
  void reset() {
    jobs.clear();
    added.clear();
    calls.clear();
    getJobCalls = 0;
    addError = null;
    lockedFiles.clear();
    retainedTorrents.clear();
    _seq = 0;
  }

  /// 放一条现成的任务进表。
  void put(
    String jobId, {
    String title = 'Work',
    String lifecycle = VideoDownloadJobLifecycle.active,
    String? lastError,
    int priority = 0,
  }) => jobs[jobId] = fakeDownloadJobRow(
    jobId,
    title: title,
    lifecycle: lifecycle,
    lastError: lastError,
    priority: priority,
  );

  /// 改一条任务的生命周期（模拟下载推进）。
  void setLifecycle(String jobId, String lifecycle, {String? lastError}) =>
      jobs[jobId] = jobs[jobId]!.copyWith(
        lifecycle: lifecycle,
        lastError: Value<String?>(lastError),
      );

  @override
  Future<Map<String, Object?>> capability() async => const <String, Object?>{
    'supported': true,
    'backend': 'embedded',
    'kinds': <String>['video'],
  };

  @override
  Future<List<VideoDownloadJobRow>> listJobs() async =>
      jobs.values.toList(growable: false);

  @override
  Future<VideoDownloadJobRow?> getJob(String jobId) async {
    getJobCalls++;
    return jobs[jobId];
  }

  @override
  Future<String> add(HostDownloadAddRequest request) async {
    if (addError case final Exception error) throw error;
    final String id = 'j${++_seq}';
    added.add(request);
    put(id, title: request.title);
    calls.add('add $id');
    return id;
  }

  @override
  Future<List<VideoDownloadJobSubtitleRow>?> listJobSubtitles(
    String jobId,
  ) async =>
      jobs.containsKey(jobId) ? const <VideoDownloadJobSubtitleRow>[] : null;

  @override
  Future<HostDownloadJobDetails?> jobDetails(String jobId) async {
    final VideoDownloadJobRow? job = jobs[jobId];
    if (job == null) return null;
    return (
      details: buildPersistedVideoDownloadJobDetails(
        job,
        const <VideoDownloadJobFileRow>[],
      ),
      location: null,
    );
  }

  @override
  Future<void> cancelJob(String jobId) async {
    calls.add('cancel $jobId');
    setLifecycle(jobId, VideoDownloadJobLifecycle.cancelled);
  }

  @override
  Future<void> retryJob(String jobId) async {
    calls.add('retry $jobId');
    setLifecycle(jobId, VideoDownloadJobLifecycle.active);
  }

  @override
  Future<void> resumeJob(String jobId) async {
    calls.add('resume $jobId');
    setLifecycle(jobId, VideoDownloadJobLifecycle.active);
  }

  @override
  Future<void> setJobPriority(String jobId, int priority) async {
    calls.add('priority $jobId $priority');
    jobs[jobId] = jobs[jobId]!.copyWith(priority: priority);
  }

  @override
  Future<bool> deleteJob(String jobId, {bool? deleteFiles}) async {
    final bool effective = deleteFiles ?? deleteFilesByDefault;
    calls.add('delete $jobId files=$effective');
    jobs.remove(jobId);
    final List<String> locked = effective
        ? lockedFiles[jobId] ?? const <String>[]
        : const <String>[];
    final String? retained = retainedTorrents[jobId];
    if (locked.isNotEmpty || retained != null) {
      throw VideoDownloadJobDeleteIncomplete(
        deleteFiles: effective,
        paths: List<String>.unmodifiable(locked),
        retainedTorrent: retained == null
            ? null
            : VideoDownloadRetainedBackendTorrent(
                torrentId: retained,
                reason: 'the download backend refused to remove it',
              ),
      );
    }
    return effective;
  }
}

/// 一条最小的视频下载任务行。
VideoDownloadJobRow fakeDownloadJobRow(
  String jobId, {
  String title = 'Work',
  String lifecycle = VideoDownloadJobLifecycle.active,
  String? lastError,
  int priority = 0,
}) => VideoDownloadJobRow(
  jobId: jobId,
  resourceProvider: 'interconnect',
  selectedResourceId: jobId,
  magnetUri: null,
  resourceTitle: null,
  torrentHash: null,
  metadataProvider: null,
  externalId: null,
  mediaKind: 'movie',
  discoveryCategory: null,
  title: title,
  year: null,
  season: null,
  coverUrl: null,
  backendKind: 'embedded',
  backendTaskId: null,
  backendProfileId: 'default',
  fingerprint: 'embedded-test',
  category: 'fushi-video',
  targetSourceId: null,
  collectionId: null,
  organizationPolicy: 'library',
  subtitlePolicy: 'none',
  observedSavePath: null,
  targetRelativeRoot: null,
  lifecycle: lifecycle,
  stage: VideoDownloadJobStage.download,
  stageProgress: 0.5,
  priority: priority,
  attemptCount: 0,
  maxAttempts: 3,
  nextAttemptAt: null,
  claimedBy: null,
  claimExpiresAt: null,
  lastError: lastError,
  createdAt: 1,
  updatedAt: 2,
  completedAt: null,
);
