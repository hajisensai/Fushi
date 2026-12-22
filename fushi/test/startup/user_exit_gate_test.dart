// 反馈 _WYL9ysVGs：导入牌组时误关窗口没有确认。退出前问一句的闸门与「进行中的不可
// 中断任务」登记点。
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/srs/srs_import_task.dart';
import 'package:fushi/src/startup/uninterruptible_tasks.dart';
import 'package:fushi/src/startup/user_exit_gate.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi_engine/srs/apkg/srs_apkg_import.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/source_guard.dart';

const Key _quit = ValueKey<String>('exit-guard-quit');
const Key _stay = ValueKey<String>('exit-guard-stay');

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  group('登记点', () {
    test('run 成功与抛错都撤销登记', () async {
      final UninterruptibleTaskRegistry tasks = UninterruptibleTaskRegistry();
      final Completer<int> body = Completer<int>();
      final Future<int> ok = tasks.run(
        UninterruptibleTaskKind.dictionaryImport,
        () => body.future,
      );
      expect(tasks.hasActive, isTrue);
      body.complete(3);
      expect(await ok, 3);
      expect(tasks.hasActive, isFalse);

      await expectLater(
        tasks.run<void>(
          UninterruptibleTaskKind.dictionaryImport,
          () async => throw StateError('x'),
        ),
        throwsStateError,
      );
      expect(tasks.hasActive, isFalse);
    });

    test('同种类各算各的，end 可重复调', () {
      final UninterruptibleTaskRegistry tasks = UninterruptibleTaskRegistry();
      final UninterruptibleTask a = tasks.begin(
        UninterruptibleTaskKind.deckImport,
      );
      tasks.begin(UninterruptibleTaskKind.deckImport);
      tasks.end(a);
      tasks.end(a);
      expect(tasks.active, hasLength(1));
    });

    test('牌组导入从排队登记到结束：完成、失败、排队中取消都撤销', () async {
      final UninterruptibleTaskRegistry tasks = UninterruptibleTaskRegistry();
      final SrsImportController controller = SrsImportController(
        onDataChanged: () {},
        exitGuard: tasks,
      );
      addTearDown(controller.dispose);
      final Completer<SrsImportReport> first = Completer<SrsImportReport>();
      final SrsImportTask running = controller.enqueueJob(
        displayName: 'a.apkg',
        job: (_, _) => first.future,
      );
      final SrsImportTask failing = controller.enqueueJob(
        displayName: 'b.apkg',
        job: (_, _) async => throw StateError('bad package'),
      );
      final SrsImportTask queued = controller.enqueueJob(
        displayName: 'c.apkg',
        job: (_, _) async => SrsImportReport(),
      );
      expect(tasks.active.map((UninterruptibleTask t) => t.name), <String>[
        'a.apkg',
        'b.apkg',
        'c.apkg',
      ]);
      await controller.cancel(queued);
      await pumpEventQueue();
      expect(tasks.active, hasLength(2));
      first.complete(SrsImportReport());
      await running.result;
      await expectLater(failing.result, throwsStateError);
      await pumpEventQueue();
      expect(tasks.hasActive, isFalse);
    });
  });

  for (final bool glass in <bool>[false, true]) {
    group(glass ? '确认框（Apple）' : '确认框（MD3）', () {
      late UninterruptibleTaskRegistry tasks;
      late GlobalKey<NavigatorState> navigator;
      late int reveals;
      late UserExitGate gate;

      setUp(() {
        tasks = UninterruptibleTaskRegistry();
        navigator = GlobalKey<NavigatorState>();
        reveals = 0;
        gate = UserExitGate(
          promptContext: () => navigator.currentContext,
          revealWindow: () async => reveals++,
          tasks: tasks,
        );
      });

      Future<void> pumpApp(WidgetTester tester) => tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            navigatorKey: navigator,
            theme: buildFushiThemeData(
              scheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
              textTheme: Typography.material2021().black,
              glass: FushiGlassMaterial.off,
              glassDesign: glass,
            ),
            builder: (BuildContext context, Widget? child) =>
                FushiGlassScope(child: child!),
            home: const Scaffold(body: SizedBox.expand()),
          ),
        ),
      );

      testWidgets('没有任务：不弹、不动窗口，直接放行', (WidgetTester tester) async {
        await pumpApp(tester);
        expect(await gate.confirm(), isTrue);
        expect(reveals, 0);
      });

      testWidgets('导入中：说明会中断；选「继续导入」不退出，选「仍要退出」放行', (
        WidgetTester tester,
      ) async {
        await pumpApp(tester);
        tasks.begin(UninterruptibleTaskKind.deckImport, name: 'core.apkg');
        Future<bool> answer = gate.confirm();
        await tester.pumpAndSettle();
        expect(reveals, 1, reason: '窗口可能藏在托盘里，先带回来');
        expect(find.text(t.exit_guard_message_import), findsOneWidget);
        expect(find.textContaining('core.apkg'), findsOneWidget);
        expect(find.text(t.exit_guard_keep_import), findsOneWidget);
        await tester.tap(find.byKey(_stay));
        await tester.pumpAndSettle();
        expect(await answer, isFalse);

        answer = gate.confirm();
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(_quit));
        await tester.pumpAndSettle();
        expect(await answer, isTrue);
      });

      testWidgets('回车落在「继续」上', (WidgetTester tester) async {
        await pumpApp(tester);
        tasks.begin(UninterruptibleTaskKind.deckImport);
        final Future<bool> answer = gate.confirm();
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(await answer, isFalse);
      });

      testWidgets('不全是导入时说「继续等待」', (WidgetTester tester) async {
        await pumpApp(tester);
        tasks
          ..begin(UninterruptibleTaskKind.dictionaryImport)
          ..begin(UninterruptibleTaskKind.backupRestore);
        final Future<bool> answer = gate.confirm();
        await tester.pumpAndSettle();
        expect(find.text(t.exit_guard_message_task), findsOneWidget);
        expect(find.text(t.exit_guard_keep_task), findsOneWidget);
        await tester.tap(find.byKey(_stay));
        await tester.pumpAndSettle();
        expect(await answer, isFalse);
      });

      testWidgets('框开着时再关一次：不叠框、不退出', (WidgetTester tester) async {
        await pumpApp(tester);
        tasks.begin(UninterruptibleTaskKind.deckImport);
        final Future<bool> answer = gate.confirm();
        await tester.pumpAndSettle();
        expect(await gate.confirm(), isFalse);
        await tester.pumpAndSettle();
        expect(find.byKey(_quit), findsOneWidget);
        expect(reveals, 2);
        await tester.tap(find.byKey(_stay));
        await tester.pumpAndSettle();
        expect(await answer, isFalse);
      });

      testWidgets('任务在框开着时跑完：就地说明，由用户决定', (WidgetTester tester) async {
        await pumpApp(tester);
        final UninterruptibleTask task = tasks.begin(
          UninterruptibleTaskKind.deckImport,
        );
        final Future<bool> answer = gate.confirm();
        await tester.pumpAndSettle();
        tasks.end(task);
        await tester.pumpAndSettle();
        expect(find.text(t.exit_guard_done), findsOneWidget);
        await tester.tap(find.byKey(_quit));
        await tester.pumpAndSettle();
        expect(await answer, isTrue);
      });

      testWidgets('整个界面被换掉（备份导入接管）：框没了也不会把退出锁死', (WidgetTester tester) async {
        await pumpApp(tester);
        tasks.begin(UninterruptibleTaskKind.deckImport);
        final Future<bool> answer = gate.confirm();
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
        expect(await answer, isFalse);
        // 没有能弹框的界面：不拦退出。
        expect(await gate.confirm(), isTrue);
      });
    });
  }

  group('接线（源码守卫）', () {
    String read(String path) =>
        File(path).readAsStringSync().replaceAll('\r\n', '\n');
    final String main = read('lib/main.dart');

    test('用户发起的退出都过闸门，退出链只剩闸门后面的两个调用点', () {
      final String code = maskComments(main);
      expect(
        RegExp(r'await _flushAndExitForWindowClose\(\)').allMatches(code),
        hasLength(2),
        reason: '新的退出入口要走 _exitForWindowClose，不能直接进退出链',
      );
      expect(
        methodBody(main, 'Future<void> _exitForWindowClose('),
        contains('_userExitGate.confirm()'),
      );
      expect(
        methodBody(main, 'Future<AppExitResponse> _handleExitRequested('),
        allOf(
          contains('_userExitGate.confirm()'),
          contains('WindowCaptionChannel.isSystemSessionEnding()'),
          contains('AppExitResponse.cancel'),
        ),
      );
      expect(
        methodBody(main, 'void onWindowClose()'),
        contains('takeUserCloseGesture()'),
        reason: '安装器 / taskkill 的裸 WM_CLOSE 不能弹框',
      );
    });

    test('接管整个界面的两个遮罩各自带能弹框的 Navigator', () {
      expect(
        'navigatorKey: _takeoverNavigatorKey,'.allMatches(main),
        hasLength(2),
      );
    });

    test('Windows：SC_CLOSE 在交给 window_manager 之前先告诉 Dart 是用户关的', () {
      final String cpp = read('windows/runner/flutter_window.cpp');
      final String body = cpp.substring(
        cpp.indexOf('FlutterWindow::MessageHandler('),
      );
      final int gesture = body.indexOf('InvokeMethod("onUserCloseGesture"');
      expect(gesture, greaterThan(body.indexOf('HideToTray()')));
      expect(gesture, lessThan(body.indexOf('HandleTopLevelWindowProc(')));
    });

    test('macOS：退出原因在交给引擎之前记下', () {
      final String swift = maskComments(read('macos/Runner/AppDelegate.swift'));
      final int record = swift.indexOf('systemSessionEnding =\n');
      expect(record, greaterThan(0));
      expect(
        swift.indexOf('super.applicationShouldTerminate(sender)'),
        greaterThan(record),
      );
    });

    test('每个任务种类都有执行体登记', () {
      final String sources = Directory('lib/src')
          .listSync(recursive: true)
          .whereType<File>()
          .where((File f) => f.path.endsWith('.dart'))
          .where(
            (File f) => !f.path.replaceAll(r'\', '/').contains('/startup/'),
          )
          .map((File f) => f.readAsStringSync())
          .where((String s) => s.contains('UninterruptibleTaskRegistry'))
          .join('\n');
      for (final UninterruptibleTaskKind kind
          in UninterruptibleTaskKind.values) {
        expect(
          sources,
          contains('UninterruptibleTaskKind.${kind.name}'),
          reason: '$kind 没人登记，退出时不会提醒',
        );
      }
    });
  });
}
