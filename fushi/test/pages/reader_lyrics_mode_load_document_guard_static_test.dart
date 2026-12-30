import '../helpers/dart_decl_ast.dart';
import 'package:test/test.dart';

import 'reader_fushi_page_source_corpus.dart';

void main() {
  test(
    'lyrics-mode onLoadStop verifies the loaded document before readying it',
    () {
      final String source = readReaderPageSource();
      // 2026-10-04 覆盖层架构：歌词有自己的 WebView（[_buildLyricsWebView]），它的
      // onLoadStop 只走歌词 finalize；正文 WebView 的 onLoadStop 不再有歌词分支。
      final DartSource reader = DartSource.files(readerFushiPageFiles());
      final String onLoadStop = reader.code(
        namedArgumentIn(reader.body('_buildLyricsWebView'), 'onLoadStop'),
      );

      expect(
        source,
        contains('Future<bool> _isLoadedLyricsDocument('),
        reason: '歌词模式 load stop 必须用 DOM/JS sentinel 判断当前文档是否真是歌词页。',
      );

      final int finalizeCall = onLoadStop.indexOf(
        '_finalizeLyricsDocumentIfReady(',
      );
      expect(finalizeCall, isNonNegative);

      final String finalize = reader.bodyCode('_finalizeLyricsDocumentIfReady');
      final int guardCall = finalize.indexOf('_isLoadedLyricsDocument(');
      final int completeCall = finalize.indexOf('_onLyricsDocumentReady(');
      expect(guardCall, isNonNegative);
      expect(completeCall, isNonNegative);
      expect(
        guardCall,
        lessThan(completeCall),
        reason: '旧 EPUB 正文页的 onLoadStop 可能在进入歌词模式后晚到，必须先过滤。',
      );

      final String guard = reader.bodyCode('_isLoadedLyricsDocument');
      expect(guard, contains('window.__lyricsSetCue'));
      expect(guard, contains("document.getElementById('lc')"));
      expect(guard, contains('window.__fushiLyricsLoadGeneration'));
      // 装载代次归 [ReaderLyricsController]：推进只经 beginDocumentLoad /
      // retireDocument，页面只比对（isCurrentLoad）。
      expect(source, contains('int _loadGeneration = 0;'));
      expect(source, contains('final int loadGeneration = ++_loadGeneration;'));
      expect(source, contains('_lyrics.beginDocumentLoad()'));
      expect(source, contains('loadGeneration: loadGeneration'));
      expect(source, contains('!_lyrics.isCurrentLoad(generation)'));
      expect(
        source,
        contains('_onLyricsDocumentReady(controller, generation: generation)'),
      );
      expect(source, contains('int? _documentLoadGeneration;'));
      expect(source, contains('_lyrics.beginDocumentRequest(loadGeneration);'));
      expect(source, contains(r"'generation': '$loadGeneration'"));
      expect(source, contains('_lyrics.isCurrentDocumentUrl(url)'));
      expect(
        source,
        contains('_lyrics.noteDocumentLoadFailed(request.url.toString());'),
      );
      expect(source, isNot(contains('bool _lyricsDocumentLoadInFlight')));
    },
  );
}
