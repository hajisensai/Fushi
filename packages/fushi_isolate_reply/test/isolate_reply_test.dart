import 'dart:async';
import 'dart:isolate';

import 'package:fushi_isolate_reply/fushi_isolate_reply.dart';
import 'package:test/test.dart';

/// 模拟原生库加载失败（`Error` 一族，与 `NativeLibraryUnavailableError` 同形）。
final class _LoadFailure extends Error {
  _LoadFailure(this.library);
  final String library;
  @override
  String toString() => '_LoadFailure: $library';
}

/// 引用了不可发送对象（`ReceivePort`）的错误。
final class _Unsendable extends Error {
  _Unsendable(this.port);
  final ReceivePort port;
  @override
  String toString() => '_Unsendable: holds a port';
}

/// 发给 [_worker] 的一条请求：编号字段声明成 [IsolateRequestId]，宿主只能填 open() 发的那个。
final class _Ask {
  const _Ask(this.id, this.what);
  final IsolateRequestId id;
  final String what;
}

/// worker：按命令抛出 / 回结果。
void _worker(SendPort host) {
  final ReceivePort inbox = ReceivePort();
  host.send(inbox.sendPort);
  inbox.listen((Object? raw) {
    if (raw is! _Ask) throw ArgumentError.value(raw, 'raw', 'not an _Ask');
    final _Ask(:id, :what) = raw;
    try {
      switch (what) {
        case 'value':
          IsolateReply.sendValue(host, id, <String, int>{'n': 1});
        case 'load':
          throw _LoadFailure('libdemo');
        case 'map':
          // 抛出一个 Map：成败按标记判，不按「结果长什么样」猜。
          throw <String, int>{'n': 1};
        case 'unsendable':
          throw _Unsendable(ReceivePort());
        case 'unsendable-value':
          IsolateReply.sendValue(host, id, ReceivePort());
        case 'die':
          Isolate.exit();
      }
    } catch (error, stack) {
      IsolateReply.sendError(host, id, error, stack);
    }
  });
}

/// 单请求 worker：只干一件事，回信端口就是那条请求。
void _soleWorker((SendPort, String) boot) {
  final (SendPort host, String what) = boot;
  try {
    switch (what) {
      case 'value':
        IsolateSoleReply.sendValue(host, <String, int>{'n': 1});
      case 'unsendable-value':
        IsolateSoleReply.sendValue(host, ReceivePort());
      case 'load':
        throw _LoadFailure('libsole');
      case 'unsendable':
        throw _Unsendable(ReceivePort());
    }
  } catch (error, stack) {
    IsolateSoleReply.sendError(host, error, stack);
  }
}

/// worker 启动失败（原生库加载失败）：整个 worker 不可用，不属于任何请求。
void _bootFailsToLoad(SendPort host) {
  try {
    throw _LoadFailure('libboot');
  } catch (error, stack) {
    IsolateFailure.send(host, error, stack);
  }
}

/// worker 启动失败，错误对象引用了不可发送的对象。
void _bootFailsUnsendable(SendPort host) {
  final ReceivePort held = ReceivePort();
  try {
    throw _Unsendable(held);
  } catch (error, stack) {
    IsolateFailure.send(host, error, stack);
  } finally {
    held.close();
  }
}

