/// 发现页 HTTP 直链下载队列：app 生命周期常驻（组装点懒建），发现页负责
/// enqueue，关闭页面**不**中断下载（统一下载中心语义，与 torrent 任务同级）。
///
/// 执行模型与重试语义照搬 `MokuroMoeDownloadQueue`（顺序一次一个任务；单任务
/// 失败/取消只标记该任务、继续下一个；自动重试**就地复活**同一任务对象、退避
/// 期间不占执行位；手动重试清零自动重试预算）。字节层复用 `ResumableDownloader`
/// （`.part` 续传 + Range + 原子 promote），失败/取消保留 `.part`，重试即续传。
///
/// torrent payload **不进本队列**：UI 拿到 `DiscoveryPayloadKind.torrent` 的条目
/// 直接分流给 torrent 后端（`pushGenericMagnet` 链路）。这里若 resolve 出
/// torrent（源实现 bug）按不可重试失败处理。
///
/// 下载完成后经注入的 [DiscoveryDownloadImporter] 自动入库；导入失败不自动
/// 重试（同一份坏数据重跑不会变好），落 failed 等用户手动重试（重试会因目标
/// 文件已存在而跳过下载、直接重导）。
library;

import 'dart:async';
import 'dart:io';

import 'package:fushi_cli/fushi_cli.dart'
    show ProcessLocalId, ProcessLocalTable;
import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi_engine/media/discovery/download_gateway_challenge.dart';
import 'package:fushi_engine/media/discovery/import/discovery_import_plan.dart'
    show DiscoveryImportBlockedException, DiscoveryImportBlocker;
import 'package:fushi_engine/utils/misc/resumable_downloader.dart';
import 'package:fushi_engine/utils/misc/safe_file_name.dart';
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:fushi_engine/utils/net/redirect_headers.dart';
import 'package:meta/meta.dart';
import 'package:fushi_engine/foundation/engine_notifier.dart';

/// 自动重试退避梯度；长度即最大自动重试次数（语义同 `kMokuroMoeRetryBackoff`）。
const List<Duration> kDiscoveryDownloadRetryBackoff = <Duration>[
  Duration(seconds: 2),
  Duration(seconds: 8),
  Duration(seconds: 20),
];

/// 把条目物化成可执行 payload（生产接 `MediaDiscoverySource.resolvePayload`；
/// 注入函数而非源对象，队列不依赖源注册表）。
typedef DiscoveryPayloadResolver =
    Future<DiscoveryPayload> Function(DiscoveryResourceItem item);

/// 下载完成后的自动入库回调（按 [DiscoveryResourceItem.kind] 分派到各域导入器；
/// 生产分派表在组装点注入，本队列不 import 任何域代码）。
typedef DiscoveryDownloadImporter =
    Future<DiscoveryImportOutcome> Function(
      DiscoveryDownloadTask task,
      File file,
    );

/// 测试注入口：替换真实网络（绕 HttpClient）。
typedef DiscoveryDownloadOpen =
    Future<ResumableDownloadResponse> Function(
      Uri uri,
      Map<String, String> headers,
    );

/// 一次自动入库的结果。
class DiscoveryImportOutcome {
  const DiscoveryImportOutcome({
    this.importedCount = 0,
    this.summary,
    this.deferred = false,
    this.importedKeys = const <String>[],
  });

  /// 实际新建的库条目数（0 = 已在库被跳过等）。
  final int importedCount;

  /// 给任务行展示的一句话结果（入库标题等）。
  final String? summary;

  /// 此次导入产出（或确认归属）的作品键列表，供下载任务记录作品归属（#6293）。
  final List<String> importedKeys;

  /// 入库被移交给后台后续步骤（有声书：排进转录后入库队列），此刻还没有条目
  /// 落库。与「0 条新增 = 已在库被跳过」区分开，任务行据此说「转录中」而不是
  /// 「已导入 0」。
  final bool deferred;

  /// 导入跑完了却没有新条目：同一本已经在库里。
  bool get alreadyInLibrary => importedCount == 0 && !deferred;
}

