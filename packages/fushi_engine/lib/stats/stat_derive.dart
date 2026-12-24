import 'dart:typed_data';

import 'package:fushi_compute/fushi_compute.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/stats/stat_facts.dart';
import 'package:fushi_engine/stats/study_sessions.dart';

/// 学习统计事实面的派生：原始行打包 → Rust（`ffc_stats_*`，
/// `native/fushi_compute/src/stats.rs`）→ 快照解成 [StatFact] / [StudySession]。
///
/// 派生只有 Rust 这一份（没有 Dart 回退），本文件只做格式搬运：[StatChanges] 打包改动，
/// [StatViewRequest] 打包请求，[StatViewDelta] 是一份快照与上一份的差异，套回上一份得到
/// [StatDerived]。打包顺序必须与 `stats.rs` 文件头逐字段一致。常驻状态由
/// `StatFactsService` 持有（`stat_resident.part.dart`）；[deriveStatFacts] 是装一次、取一次的
/// 小输入入口。

/// 一个统计日的合计（总览的范围图 / 所选范围卡 / 学习日历 / 阅读速度）。
final class StatDayTotal {
  const StatDayTotal({
    required this.dateKey,
    required this.chars,
    required this.ms,
  });

  final String dateKey;
  final int chars;
  final int ms;
}

/// 日面事实按 dateKey 的合计（dateKey 首次出现的顺序），与 `stats.rs` 的 `day_totals`
/// 同一口径（`stat_facts_parity_test` 对拍）。只给**已经派生好的**日面切片用（上锁过滤
/// 后的日面、域页签的切片）；整份事实面的合计随加载在后台 isolate 里算好。
List<StatDayTotal> statDayTotalsOf(Iterable<StatFact> daily) {
  final Map<String, ({int chars, int ms})> byDay =
      <String, ({int chars, int ms})>{};
  for (final StatFact f in daily) {
    final ({int chars, int ms}) sum = byDay[f.dateKey] ?? (chars: 0, ms: 0);
    byDay[f.dateKey] = (chars: sum.chars + f.chars, ms: sum.ms + f.ms);
  }
  return <StatDayTotal>[
    for (final MapEntry<String, ({int chars, int ms})> e in byDay.entries)
      StatDayTotal(dateKey: e.key, chars: e.value.chars, ms: e.value.ms),
  ];
}

/// SRS 复习时长的 (统计日, 本地小时) 格子（srs.db 的 `review_grid` 读出的四列；
/// [day] 是自 1970-01-01 的天数，Rust 侧转成统计日 key）。
final class StatReviewGrid {
  StatReviewGrid({
    required this.day,
    required this.hour,
    required this.ms,
    required this.last,
  }) : assert(
         day.length == hour.length &&
             hour.length == ms.length &&
             ms.length == last.length,
       );

  static final StatReviewGrid empty = StatReviewGrid(
    day: Int64List(0),
    hour: Int64List(0),
    ms: Int64List(0),
    last: Int64List(0),
  );

  final Int64List day;
  final Int64List hour;
  final Int64List ms;
  final Int64List last;

  int get length => day.length;
}

/// 一份快照的全部产物。
final class StatDerived {
  const StatDerived._({
    required this.generation,
    required this.hourlyFrom,
    required this.daily,
    required this.legacyHourly,
    required this.hourly,
    required this.sessions,
    required this.dayTotals,
    required this.bookDayTotals,
    required this.activityRows,
    required this.segmentLookups,
  });

  static const StatDerived _empty = StatDerived._(
    generation: -1,
    hourlyFrom: 0,
    daily: <StatFact>[],
    legacyHourly: <StatFact>[],
    hourly: <StatFact>[],
    sessions: <StudySession>[],
    dayTotals: <StatDayTotal>[],
    bookDayTotals: <StatDayTotal>[],
    activityRows: <ActivityEventRow>[],
    segmentLookups: <LookupMiningCounterRow>[],
  );

  /// 这份快照在 Rust 状态里的代际（下一次取快照时告诉它手里是哪一份）。
  final int generation;
  final int hourlyFrom;

  final List<StatFact> daily;
  final List<StatFact> legacyHourly;

  /// [legacyHourly] 接 [daily] 的第 [hourlyFrom] 条往后（同一批 [StatFact] 对象）。
  final List<StatFact> hourly;
  final List<StudySession> sessions;
  final List<StatDayTotal> dayTotals;
  final List<StatDayTotal> bookDayTotals;
  final List<ActivityEventRow> activityRows;

