/// 服务端自己的操作目录（spec `docs/specs/2026-10-26-ai-operations-agent-design.md`
/// §6.5 / D8）：用与 app 同一套 [FushiOp] / [OpDescription] 描述 `/api/admin/*` 的
/// 一部分，给远端 AI 助手会话当工具集（手机把「下载执行设备」设成服务端时）。
///
/// - **handler 不写业务逻辑**：每条操作的路由都把调用原样转给 [AdminApi.handle]（进程
///   内一次 shelf 调用，与 WebUI / `fushi_server ctl` 走同一个方法）。
/// - 规则同 app 侧护轮：非 read 操作要么声明 [OpUndo]（执行前抓快照、按载荷撤销，
///   执行后又被手动改过就报 superseded 不覆盖），要么标成 [OpRisk.irreversible] 且带
///   表态参数 `confirm`——它由 AI 运行时只在用户点了确认卡片后注入，这里的转发层
///   缺它一律 422，不进 admin API。
/// - **不描述**的（远端 AI 不该碰）：配对 / 撤销对端（安全边界，peer 不该经 AI 拿到
///   管理员能力）、AnkiWeb 登录登出与资源索引器 / AI 提供商 / qBittorrent 等带凭据的
///   设置、监听地址 / 端口 / TLS 这类要重启的设置、上传、互联代调、配置方案寄存、日志
///   （可能含路径与令牌片段）、整机备份与设备备份（`/api/admin/backups*` 的包里有配置与凭据，
///   `/api/admin/device-backups*` 是已配对设备复制来的整份数据库）。不追求与 app 的操作一一对应。
/// - 复习库**内容**（牌组 / 笔记搜索 / 统计 / 冲突中心 / 重复笔记合并 / 批量改笔记，
///   `server.srs.decks.list` 等）是例外，不走转发：路由、描述与撤销是 engine 里与 app 共用
///   的那一份（admin_srs_ctl.dart 的 [buildServerSrsCtlOps]），只有装配方接了复习库
///   （[buildServerAdminOps] 的 `srs`）才进目录。写操作与 app 同一套撤销；已配对设备
///   经远程复习本来就能改 / 删这几份库里的笔记，这里没有多给权限。
/// - 复习（SRS，`/api/admin/srs*`）的配置面只描述状态 / profile 列表 / 立即同步 / 制卡落点 /
///   每份的制卡牌组 / 翻日时刻兜底 / 换代迁移的状态、开始与叫停（G10-3）。**不描述**：AnkiConnect 整块（开关、监听地址、
///   端口、共用 key 与每份 key、CORS——凭据 + 监听设置；状态回包里也收窄到开没开 /
///   在不在监听 / 最近错误，见 [srsAgentView]）；选提供哪几份 profile、默认那份
///   （spec `2026-11-05-server-srs-design.md` §9：选哪几份复习库给互联设备用是所有者
///   的决定，不经已配对设备的 AI 会话改）；信任 / 拒绝复习同步设备
///   （`/api/admin/srs/devices/trust`，BUG-4306：放行一台没确认过的设备扣着的删除与彻底清除，
///   是安全边界，同配对 / 吊销一样只给管理员，AI 只能读待确认列表）。
library;

import 'dart:convert';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_server/src/admin/admin_srs_ctl.dart';
import 'package:fushi_server/src/admin/admin_tasks.dart';
import 'package:fushi_server/src/config/server_config.dart'
    show kServerLibraryRootKinds;
import 'package:fushi_server/src/server_srs.dart';
import 'package:shelf/shelf.dart' as shelf;

/// 进程内调 admin API 的入口（生产是 `AdminApi.handle`）。
typedef AdminDispatch = Future<shelf.Response> Function(shelf.Request request);

/// 不可逆操作的表态参数名。
const String kServerOpConfirmGate = 'confirm';

const OpParam _confirmGate = OpParam.userGate(
  kServerOpConfirmGate,
  description: 'The user confirmed this irreversible operation in the app.',
);

/// `server.download.add-with-trackers` 的表态参数：用户在确认卡片上看过完整的磁力链接。
const String kServerOpTrustMagnetAddressesGate = 'trustMagnetAddresses';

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

