import 'dart:async';
import 'dart:isolate';

import 'package:fushi_isolate_reply/fushi_isolate_reply.dart';
import 'package:test/test.dart';

/// 模拟原生库加载失败（`Error` 一族，与 `Fushi*UnavailableError` 同形）。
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

/// worker：按命令抛出 / 回结果。
void _worker(SendPort host) {
  final ReceivePort inbox = ReceivePort();
  host.send(inbox.sendPort);
  inbox.listen((Object? raw) {
    final (int id, String what) = raw! as (int, String);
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
    final ({int id, Future<Object?> result}) r = pending.open();
    worker.send((r.id, what));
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
    final ({int id, Future<int> result}) r = typed.open();
    IsolateReply.sendValue(local.sendPort, r.id, <String, int>{'n': 1});
    await expectLater(r.result, throwsA(isA<TypeError>()));
  });
}
