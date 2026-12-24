/// 存储写入层的只读门（架构重构 C5）。
///
/// 「数据已迁移到新版、旧版只读」这类状态的**唯一判据与唯一执行点**：
///
/// - 判据只有一份：进程级的 [StorageReadonlyAuthority]，由宿主在主 isolate 持有（app
///   里是 `AppModel` 的那一个，全仓只许在那里构造，`fushi_storage_write_access` 规则守）。
/// - 每个库连接在**打开时**就说清它归不归这道门（[StorageWriteAccess]，开库的必填入参，
///   没有缺省值）：[StorageWriteAccess.gated] 向主 isolate 的判据登记；
///   [StorageWriteAccess.exempt] 写明豁免理由（恢复 / 迁移的暂存库、没有只读态的宿主）。
///   别的 isolate 里接上同一个库的连接（`FushiDatabase.backgroundConnection()` →
///   `FushiSharedConnection.open()`）继承原连接的归属：原连接受门约束时，新连接经端口
///   向主 isolate 的判据登记，先拿到判据的当前值才放行第一条写语句，此后判据每次变化都
///   广播过来——不是开连接时拷一份快照。
/// - 库的每一条写语句在发出去之前由 [StorageWriteGateInterceptor] 检查：只读时抛
///   [StorageReadonlyException]，事务里第一条被拦下的语句让 drift 回滚整个事务。数据
///   目录里与库同属一份数据的受管文件（封面 / 缩略图、插件目录、TTS 成品、抓轨输出…）
///   的写入口调同一道门的 [StorageWriteGate.ensureWritable]。
/// - 每一次拒绝都报回判据（[StorageReadonlyAuthority.rejections]，别的 isolate 上的拒绝
///   经端口报回）：宿主在那里统一提示用户，不靠拒绝沿调用栈冒到界面——中途被哪个
///   `catch` 接住都不影响提示。
///
/// 例外只有一类：**本机偏好**（`preferences` 表）。只读状态本身、设置页、「重新导出」
/// 通道的进度都记在偏好里，只读时照常可写。判据按语句的目标表认，不靠调用方声明。
/// 只碰本连接 TEMP 对象的语句不算写库（它们不进数据目录）。
library;

import 'dart:async';
import 'dart:isolate';

import 'package:drift/drift.dart';

/// 存储处于只读状态，这次写入被拒绝。各调用面自己映射：控制通道回 422 `rejected`
/// （与路由上声明的只读门同一条回包），界面按「已迁移只读」提示。
class StorageReadonlyException implements Exception {
  const StorageReadonlyException(this.what);

  /// 稳定短码（控制通道的错误 code）。
  static const String code = 'readonly';

  /// 被拒绝的写入（SQL 的开头一段，或调用方给的说明）。只进日志，不给用户看。
  final String what;

  @override
  String toString() => 'StorageReadonlyException($what)';
}

/// 进程级只读判据的唯一来源（主 isolate 持有）。
///
/// [isReadonly] 每次现求值（主 isolate 上的连接与受管文件写入口直接读它）；[refresh]
/// 把变化广播给别的 isolate 上登记过的连接——宿主在判据的输入（只读偏好、初始化完成）
/// 变化时调用。
final class StorageReadonlyAuthority {
  StorageReadonlyAuthority(bool Function() isReadonly)
    : _predicate = isReadonly;

  final bool Function() _predicate;

  /// 此刻是否只读。
  bool get isReadonly => _predicate();

  /// 别的 isolate 上登记过的连接（它们的判据端口）。
  final Set<SendPort> _remotes = <SendPort>{};

  /// 最近一次广播给 [_remotes] 的值。
  bool _broadcast = false;

  /// 登记 / 注销 / 拒绝回报的入口；第一次交出 [StorageReadonlyLink] 时才开。
  RawReceivePort? _control;

  final StreamController<StorageReadonlyException> _rejections =
      StreamController<StorageReadonlyException>.broadcast();

