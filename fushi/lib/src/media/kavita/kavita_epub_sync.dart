/// Kavita EPUB 的阅读进度双向同步（打开时拉取 + 阅读中推送）。
///
/// 位置映射（**有损，已接受**）：Kavita 的 EPUB 进度是 `pageNum`（脊柱页下标，
/// 0 起）+ 可选 `bookScrollId`；Fushi 存的是 `sectionIndex`（同样的脊柱章下标）+
/// 章内字符偏移。脊柱下标两侧一一对应，所以章级位置能精确往返；章内偏移没有共同
/// 单位，只留在本地（`bookScrollId` v1 不产生也不消费）。采用服务器进度时落在目标章
/// 的章首。
///
/// 流程：
/// 1. [attach] 在阅读器恢复位置**之前**调用：拉服务器进度 → 与本地阅读位置按
///    `resolveKavitaProgress` 决策 → 采用服务器（写本地位置，阅读器随后自然恢复到
///    那里）/ 推本地 / 冲突时询问 / 不动。拉取有短超时，离线直接放行，不卡开书；
///    服务器不可达会被 [KavitaReachability] 记住（与漫画同步共用一份），之后开书不再
///    等这次拉取（后台照发、只当探针），直到服务器对任何一个请求答上话；
/// 2. 阅读中每次位置落库后调 [onPositionSaved]，由 `KavitaProgressSync` 防抖上报；
/// 3. 关书时 [close]：限时 flush 再释放。
///
/// 非 Kavita 书（`sourceMetadata` 不是绑定）或服务器未配置 / 已停用时 [attach] 返回
/// null，阅读器按普通书处理。
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/kavita/kavita_api.dart';
import 'package:fushi_engine/media/kavita/kavita_models.dart';

import 'package:fushi/src/media/kavita/kavita_book_binding.dart';
import 'package:fushi/src/media/kavita/kavita_book_binding_store.dart';
import 'package:fushi/src/media/kavita/kavita_progress_resolver.dart';
import 'package:fushi/src/media/kavita/kavita_progress_sync.dart';
import 'package:fushi/src/media/kavita/kavita_reachability.dart';
import 'package:fushi/src/media/kavita/kavita_server_config.dart';
import 'package:fushi/src/media/remote_progress_ownership.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 两侧都动过时询问用户：返回 [KavitaSyncAction.adoptServer] /
/// [KavitaSyncAction.pushLocal]，其它值按「看过没选」处理：两边原样保留，本会话不再推，
/// 下次打开再问。抛错 = 没问成，之后的推送被挡下时再问。
typedef KavitaConflictPrompt =
    Future<KavitaSyncAction> Function(
      KavitaProgress server,
      ReaderPositionRow? local,
    );

/// 命令阅读器跳到第 [section] 章的结果。
enum KavitaReaderLanding {
  /// 没跳成：采用就不算数。
  refused,

  /// 正文到位，有声书（有的话）也在这一章。
  landed,

  /// 正文到位，有声书没能一起过来（这一章没有句子）：再按播放，正文会被带回旧章。
  landedWithoutAudio,
}

/// 命令阅读器跳到第 [section] 章，确认到位才算。这是用户的明确选择，不套用「别的写者落地」的
/// 让位规则（跟读、歌词模式也要跳，见阅读器侧实现）。
typedef KavitaReaderJump = Future<KavitaReaderLanding> Function(int section);

/// 第 [section] 章在阅读器里显示在哪一章：「图片合并」把单图片章并进后一章，它没有自己的
/// 页；其余原样返回。Kavita 不知道合并，仍按原章号记进度，两者是同一屏。
typedef KavitaSectionHost = int Function(int section);

int _ownSection(int section) => section;

