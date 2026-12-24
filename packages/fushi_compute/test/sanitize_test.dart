// 阅读器章节 HTML / CSS 清洗链的原生实现（ffc_parse_sanitize_*）。
//
// 原生库是硬依赖：找不到库这里直接失败，不 skip。库按 FushiCompute.instance 的默认
// 规则定位（本地跑时用环境变量 FUSHI_COMPUTE_LIB 指向 cargo 产物）。
//
// 删 Dart 实现前，用旧 Dart 正则实现（fushi/lib/src/reader/reader_resource_sanitizer.dart
// 的 sanitizeXhtml / markImagesLazy / injectImagesAfterBodyOpen / injectReaderHead /
// sanitizeCss，前面接 utf8.decode(allowMalformed: true)、后面接 utf8.encode）冻结了下面的
// 期望值：代表样例的逐字输出，以及两组语料（模糊用例、BMP 每个码点放进所有判定位置）的
// 输出摘要。另外对全部真书章节与 CSS 逐文件比过 SHA-1（不入库），全部一致。
//
// 第 2 步原是 markImagesLazy；BUG-3533 改成「去掉 <img> 的 loading 属性」（插图一律
// eager）。新语义的参考实现是 PR #2316 的 Dart 正则（下面的 [refStripImageLoading]），
// 先在两组语料上逐字核对原生第 2 步与之一致，再按它重冻含第 2 步的摘要。
//
// 第 4 / 8 步后来改成按 HTML 分词器定位（见 [kFrozenSteps]），摘要只剩第 1 / 2 步与 CSS：同一段
// 摘要代码先在改动前的原生库（ABI 7）上跑出下面的值，改动后的库逐字节相同。
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:fushi_compute/fushi_compute.dart';
import 'package:fushi_failures/fushi_failures.dart' show ContractError;
import 'package:test/test.dart';

const String kHeadStart =
    '<style id="fushi-cloak">body{visibility:hidden!important}</style>';
const String kHeadEnd =
    '<meta name="viewport" content="width=device-width">\n'
    '<style>html{font-family:"明朝"}</style>';
const String kImages =
    '<div class="fushi-merged-image"><img src="a.png" class="block-img"/>'
    '</div>';

/// 与旧 Dart 实现逐字节一致的单步。第 4 / 8 步（合并插图、head 注入）不在内：它们现在按 HTML
/// 分词器认标签、不早于 `<html …>`（旧正则会），由 Rust 侧的形状表与下面的组合用例钉住。
const List<int> kFrozenSteps = <int>[1, 2];

const List<String> kFuzzTokens = <String>[
  '<',
  '>',
  '/',
  '"',
  "'",
  ' ',
  '\t',
  '\n',
  '\r',
  '=',
  ':',
  ';',
  '{',
  '}',
  'img',
  'IMG',
  'Img',
  'a',
  'A',
  'p',
  'body',
  'BODY',
  'head',
  '</head',
  'HEAD',
  'header',
  '-epub-',
  'writing-mode',
  'hyphens',
  'text-combine',
  'class',
  'gaiji',
  'loading',
  'script',
  'br',
  'hr',
  '_',
  '-',
  '　',
  ' ',
  ' ',
  ' ',
  '\u0085',
  '\u000b',
  '\u000c',
  'ſ',
  'ı',
  'K',
  'あ',
  '😀',
  '﻿',
  '<!--',
  '-->',
  '<![CDATA[',
  ']]>',
  'x',
  '1',
  '&amp;',
];

const List<List<int>> kFuzzBadBytes = <List<int>>[
  <int>[0xFF],
  <int>[0xC3],
  <int>[0xE3, 0x81],
  <int>[0xED, 0xA0, 0x80],
  <int>[0xF0, 0x9F],
  <int>[0x80],
  <int>[0xC0, 0x80],
  <int>[0xF8, 0x88],
];

/// 确定性伪随机（32 位 LCG），不依赖 dart:math 的 Random 实现细节。
final class Lcg {
  Lcg(this._state);
  int _state;
  int next(int bound) {
    _state = (_state * 1664525 + 1013904223) & 0xFFFFFFFF;
    return (_state >> 8) % bound;
  }
}

