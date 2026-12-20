import 'dart:async';
import 'dart:convert';

import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_core/fushi_core.dart'
    show PendingMineRow, PendingMineStatus;
import 'package:fushi_engine/sync/forwarded_mine_payload.dart';

import 'package:fushi/src/anki/delegating_anki_repository.dart';
import 'package:fushi/src/anki/forwarded_mine_codec.dart';
import 'package:fushi/src/anki/mining_destination_choice_anki_repository.dart'
    show asksMiningDestination;
import 'package:fushi/src/anki/pending_mining/pending_mine_store.dart';
import 'package:fushi/src/anki/mining_chain.dart' show MiningChainLicense;
import 'package:fushi/src/utils/misc/error_log_service.dart'
    show mineOutcomeNoticeText;

/// 打开一个 URL（AnkiMobile 的 `anki://x-callback-url/sync`）。
typedef PendingMineUrlOpener = Future<bool> Function(Uri uri);

/// AnkiMobile 同步入口（官方手册 URL Schemes 一节）。
final Uri ankiMobileSyncUri = Uri.parse('anki://x-callback-url/sync');

/// 一次补发的结果。
class PendingFlushReport {
  const PendingFlushReport({
    this.delivered = 0,
    this.failed = 0,
    this.remaining = 0,
    this.unreachable = false,
    this.skipped = false,
    this.awaitingConfirmation = false,
    this.stopOutcome,
    this.failureOutcome,
    this.notice,
  });

  /// 送进 Anki（或 Anki 说已经有了）的张数。
  final int delivered;

  /// 这一轮被 Anki 拒收、停在「失败」的张数。
  final int failed;

  /// 这一轮结束后队列里还剩几张可补发的。
  final int remaining;

  /// 这一轮因后端不可达而提前停下。
  final bool unreachable;

  /// 这一轮根本没跑（例如 AnkiMobile 上的自动触发）。
  final bool skipped;

  /// 已拉起 AnkiMobile，正等它加完卡回跳确认（那张仍在队列里）。
  final bool awaitingConfirmation;

  /// [unreachable] 时让这一轮停下的那张卡的结果（连不上互联服务端 / 连不上 Anki /
  /// Anki 未配置……）。此前只有一个 bool，界面只能笼统报「连不上 Anki」，用户看不出
  /// 其实是没连上 Fushi 互联服务端。
  final MineOutcome? stopOutcome;

  /// 这一轮第一张被拒收（[failed]）的卡的结果，界面据此说明为什么失败。
  final MineOutcome? failureOutcome;

  /// 这一轮送达的卡随结果带回的提示（[mineOutcomeNoticeText]，如「保存到」被主机退回默认），
  /// 取第一条。补发是批量 / 后台的，没有逐张的结果提示可以挂，调用方必须把它报出来，
  /// 否则用户永远不知道落点变了（BUG-4287）。
  final String? notice;
}

/// [outcome] 带回的提示（[mineOutcomeNoticeText]）；没有时 null。
String? _noticeOf(MineOutcome? outcome) =>
    outcome == null ? null : mineOutcomeNoticeText(outcome);

/// 这次失败是不是「确定没送到」——只有这种才能放心入队、之后原样重发。
///
/// * `connectionRefused`：建连就没成（Anki 没开 / 地址不通）。
/// * `pairedDeviceUnreachable`：互联远端制卡时一个已配对设备都连不上。
/// * `pairedDeviceMiningUnavailable`：连上了主机、但它的制卡端点回 404 / 405（此刻不收卡，例如复习库要升级），
///   请求没被执行。
///
/// 刻意**不**包括：`connectionTimeout`（连上了、请求可能已发出）、
/// `connectionUnknown`（含 AnkiConnect「提交结果未知」与远端兜底异常）——卡可能
/// 已经建好，自动重发会造出重复卡，这类仍按原样报失败给用户。
bool isUndeliveredMineFailure(MineOutcome outcome) =>
    outcome.result == MineResult.error &&
    (outcome.errorCode == AnkiErrorCode.connectionRefused ||
        outcome.errorCode == AnkiErrorCode.pairedDeviceUnreachable ||
        outcome.errorCode == AnkiErrorCode.pairedDeviceMiningUnavailable);

