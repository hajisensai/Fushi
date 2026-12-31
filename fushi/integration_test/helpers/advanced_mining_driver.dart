import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_dialog.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_sections.dart'
    show AdvancedMiningChoiceChip;
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart'
    show DictionaryPopupWebView, DictionaryPopupWebViewState;
import 'package:fushi/src/utils/components/fushi_dropdown.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show GlassMenuItem;
import 'package:material_ui/material_ui.dart';

import '../support/fake_ankiconnect.dart';
import 'focus_driver.dart';
import 'observe_capture.dart' show captureFlutterFrame;

/// 提交之后关窗的办法。
enum AdvancedMiningDismissal {
  closeButton('× 按钮'),
  systemBack('系统返回'),
  escape('Esc'),
  dragDown('下滑');

  const AdvancedMiningDismissal(this.label);
  final String label;
}

/// 真 app 里驱动「高级制卡」：查词弹窗内的入口走真 DOM 点击，Flutter 侧一律键盘焦点。
class AdvancedMiningDriver {
  AdvancedMiningDriver(this.tester, this.anki) : focus = FocusDriver(tester);

  final WidgetTester tester;
  final FakeAnkiConnect anki;
  final FocusDriver focus;

  static final Finder dialog = find.byType(AdvancedMiningDialog);

  bool get dialogOpen => dialog.evaluate().isNotEmpty;

  /// 有界地等 [ready]；到点没等到就用 [reason] 判红。
  Future<void> until(
    bool Function() ready,
    String reason, {
    Duration limit = const Duration(seconds: 30),
  }) async {
    final Stopwatch watch = Stopwatch()..start();
    while (!ready() && watch.elapsed < limit) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(ready(), isTrue, reason: '$reason（等了 ${watch.elapsed}）');
  }

  /// 等到某个查词弹窗的 DOM 里出现 [word] 的词条与「高级制卡」入口。
  Future<DictionaryPopupWebViewState> popupFor(String word) async {
    DictionaryPopupWebViewState? found;
    String last = '没有弹窗';
    final Stopwatch watch = Stopwatch()..start();
    while (found == null && watch.elapsed < const Duration(seconds: 40)) {
      await tester.pump(const Duration(milliseconds: 100));
      for (final Element element
          in find.byType(DictionaryPopupWebView).evaluate()) {
        final DictionaryPopupWebViewState state =
            (element as StatefulElement).state as DictionaryPopupWebViewState;
        final Object? raw = await state.debugEval(_entriesProbe(word));
        last = '$raw';
        if (raw is String && (jsonDecode(raw) as Map)['ready'] == true) {
          found = state;
          break;
        }
      }
    }
    expect(found, isNotNull, reason: '弹窗里应渲染出「$word」：$last');
    return found!;
  }

  /// 点第 [entryIndex] 个词条的「高级制卡」，等窗口打开、确认键可用。
  Future<void> openDialog(
    DictionaryPopupWebViewState popup, {
    int entryIndex = 0,
  }) async {
    final Object? clicked = await popup.debugEval('''
(() => {
  const root = window.__fushiRoot || document;
  const entry = root.querySelectorAll('.entry')[$entryIndex];
  const b = entry && entry.querySelector('[data-head-slot=advanced]');
  if (!b) return 'no-button';
  b.click();
  return 'clicked';
})()''');
    expect(clicked, 'clicked', reason: '第 $entryIndex 个词条应有「高级制卡」');
    await until(() => dialogOpen, '「高级制卡」应打开');
    await until(() => _confirm.evaluate().isNotEmpty, '确认键应出现');
    // 等进场动画走完、句子分区取完预览，键盘操作才落在稳定的窗口上。
    await tester.pump(const Duration(milliseconds: 800));
  }

  Finder get _confirm => find.descendant(
    of: dialog,
    matching: find.byWidgetPredicate(
      (Widget w) => w is FushiFilledButton && w.autofocus,
    ),
  );

  Finder confirmTo(String deck) => find.descendant(
    of: _confirm,
    matching: find.text(t.popup_advanced_mining_confirm_to_deck(deck: deck)),
  );

