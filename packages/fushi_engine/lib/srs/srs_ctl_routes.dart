/// 复习（SRS）的控制通道路由：牌组 / 笔记查询、统计、sync v2 冲突、重复笔记合并、批量改笔记（spec
/// `docs/specs/2026-10-26-ai-operations-agent-design.md` §2.2 / §8 P2）。app 与无头服务端共用的一份实现：
///
/// - app：`fushi/lib/src/ops/ctl_srs_routes.dart` 只做装配（当前 profile 的 store、模块门、写后让页面重读），
///   CLI 侧命令见 `packages/fushi_cli/lib/src/commands/srs_commands.dart`（组 `srs`）；
/// - 无头服务端：`packages/fushi_server/lib/src/admin/admin_srs_ctl.dart` 把同一张路由表挂在 admin API 下，
///   每份被提供的 profile 一个 store，调用方用 `profile` 参数点名（[kSrsCtlProfileParam]）。
///
/// 每条路由调用 UI 按钮背后的同一个方法，不另写业务逻辑：
/// - 牌组列表 = [SrsDbStore.deckSummaries]（牌组列表页）；
/// - 笔记搜索 = [SrsBrowseSession.query]（浏览页，Anki 搜索语法；
///   按字段搜 = [srsFieldContainsQuery]，与浏览页的字段下拉同一函数）；
/// - 统计 = [loadSrsStats]（统计页）；
/// - 冲突中心 = [SrsDbStore.sync2Conflicts] / [SrsDbStore.sync2Resolve]、
///   [SrsDbStore.syncConflicts] / [SrsDbStore.resolveConflict]、
///   [SrsDbStore.notesPendingDecision]、`duplicateNoteGroups` / `mergeNotes` /
///   `dismissDuplicates`（app 的 `srs_conflicts_page.dart` 直接调的同一组方法）；
/// - 批量改笔记（设置卡型 / 设置字段 / 查找替换）= `srs_note_batch_edit.dart` 的 `srsPlan*` +
///   [srsApplyNoteFieldPlan]（浏览页批量菜单）。
///
/// - 旧版本保留副本（迁移后封存的 `srs.db`，D32）= `fushi_srs` 的 [SrsRetainedCopyBackend]（app 设置 › 存储
///   「删除旧版本保留副本」同一个执行端）：查看到期状态、立即删除。删除不可逆，要 `confirm: true`。
///
/// 操作描述与撤销（给 AI 助手的工具集）在 `srs_ctl_ops.dart`。
library;

import 'package:fushi_anki/fushi_anki_core.dart' show CardType;
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart'
    show SrsCardCacheRow, SrsNoteCacheRow;
import 'package:fushi_engine/srs/srs_browse.dart';
import 'package:fushi_engine/srs/srs_ctl_ops.dart'
    show
        srsDeckOrderOps,
        srsLookupExposuresOp,
        srsModelOps,
        srsPendingResolveOp,
        srsTrashOps;
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_rebuild_ctl.dart';
import 'package:fushi_engine/srs/srs_rebuild_service.dart';
import 'package:fushi_engine/srs/srs_duplicate_notes.dart';
import 'package:fushi_engine/srs/srs_note_batch_edit.dart';
import 'package:fushi_engine/srs/srs_stats.dart';
import 'package:fushi_engine/srs/srs_stats_loader.dart';
import 'package:fushi_srs/fushi_srs.dart';

const String kSrsCtlRoot = '/api/admin/srs';

/// 点名 profile 的参数名（query 或 body）。只有多 profile 的宿主认它；单库宿主忽略。
const String kSrsCtlProfileParam = 'profile';

/// 一次调用（或一次撤销）作用的那份复习库。
class SrsCtlTarget {
  const SrsCtlTarget(this.store, {this.profile});

  final SrsDbStore store;

  /// 多 profile 宿主（无头服务端）里这份库的 profile uid：进撤销载荷，撤销时回到同一份。
  /// 单库宿主（app：只有当前 profile）为 null，撤销载荷里不带。
  final String? profile;
}

/// 路由与撤销共用的宿主依赖：取库（含宿主自己的门：模块开关、库是否就绪、点名的 profile 有没有提供）。
/// 没有「写后通知」：宿主要在写入后做事（app 的界面重读与推送、服务端把那份 profile 发出去）就订阅库自己的
/// 变更流（[SrsDbStore.changes]），路由写库即可。
class SrsCtlHost {
  const SrsCtlHost({
    required this.open,
    this.libraryDir,
    this.retainedCopy = const SrsNativeRetainedCopyBackend(),
    this.rebuild,
  });

  /// 取这次调用作用的库。[profile] = 调用方给的 [kSrsCtlProfileParam]（没给 = null）；撤销时是执行那次
  /// 记进载荷的 [SrsCtlTarget.profile]。不可用时抛 [CtlFailure]。
  final Future<SrsCtlTarget> Function(String? profile) open;

