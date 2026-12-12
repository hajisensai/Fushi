/// 词典单色 SVG 外字按主题色重涂（拍板台 design-popup-svg-mono-tint）。
///
/// 弹窗里的 `<img>` 改不了 SVG 的 fill；CSS `mask-image` 重涂按 CORS 取图，`image://`
/// 与弹窗文档不同源，遮罩被拦（BUG-5901）。所以着色挪到**宿主取媒体**这一步：弹窗在
/// `image://` URL 上带 `ink=<当前文字色>`，宿主拿到字节后判定这张 SVG 是否单色——
/// 只有一种实色、没有渐变 / 图案 / 位图 / 滤镜 / 遮罩 / 动画——单色的把那一种颜色换成
/// ink 再交给页面，多色的（三省堂「由来」红底白字徽标）原样返回。页面仍是普通 `<img>`，
/// 不依赖跨源读取。
///
/// 判定**宁可漏判不可错判**：凡是看不全的（`<!ENTITY>` 内部子集、无法解析的 CSS
/// 选择器、`<use>` 引用的继承链……）都按「可能有第二种颜色」处理，结果是原样返回，
/// 也就是本功能出现前的显示。错判（把多色图压成单色剪影）才是要挡死的。
///
/// 纯函数、无 I/O，五个取图面（app 内 WebView、Windows / Linux / macOS 浮窗、浏览器
/// 扩展 HTTP 端点、远端设备结果）都经 `DictionaryMediaRequest.finish` 走到这里。
library;

import 'dart:convert';
import 'dart:typed_data';

/// 弹窗 `image://` URL / 扩展媒体端点上携带着色色值的 query 参数名。
const String kDictionaryMediaInkParam = 'ink';

/// 超过这个大小的 SVG 不做判定（外字 / 记号都在几 KB 以内；插图级大图不值得扫）。
const int kDictionaryMediaInkMaxSvgBytes = 256 * 1024;

final RegExp _inkHex = RegExp(r'^#?([0-9a-fA-F]{6})$');

/// 把 `ink` 参数收成小写 `rrggbb`；不是 6 位十六进制（可带前导 `#`）一律 null（不着色）。
String? parseDictionaryMediaInk(String? raw) {
  if (raw == null) return null;
  final Match? m = _inkHex.firstMatch(raw.trim());
  return m?.group(1)!.toLowerCase();
}

/// 媒体字节的着色出口：[ink] 为 null、不是 `.svg`、过大、不是 UTF-8 文本（含 svgz）、
/// 或判定不是单色时原样返回 [bytes]。
Uint8List inkDictionaryMedia(Uint8List bytes, String path, String? ink) {
  if (ink == null) return bytes;
  if (!path.toLowerCase().endsWith('.svg')) return bytes;
  if (bytes.isEmpty || bytes.length > kDictionaryMediaInkMaxSvgBytes) {
    return bytes;
  }
  final String text;
  try {
    text = utf8.decode(bytes);
  } on FormatException {
    return bytes;
  }
  final String? recolored = recolorMonochromeSvg(text, ink);
  if (recolored == null) return bytes;
  return Uint8List.fromList(utf8.encode(recolored));
}

/// 单色 SVG → 把唯一的那种颜色换成 `#`[ink]（`rrggbb`，保留各处原有透明度）；
/// 不是单色、或看不全时返回 null。
String? recolorMonochromeSvg(String svg, String ink) {
  final String? normalizedInk = parseDictionaryMediaInk(ink);
  if (normalizedInk == null) return null;
  return _SvgInkPass(svg, normalizedInk).run();
}

/// 不能着色 / 一着色就会改变图像语义的元素：渐变、图案等 paint server，位图，滤镜，
/// 遮罩（亮度遮罩里的白不是「颜色」），以及会在播放中换色的动画。
const Set<String> _rejectElements = <String>{
  'lineargradient',
  'radialgradient',
  'meshgradient',
  'pattern',
  'hatch',
  'solidcolor',
  'image',
  'foreignobject',
  'feimage',
  'filter',
  'mask',
  'animate',
  'animatecolor',
  'animatemotion',
  'animatetransform',
  'set',
  'discard',
};

/// 默认 `fill` 为黑色、会真正画出填充的元素。
const Set<String> _filledShapes = <String>{
  'path',
  'rect',
  'circle',
  'ellipse',
  'polygon',
  'polyline',
  'text',
  'tspan',
  'textpath',
};

