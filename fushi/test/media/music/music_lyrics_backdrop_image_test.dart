// 歌词页自选背景图库（反馈 z4z3oO-4Il）：只存一张、换图换文件名、移除后目录里不留图。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/music/music_lyrics_backdrop_image.dart';
import 'package:path/path.dart' as p;

import '../../sync/temp_dir_cleanup.dart';

void main() {
  late Directory temp;
  late MusicLyricsBackdropImageStore store;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('fushi_backdrop_store_');
    store = MusicLyricsBackdropImageStore(
      Directory(p.join(temp.path, 'music_lyrics_backdrop')),
    );
  });

  tearDown(() => cleanupTempDir(temp));

  File source(String name, List<int> bytes) =>
      File(p.join(temp.path, name))..writeAsBytesSync(bytes);

  List<String> stored() => store.root.existsSync()
      ? <String>[
          for (final FileSystemEntity e in store.root.listSync())
            p.basename(e.path),
        ]
      : <String>[];

  test('empty store has no image', () async {
    await store.load();
    expect(store.image.value, isNull);
  });

  test('import copies the picture and makes it current', () async {
    final String path = await store.import(
      source('Photo.JPG', <int>[1, 2, 3]).path,
    );
    expect(store.image.value, path);
    expect(p.isWithin(store.root.path, path), isTrue);
    expect(p.extension(path), '.jpg');
    expect(File(path).readAsBytesSync(), <int>[1, 2, 3]);
    expect(stored(), <String>[p.basename(path)]);
  });

  test('importing again replaces the picture under a new name', () async {
    final String first = await store.import(source('a.png', <int>[1]).path);
    // 文件名里是毫秒时间戳：隔开一毫秒，两次的名字一定不同。
    await Future<void>.delayed(const Duration(milliseconds: 2));
    final String second = await store.import(source('b.webp', <int>[2]).path);
    expect(second, isNot(first), reason: '图片缓存按路径记，换图必须换路径');
    expect(store.image.value, second);
    expect(stored(), <String>[p.basename(second)]);
  });

  test(
    'back-to-back imports in the same millisecond still get new paths',
    () async {
      // 同一毫秒里换图：路径必须变（图片缓存按路径记），且新图一直是名字最大的那张。
      final String first = await store.import(source('a.png', <int>[1]).path);
      final String second = await store.import(source('b.png', <int>[2]).path);
      final String third = await store.import(source('c.png', <int>[3]).path);
      expect(<String>{first, second, third}, hasLength(3));
      expect(store.image.value, third);
      expect(stored(), <String>[p.basename(third)]);
      final MusicLyricsBackdropImageStore reopened =
          MusicLyricsBackdropImageStore(store.root);
      await reopened.load();
      expect(reopened.image.value, third);
    },
  );

  test('load drops a copy that was interrupted half way', () async {
    final String kept = await store.import(source('a.png', <int>[1]).path);
    File(
      p.join(store.root.path, 'backdrop_99999999999999.png.tmp'),
    ).writeAsBytesSync(<int>[9]);
    final MusicLyricsBackdropImageStore reopened =
        MusicLyricsBackdropImageStore(store.root);
    await reopened.load();
    expect(reopened.image.value, kept);
    expect(stored(), <String>[p.basename(kept)]);
  });

  test('a fresh store finds the stored picture and drops leftovers', () async {
    final String kept = await store.import(source('a.png', <int>[1]).path);
    // 上次换图删到一半留下的更早的一张，以及不相干的文件。
    File(p.join(store.root.path, 'backdrop_1.png')).writeAsBytesSync(<int>[9]);
    File(p.join(store.root.path, 'notes.txt')).writeAsStringSync('x');
    final MusicLyricsBackdropImageStore reopened =
        MusicLyricsBackdropImageStore(store.root);
    await reopened.load();
    expect(reopened.image.value, kept);
    expect(stored()..sort(), <String>[p.basename(kept), 'notes.txt']..sort());
  });

  test('clear removes the picture', () async {
    await store.import(source('a.png', <int>[1]).path);
    await store.clear();
    expect(store.image.value, isNull);
    expect(stored(), isEmpty);
    await store.load();
    expect(store.image.value, isNull);
  });

  test('a file that is not an image is rejected', () async {
    await expectLater(
      store.import(source('song.flac', <int>[1]).path),
      throwsArgumentError,
    );
    expect(store.image.value, isNull);
    expect(stored(), isEmpty);
  });

  test('listeners hear import and clear', () async {
    final List<String?> seen = <String?>[];
    store.image.addListener(() => seen.add(store.image.value));
    final String path = await store.import(source('a.png', <int>[1]).path);
    await store.clear();
    expect(seen, <String?>[path, null]);
  });
}
