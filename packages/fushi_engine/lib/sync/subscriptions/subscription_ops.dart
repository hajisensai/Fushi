/// 视频下载订阅的操作实现（架构重构 C3「跨宿主能力只写一份」）：app 控制通道、服务端
/// admin、互联 host 三个宿主挂的是这同一份实现。
///
/// 声明（id、路径、参数、风险）在 `packages/fushi_cli/lib/src/ops/specs/subscription_ops.dart`
/// （[SubscriptionOps]），这里按声明 `bind` 实现与撤销，得到 [FushiOp]；宿主只注入订阅门面
/// （[HostSubscriptionHost]，服务端与 app 都是 `PipelineSubscriptionHost`）与自己的模块门
/// （[SubscriptionOpHost]），路由由 [FushiOp.route] 派生：
///
/// - app：`fushi/lib/src/ops/ctl_download_subscription_routes.dart` 挂在控制通道与 AI 助手上；
/// - 服务端：`packages/fushi_server/lib/src/admin/admin_api.dart` 登记进 admin 路由表，
///   服务端 AI 助手的操作目录（`admin_ops.dart`）带同一批操作；
/// - 互联 host：`host_subscription_module.dart` 挂在 `/api/subscriptions` 下（只挂
///   [SubscriptionOpMount.interconnect] 声明的那几条）。
///
/// 三个面同一套语义（以前各写一份时分叉过：服务端 enable 缺参静默停用、互联拒 `..` 而
/// 新建入口不拒、回包各一个形状）：
/// - 参数按声明在进实现之前校验完（[OpArgs.parse]）；订阅 id 一律过
///   [validateHostSubscriptionId]（路径参数与新建时客户端给的 id 同一条判据）；
/// - 回包取三家的并集，只增不减：列表 = 能力位 + 来源下拉 + 订阅行（行 = 互联 wire +
///   目标库 / 版本规则 / 来源显示名）；新建 `{ok, subscription}`；启停 / 编辑 = `ok` + 整行；
///   删除 `{ok, subscriptionId}`；检查 `{ok}`；
/// - 错误统一成 [CtlFailure]（状态码 + 短码 + 消息），各宿主按自己的错误体编码：host 的
///   拒绝原样带 `reason`（`unsupported` / `disabled` / `not_found` / `provider_unavailable`），
///   参数错误 400 `bad_request`，没有订阅能力 400 `unsupported`（沿用服务端既有的状态码与
///   文案），后端要用户处理 409
///   `action_required`；
/// - 不可逆操作（检查、删除）的表态只约束模型发起的调用：人手调用由各自的界面确认
///   （WebUI / 手机端的确认框）；例外是 app 控制通道上的删除
///   （[SubscriptionOpMount.deleteConfirmsEveryCaller]）：直连脚本没有确认界面，一直
///   要求显式 `confirm`（CLI `--yes`）。
library;

import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart'
    show VideoDownloadSubscriptionItemRow, VideoDownloadSubscriptionRow;
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart'
    show VideoDownloadPipelineActionRequired;
import 'package:fushi_engine/media/video/download/video_download_subscription_filter.dart';
import 'package:fushi_engine/media/video/download/video_download_subscription_service.dart'
    show kVideoSubscriptionTitleExcludeKey, kVideoSubscriptionTitleIncludeKey;
import 'package:fushi_engine/sync/subscriptions/host_subscription_host.dart';

/// 宿主注入的依赖。
class SubscriptionOpHost {
  const SubscriptionOpHost({required this.host, this.availability});

  /// 现取订阅门面；null = 这台机器此刻没有订阅能力（列表回 `supported: false`，其余
  /// 400 `unsupported`）。
  final HostSubscriptionHost? Function() host;

  /// 宿主的模块门（app：下载中心）；null = 一直可用。
  final OpAvailability Function()? availability;
}

