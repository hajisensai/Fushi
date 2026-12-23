// 统计事实面的读库与派生。跨全历史的请求（全域 / 一个域）共用一份常驻派生状态
// （[_ResidentStats]，状态在 Rust）：写过几段就只重读那几段、只把碰到的行交回来；只读一小撮
// 行的请求（单媒体、某日之后）照旧每次读一遍、派生一遍、扔掉。
part of 'stat_facts.dart';

/// 事实面的一个数据来源：读一张表里的一类行。段（`study_segments`）不在其中——它按行增量。
enum _StatSource {
  epubs,
  reading,
  watch,
  readingHourly,
  videoHourly,
  gamePlay,
  gameNames,

  /// v92 前的游戏 hook 字数行。
  gameActivity,

  /// 活动流里的 legacy 行（最近 N 条，N 随请求）。
  activityRows,
  mining,
  lookupCounters,
  favoriteWords,
  favoriteSentences;

  /// 所在的表（只拿来比修订号）。
  String get table => switch (this) {
    epubs => 'epub_books',
    reading => kStatFactTables.reading,
    watch => kStatFactTables.watch,
    readingHourly => kStatFactTables.readingHourly,
    videoHourly => kStatFactTables.videoHourly,
    gamePlay => kStatFactTables.gamePlay,
    gameNames => 'galgames',
    gameActivity || activityRows => kStatFactTables.activity,
    mining => kStatFactTables.mining,
    lookupCounters => kStatFactTables.lookup,
    favoriteWords => 'favorite_words',
    favoriteSentences => kStatFactTables.favoriteSentences,
  };

  /// 这样一次请求要读哪些来源。[_readStatSources] 只读列在这里的，条目的失效依赖
  /// （[StatFactsService.tablesReadBy]）由它推出，两边对不上在结构上不会发生。
  static Set<_StatSource> neededBy({
    required StatFactsScope scope,
    required int activityLimit,
    required bool includeCounters,
  }) => <_StatSource>{
    if (scope.covers(kActivityMediaBook)) ...<_StatSource>[
      epubs,
      reading,
      // legacy 小时行没有身份，单媒体范围下不读（它们不属于任何一本）。
      if (!scope.isMedia) readingHourly,
    ],
    if (scope.covers(kActivityMediaVideo)) ...<_StatSource>[
      watch,
      if (!scope.isMedia) videoHourly,
    ],
    if (scope.covers(kActivityMediaGame)) ...<_StatSource>[
      gamePlay,
      gameNames,
      gameActivity,
    ],
    if (activityLimit > 0) activityRows,
    if (includeCounters) ...<_StatSource>[
      lookupCounters,
      // 单媒体范围只要本媒体的查词 / 制卡计数（制卡日计数 / 收藏不分书）。
      if (!scope.isMedia) ...<_StatSource>[
        mining,
        favoriteWords,
        favoriteSentences,
      ],
    ],
  };
}

/// 一次读出来的原始行；null = 这次没读那个来源。
final class _StatRows {
  List<EpubBookMeta>? epubs;
  List<ReadingStatisticRow>? reading;
  List<VideoWatchStatisticRow>? watch;
  List<ReadingHourlyLogRow>? readingHourly;
  List<VideoHourlyLogRow>? videoHourly;
  List<(String, String, int)>? gameDaily;
  Map<String, String>? gameTitles;
  List<GalgameSessionRow>? gameSessions;
  Map<String, String>? gameNames;
  List<ActivityEventRow>? gameActivity;
  List<ActivityEventRow>? activityRows;
  List<MiningStatisticRow>? mining;
  List<LookupMiningCounterRow>? lookupCounters;
  List<FavoriteWordRow>? favoriteWords;
  List<FavoriteSentenceStatRow>? favoriteSentences;

  /// 派生要用的那些来源打包进 [into]（计数面与活动流的 legacy 行留在 Dart）。
  void pack(StatChanges into) {
    void add<T>(T? rows, void Function(T rows) put) {
      if (rows != null) put(rows);
    }

    add(epubs, into.epubs);
    add(reading, into.reading);
    add(watch, into.watch);
    add(readingHourly, into.readingHourly);
    add(videoHourly, into.videoHourly);
    add(gameTitles, into.gameTitles);
    add(gameDaily, into.gameDaily);
    add(gameSessions, into.gameSessions);
    add(gameNames, into.gameNames);
    add(gameActivity, into.gameActivity);
  }