class KavitaEpubSyncSession {
  KavitaEpubSyncSession._({
    required KavitaProgressSync sync,
    required EpubBookRow row,
    required FushiDatabase db,
    required KavitaBookBindingStore store,
    required KavitaConflictPrompt? promptConflict,
    required KavitaReaderJump? jumpTo,
    required KavitaSectionHost hostOf,
    required bool audioBehind,
    required bool ledAway,
  }) : _sync = sync,
       _row = row,
       _db = db,
       _store = store,
       _promptConflict = promptConflict,
       _jumpTo = jumpTo,
       _hostOf = hostOf,
       _audioBehind = audioBehind,
       _ledAway = ledAway;

  final KavitaProgressSync _sync;
  final EpubBookRow _row;
  final FushiDatabase _db;
  final KavitaBookBindingStore _store;
  final KavitaConflictPrompt? _promptConflict;
  final KavitaReaderJump? _jumpTo;

  final KavitaSectionHost _hostOf;

  /// [KavitaBookBinding.audioBehind] 的现值。
  bool _audioBehind;

  /// 有声书还没跟过来，而且已经把正文带离了一致的页：之后存下的位置不是用户读出来的。
  bool _ledAway;

  /// 正文停在采用来的那一章、有声书还没跟过来（或还没核对过）：该把音频定到这一章，没有为
  /// null。阅读器定过去后调 [settleLanding]；定不过去就留着，音频再把正文带走时先问。
  int? get audioBehindSection => switch (_sync.agreedPage) {
    final int page when _audioBehind && !_ledAway => _hostOf(page),
    _ => null,
  };

  /// 冲突弹窗正开着。
  bool _asking = false;
  bool _closed = false;
  String get bookKey => _row.bookKey;

  /// 拉取超时：开书路径上的网络等待上限。
  static const Duration kPullTimeout = Duration(seconds: 4);

  /// 关书时 flush 的等待上限。
  static const Duration kCloseFlushTimeout = Duration(seconds: 5);

  /// 为 [row] 建同步会话（含打开时的拉取与决策）；不适用返回 null。
  ///
  /// [sectionHost] 是阅读器排好版后给出的章归属（见 [KavitaSectionHost]），对账之前等它。
  /// [onSyncPaused]：用户没选（或选了没跳成），本会话不再上传。
  ///
  /// [reachability] 记着这台服务器不可达时不等拉取；缺省用进程级的
  /// [KavitaReachability.session]（与漫画开章同一份：任一侧发现断开，另一侧也不再等）。
  static Future<KavitaEpubSyncSession?> attach({
    required FushiDatabase db,
    required EpubBookRow row,
    required List<KavitaServerConfig> servers,
    required KavitaApi Function(KavitaServerConfig) apiFor,
    KavitaConflictPrompt? promptConflict,
    KavitaReaderJump? jumpTo,
    Future<KavitaSectionHost>? sectionHost,
    void Function()? onSyncPaused,
    void Function(int serverSections, int localSections)?
    onSectionCountMismatch,
    KavitaReachability? reachability,
    Duration pullTimeout = kPullTimeout,
    Duration debounce = const Duration(seconds: 10),
    int Function()? nowMs,
  }) async {
    final KavitaBookBinding? binding = KavitaBookBinding.tryParse(
      row.sourceMetadata,
    );
    if (binding == null || row.uid.isEmpty) return null;
    KavitaServerConfig? server;
    for (final KavitaServerConfig s in servers) {
      if (s.id == binding.serverConfigId) server = s;
    }
    if (server == null || !server.isUsable) return null;

    final int Function() now =
        nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);
    final KavitaApi api = apiFor(server);
    final RemoteProgressOwnership ownership = KavitaProgressSync.takeOwnership(
      api,
      binding.chapterId,
    );
    final KavitaBookBindingStore store = KavitaBookBindingStore(
      db: db,
      nowMs: now,
    );
    final int lastSection = row.chapterCount > 0 ? row.chapterCount - 1 : 0;

