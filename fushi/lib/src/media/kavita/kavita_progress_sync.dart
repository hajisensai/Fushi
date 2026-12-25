/// 单章的 Kavita 进度上报：防抖 + 失败重试 + 读完标记 + 不覆盖更新的服务器进度。
///
/// 一个实例对应「正在读的一章」（漫画章或 EPUB），打开时建、关闭时先 [flush] 再
/// [dispose]。拉取侧的决策见 `kavita_progress_resolver.dart`，本类只管推。
///
/// - 翻页调 [reportPage]：同一章内只保留**最后一次**，停 [debounce] 后上报；
/// - 上报失败（离线 / 5xx）：保留待推状态，按 [retryBackoff] 递增重试，成功后复位；
/// - 与已推的页号相同则跳过（原地翻回不重复上报）；
/// - 读到最后一页：进度推成功后再 `mark-multiple-read`，读完标记失败也会重试；
/// - **不覆盖**：每次写之前都先读服务器进度，按 [resolveKavitaProgress] 判：服务器还停在
///   两侧一致的页（或用户裁决过可以覆盖的那一页）才写，否则拒推，留给下次打开时裁决。
///   Kavita 没有条件写接口，读与写之间那一瞬别的设备写入拦不住；
/// - **不推错位的页**：页数来自本地副本、没和服务器核对过（`pageCountVerified` 为 false）
///   时，首次推之前先核对，对不上就此停推（[KavitaProgressSync.pageCountMismatched]）；
/// - **看过冲突没选**（[KavitaProgressSync.decline]）：本会话不再推，下次打开再问；
/// - 同一章只有最近打开的会话能写，写入逐个发（[RemoteProgressOwnership]）：关书放手后
///   还挂着的旧推送不会把重开后的新页盖回去。
library;

import 'dart:async';

import 'package:fushi_core/fushi_core.dart' show CoalescedAsyncRunner;
import 'package:fushi_engine/media/kavita/kavita_api.dart';
import 'package:fushi_engine/media/kavita/kavita_models.dart';

import 'package:fushi/src/media/kavita/kavita_progress_resolver.dart';
import 'package:fushi/src/media/remote_progress_ownership.dart';

class KavitaProgressTarget {
  const KavitaProgressTarget({
    required this.seriesId,
    required this.volumeId,
    required this.chapterId,
    required this.libraryId,
    required this.totalPages,
  });

  final int seriesId;
  final int volumeId;
  final int chapterId;
  final int libraryId;

  /// 本章总页数（用于判断读完）。
  final int totalPages;
}

/// 两侧页数对不上：Kavita 的页号与本地的脊柱下标不再一一对应，任何拉取 / 推送都会落到
/// 错的一章。任一侧未知时不算。
bool isKavitaPageCountMismatch({required int? server, required int local}) =>
    server != null && local > 0 && server != local;

/// 推送成功回调：页号 + 本地时刻，供调用方记进绑定 / 本地进度戳。返回的记账跑完这次推送才
/// 算落定（[RemoteProgressOwnership.settled]）：重开的会话等到它，读到的就是新基线。
typedef KavitaPushedCallback =
    FutureOr<void> Function(int page, String? bookScrollId, int pushedAtMs);

class KavitaProgressSync {
  KavitaProgressSync({
    required KavitaApi api,
    required this.target,
    this.debounce = const Duration(seconds: 10),
    this.retryBackoff = const <Duration>[
      Duration(seconds: 15),
      Duration(seconds: 30),
      Duration(seconds: 60),
      Duration(seconds: 120),
      Duration(seconds: 300),
    ],
    int? agreedPage,
    int? ruledPage,
    bool declined = false,
    int? restingPage,
    bool pageCountVerified = true,
    int Function()? nowMs,
    this.onPushed,
    this.stillLocal,
    this.onSending,
    this.onServerNewer,
    this.onPageCountMismatch,
    this.onPushFailed,
    this.onDeclined,
    RemoteProgressOwnership? ownership,
  }) : _api = api,
       _ownership =
           ownership ?? RemoteProgressOwnership.join(api, target.chapterId),
       _agreed = agreedPage,
       _ruled = ruledPage,
       _declined = declined,
       _restingPage = restingPage,
       _pageCountVerified = pageCountVerified,
       _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  /// 接手 [chapterId] 的进度写入：同一章旧会话还没推出去的页从此作废。只由手动标记
  /// （`markKavitaChapters`）和阅读会话在打开时调用（先接手、再拉取与决策，期间旧会话就插不进来），再把它传进构造；不传 =
  /// 不接手（[RemoteProgressOwnership.join]），正在读的会话照常推。
  static RemoteProgressOwnership takeOwnership(KavitaApi api, int chapterId) =>
      RemoteProgressOwnership.take(api, chapterId);

