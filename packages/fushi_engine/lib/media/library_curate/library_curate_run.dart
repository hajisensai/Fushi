/// AI 库管家的运行记录、水位与本机状态（spec
/// `docs/specs/2026-11-18-ai-library-curator-design.md` §3 / §9）。
///
/// 纯数据 + JSON：app 存进设备本地偏好（`library_curate_state`），无头服务端存进数据
/// 目录里的一个 JSON 文件。**不落库、不同步**：库管家的每一处写入本身都经操作目录
/// 记进 `ai_agent_actions`（会话 id `curator:<runId>`），这里只记「这一趟跑了哪些阶段、
/// 各阶段什么结论」与增量水位。
library;

import 'dart:convert';

/// 一趟是谁触发的。
enum LibraryCurateTrigger {
  /// 入库 / 扫描后去抖自动跑（没有人看着：只落高置信，有单趟请求上限）。
  auto,

  /// 用户手动「立即整理」/ AI 助手技能 / CLI（中置信也生效，不设请求上限）。
  manual;

  static LibraryCurateTrigger parse(String raw) => switch (raw) {
    'auto' => LibraryCurateTrigger.auto,
    _ => LibraryCurateTrigger.manual,
  };
}

/// 编排的阶段（spec §3 的 ①～⑤；① 规则归组与 ② AI 归合集在
/// `library.organize.run` 里是同一次调用，按书架域拆成四段）。顺序即执行顺序。
enum LibraryCurateStage {
  organizeBooks('organize.books'),
  organizeManga('organize.manga'),
  organizeVideo('organize.video'),
  organizeGames('organize.games'),

  /// 视频摆放纠正（spec §15.2）：挂在某部剧特别篇（第 0 季）下的电影长度文件拆成
  /// 独立作品，再按电影识别。排在 ③ 之前：拆出来的文件要先成为作品单元。
  videoStructure('video.structure'),

  /// ③ 认身份 + 刮削（视频待确认作品）。
  scrape('scrape'),

  /// ③ 书 / 漫画刮削（缺元数据的书，系列按合集查一次）。
  scrapeBooks('scrape.books'),

  /// ③ 游戏刮削（没有资料源快照的游戏）。
  scrapeGames('scrape.games'),

  /// ④ 跨媒体关系推断（视频合集 / 书 / 游戏端点）。
  links('links'),

  /// ④ 的音乐部分（全库批量：专辑 / 曲目 → 动画合集 / 游戏）。
  music('music'),

  /// ⑤ 作品层重算（纯派生，不写库）。
  works('works');

  const LibraryCurateStage(this.wire);

  final String wire;

  static LibraryCurateStage? tryParse(String raw) {
    for (final LibraryCurateStage s in values) {
      if (s.wire == raw) return s;
    }
    return null;
  }
}

/// 一个阶段的结论。
enum LibraryCurateStageStatus {
  /// 该做的全做完（推进这一阶段的水位）。
  done,

  /// 做了一部分：AI 那一步没指派提供商只跑了规则、碰到单趟请求上限、或部分条目
  /// 失败。水位不推进，没处理到的下一趟接着做（已处理的记进进度，不重做）。
  partial,

  /// 一点没做：所需操作当前不可用（模块关 / 平台 / 合规门）或需要的 AI 没指派。
  skipped,

  /// 整段失败（错误短码在 [LibraryCurateStageResult.error]）；后面的阶段照跑。
  failed,

  /// 用户取消。
  cancelled,
}

/// 一条留给用户处理的事（待确认）。
class LibraryCuratePendingItem {
  const LibraryCuratePendingItem({
    required this.stage,
    required this.kind,
    required this.title,
    this.ref,
    this.reason,
    this.candidates,
    this.ai,
  });

  final LibraryCurateStage stage;

