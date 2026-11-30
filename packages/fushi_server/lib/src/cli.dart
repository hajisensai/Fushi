/// `fushi_server` 命令行。
///
/// ```
/// fushi_server init   [--config fushi_server.yaml] [--data-dir data]
/// fushi_server serve  [--config …] [--no-scan] [--verbose]
/// fushi_server scan   [--config …]
/// fushi_server status [--config …]
/// fushi_server pair   ls | revoke <peerId>            [--config …]
/// fushi_server admin  reset-token                     [--config …]
/// fushi_server admin  reset-tls                       [--config …]
/// fushi_server models pull|status --language ja        [--config …]
/// fushi_server models pull moss [--moss-backend auto|cuda|vulkan|cpu]
/// fushi_server transcribe <audio> --language ja [--out x.srt] [--config …]
/// fushi_server ctl <action> …   （经 admin API 操作运行中的 serve，见 ctl_commands.dart）
/// ```
library;

import 'dart:async';
import 'dart:io';

import 'package:args/args.dart';
import 'package:fushi_asr_core/asr_core.dart' as asr;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/metadata/video_library_scrape_sweep.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/moss_provisioning.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_recognizer_factory.dart'
    show MossBackendPreference;
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/interconnect_host_runtime.dart'
    show revokeInterconnectPairedPeer;
import 'package:fushi_engine/sync/interconnect_owner_devices.dart';
import 'package:fushi_engine/sync/tls/fushi_tls_identity.dart';
import 'package:fushi_engine/asr/asr_host_job_runner.dart'
    show asrAudioProfileForJob, parseAsrAudioProfile;
import 'package:fushi_server/src/self_update/server_self_updater.dart';
import 'package:fushi_server/src/config/server_ai_config.dart';
import 'package:fushi_server/src/admin/admin_api.dart';
import 'package:fushi_server/src/admin/admin_context.dart';
import 'package:fushi_server/src/admin/admin_server.dart';
import 'package:fushi_server/src/backup/server_backup.dart'
    show kServerFreeBytesOverrideEnv, serverFreeBytesOverride;
import 'package:fushi_server/src/backup/server_backup_scheduler.dart';
import 'package:fushi_server/src/commands/cli_module.dart';
import 'package:fushi_server/src/commands/cli_modules.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/ctl/ctl_commands.dart';
import 'package:fushi_server/src/headless_host.dart';
import 'package:fushi_server/src/host_bindings.dart';
import 'package:fushi_server/src/json_stdout_isolation.dart';
import 'package:fushi_server/src/library_scanner.dart';
import 'package:fushi_server/src/server_language.dart';
import 'package:fushi_server/src/server_runtime.dart';
import 'package:fushi_server/src/video_scrape_host.dart';
import 'package:fushi_srs/fushi_srs.dart' show FfiFsrsEngine;
import 'package:path/path.dart' as p;

const String kDefaultConfigFileName = 'fushi_server.yaml';

/// 显式给出的三态布尔 flag：没给返回 null（由配置决定，不把 CLI 默认值当成用户意图）。
bool? _explicitFlag(ArgResults results, String name) =>
    results.wasParsed(name) ? results[name] as bool : null;

