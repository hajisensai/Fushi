import 'dart:convert';
import 'dart:typed_data';

import 'package:fushi_engine/dictionary/dictionary_media_types.dart';
import 'package:test/test.dart';

/// 拍板台 design-popup-svg-mono-tint：宿主取词典媒体时判定 SVG 是否单色，单色的把那
/// 一种颜色换成弹窗带来的 ink，多色 / 看不全的原样返回。
void main() {
  const String ink = 'e0e0e0';

  String? tint(String svg) => recolorMonochromeSvg(svg, ink);

  group('recolorMonochromeSvg — 单色重涂', () {
    test('缺省黑（形状无 fill）→ 根元素补 fill / color', () {
      const String svg =
          '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10">'
          '<path d="M0 0h10v10z"/></svg>';
      final String? out = tint(svg);
      expect(out, isNotNull);
      expect(out, contains('fill="#e0e0e0"'));
      expect(out, contains('color="#e0e0e0"'));
      expect(out, contains('<path d="M0 0h10v10z"/>'));
    });

    test('显式单一颜色的属性与 style 都换成 ink', () {
      const String svg =
          '<svg viewBox="0 0 10 10"><path fill="#000" d="M0 0h5v5z"/>'
          '<rect style="fill:black;stroke:rgb(0,0,0)" width="2" height="2"/>'
          '</svg>';
      final String? out = tint(svg);
      expect(out, isNotNull);
      expect(out, isNot(contains('#000"')));
      expect(out, contains('<path fill="#e0e0e0"'));
      expect(out, contains('style="fill:#e0e0e0;stroke:#e0e0e0"'));
    });

    test('Illustrator 式 <style> 类规则：类名命中算有 fill 来源', () {
      const String svg =
          '<svg viewBox="0 0 10 10"><defs><style>.st0{fill:#231815;}</style>'
          '</defs><path class="st0" d="M0 0h5v5z"/>'
          '<polygon class="st0" points="0,0 1,1 0,1"/></svg>';
      final String? out = tint(svg);
      expect(out, isNotNull);
      expect(out, contains('.st0{fill:#e0e0e0;}'));
    });

    test('透明度保留：rgba / 8 位十六进制换色不换 alpha', () {
      const String svg =
          '<svg viewBox="0 0 10 10"><path fill="rgba(0,0,0,0.5)" d="M0 0z"/>'
          '<path fill="#00000080" d="M1 1z"/></svg>';
      final String? out = tint(svg);
      expect(out, isNotNull);
      expect(out, contains('fill="#e0e0e080"'));
    });

    test('currentColor：根元素补 color 即可，值本身不动', () {
      const String svg =
          '<svg viewBox="0 0 10 10"><path fill="currentColor" d="M0 0z"/></svg>';
      final String? out = tint(svg);
      expect(out, isNotNull);
      expect(out, contains('color="#e0e0e0"'));
      expect(out, contains('fill="currentColor"'));
    });

    test('clipPath 里无 fill 的形状不算「缺省黑」', () {
      const String svg =
          '<svg viewBox="0 0 10 10"><clipPath id="c"><rect width="5" height="5"/>'
          '</clipPath><path fill="#c00" clip-path="url(#c)" d="M0 0z"/></svg>';
      final String? out = tint(svg);
      expect(out, isNotNull);
      expect(out, contains('<path fill="#e0e0e0"'));
    });

    test('注释与 XML 声明原样保留，注释里的颜色不计入', () {
      const String svg =
          '<?xml version="1.0"?><!-- fill="#ff0000" -->'
          '<svg viewBox="0 0 10 10"><path d="M0 0z"/></svg>';
      final String? out = tint(svg);
      expect(out, isNotNull);
      expect(out, startsWith('<?xml version="1.0"?><!-- fill="#ff0000" -->'));
    });
  });

  group('recolorMonochromeSvg — 多色 / 看不全一律原样（null）', () {
    test('三省堂「由来」式徽标：红底白字', () {
      const String svg =
          '<svg viewBox="0 0 30 16"><rect rx="3" width="30" height="16" '
          'fill="#c8161d"/><text x="3" y="12" fill="#fff">由来</text></svg>';
      expect(tint(svg), isNull);
    });

    test('显式白 + 缺省黑 = 两种颜色', () {
      const String svg =
          '<svg viewBox="0 0 10 10"><rect fill="#fff" width="10" height="10"/>'
          '<path d="M0 0z"/></svg>';
      expect(tint(svg), isNull);
    });

    test('填充与描边不同色', () {
      const String svg =
          '<svg viewBox="0 0 10 10"><path fill="#000" stroke="#f00" d="M0 0z"/>'
          '</svg>';
      expect(tint(svg), isNull);
    });

    for (final String element in <String>[
      '<linearGradient id="g"><stop offset="0" stop-color="#000"/></linearGradient>',
      '<pattern id="p" width="1" height="1"/>',
      '<image href="a.png" width="1" height="1"/>',
      '<filter id="f"><feFlood flood-color="#000"/></filter>',
      '<mask id="m"><rect fill="#fff" width="1" height="1"/></mask>',
      '<animate attributeName="fill" values="#000;#f00" dur="1s"/>',
    ]) {
      test('含不可着色元素：$element', () {
        final String svg =
            '<svg viewBox="0 0 10 10">$element<path fill="#000" d="M0 0z"/></svg>';
        expect(tint(svg), isNull);
      });
    }

    test('paint server 引用 url(#g)', () {
      const String svg =
          '<svg viewBox="0 0 10 10"><path fill="url(#g)" d="M0 0z"/></svg>';
      expect(tint(svg), isNull);
    });

    test('DOCTYPE 内部子集 / 实体：看不全', () {
      const String svg =
          '<!DOCTYPE svg [<!ENTITY st "fill:#f00">]>'
          '<svg viewBox="0 0 10 10"><path d="M0 0z"/></svg>';
      expect(tint(svg), isNull);
    });

    test('解析不了的 CSS 选择器带 fill：整张看不全，原样', () {
      const String svg =
          '<svg viewBox="0 0 10 10"><style>g > path{fill:#c00}</style>'
          '<g><path d="M0 0z"/></g></svg>';
      expect(tint(svg), isNull);
      // 规则色与缺省黑同色也不碰：命中范围算不清。
      const String sameColor =
          '<svg viewBox="0 0 10 10"><style>g > path{fill:#000}</style>'
          '<g><path d="M0 0z"/></g></svg>';
      expect(tint(sameColor), isNull);
      const String atMedia =
          '<svg viewBox="0 0 10 10"><style>@media (min-width:1px)'
          '{.a{fill:#000}}</style><path class="a" d="M0 0z"/></svg>';
      expect(tint(atMedia), isNull);
    });

    test('不是 SVG / 没有形状颜色可言', () {
      expect(tint('<html><body/></html>'), isNull);
    });
  });

  group('inkDictionaryMedia', () {
    final Uint8List mono = Uint8List.fromList(
      utf8.encode('<svg viewBox="0 0 1 1"><path d="M0 0z"/></svg>'),
    );

    test('无 ink / 非 .svg / 非 UTF-8 原样返回同一份字节', () {
      expect(identical(inkDictionaryMedia(mono, 'a.svg', null), mono), isTrue);
      expect(identical(inkDictionaryMedia(mono, 'a.png', ink), mono), isTrue);
      final Uint8List gz = Uint8List.fromList(<int>[0x1f, 0x8b, 0xff, 0xfe]);
      expect(identical(inkDictionaryMedia(gz, 'a.svg', ink), gz), isTrue);
    });

    test('单色 .svg 换色', () {
      final String out = utf8.decode(inkDictionaryMedia(mono, 'G/A.SVG', ink));
      expect(out, contains('fill="#e0e0e0"'));
    });
  });

  group('parseDictionaryMediaInk', () {
    test('只认 6 位十六进制（可带 #），统一小写', () {
      expect(parseDictionaryMediaInk('E0E0E0'), 'e0e0e0');
      expect(parseDictionaryMediaInk('#1a1c19'), '1a1c19');
      expect(parseDictionaryMediaInk(null), isNull);
      expect(parseDictionaryMediaInk('fff'), isNull);
      expect(parseDictionaryMediaInk('e0e0e0"/><script>'), isNull);
    });
  });

  group('parseDictionaryMediaUrl — 所有取图面的单一解析口', () {
    test('image:// 带 ink', () {
      final DictionaryMediaRequest? r = parseDictionaryMediaUrl(
        Uri.parse('image://?dictionary=D&path=%2Fg%2Fa.svg&ink=FFFFFF'),
      );
      expect(r, isNotNull);
      expect(r!.dictionary, 'D');
      expect(r.path, 'g/a.svg');
      expect(r.ink, 'ffffff');
      expect(r.isStylesheet, isFalse);
      expect(r.contentType, 'image/svg+xml');
      final Uint8List mono = Uint8List.fromList(
        utf8.encode('<svg viewBox="0 0 1 1"><path d="M0 0z"/></svg>'),
      );
      expect(utf8.decode(r.finish(mono)), contains('fill="#ffffff"'));
    });

    test('dictmedia:// 是样式表，finish 不动字节', () {
      final DictionaryMediaRequest? r = parseDictionaryMediaUrl(
        Uri.parse('dictmedia://css%2Fmain.css?dictionary=D&ink=ffffff'),
      );
      expect(r, isNotNull);
      expect(r!.isStylesheet, isTrue);
      expect(r.ink, isNull);
      expect(r.contentType, 'text/css');
      final Uint8List css = Uint8List.fromList(utf8.encode('a{}'));
      expect(identical(r.finish(css), css), isTrue);
    });

    // BUG-6136：层级化资源根 image://dict/<词典>/<路径>。词典脚本以自己的 src 为基址
    // 用相对路径加载同包资源，解析结果必须仍是同一本词典、同一棵资源树。
    test('image://dict/<词典>/<路径>：层级化资源根，相对引用留在同一本词典', () {
      final Uri script = Uri.parse(
        'image://dict/${Uri.encodeComponent('ジーニアス 6/EJ')}/monokakido-search.js',
      );
      final DictionaryMediaRequest? r = parseDictionaryMediaUrl(script);
      expect(r, isNotNull);
      expect(r!.dictionary, 'ジーニアス 6/EJ');
      expect(r.path, 'monokakido-search.js');
      expect(r.isStylesheet, isFalse);
      expect(r.contentType, 'application/javascript');

      final DictionaryMediaRequest? shard = parseDictionaryMediaUrl(
        script.resolve('monokakido-search/rows-3.js'),
      );
      expect(shard!.dictionary, 'ジーニアス 6/EJ');
      expect(shard.path, 'monokakido-search/rows-3.js');

      final DictionaryMediaRequest? up = parseDictionaryMediaUrl(
        script.resolve('monokakido-search/search.js').resolve('../style.css'),
      );
      expect(up!.dictionary, 'ジーニアス 6/EJ');
      expect(up.path, 'style.css');
      expect(up.contentType, 'text/css');
    });

    test('image://dict/ 缺路径 / 越级 → null', () {
      expect(parseDictionaryMediaUrl(Uri.parse('image://dict/D')), isNull);
      expect(parseDictionaryMediaUrl(Uri.parse('image://dict/D/')), isNull);
      expect(
        parseDictionaryMediaUrl(Uri.parse('image://dict/D/a/%2E%2E/%2E%2E/x')),
        isNull,
      );
    });

    test('缺字段 / 别的 scheme → null', () {
      expect(parseDictionaryMediaUrl(Uri.parse('image://?path=a.png')), isNull);
      expect(parseDictionaryMediaUrl(Uri.parse('http://x/a.png')), isNull);
      expect(isDictionaryMediaUrl(Uri.parse('http://x/a.png')), isFalse);
      expect(isDictionaryMediaUrl(Uri.parse('image://?x')), isTrue);
    });
  });
}
