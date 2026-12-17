// BUG-6227：Android 上点进 WebView 里的输入框时，引擎发 `viewFocused`，fork 必须把它
// 交给 PlatformViewLink，Flutter 焦点（连同文字输入的 client）才会离开原先持焦的
// Flutter 输入框。上游 flutter_inappwebview_android 漏传 onFocus，焦点一直停在 Flutter
// 输入框上，打的字进了 Flutter 输入框（真机：首页查词页弹窗里的内容内搜索框）。
//
// 这里不靠源码字符串：用真实的 AndroidInAppWebViewWidget 建平台视图，模拟引擎在
// `flutter/platform_views` 上发 `viewFocused`，断言 Flutter 输入框失焦、平台视图拿到焦点、
// 框架向引擎发了 `TextInput.setPlatformViewClient`。两种合成模式（HC / TLHC）都验。

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_inappwebview_android/flutter_inappwebview_android.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final bool hybrid in <bool>[true, false]) {
    testWidgets(
      'engine viewFocused moves Flutter focus and the text-input client to the '
      'WebView (useHybridComposition: $hybrid)',
      (WidgetTester tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        final List<int> createdViewIds = <int>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform_views,
          (MethodCall call) async {
            if (call.method == 'create') {
              createdViewIds.add(
                (call.arguments as Map<Object?, Object?>)['id']! as int,
              );
              // TLHC 的 create 回纹理 id；HC 不看返回值。
              return hybrid ? null : 0;
            }
            if (call.method == 'resize') {
              final Map<Object?, Object?> args =
                  call.arguments as Map<Object?, Object?>;
              return <String, Object?>{
                'width': args['width'],
                'height': args['height'],
              };
            }
            return null;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform_views,
            null,
          ),
        );
        final List<MethodCall> textInputCalls = <MethodCall>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.textInput,
          (MethodCall call) async {
            textInputCalls.add(call);
            return null;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.textInput,
            null,
          ),
        );

        final FocusNode fieldFocus = FocusNode(debugLabel: 'flutter field');
        addTearDown(fieldFocus.dispose);
        final AndroidInAppWebViewWidget webView = AndroidInAppWebViewWidget(
          AndroidInAppWebViewWidgetCreationParams(
            initialData: InAppWebViewInitialData(data: '<input>'),
            initialSettings: InAppWebViewSettings(useHybridComposition: hybrid),
          ),
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Material(
              child: Column(
                children: <Widget>[
                  TextField(focusNode: fieldFocus, autofocus: true),
                  SizedBox(
                    width: 300,
                    height: 300,
                    child: Builder(builder: webView.build),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump();
        expect(
          fieldFocus.hasFocus,
          isTrue,
          reason: 'precondition: the Flutter field holds focus',
        );
        expect(
          createdViewIds,
          hasLength(1),
          reason: 'the platform view was created',
        );
        textInputCalls.clear();

        // 引擎：WebView 拿到原生焦点（用户点了网页里的输入框）。
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          SystemChannels.platform_views.name,
          SystemChannels.platform_views.codec.encodeMethodCall(
            MethodCall('viewFocused', createdViewIds.single),
          ),
          (_) {},
        );
        await tester.pump();

        expect(
          fieldFocus.hasFocus,
          isFalse,
          reason: 'the Flutter field gave up focus',
        );
        final String? primary = FocusManager.instance.primaryFocus?.debugLabel;
        expect(
          primary,
          contains('PlatformView'),
          reason: 'the platform view node took focus',
        );
        expect(
          textInputCalls.map((MethodCall c) => c.method),
          contains('TextInput.setPlatformViewClient'),
          reason: 'the IME is handed to the WebView',
        );
      },
    );
  }
}
