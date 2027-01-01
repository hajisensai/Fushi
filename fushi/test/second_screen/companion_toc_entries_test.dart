import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/second_screen/companion/companion_library_app_data.dart';
import 'package:fushi/src/second_screen/companion/companion_library_service.dart';
import 'package:fushi_core/fushi_core.dart';

void main() {
  List<(String, bool, bool)> entries(String tocJson, int? section) =>
      <(String, bool, bool)>[
        for (final CompanionEntrySource e in AppCompanionLibraryData.tocEntries(
          EpubBookRow(
            bookKey: 'k',
            uid: 'u',
            title: 'k',
            epubPath: 'k.epub',
            extractDir: StoredPath.external('/fake/k'),
            chapterCount: 3,
            chaptersJson:
                '[{"href":"0.xhtml"},{"href":"1.xhtml"},{"href":"2.xhtml"}]',
            tocJson: tocJson,
            importedAt: 1,
            format: 'epub',
            completedStampAt: 0,
          ),
          section,
        ))
          (e.title, e.finished, e.current),
      ];

  test('卷下的章按显示顺序排进来；正在读的卷不算读完', () {
    const String toc =
        '[{"title":"第一卷","href":"0.xhtml","children":['
        '{"title":"第1章","href":"1.xhtml"}]},'
        '{"title":"第二卷","href":"2.xhtml"}]';
    expect(entries(toc, 1), <Object>[
      ('第一卷', false, false),
      ('第1章', false, true),
      ('第二卷', false, false),
    ]);
    expect(entries(toc, 2), <Object>[
      ('第一卷', true, false),
      ('第1章', true, false),
      ('第二卷', false, true),
    ]);
    expect(
      entries(toc, null).any(((String, bool, bool) e) => e.$2 || e.$3),
      isFalse,
    );
  });

  test('小节与章同在一个文件：不出行，「当前」落在那一章', () {
    expect(
      entries(
        '[{"title":"C1","href":"0.xhtml","children":['
        '{"title":"1.1","href":"0.xhtml#a"},'
        '{"title":"1.2","href":"0.xhtml#b"},'
        '{"title":"1.3","href":"0.xhtml#c"}]},'
        '{"title":"C2","href":"1.xhtml"}]',
        0,
      ),
      <Object>[('C1', false, true), ('C2', false, false)],
    );
  });
}
