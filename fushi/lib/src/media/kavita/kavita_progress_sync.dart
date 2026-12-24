/// 单章的 Kavita 进度上报：防抖 + 失败重试 + 读完标记 + 不覆盖更新的服务器进度。
///
/// 一个实例对应「正在读的一章」（漫画章或 EPUB），打开时建、关闭时先 [flush] 再
/// [dispose]。拉取侧的决策见 `kavita_progress_resolver.dart`，本类只管推。
///
/// - 翻页调 [reportPage]：同一章内只保留**最后一次**，停 [debounce] 后上报；
/// - 上报失败（离线 / 5xx）：保留待推状态，按 [retryBackoff] 递增重试，成功后复位；
/// - 与已推的页号相同则跳过（原地翻回不重复上报）；
/// - 读到最后一页：进度推成功后再 `mark-multiple-read`，读完标记失败也会重试；
/// - **不覆盖**：本实例没拉过服务器进度（[serverVerified] 为 false）时，首次推之前
///   先读一次服务器进度，若服务器自上次同步后被别处推进过且页号不同，拒绝推送并
///   通过 [onServerNewer] 交给 UI（用户裁决后调 [markServerVerified] 再推）；
/// - **不推错位的页**：页数来自本地副本、没和服务器核对过（`pageCountVerified` 为 false）
///   时，首次推之前先核对，对不上就此停推（[KavitaProgressSync.pageCountMismatched]）；
/// - 同一章只有最近打开的会话能写，写入逐个发（[RemoteProgressOwnership]）：关书放手后
///   还挂着的旧推送不会把重开后的新页盖回去。
library;

import 'dart:async';

import 'package:fushi_core/fushi_core.dart' show CoalescedAsyncRunner;
import 'package:fushi_engine/media/kavita/kavita_api.dart';
import 'package:fushi_engine/media/kavita/kavita_models.dart';

import 'package:fushi/src/media/kavita/kavita_progress_resolver.dart';
import 'package:fushi/src/media/kavita/kavita_reachability.dart';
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

/// 服务器报的本章页数；服务器答了但给不出页数时 null（当未知放行）。连不上 / 超时照抛：
/// 那不是「未知」，是还没问到。
Future<int?> fetchKavitaPageCount(KavitaApi api, int chapterId) async {
  try {
    final int pages = (await api.getChapterInfo(chapterId)).pages;
    return pages > 0 ? pages : null;
  } on Object catch (e) {
    if (isKavitaUnreachableError(e)) rethrow;
    return null;
  }
}

/// 两侧页数对不上：Kavita 的页号与本地的脊柱下标不再一一对应，任何拉取 / 推送都会落到
/// 错的一章。任一侧未知时不算。
bool isKavitaPageCountMismatch({required int? server, required int local}) =>
    server != null && local > 0 && server != local;

