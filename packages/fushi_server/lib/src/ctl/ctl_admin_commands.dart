part of 'ctl_commands.dart';

const List<CtlCommandGroup> _adminCommands = <CtlCommandGroup>[
  CtlCommandGroup(
    name: 'status',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: '',
        summary: '运行状态',
        summaryEn: 'Run status',
        fixed: CtlRequestSpec.get('$_api/status'),
        write: _renderStatus,
      ),
    ],
  ),
  CtlCommandGroup(
    name: 'logs',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: '',
        summary: '最近日志（-f 持续跟随）',
        summaryEn: 'Recent logs (-f keeps following)',
        usage: '[-f|--follow]',
        fixed: CtlRequestSpec.get('$_api/logs'),
        write: _renderLogs,
        runWhen: _wantsFollow,
        run: _followLogs,
      ),
    ],
  ),
  CtlCommandGroup(
    name: 'pairing',
    summary: '设备配对',
    summaryEn: 'Device pairing',
    defaultCommand: 'ls',
    aliases: <String>['pair'],
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'ls',
        summary: '已配对设备与待确认 PIN',
        summaryEn: 'Paired devices and pending PINs',
        fixed: CtlRequestSpec.get('$_api/pairing'),
        write: _renderPairing,
      ),
      CtlCommandSpec(
        name: 'link',
        summary: '生成一次性链接（对端运行 fushi_cli peer pair <链接> --yes）',
        summaryEn:
            'Issue a one-time link (peer runs fushi_cli peer pair <link> --yes)',
        fixed: CtlRequestSpec.post('$_api/pairing/link'),
        write: _renderPairLink,
      ),
      CtlCommandSpec(
        name: 'revoke',
        summary: '撤销配对',
        summaryEn: 'Revoke pairing',
        usage: '<peerId>',
        build: _pairRevoke,
      ),
      CtlCommandSpec(
        name: 'owner',
        summary: '标记或取消「我的设备」，可跟随本机排行榜账户自动登录',
        summaryEn:
            'Toggle owner status for automatic sign-in with the local leaderboard account',
        usage: '<peerId> on|off',
        build: _pairOwner,
      ),
    ],
  ),
  CtlCommandGroup(
    name: 'libraries',
    summary: '媒体库',
    summaryEn: 'Libraries',
    defaultCommand: 'ls',
    aliases: <String>['lib'],
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'ls',
        summary: '列出库根',
        summaryEn: 'List library roots',
        fixed: CtlRequestSpec.get('$_api/libraries'),
        write: _renderLibraries,
      ),
      CtlCommandSpec(
        name: 'add',
        summary: '添加库根',
        summaryEn: 'Add a library root',
        usage: '<path> [--kind video|book|manga|audiobook] [--id x]',
        build: _libraryAdd,
        write: _renderLibraries,
      ),
      CtlCommandSpec(
        name: 'rm',
        summary: '移除库根',
        summaryEn: 'Remove a library root',
        usage: '<id> [--purge]',
        build: _libraryRemove,
        write: _renderLibraries,
      ),
      CtlCommandSpec(
        name: 'contents',
        summary: '列出向配对设备提供的内容（来自推送、扫描或下载）',
        summaryEn:
            'List content served to paired devices (pushed, scanned or downloaded)',
        usage: '[ls]',
        build: _libraryContents,
        write: _renderContents,
      ),
      CtlCommandSpec(
        name: 'contents rm',
        summary: '删除设备推送的条目，配对设备下次同步时也会删除',
        summaryEn:
            'Delete a device upload, also removed on paired devices at next sync',
        usage: 'book|video <id>',
        build: _libraryDelete,
      ),
    ],
  ),
  CtlCommandGroup(
    name: 'scan',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: '',
        summary: '启动后台扫描，返回 taskId',
        summaryEn: 'Start a background library scan and return a taskId',
        usage: '[--prune|--no-prune]',
        build: _scan,
      ),
    ],
  ),
  CtlCommandGroup(
    name: 'tasks',
    summary: '后台任务',
    summaryEn: 'Background tasks',
    defaultCommand: 'ls',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'ls',
        summary: '列出扫描、补刮、AI 识别和模型下载任务，重启后清空',
        summaryEn:
            'List scan, scrape, AI identification and model tasks, cleared on restart',
        fixed: CtlRequestSpec.get('$_api/tasks'),
        write: _renderTasks,
      ),
      CtlCommandSpec(
        name: 'get',
        summary: '查看任务状态',
        summaryEn: 'Get task status',
        usage: '<taskId>',
        build: _task,
      ),
    ],
  ),
  CtlCommandGroup(
    name: 'jobs',
    summary: '通用任务',
    summaryEn: 'Generic jobs',
    defaultCommand: 'ls',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'ls',
        summary: '列出任务',
        summaryEn: 'List jobs',
        fixed: CtlRequestSpec.get('$_api/jobs'),
        write: _renderJobs,
      ),
      CtlCommandSpec(
        name: 'rm',
        summary: '删除任务',
        summaryEn: 'Remove a job',
        usage: '<id>',
        build: _jobRemove,
      ),
      ..._hostJobs,
    ],
  ),
  CtlCommandGroup(
    name: 'downloads',
    summary: '下载队列',
    summaryEn: 'Download queue',
    defaultCommand: 'ls',
    aliases: <String>['dl'],
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'ls',
        summary: '列出下载',
        summaryEn: 'List downloads',
        fixed: CtlRequestSpec.get('$_api/downloads'),
        write: _renderJobs,
      ),
      CtlCommandSpec(
        name: 'add',
        summary: '新建下载，--list-files 只列文件',
        summaryEn:
            'Start a download or only list torrent files with --list-files',
        usage:
            '--title t (<magnet> | --magnet m | --torrent <路径|URL>) [--select <正则>]... [--index n]... [--year y] [--provider anidb|mal|tmdb --external-id id] [--media-kind movie|tv] [--subtitle-policy none|bestEffort|required] | --torrent <路径|URL> --list-files',
        usageEn:
            '--title t (<magnet> | --magnet m | --torrent <path|URL>) [--select <regex>]... [--index n]... [--year y] [--provider anidb|mal|tmdb --external-id id] [--media-kind movie|tv] [--subtitle-policy none|bestEffort|required] | --torrent <path|URL> --list-files',
        run: _downloadAdd,
      ),
      CtlCommandSpec(
        name: 'cancel',
        summary: '取消下载',
        summaryEn: 'Cancel a download',
        usage: '<id>',
        build: _downloadCancel,
      ),
      CtlCommandSpec(
        name: 'retry',
        summary: '重试下载',
        summaryEn: 'Retry a download',
        usage: '<id>',
        build: _downloadRetry,
      ),
      CtlCommandSpec(
        name: 'rm',
        summary: '移除下载',
        summaryEn: 'Remove a download',
        usage: '<id>',
        build: _downloadRemove,
      ),
      CtlCommandSpec(
        name: 'subtitles',
        summary: '查看下载的字幕',
        summaryEn: 'Show downloaded subtitles',
        usage: '<id>',
        build: _downloadSubtitles,
        write: _renderJobSubtitles,
      ),
    ],
  ),
  CtlCommandGroup(
    name: 'subscriptions',
    summary: '下载订阅',
    summaryEn: 'Download subscriptions',
    defaultCommand: 'ls',
    aliases: <String>['sub'],
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'ls',
        summary: '列出订阅',
        summaryEn: 'List subscriptions',
        fixed: CtlRequestSpec.get('$_api/subscriptions'),
        write: _renderSubscriptions,
      ),
      CtlCommandSpec(
        name: 'add',
        summary: '添加订阅',
        summaryEn: 'Add a subscription',
        usage: "'<json>'",
        build: _subscriptionAdd,
      ),
      CtlCommandSpec(
        name: 'check',
        summary: '检查指定订阅或全部订阅',
        summaryEn: 'Check one or all subscriptions',
        usage: '[id]',
        build: _subscriptionCheck,
      ),
      CtlCommandSpec(
        name: 'enable',
        summary: '启用订阅',
        summaryEn: 'Enable a subscription',
        usage: '<id>',
        build: _subscriptionEnable,
      ),
      CtlCommandSpec(
        name: 'disable',
        summary: '停用订阅',
        summaryEn: 'Disable a subscription',
        usage: '<id>',
        build: _subscriptionDisable,
      ),
      CtlCommandSpec(
        name: 'rm',
        summary: '删除订阅',
        summaryEn: 'Delete a subscription',
        usage: '<id>',
        build: _subscriptionRemove,
      ),
    ],
  ),
  CtlCommandGroup(
    name: 'models',
    summary: '模型',
    summaryEn: 'Models',
    defaultCommand: 'ls',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'ls',
        summary: '查看模型状态',
        summaryEn: 'Show model status',
        fixed: CtlRequestSpec.get('$_api/models'),
        write: _renderModels,
      ),
      CtlCommandSpec(
        name: 'pull',
        summary: '下载模型',
        summaryEn: 'Download a model',
        usage: '<语言 tag|ocr|ocr:key>',
        usageEn: '<language tag|ocr|ocr:key>',
        build: _modelPull,
      ),
    ],
  ),
  CtlCommandGroup(
    name: 'settings',
    summary: '服务端设置',
    summaryEn: 'Server settings',
    defaultCommand: 'get',
    aliases: <String>['config'],
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'get',
        summary: '查看设置',
        summaryEn: 'Show settings',
        fixed: CtlRequestSpec.get('$_api/settings'),
      ),
      CtlCommandSpec(
        name: 'set',
        summary: '修改设置',
        summaryEn: 'Update settings',
        usage: "'<json>'",
        build: _settingsSet,
      ),
      CtlCommandSpec(
        name: 'subtitle-key',
        summary: '设置或清除字幕 key，从 stdin 或 FUSHI_<来源>_API_KEY 读取，不进 argv，不回显',
        summaryEn:
            'Store or clear a subtitle key from stdin or FUSHI_<SOURCE>_API_KEY, never argv or echoed output',
        usage: 'opensubtitles|subdl|jimaku [clear]',
        build: _subtitleKey,
        write: _renderSubtitleProviders,
      ),
      CtlCommandSpec(
        name: 'subtitle-source',
        summary: '启用或停用字幕来源',
        summaryEn: 'Enable or disable a subtitle source',
        usage: 'opensubtitles|subdl|jimaku on|off',
        build: _subtitleSource,
        write: _renderSubtitleProviders,
      ),
    ],
  ),
  CtlCommandGroup(
    name: 'resource-indexers',
    summary: '资源索引器',
    summaryEn: 'Resource indexers',
    defaultCommand: 'get',
    aliases: <String>['indexers'],
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'get',
        summary: '查看索引器',
        summaryEn: 'Show indexers',
        fixed: CtlRequestSpec.get('$_api/resource-indexers'),
      ),
      CtlCommandSpec(
        name: 'set',
        summary: '修改索引器',
        summaryEn: 'Update indexers',
        usage: "'<json>'",
        build: _indexersSet,
      ),
    ],
  ),
  CtlCommandGroup(
    name: 'anki',
    summary: 'Anki 同步',
    summaryEn: 'Anki sync',
    defaultCommand: 'status',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'status',
        summary: '查看同步状态',
        summaryEn: 'Show sync status',
        fixed: CtlRequestSpec.get('$_api/anki'),
      ),
      CtlCommandSpec(
        name: 'sync',
        summary: '立即同步',
        summaryEn: 'Sync now',
        fixed: CtlRequestSpec.post('$_api/anki/sync'),
      ),
      CtlCommandSpec(
        name: 'refresh',
        summary: '刷新状态',
        summaryEn: 'Refresh status',
        fixed: CtlRequestSpec.post('$_api/anki/refresh'),
      ),
      CtlCommandSpec(
        name: 'run',
        summary: '立即执行',
        summaryEn: 'Run now',
        fixed: CtlRequestSpec.post('$_api/anki/run'),
      ),
      CtlCommandSpec(
        name: 'retry',
        summary: '重试失败的任务',
        summaryEn: 'Retry failed tasks',
        fixed: CtlRequestSpec.post('$_api/anki/retry'),
      ),
      CtlCommandSpec(
        name: 'landing',
        summary: '切换落地开关',
        summaryEn: 'Toggle landing',
        usage: 'on|off',
        build: _ankiLanding,
      ),
      CtlCommandSpec(
        name: 'config',
        summary: '修改 Anki 设置',
        summaryEn: 'Update Anki settings',
        usage: "'<json>'",
        build: _ankiConfig,
      ),
      CtlCommandSpec(
        name: 'login',
        summary: '登录，密码从 stdin 或 FUSHI_ANKI_PASSWORD 读取',
        summaryEn:
            'Sign in with the password from stdin or FUSHI_ANKI_PASSWORD',
        usage: '--user u [--endpoint e] [--accept-ankiweb]',
        build: _ankiLogin,
      ),
      CtlCommandSpec(
        name: 'logout',
        summary: '退出登录',
        summaryEn: 'Sign out',
        usage: '[--discard-unsynced]',
        build: _ankiLogout,
      ),
    ],
  ),
  CtlCommandGroup(
    name: 'srs',
    summary: '多份复习库用 --srs-profile <uid> 选择。批量写入无撤销记录，先 --dry-run 预演。',
    summaryEn:
        'Use --srs-profile <uid> if serving more than one profile. Batch edits keep no undo record, preview with --dry-run first.',
    defaultCommand: 'status',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'status',
        summary: '复习库状态',
        summaryEn: 'Review library status',
        fixed: CtlRequestSpec.get('$_api/srs'),
      ),
      CtlCommandSpec(
        name: 'profiles',
        summary: '列出同步目录里能选的 profile',
        summaryEn: 'List profiles in the sync directory',
        fixed: CtlRequestSpec.get('$_api/srs/profiles'),
        write: _renderProfiles,
      ),
      CtlCommandSpec(
        name: 'add',
        summary: '提供这份 profile',
        summaryEn: 'Serve this profile',
        usage: '<uid>',
        build: _srsAdd,
      ),
      CtlCommandSpec(
        name: 'remove',
        summary: '停止提供这份 profile',
        summaryEn: 'Stop serving this profile',
        usage: '<uid>',
        build: _srsRemove,
      ),
      CtlCommandSpec(
        name: 'default',
        summary: '选择默认 profile',
        summaryEn: 'Choose the default profile',
        usage: '<uid>',
        build: _srsDefault,
      ),
      CtlCommandSpec(
        name: 'off',
        summary: '停止提供所有 profile',
        summaryEn: 'Stop serving all profiles',
        build: _srsOff,
      ),
      CtlCommandSpec(
        name: 'sync',
        summary: '立即同步',
        summaryEn: 'Sync now',
        usage: '[<uid>]',
        build: _srsSync,
      ),
      CtlCommandSpec(
        name: 'ankiconnect',
        summary: '切换 AnkiConnect 监听（默认关）',
        summaryEn: 'Toggle the AnkiConnect listener (off by default)',
        usage: 'on|off',
        build: _srsAnki,
      ),
      CtlCommandSpec(
        name: 'config',
        summary: '修改复习库配置',
        summaryEn: 'Update review library settings',
        usage: "'<json>'",
        build: _srsConfig,
      ),
      CtlCommandSpec(
        name: 'devices',
        summary: '列出未信任的设备及扣留的删除与清除',
        summaryEn: 'List untrusted devices and held deletes or purges',
        usage: '[<uid>]',
        build: _srsDevices,
        write: _renderSrsDevices,
      ),
      CtlCommandSpec(
        name: 'trust',
        summary: '信任设备，扣留的操作立即生效',
        summaryEn: 'Trust a device and apply its held changes',
        usage: '<device> [<uid>]',
        build: _srsTrust,
        write: _renderSrsDevices,
      ),
      CtlCommandSpec(
        name: 'reject',
        summary: '拒绝设备，继续扣留操作',
        summaryEn: 'Reject a device and keep holding its changes',
        usage: '<device> [<uid>]',
        build: _srsReject,
        write: _renderSrsDevices,
      ),
      CtlCommandSpec(
        name: 'migration',
        summary: '查看复习库换代状态与处置说明',
        summaryEn: 'Show migration status and advice',
        usage: '[status]',
        build: _srsMigration,
        write: _renderSrsMigration,
      ),
      CtlCommandSpec(
        name: 'migration start',
        summary: '开始或重跑换代',
        summaryEn: 'Start or rerun migration',
        fixed: CtlRequestSpec.post('$_api/srs/migration/start'),
        write: _renderSrsMigration,
      ),
      CtlCommandSpec(
        name: 'migration cancel',
        summary: '叫停换代',
        summaryEn: 'Cancel migration',
        fixed: CtlRequestSpec.post('$_api/srs/migration/cancel'),
        write: _renderSrsMigration,
      ),
      ...serverSrsDataCommands,
    ],
  ),
  CtlCommandGroup(
    name: 'profiles',
    summary: '用户档案',
    summaryEn: 'Profiles',
    defaultCommand: 'ls',
    aliases: <String>['profile'],
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'ls',
        summary: '列出档案',
        summaryEn: 'List profiles',
        fixed: CtlRequestSpec.get('$_api/profiles'),
        write: _renderProfiles,
      ),
      CtlCommandSpec(
        name: 'share',
        summary: '共享档案',
        summaryEn: 'Share a profile',
        usage: '<id>',
        build: _profileShare,
        write: _renderProfiles,
      ),
      CtlCommandSpec(
        name: 'rm',
        summary: '删除档案',
        summaryEn: 'Remove a profile',
        usage: '<id>',
        build: _profileRemove,
        write: _renderProfiles,
      ),
    ],
  ),
  CtlCommandGroup(
    name: 'progress-only',
    summary: '仅进度记录',
    summaryEn: 'Progress-only records',
    defaultCommand: 'ls',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'ls',
        summary: '列出配对设备上未入本机库的进度',
        summaryEn: 'List progress for items absent from this library',
        fixed: CtlRequestSpec.get('$_api/progress-only'),
        write: _renderProgressOnly,
      ),
      CtlCommandSpec(
        name: 'rm',
        summary: '删除一条记录，仍有该条目的设备下次同步时会重建',
        summaryEn:
            'Delete a record, recreated at next sync if a device still has the item',
        usage: '<book|audiobook|video|manga_chapters> <key> --yes',
        build: _progressRemove,
      ),
    ],
  ),
  CtlCommandGroup(
    name: 'backup',
    summary: '整机备份',
    summaryEn: 'Server backups',
    defaultCommand: 'ls',
    aliases: <String>['backups'],
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'ls',
        summary: '备份目录为 <data>/backups/，下载用 GET /api/admin/backups/<name>',
        summaryEn:
            'Stored in <data>/backups/, download via GET /api/admin/backups/<name>',
        fixed: CtlRequestSpec.get('$_api/backups'),
        write: _renderBackups,
      ),
      CtlCommandSpec(
        name: 'create',
        summary: '创建备份',
        summaryEn: 'Create a backup',
        usage: '[--no-documents]',
        build: _backupCreate,
      ),
      CtlCommandSpec(
        name: 'rm',
        summary: '删除备份',
        summaryEn: 'Remove a backup',
        usage: '<name>',
        build: _backupRemove,
      ),
    ],
  ),
  CtlCommandGroup(
    name: 'p2p',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: '',
        summary: 'P2P 隧道状态',
        summaryEn: 'P2P tunnel status',
        fixed: CtlRequestSpec.get('$_api/p2p'),
      ),
    ],
  ),
  CtlCommandGroup(
    name: 'upload',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: '',
        summary: '分块断点续传到库根，传完记得 scan',
        summaryEn: 'Resume a chunked upload to a library root, then run scan',
        usage: '<文件…> --lib <id> [--path <目录>]',
        usageEn: '<files…> --lib <id> [--path <directory>]',
        run: _upload,
      ),
    ],
  ),
  CtlCommandGroup(
    name: 'raw',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: '',
        summary: '直调 admin 接口',
        summaryEn: 'Call an admin endpoint directly',
        usage: "<GET|POST|PUT|DELETE> </api/admin/...> ['<json>']",
        build: _raw,
      ),
    ],
  ),
];

