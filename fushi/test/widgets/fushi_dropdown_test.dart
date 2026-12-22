import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/utils/components/fushi_dropdown.dart';

import 'widget_test_helpers.dart';

void main() {
  group('FushiDropdown', () {
    testWidgets('shows initial option label', (tester) async {
      await tester.pumpWidget(
        buildTestApp(
          FushiDropdown<String>(
            options: const ['Apple', 'Banana', 'Cherry'],
            initialOption: 'Banana',
            generateLabel: (v) => v,
            onChanged: (_) {},
          ),
        ),
      );

      expect(find.byType(DropdownMenu<String>), findsOneWidget);
      expect(find.text('Banana'), findsOneWidget);
    });

    testWidgets('calls onChanged when new option selected', (tester) async {
      String? selected;
      await tester.pumpWidget(
        buildTestApp(
          FushiDropdown<String>(
            options: const ['A', 'B'],
            initialOption: 'A',
            generateLabel: (v) => v,
            onChanged: (v) => selected = v,
          ),
        ),
      );

      await tester.tap(find.byType(DropdownMenu<String>));
      await tester.pumpAndSettle();

      await tester.tap(find.text('B').last);
      await tester.pumpAndSettle();

      expect(selected, 'B');
    });

    testWidgets('disabled dropdown does not call onChanged', (tester) async {
      bool changed = false;
      await tester.pumpWidget(
        buildTestApp(
          FushiDropdown<String>(
            options: const ['X', 'Y'],
            initialOption: 'X',
            generateLabel: (v) => v,
            onChanged: (_) => changed = true,
            enabled: false,
          ),
        ),
      );

      final DropdownMenu<String> dropdown = tester.widget(
        find.byType(DropdownMenu<String>),
      );
      expect(dropdown.enabled, isFalse);
      expect(changed, isFalse);
    });

    testWidgets('deduplicates options via toSet', (tester) async {
      await tester.pumpWidget(
        buildTestApp(
          FushiDropdown<String>(
            options: const ['A', 'A', 'B'],
            initialOption: 'A',
            generateLabel: (v) => v,
            onChanged: (_) {},
          ),
        ),
      );

      await tester.tap(find.byType(DropdownMenu<String>));
      await tester.pumpAndSettle();

      expect(find.text('A'), findsNWidgets(2));
      expect(find.text('B'), findsOneWidget);
    });

    testWidgets('falls back to first option when initial not in list', (
      tester,
    ) async {
      await tester.pumpWidget(
        buildTestApp(
          FushiDropdown<String>(
            options: const ['X', 'Y'],
            initialOption: 'Z',
            generateLabel: (v) => v,
            onChanged: (_) {},
          ),
        ),
      );

      expect(find.text('X'), findsOneWidget);
    });
  });

  group('FushiDropdown platform routing', () {
    // Every polled platform (Windows/Linux/iOS/macOS) must use the
    // gamepad-enterable MenuAnchor; only Android — whose engine delivers real
    // key events — keeps the stock DropdownMenu. Guards the unification so a
    // gamepad can enter the menu on iOS/macOS, not just on desktop.
    Widget dropdownOn(TargetPlatform platform) {
      return buildTestApp(
        FushiDropdown<String>(
          options: const ['A', 'B'],
          initialOption: 'A',
          generateLabel: (v) => v,
          onChanged: (_) {},
        ),
        theme: ThemeData.light(useMaterial3: true).copyWith(platform: platform),
      );
    }

    for (final TargetPlatform platform in <TargetPlatform>[
      TargetPlatform.iOS,
      TargetPlatform.macOS,
      TargetPlatform.windows,
      TargetPlatform.linux,
    ]) {
      testWidgets('uses MenuAnchor (not stock DropdownMenu) on $platform', (
        tester,
      ) async {
        await tester.pumpWidget(dropdownOn(platform));

        // The bare MenuAnchor path renders no DropdownMenu at all.
        expect(find.byType(DropdownMenu<String>), findsNothing);
        expect(find.byType(MenuAnchor), findsOneWidget);
      });
    }

    testWidgets('keeps the stock DropdownMenu on Android (engine key events)', (
      tester,
    ) async {
      await tester.pumpWidget(dropdownOn(TargetPlatform.android));

      // DropdownMenu is itself built on a MenuAnchor internally, so the
      // presence of the stock DropdownMenu — not the MenuAnchor count — is the
      // signal that Android keeps the engine-key-event path.
      expect(find.byType(DropdownMenu<String>), findsOneWidget);
    });

    testWidgets('MenuAnchor long labels can wrap in trigger and menu', (
      tester,
    ) async {
      const String longLabel = 'Fit keep ratio add black bars';
      await tester.pumpWidget(
        buildTestApp(
          Center(
            child: SizedBox(
              width: 240,
              child: FushiDropdown<String>(
                options: const <String>[longLabel, 'Stretch'],
                initialOption: longLabel,
                generateLabel: (String v) => v,
                onChanged: (_) {},
              ),
            ),
          ),
          theme: ThemeData.light(
            useMaterial3: true,
          ).copyWith(platform: TargetPlatform.windows),
        ),
      );

      Text selected = tester.widget<Text>(find.text(longLabel));
      expect(selected.maxLines, 2);
      expect(selected.softWrap, isTrue);

      await tester.tap(find.byType(OutlinedButton));
      await tester.pumpAndSettle();

      final Iterable<Text> longTexts = tester.widgetList<Text>(
        find.text(longLabel),
      );
      expect(longTexts, hasLength(2));
      for (final Text text in longTexts) {
        expect(text.maxLines, 2);
        expect(text.softWrap, isTrue);
      }
    });

    testWidgets('Android stock DropdownMenu caps menuHeight to the screen '
        '(no off-screen overflow with many options)', (tester) async {
      final List<String> many = List<String>.generate(
        40,
        (int i) => 'Option $i',
      );
      await tester.pumpWidget(
        buildTestApp(
          FushiDropdown<String>(
            options: many,
            initialOption: 'Option 0',
            generateLabel: (String v) => v,
            onChanged: (_) {},
          ),
          theme: ThemeData.light(
            useMaterial3: true,
          ).copyWith(platform: TargetPlatform.android),
        ),
      );

      final DropdownMenu<String> dropdown = tester.widget(
        find.byType(DropdownMenu<String>),
      );
      final double screenHeight =
          tester.view.physicalSize.height / tester.view.devicePixelRatio;
      // A bounded menu means the 40-item list scrolls WITHIN the screen instead
      // of running its bottom entries off the bottom edge.
      expect(dropdown.menuHeight, isNotNull);
      expect(dropdown.menuHeight, lessThanOrEqualTo(screenHeight));
    });

    testWidgets('MenuAnchor trigger registers with the focus root', (
      tester,
    ) async {
      await tester.pumpWidget(
        buildTestApp(
          FushiFocusRoot(
            child: FushiDropdown<String>(
              focusId: const FushiFocusId('fruit-dropdown'),
              options: const ['A', 'B'],
              initialOption: 'A',
              generateLabel: (v) => v,
              onChanged: (_) {},
            ),
          ),
          theme: ThemeData.light(
            useMaterial3: true,
          ).copyWith(platform: TargetPlatform.windows),
        ),
      );
      await tester.pump();

      final FushiFocusController controller = FushiFocusRoot.controllerOf(
        tester.element(find.text('A')),
      );

      expect(
        controller.requestById(const FushiFocusId('fruit-dropdown')),
        isTrue,
      );
      await tester.pump();
      expect(controller.activeId, const FushiFocusId('fruit-dropdown'));

      expect(find.byType(MenuItemButton), findsNothing);
      Actions.maybeInvoke<ActivateIntent>(
        controller.activeContext!,
        const ActivateIntent(),
      );
      await tester.pumpAndSettle();
      expect(find.byType(MenuItemButton), findsNWidgets(2));
    });
    // BUG-6274：MenuAnchor 路径以前用 LayoutBuilder 量父级宽；LayoutBuilder 不支持固有尺寸，
    // 放进 AlertDialog（内容套 IntrinsicWidth）在桌面端 debug 下断言、对话框整块布局失败。
    testWidgets('MenuAnchor dropdown lays out inside an AlertDialog on desktop '
        'and opens a menu as wide as its trigger', (tester) async {
      await tester.pumpWidget(
        buildTestApp(
          Builder(
            builder: (BuildContext context) => AlertDialog(
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  const Text('Deck'),
                  FushiDropdown<String>(
                    options: const <String>['Same as settings', 'Mining'],
                    initialOption: 'Same as settings',
                    generateLabel: (String v) => v,
                    onChanged: (_) {},
                  ),
                ],
              ),
            ),
          ),
          theme: ThemeData.light(
            useMaterial3: true,
          ).copyWith(platform: TargetPlatform.windows),
        ),
      );
      expect(tester.takeException(), isNull);

      final Finder trigger = find.byType(OutlinedButton);
      expect(trigger, findsOneWidget);
      final double triggerWidth = tester.getSize(trigger).width;
      expect(triggerWidth, greaterThan(0));

      await tester.tap(trigger);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final Finder item = find.widgetWithText(MenuItemButton, 'Mining');
      expect(item, findsOneWidget);
      expect(tester.getSize(item).width, moreOrLessEquals(triggerWidth));
    });
  });
}
