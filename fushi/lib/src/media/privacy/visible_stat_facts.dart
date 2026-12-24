/// app 侧读统计事实的**唯一入口**（BUG-6381）：默认拿到的就是去掉上锁作品
/// （本次会话未解锁）之后的那一份，与统计页、书架同一个口径（[MediaVisibility]）。
///
/// - 展示、导出、控制通道一律 [loadVisibleStatFacts] / [loadVisibleStatRecency]；
/// - 确实要全量的（不展示作品的目标分子、用户已打开的那部作品、按 uid 改写会话）走
///   [loadRawStatFacts]，必须写明 [StatRawUse]，并在守卫
///   `test/media/privacy/visible_stat_facts_guard_test.dart` 的清单里登记。
///
/// `lib/` 里别处直接引用引擎的 `loadStatFacts` / `loadStatRecency` /
/// `StatFactsService` 取事实会被同一条守卫判红。
///
/// 过滤发生在共享缓存**之后**：上锁口径不进 `StatFactsService` 的请求键与失效依赖，
/// 锁定 / 解锁不让事实面重读；同一份事实 × 同一口径的过滤结果按身份记住
/// （[MediaVisibility.visibleStatFacts]），没有要藏的时就是缓存里的原对象。
library;

import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/stats/stat_facts.dart';

/// 为什么要未过滤的统计事实。新增一项前先确认结果不会把上锁作品的标题或数值放上屏。
enum StatRawUse {
  /// 学习目标的分子（环、进度、近 7 日日均提示）：目标不列作品，按全量算
  /// （拍板台 qiqSbvdxrk 的实现 41794ff2bba，阅读统计页目标环）。
  studyGoals,

  /// 用户正开着的那一部作品自己的统计（阅读器 / 漫画 / 视频页内的侧栏），只读这一部
  /// （`StatFactsScope.media`）；内容本身就在屏上，中途重新上锁不该让读数归零。
  openedWork,

  /// 要改写的是真实会话（撤销最近一次学习），不展示。
  sessionWrite,
}

/// 统计事实面，去掉上锁作品。参数同引擎的 `loadStatFacts`。
///
/// [visibility]：页面传「取自己此刻的口径」（[MediaVisibilityDependent.mediaVisibility]，
/// 口径变了页面会重载）；事实读完才取，读取期间上的锁也算数。没有 BuildContext 的
/// 调用方省略，现读一份。
Future<StatFacts> loadVisibleStatFacts(
  FushiDatabase db, {
  MediaVisibility Function()? visibility,
  int activityLimit = 0,
  bool includeCounters = false,
  int? profileId,
  StatReviewSource? reviewsFrom,
  StatFactsScope scope = StatFactsScope.all,
}) async {
  final StatFacts facts = await loadStatFacts(
    db,
    activityLimit: activityLimit,
    includeCounters: includeCounters,
    profileId: profileId,
    reviewsFrom: reviewsFrom,
    scope: scope,
  );
  final MediaVisibility now =
      visibility?.call() ?? await MediaVisibility.load(db);
  return now.visibleStatFacts(facts);
}

/// [mediaKind] 域的「最近读 / 看 / 玩」，去掉上锁作品。
Future<StatRecency> loadVisibleStatRecency(
  FushiDatabase db,
  String mediaKind,
) async {
  final StatRecency recency = await loadStatRecency(db, mediaKind);
  final MediaVisibility visibility = await MediaVisibility.load(db);
  if (!visibility.hidesAnything) return recency;
  return (
    byKey: <String, int>{
      for (final MapEntry<String, int> e in recency.byKey.entries)
        if (!visibility.hidesWork(key: e.key)) e.key: e.value,
    },
    legacyByTitle: <String, int>{
      for (final MapEntry<String, int> e in recency.legacyByTitle.entries)
        if (!visibility.hidesWork(title: e.key)) e.key: e.value,
    },
  );
}

/// 未过滤的统计事实面，含上锁作品；[use] 写明用途（见 [StatRawUse]）。
Future<StatFacts> loadRawStatFacts(
  FushiDatabase db, {
  required StatRawUse use,
  int activityLimit = 0,
  bool includeCounters = false,
  int? profileId,
  StatFactsScope scope = StatFactsScope.all,
}) {
  assert(
    use != StatRawUse.openedWork || scope.isMedia,
    'StatRawUse.openedWork reads the opened work only',
  );
  return loadStatFacts(
    db,
    activityLimit: activityLimit,
    includeCounters: includeCounters,
    profileId: profileId,
    scope: scope,
  );
}
