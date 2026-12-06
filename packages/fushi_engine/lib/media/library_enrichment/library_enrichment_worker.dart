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

import 'package:fushi_engine/media/library_enrichment/enrichment_handler.dart';
import 'package:fushi_engine/media/library_enrichment/enrichment_job.dart';
import 'package:fushi_engine/media/library_enrichment/library_enrichment_queue.dart';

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

  /// 先让各 handler 再对账一次，再等到本 worker 能认领的作业都做完（或都被挡住 / worker 已停）。
  /// 一次性命令（服务端 `scan`）退出前用它把本轮入列的增强做完——对账是显式要的，不等
  /// 库写入通知异步送达。
  ///
  /// 终止条件只数本 worker 此刻还能认领的 `pending`（[LibraryEnrichmentQueue.pendingCount]）：
  /// `running` 要么是本 worker 正在做的那一条（循环空闲时不可能有），要么是别的进程的认领，
  /// 数进去只会让 drain 空转等一条自己永远认领不到的作业。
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
      final int claimable = await _db.runBackgroundWork<int>(
        'libraryEnrichment.drain',
        (_) => _queue.pendingCount(handled: active),
      );
      if (claimable == 0 && _planRequested.isEmpty) return;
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
    } catch (error, stack) {
      // 走到这里的只有两类：handler 的编程错误（[_processOne] 已先把那条作业落成 `failed`），
      // 或作业表本身写不进去（结局落不了库，见 [_settle]）。两者都不是「这一条作业」的
      // 问题，接着认领只会每条都撞一次：上报成致命错误、本代 worker 停下（[drain] 随之
      // 返回）；没落成终态的认领留在 `running`，下次起动复位。循环的 future 不带错误
      // 结束，没有无人接的异步错误。
      engineLog.logFatal('LibraryEnrichmentWorker($workerId)', error, stack);
      _stopped = true;
      unawaited(stop());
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
  ///
  /// 作业的结局在这里一处闭合：认领之后，除取消（关库，留 `running` 待下次起动复位）外，
  /// handler 的任何抛出都先把这一行落成 `failed`（[_runClaimed]），再把编程错误上抛给
  /// [_run]；结局写库失败时尽力放回 `pending` 再上抛（[_settle]）。不会有一条作业停在
  /// `running` 而本 worker 还在跑。
  Future<bool> _processOne() {
    final Set<(EnrichmentUnitType, EnrichmentJobKind)> active = _activeKeys();
    if (active.isEmpty) return Future<bool>.value(false);
    return _db.runBackgroundWork<bool>('libraryEnrichment.job', (
      DatabaseWorkToken token,
    ) async {
      final EnrichmentJob? job = await _queue.claimNext(workerId, active);
      if (job == null) return false;
      final EnrichmentHandler handler = _handlers[(job.unit.type, job.kind)]!;
      final _ClaimedRun run = await _runClaimed(handler, job, token);
      await _settle(handler, job, run.outcome);
      final (Object, StackTrace)? fault = run.fault;
      if (fault != null) Error.throwWithStackTrace(fault.$1, fault.$2);
      if (run.outcome is! EnrichmentBlocked && !_completions.isClosed) {
        _completions.add(EnrichmentCompletion(job, run.outcome));
      }
      return true;
    });
  }

  /// 跑 handler；抛出一律折成 [EnrichmentOutcome.failed]（取消除外）。编程错误（非
  /// [Exception]）另记在 [_ClaimedRun.fault]，等这一行落成终态后再上抛。
  Future<_ClaimedRun> _runClaimed(
    EnrichmentHandler handler,
    EnrichmentJob job,
    DatabaseWorkToken token,
  ) async {
    try {
      return _ClaimedRun(await handler.run(job, token));
    } on DatabaseWorkCancelledException {
      rethrow;
    } catch (error, stack) {
      (Object, StackTrace)? fault = error is Exception ? null : (error, stack);
      if (fault == null) {
        engineLog.log('LibraryEnrichmentWorker.run($job)', error, stack);
      }
      // 失败记账用的签名。读签名本身也碰库 / 文件（库忙、盘掉线时同样会抛）：拿不到就
      // 记 null——[_recheckFailed] 下一次拿到签名时与 null 不同，作业自动回到 `pending`
      // 再试一次；那次 handler 若照样失败，就带着真签名停在 `failed`。
      String? signature;
      try {
        signature = await handler.signatureOf(job.unit);
      } on DatabaseWorkCancelledException {
        rethrow;
      } catch (signatureError, signatureStack) {
        if (signatureError is Exception) {
          engineLog.log(
            'LibraryEnrichmentWorker.signatureOf($job)',
            signatureError,
            signatureStack,
          );
        } else {
          fault ??= (signatureError, signatureStack);
        }
      }
      return _ClaimedRun(
        EnrichmentOutcome.failed('$error', signature: signature),
        fault: fault,
      );
    }
  }

  /// 把结局写进作业表。写不进去（作业表本身坏了）时尽力把这条认领放回 `pending`，
  /// 然后把原错误上抛给 [_run]（本代 worker 停下）。
  Future<void> _settle(
    EnrichmentHandler handler,
    EnrichmentJob job,
    EnrichmentOutcome outcome,
  ) async {
    try {
      switch (outcome) {
        case EnrichmentDone():
          await _queue.complete(job);
        case EnrichmentFailed(:final String reason, :final String? signature):
          await _queue.fail(job, error: reason, signature: signature);
        case EnrichmentBlocked():
          _parked.add(handler);
          await _queue.release(job);
      }
    } on DatabaseWorkCancelledException {
      rethrow;
    } catch (error) {
      try {
        await _queue.release(job);
      } on DatabaseWorkCancelledException {
        rethrow;
      } catch (releaseError, releaseStack) {
        engineLog.log(
          'LibraryEnrichmentWorker.release($job)',
          releaseError,
          releaseStack,
        );
      }
      rethrow;
    }
  }
}

/// 一次认领的执行结果：结局，以及（handler 抛了编程错误时）要在落库后上抛的错误。
final class _ClaimedRun {
  const _ClaimedRun(this.outcome, {this.fault});

  final EnrichmentOutcome outcome;
  final (Object, StackTrace)? fault;
}
