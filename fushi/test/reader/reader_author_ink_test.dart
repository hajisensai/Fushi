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
        '<body><p id="n$i" class="c$i">章$i</p><p id="p$i">素</p>'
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
                '1:n1': _darkInk,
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
                '2:n2': _darkInk,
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
}
