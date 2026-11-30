/// 库换代（架构重构 A4 返修）：互联 host 起来之后，宿主的库会换代——切档案、恢复备份、重试开库、迁移
/// 数据目录都会让「当前连接」换成另一条，而 host（`FushiSyncServer` 与库服务的模块）不随之重建。
///
/// 凡是**从库派生、跨请求存活**的状态（报文体缓存、表写入订阅、导出包缓存、流票、已配对凭据快照……）
/// 都必须按它读自哪条连接来建与失效，否则换代后它们要么继续回旧库的内容，要么挂在已关的旧连接上再也
/// 不触发。以前是逐个缓存补「换代通知」，漏一个就是一个跨库污染的 bug；现在只有一种写法：
///
/// - 连接身份由 [LibraryGeneration] 给出（库服务的 `LibraryHostContext` 实现它，经
///   `LibraryHostModules.generation` 交给 server）；
/// - 派生状态包在 [LibraryBound] 里，**只能**经 [LibraryBound.value] 取到：取的时候连接已经不是建它时
///   那条，就先把旧的交给 `retire` 收掉、再按当前连接重建。它不靠通知先到——通知可能晚、可能漏，连接
///   身份不会。
///
/// 盘点与守卫见 `test/sync/library_generation_inventory_test.dart`：server、库服务各模块、互联运行时
/// 上每一个会跨请求存活的状态字段都登记了「按连接身份」或「与库无关（理由）」，新增字段不登记即红。
library;

/// 当前库连接的身份。
abstract interface class LibraryGeneration {
  /// 这一代连接的身份：就是连接对象本身，比较用 [identical]。库换代 = 它换成另一个对象。
  ///
  /// 宿主此刻没有打开着的库（换代的空档）时抛——读派生状态的请求本来就要读库，照样失败；不能拿上一代
  /// 的状态顶上。
  Object get connectionIdentity;
}

/// 一份按库连接身份建与失效的派生状态。
///
/// [C] 是连接身份的类型（库服务内部用连接本身，server 用 `Object?`：没有库模块的 host 恒为 null、
/// 从不换代）。
final class LibraryBound<C, T extends Object> {
  LibraryBound({
    required C Function() connection,
    required T Function(C connection) build,
    required void Function(T stale) retire,
  }) : _connection = connection,
       _build = build,
       _retire = retire;

  final C Function() _connection;
  final T Function(C connection) _build;
  final void Function(T stale) _retire;

  ({C connection, T value})? _current;

  /// 当前这一代连接下的状态：没建过就按当前连接建；连接已经换了，先收掉旧的再重建。
  T get value {
    final C now = _connection();
    final ({C connection, T value})? current = _current;
    if (current != null && identical(current.connection, now)) {
      return current.value;
    }
    _current = null;
    if (current != null) _retire(current.value);
    final T built = _build(now);
    _current = (connection: now, value: built);
    return built;
  }

  /// 已经建好的那一份（不论它属于哪一代；不建、不读连接）。给不该触发重建的路径用：停机收尾、配对 /
  /// 吊销后作废凭据快照——此刻库可能正处在换代空档，读连接会抛。
  T? get built => _current?.value;

  /// 摘下已经建好的那一份交给调用方收尾（停机用），之后第一次 [value] 重建。
  T? take() {
    final T? value = _current?.value;
    _current = null;
    return value;
  }
}
