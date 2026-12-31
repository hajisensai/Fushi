/// `fushi_server` 命令行。
///
/// ```
/// fushi_server init   [--config fushi_server.yaml] [--data-dir data]
/// fushi_server serve  [--config …] [--no-scan] [--verbose]
/// fushi_server scan   [--config …]
/// fushi_server status [--config …]
/// fushi_server pair   ls | revoke <peerId> --yes      [--config …]
/// fushi_server admin  reset-token                     [--config …]
/// fushi_server admin  reset-tls                       [--config …]
/// fushi_server models pull|status --language ja        [--config …]
/// fushi_server models pull moss [--moss-backend auto|cuda|vulkan|cpu]
/// fushi_server transcribe <audio> --language ja [--out x.srt] [--force] [--config …]
/// fushi_server ctl <action> …   （经 admin API 操作运行中的 serve，见 ctl_commands.dart）
/// ```
library;

import 'dart:async';
import 'dart:io';

import 'package:args/args.dart';
import 'package:fushi_asr_core/asr_core.dart' as asr;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/library_enrichment/library_enrichment.dart'
    show retryFailedLibraryEnrichment;
import 'package:fushi_engine/media/video/metadata/video_library_scrape_sweep.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/moss_provisioning.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_recognizer_factory.dart'
    show MossBackendPreference;
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/interconnect_extension_tokens.dart';
import 'package:fushi_engine/sync/interconnect_host_runtime.dart'
    show revokeInterconnectPairedPeer;
import 'package:fushi_engine/sync/interconnect_owner_devices.dart';
import 'package:fushi_engine/sync/tls/fushi_tls_identity.dart';
import 'package:http/http.dart' as http;
import 'package:fushi_engine/asr/asr_host_job_runner.dart'
    show asrAudioProfileForJob, parseAsrAudioProfile;
import 'package:fushi_server/src/config/server_ai_config.dart';
import 'package:fushi_server/src/admin/admin_api.dart';
import 'package:fushi_server/src/admin/admin_context.dart';
import 'package:fushi_server/src/admin/admin_task_outcomes.dart'
    show scrapeSweepTaskOutcome;
import 'package:fushi_server/src/admin/admin_server.dart';
import 'package:fushi_server/src/backup/server_backup.dart'
    show kServerFreeBytesOverrideEnv, serverFreeBytesOverride;
import 'package:fushi_server/src/backup/server_backup_scheduler.dart';
import 'package:fushi_server/src/commands/cli_environment_error.dart';
import 'package:fushi_server/src/commands/cli_module.dart';
import 'package:fushi_server/src/commands/cli_output_file.dart';
import 'package:fushi_server/src/commands/cli_modules.dart';
import 'package:fushi_server/src/commands/cli_positionals.dart';
import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/ctl/ctl_commands.dart';
import 'package:fushi_server/src/headless_host.dart';
import 'package:fushi_server/src/host_bindings.dart';
import 'package:fushi_server/src/json_stdout_isolation.dart';
import 'package:fushi_server/src/library_scanner.dart';
import 'package:fushi_server/src/serve_stop_deadline.dart';
import 'package:fushi_server/src/server_language.dart';
import 'package:fushi_server/src/server_runtime.dart';
import 'package:fushi_server/src/video_scrape_host.dart';
import 'package:fushi_srs/fushi_srs.dart' show FfiFsrsEngine;
import 'package:path/path.dart' as p;

const String kDefaultConfigFileName = 'fushi_server.yaml';

/// 显式给出的三态布尔 flag：没给返回 null（由配置决定，不把 CLI 默认值当成用户意图）。
bool? _explicitFlag(ArgResults results, String name) =>
    results.wasParsed(name) ? results[name] as bool : null;

/// 整个 CLI 的参数表（顶层选项 + `ctl` + 全部 [kCliModules]）。守卫测试也从这里取同一份。
ArgParser buildFushiServerCliParser() {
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
      help: tr('广播给其他设备的设备名', 'Device name shown to peers'),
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
  parser
      .addCommand('pair')
      .addFlag(
        'yes',
        abbr: 'y',
        negatable: false,
        help: tr('pair revoke：确认吊销', 'pair revoke: confirm the revocation'),
      );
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
    ..addFlag(
      'force',
      negatable: false,
      help: tr(
        '覆盖已存在的 .srt 与同名 .tokens.jsonl',
        'Overwrite an existing .srt and its .tokens.jsonl',
      ),
    )
    ..addFlag('cpu', negatable: false, help: tr('只用 CPU', 'CPU only'));
  parser.addCommand('ctl', buildCtlParser());
  for (final CliModule module in kCliModules) {
    module.register(parser);
  }
  return parser;
}