/// 任务生命周期状态。[waitingRetry] 不是终态也不占执行位（语义同 mokuro 队列）。
enum DiscoveryDownloadStatus {
  queued,
  running,
  waitingRetry,
  done,
  failed,
  cancelled,
}

/// [DiscoveryDownloadTask.forTesting] 造的任务登记在这里（不在任何队列里，但任务
/// 记录的 id 只能由登记表发）。
final ProcessLocalTable<DiscoveryDownloadTask> _detachedTasks =
    ProcessLocalTable<DiscoveryDownloadTask>('dl', capacity: 64);

/// 队列中的一个下载任务（可变快照；变更经队列 notifyListeners 广播）。
class DiscoveryDownloadTask {
  DiscoveryDownloadTask._({
    required this.taskId,
    required DiscoveryResourceItem item,
    required this.destinationDir,
    String? ownerWorkKey,
  }) : _item = item,
       _ownerWorkKey = ownerWorkKey,
       createdAt = DateTime.now().millisecondsSinceEpoch;

  /// Unique queue entry identity, including repeated downloads of one resource.
  /// 队列只活在进程内：id 由队列的登记表发（带进程纪元），重启后旧 id 查不到。
  final ProcessLocalId taskId;

  /// Initial enqueue time; retries keep the same task and timestamp.
  final int createdAt;

  /// BUG-1911：测试种子。队列的真实任务只能由 [DiscoveryDownloadQueue.enqueue] 造出来
  /// （它会立刻开始跑网络），而游戏库页的「下载中占位」只关心任务的**快照形状**
  /// （名称 / 封面 / 状态 / 进度）。给它一个显式的构造口，好过为了测一张卡去起真下载。
  @visibleForTesting
  factory DiscoveryDownloadTask.forTesting({
    required DiscoveryResourceItem item,
    String destinationDir = '',
    String? ownerWorkKey,
    DiscoveryDownloadStatus status = DiscoveryDownloadStatus.queued,
    int receivedBytes = 0,
    int? totalBytes,
    String? filePath,
    DiscoveryImportOutcome? importOutcome,
    DiscoveryImportBlocker? importBlocker,
  }) {
    return _detachedTasks.add(
        (ProcessLocalId id) => DiscoveryDownloadTask._(
          taskId: id,
          item: item,
          destinationDir: destinationDir,
          ownerWorkKey: ownerWorkKey,
        ),
      )
      ..status = status
      ..receivedBytes = receivedBytes
      ..totalBytes = totalBytes
      ..filePath = filePath
      ..importOutcome = importOutcome
      ..importBlocker = importBlocker
      .._importFailed = importBlocker != null;
  }

  /// 要下的资源，连同用户选的入库方式（[DiscoveryResourceItem.mangaOption]）：重试原样
  /// 保留，只有 [DiscoveryDownloadQueue.retryAsBook] 换掉它。
  DiscoveryResourceItem get item => _item;
  DiscoveryResourceItem _item;

  /// 任务入队时显式记录的作品归属键（#6293）；为空时回退读条目自带的归属键。
  String? get ownerWorkKey => _ownerWorkKey ?? _item.ownerWorkKey;
  final String? _ownerWorkKey;

  /// 落盘目录（按媒体域由组装点决定）。
  final String destinationDir;

  DiscoveryDownloadStatus status = DiscoveryDownloadStatus.queued;

  int receivedBytes = 0;
  int? totalBytes;

  /// 这一条由几个必需文件拼成：单个文件的总量不是整条的总量，不报百分比。
  bool _multiFile = false;

  /// 失败原因（status == failed / waitingRetry 时非空）。
  String? error;

  /// 自动入库被挡下的稳定原因码（UI 翻译）；null = 不是这类失败，只有 [error] 原文。
  DiscoveryImportBlocker? importBlocker;

  /// 文件已经下完，失败出在入库这一步。
  bool _importFailed = false;

  /// 选了「当漫画导入」却没导进去：原样重试还是同一个结果，可以改当书导入
  /// （[DiscoveryDownloadQueue.retryAsBook]）。
  bool get canRetryAsBook =>
      status == DiscoveryDownloadStatus.failed &&
      _importFailed &&
      item.mangaOption == DiscoveryMangaOption.chosen;

