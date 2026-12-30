@Tags(<String>['chrome'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_content_styles.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';

import '../helpers/reader_author_styles_pages.dart';

/// BUG-6927（反馈 faNr7qYulV / y638RgXk6b）：书给段落写死了字号 / 字体时，阅读设置落不到正文。
///
/// 拍板：书写死的字号按用户字号的倍率缩放（大小关系不变）；关掉「优先书籍样式」时字体换成
/// 用户选的、行高也按倍率缩放；默认仍是开。代码、公式、图形、注音、生僻字字体不换。
const String _bookCss =
    '@font-face{font-family:"BookEmbed";src:local("DejaVu Sans")}'
    '@font-face{font-family:"BookGaiji";src:local("DejaVu Sans")}'
    'body{font-size:16px;font-family:serif}'
    // 样例一：Kindle / Word 转出来的，字号行距全写死。
    '.px{font-size:12pt;line-height:20px;font-family:"Times New Roman",serif}'
    '.big{font-size:32px !important;line-height:1.2;font-family:"BookEmbed" !important}'
    '.short{font:italic 20px/1.5 "Georgia",serif}'
    // 样例二：calibre 转出来的，字号以 rem / 关键字写。
    '.rem{font-size:1rem}.medium{font-size:medium}'
    '.clamp{font-size:clamp(10px, 5px + 1em, 100px)}'
    // 相对正文的本来就跟着走，不许再乘一次。
    '.em{font-size:1.5em;line-height:normal}'
    '.gaiji{font-family:"BookGaiji"}'
    '.mono{font-family:Courier,monospace}'
    'code{font-family:"Courier New";font-size:14px;line-height:1.1}'
    'rt{font-family:"Rt Face"}'
    '@media screen{.media{font-size:20px}}';

String _chapter(String title) =>
    '<html><head><title>$title</title><style>$_bookCss</style></head><body>'
    '<p id="plain">text</p>'
    '<p id="px" class="px">text <span id="em" class="em">em</span></p>'
    '<h1 id="big" class="big">Title</h1>'
    '<p id="short" class="short">text</p>'
    '<p id="rem" class="rem">text</p><p id="medium" class="medium">text</p>'
    '<p id="clamp" class="clamp">text</p><p id="media" class="media">text</p>'
    '<p id="inline" style="font-size:20px !important;font-family:Arial;line-height:2">'
    'text<span id="gaiji" class="gaiji">𠮟</span></p>'
    '<p><code id="code">x</code><span id="mono" class="mono">mono</span>'
    '<ruby>漢<rt id="rt">かん</rt></ruby></p>'
    '<p><font id="font" size="2" face="Verdana">text</font></p>'
    '<svg width="90" height="20"><text id="svg" y="15" style="font-size:10px">t</text></svg>'
    '</body></html>';

/// 22 号（出厂值）时书原来的大小；k = 字号倍率。
Map<String, String> _sizes(double k) {
  String px(double v) {
    final String s = (v * k).toStringAsFixed(2);
    return '${s.replaceFirst(RegExp(r'\.?0+$'), '')}px';
  }

  return <String, String>{
    'plain': px(22),
    'px': px(16),
    'em': px(24),
    'big': px(32),
    'short': px(20),
    'rem': px(16),
    'medium': px(16),
    'media': px(20),
    'inline': px(20),
    'code': px(14),
    'font': px(13),
    // 图里的字随图缩放，不跟字号走。
    'svg': '10px',
  };
}

const String _userFont = '"My Font"';

Future<ReaderSettings> _settings(
  ReaderViewMode mode, {
  double fontSize = ReaderSettings.defaultFontSize,
  double lineHeight = ReaderSettings.defaultLineHeight,
  bool bookFirst = true,
}) async {
  final ReaderSettings settings = await authorStyleSettings(mode);
  await settings.setFontSize(fontSize);
  await settings.setLineHeight(lineHeight);
  await settings.setPrioritizeReaderStyles(bookFirst);
  return settings;
}

String _css(ReaderSettings settings) => ReaderContentStyles.css(
  settings: settings,
  fontFaces: '',
  fontFamily: _userFont,
);

void main() {
  test('字号按倍率缩放、关开关后字体行高跟用户走，全程可逆（三种阅读模式）', () async {
    final List<Map<String, Object?>> pages = <Map<String, Object?>>[];
    for (final ReaderViewMode mode in ReaderViewMode.values) {
      final String base = _css(await _settings(mode));
      const Map<String, String> bookFamilies = <String, String>{
        'px': '"Times New Roman", serif',
        'big': 'BookEmbed',
        'short': 'Georgia, serif',
        'inline': 'Arial',
        'gaiji': 'BookGaiji',
        'font': 'Verdana',
        'code': '"Courier New"',
        'mono': 'Courier, monospace',
        'rt': '"Rt Face"',
      };
      const Map<String, String> bookLines = <String, String>{
        'px': '20px',
        'big': '38.4px',
        'short': '30px',
        'inline': '40px',
        'em': 'normal',
      };
      final Map<String, Map<String, String>> untouched =
          <String, Map<String, String>>{
            'font-size': _sizes(1),
            'font-family': bookFamilies,
            'line-height': bookLines,
          };
      pages.add(
        authorStylePage(
          name: mode.storedName,
          mode: mode,
          chapters: <String>[_chapter('one')],
          css: base,
          steps: <Map<String, Object?>>[
            authorStyleStep('出厂值：与书原样一致', expect: untouched),
            authorStyleStep(
              '字号调到 33，开关仍开',
              css: _css(await _settings(mode, fontSize: 33, lineHeight: 3.3)),
              expect: <String, Map<String, String>>{
                'font-size': _sizes(1.5),
                'font-family': bookFamilies,
                // 写死的行距只跟着字号走，不然大字叠在一起。
                'line-height': const <String, String>{
                  'px': '30px',
                  'big': '57.6px',
                  'short': '45px',
                  'inline': '60px',
                },
              },
            ),
            authorStyleStep(
              '关掉「优先书籍样式」，行高两倍',
              css: _css(
                await _settings(mode, lineHeight: 3.3, bookFirst: false),
              ),
              expect: <String, Map<String, String>>{
                'font-size': _sizes(1),
                'font-family': const <String, String>{
                  'px': '"My Font", "Times New Roman", serif',
                  'big': '"My Font", BookEmbed',
                  'short': '"My Font", Georgia, serif',
                  'inline': '"My Font", Arial',
                  'font': '"My Font", Verdana',
                  // 生僻字、代码、注音各用各的字体。
                  'gaiji': 'BookGaiji',
                  'code': '"Courier New"',
                  'mono': 'Courier, monospace',
                  'rt': '"Rt Face"',
                },
                'line-height': const <String, String>{
                  'px': '40px',
                  'big': '76.8px',
                  'short': '60px',
                  'inline': '80px',
                  'code': '15.4px',
                },
              },
            ),
            authorStyleStep('换回出厂值：一样不差', css: base, expect: untouched),
          ],
        ),
      );
    }
    await expectAuthorStylePages(pages);
  }, timeout: const Timeout(Duration(seconds: 85)));

  test('无缝衔接：邻章与晋升后的章都按同一倍率，只乘一次', () async {
    String chapter(int i, int px) =>
        '<html><head><title>$i</title><style>html{font-size:10px}'
        '.c$i{font-size:${px}px}.r$i{font-size:2rem}</style></head>'
        '<body><p id="n$i" class="c$i">n$i</p><p id="r$i" class="r$i">r</p>'
        '${'<p>text</p>' * 60}</body></html>';
    final String at22 = _css(await _settings(ReaderViewMode.continuous));
    final String at33 = _css(
      await _settings(ReaderViewMode.continuous, fontSize: 33),
    );
    await expectAuthorStylePages(<Map<String, Object?>>[
      authorStylePage(
        name: 'seamless',
        mode: ReaderViewMode.continuous,
        chapters: <String>[chapter(0, 10), chapter(1, 20), chapter(2, 30)],
        css: at33,
        steps: <Map<String, Object?>>[
          authorStyleStep(
            '邻章挂上',
            mounted: 1,
            expect: const <String, Map<String, String>>{
              'font-size': <String, String>{
                'n0': '15px',
                'r0': '30px',
                '1:n1': '30px',
                '1:r1': '30px',
              },
            },
          ),
          authorStyleStep('晋升', promote: 1),
          authorStyleStep(
            '晋升后',
            mounted: 2,
            expect: const <String, Map<String, String>>{
              'font-size': <String, String>{
                '0:n0': '15px',
                '1:n1': '30px',
                '1:r1': '30px',
                '2:n2': '45px',
              },
            },
          ),
          authorStyleStep(
            '字号调回',
            css: at22,
            expect: const <String, Map<String, String>>{
              'font-size': <String, String>{
                '0:n0': '10px',
                '1:n1': '20px',
                '1:r1': '20px',
                '2:n2': '30px',
              },
            },
          ),
        ],
      ),
    ]);
  }, timeout: const Timeout(Duration(seconds: 85)));
}