String _usageText(ArgParser parser) {
  final StringBuffer b = StringBuffer()
    ..writeln('fushi_server <command> [options]\n')
    ..writeln(
      'commands: init | serve | scan | status | pair ls|revoke <peerId> --yes | '
      'admin reset-token|reset-tls | models pull|status -l <lang> [--profile mixedAudio] | models pull moss [--moss-backend …] | transcribe <audio> -l <lang> [--profile …] [-o x.srt] [--force] | '
      'ctl <action>\n',
    )
    ..writeln(parser.usage)
    ..writeln('\n$kCtlUsage');
  for (final CliModule module in kCliModules) {
    b.writeln('\n${module.usage}');
  }
  return '$b';
}

/// 跑一条 `fushi_server` 命令，返回退出码。
///
/// [ownsStdout]：这次调用独占整个进程的 fd 1，`--json` 时可以把它改道
/// （[runWithJsonStdoutIsolation]）。只有进程入口 `bin/fushi_server.dart` 传 true。
/// 嵌在别人进程里的调用不行：fd 1 是全进程的，`dart test` 把所有套件跑在同一个
/// 进程里，改道期间 reporter 的事件会全部落到 stderr，那段时间开始加载的套件就成了
/// 「没有任何输出」（BUG-6986）。
Future<ExitCode> runFushiServerCli(
  List<String> args, {
  bool ownsStdout = false,
}) async {
  if (serveStopDeadlineOverride() case final Duration forced) {
    stderr.writeln(
      'warning: $kServeStopDeadlineOverrideEnv=${forced.inMilliseconds} is set '
      '(test only): serve is killed ${forced.inMilliseconds} ms into shutdown',
    );
  }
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
  outputLanguage = resolveServerLanguage(
    args,
    defaultConfigFileName: kDefaultConfigFileName,
  );
  final ArgParser parser = buildFushiServerCliParser();
  final ArgResults results;
  try {
    results = parser.parse(args);
  } on FormatException catch (e) {
    // 参数没解析出来：`--json` 位看原始参数，失败照样经 fail（stderr 给原因 + 完整用法，
    // --json 时 stdout 另有 `{"ok":false,…}`）。
    return CommandIo.forUnparsedArgs(
      args,
    ).fail(kExitUsage, '${e.message}\n\n${_usageText(parser)}');
  }
  final ArgResults? command = results.command;
  final bool helpRequested = results['help'] as bool;
  if (helpRequested || command == null) {
    // 退出码看的是**用户要什么**，不是有没有 command：显式 `--help` 是成功路径
    // （CLI 惯例，且 release-server.yml 的构建冒烟就是在 `set -e` 下跑
    // `fushi_server --help`——旧写法让裸 `--help` 因 command == null 返回 64，
    // 整个 linux job 固定红）。什么都不给才是用法错误（64 = EX_USAGE）。
    if (helpRequested) {
      stdout.write(_usageText(parser));
      return kExitOk;
    }
    return CommandIo.forCommand(
      results,
    ).fail(kExitUsage, _usageText(parser).trimRight());
  }
  final File configFile = File(p.absolute(results['config'] as String));
  final bool verbose = results['verbose'] as bool;
  // 这次调用唯一的输出端：`--json` 位从整条命令链定一次，内建命令、ctl 与各模块
  // （经 [CliContext.io]）都用它，失败统一经 [CommandIo.fail]（BUG-5646）。
  final CliContext ctx = CliContext.forCommand(
    command,
    configFile: configFile,
    verbose: verbose,
  );
  try {
    // --json：stdout 只留给最终 JSON，后台 isolate / 原生库的打印整体改道 stderr。
    if (ctx.io.json && ownsStdout) {
      return await runWithJsonStdoutIsolation(
        () => _dispatch(parser, command, ctx),
      );
    }
    return await _dispatch(parser, command, ctx);
  } on NativeLibraryUnavailableError catch (e) {
    // 进程的总出口：第一方原生库都是硬依赖，加载不了的命令（`serve` 启动、`dict add` 先探
    // fushidicts，其余命令首次用到的库）在这里报出加载器的逐候选原因与修法，并以 69
    // （EX_UNAVAILABLE）退出，不带着缺库的引擎继续。
    return ctx.io.fail(kExitUnavailable, '$e');
  } on IOException catch (e, stack) {
    return _failEnvironment(ctx, e, stack);
  } on TimeoutException catch (e, stack) {
    return _failEnvironment(ctx, e, stack);
  } on http.ClientException catch (e, stack) {
    return _failEnvironment(ctx, e, stack);
  }
}