/// `ctl settings subtitle-key <来源>` 读 key 的环境变量（与服务端同名）。
const Map<String, String> _kCtlSubtitleKeyEnv = <String, String>{
  'opensubtitles': 'FUSHI_OPENSUBTITLES_API_KEY',
  'subdl': 'FUSHI_SUBDL_API_KEY',
  'jimaku': 'FUSHI_JIMAKU_API_KEY',
};

bool _wantsFollow(CtlCommandContext ctx) => ctx.flag('follow');

CtlRequestSpec _pairRevoke(CtlCommandContext ctx) =>
    CtlRequestSpec.delete('$_api/pairing/peers/${_segment(ctx)}');
CtlRequestSpec _pairOwner(CtlCommandContext ctx) => CtlRequestSpec.put(
  '$_api/pairing/peers/${_segment(ctx)}/owner',
  body: <String, Object?>{'owner': _onOff(ctx, 1)},
);

CtlRequestSpec _libraryAdd(CtlCommandContext ctx) => CtlRequestSpec.post(
  '$_api/libraries',
  body: <String, Object?>{
    'path': ctx.positional(0, 'path'),
    'kind': ctx.args['kind'],
    'id': ?ctx.args['id'],
  },
);
CtlRequestSpec _libraryRemove(CtlCommandContext ctx) => CtlRequestSpec.delete(
  '$_api/libraries/${_segment(ctx)}',
  query: ctx.flag('purge') ? const <String, String>{'purge': 'true'} : null,
);
CtlRequestSpec _libraryContents(CtlCommandContext ctx) {
  if (ctx.rest.isNotEmpty && ctx.rest.first != 'ls') {
    throw CtlUsageError(tr('请指定 ls 或 rm', 'Expected ls or rm'));
  }
  return const CtlRequestSpec.get('$_api/library/contents');
}

