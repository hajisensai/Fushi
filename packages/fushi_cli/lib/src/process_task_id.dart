/// 进程内任务登记表的任务 id（app 与 `fushi_server` 两侧所有「任务表只活在本进程
/// 内存里」的登记表共用这一个生成口）。
///
/// 任务 id 会被进程之外的持有者记下来：存档的 AI 对话（续接时按 id 重新读状态，
/// `OpTaskWatcher.rewatch`）、CLI 用户、MCP 客户端。登记表若各自从 1 数起，进程重启
/// 后新任务会拿到与旧任务相同的 id，持有者按旧 id 读到的就是另一个任务。所以 id 里
/// 带一段本进程独有的纪元：重启后旧 id 在任何登记表里都查不到（状态路由 404），
/// 不会撞上新任务。
///
/// 持久化在库 / 磁盘里的任务（下载流水线、有声书转录队列、制作队列、漫画下载
/// 队列）id 本来就跨进程稳定，不走这里。
library;

import 'dart:math';

/// 本进程（本 isolate）的纪元：启动时取的 40 位随机数，8 位 base36。
final String processTaskEpoch = _newEpoch();

String _newEpoch() {
  final Random random = Random.secure();
  final int value = (random.nextInt(1 << 20) << 20) | random.nextInt(1 << 20);
  return value.toRadixString(36).padLeft(8, '0');
}

int _sequence = 0;

/// 新任务 id：`<kind>-<纪元>-<序号>`（序号全进程共用一条，36 进制）。[kind] 只是给人
/// 看的种类前缀；消费方一律把整个 id 当不透明串，不按形状解析。
String newProcessTaskId(String kind) =>
    '$kind-$processTaskEpoch-${(++_sequence).toRadixString(36)}';
