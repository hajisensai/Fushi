import 'package:fushi_engine/media/library_scan/audiobook_source_scan.dart';
import 'package:fushi_engine/media/library_scan/source_file_system.dart';
import 'package:fushi_engine/media/library_scan/source_library_scanner.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

SourceFileEntry _file(String path) =>
    SourceFileEntry(name: p.basename(path), path: path, isDirectory: false);

/// 扫描计划随宿主能力变（架构重构 E1）：没有 PDF 栅格化的宿主（服务端）`.pdf` 既不是书
/// 也不是漫画卷；有声书来源的划书是纯函数，只看列目录结果。
void main() {
  final String root = p.join(p.separator, 'lib');

  test('includePdf=false：书来源里的 .pdf 不进计划，EPUB 照常', () {
    final List<SourceFileEntry> files = <SourceFileEntry>[
      _file(p.join(root, 'a.epub')),
      _file(p.join(root, 'b.pdf')),
    ];
    expect(
      planScanFromFileList(
        files,
      ).books.map((ScanBookItem i) => p.basename(i.bookPath)),
      <String>['a.epub', 'b.pdf'],
    );
    expect(
      planScanFromFileList(
        files,
        includePdf: false,
      ).books.map((ScanBookItem i) => p.basename(i.bookPath)),
      <String>['a.epub'],
    );
  });

  test('includePdf=false：漫画来源里的 .pdf 不算一卷', () {
    final List<SourceFileEntry> files = <SourceFileEntry>[
      _file(p.join(root, 'Vol1.cbz')),
      _file(p.join(root, 'Vol2.pdf')),
    ];
    List<String> volumes(bool includePdf) =>
        planScanFromFileList(files, mangaRootPath: root, includePdf: includePdf)
            .mangaArchives
            .map((ScanMangaArchiveItem i) => p.basename(i.archivePath))
            .toList();
    expect(volumes(true), containsAll(<String>['Vol1.cbz', 'Vol2.pdf']));
    expect(volumes(false), <String>['Vol1.cbz']);
  });

  test('有声书划书：分碟目录并进上一层，散放音频各一本，说明文件不算', () {
    final List<AudiobookFolder> books = planAudiobookFolders(
      rootPath: root,
      files: <String>[
        p.join(root, 'Book', 'CD1', '01.mp3'),
        p.join(root, 'Book', 'CD2', '01.mp3'),
        p.join(root, 'Book', 'book.srt'),
        p.join(root, 'Loose.m4b'),
        p.join(root, 'Loose.srt'),
        p.join(root, 'Notes', 'readme.txt'),
      ],
    );
    expect(books.map((AudiobookFolder b) => p.basename(b.path)), <String>[
      'Book',
      'Loose.m4b',
    ]);
    expect(books.first.files, hasLength(3));
    expect(
      books.last.files.map(p.basename),
      unorderedEquals(<String>['Loose.m4b', 'Loose.srt']),
    );
  });
}
