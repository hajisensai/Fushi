import 'package:drift/drift.dart';
import 'package:fushi_cli/fushi_cli.dart' show AiWriteBack;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ai/ai_agent_route.dart';
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/ai_library_organize_assistant.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/ai/ai_settings.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/foundation/work_cancel.dart';
import 'package:fushi_engine/media/collections/library_organize/library_organize_apply.dart';
import 'package:fushi_engine/media/collections/library_organize/library_organize_facts.dart';
import 'package:fushi_engine/media/collections/library_organize/library_organize_plan.dart';
import 'package:fushi_engine/media/collections/library_organize/organize_convergence.dart';
import 'package:fushi_engine/media/library_agent/library_changeset.dart'
    show LibraryChangeSkip;
import 'package:fushi_engine/media/video/video_filename_parser.dart';

/// 一次整理的结论。
enum LibraryOrganizeStatus {
  /// 跑完（可能一处也没改）。
  done,

  /// 没指派提供商 / AI 模块关闭：没发请求，只做了规则那一步。
  noProvider,

  /// 要问 AI 的交给了外部 AI（[LibraryOrganizeResult.handedOver]）：规则那一步做完了，这些
  /// 条目还没有结论。
  handedOver,

  /// 用户取消：已完成的批次保留。
  cancelled,

  /// 某批请求失败（[LibraryOrganizeResult.error] 是脱敏短码）：已完成的批次保留。
  failed,
}

class LibraryOrganizeResult {
  const LibraryOrganizeResult({
    required this.status,
    required this.runId,
    required this.changes,
    required this.requests,
    this.error,
    this.touchedCollectionIds = const <int>{},
    this.proposals = 0,
    this.handedOver = const <String>{},
  });

  final LibraryOrganizeStatus status;

  /// 整理记录里的这一次；没落任何东西时也有（状态写成 skipped / failed）。
  final int runId;

  /// 落了几处改动（不含待确认建议）。
  final int changes;

  /// 这次新产出的待用户确认的合集级建议数。AI 管库 v3（§2.2）起 AI 的合并 / 改名
  /// 直接执行、不再产出建议；只剩收敛想把同键的用户合集并掉时记的合并建议（用户
  /// 2026-11-24 拍板：动用户合集要用户显式同意）。
  final int proposals;
  final int requests;

  /// 交给外部 AI、还没有结论的条目（`<mediaType>:<entryKey>`，与 `library.map` 的引用
  /// 相同）。
  final Set<String> handedOver;
  final String? error;
  final Set<int> touchedCollectionIds;
}

/// 编排一次整理（spec §4）：规则成组 → 分块问 AI → 逐块裁决落盘 → 收敛。
///
/// 每块落盘一次：中途失败 / 取消时已完成的块保留（每处都在整理记录里、可撤销）。
///
/// 自动整理不设本地请求次数上限（2026-11 用户拍板删掉「每库每天 5 次」）：请求
/// 频率由 [AiChatClient] 里按提供商排队的限速兜底（`requestsPerMinute`、429 /
/// `Retry-After` 退避）；限速重试仍失败的那一块以 [LibraryOrganizeStatus.failed]
/// 收场，水位不推进，下一轮接着整理。
class LibraryOrganizeService {
  LibraryOrganizeService({
    required this.db,
    required this.settings,
    required this.nameLanguage,
    required this.videoTagPrefix,
    AiChatClient Function()? clientFactory,
    DateTime Function()? clock,
    Set<String> Function()? allowedRejectedKeys,
  }) : _clientFactory =
           clientFactory ??
           (() => AiChatClient(
             feature: AiFeature.libraryOrganize,
             cancelled: currentWorkCancelled,
           )),
       _clock = clock ?? DateTime.now,
       _allowed = allowedRejectedKeys ?? (() => const <String>{});

  final FushiDatabase db;
  final AiSettingsSource settings;

  /// 新合集名的语言（BCP-47）。
  final String nameLanguage;

  /// 视频系列标签前缀（UI 语言，如 `系列:`）。
  final String videoTagPrefix;
  final AiChatClient Function() _clientFactory;
  final DateTime Function() _clock;

  /// 设备本地「允许再次建议」的分组键（app 偏好；服务端没有）。
  final Set<String> Function() _allowed;

  Future<LibraryOrganizeFacts> _facts(
    CollectionShelfDomain domain,
    Set<String>? onlyEntryKeys,
  ) => loadLibraryOrganizeFacts(
    db,
    domain,
    onlyEntryKeys: onlyEntryKeys,
    allowedKeys: _allowed(),
  );

