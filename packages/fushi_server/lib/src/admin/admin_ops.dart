/// 服务端自己的操作目录（spec `docs/specs/2026-10-26-ai-operations-agent-design.md`
/// §6.5 / D8）：`/api/admin/*` 里给远端 AI 助手当工具集的那一部分（手机把「下载执行
/// 设备」设成服务端时）。
///
/// - **声明只写一次**：每条操作的声明是 admin_endpoints.dart 里的 [ServerOps] 常量，
///   admin API 的路由表引用的是同一个对象。这里只把它 [OpSpec.bind] 成 [FushiOp]：
///   实现 = 按端点声明进程内调 admin 路由表里的同一个处理器（[AdminInvoke]，与 WebUI /
///   `fushi_server ctl` 走同一个方法），不拼假的 shelf 请求、不再写一遍路径。
/// - 模型给的参数先经 [OpArgs.parse] 按声明全部校验、转换，交给端点的只有**声明过**
///   的参数（[OpArgs.declaredValues]）——收窄视图（如 `server.settings.set` 只许改
///   [kServerAgentSettingKeys]）的边界就是它的参数表，没有另一份白名单。
/// - 规则同 app 侧护轮：非 read 操作要么声明 [OpUndo]（执行前抓快照、按载荷撤销，
///   执行后又被手动改过就报 superseded 不覆盖），要么标成 [OpRisk.irreversible] 且带
///   表态参数 `confirm`——它由 AI 运行时只在用户点了确认卡片后注入，缺它由
///   [FushiOp.run] 按 [OpGateRule] 在调实现之前拒绝（422 `confirmation_required`）。
/// - **不进目录**的（远端 AI 不该碰）在 [AdminEndpoints] 里声明成
///   `exposeToAgent: false`：配对 / 撤销对端（安全边界，peer 不该经 AI 拿到管理员
///   能力）、AnkiWeb 登录登出与资源索引器 / AI 提供商 / qBittorrent 等带凭据的设置、
///   监听地址 / 端口 / TLS 这类要重启的设置、上传、互联代调、配置方案寄存、日志（可能
///   含路径与令牌片段）。不追求与 app 的操作一一对应。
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
import 'package:fushi_server/src/admin/admin_endpoints.dart';
import 'package:fushi_server/src/admin/admin_srs_ctl.dart';
import 'package:fushi_server/src/admin/admin_tasks.dart';
import 'package:fushi_server/src/admin/admin_wire.dart';
import 'package:fushi_server/src/server_srs.dart';

export 'package:fushi_server/src/admin/admin_endpoints.dart'
    show
        ServerOps,
        kMagnetAddressParams,
        kServerAgentSettingKeys,
        kServerOpConfirmGate,
        kServerOpTrustMagnetAddressesGate,
        magnetHasAddressParams;
export 'package:fushi_server/src/admin/admin_wire.dart' show AdminInvoke;

Future<Map<String, Object?>> _getMap(
  AdminInvoke invoke,
  OpSpec endpoint, {
  Map<String, String> pathArgs = const <String, String>{},
}) async {
  final Object? result = await invoke(endpoint, pathArgs: pathArgs);
  return result is Map
      ? Map<String, Object?>.from(result)
      : <String, Object?>{};
}

