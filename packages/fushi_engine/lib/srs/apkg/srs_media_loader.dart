/// 导入时媒体文件的读取、解压、zstd、SHA-1 放在后台 worker 里做（BUG-5752）。
///
/// 以前导入流程（跑在 UI isolate）每个媒体文件 `await` 读出压缩数据后，在 UI isolate 上同步 inflate，
/// 再由媒体库同步算 SHA-1 定存储名。实测 14.5 万个媒体（2.4 GB）：inflate 10.5 s + SHA-1 15.8 s 的
/// CPU 全压在 UI isolate 上，单个文件最多 12 ms，导入全程掉帧。现在一次导入起一个小 worker 池，
/// 每个 worker 用自己的同步读取器（[SrsMediaSource.openReader]）读条目、解开、算哈希，字节经
/// [TransferableTypedData] 零拷贝交回；UI isolate 只剩异步写文件。
///
/// - 寿命：随一次导入（[_importOpened] 的 finally 里 [close]），第一次 [load] 时才起 worker（没媒体的包
///   不起）。worker 监听起池 isolate 的退出，随所有者收尾。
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
    : workers = workers ?? defaultWorkers {
    if (this.workers < 1) throw ArgumentError.value(this.workers, 'workers');
  }

  /// 默认 worker 数：留两个核给 UI 与原生导入，最多 4 个（实测 4 路时读写已是瓶颈）。
  static int get defaultWorkers =>
      max(1, min(4, Platform.numberOfProcessors - 2));

  final SrsMediaSource source;
  final SrsZstdDecoder zstd;
  final int workers;

  Future<void>? _started;
  final List<_Worker> _workers = <_Worker>[];
  StateError? _broken;
  int _activeLoads = 0;
  Completer<void>? _drained;
  Future<void>? _closing;

  /// 读出条目并解压、算哈希；条目缺失时返回 null。
  Future<SrsLoadedMedia?> load(String name, String entry) async {
    if (_closing != null) throw StateError('SrsMediaLoader is closed');
    _activeLoads++;
    try {
      await (_started ??= _start());
      final StateError? failure = _broken;
      if (failure != null) throw failure;
      _Worker selected = _workers.first;
      for (final _Worker worker in _workers) {
        if (worker.pendingCount < selected.pendingCount) selected = worker;
      }
      return await selected.load(name, entry);
    } finally {
      if (--_activeLoads == 0) _drained?.complete();
    }
  }

  Future<void> _start() async {
    try {
      for (int i = 0; i < workers; i++) {
        final StateError? failure = _broken;
        if (failure != null) throw failure;
        final _Worker worker = _Worker(_workerFailed);
        _workers.add(worker);
        await worker.start(i, source, zstd);
      }
    } catch (_) {
      await _stopWorkers();
      rethrow;
    }
  }

  void _workerFailed(StateError error) {
    _broken ??= error;
    for (final _Worker worker in _workers) {
      worker.failPending(error);
    }
  }

  Future<void> _stopWorkers() =>
      Future.wait<void>(_workers.map((_Worker w) => w.stop()));

  /// 已接收的读取（含正在握手的）先完成；所有 worker 释放句柄并退出后才返回。
  Future<void> close() => _closing ??= _drainAndStop();

  Future<void> _drainAndStop() async {
    if (_activeLoads != 0) {
      _drained = Completer<void>();
      await _drained!.future;
    }
    await _stopWorkers();
  }
}

final class _Worker {
  _Worker(this._onFailure);

  final void Function(StateError) _onFailure;
  final Completer<SendPort> _ready = Completer<SendPort>();
  final Completer<void> _exited = Completer<void>();
  final Map<int, Completer<SrsLoadedMedia?>> _pending =
      <int, Completer<SrsLoadedMedia?>>{};
  SendPort? _requests;
  bool _stopping = false;
  int _nextId = 0;

  int get pendingCount => _pending.length;

  Future<void> start(
    int index,
    SrsMediaSource source,
    SrsZstdDecoder zstd,
  ) async {
    // 每个 worker 的回复、错误和退出走同一端口；这样退出前发来的结果先交付。
    final ReceivePort events = ReceivePort('srs-media-$index');
    _ready.future.ignore();
    events.listen((Object? msg) {
      switch (msg) {
        case SendPort():
          _requests = msg;
          _ready.complete(msg);
        case _MediaReply():
          _reply(msg);
        case null:
          if (!_stopping) _fail('exited unexpectedly');
          events.close();
          _exited.complete();
        default:
          _fail('failed: $msg');
      }
    });
    try {
      await Isolate.spawn<_WorkerBoot>(
        _mediaWorkerMain,
        _WorkerBoot(Isolate.current, events.sendPort, source, zstd),
        debugName: 'srs-media-$index',
        onExit: events.sendPort,
        onError: events.sendPort,
      );
    } catch (_) {
      // spawn 自身失败时没有 isolate 会发退出通知。
      events.close();
      _exited.complete();
      rethrow;
    }
    await _ready.future;
  }

  Future<SrsLoadedMedia?> load(String name, String entry) {
    final int id = _nextId++;
    final Completer<SrsLoadedMedia?> done = Completer<SrsLoadedMedia?>();
    _pending[id] = done;
    _requests!.send(_MediaRequest(id, name, entry));
    return done.future;
  }

  void _reply(_MediaReply msg) {
    final Completer<SrsLoadedMedia?>? done = _pending.remove(msg.id);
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

  void _fail(String reason) {
    final StateError error = StateError('media worker $reason');
    if (!_ready.isCompleted) _ready.completeError(error);
    _onFailure(error);
  }

  void failPending(StateError error) {
    for (final Completer<SrsLoadedMedia?> done in _pending.values) {
      done.completeError(error);
    }
    _pending.clear();
  }

  Future<void> stop() {
    if (!_stopping) {
      _stopping = true;
      _requests?.send(null);
    }
    return _exited.future;
  }
}

// ------------------------------------------------------------------ 消息

final class _WorkerBoot {
  const _WorkerBoot(this.owner, this.replies, this.source, this.zstd);

  final Isolate owner;
  final SendPort replies;
  final SrsMediaSource source;
  final SrsZstdDecoder zstd;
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
  // 注册在启动握手之前，导入所在 isolate 提前退出也会释放文件句柄。
  final RawReceivePort ownerGone = RawReceivePort()..keepIsolateAlive = false;
  boot.owner.addOnExitListener(ownerGone.sendPort);
  final SrsMediaReader reader = boot.source.openReader();
  final RawReceivePort requests = RawReceivePort();
  void close() {
    try {
      reader.close();
    } finally {
      requests.close();
      boot.owner.removeOnExitListener(ownerGone.sendPort);
      ownerGone.close();
    }
  }

  ownerGone.handler = (Object? _) => close();
  requests.handler = (Object? msg) {
    if (msg is! _MediaRequest) {
      close();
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
  boot.replies.send(requests.sendPort);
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
