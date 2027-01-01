import 'dart:async';

import 'package:fushi/src/media/manga/manga_spread_model.dart';
import 'package:fushi/src/media/manga/manga_spread_position.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/manga/manga_progress_store.dart';

/// 漫画页交给 [MangaProgressRecorder] 的最小视图：这一刻在读哪本书的哪一章、
/// 屏上是不是一份可记进度的正文，以及「写完一页」之后要通知的旁路。
abstract interface class MangaProgressHost {
  /// 卡片来源回看（隔离会话）期间一笔进度都不写。
  bool get progressSuspended;

  /// 持久化书行的 uid；null = 库里没有这本书的持久行（在线阅读的内存兜底行不算），
  /// 位置与「已读完」都无处可落，整段跳过——不拿 bookKey / 现造 uid 兜底写孤儿行。
  String? get progressBookUid;

  /// 当前章在书架体系里的身份；非书架在线条目为 null。Kavita 回报、tracking 的
  /// 章末去重键都认它；章节式作品的章会话只在它与会话那一章一致时提交。
  String? get progressShelfChapterKey;

  /// 页面还挂着（State.mounted）：开章会话的异步读取回来、外部落地到达时先看它。
  bool get progressAlive;

  /// 屏上有装载好的正文（书行 + 载荷都在）；「本章未下载」/ 装载失败态没有进度可写。
  bool get progressHasContent;

  /// 当前是条漫（页内滚动记千分比）。
  bool get progressIsContinuous;

  /// 当前 spread 表（双页展开时「末页」看整屏）。
  List<MangaSpreadEntry> get progressSpreads;

  /// 当前载荷页数；没有载荷时为 0。
  int get progressPageCount;

  /// 当前屏的位置（页号 + 条漫页内滚动比例）。
  (int page, double fraction) get progressCurrentPosition;

  /// 当前载荷的末页是否等于整本读完：本地卷一个载荷就是整本，书架在线条目只有读到
  /// 阅读顺序上的最后一话才算（BUG-4356）。
  bool get progressPayloadEndCompletesBook;

  /// 一章的位置已落库：转发给 Kavita 等外部进度同步。
  void onChapterPageSaved(
    String shelfChapterKey,
    int page, {
    bool readToEnd = false,
  });

  /// 整本读完：写书行「已读完」。
  Future<void> markBookCompleted();

  /// 告诉 tracking 读进度变了（它自己去读状态）。
  void reportTrackingProgress();

  /// 别的写者落进来、会话裁决要跟过去：跳到 0 起的 [page]（条漫带页内 [fraction]）。
  void followProgressLanding(int page, double fraction);
}

/// 漫画阅读位置的唯一写入者。每本书只有一条写路径，都经会话（裁决 + 落地广播，BUG-5655）：
///
/// - 单章作品（本地卷、互联单卷，[BookProgressShape.hasBookLevel]）：书级进度仓
///   [ReaderProgressStore] 的会话（[openVolumeSession]）——它唯一那一章就是书级进度，
///   篇幅 / 读完标记作为附带写入随同一事务落那一章。
/// - 章节式作品：开着的那一章在章状态仓 [MangaProgressStore] 里的章会话
///   （[openChapterSession]）。
///
/// 别的写者（互联 / 云同步 / host 收 PUT / 重置 / Kavita / 作品页标记）落进来时按同一条
/// 裁决决定要不要跟过去：没翻过（还停在会话最后看见的那一页）就跟过去
/// （[MangaProgressHost.followProgressLanding]）；翻过就保持，下一次落库按同一规则胜出。
///
/// 翻页 / 滚动走 600ms debounce，退出 / 退后台 / renderer 死亡走 [flush]，换章前与读到
/// 章末走 [saveCurrentChapter]，三条路都经同一个 [_writeChapter]。
final class MangaProgressRecorder {
  MangaProgressRecorder({
    required MangaProgressHost host,
    required FushiDatabase Function() database,
  }) : _host = host,
       _database = database;

