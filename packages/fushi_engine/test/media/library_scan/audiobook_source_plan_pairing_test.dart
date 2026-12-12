import 'package:fushi_engine/media/library_scan/audiobook_source_scan.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 有声书来源划书接书架文件夹导入的配对规则（拍板 design-arch-audiobook-kind：服务端与
/// app 的有声书来源走引擎同一份 `planAudiobookFolders`，不在书目录里的 EPUB 按
/// `pairBooksWithAudiobooks` 的 R2–R4 并进书目录）。纯函数，不碰磁盘。
void main() {
  final String root = p.normalize(p.absolute('ab_root'));
  String at(List<String> parts) => p.joinAll(<String>[root, ...parts]);

  AudiobookFolder folderAt(List<AudiobookFolder> folders, String path) =>
      folders.singleWhere((AudiobookFolder f) => f.path == path);

  test('R2 同名子目录：D/X.epub 并进音频目录 D/X（含分碟），书身份仍是音频目录', () {
    final List<AudiobookFolder> folders = planAudiobookFolders(
      rootPath: root,
      files: <String>[
        at(<String>['Author', 'Novel.epub']),
        at(<String>['Author', 'Novel', 'CD1', '01.mp3']),
        at(<String>['Author', 'Novel', 'CD2', '01.mp3']),
        at(<String>['Author', 'Novel', 'Novel.srt']),
      ],
    );
    expect(folders, hasLength(1));
    final AudiobookFolder book = folderAt(
      folders,
      at(<String>['Author', 'Novel']),
    );
    expect(book.files, contains(at(<String>['Author', 'Novel.epub'])));
    expect(book.files.where((String f) => f.endsWith('.mp3')), hasLength(2));
  });

  test('R3 卷号：多卷 EPUB 各配同卷号的音频目录', () {
    final List<AudiobookFolder> folders = planAudiobookFolders(
      rootPath: root,
      files: <String>[
        at(<String>['Series', 'Series 1.epub']),
        at(<String>['Series', 'Series 2.epub']),
        at(<String>['Series', 'Vol.1', '01.mp3']),
        at(<String>['Series', 'Vol.2', '01.mp3']),
      ],
    );
    expect(folders, hasLength(2));
    expect(
      folderAt(folders, at(<String>['Series', 'Vol.1'])).files,
      contains(at(<String>['Series', 'Series 1.epub'])),
    );
    expect(
      folderAt(folders, at(<String>['Series', 'Vol.2'])).files,
      contains(at(<String>['Series', 'Series 2.epub'])),
    );
  });

  test('已有 EPUB 的书目录不被认领；对不上的 EPUB 不入划书结果', () {
    final List<AudiobookFolder> folders = planAudiobookFolders(
      rootPath: root,
      files: <String>[
        at(<String>['Book', 'Book.epub']),
        at(<String>['Book', '01.mp3']),
        at(<String>['Other.epub']),
        at(<String>['Shelf', 'Unrelated.epub']),
        at(<String>['Shelf', 'Talk', '01.mp3']),
      ],
    );
    expect(folders.map((AudiobookFolder f) => f.path), <String>[
      at(<String>['Book']),
      at(<String>['Shelf', 'Talk']),
    ]);
    expect(
      folderAt(
        folders,
        at(<String>['Book']),
      ).files.where((String f) => f.endsWith('.epub')),
      <String>[
        at(<String>['Book', 'Book.epub']),
      ],
    );
    expect(
      folderAt(folders, at(<String>['Shelf', 'Talk'])).files,
      isNot(contains(at(<String>['Shelf', 'Unrelated.epub']))),
    );
  });

  test('冲突（两本书抢同一目录）一律不配', () {
    final List<AudiobookFolder> folders = planAudiobookFolders(
      rootPath: root,
      files: <String>[
        at(<String>['D', 'Tale.epub']),
        at(<String>['D', 'tale.epub']),
        at(<String>['D', 'Tale', '01.mp3']),
      ],
    );
    expect(folders, hasLength(1));
    expect(
      folders.single.files.where((String f) => f.endsWith('.epub')),
      isEmpty,
    );
  });
}
