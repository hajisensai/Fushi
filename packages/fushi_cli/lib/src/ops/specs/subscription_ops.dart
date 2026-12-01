/// 视频下载订阅的操作声明（架构重构 C3「跨宿主能力只写一份」）。
///
/// 同一组订阅操作挂在三个宿主上：app 的控制通道（`fushi_cli sub …`、app 的 AI 助手）、
/// 无头服务端的 admin API（WebUI、`fushi_server ctl`、服务端 AI 助手）、互联 host 的
/// `/api/subscriptions`（已配对设备）。参数表、风险级与说明只在这里写一份，实现与撤销只在
/// engine 写一份（`packages/fushi_engine/lib/sync/subscriptions/subscription_ops.dart` 的
/// `buildSubscriptionOps`），三个宿主只注入订阅门面与自己的模块门。
///
/// 每个挂载面一组声明（[SubscriptionOpMount]）：差别只有路由根（互联是
/// `/api/subscriptions`，另两个是 `/api/admin/subscriptions`）和操作 id——app 与服务端的
/// id 早已持久化进各自的操作记录（`ai_agent_actions.op_id`），沿用不改；互联面的操作不进
/// 任何操作目录，id 只作诊断。参数对象三个面共用（[OpArgs] 按对象身份取值）；方法、风险、
/// 说明、参数表出自同一组常量（[_Shape]），`subscription_ops_contract_test.dart` 逐条核对
/// 三个面一致。声明都是 `const`：CLI 命令按对象引用（`CtlCommandSpec.op`）。
library;

import '../fushi_op.dart';
import '../op_spec.dart';

/// 订阅能力的操作种类（每个挂载面各一条 [OpSpec]）。
enum SubscriptionOpKind {
  /// 能力位 + 订阅行（带逐集计数）+ 来源下拉。
  list,

  /// 一条订阅。
  get,

  /// 一条订阅的逐集历史。
  items,

  /// 新建（同一作品重复订阅只 upsert 一行）。
  create,

  /// 全部检查。
  checkAll,

  /// 检查一条。
  check,

  /// 启停。
  setEnabled,

  /// 编辑规则（白名单列）。
  edit,

  /// 删除。
  delete,
}

/// 一个挂载面上的订阅操作声明。没挂的种类为 null。
final class SubscriptionOpMount {
  const SubscriptionOpMount._({
    required this.surface,
    required this.root,
    required this.list,
    required this.create,
    required this.checkAll,
    required this.check,
    required this.setEnabled,
    required this.delete,
    this.deleteConfirmsEveryCaller = false,
    this.getOne,
    this.items,
    this.edit,
  });

  /// app 控制通道（id 是 app 操作记录里既有的那一组）。
  static const SubscriptionOpMount app = SubscriptionOpMount._(
    surface: 'app',
    root: SubscriptionOps.adminRoot,
    list: AppSubscriptionOps.list,
    getOne: AppSubscriptionOps.getOne,
    items: AppSubscriptionOps.items,
    create: AppSubscriptionOps.create,
    checkAll: AppSubscriptionOps.checkAll,
    check: AppSubscriptionOps.check,
    setEnabled: AppSubscriptionOps.setEnabled,
    edit: AppSubscriptionOps.edit,
    delete: AppSubscriptionOps.delete,
    deleteConfirmsEveryCaller: true,
  );

  /// 服务端 admin（id 是服务端操作记录里既有的那一组）。
  static const SubscriptionOpMount server = SubscriptionOpMount._(
    surface: 'server',
    root: SubscriptionOps.adminRoot,
    list: ServerSubscriptionOps.list,
    getOne: ServerSubscriptionOps.getOne,
    items: ServerSubscriptionOps.items,
    create: ServerSubscriptionOps.create,
    checkAll: ServerSubscriptionOps.checkAll,
    check: ServerSubscriptionOps.check,
    setEnabled: ServerSubscriptionOps.setEnabled,
    edit: ServerSubscriptionOps.edit,
    delete: ServerSubscriptionOps.delete,
  );

