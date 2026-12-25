/// 视频文件技术规格的读取与按需探测（v95）。
///
/// UI 的约束决定了这个模块的形状：库页在 `build` 里同步渲染几十张卡，**不能 await**。
/// 所以对外只有一个同步读 [specsFor]（命中内存缓存就给，没有就返回 null），另有一个
/// [prime] 让调用方把「我这一屏要用到的路径」交进来——GridView 只 build 可见项与缓存
/// 区，于是天然只探可见的那些，不会因为库里有几千个文件就把它们全 ffprobe 一遍。
///
/// 三层：内存 map（渲染读它）→ `video_file_specs` 表（跨启动持久）→ ffprobe（最后手段）。
///
/// 失效判据是「文件大小 + 修改时刻 + 探测器字段集版本」三者全等，任一不同就重探：
/// 用户换了个同名的高清片源、补录了音轨，或者我们自己扩了探测字段，缓存都必须让路。
library;

import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi_engine/media/video/bluray/bluray_probe.dart';
import 'package:fushi_engine/media/video/bluray/bluray_source.dart';
import 'package:fushi_engine/media/video/intake/video_storage_presence.dart'
    show videoStorageVolumeOnline, videoStorageVolumeRoot;
import 'package:fushi_engine/media/video/strm_file.dart'
    show lacksLocalMediaFile;
import 'package:fushi_engine/media/video/video_content_fingerprint.dart'
    show videoFilesReplaced;
import 'package:fushi_engine/media/video/video_duration_probe.dart';
import 'package:fushi_engine/media/video/video_member_file.dart'
    show videoMemberPresencePath;
import 'package:fushi_engine/media/video/organize/video_library_listing.dart'
    show videoFileSpecsByLocalPath;

/// 同时在跑的 ffprobe 进程数上限。
///
/// 2 而不是更多：探测只读 header（几十毫秒），瓶颈是进程启动与磁盘寻道；开太多会在
/// 机械盘/网络盘上互相抢寻道，反而更慢，还会跟正在播放的视频抢 IO。
const int kVideoSpecsProbeConcurrency = 2;

/// 等待队列的容量上限。
///
/// 队列是**栈**：最近一次 [VideoSpecsService.prime] 交进来的路径就是用户正在看的
/// 那一屏，必须最先探。溢出时从**栈底**丢——栈底恰好是最早入队、早已滚出视口的那些，
/// 丢掉它们没有任何损失（下次滚回去会重新 prime）。
///
/// 没有这个上限时，快速下滑几秒就能把几百条早已离屏的路径排进队列，而当前视口排在
/// 队尾，角标要等前面几百个 ffprobe 跑完才浮出来。
const int kVideoSpecsQueueCapacity = 256;

/// 探测没得出结论后，同一路径的重试冷却（BUG-2571）。
///
/// 「没得出结论」（超时 / 后端不回包 / 没有 ffprobe）是**可自愈**状态：导入期
/// ffmpeg-kit 被封面抽帧占满时成片超时，等这阵过去就能探出来。所以不能像
/// 「探完了，这文件没有规格」那样永久记账，但也不能立刻重排——那会在最忙的时候
/// 再加一轮必然超时的探测。冷却足够长到让当前那阵忙碌过去，又足够短到用户滚一会
/// 儿列表回来就会重试。
const Duration kVideoSpecsProbeRetryCooldown = Duration(seconds: 90);

/// 规格探测器的签名：给一个本地路径，返回探测结论。
typedef VideoSpecsProbe = Future<VideoProbeFacts> Function(String path);

/// 构造 [VideoSpecsService] 时**未显式传 `probe`** 所用的探测器。
///
/// 生产恒为 [probeVideoFacts]（真起 ffprobe），任何代码都不该改它。它存在只为一件事：
/// `AppModel.videoSpecsService` 自己 `new` 服务、不收探测器参数，widget 测试渲染真实
/// AppModel + 真实视频文件时，卡片角标会真起 ffprobe 子进程，与 FakeAsync 的 20s 超时
/// 计时器赛跑——装了 ffmpeg 的机器（含 CI 镜像）上随机报 pending timer。测试套件在
/// `test/flutter_test_config.dart` 把它换成不起进程的假探测器；测探测本身的测试显式传
/// `probe:`，不受影响。
@visibleForTesting
VideoSpecsProbe videoSpecsDefaultProbe = probeVideoFacts;

/// 规格服务。挂在 [AppModel] 之下，库页与详情页共用一份缓存。
class VideoSpecsService extends ChangeNotifier {
  VideoSpecsService(
    this._db, {
    VideoSpecsProbe? probe,
    DateTime Function() now = DateTime.now,
    Future<bool> Function(String volumeRoot) volumeOnline =
        videoStorageVolumeOnline,
    Timer Function(Duration, void Function()) startTimer = Timer.new,
  }) : probe = probe ?? videoSpecsDefaultProbe,
       _now = now,
       _volumeOnline = volumeOnline,
       _startTimer = startTimer {
    _replacedSub = videoFilesReplaced(
      _db,
    ).listen((Set<String> paths) => unawaited(_invalidateAll(paths)));
  }

  final FushiDatabase _db;

  /// 探测入口，可注入以便单测不真起 ffprobe。
  final VideoSpecsProbe probe;

  /// 冷却用的时钟，可注入以便单测不真等。
  final DateTime Function() _now;

  /// 某个存储卷现在在不在线，可注入以便单测模拟拔盘。
  final Future<bool> Function(String volumeRoot) _volumeOnline;

  /// 起一次性定时器，可注入以便单测不真等。只给 [_armWake] 用。
  final Timer Function(Duration, void Function()) _startTimer;

  /// 文件在原地被换掉的通知（来源重扫等复查出来的）。
  late final StreamSubscription<Set<String>> _replacedSub;