  /// 失败是因为下载网关要求人机验证且没能通过（BUG-4354）：回挑战的网关 URL。
  /// UI 据此显示「站点要求人机验证」并提供「在浏览器中打开」，而不是只报 403。
  Uri? challengeUrl;

  /// 已消耗的自动重试次数；手动 retry 归零。
  int autoRetries = 0;

  /// 下载完成后的落盘路径（done 时非空）。
  String? filePath;

  /// 自动入库结果（done 且导入过时非空）。
  DiscoveryImportOutcome? importOutcome;

  /// 目标文件已存在、跳过了下载（重试重导场景仍会走导入）。
  bool skippedDownload = false;

  /// 随附文件（字幕 / EPUB）中实际落盘成功的路径；入库时与主文件一并分类。
  List<String> companionPaths = const <String>[];

  /// 取消请求标记：running 中被 cancel 时置位，收尾按 cancelled 归类。
  bool _cancelRequested = false;

  /// 当前任务持有的网络连接（cancel 时强关以掐断响应流）。
  HttpClient? _client;

  bool get isFinished =>
      status == DiscoveryDownloadStatus.done ||
      status == DiscoveryDownloadStatus.failed ||
      status == DiscoveryDownloadStatus.cancelled;
}

/// 内部哨兵：把「用户取消」与真实错误在收尾处分开。
class _DiscoveryDownloadCancelled implements Exception {
  const _DiscoveryDownloadCancelled();
}

/// 顺序执行的发现页直链下载队列。
class DiscoveryDownloadQueue extends EngineChangeNotifier {
  DiscoveryDownloadQueue({
    required DiscoveryPayloadResolver resolvePayload,
    required DiscoveryDownloadImporter importer,
    DownloadGatewayChallengeSolver? challengeSolver,
    @visibleForTesting DiscoveryDownloadOpen? openOverride,
    @visibleForTesting List<Duration>? retryBackoffOverride,
  }) : _resolvePayload = resolvePayload,
       _importer = importer,
       _challengeSolver = challengeSolver,
       _openOverride = openOverride,
       _retryBackoff = retryBackoffOverride ?? kDiscoveryDownloadRetryBackoff;

  final DiscoveryPayloadResolver _resolvePayload;

  /// 下载网关回人机验证挑战时的解题器（app 层注入 WebView 解题页；null = 无从
  /// 解题，挑战直接按失败上浮）。见 `download_gateway_challenge.dart`。
  final DownloadGatewayChallengeSolver? _challengeSolver;
  final DiscoveryDownloadImporter _importer;
  final DiscoveryDownloadOpen? _openOverride;
  final List<Duration> _retryBackoff;

  /// 按入队顺序。终态行由用户清（「清除已完成」/「删除任务」），表不自动淘汰。
  final ProcessLocalTable<DiscoveryDownloadTask> _tasks =
      ProcessLocalTable<DiscoveryDownloadTask>('dl');

  /// 退避中的重试定时器（可并存多个：A 退避时队列继续跑 B）。
  final Map<DiscoveryDownloadTask, Timer> _retryTimers =
      <DiscoveryDownloadTask, Timer>{};

  DiscoveryDownloadTask? _running;
  bool _disposed = false;

  /// UI 进度节流：字节回调每 chunk 触发，逐次 notify 会刷爆监听方。
  static const Duration _progressNotifyInterval = Duration(milliseconds: 250);
  DateTime _lastProgressNotify = DateTime.fromMillisecondsSinceEpoch(0);

  int get maxAutoRetries => _retryBackoff.length;

  /// 累计成功新建库条目数（库页刷新信号：监听方比对增量后失效对应 provider）。
  int _importedCount = 0;
  int get importedCount => _importedCount;

  List<DiscoveryDownloadTask> get tasks =>
      List<DiscoveryDownloadTask>.unmodifiable(_tasks.values);

