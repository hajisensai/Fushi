import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:meta/meta.dart';
import 'package:fushi_core/fushi_core.dart';

/// 单个 tick 允许的最大连续窗口。学习时长由 [StudyClock] 的 60s 定时器驱动，正常窗口
/// ≈ 60s。超过此上限说明定时器跨越了**非连续前台窗口**（app 后台挂起 / 系统睡眠 /
/// 熄屏 / 长 GC 停顿致定时器被冻结后一次性补发），该段用户是否真在学习未知，整窗丢弃。
///
/// 阅读侧此前缺失，导致整夜后台挂起被一次性计入阅读时长（BUG-892）；视频侧的
/// `kMaxWatchGap` 与本常量同值同义，v92 起统一只剩这一个。
const Duration kMaxReadingGap = Duration(seconds: 120);

/// 视频 cue 字数的停留门（BUG-1763）：cue 要真实播放停留这么久才算「看过」其字幕字数。
///
/// 阅读三域（EPUB / 漫画 / PDF）**不用**停留门：2026-09-06 裁定「读过」= 翻走即计 +
/// 会话覆盖并集（`fushi/lib/src/stats/read_unit_ledger.dart`，对齐 Hoshi Reader），
/// 离开一个单元那一刻把其中未覆盖的部分全额计入，没有停留门、没有速率封顶（旧的
/// EPUB 字数水位 + 速度封顶、漫画到达停留 1.5s 都已拆除）。本常量因此只剩视频 cue
/// 一个消费者（`kCueDwellMs`）；仍保留为具名常量而不是回落成字面量。
///
/// 用毫秒 int 而不是 Duration：`Duration.inMilliseconds` 是 getter、不能 const 求值，
/// 而消费端两侧一个要 int、一个要 Duration，只有 int 能让两边都真正引用同一个数
/// （`Duration(milliseconds: kArrivalDwellMs)` 仍是 const）。
const int kArrivalDwellMs = 1500;

/// 阅读空闲门默认值：这么久没有任何输入（翻页 / 滚动 / 听书播放态的 cue 推进）就
/// 视为没在读，之后的 tick 不入账。查词**不**喂门（BUG-2212：它走词典弹窗，不经
/// [StudyClock.touch]）。用户可在设置里改（偏好键见 [kStudyIdleTimeoutPrefKey]）。
/// 只对阅读面生效；视频面以播放态为准（切走仍在播就照常计时，用户拍板）。
const Duration kDefaultReadingIdleTimeout = Duration(minutes: 10);

/// 阅读空闲门的偏好键（分钟，int 字符串；缺省 = [kDefaultReadingIdleTimeout]）。
const String kStudyIdleTimeoutPrefKey = 'stats_reading_idle_timeout_minutes';

/// 纯谓词：[start]..[now] 是否是一次正常的连续窗口。
///
/// 过滤异常大间隔（见 [kMaxReadingGap]）：返回 false 时调用方应整窗丢弃、不累加时长，
/// 避免把后台挂起 / 熄屏 / 睡眠时长凭空计入。同时保证 [splitReadingTime] 永远只看到
/// ≤ [kMaxReadingGap] 的输入——单次至多跨一个小时/天边界，其单边界拆桶假设始终成立。
bool isContinuousReadingGap(DateTime start, DateTime now) {
  final Duration d = now.difference(start);
  return d > Duration.zero && d <= kMaxReadingGap;
}

// BUG-6880：按落库时间戳的毫秒边界相减。逐窗截断 Duration 会在每次滚动、
// 查词和整点拆桶时丢掉零头。同一个边界在前后两窗必须是同一个整数；
// 空闲和断档的判定仍用原始时间。
int _wallClockMs(DateTime start, DateTime end) =>
    end.millisecondsSinceEpoch - start.millisecondsSinceEpoch;

/// 把 [start]..[now] 的时长按小时/天边界拆成 (dateKey, hour, ms) 桶。
///
/// 抽成纯函数便于单测。调用方须先用 [isContinuousReadingGap] 门控，保证输入
/// ≤ [kMaxReadingGap]（单次至多跨一个边界，单边界拆桶假设成立）。
/// dateKey 按 [calendar]（写入那份配置的统计历法）派生。
List<(String, int, int)> splitReadingTime(
  DateTime start,
  DateTime now,
  StatCalendar calendar,
) {
  final int elapsed = _wallClockMs(start, now);
  if (elapsed <= 0) return const <(String, int, int)>[];
  if (start.hour != now.hour || start.day != now.day) {
    final DateTime boundary = hourBoundaryAfter(start);
    final int firstMs = _wallClockMs(start, boundary);
    final int secondMs = elapsed - firstMs;
    return <(String, int, int)>[
      if (firstMs > 0) (calendar.dateKeyOf(start), start.hour, firstMs),
      if (secondMs > 0) (calendar.dateKeyOf(now), now.hour, secondMs),
    ];
  }
  return <(String, int, int)>[(calendar.dateKeyOf(start), start.hour, elapsed)];
}

/// [t] 所在小时之后的第一个整点，与输入时钟同一时区。段边界 / 拆桶共用。
DateTime hourBoundaryAfter(DateTime t) => t.isUtc
    ? DateTime.utc(t.year, t.month, t.day, t.hour + 1)
    : DateTime(t.year, t.month, t.day, t.hour + 1);

/// 落库回调：v92 起所有学习时长 / 字数 / 页数只经 [FushiDatabase.upsertStudySegment]
/// 一个口进 `study_segments`；抽成 typedef 是给纯单测注入 fake。
typedef StudySegmentSink = Future<void> Function(StudySegmentsCompanion row);

