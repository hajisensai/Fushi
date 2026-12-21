import 'dart:convert';

import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:material_ui/material_ui.dart';

/// 将 [DictionarySearchResult]（Yomitan 结构化 JSON、MDX HTML+CSS+JS、DSL、StarDict、
/// 汉字词典结果）装配成可供 `fushi-layout` 交互渲染的自包含 HTML5 文档。
///
/// 所有词典内资源路径均统一规范化为包相对键 `dict/<urlEncodedDictName>/<assetPath>`，
/// 由 [DictionaryPopupLayoutView] 的包资源回调经 `DictionaryPopupResourceSource` 或
/// `FushiDicts.instance.getMediaFile` 按需供给；`sound://` 与 `entry://` 链接原样保留，
/// 交由 `FlSession.activate` 触发音频播放与嵌套查词。
class DictionaryPopupHtmlBuilder {
  DictionaryPopupHtmlBuilder._();

  static const HtmlEscape _esc = HtmlEscape(HtmlEscapeMode.element);
  static const HtmlEscape _attrEsc = HtmlEscape(HtmlEscapeMode.attribute);

  /// 构造完整 HTML5 弹窗文档。
  static String build({
    required DictionarySearchResult result,
    required ColorScheme colorScheme,
    required double fontSizePx,
    Map<String, String> dictionaryStyles = const <String, String>{},
    Map<String, String> dictionaryDisplayNames = const <String, String>{},
    String? defaultLang,
    String? customFontFamily,
  }) {
    final String bg = _hex(colorScheme.surface);
    final String fg = _hex(colorScheme.onSurface);
    final String muted = _hex(colorScheme.onSurfaceVariant);
    final String border = _hex(colorScheme.outlineVariant);
    final String tagBg = _hex(colorScheme.secondaryContainer);
    final String accent = _hex(colorScheme.primary);

    final StringBuffer css = StringBuffer('''
:root, html, body {
  margin: 0;
  padding: 0;
  background-color: $bg;
  color: $fg;
  font-size: ${fontSizePx.toStringAsFixed(1)}px;
  line-height: 1.55;
  ${customFontFamily != null && customFontFamily.isNotEmpty ? 'font-family: $customFontFamily, sans-serif;' : ''}
}
body {
  padding: 10px 12px 16px 12px;
  box-sizing: border-box;
  overflow-wrap: break-word;
}
.fl-entry {
  padding: 8px 0 10px 0;
  border-bottom: 1px solid $border;
}
.fl-entry:last-child {
  border-bottom: none;
}
.fl-head {
  display: flex;
  flex-wrap: wrap;
  align-items: baseline;
  gap: 6px;
  margin-bottom: 6px;
}
.fl-word {
  font-size: 1.35em;
  font-weight: 700;
  color: $fg;
}
.fl-reading {
  font-size: 0.92em;
  color: $muted;
}
.fl-badges {
  display: flex;
  flex-wrap: wrap;
  gap: 4px;
  margin-bottom: 6px;
}
.fl-badge {
  display: inline-block;
  padding: 1px 6px;
  border-radius: 4px;
  font-size: 0.76em;
  background-color: $tagBg;
  color: $muted;
}
.fl-dict-section {
  margin: 6px 0;
}
.fl-dict-name {
  display: inline-block;
  padding: 1px 6px;
  border-radius: 4px;
  font-size: 0.78em;
  font-weight: 600;
  background-color: $tagBg;
  color: $accent;
  margin-bottom: 4px;
}
.fl-gloss {
  margin: 4px 0 6px 0;
}
.fl-gloss img, .fl-gloss svg {
  max-width: 100%;
  height: auto;
  vertical-align: middle;
}
.fl-gloss table {
  border-collapse: collapse;
  max-width: 100%;
  margin: 4px 0;
}
.fl-gloss th, .fl-gloss td {
  border: 1px solid $border;
  padding: 3px 6px;
  vertical-align: top;
}
.fl-gloss a {
  color: $accent;
}
.fl-gloss ul, .fl-gloss ol {
  margin: 4px 0;
  padding-inline-start: 1.4em;
}
.fl-kanji-card {
  padding: 8px 0;
  border-top: 1px solid $border;
}
.fl-kanji-char {
  font-size: 2em;
  font-weight: 700;
  margin-inline-end: 8px;
}
''');

    final Set<String> activeDicts = <String>{
      for (final DictionaryEntry e in result.entries) e.dictionaryName,
    };
    for (final String dictName in activeDicts) {
      final String? rawCss = dictionaryStyles[dictName];
      if (rawCss != null && rawCss.trim().isNotEmpty) {
        css.writeln('\n/* dict: $dictName */');
        css.writeln(rawCss);
      }
    }

    final StringBuffer body = StringBuffer();
    final List<_PopupGroup> groups = _groupEntries(result.entries);

    for (final _PopupGroup g in groups) {
      body.writeln('<article class="fl-entry">');
      body.write('<header class="fl-head">');
      body.write('<span class="fl-word">${_esc.convert(g.expression)}</span>');
      if (g.reading.isNotEmpty && g.reading != g.expression) {
        body.write(
          '<span class="fl-reading">${_esc.convert(g.reading)}</span>',
        );
      }
      body.writeln('</header>');

      if (g.deinflectionLabels.isNotEmpty || g.pitchLabels.isNotEmpty) {
        body.write('<div class="fl-badges">');
        for (final String label in g.deinflectionLabels) {
          body.write('<span class="fl-badge">${_esc.convert(label)}</span>');
        }
        for (final String pitch in g.pitchLabels) {
          body.write('<span class="fl-badge">${_esc.convert(pitch)}</span>');
        }
        body.writeln('</div>');
      }

      final Map<String, List<DictionaryEntry>> byDict =
          <String, List<DictionaryEntry>>{};
      for (final DictionaryEntry entry in g.entries) {
        byDict
            .putIfAbsent(entry.dictionaryName, () => <DictionaryEntry>[])
            .add(entry);
      }

      for (final MapEntry<String, List<DictionaryEntry>> d in byDict.entries) {
        final String dictName = d.key;
        final String displayName = dictionaryDisplayNames[dictName] ?? dictName;
        body.writeln(
          '<section class="fl-dict-section fl-dict" data-dict="${_attrEsc.convert(dictName)}">',
        );
        body.writeln(
          '<div class="fl-dict-name">${_esc.convert(displayName)}</div>',
        );
        for (final DictionaryEntry entry in d.value) {
          body.write('<div class="fl-gloss">');
          body.write(_renderMeaning(entry.meaning, dictName));
          body.writeln('</div>');
        }
        body.writeln('</section>');
      }
      body.writeln('</article>');
    }

    for (final FushiKanjiResult kanji in result.kanjiResults) {
      body.writeln('<section class="fl-kanji-card">');
      body.write(
        '<span class="fl-kanji-char">${_esc.convert(kanji.character)}</span>',
      );
      if (kanji.onyomi.isNotEmpty) {
        body.write(
          '<span class="fl-badge">音 ${_esc.convert(kanji.onyomi)}</span> ',
        );
      }
      if (kanji.kunyomi.isNotEmpty) {
        body.write(
          '<span class="fl-badge">訓 ${_esc.convert(kanji.kunyomi)}</span>',
        );
      }
      if (kanji.meanings.isNotEmpty) {
        body.write('<p>${_esc.convert(kanji.meanings.join('; '))}</p>');
      }
      body.writeln('</section>');
    }

    final String langAttr = defaultLang != null && defaultLang.isNotEmpty
        ? ' lang="${_attrEsc.convert(defaultLang)}"'
        : '';
    return '''<!doctype html>
<html$langAttr>
<head>
<meta charset="utf-8">
<style>
${css.toString()}
</style>
</head>
<body>
${body.toString()}
</body>
</html>''';
  }