  /// `structure_pending`（视频放错了位置但不能自动纠正，`reason` 是审计的问题种类
  /// 或 `pinned_by_user` / `needs_identify` / `no_candidates` / `ambiguous`）、
  /// `scrape_pending`（视频作品没认出来）、`book_scrape_pending` /
  /// `game_scrape_pending`（书 / 游戏没认出来）、`needs_confirmation`（这一步的操作要
  /// 用户确认，自动编排不执行）、`organize_proposal`（合集级建议）等。
  final String kind;
  final String title;

  /// 定位用的键（作品 id、端点、建议 id）。
  final String? ref;
  final String? reason;

  /// 书 / 游戏刮削待确认：资料源给了几个候选（旧记录没有为 null）。
  final int? candidates;

  /// 书 / 游戏刮削待确认：AI 那一步的结论（`PendingIdentityAiOutcome.wire`；旧记录
  /// 没有为 null）。
  final String? ai;

  Map<String, Object?> toJson() => <String, Object?>{
    'stage': stage.wire,
    'kind': kind,
    'title': title,
    if (ref != null) 'ref': ref,
    if (reason != null) 'reason': reason,
    if (candidates != null) 'candidates': candidates,
    if (ai != null) 'ai': ai,
  };

  static LibraryCuratePendingItem? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final LibraryCurateStage? stage = LibraryCurateStage.tryParse(
      '${raw['stage']}',
    );
    if (stage == null) return null;
    return LibraryCuratePendingItem(
      stage: stage,
      kind: '${raw['kind'] ?? ''}',
      title: '${raw['title'] ?? ''}',
      ref: raw['ref'] as String?,
      reason: raw['reason'] as String?,
      candidates: (raw['candidates'] as num?)?.toInt(),
      ai: raw['ai'] as String?,
    );
  }
}

/// 一个阶段跑完的结论。
class LibraryCurateStageResult {
  const LibraryCurateStageResult({
    required this.stage,
    required this.status,
    this.changes = 0,
    this.pending = 0,
    this.requests = 0,
    this.error,
    this.note,
  });

  final LibraryCurateStage stage;
  final LibraryCurateStageStatus status;

  /// 落了几处改动（合集改动、认领、生效 / 建议的连接）。
  final int changes;

  /// 留给用户确认的条数。
  final int pending;

  /// 这一阶段发出的 AI 请求数（估计值以各操作报告为准）。
  final int requests;

  /// 失败 / 跳过的短码（`unavailable`、`no_provider`、`request_cap`……）。
  final String? error;

  /// 补充说明（如 `rules_only`）。
  final String? note;

  Map<String, Object?> toJson() => <String, Object?>{
    'stage': stage.wire,
    'status': status.name,
    'changes': changes,
    'pending': pending,
    'requests': requests,
    if (error != null) 'error': error,
    if (note != null) 'note': note,
  };

  static LibraryCurateStageResult? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final LibraryCurateStage? stage = LibraryCurateStage.tryParse(
      '${raw['stage']}',
    );
    if (stage == null) return null;
    return LibraryCurateStageResult(
      stage: stage,
      status: LibraryCurateStageStatus.values.firstWhere(
        (LibraryCurateStageStatus s) => s.name == raw['status'],
        orElse: () => LibraryCurateStageStatus.failed,
      ),
      changes: (raw['changes'] as num?)?.toInt() ?? 0,
      pending: (raw['pending'] as num?)?.toInt() ?? 0,
      requests: (raw['requests'] as num?)?.toInt() ?? 0,
      error: raw['error'] as String?,
      note: raw['note'] as String?,
    );
  }
}

/// 一趟的整体结论。
enum LibraryCurateRunStatus { running, done, partial, cancelled, failed }

/// 一趟库管家运行。
class LibraryCurateRun {
  LibraryCurateRun({
    required this.id,
    required this.trigger,
    required this.startedAt,
    this.finishedAt,
    this.status = LibraryCurateRunStatus.running,
    List<LibraryCurateStageResult>? stages,
    List<LibraryCuratePendingItem>? pendingItems,
    this.undoneAt,
    this.full = false,
    this.target,
    this.aiStopped,
  }) : stages = stages ?? <LibraryCurateStageResult>[],
       pendingItems = pendingItems ?? <LibraryCuratePendingItem>[];

