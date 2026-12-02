/// 入库后增强队列的消费者（设计 `docs/specs/2026-12-01-batch3-single-migration.md` §3.4）。
///
/// 宿主各起一个（app 在服务装配处、按库会话起停，不挂页面；服务端在 runtime 起），串行
/// 认领 `library_enrichment_jobs` 里自己有 [EnrichmentHandler] 的作业：
///
/// - [start]：把上一个进程留下的 `running` 复位成 `pending`，各 handler 对账一次（[EnrichmentHandler.plan]：
///   该有作业却没有的单元入列），复查 `failed` 作业的签名（文件变了就放回 `pending`），然后
///   开始认领；之后作业表一有写入就醒来，handler 的 [EnrichmentHandler.planTriggers] 一发信号就再对账。
/// - 每一步（对账、认领并做一条作业）都登记成库上的后台工作：关库 / 换库时被取消，worker
///   随之停下，没做完的作业留在 `running`，下次起动复位。
/// - 一次只做一条：增强多是 ffmpeg / 读大文件，并发只会互相抢 IO、抢播放。
library;

import 'dart:async';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_log.dart';

import 'enrichment_handler.dart';
import 'enrichment_job.dart';
import 'library_enrichment_queue.dart';

/// 一条作业的结局通知（UI 据此刷新，如视频书架在封面落盘后重列）。
final class EnrichmentCompletion {
  /// 见字段。
  const EnrichmentCompletion(this.job, this.outcome);

  /// 做的是哪条作业。
  final EnrichmentJob job;

  /// 结局。
  final EnrichmentOutcome outcome;
}

/// 见库文档。
final class LibraryEnrichmentWorker {
  /// [workerId] 写进作业的 `claimed_by`（诊断用）。
  LibraryEnrichmentWorker(
    this._db, {
    required List<EnrichmentHandler> handlers,
    required this.workerId,
    LibraryEnrichmentQueue? queue,
  }) : _queue = queue ?? LibraryEnrichmentQueue(_db),
       _handlers = <(EnrichmentUnitType, EnrichmentJobKind), EnrichmentHandler>{
         for (final EnrichmentHandler handler in handlers)
           (handler.unitType, handler.kind): handler,
       } {
    assert(
      _handlers.length == handlers.length,
      'two handlers registered for the same unit type × job kind',
    );
  }

  final FushiDatabase _db;
  final LibraryEnrichmentQueue _queue;
  final Map<(EnrichmentUnitType, EnrichmentJobKind), EnrichmentHandler>
  _handlers;

  /// 本 worker 的标识。
  final String workerId;

  /// 本 worker 用的队列读写口（宿主的「重新获取」入口经它放回失败作业）。
  LibraryEnrichmentQueue get queue => _queue;

  final StreamController<EnrichmentCompletion> _completions =
      StreamController<EnrichmentCompletion>.broadcast(sync: true);

  /// 每条作业结束（做完 / 失败）时发一次。
  Stream<EnrichmentCompletion> get completions => _completions.stream;

  final List<StreamSubscription<void>> _subscriptions =
      <StreamSubscription<void>>[];

  /// 等对账的 handler（起动时全体；之后按 [EnrichmentHandler.planTriggers]）。
  final Set<EnrichmentHandler> _planRequested = <EnrichmentHandler>{};

  /// 上一条作业 [EnrichmentOutcome.blocked] 的 handler：不再认领它的作业，直到它发
  /// [EnrichmentHandler.unblocked]。
  final Set<EnrichmentHandler> _parked = <EnrichmentHandler>{};

  bool _started = false;
  bool _stopped = false;
  bool _dirty = false;

  /// 起动后第一轮先把上一个进程留下的 `running` 复位。
  bool _resetPending = false;
  Future<void>? _loop;
  Completer<void>? _idle;

  /// 起动（幂等）。
  void start() {
    if (_started || _stopped) return;
    _started = true;
    _planRequested.addAll(_handlers.values);
    _resetPending = true;
    _subscriptions.add(_queue.watchChanged().listen((_) => _wake()));
    for (final EnrichmentHandler handler in _handlers.values) {
      _subscriptions
        ..add(
          handler.planTriggers().listen((_) {
            _planRequested.add(handler);
            _wake();
          }),
        )
        ..add(
          handler.unblocked().listen((_) {
            if (_parked.remove(handler)) _wake();
          }),
        );
    }
    _wake();
  }

  /// 停下：不再认领新作业、不再对账。幂等。
  ///
  /// 不等在做的那一步：它是登记过的库后台工作，关库（[FushiDatabase.close]）会取消它
  /// （抽帧子进程随之被杀）并等它退出；没做完的作业留在 `running`，下次起动复位。
  Future<void> stop() async {
    _stopped = true;
    final List<StreamSubscription<void>> subs =
        List<StreamSubscription<void>>.of(_subscriptions);
    _subscriptions.clear();
    for (final StreamSubscription<void> sub in subs) {
      await sub.cancel();
    }
    _completeIdle();
    if (!_completions.isClosed) await _completions.close();
  }

  /// 用户显式「重新获取」：把 `failed` 放回 `pending`（可按单元类型 / 种类收窄），worker 随
  /// 作业表写入醒来。返回放回的条数。
  Future<int> retryFailed({
    EnrichmentUnitType? unitType,
    EnrichmentJobKind? kind,
  }) => _db.runBackgroundWork<int>(
    'libraryEnrichment.retryFailed',
    (_) => _queue.retryFailed(unitType: unitType, kind: kind),
  );