CtlRequestSpec _libraryDelete(CtlCommandContext ctx) {
  final String kind = ctx.positional(0, 'book|video');
  if (kind != 'book' && kind != 'video') {
    throw CtlUsageError(tr('只可删除 book 或 video', 'Expected book or video'));
  }
  return CtlRequestSpec.delete(
    '$_api/library/contents/${kind}s/${_segment(ctx, 1)}',
  );
}

CtlRequestSpec _scan(CtlCommandContext ctx) => CtlRequestSpec.post(
  '$_api/scan',
  body: <String, Object?>{'prune': ?ctx.explicitFlag('prune')},
);

CtlRequestSpec _task(CtlCommandContext ctx) =>
    CtlRequestSpec.get('$_api/tasks/${_segment(ctx)}');
CtlRequestSpec _jobRemove(CtlCommandContext ctx) =>
    CtlRequestSpec.delete('$_api/jobs/${_segment(ctx)}');

Future<ExitCode> _downloadAdd(
  CtlCommandContext ctx,
  CtlTransport transport,
  CommandIo io,
) => runCtlDownloadAdd(
  transport,
  ctx,
  io: io,
  fetch: (ctx as _ServerContext).fetchTorrent,
);
CtlRequestSpec _downloadCancel(CtlCommandContext ctx) =>
    CtlRequestSpec.post('$_api/downloads/${_segment(ctx)}/cancel');