  final KavitaApi _api;
  final RemoteProgressOwnership _ownership;
  final KavitaProgressTarget target;
  final Duration debounce;
  final List<Duration> retryBackoff;
  final KavitaPushedCallback? onPushed;

  /// 本机此刻还停在这一页吗。只给不接手写入的一次性推送用（清理缓存）：排队、读服务器的功夫
  /// 用户可能标了已读 / 未读，那一页就不作数了，这次放弃。阅读会话由写入归属与新的翻页保证。
  final Future<bool> Function(int page)? stillLocal;

  /// 马上要把这一页发给服务器：先把它存下（失败就不发，按推送失败重排），答复丢了又重启才
  /// 认得出服务器上那一页可能是自己写的。
  final Future<void> Function(int page)? onSending;

  /// 服务器停着的页不是本机认得的、这次没推时回调，参数是服务器当前进度。调用方据此当场
  /// 问用户，再用 [acceptRuling] / [adoptServerPage] 让本会话恢复推送；不处理则每次翻页都会
  /// 再核对、再被拒。
  final void Function(KavitaProgress server)? onServerNewer;

  /// 推送前核对发现页数对不上时回调一次，参数是服务器的页数；此后本实例不再推。
  final void Function(int serverPages)? onPageCountMismatch;

  /// 一次推送（含推送前校验、标已读）失败时回调；失败本身照旧按退避重排，不抛给
  /// [flush] 的调用方。调用方据此记诊断，不然离线 / 服务器报错时推送失败无迹可查。
  final void Function(Object error, StackTrace stack)? onPushFailed;

  /// 用户没选、或选了却没跳成：本会话从此不再推（[decline]）。界面据此说明一句。
  final void Function()? onDeclined;
  final int Function() _nowMs;

  /// 两侧上次一致的页（调用方存着的基线，或对账时确认的）；从没一致过为 null。
  final int? _agreed;

  /// 用户在冲突里选了保留本机：允许覆盖服务器停着的这一页。它不是一致的页。
  int? _ruled;

  /// 冲突弹窗给用户看过、但没选，或选了 Kavita 却没能跳过去：两边原样保留，本会话不再推。
  /// 之后的翻页不是选择，本地进度照常由阅读器保存，下次打开再问。
  bool _declined;

  /// 正在等阅读器跳到服务器的页（[adoptServerPage]）：此刻报上来的页都不是用户翻的，也不推。
  bool _adopting = false;

  /// [KavitaProgressTarget.totalPages] 已和服务器核对过（或本来就取自服务器）。
  bool _pageCountVerified;
  bool _pageCountMismatched = false;

  /// 页数对不上，本地进度没法换成服务器的页号：永远推不了，不是这次没推成。
  bool get pageCountMismatched => _pageCountMismatched;

  int? _pendingPage;
  String? _pendingScrollId;

  /// 待推的不是用户翻出来的，是 [offerLocalPage] 交来的本地页。
  bool _pendingUnturned = false;

  /// 待推的页是没跟过来的有声书带出来的：服务器哪怕还停在一致的页，也先问再推。
  bool _pendingLedByAudio = false;

  /// 用户还没翻过页时停着的页：打开、关书、换章补报上来的它不是翻页，不往外推。要推的
  /// 本地页由打开时的裁决经 [offerLocalPage] 交来。
  int? _restingPage;
  bool _turned = false;

  bool _needsMarkRead = false;

  /// 会话开着时裁决过几次：推送读服务器的途中来了新裁决，手里那一页就不作数了。
  int _rulings = 0;
  int _failures = 0;
  Timer? _timer;

  /// 推送的执行器：在途时来的 [flush]（关书 / 关章）在本次之后把期间翻到的页也推掉。
  late final CoalescedAsyncRunner<bool> _pushes = CoalescedAsyncRunner<bool>(
    () => _ownership.serialized(_flushOnce),
  );
  bool _disposed = false;

  bool get hasPending => _pendingPage != null || _needsMarkRead;
  int get failureCount => _failures;

  /// 两侧上次一致的页：本会话期间确认的比接手时的基线新。
  int? get agreedPage => _ownership.confirmedPage ?? _agreed;

  /// 本会话期间已有写入被服务器确认：开章时读到的两侧状态都过时了。
  bool get hasConfirmed => _ownership.confirmedPage != null;

  /// [page] 两侧已经一致、且记过账，不必再推。用户裁决过可以覆盖服务器的，服务器此刻不在
  /// 一致的页上，照推；有推送没得到答复时服务器停在哪不知道，也照推（推前会核对）。
  bool _alreadyAgreed(int page) =>
      _ruled == null &&
      page == agreedPage &&
      _ownership.unansweredPages.isEmpty;

