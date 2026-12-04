/// 辅助 isolate 的寿命绑到起它的那个 isolate（「所有者」）上。
///
/// `Isolate.spawn` 起的 isolate 与起它的 isolate 互相独立：所有者退出（被 kill、`Isolate.exit`、跑完）时，
/// 辅助 isolate 只要还开着端口就一直活着，连同它所在 isolate 组的整份程序与堆。所有者是 app 的根 isolate
/// 时这无所谓（根 isolate 与进程同寿）；所有者寿命更短时就是泄漏：
///
/// * `dart test`（纯 Dart 包的测试入口，test_flow/test_entry.dart）把每个测试文件放进同一进程里的一个
///   isolate，跑完 kill 掉。文件里起过的常驻池（SRS 内核 worker、后台查词）一个都不跟着退出，每个文件
///   留下一整个 isolate 组：fushi_engine 全包从约 1 GB 涨到 12 GB 封顶崩溃（2026-11-30 实测）。
/// * 产品里的一次性后台 isolate（`Isolate.run` 的导出任务等）里用到了这些池，同理每用一次漏一组。
/// * 归对象所有、靠 close 收尾的 isolate（torrent 宿主、RWKV、OCR 页会话……）：对象活不过起它的 isolate，
///   所有者没调 close 就退出时同样漏。close 照旧负责正常收尾，绑所有者是兜底。
///
/// 常驻的、归对象关闭的辅助 isolate 一律用 [spawnOwnedIsolate] 起；只有按任务起、任务结束自己退出的才用
/// [spawnJobScopedIsolate]（登记在守卫 fushi/test/build/helper_isolate_lifetime_guard_test.dart 里）。
///
/// 两个入口都把起它的 isolate 的根登记（fushi_core `rootRegistry`）带进启动消息，在用户入口之前登记好
/// （[IsolateRootsSnapshot]）：裸 `Isolate.spawn` 起的 isolate 里根注册表是空的，入口（含它传递调用到的
/// 任何函数）一碰路径列换算就抛 StateError（BUG-5814）。仓库里能走到 fushi_core 的代码不直接调
/// `Isolate.spawn`（lint `fushi_isolate_with_roots`，packages/fushi_lints）。
///
/// 竞态：所有者在辅助 isolate 入口第一行（登记退出监听）之前就退出时，辅助 isolate 收不到通知。这个窗口用
/// 公开 API 消不掉，原因：
/// * 退出监听只能登记到一个已存在的端口上，而辅助 isolate 的端口要它自己跑起来才有；所有者这一侧能拿到的
///   只有辅助 isolate 的控制端口，普通消息（退出回执）发到控制端口会被 VM 丢弃，把回执做成 kill 控制消息
///   依赖 VM 内部消息格式，不可取。
/// * `Isolate.spawn(onExit:)` / `paused` + `addOnExitListener` + `resume` 保证的是「先登记、后运行」
///   监听**被起的** isolate，方向相反，监听不到所有者。
/// * 事后补查也不行：对已退出的 isolate `addOnExitListener` / `ping` / 往它的端口发消息都静默无回音，没有
///   任何消息可供辅助 isolate 判断「所有者已经没了」；唯一的办法是超时，那是拿延迟掩盖症状。
/// 所以登记放在辅助 isolate 入口最前（[spawnOwnedIsolate] 的跳板里，先于用户入口的任何代码），窗口只剩
/// VM 起 isolate 到跑第一行这段（毫秒级）。登记是发往所有者控制端口的带外消息，VM 先于普通消息处理带外
/// 消息，所以所有者一旦收到辅助 isolate 发来的第一条普通消息（各处的 ready / 握手端口），登记必已生效：
/// 先等握手的调用方，窗口只剩「spawn 返回到收到握手」之间所有者被 kill 这一种。
library;

import 'dart:async';
import 'dart:isolate';

import '../storage/root_registry.dart' show IsolateRootsSnapshot;