ArgParser _buildParser() {
  final ArgParser parser = ArgParser()
    ..addOption(
      'config',
      abbr: 'c',
      help: tr('配置文件路径', 'Config file path'),
      defaultsTo: kDefaultConfigFileName,
    )
    ..addFlag(
      'verbose',
      abbr: 'v',
      negatable: false,
      help: tr('调试日志', 'Debug logging'),
    )
    ..addFlag('help', abbr: 'h', negatable: false);
  parser.addCommand('init')
    ..addOption(
      'data-dir',
      help: tr(
        '数据目录（默认配置文件旁的 data/）',
        'Data directory (default: data/ next to the config file)',
      ),
    )
    ..addOption(
      'port',
      help: tr('监听端口', 'Listen port'),
      defaultsTo: '${ServerConfig.defaultPort}',
    )
    ..addOption(
      'device-name',
      help: tr('广播给对端的设备名', 'Device name shown to peers'),
    )
    ..addOption(
      'language',
      help: tr('服务端界面语言（WebUI 与命令行）', 'Server language (WebUI and CLI)'),
      allowed: ServerConfig.supportedLanguages,
    );
  parser.addCommand('serve')
    ..addFlag(
      'scan',
      help: tr('启动后扫描一次库', 'Scan the libraries once after starting'),
      defaultsTo: true,
    )
    ..addFlag(
      'prune',
      help: tr(
        '扫描后回收「文件已消失」的条目（--no-prune 关闭，对本进程所有扫描生效；缺省读配置 scan_prune）',
        'Remove items whose files are gone after scans (--no-prune turns it off for every scan in this process; default: scan_prune in the config)',
      ),
      negatable: true,
    );
  parser.addCommand('scan')
    ..addFlag(
      'prune',
      help: tr(
        '回收「文件已消失」的条目（--no-prune 关闭；缺省读配置 scan_prune）',
        'Remove items whose files are gone (--no-prune turns it off; default: scan_prune in the config)',
      ),
      negatable: true,
    )
    ..addFlag(
      'scrape',
      help: tr(
        '扫描后补刮从未识别过的视频作品（--no-scrape 关闭；缺省读配置 scan_scrape）',
        'Fetch metadata for videos never identified, after the scan (--no-scrape turns it off; default: scan_scrape in the config)',
      ),
      negatable: true,
    );
  parser.addCommand('status');
  parser.addCommand('pair');
  parser.addCommand('admin');
  parser.addCommand('models')
    ..addOption(
      'language',
      abbr: 'l',
      help: tr(
        'ASR 语言 tag（ja / en / zh …）',
        'ASR language tag (ja / en / zh …)',
      ),
    )
    ..addOption('model', abbr: 'm', help: _modelOptionHelp)
    ..addOption(
      'profile',
      help: tr(
        '素材档位：cleanSpeech（有声书，默认）| mixedAudio（视频；同一语言可能是另一个模型包）',
        'Audio profile: cleanSpeech (audiobooks, default) | mixedAudio (video; may be a different model pack for the same language)',
      ),
      allowed: <String>['cleanSpeech', 'mixedAudio'],
    )
    ..addOption(
      'moss-backend',
      help: tr(
        'models pull moss / status：MOSS 的 audio.cpp 后端',
        'models pull moss / status: audio.cpp backend for MOSS',
      ),
      allowed: <String>[
        for (final MossBackendPreference b in MossBackendPreference.values)
          b.name,
      ],
      defaultsTo: 'auto',
    );
  parser.addCommand('transcribe')
    ..addOption(
      'language',
      abbr: 'l',
      help: tr('ASR 语言 tag', 'ASR language tag'),
      defaultsTo: 'ja',
    )
    ..addOption('model', abbr: 'm', help: _modelOptionHelp)
    ..addOption(
      'profile',
      help: tr(
        '素材档位：cleanSpeech | mixedAudio；缺省按扩展名（视频 → mixedAudio）',
        'Audio profile: cleanSpeech | mixedAudio; default by file extension (video → mixedAudio)',
      ),
      allowed: <String>['cleanSpeech', 'mixedAudio'],
    )
    ..addOption(
      'out',
      abbr: 'o',
      help: tr(
        '输出 .srt 路径（默认与音频同名）',
        'Output .srt path (default: same name as the audio)',
      ),
    )
    ..addFlag('cpu', negatable: false, help: tr('只用 CPU', 'CPU only'));
  parser.addCommand('ctl', buildCtlParser());
  for (final CliModule module in kCliModules) {
    module.register(parser);
  }
  return parser;
}

void _usage(ArgParser parser) {
  stdout.writeln('fushi_server <command> [options]\n');
  stdout.writeln(
    'commands: init | serve | scan | status | pair ls|revoke <peerId> | '
    'admin reset-token|reset-tls | models pull|status -l <lang> [--profile mixedAudio] | models pull moss [--moss-backend …] | transcribe <audio> -l <lang> [--profile …] | '
    'ctl <action>\n',
  );
  stdout.writeln(parser.usage);
  stdout.writeln('\n$kCtlUsage');
  for (final CliModule module in kCliModules) {
    stdout.writeln('\n${module.usage}');
  }
}

Future<int> runFushiServerCli(List<String> args) async {
  // 写备份 / 更新前快照之前的空间检查用 fushi_fsrs 的平台实现（与 app 同一份；第五期）。
  registerVolumeFreeBytes(
    FfiFsrsEngine.volumeFreeBytes,
    volumeId: FfiFsrsEngine.volumeId,
  );
  final int? forcedFree = serverFreeBytesOverride();
  if (forcedFree != null) {
    stderr.writeln(
      'warning: $kServerFreeBytesOverrideEnv=$forcedFree is set (test only): '
      'backups see $forcedFree bytes free on every volume',
    );
  }
  // 帮助文案建 parser 时就按语言出，所以先定语言（只读配置里的 language 一行）。
  serverLanguage = resolveServerLanguage(
    args,
    defaultConfigFileName: kDefaultConfigFileName,
  );
  final ArgParser parser = _buildParser();
  final ArgResults results;
  try {
    results = parser.parse(args);
  } on FormatException catch (e) {
    stderr.writeln(e.message);
    _usage(parser);
    return 64;
  }
  final ArgResults? command = results.command;
  final bool helpRequested = results['help'] as bool;
  if (helpRequested || command == null) {
    _usage(parser);
    // 退出码看的是**用户要什么**，不是有没有 command：显式 `--help` 是成功路径
    // （CLI 惯例，且 release-server.yml 的构建冒烟就是在 `set -e` 下跑
    // `fushi_server --help`——旧写法让裸 `--help` 因 command == null 返回 64，
    // 整个 linux job 固定红）。什么都不给才是用法错误（64 = EX_USAGE）。
    return helpRequested ? 0 : 64;
  }
  final File configFile = File(p.absolute(results['config'] as String));
  final bool verbose = results['verbose'] as bool;
  final String label = _commandLabel(command);
  // --json：stdout 只留给最终 JSON，后台 isolate / 原生库的打印整体改道 stderr。
  if (commandChainWantsJson(command)) {
    return runWithJsonStdoutIsolation(
      () => _dispatch(parser, command, configFile, verbose, label),
    );
  }
  return _dispatch(parser, command, configFile, verbose, label);
}

