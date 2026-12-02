/// 跨 isolate 请求 / 回信的错误信封：worker 一侧 [IsolateReply.sendValue] /
/// [IsolateReply.sendError]，宿主一侧 [PendingIsolateReplies]。
///
/// 不变式：**worker 里一条请求的失败，到了宿主那边以同一个错误对象结束**（同一 isolate 组里
/// `SendPort.send` 能直接传对象）。原生库加载失败过了 isolate 边界仍是它原来的类型（`Error`
/// 一族），调用方「只接业务异常（`on Exception`）」才不会把它当成业务失败吞掉。
///
/// - 成败显式标记（[IsolateReply.ok]），不按「结果长什么样」猜：worker 抛出一个 `Map` / `List`
///   也还是失败。
/// - 错误对象发不过去（引用了 `ReceivePort`、原生资源等不可发送的对象）时退成
///   [RemoteError]：保留原类型名与文本、worker 堆栈，失败一定能到达宿主，不会因为 `send` 在
///   `catch` 里再抛一次而让 worker 死掉、请求挂到超时。[RemoteError] 实现的是 `Error`，退化后
///   照样接不进 `on Exception`。
/// - 不属于任何一条请求的 worker 级失败（启动失败、流式 worker 的流错误）走 [IsolateFailure]，
///   按信封类型区分，不占请求编号、不靠哨兵号。
/// - 请求编号是 [IsolateRequestId]，只由 [PendingIsolateReplies.open] 发：它是带私有构造函数的
///   类，字面量、手挑的常量号编不过，把 `int` 转过去在运行期就失败。请求消息是字段声明成
///   [IsolateRequestId] 的类，worker 按类收下、把编号原样交回。回信端口本身就是那条请求的单请求
///   通道用 [IsolateSoleReply]，同样不占编号。
/// - worker 死亡（spawn 时把 `onError` / `onExit` 挂到同一个端口）：宿主用 [isolateDeath] 把那条
///   消息变成错误，[PendingIsolateReplies.failAll] 让全部在等的请求以它结束。
library;

import 'dart:async';
import 'dart:isolate';

/// 一条请求的编号：**只由 [PendingIsolateReplies.open] 发**。
///
/// 是一个类（不是表示类型为 `int` 的扩展类型），构造函数库私有：worker 一侧只能把宿主发来的
/// 编号原样交回 [IsolateReply.sendValue] / [IsolateReply.sendError]，写不出字面量或手挑的常量号
/// （`-1` 当「整个 worker 失败」、`0` 当「唯一一条回信」这类哨兵）。扩展类型的转换运行期只查
/// `int`，`(-1 as Object) as IsolateRequestId`、`dynamic` 的隐式下转都能把一个 `int` 冒充成编号；
/// 类的类型测试是真的，这些写法在运行期就以 `TypeError` 失败，伪造的编号走不到回信。
///
/// 宿主发给 worker 的请求消息是**字段声明成 [IsolateRequestId] 的类**，worker 只按类收下（`is` /
/// 对象模式），不对编号本身做类型转换；`fushi/test/build/isolate_reply_alignment_guard_test.dart`
/// 拦 `as` / `is` / 模式里出现这个类型的写法。worker 级失败走 [IsolateFailure]，单请求通道（回信
/// 端口本身就是那条请求）走 [IsolateSoleReply]，都不占编号。
///
/// 过 isolate 边界时消息会被复制，所以按编号值比较相等（[PendingIsolateReplies] 拿它当键）。
final class IsolateRequestId {
  const IsolateRequestId._(this._value);

  final int _value;

  @override
  bool operator ==(Object other) =>
      other is IsolateRequestId && other._value == _value;

  @override
  int get hashCode => _value.hashCode;

  @override
  String toString() => 'IsolateRequestId($_value)';
}

/// worker → 宿主的一封回信的成败与内容：带请求编号的 [IsolateReply]，或单请求通道的
/// [IsolateSoleReply]。
sealed class IsolateOutcome {
  const IsolateOutcome._(this.ok, this.payload, this.stack, this.origin);

  /// 成败标记：true = [payload] 是结果；false = [payload] 是失败的错误对象。
  final bool ok;

  /// 结果，或错误对象（失败时非空）。
  final Object? payload;

  /// 失败时 worker 一侧的堆栈文本；成功为 null。
  final String? stack;

  /// 回信的 isolate 的 `debugName`。
  final String? origin;