  /// 已知规格。**value 可为 null**：null = 已经查过、这个文件**确实**给不出规格
  /// （无视频流的容器 / 坏文件 / 流 URL），用来防止对同一个文件反复重探。
  ///
  /// 「这次没探成」（超时 / 没有 ffprobe）**不进这张表**——那不是结论，走
  /// [_retryAfter] 的冷却重试。两者混为一谈是 BUG-2571 的根因。
  final Map<String, VideoProbeFacts?> _cache = <String, VideoProbeFacts?>{};

  final Queue<String> _queue = Queue<String>();
  final Set<String> _queued = <String>{};

  /// 在途探测：路径 → 那一次探测的 Future。**「已排队」与「正在跑」共用这一张表**，
  /// 于是同一文件同时只会有一个 ffprobe，也只会有一个 Future 被多方 await（见 [_schedule]）。
  final Map<String, Future<VideoProbeFacts?>> _inFlight =
      <String, Future<VideoProbeFacts?>>{};

  /// 已排队但还没轮到的路径 → 它那一次探测的 completer。出队时交给 [_pump]。
  final Map<String, Completer<VideoProbeFacts?>> _pending =
      <String, Completer<VideoProbeFacts?>>{};

  /// 每个路径当前有几个活着的 widget 需要它。见 [retain] / [release]。
  final Map<String, int> _holds = <String, int>{};

  /// 探测没得出结论（超时 / 后端不回包 / 没有 ffprobe）的路径 → 冷却到期时刻。
  ///
  /// 它**不是** [_cache] 的一部分：这些路径没有结论，`isResolved` 必须保持 false，
  /// 将来还要再探。冷却只用来防止「立刻重排 → 立刻再超时」的空转风暴。
  final Map<String, DateTime> _retryAfter = <String, DateTime>{};

  /// 上一次去探时文件读不到（盘离线 / 文件不在）的路径。它们**没有结论**：再读到时先
  /// 看库里那行还新不新鲜，不直接起 ffprobe。
  final Set<String> _unreadable = <String>{};

  /// 查明不在线的存储卷 → 这个判断的有效期。有效期内同卷的文件不再逐个 stat。
  final Map<String, DateTime> _offlineVolumes = <String, DateTime>{};

  /// 有需求被它卡住的离线存储 → 下一次放一个文件去试的时刻，与到那时已经等了多久。
  final Map<String, ({DateTime at, Duration wait})> _wakes =
      <String, ({DateTime at, Duration wait})>{};

  /// 等 [_wakes] 里最早那一刻的一次性定时器；没有在跑的需求就不设。见 [_armWake]。
  Timer? _wakeTimer;

  /// 正在探、还没下结论也没搁下的路径。见 [_start]。
  final Set<String> _unsettled = <String>{};

  /// 正在探的时候又被换掉的路径：这一趟的结果作废，接着重探。
  final Set<String> _replacedInFlight = <String>{};

  /// 还开着的成批需求（[openDemand]）。它们的路径不进 [_queue]：那是给视口用的栈，
  /// 满了从栈底丢，而「全库筛一遍」的路径一条都不能丢。
  final Set<VideoSpecsDemand> _demands = <VideoSpecsDemand>{};

  /// 真正在跑 ffprobe 的个数（**不含**还在栈里等的）。
  int _running = 0;
  bool _disposed = false;

  /// 同步读一个文件的规格。没探过或探不出返回 null。
  ///
  /// **不触发探测**——渲染路径必须是纯读。要探请先调 [prime]。
  VideoProbeFacts? specsFor(String? filePath) {
    if (filePath == null || filePath.isEmpty) return null;
    return _cache[filePath];
  }

  /// 是否已经对这个路径有过结论（不论探到与否）。
  ///
  /// 「这次没探成」「这次读不到文件」不算结论——那条路径还会重探，所以这里仍是 false。
  /// 本来就没有文件可探的（[isVideoSpecsProbeable] 为假）恒有结论：没有规格。
  bool isResolved(String? filePath) =>
      filePath != null &&
      (_cache.containsKey(filePath) || !isVideoSpecsProbeable(filePath));

  /// 这个路径上一次探测没得出结论，且冷却还没过。
  ///
  /// 只拦[prime]（滚动触发的批量预取）。[resolve] 是用户点开详情页的显式动作，
  /// 一律立刻重探——与下拉刷新清封面失败账本同一条纪律：用户明示要结果就再试。
  bool _inRetryCooldown(String path) {
    final DateTime? until = _retryAfter[path];
    if (until == null) return false;
    if (_now().isBefore(until)) return true;
    _retryAfter.remove(path);
    return false;
  }

  /// 把一批路径纳入视野：先一条查询批量读库，仍缺的排进后台探测队列。
  ///
  /// 幂等且可高频调用——库页每次滚动都会调它，已知的路径直接跳过。
  Future<void> prime(Iterable<String> filePaths) async {
    if (_disposed) return;
    final List<String> unknown = <String>[
      for (final String path in filePaths.toSet())
        if (!isResolved(path) &&
            !_inFlight.containsKey(path) &&
            !_inRetryCooldown(path))
          path,
    ];
    if (unknown.isEmpty) return;
    // 库里没有、或已过期 → 压进探测栈。
    for (final String path in await _loadStored(unknown)) {
      unawaited(_schedule(path));
    }
  }