/// 把一笔「没有任何人能 await 的写」交给进程退出的统一 await 点。
///
/// 唯一消费者是 [StudyClock.detach]：页面 `State.dispose()` 是同步的，在那里发起的
/// DB 事务没有 future 持有者，与随后的 `db.close()` 互等（widget 测试的 FakeAsync
/// 下 100% 挂死，生产退出路径是同一形状的竞态）。app 层传
/// `ExitFlushRegistry.instance.defer`；null = 直接丢弃，纯单测默认零 IO。
typedef DeferredStudyWrite = void Function(Future<void> Function() write);

/// [StudyClock] 的时长来源。
enum StudyAccrual {
  /// 墙钟窗口：每个 tick 把 `[上次 tick, now]` 整窗计入（经断档 / 活跃态 / 空闲三道
  /// 守卫）。阅读 / 漫画 / PDF / 视频面用——「页面开着、没被盖住、没空闲」就是在学
  /// （视频面 2026-11-07 起：暂停查词、回放重听都算，播放中由采集器喂空闲门）。
  wallClock,

  /// 显式记账：时长只由消费方经 [StudyClock.addActiveMs] 推入，tick 不再按墙钟计。
  /// 现只有 galgame hook 的字数时钟用（只 `addChars`、时长恒 0，游玩时长另记）。
  /// 视频面 BUG-2108 曾用它「只计首次覆盖片长」，2026-11-07 所有者改为按实际时间计。
  explicit,
}

/// 当前打开的段：内存里的**绝对值**累计器，每次 tick 原样写回同一 [uid]。
class _OpenSegment {
  _OpenSegment({
    required this.uid,
    required this.startAt,
    required this.dateKey,
    required this.hour,
  }) : endAt = startAt;

  final String uid;
  final DateTime startAt;
  final String dateKey;
  final int hour;
  DateTime endAt;
  int durationMs = 0;
  int chars = 0;
  int pages = 0;

  /// 本段里在这个媒体上的查词次数（v178，见 [StudyClock.addLookup]）。
  int lookups = 0;

  /// 有未落库的改动。写失败保持 true，下个 tick 用绝对值重写——重试不会翻倍。
  bool dirty = false;

  /// 至少排队过一次落库：库里可能已有这行。之后即便被 [StudyClock.retractChars] /
  /// [StudyClock.retractPages] 撤回到 0 字 0 页且不足 1s，也必须用绝对值重写成 0
  /// ——[StudyClock._worthWriting] 只是「没写过的抖动段不值一行」的门槛，对已在库里
  /// 的行不适用，否则库里会留着撤回前的旧值。
  bool persisted = false;
}

/// 本次会话（一个 [StudyClock] 实例从建到销毁）的累计读数，供页面**只读展示**
/// （阅读器底部状态行的「字/时 + 本次时长」）。
///
///  * [durationMs] / [chars]：已被守卫接受、记进段的累计，跨段（封段 / 小时边界）
///    不清零——段是落库粒度，会话是展示粒度。
///  * [active]：此刻是否在计时（时钟在跑且当前窗口按三道守卫此刻会被接受）。停表 /
///    空闲 / 断档时为 false，UI 据此画「暂停」态。
///
/// 这是 v92「页面不持有会话累计器」纪律的**唯一合规出口**：账仍只有 [StudyClock] 一本，
/// 页面只读它，不另起 `_sessionReadingMs` / `_sessionCharsRead` 那种会被重锚吃掉的副本。
typedef StudySessionTotals = ({int durationMs, int chars, bool active});

/// 学习时长 / 字数 / 页数的**唯一计时器**（v92 统计域重构）。
///
/// 取代 `ReadingTimeTracker`（阅读小时桶）+ `VideoWatchTracker` 的计时部分 + 各页面
/// 自己持有的 `_sessionReadingMs` / `_sessionCharsRead` 会话累计器：三处各算各的账正是
/// BUG-1052 / BUG-1107 那类「时长被重锚吃掉 / 字数与时长分叉」的形状。现在只有一个时钟、
/// 一个累计器（[_open]）、一种写法（绝对值 upsert）。
///
/// 段（segment）的生命周期：首个被接受的 tick 打开一段（新 uid）→ 每个 tick 把绝对值
/// 写回同一 uid → 遇到 [stop] / 小时边界 / 任一守卫拒绝 tick 就封段（丢引用），下一个
/// 被接受的 tick 开新段。重复 flush = 同 uid 同值 = no-op；两条并发 [stop]（dispose 与
/// 进程退出）第二条见 `_open == null` 直接返回——幂等在结构上成立，不靠标志位。
///
/// 三道守卫（任一拒绝即整窗丢弃 + 封段）：
///  * 断档：[isContinuousReadingGap]（BUG-892，睡眠 / 挂起后的补发 tick）；
///  * 活跃态：[isActive]（视频面传跨面入账仲裁的结论；不传 = 恒活跃，前台门由宿主的计时门承担——
///    切后台、被盖住、手动暂停都会 stop）；
///  * 空闲：[idleTimeout]（阅读 / 漫画 / 视频面 10 分钟无 [touch] 即不入账；视频播放中由采集器每秒 touch）。
///
/// 字数 / 页数经 [addChars] / [addPages] 记到当前打开段（没有就以 0 时长开一段），
/// 与时长同一行、同一 uid、同一次写；回翻经 [retractChars] / [retractPages] 从最新
/// 的段往前扣回（会话级夹 0）。
/// 已被用户删除的段 uid。
///
/// 删一次会话是把 `study_segments` 里那几行按 uid **写零**，但正在跑的 [StudyClock]
/// 内存里还持有同一个 uid 的开放段，而 [StudyClock._write] 是按 uid upsert **绝对值**
/// ——下一个 tick 就把整行原样写回去，用户看到「删了又回来」。
///
/// 这里是唯一的退役登记：写路径（含 [StudyClock.detach] 攒下、在退出汇合点才落地的
/// 那批）见到退役 uid 一律跳过。登记必须发生在删库**之前**，否则两者之间落下的一个
/// tick 仍会复活整行。
///
/// 只在本进程内有效（重启即空），这正好够用：库里那几行已经是零，重启后时钟不会再
/// 持有那些段。集合只在用户删会话时增长，量级是「被删会话的段数」。
final Set<String> _retiredStudySegmentUids = <String>{};

