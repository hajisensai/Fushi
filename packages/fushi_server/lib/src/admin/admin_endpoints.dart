/// `/api/admin/*` 的端点声明（架构重构 C2）：每条端点只在这里写一次——方法、路径
/// 模式、给模型看的说明与参数表。admin API 的路由表（admin_api.dart 及各域的
/// admin_*.dart）与服务端操作目录（admin_ops.dart 的 `server.*`）都按对象引用它，不再
/// 各写一遍路径、靠 `METHOD pattern` 字符串配对，也没有「把调用序列化成假请求转回
/// 大 switch」的转发层。
///
/// - [ServerOps]：进操作目录的声明（远端 AI 助手的工具集）。绝大多数同时就是那条
///   HTTP 端点；少数是同一条端点的**收窄视图**（只许改几个设置键、磁力链接带地址要
///   先确认……），它们的路径取自对应端点的常量，HTTP 路由表里没有它们自己的路由。
/// - [AdminEndpoints]：不进操作目录的端点（`exposeToAgent: false`：配对、凭据与要
///   重启的设置、日志、备份、词典管理……远端 AI 不该碰的）与原始端点（[OpSpec.raw]：
///   上传、互联代调、备份下载、词典导入）。
///
/// HTTP 面的参数校验是各端点处理器自己的线上契约（先于声明存在：多余的键忽略、400
/// 文案各自定）；[AdminEndpoints] 的参数表只列路径段。进程内调用（模型）走
/// [ServerOps] 的参数表，由 [OpArgs.parse] 全部校验。
library;

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_server/src/config/server_config.dart'
    show kServerLibraryRootKinds;

const String kAdminSrsPath = '/api/admin/srs';
const String kAdminBackupsPath = '/api/admin/backups';
const String kAdminDictionariesPath = '/api/admin/dictionaries';
const String _settingsPath = '/api/admin/settings';
const String _downloadsPath = '/api/admin/downloads';

/// 不可逆操作的表态参数名。
const String kServerOpConfirmGate = 'confirm';

/// 不可逆操作的表态参数：AI 运行时只在用户点了确认卡片后注入。
const OpParam serverOpConfirmParam = OpParam.userGate(
  kServerOpConfirmGate,
  description: 'The user confirmed this irreversible operation in the app.',
);

/// `server.download.add-with-trackers` 的表态参数：用户在确认卡片上看过完整的磁力链接。
const String kServerOpTrustMagnetAddressesGate = 'trustMagnetAddresses';

const OpParam serverOpTrustMagnetAddressesParam = OpParam.userGate(
  kServerOpTrustMagnetAddressesGate,
  description: 'The user confirmed the magnet link with its addresses.',
);

/// 路径里的 id（各类列表操作回的 id）。
const OpParam serverOpIdParam = OpParam.string(
  'id',
  description: 'Id from the matching list operation.',
  required: true,
  inPath: true,
);

/// 磁力链接里让 BT 客户端去请求的地址参数（BEP 9 / 19：tracker、web seed、exact /
/// acceptable source、peer 地址；`tr.1` 这类编号写法同样算）。
const List<String> kMagnetAddressParams = <String>[
  'tr',
  'ws',
  'xs',
  'as',
  'x.pe',
];

/// [magnet] 带不带地址参数（见 [kMagnetAddressParams]）。解析不了的一律按带了算。
bool magnetHasAddressParams(String magnet) {
  final int q = magnet.indexOf('?');
  if (q < 0) return false;
  for (final String pair in magnet.substring(q + 1).split('&')) {
    final int eq = pair.indexOf('=');
    final String rawKey = eq < 0 ? pair : pair.substring(0, eq);
    final String key;
    try {
      key = Uri.decodeQueryComponent(rawKey).toLowerCase();
    } on FormatException {
      return true;
    }
    for (final String p in kMagnetAddressParams) {
      if (key == p || key.startsWith('$p.')) return true;
    }
  }
  return false;
}

/// `server.download.add` 的磁力参数对**模型**发起的调用的取值门（[OpParam.modelGuard]）：
/// 磁力链接里的 tr= / ws= / xs= / as= / x.pe= 是 BT 客户端随后会去请求的地址，模型
/// 自己拼的 tracker URL 能把它看到的任何数据带出去，这一下出站撤销不了（spec §5.2）。
/// 不带这些参数的磁力（纯 DHT）直接执行、可撤销；带了的必须走先确认的那条
/// （`server.download.add-with-trackers`，确认卡片上能看到完整链接）。判据是「有没有
/// 地址参数」而不是「是不是已知 tracker」：服务端这层没有可信的 tracker 白名单，按
/// 主机名放行也挡不住 `udp://known:1337/announce?<数据>`。
///
/// 只约束模型：用户自己调用（`op call`、终端 flag、WebUI / `fushi_server ctl` 直接
/// POST /api/admin/downloads）给的磁力就是用户的意图，照常投递。
CtlFailure? magnetWithoutAddressesForModel(String magnet) =>
    magnetHasAddressParams(magnet)
    ? const CtlFailure.rejected(
        'magnet_has_addresses: the magnet carries tracker / web seed '
        'addresses; use server.download.add-with-trackers (the user '
        'confirms the link)',
      )
    : null;

/// 磁力链接参数的两种语义（构造期校验要求地址类参数显式选角色）：
/// - `server.download.add-with-trackers`：链接带 tracker / web seed 地址，BT 客户端会去
///   请求它们——会被请求的外部地址，声明即要求先确认；
/// - `server.download.add`：值只是内容哈希引用，调用方选不了目的主机——模型发起的
///   调用只收不带地址参数的磁力，这条约束就写在参数上（[magnetWithoutAddressesForModel]）。
const OpParam serverOpMagnetWithAddressesParam = OpParam.remoteUrl(
  'magnet',
  description: 'Magnet URI.',
  required: true,
);
const OpParam serverOpMagnetHashOnlyParam = OpParam(
  'magnet',
  OpParamType.string,
  description: 'Magnet URI.',
  required: true,
  role: OpParamRole.entityRef,
  modelGuard: magnetWithoutAddressesForModel,
);

