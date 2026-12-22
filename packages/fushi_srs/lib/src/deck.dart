/// 牌组设置的物化视图、牌组树与参数继承。
library;

import 'dart:math' as math;

import 'algorithm.dart';
import 'entities.dart';
import 'field_edit.dart';
import 'scheduler.dart';

/// 新卡出卡顺序（牌组设置 [SrsFieldKeys.deckNewOrder]）。
enum SrsNewCardOrder {
  /// 按卡上的词频名次（笔记类型的词频序字段，见 [SrsNoteTypeView.freqFieldId]）升序：常用词先出。
  /// 名次随笔记同步，每台设备读到同一个数，出卡顺序一致；没有名次的卡排在后面、按 [position] 的规则。
  frequency('frequency'),

  /// 按新卡位置（手动「按词频重排新卡」/ Anki 导入写的 `newPos`），没排过的按添加先后。
  position('position'),

  /// 按牌组列表先后，组内按位置。
  deck('deck'),

  /// 词频 + 等待：每 4 张新卡里 1 张取等得最久的（笔记创建时刻最早，同一时刻按卡 ID；有没有名次都算），其余按
  /// [frequency]。只决定取哪些，不改每日上限、不写卡片位置。规则只在 Rust（`store/study.rs` `NewOrder`）；加它之前
  /// 的版本读到这个值按 [frequency]。
  frequencyWaiting('frequencyWaiting');

  const SrsNewCardOrder(this.wire);

  final String wire;

  /// 有词频名次的卡按名次出、位置只排没有名次的（[frequencyWaiting] 除去等待那一份也是）。
  bool get ranksByFrequency => switch (this) {
    frequency || frequencyWaiting => true,
    position || deck => false,
  };

  /// 缺省与不认识的值（更新版本加的新顺序）都按 [frequency]。
  static SrsNewCardOrder fromWire(String? wire) {
    for (final SrsNewCardOrder o in values) {
      if (o.wire == wire) return o;
    }
    return frequency;
  }
}

/// 复习顺序（牌组设置 [SrsFieldKeys.deckReviewOrder]）。排序主上限、附加上限与下限可各用不同单位。规则只在 Rust（`store/study.rs` `ReviewOrder`）：
/// 除 [retrievability] 外都是一天内不变的静态键，同键按当天哈希断平。随参数继承走 own 祖先；
/// own 祖先按 RWKV 排程时整棵子树固定按 [retrievability]。
enum SrsReviewCardOrder {
  /// 此刻可提取度从低到高（最可能忘的先出；缺省，加这项设置之前的行为）。
  retrievability('retrievability'),

  /// 到期日从早到晚。
  dueDate('dueDate'),

  /// 难度从高到低（最难的先出），没有难度的排最后。
  difficulty('difficulty'),

  /// 间隔从短到长。
  intervalAscending('intervalAscending'),

  /// 随机（每天换一次）。
  random('random');

  const SrsReviewCardOrder(this.wire);

  final String wire;

  /// 缺省与不认识的值（更新版本加的新顺序）都按 [retrievability]（与 Rust 同一条回落）。
  static SrsReviewCardOrder fromWire(String? wire) {
    for (final SrsReviewCardOrder o in values) {
      if (o.wire == wire) return o;
    }
    return retrievability;
  }
}

/// 新卡与复习怎么排（牌组设置 [SrsFieldKeys.deckNewMix]）。主上限、附加上限与下限可各用不同单位。规则只在 Rust（`store/study.rs` `NewMix`）；
/// 三种都是到期的学习卡最先。随参数继承走 own 祖先。
enum SrsNewCardMix {
  /// 复习全部出完再出新卡（缺省，加这项设置之前的行为）。
  afterReviews('afterReviews'),

  /// 新卡先出，新卡上限用完后再出复习。
  beforeReviews('beforeReviews'),

  /// 按今天的新卡 / 复习总量均匀穿插。
  mixed('mixed');

  const SrsNewCardMix(this.wire);

  final String wire;

  /// 缺省与不认识的值都按 [afterReviews]（与 Rust 同一条回落）。
  static SrsNewCardMix fromWire(String? wire) {
    for (final SrsNewCardMix m in values) {
      if (m.wire == wire) return m;
    }
    return afterReviews;
  }
}

