import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:test/test.dart';

/// BUG-6020: relocating a book's audio keeps every file at its stored position
/// by matching file names, instead of re-sorting the picked files by name.
void main() {
  group('alignRelocatedAudioPaths', () {
    test('a custom stored order survives relocation (same names)', () {
      // Stored order is deliberately not name order.
      const List<String> registered = <String>[
        '/old/Prologue.mp3',
        '/old/Chapter 1.mp3',
        '/old/Afterword.mp3',
      ];
      const List<String> picked = <String>[
        '/new/Afterword.mp3',
        '/new/Chapter 1.mp3',
        '/new/Prologue.mp3',
      ];

      expect(
        alignRelocatedAudioPaths(registered: registered, picked: picked),
        <String>[
          '/new/Prologue.mp3',
          '/new/Chapter 1.mp3',
          '/new/Afterword.mp3',
        ],
      );
    });

    test('names match case-insensitively and across path styles', () {
      expect(
        alignRelocatedAudioPaths(
          registered: const <String>[r'C:\Books\b.MP3', r'C:\Books\a.mp3'],
          picked: const <String>['/mnt/a.mp3', '/mnt/B.mp3'],
        ),
        <String>['/mnt/B.mp3', '/mnt/a.mp3'],
      );
    });

    test('unmatched slots take the remaining files in name order', () {
      expect(
        alignRelocatedAudioPaths(
          registered: const <String>[
            '/old/z-intro.mp3',
            '/old/part 2.mp3',
            '/old/part 10.mp3',
          ],
          picked: const <String>[
            '/new/renamed 10.mp3',
            '/new/z-intro.mp3',
            '/new/renamed 2.mp3',
          ],
        ),
        <String>[
          '/new/z-intro.mp3',
          '/new/renamed 2.mp3',
          '/new/renamed 10.mp3',
        ],
      );
    });

    test('same-named files in different folders pair up in path order', () {
      expect(
        alignRelocatedAudioPaths(
          registered: const <String>['/old/CD1/01.mp3', '/old/CD2/01.mp3'],
          picked: const <String>['/new/CD2/01.mp3', '/new/CD1/01.mp3'],
        ),
        <String>['/new/CD1/01.mp3', '/new/CD2/01.mp3'],
      );
    });

    test('different count or nothing registered: name order', () {
      const List<String> picked = <String>['/n/10.mp3', '/n/2.mp3'];
      expect(
        alignRelocatedAudioPaths(
          registered: const <String>['/o/2.mp3'],
          picked: picked,
        ),
        <String>['/n/2.mp3', '/n/10.mp3'],
      );
      expect(
        alignRelocatedAudioPaths(registered: const <String>[], picked: picked),
        <String>['/n/2.mp3', '/n/10.mp3'],
      );
    });

    test('running it on its own output changes nothing', () {
      const List<String> registered = <String>[
        '/old/b.mp3',
        '/old/x.mp3',
        '/old/a.mp3',
      ];
      const List<String> picked = <String>['/n/a.mp3', '/n/y.mp3', '/n/b.mp3'];
      final List<String> once = alignRelocatedAudioPaths(
        registered: registered,
        picked: picked,
      );
      expect(once, <String>['/n/b.mp3', '/n/y.mp3', '/n/a.mp3']);
      expect(
        alignRelocatedAudioPaths(registered: registered, picked: once),
        once,
      );
    });
  });
}
