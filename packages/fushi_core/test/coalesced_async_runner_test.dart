import 'dart:async';

import 'package:test/test.dart';
import 'package:fushi_core/fushi_core.dart';

void main() {
  group('CoalescedAsyncRunner (BUG-969)', () {
    test('空闲触发立即跑一趟', () async {
      int runs = 0;
      final CoalescedAsyncRunner<void> runner = CoalescedAsyncRunner(
        () async => runs++,
      );
      await runner.trigger();
      expect(runs, 1);
    });

    test('在飞期间的 N 次触发只合并成一趟补跑', () async {
      int runs = 0;
      final Completer<void> gate = Completer<void>();
      bool first = true;
      final CoalescedAsyncRunner<void> runner = CoalescedAsyncRunner(() async {
        runs++;
        if (first) {
          first = false;
          await gate.future; // 第一趟挂起，模拟慢 WebView 往返。
        }
      });
      final Future<void> inFlight = runner.trigger();
      expect(runner.isRunning, isTrue);
      // 拖动风暴：在飞期间连触发 10 次。
      for (int i = 0; i < 10; i++) {
        unawaited(runner.trigger());
      }
      gate.complete();
      await inFlight;
      // 第一趟 + 合并后的一趟补跑，绝不是 11 趟。
      expect(runs, 2);
      expect(runner.isRunning, isFalse);
    });

    test('补跑期间再触发会继续补跑（最终状态不丢）', () async {
      final List<Completer<void>> gates = <Completer<void>>[];
      int runs = 0;
      late CoalescedAsyncRunner<void> runner;
      runner = CoalescedAsyncRunner(() async {
        runs++;
        final Completer<void> gate = Completer<void>();
        gates.add(gate);
        await gate.future;
      });
      final Future<void> chain = runner.trigger();
      unawaited(runner.trigger()); // 置脏 → 会有第二趟。
      gates[0].complete();
      // 等第二趟真正启动后，在第二趟在飞期间再触发 → 第三趟。
      await Future<void>.delayed(Duration.zero);
      expect(runs, 2);
      unawaited(runner.trigger());
      gates[1].complete();
      await Future<void>.delayed(Duration.zero);
      expect(runs, 3);
      gates[2].complete();
      await chain;
      expect(runner.isRunning, isFalse);
    });

    test('动作抛异常后不卡死，后续触发仍可跑', () async {
      int runs = 0;
      final CoalescedAsyncRunner<void> runner = CoalescedAsyncRunner(() async {
        runs++;
        if (runs == 1) throw StateError('boom');
      });
      await expectLater(runner.trigger(), throwsStateError);
      expect(runner.isRunning, isFalse);
      await runner.trigger();
      expect(runs, 2);
    });
  });

  group('等待方与错误', () {
    test('在跑时再请求只补一轮；等待方都等到最后一轮', () async {
      int runs = 0;
      final List<Completer<void>> gates = <Completer<void>>[];
      final CoalescedAsyncRunner<void> runner = CoalescedAsyncRunner(() {
        runs++;
        final Completer<void> gate = Completer<void>();
        gates.add(gate);
        return gate.future;
      });
      final Future<void> a = runner.trigger();
      final Future<void> b = runner.trigger();
      final Future<void> c = runner.trigger();
      expect(runs, 1, reason: '同时只跑一轮');
      bool bDone = false;
      unawaited(b.then((_) => bDone = true));
      gates[0].complete();
      await Future<void>.delayed(Duration.zero);
      expect(runs, 2, reason: '跑的过程中来的两次请求合成一轮');
      expect(bDone, isFalse, reason: '补的那一轮没跑完，等待方不能先放行');
      gates[1].complete();
      await Future.wait(<Future<void>>[a, b, c]);
      expect(runs, 2);
      expect(runner.isRunning, isFalse);

      // 空闲后再请求是新的一轮。
      final Future<void> d = runner.trigger();
      expect(runs, 3);
      gates[2].complete();
      await d;
    });

    test('一轮抛错时期间来的请求照样补跑，等待方收到那个错误', () async {
      int runs = 0;
      final Completer<void> gate = Completer<void>();
      final CoalescedAsyncRunner<void> runner = CoalescedAsyncRunner(() async {
        runs++;
        if (runs == 1) {
          await gate.future;
          throw StateError('boom');
        }
      });
      final Future<void> a = runner.trigger();
      final Future<void> b = runner.trigger();
      gate.complete();
      await expectLater(a, throwsA(isA<StateError>()));
      await expectLater(b, throwsA(isA<StateError>()));
      expect(runs, 2, reason: '第一轮期间来的请求不能随它的错误一起丢掉');
      expect(runner.isRunning, isFalse);
    });

    test('一轮抛错：等待方收到错误，之后还能再跑', () async {
      int runs = 0;
      final CoalescedAsyncRunner<void> runner = CoalescedAsyncRunner(() async {
        runs++;
        if (runs == 1) throw StateError('boom');
      });
      await expectLater(runner.trigger(), throwsA(isA<StateError>()));
      await runner.trigger();
      expect(runs, 2);
    });
  });

  group('不丢触发（BUG-6454）', () {
    test('动作同步触发自己：不重入，结束后补一轮', () async {
      int runs = 0;
      int concurrent = 0;
      int maxConcurrent = 0;
      late final CoalescedAsyncRunner<void> runner;
      runner = CoalescedAsyncRunner(() async {
        runs++;
        concurrent++;
        if (concurrent > maxConcurrent) maxConcurrent = concurrent;
        if (runs == 1) unawaited(runner.trigger());
        await null;
        concurrent--;
      });
      await runner.trigger();
      expect(runs, 2);
      expect(maxConcurrent, 1);
    });

    test('从「动作完成」到「等待方恢复」的每个微任务点触发，都有一轮在它之后开始', () async {
      // 逐个微任务地挪动触发时机，扫过转空闲前后的整段收尾。
      for (int delay = 0; delay < 12; delay++) {
        final Completer<void> gate = Completer<void>();
        int runs = 0;
        final CoalescedAsyncRunner<void> runner = CoalescedAsyncRunner(
          () async {
            runs++;
            if (runs == 1) await gate.future;
          },
        );
        final Future<void> first = runner.trigger();
        gate.complete();
        for (int i = 0; i < delay; i++) {
          await null;
        }
        final int before = runs;
        final Future<void> second = runner.trigger();
        await Future.wait(<Future<void>>[first, second]);
        expect(runs, before + 1, reason: '微任务偏移 $delay');
        expect(runner.isRunning, isFalse);
        expect(runner.running, isNull);
      }
    });
  });
}
