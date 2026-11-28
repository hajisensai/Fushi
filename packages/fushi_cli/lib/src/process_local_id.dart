/// 只活在本进程内存里的东西对外发的 id（app 与 `fushi_server` 两侧共用这一个
/// 生成口）：任务登记表的任务 id、搜索结果 / 候选缓存的条目 id、待确认项 id、
/// 一次性回执 token……凡是「记录在进程内存里、id 却会被进程之外的人记下来」的。
///
/// 这些 id 的持有者在进程之外：存档的 AI 对话（续接时按 id 重新读状态，
/// `OpTaskWatcher.rewatch`；也会照着历史里的 id 再发下一步操作）、CLI 用户、MCP
/// 客户端。发号的地方若各自从 1 数起，进程重启后新对象会拿到与旧对象相同的 id，
/// 持有者按旧 id 取到的就是另一个对象（另一个任务的结局、另一条搜索结果）。所以
/// id 里带一段本进程独有的纪元：重启后旧 id 在哪张表里都查不到（路由 404），不会
/// 撞上新对象。
///
/// 各处**不许自己写计数器拼 id**（`'r${++_next}'` 这类），一律走 [newProcessLocalId]；
/// `fushi/test/ops/process_local_id_guard_test.dart` 守着操作层。
///
/// 持久化在库 / 磁盘里的对象（下载流水线、有声书转录队列、制作队列、漫画下载
/// 队列）id 本来就跨进程稳定，不走这里。
library;

import 'dart:math';

/// 本进程（本 isolate）的纪元：启动时取的 40 位随机数，8 位 base36。
final String processLocalEpoch = _newEpoch();

String _newEpoch() {
  final Random random = Random.secure();
  final int value = (random.nextInt(1 << 20) << 20) | random.nextInt(1 << 20);
  return value.toRadixString(36).padLeft(8, '0');
}

int _sequence = 0;

/// 新 id：`<kind>-<纪元>-<序号>`（序号全进程共用一条，36 进制）。[kind] 只是给人看的
/// 种类前缀；消费方一律把整个 id 当不透明串，不按形状解析。
String newProcessLocalId(String kind) =>
    '$kind-$processLocalEpoch-${(++_sequence).toRadixString(36)}';
