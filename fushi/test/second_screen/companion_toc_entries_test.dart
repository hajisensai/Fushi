import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/second_screen/companion/companion_library_app_data.dart';
import 'package:fushi/src/second_screen/companion/companion_library_service.dart';
import 'package:fushi_core/fushi_core.dart';

void main() {
  test('伴屏的章节表：卷下的章按显示顺序排进来', () {
    final List<CompanionEntrySource> entries =
        AppCompanionLibraryData.tocEntries(
          EpubBookRow(
            bookKey: 'k',
            uid: 'u',
            title: 'k',
            epubPath: 'k.epub',
            extractDir: StoredPath.external('/fake/k'),
            chapterCount: 3,
            chaptersJson:
                '[{"href":"0.xhtml"},{"href":"1.xhtml"},{"href":"2.xhtml"}]',
            tocJson:
                '[{"title":"第一卷","href":"0.xhtml","children":['
                '{"title":"第1章","href":"1.xhtml"},'
                '{"title":"第2章","href":"2.xhtml"}]}]',
            importedAt: 1,
            format: 'epub',
            completedStampAt: 0,
          ),
          1,
        );
    expect(
      entries.map((CompanionEntrySource e) => (e.title, e.finished, e.current)),
      <Object>[
        ('第一卷', true, false),
        ('第1章', false, true),
        ('第2章', false, false),
      ],
    );
  });
}
