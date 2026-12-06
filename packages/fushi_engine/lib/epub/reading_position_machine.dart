import 'package:meta/meta.dart';

/// 小说 / EPUB 阅读器的阅读位置状态机（架构重构 G1，审计
/// `reader/reading-position-multi-owner`）。
///
/// ## 管什么
///
/// 阅读器页面里「读到哪了」这一个事实的**唯一所有者**：当前文档的章号与导航代际、
/// 恢复是否在飞、内容是否就绪、交给引擎的恢复目标、最近一次可信的阅读位置
/// （[ReadingPositionState.committed]，退出 / 切后台 / 防抖落库都落它）、上次落库
/// 的位置（落库去重），以及「哪个视口样本可信」的全部判据。
///
/// 以前这些是页面 State 上的十几个散字段（`_lastProgress*`、`_initial*`、
/// `_restoreInFlight`、`_readerContentReady`、`_isNavigatingToChapter`、
/// `_reanchorClearedAt`、`_scrollProgress*`、`_contentReadyDeadline` …），被 5 个
/// part 文件约 40 处直接赋值，每条写入路径各自加门控；新增一种瞬态（换样式、缩放、
/// 跟读、歌词）就要在 N 处补旗，漏一处就「退出再进回章首」（BUG-210/418/587/2207/
/// 2399/2652/2744/3431）。现在状态是不可变的 [ReadingPositionState]，只有
/// [ReadingPositionMachine.reduce] 能产出新状态；页面只能发事件、读状态、执行
/// [ReadingPositionEffect]。
///
/// ## 不管什么
///
/// 权威的几何（视口落在哪个字、怎么滚回锚点）在 WebView 的 JS 引擎里。本机只决定
/// 「这份样本可不可信、要不要落库」，不复制 JS 的几何状态；持久化照旧写
/// `reader_positions` 的 `char_offset` / `norm_char_offset` 两列（冻结）。
///
/// ## 状态
///
/// - [PositionIdle]：没有恢复在飞，视口样本可信（还要过代际 / 内容就绪 / 所有者
///   这几道判据，见 [ViewportSampled]）。开书前（引擎还没挂上）也是这一态，只是
///   [ReadingPositionState.contentReady] 为假。
/// - [PositionRestoring]：一次导航 / 重载 / 引擎首装的恢复在飞，带代际与看门狗截止
///   时刻。离开它只有三条路：引擎回执成功（[RestoreCompleted]）、任何一种失败
///   （[RestoreAbandoned]：JS 回报失败、文档装载失败、引擎注入抛错、引擎丢失、看门狗
///   到点、页面销毁），或被新的导航顶掉（代际 +1，重新进入本态）。
///
/// 与 phase 正交的两个时间判据也在这里：程序化滚动（重锚提交、跟读滚动）之后的
/// settle 窗（[ReadingPositionState.settleUntil]），以及滚动回传的采样节流
/// （[ScrollSampling]）。时间一律由事件带进来，reducer 自己不读时钟，真值表可以
/// 直接测。
///
/// 页面侧的接线规则：页面不持有任何位置镜像字段；所有改变位置的动作都是
/// `dispatch(事件)`，效果由 app 的 `ReadingPositionDriver`（`fushi/lib/src/reader/`）
/// 执行。analyzer 规则 `fushi_reader_position_single_writer` 与守卫
/// `fushi/test/reader/reading_position_single_owner_guard_test.dart` 钉住这一点。
final class ReadingPositionMachine {
  ReadingPositionMachine([ReadingPositionState? initial])
    : _state = initial ?? ReadingPositionState.initial;

  ReadingPositionState _state;

  /// 当前状态（不可变快照）。
  ReadingPositionState get state => _state;

  /// 发一个事件：状态换成 [reduce] 的结果，返回要执行的效果（按顺序）。
  List<ReadingPositionEffect> dispatch(ReadingPositionEvent event) {
    final ReadingPositionTransition next = reduce(_state, event);
    _state = next.state;
    return next.effects;
  }

  /// 恢复看门狗时长：恢复发起后这么久引擎既没回执成功也没报失败，就按失败收尾
  /// （摘遮罩、解开导航态、提示「加载超时」）。它不是掩盖时序的延迟：已知的失败
  /// （JS 回报、装载失败、注入抛错、渲染进程死亡）都有自己的事件立刻收尾，看门狗
  /// 只兜「JS 永远不说话」（异步链里的异常没被引擎接住）这一类，保证阅读器不会
  /// 永久卡在遮罩下。
  static const Duration restoreWatchdog = Duration(seconds: 8);

  /// 程序化滚动（重锚提交 / 跟读滚动 / 跟读翻页）之后的 settle 窗：窗内 WebView
  /// 回传的 scroll 是重排尾沿，不当真实阅读位置采样（TODO-736 B-3、TODO-825）。
  ///
  /// 删掉它的前提是 JS 的 scroll 回传带上重锚序号、重锚在 JS 侧真正 settle 后才发
  /// 「已落定」事件，这要等桥协议的信封（G3）落地，见 BUG 登记。
  static const Duration settleWindow = Duration(milliseconds: 250);

