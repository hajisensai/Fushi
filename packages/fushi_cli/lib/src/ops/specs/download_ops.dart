/// 下载任务（磁链 / .torrent / app 的 http 直链）的操作声明（架构重构 C3「跨宿主能力
/// 只写一份」）。
///
/// 同一组下载操作挂在三个宿主上：app 的控制通道（`fushi_cli dl …`、app 的 AI 助手）、
/// 无头服务端的 admin API（WebUI、`fushi_server ctl downloads …`、服务端 AI 助手）、互联
/// host 的 `/api/downloads`（已配对设备代下载）。参数、风险与说明只在这里写一份，实现与
/// 撤销只在 engine 写一份（`packages/fushi_engine/lib/sync/downloads/download_ops.dart` 的
/// `buildDownloadOps`），宿主只注入任务门面（app 另按 `device` / 任务 id 前缀在本机管线、
/// 直链队列与互联 host 之间选门面）。
///
/// 每个挂载面一组声明（[DownloadOpMount]）：差别是路由根、路径风格（admin 既有的按字面
/// 匹配 / 其余按段）、操作 id（app 与服务端的 id 早已持久化进各自的操作记录
/// `ai_agent_actions.op_id`，沿用不改；互联面的操作不进任何操作目录，id 只作诊断）与
/// 各面的参数表（新建任务各面收的字段不同：app 收 `target` = 磁链 / 本地 .torrent 路径 /
/// http 直链与执行设备，服务端与互联收磁链或 .torrent 字节）。任务操作的参数对象三个面
/// 共用（[OpArgs] 按对象身份取值）。
library;

import 'package:fushi_cli/src/ctl_routes.dart' show CtlFailure, CtlPathStyle;
import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

/// 下载能力的操作种类（每个挂载面各一条 [OpSpec]，没挂的为 null）。顺序即路由匹配
/// 顺序：带字面后缀的 `:id/details`、`:id/subtitles` 排在 `:id` 之前。
enum DownloadOpKind {
  /// 能力位 + 任务表。
  list,

  /// 任务的落点：目标库与执行设备（只有 app 有执行设备可选）。
  targets,

  /// 种子详情：文件清单、种子快照、落盘位置。
  details,

  /// 任务拉到的字幕。
  subtitles,

  /// 一个任务。
  get,

  /// 新建任务。
  add,

  /// [add] 的收窄视图（服务端）：同一条端点，磁链带 tracker / web seed 地址，先确认。
  /// 只进操作目录，不另挂路由（[DownloadOpMount.routeKinds]）。
  addWithTrackers,

  /// 暂停 / 取消（已下数据保留）。
  cancel,

  /// 重试失败的任务。
  retry,

  /// 恢复已暂停的任务。
  resume,

  /// 排队优先级。
  priority,

  /// 删除任务（可连同已下载文件）。
  delete,
}

/// 一个挂载面上的下载操作声明。
final class DownloadOpMount {
  const DownloadOpMount._({
    required this.surface,
    required this.list,
    required this.subtitles,
    required this.add,
    required this.cancel,
    required this.retry,
    required this.delete,
    this.targets,
    this.details,
    this.getOne,
    this.addWithTrackers,
    this.resume,
    this.priority,
    this.deleteConfirmsEveryCaller = false,
  });

  /// app 控制通道（id 是 app 操作记录里既有的那一组）。
  static const DownloadOpMount app = DownloadOpMount._(
    surface: 'app',
    list: AppDownloadOps.list,
    targets: AppDownloadOps.targets,
    details: AppDownloadOps.details,
    subtitles: AppDownloadOps.subtitles,
    getOne: AppDownloadOps.getOne,
    add: AppDownloadOps.add,
    cancel: AppDownloadOps.cancel,
    retry: AppDownloadOps.retry,
    resume: AppDownloadOps.resume,
    priority: AppDownloadOps.priority,
    delete: AppDownloadOps.delete,
    deleteConfirmsEveryCaller: true,
  );