  /// 按进程外带回来的任务 id 取；没有这个任务（含重启前的旧 id）→ null。
  DiscoveryDownloadTask? taskById(String id) => _tasks[id];

  DiscoveryDownloadTask? get runningTask => _running;

  bool get hasUnfinished =>
      _tasks.values.any((DiscoveryDownloadTask t) => !t.isFinished);

  int get finishedCount =>
      _tasks.values.where((DiscoveryDownloadTask t) => t.isFinished).length;

  int get totalCount => _tasks.length;

  /// 该条目是否已排队/执行中（发现页据此禁用下载按钮，防重复入队）。
  bool isPending(DiscoveryResourceItem item) => pendingTask(item) != null;

  DiscoveryDownloadTask? pendingTask(DiscoveryResourceItem item) {
    for (final DiscoveryDownloadTask t in _tasks.values) {
      if (!t.isFinished &&
          t.item.sourceId == item.sourceId &&
          t.item.id == item.id) {
        return t;
      }
    }
    return null;
  }

  /// 入队一个条目；同源同 id 的未完成任务去重。返回是否真的新增。
  bool enqueue(
    DiscoveryResourceItem item, {
    required String destinationDir,
    String? ownerWorkKey,
  }) {
    assert(
      item.payloadKind == DiscoveryPayloadKind.httpFile,
      'torrent 条目走 torrent 后端，不进 HTTP 队列',
    );
    if (isPending(item)) return false;
    _tasks.add(
      (ProcessLocalId id) => DiscoveryDownloadTask._(
        taskId: id,
        item: item,
        destinationDir: destinationDir,
        ownerWorkKey: ownerWorkKey,
      ),
    );
    notifyListeners();
    _pump();
    return true;
  }

  /// 取消任务：排队/退避中→直接移除；执行中→强关连接中止（`.part` 保留，
  /// 下次同条目续传）。已结束 no-op。
  void cancel(DiscoveryDownloadTask task) {
    if (task.isFinished) return;
    _retryTimers.remove(task)?.cancel();
    if (identical(task, _running)) {
      task._cancelRequested = true;
      // 强关底层连接让响应流立刻报错；没有活动连接（还在 resolve 阶段）时
      // 由 _run 收尾处的 _cancelRequested 检查兜住。
      task._client?.close(force: true);
      return;
    }
    _tasks.remove(task.taskId);
    notifyListeners();
  }

  /// 从队列里彻底移除一条任务（下载页行内「删除任务」）。
  ///
  /// 与 [cancel] 的差别只在终态：cancel 是「中止这次下载」，对已结束任务 no-op
  /// （终态行留给「清除已完成」批量清）；remove 是「这行消失」，任何状态都受理。
  /// 执行中的任务先掐断连接再摘行，`.part` 与已落盘文件都不动（与 cancel 同口径
  /// ——重新入队即续传，已入库的文件更不该被一个列表操作删掉）；收尾 `_finish`
  /// 仍以 `_running` 身份认领这次执行并放行下一个任务。
  void remove(DiscoveryDownloadTask task) {
    _retryTimers.remove(task)?.cancel();
    if (identical(task, _running)) {
      task._cancelRequested = true;
      task._client?.close(force: true);
    }
    if (!_tasks.remove(task.taskId)) return;
    notifyListeners();
  }

  /// 手动重试失败/已取消任务：**就地**复活（不新建行），自动重试预算清零。
  void retry(DiscoveryDownloadTask task) {
    if (task.status != DiscoveryDownloadStatus.failed &&
        task.status != DiscoveryDownloadStatus.cancelled) {
      return;
    }
    _resetForRetry(task);
    notifyListeners();
    _pump();
  }

  /// 当漫画导入失败的任务改当书导入：就地复活同一任务，已下完的文件直接重导。
  void retryAsBook(DiscoveryDownloadTask task) {
    if (!task.canRetryAsBook) return;
    task._item = task.item.asBook();
    retry(task);
  }