  /// 滚动回传触发采样的最小间隔（对齐 hoshi 安卓 CONTINUOUS_PROGRESS_THROTTLE_MS）：
  /// 每次采样要在 JS 里遍历整章 DOM，背靠背跑会把 WebView 的 JS 线程占满。
  static const Duration scrollSampleThrottle = Duration(milliseconds: 50);

  /// 两次落库的分数差小于它、且同章，视为同一位置，不再落库。
  static const double persistEpsilon = 0.001;

  /// 退出 / 切后台的实时读判「重排瞬时归零」的章首阈值（见 [ExitProbe]）。
  static const double chapterStartEpsilon = 0.01;

  /// 纯 reducer：给定状态与事件，产出新状态与效果。不读时钟、不做 IO。
  static ReadingPositionTransition reduce(
    ReadingPositionState s,
    ReadingPositionEvent event,
  ) {
    switch (event) {
      case ResumePointChosen():
        return ReadingPositionTransition(
          s._copy(
            section: event.section,
            target: ReaderRestoreAnchor(
              progress: event.progress,
              charOffset: event.charOffset,
              charOffsetEnd: event.charOffsetEnd,
            ),
            committed: ReadingAnchor(
              section: event.section,
              progress: event.progress,
              charOffset: event.charOffset,
            ),
          ),
        );
      case NavigationStarted():
        return _beginRestore(
          s._copy(
            generation: s.generation + 1,
            section: event.section,
            target: event.target,
            committed: ReadingAnchor(
              section: event.section,
              progress: event.target.progress,
              charOffset: event.target.charOffset,
            ),
            contentReady: false,
          ),
          now: event.now,
          hidContent: s.contentReady,
        );
      case EngineAttached():
        return _beginRestore(
          s._copy(engineEpoch: s.engineEpoch + 1),
          now: event.now,
          hidContent: false,
        );
      case SectionRedirected():
        return ReadingPositionTransition(
          s._copy(
            section: event.section,
            target: ReaderRestoreAnchor.chapterStart,
            committed: ReadingAnchor.chapterStart(event.section),
          ),
        );
      case SeamlessSectionEntered():
        return ReadingPositionTransition(
          s._copy(
            generation: s.generation + 1,
            section: event.section,
            target: ReaderRestoreAnchor.chapterStart,
            committed: ReadingAnchor.chapterStart(event.section),
          ),
        );
      case DocumentRequested():
        return ReadingPositionTransition(s._copy(awaitingDocument: true));
      case DocumentLoadEnded():
        return ReadingPositionTransition(s._copy(awaitingDocument: false));
      case RestoreFragmentConsumed():
        if (s.target.fragment == null) return ReadingPositionTransition(s);
        return ReadingPositionTransition(
          s._copy(target: s.target._withoutFragment()),
        );
      case RestoreCompleted():
        if (event.reportedGeneration != s.generation) {
          return ReadingPositionTransition(s, const <ReadingPositionEffect>[
            RestoreReceiptIgnored(),
          ]);
        }
        final bool revealed = !s.contentReady;
        return ReadingPositionTransition(
          s._copy(
            phase: const PositionIdle(),
            contentReady: true,
            everReady: true,
            awaitingDocument: false,
          ),
          <ReadingPositionEffect>[
            if (s.phase is PositionRestoring) const WatchdogDisarmed(),
            if (revealed) const ContentReadyChanged(true),
            RestoreSucceeded(
              surface: event.surface,
              revealed: revealed,
              receipt: event.receipt,
            ),
          ],
        );
      case RestoreAbandoned():
        // 失败只属于在飞的那一代：旧代的回执、恢复早已落定之后才到的失败（例如成功
        // 之后注入高亮抛错）都不是这次导航的结局。页面销毁例外：无论在不在飞都要
        // 解开页面侧的导航状态。
        final int? reported = event.reportedGeneration;
        final bool stale =
            (reported != null && reported != s.generation) ||
            (event.cause != RestoreAbandonCause.disposed &&
                s.phase is! PositionRestoring);
        if (stale) {
          return ReadingPositionTransition(s, const <ReadingPositionEffect>[
            RestoreReceiptIgnored(),
          ]);
        }
        return _abandon(s, event.cause);
      case RestoreWatchdogExpired():
        final ReadingPositionPhase phase = s.phase;
        if (phase is! PositionRestoring ||
            phase.watchdogDeadline.isAfter(event.now)) {
          return ReadingPositionTransition(s);
        }
        return _abandon(s, RestoreAbandonCause.watchdogExpired);
      case EngineLost():
        final ReadingPositionState lost = s._copy(
          engineEpoch: s.engineEpoch + 1,
        );
        if (s.phase is! PositionRestoring) {
          return ReadingPositionTransition(lost);
        }
        return _abandon(lost, RestoreAbandonCause.engineLost);
      case ViewportSampled():
        return _viewportSample(s, event);
      case CueSampled():
        final ReadingAnchor anchor = event.anchor;
        return ReadingPositionTransition(
          s._copy(committed: anchor),
          <ReadingPositionEffect>[?_persistIfMoved(s, anchor)],
        );
      case ProgrammaticScrollIssued():
        return ReadingPositionTransition(
          s._copy(settleUntil: event.now.add(settleWindow)),
        );
      case ScrollReported():
        return _scrollReported(s, event);
      case ScrollThrottleElapsed():
        return _scrollSampleStep(
          s._copy(sampling: s.sampling._copy(throttleArmed: false)),
          event.now,
        );
      case ScrollSampleFinished():
        final ReadingPositionState done = s._copy(
          sampling: s.sampling._copy(inFlight: false, pending: false),
        );
        if (!s.sampling.pending) return ReadingPositionTransition(done);
        return _scrollSampleStep(done, event.now);
      case PersistIssued():
        return ReadingPositionTransition(s._copy(lastPersisted: event.anchor));
    }
  }

