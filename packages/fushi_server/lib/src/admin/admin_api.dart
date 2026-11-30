/// `/api/admin/*`：WebUI 的 JSON 面。鉴权在 [AdminServer] 的 middleware。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi_asr_core/asr_core.dart' as asr;
import 'package:fushi_anki/fushi_anki_core.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/anki_sync/anki_box_landing.dart';
import 'package:fushi_engine/anki_sync/anki_sync_session.dart';
import 'package:fushi_engine/asr/asr_host_job_runner.dart'
    show parseAsrAudioProfile;
import 'package:fushi_engine/ocr/manga_ocr_service.dart';
import 'package:fushi_engine/media/torrent/bt_site_config.dart';
import 'package:fushi_engine/media/torrent/bt_site_parser_rule.dart';
import 'package:fushi_engine/media/torrent/bt_site_probe.dart';
import 'package:fushi_engine/media/torrent/torznab_client.dart'
    show TorznabIndexerConfig;
import 'package:fushi_engine/media/video/download/video_resource_prefs.dart'
    show readTorznabIndexerConfigs;
import 'package:fushi_engine/media/video/download/video_resource_registry.dart';
import 'package:fushi_engine/media/video/acquisition/video_acquisition_models.dart'
    show kVideoAcquisitionSubtitleLanguageCodes;
import 'package:fushi_engine/media/video/subtitle/subtitle_language_preference.dart'
    show subtitleLanguageNativeName;
import 'package:fushi_engine/utils/net/app_http.dart'
    show createAppHttpIoClient;
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart'
    show VideoDownloadPipelineActionRequired;
import 'package:fushi_engine/media/source_library/book_library_prune.dart';
import 'package:fushi_engine/media/source_library/library_prune_guard.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:fushi_engine/media/video/metadata/video_library_scrape_sweep.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_task.dart'
    show SourceScrapeReport;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_library_prune.dart';
import 'package:fushi_engine/sync/downloads/host_download_host.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/host_jobs/host_job.dart';
import 'package:fushi_engine/sync/interconnect_owner_devices.dart';
import 'package:fushi_engine/sync/pairing/fushi_pairing_protocol.dart';
import 'package:fushi_engine/sync/subscriptions/host_subscription_host.dart';
import 'package:fushi_engine/sync/subscriptions/host_subscription_routes.dart'
    show HostSubscriptionRejected;
import 'package:fushi_server/src/admin/admin_backups.dart';
import 'package:fushi_server/src/admin/pair_link_qr.dart';
import 'package:fushi_server/src/self_update/server_release.dart';
import 'package:fushi_server/src/admin/admin_srs.dart';
import 'package:fushi_server/src/admin/admin_srs_ctl.dart';
import 'package:fushi_server/src/admin/admin_task_outcomes.dart';
import 'package:fushi_server/src/admin/admin_tasks.dart';
import 'package:fushi_server/src/admin/admin_context.dart';
import 'package:fushi_server/src/admin/admin_dictionaries.dart';
import 'package:fushi_server/src/admin/admin_progress_only.dart';
import 'package:fushi_server/src/admin/resource_indexer_settings.dart';
import 'package:fushi_server/src/admin/subtitle_provider_settings.dart';
import 'package:fushi_server/src/anki_landing.dart';
import 'package:fushi_server/src/admin/fs_browse.dart';
import 'package:fushi_server/src/admin/upload_store.dart';
import 'package:fushi_server/src/config/server_ai_config.dart';
import 'package:fushi_server/src/commands/dict_commands.dart'
    show DictArchiveImporter;
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/download_host.dart';
import 'package:fushi_server/src/headless_host.dart';
import 'package:fushi_server/src/host_bindings.dart';
import 'package:fushi_server/src/library_scanner.dart';
import 'package:fushi_server/src/native_libs.dart';
import 'package:fushi_server/src/profile_hub.dart';
import 'package:fushi_server/src/video_scrape_host.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart' as shelf;
import 'package:fushi_server/src/server_language.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_server/src/server_storage_usage.dart';
import 'package:fushi_engine/storage/storage_usage_snapshot_service.dart';

shelf.Response _json(Object body, {int status = 200}) => shelf.Response(
  status,
  body: jsonEncode(body),
  headers: const <String, String>{
    'Content-Type': 'application/json; charset=utf-8',
  },
);

shelf.Response _err(int status, String message) =>
    _json(<String, Object?>{'error': message}, status: status);

Future<Map<String, dynamic>> _body(shelf.Request request) async {
  final String text = await request.readAsString();
  if (text.isEmpty) return <String, dynamic>{};
  final Object? decoded = jsonDecode(text);
  if (decoded is! Map) throw const FormatException('JSON object body required');
  return Map<String, dynamic>.from(decoded);
}

class AdminApi {
  AdminApi(
    this.ctx, {
    http.Client Function()? btSiteProbeClient,
    DictArchiveImporter? dictionaryImporter,
  }) : uploads = UploadStore(
         ledgerFile: File(ctx.paths.area(ServerStorageArea.uploadLedger).path),
         quotaBytes: ctx.config.uploadQuotaBytes,
       ),
       _btSiteProbeClient = btSiteProbeClient ?? createAppHttpIoClient,
       _dictionaryImporter = dictionaryImporter;

  final AdminContext ctx;
  final UploadStore uploads;

  /// 后台动作（扫描 / 补刮 / AI 识别 / 拉模型）的任务表：启动回包带 `taskId`，
  /// `GET /api/admin/tasks/<id>` 读状态。进程内，重启即空。
  final AdminTasks tasks = AdminTasks();

  /// 添加 / 重新检测 BT 站时探测用的 HTTP client 工厂（每次探测建一个、用完关）。
  /// 生产走全应用代理装配；测试注入假站点。
  final http.Client Function() _btSiteProbeClient;

  /// 词典导入的原生导入器（null = 真原生库）；测试注入假的。
  final DictArchiveImporter? _dictionaryImporter;

  Future<shelf.Response> handle(shelf.Request request) async {
    final String method = request.method.toUpperCase();
    final String path = '/${request.url.path}';
    try {
      // `return await`：async 函数里 `return future` 的错误不归外层 try 管。
      return await _route(method, path, request);
    } on FormatException catch (e) {
      return _err(400, e.message);
    } on ArgumentError catch (e) {
      return _err(400, '${e.message}');
    } on UploadRejected catch (e) {
      return _err(e.status, e.message);
    } on VideoDownloadPipelineActionRequired catch (e) {
      return _err(409, e.message);
    } on HostSubscriptionRejected catch (e) {
      return _json(<String, Object?>{
        'error': e.message,
        'reason': e.reason,
      }, status: e.status);
    } catch (e, stack) {
      ctx.log.log('AdminApi $method $path', e, stack);
      return _err(500, '$e');
    }
  }

  /// 存储占用（`GET /api/admin/storage/usage`）：与 app 同一个扫描器、同一种占用快照，
  /// 一个进程一份（见 server_storage_usage.dart）。
  late final StorageUsageSnapshotService storageUsage =
      serverStorageUsageService(ctx.paths);

  /// 整机备份端点（`/api/admin/backups*`，见 admin_backups.dart）。
  late final AdminBackups backups = AdminBackups(ctx);

  /// 复习（SRS）端点（`/api/admin/srs*`，见 admin_srs.dart）。
  late final AdminSrs srs = AdminSrs(ctx);

  /// 复习库内容端点（`/api/admin/srs/{decks,notes,stats,conflicts,duplicates}*`，见
  /// admin_srs_ctl.dart）：与 app 同一份 engine 路由，按 `profile` 点名哪一份库。
  late final AdminSrsCtl srsCtl = AdminSrsCtl(() => ctx.host.srs);

  /// 词典端点（`/api/admin/dictionaries*`，见 admin_dictionaries.dart）。
  late final AdminDictionaries dictionaries = AdminDictionaries(
    ctx,
    importer: _dictionaryImporter,
    uploads: uploads,
  );

  /// progress-only 记录端点（`/api/admin/progress-only*`，见 admin_progress_only.dart）：
  /// 与互联推送同一个库服务实例的同一个模块槽位。
  late final AdminProgressOnly progressOnly = AdminProgressOnly(
    () => ctx.host.libraryService.modules.progressOnly,
  );

