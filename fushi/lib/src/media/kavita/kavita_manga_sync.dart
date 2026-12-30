/// Kavita 漫画（`OnlineMangaRuntimeKind.kavita`）的阅读进度双向同步：
/// 开章时拉取 + 阅读中推送。模板是 `kavita_epub_sync.dart`。
///
/// 位置映射（**无损**）：一个 Kavita chapter 就是 Fushi 的一章（章 key = Kavita
/// chapterId 的十进制串），两侧页号都是 0 起；本地章进度在 `manga_chapter_states`
/// （`lastPage` / `updatedAt`）。
///
/// 「上次成功同步时刻」没有现成列可放（`manga_chapter_states` 无此列，且不改
/// schema），所以落在设备本地偏好 [kKavitaMangaSyncStatePref]（JSON：
/// `"<bookUid>|<chapterKey>" → {"at": epoch 毫秒, "page": 两侧一致的页}`），见
/// [KavitaMangaSyncStampStore]。它不含任何凭据或 URL，只有书 uid、章 key、时刻与页号。
///
/// 流程：
/// 1. [KavitaMangaSyncSession.attach] 在阅读器读章进度**之前**调用：拉服务器进度 →
///    与本地章进度按 `resolveKavitaProgress` 决策 → 采用服务器（写本地章进度，
///    阅读器随后按章进度自然落到那一页）/ 推本地 / 冲突时询问 / 不动。拉取有短
///    超时，离线直接放行，不卡开章；服务器不可达会被 [KavitaReachability] 记住，
///    之后开章 / 换章不再等这次拉取（后台照发），直到服务器对任何一个请求答上话；
/// 2. 阅读中每次章进度落库后调 [KavitaMangaSyncSession.onPageSaved]，由
///    `KavitaProgressSync` 防抖上报，读到最后一页推成功后标已读；
/// 3. 换章 / 关书时 [KavitaMangaSyncSession.close]：限时 flush 再释放。
///
/// 非 Kavita 条目、服务器未配置 / 已停用、章 key 不是 chapterId 时 attach 返回
/// null，阅读器按普通在线章处理。
library;

import 'dart:async';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/kavita/kavita_api.dart';
import 'package:fushi_engine/media/kavita/kavita_models.dart';
import 'package:fushi_engine/media/metadata/credential_redaction.dart'
    show redactCredentialsInText;

import 'package:fushi/src/media/kavita/kavita_manga_ledger.dart';
import 'package:fushi/src/media/kavita/kavita_progress_resolver.dart';
import 'package:fushi/src/media/kavita/kavita_progress_sync.dart';
import 'package:fushi/src/media/kavita/kavita_reachability.dart';
import 'package:fushi/src/media/kavita/kavita_server_config.dart';
import 'package:fushi/src/media/remote_progress_ownership.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

export 'package:fushi/src/media/kavita/kavita_manga_ledger.dart';
export 'package:fushi/src/media/kavita/kavita_reachability.dart';

/// 同步路径上被吞掉的失败留一条可查的记录。文本过 `redactCredentialsInText`
/// （Kavita 的图片 URL 带 apiKey，异常文本里可能带出整条 URL）。
void _logSyncError(String stage, Object error, StackTrace stack) {
  ErrorLogService.instance.log(
    'KavitaMangaSync.$stage',
    redactCredentialsInText('$error'),
    stack,
  );
}

/// 两侧都动过时询问用户：返回 [KavitaSyncAction.adoptServer] /
/// [KavitaSyncAction.pushLocal]，其它值按「看过没选」处理：两边原样保留，本会话不再推，
/// 下次开章再问。抛错 = 没问成，之后的推送被挡下时再问。
typedef KavitaMangaConflictPrompt =
    Future<KavitaSyncAction> Function(
      KavitaProgress server,
      MangaChapterStateRow local,
    );

/// 对账写库时书已经删了（[MangaBookGone]，删书与同步交错）：不是失败，这一步跳过，留一条
/// 诊断记录。
void _logBookGone(String stage, String bookUid) {
  ErrorLogService.instance.logDiagnostic(
    'KavitaMangaSync.$stage',
    'book $bookUid is no longer in the library, skipped',
  );
}