/// 按 [mount] 这一面声明的操作逐条 `bind`（[SubscriptionOpMount.kinds] 的顺序）。
List<FushiOp> buildSubscriptionOps(
  SubscriptionOpMount mount,
  SubscriptionOpHost opHost,
) {
  final _SubscriptionOps impl = _SubscriptionOps(opHost);
  final Map<OpParam, OpGateRule> confirmGate = <OpParam, OpGateRule>{
    SubscriptionOps.confirm: OpGateRule(
      modelOnly: true,
      refusal: () => const CtlFailure.rejected('confirmation_required'),
    ),
  };
  return <FushiOp>[
    for (final SubscriptionOpKind kind in mount.kinds)
      switch (kind) {
        SubscriptionOpKind.list => mount.list.bind(
          availability: opHost.availability,
          handler: (OpArgs args) => impl.list(),
        ),
        SubscriptionOpKind.get => mount.getOne!.bind(
          availability: opHost.availability,
          handler: (OpArgs args) => impl.get(_id(args)),
        ),
        SubscriptionOpKind.items => mount.items!.bind(
          availability: opHost.availability,
          handler: (OpArgs args) => impl.items(_id(args)),
        ),
        SubscriptionOpKind.create => mount.create.bind(
          availability: opHost.availability,
          handler: impl.create,
          undo: impl.createUndo,
        ),
        SubscriptionOpKind.checkAll => mount.checkAll.bind(
          availability: opHost.availability,
          handler: (OpArgs args) => impl.check(null),
          gates: confirmGate,
        ),
        SubscriptionOpKind.check => mount.check.bind(
          availability: opHost.availability,
          handler: (OpArgs args) => impl.check(_id(args)),
          gates: confirmGate,
        ),
        SubscriptionOpKind.setEnabled => mount.setEnabled.bind(
          availability: opHost.availability,
          handler: (OpArgs args) => impl.setEnabled(
            _id(args),
            args.boolean(SubscriptionOps.enabled)!,
          ),
          undo: impl.setEnabledUndo,
        ),
        SubscriptionOpKind.edit => mount.edit!.bind(
          availability: opHost.availability,
          handler: impl.edit,
          undo: impl.editUndo,
        ),
        SubscriptionOpKind.delete => mount.delete.bind(
          availability: opHost.availability,
          handler: (OpArgs args) => impl.delete(_id(args)),
          gates: <OpParam, OpGateRule>{
            SubscriptionOps.confirm: OpGateRule(
              modelOnly: !mount.deleteConfirmsEveryCaller,
              refusal: () => const CtlFailure.rejected('confirmation_required'),
            ),
          },
        ),
      },
  ];
}

/// 路径里的订阅 id（过 [validateHostSubscriptionId]，不合格 400）。
String _id(OpArgs args) {
  try {
    return validateHostSubscriptionId(args.requiredText(SubscriptionOps.id));
  } on FormatException catch (e) {
    throw CtlFailure.badRequest(e.message);
  }
}

/// 订阅门面抛的类型化错误 → [CtlFailure]（三个宿主同一份映射）。
Future<T> _guard<T>(Future<T> Function() body) async {
  try {
    return await body();
  } on HostSubscriptionRejected catch (e) {
    throw CtlFailure(e.status, e.reason, e.message);
  } on VideoDownloadPipelineActionRequired catch (e) {
    throw CtlFailure(409, 'action_required', e.message);
  } on FormatException catch (e) {
    throw CtlFailure.badRequest(e.message);
  } on ArgumentError catch (e) {
    throw CtlFailure.badRequest('${e.message}');
  }
}

/// 编辑参数 → 它改的订阅列（撤销按列取回旧值）。四条版本规则都落在 `filterJson`。
const Map<String, String> _editColumns = <String, String>{
  'searchQuery': 'searchQuery',
  'startAfterEpisode': 'startAfterEpisode',
  'subtitlePolicy': 'subtitlePolicy',
  'source': 'targetSourceId',
  'releaseGroups': 'filterJson',
  'resolutions': 'filterJson',
  'titleIncludes': 'filterJson',
  'titleExcludes': 'filterJson',
};

Object? _column(VideoDownloadSubscriptionRow row, String column) =>
    switch (column) {
      'searchQuery' => row.searchQuery,
      'startAfterEpisode' => row.startAfterEpisode,
      'subtitlePolicy' => row.subtitlePolicy,
      'targetSourceId' => row.targetSourceId,
      'filterJson' => row.filterJson,
      _ => throw StateError('不是可编辑的订阅列：$column'),
    };

Map<String, Object?> _columns(
  VideoDownloadSubscriptionRow row,
  List<String> columns,
) => <String, Object?>{for (final String c in columns) c: _column(row, c)};

bool _sameJson(Object? a, Object? b) => jsonEncode(a) == jsonEncode(b);

/// 撤销载荷里的订阅 id。载荷存在操作记录（`ai_agent_actions`）里，是冻结的持久化数据，
/// 每种历史格式都要读得出：
/// - 现行格式与服务端 / app 编辑的旧格式：`{id, …}`；
/// - app 迁移前的启停（`downloads.subscription.set-enabled`，经 `readBackUndo` →
///   `snapshotUndo` 写的）：`{params: {id}, old, new}`。
/// 都没有返回 null（撤销按「订阅已不在」处理）。
String? _payloadId(Map<String, Object?> payload) {
  final Object? id = payload['id'];
  if (id is String) return id;
  final Object? params = payload['params'];
  if (params is Map && params['id'] is String) return params['id'] as String;
  return null;
}

