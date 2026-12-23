/// 排版引擎取章：读章、净化、注入样式、计数在后台 isolate 做，结果与就地做逐字相同。
library;

import 'dart:convert';
import 'dart:io';

import 'package:fushi/src/reader/fushi_layout_reader_view.dart';
import 'package:fushi/src/reader/fushi_layout_runtime.dart';
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart';

const String _style = '<style id="x">p{color:red}</style>';
const String _source =
    '<html><head><title/></head><body><p>猫が鳴く。</p></body></html>';

void main() {
  test('后台取章：样式插在 </head> 前，字数按净化后的正文数', () async {
    final Directory dir = Directory.systemTemp.createTempSync('fl_chapter_');
    addTearDown(() => dir.deleteSync(recursive: true));
    File(p.join(dir.path, 'c.xhtml')).writeAsStringSync(_source);
    final EpubChapter chapter = EpubChapter.lazy(
      id: 'c',
      href: 'c.xhtml',
      mediaType: 'application/xhtml+xml',

      filePath: p.join(dir.path, 'c.xhtml'),
    );
    final ({String html, int units})? built = await buildFlChapterOffUi(
      chapter,
      _style,
    );
    expect(built, buildFlChapter(_source, _style));
    expect(built!.html, contains('\n$_style\n</head>'));
    expect(
      built.units,
      FushiLayoutRuntime.countHtmlStudyUnitsPerTextNode(built.html),
    );
    expect(built.units, greaterThan(0));
  });

  test('没有 </head> 时样式放最前；空章返回 null 交给资源表', () async {
    expect(buildFlChapter('<p>猫</p>', _style).html, startsWith('$_style\n'));
    expect(
      await buildFlChapterOffUi(
        EpubChapter(
          id: 'c',
          href: 'c.xhtml',
          mediaType: 'application/xhtml+xml',
          html: '',
        ),
        _style,
      ),
      isNull,
    );
  });

  test('超过排版进程上限的章照旧报 chapter_exceeds_1mib', () async {
    final String big =
        '<p>${'猫' * (FushiLayoutRuntime.maxChapterHtmlBytes ~/ 2)}</p>';
    expect(
      utf8.encode(big).length,
      greaterThan(FushiLayoutRuntime.maxChapterHtmlBytes),
    );
    await expectLater(
      buildFlChapterOffUi(
        EpubChapter(
          id: 'c',
          href: 'c.xhtml',
          mediaType: 'application/xhtml+xml',
          html: big,
        ),
        _style,
      ),
      throwsA(
        isA<StateError>().having(
          (StateError e) => e.message,
          'message',
          'chapter_exceeds_1mib',
        ),
      ),
    );
  });

  test('阅读页取章先走后台；就地备章只留给空章退回资源表', () {
    final String body = DartSource.file(
      'lib/src/reader/fushi_layout_reader_view.dart',
    ).bodyCode('_prepareChapter');
    final int off = body.indexOf('await buildFlChapterOffUi(');
    expect(off, greaterThanOrEqualTo(0));
    expect(body.indexOf('buildFlChapter('), greaterThan(off));
    expect(body, isNot(contains('.html;')));
  });
}
