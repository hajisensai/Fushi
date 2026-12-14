import 'dart:math' as math;

import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/game_stream_lookup_layout.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_resource_source.dart';
import 'package:fushi/src/pages/implementations/game_stream_line_font_fit.dart';
import 'package:fushi/src/pages/implementations/game_stream_page.dart';
import 'package:fushi/src/platform/host_platform.dart';
import 'package:fushi/src/sync/game_stream_client.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/sync/game_stream/game_stream_protocol.dart';
import 'package:material_ui/material_ui.dart';

/// iPad landscape window from the report (logical points).
const Size _ipadLandscape = Size(1389, 970);

void main() {
  group('lookup rail resize (feedback VpZ7sr2qU8)', () {
    testWidgets('dragging the line edge grows the area and zooms the text, '
        'and persists once on release', (WidgetTester tester) async {
      final List<GameStreamLookupLayout> saved = <GameStreamLookupLayout>[];
      await _pumpPage(tester, onChanged: saved.add);
      expect(_lineHeight(tester), GameStreamLookupLayout.defaultLineHeight);
      _expectLineFitted(tester);
      // 反馈 eXmW0_Kjer：短台词放大到填满区域，而不是停在等比字号。
      expect(
        _lineFontSize(tester),
        greaterThan(GameStreamLookupLayout.baseFontSize),
      );
      final double before = _lineFontSize(tester)!;

      await tester.drag(
        find.byKey(GameStreamPage.lineResizeHandleKey),
        const Offset(0, 140),
      );
      await tester.pumpAndSettle();

      expect(_lineHeight(tester), 280);
      _expectLineFitted(tester);
      expect(_lineFontSize(tester), greaterThan(before));
      expect(saved, const <GameStreamLookupLayout>[
        GameStreamLookupLayout(lineHeight: 280),
      ]);
    });

    testWidgets('line area stops at its minimum and maximum', (
      WidgetTester tester,
    ) async {
      final List<GameStreamLookupLayout> saved = <GameStreamLookupLayout>[];
      await _pumpPage(tester, onChanged: saved.add);

      await tester.drag(
        find.byKey(GameStreamPage.lineResizeHandleKey),
        const Offset(0, 800),
      );
      await tester.pumpAndSettle();
      expect(_lineHeight(tester), GameStreamLookupLayout.maxLineHeight);
      _expectLineFitted(tester);

      await tester.drag(
        find.byKey(GameStreamPage.lineResizeHandleKey),
        const Offset(0, -900),
      );
      await tester.pumpAndSettle();
      expect(_lineHeight(tester), GameStreamLookupLayout.minLineHeight);
      _expectLineFitted(tester);
      expect(saved.last.lineHeight, GameStreamLookupLayout.minLineHeight);
    });

    testWidgets('line area leaves the dictionary its minimum height', (
      WidgetTester tester,
    ) async {
      // A short window: the rail is 400 tall, so the limit is 400 - 120.
      await _pumpPage(tester, size: const Size(1000, 400));
      await tester.drag(
        find.byKey(GameStreamPage.lineResizeHandleKey),
        const Offset(0, 600),
      );
      await tester.pumpAndSettle();
      expect(
        _lineHeight(tester),
        400 - GameStreamLookupLayout.minDictionaryHeight,
      );
    });

    testWidgets('dragging the rail edge widens the side panel within limits', (
      WidgetTester tester,
    ) async {
      final List<GameStreamLookupLayout> saved = <GameStreamLookupLayout>[];
      await _pumpPage(tester, onChanged: saved.add);
      expect(_railWidth(tester), GameStreamLookupLayout.defaultRailWidth);

      await tester.drag(
        find.byKey(GameStreamPage.railResizeHandleKey),
        const Offset(-100, 0),
      );
      await tester.pumpAndSettle();
      expect(_railWidth(tester), 460);
      expect(saved.last.railWidth, 460);

      await tester.drag(
        find.byKey(GameStreamPage.railResizeHandleKey),
        const Offset(-900, 0),
      );
      await tester.pumpAndSettle();
      expect(_railWidth(tester), GameStreamLookupLayout.maxRailWidth);

      await tester.drag(
        find.byKey(GameStreamPage.railResizeHandleKey),
        const Offset(900, 0),
      );
      await tester.pumpAndSettle();
      expect(_railWidth(tester), GameStreamLookupLayout.minRailWidth);
      expect(saved.last.railWidth, GameStreamLookupLayout.minRailWidth);
    });

    testWidgets('rail leaves the video its minimum width', (
      WidgetTester tester,
    ) async {
      await _pumpPage(tester, size: const Size(800, 600));
      await tester.drag(
        find.byKey(GameStreamPage.railResizeHandleKey),
        const Offset(-600, 0),
      );
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.byKey(GameStreamPage.videoKey)).width,
        GameStreamLookupLayout.minVideoWidth,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('a stored layout is restored when the page opens', (
      WidgetTester tester,
    ) async {
      await _pumpPage(
        tester,
        layout: const GameStreamLookupLayout(railWidth: 520, lineHeight: 210),
      );
      expect(_railWidth(tester), 520);
      expect(_lineHeight(tester), 210);
      _expectLineFitted(tester);
    });

    testWidgets('handles have 48dp touch targets and resize cursors', (
      WidgetTester tester,
    ) async {
      await _pumpPage(tester);
      final Finder line = find.byKey(GameStreamPage.lineResizeHandleKey);
      final Finder rail = find.byKey(GameStreamPage.railResizeHandleKey);
      expect(tester.getSize(line).height, greaterThanOrEqualTo(48));
      expect(tester.getSize(rail).width, greaterThanOrEqualTo(48));

      final TestGesture mouse = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
      );
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: tester.getCenter(line));
      await tester.pump();
      expect(
        RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
        SystemMouseCursors.resizeUpDown,
      );
      await mouse.moveTo(tester.getCenter(rail));
      await tester.pump();
      expect(
        RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
        SystemMouseCursors.resizeLeftRight,
      );
    });

    testWidgets('mouse drag on the line edge resizes like touch', (
      WidgetTester tester,
    ) async {
      await _pumpPage(tester);
      await tester.drag(
        find.byKey(GameStreamPage.lineResizeHandleKey),
        const Offset(0, 60),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(_lineHeight(tester), 200);
    });

    testWidgets('a focused handle resizes with arrow keys', (
      WidgetTester tester,
    ) async {
      final List<GameStreamLookupLayout> saved = <GameStreamLookupLayout>[];
      await _pumpPage(tester, onChanged: saved.add);
      Focus.of(
        tester.element(
          find.descendant(
            of: find.byKey(GameStreamPage.lineResizeHandleKey),
            matching: find.byType(MouseRegion),
          ),
        ),
      ).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(
        _lineHeight(tester),
        GameStreamLookupLayout.defaultLineHeight +
            GameStreamLookupLayout.keyboardStep,
      );

      Focus.of(
        tester.element(
          find.descendant(
            of: find.byKey(GameStreamPage.railResizeHandleKey),
            matching: find.byType(MouseRegion),
          ),
        ),
      ).requestFocus();
      await tester.pump();
      // Left moves the edge left: a wider rail.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      expect(
        _railWidth(tester),
        GameStreamLookupLayout.defaultRailWidth +
            GameStreamLookupLayout.keyboardStep,
      );
      expect(saved.length, 2);
    });

    testWidgets('portrait layout keeps the line resize handle', (
      WidgetTester tester,
    ) async {
      await _pumpPage(tester, size: const Size(600, 900));
      expect(find.byKey(GameStreamPage.railResizeHandleKey), findsNothing);
      expect(
        find.byKey(GameStreamPage.compactRailResizeHandleKey),
        findsOneWidget,
      );
      await tester.drag(
        find.byKey(GameStreamPage.lineResizeHandleKey),
        const Offset(0, 40),
      );
      await tester.pumpAndSettle();
      expect(_lineHeight(tester), 180);
    });
  });

  group('narrow layout panel resize', () {
    // Phone portrait: the body is 844 tall, the boundary strip takes 8.
    const Size phone = Size(390, 844);
    const double body = 844 - 8;

    testWidgets('dragging the panel edge up grows the panel and persists', (
      WidgetTester tester,
    ) async {
      final List<GameStreamLookupLayout> saved = <GameStreamLookupLayout>[];
      await _pumpPage(tester, size: phone, onChanged: saved.add);
      // Unresized default: half the body, capped at 360.
      expect(_videoHeight(tester), body - 360);

      await tester.drag(
        find.byKey(GameStreamPage.compactRailResizeHandleKey),
        const Offset(0, -100),
      );
      await tester.pumpAndSettle();
      expect(_videoHeight(tester), body - 460);
      expect(saved, const <GameStreamLookupLayout>[
        GameStreamLookupLayout(compactRailHeight: 460),
      ]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('panel stops at its minimum and leaves the video room for '
        'the pad', (WidgetTester tester) async {
      await _pumpPage(tester, size: phone);
      await tester.drag(
        find.byKey(GameStreamPage.compactRailResizeHandleKey),
        const Offset(0, -900),
      );
      await tester.pumpAndSettle();
      expect(_videoHeight(tester), GameStreamLookupLayout.minVideoHeight);
      expect(tester.takeException(), isNull);

      await tester.drag(
        find.byKey(GameStreamPage.compactRailResizeHandleKey),
        const Offset(0, 900),
      );
      await tester.pumpAndSettle();
      expect(
        _videoHeight(tester),
        body - GameStreamLookupLayout.minCompactRailHeight,
      );
    });

    // BUG-3253：横屏小手机（宽 < 700 走窄布局）弹出软键盘后，body 只剩一两百
    // 高。面板最小高度定死 200 时比 body 还高，画面被挤成 0、外层 Column 溢出；
    // 改前的实现是 min(360, h*0.5)，不会溢出。body 放不下两者下限时退回对半分。
    for (final double height in <double>[420, 260, 200, 150, 90]) {
      testWidgets('a body too short for both minimums is split in half '
          'instead of overflowing ($height tall)', (WidgetTester tester) async {
        final List<GameStreamLookupLayout> saved = <GameStreamLookupLayout>[];
        await _pumpPage(
          tester,
          size: Size(680, height),
          layout: const GameStreamLookupLayout(compactRailHeight: 420),
          onChanged: saved.add,
        );
        // 画面里的手柄按键、面板里的词条在这么矮的 body 里放不下是改前就有的
        // 内部溢出（改前同样对半分）；这里只钉外层：画面 + 分隔条 + 面板 = body。
        tester.takeException();
        final double shortBody = height - 8;
        expect(_videoHeight(tester), closeTo(shortBody / 2, 0.01));
        expect(
          _videoHeight(tester) +
              8 +
              const GameStreamLookupLayout(
                compactRailHeight: 420,
              ).effectiveCompactRailHeight(shortBody),
          closeTo(height, 0.01),
        );

        // 这时拖分隔条不能把存着的高度改写成下限。
        await tester.drag(
          find.byKey(GameStreamPage.compactRailResizeHandleKey),
          const Offset(0, 40),
        );
        await tester.pumpAndSettle();
        tester.takeException();
        expect(
          saved.where((GameStreamLookupLayout l) => l.compactRailHeight != 420),
          isEmpty,
        );
      });
    }

    testWidgets('a stored panel height is restored', (
      WidgetTester tester,
    ) async {
      await _pumpPage(
        tester,
        size: phone,
        layout: const GameStreamLookupLayout(compactRailHeight: 300),
      );
      expect(_videoHeight(tester), body - 300);
    });

    testWidgets('panel handle: 48dp target, resize cursor, arrow keys', (
      WidgetTester tester,
    ) async {
      final List<GameStreamLookupLayout> saved = <GameStreamLookupLayout>[];
      await _pumpPage(tester, size: phone, onChanged: saved.add);
      final Finder handle = find.byKey(
        GameStreamPage.compactRailResizeHandleKey,
      );
      expect(tester.getSize(handle).height, greaterThanOrEqualTo(48));

      final TestGesture mouse = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
      );
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: tester.getCenter(handle));
      await tester.pump();
      expect(
        RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
        SystemMouseCursors.resizeUpDown,
      );

      Focus.of(
        tester.element(
          find.descendant(of: handle, matching: find.byType(MouseRegion)),
        ),
      ).requestFocus();
      await tester.pump();
      // Up moves the edge up: a taller panel.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(
        _videoHeight(tester),
        body - 360 - GameStreamLookupLayout.keyboardStep,
      );
      expect(saved.last.compactRailHeight, 360 + 16);
    });
  });

  group('game text off (decision TakKGG0dRK)', () {
    testWidgets('a stored "panel off" opens with the video on the whole page', (
      WidgetTester tester,
    ) async {
      await _pumpPage(
        tester,
        layout: const GameStreamLookupLayout(panelVisible: false),
      );
      expect(find.byKey(GameStreamPage.transcriptKey), findsNothing);
      expect(find.byKey(GameStreamPage.dictionaryKey), findsNothing);
      expect(find.byKey(GameStreamPage.railResizeHandleKey), findsNothing);
      expect(
        tester.getSize(find.byKey(GameStreamPage.videoKey)),
        _ipadLandscape,
      );
    });

    testWidgets('hiding the panel is saved, geometry kept; showing it again '
        'is saved too', (WidgetTester tester) async {
      final List<GameStreamLookupLayout> saved = <GameStreamLookupLayout>[];
      await _pumpPage(
        tester,
        layout: const GameStreamLookupLayout(railWidth: 444),
        onChanged: saved.add,
      );
      expect(find.byKey(GameStreamPage.transcriptKey), findsOneWidget);

      await tester.tap(find.byTooltip(t.game_stream_lookup_toggle));
      await tester.pumpAndSettle();
      expect(find.byKey(GameStreamPage.transcriptKey), findsNothing);
      expect(saved, const <GameStreamLookupLayout>[
        GameStreamLookupLayout(railWidth: 444, panelVisible: false),
      ]);

      await tester.tap(find.byTooltip(t.game_stream_lookup_toggle));
      await tester.pumpAndSettle();
      expect(find.byKey(GameStreamPage.transcriptKey), findsOneWidget);
      expect(saved.last, const GameStreamLookupLayout(railWidth: 444));
      expect(saved, hasLength(2));
    });
  });

  group('full screen (decision TakKGG0dRK)', () {
    late List<MethodCall> platformCalls;

    setUp(() {
      platformCalls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (
            MethodCall call,
          ) async {
            if (call.method.startsWith('SystemChrome.setEnabledSystemUI')) {
              platformCalls.add(call);
            }
            return null;
          });
    });

    tearDown(() {
      debugHostPlatformOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    for (final HostPlatform mobile in <HostPlatform>[
      HostPlatform.android,
      HostPlatform.ios,
    ]) {
      testWidgets('${mobile.wireName}: the system bars are hidden while the '
          'stream is open and given back to the home shell after', (
        WidgetTester tester,
      ) async {
        debugHostPlatformOverride = mobile;
        await _pumpPage(tester);
        expect(platformCalls.map((MethodCall call) => call.arguments), <Object>[
          'SystemUiMode.immersiveSticky',
        ]);

        // Back from the notification shade / another app: hidden again.
        platformCalls.clear();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(platformCalls.map((MethodCall call) => call.arguments), <Object>[
          'SystemUiMode.immersiveSticky',
        ]);

        platformCalls.clear();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        // setHomeShellSystemUiMode: every overlay back, then edge-to-edge.
        expect(platformCalls.map((MethodCall call) => call.method), <String>[
          'SystemChrome.setEnabledSystemUIOverlays',
          'SystemChrome.setEnabledSystemUIMode',
        ]);
        expect(platformCalls.last.arguments, 'SystemUiMode.edgeToEdge');
      });
    }

    testWidgets('desktop has no system bars to manage', (
      WidgetTester tester,
    ) async {
      debugHostPlatformOverride = HostPlatform.windows;
      await _pumpPage(tester);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(platformCalls, isEmpty);
    });
  });

  group('GameStreamLookupLayout', () {
    test(
      'panel visibility round-trips; values stored before it decode shown',
      () {
        const GameStreamLookupLayout hidden = GameStreamLookupLayout(
          railWidth: 444,
          panelVisible: false,
        );
        expect(GameStreamLookupLayout.fromJson(hidden.toJson()), hidden);
        expect(hidden.copyWith(lineHeight: 200).panelVisible, isFalse);
        expect(
          GameStreamLookupLayout.fromJson(const <String, Object?>{
            'railWidth': 444,
            'lineHeight': 222,
          }).panelVisible,
          isTrue,
        );
        expect(
          GameStreamLookupLayout.fromJson(const <String, Object?>{
            'panelVisible': 'no',
          }).panelVisible,
          isTrue,
        );
      },
    );

    test('json round-trips and clamps hostile values', () {
      const GameStreamLookupLayout layout = GameStreamLookupLayout(
        railWidth: 444,
        lineHeight: 222,
      );
      expect(GameStreamLookupLayout.fromJson(layout.toJson()), layout);
      const GameStreamLookupLayout narrow = GameStreamLookupLayout(
        compactRailHeight: 333,
      );
      expect(GameStreamLookupLayout.fromJson(narrow.toJson()), narrow);
      expect(
        GameStreamLookupLayout.fromJson(const <String, Object?>{
          'compactRailHeight': 5,
        }).compactRailHeight,
        GameStreamLookupLayout.minCompactRailHeight,
      );
      expect(
        GameStreamLookupLayout.fromJson(const <String, Object?>{
          'railWidth': 99999,
          'lineHeight': -5,
        }),
        const GameStreamLookupLayout(
          railWidth: GameStreamLookupLayout.maxRailWidth,
          lineHeight: GameStreamLookupLayout.minLineHeight,
        ),
      );
      expect(
        GameStreamLookupLayout.fromJson(const <String, Object?>{
          'railWidth': 'wide',
        }),
        const GameStreamLookupLayout(),
      );
      expect(
        GameStreamLookupLayout.fromJson('garbage'),
        const GameStreamLookupLayout(),
      );
    });

    test('persists through preferences and stays on this device', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        DatabaseConnection(NativeDatabase.memory()),
      );
      addTearDown(db.close);
      final PreferencesRepository prefs = PreferencesRepository(db);
      await prefs.loadFromDb();
      expect(prefs.gameStreamLookupLayout, const GameStreamLookupLayout());
      const GameStreamLookupLayout layout = GameStreamLookupLayout(
        railWidth: 500,
        lineHeight: 260,
        compactRailHeight: 320,
        panelVisible: false,
      );
      await prefs.setGameStreamLookupLayout(layout);
      prefs.dispose();

      final PreferencesRepository reopened = PreferencesRepository(db);
      await reopened.loadFromDb();
      addTearDown(reopened.dispose);
      expect(reopened.gameStreamLookupLayout, layout);
      expect(
        SyncRepository.deviceLocalPrefKeys.keys,
        contains(kGameStreamLookupLayoutPrefKey),
      );
    });
  });
  group('fit-to-area line size (feedback eXmW0_Kjer)', () {
    TextStyle style(double size) => TextStyle(fontSize: size, height: 1.25);

    test('a short line grows past the proportional floor to fill the area', () {
      final double size = gameStreamFitLineFontSize(
        text: 'みたい',
        styleFor: style,
        width: 300,
        height: 200,
        floor: 14,
      );
      expect(size, greaterThan(14));
      expect(size, lessThanOrEqualTo(GameStreamLookupLayout.maxFitFontSize));
    });

    test('the ceiling caps a tiny line in a huge area', () {
      expect(
        gameStreamFitLineFontSize(
          text: 'あ',
          styleFor: style,
          width: 2000,
          height: 2000,
          floor: 14,
        ),
        GameStreamLookupLayout.maxFitFontSize,
      );
    });

    test('a line that does not fit even at the floor keeps the floor', () {
      expect(
        gameStreamFitLineFontSize(
          text: 'あ' * 400,
          styleFor: style,
          width: 200,
          height: 60,
          floor: 14,
        ),
        14,
      );
    });
  });
}

