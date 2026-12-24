/// 进度类寄存器内核（register-three-way-kernel）：每个历史 BUG 的场景一条表驱动用例，
/// 所有带前置条件远端的寄存器种类（书阅读位置、播放位置）共用同一套——协议加固只在
/// `RegisterSyncKernel` 一处，任何一种值漏掉都会在这里红。
library;

import 'dart:async';

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/register/register_semantics.dart';
import 'package:fushi_engine/sync/register/register_sync_kernel.dart';
import 'package:test/test.dart';

/// 一种寄存器种类在测试里的样子：按「位置序号 + 时间戳」造值。
final class _Kind<V, B> {
  const _Kind(this.name, this.semantics, this.make);

  final String name;
  final RegisterSemantics<V, B> semantics;
  final V Function(int position, int stamp) make;
}

final _Kind<RemoteBookProgress, BookProgressBaseline> _book =
    _Kind<RemoteBookProgress, BookProgressBaseline>(
      'book progress',
      kBookProgressRegister,
      (int position, int stamp) => RemoteBookProgress(
        sectionIndex: position ~/ 1000,
        normCharOffset: position % 1000,
        charOffset: -1,
        updatedAtMs: stamp,
      ),
    );

final _Kind<({int positionMs, int updatedAtMs}), int> _playback =
    _Kind<({int positionMs, int updatedAtMs}), int>(
      'playback position',
      kPlaybackPositionRegister,
      (int position, int stamp) => (positionMs: position, updatedAtMs: stamp),
    );

/// 本端：内存表，比较后写入按时间戳。
final class _MemLocal<V, B> implements RegisterLocalStore<String, V> {
  _MemLocal(this.sem, this.empty);

  final RegisterSemantics<V, B> sem;
  final V empty;
  final Map<String, V> values = <String, V>{};

  /// 判定之后、落地之前插进来的本机写（模拟阅读器 / 播放器 / 对端 PUT，BUG-3537）。
  V? Function(String key)? interleave;

  @override
  String assetKeyOf(String key) => key;

  @override
  Future<V> read(String key) async => values[key] ?? empty;

  void _applyInterleave(String key) {
    final V? next = interleave?.call(key);
    if (next != null) values[key] = next;
    interleave = null;
  }

  @override
  Future<bool> landIfUnchanged(
    String key,
    V value, {
    required V expected,
  }) async {
    _applyInterleave(key);
    if (sem.stampOf(values[key] ?? empty) != sem.stampOf(expected)) {
      return false;
    }
    values[key] = value;
    return true;
  }

  @override
  Future<void> restampIfUnchanged(
    String key,
    V landed, {
    required V expected,
  }) => landIfUnchanged(key, landed, expected: expected);
}

/// 远端：内存 host，按 `resolveRegisterWrite`（与真 host 同一判定）落库。
final class _MemRemote<V, B>
    implements PreconditionedRegisterRemote<String, V, B> {
  _MemRemote(this.sem, this.empty, this.slot);

  final RegisterSemantics<V, B> sem;
  final V empty;
  final RegisterSlot slot;
  final Map<String, V> values = <String, V>{};

  /// 写入在 host 提交后客户端等不到回执（BUG-3528）。
  bool loseAck = false;

  /// 会话已换到另一台 host（BUG-4434）。
  bool moved = false;

  /// 判定之后、写入之前第三台设备写进来的值（BUG-4432）。
  V? Function(String key)? thirdDevice;

  int writes = 0;

  /// 每次写入前回调（核对写入发生在条目锁里）。
  void Function(String key)? onWrite;

  @override
  Future<RegisterSlot> bind() async => slot;

  @override
  void checkBound() {
    if (moved) throw StateError('session moved to another host');
  }

  @override
  Future<void> verifyBound() async => checkBound();

  @override
  Future<V> read(String key) async {
    checkBound();
    return values[key] ?? empty;
  }

  @override
  Future<({LivePushStatus status, V? hostNow})> write(
    String key,
    V value, {
    required List<B> expected,
  }) async {
    checkBound();
    writes++;
    onWrite?.call(key);
    final V? third = thirdDevice?.call(key);
    if (third != null) values[key] = third;
    thirdDevice = null;
    final ({LiveWriteResult result, V next}) r = resolveRegisterWrite(
      sem,
      current: values[key] ?? empty,
      incoming: value,
      expected: expected,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );
    values[key] = r.next;
    if (loseAck) throw TimeoutException('ack lost');
    return (
      status: switch (r.result) {
        LiveWriteResult.applied ||
        LiveWriteResult.unchanged => LivePushStatus.confirmed,
        LiveWriteResult.preconditionFailed => LivePushStatus.superseded,
        LiveWriteResult.stale ||
        LiveWriteResult.missing => LivePushStatus.rejected,
      },
      hostNow: r.next,
    );
  }
}