CtlRequestSpec _downloadRetry(CtlCommandContext ctx) =>
    CtlRequestSpec.post('$_api/downloads/${_segment(ctx)}/retry');
CtlRequestSpec _downloadRemove(CtlCommandContext ctx) =>
    CtlRequestSpec.delete('$_api/downloads/${_segment(ctx)}');
CtlRequestSpec _downloadSubtitles(CtlCommandContext ctx) =>
    CtlRequestSpec.get('$_api/downloads/${_segment(ctx)}/subtitles');

Map<String, Object?> _body(CtlCommandContext ctx) =>
    _jsonObject(ctx.positional(0, 'json'));
CtlRequestSpec _subscriptionAdd(CtlCommandContext ctx) =>
    CtlRequestSpec.post('$_api/subscriptions', body: _body(ctx));
CtlRequestSpec _subscriptionCheck(CtlCommandContext ctx) => CtlRequestSpec.post(
  ctx.rest.isEmpty
      ? '$_api/subscriptions/check'
      : '$_api/subscriptions/${_segment(ctx)}/check',
);
CtlRequestSpec _subscriptionEnable(CtlCommandContext ctx) =>
    _setSubscription(ctx, true);
CtlRequestSpec _subscriptionDisable(CtlCommandContext ctx) =>
    _setSubscription(ctx, false);