/// 开章时按离线放行、随后探针在拉取预算内答上话且对账结论是「采用服务器进度」时，
/// 让阅读器跳到 [page]（0 起，已按页数钳过）。阅读器只在本章已装好、用户还停在落点没翻过页
/// 时照办，确认到位（读完的章不跳，算到位）返回 true；返回 false 则本章维持离线放行的
/// 状态，什么都不写。
///
/// 用户当场选了采用服务器（[KavitaMangaSyncSession.onRuledAdopt]）用同一个形状，但那是明确
/// 的选择：翻过页也跳，只有跳不过去（来源回看中、已换章）才返回 false。
typedef KavitaPageJump = Future<bool> Function(int page);

/// 采用服务器进度时落到本地的页：按本章页数钳过。
int _kavitaAdoptPage(KavitaProgress remote, int pages) {
  final int maxPage = pages > 0 ? pages - 1 : remote.pageNum;
  return remote.pageNum.clamp(0, maxPage < 0 ? 0 : maxPage);
}

/// 采用服务器停着的 [page]：写成本地章进度并记成一致的页。书已删返回 false。
Future<bool> _adoptServerPage(
  KavitaMangaLedger ledger, {
  required String chapterKey,
  required int page,
  required MangaChapterStateRow? local,
  required int pages,
}) {
  final bool finished = isKavitaChapterFinished(page: page, totalPages: pages);
  return ledger.land(<KavitaMangaLanding>[
    KavitaMangaLanding.agreed(
      chapterKey: chapterKey,
      page: page,
      pageCount: pages > 0 ? pages : null,
      // 服务器读到末页 = 那边读完了：本地也记已读（已读标记只增不减）。
      readAt: finished ? ledger.nowMs() : null,
      // 服务器上这章不是「读完」（含被网页端标未读回到第 0 页）：本地的已读标记
      // 也要撤掉，否则作品页仍显示已读。只在用户已确认采用服务器（冲突弹窗 /
      // 本机没动过）时走到这里，所以不会静默丢本机进度。
      clearRead: local?.readAt != null && !finished,
    ),
  ]);
}

class KavitaMangaSyncSession {
  KavitaMangaSyncSession._({
    required KavitaProgressSync sync,
    required KavitaMangaLedger ledger,
    required KavitaMangaConflictPrompt? promptConflict,
    required this.chapterKey,
    required this.pageCount,
    this.adoptedPage,
  }) : _sync = sync,
       _ledger = ledger,
       _promptConflict = promptConflict;

  final KavitaProgressSync _sync;
  final KavitaMangaLedger _ledger;
  final KavitaMangaConflictPrompt? _promptConflict;

  /// 正在按一份服务器进度裁决（可能开着弹窗）：同一时刻只问一次。
  bool _settling = false;

  /// 已 [close]：迟到的探针对账不再动任何东西。
  bool _closed = false;

  /// 开章按离线放行后，探针在拉取预算内答上话、对账结论是采用服务器进度时调用
  /// （见 [KavitaPageJump]）。阅读器在拿到会话后设置；没设置 = 不补采用。
  KavitaPageJump? onLateAdopt;

  /// 读到一半被服务器的新进度挡下、用户当场选了采用服务器：先跳到位再落库。没设置 = 跳不了，
  /// 采用不算数。
  KavitaPageJump? onRuledAdopt;

  Future<void> _lateReconcile = Future<void>.value();

  /// 探针迟到对账（没有探针时立即完成）。只给测试等待用。
  Future<void> get lateReconcileDone => _lateReconcile;
  String get bookUid => _ledger.bookUid;

  /// 本会话对应的章 key（= Kavita chapterId 十进制串）。
  final String chapterKey;

  /// 本章总页数（chapter-info / 描述符给出；未知为 0）。
  final int pageCount;

  /// 打开时采用了服务器进度：已写进本地章进度的页（已按页数钳过）；否则 null。
  final int? adoptedPage;

  /// 拉取超时：开章路径上的网络等待上限。
  static const Duration kPullTimeout = Duration(seconds: 4);

  /// 关章时 flush 的等待上限。
  static const Duration kCloseFlushTimeout = Duration(seconds: 5);

  /// [entry] 是不是 Kavita 条目（阅读器用它决定要不要走同步）。
  static bool appliesTo(OnlineMangaLibraryEntry? entry) =>
      entry != null && entry.runtime == OnlineMangaRuntimeKind.kavita;

