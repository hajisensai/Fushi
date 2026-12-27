import 'dart:io';

import 'package:test/test.dart';

/// 桌面端（Windows / Linux）协议注册的是整个 `fushi` scheme：冷启动 argv、单实例转交
/// （WM_COPYDATA / D-Bus）与 `fushi_cli open` 三个入口收到的 `fushi://` 链接，只许经统一
/// 分类 `FushiIncomingLink.classify` 认、交给 `handleIncomingUrl` 分流。
///
/// 此前这三处各自按种类手写了一串 `XxxLink.tryParse`，每新增一类链接（排行榜、年度总结……）
/// 都要在三处各补一遍，漏一处那类链接在桌面上就静默失效（小组件 / 快捷方式 / CLI 打开排行榜
/// 链接一直认不出）。守卫钉住：这三段代码里不出现任何按种类的解析器调用。
String _bodyOf(String source, String signature) {
  final int start = source.indexOf(signature);
  expect(start, greaterThan(-1), reason: 'signature not found: $signature');
  // 先配平参数表的圆括号（命名参数 `{...}` 不是函数体），再取其后的 `{`。
  final int paramsOpen = source.indexOf('(', start);
  int parens = 0;
  int paramsClose = -1;
  for (int i = paramsOpen; i < source.length; i++) {
    if (source[i] == '(') parens++;
    if (source[i] == ')') {
      parens--;
      if (parens == 0) {
        paramsClose = i;
        break;
      }
    }
  }
  expect(paramsClose, greaterThan(-1), reason: 'unbalanced parens: $signature');
  final int open = source.indexOf('{', paramsClose);
  int depth = 0;
  for (int i = open; i < source.length; i++) {
    final String c = source[i];
    if (c == '{') depth++;
    if (c == '}') {
      depth--;
      if (depth == 0) return source.substring(open, i + 1);
    }
  }
  fail('unbalanced braces after $signature');
}

final RegExp _perKindParser = RegExp(
  r'\b[A-Z]\w*Link\.tryParse\(|\bAppShortcut\.tryParse\(|'
  r'\blookupWordFromDeepLink\(|\bisSourceUrl\(',
);

void main() {
  final String mainDart = File('lib/app_main.dart').readAsStringSync();

  for (final String signature in <String>[
    'void runFushiApp([List<String> args',
    'Future<dynamic> _handleExternalVideoChannel(MethodCall call)',
  ]) {
    test('main.dart `$signature` routes fushi:// links only via '
        'FushiIncomingLink.classify', () {
      final String body = _bodyOf(mainDart, signature);
      expect(body, contains('FushiIncomingLink.classify('));
      expect(
        _perKindParser.allMatches(body).map((RegExpMatch m) => m.group(0)),
        isEmpty,
      );
    });
  }

  test('fushi_cli open classifies fushi:// links via the same classifier', () {
    final String ctl = File(
      'lib/src/platform/desktop/desktop_ctl_host.dart',
    ).readAsStringSync();
    final String body = _bodyOf(ctl, 'CtlOpenResult classifyCtlOpenTarget(');
    expect(body, contains('FushiIncomingLink.classify('));
    expect(
      _perKindParser.allMatches(body).map((RegExpMatch m) => m.group(0)),
      isEmpty,
    );
  });

  test('cold-start argv links are handed to handleIncomingUrl once ready', () {
    final String body = _bodyOf(mainDart, 'void _syncShellIntegrations()');
    expect(body, contains('_pendingArgvIncomingLinks'));
    expect(body, contains('handleIncomingUrl(data: link, isInitial: true)'));
  });
}
