import 'package:test/test.dart';
import 'package:fushi_audio/src/audiobook/audio_file_sort.dart';

void main() {
  group('compareAudioFilePath', () {
    test('sorts numbered local audio files naturally', () {
      final paths = <String>[
        r'C:\books\track10.mp3',
        r'C:\books\track2.mp3',
        r'C:\books\track1.mp3',
      ]..sort(compareAudioFilePath);

      expect(paths.map((p) => p.split(r'\').last), [
        'track1.mp3',
        'track2.mp3',
        'track10.mp3',
      ]);
    });

    test('sorts full-width numbered chapters by value, not code unit', () {
      // Naive code-unit order would put 第１０話 before 第２話 because '１' < '２'.
      final paths = <String>[
        '/audio/第１０話.mp3',
        '/audio/第２話.mp3',
        '/audio/第０１話.mp3',
      ]..sort(compareAudioFilePath);

      expect(paths.map((p) => p.split('/').last), [
        '第０１話.mp3',
        '第２話.mp3',
        '第１０話.mp3',
      ]);
    });

    test('zero-padded and unpadded numbers sort by numeric value', () {
      final paths = <String>[
        '/audio/ep10.mp3',
        '/audio/ep2.mp3',
        '/audio/ep01.mp3',
      ]..sort(compareAudioFilePath);

      expect(paths.map((p) => p.split('/').last), [
        'ep01.mp3',
        'ep2.mp3',
        'ep10.mp3',
      ]);
    });

    test('compares by file name across differing directory prefixes', () {
      // Multi-select across folders: directory prefix must not reorder files.
      final paths = <String>[
        '/zzz/track10.mp3',
        '/aaa/track2.mp3',
        '/mmm/track1.mp3',
      ]..sort(compareAudioFilePath);

      expect(paths.map((p) => p.split('/').last), [
        'track1.mp3',
        'track2.mp3',
        'track10.mp3',
      ]);
    });

    test('mixed full-width and half-width numbers interleave by value', () {
      final paths = <String>[
        '/audio/第10話.mp3',
        '/audio/第２話.mp3',
        '/audio/第1話.mp3',
      ]..sort(compareAudioFilePath);

      expect(paths.map((p) => p.split('/').last), [
        '第1話.mp3',
        '第２話.mp3',
        '第10話.mp3',
      ]);
    });
  });

  group('orderAudiobookFiles', () {
    test('orders an unordered selection naturally, input untouched', () {
      final List<String> dropped = <String>[
        '/drop/Part 10.mp3',
        '/drop/Part 2.mp3',
        '/drop/Part 1.mp3',
      ];

      final List<String> ordered = orderAudiobookFiles(dropped);

      expect(ordered, <String>[
        '/drop/Part 1.mp3',
        '/drop/Part 2.mp3',
        '/drop/Part 10.mp3',
      ]);
      // The caller's list keeps its order (it may be the stored list).
      expect(dropped.first, '/drop/Part 10.mp3');
      // Growable: callers may append (e.g. the manga drama list).
      ordered.add('/drop/Part 11.mp3');
      expect(ordered, hasLength(4));
    });

    test('is the same order as sorting with compareAudioFilePath', () {
      final List<String> paths = <String>[
        r'C:\b\disc 2 - 01.m4a',
        '/a/disc 1 - 02.m4a',
        '/c/第１０話.mp3',
        '/c/第２話.mp3',
        '/d/intro.mp3',
        '/d/Chapter 01.mp3',
      ];

      expect(
        orderAudiobookFiles(paths),
        List<String>.of(paths)..sort(compareAudioFilePath),
      );
    });

    test('empty and single selections pass through', () {
      expect(orderAudiobookFiles(const <String>[]), isEmpty);
      expect(orderAudiobookFiles(const <String>['/x/only.mp3']), <String>[
        '/x/only.mp3',
      ]);
    });

    test('a folder tree keeps disc folders together instead of interleaving '
        'them by file name', () {
      // A download job / extracted archive with one folder per disc. Name order
      // alone would play CD1/01, CD2/01, CD1/02, ... (and CD10 before CD2).
      final List<String> tree = <String>[
        '/dl/Book/CD10/01.mp3',
        '/dl/Book/CD2/02.mp3',
        '/dl/Book/CD1/02.mp3',
        r'/dl/Book/CD2\01.mp3',
        '/dl/Book/CD1/01.mp3',
        '/dl/Book/intro.mp3',
      ];

      expect(
        orderAudiobookFiles(tree, layout: AudioIntakeLayout.folderTree),
        <String>[
          '/dl/Book/intro.mp3',
          '/dl/Book/CD1/01.mp3',
          '/dl/Book/CD1/02.mp3',
          r'/dl/Book/CD2\01.mp3',
          '/dl/Book/CD2/02.mp3',
          '/dl/Book/CD10/01.mp3',
        ],
      );
      // A hand-picked selection: directories carry no order.
      expect(orderAudiobookFiles(tree).take(3), <String>[
        '/dl/Book/CD1/01.mp3',
        r'/dl/Book/CD2\01.mp3',
        '/dl/Book/CD10/01.mp3',
      ]);
    });

    test('a single-folder tree orders exactly like a selection', () {
      final List<String> paths = <String>[
        '/a/Part 10.mp3',
        '/a/Part 2.mp3',
        '/a/第１話.mp3',
        '/a/Part 1.mp3',
      ];
      expect(
        orderAudiobookFiles(paths, layout: AudioIntakeLayout.folderTree),
        orderAudiobookFiles(paths),
      );
    });
  });
}
