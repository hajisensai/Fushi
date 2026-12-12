// BUG-5886：卡面上按文本改写卡片 HTML 的步骤（媒体引用改写、媒体清点、<style> 抽取）一律不碰
// <script> 块。以前媒体改写对整页跑正则：脚本里的 ` src="` 会被当成属性、引号内的值一路匹配到
// 下一个脚本的引号，两个脚本一起改成语法错误（预览里报「Failed to execute 'replaceChild' on
// 'Node': Unexpected string」，模板主脚本不执行，读音原样显示）。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_face.dart';
import 'package:fushi/src/srs/srs_card_media.dart';
import 'package:fushi_anki/fushi_anki_core.dart';

const String _prefix = 'https://srs.local/media/';

final RegExp _script = RegExp(r'<script\b[^>]*>([\s\S]*?)</script\s*>');

List<String> _scripts(String html) => <String>[
  for (final Match m in _script.allMatches(html)) m.group(1)!,
];

void main() {
  test('脚本里的 src= / url( / [sound:] 不改写，脚本外照常改写', () {
    const String html =
        '<img src="a.png">'
        '<script>var tile = \'<img src="\' + name + \'.png">\';</script>'
        '<div>[sound:b.mp3]</div>'
        '<script>var s = "[sound:c.mp3]"; el.style.background = "url(d.png)";'
        ' var t = \' src=\' + x;</script>'
        '<div style="background:url(e.png)"></div>';
    final String out = srsLocalizeCardHtml(html, urlPrefix: _prefix);
    expect(_scripts(out), _scripts(html), reason: '脚本原样');
    expect(out, contains('<img src="${_prefix}a.png">'));
    expect(out, contains('data-sound="b.mp3"'));
    // style 属性里的 url() 按属性引号转义（BUG-5949：直接塞双引号会把 style="…" 拆坏）。
    expect(out, contains('url(&quot;${_prefix}e.png&quot;)'));
    expect(out, isNot(contains('data-sound="c.mp3"')));
  });

  test('改写的正则不再跨过 </script> 把两个脚本一起改坏', () {
    // 第一个脚本里一个 ` src="`，引号要到第二个脚本里才闭合：以前整段被当成一个属性值。
    const String html =
        '<script>var a = \' src="\';</script><p>x</p>'
        '<script>var b = "y";</script>';
    expect(srsLocalizeCardHtml(html, urlPrefix: _prefix), html);
  });

  test('媒体清点不收脚本里的字样；<style> 抽取同样跳过脚本', () {
    const String html =
        '<img src="a.png"><script>var x = \' src="ghost.png"\'; '
        'var css = "<style>p{}</style>";</script><style>.c{}</style>';
    expect(srsCardReferencedMedia(html), <String>{'a.png'});
    final ({String body, List<String> styles}) r = srsExtractCardStyles(html);
    expect(r.styles, <String>['.c{}']);
    expect(_scripts(r.body), _scripts(html));
  });

  test('注释里写着字面 <script>：脚本边界按词法定位，后面的真实内容照常改写 / 清点', () {
    // 正则 `<script…</script>` 会从注释一路吞到真正的 `</script>`，中间的 <img> / [sound:] /
    // <style> 全被当成脚本跳过（BUG-5949 的导入模板文件头注释就是这样写的）。
    const String html =
        '<!-- usage: put <script> at the end -->'
        '<img src="a.png"><div>[sound:b.mp3]</div><style>.c{}</style>'
        '<script>var s = "[sound:c.mp3]"; var t = \' src="ghost.png"\';</script>';
    final String out = srsLocalizeCardHtml(html, urlPrefix: _prefix);
    expect(out, contains('<img src="${_prefix}a.png">'));
    expect(out, contains('data-sound="b.mp3"'));
    expect(out, isNot(contains('data-sound="c.mp3"')));
    // 真实脚本逐字不变（本文件的 _scripts 也是正则，同样会从注释切起，这里直接比原文）。
    expect(
      out,
      endsWith(
        '<script>var s = "[sound:c.mp3]"; var t = \' src="ghost.png"\';</script>',
      ),
    );
    expect(srsCardReferencedMedia(html), <String>{'a.png', 'b.mp3'});
    expect(srsExtractCardStyles(html).styles, <String>['.c{}']);
  });

  test('Fushi 卡片模板渲染后经卡面准备，脚本逐字不变', () {
    final Map<String, String> fields = <String, String>{
      for (final String f in FushiCardNoteType.fields) f: '',
      'Term': '平日',
      'TermReading': 'へいじつ',
      'Media': '<img src="pic.png">',
      'TermAudio': '[sound:w.mp3]',
    };
    final AnkiRenderedCard card = renderAnkiCard(
      questionTemplate: kFushiCardFrontTemplate,
      answerTemplate: kFushiCardBackTemplate,
      noteFields: fields,
      cardOrd: 0,
      isCloze: false,
    );
    for (final String side in <String>[card.question, card.answer]) {
      final String body = srsPrepareCardBody(side, _prefix).body;
      expect(_scripts(body), _scripts(side));
    }
    expect(
      srsPrepareCardBody(card.answer, _prefix).body,
      contains('${_prefix}pic.png'),
    );
  });
}