/// 条目锁：记下此刻被持有的条目；同一条目重入即测试失败（真锁不可重入）。
final class _MemLock implements RegisterEntryLock<String> {
  final Set<String> held = <String>{};

  @override
  Future<T> withEntryLock<T>(String key, Future<T> Function() body) async {
    if (!held.add(key)) throw StateError('entry lock "$key" re-entered');
    try {
      return await body();
    } finally {
      held.remove(key);
    }
  }
}

const RegisterSlot _slotA = RegisterSlot(
  baseDimension: 'dim@a',
  pendingDimension: 'dim_pending@a',
);
const RegisterSlot _slotB = RegisterSlot(
  baseDimension: 'dim@b',
  pendingDimension: 'dim_pending@b',
);

void main() {
  _kernelSuite<RemoteBookProgress, BookProgressBaseline>(_book);
  _kernelSuite<({int positionMs, int updatedAtMs}), int>(_playback);

  test('LWW 次序：书 / 播放位置 / 章级都由各自语义给出，同戳按内容确定性次序', () {
    expect(
      resolvePositionLww(
        localPositionMs: 100,
        localUpdatedAtMs: 5,
        remotePositionMs: 300,
        remoteUpdatedAtMs: 5,
        nowMs: 1700000000000,
      ),
      (positionMs: 300, updatedAtMs: 5),
    );
    expect(
      compareRegisterLww(
        kBookProgressRegister,
        const RemoteBookProgress(
          sectionIndex: 1,
          normCharOffset: 0,
          charOffset: -1,
          updatedAtMs: 10,
        ),
        const RemoteBookProgress(
          sectionIndex: 2,
          normCharOffset: 0,
          charOffset: -1,
          updatedAtMs: 9,
        ),
        nowMs: 1700000000000,
      ),
      greaterThan(0),
    );
  });
}

