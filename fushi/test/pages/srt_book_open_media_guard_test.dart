import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart';
import 'reader_history_source_corpus.dart';

/// BUG-456 source guard: SRT/audiobook shelf entries must enter the reader via
/// AppModel.openMedia, just like normal EPUB entries. That call registers
/// ReaderFushiSource as currentMediaSource; a direct Navigator.push leaves it
/// null, so lookup sentence writes and favorite/mining sentence reads become
/// silent no-ops.
void main() {
  final DartSource history = DartSource.files(readerHistoryFiles());
  test('SRT book opens through AppModel.openMedia, not direct reader push', () {
    final String openSrtBook = history.bodyCode('_openSrtBook');

    expect(openSrtBook, contains('await appModel.openMedia('));
    expect(openSrtBook, contains('ref: ref'));
    // BUG-4345：源按卡上由配对书 format 派生的 mediaSourceIdentifier 取（PDF 配对
    // 行走 PDF 阅读器），不再写死 ReaderFushiSource。
    expect(
      openSrtBook,
      contains('final MediaItem item = _srtBookMediaItem(book);'),
    );
    expect(
      openSrtBook,
      contains('mediaSource: item.getMediaSource(appModel: appModel)'),
    );
    expect(openSrtBook, contains('item: item'));
    expect(
      openSrtBook,
      isNot(contains('mediaSource: ReaderFushiSource.instance')),
    );

    expect(
      openSrtBook,
      isNot(contains('Navigator.push')),
      reason:
          'Direct pushes bypass AppModel.openMedia and leave '
          'currentMediaSource null for SRT books.',
    );
    expect(openSrtBook, isNot(contains('ReaderFushiPage(')));
    expect(openSrtBook, isNot(contains('FushiAppUiScaleNeutralizer(')));
  });

  test('SRT shelf tap still delegates to the SRT open method', () {
    final String srtCard = history.bodyCode('_buildSrtCard');

    // #3515 起点卡先经 _activateSrtCard：刮削过的进元数据详情页，没刮削的仍
    // 直接落到 _openSrtBook（走 AppModel.openMedia）。
    expect(srtCard, contains('onTap: () => _activateSrtCard(book)'));
    final String activate = history.bodyCode('_activateSrtCard');
    expect(activate, contains('await _openSrtBook(book);'));
  });
}
