/// 旧视频封面流水线的**本地自动化调度层**：进视频页或新视频入库后检查
/// sidecar / 本地封面，不装配在线元数据 client。
///
/// 为什么是一个调度器而不是在每个导入点各挂一次钩子：视频入库的路径有八条
/// （导入弹窗单文件 / 文件夹 / 播放列表 / 流媒体、库扫描、互联下载、云下载、外部
/// 打开），逐个挂钩子既漏又重复。本服务只认**一条判据**——「库里有哪些本地视频还
/// 可检查 sidecar」——由调用方在两个时机喂进来：
/// * 视频页 initState（只补刮 `sourceId == null` 的兼容导入）
/// * 视频库 uid 集合变化（书库行读缓存 `VideoLibraryProjection` 的快照）
///
/// 已登记来源的条目由 `VideoSourceScrapeCoordinator` 按来源设置处理；本调度器
/// 只保留兼容导入的本地封面整理能力。
///
/// 节流与边界（避免批量本地文件任务造成 IO 突刺）：
/// * 串行，一次只跑一本；本本之间 [_perBookDelay] 间隔。
/// * 每本每进程只尝试一次（[_attempted]），不会每次进视频页都把整库重刷一遍。
/// * 远端/流媒体书天然不参与（无本地文件名可解析）。
library;

import 'dart:async';

import 'package:fushi/src/media/video/scraper/cover_scraper_service.dart';
import 'package:fushi/src/media/video/scraper/member_cover_cleanup.dart'
    show runMemberCoverCleanup;
import 'package:fushi_engine/media/video/strm_file.dart'
    show isNetworkOnlyVideoPath;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_core/fushi_core.dart'
    show CoalescedAsyncRunner, VideoBookRow, rootRegistry;
import 'package:fushi_engine/media/video/anime_source_video_path.dart';

/// 自动刮削调度器。生命周期跟随视频页（initState 建 / dispose 销），无全局单例：
/// 页面不在就没人需要刮削结果，跑着也是白跑。
class VideoScrapeAutoService {
  VideoScrapeAutoService({
    required VideoBookRepository repository,
    required Future<CoverScraperService> Function() serviceFactory,
    bool Function()? isEnabled,
    Duration perBookDelay = _perBookDelay,
  }) : _repo = repository,
       _serviceFactory = serviceFactory,
       _isEnabled = isEnabled,
       _delay = perBookDelay;

  /// 每本之间的间隔：串行处理本地文件，避免整库首轮造成 IO 突刺。
  static const Duration _perBookDelay = Duration(milliseconds: 600);

  final VideoBookRepository _repo;
  final Future<CoverScraperService> Function() _serviceFactory;

  /// 兼容总闸（`AppModel.videoAutoScrape`）。每轮 [sweep] 进场时读一次；null =
  /// 不设闸（测试/内部调用）。
  final bool Function()? _isEnabled;

  final Duration _delay;

  /// 本进程内已尝试过的 bookUid（成功或失败都记），防止反复重刮。
  final Set<String> _attempted = <String>{};

  /// 串行执行器：在跑时再来的 [sweep] 不并发，本轮结束后用最新快照补一轮。
  late final CoalescedAsyncRunner<void> _runner = CoalescedAsyncRunner(
    _sweepLatest,
  );

  /// 最近一次 [sweep] 送来、还没有哪一轮取走的快照（每份都是整库，后到的盖住先到的）。
  List<VideoBookRow>? _latestBooks;

  /// 本进程是否已跑过存量子篇海报清理。
  /// 判据幂等，跑一次就够；失败也记，不在同一进程里反复重扫全库。
  bool _reclaimedMemberCovers = false;

  /// dispose 后置位，让跑到一半的循环在下一本之前收手。
  bool _disposed = false;

  /// 复用同一个本地 service 实例，避免重复组装目录与 artifact 校验器。
  CoverScraperService? _service;

  /// 本本之间节流用的可取消定时器 + 它的唤醒信号。
  ///
  /// 不能用裸 `Future.delayed`：那个 Timer 无法取消，页面 dispose 后它仍挂在事件
  /// 循环上——真机是白等一拍，widget 测试里则直接踩 flutter_test 的
  /// `!timersPending` 断言（与 BUG-834 同一类孤儿 async）。这里持有 Timer 并在
  /// [dispose] 里 cancel + 立刻完成 completer，让挂起的 [sweep] 循环马上醒来看到
  /// `_disposed` 并收手。
  Timer? _delayTimer;
  Completer<void>? _delayCompleter;

  /// 本进程已检查过的条目数，供测试断言与调试。
  int get attemptedCount => _attempted.length;