  /// 服务端 admin（id 是服务端操作记录里既有的那一组）。
  static const DownloadOpMount server = DownloadOpMount._(
    surface: 'server',
    list: ServerDownloadOps.list,
    details: ServerDownloadOps.details,
    subtitles: ServerDownloadOps.subtitles,
    getOne: ServerDownloadOps.getOne,
    add: ServerDownloadOps.add,
    addWithTrackers: ServerDownloadOps.addWithTrackers,
    cancel: ServerDownloadOps.cancel,
    retry: ServerDownloadOps.retry,
    resume: ServerDownloadOps.resume,
    priority: ServerDownloadOps.priority,
    delete: ServerDownloadOps.delete,
  );

  /// 互联 host（已配对设备）：代下载协议既有的那几条（新端点要先在能力位宣告，老客户端
  /// 才分得清 host 懂不懂，这一面不凭空加端点）。
  static const DownloadOpMount interconnect = DownloadOpMount._(
    surface: 'interconnect',
    list: InterconnectDownloadOps.list,
    subtitles: InterconnectDownloadOps.subtitles,
    add: InterconnectDownloadOps.add,
    cancel: InterconnectDownloadOps.cancel,
    retry: InterconnectDownloadOps.retry,
    delete: InterconnectDownloadOps.delete,
  );

  /// 诊断用的挂载面名。
  final String surface;

  /// 删除的表态门约束每一个调用方，而不只是模型发起的调用：app 控制通道上直连的
  /// 脚本 / 外部代理没有自己的确认界面，删除一直要求显式 `confirm`（CLI `--yes`）。
  final bool deleteConfirmsEveryCaller;

  final OpSpec list;
  final OpSpec? targets;
  final OpSpec? details;
  final OpSpec subtitles;
  final OpSpec? getOne;
  final OpSpec add;
  final OpSpec? addWithTrackers;
  final OpSpec cancel;
  final OpSpec retry;
  final OpSpec? resume;
  final OpSpec? priority;
  final OpSpec delete;

  /// [kind] 的声明；这一面没挂它返回 null。
  OpSpec? operator [](DownloadOpKind kind) => switch (kind) {
    DownloadOpKind.list => list,
    DownloadOpKind.targets => targets,
    DownloadOpKind.details => details,
    DownloadOpKind.subtitles => subtitles,
    DownloadOpKind.get => getOne,
    DownloadOpKind.add => add,
    DownloadOpKind.addWithTrackers => addWithTrackers,
    DownloadOpKind.cancel => cancel,
    DownloadOpKind.retry => retry,
    DownloadOpKind.resume => resume,
    DownloadOpKind.priority => priority,
    DownloadOpKind.delete => delete,
  };

  /// 这一面挂了哪些操作（按 [DownloadOpKind] 顺序）。
  Iterable<DownloadOpKind> get kinds =>
      DownloadOpKind.values.where((DownloadOpKind k) => this[k] != null);

  /// 挂成路由的那些（收窄视图 [DownloadOpKind.addWithTrackers] 与 [add] 同一条端点，
  /// 只进操作目录）。
  Iterable<DownloadOpKind> get routeKinds =>
      kinds.where((DownloadOpKind k) => k != DownloadOpKind.addWithTrackers);
}

/// 三个面共用的路由根与参数对象。
abstract final class DownloadOps {
  /// app 控制通道与服务端 admin 的路由根。
  static const String adminRoot = '/api/admin/downloads';

  /// 互联 host 的路由根。
  static const String interconnectRoot = '/api/downloads';

  /// app 的落点清单（目标库 + 执行设备）。
  static const String targetsPath = '/api/admin/download-targets';

  /// 任务 id（路径段）。实现另拒绝空 id、`..` 与 `/`（三个面同一条判据）。
  static const OpParam id = OpParam.string(
    'id',
    description:
        'Job id from the matching list operation (app direct-link jobs start '
        'with "direct:").',
    required: true,
    inPath: true,
  );

  /// 执行设备（只有 app 有：本机，或代下载的互联 host）。
  static const OpParam device = OpParam.string(
    'device',
    description:
        'Interconnect host that runs the job (from downloads.job.targets); '
        'omit or "local" for this device. Hosts listed with '
        'conditionalRestore=false (older version) reject undoable writes '
        'with undo_unsupported: use "local".',
  );