/// 待发制卡队列的仓库层接线：包在制卡链路最外层。
///
/// * 批量模式（[AnkiSettings.batchMiningEnabled]）：制卡一律冻结进队列，返回
///   [MineOutcome.queued]。
/// * 否则照常交给 [inner]；若结果是「确定没送到」（[isUndeliveredMineFailure]）
///   且用户打开了 [AnkiSettings.queueUndeliveredMinesEnabled]（默认关），把这张卡
///   冻结进队列，返回 [MineOutcome.queued] 而不是让它丢掉；开关关着就原样报失败。
/// * 一次直接制卡成功说明后端此刻可达，顺手触发一轮自动补发。
///
/// 冻结必须在 [mineEntry] 返回前完成：调用方在它返回后就清理临时封面 / 句子音频。
///
/// 补发 [flush] 用 [inner] 重放——那条链路里还有自动重排等装饰器，补发进去的卡与
/// 直接制的卡待遇一致。
class PendingMiningAnkiRepository extends DelegatingAnkiRepository {
  PendingMiningAnkiRepository({
    // 只能经 `buildMiningChain` 构造（[MiningChainLicense]）。
    required MiningChainLicense license,
    required super.inner,
    required PendingMineStore store,
    ForwardedMinePayloadBuilder? payloadBuilder,
    PendingMineUrlOpener? openUrl,
  }) : _store = store,
       _payloadBuilder = payloadBuilder ?? ForwardedMinePayloadBuilder(),
       _openUrl = openUrl;

  final PendingMineStore _store;
  final ForwardedMinePayloadBuilder _payloadBuilder;
  final PendingMineUrlOpener? _openUrl;

  PendingMineStore get store => _store;

  /// 进程内的补发串行锁。provider 重建会换掉仓库实例，锁必须跨实例——否则回前台
  /// 的自动补发与用户点的「全部发送」各读一遍同一批行，同一张卡会被送两次。
  static Future<void> _tail = Future<void>.value();