/// 声明这些段 uid 已被用户删除，任何在跑的 [StudyClock] 都不得再把它们写回库。
/// **先登记、后删库**——见 [_retiredStudySegmentUids]。
void retireStudySegmentUids(Iterable<String> uids) {
  _retiredStudySegmentUids.addAll(uids);
}

/// 测试用：清空退役登记（进程级全局，用例之间必须互不串味）。
void debugClearRetiredStudySegmentUids() {
  _retiredStudySegmentUids.clear();
}

/// 本进程里**正在计时**的时钟（[StudyClock.start] 登记、[StudyClock.stop] /
/// [StudyClock.detach] 摘除）。只给 [creditLookupToRunningStudyClock] 按媒体身份找
/// 「这次查词发生在哪一段里」用；停着的时钟不在这里（停表 = 不在学习）。
final Set<StudyClock> _runningStudyClocks = <StudyClock>{};

/// 把一次查词记进 [mediaKind] / [mediaKey] 这个媒体**正在计时**的时钟的当前段
/// （拍板台 4KOWK3c2mn 方案 b：查词与字数 / 时长同一小时粒度、同一行，编辑会话改
/// 日期时随段平移，删会话时随段写零，同步走段的 uid LWW）。
///
/// 返回 false = 本进程里这个媒体没有在跑的时钟（手动暂停 / 切后台 / 浮窗进程 /
/// 无书查词），调用方照旧记按天的 `lookup_mining_counters`。两处互斥，不双计。
/// [mediaKind] 与 `lookup_mining_counters.source_type` 同值域（book / video / game /
/// music），[mediaKey] 与计数表的 `book_key` 同一身份。
bool creditLookupToRunningStudyClock({
  required String mediaKind,
  required String mediaKey,
}) {
  if (mediaKey.isEmpty) return false;
  for (final StudyClock clock in _runningStudyClocks) {
    if (clock._mediaKind == mediaKind &&
        clock._mediaKey == mediaKey &&
        clock.isRunning) {
      clock.addLookup();
      return true;
    }
  }
  return false;
}

/// 测试用：清空在跑时钟登记（进程级全局，用例之间必须互不串味）。
@visibleForTesting
void debugClearRunningStudyClocks() {
  _runningStudyClocks.clear();
}

class StudyClock {
  StudyClock({
    required FushiDatabase database,
    required String mediaKind,
    required String mediaKey,
    required String title,
    String format = '',
    this.accrual = StudyAccrual.wallClock,
    this.isActive,
    this.idleTimeout,
    this.onTick,
    this.onWriteError,
    this.deferWrite,
    Duration tick = const Duration(seconds: 60),
    StudySegmentSink? sink,
    Future<String> Function()? deviceId,
    required StatCalendar Function() calendar,
    DateTime Function()? now,
    String Function()? uidFactory,
  }) : assert(
         accrual == StudyAccrual.wallClock ||
             (isActive == null && idleTimeout == null),
         '显式记账模式下活跃态 / 空闲门无意义：时长全由 addActiveMs 决定',
       ),
       _mediaKind = mediaKind,
       _mediaKey = mediaKey,
       _title = title,
       _format = format,
       _tick = tick,
       _sink = sink ?? database.upsertStudySegment,
       _deviceId = deviceId ?? database.getOrCreateStudyDeviceId,
       _now = now ?? DateTime.now,
       _calendar = calendar,
       _uidFactory = uidFactory ?? FushiDatabase.newStudySegmentUid;

  final String _mediaKind;
  final String _mediaKey;
  final String _title;
  final String _format;
  final Duration _tick;
  final StudySegmentSink _sink;
  final Future<String> Function() _deviceId;
  final DateTime Function() _now;

  /// 段 dateKey 的统计历法：每次派生现取（用户中途改日界，下一段即按新的），由装配方
  /// 接到激活配置的偏好（`PreferencesRepository.statCalendar`）——段盖的 `profile_id`
  /// 也是激活配置。
  final StatCalendar Function() _calendar;
  final String Function() _uidFactory;

  /// 时长来源（见 [StudyAccrual]）。
  final StudyAccrual accrual;

  /// 显式记账模式：本 tick 窗口内是否记过账（[addActiveMs]，或 [addChars] /
  /// [addPages] 的内容账）。没有 = 这一窗没看新内容（暂停 / 回放 / 拖动 / 停在一句
  /// 台词上），与墙钟模式「守卫拒绝整窗」同律：封段，下次记账开新段。
  bool _creditedSinceTick = false;

  /// 活跃态判据（每个 tick 问一次，仅墙钟模式）。null = 恒活跃。
  bool Function()? isActive;

  /// 空闲门：时长只计到「上次 [touch] + 它」为止，之后不入账。null = 不设。
  Duration? idleTimeout;

  /// 每个 tick（无论是否入账）后回调，给消费方挂周期性检查（视频完成判定）。
  void Function(DateTime now)? onTick;

  /// 落库失败回调（fail-open 之外的诊断出口）：本包不依赖 app 层的
  /// ErrorLogService，页面把它接上让 DB 写异常线上可查（BUG-911 纪律）。
  void Function(Object error, StackTrace stack)? onWriteError;

  /// [detach] 结算出来的最后一笔写的去处（见 [DeferredStudyWrite]）。
  final DeferredStudyWrite? deferWrite;