  /// 只有互联 host 公开这个参数，协商能力后才可调用。
  static const OpParam ifCurrent = OpParam.boolean(
    'ifCurrent',
    description:
        'Apply the inverse only if the job is still eligible on this host.',
  );

  /// 条件撤销的身份核对：任务的创建时刻（host 任务行的 `createdAt`）。给了就只在
  /// 同一 id 的任务仍是那一次创建的任务时执行（id 被复用 = 不是同一个任务，判
  /// superseded）。只随 [ifCurrent] 一起有意义；老 host 不认、按 HTTP 宽松规则忽略。
  static const OpParam ifCreatedAt = OpParam.integer(
    'ifCreatedAt',
    description:
        'With ifCurrent: only if the job is still the one created at this '
        'time (createdAt).',
  );

  static const OpParam deleteFiles = OpParam.boolean(
    'deleteFiles',
    description:
        'Also delete the downloaded files (default: the host keeps them on the '
        'app, deletes them on the headless server).',
  );

  /// 不可逆操作的表态（只约束模型发起的调用；人手调用由各自的界面确认，app 控制通道
  /// 的删除例外，见 [DownloadOpMount.deleteConfirmsEveryCaller]）。
  static const OpParam confirm = OpParam.userGate(
    'confirm',
    description: 'The user confirmed this irreversible operation in the app.',
  );

  /// 调优先级的目标值。
  static const OpParam priority = OpParam.integer(
    'priority',
    description: 'Queue priority: 1 high, 0 normal, -1 low.',
    required: true,
  );

  // ── 新建任务的字段（三个面按名字读：实现把声明过的值整份交给请求解析）──

  static const OpParam title = OpParam.string(
    'title',
    description:
        'Job / work title (used for organizing and scraping; default: the '
        "magnet's dn or the torrent's name).",
  );

  static const OpParam videoMediaKind = OpParam.string(
    'mediaKind',
    description: 'movie or tv.',
    enumValues: <String>['movie', 'tv'],
  );

  static const OpParam discoveryKind = OpParam.string(
    'discoveryKind',
    description:
        'Non-video content imported by domain (novel, manga, audiobook, '
        'game); omitted = video.',
  );

  /// .torrent 文件字节（base64）。torrent 里的 announce 地址同样会被 BT 客户端请求，
  /// 模型给不出来也不该给：只收人手调用（[OpParam.modelGuard]）。
  static const OpParam torrent = OpParam(
    'torrent',
    OpParamType.string,
    description: 'Base64 of a .torrent file (user calls only).',
    modelGuard: torrentNotForModel,
  );

  /// 旧名 `fileIndexes`：#2015 先上线的同义字段，互联对端可能在发。
  /// 值是种子内的文件序号，不是文件系统路径（[OpParamRole.entityRef]）。
  static const OpParam files = OpParam(
    'files',
    OpParamType.stringList,
    description: 'Torrent file indexes to download (default all).',
    role: OpParamRole.entityRef,
    legacyNames: <String>['fileIndexes'],
  );

  static const OpParam year = OpParam.integer(
    'year',
    description: 'Work year (identity hint for video tasks).',
  );

  /// 不声明枚举：互联对端一直可以发大小写不一的写法（`TMDB`），由请求解析统一归一
  /// 成小写再校验（`HostDownloadAddRequest.fromJson`），声明层收紧会把老对端拒掉。
  static const OpParam metadataProvider = OpParam.string(
    'metadataProvider',
    description:
        'Identity provider of externalId (anidb, mal, tmdb, bangumi; case-insensitive), '
        'given together with externalId.',
  );

  static const OpParam externalId = OpParam.string(
    'externalId',
    description: 'Positive integer id at metadataProvider.',
  );

  static const OpParam subtitlePolicy = OpParam.string(
    'subtitlePolicy',
    description: 'Subtitle fetching policy for video tasks.',
    enumValues: <String>['none', 'bestEffort', 'required'],
  );

  /// 磁链本身只是内容哈希引用：模型发起的调用只收不带地址参数的磁链
  /// （[magnetWithoutAddressesForModel]），带了的走先确认的那条。
  static const OpParam magnetHashOnly = OpParam(
    'magnet',
    OpParamType.string,
    description: 'Magnet URI.',
    role: OpParamRole.entityRef,
    modelGuard: magnetWithoutAddressesForModel,
  );

