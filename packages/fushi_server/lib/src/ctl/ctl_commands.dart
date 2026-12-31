/// 运行中的服务端只走 admin API 或互联 host。离线命令另由 cli.dart 开库。
/// 选项保留原来的单层解析（可放在动词前后），命令匹配、帮助和执行共用 fushi_cli。
library;

import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/asr/asr_host_job_runner.dart'
    show asrAudioProfileForJob;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_host_job_runner.dart'
    show VideoSubtitleJobParams, kVideoSubtitleJobKind;
import 'package:fushi_engine/media/video/video_library_naming.dart'
    show videoEpisodeToken;
import 'package:fushi_server/src/admin/admin_endpoints.dart';
import 'package:fushi_server/src/commands/cli_output_file.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/ctl/admin_client.dart';
import 'package:fushi_server/src/ctl/interconnect_ai_gate.dart';
import 'package:fushi_server/src/host_ai_endpoints.dart';
import 'package:fushi_server/src/ctl/ctl_download_commands.dart';
import 'package:path/path.dart' as p;

part 'ctl_admin_commands.dart';
part 'ctl_host_commands.dart';

/// 服务端编译时命令表，无需配置、凭据或在线服务即可打印帮助。
final List<CtlCommandGroup> kServerCtlGroups = <CtlCommandGroup>[
  ..._adminCommands,
  ..._hostCommands,
];

const String _api = '/api/admin';

/// 给了 `--url`（连远程服务端）时的 admin_token。`--token` 会留在进程列表与 shell 历史里。
/// 只跟 `--url` 走：不给 `--url` 连的是配置里那台本机服务端，凭据就在同一份配置里，环境里
/// 留着的远程令牌不能顶掉它。
const String kAdminTokenEnv = 'FUSHI_ADMIN_TOKEN';

String get kCtlUsage => [
  'fushi_server ctl <action> [args] [--url u] [--fingerprint fp] [--json]',
  tr(
    '  远程（--url）的 admin_token 放环境变量 $kAdminTokenEnv；也可用 --token，但会留在进程列表与 shell 历史里。',
    '  For a remote server (--url) put its admin_token in $kAdminTokenEnv; --token also works but stays in the process list and shell history.',
  ),
  'fushi_server ctl <action> [args] --interconnect https://127.0.0.1:38765',
  tr(
    '  直连互联 host 用 FUSHI_HOST_URL / FUSHI_HOST_PASSWORD（也可 --password，同样会留在命令行里）。仅信任指定地址的自签证书，给 --fingerprint 时按指纹钉扎。',
    '  For a direct connection use FUSHI_HOST_URL / FUSHI_HOST_PASSWORD (--password also works, with the same exposure). Trust a self-signed certificate only at this address, or pin it with --fingerprint.',
  ),
  tr(
    '  会用到 AI 的动作没决定由谁做时退出码 12：带 --ai-route api|agent，或先 ctl ai route-set api 一次性选定（--interconnect 直连时每次都要带）。',
    '  Actions that use AI exit with 12 until it is decided who does that part: pass --ai-route api|agent, or decide once with ctl ai route-set api (with --interconnect pass it every time).',
  ),
  '',
  for (final CtlCommandGroup group in kServerCtlGroups) ...<String>[
    if (group.commands.length > 1)
      '\n${group.name} — ${group.localizedSummary}',
    ctlCommandList(<CtlCommandGroup>[group]),
  ],
].join('\n');

String _groupUsage(CtlCommandGroup group) => [
  'fushi_server ctl ${group.name} — ${group.localizedSummary}',
  ctlCommandList(<CtlCommandGroup>[group]),
].join('\n');

/// --help 是成功路径。原有 srs help 与其它用法提示一样返回 64。
ExitCode? _showHelp(ArgResults command, CommandIo io) {
  final List<String> rest = command.rest;
  final bool help = command['help'] as bool;
  if (!help && (rest.length < 2 || rest[1] != 'help')) return null;
  final CtlCommandGroup? group = rest.isEmpty
      ? null
      : findCtlGroup(kServerCtlGroups, rest.first);
  if (!help) {
    if (group == null || group.find('') != null) return null;
    return io.fail(kExitUsage, _groupUsage(group));
  }
  io.out.writeln(group == null ? kCtlUsage : _groupUsage(group));
  return kExitOk;
}

/// `ctl` 子命令的参数表；所有动作的选项平铺在这一层（动词在 rest 里）。
ArgParser buildCtlParser() {
  final ArgParser parser = addJsonFlag(_buildBaseCtlParser());
  addCtlHostOptions(parser);
  addCtlDownloadOptions(parser);
  addCtlSrsOptions(parser);
  addAiRouteOptions(parser);
  return parser;
}

