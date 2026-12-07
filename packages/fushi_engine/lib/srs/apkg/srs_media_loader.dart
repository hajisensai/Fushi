/// 导入时媒体文件的读取、解压、zstd、SHA-1 放在后台 worker 里做（BUG-5927）。
///
/// 以前导入流程（跑在 UI isolate）每个媒体文件 `await` 读出压缩数据后，在 UI isolate 上同步 inflate，
/// 再由媒体库同步算 SHA-1 定存储名。实测 14.5 万个媒体（2.4 GB）：inflate 10.5 s + SHA-1 15.8 s 的
/// CPU 全压在 UI isolate 上，单个文件最多 12 ms，导入全程掉帧。现在一次导入起一个小 worker 池，
/// 每个 worker 用自己的同步读取器（[SrsMediaSource.openReader]）读条目、解开、算哈希，字节经
/// [TransferableTypedData] 零拷贝交回；UI isolate 只剩异步写文件。
///
/// - 寿命：随一次导入（[_importOpened] 的 finally 里 [close]），第一次 [load] 时才起 worker（没媒体的包
///   不起）。worker 用 [spawnOwnedIsolate] 起，起池的 isolate 退出时跟着退出。
/// - 分派：交给在途最少的 worker，各 worker 按收到的顺序逐个处理。
/// - 出错：回信走 `package:fushi_isolate_reply` 的信封——worker 里的异常（包损坏
///   [SrsImportException]、读文件 [FileSystemException]、原生库加载失败……）以**原错误对象**在 [load]
///   的调用方抛出（发不过去时退成保留类型名的 [RemoteError]）；worker 起不来（[IsolateFailure]）或意外
///   退出（[isolateDeath]）时在途请求以那个错误结束，池子作废，之后的 [load] 都报错。
library;

import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:fushi_core/fushi_core.dart' show spawnOwnedIsolate;
import 'package:fushi_isolate_reply/fushi_isolate_reply.dart';

import 'package:fushi_engine/srs/apkg/srs_anki_package.dart';
import 'package:fushi_engine/srs/apkg/srs_media_source.dart';

/// 读好的媒体文件：内容与它的 SHA-1（40 位小写十六进制）。
final class SrsLoadedMedia {
  const SrsLoadedMedia(this.bytes, this.sha1);

  final Uint8List bytes;
  final String sha1;
}

/// 一次导入用的媒体 worker 池。
final class SrsMediaLoader {
  SrsMediaLoader(this.source, this.zstd, {int? workers})
    : workers = workers ?? defaultWorkers;

  /// 默认 worker 数：留两个核给 UI 与原生导入，最多 4 个（实测 4 路时读写已是瓶颈）。
  static int get defaultWorkers =>
      max(1, min(4, Platform.numberOfProcessors - 2));

  final SrsMediaSource source;
  final SrsZstdDecoder zstd;
  final int workers;

  final PendingIsolateReplies<SrsLoadedMedia?> _pending =
      PendingIsolateReplies<SrsLoadedMedia?>(decode: _decodeLoaded);

  /// 请求编号 → 处理它的 worker 下标（回信到了给那个 worker 的在途数减一）。
  final Map<IsolateRequestId, int> _owner = <IsolateRequestId, int>{};

  Future<List<_Worker>>? _pool;
  ReceivePort? _replies;
  Object? _broken;
  bool _closed = false;

  /// 读出条目 [entry]（媒体名 [name] 只用于报错信息）并解开、算哈希；来源里没有这个条目返回 null。
  Future<SrsLoadedMedia?> load(String name, String entry) async {
    if (_closed) throw StateError('SrsMediaLoader is closed');
    final List<_Worker> pool = await (_pool ??= _start());
    final Object? broken = _broken;
    if (broken != null) throw StateError('media worker failed: $broken');
    _Worker w = pool.first;
    for (final _Worker c in pool) {
      if (c.inFlight < w.inFlight) w = c;
    }
    final ({IsolateRequestId id, Future<SrsLoadedMedia?> result}) request =
        _pending.open();
    _owner[request.id] = w.index;
    w.inFlight++;
    w.port.send(_MediaRequest(request.id, name, entry));
    return request.result;
  }

  static SrsLoadedMedia? _decodeLoaded(Object? value) => switch (value) {
    null => null,
    _MediaPayload(:final TransferableTypedData data, :final String sha1) =>
      SrsLoadedMedia(data.materialize().asUint8List(), sha1),
    _ => throw StateError('unexpected media reply: ${value.runtimeType}'),
  };