  /// 为 [entry] 的 [chapter] 建同步会话（含打开时的拉取与决策）；不适用返回 null。
  ///
  /// 网络 / 解析失败不抛错，按「不同步本章」或「离线放行」处理。
  ///
  /// [onSyncPaused]：用户没选（或选了没跳成），本会话不再上传。
  ///
  /// [reachability] 记着这台服务器不可达时不等拉取（见 [KavitaReachability]）；
  /// 缺省用进程级的 [KavitaReachability.session]。
  static Future<KavitaMangaSyncSession?> attach({
    required FushiDatabase db,
    required String bookUid,
    required OnlineMangaLibraryEntry entry,
    required OnlineMangaChapter chapter,
    required List<KavitaServerConfig> servers,
    required KavitaApi Function(KavitaServerConfig) apiFor,
    required KavitaMangaSyncStampStore stamps,
    KavitaMangaConflictPrompt? promptConflict,
    void Function()? onSyncPaused,
    KavitaReachability? reachability,
    Duration pullTimeout = kPullTimeout,
    Duration debounce = const Duration(seconds: 10),
    int Function()? nowMs,
  }) async {
    if (!appliesTo(entry) || bookUid.isEmpty) return null;
    final int? seriesId = int.tryParse(entry.series.key);
    final int? chapterId = int.tryParse(chapter.key);
    if (seriesId == null || chapterId == null) return null;
    KavitaServerConfig? server;
    for (final KavitaServerConfig s in servers) {
      if (s.id == entry.sourceId) server = s;
    }
    if (server == null || !server.isUsable) return null;

    final int Function() now =
        nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);
    final KavitaApi api = apiFor(server);
    final String chapterKey = chapter.key;
    final RemoteProgressOwnership ownership = KavitaProgressSync.takeOwnership(
      api,
      chapterId,
    );

    // 推送目标优先取描述符里刷新时存下的 id（不多一次往返）；缺字段才问 chapter-info。
    int? volumeId = _asInt(chapter.raw['volumeId']);
    int? libraryId = _asInt(entry.series.raw['libraryId']);
    int pages = _asInt(chapter.raw['pages']) ?? 0;
    final bool needInfo = volumeId == null || libraryId == null || pages <= 0;

    final KavitaReachability reach = reachability ?? KavitaReachability.session;
    final String serverId = server.id;
    KavitaProgress? remote;
    KavitaChapterInfo? info;
    final int descriptorPages = pages;
    final Future<KavitaChapterInfo>? infoPull = needInfo
        ? api.getChapterInfo(chapterId)
        : null;
    // 章信息取不到时整次拉取由下面的 infoPull 报错，这里不再抛第二份。
    final Future<int?>? infoPages = infoPull?.then<int?>(
      (KavitaChapterInfo i) => i.pages > 0 ? i.pages : null,
      onError: (Object _) => null,
    );
    final Stopwatch pullClock = Stopwatch()..start();
    final Future<List<Object?>> pull = Future.wait<Object?>(<Future<Object?>>[
      // 等在途的写入（旧会话关章时还挂着的）落定再读，免得把它当成分叉。
      ownership.settled.then(
        (_) => api.getProgress(
          chapterId,
          totalPages:
              infoPages?.then((int? pages) => pages ?? descriptorPages) ??
              descriptorPages,
          serverPages: infoPages,
        ),
      ),
      ?infoPull,
    ]);
    Future<List<Object?>>? probe;
    if (reach.isUnreachable(serverId, api, within: pullTimeout)) {
      // 已知不可达：不等。请求照发、当探针——服务器答上来（哪怕答的是错误状态）
      // 协议层的答话计数就动，标记随之失效，下一次开章恢复完整对账。本章先按离线
      // 放行；探针若在拉取预算内带回了进度，会话建好后补做这一章的对账（见下）。
      // 探针自己的失败不用处理。
      probe = pull;
      unawaited(pull.then<void>((List<Object?> _) {}, onError: (Object _) {}));
    } else {
      try {
        final List<Object?> results = await pull.timeout(pullTimeout);
        remote = results[0] as KavitaProgress?;
        if (needInfo) info = results[1] as KavitaChapterInfo?;
      } on Object catch (e, stack) {
        remote = null; // 离线 / 超时 / 服务器错误：放行。
        info = null;
        if (isKavitaUnreachableError(e)) {
          // 离线是常态：每次断开只记一条诊断，不逐章刷屏。
          if (reach.markUnreachable(serverId, api)) {
            ErrorLogService.instance.logDiagnostic(
              'KavitaMangaSync.pull',
              'server unreachable, skipping pull waits until it answers: '
                  '${redactCredentialsInText('$e')}',
            );
          }
        } else {
          _logSyncError('pull', e, stack);
        }
      }
    }
    if (info != null) {
      volumeId = info.volumeId;
      libraryId = info.libraryId;
      if (info.pages > 0) pages = info.pages;
    }
    // 服务器加过页、描述符还是旧的：本章按现行页数算。
    if ((remote?.serverPages ?? 0) > pages) pages = remote!.serverPages!;