/// 命令链摘要（`audiobook align`），写进数据目录锁文件。
String _commandLabel(ArgResults command) {
  final List<String> names = <String>[];
  ArgResults? level = command;
  while (level != null) {
    final String? name = level.name;
    if (name != null) names.add(name);
    level = level.command;
  }
  return names.join(' ');
}

Future<int> _dispatch(
  ArgParser parser,
  ArgResults command,
  File configFile,
  bool verbose,
  String label,
) async {
  switch (command.name) {
    case 'init':
      return _init(configFile, command);
    case 'serve':
      return withServerRuntime(
        configFile,
        verbose,
        (ServerRuntime rt) => _serve(
          rt,
          scan: command['scan'] as bool,
          prune: _explicitFlag(command, 'prune'),
        ),
        serve: true,
        command: label,
      );
    case 'scan':
      return withServerRuntime(
        configFile,
        verbose,
        (ServerRuntime rt) => _scan(
          rt,
          prune: _explicitFlag(command, 'prune'),
          scrape: _explicitFlag(command, 'scrape'),
        ),
        command: label,
      );
    case 'status':
      return withServerRuntime(configFile, verbose, _status, command: label);
    case 'pair':
      return withServerRuntime(
        configFile,
        verbose,
        (ServerRuntime rt) => _pair(rt, command.rest),
        command: label,
      );
    case 'admin':
      return withServerRuntime(
        configFile,
        verbose,
        (ServerRuntime rt) => _admin(rt, command.rest),
        command: label,
      );
    case 'models':
      return withServerRuntime(
        configFile,
        verbose,
        (ServerRuntime rt) => _models(rt, command),
        command: label,
      );
    case 'transcribe':
      return withServerRuntime(
        configFile,
        verbose,
        (ServerRuntime rt) => _transcribe(rt, command),
        command: label,
      );
    case 'ctl':
      // 不走 _withRuntime：ctl 只发 HTTP，不开数据库、不装 host 绑定（serve 正占着它们）。
      return runCtl(configFile, command);
  }
  for (final CliModule module in kCliModules) {
    if (module.commands.contains(command.name)) {
      return module.run(
        command.name!,
        command,
        CliContext(
          configFile: configFile,
          verbose: verbose,
          commandLabel: label,
        ),
      );
    }
  }
  _usage(parser);
  return 64;
}

Future<int> _init(File configFile, ArgResults command) async {
  if (await configFile.exists()) {
    stderr.writeln(
      tr(
        '已存在: ${configFile.path}（不覆盖）',
        'Already exists: ${configFile.path} (not overwritten)',
      ),
    );
    return 1;
  }
  final String dataDir =
      command['data-dir'] as String? ?? p.join(configFile.parent.path, 'data');
  ServerConfig config = ServerConfig.defaults(dataDir: p.absolute(dataDir));
  config = config.copyWith(
    port: int.tryParse(command['port'] as String) ?? ServerConfig.defaultPort,
    deviceName: command['device-name'] as String? ?? config.deviceName,
    language: command['language'] as String? ?? serverLanguage,
    adminToken: FushiSyncServer.generateToken(),
  );
  await config.save(configFile);
  serverLanguage = config.language;
  stdout.writeln(tr('已写入 ${configFile.path}', 'Wrote ${configFile.path}'));
  stdout.writeln('data_dir: ${config.dataDir}');
  stdout.writeln(
    tr(
      'admin_token: ${config.adminToken}（WebUI / admin API 凭据，别泄露）',
      'admin_token: ${config.adminToken} (WebUI / admin API credential; keep it secret)',
    ),
  );
  stdout.writeln(
    tr(
      '下一步：编辑 libraries[] 填扫描目录，然后 fushi_server serve',
      'Next: add library folders to libraries[], then run fushi_server serve',
    ),
  );
  return 0;
}