class _SubscriptionOps {
  _SubscriptionOps(this._opHost);

  final SubscriptionOpHost _opHost;

  HostSubscriptionHost _host() =>
      _opHost.host() ??
      (throw const CtlFailure(
        400,
        'unsupported',
        'subscriptions not available',
      ));

  /// 订阅行出参：互联 wire + 目标库、版本规则、来源显示名。
  Map<String, Object?> _rowToWire(
    VideoDownloadSubscriptionRow row,
    SubscriptionProviderCatalog catalog, {
    Map<String, int>? itemCounts,
  }) => <String, Object?>{
    ...videoDownloadSubscriptionToWire(row, itemCounts: itemCounts),
    'targetSourceId': row.targetSourceId,
    'filterJson': row.filterJson,
    'resourceProviderLabel': catalog.labelOf(row.resourceProvider),
  };

  Future<VideoDownloadSubscriptionRow?> _find(
    HostSubscriptionHost host,
    String id,
  ) async {
    for (final VideoDownloadSubscriptionRow row in await host.list()) {
      if (row.subscriptionId == id) return row;
    }
    return null;
  }

  Future<VideoDownloadSubscriptionRow> _requireRow(
    HostSubscriptionHost host,
    String id,
  ) async =>
      await _find(host, id) ??
      (throw CtlFailure(404, 'not_found', 'unknown subscription: $id'));

  Future<Map<String, Object?>> list() => _guard(() async {
    final HostSubscriptionHost? host = _opHost.host();
    if (host == null) {
      return const <String, Object?>{
        'supported': false,
        'providerOptions': <Object?>[],
        'subscriptions': <Object?>[],
      };
    }
    final SubscriptionProviderCatalog catalog = host.providerCatalog();
    final Map<String, Map<String, int>> counts = await host.itemCounts();
    return <String, Object?>{
      ...await host.capability(),
      'providerOptions': catalog.options,
      'subscriptions': <Map<String, Object?>>[
        for (final VideoDownloadSubscriptionRow row in await host.list())
          _rowToWire(row, catalog, itemCounts: counts[row.subscriptionId]),
      ],
    };
  });

  Future<Map<String, Object?>> get(String id) => _guard(() async {
    final HostSubscriptionHost host = _host();
    final VideoDownloadSubscriptionRow row = await _requireRow(host, id);
    return _rowToWire(
      row,
      host.providerCatalog(),
      itemCounts: (await host.itemCounts())[id],
    );
  });

  Future<Map<String, Object?>> items(String id) => _guard(() async {
    final List<VideoDownloadSubscriptionItemRow> rows = await _host().items(id);
    return <String, Object?>{
      'items': <Map<String, Object?>>[
        for (final VideoDownloadSubscriptionItemRow item in rows)
          <String, Object?>{
            'title': item.title,
            'season': item.season,
            'episode': item.episode,
            'status': item.status,
            'jobId': item.jobId,
            'error': item.error,
            'publishedAt': item.publishedAt,
            'discoveredAt': item.discoveredAt,
            'updatedAt': item.updatedAt,
          },
      ],
    };
  });

  Future<Map<String, Object?>> create(OpArgs args) => _guard(() async {
    final HostSubscriptionHost host = _host();
    final SubscriptionProviderCatalog catalog = host.providerCatalog();
    final Map<String, Object?> request = <String, Object?>{
      ...args.declaredValues,
      SubscriptionOps.resourceProvider.name: catalog.resolve(
        args.requiredText(SubscriptionOps.resourceProvider),
      ),
    };
    final VideoDownloadSubscriptionRow row = await host.create(
      HostSubscriptionCreateRequest.fromJson(request),
    );
    return <String, Object?>{
      'ok': true,
      'subscription': _rowToWire(row, catalog),
    };
  });

  late final OpUndo createUndo = OpUndo(
    record: (OpArgs args, Map<String, Object?> before, Object? result) {
      final Object? sub = result is Map ? result['subscription'] : null;
      return OpUndoRecord(
        payload: <String, Object?>{
          'id': sub is Map ? sub['subscriptionId'] : null,
        },
        after: args.requiredText(SubscriptionOps.title),
      );
    },
    revert: (Map<String, Object?> payload) async {
      final String? id = _payloadId(payload);
      final HostSubscriptionHost? host = _opHost.host();
      if (id == null || host == null || await _find(host, id) == null) {
        return const OpUndoOutcome.superseded('subscription already deleted');
      }
      await host.delete(id);
      return const OpUndoOutcome.done();
    },
  );