  Future<shelf.Response> _route(
    String method,
    String path,
    shelf.Request request,
  ) async {
    if (path.startsWith(kAdminBackupsPath)) {
      final shelf.Response? r = await backups.route(method, path, request);
      if (r != null) return r;
    }
    if (path == kAdminSrsPath || path.startsWith('$kAdminSrsPath/')) {
      final shelf.Response? r = await srs.route(method, path, request);
      if (r != null) return r;
    }
    if (path.startsWith('$kAdminSrsPath/')) {
      final shelf.Response? r = await srsCtl.route(method, path, request);
      if (r != null) return r;
    }
    if (path == kAdminDictionariesPath ||
        path.startsWith('$kAdminDictionariesPath/')) {
      final shelf.Response? r = await dictionaries.route(method, path, request);
      if (r != null) return r;
    }
    if (path == kAdminProgressOnlyPath ||
        path.startsWith('$kAdminProgressOnlyPath/')) {
      final shelf.Response? r = await progressOnly.route(method, path, request);
      if (r != null) return r;
    }
    switch ((method, path)) {
      case ('GET', '/api/admin/status'):
        return _status();
      case ('GET', '/api/admin/storage/usage'):
        return _json(
          (await storageUsage.report(owners: kServerStorageOwners)).toWire(),
        );
      case ('GET', '/api/admin/logs'):
        return _json(<String, Object?>{'lines': ctx.log.recent});
      case ('GET', '/api/admin/ai/sessions'):
        return _aiSessions();
      case ('GET', _) when path.startsWith('/api/admin/ai/sessions/'):
        return _aiSession(
          Uri.decodeComponent(path.substring('/api/admin/ai/sessions/'.length)),
        );
      case ('GET', '/api/admin/pairing'):
        return _pairing();
      case ('POST', '/api/admin/pairing/unlock'):
        // BUG-4391：解除因 PIN 失败过多的配对暂停（全部来源类别）。
        ctx.host.resetPairingLockout();
        return shelf.Response(204);
      case ('POST', '/api/admin/pairing/link'):
        return _createPairLink();
      case ('PUT', _)
          when path.startsWith('/api/admin/pairing/peers/') &&
              path.endsWith('/owner'):
        return _setOwnerDevice(
          Uri.decodeComponent(
            path.substring(
              '/api/admin/pairing/peers/'.length,
              path.length - '/owner'.length,
            ),
          ),
          await _body(request),
        );
      case ('DELETE', _) when path.startsWith('/api/admin/pairing/peers/'):
        return _revokePeer(
          Uri.decodeComponent(
            path.substring('/api/admin/pairing/peers/'.length),
          ),
        );
      case ('GET', '/api/admin/libraries'):
        return _libraries();
      case ('POST', '/api/admin/libraries'):
        return _addLibrary(await _body(request));
      case ('DELETE', _) when path.startsWith('/api/admin/libraries/'):
        return _removeLibrary(
          Uri.decodeComponent(path.substring('/api/admin/libraries/'.length)),
          purge: request.url.queryParameters['purge'] == 'true',
        );
      case ('POST', '/api/admin/scan'):
        return _scan(await _body(request));
      case ('GET', '/api/admin/tasks'):
        return _json(<String, Object?>{
          'tasks': <Object?>[
            for (final AdminTask task in tasks.list()) task.toJson(),
          ],
        });
      case ('GET', _) when path.startsWith(_tasksPrefix):
        final String id = Uri.decodeComponent(
          path.substring(_tasksPrefix.length),
        );
        final AdminTask? task = tasks[id];
        if (task == null) {
          return _err(
            404,
            'task "$id" not found (the server restarted since it was '
            'started, or it finished long ago)',
          );
        }
        return _json(task.toJson());
      case ('GET', '/api/admin/jobs'):
        return _jobs();
      case ('DELETE', _) when path.startsWith('/api/admin/jobs/'):
        await ctx.host.jobs?.delete(path.substring('/api/admin/jobs/'.length));
        return _json(const <String, Object?>{'ok': true});
      case ('GET', '/api/admin/downloads'):
        return _downloads();
      case ('POST', '/api/admin/downloads'):
        return _addDownload(await _body(request));
      case ('POST', _)
          when path.startsWith('/api/admin/downloads/') &&
              path.endsWith('/cancel'):
        await _downloadsHost().cancelJob(
          _segment(path, '/api/admin/downloads/', '/cancel'),
        );
        return _json(const <String, Object?>{'ok': true});
      case ('POST', _)
          when path.startsWith('/api/admin/downloads/') &&
              path.endsWith('/retry'):
        await _downloadsHost().retryJob(
          _segment(path, '/api/admin/downloads/', '/retry'),
        );
        return _json(const <String, Object?>{'ok': true});
      case ('GET', _)
          when path.startsWith('/api/admin/downloads/') &&
              path.endsWith('/subtitles'):
        final List<VideoDownloadJobSubtitleRow>? subtitles =
            await _downloadsHost().listJobSubtitles(
              _segment(path, '/api/admin/downloads/', '/subtitles'),
            );
        if (subtitles == null) return _err(404, 'unknown download job');
        return _json(<String, Object?>{
          'subtitles': subtitles.map(videoDownloadJobSubtitleToWire).toList(),
        });
      case ('DELETE', _) when path.startsWith('/api/admin/downloads/'):
        await _downloadsHost().deleteJob(
          path.substring('/api/admin/downloads/'.length),
        );
        return _json(const <String, Object?>{'ok': true});
      case ('GET', '/api/admin/subscriptions'):
        return _subscriptions();
      case ('POST', '/api/admin/subscriptions'):
        return _createSubscription(await _body(request));
      case ('POST', '/api/admin/subscriptions/check'):
        await _subscriptionsHost().checkNow(null);
        return _json(const <String, Object?>{'ok': true});
      case ('POST', _)
          when path.startsWith('/api/admin/subscriptions/') &&
              path.endsWith('/enable'):
        final Map<String, dynamic> body = await _body(request);
        await _subscriptionsHost().setEnabled(
          _segment(path, '/api/admin/subscriptions/', '/enable'),
          body['enabled'] == true,
        );
        return _json(const <String, Object?>{'ok': true});
      case ('POST', _)
          when path.startsWith('/api/admin/subscriptions/') &&
              path.endsWith('/check'):
        await _subscriptionsHost().checkNow(
          _segment(path, '/api/admin/subscriptions/', '/check'),
        );
        return _json(const <String, Object?>{'ok': true});
      case ('DELETE', _) when path.startsWith('/api/admin/subscriptions/'):
        await _subscriptionsHost().delete(
          Uri.decodeComponent(
            path.substring('/api/admin/subscriptions/'.length),
          ),
        );
        return _json(const <String, Object?>{'ok': true});
      case ('GET', '/api/admin/resource-indexers'):
        return _resourceIndexers();
      case ('PUT', '/api/admin/resource-indexers'):
        return _putResourceIndexers(await _body(request));
      case ('POST', '/api/admin/resource-indexers/bt-sites'):
        return _addBtSite(await _body(request));
      case ('POST', _)
          when path.startsWith(_btSitesPrefix) && path.endsWith('/reprobe'):
        return _reprobeBtSite(_segment(path, _btSitesPrefix, '/reprobe'));
      case ('PUT', _) when path.startsWith(_btSitesPrefix):
        return _updateBtSite(
          Uri.decodeComponent(path.substring(_btSitesPrefix.length)),
          await _body(request),
        );
      case ('DELETE', _) when path.startsWith(_btSitesPrefix):
        return _removeBtSite(
          Uri.decodeComponent(path.substring(_btSitesPrefix.length)),
        );
      case ('GET', '/api/admin/models'):
        return _models();
      case ('POST', '/api/admin/models/pull'):
        return _pullModel(await _body(request));
      case ('GET', '/api/admin/settings'):
        return _settings();
      case ('PUT', '/api/admin/settings'):
        return _putSettings(await _body(request));
      case ('GET', '/api/admin/anki'):
        return _anki();
      case ('POST', '/api/admin/anki/login'):
        return _ankiLogin(await _body(request));
      case ('POST', '/api/admin/anki/logout'):
        final Map<String, dynamic> body = await _body(request);
        try {
          await _ankiSession().signOut(
            discardUnsynced: body['discardUnsynced'] == true,
          );
        } on AnkiSyncHasUnsyncedNotes catch (e) {
          return _err(409, 'unsynced:${e.count}');
        }
        return _json(const <String, Object?>{'ok': true});
      case ('POST', '/api/admin/anki/sync'):
        final AnkiSyncState synced = await _ankiSession().syncNow();
        return _json(<String, Object?>{'phase': synced.phase.name});
      case ('POST', '/api/admin/anki/refresh'):
        return _json(<String, Object?>{
          'ok': await _ankiLanding().refreshMeta(),
        });
      case ('PUT', '/api/admin/anki/settings'):
        return _putAnkiSettings(await _body(request));
      case ('POST', '/api/admin/anki/landing'):
        final Map<String, dynamic> body = await _body(request);
        await _ankiLanding().setLandingEnabled(body['enabled'] == true);
        return _json(const <String, Object?>{'ok': true});
      case ('POST', '/api/admin/anki/run'):
        await _ankiLanding().runNow();
        return _json(const <String, Object?>{'ok': true});
      case ('POST', '/api/admin/anki/retry'):
        return _json(<String, Object?>{
          'retried': await _ankiLanding().retryFailed(),
        });
      case ('GET', '/api/admin/profiles'):
        return _profiles();
      case ('POST', _)
          when path.startsWith('/api/admin/profiles/') &&
              path.endsWith('/share'):
        return _profileAction(
          _segment(path, '/api/admin/profiles/', '/share'),
          ctx.host.profiles.pin,
        );
      case ('DELETE', _) when path.startsWith('/api/admin/profiles/'):
        return _profileAction(
          Uri.decodeComponent(path.substring('/api/admin/profiles/'.length)),
          ctx.host.profiles.delete,
        );
      case ('GET', '/api/admin/p2p'):
        return _json(ctx.host.p2pStatus());
      case ('GET', '/api/admin/fs/browse'):
        return _fsBrowse(request);
      case ('GET', '/api/admin/upload/folders'):
        return _json(<String, Object?>{
          'folders': await UploadStore.subfolders(_libraryFor(request)),
        });
      case ('GET', '/api/admin/upload'):
        return _uploadStatus(request);
      case ('PUT', '/api/admin/upload'):
        return _upload(request);
      case ('GET', '/api/admin/scrape/pending'):
        final ServerVideoScrape? scrape = ctx.host.videoScrape;
        if (scrape == null) return _err(503, 'video scrape is not running');
        return _json(<String, Object?>{'works': await scrape.pendingWorks()});
      case ('POST', '/api/admin/scrape/sweep'):
        final ServerVideoScrape? scrape = ctx.host.videoScrape;
        if (scrape == null) return _err(503, 'video scrape is not running');
        // 不等它跑完：一轮补刮可能很久。进度看 status.scrape / scrape/pending，
        // 终态按回包里的 taskId 读 tasks/<id>。任务跟着这次请求对应的那一轮补刮
        // 走：已有批次在跑时任务一直是 running，等兑现的那一轮收场才进终态。
        final ({AdminTask task, bool started}) sweep = tasks.start(
          AdminTaskKind.scrapeSweep,
          run: () async {
            final VideoScrapeSweepRound round = await scrape.sweep();
            return scrapeSweepTaskOutcome(
              round,
              result: await scrape.sweepRoundJson(round),
            );
          },
          onError: (Object e, StackTrace st) =>
              ctx.log.log('AdminApi.scrape.sweep', e, st),
        );
        return _json(<String, Object?>{
          'started': sweep.started,
          'taskId': sweep.task.id.value,
        });
      case ('POST', '/api/admin/scrape/ai-identify'):
        final ServerVideoScrape? scrape = ctx.host.videoScrape;
        if (scrape == null) return _err(503, 'video scrape is not running');
        final String id = ((await _body(request))['id'] ?? '').toString();
        if (id.isEmpty) {
          throw const FormatException('id required (a pending work id)');
        }
        // 先同步校验，免得「已开始」之后才在日志里报找不到。
        if (!(await scrape.pendingWorks()).any(
          (Map<String, Object?> w) => w['id'] == id,
        )) {
          return _err(404, 'work "$id" is not in the pending list');
        }
        // AI 识别要多轮请求，同样不阻塞；结果落库后 pending 清单会少一条，终态按
        // 回包里的 taskId 读 tasks/<id>，口径见 [scrapeAiIdentifyTaskOutcome]：
        // 协调器不把单部作品的错抛出来，要把报告读完才知道是认出来了、干净地没认
        // 出来，还是出了错 / 根本没真正跑。
        final ({AdminTask task, bool started}) identify = tasks.start(
          AdminTaskKind.scrapeAiIdentify,
          subject: id,
          run: () async {
            final SourceScrapeReport report = await scrape
                .identifyPendingWithAi(id);
            ctx.log.info('scrape ai-identify $id: ${scrapeReportJson(report)}');
            return scrapeAiIdentifyTaskOutcome(
              report,
              aiAvailable: scrape.aiIdentityAvailable,
            );
          },
          onError: (Object e, StackTrace st) =>
              ctx.log.log('AdminApi.scrape.aiIdentify', e, st),
        );
        return _json(<String, Object?>{
          'started': identify.started,
          'id': id,
          'taskId': identify.task.id.value,
        });
      case (_, _) when path.startsWith(_hostProxyPrefix):
        return _hostProxy(request, path.substring(_hostProxyPrefix.length));
    }
    return _err(404, 'unknown admin route $method $path');
  }

  static const String _tasksPrefix = '/api/admin/tasks/';
  static const String _hostProxyPrefix = '/api/admin/host/';
  static const String _btSitesPrefix = '/api/admin/resource-indexers/bt-sites/';