CtlRequestSpec _setSubscription(CtlCommandContext ctx, bool enabled) =>
    CtlRequestSpec.post(
      '$_api/subscriptions/${_segment(ctx)}/enable',
      body: <String, Object?>{'enabled': enabled},
    );
CtlRequestSpec _subscriptionRemove(CtlCommandContext ctx) =>
    CtlRequestSpec.delete('$_api/subscriptions/${_segment(ctx)}');

CtlRequestSpec _modelPull(CtlCommandContext ctx) => CtlRequestSpec.post(
  '$_api/models/pull',
  body: <String, Object?>{'model': ctx.positional(0, 'model')},
);
CtlRequestSpec _settingsSet(CtlCommandContext ctx) =>
    CtlRequestSpec.put('$_api/settings', body: _body(ctx));
CtlRequestSpec _indexersSet(CtlCommandContext ctx) =>
    CtlRequestSpec.put('$_api/resource-indexers', body: _body(ctx));

String _subtitleProvider(CtlCommandContext ctx) {
  final String provider = ctx.positional(0, 'provider');
  if (!_kCtlSubtitleKeyEnv.containsKey(provider)) {
    throw CtlUsageError(tr('未知字幕来源', 'Unknown subtitle source'));
  }
  return provider;
}

CtlRequestSpec _subtitleKey(CtlCommandContext ctx) {
  final String id = _subtitleProvider(ctx);
  if (ctx.rest.length > 1) {
    if (ctx.rest[1] != 'clear') {
      throw CtlUsageError(
        tr(
          '密钥请从 stdin 或环境变量传入',
          'Supply the key via stdin or an environment variable',
        ),
      );
    }
    return _subtitleChange(id, const <String, Object?>{'clearApiKey': true});
  }
  final String env = _kCtlSubtitleKeyEnv[id]!;
  final String key = (ctx.readSecret!(env) ?? '').trim();
  if (key.isEmpty) {
    throw CtlUsageError(
      tr(
        '没有读到 key：经 stdin 传入，或设置 $env',
        'No key read: pipe it through stdin, or set $env',
      ),
    );
  }
  return _subtitleChange(id, <String, Object?>{'apiKey': key});
}