  static ReadingPositionTransition _beginRestore(
    ReadingPositionState s, {
    required DateTime now,
    required bool hidContent,
  }) {
    // BUG-438 / TODO-889：一次「内容未就绪」周期里看门狗只在第一次武装时开窗口；
    // 抖动（手柄连断 → inset 抖动 → 反复重导航）重复武装时保留仍在未来的截止时刻，
    // 不往后推，否则看门狗永远到不了点。
    final ReadingPositionPhase previous = s.phase;
    final DateTime deadline =
        previous is PositionRestoring && previous.watchdogDeadline.isAfter(now)
        ? previous.watchdogDeadline
        : now.add(restoreWatchdog);
    return ReadingPositionTransition(
      s._copy(
        phase: PositionRestoring(
          generation: s.generation,
          watchdogDeadline: deadline,
        ),
      ),
      <ReadingPositionEffect>[
        if (hidContent) const ContentReadyChanged(false),
        RestoreBegan(generation: s.generation),
        WatchdogArmed(deadline),
      ],
    );
  }

  static ReadingPositionTransition _abandon(
    ReadingPositionState s,
    RestoreAbandonCause cause,
  ) {
    // 页面销毁时的收尾不撤遮罩、不提示：页面已经不在了。
    final bool disposed = cause == RestoreAbandonCause.disposed;
    final bool revealed = !disposed && !s.contentReady;
    return ReadingPositionTransition(
      s._copy(
        phase: const PositionIdle(),
        contentReady: disposed ? s.contentReady : true,
        everReady: disposed ? s.everReady : true,
        awaitingDocument: false,
      ),
      <ReadingPositionEffect>[
        const WatchdogDisarmed(),
        if (revealed) const ContentReadyChanged(true),
        RestoreFailed(cause: cause, revealed: revealed),
      ],
    );
  }

  static ReadingPositionTransition _viewportSample(
    ReadingPositionState s,
    ViewportSampled event,
  ) {
    if (!s.trustsSample(event.token)) {
      return ReadingPositionTransition(s, const <ReadingPositionEffect>[
        ViewportSampleRejected(),
      ]);
    }
    final ExitProbe? exitProbe = event.exitProbe;
    if (exitProbe != null) {
      // TODO-718：退出 / 切后台的实时读可能撞上重排瞬时归零（stableProgress 回的是
      // **有效的 0**）。不变量：退出读不得用瞬时 ≈0 覆盖一个已知非章首的位置；用户真
      // 滚到章首时 live 采样早已把 committed 写成 ≈0，这里不会拦。播放中跟读另算。
      final double prior = s.committed?.progress ?? 0;
      if (exitProbe.continuousMode &&
          !exitProbe.audioPlaying &&
          event.progress <= chapterStartEpsilon &&
          prior > chapterStartEpsilon) {
        return ReadingPositionTransition(s, const <ReadingPositionEffect>[
          ViewportSampleRejected(transientZero: true),
        ]);
      }
    }
    // TODO-2603：恢复落定之后实时进度接管恢复目标——任何一次 WebView 重建都按当前
    // 阅读位置恢复，不会回到进章快照（章首）再被落库覆盖掉真实进度。
    final ReaderRestoreAnchor target = ReaderRestoreAnchor(
      progress: event.progress,
      charOffset: event.charOffset,
    );
    // BUG-3431：播放跟读 / 歌词模式下阅读位置归当前句所有，视口首字不是阅读位置。
    // 恢复目标照常跟随视口（重建 WebView 时视口回到它刚才的地方）。
    if (event.cueOwnsPosition) {
      return ReadingPositionTransition(
        s._copy(target: target),
        const <ReadingPositionEffect>[ViewportSampleAccepted(committed: false)],
      );
    }
    final ReadingAnchor anchor = ReadingAnchor(
      section: s.section,
      progress: event.progress,
      charOffset: event.charOffset,
    );
    return ReadingPositionTransition(
      s._copy(target: target, committed: anchor),
      <ReadingPositionEffect>[
        const ViewportSampleAccepted(committed: true),
        // 退出读之后紧跟着就是同步 flush，不再排防抖落库。
        if (exitProbe == null) ?_persistIfMoved(s, anchor),
      ],
    );
  }