  /// `/api/admin/host/<rest>` → 互联的 `/api/<rest>`，以 host 身份进程内调用。
  ///
  /// 互联的库 / 刮削 / 进度 / 任务等接口只对已配对 peer 开放，管理员自己反而没有
  /// 入口；这里让 `fushi_server ctl` 与 WebUI 直接复用那一套，而不是在 admin 面
  /// 另写同功能路由（两份实现必然漂移）。管理员凭据已由 [AdminServer] 验过。
  ///
  /// 配对路由依赖对端地址与人工确认，代调没有意义也不安全，一律拒绝。
  Future<shelf.Response> _hostProxy(shelf.Request request, String rest) async {
    if (rest == 'pair' || rest.startsWith('pair/')) {
      return _err(
        403,
        'pairing routes are not available through the admin proxy',
      );
    }
    final FushiSyncServer? server = ctx.host.syncServer;
    if (server == null) {
      return _err(503, 'the interconnect host is not running');
    }
    final Uri target = Uri(
      scheme: 'http',
      host: 'localhost',
      path: '/api/$rest',
      query: request.requestedUri.hasQuery ? request.requestedUri.query : null,
    );
    final Map<String, String> headers = <String, String>{
      for (final MapEntry<String, String> e in request.headers.entries)
        if (e.key.toLowerCase() != 'authorization' &&
            e.key.toLowerCase() != 'cookie')
          e.key: e.value,
    };
    return server.handleInProcess(
      shelf.Request(
        request.method,
        target,
        headers: headers,
        body: request.read(),
      ),
    );
  }

  String _segment(String path, String prefix, String suffix) =>
      Uri.decodeComponent(
        path.substring(prefix.length, path.length - suffix.length),
      );

  HostDownloadHost _downloadsHost() {
    final HostDownloadHost? d = ctx.host.downloads;
    if (d == null) throw const FormatException('downloads not available');
    return d;
  }

  // ── 状态 ─────────────────────────────────────────────────────────────

  Future<shelf.Response> _status() async {
    final List<FushiPairedPeerRow> peers = await ctx.db.getPairedPeers();
    final int videos = (await ctx.db.allVideoBooks()).length;
    final int books = (await ctx.db.getAllEpubBooks()).length;
    final MangaOcrModelStatus? ocr = await ctx.host.ocrService?.modelStatus();
    return _json(<String, Object?>{
      'deviceName': ctx.config.deviceName,
      'deviceId': ctx.identity.deviceId,
      'listen': '${ctx.config.bind}:${ctx.host.port}',
      'tls': ctx.config.tls,
      'fingerprint': ctx.host.hostFingerprint,
      'startedAt': ctx.startedAt.toIso8601String(),
      'uptimeSeconds': DateTime.now().difference(ctx.startedAt).inSeconds,
      'dataDir': ctx.config.dataDir,
      'videos': videos,
      'books': books,
      'peers': peers.length,
      'libraries': ctx.config.libraries.length,
      'scanning': ctx.scanning,
      'lastScan': ctx.lastScan?.toString(),
      'lastScanNotes': ctx.lastScan?.pruneNotes ?? const <String>[],
      'lastScanAt': ctx.lastScanAt?.toIso8601String(),
      'scrape': ctx.host.videoScrape?.status(),
      'downloads': await ctx.host.downloads?.capability(),
      'subscriptions': await ctx.host.subscriptions?.capability(),
      'subscriptionCount': (await ctx.host.subscriptions?.list())?.length,
      'ocr': ocr == null
          ? null
          : <String, Object?>{
              'ready': ocr.allReady,
              'diskBytes': ocr.diskBytes,
              'totalBytes': ocr.totalBytes,
            },
      'uploadUsedBytes': await uploads.used(),
      'uploadQuotaBytes': ctx.config.uploadQuotaBytes,
      'p2p': ctx.host.p2pStatus(),
    });
  }

  // ── AI 助手会话（BUG-4067）────────────────────────────────────────────
  //
  // 已配对设备经互联让服务端跑的 AI 助手会话（按发起设备存档）。管理页只读：看
  // 谁在什么时候让 AI 做了什么；撤销 / 续接在发起的那台设备上做。

  Future<Map<String, String>> _peerNames() async => <String, String>{
    for (final FushiPairedPeerRow peer in await ctx.db.getPairedPeers())
      peer.peerId: peer.deviceName ?? '',
  };

  Map<String, Object?> _aiSessionJson(
    AiAgentSessionSummary s,
    Map<String, String> names,
  ) => <String, Object?>{
    'id': s.id,
    'title': s.title,
    'scene': s.scene,
    'originPeerId': s.originPeerId,
    'originDeviceName': s.originPeerId.isEmpty ? null : names[s.originPeerId],
    'createdAt': s.createdAt,
    'updatedAt': s.updatedAt,
    'tokens': s.totalTokens,
  };

  Future<shelf.Response> _aiSessions() async {
    final Map<String, String> names = await _peerNames();
    return _json(<String, Object?>{
      'sessions': <Object?>[
        for (final AiAgentSessionSummary s
            in await ctx.db.listAiAgentSessionSummaries())
          _aiSessionJson(s, names),
      ],
    });
  }

  /// 一场会话的条目（只给展示要的字段，不回模型历史 / 工具参数原文）。
  Future<shelf.Response> _aiSession(String id) async {
    final AiAgentSessionRow? row = await ctx.db.getAiAgentSession(id);
    if (row == null) return _err(404, 'no such session');
    final Object? payload = jsonDecode(row.payloadJson);
    final Object? entries = payload is Map ? payload['entries'] : null;
    final Map<String, String> names = await _peerNames();
    return _json(<String, Object?>{
      ..._aiSessionJson(
        AiAgentSessionSummary(
          id: row.id,
          title: row.title,
          scene: row.scene,
          profileUid: row.profileUid,
          totalTokens: row.totalTokens,
          createdAt: row.createdAt,
          updatedAt: row.updatedAt,
          originPeerId: row.originPeerId,
        ),
        names,
      ),
      'entries': <Object?>[
        if (entries is List)
          for (final Object? e in entries)
            if (e is Map)
              <String, Object?>{
                'kind': e['kind'],
                'text': e['text'],
                'toolName': e['toolName'],
                'status': e['status'],
                'errorCode': e['errorCode'],
                'createdAt': e['createdAt'],
              },
      ],
    });
  }

  // ── 配对 ─────────────────────────────────────────────────────────────

  InterconnectOwnerDeviceStore get _ownerDevices =>
      InterconnectOwnerDeviceStore(ctx.db);

  /// BUG-4391：签发一次性配对链接（票据配对不走 PIN 预算）。签不出时 409 + reason。
  /// 运行在 Fushi 容器镜像里（与自更新的平台门同一个判据）。
  bool get _inContainer =>
      serverRunsInContainerImage(environment: ctx.environment);

  Future<shelf.Response> _createPairLink() async {
    final PairLinkOutcome outcome = await ctx.host.createPairLink();
    return switch (outcome) {
      PairLinkIssued(
        :final String uri,
        :final DateTime expiresAt,
        :final List<String> addressUrls,
      ) =>
        _json(<String, Object?>{
          'uri': uri,
          // 与链接同一次签发出的二维码（内联 SVG，白底深色，不随页面主题）。
          'qrSvg': pairLinkQrSvg(uri),
          // 没配公网地址且链接里全是回环 / Docker 桥接 / 链路本地地址：手机连不上。
          'needsPublicAddress': pairLinkNeedsPublicAddress(
            publicUrls: ctx.config.publicUrls,
            addressUrls: addressUrls,
          ),
          'expiresInSeconds': expiresAt
              .difference(DateTime.now())
              .inSeconds
              .clamp(0, 1 << 31),
        }),
      PairLinkUnavailable(:final String reason) => _json(<String, Object?>{
        'reason': reason,
      }, status: 409),
    };
  }

  Future<shelf.Response> _pairing() async {
    // 待输入 PIN 按会话各一条（并发配对互不覆盖）；`pending` 保留最新一条兼容旧前端。
    final List<PendingPairing> pendingList = ctx.host.pendingPairings;
    final PendingPairing? pending = pendingList.isEmpty
        ? null
        : pendingList.last;
    final Map<FushiPairOriginClass, DateTime> lockouts =
        ctx.host.pairingLockouts;
    final List<FushiPairedPeerRow> peers = await ctx.db.getPairedPeers();
    final Set<String> owners = await _ownerDevices.ownerDevicePeerIds();
    final Map<String, String> deviceKeys = await _ownerDevices
        .deviceKeyFingerprints();
    return _json(<String, Object?>{
      // 「我的设备」跟随本机 Fushi 账户自动登录：`reachable` = 对端此刻能不能用这条端点
      // （总闸开着且 host 跑在 TLS 上；端点在明文下一律 403）。
      'leaderboardLink': <String, Object?>{
        'enabled': ctx.config.leaderboardLink,
        'tls': ctx.config.tls,
        'reachable': ctx.config.leaderboardLink && ctx.config.tls,
      },
      // BUG-4391：各来源类别因 PIN 失败过多暂停配对到何时；null = 没暂停。
      'lockout': <String, Object?>{
        for (final FushiPairOriginClass c in FushiPairOriginClass.values)
          c.name: lockouts[c]?.toUtc().toIso8601String(),
      },
      'pending': pending == null
          ? null
          : <String, Object?>{
              'pin': pending.pin,
              'deviceName': pending.deviceName,
              'remoteAddress': pending.remoteAddress,
              'createdAt': pending.createdAt.toIso8601String(),
            },
      // 不下发 sessionId：WebUI 只需显示，会话 id 留在进程内。
      'pendingList': <Object?>[
        for (final PendingPairing p in pendingList)
          <String, Object?>{
            'pin': p.pin,
            'deviceName': p.deviceName,
            'remoteAddress': p.remoteAddress,
            'createdAt': p.createdAt.toIso8601String(),
          },
      ],
      'peers': <Object?>[
        for (final FushiPairedPeerRow peer in peers)
          <String, Object?>{
            'peerId': peer.peerId,
            'deviceName': peer.deviceName,
            'lastSeenIp': peer.lastSeenIp,
            'pairedAtMs': peer.pairedAtMs,
            // 只有配对时证明过设备钥匙的 peer 能被标成「我的设备」。
            'deviceKeyVerified': deviceKeys.containsKey(peer.peerId),
            'ownerDevice':
                owners.contains(peer.peerId) &&
                deviceKeys.containsKey(peer.peerId),
          },
      ],
    });
  }

  /// 标记 / 取消「我的设备」（无头配对不授予，只能在这里手动标）。没证明过设备钥匙的
  /// peer 标不上：409 `device_key_unverified`（要让它重新配对一次）。
  Future<shelf.Response> _setOwnerDevice(
    String peerId,
    Map<String, dynamic> body,
  ) async {
    final Object? owner = body['owner'];
    if (owner is! bool) throw const FormatException('owner must be a boolean');
    final bool paired = (await ctx.db.getPairedPeers()).any(
      (FushiPairedPeerRow r) => r.peerId == peerId,
    );
    if (!paired) return _err(404, 'peer $peerId not found');
    final bool result = await _ownerDevices.setOwnerDevicePeer(peerId, owner);
    if (owner && !result) {
      return _json(<String, Object?>{
        'error': tr(
          '该设备配对时没有证明设备钥匙（旧版客户端），不能标为「我的设备」；升级客户端后重新配对',
          'This device did not provide a device key when pairing (old client), so it cannot be marked as "my device". Upgrade the client and pair again',
        ),
        'reason': 'device_key_unverified',
      }, status: 409);
    }
    return _json(<String, Object?>{'peerId': peerId, 'ownerDevice': result});
  }

