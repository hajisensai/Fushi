// 内嵌封面 → 图片文件的缓存：有上限、可清理、不反复提取。
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_cover.dart';
import 'package:fushi/src/media/music/music_embedded_cover_files.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;
  late Directory cache;
  late List<String> reads;

  Uint8List jpeg(int size) => Uint8List(size)
    ..[0] = 0xff
    ..[1] = 0xd8
    ..[2] = 0xff;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('embedded_cover_files');
    cache = Directory(p.join(tmp.path, 'cache'));
    reads = <String>[];
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  MusicEmbeddedCoverFiles files({
    int maxEntries = 64,
    int maxBytes = 1 << 20,
    int size = 100,
  }) => MusicEmbeddedCoverFiles(
    directory: () async => cache,
    readCover: (String path) async {
      reads.add(p.basename(path));
      return path.contains('bare') ? null : jpeg(size);
    },
    maxEntries: maxEntries,
    maxBytes: maxBytes,
    maxEntryBytes: 1 << 16,
  );

  Future<String> song(String name) async {
    final File f = File(p.join(tmp.path, name));
    await f.writeAsString(name);
    return f.path;
  }

  Future<void> fill(MusicEmbeddedCoverFiles f, int count) async {
    for (int i = 0; i < count; i++) {
      final String? path = await f.resolve(await song('s$i.flac'));
      // 拉开修改时间，让淘汰次序确定。
      await File(path!).setLastModified(DateTime(2026, 1, 1, 0, i));
    }
  }

  test('超过张数上限按最久没用的淘汰', () async {
    final MusicEmbeddedCoverFiles f = files(maxEntries: 5);
    await fill(f, 9);
    expect(cache.listSync(), hasLength(5));
    expect(f.pathOf(p.join(tmp.path, 's8.flac')), isNotNull);
    expect(f.pathOf(p.join(tmp.path, 's0.flac')), isNull);
  });

  test('超过总字节上限也淘汰；单张过大不写', () async {
    await fill(files(maxBytes: 1000, size: 200), 9);
    expect(cache.listSync(), hasLength(5));

    final MusicEmbeddedCoverFiles huge = files(size: 1 << 17);
    expect(await huge.resolve(await song('huge.flac')), isNull);
  });

  test('文件没变就复用磁盘上的图；改了标签是另一张；没有内嵌封面记住', () async {
    final String path = await song('a.flac');
    final String? first = await files().resolve(path);
    expect(await files().resolve(path), first);
    expect(reads, <String>['a.flac'], reason: '第二次（重启后）直接用磁盘上的');

    await File(path).writeAsString('changed tags');
    expect(await files().resolve(path), isNot(first));

    final MusicEmbeddedCoverFiles f = files();
    final String bare = await song('bare.flac');
    expect(f.isResolved(bare), isFalse);
    expect(await f.resolve(bare), isNull);
    expect(f.isResolved(bare), isTrue);
  });

  test('内存里还是换封面之前的字节：按新指纹落盘的是文件里此刻那张', () async {
    final String path = await song('swap.flac');
    Uint8List embedded = jpeg(10);
    final MusicEmbeddedCoverCache memory = MusicEmbeddedCoverCache(
      read: (String _) async => embedded,
    );
    MusicEmbeddedCoverFiles files() =>
        MusicEmbeddedCoverFiles(directory: () async => cache, memory: memory);
    expect(await memory.load(path), hasLength(10));
    final String first = (await files().resolve(path))!;

    embedded = jpeg(20);
    await File(path).writeAsString('retagged with a new cover');
    final String second = (await files().resolve(path))!;
    expect(second, isNot(first));
    expect(File(second).lengthSync(), 20);
    expect(await memory.load(path), hasLength(20), reason: 'app 内也换成新的');
  });
}