  /// 交给外部 AI 时：问的是哪些条目、答案写回哪里。
  static AiAskTarget askTarget(
    CollectionShelfDomain domain,
    OrganizeChunk chunk,
  ) => AiAskTarget(
    subject: <String, Object?>{
      'domain': domain.name,
      // 请求里的条目下标与 `C<n>` 只在这一问里有效，写回要用库里的引用。
      'items': <String, Object?>{
        for (final (int i, OrganizeEntry e) in chunk.entries.indexed)
          '$i': organizeEntryRef(e.memberKey),
      },
      'collections': <String, Object?>{
        for (final (int i, OrganizeCollectionFact c)
            in chunk.collections.indexed)
          chunk.collectionIdOf(i): 'C${c.id}',
      },
    },
    note:
        'Item numbers and C<n> in data are local to this question: write '
        'back with the refs in subject.items / subject.collections. Items '
        'that should stay as they are: ai.pending.done.',
    keys: <String>{
      for (final OrganizeEntry e in chunk.entries)
        organizeEntryRef(e.memberKey),
    },
    answeredBy: _answered,
    writeBack: <Map<String, Object?>>[
      <String, Object?>{
        'op': 'library.map',
        // library.map 每个库页一个视图，名字与库页域相同。
        'args': <String, Object?>{'view': domain.name},
      },
      const <String, Object?>{
        'op': 'library.changes.apply',
        'args': <String, Object?>{
          'changes': '<list of {op, why, ...} with refs from subject>',
        },
      },
    ],
  );

  /// 变更集里真正动了的条目，和本来就已经是那样的（`exists`，含整条没有效果的）。被钉住、
  /// 用户否决过、认不出引用的那些还没有结论。
  static Iterable<String> _answered(AiWriteBack write) sync* {
    if (write.op != 'library.changes.apply') return;
    for (final Map<String, Object?> change in write.rows('applied')) {
      yield* write.refs(change['items']);
    }
    for (final Map<String, Object?> change in <Map<String, Object?>>[
      ...write.rows('applied'),
      ...write.rows('skipped'),
    ]) {
      final Object? skipped = change['itemsSkipped'];
      if (skipped is! List) continue;
      for (final Object? item in skipped) {
        if (item is Map && item['reason'] == LibraryChangeSkip.exists) {
          yield '${item['ref']}';
        }
      }
    }
  }

  AiProviderConfig? get provider => resolveLibraryOrganizeAiProvider(settings);

  Future<LibraryOrganizeResult> run(
    CollectionShelfDomain domain, {
    required OrganizeTrigger trigger,
    Set<String>? onlyEntryKeys,
    void Function(int done, int total)? onProgress,
    WorkCancelToken? cancel,
    bool rulesOnly = false,
  }) => runCancellableWork(
    cancel?.whenCancelled,
    () => _run(
      domain,
      trigger: trigger,
      onlyEntryKeys: onlyEntryKeys,
      onProgress: onProgress,
      cancel: cancel,
      rulesOnly: rulesOnly,
    ),
  );

