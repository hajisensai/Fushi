part of 'ctl_commands.dart';

/// 每条命令调的端点都引用 admin_endpoints.dart 里的 [OpSpec]（路径、method 只在声明里
/// 写一次）。只有原始直调（`raw`）与多请求动作不经 op，守卫见 ctl_registry_test。
/// 不是 `const`：`libraries add` 的声明（[ServerOps.libraryAdd]）运行期派生。
final List<CtlCommandGroup> _adminCommands = <CtlCommandGroup>[
  const CtlCommandGroup(
    name: 'status',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: '',
        summary: '运行状态',
        summaryEn: 'Run status',
        op: ServerOps.status,
        call: _noArgs,
        write: _renderStatus,
      ),
    ],
  ),
  const CtlCommandGroup(
    name: 'logs',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: '',
        summary: '最近日志（-f 持续跟随）',
        summaryEn: 'Recent logs (-f keeps following)',
        usage: '[-f|--follow]',
        op: AdminEndpoints.logs,
        call: _noArgs,
        write: _renderLogs,
        runWhen: _wantsFollow,
        run: _followLogs,
      ),
    ],
  ),
  const CtlCommandGroup(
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
        op: AdminEndpoints.pairing,
        call: _noArgs,
        write: _renderPairing,
      ),
      CtlCommandSpec(
        name: 'link',
        summary: '生成一次性链接（另一台设备运行 fushi_cli peer pair <链接> --yes）',
        summaryEn:
            'Issue a one-time link (peer runs fushi_cli peer pair <link> --yes)',
        op: AdminEndpoints.pairingLink,
        call: _noArgs,
        write: _renderPairLink,
      ),
      CtlCommandSpec(
        name: 'revoke',
        summary: '撤销配对',
        summaryEn: 'Revoke pairing',
        usage: '<peerId> --yes',
        op: AdminEndpoints.pairingPeerRevoke,
        call: _pairRevoke,
      ),
      CtlCommandSpec(
        name: 'owner',
        summary: '标记或取消「我的设备」，可跟随本机排行榜账户自动登录',
        summaryEn:
            'Toggle owner status for automatic sign-in with the local leaderboard account',
        usage: '<peerId> on|off',
        op: AdminEndpoints.pairingPeerOwner,
        call: _pairOwner,
      ),
      CtlCommandSpec(
        name: 'extensions',
        summary: '浏览器扩展：已签发的 token（不含 token 本身）、该填的地址、连不连得上、制的卡去哪',
        summaryEn:
            'Browser extensions: issued tokens (never the token itself), the address to use, whether it can connect, and where cards go',
        op: AdminEndpoints.extensionTokens,
        call: _noArgs,
        write: _renderExtensionTokens,
      ),
      CtlCommandSpec(
        name: 'extensions add',
        summary: '给一个浏览器扩展签一枚 token，只显示这一次',
        summaryEn: 'Issue a token for one browser extension, shown only once',
        usage: '[名字]',
        usageEn: '[name]',
        op: AdminEndpoints.extensionTokenIssue,
        call: _extensionTokenAdd,
        write: _renderIssuedExtensionToken,
      ),
      CtlCommandSpec(
        name: 'extensions revoke',
        summary: '吊销一枚浏览器扩展 token，立即生效',
        summaryEn: 'Revoke a browser extension token, effective immediately',
        usage: '<id> --yes',
        op: AdminEndpoints.extensionTokenRevoke,
        call: _byId,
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
      const CtlCommandSpec(
        name: 'ls',
        summary: '列出库根',
        summaryEn: 'List library roots',
        op: ServerOps.libraryList,
        call: _noArgs,
        write: _renderLibraries,
      ),
      CtlCommandSpec(
        name: 'add',
        summary: '添加库根',
        summaryEn: 'Add a library root',
        usage:
            '<path> [--kind video|book|manga|audiobook] [--id x]（配 --url 时 path 要写服务端上的绝对路径）',
        usageEn:
            '<path> [--kind video|book|manga|audiobook] [--id x] (with --url, path must be absolute on the server)',
        op: ServerOps.libraryAdd,
        call: _libraryAdd,
        write: _renderLibraries,
      ),
      const CtlCommandSpec(
        name: 'rm',
        summary: '移除库根（文件与条目保留）；--purge 先删掉文件已消失的条目，不能恢复',
        summaryEn:
            'Remove a library root (files and items stay); --purge first deletes items whose files are gone, which cannot be undone',
        usage: '<id> [--purge --yes]',
        op: ServerOps.libraryRemove,
        call: _libraryRemove,
        write: _renderLibraries,
      ),
      const CtlCommandSpec(
        name: 'contents',
        summary: '列出向配对设备提供的内容（来自推送、扫描或下载）',
        summaryEn:
            'List content served to paired devices (pushed, scanned or downloaded)',
        usage: '[ls]',
        op: ServerOps.libraryContents,
        call: _libraryContents,
        write: _renderContents,
      ),
      const CtlCommandSpec(
        name: 'contents rm',
        summary:
            '删除设备推送的、或已移除的库根留下的条目（原文件不删），配对设备下次同步时也会删除；同一本书若还在现有库根里（例如换了目录），下次扫描会重新入库，阅读进度从头开始',
        summaryEn:
            'Delete a device upload or an item left by a removed root (files stay), also removed on paired devices at next sync; if the same book is still in a current root (e.g. after moving the folder), the next scan adds it again with reading progress starting over',
        usage: 'book|video <id> --yes',
        op: AdminEndpoints.libraryContentBookDelete,
        call: _libraryDelete,
      ),
    ],
  ),
  const CtlCommandGroup(
    name: 'scan',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: '',
        summary: '启动后台扫描，返回 taskId',
        summaryEn: 'Start a background library scan and return a taskId',
        usage: '[--prune|--no-prune]',
        op: ServerOps.scan,
        call: _scan,
      ),
    ],
  ),
  const CtlCommandGroup(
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
        op: AdminEndpoints.taskList,
        call: _noArgs,
        write: _renderTasks,
      ),
      CtlCommandSpec(
        name: 'get',
        summary: '查看任务状态',
        summaryEn: 'Get task status',
        usage: '<taskId>',
        op: ServerOps.taskGet,
        call: _task,
      ),
    ],
  ),
  const CtlCommandGroup(
    name: 'jobs',
    summary: '通用任务',
    summaryEn: 'Generic jobs',
    defaultCommand: 'ls',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'ls',
        summary: '列出任务',
        summaryEn: 'List jobs',
        op: ServerHostJobOps.list,
        call: _noArgs,
        write: _renderJobs,
      ),
      CtlCommandSpec(
        name: 'rm',
        summary: '删除任务',
        summaryEn: 'Remove a job',
        usage: '<id> --yes',
        op: ServerHostJobOps.delete,
        call: _jobRemove,
      ),
      ..._hostJobs,
    ],
  ),
  const CtlCommandGroup(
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
        op: ServerDownloadOps.list,
        call: _noArgs,
        write: _renderJobs,
      ),
      CtlCommandSpec(
        name: 'add',
        summary: '新建下载，--list-files 只列文件',
        summaryEn:
            'Start a download or only list torrent files with --list-files',
        usage:
            '--title t (<magnet> | --magnet m | --torrent <路径|URL>) [--select <正则>]... [--index n]... [--year y] [--provider anidb|mal|tmdb|bangumi --external-id id] [--media-kind movie|tv] [--subtitle-policy none|bestEffort|required] | --torrent <路径|URL> --list-files',
        usageEn:
            '--title t (<magnet> | --magnet m | --torrent <path|URL>) [--select <regex>]... [--index n]... [--year y] [--provider anidb|mal|tmdb|bangumi --external-id id] [--media-kind movie|tv] [--subtitle-policy none|bestEffort|required] | --torrent <path|URL> --list-files',
        run: _downloadAdd,
      ),
      CtlCommandSpec(
        name: 'cancel',
        summary: '取消下载',
        summaryEn: 'Cancel a download',
        usage: '<id>',
        op: ServerDownloadOps.cancel,
        call: _downloadCancel,
      ),
      CtlCommandSpec(
        name: 'retry',
        summary: '重试下载',
        summaryEn: 'Retry a download',
        usage: '<id>',
        op: ServerDownloadOps.retry,
        call: _downloadRetry,
      ),
      CtlCommandSpec(
        name: 'rm',
        summary: '移除下载',
        summaryEn: 'Remove a download',
        usage: '<id> --yes',
        op: ServerDownloadOps.delete,
        call: _downloadRemove,
      ),
      CtlCommandSpec(
        name: 'subtitles',
        summary: '查看下载的字幕',
        summaryEn: 'Show downloaded subtitles',
        usage: '<id>',
        op: ServerDownloadOps.subtitles,
        call: _downloadSubtitles,
        write: _renderJobSubtitles,
      ),
    ],
  ),
  const CtlCommandGroup(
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
        op: ServerSubscriptionOps.list,
        call: _noArgs,
        write: _renderSubscriptions,
      ),
      CtlCommandSpec(
        name: 'add',
        summary: '添加订阅',
        summaryEn: 'Add a subscription',
        usage: "'<json>'",
        op: ServerSubscriptionOps.create,
        call: _subscriptionAdd,
      ),
      CtlCommandSpec(
        name: 'check',
        summary: '检查指定订阅或全部订阅',
        summaryEn: 'Check one or all subscriptions',
        usage: '[id]',
        op: ServerSubscriptionOps.check,
        call: _subscriptionCheck,
      ),
      CtlCommandSpec(
        name: 'enable',
        summary: '启用订阅',
        summaryEn: 'Enable a subscription',
        usage: '<id>',
        op: ServerSubscriptionOps.setEnabled,
        call: _subscriptionEnable,
      ),
      CtlCommandSpec(
        name: 'disable',
        summary: '停用订阅',
        summaryEn: 'Disable a subscription',
        usage: '<id>',
        op: ServerSubscriptionOps.setEnabled,
        call: _subscriptionDisable,
      ),
      CtlCommandSpec(
        name: 'rm',
        summary: '删除订阅',
        summaryEn: 'Delete a subscription',
        usage: '<id> --yes',
        op: ServerSubscriptionOps.delete,
        call: _subscriptionRemove,
      ),
    ],
  ),
  const CtlCommandGroup(
    name: 'models',
    summary: '模型',
    summaryEn: 'Models',
    defaultCommand: 'ls',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'ls',
        summary: '查看模型状态',
        summaryEn: 'Show model status',
        op: ServerOps.modelList,
        call: _noArgs,
        write: _renderModels,
      ),
      CtlCommandSpec(
        name: 'pull',
        summary: '下载模型',
        summaryEn: 'Download a model',
        usage: '<语言 tag|ocr|ocr:key>',
        usageEn: '<language tag|ocr|ocr:key>',
        op: ServerOps.modelPull,
        call: _modelPull,
      ),
    ],
  ),
  const CtlCommandGroup(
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
        op: ServerOps.settingsGet,
        call: _noArgs,
      ),
      CtlCommandSpec(
        name: 'set',
        summary: '修改设置',
        summaryEn: 'Update settings',
        usage: "'<json>'",
        op: AdminEndpoints.settingsPut,
        call: _settingsSet,
      ),
      CtlCommandSpec(
        name: 'subtitle-key',
        summary: '设置或清除字幕 key，从 stdin 或 FUSHI_<来源>_API_KEY 读取，不进 argv，不回显',
        summaryEn:
            'Store or clear a subtitle key from stdin or FUSHI_<SOURCE>_API_KEY, never argv or echoed output',
        usage: 'opensubtitles|subdl|jimaku [clear]',
        op: AdminEndpoints.settingsPut,
        call: _subtitleKey,
        write: _renderSubtitleProviders,
      ),
      CtlCommandSpec(
        name: 'subtitle-source',
        summary: '启用或停用字幕来源',
        summaryEn: 'Enable or disable a subtitle source',
        usage: 'opensubtitles|subdl|jimaku on|off',
        op: AdminEndpoints.settingsPut,
        call: _subtitleSource,
        write: _renderSubtitleProviders,
      ),
    ],
  ),
  const CtlCommandGroup(
    name: 'ai',
    summary: '外部 AI 操作时，用到 AI 的部分由谁做',
    summaryEn: 'Who does the AI part when an external AI operates this server',
    defaultCommand: 'route-ls',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'route-ls',
        summary: '记住的决定与各功能的做法',
        summaryEn: 'Remembered choices and what each feature does',
        op: ServerAiRouteOps.list,
        call: aiRouteListCall,
        render: renderAiRoutes,
      ),
      CtlCommandSpec(
        name: 'route-set',
        summary: '记住由谁做：api = 用 API，agent = 外部 AI 自己做；脚本先跑一次就不再问',
        summaryEn:
            'Remember it: api = the configured API, agent = the external AI itself; run once and scripts are not asked again',
        usage: '<api|agent> [--feature f]',
        op: ServerAiRouteOps.set,
        call: aiRouteSetCall,
        render: renderAiRoutes,
      ),
      CtlCommandSpec(
        name: 'route-clear',
        summary: '忘掉记住的决定，回到每次询问',
        summaryEn: 'Forget the remembered choice and ask each time again',
        usage: '[--feature f]',
        op: ServerAiRouteOps.clear,
        call: aiRouteClearCall,
        render: renderAiRoutes,
      ),
      CtlCommandSpec(
        name: 'pending',
        summary: '续读一次操作交给外部 AI 判断的项（id 与 after 在结果的 aiPendingInfo 里）',
        summaryEn:
            'Read on in what an operation left for the external AI to decide (id and after are in aiPendingInfo)',
        usage: '<id> [--after n] [--limit n]',
        op: ServerAiRouteOps.pending,
        call: aiPendingCall,
      ),
      CtlCommandSpec(
        name: 'pending-done',
        summary: '说一声其中一份判断完了、没有（更多）要写回的',
        summaryEn: 'Say one question is settled with nothing (more) to write',
        usage: '<id> <n> [--keys k1,k2]',
        op: ServerAiRouteOps.pendingDone,
        call: aiPendingDoneCall,
      ),
    ],
  ),
  const CtlCommandGroup(
    name: 'word-audio',
    summary: '单词发音来源',
    summaryEn: 'Word pronunciation sources',
    defaultCommand: 'get',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'get',
        summary: '查看发音来源（顺序即优先级）',
        summaryEn: 'Show the sources, in priority order',
        op: AdminEndpoints.wordAudio,
        call: _noArgs,
      ),
      CtlCommandSpec(
        name: 'set',
        summary: '整表替换发音来源',
        summaryEn: 'Replace the sources',
        usage: "'<json>'",
        op: AdminEndpoints.wordAudioPut,
        call: _wordAudioSet,
      ),
    ],
  ),
  const CtlCommandGroup(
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
        op: AdminEndpoints.resourceIndexers,
        call: _noArgs,
      ),
      CtlCommandSpec(
        name: 'set',
        summary: '修改索引器',
        summaryEn: 'Update indexers',
        usage: "'<json>'",
        op: AdminEndpoints.resourceIndexersPut,
        call: _indexersSet,
      ),
    ],
  ),
  const CtlCommandGroup(
    name: 'anki',
    summary: 'Anki 同步',
    summaryEn: 'Anki sync',
    defaultCommand: 'status',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'status',
        summary: '查看同步状态',
        summaryEn: 'Show sync status',
        op: ServerOps.ankiStatus,
        call: _noArgs,
      ),
      CtlCommandSpec(
        name: 'sync',
        summary: '立即同步',
        summaryEn: 'Sync now',
        op: ServerOps.ankiSync,
        call: _noArgs,
      ),
      CtlCommandSpec(
        name: 'refresh',
        summary: '刷新状态',
        summaryEn: 'Refresh status',
        op: AdminEndpoints.ankiRefresh,
        call: _noArgs,
      ),
      CtlCommandSpec(
        name: 'run',
        summary: '立即执行',
        summaryEn: 'Run now',
        op: AdminEndpoints.ankiRun,
        call: _noArgs,
      ),
      CtlCommandSpec(
        name: 'retry',
        summary: '重试失败的任务',
        summaryEn: 'Retry failed tasks',
        op: AdminEndpoints.ankiRetry,
        call: _noArgs,
      ),
      CtlCommandSpec(
        name: 'landing',
        summary: '切换落地开关',
        summaryEn: 'Toggle landing',
        usage: 'on|off',
        op: ServerOps.ankiLanding,
        call: _ankiLanding,
      ),
      CtlCommandSpec(
        name: 'config',
        summary: '修改 Anki 设置',
        summaryEn: 'Update Anki settings',
        usage: "'<json>'",
        op: AdminEndpoints.ankiSettingsPut,
        call: _ankiConfig,
      ),
      CtlCommandSpec(
        name: 'external',
        summary:
            '把卡发到你电脑上的 Anki（AnkiConnect）；--with-key 从 stdin 或 FUSHI_ANKI_CONNECT_KEY 读密钥',
        summaryEn:
            'Send cards to Anki on your computer (AnkiConnect); --with-key reads the key from stdin or FUSHI_ANKI_CONNECT_KEY',
        usage: 'on|off [--address http://192.168.1.5:8765] [--with-key]',
        op: AdminEndpoints.ankiExternalPut,
        call: _ankiExternal,
      ),
      CtlCommandSpec(
        name: 'login',
        summary: '登录，密码从 stdin 或 FUSHI_ANKI_PASSWORD 读取',
        summaryEn:
            'Sign in with the password from stdin or FUSHI_ANKI_PASSWORD',
        usage: '--user u [--endpoint e] [--accept-ankiweb]',
        op: AdminEndpoints.ankiLogin,
        call: _ankiLogin,
      ),
      CtlCommandSpec(
        name: 'logout',
        summary: '退出登录',
        summaryEn: 'Sign out',
        usage: '[--discard-unsynced --yes]',
        op: AdminEndpoints.ankiLogout,
        call: _ankiLogout,
      ),
    ],
  ),
  const CtlCommandGroup(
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
        op: ServerOps.srsStatus,
        call: _noArgs,
      ),
      CtlCommandSpec(
        name: 'profiles',
        summary: '列出同步目录里能选的 profile',
        summaryEn: 'List profiles in the sync directory',
        op: ServerOps.srsProfiles,
        call: _noArgs,
        write: _renderProfiles,
      ),
      CtlCommandSpec(
        name: 'add',
        summary: '提供这份 profile',
        summaryEn: 'Serve this profile',
        usage: '<uid>',
        op: AdminEndpoints.srsPut,
        call: _srsAdd,
      ),
      CtlCommandSpec(
        name: 'remove',
        summary: '停止提供这份 profile',
        summaryEn: 'Stop serving this profile',
        usage: '<uid>',
        op: AdminEndpoints.srsPut,
        call: _srsRemove,
      ),
      CtlCommandSpec(
        name: 'default',
        summary: '选择默认 profile',
        summaryEn: 'Choose the default profile',
        usage: '<uid>',
        op: AdminEndpoints.srsPut,
        call: _srsDefault,
      ),
      CtlCommandSpec(
        name: 'off',
        summary: '停止提供所有 profile',
        summaryEn: 'Stop serving all profiles',
        op: AdminEndpoints.srsPut,
        call: _srsOff,
      ),
      CtlCommandSpec(
        name: 'sync',
        summary: '立即同步',
        summaryEn: 'Sync now',
        usage: '[<uid>]',
        op: ServerOps.srsSync,
        call: _srsSync,
      ),
      CtlCommandSpec(
        name: 'ankiconnect',
        summary:
            '允许 Yomitan 等工具经 AnkiConnect 接口把卡加进这台服务端的 Fushi 复习（默认关；不往桌面 Anki 发卡）',
        summaryEn:
            'Let tools such as Yomitan add cards to Fushi review on this server over AnkiConnect (off by default; does not send cards to desktop Anki)',
        usage: 'on|off',
        op: AdminEndpoints.srsPut,
        call: _srsAnki,
      ),
      CtlCommandSpec(
        name: 'config',
        summary: '修改复习库配置',
        summaryEn: 'Update review library settings',
        usage: "'<json>'",
        op: AdminEndpoints.srsPut,
        call: _srsConfig,
      ),
      CtlCommandSpec(
        name: 'devices',
        summary: '列出未信任的设备及扣留的删除与清除',
        summaryEn: 'List untrusted devices and held deletes or purges',
        usage: '[<uid>]',
        op: ServerOps.srsDevices,
        call: _srsDevices,
        write: _renderSrsDevices,
      ),
      CtlCommandSpec(
        name: 'trust',
        summary: '信任设备，扣留的操作立即生效',
        summaryEn: 'Trust a device and apply its held changes',
        usage: '<device> [<uid>]',
        op: AdminEndpoints.srsDevicesTrust,
        call: _srsTrust,
        write: _renderSrsDevices,
      ),
      CtlCommandSpec(
        name: 'reject',
        summary: '拒绝设备，继续扣留操作',
        summaryEn: 'Reject a device and keep holding its changes',
        usage: '<device> [<uid>]',
        op: AdminEndpoints.srsDevicesTrust,
        call: _srsReject,
        write: _renderSrsDevices,
      ),
      CtlCommandSpec(
        name: 'migration',
        summary: '查看复习库换代状态与处置说明',
        summaryEn: 'Show migration status and advice',
        usage: '[status]',
        op: ServerOps.srsMigration,
        call: _srsMigration,
        write: _renderSrsMigration,
      ),
      CtlCommandSpec(
        name: 'migration start',
        summary: '开始或重跑换代',
        summaryEn: 'Start or rerun migration',
        op: ServerOps.srsMigrationStart,
        call: _noArgs,
        write: _renderSrsMigration,
      ),
      CtlCommandSpec(
        name: 'migration cancel',
        summary: '叫停换代',
        summaryEn: 'Cancel migration',
        op: ServerOps.srsMigrationCancel,
        call: _noArgs,
        write: _renderSrsMigration,
      ),
      ...serverSrsDataCommands,
    ],
  ),
  const CtlCommandGroup(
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
        op: AdminEndpoints.profiles,
        call: _noArgs,
        write: _renderProfiles,
      ),
      CtlCommandSpec(
        name: 'share',
        summary: '共享档案',
        summaryEn: 'Share a profile',
        usage: '<id>',
        op: AdminEndpoints.profileShare,
        call: _profileShare,
        write: _renderProfiles,
      ),
      CtlCommandSpec(
        name: 'rm',
        summary: '删除档案',
        summaryEn: 'Remove a profile',
        usage: '<id> --yes',
        op: AdminEndpoints.profileDelete,
        call: _profileRemove,
        write: _renderProfiles,
      ),
    ],
  ),
  const CtlCommandGroup(
    name: 'progress-only',
    summary: '仅进度记录',
    summaryEn: 'Progress-only records',
    defaultCommand: 'ls',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'ls',
        summary: '列出配对设备上未入本机库的进度',
        summaryEn: 'List progress for items absent from this library',
        op: AdminEndpoints.progressOnlyList,
        call: _noArgs,
        write: _renderProgressOnly,
      ),
      CtlCommandSpec(
        name: 'rm',
        summary: '删除一条记录，仍有该条目的设备下次同步时会重建',
        summaryEn:
            'Delete a record, recreated at next sync if a device still has the item',
        usage: '<book|audiobook|video|manga_chapters> <key> --yes',
        op: AdminEndpoints.progressOnlyDelete,
        call: _progressRemove,
      ),
    ],
  ),
  const CtlCommandGroup(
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
        op: AdminEndpoints.backups,
        call: _noArgs,
        write: _renderBackups,
      ),
      CtlCommandSpec(
        name: 'create',
        summary: '创建备份',
        summaryEn: 'Create a backup',
        usage: '[--no-documents]',
        op: AdminEndpoints.backupStart,
        call: _backupCreate,
      ),
      CtlCommandSpec(
        name: 'rm',
        summary: '删除备份',
        summaryEn: 'Remove a backup',
        usage: '<name> --yes',
        op: AdminEndpoints.backupDelete,
        call: _backupRemove,
      ),
      // 自动备份（第 4B 期）：立即跑一次 / 计划与状态。
      CtlCommandSpec(
        name: 'run',
        summary: '立即跑一次自动备份',
        summaryEn: 'Run an automatic backup now',
        op: AdminEndpoints.backupRun,
        call: _noArgs,
      ),
      CtlCommandSpec(
        name: 'schedule',
        aliases: <String>['status'],
        summary: '自动备份计划与状态（带 JSON 同 schedule set）',
        summaryEn:
            'Automatic backup schedule and status (with JSON: same as schedule set)',
        usage: "['<json>']",
        op: AdminEndpoints.backupSchedule,
        call: _backupSchedule,
      ),
      CtlCommandSpec(
        name: 'schedule set',
        summary: '改自动备份计划（interval、time、documents、maxTotalGb）',
        summaryEn:
            'Change the automatic backup schedule (interval, time, documents, maxTotalGb)',
        usage: "'<json>'",
        op: AdminEndpoints.backupScheduleSet,
        call: _backupScheduleSet,
      ),
    ],
  ),
  const CtlCommandGroup(
    name: 'device-backups',
    summary: '已配对设备复制来的自动备份',
    summaryEn: 'Automatic backups copied here by paired devices',
    defaultCommand: 'ls',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'ls',
        summary: '按设备列出（下载走 GET /api/admin/device-backups/<设备键>/<id>）',
        summaryEn:
            'List by device (download via GET /api/admin/device-backups/<device key>/<id>)',
        op: AdminEndpoints.deviceBackups,
        call: _noArgs,
        write: _renderDeviceBackups,
      ),
      CtlCommandSpec(
        name: 'rm',
        summary: '删一份；--all 删这台设备的全部（都不可撤销）',
        summaryEn:
            "Remove one copy, or all of that device's copies with --all (cannot be undone)",
        usage: '<设备键> <id>|--all --yes',
        usageEn: '<device key> <id>|--all --yes',
        op: AdminEndpoints.deviceBackupDelete,
        call: _deviceBackupRemove,
        write: _renderDeviceBackupDeleted,
      ),
    ],
  ),
  const CtlCommandGroup(
    name: 'p2p',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: '',
        summary: 'P2P 隧道状态',
        summaryEn: 'P2P tunnel status',
        op: AdminEndpoints.p2p,
        call: _noArgs,
      ),
    ],
  ),
  const CtlCommandGroup(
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
  const CtlCommandGroup(
    name: 'raw',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: '',
        summary: '直调 admin 接口（DELETE 要加 --yes）',
        summaryEn: 'Call an admin endpoint directly (DELETE needs --yes)',
        usage: "<GET|POST|PUT|DELETE> </api/admin/...> ['<json>'] [--yes]",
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

// argv → 端点声明的路径参数与参数值。路径段由声明代入并逐段编码，这里给原值。
CtlOpCall _noArgs(CtlCommandContext ctx) => const CtlOpCall();

Map<String, String> _idPath(CtlCommandContext ctx, [int index = 0]) =>
    <String, String>{'id': ctx.positional(index, 'id')};

CtlOpCall _byId(CtlCommandContext ctx) => CtlOpCall(pathArgs: _idPath(ctx));

/// 用户给的 JSON 对象原样作为参数；值为 null 的键显式发 null（「清掉这一项」）。
CtlOpCall _jsonArgs(Map<String, Object?> json) => CtlOpCall(
  args: json,
  nulls: <String>{
    for (final MapEntry<String, Object?> e in json.entries)
      if (e.value == null) e.key,
  },
);

CtlOpCall _pairRevoke(CtlCommandContext ctx) => _byId(ctx);
CtlOpCall _pairOwner(CtlCommandContext ctx) => CtlOpCall(
  pathArgs: _idPath(ctx),
  args: <String, Object?>{'owner': _onOff(ctx, 1)},
);

CtlOpCall _extensionTokenAdd(CtlCommandContext ctx) =>
    CtlOpCall(args: <String, Object?>{'name': ctx.optionalPositional(0)});

CtlOpCall _libraryAdd(CtlCommandContext ctx) => CtlOpCall(
  args: <String, Object?>{
    'path': _serverFolder(ctx, ctx.positional(0, 'path')),
    'kind': ctx.args['kind'],
    'id': ctx.args['id'],
  },
);

/// 给服务端的目录：连的是本机服务时按当前目录补全相对路径；给了 `--url` 的（可能是别的机器、别的系统，经端口转发
/// 的 127.0.0.1 也是）没法替它补，要求写绝对路径。
String _serverFolder(CtlCommandContext ctx, String raw) {
  if (ctx is! _ServerContext || ctx.localServer) {
    return p.normalize(p.absolute(raw));
  }
  if (p.posix.isAbsolute(raw) || p.windows.isAbsolute(raw)) return raw;
  throw CtlUsageError(
    tr(
      '用 --url 连接时要写服务端上的绝对路径，收到 "$raw"',
      'With --url, give an absolute path on the server, got "$raw"',
    ),
  );
}

CtlOpCall _libraryRemove(CtlCommandContext ctx) => ctx.flag('purge')
    ? CtlOpCall(
        op: AdminEndpoints.libraryRemovePurge,
        pathArgs: _idPath(ctx),
        args: const <String, Object?>{'purge': true},
      )
    : _byId(ctx);
CtlOpCall _libraryContents(CtlCommandContext ctx) {
  if ((ctx.optionalPositional(0) ?? 'ls') != 'ls') {
    throw CtlUsageError(tr('请指定 ls 或 rm', 'Expected ls or rm'));
  }
  return const CtlOpCall();
}

CtlOpCall _libraryDelete(CtlCommandContext ctx) {
  final String kind = ctx.positional(0, 'book|video');
  final OpSpec op = switch (kind) {
    'book' => AdminEndpoints.libraryContentBookDelete,
    'video' => AdminEndpoints.libraryContentVideoDelete,
    _ => throw CtlUsageError(tr('只可删除 book 或 video', 'Expected book or video')),
  };
  return CtlOpCall(op: op, pathArgs: _idPath(ctx, 1));
}

CtlOpCall _scan(CtlCommandContext ctx) =>
    CtlOpCall(args: <String, Object?>{'prune': ctx.explicitFlag('prune')});

CtlOpCall _task(CtlCommandContext ctx) => _byId(ctx);
CtlOpCall _jobRemove(CtlCommandContext ctx) => _byId(ctx);

Future<ExitCode> _downloadAdd(
  CtlCommandContext ctx,
  CtlConnect connect,
  CommandIo io,
) => runCtlDownloadAdd(
  connect,
  ctx,
  io: io,
  fetch: (ctx as _ServerContext).fetchTorrent,
);
CtlOpCall _downloadCancel(CtlCommandContext ctx) => _byId(ctx);
CtlOpCall _downloadRetry(CtlCommandContext ctx) => _byId(ctx);
CtlOpCall _downloadRemove(CtlCommandContext ctx) => _byId(ctx);
CtlOpCall _downloadSubtitles(CtlCommandContext ctx) => _byId(ctx);

Map<String, Object?> _body(CtlCommandContext ctx) =>
    _jsonObject(ctx.positional(0, 'json'));
CtlOpCall _subscriptionAdd(CtlCommandContext ctx) => _jsonArgs(_body(ctx));

/// 不给 id 时检查全部（改调 [ServerSubscriptionOps.checkAll]）。
CtlOpCall _subscriptionCheck(CtlCommandContext ctx) => ctx.positionalCount == 0
    ? const CtlOpCall(op: ServerSubscriptionOps.checkAll)
    : _byId(ctx);
CtlOpCall _subscriptionEnable(CtlCommandContext ctx) =>
    _setSubscription(ctx, true);
CtlOpCall _subscriptionDisable(CtlCommandContext ctx) =>
    _setSubscription(ctx, false);
CtlOpCall _setSubscription(CtlCommandContext ctx, bool enabled) => CtlOpCall(
  pathArgs: _idPath(ctx),
  args: <String, Object?>{'enabled': enabled},
);
CtlOpCall _subscriptionRemove(CtlCommandContext ctx) => _byId(ctx);

CtlOpCall _modelPull(CtlCommandContext ctx) =>
    CtlOpCall(args: <String, Object?>{'model': ctx.positional(0, 'model')});
CtlOpCall _settingsSet(CtlCommandContext ctx) => _jsonArgs(_body(ctx));
CtlOpCall _indexersSet(CtlCommandContext ctx) => _jsonArgs(_body(ctx));

CtlOpCall _wordAudioSet(CtlCommandContext ctx) => _jsonArgs(_body(ctx));

String _subtitleProvider(CtlCommandContext ctx) {
  final String provider = ctx.positional(0, 'provider');
  if (!_kCtlSubtitleKeyEnv.containsKey(provider)) {
    throw CtlUsageError(tr('未知字幕来源', 'Unknown subtitle source'));
  }
  return provider;
}

CtlOpCall _subtitleKey(CtlCommandContext ctx) {
  final String id = _subtitleProvider(ctx);
  if (ctx.positionalCount > 1) {
    if (ctx.positional(1, 'clear') != 'clear') {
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

CtlOpCall _subtitleSource(CtlCommandContext ctx) => _subtitleChange(
  _subtitleProvider(ctx),
  <String, Object?>{'enabled': _onOff(ctx, 1)},
);
CtlOpCall _subtitleChange(String id, Map<String, Object?> change) => CtlOpCall(
  args: <String, Object?>{
    'subtitleProviders': <String, Object?>{id: change},
  },
);

CtlOpCall _ankiLanding(CtlCommandContext ctx) =>
    CtlOpCall(args: <String, Object?>{'enabled': _onOff(ctx)});
CtlOpCall _ankiExternal(CtlCommandContext ctx) {
  final String? address = ctx.option('address');
  final String? key = ctx.flag('with-key')
      ? ctx.readSecret!('FUSHI_ANKI_CONNECT_KEY')
      : null;
  if (ctx.flag('with-key') && key == null) {
    throw CtlUsageError(
      tr(
        '没有读到密钥：经 stdin 传入，或设置 FUSHI_ANKI_CONNECT_KEY',
        'Could not read the key: pass it via stdin, or set FUSHI_ANKI_CONNECT_KEY',
      ),
    );
  }
  return CtlOpCall(
    args: <String, Object?>{
      'enabled': _onOff(ctx),
      'url': ?address,
      'apiKey': ?key,
    },
  );
}

CtlOpCall _ankiConfig(CtlCommandContext ctx) => _jsonArgs(_body(ctx));
CtlOpCall _ankiLogout(CtlCommandContext ctx) {
  final bool discard = ctx.flag('discard-unsynced');
  return CtlOpCall(
    op: discard ? AdminEndpoints.ankiLogoutDiscard : null,
    args: <String, Object?>{'discardUnsynced': discard},
  );
}

CtlOpCall _ankiLogin(CtlCommandContext ctx) {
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
  return CtlOpCall(
    args: <String, Object?>{
      'username': user,
      'password': password,
      'endpoint': ctx.args['endpoint'],
      if (ctx.flag('accept-ankiweb')) 'acceptAnkiWeb': true,
    },
  );
}

// 仅服务端持有多份复习库。内容操作由共享的 serverSrsDataCommands 提供。
CtlOpCall _srsAdd(CtlCommandContext ctx) => CtlOpCall(
  args: <String, Object?>{
    'addProfiles': <String>[ctx.positional(0, 'uid')],
  },
);
CtlOpCall _srsRemove(CtlCommandContext ctx) => CtlOpCall(
  args: <String, Object?>{
    'removeProfiles': <String>[ctx.positional(0, 'uid')],
  },
);
CtlOpCall _srsDefault(CtlCommandContext ctx) => CtlOpCall(
  args: <String, Object?>{'defaultProfile': ctx.positional(0, 'uid')},
);
CtlOpCall _srsOff(CtlCommandContext ctx) =>
    const CtlOpCall(args: <String, Object?>{'profiles': <String>[]});
CtlOpCall _srsSync(CtlCommandContext ctx) =>
    CtlOpCall(args: <String, Object?>{'profile': ctx.optionalPositional(0)});
CtlOpCall _srsAnki(CtlCommandContext ctx) => CtlOpCall(
  args: <String, Object?>{
    'ankiConnect': <String, Object?>{'enabled': _onOff(ctx)},
  },
);
CtlOpCall _srsConfig(CtlCommandContext ctx) => _jsonArgs(_body(ctx));
CtlOpCall _srsDevices(CtlCommandContext ctx) =>
    CtlOpCall(args: <String, Object?>{'profile': ctx.optionalPositional(0)});
CtlOpCall _srsTrust(CtlCommandContext ctx) => _srsDeviceTrust(ctx, true);
CtlOpCall _srsReject(CtlCommandContext ctx) => _srsDeviceTrust(ctx, false);
CtlOpCall _srsDeviceTrust(CtlCommandContext ctx, bool trust) => CtlOpCall(
  args: <String, Object?>{
    'device': ctx.positional(0, 'device'),
    'trust': trust,
    'profile': ctx.optionalPositional(1),
  },
);
CtlOpCall _srsMigration(CtlCommandContext ctx) {
  if ((ctx.optionalPositional(0) ?? 'status') != 'status') {
    throw CtlUsageError(
      tr('请指定 status、start 或 cancel', 'Expected status, start or cancel'),
    );
  }
  return const CtlOpCall();
}

CtlOpCall _profileShare(CtlCommandContext ctx) => _byId(ctx);
CtlOpCall _profileRemove(CtlCommandContext ctx) => _byId(ctx);
CtlOpCall _progressRemove(CtlCommandContext ctx) => CtlOpCall(
  pathArgs: <String, String>{
    'kind': ctx.positional(0, 'kind'),
    'key': ctx.positional(1, 'key'),
  },
);

CtlOpCall _backupCreate(CtlCommandContext ctx) =>
    CtlOpCall(args: <String, Object?>{'documents': ctx.flag('documents')});
CtlOpCall _backupRemove(CtlCommandContext ctx) =>
    CtlOpCall(pathArgs: <String, String>{'name': ctx.positional(0, 'name')});

/// 不带参数看计划与状态；带 JSON 改计划（改调 [AdminEndpoints.backupScheduleSet]，
/// 与 `backup schedule set` 同一条）。
CtlOpCall _backupSchedule(CtlCommandContext ctx) =>
    ctx.positionalCount == 0 ? const CtlOpCall() : _backupScheduleSet(ctx);
CtlOpCall _backupScheduleSet(CtlCommandContext ctx) =>
    CtlOpCall(op: AdminEndpoints.backupScheduleSet, args: _body(ctx));

/// `<设备键> <id>` 删一份；`<设备键> --all` 删整台设备复制来的全部。端点按
/// [CtlPathStyle.spanRaw] 收整段原文、逐段解码，所以这里逐段编码后用 `/` 拼起来。
CtlOpCall _deviceBackupRemove(CtlCommandContext ctx) {
  final String device = ctx.positional(0, ctx.text('设备键', 'device key'));
  final bool all = ctx.flag('all');
  final String? id = all ? null : ctx.positional(1, 'id');
  return CtlOpCall(
    pathArgs: <String, String>{
      'path': id == null
          ? adminPathSegment(device)
          : '${adminPathSegment(device)}/${adminPathSegment(id)}',
    },
  );
}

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

void _renderDeviceBackupDeleted(Object? response, StringSink out) =>
    out.writeln(tr('已删除', 'Deleted'));

String _deviceBackupBytes(Object? n) {
  double v = n is num ? n.toDouble() : 0;
  const List<String> units = <String>['B', 'KB', 'MB', 'GB', 'TB'];
  int i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return '${v.toStringAsFixed(i == 0 ? 0 : 1)} ${units[i]}';
}

String _deviceBackupTime(Object? ms) => ms is int
    ? DateTime.fromMillisecondsSinceEpoch(
        ms,
      ).toLocal().toIso8601String().substring(0, 19).replaceFirst('T', ' ')
    : '—';

void _renderDeviceBackups(Object? response, StringSink out) {
  final Object? devices = response is Map ? response['devices'] : null;
  if (devices is! List || devices.isEmpty) {
    out.writeln(tr('（还没有设备复制过备份）', '(no device has copied a backup here yet)'));
    return;
  }
  for (final Object? d in devices) {
    if (d is! Map) continue;
    final Object? name = d['name'];
    final int incomplete = d['incomplete'] is int ? d['incomplete'] as int : 0;
    out.writeln(
      '${terminalCell(name ?? d['device'])}  [${terminalCell(d['device'])}]  '
      '${tr('${d['count']} 份', d['count'] == 1 ? '1 copy' : '${d['count']} copies')}  ${_deviceBackupBytes(d['bytes'])}'
      '${incomplete > 0 ? tr('  另有 $incomplete 份没传完或已损坏', '  $incomplete more unfinished or damaged') : ''}',
    );
    final Object? copies = d['copies'];
    if (copies is! List) continue;
    for (final Object? c in copies) {
      if (c is! Map) continue;
      final Object? version = c['appVersion'];
      out.writeln(
        '  ${terminalCell(c['id'])}  ${_deviceBackupTime(c['createdAtMs'])}  ${_deviceBackupBytes(c['bytes'])}'
        '${version == null ? '' : '  Fushi ${terminalCell(version)}'}',
      );
    }
  }
}