  final MangaProgressHost _host;
  final FushiDatabase Function() _database;

  Timer? _debounce;
  int _lastSavedPage = -1;
  double _lastSavedFraction = -1;

  /// What this reading session already told tracking: `open`, and one
  /// `end:<chapter>` per chapter (or `end:` for a local volume) reached.
  final Set<String> _trackingReported = <String>{};

  /// 单章作品在书级进度仓里的写口（每次载入本地载荷时按现行书级进度重开）。章节式
  /// 作品为 null。
  ReaderProgressSession? _volumeSession;

  /// [_volumeSession] 那本单章作品唯一那一章的 key（本地卷 `kLocalVolumeChapterKey`、
  /// 互联单卷是对端 bookKey）：位置落库时篇幅 / 读完标记随同一事务写这一章。与会话
  /// 同生同灭。
  String? _volumeChapterKey;

  /// 正文还没装好时到达的外部落地：那时屏上没有位置可裁决，装好后（[restoreSaved]）再来。
  ReaderPosition? _deferredVolumeLanding;

  /// 章节式作品开着的那一章在章状态仓里的写口：每次开章按那一章现行状态重开。单章
  /// 作品为 null。
  MangaChapterSession? _chapterSession;

  /// [_chapterSession] 那一章的载荷已经呈现：之前到达的外部落地不跳页（会话基线不动，
  /// 没翻过的位置在下一次提交时照样让位给外部落地），屏上的页码也还不属于这一章。
  bool _chapterPresented = false;

  /// 开章时库里那一行的页（没有行为 null）。
  int? _openedChapterPage;

  /// 阅读器自己挑的落点与库里存的页不同（读完的章从头看、双页展开落到一屏的首页）时，
  /// 那个落点页：用户离开它之前不落库——站着没动不是进度，写下去会把存着的页改成落点，
  /// 下次同步再把它推出去。
  int? _landingPage;

  /// [jumpOnCommand] 刚跳到的页：随后落库的那一行就是它。
  int? _commandedPage;

  /// 按命令跳到当前章第 [page] 页（用户选了采用 Kavita 的进度），[jump] 确认到位返回 true，
  /// 调用方随后把这一页写进库。这不是用户翻的页：防抖里还没落库的旧位置作废，停着不动不落库
  /// （双页展开停在一屏的首页，写下去会把库里的页改掉）。没跳成则恢复原样。
  Future<bool> jumpOnCommand(int page, Future<bool> Function() jump) async {
    final int? landingBefore = _landingPage;
    _debounce?.cancel();
    _commandedPage = page;
    _landingPage = _shownFor(page);
    bool landed = false;
    try {
      return landed = await jump();
    } finally {
      if (!landed) {
        _commandedPage = null;
        _landingPage = landingBefore;
      }
    }
  }

  /// 跳到 [page] 之后屏上报的页：双页展开报那一屏的首页。
  int _shownFor(int page) {
    final List<MangaSpreadEntry> spreads = _host.progressSpreads;
    return spreads.isEmpty
        ? page
        : spreads[mangaSpreadIndexForPage(spreads, page)].pageIndices.first;
  }

  bool _stillAtLanding(int page) {
    if (_landingPage == null) return false;
    if (_landingPage == page) return true;
    _landingPage = null;
    return false;
  }

  /// 防抖和在途写入只属于发起时的进度会话。换章后即使又回到同一章也已换了会话。
  Object? get _session => _volumeSession ?? _chapterSession;

  bool _owns(Object session) =>
      identical(session, _session) &&
      (_volumeSession != null ||
          (_chapterPresented &&
              _chapterSession?.chapterKey == _host.progressShelfChapterKey));

