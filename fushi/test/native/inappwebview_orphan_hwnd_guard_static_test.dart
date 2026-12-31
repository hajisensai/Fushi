import 'dart:io';

import 'package:test/test.dart';
import '../helpers/source_guard.dart';

/// TODO-904 native 源码守卫：WebView2 实例异步创建失败时孤儿 hwnd 必须被回收。
///
/// 根因：`in_app_webview_manager.cpp` 的 `createInAppWebView` 在 `:138 CreateWindowEx`
/// 先建一个 hwnd，再异步调 `createInAppWebViewEnv`。成功回调把 hwnd 接管进
/// InAppWebView（其析构 `~InAppWebView` 调 `DestroyWindow`）；但**异步失败回调**
/// （`else` 分支，`result_->Error("0", "Cannot create the InAppWebView instance!")`）
/// 从不构造 InAppWebView/CustomPlatformView → 该 hwnd 无人 `DestroyWindow` → 反复
/// 开关书时孤儿 hwnd 单调累积、耗尽资源 → 之后稳定抛 904（死亡螺旋）。
///
/// 修复：在该失败 `else` 分支就地 `DestroyWindow(hwnd)` 回收。
///
/// 守卫断言：失败分支（含 `"Cannot create the InAppWebView instance!"` 的 else）里
/// 出现 `DestroyWindow`。删掉即红。源码语料层是该 native 改动最强可落地的回归网
/// （ctest 需完整 WebView2 + 真窗口环境，CI 无法跑）。
void main() {
  String read(String rel) {
    final File f = File(rel);
    expect(f.existsSync(), isTrue, reason: '文件不存在：$rel');
    return f.readAsStringSync().replaceAll('\r\n', '\n');
  }

  test('createInAppWebView 异步失败分支回收孤儿 hwnd（DestroyWindow）', () {
    final String src = read(
      '../packages/flutter_inappwebview_windows/windows/in_app_webview/in_app_webview_manager.cpp',
    );

    // 904 失败文案出现两次：① 同步早退（!plugin，从未建 hwnd，no-op）；
    // ② 异步回调 else 分支（hwnd 已在 :138 建好但未接管 → 真正的孤儿泄漏点）。

    const String failLine =
        'result_->Error("0", "Cannot create the InAppWebView instance!");';
    final String code = maskComments(src);
    expect(methodBody(code, 'if (!plugin)'), contains(failLine));
    final String failure = RegExp(r'\belse\s*\{')
        .allMatches(maskCommentsAndStrings(code))
        .map((Match branch) => balancedBlockFrom(code, branch.start))
        .where((String body) => body.contains(failLine))
        .reduce((String a, String b) => a.length < b.length ? a : b);
    expect(
      failure.indexOf('DestroyWindow(hwnd);'),
      allOf(isNonNegative, lessThan(failure.indexOf(failLine))),
      reason: '异步失败分支须先回收未接管的 hwnd，再报告 904 错误',
    );
  });
}
