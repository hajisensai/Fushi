import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/media/privacy/visible_stat_facts.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/leaderboard/leaderboard_client.dart';
import 'package:fushi_engine/leaderboard/leaderboard_models.dart';
import 'package:fushi_engine/privacy/media_lock.dart';
import 'package:fushi_engine/privacy/media_privacy.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_stats.dart';
import 'package:fushi_engine/srs/srs_stats_loader.dart';
import 'package:fushi_engine/srs/srs_storage.dart';
import 'package:fushi_engine/stats/stat_facts.dart';
import 'package:fushi_engine/stats/year_wrapped.dart';
import 'package:fushi_srs/fushi_srs.dart' show SrsStoreOpenBlocked;
import 'package:url_launcher/url_launcher.dart' show LaunchMode, launchUrl;

import 'package:fushi/i18n/strings.g.dart' show t;
import 'package:fushi/src/leaderboard/leaderboard_service.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/prefs/pref_providers.dart'
    show activeStatCalendarProvider;
import 'package:fushi/src/pages/implementations/statistics_center_page.dart'
    show statsOverviewSrsStorage;
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/stats/wrapped/year_wrapped_link.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/platform/deferred_link_queue.dart';

/// 年度总结深链的冷启动排队（见 [DeferredLinkQueue]）；构造时传 `exclusive: true`——
/// 上一条还在汇总时不并发跑第二条。
typedef YearWrappedLinkQueue = DeferredLinkQueue<YearWrappedLink>;

/// 汇总 [link] 那一年并用浏览器打开回跳页（载荷在 `#d=` 片段里）。
///
/// 口径与统计中心总览相同（同一份 [loadVisibleStatFacts]、复习时长并入），另外：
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
  final StatCalendar calendar = ref.read(activeStatCalendarProvider);
  final bool srsOn = ref.read(srsModuleEnabledProvider);
  final SrsStorage? srs = srsOn
      ? await statsOverviewSrsStorage(() => ref.read(srsStorageProvider.future))
      : null;
  final MediaVisibility visibility = MediaVisibility.fromSnapshot(
    await MediaLockSnapshot.load(db),
  );
  final StatFacts facts = await loadVisibleStatFacts(
    db,
    visibility: () => visibility,
    activityLimit: 0,
    includeCounters: true,
    reviewsFrom: srs == null
        ? null
        : StatReviewSource(srs: srs.core, calendar: calendar),
  );
  final MediaPrivacySnapshot privacy = await MediaPrivacySnapshot.load(db);
  final Map<String, Object?> payload = buildYearWrapped(
    facts: facts,
    year: year,
    resetHour: calendar.dayResetHour,
    isPrivate: privacy.isActivityMediaPrivate,
    mined: <MinedSentenceRow>[
      for (final MinedSentenceRow m in await db.getAllMinedSentences())
        if (!visibility.hidesFavorite(
          source: m.source,
          bookKey: m.bookKey,
          title: m.documentTitle ?? '',
        ))
          m,
    ],
    favoriteSentences: <FavoriteSentenceRow>[
      for (final FavoriteSentenceRow s in await db.getAllFavoriteSentenceRows())
        if (!visibility.hidesFavorite(
          source: s.source,
          bookKey: s.bookKey,
          title: s.bookTitle,
        ))
          s,
    ],
    profileName: await appModel.activeProfileName() ?? '',
    reviews: srsOn ? await _yearReviews(year, ref) : null,
    leaderboard: await _leaderboardIdentity(ref),
  );
  return encodeYearWrapped(payload);
}

/// 当前 Profile 登录的排行榜账户的公开资料；没登录 / 读不到资料时为 null（官网退回手填署名）。
///
/// 只读本机缓存的自己（[LeaderboardService.self]，冷启动时由 `load` 从本机文件读回），
/// 不为这一步发网络请求。
Future<YearWrappedLeaderboard?> _leaderboardIdentity(WidgetRef ref) async {
  final LeaderboardService service = ref.read(leaderboardServiceProvider);
  try {
    await service.load();
  } on Exception catch (error, stack) {
    ErrorLogService.instance.log('yearWrapped.leaderboard', error, stack);
    return null;
  }
  final LeaderboardSelf? self = service.self;
  final LeaderboardClient? client = service.client;
  if (self == null || client == null) return null;
  final LeaderboardAccount account = self.account;
  // id 来自本机缓存的服务端资料：不是合法 id 字符集就当没登录（不带账户），不让整份总结失败。
  final Uri? profile = LeaderboardClient.tryShareUserUrl(
    client.baseUrl,
    account.id,
  );
  if (profile == null) return null;
  final String? avatar = account.avatar;
  return (
    id: account.id,
    nickname: account.nickname,
    discriminator: account.discriminator,
    avatarUrl: avatar == null || avatar.isEmpty
        ? ''
        : client.resolveMedia(avatar).toString(),
    profileUrl: profile.toString(),
  );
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
