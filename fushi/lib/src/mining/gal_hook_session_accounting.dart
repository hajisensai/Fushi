import 'dart:async';
import 'dart:io';

import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/src/mining/galgame_char_count.dart';
import 'package:fushi/src/mining/galgame_library.dart';
import 'package:fushi/src/mining/galgame_play_tracker.dart';
import 'package:fushi/src/mining/galgame_repository.dart';
import 'package:fushi/src/startup/exit_flush_registry.dart';
import 'package:fushi/src/stats/galgame_line_study_gate.dart';
import 'package:fushi/src/stats/study_diag_log.dart';
import 'package:fushi/src/sync/texthooker_service.dart';

/// hook 台词到达后多久把字数写穿（去抖：连续几行只写一次）。
///
/// BUG-2564：此前自家累计器攒满 500 字或 60 秒活跃才 insert 一条新 uid 的段，用户
/// 翻几行后打开统计页仍是 0 字。现在字数经 [StudyClock]（按 uid 绝对值 upsert）
/// 记到当前段，去抖后 [StudyClock.flushNow] 写穿，统计页随开随见。
const Duration kGalActivityFlushDebounce = Duration(seconds: 2);

/// 字数时钟的 tick。显式记账模式下 tick 只裁决段的生命周期：一整窗没有新台词
/// （读者离席 / 停在一句上）就封段，下一行开新 uid。活动流与会话流按 30 分钟 gap
/// 归并，封段不会把一局拆成多条；tick 越长段越少。
const Duration kGalActivityClockTick = Duration(minutes: 5);

/// 建游玩计时器的工厂（契约 §3.1 的时长侧）。生产默认建真 [GalgamePlayTracker]
/// （Windows 前台窗口 + 候选进程组计时）；单测注入带假 probe / 假时钟的实例。
///
/// 控制器只提供三件事实——游戏 id、游戏目录、结算落库回调——计时策略与平台细节
/// 全部留在 tracker 本体，工厂签名刻意不透传 mode / 间隔等调参项。
typedef GalgamePlayTrackerFactory =
    GalgamePlayTracker Function({
      required String gameId,
      required String gameDirectory,
      required GalgamePlaySessionSink onSessionEnded,
    });

/// 记账写入失败的结构化告警回调。
typedef GalHookAccountingWriteWarning =
    void Function({
      required String code,
      required String message,
      required Object error,
      required StackTrace stack,
    });

/// Galgame Hook 会话的「游戏活动字数记账」与「游玩时长记账」子模块（#5575 PR 1）。
///
/// 职责边界：
/// - 字符侧：经 [GalgameLineCharCounter] + [GalgameLineStudyGate] + [StudyClock]
///   把已归属库内游戏的 hook/外部台词字数写入统计域（段时长恒 0，与时长侧量纲分列）。
/// - 时长侧：持有 [GalgamePlayTracker] 生命周期，把前台游玩会话写入 `galgame_sessions`
///   事实表（并扣除快进流停留时长），通过 [ExitFlushRegistry] 保障桌面快杀时写穿。
/// - 仅管理记账状态与落库，不持有 hook 引擎、音频源或 UI 状态。
class GalHookSessionAccounting {
  GalHookSessionAccounting({
    required DateTime Function() now,
    required GalHookAccountingWriteWarning onWriteWarning,
    Duration activityFlushDebounce = kGalActivityFlushDebounce,
    GalgamePlayTrackerFactory? playTrackerFactory,
  }) : _now = now,
       _onWriteWarning = onWriteWarning,
       _activityFlushDebounce = activityFlushDebounce,
       _playTrackerFactory = playTrackerFactory ?? _defaultPlayTrackerFactory;

  final DateTime Function() _now;
  final GalHookAccountingWriteWarning _onWriteWarning;
  final Duration _activityFlushDebounce;
  final GalgamePlayTrackerFactory _playTrackerFactory;

  // ── 游戏活动记账（首页「游戏」活动的字符侧写入方；时长侧见 _playTracker）──
  /// 统计字数的唯一计数口径（相邻去重 + 递增增量 + 标点剔除 + CJK 每字/西文
  /// 每词 + 超长垃圾行门），见 [GalgameLineCharCounter]。
  final GalgameLineCharCounter _activityCharCounter = GalgameLineCharCounter();