  /// 载入本地载荷时（重）开书级会话：单章作品（[bookUid] 非 null 且 [shape] 是
  /// [MangaVolumeProgress]）开，其余关掉。[opened] 是开书此刻库里的书级进度（恢复来源
  /// 兼会话基线）。
  void openVolumeSession({
    required String? bookUid,
    required BookProgressShape shape,
    required ReaderPosition? opened,
  }) {
    _debounce?.cancel();
    _deferredVolumeLanding = null;
    unawaited(_volumeSession?.close());
    if (bookUid == null || shape is! MangaVolumeProgress) {
      _volumeSession = null;
      _volumeChapterKey = null;
      return;
    }
    _volumeChapterKey = shape.chapterKey;
    _volumeSession = ReaderProgressStore(_database()).openSession(
      bookUid,
      opened: opened,
      anchorOf: (ReaderPosition row) =>
          _anchor(mangaCharOffsetToWebtoonFraction(row.charOffset)),
      onExternalLanding: _onVolumeLanding,
    );
  }

  /// 开章：章节式作品给 [chapterKey] 开章会话（基线 = 库里现行那一行），单章作品不开
  /// （它的进度归书级会话）。换章先关上一章的会话。要先于起始页的读取开：先读起始页再
  /// 开会话，夹在中间的落地会被当成本机翻过页。
  Future<void> openChapterSession({
    required String bookUid,
    required BookProgressShape shape,
    required String chapterKey,
  }) async {
    _debounce?.cancel();
    unawaited(_chapterSession?.close());
    _chapterSession = null;
    _chapterPresented = false;
    _openedChapterPage = null;
    _landingPage = null;
    _commandedPage = null;
    if (bookUid.isEmpty || shape is! MangaChapteredProgress) return;
    final MangaProgressStore store = MangaProgressStore(_database());
    MangaChapterProgress? opened;
    try {
      opened = await store.chapter(bookUid: bookUid, chapterKey: chapterKey);
    } catch (e, stack) {
      ErrorLogService.instance.log('MangaFushiPage.openChapter', e, stack);
    }
    if (!_host.progressAlive) return;
    _openedChapterPage = opened?.page;
    _chapterSession = store.openChapterSession(
      bookUid: bookUid,
      chapterKey: chapterKey,
      opened: opened,
      fractionOf: (int stored) =>
          _chapterFraction(mangaCharOffsetToWebtoonFraction(stored)),
      onExternalLanding: _onChapterLanding,
    );
  }

  /// 章会话那一章的载荷呈现了（或没能呈现）：呈现之后外部落地才跳页、当前位置才提交。
  /// [resumed] = 落点是阅读器按续读规则挑的，不是用户点名的页。
  void markChapterPresented({required bool presented, bool resumed = false}) {
    _chapterPresented = presented;
    final int? opened = _openedChapterPage;
    if (!presented || !resumed || opened == null || opened < 0) return;
    final int landed = _host.progressCurrentPosition.$1;
    if (landed != opened) _landingPage = landed;
  }

  /// 开书 / 换章恢复位置后对齐「已落盘」基线：有存档时记下存档位置（站着不动退出不
  /// 重写），没有存档时置空（第一次 flush 就写）。
  void restoreSaved({int? page, double? fraction}) {
    _lastSavedPage = page ?? -1;
    _lastSavedFraction = fraction ?? -1;
    final ReaderPosition? deferred = _deferredVolumeLanding;
    _deferredVolumeLanding = null;
    // 调用方正在 setState 里换载荷，跳页等它收尾。
    if (deferred != null) scheduleMicrotask(() => _onVolumeLanding(deferred));
  }

  /// 卡片来源回看转正常阅读：作废回看期间的 debounce，下一次 flush 必写。
  void rearmAfterSourceReview() {
    _debounce?.cancel();
    _lastSavedPage = -1;
  }

  /// 翻页 / 滚动落定：600ms debounce，连续翻页 / 滚动只落最后一次。
  void schedule(int page, double fraction) {
    _debounce?.cancel();
    final Object? session = _session;
    if (session == null || _host.progressSuspended) return;
    _stillAtLanding(page); // 离开过落点就记下，翻回来也算翻过。
    _debounce = Timer(const Duration(milliseconds: 600), () {
      if (_owns(session)) unawaited(persist(page, fraction));
    });
  }