/// 环境错误经统一出口报（`--json` 时 stdout 也有失败文档），堆栈只在 `--verbose` 时给；
/// 不认识的原样抛回去。
ExitCode _failEnvironment(CliContext ctx, Object error, StackTrace stack) {
  final ({ExitCode code, String message})? failure =
      describeCliEnvironmentError(error);
  if (failure == null) Error.throwWithStackTrace(error, stack);
  if (ctx.verbose) ctx.io.err.writeln('$error\n$stack');
  return ctx.io.fail(failure.code, failure.message);
}

Future<ExitCode> _dispatch(
  ArgParser parser,
  ArgResults command,
  CliContext ctx,
) async {
  final CommandIo io = ctx.io;
  if (command.name != 'ctl') {
    final ExitCode? refused = refuseCliPositionals(parser, command, io);
    if (refused != null) return refused;
  }
  switch (command.name) {
    case 'init':
      return _init(ctx.configFile, command, io);
    case 'serve':
      // 常驻服务的 stdout 只有启动横幅、配对 PIN 这类提示，写失败同 stderr（见 bin/）一样
      // 接住。一次性命令的 stdout 是结果，写不出去仍要失败。
      stdout.done.ignore();
      return ctx.withRuntime(
        (ServerRuntime rt) => _serve(
          rt,
          io,
          scan: command['scan'] as bool,
          prune: _explicitFlag(command, 'prune'),
        ),
        serve: true,
      );
    case 'scan':
      return ctx.withRuntime(
        (ServerRuntime rt) => _scan(
          rt,
          io,
          prune: _explicitFlag(command, 'prune'),
          scrape: _explicitFlag(command, 'scrape'),
        ),
      );
    case 'status':
      return ctx.withRuntime((ServerRuntime rt) => _status(rt, io));
    case 'pair':
      return ctx.withRuntime((ServerRuntime rt) => _pair(rt, command.rest, io));
    case 'admin':
      return ctx.withRuntime(
        (ServerRuntime rt) => _admin(rt, command.rest, io),
      );
    case 'models':
      return ctx.withRuntime((ServerRuntime rt) => _models(rt, command, io));
    case 'transcribe':
      return ctx.withRuntime(
        (ServerRuntime rt) => _transcribe(rt, command, io),
      );
    case 'ctl':
      // 不走 withRuntime：ctl 只发 HTTP，不开数据库、不装 host 绑定（serve 正占着它们）。
      return runCtl(ctx.configFile, command, io: io);
  }
  for (final CliModule module in kCliModules) {
    if (module.commands.contains(command.name)) {
      return module.run(command.name!, command, ctx);
    }
  }
  return io.fail(kExitUsage, _usageText(parser).trimRight());
}

Future<ExitCode> _init(
  File configFile,
  ArgResults command,
  CommandIo io,
) async {
  if (await configFile.exists()) {
    return io.fail(
      kExitFailure,
      tr(
        '已存在: ${configFile.path}（不覆盖）',
        'Already exists: ${configFile.path} (not overwritten)',
      ),
    );
  }
  final int? port = int.tryParse((command['port'] as String).trim());
  if (port == null || port < 1 || port > 65535) {
    return io.fail(
      kExitUsage,
      tr(
        '--port 要是 1–65535 的整数，收到 "${command['port']}"',
        '--port must be an integer from 1 to 65535, got "${command['port']}"',
      ),
    );
  }
  final String dataDir =
      command['data-dir'] as String? ?? p.join(configFile.parent.path, 'data');
  ServerConfig config = ServerConfig.defaults(dataDir: p.absolute(dataDir));
  config = config.copyWith(
    port: port,
    deviceName: command['device-name'] as String? ?? config.deviceName,
    language: command['language'] as String? ?? outputLanguage,
    adminToken: FushiSyncServer.generateToken(),
  );
  await config.save(configFile);
  outputLanguage = config.language;
  io.out.writeln(tr('已写入 ${configFile.path}', 'Wrote ${configFile.path}'));
  io.out.writeln('data_dir: ${config.dataDir}');
  io.out.writeln(
    tr(
      'admin_token: ${config.adminToken}（WebUI / admin API 凭据，别泄露）',
      'admin_token: ${config.adminToken} (WebUI / admin API credential; keep it secret)',
    ),
  );
  io.out.writeln(
    tr(
      '下一步：编辑 libraries[] 填扫描目录，然后 fushi_server serve',
      'Next: add library folders to libraries[], then run fushi_server serve',
    ),
  );
  return kExitOk;
}

