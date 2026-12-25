/// 离线命令共用的运行时：配置 + 数据目录 + 数据库 + 宿主装配。
///
/// 从 `cli.dart` 抽出，供 `lib/src/commands/` 下各命令模块复用同一套前置
/// （宿主绑定只装一次、数据库开关成对）。
library;

import 'dart:async';
import 'dart:io';

import 'package:fushi_audio/fushi_audio_core.dart'
    show materializeLegacyAudioRoots;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_host_bindings.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/foundation/managed_file_keeper.dart';
import 'package:fushi_engine/media/library_enrichment/library_enrichment.dart';
import 'package:fushi_engine/media/torrent/bt_site_legacy_migration.dart';
import 'package:fushi_engine/media/music/library/music_library_projection.dart';
import 'package:fushi_engine/media/video/library/video_library_projection.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_page_update.dart';
import 'package:fushi_engine/utils/net/app_proxy.dart';
import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_server/src/backup/server_backup.dart'
    show serverLibraryReplacedAt;
import 'package:fushi_server/src/backup/server_restore_swap.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/host_bindings.dart';
import 'package:fushi_server/src/self_update/server_update_recovery.dart';
import 'package:fushi_server/src/server_data_lock.dart';
import 'package:fushi_server/src/server_database_host_context.dart';
import 'package:fushi_server/src/server_host_steps.dart';
import 'package:fushi_server/src/server_identity.dart';
import 'package:fushi_server/src/server_log.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_server/src/server_prefs.dart';
import 'package:path/path.dart' as p;

/// 无头服务端的库不归存储只读门（`fushi_storage_write_access` 账本登记）：「数据已迁移到
/// 新版、旧版只读」只存在于老包的 app 里，服务端没有这种状态。
const StorageWriteAccess _serverAccess = StorageWriteAccess.exempt(
  '无头服务端没有迁移只读态',
);

class ServerRuntime {
  ServerRuntime({
    required this.config,
    required this.configFile,
    required this.paths,
    required this.log,
    required this.db,
    required this.prefs,
    required this.identity,
    required this.dataLock,
  }) : enrichment = createLibraryEnrichmentWorker(db, workerId: 'server'),
       managedFiles = ManagedFileKeeper(
         db,
         areas: kServerStorageAreas.managedAreas,
         replacedLibraryAt: () => serverLibraryReplacedAt(paths.dataDir),
       );

  final ServerConfig config;
  final File configFile;
  final ServerPaths paths;
  final ServerLog log;
  final FushiDatabase db;
  final ServerPrefs prefs;
  final ServerIdentity identity;

  /// 入库后增强队列的 worker（设计 §3.4：服务端在 runtime 起，不在扫描循环里内联抽封面）。
  ///
  /// 建好不自动跑：`serve` 起动它常驻消费；一次性的 `scan` 起动它并在退出前 [LibraryEnrichmentWorker.drain]
  /// 把本轮入列的增强做完；其余离线命令（`status` / `pair` …）不碰它。[dispose] 先停它再关库。
  final LibraryEnrichmentWorker enrichment;

  /// 受管文件账本的跟随者 + 唯一回收器（第 3 批 D3，设计 §3.2）：引用数归零的封面 / 书
  /// 目录 / 字幕副本由它删。建好不自动跑：`serve` 起动它常驻；一次性的 `scan` 起动它并在
  /// 退出前跑完一轮（排空本轮入库时入队的路径值、回收待删）。[dispose] 先停它再关库。
  final ManagedFileKeeper managedFiles;

  /// 数据目录排他锁（见 server_data_lock.dart）；数据库关掉之后才放。
  final ServerDataLock dataLock;

  Future<void> dispose() async {
    try {
      await enrichment.stop();
      await managedFiles.stop();
      // 书库行读缓存（互联 host 清单在用）随库连接撤掉：停表级监听、关流。
      VideoLibraryProjection.release(db);
      MusicLibraryProjection.release(db);
      await db.close();
      await log.close();
    } finally {
      await dataLock.release();
    }
  }
}