  /// 开一份成批需求：调用方要一大批（可以是全库）路径的规格，而不只是眼前这一屏。
  /// 用完必须 [VideoSpecsDemand.close]，没探到的随之撤掉。
  ///
  /// [onSettled]：需求里的路径得出了结论，连同规格一起给。[onDeferred]：有一条没探成，
  /// 先搁下了。[onInvalidated]：有文件被换掉，之前的结论作废（不一定是需求里的）。
  VideoSpecsDemand openDemand({
    void Function(Map<String, VideoProbeFacts?> settled)? onSettled,
    void Function(String path)? onDeferred,
    VoidCallback? onInvalidated,
  }) {
    final VideoSpecsDemand demand = VideoSpecsDemand._(
      this,
      onSettled,
      onDeferred,
      onInvalidated,
    );
    if (!_disposed) _demands.add(demand);
    return demand;
  }

  /// 用库里仍新鲜的行填缓存，返回还没有结论的那些（要真探的）。
  Future<List<String>> _loadStored(List<String> unknown) async {
    // 先批量读库：绝大多数情况下这一步就够了，一条 IN 查询换掉几十次 ffprobe。
    //
    // 整段裹 try：本方法是从 widget 的 initState 里 fire-and-forget 调用的，抛出去
    // 就是无人接管的异步错误。db 在卡片还挂着时被关掉是真实场景（数据根迁移、切
    // Profile、恢复备份都会 close/reopen FushiDatabase），那时应当安静地退化成
    // 「这批没读到」，而不是把异常抛进 zone。
    Map<String, VideoFileSpecRow> rows = const <String, VideoFileSpecRow>{};
    try {
      rows = await videoFileSpecsByLocalPath(_db, unknown);
    } catch (e) {
      debugPrint('[VideoSpecsService] prime read failed: $e');
    }
    if (_disposed) return const <String>[];

    final Map<String, VideoProbeFacts?> known = <String, VideoProbeFacts?>{};
    final List<String> missing = <String>[];
    for (final String path in unknown) {
      final VideoFileSpecRow? row = rows[path];
      final VideoProbeFacts? facts = row == null
          ? null
          : await _factsFromRow(path, row);
      if (facts != null) {
        known[path] = facts;
        continue;
      }
      missing.add(path);
    }
    if (_disposed) return const <String>[];
    if (known.isNotEmpty) _conclude(known);
    return missing;
  }

  /// 立刻探一个文件并等结果（详情页用：只有一个文件，值得等）。
  ///
  /// 与队列共用缓存、失效判据**和在途集合**，不会重复探。
  Future<VideoProbeFacts?> resolve(String filePath) async {
    if (isResolved(filePath)) return _cache[filePath];
    // 用户明示要这一个：盘可能刚接回来，不沿用「不在线」的旧判断。
    _offlineVolumes.remove(videoStorageVolumeRoot(filePath));

    // 同一个文件很容易两条路径同时进来：集卡渲染 prime() 把它排进栈，用户紧接着
    // 打开该集的「媒体信息」弹窗触发 resolve()。共用在途表就只探一次——否则会起第二个
    // ffprobe，正好废掉 kVideoSpecsProbeConcurrency 想守的东西（别跟正在播放的视频抢 IO）。
    final Future<VideoProbeFacts?>? inFlight = _inFlight[filePath];
    if (inFlight != null) {
      _bumpToTop(filePath);
      return inFlight;
    }

    VideoFileSpecRow? row;
    try {
      row = await _db.videoFileSpec(rootRegistry.toStored(filePath));
    } catch (e) {
      // 与 prime() 同理：db 可能已在别处被关掉，安静退化成「没缓存」去现探。
      debugPrint('[VideoSpecsService] resolve read failed for "$filePath": $e');
    }
    if (_disposed) return null;
    if (row != null) {
      final VideoProbeFacts? facts = await _factsFromRow(filePath, row);
      if (_disposed) return null;
      if (facts != null) {
        _conclude(<String, VideoProbeFacts?>{filePath: facts});
        return facts;
      }
    }

    // **不自己起探测**：压栈顶再等。栈顶意味着下一个空出来的槽就是它的，用户打开的
    // 那个文件依然最先探；而并发闸门只有 [_pump] 一个执行入口，`kVideoSpecsProbeConcurrency`
    // 才是真上限。早先这里直接起探测，闸门只管住队列那一半，详情页一开就能有 3 个
    // ffprobe 同时跑。
    return _schedule(filePath);
  }

  /// 排一次探测，**同一路径共用同一个 Future**。
  ///
  /// 这是**唯一**的探测入口：队列消费与详情页直探都经过它，所以「一个文件同时被探
  /// 两次」和「并发数越过上限」在结构上不可能发生，而不是靠两处各自记得检查对方的集合。
  Future<VideoProbeFacts?> _schedule(String path) {
    final Future<VideoProbeFacts?>? existing = _inFlight[path];
    if (existing != null) {
      _bumpToTop(path);
      return existing;
    }
    final Completer<VideoProbeFacts?> completer = Completer<VideoProbeFacts?>();
    _pending[path] = completer;
    _inFlight[path] = completer.future;
    _queue.addLast(path);
    _queued.add(path);
    while (_queue.length > kVideoSpecsQueueCapacity) {
      // 栈底 = 最早入队 = 早就滚出视口。丢掉不写缓存（没有得出任何结论），
      // 于是 isResolved 仍为 false，下次滚回去会重新排。
      final String dropped = _queue.removeFirst();
      _queued.remove(dropped);
      _inFlight.remove(dropped);
      _pending.remove(dropped)?.complete(null);
    }
    _pump();
    return completer.future;
  }

  /// 把一个还没轮到的路径提到栈顶（用户又滚回来了，或正好打开了它的详情页）。
  /// 声明「有一个活着的 widget 正需要这个路径」。与 [release] 成对。
  ///
  /// 队列纪律（FIFO 还是 LIFO）本身拿不到「谁在视口里」这个信息，而 widget 的生命
  /// 周期拿得到，且对两种宿主形状都成立：
  ///  * 惰性库页（`SliverGrid.builder`）——滚出视口即 dispose，队列自然收敛到当前屏；
  ///  * 非惰性合集页（`FushiReorderableGrid` 全量构建）——整页关闭才 dispose，于是
  ///    整季按构建序（= 从上到下）排队，这也正是那一页想要的顺序。
  ///
  /// 没有它时，快速下滑几秒就能把几百条早已离屏的路径留在队列里，当前视口排在最后。
  void retain(String path) {
    if (path.isEmpty) return;
    _holds[path] = (_holds[path] ?? 0) + 1;
  }