  /// 互联 host（已配对设备）：只挂内容身份层面的操作。编辑会改目标库（落地源由 host
  /// 自己决定，见 `host_subscription_host.dart` 库注释），逐集历史与单条读取是 host 主人的
  /// 管理面，都不在这一面上。
  static const SubscriptionOpMount interconnect = SubscriptionOpMount._(
    surface: 'interconnect',
    root: SubscriptionOps.interconnectRoot,
    list: InterconnectSubscriptionOps.list,
    create: InterconnectSubscriptionOps.create,
    checkAll: InterconnectSubscriptionOps.checkAll,
    check: InterconnectSubscriptionOps.check,
    setEnabled: InterconnectSubscriptionOps.setEnabled,
    delete: InterconnectSubscriptionOps.delete,
  );

  /// 诊断用的挂载面名。
  final String surface;

  /// 删除的表态门约束每一个调用方，而不只是模型发起的调用：app 控制通道上直连的
  /// 脚本 / 外部代理没有自己的确认界面，删除一直要求显式 `confirm`（CLI `--yes`）。
  /// 服务端 admin 与互联面的人手调用由 WebUI / 手机端的确认框把关，只约束模型。
  final bool deleteConfirmsEveryCaller;

  /// 路由根。
  final String root;

  final OpSpec list;
  final OpSpec? getOne;
  final OpSpec? items;
  final OpSpec create;
  final OpSpec checkAll;
  final OpSpec check;
  final OpSpec setEnabled;
  final OpSpec? edit;
  final OpSpec delete;

  /// [kind] 的声明；这一面没挂它返回 null。
  OpSpec? operator [](SubscriptionOpKind kind) => switch (kind) {
    SubscriptionOpKind.list => list,
    SubscriptionOpKind.get => getOne,
    SubscriptionOpKind.items => items,
    SubscriptionOpKind.create => create,
    SubscriptionOpKind.checkAll => checkAll,
    SubscriptionOpKind.check => check,
    SubscriptionOpKind.setEnabled => setEnabled,
    SubscriptionOpKind.edit => edit,
    SubscriptionOpKind.delete => delete,
  };

  /// 这一面挂了哪些操作（按 [SubscriptionOpKind] 顺序：路由按顺序匹配，字面段
  /// `check` 排在 `:id` 之前）。
  Iterable<SubscriptionOpKind> get kinds => SubscriptionOpKind.values.where(
    (SubscriptionOpKind k) => this[k] != null,
  );
}

/// 三个面共用的路由根与参数对象。
abstract final class SubscriptionOps {
  /// app 控制通道与服务端 admin 的路由根。
  static const String adminRoot = '/api/admin/subscriptions';

  /// 互联 host 的路由根。
  static const String interconnectRoot = '/api/subscriptions';

  /// 订阅 id（路径段）。实现另按 `validateHostSubscriptionId` 拒绝 `..` / `/`。
  static const OpParam id = OpParam.string(
    'id',
    description: 'subscriptionId from the subscription list.',
    required: true,
    inPath: true,
  );

  /// 不可逆操作的表态（只约束模型发起的调用；人手调用由各自的界面确认）。
  static const OpParam confirm = OpParam.userGate(
    'confirm',
    description: 'Destructive-action consent.',
  );

  static const OpParam enabled = OpParam.boolean(
    'enabled',
    description: 'true = enabled, false = paused.',
    required: true,
  );

  static const OpParam title = OpParam.string(
    'title',
    description: 'Work title.',
    required: true,
  );

  static const OpParam createSearchQuery = OpParam.string(
    'searchQuery',
    description: 'Query sent to the resource provider.',
    required: true,
  );

  static const OpParam mediaKind = OpParam.string(
    'mediaKind',
    description: 'movie or tv.',
    required: true,
    enumValues: <String>['movie', 'tv'],
  );

  static const OpParam resourceProvider = OpParam.string(
    'resourceProvider',
    description:
        'Resource provider: a persisted provider id or a value from '
        'providerOptions of the subscription list.',
    required: true,
  );

  static const OpParam subscriptionId = OpParam.string(
    'subscriptionId',
    description:
        'Stable id for the work (same work subscribed again updates the same '
        'row); omitted = derived from the content identity.',
  );

  static const OpParam mode = OpParam.string(
    'mode',
    description: 'oneShot or ongoing (default: movie oneShot, tv ongoing).',
    enumValues: <String>['oneShot', 'ongoing'],
  );

  static const OpParam identityJson = OpParam.string(
    'identityJson',
    description: 'Discovery identity snapshot (JSON) for title / id matching.',
  );