  Future<LibraryOrganizeResult> _run(
    CollectionShelfDomain domain, {
    required OrganizeTrigger trigger,
    required Set<String>? onlyEntryKeys,
    required void Function(int done, int total)? onProgress,
    required WorkCancelToken? cancel,
    required bool rulesOnly,
  }) async {
    // [rulesOnly]：只跑不花钱的规则那一步（AI 库管家碰到单趟请求上限时用），结论
    // 与没指派提供商相同（[LibraryOrganizeStatus.noProvider]），错误短码 `rules_only`。
    final AiProviderConfig? useProvider = rulesOnly ? null : provider;
    final int runId = await db
        .into(db.libraryOrganizeRuns)
        .insert(
          LibraryOrganizeRunsCompanion.insert(
            domain: domain.name,
            trigger: trigger.name,
            startedAt: _clock().millisecondsSinceEpoch,
            status: 'running',
            providerName: Value<String>(useProvider?.name ?? ''),
            model: Value<String>(useProvider?.model ?? ''),
          ),
        );
    int changes = 0;
    int proposals = 0;
    int requests = 0;
    int inputTokens = 0;
    int outputTokens = 0;
    final Set<int> touched = <int>{};
    final Set<String> handedOver = <String>{};
    LibraryOrganizeStatus status = LibraryOrganizeStatus.done;
    String? error;

    Future<int> countChanges() async =>
        (await (db.select(db.libraryOrganizeChanges)..where(
                  (t) =>
                      t.runId.equals(runId) &
                      t.kind.equals(kLibraryOrganizeProposalKind).not(),
                ))
                .get())
            .length;

    // 运行记录收尾（成功、业务失败、上抛前都要写，不留停在 running 的记录）。
    Future<void> finishRun() async {
      await (db.update(
        db.libraryOrganizeRuns,
      )..where((t) => t.id.equals(runId))).write(
        LibraryOrganizeRunsCompanion(
          finishedAt: Value<int?>(_clock().millisecondsSinceEpoch),
          // 只有每一块都处理完才是 done——自动整理的水位只认 done（见
          // [lastCompletedAutoRunStartedAt]），中途被失败 / 取消截断的那批新条目
          // 下一轮还会再看。
          status: Value<String>(switch (status) {
            LibraryOrganizeStatus.done => 'done',
            LibraryOrganizeStatus.cancelled => 'cancelled',
            LibraryOrganizeStatus.failed => 'failed',
            LibraryOrganizeStatus.noProvider ||
            LibraryOrganizeStatus.handedOver => 'skipped',
          }),
          requestCount: Value<int>(requests),
          inputTokens: Value<int>(inputTokens),
          outputTokens: Value<int>(outputTokens),
          error: Value<String?>(error),
        ),
      );
    }

    try {
      // ① 规则：刮到同一个作品的散条目成组（不花钱，没提供商也做）。
      LibraryOrganizeFacts facts = await _facts(domain, onlyEntryKeys);
      touched.addAll(
        await applyOrganizeActions(
          db,
          runId: runId,
          actions: planFromRules(facts: facts, nameOf: _ruleGroupName),
        ),
      );

      // ② AI。
      if (useProvider == null) {
        status = LibraryOrganizeStatus.noProvider;
        error = rulesOnly ? 'rules_only' : 'provider_not_configured';
      } else {
        facts = await _facts(domain, onlyEntryKeys);
        final List<List<String>> plan = chunkOrganizeEntries(facts.entries);
        final AiChatClient client = _clientFactory();
        try {
          for (int i = 0; i < plan.length; i++) {
            if (cancel?.isCancelled ?? false) {
              status = LibraryOrganizeStatus.cancelled;
              break;
            }
            onProgress?.call(i, plan.length);
            // 上一块可能建了合集、改了名字占用：每块重读一次。
            facts = await _facts(domain, onlyEntryKeys);
            final OrganizeChunk? chunk = buildOrganizeChunk(facts, plan[i]);
            if (chunk == null) continue;
            final AiLibraryOrganizeResponse response;
            try {
              response = await askTarget(domain, chunk).run(
                () => requestAiLibraryOrganize(
                  client: client,
                  provider: useProvider,
                  request: organizeRequestOf(facts, chunk, nameLanguage),
                ),
              );
            } on AiChatFailure catch (failure) {
              // 这一块交给外部 AI 判断（已随 `aiPending` 交出去）：没发请求，也不是失败，
              // 接着出下一块的问题。
              if (failure.handedToAgent) {
                handedOver.addAll(<String>[
                  for (final OrganizeEntry e in chunk.entries)
                    organizeEntryRef(e.memberKey),
                ]);
                continue;
              }
              requests++;
              // 在途的请求随取消一起放弃：是取消，不是这一块失败。外层的工作（库管家
              // 经操作目录跑这里）取消时没有 [cancel]，只看得到这个短码。
              if (failure.message == kAiCancelledCode) {
                status = LibraryOrganizeStatus.cancelled;
                break;
              }
              status = LibraryOrganizeStatus.failed;
              error = failure.message;
              break;
            }
            requests++;
            inputTokens += response.usage?.inputTokens ?? 0;
            outputTokens += response.usage?.outputTokens ?? 0;
            final AiOrganizeReply? reply = response.reply;
            if (reply == null) {
              engineLog.logDiagnostic(
                'libraryOrganize',
                'run $runId chunk $i: reply failed validation; skipped',
              );
              continue;
            }
            final OrganizePlan verdict = planOrganizeReply(
              facts: facts,
              chunk: chunk,
              reply: reply,
              trigger: trigger,
              tagPrefix: videoTagPrefix,
            );
            touched.addAll(
              await applyOrganizeActions(
                db,
                runId: runId,
                actions: verdict.actions,
              ),
            );
          }
          if (status == LibraryOrganizeStatus.done) {
            onProgress?.call(plan.length, plan.length);
            if (handedOver.isNotEmpty) {
              status = LibraryOrganizeStatus.handedOver;
              error = kAiHandedToAgentCode;
            }
          }
        } finally {
          client.close();
        }
      }
      // ③ 本机同系列整理器合集合成一个（与同步后同一套收敛规划），并记进这次的整理
      // 记录——撤销整次整理时这些合并也能还原。
      // 同组里别的用户合集不并，记成待确认的合并建议（用户 2026-11-24 拍板）。
      final ConvergencePlan convergence = planOrganizeConvergenceWithProposals(
        await loadConvergenceCollections(db),
      );
      proposals = await recordOrganizeProposals(
        db,
        runId: runId,
        proposals: convergenceOrganizeProposals(convergence.proposals),
      );
      touched.addAll(
        await applyOrganizeActions(
          db,
          runId: runId,
          actions: <OrganizeAction>[
            for (final ConvergenceMerge m in convergence.merges)
              OrganizeAction(
                kind: OrganizeActionKind.merge,
                source: 'rule',
                confidence: AiOrganizeConfidence.high,
                targetCollectionId: m.targetId,
                sourceCollectionIds: m.sourceIds,
              ),
          ],
        ),
      );
      changes = await countChanges();
    } on Exception catch (e, stack) {
      engineLog.log('libraryOrganize.run', e, stack);
      status = LibraryOrganizeStatus.failed;
      error ??= 'internal_error';
      changes = await countChanges();
    } on Error {
      // 原生库加载失败（硬依赖）与程序错误原样上抛（BUG-5813），但运行记录先收尾成
      // failed：不留一条永远停在 running 的记录。
      status = LibraryOrganizeStatus.failed;
      error ??= 'internal_error';
      await finishRun();
      rethrow;
    }

    await finishRun();
    return LibraryOrganizeResult(
      status: status,
      runId: runId,
      changes: changes,
      proposals: proposals,
      requests: requests,
      error: error,
      touchedCollectionIds: touched,
      handedOver: handedOver,
    );
  }