Future<void> _pumpPage(
  WidgetTester tester, {
  Size size = _ipadLandscape,
  GameStreamLookupLayout layout = const GameStreamLookupLayout(),
  ValueChanged<GameStreamLookupLayout>? onChanged,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final GameStreamLookupController controller =
      GameStreamLookupController(
        lookupClient: _Lookup(),
        streamClient: FushiGameStreamClient(transport: _Transport()),
        clientId: 'c1',
      )..applyTextEvent(
        GameStreamTextEvent(
          sessionId: 's1',
          lineId: 'line-1',
          text: 'みたいなもの',
          timestampMs: 1,
        ),
      );
  addTearDown(controller.dispose);
  final GameStreamInputComposer composer = GameStreamInputComposer(
    sessionId: 's1',
    clientId: 'c1',
    sender: (_) async => null,
  );
  addTearDown(composer.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: GameStreamPage(
        sessionId: 's1',
        clientId: 'c1',
        inputComposer: composer,
        lookupController: controller,
        videoPlaceholder: const Text('frame'),
        lookupLayout: layout,
        onLookupLayoutChanged: onChanged,
      ),
    ),
  );
  await tester.pumpAndSettle();
  addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
}

double _lineHeight(WidgetTester tester) => tester
    .getSize(
      find.ancestor(
        of: find.byKey(GameStreamPage.transcriptKey),
        matching: find.byType(SingleChildScrollView),
      ),
    )
    .height;