  /// 失败回信（[ok] 为 false）的原错误对象与 worker 一侧的堆栈：不经 [PendingIsolateReplies]、
  /// 直接把失败交给别的通道时用。不属于任何请求的失败不走这里，走 [IsolateFailure]。
  (Object, StackTrace) get failure {
    if (ok) throw StateError('$runtimeType is a success reply');
    return (payload!, StackTrace.fromString(stack ?? ''));
  }
}

/// worker → 宿主：带请求编号的一封回信，宿主交给 [PendingIsolateReplies.deliver]。
final class IsolateReply extends IsolateOutcome {
  const IsolateReply._(
    this.id,
    super.ok,
    super.payload,
    super.stack,
    super.origin,
  ) : super._();

  /// 请求编号（[PendingIsolateReplies.open] 发的）。
  final IsolateRequestId id;

  /// worker 侧：把 [value] 作为请求 [id] 的结果送回。[value] 发不过去（引用了不可发送的对象）
  /// 时这次请求以 [RemoteError] 失败结束：回信一定送到，worker 不因 `send` 抛出而死、请求不挂住。
  static void sendValue(SendPort port, IsolateRequestId id, Object? value) {
    final String? origin = Isolate.current.debugName;
    _sendValue(
      port,
      value,
      (bool ok, Object? payload, String? stack) =>
          IsolateReply._(id, ok, payload, stack, origin),
    );
  }

  /// worker 侧：把请求 [id] 的失败原样（错误对象 + 堆栈）送回；对象发不过去时退成保留类型名与
  /// 文本的 [RemoteError]。
  static void sendError(
    SendPort port,
    IsolateRequestId id,
    Object error,
    StackTrace stack,
  ) {
    final String? origin = Isolate.current.debugName;
    _sendFailure(
      port,
      error,
      stack,
      (Object sent) => IsolateReply._(id, false, sent, '$stack', origin),
    );
  }
}

/// worker → 宿主：**单请求通道**的唯一回信——回信端口本身就是那条请求（一个 worker 只干一件事
/// 就退出，或每条命令自带一次性回执端口），宿主直接读 [ok] / [payload] / [failure]，不经
/// [PendingIsolateReplies]。
///
/// 与 [IsolateReply] 按信封类型区分：不带编号，所以不必约定「编号 0 = 唯一一条回信」，也交不进
/// [PendingIsolateReplies.deliver]（那里只收带编号的回信）。失败语义同 [IsolateReply]。
final class IsolateSoleReply extends IsolateOutcome {
  const IsolateSoleReply._(super.ok, super.payload, super.stack, super.origin)
    : super._();

  /// worker 侧：把 [value] 作为这条通道的结果送回；发不过去时以 [RemoteError] 失败结束。
  static void sendValue(SendPort port, Object? value) {
    final String? origin = Isolate.current.debugName;
    _sendValue(
      port,
      value,
      (bool ok, Object? payload, String? stack) =>
          IsolateSoleReply._(ok, payload, stack, origin),
    );
  }

  /// worker 侧：把这条通道的失败原样（错误对象 + 堆栈）送回；发不过去时退成 [RemoteError]。
  static void sendError(SendPort port, Object error, StackTrace stack) {
    final String? origin = Isolate.current.debugName;
    _sendFailure(
      port,
      error,
      stack,
      (Object sent) => IsolateSoleReply._(false, sent, '$stack', origin),
    );
  }
}

/// 送出一封成功信封：[value] 发不过去（引用了不可发送的对象）时这封回信以 [RemoteError] 失败
/// 结束——回信一定送到，worker 不因 `send` 抛出而死、请求不挂住。
void _sendValue(
  SendPort port,
  Object? value,
  IsolateOutcome Function(bool ok, Object? payload, String? stack) envelope,
) {
  try {
    port.send(envelope(true, value, null));
  } on ArgumentError catch (error, stack) {
    // `send` 拒收不可发送的对象时抛 ArgumentError（Illegal argument in isolate message）；
    // 它的 invalidValue 可能正引用着那个对象，不原样转发。
    port.send(
      envelope(
        false,
        RemoteError(
          'result of type ${value.runtimeType} cannot be sent: '
              '${error.message}',
          '$stack',
        ),
        '$stack',
      ),
    );
  }
}

/// worker → 宿主：**不属于任何一条带编号请求**的失败——整个 worker 起不来（接不上库、建不起推理
/// 会话、原生库加载失败），或流式 worker 的流错误（没有请求编号可对）。
///
/// 与 [IsolateReply] 按信封类型区分，不占请求编号空间：宿主收到它就知道是 worker 级失败，不必约定
/// 「编号 -1 / 0 表示整个 worker 失败」这类哨兵号。失败语义同 [IsolateReply.sendError]：同一个错误
/// 对象原样到达宿主，发不过去时退成保留类型名与文本的 [RemoteError]。
final class IsolateFailure {
  const IsolateFailure._(this.error, this.stack, this.origin);