  /// 撤回一次 [retain]。最后一个持有者走人、且该路径**还没轮到探测**时把它撤下队列。
  ///
  /// 已经在跑的不撤——ffprobe 进程已经起来了，半路丢弃只会浪费掉已付出的开销，
  /// 而结果本身跨启动有效（落库），下次滚回来直接命中。
  void release(String path) {
    if (path.isEmpty) return;
    final int? held = _holds[path];
    if (held == null) return;
    if (held > 1) {
      _holds[path] = held - 1;
      return;
    }
    _holds.remove(path);
    if (!_queued.contains(path)) return; // 已在跑 / 已完成
    _queue.remove(path);
    _queued.remove(path);
    _inFlight.remove(path);
    // 不写 _cache：没有得出任何结论，isResolved 保持 false，下次滚回来会重新排。
    _pending.remove(path)?.complete(null);
  }

  void _bumpToTop(String path) {
    if (!_queued.contains(path)) return; // 已经在跑，无所谓次序
    _queue.remove(path);
    _queue.addLast(path);
  }

  /// 把栈跑到并发上限。每完成一个就再拉一个，不用定时器轮询。
  ///
  /// 视口的栈优先，栈空了才轮到成批需求：全库补探不能挡住用户正在看的那一屏。
  void _pump() {
    while (!_disposed &&
        _running < kVideoSpecsProbeConcurrency &&
        _queue.isNotEmpty) {
      final String path = _queue.removeLast();
      _queued.remove(path);
      final Completer<VideoProbeFacts?>? completer = _pending.remove(path);
      if (completer == null) continue; // 已被溢出丢弃

      // **出队时才复查缓存**：入队到出队之间隔着前面所有排队项，这中间详情页的
      // resolve() 或别处完全可能已经把它探完写进缓存。不复查就是对同一个文件起
      // 第二个 ffprobe。
      if (_cache.containsKey(path)) {
        _inFlight.remove(path);
        completer.complete(_cache[path]);
        continue;
      }

      _start(path, completer);
    }
    while (!_disposed && _running < kVideoSpecsProbeConcurrency) {
      final String? path = _nextDemanded();
      if (path == null) return;
      final Completer<VideoProbeFacts?> completer =
          Completer<VideoProbeFacts?>();
      _inFlight[path] = completer.future;
      _start(path, completer);
    }
  }

  /// 成批需求里下一条该探的路径。
  String? _nextDemanded() {
    for (final VideoSpecsDemand demand in _demands) {
      final String? path = demand._next();
      if (path != null) return path;
    }
    return null;
  }

  /// 占一个槽真探 [path]。调用方已把它登记进 [_inFlight]。
  void _start(String path, Completer<VideoProbeFacts?> completer) {
    _running++;
    unawaited(() async {
      VideoProbeFacts? result;
      try {
        do {
          _unsettled.add(path);
          result = await _probeAndStore(path);
        } while (!_disposed && _replacedInFlight.remove(path));
      } catch (e) {
        // _probeAndStore 自己已经分层兜住了探测与落库的异常；这里是最后一道，
        // 保证无论如何都不会有未捕获异步错误，也不会把槽位漏掉。
        debugPrint('[VideoSpecsService] probe task failed for "$path": $e');
      } finally {
        _running--;
        // 走到这里仍没有着落（只有抛了意外异常才会）：当成没探成搁下。留在需求的待探里，
        // 下面的 [_pump] 会马上再把它拉出来，变成空转。
        if (_unsettled.remove(path) && !_disposed) _deferUnavailable(path);
        _inFlight.remove(path);
        if (!completer.isCompleted) completer.complete(result);
        _pump();
      }
    }());
  }

  /// 等队列与在途探测全部落地。
  ///
  /// 只给测试用。测试若靠「让出 N 轮事件循环」来等异步队列，N 就成了一个随实现层数
  /// 漂移的魔数——探测链上多包一层 `whenComplete` 就可能不够，表现为随机的
  /// 「should have been probed」失败，且会把未完成的任务漏给下一个用例。
  @visibleForTesting
  Future<void> drain() async {
    while (!_disposed && (_inFlight.isNotEmpty || _queue.isNotEmpty)) {
      if (_inFlight.isEmpty) {
        // 队列里还有，但还没被 _pump 拉起来——让出一轮再看。
        await Future<void>.delayed(Duration.zero);
        continue;
      }
      await Future.wait<VideoProbeFacts?>(
        _inFlight.values.toList(growable: false),
      );
    }
  }

  /// 丢弃一个文件的缓存（文件被删/被替换时）。
  Future<void> invalidate(String filePath) =>
      _invalidateAll(<String>{filePath});

  Future<void> _invalidateAll(Set<String> paths) async {
    for (final String path in paths) {
      _cache.remove(path);
      _unreadable.remove(path);
      // 换了内容就该立刻能重探：连「上次没探成」的冷却一起作废。
      _retryAfter.remove(path);
      if (_inFlight.containsKey(path) && !_queued.contains(path)) {
        _replacedInFlight.add(path);
      }
      try {
        await _db.deleteVideoFileSpec(rootRegistry.toStored(path));
      } catch (e) {
        // 与 prime()/resolve() 同理：db 可能已在别处被关掉。内存缓存已经清了，
        // 库里那行过期就过期，失效判据（大小+修改时刻+字段集版本）下次会兜住。
        debugPrint('[VideoSpecsService] invalidate failed for "$path": $e');
      }
      if (_disposed) return;
    }
    for (final String path in paths) {
      for (final VideoSpecsDemand demand in _demands) {
        demand._requeue(path);
      }
      // 屏幕上正显示着它：角标只在挂上时交一次，这里替它重排。
      if (_holds.containsKey(path) && !isResolved(path)) {
        unawaited(_schedule(path));
      }
    }
    _pump();
    for (final VideoSpecsDemand demand in _demands.toList()) {
      demand.onInvalidated?.call();
    }
    if (!_disposed) notifyListeners();
  }