ArgParser _buildBaseCtlParser() => ArgParser()
  ..addFlag('help', abbr: 'h', negatable: false)
  ..addOption(
    'url',
    help: tr(
      'admin API 地址（缺省按配置推本机地址）',
      'Admin API address (defaults to the local address inferred from the config)',
    ),
  )
  ..addOption(
    'token',
    help: tr(
      'admin_token（缺省读配置）；远程时优先用环境变量 $kAdminTokenEnv，写在命令行会留在进程列表与 shell 历史里',
      'admin_token (defaults to the config value); for a remote server prefer the $kAdminTokenEnv environment variable, a command-line token stays in the process list and shell history',
    ),
  )
  ..addOption(
    'fingerprint',
    help: tr(
      'TLS 证书 SHA-256 指纹（缺省读本机服务端证书；互联模式下用它钉扎 host 证书）',
      'TLS certificate SHA-256 fingerprint (defaults to the local server certificate; in interconnect mode used to pin the host certificate)',
    ),
  )
  ..addOption(
    'interconnect',
    help: tr(
      '直连互联 host（运行中的 Fushi app）地址，如 https://127.0.0.1:38765（或 FUSHI_HOST_URL）',
      'Address of the interconnect host (a running Fushi app) to connect to directly, e.g. https://127.0.0.1:38765 (or FUSHI_HOST_URL)',
    ),
  )
  ..addOption(
    'password',
    help: tr(
      '互联 host 的密码 / token（或 FUSHI_HOST_PASSWORD）',
      'Password / token of the interconnect host (or FUSHI_HOST_PASSWORD)',
    ),
  )
  ..addOption(
    'grep',
    help: tr(
      'videos / books ls：只列标题 / id / 文件名包含该串的条目（不区分大小写）',
      'videos / books ls: only list entries whose title / id / file name contains this string (case-insensitive)',
    ),
  )
  ..addOption(
    'kind',
    help: tr(
      'libraries add：库类型 video | book | manga | audiobook',
      'libraries add: library kind video | book | manga | audiobook',
    ),
    defaultsTo: 'video',
  )
  ..addOption(
    'id',
    help: tr(
      'libraries add：库 id（缺省自动生成）',
      'libraries add: library id (generated automatically by default)',
    ),
  )
  ..addFlag(
    'purge',
    negatable: false,
    help: tr(
      'libraries rm：移除前回收文件已消失的条目',
      'libraries rm: reclaim entries whose files are gone before removing',
    ),
  )
  ..addFlag(
    'prune',
    negatable: true,
    help: tr(
      'scan：回收文件已消失的条目（缺省读配置）',
      'scan: reclaim entries whose files are gone (defaults to the config value)',
    ),
  )
  ..addOption(
    'title',
    help: tr('downloads add：任务标题', 'downloads add: task title'),
  )
  ..addOption(
    'media-kind',
    help: tr('downloads add：movie | tv', 'downloads add: movie | tv'),
    allowed: <String>['movie', 'tv'],
    defaultsTo: 'movie',
  )
  ..addOption('user', help: tr('anki login：用户名', 'anki login: user name'))
  ..addOption(
    'endpoint',
    help: tr(
      'anki login：自建同步服务器地址（缺省 AnkiWeb）',
      'anki login: self-hosted sync server address (defaults to AnkiWeb)',
    ),
  )
  ..addFlag(
    'accept-ankiweb',
    negatable: false,
    help: tr(
      'anki login：确认使用 AnkiWeb 的条款风险',
      'anki login: acknowledge the AnkiWeb terms risk',
    ),
  )
  ..addOption(
    'address',
    help: tr(
      'anki external：你电脑上 AnkiConnect 的地址（如 http://192.168.1.5:8765）',
      'anki external: AnkiConnect address on your computer (e.g. http://192.168.1.5:8765)',
    ),
  )
  ..addFlag(
    'with-key',
    negatable: false,
    help: tr(
      'anki external：从 stdin 或 FUSHI_ANKI_CONNECT_KEY 读 AnkiConnect 密钥',
      'anki external: read the AnkiConnect key from stdin or FUSHI_ANKI_CONNECT_KEY',
    ),
  )
  ..addFlag(
    'discard-unsynced',
    negatable: false,
    help: tr('anki logout：丢弃未同步的卡片', 'anki logout: discard unsynced cards'),
  )
  ..addFlag(
    'documents',
    defaultsTo: true,
    help: tr(
      'backup create：带上 documents/（--no-documents 只备份设置与状态）',
      'backup create: include documents/ (--no-documents backs up only settings and state)',
    ),
  )
  ..addOption(
    'lib',
    help: tr('upload：目标库根 id', 'upload: target library root id'),
  )
  ..addOption(
    'path',
    help: tr(
      'upload：库根下的相对目录（缺省放库根）',
      'upload: relative directory under the library root (defaults to the library root)',
    ),
  )
  ..addFlag(
    'follow',
    abbr: 'f',
    negatable: false,
    help: tr(
      'logs：持续输出新日志（Ctrl-C 退出）',
      'logs: keep printing new logs (Ctrl-C to exit)',
    ),
  );

/// 读配置、建客户端、执行一条 `ctl` 动作。退出码见 [runCtlAction]。
///
/// [io] 是这次调用的输出端（`cli.dart` 分发处按命令链建的那一个）。
Future<ExitCode> runCtl(
  File configFile,
  ArgResults command, {
  required CommandIo io,
  Map<String, String>? environment,
}) async {
  final ExitCode? help = _showHelp(command, io);
  if (help != null) return help;
  final String? url = command['url'] as String?;
  final Map<String, String> env = environment ?? Platform.environment;
  // 显式 --url 是 admin 模式，压过环境变量里的 FUSHI_HOST_URL。
  final String? interconnect = _flagOrEnv(
    command['interconnect'] as String?,
    url == null ? env['FUSHI_HOST_URL'] : null,
  );
  if (interconnect != null) {
    final AdminClient client;
    try {
      client = AdminClient.forInterconnect(
        url: interconnect,
        password:
            _flagOrEnv(
              command['password'] as String?,
              env['FUSHI_HOST_PASSWORD'],
            ) ??
            '',
        fingerprint: command['fingerprint'] as String?,
      );
    } on AdminApiException catch (ex) {
      return io.fail(kExitUsage, ex.message);
    } on FormatException catch (ex) {
      return io.fail(
        kExitUsage,
        tr(
          '无效的 --interconnect: ${ex.message}',
          'Invalid --interconnect: ${ex.message}',
        ),
      );
    }
    try {
      return await runCtlAction(client, command, out: io.out, err: io.err);
    } finally {
      client.close();
    }
  }
  final String? token = _flagOrEnv(
    command['token'] as String?,
    url == null ? null : env[kAdminTokenEnv],
  );
  final ServerConfig config;
  if (await configFile.exists()) {
    try {
      config = await ServerConfig.load(configFile);
    } on FormatException catch (ex) {
      return io.fail(
        kExitDataError,
        tr(
          '配置文件解析失败: ${ex.message}',
          'Failed to parse the config file: ${ex.message}',
        ),
      );
    }
  } else if (url != null && token != null) {
    // 远程用法：地址与凭据都显式给了，不需要本机配置。
    config = ServerConfig.defaults(dataDir: configFile.parent.path);
  } else {
    return io.fail(
      kExitNoInput,
      tr(
        '找不到配置文件 ${configFile.path}；用 --config 指定，或给 --url 并设环境变量 $kAdminTokenEnv（或 --token）',
        'Config file not found: ${configFile.path}; specify it with --config, or give --url and set $kAdminTokenEnv (or --token)',
      ),
    );
  }
  final AdminClient client;
  try {
    client = await AdminClient.fromConfig(
      config,
      url: url,
      token: token,
      fingerprint: command['fingerprint'] as String?,
    );
  } on AdminApiException catch (ex) {
    return io.fail(kExitUnavailable, ex.message);
  } on FormatException catch (ex) {
    return io.fail(
      kExitUsage,
      tr('无效的 --url: ${ex.message}', 'Invalid --url: ${ex.message}'),
    );
  }
  try {
    return await runCtlAction(
      client,
      command,
      out: io.out,
      err: io.err,
      localServer: url == null || url.trim().isEmpty,
    );
  } finally {
    client.close();
  }
}

