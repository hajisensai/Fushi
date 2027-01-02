import 'dart:async';
import 'dart:isolate';

import 'package:fushi_isolate_reply/fushi_isolate_reply.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite3;

import '../utils/owned_isolate.dart';
import 'sql_functions.dart';
import 'sqlite_busy_timeout.dart';

/// 只读连接单次查询的默认最长执行时长（#5592 第二步）。
///
/// 限制单次只读查询的快照持有上限，避免异常慢查询长期占住 WAL 读标记、阻碍主连接
/// checkpoint 导致 `-wal` 持续膨胀。
const Duration kDefaultReadOnlyQueryTimeout = Duration(seconds: 5);

/// 游标每拉取多少行检查一次墙钟超时。
const int _kTimeoutCheckRowStride = 64;

/// 只读连接单次查询超出时长上限时抛出的异常（查询语句已被 `dispose()` 立即释放
/// WAL 读快照）。
class FushiReadOnlyQueryTimeoutException implements TimeoutException {
  FushiReadOnlyQueryTimeoutException(this.message, this.duration);

  @override
  final String message;

  @override
  final Duration duration;

  @override
  String toString() =>
      'FushiReadOnlyQueryTimeoutException(${duration.inMilliseconds}ms): $message';
}

/// 主库 `fushi.db` 的独立只读连接（运行在独立后台 isolate 中，#5592 / BUG-5687）。
///
/// 设计约束：
/// - **严禁抢在损坏检测与侧车恢复之前打开**：调用方（`FushiDatabase`）必须先确保主连接
///   完成 `_openSqliteWithRecovery` 与 Drift 迁移后再调用 [open]；
/// - **严格只读**：以 `OpenMode.readOnly` 打开并执行 `PRAGMA query_only = ON`，永不写库、
///   永不创建文件、永不删侧车；
/// - **不阻塞主连接**：跑在独立后台 isolate，统计 / 列表类长查询与主连接的 UI 短读、写事务
///   物理隔离；
/// - **单次读限时且不持长事务**：每条查询在 autocommit 单语句下通过 `selectCursor` 拉取，
///   超时立刻 `dispose()` 释放 WAL 读快照；
/// - **可等待彻底关闭**：[close] 等只读 isolate 真正退出（sqlite 句柄已关），避免 Windows
///   换库 / 备份时残留文件句柄。
final class FushiReadOnlyConnection {
  FushiReadOnlyConnection._({
    required SendPort commandPort,
    required ReceivePort replyPort,
    required PendingIsolateReplies<List<Map<String, Object?>>> pending,
    required Future<void> isolateExited,
  }) : _commandPort = commandPort,
       _replyPort = replyPort,
       _pending = pending,
       _isolateExited = isolateExited;

  final SendPort _commandPort;
  final ReceivePort _replyPort;
  final PendingIsolateReplies<List<Map<String, Object?>>> _pending;
  final Future<void> _isolateExited;
  bool _closed = false;
  int _completedQueries = 0;

  /// 是否仍处于打开状态。
  bool get isOpen => !_closed;

  /// 已通过本只读连接完成的查询计数（供诊断与自动化测试验证分流生效）。
  int get completedQueries => _completedQueries;

  /// 打开指向已就绪磁盘库 [dbFilePath] 的独立只读连接。
  static Future<FushiReadOnlyConnection> open(String dbFilePath) async {
    final ReceivePort openPort = ReceivePort('fushi-db-ro-open');
    final RawReceivePort exitPort = RawReceivePort();
    final Completer<void> exited = Completer<void>();
    exitPort.handler = (Object? _) {
      exitPort.close();
      if (!exited.isCompleted) exited.complete();
    };

    final PendingIsolateReplies<SendPort> openPending =
        PendingIsolateReplies<SendPort>();
    final ({IsolateRequestId id, Future<SendPort> result}) opened = openPending
        .open();
    openPort.listen((Object? message) {
      if (message is IsolateReply) {
        openPending.deliver(message);
      } else {
        openPending.failAll(
          isolateDeath(message, 'fushi.db read-only isolate'),
        );
      }
    });

    try {
      final Isolate isolate = await spawnOwnedIsolate<_ReadOnlyOpenRequest>(
        _readOnlyIsolateMain,
        _ReadOnlyOpenRequest(
          path: dbFilePath,
          reply: openPort.sendPort,
          replyId: opened.id,
        ),
        debugName: 'fushi-db-ro ${p.basename(dbFilePath)}',
        onError: openPort.sendPort,
        onExit: openPort.sendPort,
      );
      final SendPort commandPort = await opened.result;
      isolate.addOnExitListener(exitPort.sendPort);

      final ReceivePort replyPort = ReceivePort('fushi-db-ro-reply');
      final PendingIsolateReplies<List<Map<String, Object?>>> pending =
          PendingIsolateReplies<List<Map<String, Object?>>>();
      replyPort.listen((Object? message) {
        if (message is IsolateReply) {
          pending.deliver(message);
        } else {
          pending.failAll(
            isolateDeath(message, 'fushi.db read-only query isolate'),
          );
        }
      });

      // isolate 若在运行期意外退出，及时唤醒并失败所有在飞只读请求。
      unawaited(
        exited.future.then((_) {
          pending.failAll(StateError('fushi.db read-only isolate exited'));
        }),
      );

      return FushiReadOnlyConnection._(
        commandPort: commandPort,
        replyPort: replyPort,
        pending: pending,
        isolateExited: exited.future,
      );
    } on Object {
      exitPort.close();
      rethrow;
    } finally {
      openPort.close();
    }
  }