  /// 段内查词按（媒体种类, 媒体, 统计日）的合计（请求要了才有）。
  final List<LookupMiningCounterRow> segmentLookups;
}

/// 输入格式版本（`stats.rs` 的 `INPUT_VERSION`）。
const int _kInputVersion = 4;

/// 一批改动（`ffc_stats_apply` 的输入）：除段之外，每个方法都是**整份替换**那张表。
final class StatChanges {
  final FfcStatInput _p = FfcStatInput()..int64(_kInputVersion);

  FfcStatInput get packed => _p;

  void _op(int code, int rows) => _p
    ..int64(code)
    ..int64(rows);

  void epubs(List<EpubBookMeta> rows) {
    _op(1, rows.length);
    for (final EpubBookMeta e in rows) {
      _p
        ..string(e.title)
        ..string(e.bookKey)
        ..string(e.format);
    }
  }

  void reading(List<ReadingStatisticRow> rows) {
    _op(2, rows.length);
    for (final ReadingStatisticRow r in rows) {
      _p
        ..string(r.title)
        ..string(r.dateKey)
        ..int64(r.readingTimeMs)
        ..int64(r.charactersRead)
        ..int64(r.pagesRead)
        ..int64(r.lastStatisticModified);
    }
  }

  void watch(List<VideoWatchStatisticRow> rows) {
    _op(3, rows.length);
    for (final VideoWatchStatisticRow w in rows) {
      _p
        ..string(w.bookUid ?? '')
        ..string(w.title)
        ..string(w.dateKey)
        ..int64(w.watchTimeMs)
        ..int64(w.subtitleChars)
        ..int64(w.lastModified);
    }
  }

  void readingHourly(List<ReadingHourlyLogRow> rows) {
    _op(4, rows.length);
    for (final ReadingHourlyLogRow h in rows) {
      _p
        ..string(h.format)
        ..string(h.dateKey)
        ..int64(h.hour)
        ..int64(h.readingTimeMs);
    }
  }

  void videoHourly(List<VideoHourlyLogRow> rows) {
    _op(5, rows.length);
    for (final VideoHourlyLogRow h in rows) {
      _p
        ..string(h.dateKey)
        ..int64(h.hour)
        ..int64(h.watchTimeMs);
    }
  }

  void _names(int code, Map<String, String> names) {
    _op(code, names.length);
    names.forEach((String id, String name) {
      _p
        ..string(id)
        ..string(name);
    });
  }

  /// 已从库移除的游戏：会话行上的快照名。
  void gameTitles(Map<String, String> titles) => _names(6, titles);

  void gameDaily(List<(String, String, int)> rows) {
    _op(7, rows.length);
    for (final (String id, String dateKey, int seconds) in rows) {
      _p
        ..string(id)
        ..string(dateKey)
        ..int64(seconds);
    }
  }

  void gameActivity(List<ActivityEventRow> rows) {
    _op(8, rows.length);
    for (final ActivityEventRow e in rows) {
      _p
        ..string(e.mediaKey ?? '')
        ..string(e.title)
        ..string(e.dateKey)
        ..int64(e.charsDelta ?? 0)
        ..int64(e.timestampMs);
    }
  }

  /// 按 uid 增改这些段。
  void upsertSegments(List<StudySegmentRow> rows) {
    _op(9, rows.length);
    for (final StudySegmentRow s in rows) {
      _p
        ..string(s.uid)
        ..string(s.deviceId)
        ..string(s.mediaKind)
        ..string(s.mediaKey)
        ..string(s.title)
        ..string(s.format)
        ..string(s.dateKey)
        ..int64(s.startAt)
        ..int64(s.endAt)
        ..int64(s.hour)
        ..int64(s.durationMs)
        ..int64(s.chars)
        ..int64(s.pages)
        ..int64(s.lookups);
    }
  }

  void removeSegments(Iterable<String> uids) {
    _op(10, uids.length);
    uids.forEach(_p.string);
  }

  void gameSessions(List<GalgameSessionRow> rows) {
    _op(11, rows.length);
    for (final GalgameSessionRow g in rows) {
      _p
        ..string(g.gameId)
        ..string(g.dateKey)
        ..string(g.deviceId)
        ..int64(g.id)
        ..int64(g.startMs)
        ..int64(g.endMs)
        ..int64(g.durationSeconds);
    }
  }

  /// 库内游戏的显示名。
  void gameNames(Map<String, String> names) => _names(12, names);
}