  Future<shelf.Response> _revokePeer(String peerId) async {
    return _json(<String, Object?>{'ok': await ctx.host.revokePeer(peerId)});
  }

  // ── 库 ─────────────────────────────────────────────────────────────

  shelf.Response _libraries() => _json(_librariesJson());

  Map<String, Object?> _librariesJson() => <String, Object?>{
    'libraries': <Object?>[
      for (final LibraryRootConfig lib in ctx.config.libraries)
        <String, Object?>{
          ...lib.toYamlMap(),
          'exists': Directory(lib.path).existsSync(),
        },
    ],
  };

  Future<shelf.Response> _addLibrary(Map<String, dynamic> body) async {
    final String path = (body['path'] ?? '').toString().trim();
    if (path.isEmpty) throw const FormatException('path required');
    final String kind = (body['kind'] ?? 'video').toString();
    if (!kServerLibraryRootKinds.contains(kind)) {
      throw FormatException(unsupportedLibraryKindMessage(kind));
    }
    final String id = (body['id'] ?? '').toString().trim().isEmpty
        ? 'lib${DateTime.now().millisecondsSinceEpoch}'
        : body['id'].toString().trim();
    if (ctx.config.libraries.any((LibraryRootConfig l) => l.id == id)) {
      throw FormatException('library id "$id" already exists');
    }
    await Directory(path).create(recursive: true);
    await ctx.updateConfig(
      ctx.config.copyWith(
        libraries: <LibraryRootConfig>[
          ...ctx.config.libraries,
          LibraryRootConfig(
            id: id,
            path: p.normalize(p.absolute(path)),
            kind: kind,
          ),
        ],
      ),
    );
    return _libraries();
  }

  /// 移除一个库根。
  ///
  /// [purge] 为真时，**在移除配置前**对该根跑一次对账（视频根 `pruneMissingVideoRows`、
  /// 书 / 漫画根 `pruneMissingBookRows`），回收「行还在、源文件已消失」的条目及其刮削
  /// 资料 / 正文副本。不删任何用户文件。
  ///
  /// 这是显式的用户意图，所以用 `force`：扫描时的推测性护栏（库根不存在 / 空挂载点 /
  /// 失效占比）在这里不拦——最常见的用法恰恰是「整个目录已经删了，把它连库一起清掉」。
  /// 判据仍只有「文件确实不存在」。对账没做成（租约被占 / 删除出错）就**不移除**
  /// 配置、回 409：移除后这些行不在任何库根下，再也没有机会被清理。
  ///
  /// 书 / 漫画根只认本服务端扫描时记进来源索引的书（`BookSourceIndex`）；该根从没被
  /// 扫描过（没有来源行）就没有可清理的条目。
  Future<shelf.Response> _removeLibrary(String id, {bool purge = false}) async {
    final LibraryRootConfig? library = ctx.config.libraries
        .cast<LibraryRootConfig?>()
        .firstWhere((LibraryRootConfig? l) => l!.id == id, orElse: () => null);
    if (library == null) return _err(404, 'unknown library $id');
    Map<String, Object?>? purgeResult;
    if (purge) {
      final LibraryPruneReport report = await _purgeRoot(library);
      purgeResult = <String, Object?>{
        'considered': report.considered,
        'missing': report.missing,
        'deleted': report.deleted,
        'skipped': report.skipped,
        if (report.skipReason != null) 'reason': report.skipReason,
        if (report.errors.isNotEmpty) 'errors': report.errors,
      };
      if (report.skipped || report.errors.isNotEmpty) {
        final String why = report.skipReason ?? report.errors.join('; ');
        return _json(<String, Object?>{
          'error': 'purge incomplete ($why); library root kept',
          ..._librariesJson(),
          'purge': purgeResult,
        }, status: 409);
      }
    }
    await ctx.updateConfig(
      ctx.config.copyWith(
        libraries: ctx.config.libraries
            .where((LibraryRootConfig l) => l.id != id)
            .toList(),
      ),
    );
    return _json(<String, Object?>{
      ..._librariesJson(),
      if (purgeResult != null) 'purge': purgeResult,
    });
  }

  /// 按库根 kind 分派的 force 对账（见 [_removeLibrary]）。
  Future<LibraryPruneReport> _purgeRoot(LibraryRootConfig library) async {
    if (library.kind == kAudiobookSourceMediaKind) {
      final SourceLibraryRow? source =
          await LibraryScanner.findLocalSourceByMediaKind(
            ctx.db,
            library.path,
            kAudiobookSourceMediaKind,
          );
      if (source == null) {
        return const LibraryPruneReport(considered: 0, missing: 0, deleted: 0);
      }
      return LibraryScanner.pruneAudiobookSource(
        db: ctx.db,
        source: source,
        root: Directory(library.path),
        force: true,
      );
    }
    final SourceLibraryKind? kind = SourceLibraryKind.tryParse(library.kind);
    switch (kind) {
      case SourceLibraryKind.video:
        return pruneMissingVideoRows(
          repository: VideoBookRepository(ctx.db),
          root: Directory(library.path),
          force: true,
        );
      case SourceLibraryKind.book:
      case SourceLibraryKind.manga:
        final SourceLibraryRow? source = await LibraryScanner.findLocalSource(
          ctx.db,
          library.path,
          kind!,
        );
        if (source == null) {
          return const LibraryPruneReport(
            considered: 0,
            missing: 0,
            deleted: 0,
          );
        }
        return pruneMissingBookRows(
          db: ctx.db,
          sourceId: source.id,
          root: Directory(library.path),
          kind: kind,
          force: true,
        );
      case SourceLibraryKind.music:
      case SourceLibraryKind.game:
      case null:
        throw FormatException(
          'library "${library.id}": ${unsupportedLibraryKindMessage(library.kind)}',
        );
    }
  }

  shelf.Response _scan(Map<String, dynamic> body) {
    final Object? raw = body['prune'];
    if (raw != null && raw is! bool) {
      throw const FormatException('prune must be a boolean');
    }
    // 已有扫描在跑（哪条路径起的都算）：不起第二次，`started: false`。回包照样带
    // 任务 id——没有登记过任务的那次扫描（不是经本路由起的）在这里补登记，任务跟着
    // 在跑的那一次结束（[AdminContext.scanLibraries] 在跑时返回同一个 Future）。
    final bool alreadyScanning = ctx.scanning;
    // 不等它跑完：扫描可能很久。WebUI 轮询 status 看进度，终态按 taskId 读 tasks/<id>。
    final ({AdminTask task, bool started}) scan = tasks.start(
      AdminTaskKind.scan,
      run: () async {
        // 任务跟的就是那一次真实扫描的 Future：扫描整体抛错 → failed + error。
        // 扫描器逐文件 / 逐库根出的错不抛、只记在摘要里，终态按摘要判
        // （[scanTaskOutcome]）。
        return scanTaskOutcome(await ctx.scanLibraries(prune: raw as bool?));
      },
      onError: (Object e, StackTrace st) => ctx.log.log('AdminApi.scan', e, st),
    );
    return _json(<String, Object?>{
      'started': scan.started && !alreadyScanning,
      'scanning': true,
      'taskId': scan.task.id.value,
    });
  }

  // ── 任务 / 下载 ─────────────────────────────────────────────────────

  shelf.Response _jobs() => _json(<String, Object?>{
    'jobs':
        ctx.host.jobs
            ?.list()
            .map((HostJobRecord r) => r.toWireJson())
            .toList() ??
        const <Object?>[],
  });

  Future<shelf.Response> _downloads() async {
    final HostDownloadHost? d = ctx.host.downloads;
    if (d == null) {
      return _json(const <String, Object?>{
        'supported': false,
        'jobs': <Object?>[],
      });
    }
    final Map<String, Object?> cap = await d.capability();
    return _json(<String, Object?>{
      ...cap,
      'jobs': (await d.listJobs()).map(videoDownloadJobToWire).toList(),
    });
  }

  /// 与互联 `POST /api/downloads` 同一份请求解析（[HostDownloadAddRequest.fromJson]）：
  /// 磁链 / .torrent（base64）+ 文件选择 + 年份 + 作品身份 + 字幕策略。
  Future<shelf.Response> _addDownload(Map<String, dynamic> body) async {
    final String jobId = await _downloadsHost().add(
      HostDownloadAddRequest.fromJson(body),
    );
    return _json(<String, Object?>{'jobId': jobId});
  }

  // ── 订阅 ─────────────────────────────────────────────────────────────

  HostSubscriptionHost _subscriptionsHost() {
    final HostSubscriptionHost? host = ctx.host.subscriptions;
    if (host == null) {
      throw const FormatException('subscriptions not available');
    }
    return host;
  }

  Future<shelf.Response> _subscriptions() async {
    final HostSubscriptionHost? host = ctx.host.subscriptions;
    if (host == null) {
      return _json(const <String, Object?>{
        'supported': false,
        'subscriptions': <Object?>[],
      });
    }
    final Map<String, Object?> cap = await host.capability();
    final Map<String, Map<String, int>> counts = await host.itemCounts();
    final _ProviderLabels labels = _providerLabels();
    return _json(<String, Object?>{
      ...cap,
      // WebUI 用的来源下拉（显示名，不暴露 BT 站接口格式；值见 [_adminProviderValue]）。
      'providerOptions': labels.options,
      'subscriptions': <Object?>[
        for (final VideoDownloadSubscriptionRow r in await host.list())
          <String, Object?>{
            ...videoDownloadSubscriptionToWire(
              r,
              itemCounts: counts[r.subscriptionId],
            ),
            'resourceProviderLabel': labels.labelOf(r.resourceProvider),
          },
      ],
    });
  }

  Future<shelf.Response> _createSubscription(Map<String, dynamic> body) async {
    final Map<String, dynamic> request = Map<String, dynamic>.from(body);
    final Object? provider = request['resourceProvider'];
    if (provider is String) {
      request['resourceProvider'] = _adminProviderValue(provider);
    }
    final VideoDownloadSubscriptionRow row = await _subscriptionsHost().create(
      HostSubscriptionCreateRequest.fromJson(request),
    );
    return _json(<String, Object?>{
      'subscription': videoDownloadSubscriptionToWire(row),
    });
  }

  static const String _btSiteOptionPrefix = 'bt-site:';

  /// WebUI 下拉值 → 持久化 provider id：`bt-site:<siteId>` 换成该站点的 provider id
  /// （下拉里不带接口格式）；其它值原样（`torznab:<id>`，以及 ctl 直接传的 provider id）。
  String _adminProviderValue(String value) {
    if (!value.startsWith(_btSiteOptionPrefix)) return value;
    final String siteId = value.substring(_btSiteOptionPrefix.length);
    for (final BtSiteConfig site in readBtSiteConfigs(ctx.host.prefs)) {
      if (site.id == siteId) return site.providerId;
    }
    throw const FormatException('unknown BT site');
  }