  /// 复习库所在目录（`srs4.db` / 保留副本 `srs.db` 所在，迁移与保留副本的全局命令按它）；宿主没有 / 还没就绪 =
  /// null（保留副本路由回 422）。整个目录一份，与 [kSrsCtlProfileParam] 无关。
  final String? Function()? libraryDir;

  /// 保留副本命令的执行端（测试换成假的）。
  final SrsRetainedCopyBackend retainedCopy;

  /// [target] 这份库的安全重建（`srs_rebuild_service.dart`）；宿主没接 / 此刻做不了 = null（回 422）。
  final SrsRebuildService? Function(SrsCtlTarget target)? rebuild;
}

/// 保留副本路由要的目录（宿主没有 → 422）。
String _retainedDir(SrsCtlHost host) {
  final String? dir = host.libraryDir?.call();
  if (dir == null) {
    throw const CtlFailure.rejected('复习库还没就绪（稍后再试）');
  }
  return dir;
}

Map<String, Object?> _retainedJson(SrsRetainedCopyState s) => <String, Object?>{
  'copy': s.kind.wire,
  'bytes': s.bytes,
  'migratedAtMs': s.migratedAtMs,
  'firstSyncAtMs': s.firstSyncAtMs,
  'dueAtMs': s.dueAtMs,
  'due': s.due,
  'error': s.error,
};

/// 这次调用实际打开的那份库（按 [CtlCall] 实例挂，随调用对象回收）：撤销快照从这里取
/// [SrsCtlTarget.profile]，与路由 handler 用的是同一份。
final Expando<SrsCtlTarget> _targetByCall = Expando<SrsCtlTarget>(
  'srsCtlTarget',
);

/// 按 [call] 的 [kSrsCtlProfileParam] 取库，并记下这次调用作用的是哪一份。
Future<SrsCtlTarget> srsCtlOpen(SrsCtlHost host, CtlCall call) async =>
    _targetByCall[call] = await host.open(call.optString(kSrsCtlProfileParam));

/// [call] 这次调用作用的 profile（多 profile 宿主）；单库宿主、或这次调用没取过库时 null。
String? srsCtlProfileOf(CtlCall call) => _targetByCall[call]?.profile;

/// 路由表：宿主依赖按 [host] 注入，已包关库映射（[srsCtlMapClosedStore]）。
List<CtlRoute> srsCtlRoutes(
  SrsCtlHost host, {
  String idPrefix = '',
  List<OpParam> scopeParams = const <OpParam>[],
  OpAvailability Function()? availability,
}) => srsCtlMapClosedStore(<CtlRoute>[
  ..._srsCtlRouteTable(host),
  srsPendingResolveOp(
    host,
    idPrefix: idPrefix,
    scopeParams: scopeParams,
    availability: availability,
  ).route,
  for (final FushiOp op in srsTrashOps(
    host,
    idPrefix: idPrefix,
    scopeParams: scopeParams,
    availability: availability,
  ))
    op.route,
  srsLookupExposuresOp(
    host,
    idPrefix: idPrefix,
    scopeParams: scopeParams,
    availability: availability,
  ).route,
  for (final FushiOp op in srsDeckOrderOps(
    host,
    idPrefix: idPrefix,
    scopeParams: scopeParams,
    availability: availability,
  ))
    op.route,
  for (final FushiOp op in srsModelOps(
    host,
    idPrefix: idPrefix,
    scopeParams: scopeParams,
    availability: availability,
  ))
    op.route,
  for (final FushiOp op in srsRebuildOps(
    host,
    idPrefix: idPrefix,
    scopeParams: scopeParams,
    availability: availability,
  ))
    op.route,
]);

/// 复习控制路由（[kSrsCtlRoot] 下）的关库映射：执行途中库被关（换库 / 切 profile，[SrsCoreClosedException]：
/// Dart 侧已关与内核报 `CLOSED` 同一个类型）或副本已作废（[SrsStoreUnusableException]）一律回 409 conflict（稍后重试），不落成 500 internal，也不由个别
/// 路由按别的异常顺手接成别的码。[kSrsCtlRoot] 下的每张路由表都在装配处套这一次（engine 的 [srsCtlRoutes]、
/// app 的制卡历史导入）；装配点有守卫按 [srsCtlMapsClosedStore] 查，漏套就红。
///
/// 映射接在路由的唯一入口上（[CtlRoute.bindFailureTranslator]，与宿主的存储翻译并列），
/// 不重建路由：路由上声明的可用性门、参数整理、操作描述原样保留。
List<CtlRoute> srsCtlMapClosedStore(Iterable<CtlRoute> routes) => <CtlRoute>[
  for (final CtlRoute route in routes)
    route..bindFailureTranslator(srsCtlClosedStoreFailure),
];

/// [route] 是否经过 [srsCtlMapClosedStore]。
bool srsCtlMapsClosedStore(CtlRoute route) =>
    route.translatesWith(srsCtlClosedStoreFailure);