const List<OpParam> _downloadAddParams = <OpParam>[
  OpParam.string(
    'title',
    description: 'Work title (used for organizing and scraping).',
    required: true,
  ),
  OpParam.string(
    'mediaKind',
    description: 'movie or tv.',
    enumValues: <String>['movie', 'tv'],
  ),
  OpParam.integer('year', description: 'Release year, when known.'),
  OpParam.string(
    'metadataProvider',
    description: 'Identity provider, given together with externalId.',
    enumValues: <String>['anidb', 'mal', 'tmdb'],
  ),
  OpParam.string(
    'externalId',
    description: 'Positive integer id at metadataProvider.',
  ),
  OpParam.string(
    'subtitlePolicy',
    description: 'Subtitle fetching policy.',
    enumValues: <String>['none', 'bestEffort', 'required'],
  ),
];

/// 设置里 AI 可以改的项（都能写回旧值；凭据 / 要重启的项不在其中）。
/// `server.settings.set` 的参数表与它逐项一致（守卫测试卡住）。
const List<String> kServerAgentSettingKeys = <String>[
  'subtitleLanguage',
  'metadataLocale',
  'scanPrune',
  'scanScrape',
  'lookupChineseScriptVariants',
];

/// 进操作目录的声明（`server.*`），见库文档。
abstract final class ServerOps {
  /// 读一个后台动作任务的状态（声明在 fushi_cli：app 的 CLI 也引用它）。
  static const OpSpec taskGet = ServerTaskOps.get;

  /// 服务端数据目录按存储类目的占用（声明在 fushi_cli：与 app 的 `storage.usage` 同路径、
  /// 同回包形状）。
  static const OpSpec storageUsage = ServerStorageOps.usage;

  static const OpSpec status = OpSpec(
    id: 'server.status',
    method: 'GET',
    pattern: '/api/admin/status',
    paths: CtlPathStyle.span,
    summary:
        'Server overview: device name, uptime, library / video / book counts, scan state, download and subscription capability, OCR model status.',
  );

  static const OpSpec libraryList = OpSpec(
    id: 'server.library.list',
    method: 'GET',
    pattern: '/api/admin/libraries',
    paths: CtlPathStyle.span,
    summary:
        'List the library roots the server scans (id, path, kind, whether the folder exists).',
  );

  static const OpSpec jobList = OpSpec(
    id: 'server.job.list',
    method: 'GET',
    pattern: '/api/admin/jobs',
    paths: CtlPathStyle.span,
    summary: 'List background jobs (ASR / OCR / subtitle) on the server.',
  );

  static const OpSpec downloadList = OpSpec(
    id: 'server.download.list',
    method: 'GET',
    pattern: _downloadsPath,
    paths: CtlPathStyle.span,
    summary:
        'List download jobs on the server with lifecycle, stage and progress.',
  );

  static const OpSpec downloadSubtitles = OpSpec(
    id: 'server.download.subtitles',
    method: 'GET',
    pattern: '/api/admin/downloads/:id/subtitles',
    paths: CtlPathStyle.span,
    summary: 'List the subtitle files fetched for one download job.',
    params: <OpParam>[serverOpIdParam],
  );

  static const OpSpec subscriptionList = OpSpec(
    id: 'server.subscription.list',
    method: 'GET',
    pattern: '/api/admin/subscriptions',
    paths: CtlPathStyle.span,
    summary:
        'List content subscriptions (auto-download of new episodes) with item counts.',
  );

  static const OpSpec scrapePending = OpSpec(
    id: 'server.scrape.pending',
    method: 'GET',
    pattern: '/api/admin/scrape/pending',
    paths: CtlPathStyle.span,
    summary:
        'List video works whose metadata scrape is still pending (not identified).',
  );

  static const OpSpec settingsGet = OpSpec(
    id: 'server.settings.get',
    method: 'GET',
    pattern: _settingsPath,
    paths: CtlPathStyle.span,
    summary:
        'Read server settings. Secrets are reported only as "set or not". Only subtitleLanguage, metadataLocale, scanPrune, scanScrape and lookupChineseScriptVariants can be changed via server.settings.set.',
  );

  static const OpSpec modelList = OpSpec(
    id: 'server.model.list',
    method: 'GET',
    pattern: '/api/admin/models',
    paths: CtlPathStyle.span,
    summary:
        'List ASR / OCR models on the server and whether each is downloaded.',
  );

  static const OpSpec ankiStatus = OpSpec(
    id: 'server.anki.status',
    method: 'GET',
    pattern: '/api/admin/anki',
    paths: CtlPathStyle.span,
    summary:
        'Anki landing status: account, sync state, pending / failed mined cards, deck and note type settings.',
  );

  static const OpSpec srsStatus = OpSpec(
    id: 'server.srs.status',
    method: 'GET',
    pattern: kAdminSrsPath,
    paths: CtlPathStyle.span,
    summary:
        'Fushi review (SRS) on the server: served profiles (name, note count, state, last sync, last error, which is the default), whether the scheduler runs, the review config (served profile uids, default profile, rollover hour, mining target, mining deck per profile) and whether the AnkiConnect listener is on and listening.',
  );