String? _flagOrEnv(String? flag, String? env) {
  final String? f = flag?.trim();
  if (f != null && f.isNotEmpty) return f;
  final String? v = env?.trim();
  return v == null || v.isEmpty ? null : v;
}

/// 对一个现成的 [client] 执行 [command] 里的动作。
///
/// 退出码：0 成功；1 服务端拒绝（4xx/5xx，或返回 `ok: false`）；12 会用到 AI、还没决定由谁做
/// （带 `--ai-route`，或先 `ctl ai route-set`）；64 用法错误；
/// 69 连不上服务；75 冲突（409，状态变了再试）；77 鉴权失败（401）。
///
/// [readSecret] 读机密（Anki 密码），缺省先看环境变量再读 stdin 一行；
/// 机密绝不经 argv（会进 shell 历史与 `ps`）。
///
/// [localServer]：地址取自本机配置（没给 `--url`），服务端与这个命令看到的是同一个文件系统。
Future<ExitCode> runCtlAction(
  AdminClient client,
  ArgResults command, {
  required StringSink out,
  required StringSink err,
  String? Function(String envName)? readSecret,
  int uploadChunkBytes = kCtlUploadChunkBytes,
  Duration followInterval = const Duration(seconds: 2),
  bool Function()? keepFollowing,
  CtlTorrentFetcher? fetchTorrent,
  bool localServer = false,
  bool? interactive,
  Future<String?> Function()? readLine,
}) async {
  // ctl 动作自己的入口（测试与 [runCtl] 都从这里进）：输出端照样从命令本身定 json 位。
  final CommandIo io = CommandIo.forCommand(command, out: out, err: err);
  final ExitCode? help = _showHelp(command, io);
  if (help != null) return help;
  final List<String> rest = command.rest;
  if (rest.isEmpty) return io.fail(kExitUsage, kCtlUsage);
  final CtlCommandGroup? group = findCtlGroup(kServerCtlGroups, rest.first);
  if (group == null) {
    final String error = tr(
      '未知动作 "${rest.first}"',
      'Unknown action "${rest.first}"',
    );
    return io.fail(kExitUsage, '$error\n\n$kCtlUsage');
  }
  final resolved = group.resolve(rest.sublist(1));
  if (resolved == null) return io.fail(kExitUsage, _groupUsage(group));
  final String? grep = command['grep'] as String?;
  final CtlCommandSpec spec = resolved.spec;
  final String usage = [
    group.name,
    spec.name,
    spec.localizedUsage,
  ].where((String word) => word.isNotEmpty).join(' ');
  return runCtlCommand(
    spec: spec,
    context: _ServerContext(
      command,
      rest: resolved.rest,
      err: io.err,
      readSecret: readSecret ?? _readSecretDefault,
      uploadChunkBytes: uploadChunkBytes,
      followInterval: followInterval,
      keepFollowing: keepFollowing ?? () => true,
      fetchTorrent: fetchTorrent,
      localServer: localServer,
    ),
    io: io,
    connect: () async => client.interconnect && spec.usesAi
        ? InterconnectAiGate(client)
        : client,
    interactive: interactive ?? (stdin.hasTerminal && stdout.hasTerminal),
    readLine: readLine,
    usage: tr('用法: fushi_server ctl $usage', 'Usage: fushi_server ctl $usage'),
    filter: grep == null || grep.trim().isEmpty
        ? null
        : (Object? data) => grepRows(data, grep),
    defaultWrite: _renderGeneric,
  );
}

/// 多阶段命令的运行参数按调用传入，命令表本身没有可变状态。
class _ServerContext extends CtlCommandContext {
  _ServerContext(
    super.args, {
    required super.rest,
    required super.err,
    required super.readSecret,
    required this.uploadChunkBytes,
    required this.followInterval,
    required this.keepFollowing,
    required this.fetchTorrent,
    required this.localServer,
  }) : super(surface: CtlSurface.server);

  final int uploadChunkBytes;
  final Duration followInterval;
  final bool Function() keepFollowing;
  final CtlTorrentFetcher? fetchTorrent;

  /// 见 [runCtlAction]。
  final bool localServer;
}

/// `--grep`：列表响应（顶层数组）里只留 title / id / 文件名 / 路径包含 [needle] 的条目
/// （不区分大小写）。其它形状原样返回。
Object? grepRows(Object? response, String needle) {
  if (response is! List) return response;
  final String n = needle.trim().toLowerCase();
  bool hit(Object? row) {
    if (row is! Map) return '$row'.toLowerCase().contains(n);
    for (final String key in const <String>[
      'title',
      'id',
      'bookUid',
      'fileName',
      'path',
      'name',
      'collection',
    ]) {
      final Object? v = row[key];
      if (v != null && '$v'.toLowerCase().contains(n)) return true;
    }
    return false;
  }

  return response.where(hit).toList();
}

