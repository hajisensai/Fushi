/// 漫画阅读器侧的 Kavita 进度同步接线（L4 拆漫画页 State 第三轮）。
///
/// 全部同步逻辑在 `media/kavita/kavita_manga_sync.dart`；本控制器只负责拿到阅读器的
/// 上下文（服务器清单、冲突弹窗、换章 / 关书时机）。原先是
/// `manga_fushi/kavita.part.dart` 的 `_MangaKavitaSyncExtension` 加 State 上的
/// `_kavitaMangaSync` / `_kavitaLandingPage` 两个字段，现整块收进这里。
library;

import 'dart:async';

import 'package:fushi/src/media/kavita/kavita_api_registry.dart';
import 'package:fushi/src/media/kavita/kavita_manga_sync.dart';
import 'package:fushi/src/media/kavita/kavita_progress_resolver.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/manga_spread_position.dart';
import 'package:fushi/src/media/manga/reader/page/manga_chapter_loader.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_navigator.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/kavita/kavita_progress_conflict_dialog.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_core/fushi_core.dart'
    show EpubBookRow, FushiDatabase, MangaChapterStateRow;
import 'package:fushi_engine/media/kavita/kavita_models.dart'
    show KavitaProgress;
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:material_ui/material_ui.dart' show BuildContext;

/// Kavita 同步向页面要的东西：页面还在不在、冲突弹窗用的 context、是否卡片来源
/// 回看（回看不对账）与当前正文。
abstract interface class MangaKavitaSyncHost {
  /// 页面还挂着（`State.mounted`）。
  bool get kavitaHostAlive;

  /// 冲突弹窗用的 context。
  BuildContext get kavitaHostContext;

  /// 卡片来源回看中：不建同步会话。
  bool get kavitaHostSourceReviewActive;

  /// 当前正文（换章时是上一章的）；没装好为 null。
  MokuroPayload? get kavitaHostPayload;

  /// 按命令跳到第 [page] 页（采用 Kavita 的进度），[jump] 确认到位返回 true。见
  /// `MangaProgressRecorder.jumpOnCommand`。
  Future<bool> kavitaHostJumpOnCommand(int page, Future<bool> Function() jump);
}

/// Kavita 条目当前章的进度同步会话（开章拉取 + 阅读中推送）；非 Kavita 恒空。
class MangaKavitaSyncController {
  MangaKavitaSyncController({
    required MangaKavitaSyncHost host,
    required FushiDatabase database,
    required PreferencesRepository prefs,
    required MangaReaderNavigator navigator,
    required MangaChapterLoader loader,
  }) : _host = host,
       _database = database,
       _prefs = prefs,
       _nav = navigator,
       _loader = loader;

  final MangaKavitaSyncHost _host;
  final FushiDatabase _database;
  final PreferencesRepository _prefs;
  final MangaReaderNavigator _nav;
  final MangaChapterLoader _loader;

  KavitaMangaSyncSession? _session;

  /// 当前 Kavita 章开章时的落点页（0 起）；落到末页（换章往回翻）或非 Kavita 为 null。
  /// 迟到的服务器进度只在用户还停在这里时才补采用（见 [_acceptLateAdopt]）。
  int? _landingPage;

  /// 当前 Kavita 章开章时的落点页（落到末页为 null）。
  void noteLanding(int? page) => _landingPage = page;

  /// 章进度落库后转发给 Kavita 同步（防抖上报；非 Kavita 条目为空操作）。
  void onChapterPageSaved(
    String shelfChapterKey,
    int page, {
    bool readToEnd = false,
  }) => _session?.onPageSaved(
    shelfChapterKey,
    page,
    atLanding: _atLanding(page),
    readToEnd: readToEnd,
  );

  /// [page] 与开章落点在同一屏（双页展开时报的是一屏的首页，不能直接比页号）。
  bool _atLanding(int page) {
    final int count = _host.kavitaHostPayload?.images.length ?? 0;
    if (count == 0 || _nav.spreads.isEmpty) return false;
    final int landing = (_landingPage ?? count - 1).clamp(0, count - 1);
    return mangaSpreadIndexForPage(_nav.spreads, page) ==
        mangaSpreadIndexForPage(_nav.spreads, landing);
  }