  /// 计数器之后的第二道门：会话内已入账台词不重复计（Backlog 回看）、快于可阅读
  /// 速度的连续快速流不计（快进 / 跳过），见 [GalgameLineStudyGate]（反馈
  /// LUgHjyc8By）。与 [_activityCharCounter] 同生命周期复位。
  final GalgameLineStudyGate _activityStudyGate = GalgameLineStudyGate();

  /// 被 [_activityStudyGate] 判为快进流的停留时长（毫秒），尚未从游玩会话里扣除。
  /// 游玩会话结算（[_makePlaySessionSink]）时扣掉并清零；新游玩计时器起时清零。
  int _activitySkippedMs = 0;

  /// 本会话是否已有引擎 hook 台词计入统计。置位后外部 WS/剪贴板行不再计数——
  /// 同一游戏同时开着 LunaTranslator 等外部 hook 时，每句台词会从两条通道各到
  /// 一次，一个会话只允许一个计数源。引擎侧一直无文本时（仅用外部工具喂文本、
  /// fushi 只管音频的场景）外部行仍照常计数。
  bool _engineTextCounted = false;

  /// 本会话的字数时钟：v92 统计域的唯一写入面 [StudyClock]，显式记账模式、只喂
  /// 字数、从不 [StudyClock.addActiveMs]——游玩时长的真相源是 `galgame_sessions`
  /// （契约 §3.1），所以落下的段时长恒 0，两者量纲分列、SUM 不会双计。
  ///
  /// 只有解析出库内身份（`galgames.id`）才建：统计永不按 title 认身份，attach 到不在
  /// 游戏库里的进程时字数不计。BUG-2564 之前这里是自家累计器 + 每次新 uid 的
  /// insert，攒满 500 字或 60 秒活跃才落一条，用户翻几行后统计页仍是 0；且 dateKey
  /// 走日历日而不是统计日边界 `statDateKeyOf`。
  StudyClock? _activityClock;

  /// 台词到达后的去抖落库（[StudyClock.flushNow] 不停表、不封段，只把当前段的
  /// 绝对值写穿）。
  Timer? _activityFlushTimer;

  /// 有归属、但 DB 还没接上（App 初始化中）时先攒着的字数，时钟建起来时一次补记。
  int _activityPendingChars = 0;

  /// 登记进 [ExitFlushRegistry] 的字数时钟结算回调；首个时钟建起时登记（与
  /// [_playTrackerExitFlush] 同款：桌面点 X 走 `exit(0)` 快杀，[close] 不会被调用）。
  ExitFlushCallback? _activityClockExitFlush;

  /// 由桌面启动流程注入的 DB 惰性解析器（见 [attachDatabase]）。首行有归属
  /// 台词到达时才解析——App 未初始化完/未注入时解析到 null 先攒着，下一行再试，
  /// 避免 start 时急切解引用未初始化的 late 字段。
  FushiDatabase? Function()? _databaseResolver;

  /// 游玩时钟段 dateKey 的统计历法（激活配置的偏好），与 [_databaseResolver]
  /// 一起由 [attachDatabase] 注入。
  StatCalendar Function()? _calendarResolver;

  /// 当前会话归属的游戏显示名（窗口标题 / 可执行文件名）；null = 无可归属标题。
  String? _activityGameTitle;

  /// 当前会话的稳定游戏 id（launch 模式为可执行文件路径），无稳定 id 时为 null。
  String? _activityGameKey;

  // ── 游玩时长记账（galgame_sessions 事实表的唯一生产写入方）──────────────
  /// 当前游玩计时器；null = 没有从游戏库启动的在跑会话。
  ///
  /// 计时器自己不判活：游戏退出由会话的进程存活监视确认，走 `stopCapture` 结算；
  /// 接手进程时只换计时主 PID（[GalgamePlayTracker.followMainProcess]）。
  /// 会停它的入口：`stopCapture`（含游戏退出）、再次 `launchGame` / 附着（换游戏 /
  /// 重开）、[close]（app 正常退出）、[ExitFlushRegistry]（点 X 快杀）。
  GalgamePlayTracker? _playTracker;

  /// 登记进 [ExitFlushRegistry] 的游玩计时落库回调；首个 tracker 启动时登记。
  ExitFlushCallback? _playTrackerExitFlush;

  /// 本会话的游戏窗口此刻是否正被串流到已连上的接收端（见 [setRemotePlayPresence]）。
  bool _remotePlayPresent = false;