  /// 身份来源不设枚举：发现页的作品身份来自哪个资料源（anidb / mal / tmdb / anilist /
  /// bangumi…）由发现源决定，host 原样存进订阅行、只用来派生作品身份
  /// （`video_download_subscription_service.dart` 的 `_mediaReference`）；在声明里抄一份
  /// 枚举就会把新资料源的订阅拒在门外（AniList 发现项建订阅曾因此 400）。
  static const OpParam metadataProvider = OpParam.string(
    'metadataProvider',
    description:
        'Identity provider of externalId as given by discovery (anidb, mal, '
        'tmdb, anilist, bangumi…), given together with externalId.',
  );

  static const OpParam externalId = OpParam.string(
    'externalId',
    description: 'Id at metadataProvider.',
  );

  static const OpParam discoveryCategory = OpParam.string(
    'discoveryCategory',
    description: 'Discovery category of the work.',
  );

  static const OpParam year = OpParam.integer(
    'year',
    description: 'Release year.',
  );

  static const OpParam season = OpParam.integer(
    'season',
    description: 'Season number.',
  );

  /// 封面地址只存进订阅行、给界面显示，host 不去请求它。
  static const OpParam coverUrl = OpParam.storedAddress(
    'coverUrl',
    description: 'Cover image address shown in the subscription list.',
  );

  static const OpParam filterJson = OpParam.string(
    'filterJson',
    description: 'Release filter rules (JSON object).',
  );

  static const OpParam createStartAfterEpisode = OpParam.integer(
    'startAfterEpisode',
    description: 'Only fetch episodes after this one.',
    min: 0,
  );

  static const OpParam subtitlePolicy = OpParam.string(
    'subtitlePolicy',
    description: 'Subtitle policy.',
    enumValues: <String>['none', 'bestEffort', 'required'],
  );

  static const OpParam editSearchQuery = OpParam.string(
    'searchQuery',
    description: 'Resource search query.',
  );

  /// 给 null = 清掉起始集（从头下）。
  static const OpParam editStartAfterEpisode = OpParam.integer(
    'startAfterEpisode',
    description:
        'Only episodes after this number are downloaded; null clears it.',
    min: 0,
  );

  static const OpParam source = OpParam.integer(
    'source',
    description: 'Target managed video source id (data dl targets).',
  );

  static const OpParam releaseGroups = OpParam.stringList(
    'releaseGroups',
    description: 'Preferred release groups (replaces the list).',
  );

  static const OpParam resolutions = OpParam.stringList(
    'resolutions',
    description: 'Allowed resolutions such as 1080p (replaces the list).',
  );

  static const OpParam titleIncludes = OpParam.stringList(
    'titleIncludes',
    description: 'Title must contain all of these (replaces the list).',
  );

  static const OpParam titleExcludes = OpParam.stringList(
    'titleExcludes',
    description: 'Title must contain none of these (replaces the list).',
  );
}

/// 每种操作的形状（说明、参数表），三个面的声明都取自这里。
abstract final class _Shape {
  static const String listSummary =
      'List video download subscriptions (query, enabled, next check, '
      'per-episode counts), whether this host can run them and the resource '
      'providers it offers.';

  static const String getSummary =
      'One video download subscription with its rules.';
  static const List<OpParam> byId = <OpParam>[SubscriptionOps.id];

  static const String itemsSummary =
      'Per-episode history of a subscription (status, download job id, '
      'error).';

  static const String createSummary =
      'Create a subscription that auto-downloads matching releases on this '
      'host (the host picks the download backend and target library). Undo '
      'deletes it.';
  static const List<OpParam> createParams = <OpParam>[
    SubscriptionOps.title,
    SubscriptionOps.createSearchQuery,
    SubscriptionOps.mediaKind,
    SubscriptionOps.resourceProvider,
    SubscriptionOps.subscriptionId,
    SubscriptionOps.mode,
    SubscriptionOps.identityJson,
    SubscriptionOps.metadataProvider,
    SubscriptionOps.externalId,
    SubscriptionOps.discoveryCategory,
    SubscriptionOps.year,
    SubscriptionOps.season,
    SubscriptionOps.coverUrl,
    SubscriptionOps.filterJson,
    SubscriptionOps.createStartAfterEpisode,
    SubscriptionOps.subtitlePolicy,
  ];