/// 与 WebUI 同一块大小（web_ui.dart 的 `CHUNK`）。
const int kCtlUploadChunkBytes = 8 * 1024 * 1024;

/// `ctl upload`：按 README「上传协议」分块 PUT，先 GET 已收字节数实现断点续传。
Future<ExitCode> _upload(
  CtlCommandContext ctx,
  CtlConnect connect,
  CommandIo io,
) async {
  final int chunkBytes = (ctx as _ServerContext).uploadChunkBytes;
  final ArgResults command = ctx.args;
  final List<String> files = ctx.rest;
  final String? library = command['lib'] as String?;
  if (files.isEmpty || library == null || library.trim().isEmpty) {
    throw CtlUsageError(tr('请指定文件和 --lib', 'Specify files and --lib'));
  }
  final String dir = ((command['path'] as String?) ?? '').replaceAll(
    RegExp(r'^/+|/+$'),
    '',
  );
  for (final String local in files) {
    if (!File(local).existsSync()) {
      return io.fail(
        kExitNoInput,
        tr('找不到文件: $local', 'File not found: $local'),
      );
    }
  }
  final AdminClient client = await connect() as AdminClient;
  final String statusPath = AdminEndpoints.uploadStatus.fillPath();
  final String uploadPath = AdminEndpoints.upload.fillPath();
  final List<Map<String, Object?>> results = <Map<String, Object?>>[];
  for (final String local in files) {
    final File file = File(local);
    final String name = file.uri.pathSegments.last;
    final String rel = dir.isEmpty ? name : '$dir/$name';
    final Map<String, String> query = <String, String>{
      'library': library.trim(),
      'path': rel,
    };
    try {
      final int size = await file.length();
      final Object? status = await client.get(statusPath, query: query);
      int offset = status is Map && status['received'] is int
          ? status['received'] as int
          : 0;
      // 没落地的 `.part` 比这个文件还长：是别的文件留下的，从头传。
      if (status is Map && status['partial'] == true && offset >= size) {
        offset = 0;
      }
      if (size == 0) {
        await client.sendBytes(
          AdminEndpoints.upload.method,
          uploadPath,
          query: query,
          bytes: const <int>[],
          headers: const <String, String>{'Content-Range': 'bytes 0-0/0'},
        );
      } else if (offset >= size) {
        io.err.writeln(
          tr(
            '$rel: 服务端已有完整文件，跳过',
            '$rel: the server already has the complete file, skipping',
          ),
        );
      } else {
        final RandomAccessFile raf = await file.open();
        try {
          while (offset < size) {
            final int end = offset + chunkBytes < size
                ? offset + chunkBytes
                : size;
            await raf.setPosition(offset);
            final List<int> chunk = await raf.read(end - offset);
            final Object? r = await client.sendBytes(
              AdminEndpoints.upload.method,
              uploadPath,
              query: query,
              bytes: chunk,
              headers: <String, String>{
                'Content-Range': 'bytes $offset-${end - 1}/$size',
              },
            );
            final Object? received = r is Map ? r['received'] : null;
            if (received is! int || received <= offset) {
              throw AdminApiException(
                1,
                tr(
                  '服务端没有推进已收字节数（$received），停止以免死循环',
                  'The server did not advance the received byte count ($received); stopping to avoid an endless loop',
                ),
              );
            }
            offset = received;
            io.err.write(
              '\r$rel  ${(offset * 100 / size).toStringAsFixed(1)}%   ',
            );
            if (r is Map && r['complete'] == true) break;
          }
          io.err.writeln();
        } finally {
          await raf.close();
        }
      }
      results.add(<String, Object?>{'file': local, 'path': rel, 'bytes': size});
      if (!io.json) {
        io.out.writeln(
          tr('已上传 $local → $library:$rel', 'Uploaded $local -> $library:$rel'),
        );
      }
    } on AdminApiException catch (ex) {
      // 连不上 / 鉴权失败 / 暂不可用是整条命令断在这里，保留原因码（脚本据此重新登录或稍后
      // 重试，已传的在 uploaded 里）；只有服务端拒了这一个文件才按部分成功算。
      final ExitCode reason = CliOutcome.exitCodeFor(ex);
      return io.fail(
        reason == kExitFailure
            ? batchExitCode(
                done: results.length,
                failed: files.length - results.length,
              )
            : reason,
        tr('\n$rel 上传失败: $ex', '\n$rel upload failed: $ex'),
        extra: <String, Object?>{if (results.isNotEmpty) 'uploaded': results},
      );
    }
  }
  if (io.json) {
    io.writeJson(<String, Object?>{'uploaded': results});
  }
  return kExitOk;
}

/// `ctl logs -f`：轮询 `/logs`，只打印新出现的行；`--json` 时一行一个 `{"line": …}`，断开时
/// 最后一行是失败文档。
Future<ExitCode> _followLogs(
  CtlCommandContext ctx,
  CtlConnect connect,
  CommandIo io,
) async {
  final _ServerContext options = ctx as _ServerContext;
  const OpSpec logs = AdminEndpoints.logs;
  final String path = logs.fillPath();
  final CtlTransport transport = await connect();
  List<String> previous = const <String>[];
  while (true) {
    final Object? response;
    try {
      response = await transport.call(logs.method, path);
    } on AdminApiException catch (ex) {
      return io.fail(
        CliOutcome.exitCodeFor(ex),
        tr('${logs.method} $path 失败: $ex', '${logs.method} $path failed: $ex'),
      );
    }
    final Object? raw = response is Map ? response['lines'] : null;
    final List<String> current = raw is List
        ? raw.map((Object? l) => '$l').toList()
        : const <String>[];
    for (final String line in newLogLines(previous, current)) {
      io.out.writeln(
        io.json ? jsonLine(<String, Object?>{'line': line}) : line,
      );
    }
    previous = current;
    if (!options.keepFollowing()) return kExitOk;
    await Future<void>.delayed(options.followInterval);
  }
}