Future<ExitCode> _serve(
  ServerRuntime rt,
  CommandIo io, {
  required bool scan,
  bool? prune,
}) async {
  // 入库后增强（新视频封面等）常驻消费：扫描、上传、admin 导入落库的行都由它补。
  rt.enrichment.start();
  // 受管文件账本：补登记新行、回收引用数归零的文件（第 3 批 D3）。
  rt.managedFiles.start();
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
    return io.fail(kExitConflict, tr('端口被占用: $e', 'Port in use: $e'));
  }
  io.out.writeln(
    '${tr('fushi_server 已启动', 'fushi_server started')}: '
    '${rt.config.bind}:${host.port} '
    '${rt.config.tls ? '(https, fingerprint ${host.hostFingerprint})' : '(http)'}',
  );
  if (host.tlsCertificateChromeRejected) {
    io.err.writeln(
      tr(
        '警告：本机 TLS 证书是旧版格式，Chrome 会以 ERR_CERT_INVALID 拒绝打开 WebUI。'
            '停服后运行 `fushi_server admin reset-tls` 重签（已配对设备随后需要重新配对）。',
        "Warning: this server's TLS certificate uses the old format; Chrome rejects the WebUI with ERR_CERT_INVALID. "
            'Stop the server and run `fushi_server admin reset-tls` to reissue it (paired devices must pair again afterwards).',
      ),
    );
  }
  io.out.writeln(
    tr(
      '设备名: ${rt.config.deviceName}   设备 id: ${rt.identity.deviceId}',
      'Device name: ${rt.config.deviceName}   device id: ${rt.identity.deviceId}',
    ),
  );
  io.out.writeln(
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
    managedFiles: rt.managedFiles,
  );
  // 远端 AI 助手（feature `agent`）的工具集 = 服务端描述的 admin 操作，进程内调这一份
  // admin API（与 WebUI 同一份，不依赖 admin 端口开没开）。
  final AdminApi adminApi = AdminApi(adminCtx);
  host.adminInvoke = adminApi.invoke;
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
      io.out.writeln(
        'WebUI: ${rt.config.tls ? 'https' : 'http'}://'
        '${rt.config.adminBind == '0.0.0.0' ? tr('<本机地址>', '<this host>') : rt.config.adminBind}:${admin.port}/ '
        '${tr('（admin_token 在配置文件里）', '(admin_token is in the config file)')}',
      );
    } on SocketException catch (e) {
      io.err.writeln(
        tr(
          'WebUI 端口 ${rt.config.adminPort} 起不来: ${e.message}',
          'WebUI port ${rt.config.adminPort} failed to start: ${e.message}',
        ),
      );
      admin = null;
    }
  }
  if (scan && rt.config.libraries.isNotEmpty) {
    unawaited(_scanInBackground(adminCtx, io));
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
  io.out.writeln(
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
  // 远程更新装完：专用的非零退出码（不是冲突的 75）让 systemd（Restart=on-failure）/
  // 服务管理器拉起新版。
  final ExitCode exitCode = selfUpdated ? kExitSelfUpdated : kExitOk;
  // 备份已经写完，剩下的（含返回后的关库）都不许无限等。
  await armServeStopDeadline(exitCode);
  await host.stop();
  return exitCode;
}

Future<void> _scanInBackground(AdminContext ctx, CommandIo io) async {
  try {
    final ScanSummary summary = await ctx.scanLibraries();
    io.out.writeln(tr('库扫描完成: $summary', 'Library scan done: $summary'));
  } catch (e, stack) {
    ctx.log.log('serve.scan', e, stack);
  }
}

Future<ExitCode> _scan(
  ServerRuntime rt,
  CommandIo io, {
  bool? prune,
  bool? scrape,
}) async {
  if (rt.config.libraries.isEmpty) {
    io.err.writeln(
      tr(
        '配置里没有 libraries[]，无事可扫。',
        'No libraries[] in the config; nothing to scan.',
      ),
    );
    return kExitOk;
  }
  rt.enrichment.start();
  rt.managedFiles.start();
  // 显式的 `scan` = 「重新获取」：之前失败的入库后增强（抽不出的封面等）放回队列，
  // 与本轮新入列的一起在退出前 drain 掉。
  await retryFailedLibraryEnrichment(rt.db);
  final ScanSummary summary = await LibraryScanner(
    db: rt.db,
    subtitleLanguage: rt.config.subtitleLanguage,
    pruneMissing: prune ?? rt.config.scanPrune,
    organizer: serverLibraryOrganizer(rt.db, rt.config.ai),
  ).scanAll(rt.config.libraries);
  // 一次性命令：等本轮入列的增强（新视频的封面）做完再退出。
  await rt.enrichment.drain();
  // 本轮入库 / 对账删掉的行：退出前补登记、回收一轮（下次 serve 起来也会接着做）。
  await rt.managedFiles.runPass();
  io.out.writeln(tr('库扫描完成: $summary', 'Library scan done: $summary'));
  for (final String err in summary.errors) {
    io.out.writeln('  ! $err');
  }
  VideoScrapeSweepRound? scraped;
  final bool hasVideoRoot = rt.config.libraries.any(
    (LibraryRootConfig l) => l.kind == SourceLibraryKind.video,
  );
  if (hasVideoRoot && (scrape ?? rt.config.scanScrape)) {
    // 一次性命令：同步等补刮跑完再退出（只刮从未识别过的作品，见 video_scrape_host.dart）。
    final ServerVideoScrape videoScrape = ServerVideoScrape(
      db: rt.db,
      prefs: rt.prefs,
      config: () => rt.config.copyWith(scanScrape: true),
    );
    try {
      io.out.writeln(
        tr(
          '刮削中（只补刮从未识别过的作品）…',
          'Fetching metadata (only for titles never identified)…',
        ),
      );
      final VideoScrapeSweepRound round = scraped = await videoScrape.sweep();
      final Map<String, Object?> st = videoScrape.status();
      // 按这一轮自己的结果报：批次出错 / 被取消不说「刮削完成」。
      final String outcome = switch (round.status) {
        VideoScrapeSweepStatus.completed =>
          scrapeSweepFailed(round)
              ? '${tr('刮削失败，一部都没成', 'Metadata fetch failed for every title')}: ${st['lastReport']}'
              : '${tr('刮削完成', 'Metadata done')}: ${st['lastReport']}',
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
      io.out.writeln(
        '$outcome'
        '${st['tmdbAvailable'] == true ? '' : tr('（未配置 tmdb_api_key，TMDB 不可用）', ' (no tmdb_api_key set; TMDB unavailable)')}',
      );
      final int pending = await videoScrape.pendingCount();
      if (pending > 0) {
        io.out.writeln(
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
  return scanExitCode(summary, scraped);
}

/// 补刮这一轮整个没做成（批次出错 / 被取消 / 一部都没成且有出错），与 admin 的补刮任务同一个判据。
bool scrapeSweepFailed(VideoScrapeSweepRound round) =>
    !scrapeSweepTaskOutcome(round, result: const <String, Object?>{}).succeeded;

/// `scan` 的退出码：补刮整个没做成算一项失败；没跑补刮时 [scraped] 是 null。
ExitCode scanExitCode(ScanSummary summary, VideoScrapeSweepRound? scraped) =>
    batchExitCode(
      done: summary.handledItems,
      failed:
          summary.errors.length +
          (scraped != null && scrapeSweepFailed(scraped) ? 1 : 0),
    );

Future<ExitCode> _status(ServerRuntime rt, CommandIo io) async {
  final List<FushiPairedPeerRow> peers = await pairedInterconnectDevices(rt.db);
  final int videos = (await rt.db.allVideoBooks()).length;
  io.out.writeln('config:      ${rt.configFile.path}');
  io.out.writeln('data_dir:    ${rt.config.dataDir}');
  io.out.writeln(
    'listen:      ${rt.config.bind}:${rt.config.port} tls=${rt.config.tls}',
  );
  io.out.writeln(
    'device:      ${rt.config.deviceName} (${rt.identity.deviceId})',
  );
  io.out.writeln('libraries:   ${rt.config.libraries.length}');
  io.out.writeln('videos:      $videos');
  io.out.writeln('paired:      ${peers.length}');
  return kExitOk;
}

Future<ExitCode> _pair(
  ServerRuntime rt,
  List<String> rest,
  CommandIo io,
) async {
  final String sub = rest.isEmpty ? 'ls' : rest.first;
  switch (sub) {
    case 'ls':
      final List<FushiPairedPeerRow> peers = await rt.db.getPairedPeers();
      if (peers.isEmpty) {
        io.out.writeln(tr('（尚无已配对设备）', '(no paired devices yet)'));
        return kExitOk;
      }
      final InterconnectOwnerDeviceStore ownerDevices =
          InterconnectOwnerDeviceStore(rt.db);
      final Set<String> owners = await ownerDevices.ownerDevicePeerIds();
      final Map<String, String> deviceKeys = await ownerDevices
          .deviceKeyFingerprints();
      final Set<String> purgers = await ownerDevices.srsPurgePeerIds();
      for (final FushiPairedPeerRow peer in peers) {
        final String at = DateTime.fromMillisecondsSinceEpoch(
          peer.pairedAtMs,
        ).toIso8601String();
        final bool owner =
            owners.contains(peer.peerId) && deviceKeys.containsKey(peer.peerId);
        io.out.writeln(
          '${terminalCell(peer.peerId)}  ${terminalCell(peer.deviceName ?? '-')}  '
          '${peer.lastSeenIp ?? '-'}  paired $at'
          '${owner ? tr('  [我的设备]', '  [my device]') : ''}'
          '${purgers.contains(peer.peerId) ? tr('  [可永久删除笔记]', '  [may erase notes]') : ''}'
          // 签给浏览器扩展的凭据不是设备，但在这里也列出来：离线时要吊销它得先看得到 id。
          '${isBrowserExtensionPeerId(peer.peerId) ? tr('  [浏览器扩展]', '  [browser extension]') : ''}',
        );
      }
      return kExitOk;
    case 'revoke':
      if (rest.length < 2) {
        return io.fail(
          kExitUsage,
          tr(
            '用法: pair revoke <peerId> --yes',
            'Usage: pair revoke <peerId> --yes',
          ),
        );
      }
      // host 没在这个进程里跑：直接改库（在跑的那个进程下次读凭据时生效）。
      final bool revoked = isBrowserExtensionPeerId(rest[1])
          ? await revokeBrowserExtensionToken(rt.db, rest[1])
          : await revokeInterconnectPairedPeer(rt.db, rest[1]);
      if (!revoked) {
        return io.fail(kExitFailure, tr('没有这台设备', 'No such peer'));
      }
      io.out.writeln(tr('已吊销 ${rest[1]}', 'Revoked ${rest[1]}'));
      return kExitOk;
    // 只在这台机器的命令行上给（拍板 design-srs-remote-purge 选 c）：管理接口、WebUI 与 `ctl` 都没有这个开关，服务端的
    // AI 助手也就替不了主人授权。
    case 'allow-note-purge' || 'deny-note-purge':
      final bool allow = sub.startsWith('allow');
      if (rest.length < 2) {
        return io.fail(
          kExitUsage,
          tr('用法: pair $sub <peerId>', 'Usage: pair $sub <peerId>'),
        );
      }
      if (!(await rt.db.getPairedPeers()).any(
        (FushiPairedPeerRow p) => p.peerId == rest[1],
      )) {
        return io.fail(kExitFailure, tr('没有这个对端', 'No such peer'));
      }
      final bool granted = await InterconnectOwnerDeviceStore(
        rt.db,
      ).setSrsPurgePeer(rest[1], allow);
      if (allow && !granted) {
        return io.fail(
          kExitFailure,
          tr(
            '只能授权给「我的设备」：先用 ctl pairing owner ${rest[1]} on 标记它',
            'Only one of your own devices can be allowed; mark it first with: ctl pairing owner ${rest[1]} on',
          ),
        );
      }
      io.out.writeln(
        granted
            ? tr(
                '${rest[1]} 现在可以在远程复习里永久删除这台主机上的笔记（不能恢复）',
                '${rest[1]} can now permanently erase notes on this host from remote review (cannot be undone)',
              )
            : tr(
                '${rest[1]} 不能永久删除这台主机上的笔记',
                '${rest[1]} cannot permanently erase notes on this host',
              ),
      );
      return kExitOk;
    default:
      return io.fail(
        kExitUsage,
        tr(
          '用法: pair ls | pair revoke <peerId> --yes | pair allow-note-purge <peerId> | pair deny-note-purge <peerId>',
          'Usage: pair ls | pair revoke <peerId> --yes | pair allow-note-purge <peerId> | pair deny-note-purge <peerId>',
        ),
      );
  }
}

Future<ExitCode> _admin(
  ServerRuntime rt,
  List<String> rest,
  CommandIo io,
) async {
  final String sub = rest.isEmpty ? '' : rest.first;
  switch (sub) {
    case 'reset-token':
      final ServerConfig next = rt.config.copyWith(
        adminToken: FushiSyncServer.generateToken(),
      );
      await next.save(rt.configFile);
      io.out.writeln(
        tr(
          '新的 admin_token: ${next.adminToken}',
          'New admin_token: ${next.adminToken}',
        ),
      );
      return kExitOk;
    case 'reset-tls':
      // 数据目录锁由 withServerRuntime 持有：serve 在跑时这里拿不到锁（75），
      // 不会在运行中的进程脚下换掉证书。
      final FushiTlsIdentity identity = await FushiTlsIdentityStore(
        dataDir: rt.paths.syncData.path,
      ).regenerate();
      io.out.writeln(
        tr(
          '已重签 TLS 证书，新指纹: ${identity.fingerprintSha256}',
          'TLS certificate reissued, new fingerprint: ${identity.fingerprintSha256}',
        ),
      );
      io.out.writeln(
        tr(
          '已配对设备钉的是旧指纹，下次连接会被拒；请在这些设备上重新配对本机。',
          'Paired devices pin the old fingerprint and will refuse to connect; pair them with this server again.',
        ),
      );
      return kExitOk;
    default:
      return io.fail(
        kExitUsage,
        tr(
          '用法: admin reset-token | admin reset-tls',
          'Usage: admin reset-token | admin reset-tls',
        ),
      );
  }
}

String get _modelOptionHelp => tr(
  '模型包 id（缺省按语言取内置包）；可选包如 kitsune-p0.1b（CC BY-NC 4.0，非商用）',
  'Model pack id (default: the built-in pack for the language); optional packs such as kitsune-p0.1b (CC BY-NC 4.0, non-commercial)',
);

/// `--model <id>`：把选中的包排到注册表最前，让它接管所服务的语言。候选是当前
/// 注册表 + 不进默认注册表的可选包（`kAsrOptionalModelPacks`）。id 不认识时返回
/// 给人读的原因（调用方经 [CommandIo.fail] 以 64 结束），认得返回 null。
String? _applyModelArg(ArgResults command, CommandIo io) {
  final String? id = command['model'] as String?;
  if (id == null || id.isEmpty) return null;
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
      io.err.writeln(
        tr(
          '模型 ${pack.displayName} 的许可为 ${pack.license}',
          'Model ${pack.displayName} is licensed under ${pack.license}',
        ),
      );
    }
    return null;
  }
  return '${tr('未知模型 "$id"；可用', 'Unknown model "$id"; available')}: '
      '${candidates.map((asr.AsrModelPack p) => p.id).toSet().join(', ')}';
}

/// `--language <tag>` 认出的语言；认不出时是 `(null, 给人读的原因)`。
(asr.AsrLanguage?, String) _languageArg(ArgResults command) {
  final String? tag = command['language'] as String?;
  return (
    asr.AsrLanguage.fromTag(tag),
    '${tr('未知语言 "$tag"；可用', 'Unknown language "$tag"; available')}: '
        '${asr.AsrLanguage.registered.map((asr.AsrLanguage l) => l.tag).join(', ')}',
  );
}

Future<ExitCode> _models(
  ServerRuntime rt,
  ArgResults command,
  CommandIo io,
) async {
  final String sub = command.rest.isEmpty ? 'status' : command.rest.first;
  final String? badModel = _applyModelArg(command, io);
  if (badModel != null) return io.fail(kExitUsage, badModel);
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
    return _pullMoss(mossBackend, io);
  }
  if (sub == 'status') {
    for (final asr.AsrLanguage language in asr.AsrLanguage.registered) {
      final asr.AsrTranscribePlan plan = await service.plan(
        language: language,
        preference: asr.AsrAccelerationPreference.auto,
      );
      io.out.writeln(
        '${language.tag.padRight(4)} ${plan.modelReady ? 'ready  ' : 'missing'} '
        '${plan.variant.name} ${plan.expectedProvider.name} '
        '${plan.modelStatus.obtainedBytes}/${plan.modelStatus.totalBytes} bytes',
      );
    }
    io.out.writeln(
      _mossStatusLine(await mossProvisionStatus(backend: mossBackend)),
    );
    return kExitOk;
  }
  if (sub == 'pull') {
    final (asr.AsrLanguage? language, String badLanguage) = _languageArg(
      command,
    );
    if (language == null) return io.fail(kExitUsage, badLanguage);
    final asr.AsrTranscribePlan plan = await service.plan(
      language: language,
      preference: asr.AsrAccelerationPreference.auto,
    );
    if (plan.modelReady) {
      io.out.writeln(
        tr('${language.tag}: 模型已就绪', '${language.tag}: model ready'),
      );
      return kExitOk;
    }
    String last = '';
    await for (final asr.ModelDownloadEvent e in service.downloadModel(
      language: language,
      variant: plan.variant,
    )) {
      final String line =
          '${e.fileName} ${e.receivedBytes}/${e.totalBytes}${e.done ? ' done' : ''}';
      if (line != last) {
        io.out.writeln(line);
        last = line;
      }
    }
    io.out.writeln(
      tr('${language.tag}: 下载完成', '${language.tag}: download complete'),
    );
    return kExitOk;
  }
  return io.fail(
    kExitUsage,
    '${tr('用法', 'Usage')}: '
    'models status | models pull --language <tag> [--profile mixedAudio] '
    '| models pull moss [--moss-backend auto|cuda|vulkan|cpu]',
  );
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
Future<ExitCode> _pullMoss(MossBackendPreference backend, CommandIo io) async {
  final MossProvisionStatus before = await mossProvisionStatus(
    backend: backend,
  );
  if (!before.supported) {
    return io.fail(
      kExitUnavailable,
      tr(
        'MOSS 在本机不可用：${before.unavailableReason}',
        'MOSS is unavailable on this machine: ${before.unavailableReason}',
      ),
    );
  }
  if (before.ready) {
    io.out.writeln(
      tr(
        'moss: 已就绪（${before.decision.backend!.cliValue}）',
        'moss: ready (${before.decision.backend!.cliValue})',
      ),
    );
    return kExitOk;
  }
  String last = '';
  await for (final asr.ModelDownloadEvent e in ensureMossProvisioned(
    backend: backend,
  )) {
    final String line =
        '${e.fileName} ${e.receivedBytes}/${e.totalBytes}${e.done ? ' done' : ''}';
    if (line != last) {
      io.out.writeln(line);
      last = line;
    }
  }
  io.out.writeln(
    tr(
      'moss: 下载、校验、解压完成（${before.decision.backend!.cliValue}）',
      'moss: downloaded, verified and unpacked (${before.decision.backend!.cliValue})',
    ),
  );
  return kExitOk;
}

/// 离线直转：不经 HTTP，方便脚本与排障（与 `/api/jobs` 的 asr runner 同一条链路）。
Future<ExitCode> _transcribe(
  ServerRuntime rt,
  ArgResults command,
  CommandIo io,
) async {
  if (command.rest.isEmpty) {
    return io.fail(
      kExitUsage,
      tr(
        '用法: transcribe <audio> --language <tag> [--out x.srt] [--force]',
        'Usage: transcribe <audio> --language <tag> [--out x.srt] [--force]',
      ),
    );
  }
  final String audio = p.absolute(command.rest.first);
  if (!await File(audio).exists()) {
    return io.fail(kExitNoInput, tr('找不到文件: $audio', 'File not found: $audio'));
  }
  final (asr.AsrLanguage? language, String badLanguage) = _languageArg(command);
  if (language == null) return io.fail(kExitUsage, badLanguage);
  final String? badModel = _applyModelArg(command, io);
  if (badModel != null) return io.fail(kExitUsage, badModel);
  // 识别要跑很久：写不了的输出在这里就拒绝。
  final String out = p.absolute(
    command['out'] as String? ?? p.setExtension(audio, '.srt'),
  );
  final String tokensOut = p.setExtension(out, '.tokens.jsonl');
  final bool force = command['force'] as bool;
  final ExitCode? refused = refuseCliOutputs(
    io,
    <String>[out, tokensOut],
    force: force,
    inputs: <String>[audio],
    sidecars: <String>[tokensOut],
  );
  if (refused != null) return refused;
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
    return io.fail(
      kExitUnavailable,
      tr(
        '${language.tag} 模型未下载：先跑 fushi_server models pull -l ${language.tag} --profile ${service.audioProfile.name}',
        '${language.tag} model not downloaded: run fushi_server models pull -l ${language.tag} --profile ${service.audioProfile.name} first',
      ),
    );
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
          if (f != null) io.err.write('\r${(f * 100).toStringAsFixed(1)}%   ');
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
  io.err.writeln();
  if (result == null) {
    return io.fail(
      kExitFailure,
      tr('转录未产生结果', 'Transcription produced no result'),
    );
  }
  final ExitCode? failed = await writeTranscript(
    io,
    srt: File(result.srtPath),
    out: out,
    tokensOut: tokensOut,
    force: force,
  );
  if (failed != null) return failed;
  io.out.writeln(
    tr(
      '已写入 $out（${result.cueCount} 条字幕）',
      'Wrote $out (${result.cueCount} subtitle lines)',
    ),
  );
  return kExitOk;
}

/// 把识别作业目录里的 [srt]（与它旁边的逐词时间，没有就不写）放到 [out] / [tokensOut]。
Future<ExitCode?> writeTranscript(
  CommandIo io, {
  required File srt,
  required String out,
  required String tokensOut,
  required bool force,
}) => writeCliOutputs(
  io,
  <String>[out, tokensOut],
  force: force,
  produce: (List<File> drafts) async {
    await srt.copy(drafts.first.path);
    final File tokens = File(
      p.join(p.dirname(srt.path), asr.AsrJobFiles.cueTokens),
    );
    if (await tokens.exists()) {
      await tokens.copy(drafts.last.path);
    } else {
      await drafts.last.delete();
    }
    return null;
  },
);