Future<int> _serve(ServerRuntime rt, {required bool scan, bool? prune}) async {
  final HeadlessHost host = HeadlessHost(
    config: rt.config,
    paths: rt.paths,
    db: rt.db,
    prefs: rt.prefs,
    identity: rt.identity,
  );
  try {
    await host.start();
  } on SyncServerPortInUseException catch (e) {
    stderr.writeln(tr('端口被占用: $e', 'Port in use: $e'));
    return 75;
  }
  stdout.writeln(
    '${tr('fushi_server 已启动', 'fushi_server started')}: '
    '${rt.config.bind}:${host.port} '
    '${rt.config.tls ? '(https, fingerprint ${host.hostFingerprint})' : '(http)'}',
  );
  if (host.tlsCertificateChromeRejected) {
    stderr.writeln(
      tr(
        '警告：本机 TLS 证书是旧版格式，Chrome 会以 ERR_CERT_INVALID 拒绝打开 WebUI。'
            '停服后运行 `fushi_server admin reset-tls` 重签（已配对设备随后需要重新配对）。',
        "Warning: this server's TLS certificate uses the old format; Chrome rejects the WebUI with ERR_CERT_INVALID. "
            'Stop the server and run `fushi_server admin reset-tls` to reissue it (paired devices must pair again afterwards).',
      ),
    );
  }
  stdout.writeln(
    tr(
      '设备名: ${rt.config.deviceName}   设备 id: ${rt.identity.deviceId}',
      'Device name: ${rt.config.deviceName}   device id: ${rt.identity.deviceId}',
    ),
  );
  stdout.writeln(
    tr(
      '配对：在 Fushi 里添加互联设备，输入本机地址；PIN 会打印在这里。',
      'Pairing: in Fushi, add an interconnect device and enter this server\'s address; the PIN is printed here.',
    ),
  );
  final AdminContext adminCtx = AdminContext(
    config: rt.config,
    configFile: rt.configFile,
    paths: rt.paths,
    log: rt.log,
    db: rt.db,
    identity: rt.identity,
    host: host,
    startedAt: DateTime.now(),
    pruneOverride: prune,
  );
  // 远端 AI 助手（feature `agent`）的工具集 = 服务端描述的 admin 操作，进程内调这一份
  // admin API（与 WebUI 同一份，不依赖 admin 端口开没开）。
  final AdminApi adminApi = AdminApi(adminCtx);
  host.adminDispatch = adminApi.handle;
  // 自动整机备份（D14）与远程更新前备份（D16）：与 WebUI 的手动备份共用 adminCtx.backups 这一把作业锁。
  final ServerBackupScheduler backupScheduler = ServerBackupScheduler(
    adminCtx.backups,
  );
  await backupScheduler.start();
  host.beforeSelfUpdateInstall = () async {
    await adminCtx.backups.runPreUpdate();
  };
  AdminServer? admin;
  if (rt.config.adminPort > 0) {
    admin = AdminServer(
      ctx: adminCtx,
      token: rt.config.adminToken!,
      securityContext: host.securityContext,
      api: adminApi,
    );
    try {
      await admin.start();
      // 锁文件补上 WebUI 地址：被拒的离线命令据此提示「改用 ctl」该连哪。
      await rt.dataLock.update(
        admin:
            '${rt.config.tls ? 'https' : 'http'}://'
            '${rt.config.adminBind == '0.0.0.0' ? '127.0.0.1' : rt.config.adminBind}:${admin.port}',
      );
      stdout.writeln(
        'WebUI: ${rt.config.tls ? 'https' : 'http'}://'
        '${rt.config.adminBind == '0.0.0.0' ? tr('<本机地址>', '<this host>') : rt.config.adminBind}:${admin.port}/ '
        '${tr('（admin_token 在配置文件里）', '(admin_token is in the config file)')}',
      );
    } on SocketException catch (e) {
      stderr.writeln(
        tr(
          'WebUI 端口 ${rt.config.adminPort} 起不来: ${e.message}',
          'WebUI port ${rt.config.adminPort} failed to start: ${e.message}',
        ),
      );
      admin = null;
    }
  }
  if (scan && rt.config.libraries.isNotEmpty) {
    unawaited(_scanInBackground(adminCtx));
  }
  final Completer<void> stop = Completer<void>();
  void onSignal(ProcessSignal s) {
    if (!stop.isCompleted) stop.complete();
  }

  final StreamSubscription<ProcessSignal> sigint = ProcessSignal.sigint
      .watch()
      .listen(onSignal);
  StreamSubscription<ProcessSignal>? sigterm;
  if (!Platform.isWindows) {
    sigterm = ProcessSignal.sigterm.watch().listen(onSignal);
  }
  bool selfUpdated = false;
  await Future.any(<Future<void>>[
    stop.future,
    host.selfUpdateInstalled.then((_) => selfUpdated = true),
  ]);
  stdout.writeln(
    selfUpdated
        ? tr(
            '已装好新版服务端，正在停止以便服务管理器重启…',
            'New server version installed; stopping so the service manager restarts it…',
          )
        : tr('正在停止…', 'Stopping…'),
  );
  await sigint.cancel();
  await sigterm?.cancel();
  await admin?.stop();
  // 备份写到一半不关库：等它写完（再按一次 Ctrl+C 可强停，下次启动按中断清理）。
  if (adminCtx.backups.running != null) {
    stdout.writeln(
      tr(
        '等正在写的备份 ${adminCtx.backups.running} 写完…',
        'Waiting for the backup in progress (${adminCtx.backups.running}) to finish…',
      ),
    );
  }
  await backupScheduler.stop();
  await host.stop();
  // 远程更新装完：专用的非零退出码（不是冲突的 75）让 systemd（Restart=on-failure）/
  // 服务管理器拉起新版。
  return selfUpdated ? kExitSelfUpdated : 0;
}