    final KavitaReachability reach = reachability ?? KavitaReachability.session;
    final String serverId = server.id;
    KavitaProgress? remote;
    int? serverPages;
    final Future<KavitaEpubPull> pull = pullKavitaEpubProgress(
      api,
      ownership,
      chapterId: binding.chapterId,
      chapterCount: row.chapterCount,
    );
    if (reach.isUnreachable(serverId, api, within: pullTimeout)) {
      // 已知不可达：不等，按离线放行（首次推送前再校验）。请求照发、只当探针——
      // 服务器答上来协议层的答话计数就动，标记随之失效。探针自己的失败不用处理。
      unawaited(pull.then<void>((KavitaEpubPull _) {}, onError: (Object _) {}));
    } else {
      try {
        (:remote, :serverPages) = await pull.timeout(pullTimeout);
      } on Object catch (e, stack) {
        remote = null; // 离线 / 超时 / 服务器错误：放行，稍后首次推送前再校验。
        reportKavitaSyncFailure(
          source: 'KavitaEpubSync.pull',
          error: e,
          stack: stack,
          reachability: reach,
          serverId: serverId,
          api: api,
        );
      }
    }
    // Kavita 的 pageNum 与本地 sectionIndex 都是脊柱下标，只有两侧章数一致才一一
    // 对应。不一致（Fushi 丢了非 HTML / 缺文件的脊柱项，或 Kavita 跳过了某些项）时
    // 任何拉取 / 推送都会落到错的一章，宁可整本不同步——但不能静默：交给调用方
    // 告诉用户这本书的进度不会同步（阅读器弹提示）。
    if (isKavitaPageCountMismatch(
      server: serverPages,
      local: row.chapterCount,
    )) {
      debugPrint(
        '[kavita-sync] ${row.bookKey}: server lists $serverPages sections, '
        'local copy has ${row.chapterCount}; progress sync disabled',
      );
      onSectionCountMismatch?.call(serverPages!, row.chapterCount);
      return null;
    }

    // 绑定重读一次：拉取期间旧会话的推送可能刚记过账。
    final KavitaBookBinding fresh =
        await store.bindingFor(row.bookKey) ?? binding;
    final KavitaSectionHost hostOf = await sectionHost ?? _ownSection;
    final ReaderPositionRow? local = await db.getReaderPosition(row.uid);
    ownership.recallUnanswered(fresh.unansweredPages);
    int? agreedPage = ownership.confirmedPage ?? fresh.lastPushedPage;
    int? ruledPage;
    bool declined = false;
    bool audioBehind = fresh.audioBehind;
    // 本机停在的页，按服务器的章号说：与服务器 / 上次一致的页在同一屏就是那一页。
    final int? localPage = _pageOnScreen(local?.sectionIndex, <int?>[
      remote?.recordedPage,
      agreedPage,
    ], hostOf);
    // 用户自己翻走的已经清掉了标记：还留着又不在那一页，就是音频带走的。
    bool ledAway = audioBehind && localPage != null && localPage != agreedPage;
    int restingPage = localPage ?? 0;
    bool pushLocal = false;
    if (remote != null) {
      final KavitaProgress server = remote;
      final KavitaRuling ruling = await ruleKavitaProgress(
        serverPage: server.recordedPage,
        localPage: localPage,
        agreedPage: agreedPage,
        unansweredPages: ownership.unansweredPages,
        ledByAudio: ledAway,
        ask: promptConflict == null
            ? null
            : () => promptConflict(server, local),
      );
      switch (ruling.action) {
        case KavitaSyncAction.adoptServer:
          final int page = server.pageNum.clamp(0, lastSection);
          // 决定（含冲突时问用户）是对着上面读到的 local 做的；写入时本地已被别的写者
          // 改写就作废，按现行本地位置开书，下次开书 / 后台对账重判。
          if (await store.adoptServerPage(
            row,
            page: page,
            section: hostOf(page),
            audioBehind: true,
            serverAt: server.lastModifiedUtc,
            decidedAgainst: local,
          )) {
            restingPage = agreedPage = page;
            ownership.confirmAgreed(page);
            audioBehind = true;
            ledAway = false;
          } else {
            restingPage =
                (await db.getReaderPosition(row.uid))?.sectionIndex ??
                restingPage;
          }
        case KavitaSyncAction.pushLocal:
          // 基线等推成功（onPushed）再记。
          pushLocal = true;
          if (ruling.asked) {
            ruledPage = server.pageNum;
            audioBehind = ledAway = false;
            await store.settleAudio(row.bookKey);
          }
        case KavitaSyncAction.inSync:
          agreedPage = server.pageNum;
          ledAway = false;
          ownership.confirmAgreed(server.pageNum);
          await store.confirmAgreed(
            row.bookKey,
            server.pageNum,
            section: hostOf(server.pageNum),
          );
        case KavitaSyncAction.none:
        case KavitaSyncAction.conflict:
          // 没谈拢：两边原样保留，下次还问。
          declined = ruling.asked;
      }
    } else {
      // 没对上账：上次一致之后动过的本地页交给本会话，先校验再推。
      pushLocal =
          localPage != null &&
          (localPage != (agreedPage ?? 0) ||
              ownership.unansweredPages.isNotEmpty);
    }
    if (agreedPage != null &&
        agreedPage == fresh.lastPushedPage &&
        hostOf(agreedPage) != (fresh.agreedSection ?? agreedPage)) {
      await store.noteAgreedSection(
        row.bookKey,
        page: agreedPage,
        section: hostOf(agreedPage),
      );
    }
    if (declined) onSyncPaused?.call();