/// 每日复习上限与 RWKV「每天最少复习数」按什么计（牌组设置 [SrsFieldKeys.deckLimitUnit]）。主上限、附加上限与下限可各用不同单位。规则只在 Rust
/// （`store/study.rs` `LimitUnit`）：三种都只看今天的复习作答（作答时卡在复习队列；新卡与学习 / 重学步长上的
/// 作答不算），数值仍存在 [SrsFieldKeys.deckLimits] 的 `review` / [SrsRwkvQueueSettings.minReviewsPerDay] 里。
/// 上限是牌组自己的值（不随参数继承），单位也是；「每天最少」随参数继承，用参数归属牌组的单位。
enum SrsLimitUnit {
  /// 今天的复习作答次数，同一张卡答几次算几次（缺省；没写过单位的存量牌组也按它算）。
  reviews('reviews'),

  /// 今天复习过的不同卡片数（加这项设置之前的口径）。
  cards('cards'),

  /// 今天复习作答用时之和，单位分钟：用满就不再出复习卡（不预估以后的耗时）。
  minutes('minutes');

  const SrsLimitUnit(this.wire);

  final String wire;

  /// 缺省与不认识的值都按 [reviews]（与 Rust 同一条回落）。
  static SrsLimitUnit fromWire(String? wire) {
    for (final SrsLimitUnit u in values) {
      if (u.wire == wire) return u;
    }
    return reviews;
  }

  /// 按数量计（次数 / 卡片数）：「复习上限至少新卡 10 倍」这类按张数换算的提示只在这时成立。
  bool get counts => this != minutes;
}

/// 一种算法的参数组（整体一个字段键，按铁律 H 设置类合并）。
class SrsParamSet {
  const SrsParamSet({
    required this.params,
    this.algorithmRev,
    this.optimizedAt,
    this.trainCount = 0,
    this.logLoss,
  });

  final List<double> params;
  final String? algorithmRev;
  final int? optimizedAt;
  final int trainCount;
  final double? logLoss;

  Map<String, Object?> toValue() => <String, Object?>{
    'params': params,
    if (algorithmRev != null) 'rev': algorithmRev,
    if (optimizedAt != null) 'at': optimizedAt,
    'n': trainCount,
    if (logLoss != null) 'logLoss': logLoss,
  };

  /// 牌组视图（`ffsrs` deck 视图的 `f6` / `f7`）里的参数组寄存器。
  ///
  /// 这两项**不是内核校验过的契约字段**：内核物化时把库里的 `fsrs6Params` /
  /// `fsrs7Params` 寄存器原样透传（`native/fushi_fsrs/src/registers.rs` 的 `"f6"` / `"f7"`），
  /// 值可能是别的设备、旧版本或同步对端写下的，属于库内数据。所以按库内数据容错读，与内核
  /// 自己读同一份寄存器的口径一致（`params` 里非数字项丢弃）：不是对象 → null；`params`
  /// 不是数组 → 空参数；`rev` / `at` / `n` / `logLoss` 类型不符 → 当没写。一份坏寄存器
  /// 不会让整棵牌组树的物化失败。
  static SrsParamSet? fromValue(Object? v) {
    if (v is! Map) return null;
    final Object? p = v['params'];
    return SrsParamSet(
      params: p is List
          ? p.whereType<num>().map((num x) => x.toDouble()).toList()
          : const <double>[],
      algorithmRev: switch (v['rev']) {
        final String rev => rev,
        _ => null,
      },
      optimizedAt: switch (v['at']) {
        final int at => at,
        _ => null,
      },
      trainCount: switch (v['n']) {
        final int n => n,
        _ => 0,
      },
      logLoss: switch (v['logLoss']) {
        final num loss => loss.toDouble(),
        _ => null,
      },
    );
  }
}

/// RWKV-Instant 的排队设置（[SrsFieldKeys.deckRwkvQueue]），默认值 = 上游 kuma3 默认。
class SrsRwkvQueueSettings {
  const SrsRwkvQueueSettings({
    this.minReviewsPerDay = 0,
    this.repeatMinReviews = 5,
    this.repeatMinSeconds = 30,
    this.refreshEvery = 1,
    this.ignoreReviewLimit = false,
  });

