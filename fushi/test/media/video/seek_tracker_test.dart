import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/seek_tracker.dart';
import 'package:media_kit/native_seek.dart';

/// 架构重构 H4：「这次 seek 落地了没有」的唯一记账处。
void main() {
  group('SeekTracker', () {
    test('在途：普通 / 恢复 seek 的位置调和成目标，跳句 seek 原样返回', () {
      final SeekTracker t = SeekTracker();
      t.begin(kind: SeekKind.plain, targetMs: 5000, fromMs: 1000);
      expect(t.inFlightTargetMs, 5000);
      expect(t.reconcile(1000), 5000);
      expect(t.peek(1125), 5000);

      t.begin(kind: SeekKind.restore, targetMs: 9000, fromMs: null);
      expect(t.isInFlight(SeekKind.restore), isTrue);
      expect(t.reconcile(0), 9000);

      t.begin(kind: SeekKind.cue, targetMs: 1820, fromMs: 300);
      expect(t.reconcile(300), 300, reason: '跳句的高亮由快照钉住，位置不改写');
    });

    test('没有拍数：不回报就一直在途', () {
      final SeekTracker t = SeekTracker();
      t.begin(kind: SeekKind.plain, targetMs: 5000, fromMs: 1000);
      for (int i = 0; i < 10000; i++) {
        expect(t.reconcile(1000 + i), 5000);
      }
      expect(t.inFlight, isNotNull);
    });

    test('落地：播放器位置流还没跟上时用后端报的落点顶着，跟上后原样', () {
      final SeekTracker t = SeekTracker();
      final List<SeekSettlement> settled = <SeekSettlement>[];
      t.settled.listen(settled.add);
      final SeekRequest r = t.begin(
        kind: SeekKind.plain,
        targetMs: 1500,
        fromMs: 9000,
      );
      t.onBackendEvent(
        SeekBackendEvent(landed: true, tag: r, positionMs: 1480),
        rawPositionMs: 9000,
      );
      expect(t.inFlight, isNull);
      expect(settled.single.outcome, SeekOutcome.landed);
      expect(settled.single.positionMs, 1480);
      // 暂停态：位置流还吐着跳转前的 9000（BUG-796 / BUG-3313）。
      expect(t.peek(9000), 1480);
      expect(t.reconcile(9000), 1480);
      expect(t.reconcile(9000), 1480);
      // 位置流更新了：从此原样，哪怕以后又回到 9000（逐帧 / 自然播放）。
      expect(t.reconcile(1480), 1480);
      expect(t.reconcile(9000), 9000);
    });

    test('不是在途那条请求的回报（更早一次 seek 的）被忽略', () {
      final SeekTracker t = SeekTracker();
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
      t.onBackendEvent(
        SeekBackendEvent(landed: true, tag: first, positionMs: 6000),
      );
      t.onBackendEvent(SeekBackendEvent(landed: false, tag: first));
      expect(t.inFlight, same(second));
    });

    test('按请求身份对账：目标相同的旧 seek 收场不冒领新记录（BUG-2731 换档路径）', () {
      // 远端流上 seek 到 5000 还在缓冲 → 按在途目标 5000 重开流：load 在 open 之前
      // 预登记 restore(5000)，这条记录没有对应命令。loadfile 让旧 seek 报失败，迟到的
      // 落地同理——目标毫秒数相同，但都不是这条记录的事件。
      final NativeSeekPipeline p = NativeSeekPipeline();
      final SeekTracker t = SeekTracker();
      void feed(NativeSeekEvent? e, {required bool landed}) {
        if (e == null) return;
        t.onBackendEvent(
          SeekBackendEvent(
            landed: landed,
            tag: e.tag,
            positionMs: e.positionMs,
          ),
        );
      }

      final SeekRequest plain = t.begin(
        kind: SeekKind.plain,
        targetMs: 5000,
        fromMs: 1000,
      );
      final int serial = p.sent(5000, tag: plain);
      feed(p.replied(serial, 0), landed: false);
      final SeekRequest restore = t.begin(
        kind: SeekKind.restore,
        targetMs: 5000,
        fromMs: null,
      );
      for (final NativeSeekEvent e in p.fileChanged()) {
        expect(e.targetMs, 5000);
        expect(e.tag, same(plain));
        feed(e, landed: false);
      }
      expect(t.inFlight, same(restore));
      expect(t.isInFlight(SeekKind.restore), isTrue);
      // 旧 seek 迟到的落地（落点要排队读 time-pos 才发）。
      t.onBackendEvent(
        SeekBackendEvent(landed: true, tag: plain, positionMs: 5000),
      );
      expect(t.inFlight, same(restore));
    });

    test('没有交给后端的记录：不带身份的事件收不了它', () {
      final SeekTracker t = SeekTracker();
      final SeekRequest restore = t.begin(
        kind: SeekKind.restore,
        targetMs: 5000,
        fromMs: null,
      );
      // 载入文件后的重新起播、没人认领的直发 seek：tag 为 null。
      t.onBackendEvent(const SeekBackendEvent(landed: true, positionMs: 5000));
      t.onBackendEvent(const SeekBackendEvent(landed: false));
      expect(t.inFlight, same(restore));
      t.abandon(restore);
      expect(t.inFlight, isNull);
    });

    test('失败 / 下发抛错 / 清空：各发一项收场，被顶替的记录不能再作废新记录', () {
      final SeekTracker t = SeekTracker();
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
      expect(t.inFlightTargetMs, 2);
      t.onBackendEvent(SeekBackendEvent(landed: false, tag: second));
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
      expect(p.restarted()!.targetMs, 12000);
      expect(p.restarted(), isNull, reason: '之后的重启（循环 / 相对 seek）不属于任何命令');
    });

    test('受理之后、SEEK 之前到的 RESTART 属于上一次 seek', () {
      final NativeSeekPipeline p = NativeSeekPipeline();
      final int a = p.sent(6000);
      p.replied(a, 0);
      p.seekStarted();
      final int b = p.sent(18000);
      p.replied(b, 0);
      // 上一次 seek 的重启：b 的 SEEK 事件还没来。
      expect(p.restarted()!.serial, a);
      p.seekStarted();
      expect(p.restarted()!.serial, b);
    });

    test('排队的多条 seek 合并成一次：落地归最后受理的那条', () {
      final NativeSeekPipeline p = NativeSeekPipeline();
      final int a = p.sent(6000);
      final int b = p.sent(18000);
      final int c = p.sent(25000);
      p.replied(a, 0);
      p.replied(b, 0);
      p.replied(c, 0);
      p.seekStarted();
      expect(p.restarted()!.serial, c);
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
      expect(p.restarted(), isNull, reason: '换片后的重启不属于旧命令');

      p.sent(9000);
      expect(p.disposed().single.targetMs, 9000);
    });
  });
}
