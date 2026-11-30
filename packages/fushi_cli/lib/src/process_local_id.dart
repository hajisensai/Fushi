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
/// 全仓唯一的构造点在 [ProcessLocalTable] 的登记口里（字符串 cast 不过去，
/// `dynamic` 也骗不过运行期类型检查）——没有「先发一个号、对象另外找地方放」的口，
/// 要 id 就得把对象登记进表。按 id 存取的进程内表只有 [ProcessLocalTable] 一个
/// 实现，条数上限 / 按时间过期 / 「在跑的不淘汰」这些淘汰策略都在表上。登记表的
/// 记录把 `id` 字段声明成 [ProcessLocalId]，出进程时取 [ProcessLocalId.value]。
///
/// 库外由语言保证（final class 出了库不能继承 / 实现 / 混入，私有构造器出了库叫
/// 不到）。库内语言不管：Dart 的私有按库算，本文件里的任何声明（子类的 `super._`、
/// `implements`、`typedef` 别名、扩展、顶层函数）都够得着私有构造器和表的私有 Map。
/// 所以**本文件的声明是登记制**：`fushi/test/ops/process_local_id_guard_test.dart`
/// 把本文件切成顶层声明与各类型的成员，整份清单必须与守卫里登记的逐条相同——在这里
/// 加 / 改任何声明（类、mixin、扩展、函数、变量、成员、import、继承子句）都要去改
/// 登记，并回答它是不是开了第二个构造口 / 写入口。同一个守卫还守：私有构造器只被
/// 叫一次、表没有第二个写入口；操作层够得着的文件里没有自己数出来的 id、没有来历
/// 不明的按字符串键存对象的表。不要往本文件里放无关的东西，也不要把它拆成 part。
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

/// 一个进程内对象的 id。只能由 [ProcessLocalTable] 在登记时造出来。
///
/// 线上形状是 `<kind>-<纪元>-<序号>`（序号全进程共用一条，36 进制），但消费方
/// （CLI、存档对话、MCP 客户端）一律把 [value] 当不透明串，不按形状解析。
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

final class _Slot<T> {
  _Slot(this.id, this.value, this.storedAt);

  final ProcessLocalId id;
  final T value;
  final DateTime storedAt;
}

/// 按 [ProcessLocalId] 存取的进程内表：任务登记表、搜索 / 候选结果暂存、一次性
/// 回执、待确认项。进程内对象要对外发 id，只有登记进这种表一条路。
///
/// 登记时由表发号（[put] / [add] / [idOf]），所以表里不可能有手拼的键；取回用进程
/// 外带回来的字符串（[operator []] / [take]），查不到就是 null——重启后的旧 id、
/// 别的表的 id、瞎编的 id、已被淘汰的 id 都一样，调用方回 404 / 让对方重新来。
///
/// 按登记顺序保存。淘汰策略都在表上（登记表不各写一遍）：
/// - [capacity]：可淘汰的条目最多留这么多条，超出时淘汰最早登记的；
/// - [maxAge]：可淘汰的条目登记满这么久就过期；
/// - [evictable]：哪些条目可淘汰（默认全部）。任务表传「已结束」，在跑的任务不计
///   数、不淘汰；条目的可淘汰性变了（任务结束）之后调一次 [prune]。
final class ProcessLocalTable<T extends Object> {
  ProcessLocalTable(
    this.kind, {
    this.capacity,
    this.maxAge,
    bool Function(T value)? evictable,
    DateTime Function()? clock,
  }) : _evictable = evictable,
       _clock = clock ?? DateTime.now;

  /// id 的种类前缀（只给人看，区分是哪一类对象）。
  final String kind;

  /// 可淘汰的条目最多留多少条；null = 不按条数淘汰。
  final int? capacity;

  /// 可淘汰的条目登记后多久过期；null = 不按时间淘汰。
  final Duration? maxAge;
  final bool Function(T value)? _evictable;
  final DateTime Function() _clock;
  final Map<String, _Slot<T>> _byId = <String, _Slot<T>>{};

  /// 登记一个现成的对象，返回发给它的 id。[kind] 换掉这一条的种类前缀。
  ProcessLocalId put(T value, {String? kind}) =>
      _store((ProcessLocalId _) => value, kind).id;

  /// 登记一个要把自己的 id 记在身上的对象：[build] 拿到发好的 id 造出对象。
  T add(T Function(ProcessLocalId id) build, {String? kind}) =>
      _store(build, kind).value;

  /// [value] 这个对象（按身份）的 id：登记过就是当初那个，没登记过就现在登记。
  /// 给「对象不是这里造的、但要对外有个稳定 id」的场合（待确认项）。按身份线性找，
  /// 只用在条数很少的表上。
  ProcessLocalId idOf(T value) {
    _expire();
    for (final _Slot<T> slot in _byId.values) {
      if (identical(slot.value, value)) return slot.id;
    }
    return put(value);
  }

  /// 唯一的发号 + 写入口。
  _Slot<T> _store(T Function(ProcessLocalId id) build, String? kind) {
    final ProcessLocalId id = ProcessLocalId._(
      '${kind ?? this.kind}-$processLocalEpoch-'
      '${(++_sequence).toRadixString(36)}',
    );
    final _Slot<T> slot = _Slot<T>(id, build(id), _clock());
    _byId[id.value] = slot;
    prune();
    return slot;
  }

  /// 按淘汰策略清一遍（登记时自动做；条目的可淘汰性变了之后由持有方调）。
  void prune() {
    _expire();
    final int? limit = capacity;
    if (limit == null) return;
    final List<String> candidates = <String>[
      for (final _Slot<T> slot in _byId.values)
        if (_canEvict(slot.value)) slot.id.value,
    ];
    for (int i = 0; i < candidates.length - limit; i++) {
      _byId.remove(candidates[i]);
    }
  }

  bool _canEvict(T value) => _evictable?.call(value) ?? true;

  void _expire() {
    final Duration? age = maxAge;
    if (age == null) return;
    final DateTime now = _clock();
    _byId.removeWhere(
      (String _, _Slot<T> slot) =>
          now.difference(slot.storedAt) > age && _canEvict(slot.value),
    );
  }

  T? operator [](String wire) {
    _expire();
    return _byId[wire.trim()]?.value;
  }

  /// 取走（一次性回执用）：取到就从表里删掉。
  T? take(String wire) {
    _expire();
    return _byId.remove(wire.trim())?.value;
  }

  /// 删掉 [id] 这一条；返回它原来在不在。
  bool remove(ProcessLocalId id) => _byId.remove(id.value) != null;

  /// 删掉所有满足 [test] 的条目。
  void removeWhere(bool Function(T value) test) =>
      _byId.removeWhere((String _, _Slot<T> slot) => test(slot.value));

  /// 按登记顺序。
  Iterable<T> get values {
    _expire();
    return _byId.values.map((_Slot<T> slot) => slot.value);
  }

  int get length {
    _expire();
    return _byId.length;
  }
}