/// 第 [count] 个模糊用例的原始字节（标记 token + 非法 UTF-8 片段随机拼接）。
List<List<int>> fuzzCorpus(int count, List<int> Function(String) encode) {
  final Lcg rnd = Lcg(20261018);
  final List<List<int>> out = <List<int>>[];
  for (int c = 0; c < count; c++) {
    final List<int> bytes = <int>[];
    final int n = 1 + rnd.next(40);
    for (int i = 0; i < n; i++) {
      if (rnd.next(12) == 0) {
        bytes.addAll(kFuzzBadBytes[rnd.next(kFuzzBadBytes.length)]);
      } else {
        bytes.addAll(encode(kFuzzTokens[rnd.next(kFuzzTokens.length)]));
      }
    }
    out.add(bytes);
  }
  return out;
}

/// 每个码点 [c] 放进所有「字符类 / 大小写折叠 / 空白集合 / 行终止符」决定结果的位置。
String codePointComposite(String c) =>
    '<html><head$c>\n</head$c>\n<body$c>'
    '<a$c/$c>'
    '<a $c/>'
    '<${c}b/>'
    '<im$c src=a>'
    '<i${c}g src=a>'
    '<img$c src=a>'
    '<img loading$c=x>'
    '<img ${c}loading=x>'
    '<img load${c}ng=x>'
    '<img class$c=${c}gaiji>'
    '<img class="$c gaiji">'
    '<img class="${c}gaiji">'
    '<img clas$c="gaiji">'
    '<img class="ga${c}ji">'
    '<${c}mg src=a>'
    '<b${c}dy>'
    '</h${c}ad>'
    '</body></html>\n'
    '$c-epub-${c}hyphens$c:${c}auto$c;\n'
    '-epub-x$c:y;$c-epub-writing-mode:v;\n'
    '-epub-text-combine:$c;';