  /// 运行 id（开始时刻的毫秒戳，保证单调）。
  final int id;
  final LibraryCurateTrigger trigger;
  final int startedAt;
  int? finishedAt;
  LibraryCurateRunStatus status;
  final List<LibraryCurateStageResult> stages;
  final List<LibraryCuratePendingItem> pendingItems;
  int? undoneAt;

  /// 忽略水位、对全库跑（手动「整理整个库」/ CLI `--full`）。
  final bool full;

  /// 单条重试（待确认队列「AI 重试」）的目标条目键；正常一趟为 null。
  final String? target;

  /// 这一趟因为配置类致命失败（`AiChatFailure.stopsBatch`：额度用尽、鉴权被拒、
  /// 没配提供商……）停掉了全部后续 AI 请求时的失败短码；null = AI 没被停。自动路径
  /// 在停用还生效时（[LibraryCurateState.aiBlock]）一开始就带着它、整趟不发 AI。
  String? aiStopped;

  /// 写操作的记账会话（`ai_agent_actions.session_id`）。
  String get sessionId => libraryCurateSessionId(id);

  int get changes => stages.fold<int>(
    0,
    (int sum, LibraryCurateStageResult s) => sum + s.changes,
  );

  int get pending => stages.fold<int>(
    0,
    (int sum, LibraryCurateStageResult s) => sum + s.pending,
  );

  int get requests => stages.fold<int>(
    0,
    (int sum, LibraryCurateStageResult s) => sum + s.requests,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'trigger': trigger.name,
    'startedAt': startedAt,
    if (finishedAt != null) 'finishedAt': finishedAt,
    'status': status.name,
    if (full) 'full': true,
    if (target != null) 'target': target,
    if (aiStopped != null) 'aiStopped': aiStopped,
    'changes': changes,
    'pending': pending,
    'requests': requests,
    'stages': <Object?>[
      for (final LibraryCurateStageResult s in stages) s.toJson(),
    ],
    'pendingItems': <Object?>[
      for (final LibraryCuratePendingItem p in pendingItems) p.toJson(),
    ],
    if (undoneAt != null) 'undoneAt': undoneAt,
  };

  static LibraryCurateRun? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final int? id = (raw['id'] as num?)?.toInt();
    final int? startedAt = (raw['startedAt'] as num?)?.toInt();
    if (id == null || startedAt == null) return null;
    return LibraryCurateRun(
      id: id,
      trigger: LibraryCurateTrigger.parse('${raw['trigger']}'),
      startedAt: startedAt,
      finishedAt: (raw['finishedAt'] as num?)?.toInt(),
      // 读回来还是 running = 进程在跑的半路被杀（正在跑的那一趟只在内存里看），
      // 算失败；不认识的值同样算失败。
      status: LibraryCurateRunStatus.values.firstWhere(
        (LibraryCurateRunStatus s) =>
            s.name == raw['status'] && s != LibraryCurateRunStatus.running,
        orElse: () => LibraryCurateRunStatus.failed,
      ),
      full: raw['full'] == true,
      target: raw['target'] as String?,
      aiStopped: raw['aiStopped'] as String?,
      stages: <LibraryCurateStageResult>[
        for (final Object? s in (raw['stages'] as List?) ?? const <Object?>[])
          ?LibraryCurateStageResult.fromJson(s),
      ],
      pendingItems: <LibraryCuratePendingItem>[
        for (final Object? p
            in (raw['pendingItems'] as List?) ?? const <Object?>[])
          ?LibraryCuratePendingItem.fromJson(p),
      ],
      undoneAt: (raw['undoneAt'] as num?)?.toInt(),
    );
  }
}

/// 库管家记账会话 id。
String libraryCurateSessionId(int runId) => 'curator:$runId';

/// 记录里最多留几趟（更早的只剩 `ai_agent_actions` 里的操作记录）。
const int kLibraryCurateRunHistoryLimit = 30;

