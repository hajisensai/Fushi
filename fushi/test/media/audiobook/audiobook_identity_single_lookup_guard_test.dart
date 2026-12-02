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
/// - `SrtBookRepository` 不再有 `findByBookKey`（按正文查走身份换算）；
/// - 「一条字幕书行是有声书的第二份登记还是独立字幕书」只认身份绑定
///   （`SrtBook.textBookKey` / `bookKeyOfAudiobookId`）：同时经手 `SrtBook` / `SrtBookRow`
///   又按 bookKey 查 `audiobooks` 行的文件必须在下面的白名单里写明查的是哪本正文书。
///   v183 复审：书架「重新导入」与 `audiobook attach` 曾按「这个 bookKey 有没有
///   audiobooks 行」判有声书，只剩配对行的书被当成独立字幕书，换完字幕 cue 落进它不读
///   的命名空间。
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

  test('经手字幕书行的代码不以 audiobooks 行判有声书种类', () {
    // 文件 → 它按 bookKey 查 audiobooks 行时，那个 bookKey 是哪本正文书（不是拿字幕书
    // 行的 book_key 去猜种类）。新文件要进来先改成按 [SrtBook.textBookKey] 分派。
    const Map<String, String> allowed = <String, String>{
      'packages/fushi_audio/lib/src/audiobook/audiobook_repository.dart':
          'findByBookKey 的定义与按正文 bookKey 的写入口',
      'fushi/lib/src/media/audiobook/audiobook_import_dialog.dart':
          '对话框入参就是正文书 bookKey（书架按 textBookKey 分派进来）',
      'fushi/lib/src/media/metadata/book_metadata_scrape_facade.dart':
          '书键来自 book: 媒体标识；srt: 标识另走 getSrtBookByUid',
      'fushi/lib/src/ops/ctl_audiobook_routes.dart':
          'rematch 的 bookKey 来自书键或 SrtBook.textBookKey',
      'packages/fushi_engine/lib/media/audiobook/audiobook_alignment_service.dart':
          '对齐落库 / 换音频的入参是正文书 bookKey',
      'packages/fushi_engine/lib/sync/sync_asset_package_service.dart':
          '包的 audiobook 段按正文 bookKey 取登记行；cue 命名空间走 stateKeyOf',
    };
    final RegExp srtType = RegExp(r'\bSrtBook(Row)?\b');
    final RegExp audiobookRowLookup = RegExp(
      r'\b(getAudiobookByBookKey|findByBookKey)\(',
    );
    final List<String> offenders = <String>[
      for (final File f in libDartFiles())
        if (!allowed.containsKey(rel(f)) &&
            rel(f) !=
                'packages/fushi_core/lib/src/database/database_prefs_media.part.dart')
          if (srtType.hasMatch(f.readAsStringSync()) &&
              audiobookRowLookup.hasMatch(f.readAsStringSync()))
            rel(f),
    ];
    expect(
      offenders,
      isEmpty,
      reason:
          '字幕书行的种类只按身份绑定判（SrtBook.textBookKey / '
          'bookKeyOfAudiobookId），不按「有没有 audiobooks 行」',
    );
    for (final String path in allowed.keys) {
      expect(
        File(p.join(repoRoot.path, path)).existsSync(),
        isTrue,
        reason: '白名单里的 $path 已不存在，删掉这一条',
      );
    }
  });
}