  /// 先让各 handler 再对账一次，再等到本 worker 能做的作业都做完（或都被挡住 / worker 已停）。
  /// 一次性命令（服务端 `scan`）退出前用它把本轮入列的增强做完——对账是显式要的，不等
  /// 库写入通知异步送达。
  Future<void> drain() async {
    if (!_started) return;
    _planRequested.addAll(_handlers.values);
    _wake();
    while (!_stopped) {
      final Future<void>? loop = _loop;
      if (loop != null) {
        await (_idle ??= Completer<void>()).future;
        continue;
      }
      final Set<(EnrichmentUnitType, EnrichmentJobKind)> active = _activeKeys();
      if (active.isEmpty) return;
      final int outstanding = await _db.runBackgroundWork<int>(
        'libraryEnrichment.drain',
        (_) => _queue.outstandingCount(handled: active),
      );
      if (outstanding == 0 && _planRequested.isEmpty) return;
      _wake();
    }
  }

  Set<(EnrichmentUnitType, EnrichmentJobKind)> _activeKeys() =>
      <(EnrichmentUnitType, EnrichmentJobKind)>{
        for (final MapEntry<
              (EnrichmentUnitType, EnrichmentJobKind),
              EnrichmentHandler
            >
            entry
            in _handlers.entries)
          if (!_parked.contains(entry.value)) entry.key,
      };

  void _wake() {
    if (_stopped || !_started) return;
    _dirty = true;
    _loop ??= _run().whenComplete(() {
      _loop = null;
      _completeIdle();
    });
  }

  void _completeIdle() {
    final Completer<void>? idle = _idle;
    _idle = null;
    if (idle != null && !idle.isCompleted) idle.complete();
  }

  Future<void> _run() async {
    try {
      while (_dirty && !_stopped) {
        _dirty = false;
        if (_resetPending) {
          _resetPending = false;
          await _db.runBackgroundWork<int>(
            'libraryEnrichment.resetRunning',
            (_) => _queue.resetRunning(),
          );
        }
        while (_planRequested.isNotEmpty && !_stopped) {
          final EnrichmentHandler handler = _planRequested.first;
          _planRequested.remove(handler);
          await _plan(handler);
        }
        while (!_stopped && await _processOne()) {}
      }
    } on DatabaseWorkCancelledException {
      // 关库 / 换库：本代的 worker 到此为止（下一代由宿主重建）。
      _stopped = true;
    }
  }

  Future<void> _plan(EnrichmentHandler handler) => _db.runBackgroundWork<void>(
    'libraryEnrichment.plan',
    (DatabaseWorkToken token) async {
      try {
        await handler.plan(_queue);
        await _recheckFailed(handler, token);
      } on DatabaseWorkCancelledException {
        rethrow;
      } on Exception catch (error, stack) {
        engineLog.log(
          'LibraryEnrichmentWorker.plan(${handler.unitType.dbValue}/'
          '${handler.kind.dbValue})',
          error,
          stack,
        );
      }
    },
  );

  /// 复查 `failed` 作业：签名变了（文件被换、下载补完）就放回 `pending`。
  Future<void> _recheckFailed(
    EnrichmentHandler handler,
    DatabaseWorkToken token,
  ) async {
    final List<EnrichmentJob> failed = await _queue.failedJobs(
      unitType: handler.unitType,
      kind: handler.kind,
    );
    for (final EnrichmentJob job in failed) {
      token.throwIfCancelled();
      final String? now = await handler.signatureOf(job.unit);
      if (now == null || now == job.inputSignature) continue;
      await _queue.enqueue(job.unit, job.kind, inputSignature: now);
    }
  }

  /// 认领并做一条作业；没有可做的返回 false。
  Future<bool> _processOne() {
    final Set<(EnrichmentUnitType, EnrichmentJobKind)> active = _activeKeys();
    if (active.isEmpty) return Future<bool>.value(false);
    return _db.runBackgroundWork<bool>('libraryEnrichment.job', (
      DatabaseWorkToken token,
    ) async {
      final EnrichmentJob? job = await _queue.claimNext(workerId, active);
      if (job == null) return false;
      final EnrichmentHandler handler = _handlers[(job.unit.type, job.kind)]!;
      EnrichmentOutcome outcome;
      try {
        outcome = await handler.run(job, token);
      } on DatabaseWorkCancelledException {
        rethrow;
      } on Exception catch (error, stack) {
        engineLog.log('LibraryEnrichmentWorker.run($job)', error, stack);
        outcome = EnrichmentOutcome.failed(
          '$error',
          signature: await handler.signatureOf(job.unit),
        );
      }
      switch (outcome) {
        case EnrichmentDone():
          await _queue.complete(job);
        case EnrichmentFailed(:final String reason, :final String? signature):
          await _queue.fail(job, error: reason, signature: signature);
        case EnrichmentBlocked():
          _parked.add(handler);
          await _queue.release(job);
          return true;
      }
      if (!_completions.isClosed) {
        _completions.add(EnrichmentCompletion(job, outcome));
      }
      return true;
    });
  }
}