  /// 批量复活一切失败/取消任务。返回真正复活的任务数。
  int retryAllFailed() {
    int revived = 0;
    for (final DiscoveryDownloadTask task in _tasks.values) {
      if (task.status != DiscoveryDownloadStatus.failed &&
          task.status != DiscoveryDownloadStatus.cancelled) {
        continue;
      }
      _resetForRetry(task);
      revived++;
    }
    if (revived > 0) {
      notifyListeners();
      _pump();
    }
    return revived;
  }

  void _resetForRetry(DiscoveryDownloadTask task) {
    task.status = DiscoveryDownloadStatus.queued;
    task.autoRetries = 0;
    task.error = null;
    task.importBlocker = null;
    task._importFailed = false;
    task.challengeUrl = null;
    task.receivedBytes = 0;
    task.totalBytes = null;
    task.importOutcome = null;
    task.skippedDownload = false;
    task.companionPaths = const <String>[];
    task._cancelRequested = false;
  }

  /// 清掉所有已结束任务（下载页「清除已完成」）。
  void clearFinished() {
    final int before = _tasks.length;
    _tasks.removeWhere((DiscoveryDownloadTask t) => t.isFinished);
    if (_tasks.length != before) notifyListeners();
  }

  void _pump() {
    if (_disposed || _running != null) return;
    DiscoveryDownloadTask? next;
    for (final DiscoveryDownloadTask t in _tasks.values) {
      if (t.status == DiscoveryDownloadStatus.queued) {
        next = t;
        break;
      }
    }
    if (next == null) return;
    final DiscoveryDownloadTask task = next;
    task.status = DiscoveryDownloadStatus.running;
    _running = task;
    notifyListeners();
    unawaited(_run(task));
  }

  Future<void> _run(DiscoveryDownloadTask task) async {
    Object? failure;
    bool failureRetryable = true;
    try {
      final DiscoveryPayload payload = await _resolvePayload(task.item);
      final DiscoveryHttpPayload http = switch (payload) {
        DiscoveryHttpPayload() => payload,
        DiscoveryTorrentPayload() => throw StateError(
          'source resolved a torrent payload for an httpFile item',
        ),
        DiscoveryBackendPayload() => throw StateError(
          'source resolved a backend-specific payload for an httpFile item',
        ),
      };
      if (task._cancelRequested) throw const _DiscoveryDownloadCancelled();
      task._multiFile = http.companions.any(
        (DiscoveryCompanionFile companion) => companion.required,
      );

      final String? subdirectory = http.subdirectory;
      final String directory = subdirectory == null
          ? task.destinationDir
          : '${task.destinationDir}${Platform.pathSeparator}'
                '${sanitizeDiscoveryFileName(subdirectory)}';
      final File destination = File(
        '$directory${Platform.pathSeparator}'
        '${_resolveFileName(task.item, http)}',
      );
      File file;
      if (await destination.exists()) {
        // 上一轮已下完但导入失败的重试路径：不重下，直接重导。
        task.skippedDownload = true;
        task.receivedBytes = await destination.length();
        task.totalBytes = task._multiFile ? null : task.receivedBytes;
        file = destination;
      } else {
        await Directory(directory).create(recursive: true);
        file = await _download(task, http, destination);
      }
      task.filePath = file.path;
      if (task._cancelRequested) throw const _DiscoveryDownloadCancelled();
      task.companionPaths = await _fetchCompanions(task, http, directory);
      if (task._cancelRequested) throw const _DiscoveryDownloadCancelled();

      try {
        final DiscoveryImportOutcome outcome = await _importer(task, file);
        task.importOutcome = outcome;
        _importedCount += outcome.importedCount;
      } catch (e) {
        // 导入失败不自动重试：同一份坏数据重跑不会变好。
        failureRetryable = false;
        task._importFailed = true;
        task.importBlocker = e is DiscoveryImportBlockedException
            ? e.blocker
            : null;
        rethrow;
      }
    } catch (e) {
      failure = e;
    }
    _finish(task, error: failure, retryable: failureRetryable);
  }

