import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_face.dart';
import 'package:fushi/src/srs/srs_review_gestures.dart' show kSrsGestureHandler;
import 'package:fushi/src/webview/webview_bridge_capability.dart';
import 'package:fushi/src/srs/srs_card_origin.dart';

import '../helpers/node_runtime.dart';

/// BUG-5962：敏感 handler 是页面脚本拿不到的能力。node 里跑真实生成的文档起始脚本：页面
/// hook 齐 builtin / 原型 / getter / setter / toJSON / 传输之后，看不到秘密名字；没有真实用户
/// 输入时网关不转发；trusted 按键照真实键值转发（页面改 getter 无效）；外站文档不装；SW 注册
/// 被拒。跑手：webview_bridge_capability_test.mjs。
void main() {
  final NodeTestRuntime runtime = NodeTestRuntime.probe();

  test('秘密是 128 位十六进制，每个实例不同，handler 名带秘密', () {
    final WebViewBridgeCapability a = WebViewBridgeCapability();
    final WebViewBridgeCapability b = WebViewBridgeCapability();
    expect(a.secret, matches(RegExp(r'^[0-9a-f]{32}$')));
    expect(a.secret, isNot(b.secret));
    expect(a.handlerName('onSrsCardLink'), 'onSrsCardLink__${a.secret}');
  });

  test('卡面网关：外部打开每次激活一次，手势 / 选区 / 点图要近期输入', () {
    expect(kSrsCardGates, <String, WebViewBridgeGate>{
      kSrsCardLinkHandler: WebViewBridgeGate.activationIfExternal,
      kSrsSourceLinkHandler: WebViewBridgeGate.activation,
      kSrsImageTapHandler: WebViewBridgeGate.recentInput,
      kSrsVideoOptionsHandler: WebViewBridgeGate.recentInput,
      kSrsEditSelectionHandler: WebViewBridgeGate.recentInput,
      kSrsGestureHandler: WebViewBridgeGate.recentInput,
    });
    final WebViewBridgeCapability cap = WebViewBridgeCapability();
    final String core = srsCardCapabilityScript(cap, const <String>[
      ' ',
    ], shellUrl: SrsCardOrigin.interceptHttps.shellUrl);
    expect(core, contains(cap.secret));
    expect(core, contains("'use strict';"));
    expect(core, contains(jsonQuote(SrsCardOrigin.interceptHttps.shellUrl)));
    // 秘密只进文档起始用户脚本：外壳 HTML（页面 fetch(location.href) 读得回）里没有。
    final String shell = srsCardShellHtml(
      themeCss: '',
      classes: '',
      bridgeScript: srsCardBridgeKeysScript(
        const <String>[' '],
        popupKeys: const <String>['Ctrl+Enter'],
      ),
    );
    expect(shell, isNot(contains(cap.secret)));
    // 两张表一起下发：恒截获键表 + 只在查词弹窗可见时截获的弹窗键表（BUG-5968）。
    expect(
      shell,
      contains('window.$kSrsCardKeysGlobal([" "], ["Ctrl+Enter"])'),
    );
  });

  test('按前缀装：不给前缀时判据与加参数前逐字相同；前缀必须写到路径', () {
    final WebViewBridgeCapability cap = WebViewBridgeCapability(
      random: Random(3),
    );
    final String exact = cap.script(
      documentUrl: 'https://srs.local/media/',
      gates: kSrsCardGates,
    );
    expect(
      exact,
      contains(
        'if (href !== "https://srs.local/media/" || W.top !== W) return;',
      ),
    );
    expect(exact, isNot(contains('PREFIXES')));
    // 键盘桥默认不交自动重复（卡面口径不变）。
    final String keyed = cap.script(
      documentUrl: 'https://srs.local/media/',
      gates: kSrsCardGates,
      keys: const WebViewBridgeKeys(handler: 'onSrsReviewKey'),
    );
    expect(keyed, contains('var FORWARD_REPEATS = false;'));
    final String prefixed = cap.script(
      documentUrl: 'about:blank',
      documentUrlPrefixes: const <String>['https://book.local/epub/'],
      gates: kSrsCardGates,
    );
    expect(prefixed, contains('var PREFIXES = ["https://book.local/epub/"];'));
    for (final String bad in <String>[
      '',
      'https://book.local',
      'https://book.local/epub',
      'https://book.local/epub/?q=/',
      'https://book.local/epub/#/',
      'book.local/epub/',
      '//book.local/epub/',
    ]) {
      expect(
        () => cap.script(
          documentUrl: 'about:blank',
          documentUrlPrefixes: <String>[bad],
          gates: kSrsCardGates,
        ),
        throwsArgumentError,
        reason: 'prefix "$bad" must be rejected',
      );
    }
  });

  test('页面 hook 一切之后仍偷不到秘密、绕不过网关（node 执行真实脚本）', () async {
    final String node = runtime.requireNode();
    final WebViewBridgeCapability cap = WebViewBridgeCapability(
      random: Random(7),
    );
    const String doc = 'https://srs.local/media/';
    String core(String url) => cap.script(
      documentUrl: url,
      gates: kSrsCardGates,
      keys: const WebViewBridgeKeys(handler: 'onSrsReviewKey'),
      gateGlobal: kSrsCardGateGlobal,
      keysGlobal: kSrsCardKeysGlobal,
      armedGlobal: kSrsCardCapabilityArmedGlobal,
    );
    final NodeHarnessResult result = await runNodeHarness(
      node,
      'test/webview/webview_bridge_capability_test.mjs',
      <String, Object>{
        'core': core(doc),
        'coreOtherDoc': core('https://other.invalid/'),
        'secret': cap.secret,
        'keyHandler': 'onSrsReviewKey',
        'docUrl': doc,
        'corePrefixed': cap.script(
          documentUrl: 'about:blank',
          documentUrlPrefixes: const <String>['https://book.local/epub/'],
          gates: kSrsCardGates,
          gateGlobal: kSrsCardGateGlobal,
          keysGlobal: kSrsCardKeysGlobal,
          armedGlobal: kSrsCardCapabilityArmedGlobal,
        ),
        'prefixedArm': <String>[
          'https://book.local/epub/OEBPS/ch1.xhtml',
          'https://book.local/epub/ch2.xhtml#note',
          'about:blank',
        ],
        'prefixedSkip': <String>[
          'https://book.local/epubx/ch1.xhtml',
          'https://book.local/other/ch1.xhtml',
          'https://book.local.evil.invalid/epub/ch1.xhtml',
          'http://book.local/epub/ch1.xhtml',
          'about:blank?x',
        ],
      },
      timeout: const Duration(seconds: 30),
    );
    expect(
      result.exitCode,
      0,
      reason: 'stdout:\n${result.stdout}\nstderr:\n${result.stderr}',
    );
    expect(result.stdout, contains('"ok":true'));
  }, timeout: const Timeout(Duration(seconds: 60)));
}

String jsonQuote(String s) => '"$s"';