  /// 诊断流水出口（用户 2026-09-12：导出日志排查阅读速度异常）。app 层把它接到
  /// `StudyDiagLog`；本包不依赖 app，做成静态 sink 让五个装配点一处都不用改。
  /// null = 不记。每行前缀 `kind:key`，同一本书的事件可 grep 成一条线。
  static void Function(String line)? trace;

  /// 「用户还在」的出口（起表 / [touch]，含经 [addChars] / [addPages] 的隐式 touch），
  /// 参数是本钟的 mediaKind / mediaKey。app 层接到 Discord 动态的空闲判定
  /// （`PresenceHub.touchStudy`），让各阅读面不必另外上报活动。null = 不接。
  static void Function(String mediaKind, String mediaKey)? activitySink;

  void _noteActivity() => activitySink?.call(_mediaKind, _mediaKey);

  void _trace(String message) {
    final void Function(String line)? sink = trace;
    if (sink == null) return;
    sink('$_mediaKind:$_mediaKey $message');
  }

  /// 会话累计（见 [StudySessionTotals]）：封段不清。时长只增不减；字数会被
  /// [retractChars]（回翻）扣回，但不低于 0。
  int _sessionDurationMs = 0;
  int _sessionChars = 0;
  int _sessionPages = 0;

  Timer? _timer;
  DateTime? _tickStart;
  DateTime? _lastTouch;
  _OpenSegment? _open;
  String? _cachedDeviceId;

  /// 最近一次被封的段（[addLookup] 在空闲封段后把查词记回它）。只在本会话内有效，
  /// [stop] / [detach] 清掉——下次起表是新的学习，不往旧段上记。
  _OpenSegment? _lastSealed;

  /// 本会话开过的全部段（含已封的），按打开顺序。封段只丢 [_open] 引用，对象留在
  /// 这里给 [retractChars] / [retractPages] 从尾往前扣；封段时没有内容账的段摘掉
  /// （无可撤回，也让表不随空闲门反复封段无限长）。
  final List<_OpenSegment> _sessionSegments = <_OpenSegment>[];

  /// 写链：绝对值写按时间序串行落地，防止旧 tick 的写晚于新 tick 落地把值倒回去。
  Future<void> _writeChain = Future<void>.value();

  /// [detach] 期间：所有 [_enqueueWrite] 不立即发起事务，改为攒进 [_deferredSegments]。
  bool _deferring = false;

  /// [detach] 攒下的待写段（绝对值重写，顺序即入队序）。
  final List<_OpenSegment> _deferredSegments = <_OpenSegment>[];

  /// 计时中（已 [start] 且未 [stop]）。停表期间恒 false，后台时长永不入账。
  bool get isRunning => _timer != null;

  /// 本次会话已入账的页数（漫画 / PDF 统计侧栏的只读读数，口径同
  /// [StudySessionTotals.chars]：封段不清、回翻撤回扣减、不低于 0）。
  int get sessionPages => _sessionPages;

  /// 本次会话的实时累计（不改任何状态、不写库）。
  ///
  /// 已结算的累计 + 「上一次 tick 到现在」这段**尚未结算**的部分窗口——后者只在它此刻
  /// 会被守卫接受时才计入（墙钟模式；显式记账模式的时长已由 [addActiveMs] 即时推入，
  /// 无部分窗口）。这样 UI 每秒读一次得到的就是连续跳动的秒表，而不是 60s 一跳；
  /// 而当窗口最终被守卫拒绝（空闲 / 断档）时，UI 读数会与落库口径一致地回落。
  StudySessionTotals sessionTotals() {
    final DateTime? start = _tickStart;
    if (_timer == null || start == null) {
      return (
        durationMs: _sessionDurationMs,
        chars: _sessionChars,
        active: false,
      );
    }
    if (accrual == StudyAccrual.explicit) {
      return (
        durationMs: _sessionDurationMs,
        chars: _sessionChars,
        active: _creditedSinceTick,
      );
    }
    final DateTime now = _now();
    // 零长度窗口（刚 tick / 刚结算）不是断档：此刻是否在计时只看活跃态与空闲门。
    if (!now.isAfter(start)) {
      return (
        durationMs: _sessionDurationMs,
        chars: _sessionChars,
        active: (isActive?.call() ?? true) && !_isIdle(now),
      );
    }
    final DateTime? end = _creditableEnd(start, now);
    final int pending = end == null ? 0 : _wallClockMs(start, end);
    return (
      durationMs: _sessionDurationMs + (pending > 0 ? pending : 0),
      chars: _sessionChars,
      active: end != null && !end.isBefore(now),
    );
  }

  /// 当前打开段的 uid（测试 / 诊断）。
  @visibleForTesting
  String? get debugOpenUid => _open?.uid;

  /// 当前打开段的累计（测试 / 诊断）。
  @visibleForTesting
  ({int durationMs, int chars, int pages})? get debugOpenTotals {
    final _OpenSegment? s = _open;
    if (s == null) return null;
    return (durationMs: s.durationMs, chars: s.chars, pages: s.pages);
  }

  /// 起表。start 本身由用户动作触发（回前台 / 手动继续 / 关掉面板），就是一次
  /// 输入：空闲基准无条件重锚到 now（BUG-2211——旧 `_lastTouch ??= now` 只在首次
  /// 起表时置，挂机超时 → 切走 → 回前台后首个 tick 仍按陈旧基准被空闲门拒掉）。
  void start() {
    if (_timer != null) return;
    final DateTime now = _now();
    _tickStart = now;
    _lastTouch = now;
    _timer = Timer.periodic(_tick, (_) => unawaited(_onTimer()));
    _runningStudyClocks.add(this);
    _trace('start accrual=${accrual.name} idle=${idleTimeout?.inSeconds}s');
    _noteActivity();
  }

