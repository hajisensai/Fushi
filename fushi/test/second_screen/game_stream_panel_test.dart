import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/dictionary/word_audio_request.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/game_stream_button_profile.dart';
import 'package:fushi/src/models/game_stream_lookup_layout.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_resource_source.dart';
import 'package:fushi/src/pages/implementations/game_stream_companion_page.dart';
import 'package:fushi/src/pages/implementations/game_stream_page.dart';
import 'package:fushi/src/pages/implementations/game_stream_settings_sheet.dart';
import 'package:fushi/src/second_screen/game_stream_panel_host.dart';
import 'package:fushi/src/sync/game_stream_client.dart';
import 'package:fushi/src/sync/game_stream_companion_bridge.dart';
import 'package:fushi/src/sync/game_stream_receiver.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/sync/game_stream/game_stream_protocol.dart';
import 'package:material_ui/material_ui.dart';
import '../helpers/real_until.dart';

const SecondScreenDisplayInfo _bottomScreen = SecondScreenDisplayInfo(
  id: 2,
  name: 'Bottom',
  widthPx: 1240,
  heightPx: 1080,
  widthDp: 620,
  heightDp: 540,
  densityDpi: 320,
);

/// Stands in for the shared host: show() brings the panel up at once.
class _FakeCompanionDisplay implements GameStreamPanelHost {
  _FakeCompanionDisplay({List<SecondScreenDisplayInfo>? displays})
    : _displays = ValueNotifier<List<SecondScreenDisplayInfo>>(
        displays ?? const <SecondScreenDisplayInfo>[_bottomScreen],
      );

  final ValueNotifier<List<SecondScreenDisplayInfo>> _displays;
  final ValueNotifier<bool> _attached = ValueNotifier<bool>(false);
  final StreamController<GameStreamCompanionMessage> _messages =
      StreamController<GameStreamCompanionMessage>.broadcast();
  final SecondScreenResets _resets = SecondScreenResets();
  final List<int> shown = <int>[];

  /// False: [show] only launches; the panel comes up on [attachPanel].
  bool attachOnShow = true;
  int dismissed = 0;
  final List<GameStreamCompanionHostMessage> sent =
      <GameStreamCompanionHostMessage>[];

  @override
  ValueListenable<List<SecondScreenDisplayInfo>> get displays => _displays;

  @override
  ValueListenable<bool> get attached => _attached;

  @override
  Stream<GameStreamCompanionMessage> get messages => _messages.stream;

  @override
  Listenable get resets => _resets;

  @override
  Future<void> start() async {}

  /// The next [show] fails as a call to a recreated Activity does.
  bool failNextShow = false;

  @override
  Future<void> show(int displayId) async {
    if (failNextShow) {
      failNextShow = false;
      throw MissingPluginException('no handler');
    }
    shown.add(displayId);
    if (attachOnShow) _attached.value = true;
  }

  /// The launched panel registered.
  void attachPanel() => _attached.value = true;

  /// The platform side was recreated (as the channel decodes
  /// `companionReset`): nothing is up, the current displays are pushed.
  void reset() {
    _attached.value = false;
    _displays.value = List<SecondScreenDisplayInfo>.of(_displays.value);
    _resets.fire();
  }

  @override
  Future<void> dismiss() async {
    dismissed++;
    _attached.value = false;
  }

  @override
  Future<void> send(GameStreamCompanionHostMessage message) async {
    // Round-trip through the wire format, as the real channel does.
    sent.add(GameStreamCompanionHostMessage.decode(message.encode()));
  }

  void fromCompanion(GameStreamCompanionMessage message) =>
      _messages.add(GameStreamCompanionMessage.decode(message.encode()));

  void setDisplays(List<SecondScreenDisplayInfo> displays) =>
      _displays.value = displays;

  /// The panel went away on its own (crash, closed itself, Activity torn
  /// down), with the display still there.
  void losePanel() => _attached.value = false;