  /// 打包之后调用方还要用的那些行（跨 isolate 只带它们回去）。
  _StatRows get kept => _StatRows()
    ..epubs = epubs
    ..activityRows = activityRows
    ..mining = mining
    ..lookupCounters = lookupCounters
    ..favoriteWords = favoriteWords
    ..favoriteSentences = favoriteSentences;

  /// 用 [newer] 读到的替换自己手里的。
  void adopt(_StatRows newer) {
    epubs = newer.epubs ?? epubs;
    mining = newer.mining ?? mining;
    lookupCounters = newer.lookupCounters ?? lookupCounters;
    favoriteWords = newer.favoriteWords ?? favoriteWords;
    favoriteSentences = newer.favoriteSentences ?? favoriteSentences;
  }
}

/// 会话流骨架取最近几条游玩会话。
int _skeletonLimitOf(_StatLoad request) => request.activityLimit <= 0
    ? kRecentGameSessionsLimit
    : request.activityLimit;

/// 读 [sources] 这些来源在 [request] 范围内的行。互不依赖，一次全部发出去让 Drift 后台
/// 执行器流水线化，而不是每个都等上一个往返回来。
Future<_StatRows> _readStatSources(
  FushiDatabase db,
  _StatLoad request,
  Set<_StatSource> sources, {
  required int gameSessionLimit,
}) async {
  final int profile = request.profile;
  final StatFactsScope scope = request.scope;
  final String? mediaKey = scope.mediaKey;
  final String? fallbackTitle = scope._fallbackTitle;
  final String? fromDateKey = scope.fromDateKey;
  // v105：legacy 四表与 legacy 活动行没有 Profile 维度，只给归属 Profile。
  final bool legacyVisible = request.legacyVisible;
  final _StatRows rows = _StatRows();
  final List<Future<void>> reads = <Future<void>>[];
  void read<T>(
    _StatSource source,
    Future<T> Function() query,
    void Function(T value) put, {
    T? unless,
  }) {
    if (!sources.contains(source)) return;
    if (unless != null) {
      put(unless);
      return;
    }
    reads.add(query().then(put));
  }

  T? hidden<T>(T empty) => legacyVisible ? null : empty;

  final Future<List<EpubBookMeta>> epubs = !sources.contains(_StatSource.epubs)
      ? Future<List<EpubBookMeta>>.value(<EpubBookMeta>[])
      : db.getEpubBookMetas(matchingBookKey: mediaKey, orTitle: fallbackTitle);
  read(
    _StatSource.epubs,
    () => epubs,
    (List<EpubBookMeta> v) => rows.epubs = v,
  );
  read(
    _StatSource.reading,
    () => mediaKey == null
        ? db.getAllReadingStatistics(fromDateKey: fromDateKey)
        : _readingStatisticsForBook(db, epubs, mediaKey, fallbackTitle),
    (List<ReadingStatisticRow> v) => rows.reading = v,
    unless: hidden(<ReadingStatisticRow>[]),
  );
  read(
    _StatSource.watch,
    () => mediaKey == null
        ? db.getAllVideoWatchStatistics(fromDateKey: fromDateKey)
        : db.getVideoWatchStatisticsForMedia(
            bookUid: mediaKey,
            orTitle: fallbackTitle,
          ),
    (List<VideoWatchStatisticRow> v) => rows.watch = v,
    unless: hidden(<VideoWatchStatisticRow>[]),
  );
  read(
    _StatSource.readingHourly,
    () => db.getAllReadingHourlyLogs(fromDateKey: fromDateKey),
    (List<ReadingHourlyLogRow> v) => rows.readingHourly = v,
    unless: hidden(<ReadingHourlyLogRow>[]),
  );
  read(
    _StatSource.videoHourly,
    () => db.getAllVideoHourlyLogs(fromDateKey: fromDateKey),
    (List<VideoHourlyLogRow> v) => rows.videoHourly = v,
    unless: hidden(<VideoHourlyLogRow>[]),
  );
  read(
    _StatSource.gamePlay,
    () => db.getGalgameDailySecondsByGame(
      profileId: profile,
      fromDateKey: fromDateKey,
      includeManual: request.includeManual,
    ),
    (List<(String, String, int)> v) => rows.gameDaily = v,
  );
  // v113：已从库移除的游戏，其会话留着、名字在会话行的快照上。
  read(
    _StatSource.gamePlay,
    db.getGalgameSessionTitles,
    (Map<String, String> v) => rows.gameTitles = v,
  );
  // 最近游玩会话不随 activityLimit 门控：会话流（[StatFacts.sessions]）在统计页
  // 也要它——统计页传 0 只是不要活动流。
  read(
    _StatSource.gamePlay,
    () => db.getRecentGalgameSessions(
      limit: gameSessionLimit,
      profileId: profile,
      includeManual: request.includeManual,
    ),
    (List<GalgameSessionRow> v) => rows.gameSessions = v,
  );
  read(
    _StatSource.gameNames,
    db.getAllGalgames,
    (List<GalgameRow> v) => rows.gameNames = <String, String>{
      for (final GalgameRow g in v) g.id: g.name,
    },
  );
  // legacy 活动行：v92 前的游戏 hook 字数只存在这里（chars-only game 行），派生只取
  // 它们的字数进日面（时长真相源是 galgame_sessions，取了就双计）。
  read(
    _StatSource.gameActivity,
    () => db.getRecentActivityEvents(
      limit: 1 << 31,
      eventTypes: const <String>[kActivityGame],
      fromDateKey: fromDateKey,
    ),
    (List<ActivityEventRow> v) => rows.gameActivity = v,
    unless: hidden(<ActivityEventRow>[]),
  );
  read(
    _StatSource.activityRows,
    () => db.getRecentActivityEvents(limit: request.activityLimit),
    // v105：legacy 学习行只给归属 Profile；`added` 等库事件不分 Profile。
    (List<ActivityEventRow> v) => rows.activityRows = <ActivityEventRow>[
      for (final ActivityEventRow e in v)
        if (legacyVisible || !kLegacyStudyActivityTypes.contains(e.eventType))
          e,
    ],
  );
  // 计数面。收藏句不读正文（v166 起是表；之前是偏好里的整段 JSON，每次在主 isolate
  // 解码，大库 27.6 ms）。
  read(
    _StatSource.mining,
    db.getAllMiningStatistics,
    (List<MiningStatisticRow> v) => rows.mining = v,
  );
  read(
    _StatSource.lookupCounters,
    () => mediaKey == null
        ? db.getAllLookupMiningCounters()
        : db.getLookupMiningCountersForBook(
            bookKey: mediaKey,
            orTitle: fallbackTitle,
          ),
    (List<LookupMiningCounterRow> v) => rows.lookupCounters = v,
  );
  read(
    _StatSource.favoriteWords,
    db.getAllFavoriteWords,
    (List<FavoriteWordRow> v) => rows.favoriteWords = v,
  );
  read(
    _StatSource.favoriteSentences,
    db.getFavoriteSentenceStatRows,
    (List<FavoriteSentenceStatRow> v) => rows.favoriteSentences = v,
  );
  await Future.wait<void>(reads);
  return rows;
}

