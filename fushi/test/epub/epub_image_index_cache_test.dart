import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_engine/epub/epub_image_index_cache.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;

import '../sync/temp_dir_cleanup.dart';

/// BUG-3433：插图表算一次落盘，之后按章节文件指纹（大小 + 修改时间）读回，不再整书
/// 解析 XHTML；章节文件换掉就重算，缓存坏了退回现算，无盘上文件的书不缓存。
void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('epub-image-index-'));
  tearDown(() => cleanupTempDir(dir));

  File chapterFile(int i) => File('${dir.path}/ch$i.xhtml');

  // 书的解压目录是 dir/book；缓存目录与它分开（生产在 support 根下）。
  String bookDir() => '${dir.path}/book';

  File cacheFileFor() =>
      epubImageIndexCacheFile(Directory('${dir.path}/cache'), bookDir());

  test('the cache lives outside the book directory, one file per book', () {
    final File a = cacheFileFor();
    expect(
      a.path.startsWith(bookDir()),
      isFalse,
      reason: 'the extract dir is repackaged into .epub for sync peers',
    );
    expect(
      epubImageIndexCacheFile(
        Directory('${dir.path}/cache'),
        '${dir.path}/other',
      ).path,
      isNot(a.path),
    );
  });

  void writeChapter(int i, String body) =>
      chapterFile(i).writeAsStringSync('<html><body>$body</body></html>');

  EpubBook lazyBook(int chapters) => EpubBook(
    title: 'T',
    chapters: <EpubChapter>[
      for (int i = 0; i < chapters; i++)
        EpubChapter.lazy(
          id: 'c$i',
          href: 'ch$i.xhtml',
          mediaType: 'application/xhtml+xml',
          filePath: chapterFile(i).path,
        ),
    ],
  );

  List<String> srcs(List<EpubImageRef> refs) =>
      refs.map((EpubImageRef r) => r.src).toList();

  /// 正常路径：缓存读写不该有任何失败。
  List<EpubImageRef> loadImages(EpubBook book, File cache) {
    final EpubImageIndexLoad load = loadEpubImagesWithCache(book, cache);
    expect(
      load.failures.map((EpubImageIndexCacheFailure f) => f.error),
      isEmpty,
    );
    return load.images;
  }

  test('first load scans and writes the cache; the next book reads it back '
      'without parsing', () {
    writeChapter(0, '<img src="a.png"/><p>文字</p><img src="b.png"/>');
    writeChapter(1, '<p>本文</p><img src="c.png"/>');
    final File cache = cacheFileFor();

    final List<EpubImageRef> first = loadImages(lazyBook(2), cache);
    expect(srcs(first), <String>['a.png', 'b.png', 'c.png']);
    expect(cache.existsSync(), isTrue);

    // 换成同字节数、同修改时间的内容：指纹不变，能读出旧图名就说明没有重新解析。
    final DateTime mtime = chapterFile(0).lastModifiedSync();
    writeChapter(0, '<img src="x.png"/><p>文字</p><img src="y.png"/>');
    chapterFile(0).setLastModifiedSync(mtime);

    final EpubBook reopened = lazyBook(2);
    final List<EpubImageRef> second = loadImages(reopened, cache);
    expect(srcs(second), <String>['a.png', 'b.png', 'c.png']);
    expect(reopened.hasImages, isTrue, reason: 'adopted into the instance');
    for (int i = 0; i < first.length; i++) {
      expect(second[i].chapterIndex, first[i].chapterIndex);
      expect(second[i].orderInBook, first[i].orderInBook);
      expect(second[i].revealKey, first[i].revealKey);
      expect(second[i].normCharOffset, first[i].normCharOffset);
      expect(second[i].charOffset, first[i].charOffset);
      expect(second[i].sharesLineWithText, first[i].sharesLineWithText);
    }
  });

  test('a replaced chapter file invalidates the cache', () {
    writeChapter(0, '<img src="a.png"/>');
    final File cache = cacheFileFor();
    expect(srcs(loadImages(lazyBook(1), cache)), <String>['a.png']);

    // 在线小说占位页 → 正文：文件内容与大小都变了。
    writeChapter(0, '<p>正文已经到了</p><img src="real.png"/>');
    expect(srcs(loadImages(lazyBook(1), cache)), <String>['real.png']);
  });

  test('a corrupt cache falls back to scanning and is rewritten', () {
    writeChapter(0, '<img src="a.png"/>');
    final File cache = cacheFileFor();
    cache.parent.createSync(recursive: true);
    cache.writeAsStringSync('{not json');
    final EpubImageIndexLoad load = loadEpubImagesWithCache(lazyBook(1), cache);
    expect(srcs(load.images), <String>['a.png']);
    expect(cache.readAsStringSync(), contains('a.png'));
    // 损坏不是静默的：原因随结果带回，供根 isolate 记日志。
    expect(
      load.failures.map((EpubImageIndexCacheFailure f) => f.stage),
      <String>['read'],
    );
    expect(load.failures.single.error, contains(cache.path));
  });

  test('a write that cannot land is reported, never fatal, and leaves no '
      'temp file behind', () {
    writeChapter(0, '<img src="a.png"/>');
    final File cache = cacheFileFor();
    // 目标路径被一个目录占着：rename 必失败。
    Directory(cache.path).createSync(recursive: true);
    final EpubImageIndexLoad load = loadEpubImagesWithCache(lazyBook(1), cache);
    expect(srcs(load.images), <String>['a.png']);
    expect(
      load.failures.map((EpubImageIndexCacheFailure f) => f.stage),
      <String>['write'],
    );
    expect(
      cache.parent.listSync().whereType<File>().where(
        (File f) => f.path.endsWith('.tmp'),
      ),
      isEmpty,
    );
  });

  test('isolates writing the same book cache concurrently do not clobber '
      'each other', () async {
    for (int i = 0; i < 6; i++) {
      writeChapter(i, '<p>第$i章</p><img src="i$i.png"/><p>本文</p>');
    }
    final File cache = cacheFileFor();
    final String cachePath = cache.path;
    final List<String> chapterPaths = <String>[
      for (int i = 0; i < 6; i++) chapterFile(i).path,
    ];
    final List<String> expected = <String>[
      for (int i = 0; i < 6; i++) 'i$i.png',
    ];
    // 每个 isolate 各自从零构造书、各自读写同一份缓存（插图册 / 歌词模式 / 书架插图库
    // / 兄弟卷预览同时打开同一本书的形态）。每轮先删掉缓存，让先算完的 isolate 替换
    // 文件时后到的正好在读——一轮撞上的概率不高（BUG-3519 修前单跑约三次红一次），
    // 多跑几轮让读与换的竞态在修前几乎必现。
    for (int round = 0; round < 12; round++) {
      if (cache.existsSync()) cache.deleteSync();
      final List<List<String>> results = await Future.wait(
        <Future<List<String>>>[
          for (int n = 0; n < 8; n++)
            runIsolateWithRoots(() {
              final EpubBook book = EpubBook(
                title: 'T',
                chapters: <EpubChapter>[
                  for (int i = 0; i < chapterPaths.length; i++)
                    EpubChapter.lazy(
                      id: 'c$i',
                      href: 'ch$i.xhtml',
                      mediaType: 'application/xhtml+xml',
                      filePath: chapterPaths[i],
                    ),
                ],
              );
              final EpubImageIndexLoad load = loadEpubImagesWithCache(
                book,
                File(cachePath),
              );
              return <String>[
                ...load.images.map((EpubImageRef r) => r.src),
                // 任何平台都不许有读写失败：共用 .tmp 会互相截断 / 互删；Windows 上读者开着
                // 目标时 rename 被拒（errno 5）、替换进行中读者开目标被拒（errno 32，
                // BUG-3519）——读与换必须互斥，不是「这次没写进去」。
                for (final EpubImageIndexCacheFailure f in load.failures)
                  'FAIL ${f.stage} ${f.error}',
              ];
            }),
        ],
      );
      for (final List<String> r in results) {
        expect(r, expected, reason: 'round $round');
      }
    }
    expect(
      cache.parent.listSync().whereType<File>().where(
        (File f) => f.path.endsWith('.tmp'),
      ),
      isEmpty,
      reason: 'every writer used its own temp file and cleaned it up',
    );
    // 留下来的缓存完整可读。
    expect(srcs(loadImages(lazyBook(6), cache)), expected);
  });

  group('production cache location', () {
    late EnginePaths previous;

    setUp(() => previous = enginePaths);
    tearDown(() => enginePaths = previous);

    test('no cache file without installed engine paths', () async {
      enginePaths = const UninstalledEnginePaths();
      expect(await epubImageIndexCacheFileFor(bookDir()), isNull);
    });

    test('deleting a book also deletes its illustration-index cache', () async {
      final Directory support = Directory('${dir.path}/support')..createSync();
      enginePaths = FixedEnginePaths(
        documents: Directory('${dir.path}/docs'),
        support: support,
        temp: Directory('${dir.path}/tmp'),
      );
      Directory(bookDir()).createSync(recursive: true);
      writeChapter(0, '<img src="a.png"/>');
      final File? cache = await epubImageIndexCacheFileFor(bookDir());
      expect(cache, isNotNull);
      expect(cache!.path, startsWith(support.path));
      loadImages(lazyBook(1), cache);
      expect(cache.existsSync(), isTrue);

      await EpubStorage.deleteBookDir(bookDir());

      expect(Directory(bookDir()).existsSync(), isFalse);
      expect(cache.existsSync(), isFalse, reason: 'orphaned cache file');
    });
  });

  test('a book without on-disk chapters is never cached', () {
    final EpubBook eager = EpubBook(
      title: 'T',
      chapters: <EpubChapter>[
        EpubChapter(
          id: 'c0',
          href: 'ch0.xhtml',
          mediaType: 'application/xhtml+xml',
          html: '<html><body><img src="a.png"/></body></html>',
        ),
      ],
    );
    expect(epubImageIndexFingerprint(eager), isNull);
    final File cache = cacheFileFor();
    expect(srcs(loadImages(eager, cache)), <String>['a.png']);
    expect(cache.existsSync(), isFalse);
  });

  test('the fingerprint carries the scan version', () {
    writeChapter(0, '<img src="a.png"/>');
    expect(
      epubImageIndexFingerprint(lazyBook(1)),
      startsWith('v$kEpubImageIndexCacheVersion|'),
    );
  });
  group('存储页的清空原语', () {
    late Directory cache;

    setUp(() => cache = Directory('${dir.path}/cache')..createSync());

    test('占用只算缓存条目：锁文件与不是本缓存写的东西不算', () {
      File('${cache.path}/a.json').writeAsStringSync('12345');
      File('${cache.path}/b.json.1.2.3.tmp').writeAsStringSync('123');
      File('${cache.path}/$kEpubImageIndexLockFileName').writeAsStringSync('');
      File('${cache.path}/stranger.bin').writeAsStringSync('1234567');
      // 子目录里的同名后缀文件不是本缓存写的（条目只在缓存目录的第一层）。
      File('${cache.path}/sub/c.json')
        ..createSync(recursive: true)
        ..writeAsStringSync('99');
      expect(measureEpubImageIndexCache(cache), (count: 2, bytes: 8));
      expect(measureEpubImageIndexCache(Directory('${dir.path}/missing')), (
        count: 0,
        bytes: 0,
      ));
    });

    test('清空删掉缓存文件与孤儿临时文件，留下锁文件与正在写的临时文件', () {
      final File json = File('${cache.path}/a.json')..writeAsStringSync('{}');
      final File orphan = File('${cache.path}/a.json.1.2.3.tmp')
        ..writeAsStringSync('x')
        ..setLastModifiedSync(
          DateTime.now().subtract(
            kEpubImageIndexOrphanTmpAge + const Duration(minutes: 1),
          ),
        );
      final File inFlight = File('${cache.path}/b.json.4.5.6.tmp')
        ..writeAsStringSync('y');
      final File lock = File('${cache.path}/$kEpubImageIndexLockFileName')
        ..writeAsStringSync('');
      final File stranger = File('${cache.path}/stranger.bin')
        ..writeAsStringSync('z');

      final EpubImageIndexClearResult result = clearEpubImageIndexCache(cache);
      expect(result.deleted, 2);
      expect(result.failures, isEmpty);
      expect(json.existsSync(), isFalse);
      expect(orphan.existsSync(), isFalse);
      expect(inFlight.existsSync(), isTrue);
      expect(lock.existsSync(), isTrue, reason: '锁文件是互斥协议本身，删了互斥就失效');
      expect(stranger.existsSync(), isTrue);
    });

    test('清空与读者互斥：读者持共享锁期间清空等着，放锁后才删', () async {
      final File json = File('${cache.path}/a.json')..writeAsStringSync('{}');
      final RandomAccessFile reader = File(
        '${cache.path}/$kEpubImageIndexLockFileName',
      ).openSync(mode: FileMode.append);
      reader.lockSync(FileLock.blockingShared);
      final String cachePath = cache.path;
      final Future<EpubImageIndexClearResult> clearing = runIsolateWithRoots(
        () => clearEpubImageIndexCache(Directory(cachePath)),
      );
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(json.existsSync(), isTrue, reason: '读者还握着共享锁，清空不能先删');
      reader.unlockSync();
      reader.closeSync();
      final EpubImageIndexClearResult result = await clearing;
      expect(result.deleted, 1);
      expect(json.existsSync(), isFalse);
      // 只在 Windows 上断言「等着」：POSIX 的文件锁（fcntl）是按进程算的，同一个进程里的
      // 两个 isolate 互相不挡（dist 的 macOS worker 实测如此）。那边不靠这把锁也安全：
      // 删掉一个别人正开着的文件不影响已经打开的读者，条目的写入是「临时文件 + 改名」。
    }, skip: Platform.isWindows ? null : 'POSIX 文件锁按进程算，进程内不互斥');

    test('读者正开着一个条目时清空：读者手里那份读得完整（各平台都成立）', () async {
      final File json = File('${cache.path}/a.json')
        ..writeAsStringSync('{"k":1}');
      final RandomAccessFile open = json.openSync();
      final String cachePath = cache.path;
      // Windows 上读者按协议握着共享锁读，清空等它；POSIX 上清空直接删，读者不受影响。
      final RandomAccessFile lock = File(
        '${cache.path}/$kEpubImageIndexLockFileName',
      ).openSync(mode: FileMode.append);
      lock.lockSync(FileLock.blockingShared);
      final Future<EpubImageIndexClearResult> clearing = runIsolateWithRoots(
        () => clearEpubImageIndexCache(Directory(cachePath)),
      );
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(String.fromCharCodes(open.readSync(64)), '{"k":1}');
      open.closeSync();
      lock.unlockSync();
      lock.closeSync();
      expect((await clearing).deleted, 1);
      expect(json.existsSync(), isFalse);
    });

    test('读者看到文件存在、打开时已被清空删掉：按未命中现算，不报缓存失败'
        '（POSIX 上同进程 isolate 的清空不与读者互斥）', () {
      writeChapter(0, '<p>a</p><img src="a.png"/>');
      final File cache = cacheFileFor();
      loadEpubImagesWithCache(lazyBook(1), cache);
      expect(cache.existsSync(), isTrue);

      final EpubImageIndexLoad load = IOOverrides.runZoned(
        () => loadEpubImagesWithCache(lazyBook(1), cache),
        createFile: (String path) => path == cache.path
            ? _VanishingFile(path)
            : Zone.root.run(() => File(path)),
      );
      expect(srcs(load.images), <String>['a.png']);
      expect(load.failures, isEmpty, reason: '被删掉的缓存 = 未命中，不是读失败');
    });

    test('目录不存在时清空什么都不做（不为了加锁去建目录）', () {
      final Directory missing = Directory('${dir.path}/missing');
      expect(clearEpubImageIndexCache(missing).deleted, 0);
      expect(missing.existsSync(), isFalse);
    });
  });
}

/// `existsSync` 看得到、读的时候已经不在的文件（存在性检查与打开之间被别的 isolate
/// 删掉）。其余操作落到磁盘上真的那一份。
class _VanishingFile implements File {
  _VanishingFile(this.path);

  @override
  final String path;

  File get _real => Zone.root.run(() => File(path));

  @override
  bool existsSync() => true;

  @override
  String readAsStringSync({Encoding encoding = utf8}) =>
      throw PathNotFoundException(path, const OSError('No such file', 2));

  @override
  Directory get parent => _real.parent;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('unexpected ${invocation.memberName}');
}