  static const OpSpec srsProfiles = OpSpec(
    id: 'server.srs.profiles',
    method: 'GET',
    pattern: '$kAdminSrsPath/profiles',
    paths: CtlPathStyle.span,
    summary:
        'List the Fushi review (SRS) profiles found in the sync folder (uid, name, devices, note count, last update) and whether the server serves each one. Served profiles that vanished from the sync folder are listed with missing: true.',
  );

  static const OpSpec srsMigration = OpSpec(
    id: 'server.srs.migration',
    method: 'GET',
    pattern: '$kAdminSrsPath/migration',
    paths: CtlPathStyle.span,
    summary:
        'Upgrade state of the server review (SRS) library from the protocol 3 srs.db to the current generation: state (ready / migrating / migrating_elsewhere / needs_migration / migration_failed / sealed_old_only / legacy_beside_new / blocked / no_space / error), current step and progress, last verdict, kernel block code and reason, report path, and advice for the owner. While it is not ready, review requests answer 503 srs_upgrading or srs_upgrade_blocked.',
  );

  static const OpSpec srsDevices = OpSpec(
    id: 'server.srs.devices',
    method: 'GET',
    pattern: '$kAdminSrsPath/devices',
    paths: CtlPathStyle.span,
    summary:
        'List the review (SRS) sync devices the server has not trusted yet, per served profile: device id, name, when it first appeared, whether it is pending or rejected, and how many of its deletes / purges are held on the server until the owner trusts it in the server admin page.',
  );

  /// 不是 `const`：`kind` 的可选值取自种类登记（[kServerLibraryRootKinds]），运行期派生。
  static final OpSpec libraryAdd = OpSpec(
    id: 'server.library.add',
    method: 'POST',
    pattern: '/api/admin/libraries',
    paths: CtlPathStyle.span,
    summary:
        'Add a library root folder on the server (created if missing). Undo removes it again (the folder and its files stay).',
    risk: OpRisk.write,
    params: <OpParam>[
      const OpParam.string(
        'path',
        description: 'Absolute folder path on the server.',
        required: true,
      ),
      OpParam.string(
        'kind',
        description: 'What the folder holds.',
        enumValues: kServerLibraryRootKinds,
      ),
      const OpParam.string(
        'id',
        description: 'Optional stable id; generated when omitted.',
      ),
    ],
  );

  static const OpSpec libraryRemove = OpSpec(
    id: 'server.library.remove',
    method: 'DELETE',
    pattern: '/api/admin/libraries/:id',
    paths: CtlPathStyle.span,
    summary:
        'Stop scanning a library root (config only; no files are deleted, indexed items stay). Undo adds it back.',
    risk: OpRisk.write,
    params: <OpParam>[serverOpIdParam],
  );

  static const OpSpec downloadCancel = OpSpec(
    id: 'server.download.cancel',
    method: 'POST',
    pattern: '/api/admin/downloads/:id/cancel',
    paths: CtlPathStyle.span,
    summary:
        'Cancel a running download job (downloaded data is kept). Undo retries it.',
    risk: OpRisk.write,
    params: <OpParam>[serverOpIdParam],
  );

  static const OpSpec downloadRetry = OpSpec(
    id: 'server.download.retry',
    method: 'POST',
    pattern: '/api/admin/downloads/:id/retry',
    paths: CtlPathStyle.span,
    summary: 'Retry a failed or stuck download job. Undo cancels it again.',
    risk: OpRisk.write,
    params: <OpParam>[serverOpIdParam],
  );

  static const OpSpec subscriptionCreate = OpSpec(
    id: 'server.subscription.create',
    method: 'POST',
    pattern: '/api/admin/subscriptions',
    paths: CtlPathStyle.span,
    summary:
        'Create a content subscription that auto-downloads matching releases on the server. Undo deletes it.',
    risk: OpRisk.write,
    params: <OpParam>[
      OpParam.string('title', description: 'Work title.', required: true),
      OpParam.string(
        'searchQuery',
        description: 'Query sent to the resource provider.',
        required: true,
      ),
      OpParam.string(
        'mediaKind',
        description: 'movie or tv.',
        required: true,
        enumValues: <String>['movie', 'tv'],
      ),
      OpParam.string(
        'resourceProvider',
        description:
            'Resource provider id (see server.status subscriptions capability).',
        required: true,
      ),
      OpParam.string(
        'mode',
        description: 'oneShot or ongoing.',
        enumValues: <String>['oneShot', 'ongoing'],
      ),
      OpParam.string(
        'metadataProvider',
        description: 'Identity provider, given together with externalId.',
        enumValues: <String>['anidb', 'mal', 'tmdb'],
      ),
      OpParam.string('externalId', description: 'Id at metadataProvider.'),
      OpParam.integer('year', description: 'Release year.'),
      OpParam.integer('season', description: 'Season number.'),
      OpParam.integer(
        'startAfterEpisode',
        description: 'Only fetch episodes after this one.',
      ),
      OpParam.string(
        'subtitlePolicy',
        description: 'Subtitle policy.',
        enumValues: <String>['none', 'bestEffort', 'required'],
      ),
    ],
  );

  static const OpSpec subscriptionEnable = OpSpec(
    id: 'server.subscription.enable',
    method: 'POST',
    pattern: '/api/admin/subscriptions/:id/enable',
    paths: CtlPathStyle.span,
    summary:
        'Enable or pause a subscription. Undo restores the previous state.',
    risk: OpRisk.write,
    params: <OpParam>[
      serverOpIdParam,
      OpParam.boolean(
        'enabled',
        description: 'true = enabled, false = paused.',
        required: true,
      ),
    ],
  );