  /// 把还没落盘的当前位置写掉（debounce 里的那次提前到现在）。
  Future<void> flush() async {
    _debounce?.cancel();
    if (!_host.progressHasContent) return;
    final (int page, double fraction) = _host.progressCurrentPosition;
    if (page != _lastSavedPage ||
        (_host.progressIsContinuous && fraction != _lastSavedFraction)) {
      await persist(page, fraction);
    }
  }

  /// 写一次位置：翻到最后一页同时幂等写「已读完」（章级 readAt；读到整本末话再写书行）。
  Future<void> persist(int page, double fraction) async {
    if (_host.progressSuspended) return;
    final Object? session = _session;
    if (session == null || !_owns(session)) return;
    if (_stillAtLanding(page)) {
      _reportTracking(reachedEnd: false);
      return;
    }
    // 翻到最后一页 → 幂等写「已读完」（判据用总页数；双页展开看整屏，见
    // [mangaSpreadReachesLastPage]）。
    final int pageCount = _host.progressPageCount;
    final bool atLastPage = mangaSpreadReachesLastPage(
      _host.progressIsContinuous
          ? const <MangaSpreadEntry>[]
          : _host.progressSpreads,
      page,
      pageCount,
    );
    final bool saved = await _writeChapter(
      page: page,
      fraction: fraction,
      readAt: atLastPage ? DateTime.now().millisecondsSinceEpoch : null,
    );
    if (!saved || !_owns(session)) return;
    _lastSavedPage = page;
    _lastSavedFraction = fraction;
    // 「末页」是**当前载荷**的末页：其余章的末页只写上面的章级 readAt。
    if (atLastPage && _host.progressPayloadEndCompletesBook) {
      try {
        await _host.markBookCompleted();
      } catch (e, stack) {
        ErrorLogService.instance.log('MangaFushiPage.markCompleted', e, stack);
      }
    }
    if (_owns(session)) _reportTracking(reachedEnd: atLastPage);
  }

  /// 换章前落下当前章的位置；没装载正文（「本章未下载」态）就没有进度可写：写一行
  /// lastPage 0 会把这章的 updatedAt 推到最新，让作品页「继续阅读」误落到一章没读过
  /// 的上面。
  Future<void> saveCurrentChapter() async {
    if (_host.progressSuspended || !_host.progressHasContent) return;
    if (_host.progressShelfChapterKey == null) return;
    final (int page, double fraction) = _host.progressCurrentPosition;
    // 把上一章排队中的翻页（含章末判定）在切换身份之前落完。
    if (_debounce?.isActive ?? false) {
      _debounce?.cancel();
      await persist(page, fraction);
    } else if (!_stillAtLanding(page)) {
      await _writeChapter(page: page, fraction: fraction);
    }
  }

  /// 读到当前章的末尾（往后翻撞到章边界）：即使没有下一章（追到最新话），「读完了」
  /// 也必须记上，否则作品页永远显示未读。
  Future<void> markCurrentChapterRead() async {
    if (!_host.progressSuspended &&
        _host.progressHasContent &&
        _host.progressShelfChapterKey != null) {
      final (int page, double fraction) = _host.progressCurrentPosition;
      final bool saved = await _writeChapter(
        page: page,
        fraction: fraction,
        readAt: DateTime.now().millisecondsSinceEpoch,
        readToEnd: true,
      );
      if (saved) _reportTracking(reachedEnd: true);
    }
  }

