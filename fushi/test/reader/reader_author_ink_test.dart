@Tags(<String>['chrome'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_content_styles.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';

import '../helpers/reader_author_styles_pages.dart';

/// BUG-6926（反馈 -qaLcrCGA8）：深色主题下，书里写死的黑字看不见。
///
/// 主题字色只写在 html / body 上靠继承下放，元素自己的 `color` 照样生效。拍板：只换与背景反差
/// 太小的字色，其余作者颜色保留；链接、高亮、查词色不动。
const String _black = 'rgb(0, 0, 0)';
const String _lightInk = 'rgba(0, 0, 0, 0.87)';
const String _darkInk = 'rgba(255, 255, 255, 0.6)';
const String _red = 'rgb(230, 0, 0)';
const String _gray = 'rgb(170, 170, 170)';
const String _link = 'rgb(138, 180, 248)';

const String _bookCss =
    'body{color:#111}'
    '.black{color:#000}'
    '.navy{color:#000080 !important}'
    '.red{color:#e60000}'
    '.gray{color:#aaa}'
    '.card{background:#eee;color:#000}'
    '.plate{background-color:#eee}'
    '.photo{background-image:url(x.png);color:#000}'
    'a{color:#000}'
    '@media screen{.media{color:#000}}'
    '@supports (color:#000){.supports{color:#222}}';

String _chapter(String title) =>
    '<html><head><title>$title</title><style>$_bookCss</style></head><body>'
    '<p id="plain">素</p>'
    '<p id="black" class="black">黒<span id="red" class="red">赤</span>'
    '<ruby id="ruby">漢<rt id="rt">かん</rt></ruby></p>'
    '<p id="navy" class="navy">紺</p>'
    '<p id="gray" class="gray">灰</p>'
    '<p id="card" class="card">札</p>'
    '<p id="plate" class="plate">板</p>'
    '<p id="photo" class="photo">写</p>'
    '<p><a id="link" href="#x">鎖<span id="inlink" style="color:#000 !important">輪</span></a></p>'
    '<p id="inline" style="color:#000 !important">内</p>'
    '<p><font id="font" color="#000000">字</font></p>'
    '<p id="media" class="media">媒</p><p id="supports" class="supports">支</p>'
    '<p><mark id="mark">印</mark></p>'
    '</body></html>';

/// 换掉的只有看不清的；[ink] = 主题正文色。
Map<String, String> _dark(String ink, String paper, String link) =>
    <String, String>{
      'plain': ink,
      'black': ink,
      'navy': ink,
      'inline': ink,
      'font': ink,
      'media': ink,
      'supports': ink,
      'ruby': ink,
      'rt': ink,
      'red': _red,
      'gray': _gray,
      // 书自带浅底黑字不动；主题浅字压在书自带的浅底上换成纸色。
      'card': _black,
      'plate': paper,
      // 有背景图：底下什么颜色不知道，不动。
      'photo': _black,
      'link': link,
      'inlink': link,
      'mark': _black,
    };

const Map<String, String> _light = <String, String>{
  'plain': _lightInk,
  'black': _black,
  'navy': 'rgb(0, 0, 128)',
  'inline': _black,
  'font': _black,
  'media': _black,
  'supports': 'rgb(34, 34, 34)',
  'red': _red,
  // 作者在白纸上就排得淡的字不是主题造成的，照旧。
  'gray': _gray,
  'card': _black,
  'plate': _lightInk,
  'inlink': _black,
};

/// 内外层各写一遍同样的黑色（div 套 p、p 套 span、`<font color>`、内联……）：颜色相等但不是继承，
/// 外层换了色它不会跟着变，得自己归组。`mild` / `weak` 那几处写的是 inherit 与低特异性的 rt 定色。
String _repeatedInkChapter(String title, {String filler = ''}) =>
    '<html><head><title>$title</title><style>'
    '.a,.b,.d,td,li,rb.x,rt.x{color:#000}'
    '.mild{color:inherit}'
    '.weak{color:#000}.weak rb{color:inherit}rt{color:#000}'
    '.half{background:rgba(0,0,0,.05)}.white{background:#fff}'
    '</style></head><body>'
    '<div class="d"><p id="divp" class="a">段</p></div>'
    '<p id="outer" class="a">外<span id="span" class="b">内<b id="deep" class="b">深</b></span>'
    '<span id="mild" class="mild">継<b id="mildin" class="b">中</b></span></p>'
    '<p class="a">外<font id="font" color="#000000">字</font>'
    '<span id="inline" style="color:#000">内</span>'
    '<span id="strong" style="color:#000 !important">強</span></p>'
    '<p style="color:#000 !important">外<span id="instrong" class="b">内</span></p>'
    '<table><tr><td id="td">格<p id="tdp" class="a">段</p></td></tr></table>'
    '<ul><li id="li">項<span id="lispan" class="b">目</span></li></ul>'
    '<p class="a"><ruby><rb id="rb" class="x">漢</rb><rt id="rt" class="x">かん</rt></ruby></p>'
    '<p class="weak"><ruby id="weakruby"><rb id="weakrb">漢</rb><rt id="weakrt">かん</rt></ruby></p>'
    '<p class="a">外<span id="half" class="half">半<span id="halfin" class="b">内</span></span></p>'
    '<p id="white" class="a white">白<span id="whitein" class="b">内</span></p>'
    '$filler</body></html>';

/// [_repeatedInkChapter] 的期望：[ink] 正文色，[note] 作者只用低特异性规则定色的注音，
/// [host] 邻章前缀。
Map<String, String> _repeatedInk(String ink, String note, {String host = ''}) =>
    <String, String>{
      for (final String id in <String>[
        'divp',
        'outer',
        'span',
        'deep',
        'mild',
        'mildin',
        'font',
        'inline',
        'strong',
        'instrong',
        'td',
        'tdp',
        'li',
        'lispan',
        'rb',
        'rt',
        'weakrb',
        'half',
        'halfin',
      ])
        '$host$id': ink,
      '${host}weakrt': note,
      '${host}white': _black,
      '${host}whitein': _black,
    };

const String _rubyInk = 'rgb(180, 180, 180)';
const String _white = 'rgb(255, 255, 255)';

/// [_repeatedInkChapter] 逐个切换的主题。
({String dark, String ruby, String eink, String light}) _repeatedInkThemes(
  ReaderSettings settings,
) {
  String css(String bg, String fg, {String? rubyColor, bool eink = false}) =>
      ReaderContentStyles.css(
        settings: settings,
        themeOverride: 'system-theme',
        customBg: bg,
        customFg: fg,
        linkColor: _link,
        rubyColor: rubyColor,
        einkMode: eink,
        einkDark: eink,
        selectionTextColor: '#ff0000',
      );
  return (
    dark: css('#0a0a0a', _darkInk),
    ruby: css('#0a0a0a', _darkInk, rubyColor: _rubyInk),
    eink: css('#ffffff', _black, rubyColor: _rubyInk, eink: true),
    light: css('#ffffff', _lightInk),
  );
}

void main() {
  test('深色主题只换看不清的作者字色，换主题可逆（三种阅读模式）', () async {
    final List<Map<String, Object?>> pages = <Map<String, Object?>>[];
    for (final ReaderViewMode mode in ReaderViewMode.values) {
      final ReaderSettings settings = await authorStyleSettings(mode);
      String css(
        String bg,
        String fg, {
        bool eink = false,
        bool dark = false,
        String? cueText,
      }) => ReaderContentStyles.css(
        settings: settings,
        themeOverride: 'system-theme',
        customBg: bg,
        customFg: fg,
        linkColor: _link,
        einkMode: eink,
        einkDark: dark,
        sentenceAudioTextColor: cueText,
      );
      final String dark = css('#0a0a0a', _darkInk);
      final String light = css('#ffffff', _lightInk);
      final Map<String, String> darkInk = _dark(
        _darkInk,
        'rgb(10, 10, 10)',
        _link,
      );
      pages.add(
        authorStylePage(
          name: mode.storedName,
          mode: mode,
          chapters: <String>[_chapter('一')],
          css: dark,
          steps: <Map<String, Object?>>[
            authorStyleStep(
              '深色',
              expect: <String, Map<String, String>>{'color': darkInk},
            ),
            authorStyleStep(
              '换浅色：全部还原',
              css: light,
              expect: const <String, Map<String, String>>{'color': _light},
            ),
            authorStyleStep(
              '自定义深棕纸',
              css: css('#3b2a1a', '#f0e0c0'),
              expect: <String, Map<String, String>>{
                'color': <String, String>{
                  'plain': 'rgb(240, 224, 192)',
                  'black': 'rgb(240, 224, 192)',
                  'gray': _gray,
                  'card': _black,
                },
              },
            ),
            authorStyleStep(
              '墨水屏深色',
              css: css('#ffffff', _lightInk, eink: true, dark: true),
              expect: <String, Map<String, String>>{
                'color': _dark(
                  'rgb(255, 255, 255)',
                  _black,
                  'rgb(255, 255, 255)',
                ),
              },
            ),
            authorStyleStep(
              '换回深色：与第一次一样',
              css: dark,
              expect: <String, Map<String, String>>{'color': darkInk},
            ),
          ],
        ),
      );
    }
    await expectAuthorStylePages(pages);
  }, timeout: const Timeout(Duration(seconds: 85)));

  // 注音有没有自己的颜色看主题（自定义主题有，预设纸色与墨水屏没有），而分组只在装章时做一次：
  // 不论开章时是哪种主题，来回切之后都要对。
  test('注音：带 rb / span 基字、作者给注音定色，有无注音色都看得清', () async {
    const String book =
        'p{color:#000}'
        '.own rt{color:#222}'
        'rt.strong{color:#333}'
        '.card{background:#eee}'
        '.photo{background-image:url(x.png)}';
    const String weakBook = 'p{color:#000}rt{color:#200}';
    const String body =
        '<p id="p"><ruby id="rbr"><rb id="rb">漢</rb><rt id="rbrt">かん</rt></ruby>'
        '<ruby><span id="sb">字</span><rt id="sbrt"><span id="sbin">じ</span></rt></ruby>'
        '<ruby>裸<rt id="bare">はだか</rt></ruby></p>'
        '<p class="own"><ruby><rb>自</rb><rt id="own">じ</rt></ruby></p>'
        '<p><ruby><rb>強</rb><rt id="strong" class="strong">つよ</rt></ruby></p>'
        '<p>地<span id="card" class="card">札<ruby><rb id="cardrb">札</rb>'
        '<rt id="cardrt">ふだ</rt></ruby></span></p>'
        '<p>地<span id="photo" class="photo">写</span></p>'
        '<div id="wrap" style="color:#000"><p id="inwrap" style="color:inherit">'
        '<ruby><rb>包</rb><rt id="wraprt">つつ</rt></ruby></p></div>';
    String chapter(String css) =>
        '<html><head><title>注</title><style>$css</style></head>'
        '<body>$body</body></html>';
    const String ruby = 'rgb(180, 180, 180)';
    const String lightRuby = 'rgb(90, 90, 90)';
    const String white = 'rgb(255, 255, 255)';
    // 基字与注音的期望：[ink] 正文，[note] 归阅读器定色的注音，[strong] 作者自己定色的注音。
    Map<String, String> inks(
      String ink,
      String note, {
      required String strong,
      required String cardNote,
    }) => <String, String>{
      'p': ink,
      'rb': ink,
      'sb': ink,
      'inwrap': ink,
      'rbrt': note,
      'sbrt': note,
      'sbin': note,
      'bare': note,
      'wraprt': note,
      'own': strong,
      'strong': strong,
      // 作者的浅底黑字、背景图上的字不跟着外层一起变。
      'card': _black,
      'cardrb': _black,
      'cardrt': cardNote,
      'photo': _black,
    };
    final List<Map<String, Object?>> pages = <Map<String, Object?>>[];
    for (final ReaderViewMode mode in ReaderViewMode.values) {
      final ReaderSettings settings = await authorStyleSettings(mode);
      String css(
        String bg,
        String fg, {
        String? rubyColor,
        bool eink = false,
      }) => ReaderContentStyles.css(
        settings: settings,
        themeOverride: 'system-theme',
        customBg: bg,
        customFg: fg,
        linkColor: _link,
        rubyColor: rubyColor,
        einkMode: eink,
        einkDark: eink,
        selectionTextColor: '#ff0000',
      );
      final String preset = css('#0a0a0a', _darkInk);
      final String custom = css('#0a0a0a', _darkInk, rubyColor: ruby);
      final String light = css('#ffffff', _black, rubyColor: lightRuby);
      Map<String, Object?> presetStep(String name, {String? css}) =>
          authorStyleStep(
            name,
            css: css,
            expect: <String, Map<String, String>>{
              'color': inks(
                _darkInk,
                _darkInk,
                strong: _darkInk,
                cardNote: _black,
              ),
            },
          );
      // 浅灰注音落在作者的浅底上看不清，换成那块底上作者自己的字色。
      Map<String, Object?> customStep(String name, {String? css}) =>
          authorStyleStep(
            name,
            css: css,
            expect: <String, Map<String, String>>{
              'color': inks(_darkInk, ruby, strong: _darkInk, cardNote: _black),
            },
          );
      for (final bool startsCustom in <bool>[false, true]) {
        pages.add(
          authorStylePage(
            name: '${mode.storedName} 开章${startsCustom ? '有' : '没有'}注音色',
            mode: mode,
            chapters: <String>[chapter(book)],
            css: startsCustom ? custom : preset,
            steps: <Map<String, Object?>>[
              startsCustom ? customStep('开章') : presetStep('开章'),
              startsCustom
                  ? presetStep('切到没有注音色', css: preset)
                  : customStep('切到有注音色', css: custom),
              authorStyleStep(
                '墨水屏深色',
                css: css('#ffffff', _black, rubyColor: ruby, eink: true),
                expect: <String, Map<String, String>>{
                  'color': inks(white, white, strong: white, cardNote: _black),
                },
              ),
              authorStyleStep(
                '浅色主题',
                css: light,
                expect: <String, Map<String, String>>{
                  'color': <String, String>{
                    ...inks(
                      _black,
                      lightRuby,
                      strong: 'rgb(34, 34, 34)',
                      cardNote: lightRuby,
                    ),
                    'strong': 'rgb(51, 51, 51)',
                  },
                },
              ),
              presetStep('换回没有注音色', css: preset),
              // 查词点亮带 <rb> 的 ruby：基字用查词字色，注音留在正文色。
              authorStyleStep(
                '查词高亮',
                classes: const <String, String>{
                  'rbr': 'fushi-selection-ruby-active',
                },
                expect: const <String, Map<String, String>>{
                  'color': <String, String>{
                    'rb': 'rgb(255, 0, 0)',
                    'rbrt': _darkInk,
                  },
                },
              ),
            ],
          ),
        );
      }
      // 书用低特异性的 rt{color} 给注音定色：有注音色时阅读器的规则压过它，没有时它生效。
      pages.add(
        authorStylePage(
          name: '${mode.storedName} 书自己给 rt 定色',
          mode: mode,
          chapters: <String>[chapter(weakBook)],
          css: custom,
          steps: <Map<String, Object?>>[
            authorStyleStep(
              '开章有注音色',
              expect: const <String, Map<String, String>>{
                'color': <String, String>{'rbrt': ruby, 'sbin': ruby},
              },
            ),
            authorStyleStep(
              '没有注音色',
              css: preset,
              expect: const <String, Map<String, String>>{
                'color': <String, String>{'rbrt': _darkInk, 'sbin': _darkInk},
              },
            ),
            authorStyleStep(
              '浅色、没有注音色：还原成作者的',
              css: css('#ffffff', _black),
              expect: const <String, Map<String, String>>{
                'color': <String, String>{
                  'rbrt': 'rgb(34, 0, 0)',
                  'sbin': 'rgb(34, 0, 0)',
                },
              },
            ),
          ],
        ),
      );
    }
    await expectAuthorStylePages(pages);
  }, timeout: const Timeout(Duration(seconds: 85)));

  test('无缝衔接的邻章同样处理，晋升前后都对', () async {
    final ReaderSettings settings = await authorStyleSettings(
      ReaderViewMode.continuous,
    );
    String css(String bg, String fg) => ReaderContentStyles.css(
      settings: settings,
      themeOverride: 'system-theme',
      customBg: bg,
      customFg: fg,
      linkColor: _link,
    );
    // 每章有自己的样式表：晋升时 head 里的样式表跟着换。
    String chapter(int i, String color) =>
        '<html><head><title>$i</title><style>.c$i{color:$color}</style></head>'
        '<body><p id="n$i" class="c$i">章$i<ruby><rb>音</rb><rt id="r$i">おと</rt></ruby></p><p id="p$i">素</p>'
        '${'<p>本文</p>' * 60}</body></html>';
    final String dark = css('#0a0a0a', _darkInk);
    await expectAuthorStylePages(<Map<String, Object?>>[
      authorStylePage(
        name: 'seamless',
        mode: ReaderViewMode.continuous,
        chapters: <String>[
          chapter(0, '#000'),
          chapter(1, '#100000'),
          chapter(2, '#001000'),
        ],
        css: dark,
        steps: <Map<String, Object?>>[
          authorStyleStep(
            '邻章挂上',
            mounted: 1,
            expect: const <String, Map<String, String>>{
              'color': <String, String>{
                'n0': _darkInk,
                'r0': _darkInk,
                '1:n1': _darkInk,
                '1:r1': _darkInk,
                '1:p1': _darkInk,
              },
            },
          ),
          authorStyleStep(
            '换浅色',
            css: css('#ffffff', _lightInk),
            expect: const <String, Map<String, String>>{
              'color': <String, String>{
                'n0': _black,
                '1:n1': 'rgb(16, 0, 0)',
                '1:p1': _lightInk,
              },
            },
          ),
          authorStyleStep('换回深色再晋升', css: dark, promote: 1),
          authorStyleStep(
            '晋升后',
            mounted: 2,
            expect: const <String, Map<String, String>>{
              'color': <String, String>{
                '0:n0': _darkInk,
                '1:n1': _darkInk,
                '1:r1': _darkInk,
                '2:n2': _darkInk,
                '2:r2': _darkInk,
              },
            },
          ),
          authorStyleStep(
            '晋升后换浅色',
            css: css('#ffffff', _lightInk),
            expect: const <String, Map<String, String>>{
              'color': <String, String>{
                '0:n0': _black,
                '1:n1': 'rgb(16, 0, 0)',
                '2:n2': 'rgb(0, 16, 0)',
              },
            },
          ),
        ],
      ),
    ]);
  }, timeout: const Timeout(Duration(seconds: 85)));

  test('内外层各写一遍同样的黑色：内层也换、浅色还原（三种阅读模式）', () async {
    final List<Map<String, Object?>> pages = <Map<String, Object?>>[];
    for (final ReaderViewMode mode in ReaderViewMode.values) {
      final ReaderSettings settings = await authorStyleSettings(mode);
      final themes = _repeatedInkThemes(settings);
      Map<String, Object?> step(
        String name,
        String css,
        String ink,
        String note,
      ) => authorStyleStep(
        name,
        css: css,
        expect: <String, Map<String, String>>{'color': _repeatedInk(ink, note)},
      );
      pages.add(
        authorStylePage(
          name: mode.storedName,
          mode: mode,
          chapters: <String>[_repeatedInkChapter('同')],
          css: themes.dark,
          steps: <Map<String, Object?>>[
            authorStyleStep(
              '深色开章',
              expect: <String, Map<String, String>>{
                'color': _repeatedInk(_darkInk, _darkInk),
              },
            ),
            step('有注音色', themes.ruby, _darkInk, _rubyInk),
            step('墨水屏深色', themes.eink, _white, _white),
            step('浅色还原', themes.light, _black, _black),
            step('换回深色', themes.dark, _darkInk, _darkInk),
            // 写着 inherit 的基字仍是继承：查词字色传得到它。
            authorStyleStep(
              '查词高亮',
              classes: const <String, String>{
                'weakruby': 'fushi-selection-ruby-active',
              },
              expect: const <String, Map<String, String>>{
                'color': <String, String>{
                  'weakrb': 'rgb(255, 0, 0)',
                  'weakrt': _darkInk,
                },
              },
            ),
          ],
        ),
      );
    }
    await expectAuthorStylePages(pages);
  }, timeout: const Timeout(Duration(seconds: 85)));

  test('内外层各写一遍同样的黑色：无缝邻章，晋升前后都对', () async {
    final ReaderSettings settings = await authorStyleSettings(
      ReaderViewMode.continuous,
    );
    final themes = _repeatedInkThemes(settings);
    final String filler = '<p>本文</p>' * 60;
    Map<String, Map<String, String>> inks(String ink, String note, int next) =>
        <String, Map<String, String>>{
          'color': <String, String>{
            for (final int i in <int>[next - 1, next])
              ..._repeatedInk(ink, note, host: '$i:'),
          },
        };
    await expectAuthorStylePages(<Map<String, Object?>>[
      authorStylePage(
        name: 'seamless',
        mode: ReaderViewMode.continuous,
        chapters: <String>[
          for (int i = 0; i < 3; i++)
            _repeatedInkChapter('$i', filler: '$filler$i'),
        ],
        css: themes.dark,
        steps: <Map<String, Object?>>[
          authorStyleStep(
            '邻章挂上',
            mounted: 1,
            expect: inks(_darkInk, _darkInk, 1),
          ),
          authorStyleStep(
            '有注音色',
            css: themes.ruby,
            expect: inks(_darkInk, _rubyInk, 1),
          ),
          authorStyleStep(
            '墨水屏深色',
            css: themes.eink,
            expect: inks(_white, _white, 1),
          ),
          authorStyleStep(
            '浅色还原',
            css: themes.light,
            expect: inks(_black, _black, 1),
          ),
          authorStyleStep('换回深色再晋升', css: themes.dark, promote: 1),
          authorStyleStep(
            '晋升后',
            mounted: 2,
            expect: inks(_darkInk, _darkInk, 2),
          ),
          authorStyleStep(
            '晋升后换浅色',
            css: themes.light,
            expect: inks(_black, _black, 2),
          ),
        ],
      ),
    ]);
  }, timeout: const Timeout(Duration(seconds: 85)));
}