  static const OpSpec settingsSet = OpSpec(
    id: 'server.settings.set',
    method: 'PUT',
    pattern: _settingsPath,
    paths: CtlPathStyle.span,
    summary:
        'Change server settings: subtitleLanguage, metadataLocale (restart required), scanPrune, scanScrape, lookupChineseScriptVariants. Undo writes the old values back.',
    risk: OpRisk.write,
    params: <OpParam>[
      OpParam(
        'subtitleLanguage',
        OpParamType.string,
        description:
            'Preferred subtitle language code, e.g. ja, en, zh-Hant. Empty string = auto (follow the language of each video).',
        blankIsValue: true,
      ),
      OpParam.string(
        'metadataLocale',
        description:
            'Metadata language tag, e.g. ja-JP, zh-CN (takes effect after restart).',
      ),
      OpParam.boolean(
        'scanPrune',
        description:
            'Remove index entries whose files disappeared during scans.',
      ),
      OpParam.boolean(
        'scanScrape',
        description: 'Scrape metadata for new works after each scan.',
      ),
      OpParam.boolean(
        'lookupChineseScriptVariants',
        description:
            'Look up Simplified and Traditional Chinese forms of a term against each other. Applies only to clients that do not send their own setting (browser extension, older apps).',
      ),
    ],
  );

  static const OpSpec ankiLanding = OpSpec(
    id: 'server.anki.landing',
    method: 'POST',
    pattern: '/api/admin/anki/landing',
    paths: CtlPathStyle.span,
    summary:
        'Turn automatic landing of cards mined by paired devices into the server Anki collection on or off. Undo restores the previous state.',
    risk: OpRisk.write,
    params: <OpParam>[
      OpParam.boolean(
        'enabled',
        description: 'true = land mined cards automatically.',
        required: true,
      ),
    ],
  );

  static const OpSpec srsMiningTargetSet = OpSpec(
    id: 'server.srs.mining-target.set',
    method: 'PUT',
    pattern: kAdminSrsPath,
    paths: CtlPathStyle.span,
    summary:
        'Choose where cards mined on paired devices land on the server: auto (Fushi review when profiles are served and Anki landing is off, otherwise Anki), review (the Fushi review collection) or anki (the server Anki collection). Undo restores the previous choice.',
    risk: OpRisk.write,
    params: <OpParam>[
      OpParam.string(
        'miningTarget',
        description: 'auto, review or anki.',
        required: true,
        enumValues: <String>['auto', 'review', 'anki'],
      ),
    ],
  );

  static const OpSpec srsMiningDeckSet = OpSpec(
    id: 'server.srs.mining-deck.set',
    method: 'PUT',
    pattern: kAdminSrsPath,
    paths: CtlPathStyle.span,
    summary:
        "Set the deck that cards mined into one served Fushi review profile go to (other profiles' decks are kept). An empty deck name means the built-in default deck. Undo restores the previous deck.",
    risk: OpRisk.write,
    params: <OpParam>[
      OpParam.string(
        'profile',
        description: 'Uid of a served profile (from server.srs.status).',
        required: true,
      ),
      OpParam(
        'deck',
        OpParamType.string,
        description:
            'Full deck name; empty string = the built-in default deck.',
        required: true,
        blankIsValue: true,
      ),
    ],
  );

  static const OpSpec srsRolloverHourSet = OpSpec(
    id: 'server.srs.rollover-hour.set',
    method: 'PUT',
    pattern: kAdminSrsPath,
    paths: CtlPathStyle.span,
    summary:
        'Set the fallback hour (0-23) at which the Fushi review day rolls over on the server, used only for profiles whose own review settings carry no rollover hour. Undo restores the previous hour.',
    risk: OpRisk.write,
    params: <OpParam>[
      OpParam.integer(
        'rolloverHour',
        description: 'Hour of day, 0-23.',
        required: true,
      ),
    ],
  );

  static const OpSpec srsRwkvModelSet = OpSpec(
    id: 'server.srs.rwkv-model.set',
    method: 'PUT',
    pattern: kAdminSrsPath,
    paths: CtlPathStyle.span,
    summary:
        'Choose the RWKV scheduling model size for this whole device: small (default, best accuracy) or tiny (about 30% less memory per card, slightly less accurate). Takes effect at once: the new weights download if needed and RWKV decks wait until the model has caught up. Undo restores the previous size.',
    risk: OpRisk.write,
    params: <OpParam>[
      OpParam.string(
        'rwkvModel',
        description: 'small or tiny.',
        required: true,
        enumValues: <String>['small', 'tiny'],
      ),
    ],
  );

  static const OpSpec scan = OpSpec(
    id: 'server.scan',
    method: 'POST',
    pattern: '/api/admin/scan',
    paths: CtlPathStyle.span,
    summary:
        'Scan all library roots now. With pruning (the configured default) index entries whose files are gone are deleted.',
    risk: OpRisk.irreversible,
    longRunning: true,
    params: <OpParam>[
      OpParam.boolean(
        'prune',
        description: 'Override the configured prune behaviour for this scan.',
      ),
      serverOpConfirmParam,
    ],
  );

  static const OpSpec scrapeSweep = OpSpec(
    id: 'server.scrape.sweep',
    method: 'POST',
    pattern: '/api/admin/scrape/sweep',
    paths: CtlPathStyle.span,
    summary:
        'Scrape metadata for all pending video works now (writes identified metadata into the index).',
    risk: OpRisk.irreversible,
    longRunning: true,
    params: <OpParam>[serverOpConfirmParam],
  );

  static const OpSpec scrapeAiIdentify = OpSpec(
    id: 'server.scrape.ai-identify',
    method: 'POST',
    pattern: '/api/admin/scrape/ai-identify',
    paths: CtlPathStyle.span,
    summary:
        "Identify one pending video work with the server's AI provider and write the result into the index.",
    risk: OpRisk.irreversible,
    longRunning: true,
    params: <OpParam>[
      OpParam.string(
        'id',
        description: 'Pending work id from server.scrape.pending.',
        required: true,
      ),
      serverOpConfirmParam,
    ],
  );