  /// 唯一的写入点。返回位置是否在位（写进去了，或库里本来就是）；被裁决挡下（外部落地
  /// 更新、本页没翻过）时不写、返回 false。
  Future<bool> _writeChapter({
    required int page,
    required double fraction,
    int? readAt,
    bool readToEnd = false,
  }) async {
    final String? bookUid = _host.progressBookUid;
    final Object? session = _session;
    if (bookUid == null || session == null || !_owns(session)) return false;
    final int pageCount = _host.progressPageCount;
    final bool inPlace;
    try {
      inPlace = await _commit(
        bookUid: bookUid,
        page: page,
        fraction: fraction,
        pageCount: pageCount > 0 ? pageCount : null,
        readAt: readAt,
      );
    } catch (e, stack) {
      ErrorLogService.instance.log('MangaFushiPage._persistPosition', e, stack);
      return false;
    }
    if (!inPlace || !_owns(session)) return false;
    final String? shelfChapterKey = _host.progressShelfChapterKey;
    if (shelfChapterKey != null) {
      _host.onChapterPageSaved(shelfChapterKey, page, readToEnd: readToEnd);
    }
    return true;
  }

  /// 落一次进度，返回位置是否在位。
  ///
  /// - 单章作品：经书级会话，篇幅 / 读完标记作为附带写入随同一事务落那一章；被裁决挡下时
  ///   一并不写。
  /// - 章节式作品：当前章经章会话；没有当前章的会话（章下标越界）、会话那一章的载荷还没
  ///   呈现、会话那一章不是当前章时不写。
  ///
  /// 进度口径：页码 0 起；webtoon 记页内滚动千分比（0..1000），恢复时换算回 fraction；
  /// 翻页记 0（页首）。-1 只由「重置阅读状态」写（书架据此认「未读」，
  /// [isPageBasedResetPosition]），阅读器从不写它。[readAt] 只在读完时传。
  Future<bool> _commit({
    required String bookUid,
    required int page,
    required double fraction,
    int? pageCount,
    int? readAt,
  }) async {
    final ReaderProgressSession? session = _volumeSession;
    final String? volumeChapterKey = _volumeChapterKey;
    if (session != null && volumeChapterKey != null) {
      final FushiDatabase db = _database();
      final ReaderProgressOutcome outcome = await session.commit(
        sectionIndex: page,
        normCharOffset: 0,
        charAnchor: _anchor(fraction),
        alongside: () => db.updateMangaChapterExtent(
          bookUid: bookUid,
          chapterKey: volumeChapterKey,
          pageCount: pageCount,
          readAt: readAt,
        ),
      );
      return outcome.inPlace;
    }
    final MangaChapterSession? chapterSession = _chapterSession;
    // 会话那一章的载荷还没呈现：屏上的页码还属于上一章，不是这一章的位置。
    if (chapterSession == null ||
        !_chapterPresented ||
        chapterSession.bookUid != bookUid ||
        chapterSession.chapterKey != _host.progressShelfChapterKey) {
      return false;
    }
    final MangaChapterCommitOutcome outcome = await chapterSession.commit(
      page: page,
      fraction: _chapterFraction(fraction),
      pageCount: pageCount,
      readAt: readAt,
    );
    return outcome.inPlace;
  }

  /// 这一页上的精确锚：webtoon / 连续模式是页内滚动千分比（同一张长图里滚动只体现在
  /// 这里，分数坐标恒 0），翻页模式恒 0。落库与外部落地的裁决用同一个完整位置；库里的
  /// 行经会话的 anchorOf 按同一个函数换到这里（无锚行 = 页首 = 千分比 0），与恢复时
  /// 跳到的位置一致。
  ReaderCharAnchor _anchor(double fraction) =>
      ReaderCharAnchor.exact(_chapterFraction(fraction));

  /// 章状态的偏移列在当前模式下的值：webtoon / 连续模式是页内滚动千分比，翻页恒 0。落库
  /// 与外部落地的裁决用同一个函数（库里的行经会话按它换到这里）。
  int _chapterFraction(double fraction) => _host.progressIsContinuous
      ? mangaWebtoonFractionToCharOffset(fraction)
      : 0;