/// 本机状态：运行记录 + 增量水位 + 进度 + 抑制清单。
///
/// **水位方案**（spec §9「自动路径只看新条目」）：每个阶段一个水位
/// [watermarks]（毫秒），值 = 该阶段上次**做完**（[LibraryCurateStageStatus.done]）的那
/// 一趟的**开始**时刻。下一趟只处理 `入库 / 刮到身份的时刻 > 水位` 的条目——用开始
/// 时刻而不是结束时刻，跑的过程中新入库的条目下一趟还会看到。阶段没做完（部分 /
/// 失败 / 取消 / 请求上限）水位不动；这一趟已经处理过的键记进 [progress]，下一趟同一
/// 水位下跳过它们，不重复花钱；阶段做完时清掉该阶段的进度。没有水位（首趟）= 全量。
///
/// [suppressed]：整趟撤销时记下的「撤销过、别再自动做回来」的键
/// （`scrape:<作品 id>`、`scrape.books:book:<bookKey>`、`scrape.games:<游戏 id>`、
/// `links:<端点>`、`structure:<视频 uid>`）。合集移出与连接本身另有跨端的「只做一次」
/// 语义（成员 `pinned_by_user`、连接否决墓碑），这里只兜本机认领与推断入口。
///
/// [seen]：自动路径查过但留在待确认的视频作品 / 书单元 / 游戏（`scrape:<作品 id>`、
/// `scrape.books:<单元>`、`scrape.games:<游戏 id>`）——没有新证据不再每趟重问；手动
/// 触发照样重看。另记已经写回过的书（`scrape.books.done:book:<bookKey>`）：书的
/// override 封面不改 `epub_books.cover_path`，不记的话全量跑会把它当缺封面再查一遍。
///
/// [deferred]：这一单元上次没做成（资料源查不到 / 出错、AI 请求失败、AI 被停）——
/// 键与 [seen] 同形（另有 `structure.ai:<作品 id>`、`links:<端点>`）。自动路径在退避
/// 期内不碰它（不再每次触发都把同一批失败单元重问一遍，用户 2026-11-26「不要一直
/// 跑」），到期后随下一趟自动跑重试一次，再失败退避翻倍；手动触发不看退避、照样
/// 重试。做成 / 留进待确认时清掉。
///
/// [aiBlock]：某一趟碰到配置类致命 AI 失败（额度用尽、鉴权被拒…）时记下的停用
/// （[LibraryCurateAiBlock]：失败短码、当时的 AI 配置指纹、到期时刻）。停用生效期间
/// 自动路径整趟不发 AI 请求、只跑规则部分。它自己会解除（BUG-5538）：AI 配置换了
/// （换提供商 / 模型 / 地址 / key）立刻失效；配置没换则到期后由下一趟自动跑试一次，
/// 还撞墙就按翻倍的退避重新记上，没撞墙就清掉。手动跑一趟、重新打开自动开关
/// （[resume]）不等到期。
///
/// [aiWaiting]：停用期间「规则认不了、要问 AI」而被搁下的单元（键与 [deferred]
/// 同形）。停用生效时自动路径不重看它们（不为问不了的单元反复搜资料源）；它们不是
/// 单元自己的失败，所以不进 [deferred]、不吃单元退避——停用一解除（[aiBlock] 不再
/// 生效）就全部重新开放。
///
/// [deferred] 与 [aiWaiting] 合起来是「还欠着没做的单元」名单（[heldKeys]）：阶段的
/// 水位可能已经越过它们，只有这份名单还记得。所以键**只按单元逐个移除**——做成 /
/// 留进待确认（`settle`）、或单元已经不在库里（[pruneHeld]）；解除停用、重新打开
/// 自动开关都不整批清：自动路径有单趟条目 / 请求上限，开着 AI 的一趟没轮到的单元
/// 要留给下一趟接着做，整批清掉它们就再也不会被自动路径看到。
///
/// [autoStamp] / [autoResume]：上一趟自动跑开始时的库变化戳（[LibraryCurateFacts.
/// changeStamp] + AI 指派），以及那一趟是否留了「下一趟接着做」的活（单趟请求 /
/// 条目上限、取消）。戳没变、又没留活 = 没有新内容，自动路径这次什么都不做
/// （[LibraryCurator.runAuto]）。
class LibraryCurateState {
  LibraryCurateState({
    List<LibraryCurateRun>? runs,
    Map<String, int>? watermarks,
    Map<String, Set<String>>? progress,
    Set<String>? suppressed,
    Set<String>? seen,
    Map<String, LibraryCurateDeferral>? deferred,
    Set<String>? aiWaiting,
    this.aiBlock,
    this.autoStamp,
    this.autoResume = false,
  }) : aiWaiting = aiWaiting ?? <String>{},
       runs = runs ?? <LibraryCurateRun>[],
       watermarks = watermarks ?? <String, int>{},
       progress = progress ?? <String, Set<String>>{},
       suppressed = suppressed ?? <String>{},
       seen = seen ?? <String>{},
       deferred = deferred ?? <String, LibraryCurateDeferral>{};