  /// 归这道门的连接与受管文件写入口的每一次拒绝（含别的 isolate 上的）。
  Stream<StorageReadonlyException> get rejections => _rejections.stream;

  /// 判据的输入变了：把新值广播给别的 isolate 上的连接（值没变不发）。
  void refresh() {
    final bool now = isReadonly;
    if (now == _broadcast) return;
    _broadcast = now;
    for (final SendPort port in _remotes) {
      port.send(now);
    }
  }

  void _noteRejected(StorageReadonlyException e) {
    if (!_rejections.isClosed) _rejections.add(e);
  }

  StorageReadonlyLink _link() {
    final RawReceivePort control = _control ??= RawReceivePort(
      _onControl,
      'StorageReadonlyAuthority',
    )..keepIsolateAlive = false;
    return StorageReadonlyLink._(control.sendPort);
  }

  void _onControl(Object? message) {
    switch (message) {
      case (_LinkMessage.register, final SendPort port):
        // 先让已登记的连接都追上当前值，新连接拿到的就是大家共同的那一个。
        refresh();
        _remotes.add(port);
        port.send(_broadcast);
      case (_LinkMessage.unregister, final SendPort port):
        _remotes.remove(port);
      case (_LinkMessage.rejected, final String what):
        _noteRejected(StorageReadonlyException(what));
    }
  }

  /// 关掉登记入口（测试收尾用；宿主的判据与进程同寿）。
  Future<void> close() async {
    _control?.close();
    _control = null;
    _remotes.clear();
    await _rejections.close();
  }
}

enum _LinkMessage { register, unregister, rejected }

/// 数据目录里**受管文件**的写入口共用的门：与库同属一份数据、却不经库写的文件——
/// 封面 / 缩略图（`cover_file_writer` 的原子写、刮削层 `BookArtStore`）、音乐插件目录、
/// TTS 制作成品、音频 CD 抓轨输出。这些写入口在动手之前调 [ensureWritable]，判据是
/// 宿主装上的那一个进程级 [StorageReadonlyAuthority]（与主库连接登记的同一个），拒绝
/// 同样报回判据。
///
/// 宿主（app 的 `AppModel`）开主库时 [install]；没装判据的进程 / isolate（无头服务端、
/// 只读不写受管文件的后台 isolate）没有只读态，恒可写。
abstract final class ManagedFileWrites {
  static StorageReadonlyAuthority? _authority;

  /// 宿主装上本进程的只读判据（全仓只在 `AppModel` 里调，`fushi_storage_write_access`
  /// 规则守）。同一个判据重复装是幂等的。
  static void install(StorageReadonlyAuthority authority) {
    _authority = authority;
  }

  /// 只读就抛 [StorageReadonlyException]（并报回判据）。[what]：哪个写入口、写什么，
  /// 只进日志。
  static void ensureWritable(String what) {
    final StorageReadonlyAuthority? authority = _authority;
    if (authority == null || !authority.isReadonly) return;
    final StorageReadonlyException e = StorageReadonlyException(what);
    authority._noteRejected(e);
    throw e;
  }

  /// 测试收尾：卸下判据。
  static void uninstallForTesting() => _authority = null;
}

/// 一个库连接归不归只读门，开库时必填（没有缺省值）。
sealed class StorageWriteAccess {
  const StorageWriteAccess();

  /// 受门约束：向进程级判据登记。
  const factory StorageWriteAccess.gated(StorageReadonlyAuthority authority) =
      _GatedAccess;

  /// 不归只读门：[reason] 写明为什么（恢复 / 迁移的暂存库、没有只读态的宿主）。
  /// 产品代码里每个这样开的库都在 `fushi_storage_write_access` 的账本里逐文件登记。
  const factory StorageWriteAccess.exempt(String reason) = _ExemptAccess;
}

final class _GatedAccess extends StorageWriteAccess {
  const _GatedAccess(this.authority);

  final StorageReadonlyAuthority authority;
}