  /// 扫一遍 [books]，对「兼容导入 + 本地 + 本进程没检查过」的书检查 sidecar。
  ///
  /// 幂等且可重复调用：已在跑时记下这份快照、本轮结束后补一轮（不并发）；返回的
  /// Future 在补的那一轮之后完成。全程不抛——单本失败
  /// 由 [CoverScraperService.scrapeLibrary] 收成 [ScrapeFailed] 继续下一本，整轮
  /// 异常只吞在本方法边界（后台静默任务不该把页面搞崩），下次进页面自然重试。
  Future<void> sweep(List<VideoBookRow> books) {
    if (_disposed) return Future<void>.value();
    _latestBooks = books;
    return _runner.trigger();
  }

  Future<void> _sweepLatest() async {
    final List<VideoBookRow>? books = _latestBooks;
    _latestBooks = null;
    if (books == null || _disposed) return;
    // 总闸关 = 连「哪些书未处理」的本地库查询都省掉。
    if (_isEnabled != null && !_isEnabled()) return;
    try {
      // 存量清理先于本轮 sidecar 检查；判据幂等且不需要
      // CoverScraperService，本进程只跑一次。
      if (!_reclaimedMemberCovers) {
        _reclaimedMemberCovers = true;
        try {
          await runMemberCoverCleanup(repo: _repo);
        } catch (_) {
          // 后台静默清理：失败不拖累刮削，下次启动重来。
        }
        if (_disposed) return;
      }

      final List<VideoBookRow> pending = await _pending(books);
      if (pending.isEmpty || _disposed) return;

      final CoverScraperService service = _service ??= await _serviceFactory();
      if (_disposed) return;

      for (final VideoBookRow book in pending) {
        _attempted.add(book.bookUid);
      }

      // 逐本流：scrapeLibrary 内部已处理封面来源保护、sidecar 扫描和单本异常；
      // 这里只负责节流和中止。
      for (final VideoBookRow book in pending) {
        if (_disposed) return;
        await service.scrapeLibrary(<VideoBookRow>[book]).drain<void>();
        if (_disposed) return;
        await _throttle();
      }
    } catch (_) {
      // 后台静默刮削：整轮失败不影响页面。已进 _attempted 的书本进程不再重试，
      // 下次启动重来（资料是可重建缓存，丢一轮无害）。
    }
  }

  /// 本本之间的可取消等待。零间隔（测试）直接返回已完成 future，连 Timer 都不建。
  Future<void> _throttle() {
    if (_delay <= Duration.zero || _disposed) return Future<void>.value();
    final Completer<void> completer = Completer<void>();
    _delayCompleter = completer;
    _delayTimer = Timer(_delay, () {
      if (!completer.isCompleted) completer.complete();
    });
    return completer.future;
  }

  /// 过滤出真正需要检查的书：兼容导入（无 sourceId）+ 本地路径 +
  /// 本进程未尝试过。历史元数据行不影响用户新放入的 sidecar；已登记来源仍走
  /// 来源级 AniDB 主源 / TMDB 补源 / NFO 流程。
  Future<List<VideoBookRow>> _pending(List<VideoBookRow> books) =>
      Future<List<VideoBookRow>>.value(<VideoBookRow>[
        for (final VideoBookRow b in books)
          if (b.sourceId == null &&
              _isLocal(b) &&
              !_attempted.contains(b.bookUid))
            b,
      ]);

  /// 本地文件视频判据：与 [CoverScraperService] 一致——网络流地址（http(s) 与
  /// IPTV 频道的 rtsp / rtmp / udp …，[isNetworkOnlyVideoPath]）是远端/流媒体。
  /// 本地 `.strm` 流指针照常算本地：Kodi / Jellyfin 的 `.strm` 库常在同目录带
  /// 同名 NFO / 海报 sidecar，这里只找 sidecar、不读媒体本体。
  static bool _isLocal(VideoBookRow book) {
    final String path = rootRegistry.localPathOrEmpty(book.videoPath);
    return path.isNotEmpty && !isNetworkOnlyVideoPath(path);
  }

  /// 忘掉某本的「本进程已尝试」记录，并丢弃缓存的本地封面 service。
  void forget(String bookUid) {
    _attempted.remove(bookUid);
    _service = null;
  }

  /// 停止后续刮削（页面 dispose 时调用）。跑到一半的那本会完成当前一步后退出，
  /// 挂在节流等待上的循环则被立刻唤醒 —— 绝不留下 pending Timer（BUG-834 类）。
  void dispose() {
    _disposed = true;
    _delayTimer?.cancel();
    _delayTimer = null;
    final Completer<void>? completer = _delayCompleter;
    _delayCompleter = null;
    if (completer != null && !completer.isCompleted) completer.complete();
  }
}
