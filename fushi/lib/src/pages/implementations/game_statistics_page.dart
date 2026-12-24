import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/media/privacy/visible_stat_facts.dart';
import 'package:fushi/src/prefs/pref_providers.dart'
    show activeStatCalendarProvider;
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/pages/base_page.dart';
import 'package:fushi/src/media/display_title.dart';
import 'package:fushi/src/mining/galgame_library.dart';
import 'package:fushi/src/media/media_cover_source.dart';
import 'package:fushi/src/mining/galgame_repository.dart';
import 'package:fushi/src/pages/implementations/galgame_detail_page.dart';
import 'package:fushi/src/pages/implementations/stat_delete_confirm_dialog.dart';
import 'package:fushi/src/pages/implementations/stat_charts.dart';
import 'package:fushi/src/pages/implementations/stat_dashboard.dart';
import 'package:fushi/src/pages/implementations/stat_period_detail_sheet.dart';
import 'package:fushi/src/pages/implementations/stat_range_bar.dart';
import 'package:fushi/src/pages/implementations/stat_session_list.dart';
import 'package:fushi/src/pages/implementations/stat_manual_entry_dialog.dart';
import 'package:fushi/src/pages/implementations/stat_shared.dart';
import 'package:fushi_engine/stats/stat_facts.dart';
import 'package:fushi/src/stats/stat_range.dart';
import 'package:fushi/src/stats/stat_window.dart';
import 'package:fushi/src/utils/cover_image.dart';
import 'package:fushi_engine/stats/study_sessions.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_core/fushi_core.dart';

/// 全游戏统计页。
///
/// 阅读、视频、游戏各自拥有独立统计页；本页的时长与次数只从
/// `galgame_sessions` 事实表 GROUP BY 得出，活动时间线不参与统计。
class GameStatisticsPage extends BasePage {
  const GameStatisticsPage({
    super.key,
    this.embedded = false,
    this.rangeSelection,
  });

  /// true = 作为统计中心的一个 tab 嵌入（不套 FushiPageScaffold，动作行内联）。
  final bool embedded;

  /// 统计中心共享的范围选择；null（独立页）时本页自持一份。
  final ValueNotifier<StatRangeSelection>? rangeSelection;

  @override
  BasePageState<GameStatisticsPage> createState() => _GameStatisticsPageState();
}