  /// 新建牌组写进去的初值（`SrsDbStore.createDeck` / Anki 导入新建的牌组）：按 RWKV 的推荐用法，每日复习
  /// 上限是当天的停止点（不忽略上限——RWKV 不排程，R 低的卡可以一直出），每天最少复习数取默认复习上限
  /// （200）的 [recommendedMinReviews]，其余同缺省。
  static const SrsRwkvQueueSettings forNewDeck = SrsRwkvQueueSettings(
    minReviewsPerDay: 40,
  );

  /// 每天最少复习数的参考值：每日复习上限的 1/5（上限 200 → 40）。
  static int recommendedMinReviews(int reviewsPerDay) => reviewsPerDay ~/ 5;

  /// 每天最少复习数：今天在共用这套设置（同一个参数归属牌组，`SrsDeckTree.paramsOwner`）的牌组里复习的量
  /// （按归属牌组的 [SrsDeckView.minimumReviewUnit]：作答次数 / 卡片数 / 分钟）不到这个数时，从回忆率高于目标保留率
  /// （本不该出）的复习卡里按回忆率从低到高补足。随参数继承的子牌组共用一份配额，不是每个子牌组各补一份。
  /// 0 = 不启用。
  final int minReviewsPerDay;

  /// 同日重复：今天答过的卡，之后这组牌组里别的卡至少要有这么多次作答才再出。
  final int repeatMinReviews;

  /// 同日重复：今天答过的卡，距上次作答至少这么多秒才再出。
  final int repeatMinSeconds;

  /// 每答几题整表刷新一次 RWKV 分数（上游 JSchoreels/anki「Update the RWKV queue every」，
  /// 默认 1 = 每题）。数的是模型状态真正推进的次数（作答与撤回），刷新在后台跑、下一次排队
  /// 生效（`SrsRwkvService`）。调大能减少复习时 RWKV 的计算，代价是队列在两次刷新之间用的是
  /// 较旧的估计。最小 1。
  final int refreshEvery;

  /// 忽略每日复习上限（上游 Anki「Ignore review limit」）：R 降到目标保留率的复习卡全部出，
  /// 不按 [SrsDeckView.reviewsPerDay] 截断；只对 RWKV 牌组生效（规则在 Rust 排队内核
  /// native/fushi_fsrs/src/store/study.rs，读 `DeckTree::ignores_review_limit`）。
  ///
  /// 只有值里明确写了 `ignoreLimit: true` 才算开；新建牌组（[forNewDeck]）默认关。
  final bool ignoreReviewLimit;

  static const int maxMinReviewsPerDay = 9999;
  static const int maxRepeatMinReviews = 999;
  static const int maxRepeatMinSeconds = 86400;
  static const int maxRefreshEvery = 10000;

  /// 缺项 / 坏值回落到默认值，越界的夹到合法范围。
  static SrsRwkvQueueSettings fromValue(Object? v) {
    const SrsRwkvQueueSettings d = SrsRwkvQueueSettings();
    if (v is! Map) return d;
    int read(String key, int fallback, int max) => switch (v[key]) {
      final int n => n.clamp(0, max),
      _ => fallback,
    };
    return SrsRwkvQueueSettings(
      minReviewsPerDay: read(
        'minReviews',
        d.minReviewsPerDay,
        maxMinReviewsPerDay,
      ),
      repeatMinReviews: read(
        'repeatReviews',
        d.repeatMinReviews,
        maxRepeatMinReviews,
      ),
      repeatMinSeconds: read(
        'repeatSeconds',
        d.repeatMinSeconds,
        maxRepeatMinSeconds,
      ),
      refreshEvery: math.max(
        1,
        read('refreshEvery', d.refreshEvery, maxRefreshEvery),
      ),
      ignoreReviewLimit: v['ignoreLimit'] == true,
    );
  }

  Map<String, Object?> toValue() => <String, Object?>{
    'minReviews': minReviewsPerDay,
    'repeatReviews': repeatMinReviews,
    'repeatSeconds': repeatMinSeconds,
    'refreshEvery': refreshEvery,
    'ignoreLimit': ignoreReviewLimit,
  };

  @override
  bool operator ==(Object other) =>
      other is SrsRwkvQueueSettings &&
      other.minReviewsPerDay == minReviewsPerDay &&
      other.repeatMinReviews == repeatMinReviews &&
      other.repeatMinSeconds == repeatMinSeconds &&
      other.refreshEvery == refreshEvery &&
      other.ignoreReviewLimit == ignoreReviewLimit;