    final MangaChapterStateRow? local = await db.getMangaChapterState(
      bookUid: bookUid,
      chapterKey: chapterKey,
    );
    if (pages <= 0) pages = local?.pageCount ?? 0;
    if (volumeId == null || libraryId == null) {
      // 离线且描述符缺 id：本章推不出去（ProgressDto 要全套 id），不建会话。
      return null;
    }

    final KavitaMangaLedger ledger = KavitaMangaLedger(
      db: db,
      stamps: stamps,
      bookUid: bookUid,
      nowMs: now,
    );
    ownership.recallUnanswered(ledger.unansweredPages(chapterKey));
    int? agreedPage = ownership.confirmedPage ?? ledger.agreedPage(chapterKey);
    int? adoptedPage;
    int? ruledPage;
    bool declined = false;
    bool pushLocal = false;
    if (remote != null) {
      final KavitaProgress serverProgress = remote;
      final KavitaRuling ruling = await ruleKavitaProgress(
        serverPage: serverProgress.recordedPage,
        localPage: local?.lastPage,
        agreedPage: agreedPage,
        unansweredPages: ownership.unansweredPages,
        ask: promptConflict == null || local == null
            ? null
            : () => promptConflict(serverProgress, local),
      );
      switch (ruling.action) {
        case KavitaSyncAction.adoptServer:
          final int page = _kavitaAdoptPage(serverProgress, pages);
          if (!await _adoptServerPage(
            ledger,
            chapterKey: chapterKey,
            page: page,
            local: local,
            pages: pages,
          )) {
            // 书已删：这一章没有可同步的本地进度了，不建会话。
            _logBookGone('attach', bookUid);
            return null;
          }
          agreedPage = adoptedPage = page;
          ownership.confirmAgreed(page);
        case KavitaSyncAction.inSync:
          agreedPage = serverProgress.pageNum;
          ownership.confirmAgreed(serverProgress.pageNum);
          await ledger.confirmAgreed(chapterKey, serverProgress.pageNum);
        case KavitaSyncAction.pushLocal:
          pushLocal = true;
          if (ruling.asked) ruledPage = serverProgress.pageNum;
        case KavitaSyncAction.none:
        case KavitaSyncAction.conflict:
          // 没谈拢：两边原样保留，下次还问。
          declined = ruling.asked;
          if (declined) onSyncPaused?.call();
      }
    } else {
      // 没对上账：上次一致之后动过的本地页交给本会话，先校验再推（探针随后对上账的，
      // 以对账结论为准）。
      pushLocal =
          local != null &&
          (local.lastPage != (agreedPage ?? 0) ||
              ownership.unansweredPages.isNotEmpty);
    }

