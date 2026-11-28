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
/// 「手拼 id」在类型层写不出来：[ProcessLocalId] 是 final class、构造器库私有，
/// 全仓唯一的构造点是 [newProcessLocalId]（字符串 cast 不过去，`dynamic` 也骗不过
/// 运行期类型检查）；按 id 存取的进程内表只有 [ProcessLocalTable] 一个实现，登记
/// 时由表自己发号。登记表的记录把 `id` 字段声明成 [ProcessLocalId]，出进程时取
/// [ProcessLocalId.value]。`fushi/test/ops/process_local_id_guard_test.dart` 守两
/// 件事：本文件没有第二个构造点；操作层每个 id 字段 / 按字符串键的进程内表都声明了
/// id 的来源（进程内的只能是这个类型）。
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

/// 一个进程内对象的 id。只能由 [newProcessLocalId] 造出来。
///
/// 线上形状是 `<kind>-<纪元>-<序号>`，但消费方（CLI、存档对话、MCP 客户端）一律
/// 把 [value] 当不透明串，不按形状解析。
final class ProcessLocalId {
  ProcessLocalId._(this.value);

  /// 出进程的字符串形态（回包、日志、路径段）。
  final String value;

  /// 是不是 [wire] 这个 id（[wire] 是进程外带回来的字符串）。
  bool matches(String wire) => value == wire.trim();

  @override
  bool operator ==(Object other) =>
      other is ProcessLocalId && other.value == value;

  @override
  int get hashCode => value.hashCode;

  @override
  String toString() => value;
}

/// 新 id（序号全进程共用一条，36 进制）。[kind] 只是给人看的种类前缀。
ProcessLocalId newProcessLocalId(String kind) => ProcessLocalId._(
  '$kind-$processLocalEpoch-${(++_sequence).toRadixString(36)}',
);

/// 按 [ProcessLocalId] 存取的进程内表：搜索 / 候选结果暂存、一次性回执、任务表。
///
/// 登记时由表发号（[put] / [add]），所以表里不可能有手拼的键；取回用进程外带回来
/// 的字符串（[operator []] / [take]），查不到就是 null——重启后的旧 id、别的表的
/// id、瞎编的 id 都一样，调用方回 404 / 让对方重新来。
///
/// 按登记顺序保存；给了 [capacity] 时只留最近这么多条。
final class ProcessLocalTable<T> {
  ProcessLocalTable(this.kind, {this.capacity});

  /// id 的种类前缀（只给人看，区分是哪一类对象）。
  final String kind;

  /// 最多留多少条（超出时淘汰最早登记的）；null = 不按条数淘汰。
  final int? capacity;
  final Map<String, T> _byId = <String, T>{};

  /// 登记一个现成的对象，返回发给它的 id。
  ProcessLocalId put(T value) {
    final ProcessLocalId id = newProcessLocalId(kind);
    _store(id, value);
    return id;
  }

  /// 登记一个要把自己的 id 记在身上的对象：[build] 拿到发好的 id 造出对象。
  T add(T Function(ProcessLocalId id) build) {
    final ProcessLocalId id = newProcessLocalId(kind);
    final T value = build(id);
    _store(id, value);
    return value;
  }

  void _store(ProcessLocalId id, T value) {
    _byId[id.value] = value;
    final int? limit = capacity;
    if (limit == null) return;
    while (_byId.length > limit) {
      _byId.remove(_byId.keys.first);
    }
  }

  T? operator [](String wire) => _byId[wire.trim()];

  /// 取走（一次性回执用）：取到就从表里删掉。
  T? take(String wire) => _byId.remove(wire.trim());

  /// 删掉 [id] 这一条；返回它原来在不在。
  bool remove(ProcessLocalId id) => _byId.remove(id.value) != null;

  /// 按登记顺序。
  Iterable<T> get values => _byId.values;

  int get length => _byId.length;
}