  GameStreamCompanionState get lastState =>
      sent.whereType<GameStreamCompanionState>().last;

  @override
  void dispose() {}
}

class _Lookup implements GameStreamDictionaryLookup {
  final List<String> terms = <String>[];

  @override
  DictionaryPopupResourceSource? get popupResources => null;

  @override
  Future<DictionarySearchResult?> searchDictionary({
    required String term,
    required bool wildcards,
    required int maximumTerms,
  }) async {
    terms.add(term);
    return DictionarySearchResult(
      searchTerm: term,
      entries: <DictionaryEntry>[
        DictionaryEntry(word: term, reading: term, meaning: 'cat'),
      ],
    );
  }
}

class _Transport implements GameStreamTransport {
  @override
  Future<GameStreamPostResult> post({
    required String path,
    required Map<String, dynamic> body,
    required Duration timeout,
  }) async => GameStreamPostResult(
    json: path.endsWith('/mine')
        ? <String, dynamic>{
            'result': <String, dynamic>{
              'version': kGameStreamWireVersion,
              'ok': true,
            },
          }
        : null,
  );
}

/// A renderer that never touches the plugin, holding one remote audio track.
class _Renderer extends RTCVideoRenderer {
  MediaStream? stream;

  @override
  MediaStream? get srcObject => stream;

  @override
  set srcObject(MediaStream? value) => stream = value;
}

class _AudioTrack implements MediaStreamTrack {
  @override
  String get id => 'a1';

  @override
  bool enabled = true;