    late final KavitaMangaSyncSession session;
    final KavitaProgressSync sync = KavitaProgressSync(
      api: api,
      target: KavitaProgressTarget(
        seriesId: seriesId,
        volumeId: volumeId,
        chapterId: chapterId,
        libraryId: libraryId,
        totalPages: pages,
      ),
      debounce: debounce,
      agreedPage: agreedPage,
      ruledPage: ruledPage,
      declined: declined,
      onDeclined: onSyncPaused,
      restingPage: adoptedPage ?? local?.lastPage ?? 0,
      ownership: ownership,
      nowMs: now,
      onPushed: (int page, String? scrollId, int at) =>
          ledger.confirmAgreed(chapterKey, page),
      onSending: (int page) => ledger.noteSending(chapterKey, page),
      onServerNewer: (KavitaProgress server) =>
          unawaited(session._askAboutServer(server)),
      onPushFailed: (Object error, StackTrace stack) => reportKavitaSyncFailure(
        source: 'KavitaMangaSync.push',
        error: error,
        stack: stack,
        reachability: reach,
        serverId: serverId,
        api: api,
      ),
    );
    session = KavitaMangaSyncSession._(
      sync: sync,
      ledger: ledger,
      promptConflict: promptConflict,
      chapterKey: chapterKey,
      pageCount: pages,
      adoptedPage: adoptedPage,
    );
    if (pushLocal && local != null) {
      sync.offerLocalPage(local.lastPage);
      if (remote != null) unawaited(sync.flush());
    }
    if (probe != null) {
      // 服务器其实已经回来了：探针在拉取预算内（= 不跳过等待时本来就会用上的
      // 时间）带回了进度，就按开章时读到的本地状态补做这一章的对账，免得「恢复
      // 后的第一次开章仍按离线放行」。答得比预算慢的只让下一次开章恢复对账。
      session._lateReconcile = probe.then<void>((List<Object?> results) async {
        if (pullClock.elapsed > pullTimeout) return;
        final KavitaProgress? late = results[0] as KavitaProgress?;
        if (late == null) return;
        try {
          await session._reconcileLate(late, local);
        } on Object catch (e, stack) {
          _logSyncError('lateReconcile', e, stack);
        }
      }, onError: (Object _) {});
    }
    return session;
  }

  /// 开章按离线放行之后，探针及时带回了服务器进度：用开章时读到的 [local] 补做对账
  /// （阅读器之后落的页不参与裁决——那是落点，不是用户的改动）。采用服务器要先问
  /// [onLateAdopt]，阅读器同意（本章已装好、用户没翻过页）才写库并让它跳页；不同意就什么
  /// 都不写，维持离线放行。
  Future<void> _reconcileLate(
    KavitaProgress remote,
    MangaChapterStateRow? local,
  ) async {
    // 期间翻的页已经核对过并推成功：[remote] / [local] 都旧了，不再拿来裁决。
    if (_sync.hasConfirmed) return;
    await _settle(
      remote,
      local,
      jump: (int page) async => await onLateAdopt?.call(page) ?? false,
      pushPage: () async => local?.lastPage,
    );
  }

  /// 推送被服务器上不认得的进度挡下（别的设备读过，或自己那次推送的答复丢了）：不等下次
  /// 开章，当场问。没有弹窗入口就不处理，留给下次开章。
  Future<void> _askAboutServer(KavitaProgress remote) async {
    if (_closed || _settling || _promptConflict == null) return;
    try {
      final MangaChapterStateRow? local = await _ledger.local(chapterKey);
      final KavitaSyncAction action = resolveKavitaProgress(
        serverPage: remote.recordedPage,
        localPage: local?.lastPage,
        agreedPage: _sync.agreedPage,
        unansweredPages: _sync.unansweredPages,
      );
      // 又翻回一致的页了：没有分叉可问，之后再翻走会再核对。
      if (action != KavitaSyncAction.conflict) return;
      await _settle(
        remote,
        local,
        jump: (int page) async => await onRuledAdopt?.call(page) ?? false,
        // 弹窗开着时最后一次翻页可能才落库。
        pushPage: () async => (await _ledger.local(chapterKey))?.lastPage,
      );
    } on Object catch (e, stack) {
      _logSyncError('ask', e, stack);
    }
  }

  /// 会话开着时按一份刚读到的服务器进度裁决并落地，之后本会话照结论接着推。
  Future<void> _settle(
    KavitaProgress remote,
    MangaChapterStateRow? local, {
    required KavitaPageJump jump,
    required Future<int?> Function() pushPage,
  }) async {
    if (_closed || _settling) return;
    // 服务器加过页：本会话按旧页数开的，换算不过去。维持现状（推送前照样会被挡下），
    // 下次开章按现行页数对账。
    if ((remote.serverPages ?? 0) > pageCount) return;
    _settling = true;
    try {
      final KavitaMangaConflictPrompt? prompt = _promptConflict;
      final KavitaRuling ruling = await ruleKavitaProgress(
        serverPage: remote.recordedPage,
        localPage: local?.lastPage,
        agreedPage: _sync.agreedPage,
        unansweredPages: _sync.unansweredPages,
        ask: prompt == null || local == null
            ? null
            : () => prompt(remote, local),
      );
      if (_closed) return;
      switch (ruling.action) {
        case KavitaSyncAction.adoptServer:
          final int page = _kavitaAdoptPage(remote, pageCount);
          bool adopted = false;
          try {
            adopted = await _sync.adoptServerPage(
              page,
              jump: () => jump(page),
              land: () async {
                final bool landed = await _adoptServerPage(
                  _ledger,
                  chapterKey: chapterKey,
                  page: page,
                  local: await _ledger.local(chapterKey),
                  pages: pageCount,
                );
                if (!landed) _logBookGone('settle', bookUid);
                return landed;
              },
            );
          } finally {
            // 用户选了却没跳成：两边原样保留，下次开章再问。没问过的（探针迟到、用户已经
            // 翻过页）维持离线放行，推送前照常核对。
            if (!adopted && ruling.asked) _sync.decline();
          }
        case KavitaSyncAction.inSync:
          _sync.confirmInSync(remote.pageNum);
          await _ledger.confirmAgreed(chapterKey, remote.pageNum);
        case KavitaSyncAction.pushLocal:
          _sync.acceptRuling(ruledPage: ruling.asked ? remote.pageNum : null);
          if (await pushPage() case final int page) _sync.offerLocalPage(page);
          unawaited(_sync.flush());
        case KavitaSyncAction.none:
        case KavitaSyncAction.conflict:
          if (ruling.asked) _sync.decline();
      }
    } finally {
      _settling = false;
    }
  }

  /// 阅读器每次章进度落库后调用；[chapterKey] 不是本会话的章时忽略
  /// （换章过程中旧章的迟到写入不能被记到新章头上）。[atLanding] = 还停在开章的落点。
  /// [readToEnd] = 从这一页往后翻出了本章。
  void onPageSaved(
    String chapterKey,
    int page, {
    bool atLanding = false,
    bool readToEnd = false,
  }) {
    if (chapterKey != this.chapterKey) return;
    _sync.reportPage(page, atLanding: atLanding, readToEnd: readToEnd);
  }

  bool get hasPending => _sync.hasPending;

  /// 关章：限时 flush 待推进度，然后释放。永不抛错（关书路径不能被网络拖住）。
  Future<void> close() async {
    _closed = true;
    onLateAdopt = null;
    onRuledAdopt = null;
    try {
      await _sync.flush().timeout(kCloseFlushTimeout);
    } on TimeoutException {
      // 推送挂过了关章上限（服务器慢 / 不可达）：未推出的进度下次打开时由本地章进度
      // 与服务器对账。推送本身的失败由 onPushFailed 记账，这里不重复记。
    } on Object catch (e, stack) {
      _logSyncError('close', e, stack);
    } finally {
      _sync.dispose();
    }
  }
}

