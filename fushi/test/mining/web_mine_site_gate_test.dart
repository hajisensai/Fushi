import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/web_video_bridge.dart';
import 'package:fushi/src/mining/web_mine_queue_run.dart';
import 'package:fushi/src/mining/web_mine_site_gate.dart';

WebVideoPlaybackState state(
  String current, {
  String key = 'A',
  bool hasVideo = true,
  bool buffering = false,
  bool listed = true,
}) => WebVideoPlaybackState(
  href: '',
  videoKey: key,
  hasVideo: hasVideo,
  positionMs: 0,
  paused: true,
  durationMs: 5000,
  videoWidth: 1,
  videoHeight: 1,
  rate: 1,
  fullscreen: false,
  title: '',
  buffering: buffering,
  siteAudioTrackCurrent: current,
  siteAudioTracks: listed
      ? const <WebVideoSiteTrack>[
          WebVideoSiteTrack(id: 'ja', lang: 'ja', name: 'Japanese'),
        ]
      : const <WebVideoSiteTrack>[],
);

void main() {
  test(
    'interrupt cancels a hanging command and its late error cannot affect the next video',
    () async {
      final WebMineSiteGate gate = WebMineSiteGate()..publish(state('en'));
      final Completer<void> command = Completer<void>();
      final Completer<void> called = Completer<void>();
      final Future<void> alignment = gate.alignAudio(
        videoKey: 'A',
        audio: 'ja',
        select: (String id) {
          called.complete();
          return command.future;
        },
        stopped: () => false,
      );
      await called.future;
      gate.interrupt();
      await expectLater(alignment, throwsStateError);
      final Future<WebMineNavigateOutcome> next = gate.waitForVideo('B');
      command.completeError(StateError('retired surface'));
      await Future<void>.value();
      gate.publish(state('ja', key: 'B'));
      expect(await next, WebMineNavigateOutcome.ready);
    },
  );
  test(
    'late track list and late selection wait for actual unbuffered audio',
    () {
      fakeAsync((FakeAsync clock) {
        final WebMineSiteGate gate = WebMineSiteGate()
          ..publish(state('en', listed: false));
        final List<String> events = <String>[];
        gate
            .alignAudio(
              videoKey: 'A',
              audio: 'ja',
              select: (String id) async {
                events.add(id);
              },
              stopped: () => false,
            )
            .then((_) {
              events.add('record');
            });
        clock.elapse(const Duration(seconds: 5));
        expect(events, isEmpty);
        gate.publish(state('en'));
        clock.elapse(const Duration(seconds: 7));
        expect(events, <String>['ja']);
        gate.publish(state('ja', buffering: true));
        clock.flushMicrotasks();
        expect(events, <String>['ja']);
        gate.publish(state('ja'));
        clock.flushMicrotasks();
        expect(events, <String>['ja', 'record']);
        expect(clock.nonPeriodicTimerCount, 0);
      });
    },
  );
  test(
    'no reply or unavailable track never starts recording; late reports cannot resume it',
    () {
      for (final bool listed in <bool>[false, true]) {
        fakeAsync((FakeAsync clock) {
          final WebMineSiteGate gate = WebMineSiteGate()
            ..publish(state('en', listed: listed));
          bool recorded = false;
          Object? error;
          gate
              .alignAudio(
                videoKey: 'A',
                audio: 'ja',
                select: (String id) async {},
                stopped: () => false,
              )
              .then(
                (_) {
                  recorded = true;
                },
                onError: (Object e) {
                  error = e;
                },
              );
          clock.elapse(const Duration(minutes: 1));
          gate.publish(state('ja'));
          clock.flushMicrotasks();
          expect(error, isA<StateError>());
          expect(recorded, isFalse);
          expect(clock.nonPeriodicTimerCount, 0);
        });
      }
    },
  );
  test(
    'track response arrives during select; subsequent transient switch invalidates the whole clip',
    () async {
      final WebMineSiteGate gate = WebMineSiteGate()..publish(state('en'));
      await gate.alignAudio(
        videoKey: 'A',
        audio: 'ja',
        select: (String id) async {
          gate.publish(state(id));
        },
        stopped: () => false,
      );
      await expectLater(
        gate.capture(
          videoKey: 'A',
          audio: 'ja',
          run: () async {
            gate.publish(state('en'));
            gate.publish(state('ja'));
            return 'wrong';
          },
        ),
        throwsStateError,
      );
      expect(
        await gate.capture(
          videoKey: 'A',
          audio: 'ja',
          run: () async => 'right',
        ),
        'right',
      );
    },
  );
  test(
    'other episode reporting same audio does not authorize capture',
    () async {
      final WebMineSiteGate gate = WebMineSiteGate()..publish(state('en'));
      await expectLater(
        gate.alignAudio(
          videoKey: 'A',
          audio: 'ja',
          select: (String id) async {
            gate.publish(state(id, key: 'B'));
          },
          stopped: () => false,
        ),
        throwsStateError,
      );
    },
  );
  test(
    'navigation requires the requested episode with video and handles stop and surface loss',
    () async {
      final WebMineSiteGate gate = WebMineSiteGate();
      final Future<WebMineNavigateOutcome> ready = gate.waitForVideo('B');
      gate.publish(state('ja'));
      gate.publish(state('ja', key: 'B', hasVideo: false));
      expect(() => gate.waitForVideo('B'), throwsStateError);
      gate.publish(state('ja', key: 'B'));
      expect(await ready, WebMineNavigateOutcome.ready);
      final Future<WebMineNavigateOutcome> stopped = gate.waitForVideo('A');
      gate.interrupt();
      expect(await stopped, WebMineNavigateOutcome.interrupted);
      final Future<WebMineNavigateOutcome> lost = gate.waitForVideo('A');
      gate.surfaceGone();
      expect(await lost, WebMineNavigateOutcome.interrupted);
      final Future<WebMineNavigateOutcome> old = gate.waitForVideo('B');
      gate.interrupt();
      expect(await old, WebMineNavigateOutcome.interrupted);
    },
  );
}