  /// 带 tracker / web seed 地址的磁链：BT 客户端会去请求它们，声明即要求先确认。
  static const OpParam magnetWithAddresses = OpParam.remoteUrl(
    'magnet',
    description: 'Magnet URI.',
    required: true,
  );

  /// 表态：用户在确认卡片上看过完整的磁链（[ServerDownloadOps.addWithTrackers]）。
  static const OpParam trustMagnetAddresses = OpParam.userGate(
    'trustMagnetAddresses',
    description: 'The user confirmed the magnet link with its addresses.',
  );

  /// app：磁链、本机 .torrent 绝对路径或 http(s) 直链（由 app 的门面按形态分流）。
  /// 旧名 `magnet`：迁移前 app 控制通道的新建收过这个同义字段，外部脚本可能在发。
  /// 路径形态只读取那个 .torrent（[OpParamRole.readPath]）；磁链 / 直链形态由门面
  /// 分流后各自把关。
  static const OpParam target = OpParam(
    'target',
    OpParamType.string,
    description: 'Magnet link, absolute .torrent path, or http(s) URL.',
    required: true,
    role: OpParamRole.readPath,
    legacyNames: <String>['magnet'],
  );

  /// app：内容类型（视频 movie / tv，或按域入库的发现页类型；http 直链必填）。
  static const OpParam appMediaKind = OpParam.string(
    'mediaKind',
    description:
        'movie / tv for torrents (default movie), or a discovery kind '
        '(novel, manga, game, music…); required for http links.',
  );

  /// app：视频任务的目标库。
  static const OpParam source = OpParam.integer(
    'source',
    description: 'Target video library source id (from downloads.job.targets).',
  );

  /// 新建时一并设的排队优先级。
  static const OpParam addPriority = OpParam.integer(
    'priority',
    description: 'Queue priority: 1 high, 0 normal, -1 low.',
  );
}

/// 磁链里让 BT 客户端去请求的地址参数（BEP 9 / 19：tracker、web seed、exact /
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

/// 新建下载的磁链参数对**模型**发起的调用的取值门（[OpParam.modelGuard]）：磁链里的
/// tr= / ws= / xs= / as= / x.pe= 是 BT 客户端随后会去请求的地址，模型自己拼的 tracker
/// URL 能把它看到的任何数据带出去，这一下出站撤销不了（spec §5.2）。不带这些参数的磁链
/// （纯 DHT）直接执行、可撤销；带了的必须走先确认的那条
/// （`server.download.add-with-trackers`，确认卡片上能看到完整链接）。判据是「有没有
/// 地址参数」而不是「是不是已知 tracker」：这层没有可信的 tracker 白名单，按主机名放行
/// 也挡不住 `udp://known:1337/announce?<数据>`。
///
/// 只约束模型：用户自己调用（`op call`、终端 flag、WebUI 直接 POST）给的磁链就是用户的
/// 意图，照常投递。
CtlFailure? magnetWithoutAddressesForModel(String magnet) =>
    magnetHasAddressParams(magnet)
    ? const CtlFailure.rejected(
        'magnet_has_addresses: the magnet carries tracker / web seed '
        'addresses; use server.download.add-with-trackers (the user '
        'confirms the link)',
      )
    : null;

/// .torrent 字节只收人手调用：里面的 announce 地址模型看不到、确认卡片上也摆不出来。
CtlFailure? torrentNotForModel(String torrent) => const CtlFailure.rejected(
  'torrent_upload_not_for_model: give a magnet link instead',
);

