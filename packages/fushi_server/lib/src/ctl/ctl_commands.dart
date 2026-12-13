/// `fushi_server ctl`：经 admin API 操作**正在运行**的 `fushi_server serve`。
///
/// 与其它子命令的分工：`scan` / `status` / `pair` 等是离线命令，直接开数据库，
/// 适合服务没跑的时候；`ctl` 只发 HTTP，不碰数据库、不起 host，适合服务在跑、
/// 想从脚本 / 另一台机器上改它的时候（扫描进度、下载队列、订阅、模型下载
/// 这些状态只活在运行中的进程里，离线命令看不到）。
///
/// ```
/// fushi_server ctl status
/// fushi_server ctl logs
/// fushi_server ctl pairing [ls] | pairing link | pairing revoke <peerId> | pairing owner <peerId> on|off
/// fushi_server ctl libraries [ls] | libraries add <path> [--kind video|book|manga|audiobook] [--id x]
///                                 | libraries rm <id> [--purge]
/// fushi_server ctl scan [--prune | --no-prune]
/// fushi_server ctl tasks [ls] | tasks get <taskId>
/// fushi_server ctl jobs [ls] | jobs rm <id>
/// fushi_server ctl downloads [ls] | downloads add <magnet> --title t [--media-kind movie|tv]
///                                 | downloads cancel|retry|rm <id>
/// fushi_server ctl subscriptions [ls] | subscriptions add '<json>' | subscriptions check [id]
///                                     | subscriptions enable|disable|rm <id>
/// fushi_server ctl models [ls] | models pull <ja|en|…|ocr|ocr:key>
/// fushi_server ctl settings [get] | settings set '<json>'
/// fushi_server ctl resource-indexers [get] | resource-indexers set '<json>'
/// fushi_server ctl anki [status] | anki sync|refresh|run|retry | anki landing on|off
///                     | anki login --user u [--endpoint e] [--accept-ankiweb]（密码读 stdin）
///                     | anki logout [--discard-unsynced] | anki config '<json>'
/// fushi_server ctl profiles [ls] | profiles share|rm <id>
/// fushi_server ctl progress-only [ls] | progress-only rm <book|audiobook|video|manga_chapters> <key> --yes
/// fushi_server ctl p2p
/// fushi_server ctl raw <GET|POST|PUT|DELETE> </api/admin/...> ['<json>']
/// ```
///
/// 公共选项：`--url` / `--token` / `--fingerprint` 覆盖配置推出的地址与凭据，
/// `--json` 原样输出服务端 JSON（脚本用）。
///
/// 互联模式：`--interconnect <url> --password <host token>`（或环境变量
/// `FUSHI_HOST_URL` / `FUSHI_HOST_PASSWORD`）直连一台**互联 host**——正在运行的
/// Fushi app（设置 → 互联 → 本机作为 host）或 fushi_server 的互联端口——而不是
/// fushi_server 的 admin 面。下载 / 视频 / 书 / 刮削等经互联接口的动作照常可用，
/// 只有 fushi_server 才有的 admin 动作（status / libraries / models / anki…）报用法错误。
library;

import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:fushi_engine/media/video/video_library_naming.dart'
    show videoEpisodeToken;
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/ctl/admin_client.dart';
import 'package:fushi_server/src/ctl/ctl_device_backup_commands.dart';
import 'package:fushi_server/src/ctl/ctl_download_commands.dart';
import 'package:fushi_server/src/ctl/ctl_host_commands.dart';
import 'package:fushi_server/src/ctl/ctl_srs_commands.dart';
import 'package:fushi_cli/cli_output.dart';

/// `ctl` 子命令的参数表；所有动作的选项平铺在这一层（动词在 rest 里）。
ArgParser buildCtlParser() {
  final ArgParser parser = addJsonFlag(_buildBaseCtlParser());
  addCtlHostOptions(parser);
  addCtlDownloadOptions(parser);
  addCtlSrsOptions(parser);
  return parser;
}

ArgParser _buildBaseCtlParser() => ArgParser()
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
      'admin_token（缺省读配置）',
      'admin_token (defaults to the config value)',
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

/// 短别名 → 规范动作名。
const Map<String, String> _aliases = <String, String>{
  'pair': 'pairing',
  'lib': 'libraries',
  'dl': 'downloads',
  'sub': 'subscriptions',
  'indexers': 'resource-indexers',
  'profile': 'profiles',
  'backups': 'backup',
  'config': 'settings',
};