  /// 防抖落库的判据：恢复在飞不落（目标锚还没落定）；与上次落库同章且分数差小于
  /// [persistEpsilon] 不落。
  static PersistScheduled? _persistIfMoved(
    ReadingPositionState s,
    ReadingAnchor anchor,
  ) {
    if (s.phase is PositionRestoring) return null;
    final ReadingAnchor? last = s.lastPersisted;
    if (last != null &&
        last.section == anchor.section &&
        (anchor.progress - last.progress).abs() < persistEpsilon) {
      return null;
    }
    return PersistScheduled(anchor);
  }

  static ReadingPositionTransition _scrollReported(
    ReadingPositionState s,
    ScrollReported event,
  ) {
    // settle 窗内的 scroll 是程序化滚动的重排尾沿，丢掉；但窗里也可能混着用户紧接
    // 着的真实翻页（BUG-2227），所以窗关之后补采一次。
    final DateTime? settleUntil = s.settleUntil;
    if (settleUntil != null && event.now.isBefore(settleUntil)) {
      return ReadingPositionTransition(s, <ReadingPositionEffect>[
        ScrollSampleDeferredPastSettle(settleUntil),
      ]);
    }
    // 恢复在飞（程序化滚到锚点）、歌词模式（正文停着，它的滚动不是阅读位置）、内容
    // 未就绪、控制器已释放，都不采样。
    if (!s.contentReady ||
        s.phase is! PositionIdle ||
        event.lyricsMode ||
        !event.controllerAvailable) {
      return ReadingPositionTransition(s, const <ReadingPositionEffect>[
        ScrollIgnored(),
      ]);
    }
    return _scrollSampleStep(s, event.now);
  }

  /// BUG-380 + 卡死修复：滚动触发的采样「在飞合并 + 时间节流」。在飞时再来的只记
  /// pending，飞完补一次；距上次不足 [scrollSampleThrottle] 时排一个尾沿（已排就不
  /// 重排），保证停住后的最终位置一定被采到。
  static ReadingPositionTransition _scrollSampleStep(
    ReadingPositionState s,
    DateTime now,
  ) {
    final ScrollSampling sampling = s.sampling;
    if (sampling.inFlight) {
      return ReadingPositionTransition(
        s._copy(sampling: sampling._copy(pending: true)),
        const <ReadingPositionEffect>[ScrollSampleCoalesced()],
      );
    }
    final DateTime? last = sampling.lastSampledAt;
    if (last != null) {
      final DateTime due = last.add(scrollSampleThrottle);
      if (now.isBefore(due)) {
        if (sampling.throttleArmed) return ReadingPositionTransition(s);
        return ReadingPositionTransition(
          s._copy(sampling: sampling._copy(throttleArmed: true)),
          <ReadingPositionEffect>[ScrollSampleThrottled(due)],
        );
      }
    }
    return ReadingPositionTransition(
      s._copy(
        sampling: sampling._copy(
          inFlight: true,
          throttleArmed: false,
          lastSampledAt: now,
        ),
      ),
      <ReadingPositionEffect>[
        if (sampling.throttleArmed) const ScrollThrottleCancelled(),
        const ScrollSampleNow(),
      ],
    );
  }
}

/// 一次 [ReadingPositionMachine.reduce] 的结果。
@immutable
final class ReadingPositionTransition {
  const ReadingPositionTransition(
    this.state, [
    this.effects = const <ReadingPositionEffect>[],
  ]);

  final ReadingPositionState state;
  final List<ReadingPositionEffect> effects;
}

// ── 值类型 ───────────────────────────────────────────────────────────────

/// 交给引擎的恢复目标：进章 / 重载 / 重建 WebView 时 JS 滚到这里。
///
/// - [progress]：章内分数（粗粒度），没有精确锚时用它。
/// - [charOffset]：章内绝对字符偏移的精确锚（BUG-162），-1 = 无。
/// - [charOffsetEnd]：带句尾的跳转（收藏句、卡片来源回跳）的句尾偏移（BUG-461），
///   -1 = 无。只属于发起它的那次导航，任何别的导航都复位（TODO-1308 问题②）。
/// - [fragment]：内链跳转的锚 id；注入一次即消费（[RestoreFragmentConsumed]）。
@immutable
final class ReaderRestoreAnchor {
  const ReaderRestoreAnchor({
    required this.progress,
    required this.charOffset,
    this.charOffsetEnd = -1,
    this.fragment,
  });

  static const ReaderRestoreAnchor chapterStart = ReaderRestoreAnchor(
    progress: 0,
    charOffset: -1,
  );