  /// 新的在前。
  final List<LibraryCurateRun> runs;
  final Map<String, int> watermarks;
  final Map<String, Set<String>> progress;
  final Set<String> suppressed;
  final Set<String> seen;
  final Map<String, LibraryCurateDeferral> deferred;
  final Set<String> aiWaiting;
  LibraryCurateAiBlock? aiBlock;
  String? autoStamp;
  bool autoResume;

  /// 这一趟撞了配置类致命 AI 失败 [code]（当时的 AI 配置指纹 [config]）：记下 / 续上
  /// 停用。同一份配置连续撞墙次数 +1，退避 = [kLibraryCurateAiBlockBase] ×
  /// 2^(次数-1)，封顶 [kLibraryCurateAiBlockMax]；配置换过则从头数。
  void blockAi(String code, {required String config, required int nowMs}) {
    final LibraryCurateAiBlock? previous = aiBlock;
    final int failures =
        (previous != null && previous.config == config
            ? previous.failures
            : 0) +
        1;
    final int doublings = (failures - 1).clamp(0, 20);
    final int backoff =
        (kLibraryCurateAiBlockBase.inMilliseconds * (1 << doublings)).clamp(
          0,
          kLibraryCurateAiBlockMax.inMilliseconds,
        );
    aiBlock = LibraryCurateAiBlock(
      code: code,
      config: config,
      failures: failures,
      untilMs: nowMs + backoff,
    );
  }

  /// AI 答过了、但搁下的单元还没人看（单条重试、被取消的一趟）：停用标成到期，
  /// 下一趟自动跑开着 AI 接手（连续撞墙次数留着）。
  void expireAiBlock() {
    final LibraryCurateAiBlock? block = aiBlock;
    if (block == null) return;
    aiBlock = LibraryCurateAiBlock(
      code: block.code,
      config: block.config,
      failures: block.failures,
      untilMs: 0,
    );
  }

  /// AI 重新可用（一趟开着 AI 跑完没撞墙）：清掉停用。搁下的单元（[aiWaiting]）
  /// 随之重新开放，但键留着——那一趟受单趟上限没轮到的，由下一趟自动跑接着做，
  /// 各自做完时才移除。
  void unblockAi() {
    aiBlock = null;
  }

  /// [prefix]（`<阶段>:`）下、单元键不在 [live]（该阶段此刻全部还要做的单元）里的
  /// 欠账移除：单元删了 / 已经不缺资料，名单里的键不会再被 `settle` 清到。
  void pruneHeld(String prefix, Set<String> live) {
    bool stale(String key) =>
        key.startsWith(prefix) && !live.contains(key.substring(prefix.length));
    deferred.removeWhere(
      (String key, LibraryCurateDeferral deferral) => stale(key),
    );
    aiWaiting.removeWhere(stale);
  }

  /// 上次没做成、还等着再看的单元键：退避中的（[deferred]）与搁下等 AI 的
  /// （[aiWaiting]）。阶段的水位可能已经越过它们，要靠这份名单捞回来。
  Set<String> get heldKeys => <String>{...deferred.keys, ...aiWaiting};