/// 要一份什么样的快照（`ffc_stats_view` 的输入）。
final class StatViewRequest {
  const StatViewRequest({
    required this.skeletonLimit,
    this.mediaKind,
    this.activityLimit = 0,
    this.lookups = false,
    this.base = -1,
    this.reviews,
    this.legacyToken = 0,
    this.legacyActivityAt = const <int>[],
  });

  /// null = 全域。
  final String? mediaKind;
  final int activityLimit;

  /// 取最近几条游玩会话当会话流骨架。
  final int skeletonLimit;

  /// 要不要 [StatDerived.segmentLookups]。
  final bool lookups;

  /// 手里那份快照的 [StatDerived.generation]；-1 = 没有。
  final int base;
  final StatReviewGrid? reviews;

  /// legacy 活动行那张表的版本：变了，同一个下标就不再是同一行。
  final int legacyToken;

  /// legacy 活动行的时刻（按行的顺序）。
  final List<int> legacyActivityAt;

  StatViewRequest withLegacyActivity(List<int> at) => StatViewRequest(
    mediaKind: mediaKind,
    activityLimit: activityLimit,
    skeletonLimit: skeletonLimit,
    lookups: lookups,
    base: base,
    reviews: reviews,
    legacyToken: legacyToken,
    legacyActivityAt: at,
  );

  FfcStatInput pack() {
    final FfcStatInput p = FfcStatInput()
      ..int64(_kInputVersion)
      ..int64(activityLimit)
      ..int64(skeletonLimit)
      ..int64(lookups ? 1 : 0)
      ..int64(base)
      ..int64(legacyToken)
      ..string(mediaKind ?? '');
    final StatReviewGrid grid = reviews ?? StatReviewGrid.empty;
    p.int64(grid.length);
    for (int i = 0; i < grid.length; i++) {
      p
        ..int64(grid.day[i])
        ..int64(grid.hour[i])
        ..int64(grid.ms[i])
        ..int64(grid.last[i]);
    }
    p.int64(legacyActivityAt.length);
    legacyActivityAt.forEach(p.int64);
    return p;
  }
}

/// 一张表的差异：[parts] 依次拼接，`(from ≥ 0, n)` 取旧表那一截，`(-1, n)` 接着取 [fresh]。
final class _ListDelta<T> {
  const _ListDelta(this.parts, this.fresh);

  final List<(int from, int length)> parts;
  final List<T> fresh;

  /// 什么都没变时返回 [old] 本身（几份快照共用一个列表，不各拷一份）。
  List<T> applyTo(List<T> old) => mapped(old, (T v) => v);

  List<R> mapped<R>(List<R> old, R Function(T fresh) resolve) {
    if (parts.isEmpty && old.isEmpty) return old;
    if (parts.length == 1 && parts.single == (0, old.length)) return old;
    final List<R> out = <R>[];
    int at = 0;
    for (final (int from, int length) in parts) {
      if (from >= 0) {
        out.addAll(old.getRange(from, from + length));
      } else {
        out.addAll(fresh.getRange(at, at + length).map(resolve));
        at += length;
      }
    }
    return out;
  }
}

/// 活动流的一条新行：段 / 游玩会话合成的行，或 legacy 活动行的下标（行对象在调用方）。
typedef _ActivityItem = ({ActivityEventRow? row, int legacy});

/// 一份快照与调用方手里那份的差异（可跨 isolate 发送）。
final class StatViewDelta {
  StatViewDelta._({
    required this.generation,
    required this.incremental,
    required this.hourlyFrom,
    required _ListDelta<StatFact> daily,
    required _ListDelta<StatFact> legacyHourly,
    required _ListDelta<StudySession> sessions,
    required _ListDelta<StatDayTotal> dayTotals,
    required _ListDelta<StatDayTotal> bookDayTotals,
    required _ListDelta<_ActivityItem> activity,
    required _ListDelta<LookupMiningCounterRow> lookups,
  }) : _daily = daily,
       _legacyHourly = legacyHourly,
       _sessions = sessions,
       _dayTotals = dayTotals,
       _bookDayTotals = bookDayTotals,
       _activity = activity,
       _lookups = lookups;

  /// 从 [state] 取一份快照。
  factory StatViewDelta.read(FfcStatState state, StatViewRequest request) =>
      _decode(state.view(request.pack()));

  final int generation;