  @override
  int get hashCode => Object.hash(
    minReviewsPerDay,
    repeatMinReviews,
    repeatMinSeconds,
    refreshEvery,
    ignoreReviewLimit,
  );
}

/// 新卡计划（[SrsFieldKeys.deckNewPlan]）：按复习量自动调整新卡。
/// 与每日上限一样只看牌组自己的值（不随参数继承）；缺省 = 按复习量只减不增，
/// 与加这项设置之前的行为相同。
class SrsNewCardPlan {
  const SrsNewCardPlan({
    this.autoLoad = true,
    this.budgetPercent = defaultBudgetPercent,
    this.boostPercent = 0,
  });

  /// 按复习量自动调整新卡（规则在 Rust 排队内核 native/fushi_fsrs/src/store/study.rs
  /// `new_card_budget`，读牌组视图的 `npl`）。按 RWKV 排程的牌组下不生效（值照存，
  /// 切回 FSRS 恢复）；RWKV 牌组也不计入 FSRS 祖先的复习负荷。
  final bool autoLoad;

  /// 复习预算 = 最近 30 天日均复习数 × [budgetPercent]%。
  final int budgetPercent;

  /// 到期复习不到预算一半时，新卡最多增加的百分比。0 = 不增加。
  final int boostPercent;

  static const int defaultBudgetPercent = 150;
  static const int minBudgetPercent = 50;
  static const int maxBudgetPercent = 1000;
  static const int maxBoostPercent = 200;

  /// 缺项 / 坏值回落到默认值，越界的夹到合法范围。
  static SrsNewCardPlan fromValue(Object? v) {
    const SrsNewCardPlan d = SrsNewCardPlan();
    if (v is! Map) return d;
    int read(String key, int fallback, int min, int max) => switch (v[key]) {
      final int n => n.clamp(min, max),
      _ => fallback,
    };
    return SrsNewCardPlan(
      autoLoad: v['auto'] != false,
      budgetPercent: read(
        'budget',
        d.budgetPercent,
        minBudgetPercent,
        maxBudgetPercent,
      ),
      boostPercent: read('boost', d.boostPercent, 0, maxBoostPercent),
    );
  }

  Map<String, Object?> toValue() => <String, Object?>{
    'auto': autoLoad,
    'budget': budgetPercent,
    'boost': boostPercent,
  };

  @override
  bool operator ==(Object other) =>
      other is SrsNewCardPlan &&
      other.autoLoad == autoLoad &&
      other.budgetPercent == budgetPercent &&
      other.boostPercent == boostPercent;

  @override
  int get hashCode => Object.hash(autoLoad, budgetPercent, boostPercent);
}

/// 自定义学习「提升今日上限」（[SrsFieldKeys.deckExtendLimits]，Anki Custom Study 的 Increase today's
/// new / review card limit）：只对 [day] 这一天生效（第二天自动失效），加在牌组自己这一层的每日上限上。
/// 规则在 Rust 排队内核（native/fushi_fsrs/src/store/study.rs `today_extension`）。
class SrsDeckLimitExtension {
  const SrsDeckLimitExtension({
    required this.day,
    this.newCards = 0,
    this.reviews = 0,
  });

  /// 写入时的日序（[SrsDayContext.dayIndex] 同口径）。
  final int day;
  final int newCards;
  final int reviews;

  /// 一天最多追加的张数（内核 `MAX_EXTENSION`）。
  static const int max = 9999;

  static SrsDeckLimitExtension? fromValue(Object? v) {
    if (v is! Map || v['day'] is! int) return null;
    int read(String k) => switch (v[k]) {
      final int n => n.clamp(0, max),
      _ => 0,
    };
    return SrsDeckLimitExtension(
      day: v['day']! as int,
      newCards: read('new'),
      reviews: read('review'),
    );
  }

  /// [today] 这一天还有效的追加量（不是今天写的 = 0）。
  ({int newCards, int reviews}) on(int today) => day == today
      ? (newCards: newCards, reviews: reviews)
      : (newCards: 0, reviews: 0);

  Map<String, Object?> toValue() => <String, Object?>{
    'day': day,
    'new': newCards,
    'review': reviews,
  };
}

/// 自定义学习临时会话的选卡方式（不改上限的几种）。
enum SrsCustomStudyMode {
  /// 最近 N 天里评过「重来」的卡。
  forgotten('forgotten'),