  /// [key] 此刻是否还在退避期（自动路径据此跳过；手动不看）。
  bool isDeferred(String key, int nowMs) =>
      (deferred[key]?.untilMs ?? 0) > nowMs;

  /// 记下 [key] 这一次没做成：连续失败次数 +1，退避 = [kLibraryCurateDeferBase] ×
  /// 2^(次数-1)，封顶 [kLibraryCurateDeferMax]。这是单元自己的失败：原先搁下等 AI
  /// 的（[aiWaiting]）转由退避管。
  void defer(String key, int nowMs) {
    aiWaiting.remove(key);
    final int failures = (deferred[key]?.failures ?? 0) + 1;
    final int doublings = (failures - 1).clamp(0, 20);
    final int backoff =
        (kLibraryCurateDeferBase.inMilliseconds * (1 << doublings)).clamp(
          0,
          kLibraryCurateDeferMax.inMilliseconds,
        );
    deferred[key] = LibraryCurateDeferral(
      failures: failures,
      untilMs: nowMs + backoff,
    );
  }

  /// 用户明确要自动路径继续（重新打开自动开关）：解除 AI 停用、退避全部立即到期
  /// （连续失败次数归零），下一次触发照常跑一趟。键不丢：水位之前的单元还得靠
  /// [heldKeys] 捞回来。
  void resume() {
    unblockAi();
    deferred.updateAll(
      (String key, LibraryCurateDeferral previous) =>
          const LibraryCurateDeferral(failures: 0, untilMs: 0),
    );
    autoStamp = null;
  }

  LibraryCurateRun? runById(int id) {
    for (final LibraryCurateRun r in runs) {
      if (r.id == id) return r;
    }
    return null;
  }

  /// 上一趟（任意结论）——运行 id 单调用。
  int get lastRunId => runs.isEmpty ? 0 : runs.first.id;

  void upsertRun(LibraryCurateRun run) {
    runs.removeWhere((LibraryCurateRun r) => r.id == run.id);
    runs.insert(0, run);
    runs.sort((LibraryCurateRun a, LibraryCurateRun b) => b.id - a.id);
    if (runs.length > kLibraryCurateRunHistoryLimit) {
      runs.removeRange(kLibraryCurateRunHistoryLimit, runs.length);
    }
  }

  String encode() => jsonEncode(<String, Object?>{
    'v': kLibraryCurateStateVersion,
    'runs': <Object?>[for (final LibraryCurateRun r in runs) r.toJson()],
    'watermarks': watermarks,
    'progress': <String, Object?>{
      for (final MapEntry<String, Set<String>> e in progress.entries)
        e.key: (e.value.toList()..sort()),
    },
    'suppressed': suppressed.toList()..sort(),
    'seen': seen.toList()..sort(),
    if (deferred.isNotEmpty)
      'deferred': <String, Object?>{
        for (final String k in deferred.keys.toList()..sort())
          k: deferred[k]!.toJson(),
      },
    if (aiBlock != null) 'aiBlock': aiBlock!.toJson(),
    if (aiWaiting.isNotEmpty) 'aiWaiting': aiWaiting.toList()..sort(),
    if (autoStamp != null) 'autoStamp': autoStamp,
    if (autoResume) 'autoResume': true,
  });