  @override
  String get kind => 'audio';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _AudioStream implements MediaStream {
  _AudioStream(this.track);

  final MediaStreamTrack track;

  @override
  List<MediaStreamTrack> getAudioTracks() => <MediaStreamTrack>[track];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _pumpFrames(WidgetTester tester) async {
  for (int i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

class _Harness {
  _Harness(this.tester, this.display, this.lookup, this.controller, this.sent);

  final WidgetTester tester;
  final _FakeCompanionDisplay display;
  final _Lookup lookup;
  final GameStreamLookupController controller;
  final List<GameStreamInputEvent> sent;
  GameStreamSecondScreen? savedSecondScreen;

  static Future<_Harness> pump(
    WidgetTester tester, {
    _FakeCompanionDisplay? display,
    GameStreamSecondScreen secondScreen = GameStreamSecondScreen.auto,
    FushiGameStreamReceiver? receiver,
    GameStreamVideoSettings settings = const GameStreamVideoSettings(),
    GameStreamLookupLayout lookupLayout = const GameStreamLookupLayout(),
  }) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final _FakeCompanionDisplay fake = display ?? _FakeCompanionDisplay();
    final _Lookup lookup = _Lookup();
    final GameStreamLookupController controller =
        GameStreamLookupController(
          lookupClient: lookup,
          streamClient: FushiGameStreamClient(transport: _Transport()),
          clientId: 'c1',
        )..applyTextEvent(
          GameStreamTextEvent(
            sessionId: 's1',
            lineId: 'line-1',
            text: '猫がいる',
            timestampMs: 1,
          ),
        );
    addTearDown(controller.dispose);
    final List<GameStreamInputEvent> sent = <GameStreamInputEvent>[];
    final GameStreamInputComposer composer = GameStreamInputComposer(
      sessionId: 's1',
      clientId: 'c1',
      sender: (GameStreamInputEvent event) async {
        sent.add(event);
        return GameStreamInputAck(sequence: event.sequence, accepted: true);
      },
    );
    addTearDown(composer.dispose);
    final _Harness harness = _Harness(tester, fake, lookup, controller, sent);
    await tester.pumpWidget(
      MaterialApp(
        home: GameStreamPage(
          sessionId: 's1',
          clientId: 'c1',
          inputComposer: composer,
          lookupController: controller,
          videoPlaceholder: const Text('frame'),
          receiver: receiver,
          settings: settings,
          lookupLayout: lookupLayout,
          companionDisplay: fake,
          secondScreen: secondScreen,
          onSecondScreenChanged: (GameStreamSecondScreen value) =>
              harness.savedSecondScreen = value,
        ),
      ),
    );
    // A receiver that never connects keeps the "waiting for video" progress
    // bar running, so those pages never settle: pump fixed frames instead.
    if (receiver == null) {
      await tester.pumpAndSettle();
    } else {
      await _pumpFrames(tester);
    }
    return harness;
  }

  Future<void> press(LogicalKeyboardKey key) async {
    await tester.sendKeyDownEvent(key, platform: 'android');
    await tester.sendKeyUpEvent(key, platform: 'android');
    await tester.pumpAndSettle();
  }

  Future<void> fromCompanion(GameStreamCompanionMessage message) async {
    display.fromCompanion(message);
    await tester.pumpAndSettle();
  }
}

void main() {
  testWidgets('with a second display the video fills the page and the line '
      'goes to the panel', (WidgetTester tester) async {
    final _Harness h = await _Harness.pump(tester);
    expect(h.display.shown, <int>[_bottomScreen.id]);
    expect(find.byKey(GameStreamPage.transcriptKey), findsNothing);
    expect(find.byKey(GameStreamPage.dictionaryKey), findsNothing);
    expect(
      tester.getSize(find.byKey(GameStreamPage.videoKey)).width,
      1280,
      reason: 'No rail beside the video',
    );
    expect(h.display.lastState.lineId, 'line-1');
    expect(h.display.lastState.lineText, '猫がいる');
    expect(h.display.lastState.mode, GameStreamInputMode.game);
    expect(
      h.display.sent.whereType<GameStreamCompanionResult>().single.resultJson,
      isNull,
    );
  });

  testWidgets('a tap on the panel looks up; the result is pushed', (
    WidgetTester tester,
  ) async {
    final _Harness h = await _Harness.pump(tester);
    await h.fromCompanion(
      const GameStreamCompanionLookupAt(lineId: 'line-1', index: 2),
    );
    expect(h.lookup.terms, <String>['いる']);
    final GameStreamCompanionResult result = h.display.sent
        .whereType<GameStreamCompanionResult>()
        .last;
    expect(result.resultJson, contains('いる'));
    expect(h.display.lastState.highlightStart, 2);

    // A tap on a line that is no longer current does nothing.
    await h.fromCompanion(
      const GameStreamCompanionLookupAt(lineId: 'old', index: 0),
    );
    expect(h.lookup.terms, <String>['いる']);
  });

  testWidgets('controller buttons still reach the game and drive the panel', (
    WidgetTester tester,
  ) async {
    final _Harness h = await _Harness.pump(tester);
    await h.press(LogicalKeyboardKey.gameButtonA);
    expect(h.sent.map((GameStreamInputEvent e) => e.button), <String?>[
      'confirm',
      'confirm',
    ]);
    // The main screen shows the mode once a controller is used.
    expect(find.byKey(GameStreamPage.modeChipKey), findsOneWidget);

    await h.press(LogicalKeyboardKey.gameButtonSelect);
    expect(h.display.lastState.mode, GameStreamInputMode.lookup);
    expect(h.display.lastState.caret, 0);
    await h.press(LogicalKeyboardKey.arrowRight);
    expect(h.display.lastState.caret, 1);
    await h.press(LogicalKeyboardKey.gameButtonA);
    expect(h.lookup.terms, <String>['がいる']);

    // The dictionary lives in the panel: its buttons become commands.
    await h.press(LogicalKeyboardKey.arrowDown);
    await h.press(LogicalKeyboardKey.gameButtonY);
    await h.press(LogicalKeyboardKey.gameButtonX);
    await h.press(LogicalKeyboardKey.arrowUp);
    expect(
      h.display.sent.whereType<GameStreamCompanionCommand>().map(
        (GameStreamCompanionCommand c) => c.command,
      ),
      <GameStreamCompanionDictionaryCommand>[
        GameStreamCompanionDictionaryCommand.entryNext,
        GameStreamCompanionDictionaryCommand.mineFirstVisible,
        GameStreamCompanionDictionaryCommand.playFirstVisibleAudio,
        GameStreamCompanionDictionaryCommand.entryPrevious,
      ],
    );

    // The panel's chip switches back.
    await h.fromCompanion(
      const GameStreamCompanionSetMode(GameStreamInputMode.game),
    );
    expect(h.display.lastState.mode, GameStreamInputMode.game);
  });

  testWidgets('the panel\'s requests are answered', (
    WidgetTester tester,
  ) async {
    final _Harness h = await _Harness.pump(tester);
    await h.fromCompanion(
      const GameStreamCompanionLookupAt(lineId: 'line-1', index: 0),
    );
    await h.fromCompanion(
      const GameStreamCompanionMineRequest(
        id: 41,
        fields: <String, String>{'Word': '猫'},
      ),
    );
    await h.fromCompanion(
      const GameStreamCompanionAudioRequest(
        id: 42,
        request: WordAudioRequest(expression: '猫', reading: 'ねこ'),
      ),
    );
    final Map<int, Object?> replies = <int, Object?>{
      for (final GameStreamCompanionReply reply
          in h.display.sent.whereType<GameStreamCompanionReply>())
        reply.id: reply.value,
    };
    expect(replies[41], GameStreamCompanionMineOutcome.ok.name);
    expect(replies.containsKey(42), isTrue);
    expect(replies[42], isNull, reason: 'No host audio source in this test');
    expect(h.display.lastState.mineFailed, isFalse);
    expect(h.display.lastState.mineMessage, isNotNull);
  });

  testWidgets('a fresh panel gets everything again', (
    WidgetTester tester,
  ) async {
    final _Harness h = await _Harness.pump(tester);
    final int before = h.display.sent.length;
    await h.fromCompanion(const GameStreamCompanionReady());
    final List<GameStreamCompanionHostMessage> resent = h.display.sent.sublist(
      before,
    );
    expect(resent.whereType<GameStreamCompanionState>(), hasLength(1));
    expect(resent.whereType<GameStreamCompanionResult>(), hasLength(1));
  });

  testWidgets('losing the display brings the inline rail back', (
    WidgetTester tester,
  ) async {
    final _Harness h = await _Harness.pump(tester);
    expect(find.byKey(GameStreamPage.transcriptKey), findsNothing);
    h.display.setDisplays(const <SecondScreenDisplayInfo>[]);
    await tester.pumpAndSettle();
    expect(h.display.dismissed, 1);
    expect(find.byKey(GameStreamPage.transcriptKey), findsOneWidget);

    // Plugged back in: the panel returns.
    h.display.setDisplays(const <SecondScreenDisplayInfo>[_bottomScreen]);
    await tester.pumpAndSettle();
    expect(h.display.shown, <int>[_bottomScreen.id, _bottomScreen.id]);
    expect(find.byKey(GameStreamPage.transcriptKey), findsNothing);
  });

  testWidgets('a panel that went away on its own is shown again', (
    WidgetTester tester,
  ) async {
    final _Harness h = await _Harness.pump(tester);
    expect(h.display.shown, <int>[_bottomScreen.id]);
    h.display.losePanel();
    await tester.pumpAndSettle();
    expect(h.display.shown, <int>[
      _bottomScreen.id,
      _bottomScreen.id,
    ], reason: 'The same display is still there and the setting is Auto');
    expect(find.byKey(GameStreamPage.transcriptKey), findsNothing);
  });

  testWidgets('a show that never reached the platform is placed again on the '
      'next display update', (WidgetTester tester) async {
    final _Harness h = await _Harness.pump(tester);
    h.display.failNextShow = true;
    h.display.losePanel();
    await tester.pumpAndSettle();
    expect(h.display.shown, <int>[_bottomScreen.id]);
    // The recreated Activity pushes the current displays (a new list, as the
    // channel decodes one per call).
    h.display.setDisplays(<SecondScreenDisplayInfo>[_bottomScreen]);
    await tester.pumpAndSettle();
    expect(h.display.shown, <int>[_bottomScreen.id, _bottomScreen.id]);
  });

  testWidgets('a panel launched but not yet up when the platform side is '
      'recreated is shown again on the new one', (WidgetTester tester) async {
    final _FakeCompanionDisplay fake = _FakeCompanionDisplay()
      ..attachOnShow = false;
    final _Harness h = await _Harness.pump(tester, display: fake);
    expect(h.display.shown, <int>[_bottomScreen.id]);
    // Never attached: the old instance dropped the launch with no attached
    // edge, and the display list is unchanged.
    h.display.reset();
    await tester.pumpAndSettle();
    expect(h.display.shown, <int>[_bottomScreen.id, _bottomScreen.id]);
    h.display.attachPanel();
    await tester.pumpAndSettle();
    expect(find.byKey(GameStreamPage.transcriptKey), findsNothing);
    expect(h.display.lastState.lineId, 'line-1');
  });

  testWidgets('an attached panel lost to a recreated platform side is shown '
      'again', (WidgetTester tester) async {
    final _Harness h = await _Harness.pump(tester);
    h.display.reset();
    await tester.pumpAndSettle();
    expect(h.display.shown.last, _bottomScreen.id);
    expect(h.display.shown.length, greaterThanOrEqualTo(2));
    expect(find.byKey(GameStreamPage.transcriptKey), findsNothing);
  });

  testWidgets('without a second display nothing changes', (
    WidgetTester tester,
  ) async {
    final _Harness h = await _Harness.pump(
      tester,
      display: _FakeCompanionDisplay(
        displays: const <SecondScreenDisplayInfo>[],
      ),
    );
    expect(h.display.shown, isEmpty);
    expect(find.byKey(GameStreamPage.transcriptKey), findsOneWidget);
    expect(h.display.sent, isEmpty);
  });

  group('stream volume boost follows the second display', () {
    late List<double> gains;
    late _AudioTrack track;
    late FushiGameStreamReceiver receiver;

    setUp(() {
      gains = <double>[];
      track = _AudioTrack();
      receiver = FushiGameStreamReceiver(
        client: FushiGameStreamClient(transport: _Transport()),
        videoRenderer: _Renderer()..stream = _AudioStream(track),
        setTrackVolume: (double gain, MediaStreamTrack track) async =>
            gains.add(gain),
      );
      // The session opener connects the receiver with the stored settings.
      receiver.applyLocalSettings(
        const GameStreamVideoSettings(volumePercent: 500),
      );
    });

    tearDown(() => receiver.dispose());

    Future<bool> sliderShown(WidgetTester tester) async {
      await tester.tap(find.byTooltip(t.game_stream_settings_title));
      await _pumpFrames(tester);
      // The slider is the sheet's last row and the list builds lazily, so its
      // real extent is only known once the last rows are built: go to the end
      // until the end stops moving.
      final ScrollPosition list = tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(GameStreamSettingsSheet),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
      do {
        list.jumpTo(list.maxScrollExtent);
        await _pumpFrames(tester);
      } while (list.pixels < list.maxScrollExtent);
      final bool shown = find
          .byKey(GameStreamSettingsSheet.volumeKey)
          .evaluate()
          .isNotEmpty;
      await tester.tapAt(const Offset(10, 10));
      await _pumpFrames(tester);
      return shown;
    }

    testWidgets('dual screen: a stored 500 % plays at 5.0, slider shown', (
      WidgetTester tester,
    ) async {
      final _Harness h = await _Harness.pump(
        tester,
        receiver: receiver,
        settings: const GameStreamVideoSettings(volumePercent: 500),
      );
      expect(receiver.volumeBoostAllowed, isTrue);
      expect(gains.last, 5.0);
      expect(await sliderShown(tester), isTrue);

      // The display goes away: unity gain, no slider; back: boosted again.
      h.display.setDisplays(const <SecondScreenDisplayInfo>[]);
      await _pumpFrames(tester);
      expect(receiver.volumeBoostAllowed, isFalse);
      expect(gains.last, 1.0);
      expect(await sliderShown(tester), isFalse);
      h.display.setDisplays(const <SecondScreenDisplayInfo>[_bottomScreen]);
      await _pumpFrames(tester);
      expect(gains.last, 5.0);
    });

    testWidgets('single screen: no slider and unity gain', (
      WidgetTester tester,
    ) async {
      await _Harness.pump(
        tester,
        receiver: receiver,
        settings: const GameStreamVideoSettings(volumePercent: 500),
        display: _FakeCompanionDisplay(
          displays: const <SecondScreenDisplayInfo>[],
        ),
      );
      expect(receiver.volumeBoostAllowed, isFalse);
      expect(gains.where((double gain) => gain != 1.0), isEmpty);
      expect(track.enabled, isTrue);
      expect(await sliderShown(tester), isFalse);
    });
  });

  testWidgets('game text off: no panel on the second display either, and '
      'turning it on puts it there', (WidgetTester tester) async {
    final _Harness h = await _Harness.pump(
      tester,
      lookupLayout: const GameStreamLookupLayout(panelVisible: false),
    );
    expect(h.display.shown, isEmpty);
    expect(find.byKey(GameStreamPage.transcriptKey), findsNothing);
    expect(tester.getSize(find.byKey(GameStreamPage.videoKey)).width, 1280);

    await tester.tap(find.byTooltip(t.game_stream_lookup_toggle));
    await tester.pumpAndSettle();
    expect(h.display.shown, <int>[_bottomScreen.id]);
  });

  testWidgets('setting Off keeps everything on this screen and is saved', (
    WidgetTester tester,
  ) async {
    final _Harness off = await _Harness.pump(
      tester,
      secondScreen: GameStreamSecondScreen.off,
    );
    expect(off.display.shown, isEmpty);
    expect(find.byKey(GameStreamPage.transcriptKey), findsOneWidget);
  });

  testWidgets('the controls sheet switches the second screen off', (
    WidgetTester tester,
  ) async {
    final _Harness h = await _Harness.pump(tester);
    await tester.tap(find.byTooltip(t.game_stream_keys));
    await tester.pumpAndSettle();
    expect(find.byKey(GameStreamPage.secondScreenKey), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byKey(GameStreamPage.secondScreenKey),
        matching: find.text(t.game_stream_second_screen_off),
      ),
    );
    await tester.pumpAndSettle();
    expect(h.savedSecondScreen, GameStreamSecondScreen.off);
    expect(h.display.dismissed, 1);
    expect(h.display.shown, <int>[
      _bottomScreen.id,
    ], reason: 'The dismissal is not mistaken for a lost panel');
  });

  group('companion panel', () {
    testWidgets('shows the pushed line and sends taps and mode changes back', (
      WidgetTester tester,
    ) async {
      final List<GameStreamCompanionMessage> sent =
          <GameStreamCompanionMessage>[];
      final GameStreamCompanionController controller =
          GameStreamCompanionController(
            send: (String raw) async =>
                sent.add(GameStreamCompanionMessage.decode(raw)),
          );
      addTearDown(controller.dispose);
      tester.view.physicalSize = const Size(1240, 1080);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(home: GameStreamCompanionPage(controller: controller)),
      );
      controller.link.receive(
        const GameStreamCompanionState(
          lineId: 'line-1',
          lineText: '猫がいる',
          controllerUsed: true,
        ).encode(),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(GameStreamCompanionPage.lineTextKey), findsOneWidget);
      expect(find.byKey(GameStreamCompanionPage.modeChipKey), findsOneWidget);

      // The first glyph (the text box is wider than the short line).
      final Finder line = find.byKey(GameStreamCompanionPage.lineTextKey);
      await tester.tapAt(
        tester.getTopLeft(line) + Offset(6, tester.getSize(line).height / 2),
      );
      await tester.pumpAndSettle();
      final GameStreamCompanionLookupAt tap = sent
          .whereType<GameStreamCompanionLookupAt>()
          .single;
      expect((tap.lineId, tap.index), ('line-1', 0));

      await tester.tap(find.byKey(GameStreamCompanionPage.modeChipKey));
      await tester.pumpAndSettle();
      expect(
        sent.whereType<GameStreamCompanionSetMode>().single.mode,
        GameStreamInputMode.lookup,
      );
    });

    testWidgets(
      'a cleared result shows the hint, results replace by revision',
      (WidgetTester tester) async {
        final GameStreamCompanionController controller =
            GameStreamCompanionController(send: (String raw) async {});
        addTearDown(controller.dispose);
        controller.link.receive(
          GameStreamCompanionResult(
            revision: 1,
            resultJson: DictionarySearchResult(searchTerm: '猫').toJson(),
            dictionaryStyles: const <String, String>{'D': 'a{}'},
          ).encode(),
        );
        expect(controller.result?.searchTerm, '猫');
        expect(controller.result?.document.toPopupJson(), '[]');
        expect(controller.resources.dictionaryStyles, <String, String>{
          'D': 'a{}',
        });
        // A repeat of the same revision is ignored.
        controller.link.receive(
          const GameStreamCompanionResult(revision: 1).encode(),
        );
        expect(controller.result, isNotNull);
        controller.link.receive(
          const GameStreamCompanionResult(revision: 2).encode(),
        );
        expect(controller.result, isNull);
      },
    );

    test('a result that does not decode is reported and clears the old one '
        '(inline and background-isolate decode alike)', () async {
      final List<FlutterErrorDetails> reported = <FlutterErrorDetails>[];
      final FlutterExceptionHandler? previous = FlutterError.onError;
      FlutterError.onError = reported.add;
      addTearDown(() => FlutterError.onError = previous);
      final GameStreamCompanionController controller =
          GameStreamCompanionController(send: (String raw) async {});
      addTearDown(controller.dispose);
      void good(int revision) => controller.link.receive(
        GameStreamCompanionResult(
          revision: revision,
          resultJson: DictionarySearchResult(searchTerm: '猫').toJson(),
        ).encode(),
      );

      good(1);
      expect(controller.result?.searchTerm, '猫');
      // Small payload: decoded inline.
      controller.link.receive(
        const GameStreamCompanionResult(
          revision: 2,
          resultJson: '{"searchTerm":"猫","entries":[{"word":5}]}',
        ).encode(),
      );
      expect(controller.result, isNull);
      expect(reported.single.exception, isA<FormatException>());

      good(3);
      expect(controller.result?.searchTerm, '猫');
      // Past kDictionarySearchResultIsolateThreshold: decoded in a background
      // isolate, the failure comes back asynchronously.
      final String pad = 'x' * kDictionarySearchResultIsolateThreshold;
      controller.link.receive(
        GameStreamCompanionResult(
          revision: 4,
          resultJson:
              '{"searchTerm":"猫","pad":"$pad","kanjiResults":[{"strokes":"x"}]}',
        ).encode(),
      );
      await untilReal(
        () => reported.length >= 2,
        what: 'the background-decoded failure reported',
      );
      expect(reported, hasLength(2));
      expect(reported.last.exception, isA<FormatException>());
      expect(controller.result, isNull);
    });
  });
}