  final double progress;
  final int charOffset;
  final int charOffsetEnd;
  final String? fragment;

  bool get isChapterStart =>
      charOffset < 0 && charOffsetEnd < 0 && fragment == null && progress <= 0;

  ReaderRestoreAnchor _withoutFragment() => ReaderRestoreAnchor(
    progress: progress,
    charOffset: charOffset,
    charOffsetEnd: charOffsetEnd,
  );

  @override
  bool operator ==(Object other) =>
      other is ReaderRestoreAnchor &&
      other.progress == progress &&
      other.charOffset == charOffset &&
      other.charOffsetEnd == charOffsetEnd &&
      other.fragment == fragment;

  @override
  int get hashCode =>
      Object.hash(progress, charOffset, charOffsetEnd, fragment);

  @override
  String toString() =>
      'ReaderRestoreAnchor(progress: $progress, charOffset: $charOffset, '
      'charOffsetEnd: $charOffsetEnd, fragment: $fragment)';
}

/// 一个阅读位置：章号 + 章内分数 + 章内精确字符偏移（-1 = 无精确锚）。落库映射到
/// `reader_positions.section_index` / `norm_char_offset` / `char_offset`。
@immutable
final class ReadingAnchor {
  const ReadingAnchor({
    required this.section,
    required this.progress,
    this.charOffset = -1,
  });

  const ReadingAnchor.chapterStart(this.section)
    : progress = 0,
      charOffset = -1;

  final int section;
  final double progress;
  final int charOffset;

  @override
  bool operator ==(Object other) =>
      other is ReadingAnchor &&
      other.section == section &&
      other.progress == progress &&
      other.charOffset == charOffset;

  @override
  int get hashCode => Object.hash(section, progress, charOffset);

  @override
  String toString() =>
      'ReadingAnchor(section: $section, progress: $progress, '
      'charOffset: $charOffset)';
}

/// 取样那一刻的文档身份：代际（导航 / 重载 / 无缝换章各 +1）、章号、引擎实例
/// （WebView 挂上 / 丢失各 +1）。JS 往返回来时三者有一个变了，样本就作废。
typedef PositionSampleToken = ({int generation, int section, int engineEpoch});

/// 滚动回传的采样调度状态（见 [ReadingPositionMachine._scrollSampleStep]）。
@immutable
final class ScrollSampling {
  const ScrollSampling({
    this.inFlight = false,
    this.pending = false,
    this.throttleArmed = false,
    this.lastSampledAt,
  });

  final bool inFlight;
  final bool pending;
  final bool throttleArmed;
  final DateTime? lastSampledAt;

  ScrollSampling _copy({
    bool? inFlight,
    bool? pending,
    bool? throttleArmed,
    DateTime? lastSampledAt,
  }) => ScrollSampling(
    inFlight: inFlight ?? this.inFlight,
    pending: pending ?? this.pending,
    throttleArmed: throttleArmed ?? this.throttleArmed,
    lastSampledAt: lastSampledAt ?? this.lastSampledAt,
  );
}

/// 恢复失败的来由。除 [watchdogExpired] 外都是有明确信号的失败。
enum RestoreAbandonCause {
  /// JS 引擎初始化 / 初次恢复链抛错，引擎自己回报（`onRestoreFailed`）。
  jsReportedFailure,

  /// 主框架文档装载失败（`loadUrl` 抛错、`onReceivedError` 命中当前文档）。
  documentLoadFailed,

  /// 文档装上了，但往里注入引擎（setup 脚本）抛错。
  engineInstallFailed,

  /// WebView 渲染进程死亡（`onRenderProcessGone` / `onWebContentProcessDidTerminate`）。
  engineLost,

  /// 看门狗到点：引擎一直没说话（见 [ReadingPositionMachine.restoreWatchdog]）。
  watchdogExpired,

  /// 页面销毁时还在飞。
  disposed,
}

/// 恢复落地的是哪种文档：正文章节（`onRestoreComplete`）还是图片双页（`spreadReady`）。
enum RestoreSurface { chapterDocument, spread }

/// 三条两阶段重锚（begin 采锚置旗 → settle → commit 滚回清旗）的种类。
enum ReanchorKind {
  /// 运行中改界面缩放（TODO-693），只连续模式。
  uiScale,

  /// 恢复完成那一刻（TODO-718），只连续模式；调用点恰在恢复刚落定时。
  restore,

  /// 改字号 / 字体 / 主题（TODO-736），两种排版模式都要。
  style,
}

/// 退出 / 切后台那次实时读的上下文（判重排瞬时归零用）。
@immutable
final class ExitProbe {
  const ExitProbe({required this.continuousMode, required this.audioPlaying});

  final bool continuousMode;
  final bool audioPlaying;
}

// ── 状态 ─────────────────────────────────────────────────────────────────

sealed class ReadingPositionPhase {
  const ReadingPositionPhase();
}

/// 没有恢复在飞。
final class PositionIdle extends ReadingPositionPhase {
  const PositionIdle();
}