  /// 键盘选卡组：窄屏先展开折叠行，再开下拉、用方向键走到 [deck]。
  Future<void> selectDeck(String deck) async {
    final Finder dropdown = find.descendant(
      of: dialog,
      matching: find.byWidgetPredicate(
        (Widget w) => w is GamepadMenuDropdown<String>,
      ),
    );
    if (dropdown.evaluate().isEmpty) {
      expect(
        await focus.focusWidget(
          find.descendant(
            of: dialog,
            matching: find.text(t.popup_advanced_mining_deck_section),
          ),
        ),
        isTrue,
        reason: '卡组折叠行应能用键盘聚焦',
      );
      await focus.activate();
      await until(() => dropdown.evaluate().isNotEmpty, '卡组下拉应展开');
      await tester.pump(const Duration(milliseconds: 500));
    }
    final GamepadMenuDropdown<String> control = tester
        .widget<GamepadMenuDropdown<String>>(dropdown);
    final List<String> names = <String>[
      for (final GamepadDropdownEntry<String> e in control.entries) e.value,
    ];
    final int steps = names.indexOf(deck) - names.indexOf(control.selected!);
    expect(names, contains(deck));
    expect(await focus.focusWidget(dropdown), isTrue, reason: '卡组下拉应能用键盘聚焦');
    await focus.activate();
    // 菜单带展开动画，行要等展开后才挂上、停稳时还会重挂一次：看着焦点走，不按时间猜。
    Finder row(String name) => find.ancestor(
      of: find.text(name),
      matching: find.byType(GlassMenuItem),
    );
    await until(
      () => _focusIn(row(control.selected!)),
      '卡组菜单打开后焦点应落在当前项「${control.selected}」',
    );
    expect(
      await focus.focusUntil(
        () => _focusIn(row(deck)),
        maxSteps: names.length,
        key: steps >= 0
            ? LogicalKeyboardKey.arrowDown
            : LogicalKeyboardKey.arrowUp,
      ),
      isTrue,
      reason: '方向键应能走到「$deck」',
    );
    await focus.activate();
    await until(() => confirmTo(deck).evaluate().isNotEmpty, '确认键应改成制到「$deck」');
  }

  bool _focusIn(Finder target) {
    final BuildContext? context = FocusManager.instance.primaryFocus?.context;
    if (context == null) return false;
    final Set<Element> targets = target.evaluate().toSet();
    bool inside = targets.contains(context);
    context.visitAncestorElements((Element e) {
      inside = inside || targets.contains(e);
      return !inside;
    });
    return inside;
  }

  /// 多带一句前文（`[` 键），等窗口里出现那一句。
  Future<void> addPreviousSentence(String sentence) async {
    await tester.sendKeyEvent(LogicalKeyboardKey.bracketLeft);
    await until(() => showsSentence(sentence), '前文应出现「$sentence」');
  }

  /// 键盘切换「锁定这段上下文」，等开关变成 [locked]。
  Future<void> setContextLocked(bool locked) async {
    final Finder chip = find.descendant(
      of: dialog,
      matching: find.byWidgetPredicate(
        (Widget w) =>
            w is AdvancedMiningChoiceChip && w.label == t.popup_ctx_lock,
      ),
    );
    bool selected() =>
        chip.evaluate().isNotEmpty &&
        tester.widget<AdvancedMiningChoiceChip>(chip).selected;
    expect(chip, findsOneWidget, reason: '窗口里应有「锁定」');
    expect(selected(), !locked);
    expect(await focus.focusWidget(chip), isTrue, reason: '「锁定」应能用键盘聚焦');
    await focus.activate();
    await until(() => selected() == locked, '「锁定」应变成 $locked');
  }

  bool showsSentence(String sentence) => find
      .descendant(
        of: dialog,
        matching: find.textContaining(sentence, findRichText: true),
      )
      .evaluate()
      .isNotEmpty;

  /// 键盘按下「制卡」。
  Future<void> confirm() async {
    expect(await focus.focusWidget(_confirm), isTrue, reason: '确认键应能用键盘聚焦');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
  }

  /// 「制卡」已经送到假 Anki 并被扣住：此刻关窗就是「还没制完就关」。
  Future<void> confirmInto(FakeAnkiHold hold) async {
    await confirm();
    await until(() => hold.arrived, '${hold.action} 应送到假 Anki');
  }