  Future<List<_Worker>> _start() async {
    final ReceivePort replies = ReceivePort('srs-media-replies');
    _replies = replies;
    final List<Completer<SendPort>> ready = <Completer<SendPort>>[
      for (int i = 0; i < workers; i++) Completer<SendPort>(),
    ];
    // 握手失败时由 [_workerGone] 报错；还没 await 到的那几个不能成为未处理的错误。
    for (final Completer<SendPort> r in ready) {
      r.future.ignore();
    }
    final List<SendPort?> ports = List<SendPort?>.filled(workers, null);
    final List<_Worker> pool = <_Worker>[];
    replies.listen((Object? msg) {
      switch (msg) {
        case _WorkerReady(:final int index, :final SendPort port):
          ports[index] = port;
          ready[index].complete(port);
        case IsolateReply():
          _reply(msg, pool);
        case IsolateFailure():
          // worker 起不来（开不了包的读取器）：原错误对象。
          final (Object error, StackTrace stack) = msg.failure;
          _workerGone(error, stack, ready);
        default:
          // onExit 的 null / onError 的 [错误, 栈]：有 worker 退出了。
          final RemoteError death = isolateDeath(msg, 'srs media worker');
          _workerGone(death, death.stackTrace, ready);
      }
    });
    try {
      for (int i = 0; i < workers; i++) {
        await spawnOwnedIsolate<_WorkerBoot>(
          _mediaWorkerMain,
          _WorkerBoot(i, replies.sendPort, source, zstd),
          debugName: 'srs-media-$i',
          onExit: replies.sendPort,
          onError: replies.sendPort,
        );
      }
      for (int i = 0; i < workers; i++) {
        pool.add(_Worker(i, await ready[i].future));
      }
    } catch (_) {
      // 起到一半失败：已握手的发关闭消息，没握手的随起池的 isolate 退出。
      _closed = true;
      for (final SendPort? port in ports) {
        port?.send(null);
      }
      replies.close();
      rethrow;
    }
    return pool;
  }

  void _reply(IsolateReply msg, List<_Worker> pool) {
    final int? owner = _owner.remove(msg.id);
    if (owner != null && owner < pool.length) pool[owner].inFlight--;
    _pending.deliver(msg);
  }

  /// 有 worker 起不来或退出了（[error] 是 [IsolateFailure] 带回的原错误，或 [isolateDeath] 的
  /// [RemoteError]）：正常关闭（[close] 之后）不管；意外时池子作废，握手中与在途的请求都以它结束
  /// （分不出是哪个 worker 的，一律按池子坏了处理）。
  void _workerGone(
    Object error,
    StackTrace stack,
    List<Completer<SendPort>> ready,
  ) {
    if (_closed) return;
    _broken ??= error;
    for (final Completer<SendPort> r in ready) {
      if (!r.isCompleted) r.completeError(error, stack);
    }
    _owner.clear();
    _pending.failAll(error, stack);
  }

  /// 关掉 worker（各自处理完手上的一个文件后退出）。还在途的请求不再有结果。
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    final Future<List<_Worker>>? pool = _pool;
    if (pool != null) {
      try {
        for (final _Worker w in await pool) {
          w.port.send(null);
        }
      } on Object {
        // 起池失败：_start 已收尾。
      }
    }
    _replies?.close();
  }
}

final class _Worker {
  _Worker(this.index, this.port);

  final int index;
  final SendPort port;
  int inFlight = 0;
}

// ------------------------------------------------------------------ 消息

final class _WorkerBoot {
  const _WorkerBoot(this.index, this.replies, this.source, this.zstd);

  final int index;
  final SendPort replies;
  final SrsMediaSource source;
  final SrsZstdDecoder zstd;
}

final class _WorkerReady {
  const _WorkerReady(this.index, this.port);

  final int index;
  final SendPort port;
}

final class _MediaRequest {
  const _MediaRequest(this.id, this.name, this.entry);

  final IsolateRequestId id;
  final String name;
  final String entry;
}

/// 成功回信的内容（条目不存在时回信的值是 null）。
final class _MediaPayload {
  const _MediaPayload(this.data, this.sha1);

  final TransferableTypedData data;
  final String sha1;
}

// ------------------------------------------------------------------ worker

void _mediaWorkerMain(_WorkerBoot boot) {
  final SrsMediaReader reader;
  try {
    reader = boot.source.openReader();
  } catch (error, stack) {
    // 不属于任何一条请求的失败：整个 worker 起不来，原错误对象交回起池的一方。
    IsolateFailure.send(boot.replies, error, stack);
    return;
  }
  final RawReceivePort requests = RawReceivePort();
  requests.handler = (Object? msg) {
    if (msg is! _MediaRequest) {
      reader.close();
      requests.close();
      return;
    }
    try {
      IsolateReply.sendValue(
        boot.replies,
        msg.id,
        _handle(msg, reader, boot.zstd),
      );
    } catch (error, stack) {
      // 失败以原错误对象回到 [SrsMediaLoader.load] 的调用方；发不过去时信封退成 RemoteError。
      IsolateReply.sendError(boot.replies, msg.id, error, stack);
    }
  };
  boot.replies.send(_WorkerReady(boot.index, requests.sendPort));
}

/// 读出、解开、算哈希；来源里没有这个条目返回 null。
_MediaPayload? _handle(
  _MediaRequest req,
  SrsMediaReader reader,
  SrsZstdDecoder zstd,
) {
  final Uint8List? raw = reader.readSync(req.entry);
  if (raw == null) return null;
  final Uint8List bytes = srsDecodeMediaEntry(req.name, raw, zstd);
  return _MediaPayload(
    TransferableTypedData.fromList(<TypedData>[bytes]),
    sha1.convert(bytes).toString(),
  );
}