  /// N 天内（今天之后）到期的复习卡，按到期先后。
  ahead('ahead'),

  /// 按卡片状态 / 笔记标签 / 出处筛。
  filter('filter');

  const SrsCustomStudyMode(this.wire);
  final String wire;
}

/// 按状态筛的取值（[SrsCustomStudy.states]）。
enum SrsCustomStudyState {
  newCards('new'),
  learning('learning'),
  review('review'),
  due('due');

  const SrsCustomStudyState(this.wire);
  final String wire;
}

/// 自定义学习的临时会话（Anki Custom Study）：不建筛选牌组、不挪卡、不改设置，只在排队时换一套选卡条件；
/// 作答照常写日志、照常排程。会话无状态：「答过的卡」= [sinceMs] 之后有作答日志的卡，结束什么都不用清。
/// 选卡规则全在 Rust 排队内核（native/fushi_fsrs/src/store/study.rs `CustomStudy`）。
class SrsCustomStudy {
  const SrsCustomStudy({
    required this.mode,
    required this.sinceMs,
    this.days = 1,
    this.limit = 100,
    this.states = const <SrsCustomStudyState>{},
    this.tags = const <String>[],
    this.source,
    this.notes,
  });

  final SrsCustomStudyMode mode;
  final int sinceMs;
  final int days;
  final int limit;
  final Set<SrsCustomStudyState> states;
  final List<String> tags;

  /// 只出这个出处（作品）的卡：浏览页的出处键（`SrsBrowseRow.sourceKey`，与 `src:"<键>"` 同一个键）；null = 不限。
  /// 只在 [SrsCustomStudyMode.filter] 下生效（浏览页出处视图「只复习这一作」）。
  final String? source;

  /// 只出这几条笔记的卡（浏览页那一组此刻的笔记），内核认得它时不看 [source]；null = 不限。
  ///
  /// 分组的系列名由宿主的视频库推导，存量卡缓存行里的键还是旧的，单凭 [source] 只出得了一部分（BUG-6332）。
  /// [source] 仍然一起带：不认识这一项的旧版主机退回按它查。
  final List<String>? notes;

  static const int maxDays = 3650;
  static const int maxCards = 9999;

  Map<String, Object?> toRequest() => <String, Object?>{
    'since': sinceMs,
    'mode': mode.wire,
    'days': days.clamp(1, maxDays),
    'limit': limit.clamp(0, maxCards),
    if (states.isNotEmpty)
      'states': <String>[for (final SrsCustomStudyState s in states) s.wire],
    if (tags.isNotEmpty) 'tags': tags,
    if (source != null) 'source': source,
    if (notes != null) 'notes': notes,
  };
}

/// 自定义学习会话的进度（排队结果的 `custom`）：还没答的候选张数（已按上限扣）与会话里的学习卡数。
class SrsCustomStudyProgress {
  const SrsCustomStudyProgress({required this.left, required this.learn});

  final int left;
  final int learn;

  static SrsCustomStudyProgress? fromValue(Object? v) {
    if (v is! Map) return null;
    return SrsCustomStudyProgress(
      left: (v['left'] as int?) ?? 0,
      learn: (v['learn'] as int?) ?? 0,
    );
  }
}

/// 物化后的牌组。
class SrsDeckView {
  SrsDeckView({
    required this.id,
    required this.name,
    required this.parentId,
    required this.ownParams,
    required this.newPerDay,
    required this.reviewsPerDay,
    this.limitUnit = SrsLimitUnit.reviews,
    this.limitUnitSet = true,
    Map<SrsLimitUnit, int> additionalReviewLimits = const <SrsLimitUnit, int>{},
    SrsLimitUnit? minimumReviewUnit,
    required this.learnSteps,
    required this.relearnSteps,
    this.learnStepsSet = true,
    this.relearnStepsSet = true,
    required this.desiredRetention,
    required this.algorithmWire,
    required this.algorithmAuto,
    required this.fsrs6,
    required this.fsrs7,
    required this.autoOptimize,
    required this.maxIntervalDays,
    this.autoplayAudio = true,
    this.replayQuestionAudio = true,
    this.ttsFillFields = const <String>{},
    this.rwkvQueue = const SrsRwkvQueueSettings(),
    this.newCardOrder = SrsNewCardOrder.frequency,
    this.reviewCardOrder = SrsReviewCardOrder.retrievability,
    this.newCardMix = SrsNewCardMix.afterReviews,
    this.newCardPlan = const SrsNewCardPlan(),
    this.limitExtension,
    required this.optimizeBaselineAt,
    required this.optimizeBaselineCount,
    required this.deletedAt,
    required this.builtinKey,
    required this.createdAt,
    required this.edits,
    this.collapsed = false,
    this.position,
  }) : minimumReviewUnit = minimumReviewUnit ?? limitUnit,
       additionalReviewLimits =
           Map<SrsLimitUnit, int>.unmodifiable(<SrsLimitUnit, int>{
             for (final MapEntry<SrsLimitUnit, int> e
                 in additionalReviewLimits.entries)
               if (e.key != limitUnit && e.value >= 0) e.key: e.value,
           });