  /// 坏值当空（设备本地偏好，丢了只是下一趟当首趟全量跑）。
  static LibraryCurateState decode(String? raw) {
    if (raw == null || raw.isEmpty) return LibraryCurateState();
    final Object? data;
    try {
      data = jsonDecode(raw);
    } on FormatException {
      return LibraryCurateState();
    }
    if (data is! Map) return LibraryCurateState();
    Set<String> strings(Object? v) => <String>{
      if (v is List)
        for (final Object? s in v)
          if (s is String) s,
    };
    final LibraryCurateState state = LibraryCurateState(
      runs: <LibraryCurateRun>[
        for (final Object? r in (data['runs'] as List?) ?? const <Object?>[])
          ?LibraryCurateRun.fromJson(r),
      ],
      watermarks: <String, int>{
        if (data['watermarks'] is Map)
          for (final MapEntry<Object?, Object?> e
              in (data['watermarks'] as Map).entries)
            if (e.value is num) '${e.key}': (e.value! as num).toInt(),
      },
      progress: <String, Set<String>>{
        if (data['progress'] is Map)
          for (final MapEntry<Object?, Object?> e
              in (data['progress'] as Map).entries)
            '${e.key}': strings(e.value),
      },
      suppressed: strings(data['suppressed']),
      seen: strings(data['seen']),
      deferred: <String, LibraryCurateDeferral>{
        if (data['deferred'] is Map)
          for (final MapEntry<Object?, Object?> e
              in (data['deferred'] as Map).entries)
            if (LibraryCurateDeferral.fromJson(e.value)
                case final LibraryCurateDeferral d)
              '${e.key}': d,
      },
      aiWaiting: strings(data['aiWaiting']),
      aiBlock:
          LibraryCurateAiBlock.fromJson(data['aiBlock']) ??
          LibraryCurateAiBlock.fromLegacyCode(data['aiBlocked']),
      autoStamp: data['autoStamp'] as String?,
      autoResume: data['autoResume'] == true,
    );
    final int version = (data['v'] as num?)?.toInt() ?? 1;
    if (version < 3) state._resetBookScrapeVerdicts();
    return state;
  }

  /// v1 → v2（BUG-5366）：书 / 漫画补刮换了判据（按系列身份归组、按系列名查、唯一
  /// 同名候选直接认、唯一不同名候选也交 AI），旧判据下「查过没认出来」的结论作废：
  /// 清掉该阶段的水位与进度、`seen` 里的 `scrape.books:<单元>`，以及运行记录里的
  /// `book_scrape_pending` 待确认项——下一趟自动路径按新判据把缺资料的书全量重看
  /// 一遍。撤销抑制（[suppressed]）保留：那是用户意思，不是判据结论。
  ///
  /// → v3（BUG-5390）：「认出了、但候选没带缺的字段所以什么都没写」的卷以前也记成
  /// 做完（`scrape.books.done:`；Bangumi 搜索候选当时不带作者，v2 头一趟把一整批
  /// 只缺作者的漫画这样标掉），这些书从待确认里消失、作者却还空着。做完记号一起
  /// 清掉重看：真写过的书再查一次只会被 `onlyEmpty` 滤掉，不会改动。
  void _resetBookScrapeVerdicts() {
    final String stage = LibraryCurateStage.scrapeBooks.wire;
    watermarks.remove(stage);
    progress.remove(stage);
    seen.removeWhere(
      (String k) => k.startsWith('$stage:') || k.startsWith('$stage.done:'),
    );
    for (final LibraryCurateRun run in runs) {
      run.pendingItems.removeWhere(
        (LibraryCuratePendingItem p) => p.kind == 'book_scrape_pending',
      );
    }
  }
}

/// 一个单元的失败退避（[LibraryCurateState.deferred]）。
class LibraryCurateDeferral {
  const LibraryCurateDeferral({required this.failures, required this.untilMs});

  /// 连续失败次数。
  final int failures;

  /// 自动路径在这一刻之前不重试（毫秒）。
  final int untilMs;

  Map<String, Object?> toJson() => <String, Object?>{
    'n': failures,
    'until': untilMs,
  };

  static LibraryCurateDeferral? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final Object? n = raw['n'];
    final Object? until = raw['until'];
    if (n is! num || until is! num) return null;
    return LibraryCurateDeferral(failures: n.toInt(), untilMs: until.toInt());
  }
}