  /// 停表：先把「上一次 tick 到现在」的部分窗口结算进当前段，再封段落库。
  ///
  /// 返回的 Future 在最后一次 DB 写完成后才完成，供进程退出路径 await
  /// （TODO-086/BUG-191）。同步段（取值 / 清引用 / 取消定时器）全部在第一个 await
  /// 之前——并发的第二次 [stop] 看到的是已清空的状态，不会重复写。
  Future<void> stop() async {
    final Timer? timer = _timer;
    _timer = null;
    timer?.cancel();
    _runningStudyClocks.remove(this);
    _accrue(_now());
    _tickStart = null;
    _lastSealed = null;
    final _OpenSegment? seg = _open;
    _open = null;
    if (seg != null && _needsWrite(seg)) _enqueueWrite(seg);
    _trace(
      'stop session=${_sessionDurationMs}ms/${_sessionChars}c '
      '${seg == null ? 'no-open' : 'seal ${_describe(seg)}'}',
    );
    await _writeChain;
  }

  /// 与页面解绑（`State.dispose`）：**零 DB IO 的最终结算**。
  ///
  /// 没有 `dispose()`——那个入口只能写成 `unawaited(stop())`，而 dispose 是同步的，
  /// 起出来的事务没有任何人持有它的 future：widget 测试里 teardown 的 `db.close()`
  /// 与它互等（FakeAsync 在测试体结束后不再推进，事务续体永远不跑），生产退出路径
  /// 是同一形状的竞态。入口删掉，只剩这一个原语。
  ///
  /// 只结算时长：关书不是翻走，站着的那页不入账（`ReadUnitLedger` 类文档；此前这里
  /// 接一个 `leave` 回调在停表前结算当前页，落地页一个字没读也整页入账，开关一次
  /// 涨一次）。
  ///
  /// 期间攒下的写交给 [deferWrite]（进程退出统一 await）；没接就丢弃。正常退出走
  /// [stop]（调用方 await 到底），本方法只是异常拆栈时的兜底。
  void detach() {
    _deferring = true;
    final Timer? timer = _timer;
    _timer = null;
    timer?.cancel();
    _runningStudyClocks.remove(this);
    _accrue(_now());
    _tickStart = null;
    _lastSealed = null;
    final _OpenSegment? seg = _open;
    _open = null;
    if (seg != null && _needsWrite(seg)) _enqueueWrite(seg);
    _trace(
      'detach session=${_sessionDurationMs}ms/${_sessionChars}c '
      '${seg == null ? 'no-open' : 'seal ${_describe(seg)}'} '
      'deferred=${_deferredSegments.length}',
    );
    if (_deferredSegments.isEmpty) return;
    final List<_OpenSegment> pending = List<_OpenSegment>.of(_deferredSegments);
    _deferredSegments.clear();
    final DateTime now = _now();
    deferWrite?.call(() => _flushDetached(pending, now));
  }

  /// 用户输入（翻页 / 滚动 / 听书播放态的 cue 推进）：喂空闲门。查词不经这里。
  ///
  /// 已过空闲门时，先把待定窗口按**旧**空闲基准结算（入账到期点、封段），再重锚
  /// 基准（BUG-4498）：否则重锚后 [_creditableEnd] 用新基准裁决同一个跨越空闲期的
  /// 窗口，暂停 / 挂机超出阈值的那段在恢复的一刻整段回到时长里。
  void touch() {
    final DateTime now = _now();
    if (_timer != null && accrual == StudyAccrual.wallClock && _isIdle(now)) {
      _accrue(now);
    }
    _lastTouch = now;
    _noteActivity();
  }

  /// 记字数到当前打开段（没有就开一段）。字数本身就是一次输入，顺带 [touch]。
  ///
  /// 停表期间（手动暂停 / 切屏 / 面板打开）直接丢弃（BUG-2210）：停表 = 不在学习，
  /// 字数与时长一并不计；水位照常由页面推进，所以这些字之后也不会补计——这是有意的，
  /// 否则会产出「0 时长却有字数」的段，把字/时推向无穷。
  void addChars(int chars) {
    if (chars > 0 && !isRunning) _trace('drop +${chars}c (not running)');
    if (chars <= 0 || !isRunning) return;
    touch();
    _settleBeforeContentAccount();
    _ensureOpen(_now()).chars += chars;
    _open!.dirty = true;
    _sessionChars += chars;
    _trace('+${chars}c → ${_describe(_open!)} session=${_sessionChars}c');
  }

  /// 记页数到当前打开段（漫画 / PDF 翻页）。停表期间丢弃，同 [addChars]。
  void addPages(int pages) {
    if (pages > 0 && !isRunning) _trace('drop +${pages}p (not running)');
    if (pages <= 0 || !isRunning) return;
    touch();
    _settleBeforeContentAccount();
    _ensureOpen(_now()).pages += pages;
    _open!.dirty = true;
    _sessionPages += pages;
    _trace('+${pages}p → ${_describe(_open!)}');
  }