/// 查词两处来源相加（v178，拍板台 4KOWK3c2mn）：按天计数表 + 段内查词
/// （[segmentLookups]，同形行）。两处互斥写入，不双计。
StatCounterFacts _counterFacts(
  _StatRows rows,
  List<LookupMiningCounterRow> segmentLookups,
) => StatCounterFacts(
  mining: rows.mining ?? const <MiningStatisticRow>[],
  lookupCounters: <LookupMiningCounterRow>[
    ...?rows.lookupCounters,
    ...segmentLookups,
  ],
  favoriteWords: rows.favoriteWords ?? const <FavoriteWordRow>[],
  favoriteSentences:
      rows.favoriteSentences ?? const <FavoriteSentenceStatRow>[],
);

StatFacts _assembleStatFacts(
  StatDerived derived,
  _StatRows rows, {
  required StatCounterFacts counters,
  required String? derivedOnIsolate,
}) => StatFacts(
  daily: derived.daily,
  hourly: derived.hourly,
  sessions: derived.sessions,
  activityRows: derived.activityRows,
  dayTotals: derived.dayTotals,
  bookDayTotals: derived.bookDayTotals,
  epubRows: rows.epubs ?? const <EpubBookMeta>[],
  counters: counters,
  derivedOnIsolate: derivedOnIsolate,
);

