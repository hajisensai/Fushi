import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/source_guard.dart';

void main() {
  test('PDF 新建和覆写先锁定当前页与选区，再交接到后台渲染和写卡', () {
    final DartSource page = DartSource.library(
      'lib/src/pages/implementations/reader_pdf_page.dart',
    );
    String body(String method) =>
        compactCode(page.bodyCode(method, owner: '_ReaderPdfPageState'));
    final String render = body('_renderCurrentPagePng');
    final int pageRead = render.indexOf('pages[_currentPageIndex]');
    expect(pageRead, isNonNegative);
    expect(render.indexOf('await'), greaterThan(pageRead));
    final String mine = body('_mineFromPopup');
    final int accepted = mine.indexOf('PopupMineTask.accept();');
    expect(accepted, greaterThan(0));
    final String before = mine.substring(0, accepted);
    final String after = mine.substring(accepted);
    expect(before, contains('_renderCurrentPagePng()'));
    expect(before, contains('jsonEncode(fields)'));
    expect(before, isNot(contains('await')));
    expect(after, isNot(contains('_lastSentence')));
    expect(after, isNot(contains('_bookRow')));
    final int media = after.indexOf('awaitPopupMineTask.mediaReady()');
    expect(media, isNonNegative);
    expect(after.indexOf('awaitrepo.updateMinedNote('), greaterThan(media));
    expect(after.indexOf('awaitrepo.mineEntry('), greaterThan(media));
    expect(after, contains('awaittempDir.delete(recursive:true)'));
  });
}