  /// 开章前调用：先收掉上一章的会话（限时 flush，不 await 网络），再为 Kavita
  /// 条目的 [chapter] 建会话（拉取 + 决策，可能改写本地章进度）。非 Kavita 条目
  /// 直接返回；任何失败只记日志，绝不影响开章。
  ///
  /// 返回打开时采用了服务器进度的页（0 起；未采用 / 非 Kavita 为 null）：调用方
  /// 必须以它为起始页——只靠 `resolveMangaChapterResumePoint` 读回章进度会被「读完
  /// 过的章从头看」吞掉刚采用的页。
  Future<int?> attach(
    EpubBookRow row,
    OnlineMangaLibraryEntry entry,
    OnlineMangaChapter chapter,
  ) async {
    close();
    if (_host.kavitaHostSourceReviewActive ||
        !KavitaMangaSyncSession.appliesTo(entry)) {
      return null;
    }
    // 开章时还挂着的正文（换章 = 上一章的）：迟到采用只认这之后装好的本章正文。
    final MokuroPayload? payloadAtOpen = _host.kavitaHostPayload;
    try {
      final KavitaMangaSyncSession? session =
          await KavitaMangaSyncSession.attach(
            db: _database,
            bookUid: row.uid,
            entry: entry,
            chapter: chapter,
            servers: _prefs.kavitaServers,
            apiFor: KavitaApiRegistry.instance.apiFor,
            stamps: PrefKavitaMangaSyncStampStore(
              read: () => _prefs.prefOf<String>(kKavitaMangaSyncStatePref, ''),
              write: (String value) =>
                  _prefs.setPref(kKavitaMangaSyncStatePref, value),
              readUnanswered: () =>
                  _prefs.prefOf<String>(kKavitaMangaUnansweredPagesPref, ''),
              writeUnanswered: (String value) =>
                  _prefs.setPref(kKavitaMangaUnansweredPagesPref, value),
            ),
            promptConflict:
                (KavitaProgress server, MangaChapterStateRow local) async {
                  // 弹不出来不算用户看过。
                  if (!_host.kavitaHostAlive) {
                    throw StateError('manga reader is gone');
                  }
                  return showKavitaProgressConflictDialog(
                    _host.kavitaHostContext,
                    localSection: local.lastPage,
                    serverSection: server.pageNum,
                  );
                },
            onSyncPaused: () {
              if (_host.kavitaHostAlive) showKavitaSyncPausedToast();
            },
          );
      if (!_host.kavitaHostAlive) {
        unawaited(session?.close());
        return null;
      }
      _session = session;
      session?.onLateAdopt = (int page) =>
          _acceptLateAdopt(session, payloadAtOpen, page);
      session?.onRuledAdopt = (int page) => _jumpToServerPage(session, page);
      return session?.adoptedPage;
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('MangaFushiPage.attachKavitaSync', e, stack);
    }
    return null;
  }

  /// 开章时服务器按不可达放行、随后探针及时带回了「采用服务器进度」的结论：本章已
  /// 装好、仍是这一章、用户还停在落点（同一个跨页单元）时同意，并跳到 [page]（服务器
  /// 那边读完的章不跳，与开章时「采用了读完的页就按续读点落页」一致）；否则拒绝，
  /// 本章维持离线放行。
  Future<bool> _acceptLateAdopt(
    KavitaMangaSyncSession session,
    MokuroPayload? payloadAtOpen,
    int page,
  ) async {
    if (!_host.kavitaHostAlive || !identical(_session, session)) return false;
    final int? landing = _landingPage;
    final MokuroPayload? payload = _host.kavitaHostPayload;
    if (landing == null ||
        payload == null ||
        identical(payload, payloadAtOpen) ||
        payload.images.isEmpty ||
        _nav.spreads.isEmpty) {
      return false;
    }
    final int landingSpread = mangaSpreadIndexForPage(
      _nav.spreads,
      landing.clamp(0, payload.images.length - 1),
    );
    if (_nav.currentSpread != landingSpread) return false;
    final int total = session.pageCount > 0
        ? session.pageCount
        : payload.images.length;
    return isKavitaChapterFinished(page: page, totalPages: total) ||
        await _jumpToServerPage(session, page);
  }

  /// 屏上正是 [session] 那一章，且它的位置就是阅读进度（不在来源回看、不在换章途中）。
  bool _isReading(KavitaMangaSyncSession session) =>
      _host.kavitaHostAlive &&
      identical(_session, session) &&
      !_host.kavitaHostSourceReviewActive &&
      !_nav.switchingChapter &&
      _loader.shelfChapterKey == session.chapterKey;

  /// 跳到服务器的 [page]（0 起），确认停在那一屏才返回 true。
  Future<bool> _jumpToServerPage(
    KavitaMangaSyncSession session,
    int page,
  ) async {
    final MokuroPayload? payload = _host.kavitaHostPayload;
    if (!_isReading(session) ||
        payload == null ||
        page >= payload.images.length ||
        _nav.spreads.isEmpty) {
      return false;
    }
    return _host.kavitaHostJumpOnCommand(page, () async {
      await _nav.jumpToPage(page + 1);
      if (!_isReading(session) ||
          !identical(payload, _host.kavitaHostPayload) ||
          _nav.currentSpread != mangaSpreadIndexForPage(_nav.spreads, page)) {
        return false;
      }
      _landingPage = page;
      return true;
    });
  }

  /// 收掉当前会话：限时 flush 待推进度后释放（不 await，内部吞错）。
  void close() {
    // 防抖里还没落库的最后一页：补报页面缓存的当前页（纯内存），否则 dispose 后
    // 迟到的章状态保存会撞上已置空的会话，最后一页永远推不到服务器。
    final String? chapterKey = _loader.shelfChapterKey;
    if (chapterKey != null && _host.kavitaHostPayload != null) {
      onChapterPageSaved(chapterKey, _nav.currentPage);
    }
    final KavitaMangaSyncSession? session = _session;
    _session = null;
    if (session != null) unawaited(session.close());
  }
}
