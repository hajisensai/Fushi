part of 'update_transfer.dart';

/// **首字节超时（TODO-683）**。[kUpdatePerAttemptTimeout]（8s，TODO-808 从 15s 压下来）管
/// 「一段正式下载」的整体耗时；但下载阶段第一步是对每个候选发探针（`Range: bytes=0-0`，
/// 只探不真下载），目的只是「这个源能不能用、拿到总大小」。GFW 下坏候选 TCP 连上后挂起
/// 不返首字节，用 body 超时会让每个坏候选都吃满它，首字节前进度恒显 0%（TODO-596 回归）。
/// 探针只需
/// 一个短得多的「建连到首字节」超时来快判死坏候选——5s 足够区分「能用」与「连上即挂」，
/// 又不会误杀慢但可用的源。**只用于探针**；分段正式下载各段仍用 [kUpdatePerAttemptTimeout]。
const Duration _kFirstByteTimeout = Duration(seconds: 5);

/// 更新下载链路（分片探针、分段请求、单线程下载）实际使用的两档超时：建连到首字节
/// [firstByte]、首字节之后每段 body 的 [body]。生产恒为 [standard]。
///
/// 只为测试注入而存在：fail-fast 守卫要证明「死候选按首字节超时判死、不吃满 body 超时」，
/// 用真实 5s / 8s 只能拿墙钟阈值去量，机器一忙就伪红；注入毫秒级首字节超时 + 远大于它的
/// body 超时后，断言「整轮不足一个 body 超时」就与机器快慢无关地区分两种实现。
@immutable
class UpdateDownloadTimeouts {
  const UpdateDownloadTimeouts({required this.firstByte, required this.body});

  static const UpdateDownloadTimeouts standard = UpdateDownloadTimeouts(
    firstByte: _kFirstByteTimeout,
    body: kUpdatePerAttemptTimeout,
  );

  final Duration firstByte;
  final Duration body;
}

/// 测试覆写 [UpdateDownloadTimeouts.standard]；生产代码不得赋值（null = 标准值）。
@visibleForTesting
UpdateDownloadTimeouts? debugUpdateDownloadTimeoutsOverride;

UpdateDownloadTimeouts get _dlTimeouts =>
    debugUpdateDownloadTimeoutsOverride ?? UpdateDownloadTimeouts.standard;

/// **下载状态翻转控制器（TODO-683 Step1，体感快修）**。下载前期（建连 + 各候选探针）
/// 首字节到达前没有任何 onProgress（进度恒 0%），原先遮罩一进来就显「正在下载更新…」，
/// GFW 下坏候选累积超时期间用户盯着「下载中 0%」一动不动，体感像卡死。改成：
///   * [markConnecting]：进下载前把状态置「正在连接更新源…」（[t.update_connecting]）。
///   * [onFirstByte]：第一个 onProgress（>0）/ onDiagnostics 回调到达时**一次性**翻成
///     「正在下载更新…」（[t.update_downloading]），之后不再改（幂等）。
///
/// 纯逻辑（只写一个注入的 [ValueNotifier<String>]），不碰 UI 结构，便于 widget 测试直接
/// 注入 status notifier 断言「首信号前显 connecting、首信号后显 downloading」。
class UpdateDownloadStatusController {
  UpdateDownloadStatusController(this._status);

  final ValueNotifier<String> _status;
  bool _switchedToDownloading = false;

  /// 进入下载流程前调用：显示「正在连接更新源…」。
  void markConnecting() {
    _status.value = t.update_connecting;
  }

  /// 首个真实下载信号（onProgress>0 / onDiagnostics）到达时调用：一次性翻成
  /// 「正在下载更新…」。重复调用幂等（已翻则不再写，避免无谓 notify）。
  void onFirstByte() {
    if (_switchedToDownloading) return;
    _switchedToDownloading = true;
    _status.value = t.update_downloading;
  }

  @visibleForTesting
  bool get switchedToDownloadingForTest => _switchedToDownloading;
}

/// **下载取消令牌（TODO-738 / TODO-808）**。下载遮罩「取消」按钮按下时置位。
///
/// 两层取消语义协作，缺一不可：
///   1. **候选边界检查**（TODO-738）：下载引擎在每个候选尝试边界调 [throwIfCancelled]，
///      已取消则抛 [UpdateDownloadCancelledException] 中断整轮，不再串行回退其余候选。
///   2. **在途 abort**（TODO-808）：仅边界检查不够——Dart [HttpClient] 默认要等当前候选
///      首字节 5s / body 段超时走完才到下一个边界，用户点「取消」后仍卡几秒到十几秒。
///      调用方用 [registerAbort] 登记一个「强断在途连接」回调（实际是
///      `client.close(force: true)`，强制断开该 client 上所有在途 socket），[cancel] 时
///      **主动**调用它，让正在 await 的建连 / 读流立即抛错跳出，取消即时生效。
///
/// abort 回调登记/清理用 [registerAbort] / [clearAbort] 成对管理。整轮下载共用同一个
/// [HttpClient]（见 release part `_downloadAndInstall`），故只需登记一次；回调内的
/// `client.close(force: true)` 与 finally 的 `client.close()` 关两次幂等、不报错。
/// 放在下载控制 part：与超时、状态翻转同家，且让 download part 不越结构守卫。
/// 控制通道（`fushi_cli update cancel`，`app_update_cli.dart`）与下载浮层共用同一个令牌。
class UpdateDownloadCancellation {
  bool _cancelled = false;
  void Function()? _abort;