  /// 记一次查词到当前打开段（没有就以 0 时长开一段；v178）。只经
  /// [creditLookupToRunningStudyClock] 调用：查词面不持有时钟，按媒体身份找过来。
  ///
  /// **查词不喂空闲门**（不 [touch]，统计口径见 docs/agent/statistics.md），也不算
  /// 显式记账模式的「本窗记过账」——它不改变时长裁决，只是给段添一项计数。墙钟模式
  /// 先结算待定窗口（同 [addChars] 的 BUG-2217 理由：跨小时瞬间先把旧小时时长落旧段）。
  /// 停表期间返回 false、什么也不记，由调用方退回按天计数表。
  ///
  /// 空闲门刚把段封掉（停在一页上查了很久的词）时，查词记回**同一统计日**里最近封
  /// 的那一段并重新排队落库（绝对值重写，同 [retractChars] 改已封段），而不是另开
  /// 一条 0 时长段：0 时长段不进会话流，编辑会话时就挪不走这次查词。那一段若已随
  /// 会话删除 / 编辑退役（[retireStudySegmentUids]），不往它上记（写会被丢弃，查词
  /// 就丢了），照常开新段。
  ///
  /// **写穿**：查词当场排队落库（与 v178 前 `addLookupCount` 每次查词即写同一口径），
  /// 不等下一 tick——统计侧栏 / 统计页随查随见，进程被杀也不丢这一分钟内的查词。
  bool addLookup() {
    if (!isRunning) return false;
    final DateTime now = _now();
    if (accrual == StudyAccrual.wallClock) _accrue(now);
    final _OpenSegment? sealed = _lastSealed;
    if (_open == null &&
        sealed != null &&
        !_retiredStudySegmentUids.contains(sealed.uid) &&
        sealed.dateKey == _calendar().dateKeyOf(now)) {
      sealed.lookups += 1;
      sealed.dirty = true;
      if (_needsWrite(sealed)) _enqueueWrite(sealed);
      _trace('+1 lookup → sealed ${_describe(sealed)}');
      return true;
    }
    final _OpenSegment seg = _ensureOpen(now);
    seg.lookups += 1;
    seg.dirty = true;
    if (_needsWrite(seg)) _enqueueWrite(seg);
    _trace('+1 lookup → ${_describe(seg)}');
    return true;
  }

  /// 撤回本会话已记的字数（回翻）。阅读账本的入账额是「会话覆盖并集 ∩ [0, 当前
  /// 位置)」（2026-09-06 裁定，对齐 Hoshi 的会话级负数扣减）：用户回翻时把之前记
  /// 的字数扣回来，再前进时按并集恢复。
  ///
  /// 从最新的段往前扣：先扣当前打开段，不够再扣本会话之前封掉的段，每段夹 0；
  /// 总额因此自然夹在「本会话已记字数」以内（会话级夹 0）。被扣的已封段重新排队
  /// 落库（绝对值 upsert 重写，不删行——uid 可能已同步出去，删行留给墓碑体系）；
  /// 打开段只改内存值，等下一 tick / [flushNow] 正常写。
  ///
  /// 撤回不是内容输入：不 [touch]、不开段、不结算待定窗口。停表期间与 [addChars]
  /// 同律直接丢弃（BUG-2210）。返回实际扣掉的数。
  int retractChars(int chars) {
    if (chars <= 0) return 0;
    if (!isRunning) {
      _trace('drop -${chars}c (not running)');
      return 0;
    }
    final int taken = _retract(
      chars,
      (_OpenSegment seg) => seg.chars,
      (_OpenSegment seg, int value) => seg.chars = value,
    );
    _sessionChars -= taken;
    _trace('-${chars}c taken=$taken session=${_sessionChars}c');
    return taken;
  }

  /// 撤回本会话已记的页数（漫画 / PDF 回翻），同 [retractChars]。
  int retractPages(int pages) {
    if (pages <= 0 || !isRunning) return 0;
    final int taken = _retract(
      pages,
      (_OpenSegment seg) => seg.pages,
      (_OpenSegment seg, int value) => seg.pages = value,
    );
    _sessionPages -= taken;
    _trace('-${pages}p taken=$taken');
    return taken;
  }

  /// [retractChars] / [retractPages] 的共用扣减：从 [_sessionSegments] 尾往前，
  /// 按 [read] / [write] 操作同一个内容账字段。返回实际扣掉的总数。
  int _retract(
    int amount,
    int Function(_OpenSegment seg) read,
    void Function(_OpenSegment seg, int value) write,
  ) {
    int remaining = amount;
    for (int i = _sessionSegments.length - 1; i >= 0 && remaining > 0; i--) {
      final _OpenSegment seg = _sessionSegments[i];
      final int have = read(seg);
      if (have <= 0) continue;
      final int take = have < remaining ? have : remaining;
      write(seg, have - take);
      remaining -= take;
      seg.dirty = true;
      // 已封段没有下一个 tick 替它写，这里就得排队；它有过内容账就一定排队过落库
      // （[_worthWriting] 见内容账即过），库里的旧值必须被绝对值覆盖。
      if (!identical(seg, _open)) _enqueueWrite(seg);
    }
    return amount - remaining;
  }

  /// 墙钟模式下记内容账（字数 / 页数）之前先把待定窗口 `[上次 tick, now]` 结算掉。
  ///
  /// BUG-2217：跨小时瞬间 [addChars] 若直接 [_ensureOpen]，会按新小时先开一段只装
  /// 字数，随后 tick 的 [_accrue] 按旧小时拆桶时发现打开段小时不符 → 把它封成
  /// 「0 时长纯字数段」再另开旧小时段。先结算，旧小时的时长就先落旧段、新段同时
  /// 承接新小时的时长与字数。显式记账模式的窗口裁决只在 tick 做，不在这里——但
  /// 内容账本身就是「本窗在看新内容」的记账：galgame hook 的字数时钟只喂字数、从不
  /// [addActiveMs]（时长真相源是 `galgame_sessions`，BUG-2564），不标记的话下一次
  /// tick / [flushNow] 会把段判成「整窗没记账」封掉，每行台词一个 uid。
  void _settleBeforeContentAccount() {
    if (accrual == StudyAccrual.wallClock) {
      _accrue(_now());
    } else {
      _creditedSinceTick = true;
    }
  }