  static const OpSpec subscriptionCheck = OpSpec(
    id: 'server.subscription.check',
    method: 'POST',
    pattern: '/api/admin/subscriptions/check',
    paths: CtlPathStyle.span,
    summary:
        'Check all subscriptions for new releases now; matches are queued as downloads.',
    risk: OpRisk.irreversible,
    params: <OpParam>[serverOpConfirmParam],
  );

  static const OpSpec subscriptionCheckOne = OpSpec(
    id: 'server.subscription.check-one',
    method: 'POST',
    pattern: '/api/admin/subscriptions/:id/check',
    paths: CtlPathStyle.span,
    summary:
        'Check one subscription for new releases now; matches are queued as downloads.',
    risk: OpRisk.irreversible,
    params: <OpParam>[serverOpIdParam, serverOpConfirmParam],
  );

  static const OpSpec subscriptionDelete = OpSpec(
    id: 'server.subscription.delete',
    method: 'DELETE',
    pattern: '/api/admin/subscriptions/:id',
    paths: CtlPathStyle.span,
    summary: 'Delete a subscription and its matched-item history.',
    risk: OpRisk.irreversible,
    params: <OpParam>[serverOpIdParam, serverOpConfirmParam],
  );

  static const OpSpec downloadDelete = OpSpec(
    id: 'server.download.delete',
    method: 'DELETE',
    pattern: '/api/admin/downloads/:id',
    paths: CtlPathStyle.spanRaw,
    summary:
        'Delete a download job; the server also deletes its downloaded data.',
    risk: OpRisk.irreversible,
    params: <OpParam>[serverOpIdParam, serverOpConfirmParam],
  );

  static const OpSpec jobDelete = OpSpec(
    id: 'server.job.delete',
    method: 'DELETE',
    pattern: '/api/admin/jobs/:id',
    paths: CtlPathStyle.spanRaw,
    summary: 'Delete a background job record and its output.',
    risk: OpRisk.irreversible,
    params: <OpParam>[serverOpIdParam, serverOpConfirmParam],
  );

  static const OpSpec ankiSync = OpSpec(
    id: 'server.anki.sync',
    method: 'POST',
    pattern: '/api/admin/anki/sync',
    paths: CtlPathStyle.span,
    summary: 'Sync the server Anki collection with AnkiWeb now.',
    risk: OpRisk.irreversible,
    params: <OpParam>[serverOpConfirmParam],
  );

  static const OpSpec srsSync = OpSpec(
    id: 'server.srs.sync',
    method: 'POST',
    pattern: '$kAdminSrsPath/sync',
    paths: CtlPathStyle.span,
    summary:
        'Sync the Fushi review (SRS) profiles the server serves with the sync folder now (merges review history both ways). Returns the review status afterwards.',
    risk: OpRisk.irreversible,
    params: <OpParam>[
      OpParam.string(
        'profile',
        description:
            'Uid of one served profile (from server.srs.status) to sync only that one; omit to sync all.',
      ),
      serverOpConfirmParam,
    ],
  );

  static const OpSpec srsMigrationStart = OpSpec(
    id: 'server.srs.migration.start',
    method: 'POST',
    pattern: '$kAdminSrsPath/migration/start',
    paths: CtlPathStyle.span,
    summary:
        'Start (or run again after a failure / cancel) the upgrade of the server review library to the current generation. Runs in the background; returns the upgrade state at once (poll server.srs.migration). The old srs.db is kept (sealed), nothing is deleted; review is unavailable until it finishes.',
    risk: OpRisk.irreversible,
    params: <OpParam>[serverOpConfirmParam],
  );

  static const OpSpec srsMigrationCancel = OpSpec(
    id: 'server.srs.migration.cancel',
    method: 'POST',
    pattern: '$kAdminSrsPath/migration/cancel',
    paths: CtlPathStyle.span,
    summary:
        'Stop the running review library upgrade before its commit step (the data directory goes back to how it was). Refused once the commit step has started. A request that races the commit step is ignored and the upgrade commits, so the final verdict in server.srs.migration (cancelled / committed) is what counts.',
    risk: OpRisk.irreversible,
    params: <OpParam>[serverOpConfirmParam],
  );

  static const OpSpec modelPull = OpSpec(
    id: 'server.model.pull',
    method: 'POST',
    pattern: '/api/admin/models/pull',
    paths: CtlPathStyle.span,
    summary: 'Download an ASR or OCR model onto the server (large download).',
    risk: OpRisk.irreversible,
    longRunning: true,
    params: <OpParam>[
      OpParam.string(
        'model',
        description:
            'ASR language tag (optionally "@mixedAudio"), "ocr", or "ocr:<key>" from server.model.list.',
        required: true,
      ),
      serverOpConfirmParam,
    ],
  );

  // 回包里的 jobId 就是任务 id；AI 运行时按它轮询到下载结束再报告、续一轮。
  static const OpSpec downloadAdd = OpSpec(
    id: 'server.download.add',
    method: 'POST',
    pattern: _downloadsPath,
    paths: CtlPathStyle.span,
    summary:
        'Queue a torrent download (magnet link) on the server into its '
        'managed library. Magnets with tracker / web seed addresses '
        '(tr=, ws=…) are refused here: use '
        'server.download.add-with-trackers. Undo cancels the job unless '
        'it already finished.',
    risk: OpRisk.write,
    longRunning: true,
    params: <OpParam>[serverOpMagnetHashOnlyParam, ..._downloadAddParams],
  );

