// BUG-6866：Windows 上插图表缓存的替换被「不经锁打开缓存文件」的人挡住。
//
// 缓存目录的锁只让按协议来的读者与替换互斥（BUG-3519）。`existsSync` / `stat`、杀软、
// 索引器打开缓存文件不经这把锁；它们都共享删除，但经典替换（MoveFileEx）照样
// 「拒绝访问」（errno 5），这次算出来的插图表就落不了盘。
@TestOn('windows')
library;

import 'dart:io';
import 'dart:isolate';

import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_engine/epub/epub_image_index_cache.dart';
import 'package:test/test.dart';

import '../support/windows_file_opened_by_id.dart';

void main() {
  late Directory dir;
  late File chapter;
  late File cache;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('epub-image-index-win-');
    chapter = File('${dir.path}/ch0.xhtml');
    cache = epubImageIndexCacheFile(
      Directory('${dir.path}/cache'),
      '${dir.path}/book',
    );
  });
  tearDown(() => dir.deleteSync(recursive: true));

  /// 换掉章节内容（指纹随之变）再取插图表：必然走一次「写临时文件 → 替换缓存」。
  /// 返回缓存读写的失败。
  List<String> rewrite(int i) {
    final String src = 'i${'x' * i}.png';
    chapter.writeAsStringSync('<html><body><img src="$src"/></body></html>');
    final EpubImageIndexLoad load = loadEpubImagesWithCache(
      EpubBook(
        title: 'T',
        chapters: <EpubChapter>[
          EpubChapter.lazy(
            id: 'c0',
            href: 'ch0.xhtml',
            mediaType: 'application/xhtml+xml',
            filePath: chapter.path,
          ),
        ],
      ),
      cache,
    );
    expect(load.images.single.src, src);
    return <String>[
      for (final EpubImageIndexCacheFailure f in load.failures)
        '${f.stage} ${f.error}',
    ];
  }

  test('有人共享删除地开着缓存文件（杀软扫刚写完的文件）：替换照样成功', () {
    expect(rewrite(0), isEmpty);
    final FileOpenedById scanner = FileOpenedById(cache.path);
    try {
      expect(rewrite(1), isEmpty);
    } finally {
      scanner.close();
    }
    expect(cache.readAsStringSync(), contains('ix.png'));
    expect(
      cache.parent.listSync().where(
        (FileSystemEntity e) => e.path.endsWith('.tmp'),
      ),
      isEmpty,
    );
  });

  test('别的 isolate 不停探测缓存文件在不在：每次替换都成功', () async {
    expect(rewrite(0), isEmpty);
    final String cachePath = cache.path;
    final File stop = File('${dir.path}/stop');
    final String stopPath = stop.path;
    final ReceivePort started = ReceivePort();
    final SendPort ready = started.sendPort;
    final Future<int> probing = runIsolateWithRoots<int>(() {
      final File target = File(cachePath);
      final File done = File(stopPath);
      int probes = 0;
      ready.send(null);
      while (!done.existsSync()) {
        for (int i = 0; i < 200; i++) {
          target.existsSync();
          probes++;
        }
      }
      return probes;
    });
    await started.first;
    final List<String> failures = <String>[];
    try {
      for (int i = 1; i <= 200; i++) {
        failures.addAll(rewrite(i));
      }
    } finally {
      stop.writeAsStringSync('');
    }
    expect(await probing, greaterThan(0));
    expect(failures, isEmpty);
  });
}