  /// 是否已请求取消。
  bool get isCancelled => _cancelled;

  /// 登记「强断在途连接」回调（TODO-808）。下载开始前由调用方注入
  /// `() => client.close(force: true)`。若**登记时已取消**，立即触发一次 abort——覆盖
  /// 「用户在 client 建好之前就点了取消」的竞态，避免回调登记后再也不被调用。
  void registerAbort(void Function() abort) {
    _abort = abort;
    if (_cancelled) _fireAbort();
  }

  /// 注销 abort 回调（TODO-808）。下载结束（finally）时清理，避免 cancel() 误关已被
  /// 复用/释放的下一个 client。
  void clearAbort() {
    _abort = null;
  }

  /// 请求取消（幂等）。置位取消标记，并**立即**触发已登记的 abort 回调强断在途连接
  /// （TODO-808），不再等候选边界 / 超时；引擎在下一个边界看到标记后收尾为已取消。
  void cancel() {
    _cancelled = true;
    _fireAbort();
  }

  /// 触发并消费 abort 回调（只触发一次：触发后清空，防强断后 finally 再次 force-close
  /// 已关 client）。回调自身的异常吞掉——强断 best-effort，不该让取消路径再抛。
  void _fireAbort() {
    final void Function()? abort = _abort;
    _abort = null;
    if (abort == null) return;
    try {
      abort();
    } catch (_) {
      // 强断 best-effort：client 已关 / 平台差异导致的异常吞掉，不污染取消路径。
    }
  }

  /// 已取消则抛 [UpdateDownloadCancelledException]，供候选循环在边界处统一检查。
  void throwIfCancelled() {
    if (_cancelled) throw const UpdateDownloadCancelledException();
  }
}

/// 用户主动取消下载时抛出的哨兵异常（TODO-738）。调用方据其类型把 UI 收尾为「已取消」
/// 而非「下载失败」（不弹错误 SnackBar）。
class UpdateDownloadCancelledException implements Exception {
  const UpdateDownloadCancelledException();

  @override
  String toString() => 'UpdateDownloadCancelledException';
}

/// **检查阶段中断令牌（TODO-821 / TODO-808 检查侧补口）**。下载阶段早有
/// [UpdateDownloadCancellation] 的「强断在途连接」能力（`client.close(force: true)`），
/// 但**检查阶段** `_check` 的 [HttpClient] 之前没有任何可中断入口——卡在
/// 「正在连接更新源」时，只能干等建连 10s / 首字节 5s / body 8s 走完（TODO-808「取消也卡」
/// 在检查阶段的残留空洞）。
///
/// 检查阶段已无候选串行边界（TODO-821 改成并发竞速），故本令牌**只需 abort 在途连接**这一层
/// （不需要下载那套候选边界 [UpdateDownloadCancellation.throwIfCancelled]）：调用方
/// （[UpdateChecker._check]）注入 `() => client.close(force: true)`，[cancel] 时立即强断
/// 该 client 上所有在途 socket，正在 await 的并发候选请求即刻抛错跳出、整轮检查收尾。
///
/// 与 [UpdateDownloadCancellation] 同范式（registerAbort / clearAbort / 一次性 _fireAbort），
/// 放在下载控制 part 与下载取消令牌同家。
class UpdateCheckCancellation {
  bool _cancelled = false;
  void Function()? _abort;

  /// 是否已请求中断。
  bool get isCancelled => _cancelled;

  /// 登记「强断在途连接」回调（[UpdateChecker._check] 注入
  /// `() => client.close(force: true)`）。**登记时已中断**则立即触发一次，覆盖「中断早于
  /// client 建好」的竞态。
  void registerAbort(void Function() abort) {
    _abort = abort;
    if (_cancelled) _fireAbort();
  }

  /// 注销 abort 回调（检查结束 finally 调用），避免后续 cancel 误关已释放的 client。
  void clearAbort() {
    _abort = null;
  }

  /// 请求中断（幂等）：置位 + **立即**触发 abort 强断在途连接，不再等建连/首字节/body 超时。
  void cancel() {
    _cancelled = true;
    _fireAbort();
  }

  /// 触发并消费 abort 回调（只触发一次）。回调异常吞掉——强断 best-effort，不污染中断路径。
  void _fireAbort() {
    final void Function()? abort = _abort;
    _abort = null;
    if (abort == null) return;
    try {
      abort();
    } catch (_) {
      // 强断 best-effort：client 已关 / 平台差异异常吞掉。
    }
  }
}