  /// 显式记账（仅 [StudyAccrual.explicit]）：把 [ms] 墙钟毫秒计到当前打开段（没有 /
  /// 已跨小时就开新段）。消费方按自己的采样节奏（≤ 1s 一次）推入，不会跨小时边界
  /// 拆分——单次记账最多几百毫秒，落在 `now` 所在小时即可。
  void addActiveMs(int ms) {
    assert(accrual == StudyAccrual.explicit, '墙钟模式的时长由 tick 结算，不许外推');
    if (ms <= 0) return;
    final DateTime now = _now();
    final _OpenSegment seg = _ensureOpen(now);
    seg.durationMs += ms;
    seg.endAt = now;
    seg.dirty = true;
    _creditedSinceTick = true;
    _sessionDurationMs += ms;
  }

  /// 立刻结算当前部分窗口并落库（不停表、不封段）。页面在章导航 / 生命周期节点调用，
  /// 让「上一次 tick 到现在」这段不因随后的 dispose 而丢。
  Future<void> flushNow() async {
    _accrue(_now());
    final _OpenSegment? seg = _open;
    if (seg != null && _needsWrite(seg)) _enqueueWrite(seg);
    await _writeChain;
  }

  Future<void> _onTimer() async {
    final DateTime now = _now();
    _accrue(now);
    final _OpenSegment? seg = _open;
    if (seg != null && _needsWrite(seg)) _enqueueWrite(seg);
    onTick?.call(now);
    await _writeChain;
  }

  /// 把 [_tickStart]..[now] 的窗口按守卫结算进段（同步，不写库）。
  void _accrue(DateTime now) {
    final DateTime? start = _tickStart;
    if (start == null) return;
    // 零长度窗口（同一时刻连续 flushNow / stop）是 no-op，不是断档：不能封段，否则
    // 紧随其后的正常窗口会开新 uid 把一次阅读切碎。
    if (!now.isAfter(start)) return;
    _tickStart = now;
    if (accrual == StudyAccrual.explicit) {
      // 时长已由 addActiveMs 逐次推入；tick 只裁决段的生命周期：这一窗一次记账都
      // 没有 = 没在看新内容，封段（与墙钟模式守卫拒绝整窗同律）。
      if (!_creditedSinceTick) _seal();
      _creditedSinceTick = false;
      return;
    }
    final DateTime? end = _creditableEnd(start, now);
    if (end == null) {
      // 整窗丢弃 + 封段：下一个被接受的窗口开新段（活动流按 30 分钟 gap 归并，
      // 封段不会把一次阅读拆成多条）。
      _trace(
        'reject window ${now.difference(start).inMilliseconds}ms '
        '(${_rejectReason(start, now)})',
      );
      _seal();
      return;
    }
    _credit(start, end);
    if (end.isBefore(now)) {
      // 空闲门在窗内到期：到期点之前照计，之后不计，封段（同整窗拒绝）。
      _trace(
        'idle-cut window ${now.difference(start).inMilliseconds}ms → '
        '${end.difference(start).inMilliseconds}ms '
        '(${_rejectReason(start, now)})',
      );
      _seal();
    }
  }

  /// 把 `[start, end]` 按小时拆桶记进打开段（跨小时封旧开新）。
  void _credit(DateTime start, DateTime end) {
    DateTime bucketStart = start;
    for (final (String dateKey, int hour, int ms) in splitReadingTime(
      start,
      end,
      _calendar(),
    )) {
      _OpenSegment? seg = _open;
      if (seg == null || seg.dateKey != dateKey || seg.hour != hour) {
        _seal();
        seg = _openNew(bucketStart, dateKey, hour);
      }
      seg.durationMs += ms;
      final DateTime boundary = hourBoundaryAfter(bucketStart);
      seg.endAt = end.isBefore(boundary) ? end : boundary;
      seg.dirty = true;
      _sessionDurationMs += ms;
      bucketStart = boundary;
    }
  }

  /// 三道守卫（断档 / 活跃态 / 空闲）对窗口 `[start, now]` 的裁决，返回可入账段的
  /// 终点；null = 整窗拒绝。[_accrue] 与 [sessionTotals] 共用，保证「实时读数」与
  /// 「最终入账」判据同源。
  ///
  /// 断档与活跃态按整窗判；空闲门按时刻裁剪（BUG-4498）：可入账到
  /// `上次 touch + idleTimeout` 为止——阈值以内的停顿照计（视频暂停查词、阅读停顿，
  /// 所有者 2026-11-07 口径），超出阈值的部分一毫秒都不计，与 tick 落在哪不相干。
  DateTime? _creditableEnd(DateTime start, DateTime now) {
    if (!isContinuousReadingGap(start, now)) return null;
    if (!(isActive?.call() ?? true)) return null;
    final DateTime? deadline = _idleDeadline();
    if (deadline == null || !deadline.isBefore(now)) return now;
    return deadline.isAfter(start) ? deadline : null;
  }

  /// 空闲门到期时刻（上次 touch + idleTimeout）；没设门 / 没有基准 = null。
  DateTime? _idleDeadline() {
    final Duration? timeout = idleTimeout;
    final DateTime? last = _lastTouch;
    if (timeout == null || last == null) return null;
    return last.add(timeout);
  }

  bool _isIdle(DateTime now) {
    final DateTime? deadline = _idleDeadline();
    return deadline != null && now.isAfter(deadline);
  }

  /// 诊断用：窗口被哪道守卫拒掉（断档 / 非活跃 / 空闲）。
  String _rejectReason(DateTime start, DateTime now) {
    if (!isContinuousReadingGap(start, now)) return 'gap';
    if (!(isActive?.call() ?? true)) return 'inactive';
    if (_isIdle(now)) {
      final DateTime? last = _lastTouch;
      final int since = last == null ? -1 : now.difference(last).inSeconds;
      return 'idle ${since}s';
    }
    return 'accepted';
  }