  Future<Map<String, Object?>> check(String? id) => _guard(() async {
    await _host().checkNow(id);
    return const <String, Object?>{'ok': true};
  });

  Future<Map<String, Object?>> setEnabled(String id, bool enabled) =>
      _guard(() async {
        final HostSubscriptionHost host = _host();
        await host.setEnabled(id, enabled);
        return <String, Object?>{
          'ok': true,
          ..._rowToWire(await _requireRow(host, id), host.providerCatalog()),
        };
      });

  late final OpUndo setEnabledUndo = OpUndo(
    capture: (OpArgs args) => _guard(() async {
      final String id = _id(args);
      final VideoDownloadSubscriptionRow row = await _requireRow(_host(), id);
      return <String, Object?>{'id': id, 'old': row.enabled};
    }),
    record: (OpArgs args, Map<String, Object?> before, Object? result) {
      final bool enabled = args.boolean(SubscriptionOps.enabled)!;
      return OpUndoRecord(
        payload: <String, Object?>{...before, 'new': enabled},
        before: '${before['old']}',
        after: '$enabled',
      );
    },
    revert: (Map<String, Object?> payload) async {
      final String? id = _payloadId(payload);
      final HostSubscriptionHost? host = _opHost.host();
      final VideoDownloadSubscriptionRow? row = host == null || id == null
          ? null
          : await _find(host, id);
      if (host == null || id == null || row == null) {
        return const OpUndoOutcome.failed('subscription no longer exists');
      }
      if (row.enabled != (payload['new'] == true)) {
        return const OpUndoOutcome.superseded();
      }
      await host.setEnabled(id, payload['old'] == true);
      return const OpUndoOutcome.done();
    },
  );

  /// 参数 → 编辑白名单。没出现的字段不动；`startAfterEpisode: null` = 清掉起始集。
  /// 版本规则只改给出的那几项，其余规则原样保留（与编辑对话框同一个
  /// [editVideoSubscriptionFilterJson]）。
  Future<VideoDownloadSubscriptionRuleEdit> _parseEdit(
    HostSubscriptionHost host,
    OpArgs args,
    VideoDownloadSubscriptionRow row,
  ) async {
    Value<int?> startAfter = const Value<int?>.absent();
    if (args.body.containsKey(SubscriptionOps.editStartAfterEpisode.name)) {
      startAfter = Value<int?>(
        args.integer(SubscriptionOps.editStartAfterEpisode),
      );
    }
    Value<int?> target = const Value<int?>.absent();
    final int? source = args.integer(SubscriptionOps.source);
    if (source != null) {
      if (!await host.acceptsTargetSource(source)) {
        throw CtlFailure.badRequest('目标库 $source 不是可用的受管视频来源（dl targets 查看）');
      }
      target = Value<int?>(source);
    }
    bool given(OpParam p) => args.body.containsKey(p.name);
    List<String> rule(OpParam param, String filterKey) => given(param)
        ? args.strings(param)
        : videoSubscriptionFilterValues(row.filterJson, filterKey);
    final bool rulesGiven = <OpParam>[
      SubscriptionOps.releaseGroups,
      SubscriptionOps.resolutions,
      SubscriptionOps.titleIncludes,
      SubscriptionOps.titleExcludes,
    ].any(given);
    final Value<String> filter = rulesGiven
        ? Value<String>(
            editVideoSubscriptionFilterJson(
              row.filterJson,
              releaseGroups: rule(
                SubscriptionOps.releaseGroups,
                'releaseGroup',
              ),
              resolutions: rule(SubscriptionOps.resolutions, 'resolution'),
              titleIncludes: rule(
                SubscriptionOps.titleIncludes,
                kVideoSubscriptionTitleIncludeKey,
              ),
              titleExcludes: rule(
                SubscriptionOps.titleExcludes,
                kVideoSubscriptionTitleExcludeKey,
              ),
            ),
          )
        : const Value<String>.absent();
    final String? query = args.text(SubscriptionOps.editSearchQuery);
    final String? subtitles = args.text(SubscriptionOps.subtitlePolicy);
    return VideoDownloadSubscriptionRuleEdit(
      searchQuery: query == null
          ? const Value<String>.absent()
          : Value<String>(query),
      startAfterEpisode: startAfter,
      subtitlePolicy: subtitles == null
          ? const Value<String>.absent()
          : Value<String>(subtitles),
      targetSourceId: target,
      filterJson: filter,
    );
  }