Future<void> _scanInBackground(AdminContext ctx) async {
  try {
    final ScanSummary summary = await ctx.scanLibraries();
    stdout.writeln(tr('库扫描完成: $summary', 'Library scan done: $summary'));
  } catch (e, stack) {
    ctx.log.log('serve.scan', e, stack);
  }
}

Future<int> _scan(ServerRuntime rt, {bool? prune, bool? scrape}) async {
  if (rt.config.libraries.isEmpty) {
    stderr.writeln(
      tr(
        '配置里没有 libraries[]，无事可扫。',
        'No libraries[] in the config; nothing to scan.',
      ),
    );
    return 0;
  }
  final ScanSummary summary = await LibraryScanner(
    db: rt.db,
    subtitleLanguage: rt.config.subtitleLanguage,
    pruneMissing: prune ?? rt.config.scanPrune,
    organizer: serverLibraryOrganizer(rt.db, rt.config.ai),
  ).scanAll(rt.config.libraries);
  stdout.writeln(tr('库扫描完成: $summary', 'Library scan done: $summary'));
  for (final String err in summary.errors) {
    stdout.writeln('  ! $err');
  }
  final bool hasVideoRoot = rt.config.libraries.any(
    (LibraryRootConfig l) => l.kind == 'video',
  );
  if (hasVideoRoot && (scrape ?? rt.config.scanScrape)) {
    // 一次性命令：同步等补刮跑完再退出（只刮从未识别过的作品，见 video_scrape_host.dart）。
    final ServerVideoScrape videoScrape = ServerVideoScrape(
      db: rt.db,
      prefs: rt.prefs,
      config: () => rt.config.copyWith(scanScrape: true),
    );
    try {
      stdout.writeln(
        tr(
          '刮削中（只补刮从未识别过的作品）…',
          'Fetching metadata (only for titles never identified)…',
        ),
      );
      final VideoScrapeSweepRound round = await videoScrape.sweep();
      final Map<String, Object?> st = videoScrape.status();
      // 按这一轮自己的结果报：批次出错 / 被取消不说「刮削完成」。
      final String outcome = switch (round.status) {
        VideoScrapeSweepStatus.completed =>
          '${tr('刮削完成', 'Metadata done')}: ${st['lastReport']}',
        VideoScrapeSweepStatus.nothingToDo =>
          '${tr('刮削完成', 'Metadata done')}: '
              '${tr('没有需要刮削的作品', 'nothing to fetch')}',
        VideoScrapeSweepStatus.failed =>
          '${tr('刮削失败', 'Metadata fetch failed')}: ${round.error}',
        VideoScrapeSweepStatus.cancelled => tr(
          '刮削被取消',
          'Metadata fetch cancelled',
        ),
        VideoScrapeSweepStatus.disabled || VideoScrapeSweepStatus.deferred =>
          tr('刮削没有运行', 'Metadata fetch did not run'),
      };
      stdout.writeln(
        '$outcome'
        '${st['tmdbAvailable'] == true ? '' : tr('（未配置 tmdb_api_key，TMDB 不可用）', ' (no tmdb_api_key set; TMDB unavailable)')}',
      );
      final int pending = await videoScrape.pendingCount();
      if (pending > 0) {
        stdout.writeln(
          tr(
            '  待人工指定身份: $pending 部（可在客户端经互联手动指定）',
            '  Need a manual pick: $pending titles (pick them in the app over interconnect)',
          ),
        );
      }
    } finally {
      videoScrape.close();
    }
  }
  return summary.errors.isEmpty ? 0 : 1;
}