/// 关库映射本体：执行途中库被关、副本已作废 → 409 conflict；其余不认（null）。
CtlFailure? srsCtlClosedStoreFailure(Object error) => switch (error) {
  SrsCoreClosedException(:final String message) => CtlFailure.conflict(message),
  // 副本已作废（被换掉 / 写失败重读也失败）：与关库同一种「稍后重试」。
  SrsStoreUnusableException(:final String message) => CtlFailure.conflict(
    message,
  ),
  _ => null,
};

/// 路由表本体（未包关库映射，见 [srsCtlRoutes]）。
List<CtlRoute> _srsCtlRouteTable(SrsCtlHost host) => <CtlRoute>[
  // 旧版本保留副本（D32）：到期状态。
  CtlRoute.get('$kSrsCtlRoot/retained', (CtlCall call) async {
    final String dir = _retainedDir(host);
    return _retainedJson(
      await host.retainedCopy.state(
        dir,
        nowMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }),
  // 立即删除保留副本：不可逆（迁移前的原文随之消失，之后不能再退回旧版本），要用户表态。
  CtlRoute.post('$kSrsCtlRoot/retained/delete', (CtlCall call) async {
    final String dir = _retainedDir(host);
    if (call.optBool('confirm') != true) {
      throw const CtlFailure.badRequest(
        '删除旧版本保留副本不可撤销（之后不能再退回旧版本），需要确认（confirm: true / --yes）',
      );
    }
    final SrsRetainedCopyDeletion d;
    try {
      d = await host.retainedCopy.delete(dir);
    } on SrsCoreException catch (e) {
      // 删前核对不过（新代库打不开 / 完整性核对不过、封存目标不对……）：什么都没动，原因原样报回。
      throw CtlFailure(409, 'retained_copy_kept', e.message);
    }
    return <String, Object?>{
      'deleted': d.deleted,
      'freedBytes': d.freedBytes,
      'reason': d.reason,
    };
  }),
  CtlRoute.get('$kSrsCtlRoot/decks', (CtlCall call) async {
    final SrsDbStore store = (await srsCtlOpen(host, call)).store;
    return <String, Object?>{
      'decks': <Map<String, Object?>>[
        for (final SrsDeckSummary d in await store.deckSummaries())
          <String, Object?>{
            'id': d.deck.id,
            'name': d.fullName,
            'depth': d.depth,
            if (d.parentId != null) 'parentId': d.parentId,
            'new': d.newCount,
            'learn': d.learnCount,
            'review': d.reviewCount,
            // 每日上限截断前的到期数：大于 review = 有一部分今天因为上限不出。
            'reviewEligible': ?d.reviewEligible,
            // RWKV 牌组的 review = 今天结束前回忆率会降到目标以下的卡：估计值，每次作答后重算。
            if (d.rwkvScheduled) 'reviewByRwkv': true,
            'total': d.totalCards,
          },
      ],
    };
  }),
  CtlRoute.get('$kSrsCtlRoot/notes', (CtlCall call) async {
    final SrsDbStore store = (await srsCtlOpen(host, call)).store;
    final SrsBrowseMode mode = switch (call.optString('mode') ?? 'notes') {
      'notes' => SrsBrowseMode.notes,
      'cards' => SrsBrowseMode.cards,
      final String other => throw CtlFailure.badRequest(
        'mode 只能是 notes / cards：$other',
      ),
    };
    final int limit = (call.optInt('limit') ?? 50).clamp(1, 1000);
    final int offset = (call.optInt('offset') ?? 0).clamp(0, 1 << 30);
    final String query = _browseQuery(call);
    // 与浏览页同一个常驻原生会话（按 profile）：只取这一页的行。
    final SrsBrowseResult result;
    try {
      result = await SrsBrowseSession(store).query(query: query, mode: mode);
    } on SrsSearchUnsupported catch (e) {
      throw CtlFailure.badRequest('搜索不合法：${e.reason}');
    }
    return <String, Object?>{
      'query': query,
      'mode': mode.name,
      'total': result.length,
      'items': <Map<String, Object?>>[
        for (final SrsBrowseRow r in await result.rows(offset, offset + limit))
          _browseItemJson(r, mode),
      ],
    };
  }),
  CtlRoute.get('$kSrsCtlRoot/notes/:id', (CtlCall call) async {
    final SrsCtlTarget target = await srsCtlOpen(host, call);
    final SrsDbStore store = target.store;
    final String id = call.params['id']!;
    final SrsNoteView? note = await store.note(id);
    if (note == null) throw CtlFailure.notFound('没有这条笔记：$id');
    final SrsNoteTypeView? type = await store.noteType(note.noteTypeId);
    final SrsDeckTree tree = await store.deckTree();
    final List<SrsCardCacheRow> cards = <SrsCardCacheRow>[
      for (final SrsCardCacheRow c in await store.cardsOfNote(id))
        if (!c.hidden) c,
    ];
    bool byRecall(SrsCardCacheRow c) =>
        c.queue == SrsQueue.review.wire &&
        store.instantActiveFor(tree, c.deckId);
    // RWKV 此刻会出的卡（与复习页 / `is:due` 同口径）：只有这条笔记有按回忆率排队的卡才跑一次排队。
    final Set<String>? dueNow = cards.any(byRecall)
        ? await store.instantDueCardIds()
        : null;
    return <String, Object?>{
      'id': note.id,
      'noteType': type?.name ?? note.noteTypeId,
      'fields': <String, String>{
        if (type != null)
          for (final SrsFieldDef f in type.fields) f.name: note.field(f.id)
        else
          ...note.fields,
      },
      'tags': note.tags,
      'createdAt': note.createdAt,
      if (note.deletedAt != null) 'deletedAt': note.deletedAt,
      if (note.hasPendingDecision) 'pendingDecision': true,
      'cards': <Map<String, Object?>>[
        for (final SrsCardCacheRow c in cards)
          _cardJson(
            c,
            tree,
            recallDue: byRecall(c) ? dueNow?.contains(c.id) : null,
            byRecall: byRecall(c),
          ),
      ],
    };
  }),
  CtlRoute.get('$kSrsCtlRoot/stats', (CtlCall call) async {
    final SrsDbStore store = (await srsCtlOpen(host, call)).store;
    final SrsStatsLoad bundle = await loadSrsStats(store);
    final String? deckArg = call.optString('deck');
    String? deckId;
    if (deckArg != null) {
      deckId = srsCtlResolveDeck(bundle.tree, deckArg);
    }
    // 与统计页的牌组筛选同一个子集（牌组子树里的卡）。
    final SrsStatsReport data = await bundle.report(
      decks: deckId == null ? null : bundle.subtree(deckId),
      futureDays: 7,
    );
    final SrsTodayStats today = data.todayStats;
    final SrsFutureDue due = data.future;
    final SrsCardCounts counts = data.cardCounts;
    final SrsRetention month = data.rangeRetention;
    final SrsStreak streak = data.streak;
    return <String, Object?>{
      if (deckId != null) 'deck': bundle.tree.fullName(deckId),
      'today': <String, Object?>{
        'reviews': today.count,
        'timeMs': today.durationMs,
        'correctRate': today.correctRate,
        'again': today.ratings[0],
        'hard': today.ratings[1],
        'good': today.ratings[2],
        'easy': today.ratings[3],
      },
      'due': <String, Object?>{
        'today': due.dueToday,
        'tomorrow': due.dueTomorrow,
        'overdue': due.overdue,
        'next7Days': due.total,
        if (due.byRecall > 0) 'byRecall': due.byRecall,
      },
      'cards': <String, Object?>{
        'new': counts.newCards,
        'learning': counts.learning,
        'relearning': counts.relearning,
        'young': counts.young,
        'mature': counts.mature,
        'suspended': counts.suspended,
        'buried': counts.buried,
        'total': counts.total,
      },
      'retention30d': <String, Object?>{
        'rate': month.rate,
        'young': month.youngRate,
        'mature': month.matureRate,
        'reviews': month.total,
      },
      'desiredRetention': data.desiredRetention,
      'streak': <String, Object?>{
        'current': streak.current,
        'longest': streak.longest,
      },
    };
  }),
  CtlRoute.get('$kSrsCtlRoot/conflicts', (CtlCall call) async {
    final SrsDbStore store = (await srsCtlOpen(host, call)).store;
    final SrsDeckTree tree = await store.deckTree();
    return <String, Object?>{
      'held': <Map<String, Object?>>[
        for (final Map<String, Object?> c in await store.sync2Conflicts())
          <String, Object?>{
            'id': c['id'],
            'kind': c['kind'],
            'entityKind': c['entityKind'],
            'entity': c['entity'],
            'label': await srsCtlEntityLabel(
              store,
              tree,
              SrsEntityKind.tryParse(c['entityKind'] as String?),
              c['entity'] as String? ?? '',
            ),
            'by': c['by'],
            'others': c['others'],
            'at': c['at'],
          },
      ],
      'fields': <Map<String, Object?>>[
        for (final (SrsEntityKind kind, String id, SrsRegister reg)
            in await store.syncConflicts())
          <String, Object?>{
            'kind': kind.wire,
            'entity': id,
            'key': reg.key,
            'label': await srsCtlEntityLabel(store, tree, kind, id),
            'current': _editJson(reg.winner!),
            'replaced': _editJson(reg.visibleLosers.first),
          },
      ],
      'pendingNotes': <Map<String, Object?>>[
        for (final SrsNoteCacheRow n in await store.notesPendingDecision())
          <String, Object?>{
            'id': n.id,
            'label': n.sortField,
            'reason': n.deletedAt != null ? 'delete' : 'fields',
          },
      ],
      'duplicates': <Map<String, Object?>>[
        for (final SrsDuplicateGroup g in await store.duplicateNoteGroups())
          <String, Object?>{
            'noteType': g.noteTypeId,
            'notes': <Map<String, Object?>>[
              for (final String id in g.noteIds)
                <String, Object?>{
                  'id': id,
                  'label': g.sortFields[id] ?? '',
                  'reviews': g.reviews[id] ?? 0,
                },
            ],
          },
      ],
    };
  }),
  // 冲突中心「删除被扣住」的「删除」：以删除为准（墓碑，内容仍在日志里；撤销 = 按撤销凭据追加一条
  // deleted = null 的恢复，见 srs_ctl_ops.dart）。
  CtlRoute.post('$kSrsCtlRoot/conflicts/held/:id/delete', (CtlCall call) async {
    final SrsCtlTarget target = await srsCtlOpen(host, call);
    final SrsDbStore store = target.store;
    final String id = _heldId(call);
    final (Map<String, Object?>? held, SrsEditUndo undo) = await store.undoable(
      () => store.resolveHeldIfPresent(id, delete: true),
    );
    srsCtlUndo[call] = undo;
    if (held == null) return _alreadyResolved(id);
    final SrsEntityKind kind = _heldKind(held);
    final String entity = held['entity'] as String? ?? '';
    return <String, Object?>{
      'conflict': held['id'],
      'entityKind': kind.wire,
      'entity': entity,
      'deleted': true,
      'deletedAt': (await store.entityEdits(
        kind,
        entity,
      )).value(SrsFieldKeys.deleted),
    };
  }),
  // 「保留」：另一台设备的删除作废、条目照常保留。冲突项就此消失，回不到「待定」，要用户表态。
  CtlRoute.post('$kSrsCtlRoot/conflicts/held/:id/keep', (CtlCall call) async {
    final SrsCtlTarget target = await srsCtlOpen(host, call);
    final SrsDbStore store = target.store;
    final String id = _heldId(call);
    if (call.optBool('confirm') != true) {
      throw const CtlFailure.badRequest(
        '「保留」会让另一台设备的删除作废、冲突项不再出现，需要确认（confirm: true / --yes）',
      );
    }
    final Map<String, Object?>? held = await store.resolveHeldIfPresent(
      id,
      delete: false,
    );
    if (held == null) return _alreadyResolved(id);
    return <String, Object?>{
      'conflict': held['id'],
      'entityKind': held['entityKind'],
      'entity': held['entity'],
      'deleted': false,
    };
  }),
  // 标志 / 设置类冲突：「确认」= 写当前值，「改回」= 写被覆盖的值（页面的两个按钮）。
  CtlRoute.post('$kSrsCtlRoot/conflicts/fields/resolve', (CtlCall call) async {
    final SrsCtlTarget target = await srsCtlOpen(host, call);
    final SrsDbStore store = target.store;
    final SrsEntityKind kind = srsCtlEntityKind(call.requireString('kind'));
    final String entity = call.requireString('entity');
    final String key = call.requireString('key');
    final String keep = call.requireString('keep');
    if (keep != 'current' && keep != 'replaced') {
      throw CtlFailure.badRequest('keep 只能是 current / replaced：$keep');
    }
    SrsRegister? reg;
    for (final (SrsEntityKind k, String id, SrsRegister r)
        in await store.syncConflicts(entity: (kind: kind, id: entity))) {
      if (k == kind && id == entity && r.key == key) reg = r;
    }
    if (reg == null) {
      throw CtlFailure.notFound(
        '没有这项冲突：${kind.wire}/$entity/$key（srs conflicts 查看）',
      );
    }
    final Object? previous = reg.winner!.value;
    final Object? value = keep == 'current'
        ? previous
        : reg.visibleLosers.first.value;
    srsCtlUndo[call] = (await store.undoable(
      () => store.resolveConflict(kind, entity, key, value),
    )).$2;
    return <String, Object?>{
      'kind': kind.wire,
      'entity': entity,
      'key': key,
      'keep': keep,
      'value': value,
      'previous': previous,
    };
  }),
  // 重复笔记「合并」：把 absorb 并进 keep（复习历史并入保留卡、空字段补齐、标签取并集、被吸收者墓碑化）。
  CtlRoute.post('$kSrsCtlRoot/duplicates/merge', (CtlCall call) async {
    final SrsCtlTarget target = await srsCtlOpen(host, call);
    final SrsDbStore store = target.store;
    final String keep = call.requireString('keep');
    final List<String> absorb = <String>[
      for (final String id in call.stringList('absorb'))
        if (id != keep) id,
    ];
    if (absorb.isEmpty) {
      throw const CtlFailure.badRequest('absorb 至少给一条与 keep 不同的笔记');
    }
    final SrsMergeReport report;
    try {
      final (SrsMergeReport r, SrsEditUndo undo) = await store.undoable(
        () => store.mergeNotes(keepId: keep, absorbIds: absorb),
      );
      report = r;
      srsCtlUndo[call] = undo;
    } on SrsMergeRejected catch (e) {
      throw switch (e.reason) {
        SrsMergeRejectReason.noteMissing => CtlFailure.notFound(e.message),
        SrsMergeRejectReason.differentNoteTypes => CtlFailure.badRequest(
          e.message,
        ),
      };
    }
    final SrsNoteView? kept = await store.note(keep);
    return <String, Object?>{
      'keep': keep,
      'absorbed': absorb,
      'linkedCards': report.linkedCards,
      'unmatchedCards': report.unmatchedCards,
      if (kept != null) 'fields': kept.fields,
      if (kept != null) 'tags': kept.tags,
    };
  }),
  // 重复笔记「不是重复」：两两写 notDup 记录，之后不再建议这组。
  CtlRoute.post('$kSrsCtlRoot/duplicates/dismiss', (CtlCall call) async {
    final SrsCtlTarget target = await srsCtlOpen(host, call);
    final SrsDbStore store = target.store;
    final List<String> notes = call.stringList('notes').toSet().toList();
    if (notes.length < 2) {
      throw const CtlFailure.badRequest('notes 至少给两条笔记');
    }
    // 只问存不存在：读笔记缓存行，不物化（BUG-6013）。
    final Map<String, SrsNoteState> states = await store.noteStates(notes);
    for (final String id in notes) {
      if (states[id] == null) throw CtlFailure.notFound('没有这条笔记：$id');
    }
    srsCtlUndo[call] = (await store.undoable(
      () => store.dismissDuplicates(notes),
    )).$2;
    return <String, Object?>{'dismissed': notes};
  }),
  // 批量改笔记（浏览页批量菜单的「设置卡型 / 设置字段 / 查找替换」同一组引擎函数）。
  for (final SrsCtlNoteBatch op in SrsCtlNoteBatch.values)
    CtlRoute.post('$kSrsCtlRoot/notes/batch/${op.wire}', (CtlCall call) async {
      final SrsCtlTarget target = await srsCtlOpen(host, call);
      final SrsDbStore store = target.store;
      final (SrsNoteFieldPlan plan, Map<String, Object?> echo) =
          await srsCtlPlanNoteBatch(store, call, op);
      final bool dryRun = call.optBool('dryRun') ?? false;
      if (dryRun || plan.isEmpty) {
        return srsCtlNotePlanJson(plan, echo, dryRun: dryRun);
      }
      final SrsNoteFieldApplied applied = await srsApplyNoteFieldPlan(
        store,
        plan,
      );
      srsCtlUndo[call] = applied.undo;
      return srsCtlNotePlanJson(plan, echo, dryRun: false, applied: applied);
    }),
];

/// 这次调用写入的撤销凭据（按 [CtlCall] 实例挂，随调用对象回收；语义见
/// `package:fushi_engine/srs/srs_edit_undo.dart`）。撤销载荷（`srs_ctl_ops.dart`）从这里取：
/// 载荷 = 实际写下的改动与它们的 dot，不在执行前另算一遍；凭据也不进回给调用方 / 模型的结果。
final Expando<SrsEditUndo> srsCtlUndo = Expando<SrsEditUndo>('srsCtlUndo');

/// 三种批量改笔记（路由段名 = [wire]）。
enum SrsCtlNoteBatch {
  cardType('card-type'),
  setField('set-field'),
  findReplace('find-replace');

  const SrsCtlNoteBatch(this.wire);
  final String wire;
}

/// 一次批量改笔记最多处理的笔记数（防止一句宽泛的查询把整个库都改了）。
const int kSrsCtlBatchNoteLimit = 5000;

/// body / query 里的原样字符串（不 trim：查找替换与字段值里的空白有意义）。
String? _rawString(CtlCall call, String name) {
  final Object? raw = call.body[name] ?? call.query[name];
  return raw == null ? null : '$raw';
}

/// 批量目标：`notes`（笔记 id 数组）或查询（`q` / `field` / `deck`，与 `srs.notes.search`
/// 同一套）。两者都没给 → 400（不允许「不给条件 = 全库」）。
Future<List<String>> _batchTargets(SrsDbStore store, CtlCall call) async {
  final List<String> ids = call.stringList('notes');
  if (ids.isNotEmpty) {
    if (ids.length > kSrsCtlBatchNoteLimit) {
      throw CtlFailure.badRequest(
        '一次最多改 $kSrsCtlBatchNoteLimit 条笔记（给了 ${ids.length} 条）',
      );
    }
    return ids;
  }
  final String query = _browseQuery(call);
  if (query.isEmpty) {
    throw const CtlFailure.badRequest('给 notes（笔记 id）或 q / field / deck 查询条件');
  }
  final SrsBrowseResult result;
  try {
    result = await SrsBrowseSession(
      store,
    ).query(query: query, mode: SrsBrowseMode.notes);
  } on SrsSearchUnsupported catch (e) {
    throw CtlFailure.badRequest('搜索不合法：${e.reason}');
  }
  if (result.length > kSrsCtlBatchNoteLimit) {
    throw CtlFailure.badRequest(
      '查询命中 ${result.length} 条笔记，超过一次 $kSrsCtlBatchNoteLimit 条的上限；缩小查询再试',
    );
  }
  return <String>[
    for (final SrsBrowseRow r in await result.rows(0, result.length)) r.noteId,
  ];
}

/// 按 [call] 的参数算出 [op] 的修改计划（只读；路由里算一次，预演就到此为止）。
Future<(SrsNoteFieldPlan, Map<String, Object?>)> srsCtlPlanNoteBatch(
  SrsDbStore store,
  CtlCall call,
  SrsCtlNoteBatch op,
) async {
  switch (op) {
    case SrsCtlNoteBatch.cardType:
      final String raw = call.requireString('type');
      final CardType type =
          CardType.tryParse(raw) ??
          (throw CtlFailure.badRequest(
            'type 只能是 ${CardType.values.map((CardType t) => t.wire).join(' / ')}：$raw',
          ));
      final List<String> notes = await _batchTargets(store, call);
      return (
        await srsPlanCardType(store, notes, type),
        <String, Object?>{'type': type.wire},
      );
    case SrsCtlNoteBatch.setField:
      final String field = call.requireString('targetField');
      final String value = _rawString(call, 'value') ?? '';
      final List<String> notes = await _batchTargets(store, call);
      return (
        await srsPlanSetField(store, notes, field, value),
        <String, Object?>{'targetField': field, 'value': value},
      );
    case SrsCtlNoteBatch.findReplace:
      final String find = _rawString(call, 'find') ?? '';
      if (find.isEmpty) throw const CtlFailure.badRequest('find 缺失');
      final String replace = _rawString(call, 'replace') ?? '';
      final String? field = call.optString('targetField');
      final bool regex = call.optBool('regex') ?? false;
      final List<String> notes = await _batchTargets(store, call);
      try {
        return (
          await srsPlanFindReplace(
            store,
            notes,
            fieldName: field,
            find: find,
            replace: replace,
            regex: regex,
            caseSensitive: call.optBool('caseSensitive') ?? true,
          ),
          <String, Object?>{
            'find': find,
            'replace': replace,
            'targetField': ?field,
            'regex': regex,
          },
        );
      } on FormatException catch (e) {
        throw CtlFailure.badRequest('正则不合法：${e.message}');
      }
  }
}

/// 回给调用方的摘要：改动只给前 [kSrsCtlBatchSampleSize] 条样例（字段值截短），不把整批
/// HTML 塞给模型；完整的改动清单只进撤销快照。[applied] 非空 = 已落库：条数按实际写下的算，
/// `conflicts` = 计划之后又被改过、因而没写的笔记数。
Map<String, Object?> srsCtlNotePlanJson(
  SrsNoteFieldPlan plan,
  Map<String, Object?> echo, {
  required bool dryRun,
  SrsNoteFieldApplied? applied,
}) => <String, Object?>{
  ...echo,
  'dryRun': dryRun,
  'notes': applied?.noteCount ?? plan.noteCount,
  'fieldChanges': applied?.changes.length ?? plan.changes.length,
  if (applied != null && applied.conflicts > 0) 'conflicts': applied.conflicts,
  'unchanged': plan.unchanged,
  'skipped': plan.skipped.length,
  if (plan.skipped.isNotEmpty)
    'skippedSample': plan.skipped.take(kSrsCtlBatchSampleSize).toList(),
  if (plan.missing.isNotEmpty) 'missing': plan.missing,
  'sample': <Map<String, Object?>>[
    for (final SrsNoteFieldChange c in (applied?.changes ?? plan.changes).take(
      kSrsCtlBatchSampleSize,
    ))
      <String, Object?>{
        'note': c.noteId,
        'field': c.fieldName,
        'before': _clip(c.before),
        'after': _clip(c.after),
      },
  ],
};

/// 摘要里的改动样例条数。
const int kSrsCtlBatchSampleSize = 20;

String _clip(String s) => s.length <= 160 ? s : '${s.substring(0, 160)}…';

// ─────────────────────────────────────────────────────────────────────────
// 助手
// ─────────────────────────────────────────────────────────────────────────

/// 实体类型 wire 值（`deck` / `notetype` / `note` / `card` / `profile`）。
SrsEntityKind srsCtlEntityKind(String raw) =>
    SrsEntityKind.tryParse(raw) ??
    (throw CtlFailure.badRequest(
      'kind 只能是 ${SrsEntityKind.values.map((SrsEntityKind k) => k.wire).join(' / ')}：$raw',
    ));

/// 浏览查询：`q`（Anki 搜索语法）或 `field` + `q`（按字段包含，与浏览页字段下拉同一函数），
/// 再与 `deck`（牌组全名，含子牌组）取交。
String _browseQuery(CtlCall call) {
  final String text = call.optString('q') ?? '';
  final String? field = call.optString('field');
  final String? deck = call.optString('deck');
  return <String>[
    if (deck != null) srsDeckQuery(deck),
    if (field != null) srsFieldContainsQuery(field, text) else text,
  ].where((String s) => s.isNotEmpty).join(' ');
}

Map<String, Object?> _browseItemJson(SrsBrowseRow c, SrsBrowseMode mode) =>
    <String, Object?>{
      'noteId': c.noteId,
      if (mode == SrsBrowseMode.cards) 'cardId': c.cardId,
      'sortField': c.sortText,
      'noteType': c.noteTypeName,
      'deck': c.deckName,
      'tags': c.tags,
      if (mode == SrsBrowseMode.cards) ...<String, Object?>{
        'template': c.templateName,
        'queue': c.queue?.name,
        'dueInDays': c.dueInDays,
        // RWKV 回忆率排队的复习卡没有到期天数（null 不等于今天到期）：dueNow = RWKV 此刻会出。
        if (c.due case SrsBrowseDueByRecall(:final bool dueNow)) ...{
          'byRecall': true,
          'dueNow': dueNow,
        },
        'reps': c.reps,
        'lapses': c.lapses,
      } else
        'cards': c.cardCount,
    };

/// [byRecall]：复习卡所在牌组此刻按 RWKV 回忆率排队（[SrsDbStore.instantActiveFor]）。这时存下的 `dueDay`
/// 不排队、不给出去，免得调用方把它当到期日（浏览页曾因此把整个 RWKV 牌组显示成今天到期）；[recallDue] =
/// RWKV 此刻会不会出它（null = 不知道，不给 `dueNow`）。
Map<String, Object?> _cardJson(
  SrsCardCacheRow c,
  SrsDeckTree tree, {
  required bool byRecall,
  bool? recallDue,
}) => <String, Object?>{
  'id': c.id,
  'deck': tree[c.deckId] == null ? c.deckId : tree.fullName(c.deckId),
  'queue': c.queue,
  if (byRecall) 'byRecall': true,
  if (byRecall && recallDue != null) 'dueNow': recallDue,
  if (c.dueDay != null && !byRecall) 'dueDay': c.dueDay,
  if (c.dueAt != null) 'dueAt': c.dueAt,
  // 按回忆率排队的卡没有间隔：存下的 scheduledDays 是 FSRS 排的，RWKV 不按它出卡。
  if (!byRecall) 'intervalDays': c.scheduledDays,
  'reps': c.reps,
  'lapses': c.lapses,
  if (c.suspended) 'suspended': true,
  if (c.flag != 0) 'flag': c.flag,
};

Map<String, Object?> _editJson(SrsFieldEdit e) => <String, Object?>{
  'value': e.value,
  'device': e.dot.writerId,
  'at': e.hlc.physical,
};

/// 牌组参数：id 或全名。
String srsCtlResolveDeck(SrsDeckTree tree, String raw) {
  if (tree[raw] != null) return raw;
  for (final SrsDeckView d in tree.decks) {
    if (tree.fullName(d.id) == raw) return d.id;
  }
  throw CtlFailure.notFound('没有这个牌组：$raw（srs decks 查看）');
}

String _heldId(CtlCall call) {
  final String id = call.params['id']!;
  // 内核 conflict_id 是 32 个小写十六进制字符。拼错格式的路径仍报 404。
  if (!RegExp(r'^[0-9a-f]{32}$').hasMatch(id)) {
    throw CtlFailure.notFound('没有这项被扣住的删除：$id（srs conflicts 查看）');
  }
  return id;
}

Map<String, Object?> _alreadyResolved(String id) => <String, Object?>{
  'conflict': id,
  'alreadyResolved': true,
};

SrsEntityKind _heldKind(Map<String, Object?> held) =>
    SrsEntityKind.tryParse(held['entityKind'] as String?) ??
    (throw CtlFailure.conflict('冲突项的实体类型不认识：${held['entityKind']}'));

/// 冲突里实体的人读名（与冲突中心页同口径）：牌组全名 / 笔记（卡片按所属笔记）的第一个字段 /
/// 笔记类型名。
Future<String> srsCtlEntityLabel(
  SrsDbStore store,
  SrsDeckTree tree,
  SrsEntityKind? kind,
  String id,
) async {
  String firstField(SrsNoteView? n, SrsNoteTypeView? nt) {
    final SrsFieldDef? first = nt?.fields.firstOrNull;
    if (n == null || first == null) return '';
    return n.field(first.id).replaceAll(RegExp(r'<[^>]+>'), '').trim();
  }

  switch (kind) {
    case SrsEntityKind.deck:
      return tree[id] == null ? id : tree.fullName(id);
    case SrsEntityKind.card:
      final SrsCardDetail? d = await store.cardDetail(id);
      final String text = firstField(d?.note, d?.noteType);
      return text.isEmpty ? id : text;
    case SrsEntityKind.note:
      final SrsNoteView? n = await store.note(id);
      final String text = firstField(
        n,
        n == null ? null : await store.noteType(n.noteTypeId),
      );
      return text.isEmpty ? id : text;
    case SrsEntityKind.noteType:
      return (await store.noteType(id))?.name ?? id;
    case SrsEntityKind.profile:
      return 'profile';
    case null:
      return id;
  }
}