  /// 记下结论并告诉所有在等的：成批需求、角标与规格面板。
  void _conclude(Map<String, VideoProbeFacts?> settled) {
    _cache.addAll(settled);
    for (final String path in settled.keys) {
      _unsettled.remove(path);
      _retryAfter.remove(path);
      _unreadable.remove(path);
    }
    for (final VideoSpecsDemand demand in _demands.toList()) {
      demand._settle(settled);
    }
    notifyListeners();
  }

  /// 真探一次并落库。
  ///
  /// **三种「没有规格」分开处理**：探完了、文件确实给不出（终局，记 null，别再问）；这次
  /// 没探成（[_deferUnavailable]）；这次读不到文件（[_deferUnreadable]）——后两种都没有
  /// 结论，只搁下。落库失败不算探测失败：只是丢了跨启动的缓存，本次会话探到的照样有效。
  Future<VideoProbeFacts?> _probeAndStore(String path) async {
    final String? volume = videoStorageVolumeRoot(path);
    if (volume != null && _knownOffline(volume)) {
      _deferUnreadable(path, offlineVolume: volume);
      return null;
    }
    final (:FileStat? stat, :bool offline) = await _look(path, volume);
    if (_disposed) return null;
    if (stat == null) {
      _deferUnreadable(path, offlineVolume: offline ? volume : null);
      return null;
    }

    if (_unreadable.contains(path)) {
      final VideoProbeFacts? stored = await _storedFacts(path);
      if (_disposed || _replacedInFlight.contains(path)) return null;
      if (stored != null) {
        _conclude(<String, VideoProbeFacts?>{path: stored});
        return stored;
      }
    }

    VideoProbeFacts facts;
    bool answered = true;
    try {
      // 蓝光标题的规格直接从它自己的 MPLS 读：ffprobe 不认 `.mpls`，退而去探
      // `STREAM/*.m2ts` 既慢（BD 的 m2ts 实测一条 18~75 秒）又给不出多段正片的真实
      // 总时长。走注入的 [probe] 之外的一条路，所以单测注入的假探测器对 BD 无效——
      // BD 分支本来就不需要 ffmpeg 后端。
      facts = isBlurayPlaylistPath(path)
          ? await probeBlurayPlaylistFacts(path)
          : await probe(path);
    } catch (e) {
      debugPrint('[VideoSpecsService] probe failed for "$path": $e');
      facts = VideoProbeFacts.empty;
      answered = false;
    }
    if (_disposed || _replacedInFlight.contains(path)) return null;
    // 什么都没探到，可能是探的时候盘被拔了：那不是这个文件的结论。
    if (facts.isEmpty &&
        (await _stat(path)).type == FileSystemEntityType.notFound) {
      final (stat: FileStat? again, :bool offline) = await _look(path, volume);
      if (!_disposed) {
        // 转眼又读到了 = 刚才掉过线，与离线同样处理，等下一次试。
        _deferUnreadable(
          path,
          offlineVolume: offline || again != null ? volume : null,
        );
      }
      return null;
    }
    if (_disposed) return null;
    if (facts.isUnavailable) {
      _deferUnavailable(path);
      return null;
    }
    final VideoProbeFacts? conclusion = facts.isEmpty ? null : facts;
    _conclude(<String, VideoProbeFacts?>{path: conclusion});
    if (answered) {
      // 有文件探出了结论 = 后端这会儿是通的：之前没探成、冷却也过了的那些值得再试。
      for (final VideoSpecsDemand demand in _demands) {
        demand._requeueUnavailable();
      }
    }
    // 不落空壳行：它会让失效判据也跟着失灵。
    if (conclusion == null) return null;
    try {
      await _db.upsertVideoFileSpec(
        videoFileSpecCompanion(
          filePath: path,
          facts: conclusion,
          fileSizeBytes: stat.size,
          fileModifiedAt: stat.modified.millisecondsSinceEpoch,
        ),
      );
    } catch (e) {
      // 库写不进去（磁盘满 / 迁移中把 db 关了 / 约束冲突）不影响本次结果，
      // 只是下次启动要重探一遍。
      debugPrint('[VideoSpecsService] persist failed for "$path": $e');
    }
    return conclusion;
  }

  /// BUG-2571：**这次**没探成（超时 / 后端不回包 / 没有 ffprobe），不是这个文件没有规格。
  /// 绝不能写进 [_cache]——那是终局结论，写进去就等于把整库在最忙的那几分钟里一次性判死。
  void _deferUnavailable(String path) {
    _unsettled.remove(path);
    _retryAfter[path] = _now().add(kVideoSpecsProbeRetryCooldown);
    for (final VideoSpecsDemand demand in _demands.toList()) {
      demand._defer(path, _DeferCause.unavailable);
    }
  }