/// 每种操作的形状（说明、参数表），三个面的声明都取自这里。
abstract final class _Shape {
  static const String listSummary =
      'List download jobs (magnet / torrent; on the app also http direct '
      'links) with lifecycle, stage and progress, plus whether this host can '
      'download.';
  static const String targetsSummary =
      'Where a download can go: target video libraries (source ids) and '
      'devices (this device or online interconnect hosts, each with '
      'conditionalRestore: whether undoable writes can run there).';
  static const String detailsSummary =
      'Torrent details of a job: files, torrent snapshot and where it is '
      'saved.';
  static const String subtitlesSummary =
      'List the subtitle files fetched for one download job.';
  static const String getSummary = 'Read one download job.';
  static const String cancelSummary =
      'Pause / cancel a running job (downloaded data is kept). Undo resumes '
      'it.';
  static const String retrySummary =
      'Retry a failed job (or a cancelled app direct-link job). Undo cancels '
      'it again.';
  static const String resumeSummary =
      'Resume a paused torrent job. Undo pauses it again.';
  static const String prioritySummary =
      'Change the queue priority of a queued / running torrent job. Undo '
      'restores the old priority.';
  static const String deleteSummary =
      'Remove a download job; with deleteFiles also delete its downloaded '
      'files from disk. Cannot be undone.';

  static const List<OpParam> serverAddFields = <OpParam>[
    DownloadOps.torrent,
    DownloadOps.title,
    DownloadOps.videoMediaKind,
    DownloadOps.discoveryKind,
    DownloadOps.files,
    DownloadOps.year,
    DownloadOps.metadataProvider,
    DownloadOps.externalId,
    DownloadOps.subtitlePolicy,
  ];
}

/// app 控制通道上的下载操作（`fushi_cli dl …`）。每条都带 `device`：给了互联 host 就由
/// 那台 host 执行（远端协议没有的操作由门面明确拒绝）。
abstract final class AppDownloadOps {
  static const String _root = DownloadOps.adminRoot;

  static const List<OpParam> _byId = <OpParam>[
    DownloadOps.id,
    DownloadOps.device,
  ];

  static const OpSpec list = OpSpec(
    id: 'downloads.job.list',
    method: 'GET',
    pattern: _root,
    summary: _Shape.listSummary,
    params: <OpParam>[DownloadOps.device],
  );

  static const OpSpec targets = OpSpec(
    id: 'downloads.job.targets',
    method: 'GET',
    pattern: DownloadOps.targetsPath,
    summary: _Shape.targetsSummary,
  );

  static const OpSpec details = OpSpec(
    id: 'downloads.job.detail',
    method: 'GET',
    pattern: '$_root/:id/details',
    summary: _Shape.detailsSummary,
    params: _byId,
  );

  static const OpSpec subtitles = OpSpec(
    id: 'downloads.job.subtitles',
    method: 'GET',
    pattern: '$_root/:id/subtitles',
    summary: _Shape.subtitlesSummary,
    params: _byId,
  );

  static const OpSpec getOne = OpSpec(
    id: 'downloads.job.get',
    method: 'GET',
    pattern: '$_root/:id',
    summary: _Shape.getSummary,
    params: _byId,
  );

  static const OpSpec add = OpSpec(
    id: 'downloads.job.add',
    method: 'POST',
    pattern: _root,
    summary:
        'Queue a download: magnet link, absolute .torrent path, or http(s) '
        'direct link (needs mediaKind). Finished files are imported into the '
        'library. Undo cancels the job and deletes its partial data (a '
        'finished download is kept).',
    risk: OpRisk.write,
    longRunning: true,
    params: <OpParam>[
      DownloadOps.target,
      DownloadOps.appMediaKind,
      DownloadOps.title,
      DownloadOps.device,
      DownloadOps.source,
      DownloadOps.subtitlePolicy,
      DownloadOps.files,
      DownloadOps.addPriority,
      DownloadOps.year,
      DownloadOps.metadataProvider,
      DownloadOps.externalId,
    ],
  );

  static const OpSpec cancel = OpSpec(
    id: 'downloads.job.cancel',
    method: 'POST',
    pattern: '$_root/:id/cancel',
    summary: _Shape.cancelSummary,
    risk: OpRisk.write,
    params: _byId,
  );

  static const OpSpec retry = OpSpec(
    id: 'downloads.job.retry',
    method: 'POST',
    pattern: '$_root/:id/retry',
    summary: _Shape.retrySummary,
    risk: OpRisk.write,
    params: _byId,
  );

  static const OpSpec resume = OpSpec(
    id: 'downloads.job.resume',
    method: 'POST',
    pattern: '$_root/:id/resume',
    summary: _Shape.resumeSummary,
    risk: OpRisk.write,
    params: _byId,
  );