/// 服务端日志是滑动窗口（最近 N 行）：找 [previous] 的最长后缀与 [current] 的前缀重合，
/// 重合之后的就是新行。没有重合（两次轮询之间滚过了整个窗口）就全部算新。
List<String> newLogLines(List<String> previous, List<String> current) {
  final int maxOverlap = previous.length < current.length
      ? previous.length
      : current.length;
  for (int k = maxOverlap; k > 0; k--) {
    bool same = true;
    for (int i = 0; i < k; i++) {
      if (previous[previous.length - k + i] != current[i]) {
        same = false;
        break;
      }
    }
    if (same) return current.sublist(k);
  }
  return current;
}

String? _readSecretDefault(String envName) {
  final String? env = Platform.environment[envName];
  if (env != null && env.isNotEmpty) return env;
  if (stdin.hasTerminal) {
    stderr.write(tr('密码: ', 'Password: '));
    stdin.echoMode = false;
    try {
      return stdin.readLineSync();
    } finally {
      stdin.echoMode = true;
      stderr.writeln();
    }
  }
  return stdin.readLineSync();
}

// 下面的参数转换同时用于 admin 及互联代理命令。
Map<String, Object?> _jsonObject(String text) {
  try {
    final Object? decoded = jsonDecode(text);
    if (decoded is Map<String, Object?>) return decoded;
    throw CtlUsageError(tr('要求 JSON 对象', 'Expected a JSON object'));
  } on FormatException catch (e) {
    throw CtlUsageError(
      tr('JSON 解析失败: ${e.message}', 'Failed to parse JSON: ${e.message}'),
    );
  }
}

String _segment(CtlCommandContext ctx, [int index = 0]) =>
    adminPathSegment(ctx.positional(index, 'id'));

bool _onOff(CtlCommandContext ctx, [int index = 0]) =>
    switch (ctx.positional(index, 'on|off')) {
      'on' => true,
      'off' => false,
      _ => throw CtlUsageError(tr('请指定 on 或 off', 'Expected on or off')),
    };

CtlRequestSpec _raw(CtlCommandContext ctx) => _rawRequest(ctx, host: false);
CtlRequestSpec _host(CtlCommandContext ctx) => _rawRequest(ctx, host: true);

CtlRequestSpec _rawRequest(CtlCommandContext ctx, {required bool host}) {
  final String method = ctx.positional(0, 'method').toUpperCase();
  final String path = ctx.positional(1, 'path');
  if (!const <String>{'GET', 'POST', 'PUT', 'DELETE'}.contains(method) ||
      !host && !path.startsWith('$_api/')) {
    throw CtlUsageError(tr('无效的方法或路径', 'Invalid method or path'));
  }
  final Uri? parsed = Uri.tryParse(
    host ? path.replaceFirst(RegExp(r'^/?(api/)?'), '') : path,
  );
  if (parsed == null) throw CtlUsageError(tr('无效的路径', 'Invalid path'));
  return CtlRequestSpec(
    method,
    host ? '$kHostProxy/${parsed.path}' : parsed.path,
    body: ctx.positionalCount < 3
        ? null
        : _jsonObject(ctx.positional(2, 'json')),
    query: parsed.queryParameters.isEmpty ? null : parsed.queryParameters,
  );
}

// ── 输出 ───────────────────────────────────────────────────────────────

String _scalar(Object? value) => switch (value) {
  null => '-',
  String() || num() || bool() => terminalCell(value),
  _ => jsonLine(value),
};

void _renderGeneric(Object? response, StringSink out) {
  if (response is Map && response.length == 1 && response['ok'] == true) {
    out.writeln('ok');
  } else if (response is Map) {
    _renderKeyValues(response, out);
  } else if (response != null) {
    out.writeln(formatJson(response));
  }
}

void _renderKeyValues(Map<dynamic, dynamic> map, StringSink out) {
  if (map.isEmpty) return;
  final int width = map.keys
      .map((Object? k) => '$k'.length)
      .reduce((int a, int b) => a > b ? a : b);
  map.forEach((Object? key, Object? value) {
    out.writeln('${'$key:'.padRight(width + 2)}${_scalar(value)}');
  });
}

void _renderStatus(Object? response, StringSink out) {
  if (response is! Map) return _renderGeneric(response, out);
  _renderKeyValues(response, out);
}

/// 只打印字幕来源那一块（开关 / 设过没有 / 是否生效；凭据本来就不在响应里）。
void _renderSubtitleProviders(Object? response, StringSink out) {
  final Object? providers = response is Map
      ? response['subtitleProviders']
      : null;
  if (providers is! Map) return _renderGeneric(response, out);
  providers.forEach((Object? id, Object? state) {
    if (state is! Map) return;
    out.writeln(
      '${'$id'.padRight(14)}enabled=${state['enabled']} '
      'apiKeySet=${state['apiKeySet']} active=${state['active']}'
      '${state['apiKeyFromEnv'] == true ? ' (env key wins)' : ''}',
    );
  });
}

void _renderLogs(Object? response, StringSink out) {
  final Object? lines = response is Map ? response['lines'] : null;
  if (lines is! List) return _renderGeneric(response, out);
  for (final Object? line in lines) {
    out.writeln('$line');
  }
}

/// `pairing link`：一行链接 + 有效期，链接单独成行方便复制 / 管道。
void _renderPairLink(Object? response, StringSink out) {
  if (response is! Map || response['uri'] == null) {
    return _renderGeneric(response, out);
  }
  out.writeln(response['uri']);
  final Object? ttl = response['expiresInSeconds'];
  if (ttl is num) {
    out.writeln(
      tr(
        '（${ttl.toInt()} 秒内有效，只能用一次）',
        '(valid for ${ttl.toInt()} s, single use)',
      ),
    );
  }
}