  /// 随附文件（字幕 / EPUB）：小文件，下不下来就跳过，不让它拖垮主文件。
  ///
  /// 必需的随附文件（[DiscoveryCompanionFile.required]，同一本书的其余音频）例外：它的
  /// 失败就是任务的失败，体积也计入进度（总量未知，UI 只显示已收字节）。
  Future<List<String>> _fetchCompanions(
    DiscoveryDownloadTask task,
    DiscoveryHttpPayload payload,
    String directory,
  ) async {
    final List<String> paths = <String>[];
    for (final DiscoveryCompanionFile companion in payload.companions) {
      final File destination = File(
        '$directory${Platform.pathSeparator}'
        '${sanitizeDiscoveryFileName(companion.fileName)}',
      );
      try {
        final String? text = companion.text;
        if (text != null) {
          await destination.writeAsString(text, flush: true);
        } else if (!await destination.exists()) {
          await _download(
            task,
            DiscoveryHttpPayload(
              url: companion.url,
              headers: companion.headers,
              fileName: companion.fileName,
            ),
            destination,
            trackProgress: companion.required,
            receivedBefore: task.receivedBytes,
          );
        } else if (companion.required) {
          task.receivedBytes += await destination.length();
        }
        paths.add(destination.path);
      } catch (_) {
        if (companion.required && !task._cancelRequested) rethrow;
        // 随附文件是锦上添花；用户取消由调用方在返回后检查。
      }
      if (task._cancelRequested) break;
    }
    return paths;
  }

  /// 下载一个 payload；网关回人机验证挑战时交给 [_challengeSolver] 解一次，
  /// 带着放行凭据重开同一资源（BUG-4354）。
  ///
  /// 只解**一次**：放行后仍被挡（凭据过期 / 出口 IP 与解题时不同 / 站点改了
  /// 协议）原样上浮挑战，由 UI 给出「在浏览器中打开」，不在这里循环弹页。
  Future<File> _download(
    DiscoveryDownloadTask task,
    DiscoveryHttpPayload payload,
    File destination, {
    bool trackProgress = true,
    int receivedBefore = 0,
  }) async {
    try {
      return await _downloadOnce(
        task,
        payload,
        destination,
        trackProgress: trackProgress,
        receivedBefore: receivedBefore,
      );
    } on DownloadGatewayChallengeRequired catch (challenge) {
      final DownloadGatewayChallengeSolver? solver = _challengeSolver;
      if (solver == null || task._cancelRequested) rethrow;
      final DownloadGatewayClearance? clearance = await solver(
        challenge.challengeUrl,
      );
      if (task._cancelRequested) throw const _DiscoveryDownloadCancelled();
      if (clearance == null) rethrow;
      // 原 payload 的凭据头属于原始 origin：按重定向同一套规则决定能否带去
      // 放行 URL（跨 origin 剥掉），再叠上解题拿到的放行头。
      final Map<String, String> headers = <String, String>{
        ...headersForRedirectHop(
          payload.headers,
          from: Uri.parse(payload.url),
          to: clearance.url,
        ),
        ...clearance.headers,
      };
      return _downloadOnce(
        task,
        DiscoveryHttpPayload(
          url: clearance.url.toString(),
          headers: headers,
          fileName: payload.fileName,
          sizeBytes: payload.sizeBytes,
        ),
        destination,
        trackProgress: trackProgress,
        receivedBefore: receivedBefore,
      );
    }
  }

  Future<File> _downloadOnce(
    DiscoveryDownloadTask task,
    DiscoveryHttpPayload payload,
    File destination, {
    required bool trackProgress,
    int receivedBefore = 0,
  }) async {
    final DiscoveryDownloadOpen open;
    HttpClient? client;
    final DiscoveryDownloadOpen? override = _openOverride;
    if (override != null) {
      // 测试桩没有重定向，请求的 URL 就是回响应的那一跳。
      open = (Uri uri, Map<String, String> headers) async =>
          guardDownloadGatewayChallenge(await override(uri, headers), uri);
    } else {
      client = createAppHttpClient();
      task._client = client;
      open = (Uri uri, Map<String, String> headers) =>
          _openViaHttpClient(client!, payload.headers, uri, headers);
    }
    try {
      final ResumableDownloader downloader = ResumableDownloader(
        url: payload.url,
        destination: destination,
        partFile: File('${destination.path}.part'),
        open: open,
        // 目录声称的体积只是提示（BUG-2649）：Calibre 下载时改写 EPUB 元数据，
        // 当严格判据会把完整文件判 size mismatch 删掉。截断由 HttpClient 按
        // Content-Length 兜住（连接提前断 → HttpException，走瞬时重试）。
        sizeHint: payload.sizeBytes,
        onProgress: (int received, int? total) {
          if (!trackProgress) return;
          task.receivedBytes = receivedBefore + received;
          task.totalBytes = task._multiFile ? null : total;
          _notifyProgress();
        },
      );
      return await downloader.download();
    } finally {
      task._client = null;
      client?.close(force: true);
    }
  }