final class _ExemptAccess extends StorageWriteAccess {
  const _ExemptAccess(this.reason);

  final String reason;
}

/// 别的 isolate 接上同一个库时继承的归属（可跨 isolate 发送）。只由
/// [StorageWriteGate.link] 产出，随 `FushiSharedConnection` 一起发过去。
final class StorageReadonlyLink {
  const StorageReadonlyLink._(this._authority);

  /// 主 isolate 判据的登记入口；null = 原连接不归只读门。
  final SendPort? _authority;

  static const StorageReadonlyLink _exempt = StorageReadonlyLink._(null);
}

/// 一个库连接（或一个受管文件写入口）的只读门，见库文档。
final class StorageWriteGate {
  /// 按开库时声明的归属建门。
  factory StorageWriteGate(StorageWriteAccess access) => switch (access) {
    _GatedAccess(:final StorageReadonlyAuthority authority) =>
      StorageWriteGate._(authority, null),
    _ExemptAccess() => StorageWriteGate._(null, null),
  };

  /// 别的 isolate 上按 [link] 继承归属的门：先向主 isolate 的判据登记，拿到当前值之前
  /// 写语句排队等（[_pending]）。
  factory StorageWriteGate.linked(StorageReadonlyLink link) {
    final SendPort? authority = link._authority;
    if (authority == null) return StorageWriteGate._(null, null);
    final StorageWriteGate gate = StorageWriteGate._(null, authority);
    final Completer<void> first = Completer<void>();
    gate._pending = first.future;
    final RawReceivePort port = RawReceivePort(null, 'StorageWriteGate.linked')
      ..keepIsolateAlive = false;
    port.handler = (Object? message) {
      if (message is! bool) return;
      gate._remoteReadonly = message;
      if (!first.isCompleted) {
        gate._pending = null;
        first.complete();
      }
    };
    gate._port = port;
    authority.send((_LinkMessage.register, port.sendPort));
    return gate;
  }

  StorageWriteGate._(this._authority, this._remoteAuthority);

  /// 主 isolate 上：判据本体。
  final StorageReadonlyAuthority? _authority;

  /// 别的 isolate 上：主 isolate 判据的登记入口。
  final SendPort? _remoteAuthority;

  RawReceivePort? _port;
  bool _remoteReadonly = false;

  /// 别的 isolate 上：还没拿到判据的当前值。
  Future<void>? _pending;

  /// 归不归只读门（豁免的库 false）。
  bool get isGated => _authority != null || _remoteAuthority != null;

  /// 此刻是否只读。
  bool get isReadonly => _authority?.isReadonly ?? _remoteReadonly;

  /// 别的 isolate 接上同一个库时继承的归属。
  StorageReadonlyLink get link {
    final StorageReadonlyAuthority? authority = _authority;
    if (authority != null) return authority._link();
    final SendPort? remote = _remoteAuthority;
    return remote == null
        ? StorageReadonlyLink._exempt
        : StorageReadonlyLink._(remote);
  }

  /// 只读就抛 [StorageReadonlyException]（并报回判据）。给**不经库**却属于同一份数据
  /// 的写入口用（数据目录里的受管文件）——它们与库同属一道门。
  void ensureWritable(String what) {
    if (isReadonly) throw _reject(what);
  }

  StorageReadonlyException _reject(String what) {
    final StorageReadonlyException e = StorageReadonlyException(what);
    final StorageReadonlyAuthority? authority = _authority;
    if (authority != null) {
      authority._noteRejected(e);
    } else {
      _remoteAuthority?.send((_LinkMessage.rejected, what));
    }
    return e;
  }

  /// 关库时调用：别的 isolate 上的门向判据注销。
  void close() {
    final RawReceivePort? port = _port;
    if (port == null) return;
    _remoteAuthority!.send((_LinkMessage.unregister, port.sendPort));
    port.close();
    _port = null;
  }
}