/// 磁力链接参数的两种语义（构造期校验要求地址类参数显式选角色）：
/// - `server.download.add-with-trackers`：链接带 tracker / web seed 地址，BT 客户端会去
///   请求它们——会被请求的外部地址，声明即要求先确认；
/// - `server.download.add`：模型发起的调用只收不带地址参数的磁力（纯 DHT，带了的由
///   转发层拒掉，见下面的 handler），值只是内容哈希引用，调用方选不了目的主机。
const OpParam _magnetWithAddresses = OpParam.remoteUrl(
  'magnet',
  description: 'Magnet URI.',
  required: true,
);
const OpParam _magnetHashOnly = OpParam.entityRef(
  'magnet',
  description: 'Magnet URI.',
  required: true,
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
const List<String> kServerAgentSettingKeys = <String>[
  'subtitleLanguage',
  'metadataLocale',
  'scanPrune',
  'scanScrape',
  'lookupChineseScriptVariants',
];

/// 把一次 [CtlCall] 原样转给 admin API。[gated] = 不可逆操作：body 里的 `confirm`
/// 必须是 true（运行时只在用户点了确认卡片后注入），转发前剥掉。[view] = 回给模型
/// 之前把结果收窄（如 [srsAgentView]）。
CtlRouteHandler _forward(
  AdminDispatch Function() dispatch, {
  bool gated = false,
  Object? Function(Object? result)? view,
}) => (CtlCall call) async {
  final Map<String, Object?> body = Map<String, Object?>.of(call.body);
  if (gated && body.remove(kServerOpConfirmGate) != true) {
    throw const CtlFailure.rejected('confirmation_required');
  }
  final Object? result = await adminCall(
    dispatch(),
    call.method,
    call.path,
    body: body,
  );
  return view == null ? result : view(result);
};

/// 同 [_forward]，但 body 只许出现 [allowed] 里的键；别的键（凭据、要重启的项…）
/// 一律 400 拒绝、不转发——拒绝消息只列键名，不带值。
CtlRouteHandler _forwardOnly(
  AdminDispatch Function() dispatch,
  List<String> allowed,
) => (CtlCall call) async {
  final List<String> refused = <String>[
    for (final String key in call.body.keys)
      if (!allowed.contains(key)) key,
  ];
  if (refused.isNotEmpty) {
    throw CtlFailure.badRequest(
      'not changeable via this operation: ${refused.join(', ')} '
      '(allowed: ${allowed.join(', ')})',
    );
  }
  return _forward(dispatch)(call);
};

/// 进程内调一次 admin API，回 JSON；>= 400 抛 [CtlFailure]（短码按状态码，消息取
/// 错误体的 `error`）。GET / DELETE 的参数走 query。
Future<Object?> adminCall(
  AdminDispatch dispatch,
  String method,
  String path, {
  Map<String, Object?> body = const <String, Object?>{},
}) async {
  final bool hasBody = method == 'POST' || method == 'PUT';
  Uri uri = Uri.parse('http://localhost$path');
  if (!hasBody && body.isNotEmpty) {
    uri = uri.replace(
      queryParameters: <String, String>{
        for (final MapEntry<String, Object?> e in body.entries)
          if (e.value != null) e.key: '${e.value}',
      },
    );
  }
  final shelf.Response response = await dispatch(
    shelf.Request(
      method,
      uri,
      body: hasBody ? jsonEncode(body) : null,
      headers: hasBody
          ? const <String, String>{'Content-Type': 'application/json'}
          : const <String, String>{},
    ),
  );
  final String text = await response.readAsString();
  Object? decoded;
  try {
    decoded = text.isEmpty ? null : jsonDecode(text);
  } on FormatException {
    decoded = text;
  }
  if (response.statusCode >= 400) {
    final String message = decoded is Map && decoded['error'] != null
        ? '${decoded['error']}'
        : text;
    throw CtlFailure(response.statusCode, switch (response.statusCode) {
      400 => 'bad_request',
      403 => 'forbidden',
      404 => 'not_found',
      409 => 'conflict',
      422 => 'rejected',
      503 => 'unavailable',
      _ => 'internal',
    }, message);
  }
  return decoded ?? const <String, Object?>{'ok': true};
}

Future<Map<String, Object?>> _getMap(
  AdminDispatch dispatch,
  String path,
) async {
  final Object? result = await adminCall(dispatch, 'GET', path);
  return result is Map
      ? Map<String, Object?>.from(result)
      : <String, Object?>{};
}

Future<Map<String, Object?>?> _downloadJob(
  AdminDispatch dispatch,
  String id,
) async {
  final Object? jobs = (await _getMap(
    dispatch,
    '/api/admin/downloads',
  ))['jobs'];
  if (jobs is! List) return null;
  for (final Object? job in jobs) {
    if (job is Map && job['jobId'] == id) return Map<String, Object?>.from(job);
  }
  return null;
}

/// 下载任务的状态读数（`server.download.add` 的 [FushiOp.taskStatus]）：读一次现有的
/// `GET /api/admin/downloads`，按 `lifecycle`（`VideoDownloadJobLifecycle`：active /
/// needsAttention / completed / failed / cancelled，与 app 下载中心同一套值）映射。
/// `needsAttention` = 流水线停下等人处理，不会自己再推进，对轮询而言是终点。任务记录
/// 已不在了回 404（轮询方当失败结束）。
Future<OpTaskStatus> serverDownloadTaskStatus(
  AdminDispatch dispatch,
  String jobId,
) async {
  final Map<String, Object?>? job = await _downloadJob(dispatch, jobId);
  if (job == null) {
    throw CtlFailure.notFound('download job $jobId no longer exists');
  }
  final String lifecycle = '${job['lifecycle']}';
  final String label = 'download ${job['title'] ?? jobId} $lifecycle';
  final Object? error = job['lastError'];
  return switch (lifecycle) {
    'completed' => OpTaskStatus(
      terminal: true,
      succeeded: true,
      summary: label,
      data: job,
    ),
    'needsAttention' || 'failed' || 'cancelled' => OpTaskStatus(
      terminal: true,
      summary: error == null ? label : '$label: $error',
      data: job,
    ),
    _ => OpTaskStatus(terminal: false, summary: label, data: job),
  };
}

/// 后台动作任务的状态读数（`server.scan` / `server.scrape.sweep` /
/// `server.scrape.ai-identify` / `server.model.pull` 的 [FushiOp.taskStatus]）：读一次
/// `GET /api/admin/tasks/<id>`（[AdminTask.toJson]）。任务表只在服务端进程内，重启后
/// 旧 id 是 404——原样抛出，轮询方当失败结束。
Future<OpTaskStatus> serverAdminTaskStatus(
  AdminDispatch dispatch,
  String taskId,
) async {
  final Map<String, Object?> task = await _getMap(
    dispatch,
    '${ServerTaskOps.root}/${_enc(taskId)}',
  );
  final String state = '${task['state']}';
  final Object? subject = task['subject'];
  final String label =
      '${task['kind']}${subject == null ? '' : ' $subject'} $state';
  final Object? detail = task['error'] ?? task['summary'];
  final String summary = detail == null ? label : '$label: $detail';
  if (state == AdminTaskState.succeeded.name) {
    return OpTaskStatus(
      terminal: true,
      succeeded: true,
      summary: summary,
      data: task,
    );
  }
  return OpTaskStatus(
    terminal: state == AdminTaskState.failed.name,
    summary: summary,
    data: task,
  );
}

Future<Map<String, Object?>?> _subscription(
  AdminDispatch dispatch,
  String id,
) async {
  final Object? subs = (await _getMap(
    dispatch,
    '/api/admin/subscriptions',
  ))['subscriptions'];
  if (subs is! List) return null;
  for (final Object? s in subs) {
    if (s is Map && s['subscriptionId'] == id) {
      return Map<String, Object?>.from(s);
    }
  }
  return null;
}

Future<Map<String, Object?>?> _library(
  AdminDispatch dispatch,
  String id,
) async {
  final Object? libs = (await _getMap(
    dispatch,
    '/api/admin/libraries',
  ))['libraries'];
  if (libs is! List) return null;
  for (final Object? l in libs) {
    if (l is Map && l['id'] == id) return Map<String, Object?>.from(l);
  }
  return null;
}

String _enc(Object? id) => Uri.encodeComponent('$id');

/// 复习（SRS）admin 端点。
const String _kSrsPath = '/api/admin/srs';

/// `GET /api/admin/srs` / `PUT` / `sync` 的回包收窄给模型：`ankiConnect` 段只留开没开、
/// 在不在监听、最近的错误；地址 / 端口 / CORS / 「key 设没设」都不给（AnkiConnect
/// 设置整块不描述，见文件头）。
Object? srsAgentView(Object? result) {
  if (result is! Map) return result;
  final Map<String, Object?> out = Map<String, Object?>.from(result);
  final Object? ac = out['ankiConnect'];
  if (ac is Map) {
    out['ankiConnect'] = <String, Object?>{
      'enabled': ac['enabled'] == true,
      'listening': ac['listening'] == true,
      'lastError': ac['lastError'],
    };
  }
  return out;
}

/// 当前复习配置（`GET /api/admin/srs` 的 `config` 段：profiles / defaultProfile /
/// rolloverHour / miningTarget / miningDecks / rwkvModel）。
Future<Map<String, Object?>> _srsConfig(AdminDispatch dispatch) async {
  final Object? config = (await _getMap(dispatch, _kSrsPath))['config'];
  return config is Map
      ? Map<String, Object?>.from(config)
      : <String, Object?>{};
}

/// 一份 profile 当前的制卡牌组名（没设 = 空串 = 内置默认牌组）。
String _srsDeckOf(Map<String, Object?> config, String uid) {
  final Object? decks = config['miningDecks'];
  final Object? deck = decks is Map ? decks[uid] : null;
  return deck is String ? deck : '';
}

/// 只改 [uid] 那一份的制卡牌组：一次 `PUT /api/admin/srs {miningDecksPatch: {uid: deck}}`，
/// 服务端在同一次配置更新里合并，别的 profile 的牌组不经这里读写（`miningDecks` 是
/// 整份替换，先读再写回会吞掉中间别人的改动）。空串 = 删掉这一项（回到内置默认牌组）。
Future<Object?> _srsSetDeck(AdminDispatch dispatch, String uid, String deck) =>
    adminCall(
      dispatch,
      'PUT',
      _kSrsPath,
      body: <String, Object?>{
        'miningDecksPatch': <String, Object?>{uid: deck},
      },
    );

/// 服务端操作目录的描述 + 路由（路由 handler 全是 [_forward]；复习库内容那一组除外，见
/// 文件头）。[srs]：现取复习库，给了才带复习库内容的操作。
({List<CtlRoute> routes, List<OpDescription> descriptions}) buildServerAdminOps(
  AdminDispatch Function() dispatch, {
  ServerSrs? Function()? srs,
}) {
  final List<CtlRoute> routes = <CtlRoute>[];
  final List<OpDescription> descriptions = <OpDescription>[];

  void op(
    OpDescription description, {
    bool gated = false,
    CtlRouteHandler? handler,
    bool addRoute = true,
  }) {
    if (addRoute) {
      routes.add(
        CtlRoute(
          description.method,
          description.pattern,
          handler ?? _forward(dispatch, gated: gated),
        ),
      );
    }
    descriptions.add(description);
  }

  void read(
    String id,
    String path,
    String summary, {
    List<OpParam> params = const <OpParam>[],
  }) => op(
    OpDescription(
      id: id,
      method: 'GET',
      pattern: path,
      summary: summary,
      params: params,
    ),
  );

  // [backgroundTask]：admin API 把这个动作登记成后台任务、回包带 `taskId`
  // （admin_tasks.dart）——于是它是 longRunning，状态按任务 id 读。
  void irreversible(
    String id,
    String method,
    String path,
    String summary, {
    List<OpParam> params = const <OpParam>[],
    Object? Function(Object? result)? view,
    bool backgroundTask = false,
  }) => op(
    OpDescription(
      id: id,
      method: method,
      pattern: path,
      summary: summary,
      risk: OpRisk.irreversible,
      longRunning: backgroundTask,
      taskStatus: backgroundTask
          ? (String taskId) => serverAdminTaskStatus(dispatch(), taskId)
          : null,
      params: <OpParam>[...params, _confirmGate],
    ),
    handler: view == null ? null : _forward(dispatch, gated: true, view: view),
    gated: true,
  );

  const OpParam pathId = OpParam.string(
    'id',
    description: 'Id from the matching list operation.',
    required: true,
    inPath: true,
  );

  // ── 只读 ───────────────────────────────────────────────────────────
  routes.add(
    ServerTaskOps.get
        .bind(
          handler: (OpArgs args) => adminCall(
            dispatch(),
            'GET',
            ServerTaskOps.get.fillPath(<String, String>{
              ServerTaskOps.id.name: args.requiredText(ServerTaskOps.id),
            }),
          ),
        )
        .route,
  );
  routes.add(
    ServerStorageOps.usage
        .bind(
          handler: (OpArgs args) =>
              adminCall(dispatch(), 'GET', ServerStorageOps.usagePath),
        )
        .route,
  );
  read(
    'server.status',
    '/api/admin/status',
    'Server overview: device name, uptime, library / video / book counts, scan state, download and subscription capability, OCR model status.',
  );
  read(
    'server.library.list',
    '/api/admin/libraries',
    'List the library roots the server scans (id, path, kind, whether the folder exists).',
  );
  read(
    'server.job.list',
    '/api/admin/jobs',
    'List background jobs (ASR / OCR / subtitle) on the server.',
  );
  read(
    'server.download.list',
    '/api/admin/downloads',
    'List download jobs on the server with lifecycle, stage and progress.',
  );
  read(
    'server.download.subtitles',
    '/api/admin/downloads/:id/subtitles',
    'List the subtitle files fetched for one download job.',
    params: const <OpParam>[pathId],
  );
  read(
    'server.subscription.list',
    '/api/admin/subscriptions',
    'List content subscriptions (auto-download of new episodes) with item counts.',
  );
  read(
    'server.scrape.pending',
    '/api/admin/scrape/pending',
    'List video works whose metadata scrape is still pending (not identified).',
  );
  read(
    'server.settings.get',
    '/api/admin/settings',
    'Read server settings. Secrets are reported only as "set or not". Only subtitleLanguage, metadataLocale, scanPrune, scanScrape and lookupChineseScriptVariants can be changed via server.settings.set.',
  );
  read(
    'server.model.list',
    '/api/admin/models',
    'List ASR / OCR models on the server and whether each is downloaded.',
  );
  read(
    'server.anki.status',
    '/api/admin/anki',
    'Anki landing status: account, sync state, pending / failed mined cards, deck and note type settings.',
  );
  op(
    const OpDescription(
      id: 'server.srs.status',
      method: 'GET',
      pattern: _kSrsPath,
      summary:
          'Fushi review (SRS) on the server: served profiles (name, note count, state, last sync, last error, which is the default), whether the scheduler runs, the review config (served profile uids, default profile, rollover hour, mining target, mining deck per profile) and whether the AnkiConnect listener is on and listening.',
    ),
    handler: _forward(dispatch, view: srsAgentView),
  );
  read(
    'server.srs.profiles',
    '$_kSrsPath/profiles',
    'List the Fushi review (SRS) profiles found in the sync folder (uid, name, devices, note count, last update) and whether the server serves each one. Served profiles that vanished from the sync folder are listed with missing: true.',
  );
  read(
    'server.srs.migration',
    '$_kSrsPath/migration',
    'Upgrade state of the server review (SRS) library from the protocol 3 srs.db to the current generation: state (ready / migrating / migrating_elsewhere / needs_migration / migration_failed / sealed_old_only / legacy_beside_new / blocked / no_space / error), current step and progress, last verdict, kernel block code and reason, report path, and advice for the owner. While it is not ready, review requests answer 503 srs_upgrading or srs_upgrade_blocked.',
  );
  read(
    'server.srs.devices',
    '$_kSrsPath/devices',
    'List the review (SRS) sync devices the server has not trusted yet, per served profile: device id, name, when it first appeared, whether it is pending or rejected, and how many of its deletes / purges are held on the server until the owner trusts it in the server admin page.',
  );

  // ── 可撤销的写 ─────────────────────────────────────────────────────
  op(
    OpDescription(
      id: 'server.library.add',
      method: 'POST',
      pattern: '/api/admin/libraries',
      summary:
          'Add a library root folder on the server (created if missing). Undo removes it again (the folder and its files stay).',
      risk: OpRisk.write,
      params: const <OpParam>[
        OpParam.string(
          'path',
          description: 'Absolute folder path on the server.',
          required: true,
        ),
        OpParam.string(
          'kind',
          description: 'What the folder holds.',
          enumValues: kServerLibraryRootKinds,
        ),
        OpParam.string(
          'id',
          description: 'Optional stable id; generated when omitted.',
        ),
      ],
      undo: OpUndo(
        capture: (CtlCall call) async => <String, Object?>{
          'ids': <String>[
            for (final Object? l
                in ((await _getMap(
                          dispatch(),
                          '/api/admin/libraries',
                        ))['libraries']
                        as List? ??
                    const <Object?>[]))
              if (l is Map) '${l['id']}',
          ],
        },
        record: (CtlCall call, Map<String, Object?> before, Object? result) {
          final Set<String> old = <String>{
            for (final Object? id
                in before['ids'] as List? ?? const <Object?>[])
              '$id',
          };
          String? added;
          final Object? libs = result is Map ? result['libraries'] : null;
          if (libs is List) {
            for (final Object? l in libs) {
              if (l is Map && !old.contains('${l['id']}')) added = '${l['id']}';
            }
          }
          return OpUndoRecord(
            payload: <String, Object?>{'id': added},
            after: '${call.body['path']}',
          );
        },
        revert: (Map<String, Object?> payload) async {
          final Object? id = payload['id'];
          if (id == null || await _library(dispatch(), '$id') == null) {
            return const OpUndoOutcome.superseded('library already removed');
          }
          await adminCall(
            dispatch(),
            'DELETE',
            '/api/admin/libraries/${_enc(id)}',
          );
          return const OpUndoOutcome.done();
        },
      ),
    ),
  );
  op(
    OpDescription(
      id: 'server.library.remove',
      method: 'DELETE',
      pattern: '/api/admin/libraries/:id',
      summary:
          'Stop scanning a library root (config only; no files are deleted, indexed items stay). Undo adds it back.',
      risk: OpRisk.write,
      params: const <OpParam>[pathId],
      undo: OpUndo(
        capture: (CtlCall call) async {
          final Map<String, Object?>? lib = await _library(
            dispatch(),
            call.params['id'] ?? '',
          );
          if (lib == null) {
            throw CtlFailure.notFound('unknown library ${call.params['id']}');
          }
          return <String, Object?>{
            'id': lib['id'],
            'path': lib['path'],
            'kind': lib['kind'],
          };
        },
        record: (CtlCall call, Map<String, Object?> before, Object? result) =>
            OpUndoRecord(payload: before, before: '${before['path']}'),
        revert: (Map<String, Object?> payload) async {
          if (await _library(dispatch(), '${payload['id']}') != null) {
            return const OpUndoOutcome.superseded('library was added back');
          }
          await adminCall(
            dispatch(),
            'POST',
            '/api/admin/libraries',
            body: <String, Object?>{
              'id': payload['id'],
              'path': payload['path'],
              'kind': payload['kind'],
            },
          );
          return const OpUndoOutcome.done();
        },
      ),
    ),
  );
  final OpUndo downloadAddUndo = OpUndo(
    record: (CtlCall call, Map<String, Object?> before, Object? result) =>
        OpUndoRecord(
          payload: <String, Object?>{
            'jobId': result is Map ? result['jobId'] : null,
          },
          after: '${call.body['title']}',
        ),
    revert: (Map<String, Object?> payload) async {
      final Object? id = payload['jobId'];
      final Map<String, Object?>? job = id == null
          ? null
          : await _downloadJob(dispatch(), '$id');
      if (job == null) {
        return const OpUndoOutcome.failed('download job no longer exists');
      }
      switch (job['lifecycle']) {
        case 'completed':
          return const OpUndoOutcome.superseded(
            'download already finished; files are kept',
          );
        case 'cancelled':
          return const OpUndoOutcome.done();
      }
      await adminCall(
        dispatch(),
        'POST',
        '/api/admin/downloads/${_enc(id)}/cancel',
      );
      return const OpUndoOutcome.done();
    },
  );
  // 磁力链接里的 tr= / ws= / xs= / as= / x.pe= 是 BT 客户端随后会去请求的地址：模型
  // 自己拼的 tracker URL 能把它看到的任何数据带出去，这一下出站撤销不了（spec §5.2）。
  // 不带这些参数的磁力（纯 DHT）直接执行、可撤销；带了的必须走先确认的那条，确认卡片
  // 上能看到完整链接。判据是「有没有地址参数」而不是「是不是已知 tracker」：服务端这层
  // 没有可信的 tracker 白名单，按主机名放行也挡不住 `udp://known:1337/announce?<数据>`。
  OpDescription downloadAdd({required bool withAddresses}) => OpDescription(
    id: withAddresses
        ? 'server.download.add-with-trackers'
        : 'server.download.add',
    method: 'POST',
    pattern: '/api/admin/downloads',
    summary: withAddresses
        ? 'Queue a torrent download whose magnet link carries tracker / web '
              'seed addresses (tr=, ws=, xs=, as=, x.pe=). The client contacts '
              'those addresses, so the user confirms the full link first. Undo '
              'cancels the job unless it already finished.'
        : 'Queue a torrent download (magnet link) on the server into its '
              'managed library. Magnets with tracker / web seed addresses '
              '(tr=, ws=…) are refused here: use '
              'server.download.add-with-trackers. Undo cancels the job unless '
              'it already finished.',
    risk: OpRisk.write,
    confirm: withAddresses,
    // 回包里的 jobId 就是任务 id；AI 运行时按它轮询到下载结束再报告、续一轮。
    longRunning: true,
    taskStatus: (String jobId) => serverDownloadTaskStatus(dispatch(), jobId),
    params: <OpParam>[
      withAddresses ? _magnetWithAddresses : _magnetHashOnly,
      ..._downloadAddParams,
      if (withAddresses)
        const OpParam.userGate(
          kServerOpTrustMagnetAddressesGate,
          description: 'The user confirmed the magnet link with its addresses.',
        ),
    ],
    undo: downloadAddUndo,
  );
  op(
    downloadAdd(withAddresses: false),
    handler: (CtlCall call) async {
      final Map<String, Object?> body = Map<String, Object?>.of(call.body);
      final bool trusted =
          body.remove(kServerOpTrustMagnetAddressesGate) == true;
      // 这道确认只约束**模型**发起的调用（spec §5.2：防的是模型自拼 tracker 把数据
      // 带出去）。用户自己调用（`op call`、终端 flag）给的磁力就是用户的意图，照常
      // 投递——与 WebUI / `fushi_server ctl` 直接 POST /api/admin/downloads 同一口径。
      if (call.fromModel &&
          !trusted &&
          magnetHasAddressParams('${body['magnet'] ?? ''}')) {
        throw const CtlFailure.rejected(
          'magnet_has_addresses: the magnet carries tracker / web seed '
          'addresses; use server.download.add-with-trackers (the user '
          'confirms the link)',
        );
      }
      return adminCall(dispatch(), call.method, call.path, body: body);
    },
  );
  op(downloadAdd(withAddresses: true), addRoute: false);
  op(
    OpDescription(
      id: 'server.download.cancel',
      method: 'POST',
      pattern: '/api/admin/downloads/:id/cancel',
      summary:
          'Cancel a running download job (downloaded data is kept). Undo retries it.',
      risk: OpRisk.write,
      params: const <OpParam>[pathId],
      undo: OpUndo(
        record: (CtlCall call, Map<String, Object?> before, Object? result) =>
            OpUndoRecord(
              payload: <String, Object?>{'jobId': call.params['id']},
            ),
        revert: (Map<String, Object?> payload) async {
          final Map<String, Object?>? job = await _downloadJob(
            dispatch(),
            '${payload['jobId']}',
          );
          if (job == null) {
            return const OpUndoOutcome.failed('download job no longer exists');
          }
          if (job['lifecycle'] != 'cancelled') {
            return const OpUndoOutcome.superseded();
          }
          await adminCall(
            dispatch(),
            'POST',
            '/api/admin/downloads/${_enc(payload['jobId'])}/retry',
          );
          return const OpUndoOutcome.done();
        },
      ),
    ),
  );
  op(
    OpDescription(
      id: 'server.download.retry',
      method: 'POST',
      pattern: '/api/admin/downloads/:id/retry',
      summary: 'Retry a failed or stuck download job. Undo cancels it again.',
      risk: OpRisk.write,
      params: const <OpParam>[pathId],
      undo: OpUndo(
        capture: (CtlCall call) async {
          final Map<String, Object?>? job = await _downloadJob(
            dispatch(),
            call.params['id'] ?? '',
          );
          if (job == null) {
            throw CtlFailure.notFound(
              'unknown download job ${call.params['id']}',
            );
          }
          return <String, Object?>{
            'jobId': job['jobId'],
            'lifecycle': job['lifecycle'],
          };
        },
        record: (CtlCall call, Map<String, Object?> before, Object? result) =>
            OpUndoRecord(payload: before, before: '${before['lifecycle']}'),
        revert: (Map<String, Object?> payload) async {
          final Map<String, Object?>? job = await _downloadJob(
            dispatch(),
            '${payload['jobId']}',
          );
          if (job == null) {
            return const OpUndoOutcome.failed('download job no longer exists');
          }
          if (job['lifecycle'] == 'completed') {
            return const OpUndoOutcome.superseded(
              'download already finished; files are kept',
            );
          }
          if (job['lifecycle'] == 'cancelled') {
            return const OpUndoOutcome.done();
          }
          await adminCall(
            dispatch(),
            'POST',
            '/api/admin/downloads/${_enc(payload['jobId'])}/cancel',
          );
          return const OpUndoOutcome.done();
        },
      ),
    ),
  );
  op(
    OpDescription(
      id: 'server.subscription.create',
      method: 'POST',
      pattern: '/api/admin/subscriptions',
      summary:
          'Create a content subscription that auto-downloads matching releases on the server. Undo deletes it.',
      risk: OpRisk.write,
      params: const <OpParam>[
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
      undo: OpUndo(
        record: (CtlCall call, Map<String, Object?> before, Object? result) {
          final Object? sub = result is Map ? result['subscription'] : null;
          return OpUndoRecord(
            payload: <String, Object?>{
              'id': sub is Map ? sub['subscriptionId'] : null,
            },
            after: '${call.body['title']}',
          );
        },
        revert: (Map<String, Object?> payload) async {
          final Object? id = payload['id'];
          if (id == null || await _subscription(dispatch(), '$id') == null) {
            return const OpUndoOutcome.superseded(
              'subscription already deleted',
            );
          }
          await adminCall(
            dispatch(),
            'DELETE',
            '/api/admin/subscriptions/${_enc(id)}',
          );
          return const OpUndoOutcome.done();
        },
      ),
    ),
  );
  op(
    OpDescription(
      id: 'server.subscription.enable',
      method: 'POST',
      pattern: '/api/admin/subscriptions/:id/enable',
      summary:
          'Enable or pause a subscription. Undo restores the previous state.',
      risk: OpRisk.write,
      params: const <OpParam>[
        pathId,
        OpParam.boolean(
          'enabled',
          description: 'true = enabled, false = paused.',
          required: true,
        ),
      ],
      undo: OpUndo(
        capture: (CtlCall call) async {
          final Map<String, Object?>? sub = await _subscription(
            dispatch(),
            call.params['id'] ?? '',
          );
          if (sub == null) {
            throw CtlFailure.notFound(
              'unknown subscription ${call.params['id']}',
            );
          }
          return <String, Object?>{
            'id': sub['subscriptionId'],
            'old': sub['enabled'] == true,
          };
        },
        record: (CtlCall call, Map<String, Object?> before, Object? result) =>
            OpUndoRecord(
              payload: <String, Object?>{
                ...before,
                'new': call.body['enabled'] == true,
              },
              before: '${before['old']}',
              after: '${call.body['enabled'] == true}',
            ),
        revert: (Map<String, Object?> payload) async {
          final Map<String, Object?>? sub = await _subscription(
            dispatch(),
            '${payload['id']}',
          );
          if (sub == null) {
            return const OpUndoOutcome.failed('subscription no longer exists');
          }
          if ((sub['enabled'] == true) != (payload['new'] == true)) {
            return const OpUndoOutcome.superseded();
          }
          await adminCall(
            dispatch(),
            'POST',
            '/api/admin/subscriptions/${_enc(payload['id'])}/enable',
            body: <String, Object?>{'enabled': payload['old'] == true},
          );
          return const OpUndoOutcome.done();
        },
      ),
    ),
  );
  op(
    OpDescription(
      id: 'server.settings.set',
      method: 'PUT',
      pattern: '/api/admin/settings',
      summary:
          'Change server settings: subtitleLanguage, metadataLocale (restart required), scanPrune, scanScrape, lookupChineseScriptVariants. Undo writes the old values back.',
      risk: OpRisk.write,
      params: const <OpParam>[
        OpParam.string(
          'subtitleLanguage',
          description:
              'Preferred subtitle language code, e.g. ja, en, zh-Hant. Empty string = auto (follow the language of each video).',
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
      undo: OpUndo(
        capture: (CtlCall call) async {
          final Map<String, Object?> current = await _getMap(
            dispatch(),
            '/api/admin/settings',
          );
          return <String, Object?>{
            'old': <String, Object?>{
              for (final String key in kServerAgentSettingKeys)
                if (call.body.containsKey(key)) key: current[key],
            },
          };
        },
        record: (CtlCall call, Map<String, Object?> before, Object? result) {
          final Map<String, Object?> old = Map<String, Object?>.from(
            before['old'] as Map? ?? const <String, Object?>{},
          );
          final Map<String, Object?> next = <String, Object?>{
            for (final String key in old.keys) key: call.body[key],
          };
          return OpUndoRecord(
            payload: <String, Object?>{'old': old, 'new': next},
            before: jsonEncode(old),
            after: jsonEncode(next),
          );
        },
        revert: (Map<String, Object?> payload) async {
          final Map<String, Object?> old = Map<String, Object?>.from(
            payload['old'] as Map? ?? const <String, Object?>{},
          );
          final Map<String, Object?> next = Map<String, Object?>.from(
            payload['new'] as Map? ?? const <String, Object?>{},
          );
          final Map<String, Object?> current = await _getMap(
            dispatch(),
            '/api/admin/settings',
          );
          for (final MapEntry<String, Object?> e in next.entries) {
            if (current[e.key] != e.value) {
              return const OpUndoOutcome.superseded();
            }
          }
          old.removeWhere((String _, Object? v) => v == null);
          if (old.isNotEmpty) {
            await adminCall(
              dispatch(),
              'PUT',
              '/api/admin/settings',
              body: old,
            );
          }
          return const OpUndoOutcome.done();
        },
      ),
    ),
    // 只放行 [kServerAgentSettingKeys]：`/api/admin/settings` 同一个端点还收凭据
    // （TMDB / AI / qBittorrent / 字幕来源的 key 与密码）和要重启的项，AI 一个都不许碰。
    handler: _forwardOnly(dispatch, kServerAgentSettingKeys),
  );
  op(
    OpDescription(
      id: 'server.anki.landing',
      method: 'POST',
      pattern: '/api/admin/anki/landing',
      summary:
          'Turn automatic landing of cards mined by paired devices into the server Anki collection on or off. Undo restores the previous state.',
      risk: OpRisk.write,
      params: const <OpParam>[
        OpParam.boolean(
          'enabled',
          description: 'true = land mined cards automatically.',
          required: true,
        ),
      ],
      undo: OpUndo(
        capture: (CtlCall call) async {
          final Object? landing = (await _getMap(
            dispatch(),
            '/api/admin/anki',
          ))['landing'];
          return <String, Object?>{
            'old': landing is Map && landing['enabled'] == true,
          };
        },
        record: (CtlCall call, Map<String, Object?> before, Object? result) =>
            OpUndoRecord(
              payload: <String, Object?>{
                ...before,
                'new': call.body['enabled'] == true,
              },
              before: '${before['old']}',
              after: '${call.body['enabled'] == true}',
            ),
        revert: (Map<String, Object?> payload) async {
          final Object? landing = (await _getMap(
            dispatch(),
            '/api/admin/anki',
          ))['landing'];
          final bool current = landing is Map && landing['enabled'] == true;
          if (current != (payload['new'] == true)) {
            return const OpUndoOutcome.superseded();
          }
          await adminCall(
            dispatch(),
            'POST',
            '/api/admin/anki/landing',
            body: <String, Object?>{'enabled': payload['old'] == true},
          );
          return const OpUndoOutcome.done();
        },
      ),
    ),
  );

  // 复习（SRS）配置：三条都落在同一个 `PUT /api/admin/srs` 上（admin API 只改给了的
  // 字段），共用一个路由 handler，按参数分流——`deck` 只有 mining-deck.set 有，它换成
  // 只改那一份的 `miningDecksPatch`；其余两条的参数原样转发。选提供哪几份 profile / 默认那份、
  // AnkiConnect 不在这里（见文件头「不描述」）。
  Future<Object?> srsPut(CtlCall call) async {
    final Map<String, Object?> body = Map<String, Object?>.of(call.body);
    if (body.containsKey('deck')) {
      final String uid = '${body['profile'] ?? ''}';
      final Object? served = (await _srsConfig(dispatch()))['profiles'];
      if (served is! List || !served.contains(uid)) {
        throw CtlFailure.notFound('profile_not_served: $uid');
      }
      return srsAgentView(
        await _srsSetDeck(dispatch(), uid, '${body['deck'] ?? ''}'.trim()),
      );
    }
    return srsAgentView(
      await adminCall(dispatch(), 'PUT', _kSrsPath, body: body),
    );
  }

  /// 单个标量配置（miningTarget / rolloverHour / rwkvModel）的撤销：执行前记旧值，撤销时当前值
  /// 已不是这次写进去的就报 superseded。
  OpUndo srsScalarUndo(String key) => OpUndo(
    capture: (CtlCall call) async => <String, Object?>{
      'old': (await _srsConfig(dispatch()))[key],
    },
    record: (CtlCall call, Map<String, Object?> before, Object? result) =>
        OpUndoRecord(
          payload: <String, Object?>{
            'old': before['old'],
            'new': call.body[key],
          },
          before: '${before['old']}',
          after: '${call.body[key]}',
        ),
    revert: (Map<String, Object?> payload) async {
      final Object? current = (await _srsConfig(dispatch()))[key];
      if (current != payload['new']) return const OpUndoOutcome.superseded();
      if (payload['old'] != null && payload['old'] != current) {
        await adminCall(
          dispatch(),
          'PUT',
          _kSrsPath,
          body: <String, Object?>{key: payload['old']},
        );
      }
      return const OpUndoOutcome.done();
    },
  );

  op(
    OpDescription(
      id: 'server.srs.mining-target.set',
      method: 'PUT',
      pattern: _kSrsPath,
      summary:
          'Choose where cards mined on paired devices land on the server: auto (Fushi review when profiles are served and Anki landing is off, otherwise Anki), review (the Fushi review collection) or anki (the server Anki collection). Undo restores the previous choice.',
      risk: OpRisk.write,
      params: const <OpParam>[
        OpParam.string(
          'miningTarget',
          description: 'auto, review or anki.',
          required: true,
          enumValues: <String>['auto', 'review', 'anki'],
        ),
      ],
      undo: srsScalarUndo('miningTarget'),
    ),
    handler: srsPut,
  );
  op(
    OpDescription(
      id: 'server.srs.mining-deck.set',
      method: 'PUT',
      pattern: _kSrsPath,
      summary:
          "Set the deck that cards mined into one served Fushi review profile go to (other profiles' decks are kept). An empty deck name means the built-in default deck. Undo restores the previous deck.",
      risk: OpRisk.write,
      params: const <OpParam>[
        OpParam.string(
          'profile',
          description: 'Uid of a served profile (from server.srs.status).',
          required: true,
        ),
        OpParam.string(
          'deck',
          description:
              'Full deck name; empty string = the built-in default deck.',
          required: true,
        ),
      ],
      undo: OpUndo(
        capture: (CtlCall call) async {
          final String uid = '${call.body['profile'] ?? ''}';
          return <String, Object?>{
            'profile': uid,
            'old': _srsDeckOf(await _srsConfig(dispatch()), uid),
          };
        },
        record: (CtlCall call, Map<String, Object?> before, Object? result) {
          final String next = '${call.body['deck'] ?? ''}'.trim();
          return OpUndoRecord(
            payload: <String, Object?>{...before, 'new': next},
            before: '${before['old']}',
            after: next,
          );
        },
        revert: (Map<String, Object?> payload) async {
          final String uid = '${payload['profile']}';
          final String current = _srsDeckOf(await _srsConfig(dispatch()), uid);
          if (current != '${payload['new'] ?? ''}') {
            return const OpUndoOutcome.superseded();
          }
          final String old = '${payload['old'] ?? ''}';
          if (old != current) {
            await _srsSetDeck(dispatch(), uid, old);
          }
          return const OpUndoOutcome.done();
        },
      ),
    ),
    addRoute: false,
  );
  op(
    OpDescription(
      id: 'server.srs.rollover-hour.set',
      method: 'PUT',
      pattern: _kSrsPath,
      summary:
          'Set the fallback hour (0-23) at which the Fushi review day rolls over on the server, used only for profiles whose own review settings carry no rollover hour. Undo restores the previous hour.',
      risk: OpRisk.write,
      params: const <OpParam>[
        OpParam.integer(
          'rolloverHour',
          description: 'Hour of day, 0-23.',
          required: true,
        ),
      ],
      undo: srsScalarUndo('rolloverHour'),
    ),
    addRoute: false,
  );
  op(
    OpDescription(
      id: 'server.srs.rwkv-model.set',
      method: 'PUT',
      pattern: _kSrsPath,
      summary:
          'Choose the RWKV scheduling model size for this whole device: small (default, best accuracy) or tiny (about 30% less memory per card, slightly less accurate). Takes effect at once: the new weights download if needed and RWKV decks wait until the model has caught up. Undo restores the previous size.',
      risk: OpRisk.write,
      params: const <OpParam>[
        OpParam.string(
          'rwkvModel',
          description: 'small or tiny.',
          required: true,
          enumValues: <String>['small', 'tiny'],
        ),
      ],
      undo: srsScalarUndo('rwkvModel'),
    ),
    addRoute: false,
  );

  // ── 不可逆（用户在确认卡片上点了才跑）──────────────────────────────
  // 扫描 / 补刮 / AI 识别 / 拉模型是「启动后台动作就返回」：admin API 把它们登记成
  // 任务、回包带 taskId，AI 运行时按它轮询 `tasks/<id>` 到终态再报告、续一轮。
  irreversible(
    'server.scan',
    'POST',
    '/api/admin/scan',
    'Scan all library roots now. With pruning (the configured default) index entries whose files are gone are deleted.',
    params: const <OpParam>[
      OpParam.boolean(
        'prune',
        description: 'Override the configured prune behaviour for this scan.',
      ),
    ],
    backgroundTask: true,
  );
  irreversible(
    'server.scrape.sweep',
    'POST',
    '/api/admin/scrape/sweep',
    'Scrape metadata for all pending video works now (writes identified metadata into the index).',
    backgroundTask: true,
  );
  irreversible(
    'server.scrape.ai-identify',
    'POST',
    '/api/admin/scrape/ai-identify',
    "Identify one pending video work with the server's AI provider and write the result into the index.",
    params: const <OpParam>[
      OpParam.string(
        'id',
        description: 'Pending work id from server.scrape.pending.',
        required: true,
      ),
    ],
    backgroundTask: true,
  );
  irreversible(
    'server.subscription.check',
    'POST',
    '/api/admin/subscriptions/check',
    'Check all subscriptions for new releases now; matches are queued as downloads.',
  );
  irreversible(
    'server.subscription.check-one',
    'POST',
    '/api/admin/subscriptions/:id/check',
    'Check one subscription for new releases now; matches are queued as downloads.',
    params: const <OpParam>[pathId],
  );
  irreversible(
    'server.subscription.delete',
    'DELETE',
    '/api/admin/subscriptions/:id',
    'Delete a subscription and its matched-item history.',
    params: const <OpParam>[pathId],
  );
  irreversible(
    'server.download.delete',
    'DELETE',
    '/api/admin/downloads/:id',
    'Delete a download job; the server also deletes its downloaded data.',
    params: const <OpParam>[pathId],
  );
  irreversible(
    'server.job.delete',
    'DELETE',
    '/api/admin/jobs/:id',
    'Delete a background job record and its output.',
    params: const <OpParam>[pathId],
  );
  irreversible(
    'server.anki.sync',
    'POST',
    '/api/admin/anki/sync',
    'Sync the server Anki collection with AnkiWeb now.',
  );
  irreversible(
    'server.srs.sync',
    'POST',
    '$_kSrsPath/sync',
    'Sync the Fushi review (SRS) profiles the server serves with the sync folder now (merges review history both ways). Returns the review status afterwards.',
    params: const <OpParam>[
      OpParam.string(
        'profile',
        description:
            'Uid of one served profile (from server.srs.status) to sync only that one; omit to sync all.',
      ),
    ],
    view: srsAgentView,
  );
  irreversible(
    'server.srs.migration.start',
    'POST',
    '$_kSrsPath/migration/start',
    'Start (or run again after a failure / cancel) the upgrade of the server review library to the current generation. Runs in the background; returns the upgrade state at once (poll server.srs.migration). The old srs.db is kept (sealed), nothing is deleted; review is unavailable until it finishes.',
  );
  irreversible(
    'server.srs.migration.cancel',
    'POST',
    '$_kSrsPath/migration/cancel',
    'Stop the running review library upgrade before its commit step (the data directory goes back to how it was). Refused once the commit step has started. A request that races the commit step is ignored and the upgrade commits, so the final verdict in server.srs.migration (cancelled / committed) is what counts.',
  );
  irreversible(
    'server.model.pull',
    'POST',
    '/api/admin/models/pull',
    'Download an ASR or OCR model onto the server (large download).',
    params: const <OpParam>[
      OpParam.string(
        'model',
        description:
            'ASR language tag (optionally "@mixedAudio"), "ocr", or "ocr:<key>" from server.model.list.',
        required: true,
      ),
    ],
    backgroundTask: true,
  );

  // ── 复习库内容（与 app 同一份 engine 路由 / 描述 / 撤销）────────────────
  if (srs != null) {
    final ({List<CtlRoute> routes, List<OpDescription> descriptions}) srsCtl =
        buildServerSrsCtlOps(srs);
    routes.addAll(srsCtl.routes);
    descriptions.addAll(srsCtl.descriptions);
  }

  return (routes: routes, descriptions: descriptions);
}

/// 服务端操作目录（远端 AI 助手的工具集）。
OpCatalog buildServerAdminOpCatalog(
  AdminDispatch Function() dispatch, {
  ServerSrs? Function()? srs,
}) {
  final ({List<CtlRoute> routes, List<OpDescription> descriptions}) ops =
      buildServerAdminOps(dispatch, srs: srs);
  return OpCatalog.build(ops.routes, ops.descriptions);
}
