import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_bridge_capability.dart';
import 'package:fushi/src/webview/webview_bridge_capability.dart';

import '../helpers/node_runtime.dart';

/// BUG-5635：EPUB 正文里的脚本 / `<meta refresh>` 不经真实点按就拉起外部浏览器 / 拨号。
///
/// * 导航判据（`shouldOverrideUrlLoading`）：没有平台确认的手势、或在子框架里的导航一律不交系统。
/// * 真实 Chrome 跑生产的文档起始网关 + 链接拦截：合成点击 / 直接 callHandler / 无输入调网关都到不了
///   秘密 handler；trusted 点击外链每次激活一次；键盘桥只认 trusted 按键；书外文档不装。
///   跑手：reader_bridge_capability_harness.mjs。
void main() {
  final NodeTestRuntime browserRuntime = NodeTestRuntime.probe(
    needsChrome: true,
  );

  group('readerNavigationVerdict', () {
    ReaderNavigationVerdict verdict(
      String url, {
      bool mainFrame = true,
      bool? gesture,
      bool navigating = false,
      bool external = false,
      bool resource = false,
    }) => readerNavigationVerdict(
      url: url,
      isForMainFrame: mainFrame,
      hasGesture: gesture,
      navigatingToChapter: navigating,
      isExternal: external,
      isReaderResource: resource,
    );

    test('没有确认手势的外链导航只取消（meta refresh / location= / tel:）', () {
      for (final bool? gesture in <bool?>[null, false]) {
        expect(
          verdict('https://evil.invalid/', gesture: gesture, external: true),
          ReaderNavigationVerdict.cancel,
        );
        expect(
          verdict('tel:123', gesture: gesture, external: true),
          ReaderNavigationVerdict.cancel,
        );
        // 换章加载还没落定时（旧实现在这里一律放行）同样不放行外链。
        expect(
          verdict(
            'https://evil.invalid/',
            gesture: gesture,
            navigating: true,
            external: true,
          ),
          ReaderNavigationVerdict.cancel,
        );
      }
    });

    test('主框架 + 平台确认的手势才交系统打开', () {
      expect(
        verdict('https://example.invalid/', gesture: true, external: true),
        ReaderNavigationVerdict.openExternal,
      );
    });

    test('子框架导航从不交系统、也不带阅读器换章', () {
      expect(
        verdict(
          'https://example.invalid/',
          mainFrame: false,
          gesture: true,
          external: true,
        ),
        ReaderNavigationVerdict.cancel,
      );
      expect(
        verdict('mailto:a@b.invalid', mainFrame: false, external: true),
        ReaderNavigationVerdict.cancel,
      );
      expect(
        verdict('intent://x', mainFrame: false),
        ReaderNavigationVerdict.cancel,
      );
      expect(
        verdict(
          'https://fushi.local/epub/ch2.xhtml',
          mainFrame: false,
          resource: true,
        ),
        ReaderNavigationVerdict.allow,
      );
      for (final String inert in <String>[
        'about:blank',
        'about:srcdoc',
        'data:text/html,x',
        'blob:https://fushi.local/1',
      ]) {
        expect(
          verdict(inert, mainFrame: false),
          ReaderNavigationVerdict.allow,
          reason: inert,
        );
      }
    });

    test('书内导航：换章加载放行，其余按书内链接解析（不交系统）', () {
      expect(
        verdict(
          'https://fushi.local/epub/ch2.xhtml',
          navigating: true,
          resource: true,
        ),
        ReaderNavigationVerdict.allow,
      );
      expect(
        verdict('https://fushi.local/epub/ch2.xhtml', resource: true),
        ReaderNavigationVerdict.followInternalLink,
      );
      expect(
        verdict('https://fushi.local/epub/ch2.xhtml', gesture: true),
        ReaderNavigationVerdict.followInternalLink,
      );
      expect(
        verdict('intent://x#Intent;end'),
        ReaderNavigationVerdict.followInternalLink,
      );
    });
  });

  group('readerLinkFromBridge', () {
    test('只认网关转来的对象；kind 不是 external 一律不许拉起外部应用', () {
      expect(readerLinkFromBridge(const <dynamic>[]), isNull);
      // 旧公开名的形状（裸字符串）不再被接受。
      expect(
        readerLinkFromBridge(const <dynamic>['https://evil.invalid/']),
        isNull,
      );
      expect(
        readerLinkFromBridge(const <dynamic>[
          <String, Object?>{'kind': 'external'},
        ]),
        isNull,
      );
      expect(
        readerLinkFromBridge(const <dynamic>[
          <String, Object?>{'kind': 'external', 'href': 'https://a.invalid/'},
        ]),
        (href: 'https://a.invalid/', mayOpenExternal: true),
      );
      for (final Object? kind in <Object?>['internal', null, 'EXTERNAL', 1]) {
        expect(
          readerLinkFromBridge(<dynamic>[
            <String, Object?>{'kind': kind, 'href': 'https://a.invalid/'},
          ])?.mayOpenExternal,
          isFalse,
          reason: '$kind',
        );
      }
    });
  });

  test('生成的网关：按章节前缀 + about:blank 装，秘密只在文档起始脚本里', () {
    final WebViewBridgeCapability cap = WebViewBridgeCapability();
    final String core = readerCapabilityScript(
      cap,
      chapterUrlPrefix: 'https://fushi.local/epub/',
    );
    expect(core, contains('var PREFIXES = ["https://fushi.local/epub/"];'));
    expect(core, contains('var armed = href === "about:blank";'));
    expect(core, contains(cap.secret));
    // spread 键盘桥：长按自动重复照交、不给页内控件让位（与此前 spread 页的键桥同口径）。
    expect(core, contains('var FORWARD_REPEATS = true;'));
    expect(core, contains('var YIELD_FOCUS = false;'));
    final String interceptor = readerLinkInterceptorJs(
      readerHost: 'fushi.local',
    );
    expect(interceptor, isNot(contains(cap.secret)));
    expect(
      readerSpreadBridgeKeysScript(const <String>['ArrowRight', 'Ctrl+KeyB']),
      "if (typeof window.__fushiReaderSetBridgeKeys === 'function') "
      'window.__fushiReaderSetBridgeKeys(["ArrowRight","Ctrl+KeyB"]);',
    );
  });

  test(
    '真实 Chrome：书内脚本到不了秘密 handler，trusted 点击 / 按键照常交宿主',
    skip: browserRuntime.skipReason,
    () async {
      final String node = browserRuntime.requireNode();
      final WebViewBridgeCapability cap = WebViewBridgeCapability();
      final NodeHarnessResult result = await runNodeHarness(
        node,
        'test/reader/reader_bridge_capability_harness.mjs',
        <String, Object>{
          'core': readerCapabilityScript(
            cap,
            chapterUrlPrefix: 'http://__ORIGIN__/epub/',
          ),
          'interceptor': readerLinkInterceptorJs(readerHost: '127.0.0.1'),
          'secret': cap.secret,
          'linkHandler': kReaderLinkHandler,
          'keyHandler': kReaderSpreadKeyHandler,
        },
        timeout: const Duration(seconds: 80),
      );
      expect(
        result.exitCode,
        0,
        reason: 'stdout:\n${result.stdout}\nstderr:\n${result.stderr}',
      );
      expect(result.stdout, contains('"ok":true'));
      expect(result.stdout, isNot(contains('"passed":0')));
    },
    timeout: const Timeout(Duration(seconds: 100)),
  );
}