  /// 诊断用：段的一行摘要。
  static String _describe(_OpenSegment seg) =>
      'seg ${seg.uid.substring(0, seg.uid.length < 8 ? seg.uid.length : 8)} '
      '${seg.dateKey}@${seg.hour} ${seg.durationMs}ms/${seg.chars}c/${seg.pages}p'
      '${seg.lookups > 0 ? '/${seg.lookups}q' : ''}';

  /// 当前打开段；没有或已跨小时 / 跨天（段不跨小时边界）就封旧开新。
  _OpenSegment _ensureOpen(DateTime now) {
    final String dateKey = _calendar().dateKeyOf(now);
    final _OpenSegment? seg = _open;
    if (seg != null && seg.dateKey == dateKey && seg.hour == now.hour) {
      return seg;
    }
    _seal();
    return _openNew(now, dateKey, now.hour);
  }

  _OpenSegment _openNew(DateTime startAt, String dateKey, int hour) {
    final _OpenSegment seg = _OpenSegment(
      uid: _uidFactory(),
      startAt: startAt,
      dateKey: dateKey,
      hour: hour,
    );
    _open = seg;
    _sessionSegments.add(seg);
    _trace('open ${_describe(seg)}');
    return seg;
  }

  /// 封当前段：有脏数据先排队落库，然后丢引用。对象留在 [_sessionSegments]
  /// 供撤回，除非它没有内容账（无可撤回）。
  void _seal() {
    final _OpenSegment? seg = _open;
    if (seg == null) return;
    _open = null;
    _lastSealed = seg;
    _trace('seal ${_describe(seg)}');
    if (_needsWrite(seg)) _enqueueWrite(seg);
    if (seg.chars == 0 && seg.pages == 0) _sessionSegments.remove(seg);
  }

  /// 落库门槛（与 v92 前各页面「<1s 且无内容账的段不记账」同一条判据）：不足 1 秒
  /// 又没有字数 / 页数的段是生命周期抖动（开书秒关、失焦回焦），不值一行；
  /// [flushNow] 下段仍开着、保持 dirty 留到下次，[stop] / 封段则直接丢弃。
  ///
  /// 注意这道门**挡不住**「无人 await 的写」：只要有一页内容账（`pages > 0`）就照常
  /// 过门，而页面 dispose 里的账本 `leave()` 正是在记页数。零 IO 由 [detach] 结构性
  /// 保证，不靠这道阈值——早先靠它的说法是错的。
  static bool _worthWriting(_OpenSegment seg) =>
      seg.durationMs >= 1000 ||
      seg.chars > 0 ||
      seg.pages > 0 ||
      seg.lookups > 0;

  /// 本次是否要写：有脏改动，且（已在库里 或 过 [_worthWriting] 门槛）。前者覆盖
  /// 「写过 300 字 0 时长 → 被撤回成 0 字」：不写穿，库里就留着 300。
  static bool _needsWrite(_OpenSegment seg) =>
      seg.dirty &&
      !_retiredStudySegmentUids.contains(seg.uid) &&
      (seg.persisted || _worthWriting(seg));

  void _enqueueWrite(_OpenSegment seg) {
    seg.dirty = false;
    seg.persisted = true;
    if (_deferring) {
      // 解绑中：一笔都不许现在发起（[detach]），攒起来交给退出汇合点。撤回
      // （[_retract]）也走这里，所以 dispose 里的 leave() 触发回翻同样零 IO。
      if (!_deferredSegments.any((_OpenSegment s) => identical(s, seg))) {
        _deferredSegments.add(seg);
      }
      return;
    }
    final DateTime now = _now();
    _writeChain = _writeChain.then((_) => _write(seg, now)).catchError((
      Object e,
      StackTrace stack,
    ) {
      // fail-open：不冒泡、不阻塞阅读 / 播放；段留 dirty，下个 tick 用绝对值重写。
      seg.dirty = true;
      fushiDebugPrint('[study-clock] write error: $e\n$stack');
      _trace('write error ${_describe(seg)}: $e');
      onWriteError?.call(e, stack);
    });
  }

  /// [detach] 攒下的段在退出路径上串行落地。先等在飞的 tick 写（[_writeChain]），
  /// 保证绝对值不被旧值倒回；逐笔 fail-open，一段写崩不影响其余。
  Future<void> _flushDetached(List<_OpenSegment> segments, DateTime now) async {
    await _writeChain;
    for (final _OpenSegment seg in segments) {
      try {
        await _write(seg, now);
      } catch (e, stack) {
        fushiDebugPrint('[study-clock] detached write error: $e\n$stack');
        onWriteError?.call(e, stack);
      }
    }
  }

  Future<void> _write(_OpenSegment seg, DateTime now) async {
    // 用户已经删掉了这一段：绝对值写回去就是「删了又回来」。这是写路径的唯一
    // 收口点（[_flushDetached] 也直接调它），所以门放在这里，不放调用方。
    if (_retiredStudySegmentUids.contains(seg.uid)) {
      seg.dirty = false;
      return;
    }
    final String deviceId = _cachedDeviceId ??= await _deviceId();
    await _sink(
      StudySegmentsCompanion(
        uid: Value(seg.uid),
        deviceId: Value(deviceId),
        mediaKind: Value(_mediaKind),
        mediaKey: Value(_mediaKey),
        format: Value(_format),
        title: Value(_title),
        startAt: Value(seg.startAt.millisecondsSinceEpoch),
        endAt: Value(seg.endAt.millisecondsSinceEpoch),
        dateKey: Value(seg.dateKey),
        hour: Value(seg.hour),
        durationMs: Value(seg.durationMs),
        chars: Value(seg.chars),
        pages: Value(seg.pages),
        lookups: Value(seg.lookups),
        updatedAt: Value(now.millisecondsSinceEpoch),
      ),
    );
  }
}