  Future<Map<String, Object?>> edit(OpArgs args) => _guard(() async {
    final HostSubscriptionHost host = _host();
    final VideoDownloadSubscriptionRow row = await _requireRow(host, _id(args));
    final VideoDownloadSubscriptionRuleEdit edit = await _parseEdit(
      host,
      args,
      row,
    );
    if (edit.isEmpty) throw const CtlFailure.badRequest('没有要改的字段');
    return <String, Object?>{
      'ok': true,
      ..._rowToWire(
        await host.update(row.subscriptionId, edit),
        host.providerCatalog(),
      ),
    };
  });

  /// 撤销编辑：按列取回旧值直接写回（版本规则整份写回）；执行之后这几列又被改过 =
  /// superseded。
  late final OpUndo editUndo = OpUndo(
    capture: (OpArgs args) => _guard(() async {
      final String id = _id(args);
      final List<String> columns = <String>{
        for (final String key in args.body.keys)
          if (_editColumns[key] case final String column) column,
      }.toList();
      return <String, Object?>{
        'id': id,
        'columns': columns,
        'old': _columns(await _requireRow(_host(), id), columns),
      };
    }),
    record: (OpArgs args, Map<String, Object?> before, Object? result) {
      final List<String> columns = <String>[
        for (final Object? c in before['columns'] as List? ?? const <Object?>[])
          '$c',
      ];
      final Map<String, Object?> after = <String, Object?>{
        for (final String c in columns) c: result is Map ? result[c] : null,
      };
      return OpUndoRecord(
        payload: <String, Object?>{...before, 'new': after},
        before: jsonEncode(before['old']),
        after: jsonEncode(after),
      );
    },
    revert: (Map<String, Object?> payload) async {
      final String? id = _payloadId(payload);
      final List<String> columns = <String>[
        for (final Object? c
            in payload['columns'] as List? ?? const <Object?>[])
          '$c',
      ];
      final Map<Object?, Object?> old = payload['old'] is Map
          ? payload['old']! as Map<Object?, Object?>
          : const <Object?, Object?>{};
      final HostSubscriptionHost? host = _opHost.host();
      final VideoDownloadSubscriptionRow? row = host == null || id == null
          ? null
          : await _find(host, id);
      if (host == null || id == null || row == null) {
        return const OpUndoOutcome.superseded('subscription already deleted');
      }
      if (!_sameJson(_columns(row, columns), payload['new'])) {
        return const OpUndoOutcome.superseded();
      }
      // 目标库只能改到另一个受管来源，不能清空（清空会让在途任务没有落点）：原来没有
      // 目标库时这一列不回滚；只改了这一列就整个撤销不了。
      final int? restoreTarget = columns.contains('targetSourceId')
          ? old['targetSourceId'] as int?
          : null;
      if (columns.length == 1 &&
          columns.single == 'targetSourceId' &&
          restoreTarget == null) {
        return const OpUndoOutcome.failed(
          'previous target library was unset and cannot be cleared',
        );
      }
      try {
        await host.update(
          id,
          VideoDownloadSubscriptionRuleEdit(
            searchQuery: columns.contains('searchQuery')
                ? Value<String>('${old['searchQuery']}')
                : const Value<String>.absent(),
            startAfterEpisode: columns.contains('startAfterEpisode')
                ? Value<int?>(old['startAfterEpisode'] as int?)
                : const Value<int?>.absent(),
            subtitlePolicy: columns.contains('subtitlePolicy')
                ? Value<String>('${old['subtitlePolicy']}')
                : const Value<String>.absent(),
            targetSourceId: restoreTarget == null
                ? const Value<int?>.absent()
                : Value<int?>(restoreTarget),
            filterJson: columns.contains('filterJson')
                ? Value<String>('${old['filterJson'] ?? '{}'}')
                : const Value<String>.absent(),
          ),
        );
      } on HostSubscriptionRejected catch (e) {
        return e.status == 404
            ? OpUndoOutcome.superseded(e.message)
            : OpUndoOutcome.failed(e.message);
      }
      return const OpUndoOutcome.done();
    },
  );

  Future<Map<String, Object?>> delete(String id) => _guard(() async {
    await _host().delete(id);
    return <String, Object?>{'ok': true, 'subscriptionId': id};
  });
}
