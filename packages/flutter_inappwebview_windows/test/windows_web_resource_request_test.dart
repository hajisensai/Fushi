import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_inappwebview_platform_interface/flutter_inappwebview_platform_interface.dart';
import 'package:flutter_inappwebview_windows/src/in_app_webview/in_app_webview_controller.dart';
import 'package:flutter_inappwebview_windows/src/in_app_webview/windows_web_resource_request.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../fushi/test/helpers/source_mask.dart';

String _nativeSource(String path) =>
    maskComments(File(path).readAsStringSync());

/// BUG-6139: WebView2 `WebResourceRequested` requests used to reach Dart with
/// `isForMainFrame: true` no matter what they were (hard-coded in
/// `windows/types/web_resource_request.cpp`), and without any resource type.
/// The native side now sends the real main-frame flag (MainFrameRequestTracker,
/// C++ test `windows/test/main_frame_request_tracker_test.cpp`) plus WebView2's
/// ResourceContext; these tests pin the Dart half of that contract.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('WindowsWebResourceRequest.fromMap', () {
    test('decodes the native map, including the resource context', () {
      final WindowsWebResourceRequest request =
          WindowsWebResourceRequest.fromMap(<String, dynamic>{
            'url': 'https://ads.example.com/frame.html',
            'method': 'GET',
            'headers': <String, String>{'Referer': 'https://news.test/'},
            'isForMainFrame': false,
            'isRedirect': null,
            'hasGesture': null,
            'resourceContext': 'document',
          })!;
      expect(request.url.toString(), 'https://ads.example.com/frame.html');
      expect(request.method, 'GET');
      expect(request.headers, <String, String>{
        'Referer': 'https://news.test/',
      });
      expect(request.isForMainFrame, isFalse);
      expect(request.isRedirect, isNull);
      expect(request.hasGesture, isNull);
      expect(request.resourceContext, WindowsWebResourceContext.document);
      expect(request.toMap()['resourceContext'], 'document');
    });

    test('main-frame document carries the navigation flags', () {
      final WindowsWebResourceRequest request =
          WindowsWebResourceRequest.fromMap(<String, dynamic>{
            'url': 'https://news.test/',
            'isForMainFrame': true,
            'isRedirect': true,
            'hasGesture': false,
            'resourceContext': 'document',
          })!;
      expect(request.isForMainFrame, isTrue);
      expect(request.isRedirect, isTrue);
      expect(request.hasGesture, isFalse);
    });

    test('missing or unknown context decodes to null', () {
      expect(
        WindowsWebResourceRequest.fromMap(<String, dynamic>{
          'url': 'https://a.test/',
        })!.resourceContext,
        isNull,
      );
      expect(
        WindowsWebResourceRequest.fromMap(<String, dynamic>{
          'url': 'https://a.test/',
          'resourceContext': 'somethingNew',
        })!.resourceContext,
        isNull,
      );
      expect(WindowsWebResourceRequest.fromMap(null), isNull);
    });
  });

  test('wire names match webResourceContextName in the native code', () {
    final String cpp = _nativeSource('windows/types/web_resource_request.cpp');
    final int start = cpp.indexOf('webResourceContextName(COREWEBVIEW2');
    expect(start, isNonNegative);
    final String body = cpp.substring(start, cpp.indexOf('\n  }\n', start));
    final Map<String, String> nativeNames = <String, String>{
      for (final RegExpMatch m in RegExp(
        r'case (COREWEBVIEW2_WEB_RESOURCE_CONTEXT_\w+):\s*return "(\w+)";',
      ).allMatches(body))
        m.group(1)!: m.group(2)!,
    };
    // Every WebView2 context except the ALL filter value (16 in SDK 1.0.2792.45).
    expect(nativeNames, hasLength(16));
    expect(
      nativeNames.keys,
      isNot(contains('COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL')),
    );
    expect(
      nativeNames.values.toSet(),
      WindowsWebResourceContext.values
          .map((WindowsWebResourceContext c) => c.wireName)
          .toSet(),
    );
  });

  test('native WebResourceRequest no longer hard-codes the main frame', () {
    final String cpp = _nativeSource('windows/types/web_resource_request.cpp');
    expect(
      RegExp(r'isForMainFrame\s*=\s*true').hasMatch(cpp),
      isFalse,
      reason:
          'the frame of a WebResourceRequested request comes from '
          'MainFrameRequestTracker, never a constant',
    );
    expect(cpp, contains('mainFrameRequests.Classify('));
    expect(cpp, contains('isForMainFrame = frameInfo.isForMainFrame;'));
    final String header = _nativeSource('windows/types/web_resource_request.h');
    expect(
      RegExp(
        r'WebResourceRequest\(wil::com_ptr<ICoreWebView2WebResourceRequest> \w+,\s*'
        r'COREWEBVIEW2_WEB_RESOURCE_CONTEXT \w+, MainFrameRequestTracker& \w+\);',
      ).hasMatch(header),
      isTrue,
      reason:
          'the only way to build a request from WebView2 must go through '
          'the tracker',
    );
    final String webView = _nativeSource(
      'windows/in_app_webview/in_app_webview.cpp',
    );
    expect(webView, contains('mainFrameRequests_.OnNavigationStarting('));
    expect(webView, contains('mainFrameRequests_.OnNavigationCompleted('));
  });

  group('controller dispatch', () {
    test(
      'shouldInterceptRequest receives a WindowsWebResourceRequest',
      () async {
        final List<WebResourceRequest> received = <WebResourceRequest>[];
        final WindowsInAppWebViewController controller =
            WindowsInAppWebViewController(
              WindowsInAppWebViewControllerCreationParams(
                id: 'bug6139',
                webviewParams: PlatformInAppWebViewWidgetCreationParams(
                  shouldInterceptRequest:
                      (dynamic controller, WebResourceRequest request) async {
                        received.add(request);
                        return null;
                      },
                ),
              ),
            );
        final Object? reply = await controller.handleMethod(
          const MethodCall('shouldInterceptRequest', <String, dynamic>{
            'url': 'https://ads.example.com/a.png',
            'method': 'GET',
            'headers': null,
            'isForMainFrame': false,
            'isRedirect': null,
            'hasGesture': null,
            'resourceContext': 'image',
          }),
        );
        expect(reply, isNull);
        expect(received, hasLength(1));
        final WebResourceRequest request = received.single;
        expect(request, isA<WindowsWebResourceRequest>());
        expect(request.isForMainFrame, isFalse);
        expect(
          (request as WindowsWebResourceRequest).resourceContext,
          WindowsWebResourceContext.image,
        );
      },
    );
  });
}