/// 32 位 FNV-1a 摘要累加器。
final class Fnv {
  int hash = 0x811c9dc5;
  void add(List<int> bytes) {
    for (final int b in bytes) {
      hash ^= b;
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
  }

  void mark(int b) => add(<int>[b]);
}

/// 旧实现的摘要（见文件头；含第 2 步的 op 按 BUG-3533 的参考实现重冻）。
const int _oldFuzzDigest = 0x57cf4f5d;
const int _oldCodePointDigest = 0x02d6a426;

/// (输入, 步骤位, 插图串, 期望输出)。除「属性值里带 `>` 的 `<body>`」与「`<header>`」两条（旧正则把
/// 它们认错）外都是旧实现的输出。输入按磁盘字节（UTF-8 编码后）喂给链。
const List<(String, int, String, String)>
_htmlSamples = <(String, int, String, String)>[
  ('<a id="toc-1"/><p>本文</p>', 1, '', '<a id="toc-1"></a><p>本文</p>'),
  (
    '<A HREF="a/>b"/><br/><Script src=x />',
    1,
    '',
    '<A HREF="a/>b"></A><br/><Script src=x></Script>',
  ),
  (
    '<a- /><ab_c/><p\u{3000}/\u{3000}><a title="open/>',
    1,
    '',
    '<a-></a><ab_c/><p></p><a title="open/>',
  ),
  ('<br title="<a/>"/><title/>', 1, '', '<br title="<a/>"/><title></title>'),
  (
    '<!-- <a/> --><![CDATA[<b/>]]>',
    1,
    '',
    '<!-- <a></a> --><![CDATA[<b></b>]]>',
  ),
  (
    '<IMG SRC=a LOADING=lazy><img loading="eager"><img class="x gaiji-line" src=g>',
    2,
    '',
    '<IMG SRC=a><img><img class="x gaiji-line" src=g>',
  ),
  (
    '<img xloading=1><imgx loading=lazy><img alt="a> loading=lazy" src=c/><img src=c\tloading = \'lazy\' />',
    2,
    '',
    '<img xloading=1><imgx loading=lazy><img alt="a> loading=lazy" src=c/><img src=c />',
  ),
  ('<img alt="unterminated', 2, '', '<img alt="unterminated'),
  (
    '<html><body class="a>b"><p>x</p></body></html>',
    4,
    kImages,
    '<html><body class="a>b">\n<div class="fushi-merged-image"><img src="a.png" class="block-img"/></div>\n<p>x</p></body></html>',
  ),
  (
    '<p>no body</p>',
    4,
    kImages,
    '\n<div class="fushi-merged-image"><img src="a.png" class="block-img"/></div>\n<p>no body</p>',
  ),
  (
    '<html><head><title>t</title></head><body></body></html>',
    8,
    '',
    '<html><head>\n<style id="fushi-cloak">body{visibility:hidden!important}</style><title>t</title>\n<meta name="viewport" content="width=device-width">\n<style>html{font-family:"明朝"}</style>\n</head><body></body></html>',
  ),
  (
    '<HTML><HEAD>\r\n</HEAD  ><BODY>',
    8,
    '',
    '<HTML><HEAD>\n<style id="fushi-cloak">body{visibility:hidden!important}</style>\r\n\n<meta name="viewport" content="width=device-width">\n<style>html{font-family:"明朝"}</style>\n</HEAD  ><BODY>',
  ),
  (
    '<head><meta charset="utf-8"/>',
    8,
    '',
    '<head>\n<style id="fushi-cloak">body{visibility:hidden!important}</style>\n<meta name="viewport" content="width=device-width">\n<style>html{font-family:"明朝"}</style><meta charset="utf-8"/>',
  ),
  (
    '<p>fragment</p>',
    8,
    '',
    '<style id="fushi-cloak">body{visibility:hidden!important}</style>\n<meta name="viewport" content="width=device-width">\n<style>html{font-family:"明朝"}</style>\n<p>fragment</p>',
  ),
  (
    '<header>x</header></head\t>',
    8,
    '',
    '<style id="fushi-cloak">body{visibility:hidden!important}</style>\n<meta name="viewport" content="width=device-width">\n<style>html{font-family:"明朝"}</style>\n<header>x</header></head\t>',
  ),
  (
    '\u{feff}<?xml version="1.0"?><html><head/><body><a id="x"/><img src="p.png"/></body></html>',
    15,
    '',
    '<?xml version="1.0"?><html><head>\n<style id="fushi-cloak">body{visibility:hidden!important}</style>\n<meta name="viewport" content="width=device-width">\n<style>html{font-family:"明朝"}</style>\n</head><body><a id="x"></a><img src="p.png"/></body></html>',
  ),
  (
    '<html><head></head><body><img src="p1.png"/></body></html>',
    13,
    kImages,
    '<html><head>\n<style id="fushi-cloak">body{visibility:hidden!important}</style>\n<meta name="viewport" content="width=device-width">\n<style>html{font-family:"明朝"}</style>\n</head><body>\n<div class="fushi-merged-image"><img src="a.png" class="block-img"/></div>\n<img src="p1.png"/></body></html>',
  ),
];

/// (输入, 旧实现输出)。
const List<(String, String)> _cssSamples = <(String, String)>[
  (
    'p {\n  -epub-writing-mode: vertical-rl;\n  -epub-line-break: strict;\n}',
    'p {\n\n  -webkit-line-break: strict;\n  line-break: strict;\n}',
  ),
  (
    '\t-epub-word-break : break-all ;\n-epub-hyphens:auto;',
    '\t-webkit-word-break: break-all;\n\tword-break: break-all;\n-webkit-hyphens: auto;\nhyphens: auto;',
  ),
  (
    '-epub-text-combine: horizontal;\n-epub-text-emphasis-style: filled sesame;',
    '-webkit-text-combine: horizontal;\ntext-combine-upright: all;\n-webkit-text-emphasis-style: filled sesame;\ntext-emphasis-style: filled sesame;',
  ),
  (
    '-epub-text-emphasis-color: red;-epub-hyphens:none;\n-epub-foo bar : baz qux ;',
    '-webkit-text-emphasis-color: red;\ntext-emphasis-color: red;-epub-hyphens:none;\nfoo bar: baz qux;',
  ),
  (
    'a\u{2028}-epub-hyphens:\u{3000}x\u{3000};\r\n-epub-\u{85}hyphens\u{85}:y;',
    'a\u{2028}-webkit-hyphens: x;\nhyphens: x;\r\n-webkit-hyphens: y;\nhyphens: y;',
  ),
  (
    '-EPUB-hyphens:none;\n-epub-: x;\n-epub-hyphens:no{ne;\n-epub-hyphens:none',
    '-EPUB-hyphens:none;\n-epub-: x;\n-epub-hyphens:no{ne;\n-epub-hyphens:none',
  ),
];

ReaderSanitizeNative get _native => ReaderSanitizeNative.instance;

/// 第 2 步的参考实现：PR #2316（BUG-3533）里 `stripImageLoadingAttributes` 的 Dart 正则，
/// 原样搬来当测试预言机（生产没有 Dart 实现）。
final RegExp _refImgTag = RegExp(
  '<img\\b((?:"[^"]*"|\'[^\']*\'|[^>"\'])*)>',
  caseSensitive: false,
);
final RegExp _refLoadingAttr = RegExp(
  '("[^"]*"|\'[^\']*\')|(\\s+loading\\s*=\\s*(?:"[^"]*"|\'[^\']*\'|[^\\s>"\']+))',
  caseSensitive: false,
);

String refStripImageLoading(String html) {
  return html.replaceAllMapped(_refImgTag, (Match m) {
    final String attrs = m.group(1) ?? '';
    final String stripped = attrs.replaceAllMapped(
      _refLoadingAttr,
      (Match a) => a.group(1) ?? '',
    );
    final String whole = m.group(0)!;
    return stripped == attrs ? whole : '${whole.substring(0, 4)}$stripped>';
  });
}

Uint8List _chain(List<int> bytes, int steps, String images) =>
    _native.chapterHtml(
      Uint8List.fromList(bytes),
      steps: steps,
      images: utf8.encode(images),
      headStart: utf8.encode(kHeadStart),
      headEnd: utf8.encode(kHeadEnd),
    );

void _addOutput(Fnv fnv, Uint8List Function() run) {
  try {
    fnv.add(run());
    fnv.mark(0x00);
  } on FormatException {
    fnv.mark(0x01);
  }
}

int _digest(Iterable<List<int>> corpus) {
  final Fnv fnv = Fnv();
  for (final List<int> bytes in corpus) {
    for (final int step in kFrozenSteps) {
      _addOutput(fnv, () => _chain(bytes, step, ''));
    }
    _addOutput(fnv, () => _native.css(Uint8List.fromList(bytes)));
  }
  return fnv.hash;
}

void main() {
  setUpAll(() {
    expect(
      () => ReaderSanitizeNative.instance,
      returnsNormally,
      reason: 'set $kFushiComputeLibEnv to the built fushi_compute library',
    );
  });

  test('representative chapter samples match the old Dart output', () {
    for (final (String input, int steps, String images, String expected)
        in _htmlSamples) {
      expect(
        utf8.decode(_chain(utf8.encode(input), steps, images)),
        expected,
        reason: 'steps=$steps input=$input',
      );
    }
  });

  test('representative CSS samples match the old Dart output', () {
    for (final (String input, String expected) in _cssSamples) {
      expect(utf8.decode(_native.css(utf8.encode(input))), expected);
    }
  });

  test('step 2 matches the Dart reference on both corpora', () {
    final Iterable<List<int>> corpus = <List<int>>[
      ...fuzzCorpus(20000, utf8.encode),
      for (int cp = 0; cp <= 0xFFFF; cp++)
        if (cp < 0xD800 || cp > 0xDFFF)
          utf8.encode(codePointComposite(String.fromCharCode(cp))),
    ];
    int checked = 0;
    for (final List<int> bytes in corpus) {
      // 解码（宽松 UTF-8、去磁盘字节开头一个 BOM）由第 0 步给出，它已由下面的旧摘要验过。
      final String decoded = utf8.decode(_chain(bytes, 0, ''));
      expect(
        utf8.decode(_chain(bytes, 2, '')),
        refStripImageLoading(decoded),
        reason: 'input=$decoded',
      );
      checked++;
    }
    expect(checked, greaterThan(80000));
  });

  test('fuzz corpus digest matches the old Dart implementation', () {
    expect(_digest(fuzzCorpus(20000, utf8.encode)), _oldFuzzDigest);
  });

  test('插图与 head 注入只插不改：去掉插入的几段就是原文，组合 = 逐步相接', () {
    String text(String html, int steps, String images) => utf8.decode(
      _native.chapterHtml(
        utf8.encode(html),
        steps: steps | ReaderSanitizeNative.inputIsText,
        images: utf8.encode(images),
        headStart: utf8.encode(kHeadStart),
        headEnd: utf8.encode(kHeadEnd),
      ),
    );
    String flat(String html) => html.replaceAll('\n', '');
    for (final List<int> bytes in fuzzCorpus(20000, utf8.encode)) {
      final String input = utf8.decode(_chain(bytes, 0, ''));
      final String imaged = text(input, 4, kImages);
      expect(flat(imaged.replaceFirst(kImages, '')), flat(input));
      final String headed = text(input, 8, '');
      expect(
        flat(headed.replaceFirst(kHeadStart, '').replaceFirst(kHeadEnd, '')),
        flat(input),
      );
      expect(
        text(input, 15, kImages),
        text(text(text(text(input, 1, ''), 2, ''), 4, kImages), 8, ''),
      );
    }
  });

  test('every BMP code point at every class / fold / whitespace site', () {
    final Iterable<List<int>> corpus = <List<int>>[
      for (int cp = 0; cp <= 0xFFFF; cp++)
        if (cp < 0xD800 || cp > 0xDFFF)
          utf8.encode(codePointComposite(String.fromCharCode(cp))),
    ];
    expect(_digest(corpus), _oldCodePointDigest);
  });

  test('malformed UTF-8 and BOM follow utf8.decode(allowMalformed: true)', () {
    expect(
      _chain(<int>[0xE3, 0x81, 0x3C, 0x61, 0x2F, 0x3E, 0xFF], 1, ''),
      <int>[239, 191, 189, 60, 97, 62, 60, 47, 97, 62, 239, 191, 189],
    );
    expect(
      utf8.decode(
        _chain(
          <int>[
            0xED,
            0xA0,
            0x80,
            0xF0,
            0x9F,
            0x98,
            0xC0,
            0xAF,
            0xF4,
            0x90,
            0x80,
            0x80,
          ],
          0,
          '',
        ),
      ),
      '\u{FFFD}' * 10,
    );
    // 磁盘字节开头一个 BOM 去掉（Dart 解码器同款），第二个保留。
    expect(
      _chain(<int>[0xEF, 0xBB, 0xBF, 0xEF, 0xBB, 0xBF, 0x61], 0, ''),
      <int>[0xEF, 0xBB, 0xBF, 0x61],
    );
    // 已解码文本（String 入口）的 U+FEFF 是正文。
    expect(
      _native.chapterHtml(
        Uint8List.fromList(<int>[0xEF, 0xBB, 0xBF, 0x61]),
        steps: ReaderSanitizeNative.inputIsText,
      ),
      <int>[0xEF, 0xBB, 0xBF, 0x61],
    );
  });

  test('step 8 从不落在 <html …> 开标签之前，也不拒收任何标签次序', () {
    String inject(String html) => utf8.decode(
      _native.chapterHtml(
        utf8.encode(html),
        steps: 8,
        headStart: utf8.encode('[S]'),
        headEnd: utf8.encode('[E]'),
      ),
    );
    expect(
      inject('<html style="a"><title>t</title><body>x'),
      '<html style="a">[S]\n[E]\n<title>t</title><body>x',
    );
    expect(
      inject('<!-- <html> --><HTML style="b>"><body><header>x</header>'),
      '<!-- <html> --><HTML style="b>">[S]\n[E]\n<body><header>x</header>',
    );
    expect(
      inject('</head><head><link></head>'),
      '[S]\n</head><head><link>\n[E]\n</head>',
    );
  });

  test('unknown step bits are rejected', () {
    // 绑定只经 NativeCalls 判成败：非 badInput 的失败原样抛 NativeCallException（带失败码）。
    expect(
      () => _native.chapterHtml(Uint8List(0), steps: 0x20),
      throwsA(isA<ContractError>()),
    );
  });

  test('stepContentLanguage：xml:lang 补成 lang，根元素缺语言时标上兜底语言', () {
    String run(String html, String lang) => utf8.decode(
      _native
          .chapterDocument(
            utf8.encode(html),
            steps: ReaderSanitizeNative.stepContentLanguage,
            lang: utf8.encode(lang),
          )
          .html,
    );
    // 生成的字幕书 / 有声书章节只写 xml:lang：text/html 下发时它不生效，补成 lang。
    expect(
      run(
        '<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="ja">'
            '<body><p>猫</p></body></html>',
        'zh',
      ),
      '<!DOCTYPE html><html lang="ja" xmlns="http://www.w3.org/1999/xhtml" '
      'xml:lang="ja"><body><p>猫</p></body></html>',
    );
    // 书没声明语言：用本书的内容语言。
    expect(
      run('<html><body><p>猫</p></body></html>', 'ja'),
      '<!DOCTYPE html><html lang="ja"><body><p>猫</p></body></html>',
    );
    // 作者写了 lang 就不动；不像语言标签的兜底值不写。
    expect(
      run('<html lang="en"><body/></html>', 'ja'),
      '<!DOCTYPE html><html lang="en"><body/></html>',
    );
    expect(
      run('<html><body/></html>', 'ja"><x'),
      '<!DOCTYPE html><html><body/></html>',
    );
    // 映射表不受影响（只加属性，不产生文本）。
    expect(
      _native
          .chapterDocument(
            utf8.encode('<html><body><p>猫</p></body></html>'),
            steps: ReaderSanitizeNative.stepContentLanguage,
            lang: utf8.encode('ja'),
          )
          .textMap!
          .matchableText,
      '猫',
    );
  });

  test('chapterDocument：映射表取自同一次输出的 HTML', () {
    // 不展开自闭合 `<script/>` 时它吞掉后面整段正文（BUG-079）；映射表跟着输出走。
    final Uint8List input = utf8.encode(
      '<html><head></head><body><p>猫だ</p><script/>'
      '<p><ruby>犬<rt>いぬ</rt></ruby>。ab cd</p></body></html>',
    );
    final ({Uint8List html, ChapterTextMap? textMap}) served = _native
        .chapterDocument(
          input,
          steps: 0xF,
          headStart: utf8.encode(kHeadStart),
          headEnd: utf8.encode(kHeadEnd),
        );
    final ChapterTextMap map = served.textMap!;
    expect(map.matchableText, '猫だ犬abcd');
    // 猫・だ・犬・ab・cd：五个学习单位。
    expect(map.studyUnitCount, 5);
    expect(
      map.studySpanOfMatchable(
        const MatchableOffset(3),
        const MatchableOffset(5),
      ),
      (offset: const StudyOffset(3), length: 1),
    );
    expect(
      map.matchableTextOfStudySpan((offset: const StudyOffset(1), length: 2)),
      'だ犬',
    );
    expect(map.studySpanOfUniqueText('犬'), (
      offset: const StudyOffset(2),
      length: 1,
    ));
    expect(map.matchableOccurrences('ab'), <MatchableOffset>[
      const MatchableOffset(3),
    ]);
    // 不展开时 DOM 不同，映射表也不同（后半段被 script 吞掉成了脚本文本）。
    final ChapterTextMap raw = _native
        .chapterDocument(input, steps: 0)
        .textMap!;
    expect(raw.matchableText, isNot(map.matchableText));
  });

  test('chapterDocument：整章文档恒以标准模式 doctype 开头，片段入口逐字节不变', () {
    const String doctype = '<!DOCTYPE html>';
    const String body = '<html><head></head><body><p>a</p></body></html>';
    // 缺声明 / 只有 XML 声明 / 自带会落进 quirks、limited-quirks 的声明：一律前置。
    for (final String preamble in <String>[
      '',
      '<?xml version="1.0" encoding="utf-8"?>\n',
      '<!DOCTYPE html>',
      '<!DOCTYPE HTML PUBLIC "-//W3C//DTD HTML 4.01 Transitional//EN">',
      '<?xml version="1.0"?><!DOCTYPE html PUBLIC '
          '"-//W3C//DTD XHTML 1.0 Transitional//EN" '
          '"http://www.w3.org/TR/xhtml1/DTD/xhtml1-transitional.dtd">',
    ]) {
      final Uint8List input = utf8.encode('$preamble$body');
      expect(
        utf8.decode(_native.chapterDocument(input, steps: 0).html),
        '$doctype$preamble$body',
      );
      expect(
        utf8.decode(_native.chapterHtml(input, steps: 0)),
        '$preamble$body',
      );
    }
    // 没有 <head> / <body> 的片段：注入内容排在正文之前，doctype 仍排第一。
    expect(
      utf8.decode(
        _native
            .chapterDocument(
              utf8.encode('<p>a</p>'),
              steps: 0xF,
              images: utf8.encode('<img>'),
              headStart: utf8.encode(kHeadStart),
              headEnd: utf8.encode(kHeadEnd),
            )
            .html,
      ),
      startsWith(doctype),
    );
  });
}
