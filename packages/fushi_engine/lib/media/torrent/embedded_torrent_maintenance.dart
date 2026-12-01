import 'dart:async';

import 'package:fushi_engine/media/torrent/embedded_torrent_host_client.dart';
import 'package:fushi_engine/media/torrent/embedded_torrent_host_slot.dart';
import 'package:fushi_engine/media/torrent/embedded_torrent_worker.dart'
    show EmbeddedTorrentWorkerClosed, EmbeddedTorrentWorkerError;

/// 内置引擎维护节拍的周期（app 与无头服务端同值）。
///
/// 节拍只兑现「只能靠周期扫描」的策略：做种时长 / 分享率上限、按「关上传」暂停
/// 新完成的种子、反吸血封禁，以及 resume 周期落盘（宿主内部再按
/// `resumeSaveInterval` 节流）。这些都是分钟级的策略，20 秒的粒度足够；下载进度
/// 的刷新走管线自己的轮询（`VideoDownloadPipelineService.pollInterval`），不靠它。
const Duration kEmbeddedTorrentMaintenanceInterval = Duration(seconds: 20);

/// 内置引擎维护节拍的**唯一实现**（BUG-5160 同类缺口）。
///
/// 持有 [EmbeddedTorrentHostSlot] 的宿主（app 的 `AppModel`、无头服务端的
/// `ServerDownloadHost`）各装配一个，不再各写一份定时器：以前 app 侧挂在旧下载
/// 服务的 tick 上、服务端另写一份内容相同的 `_maintenanceTick`，两处只靠约定保持
/// 一致，某个宿主漏挂就是「做种策略永不兑现」。守卫
/// `fushi/test/media/torrent/embedded_torrent_maintenance_guard_test.dart` 钉住：
/// 建了槽位的文件必须装配本类，`postMaintenanceSweep` 只在本文件里调。
///
/// 引擎没起时（槽位为空）什么都不做，**不为维护拉起 session**（BUG-1053：没有
/// 下载任务的用户不该绑端口、起 DHT）。上一轮还没落地时跳过本轮，不叠跑。
final class EmbeddedTorrentMaintenanceTicker {
  /// [saveResume] 落一次 resume 快照（各宿主的保留集合来源不同：app 要在这一代
  /// 库的资源回调里现算，服务端读自己的任务表 + 远程租约）。它的运行期失败
  /// （[Exception]，以及工作 isolate 的两种失败 [EmbeddedTorrentWorkerClosed] /
  /// [EmbeddedTorrentWorkerError]——它们按历史定义成 `Error`，实为引擎退出 / 远端命令
  /// 失败）交给 [onError]，不打断节拍；其余 `Error` 是编程错误，原样上抛。
  EmbeddedTorrentMaintenanceTicker({
    required EmbeddedTorrentHostSlot slot,
    required Future<void> Function(EmbeddedTorrentHostClient host) saveResume,
    required void Function(Object error, StackTrace stack) onError,
    this.interval = kEmbeddedTorrentMaintenanceInterval,
  }) : _slot = slot,
       _saveResume = saveResume,
       _onError = onError;

  final EmbeddedTorrentHostSlot _slot;
  final Future<void> Function(EmbeddedTorrentHostClient host) _saveResume;
  final void Function(Object error, StackTrace stack) _onError;

  /// 节拍周期。
  final Duration interval;

  Timer? _timer;
  Future<void>? _inFlight;

  /// 定时器是否在跑。
  bool get isRunning => _timer != null;

  /// 起定时器。幂等。
  void start() {
    _timer ??= Timer.periodic(interval, (_) => unawaited(tick()));
  }

  /// 停定时器；在飞的那一轮跑完再返回（它可能正在写 resume 文件）。
  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
    await _inFlight;
  }

  /// 跑一轮（定时器回调；测试也直接调）。上一轮还没落地就返回它。
  Future<void> tick() {
    final Future<void>? running = _inFlight;
    if (running != null) return running;
    final EmbeddedTorrentHostClient? host = _slot.current;
    if (host == null) return Future<void>.value();
    final Future<void> run = _run(host);
    _inFlight = run;
    return run.whenComplete(() {
      if (identical(_inFlight, run)) _inFlight = null;
    });
  }

  Future<void> _run(EmbeddedTorrentHostClient host) async {
    try {
      // 两轮扫描在工作 isolate 里按序执行，这里只投递（BUG-3577）。
      host.postMaintenanceSweep();
      await _saveResume(host);
    } on Exception catch (error, stack) {
      _onError(error, stack);
    } on EmbeddedTorrentWorkerClosed catch (error, stack) {
      _onError(error, stack);
    } on EmbeddedTorrentWorkerError catch (error, stack) {
      _onError(error, stack);
    }
  }
}
