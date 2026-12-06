import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' hide ModifierKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/shortcut_settings_page.dart';
import 'package:fushi/src/shortcuts/global_navigation.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

void main() {
  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
  });

  FushiShortcutRegistry buildRegistry() =>
      FushiShortcutRegistry()..loadDefaults(TargetPlatform.windows);

  Future<void> pumpDialog(
    WidgetTester tester,
    FushiShortcutRegistry registry, {
    ShortcutAction action = ShortcutAction.readerToggleFurigana,
  }) async {
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: ShortcutBindingEditDialog(
                action: action,
                registry: registry,
                initial: const ShortcutBindingSet(),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // Reproduces the real-device layering: the dialog lives under
  // wrapWithGlobalNavigation, whose Shortcuts maps bare Space to DoNothingIntent
  // and (focus navigation off) Tab too. If the capture Focus loses primary focus,
  // bare letter/digit keys bubble up here and get silently swallowed — TODO-838.
  Future<void> pumpDialogWithGlobalNav(
    WidgetTester tester,
    FushiShortcutRegistry registry, {
    ShortcutAction action = ShortcutAction.readerToggleFurigana,
  }) async {
    final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          navigatorKey: navigatorKey,
          builder: (BuildContext context, Widget? child) =>
              wrapWithGlobalNavigation(
                navigatorKey: navigatorKey,
                focusNavigationEnabled: false,
                registry: registry,
                child: child ?? const SizedBox.shrink(),
              ),
          home: Scaffold(
            body: Center(
              child: ShortcutBindingEditDialog(
                action: action,
                registry: registry,
                initial: const ShortcutBindingSet(),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> startCapture(WidgetTester tester) async {
    await tester.tap(find.widgetWithText(TextButton, t.shortcut_keyboard));
    await tester.pumpAndSettle();
  }

  Future<void> pumpDialogHost(
    WidgetTester tester,
    FushiShortcutRegistry registry, {
    ShortcutAction action = ShortcutAction.readerToggleFurigana,
  }) async {
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (BuildContext context) => ElevatedButton(
                onPressed: () async {
                  final ShortcutBindingEditResult? result =
                      await showAppDialog<ShortcutBindingEditResult>(
                        context: context,
                        builder: (BuildContext ctx) =>
                            ShortcutBindingEditDialog(
                              action: action,
                              registry: registry,
                              initial: const ShortcutBindingSet(),
                            ),
                      );
                  if (result == null) return;
                  registry.updateBindingWithReassignments(
                    action,
                    result.bindings,
                    removeKeyboardConflicts: result.keyboardReassignments,
                    removeGamepadConflicts: result.gamepadReassignments,
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('Tab is captured as a binding instead of moving focus', (
    WidgetTester tester,
  ) async {
    await pumpDialog(tester, buildRegistry());
    await startCapture(tester);
    expect(find.text(t.shortcut_press_key), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();

    // Tab recorded as a chip, capture prompt gone, dialog still open.
    expect(find.widgetWithText(FushiTagChip, 'Tab'), findsOneWidget);
    expect(find.text(t.shortcut_press_key), findsNothing);
    expect(find.byType(ShortcutBindingEditDialog), findsOneWidget);
  });

  testWidgets('Escape is captured, not treated as a dialog dismiss', (
    WidgetTester tester,
  ) async {
    // Escape 必须被录成候选键，而不是漏给对话框的 dismiss intent。
    //
    // BUG-5872 起查词弹窗覆盖层在每个界面都接键盘：弹窗可见时 Esc 若绑给
    // popupNextEntry，会先于「返回上一级」（globalBack，Esc 的出厂键）命中，弹窗开着时
    // Esc 就关不掉弹窗了——这是真遮蔽，录入时必须报冲突（不能再假设弹窗层「不冒泡、
    // Esc 在它那儿是空的」）。跨 scope 冲突给「两者都保留」：选它之后 Esc 照样录进草稿。
    // 冲突框弹出本身就证明 Esc 被捕获区接住、送进了冲突检测；对话框始终还在。
    await pumpDialog(
      tester,
      buildRegistry(),
      action: ShortcutAction.popupNextEntry,
    );
    await startCapture(tester);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(find.byType(ShortcutBindingEditDialog), findsOneWidget);
    expect(
      find.text(
        t.shortcut_conflict_replace_confirm(s: t.shortcut_action_global_back),
      ),
      findsOneWidget,
    );
    await tester.tap(find.text(t.shortcut_conflict_keep_both));
    await tester.pumpAndSettle();

    expect(find.widgetWithText(FushiTagChip, 'Escape'), findsOneWidget);
    expect(find.byType(ShortcutBindingEditDialog), findsOneWidget);
  });

  testWidgets(
    'capturing a key already bound in scope warns and cancel keeps draft unchanged',
    (WidgetTester tester) async {
      // M is a reader-scope default (readerToggleChrome，底栏开关), so trying to
      // bind it to another reader action must ask before moving ownership.
      // （样本从 Escape 换成 M：Esc 自 v8 起属于 universal 的「返回上一级」，
      //   不在 reader 界面里，用它就触发不到组内冲突流程。）
      await pumpDialog(
        tester,
        buildRegistry(),
        action: ShortcutAction.readerToggleFurigana,
      );
      await startCapture(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
      await tester.pumpAndSettle();

      expect(
        find.text(
          t.shortcut_conflict_replace_confirm(
            s: t.shortcut_action_reader_toggle_chrome,
          ),
        ),
        findsOneWidget,
      );
      await tester.tap(find.text(t.dialog_cancel).last);
      await tester.pumpAndSettle();

      expect(find.widgetWithText(FushiTagChip, 'M'), findsNothing);
      expect(
        find.text(
          t.shortcut_conflict(s: t.shortcut_action_reader_toggle_chrome),
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'conflict confirmation reassigns from old action to new action on OK',
    (WidgetTester tester) async {
      final FushiShortcutRegistry registry = buildRegistry();
      await pumpDialogHost(
        tester,
        registry,
        action: ShortcutAction.readerToggleFurigana,
      );
      await startCapture(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK').last);
      await tester.pumpAndSettle();

      expect(find.widgetWithText(FushiTagChip, 'PageDown'), findsOneWidget);
      await tester.tap(find.text('OK').last);
      await tester.pumpAndSettle();

      const InputBinding pageDown = InputBinding(
        key: LogicalKeyboardKey.pageDown,
      );
      expect(
        registry.bindingsFor(ShortcutAction.readerPageForward).keyboardBindings,
        isNot(contains(pageDown)),
      );
      expect(
        registry
            .bindingsFor(ShortcutAction.readerToggleFurigana)
            .keyboardBindings,
        contains(pageDown),
      );
    },
  );

  testWidgets(
    'deleting a confirmed keyboard conflict chip keeps the old action binding',
    (WidgetTester tester) async {
      final FushiShortcutRegistry registry = buildRegistry();
      await pumpDialogHost(
        tester,
        registry,
        action: ShortcutAction.readerToggleFurigana,
      );
      await startCapture(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK').last);
      await tester.pumpAndSettle();

      final Finder pageDownChip = find.widgetWithText(FushiTagChip, 'PageDown');
      expect(pageDownChip, findsOneWidget);
      await tester.tap(
        find.descendant(
          of: pageDownChip,
          matching: find.byIcon(FushiIcons.close),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK').last);
      await tester.pumpAndSettle();

      const InputBinding pageDown = InputBinding(
        key: LogicalKeyboardKey.pageDown,
      );
      expect(
        registry.bindingsFor(ShortcutAction.readerPageForward).keyboardBindings,
        contains(pageDown),
      );
      expect(
        registry
            .bindingsFor(ShortcutAction.readerToggleFurigana)
            .keyboardBindings,
        isNot(contains(pageDown)),
      );
    },
  );

  testWidgets(
    'deleting a confirmed gamepad conflict chip keeps the old action binding',
    (WidgetTester tester) async {
      final FushiShortcutRegistry registry = buildRegistry();
      await pumpDialogHost(
        tester,
        registry,
        action: ShortcutAction.readerToggleFurigana,
      );

      // 手柄实时录键上线后，下拉菜单降级为「从列表选择」兜底入口。
      await tester.tap(find.text(t.shortcut_gamepad_pick_list));
      await tester.pumpAndSettle();
      // 自绘菜单锚在触发器下方、超出可用高度时在面板内滚动：先把目标项滚进可见区。
      final Finder dpadItem = find.text(GamepadButton.dpadRight.label).last;
      await tester.ensureVisible(dpadItem);
      await tester.pumpAndSettle();
      await tester.tap(dpadItem);
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK').last);
      await tester.pumpAndSettle();

      final Finder dpadChip = find.widgetWithText(
        FushiTagChip,
        GamepadButton.dpadRight.label,
      );
      expect(dpadChip, findsOneWidget);
      await tester.tap(
        find.descendant(of: dpadChip, matching: find.byIcon(FushiIcons.close)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK').last);
      await tester.pumpAndSettle();

      const GamepadBinding dpadRight = GamepadBinding(GamepadButton.dpadRight);
      expect(
        registry.bindingsFor(ShortcutAction.readerPageForward).gamepadBindings,
        contains(dpadRight),
      );
      expect(
        registry
            .bindingsFor(ShortcutAction.readerToggleFurigana)
            .gamepadBindings,
        isNot(contains(dpadRight)),
      );
    },
  );

  testWidgets('Ctrl modifier is captured with the key', (
    WidgetTester tester,
  ) async {
    await pumpDialog(tester, buildRegistry());
    await startCapture(tester);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(find.widgetWithText(FushiTagChip, 'Ctrl+B'), findsOneWidget);
  });

  testWidgets(
    'bare single key is captured even under global navigation Shortcuts',
    (WidgetTester tester) async {
      // TODO-838: with the dialog nested under wrapWithGlobalNavigation, the
      // capture Focus must deterministically hold primary focus so a bare letter
      // key reaches _onKeyEvent instead of bubbling to the global Shortcuts and
      // getting dropped. Covers both "bare single key recorded" and "global layer
      // does not steal it".
      // 样本键必须在 reader 界面内**空闲**：一旦与某个默认撞上，对话框
      // 会走冲突改派分支（弹「是否改派」而不加 chip），本用例就测不到「键到达了
      // _onKeyEvent」这件事。原来用的裸 B 在 BUG-2166 批被 readerOpenAudiobook
      // 占走了，故换成全表未用的 Q，并把这个前置条件显式断言出来。
      final FushiShortcutRegistry registry = buildRegistry();
      expect(
        registry.findConflict(
          ShortcutAction.readerToggleFurigana,
          const InputBinding(key: LogicalKeyboardKey.keyQ),
        ),
        isNull,
        reason: 'KeyQ 已被某个默认占走：换一个组内空闲键，别弱化本用例',
      );
      await pumpDialogWithGlobalNav(tester, registry);
      await startCapture(tester);
      expect(find.text(t.shortcut_press_key), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.keyQ);
      await tester.pumpAndSettle();

      expect(find.widgetWithText(FushiTagChip, 'Q'), findsOneWidget);
      expect(find.text(t.shortcut_press_key), findsNothing);
      expect(find.byType(ShortcutBindingEditDialog), findsOneWidget);
    },
  );

  testWidgets('stop-capture control exits capture without binding a key', (
    WidgetTester tester,
  ) async {
    await pumpDialog(tester, buildRegistry());
    await startCapture(tester);
    expect(find.text(t.shortcut_press_key), findsOneWidget);

    await tester.tap(find.byKey(const Key('shortcut_stop_capture')));
    await tester.pumpAndSettle();

    // Capture aborted: prompt gone, no chips added, dialog still open.
    expect(find.text(t.shortcut_press_key), findsNothing);
    expect(find.byType(FushiTagChip), findsNothing);
    expect(find.byType(ShortcutBindingEditDialog), findsOneWidget);
  });
}
