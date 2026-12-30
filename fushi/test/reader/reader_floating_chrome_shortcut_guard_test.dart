import 'package:analyzer/dart/ast/ast.dart' show SwitchMember;
import '../helpers/dart_decl_ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../pages/reader_fushi_page_source_corpus.dart';

/// BUG-1423：阅读器 `readerToggleChrome` 快捷键（键盘 / 手柄）在悬浮底栏下必须进
/// 临时显隐状态机，而不是去翻不可见的 `_showChrome` 旗标。
///
/// `_showChrome` 在悬浮态只是「底栏功能是否启用」的持久开关，用户看到的可见态是
/// `_chromeTransientVisible` + `_chromeAutoHideTimer`。旧实现让快捷键直接调
/// `_toggleChrome()`，于是按键什么都不发生（必须先用鼠标点空白唤栏），且旧计时器
/// 到点还会在操作中途把栏收掉。

void main() {
  final DartSource page = DartSource.files(readerFushiPageFiles());

  test(
    'reader chrome shortcut enters the floating visibility state machine',
    () {
      final DartSource caret = DartSource.file(
        'lib/src/pages/implementations/reader_fushi/caret.part.dart',
      );
      final String action = caret.code(
        nodesOf<SwitchMember>(caret.units.single).singleWhere(
          (m) => m.toSource().startsWith(
            'case ShortcutAction.readerToggleChrome:',
          ),
        ),
      );
      expect(action, contains('_toggleControlBar();'));
      // 负向：绝不能退回直调挤压模式入口（`_toggleControlBar();` 不含
      // `_toggleChrome();` 这个字面量，所以这条断言是真的负向断言）。
      expect(action, isNot(contains('_toggleChrome();')));

      final String helper = page.bodyCode('_toggleControlBar');
      expect(helper, contains('if (_bottomBarFloating)'));
      expect(helper, contains('_handleFloatingChromeReveal()'));
      expect(
        helper,
        contains('_focusOwnership.reclaim(FocusReclaimCause.chromeToggled)'),
      );
      // 挤压模式仍走旧入口。
      expect(helper, contains('_toggleChrome();'));
    },
  );

  test('floating show/hide is one click switch, no timer of its own', () {
    final String reveal = page.bodyCode('_handleFloatingChromeReveal');
    // 用户 2026-09-14：这条路是纯开关——同一下点击既能开也能关，方向由当前态
    // 决定，而不是「开一次再等计时关」。
    expect(
      reveal,
      contains('_chromeTransientVisible = !_chromeTransientVisible'),
    );
    expect(
      reveal,
      isNot(contains('_armChromeAutoHide();')),
      reason: '点出来的栏不自动收起；计时只剩 VN 推进那一处',
    );
    // 仍要停表：VN 推进可能刚武装过一次，收起时不停掉，计时到点会对着已收起的
    // 栏再通知一次。
    expect(reveal, contains('_cancelChromeAutoHide();'));
  });
}