Future<int> _status(ServerRuntime rt) async {
  final List<FushiPairedPeerRow> peers = await rt.db.getPairedPeers();
  final int videos = (await rt.db.allVideoBooks()).length;
  stdout.writeln('config:      ${rt.configFile.path}');
  stdout.writeln('data_dir:    ${rt.config.dataDir}');
  stdout.writeln(
    'listen:      ${rt.config.bind}:${rt.config.port} tls=${rt.config.tls}',
  );
  stdout.writeln(
    'device:      ${rt.config.deviceName} (${rt.identity.deviceId})',
  );
  stdout.writeln('libraries:   ${rt.config.libraries.length}');
  stdout.writeln('videos:      $videos');
  stdout.writeln('paired:      ${peers.length}');
  return 0;
}

Future<int> _pair(ServerRuntime rt, List<String> rest) async {
  final String sub = rest.isEmpty ? 'ls' : rest.first;
  switch (sub) {
    case 'ls':
      final List<FushiPairedPeerRow> peers = await rt.db.getPairedPeers();
      if (peers.isEmpty) {
        stdout.writeln(tr('（尚无已配对设备）', '(no paired devices yet)'));
        return 0;
      }
      final InterconnectOwnerDeviceStore ownerDevices =
          InterconnectOwnerDeviceStore(rt.db);
      final Set<String> owners = await ownerDevices.ownerDevicePeerIds();
      final Map<String, String> deviceKeys = await ownerDevices
          .deviceKeyFingerprints();
      for (final FushiPairedPeerRow peer in peers) {
        final String at = DateTime.fromMillisecondsSinceEpoch(
          peer.pairedAtMs,
        ).toIso8601String();
        final bool owner =
            owners.contains(peer.peerId) && deviceKeys.containsKey(peer.peerId);
        stdout.writeln(
          '${peer.peerId}  ${peer.deviceName ?? '-'}  '
          '${peer.lastSeenIp ?? '-'}  paired $at'
          '${owner ? tr('  [我的设备]', '  [my device]') : ''}',
        );
      }
      return 0;
    case 'revoke':
      if (rest.length < 2) {
        stderr.writeln(
          tr('用法: pair revoke <peerId>', 'Usage: pair revoke <peerId>'),
        );
        return 64;
      }
      // host 没在这个进程里跑：直接改库（在跑的那个进程下次读凭据时生效）。
      final bool revoked = await revokeInterconnectPairedPeer(rt.db, rest[1]);
      stdout.writeln(
        !revoked
            ? tr('没有这个对端', 'No such peer')
            : tr('已吊销 ${rest[1]}', 'Revoked ${rest[1]}'),
      );
      return revoked ? 0 : 1;
    default:
      stderr.writeln(
        tr(
          '用法: pair ls | pair revoke <peerId>',
          'Usage: pair ls | pair revoke <peerId>',
        ),
      );
      return 64;
  }
}

Future<int> _admin(ServerRuntime rt, List<String> rest) async {
  final String sub = rest.isEmpty ? '' : rest.first;
  switch (sub) {
    case 'reset-token':
      final ServerConfig next = rt.config.copyWith(
        adminToken: FushiSyncServer.generateToken(),
      );
      await next.save(rt.configFile);
      stdout.writeln(
        tr(
          '新的 admin_token: ${next.adminToken}',
          'New admin_token: ${next.adminToken}',
        ),
      );
      return 0;
    case 'reset-tls':
      // 数据目录锁由 withServerRuntime 持有：serve 在跑时这里拿不到锁（75），
      // 不会在运行中的进程脚下换掉证书。
      final FushiTlsIdentity identity = await FushiTlsIdentityStore(
        dataDir: rt.paths.syncData.path,
      ).regenerate();
      stdout.writeln(
        tr(
          '已重签 TLS 证书，新指纹: ${identity.fingerprintSha256}',
          'TLS certificate reissued, new fingerprint: ${identity.fingerprintSha256}',
        ),
      );
      stdout.writeln(
        tr(
          '已配对设备钉的是旧指纹，下次连接会被拒；请在这些设备上重新配对本机。',
          'Paired devices pin the old fingerprint and will refuse to connect; pair them with this server again.',
        ),
      );
      return 0;
    default:
      stderr.writeln(
        tr(
          '用法: admin reset-token | admin reset-tls',
          'Usage: admin reset-token | admin reset-tls',
        ),
      );
      return 64;
  }
}

String get _modelOptionHelp => tr(
  '模型包 id（缺省按语言取内置包）；可选包如 kitsune-p0.1b（CC BY-NC 4.0，非商用）',
  'Model pack id (default: the built-in pack for the language); optional packs such as kitsune-p0.1b (CC BY-NC 4.0, non-commercial)',
);