  /// BUG-6847：这次读不到文件。[offlineVolume] 非 null = 它所在的存储不在线；null = 存储
  /// 在线、文件不在原处（真删了，或挂在 `/` 下看不出来的网络挂载掉了）。两种都不是「没有
  /// 规格」，也都不碰库里已有的那一行。
  void _deferUnreadable(String path, {required String? offlineVolume}) {
    _unsettled.remove(path);
    _unreadable.add(path);
    _retryAfter[path] = _now().add(kVideoSpecsProbeRetryCooldown);
    for (final VideoSpecsDemand demand in _demands.toList()) {
      demand._defer(path, _DeferCause.unreadable, offlineVolume: offlineVolume);
    }
    if (offlineVolume == null || _wakes.containsKey(offlineVolume)) return;
    _wakes[offlineVolume] = (
      at: _now().add(kVideoSpecsProbeRetryCooldown),
      wait: kVideoSpecsProbeRetryCooldown,
    );
    _armWake();
  }

  /// 按 [_wakes] 重设唯一的那个定时器：响在最早一块存储该再试的那一刻。
  ///
  /// 断的只是几秒时，同一块存储剩下的文件已经全搁下了，没有人再去读它，「读到就重排」等不到
  /// 第一个读的人；这个定时器就是去读第一下的人。没有在跑的需求（暂停 / 关掉 / 销毁）就撤掉。
  void _armWake() {
    _wakeTimer?.cancel();
    _wakeTimer = null;
    if (_disposed || _demands.isEmpty) _wakes.clear();
    if (_wakes.isEmpty || _demands.every((VideoSpecsDemand d) => d._paused)) {
      return;
    }
    final DateTime at = _wakes.values
        .map((({DateTime at, Duration wait}) wake) => wake.at)
        .reduce((DateTime a, DateTime b) => a.isBefore(b) ? a : b);
    final Duration delay = at.difference(_now());
    _wakeTimer = _startTimer(
      delay.isNegative ? Duration.zero : delay,
      _tryOfflineVolumes,
    );
  }

  /// 到点的每块存储各放**一个**文件去试：读到了（或查明存储在线）[_volumeAnswered] 就放开
  /// 其余的；仍不在线就把下一次的间隔翻倍。不设上限：一直离线时总次数按对数增长（一整天约
  /// 十次），代价是离线越久、接回来后自动发现得越晚，最多再等已经离线的那么久——用户动一下
  /// 筛选或回到本页都会立刻全部再试，不必等它。
  void _tryOfflineVolumes() {
    final DateTime now = _now();
    for (final String volume in _wakes.keys.toList()) {
      final ({DateTime at, Duration wait}) wake = _wakes[volume]!;
      if (now.isBefore(wake.at)) continue;
      final Duration wait = wake.wait * 2;
      _wakes[volume] = (at: now.add(wait), wait: wait);
      _offlineVolumes.remove(volume);
      for (final VideoSpecsDemand demand in _demands) {
        if (demand._requeueOneOf(volume)) break;
      }
    }
    _armWake();
    _pump();
  }

  /// 原盘成员按它背后真实存在的文件判（蓝光分集是虚拟路径）。
  static Future<FileStat> _stat(String path) =>
      FileStat.stat(videoMemberPresencePath(path));

  /// 看一眼 [path]：读到给 [stat]，读不到时 [offline] 说是不是因为存储不在线。
  ///
  /// 存储一旦答话就放开因它离线而搁下的其余文件——哪怕这一个文件真的没了。
  Future<({FileStat? stat, bool offline})> _look(
    String path,
    String? volume,
  ) async {
    FileStat stat = await _stat(path);
    if (stat.type == FileSystemEntityType.notFound) {
      if (await _storageOffline(volume)) return (stat: null, offline: true);
      // 问存储的当口可能刚接回来：上面那次「不在」作不得数，再看一次。
      stat = await _stat(path);
    }
    if (!_disposed) _volumeAnswered(volume);
    return (
      stat: stat.type == FileSystemEntityType.notFound ? null : stat,
      offline: false,
    );
  }

  /// [volume] 刚查明不在线，且判断还在有效期内。
  bool _knownOffline(String volume) {
    final DateTime? until = _offlineVolumes[volume];
    if (until == null) return false;
    if (_now().isBefore(until)) return true;
    _offlineVolumes.remove(volume);
    return false;
  }

  /// 文件不在时问一次它的存储在不在线（判不出是哪块存储按不在线算，口径同
  /// `videoRowFilePresence`）。
  Future<bool> _storageOffline(String? volume) async {
    if (volume == null || _knownOffline(volume)) return true;
    if (await _volumeOnline(volume)) return false;
    _offlineVolumes[volume] = _now().add(kVideoSpecsProbeRetryCooldown);
    return true;
  }

  /// [volume] 在线（有文件读到，或查明挂载在）：因它离线而搁下的重新排队。
  void _volumeAnswered(String? volume) {
    if (volume == null) return;
    _offlineVolumes.remove(volume);
    if (_wakes.remove(volume) != null) _armWake();
    for (final VideoSpecsDemand demand in _demands) {
      demand._requeueVolume(volume);
    }
    // 放开的这批没有别的唤醒了（定时器刚撤）：读库时发现存储恢复的那条路径不经过探测收尾。
    _pump();
  }

  /// 库里存着的、现在能用的规格；没有 / 过期为 null。
  Future<VideoProbeFacts?> _storedFacts(String path) async {
    try {
      final VideoFileSpecRow? row = await _db.videoFileSpec(
        rootRegistry.toStored(path),
      );
      return row == null ? null : await _factsFromRow(path, row);
    } catch (e) {
      debugPrint('[VideoSpecsService] stored read failed for "$path": $e');
      return null;
    }
  }