  /// false = 整份（旧表当作空）。
  final bool incremental;
  final int hourlyFrom;
  final _ListDelta<StatFact> _daily;
  final _ListDelta<StatFact> _legacyHourly;
  final _ListDelta<StudySession> _sessions;
  final _ListDelta<StatDayTotal> _dayTotals;
  final _ListDelta<StatDayTotal> _bookDayTotals;
  final _ListDelta<_ActivityItem> _activity;
  final _ListDelta<LookupMiningCounterRow> _lookups;

  /// 套到手里那份（请求里 `base` 指的那份）上。[legacyActivity] 是 legacy 活动行本身。
  StatDerived applyTo(
    StatDerived? held, {
    List<ActivityEventRow> legacyActivity = const <ActivityEventRow>[],
  }) {
    if (incremental && held == null) {
      throw InvariantError(
        'stat view delta without the snapshot it is based on',
      );
    }
    final StatDerived old = incremental ? held! : StatDerived._empty;
    final List<StatFact> daily = _daily.applyTo(old.daily);
    final List<StatFact> legacyHourly = _legacyHourly.applyTo(old.legacyHourly);
    final bool sameHourly =
        identical(daily, old.daily) &&
        identical(legacyHourly, old.legacyHourly) &&
        hourlyFrom == old.hourlyFrom;
    return StatDerived._(
      generation: generation,
      hourlyFrom: hourlyFrom,
      daily: daily,
      legacyHourly: legacyHourly,
      hourly: sameHourly
          ? old.hourly
          : <StatFact>[
              ...legacyHourly,
              ...daily.getRange(hourlyFrom, daily.length),
            ],
      sessions: _sessions.applyTo(old.sessions),
      dayTotals: _dayTotals.applyTo(old.dayTotals),
      bookDayTotals: _bookDayTotals.applyTo(old.bookDayTotals),
      activityRows: _activity.mapped(
        old.activityRows,
        (_ActivityItem a) => a.row ?? legacyActivity[a.legacy],
      ),
      segmentLookups: _lookups.applyTo(old.segmentLookups),
    );
  }
}

/// 整份派生：装一次、取一次、扔掉。大库上是几十毫秒的同步调用，只在后台 isolate 调
/// （[deriveStudySessions] 是给编辑预览 / 测试的小输入入口）。
StatDerived deriveStatFacts(
  StatChanges changes,
  StatViewRequest request, {
  List<ActivityEventRow> legacyActivity = const <ActivityEventRow>[],
  Duration gap = kStudySessionGap,
}) {
  final FfcStatState state = openStatState(gap: gap);
  try {
    state.apply(changes.packed);
    return StatViewDelta.read(
      state,
      request,
    ).applyTo(null, legacyActivity: legacyActivity);
  } finally {
    state.close();
  }
}

/// 一份空的派生状态。
FfcStatState openStatState({Duration gap = kStudySessionGap}) =>
    FfcStatState.open(gapMs: gap.inMilliseconds);

/// 段合成的活动流行（id=0 哨兵，display-only 不落库——与互联远端行同一手法），喂既有
/// `aggregateActivityEvents`：同日同媒体多段按 30 分钟 gap 归并成 session 数，时长 /
/// 字数求和。eventType 按 kind：book→read、video→watch、game→game。写零的段 Rust 侧
/// 已排除（与事实面同一判据）。
ActivityEventRow _segmentActivityRow({
  required String kind,
  required String key,
  required String title,
  required String dateKey,
  required int endAt,
  required int durationMs,
  required int chars,
}) => ActivityEventRow(
  id: 0,
  eventType: switch (kind) {
    kActivityMediaVideo => kActivityWatch,
    kActivityMediaGame => kActivityGame,
    _ => kActivityRead,
  },
  mediaType: kind,
  title: title,
  mediaKey: key,
  dateKey: dateKey,
  timestampMs: endAt,
  durationMs: durationMs,
  charsDelta: chars,
);

/// 游玩会话合成的「游玩」活动行（id=0 哨兵）：v92 前 `GalgamePlayTracker` 会在
/// galgame_sessions 之外再写一条带 durationMs 的 game 活动行（第二本账），现在只在读取
/// 时合成。title 取库内显示名；游戏已从库移除时是会话行上的快照名（v113），都没有才空串
/// （展示层回退 mediaKey）。
ActivityEventRow _gameActivityRow({
  required String key,
  required String title,
  required String dateKey,
  required int endAt,
  required int durationMs,
}) => ActivityEventRow(
  id: 0,
  eventType: kActivityGame,
  mediaType: kActivityMediaGame,
  title: title,
  mediaKey: key,
  dateKey: dateKey,
  timestampMs: endAt,
  durationMs: durationMs,
  charsDelta: null,
);