  static const OpSpec priority = OpSpec(
    id: 'downloads.job.priority',
    method: 'POST',
    pattern: '$_root/:id/priority',
    summary: _Shape.prioritySummary,
    risk: OpRisk.write,
    params: <OpParam>[DownloadOps.id, DownloadOps.priority, DownloadOps.device],
  );

  static const OpSpec delete = OpSpec(
    id: 'downloads.job.remove',
    method: 'DELETE',
    pattern: '$_root/:id',
    summary: _Shape.deleteSummary,
    risk: OpRisk.irreversible,
    params: <OpParam>[
      DownloadOps.id,
      DownloadOps.device,
      DownloadOps.deleteFiles,
      DownloadOps.confirm,
    ],
  );
}

/// 服务端 admin 上的下载操作（WebUI、`fushi_server ctl downloads …`、服务端 AI 助手）。
/// 既有的几条沿用按字面匹配的路径（`admin_route_table_guard_test`）；后来补齐的
/// get / details / resume / priority 按段匹配，id 不吞 `/`。
abstract final class ServerDownloadOps {
  static const String _root = DownloadOps.adminRoot;

  static const List<OpParam> _byId = <OpParam>[DownloadOps.id];

  static const OpSpec list = OpSpec(
    id: 'server.download.list',
    method: 'GET',
    pattern: _root,
    paths: CtlPathStyle.span,
    summary: _Shape.listSummary,
  );

  static const OpSpec details = OpSpec(
    id: 'server.download.details',
    method: 'GET',
    pattern: '$_root/:id/details',
    summary: _Shape.detailsSummary,
    params: _byId,
  );

  static const OpSpec subtitles = OpSpec(
    id: 'server.download.subtitles',
    method: 'GET',
    pattern: '$_root/:id/subtitles',
    paths: CtlPathStyle.span,
    summary: _Shape.subtitlesSummary,
    params: _byId,
  );

  static const OpSpec getOne = OpSpec(
    id: 'server.download.get',
    method: 'GET',
    pattern: '$_root/:id',
    summary: _Shape.getSummary,
    params: _byId,
  );

  /// 回包里的 jobId 就是任务 id；AI 运行时按它轮询到下载结束再报告、续一轮。
  static const OpSpec add = OpSpec(
    id: 'server.download.add',
    method: 'POST',
    pattern: _root,
    paths: CtlPathStyle.span,
    summary:
        'Queue a torrent download (magnet link) on the server into its '
        'managed library. Magnets with tracker / web seed addresses '
        '(tr=, ws=…) are refused here: use '
        'server.download.add-with-trackers. Undo cancels the job and deletes '
        'its partial data unless it already finished.',
    risk: OpRisk.write,
    longRunning: true,
    params: <OpParam>[DownloadOps.magnetHashOnly, ..._Shape.serverAddFields],
  );

  /// [add] 的收窄视图：同一条端点，磁链带地址，先确认。
  static const OpSpec addWithTrackers = OpSpec(
    id: 'server.download.add-with-trackers',
    method: 'POST',
    pattern: _root,
    paths: CtlPathStyle.span,
    summary:
        'Queue a torrent download whose magnet link carries tracker / web '
        'seed addresses (tr=, ws=, xs=, as=, x.pe=). The client contacts '
        'those addresses, so the user confirms the full link first. Undo '
        'cancels the job and deletes its partial data unless it already '
        'finished.',
    risk: OpRisk.write,
    confirm: true,
    longRunning: true,
    params: <OpParam>[
      DownloadOps.magnetWithAddresses,
      ..._Shape.serverAddFields,
      DownloadOps.trustMagnetAddresses,
    ],
  );

  static const OpSpec cancel = OpSpec(
    id: 'server.download.cancel',
    method: 'POST',
    pattern: '$_root/:id/cancel',
    paths: CtlPathStyle.span,
    summary: _Shape.cancelSummary,
    risk: OpRisk.write,
    params: _byId,
  );

  static const OpSpec retry = OpSpec(
    id: 'server.download.retry',
    method: 'POST',
    pattern: '$_root/:id/retry',
    paths: CtlPathStyle.span,
    summary: _Shape.retrySummary,
    risk: OpRisk.write,
    params: _byId,
  );