/// `--model <id>`：把选中的包排到注册表最前，让它接管所服务的语言。候选是当前
/// 注册表 + 不进默认注册表的可选包（`kAsrOptionalModelPacks`）。返回 false =
/// id 不认识（已报错）。
bool _applyModelArg(ArgResults command) {
  final String? id = command['model'] as String?;
  if (id == null || id.isEmpty) return true;
  final List<asr.AsrModelPack> candidates = <asr.AsrModelPack>[
    ...asr.asrModelRegistry.packs,
    ...asr.kAsrOptionalModelPacks,
  ];
  for (final asr.AsrModelPack pack in candidates) {
    if (pack.id != id) continue;
    asr.asrModelRegistry = asr.asrModelRegistry.mergedWith(
      asr.AsrModelRegistry(<asr.AsrModelPack>[pack]),
    );
    if (pack.license != null) {
      stderr.writeln(
        tr(
          '模型 ${pack.displayName} 的许可为 ${pack.license}',
          'Model ${pack.displayName} is licensed under ${pack.license}',
        ),
      );
    }
    return true;
  }
  stderr.writeln(
    '${tr('未知模型 "$id"；可用', 'Unknown model "$id"; available')}: '
    '${candidates.map((asr.AsrModelPack p) => p.id).toSet().join(', ')}',
  );
  return false;
}

asr.AsrLanguage? _languageArg(ArgResults command) {
  final String? tag = command['language'] as String?;
  final asr.AsrLanguage? language = asr.AsrLanguage.fromTag(tag);
  if (language == null) {
    stderr.writeln(
      '${tr('未知语言 "$tag"；可用', 'Unknown language "$tag"; available')}: '
      '${asr.AsrLanguage.registered.map((asr.AsrLanguage l) => l.tag).join(', ')}',
    );
  }
  return language;
}

Future<int> _models(ServerRuntime rt, ArgResults command) async {
  final String sub = command.rest.isEmpty ? 'status' : command.rest.first;
  if (!_applyModelArg(command)) return 64;
  final asr.AsrTranscriptionService service =
      createServerAsrTranscriptionService(
        audioProfile:
            parseAsrAudioProfile(command['profile'] as String? ?? '') ??
            asr.AsrAudioProfile.cleanSpeech,
      );
  final MossBackendPreference mossBackend = MossBackendPreference.values
      .firstWhere(
        (MossBackendPreference b) => b.name == command['moss-backend'],
      );
  if (sub == 'pull' &&
      command.rest.length > 1 &&
      command.rest[1].toLowerCase() == 'moss') {
    return _pullMoss(mossBackend);
  }
  if (sub == 'status') {
    for (final asr.AsrLanguage language in asr.AsrLanguage.registered) {
      final asr.AsrTranscribePlan plan = await service.plan(
        language: language,
        preference: asr.AsrAccelerationPreference.auto,
      );
      stdout.writeln(
        '${language.tag.padRight(4)} ${plan.modelReady ? 'ready  ' : 'missing'} '
        '${plan.variant.name} ${plan.expectedProvider.name} '
        '${plan.modelStatus.obtainedBytes}/${plan.modelStatus.totalBytes} bytes',
      );
    }
    stdout.writeln(
      _mossStatusLine(await mossProvisionStatus(backend: mossBackend)),
    );
    return 0;
  }
  if (sub == 'pull') {
    final asr.AsrLanguage? language = _languageArg(command);
    if (language == null) return 64;
    final asr.AsrTranscribePlan plan = await service.plan(
      language: language,
      preference: asr.AsrAccelerationPreference.auto,
    );
    if (plan.modelReady) {
      stdout.writeln(
        tr('${language.tag}: 模型已就绪', '${language.tag}: model ready'),
      );
      return 0;
    }
    String last = '';
    await for (final asr.ModelDownloadEvent e in service.downloadModel(
      language: language,
      variant: plan.variant,
    )) {
      final String line =
          '${e.fileName} ${e.receivedBytes}/${e.totalBytes}${e.done ? ' done' : ''}';
      if (line != last) {
        stdout.writeln(line);
        last = line;
      }
    }
    stdout.writeln(
      tr('${language.tag}: 下载完成', '${language.tag}: download complete'),
    );
    return 0;
  }
  stderr.writeln(
    '${tr('用法', 'Usage')}: '
    'models status | models pull --language <tag> [--profile mixedAudio] '
    '| models pull moss [--moss-backend auto|cuda|vulkan|cpu]',
  );
  return 64;
}

/// `models status` 里 MOSS 那一行。
String _mossStatusLine(MossProvisionStatus status) {
  if (!status.supported) {
    return 'moss unavailable  ${status.unavailableReason}';
  }
  return 'moss ${status.ready ? 'ready  ' : 'missing'} '
      '${status.decision.backend!.cliValue} '
      '${status.obtainedBytes}/${status.totalBytes} bytes'
      '  runtime=${status.runtimeDir} model=${status.modelPath}';
}

