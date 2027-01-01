import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_agent_route.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ai/ai_library_organize_assistant.dart';
import 'package:fushi_engine/media/collections/library_organize/library_organize_apply.dart';
import 'package:fushi_engine/media/collections/library_organize/library_organize_plan.dart';
import 'package:fushi_engine/media/collections/library_organize/library_organize_service.dart';

import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/ops/ctl_locked_works.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/i18n/strings.g.dart';

/// AI 整理库的控制通道路由（spec `docs/specs/2026-10-20-ai-library-organize-design.md`
/// §10.1）：CLI `library organize` / `organize-history` / `organize-undo`
/// （`packages/fushi_cli/lib/src/commands/library_commands.dart`）。
///
/// 与库页「AI 整理」按钮同一个引擎入口（`LibraryOrganizeService.run`，手动触发）；
/// 撤销与整理记录页同一个 [undoLibraryOrganizeRun]。「会发送什么」的同意：没在界面里
/// 同意过时要求请求带 `yes: true`（CLI 的 `--yes`），带了就记为同意。
const String kLibraryOrganizeCtlRoot = '/api/admin/library/organize';

List<CtlRoute> buildLibraryOrganizeCtlRoutes(OpContext context) =>
    buildLibraryOrganizeCtlRoutesFor(
      database: () => context.appModel.database,
      prefs: () => context.appModel.prefsRepo,
      nameLanguage: () => context.appModel.appLocale.toLanguageTag(),
      gates: context.gates,
    );

/// 路由表本体：依赖按回调注入，测试不必起 [OpContext]。
List<CtlRoute> buildLibraryOrganizeCtlRoutesFor({
  required FushiDatabase Function() database,
  required PreferencesRepository Function() prefs,
  required String Function() nameLanguage,
  required OpGates gates,
  LibraryOrganizeService Function()? serviceOverride,
}) {
  return <CtlRoute>[
    CtlRoute.post(
      kLibraryOrganizeCtlRoot,
      prepare: (CtlCall call) {
        // 域写错先回 400，再看只读。
        _domain(call.requireString('domain'));
        return call;
      },
      availabilityFor: gates.writes,
      (CtlCall call) async {
        final CollectionShelfDomain domain = _domain(
          call.requireString('domain'),
        );
        final PreferencesRepository p = prefs();
        // AI 库管家（spec 2026-11-18 §3）经这条路由跑 ①②：`rulesOnly` = 只跑不花钱
        // 的规则那一步（没指派提供商 / 碰到单趟请求上限），不发 AI 请求，也就不需要
        // 「会发送什么」的同意；`trigger=auto` = 自动路径门槛（只落高置信）；
        // `entryKeys` = 只看这些条目（增量水位之后的新条目）。
        final bool rulesOnly = call.optBool('rulesOnly') == true;
        final OrganizeTrigger trigger = call.optString('trigger') == 'auto'
            ? OrganizeTrigger.auto
            : OrganizeTrigger.manual;
        // 点名的条目里上锁（未解锁）的当作不在库里：整理器对认不出的键本来就略过。
        final MediaVisibility visibility = await MediaVisibility.load(
          database(),
        );
        final List<String> entryKeys = <String>[
          for (final String key in call.stringList('entryKeys'))
            // 成员行键是 `mediaType NUL entryKey`（[LibraryOrganizeFacts]）。
            if (!visibility.hidesWork(
              key: key.substring(key.lastIndexOf('\u0000') + 1),
            ))
              key,
        ];
        if (!rulesOnly && resolveLibraryOrganizeAiProvider(p) == null) {
          throw const CtlFailure.rejected(
            '没有给「AI 整理库」指派提供商（或 AI 模块已关闭）：先在 设置 › 模型 › LLM 里指派',
          );
        }
        // 交给外部 AI 自己做时什么都不发给提供商，不需要「会发送什么」的同意。
        if (!rulesOnly &&
            !aiFeatureHandedToAgent(AiFeature.libraryOrganize) &&
            !p.libraryOrganizeConsented) {
          if (call.optBool('yes') != true) {
            throw const CtlFailure.rejected(
              '会把标题、作者或品牌、年份和视频文件夹名发给 AI 提供商（可能计费）；'
              '确认后加 --yes 再运行',
            );
          }
          await p.setLibraryOrganizeConsented(true);
        }
        final LibraryOrganizeService service =
            serviceOverride?.call() ??
            LibraryOrganizeService(
              db: database(),
              settings: p,
              nameLanguage: nameLanguage(),
              videoTagPrefix: t.library_organize_series_tag_prefix,
              allowedRejectedKeys: () => p.libraryOrganizeAllowedKeys,
            );
        final LibraryOrganizeResult r = await service.run(
          domain,
          trigger: trigger,
          onlyEntryKeys: call.body.containsKey('entryKeys')
              ? entryKeys.toSet()
              : null,
          rulesOnly: rulesOnly,
        );
        return ctlWriteOutcome(
          <String, Object?>{
            'status': r.status.name,
            'runId': r.runId,
            'changes': r.changes,
            'proposals': r.proposals,
            'requests': r.requests,
            if (r.error != null)
              // 只有失败那一种带原文，其余是固定短码。
              'error': r.status == LibraryOrganizeStatus.failed
                  ? (await CtlLockedWorks.load(database())).batchText(r.error)
                  : r.error,
            if (r.handedOver.isNotEmpty) 'handedOver': r.handedOver.toList(),
          },
          failed: r.status == LibraryOrganizeStatus.failed && r.changes == 0,
          partial: r.status == LibraryOrganizeStatus.failed,
        );
      },
    ),
    CtlRoute.get('$kLibraryOrganizeCtlRoot/runs', (CtlCall call) async {
      final int limit = (call.optInt('limit') ?? 20).clamp(1, 200);
      final CtlLockedWorks locked = await CtlLockedWorks.load(database());
      return <String, Object?>{
        'runs': <Object?>[
          for (final ({
                LibraryOrganizeRunRow run,
                List<LibraryOrganizeChangeRow> changes,
              })
              h
              in await loadLibraryOrganizeHistory(database(), limit: limit))
            <String, Object?>{
              'id': h.run.id,
              'domain': h.run.domain,
              'trigger': h.run.trigger,
              'status': h.run.status,
              'startedAt': h.run.startedAt,
              'requests': h.run.requestCount,
              if (h.run.error != null)
                'error': h.run.status == LibraryOrganizeStatus.failed.name
                    ? locked.batchText(h.run.error)
                    : h.run.error,
              'changes': <Object?>[
                for (final LibraryOrganizeChangeRow c in h.changes)
                  // 动了上锁作品的那一条照列，不说是哪部、归进了哪个合集。
                  locked.row(<String, Object?>{
                    'id': c.id,
                    'kind': c.kind,
                    'collection': c.collectionName,
                    'source': c.source,
                    'confidence': c.confidence,
                    'undone': c.undoneAt != null,
                  }, hidden: locked.names(libraryOrganizeChangePayload(c))),
              ],
            },
        ],
      };
    }),
    CtlRoute.post(
      '$kLibraryOrganizeCtlRoot/runs/:id/undo',
      prepare: (CtlCall call) {
        _runId(call);
        return call;
      },
      availabilityFor: gates.writes,
      (CtlCall call) async {
        final int id = _runId(call);
        return <String, Object?>{
          'undone': await undoLibraryOrganizeRun(database(), id),
        };
      },
    ),
    // 待确认的合集级建议（AI 库管家设计稿 §8：用户合集的合并 / 改名 / 移出成员；
    // 用户 2026-11-24 拍板：动用户合集一律等用户同意 / 这次不 / 永远不）。
    CtlRoute.get('$kLibraryOrganizeCtlRoot/proposals', (CtlCall call) async {
      final CtlLockedWorks locked = await CtlLockedWorks.load(database());
      return <String, Object?>{
        'proposals': <Object?>[
          for (final LibraryOrganizeProposalView p
              in await loadLibraryOrganizeProposals(
                database(),
                pendingOnly: call.optBool('all') != true,
              ))
            locked.row(p.toJson(), keep: const <String>{'reasonCode'}),
        ],
      };
    }),
    CtlRoute.post(
      '$kLibraryOrganizeCtlRoot/proposals/:id/accept',
      prepare: _checkProposalId,
      availabilityFor: gates.writes,
      (CtlCall call) =>
          _resolveProposal(call, database, OrganizeProposalDecision.accept),
    ),
    // 「这次不」：设备本地暂缓 [kOrganizeProposalDeferDuration]。
    CtlRoute.post(
      '$kLibraryOrganizeCtlRoot/proposals/:id/defer',
      prepare: _checkProposalId,
      availabilityFor: gates.writes,
      (CtlCall call) =>
          _resolveProposal(call, database, OrganizeProposalDecision.defer),
    ),
    // 「永远不」（路径沿用 reject）：记为拒绝并钉住相关成员。
    CtlRoute.post(
      '$kLibraryOrganizeCtlRoot/proposals/:id/reject',
      prepare: _checkProposalId,
      availabilityFor: gates.writes,
      (CtlCall call) => _resolveProposal(
        call,
        database,
        OrganizeProposalDecision.rejectForever,
      ),
    ),
    // 撤销一条已接受的建议，建议回到等确认。
    CtlRoute.post(
      '$kLibraryOrganizeCtlRoot/proposals/:id/undo',
      prepare: _checkProposalId,
      availabilityFor: gates.writes,
      (CtlCall call) async {
        final int id = _proposalId(call);
        if (!await undoLibraryOrganizeProposal(database(), id)) {
          throw const CtlFailure.notFound('没有这条已接受、还能撤销的建议');
        }
        return <String, Object?>{
          'id': id,
          'state': OrganizeProposalState.pending.name,
        };
      },
    ),
  ];
}

