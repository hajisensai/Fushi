import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/srs/srs_providers.dart';

/// 「做完还要多久」的两种写法：1×1 小组件 / 锁屏圆形用 `short`（"12m"），别处用 `long`（"~12 min"）。
///
/// 估算本身在内核（`native/fushi_fsrs/src/store/due_cost.rs`，经 `SrsDueCosts.etaFor` 按顶层牌组乘上计数）；这里只排文案：分钟向上取整、
/// 至少 1 分钟；不到 100 分钟按分钟写，再长按小时 + 分钟（短写法 10 小时起只写小时，1×1 放得下）。
({String short, String long}) formatSrsDueEta(Duration eta) {
  final int ms = eta.inMilliseconds < 0 ? 0 : eta.inMilliseconds;
  final int ceilMinutes =
      (ms + Duration.millisecondsPerMinute - 1) ~/
      Duration.millisecondsPerMinute;
  final int minutes = ceilMinutes < 1 ? 1 : ceilMinutes;
  if (minutes < 100) {
    return (
      short: t.srs_due_eta_short_minutes(n: minutes),
      long: t.srs_due_eta_long_minutes(n: minutes),
    );
  }
  final int h = minutes ~/ 60;
  final int m = minutes % 60;
  return (
    short: h >= 10
        ? t.srs_due_eta_short_hours(h: h)
        : t.srs_due_eta_short_hours_minutes(
            h: h,
            m: m.toString().padLeft(2, '0'),
          ),
    long: t.srs_due_eta_long_hours(h: h, m: m),
  );
}

/// 每张待复习卡做完的期望用时，整体一份、每个顶层牌组一份（[SrsDbStore.dueCost]，内核按最近 10 个有作答的 SRS 日
/// 估算）：首页复习条与桌面小组件共用这一份，复习数据变了（[srsStatsRevisionProvider]）就重读。没有复习库时为 null。
final FutureProvider<SrsDueCosts?> srsDueCostProvider =
    FutureProvider<SrsDueCosts?>((Ref ref) async {
      ref.watch(srsStatsRevisionProvider);
      final SrsDbStore? store = await ref.watch(srsStoreProvider.future);
      return store?.dueCost();
    });
