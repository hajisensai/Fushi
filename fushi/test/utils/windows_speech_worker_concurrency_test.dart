// BUG-6176：Windows 系统语音工作进程客户端必须能同时处理多个在途请求。
//
// 真 app 里查词 ♪ 的 TTS 兜底合成（op speak）与列系统声音（op voices）会同时进来；
// 旧实现每个请求 write 后 `await socket.flush()`，flush 期间 sink 处于 bound 状态，
// 第二个请求的 write 抛 `StateError: StreamSink is bound to a stream`，两个请求一起失败。
// 这里用真 loopback socket 扮演工作进程（协议与 PowerShell 脚本同一套编码），只把
// 起进程换成假进程，驱动的是生产的 [WindowsSpeechWorker]。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/misc/windows_speech_worker.dart';

class _FakeWorkerProcess implements Process {
  _FakeWorkerProcess(int port) {
    _stdout.add(
      utf8.encode(
        '${encodeWindowsSpeechMessage(<String, Object?>{'id': 0, 'ready': true, 'port': port})}\n',
      ),
    );
  }

  final StreamController<List<int>> _stdout = StreamController<List<int>>();
  final Completer<int> _exit = Completer<int>();

  @override
  Stream<List<int>> get stdout => _stdout.stream;

  @override
  Stream<List<int>> get stderr => const Stream<List<int>>.empty();

  @override
  IOSink get stdin => throw UnsupportedError('worker talks over the socket');

  @override
  int get pid => 4242;

  @override
  Future<int> get exitCode => _exit.future;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    if (!_exit.isCompleted) _exit.complete(-1);
    unawaited(_stdout.close());
    return true;
  }
}

/// 扮演工作进程：首行是口令，之后每行一个请求，按 id 回 `{id, ok, op}`。
Future<ServerSocket> _startFakeWorkerServer(List<String> seenOps) async {
  final ServerSocket server = await ServerSocket.bind(
    InternetAddress.loopbackIPv4,
    0,
  );
  server.listen((Socket client) {
    bool authed = false;
    client
        .cast<List<int>>()
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((String line) {
          if (!authed) {
            authed = true;
            return;
          }
          final Map<String, Object?>? message = decodeWindowsSpeechMessage(
            line,
          );
          if (message == null) return;
          if (message['op'] == 'exit') {
            unawaited(client.close());
            return;
          }
          seenOps.add('${message['op']}');
          client.write(
            '${encodeWindowsSpeechMessage(<String, Object?>{'id': message['id'], 'ok': true, 'op': message['op']})}\n',
          );
        });
  });
  return server;
}

void main() {
  test('concurrent requests share one worker connection and all succeed '
      '(BUG-6176)', () async {
    final List<String> seenOps = <String>[];
    final ServerSocket server = await _startFakeWorkerServer(seenOps);
    addTearDown(server.close);
    int starts = 0;
    final WindowsSpeechWorker worker = WindowsSpeechWorker(
      startProcess: (String executable, List<String> arguments) async {
        starts++;
        return _FakeWorkerProcess(server.port);
      },
      idleTimeout: const Duration(milliseconds: 50),
      requestTimeout: const Duration(seconds: 10),
    );

    final List<Map<String, Object?>> replies = await Future.wait(
      <Future<Map<String, Object?>>>[
        worker.request(<String, Object?>{'op': 'voices'}),
        worker.request(<String, Object?>{'op': 'speak', 'text': 'hello'}),
        worker.request(<String, Object?>{'op': 'voices'}),
      ],
    );

    expect(replies.map((Map<String, Object?> r) => r['op']), <String>[
      'voices',
      'speak',
      'voices',
    ]);
    expect(replies.every((Map<String, Object?> r) => r['ok'] == true), isTrue);
    expect(seenOps, hasLength(3), reason: '三个请求都必须真的发到工作进程');
    expect(starts, 1, reason: '并发请求共用一个工作进程，不因写冲突被杀掉重起');

    // 之后的请求仍走同一连接（没有被判成不可用）。
    final Map<String, Object?> again = await worker.request(<String, Object?>{
      'op': 'speak',
      'text': 'again',
    });
    expect(again['ok'], isTrue);
    expect(starts, 1);
  });

  test('stderr in the console code page (not UTF-8) decodes without an '
      'unhandled error (BUG-6177)', () async {
    // 中文系统 PowerShell 按 936 写 stderr：「你好」的 GBK 字节不是合法 UTF-8。
    final String text = await decodeWindowsSpeechStderr(
      Stream<List<int>>.fromIterable(<List<int>>[
        <int>[0x41, 0xC4],
        <int>[0xE3, 0xBA, 0xC3, 0x0A],
      ]),
    );
    expect(text, isNotEmpty);
    expect(
      await decodeWindowsSpeechStderr(const Stream<List<int>>.empty()),
      isEmpty,
    );
  });
}