  /// worker 里的原错误对象（发不过去时为 [RemoteError]）。
  final Object error;

  /// worker 一侧的堆栈文本。
  final String stack;

  /// 发出失败的 isolate 的 `debugName`。
  final String? origin;

  /// 原错误对象与 worker 一侧的堆栈（交给 `Completer.completeError` /
  /// `controller.addError` / `Error.throwWithStackTrace`）。
  (Object, StackTrace) get failure => (error, StackTrace.fromString(stack));

  /// worker 侧：把 worker 级失败送回宿主。
  static void send(SendPort port, Object error, StackTrace stack) {
    final String? origin = Isolate.current.debugName;
    _sendFailure(
      port,
      error,
      stack,
      (Object sent) => IsolateFailure._(sent, '$stack', origin),
    );
  }
}

/// 送出一封失败信封：[error] 发不过去（引用了不可发送的对象）时退成保留类型名与文本的
/// [RemoteError] 再送，失败一定送到，worker 不因 `send` 在 `catch` 里再抛一次而死。
void _sendFailure(
  SendPort port,
  Object error,
  StackTrace stack,
  Object Function(Object error) envelope,
) {
  try {
    port.send(envelope(error));
  } on ArgumentError {
    // `send` 拒收不可发送的对象时抛 ArgumentError（Illegal argument in isolate message）。
    port.send(envelope(RemoteError('${error.runtimeType}: $error', '$stack')));
  }
}

/// spawn 时挂在回信端口上的 `onError`（`[错误文本, 堆栈文本]`）/ `onExit`（null）消息 → 让在等的
/// 请求结束的错误。[name] 写进文本，点名是哪个 isolate 没了。
RemoteError isolateDeath(Object? message, String name) {
  if (message is List && message.isNotEmpty) {
    return RemoteError(
      '$name failed: ${message.first}',
      message.length > 1 ? '${message[1]}' : '',
    );
  }
  return RemoteError('$name exited', '');
}

/// 宿主侧：发出去、还在等回信的请求。
///
/// [T] 是请求结果的类型；回信里的结果经 [decode] 换成它（不给就直接按 [T] 取）。
final class PendingIsolateReplies<T> {
  PendingIsolateReplies({T Function(Object? value)? decode}) : _decode = decode;

  final T Function(Object? value)? _decode;
  final Map<IsolateRequestId, Completer<T>> _waiting =
      <IsolateRequestId, Completer<T>>{};
  int _next = 0;

  /// 没有在等的请求。
  bool get isEmpty => _waiting.isEmpty;

  /// 有在等的请求。
  bool get isNotEmpty => _waiting.isNotEmpty;

  /// 登记一个请求：返回发给 worker 的编号与等它回信的 Future。
  ({IsolateRequestId id, Future<T> result}) open() {
    final IsolateRequestId id = IsolateRequestId._(_next++);
    final Completer<T> waiting = Completer<T>();
    _waiting[id] = waiting;
    return (id: id, result: waiting.future);
  }

  /// 把 [reply] 交给在等它的请求：成功以结果结束，失败以**原错误对象**与 worker 堆栈结束。返回
  /// 有没有请求在等它（没有 = 已经以别的方式结束了，回信丢掉）。
  bool deliver(IsolateReply reply) {
    final Completer<T>? waiting = _waiting.remove(reply.id);
    if (waiting == null) return false;
    if (!reply.ok) {
      waiting.completeError(
        reply.payload!,
        StackTrace.fromString(reply.stack ?? ''),
      );
      return true;
    }
    final T value;
    try {
      final T Function(Object? value)? decode = _decode;
      value = decode == null ? reply.payload as T : decode(reply.payload);
    } catch (error, stack) {
      // 结果对不上类型 / 解码失败：这次请求以它结束，不让它从消息处理里漏出去、请求挂住。
      waiting.completeError(error, stack);
      return true;
    }
    waiting.complete(value);
    return true;
  }

  /// worker 没了 / 关闭：全部在等的请求以 [error] 结束。
  void failAll(Object error, [StackTrace? stack]) {
    final List<Completer<T>> all = _waiting.values.toList(growable: false);
    _waiting.clear();
    for (final Completer<T> waiting in all) {
      waiting.completeError(error, stack);
    }
  }
}