  static const String checkAllSummary =
      'Check every enabled subscription now; new matching episodes are queued '
      'as downloads (torrents announce to peers). The queued jobs are not '
      'reported, so this cannot be undone and the user confirms.';
  static const List<OpParam> checkAllParams = <OpParam>[
    SubscriptionOps.confirm,
  ];

  static const String checkSummary =
      'Check one subscription now; new matching episodes are queued as '
      'downloads. Cannot be undone, so the user confirms.';
  static const List<OpParam> byIdConfirmed = <OpParam>[
    SubscriptionOps.id,
    SubscriptionOps.confirm,
  ];

  static const String setEnabledSummary =
      'Enable or pause a subscription. Undo restores the previous state.';
  static const List<OpParam> setEnabledParams = <OpParam>[
    SubscriptionOps.id,
    SubscriptionOps.enabled,
  ];

  static const String editSummary =
      'Edit a subscription; only the given fields change (same whitelist as '
      'the edit dialog). Undo writes the previous values back.';
  static const List<OpParam> editParams = <OpParam>[
    SubscriptionOps.id,
    SubscriptionOps.editSearchQuery,
    SubscriptionOps.editStartAfterEpisode,
    SubscriptionOps.subtitlePolicy,
    SubscriptionOps.source,
    SubscriptionOps.releaseGroups,
    SubscriptionOps.resolutions,
    SubscriptionOps.titleIncludes,
    SubscriptionOps.titleExcludes,
  ];

  static const String deleteSummary =
      'Delete a subscription and its episode history (queued downloads and '
      'files stay). It cannot be recreated as it was, so the user confirms.';
}

/// app 控制通道上的订阅操作（`fushi_cli sub …`）。
abstract final class AppSubscriptionOps {
  static const String _root = SubscriptionOps.adminRoot;

  static const OpSpec list = OpSpec(
    id: 'downloads.subscription.list',
    method: 'GET',
    pattern: _root,
    summary: _Shape.listSummary,
  );

  static const OpSpec getOne = OpSpec(
    id: 'downloads.subscription.get',
    method: 'GET',
    pattern: '$_root/:id',
    summary: _Shape.getSummary,
    params: _Shape.byId,
  );

  static const OpSpec items = OpSpec(
    id: 'downloads.subscription.items',
    method: 'GET',
    pattern: '$_root/:id/items',
    summary: _Shape.itemsSummary,
    params: _Shape.byId,
  );

  static const OpSpec create = OpSpec(
    id: 'downloads.subscription.create',
    method: 'POST',
    pattern: _root,
    summary: _Shape.createSummary,
    risk: OpRisk.write,
    params: _Shape.createParams,
  );

  static const OpSpec checkAll = OpSpec(
    id: 'downloads.subscription.check-all',
    method: 'POST',
    pattern: '$_root/check',
    summary: _Shape.checkAllSummary,
    risk: OpRisk.irreversible,
    params: _Shape.checkAllParams,
  );

  static const OpSpec check = OpSpec(
    id: 'downloads.subscription.check',
    method: 'POST',
    pattern: '$_root/:id/check',
    summary: _Shape.checkSummary,
    risk: OpRisk.irreversible,
    params: _Shape.byIdConfirmed,
  );

  static const OpSpec setEnabled = OpSpec(
    id: 'downloads.subscription.set-enabled',
    method: 'POST',
    pattern: '$_root/:id/enable',
    summary: _Shape.setEnabledSummary,
    risk: OpRisk.write,
    params: _Shape.setEnabledParams,
  );

  static const OpSpec edit = OpSpec(
    id: 'downloads.subscription.edit',
    method: 'PUT',
    pattern: '$_root/:id',
    summary: _Shape.editSummary,
    risk: OpRisk.write,
    params: _Shape.editParams,
  );

  static const OpSpec delete = OpSpec(
    id: 'downloads.subscription.remove',
    method: 'DELETE',
    pattern: '$_root/:id',
    summary: _Shape.deleteSummary,
    risk: OpRisk.irreversible,
    params: _Shape.byIdConfirmed,
  );
}

/// 服务端 admin 上的订阅操作（WebUI、`fushi_server ctl sub …`、服务端 AI 助手）。
abstract final class ServerSubscriptionOps {
  static const String _root = SubscriptionOps.adminRoot;

  static const OpSpec list = OpSpec(
    id: 'server.subscription.list',
    method: 'GET',
    pattern: _root,
    summary: _Shape.listSummary,
  );