  /// 发起下载请求；重定向**逐跳手动跟随**，每跳按 origin 重算凭据头。
  ///
  /// 曾经交给 `HttpClient.followRedirects` 自动跟随：它跨 origin 时会剥
  /// `Authorization` / `Cookie`，但只认 SDK 写死的那张清单——Komga 的
  /// `X-API-Key`（BUG-3521）不在其中，自动跟随会把它原样转发给 302 指向的
  /// 第三方对象存储 / CDN。所以改回手动跟随，凭据头的剥离规则统一由
  /// [headersForRedirectHop] 给出（[kOriginBoundHeaderNames]）：同 origin 保留
  /// （自建服务端常把 `/opds/download/1` 302 到同机真实文件路径，剥了就 401
  /// 下不动），跨 origin 剥掉；`Referer` 这类防盗链头与续传 `Range` 恒转发。
  ///
  /// 契约测试见 `test/media/discovery/discovery_download_redirect_credentials_test.dart`。
  static Future<ResumableDownloadResponse> _openViaHttpClient(
    HttpClient client,
    Map<String, String> payloadHeaders,
    Uri uri,
    Map<String, String> headers,
  ) async {
    Uri current = uri;
    Map<String, String> currentPayloadHeaders = payloadHeaders;
    for (int hop = 0; ; hop++) {
      final HttpClientRequest request = await client.getUrl(current);
      request.followRedirects = false;
      currentPayloadHeaders.forEach(request.headers.set);
      headers.forEach(request.headers.set);
      final HttpClientResponse response = await request.close();
      final String? location = response.headers.value(
        HttpHeaders.locationHeader,
      );
      if (isFollowableRedirectStatus(response.statusCode) &&
          location != null &&
          location.trim().isNotEmpty) {
        // 不读的重定向响应体会把连接一直挂着。
        await response.drain<void>();
        if (hop >= kMaxManualRedirects) {
          throw RedirectException('too many redirects', response.redirects);
        }
        final Uri next = current.resolve(location.trim());
        currentPayloadHeaders = headersForRedirectHop(
          currentPayloadHeaders,
          from: current,
          to: next,
        );
        current = next;
        continue;
      }
      final Map<String, String> responseHeaders = <String, String>{};
      response.headers.forEach(
        (String name, List<String> values) =>
            responseHeaders[name] = values.join(', '),
      );
      // 挑战由重定向终点那一跳回出来（AList raw_url → 网关），解题页要开的正是
      // [current]，不是最初的 raw_url。
      return guardDownloadGatewayChallenge(
        ResumableDownloadResponse(
          statusCode: response.statusCode,
          headers: responseHeaders,
          stream: response,
        ),
        current,
      );
    }
  }

  /// 从 payload / URL / 条目标题推导落盘文件名（按此优先级取第一个可用者）。
  static String _resolveFileName(
    DiscoveryResourceItem item,
    DiscoveryHttpPayload payload,
  ) {
    String? candidate = payload.fileName;
    if (candidate == null || candidate.trim().isEmpty) {
      final Uri? uri = Uri.tryParse(payload.url);
      if (uri != null) {
        for (final String segment in uri.pathSegments.reversed) {
          if (segment.trim().isNotEmpty) {
            candidate = Uri.decodeComponent(segment);
            break;
          }
        }
      }
    }
    if (candidate == null || candidate.trim().isEmpty) candidate = item.title;
    return sanitizeDiscoveryFileName(candidate);
  }