  /// [domain] 上最近一次**跑完**（status = done，每一块都处理了）的自动整理的开始
  /// 时刻；没有返回 null。自动整理只看此后新入库的条目——被失败 / 取消截断的
  /// 那次不推进水位，没处理到的条目下一轮还在。
  Future<int?> lastCompletedAutoRunStartedAt(
    CollectionShelfDomain domain,
  ) async {
    final LibraryOrganizeRunRow? row =
        await (db.select(db.libraryOrganizeRuns)
              ..where(
                (t) =>
                    t.domain.equals(domain.name) &
                    t.trigger.equals(OrganizeTrigger.auto.name) &
                    t.status.equals('done'),
              )
              ..orderBy(<OrderClauseGenerator<$LibraryOrganizeRunsTable>>[
                (t) => OrderingTerm.desc(t.startedAt),
              ])
              ..limit(1))
            .getSingleOrNull();
    return row?.startedAt;
  }
}

/// 成员行键（`mediaType NUL entryKey`）→ 操作目录里的条目引用（`<mediaType>:<entryKey>`）。
String organizeEntryRef(String memberKey) =>
    memberKey.replaceFirst('\u0000', ':');

/// 规则成组的名字：视频取刮削作品标题，否则取第一条标题的系列主干。
String _ruleGroupName(List<OrganizeEntry> members) {
  for (final OrganizeEntry e in members) {
    final String? t = e.groupTitle;
    if (t != null && t.trim().isNotEmpty) return t.trim();
  }
  return parseVideoFilename(members.first.item.title).series;
}

/// 把条目分块（每块 ≤ [kAiOrganizeMaxItemsPerRequest]）：按折叠后的标题排序再切，
/// 同前缀的系列天然落在同一块；同一个整理器合集的成员尽量不拆开。返回每块的成员行键。
List<List<String>> chunkOrganizeEntries(List<OrganizeEntry> entries) {
  final List<OrganizeEntry> sorted = List<OrganizeEntry>.of(entries)
    ..sort((OrganizeEntry a, OrganizeEntry b) {
      // 同一合集的成员挨着放（按合集里最小标题作排序锚）。
      final int c = foldMediaTitle(
        a.item.title,
      ).compareTo(foldMediaTitle(b.item.title));
      return c != 0 ? c : a.memberKey.compareTo(b.memberKey);
    });
  final List<List<String>> out = <List<String>>[];
  List<String> current = <String>[];
  for (final OrganizeEntry e in sorted) {
    if (current.length >= kAiOrganizeMaxItemsPerRequest) {
      out.add(current);
      current = <String>[];
    }
    current.add(e.memberKey);
  }
  if (current.isNotEmpty) out.add(current);
  return out;
}