CtlRequestSpec _subtitleSource(CtlCommandContext ctx) => _subtitleChange(
  _subtitleProvider(ctx),
  <String, Object?>{'enabled': _onOff(ctx, 1)},
);
CtlRequestSpec _subtitleChange(String id, Map<String, Object?> change) =>
    CtlRequestSpec.put(
      '$_api/settings',
      body: <String, Object?>{
        'subtitleProviders': <String, Object?>{id: change},
      },
    );

CtlRequestSpec _ankiLanding(CtlCommandContext ctx) => CtlRequestSpec.post(
  '$_api/anki/landing',
  body: <String, Object?>{'enabled': _onOff(ctx)},
);
CtlRequestSpec _ankiConfig(CtlCommandContext ctx) =>
    CtlRequestSpec.put('$_api/anki/settings', body: _body(ctx));
CtlRequestSpec _ankiLogout(CtlCommandContext ctx) => CtlRequestSpec.post(
  '$_api/anki/logout',
  body: <String, Object?>{'discardUnsynced': ctx.flag('discard-unsynced')},
);
CtlRequestSpec _ankiLogin(CtlCommandContext ctx) {
  final String? user = ctx.option('user');
  if (user == null) throw CtlUsageError(tr('缺少 --user', 'Missing --user'));
  final String? password = ctx.readSecret!('FUSHI_ANKI_PASSWORD');
  if (password == null || password.isEmpty) {
    throw CtlUsageError(
      tr(
        '没有读到密码：经 stdin 传入，或设置 FUSHI_ANKI_PASSWORD',
        'Could not read the password: pass it via stdin, or set FUSHI_ANKI_PASSWORD',
      ),
    );
  }
  return CtlRequestSpec.post(
    '$_api/anki/login',
    body: <String, Object?>{
      'username': user,
      'password': password,
      'endpoint': ?ctx.args['endpoint'],
      if (ctx.flag('accept-ankiweb')) 'acceptAnkiWeb': true,
    },
  );
}