/// 一次恢复在飞。
final class PositionRestoring extends ReadingPositionPhase {
  const PositionRestoring({
    required this.generation,
    required this.watchdogDeadline,
  });

  final int generation;
  final DateTime watchdogDeadline;
}

@immutable
final class ReadingPositionState {
  const ReadingPositionState._({
    required this.section,
    required this.generation,
    required this.engineEpoch,
    required this.phase,
    required this.contentReady,
    required this.everReady,
    required this.awaitingDocument,
    required this.target,
    required this.committed,
    required this.lastPersisted,
    required this.settleUntil,
    required this.sampling,
  });

  static const ReadingPositionState initial = ReadingPositionState._(
    section: 0,
    generation: 0,
    engineEpoch: 0,
    phase: PositionIdle(),
    contentReady: false,
    everReady: false,
    awaitingDocument: false,
    target: ReaderRestoreAnchor.chapterStart,
    committed: null,
    lastPersisted: null,
    settleUntil: null,
    sampling: ScrollSampling(),
  );

  /// WebView 里当前文档的章号。
  final int section;

  /// 导航代际：作废上一代的恢复回执、精确定位与章内异步续作。
  final int generation;

  /// 引擎实例代次（WebView 挂上 / 丢失各 +1）。
  final int engineEpoch;

  final ReadingPositionPhase phase;

  /// 正文可见（加载遮罩已撤）。
  final bool contentReady;

  /// 本次会话里内容至少就绪过一次（底栏预留、退出 flush 的前提）。
  final bool everReady;

  /// 我们自己发起的 `loadUrl` 还没回 `onLoadStop`：期间 WebView 的导航一律放行。
  final bool awaitingDocument;

  /// 交给引擎的恢复目标。
  final ReaderRestoreAnchor target;

  /// 最近一次可信的阅读位置（防抖落库、退出 flush、跳转历史、会话快照都读它）。
  /// null = 本次会话还没有位置。
  final ReadingAnchor? committed;

  /// 上一次发出落库的位置（落库去重）。
  final ReadingAnchor? lastPersisted;

  /// 程序化滚动 settle 窗的截止时刻；窗外为过去时刻或 null。
  final DateTime? settleUntil;

  final ScrollSampling sampling;

  bool get restoreInFlight => phase is PositionRestoring;

  PositionSampleToken get sampleToken =>
      (generation: generation, section: section, engineEpoch: engineEpoch);

  /// 取自 [token] 的视口样本可不可信：同一份文档（代际 + 章号 + 引擎实例都没变：
  /// JS 往返期间可能翻章、重载或换了 WebView，A → B → A 与同章重载都要拦）、没有
  /// 恢复在飞、内容已就绪（BUG-2399：恢复落定前晚到的样本不得写进恢复锚）。
  bool trustsSample(PositionSampleToken token) =>
      token == sampleToken && phase is PositionIdle && contentReady;

  /// [section] 章里最近的可信位置；本章还没有位置时是章首。
  ReadingAnchor committedIn(int section) {
    final ReadingAnchor? anchor = committed;
    if (anchor != null && anchor.section == section) return anchor;
    return ReadingAnchor.chapterStart(section);
  }

  /// 退出 / 销毁 / 渲染进程死亡时要落库的位置；内容从没就绪过（书根本没打开成）
  /// 或还没有位置时为 null。
  ReadingAnchor? get flushAnchor => everReady ? committed : null;

  /// 三条两阶段重锚的门控真值表（TODO-693 / 718 / 736 B-1）：控制器在、内容就绪；
  /// 缩放重锚还要求没有恢复在飞（恢复期程序化滚动中不重锚）；缩放与恢复重锚只在
  /// 连续模式（分页有 snap / lock 保护，样式重锚两种模式都要）。恢复重锚的调用点
  /// 恰在恢复刚落定那一刻，不看在飞。
  bool mayReanchor(
    ReanchorKind kind, {
    required bool controllerAvailable,
    required bool continuousMode,
  }) {
    if (!controllerAvailable || !contentReady) return false;
    return switch (kind) {
      ReanchorKind.uiScale => !restoreInFlight && continuousMode,
      ReanchorKind.restore => continuousMode,
      ReanchorKind.style => true,
    };
  }

  ReadingPositionState _copy({
    int? section,
    int? generation,
    int? engineEpoch,
    ReadingPositionPhase? phase,
    bool? contentReady,
    bool? everReady,
    bool? awaitingDocument,
    ReaderRestoreAnchor? target,
    ReadingAnchor? committed,
    ReadingAnchor? lastPersisted,
    DateTime? settleUntil,
    ScrollSampling? sampling,
  }) => ReadingPositionState._(
    section: section ?? this.section,
    generation: generation ?? this.generation,
    engineEpoch: engineEpoch ?? this.engineEpoch,
    phase: phase ?? this.phase,
    contentReady: contentReady ?? this.contentReady,
    everReady: everReady ?? this.everReady,
    awaitingDocument: awaitingDocument ?? this.awaitingDocument,
    target: target ?? this.target,
    committed: committed ?? this.committed,
    lastPersisted: lastPersisted ?? this.lastPersisted,
    settleUntil: settleUntil ?? this.settleUntil,
    sampling: sampling ?? this.sampling,
  );
}