  /// [downloadAdd] 的收窄视图：同一条端点，磁力带地址，先确认。
  static const OpSpec downloadAddWithTrackers = OpSpec(
    id: 'server.download.add-with-trackers',
    method: 'POST',
    pattern: _downloadsPath,
    paths: CtlPathStyle.span,
    summary:
        'Queue a torrent download whose magnet link carries tracker / web '
        'seed addresses (tr=, ws=, xs=, as=, x.pe=). The client contacts '
        'those addresses, so the user confirms the full link first. Undo '
        'cancels the job unless it already finished.',
    risk: OpRisk.write,
    confirm: true,
    longRunning: true,
    params: <OpParam>[
      serverOpMagnetWithAddressesParam,
      ..._downloadAddParams,
      serverOpTrustMagnetAddressesParam,
    ],
  );
}

/// 不进操作目录的端点与原始端点，见库文档。
abstract final class AdminEndpoints {
  static const OpParam _id = OpParam.string(
    'id',
    description: 'Id (path segment).',
    required: true,
    inPath: true,
  );
  static const OpParam _name = OpParam.string(
    'name',
    description: 'Name (path segment).',
    required: true,
    inPath: true,
  );

  // ── 日志 / AI 会话 / 任务 / p2p ──
  static const OpSpec logs = OpSpec(
    id: 'server.admin.logs',
    method: 'GET',
    pattern: '/api/admin/logs',
    paths: CtlPathStyle.span,
    summary: 'Recent server log lines (may contain paths and token fragments).',
    exposeToAgent: false,
  );
  static const OpSpec aiSessions = OpSpec(
    id: 'server.admin.ai-session.list',
    method: 'GET',
    pattern: '/api/admin/ai/sessions',
    paths: CtlPathStyle.span,
    summary: 'List AI assistant sessions paired devices ran on the server.',
    exposeToAgent: false,
  );
  static const OpSpec aiSession = OpSpec(
    id: 'server.admin.ai-session.get',
    method: 'GET',
    pattern: '/api/admin/ai/sessions/:id',
    paths: CtlPathStyle.span,
    summary: 'Entries of one AI assistant session.',
    params: <OpParam>[_id],
    exposeToAgent: false,
  );
  static const OpSpec taskList = OpSpec(
    id: 'server.admin.task.list',
    method: 'GET',
    pattern: '/api/admin/tasks',
    paths: CtlPathStyle.span,
    summary: 'List server background tasks.',
    exposeToAgent: false,
  );
  static const OpSpec p2p = OpSpec(
    id: 'server.admin.p2p',
    method: 'GET',
    pattern: '/api/admin/p2p',
    paths: CtlPathStyle.span,
    summary: 'P2P (remote reach) status.',
    exposeToAgent: false,
  );

  // ── 路径框「浏览…」（WebUI 的目录选择器，只列名字）──
  static const OpSpec fsBrowse = OpSpec(
    id: 'server.admin.fs.browse',
    method: 'GET',
    pattern: '/api/admin/fs/browse',
    paths: CtlPathStyle.span,
    summary:
        'Directory picker for WebUI path fields (names only). Query: path, files=1.',
    exposeToAgent: false,
  );

  // ── 配对（安全边界：peer 不该经 AI 拿到管理员能力）──
  static const OpSpec pairing = OpSpec(
    id: 'server.admin.pairing.status',
    method: 'GET',
    pattern: '/api/admin/pairing',
    paths: CtlPathStyle.span,
    summary: 'Pairing state: pending PINs, lockouts, paired peers.',
    exposeToAgent: false,
  );
  static const OpSpec pairingUnlock = OpSpec(
    id: 'server.admin.pairing.unlock',
    method: 'POST',
    pattern: '/api/admin/pairing/unlock',
    paths: CtlPathStyle.span,
    summary: 'Lift the pairing pause caused by too many wrong PINs.',
    exposeToAgent: false,
  );
  static const OpSpec pairingLink = OpSpec(
    id: 'server.admin.pairing.link',
    method: 'POST',
    pattern: '/api/admin/pairing/link',
    paths: CtlPathStyle.span,
    summary: 'Issue a one-time pairing link.',
    exposeToAgent: false,
  );
  static const OpSpec pairingPeerOwner = OpSpec(
    id: 'server.admin.pairing.peer.owner',
    method: 'PUT',
    pattern: '/api/admin/pairing/peers/:id/owner',
    paths: CtlPathStyle.span,
    summary: 'Mark a paired peer as an owner device or not.',
    params: <OpParam>[_id],
    exposeToAgent: false,
  );
  static const OpSpec pairingPeerRevoke = OpSpec(
    id: 'server.admin.pairing.peer.revoke',
    method: 'DELETE',
    pattern: '/api/admin/pairing/peers/:id',
    paths: CtlPathStyle.span,
    summary: 'Revoke a paired peer.',
    params: <OpParam>[_id],
    exposeToAgent: false,
  );