  static String _renderMeaning(String meaning, String dictName) {
    final String trimmed = meaning.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.startsWith('[') || trimmed.startsWith('{')) {
      try {
        final dynamic decoded = jsonDecode(trimmed);
        return _renderStructured(decoded, dictName);
      } catch (_) {}
    }
    if (trimmed.contains('<') && trimmed.contains('>')) {
      return _rewriteMdxResourceUrls(trimmed, dictName);
    }
    return _esc.convert(trimmed).replaceAll('\n', '<br>');
  }

  static String _renderStructured(dynamic node, String dictName) {
    if (node == null) return '';
    if (node is String) {
      if (node.contains('<') && node.contains('>')) {
        return _rewriteMdxResourceUrls(node, dictName);
      }
      return _esc.convert(node).replaceAll('\n', '<br>');
    }
    if (node is List) {
      return node.map((dynamic e) => _renderStructured(e, dictName)).join();
    }
    if (node is Map) {
      final String? type = node['type']?.toString();
      if (type == 'structured-content') {
        return _renderStructured(node['content'], dictName);
      }
      if (type == 'html' || node.containsKey('html')) {
        final String raw = (node['html'] ?? node['content'] ?? '').toString();
        return _rewriteMdxResourceUrls(raw, dictName);
      }
      if (type == 'image' || node['tag'] == 'img') {
        final String path = (node['path'] ?? node['src'] ?? '').toString();
        final String alt = (node['alt'] ?? node['description'] ?? '')
            .toString();
        if (path.isEmpty) return _esc.convert(alt);
        final String url = _dictAssetUrl(dictName, path);
        final StringBuffer attrs = StringBuffer(
          'src="${_attrEsc.convert(url)}" alt="${_attrEsc.convert(alt)}"',
        );
        if (node['width'] != null) {
          attrs.write(' width="${_attrEsc.convert(node['width'].toString())}"');
        }
        if (node['height'] != null) {
          attrs.write(
            ' height="${_attrEsc.convert(node['height'].toString())}"',
          );
        }
        return '<img $attrs>';
      }
      final String? rawTag = node['tag']?.toString().toLowerCase();
      final String inner = _renderStructured(node['content'], dictName);
      if (rawTag == null || rawTag.isEmpty) return inner;
      if (!_kAllowedStructuredTags.contains(rawTag)) return inner;
      if (rawTag == 'br' || rawTag == 'hr') return '<$rawTag>';

      final StringBuffer attrs = StringBuffer();
      final dynamic style = node['style'];
      if (style is Map && style.isNotEmpty) {
        final String inlineCss = _styleMapToCss(style);
        if (inlineCss.isNotEmpty) {
          attrs.write(' style="${_attrEsc.convert(inlineCss)}"');
        }
      }
      if (rawTag == 'a' && node['href'] != null) {
        final String href = _rewriteSingleUrl(
          node['href'].toString(),
          dictName,
        );
        attrs.write(' href="${_attrEsc.convert(href)}"');
      }
      if (node['lang'] != null) {
        attrs.write(' lang="${_attrEsc.convert(node['lang'].toString())}"');
      }
      if (rawTag == 'td' || rawTag == 'th') {
        if (node['colSpan'] != null) {
          attrs.write(
            ' colspan="${_attrEsc.convert(node['colSpan'].toString())}"',
          );
        }
        if (node['rowSpan'] != null) {
          attrs.write(
            ' rowspan="${_attrEsc.convert(node['rowSpan'].toString())}"',
          );
        }
      }
      return '<$rawTag$attrs>$inner</$rawTag>';
    }
    return _esc.convert(node.toString());
  }

  static String _styleMapToCss(Map<dynamic, dynamic> style) {
    final StringBuffer sb = StringBuffer();
    for (final MapEntry<dynamic, dynamic> e in style.entries) {
      final String key = _camelToKebab(e.key.toString());
      final String val = e.value?.toString() ?? '';
      if (key.isEmpty || val.isEmpty) continue;
      sb.write('$key:$val;');
    }
    return sb.toString();
  }

  static String _camelToKebab(String input) {
    return input.replaceAllMapped(
      RegExp(r'[A-Z]'),
      (Match m) => '-${m.group(0)!.toLowerCase()}',
    );
  }

  static String _rewriteMdxResourceUrls(String rawHtml, String dictName) {
    return rawHtml.replaceAllMapped(
      RegExp(
        r'''\b(src|href)\s*=\s*(?:"([^"]*)"|'([^']*)')''',
        caseSensitive: false,
      ),
      (Match m) {
        final String attr = m.group(1)!;
        final String url = (m.group(2) ?? m.group(3) ?? '').trim();
        final String rewritten = _rewriteSingleUrl(url, dictName);
        return '$attr="${_attrEsc.convert(rewritten)}"';
      },
    );
  }

  static String _rewriteSingleUrl(String url, String dictName) {
    if (url.isEmpty) return url;
    final String lower = url.toLowerCase();
    if (lower.startsWith('sound://') ||
        lower.startsWith('entry://') ||
        lower.startsWith('data:') ||
        lower.startsWith('#') ||
        lower.startsWith('http://') ||
        lower.startsWith('https://')) {
      return url;
    }
    String rel = url;
    if (lower.startsWith('dictmedia://')) {
      rel = url.substring('dictmedia://'.length);
    } else if (lower.startsWith('image://')) {
      rel = url.substring('image://'.length);
    } else if (lower.startsWith('file://')) {
      rel = url.substring('file://'.length);
    }
    rel = rel.replaceAll('\\', '/');
    while (rel.startsWith('/')) {
      rel = rel.substring(1);
    }
    return _dictAssetUrl(dictName, rel);
  }

  static String _dictAssetUrl(String dictName, String assetPath) {
    final String clean = assetPath
        .replaceAll('\\', '/')
        .replaceFirst(RegExp(r'^/+'), '');
    return 'dict/${Uri.encodeComponent(dictName)}/$clean';
  }

  /// 解析包资源键 `dict/<encodedDictName>/<assetPath>` 回 `(dictName, assetPath)`。
  static ({String dictName, String assetPath})? parseDictAssetKey(String key) {
    final String norm = key
        .replaceAll('\\', '/')
        .replaceFirst(RegExp(r'^/+'), '');
    if (!norm.startsWith('dict/')) return null;
    final String rest = norm.substring('dict/'.length);
    final int slash = rest.indexOf('/');
    if (slash <= 0 || slash + 1 >= rest.length) return null;
    try {
      final String dictName = Uri.decodeComponent(rest.substring(0, slash));
      final String assetPath = rest.substring(slash + 1);
      if (dictName.isEmpty || assetPath.isEmpty) return null;
      return (dictName: dictName, assetPath: assetPath);
    } catch (_) {
      return null;
    }
  }

  static List<_PopupGroup> _groupEntries(List<DictionaryEntry> entries) {
    final Map<String, _PopupGroup> map = <String, _PopupGroup>{};
    for (final DictionaryEntry e in entries) {
      final String effectiveReading = e.reading.isEmpty ? e.word : e.reading;
      final String key = '${e.word}\n$effectiveReading';
      final _PopupGroup g = map.putIfAbsent(
        key,
        () => _PopupGroup(expression: e.word, reading: e.reading),
      );
      g.entries.add(e);
      if (e.extra.isNotEmpty) {
        try {
          final Map<String, dynamic> extra =
              jsonDecode(e.extra) as Map<String, dynamic>;
          final List<DeinflectionTag> tags = deinflectionTagsFromExtra(extra);
          for (final DeinflectionTag t in tags) {
            if (!g.deinflectionLabels.contains(t.name)) {
              g.deinflectionLabels.add(t.name);
            }
          }
          final dynamic pitches = extra['pitches'];
          if (pitches is List) {
            for (final dynamic p in pitches) {
              if (p is Map && p['position'] != null) {
                final String label = '[${p['position']}]';
                if (!g.pitchLabels.contains(label)) g.pitchLabels.add(label);
              }
            }
          }
        } catch (_) {}
      }
    }
    return map.values.toList();
  }

  static String _hex(Color c) {
    final int r = (c.r * 255.0).round().clamp(0, 255);
    final int g = (c.g * 255.0).round().clamp(0, 255);
    final int b = (c.b * 255.0).round().clamp(0, 255);
    return '#${r.toRadixString(16).padLeft(2, '0')}'
        '${g.toRadixString(16).padLeft(2, '0')}'
        '${b.toRadixString(16).padLeft(2, '0')}';
  }

  static const Set<String> _kAllowedStructuredTags = <String>{
    'span',
    'div',
    'p',
    'br',
    'hr',
    'ruby',
    'rt',
    'rp',
    'rtc',
    'table',
    'thead',
    'tbody',
    'tfoot',
    'tr',
    'td',
    'th',
    'ol',
    'ul',
    'li',
    'dl',
    'dt',
    'dd',
    'a',
    'b',
    'strong',
    'i',
    'em',
    'u',
    's',
    'sub',
    'sup',
    'small',
    'blockquote',
    'pre',
    'code',
    'details',
    'summary',
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
  };
}

class _PopupGroup {
  _PopupGroup({required this.expression, required this.reading});

  final String expression;
  final String reading;
  final List<DictionaryEntry> entries = <DictionaryEntry>[];
  final List<String> deinflectionLabels = <String>[];
  final List<String> pitchLabels = <String>[];
}