double _videoHeight(WidgetTester tester) =>
    tester.getSize(find.byKey(GameStreamPage.videoKey)).height;

double _railWidth(WidgetTester tester) =>
    tester.getSize(find.byKey(GameStreamPage.dictionaryKey)).width;

/// The line is laid out at its fit-to-area size: never below the proportional
/// floor, never above the fit ceiling, and the paragraph ends above the line
/// area's bottom padding (the resize handle's reach).
void _expectLineFitted(WidgetTester tester) {
  final double area = _lineHeight(tester);
  final double size = _lineFontSize(tester)!;
  final double floor = GameStreamLookupLayout.fontSizeFor(area);
  expect(size, greaterThanOrEqualTo(floor));
  expect(
    size,
    lessThanOrEqualTo(math.max(floor, GameStreamLookupLayout.maxFitFontSize)),
  );
  final Rect text = tester.getRect(
    find.byKey(GameStreamPage.transcriptTextKey),
  );
  final Rect box = tester.getRect(
    find.ancestor(
      of: find.byKey(GameStreamPage.transcriptKey),
      matching: find.byType(SingleChildScrollView),
    ),
  );
  expect(text.bottom, lessThanOrEqualTo(box.bottom - 16 + 0.01));
}

double? _lineFontSize(WidgetTester tester) {
  final InlineSpan span = tester
      .widget<RichText>(find.byKey(GameStreamPage.transcriptTextKey))
      .text;
  double? size = span.style?.fontSize;
  span.visitChildren((InlineSpan child) {
    size ??= child.style?.fontSize;
    return size == null;
  });
  return size;
}

class _Lookup implements GameStreamDictionaryLookup {
  @override
  DictionaryPopupResourceSource? get popupResources => null;

  @override
  Future<DictionarySearchResult?> searchDictionary({
    required String term,
    required bool wildcards,
    required int maximumTerms,
  }) async => null;
}

class _Transport implements GameStreamTransport {
  @override
  Future<GameStreamPostResult> post({
    required String path,
    required Map<String, dynamic> body,
    required Duration timeout,
  }) async => const GameStreamPostResult(json: null);
}
