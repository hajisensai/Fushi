import 'dart:io';

import 'package:test/test.dart';

/// BUG-5633：Windows fork 的 NewWindowRequested deferral 必须有确定的完成者。
///
/// Dart `onCreateWindow` 答 true（已处理）却不建窗时（卡面 BUG-5627 恒如此），以前 deferral
/// 永不 `Complete()`、`windowWebViews[windowId]` 一直挂着。修法是所有权：表项持有 deferral，
/// 析构即按「已处理、无新窗口」完成；发起方 WebView 记下自己发出的 windowId，析构时清掉仍
/// 挂着的。本机没有 MSVC，C++ 由 CI 编译；这里守住结构不回退。
const String _root = '../packages/flutter_inappwebview_windows/windows';

String _read(String rel) {
  final File f = File('$_root/$rel');
  expect(f.existsSync(), isTrue, reason: '$rel not found');
  return f.readAsStringSync();
}

String _between(String src, String start, String end) {
  final int a = src.indexOf(start);
  expect(a, greaterThanOrEqualTo(0), reason: '$start not found');
  final int b = src.indexOf(end, a + start.length);
  expect(b, greaterThan(a), reason: '$start must be bounded by $end');
  return src.substring(a, b);
}

void main() {
  test('表项持有 deferral：complete 只完成一次，析构兜底取消开窗', () {
    final String h = _read('types/new_window_requested_args.h');
    final String cpp = _read('types/new_window_requested_args.cpp');
    expect(h, contains('void complete(ICoreWebView2* newWindow);'));
    expect(h, contains('~NewWindowRequestedArgs();'));
    expect(h, isNot(contains('~NewWindowRequestedArgs() = default;')));
    final String dtor = _between(
      cpp,
      'NewWindowRequestedArgs::~NewWindowRequestedArgs()',
      '}',
    );
    expect(dtor, contains('complete(nullptr);'));
    final String complete = _between(
      cpp,
      'void NewWindowRequestedArgs::complete(ICoreWebView2* newWindow)',
      'deferral = nullptr;',
    );
    expect(complete, contains('if (!deferral) {'));
    expect(complete, contains('put_Handled(TRUE)'));
    expect(complete, contains('deferral->Complete()'));
  });

  test('发起方记下自己发出的 windowId，析构时完成仍挂着的', () {
    final String h = _read('in_app_webview/in_app_webview.h');
    final String cpp = _read('in_app_webview/in_app_webview.cpp');
    expect(h, contains('std::vector<int64_t> pendingNewWindowIds_;'));
    final String handler = _between(
      cpp,
      'add_NewWindowRequested(',
      'channelDelegate->onCreateWindow(',
    );
    expect(handler, contains('trackPendingNewWindow(windowId);'));
    // 缺省行为经表项完成，lambda 不再自己攥着 deferral / args。
    expect(handler, contains('completePendingNewWindow(windowId);'));
    expect(handler, isNot(contains('deferral->Complete()')));
    final String dtor = _between(
      cpp,
      'InAppWebView::~InAppWebView()',
      'remove_WebResourceRequested',
    );
    expect(dtor, contains('completePendingNewWindow(windowId);'));
    expect(dtor, contains('pendingNewWindowIds_.clear();'));
  });

  test('app 建窗认领路径经表项完成并删表项', () {
    final String mgr = _read('in_app_webview/in_app_webview_manager.cpp');
    expect(mgr, contains('->complete(inAppWebView->webView.get());'));
    expect(mgr, isNot(contains('windowWebViewArgs->deferral->Complete()')));
  });

  // BUG-5639：「已处理、不建窗」不能等到打开方销毁才完成——WebView2 把打开方的 `window.open`
  // 挂到 deferral 完成为止。app 经 `declineWebViewNewWindow` 调这个通道方法立即完成。
  test('拒绝新窗口：通道方法立即完成表项并忘掉 windowId', () {
    final String h = _read('in_app_webview/in_app_webview.h');
    expect(h, contains('void declineNewWindow(const int64_t windowId);'));
    final String cpp = _read('in_app_webview/in_app_webview.cpp');
    final String decline = _between(
      cpp,
      'void InAppWebView::declineNewWindow(',
      'void InAppWebView::completePendingNewWindow(',
    );
    expect(decline, contains('completePendingNewWindow(windowId);'));
    expect(decline, contains('pendingNewWindowIds_.erase('));
    final String delegate = _read(
      'in_app_webview/webview_channel_delegate.cpp',
    );
    final String method = _between(
      delegate,
      'string_equals(methodName, "declineNewWindow")',
      'else if',
    );
    expect(method, contains('webView->declineNewWindow('));
    expect(method, contains('"windowId"'));
    final String dart = File(
      '../packages/flutter_inappwebview_windows/lib/src/in_app_webview/'
      'in_app_webview_controller.dart',
    ).readAsStringSync();
    expect(dart, contains('Future<void> declineNewWindow(int windowId)'));
    expect(dart, contains("invokeMethod('declineNewWindow'"));
  });
}