  /// 每日复习上限的参考下限：每日新卡数的 10 倍（同 Anki 牌组选项的提示）。低于它时，新卡带来的复习
  /// 会被上限截掉、越积越多。
  static int recommendedReviewsPerDay(int newPerDay) => newPerDay * 10;

  static const List<double> defaultLearnSteps = <double>[1, 10];
  static const List<double> defaultRelearnSteps = <double>[10];

  final String id;
  final String name;
  final String? parentId;

  /// paramsMode = own（顶层恒为 own）。
  final bool ownParams;
  final int newPerDay;
  final int reviewsPerDay;

  /// 同时生效的所有日复习上限。每个单位只有一项，任何一项达到即停止。
  Map<SrsLimitUnit, int> get reviewLimits => <SrsLimitUnit, int>{
    limitUnit: reviewsPerDay,
    ...additionalReviewLimits,
  };

  final Map<SrsLimitUnit, int> additionalReviewLimits;

  /// [SrsRwkvQueueSettings.minReviewsPerDay] 的单位，随参数归属牌组继承。
  final SrsLimitUnit minimumReviewUnit;

  /// [reviewsPerDay] 的单位；仅这一项可在自定义学习中临时追加。
  /// 牌组自己的值（同 [newPerDay]）。
  final SrsLimitUnit limitUnit;

  /// 牌组上写过 [SrsFieldKeys.deckLimitUnit]。没写过、又在本机升级到懂单位的版本之前用过的牌组以前按卡片数计、
  /// 现在按缺省的作答次数计，牌组页据此提醒一次（`SrsDbStore.limitUnitLegacyDecks`），用户选「保持按卡片数」
  /// 写 cards、否则写 reviews，写过就不再提醒。新建牌组（`SrsDbStore.createDeck`、导入新建）直接写 reviews。
  final bool limitUnitSet;
  final List<double> learnSteps;
  final List<double> relearnSteps;

  /// 牌组上写过学习 / 重学步长（[SrsFieldKeys.deckSteps] 里有这一项）。没写过时
  /// [learnSteps] / [relearnSteps] 是 FSRS 的默认步长，RWKV 牌组改用「不用步长」
  /// （[learnStepsFor] / [relearnStepsFor]）。
  final bool learnStepsSet;
  final bool relearnStepsSet;

  /// 按 [algorithm]（本牌组的算法）在本牌组上写的学习步长：没写过步长的 RWKV 牌组
  /// 不用步长（上游 RWKV 推荐设置：答错 / 新卡直接进复习队列，由 RWKV 按 R 决定何时再出）。
  /// 步长随参数继承：只对 own 牌组（参数归属牌组）有意义，「继承上级」的牌组实际用的是 own 祖先的
  /// （[SrsDeckTree.schedulingConfig]）。Rust 侧同一条规则在 `sync2/config.rs` `DeckTree::config`。
  List<double> learnStepsFor(SrsAlgorithm algorithm) =>
      !learnStepsSet && algorithm.usesRwkv ? const <double>[] : learnSteps;

  /// 同 [learnStepsFor]，重学步长。
  List<double> relearnStepsFor(SrsAlgorithm algorithm) =>
      !relearnStepsSet && algorithm.usesRwkv ? const <double>[] : relearnSteps;
  final double desiredRetention;

  /// 可能是本机不认识的值（原样保留、不改写）。
  final String algorithmWire;
  final bool algorithmAuto;
  final SrsParamSet? fsrs6;
  final SrsParamSet? fsrs7;
  final bool autoOptimize;
  final int maxIntervalDays;