  /// 别的写者落到本书的书级位置（单章作品）：按进度仓的同一条裁决，没翻过就跟过去；
  /// 翻过就保持。会话只给单章作品开，载荷就是整本，书级位置的页码就是载荷里的页码。
  /// 来源回看态不跳（基线不动，没翻过的位置照样让位给外部落地）。
  void _onVolumeLanding(ReaderPosition landed) {
    final ReaderProgressSession? session = _volumeSession;
    if (session == null || !_host.progressAlive || _host.progressSuspended) {
      return;
    }
    if (!_host.progressHasContent) {
      _deferredVolumeLanding = landed;
      return;
    }
    final (int page, double fraction) = _host.progressCurrentPosition;
    final ReaderSessionVerdict verdict = session.reconcile(
      landed,
      sectionIndex: page,
      normCharOffset: 0,
      charAnchor: _anchor(fraction),
    );
    if (verdict != ReaderSessionVerdict.keepCurrent) return;
    if (landed.sectionIndex < 0 ||
        landed.sectionIndex >= _host.progressPageCount) {
      return;
    }
    final double landedFraction = _host.progressIsContinuous
        ? mangaCharOffsetToWebtoonFraction(landed.charOffset)
        : 0;
    session.follow(landed);
    _lastSavedPage = landed.sectionIndex;
    _lastSavedFraction = landedFraction;
    _host.followProgressLanding(landed.sectionIndex, landedFraction);
  }

  /// 别的写者落到当前章的状态（章节式作品）：按章状态仓的同一条裁决，没翻过就跟过去；
  /// 翻过就保持。载荷还没呈现、来源回看态不跳。
  void _onChapterLanding(MangaChapterProgress landed) {
    final MangaChapterSession? session = _chapterSession;
    if (session == null ||
        !_host.progressAlive ||
        !_chapterPresented ||
        _host.progressSuspended) {
      return;
    }
    final (int page, double fraction) = _host.progressCurrentPosition;
    if (landed.page == _commandedPage) {
      _commandedPage = null;
      if (_stillAtLanding(page)) {
        // 已经按命令停在这一页了，不必再跳。
        _followTo(session, landed);
        return;
      }
    }
    final ReaderSessionVerdict verdict = session.reconcile(
      landed,
      page: page,
      fraction: _chapterFraction(fraction),
    );
    if (verdict != ReaderSessionVerdict.keepCurrent) return;
    if (landed.page < 0 || landed.page >= _host.progressPageCount) return;
    _host.followProgressLanding(landed.page, _followTo(session, landed));
  }

  /// 会话跟到外部落地的 [landed]，返回它在当前模式下的页内滚动比例。
  double _followTo(MangaChapterSession session, MangaChapterProgress landed) {
    final double fraction = _host.progressIsContinuous
        ? mangaCharOffsetToWebtoonFraction(landed.fraction)
        : 0;
    session.follow(landed);
    // 双页展开跳过去停在那一屏的首页：和开章落点一样，不是用户翻的。
    final int shown = _shownFor(landed.page);
    _landingPage = shown == landed.page ? null : shown;
    _lastSavedPage = landed.page;
    _lastSavedFraction = fraction;
    return fraction;
  }

  /// Tells tracking about the read state after a page save: once when reading
  /// starts (a local volume N then counts N-1 volumes as read) and once per
  /// chapter or volume end reached. Tracking reads the state itself.
  void _reportTracking({required bool reachedEnd}) {
    final String key = reachedEnd
        ? 'end:${_host.progressShelfChapterKey ?? ''}'
        : 'open';
    if (!_trackingReported.add(key)) return;
    // Reaching an end also counts as having started.
    _trackingReported.add('open');
    _host.reportTrackingProgress();
  }

  void dispose() {
    _debounce?.cancel();
    unawaited(_volumeSession?.close());
    unawaited(_chapterSession?.close());
    _volumeSession = null;
    _chapterSession = null;
  }
}