  /// 发出去还没得到答复的页（[RemoteProgressOwnership.unansweredPages]）。
  Set<int> get unansweredPages => _ownership.unansweredPages;

  /// 读到两侧都停在 [page]：它就是一致的页。
  void confirmInSync(int page) {
    _ownership.confirmAgreed(page);
    acceptRuling();
  }

  /// 采用服务器停着的 [page]：先让阅读器跳过去（[jump] 确认到位才返回 true），再落库并记账
  /// （[land]），最后才认作一致。任一步没成就什么都不算，返回 false，本会话停在采用之前的样子。
  ///
  /// 顺序不能反：先认作一致、阅读器却没跳，它下一次报旧位置就会被当成用户翻的页推上去，盖掉
  /// 用户刚选的那一边。
  Future<bool> adoptServerPage(
    int page, {
    required Future<bool> Function() jump,
    required Future<bool> Function() land,
  }) async {
    if (_disposed || _adopting) return false;
    _adopting = true;
    _rulings++; // 在途的推送手里还是采用之前的页。
    _timer?.cancel();
    _timer = null;
    bool adopted = false;
    try {
      adopted = await jump() && !_disposed && await land();
    } finally {
      _adopting = false;
      if (adopted) {
        confirmInSync(page);
        _dropPending();
        _needsMarkRead = false;
        _turned = false;
        _restingPage = page;
      } else if (hasPending && !_disposed) {
        _schedule(debounce);
      }
    }
    return adopted;
  }

  /// 会话开着时对账有了结论：[ruledPage] = 用户选了保留本机，允许覆盖服务器停着的这一页。
  /// 用户没翻过页的待推（[offerLocalPage] 交来的）由结论取代。
  void acceptRuling({int? ruledPage}) {
    _rulings++;
    _ruled = ruledPage;
    if (_pendingUnturned) _dropPending();
  }

  /// 冲突给用户看过、没选：本会话从此不再推（见 [_declined]）。
  void decline() {
    _rulings++;
    _declined = true;
    _ruled = null;
    _dropPending();
    _needsMarkRead = false;
    _timer?.cancel();
    _timer = null;
    onDeclined?.call();
  }

  /// 此刻报上来的页不推：已释放、页数对不上、没谈拢、正在跳去服务器的页。
  bool get _muted =>
      _disposed || _pageCountMismatched || _declined || _adopting;

  /// 把本地的 [page] 交给本会话去推（裁决要推本地；或打开时没对上账：接手时旧会话没推
  /// 出去的页已经作废，不交过来就没人推它了）。推之前照常校验。
  ///
  /// [ledByAudio] 同 [reportPage]。
  void offerLocalPage(int page, {bool ledByAudio = false}) {
    if (_muted || _pendingPage != null) return;
    if (_alreadyAgreed(page)) return;
    _pendingPage = page;
    _pendingUnturned = true;
    _pendingLedByAudio = ledByAudio;
    _schedule(debounce);
  }

  void _dropPending() {
    _pendingPage = null;
    _pendingScrollId = null;
    _pendingUnturned = false;
    _pendingLedByAudio = false;
  }

  /// 翻页上报（防抖）。[atLanding] = 还停在打开时的落点（落库 / 关书 / 换章的补报）：落点
  /// 可能与本地存的页不同（读完的章从头看），但同样不是翻页。翻走过再翻回来的照常算。
  ///
  /// [readToEnd] = 从这一页往后翻出了本章：只有一屏的章没有别的页可翻，也算翻页。
  ///
  /// [ledByAudio] = 不是用户翻到的，是没跟着采用过来的有声书带过去的：先问再推。
  void reportPage(
    int page, {
    String? bookScrollId,
    bool atLanding = false,
    bool readToEnd = false,
    bool ledByAudio = false,
  }) {
    if (_muted) return;
    if (page < 0) return;
    if (!_turned) {
      if (!readToEnd && (atLanding || page == _restingPage)) return;
      _turned = true;
    }
    if (_alreadyAgreed(page) && !_needsMarkRead) {
      // 翻回已推的页：撤销可能排队的旧页。
      _dropPending();
      _timer?.cancel();
      return;
    }
    _pendingPage = page;
    _pendingScrollId = bookScrollId;
    _pendingUnturned = false;
    _pendingLedByAudio = ledByAudio;
    _schedule(debounce);
  }

  void _schedule(Duration after) {
    _timer?.cancel();
    _timer = Timer(after, () {
      _timer = null;
      unawaited(flush());
    });
  }

