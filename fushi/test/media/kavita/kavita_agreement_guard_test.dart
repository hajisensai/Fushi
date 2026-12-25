// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
// 把 Kavita 服务器的页写进本地却不记成「一致的页」，之后别的设备的进度就会被认错
// （BUG-6856）。写入与记账各只有一个入口（漫画 KavitaMangaLedger、EPUB
// KavitaBookBindingStore），这里守着没有别处绕过它们。
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/product_source_roots.dart';
import '../../helpers/source_corpus.dart';

const String _kavita = 'lib/src/media/kavita/';
const String _ledger = '${_kavita}kavita_manga_ledger.dart';
const String _bindings = '${_kavita}kavita_book_binding_store.dart';
const String _store =
    '../packages/fushi_engine/lib/media/manga/manga_progress_store.dart';

void main() {
  Map<String, int> hits(String pattern, {bool Function(SourceFile f)? where}) {
    final RegExp re = RegExp(pattern);
    return <String, int>{
      for (final SourceFile f in productDartSources())
        if ((where == null || where(f)) && re.hasMatch(f.masked))
          f.path: re.allMatches(f.masked).length,
    };
  }

  bool inKavita(SourceFile f) => f.path.toLowerCase().contains('kavita');

  test('漫画：采用服务器的章状态只经 KavitaMangaLedger 落库', () {
    expect(
      hits(r'\badoptChapters\b').keys,
      unorderedEquals(<String>[_ledger, _store]),
    );
    expect(
      hits(
        r'\b(?:saveMangaChapterStates?|upsertMangaChapterStates\w*|markMangaChaptersRead)\b',
        where: inKavita,
      ),
      isEmpty,
    );
  });

  test('漫画：同步基线只由 KavitaMangaLedger 记', () {
    expect(
      hits(
        r'\.record(?:All)?\b',
        where: (SourceFile f) => f.masked.contains('KavitaMangaSyncStampStore'),
      ).keys,
      <String>[_ledger],
    );
  });

  test('漫画：不记一致的落库逐处登记（没标成的标记、只补已读标记）', () {
    expect(
      hits(
        r'\bKavitaMangaLanding\.localOnly\b',
        where: (SourceFile f) => f.path != _ledger,
      ),
      <String, int>{'${_kavita}kavita_manga_sync.dart': 2},
      reason: '新增一处前先确认：本地写进去的这一页真的不是服务器停着的页',
    );
  });

  test('EPUB：Kavita 侧写阅读位置、记一致的页都只在 KavitaBookBindingStore', () {
    expect(
      hits(
        r'\b(?:ReaderProgressStore\(|AdoptedProgressWrite\(|LocalProgressWrite\(|upsertReaderPosition\b)',
        where: inKavita,
      ).keys,
      <String>[_bindings],
    );
    expect(
      hits(r'\blastPushedPage:', where: inKavita).keys,
      unorderedEquals(<String>[
        _bindings,
        '${_kavita}kavita_book_binding.dart',
      ]),
    );
  });
}