/// 用当前事实把一块成员行键还原成请求块：条目 + 合集。本域合集不超过
/// [kAiOrganizeMaxCollectionsPerRequest] 个时全部带上——跨语言 / 繁简不同的合集名与块内
/// 标题未必有共同字，正是要 AI 认的；超过时先带成员所在的整理器合集，再按与块内标题
/// 共有二字组的多少取前若干。块里的条目都已不在（被删 / 进了用户合集）时返回 null。
OrganizeChunk? buildOrganizeChunk(
  LibraryOrganizeFacts facts,
  List<String> memberKeys,
) {
  final Set<String> wanted = memberKeys.toSet();
  final List<OrganizeEntry> entries = <OrganizeEntry>[
    for (final OrganizeEntry e in facts.entries)
      if (wanted.contains(e.memberKey)) e,
  ];
  if (entries.isEmpty) return null;
  if (facts.collections.length <= kAiOrganizeMaxCollectionsPerRequest) {
    return OrganizeChunk(entries: entries, collections: facts.collections);
  }
  final Set<int> required = <int>{
    for (final OrganizeEntry e in entries) ...e.memberOf,
  };
  final Set<String> grams = <String>{
    for (final OrganizeEntry e in entries) ..._bigrams(e.item.title),
  };
  final List<(OrganizeCollectionFact, int)> scored =
      <(OrganizeCollectionFact, int)>[
        for (final OrganizeCollectionFact c in facts.collections)
          if (!required.contains(c.id))
            (c, _bigrams(c.name).where(grams.contains).length),
      ]..sort((
        (OrganizeCollectionFact, int) a,
        (OrganizeCollectionFact, int) b,
      ) {
        final int c = b.$2.compareTo(a.$2);
        return c != 0 ? c : a.$1.id.compareTo(b.$1.id);
      });
  final List<OrganizeCollectionFact> collections = <OrganizeCollectionFact>[
    for (final OrganizeCollectionFact c in facts.collections)
      if (required.contains(c.id)) c,
    for (final (OrganizeCollectionFact, int) s in scored) s.$1,
  ].take(kAiOrganizeMaxCollectionsPerRequest).toList();
  return OrganizeChunk(entries: entries, collections: collections);
}

Set<String> _bigrams(String title) {
  final List<int> r = foldMediaTitle(title).runes.toList();
  if (r.length < 2) return <String>{if (r.isNotEmpty) String.fromCharCodes(r)};
  return <String>{
    for (int i = 0; i + 1 < r.length; i++)
      String.fromCharCodes(r.sublist(i, i + 2)),
  };
}

/// 一块 → AI 请求（条目的 `in` 改写成块内合集编号）。
AiLibraryOrganizeRequest organizeRequestOf(
  LibraryOrganizeFacts facts,
  OrganizeChunk chunk,
  String nameLanguage,
) {
  final Map<int, String> cid = <int, String>{
    for (int n = 0; n < chunk.collections.length; n++)
      chunk.collections[n].id: chunk.collectionIdOf(n),
  };
  return AiLibraryOrganizeRequest(
    domain: facts.domain.name,
    nameLanguage: nameLanguage,
    knownKeys: <String>[
      for (final OrganizeCollectionFact c in chunk.collections)
        if (c.organizeKey != null) c.organizeKey!,
    ],
    rejected: <({String key, String name})>[
      for (final String k in facts.rejectedKeys.toList()..sort())
        (key: k, name: facts.rejectedNames[k] ?? ''),
    ].take(100).toList(),
    collections: <AiOrganizeCollection>[
      for (int n = 0; n < chunk.collections.length; n++)
        AiOrganizeCollection(
          id: chunk.collectionIdOf(n),
          name: chunk.collections[n].name,
          memberCount: chunk.collections[n].memberKeys.length,
          sampleTitles: chunk.collections[n].sampleTitles,
          userOwned: chunk.collections[n].origin == CollectionOrigin.user,
          folder: chunk.collections[n].isFolder,
          organizeKey: chunk.collections[n].organizeKey,
        ),
    ],
    items: <AiOrganizeItem>[
      for (final OrganizeEntry e in chunk.entries)
        AiOrganizeItem(
          title: e.item.title,
          creator: e.item.creator,
          year: e.item.year,
          folder: e.item.folder,
          season: e.item.season,
          episode: e.item.episode,
          inCollections: <String>[
            for (final int id in e.memberOf)
              if (cid[id] case final String c) c,
          ],
          pinnedIn: <String>[
            for (final OrganizeCollectionFact c in chunk.collections)
              if (c.pinnedMemberKeys.contains(e.memberKey)) cid[c.id]!,
          ],
          evictedFrom: <String>[
            for (final OrganizeCollectionFact c in chunk.collections)
              if (c.aiEvictedMemberKeys.contains(e.memberKey)) cid[c.id]!,
          ],
        ),
    ],
  );
}
