import 'package:test/test.dart';

import 'package:fushi/src/reader/reader_bridge_capability.dart';

import 'reader_fushi_page_source_corpus.dart';

void main() {
  // BUG-117: 书内跳转超链接点击「只加遮罩、不跳转」。根因（设备日志实证）=
  // flutter_inappwebview_windows fork 不触发 shouldOverrideUrlLoading，<a> 点击
  // 在 Windows 上直接原生导航，绕过分页导航 → _currentChapter 不更新 → onLoadStop
  // 把新页判为 stale 丢弃 → 阅读器卡死。根因修=在 JS 层捕获 <a> 点击、preventDefault、
  // 把绝对 href 转发给 Dart 的 onInternalLink，再走既有 resolveInternalLink + 分页
  // 导航（每个平台一致，不依赖平台特定回调）。WebView/JS 真行为真机不可单测，这里用
  // 源码扫描守卫锁住关键接线，防止静默回归。
  final String readerSource = readReaderPageSource();

  test(
    'reader setup script intercepts <a> clicks and forwards trusted ones through the gate',
    () {
      // BUG-5635：拦截脚本搬进 reader_bridge_capability.dart，正文引擎经插值装入。
      expect(
        readerSource,
        contains(
          'readerLinkInterceptorJs(readerHost: ReaderFushiSource.kHost)',
        ),
        reason: '正文引擎必须装链接拦截（Windows fork 点击不走 shouldOverrideUrlLoading）',
      );
      final String js = readerLinkInterceptorJs(readerHost: 'fushi.local');
      expect(
        js,
        contains("addEventListener('click'"),
        reason: '必须在 JS 层监听 click 以拦截链接',
      );
      expect(js, contains("closest('a[href]')"), reason: '只拦截 <a href> 元素上的点击');
      final int preventIdx = js.indexOf('e.preventDefault()');
      final int trustedIdx = js.indexOf('e.isTrusted !== true');
      final int forwardIdx = js.indexOf(
        "window.__fushiReaderGated('onInternalLink'",
      );
      expect(preventIdx, isNonNegative, reason: '必须 preventDefault 阻止原生导航');
      expect(trustedIdx, isNonNegative, reason: '合成点击不交宿主（BUG-5635）');
      expect(forwardIdx, isNonNegative, reason: '经网关转发绝对 href');
      expect(preventIdx, lessThan(trustedIdx), reason: '合成点击也要拦下默认导航');
      expect(trustedIdx, lessThan(forwardIdx));
      // 公开名一处都不许再调：书内脚本照抄就能绕过网关。
      expect(readerSource, isNot(contains("callHandler('onInternalLink'")));
      expect(js, isNot(contains('callHandler')));
    },
  );

  test(
    'onInternalLink handler is registered only under the secret name and routes through shared resolver',
    () {
      expect(
        readerSource,
        isNot(contains("handlerName: 'onInternalLink'")),
        reason: '公开名注册 = 书内脚本直接 callHandler 就能拉起外部浏览器',
      );
      final String handler = _functionSource(
        readerSource,
        'handlerName: _readerBridge.handlerName(kReaderLinkHandler)',
        "handlerName: 'onTap'",
      );
      expect(handler, contains('readerLinkFromBridge(args)'));
      expect(
        handler,
        contains('mayOpenExternal: link.mayOpenExternal'),
        reason: 'onInternalLink 必须调用共享解析方法 _handleInternalLinkUrl',
      );
      expect(handler, contains('_handleInternalLinkUrl('));
    },
  );

  test('the capability core is the first document-start user script', () {
    // 正文 WebView 那一份（歌词 WebView 也有 initialUserScripts，语料里可能排在前面）。
    final int body = readerSource.indexOf(
      "key: const ValueKey<String>('fushi_webview')",
    );
    expect(body, isNonNegative);
    final String scripts = _functionSource(
      readerSource.substring(body),
      'initialUserScripts: UnmodifiableListView<UserScript>(<UserScript>[',
      'initialSettings: InAppWebViewSettings(',
    );
    final int core = scripts.indexOf('readerCapabilityScript(');
    expect(core, isNonNegative);
    expect(
      core,
      lessThan(scripts.indexOf('window.onerror')),
      reason: '网关闭包要先于任何别的脚本抓原语',
    );
    expect(
      scripts,
      contains("chapterUrlPrefix: ReaderFushiSource.epubUrl('')"),
    );
  });

  test(
    '_handleInternalLinkUrl resolves internal link then jumps / navigates / external',
    () {
      final String fn = _functionSource(
        readerSource,
        '  Future<void> _handleInternalLinkUrl('
            '\n    String url, {\n    required bool mayOpenExternal,\n  }) async {',
        '  Future<void> _jumpToChapterAnchor(',
      );
      // 解析到内链 → 交给共用的「章号 + 章内锚」落地口；解析不到 → 交外链处理
      // （自家虚拟 host 在 _openExternalUrl 内被吞，不弹空白浏览器，见 BUG-097）。
      expect(fn, contains('resolveInternalLink'));
      expect(fn, contains('_jumpToChapterAnchor'));
      expect(fn, contains('_openExternalUrl'));

      final int anchorIdx = fn.indexOf('_jumpToChapterAnchor');
      final int externalIdx = fn.indexOf('_openExternalUrl');
      expect(anchorIdx, isNonNegative);
      // 内链分支必须在外链兜底之前。
      expect(anchorIdx, lessThan(externalIdx), reason: '内链导航必须先于外链兜底');
      // BUG-5635：外链兜底只在调用方确认了用户激活时才走。
      final int gateIdx = fn.indexOf('if (!mayOpenExternal) return;');
      expect(gateIdx, isNonNegative);
      expect(gateIdx, lessThan(fn.indexOf('await _openExternalUrl(url);')));

      // BUG-2385：三分支本身搬进了 _jumpToChapterAnchor（目录点击与内链共用同一个
      // 落地口）。同章带锚 → 原地跳；异章带锚 → 重载并跳；无锚 → 普通跳章。
      final String anchor = _functionSource(
        readerSource,
        '  Future<void> _jumpToChapterAnchor(',
        '  Future<void> _navigateToChapterWithFragment(',
      );
      expect(anchor, contains('_navigateToChapter(index, manual: true)'));
      expect(anchor, contains('_jumpToFragmentInPlace(fragment)'));
      expect(
        anchor,
        contains('_navigateToChapterWithFragment(index, fragment'),
      );
    },
  );

  test('shouldOverrideUrlLoading decides through readerNavigationVerdict', () {
    final String fn = _functionSource(
      readerSource,
      'shouldOverrideUrlLoading: (controller, action) async {',
      'onLoadStop: (controller, url) async {',
    );
    expect(fn, contains('readerNavigationVerdict('));
    expect(fn, contains('isForMainFrame: action.isForMainFrame'));
    expect(fn, contains('hasGesture: action.hasGesture'));
    expect(
      fn,
      contains('_handleInternalLinkUrl(url, mayOpenExternal: false)'),
      reason: '非手势导航只做书内跳转，避免两条路径行为分叉',
    );
    expect(fn, contains('_handleInternalLinkUrl(url, mayOpenExternal: true)'));
    // 唯一能放行外部打开的分支是 openExternal。
    expect(
      'mayOpenExternal: true'.allMatches(fn).length,
      1,
      reason: '只有 openExternal 判定可以拉起外部应用',
    );
    expect(
      fn,
      contains('declineWebViewNewWindow(controller, action)'),
      reason: 'window.open / target=_blank 一律不开窗（BUG-5635 / BUG-5639）',
    );
  });
}

String _functionSource(String source, String start, String end) {
  final int startIndex = source.indexOf(start);
  expect(startIndex, isNonNegative, reason: 'Missing start marker: $start');
  final int endIndex = source.indexOf(end, startIndex + start.length);
  expect(endIndex, isNonNegative, reason: 'Missing end marker: $end');
  return source.substring(startIndex, endIndex);
}
