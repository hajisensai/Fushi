/// admin API 看到的服务端全貌（一个对象，路由不再各自持有一堆引用）。
library;

import 'dart:async';
import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/managed_file_keeper.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:fushi_server/src/backup/server_backup_service.dart';
import 'package:fushi_server/src/config/server_ai_config.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_cli/fushi_cli.dart' show AiCallContext;
import 'package:fushi_server/src/headless_host.dart';
import 'package:fushi_server/src/library_scanner.dart';
import 'package:fushi_server/src/server_identity.dart';
import 'package:fushi_server/src/server_log.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_server/src/video_scrape_host.dart';
import 'package:path/path.dart' as p;

class AdminContext {
  AdminContext({
    required ServerConfig config,
    required this.configFile,
    required this.paths,
    required this.log,
    required this.db,
    required this.identity,
    required this.host,
    required this.startedAt,
    this.pruneOverride,
    this.managedFiles,
    Map<String, String>? environment,
  }) : _config = config,
       _environment = environment;

  ServerConfig _config;
  final File configFile;
  final ServerPaths paths;
  final ServerLog log;
  final FushiDatabase db;
  final ServerIdentity identity;
  final HeadlessHost host;
  final DateTime startedAt;

  /// 启动参数 `serve --prune` / `--no-prune`（没给为 null）：本进程内**所有**扫描
  /// （启动扫描与 WebUI 触发的）都按它，优先于配置里的 `scan_prune`。
  final bool? pruneOverride;

  /// 本进程的受管文件回收器（`ServerRuntime.managedFiles`）：存储占用的账本区域读它的账本
  /// （BUG-5818）。null = 没有回收器的上下文（测试），账本区域整树测量。
  final ManagedFileKeeper? managedFiles;

  /// 进程环境变量（`FUSHI_*` 凭据的先后判断用；测试注入）。
  final Map<String, String>? _environment;
  Map<String, String> get environment => _environment ?? Platform.environment;

  ServerConfig get config => _config;

  /// 整机备份（手动 / 自动 / 更新前共用一把作业锁，见 server_backup_service.dart）：admin API、
  /// serve 的计划任务与远程更新前的钩子用的是这同一份。
  late final ServerBackupService backups = ServerBackupService.forServer(
    db: db,
    dataDir: _config.dataDir,
    configFile: configFile,
    settings: () => config.backup,
    srs: () => host.srs,
  );

  /// 改配置 = 改内存 + 写回文件 + 推给正在跑的 host。端口/TLS/绑定这类要重启才
  /// 生效，WebUI 会提示；公网地址 / P2P / 中继由 [HeadlessHost.applyConfig] 即时
  /// 生效（返回时 P2P 起停已落地）。
  ///
  /// 先写盘再换内存：写不进去（磁盘满 / 权限）就原样抛出，内存配置与文件都还是旧的，
  /// 调用方据 `identical(config, next)` 判断这次改动有没有落地。
  Future<void> updateConfig(ServerConfig next) async {
    await next.save(configFile);
    final List<LibraryRootConfig> before = _config.libraries;
    _config = next;
    // 新加进来的库根从头开始，不记得它上次在配置里时用户移除过哪些条目（反馈 XuYRmdvJOi）：
    // 「把根移掉再加回来」就是要它重新导入，与 app 里移除来源再添加一致。
    for (final LibraryRootConfig root in next.libraries) {
      if (before.any(
        (LibraryRootConfig b) =>
            b.kind == root.kind && p.equals(b.path, root.path),
      )) {
        continue;
      }
      final SourceLibraryRow? source = await LibraryScanner.findLocalSource(
        db,
        root.path,
        root.kind,
      );
      if (source != null) await db.forgetDismissedSourceEntries(source.id);
    }
    // 界面语言即时生效：之后的日志 / admin API 错误文案按新语言出。
    outputLanguage = next.language;
    await host.applyConfig(next);
  }

  // ── 扫描：同一时刻只跑一次 ────────────────────────────────────────
  Future<ScanSummary>? _scanInFlight;
  ScanSummary? lastScan;
  DateTime? lastScanAt;

  bool get scanning => _scanInFlight != null;

  Future<ScanSummary> scanLibraries({bool? prune}) {
    final Future<ScanSummary>? running = _scanInFlight;
    if (running != null) return running;
    // 扫描后的自动整理与补刮按配置照旧，不算进触发它的那次调用。
    final Future<ScanSummary> f = AiCallContext.detached(
      () =>
          LibraryScanner(
                db: db,
                subtitleLanguage: config.subtitleLanguage,
                // 优先级：请求里显式给的 > 启动参数 > 配置里的 `scan_prune`（默认开）。
                pruneMissing: prune ?? pruneOverride ?? config.scanPrune,
                organizer: serverLibraryOrganizer(db, config.ai),
              )
              .scanAll(config.libraries)
              .then((ScanSummary s) {
                lastScan = s;
                lastScanAt = DateTime.now();
                _scrapeAfterScan();
                return s;
              })
              .whenComplete(() => _scanInFlight = null),
    );
    _scanInFlight = f;
    return f;
  }

  /// 扫描完补刮一轮（后台，不占 [scanning]；进度看 status 的 `scrape`）。只刮从未
  /// 识别过的作品，`scan_scrape: false` 时补刮器自己短路；已有批次在跑时本轮不发
  /// 批次，门空了由补刮器兑现。
  void _scrapeAfterScan() {
    if (!config.libraries.any(
      (LibraryRootConfig l) => l.kind == SourceLibraryKind.video,
    )) {
      return;
    }
    final ServerVideoScrape? scrape = host.videoScrape;
    if (scrape == null) return;
    unawaited(
      scrape.sweep().then<void>(
        (_) {},
        onError: (Object e, StackTrace st) =>
            log.log('AdminContext.scrape', e, st),
      ),
    );
  }
}