class _GameStatisticsPageState extends BasePageState<GameStatisticsPage>
    with MediaVisibilityDependent<GameStatisticsPage> {
  @override
  AppModelScope get appModelScope => AppModelScope.handleOnly;

  /// 解锁 / 重新上锁 / 上锁标记变了：重读（上锁作品不进统计，[MediaVisibility]）。
  @override
  void onMediaVisibilityChanged() => unawaited(_load());

  bool _loading = true;
  String? _error;

  /// **本轮加载时**的统计窗口：日历 / 范围卡与时段卡谓词同一个
  /// （BUG-2219）；跨午夜由 [_midnightReload] 整页重聚合。
  late StatWindow _window = StatWindow(
    DateTime.now(),
    ref.read(activeStatCalendarProvider),
  );
  Timer? _midnightReload;

  /// 游戏域日面事实行（loadStatFacts 的 dailyGames 切片：galgame_sessions 时长
  /// 段 + legacy hook 字数行）：时段明细 sheet 的数据源（阶段 1——本页此前只按
  /// 天总量聚合，出不了 per-game 明细）。
  List<StatFact> _gameFacts = <StatFact>[];

  /// 游戏域会话流（`StatFacts.sessions` 的游戏切片：galgame_sessions 骨架 + 吸收的
  /// hook 字数段，按结束时刻倒序）。
  List<StudySession> _sessions = <StudySession>[];

  /// 库内游戏（明细行显示名 + 点击进详情用）。
  List<GalgameEntry> _games = <GalgameEntry>[];

  /// 合集归属（'game|<id>' → 主合集，与书架/统计页同源）。
  Map<String, int> _primaryCollectionByEntry = <String, int>{};
  Map<int, String> _collectionNamesById = <int, String>{};

  GalgameRepository get _repo => appModelNoUpdate.galgameRepo;

  /// 范围选择：统计中心传进来的共享那份，或独立页自持的一份。
  late final ValueNotifier<StatRangeSelection> _rangeSelection =
      widget.rangeSelection ??
      ValueNotifier<StatRangeSelection>(const StatRangeSelection());

  /// 游戏域逐日合计（范围图表 / 所选范围卡 / 学习日历共用）。
  Map<String, StatDayData> _byDay = <String, StatDayData>{};

  /// 游戏域计数面事件（查词 / 制卡 / 收藏词 / 收藏句），所选范围卡按范围求和。
  /// galgame 会话里的查词与制卡以前全被记成 book 来源，写入面分流补上 `game`
  /// 来源之后（`lookup/overlay_stat_source.dart`）才有；历史数据不回填。
  List<(String, int)> _lookupEvents = const <(String, int)>[];
  List<(String, int)> _minedEvents = const <(String, int)>[];
  List<(String, int)> _favoritedEvents = const <(String, int)>[];
  List<(String, int)> _favoritedSentenceEvents = const <(String, int)>[];

  /// 当前范围：共享选择 × 本轮今日 × 游戏域最早有数据的一天。
  StatRange get _range => StatRange.resolve(
    _rangeSelection.value,
    todayKey: _window.todayKey,
    calendar: _window.calendar,
    earliestKey: earliestStatDateKey(_byDay.keys),
  );

  @override
  void initState() {
    super.initState();
    // 激活配置的统计历法变了（统计设置里改日界 / 周起始日、开复习补写默认 4 点）：
    // 窗口与聚合按新历法整页重来，不停在加载时的历法上。
    ref.listenManual<StatCalendar>(activeStatCalendarProvider, (
      StatCalendar? previous,
      StatCalendar next,
    ) {
      if (previous != next && mounted) unawaited(_load());
    });
    listenTo(_rangeSelection, _onRangeChanged);
    schedulePostFrame((_) => _load());
  }

  @override
  void dispose() {
    _midnightReload?.cancel();
    if (widget.rangeSelection == null) _rangeSelection.dispose();
    super.dispose();
  }

  void _onRangeChanged() {
    if (mounted) setState(() {});
  }

  /// 所选范围内的按游戏排行：日面事实（galgame_sessions 时长 + hook 字数）按
  /// 身份分组求和，按时长倒序；库里还在的游戏带显示名 / 封面 / 次数。
  List<_RangeGame> _rangeGames() {
    final StatRange range = _range;
    final List<_RangeGame> rows = <_RangeGame>[];
    for (final StatIdentityGroup<StatFact> g in groupStatFactsByIdentity(
      _gameFacts.where((StatFact f) => range.contains(f.dateKey)),
    )) {
      final StatFact first = g.rows.first;
      final GalgameEntry? entry = findGalgameForActivity(
        _games,
        mediaKey: first.mediaKey,
        title: first.title,
      );
      final _RangeGame row = _RangeGame(
        entry: entry,
        title: displayTitleForGame(entry: entry, rawTitle: first.title),
      );
      for (final StatFact f in g.rows) {
        row.ms += f.ms;
        row.chars += f.chars;
      }
      if (row.ms > 0 || row.chars > 0) rows.add(row);
    }
    rows.sort((_RangeGame a, _RangeGame b) => b.ms.compareTo(a.ms));
    return rows;
  }

  /// 到下一个本地午夜整页重聚合（每次加载重新排一次；页面已卸载则不动）。
  void _armMidnightReload(DateTime now) {
    _midnightReload?.cancel();
    _midnightReload = Timer(_window.untilNextBoundary(now), () {
      if (mounted) unawaited(_load());
    });
  }

  /// 统计中心把三页塞进 TabBarView（无 keepAlive，离屏即 unmount），
  /// 「点开 tab → DB 还在查 → 切走」是一秒可复现的常规操作：首帧 postFrameCallback
  /// 与多次 await 之后的两处 setState 都必须过 mounted 门，否则 debug 断言
  /// `setState() called after dispose()`、release 打在已置空的 _element 上。
  Future<void> _load() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final List<GalgameEntry> games = await _repo.load();
      final FushiDatabase db = appModelNoUpdate.database;
      final DateTime now = DateTime.now();
      _window = StatWindow(now, ref.read(activeStatCalendarProvider));
      _armMidnightReload(now);
      // 时段明细要 per-game × per-day 事实行：统一事实面是唯一读取入口
      // （legacy hook 字数行 + galgame_sessions 段都在里面归一）。计数面与事实面
      // 同一次加载：总览的跨域数字必须恰好等于三个域 tab 之和，各页各查一遍就会
      // 在口径漂移时静默对不上。只读游戏域（书 / 视频的段与 legacy 表本页一行不
      // 用，与观看页同形）；计数面不收窄，「总览 = 各域之和」照旧成立。
      // 上锁作品（本次会话未解锁）的行不进任何数字与列表（唯一过滤入口）。
      final StatFacts facts = await loadVisibleStatFacts(
        db,
        visibility: () => mediaVisibility,
        activityLimit: 0,
        includeCounters: true,
        scope: const StatFactsScope.domain(kActivityMediaGame),
      );
      final StatCounterFacts counterFacts = facts.counters;
      _lookupEvents = counterFacts
          .lookupEvents(source: StatSourceKind.game)
          .toList();
      _minedEvents = counterFacts
          .minedEvents(source: StatSourceKind.game)
          .toList();
      _favoritedEvents = counterFacts
          .favoriteWordEvents(source: StatSourceKind.game)
          .toList();
      _favoritedSentenceEvents = counterFacts
          .favoriteSentenceEvents(_window.calendar, source: StatSourceKind.game)
          .toList();
      _gameFacts = facts.dailyGames.toList();
      _byDay = sumStatDaysByKey(_gameFacts);
      _sessions = facts.sessions.where((StudySession s) => s.isGame).toList();
      _games = games;
      _collectionNamesById = <int, String>{
        for (final MediaCollectionRow c in await db.getAllMediaCollections())
          c.id: c.name,
      };
      _primaryCollectionByEntry = await db.getPrimaryCollectionIdByEntry();
    } on PrefsNotLoadedError {
      // 偏好没装载是生命周期错误，不是「加载失败」：不当错误态展示、不吞（窗口的
      // 统计历法读自偏好）。
      rethrow;
    } catch (error, stack) {
      ErrorLogService.instance.log('GameStatisticsPage.load', error, stack);
      _error = error.toString();
    }
    if (mounted) setState(() => _loading = false);
  }

  /// 统计设置（范围条行尾 / 空数据态顶部）：清空本页这一域（2026-10-09 起目标 /
  /// 刷新 / 清空 / 重置时刻四颗页头按钮收进这里；目标改由首页每日目标卡进入）。
  StatTabSettings get _statSettings => StatTabSettings(
    onAddEntry: () => unawaited(_addManualEntry()),
    onClearAll: _confirmAndClearAll,
    enabled: !_loading,
  );

  Future<void> _addManualEntry() => addManualStudyEntry(
    context,
    db: appModelNoUpdate.database,
    visibility: mediaVisibility,
    mediaKind: kActivityMediaGame,
    onChanged: () async {
      if (mounted) await _load();
    },
  );

  @override
  Widget build(BuildContext context) {
    final Widget body = buildStatPageBody(
      loading: _loading,
      error: _error,
      loadingBuilder: () =>
          buildLoading(size: 25, color: theme.colorScheme.primary),
      errorBuilder: (String error) => buildError(error: error),
      contentBuilder: _buildContent,
    );
    if (widget.embedded) return buildEmbeddedStatTab(context, body);
    return FushiPageScaffold(
      masthead: true,
      title: t.game_statistics,
      body: body,
    );
  }

  /// 骨架与总览 / 阅读 / 观看 tab 同一套（2026-10 统计中心重设计，
  /// [StatDashboardBody]；2026-10-09 精简）：学习日历（含「过去一周」）→ 趋势栏
  /// （时间窗口分段 + 日期翻页 → 范围时长图 → 所选范围卡）→ 明细栏（最近沉浸 →
  /// 按游戏列表）。宽屏两栏，窄屏单栏。
  Widget _buildContent() {
    final Widget hero = buildStatRangeCalendarSection(
      context,
      byDay: _byDay,
      window: _window,
      onDaySelected: (String dateKey) => _rangeSelection.value =
          StatRangeSelection(mode: StatRangeMode.day, anchorKey: dateKey),
    );
    // counters 也算有数据（与视频页 review4-6 同一个坑）：只在游戏域查过词 /
    // 制过卡而还没玩满一次会话时，四个计数明明有数却显示空状态。
    // 有没有游玩只看事实面（与本页其余数字同一个已过可见性过滤的来源）。
    final bool empty =
        _gameFacts.isEmpty &&
        _sessions.isEmpty &&
        _lookupEvents.isEmpty &&
        _minedEvents.isEmpty &&
        _favoritedEvents.isEmpty &&
        _favoritedSentenceEvents.isEmpty;
    if (empty) {
      return StatDashboardBody(
        header: buildStatSettingsHeader(_statSettings),
        hero: hero,
        emptyState: StatDashboardEmpty(message: t.game_stat_no_sessions),
        tail: buildStatTailSliver(context),
      );
    }
    final List<_RangeGame> games = _rangeGames();
    return StatDashboardBody(
      hero: hero,
      tail: buildStatTailSliver(context),
      trend: _buildRangeSection(),
      details: <Widget>[
        buildStatSessionSection(
          context,
          readSessions: () => mounted && _error == null ? _sessions : null,
          titleOf: _sessionTitle,
          collectionOf: _sessionCollectionName,
          coverOf: _sessionCover,
          onDelete: _deleteSession,
          onEdit: _editSession,
          onClearAll: _clearSessions,
        ),
        Padding(
          padding: EdgeInsets.only(
            bottom: FushiDesignTokens.of(context).spacing.gap,
          ),
          child: StatSectionHeader(
            title: t.game_stat_by_game,
            subtitle: formatStatRange(_range),
          ),
        ),
      ],
      detailSlivers: <Widget>[
        SliverList(
          delegate: SliverChildBuilderDelegate(
            (BuildContext context, int index) => _buildGameRow(games[index]),
            childCount: games.length,
          ),
        ),
      ],
    );
  }

  /// 范围条「明细」→ 所选范围的时段明细 sheet（本页是游戏统计，明细只吃游戏域
  /// 切片 [_gameFacts]）。时段谓词就是范围条的 [StatRange.contains]（周 = 自然
  /// 周）。条目点击进游戏详情页（不静默拉起游戏，BUG-1111 同一约定）；已删游戏
  /// 点了没有目标页，原地不动。
  Future<void> _showRangeDetail(StatRange range) async {
    final FushiDatabase db = appModelNoUpdate.database;
    final bool deleted = await showStatPeriodDetailSheet(
      context,
      periodLabel: formatStatRange(range),
      contains: range.contains,
      facts: _gameFacts,
      resolvers: StatPeriodDetailResolvers(
        titleOf: (StatFact f) {
          final GalgameEntry? entry = findGalgameForActivity(
            _games,
            mediaKey: f.mediaKey,
            title: f.title,
          );
          final String name = displayTitleForGame(
            entry: entry,
            rawTitle: f.title,
          );
          return name.isEmpty ? f.mediaKey : name;
        },
        collectionOf: (StatFact f) => f.mediaKey.isEmpty
            ? null
            : statCollectionName(
                MediaKind.game.compositeKey(f.mediaKey),
                _primaryCollectionByEntry,
                _collectionNamesById,
              ),
        onEntryTap: (String mediaKind, String mediaKey) async {
          for (final GalgameEntry game in _games) {
            if (game.id == mediaKey) {
              await _openGame(game);
              return;
            }
          }
        },
        onEntryDelete: (StatPeriodEntryTarget t) =>
            deleteStatPeriodEntry(db, t),
      ),
    );
    if (deleted && mounted) await _load();
  }

  /// 范围区块：范围条（时间窗口分段 + 日期翻页）→ 范围时长图 → 所选范围卡
  /// （与总览 / 阅读 / 观看 tab 同序；学习日历在顶部）。
  List<Widget> _buildRangeSection() {
    final StatRange range = _range;
    int sessions = 0;
    for (final StudySession s in _sessions) {
      final String key = _window.calendar.dateKeyOf(
        DateTime.fromMillisecondsSinceEpoch(s.startAt),
      );
      if (range.contains(key)) sessions++;
    }
    return <Widget>[
      StatRangeBar(
        range: range,
        onChanged: (StatRangeSelection s) => _rangeSelection.value = s,
        trailing: StatRangeActions(
          settings: _statSettings,
          onOpenDetail: () => unawaited(_showRangeDetail(range)),
        ),
      ),
      buildStatRangeChartSection(context, range, _byDay),
      buildStatRangeSummary(
        context,
        range,
        _byDay,
        extraLines: <StatSummaryLine>[
          StatSummaryLine(label: t.game_stat_sessions, value: '$sessions'),
          ...buildStatRangeCounterLines(
            range,
            lookups: _lookupEvents,
            mined: _minedEvents,
            favorited: _favoritedEvents,
            favoritedSentences: _favoritedSentenceEvents,
          ),
        ],
      ),
    ];
  }

  /// 「按游戏」一行：三域共用的 [buildStatMediaRow]（本行就是它的原型）。右侧
  /// 时长 = 所选范围内的游玩时长；次数 / 最近游玩是游戏库的累计信息。已删游戏只
  /// 剩历史统计，没有封面也点不进详情。
  Widget _buildGameRow(_RangeGame row) {
    final GalgameEntry? game = row.entry;
    final String lastPlayed = game == null || game.lastPlayedMs <= 0
        ? '-'
        : _window.calendar.dateKeyOf(
            DateTime.fromMillisecondsSinceEpoch(game.lastPlayedMs),
          );
    return buildStatMediaRow(
      context,
      icon: Icons.sports_esports_outlined,
      source: StatSourceKind.game,
      cover: resolveMediaCoverImage(
        kind: MediaKind.game,
        localPath: game?.coverPath,
        decodeWidth: kActivityCoverDecodePixelWidth,
      ),
      title: row.title,
      meta: row.chars > 0
          ? '${formatStatChars(row.chars)} · '
                '${t.game_stat_last_played}: $lastPlayed'
          : '${t.game_stat_last_played}: $lastPlayed',
      meta2: game == null
          ? null
          : '${t.game_stat_sessions}: ${game.sessionCount}',
      trailing: formatStatTime(row.ms),
      onTap: game == null ? null : () => unawaited(_openGame(game)),
    );
  }

  Future<void> _openGame(GalgameEntry game) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) =>
            GalgameDetailPage(gameId: game.id, initialTab: 0),
      ),
    );
    if (mounted) await _load();
  }

  /// 会话行展示名：库内显示名优先（与时段明细同判据），游戏已删则退回段 title 快照。
  String _sessionTitle(StudySession s) {
    final GalgameEntry? entry = findGalgameForActivity(
      _games,
      mediaKey: s.mediaKey,
      title: s.title,
    );
    return displayTitleForGame(entry: entry, rawTitle: s.title);
  }

  /// 会话行封面：与 [_sessionTitle] 同一次库内查找（游戏已删则无封面画占位），
  /// 与「按游戏」行同一条游戏封面解析链。
  ImageProvider? _sessionCover(StudySession s) => resolveMediaCoverImage(
    kind: MediaKind.game,
    localPath: findGalgameForActivity(
      _games,
      mediaKey: s.mediaKey,
      title: s.title,
    )?.coverPath,
    decodeWidth: kActivityCoverDecodePixelWidth,
  );

  /// 会话行的所属合集名（BUG-2417：同一系列的分作单看名字认不出属于哪套）。
  /// 'game|<galgames.id>' 键契约，与时段明细 sheet 的 collectionOf 同一映射。
  String? _sessionCollectionName(StudySession s) => s.mediaKey.isEmpty
      ? null
      : statCollectionName(
          MediaKind.game.compositeKey(s.mediaKey),
          _primaryCollectionByEntry,
          _collectionNamesById,
        );

  /// 删一次会话：galgame_sessions 骨架行硬删 + 吸收的字数段写零（同一事务），再重聚合。
  Future<void> _deleteSession(StudySession s) async {
    await deleteStudySession(appModelNoUpdate.database, s);
    if (mounted) await _load();
  }

  /// 改一次会话（日期 / 字数）：走会话编辑的唯一入口（先在 StudyClock 上退役 uid
  /// 再写库），再整页重聚合。游戏会话另有两处特例（骨架行跟着平移；纯时长会话改
  /// 字数会新建一条 chars-only 段），都在 [applyStudySessionEdit] 里。
  Future<void> _editSession(StudySession s, StudySessionEdit edit) async {
    await applyStudySessionEdit(appModelNoUpdate.database, s, edit);
    if (mounted) await _load();
  }

  /// 清除这一批会话记录（防呆确认已在按钮里做掉）：只清会话事实，游戏库、收藏 /
  /// 制卡历史 / 查词计数一个都不动（与逐条删同一边界）。
  Future<void> _clearSessions(List<StudySession> batch) async {
    await deleteStudySessions(appModelNoUpdate.database, batch);
    if (mounted) await _load();
  }

  /// 只清游戏统计事实 `galgame_sessions`。游戏库与 `activity_events` 时间线必须保留。
  Future<void> _confirmAndClearAll() async {
    final bool confirmed = await confirmClearAllStatistics(
      context,
      t.stat_clear_all_game_message,
    );
    if (!confirmed || !mounted) return;
    await appModelNoUpdate.database.clearAllGalgameStatistics();
    if (!mounted) return;
    await _load();
  }
}

/// 「按游戏」排行的一行：所选范围内的时长 / 字数 + 库内条目（已删游戏为 null）。
class _RangeGame {
  _RangeGame({required this.entry, required this.title});

  final GalgameEntry? entry;
  final String title;
  int ms = 0;
  int chars = 0;
}