/// `models pull moss`：运行库 + 权重（以 Stream 结束为准，见 ensureMossProvisioned）。
Future<int> _pullMoss(MossBackendPreference backend) async {
  final MossProvisionStatus before = await mossProvisionStatus(
    backend: backend,
  );
  if (!before.supported) {
    stderr.writeln(
      tr(
        'MOSS 在本机不可用：${before.unavailableReason}',
        'MOSS is unavailable on this machine: ${before.unavailableReason}',
      ),
    );
    return 69;
  }
  if (before.ready) {
    stdout.writeln(
      tr(
        'moss: 已就绪（${before.decision.backend!.cliValue}）',
        'moss: ready (${before.decision.backend!.cliValue})',
      ),
    );
    return 0;
  }
  String last = '';
  await for (final asr.ModelDownloadEvent e in ensureMossProvisioned(
    backend: backend,
  )) {
    final String line =
        '${e.fileName} ${e.receivedBytes}/${e.totalBytes}${e.done ? ' done' : ''}';
    if (line != last) {
      stdout.writeln(line);
      last = line;
    }
  }
  stdout.writeln(
    tr(
      'moss: 下载、校验、解压完成（${before.decision.backend!.cliValue}）',
      'moss: downloaded, verified and unpacked (${before.decision.backend!.cliValue})',
    ),
  );
  return 0;
}

/// 离线直转：不经 HTTP，方便脚本与排障（与 `/api/jobs` 的 asr runner 同一条链路）。
Future<int> _transcribe(ServerRuntime rt, ArgResults command) async {
  if (command.rest.isEmpty) {
    stderr.writeln(
      tr(
        '用法: transcribe <audio> --language <tag> [--out x.srt]',
        'Usage: transcribe <audio> --language <tag> [--out x.srt]',
      ),
    );
    return 64;
  }
  final String audio = p.absolute(command.rest.first);
  if (!await File(audio).exists()) {
    stderr.writeln(tr('找不到文件: $audio', 'File not found: $audio'));
    return 66;
  }
  final asr.AsrLanguage? language = _languageArg(command);
  if (language == null) return 64;
  if (!_applyModelArg(command)) return 64;
  final asr.AsrAccelerationPreference preference = command['cpu'] as bool
      ? asr.AsrAccelerationPreference.cpuOnly
      : asr.AsrAccelerationPreference.auto;
  final asr.AsrTranscriptionService service =
      createServerAsrTranscriptionService(
        audioProfile: asrAudioProfileForJob(
          explicit: command['profile'] as String?,
          path: audio,
        ),
      );
  final asr.AsrTranscribePlan plan = await service.plan(
    language: language,
    preference: preference,
  );
  if (!plan.modelReady) {
    stderr.writeln(
      tr(
        '${language.tag} 模型未下载：先跑 fushi_server models pull -l ${language.tag} --profile ${service.audioProfile.name}',
        '${language.tag} model not downloaded: run fushi_server models pull -l ${language.tag} --profile ${service.audioProfile.name} first',
      ),
    );
    return 69;
  }
  final asr.AsrRunningTranscription running = await service.start(
    audioPaths: <String>[audio],
    language: language,
    variant: plan.variant,
    preference: preference,
  );
  asr.AsrTranscribeResult? result;
  try {
    await for (final asr.AsrTranscribeEvent e in running.run()) {
      switch (e) {
        case asr.AsrTranscribeProgressEvent(
          progress: final asr.AsrTranscribeProgress pr,
        ):
          final double? f = pr.fraction;
          if (f != null) stderr.write('\r${(f * 100).toStringAsFixed(1)}%   ');
        case asr.AsrTranscribePausedEvent():
          break;
        case asr.AsrTranscribeFinishedEvent(
          result: final asr.AsrTranscribeResult r,
        ):
          result = r;
      }
    }
  } finally {
    await running.dispose();
  }
  stderr.writeln();
  if (result == null) {
    stderr.writeln(tr('转录未产生结果', 'Transcription produced no result'));
    return 1;
  }
  final String out = command['out'] as String? ?? p.setExtension(audio, '.srt');
  await File(result.srtPath).copy(out);
  final File tokens = File(
    p.join(p.dirname(result.srtPath), asr.AsrJobFiles.cueTokens),
  );
  if (await tokens.exists()) {
    await tokens.copy(p.setExtension(out, '.tokens.jsonl'));
  }
  stdout.writeln(
    tr(
      '已写入 $out（${result.cueCount} 条字幕）',
      'Wrote $out (${result.cueCount} subtitle lines)',
    ),
  );
  return 0;
}
