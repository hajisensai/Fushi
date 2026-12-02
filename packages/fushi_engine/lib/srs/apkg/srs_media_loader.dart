/// 导入时媒体文件的读取、解压、zstd、SHA-1 放在后台 worker 里做（BUG-5752）。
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
/// - 出错：worker 里的异常（包损坏 [SrsImportException]、读文件 [FileSystemException]……）原样在
///   [load] 的调用方抛出；worker 意外退出时它在途的请求报 [StateError]，池子作废，之后的 [load] 都报错。
library;

import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:fushi_core/fushi_core.dart' show spawnOwnedIsolate;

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

  final Map<int, Completer<SrsLoadedMedia?>> _pending =
      <int, Completer<SrsLoadedMedia?>>{};

  /// 请求 id → 处理它的 worker 下标（worker 意外退出时找出它在途的请求）。
  final Map<int, int> _owner = <int, int>{};
  int _nextId = 0;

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
    final int id = _nextId++;
    final Completer<SrsLoadedMedia?> done = Completer<SrsLoadedMedia?>();
    _pending[id] = done;
    _owner[id] = w.index;
    w.inFlight++;
    w.port.send(_MediaRequest(id, name, entry));
    return done.future;
  }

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
        case _MediaReply():
          _reply(msg, pool);
        default:
          // onExit 的 null / onError 的 [错误, 栈]：有 worker 退出了。
          _workerGone(msg, ready);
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

  void _reply(_MediaReply msg, List<_Worker> pool) {
    final Completer<SrsLoadedMedia?>? done = _pending.remove(msg.id);
    final int? owner = _owner.remove(msg.id);
    if (owner != null && owner < pool.length) pool[owner].inFlight--;
    if (done == null) return;
    switch (msg) {
      case _MediaLoaded(:final TransferableTypedData data, :final String sha1):
        done.complete(SrsLoadedMedia(data.materialize().asUint8List(), sha1));
      case _MediaMissing():
        done.complete(null);
      case _MediaFailed(:final Object error, :final String stack):
        done.completeError(error, StackTrace.fromString(stack));
    }
  }

  /// 有 worker 退出（[why] 是 onExit 的 null 或 onError 的 [错误, 栈]）：正常关闭（[close] 之后）
  /// 不管；意外退出时池子作废，所有在途请求报错（分不出是哪个 worker，一律按池子坏了处理）。
  void _workerGone(Object? why, List<Completer<SendPort>> ready) {
    if (_closed) return;
    final StateError err = StateError(
      'media worker exited unexpectedly${why == null ? '' : ': $why'}',
    );
    _broken ??= err;
    for (final Completer<SendPort> r in ready) {
      if (!r.isCompleted) r.completeError(err);
    }
    _owner.clear();
    final List<Completer<SrsLoadedMedia?>> pending = _pending.values.toList();
    _pending.clear();
    for (final Completer<SrsLoadedMedia?> c in pending) {
      c.completeError(err);
    }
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

  final int id;
  final String name;
  final String entry;
}

sealed class _MediaReply {
  const _MediaReply(this.id);

  final int id;
}

final class _MediaLoaded extends _MediaReply {
  const _MediaLoaded(super.id, this.data, this.sha1);

  final TransferableTypedData data;
  final String sha1;
}

final class _MediaMissing extends _MediaReply {
  const _MediaMissing(super.id);
}

final class _MediaFailed extends _MediaReply {
  const _MediaFailed(super.id, this.error, this.stack);

  final Object error;
  final String stack;
}

// ------------------------------------------------------------------ worker

void _mediaWorkerMain(_WorkerBoot boot) {
  final SrsMediaReader reader = boot.source.openReader();
  final RawReceivePort requests = RawReceivePort();
  requests.handler = (Object? msg) {
    if (msg is! _MediaRequest) {
      reader.close();
      requests.close();
      return;
    }
    final _MediaReply reply = _handle(msg, reader, boot.zstd);
    try {
      boot.replies.send(reply);
    } on ArgumentError {
      // 异常对象带着不可发送的东西：退成文字。
      final _MediaFailed f = reply as _MediaFailed;
      boot.replies.send(_MediaFailed(f.id, '${f.error}', f.stack));
    }
  };
  boot.replies.send(_WorkerReady(boot.index, requests.sendPort));
}

_MediaReply _handle(
  _MediaRequest req,
  SrsMediaReader reader,
  SrsZstdDecoder zstd,
) {
  try {
    final Uint8List? raw = reader.readSync(req.entry);
    if (raw == null) return _MediaMissing(req.id);
    final Uint8List bytes = srsDecodeMediaEntry(req.name, raw, zstd);
    return _MediaLoaded(
      req.id,
      TransferableTypedData.fromList(<TypedData>[bytes]),
      sha1.convert(bytes).toString(),
    );
  } on Object catch (e, st) {
    return _MediaFailed(req.id, e, st.toString());
  }
}
