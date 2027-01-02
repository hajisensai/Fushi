import 'package:flutter/services.dart';
import 'package:flutter_inappwebview_windows/flutter_inappwebview_windows.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel managerChannel = MethodChannel(
    'com.pichillilorenzo/flutter_inappwebview_manager',
  );

  late List<MethodCall> calls;

  setUp(() {
    calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(managerChannel, (MethodCall call) async {
          calls.add(call);
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(managerChannel, null);
  });

  test(
    'clearAllCache sends default args without webViewEnvironmentId',
    () async {
      await WindowsInAppWebViewController.static().clearAllCache();

      expect(calls, hasLength(1));
      expect(calls.single.method, 'clearAllCache');
      expect(calls.single.arguments, <String, dynamic>{
        'includeDiskFiles': true,
      });
    },
  );

  test('clearAllCache forwards includeDiskFiles: false', () async {
    await WindowsInAppWebViewController.static().clearAllCache(
      includeDiskFiles: false,
    );

    expect(calls, hasLength(1));
    expect(calls.single.method, 'clearAllCache');
    expect(calls.single.arguments, <String, dynamic>{
      'includeDiskFiles': false,
    });
  });

  test('clearAllCache forwards explicit webViewEnvironmentId', () async {
    final WindowsWebViewEnvironment env = WindowsWebViewEnvironment(
      const WindowsWebViewEnvironmentCreationParams(),
    );

    await WindowsInAppWebViewController.static().clearAllCache(
      webViewEnvironment: env,
    );

    expect(calls, hasLength(1));
    expect(calls.single.method, 'clearAllCache');
    expect(calls.single.arguments, <String, dynamic>{
      'includeDiskFiles': true,
      'webViewEnvironmentId': env.id,
    });
  });
}