/// 只读一小撮行的请求（单媒体、某日之后）：读一遍、派生一遍、不留状态。
Future<StatFacts> _loadStatFactsOnce(
  FushiDatabase db,
  _StatLoad request,
) async {
  final StatFactsScope scope = request.scope;
  final Future<_StatRows> rowsF = _readStatSources(
    db,
    request,
    request.sources,
    gameSessionLimit: _skeletonLimitOf(request),
  );
  final Future<List<StudySegmentRow>> segmentsF = db.getStudySegments(
    fromDateKey: scope.fromDateKey,
    profileId: request.profile,
    mediaKind: scope.mediaKind,
    mediaKey: scope.mediaKey,
    orTitle: scope._fallbackTitle,
    includeManual: request.includeManual,
  );
  // 段内查词不随 [StatFactsScope.fromDateKey] 收窄（计数面不分统计日），所以不从上面那批段
  // 派生，另查一次。
  final Future<List<LookupMiningCounterRow>> lookupsF = request.includeCounters
      ? db.getStudySegmentLookupCounters(
          profileId: request.profile,
          mediaKey: scope.mediaKey,
        )
      : Future<List<LookupMiningCounterRow>>.value(<LookupMiningCounterRow>[]);
  await Future.wait<Object?>(<Future<Object?>>[rowsF, segmentsF, lookupsF]);
  final _StatRows rows = await rowsF;
  final StatChanges changes = StatChanges();
  rows.pack(changes);
  changes.upsertSegments(await segmentsF);
  final List<ActivityEventRow> activity =
      rows.activityRows ?? const <ActivityEventRow>[];
  return _assembleStatFacts(
    deriveStatFacts(
      changes,
      StatViewRequest(
        activityLimit: request.activityLimit,
        skeletonLimit: _skeletonLimitOf(request),
        reviews: request.reviews,
        legacyActivityAt: _timesOf(activity),
      ),
      legacyActivity: activity,
    ),
    rows,
    counters: request.includeCounters
        ? _counterFacts(rows, await lookupsF)
        : StatCounterFacts.empty,
    derivedOnIsolate: Isolate.current.debugName,
  );
}

List<int> _timesOf(List<ActivityEventRow> rows) => <int>[
  for (final ActivityEventRow e in rows) e.timestampMs,
];

/// 单书范围下的 legacy 逐日阅读行。legacy 行只有 title，身份靠「库内唯一同名书」
/// 反查，所以能归到 [bookKey] 名下的行只可能是：title = 这本书的库内标题（唯一时
/// 反查到它），或 title = [fallbackTitle]（同名歧义 / 查不到时按标题回退）。两种
/// 标题各走一次 (title, dateKey) 唯一键前缀；最终归属仍由 [statFactBelongsToBook] 判。
Future<List<ReadingStatisticRow>> _readingStatisticsForBook(
  FushiDatabase db,
  Future<List<EpubBookMeta>> epubRowsF,
  String bookKey,
  String? fallbackTitle,
) async {
  final Set<String> titles = <String>{
    if (fallbackTitle != null) fallbackTitle,
    for (final EpubBookMeta m in await epubRowsF)
      if (m.bookKey == bookKey && m.title.isNotEmpty) m.title,
  };
  final List<List<ReadingStatisticRow>> perTitle =
      await Future.wait<List<ReadingStatisticRow>>(
        <Future<List<ReadingStatisticRow>>>[
          for (final String t in titles) db.getReadingStatisticsForTitle(t),
        ],
      );
  return <ReadingStatisticRow>[
    for (final List<ReadingStatisticRow> rows in perTitle) ...rows,
  ];
}

/// 一次「把常驻状态补到最新再取快照」的活（可跨 isolate 发送）。
final class _ResidentJob {
  const _ResidentJob({
    required this.address,
    required this.request,
    required this.sources,
    required this.segmentUids,
    required this.view,
  });

  /// 现有状态的地址；null = 从零建一份（整份读段）。
  final int? address;
  final _StatLoad request;

  /// 要重读的来源。
  final Set<_StatSource> sources;

  /// 变过的段（[address] 非 null 时）。
  final Set<String> segmentUids;

  /// 取哪份快照；活动流 legacy 行这次要重读时，时刻由 [_runResidentJob] 填。
  final StatViewRequest view;
}

final class _ResidentResult {
  const _ResidentResult({
    required this.address,
    required this.delta,
    required this.rows,
    required this.isolate,
  });

  final int address;
  final StatViewDelta delta;
  final _StatRows rows;
  final String? isolate;
}

