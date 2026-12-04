import 'dart:io';

import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// BUG-5842: the resolved audio list is positional (`AudioCue.audioFileIndex`),
/// so a missing file keeps its slot instead of letting later files move down.
void main() {
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_playback_files_');
  });

  tearDown(() async {
    if (tmp.existsSync()) await tmp.delete(recursive: true);
  });

  String write(String name) {
    final File f = File(p.join(tmp.path, name))..writeAsStringSync('x');
    return f.path;
  }

  group('registered audioPaths', () {
    test(
      'a missing middle file keeps its index; later files stay put',
      () async {
        final String a = write('01.mp3');
        final String b = p.join(tmp.path, '02.mp3');
        final String c = write('03.mp3');

        final AudiobookPlaybackFiles files =
            await resolveAudiobookPlaybackFiles(
              audioPaths: <String>[a, b, c],
              audioRoot: null,
            );

        expect(files.length, 3);
        expect(files.paths, <String>[a, b, c]);
        expect(files.missingIndices, <int>[1]);
        expect(files.fileAt(0)?.path, a);
        expect(files.fileAt(1), isNull);
        expect(files.fileAt(2)?.path, c, reason: 'index 2 must stay 03.mp3');
        expect(files.fileAt(3), isNull);
        expect(files.isComplete, isFalse);
        expect(files.completeFiles, isNull);
        expect(files.hasLocalAudio, isTrue);
      },
    );

    test('all present: complete, in stored order (never re-sorted)', () async {
      final String b = write('b.mp3');
      final String a = write('a.mp3');

      final AudiobookPlaybackFiles files = await resolveAudiobookPlaybackFiles(
        audioPaths: <String>[b, a],
        audioRoot: tmp.path,
      );

      expect(files.isComplete, isTrue);
      expect(files.completeFiles!.map((File f) => f.path).toList(), <String>[
        b,
        a,
      ]);
    });

    test(
      'every file missing: no local audio, still the registered slots',
      () async {
        final AudiobookPlaybackFiles files =
            await resolveAudiobookPlaybackFiles(
              audioPaths: <String>[p.join(tmp.path, 'gone.mp3')],
              audioRoot: null,
            );

        expect(files.hasLocalAudio, isFalse);
        expect(files.isEmpty, isFalse);
        expect(files.completeFiles, isNull);
      },
    );
  });

  group('legacy folder-mode rows (only audioRoot)', () {
    test('enumerates direct audio children in natural name order', () async {
      write('10.mp3');
      write('2.MP3');
      write('1.m4b');
      write('cover.jpg');
      Directory(p.join(tmp.path, 'sub')).createSync();
      File(p.join(tmp.path, 'sub', '0.mp3')).writeAsStringSync('x');

      final AudiobookPlaybackFiles files = await resolveAudiobookPlaybackFiles(
        audioPaths: const <String>[],
        audioRoot: tmp.path,
      );

      expect(files.paths.map(p.basename).toList(), <String>[
        '1.m4b',
        '2.MP3',
        '10.mp3',
      ]);
      expect(files.isComplete, isTrue);
      expect(await enumerateLegacyAudioRoot(tmp.path), files.paths);
    });

    test('a missing folder resolves to nothing', () async {
      final String gone = p.join(tmp.path, 'gone');

      expect(await enumerateLegacyAudioRoot(gone), isNull);
      expect(await enumerateLegacyAudioRoot('  '), isNull);
      final AudiobookPlaybackFiles files = await resolveAudiobookPlaybackFiles(
        audioPaths: null,
        audioRoot: gone,
      );
      expect(files.isEmpty, isTrue);
      expect(files.hasLocalAudio, isFalse);
    });

    test(
      'an existing folder without audio enumerates to an empty list',
      () async {
        write('notes.txt');

        expect(await enumerateLegacyAudioRoot(tmp.path), isEmpty);
      },
    );
  });
}