/// 一次性后台任务：新起一个 isolate 跑 [job]，以它的结果或**原错误对象**结束（与 `Isolate.run`
/// 同一口径，回信走 [IsolateReply] / [PendingIsolateReplies]），另外：
///
/// - 进度：[job] 经第二个参数 `emit` 发回任意条进度消息，宿主一侧按到达顺序交给 [onProgress]
///   （解包逐块回报字节数这类）；
/// - 中止：[abort] 完成时杀掉 isolate，任务以 [abort] 给出的对象结束（调用方自己的「已取消」）；
///   spawn 在途时就完成（含传入一个已完成的 Future）的，等 spawn 返回后再杀、再结束，结果相同；
/// - spawn 本身抛错：任务以那个错误结束（之后再完成的 [abort] 不再起作用）；
/// - worker 死亡（未捕获错误、被杀、没回信就退出）：任务以 [isolateDeath] 的 `RemoteError` 结束。
///
/// [job] 与 [argument] 要能发给新 isolate（顶层 / 静态函数，或只捕获可发送值的闭包）。
Future<R> runIsolateJob<A, R>(
  FutureOr<R> Function(A argument, void Function(Object? progress) emit) job,
  A argument, {
  void Function(Object? progress)? onProgress,
  Future<Object>? abort,
  String debugName = 'isolate-job',
}) async {
  final ReceivePort port = ReceivePort(debugName);
  final PendingIsolateReplies<R> pending = PendingIsolateReplies<R>();
  final ({IsolateRequestId id, Future<R> result}) request = pending.open();
  // 回信、进度、死亡消息走同一个端口：同一端口按发送顺序到达，回信一定先于 onExit。
  port.listen((Object? message) {
    if (message is IsolateReply) {
      pending.deliver(message);
    } else if (message is _JobProgress) {
      onProgress?.call(message.value);
    } else {
      pending.failAll(isolateDeath(message, debugName));
    }
  });
  // 时序不变式：请求只在「有人在等 request.result」之后才会被结束。spawn 在途时还没人等，这时
  // 完成的 abort 只记下理由，spawn 返回（或抛错）后与 `await request.result` 在同一段同步代码里
  // 结束请求；否则 Completer 以错误结束却没有监听，同一个错误会再漏一份给 zone。
  Isolate? isolate;
  bool settled = false; // spawn 已返回或已抛错：之后的 abort 可以直接结束请求
  Object? abortReason;
  unawaited(
    abort?.then((Object reason) {
      abortReason ??= reason;
      if (!settled) return;
      isolate?.kill(priority: Isolate.immediate);
      pending.failAll(reason);
    }),
  );
  try {
    Object? spawnError;
    StackTrace? spawnStack;
    try {
      isolate = await Isolate.spawn<_JobStart<A, R>>(
        _jobMain<A, R>,
        _JobStart<A, R>(job, argument, request.id, port.sendPort),
        onError: port.sendPort,
        onExit: port.sendPort,
        debugName: debugName,
      );
    } catch (error, stack) {
      // spawn 的失败（参数发不过去等）原样作为这次任务的结果，经 request.result 交回调用方；
      // 请求同时被结束，之后再完成的 abort 不会再结束一个没人等的请求。
      spawnError = error;
      spawnStack = stack;
    }
    settled = true;
    final Object? reason = abortReason;
    if (reason != null) {
      isolate?.kill(priority: Isolate.immediate);
      pending.failAll(reason);
    } else if (spawnError != null) {
      pending.failAll(spawnError, spawnStack);
    }
    return await request.result;
  } finally {
    port.close();
    isolate?.kill(priority: Isolate.immediate);
  }
}

/// [runIsolateJob] 的一条进度消息（与回信、死亡消息区分开）。
final class _JobProgress {
  const _JobProgress(this.value);
  final Object? value;
}

final class _JobStart<A, R> {
  const _JobStart(this.job, this.argument, this.id, this.port);
  final FutureOr<R> Function(A argument, void Function(Object? progress) emit)
  job;
  final A argument;
  final IsolateRequestId id;
  final SendPort port;
}

Future<void> _jobMain<A, R>(_JobStart<A, R> start) async {
  try {
    final R value = await start.job(
      start.argument,
      (Object? progress) => start.port.send(_JobProgress(progress)),
    );
    IsolateReply.sendValue(start.port, start.id, value);
  } catch (error, stack) {
    IsolateReply.sendError(start.port, start.id, error, stack);
  }
}
