import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';

import '../pages/reader_history_source_corpus.dart';
import '../helpers/shortcut_scope.dart';

/// BUG-038：桌面端书架卡片只能长按才弹上下文菜单，PC 用户惯例是鼠标右键。
/// 根因 = `FushiCard`/`_bookCardShell` 从不配线 secondary tap（右键），
/// 仅有 `onTap` / `onLongPress` / 手柄长按。
void main() {
  group('FushiCard secondary tap (BUG-038 桌面右键上下文菜单)', () {
    testWidgets('右键触发 onSecondaryTap，且不误触 onTap', (WidgetTester tester) async {
      int taps = 0;
      int secondaryTaps = 0;
      int longPresses = 0;
      await tester.pumpWidget(
        withShortcutScope(
          MaterialApp(
            home: FushiFocusRoot(
              child: Center(
                child: FushiCard(
                  focusId: const FushiFocusId('book-card'),
                  onTap: () => taps += 1,
                  onLongPress: () => longPresses += 1,
                  onSecondaryTap: () => secondaryTaps += 1,
                  child: const SizedBox(width: 120, height: 160),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // 鼠标右键 = secondary button tap。
      await tester.tap(find.byType(FushiCard), buttons: kSecondaryButton);
      await tester.pump();

      expect(secondaryTaps, 1, reason: '右键应触发上下文菜单回调');
      expect(taps, 0, reason: '右键不应误触主点击（打开书）');
      expect(longPresses, 0);
    });

    testWidgets('未提供 onSecondaryTap 时右键无副作用（向后兼容）', (
      WidgetTester tester,
    ) async {
      int taps = 0;
      await tester.pumpWidget(
        withShortcutScope(
          MaterialApp(
            home: FushiFocusRoot(
              child: Center(
                child: FushiCard(
                  focusId: const FushiFocusId('plain-card'),
                  onTap: () => taps += 1,
                  child: const SizedBox(width: 120, height: 160),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.byType(FushiCard), buttons: kSecondaryButton);
      await tester.pump();

      expect(taps, 0, reason: '右键不触发 onTap，且不抛异常');
    });
  });

  test('书架卡片外壳把右键配线到长按回调（源码守卫）', () {
    // TODO-587: reader_fushi_history_page 拆成主壳 + reader_history/*.part.dart；
    // _bookCardShell 现落在 card_widgets.part.dart，故读合并语料。
    //
    // BUG-2111 之后判据换成语义等价物：右键不再由 InkWell.onSecondaryTap 硬绑，而是
    // 经 [ContextMenuTrigger] 按绑定表判定唤出键。断言的事实没变——书架卡的右键必须
    // 落到与长按相同的那个回调。#3803 起多选态下参与勾选的卡右键弹针对选中集的
    // 批量菜单（不再是单卡菜单），不参与勾选的卡右键让位；长按在多选态仍置 null
    // 让位祖先 SelectionDragArea 扫选。
    final String text = readReaderHistorySource();
    // 长按与右键共用的那一个回调：先记住从哪张卡放大，再调 onLongPress。
    expect(
      text,
      contains(
        'final VoidCallback longPress = FushiZoomSource.opener(card, onLongPress);',
      ),
    );
    expect(
      RegExp(
        r'onInvoke: contextMenuInvoker\(\s*_selectionMode\s*\?\s*'
        r'\(slot == null \? null : _showBatchMenu\)\s*:\s*longPress,?\s*\)',
      ).hasMatch(text),
      isTrue,
      reason: '_bookCardShell 必须把右键映射到与长按相同的上下文菜单回调，否则桌面右键回归无效',
    );
  });
}