// ── 事件 ─────────────────────────────────────────────────────────────────

sealed class ReadingPositionEvent {
  const ReadingPositionEvent();
}

/// 开书起点定下来了（书签 / 存档 / 音频 cue 三条分支都经这里）。引擎还没挂上，
/// 不进入恢复态；恢复目标与可信位置一次写齐（BUG-2328：只写一半会让上一条分支
/// 残留的精确锚把视口拽回旧位置）。
final class ResumePointChosen extends ReadingPositionEvent {
  const ResumePointChosen({
    required this.section,
    required this.progress,
    this.charOffset = -1,
    this.charOffsetEnd = -1,
  });

  final int section;
  final double progress;
  final int charOffset;
  final int charOffsetEnd;
}

/// 一次导航 / 同章重载开始：代际 +1，换文档章号与恢复目标，遮罩挂上，进入恢复态。
/// 可信位置同时换成目标（进章那一刻用户「在」目标处）。
final class NavigationStarted extends ReadingPositionEvent {
  const NavigationStarted({
    required this.section,
    required this.target,
    required this.now,
  });

  final int section;
  final ReaderRestoreAnchor target;
  final DateTime now;
}

/// WebView 创建好了、开始装首个文档：进入恢复态（代际不变，引擎实例 +1）。
final class EngineAttached extends ReadingPositionEvent {
  const EngineAttached({required this.now});

  final DateTime now;
}

/// 目标章是被吸收的单图片章，重定向到宿主文本章章首（TODO-1128）。
final class SectionRedirected extends ReadingPositionEvent {
  const SectionRedirected({required this.section});

  final int section;
}

/// 连续模式无缝衔接的软换章：JS 已经把下一章接在下面，不重新装文档、不进恢复态，
/// 只换章号与代际，位置落在新章章首。
final class SeamlessSectionEntered extends ReadingPositionEvent {
  const SeamlessSectionEntered({required this.section});

  final int section;
}

/// 发起了一次 `loadUrl`。
final class DocumentRequested extends ReadingPositionEvent {
  const DocumentRequested();
}

/// `onLoadStop`（或 `loadUrl` 抛错）：自己发起的装载结束。
final class DocumentLoadEnded extends ReadingPositionEvent {
  const DocumentLoadEnded();
}

/// 恢复目标里的 fragment 已随 setup 脚本交给引擎。
final class RestoreFragmentConsumed extends ReadingPositionEvent {
  const RestoreFragmentConsumed();
}

/// 引擎回执：这一代的恢复落定了。旧代的回执被忽略（[RestoreReceiptIgnored]）。
final class RestoreCompleted extends ReadingPositionEvent {
  const RestoreCompleted({
    required this.reportedGeneration,
    this.surface = RestoreSurface.chapterDocument,
    this.receipt,
  });

  final int reportedGeneration;
  final RestoreSurface surface;

  /// 回执随带的数据（引擎侧的性能快照等），原样交回 [RestoreSucceeded.receipt]。
  final Object? receipt;
}

/// 这一代的恢复失败了。[reportedGeneration] 为 null 表示信号不带代际（来自 Dart
/// 侧，天然属于当前代）。
final class RestoreAbandoned extends ReadingPositionEvent {
  const RestoreAbandoned({required this.cause, this.reportedGeneration});

  final RestoreAbandonCause cause;
  final int? reportedGeneration;
}

/// 看门狗计时器到点。截止时刻以状态里的为准（计时器只负责叫醒）。
final class RestoreWatchdogExpired extends ReadingPositionEvent {
  const RestoreWatchdogExpired({required this.now});

  final DateTime now;
}

/// WebView 渲染进程死亡，控制器作废。
final class EngineLost extends ReadingPositionEvent {
  const EngineLost();
}

/// 一份视口样本回来了（`stableProgressInvocation`）。[token] 是发起 JS 往返前取的
/// [ReadingPositionState.sampleToken]。[exitProbe] 非 null = 退出 / 切后台的实时读
/// （不排防抖落库，紧跟着就是同步 flush）。
final class ViewportSampled extends ReadingPositionEvent {
  const ViewportSampled({
    required this.token,
    required this.progress,
    required this.charOffset,
    required this.cueOwnsPosition,
    this.exitProbe,
  });

  final PositionSampleToken token;
  final double progress;
  final int charOffset;

  /// 播放跟读 / 歌词模式下当前句映射得出位置：位置归当前句（BUG-3431）。
  final bool cueOwnsPosition;
  final ExitProbe? exitProbe;
}