/// 取值是颜色的表现属性 / CSS 属性。
const Set<String> _colorProperties = <String>{
  'fill',
  'stroke',
  'color',
  'stop-color',
  'flood-color',
  'lighting-color',
};

const Map<String, String> _namedColors = <String, String>{
  'black': '000000',
  'white': 'ffffff',
  'red': 'ff0000',
  'lime': '00ff00',
  'blue': '0000ff',
  'green': '008000',
  'gray': '808080',
  'grey': '808080',
  'silver': 'c0c0c0',
  'maroon': '800000',
  'purple': '800080',
  'fuchsia': 'ff00ff',
  'magenta': 'ff00ff',
  'olive': '808000',
  'yellow': 'ffff00',
  'navy': '000080',
  'teal': '008080',
  'aqua': '00ffff',
  'cyan': '00ffff',
  'orange': 'ffa500',
  'dimgray': '696969',
  'dimgrey': '696969',
  'darkgray': 'a9a9a9',
  'darkgrey': 'a9a9a9',
  'lightgray': 'd3d3d3',
  'lightgrey': 'd3d3d3',
  'gainsboro': 'dcdcdc',
  'whitesmoke': 'f5f5f5',
};

/// 一个颜色取值的解析结果。
sealed class _Paint {
  const _Paint();
}

/// 不贡献颜色、也不需要改写：`none` / `transparent` / `inherit` 等。
final class _NoPaint extends _Paint {
  const _NoPaint();
}

/// `currentColor`：解析到 `color` 属性（缺省黑）。改写靠根元素补的 `color`。
final class _CurrentColor extends _Paint {
  const _CurrentColor();
}

/// 引用 paint server（`url(#g)`）或 `context-fill` 之类：直接判不可着色。
final class _Unpaintable extends _Paint {
  const _Unpaintable();
}

/// 一种实色。[key] 是判同口径（`rrggbb`，解析不了的取原文小写）；[alpha] 0–1。
final class _SolidPaint extends _Paint {
  const _SolidPaint(this.key, this.alpha);
  final String key;
  final double alpha;
}

final RegExp _hexColor = RegExp(r'^#([0-9a-f]{3,4}|[0-9a-f]{6}|[0-9a-f]{8})$');
final RegExp _rgbColor = RegExp(r'^rgba?\(([^)]*)\)$');

_Paint _parsePaint(String raw) {
  String v = raw.trim().toLowerCase();
  if (v.endsWith('!important')) {
    v = v.substring(0, v.length - '!important'.length).trim();
  }
  if (v.isEmpty) return const _NoPaint();
  switch (v) {
    case 'none':
    case 'transparent':
    case 'inherit':
    case 'initial':
    case 'unset':
    case 'revert':
      return const _NoPaint();
    case 'currentcolor':
      return const _CurrentColor();
  }
  if (v.startsWith('url(') ||
      v.startsWith('context-') ||
      v.contains('var(') ||
      v.contains('icc-color')) {
    return const _Unpaintable();
  }
  final Match? hex = _hexColor.firstMatch(v);
  if (hex != null) {
    String h = hex.group(1)!;
    if (h.length <= 4) {
      h = h.split('').map((String c) => '$c$c').join();
    }
    final double alpha = h.length == 8
        ? int.parse(h.substring(6, 8), radix: 16) / 255
        : 1;
    return _SolidPaint(h.substring(0, 6), alpha);
  }
  final Match? rgb = _rgbColor.firstMatch(v);
  if (rgb != null) {
    final List<String> parts = rgb
        .group(1)!
        .replaceAll('/', ' ')
        .split(RegExp(r'[\s,]+'))
        .where((String p) => p.isNotEmpty)
        .toList();
    if (parts.length == 3 || parts.length == 4) {
      final List<int> channels = <int>[];
      for (final String p in parts.take(3)) {
        final double? n = _cssNumber(p, percentScale: 2.55);
        if (n == null) return _SolidPaint(v.replaceAll(' ', ''), 1);
        channels.add(n.round().clamp(0, 255));
      }
      double alpha = 1;
      if (parts.length == 4) {
        final double? n = _cssNumber(parts[3], percentScale: 0.01);
        if (n == null) return _SolidPaint(v.replaceAll(' ', ''), 1);
        alpha = n.clamp(0, 1).toDouble();
      }
      return _SolidPaint(
        channels.map((int c) => c.toRadixString(16).padLeft(2, '0')).join(),
        alpha,
      );
    }
  }
  final String? named = _namedColors[v];
  if (named != null) return _SolidPaint(named, 1);
  // hsl()、不在表里的颜色名等：按原文自成一种颜色（与别的写法不判同 → 宁可判多色）。
  return _SolidPaint(v.replaceAll(RegExp(r'\s+'), ''), 1);
}

