import 'package:fushi/src/media/audiobook/audiobook_session_launcher.dart';

/// Tests that only care whether a session would start: the start request, or
/// null for every refusal. Tests about the refusal itself switch on the result.
extension AudiobookLaunchResultTestAccess on AudiobookLaunchResult {
  AudiobookSessionStartRequest? get readyRequest => switch (this) {
    AudiobookLaunchReady(:final AudiobookSessionStartRequest request) =>
      request,
    AudiobookLaunchNoAudio() || AudiobookLaunchAudioIncomplete() => null,
  };
}