  /// 在独立只读连接上执行单条只读 `SELECT` 查询。
  Future<List<Map<String, Object?>>> select(
    String sql, {
    List<Object?> args = const <Object?>[],
    Duration timeout = kDefaultReadOnlyQueryTimeout,
  }) async {
    if (_closed) {
      throw StateError('FushiReadOnlyConnection is closed');
    }
    final ({IsolateRequestId id, Future<List<Map<String, Object?>>> result})
    req = _pending.open();
    _commandPort.send(
      _ReadOnlyQueryRequest(
        sql: sql,
        args: args,
        timeoutMs: timeout.inMilliseconds,
        reply: _replyPort.sendPort,
        replyId: req.id,
      ),
    );
    final List<Map<String, Object?>> rows = await req.result;
    _completedQueries++;
    return rows;
  }

  /// 关闭只读连接并等待只读 isolate 退出（sqlite 句柄彻底释放）。幂等。
  Future<void> close() async {
    if (_closed) {
      await _isolateExited;
      return;
    }
    _closed = true;
    _commandPort.send(const _ReadOnlyCloseRequest());
    try {
      await _isolateExited;
    } finally {
      _pending.failAll(StateError('FushiReadOnlyConnection closed'));
      _replyPort.close();
    }
  }
}

final class _ReadOnlyOpenRequest {
  const _ReadOnlyOpenRequest({
    required this.path,
    required this.reply,
    required this.replyId,
  });

  final String path;
  final SendPort reply;
  final IsolateRequestId replyId;
}

final class _ReadOnlyQueryRequest {
  const _ReadOnlyQueryRequest({
    required this.sql,
    required this.args,
    required this.timeoutMs,
    required this.reply,
    required this.replyId,
  });

  final String sql;
  final List<Object?> args;
  final int timeoutMs;
  final SendPort reply;
  final IsolateRequestId replyId;
}

final class _ReadOnlyCloseRequest {
  const _ReadOnlyCloseRequest();
}

void _readOnlyIsolateMain(_ReadOnlyOpenRequest request) {
  final sqlite3.Database db;
  try {
    db = sqlite3.sqlite3.open(request.path, mode: sqlite3.OpenMode.readOnly);
    installWallClockBusyTimeout(db);
    db.execute('PRAGMA query_only = ON');
    db.execute('PRAGMA foreign_keys = ON');
    registerFushiSqlFunctions(db);
  } catch (e, stack) {
    IsolateReply.sendError(request.reply, request.replyId, e, stack);
    return;
  }

  final ReceivePort commands = ReceivePort('fushi-db-ro-cmd');
  IsolateReply.sendValue(request.reply, request.replyId, commands.sendPort);

  commands.listen((Object? message) {
    if (message is _ReadOnlyCloseRequest) {
      commands.close();
      db.dispose();
      return;
    }
    if (message is _ReadOnlyQueryRequest) {
      _executeReadOnlyQuery(db, message);
    }
  });
}

void _executeReadOnlyQuery(sqlite3.Database db, _ReadOnlyQueryRequest request) {
  final int limitMs = request.timeoutMs > 0
      ? request.timeoutMs
      : kDefaultReadOnlyQueryTimeout.inMilliseconds;
  final int limitUs = limitMs * 1000;
  final Stopwatch sw = Stopwatch()..start();

  // 每次查询的等锁预算不超过本次读超时上限，避免在 busy wait 里超限滞留。
  installWallClockBusyTimeout(
    db,
    timeout: Duration(milliseconds: limitMs < 5000 ? limitMs : 5000),
  );

  sqlite3.PreparedStatement? stmt;
  try {
    stmt = db.prepare(request.sql, persistent: false);
    if (!stmt.isReadOnly) {
      throw StateError('Non-read-only SQL rejected by read-only connection');
    }
    final sqlite3.IteratingCursor cursor = stmt.selectCursor(request.args);
    final List<String> columns = cursor.columnNames;
    final List<Map<String, Object?>> out = <Map<String, Object?>>[];
    int count = 0;
    while (cursor.moveNext()) {
      final sqlite3.Row row = cursor.current;
      final Map<String, Object?> map = <String, Object?>{};
      for (int i = 0; i < columns.length; i++) {
        map[columns[i]] = row.columnAt(i);
      }
      out.add(map);
      count++;
      if ((count & (_kTimeoutCheckRowStride - 1)) == 0 &&
          sw.elapsedMicroseconds > limitUs) {
        throw FushiReadOnlyQueryTimeoutException(
          'Read-only query exceeded ${limitMs}ms after $count rows',
          Duration(milliseconds: limitMs),
        );
      }
    }
    if (sw.elapsedMicroseconds > limitUs) {
      throw FushiReadOnlyQueryTimeoutException(
        'Read-only query exceeded ${limitMs}ms (${sw.elapsedMilliseconds}ms)',
        Duration(milliseconds: limitMs),
      );
    }
    IsolateReply.sendValue(request.reply, request.replyId, out);
  } catch (e, stack) {
    IsolateReply.sendError(request.reply, request.replyId, e, stack);
  } finally {
    // 无论成功、超时还是抛错，立即 finalize 语句释放 WAL 读快照。
    stmt?.dispose();
  }
}