/// 自动路径的 AI 停用（[LibraryCurateState.aiBlock]）：撞了什么墙、当时用的哪份 AI
/// 配置、什么时候再试。
///
/// 「配置类致命失败」的每一种原因都可能在本机看不见的地方好起来——充值 / 额度按
/// 周期重置（`quota_exhausted`）、服务商恢复权限（`unauthorized`）、互联主机上线 /
/// 打开转发 / 指派了提供商（`relay_*`）、端点修好（`endpoint_error`）——所以停用
/// 一律有到期时刻，不存在「永久停用」。本机看得见的那种好转（用户改了配置）用
/// [config] 认：指纹对不上就不再生效。
class LibraryCurateAiBlock {
  const LibraryCurateAiBlock({
    required this.code,
    required this.config,
    required this.failures,
    required this.untilMs,
  });

  /// 失败短码（`AiChatFailure.message`，已脱敏）。
  final String code;

  /// 记下停用时的 AI 配置指纹（[LibraryCurator.aiConfig]）。
  final String config;

  /// 同一份配置连续撞墙几次（决定退避时长）。
  final int failures;

  /// 配置没换时，自动路径在这一刻之前不发 AI（毫秒）。
  final int untilMs;

  /// 此刻（[nowMs]、AI 配置指纹 [config]）停用还生效吗。
  bool activeFor(String config, int nowMs) =>
      this.config == config && nowMs < untilMs;

  Map<String, Object?> toJson() => <String, Object?>{
    'code': code,
    'config': config,
    'n': failures,
    'until': untilMs,
  };

  static LibraryCurateAiBlock? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final Object? code = raw['code'];
    final Object? config = raw['config'];
    final Object? n = raw['n'];
    final Object? until = raw['until'];
    if (code is! String || config is! String || n is! num || until is! num) {
      return null;
    }
    return LibraryCurateAiBlock(
      code: code,
      config: config,
      failures: n.toInt(),
      untilMs: until.toInt(),
    );
  }

  /// 旧格式（`aiBlocked` 只存一个失败短码，没有配置指纹与到期时刻，停用是永久的）：
  /// 读成一条已经到期的停用——下一趟自动跑试一次，还撞墙就按新规则记上。
  static LibraryCurateAiBlock? fromLegacyCode(Object? raw) => raw is String
      ? LibraryCurateAiBlock(code: raw, config: '', failures: 1, untilMs: 0)
      : null;
}

/// AI 停用第一次多久后再试（之后同一份配置每撞一次墙翻倍）。
const Duration kLibraryCurateAiBlockBase = Duration(hours: 1);

/// AI 停用的退避封顶：与单把 key 的冷却上限（`kAiKeyMaxCooldown`）同为一天——失效的
/// 配置也最多一天后再试一次（用户可能已经去充值 / 换了权限）。
const Duration kLibraryCurateAiBlockMax = Duration(hours: 24);

/// 失败单元第一次退避多久（之后每失败一次翻倍）。
const Duration kLibraryCurateDeferBase = Duration(hours: 6);

/// 退避封顶。
const Duration kLibraryCurateDeferMax = Duration(days: 7);

/// [LibraryCurateState.encode] 写的格式版本。升版 = 某阶段换了判据、旧结论要作废，
/// 迁移写在 [LibraryCurateState.decode] 里。
const int kLibraryCurateStateVersion = 3;

/// 状态的读写（app：偏好；服务端：JSON 文件；测试：内存）。
abstract interface class LibraryCurateStore {
  Future<LibraryCurateState> load();
  Future<void> save(LibraryCurateState state);
}

/// 以一段 JSON 文本为载体的 store（偏好 / 文件都是它）。
class JsonLibraryCurateStore implements LibraryCurateStore {
  JsonLibraryCurateStore({required this.read, required this.write});

  final Future<String?> Function() read;
  final Future<void> Function(String json) write;

  @override
  Future<LibraryCurateState> load() async =>
      LibraryCurateState.decode(await read());

  @override
  Future<void> save(LibraryCurateState state) => write(state.encode());
}

/// 内存 store（测试 / 没有持久化位置时）。
class MemoryLibraryCurateStore implements LibraryCurateStore {
  String? _raw;

  @override
  Future<LibraryCurateState> load() async => LibraryCurateState.decode(_raw);

  @override
  Future<void> save(LibraryCurateState state) async => _raw = state.encode();
}