  _ProviderLabels _providerLabels() {
    final ServerDownloadHost? downloads = ctx.host.downloads;
    final Map<String, BtSiteConfig> sites = <String, BtSiteConfig>{
      for (final BtSiteConfig s in readBtSiteConfigs(ctx.host.prefs)) s.id: s,
    };
    final Map<String, String> torznabNames = <String, String>{
      for (final TorznabIndexerConfig c in readTorznabIndexerConfigs(
        ctx.host.prefs,
      ))
        c.id: c.name,
    };
    final List<String> activeSites =
        downloads?.activeBtSiteIds ?? const <String>[];
    final VideoResourceRegistry? registry = downloads?.registry;
    final List<Map<String, String>> options = <Map<String, String>>[
      for (final String id in activeSites)
        if (sites[id] case final BtSiteConfig site)
          <String, String>{
            'value': '$_btSiteOptionPrefix$id',
            'label': site.displayName,
          },
      for (final String id
          in downloads?.availableResourceProviderIds ?? const <String>[])
        if (id.startsWith('torznab:'))
          <String, String>{
            'value': id,
            'label':
                'Torznab · ${torznabNames[id.substring('torznab:'.length)] ?? id.substring('torznab:'.length)}',
          },
    ];
    String? labelOf(String persisted) {
      if (isBtSiteProviderId(persisted)) {
        // 旧内置源 id 与已删站点按同一规则解析到当前站点（与订阅调度同一处判据）。
        final String? resolved = registry?.resolveProvider(persisted)?.id;
        if (resolved == null || !resolved.contains(':')) return null;
        return sites[resolved.substring(resolved.indexOf(':') + 1)]
            ?.displayName;
      }
      if (persisted.startsWith('torznab:')) {
        final String id = persisted.substring('torznab:'.length);
        return 'Torznab · ${torznabNames[id] ?? id}';
      }
      return persisted;
    }

    return _ProviderLabels(options, labelOf);
  }

  // ── 资源索引器（用户 BT 站 + Torznab）──────────────────────────────

  /// `providers` = 运行中 registry 实际可用的 provider id（与订阅能力位同源）；
  /// 互联 host 没起来时为 null。`applied`：保存会不会立刻作用到正在跑的 host。
  /// BT 站逐条带 `active`（是否在运行中的搜索面里；host 没起来时为 null）。
  /// [site]：刚增改的那一条（BT 站路由回显用）。
  shelf.Response _resourceIndexers({String? site}) {
    final ServerDownloadHost? downloads = ctx.host.downloads;
    final Set<String>? active = downloads?.activeBtSiteIds.toSet();
    final Map<String, Object?> settings = resourceIndexerSettingsToJson(
      ctx.host.prefs,
      activeBtSiteIds: active,
    );
    return _json(<String, Object?>{
      ...settings,
      if (site != null)
        'site': (settings['btSites']! as List<Object?>)
            .cast<Map<String, Object?>>()
            .where((Map<String, Object?> s) => s['id'] == site)
            .firstOrNull,
      'providers': downloads?.availableResourceProviderIds,
      'applied': downloads != null,
    });
  }

  Future<shelf.Response> _putResourceIndexers(Map<String, dynamic> body) async {
    // 先整份校验（非法 → FormatException → 400），通过了才落库：不落半截。
    final ResourceIndexerUpdate update = parseResourceIndexerUpdate(
      ctx.host.prefs,
      body,
    );
    if (!update.isEmpty) {
      await writeResourceIndexerUpdate(ctx.host.prefs, update);
      // 对正在跑的 host 立即生效（registry 整套换新；没起来则下次 serve 启动时读到）。
      await ctx.host.downloads?.reloadResourceIndexers();
    }
    return _resourceIndexers();
  }

  /// BT 站清单的读-改-写串行执行（探测在串行段外跑，可能要等十几秒）。
  Future<void> _btSiteOps = Future<void>.value();

