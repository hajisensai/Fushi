// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
// BUG-5830：「这条 srt_books 行是不是一本真书的有声书半边」只有一个判据
// `srtBookIsEpubPairedHalf`（packages/fushi_audio/lib/src/audiobook/srt_book_model.dart）。
//
// 这类 bug 的写法是「拿本机 bookKey 现算配对 uid，再跟行上的 uid 比 / 按它查行」：
// 互联下载的配对行沿用对端 uid `srtbook_epub_<对端 bookKey>`，现算的 uid 对不上它，
// 于是真书被当成正文由 cue 生成的字幕书（换字幕重写用户的 EPUB）、按 uid 找不到
// 配对行（另落第二行、换音频漏掉它）。守卫：`epubBackedSrtBookUid(` 只许出现在定义
// 文件与唯一的铸 uid 写入点；`srtbook_epub_` 字面量只许在定义文件里。注释不算。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// 允许调用 `epubBackedSrtBookUid(` 的文件（相对 `fushi/`）。
const Map<String, String> _uidMinters = <String, String>{
  '../packages/fushi_audio/lib/src/audiobook/srt_book_model.dart':
      '定义：铸 uid 的规则与唯一判据',
  '../packages/fushi_engine/lib/media/import/epub_backed_srt_book.dart':
      '唯一写入点：这本书还没有配对行（pairedHalfUidFor 为 null）时铸新 uid',
};

const String _definition =
    '../packages/fushi_audio/lib/src/audiobook/srt_book_model.dart';

List<File> _dartSources() => <File>[
  for (final String root in <String>[
    'lib',
    for (final FileSystemEntity e in Directory('../packages').listSync())
      if (e is Directory && Directory(p.join(e.path, 'lib')).existsSync())
        p.join(e.path, 'lib'),
  ])
    for (final FileSystemEntity f in Directory(root).listSync(recursive: true))
      if (f is File &&
          f.path.endsWith('.dart') &&
          !f.path.endsWith('.g.dart') &&
          !f.path.endsWith('.freezed.dart'))
        f,
];

/// 去掉注释行与行尾 `//` 注释后的代码文本（足够判断调用与字面量）。
String _code(File f) => <String>[
  for (final String line in f.readAsLinesSync())
    if (!line.trimLeft().startsWith('//'))
      line.contains(' // ') ? line.substring(0, line.indexOf(' // ')) : line,
].join('\n');

String _rel(File f) => p.posix.joinAll(p.split(p.normalize(f.path)));

void main() {
  final List<File> sources = _dartSources();

  test('scan sees the definition file (the scan is not empty)', () {
    expect(sources.map(_rel), contains(_definition));
    expect(sources.length, greaterThan(1000));
  });

  test('only the definition and the minting writer derive the paired uid', () {
    final List<String> offenders = <String>[
      for (final File f in sources)
        if (!_uidMinters.containsKey(_rel(f)) &&
            _code(f).contains('epubBackedSrtBookUid('))
          _rel(f),
    ];
    expect(
      offenders,
      isEmpty,
      reason:
          '按现算的配对 uid 判「是不是配对行」或找配对行，会漏掉沿用对端 uid 的下载'
          '配对行（BUG-5830）。判据用 srtBookIsEpubPairedHalf / '
          'SrtBookRepository.isEpubPairedHalf，找行用 pairedHalfUidFor。',
    );
  });

  test('the paired uid prefix is spelled only in the definition', () {
    final List<String> offenders = <String>[
      for (final File f in sources)
        if (_rel(f) != _definition && _code(f).contains('srtbook_epub_'))
          _rel(f),
    ];
    expect(offenders, isEmpty);
  });
}