StatViewDelta _decode(FfcStatSnapshot snap) {
  final Int64List v = snap.ints;
  final List<String> s = snap.strings;
  int i = 0;

  _ListDelta<T> list<T>(T Function() item) {
    final int total = v[i++];
    final int nParts = v[i++];
    final List<(int, int)> parts = <(int, int)>[];
    final List<T> fresh = <T>[];
    int rows = 0;
    for (int k = 0; k < nParts; k++) {
      final int from = v[i];
      final int length = v[i + 1];
      i += 2;
      parts.add((from, length));
      rows += length;
      if (from >= 0) continue;
      for (int n = 0; n < length; n++) {
        fresh.add(item());
      }
    }
    if (rows != total) {
      throw InvariantError('ffc_stats_view: $rows rows, expected $total');
    }
    return _ListDelta<T>(parts, fresh);
  }

  StatFact fact() {
    final StatFact f = StatFact(
      mediaKind: s[v[i]],
      mediaKey: s[v[i + 1]],
      title: s[v[i + 2]],
      format: s[v[i + 3]],
      dateKey: s[v[i + 4]],
      hour: v[i + 5],
      ms: v[i + 6],
      chars: v[i + 7],
      pages: v[i + 8],
      lastActiveMs: v[i + 9],
    );
    i += 10;
    return f;
  }

  StudySession session() {
    final int at = i;
    i += 10;
    final int? gameSessionId = v[i++] >= 0 ? v[i++] : null;
    final int nUids = v[i++];
    final List<String> uids = List<String>.generate(
      nUids,
      (int k) => s[v[i + k]],
      growable: false,
    );
    i += nUids;
    return StudySession(
      mediaKind: s[v[at]],
      mediaKey: s[v[at + 1]],
      title: s[v[at + 2]],
      format: s[v[at + 3]],
      deviceId: s[v[at + 4]],
      startAt: v[at + 5],
      endAt: v[at + 6],
      durationMs: v[at + 7],
      chars: v[at + 8],
      pages: v[at + 9],
      segmentUids: uids,
      gameSessionId: gameSessionId,
    );
  }

  StatDayTotal day() {
    final StatDayTotal t = StatDayTotal(
      dateKey: s[v[i]],
      chars: v[i + 1],
      ms: v[i + 2],
    );
    i += 3;
    return t;
  }

  _ActivityItem activity() {
    final int tag = v[i++];
    final int at = i;
    switch (tag) {
      case 0:
        i += 1;
        return (row: null, legacy: v[at]);
      case 1:
        i += 7;
        return (
          row: _segmentActivityRow(
            kind: s[v[at]],
            key: s[v[at + 1]],
            title: s[v[at + 2]],
            dateKey: s[v[at + 3]],
            endAt: v[at + 4],
            durationMs: v[at + 5],
            chars: v[at + 6],
          ),
          legacy: -1,
        );
      case 2:
        i += 5;
        return (
          row: _gameActivityRow(
            key: s[v[at]],
            title: s[v[at + 1]],
            dateKey: s[v[at + 2]],
            endAt: v[at + 3],
            durationMs: v[at + 4],
          ),
          legacy: -1,
        );
      default:
        throw InvariantError('ffc_stats_view: bad activity source $tag');
    }
  }

  // 与 `lookup_mining_counters` 同形（`FushiDatabase.getStudySegmentLookupCounters`）。
  LookupMiningCounterRow lookup() {
    final LookupMiningCounterRow row = LookupMiningCounterRow(
      id: 0,
      sourceType: s[v[i]],
      bookKey: s[v[i + 1]],
      title: s[v[i + 2]],
      dateKey: s[v[i + 3]],
      lookupCount: v[i + 4],
      mineCount: 0,
    );
    i += 5;
    return row;
  }

  final int generation = v[i++];
  final bool incremental = v[i++] == 1;
  final int hourlyFrom = v[i++];
  final StatViewDelta delta = StatViewDelta._(
    generation: generation,
    incremental: incremental,
    hourlyFrom: hourlyFrom,
    daily: list(fact),
    legacyHourly: list(fact),
    sessions: list(session),
    dayTotals: list(day),
    bookDayTotals: list(day),
    activity: list(activity),
    lookups: list(lookup),
  );
  if (i != v.length) {
    throw InvariantError('ffc_stats_view: trailing snapshot data');
  }
  return delta;
}