  static GalgamePlayTracker _defaultPlayTrackerFactory({
    required String gameId,
    required String gameDirectory,
    required GalgamePlaySessionSink onSessionEnded,
  }) => GalgamePlayTracker(
    gameId: gameId,
    gameDirectory: gameDirectory,
    onSessionEnded: onSessionEnded,
  );

  /// 当前有归属的在跑 galgame 会话的稳定 id；null = 无可归属会话。
  String? get activityGameKey => _activityGameKey;

  /// 当前会话归属的游戏显示名快照。
  String? get activityGameTitle => _activityGameTitle;

  /// 当前已注入并解析出的数据库实例；未注入或尚未初始化完成时为 null。
  FushiDatabase? get database => _databaseResolver?.call();

  /// 当前游玩计时器（单测断言接线/生命周期用）。
  GalgamePlayTracker? get playTracker => _playTracker;

  /// [setRemotePlayPresence] 的当前值（单测断言接线用）。
  bool get remotePlayPresent => _remotePlayPresent;

  /// 注入统计落库用的 DB 惰性解析器与统计历法。
  void attachDatabase(
    FushiDatabase? Function() resolve, {
    required StatCalendar Function() calendar,
  }) {
    _databaseResolver = resolve;
    _calendarResolver = calendar;
  }

  /// 串流宿主报告「本会话的游戏窗口正被串流到已连上的接收端」。
  void setRemotePlayPresence(bool present) {
    if (_remotePlayPresent == present) return;
    _remotePlayPresent = present;
    _playTracker?.remotePresent = present;
  }

  /// exe 路径 → 库内条目：读已接上的 DB 全表再走与库页启动同一个纯函数判归属。
  /// DB 未接上（App 没初始化完 / 测试替身无 DB）或查询失败时返回 null。
  Future<GalgameEntry?> lookupGalgame(String exePath) async {
    final FushiDatabase? db = _databaseResolver?.call();
    if (db == null) return null;
    try {
      final List<GalgameRow> rows = await db.getAllGalgames();
      return findGalgameByExePath(<GalgameEntry>[
        for (final GalgameRow row in rows) galgameEntryFromRow(row),
      ], exePath);
    } on Object {
      return null;
    }
  }

  /// 启动游玩时长计时器并登记退出落库回调。
  void startPlayTracker({
    required String gameId,
    required String executablePath,
    required String title,
    required int? mainPid,
  }) {
    final GalgamePlayTracker tracker = _playTrackerFactory(
      gameId: gameId,
      gameDirectory: File(executablePath).parent.path,
      onSessionEnded: _makePlaySessionSink(gameId: gameId, title: title),
    );
    _playTracker = tracker;
    _activitySkippedMs = 0;
    tracker.remotePresent = _remotePlayPresent;
    tracker.start(mainPid: mainPid ?? 0);
    // 桌面点 X 走 `exit(0)` 快杀，[close] 不会被调用；与超分同款，登记退出 flush
    // 把结算写穿再放进程死（登记点就在启动处，换人再启动也不会漏）。
    _playTrackerExitFlush ??= ExitFlushRegistry.instance.register(
      stopPlayTracker,
    );
  }

  /// 停止游玩计时并等待结算落库完成。幂等；无在跑计时器时是空操作。
  Future<void> stopPlayTracker() async {
    final GalgamePlayTracker? tracker = _playTracker;
    if (tracker == null) return;
    _playTracker = null;
    await tracker.stop();
  }

  /// 进程接手时把游玩计时器的主 PID 切换到继任进程。
  void followMainProcess(int pid) {
    _playTracker?.followMainProcess(pid);
  }