/// CSS 数值；带 `%` 的乘 [percentScale]。
double? _cssNumber(String raw, {required double percentScale}) {
  if (raw.endsWith('%')) {
    final double? n = double.tryParse(raw.substring(0, raw.length - 1));
    return n == null ? null : n * percentScale;
  }
  return double.tryParse(raw);
}

/// `#` + [ink]，[alpha] < 1 时补成 8 位十六进制保留原透明度。
String _inkValue(String ink, double alpha) {
  if (alpha >= 1) return '#$ink';
  final int a = (alpha * 255).round().clamp(0, 255);
  return '#$ink${a.toRadixString(16).padLeft(2, '0')}';
}

/// CSS 声明里的颜色属性：`fill: #000`、`stroke:red !important` ……
final RegExp _cssColorDecl = RegExp(
  r'(^|[;{\s])(fill|stroke|color|stop-color|flood-color|lighting-color)(\s*:\s*)([^;}]*)',
  caseSensitive: false,
);

/// 标签里的一个属性（值可带单 / 双引号）。
final RegExp _tagAttr = RegExp(
  r'''([^\s=/>"']+)(\s*=\s*)("[^"]*"|'[^']*'|[^\s>]+)''',
);

/// 简单 CSS 选择器（复合选择器：可选标签名或 `*`，后接任意个 `.class` / `#id`）。
final RegExp _simpleSelector = RegExp(
  r'^(\*|[a-zA-Z][\w-]*)?((?:[.#][\w-]+)*)$',
);

class _SimpleRule {
  _SimpleRule(this.tag, this.classes, this.id);
  final String? tag;
  final Set<String> classes;
  final String? id;

  bool matches(String name, Set<String> elementClasses, String? elementId) {
    if (tag != null && tag != '*' && tag != name) return false;
    if (id != null && id != elementId) return false;
    return elementClasses.containsAll(classes);
  }
}

class _Frame {
  _Frame({required this.name, required this.hasFill, required this.inClipPath});
  final String name;
  final bool hasFill;
  final bool inClipPath;
}

class _SvgInkPass {
  _SvgInkPass(this.source, this.ink);

  final String source;
  final String ink;

  /// 出现过的实色（判同口径）。
  final Set<String> _colors = <String>{};
  bool _rejected = false;
  bool _usesDefaultFill = false;
  bool _usesCurrentColor = false;
  bool _declaresColorProperty = false;

  /// 声明了 fill 的简单 CSS 规则。
  final List<_SimpleRule> _fillRules = <_SimpleRule>[];

  /// 有声明 fill 的规则用了解析不了的选择器（复合 / 后代 / 伪类、`@media` 等块级
  /// at-rule 里的规则）：它们命中哪些元素看不全，[run] 直接判「看不全」原样返回。
  bool _opaqueFillRule = false;

  String? run() {
    // 内部子集里的实体可以把颜色藏进属性值：看不全，不碰。
    if (RegExp(r'<!DOCTYPE[^>]*\[', caseSensitive: false).hasMatch(source) ||
        source.contains('<!ENTITY')) {
      return null;
    }
    _collectCssRules();
    // 解析不了的选择器带 fill：哪些形状吃到这条规则算不清，宁可漏判，不碰。
    if (_rejected || _opaqueFillRule) return null;
    final String? out = _rewrite();
    if (out == null || _rejected) return null;
    final Set<String> colors = <String>{..._colors};
    if (_usesDefaultFill) colors.add('000000');
    // currentColor 在 <img> 里缺省解析为黑；声明过 color 的话那个颜色已经计入。
    if (_usesCurrentColor && !_declaresColorProperty) colors.add('000000');
    if (colors.length != 1) return null;
    return out;
  }