void main() {
  late ReceivePort port;
  late SendPort worker;
  late Isolate isolate;
  late PendingIsolateReplies<Object?> pending;
  final List<Object> deaths = <Object>[];

  setUp(() async {
    pending = PendingIsolateReplies<Object?>();
    deaths.clear();
    port = ReceivePort();
    final Completer<SendPort> ready = Completer<SendPort>();
    port.listen((Object? message) {
      if (message is SendPort) {
        ready.complete(message);
      } else if (message is IsolateReply) {
        pending.deliver(message);
      } else {
        final RemoteError death = isolateDeath(message, 'demo worker');
        deaths.add(death);
        pending.failAll(death, death.stackTrace);
      }
    });
    isolate = await Isolate.spawn<SendPort>(
      _worker,
      port.sendPort,
      onExit: port.sendPort,
      onError: port.sendPort,
      debugName: 'demo-worker',
    );
    worker = await ready.future;
  });

  tearDown(() {
    isolate.kill(priority: Isolate.immediate);
    port.close();
  });

  Future<Object?> ask(String what) {
    final ({IsolateRequestId id, Future<Object?> result}) r = pending.open();
    worker.send(_Ask(r.id, what));
    return r.result;
  }

  test('成功回信带结果', () async {
    expect(await ask('value'), <String, int>{'n': 1});
  });

  test('加载失败到了宿主仍是原类型（Error，接不进 on Exception）', () async {
    await expectLater(
      ask('load'),
      throwsA(
        isA<_LoadFailure>().having(
          (_LoadFailure e) => e.library,
          'library',
          'libdemo',
        ),
      ),
    );
  });

  test('worker 抛出一个 Map 仍是失败', () async {
    await expectLater(ask('map'), throwsA(<String, int>{'n': 1}));
  });

  test('错误对象发不过去：退成保留类型名与文本的 RemoteError', () async {
    await expectLater(
      ask('unsendable'),
      throwsA(
        isA<RemoteError>().having(
          (RemoteError e) => '$e',
          'text',
          allOf(contains('_Unsendable'), contains('holds a port')),
        ),
      ),
    );
    // worker 没死：后面的请求照常。
    expect(await ask('value'), <String, int>{'n': 1});
  });

  test('结果发不过去：这次请求以 RemoteError 失败结束，worker 照常', () async {
    await expectLater(
      ask('unsendable-value'),
      throwsA(
        isA<RemoteError>().having(
          (RemoteError e) => '$e',
          'text',
          contains('cannot be sent'),
        ),
      ),
    );
    expect(await ask('value'), <String, int>{'n': 1});
  });

  test('worker 死亡：全部在等的请求以错误结束', () async {
    // 两个请求的失败都先挂上处理，再等 worker 死。
    final Future<void> other = expectLater(
      ask('never-answered'),
      throwsA(isA<RemoteError>()),
    );
    await expectLater(ask('die'), throwsA(isA<RemoteError>()));
    await other;
    expect(deaths, hasLength(1));
    expect(pending.isEmpty, isTrue);
  });

  test('结果对不上解码：请求以解码错误结束，不从消息处理里漏出去', () async {
    final PendingIsolateReplies<int> typed = PendingIsolateReplies<int>(
      decode: (Object? value) => (value! as Map<String, int>)['missing']!,
    );
    final ReceivePort local = ReceivePort();
    addTearDown(local.close);
    local.listen((Object? m) => typed.deliver(m! as IsolateReply));
    final ({IsolateRequestId id, Future<int> result}) r = typed.open();
    IsolateReply.sendValue(local.sendPort, r.id, <String, int>{'n': 1});
    await expectLater(r.result, throwsA(isA<TypeError>()));
  });

  group('请求编号伪造不出来（IsolateRequestId 是类，类型测试是真的）', () {
    // 扩展类型时代这三条都能把一个 int 冒充成编号（转换运行期只查 int）；换成类以后在运行期
    // 就失败，伪造的编号走不到 IsolateReply.sendValue / sendError。
    final Object forged = -1;

    test('int 转不成编号', () {
      expect(forged is IsolateRequestId, isFalse);
      expect(() => forged as IsolateRequestId, throwsA(isA<TypeError>()));
    });

    test('dynamic 的隐式下转同样失败', () {
      final dynamic raw = forged;
      expect(() {
        final IsolateRequestId id = raw;
        return id;
      }, throwsA(isA<TypeError>()));
    });

    test('宿主发的 record 带 -1：按 record 类型收不下', () {
      final Object message = (-1, 'value');
      expect(message is (IsolateRequestId, String), isFalse);
    });

    test('过 isolate 边界复制后编号仍按值相等，回信对得上', () async {
      final PendingIsolateReplies<int> p = PendingIsolateReplies<int>();
      final ({IsolateRequestId id, Future<int> result}) r = p.open();
      final IsolateRequestId id = r.id;
      // 闭包连同捕获的编号被复制进新 isolate，再带回来：已经不是同一个对象。
      final IsolateRequestId copied = await Isolate.run(() => id);
      expect(identical(copied, id), isFalse);
      expect(copied, r.id);
      expect(copied.hashCode, r.id.hashCode);
      expect(p.open().id, isNot(r.id));
    });
  });

  group('IsolateSoleReply（单请求通道，不带编号）', () {
    Future<IsolateSoleReply> sole(String what) async {
      final ReceivePort port = ReceivePort();
      final Future<Object?> first = port.first;
      await Isolate.spawn<(SendPort, String)>(_soleWorker, (
        port.sendPort,
        what,
      ));
      final Object? message = await first;
      expect(message, isA<IsolateSoleReply>());
      expect(message, isNot(isA<IsolateReply>()));
      return message! as IsolateSoleReply;
    }

    test('成功：结果原样到达', () async {
      final IsolateSoleReply reply = await sole('value');
      expect(reply.ok, isTrue);
      expect(reply.payload, <String, int>{'n': 1});
      expect(() => reply.failure, throwsStateError);
    });

    test('失败：原错误对象与 worker 堆栈到达', () async {
      final IsolateSoleReply reply = await sole('load');
      expect(reply.ok, isFalse);
      final (Object error, StackTrace stack) = reply.failure;
      expect(
        error,
        isA<_LoadFailure>().having(
          (_LoadFailure e) => e.library,
          'library',
          'libsole',
        ),
      );
      expect('$stack', contains('_soleWorker'));
    });

    test('错误对象发不过去：退成保留类型名的 RemoteError', () async {
      final (Object error, StackTrace _) = (await sole('unsendable')).failure;
      expect(error, isA<RemoteError>());
      expect('$error', contains('_Unsendable'));
    });

    test('结果发不过去：以 RemoteError 失败结束', () async {
      final IsolateSoleReply reply = await sole('unsendable-value');
      expect(reply.ok, isFalse);
      expect(reply.payload, isA<RemoteError>());
    });
  });

  group('IsolateFailure（worker 级失败，不占请求编号）', () {
    Future<Object?> bootFailure(void Function(SendPort) entry) async {
      final ReceivePort boot = ReceivePort();
      final Future<Object?> first = boot.first;
      await Isolate.spawn<SendPort>(entry, boot.sendPort);
      return first;
    }

    test('启动失败到了宿主是 IsolateFailure，带原类型的错误对象', () async {
      final Object? message = await bootFailure(_bootFailsToLoad);
      expect(message, isA<IsolateFailure>());
      expect(message, isNot(isA<IsolateReply>()));
      final (Object error, StackTrace stack) =
          (message! as IsolateFailure).failure;
      expect(
        error,
        isA<_LoadFailure>().having(
          (_LoadFailure e) => e.library,
          'library',
          'libboot',
        ),
      );
      expect('$stack', contains('_bootFailsToLoad'));
    });

    test('错误对象发不过去：退成保留类型名与文本的 RemoteError', () async {
      final Object? message = await bootFailure(_bootFailsUnsendable);
      final (Object error, StackTrace _) = (message! as IsolateFailure).failure;
      expect(
        error,
        isA<RemoteError>().having(
          (RemoteError e) => '$e',
          'text',
          allOf(contains('_Unsendable'), contains('holds a port')),
        ),
      );
    });
  });

  group('runIsolateJob（一次性后台任务）', () {
    test('进度按顺序到宿主，结果原样回来', () async {
      final List<Object?> progress = <Object?>[];
      final int result = await runIsolateJob<int, int>(
        _countJob,
        3,
        onProgress: progress.add,
        debugName: 'count-job',
      );
      expect(result, 3);
      expect(progress, <Object?>[0, 1, 2]);
    });

    test('job 抛加载失败：宿主以同一类型结束（不是文本、不是业务异常）', () async {
      await expectLater(
        runIsolateJob<int, int>(_loadFailJob, 0),
        throwsA(
          isA<_LoadFailure>().having(
            (_LoadFailure e) => e.library,
            'library',
            'libdemo',
          ),
        ),
      );
    });

    test('job 抛业务异常：原对象回来', () async {
      await expectLater(
        runIsolateJob<int, int>(_businessFailJob, 0),
        throwsA(isA<FormatException>()),
      );
    });

    test('worker 死亡（没回信就退出）：以 RemoteError 结束，不挂住', () async {
      await expectLater(
        runIsolateJob<int, int>(_exitJob, 0, debugName: 'dying-job'),
        throwsA(
          isA<RemoteError>().having(
            (RemoteError e) => '$e',
            'text',
            contains('dying-job'),
          ),
        ),
      );
    });

    test('中止：杀掉 isolate，以调用方给的对象结束', () async {
      final Completer<Object> abort = Completer<Object>();
      final Future<int> job = runIsolateJob<int, int>(
        _hangJob,
        0,
        onProgress: (Object? _) => abort.complete(const _Cancelled()),
        abort: abort.future,
      );
      await expectLater(job, throwsA(isA<_Cancelled>()));
    });

    test('abort 在 spawn 返回前就已完成：以 abort 的对象结束，没有未处理错误', () async {
      final List<Object> uncaught = <Object>[];
      Object? outcome;
      await runZonedGuarded(() async {
        try {
          await runIsolateJob<int, int>(
            _hangJob,
            0,
            abort: Future<Object>.value(const _Cancelled()),
          );
        } on _Cancelled catch (error) {
          outcome = error;
        }
        await pumpEventQueue();
      }, (Object error, StackTrace _) => uncaught.add(error));
      expect(outcome, isA<_Cancelled>());
      expect(uncaught, isEmpty);
    });

    test('spawn 抛错后 abort 才完成：以 spawn 的错误结束，没有未处理错误', () async {
      final List<Object> uncaught = <Object>[];
      final Completer<Object> abort = Completer<Object>();
      final ReceivePort unsendable = ReceivePort();
      addTearDown(unsendable.close);
      Object? outcome;
      await runZonedGuarded(() async {
        try {
          // 参数里带 ReceivePort：发不过去，Isolate.spawn 自己抛 ArgumentError。
          await runIsolateJob<ReceivePort, int>(
            _portJob,
            unsendable,
            abort: abort.future,
          );
        } on ArgumentError catch (error) {
          outcome = error;
        }
        abort.complete(const _Cancelled());
        await pumpEventQueue();
      }, (Object error, StackTrace _) => uncaught.add(error));
      expect(outcome, isA<ArgumentError>());
      expect(uncaught, isEmpty);
    });
  });
}

int _portJob(ReceivePort _, void Function(Object? progress) emit) => 0;

/// 业务上的「已取消」。
final class _Cancelled implements Exception {
  const _Cancelled();
}

int _countJob(int n, void Function(Object? progress) emit) {
  for (int i = 0; i < n; i++) {
    emit(i);
  }
  return n;
}

int _loadFailJob(int _, void Function(Object? progress) emit) =>
    throw _LoadFailure('libdemo');

int _businessFailJob(int _, void Function(Object? progress) emit) =>
    throw const FormatException('bad data');

int _exitJob(int _, void Function(Object? progress) emit) => Isolate.exit();

Future<int> _hangJob(int _, void Function(Object? progress) emit) {
  // 开着一个端口让 isolate 活着，直到被杀。
  ReceivePort();
  emit('started');
  return Completer<int>().future;
}
