import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/fushi_anki.dart';

/// 纯文本占位符写进的是 HTML 字段：标题、例句、字幕、选中文字来自网页时，里面的标签必须
/// 以文字显示，不能在 Anki 里执行。转义只在渲染器做一次。
void main() {
  const String img = '<img src=x onerror=alert(1)>';
  const String escapedImg = '&lt;img src=x onerror=alert(1)&gt;';

  String render(
    String template, {
    String sentence = '',
    int? offset,
    String? cueSentence,
    String? title,
    String? url,
    SubtitleTrackTexts? tracks,
    String matched = '',
    String selection = '',
    String furigana = '',
  }) => AnkiHandlebarRenderer.render(
    template,
    AnkiMiningPayload(
      expression: '言葉',
      matched: matched,
      popupSelectionText: selection,
    ),
    AnkiMiningContext(
      sentence: sentence,
      sentenceOffset: offset,
      cueSentence: cueSentence,
      documentTitle: title,
      sourceUrl: url,
      subtitleTracks: tracks,
      sentenceFurigana: furigana,
      sentenceReading: furigana,
    ),
  );

  test('标题里的标签以文字显示；百分号编码不解码；{source-link} 不二次转义', () {
    expect(render('{document-title}', title: img), escapedImg);
    const String encoded = '%3Cimg%20onerror%3Dalert(1)%3E';
    expect(render('{document-title}', title: encoded), encoded);
    expect(render('{document-title}', title: 'A & B < C'), 'A &amp; B &lt; C');
    expect(
      render('{source-link}', title: img, url: 'https://example.com/'),
      '<a href="https://example.com/">$escapedImg</a>',
    );
  });

  test('例句 / 整句 / 主副字幕 / 选中文字同样转义，加粗标签照旧', () {
    const String text = '$img言葉 & 他';
    const String html = '$escapedImg<b>言葉</b> &amp; 他';
    expect(render('{sentence}', sentence: text, matched: '言葉'), html);
    expect(
      render(
        '{sentence}',
        sentence: text,
        matched: '言葉',
        offset: text.indexOf('言葉'),
      ),
      html,
    );
    expect(render('{cue-sentence}', cueSentence: text, matched: '言葉'), html);
    const SubtitleTrackTexts tracks = SubtitleTrackTexts(
      primary: text,
      secondary: text,
    );
    expect(render('{primary-subtitle}', tracks: tracks, matched: '言葉'), html);
    expect(render('{secondary-subtitle}', tracks: tracks, matched: '言葉'), html);
    expect(render('{sentence}', sentence: img), escapedImg);
    expect(render('{popup-selection-text}', selection: img), escapedImg);
  });

  test('先定位再转义：查的词自己带 & / <，或恰好撞上实体名，都加粗在原处', () {
    expect(
      render('{sentence}', sentence: 'the R&B hit', matched: 'R&B'),
      'the <b>R&amp;B</b> hit',
    );
    expect(
      render('{sentence}', sentence: 'x & amp', matched: 'amp'),
      'x &amp; <b>amp</b>',
    );
    expect(
      render('{sentence}', sentence: '猫と猫', matched: '猫', offset: 2),
      '猫と<b>猫</b>',
    );
  });

  test('普通文本（含引号、换行）逐字不变；本来就是 HTML 的注音不转义', () {
    const String plain = '「走る」と"it\'s"\n次の行。';
    expect(render('{sentence}', sentence: plain), plain);
    expect(render('{document-title}', title: plain), plain);
    const String ruby = ' 本[ほん]&lt;x&gt;<br>次';
    expect(render('{sentence-furigana}', furigana: ruby), ruby);
    expect(render('{sentence-reading}', furigana: ruby), ruby);
  });
}