/// `pairing extensions add`：token 单独成行方便复制 / 管道，只在这一次显示。
void _renderIssuedExtensionToken(Object? response, StringSink out) {
  if (response is! Map || response['token'] == null) {
    return _renderGeneric(response, out);
  }
  out.writeln(response['token']);
  out.writeln(
    tr(
      '（${_scalar(response['name'])}，id ${response['id']}；只显示这一次，填进扩展的「Token（API 密钥）」）',
      '(${_scalar(response['name'])}, id ${response['id']}; shown only once, paste it into "Token (API key)" in the extension)',
    ),
  );
  out.writeln(
    tr(
      '填进「主机或地址」的地址、扩展此刻连不连得上、卡片去哪：fushi_server ctl pairing extensions',
      'For the "Host or address" field, whether the extension can connect, and where cards go: fushi_server ctl pairing extensions',
    ),
  );
}

/// `pairing extensions`：一行一枚 token，再说扩展该填什么地址、此刻连不连得上、制的卡去哪（与 WebUI「连接
/// 浏览器扩展」同一份事实）。
void _renderExtensionTokens(Object? response, StringSink out) {
  if (response is! Map) return _renderGeneric(response, out);
  _renderList('tokens', response, out);
  if (response['connection'] case final Map<Object?, Object?> c) {
    _renderExtensionConnection(c, out);
  }
  if (response['mining'] case final Map<Object?, Object?> m) {
    _renderExtensionMining(m, out);
  }
}

void _renderExtensionConnection(Map<Object?, Object?> c, StringSink out) {
  if (c['running'] == false) {
    out.writeln(
      tr(
        '! 互联服务没在运行，扩展现在连不上',
        '! The interconnect service is not running, so the extension cannot connect right now',
      ),
    );
    return;
  }
  final Object? listed = c['publicUrls'];
  final List<Object?> urls = listed is List ? listed : const <Object?>[];
  final bool tls = c['tls'] == true;
  final bool loopbackOnly = c['loopbackOnly'] == true;
  if (urls.isNotEmpty) {
    out.writeln(
      '${tr('公网地址', 'Public addresses')}: ${urls.map(_scalar).join('  ')}',
    );
  }
  if (!tls) {
    final String host = loopbackOnly
        ? '127.0.0.1'
        : tr('<服务端 IP>', '<server IP>');
    out.writeln(
      '${tr('服务端地址', 'Server address')}: http://$host:${_scalar(c['port'])}'
      '${tr('（不加密，只在可信的家庭网络里用）', ' (not encrypted, only for a trusted home network)')}',
    );
    if (c['inContainer'] == true) {
      out.writeln(
        tr(
          '  容器里：改过端口映射的宿主机一侧（FUSHI_SYNC_PORT）就用那个端口',
          '  In a container: if you changed the host side of the port mapping (FUSHI_SYNC_PORT), use that port',
        ),
      );
    }
  } else if (urls.isEmpty) {
    out.writeln(
      tr(
        '! 本机用自签证书提供 HTTPS，浏览器扩展连不上：用反向代理换成浏览器信任的证书并填写公网地址，或只在可信的家庭网络里关掉 TLS',
        '! This server uses a self-signed certificate, so the browser extension cannot connect: put a certificate the browser trusts in front with a reverse proxy and set the public address, or turn TLS off on a trusted home network only',
      ),
    );
  }
  if (loopbackOnly && urls.isEmpty) {
    out.writeln(
      tr(
        '! 互联服务只监听本机，只有服务端那台机器上的浏览器连得上：要从别的电脑连，改绑定地址并重启',
        '! The interconnect service only listens on this machine, so only a browser on the server itself can connect: to connect from another computer, change the bind address and restart',
      ),
    );
  }
  if (c['ignoredUrls'] case final List<Object?> ignored) {
    for (final Object? u in ignored) {
      if (u is! Map) continue;
      out.writeln(
        tr(
          '! 扩展用不了公网地址 ${_scalar(u['url'])}：${_extensionUrlReason(u['reason'])}',
          '! The extension cannot use the public address ${_scalar(u['url'])}: ${_extensionUrlReason(u['reason'])}',
        ),
      );
    }
  }
}

/// `ignoredUrls[].reason`（`ExtensionUrlProblem.code`）的说法；认不出的码原样打印。
String _extensionUrlReason(Object? code) => switch (code) {
  'path' => tr('扩展只认不带路径的地址', 'it needs an address without a path'),
  'plain_http' => tr(
    '服务端开着 TLS，不接受 http 连接',
    'TLS is on, so the server does not accept http connections',
  ),
  'ip_certificate' => tr(
    '用 IP 的 https 地址拿到的是服务端自己的自签证书，浏览器不信任',
    'an https address with an IP gets the server\'s own self-signed certificate, which the browser does not trust',
  ),
  'invalid' => tr('不是 http / https 地址', 'it is not an http or https address'),
  _ => _scalar(code),
};

void _renderExtensionMining(Map<Object?, Object?> m, StringSink out) {
  final bool ready = m['ready'] == true;
  out.writeln(switch (m['destination']) {
    'anki' when ready => tr(
      '制卡：写进这台服务端的 Anki，再随同步账号到桌面 Anki',
      'Cards: saved to Anki on this server, then synced to desktop Anki through the sync account',
    ),
    'review' when ready => tr(
      '制卡：加进这台服务端的 Fushi 复习',
      'Cards: added to Fushi review on this server',
    ),
    'anki' => tr(
      '! 制卡会失败：卡要进这台服务端的 Anki，而那边还没登录同步账号，或没选好牌组、笔记类型和字段（ctl anki）',
      '! Saving cards fails for now: they go to Anki on this server, and it is not signed in to a sync account yet, or the deck, note type and fields are not chosen (ctl anki)',
    ),
    'review' => tr(
      '! 制卡会失败：Fushi 复习的数据正在升级或升级没成功（ctl srs migration）',
      '! Saving cards fails for now: Fushi review data is being upgraded, or the upgrade did not finish (ctl srs migration)',
    ),
    _ => tr(
      '! 能查词，但制的卡还没有地方放：登录 Anki 同步账号并选好牌组（ctl anki），或勾选复习配置文件（ctl srs add）',
      '! Lookups work, but cards have nowhere to go yet: sign in to an Anki sync account and choose a deck (ctl anki), or serve a review profile (ctl srs add)',
    ),
  });
}