  /// 牌组列表里收起了子牌组（缺省 = 展开，与 Anki 一致）。
  final bool collapsed;

  /// 同级里的手动排序位（[SrsFieldKeys.deckPosition]）；null = 没排过。
  final double? position;

  /// 同级排序：有位置的按位置在前，其余按名字；最后按 id 定序（全确定性，各端一致）。
  static int compareSiblings(SrsDeckView a, SrsDeckView b) {
    final double pa = a.position ?? double.infinity;
    final double pb = b.position ?? double.infinity;
    if (pa != pb) return pa.compareTo(pb);
    final int byName = a.name.compareTo(b.name);
    return byName != 0 ? byName : a.id.compareTo(b.id);
  }

  /// 复习时自动播放卡面音频（Anki「自动播放音频」）。只看 own 祖先上的值
  /// （[SrsDeckTree.paramsOwner]）。
  final bool autoplayAudio;

  /// 答案面重播时先播问题音频（Anki 默认；false = 「重播答案时跳过问题」）。
  /// 只看 own 祖先上的值。
  final bool replayQuestionAudio;

  /// 复习时这些音频字段（规范名）没有音频就出朗读键（[SrsFieldKeys.deckTtsFill]；空 = 不出）。
  /// 只看 own 祖先上的值（[SrsDeckTree.paramsOwner]）。认哪些字段名由渲染方（fushi_engine
  /// `srs_card_tts.dart`）筛。
  final Set<String> ttsFillFields;

  /// RWKV-Instant 排队设置。只看 own 祖先上的值（[SrsDeckTree.paramsOwner]）。
  final SrsRwkvQueueSettings rwkvQueue;

  /// 新卡出卡顺序。只看 own 祖先上的值（[SrsDeckTree.paramsOwner]）。
  final SrsNewCardOrder newCardOrder;

  /// 复习顺序（寄存器里存的值）。只看 own 祖先上的值（[SrsDeckTree.paramsOwner]）；own 祖先按 RWKV 排程时
  /// 实际按可提取度出卡，这里照存不改。
  final SrsReviewCardOrder reviewCardOrder;

  /// 新卡与复习怎么排。只看 own 祖先上的值（[SrsDeckTree.paramsOwner]）。
  final SrsNewCardMix newCardMix;

  /// 每周新卡任务与按复习量自动调整。牌组自己的值（同 [newPerDay]）。
  final SrsNewCardPlan newCardPlan;

  /// 自定义学习「提升今日上限」的追加（没写过 = null）。牌组自己的值（同 [newPerDay]）。
  final SrsDeckLimitExtension? limitExtension;
  final int? optimizeBaselineAt;
  final int? optimizeBaselineCount;
  final int? deletedAt;
  final String? builtinKey;
  final int createdAt;
  final SrsEntityEdits edits;

  SrsAlgorithm get localAlgorithm => resolveLocalAlgorithm(algorithmWire);

  /// 本机不认识的算法（旧版 app 收到新算法）：设置里显示「此牌组的算法来自更新版本，本机暂用 X」。
  bool get algorithmUnknownLocally =>
      SrsAlgorithm.tryParse(algorithmWire) == null;

  SrsParamSet? paramSetFor(SrsAlgorithm a) => switch (a.memoryAlgorithm) {
    SrsAlgorithm.fsrs6 => fsrs6,
    SrsAlgorithm.fsrs7 || SrsAlgorithm.rwkv => fsrs7,
  };
}

/// 牌组树：父子关系、成环打破、参数继承。
class SrsDeckTree {
  SrsDeckTree(Iterable<SrsDeckView> decks)
    : _byId = <String, SrsDeckView>{
        for (final SrsDeckView d in decks)
          if (d.deletedAt == null) d.id: d,
      } {
    _resolveParents();
  }

  final Map<String, SrsDeckView> _byId;
  final Map<String, String?> _parent = <String, String?>{};

  /// 因成环被视为顶层的牌组（进同步冲突记录）。
  final Set<String> cycleBroken = <String>{};

  Iterable<SrsDeckView> get decks => _byId.values;

  SrsDeckView? operator [](String id) => _byId[id];