  static String _stripCssComments(String css) => css
      .replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '')
      .replaceAll('<![CDATA[', '')
      .replaceAll(']]>', '');

  void _collectCssRules() {
    final String withoutComments = source.replaceAll(
      RegExp(r'<!--[\s\S]*?-->'),
      '',
    );
    for (final Match m in RegExp(
      r'<style\b[^>]*>([\s\S]*?)</style\s*>',
      caseSensitive: false,
    ).allMatches(withoutComments)) {
      final String css = _stripCssComments(m.group(1)!);
      // 有 @media / @supports 之类块级 at-rule：嵌套作用域不展开，里面的 fill 当不透明规则。
      final bool hasAtBlock = RegExp(r'@[\w-]+[^;{]*\{').hasMatch(css);
      for (final Match rule in RegExp(
        r'([^{}]+)\{([^{}]*)\}',
      ).allMatches(css)) {
        final String declarations = rule.group(2)!;
        final bool declaresFill = RegExp(
          r'(^|[;\s])fill\s*:',
          caseSensitive: false,
        ).hasMatch(declarations);
        if (!declaresFill) continue;
        if (hasAtBlock) {
          _opaqueFillRule = true;
          continue;
        }
        for (final String rawSelector in rule.group(1)!.split(',')) {
          final String selector = rawSelector.trim();
          final Match? simple = _simpleSelector.firstMatch(selector);
          if (selector.isEmpty || simple == null) {
            _opaqueFillRule = true;
            continue;
          }
          final String parts = simple.group(2) ?? '';
          final Set<String> classes = <String>{};
          String? id;
          for (final Match p in RegExp(r'([.#])([\w-]+)').allMatches(parts)) {
            if (p.group(1) == '.') {
              classes.add(p.group(2)!);
            } else {
              id = p.group(2);
            }
          }
          _fillRules.add(
            _SimpleRule(simple.group(1)?.toLowerCase(), classes, id),
          );
        }
      }
    }
  }

  /// 逐段扫描并改写；返回改写后的全文（判定结果在字段里）。
  String? _rewrite() {
    final StringBuffer out = StringBuffer();
    final List<_Frame> stack = <_Frame>[];
    bool sawRoot = false;
    int i = 0;
    final int n = source.length;
    while (i < n) {
      final int lt = source.indexOf('<', i);
      if (lt < 0) {
        out.write(source.substring(i));
        break;
      }
      out.write(source.substring(i, lt));
      if (source.startsWith('<!--', lt)) {
        final int end = source.indexOf('-->', lt + 4);
        if (end < 0) return null;
        out.write(source.substring(lt, end + 3));
        i = end + 3;
        continue;
      }
      if (source.startsWith('<![CDATA[', lt)) {
        final int end = source.indexOf(']]>', lt);
        if (end < 0) return null;
        out.write(source.substring(lt, end + 3));
        i = end + 3;
        continue;
      }
      if (source.startsWith('<?', lt)) {
        final int end = source.indexOf('?>', lt);
        if (end < 0) return null;
        out.write(source.substring(lt, end + 2));
        i = end + 2;
        continue;
      }
      if (source.startsWith('<!', lt)) {
        final int end = source.indexOf('>', lt);
        if (end < 0) return null;
        out.write(source.substring(lt, end + 1));
        i = end + 1;
        continue;
      }
      final int gt = _tagEnd(lt);
      if (gt < 0) return null;
      final String tag = source.substring(lt, gt + 1);
      i = gt + 1;
      if (tag.startsWith('</')) {
        if (stack.isNotEmpty) stack.removeLast();
        out.write(tag);
        continue;
      }
      final Match? nameMatch = RegExp(r'^<([^\s/>]+)').firstMatch(tag);
      if (nameMatch == null) return null;
      String name = nameMatch.group(1)!.toLowerCase();
      final int colon = name.indexOf(':');
      if (colon >= 0) name = name.substring(colon + 1);
      if (_rejectElements.contains(name)) {
        _rejected = true;
        return null;
      }
      final bool selfClosing = tag.endsWith('/>');
      final _Frame? parent = stack.isEmpty ? null : stack.last;
      final bool isRoot = !sawRoot && name == 'svg';
      if (name == 'svg') sawRoot = true;

      String rewritten = _rewriteTag(tag, name, parent, stack, isRoot);
      if (_rejected) return null;
      if (isRoot) rewritten = _withRootInk(rewritten);
      out.write(rewritten);

      if (name == 'style' && !selfClosing) {
        final int close = source.toLowerCase().indexOf('</style', i);
        if (close < 0) return null;
        out.write(_rewriteCss(source.substring(i, close)));
        i = close;
        continue; // </style> 走闭合标签分支出栈
      }
    }
    if (!sawRoot) return null;
    return out.toString();
  }

  /// `<` 在 [start] 的标签的结束 `>` 位置（跳过引号内的 `>`）。
  int _tagEnd(int start) {
    String? quote;
    for (int k = start + 1; k < source.length; k++) {
      final String c = source[k];
      if (quote != null) {
        if (c == quote) quote = null;
      } else if (c == '"' || c == "'") {
        quote = c;
      } else if (c == '>') {
        return k;
      }
    }
    return -1;
  }

  String _rewriteTag(
    String tag,
    String name,
    _Frame? parent,
    List<_Frame> stack,
    bool isRoot,
  ) {
    bool ownFill = false;
    Set<String> classes = <String>{};
    String? id;
    final String rewritten = tag.replaceAllMapped(_tagAttr, (Match m) {
      final String attr = m.group(1)!.toLowerCase();
      final String quoted = m.group(3)!;
      final String quote = quoted.startsWith('"') || quoted.startsWith("'")
          ? quoted[0]
          : '';
      final String value = quote.isEmpty
          ? quoted
          : quoted.substring(1, quoted.length - 1);
      if (attr == 'class') {
        classes = value
            .split(RegExp(r'\s+'))
            .where((String s) => s.isNotEmpty)
            .toSet();
        return m.group(0)!;
      }
      if (attr == 'id') {
        id = value;
        return m.group(0)!;
      }
      if (attr == 'style') {
        if (RegExp(
          r'(^|[;\s])fill\s*:',
          caseSensitive: false,
        ).hasMatch(value)) {
          ownFill = true;
        }
        return '${m.group(1)}${m.group(2)}$quote${_rewriteCss(value)}$quote';
      }
      if (!_colorProperties.contains(attr)) return m.group(0)!;
      if (attr == 'fill') ownFill = true;
      final String? replaced = _recolorValue(attr, value);
      if (replaced == null) return m.group(0)!;
      return '${m.group(1)}${m.group(2)}$quote$replaced$quote';
    });
    if (!ownFill) {
      for (final _SimpleRule rule in _fillRules) {
        if (rule.matches(name, classes, id)) {
          ownFill = true;
          break;
        }
      }
    }
    final bool inClipPath = (parent?.inClipPath ?? false) || name == 'clippath';
    final bool hasFill = ownFill || (parent?.hasFill ?? false);
    if (_filledShapes.contains(name) && !hasFill && !inClipPath) {
      // 没有任何 fill 来源：画成缺省黑（解析不了的 fill 规则在 [run] 入口已整张放弃）。
      _usesDefaultFill = true;
    }
    if (!tag.endsWith('/>')) {
      stack.add(_Frame(name: name, hasFill: hasFill, inClipPath: inClipPath));
    }
    return rewritten;
  }

  /// 记录一个颜色取值并给出改写后的值（无需改写返回 null）。
  String? _recolorValue(String property, String value) {
    if (property == 'color') _declaresColorProperty = true;
    final _Paint paint = _parsePaint(value);
    switch (paint) {
      case _NoPaint():
        return null;
      case _CurrentColor():
        _usesCurrentColor = true;
        return null;
      case _Unpaintable():
        _rejected = true;
        return null;
      case _SolidPaint(:final String key, :final double alpha):
        _colors.add(key);
        final bool important = value.toLowerCase().contains('!important');
        return '${_inkValue(ink, alpha)}${important ? ' !important' : ''}';
    }
  }

  String _rewriteCss(String css) {
    return css.replaceAllMapped(_cssColorDecl, (Match m) {
      final String value = m.group(4)!;
      final String? replaced = _recolorValue(m.group(2)!.toLowerCase(), value);
      if (replaced == null) return m.group(0)!;
      // 保留值后面的空白（声明末尾到 `;` / `}` 之间）。
      final String trailing = RegExp(r'\s*$').stringMatch(value) ?? '';
      return '${m.group(1)}${m.group(2)}${m.group(3)}$replaced$trailing';
    });
  }

  /// 根 `<svg>` 补 `fill` / `color`：缺省黑的形状与 `currentColor` 都改走 ink。已有的
  /// 同名属性在属性改写里已经换过，这里只补缺。
  String _withRootInk(String tag) {
    final Set<String> present = <String>{
      for (final Match m in _tagAttr.allMatches(tag)) m.group(1)!.toLowerCase(),
    };
    final StringBuffer extra = StringBuffer();
    if (!present.contains('fill')) extra.write(' fill="#$ink"');
    if (!present.contains('color')) extra.write(' color="#$ink"');
    if (extra.isEmpty) return tag;
    final int insertAt = tag.endsWith('/>') ? tag.length - 2 : tag.length - 1;
    return '${tag.substring(0, insertAt)}$extra${tag.substring(insertAt)}';
  }
}