int? _asInt(Object? value) => switch (value) {
  final int v => v,
  final num v => v.toInt(),
  final String v => int.tryParse(v),
  _ => null,
};

/// 作品页刷新后把服务器的逐章已读状态并进本地章进度（`manga_chapter_states`）。
///
/// 只处理**本机还没有记录**的章（别的设备读过、这台从没打开）和「服务器已读完而
/// 本机没标已读」的章；本机已有进度的章（半途页号）不动——它们的新旧由开章时的
/// [KavitaMangaSyncSession.attach] 逐章精确裁决（含冲突询问），这里没有服务器时刻
/// 可比。读完的章只增不减，与阅读器的已读标记规则一致。
///
/// 服务器把某章标未读（pagesRead 回 0）而本机仍是已读的情形**不在这里处理**：
/// 这里既没有服务器时刻也没有同步基线，分不出「服务器被重置」和「本机离线读完、
/// 还没推上去」，贸然清掉会丢本机进度。该情形由开章时的 attach 按页基线裁决
/// （本机没动过 → 冲突弹窗，用户选采用服务器才清已读），与 EPUB 一致。
///
/// [chapters] 是描述符章表（`raw` 里有刷新时存的 `pages` / `pagesRead`）。返回
/// 写入的章数。永不抛错。
///
/// 本机有**未推上去**的改动（章进度页 != 同步基线页，例如离线时标的已读 / 未读）的章也
/// 跳过：服务器那份是旧的，按它改会把本机的标记撤销；这些章在开章时由 attach 按基线判成
/// 「本地动过」推上去。
///
/// 写进本地的服务器页、以及两侧本来就同页的章都记成一致的页（[KavitaMangaLedger.land]）；
/// 只补已读标记、保留本机旧页的不记。[fetchedAt] 是发出取章表请求的时刻：之后又同步过的章，
/// 手里这份就是旧的，不动。
Future<int> reconcileKavitaChapterStates({
  required FushiDatabase db,
  required String bookUid,
  required List<OnlineMangaChapter> chapters,
  required KavitaMangaSyncStampStore stamps,
  required int fetchedAt,
  int Function()? nowMs,
}) async {
  if (bookUid.isEmpty) return 0;
  final KavitaMangaLedger ledger = KavitaMangaLedger(
    db: db,
    stamps: stamps,
    bookUid: bookUid,
    nowMs: nowMs,
  );
  try {
    final Map<String, MangaChapterStateRow> states = await db
        .getMangaChapterStates(bookUid);
    // 基线一次读全（gap-mangamisc-3），不逐章整份解码偏好。
    final Map<String, KavitaMangaSyncStamp> baselines = ledger.stamps();
    final int readAt = ledger.nowMs();
    final List<KavitaMangaLanding> landings = <KavitaMangaLanding>[];
    final Map<String, int> inSync = <String, int>{};
    for (final OnlineMangaChapter chapter in chapters) {
      final int pages = _asInt(chapter.raw['pages']) ?? 0;
      final int pagesRead = _asInt(chapter.raw['pagesRead']) ?? 0;
      if (pages <= 0) continue;
      final KavitaMangaSyncStamp? baseline = baselines[chapter.key];
      if (baseline != null && baseline.at >= fetchedAt) continue;
      final MangaChapterStateRow? local = states[chapter.key];
      final int page = kavitaPageIndex(
        pagesRead.clamp(0, pages),
        totalPages: pages,
      );
      final bool agreed = local != null && local.lastPage == page;
      if (agreed && baseline?.page != page) inSync[chapter.key] = page;
      if (pagesRead <= 0) continue;
      final bool serverFinished = pagesRead >= pages;
      if (local == null) {
        landings.add(
          KavitaMangaLanding.agreed(
            chapterKey: chapter.key,
            page: page,
            pageCount: pages,
            readAt: serverFinished ? readAt : null,
          ),
        );
        continue;
      }
      if (!serverFinished || local.readAt != null) continue;
      if (!agreed &&
          baseline?.page != null &&
          local.lastPage != baseline!.page) {
        continue;
      }
      landings.add(
        KavitaMangaLanding.localOnly(
          chapterKey: chapter.key,
          page: local.lastPage,
          pageCount: pages,
          readAt: readAt,
        ),
      );
    }
    // 一个事务、同一时间戳（gap-mangamisc-2）：逐章写时最后写的最旧那章 updatedAt
    // 最大，「继续阅读」会落到它上面。
    if (!await ledger.land(landings, inSync: inSync)) {
      _logBookGone('reconcile', bookUid);
      return 0;
    }
    return landings.length;
  } on Object catch (e, stack) {
    // 对账失败不影响作品页展示；下次刷新再来。
    _logSyncError('reconcile', e, stack);
    return 0;
  }
}

