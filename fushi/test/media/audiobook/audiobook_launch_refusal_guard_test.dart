import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Every place that asks [AudiobookSessionLauncher] for a session must tell the
/// user when the book's audio files are incomplete (BUG-5842 made such books
/// refuse to start; before the refusal carried its reason the reader opened
/// with no audio and no explanation). The sealed result forces a `switch`; this
/// guard makes sure the "incomplete" arm reaches the one shared message instead
/// of being swallowed by a `break`.
void main() {
  final Directory lib = Directory('lib');
  const String launcherFile = 'audiobook_session_launcher.dart';

  List<File> dartFiles() => <File>[
    for (final FileSystemEntity e in lib.listSync(recursive: true))
      if (e is File && e.path.endsWith('.dart')) e,
  ];

  test('every launcher caller handles AudiobookLaunchAudioIncomplete by '
      'showing the shared message or handing the refusal on', () {
    final List<String> offenders = <String>[];
    int callers = 0;
    for (final File f in dartFiles()) {
      if (f.path.endsWith(launcherFile)) continue;
      final String src = f.readAsStringSync();
      final bool callsResolve = RegExp(
        r'(?:newAudiobookSessionLauncher\(\)|launcher)\s*\.resolve\(|'
        r'\.resolveAudiobookSessionStart\(',
      ).hasMatch(src);
      if (!callsResolve) continue;
      // A method whose whole body is the launcher call, declared to return the
      // sealed result, only hands it on (AppModel implementing the session
      // host's context); its caller (`.resolveAudiobookSessionStart(`) is
      // checked like any other.
      final bool forwardsOnly = RegExp(
        r'Future<AudiobookLaunchResult>\s+\w+\([^)]*\)\s*=>\s*'
        r'newAudiobookSessionLauncher\(\)\s*\.resolve\(',
      ).hasMatch(src);
      if (forwardsOnly) continue;
      callers++;
      final bool handles =
          src.contains('AudiobookLaunchAudioIncomplete') &&
          (src.contains('showAudiobookAudioIncomplete(') ||
              src.contains('BackgroundListenAudioIncomplete('));
      if (!handles) offenders.add(f.path);
    }
    expect(callers, greaterThanOrEqualTo(2), reason: 'reader + background');
    expect(offenders, isEmpty);
  });

  test('background listening refusal reaches the shared message on the '
      'shelf', () {
    final String shelf = File(
      'lib/src/pages/implementations/reader_history/books.part.dart',
    ).readAsStringSync();
    expect(shelf, contains('BackgroundListenAudioIncomplete('));
    expect(shelf, contains('showAudiobookAudioIncomplete(refusal)'));
  });

  test('the reader listen entry (headphones button / B) repeats the reason '
      'when the book has a refused recorded audiobook', () {
    final String tts = File(
      'lib/src/pages/implementations/reader_fushi/tts.part.dart',
    ).readAsStringSync();
    final int entry = tts.indexOf('Future<void> _openListenEntry()');
    expect(entry, greaterThanOrEqualTo(0));
    final String head = tts.substring(entry, entry + 600);
    expect(head, contains('_audiobookLaunchRefusal'));
    expect(head, contains('showAudiobookAudioIncomplete('));
  });
}
