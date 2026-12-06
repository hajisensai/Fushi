/// 载体分类（漫画/书籍导入分家的判据核心）。
///
/// [classifyImportCarrier] 是从 `BookImportDialog._importEpubOnly` 函数体里提出来的
/// ——那里原本有 4 个按顺序早退的 if（目录 / .pdf / .mokuro / .cbz|图片型压缩包），
/// 埋在导入执行阶段、必须真跑一次导入才能验证。提成纯函数后可以在这里穷举，包括
/// 那几条**顺序敏感**的分支：分支顺序一旦被人「整理」乱，PDF 会被当文本转成乱码
/// EPUB、.mokuro 的 JSON 会被当纯文本吞掉、带点的目录名会取出假扩展名。
library;

import 'dart:io';

import 'package:test/test.dart';
import 'package:fushi_engine/media/import/import_carrier.dart';

/// 默认判据：什么都不是目录、什么都不是图片压缩包、没有目录含页图或整卷文件。
ImportCarrier classify(
  String path, {
  Set<String> directories = const <String>{},
  Set<String> imageArchives = const <String>{},
  Set<String> pageImageDirs = const <String>{},
  Map<String, int> carrierFileDirs = const <String, int>{},
  Map<String, int> mokuroFileDirs = const <String, int>{},
}) => classifyImportCarrier(
  path,
  isDirectory: directories.contains,
  isImageArchive: imageArchives.contains,
  directoryHasPageImages: pageImageDirs.contains,
  directoryCarrierFileCount: (String p) => carrierFileDirs[p] ?? 0,
  directoryMokuroFileCount: (String p) => mokuroFileDirs[p] ?? 0,
);

