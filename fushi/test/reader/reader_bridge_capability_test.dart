@Tags(<String>['chrome'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_bridge_capability.dart';
import 'package:fushi/src/reader/reader_js_event.dart';
import 'package:fushi/src/webview/webview_bridge_capability.dart';
import 'package:fushi/src/webview/webview_event_bridge.dart';

import '../helpers/node_runtime.dart';
import '../helpers/reader_engine_sources.dart';

/// BUG-6140：EPUB 正文里的脚本 / `<meta refresh>` 不经真实点按就拉起外部浏览器 / 拨号，也能直接
/// `callHandler` / `fushiBridge.emit` 伪造翻页、按键、右键等输入。
///
/// * 导航判据（`shouldOverrideUrlLoading`）：子框架导航从不交系统也不带换章；外链从不在正文里
///   加载；能不能交系统由 `webview_escape_policy.dart` 按平台手势判（见其测试）。
/// * 事件登记表：每条都声明来源类别，输入类 / 激活类在正文上经网关、按秘密名字注册。
/// * 真实 Chrome 跑生产的文档起始网关 + 正文发送口 + 链接拦截模块：合成点击 / 直接 callHandler /
///   无输入调网关都到不了秘密 handler；trusted 点击每次激活一次；输入类事件只在真实输入后放行。
///   跑手：reader_bridge_capability_harness.mjs。
void main() {
  final NodeTestRuntime browserRuntime = NodeTestRuntime.probe(
    needsChrome: true,
  );

  test('受控事件不能生成缺少网关入口名的脚本', () {
    for (final String global in <String>['', '  ']) {
      expect(
        () => webViewEventBridgeScript(
          gate: (global: global, events: const <String>['openLink']),
        ),
        throwsFormatException,
      );
    }
  });

  group('readerNavigationVerdict', () {
    ReaderNavigationVerdict verdict(
      String url, {
      bool mainFrame = true,
      bool awaiting = false,
      bool external = false,
      bool resource = false,
    }) => readerNavigationVerdict(
      url: url,
      isForMainFrame: mainFrame,
      awaitingDocument: awaiting,
      isExternal: external,
      isReaderResource: resource,
    );

    test('主框架外链一律取消、交链接落点判（换章途中也不在正文里加载）', () {
      for (final bool awaiting in <bool>[false, true]) {
        expect(
          verdict('https://evil.invalid/', awaiting: awaiting, external: true),
          ReaderNavigationVerdict.followLink,
        );
        expect(
          verdict('tel:123', awaiting: awaiting, external: true),
          ReaderNavigationVerdict.followLink,
        );
      }
    });

    test('子框架导航从不交系统、也不带阅读器换章', () {
      expect(
        verdict('https://example.invalid/', mainFrame: false, external: true),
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

    test('书内导航：换章加载放行，其余按书内链接解析', () {
      expect(
        verdict(
          'https://fushi.local/epub/ch2.xhtml',
          awaiting: true,
          resource: true,
        ),
        ReaderNavigationVerdict.allow,
      );
      expect(
        verdict('https://fushi.local/epub/ch2.xhtml', resource: true),
        ReaderNavigationVerdict.followLink,
      );
      expect(
        verdict('intent://x#Intent;end'),
        ReaderNavigationVerdict.followLink,
      );
    });
  });

  group('事件登记表的来源类别', () {
    Map<String, WebViewBridgeGate> body() =>
        ReaderJsEvent.gatesFor(ReaderJsSurface.body);

    test('外链 / 书内跳转按一次用户激活放行', () {
      expect(body()['onInternalLink'], WebViewBridgeGate.activation);
    });

    test('翻页 / 按键 / 右键 / 点按这类输入经网关', () {
      for (final String name in <String>[
        'onSwipe',
        'onSpaceKey',
        'onSpreadKey',
        'onBoundarySwipe',
        'onWheelPaginate',
        'onImageContextMenu',
        'onTap',
        'onPageCurlDrag',
        'onPointerSeek',
      ]) {
        expect(body()[name], WebViewBridgeGate.recentInput, reason: name);
      }
    });

    test('引擎回报 / 宿主驱动的事件按公开名（网关看不到对应输入）', () {
      for (final String name in <String>[
        'onRestoreComplete',
        'spreadReady',
        'onTextSelected',
        'onImageTap',
      ]) {
        expect(body().containsKey(name), isFalse, reason: name);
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
    final String bridge = readerBodyEventBridgeScript(doc: 3, gen: 4);
    expect(bridge, isNot(contains(cap.secret)));
    expect(bridge, contains('"onInternalLink":true'));
    expect(bridge, contains('"$kReaderGateGlobal"'));
  });

  test(
    '真实 Chrome：书内脚本到不了秘密 handler，trusted 点击 / 输入照常交宿主',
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
          'bridge': readerBodyEventBridgeScript(doc: 1, gen: 0),
          'interceptor': readerEngineFile('link_interceptor'),
          'secret': cap.secret,
          'gated': ReaderJsEvent.gatesFor(ReaderJsSurface.body).keys.toList(),
          'engineEvent': 'onRestoreComplete',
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