// 仅服务端持有多份复习库。内容操作由共享的 serverSrsDataCommands 提供。
CtlRequestSpec _srsSet(Map<String, Object?> data) =>
    CtlRequestSpec.put('$_api/srs', body: data);
CtlRequestSpec _srsAdd(CtlCommandContext ctx) => _srsSet(<String, Object?>{
  'addProfiles': <String>[ctx.positional(0, 'uid')],
});
CtlRequestSpec _srsRemove(CtlCommandContext ctx) => _srsSet(<String, Object?>{
  'removeProfiles': <String>[ctx.positional(0, 'uid')],
});
CtlRequestSpec _srsDefault(CtlCommandContext ctx) =>
    _srsSet(<String, Object?>{'defaultProfile': ctx.positional(0, 'uid')});
CtlRequestSpec _srsOff(CtlCommandContext ctx) =>
    _srsSet(const <String, Object?>{'profiles': <String>[]});
CtlRequestSpec _srsSync(CtlCommandContext ctx) => CtlRequestSpec.post(
  '$_api/srs/sync',
  body: <String, Object?>{'profile': ?ctx.optionalPositional(0)},
);
CtlRequestSpec _srsAnki(CtlCommandContext ctx) => _srsSet(<String, Object?>{
  'ankiConnect': <String, Object?>{'enabled': _onOff(ctx)},
});
CtlRequestSpec _srsConfig(CtlCommandContext ctx) => _srsSet(_body(ctx));
CtlRequestSpec _srsDevices(CtlCommandContext ctx) => CtlRequestSpec.get(
  '$_api/srs/devices',
  query: ctx.rest.isEmpty ? null : <String, String>{'profile': ctx.rest.first},
);
CtlRequestSpec _srsTrust(CtlCommandContext ctx) => _srsDeviceTrust(ctx, true);
CtlRequestSpec _srsReject(CtlCommandContext ctx) => _srsDeviceTrust(ctx, false);
CtlRequestSpec _srsDeviceTrust(CtlCommandContext ctx, bool trust) =>
    CtlRequestSpec.post(
      '$_api/srs/devices/trust',
      body: <String, Object?>{
        'device': ctx.positional(0, 'device'),
        'trust': trust,
        'profile': ?ctx.optionalPositional(1),
      },
    );
