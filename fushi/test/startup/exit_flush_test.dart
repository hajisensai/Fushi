import 'dart:async';
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/startup/exit_flush_registry.dart';

import '../helpers/dart_decl_ast.dart';
import '../pages/reader_fushi_page_source_corpus.dart';

bool hasExitFlushRegistration(String source) {
  return RegExp(
    r'ExitFlushRegistry\.instance\.register\s*\(\s*'
    r'_flushAllForProcessExit\s*,?\s*\)',
  ).hasMatch(source);
}

/// TODO-086 / BUG-192：桌面退出快杀（exit(0)）前必须 await flush 所有活跃页面尚未
/// 落库的阅读位置/统计/观看时长，否则进程一死这些 debounce/周期写就丢。本测试锁住
/// [ExitFlushRegistry] 的行为契约，以及 main.dart/reader/video 退出路径的源码结构
/// （守卫——纯运行时无法触达 windowManager / exit(0)）。
void main() {
  group('ExitFlushRegistry behaviour', () {
    setUp(() => ExitFlushRegistry.instance.clear());
    tearDown(() => ExitFlushRegistry.instance.clear());

    test('defer：一次性写也被 await，且跑完即清（不会在下次退出重跑）', () async {
      // 页面 dispose 结算出来的最后一笔（阅读位置 / 学习段）没有任何人能 await：
      // dispose 是同步的，在那里直接开事务就是一笔无人持有 future 的写，与随后的
      // db.close() 互等。改为 defer 到这里，与其余 flush 一起 await 一次。
      int ran = 0;
      ExitFlushRegistry.instance.defer(() async {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        ran++;
      });
      expect(ExitFlushRegistry.instance.deferredCount, 1);

      await ExitFlushRegistry.instance.flushAll();
      expect(ran, 1, reason: '退出路径必须 await 这笔写');
      expect(ExitFlushRegistry.instance.deferredCount, 0);

      await ExitFlushRegistry.instance.flushAll();
      expect(ran, 1, reason: '一次性：跑完即清，不会被下一次 flush 重跑');
    });

    test('defer 的一次性写在 clearCallbacks:false（Android 退后台）下同样清掉', () async {
      // 常驻回调属于仍活着的页面，退后台后要留着；defer 的属于已销毁的页面，
      // 跑完就该消失——否则回前台再退后台会把同一笔旧写重放一遍。
      int deferred = 0;
      int resident = 0;
      ExitFlushRegistry.instance.register(() async => resident++);
      ExitFlushRegistry.instance.defer(() async => deferred++);

      await ExitFlushRegistry.instance.flushAll(clearCallbacks: false);
      await ExitFlushRegistry.instance.flushAll(clearCallbacks: false);
      expect(resident, 2, reason: '常驻回调保留，两次都跑');
      expect(deferred, 1, reason: '一次性写只跑一次');
    });

    test('track：写在登记前已经发起，flushAll 等它结束，结束即摘掉', () async {
      int started = 0;
      bool done = false;
      Future<int> write() async {
        started++;
        await Future<void>.delayed(const Duration(milliseconds: 10));
        done = true;
        return 7;
      }

      final Future<int> result = ExitFlushRegistry.instance.track(write());
      expect(started, 1, reason: '当场写，不推迟到退出');
      await ExitFlushRegistry.instance.flushAll();
      expect(done, isTrue, reason: '退出路径必须等在途写');
      expect(await result, 7);
      expect(ExitFlushRegistry.instance.inFlightCount, 0);
      await ExitFlushRegistry.instance.flushAll();
      expect(started, 1, reason: '退出不重放');
    });

    test('track：写失败归发起方，退出照常；卡死的写有时限', () async {
      final Future<void> failing = ExitFlushRegistry.instance.track<void>(
        Future<void>.error(StateError('boom')),
      );
      final Future<void> check = expectLater(failing, throwsStateError);
      await ExitFlushRegistry.instance.flushAll();
      await check;

      ExitFlushRegistry.instance.track(Completer<void>().future);
      final Stopwatch sw = Stopwatch()..start();
      await ExitFlushRegistry.instance.flushAll();
      expect(
        sw.elapsed,
        lessThan(
          ExitFlushRegistry.perCallbackTimeout + const Duration(seconds: 1),
        ),
      );
    });

    test('flushAll awaits every registered callback', () async {
      bool a = false;
      bool b = false;
      ExitFlushRegistry.instance.register(() async {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        a = true;
      });
      ExitFlushRegistry.instance.register(() async {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        b = true;
      });

      await ExitFlushRegistry.instance.flushAll();

      expect(a, isTrue, reason: 'exit flush must await page-A pending write');
      expect(b, isTrue, reason: 'exit flush must await page-B pending write');
    });

    test('unregister removes a callback so it is not run on exit', () async {
      int runs = 0;
      final ExitFlushCallback cb = ExitFlushRegistry.instance.register(
        () async => runs++,
      );
      ExitFlushRegistry.instance.unregister(cb);

      await ExitFlushRegistry.instance.flushAll();

      expect(
        runs,
        0,
        reason: 'unregistered (disposed page) must not be flushed',
      );
    });

    test('a throwing callback does not abort the other callbacks', () async {
      bool other = false;
      ExitFlushRegistry.instance.register(() async => throw StateError('boom'));
      ExitFlushRegistry.instance.register(() async => other = true);

      // Must not throw — exit cleanup failure cannot block exit.
      await ExitFlushRegistry.instance.flushAll();

      expect(
        other,
        isTrue,
        reason: 'one source failing must not lose the others',
      );
    });

    test(
      'a stuck callback is bounded by perCallbackTimeout (does not hang exit)',
      () async {
        bool fast = false;
        // Never completes — simulates a wedged native flush.
        ExitFlushRegistry.instance.register(() => Completer<void>().future);
        ExitFlushRegistry.instance.register(() async => fast = true);

        final Stopwatch sw = Stopwatch()..start();
        await ExitFlushRegistry.instance.flushAll().timeout(
          ExitFlushRegistry.perCallbackTimeout + const Duration(seconds: 2),
        );
        sw.stop();

        expect(fast, isTrue);
        expect(
          sw.elapsed,
          lessThan(
            ExitFlushRegistry.perCallbackTimeout + const Duration(seconds: 1),
          ),
          reason: 'stuck source must be timed out, not block exit forever',
        );
      },
    );

    test(
      'flushAll clears the registry (no double-flush on a second call)',
      () async {
        int runs = 0;
        ExitFlushRegistry.instance.register(() async => runs++);
        await ExitFlushRegistry.instance.flushAll();
        await ExitFlushRegistry.instance.flushAll();
        expect(
          runs,
          1,
          reason: 'callbacks consumed once; second flush is a no-op',
        );
      },
    );

    test(
      'flushAll can retain callbacks for background lifecycle flushes',
      () async {
        int runs = 0;
        ExitFlushRegistry.instance.register(() async => runs++);

        await ExitFlushRegistry.instance.flushAll(clearCallbacks: false);
        await ExitFlushRegistry.instance.flushAll();

        expect(
          runs,
          2,
          reason:
              'Android pause/hidden flush must durably write active pages '
              'without unregistering their later process-exit flush',
        );
      },
    );
  });

  group(
    'source guard: main.dart desktop close = fast exit, not engine teardown',
    () {
      const String mainPath = 'lib/app_main.dart';
      final String main = File(mainPath).readAsStringSync();
      final DartSource mainAst = DartSource.library(mainPath);

      test('onWindowClose no longer synchronously tears down the engine', () {
        expect(
          main.contains('windowManager.destroy()'),
          isFalse,
          reason: 'destroy()串行逐插件拆引擎是几秒~十几秒卡顿根因；退出改 exit(0)',
        );
      });

      test('desktop close path flushes data, closes DB, then exit(0)', () {
        final int hookAt = main.indexOf('_flushAndExitForWindowClose() async');
        expect(
          hookAt,
          greaterThanOrEqualTo(0),
          reason: 'onWindowClose 必须走 flush+closeDB+exit 的快杀路径',
        );

        final int flushAt = main.indexOf(
          'ExitFlushRegistry.instance.flushAll()',
          hookAt,
        );
        // 锚点用 `.closeDatabase(`：退出路径要传 pipelineDrainTimeout，调用被
        // formatter 拆成多行，`appModel.closeDatabase()` 这个字面量已不存在
        // （indexOf 返回 -1，下面的顺序断言会变成拿 -1 比大小）。
        final int closeAt = main.indexOf('.closeDatabase(', hookAt);
        final int exitAt = main.indexOf(
          'platformServices.lifecycle.exitApp()',
          hookAt,
        );

        expect(
          flushAt,
          greaterThan(hookAt),
          reason: '退出前必须 flush 活跃页面 pending 进度/统计',
        );
        expect(
          closeAt,
          greaterThan(flushAt),
          reason: 'flush 之后 close database 做 WAL checkpoint 排空 pending 写',
        );
        expect(closeAt, isNot(-1), reason: '锚点失配会让上面的顺序断言恒真');
        expect(
          exitAt,
          greaterThan(closeAt),
          reason: '数据落库（flush+closeDB）之后才 exit(0)——顺序即数据完整性保证',
        );
      });

      test(
        'Bonsoir teardown on close uses the fast (background native stop) path',
        () {
          expect(
            main.contains('shutdownForExitFast()'),
            isTrue,
            reason: '退出切断 Bonsoir 事件源用 fast 变体（原生 stop 后台化）',
          );
          // 收紧后超时上限 1.5s（不再 3s 吃满）。
          expect(
            main.contains('milliseconds: 1500'),
            isTrue,
            reason: '根因B：Bonsoir 退出超时从 3s 收紧到 1.5s',
          );
        },
      );

      test('Android view events return before destructive detach cleanup', () {
        final FunctionBody lifecycleBody = mainAst.body(
          'didChangeAppLifecycleState',
        );
        // resumed 分支里另有 Android 专属的偏好重读（BUG-4289），所以不能取方法里第一个
        // `if (Platform.isAndroid)`：按 AST 找含 view lifecycle 交接的早返回块。
        final List<IfStatement> androidGuards = <IfStatement>[
          for (final IfStatement stmt in nodesOf<IfStatement>(lifecycleBody))
            if (sameCode(stmt.expression.toSource(), 'Platform.isAndroid') &&
                mainAst
                    .code(stmt)
                    .contains('_androidViewLifecycle.handleState(state)'))
              stmt,
        ];
        expect(androidGuards, hasLength(1));
        final String android = mainAst.code(androidGuards.single);
        expect(android, contains('_androidViewLifecycle.handleState(state)'));
        expect(android, contains('return;'));
        expect(android, isNot(contains('_flushAndCloseForLifecycleDetach')));
        expect(android, isNot(contains('closeDatabase')));
        expect(android, isNot(contains('_shutdownStarted')));
      });

      test(
        'non-Android detach fallback flushes before closing the database',
        () {
          final String body = mainAst.bodyCode(
            '_flushAndCloseForLifecycleDetach',
          );
          final int flushAt = body.indexOf(
            'ExitFlushRegistry.instance.flushAll()',
          );
          final int closeAt = body.indexOf('appModel.closeDatabase()');
          expect(
            flushAt,
            greaterThanOrEqualTo(0),
            reason: 'detached must flush registered reader/video callbacks',
          );
          expect(
            closeAt,
            greaterThan(flushAt),
            reason:
                'database close must follow flush so Drift/WAL drains after '
                'the final resume-position writes',
          );
        },
      );
    },
  );

  group('source guard: active pages register an exit flush', () {
    test('reader registers its exit flush in initState and unregisters', () {
      final String reader = readReaderPageSource();
      expect(
        hasExitFlushRegistration(reader),
        isTrue,
        reason: '阅读器活跃时必须登记退出 flush，否则退出丢最后进度/统计',
      );
      expect(
        reader.contains('ExitFlushRegistry.instance.unregister('),
        isTrue,
        reason: 'dispose 必须注销，避免对已销毁页面 flush',
      );
      // 退出 flush 不得依赖 WebView eval（退出期 WebView2 正在拆，eval 会挂死退出）。
      final DartSource readerAst = DartSource.library(
        'lib/src/pages/implementations/reader_fushi_page.dart',
      );
      final String body = readerAst.bodyCode('_flushAllForProcessExit');
      expect(
        body.contains('_syncPositionFromWebViewProgress'),
        isFalse,
        reason: '退出 flush 用 debounce 缓存值落库，不能 await WebView eval',
      );
    });

    test('video registers its exit flush in initState and unregisters', () {
      final String video = File(
        'lib/src/pages/implementations/video_fushi_page.dart',
      ).readAsStringSync();
      expect(
        hasExitFlushRegistration(video),
        isTrue,
        reason: '视频活跃时必须登记退出 flush（播放位置 + 观看统计）',
      );
      expect(
        video.contains('ExitFlushRegistry.instance.unregister('),
        isTrue,
        reason: 'dispose 必须注销',
      );
    });
  });
}