Future<Map<String, Object?>?> _downloadJob(
  AdminInvoke invoke,
  String id,
) async {
  final Object? jobs = (await _getMap(invoke, ServerOps.downloadList))['jobs'];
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
  AdminInvoke invoke,
  String jobId,
) async {
  final Map<String, Object?>? job = await _downloadJob(invoke, jobId);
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
  AdminInvoke invoke,
  String taskId,
) async {
  final Map<String, Object?> task = await _getMap(
    invoke,
    ServerOps.taskGet,
    pathArgs: <String, String>{ServerTaskOps.id.name: taskId},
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
  AdminInvoke invoke,
  String id,
) async {
  final Object? subs = (await _getMap(
    invoke,
    ServerOps.subscriptionList,
  ))['subscriptions'];
  if (subs is! List) return null;
  for (final Object? s in subs) {
    if (s is Map && s['subscriptionId'] == id) {
      return Map<String, Object?>.from(s);
    }
  }
  return null;
}

Future<Map<String, Object?>?> _library(AdminInvoke invoke, String id) async {
  final Object? libs = (await _getMap(
    invoke,
    ServerOps.libraryList,
  ))['libraries'];
  if (libs is! List) return null;
  for (final Object? l in libs) {
    if (l is Map && l['id'] == id) return Map<String, Object?>.from(l);
  }
  return null;
}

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
Future<Map<String, Object?>> _srsConfig(AdminInvoke invoke) async {
  final Object? config = (await _getMap(invoke, ServerOps.srsStatus))['config'];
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
Future<Object?> _srsSetDeck(AdminInvoke invoke, String uid, String deck) =>
    invoke(
      AdminEndpoints.srsPut,
      body: <String, Object?>{
        'miningDecksPatch': <String, Object?>{uid: deck},
      },
    );

OpParam _paramOf(OpSpec spec, String name) =>
    spec.params.firstWhere((OpParam p) => p.name == name);

/// `server.srs.mining-deck.set` 的两个参数（声明里的同一个对象）。
final OpParam _srsDeckProfile = _paramOf(ServerOps.srsMiningDeckSet, 'profile');
final OpParam _srsDeck = _paramOf(ServerOps.srsMiningDeckSet, 'deck');

/// 不可逆操作没带 `confirm`（用户没点确认卡片）时的拒绝。
CtlFailure _confirmationRequired() =>
    const CtlFailure.rejected('confirmation_required');

/// 服务端操作目录里走 admin 端点的操作（[ServerOps] 逐条 [OpSpec.bind]）。[invoke] 现取
/// 进程内调 admin 端点的入口（生产是 `AdminApi.invoke`）。
List<FushiOp> buildServerAdminOps(AdminInvoke Function() invoke) {
  final List<FushiOp> ops = <FushiOp>[];

  // [endpoint]：这条操作落在哪条 admin 端点上；缺省 = 声明本身就是那条端点。给了别的
  // 端点 = 这是它的收窄视图：参数表必须是端点所声明参数的一个子集，下面当场核对
  // （声明了端点不认的键会被端点悄悄忽略——组目录时就抛，不留到运行时）。
  // [view]：回给模型之前把结果收窄（如 [srsAgentView]）。
  // [handler]：实现不是「把声明过的参数原样交给端点」时自己写。
  // 不可逆操作的 `confirm` 表态参数、后台任务的状态读数按声明自动接上。
  void expose(
    OpSpec spec, {
    OpSpec? endpoint,
    OpUndo? undo,
    Object? Function(Object? result)? view,
    OpHandler? handler,
    Future<OpTaskStatus> Function(String taskId)? taskStatus,
    Map<OpParam, OpGateRule> gates = const <OpParam, OpGateRule>{},
  }) {
    final OpSpec target = endpoint ?? spec;
    if (endpoint != null && handler == null) {
      final Set<String> accepted = <String>{
        for (final OpParam p in endpoint.params) p.name,
      };
      final List<String> unknown = <String>[
        for (final OpParam p in spec.params)
          if (!p.userGate && !accepted.contains(p.name)) p.name,
      ];
      if (unknown.isNotEmpty) {
        throw ArgumentError(
          '${spec.id}：收窄视图的参数 ${unknown.join(' / ')} 不在端点 '
          '${endpoint.id} 声明的参数里',
        );
      }
    }
    ops.add(
      spec.bind(
        handler:
            handler ??
            (OpArgs args) async {
              final Object? result = await invoke()(
                target,
                pathArgs: args.params,
                body: args.declaredValues,
              );
              return view == null ? result : view(result);
            },
        undo: undo,
        taskStatus:
            taskStatus ??
            (spec.longRunning
                ? (String taskId) => serverAdminTaskStatus(invoke(), taskId)
                : null),
        gates: <OpParam, OpGateRule>{
          for (final OpParam p in spec.params)
            if (identical(p, serverOpConfirmParam))
              p: OpGateRule(refusal: _confirmationRequired),
          ...gates,
        },
      ),
    );
  }

  // ── 只读 ───────────────────────────────────────────────────────────
  expose(ServerOps.taskGet);
  expose(ServerOps.status);
  expose(ServerOps.storageUsage);
  expose(ServerOps.libraryList);
  expose(ServerOps.jobList);
  expose(ServerOps.downloadList);
  expose(ServerOps.downloadSubtitles);
  expose(ServerOps.subscriptionList);
  expose(ServerOps.scrapePending);
  expose(ServerOps.settingsGet);
  expose(ServerOps.modelList);
  expose(ServerOps.ankiStatus);
  expose(ServerOps.srsStatus, view: srsAgentView);
  expose(ServerOps.srsProfiles);
  expose(ServerOps.srsMigration);
  expose(ServerOps.srsDevices);

  // ── 可撤销的写 ─────────────────────────────────────────────────────
  expose(
    ServerOps.libraryAdd,
    undo: OpUndo(
      capture: (OpArgs call) async => <String, Object?>{
        'ids': <String>[
          for (final Object? l
              in ((await _getMap(invoke(), ServerOps.libraryList))['libraries']
                      as List? ??
                  const <Object?>[]))
            if (l is Map) '${l['id']}',
        ],
      },
      record: (OpArgs call, Map<String, Object?> before, Object? result) {
        final Set<String> old = <String>{
          for (final Object? id in before['ids'] as List? ?? const <Object?>[])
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
          after: '${call.declaredValues['path']}',
        );
      },
      revert: (Map<String, Object?> payload) async {
        final Object? id = payload['id'];
        if (id == null || await _library(invoke(), '$id') == null) {
          return const OpUndoOutcome.superseded('library already removed');
        }
        await invoke()(
          ServerOps.libraryRemove,
          pathArgs: <String, String>{'id': '$id'},
        );
        return const OpUndoOutcome.done();
      },
    ),
  );
  expose(
    ServerOps.libraryRemove,
    undo: OpUndo(
      capture: (OpArgs call) async {
        final Map<String, Object?>? lib = await _library(
          invoke(),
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
      record: (OpArgs call, Map<String, Object?> before, Object? result) =>
          OpUndoRecord(payload: before, before: '${before['path']}'),
      revert: (Map<String, Object?> payload) async {
        if (await _library(invoke(), '${payload['id']}') != null) {
          return const OpUndoOutcome.superseded('library was added back');
        }
        await invoke()(
          ServerOps.libraryAdd,
          body: <String, Object?>{
            'id': payload['id'],
            'path': payload['path'],
            'kind': payload['kind'],
          },
        );
        return const OpUndoOutcome.done();
      },
    ),
  );
  final OpUndo downloadAddUndo = OpUndo(
    record: (OpArgs call, Map<String, Object?> before, Object? result) =>
        OpUndoRecord(
          payload: <String, Object?>{
            'jobId': result is Map ? result['jobId'] : null,
          },
          after: '${call.declaredValues['title']}',
        ),
    revert: (Map<String, Object?> payload) async {
      final Object? id = payload['jobId'];
      final Map<String, Object?>? job = id == null
          ? null
          : await _downloadJob(invoke(), '$id');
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
      await invoke()(
        ServerOps.downloadCancel,
        pathArgs: <String, String>{'id': '$id'},
      );
      return const OpUndoOutcome.done();
    },
  );
  // 「模型发起的只收不带地址参数的磁力」写在参数声明上（magnetWithoutAddressesForModel），
  // 这里没有特例分支。
  expose(
    ServerOps.downloadAdd,
    undo: downloadAddUndo,
    taskStatus: (String jobId) => serverDownloadTaskStatus(invoke(), jobId),
  );
  // 同一条端点的收窄视图：磁力带地址，用户在确认卡片上看过完整链接才投递。这道表态
  // 只约束模型，且只在链接真的带地址时才需要。
  expose(
    ServerOps.downloadAddWithTrackers,
    endpoint: ServerOps.downloadAdd,
    undo: downloadAddUndo,
    taskStatus: (String jobId) => serverDownloadTaskStatus(invoke(), jobId),
    gates: <OpParam, OpGateRule>{
      serverOpTrustMagnetAddressesParam: OpGateRule(
        modelOnly: true,
        neededFor: (OpArgs args) => magnetHasAddressParams(
          args.rawText(serverOpMagnetWithAddressesParam) ?? '',
        ),
        refusal: () => magnetWithoutAddressesForModel('magnet:?tr=')!,
      ),
    },
  );
  expose(
    ServerOps.downloadCancel,
    undo: OpUndo(
      record: (OpArgs call, Map<String, Object?> before, Object? result) =>
          OpUndoRecord(payload: <String, Object?>{'jobId': call.params['id']}),
      revert: (Map<String, Object?> payload) async {
        final Map<String, Object?>? job = await _downloadJob(
          invoke(),
          '${payload['jobId']}',
        );
        if (job == null) {
          return const OpUndoOutcome.failed('download job no longer exists');
        }
        if (job['lifecycle'] != 'cancelled') {
          return const OpUndoOutcome.superseded();
        }
        await invoke()(
          ServerOps.downloadRetry,
          pathArgs: <String, String>{'id': '${payload['jobId']}'},
        );
        return const OpUndoOutcome.done();
      },
    ),
  );
  expose(
    ServerOps.downloadRetry,
    undo: OpUndo(
      capture: (OpArgs call) async {
        final Map<String, Object?>? job = await _downloadJob(
          invoke(),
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
      record: (OpArgs call, Map<String, Object?> before, Object? result) =>
          OpUndoRecord(payload: before, before: '${before['lifecycle']}'),
      revert: (Map<String, Object?> payload) async {
        final Map<String, Object?>? job = await _downloadJob(
          invoke(),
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
        await invoke()(
          ServerOps.downloadCancel,
          pathArgs: <String, String>{'id': '${payload['jobId']}'},
        );
        return const OpUndoOutcome.done();
      },
    ),
  );
  expose(
    ServerOps.subscriptionCreate,
    undo: OpUndo(
      record: (OpArgs call, Map<String, Object?> before, Object? result) {
        final Object? sub = result is Map ? result['subscription'] : null;
        return OpUndoRecord(
          payload: <String, Object?>{
            'id': sub is Map ? sub['subscriptionId'] : null,
          },
          after: '${call.declaredValues['title']}',
        );
      },
      revert: (Map<String, Object?> payload) async {
        final Object? id = payload['id'];
        if (id == null || await _subscription(invoke(), '$id') == null) {
          return const OpUndoOutcome.superseded('subscription already deleted');
        }
        await invoke()(
          ServerOps.subscriptionDelete,
          pathArgs: <String, String>{'id': '$id'},
        );
        return const OpUndoOutcome.done();
      },
    ),
  );
  expose(
    ServerOps.subscriptionEnable,
    undo: OpUndo(
      capture: (OpArgs call) async {
        final Map<String, Object?>? sub = await _subscription(
          invoke(),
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
      record: (OpArgs call, Map<String, Object?> before, Object? result) =>
          OpUndoRecord(
            payload: <String, Object?>{
              ...before,
              'new': call.declaredValues['enabled'] == true,
            },
            before: '${before['old']}',
            after: '${call.declaredValues['enabled'] == true}',
          ),
      revert: (Map<String, Object?> payload) async {
        final Map<String, Object?>? sub = await _subscription(
          invoke(),
          '${payload['id']}',
        );
        if (sub == null) {
          return const OpUndoOutcome.failed('subscription no longer exists');
        }
        if ((sub['enabled'] == true) != (payload['new'] == true)) {
          return const OpUndoOutcome.superseded();
        }
        await invoke()(
          ServerOps.subscriptionEnable,
          pathArgs: <String, String>{'id': '${payload['id']}'},
          body: <String, Object?>{'enabled': payload['old'] == true},
        );
        return const OpUndoOutcome.done();
      },
    ),
  );
  expose(
    ServerOps.settingsSet,
    undo: OpUndo(
      capture: (OpArgs call) async {
        final Map<String, Object?> current = await _getMap(
          invoke(),
          ServerOps.settingsGet,
        );
        return <String, Object?>{
          'old': <String, Object?>{
            for (final String key in kServerAgentSettingKeys)
              if (call.declaredValues.containsKey(key)) key: current[key],
          },
        };
      },
      record: (OpArgs call, Map<String, Object?> before, Object? result) {
        final Map<String, Object?> old = Map<String, Object?>.from(
          before['old'] as Map? ?? const <String, Object?>{},
        );
        final Map<String, Object?> next = <String, Object?>{
          for (final String key in old.keys) key: call.declaredValues[key],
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
          invoke(),
          ServerOps.settingsGet,
        );
        for (final MapEntry<String, Object?> e in next.entries) {
          if (current[e.key] != e.value) {
            return const OpUndoOutcome.superseded();
          }
        }
        old.removeWhere((String _, Object? v) => v == null);
        if (old.isNotEmpty) {
          await invoke()(AdminEndpoints.settingsPut, body: old);
        }
        return const OpUndoOutcome.done();
      },
    ),
    endpoint: AdminEndpoints.settingsPut,
  );
  expose(
    ServerOps.ankiLanding,
    undo: OpUndo(
      capture: (OpArgs call) async {
        final Object? landing = (await _getMap(
          invoke(),
          ServerOps.ankiStatus,
        ))['landing'];
        return <String, Object?>{
          'old': landing is Map && landing['enabled'] == true,
        };
      },
      record: (OpArgs call, Map<String, Object?> before, Object? result) =>
          OpUndoRecord(
            payload: <String, Object?>{
              ...before,
              'new': call.declaredValues['enabled'] == true,
            },
            before: '${before['old']}',
            after: '${call.declaredValues['enabled'] == true}',
          ),
      revert: (Map<String, Object?> payload) async {
        final Object? landing = (await _getMap(
          invoke(),
          ServerOps.ankiStatus,
        ))['landing'];
        final bool current = landing is Map && landing['enabled'] == true;
        if (current != (payload['new'] == true)) {
          return const OpUndoOutcome.superseded();
        }
        await invoke()(
          ServerOps.ankiLanding,
          body: <String, Object?>{'enabled': payload['old'] == true},
        );
        return const OpUndoOutcome.done();
      },
    ),
  );

  // 复习（SRS）配置：四条都是 `PUT /api/admin/srs`（admin API 只改给了的字段）的收窄
  // 视图，各自只交自己声明的那一项。选提供哪几份 profile / 默认那份、AnkiConnect 不在
  // 这里（见文件头「不描述」）。

  /// 单个标量配置（miningTarget / rolloverHour / rwkvModel）的撤销：执行前记旧值，撤销时当前值
  /// 已不是这次写进去的就报 superseded。
  OpUndo srsScalarUndo(String key) => OpUndo(
    capture: (OpArgs call) async => <String, Object?>{
      'old': (await _srsConfig(invoke()))[key],
    },
    record: (OpArgs call, Map<String, Object?> before, Object? result) =>
        OpUndoRecord(
          payload: <String, Object?>{
            'old': before['old'],
            'new': call.declaredValues[key],
          },
          before: '${before['old']}',
          after: '${call.declaredValues[key]}',
        ),
    revert: (Map<String, Object?> payload) async {
      final Object? current = (await _srsConfig(invoke()))[key];
      if (current != payload['new']) return const OpUndoOutcome.superseded();
      if (payload['old'] != null && payload['old'] != current) {
        await invoke()(
          AdminEndpoints.srsPut,
          body: <String, Object?>{key: payload['old']},
        );
      }
      return const OpUndoOutcome.done();
    },
  );

  expose(
    ServerOps.srsMiningTargetSet,
    endpoint: AdminEndpoints.srsPut,
    undo: srsScalarUndo('miningTarget'),
    view: srsAgentView,
  );
  expose(
    ServerOps.srsMiningDeckSet,
    undo: OpUndo(
      capture: (OpArgs call) async {
        final String uid = '${call.declaredValues['profile'] ?? ''}';
        return <String, Object?>{
          'profile': uid,
          'old': _srsDeckOf(await _srsConfig(invoke()), uid),
        };
      },
      record: (OpArgs call, Map<String, Object?> before, Object? result) {
        final String next = '${call.declaredValues['deck'] ?? ''}'.trim();
        return OpUndoRecord(
          payload: <String, Object?>{...before, 'new': next},
          before: '${before['old']}',
          after: next,
        );
      },
      revert: (Map<String, Object?> payload) async {
        final String uid = '${payload['profile']}';
        final String current = _srsDeckOf(await _srsConfig(invoke()), uid);
        if (current != '${payload['new'] ?? ''}') {
          return const OpUndoOutcome.superseded();
        }
        final String old = '${payload['old'] ?? ''}';
        if (old != current) {
          await _srsSetDeck(invoke(), uid, old);
        }
        return const OpUndoOutcome.done();
      },
    ),
    handler: (OpArgs args) async {
      final String uid = args.requiredText(_srsDeckProfile);
      final Object? served = (await _srsConfig(invoke()))['profiles'];
      if (served is! List || !served.contains(uid)) {
        throw CtlFailure.notFound('profile_not_served: $uid');
      }
      return srsAgentView(
        await _srsSetDeck(invoke(), uid, (args.rawText(_srsDeck) ?? '').trim()),
      );
    },
  );
  expose(
    ServerOps.srsRolloverHourSet,
    endpoint: AdminEndpoints.srsPut,
    undo: srsScalarUndo('rolloverHour'),
    view: srsAgentView,
  );
  expose(
    ServerOps.srsRwkvModelSet,
    endpoint: AdminEndpoints.srsPut,
    undo: srsScalarUndo('rwkvModel'),
    view: srsAgentView,
  );

  // ── 不可逆（用户在确认卡片上点了才跑）──────────────────────────────
  // 扫描 / 补刮 / AI 识别 / 拉模型是「启动后台动作就返回」：admin API 把它们登记成
  // 任务、回包带 taskId，AI 运行时按它轮询 `tasks/<id>` 到终态再报告、续一轮。
  expose(ServerOps.scan);
  expose(ServerOps.scrapeSweep);
  expose(ServerOps.scrapeAiIdentify);
  expose(ServerOps.subscriptionCheck);
  expose(ServerOps.subscriptionCheckOne);
  expose(ServerOps.subscriptionDelete);
  expose(ServerOps.downloadDelete);
  expose(ServerOps.jobDelete);
  expose(ServerOps.ankiSync);
  expose(ServerOps.srsSync, view: srsAgentView);
  expose(ServerOps.srsMigrationStart);
  expose(ServerOps.srsMigrationCancel);
  expose(ServerOps.modelPull);

  return ops;
}

/// 服务端操作目录（远端 AI 助手的工具集）。[srs]：现取复习库，给了才带复习库内容的
/// 操作（与 app 同一份 engine 路由 / 描述 / 撤销，见 admin_srs_ctl.dart）。
OpCatalog buildServerAdminOpCatalog(
  AdminInvoke Function() invoke, {
  ServerSrs? Function()? srs,
}) {
  final List<FushiOp> ops = buildServerAdminOps(invoke);
  if (srs == null) return OpCatalog(ops);
  final ({List<CtlRoute> routes, List<OpDescription> descriptions}) srsCtl =
      buildServerSrsCtlOps(srs);
  return OpCatalog.build(srsCtl.routes, srsCtl.descriptions, extra: ops);
}
