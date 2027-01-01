import 'package:fushi/src/media/manga/manga_reading_stats.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/startup/exit_flush_registry.dart';
import 'package:fushi/src/stats/read_unit_ledger.dart';
import 'package:fushi/src/stats/reader_study_clock_start_mode.dart';
import 'package:fushi/src/stats/study_clock_run_gate.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:material_ui/material_ui.dart' show Route;

/// 漫画阅读页的学习统计会话：本页唯一的阅读时钟兼累计器（时长 / OCR 字数 / 页数
/// 同一段同一 uid，同 EPUB / PDF 侧）、计时门、开始方式门与「读过」账本都在这里，
/// 页面不再持有任何会话时长 / 字数 / 页数字段（守卫 manga_stats_dwell_guard_test
/// 钉死旧的会话累计器 / 停留门形态不得回潮）。
final class MangaStudySession {
  MangaStudySession({
    required ReaderStudyClockStartMode startMode,
    required MokuroPayload? Function() payload,
    required bool Function() suspended,
  }) : _payload = payload,
       _suspended = suspended,
       // 计时「开始方式」（与小说共用偏好 `stats_reading_clock_start_mode` 与同一个
       // [ReaderStudyClockStartGate]）：打开这一卷时定初值——手动 / 翻页后开始 = 先
       // 暂停，打开即开始 = 照旧。暂停旗的**唯一持有者**是它：[_runGate] 的
       // `manualPause` 只是它的镜像，所有翻转（手动键 / 快捷键 / 统计侧栏 / 首次翻页
       // 自动起表）都先改它再推进门。会话内改设置不影响已打开的这一卷。
       _startGate = ReaderStudyClockStartGate(startMode) {
    _runGate.setManualPause(_startGate.manualPause);
  }

  final MokuroPayload? Function() _payload;
  final bool Function() _suspended;
  final ReaderStudyClockStartGate _startGate;

  StudyClock? _clock;

  /// 学习计时门（与 PDF 阅读器共用一份判据，[StudyClockRunGate]）：在前台（BUG-892
  /// 切屏暂停）且没被根导航上的路由压住（整页 / 对话框 / 侧板 / 菜单，BUG-3994：此前
  /// 本页只看生命周期，开着整页 SRS / 设置 / 反馈中心也照计）才走。
  late final StudyClockRunGate _runGate = StudyClockRunGate.forClock(
    () => _clock,
  );

  /// 空闲门分钟数的订阅源（建时钟时挂上、dispose 摘掉）：设置里改「阅读空闲门」
  /// 运行中即生效，不必重开这一卷（同小说 BUG-2213）。
  PreferencesRepository? _idleTimeoutPrefs;

  /// 「读过」判据的唯一账本（2026-09-06 裁定，三域共用，见
  /// `docs/plans/2026-09-06-read-unit-ledger.md`）：**翻走即计 + 会话覆盖并集**。
  /// 单元 = 页号半开区间——webtoon `[page, page+1)`、spread 模式按当前 entry 覆盖的
  /// 页（单页 `[p, p+1)`、双页 `[p, p+2)`）。离开单元那一刻把其中本会话未覆盖的页
  /// 交给 [_creditPages]；没有停留门（BUG-1761 的 1.5s 到达停留裁定已推翻）、
  /// 没有存档预置（重开这卷续读，存档页是当前单元，翻走时计一次）。
  late final ReadUnitLedger _ledger = ReadUnitLedger(
    isRunning: () => (_clock?.isRunning ?? false) && _payload() != null,
    onCredit: _creditPages,
    onRetract: _retractPages,
  );

  /// 手动暂停旗（控制条计时键 / 统计侧栏的图标）。
  bool get manualPause => _runGate.manualPause;

  /// 本会话累计（统计侧栏）；没起过表时全 0。
  StudySessionTotals sessionTotals() =>
      _clock?.sessionTotals() ?? (durationMs: 0, chars: 0, active: false);

  int get sessionPages => _clock?.sessionPages ?? 0;

  /// v92：建好并启动本页唯一的阅读时钟（幂等）。空闲门 + 生命周期前台门只对
  /// 阅读面生效（用户拍板：视频以播放态为准）。回看态（卡片来源隔离会话）不建。
  void ensureClock({
    required FushiDatabase database,
    required String mediaKey,
    required String title,
    required String format,
    required Duration idleTimeout,
    required PreferencesRepository prefs,
  }) {
    if (_suspended()) return;
    _clock ??= StudyClock(
      database: database,
      calendar: () => prefs.statCalendar,
      mediaKind: kActivityMediaBook,
      mediaKey: mediaKey,
      title: title,
      format: format,
      idleTimeout: idleTimeout,
      onWriteError: (Object e, StackTrace st) =>
          ErrorLogService.instance.log('StudyClock.write(manga)', e, st),
      handOffWrite: ExitFlushRegistry.instance.run,
    );
    _idleTimeoutPrefs ??= prefs..addListener(_syncIdleTimeout);
    // 建表时已在后台 / 已被盖住就不起表（BUG-3994）。
    _runGate.sync();
  }

  /// 偏好变了：把空闲门分钟数重新喂给时钟（值没变时是无副作用的赋值）。直接读
  /// 订阅源本身，不经 context（监听可能在本页 element 停用之后、dispose 之前到达）。
  void _syncIdleTimeout() {
    final PreferencesRepository? prefs = _idleTimeoutPrefs;
    if (prefs == null) return;
    _clock?.idleTimeout = Duration(minutes: prefs.readingIdleTimeoutMinutes);
  }