Future<_ResidentResult> _runResidentJob(
  FushiDatabase db,
  _ResidentJob job,
) async {
  final int profile = job.request.profile;
  final int? address = job.address;
  final Future<_StatRows> rowsF = _readStatSources(
    db,
    job.request,
    job.sources,
    // 骨架条数随请求不同，状态里装全部。
    gameSessionLimit: 1 << 31,
  );
  final Future<List<StudySegmentRow>> segmentsF = address == null
      ? db.getStudySegments(
          profileId: profile,
          includeManual: job.request.includeManual,
        )
      : db.getStudySegmentsByUids(job.segmentUids);
  await Future.wait<Object?>(<Future<Object?>>[rowsF, segmentsF]);
  final _StatRows rows = await rowsF;
  final List<StudySegmentRow> segments = <StudySegmentRow>[
    for (final StudySegmentRow s in await segmentsF)
      if (s.profileId == profile &&
          (job.request.includeManual ||
              StudyEntryOrigin.of(s.deviceId) != StudyEntryOrigin.manual))
        s,
  ];
  final StatChanges changes = StatChanges();
  rows.pack(changes);
  if (address != null) {
    // 查不到的 = 删了，改到别的 Profile 去了，或成了这份状态不收的手动补记。
    changes.removeSegments(
      job.segmentUids.difference(<String>{
        for (final StudySegmentRow s in segments) s.uid,
      }),
    );
  }
  changes.upsertSegments(segments);
  final FfcStatState state = address == null
      ? openStatState()
      : FfcStatState.borrow(address);
  try {
    state.apply(changes.packed);
    final List<ActivityEventRow>? activity = rows.activityRows;
    final StatViewDelta delta = StatViewDelta.read(
      state,
      activity == null
          ? job.view
          : job.view.withLegacyActivity(_timesOf(activity)),
    );
    return _ResidentResult(
      address: state.release(),
      delta: delta,
      rows: rows.kept,
      isolate: Isolate.current.debugName,
    );
  } finally {
    state.close(); // 已 release 的是 no-op。
  }
}

typedef _ViewKey = ({String? mediaKind, int activityLimit, bool counters});

/// 一个（库, [_ResidentKey]）的常驻派生状态：Rust 持有事实表与派生，这里只记「装到哪了」与每种请求
/// 手里的上一份快照（下一份与它共用没变的行对象）。
///
/// **补到最新靠什么知道**：来源表按修订号（变了整份重读，都是小表），段按行日志
/// （[FushiDatabase.readRowChanges]，只重读变过的行）。下面几种说不清变了哪些，整份重建：
/// 别的连接 / 进程提交过（只有 `data_version`）、本库连接重开、变更多到挤出行日志、上次读到的
/// 是后来回滚掉的事务。任何一步抛错也丢掉状态，下一次重建。
final class _ResidentStats {
  _ResidentStats(this._service);

  /// 一次最多补这么多段还留在调用方 isolate（读几十行 + 不到 1 ms 的派生）；再多、或要重读
  /// 来源表、或从零重建，都去后台 isolate。
  static const int _inlineSegments = 64;

  final StatFactsService _service;
  FushiDatabase get _db => _service._db;

  FfcStatState? _state;
  int _epoch = 0;
  int _dataVersion = 0;
  int _segmentsRevision = 0;
  RowJournalMark? _segmentsMark;

  /// 来源装进来时那张表的修订号。
  final Map<_StatSource, int> _loaded = <_StatSource, int>{};

  /// 留在 Dart 的来源行（书表投影、计数面）。
  _StatRows _rows = _StatRows();

  /// 活动流的 legacy 行：条数 → （修订号, 行）。
  final Map<int, (int, List<ActivityEventRow>)> _activity =
      <int, (int, List<ActivityEventRow>)>{};

  /// 每种请求手里的上一份快照（最近使用的排在末尾）。
  final Map<_ViewKey, StatDerived> _held = <_ViewKey, StatDerived>{};

  Future<void> _tail = Future<void>.value();

  /// 状态只许一个一个用（后台 isolate 借用期间调用方不能碰）。
  Future<T> _exclusive<T>(Future<T> Function() body) {
    final Future<T> run = _tail.then((_) => body());
    _tail = run.then<void>((T _) {}, onError: (Object _) {});
    return run;
  }

  /// 立即还掉原生内存（在途的活干完之后）。
  Future<void> dispose() => _exclusive(() async => _reset());

  void _reset() {
    _state?.close();
    _state = null;
    _segmentsMark = null;
    _loaded.clear();
    _rows = _StatRows();
    _activity.clear();
    _held.clear();
  }