CtlRequestSpec _srsMigration(CtlCommandContext ctx) {
  if (ctx.rest.isNotEmpty && ctx.rest.first != 'status') {
    throw CtlUsageError(
      tr('请指定 status、start 或 cancel', 'Expected status, start or cancel'),
    );
  }
  return const CtlRequestSpec.get('$_api/srs/migration');
}

CtlRequestSpec _profileShare(CtlCommandContext ctx) =>
    CtlRequestSpec.post('$_api/profiles/${_segment(ctx)}/share');
CtlRequestSpec _profileRemove(CtlCommandContext ctx) =>
    CtlRequestSpec.delete('$_api/profiles/${_segment(ctx)}');
CtlRequestSpec _progressRemove(CtlCommandContext ctx) {
  if (!ctx.flag('yes')) {
    throw CtlUsageError(
      tr(
        '删除这条进度记录，确认请加 --yes',
        'Add --yes to confirm deleting this progress record',
      ),
    );
  }
  return CtlRequestSpec.delete(
    '$_api/progress-only/${_segment(ctx)}/${_segment(ctx, 1)}',
  );
}

CtlRequestSpec _backupCreate(CtlCommandContext ctx) => CtlRequestSpec.post(
  '$_api/backups',
  body: <String, Object?>{'documents': ctx.flag('documents')},
);
CtlRequestSpec _backupRemove(CtlCommandContext ctx) =>
    CtlRequestSpec.delete('$_api/backups/${_segment(ctx)}');

void _renderLibraries(Object? data, StringSink out) =>
    _renderList('libraries', data, out);
void _renderTasks(Object? data, StringSink out) =>
    _renderList('tasks', data, out);
void _renderJobs(Object? data, StringSink out) =>
    _renderList('jobs', data, out);
void _renderSubscriptions(Object? data, StringSink out) =>
    _renderList('subscriptions', data, out);
void _renderProfiles(Object? data, StringSink out) =>
    _renderList('profiles', data, out);
void _renderContents(Object? data, StringSink out) =>
    _renderList('items', data, out);