  static const OpSpec getOne = OpSpec(
    id: 'server.subscription.get',
    method: 'GET',
    pattern: '$_root/:id',
    summary: _Shape.getSummary,
    params: _Shape.byId,
  );

  static const OpSpec items = OpSpec(
    id: 'server.subscription.items',
    method: 'GET',
    pattern: '$_root/:id/items',
    summary: _Shape.itemsSummary,
    params: _Shape.byId,
  );

  static const OpSpec create = OpSpec(
    id: 'server.subscription.create',
    method: 'POST',
    pattern: _root,
    summary: _Shape.createSummary,
    risk: OpRisk.write,
    params: _Shape.createParams,
  );

  static const OpSpec checkAll = OpSpec(
    id: 'server.subscription.check',
    method: 'POST',
    pattern: '$_root/check',
    summary: _Shape.checkAllSummary,
    risk: OpRisk.irreversible,
    params: _Shape.checkAllParams,
  );

  static const OpSpec check = OpSpec(
    id: 'server.subscription.check-one',
    method: 'POST',
    pattern: '$_root/:id/check',
    summary: _Shape.checkSummary,
    risk: OpRisk.irreversible,
    params: _Shape.byIdConfirmed,
  );

  static const OpSpec setEnabled = OpSpec(
    id: 'server.subscription.enable',
    method: 'POST',
    pattern: '$_root/:id/enable',
    summary: _Shape.setEnabledSummary,
    risk: OpRisk.write,
    params: _Shape.setEnabledParams,
  );

  static const OpSpec edit = OpSpec(
    id: 'server.subscription.edit',
    method: 'PUT',
    pattern: '$_root/:id',
    summary: _Shape.editSummary,
    risk: OpRisk.write,
    params: _Shape.editParams,
  );

  static const OpSpec delete = OpSpec(
    id: 'server.subscription.delete',
    method: 'DELETE',
    pattern: '$_root/:id',
    summary: _Shape.deleteSummary,
    risk: OpRisk.irreversible,
    params: _Shape.byIdConfirmed,
  );
}

/// 互联 host 上的订阅操作（已配对设备；不进任何操作目录）。
///
/// 这一面是不同版本的已配对设备之间的 wire：新版客户端多带的字段，老 host 照旧忽略
/// （[OpSpec.ignoreUnknownParams]），不因为一个没见过的键整条拒掉——与迁移前
/// `HostSubscriptionCreateRequest.fromJson` 直接解析时的口径一致。
abstract final class InterconnectSubscriptionOps {
  static const String _root = SubscriptionOps.interconnectRoot;

  static const OpSpec list = OpSpec(
    id: 'interconnect.subscription.list',
    method: 'GET',
    pattern: _root,
    ignoreUnknownParams: true,
    summary: _Shape.listSummary,
  );

  static const OpSpec create = OpSpec(
    id: 'interconnect.subscription.create',
    method: 'POST',
    pattern: _root,
    ignoreUnknownParams: true,
    summary: _Shape.createSummary,
    risk: OpRisk.write,
    params: _Shape.createParams,
  );

  static const OpSpec checkAll = OpSpec(
    id: 'interconnect.subscription.check-all',
    method: 'POST',
    pattern: '$_root/check',
    ignoreUnknownParams: true,
    summary: _Shape.checkAllSummary,
    risk: OpRisk.irreversible,
    params: _Shape.checkAllParams,
  );

  static const OpSpec check = OpSpec(
    id: 'interconnect.subscription.check',
    method: 'POST',
    pattern: '$_root/:id/check',
    ignoreUnknownParams: true,
    summary: _Shape.checkSummary,
    risk: OpRisk.irreversible,
    params: _Shape.byIdConfirmed,
  );

  static const OpSpec setEnabled = OpSpec(
    id: 'interconnect.subscription.set-enabled',
    method: 'POST',
    pattern: '$_root/:id/enable',
    ignoreUnknownParams: true,
    summary: _Shape.setEnabledSummary,
    risk: OpRisk.write,
    params: _Shape.setEnabledParams,
  );

  static const OpSpec delete = OpSpec(
    id: 'interconnect.subscription.remove',
    method: 'DELETE',
    pattern: '$_root/:id',
    ignoreUnknownParams: true,
    summary: _Shape.deleteSummary,
    risk: OpRisk.irreversible,
    params: _Shape.byIdConfirmed,
  );
}