  Future<void> dismiss(AdvancedMiningDismissal how) async {
    expect(dialogOpen, isTrue, reason: '制完之前窗口应仍开着，由用户自己关');
    switch (how) {
      case AdvancedMiningDismissal.closeButton:
        final Finder close = find.descendant(
          of: dialog,
          matching: find.byWidgetPredicate(
            (Widget w) =>
                w is FushiIconButtonControl && w.tooltip == t.popup_ctx_cancel,
          ),
        );
        expect(
          tester.widget<FushiIconButtonControl>(close).onPressed,
          isNotNull,
          reason: '提交后 × 应可用',
        );
        expect(
          await focus.focusWidget(close, maxSteps: 20),
          isTrue,
          reason: '提交后 × 应能用键盘聚焦',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      case AdvancedMiningDismissal.systemBack:
        // 平台返回键 / 返回手势送进 Flutter 的同一个入口。
        await tester.binding.handlePopRoute();
      case AdvancedMiningDismissal.escape:
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      case AdvancedMiningDismissal.dragDown:
        // 拖动没有键盘等价物：注入平台指针事件，从标题往下拖。
        final Offset start = tester.getCenter(
          find.descendant(
            of: dialog,
            matching: find.text(t.popup_advanced_mining_title),
          ),
        );
        final TestGesture gesture = await tester.startGesture(start);
        for (int i = 0; i < 12; i++) {
          await gesture.moveBy(const Offset(0, 40));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await gesture.up();
    }
    await until(
      () => !dialogOpen,
      '${how.label}应立刻关掉窗口',
      limit: const Duration(seconds: 5),
    );
  }

  /// 恰好多出 [count] 张卡；再观察一会儿确认没有补发。
  Future<List<Map<String, Object?>>> landed(int count) async {
    await until(() => anki.notes.length >= count, '假 Anki 应收到 $count 张卡');
    await tester.pump(const Duration(seconds: 2));
    expect(anki.notes, hasLength(count), reason: '不该重复制卡');
    return anki.notes;
  }
}

/// 笔记字段的纯文本（去掉高亮标签）。
String plainFieldText(String html) => html.replaceAll(RegExp('<[^>]*>'), '');

/// 假 Anki 里一条笔记的字段纯文本。
String noteField(Map<String, Object?> note, String field) =>
    plainFieldText('${(note['fields']! as Map<String, Object?>)[field] ?? ''}');

/// 这个平台 / 窗口形态下没有的操作：记成跳过，不算通过。
class ScenarioSkipped implements Exception {
  const ScenarioSkipped(this.reason);
  final String reason;
}

/// 逐个跑场景：一个红了接着跑下一个，最后一并报出，失败能对上是哪个场景。
class ScenarioLog {
  ScenarioLog(this.mining);

  final AdvancedMiningDriver mining;
  final List<String> _failures = <String>[];
  int _passed = 0;
  int _skipped = 0;

  Future<void> run(
    String name,
    Future<void> Function() body, {
    required Future<void> Function() cleanUp,
  }) async {
    debugPrint('[scenario] START $name');
    try {
      await body();
      _passed++;
      debugPrint('[scenario] PASS $name');
    } on ScenarioSkipped catch (skipped) {
      _skipped++;
      debugPrint('[scenario] SKIP $name: ${skipped.reason}');
    } catch (error, stack) {
      _failures.add('$name: $error');
      debugPrint(
        '[scenario] FAIL $name: $error\n'
        'dialogOpen=${mining.dialogOpen} '
        'focus=${FocusManager.instance.primaryFocus} '
        'anki=${mining.anki.requests.map((Map<String, Object?> r) => r['action']).toList()}\n'
        '$stack',
      );
      await captureFlutterFrame(
        mining.tester,
        'fail-${_failures.length}',
        settle: false,
      );
    } finally {
      await cleanUp();
    }
  }

  void finish() {
    debugPrint(
      '[scenario] $_passed passed, ${_failures.length} failed, $_skipped skipped',
    );
    expect(_failures, isEmpty, reason: _failures.join('\n'));
  }
}

String _entriesProbe(String word) =>
    '''
JSON.stringify((() => {
  const root = window.__fushiRoot || document;
  const entries = root.querySelectorAll('.entry');
  const first = entries[0];
  return {
    entries: entries.length,
    text: first ? (first.textContent || '').slice(0, 60) : '',
    ready: !!first && (first.textContent || '').includes(${jsonEncode(word)}) &&
        !!first.querySelector('.mine-button') &&
        !!first.querySelector('[data-head-slot=advanced]'),
  };
})())''';
