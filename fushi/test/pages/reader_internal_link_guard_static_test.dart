import 'package:test/test.dart';

import '../helpers/reader_engine_sources.dart';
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
  // 链接拦截在引擎模块 link_interceptor.js 里（BUG-6140：只转发 trusted 点击）。
  final String interceptor = readerEngineFile('link_interceptor');

  test(
    'reader setup script intercepts <a> clicks and forwards to onInternalLink',
    () {
      // 必须有一个 click 监听，命中 <a href> 时 preventDefault 并调 onInternalLink。
      expect(
        interceptor,
        contains("addEventListener('click'"),
        reason:
            '必须在 JS 层监听 click 以拦截链接（Windows fork 无 shouldOverrideUrlLoading）',
      );
      expect(
        interceptor,
        contains("closest('a[href]')"),
        reason: '只拦截 <a href> 元素上的点击',
      );
      expect(
        readerEngineFile('install'),
        contains('M.link_interceptor(C, K);'),
        reason: '引擎必须装链接拦截模块',
      );

      // 顺序：先阻止原生导航，再丢掉合成点击（BUG-6140），最后才转发给 Dart。
      final int preventIdx = interceptor.indexOf('e.preventDefault()');
      final int trustedIdx = interceptor.indexOf(
        'if (e.isTrusted !== true) return;',
      );
      final int forwardIdx = interceptor.indexOf(
        "fushiBridge.emit('onInternalLink'",
      );
      expect(preventIdx, isNonNegative);
      expect(trustedIdx, isNonNegative, reason: '合成点击不得转发');
      expect(forwardIdx, isNonNegative, reason: '把解析后的绝对 href 转发给 Dart');
      expect(preventIdx, lessThan(trustedIdx));
      expect(
        trustedIdx,
        lessThan(forwardIdx),
        reason: 'preventDefault 必须在转发 onInternalLink 之前',
      );
    },
  );

  test(
    'onInternalLink handler is registered and routes through shared resolver',
    () {
      expect(
        readerSource,
        contains('case ReaderInternalLink():'),
        reason: '必须注册 onInternalLink JS 处理器',
      );

      final String handler = _functionSource(
        readerSource,
        'case ReaderInternalLink():',
        'case ReaderTap():',
      );
      expect(
        handler,
        contains(
          '_handleInternalLinkUrl(\n          event.url,\n          activation: WebViewActivation.verified,',
        ),
        reason: 'onInternalLink 必须调用共享解析方法 _handleInternalLinkUrl',
      );
    },
  );

  test(
    '_handleInternalLinkUrl resolves internal link then jumps / navigates / external',
    () {
      final String fn = _functionSource(
        readerSource,
        '  Future<void> _handleInternalLinkUrl(',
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
      // BUG-6140：交系统之前只经单一判据（webview_escape_policy.dart）。
      final int policyIdx = fn.indexOf('webViewMayEscape(');
      expect(policyIdx, isNonNegative, reason: '拉起外部应用前必须经 webViewMayEscape');
      expect(policyIdx, lessThan(fn.indexOf('await _openExternalUrl(url)')));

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

  test('shouldOverrideUrlLoading delegates to the same shared resolver', () {
    final String fn = _functionSource(
      readerSource,
      'shouldOverrideUrlLoading: (controller, action) async {',
      'onLoadStop: (controller, url) async {',
    );
    expect(
      fn,
      contains('_handleInternalLinkUrl'),
      reason:
          'shouldOverrideUrlLoading（移动端 fallback）必须复用同一解析方法，'
          '避免两条路径行为分叉',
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