/// `ctl` 的用法说明。
String get kCtlUsage => tr(
  '''
fushi_server ctl <action> [args] [--url u] [--token t] [--fingerprint fp] [--json]
fushi_server ctl <action> [args] --interconnect https://127.0.0.1:38765 --password <host token>
    （直连运行中的 Fushi app 的互联 host；也可用 FUSHI_HOST_URL / FUSHI_HOST_PASSWORD。
     https 自签证书只对这一个显式地址放行，给 --fingerprint 则按指纹钉扎）

  status                                   运行状态
  logs [-f|--follow]                       最近日志（-f 持续跟随）
  pairing [ls] | revoke <peerId>           已配对设备 / 待确认 PIN
  pairing link                             出一次性配对链接（对端 `fushi_cli peer pair <链接> --yes`）
  pairing owner <peerId> on|off            标记 / 取消「我的设备」（可跟随本机排行榜账户自动登录）
  libraries [ls] | add <path> [--kind video|book|manga|audiobook] [--id x] | rm <id> [--purge]
  libraries contents [ls] | contents rm book|video <id>
                                           服务端提供给配对设备的全部内容（设备推送 / 扫描根 / 代下载）；
                                           只有设备推送的能删，其它已配对设备下次同步也会删除
  scan [--prune|--no-prune]                触发一次库扫描（后台进行，回 taskId）
  tasks [ls] | get <taskId>                后台动作（扫描 / 补刮 / AI 识别 / 拉模型）的状态；重启后清空
  jobs [ls] | rm <id>                      通用任务（ASR 等）
  downloads [ls] | cancel|retry|rm <id> | subtitles <id>
  downloads add --title t (<magnet> | --magnet m | --torrent <路径|URL>) [--select <正则>]... [--index n]...
                [--year y] [--provider anidb|mal|tmdb --external-id id] [--media-kind movie|tv]
                [--subtitle-policy none|bestEffort|required]
  downloads add --torrent <路径|URL> --list-files     列出 .torrent 文件（下标 / 大小 / 路径）
  subscriptions [ls] | add '<json>' | check [id] | enable|disable|rm <id>
  models [ls] | pull <语言 tag|ocr|ocr:key>
  settings [get] | set '<json>'
  settings subtitle-key opensubtitles|subdl|jimaku [clear]
                                           存 / 清在线字幕来源的 key（key 从 stdin 或
                                           FUSHI_<来源>_API_KEY 读，不进 argv；不回显）
  settings subtitle-source opensubtitles|subdl|jimaku on|off
  resource-indexers [get] | set '<json>'
  anki [status] | sync | refresh | run | retry | landing on|off | config '<json>'
       login --user u [--endpoint e] [--accept-ankiweb]   密码从 stdin 或 FUSHI_ANKI_PASSWORD 读
       logout [--discard-unsynced]
  srs [status] | profiles                  复习库：状态 / 同步目录里能选的 profile
  srs decks | notes [搜索] | note <id> | stats | conflicts [--srs-profile <uid>]
                                           复习库内容；冲突处理 / 重复合并 / 批量改笔记见 `srs help`
  srs add|remove|default <uid> | off       提供哪几份 profile（off = 全部不提供）
  srs sync [<uid>] | ankiconnect on|off    立即同步 / AnkiConnect 监听（默认关）
  srs config '<json>'                      其余配置（rolloverHour、miningTarget、miningDecks、profileNames、rwkvModel、ankiConnect…）
  srs devices [<uid>]                      还没信任的复习同步设备（扣着的删除 / 彻底清除）
  srs trust|reject <设备 ID> [<uid>]       信任（扣着的立即生效）/ 拒绝（继续扣着）一台设备
  srs migration [status] | start | cancel  复习库换代（协议 3 → 新代）：状态与处置说明 / 开始或重跑 / 叫停
  srs retained [status] | delete --yes     旧版本保留副本：状态 / 立即删除（不可撤销）
  profiles [ls] | share|rm <id>
  progress-only [ls] | rm <book|audiobook|video|manga_chapters> <key> --yes
                                           替已配对设备记着的、本机库里没有的条目的进度：
                                           列出 / 删除一条（还留着它的设备下次同步会重建）
  backup [ls] | create [--no-documents] | rm <name>
                                           整机备份（落 <data>/backups/；下载走
                                           GET /api/admin/backups/<name>）
  backup run | schedule ['<json>']         立即跑一次自动备份 / 自动备份计划与状态（JSON 改计划：
                                           interval、time、documents、maxTotalGb）
  device-backups [ls] | rm <设备键> <id> | rm <设备键> --yes
                                           已配对设备复制来的自动备份（下载走
                                           GET /api/admin/device-backups/<设备键>/<id>）
  p2p                                      P2P 隧道状态
  upload <文件…> --lib <id> [--path <目录>] 分块断点续传到库根（传完记得 scan）
  raw <METHOD> </api/admin/...> ['<json>'] 直接调任意 admin 接口
$kCtlHostUsage

  别名：pair=pairing lib=libraries dl=downloads sub=subscriptions
        indexers=resource-indexers profile=profiles config=settings''',
  '''
fushi_server ctl <action> [args] [--url u] [--token t] [--fingerprint fp] [--json]
fushi_server ctl <action> [args] --interconnect https://127.0.0.1:38765 --password <host token>
    (connect directly to the interconnect host of a running Fushi app; FUSHI_HOST_URL / FUSHI_HOST_PASSWORD also work.
     A self-signed https certificate is trusted only for this one explicit address; with --fingerprint it is pinned by fingerprint)

  status                                   Run status
  logs [-f|--follow]                       Recent logs (-f keeps following)
  pairing [ls] | revoke <peerId>           Paired devices / pending PINs
  pairing link                             Issue a one-time pairing link (peer: `fushi_cli peer pair <link> --yes`)
  pairing owner <peerId> on|off            Mark / unmark "my device" (may follow the local leaderboard account for auto sign-in)
  libraries [ls] | add <path> [--kind video|book|manga|audiobook] [--id x] | rm <id> [--purge]
  libraries contents [ls] | contents rm book|video <id>
                                           Everything the server serves to paired devices (sent from a device / library roots / downloads);
                                           only items sent from a device can be deleted, and paired devices delete them too on their next sync
  scan [--prune|--no-prune]                Trigger a library scan (runs in the background, returns a taskId)
  tasks [ls] | get <taskId>                State of background actions (scan / sweep / AI identify / model pull); cleared on restart
  jobs [ls] | rm <id>                      Generic jobs (ASR etc.)
  downloads [ls] | cancel|retry|rm <id> | subtitles <id>
  downloads add --title t (<magnet> | --magnet m | --torrent <path|URL>) [--select <regex>]... [--index n]...
                [--year y] [--provider anidb|mal|tmdb --external-id id] [--media-kind movie|tv]
                [--subtitle-policy none|bestEffort|required]
  downloads add --torrent <path|URL> --list-files     List .torrent files (index / size / path)
  subscriptions [ls] | add '<json>' | check [id] | enable|disable|rm <id>
  models [ls] | pull <language tag|ocr|ocr:key>
  settings [get] | set '<json>'
  settings subtitle-key opensubtitles|subdl|jimaku [clear]
                                           Store / clear an online subtitle source key (read from
                                           stdin or FUSHI_<SOURCE>_API_KEY, never argv; not echoed)
  settings subtitle-source opensubtitles|subdl|jimaku on|off
  resource-indexers [get] | set '<json>'
  anki [status] | sync | refresh | run | retry | landing on|off | config '<json>'
       login --user u [--endpoint e] [--accept-ankiweb]   Password is read from stdin or FUSHI_ANKI_PASSWORD
       logout [--discard-unsynced]
  srs [status] | profiles                  Review library: status / profiles selectable in the sync directory
  srs decks | notes [search] | note <id> | stats | conflicts [--srs-profile <uid>]
                                           Review library contents; see `srs help` for conflicts / duplicate merge / batch edits
  srs add|remove|default <uid> | off       Which profiles to provide (off = provide none)
  srs sync [<uid>] | ankiconnect on|off    Sync now / AnkiConnect listener (off by default)
  srs config '<json>'                      Other settings (rolloverHour, miningTarget, miningDecks, profileNames, rwkvModel, ankiConnect...)
  srs devices [<uid>]                      Review sync devices not trusted yet (their held deletes / purges)
  srs trust|reject <device id> [<uid>]     Trust (held changes apply now) / reject (keep holding) a device
  srs migration [status] | start | cancel  Review library upgrade (protocol 3 -> current): state and advice / start or rerun / stop
  srs retained [status] | delete --yes     Old-version retained copy: state / delete now (cannot be undone)
  profiles [ls] | share|rm <id>
  progress-only [ls] | rm <book|audiobook|video|manga_chapters> <key> --yes
                                           Progress kept for paired devices' items this server's library
                                           lacks: list / delete one (a device that still has it recreates it)
  backup [ls] | create [--no-documents] | rm <name>
                                           Whole-machine backup (stored in <data>/backups/; download via
                                           GET /api/admin/backups/<name>)
  backup run | schedule ['<json>']         Run an automatic backup now / automatic backup schedule and status
                                           (JSON changes it: interval, time, documents, maxTotalGb)
  device-backups [ls] | rm <device key> <id> | rm <device key> --yes
                                           Automatic backups copied here by paired devices (download via
                                           GET /api/admin/device-backups/<device key>/<id>)
  p2p                                      P2P tunnel status
  upload <files...> --lib <id> [--path <dir>] Chunked resumable upload to a library root (remember to scan afterwards)
  raw <METHOD> </api/admin/...> ['<json>'] Call any admin endpoint directly
$kCtlHostUsage

  Aliases: pair=pairing lib=libraries dl=downloads sub=subscriptions
           indexers=resource-indexers profile=profiles config=settings''',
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
  } else if (url != null && command['token'] != null) {
    // 远程用法：地址与凭据都显式给了，不需要本机配置。
    config = ServerConfig.defaults(dataDir: configFile.parent.path);
  } else {
    return io.fail(
      kExitNoInput,
      tr(
        '找不到配置文件 ${configFile.path}；用 --config 指定，或同时给 --url 与 --token',
        'Config file not found: ${configFile.path}; specify it with --config, or give both --url and --token',
      ),
    );
  }
  final AdminClient client;
  try {
    client = await AdminClient.fromConfig(
      config,
      url: url,
      token: command['token'] as String?,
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
    return await runCtlAction(client, command, out: io.out, err: io.err);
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
/// 退出码：0 成功；1 服务端拒绝（4xx/5xx，或返回 `ok: false`）；64 用法错误；
/// 69 连不上服务；75 冲突（409，状态变了再试）；77 鉴权失败（401）。
///
/// [readSecret] 读机密（Anki 密码），缺省先看环境变量再读 stdin 一行；
/// 机密绝不经 argv（会进 shell 历史与 `ps`）。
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
}) async {
  // ctl 动作自己的入口（测试与 [runCtl] 都从这里进）：输出端照样从命令本身定 json 位。
  final CommandIo io = CommandIo.forCommand(command, out: out, err: err);
  final List<String> rest = command.rest;
  if (rest.isEmpty) return io.fail(kExitUsage, kCtlUsage);
  // 多请求的动作单独走，不进「一个动作 = 一个请求」的表。
  if (rest.first == 'upload') {
    return _upload(client, command, io: io, chunkBytes: uploadChunkBytes);
  }
  if (rest.first == 'jobs') {
    final Future<ExitCode>? jobs = runCtlJobsAction(
      client,
      command,
      io: io,
      exitCodeFor: _exitCodeFor,
    );
    if (jobs != null) return jobs;
  }
  if ((_aliases[rest.first] ?? rest.first) == 'downloads' &&
      rest.length > 1 &&
      rest[1] == 'add') {
    return runCtlDownloadAdd(
      client,
      command,
      io: io,
      exitCodeFor: _exitCodeFor,
      fetch: fetchTorrent,
    );
  }
  if (rest.first == 'logs' && command['follow'] as bool) {
    return _followLogs(
      client,
      io: io,
      interval: followInterval,
      keepGoing: keepFollowing ?? () => true,
    );
  }
  // 解析失败的原因先收进 [why]，再经统一的失败出口（`--json` 时 stdout 也有一份）。
  final StringBuffer why = StringBuffer();
  final _CtlRequest? request = kCtlHostActions.contains(rest.first)
      ? _fromHost(parseCtlHostAction(rest, command, why))
      : _parseAction(rest, command, why, readSecret ?? _readSecretDefault);
  if (request == null) return io.fail(kExitUsage, '$why'.trimRight());
  if (why.isNotEmpty) io.err.write(why);
  final Object? response;
  try {
    response = await client.send(
      request.method,
      request.path,
      body: request.body,
      query: request.query,
    );
  } on AdminApiException catch (ex) {
    return io.fail(
      _exitCodeFor(ex),
      tr(
        '${request.method} ${request.path} 失败: $ex',
        '${request.method} ${request.path} failed: $ex',
      ),
      extra: <String, Object?>{if (ex.body != null) 'response': ex.body},
    );
  }
  final String? grep = command['grep'] as String?;
  final Object? shown = grep == null || grep.trim().isEmpty
      ? response
      : grepRows(response, grep);
  if (io.json) {
    io.writeJson(shown);
  } else {
    request.render(shown, io.out);
  }
  if (response is Map && response['ok'] == false) return kExitFailure;
  return kExitOk;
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

_CtlRequest? _fromHost(CtlHostRequest? r) {
  if (r == null) return null;
  final String? key = r.listKey;
  return _CtlRequest(
    r.method,
    r.path,
    body: r.body,
    query: r.query == null || r.query!.isEmpty ? null : r.query,
    render: key == null
        ? null
        : key.isEmpty
        ? (Object? response, StringSink out) => response is List
              ? _renderRows(response, out)
              : _renderGeneric(response, out)
        : _listRenderer(key),
  );
}

_CtlRequest? _fromSrs(CtlSrsRequest? r) => r == null
    ? null
    : _CtlRequest(
        r.method,
        r.path,
        body: r.body,
        query: r.query == null || r.query!.isEmpty ? null : r.query,
        render: r.render,
      );

ExitCode _exitCodeFor(AdminApiException ex) => switch (ex.status) {
  kCtlUsageErrorStatus => kExitUsage,
  0 => kExitUnavailable,
  401 => kExitNoPerm,
  409 => kExitConflict,
  _ => kExitFailure,
};

/// 与 WebUI 同一块大小（web_ui.dart 的 `CHUNK`）。
const int kCtlUploadChunkBytes = 8 * 1024 * 1024;

/// `ctl upload`：按 README「上传协议」分块 PUT，先 GET 已收字节数实现断点续传。
Future<ExitCode> _upload(
  AdminClient client,
  ArgResults command, {
  required CommandIo io,
  required int chunkBytes,
}) async {
  final List<String> files = command.rest.sublist(1);
  final String? library = command['lib'] as String?;
  if (files.isEmpty || library == null || library.trim().isEmpty) {
    return io.fail(
      kExitUsage,
      tr(
        '用法: fushi_server ctl upload <文件…> --lib <库根 id> [--path <目录>]',
        'Usage: fushi_server ctl upload <files…> --lib <library root id> [--path <directory>]',
      ),
    );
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
      final Object? status = await client.get('$_api/upload', query: query);
      int offset = status is Map && status['received'] is int
          ? status['received'] as int
          : 0;
      if (size == 0) {
        await client.sendBytes(
          'PUT',
          '$_api/upload',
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
              'PUT',
              '$_api/upload',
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
      return io.fail(
        _exitCodeFor(ex),
        tr('\n$rel 上传失败: $ex', '\n$rel upload failed: $ex'),
      );
    }
  }
  if (io.json) {
    io.writeJson(<String, Object?>{'uploaded': results});
  }
  return kExitOk;
}

/// `ctl logs -f`：轮询 `/logs`，只打印新出现的行。
Future<ExitCode> _followLogs(
  AdminClient client, {
  required CommandIo io,
  required Duration interval,
  required bool Function() keepGoing,
}) async {
  List<String> previous = const <String>[];
  while (true) {
    final Object? response;
    try {
      response = await client.get('$_api/logs');
    } on AdminApiException catch (ex) {
      return io.fail(
        _exitCodeFor(ex),
        tr('GET $_api/logs 失败: $ex', 'GET $_api/logs failed: $ex'),
      );
    }
    final Object? raw = response is Map ? response['lines'] : null;
    final List<String> current = raw is List
        ? raw.map((Object? l) => '$l').toList()
        : const <String>[];
    for (final String line in newLogLines(previous, current)) {
      io.out.writeln(line);
    }
    previous = current;
    if (!keepGoing()) return kExitOk;
    await Future<void>.delayed(interval);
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

typedef _Render = void Function(Object? response, StringSink out);

class _CtlRequest {
  const _CtlRequest(
    this.method,
    this.path, {
    this.body,
    this.query,
    _Render? render,
  }) : render = render ?? _renderGeneric;

  final String method;
  final String path;
  final Object? body;
  final Map<String, String>? query;
  final _Render render;
}

const String _api = '/api/admin';

/// `ctl settings subtitle-key <来源>` 读 key 的环境变量（与服务端同名）。
const Map<String, String> _kCtlSubtitleKeyEnv = <String, String>{
  'opensubtitles': 'FUSHI_OPENSUBTITLES_API_KEY',
  'subdl': 'FUSHI_SUBDL_API_KEY',
  'jimaku': 'FUSHI_JIMAKU_API_KEY',
};

/// 把动词 + 参数翻成一个请求；用法不对时写 [err] 并返回 null。
_CtlRequest? _parseAction(
  List<String> rest,
  ArgResults command,
  StringSink err,
  String? Function(String envName) readSecret,
) {
  final String action = _aliases[rest.first] ?? rest.first;
  final String sub = rest.length > 1 ? rest[1] : '';
  final List<String> args = rest.length > 2
      ? rest.sublist(2)
      : const <String>[];

  _CtlRequest? usage(String text) {
    err.writeln(
      tr('用法: fushi_server ctl $text', 'Usage: fushi_server ctl $text'),
    );
    return null;
  }

  String? arg(int i) => i < args.length ? args[i] : null;

  switch (action) {
    case 'status':
      return const _CtlRequest('GET', '$_api/status', render: _renderStatus);
    case 'logs':
      return const _CtlRequest('GET', '$_api/logs', render: _renderLogs);
    case 'p2p':
      return const _CtlRequest('GET', '$_api/p2p');

    case 'pairing':
      switch (sub) {
        case '' || 'ls':
          return const _CtlRequest(
            'GET',
            '$_api/pairing',
            render: _renderPairing,
          );
        case 'link':
          return const _CtlRequest(
            'POST',
            '$_api/pairing/link',
            render: _renderPairLink,
          );
        case 'revoke' when arg(0) != null:
          return _CtlRequest(
            'DELETE',
            '$_api/pairing/peers/${adminPathSegment(arg(0)!)}',
          );
        case 'owner' when arg(0) != null && (arg(1) == 'on' || arg(1) == 'off'):
          return _CtlRequest(
            'PUT',
            '$_api/pairing/peers/${adminPathSegment(arg(0)!)}/owner',
            body: <String, Object?>{'owner': arg(1) == 'on'},
          );
      }
      return usage(
        'pairing [ls] | pairing link | pairing revoke <peerId> | '
        'pairing owner <peerId> on|off',
      );

    case 'libraries':
      switch (sub) {
        case '' || 'ls':
          return _list('GET', '$_api/libraries', 'libraries');
        case 'add' when arg(0) != null:
          return _CtlRequest(
            'POST',
            '$_api/libraries',
            body: <String, Object?>{
              'path': arg(0),
              'kind': command['kind'] as String,
              if (command['id'] != null) 'id': command['id'] as String,
            },
            render: _listRenderer('libraries'),
          );
        case 'rm' when arg(0) != null:
          return _CtlRequest(
            'DELETE',
            '$_api/libraries/${adminPathSegment(arg(0)!)}',
            query: command['purge'] as bool
                ? const <String, String>{'purge': 'true'}
                : null,
            render: _listRenderer('libraries'),
          );
        // 服务端对配对设备提供的全部条目（设备推送 / 扫描根 / 代下载），WebUI「库 → 内容」同一份。
        case 'contents' when arg(0) == null || arg(0) == 'ls':
          return _list('GET', '$_api/library/contents', 'items');
        case 'contents'
            when arg(0) == 'rm' &&
                (arg(1) == 'book' || arg(1) == 'video') &&
                arg(2) != null:
          return _CtlRequest(
            'DELETE',
            '$_api/library/contents/${arg(1)}s/${adminPathSegment(arg(2)!)}',
          );
      }
      return usage(
        'libraries [ls] | libraries add <path> [--kind video|book|manga|audiobook] [--id x] | libraries rm <id> [--purge] | libraries contents [ls] | libraries contents rm book|video <id>',
      );

    case 'scan':
      return _CtlRequest(
        'POST',
        '$_api/scan',
        body: <String, Object?>{
          if (command.wasParsed('prune')) 'prune': command['prune'] as bool,
        },
      );

    case 'tasks':
      switch (sub) {
        case '' || 'ls':
          return _list('GET', '$_api/tasks', 'tasks');
        case 'get' when arg(0) != null:
          return _CtlRequest('GET', '$_api/tasks/${adminPathSegment(arg(0)!)}');
      }
      return usage('tasks [ls] | tasks get <taskId>');

    case 'jobs':
      switch (sub) {
        case '' || 'ls':
          return _list('GET', '$_api/jobs', 'jobs');
        case 'rm' when arg(0) != null:
          return _CtlRequest(
            'DELETE',
            '$_api/jobs/${adminPathSegment(arg(0)!)}',
          );
      }
      return usage('jobs [ls] | jobs rm <id>');

    case 'downloads':
      switch (sub) {
        case '' || 'ls':
          return _list('GET', '$_api/downloads', 'jobs');
        case 'subtitles' when arg(0) != null:
          return _CtlRequest(
            'GET',
            '$_api/downloads/${adminPathSegment(arg(0)!)}/subtitles',
            render: _renderJobSubtitles,
          );
        case 'cancel' || 'retry' when arg(0) != null:
          return _CtlRequest(
            'POST',
            '$_api/downloads/${adminPathSegment(arg(0)!)}/$sub',
          );
        case 'rm' when arg(0) != null:
          return _CtlRequest(
            'DELETE',
            '$_api/downloads/${adminPathSegment(arg(0)!)}',
          );
      }
      return usage(
        'downloads [ls] | downloads add … | downloads cancel|retry|rm|subtitles <id>',
      );

    case 'subscriptions':
      switch (sub) {
        case '' || 'ls':
          return _list('GET', '$_api/subscriptions', 'subscriptions');
        case 'add' when arg(0) != null:
          final Object? body = _jsonArg(arg(0)!, err);
          return body == null
              ? null
              : _CtlRequest('POST', '$_api/subscriptions', body: body);
        case 'check':
          return _CtlRequest(
            'POST',
            arg(0) == null
                ? '$_api/subscriptions/check'
                : '$_api/subscriptions/${adminPathSegment(arg(0)!)}/check',
          );
        case 'enable' || 'disable' when arg(0) != null:
          return _CtlRequest(
            'POST',
            '$_api/subscriptions/${adminPathSegment(arg(0)!)}/enable',
            body: <String, Object?>{'enabled': sub == 'enable'},
          );
        case 'rm' when arg(0) != null:
          return _CtlRequest(
            'DELETE',
            '$_api/subscriptions/${adminPathSegment(arg(0)!)}',
          );
      }
      return usage(
        "subscriptions [ls] | subscriptions add '<json>' | subscriptions check [id] | "
        'subscriptions enable|disable|rm <id>',
      );

    case 'models':
      switch (sub) {
        case '' || 'ls':
          return const _CtlRequest(
            'GET',
            '$_api/models',
            render: _renderModels,
          );
        case 'pull' when arg(0) != null:
          return _CtlRequest(
            'POST',
            '$_api/models/pull',
            body: <String, Object?>{'model': arg(0)},
          );
      }
      return usage(
        tr(
          'models [ls] | models pull <语言 tag|ocr|ocr:key>',
          'models [ls] | models pull <language tag|ocr|ocr:key>',
        ),
      );

    case 'settings' || 'resource-indexers':
      switch (sub) {
        case '' || 'get':
          return _CtlRequest('GET', '$_api/$action');
        case 'set' when arg(0) != null:
          final Object? body = _jsonArg(arg(0)!, err);
          return body == null
              ? null
              : _CtlRequest('PUT', '$_api/$action', body: body);
        // 字幕来源的 key 不走 argv（会进 shell 历史 / 进程列表）：从 stdin 或同名环境变量读。
        case 'subtitle-key'
            when action == 'settings' &&
                _kCtlSubtitleKeyEnv.containsKey(arg(0)) &&
                (arg(1) == null || arg(1) == 'clear'):
          final String id = arg(0)!;
          final Map<String, Object?> change;
          if (arg(1) == 'clear') {
            change = <String, Object?>{'clearApiKey': true};
          } else {
            final String key = (readSecret(_kCtlSubtitleKeyEnv[id]!) ?? '')
                .trim();
            if (key.isEmpty) {
              err.writeln(
                tr(
                  '没有读到 key：经 stdin 传入，或设置 ${_kCtlSubtitleKeyEnv[id]}',
                  'No key read: pipe it through stdin, or set ${_kCtlSubtitleKeyEnv[id]}',
                ),
              );
              return null;
            }
            change = <String, Object?>{'apiKey': key};
          }
          return _CtlRequest(
            'PUT',
            '$_api/settings',
            body: <String, Object?>{
              'subtitleProviders': <String, Object?>{id: change},
            },
            render: _renderSubtitleProviders,
          );
        case 'subtitle-source'
            when action == 'settings' &&
                _kCtlSubtitleKeyEnv.containsKey(arg(0)) &&
                (arg(1) == 'on' || arg(1) == 'off'):
          return _CtlRequest(
            'PUT',
            '$_api/settings',
            body: <String, Object?>{
              'subtitleProviders': <String, Object?>{
                arg(0)!: <String, Object?>{'enabled': arg(1) == 'on'},
              },
            },
            render: _renderSubtitleProviders,
          );
      }
      return usage(
        action == 'settings'
            ? "settings [get] | settings set '<json>' | "
                  'settings subtitle-key opensubtitles|subdl|jimaku [clear] | '
                  'settings subtitle-source opensubtitles|subdl|jimaku on|off'
            : "$action [get] | $action set '<json>'",
      );

    case 'anki':
      switch (sub) {
        case '' || 'status':
          return const _CtlRequest('GET', '$_api/anki');
        case 'sync' || 'refresh' || 'run' || 'retry':
          return _CtlRequest('POST', '$_api/anki/$sub');
        case 'landing' when arg(0) == 'on' || arg(0) == 'off':
          return _CtlRequest(
            'POST',
            '$_api/anki/landing',
            body: <String, Object?>{'enabled': arg(0) == 'on'},
          );
        case 'config' when arg(0) != null:
          final Object? body = _jsonArg(arg(0)!, err);
          return body == null
              ? null
              : _CtlRequest('PUT', '$_api/anki/settings', body: body);
        case 'logout':
          return _CtlRequest(
            'POST',
            '$_api/anki/logout',
            body: <String, Object?>{
              'discardUnsynced': command['discard-unsynced'] as bool,
            },
          );
        case 'login':
          final String? user = command['user'] as String?;
          if (user == null || user.trim().isEmpty) {
            return usage(
              tr(
                'anki login --user <用户名> [--endpoint <url>] [--accept-ankiweb]',
                'anki login --user <user name> [--endpoint <url>] [--accept-ankiweb]',
              ),
            );
          }
          final String? password = readSecret('FUSHI_ANKI_PASSWORD');
          if (password == null || password.isEmpty) {
            err.writeln(
              tr(
                '没有读到密码：经 stdin 传入，或设置 FUSHI_ANKI_PASSWORD',
                'Could not read the password: pass it via stdin, or set FUSHI_ANKI_PASSWORD',
              ),
            );
            return null;
          }
          return _CtlRequest(
            'POST',
            '$_api/anki/login',
            body: <String, Object?>{
              'username': user.trim(),
              'password': password,
              if (command['endpoint'] != null)
                'endpoint': command['endpoint'] as String,
              if (command['accept-ankiweb'] as bool) 'acceptAnkiWeb': true,
            },
          );
      }
      return usage(
        'anki [status] | anki sync|refresh|run|retry | anki landing on|off | '
        "anki config '<json>' | anki login --user u | anki logout [--discard-unsynced]",
      );

    case 'srs':
      // 复习库内容（牌组 / 笔记 / 统计 / 冲突 / 批量改笔记）：见 ctl_srs_commands.dart。
      if (kCtlSrsDataActions.contains(sub)) {
        return _fromSrs(parseCtlSrsDataAction(sub, args, command, err));
      }
      Map<String, Object?>? uidBody(String key) {
        final String? uid = arg(0);
        return uid == null
            ? null
            : <String, Object?>{
                key: key == 'defaultProfile' ? uid : <String>[uid],
              };
      }
      switch (sub) {
        case '' || 'status':
          return const _CtlRequest('GET', '$_api/srs');
        case 'profiles':
          return _list('GET', '$_api/srs/profiles', 'profiles');
        case 'add' || 'remove' || 'default' when arg(0) != null:
          return _CtlRequest(
            'PUT',
            '$_api/srs',
            body: uidBody(switch (sub) {
              'add' => 'addProfiles',
              'remove' => 'removeProfiles',
              _ => 'defaultProfile',
            }),
          );
        case 'off':
          return const _CtlRequest(
            'PUT',
            '$_api/srs',
            body: <String, Object?>{'profiles': <String>[]},
          );
        case 'sync':
          return _CtlRequest(
            'POST',
            '$_api/srs/sync',
            body: <String, Object?>{'profile': ?arg(0)},
          );
        case 'ankiconnect' when arg(0) == 'on' || arg(0) == 'off':
          return _CtlRequest(
            'PUT',
            '$_api/srs',
            body: <String, Object?>{
              'ankiConnect': <String, Object?>{'enabled': arg(0) == 'on'},
            },
          );
        case 'config' when arg(0) != null:
          final Object? body = _jsonArg(arg(0)!, err);
          return body == null
              ? null
              : _CtlRequest('PUT', '$_api/srs', body: body);
        case 'devices':
          return _CtlRequest(
            'GET',
            '$_api/srs/devices',
            query: arg(0) == null ? null : <String, String>{'profile': arg(0)!},
            render: _renderSrsDevices,
          );
        case 'migration' when arg(0) == null || arg(0) == 'status':
          return const _CtlRequest(
            'GET',
            '$_api/srs/migration',
            render: _renderSrsMigration,
          );
        case 'migration' when arg(0) == 'start' || arg(0) == 'cancel':
          return _CtlRequest(
            'POST',
            '$_api/srs/migration/${arg(0)}',
            render: _renderSrsMigration,
          );
        case 'trust' || 'reject' when arg(0) != null:
          return _CtlRequest(
            'POST',
            '$_api/srs/devices/trust',
            body: <String, Object?>{
              'device': arg(0),
              'trust': sub == 'trust',
              'profile': ?arg(1),
            },
            render: _renderSrsDevices,
          );
      }
      return usage(
        'srs [status] | srs profiles | srs add|remove|default <uid> | srs off | '
        "srs sync [<uid>] | srs ankiconnect on|off | srs config '<json>' | "
        'srs devices [<uid>] | srs trust|reject <device> [<uid>] | '
        'srs migration [status|start|cancel]',
      );

    case 'profiles':
      switch (sub) {
        case '' || 'ls':
          return _list('GET', '$_api/profiles', 'profiles');
        case 'share' when arg(0) != null:
          return _CtlRequest(
            'POST',
            '$_api/profiles/${adminPathSegment(arg(0)!)}/share',
            render: _listRenderer('profiles'),
          );
        case 'rm' when arg(0) != null:
          return _CtlRequest(
            'DELETE',
            '$_api/profiles/${adminPathSegment(arg(0)!)}',
            render: _listRenderer('profiles'),
          );
      }
      return usage('profiles [ls] | profiles share|rm <id>');

    case 'progress-only':
      switch (sub) {
        case '' || 'ls':
          return const _CtlRequest(
            'GET',
            '$_api/progress-only',
            render: _renderProgressOnly,
          );
        case 'rm' when arg(0) != null && arg(1) != null:
          // 删掉的记录在还留着这个条目的设备下次同步时会重建，但这台设备上的进度就此丢掉：要 --yes。
          if (!(command['yes'] as bool)) {
            return usage(
              tr(
                'progress-only rm <kind> <key> --yes（删除这条进度记录，确认请加 --yes）',
                'progress-only rm <kind> <key> --yes (deletes this progress record; add --yes to confirm)',
              ),
            );
          }
          return _CtlRequest(
            'DELETE',
            '$_api/progress-only/${adminPathSegment(arg(0)!)}/${adminPathSegment(arg(1)!)}',
          );
      }
      return usage(
        'progress-only [ls] | progress-only rm <book|audiobook|video|manga_chapters> <key> --yes',
      );

    case 'backup':
      switch (sub) {
        case '' || 'ls':
          return const _CtlRequest(
            'GET',
            '$_api/backups',
            render: _renderBackups,
          );
        case 'create':
          return _CtlRequest(
            'POST',
            '$_api/backups',
            body: <String, Object?>{'documents': command['documents'] as bool},
          );
        case 'rm' when arg(0) != null:
          return _CtlRequest(
            'DELETE',
            '$_api/backups/${adminPathSegment(arg(0)!)}',
          );
        // 自动备份（第 4B 期）：立即跑一次 / 计划与状态（带 JSON = 改计划）。
        case 'run':
          return const _CtlRequest('POST', '$_api/backups/run');
        case 'schedule' || 'status' when arg(0) == null:
          return const _CtlRequest('GET', '$_api/backups/schedule');
        case 'schedule':
          final Object? body = _jsonArg(arg(0)!, err);
          return body == null
              ? null
              : _CtlRequest('PUT', '$_api/backups/schedule', body: body);
      }
      return usage(
        'backup [ls] | backup create [--no-documents] | backup rm <name> | '
        "backup run | backup schedule ['<json>']",
      );

    case kCtlDeviceBackupsAction:
      // 见 ctl_device_backup_commands.dart。
      return _fromSrs(
        parseCtlDeviceBackupsAction(
          sub,
          args,
          yes: command['yes'] as bool,
          err: err,
        ),
      );

    case 'raw':
      final String method = sub.toUpperCase();
      final String? path = arg(0);
      if (!const <String>{'GET', 'POST', 'PUT', 'DELETE'}.contains(method) ||
          path == null ||
          !path.startsWith('$_api/')) {
        return usage("raw <GET|POST|PUT|DELETE> </api/admin/...> ['<json>']");
      }
      Object? body;
      if (arg(1) != null) {
        body = _jsonArg(arg(1)!, err);
        if (body == null) return null;
      }
      final Uri parsed = Uri.parse(path);
      return _CtlRequest(
        method,
        parsed.path,
        body: body,
        query: parsed.queryParameters.isEmpty ? null : parsed.queryParameters,
      );
  }
  err.writeln(tr('未知动作 "$action"\n', 'Unknown action "$action"\n'));
  err.writeln(kCtlUsage);
  return null;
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

_CtlRequest _list(String method, String path, String key) =>
    _CtlRequest(method, path, render: _listRenderer(key));

Object? _jsonArg(String text, StringSink err) {
  try {
    final Object? decoded = jsonDecode(text);
    if (decoded is Map) return decoded;
    err.writeln(tr('要求 JSON 对象: $text', 'Expected a JSON object: $text'));
  } on FormatException catch (e) {
    err.writeln(
      tr('JSON 解析失败: ${e.message}', 'Failed to parse JSON: ${e.message}'),
    );
  }
  return null;
}

// ── 输出 ───────────────────────────────────────────────────────────────

String _scalar(Object? value) => switch (value) {
  null => '-',
  String() || num() || bool() => '$value',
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
  _listRenderer('peers')(response, out);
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
        : '${d['name']}${'${d['app'] ?? ''}'.isEmpty ? '' : ' (Fushi ${d['app']})'}';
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

_Render _listRenderer(String key) => (Object? response, StringSink out) {
  if (response is Map && response['error'] != null) {
    out.writeln('! ${response['error']}');
  }
  final Object? rows = response is Map ? response[key] : null;
  if (rows is! List) return _renderGeneric(response, out);
  _renderRows(rows, out);
  if (response is Map && response['purge'] is Map) {
    out.writeln('purge: ${jsonLine(response['purge'])}');
  }
};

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
        if (v != null) return '$v';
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