/// 当前句映射出的位置（跟读 reveal、歌词模式、退出时的歌词态）。
final class CueSampled extends ReadingPositionEvent {
  const CueSampled({required this.anchor});

  final ReadingAnchor anchor;
}

/// 发起了一次程序化滚动（重锚提交、跟读 reveal、跟读翻页）：开 settle 窗。
final class ProgrammaticScrollIssued extends ReadingPositionEvent {
  const ProgrammaticScrollIssued({required this.now});

  final DateTime now;
}

/// JS 回传了一次滚动。
final class ScrollReported extends ReadingPositionEvent {
  const ScrollReported({
    required this.now,
    required this.lyricsMode,
    required this.controllerAvailable,
  });

  final DateTime now;
  final bool lyricsMode;
  final bool controllerAvailable;
}

/// 采样节流的尾沿计时器到点。
final class ScrollThrottleElapsed extends ReadingPositionEvent {
  const ScrollThrottleElapsed({required this.now});

  final DateTime now;
}

/// 一次滚动触发的采样做完了（不论成败）。
final class ScrollSampleFinished extends ReadingPositionEvent {
  const ScrollSampleFinished({required this.now});

  final DateTime now;
}

/// 页面真的发出了一次落库（防抖到点或 flush）。
final class PersistIssued extends ReadingPositionEvent {
  const PersistIssued({required this.anchor});

  final ReadingAnchor anchor;
}

// ── 效果 ─────────────────────────────────────────────────────────────────

sealed class ReadingPositionEffect {
  const ReadingPositionEffect();
}

/// 遮罩挂上 / 撤下（页面重建）。
final class ContentReadyChanged extends ReadingPositionEffect {
  const ContentReadyChanged(this.ready);

  final bool ready;
}

/// 进入恢复态（新的一代）：上一代的等待方作废，换新的等待句柄。
final class RestoreBegan extends ReadingPositionEffect {
  const RestoreBegan({required this.generation});

  final int generation;
}

/// 武装 / 重设看门狗计时器到 [deadline]。
final class WatchdogArmed extends ReadingPositionEffect {
  const WatchdogArmed(this.deadline);

  final DateTime deadline;
}

final class WatchdogDisarmed extends ReadingPositionEffect {
  const WatchdogDisarmed();
}

/// 恢复成功落地。[revealed] = 这一刻遮罩才撤（首帧 / 跨章），不是同章重恢复。
final class RestoreSucceeded extends ReadingPositionEffect {
  const RestoreSucceeded({
    required this.surface,
    required this.revealed,
    this.receipt,
  });

  final RestoreSurface surface;
  final bool revealed;
  final Object? receipt;
}

/// 恢复失败收尾。[revealed] = 遮罩因此撤下（要提示用户）。
final class RestoreFailed extends ReadingPositionEffect {
  const RestoreFailed({required this.cause, required this.revealed});

  final RestoreAbandonCause cause;
  final bool revealed;
}

/// 回执不属于当前代，丢弃。
final class RestoreReceiptIgnored extends ReadingPositionEffect {
  const RestoreReceiptIgnored();
}

/// 样本被采纳。[committed] = 写进了可信位置（false：位置归当前句，只跟随了恢复目标）。
final class ViewportSampleAccepted extends ReadingPositionEffect {
  const ViewportSampleAccepted({required this.committed});

  final bool committed;
}

/// 样本不可信，什么都不写。[transientZero] = 退出读撞上重排瞬时归零。
final class ViewportSampleRejected extends ReadingPositionEffect {
  const ViewportSampleRejected({this.transientZero = false});

  final bool transientZero;
}

/// 排一次防抖落库（同一时刻只留最后一次）。
final class PersistScheduled extends ReadingPositionEffect {
  const PersistScheduled(this.anchor);

  final ReadingAnchor anchor;
}

/// 滚动回传落在 settle 窗内：丢掉，窗关（[until]）之后补采一次。
final class ScrollSampleDeferredPastSettle extends ReadingPositionEffect {
  const ScrollSampleDeferredPastSettle(this.until);

  final DateTime until;
}

/// 滚动回传不采样（恢复在飞 / 歌词 / 未就绪 / 控制器释放）。
final class ScrollIgnored extends ReadingPositionEffect {
  const ScrollIgnored();
}

/// 采样在飞，本次合并进飞完后的补采。
final class ScrollSampleCoalesced extends ReadingPositionEffect {
  const ScrollSampleCoalesced();
}

/// 节流：在 [at] 排一个尾沿计时器（到点发 [ScrollThrottleElapsed]）。
final class ScrollSampleThrottled extends ReadingPositionEffect {
  const ScrollSampleThrottled(this.at);

  final DateTime at;
}

/// 取消已排的节流尾沿（这次直接采了）。
final class ScrollThrottleCancelled extends ReadingPositionEffect {
  const ScrollThrottleCancelled();
}

/// 现在采样（做完发 [ScrollSampleFinished]）。
final class ScrollSampleNow extends ReadingPositionEffect {
  const ScrollSampleNow();
}