  /// 测试用：复位跨实例的静态状态。
  static void debugReset() {
    _tail = Future<void>.value();
  }

  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    final AnkiSettings settings = await inner.loadSettings();
    if (settings.batchMiningEnabled) {
      return _enqueueOr(
        rawPayloadJson: rawPayloadJson,
        context: context,
        fallback: null,
      );
    }
    final MineOutcome outcome = await inner.mineEntry(
      rawPayloadJson: rawPayloadJson,
      context: context,
    );
    if (settings.queueUndeliveredMinesEnabled &&
        isUndeliveredMineFailure(outcome)) {
      return _enqueueOr(
        rawPayloadJson: rawPayloadJson,
        context: context,
        fallback: outcome,
      );
    }
    if (outcome.result == MineResult.success && !inner.switchesAppPerNote) {
      // 后台补发失败只影响那几张待发卡（它们留在队列里），不能冒泡成未处理异常。
      unawaited(_flushQueue().then((_) {}, onError: (Object _) {}));
    }
    return outcome;
  }

  /// 这台设备的制卡去向还没定（去向选择层问不了用户 / 用户关掉了选择，拍板台 pr5205b）：
  /// 把卡冻结成「待定去向」（[PendingMineStatus.awaitingDestination]）而不是丢掉，返回
  /// [MineOutcome.queued]（[notice] 说明它在等什么）。冻结本身失败时报 [unsaved]。
  ///
  /// 这种卡不补发、不上传给落地设备；去向定了以后 [flush] 先放行它们。
  Future<MineOutcome> holdAwaitingDestination({
    required String rawPayloadJson,
    required AnkiMiningContext context,
    required MineOutcome unsaved,
    String? notice,
  }) => _enqueueOr(
    rawPayloadJson: rawPayloadJson,
    context: context,
    fallback: unsaved,
    awaitingDestination: true,
    notice: notice,
  );

  /// 冻结进队列。冻结本身失败（磁盘满、数据库关闭）时：有 [fallback] 就原样报
  /// 那个失败，没有（批量模式）就报一个说明原因的失败——绝不假装入队成功。
  Future<MineOutcome> _enqueueOr({
    required String rawPayloadJson,
    required AnkiMiningContext context,
    required MineOutcome? fallback,
    bool awaitingDestination = false,
    String? notice,
  }) async {
    try {
      final ForwardedMinePayload payload = await _payloadBuilder.build(
        rawPayloadJson: rawPayloadJson,
        context: context,
      );
      final (String expression, String reading) = _displayKey(
        rawPayloadJson,
        context,
      );
      await _store.enqueue(
        payload,
        expression: expression,
        reading: reading,
        awaitingDestination: awaitingDestination,
      );
      return MineOutcome.queued(notice: notice);
    } catch (e, st) {
      return fallback ??
          MineOutcome.failure(
            'Could not save the card to the pending queue: $e',
            error: e,
            stackTrace: st,
          );
    }
  }

  /// 列表显示用的（词条, 读音）：取 fields 的 expression / reading，取不到用句子。
  static (String, String) _displayKey(
    String rawPayloadJson,
    AnkiMiningContext context,
  ) {
    try {
      final Object? json = jsonDecode(rawPayloadJson);
      if (json is Map) {
        final String expression = (json['expression'] as String?)?.trim() ?? '';
        final String reading = (json['reading'] as String?)?.trim() ?? '';
        if (expression.isNotEmpty) return (expression, reading);
      }
    } catch (_) {}
    return (context.sentence.trim(), '');
  }

  /// 补发队列里的卡。
  ///
  /// 连续补发所有可补发的卡，遇到「后端不可达」就停下（剩下的也必然不可达）。
  /// 用户点「全部发送」（[interactive]）时 `failed` 的卡也一起重试；自动补发不碰它们。
  /// 此前「全部发送」同样跳过 `failed`，队列里只剩失败卡时它什么也不做，还报出
  /// 「已发送 0、失败 0、剩余 0」，失败卡只能逐张点重试（反馈 NYjj59uzBY）。
  ///
  /// 每张卡都要切 app 的后端（AnkiMobile，[BaseAnkiRepository.switchesAppPerNote]）
  /// 走另一条路：只有用户显式点「全部发送」（[interactive]）才发，而且一次只发
  /// 一张——之后由 AnkiMobile 的 `x-success` 回跳（[confirmAnkiMobileDelivery]）确认
  /// 这张、再发下一张。回前台等自动触发对它一律跳过：用户只是切回 Fushi，不该被
  /// 拉去 AnkiMobile。
  ///
  /// 批量制卡模式（[AnkiSettings.batchMiningEnabled]）下，非 [interactive] 的补发
  /// （回前台 / 启动 / 收到别的设备转来的卡 / 直接制卡成功后的顺手补发）一律跳过：
  /// 批量制卡的语义是「先存在本机，用户点了才一次性发送」。此前自动补发不看这个开关，
  /// 桌面上切出再切回窗口就算回前台，攒下的卡在用户看到之前就被发走、出队，
  /// 「待发卡片」于是显示为空（反馈 _eqP_ypmq8）。
  ///
  /// [chain]：此刻的整条本机制卡链（本层所在的那条，`ankiRepositoryProvider`）。补发之前先按它
  /// 放行去向没定时冻结的卡（[releaseAwaitingDestination]）——调用方必须给，所以没有哪个补发入口
  /// 会漏掉放行。
  Future<PendingFlushReport> flush({
    required BaseAnkiRepository chain,
    bool interactive = false,
  }) async {
    await releaseAwaitingDestination(chain, interactive: interactive);
    return _flushQueue(interactive: interactive);
  }

  /// 放行去向没定时冻结的卡（[holdAwaitingDestination]）。[chain] 是此刻的整条本机制卡链：
  ///
  /// - 链上还有去向选择层（去向仍没定）：不动；
  /// - 本层就是链的最外层（落卡端 = 本层补发的那个后端：本机 Anki / 已配对设备）：整批交给
  ///   队列（→ `pending`），之后与别的待发卡一样补发、中转、在 AnkiMobile 上逐张确认；
  /// - 本层外面还有落卡的层（Fushi 复习）：那些卡不归本层的后端，逐张经 [chain] 重放——落下 /
  ///   判重 / 被链上别的队列收下就出队；没落下的留在原状态并记下原因，自动放行不再碰它
  ///   （与 `failed` 不自动重试同理），用户点「全部发送」（[interactive]）时再试。
  ///
  /// 与补发共用串行锁：两个入口同时放行不会把同一张卡落两次。返回这一轮交出去的张数。
  Future<int> releaseAwaitingDestination(
    BaseAnkiRepository chain, {
    bool interactive = false,
  }) => _serialized<int>(() async {
    if (asksMiningDestination(chain)) return 0;
    if (identical(chain, this)) return _store.releaseAwaitingDestination();
    int released = 0;
    for (final PendingMineRow row in await _store.awaitingDestination()) {
      if (!interactive && row.lastError != null) continue;
      if (await _replayThrough(chain, row)) released++;
    }
    return released;
  });

  /// 把一张「待定去向」的卡经 [chain] 落下。永不抛（与 [_sendOne] 同理）。
  Future<bool> _replayThrough(
    BaseAnkiRepository chain,
    PendingMineRow row,
  ) async {
    try {
      final ForwardedMinePayload? payload = await _store.readPayload(row.id);
      if (payload == null) {
        await _store.markAwaitingDestinationError(
          row.id,
          'The saved card data is missing.',
        );
        return false;
      }
      MineOutcome outcome = await withMaterializedMiningContext(
        payload,
        (String raw, AnkiMiningContext context) =>
            chain.mineEntry(rawPayloadJson: raw, context: context),
      );
      // BUG-6246：复习后台制卡返回的 MineResult.queued 带 landed（运行在易失的内存队列里）；
      // 落库前删掉 SQLite 行会在写入失败或进程退出时丢卡。必须等 landed 落地后再按真实结局
      // 决定出队还是记错；不带 landed 的 queued 表示已转入持久队列，可直接出队。
      outcome = await _settleLanded(outcome);
      switch (outcome.result) {
        case MineResult.success:
        case MineResult.duplicate:
        // 链上别的持久队列（本层的批量 / 没送到入队，无 landed）已经另存了一份。
        case MineResult.queued:
          await _store.remove(row.id);
          return true;
        case MineResult.notConfigured:
          await _store.markAwaitingDestinationError(
            row.id,
            'The card destination is not configured.',
          );
          return false;
        case MineResult.error:
          await _store.markAwaitingDestinationError(
            row.id,
            outcome.errorDetail ?? 'Unknown error',
          );
          return false;
      }
    } catch (e) {
      try {
        await _store.markAwaitingDestinationError(row.id, '$e');
      } catch (_) {}
      return false;
    }
  }

  /// 等待带 [MineOutcome.landed] 的易失内存后台队列写完；嵌套超过上限则判失败，防止死循环。
  static Future<MineOutcome> _settleLanded(MineOutcome outcome) async {
    MineOutcome current = outcome;
    int hops = 0;
    while (current.result == MineResult.queued && current.landed != null) {
      if (++hops > 8) {
        return MineOutcome.failure('Background card write did not settle.');
      }
      current = await current.landed!;
    }
    return current;
  }

  Future<PendingFlushReport> _flushQueue({bool interactive = false}) =>
      _serialized(() async {
        if (!interactive && await _batchHoldsAutoFlush()) {
          return PendingFlushReport(
            remaining: (await _store.sendable()).length,
            skipped: true,
          );
        }
        return inner.switchesAppPerNote
            ? _startAnkiMobileSend(interactive: interactive)
            : _flushAll(includeFailed: interactive);
      });

  /// 批量模式下自动补发要不要停手：读的是与 [mineEntry] 入队判据同一份设置。
  Future<bool> _batchHoldsAutoFlush() async =>
      (await inner.loadSettings()).batchMiningEnabled;

  /// 只补发队列里的一张（控制通道 `anki pending send <id>` / `retry`）。
  ///
  /// 与 [flush] 同一把串行锁、同一个 [_sendOne]，所以 `failed` 的卡（自动 [flush] 不碰）也能
  /// 单独重发：[_sendOne] 的 `markSending` 只拒绝已落地 / 已上传给落地设备的卡。
  /// 每张卡都要切 app 的后端（AnkiMobile）时和 [flush] 一样只在 [interactive] 下拉起。
  Future<PendingFlushReport> flushOne(String id, {bool interactive = false}) =>
      _serialized(() async {
        final PendingMineRow? row = await _store.byId(id);
        if (row == null ||
            (!interactive &&
                (inner.switchesAppPerNote || await _batchHoldsAutoFlush()))) {
          return const PendingFlushReport(skipped: true);
        }
        final (_SendResult result, MineOutcome? outcome) = await _sendOne(row);
        final int remaining = (await _store.sendable()).length;
        return switch (result) {
          _SendResult.delivered => PendingFlushReport(
            delivered: 1,
            remaining: remaining,
            notice: _noticeOf(outcome),
          ),
          _SendResult.failed => PendingFlushReport(
            failed: 1,
            remaining: remaining,
            failureOutcome: outcome,
          ),
          _SendResult.unreachable => PendingFlushReport(
            remaining: remaining,
            unreachable: true,
            stopOutcome: outcome,
          ),
          _SendResult.opened => PendingFlushReport(
            remaining: remaining,
            awaitingConfirmation: true,
          ),
          _SendResult.skipped => PendingFlushReport(
            remaining: remaining,
            skipped: true,
          ),
        };
      });

  /// AnkiMobile 加完卡回跳（`fushi://ankiSuccess?expression=…`）：确认那张已进 Anki、
  /// 出队；还有就拉起下一张。连发链到此为止（发完了，或下一张没能拉起）时请 AnkiMobile
  /// 同步一次——此刻至少这一张确实已经存进 AnkiMobile。
  ///
  /// 「正在等哪张」只看库里的 `sending` 行，不靠内存：切到 AnkiMobile 期间 Fushi 被
  /// iOS 杀掉、由回跳冷启动时照样能确认。对不上任何 `sending` 行的回跳（来自一张
  /// 直接制的卡）什么都不做。
  Future<void> confirmAnkiMobileDelivery(String expression) =>
      _serialized<void>(() async {
        final String key = expression.trim();
        final PendingMineRow? row = (await _store.rows())
            .where(
              (PendingMineRow r) =>
                  r.status == PendingMineStatus.sending && r.expression == key,
            )
            .firstOrNull;
        if (row == null) return;
        await _store.markDelivered(row);
        final PendingFlushReport next = await _sendNextToAnkiMobile();
        if (!next.awaitingConfirmation) await _openUrl?.call(ankiMobileSyncUri);
      });

  Future<T> _serialized<T>(Future<T> Function() body) {
    final Completer<T> done = Completer<T>();
    _tail = _tail.then((_) async {
      try {
        done.complete(await body());
      } catch (e, st) {
        done.completeError(e, st);
      }
    });
    return done.future;
  }

  Future<PendingFlushReport> _flushAll({required bool includeFailed}) async {
    try {
      await _store.sweepOrphanPayloads();
    } catch (_) {
      // 清理孤儿文件失败不影响补发。
    }
    int delivered = 0;
    int failed = 0;
    MineOutcome? firstFailure;
    String? notice;
    final List<PendingMineRow> batch = includeFailed
        ? await _store.sendableIncludingFailed()
        : await _store.sendable();
    for (final PendingMineRow row in batch) {
      final (_SendResult result, MineOutcome? outcome) = await _sendOne(row);
      switch (result) {
        case _SendResult.delivered:
          delivered++;
          notice ??= _noticeOf(outcome);
        case _SendResult.failed:
          failed++;
          firstFailure ??= outcome;
        case _SendResult.opened:
          // 只有 switchesAppPerNote 的后端会「只拉起、未确认」，不走这条路。
          break;
        case _SendResult.skipped:
          break;
        case _SendResult.unreachable:
          return PendingFlushReport(
            delivered: delivered,
            failed: failed,
            remaining: (await _store.sendable()).length,
            unreachable: true,
            stopOutcome: outcome,
            failureOutcome: firstFailure,
            notice: notice,
          );
      }
    }
    return PendingFlushReport(
      delivered: delivered,
      failed: failed,
      remaining: (await _store.sendable()).length,
      failureOutcome: firstFailure,
      notice: notice,
    );
  }

  /// 用户点「全部发送」。还停在 `sending` 的卡（用户在 AnkiMobile 里取消后手动切回、
  /// 或回跳没送达）一律退回 `pending` 重发，由 AnkiMobile 自己查重兜底；`failed` 的卡
  /// 同样退回 `pending`，与其他后端的「全部发送」一致（连失败的一起重试）。不拿本机账本
  /// 判「已送达」：账本只按词记，同一个词以前制过卡，这张被取消的就会被静默当成已进
  /// Anki 丢掉。然后拉起一张。
  Future<PendingFlushReport> _startAnkiMobileSend({
    required bool interactive,
  }) async {
    if (!interactive) return const PendingFlushReport(skipped: true);
    for (final PendingMineRow row in await _store.sendableIncludingFailed()) {
      if (row.status != PendingMineStatus.pending) {
        await _store.markPending(row.id);
      }
    }
    return _sendNextToAnkiMobile();
  }

  /// 按顺序找下一张能拉起的卡拉起它（行停在 `sending` 等回跳）。
  Future<PendingFlushReport> _sendNextToAnkiMobile() async {
    int failed = 0;
    MineOutcome? firstFailure;
    for (final PendingMineRow row in await _store.sendable()) {
      final (_SendResult result, MineOutcome? outcome) = await _sendOne(row);
      switch (result) {
        case _SendResult.opened:
          return PendingFlushReport(
            failed: failed,
            remaining: (await _store.sendable()).length,
            awaitingConfirmation: true,
            failureOutcome: firstFailure,
          );
        case _SendResult.delivered:
        case _SendResult.skipped:
          // Anki 判重复：已在库里 / 已交给落地设备，看下一张。
          continue;
        case _SendResult.failed:
          failed++;
          firstFailure ??= outcome;
        case _SendResult.unreachable:
          return PendingFlushReport(
            failed: failed,
            remaining: (await _store.sendable()).length,
            unreachable: true,
            stopOutcome: outcome,
            failureOutcome: firstFailure,
          );
      }
    }
    return PendingFlushReport(failed: failed, failureOutcome: firstFailure);
  }

  /// 送一张。永不抛：任何意外（读不到载荷、落文件失败、后端违约抛异常）都把这张
  /// 标成 failed 让用户处理，而不是当成「不可达」——那样它会永远挡在队首。
  Future<_Sent> _sendOne(PendingMineRow row) async {
    try {
      // 快照可能已过期：这期间跨设备中转把它交给了落地设备（BUG-2778），本机
      // 就不再补发。
      if (!await _store.markSending(row.id)) return (_SendResult.skipped, null);
      final ForwardedMinePayload? payload = await _store.readPayload(row.id);
      if (payload == null) {
        const String detail = 'The saved card data is missing.';
        await _store.markFailed(row.id, detail);
        return (_SendResult.failed, MineOutcome.failure(detail));
      }
      MineOutcome outcome = await withMaterializedMiningContext(
        payload,
        (String raw, AnkiMiningContext context) =>
            inner.mineEntry(rawPayloadJson: raw, context: context),
        // 其他设备经中转发来的卡：只认随附的媒体字节，不跟随对端给的本地路径 / URL。
        bundledMediaOnly: row.originDeviceId != null,
      );
      outcome = await _settleLanded(outcome);
      return (await _record(row, outcome), outcome);
    } catch (e, st) {
      try {
        await _store.markFailed(row.id, '$e');
      } catch (_) {}
      return (
        _SendResult.failed,
        MineOutcome.failure('$e', error: e, stackTrace: st),
      );
    }
  }

  Future<_SendResult> _record(PendingMineRow row, MineOutcome outcome) async {
    switch (outcome.result) {
      case MineResult.success:
        if (inner.switchesAppPerNote) return _SendResult.opened;
        await _store.markDelivered(row);
        return _SendResult.delivered;
      case MineResult.duplicate:
        // Anki 里已经有这张卡（例如上次送到了但没来得及出队）——同样算送达。
        await _store.markDelivered(row);
        return _SendResult.delivered;
      case MineResult.notConfigured:
        // 没选牌组 / 笔记类型：后面的卡也全会撞墙，停下等用户配置。
        await _store.markPending(row.id, error: 'Anki is not configured.');
        return _SendResult.unreachable;
      case MineResult.queued:
        // inner 不套本装饰器，不会出现；按「这次没送出去」处理。
        await _store.markPending(row.id);
        return _SendResult.unreachable;
      case MineResult.error:
        final String detail = outcome.errorDetail ?? 'Unknown error';
        if (isUndeliveredMineFailure(outcome)) {
          await _store.markPending(row.id, error: detail);
          return _SendResult.unreachable;
        }
        await _store.markFailed(row.id, detail);
        return _SendResult.failed;
    }
  }
}

/// [opened]：每张卡都切 app 的后端已拉起、等回跳确认（行仍在队列里）。
/// [skipped]：这张已不归本机补发（已上传给落地设备 / 已落地 / 已删）。
enum _SendResult { delivered, opened, failed, unreachable, skipped }

/// [PendingMiningAnkiRepository._sendOne] 的结果与那张卡的制卡结果（跳过时为 null）。
typedef _Sent = (_SendResult, MineOutcome?);

/// 制卡链 [repo] 里的待发队列层；链上没有（替对端制卡、遥控本机、来源回看）为 null。
///
/// 待发队列不一定在最外层：挖词目标 = Fushi 复习时外面是复习层，去向待选时最外是去向选择层
/// （拍板台 pr5045a）。补发、确认 AnkiMobile 回跳、ctl 的待发队列操作一律经它沿
/// [DelegatingAnkiRepository.inner] 往里找，不按最外层类型判断。
PendingMiningAnkiRepository? pendingQueueLayerOf(BaseAnkiRepository repo) {
  BaseAnkiRepository cur = repo;
  while (true) {
    if (cur is PendingMiningAnkiRepository) return cur;
    if (cur is! DelegatingAnkiRepository) return null;
    cur = cur.inner;
  }
}
