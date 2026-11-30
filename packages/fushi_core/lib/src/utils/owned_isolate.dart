/// 常驻辅助 isolate 的寿命绑到起它的那个 isolate（「所有者」）上。
///
/// `Isolate.spawn` 起的 isolate 与起它的 isolate 互相独立：所有者退出（被 kill、`Isolate.exit`、跑完）时，
/// 辅助 isolate 只要还开着端口就一直活着，连同它所在 isolate 组的整份程序与堆。所有者是 app 的根 isolate
/// 时这无所谓（根 isolate 与进程同寿）；所有者寿命更短时就是泄漏：
///
/// * `dart test`（纯 Dart 包的测试入口，test_flow/test_entry.dart）把每个测试文件放进同一进程里的一个
///   isolate，跑完 kill 掉。文件里起过的常驻池（SRS 内核 worker、后台查词）一个都不跟着退出，每个文件
///   留下一整个 isolate 组：fushi_engine 全包从约 1 GB 涨到 12 GB 封顶崩溃（2026-11-30 实测）。
/// * 产品里的一次性后台 isolate（`Isolate.run` 的导出任务等）里用到了这些池，同理每用一次漏一组。
///
/// 用法：所有者把 `Isolate.current` 随启动消息交给辅助 isolate，辅助 isolate 入口第一件事调
/// [exitWhenOwnerExits]。只对按需常驻、没有所有者显式关闭的池必需；按任务起、跑完自己退出的 isolate 不需要。
library;

import 'dart:isolate';

/// 在当前 isolate（辅助 isolate）里调：[owner] 退出时当前 isolate 立即 [Isolate.exit]。
///
/// 监听端口不拖住当前 isolate（`keepIsolateAlive = false`）：辅助 isolate 自己没事可做时照常退出。
/// 退出发生在消息之间，进行中的原生调用会先返回。
///
/// 局限：[owner] 在本调用之前就已退出时收不到通知（VM 不给已死的 isolate 补发退出消息）。窗口只有
/// 所有者 spawn 到辅助 isolate 入口第一行之间。
void exitWhenOwnerExits(Isolate owner) {
  final RawReceivePort gone = RawReceivePort(
    (Object? _) => Isolate.exit(),
    'owner-exited',
  );
  gone.keepIsolateAlive = false;
  owner.addOnExitListener(gone.sendPort);
}