/// [alignKavitaMangaChapterMarks] 的一项：章 key + 本章总页数（未知 0）+ 作品页最近
/// 一次从服务器取到的这一章进度页（未知 null）。
typedef KavitaChapterMarkTarget = ({
  String chapterKey,
  int totalPages,
  int? knownServerPage,
});

/// 在 Fushi 里手动把一章标已读 / 未读（Kavita 条目；服务器那边已由调用方标好）后，
/// 对齐本地章进度与同步基线。单章版，见 [alignKavitaMangaChapterMarks]。
Future<void> alignKavitaMangaChapterMark({
  required FushiDatabase db,
  required KavitaMangaSyncStampStore stamps,
  required String bookUid,
  required String chapterKey,
  required bool read,
  int totalPages = 0,
  bool serverConfirmed = true,
  int? knownServerPage,
  int Function()? nowMs,
}) =>
    alignKavitaMangaChapterMarks(
      db: db,
      stamps: stamps,
      bookUid: bookUid,
      chapters: <KavitaChapterMarkTarget>[
        (
          chapterKey: chapterKey,
          totalPages: totalPages,
          knownServerPage: knownServerPage,
        ),
      ],
      read: read,
      serverConfirmed: serverConfirmed,
      nowMs: nowMs,
    );

/// 在 Fushi 里手动把一批章标已读 / 未读（Kavita 条目；服务器那边已由调用方标好）
/// 后，对齐本地章进度与同步基线。
///
/// 位置与基线必须一起改：只改服务器，下次开章时本地旧页 != 基线会被
/// [resolveKavitaProgress] 判成「本地动过」，把旧进度推回去，等于标记被撤销。
/// - 标未读：`readAt` 清空、`lastPage` 回 0、基线页 0；
/// - 标已读：`readAt` 记现在、`lastPage` 落最后一页（`totalPages` 未知则不动页）、
///   基线页同步。
///
/// 整批一个事务、同一时间戳（gap-mangamisc-2）：逐章写时最后写的最旧那章
/// `updatedAt` 最大，「继续阅读」会落到已读过的旧章上。基线一次读、一次写
/// （gap-mangamisc-3）。
///
/// [serverConfirmed] = false：服务器没标成（离线 / 出错）。本机照样生效，但基线
/// **不**前移到新页——基线留在服务器上一次已知的页（已有基线不动；从没有基线时用
/// `knownServerPage`，即作品页最近一次从服务器取到的这一章进度），于是本机页 !=
/// 基线 = 「本地动过、还没推」：开章时 attach 把它推上去，作品页刷新时的
/// [reconcileKavitaChapterStates] 也不会按服务器的旧状态把它改回去。
/// 永不抛错。返回两侧从此一致的页（章 key → 页），没标成 / 没写成时为空。
Future<Map<String, int>> alignKavitaMangaChapterMarks({
  required FushiDatabase db,
  required KavitaMangaSyncStampStore stamps,
  required String bookUid,
  required List<KavitaChapterMarkTarget> chapters,
  required bool read,
  bool serverConfirmed = true,
  int Function()? nowMs,
}) async {
  final List<KavitaChapterMarkTarget> targets = <KavitaChapterMarkTarget>[
    for (final KavitaChapterMarkTarget c in chapters)
      if (c.chapterKey.isNotEmpty) c,
  ];
  if (bookUid.isEmpty || targets.isEmpty) return const <String, int>{};
  final KavitaMangaLedger ledger = KavitaMangaLedger(
    db: db,
    stamps: stamps,
    bookUid: bookUid,
    nowMs: nowMs,
  );
  final int now = ledger.nowMs();
  try {
    final Map<String, MangaChapterStateRow> existing = await db
        .getMangaChapterStates(bookUid);
    final List<KavitaMangaLanding> landings = <KavitaMangaLanding>[];
    for (final KavitaChapterMarkTarget c in targets) {
      final MangaChapterStateRow? row = existing[c.chapterKey];
      final int pages = c.totalPages > 0 ? c.totalPages : (row?.pageCount ?? 0);
      final int page = read ? (pages > 0 ? pages - 1 : row?.lastPage ?? 0) : 0;
      landings.add(
        serverConfirmed
            ? KavitaMangaLanding.agreed(
                chapterKey: c.chapterKey,
                page: page,
                pageCount: pages > 0 ? pages : null,
                readAt: read ? now : null,
                clearRead: !read,
              )
            : KavitaMangaLanding.localOnly(
                chapterKey: c.chapterKey,
                page: page,
                pageCount: pages > 0 ? pages : null,
                readAt: read ? now : null,
                clearRead: !read,
                knownServerPage: c.knownServerPage,
              ),
      );
    }
    // 书已删：本地没写，基线也不记（记了就是给不存在的书留孤儿账）。
    if (!await ledger.land(landings)) {
      _logBookGone('alignMark', bookUid);
      return const <String, int>{};
    }
    return <String, int>{
      if (serverConfirmed)
        for (final KavitaMangaLanding l in landings) l.chapterKey: l.page,
    };
  } on Object catch (e, stack) {
    // 对齐失败：下次开章由逐章对账兜底。
    _logSyncError('alignMark', e, stack);
    return const <String, int>{};
  }
}