    late final KavitaEpubSyncSession session;
    final KavitaProgressSync sync = KavitaProgressSync(
      api: api,
      target: KavitaProgressTarget(
        seriesId: binding.seriesId,
        volumeId: binding.volumeId,
        chapterId: binding.chapterId,
        libraryId: binding.libraryId,
        totalPages: row.chapterCount,
      ),
      debounce: debounce,
      agreedPage: agreedPage,
      ruledPage: ruledPage,
      declined: declined,
      onDeclined: onSyncPaused,
      restingPage: restingPage,
      // 没拉到的章数在首次推送前补核对：对不上就不推，同样告诉用户。
      pageCountVerified: serverPages != null,
      onPageCountMismatch: (int pages) =>
          onSectionCountMismatch?.call(pages, row.chapterCount),
      ownership: ownership,
      nowMs: now,
      onPushed: (int page, String? scrollId, int at) => store
          .confirmAgreed(row.bookKey, page, section: hostOf(page), pushed: true)
          .catchError((Object _) {}),
      onSending: (int page) => store.noteSending(row.bookKey, page),
      onServerNewer: (KavitaProgress server) =>
          unawaited(session._askAboutServer(server)),
      onPushFailed: (Object error, StackTrace stack) => reportKavitaSyncFailure(
        source: 'KavitaEpubSync.push',
        error: error,
        stack: stack,
        reachability: reach,
        serverId: serverId,
        api: api,
      ),
    );
    session = KavitaEpubSyncSession._(
      sync: sync,
      row: row,
      db: db,
      store: store,
      promptConflict: promptConflict,
      jumpTo: jumpTo,
      hostOf: hostOf,
      audioBehind: audioBehind,
      ledAway: ledAway,
    );
    if (pushLocal && localPage != null) {
      sync.offerLocalPage(localPage, ledByAudio: ledAway);
      if (remote != null) unawaited(sync.flush());
    }
    return session;
  }

  /// 阅读器停在第 [section] 章时，按服务器的章号说是哪一页：与 [known] 里的某一页同屏就是
  /// 那一页（用户没翻，只是单图片章并进了后一章），否则就是这一章。
  static int? _pageOnScreen(
    int? section,
    Iterable<int?> known,
    KavitaSectionHost hostOf,
  ) {
    if (section == null) return null;
    for (final int? page in known) {
      if (page != null && hostOf(page) == hostOf(section)) return page;
    }
    return section;
  }

  int _pageAt(int section) =>
      _pageOnScreen(section, <int?>[_sync.agreedPage], _hostOf)!;

  /// 阅读器每次位置落库后调用；[sectionIndex] 即脊柱页下标。
  void onPositionSaved(int sectionIndex) {
    final int page = _pageAt(sectionIndex);
    // 弹窗开着（或正照用户选的跳）时的位置不是用户翻的。
    if (_audioBehind && !_asking) {
      if (page == _sync.agreedPage) {
        _ledAway = false;
      } else if (!_ledAway) {
        // 用户自己从采用的那一章读了出去。
        unawaited(settleLanding());
      }
    }
    _sync.reportPage(page, ledByAudio: _ledAway);
  }

  /// 采用的那一章落定了：有声书也在那里、没有有声书，或用户已经从那里往下读。
  Future<void> settleLanding() async {
    if (!_audioBehind) return;
    _audioBehind = _ledAway = false;
    try {
      await _store.settleAudio(_row.bookKey);
    } on Object catch (e, stack) {
      // 没记上：下次打开再安置一次，或多问一次。
      ErrorLogService.instance.log('KavitaEpubSync.settle', e, stack);
    }
  }

  /// 用户明确挑了第 [section] 章去（跳章、点「下一句」跨章）：之后的位置是他要的，不算音频
  /// 带走的。[recordingSettled] = 录音有声书也跟到了那里（或本书确实没有）；没跟到、又落在采用的
  /// 那一章的（只挪了正文，或挪的是朗读），有声书仍没跟过来。
  void onUserJumped(int section, {bool recordingSettled = false}) {
    if (!_audioBehind || _asking) return;
    if (!recordingSettled && _pageAt(section) == _sync.agreedPage) return;
    unawaited(settleLanding());
  }

  /// 有声书把阅读位置带到了第 [section] 章。
  void onAudioLed(int section) {
    if (audioBehindSection case final int at when at != _hostOf(section)) {
      _ledAway = true;
    }
  }

  /// 推送被服务器上不认得的进度挡下（别的设备读过，或自己那次推送的答复丢了）：不等下次
  /// 打开，当场问。选完本会话接着推；关掉不选的，本会话不再推。同一时刻只问一次。
  Future<void> _askAboutServer(KavitaProgress server) async {
    final KavitaConflictPrompt? prompt = _promptConflict;
    if (_closed || _asking || prompt == null) return;
    _asking = true;
    try {
      final ReaderPositionRow? local = await _db.getReaderPosition(_row.uid);
      if (_closed || local == null) return;
      final int localPage = _pageOnScreen(local.sectionIndex, <int?>[
        server.recordedPage,
        _sync.agreedPage,
      ], _hostOf)!;
      final KavitaRuling ruling = await ruleKavitaProgress(
        serverPage: server.recordedPage,
        localPage: localPage,
        agreedPage: _sync.agreedPage,
        unansweredPages: _sync.unansweredPages,
        ledByAudio: _ledAway,
        ask: () => prompt(server, local),
      );
      if (_closed) return;
      if (ruling.action == KavitaSyncAction.inSync) {
        _sync.confirmInSync(localPage);
        await _store.confirmAgreed(
          _row.bookKey,
          localPage,
          section: _hostOf(localPage),
        );
        return;
      }
      if (!ruling.asked) return;
      switch (ruling.action) {
        case KavitaSyncAction.adoptServer:
          final int page = server.pageNum.clamp(
            0,
            _row.chapterCount > 0 ? _row.chapterCount - 1 : 0,
          );
          bool adopted = false;
          KavitaReaderLanding landing = KavitaReaderLanding.refused;
          bool withoutAudio() =>
              landing == KavitaReaderLanding.landedWithoutAudio;
          try {
            adopted = await _sync.adoptServerPage(
              page,
              jump: () async {
                landing = await _jumpTo?.call(page) ?? landing;
                return landing != KavitaReaderLanding.refused;
              },
              land: () => _landServerPage(
                page,
                server.lastModifiedUtc,
                audioBehind: withoutAudio(),
              ),
            );
            if (adopted) {
              _audioBehind = withoutAudio();
              _ledAway = false;
            }
          } finally {
            // 没跳成：两边原样保留，下次打开再问。
            if (!adopted) _sync.decline();
          }
        case KavitaSyncAction.pushLocal:
          // 弹窗开着时位置可能还在动（有声书跟读）：按选完那一刻的本地位置推。
          final ReaderPositionRow? now = await _db.getReaderPosition(_row.uid);
          if (_closed) return;
          _sync.acceptRuling(ruledPage: server.pageNum);
          await settleLanding();
          _sync.offerLocalPage(_pageAt((now ?? local).sectionIndex));
          unawaited(_sync.flush());
        case KavitaSyncAction.none:
        case KavitaSyncAction.inSync:
        case KavitaSyncAction.conflict:
          _sync.decline();
      }
    } on Object catch (e, stack) {
      ErrorLogService.instance.log('KavitaEpubSync.ask', e, stack);
    } finally {
      _asking = false;
    }
  }

  /// 阅读器已经跳到服务器的 [page]：落库并记账。阅读器自己可能刚把这一章存下（只记账），
  /// 或正好在写（按写完的那一行再来）。
  Future<bool> _landServerPage(
    int page,
    DateTime? serverAt, {
    required bool audioBehind,
  }) async {
    ReaderPositionRow? now = await _db.getReaderPosition(_row.uid);
    while (now == null || _hostOf(now.sectionIndex) != _hostOf(page)) {
      if (await _store.adoptServerPage(
        _row,
        page: page,
        section: _hostOf(page),
        audioBehind: audioBehind,
        serverAt: serverAt,
        decidedAgainst: now,
      )) {
        return true;
      }
      final ReaderPositionRow? next = await _db.getReaderPosition(_row.uid);
      if (next?.updatedAt == now?.updatedAt) return false;
      now = next;
    }
    await _store.confirmAgreed(
      _row.bookKey,
      page,
      section: _hostOf(page),
      audioBehind: audioBehind,
    );
    return true;
  }

  bool get hasPending => _sync.hasPending;

  /// 关书：限时 flush 待推进度，然后释放。永不抛错（关书路径不能被网络拖住）。
  Future<void> close() async {
    _closed = true;
    try {
      await _sync.flush().timeout(kCloseFlushTimeout);
    } on TimeoutException {
      // 推送挂过了关书上限（服务器慢 / 不可达）：未推出的进度下次打开时由本地位置
      // 与服务器对账。推送本身的失败由 onPushFailed 记账，这里不重复记。
    } on Object catch (e, stack) {
      ErrorLogService.instance.log('KavitaEpubSync.close', e, stack);
    } finally {
      _sync.dispose();
    }
  }
}

/// 一次拉取的结果：服务器进度 + 服务器报的章数（给不出时 null）。
typedef KavitaEpubPull = ({KavitaProgress? remote, int? serverPages});

/// 打开时与后台对账共用的拉取：等在途的写入落定再读（[ownership]），进度与章数一起取，章数用来核对两侧的脊柱下标对不对得上。
/// 任一样没问到都算没拉到。
Future<KavitaEpubPull> pullKavitaEpubProgress(
  KavitaApi api,
  RemoteProgressOwnership ownership, {
  required int chapterId,
  required int chapterCount,
}) async {
  await ownership.settled;
  final Future<int?> pages = api.getPageCount(chapterId);
  final List<Object?> results = await Future.wait<Object?>(<Future<Object?>>[
    api.getProgress(chapterId, totalPages: chapterCount, serverPages: pages),
    pages,
  ]);
  return (
    remote: results[0] as KavitaProgress?,
    serverPages: results[1] as int?,
  );
}
