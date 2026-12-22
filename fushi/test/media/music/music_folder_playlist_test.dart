import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/music/music_folder_playlist.dart';

void main() {
  test(
    'folder playlist keeps directories contiguous and sorts filenames naturally',
    () {
      final List<String> files = [
        '10/2.flac',
        '2/10.wav',
        '2/2.wav',
        'intro.wav',
        '2/b/1.wav',
        '2/a/1.wav',
      ]..sort(compareMusicFolderPaths);
      expect(files, [
        'intro.wav',
        '2/2.wav',
        '2/10.wav',
        '2/a/1.wav',
        '2/b/1.wav',
        '10/2.flac',
      ]);
    },
  );
}