/// 把 [StorageWriteGate] 接到库的写语句上，见库文档。
final class StorageWriteGateInterceptor extends QueryInterceptor {
  StorageWriteGateInterceptor(this._gate);

  final StorageWriteGate _gate;

  /// 写语句的目标表：`INSERT [OR …] INTO t` / `UPDATE [OR …] t` / `DELETE FROM t` /
  /// `REPLACE INTO t`。认不出目标的写语句（DDL 等）回空串。
  static final RegExp _target = RegExp(
    r'^\s*(?:INSERT(?:\s+OR\s+\w+)?\s+INTO|REPLACE\s+INTO|UPDATE(?:\s+OR\s+\w+)?|DELETE\s+FROM)\s+'
    r'["`\[]?(\w+)',
    caseSensitive: false,
  );

  /// 会改库的语句开头（给 `customStatement` 用：它也能跑 PRAGMA / SELECT）。
  static final RegExp _writes = RegExp(
    r'^\s*(?:INSERT|REPLACE|UPDATE|DELETE|CREATE|DROP|ALTER)\b',
    caseSensitive: false,
  );

  /// 只碰本连接 TEMP 对象的语句：建 TEMP 表 / 触发器，或写 `temp.` 限定的表。它们只活在
  /// 连接里，不是数据目录里的数据，不归只读门——读缓存的变更日志 / 修订号
  /// （`videoScrapePresentationJournalCursor`、`readTableRevisions`）是读路径的一部分，
  /// 只读时第一次读就要装。
  static final RegExp _tempOnly = RegExp(
    r'^\s*(?:CREATE\s+TEMP(?:ORARY)?\s|'
    r'(?:INSERT(?:\s+OR\s+\w+)?\s+INTO|UPDATE|DELETE\s+FROM)\s+temp\.)',
    caseSensitive: false,
  );

  /// 只读时照常可写的表：本机偏好。
  static const Set<String> exemptTables = <String>{'preferences'};

  void _check(String statement) {
    if (!_gate.isReadonly || _tempOnly.hasMatch(statement)) return;
    final String table =
        _target.firstMatch(statement)?.group(1)?.toLowerCase() ?? '';
    if (exemptTables.contains(table)) return;
    final String head = statement.trimLeft();
    throw _gate._reject(head.length > 80 ? head.substring(0, 80) : head);
  }

  /// 检查 [statements] 后执行 [run]；别的 isolate 上的门还没拿到判据时先等它。
  Future<T> _guarded<T>(Iterable<String> statements, Future<T> Function() run) {
    void checkAll() {
      for (final String statement in statements) {
        _check(statement);
      }
    }

    final Future<void>? pending = _gate._pending;
    if (pending == null) {
      checkAll();
      return run();
    }
    return pending.then((_) {
      checkAll();
      return run();
    });
  }

  @override
  Future<void> runBatched(
    QueryExecutor executor,
    BatchedStatements statements,
  ) => _guarded(
    statements.statements,
    () => super.runBatched(executor, statements),
  );

  @override
  Future<int> runInsert(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) => _guarded(<String>[
    statement,
  ], () => super.runInsert(executor, statement, args));

  @override
  Future<int> runUpdate(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) => _guarded(<String>[
    statement,
  ], () => super.runUpdate(executor, statement, args));

  @override
  Future<int> runDelete(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) => _guarded(<String>[
    statement,
  ], () => super.runDelete(executor, statement, args));

  /// `INSERT … RETURNING` / `UPDATE … RETURNING` / `DELETE … RETURNING` 以及
  /// `customSelect` 里手写的写语句都走查询通道：同样按语句开头认。
  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) => _writes.hasMatch(statement)
      ? _guarded(<String>[
          statement,
        ], () => super.runSelect(executor, statement, args))
      : super.runSelect(executor, statement, args);

  @override
  Future<void> runCustom(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) => _writes.hasMatch(statement)
      ? _guarded(<String>[
          statement,
        ], () => super.runCustom(executor, statement, args))
      : super.runCustom(executor, statement, args);
}