void _renderPairing(Object? response, StringSink out) {
  if (response is! Map) return _renderGeneric(response, out);
  final Object? pending = response['pending'];
  if (pending is Map) {
    out.writeln(
      tr(
        '待确认: PIN ${pending['pin']}  ${_scalar(pending['deviceName'])}  '
            '${_scalar(pending['remoteAddress'])}',
        'Pending: PIN ${pending['pin']}  ${_scalar(pending['deviceName'])}  '
            '${_scalar(pending['remoteAddress'])}',
      ),
    );
  }
  _renderList('peers', response, out);
}

/// `srs migration [status|start|cancel]`：代际状态、步骤进度、上次结论与处置说明，再列各份 profile 的状态。
void _renderSrsMigration(Object? response, StringSink out) {
  final Object? g = response is Map ? response['generation'] : null;
  if (g is! Map) return _renderGeneric(response, out);
  out.writeln(
    '${tr('状态', 'State')}: ${g['state']}'
    '${g['code'] == null ? '' : ' (${g['code']})'}',
  );
  if (g['step'] != null) {
    out.writeln(
      '${tr('步骤', 'Step')}: ${g['step']} ${g['done']}/${g['total']}'
      '${g['cancelRequested'] == true ? tr('（已请求叫停）', ' (cancel requested)') : ''}',
    );
  }
  if (g['verdict'] != null) {
    out.writeln(
      '${tr('上次结论', 'Last verdict')}: ${g['verdict']}'
      '${g['finishedAt'] == null ? '' : '  ${g['finishedAt']}'}',
    );
  }
  if (g['reason'] != null) out.writeln('${tr('原因', 'Reason')}: ${g['reason']}');
  if (g['reportPath'] != null) {
    out.writeln('${tr('报告', 'Report')}: ${g['reportPath']}');
  }
  if (g['advice'] != null) out.writeln('${tr('处置', 'Advice')}: ${g['advice']}');
  final Object? profiles = response is Map ? response['profiles'] : null;
  if (profiles is List) {
    for (final Object? p in profiles) {
      if (p is Map) out.writeln('  ${p['uid']}  [${p['state']}]');
    }
  }
}

/// `srs devices` / `srs trust|reject`：每份 profile 一段，还没信任的设备一行一台。
void _renderSrsDevices(Object? response, StringSink out) {
  if (response is! Map) return _renderGeneric(response, out);
  void line(Object? d) {
    if (d is! Map) return;
    final String trust = switch (d['trust']) {
      'pending' => tr('待确认', 'pending'),
      'rejected' => tr('已拒绝', 'rejected'),
      _ => tr('已信任', 'trusted'),
    };
    final String name = '${d['name'] ?? ''}'.isEmpty
        ? tr('未命名设备', 'Unnamed device')
        : '${terminalCell(d['name'])}${'${d['app'] ?? ''}'.isEmpty ? '' : ' (Fushi ${terminalCell(d['app'])})'}';
    final Object? since = d['trustSince'];
    out.writeln(
      '  ${d['device']}  [$trust]  $name  '
      '${tr('扣着 ${d['heldDeletes']} 条删除、${d['heldPurges']} 条彻底清除', 'holding ${d['heldDeletes']} deletes, ${d['heldPurges']} purges')}'
      '${since is num ? tr('  首次出现 ${DateTime.fromMillisecondsSinceEpoch(since.toInt()).toIso8601String()}', '  first seen ${DateTime.fromMillisecondsSinceEpoch(since.toInt()).toIso8601String()}') : ''}',
    );
  }

  void profile(Object? p) {
    if (p is! Map) return;
    final String name = '${p['name'] ?? ''}';
    out.writeln(name.isEmpty ? '${p['uid']}' : '$name (${p['uid']})');
    final Object? untrusted = p['untrusted'];
    if (untrusted is! List || untrusted.isEmpty) {
      out.writeln(tr('  （没有待确认的设备）', '  (no devices waiting)'));
      return;
    }
    untrusted.forEach(line);
  }

  final Object? device = response['device'];
  if (device is Map) {
    out.writeln(
      device['trust'] == 'trusted'
          ? tr('已信任 ${device['device']}', 'Trusted ${device['device']}')
          : tr('已拒绝 ${device['device']}', 'Rejected ${device['device']}'),
    );
    profile(response['profile']);
    return;
  }
  final Object? profiles = response['profiles'];
  if (profiles is! List) return _renderGeneric(response, out);
  if (profiles.isEmpty) {
    out.writeln(tr('  （没有可用的复习配置文件）', '  (no review profile available)'));
  }
  profiles.forEach(profile);
}

/// `downloads subtitles <id>`：一行一条字幕行。
void _renderJobSubtitles(Object? response, StringSink out) {
  final Object? rows = response is Map ? response['subtitles'] : null;
  if (rows is! List) return _renderGeneric(response, out);
  if (rows.isEmpty) {
    out.writeln(tr('  （空）', '  (empty)'));
    return;
  }
  for (final Object? row in rows) {
    if (row is! Map) continue;
    final List<String> cells = <String>[
      '${row['provider']}',
      '[${row['status']}]',
      if (row['language'] != null) '${row['language']}',
      if (row['episode'] case final num episode)
        videoEpisodeToken(
          row['season'] is num ? (row['season'] as num).toInt() : 1,
          episode.toInt(),
        ),
      _scalar(row['originalFileName']),
      if (row['finalPath'] != null) '→ ${row['finalPath']}',
      if (row['error'] != null) '! ${row['error']}',
    ];
    out.writeln('  ${cells.join('  ')}');
  }
}