void _kernelSuite<V, B>(_Kind<V, B> kind) {
  final RegisterSemantics<V, B> sem = kind.semantics;
  V v(int position, int stamp) => kind.make(position, stamp);
  final V empty = v(0, 0);
  bool same(V? a, V b) =>
      a != null && sem.sameValue(a, b) && sem.stampOf(a) == sem.stampOf(b);
  final int now = DateTime.now().millisecondsSinceEpoch;

  group('RegisterSyncKernel · ${kind.name}', () {
    late FushiDatabase db;
    late _MemLocal<V, B> local;
    late _MemRemote<V, B> remote;
    late _MemLock lock;
    late RegisterSyncKernel<String, V, B> kernel;

    RegisterSyncKernel<String, V, B> kernelOn(_MemRemote<V, B> r) =>
        RegisterSyncKernel<String, V, B>(
          db: db,
          semantics: sem,
          local: local,
          remote: r,
          lock: lock,
        );

    setUp(() {
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      lock = _MemLock();
      local = _MemLocal<V, B>(sem, empty);
      remote = _MemRemote<V, B>(sem, empty, _slotA);
      kernel = kernelOn(remote);
    });
    tearDown(() => db.close());

    Future<void> agreeAt(int position, int stamp) async {
      local.values['k'] = v(position, stamp);
      remote.values['k'] = v(position, stamp);
      await kernel.recordBaseline('k', sem.baselineOf(v(position, stamp)));
    }

    // 判定表：(本端, 远端, 基线) → 结论。位置用序号，0 戳 = 无记录。
    final List<(String, V, V, int?, RegisterSyncAction)>
    table = <(String, V, V, int?, RegisterSyncAction)>[
      ('一端无记录 → 另一端胜', v(5, 10), empty, null, RegisterSyncAction.pushLocal),
      ('本端无记录 → 远端胜', empty, v(5, 10), null, RegisterSyncAction.applyRemote),
      ('同位不同戳 → 已同步', v(5, 10), v(5, 99), 1, RegisterSyncAction.synced),
      (
        '只本端离开基线 → 推送（与戳新旧无关）',
        v(7, 10),
        v(5, 999),
        5,
        RegisterSyncAction.pushLocal,
      ),
      ('只远端离开基线 → 落地', v(5, 999), v(7, 10), 5, RegisterSyncAction.applyRemote),
      ('两端都离开基线 → 冲突', v(7, 10), v(8, 20), 5, RegisterSyncAction.conflict),
      (
        '无基线且两端不同 → 冲突，不比墙钟（BUG-4435）',
        v(7, 30),
        v(8, 20),
        null,
        RegisterSyncAction.conflict,
      ),
    ];
    for (final (String name, V l, V r, int? base, RegisterSyncAction want)
        in table) {
      test('判定：$name', () {
        expect(
          decideRegisterThreeWay(
            sem,
            local: l,
            remote: r,
            base: base == null ? null : sem.baselineOf(v(base, 1)),
          ),
          want,
        );
      });
    }

    test('BUG-3528 写入落地、确认丢失：下一轮把「待确认」提升为基线，不判冲突', () async {
      await agreeAt(5, now - 3000);
      local.values['k'] = v(7, now - 2000);
      remote.loseAck = true;
      await expectLater(
        kernel.pushLocal(
          'k',
          local: v(7, now - 2000),
          remote: v(5, now - 3000),
        ),
        throwsA(isA<TimeoutException>()),
      );
      remote.loseAck = false;
      // host 已停在本机那次写入上；本机接着往前读。
      local.values['k'] = v(9, now - 1000);
      final V hostNow = await kernel.remoteValue('k');
      expect(
        await kernel.decide('k', local: v(9, now - 1000), remote: hostNow),
        RegisterSyncAction.pushLocal,
      );
      expect(
        sem.encodeBaseline((await kernel.baseline('k')) as B),
        sem.encodeBaseline(sem.baselineOf(v(7, 0))),
      );
    });

    test('BUG-3537 比较后写入：判定后本端被改写则不落地、不记基线', () async {
      await agreeAt(5, now - 3000);
      remote.values['k'] = v(7, now - 1000);
      final V l = await kernel.localValue('k');
      final V r = await kernel.remoteValue('k');
      expect(
        await kernel.decide('k', local: l, remote: r),
        RegisterSyncAction.applyRemote,
      );
      local.interleave = (String _) => v(8, now - 500);
      expect(await kernel.applyRemote('k', r, local: l), isFalse);
      expect(same(local.values['k'], v(8, now - 500)), isTrue);
      expect(
        sem.encodeBaseline((await kernel.baseline('k')) as B),
        sem.encodeBaseline(sem.baselineOf(v(5, 0))),
      );
    });

    test('BUG-4431 只认远端确认：没采纳（superseded）不记基线、删待确认行', () async {
      await agreeAt(5, now - 3000);
      final RegisterSyncStep<V> step = await kernel.syncOne(
        'k',
        remote: v(5, now - 3000),
      );
      expect(step.action, RegisterSyncAction.synced);
      // 远端判定后被第三台设备改写：前置条件不再成立。
      local.values['k'] = v(7, now - 1000);
      remote.thirdDevice = (String _) => v(9, now - 500);
      final ({LivePushStatus status, V agreed}) pushed = await kernel.pushLocal(
        'k',
        local: v(7, now - 1000),
        remote: v(5, now - 3000),
      );
      expect(pushed.status, LivePushStatus.superseded);
      expect(same(local.values['k'], v(7, now - 1000)), isTrue, reason: '本端不动');
      expect(
        sem.encodeBaseline((await kernel.baseline('k')) as B),
        sem.encodeBaseline(sem.baselineOf(v(5, 0))),
      );
      expect(
        (await kernel.loadBaselineSnapshot()).pending,
        isEmpty,
        reason: '没采纳的推送不再携带信息',
      );
    });

    test('BUG-4432 前置条件：推送带判定时看到的远端值，第三方写入后不覆盖', () async {
      await agreeAt(5, now - 3000);
      local.values['k'] = v(7, now - 1000);
      remote.thirdDevice = (String _) => v(8, now - 800);
      final RegisterSyncStep<V> step = await kernel.syncOne(
        'k',
        remote: v(5, now - 3000),
      );
      expect(step.action, RegisterSyncAction.pushLocal);
      expect(step.push, LivePushStatus.superseded);
      expect(
        same(remote.values['k'], v(8, now - 800)),
        isTrue,
        reason: '第三方的值留着',
      );
    });

    test('BUG-4434 基线按远端分槽：换了远端不读旧槽、不留待确认行', () async {
      await agreeAt(5, now - 3000);
      final RegisterSyncKernel<String, V, B> other = kernelOn(
        _MemRemote<V, B>(sem, empty, _slotB),
      );
      expect(await other.baseline('k'), isNull);
      remote.moved = true;
      await expectLater(
        kernel.pushLocal('k', local: v(7, now), remote: v(5, now - 3000)),
        throwsA(isA<StateError>()),
      );
      expect((await kernel.loadBaselineSnapshot()).pending, isEmpty);
    });

    test('BUG-3367 毒戳：远端超限未来戳按 0，抬出来的戳截在余量内', () async {
      final int poison = now + kSyncFutureStampToleranceMs + 86400000;
      await agreeAt(5, now - 3000);
      remote.values['k'] = v(5, poison);
      local.values['k'] = v(7, now - 1000);
      final ({LivePushStatus status, V agreed}) pushed = await kernel.pushLocal(
        'k',
        local: v(7, now - 1000),
        remote: v(5, poison),
      );
      expect(pushed.status, LivePushStatus.confirmed);
      expect(
        sem.stampOf(local.values['k'] ?? empty),
        lessThanOrEqualTo(now + kSyncFutureStampToleranceMs),
      );
    });

    test('实时上报推进基线：顺序接力不被误判成分叉（BUG-3367）', () async {
      await agreeAt(5, now - 3000);
      final ({LiveReportResult result, B? baseline}) r = await kernel
          .reportLive('k', v(7, now - 2000));
      expect(r.result, LiveReportResult.confirmed);
      // 另一台设备从 7 接着走到 9。
      remote.values['k'] = v(9, now - 1000);
      expect(
        await kernel.decide(
          'k',
          local: v(7, now - 2000),
          remote: v(9, now - 1000),
        ),
        RegisterSyncAction.applyRemote,
      );
    });

    test('BUG-3528 实时上报确认丢失：待确认值已落在远端、基线仍旧，下一次上报 confirmed', () async {
      await agreeAt(5, now - 3000);
      remote.loseAck = true;
      await expectLater(
        kernel.reportLive('k', v(7, now - 2000)),
        throwsA(isA<TimeoutException>()),
      );
      remote.loseAck = false;
      expect(same(remote.values['k'], v(7, now - 2000)), isTrue);
      expect(
        sem.encodeBaseline((await kernel.baseline('k')) as B),
        sem.encodeBaseline(sem.baselineOf(v(5, 0))),
        reason: '确认丢失：基线没推进',
      );
      // 前置条件带上「待确认」值：远端停在本机上一次已发出的值上，接续推进。
      final ({LiveReportResult result, B? baseline}) r = await kernel
          .reportLive('k', v(9, now - 1000));
      expect(r.result, LiveReportResult.confirmed);
      expect(same(remote.values['k'], v(9, now - 1000)), isTrue);
      expect(
        sem.encodeBaseline((await kernel.baseline('k')) as B),
        sem.encodeBaseline(sem.baselineOf(v(9, 0))),
      );
    });

    test('BUG-4432 实时上报由内核自己持条目锁，锁罩住远端写入', () async {
      await agreeAt(5, now - 3000);
      final List<bool> heldDuringWrite = <bool>[];
      remote.onWrite = (String key) =>
          heldDuringWrite.add(lock.held.contains(key));
      final ({LiveReportResult result, B? baseline}) r = await kernel
          .reportLive('k', v(7, now - 2000));
      expect(r.result, LiveReportResult.confirmed);
      expect(heldDuringWrite, <bool>[true]);
      expect(lock.held, isEmpty, reason: '结束即释放');
      await expectLater(
        kernel.withEntryLock('k', () => kernel.reportLive('k', v(8, now))),
        throwsA(isA<StateError>()),
        reason: '锁不可重入：持锁的整段里不能再调 reportLive',
      );
    });

    test('BUG-4431 alignSynced：远端判定后被第三方改写（superseded）→ 不记基线、删待确认行', () async {
      await agreeAt(4, now - 5000);
      // 两端都走到同一位置 5，只差时间戳：判定为 synced，本端戳较新要推给远端。
      local.values['k'] = v(5, now - 1000);
      remote.values['k'] = v(5, now - 3000);
      await db.setSyncBaseline(
        'k',
        _slotA.pendingDimension,
        sem.encodeBaseline(sem.baselineOf(v(5, 0))),
      );
      remote.thirdDevice = (String _) => v(8, now - 500);
      expect(
        await kernel.alignSynced(
          'k',
          local: v(5, now - 1000),
          remote: v(5, now - 3000),
        ),
        isFalse,
      );
      expect(
        sem.encodeBaseline((await kernel.baseline('k')) as B),
        sem.encodeBaseline(sem.baselineOf(v(4, 0))),
        reason: '判定已作废，基线不前进',
      );
      expect((await kernel.loadBaselineSnapshot()).pending, isEmpty);
      expect(same(remote.values['k'], v(8, now - 500)), isTrue);
    });

    test('BUG-3367 applyRemote：远端超限未来戳截到余量内再落本端', () async {
      final int poison = now + kSyncFutureStampToleranceMs + 86400000;
      await agreeAt(5, now - 3000);
      remote.values['k'] = v(7, poison);
      expect(
        await kernel.applyRemote('k', v(7, poison), local: v(5, now - 3000)),
        isTrue,
      );
      final V landed = local.values['k'] ?? empty;
      expect(sem.samePosition(landed, v(7, 0)), isTrue);
      expect(
        sem.stampOf(landed),
        inInclusiveRange(
          now + kSyncFutureStampToleranceMs,
          DateTime.now().millisecondsSinceEpoch + kSyncFutureStampToleranceMs,
        ),
        reason: '截到 now + 余量：不落毒戳，也不按 0 丢掉远端的「新」',
      );
    });

    test('isSettled：两端同值同戳、基线已等于它、无待确认 → 跳过', () async {
      await agreeAt(5, now - 3000);
      final RegisterBaselineSnapshot snap = await kernel.loadBaselineSnapshot();
      expect(
        kernel.isSettled(
          'k',
          local: v(5, now - 3000),
          remote: v(5, now - 3000),
          snapshot: snap,
        ),
        isTrue,
      );
      expect(
        kernel.isSettled(
          'k',
          local: v(5, now - 3000),
          remote: v(5, now - 2000),
          snapshot: snap,
        ),
        isFalse,
      );
    });

    test('lacksOnlyBaseline：两端同值同戳、没有基线也没有待确认、戳可信，缺一不可', () async {
      bool lacks(V l, V r, RegisterBaselineSnapshot snap) =>
          kernel.lacksOnlyBaseline('k', local: l, remote: r, snapshot: snap);
      final V at = v(5, now - 3000);
      final RegisterBaselineSnapshot blank = await kernel
          .loadBaselineSnapshot();
      expect(lacks(at, at, blank), isTrue);
      expect(lacks(at, v(5, now - 2000), blank), isFalse, reason: '戳不同');
      expect(lacks(at, v(7, now - 3000), blank), isFalse, reason: '值不同');
      final V poison = v(5, now + const Duration(days: 365).inMilliseconds);
      expect(lacks(poison, poison, blank), isFalse, reason: '毒戳走原路径截断');

      remote
        ..values['k'] = v(1, now - 9000)
        ..loseAck = true;
      try {
        await kernel.pushLocal('k', local: at, remote: v(1, now - 9000));
      } on Object {
        // 确认丢失：留下待确认行。
      }
      final RegisterBaselineSnapshot pending = await kernel
          .loadBaselineSnapshot();
      expect(pending.pending, isNotEmpty);
      expect(lacks(at, at, pending), isFalse, reason: '待确认推送要重读核对');

      await kernel.recordBaseline('k', sem.baselineOf(v(1, 1)));
      expect(
        lacks(at, at, await kernel.loadBaselineSnapshot()),
        isFalse,
        reason: '已有基线（哪怕旧）归三方判定',
      );
    });

    test('backfillBaselines：只补缺的，期间别处记下的基线原样保留；不读写远端', () async {
      await kernel.recordBaseline('newer', sem.baselineOf(v(9, 1)));
      await kernel.backfillBaselines(<String, V>{
        'newer': v(5, now - 3000),
        'a': v(5, now - 3000),
        'b': v(6, now - 3000),
      });
      final Map<String, int> stored =
          (await kernel.loadBaselineSnapshot()).baselines;
      expect(stored['newer'], sem.encodeBaseline(sem.baselineOf(v(9, 1))));
      expect(stored['a'], sem.encodeBaseline(sem.baselineOf(v(5, 1))));
      expect(stored['b'], sem.encodeBaseline(sem.baselineOf(v(6, 1))));
      expect(remote.writes, 0);
    });

    test('BUG-4434 backfillBaselines：会话换了远端就抛，一条都不写', () async {
      await kernel.baseline('a'); // 先绑定
      remote.moved = true;
      await expectLater(
        kernel.backfillBaselines(<String, V>{'a': v(5, now - 3000)}),
        throwsA(isA<StateError>()),
      );
      expect((await kernel.loadBaselineSnapshot()).baselines, isEmpty);
    });
  });
}
