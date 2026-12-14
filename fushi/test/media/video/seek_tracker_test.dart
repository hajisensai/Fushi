import 'dart:async';

import 'package:test/test.dart';
import 'package:fushi/src/media/video/seek_tracker.dart';
import 'package:fushi/src/media/video/web_video_seek_ledger.dart';
import 'package:media_kit/native_seek.dart';

import '../../helpers/best_known_position.dart';

/// 架构重构 H4：「这次 seek 落地了没有」的唯一记账处。
void main() {
  group('SeekTracker', () {
    test('在途：普通 / 恢复 seek 的位置调和成目标，跳句 seek 原样返回', () {
      final _Live live = _Live();
      final SeekTracker t = SeekTracker(livePositionMs: live.read);
      t.begin(kind: SeekKind.plain, targetMs: 5000, fromMs: 1000);
      expect(bestKnownMs(t.bestKnownPosition()), 5000);
      expect(bestKnownMs(t.reconcile(LivePositionMs(1000))), 5000);
      live.ms = 1125;
      expect(bestKnownMs(t.peek()), 5000);

      t.begin(kind: SeekKind.restore, targetMs: 9000, fromMs: null);
      expect(t.isInFlight(SeekKind.restore), isTrue);
      expect(bestKnownMs(t.reconcile(LivePositionMs(0))), 9000);

      t.begin(kind: SeekKind.cue, targetMs: 1820, fromMs: 300);
      expect(
        bestKnownMs(t.reconcile(LivePositionMs(300))),
        300,
        reason: '跳句的高亮由快照钉住，位置不改写',
      );
    });

    test('最佳已知位置出口只读绑定的实时来源：没有 seek 在途时报它，可空来源原样报空', () {
      final _Live live = _Live()..ms = 700;
      final SeekTracker t = SeekTracker(livePositionMs: live.read);
      expect(bestKnownMs(t.bestKnownPosition()), 700);
      expect(bestKnownMs(t.peek()), 700);
      t.begin(kind: SeekKind.cue, targetMs: 1820, fromMs: 700);
      expect(bestKnownMs(t.bestKnownPosition()), 1820, reason: '跳句在途也报目标');
      expect(bestKnownMs(t.peek()), 700, reason: '跳句在途的字幕时钟按实时位置走（快照钉高亮）');

      int? nullable;
      final SeekTracker u = SeekTracker(
        livePositionMs: () {
          final int? ms = nullable;
          return ms == null ? null : LivePositionMs(ms);
        },
      );
      expect(bestKnownMs(u.bestKnownPosition()), isNull);
      expect(bestKnownMs(u.peek()), isNull);
      u.begin(kind: SeekKind.plain, targetMs: 4000, fromMs: null);
      expect(bestKnownMs(u.bestKnownPosition()), 4000);
      expect(bestKnownMs(u.peek()), 4000);
      nullable = 10;
      expect(bestKnownMs(u.peek()), 4000);
    });

    test('没有拍数：不回报就一直在途', () {
      final _Live live = _Live();
      final SeekTracker t = SeekTracker(livePositionMs: live.read);
      t.begin(kind: SeekKind.plain, targetMs: 5000, fromMs: 1000);
      for (int i = 0; i < 10000; i++) {
        expect(bestKnownMs(t.reconcile(LivePositionMs(1000 + i))), 5000);
      }
      expect(t.inFlight, isNotNull);
    });

    test('落地：播放器位置流还没跟上时用后端报的落点顶着，跟上后原样', () {
      final _Live live = _Live();
      final SeekTracker t = SeekTracker(livePositionMs: live.read);
      final List<SeekSettlement> settled = <SeekSettlement>[];
      t.settled.listen(settled.add);
      final SeekRequest r = t.begin(
        kind: SeekKind.plain,
        targetMs: 1500,
        fromMs: 9000,
      );
      // 落地这一刻播放器还吐着跳转前的 9000。
      live.ms = 9000;
      t.onBackendEvent(SeekBackendEvent.landed(tag: r, positionMs: 1480));
      expect(t.inFlight, isNull);
      expect(settled.single.outcome, SeekOutcome.landed);
      expect(settled.single.positionMs, 1480);
      // 暂停态：位置流还吐着跳转前的 9000（BUG-796 / BUG-3313）。
      expect(bestKnownMs(t.peek()), 1480);
      expect(bestKnownMs(t.reconcile(LivePositionMs(9000))), 1480);
      expect(bestKnownMs(t.reconcile(LivePositionMs(9000))), 1480);
      // 位置流更新了：从此原样，哪怕以后又回到 9000（逐帧 / 自然播放）。
      expect(bestKnownMs(t.reconcile(LivePositionMs(1480))), 1480);
      expect(bestKnownMs(t.reconcile(LivePositionMs(9000))), 9000);
    });

    test('不是在途那条请求的回报（更早一次 seek 的）被忽略', () {
      final _Live live = _Live();
      final SeekTracker t = SeekTracker(livePositionMs: live.read);
      final SeekRequest first = t.begin(
        kind: SeekKind.plain,
        targetMs: 6000,
        fromMs: 0,
      );
      final SeekRequest second = t.begin(
        kind: SeekKind.plain,
        targetMs: 18000,
        fromMs: 0,
      );
      t.onBackendEvent(SeekBackendEvent.landed(tag: first, positionMs: 6000));
      t.onBackendEvent(SeekBackendEvent.failed(tag: first));
      expect(t.inFlight, same(second));
    });

    test('按请求身份对账：目标相同的旧 seek 收场不冒领新记录（BUG-2731 换档路径）', () {
      // 远端流上 seek 到 5000 还在缓冲 → 按在途目标 5000 重开流：load 在 open 之前
      // 预登记 restore(5000)，这条记录没有对应命令。loadfile 让旧 seek 报失败，迟到的
      // 落地同理——目标毫秒数相同，但都不是这条记录的事件。
      final NativeSeekPipeline p = NativeSeekPipeline();
      final _Live live = _Live();
      final SeekTracker t = SeekTracker(livePositionMs: live.read);
      void feed(NativeSeekEvent? e) {
        if (e == null) return;
        t.onBackendEvent(_backendEventOf(e));
      }

      final SeekRequest plain = t.begin(
        kind: SeekKind.plain,
        targetMs: 5000,
        fromMs: 1000,
      );
      final int serial = p.sent(5000, tag: plain);
      feed(p.replied(serial, 0));
      final SeekRequest restore = t.begin(
        kind: SeekKind.restore,
        targetMs: 5000,
        fromMs: null,
      );
      for (final NativeSeekEvent e in p.fileChanged()) {
        expect(e.targetMs, 5000);
        expect(e.tag, same(plain));
        feed(e);
      }
      expect(t.inFlight, same(restore));
      expect(t.isInFlight(SeekKind.restore), isTrue);
      // 旧 seek 迟到的落地（落点要排队读 time-pos 才发）。
      t.onBackendEvent(SeekBackendEvent.landed(tag: plain, positionMs: 5000));
      expect(t.inFlight, same(restore));
    });

    test('没有交给后端的记录：不带身份的事件收不了它', () {
      final _Live live = _Live();
      final SeekTracker t = SeekTracker(livePositionMs: live.read);
      final SeekRequest restore = t.begin(
        kind: SeekKind.restore,
        targetMs: 5000,
        fromMs: null,
      );
      // 载入文件后的重新起播、没人认领的直发 seek：tag 为 null。
      t.onBackendEvent(const SeekBackendEvent.landed(positionMs: 5000));
      t.onBackendEvent(const SeekBackendEvent.failed());
      expect(t.inFlight, same(restore));
      t.abandon(restore);
      expect(t.inFlight, isNull);
    });

    test('失败 / 下发抛错 / 清空：各发一项收场，被顶替的记录不能再作废新记录', () {
      final _Live live = _Live();
      final SeekTracker t = SeekTracker(livePositionMs: live.read);
      final List<SeekOutcome> outcomes = <SeekOutcome>[];
      t.settled.listen((SeekSettlement s) => outcomes.add(s.outcome));
      final SeekRequest first = t.begin(
        kind: SeekKind.plain,
        targetMs: 1,
        fromMs: 0,
      );
      final SeekRequest second = t.begin(
        kind: SeekKind.plain,
        targetMs: 2,
        fromMs: 0,
      );
      t.abandon(first);
      expect(bestKnownMs(t.bestKnownPosition()), 2);
      t.onBackendEvent(SeekBackendEvent.failed(tag: second));
      expect(t.inFlight, isNull);
      final SeekRequest third = t.begin(
        kind: SeekKind.cue,
        targetMs: 3,
        fromMs: 0,
      );
      t.abandon(third);
      t.begin(kind: SeekKind.restore, targetMs: 4, fromMs: null);
      t.clear();
      expect(outcomes, <SeekOutcome>[
        SeekOutcome.superseded,
        SeekOutcome.failed,
        SeekOutcome.failed,
        SeekOutcome.superseded,
      ]);
    });

    test('awaitCommand：命令完成 = 落地并返回 true；被顶替的旧命令晚完成返回 false、收不掉新记录；'
        '命令抛错按失败收场并再抛', () async {
      final _Live live = _Live();
      final SeekTracker t = SeekTracker(livePositionMs: live.read);
      final List<SeekOutcome> outcomes = <SeekOutcome>[];
      t.settled.listen((SeekSettlement s) => outcomes.add(s.outcome));
      final Completer<void> oldGate = Completer<void>();
      final Completer<void> newGate = Completer<void>();
      final SeekRequest older = t.begin(
        kind: SeekKind.cue,
        targetMs: 1000,
        fromMs: 0,
      );
      final Future<bool> olderLanded = t.awaitCommand(
        older,
        () => oldGate.future,
      );
      final SeekRequest newer = t.begin(
        kind: SeekKind.cue,
        targetMs: 3000,
        fromMs: 0,
      );
      final Future<bool> newerLanded = t.awaitCommand(
        newer,
        () => newGate.future,
      );
      oldGate.complete();
      expect(await olderLanded, isFalse);
      expect(t.inFlight, same(newer));
      newGate.complete();
      expect(await newerLanded, isTrue);
      expect(t.inFlight, isNull);

      final SeekRequest failing = t.begin(
        kind: SeekKind.plain,
        targetMs: 5,
        fromMs: 0,
      );
      await expectLater(
        t.awaitCommand(failing, () => Future<void>.error(StateError('x'))),
        throwsStateError,
      );
      expect(t.inFlight, isNull);
      await Future<void>.delayed(Duration.zero);
      expect(outcomes, <SeekOutcome>[
        SeekOutcome.superseded,
        SeekOutcome.landed,
        SeekOutcome.failed,
      ]);
    });
  });

  group('WebVideoSeekLedger', () {
    test('不带身份的 seek 顶替带身份的在途记录：旧身份先收场一次（复审 must-fix）', () async {
      // 网页档上 refreshDecodeAfterResume 走 Player.seek，不带身份。
      final WebVideoSeekLedger ledger = WebVideoSeekLedger();
      final _Live live = _Live();
      final SeekTracker t = SeekTracker(livePositionMs: live.read);
      final List<SeekBackendEvent> events = <SeekBackendEvent>[];
      ledger.seekEvents.listen((SeekBackendEvent e) {
        events.add(e);
        t.onBackendEvent(e);
      });
      final SeekRequest r = t.begin(
        kind: SeekKind.plain,
        targetMs: 5000,
        fromMs: 0,
      );
      ledger.tagNextSeek(r);
      final int first = ledger.begin();
      final int second = ledger.begin();
      expect(events.single.outcome, SeekOutcome.superseded);
      expect(events.single.tag, same(r));
      expect(t.inFlight, isNull);
      ledger.done(id: first, ok: true);
      expect(events, hasLength(1), reason: '被顶替的那条的迟到回执不再收场');
      ledger.done(id: second, ok: true);
      expect(events.last.outcome, SeekOutcome.landed);
      expect(events.last.tag, isNull);
      await ledger.dispose();
    });
  });

  // libmpv 事件队列的归属规则（media_kit 补丁）。真 libmpv 的行为见
  // test/third_party/media_kit_seek_events_test.dart。
  group('NativeSeekPipeline', () {
    test('只认绝对 seek', () {
      expect(
        NativeSeekPipeline.absoluteSeekTargetMs(<String>[
          'seek',
          '12.3450',
          'absolute',
        ]),
        12345,
      );
      expect(
        NativeSeekPipeline.absoluteSeekTargetMs(<String>[
          'seek',
          '12.3450',
          'absolute+exact',
        ]),
        12345,
      );
      expect(
        NativeSeekPipeline.absoluteSeekTargetMs(<String>[
          'seek',
          '5',
          'relative',
        ]),
        isNull,
      );
      expect(
        NativeSeekPipeline.absoluteSeekTargetMs(<String>['frame-step']),
        isNull,
      );
    });

    test('受理 → SEEK → RESTART：落地归到这条命令', () {
      final NativeSeekPipeline p = NativeSeekPipeline();
      final int s = p.sent(12000);
      expect(p.replied(s, 0), isNull);
      p.seekStarted();
      final NativeSeekRestart r = p.restarted();
      expect(r.landed!.targetMs, 12000);
      expect(r.superseded, isEmpty);
      expect(
        p.restarted().landed,
        isNull,
        reason: '之后的重启（循环 / 相对 seek）不属于任何命令',
      );
    });

    test('受理之后、SEEK 之前到的 RESTART 属于上一次 seek', () {
      final NativeSeekPipeline p = NativeSeekPipeline();
      final int a = p.sent(6000);
      p.replied(a, 0);
      p.seekStarted();
      final int b = p.sent(18000);
      p.replied(b, 0);
      // 上一次 seek 的重启：b 的 SEEK 事件还没来。
      expect(p.restarted().landed!.serial, a);
      p.seekStarted();
      expect(p.restarted().landed!.serial, b);
    });

    test('排队的多条 seek 合并成一次：落地归最后受理的那条，更早的各收场一次（顶替）', () {
      final NativeSeekPipeline p = NativeSeekPipeline();
      final int a = p.sent(6000);
      final int b = p.sent(18000);
      final int c = p.sent(25000);
      p.replied(a, 0);
      p.replied(b, 0);
      p.replied(c, 0);
      p.seekStarted();
      final NativeSeekRestart r = p.restarted();
      expect(r.landed!.serial, c);
      expect(r.superseded.map((NativeSeekCommand x) => x.serial), <int>[a, b]);
      expect(p.disposed(), isEmpty, reason: '每条命令恰好收场一次，不留尾巴');
    });

    test('带身份的 seek 被随后不带身份的 seek 合并：在途记录按顶替收场（复审 must-fix）', () {
      // 进度条拖动途中的直发 seek、回前台重建解码链（refreshDecodeAfterResume）都不带
      // 身份。libmpv 把排队的 seek 合并后只为最后一条发 RESTART：更早那条带身份的命令
      // 若不单独收场，SeekTracker 里的记录永远在途（restore 不写进度、字幕钉在目标）。
      final NativeSeekPipeline p = NativeSeekPipeline();
      final _Live live = _Live();
      final SeekTracker t = SeekTracker(livePositionMs: live.read);
      final List<SeekSettlement> settled = <SeekSettlement>[];
      t.settled.listen(settled.add);
      final SeekRequest restore = t.begin(
        kind: SeekKind.restore,
        targetMs: 5000,
        fromMs: null,
      );
      final int a = p.sent(5000, tag: restore);
      expect(p.replied(a, 0), isNull);
      final int b = p.sent(1234);
      expect(p.replied(b, 0), isNull);
      p.seekStarted();
      final NativeSeekRestart r = p.restarted();
      for (final NativeSeekCommand c in r.superseded) {
        t.onBackendEvent(_backendEventOf(c.event(NativeSeekPhase.superseded)));
      }
      t.onBackendEvent(
        _backendEventOf(
          r.landed!.event(NativeSeekPhase.landed, positionMs: 1234),
        ),
      );
      expect(t.inFlight, isNull);
      expect(settled.single.request, same(restore));
      expect(settled.single.outcome, SeekOutcome.failed);
    });

    test('被拒 / 换片 / 销毁：报失败', () {
      final NativeSeekPipeline p = NativeSeekPipeline();
      final Object tag = Object();
      final int a = p.sent(5000, tag: tag);
      final NativeSeekEvent? rejected = p.replied(a, -12);
      expect(rejected!.phase, NativeSeekPhase.failed);
      expect(rejected.targetMs, 5000);
      expect(rejected.serial, a);
      expect(rejected.tag, same(tag));

      final int b = p.sent(7000);
      p.replied(b, 0);
      final List<NativeSeekEvent> aborted = p.fileChanged();
      expect(aborted.single.targetMs, 7000);
      p.seekStarted();
      expect(p.restarted().landed, isNull, reason: '换片后的重启不属于旧命令');

      p.sent(9000);
      expect(p.disposed().single.targetMs, 9000);
    });
  });
}

/// libmpv 补丁事件 → [SeekBackendEvent]（与 `NativeSeekEventSource` 同一映射）。
SeekBackendEvent _backendEventOf(NativeSeekEvent e) => SeekBackendEvent(
  switch (e.phase) {
    NativeSeekPhase.landed => SeekOutcome.landed,
    NativeSeekPhase.failed => SeekOutcome.failed,
    NativeSeekPhase.superseded => SeekOutcome.superseded,
  },
  tag: e.tag,
  positionMs: e.positionMs,
);

/// 测试替身：播放器此刻报的位置（可改写）。
final class _Live {
  int ms = 0;
  LivePositionMs read() => LivePositionMs(ms);
}
