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
            await resolveAudiobookPlaybackFiles(audioPaths: <String>[a, b, c]);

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
            );

        expect(files.hasLocalAudio, isFalse);
        expect(files.isEmpty, isFalse);
        expect(files.completeFiles, isNull);
      },
    );
  });

  test('no registered list (a legacy folder-mode row the repair could not '
      'fill) is no local audio: the read path never scans a folder', () async {
    write('01.mp3');
    final AudiobookPlaybackFiles files = await resolveAudiobookPlaybackFiles(
      audioPaths: null,
    );
    expect(files.isEmpty, isTrue);
    expect(files.hasLocalAudio, isFalse);
    expect(
      (await resolveAudiobookPlaybackFiles(
        audioPaths: const <String>[],
      )).isEmpty,
      isTrue,
    );
  });
}