/// 推送成功回调：页号 + 本地时刻，供调用方记进绑定 / 本地进度戳。
typedef KavitaPushedCallback =
    void Function(int page, String? bookScrollId, int pushedAtMs);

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
    int? lastPushedPage,
    int? lastSyncAt,
    bool serverVerified = false,
    bool pageCountVerified = true,
    int? heldPage,
    int Function()? nowMs,
    this.onPushed,
    this.onServerNewer,
    this.onPageCountMismatch,
    this.onPushFailed,
    RemoteProgressOwnership? ownership,
  }) : _api = api,
       _ownership =
           ownership ?? RemoteProgressOwnership.join(api, target.chapterId),
       _lastPushedPage = lastPushedPage,
       _lastSyncAt = lastSyncAt,
       _serverVerified = serverVerified,
       _pageCountVerified = pageCountVerified,
       _heldPage = heldPage,
       _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  /// 接手 [chapterId] 的进度写入：同一章旧会话还没推出去的页从此作废。只由阅读会话在
  /// 打开时调用（先接手、再拉取与决策，期间旧会话就插不进来），再把它传进构造；不传 =
  /// 不接手（[RemoteProgressOwnership.join]），正在读的会话照常推。
  static RemoteProgressOwnership takeOwnership(KavitaApi api, int chapterId) =>
      RemoteProgressOwnership.take(api, chapterId);

  final KavitaApi _api;
  final RemoteProgressOwnership _ownership;
  final KavitaProgressTarget target;
  final Duration debounce;
  final List<Duration> retryBackoff;
  final KavitaPushedCallback? onPushed;

  /// 拒绝推送时回调，参数是服务器当前进度。
  final void Function(KavitaProgress server)? onServerNewer;

  /// 推送前核对发现页数对不上时回调一次，参数是服务器的页数；此后本实例不再推。
  final void Function(int serverPages)? onPageCountMismatch;

  /// 一次推送（含推送前校验、标已读）失败时回调；失败本身照旧按退避重排，不抛给
  /// [flush] 的调用方。调用方据此记诊断，不然离线 / 服务器报错时推送失败无迹可查。
  final void Function(Object error, StackTrace stack)? onPushFailed;
  final int Function() _nowMs;

  int? _lastPushedPage;
  int? _lastSyncAt;
  bool _serverVerified;

  /// [KavitaProgressTarget.totalPages] 已和服务器核对过（或本来就取自服务器）。
  bool _pageCountVerified;
  bool _pageCountMismatched = false;

  /// 页数对不上，本地进度没法换成服务器的页号：永远推不了，不是这次没推成。
  bool get pageCountMismatched => _pageCountMismatched;

  int? _pendingPage;
  String? _pendingScrollId;

  /// 待推的不是用户翻出来的：[offerLocalPage] 交来的本地页，或阅读器补报的落点。
  bool _pendingUnturned = false;

  /// 对过账但没谈拢（冲突没裁决）时本地停着的页：两边原样保留，用户真翻过页之前它不
  /// 往外推。翻过一次就清空，之后翻回来也照常推。
  int? _heldPage;
  bool _needsMarkRead = false;
  int _failures = 0;
  Timer? _timer;

  /// 推送的执行器：在途时来的 [flush]（关书 / 关章）在本次之后把期间翻到的页也推掉。
  late final CoalescedAsyncRunner<bool> _pushes = CoalescedAsyncRunner<bool>(
    () => _ownership.serialized(_flushOnce),
  );
  bool _disposed = false;

  bool get hasPending => _pendingPage != null || _needsMarkRead;
  int get failureCount => _failures;

  /// 用户已裁决（或已拉取并确认）：此后推送不再做「服务器更新」检查。
  void markServerVerified() => _serverVerified = true;

  /// 迟到的拉取对账完成（开章时按离线放行、随后探针带回了服务器进度）：此后按已
  /// 确认的服务器状态推送；用户没翻过页的待推（[offerLocalPage] 交来的、落点）由对账结论
  /// 取代。[lastPushedPage] 非空 = 两侧此刻一致的页（翻回这一页不重复上报），[syncedAt]
  /// 是对齐的本地时刻；[heldPage] 非空 = 没谈拢，本地停着的这一页先不推。
  void acceptServerState({int? lastPushedPage, int? syncedAt, int? heldPage}) {
    _serverVerified = true;
    if (syncedAt != null) _lastSyncAt = syncedAt;
    if (_pendingUnturned || (heldPage != null && _pendingPage == heldPage)) {
      _dropPending();
    }
    // 对账期间用户已经翻到别的页（待推）：翻过了，不再按住。
    _heldPage = _pendingPage == null ? heldPage : null;
    if (lastPushedPage != null) _lastPushedPage = lastPushedPage;
  }

  /// 打开时没对上账（离线 / 超时）：把本地的 [page] 交给本会话去推，推送前照常先校验
  /// 服务器。接手时旧会话没推出去的页已经作废，不交过来，用户又没翻页，就没人推它了。
  void offerLocalPage(int page) {
    if (_disposed || _pendingPage != null) return;
    reportPage(page);
    _pendingUnturned = _pendingPage != null;
  }

  void _dropPending() {
    _pendingPage = null;
    _pendingScrollId = null;
    _pendingUnturned = false;
  }

  /// 翻页上报（防抖）。[atLanding] = 还停在打开时的落点（关书 / 换章的补报）：落点可能
  /// 与本地存的页不同（读完的章从头看），但同样不是用户翻出来的。
  void reportPage(int page, {String? bookScrollId, bool atLanding = false}) {
    if (_disposed || _pageCountMismatched) return;
    if (page < 0) return;
    if (_heldPage != null) {
      if (atLanding || page == _heldPage) return;
      _heldPage = null;
    }
    if (page == _lastPushedPage && !_needsMarkRead) {
      // 翻回已推的页：撤销可能排队的旧页。
      _dropPending();
      _timer?.cancel();
      return;
    }
    _pendingPage = page;
    _pendingScrollId = bookScrollId;
    _pendingUnturned = atLanding;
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

  Future<bool> _flushOnce() async {
    _timer?.cancel();
    _timer = null;
    // 同一章已由新会话接手：它按本地位置重新对账，这里剩下的页是旧的，作废（没推出去，
    // 不算成功）。
    final bool superseded = !_ownership.isCurrent && _pendingPage != null;
    if (superseded) _dropPending();
    final int? page = _pendingPage;
    if (page == null && !_needsMarkRead) return !superseded;
    final String? scrollId = _pendingScrollId;
    try {
      if (page != null) {
        if (!_pageCountVerified) {
          final int? serverPages = await fetchKavitaPageCount(
            _api,
            target.chapterId,
          );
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
        if (!_serverVerified) {
          final KavitaProgress server = await _api.getProgress(
            target.chapterId,
            totalPages: target.totalPages,
          );
          if (_serverIsNewer(server, page)) {
            // 保持未校验：在用户裁决（[markServerVerified]）之前，之后每次推送都
            // 重新核对，绝不在下一次翻页时悄悄覆盖更新的服务器进度。
            _dropPending();
            onServerNewer?.call(server);
            return false;
          }
          _serverVerified = true;
        }
        // 落定（含失败，服务器可能已经收下）后再记一次：挂住期间别的会话对过账的话，这次
        // 写入仍晚于那条基线。
        _ownership.noteWritten(page, _nowMs());
        try {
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
        } finally {
          _ownership.noteWritten(page, _nowMs());
        }
        _lastPushedPage = page;
        // 只清掉刚推出去的这一页；推送期间又翻页会写进 _pendingPage。
        if (_pendingPage == page) _dropPending();
        final int now = _nowMs();
        _lastSyncAt = now;
        if (isKavitaChapterFinished(
          page: page,
          totalPages: target.totalPages,
        )) {
          _needsMarkRead = true;
        }
        onPushed?.call(page, scrollId, now);
      }
      if (_needsMarkRead) {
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

  bool _serverIsNewer(KavitaProgress server, int localPage) {
    if (server.pageNum == localPage) return false;
    // 停在本机自己写的那一页（多半是旧会话挂住的推送刚落地）：不是别的设备推进的。
    if (server.pageNum == _ownership.writtenSince(_lastSyncAt)) return false;
    final DateTime? modified = server.lastModifiedUtc;
    if (modified == null) return false; // 服务器没有这章记录
    // 只认「上次两侧一致的页」，不看时钟（同 [resolveKavitaProgress]）：按时刻比会把上次
    // 同步后两分钟容差内的改动当成没动过。没有这一页（从没一致过，或旧版本只记了时刻）时
    // 服务器有真实进度（>0 页）就不盲推，交给打开时的拉取流程裁决。
    final int? agreed = _lastPushedPage;
    return agreed == null ? server.pageNum > 0 : server.pageNum != agreed;
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
  }
}