  /// 库行 [row] 此刻能不能当 [path] 的规格：文件在就比大小与修改时刻；存储不在线时没法比，
  /// 沿用上次探到的（离线的片子规格没变，只是此刻读不到）；存储在线而文件不在，不用。
  /// 查不出来（文件系统抛异常）也不用，不往外抛：批量读库里的一条不能让整批没有下文。
  Future<VideoProbeFacts?> _factsFromRow(
    String path,
    VideoFileSpecRow row,
  ) async {
    if (row.probeVersion != kVideoProbeFieldSetVersion) return null;
    final String? volume = videoStorageVolumeRoot(path);
    if (volume != null && _knownOffline(volume)) {
      return videoProbeFactsFromRow(row);
    }
    try {
      final (:FileStat? stat, :bool offline) = await _look(path, volume);
      final bool usable = stat == null
          ? offline
          : stat.size == row.fileSizeBytes &&
                stat.modified.millisecondsSinceEpoch == row.fileModifiedAt;
      return usable ? videoProbeFactsFromRow(row) : null;
    } catch (e) {
      debugPrint('[VideoSpecsService] freshness check failed for "$path": $e');
      return null;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_replacedSub.cancel());
    _queue.clear();
    _queued.clear();
    // 还在等的 resolve() 必须收到结果，否则详情页那个 await 永远挂着。
    for (final Completer<VideoProbeFacts?> c in _pending.values) {
      if (!c.isCompleted) c.complete(null);
    }
    _pending.clear();
    _inFlight.clear();
    _holds.clear();
    _demands.clear();
    _armWake();
    super.dispose();
  }
}

/// [filePath] 有没有本机媒体文件可探。流地址、`.strm` 指针与 DVD 标题（虚拟路径）没有，
/// 给它们起 ffprobe 只会白起。角标、规格面板、筛选、控制通道都经服务问这一处。
bool isVideoSpecsProbeable(String filePath) =>
    filePath.isNotEmpty && !lacksLocalMediaFile(filePath);

/// 需求里的一条为什么被搁下。
enum _DeferCause {
  /// 探了但没探成（[VideoProbeFacts.isUnavailable]）。
  unavailable,

  /// 读不到文件。
  unreadable,
}

/// 一份成批的规格需求（[VideoSpecsService.openDemand]），给「按 4K / HDR 筛全库」这类
/// 要一大批路径都有结论的调用方。
///
/// 「交过了」与「有结论了」是两件事：[contains] 说前者，[VideoSpecsService.isResolved] 说
/// 后者。交进来的路径在得出结论前一直留在这里，不会被视口的栈挤掉；这一轮没得出结论的先
/// 搁下，重新排队只由事件触发，没有周期轮询：
///  * [retry]（用户又动了筛选 / 页面回到眼前）：全部重排，不看冷却——明示要结果就再试，
///    与 [VideoSpecsService.resolve] 同一条纪律；
///  * 别的文件探出了结论（说明后端又通了）：没探成的里冷却已过的重排；
///  * 同一块存储答话了（说明盘接回来了）：因它离线而搁下的重排；
///  * 离线存储的冷却到期：放**一个**文件去试，仍离线则间隔翻倍（只在需求没暂停时，见
///    [VideoSpecsService._tryOfflineVolumes]）；
///  * 文件被替换（[VideoSpecsService.invalidate]）。
/// 于是后端一直不可用时每条只试一轮就停；盘一直离线时整块只问一次在不在，之后按翻倍的间隔
/// 各问一次；有终局结论（确实没有规格）的不再探。
class VideoSpecsDemand {
  VideoSpecsDemand._(
    this._service,
    this.onSettled,
    this.onDeferred,
    this.onInvalidated,
  );

  final VideoSpecsService _service;

  /// 见 [VideoSpecsService.openDemand]。
  final void Function(Map<String, VideoProbeFacts?> settled)? onSettled;
  final void Function(String path)? onDeferred;
  final VoidCallback? onInvalidated;

  /// 交进来了，还在查库。
  final Set<String> _reading = <String>{};

  /// 等着探，或正在探（按交进来的次序）。
  final Set<String> _ready = <String>{};

  /// 这一轮没得出结论，等上面几种事件。
  final Map<String, ({_DeferCause cause, String? offlineVolume})> _deferred =
      <String, ({_DeferCause cause, String? offlineVolume})>{};

  bool _paused = false;
  bool _closed = false;

  bool get _dead => _closed || _service._disposed;

  /// 这一轮没有还能推进的了（搁下的不算）。
  bool get isIdle => _reading.isEmpty && _ready.isEmpty;

  /// [path] 已经交进来、还没得出结论。
  bool contains(String path) =>
      _reading.contains(path) ||
      _ready.contains(path) ||
      _deferred.containsKey(path);

  /// 交一批路径：先一条查询批量读库，仍缺的排队探。已交过的跳过；交进来时已经有结论的
  /// 当场报给 [onSettled]（调用方判的时候还没有）。
  Future<void> want(Iterable<String> paths) async {
    if (_dead) return;
    final Map<String, VideoProbeFacts?> known = <String, VideoProbeFacts?>{};
    final List<String> added = <String>[];
    for (final String path in paths.toSet()) {
      if (_service.isResolved(path)) {
        known[path] = _service.specsFor(path);
      } else if (!contains(path)) {
        added.add(path);
      }
    }
    _reading.addAll(added);
    if (known.isNotEmpty) onSettled?.call(known);
    if (added.isEmpty || _dead) return;
    final List<String> missing = await _service._loadStored(added);
    if (_dead) return;
    // 查库期间已经从别处得出结论的，[_settle] 已经拿掉。
    _ready.addAll(missing.where(_reading.remove));
    _service._pump();
  }

  /// 暂停：不再给它起新的探测（在跑的不打断）。交进来的照收。
  void pause() {
    _paused = true;
    _service._armWake();
  }

  /// 从 [pause] 恢复，并把搁下的再试一次。
  void resume() {
    _paused = false;
    retry();
  }

  /// 又明示要一次结果：搁下的全部重新排队。
  void retry() {
    if (_dead) return;
    _service._offlineVolumes.clear();
    _service._wakes.clear();
    _service._armWake();
    _ready.addAll(_deferred.keys);
    _deferred.clear();
    _service._pump();
  }