  void _notifyProgress() {
    if (_disposed) return;
    final DateTime now = DateTime.now();
    if (now.difference(_lastProgressNotify) < _progressNotifyInterval) return;
    _lastProgressNotify = now;
    notifyListeners();
  }

  /// 任务收尾（以 `_running` 身份判重，只收一次）。
  void _finish(
    DiscoveryDownloadTask task, {
    Object? error,
    bool retryable = true,
  }) {
    if (!identical(task, _running)) return;
    _running = null;
    if (task._cancelRequested || error is _DiscoveryDownloadCancelled) {
      // 强关连接会让错误以各种网络异常形态上浮；只要用户请求过取消，一律
      // 归类为 cancelled（`.part` 已保留，重试即续传）。
      task.status = DiscoveryDownloadStatus.cancelled;
    } else if (error != null) {
      task.error = '$error';
      task.challengeUrl = error is DownloadGatewayChallengeRequired
          ? error.challengeUrl
          : null;
      task.status = retryable && _scheduleAutoRetry(task, error)
          ? DiscoveryDownloadStatus.waitingRetry
          : DiscoveryDownloadStatus.failed;
    } else {
      task.status = DiscoveryDownloadStatus.done;
    }
    if (_disposed) return;
    notifyListeners();
    _pump();
  }

  /// 安排一次自动重试；false = 这个错误/这个任务不该再自动重试。
  bool _scheduleAutoRetry(DiscoveryDownloadTask task, Object error) {
    if (_disposed) return false;
    if (task.autoRetries >= _retryBackoff.length) return false;
    if (!_isTransientError(error)) return false;

    final Duration delay = _retryBackoff[task.autoRetries];
    task.autoRetries++;
    // 进度归零：重跑从 `.part` 续传点重新报字节。
    task.receivedBytes = 0;
    task.totalBytes = null;
    _retryTimers[task] = Timer(delay, () {
      _retryTimers.remove(task);
      if (_disposed || task.status != DiscoveryDownloadStatus.waitingRetry) {
        return;
      }
      task.status = DiscoveryDownloadStatus.queued;
      notifyListeners();
      _pump();
    });
    return true;
  }

  /// 值得自动重试的错误 = 瞬时网络/传输故障。HTTP 状态码只认 5xx/408/429
  /// （从 `ResumableDownloader` 的 HttpException 文案里提取）；404/403 这类
  /// 稳定结论、以及体积/哈希校验失败（数据错误）重试纯属白等。
  static bool _isTransientError(Object error) {
    if (error is ResumableDownloadIntegrityException) return false;
    if (error is HttpException) {
      final RegExpMatch? match = RegExp(
        r'download failed \((\d{3})\)',
      ).firstMatch(error.message);
      if (match != null) {
        final int code = int.parse(match.group(1)!);
        return code >= 500 || code == 408 || code == 429;
      }
      return true;
    }
    return error is SocketException ||
        error is TimeoutException ||
        error is TlsException;
  }

  @override
  void dispose() {
    _disposed = true;
    for (final Timer timer in _retryTimers.values) {
      timer.cancel();
    }
    _retryTimers.clear();
    final DiscoveryDownloadTask? running = _running;
    if (running != null) {
      running._cancelRequested = true;
      running._client?.close(force: true);
    }
    super.dispose();
  }
}

/// 净化落盘文件名：去路径分隔与 Windows 非法字符、控制字符，压缩空白；
/// 空结果回退 'download'。顶层函数以便导入分派侧复用同一净化规则。
String sanitizeDiscoveryFileName(String name) {
  final String cleaned = name
      // 黑名单字符集用全仓唯一真相源（BUG-1125：禁止复制字符集）。
      .replaceAll(windowsUnsafeFileNameChars, ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim()
      // Windows 文件名不能以点/空格结尾；顺带把 '.'/'..' 这类纯点名归零。
      .replaceAll(RegExp(r'[. ]+$'), '');
  return cleaned.isEmpty ? 'download' : cleaned;
}