  /// 一段游玩会话的结算落库：`galgame_sessions` 事实行。
  ///
  /// 时长与字符数是**互补的两条写入**（契约 §3.1）：hook 文本路径只写 `charsDelta`
  /// （durationMs 恒 null），这里只写 `durationMs`（charsDelta 刻意不传）——
  /// 统计事实面（`loadStatFacts`）的游戏日面才不会把同一次游玩计两遍。
  /// `galgame_sessions` 刻意无统计投影，读取端一律现算 GROUP BY（表注释）。
  GalgamePlaySessionSink _makePlaySessionSink({
    required String gameId,
    required String title,
  }) {
    return (GalgamePlaySessionResult result) async {
      final FushiDatabase? db = _databaseResolver?.call();
      if (db == null) return;
      try {
        // 快进 / 跳过流的停留不算游玩（阅读）时长：字数已经撤回，时长也扣掉，阅读
        // 速度（字 / 时）才不被这两头一起扭曲（反馈 LUgHjyc8By）。
        final int skippedSeconds = _activitySkippedMs ~/ 1000;
        _activitySkippedMs = 0;
        final int durationSeconds = result.durationSeconds > skippedSeconds
            ? result.durationSeconds - skippedSeconds
            : 0;
        if (skippedSeconds > 0) {
          studyDiag(
            'galgame',
            'play session ${result.durationSeconds}s - skipped ${skippedSeconds}s',
          );
        }
        if (durationSeconds <= 0) return;
        // 日键由 DB 层按结束时刻派生（统计日，与 hook 字数段同一语义，BUG-5700）。
        await db.insertGalgameSession(
          gameId: result.gameId,
          startMs: result.startMs,
          endMs: result.endMs,
          durationSeconds: durationSeconds,
        );
        // v92：时长只落 galgame_sessions 这一张事实表；首页活动流 / 热力图从它
        // 派生，不再另写 activity 行（那是第二本账）。
      } catch (error, stack) {
        // 会话在游戏退出瞬间结算，游戏可能已被用户从库里删除（FK cascade 把
        // galgame_sessions 一并清了，这条账本来就该消失）——落库失败降级为
        // 结构化警告，不打断退出/换游戏路径。
        _onWriteWarning(
          code: 'activity.session_write_failed',
          message: 'Failed to persist a play session',
          error: error,
          stack: stack,
        );
      }
    };
  }

  /// 开始一段游戏活动记账：先把上一段残留停表落库，再复位累计器并绑定本会话的游戏
  /// 标题 / 稳定 id。
  void beginActivitySession({required String title, String? mediaKey}) {
    // 上一局的字数时钟先停表落库（stop 在首个 await 之前就清引用，新旧不串）。
    unawaited(stopActivityClock());
    _activityCharCounter.reset();
    _activityStudyGate.reset();
    _activityPendingChars = 0;
    _engineTextCounted = false;
    final String trimmed = title.trim();
    _activityGameTitle = trimmed.isEmpty ? null : trimmed;
    _activityGameKey = mediaKey == null || mediaKey.isEmpty ? null : mediaKey;
    _ensureActivityClock();
  }

  /// 清空当前会话的活动身份与未入账缓冲（在 `stopCapture` 结算完时钟后调用）。
  void clearActivityIdentity() {
    _activityPendingChars = 0;
    _activityGameTitle = null;
    _activityGameKey = null;
  }

  /// 本会话的字数时钟；有归属身份且 DB 已接上时才建（并起表），否则 null。
  ///
  /// 建起来时把 [_activityPendingChars]（DB 接上之前攒的字数）一次补记。
  StudyClock? _ensureActivityClock() {
    final StudyClock? existing = _activityClock;
    if (existing != null) return existing;
    final String? title = _activityGameTitle;
    final String? mediaKey = _activityGameKey;
    if (title == null || mediaKey == null) return null;
    final FushiDatabase? db = _databaseResolver?.call();
    final StatCalendar Function()? calendar = _calendarResolver;
    if (db == null || calendar == null) return null;
    final StudyClock clock = StudyClock(
      database: db,
      calendar: calendar,
      mediaKind: kActivityMediaGame,
      mediaKey: mediaKey,
      title: title,
      accrual: StudyAccrual.explicit,
      tick: kGalActivityClockTick,
      now: _now,
      onWriteError: (Object error, StackTrace stack) => _onWriteWarning(
        code: 'activity.write_failed',
        message: 'Failed to persist hook text chars',
        error: error,
        stack: stack,
      ),
    )..start();
    _activityClock = clock;
    final int pending = _activityPendingChars;
    _activityPendingChars = 0;
    if (pending > 0) {
      clock.addChars(pending);
      _scheduleActivityFlush(clock);
    }
    _activityClockExitFlush ??= ExitFlushRegistry.instance.register(
      stopActivityClock,
    );
    return clock;
  }

  /// 停表并等最后一笔写完成。幂等；同步段（清引用 / 取消去抖）在首个 await 之前，
  /// 并发的第二次调用看到的是已清空的状态。
  Future<void> stopActivityClock() async {
    _activityFlushTimer?.cancel();
    _activityFlushTimer = null;
    final StudyClock? clock = _activityClock;
    _activityClock = null;
    if (clock == null) return;
    await clock.stop();
  }