  /// 成环（两端并发把 A 挪到 B 下、B 挪到 A 下）时，环上 deckId 字典序最小的那个视为顶层，确定性打破。
  void _resolveParents() {
    for (final SrsDeckView d in _byId.values) {
      final String? p = d.parentId;
      _parent[d.id] = (p != null && _byId.containsKey(p)) ? p : null;
    }
    for (final String start in _byId.keys.toList()..sort()) {
      final List<String> path = <String>[];
      final Set<String> seen = <String>{};
      String? cur = start;
      while (cur != null && !seen.contains(cur)) {
        seen.add(cur);
        path.add(cur);
        cur = _parent[cur];
      }
      if (cur != null) {
        final int at = path.indexOf(cur);
        final List<String> cycle = path.sublist(at)..sort();
        _parent[cycle.first] = null;
        cycleBroken.add(cycle.first);
      }
    }
  }

  String? parentOf(String id) => _parent[id];

  /// 卡片的有效牌组：[deckId] 不在本树里（牌组在别的设备删了、或卡片的移动先于牌组同步到）
  /// 时归到 [fallback]（默认牌组）。排程配置、浏览页 / 统计页的牌组名与 `deck:` 搜索共用
  /// 这一判据（BUG-3617），不要各写一份。
  String effectiveDeckOf(String deckId, {required String fallback}) =>
      _byId.containsKey(deckId) ? deckId : fallback;

  /// [effectiveDeckOf] 的全名；连 [fallback] 也不在树里时为空串。
  String effectiveDeckNameOf(String deckId, {required String fallback}) {
    final String id = effectiveDeckOf(deckId, fallback: fallback);
    return _byId.containsKey(id) ? fullName(id) : '';
  }

  /// 「父::子」全名。
  String fullName(String id) {
    final List<String> parts = <String>[];
    String? cur = id;
    int guard = 0;
    while (cur != null && guard++ < 64) {
      parts.insert(0, _byId[cur]?.name ?? '?');
      cur = _parent[cur];
    }
    return parts.join('::');
  }

  /// 子树（含自己）。
  List<String> subtree(String id) {
    final List<String> out = <String>[id];
    for (int i = 0; i < out.length; i++) {
      for (final String c in _byId.keys) {
        if (_parent[c] == out[i]) out.add(c);
      }
    }
    return out;
  }

  /// 参数继承：最近一个 own 祖先（顶层恒为 own）。
  SrsDeckView paramsOwner(String id) {
    String? cur = id;
    int guard = 0;
    while (cur != null && guard++ < 64) {
      final SrsDeckView d = _byId[cur]!;
      if (d.ownParams || _parent[cur] == null) return d;
      cur = _parent[cur];
    }
    return _byId[id]!;
  }

  /// own 牌组的优化训练范围：整棵子树里 inherit 的后代，遇到 own 的后代就停（那棵归它自己）。
  List<String> paramsScope(String ownerId) {
    final List<String> out = <String>[ownerId];
    for (int i = 0; i < out.length; i++) {
      for (final String c in _byId.keys) {
        if (_parent[c] == out[i] && !_byId[c]!.ownParams) out.add(c);
      }
    }
    return out;
  }

  /// 某牌组复习时实际用的排程配置：上限 / 最大间隔是自己的，算法 / 参数 / 记忆率 / 学习与重学步长来自 own 祖先
  /// （步长随参数继承，拍板 design-subdeck-steps-inherit；Rust 侧同一条规则在 `sync2/config.rs` `DeckTree::config`）。
  SrsSchedulingConfig schedulingConfig(
    String id, {
    List<double> Function(SrsAlgorithm algorithm)? defaultsOf,
  }) {
    final SrsDeckView self = _byId[id]!;
    final SrsDeckView owner = paramsOwner(id);
    final SrsAlgorithm alg = owner.localAlgorithm;
    final SrsParamSet? set = owner.paramSetFor(alg);
    final List<double> params =
        (set != null && set.params.length == alg.paramCount)
        ? set.params
        : (defaultsOf?.call(alg.memoryAlgorithm) ?? const <double>[]);
    return SrsSchedulingConfig(
      learnStepsMinutes: owner.learnStepsFor(alg),
      relearnStepsMinutes: owner.relearnStepsFor(alg),
      desiredRetention: owner.desiredRetention,
      maxIntervalDays: self.maxIntervalDays,
      algorithm: alg,
      params: params,
    );
  }
}
