import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 源码守卫（v183 I1 / BUG-5782）：「按正文 bookKey 找有声书 / 字幕书」只有一个入口，
/// 即 `packages/fushi_audio/lib/src/audiobook/audiobook_identity.dart` 的身份换算
/// （`loadAudiobookIdentityRowsForBody` / `AudiobookRepository.resolveReaderBook`）。
///
/// v182 各处自己按 `srt_books.book_key` 查（`getSrtBookByBookKey`、
/// `SrtBookRepository.findByBookKey`），再各自猜「这行是配对行还是生成正文的独立字幕书」，
/// 猜法互不相同，同一本书在不同入口落到不同的 cue / 进度命名空间。这条守卫让这种
/// 旁路写不出来：
/// - `getSrtBookByBookKey` 只允许出现在它在 fushi_core 里的定义处；
/// - `SrtBookRepository` 不再有 `findByBookKey`（按正文查走身份换算）。
void main() {
  final Directory repoRoot = Directory.current.parent;

  List<File> libDartFiles() {
    final List<Directory> roots = <Directory>[
      Directory(p.join(repoRoot.path, 'fushi', 'lib')),
      for (final FileSystemEntity e in Directory(
        p.join(repoRoot.path, 'packages'),
      ).listSync())
        if (e is Directory && Directory(p.join(e.path, 'lib')).existsSync())
          Directory(p.join(e.path, 'lib')),
    ];
    return <File>[
      for (final Directory root in roots)
        for (final FileSystemEntity f in root.listSync(recursive: true))
          if (f is File &&
              f.path.endsWith('.dart') &&
              !f.path.endsWith('.g.dart'))
            f,
    ];
  }

  String rel(File f) =>
      p.relative(f.path, from: repoRoot.path).replaceAll(r'\', '/');

  test('lib 里 getSrtBookByBookKey 只剩 fushi_core 的定义', () {
    final List<File> files = libDartFiles();
    expect(files.length, greaterThan(100), reason: '扫描根找错了');
    final List<String> offenders = <String>[
      for (final File f in files)
        if (f.readAsStringSync().contains('getSrtBookByBookKey(') &&
            rel(f) !=
                'packages/fushi_core/lib/src/database/database_library.part.dart')
          rel(f),
    ];
    expect(
      offenders,
      isEmpty,
      reason:
          '按正文 bookKey 找字幕书一律走 loadAudiobookIdentityRowsForBody / '
          'AudiobookRepository.resolveReaderBook',
    );
  });

  test('SrtBookRepository 不再按正文 bookKey 查', () {
    final String src = File(
      p.join(
        repoRoot.path,
        'packages/fushi_audio/lib/src/audiobook/srt_book_repository.dart',
      ),
    ).readAsStringSync();
    expect(src.contains('findByBookKey('), isFalse);
    expect(src.contains('getSrtBookByBookKey('), isFalse);
  });
}