  Future<T> _serialBtSites<T>(Future<T> Function() op) {
    final Future<T> next = _btSiteOps.then((_) => op());
    _btSiteOps = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  /// 探测失败 → 422（站点问题，不是请求格式问题）。文案中性：不列举支持哪些站点 / 格式。
  shelf.Response _probeFailed(
    BtSiteProbeError error,
  ) => _json(<String, Object?>{
    'error': switch (error) {
      BtSiteProbeError.invalidUrl => 'Invalid site address',
      BtSiteProbeError.insecureHttp =>
        'Plain HTTP is not allowed for this address; use HTTPS or allow plain HTTP',
      BtSiteProbeError.unrecognized =>
        'Unable to recognize this site; add a parser rule for it',
      BtSiteProbeError.timedOut => 'The site did not respond in time',
      BtSiteProbeError.ruleRequestFailed =>
        "The parser rule could not load the site's search page "
            '(check the address or the login cookie)',
      BtSiteProbeError.ruleMatchedNothing =>
        "The parser rule found no results on the site's search page",
    },
    'reason': error.name,
  }, status: 422);

  Future<BtSiteProbeResult> _probe(
    String url, {
    required bool allowInsecureHttp,
    BtSiteParserRule? parser,
    String cookie = '',
  }) async {
    final http.Client client = _btSiteProbeClient();
    try {
      return await probeBtSite(
        url,
        client: client,
        allowInsecureHttp: allowInsecureHttp,
        parser: parser,
        cookie: cookie,
      );
    } finally {
      client.close();
    }
  }

  /// 站点变了：对正在跑的 host 立即生效（registry 换新 + 唤醒「没有可用 BT 站」暂停的订阅）。
  Future<void> _btSitesChanged() async =>
      ctx.host.downloads?.reloadResourceIndexers();

  static String? _optionalString(Map<String, dynamic> body, String key) {
    final Object? v = body[key];
    if (v == null) return null;
    if (v is! String) throw FormatException('$key must be a string');
    return v;
  }

  /// `parser`：省略 = null（新增时自动识别）；对象或 JSON 文本 = 解析规则；畸形抛
  /// [FormatException]（→ 400）。
  static BtSiteParserRule? _optionalParser(Map<String, dynamic> body) {
    final Object? raw = body['parser'];
    if (raw == null) return null;
    if (raw is String && raw.trim().isEmpty) return null;
    return BtSiteParserRule.fromJson(raw);
  }

  static bool? _optionalBool(Map<String, dynamic> body, String key) {
    final Object? v = body[key];
    if (v == null) return null;
    if (v is! bool) throw FormatException('$key must be a boolean');
    return v;
  }

  /// `POST bt-sites {url, name?, domains?, enabled?, allowInsecureHttp?, parser?, cookie?}`：
  /// 先探测，认得出才保存；`domains` 省略 = 全部媒体域。带 `parser`（用户导入的
  /// 解析规则）就不自动识别，按规则验证；`cookie` 只对带规则的站点生效。
  Future<shelf.Response> _addBtSite(Map<String, dynamic> body) async {
    final String url = (_optionalString(body, 'url') ?? '').trim();
    if (url.isEmpty) throw const FormatException('url is required');
    final String name = (_optionalString(body, 'name') ?? '').trim();
    final Set<BtSiteDomain> domains = body['domains'] == null
        ? BtSiteDomain.values.toSet()
        : parseBtSiteDomains(body['domains']);
    final bool enabled = _optionalBool(body, 'enabled') ?? true;
    final bool allowInsecureHttp =
        _optionalBool(body, 'allowInsecureHttp') ?? false;
    final BtSiteParserRule? parser = _optionalParser(body);
    final String cookie = (_optionalString(body, 'cookie') ?? '').trim();
    final BtSiteProbeResult probe;
    try {
      probe = await _probe(
        url,
        allowInsecureHttp: allowInsecureHttp,
        parser: parser,
        cookie: cookie,
      );
    } on BtSiteProbeException catch (e) {
      return _probeFailed(e.error);
    }
    final BtSiteConfig site = probe.applyTo(
      id: newBtSiteId(),
      name: name,
      domains: domains,
      enabled: enabled,
      allowInsecureHttp: allowInsecureHttp,
      cookie: cookie,
    );
    await _serialBtSites(() async {
      final List<BtSiteConfig> sites = readBtSiteConfigs(ctx.host.prefs);
      await writeBtSiteConfigs(ctx.host.prefs, <BtSiteConfig>[...sites, site]);
    });
    await _btSitesChanged();
    return _resourceIndexers(site: site.id);
  }

  BtSiteConfig _findBtSite(String id) {
    for (final BtSiteConfig site in readBtSiteConfigs(ctx.host.prefs)) {
      if (site.id == id) return site;
    }
    throw _BtSiteNotFound(id);
  }

  Future<void> _replaceBtSite(BtSiteConfig next) => _serialBtSites(() async {
    final List<BtSiteConfig> sites = readBtSiteConfigs(ctx.host.prefs);
    if (!sites.any((BtSiteConfig s) => s.id == next.id)) {
      throw _BtSiteNotFound(next.id);
    }
    await writeBtSiteConfigs(ctx.host.prefs, <BtSiteConfig>[
      for (final BtSiteConfig s in sites) s.id == next.id ? next : s,
    ]);
  });

  /// `PUT bt-sites/<id> {name?, domains?, enabled?, allowInsecureHttp?, url?, parser?, cookie?}`：
  /// 只改带了的字段。带非空 `url`（用户换了地址）、`parser`（空串 = 去掉规则改回
  /// 自动识别）或 `cookie` 就重新探测 / 验证，通过才保存。
  Future<shelf.Response> _updateBtSite(
    String id,
    Map<String, dynamic> body,
  ) async {
    try {
      final BtSiteConfig current = _findBtSite(id);
      final String? name = _optionalString(body, 'name')?.trim();
      final Set<BtSiteDomain>? domains = body['domains'] == null
          ? null
          : parseBtSiteDomains(body['domains']);
      final bool? enabled = _optionalBool(body, 'enabled');
      final bool allowInsecureHttp =
          _optionalBool(body, 'allowInsecureHttp') ?? current.allowInsecureHttp;
      final String url = (_optionalString(body, 'url') ?? '').trim();
      final bool parserChanged = body.containsKey('parser');
      final BtSiteParserRule? parser = parserChanged
          ? _optionalParser(body)
          : current.parser;
      final String cookie =
          _optionalString(body, 'cookie')?.trim() ?? current.cookie;
      final BtSiteConfig next;
      if (url.isNotEmpty || parserChanged || cookie != current.cookie) {
        final BtSiteProbeResult probe;
        try {
          probe = await _probe(
            url.isNotEmpty ? url : current.baseUrl.toString(),
            allowInsecureHttp: allowInsecureHttp,
            parser: parser,
            cookie: cookie,
          );
        } on BtSiteProbeException catch (e) {
          return _probeFailed(e.error);
        }
        next = probe.applyTo(
          id: current.id,
          name: name ?? current.name,
          domains: domains ?? current.domains,
          enabled: enabled ?? current.enabled,
          allowInsecureHttp: allowInsecureHttp,
          cookie: cookie,
        );
      } else {
        // 关掉明文放行而地址仍是明文 → 构造期 ArgumentError → 400，不落库。
        next = current.copyWith(
          name: name,
          domains: domains,
          enabled: enabled,
          allowInsecureHttp: allowInsecureHttp,
        );
      }
      await _replaceBtSite(next);
      await _btSitesChanged();
      return _resourceIndexers(site: id);
    } on _BtSiteNotFound {
      return _err(404, 'unknown BT site');
    }
  }

  /// `POST bt-sites/<id>/reprobe`：按已存地址重新检测（站点改版 / 换了分类之后用）。
  Future<shelf.Response> _reprobeBtSite(String id) async {
    try {
      final BtSiteConfig current = _findBtSite(id);
      final BtSiteProbeResult probe;
      try {
        probe = await _probe(
          current.baseUrl.toString(),
          allowInsecureHttp: current.allowInsecureHttp,
          parser: current.parser,
          cookie: current.cookie,
        );
      } on BtSiteProbeException catch (e) {
        return _probeFailed(e.error);
      }
      await _replaceBtSite(
        probe.applyTo(
          id: current.id,
          name: current.name,
          domains: current.domains,
          enabled: current.enabled,
          allowInsecureHttp: current.allowInsecureHttp,
          cookie: current.cookie,
        ),
      );
      await _btSitesChanged();
      return _resourceIndexers(site: id);
    } on _BtSiteNotFound {
      return _err(404, 'unknown BT site');
    }
  }

  Future<shelf.Response> _removeBtSite(String id) async {
    final bool removed = await _serialBtSites(() async {
      final List<BtSiteConfig> sites = readBtSiteConfigs(ctx.host.prefs);
      final List<BtSiteConfig> kept = <BtSiteConfig>[
        for (final BtSiteConfig s in sites)
          if (s.id != id) s,
      ];
      if (kept.length == sites.length) return false;
      await writeBtSiteConfigs(ctx.host.prefs, kept);
      return true;
    });
    if (!removed) return _err(404, 'unknown BT site');
    await _btSitesChanged();
    return _resourceIndexers();
  }

  // ── 模型 ─────────────────────────────────────────────────────────────

  Map<String, Object?>? _modelsCache;
  DateTime _modelsCacheAt = DateTime.fromMillisecondsSinceEpoch(0);

  Future<shelf.Response> _models() async {
    // plan() 每种语言都要探一次 ORT provider；WebUI 2.5s 轮询下别每次都探。
    final bool fresh =
        DateTime.now().difference(_modelsCacheAt) < const Duration(seconds: 5);
    if (_modelsCache != null &&
        fresh &&
        !tasks.anyRunning(AdminTaskKind.modelPull)) {
      return _json(_modelsCache!);
    }
    final List<Object?> asrModels = <Object?>[];
    // 按模型包列：只有两种声学素材各自可能对应不同的包；`song` 用混音那个包（外加
    // 一个人声分离模型），不单列一行。
    for (final asr.AsrAudioProfile profile in asr.kAsrPackAudioProfiles) {
      final asr.AsrTranscriptionService service =
          createServerAsrTranscriptionService(audioProfile: profile);
      for (final asr.AsrLanguage language in asr.AsrLanguage.registered) {
        final String? key = _asrModelKey(language, profile);
        if (key == null) continue;
        final String name = profile == asr.AsrAudioProfile.cleanSpeech
            ? language.nativeName
            : '${language.nativeName} · video';
        try {
          final asr.AsrTranscribePlan plan = await service.plan(
            language: language,
            preference: asr.AsrAccelerationPreference.auto,
          );
          asrModels.add(<String, Object?>{
            'tag': key,
            'name': name,
            'profile': profile.name,
            'ready': plan.modelReady,
            'variant': plan.variant.name,
            'provider': plan.expectedProvider.name,
            'obtainedBytes': plan.modelStatus.obtainedBytes,
            'totalBytes': plan.modelStatus.totalBytes,
            'pulling': _pulling(key),
          });
        } catch (e) {
          asrModels.add(<String, Object?>{
            'tag': key,
            'name': name,
            'profile': profile.name,
            'error': '$e',
          });
        }
      }
    }
    final MangaOcrModelStatus? ocr = await ctx.host.ocrService?.modelStatus();
    // 每个可点名的模型一行（对端在引擎下拉里选「服务端 · <模型>」，没下好的那个
    // 会被服务端拒绝，所以这里要能逐个下载）。
    final List<Map<String, Object?>> ocrModels = <Map<String, Object?>>[];
    for (final MapEntry<String, MangaOcrService> entry
        in ctx.host.ocrModelServices.entries) {
      try {
        final MangaOcrModelStatus status = await entry.value.modelStatus();
        ocrModels.add(<String, Object?>{
          'key': entry.key,
          'name': _ocrModelName(entry.key),
          'ready': status.allReady,
          'obtainedBytes': status.obtainedBytes,
          'totalBytes': status.totalBytes,
          'pulling': _pulling('ocr:${entry.key}'),
        });
      } catch (e) {
        ocrModels.add(<String, Object?>{
          'key': entry.key,
          'name': _ocrModelName(entry.key),
          'error': '$e',
        });
      }
    }
    _modelsCacheAt = DateTime.now();
    return _json(
      _modelsCache = <String, Object?>{
        'asr': asrModels,
        'ocr': ocr == null
            ? null
            : <String, Object?>{
                'ready': ocr.allReady,
                'obtainedBytes': ocr.obtainedBytes,
                'diskBytes': ocr.diskBytes,
                'totalBytes': ocr.totalBytes,
                'pulling': _pulling('ocr'),
              },
        'ocrModels': ocrModels,
      },
    );
  }

  /// 模型行的键：有声书档就是语言 tag；视频档是 `<tag>@mixedAudio`，且只在该
  /// 语言的视频包与有声书包不是同一个包时才单列（同一个包下一次就够了）。
  static String? _asrModelKey(
    asr.AsrLanguage language,
    asr.AsrAudioProfile profile,
  ) {
    if (profile == asr.AsrAudioProfile.cleanSpeech) return language.tag;
    final String own = asr.asrModelPackFor(language, profile: profile).id;
    final String clean = asr
        .asrModelPackFor(language, profile: asr.AsrAudioProfile.cleanSpeech)
        .id;
    return own == clean ? null : '${language.tag}@${profile.name}';
  }

  static String _ocrModelName(String key) => switch (key) {
    'manga_ctc' => tr('漫画 CTC（快速）', 'Manga CTC (fast)'),
    _ => key,
  };

  /// [which] 这个模型此刻在不在拉（任务表里有没有它在跑的拉取任务）。
  bool _pulling(String which) =>
      tasks.running(AdminTaskKind.modelPull, subject: which) != null;

  Future<shelf.Response> _pullModel(Map<String, dynamic> body) async {
    final String which = (body['model'] ?? '').toString();
    if (which.isEmpty) {
      throw const FormatException('model required (asr language tag or "ocr")');
    }
    Future<AdminTaskOutcome> run() async {
      if (which == 'ocr' || which.startsWith('ocr:')) {
        // `ocr` = 服务端默认模型（老 WebUI）；`ocr:<key>` = 点名的模型。
        final MangaOcrService? ocr = which == 'ocr'
            ? ctx.host.ocrService
            : ctx.host.ocrModelServices[which.substring(4)];
        if (ocr == null) throw StateError('ocr service unavailable: $which');
        await for (final MangaOcrDownloadEvent _ in ocr.downloadModels()) {}
        // 流正常结束不等于模型就绪：跑完再读一次状态定终态。
        final MangaOcrModelStatus status = await ocr.modelStatus();
        ctx.log.info('model pull done: $which (ready: ${status.allReady})');
        return modelPullTaskOutcome(
          which,
          ready: status.allReady,
          obtainedBytes: status.obtainedBytes,
          totalBytes: status.totalBytes,
        );
      } else {
        // `<tag>` = 有声书档；`<tag>@mixedAudio` = 视频档（同一语言可能是另一个包）。
        final List<String> parts = which.split('@');
        final asr.AsrLanguage? language = asr.AsrLanguage.fromTag(parts.first);
        if (language == null) {
          throw FormatException('unknown language $which');
        }
        final asr.AsrAudioProfile profile = parts.length > 1
            ? (parseAsrAudioProfile(parts[1]) ??
                  (throw FormatException('unknown profile $which')))
            : asr.AsrAudioProfile.cleanSpeech;
        final asr.AsrTranscriptionService service =
            createServerAsrTranscriptionService(audioProfile: profile);
        final asr.AsrTranscribePlan plan = await service.plan(
          language: language,
          preference: asr.AsrAccelerationPreference.auto,
        );
        await for (final asr.ModelDownloadEvent _ in service.downloadModel(
          language: language,
          variant: plan.variant,
        )) {}
        final asr.AsrTranscribePlan after = await service.plan(
          language: language,
          preference: asr.AsrAccelerationPreference.auto,
        );
        ctx.log.info('model pull done: $which (ready: ${after.modelReady})');
        return modelPullTaskOutcome(
          which,
          ready: after.modelReady,
          obtainedBytes: after.modelStatus.obtainedBytes,
          totalBytes: after.modelStatus.totalBytes,
        );
      }
    }

    // 后台跑：同一个模型已在拉就不起第二份（`started: false`，taskId 是在跑的那条）。
    // WebUI 轮询 /models 看 obtainedBytes，终态按 taskId 读 tasks/<id>。
    final ({AdminTask task, bool started}) pull = tasks.start(
      AdminTaskKind.modelPull,
      subject: which,
      run: run,
      onError: (Object e, StackTrace st) =>
          ctx.log.log('AdminApi.pullModel($which)', e, st),
    );
    return _json(<String, Object?>{
      'started': pull.started,
      'pulling': true,
      'taskId': pull.task.id.value,
    });
  }

  // ── 互联配置文件寄存 ─────────────────────────────────────────────────

  /// 寄存的配置方案 + 开关状态。`reachable` = 对端此刻能不能用这条端点（开关开着
  /// 且 host 跑在 TLS 上；端点在明文下一律 403）。
  Future<shelf.Response> _profiles() async => _json(<String, Object?>{
    'enabled': ctx.config.profileTransfer,
    'tls': ctx.config.tls,
    'reachable': ctx.config.profileTransfer && ctx.config.tls,
    'profiles': <Map<String, Object?>>[
      for (final ServerProfileSummary s in await ctx.host.profiles.list())
        s.toJson(),
    ],
  });

  Future<shelf.Response> _profileAction(
    String rawId,
    Future<bool> Function(int id) action,
  ) async {
    final int? id = int.tryParse(rawId);
    if (id == null) throw FormatException('invalid profile id "$rawId"');
    if (!await action(id)) return _err(404, 'profile $id not found');
    return _profiles();
  }

  // ── 设置 ─────────────────────────────────────────────────────────────

  shelf.Response _settings() => _json(<String, Object?>{
    'deviceName': ctx.config.deviceName,
    'port': ctx.config.port,
    'bind': ctx.config.bind,
    'tls': ctx.config.tls,
    'lanRequiresPin': ctx.config.lanRequiresPin,
    'subtitleLanguage': ctx.config.subtitleLanguage,
    'metadataLocale': ctx.config.metadataLocale,
    'language': ctx.config.language,
    'scanPrune': ctx.config.scanPrune,
    'scanScrape': ctx.config.scanScrape,
    'profileTransfer': ctx.config.profileTransfer,
    'remoteUpdate': ctx.config.remoteUpdate,
    'leaderboardLink': ctx.config.leaderboardLink,
    // 简繁互查：只管没自带开关的请求方（浏览器扩展 / 旧客户端）；保存即生效。
    'lookupChineseScriptVariants': ctx.config.lookupChineseScriptVariants,
    // 与 qBittorrent 密码同样只报「设过没有」，不回显明文。
    'tmdbApiKeySet': (ctx.config.tmdbApiKey ?? '').isNotEmpty,
    // 在线字幕来源（偏好表，与 app 同键）：key / 密码只报「设过没有」；保存即生效
    // （下载管线每轮字幕阶段、补字幕每次请求现读）。
    kSubtitleProvidersSettingsKey: subtitleProviderSettingsToJson(
      ctx.host.prefs,
      ctx.environment,
    ),
    'ffmpeg': ctx.config.ffmpegPath,
    'ffprobe': ctx.config.ffprobePath,
    'onnxruntimeLibrary': ctx.config.ortLibraryPath,
    'uploadQuotaBytes': ctx.config.uploadQuotaBytes,
    'adminPort': ctx.config.adminPort,
    // 容器里 port / adminPort 是容器内端口（对外端口由 compose 的端口映射决定），页面据此只读。
    'inContainer': _inContainer,
    'qbittorrent': <String, Object?>{
      'url': ctx.config.qbittorrentUrl,
      'username': ctx.config.qbittorrentUsername,
      'passwordSet': (ctx.config.qbittorrentPassword ?? '').isNotEmpty,
    },
    'torrent': <String, Object?>{
      'engine': ctx.config.torrentEngine,
      'library': ctx.config.torrentLibraryPath,
      'listen': ctx.config.torrentListen,
      // 已配对设备借本机引擎下载时，除下载根外允许落盘的目录（保存即生效）。
      'peerRoots': ctx.config.torrentPeerRoots,
      'embeddedLibraryFound': locateBundledLibrary(torrentLibraryName()),
      // 内置引擎会话设置（上传开关 / 限速 / 活跃名额 / 做种上限，BUG-5160）：
      // 保存即重新铺到常驻会话，不用重启。
      ...ctx.config.torrentSession.toAdminJson(),
    },
    // 远程可达三项：保存即生效，不在 restartRequiredKeys 里。
    'publicUrls': ctx.config.publicUrls,
    'p2p': ctx.config.p2p,
    'p2pRelays': ctx.config.p2pRelays,
    'p2pStatus': ctx.host.p2pStatus(),
    // AI 提供商（「AI 下视频」助手会话用）：API key 只报「设过没有」；保存即生效。
    // null = 没配（能力位报 no_provider，不发任何 AI 请求）。
    'ai': ctx.config.ai?.toAdminJson(),
    'aiPresets': <String>[
      for (final AiProviderPreset preset in kAiProviderPresets) preset.id,
      kAiCustomPresetId,
    ],
    // WebUI 下拉用：预设显示名 + 起点模型（模型框的建议值）。
    'aiPresetOptions': <Map<String, String>>[
      for (final AiProviderPreset preset in kAiProviderPresets)
        <String, String>{
          'id': preset.id,
          'name': preset.displayName,
          'model': preset.suggestedModel,
        },
    ],
    // 字幕语言下拉：与「AI 下视频」同一份可选码，显示名用母语写法。
    'subtitleLanguageOptions': <Map<String, String>>[
      for (final String code in kVideoAcquisitionSubtitleLanguageCodes)
        <String, String>{
          'code': code,
          'name': subtitleLanguageNativeName(code),
        },
    ],
    'metadataLocaleOptions': <Map<String, String>>[
      // 地区由 code 本身体现（zh-CN / zh-TW），名字只取主语种，免得显示成「中文 (CN) (zh-CN)」。
      for (final String code in ServerConfig.metadataLocaleSuggestions)
        <String, String>{
          'code': code,
          'name': subtitleLanguageNativeName(code.split('-').first),
        },
    ],
    // 刮削协调器按启动时的配置快照构造（下载管线持有它），资料语言与 TMDB key 同重启生效。
    'restartRequiredKeys': const <String>[
      'port',
      'bind',
      'tls',
      'adminPort',
      'qbittorrent',
      // torrent 段只有这三项要重启；peerRoots 与会话设置保存即生效。
      'torrent.engine',
      'torrent.library',
      'torrent.listen',
      'onnxruntimeLibrary',
      'ffmpeg',
      'ffprobe',
      'metadataLocale',
      'tmdbApiKey',
    ],
  });

  Future<shelf.Response> _putSettings(Map<String, dynamic> body) async {
    final Map<String, dynamic>? qb = body['qbittorrent'] is Map
        ? Map<String, dynamic>.from(body['qbittorrent'] as Map)
        : null;
    final Map<String, dynamic>? torrent = body['torrent'] is Map
        ? Map<String, dynamic>.from(body['torrent'] as Map)
        : null;
    final String? engine = torrent?['engine']?.toString();
    if (engine != null &&
        engine != ServerConfig.torrentEngineAuto &&
        engine != ServerConfig.torrentEngineEmbedded &&
        engine != ServerConfig.torrentEngineQbittorrent) {
      throw FormatException(
        'torrent.engine must be auto / embedded / qbittorrent, got "$engine"',
      );
    }
    // 容器里监听端口由镜像 / compose 管：改了配置文件也与端口映射对不上，设备反而连不上。
    // 页面只读不够（ctl / 脚本也能调），这里按「值变了」拒绝；原值回传（整表单保存）放行。
    if (_inContainer) {
      for (final String key in const <String>['port', 'adminPort']) {
        final Object? v = body[key];
        final int current = key == 'port'
            ? ctx.config.port
            : ctx.config.adminPort;
        if (v is num && v.toInt() != current) {
          return _json(<String, Object?>{
            'error': tr(
              '容器里不能改端口（$key）：请改 compose 里端口映射的宿主机一侧（FUSHI_SYNC_PORT / FUSHI_WEBUI_PORT），并在「设置 › 远程访问」填写公网地址',
              'The port ($key) cannot be changed inside a container: change the host side of the port mapping in your compose file (FUSHI_SYNC_PORT / FUSHI_WEBUI_PORT) and set Settings › Remote access › Public addresses',
            ),
            'reason': 'container_port_locked',
          }, status: 409);
        }
      }
    }
    final List<String>? publicUrls = _remoteUrls(body, 'publicUrls');
    final List<String>? p2pRelays = _remoteUrls(body, 'p2pRelays');
    final Object? p2pRaw = body['p2p'];
    if (p2pRaw != null && p2pRaw is! bool) {
      throw const FormatException('p2p must be a boolean');
    }
    final bool? p2p = p2pRaw as bool?;
    for (final String key in const <String>[
      'scanPrune',
      'scanScrape',
      'profileTransfer',
      'remoteUpdate',
      'leaderboardLink',
      'lookupChineseScriptVariants',
    ]) {
      if (body[key] != null && body[key] is! bool) {
        throw FormatException('$key must be a boolean');
      }
    }
    final ({ServerAiConfig? ai, bool clear})? ai = _aiFromBody(
      body['ai'],
      ctx.config.ai,
    );
    // 字幕来源先整体校验（非法 → 400，什么都不写），配置文件落盘之后再写偏好。
    final SubtitleProviderSettingsUpdate? subtitleProviders =
        body[kSubtitleProvidersSettingsKey] == null
        ? null
        : parseSubtitleProviderSettings(
            body[kSubtitleProvidersSettingsKey],
            ctx.host.prefs,
          );
    final ServerConfig next = ctx.config.copyWith(
      deviceName: body['deviceName']?.toString(),
      port: body['port'] is num ? (body['port'] as num).toInt() : null,
      bind: body['bind']?.toString(),
      tls: body['tls'] is bool ? body['tls'] as bool : null,
      lanRequiresPin: body['lanRequiresPin'] is bool
          ? body['lanRequiresPin'] as bool
          : null,
      subtitleLanguage: body['subtitleLanguage']?.toString(),
      metadataLocale: body['metadataLocale']?.toString(),
      language: ServerConfig.parseLanguage(body['language']),
      ffmpegPath: body['ffmpeg']?.toString(),
      ffprobePath: body['ffprobe']?.toString(),
      ortLibraryPath: body['onnxruntimeLibrary']?.toString(),
      uploadQuotaBytes: body['uploadQuotaBytes'] is num
          ? (body['uploadQuotaBytes'] as num).toInt()
          : null,
      adminPort: body['adminPort'] is num
          ? (body['adminPort'] as num).toInt()
          : null,
      qbittorrentUrl: qb?['url']?.toString(),
      qbittorrentUsername: qb?['username']?.toString(),
      qbittorrentPassword: (qb?['password'] ?? '').toString().isEmpty
          ? null
          : qb!['password'].toString(),
      torrentEngine: engine,
      torrentLibraryPath: torrent?['library']?.toString(),
      torrentListen: (torrent?['listen'] ?? '').toString().isEmpty
          ? null
          : torrent!['listen'].toString(),
      torrentPeerRoots: torrent?['peerRoots'] == null
          ? null
          : ServerConfig.parseTorrentPeerRoots(torrent!['peerRoots']),
      torrentSession: torrent == null
          ? null
          : ctx.config.torrentSession.mergeAdminJson(torrent),
      publicUrls: publicUrls,
      p2p: p2p,
      p2pRelays: p2pRelays,
      scanPrune: body['scanPrune'] as bool?,
      scanScrape: body['scanScrape'] as bool?,
      profileTransfer: body['profileTransfer'] as bool?,
      remoteUpdate: body['remoteUpdate'] as bool?,
      leaderboardLink: body['leaderboardLink'] as bool?,
      lookupChineseScriptVariants: body['lookupChineseScriptVariants'] as bool?,
      // 空串 = 不改（与 qBittorrent 密码同口径：表单不回显旧值）。
      tmdbApiKey: (body['tmdbApiKey'] ?? '').toString().trim().isEmpty
          ? null
          : body['tmdbApiKey'].toString().trim(),
      ai: ai?.ai,
      clearAi: ai?.clear ?? false,
    );
    await ctx.updateConfig(next);
    await subtitleProviders?.apply(ctx.host.prefs);
    return _settings();
  }

  /// `ai`：缺省 = 不改。`preset` 为空 / null = 关掉（删掉 `ai:` 段）；缺 `preset` 键 =
  /// 沿用当前预设。`protocol` / `baseUrl` / `model` 空 = 跟随预设；`apiKey` 空 = 不改
  /// （与 qBittorrent 密码同口径：表单不回显旧值）。配出来不能用（未知预设、地址
  /// 非法、非 HTTPS 又没放行明文…）整个请求 400，不落半截；只缺 key / 模型的「没配全」
  /// 照存（能力位报 no_provider），用户可以分两次填。
  static ({ServerAiConfig? ai, bool clear})? _aiFromBody(
    Object? raw,
    ServerAiConfig? current,
  ) {
    if (raw == null) return null;
    if (raw is! Map) throw const FormatException('ai must be an object');
    final Map<String, Object?> m = <String, Object?>{
      for (final MapEntry<Object?, Object?> e in raw.entries)
        '${e.key}': e.value,
    };
    String? text(String key) {
      final Object? v = m[key];
      if (v != null && v is! String) {
        throw FormatException('ai.$key must be a string');
      }
      final String t = (v as String? ?? '').trim();
      return t.isEmpty ? null : t;
    }

    bool? flag(String key) {
      final Object? v = m[key];
      if (v != null && v is! bool) {
        throw FormatException('ai.$key must be a boolean');
      }
      return v as bool?;
    }

    final String? preset = m.containsKey('preset')
        ? text('preset')
        : current?.preset;
    if (preset == null) return (ai: null, clear: true);
    final String? protocolKey = text('protocol');
    AiWireProtocol? protocol;
    if (protocolKey != null) {
      protocol = AiWireProtocol.values
          .where((AiWireProtocol p) => p.storageKey == protocolKey)
          .firstOrNull;
      if (protocol == null) {
        throw FormatException(
          'ai.protocol "$protocolKey" is not a known protocol',
        );
      }
    }
    final String? effort = text('reasoningEffort');
    if (effort != null &&
        !AiReasoningEffort.values.any(
          (AiReasoningEffort e) => e.storageKey == effort,
        )) {
      throw FormatException(
        'ai.reasoningEffort "$effort" is not one of none / low / medium / high',
      );
    }
    final ServerAiConfig base = current ?? ServerAiConfig(preset: preset);
    final ServerAiConfig next = base.copyWith(
      preset: preset,
      protocol: protocol,
      clearProtocol: protocol == null && m.containsKey('protocol'),
      baseUrl: text('baseUrl'),
      clearBaseUrl: text('baseUrl') == null && m.containsKey('baseUrl'),
      model: text('model'),
      clearModel: text('model') == null && m.containsKey('model'),
      apiKey: text('apiKey'),
      reasoningEffort: effort == null
          ? null
          : AiReasoningEffort.fromStorageKey(effort),
      allowInsecureHttp: flag('allowInsecureHttp'),
      images: flag('images'),
      webKnowledge: flag('webKnowledge'),
      libraryOrganize: flag('libraryOrganize'),
      agentForPeers: flag('agentForPeers'),
    );
    // 只缺 key / 模型算「没配全」，照存；地址 / 预设层面的错误直接拒。
    final String? invalid = next.invalidReason();
    if (invalid != null) throw FormatException('ai: $invalid');
    return (ai: next, clear: false);
  }

  /// `publicUrls` / `p2pRelays`：缺省 = 不改；否则必须是字符串数组，逐条去空白、
  /// 去空行、去重，任一条不合法整个请求 400（不落半截）。
  static List<String>? _remoteUrls(Map<String, dynamic> body, String key) {
    final Object? raw = body[key];
    if (raw == null) return null;
    if (raw is! List) throw FormatException('$key must be an array of URLs');
    final List<String> urls = <String>[];
    for (final Object? item in raw) {
      if (item is! String) {
        throw FormatException('$key must be an array of URLs');
      }
      final String url = item.trim();
      if (url.isEmpty || urls.contains(url)) continue;
      final String? problem = ServerConfig.remoteUrlProblem(url);
      if (problem != null) throw FormatException('$key: "$url" $problem');
      urls.add(url);
    }
    return urls;
  }

  // ── 路径框「浏览…」 ───────────────────────────────────────────────────

  /// WebUI 路径框的目录选择器：只列名字，见 [FsBrowser]。
  Future<shelf.Response> _fsBrowse(shelf.Request request) async {
    final Map<String, String> q = request.url.queryParameters;
    try {
      return _json(
        await FsBrowser().browse(q['path'], includeFiles: q['files'] == '1'),
      );
    } on FsBrowseException catch (e) {
      return _err(e.status, e.message);
    }
  }

  // ── 上传 ─────────────────────────────────────────────────────────────

  LibraryRootConfig _libraryFor(shelf.Request request) {
    final String? id = request.url.queryParameters['library'];
    final LibraryRootConfig? lib = ctx.config.libraries
        .cast<LibraryRootConfig?>()
        .firstWhere((LibraryRootConfig? l) => l!.id == id, orElse: () => null);
    if (lib == null) throw const UploadRejected(404, 'unknown library');
    return lib;
  }

  Future<shelf.Response> _uploadStatus(shelf.Request request) async {
    final LibraryRootConfig lib = _libraryFor(request);
    final String target = UploadStore.resolveTarget(
      lib,
      request.url.queryParameters['path'] ?? '',
    );
    return _json(<String, Object?>{'received': await uploads.received(target)});
  }

  Future<shelf.Response> _upload(shelf.Request request) async {
    final LibraryRootConfig lib = _libraryFor(request);
    final String target = UploadStore.resolveTarget(
      lib,
      request.url.queryParameters['path'] ?? '',
    );
    final ({int start, int? total})? range = parseContentRange(
      request.headers['content-range'],
    );
    final ({int received, bool complete}) r = await uploads.putChunk(
      target: target,
      body: request.read(),
      rangeStart: range?.start,
      total: range?.total,
      declaredLength: request.contentLength ?? 0,
    );
    if (r.complete) ctx.log.info('upload complete: $target');
    return _json(<String, Object?>{
      'received': r.received,
      'complete': r.complete,
    });
  }

  // ── Anki 落地 ─────────────────────────────────────────────────────

  ServerAnkiLanding _ankiLanding() {
    final ServerAnkiLanding? anki = ctx.host.anki;
    if (anki == null) {
      throw const FormatException('the interconnect host is not running');
    }
    return anki;
  }

  AnkiSyncSession _ankiSession() {
    final AnkiSyncSession? session = _ankiLanding().session;
    if (session == null) {
      throw const FormatException(
        'fushi-anki-sync is not bundled with this server',
      );
    }
    return session;
  }

  Future<shelf.Response> _anki() async {
    final ServerAnkiLanding anki = _ankiLanding();
    final AnkiSyncSession? session = anki.session;
    final AnkiSyncAccount? account = await session?.account();
    final AnkiSyncState? state = session == null
        ? null
        : await session.refresh();
    final AnkiSettings s = anki.settings;
    final AnkiNoteType? noteType = s.availableNoteTypes
        .where((AnkiNoteType t) => t.name == s.selectedNoteTypeName)
        .firstOrNull;
    int pending = 0;
    int failed = 0;
    for (final PendingMineRow row in await anki.store.all()) {
      if (row.status == PendingMineStatus.failed) {
        failed++;
      } else {
        pending++;
      }
    }
    final AnkiBoxLandingReport? r = anki.lastReport;
    return _json(<String, Object?>{
      'available': anki.available,
      'account': account == null
          ? null
          : <String, Object?>{
              'server': account.server,
              'endpoint': account.endpoint,
              'username': account.username,
            },
      'sync': state == null
          ? null
          : <String, Object?>{
              'phase': state.phase.name,
              'unsynced': state.unsynced,
              'failing': state.failing,
              'lastError': state.lastError,
              'lastSyncAt': state.lastSyncAt,
              'message': state.message,
            },
      'landing': <String, Object?>{
        'enabled': anki.landingEnabled,
        'pending': pending,
        'failed': failed,
        'lastRunAt': anki.lastRunAt,
        'lastError': anki.lastError,
        'lastReport': r == null
            ? null
            : <String, Object?>{
                'received': r.received,
                'delivered': r.delivered,
                'failed': r.failed,
                'waiting': r.waiting,
              },
      },
      'settings': <String, Object?>{
        'decks': <String>[for (final AnkiDeck d in s.availableDecks) d.name],
        'noteTypes': <String>[
          for (final AnkiNoteType t in s.availableNoteTypes) t.name,
        ],
        'deck': s.selectedDeckName,
        'noteType': s.selectedNoteTypeName,
        'fields': noteType?.fields ?? const <String>[],
        'fieldMappings': s.fieldMappings,
        'tags': s.tags,
      },
      'placeholders': AnkiHandlebarOptions.coreOptions,
    });
  }

  Future<shelf.Response> _ankiLogin(Map<String, dynamic> body) async {
    final String server = (body['endpoint'] as String? ?? '').trim();
    final String username = (body['username'] as String? ?? '').trim();
    final String password = body['password'] as String? ?? '';
    if (username.isEmpty || password.isEmpty) {
      throw const FormatException('username and password are required');
    }
    // AnkiWeb 的条款只允许官方客户端；WebUI 先让用户确认风险再带上这一位。
    if (server.isEmpty && body['acceptAnkiWeb'] != true) {
      throw const FormatException('confirm the AnkiWeb risk first');
    }
    try {
      await _ankiSession().signIn(
        endpoint: server.isEmpty ? null : server,
        username: username,
        password: password,
      );
    } on AnkiSyncHasUnsyncedNotes catch (e) {
      return _err(
        409,
        '${e.count} card(s) have not synced yet; sync them before switching account',
      );
    }
    await _ankiLanding().refreshMeta();
    return _json(const <String, Object?>{'ok': true});
  }

  Future<shelf.Response> _putAnkiSettings(Map<String, dynamic> body) async {
    final ServerAnkiLanding anki = _ankiLanding();
    final AnkiSettings current = anki.settings;
    AnkiSettings next = current;
    final Object? deck = body['deck'];
    if (deck is String) {
      final AnkiDeck? d = current.availableDecks
          .where((AnkiDeck x) => x.name == deck)
          .firstOrNull;
      if (d == null) throw FormatException('unknown deck $deck');
      next = next.copyWith(selectedDeckId: d.id, selectedDeckName: d.name);
    }
    final Object? noteType = body['noteType'];
    if (noteType is String) {
      final AnkiNoteType? t = current.availableNoteTypes
          .where((AnkiNoteType x) => x.name == noteType)
          .firstOrNull;
      if (t == null) throw FormatException('unknown note type $noteType');
      next = next.copyWith(
        selectedNoteTypeId: t.id,
        selectedNoteTypeName: t.name,
        // 换了笔记类型：只保留新类型里还有的字段的映射，旧字段名不带过去。
        fieldMappings: <String, String>{
          for (final MapEntry<String, String> e in next.fieldMappings.entries)
            if (t.fields.contains(e.key)) e.key: e.value,
        },
      );
    }
    final Object? mappings = body['fieldMappings'];
    if (mappings is Map) {
      next = next.copyWith(
        fieldMappings: <String, String>{
          for (final MapEntry<Object?, Object?> e in mappings.entries)
            if (e.key is String && e.value is String)
              e.key! as String: e.value! as String,
        },
      );
    }
    final Object? tags = body['tags'];
    if (tags is String) next = next.copyWith(tags: tags);
    await anki.saveSettings(next);
    // 刚配好：等着的卡立刻落一轮。
    unawaited(anki.runNow());
    return _json(const <String, Object?>{'ok': true});
  }
}

class _BtSiteNotFound implements Exception {
  const _BtSiteNotFound(this.id);

  final String id;
}

/// 订阅来源的显示名（WebUI 下拉 + 列表「源」栏）。`labelOf` 返回 null = 当前没有能接手的来源。
class _ProviderLabels {
  const _ProviderLabels(this.options, this.labelOf);

  final List<Map<String, String>> options;
  final String? Function(String persistedProviderId) labelOf;
}