void _renderModels(Object? response, StringSink out) {
  if (response is! Map) return _renderGeneric(response, out);
  out.writeln('ASR:');
  _renderRows(response['asr'], out, idKeys: const <String>['tag']);
  out.writeln('OCR:');
  _renderRows(response['ocrModels'], out, idKeys: const <String>['key']);
}

/// 渲染 `{<key>: [...]}` 形状的列表响应；其余字段（capability 之类）不展开，`--json` 可看全量。
void _renderBackups(Object? response, StringSink out) {
  if (response is! Map) return _renderGeneric(response, out);
  if (response['running'] != null) {
    out.writeln(
      tr('进行中: ${response['running']}', 'In progress: ${response['running']}'),
    );
  }
  if (response['lastError'] != null) {
    out.writeln(
      tr(
        '上次失败: ${response['lastError']}',
        'Last failure: ${response['lastError']}',
      ),
    );
  }
  final Object? items = response['items'];
  if (items is! List || items.isEmpty) {
    out.writeln(tr('（没有备份）', '(no backups)'));
    return;
  }
  for (final Object? item in items) {
    if (item is Map) {
      out.writeln(
        tr(
          '${item['name']}  ${item['kind'] ?? ''}  ${item['bytes']} 字节',
          '${item['name']}  ${item['kind'] ?? ''}  ${item['bytes']} bytes',
        ),
      );
    }
  }
}

/// `progress-only ls`：条数 / 上限，再每条一行「种类  键  位置  最后更新」。
void _renderProgressOnly(Object? response, StringSink out) {
  if (response is! Map) return _renderGeneric(response, out);
  if (response['supported'] == false) {
    out.writeln(
      tr(
        '本机的互联库服务不支持仅进度记录',
        "This server's interconnect library service does not support progress-only records",
      ),
    );
    return;
  }
  out.writeln(
    tr(
      '记录数 ${response['count']} / ${response['limit']}',
      'Records: ${response['count']} / ${response['limit']}',
    ),
  );
  final Object? records = response['records'];
  if (records is! List || records.isEmpty) {
    out.writeln(tr('  （空）', '  (empty)'));
    return;
  }
  for (final Object? r in records) {
    if (r is! Map) continue;
    final Object? updated = r['updatedAtMs'];
    final String when = updated is int
        ? DateTime.fromMillisecondsSinceEpoch(updated).toIso8601String()
        : '-';
    out.writeln(
      '  ${r['kind']}  ${r['key']}${_progressOnlyTitle(r)}  '
      '${progressOnlyPositionText(r)}  $when',
    );
  }
}

/// 在线源漫画记录的作品名（书键是哈希）：`  「名字」`；没有名字的记录与其它种类为空串。
String _progressOnlyTitle(Map<Object?, Object?> record) {
  final Object? title = record['title'];
  return title is String && title.isNotEmpty ? '  「$title」' : '';
}

/// 一条 progress-only 记录的位置：书 `§<节序号> +<偏移>`（节序号从 1 数），有声书 / 视频 `h:mm:ss`，
/// 在线源漫画「N 章 · 已读 M」。
String progressOnlyPositionText(Map<Object?, Object?> record) {
  if (record['kind'] == 'manga_chapters') {
    final Object? chapters = record['chapterCount'];
    final Object? read = record['readChapterCount'];
    final String n = chapters is int ? '$chapters' : '-';
    final String m = read is int ? '$read' : '-';
    return tr('$n 章 · 已读 $m', '$n ch · $m read');
  }
  if (record['kind'] == 'book') {
    final Object? section = record['sectionIndex'];
    final Object? offset = record['normCharOffset'];
    return '§${section is int ? section + 1 : '-'} +${offset ?? '-'}';
  }
  final Object? ms = record['positionMs'];
  if (ms is! int) return '-';
  final int total = ms < 0 ? 0 : ms ~/ 1000;
  final int h = total ~/ 3600;
  final String m = (total % 3600 ~/ 60).toString().padLeft(h > 0 ? 2 : 1, '0');
  final String sec = (total % 60).toString().padLeft(2, '0');
  return h > 0 ? '$h:$m:$sec' : '$m:$sec';
}

void _renderList(String key, Object? response, StringSink out) {
  if (response is Map && response['error'] != null) {
    out.writeln('! ${response['error']}');
  }
  final Object? rows = response is Map ? response[key] : null;
  if (rows is! List) return _renderGeneric(response, out);
  _renderRows(rows, out);
  if (response is Map && response['purge'] is Map) {
    out.writeln('purge: ${jsonLine(response['purge'])}');
  }
}

const List<String> _idKeys = <String>[
  'id',
  'jobId',
  'subscriptionId',
  'peerId',
  'profileId',
  'tag',
  'key',
];
const List<String> _labelKeys = <String>[
  'title',
  'name',
  'deviceName',
  'path',
  'query',
];
const List<String> _stateKeys = <String>[
  'state',
  'status',
  'phase',
  'kind',
  'ready',
  'enabled',
];

void _renderRows(
  Object? rows,
  StringSink out, {
  List<String> idKeys = _idKeys,
}) {
  if (rows is! List || rows.isEmpty) {
    out.writeln(tr('  （空）', '  (empty)'));
    return;
  }
  for (final Object? row in rows) {
    if (row is! Map) {
      out.writeln('  ${_scalar(row)}');
      continue;
    }
    String? pick(List<String> keys) {
      for (final String k in keys) {
        final Object? v = row[k];
        // 布尔状态写成词，`[false]` 看不出是哪个字段。
        if (v is bool) {
          return k == 'ready' ? (v ? 'ready' : 'missing') : (v ? k : 'no-$k');
        }
        if (v != null) return terminalCell(v);
      }
      return null;
    }

    final List<String> cells = <String>[
      pick(idKeys) ?? '-',
      if (pick(_stateKeys) case final String state) '[$state]',
      if (pick(_labelKeys) case final String label) label,
      if (row['error'] != null) '! ${row['error']}',
    ];
    out.writeln('  ${cells.join('  ')}');
  }
}
