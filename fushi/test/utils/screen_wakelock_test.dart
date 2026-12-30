import 'dart:async';

import 'package:dbus/dbus.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/misc/screen_wakelock.dart';
import 'package:media_kit_video/wakelock.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

/// 真的 Linux 插件接一个记账的 `org.freedesktop.ScreenSaver`：[inhibitors] 就是系统此刻
/// 认的抑制请求，关完之后必须一个不剩。
class _ScreenSaver implements DBusRemoteObject {
  final Set<int> inhibitors = <int>{};
  final List<String> calls = <String>[];
  int _nextCookie = 1;

  /// 非 null 时每次调用都等它，造出「上一次还没回来又改了主意」。
  Completer<void>? gate;
  bool failing = false;

  /// 每次失败返回时叫一下。
  void Function()? onFailed;

  @override
  Future<DBusMethodSuccessResponse> callMethod(
    String? interface,
    String name,
    Iterable<DBusValue> values, {
    DBusSignature? replySignature,
    bool noReplyExpected = false,
    bool noAutoStart = false,
    bool allowInteractiveAuthorization = false,
  }) async {
    calls.add(name);
    await gate?.future;
    if (failing) {
      onFailed?.call();
      throw DBusMethodResponseException(
        DBusMethodErrorResponse('org.freedesktop.DBus.Error.ServiceUnknown'),
      );
    }
    if (name == 'Inhibit') {
      final int cookie = _nextCookie++;
      inhibitors.add(cookie);
      return DBusMethodSuccessResponse(<DBusValue>[DBusUint32(cookie)]);
    }
    inhibitors.remove(values.single.asUint32());
    return DBusMethodSuccessResponse();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _ScreenSaver screenSaver;

  setUp(() {
    PackageInfo.setMockInitialValues(
      appName: 'Fushi',
      packageName: 'app.fushi',
      version: '1',
      buildNumber: '1',
      buildSignature: '',
    );
    screenSaver = _ScreenSaver();
    wakelockPlusPlatformInstance = WakelockPlusLinuxPlugin(object: screenSaver);
    Wakelock.debugReset();
  });

  tearDown(Wakelock.debugReset);

  Future<void> settle() => pumpEventQueue();

  test('同一状态重复声明只申请一次，全部释放后系统里没有残留抑制', () async {
    final Wakelock a = Wakelock()..enable();
    final Wakelock b = Wakelock()..enable();
    a.enable();
    await settle();
    expect(screenSaver.inhibitors, hasLength(1));
    a.disable();
    await settle();
    expect(screenSaver.inhibitors, hasLength(1), reason: 'b 还要常亮');
    b.disable();
    await settle();
    expect(screenSaver.inhibitors, isEmpty);
    expect(screenSaver.calls, <String>['Inhibit', 'UnInhibit']);
  });

  test('申请还没回来就释放：回来之后立刻撤掉，不泄漏', () async {
    screenSaver.gate = Completer<void>();
    final Wakelock a = Wakelock()..enable();
    await settle();
    a.disable();
    a.enable();
    a.disable();
    await settle();
    expect(screenSaver.calls, <String>['Inhibit'], reason: '一次只有一个在途');
    screenSaver.gate!.complete();
    await settle();
    expect(screenSaver.inhibitors, isEmpty);
    expect(screenSaver.calls, <String>['Inhibit', 'UnInhibit']);
  });

  test('没有 ScreenSaver 服务时不抛错，下一次变化再试', () async {
    screenSaver.failing = true;
    final Wakelock a = Wakelock()..enable();
    await settle();
    expect(screenSaver.calls, <String>['Inhibit']);
    screenSaver.failing = false;
    final Wakelock b = Wakelock()..enable();
    await settle();
    expect(screenSaver.inhibitors, hasLength(1));
    a.disable();
    b.disable();
    await settle();
    expect(screenSaver.inhibitors, isEmpty);
  });

  test('失败的申请还在路上时又有人要：马上再试，不等下一次变化', () async {
    screenSaver
      ..failing = true
      ..gate = Completer<void>();
    final Wakelock a = Wakelock()..enable();
    await settle();
    final Wakelock b = Wakelock()..enable();
    final Completer<void> gate = screenSaver.gate!;
    screenSaver.gate = null;
    // 第一次调用失败返回，之后服务恢复。
    gate.complete();
    screenSaver.onFailed = () => screenSaver.failing = false;
    await settle();
    expect(screenSaver.inhibitors, hasLength(1));
    a.disable();
    b.disable();
    await settle();
    expect(screenSaver.inhibitors, isEmpty);
  });

  test('撤销失败之后再启用：先撤掉旧的，不泄漏', () async {
    final Wakelock a = Wakelock()..enable();
    await settle();
    screenSaver.failing = true;
    a.disable();
    await settle();
    expect(screenSaver.inhibitors, hasLength(1));
    screenSaver.failing = false;
    a.enable();
    await settle();
    expect(screenSaver.inhibitors, hasLength(1));
    a.disable();
    await settle();
    expect(screenSaver.inhibitors, isEmpty);
  });

  test('启动对齐：没人需要时也向平台说一次关', () async {
    final List<bool> told = <bool>[];
    wakelockPlusPlatformInstance = _Recording(told);
    syncScreenWakelockAtStartup();
    await settle();
    expect(told, <bool>[false]);
  });

  test('keepScreenAwakeWhile：抛错也释放，且不动别人的常亮', () async {
    final Wakelock reader = Wakelock()..enable();
    await expectLater(
      keepScreenAwakeWhile<void>(() async => throw StateError('import failed')),
      throwsStateError,
    );
    await settle();
    expect(screenSaver.inhibitors, hasLength(1));
    reader.disable();
    await settle();
    expect(screenSaver.inhibitors, isEmpty);
  });

  group('媒体会话跟着路由走', () {
    late GlobalKey<NavigatorState> navigator;

    Future<void> pumpApp(WidgetTester tester) async {
      navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        WidgetsApp(
          navigatorKey: navigator,
          color: const Color(0xFF000000),
          onGenerateRoute: (RouteSettings _) => _route(),
        ),
      );
    }

    testWidgets('开书再返回：没有残留', (WidgetTester tester) async {
      await pumpApp(tester);
      MediaSessionWakelock.holdUntilClosed(
        navigator.currentState!.push<void>(_route()),
        enable: true,
      );
      await tester.pumpAndSettle();
      expect(screenSaver.inhibitors, hasLength(1));
      navigator.currentState!.pop();
      await tester.pumpAndSettle();
      expect(screenSaver.inhibitors, isEmpty);
    });

    testWidgets('换卷替换路由：旧书收尾不会关掉新书的常亮', (WidgetTester tester) async {
      await pumpApp(tester);
      MediaSessionWakelock.holdUntilClosed(
        navigator.currentState!.push<void>(_route()),
        enable: true,
      );
      await tester.pumpAndSettle();
      MediaSessionWakelock.holdUntilClosed(
        navigator.currentState!.pushReplacement<void, void>(_route()),
        enable: true,
      );
      await tester.pumpAndSettle();
      expect(screenSaver.inhibitors, hasLength(1));
      navigator.currentState!.pop();
      await tester.pumpAndSettle();
      expect(screenSaver.inhibitors, isEmpty);
    });

    testWidgets('路由没经返回键就被移除，也会释放', (WidgetTester tester) async {
      await pumpApp(tester);
      final Route<void> route = _route();
      MediaSessionWakelock.holdUntilClosed(
        navigator.currentState!.push<void>(route),
        enable: true,
      );
      await tester.pumpAndSettle();
      navigator.currentState!.removeRoute(route);
      await tester.pumpAndSettle();
      expect(screenSaver.inhibitors, isEmpty);
    });

    testWidgets('设置开关只影响打开着的媒体', (WidgetTester tester) async {
      await pumpApp(tester);
      MediaSessionWakelock.setAll(enable: true);
      await tester.pumpAndSettle();
      expect(screenSaver.calls, isEmpty, reason: '设置页自己不需要常亮');
      MediaSessionWakelock.holdUntilClosed(
        navigator.currentState!.push<void>(_route()),
        enable: false,
      );
      await tester.pumpAndSettle();
      expect(screenSaver.inhibitors, isEmpty);
      MediaSessionWakelock.setAll(enable: true);
      await tester.pumpAndSettle();
      expect(screenSaver.inhibitors, hasLength(1));
      MediaSessionWakelock.setCurrent(enable: false);
      await tester.pumpAndSettle();
      expect(screenSaver.inhibitors, isEmpty);
      navigator.currentState!.pop();
      await tester.pumpAndSettle();
    });
  });
}

PageRoute<void> _route() => PageRouteBuilder<void>(
  pageBuilder: (BuildContext _, Animation<double> _, Animation<double> _) =>
      const SizedBox.expand(),
);

class _Recording extends WakelockPlusLinuxPlugin {
  _Recording(this.told) : super(object: _ScreenSaver());
  final List<bool> told;

  @override
  Future<void> toggle({required bool enable}) async => told.add(enable);

  @override
  Future<bool> get enabled async => told.isNotEmpty && told.last;
}