  /// [revisions] 是发出读取之前取的修订号。
  Future<StatFacts> load(_StatLoad request, TableRevisions revisions) =>
      _exclusive(() async {
        try {
          return await _load(request, revisions);
        } catch (_) {
          _reset();
          rethrow;
        }
      });

  Future<StatFacts> _load(_StatLoad request, TableRevisions revisions) async {
    if (revisions.epoch != _epoch || revisions.dataVersion != _dataVersion) {
      _reset();
    }
    // 先问日志再读行：读取期间的写入下一次还会被点名，重读一遍同样的行无害。
    final int segmentsRevision = revisions.byTable[kStatFactTables.segments]!;
    RowJournalMark? mark = _segmentsMark;
    Set<String> changed = const <String>{};
    if (mark == null || segmentsRevision != _segmentsRevision) {
      final RowChanges changes = await _db.readRowChanges(
        kStatFactTables.segments,
        since: mark,
      );
      final Set<String>? keys = changes.keys;
      if (keys == null) _reset();
      changed = keys ?? const <String>{};
      mark = changes.mark;
    }

    final int limit = request.activityLimit;
    int revisionOf(_StatSource s) => revisions.byTable[s.table]!;
    final int activityRevision = revisionOf(_StatSource.activityRows);
    final Set<_StatSource> sources = request.sources
        .where(
          (_StatSource s) => s == _StatSource.activityRows
              ? _activity[limit]?.$1 != activityRevision
              : _loaded[s] != revisionOf(s),
        )
        .toSet();
    final _ViewKey key = (
      mediaKind: request.scope.mediaKind,
      activityLimit: limit,
      counters: request.includeCounters,
    );
    final StatDerived? held = _held.remove(key);
    final FfcStatState? state = _state;
    final _ResidentJob job = _ResidentJob(
      address: state?.address,
      request: request,
      sources: sources,
      segmentUids: changed,
      view: StatViewRequest(
        mediaKind: request.scope.mediaKind,
        activityLimit: limit,
        skeletonLimit: _skeletonLimitOf(request),
        lookups: request.includeCounters,
        base: held?.generation ?? -1,
        reviews: request.reviews,
        legacyToken: activityRevision,
        legacyActivityAt: _timesOf(
          _activity[limit]?.$2 ?? const <ActivityEventRow>[],
        ),
      ),
    );
    final bool inline =
        debugStatFactsInline ||
        (state != null && sources.isEmpty && changed.length <= _inlineSegments);
    final _ResidentResult result = inline
        ? await _runResidentJob(_db, job)
        : await _runInBackground(
            await _db.backgroundConnection(),
            job,
            _runResidentJob,
          );
    if (state == null) {
      _state = FfcStatState.adopt(result.address);
      _service.residentRebuilds++;
    } else {
      _service.residentSegmentReads += changed.length;
    }

    _epoch = revisions.epoch;
    _dataVersion = revisions.dataVersion;
    _segmentsRevision = segmentsRevision;
    _segmentsMark = mark;
    _rows.adopt(result.rows);
    for (final _StatSource s in sources) {
      if (s != _StatSource.activityRows) _loaded[s] = revisionOf(s);
    }
    final List<ActivityEventRow>? activityRows = result.rows.activityRows;
    if (activityRows != null) {
      _activity[limit] = (activityRevision, activityRows);
    }
    final StatDerived derived = result.delta.applyTo(
      held,
      legacyActivity: _activity[limit]?.$2 ?? const <ActivityEventRow>[],
    );
    _held[key] = derived;
    if (_held.length > StatFactsService.maxEntries) {
      final _ViewKey oldest = _held.keys.first;
      _held.remove(oldest);
      _activity.remove(oldest.activityLimit);
    }
    return _assembleStatFacts(
      derived,
      request.scope.covers(kActivityMediaBook) ? _rows : _StatRows(),
      counters: request.includeCounters
          ? _counterFacts(_rows, derived.segmentLookups)
          : StatCounterFacts.empty,
      derivedOnIsolate: result.isolate,
    );
  }
}

/// 起一次性后台 isolate 接上同一个库跑 [work]。闭包只捕获本函数的参数（都可发送），
/// 不碰调用方的库对象。
Future<R> _runInBackground<A, R>(
  FushiSharedConnection connection,
  A argument,
  Future<R> Function(FushiDatabase db, A argument) work,
) => runIsolateWithRoots<R>(() async {
  final FushiDatabase db = await connection.open();
  try {
    return await work(db, argument);
  } finally {
    await db.close();
  }
}, debugName: kStatFactsIsolateDebugName);