  // ── 资源索引器（带凭据的设置）──
  static const String _indexers = '/api/admin/resource-indexers';
  static const OpSpec resourceIndexers = OpSpec(
    id: 'server.admin.resource-indexers.get',
    method: 'GET',
    pattern: _indexers,
    paths: CtlPathStyle.span,
    summary: 'Resource indexer settings (user BT sites and Torznab).',
    exposeToAgent: false,
  );
  static const OpSpec resourceIndexersPut = OpSpec(
    id: 'server.admin.resource-indexers.set',
    method: 'PUT',
    pattern: _indexers,
    paths: CtlPathStyle.span,
    summary: 'Replace the Torznab indexer settings.',
    exposeToAgent: false,
  );
  static const OpSpec btSiteAdd = OpSpec(
    id: 'server.admin.bt-site.add',
    method: 'POST',
    pattern: '$_indexers/bt-sites',
    paths: CtlPathStyle.span,
    summary: 'Probe and add a user BT site.',
    exposeToAgent: false,
  );
  static const OpSpec btSiteReprobe = OpSpec(
    id: 'server.admin.bt-site.reprobe',
    method: 'POST',
    pattern: '$_indexers/bt-sites/:id/reprobe',
    paths: CtlPathStyle.span,
    summary: 'Probe a user BT site again.',
    params: <OpParam>[_id],
    exposeToAgent: false,
  );
  static const OpSpec btSiteUpdate = OpSpec(
    id: 'server.admin.bt-site.set',
    method: 'PUT',
    pattern: '$_indexers/bt-sites/:id',
    paths: CtlPathStyle.span,
    summary: 'Edit a user BT site.',
    params: <OpParam>[_id],
    exposeToAgent: false,
  );
  static const OpSpec btSiteRemove = OpSpec(
    id: 'server.admin.bt-site.remove',
    method: 'DELETE',
    pattern: '$_indexers/bt-sites/:id',
    paths: CtlPathStyle.span,
    summary: 'Remove a user BT site.',
    params: <OpParam>[_id],
    exposeToAgent: false,
  );

  // ── 设置（整份：含凭据与要重启的项；AI 只经 ServerOps.settingsSet 改几项）──
  static const OpSpec settingsPut = OpSpec(
    id: 'server.admin.settings.set',
    method: 'PUT',
    pattern: _settingsPath,
    paths: CtlPathStyle.span,
    summary:
        'Change server settings, including credentials and listen settings.',
    // 给助手的收窄视图（[ServerOps.settingsSet]）能传的键必须在这里声明过（组目录时
    // 核对）；凭据与监听地址那些键只有 WebUI / CLI 传，不进这张表。
    params: <OpParam>[
      OpParam(
        'subtitleLanguage',
        OpParamType.string,
        description: 'Preferred subtitle language code; empty = auto.',
        blankIsValue: true,
      ),
      OpParam.string('metadataLocale', description: 'Metadata language tag.'),
      OpParam.boolean('scanPrune', description: 'Prune missing files on scan.'),
      OpParam.boolean('scanScrape', description: 'Scrape after each scan.'),
      OpParam.boolean(
        'lookupChineseScriptVariants',
        description: 'Cross-look-up Simplified / Traditional forms.',
      ),
    ],
    exposeToAgent: false,
  );

  // ── Anki 落地（账号与设置）──
  static const OpSpec ankiLogin = OpSpec(
    id: 'server.admin.anki.login',
    method: 'POST',
    pattern: '/api/admin/anki/login',
    paths: CtlPathStyle.span,
    summary: 'Sign the server Anki collection in to AnkiWeb.',
    exposeToAgent: false,
  );
  static const OpSpec ankiLogout = OpSpec(
    id: 'server.admin.anki.logout',
    method: 'POST',
    pattern: '/api/admin/anki/logout',
    paths: CtlPathStyle.span,
    summary: 'Sign the server Anki collection out of AnkiWeb.',
    exposeToAgent: false,
  );
  static const OpSpec ankiRefresh = OpSpec(
    id: 'server.admin.anki.refresh',
    method: 'POST',
    pattern: '/api/admin/anki/refresh',
    paths: CtlPathStyle.span,
    summary: 'Reload decks and note types of the server Anki collection.',
    exposeToAgent: false,
  );
  static const OpSpec ankiSettingsPut = OpSpec(
    id: 'server.admin.anki.settings.set',
    method: 'PUT',
    pattern: '/api/admin/anki/settings',
    paths: CtlPathStyle.span,
    summary: 'Set the landing deck and note type.',
    exposeToAgent: false,
  );
  static const OpSpec ankiRun = OpSpec(
    id: 'server.admin.anki.run',
    method: 'POST',
    pattern: '/api/admin/anki/run',
    paths: CtlPathStyle.span,
    summary: 'Land pending mined cards now.',
    exposeToAgent: false,
  );
  static const OpSpec ankiRetry = OpSpec(
    id: 'server.admin.anki.retry',
    method: 'POST',
    pattern: '/api/admin/anki/retry',
    paths: CtlPathStyle.span,
    summary: 'Retry failed mined cards.',
    exposeToAgent: false,
  );

  // ── 互联配置方案寄存 ──
  static const OpSpec profiles = OpSpec(
    id: 'server.admin.profile.list',
    method: 'GET',
    pattern: '/api/admin/profiles',
    paths: CtlPathStyle.span,
    summary: 'List the profiles paired devices parked on the server.',
    exposeToAgent: false,
  );
  static const OpSpec profileShare = OpSpec(
    id: 'server.admin.profile.share',
    method: 'POST',
    pattern: '/api/admin/profiles/:id/share',
    paths: CtlPathStyle.span,
    summary: 'Pin a parked profile so it is offered to every device.',
    params: <OpParam>[_id],
    exposeToAgent: false,
  );
  static const OpSpec profileDelete = OpSpec(
    id: 'server.admin.profile.delete',
    method: 'DELETE',
    pattern: '/api/admin/profiles/:id',
    paths: CtlPathStyle.span,
    summary: 'Delete a parked profile.',
    params: <OpParam>[_id],
    exposeToAgent: false,
  );

  // ── 上传 ──
  static const String _upload = '/api/admin/upload';
  static const OpSpec uploadFolders = OpSpec(
    id: 'server.admin.upload.folders',
    method: 'GET',
    pattern: '$_upload/folders',
    paths: CtlPathStyle.span,
    summary: 'Subfolders of a library root (upload targets). Query: library.',
    exposeToAgent: false,
  );
  static const OpSpec uploadStatus = OpSpec(
    id: 'server.admin.upload.status',
    method: 'GET',
    pattern: _upload,
    paths: CtlPathStyle.span,
    summary: 'Bytes already received for an upload. Query: library, path.',
    exposeToAgent: false,
  );