/// 打开配置 / 数据目录 / 数据库 / 宿主装配，跑完 [body] 后统一释放。
///
/// 离线命令（`scan` / `status` / `import` …）与 `serve` 的共同前置：找不到配置 → 66，
/// 配置解析失败 → 65；数据目录被另一个 fushi_server 进程占着（serve 或别的离线命令）
/// → 75；数据目录锁不了（文件系统不支持锁 / 没权限）→ 69；缺 admin_token 时补一个写回配置。
///
/// 前置失败经 [io] 的统一出口（`--json` 时 stdout 也有 `{"ok":false,…}`）。
///
/// [serve] 标明调用方是 `serve`（锁文件里记成 serve，被拒的离线命令据此提示改用
/// `ctl`）；[command] 是写进锁文件的命令摘要。
///
/// 拿到锁后、碰数据库之前先做远程更新的启动收尾（[recoverSelfUpdate]，见
/// `server_update_recovery.dart`）：换包中断、正在跑的是没换完的新版时以
/// [kExitSelfUpdated] 退出，不让它把库迁移到旧版打不开的 schema。
Future<ExitCode> withServerRuntime(
  File configFile,
  bool verbose,
  Future<ExitCode> Function(ServerRuntime rt) body, {
  required CommandIo io,
  bool serve = false,
  String? command,
  Future<ServerUpdateRecovery> Function(EngineLogSink log) recoverSelfUpdate =
      _recoverRunningBundle,
}) async {
  if (!await configFile.exists()) {
    return io.fail(
      kExitNoInput,
      tr(
        '找不到配置文件 ${configFile.path}；先跑 fushi_server init',
        'Config file not found: ${configFile.path}; run fushi_server init first',
      ),
    );
  }
  ServerConfig config;
  try {
    config = await ServerConfig.load(configFile);
  } on FormatException catch (e) {
    return io.fail(
      kExitDataError,
      tr(
        '配置文件解析失败: ${e.message}',
        'Failed to parse the config file: ${e.message}',
      ),
    );
  }
  // 先拿数据目录锁再碰任何东西（配置回写、迁移、偏好补写都是写）：两个进程同开
  // 一份库没有任何协调，迁移撞上 serve 的写事务就是损坏 / SQLITE_BUSY。
  final ServerDataLock dataLock;
  try {
    dataLock = await ServerDataLock.acquire(
      config.dataDir,
      mode: serve ? 'serve' : 'offline',
      command: command,
    );
  } on ServerDataLockedException catch (e) {
    return io.fail(
      kExitConflict,
      serve
          ? tr(
              'serve 拒绝启动：${e.describe()}',
              'serve refuses to start: ${e.describe()}',
            )
          : e.describe(),
    );
  } on ServerDataLockUnavailableException catch (e) {
    return io.fail(kExitUnavailable, e.describe());
  }
  ServerLog? log;
  try {
    // 日志先于启动收尾打开：收尾的留痕（还原了中断的换包、旧文件没删掉）要进
    // 日志文件与 WebUI 日志页（ServerLog.recent），不能只落 stderr。建目录 / 开
    // 日志文件不碰数据库。
    final ServerPaths paths = ServerPaths(config.dataDir);
    // 上次还原换到一半：先挪回原样。要在建目录、开库之前，否则会在空出来的位置上建出新的空库。
    final bool restoreRolledBack;
    try {
      restoreRolledBack = await recoverInterruptedServerRestore(config.dataDir);
    } on FileSystemException catch (e) {
      await dataLock.release();
      return io.fail(
        kExitFailure,
        tr(
          '上次还原备份中断，没能把数据目录挪回原样：$e',
          'A previous backup restore was interrupted and the data directory could not be put back: $e',
        ),
      );
    }
    await paths.ensureLayout();
    final ServerLog opened = log = ServerLog(
      file: File(p.join(paths.logs.path, 'fushi_server.log')),
      verbose: verbose,
    );
    await opened.open();
    if (restoreRolledBack) {
      opened.info(
        tr(
          '上次还原备份中断，已恢复还原之前的数据；需要的话重新运行 backup restore',
          'The previous backup restore was interrupted; the data from before it was put back. Run backup restore again if you still want it',
        ),
      );
    }
    if (await recoverSelfUpdate(opened) ==
        ServerUpdateRecovery.restartRequired) {
      opened.info(
        tr(
          '上次远程更新换包中断，已还原旧版文件；以退出码 $kExitSelfUpdated 退出，'
              '由服务管理器拉起旧版（数据库未改动）',
          'The previous remote update was interrupted mid-swap and the old '
              'files were restored; exiting with code $kExitSelfUpdated so the '
              'service manager starts the old build (database untouched)',
        ),
      );
      await opened.close();
      await dataLock.release();
      return kExitSelfUpdated;
    }
    return await _withLockedRuntime(
      configFile,
      config,
      dataLock,
      paths,
      opened,
      body,
    );
  } catch (_) {
    // 运行时还没建起来（dispose 管不到锁与日志）时出错：这里放；建起来之后
    // dispose 放，release / close 都幂等。
    await log?.close();
    await dataLock.release();
    rethrow;
  }
}

/// [withServerRuntime] 的缺省启动收尾：正在运行的发布包。
Future<ServerUpdateRecovery> _recoverRunningBundle(EngineLogSink log) =>
    recoverServerSelfUpdate(log: log);

Future<ExitCode> _withLockedRuntime(
  File configFile,
  ServerConfig config,
  ServerDataLock dataLock,
  ServerPaths paths,
  ServerLog log,
  Future<ExitCode> Function(ServerRuntime rt) body,
) async {
  if (config.adminToken == null) {
    config = config.copyWith(adminToken: FushiSyncServer.generateToken());
    await config.save(configFile);
  }
  final EngineHostBindings engineBindings = installServerHostBindings(
    config: config,
    paths: paths,
    log: log,
  );
  try {
    return await _withInstalledRuntime(
      configFile,
      config,
      dataLock,
      paths,
      log,
      body,
    );
  } finally {
    // 这一次运行的引擎装配随运行结束卸下（日志此时已由 runtime.dispose 关掉，
    // 之后的引擎日志回到 stderr）；同一进程里的下一次运行装它自己的。
    uninstallEngine(engineBindings);
  }
}

