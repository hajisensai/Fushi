// 卡面 HTML 的按语境改写（BUG-5949）：注释 / 原始文本元素 / 带引号属性各按 HTML 词法认，
// 脚本内容一字不动；以及卡面媒体改写、样式抽取在这套词法上的行为，外壳页挂在媒体前缀上。
import 'dart:convert';

import 'package:flutter_inappwebview/flutter_inappwebview.dart'
    show WebResourceResponse;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_face.dart';
import 'package:fushi/src/srs/srs_card_media.dart';
import 'package:fushi/src/srs/srs_html_scan.dart';
import 'package:fushi/src/srs/srs_card_origin.dart';

const String _prefix = 'https://srs.local/media/';

/// 合成的「导入模板」：复现真实牌组里同时出现的几处陷阱（不含任何第三方模板原文）。
/// - 文件头注释里写着字面的 `<script>`；
/// - 脚本里有名字以 Url 结尾的函数、CSS 样的字符串、拼 HTML 的 src 字符串；
/// - 静态 img 在注释与脚本之间（以前「跳过 script」的正则会把它当脚本吞掉）。
const String _template = '''
<!-- STRUCTURE
  PART C  #card   built by the script
  PART E  <script>  card builder
-->
<div id="root"><img src="_mascot.webp" alt=""></div>
<script>
function glyphUrl(c, i) { return BASE[i] + c.charCodeAt(0) + '.svg'; }
var bg = 'url(_bg.png)';
function mascotImg(kind) { return '<img class="mascot" data-ksrc="_m_' + kind + '.webp">'; }
var html = '<img src="_inline.png">';
loadGlyph(glyphUrl(c, 0));
</script>
''';

/// The body of the fixture's script element: the text after the last literal
/// `<script>` (the header comment also spells one) up to its `</script>`.
String _scriptOf(String html) {
  final List<String> afterOpen = html.split('<script>');
  expect(afterOpen, hasLength(3), reason: 'comment <script> + the element');
  return afterOpen.last.split('</script>').first;
}