  static const OpSpec resume = OpSpec(
    id: 'server.download.resume',
    method: 'POST',
    pattern: '$_root/:id/resume',
    summary: _Shape.resumeSummary,
    risk: OpRisk.write,
    params: _byId,
  );

  static const OpSpec priority = OpSpec(
    id: 'server.download.priority',
    method: 'POST',
    pattern: '$_root/:id/priority',
    summary: _Shape.prioritySummary,
    risk: OpRisk.write,
    params: <OpParam>[DownloadOps.id, DownloadOps.priority],
  );

  /// admin 的删除按字面匹配、id 原样不解码（既有契约，`admin_route_table_guard_test`）。
  static const OpSpec delete = OpSpec(
    id: 'server.download.delete',
    method: 'DELETE',
    pattern: '$_root/:id',
    paths: CtlPathStyle.spanRaw,
    summary: _Shape.deleteSummary,
    risk: OpRisk.irreversible,
    params: <OpParam>[
      DownloadOps.id,
      DownloadOps.deleteFiles,
      DownloadOps.confirm,
    ],
  );
}

/// 互联 host 上的下载操作（已配对设备；不进任何操作目录）。新版客户端多带的字段老 host
/// 照旧忽略——经 HTTP 进来的调用一律告警不拒绝（`CtlCall.ignoredParams`）。新建
/// 任务的字段全按「可选」声明：缺什么由请求解析（`HostDownloadAddRequest.fromJson`）按
/// 这条路由一直以来的文案回 400。
abstract final class InterconnectDownloadOps {
  static const String _root = DownloadOps.interconnectRoot;

  static const List<OpParam> _byId = <OpParam>[DownloadOps.id];

  static const OpSpec list = OpSpec(
    id: 'interconnect.download.list',
    method: 'GET',
    pattern: _root,
    summary: _Shape.listSummary,
  );

  static const OpSpec subtitles = OpSpec(
    id: 'interconnect.download.subtitles',
    method: 'GET',
    pattern: '$_root/:id/subtitles',
    summary: _Shape.subtitlesSummary,
    params: _byId,
  );

  static const OpSpec add = OpSpec(
    id: 'interconnect.download.add',
    method: 'POST',
    pattern: _root,
    summary:
        'Queue a torrent download (magnet or .torrent bytes) into this '
        "host's library. Undo cancels the job and deletes its partial data.",
    risk: OpRisk.write,
    params: <OpParam>[DownloadOps.magnetHashOnly, ..._Shape.serverAddFields],
  );

  static const OpSpec cancel = OpSpec(
    id: 'interconnect.download.cancel',
    method: 'POST',
    pattern: '$_root/:id/cancel',
    summary: _Shape.cancelSummary,
    risk: OpRisk.write,
    params: <OpParam>[..._byId, DownloadOps.ifCurrent, DownloadOps.ifCreatedAt],
  );

  static const OpSpec retry = OpSpec(
    id: 'interconnect.download.retry',
    method: 'POST',
    pattern: '$_root/:id/retry',
    summary: _Shape.retrySummary,
    risk: OpRisk.write,
    params: <OpParam>[..._byId, DownloadOps.ifCurrent, DownloadOps.ifCreatedAt],
  );

  /// `deleteFiles` 走 query（`DELETE /api/downloads/<id>?deleteFiles=true`）；不给 = 旧
  /// 客户端，host 按各自的历史缺省（BUG-3437）。
  static const OpSpec delete = OpSpec(
    id: 'interconnect.download.remove',
    method: 'DELETE',
    pattern: '$_root/:id',
    summary: _Shape.deleteSummary,
    risk: OpRisk.irreversible,
    params: <OpParam>[
      DownloadOps.id,
      DownloadOps.deleteFiles,
      DownloadOps.ifCurrent,
      DownloadOps.ifCreatedAt,
      DownloadOps.confirm,
    ],
  );
}

/// Scraping identities accepted by the CLI and exposed by the app's tool schema.
/// The settings parity test checks these keys against the engine registry.
const List<String> videoMetadataProviderKeys = <String>[
  'anidb',
  'mal',
  'tmdb',
  'bangumi',
];