Future<ExitCode> _withInstalledRuntime(
  File configFile,
  ServerConfig config,
  ServerDataLock dataLock,
  ServerPaths paths,
  ServerLog log,
  Future<ExitCode> Function(ServerRuntime rt) body,
) async {
  // 与 app 侧 `AppModel.initialise()` 对偶：`createAppHttpClient()` 的 auto 模式
  // 要读这份缓存，不 prime 的话服务端只认 HTTP(S)_PROXY 环境变量，系统代理设置
  // 一律看不见（装在有桌面环境的 Linux / macOS 上就会莫名其妙地直连）。
  // 无头机器上解析不出系统代理是正常情况：`primeAppProxy` 约定失败即空 map、
  // 绝不抛，等价于此前的直连行为。
  await primeAppProxy();
  final String? ffmpegProblem = await validateFfmpeg(config);
  if (ffmpegProblem != null) log.info(ffmpegProblem);
  // 第 3 批 D2：库里的路径列存逻辑路径，运行期经引擎根注册表解析（与 v183 迁移同一张根表）。
  rootRegistry.registerRoots(serverStorageRoots(paths));
  final FushiDatabase db = FushiDatabase.open(
    paths.support.path,
    access: _serverAccess,
    hostContext: serverDatabaseHostContext(paths),
  );
  // v183 宿主文件步骤：开库（升级）之后、任何服务读写文件之前（设计 §2.5）。
  await runServerHostSteps(db, paths, config);
  // 上一个进程硬退出留下的 `running` 刮削 run 收成中断，先于本进程任何刮削批次
  // （与 app 主进程 initialise 对偶；F8：不再挂在开库的 beforeOpen 里）。
  await db.interruptStaleVideoSourceScrapeRuns();
  // `fushi-src://<来源>/<rel>` 按来源表解析，跟着来源表变化（第 3 批 D2）。
  final DatabaseRootsBinding sourceRoots = await bindDatabaseDefinedRoots(db);
  // 只有 audioRoot 的旧目录模式有声书行落成文件列表（与 app 启动对偶；幂等）。
  // 要在来源根绑定之后（落表要把目录解析成本机路径）。服务端没有界面可挡，等它做完再起服务：host 清单 / 内容版本只认存下来的列表。
  await materializeLegacyAudioRoots(db);
  // 上次就地更新漫画卷时断在半路的有声内容接着换到新页号（与 app 启动对偶，BUG-6339）；
  // 要在来源根绑定之后、任何扫描之前。
  await MangaAudioPageUpdates.settleAll(db);
  final ServerPrefs prefs = await ServerPrefs.open(db);
  await settleServerLegacyBuiltinBtSites(db, prefs);
  final ServerIdentity identity = await ServerIdentity.loadOrCreate(prefs);
  final ServerRuntime rt = ServerRuntime(
    config: config,
    configFile: configFile,
    paths: paths,
    log: log,
    db: db,
    prefs: prefs,
    identity: identity,
    dataLock: dataLock,
  );
  try {
    return await body(rt);
  } finally {
    await sourceRoots.cancel();
    await rt.dispose();
  }
}

/// 旧内置 BT 站（#2563 删除；服务端旧版只有 Nyaa / apibay / Knaben 三个资源索引器，
/// 没有发现源）→ 用户 BT 站的一次性升级迁移，与 app 同一个引擎函数。
///
/// 老服务端的判据：设备身份（`sync_device_id`）已经存在——首次启动由
/// [ServerIdentity.loadOrCreate] 写下，所以必须在它之前调；外加旧启停偏好与订阅 /
/// 任务里引用旧内置 provider id 的数据（见 `runLegacyBuiltinBtSitesMigration`）。
/// 失败只记日志、不挡启动（标记没写，下次启动重试）。
Future<void> settleServerLegacyBuiltinBtSites(
  FushiDatabase db,
  ServerPrefs prefs,
) async {
  try {
    final String? deviceId = await prefs.getRaw(ServerIdentity.kDeviceIdKey);
    final BtSitesLegacyMigrationOutcome outcome =
        await runLegacyBuiltinBtSitesMigration(
          prefs,
          existingInstall: deviceId != null && deviceId.isNotEmpty,
          usage: await scanLegacyBtSourceUsage(db),
          hostHadDiscoverySources: false,
          onDecodeError: (Object e, StackTrace st) =>
              engineLog.log('ServerRuntime.legacyBtSites.decode', e, st),
        );
    if (outcome == BtSitesLegacyMigrationOutcome.migrated) {
      engineLog.logDiagnostic(
        'ServerRuntime',
        'migrated the former built-in BT sites into resource_bt_sites',
      );
    }
  } on Object catch (e, st) {
    engineLog.log('ServerRuntime.legacyBtSites', e, st);
  }
}