  /// 去抖后把当前段写穿；期间换了时钟（换游戏 / 停止监听）就作废。
  void _scheduleActivityFlush(StudyClock clock) {
    _activityFlushTimer?.cancel();
    _activityFlushTimer = Timer(_activityFlushDebounce, () {
      _activityFlushTimer = null;
      if (!identical(_activityClock, clock)) return;
      unawaited(clock.flushNow());
    });
  }

  /// 引擎 hook 路径：上游折叠已经给出增量，字数走 [GalgameLineCharCounter.countDelta]
  /// （不再二次去重）。
  ///
  /// 计 0 的行（重发 / 纯标点）仍要调用：单计数源门（[_engineTextCounted]）要靠它
  /// 置位，外部通道的同句才不会补计。
  void recordEngineDelta(
    String delta, {
    required TexthookerLineEntry entry,
    required int atMs,
  }) => _recordActivity(
    _activityCharCounter.countDelta(delta),
    fromEngineHook: true,
    lineId: entry.id,
    lineText: entry.text,
    atMs: atMs,
  );

  /// WS / 剪贴板路径：整行进来，去重与打字机增量仍由 [GalgameLineCharCounter] 负责
  /// ——那边没有上游折叠，这是唯一一份。
  void recordExternalLine(TexthookerLineEntry entry) => _recordActivity(
    _activityCharCounter.countLine(entry.text),
    fromEngineHook: false,
    // 外部通道没有上游折叠：同一句的打字机续写由门按前缀判，不认行 id。
    lineId: null,
    lineText: entry.text,
    atMs: entry.receivedAt.millisecondsSinceEpoch,
  );

  void _recordActivity(
    int chars, {
    required bool fromEngineHook,
    required String? lineId,
    required String lineText,
    required int atMs,
  }) {
    if (_activityGameTitle == null) return;
    if (fromEngineHook) {
      _engineTextCounted = true;
    } else if (_engineTextCounted) {
      return; // 引擎 hook 是本会话计数源，外部通道的同句不再计（防双计）。
    }
    // 计 0 的行也要过门：行边界与到达时刻是快进判据的输入，重发 / 纯标点行同样
    // 「离开」了上一行。
    final GalgameLineStudyDecision decision = _activityStudyGate.admit(
      lineId: lineId,
      lineText: lineText,
      chars: chars,
      atMs: atMs,
    );
    if (decision.isNoop) return;
    _activitySkippedMs += decision.skippedDwellMs;
    if (decision.retractedLines > 0 || decision.retract > 0) {
      studyDiag(
        'galgame',
        decision.retractedLines > 0
            ? 'skip burst: ${decision.retractedLines} lines '
                  '-${decision.retract}c ${decision.skippedDwellMs}ms'
            : 'duplicate line -${decision.retract}c',
      );
    }
    final StudyClock? clock = _ensureActivityClock();
    if (clock == null) {
      // 有归属但 DB 还没接上：先攒着，时钟建起来时一次补记。无稳定身份（不在游戏
      // 库）的文本流没有可归属的 media_key，不计——统计永不按 title 认身份。
      if (_activityGameKey != null) {
        final int next =
            _activityPendingChars + decision.credit - decision.retract;
        _activityPendingChars = next > 0 ? next : 0;
      }
      return;
    }
    if (decision.retract > 0) clock.retractChars(decision.retract);
    if (decision.credit > 0) clock.addChars(decision.credit);
    _scheduleActivityFlush(clock);
  }

  /// 停表、复位累计器、注销所有退出落库回调并结算游玩计时器（控制器 `close()` 调用）。
  Future<void> close() async {
    await stopActivityClock();
    _activityPendingChars = 0;
    _activityCharCounter.reset();
    _activityStudyGate.reset();
    final ExitFlushCallback? playFlush = _playTrackerExitFlush;
    if (playFlush != null) {
      ExitFlushRegistry.instance.unregister(playFlush);
      _playTrackerExitFlush = null;
    }
    final ExitFlushCallback? activityFlush = _activityClockExitFlush;
    if (activityFlush != null) {
      ExitFlushRegistry.instance.unregister(activityFlush);
      _activityClockExitFlush = null;
    }
    await stopPlayTracker();
  }
}