int _runId(CtlCall call) {
  final int? id = int.tryParse(call.params['id'] ?? '');
  if (id == null || id <= 0) {
    throw const CtlFailure.badRequest('整理记录 id 必须是正整数');
  }
  return id;
}

int _proposalId(CtlCall call) {
  final int? id = int.tryParse(call.params['id'] ?? '');
  if (id == null || id <= 0) {
    throw const CtlFailure.badRequest('建议 id 必须是正整数');
  }
  return id;
}

/// 路由的 `prepare`：建议 id 写错先回 400，再看只读。
CtlCall _checkProposalId(CtlCall call) {
  _proposalId(call);
  return call;
}

Future<Map<String, Object?>> _resolveProposal(
  CtlCall call,
  FushiDatabase Function() database,
  OrganizeProposalDecision decision,
) async {
  final int id = _proposalId(call);
  final OrganizeProposalState? state = await resolveLibraryOrganizeProposal(
    database(),
    id,
    decision: decision,
  );
  if (state == null) {
    throw const CtlFailure.notFound('没有这条待确认建议（或已处理过）');
  }
  return <String, Object?>{'id': id, 'state': state.name};
}

CollectionShelfDomain _domain(String raw) {
  for (final CollectionShelfDomain d in CollectionShelfDomain.values) {
    if (d.name == raw) return d;
  }
  throw CtlFailure.badRequest(
    'domain 只能是 ${CollectionShelfDomain.values.map((CollectionShelfDomain d) => d.name).join(' / ')}：$raw',
  );
}