  /// 不再需要：还没轮到的全部撤掉（在跑的不打断，结果照样落库）。
  void close() {
    _closed = true;
    _service._demands.remove(this);
    _service._armWake();
    _reading.clear();
    _ready.clear();
    _deferred.clear();
  }

  /// 下一条该探的；视口那边已在排队 / 在跑的先跳过——它若没探成或被栈挤掉，这里还得补。
  String? _next() {
    if (_paused) return null;
    for (final String path in _ready) {
      if (!_service._inFlight.containsKey(path)) return path;
    }
    return null;
  }

  void _settle(Map<String, VideoProbeFacts?> settled) {
    final Map<String, VideoProbeFacts?> mine = <String, VideoProbeFacts?>{
      for (final MapEntry<String, VideoProbeFacts?> entry in settled.entries)
        if (contains(entry.key)) entry.key: entry.value,
    };
    if (mine.isEmpty) return;
    _reading.removeAll(mine.keys);
    _ready.removeAll(mine.keys);
    mine.keys.forEach(_deferred.remove);
    onSettled?.call(mine);
  }

  void _defer(String path, _DeferCause cause, {String? offlineVolume}) {
    if (!_ready.remove(path)) return;
    _deferred[path] = (cause: cause, offlineVolume: offlineVolume);
    onDeferred?.call(path);
  }

  void _requeue(String path) {
    if (_deferred.remove(path) != null) _ready.add(path);
  }

  void _requeueUnavailable() {
    for (final String path in _deferred.keys.toList()) {
      if (_deferred[path]!.cause == _DeferCause.unavailable &&
          !_service._inRetryCooldown(path)) {
        _requeue(path);
      }
    }
  }

  /// 从因 [volume] 离线而搁下的里放一条去试；暂停着或没有这样的返回 false。
  bool _requeueOneOf(String volume) {
    if (_paused) return false;
    for (final String path in _deferred.keys) {
      if (_deferred[path]!.offlineVolume != volume) continue;
      _requeue(path);
      return true;
    }
    return false;
  }

  void _requeueVolume(String volume) {
    for (final String path in _deferred.keys.toList()) {
      if (_deferred[path]!.offlineVolume == volume) _requeue(path);
    }
  }
}

/// DB 行 → 探测事实。
///
/// 刻意复用 [VideoProbeFacts] 而不是另立一个「已落库的规格」类：两者是同一份事实的
/// 两种存放形态，各写一个类就得写一套互转，还得保证两边字段永远同步。
VideoProbeFacts videoProbeFactsFromRow(VideoFileSpecRow row) => VideoProbeFacts(
  durationMs: row.durationMs,
  fileSizeBytes: row.fileSizeBytes,
  containerBitrate: row.containerBitrate,
  video: _videoStreamFromRow(row),
  audioTracks: decodeTrackListJson<AudioTrackFacts>(
    row.audioTracksJson,
    AudioTrackFacts.fromJson,
  ),
  subtitleTracks: decodeTrackListJson<SubtitleTrackFacts>(
    row.subtitleTracksJson,
    SubtitleTrackFacts.fromJson,
  ),
);

/// 视频流那部分全为空时返回 null——纯音频文件与「探到了但没视频流」应当同形。
VideoStreamFacts? _videoStreamFromRow(VideoFileSpecRow row) {
  if (row.width == null &&
      row.height == null &&
      row.videoCodec == null &&
      row.pixelFormat == null) {
    return null;
  }
  return VideoStreamFacts(
    codec: row.videoCodec,
    width: row.width,
    height: row.height,
    pixelFormat: row.pixelFormat,
    bitDepth: row.bitDepth,
    frameRateMilli: row.frameRateMilli,
    bitrate: row.videoBitrate,
    colorPrimaries: row.colorPrimaries,
    colorTransfer: row.colorTransfer,
    colorSpace: row.colorSpace,
  );
}

/// 探测事实 → 待写入的 DB 行。
VideoFileSpecsCompanion videoFileSpecCompanion({
  required String filePath,
  required VideoProbeFacts facts,
  required int fileSizeBytes,
  required int fileModifiedAt,
  DateTime? now,
}) {
  final VideoStreamFacts? video = facts.video;
  return VideoFileSpecsCompanion.insert(
    filePath: rootRegistry.toStored(filePath),
    fileSizeBytes: fileSizeBytes,
    fileModifiedAt: fileModifiedAt,
    probedAt: (now ?? DateTime.now()).millisecondsSinceEpoch,
    probeVersion: kVideoProbeFieldSetVersion,
    durationMs: Value<int?>(facts.durationMs),
    containerBitrate: Value<int?>(facts.containerBitrate),
    videoCodec: Value<String?>(video?.codec),
    width: Value<int?>(video?.width),
    height: Value<int?>(video?.height),
    pixelFormat: Value<String?>(video?.pixelFormat),
    bitDepth: Value<int?>(video?.bitDepth),
    frameRateMilli: Value<int?>(video?.frameRateMilli),
    videoBitrate: Value<int?>(video?.bitrate),
    colorPrimaries: Value<String?>(video?.colorPrimaries),
    colorTransfer: Value<String?>(video?.colorTransfer),
    colorSpace: Value<String?>(video?.colorSpace),
    audioTracksJson: Value<String>(
      encodeTrackListJson(<Map<String, Object?>>[
        for (final AudioTrackFacts t in facts.audioTracks) t.toJson(),
      ]),
    ),
    subtitleTracksJson: Value<String>(
      encodeTrackListJson(<Map<String, Object?>>[
        for (final SubtitleTrackFacts t in facts.subtitleTracks) t.toJson(),
      ]),
    ),
  );
}