/// 与 [Isolate.spawn] 同参同义，另外：所有者（调用本函数的 isolate）退出时，被起的 isolate 立即
/// [Isolate.exit]，不论它还开着多少端口；被起的 isolate 先登记起它的 isolate 的根再进 [entryPoint]。
///
/// 监听端口不拖住被起的 isolate：它自己没事可做时照常退出。退出发生在消息之间，进行中的同步代码 / 原生调用
/// 会先返回；但跨 `await` 的异步流程会在任意一个 `await` 处被截断，不跑 finally。所以一个要么全做要么不做的
/// 单元（库事务、成对的原生开 / 关）不能跨 `await` 摊在被起的 isolate 里，除非所有者与进程同寿：例如 drift
/// 服务端在客户端 isolate 退出时只断开通道、不回滚也不释放它开着的事务（drift 2.33 `server_impl.dart`
/// `serve` / `_releaseExecutor`），之后同一个库的所有写入都会排在那个事务后面永远等下去。
/// [entryPoint] 与 [message] 的可发送性要求与 [Isolate.spawn] 相同。
Future<Isolate> spawnOwnedIsolate<T>(
  FutureOr<void> Function(T message) entryPoint,
  T message, {
  bool paused = false,
  bool errorsAreFatal = true,
  SendPort? onExit,
  SendPort? onError,
  String? debugName,
}) => _spawn<T>(
  entryPoint,
  message,
  owner: Isolate.current,
  paused: paused,
  errorsAreFatal: errorsAreFatal,
  onExit: onExit,
  onError: onError,
  debugName: debugName,
);

/// 按任务起的 isolate：与 [Isolate.spawn] 同参同义（不绑所有者，任务结束自己退出或由调用方在 finally 里
/// kill），另外先登记起它的 isolate 的根再进 [entryPoint]。常驻的、归对象关闭的用 [spawnOwnedIsolate]。
Future<Isolate> spawnJobScopedIsolate<T>(
  FutureOr<void> Function(T message) entryPoint,
  T message, {
  bool paused = false,
  bool errorsAreFatal = true,
  SendPort? onExit,
  SendPort? onError,
  String? debugName,
}) => _spawn<T>(
  entryPoint,
  message,
  owner: null,
  paused: paused,
  errorsAreFatal: errorsAreFatal,
  onExit: onExit,
  onError: onError,
  debugName: debugName,
);

Future<Isolate> _spawn<T>(
  FutureOr<void> Function(T message) entryPoint,
  T message, {
  required Isolate? owner,
  required bool paused,
  required bool errorsAreFatal,
  required SendPort? onExit,
  required SendPort? onError,
  required String? debugName,
}) => Isolate.spawn<_IsolateBoot<T>>(
  _isolateBootMain<T>,
  _IsolateBoot<T>(entryPoint, message, owner, IsolateRootsSnapshot.capture()),
  paused: paused,
  errorsAreFatal: errorsAreFatal,
  onExit: onExit,
  onError: onError,
  debugName: debugName,
);

final class _IsolateBoot<T> {
  const _IsolateBoot(this.entryPoint, this.message, this.owner, this.roots);

  final FutureOr<void> Function(T message) entryPoint;
  final T message;

  /// 所有者；null 表示按任务起、不绑所有者。
  final Isolate? owner;
  final IsolateRootsSnapshot roots;
}

/// 跳板：有所有者时先登记所有者的退出监听，再登记根，最后进用户入口。
FutureOr<void> _isolateBootMain<T>(_IsolateBoot<T> boot) {
  final Isolate? owner = boot.owner;
  if (owner != null) {
    final RawReceivePort gone = RawReceivePort(
      (Object? _) => Isolate.exit(),
      'owner-exited',
    );
    gone.keepIsolateAlive = false;
    owner.addOnExitListener(gone.sendPort);
  }
  boot.roots.adopt();
  return boot.entryPoint(boot.message);
}
