import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/privacy/media_lock.dart';
import 'package:fushi_engine/privacy/media_privacy.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_stats.dart';
import 'package:fushi_engine/srs/srs_stats_loader.dart';
import 'package:fushi_engine/srs/srs_storage.dart';
import 'package:fushi_engine/stats/stat_facts.dart';
import 'package:fushi_engine/stats/study_sessions.dart';
import 'package:fushi_engine/stats/year_wrapped.dart';
import 'package:fushi_srs/fushi_srs.dart' show SrsStoreOpenBlocked;
import 'package:url_launcher/url_launcher.dart' show LaunchMode, launchUrl;

import 'package:fushi/i18n/strings.g.dart' show t;
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/statistics_center_page.dart'
    show statsOverviewSrsStorage;
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/stats/wrapped/year_wrapped_link.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// 年度总结深链的排队：冷启动时链接先于 app 初始化到达，就绪后的首帧再落地（同
/// `LeaderboardDeepLinkQueue`）。同一时刻只留最新的一条。
class YearWrappedLinkQueue {
  YearWrappedLinkQueue({required this.isActive, required this.run});

  /// 宿主（根 widget）是否还挂着；帧回调跑到时已卸载就丢弃。
  final bool Function() isActive;

  /// 真正的落地动作（见 [runYearWrappedLink]）。
  final Future<void> Function(YearWrappedLink link) run;

  YearWrappedLink? _pending;
  bool _scheduled = false;
  bool _running = false;

  @visibleForTesting
  YearWrappedLink? get pending => _pending;

  /// 链接到达：先存下；[ready]（app 已初始化）时立刻排到下一帧。
  void enqueue(YearWrappedLink link, {required bool ready}) {
    _pending = link;
    if (ready) schedule();
  }

  /// 有排队的链接就在下一帧落地。根 build 每次都会调，重复调用是 no-op。上一条还在汇总
  /// 时不并发跑第二条：跑完再看队里有没有新的。
  void schedule() {
    if (_scheduled || _running || _pending == null) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      final YearWrappedLink? link = _pending;
      _pending = null;
      if (link == null || !isActive()) return;
      _running = true;
      unawaited(
        run(link).whenComplete(() {
          _running = false;
          if (isActive()) schedule();
        }),
      );
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }
}

/// 汇总 [link] 那一年并用浏览器打开回跳页（载荷在 `#d=` 片段里）。
///
/// 口径与统计中心总览相同（同一份 [loadStatFacts]、复习时长并入），另外：
/// - 上锁作品**不论本次会话是否已解锁**都整行去掉：载荷要离开 app，解锁只对本机界面有效；
/// - 私密作品（含上锁、私密媒体源里的）计入总量但不带标题（[buildYearWrapped] 的隐私说明）。
///
/// 失败只提示一条 toast（不打开浏览器）。
Future<void> runYearWrappedLink(YearWrappedLink link, WidgetRef ref) async {
  FushiToast.show(msg: t.stats_wrapped_preparing);
  try {
    final String fragment = await _buildFragment(link.year, ref);
    final Uri target = link.returnUri.replace(fragment: 'd=$fragment');
    if (!await launchUrl(target, mode: LaunchMode.externalApplication)) {
      FushiToast.show(msg: t.stats_wrapped_failed);
    }
  } on Exception catch (error, stack) {
    ErrorLogService.instance.log('runYearWrappedLink', error, stack);
    FushiToast.show(msg: t.stats_wrapped_failed);
  }
}

Future<String> _buildFragment(int year, WidgetRef ref) async {
  final AppModel appModel = ref.read(appProvider);
  final FushiDatabase db = appModel.database;
  final bool srsOn = ref.read(srsModuleEnabledProvider);
  final SrsStorage? srs = srsOn
      ? await statsOverviewSrsStorage(() => ref.read(srsStorageProvider.future))
      : null;
  final MediaVisibility visibility = MediaVisibility.fromSnapshot(
    await MediaLockSnapshot.load(db),
  );
  final StatFacts raw = await loadStatFacts(
    db,
    activityLimit: 0,
    includeCounters: true,
    reviewsFrom: srs?.core,
  );
  final MediaPrivacySnapshot privacy = await MediaPrivacySnapshot.load(db);
  final Map<String, Object?> payload = buildYearWrapped(
    facts: visibility.visibleStatFacts(raw),
    sessions: <StudySession>[
      for (final StudySession s in raw.sessions)
        if (!visibility.hidesWork(key: s.mediaKey, title: s.title)) s,
    ],
    year: year,
    resetHour: FushiDatabase.statDayResetHour,
    isPrivate: (String kind, String key) =>
        key.isNotEmpty &&
        switch (kind) {
          'book' => privacy.isBookPrivate(key),
          'video' => privacy.isVideoPrivate(key),
          'game' => privacy.isGamePrivate(key),
          _ => false,
        },
    mined: await db.getAllMinedSentences(),
    favoriteSentences: await db.getAllFavoriteSentenceRows(),
    profileName: await appModel.activeProfileName() ?? '',
    reviews: srsOn ? await _yearReviews(year, ref) : null,
  );
  return encodeYearWrapped(payload);
}

/// [year] 这一自然年（按 SRS 日界）的复习合计；复习库打不开 / 这一年还没开始时为 null。
Future<YearWrappedReviews?> _yearReviews(int year, WidgetRef ref) async {
  final SrsDbStore? store;
  try {
    store = await ref.read(srsStoreProvider.future);
  } on SrsStoreOpenBlocked {
    return null;
  } on SrsLegacyMainDatabasePending {
    return null;
  }
  if (store == null) return null;
  final SrsStatsLoad load = await loadSrsStats(store);
  final int today = load.today;
  final int first = load.day.dayIndexOf(
    DateTime(year, 1, 1, 12).millisecondsSinceEpoch,
  );
  final int last = load.day.dayIndexOf(
    DateTime(year, 12, 31, 12).millisecondsSinceEpoch,
  );
  if (first > today) return null;
  const String key = 'year';
  final SrsStatsReport report = await load.report(
    windows: <String, SrsStatsWindow>{
      key: SrsStatsWindow(today - first, last >= today ? 0 : today - last),
    },
  );
  final SrsStatsWindowResult? window = report.windows[key];
  if (window == null) return null;
  return (
    count: window.totals.count,
    ms: window.totals.durationMs,
    correct: window.retention.correct,
    rated: window.retention.total,
  );
}
