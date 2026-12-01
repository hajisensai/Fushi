// 单独 pump 顶层 tab 页的测试必须先把 shell tab 切到被测页（[showShellTabForTest]）。
//
// `BaseModuleTabPageState` 的子类按 `isShownToUser` 决定后台到达的库写入是立即上墙
// 还是攒到露出来再落（BUG-4895）：`shellTab` 非 null 时要求本 tab 是当前 shell tab，
// 而 [homeShellTabNotifier] 的初值是 `HomeTab.home`。不切过去，被测页在测试里永远
// 「不在眼前」——「pump 之后写库，再断言墙上没有某项」这类断言会空过（假绿），
// 「写库后应当出现」的断言会假红。产品里这些页只挂在自己的 tab 下，这是夹具前提。
//
// 判据按结构取：从 lib 里找出「State 继承 BaseModuleTabPageState<W>、并覆写
// `HomeTab get shellTab => HomeTab.X`」的页 W（X 不是 notifier 初值），再在 test 里
// 找出代码（注释 / 字符串之外）里构造了 W 的文件，要求它调用了
// `showShellTabForTest(HomeTab.X)`。新增这类页或这类测试都自动纳入。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

void main() {
  /// [homeShellTabNotifier] 的初值（`HomeTab.<名>` 里的名）。
  String notifierInitialTab() {
    final String src = maskCommentsAndStrings(
      File('lib/src/models/home_tab.dart').readAsStringSync(),
    );
    final RegExpMatch? m = RegExp(
      r'homeShellTabNotifier\s*=\s*ValueNotifier<HomeTab>\(\s*HomeTab\.(\w+)',
    ).firstMatch(src);
    expect(m, isNotNull, reason: '找不到 homeShellTabNotifier 的初值');
    return m!.group(1)!;
  }

  /// lib 里覆写了 shellTab 的顶层 tab 页：widget 类名 → `HomeTab` 成员名。
  Map<String, String> shellTabPages() {
    final Map<String, String> pages = <String, String>{};
    final RegExp stateDecl = RegExp(
      r'class\s+\w+\s+extends\s+BaseModuleTabPageState<(\w+)>',
    );
    final RegExp shellTab = RegExp(
      r'HomeTab\s+get\s+shellTab\s*=>\s*HomeTab\.(\w+)\s*;',
    );
    for (final FileSystemEntity e in Directory(
      'lib',
    ).listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      final String src = maskCommentsAndStrings(
        e.readAsStringSync().replaceAll('\r\n', '\n'),
      );
      for (final RegExpMatch decl in stateDecl.allMatches(src)) {
        final int open = src.indexOf('{', decl.end);
        if (open < 0) continue;
        final String body = methodBody(src, src.substring(decl.start, open));
        final RegExpMatch? tab = shellTab.firstMatch(body);
        if (tab != null) pages[decl.group(1)!] = tab.group(1)!;
      }
    }
    return pages;
  }

  test('单独 pump 顶层 tab 页的测试都经 showShellTabForTest 切到被测页的 tab', () {
    final String initial = notifierInitialTab();
    final Map<String, String> pages = shellTabPages()
      ..removeWhere((String _, String tab) => tab == initial);
    expect(
      pages,
      containsPair('HomeVideoPage', 'video'),
      reason: '解析不出视频库页的 shellTab，判据失效',
    );

    final Map<String, List<String>> missing = <String, List<String>>{};
    int covered = 0;
    for (final FileSystemEntity e in Directory(
      'test',
    ).listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      final String code = maskCommentsAndStrings(
        e.readAsStringSync().replaceAll('\r\n', '\n'),
      );
      for (final MapEntry<String, String> page in pages.entries) {
        if (!identifierCall(page.key).hasMatch(code)) continue;
        covered++;
        final bool shows = RegExp(
          r'(?<![A-Za-z0-9_$])showShellTabForTest\s*\(\s*HomeTab\.' +
              RegExp.escape(page.value) +
              r'\s*\)',
        ).hasMatch(code);
        if (!shows) {
          (missing[page.key] ??= <String>[]).add(e.path.replaceAll(r'\', '/'));
        }
      }
    }
    expect(covered, greaterThan(0), reason: '一个构造被测页的测试都没扫到，判据失效');
    expect(
      missing,
      isEmpty,
      reason:
          '这些测试单独 pump 了顶层 tab 页却没先 showShellTabForTest 切到它的 tab'
          '（被测页永远「不在眼前」，首帧之后的库写入不上墙）',
    );
  });
}