  /// 立即把待推进度推出去；返回是否已无待推（无事可做也算成功）。已有推送在途时，
  /// 等它结束后再推一次最新的待推页，两次都结束才返回。
  Future<bool> flush() {
    if (_disposed && !hasPending) return Future<bool>.value(true);
    return _pushes.trigger();
  }

  Future<KavitaProgress> _readServer() =>
      _api.getProgress(target.chapterId, totalPages: target.totalPages);

  /// 见 [stillLocal]；已经不在那一页的，待推的一并作废。
  Future<bool> _stillLocal(int page) async {
    if (await stillLocal?.call(page) ?? true) return true;
    _dropPending();
    _needsMarkRead = false;
    return false;
  }

  Future<bool> _flushOnce() async {
    if (_adopting) return false;
    _timer?.cancel();
    _timer = null;
    // 同一章已由新会话接手：它按本地位置重新对账，这里剩下的页是旧的，作废（没推出去，
    // 不算成功）。
    final bool superseded = !_ownership.isCurrent && _pendingPage != null;
    if (superseded) _dropPending();
    final int? page = _pendingPage;
    final int lastPage = target.totalPages - 1;
    if (page == null && !_needsMarkRead) return !superseded;
    final String? scrollId = _pendingScrollId;
    final bool ledByAudio = _pendingLedByAudio;
    final int rulings = _rulings;
    try {
      if (!_pageCountVerified) {
        final int? serverPages = await _api.getPageCount(target.chapterId);
        if (isKavitaPageCountMismatch(
          server: serverPages,
          local: target.totalPages,
        )) {
          _pageCountMismatched = true;
          _dropPending();
          _timer?.cancel();
          _timer = null;
          onPageCountMismatch?.call(serverPages!);
          return false;
        }
        _pageCountVerified = true;
      }
      KavitaProgress server = await _readServer();
      if (rulings != _rulings) return await _flushOnce(); // 按新裁决重来。
      if (page != null) {
        if (!await _stillLocal(page)) return false;
        final int? serverPage = server.recordedPage;
        if (serverPage != page) {
          if (serverPage != null &&
              resolveKavitaProgress(
                    serverPage: serverPage,
                    localPage: page,
                    // 用户裁决过可以覆盖的那一页，与一致的页同等对待。
                    agreedPage: serverPage == _ruled ? _ruled : agreedPage,
                    unansweredPages: unansweredPages,
                    ledByAudio: ledByAudio && serverPage != _ruled,
                  ) !=
                  KavitaSyncAction.pushLocal) {
            // 别的设备动过：这一页不推，之后每次也都重新核对。
            _dropPending();
            _needsMarkRead = false;
            onServerNewer?.call(server);
            return false;
          }
          await onSending?.call(page);
          if (!await _stillLocal(page)) return false;
          if (rulings != _rulings) return await _flushOnce();
          _ownership.sending(page);
          await _api.saveProgress(
            KavitaProgress(
              volumeId: target.volumeId,
              chapterId: target.chapterId,
              pageNum: page,
              seriesId: target.seriesId,
              libraryId: target.libraryId,
              bookScrollId: scrollId,
            ),
          );
        }
        _ownership.confirmAgreed(page);
        _ruled = null;
        // 只清掉刚推出去的这一页；推送期间又翻页会写进 _pendingPage。
        if (_pendingPage == page) _dropPending();
        _needsMarkRead = isKavitaChapterFinished(
          page: page,
          totalPages: target.totalPages,
        );
        await onPushed?.call(page, scrollId, _nowMs());
        // 答复可能过了很久才到，期间别的设备写过也不知道：标已读之前再读一次。
        if (_needsMarkRead) {
          server = await _readServer();
          if (rulings != _rulings) return await _flushOnce();
        }
      }
      if (_needsMarkRead) {
        if (server.recordedPage != (page ?? lastPage)) {
          // 服务器已经不在本机推的末页：别的设备动过、或用户刚标了未读，不标。
          _needsMarkRead = false;
          onServerNewer?.call(server);
          return false;
        }
        await _api.markChaptersRead(
          seriesId: target.seriesId,
          chapterIds: <int>[target.chapterId],
        );
        _needsMarkRead = false;
      }
      _failures = 0;
      // 推送期间若又有新页，继续排队。
      if (_pendingPage != null && !_disposed) _schedule(debounce);
      return !hasPending && !superseded;
    } on Object catch (e, stack) {
      _failures++;
      onPushFailed?.call(e, stack);
      if (!_disposed) {
        final int i = (_failures - 1).clamp(0, retryBackoff.length - 1);
        _schedule(retryBackoff[i]);
      }
      return false;
    }
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
  }
}