void main() {
  group('srsRewriteHtml 词法', () {
    test('没有回调 / 没有 < 时原样返回同一个字符串', () {
      const String html = '<div a="1">x</div><script>if (a < b) {}</script>';
      expect(identical(srsRewriteHtml(html), html), isTrue);
      expect(srsRewriteHtml('plain text'), 'plain text');
    });

    test('注释里的字面 <script> 不开原始文本：后面的标签照常解析', () {
      final List<String> seen = <String>[];
      srsRewriteHtml(
        _template,
        attribute: (String tag, String attr, String raw, String quote) {
          seen.add('$tag.$attr=$raw');
          return null;
        },
      );
      expect(seen, contains('img.src=_mascot.webp'));
      // 脚本里字符串拼出来的 <img src> 不是标签。
      expect(seen, isNot(contains('img.src=_inline.png')));
    });

    test('原始文本元素只交内容；大小写不敏感的结束标签；未闭合到结尾', () {
      final List<String> contents = <String>[];
      srsRewriteHtml(
        '<SCRIPT type="x">a</b></Script >tail<style>.c{}</style><textarea><p></textarea>'
        '<script>unterminated <div>',
        rawText: (String tag, String content) {
          contents.add('$tag:$content');
          return null;
        },
      );
      expect(contents, <String>[
        'script:a</b>',
        'style:.c{}',
        'textarea:<p>',
        'script:unterminated <div>',
      ]);
    });

    test('空注释 <!--> / <!---> 与未闭合注释', () {
      final List<String> seen = <String>[];
      srsRewriteHtml(
        '<!--><img src="a.png"><!---><img src="b.png"><!-- <img src="c.png">',
        attribute: (String tag, String attr, String raw, String quote) {
          seen.add(raw);
          return null;
        },
      );
      expect(seen, <String>['a.png', 'b.png']);
    });

    test('属性：带引号 / 不带引号 / 无值；引号里的 > 不结束标签', () {
      final List<String> seen = <String>[];
      final String out = srsRewriteHtml(
        '<img alt="a > b" hidden src=x.png data-x=\'1\'>',
        attribute: (String tag, String attr, String raw, String quote) {
          seen.add('$attr|$raw|$quote');
          return attr == 'src' ? 'Y' : null;
        },
      );
      expect(seen, <String>['alt|a > b|"', 'src|x.png|', "data-x|1|'"]);
      // 原来不带引号的值改写后补上双引号。
      expect(out, '<img alt="a > b" hidden src="Y" data-x=\'1\'>');
    });

    test('下标按原文：转小写会变长的字符（İ）不打乱后面的改写位置', () {
      final String out = srsRewriteHtml(
        '<p>İİİ</p><script>x</script><img src="a.png">',
        attribute: (String tag, String attr, String raw, String quote) =>
            attr == 'src' ? 'b.png' : null,
      );
      expect(out, '<p>İİİ</p><script>x</script><img src="b.png">');
    });

    test('整元素回调可以删掉 <style>；内容回调与属性回调同一元素都生效', () {
      final String out = srsRewriteHtml(
        '<style id="k" data-u="1">.a{}</style><style>.b{}</style>',
        attribute: (String tag, String attr, String raw, String quote) =>
            attr == 'data-u' ? '2' : null,
        rawText: (String tag, String content) => content.toUpperCase(),
        rawElement: (String tag, String open, String content, bool closed) =>
            open == '<style>' ? '' : null,
      );
      expect(out, '<style id="k" data-u="2">.A{}</style>');
    });
  });

  group('卡面媒体改写（BUG-5949）', () {
    test('脚本内容一字不动：glyphUrl( 不被当成 CSS url()，拼 HTML 的字符串不改', () {
      final String out = srsLocalizeCardHtml(_template, urlPrefix: _prefix);
      expect(_scriptOf(out), _scriptOf(_template));
      expect(out, contains('<img src="${_prefix}_mascot.webp"'));
    });

    test('注释与文字里的 src= / url( 不改', () {
      const String html =
          '<!-- <audio src="file.mp3"> --><p>write url(x.png) or src="y.png"</p>';
      expect(srsLocalizeCardHtml(html, urlPrefix: _prefix), html);
    });

    test('style 属性里的 url()：按属性引号转义，属性不被拆坏', () {
      final String out = srsLocalizeCardHtml(
        '<div style="background:url(_bg.png)"></div>'
        "<div style='background:url(\"_q.png\")'></div>"
        '<div style="background:url(&quot;_e.png&quot;)"></div>',
        urlPrefix: _prefix,
      );
      expect(
        out,
        contains('style="background:url(&quot;${_prefix}_bg.png&quot;)"'),
      );
      expect(out, contains("style='background:url(\"${_prefix}_q.png\")'"));
      expect(
        out,
        contains('style="background:url(&quot;${_prefix}_e.png&quot;)"'),
      );
    });

    test('<style> 里的 url() 改写，标识符后紧跟的 xUrl( 不算', () {
      final String out = srsLocalizeCardHtml(
        '<style>.a{background:url(_s.png)} .b{--toUrl(x)}</style>',
        urlPrefix: _prefix,
      );
      expect(out, contains('url("${_prefix}_s.png")'));
      expect(out, contains('--toUrl(x)'));
    });

    test('笔记类型 CSS：word boundary，字体 url() 照改', () {
      final String css = srsLocalizeCardCss(
        '@font-face{src:url("_Inter.ttf")} .x{background:glyphUrl(c, i)}',
        urlPrefix: _prefix,
      );
      expect(css, contains('src:url("${_prefix}_Inter.ttf")'));
      expect(css, contains('glyphUrl(c, i)'));
    });

    test("单引号属性里的文件名带 ' 也编码，不提前结束属性", () {
      final String out = srsLocalizeCardHtml(
        "<img src='it&#39;s.png'>",
        urlPrefix: _prefix,
      );
      expect(out, "<img src='${_prefix}it%27s.png'>");
    });

    test('<script src> 标签本身的属性照改（外部脚本文件在媒体库里）', () {
      final String out = srsLocalizeCardHtml(
        '<script src="_lib.js"></script>',
        urlPrefix: _prefix,
      );
      expect(out, '<script src="${_prefix}_lib.js"></script>');
    });

    test('拦截器：不是合法百分号编码的路径按原文当文件名', () {
      expect(
        srsMediaNameFromUrl(Uri.parse('${_prefix}_100%25.png')),
        '_100%.png',
      );
    });
  });

  group('样式抽取（BUG-5949）', () {
    test('注释里的字面 <script> 不让后面的 <style> 被当成脚本留在正文', () {
      final ({String body, List<String> styles}) out = srsExtractCardStyles(
        '<!-- PART E <script> --><style>.a{color:red}</style>'
        '<script>var s = "<style>.b{}</style>";</script>',
      );
      expect(out.styles, <String>['.a{color:red}']);
      expect(
        out.body,
        contains('<script>var s = "<style>.b{}</style>";</script>'),
      );
      expect(out.body, isNot(contains('.a{color:red}')));
    });

    test('带 media 等属性的 <style> 留在正文', () {
      final ({String body, List<String> styles}) out = srsExtractCardStyles(
        '<style media="print">.p{}</style><style type="text/css">.t{}</style>',
      );
      expect(out.styles, <String>['.t{}']);
      expect(out.body, '<style media="print">.p{}</style>');
    });
  });

  group('外壳挂在媒体前缀上（BUG-5950）', () {
    test('外壳地址就是媒体前缀：相对名、#锚点与 url(#id) 都按媒体目录解析', () {
      for (final SrsCardOrigin origin in <SrsCardOrigin>[
        SrsCardOrigin.interceptHttps,
        SrsCardOrigin.customScheme,
        SrsCardOrigin.loopback(port: 41234, token: 'a1b2'),
      ]) {
        expect(origin.shellUrl, origin.mediaPrefix);
        expect(origin.isShellUrl(Uri.parse(origin.shellUrl)), isTrue);
      }
      final Uri shell = Uri.parse(_prefix);
      // 卡片脚本运行时拼的相对名落在媒体域上。
      expect(
        shell.resolve('_m_kanji.webp').toString(),
        '${_prefix}_m_kanji.webp',
      );
      // fragment 引用只改 fragment，仍是外壳这一份文档。
      final Uri jump = shell.resolve('#target');
      expect(jump.removeFragment(), shell);
      expect(srsIsCardShellUrl(jump), isTrue);
    });

    test('只有前缀本身算外壳：媒体文件、带查询、别的域 / scheme 都不算', () {
      bool shell(String url) => srsIsCardShellUrl(Uri.parse(url));
      expect(shell('https://srs.local/media/'), isTrue);
      expect(shell('fushi-srs://srs.local/media/#x'), isTrue);
      expect(shell('https://srs.local/media/a.png'), isFalse);
      expect(shell('https://srs.local/media/?q=1'), isFalse);
      expect(shell('https://srs.local/media'), isFalse);
      expect(shell('https://srs.local/'), isFalse);
      expect(shell('https://fushi.local/media/'), isFalse);
      expect(shell('http://srs.local/media/'), isFalse);
      // 外壳地址本身不是媒体名。
      expect(srsMediaNameFromUrl(Uri.parse(_prefix)), isNull);
    });

    test('外壳不带 <base>，按 HTML 原样供给、不缓存', () async {
      final String html = srsCardShellHtml(themeCss: '', classes: '');
      expect(html, isNot(contains('<base')));
      final WebResourceResponse r = await srsCardShellResponse(html);
      expect(r.statusCode, 200);
      expect(r.contentType, 'text/html');
      expect(r.contentEncoding, 'utf-8');
      expect(r.headers?['Cache-Control'], 'no-store');
      expect(utf8.decode(r.data!), html);
    });

    test('链接脚本不再接管 #锚点（同文档跳转由浏览器自己做）', () {
      expect(kSrsCardLinkScript, isNot(contains('location.hash')));
    });
  });
}
