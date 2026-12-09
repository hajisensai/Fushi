import 'package:flutter/services.dart'
    show KeyDownEvent, LogicalKeyboardKey, PhysicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/audiobook_file_order_section.dart';
import 'package:fushi/src/media/drag_drop/drop_classification.dart';
import 'package:fushi/src/media/drag_drop/import_dialog_drop.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:material_ui/material_ui.dart';

/// 提案 6 第一步 / BUG-5841：选多个音频时把导入会用的播放顺序画出来。
ThemeData _appleTheme() => buildFushiThemeData(
  scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
  textTheme: Typography.material2021().black,
  glass: FushiGlassMaterial.minimal,
  glassDesign: true,
).copyWith(platform: TargetPlatform.windows);

Widget _host(Widget child, {bool apple = false}) => TranslationProvider(
  child: MaterialApp(
    theme: apple ? _appleTheme() : null,
    home: Scaffold(
      body: Builder(
        builder: (BuildContext context) {
          expect(isGlassDesign(context), apple);
          return SingleChildScrollView(child: child);
        },
      ),
    ),
  ),
);

List<String> _rowLabels(WidgetTester tester, int count) => <String>[
  for (int i = 0; i < count; i++)
    tester
        .getSemantics(
          find.byKey(ValueKey<String>('audiobook-file-order-row-$i')),
        )
        .label,
];

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  for (final bool apple in <bool>[false, true]) {
    final String design = apple ? 'apple' : 'md3';

    testWidgets('$design: empty and single file draw nothing', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _host(
          const Column(
            children: <Widget>[
              AudiobookFileOrderSection(paths: <String>[]),
              AudiobookFileOrderSection(paths: <String>['/a/only.mp3']),
            ],
          ),
          apple: apple,
        ),
      );
      expect(
        find.byKey(const ValueKey<String>('audiobook-file-order-section')),
        findsNothing,
      );
      expect(find.text(t.audiobook_file_order_title), findsNothing);
    });

    testWidgets('$design: collapsed shows the count, expanding lists the '
        'given order with numbers', (WidgetTester tester) async {
      final SemanticsHandle semantics = tester.ensureSemantics();
      // 已是播放顺序的列表（调用方负责排好）：件原样画，不重排。
      const List<String> paths = <String>[
        '/book/Part 1.mp3',
        '/book/Part 2.mp3',
        '/book/Part 10.mp3',
      ];
      await tester.pumpWidget(
        _host(const AudiobookFileOrderSection(paths: paths), apple: apple),
      );
      expect(find.text(t.audiobook_file_order_title), findsOneWidget);
      expect(find.text(t.file_count(count: 3)), findsOneWidget);
      expect(find.text('Part 10.mp3'), findsNothing);

      await tester.tap(find.text(t.audiobook_file_order_title));
      await tester.pumpAndSettle();

      expect(find.text(t.audiobook_file_order_hint), findsOneWidget);
      final double y1 = tester.getTopLeft(find.text('Part 1.mp3')).dy;
      final double y2 = tester.getTopLeft(find.text('Part 2.mp3')).dy;
      final double y10 = tester.getTopLeft(find.text('Part 10.mp3')).dy;
      expect(y1 < y2 && y2 < y10, isTrue);
      expect(_rowLabels(tester, 3), <String>[
        t.audiobook_file_order_item_semantics(
          index: 1,
          total: 3,
          name: 'Part 1.mp3',
        ),
        t.audiobook_file_order_item_semantics(
          index: 2,
          total: 3,
          name: 'Part 2.mp3',
        ),
        t.audiobook_file_order_item_semantics(
          index: 3,
          total: 3,
          name: 'Part 10.mp3',
        ),
      ]);
      expect(tester.takeException(), isNull);
      semantics.dispose();
    });
  }

  testWidgets('durations show when known; same-named files show their folder', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      _host(
        const AudiobookFileOrderSection(
          paths: <String>['/b/CD1/01.mp3', '/b/CD2/01.mp3', '/b/CD2/02.mp3'],
          durationsMs: <int?>[65000, null, 0],
          initiallyExpanded: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('CD1/01.mp3'), findsOneWidget);
    expect(find.text('CD2/01.mp3'), findsOneWidget);
    expect(find.text('02.mp3'), findsOneWidget);
    expect(find.text('1:05'), findsOneWidget);
    expect(
      tester
          .getSemantics(
            find.byKey(const ValueKey<String>('audiobook-file-order-row-0')),
          )
          .value,
      '1:05',
    );
    semantics.dispose();
  });

  testWidgets('hundreds of files scroll inside a bounded box and the list is '
      'keyboard scrollable', (WidgetTester tester) async {
    final List<String> paths = <String>[
      for (int i = 1; i <= 300; i++) '/long/track $i.mp3',
    ];
    await tester.pumpWidget(
      _host(AudiobookFileOrderSection(paths: paths, initiallyExpanded: true)),
    );
    await tester.pumpAndSettle();

    final Finder list = find.byKey(
      const ValueKey<String>('audiobook-file-order-list'),
    );
    expect(tester.getSize(list).height, lessThan(600));
    expect(find.text('track 300.mp3'), findsOneWidget);
    expect(find.text('track 300.mp3').hitTestable(), findsNothing);

    final FocusNode node = Focus.of(tester.element(find.text('track 1.mp3')));
    expect(node.canRequestFocus, isTrue);
    node.requestFocus();
    await tester.pump();

    expect(await tester.sendKeyEvent(LogicalKeyboardKey.end), isTrue);
    await tester.pump();
    expect(find.text('track 300.mp3').hitTestable(), findsOneWidget);
    // 到底了：↓ 不再吃掉（ignored），交还给方向导航。
    expect(
      node.onKeyEvent!(
        node,
        const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.arrowDown,
          logicalKey: LogicalKeyboardKey.arrowDown,
          timeStamp: Duration.zero,
        ),
      ),
      KeyEventResult.ignored,
    );
    expect(
      node.onKeyEvent!(
        node,
        const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.arrowUp,
          logicalKey: LogicalKeyboardKey.arrowUp,
          timeStamp: Duration.zero,
        ),
      ),
      KeyEventResult.handled,
    );
    expect(await tester.sendKeyEvent(LogicalKeyboardKey.home), isTrue);
    await tester.pump();
    expect(find.text('track 1.mp3').hitTestable(), findsOneWidget);
    expect(find.text('track 300.mp3').hitTestable(), findsNothing);
  });

  testWidgets('a short list takes no tab stop', (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(
        const AudiobookFileOrderSection(
          paths: <String>['/a/1.mp3', '/a/2.mp3'],
          initiallyExpanded: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final FocusNode node = Focus.of(tester.element(find.text('1.mp3')));
    expect(node.canRequestFocus, isFalse);
  });

  testWidgets('confirmAudiobookFileOrder skips one file and shows the order '
      'for several', (WidgetTester tester) async {
    late BuildContext ctx;
    await tester.pumpWidget(
      _host(
        Builder(
          builder: (BuildContext context) {
            ctx = context;
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    expect(
      await confirmAudiobookFileOrder(
        context: ctx,
        paths: const <String>['/a/1.mp3'],
        title: 'Relocate?',
        message: 'msg',
        confirmLabel: 'Go',
      ),
      isTrue,
    );
    expect(find.text('Relocate?'), findsNothing);

    final Future<bool> pending = confirmAudiobookFileOrder(
      context: ctx,
      paths: const <String>['/a/2.mp3', '/a/1.mp3'],
      title: 'Relocate?',
      message: 'Check the order',
      confirmLabel: 'Go',
    );
    await tester.pumpAndSettle();
    expect(find.text('Relocate?'), findsOneWidget);
    expect(find.text('Check the order'), findsOneWidget);
    // 原样画传进来的顺序（重新定位的列表已经过 orderAudiobookFiles）。
    expect(
      tester.getTopLeft(find.text('2.mp3')).dy,
      lessThan(tester.getTopLeft(find.text('1.mp3')).dy),
    );
    await tester.tap(find.text('Go'));
    await tester.pumpAndSettle();
    expect(await pending, isTrue);
  });

  group('drops arrive in play order', () {
    test('classifyDroppedFiles orders audio, not drop order', () {
      final DroppedFiles files = classifyDroppedFiles(<String>[
        '/d/Part 10.mp3',
        '/d/notes.srt',
        '/d/Part 2.mp3',
        '/d/Part 1.mp3',
      ]);
      expect(files.audios, <String>[
        '/d/Part 1.mp3',
        '/d/Part 2.mp3',
        '/d/Part 10.mp3',
      ]);
      expect(resolveAudiobookDialogDrop(files).audioPaths, files.audios);
      expect(resolveBookDialogDrop(files).audioPaths, files.audios);
    });
  });
}