void main() {
  group('漫画载体', () {
    test('目录 → mangaFolder', () {
      expect(
        classify('/m/vol1', directories: <String>{'/m/vol1'}),
        ImportCarrier.mangaFolder,
      );
    });

    test('目录判定必须先于扩展名判定：带点的目录名不会被当成文件', () {
      // `p.extension('/m/Vol.1')` == '.1'，落到任何扩展名分支都会误判。
      expect(
        classify('/m/Vol.1', directories: <String>{'/m/Vol.1'}),
        ImportCarrier.mangaFolder,
      );
      // 更狠的一例：目录名以真实文件扩展名结尾。
      expect(
        classify('/m/scan.zip', directories: <String>{'/m/scan.zip'}),
        ImportCarrier.mangaFolder,
      );
    });

    test('.mokuro → mangaMokuro（不得被文本分支吞掉）', () {
      expect(classify('/m/vol1.mokuro'), ImportCarrier.mangaMokuro);
    });

    test('.cbz → mangaArchive，无需读包', () {
      expect(classify('/m/vol1.cbz'), ImportCarrier.mangaArchive);
    });

    test('.cbr / .rar / .cb7 → mangaArchive，无需读包', () {
      expect(classify('/m/vol1.cbr'), ImportCarrier.mangaArchive);
      expect(classify('/m/vol1.rar'), ImportCarrier.mangaArchive);
      expect(classify('/m/vol1.cb7'), ImportCarrier.mangaArchive);
    });

    test('图片型 .zip → mangaArchive', () {
      expect(
        classify('/m/vol1.zip', imageArchives: <String>{'/m/vol1.zip'}),
        ImportCarrier.mangaArchive,
      );
    });

    test('图片型 .epub（扫描版漫画）→ mangaArchive', () {
      expect(
        classify('/m/scan.epub', imageArchives: <String>{'/m/scan.epub'}),
        ImportCarrier.mangaArchive,
      );
    });

    test('.fushi-manga-audio → mangaAudioPackage（是 zip 也不读包、不当页图压缩包）', () {
      expect(
        classify(
          '/m/vol1.fushi-manga-audio',
          imageArchives: <String>{'/m/vol1.fushi-manga-audio'},
        ),
        ImportCarrier.mangaAudioPackage,
      );
      expect(
        classify('/m/VOL1.FUSHI-MANGA-AUDIO'),
        ImportCarrier.mangaAudioPackage,
      );
    });

    test('isManga 覆盖且仅覆盖五种漫画载体', () {
      expect(ImportCarrier.mangaFolder.isManga, isTrue);
      expect(ImportCarrier.mangaAudioPackage.isManga, isTrue);
      expect(ImportCarrier.mangaBatchFolder.isManga, isTrue);
      expect(ImportCarrier.mangaMokuro.isManga, isTrue);
      expect(ImportCarrier.mangaArchive.isManga, isTrue);
      expect(ImportCarrier.pdf.isManga, isFalse);
      expect(ImportCarrier.epub.isManga, isFalse);
      expect(ImportCarrier.text.isManga, isFalse);
    });
  });

  /// BUG-1649：用户在漫画框选了一个**装着 20 卷 EPUB 的文件夹**，被当成页图目录，
  /// 扫不到任何图片扩展名的文件，报 `Manga image folder has no pages`。目录里装
  /// 什么是数据的形状，不是错误情况——缺的是一个载体身份。
  group('目录的两种形状（BUG-1649）', () {
    test('有页图 → mangaFolder（与改动前逐字节一致）', () {
      expect(
        classify(
          '/m/vol1',
          directories: <String>{'/m/vol1'},
          pageImageDirs: <String>{'/m/vol1'},
        ),
        ImportCarrier.mangaFolder,
      );
    });

    test('无页图但装着整卷文件 → mangaBatchFolder', () {
      expect(
        classify(
          '/m/series',
          directories: <String>{'/m/series'},
          carrierFileDirs: <String, int>{'/m/series': 20},
        ),
        ImportCarrier.mangaBatchFolder,
      );
    });

    // 「散图只是整卷文件的封面」由 directoryHasPageImages 自己判（iycDWb7ys6，真文件系统
    // 判据见 manga_folder_batch_test）；这里只钉：它说有成卷页图，就是页图目录。
    test('成卷页图与整卷文件同时在场 → mangaFolder', () {
      expect(
        classify(
          '/m/mixed',
          directories: <String>{'/m/mixed'},
          pageImageDirs: <String>{'/m/mixed'},
          carrierFileDirs: <String, int>{'/m/mixed': 3},
        ),
        ImportCarrier.mangaFolder,
      );
    });

    test('空目录 → mangaFolder（让导入器抛那句「没有页」，这里没有更准确的话）', () {
      expect(
        classify('/m/empty', directories: <String>{'/m/empty'}),
        ImportCarrier.mangaFolder,
      );
    });
  });

  /// BUG-2785：mokuro 的标准产物是「`卷.mokuro` + 同名页图子目录」。页图判据递归
  /// 压平进子目录，于是装着这两样的文件夹被当成页图目录，OCR 结果被静默丢掉。
  group('目录里有 .mokuro（BUG-2785）', () {
    test('恰好一个 .mokuro + 页图子目录 → mangaMokuro（不再被页图判据抢先）', () {
      expect(
        classify(
          '/m/vol1-dir',
          directories: <String>{'/m/vol1-dir'},
          pageImageDirs: <String>{'/m/vol1-dir'},
          carrierFileDirs: <String, int>{'/m/vol1-dir': 1},
          mokuroFileDirs: <String, int>{'/m/vol1-dir': 1},
        ),
        ImportCarrier.mangaMokuro,
      );
    });

    test('两个及以上 .mokuro → mangaBatchFolder（逐卷各带各的 OCR）', () {
      expect(
        classify(
          '/m/series',
          directories: <String>{'/m/series'},
          pageImageDirs: <String>{'/m/series'},
          carrierFileDirs: <String, int>{'/m/series': 2},
          mokuroFileDirs: <String, int>{'/m/series': 2},
        ),
        ImportCarrier.mangaBatchFolder,
      );
    });

    test('没有 .mokuro → 原有顺序不变（页图优先）', () {
      expect(
        classify(
          '/m/plain',
          directories: <String>{'/m/plain'},
          pageImageDirs: <String>{'/m/plain'},
          carrierFileDirs: <String, int>{'/m/plain': 2},
        ),
        ImportCarrier.mangaFolder,
      );
    });
  });

  group('书籍载体', () {
    test('.pdf → pdf（必须先于文本分支，否则二进制被转成乱码 EPUB）', () {
      expect(classify('/b/doc.pdf'), ImportCarrier.pdf);
    });

    test('普通 .epub → epub', () {
      expect(classify('/b/novel.epub'), ImportCarrier.epub);
    });

    test('非图片型 .zip → epub 分支（维持既有兜底语义）', () {
      expect(classify('/b/dict.zip'), ImportCarrier.epub);
    });

    test('.txt / .md / .html → text', () {
      expect(classify('/b/a.txt'), ImportCarrier.text);
      expect(classify('/b/a.md'), ImportCarrier.text);
      expect(classify('/b/a.html'), ImportCarrier.text);
    });

    test('无扩展名文件 → text（非 epub/zip 一律尝试文本转换）', () {
      expect(classify('/b/README'), ImportCarrier.text);
    });

    test('不认识的扩展名 → text', () {
      expect(classify('/b/a.weirdext'), ImportCarrier.text);
    });
  });

  group('读包判据只在真正二义时才被调用', () {
    test('.cbz / .cbr / .rar / .cb7 / .mokuro / .pdf / .txt 都不触发读包', () {
      final List<String> probed = <String>[];
      for (final String path in <String>[
        '/x/a.cbz',
        '/x/a.cbr',
        '/x/a.rar',
        '/x/a.cb7',
        '/x/a.mokuro',
        '/x/a.pdf',
        '/x/a.txt',
      ]) {
        classifyImportCarrier(
          path,
          isDirectory: (_) => false,
          isImageArchive: (String pth) {
            probed.add(pth);
            return false;
          },
          directoryHasPageImages: (_) => false,
          directoryCarrierFileCount: (_) => 0,
          directoryMokuroFileCount: (_) => 0,
        );
      }
      expect(probed, isEmpty, reason: '扩展名已能定性时不得白开一次包');
    });

    test('目录不触发读包', () {
      final List<String> probed = <String>[];
      classifyImportCarrier(
        '/x/vol.zip',
        isDirectory: (_) => true,
        isImageArchive: (String pth) {
          probed.add(pth);
          return false;
        },
        directoryHasPageImages: (_) => false,
        directoryCarrierFileCount: (_) => 0,
        directoryMokuroFileCount: (_) => 0,
      );
      expect(probed, isEmpty, reason: '目录在读包判据之前就已早退');
    });

    test('.zip / .epub 才触发读包', () {
      final List<String> probed = <String>[];
      for (final String path in <String>['/x/a.zip', '/x/a.epub']) {
        classifyImportCarrier(
          path,
          isDirectory: (_) => false,
          isImageArchive: (String pth) {
            probed.add(pth);
            return false;
          },
          directoryHasPageImages: (_) => false,
          directoryCarrierFileCount: (_) => 0,
          directoryMokuroFileCount: (_) => 0,
        );
      }
      expect(probed, <String>['/x/a.zip', '/x/a.epub']);
    });
  });

  group('大小写与路径分隔符', () {
    test('扩展名大小写不敏感', () {
      expect(classify('/m/VOL1.CBZ'), ImportCarrier.mangaArchive);
      expect(classify('/m/VOL1.RAR'), ImportCarrier.mangaArchive);
      expect(classify('/m/VOL1.CBR'), ImportCarrier.mangaArchive);
      expect(classify('/m/VOL1.MOKURO'), ImportCarrier.mangaMokuro);
      expect(classify('/b/DOC.PDF'), ImportCarrier.pdf);
    });

    test('Windows 反斜杠路径同样定性', () {
      expect(classify(r'C:\manga\vol1.cbz'), ImportCarrier.mangaArchive);
      expect(classify(r'C:\books\novel.epub'), ImportCarrier.epub);
    });
  });

  group('ImportCarrierResolver 按路径记忆（不重复开包）', () {
    /// 造一个会数「开了几次包」的 resolver。`isImageArchive` 就是真实现里那次
    /// 全量同步解压的位置，数它 = 数解压次数。
    ({ImportCarrierResolver resolver, List<String> probes}) makeResolver({
      Set<String> imageArchives = const <String>{},
    }) {
      final List<String> probes = <String>[];
      return (
        resolver: ImportCarrierResolver(
          isDirectory: (String _) => false,
          isImageArchive: (String path) {
            probes.add(path);
            return imageArchives.contains(path);
          },
          directoryHasPageImages: (String _) => false,
          directoryCarrierFileCount: (String _) => 0,
          directoryMokuroFileCount: (String _) => 0,
        ),
        probes: probes,
      );
    }

    test('同一个 .epub 问三次只开一次包（书籍导入的真实提问序列）', () {
      // 这三次提问对应 BookImportDialog 里真实存在的三处：选中时的漫画闸门、
      // _doImport 的兜底闸门、_importEpubOnly 的分派。修复前每次都整包解压。
      final r = makeResolver();
      for (int i = 0; i < 3; i++) {
        expect(r.resolver.resolve('/b/novel.epub'), ImportCarrier.epub);
      }
      expect(r.probes.length, 1, reason: '载体身份是路径的函数，问三次不该解压三次');
    });

    test('有声书对齐路径：两次闸门也只开一次包', () {
      // EPUB+字幕 走 _importEpubWithAlignment，根本不进 _importEpubOnly，
      // 所以它只被问两次——但分家前它一次都不开包，重复开包在这条路上纯属白开。
      final r = makeResolver();
      r.resolver.resolve('/b/novel.epub');
      r.resolver.resolve('/b/novel.epub');
      expect(r.probes.length, 1);
    });

    test('换路径必须重新定性（不得把上一个文件的判定张冠李戴）', () {
      final r = makeResolver(imageArchives: <String>{'/m/scan.zip'});
      expect(r.resolver.resolve('/b/novel.epub'), ImportCarrier.epub);
      expect(r.resolver.resolve('/m/scan.zip'), ImportCarrier.mangaArchive);
      expect(r.resolver.resolve('/b/novel.epub'), ImportCarrier.epub);
      expect(r.probes, <String>[
        '/b/novel.epub',
        '/m/scan.zip',
        '/b/novel.epub',
      ], reason: '换路径就得重算，记忆只对「同一个路径连续问」生效');
    });

    test('invalidate() 后重新开包（文件可能在对话框开着时被换掉）', () {
      final r = makeResolver();
      r.resolver.resolve('/b/novel.epub');
      r.resolver.invalidate();
      r.resolver.resolve('/b/novel.epub');
      expect(r.probes.length, 2);
    });

    test('内容变了必须重新定性：同一路径、文件被换掉（BUG-2168 复审）', () async {
      // 只用路径当记忆键是不够的：判定本身要**真开包读内容**，结论随内容变。
      // 可达路径全程在既有 UI 上——用户选了一个还在下载中、中央目录尚未落盘的
      // .cbz，判成非漫画后只弹一条 toast 并 return（对话框不关、resolver 不销毁）；
      // 下载完成后在同一个对话框里重选同一路径，单槽命中就返回过期判定，
      // isImageArchive 根本不再被调用，用户永远导不进去，只能关掉重开。
      final Directory dir = await Directory.systemTemp.createTemp(
        'carrier_memo_',
      );
      addTearDown(() => dir.delete(recursive: true));
      final File f = File('${dir.path}/vol.zip');
      await f.writeAsBytes(<int>[0]);

      final List<String> probes = <String>[];
      // 「开包」的答案跟着磁盘内容走：内容长度 >= 2 才算图片包（模拟「下载完成」）。
      final ImportCarrierResolver resolver = ImportCarrierResolver(
        isDirectory: (String _) => false,
        isImageArchive: (String path) {
          probes.add(path);
          return File(path).lengthSync() >= 2;
        },
        directoryHasPageImages: (String _) => false,
        directoryCarrierFileCount: (String _) => 0,
        directoryMokuroFileCount: (String _) => 0,
      );

      expect(
        resolver.resolve(f.path),
        ImportCarrier.epub,
        reason: '半截包：判据说它不是图片包',
      );
      expect(resolver.resolve(f.path), ImportCarrier.epub);
      expect(probes.length, 1, reason: '内容没变时仍然只开一次包');

      // 文件被换成完整的包（mtime + 大小都变了）。
      await f.writeAsBytes(<int>[0, 1, 2, 3]);
      expect(
        resolver.resolve(f.path),
        ImportCarrier.mangaArchive,
        reason: '内容变了就必须重新开包定性，不得返回过期判定',
      );
      expect(probes.length, 2);
    });

    test('记忆不改变判定结果本身（词典包一票否决照常）', () {
      // /d/dict.zip 不在 imageArchives 里 = 判据说它不是图片包（真实现里正是
      // 词典包一票否决给出的答案）。记忆层不得把它变成漫画。
      final r = makeResolver(imageArchives: <String>{'/m/scan.zip'});
      for (int i = 0; i < 3; i++) {
        expect(
          r.resolver.resolve('/d/dict.zip'),
          ImportCarrier.epub,
          reason: '缓存只省重复提问，绝不改答案',
        );
      }
      expect(r.probes.length, 1);
    });
  });

  group('PDF 能进漫画库，但不因此变成「漫画载体」', () {
    test('.pdf 的载体身份仍是 pdf（书籍框据此走 PdfImporter）', () {
      expect(classify('/b/scan.pdf'), ImportCarrier.pdf);
      expect(classify('/b/SCAN.PDF'), ImportCarrier.pdf, reason: '扩展名判定大小写不敏感');
    });

    test('pdf.isManga 恒 false：书籍框绝不把 PDF 转交漫画流程', () {
      // 这一条是防回归的核心。把 pdf 并进 isManga 会让「从书架选一份 PDF」
      // 弹出「这是漫画」并被转走——那是把一个本来正确的行为改坏。
      expect(ImportCarrier.pdf.isManga, isFalse);
    });

    test('pdf.isMangaCapable 为 true：漫画框收得下它', () {
      expect(ImportCarrier.pdf.isMangaCapable, isTrue);
    });

    test('isMangaCapable 只多放行 pdf，不放行 epub/text', () {
      expect(ImportCarrier.epub.isMangaCapable, isFalse);
      expect(ImportCarrier.text.isMangaCapable, isFalse);
      for (final ImportCarrier c in ImportCarrier.values) {
        if (c.isManga) {
          expect(c.isMangaCapable, isTrue, reason: '四种漫画载体必须全部仍被漫画框收下：$c');
        }
      }
    });

    test('.pdf 在整卷载体扩展名真相源里（选择器/批量枚举同源）', () {
      expect(kMangaCarrierFileExtensions, contains('.pdf'));
    });

    test('装着一批 PDF 的目录 → mangaBatchFolder（逐卷导）', () {
      expect(
        classify(
          '/m/series',
          directories: <String>{'/m/series'},
          carrierFileDirs: <String, int>{'/m/series': 12},
        ),
        ImportCarrier.mangaBatchFolder,
      );
    });
  });

  group('漫画误判时能否坚持按书导入', () {
    test('只有图片型 .epub 可以（书籍管线吃得下）', () {
      expect(
        canImportMangaCarrierAsBook(
          '/a/Picture Book.EPUB',
          ImportCarrier.mangaArchive,
        ),
        isTrue,
      );
    });

    test('书籍侧没有 importer 的漫画载体不给出口', () {
      for (final (String path, ImportCarrier carrier)
          in <(String, ImportCarrier)>[
            ('/a/v1.zip', ImportCarrier.mangaArchive),
            ('/a/v1.cbz', ImportCarrier.mangaArchive),
            ('/a/v1.mokuro', ImportCarrier.mangaMokuro),
            ('/a/v1.epub', ImportCarrier.mangaFolder),
          ]) {
        expect(
          canImportMangaCarrierAsBook(path, carrier),
          isFalse,
          reason: path,
        );
      }
    });
  });
}