  /// 不改位置的阅读输入（所有者拍板：缩放 / 平移 / 双击缩放算在读）：只喂空闲门。
  /// 放大后盯着一个跨页拖来拖去、超过空闲阈值也不停表。与 [arrive] 共用同一个
  /// `touch()`，不另立判据。
  void touch() => _clock?.touch();

  /// 位置落定：喂空闲门（翻页 / 页内滚动 = 用户输入）并把当前可见页
  /// `[start, end)` 交给账本。与当前单元相同的重复落定（webtoon 页内滚动）在账本里
  /// 是 no-op。返回这一次是否自动起了表（控制条计时键要换图标）。
  ///
  /// 先过「开始方式门」再进账本（[arriveReadUnitThroughStartGate]，与小说同一判据）：
  /// 「翻页后开始」下首次向前翻页那一刻先起表、再 arrive，刚翻走的那页才落进新开的段。
  /// 回翻（起点变小）不算；换章（[settleLeavingChapter] 清了当前单元）与卡片来源
  /// 回看转正常阅读（[resetLedger]）后的第一次落定没有上一单元，也不算。
  bool arrive(int start, int end) {
    if (_suspended()) return false;
    _clock?.touch();
    return arriveReadUnitThroughStartGate(
      gate: _startGate,
      ledger: _ledger,
      start: start,
      end: end,
      onAutoStart: () => _runGate.setManualPause(false),
    );
  }

  /// 当前章离场的结算：必须在换掉 / 清空载荷**之前**调——结算回调按此刻的载荷把
  /// 页号换算成字数 / 页数，先换载荷再结算，旧章末页要么按新章换算错、要么换算出 0，
  /// 永久漏记。首次打开没有当前单元，是 no-op。
  void settleLeavingChapter() {
    _ledger
      ..leave()
      ..reset();
  }

  /// 同一页换单元边界（单页↔双页、换模式）不是翻页：下一次 arrive 只替换边界、
  /// 不结算。
  void rebaseOnNextArrive() => _ledger.rebaseOnNextArrive();

  /// 卡片来源回看转正常阅读：回看期间的单元不算数。
  void resetLedger() => _ledger.reset();

  /// [_ledger] 的结算回调：[fresh] 是刚离开的单元里本会话首次覆盖的页号子区间
  /// （并集去重后），展开成页号按 OCR 文本计字数、按页计页数，记进时钟当前段。
  void _creditPages(List<(int, int)> fresh) {
    final MokuroPayload? payload = _payload();
    if (payload == null) return;
    final ({int chars, int pages}) added = mangaStatsForPages(
      payload,
      _expand(fresh),
    );
    // v92：字数 / 页数直接记进当前打开段（与时长同一 uid 同一行）。
    _clock?.addChars(added.chars);
    _clock?.addPages(added.pages);
  }

  /// [_ledger] 的撤回回调（回翻）：[retracted] 是不再位于当前位置之前的页号
  /// 子区间，按同一换算扣出时钟（会话级夹 0 由 `StudyClock` 保证）。
  void _retractPages(List<(int, int)> retracted) {
    final MokuroPayload? payload = _payload();
    if (payload == null) return;
    final ({int chars, int pages}) removed = mangaStatsForPages(
      payload,
      _expand(retracted),
    );
    _clock?.retractChars(removed.chars);
    _clock?.retractPages(removed.pages);
  }

  static List<int> _expand(List<(int, int)> ranges) => <int>[
    for (final (int start, int end) in ranges)
      for (int page = start; page < end; page++) page,
  ];

  /// 计时门跟随本页所在路由（被别的路由盖住就停表）。
  void attachRoute(Route<dynamic>? route) => _runGate.attach(route);

  /// 切屏 / 进后台自动暂停（BUG-892）；回前台续表（仍被盖着时不续，BUG-3994）。
  void setLifecycleStopped(bool stopped) =>
      _runGate.setLifecycleStopped(stopped);

  /// 页内遮挡（非路由）：屏上没有可读正文（加载失败 / 本章未下载）。
  void setContentAbsent(bool absent) => _runGate.setLocallyCovered(absent);

  /// 手动暂停 / 继续：先翻开始方式门（同时结束「等首次翻页」），再把结论推进计时门。
  void toggleManualPause() =>
      _runGate.setManualPause(_startGate.toggleManualPause());

  /// 把「上一次 tick 到现在」的部分窗口结算并落库（不停表）。时长 / OCR 字数 / 页数
  /// 三个量纲在同一段同一行、绝对值写回：落库失败由时钟在下个 tick 重写，没有任何
  /// 计数器可清、也没有任何东西能重复累加。回看态没建时钟，是空操作。
  Future<void> flush() async {
    await _clock?.flushNow();
  }

  /// 正常关书：停表（站着的那页不结算，`ReadUnitLedger` 类文档）。
  Future<void> stop() async {
    await _clock?.stop();
  }

  /// 拆栈：停表，攒下的写经 [ExitFlushRegistry.run] 当场落库（dispose 是同步的，这里没人
  /// 能 await，由退出路径等）。
  void dispose() {
    _runGate.dispose();
    _idleTimeoutPrefs?.removeListener(_syncIdleTimeout);
    _idleTimeoutPrefs = null;
    _clock?.detach();
  }
}