  /// 分块上传原始字节（`Content-Range`）。
  static const OpSpec upload = OpSpec.raw(
    id: 'server.admin.upload.put',
    method: 'PUT',
    pattern: _upload,
    paths: CtlPathStyle.span,
    summary: 'Upload a chunk of raw bytes into a library root.',
  );

  /// `/api/admin/host/<rest>` → 互联的 `/api/<rest>`，body 流式转发，任何方法。
  static const OpSpec hostProxy = OpSpec.raw(
    id: 'server.admin.host-proxy',
    method: CtlRoute.anyMethod,
    pattern: '/api/admin/host/*rest',
    summary: 'Call an interconnect route as the host, in process.',
  );

  // ── 备份（每份包都含全部凭据）──
  static const OpSpec backups = OpSpec(
    id: 'server.admin.backup.list',
    method: 'GET',
    pattern: kAdminBackupsPath,
    paths: CtlPathStyle.span,
    summary: 'List server backups.',
    exposeToAgent: false,
  );
  static const OpSpec backupStart = OpSpec(
    id: 'server.admin.backup.start',
    method: 'POST',
    pattern: kAdminBackupsPath,
    paths: CtlPathStyle.span,
    summary: 'Start a server backup.',
    exposeToAgent: false,
  );

  /// 备份包下载（文件流）。
  static const OpSpec backupDownload = OpSpec.raw(
    id: 'server.admin.backup.download',
    method: 'GET',
    pattern: '$kAdminBackupsPath/:name',
    paths: CtlPathStyle.span,
    summary: 'Download a backup archive.',
    params: <OpParam>[_name],
  );
  static const OpSpec backupDelete = OpSpec(
    id: 'server.admin.backup.delete',
    method: 'DELETE',
    pattern: '$kAdminBackupsPath/:name',
    paths: CtlPathStyle.span,
    summary: 'Delete a backup archive.',
    params: <OpParam>[_name],
    exposeToAgent: false,
  );

  // ── 复习（SRS）配置：整份（含 AnkiConnect 监听 / 凭据、选提供哪几份 profile）──
  static const OpSpec srsPut = OpSpec(
    id: 'server.admin.srs.set',
    method: 'PUT',
    pattern: kAdminSrsPath,
    paths: CtlPathStyle.span,
    summary: 'Change the review (SRS) config, including AnkiConnect settings.',
    // 同 [settingsPut]：收窄视图（`server.srs.*.set`）能传的键。
    params: <OpParam>[
      OpParam.string('miningTarget', description: 'auto, review or anki.'),
      OpParam.integer('rolloverHour', description: 'Hour of day, 0-23.'),
      OpParam.string('rwkvModel', description: 'small or tiny.'),
    ],
    exposeToAgent: false,
  );
  static const OpSpec srsDevicesTrust = OpSpec(
    id: 'server.admin.srs.device.trust',
    method: 'POST',
    pattern: '$kAdminSrsPath/devices/trust',
    paths: CtlPathStyle.span,
    summary: 'Trust or reject a review sync device.',
    exposeToAgent: false,
  );

  // ── 词典 ──
  static const OpSpec dictionaries = OpSpec(
    id: 'server.admin.dictionary.list',
    method: 'GET',
    pattern: kAdminDictionariesPath,
    paths: CtlPathStyle.span,
    summary: 'List installed dictionaries and the lookup engine state.',
    exposeToAgent: false,
  );

  /// 词典导入：body 是词典包的原始字节。
  static const OpSpec dictionaryImport = OpSpec.raw(
    id: 'server.admin.dictionary.import',
    method: 'PUT',
    pattern: kAdminDictionariesPath,
    paths: CtlPathStyle.span,
    summary: 'Import a dictionary archive (raw bytes).',
  );
  static const OpSpec dictionaryOrder = OpSpec(
    id: 'server.admin.dictionary.order',
    method: 'PUT',
    pattern: '$kAdminDictionariesPath/order',
    paths: CtlPathStyle.span,
    summary: 'Reorder dictionaries.',
    exposeToAgent: false,
  );
  static const OpSpec dictionaryReload = OpSpec(
    id: 'server.admin.dictionary.reload',
    method: 'POST',
    pattern: '$kAdminDictionariesPath/reload',
    paths: CtlPathStyle.span,
    summary: 'Reload the lookup engine from the database.',
    exposeToAgent: false,
  );
  static const OpSpec dictionaryLookup = OpSpec(
    id: 'server.admin.dictionary.lookup',
    method: 'GET',
    pattern: '$kAdminDictionariesPath/lookup',
    paths: CtlPathStyle.span,
    summary: 'Look a term up with the server dictionaries. Query: q.',
    exposeToAgent: false,
  );
  static const OpSpec dictionaryPatch = OpSpec(
    id: 'server.admin.dictionary.set',
    method: 'PATCH',
    pattern: '$kAdminDictionariesPath/:name',
    paths: CtlPathStyle.span,
    summary: 'Edit one dictionary (display name, hidden, language).',
    params: <OpParam>[_name],
    exposeToAgent: false,
  );
  static const OpSpec dictionaryDelete = OpSpec(
    id: 'server.admin.dictionary.delete',
    method: 'DELETE',
    pattern: '$kAdminDictionariesPath/:name',
    paths: CtlPathStyle.span,
    summary: 'Delete one dictionary.',
    params: <OpParam>[_name],
    exposeToAgent: false,
  );
}
