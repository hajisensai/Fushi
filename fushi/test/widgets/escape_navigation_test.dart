import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/focus/fushi_focus_target.dart';
import 'package:fushi/src/shortcuts/global_navigation.dart';
import '../helpers/shortcut_scope.dart';

// On desktop, Escape should exit the current navigation level. The framework
// only wires Escape -> dismiss for `barrierDismissible` modal routes
// (dialogs/popups); full-page routes get nothing. wrapWithGlobalNavigation adds
// the page-route fallback while leaving popups (and PopScope guards / in-page
// Escape handlers) authoritative.

Widget _app(GlobalKey<NavigatorState> navKey, Widget home) {
  return MaterialApp(
    navigatorKey: navKey,
    builder: (context, child) => wrapWithGlobalNavigation(
      registry: defaultShortcutRegistry(),
      navigatorKey: navKey,
      child: child!,
    ),
    home: home,
  );
}

Widget _focusApp(GlobalKey<NavigatorState> navKey, Widget home) {
  return MaterialApp(
    navigatorKey: navKey,
    builder: (context, child) => FushiFocusRoot(
      child: wrapWithGlobalNavigation(
        registry: defaultShortcutRegistry(),
        navigatorKey: navKey,
        child: child!,
      ),
    ),
    home: home,
  );
}

void main() {
  testWidgets('Escape pops a full-page route', (tester) async {
    final navKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      _app(
        navKey,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              autofocus: true,
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) =>
                      const Scaffold(body: Center(child: Text('PAGE2'))),
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('PAGE2'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(
      find.text('PAGE2'),
      findsNothing,
      reason: 'Escape should pop the pushed full-page route',
    );
  });

  testWidgets('Escape still closes a barrierDismissible dialog', (
    tester,
  ) async {
    final navKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      _app(
        navKey,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              autofocus: true,
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => const AlertDialog(content: Text('DIALOG')),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('DIALOG'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(find.text('DIALOG'), findsNothing);
  });

  testWidgets(
    'Escape uses the focus controller active context before full-page pop',
    (WidgetTester tester) async {
      final GlobalKey<NavigatorState> navKey = GlobalKey<NavigatorState>();
      final FocusNode dialogFocus = FocusNode(debugLabel: 'dialog-focus');
      addTearDown(dialogFocus.dispose);

      await tester.pumpWidget(
        _focusApp(
          navKey,
          Scaffold(
            body: Builder(
              builder: (BuildContext context) => TextButton(
                autofocus: true,
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (BuildContext pageContext) => Scaffold(
                      body: Center(
                        child: TextButton(
                          onPressed: () => showDialog<void>(
                            context: pageContext,
                            barrierDismissible: false,
                            builder: (BuildContext dialogContext) => Dialog(
                              child: FushiFocusTarget(
                                id: const FushiFocusId('dialog-target'),
                                focusNode: dialogFocus,
                                child: const SizedBox(
                                  width: 160,
                                  height: 80,
                                  child: Center(child: Text('LOCKED DIALOG')),
                                ),
                              ),
                            ),
                          ),
                          child: const Text('open dialog'),
                        ),
                      ),
                    ),
                  ),
                ),
                child: const Text('open page'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open page'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('open dialog'));
      await tester.pumpAndSettle();
      dialogFocus.requestFocus();
      await tester.pump();
      expect(find.text('LOCKED DIALOG'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      expect(find.text('LOCKED DIALOG'), findsOneWidget);
      expect(find.text('open dialog'), findsOneWidget);
    },
  );

  testWidgets('Escape in a dialog sub-page goes back one level, not closed', (
    tester,
  ) async {
    final navKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      _app(
        navKey,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              autofocus: true,
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => const _SubPageDialog(),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('go sub'));
    await tester.pumpAndSettle();
    expect(find.text('SUB'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('SUB'), findsNothing);
    expect(find.text('go sub'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('go sub'), findsNothing);
  });

  testWidgets('a page that consumes Escape itself is not overridden', (
    tester,
  ) async {
    final navKey = GlobalKey<NavigatorState>();
    int escapes = 0;
    await tester.pumpWidget(
      _app(
        navKey,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              autofocus: true,
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => Focus(
                    autofocus: true,
                    onKeyEvent: (node, event) {
                      if (event is KeyDownEvent &&
                          event.logicalKey == LogicalKeyboardKey.escape) {
                        escapes++;
                        return KeyEventResult.handled; // reader-like consumer
                      }
                      return KeyEventResult.ignored;
                    },
                    child: const Scaffold(body: Center(child: Text('READER'))),
                  ),
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('READER'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(escapes, 1, reason: 'the in-page Escape handler runs first');
    expect(
      find.text('READER'),
      findsOneWidget,
      reason: 'page consumed Escape -> global fallback must not pop it',
    );
  });

  testWidgets('Escape on a page respects PopScope(canPop:false)', (
    tester,
  ) async {
    final navKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      _app(
        navKey,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              autofocus: true,
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const PopScope(
                    canPop: false,
                    child: Scaffold(body: Center(child: Text('GUARDED'))),
                  ),
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('GUARDED'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(
      find.text('GUARDED'),
      findsOneWidget,
      reason: 'maybePop honours PopScope(canPop:false)',
    );
  });
}

class _SubPageDialog extends StatefulWidget {
  const _SubPageDialog();
  @override
  State<_SubPageDialog> createState() => _SubPageDialogState();
}

class _SubPageDialogState extends State<_SubPageDialog> {
  bool _sub = false;

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_sub,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) setState(() => _sub = false);
      },
      child: Dialog(
        child: SizedBox(
          width: 200,
          height: 120,
          child: _sub
              ? const Center(child: Text('SUB'))
              : Center(
                  child: TextButton(
                    onPressed: () => setState(() => _sub = true),
                    child: const Text('go sub'),
                  ),
                ),
        ),
      ),
    );
  }
}
