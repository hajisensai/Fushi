import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:characters/characters.dart';
import 'package:fushi_engine/epub/epub_book.dart' show EpubBook;
import 'package:fushi_engine/epub/epub_importer.dart' show EpubImporter;
import 'package:fushi_engine/epub/xhtml_tree.dart';
import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:html/dom.dart' as dom;
import 'package:xml/xml.dart' as xml;
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:fushi_engine/media/audiobook/text_chapter_detector.dart';
import 'package:fushi_engine/media/audiobook/text_chapter_preview.dart';
import 'package:fushi_engine/media/audiobook/text_chapter_rule_resolver.dart';
import 'package:fushi_engine/media/import/generated_book_language.dart';
// 调用方都要组语言证据，跟着本库一起出去。
export 'package:fushi_engine/media/import/generated_book_language.dart'
    show BookLanguageEvidence;
// 调用方都要说清怎么分章，同样跟着本库出去。
export 'package:fushi_engine/media/audiobook/text_chapter_detector.dart'
    show TextChapterFormat, TextChapterRule;
export 'package:fushi_engine/media/audiobook/text_chapter_rule_resolver.dart'
    show textChapterRuleFor;

/// Converts plain text files (TXT, HTML, MD, etc.) into valid EPUB 3 bytes
/// suitable for import via [EpubImporter].
///
/// Container assembly (ZIP/OPF/NCX/nav) is shared with [CuesToEpub] via
/// [EpubBuilder]; only the input parsing and chapter body generation live
/// here.
class TextToEpub {
  static const int kMaxCharsPerChapter = 30000;

  static const Set<String> supportedExtensions = {
    'txt',
    'html',
    'htm',
    'xhtml',
    'md',
    'markdown',
    'rst',
    'org',
    'csv',
    'tsv',
    'log',
    'json',
    'xml',
  };

  static bool isSupported(String path) {
    final ext = path.split('.').last.toLowerCase();
    return supportedExtensions.contains(ext);
  }

  /// Reads [file], detects encoding, converts content to EPUB bytes.
  ///
  /// 解码留在调用方 isolate（平台字符集检测器只装配在主 isolate；超过 8 KB 的
  /// 本地编码解码自己会进后台 isolate），切章 + XHTML 拼装 + ZIP 压缩这段与输入
  /// 大小成正比的同步重活交给 [convertTextInBackground]，几 MB 的 TXT 导入时
  /// UI isolate 不再整段卡住。
  ///
  /// [language] 是调用方手上关于本书语言的证据（导入时用户选的 / 来源元数据），
  /// 必填：文件名上的语言标记在这里自动补进去，正文文字判定在 [convertText] 里做，
  /// 判不出就标「未知」（见 [resolveGeneratedBookLanguage]），绝不默认日语。
  ///
  /// [chapterRule] 决定怎么分章，没有写法可选的入库入口用 [textChapterRuleFor] 取；只对 `txt`
  /// 生效，随书写进 OPF。
  static Future<Uint8List> convert({
    required File file,
    required String title,
    required BookLanguageEvidence language,
    required TextChapterRule chapterRule,
    String? author,
  }) async {
    final String content = await readTextWithEncoding(file);
    final String ext = file.path.split('.').last.toLowerCase();
    return convertTextInBackground(
      content: content,
      title: title,
      language: language.withSourceFileName(file.path),
      chapterRule: chapterRule,
      author: author,
      extension: ext,
    );
  }

  /// 自定义正则最多跑多久。比预览宽：预览通过了的，不能因为这一刻机器忙就导入失败。
  static const Duration patternTimeout = Duration(seconds: 30);

  /// [convertText] 放到一次性后台 isolate 里跑。输出与 [convertText] 逐字节
  /// 相同（同一个函数），产物经 `Isolate.exit` 交回、不再复制一遍。
  ///
  /// 所有入库入口（app / CLI / 服务端）都经这里。自定义正则可能是随外来书包进库的，
  /// 先放进可以杀掉的 isolate 认标题，超过 [timeout] 抛
  /// [TextChapterPatternTooSlowException]，不改用别的写法。
  static Future<Uint8List> convertTextInBackground({
    required String content,
    required String title,
    required BookLanguageEvidence language,
    required TextChapterRule chapterRule,
    String? author,
    String extension = 'txt',
    Duration timeout = patternTimeout,
  }) async {
    final List<TextHeading>? headings =
        extension.toLowerCase() == 'txt' &&
            chapterRule.format == TextChapterFormat.custom
        ? await _customHeadings(content, chapterRule, timeout)
        : null;
    return _convertInIsolate(
      content: content,
      title: title,
      language: language,
      chapterRule: chapterRule,
      author: author,
      extension: extension,
      headings: headings,
    );
  }

  static Future<List<TextHeading>> _customHeadings(
    String content,
    TextChapterRule rule,
    Duration timeout,
  ) async {
    try {
      return await previewTextHeadings(content, rule: rule, timeout: timeout);
    } on TimeoutException {
      throw TextChapterPatternTooSlowException(rule.pattern, timeout);
    }
  }

  static Future<Uint8List> _convertInIsolate({
    required String content,
    required String title,
    required BookLanguageEvidence language,
    required TextChapterRule chapterRule,
    required String? author,
    required String extension,
    required List<TextHeading>? headings,
  }) => runIsolateWithRoots<Uint8List>(
    () => convertText(
      content: content,
      title: title,
      language: language,
      chapterRule: chapterRule,
      author: author,
      extension: extension,
      headings: headings,
    ),
    debugName: 'TextToEpub.convert',
  );

  /// Converts in-memory [content] (already decoded, e.g. pasted from the
  /// clipboard) to EPUB bytes. [extension] picks the parser exactly like the
  /// file path's extension does in [convert] (`txt` = plain text paragraphs).
  ///
  /// The book language comes from [resolveGeneratedBookLanguage] over
  /// [language] plus the text itself; it lands in the OPF `dc:language` and on
  /// every document's root element.
  ///
  /// [headings] 是已经按 [chapterRule] 认好的标题；不给就在这里认，自定义正则停不下来时
  /// 会卡住调用方，入库走 [convertTextInBackground]。
  static Uint8List convertText({
    required String content,
    required String title,
    required BookLanguageEvidence language,
    required TextChapterRule chapterRule,
    String? author,
    String extension = 'txt',
    List<TextHeading>? headings,
  }) {
    final String ext = extension.toLowerCase();
    final Map<String, String> metadata = <String, String>{
      if (ext == 'txt') kTextChapterRuleMetaName: chapterRule.encode(),
    };
    if (ext == 'txt') {
      final List<String> lines = textBookLines(content);
      final List<TextHeading> found =
          headings ?? detectTextHeadings(lines, rule: chapterRule);
      if (found.isNotEmpty) {
        return _assembleSections(
          sections: _sectionsOf(lines, found, bookTitle: title),
          title: title,
          language: language,
          author: author,
          metadata: metadata,
        );
      }
    }

    final List<XhtmlNode> blocks = _parseBlocks(content, ext);
    // Sample the parsed body, never the source: an HTML head full of CSS /
    // scripts would drown the text.
    final String? bookLanguage = resolveGeneratedBookLanguage(
      language,
      sampleText: xhtmlReadableText(blocks),
    );
    final List<String> chapters = _packChapters(blocks);

    final List<String> chapterXhtmls = <String>[
      for (int i = 0; i < chapters.length; i++)
        _chapterXhtml(
          label: chapters.length > 1 ? 'Chapter ${i + 1}' : title,
          bodyHtml: chapters[i],
          language: bookLanguage,
        ),
    ];

    return EpubBuilder.assemble(
      title: title,
      author: author,
      uidPrefix: _kUidPrefix,
      language: bookLanguage,
      chapterXhtmls: chapterXhtmls,
      metadata: metadata,
    );
  }

  static const String _kUidPrefix = 'fushi-text-';

  // ── Detected chapters ─────────────────────────────────────────────────────

  /// 按 [headings] 把 [lines] 切成一节一节：标题行成为节首的 `<h1>`（卷）/ `<h2>`
  /// （章），原文一字不丢。第一处标题之前的文字（文案、作者、标签）自成一节，目录里
  /// 用书名 [bookTitle]。
  static List<_TextSection> _sectionsOf(
    List<String> lines,
    List<TextHeading> headings, {
    required String bookTitle,
  }) {
    List<XhtmlNode> body(int from, int to) =>
        _plainTextBlocks(lines.sublist(from, to).join('\n'));

    final List<XhtmlNode> preamble = body(0, headings.first.line);
    return <_TextSection>[
      if (preamble.isNotEmpty)
        (title: bookTitle, level: null, blocks: preamble),
      for (int i = 0; i < headings.length; i++)
        (
          title: headings[i].title,
          level: headings[i].level,
          blocks: <XhtmlNode>[
            _headingBlock(headings[i], lines[headings[i].line].trim()),
            ...body(
              headings[i].line + 1,
              i + 1 < headings.length ? headings[i + 1].line : lines.length,
            ),
          ],
        ),
    ];
  }

  static XhtmlElement _headingBlock(TextHeading heading, String text) {
    final String tag = heading.level == TextHeadingLevel.volume ? 'h1' : 'h2';
    return XhtmlElement('<$tag>', '</$tag>\n', <XhtmlNode>[XhtmlText(text)]);
  }

  /// 每节至少一个 spine 文档；超过 [kMaxCharsPerChapter] 的节照旧切成几个，目录只
  /// 指向第一个。卷之后的章挂在该卷名下。
  static Uint8List _assembleSections({
    required List<_TextSection> sections,
    required String title,
    required BookLanguageEvidence language,
    required String? author,
    required Map<String, String> metadata,
  }) {
    final String? bookLanguage = resolveGeneratedBookLanguage(
      language,
      sampleText: xhtmlReadableText(<XhtmlNode>[
        for (final _TextSection s in sections) ...s.blocks,
      ]),
    );
    final List<EpubManifestItem> documents = <EpubManifestItem>[];
    final List<EpubTocEntry> toc = <EpubTocEntry>[];
    List<EpubTocEntry> siblings = toc;
    for (final _TextSection section in sections) {
      final String href = textSectionHref(documents.length + 1);
      for (final String bodyHtml in _packChapters(section.blocks)) {
        final int number = documents.length + 1;
        documents.add(
          EpubManifestItem.xhtml(
            id: 'section-$number',
            href: textSectionHref(number),
            xhtml: _chapterXhtml(
              label: section.title,
              bodyHtml: bodyHtml,
              language: bookLanguage,
            ),
          ),
        );
      }
      if (section.level == TextHeadingLevel.volume) {
        siblings = <EpubTocEntry>[];
        toc.add(
          EpubTocEntry(title: section.title, href: href, children: siblings),
        );
      } else {
        siblings.add(EpubTocEntry(title: section.title, href: href));
      }
    }
    return EpubBuilder.assemblePackage(
      EpubPackage(
        identifier: '$_kUidPrefix${DateTime.now().millisecondsSinceEpoch}',
        title: title,
        languageTag: bookLanguage,
        author: author,
        metadata: metadata,
        manifest: documents,
        spine: <String>[for (final EpubManifestItem d in documents) d.id],
        toc: toc,
      ),
    );
  }

  // ── Content splitting ─────────────────────────────────────────────────────
  //
  // 三种输入（纯文本 / Markdown / HTML）先各自解析成同一棵小块树（[XhtmlNode]），
  // 再由同一个打包器 [_packInner] 按 [kMaxCharsPerChapter] 切章。切点优先级：
  // 块之间 > 块内的换行（`<br/>`，切点处的换行并入块边界、不留在块首）> 行内
  // 子节点之间 > 文本内的字素簇之间。超长块按原标签重新包成若干块，标签始终成对，
  // 每章都是良构 XHTML。旧实现只在 `<p` 前切，单换行 / 无换行的 TXT、Markdown
  // 以及只有一个巨大块的 HTML 都会整本落进一章（BUG-5069）。

  static List<XhtmlNode> _parseBlocks(String content, String ext) =>
      switch (ext) {
        'html' || 'htm' || 'xhtml' => _htmlBlocks(content),
        'md' || 'markdown' => _markdownBlocks(content),
        _ => _plainTextBlocks(content),
      };

  static List<String> _packChapters(List<XhtmlNode> blocks) {
    final List<String> chapters = _packInner(blocks, kMaxCharsPerChapter);
    return chapters.isEmpty ? <String>['<p></p>'] : chapters;
  }

  static String _stripBom(String text) =>
      text.startsWith('﻿') ? text.substring(1) : text;

  static String _normalizeNewlines(String text) =>
      text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

  /// 一段文字的若干行包成一个块：行与行之间是 `<br/>`。
  static XhtmlElement _lineBlock(
    String open,
    String close,
    List<String> lines,
  ) {
    final List<XhtmlNode> children = <XhtmlNode>[];
    for (int i = 0; i < lines.length; i++) {
      if (i > 0) children.add(const XhtmlAtom('<br/>', isLineBreak: true));
      children.add(XhtmlText(lines[i]));
    }
    return XhtmlElement(open, close, children);
  }

  static List<XhtmlNode> _plainTextBlocks(String text) {
    text = _stripBom(_normalizeNewlines(text));
    final List<XhtmlNode> blocks = <XhtmlNode>[];
    for (final String para in text.split(RegExp(r'\n{2,}'))) {
      final String trimmed = para.trim();
      if (trimmed.isEmpty) continue;
      // Preserve single newlines as <br/>
      blocks.add(_lineBlock('<p>', '</p>\n', trimmed.split('\n')));
    }
    return blocks;
  }

  static List<XhtmlNode> _markdownBlocks(String md) {
    md = _stripBom(_normalizeNewlines(md));
    final List<XhtmlNode> blocks = <XhtmlNode>[];
    final List<String> paraLines = <String>[];

    void flushPara() {
      if (paraLines.isEmpty) return;
      paraLines[0] = paraLines[0].trimLeft();
      paraLines[paraLines.length - 1] = paraLines.last.trimRight();
      blocks.add(_lineBlock('<p>', '</p>\n', List<String>.of(paraLines)));
      paraLines.clear();
    }

    final RegExp heading = RegExp(r'^(#{1,6})\s+(.+)$');
    for (final String line in md.split('\n')) {
      final RegExpMatch? hMatch = heading.firstMatch(line);
      if (hMatch != null) {
        flushPara();
        final int level = hMatch.group(1)!.length;
        blocks.add(
          XhtmlElement('<h$level>', '</h$level>\n', <XhtmlNode>[
            XhtmlText(hMatch.group(2)!),
          ]),
        );
        continue;
      }
      // Blank line = paragraph break
      if (line.trim().isEmpty) {
        flushPara();
        continue;
      }
      paraLines.add(line);
    }
    flushPara();
    return blocks;
  }

  /// HTML / XHTML 只取正文（body）内容。良构的（X）HTML 按 XML 解析，保住
  /// `<a id="x"/>` 这类非空元素自闭合的写法；不良构的再交给 HTML5 解析器
  /// （与浏览器同一套容错），两条路都重新序列化成良构 XHTML 再切章。两条路的
  /// 正文范围都按 HTML 的 body 规则定：`<body>`/`<head>` 标签可省略，XML 路径
  /// 由 [_xmlBodyNodes] 复刻 HTML5 树构建的隐含 body 判定（HBK-AUDIT-003）。
  static List<XhtmlNode> _htmlBlocks(String content) {
    content = _stripBom(content);
    final xml.XmlDocument? document = _tryParseXml(content);
    if (document != null) {
      return _trimEdgeWhitespace(<XhtmlNode>[
        for (final xml.XmlNode n in _xmlBodyNodes(document))
          ?xhtmlNodeFromXml(n),
      ]);
    }
    // 不良构输入同样可能带 kobo 式自闭合 <script/>：走章节解析入口先归一化，否则
    // HTML5 tokenizer 会把整个 <body> 吞成脚本文本（BUG-2017）。
    final dom.Element? body = EpubBook.parseChapterHtml(content).body;
    if (body == null) return const <XhtmlNode>[];
    return _trimEdgeWhitespace(<XhtmlNode>[
      for (final dom.Node n in body.nodes) ?xhtmlNodeFromDom(n),
    ]);
  }

  /// HTML 里只能出现在 head、且正文开始前遇到时归 head 的元素（HTML5 树构建
  /// 「in head」插入模式处理的元素）。正文开始后再出现的同名元素留在 body。
  static const Set<String> _headOnlyElements = <String>{
    'base', 'basefont', 'bgsound', 'link', 'meta', 'noframes', 'noscript', //
    'script', 'style', 'template', 'title',
  };

  /// HTML 的空白只有 ASCII 这 5 个（不是 Dart `trim` 认的全部 Unicode 空白）。
  static final RegExp _htmlSpaceOnly = RegExp(r'^[\t\n\f\r ]*$');

  /// 良构 XML 文档按 HTML5 树构建定 body 的规则取正文节点，与不良构输入走的
  /// HTML5 解析器结论一致：`<html>` / `<head>` / `<body>` 三个标签本身都不进
  /// 正文（可省略、可出现在「不该在」的位置），只看它们里面的节点按文档顺序
  /// 逐个判定——正文开始前，空白文本与 [_headOnlyElements] 归 head；首个非空白
  /// 文本、其他元素或 `<body>` 标签开始正文，此后的节点（含 `</body>` 之后、
  /// 中途 `<head>` 里的）全归正文。注释 / 处理指令 / doctype 从不进正文。
  static List<xml.XmlNode> _xmlBodyNodes(xml.XmlDocument document) {
    final List<xml.XmlNode> out = <xml.XmlNode>[];
    bool started = false;
    void visit(xml.XmlNode node) {
      if (node is xml.XmlElement) {
        final String name = node.name.local.toLowerCase();
        if (name == 'html' || name == 'head' || name == 'body') {
          if (name == 'body') started = true;
          node.children.forEach(visit);
          return;
        }
        if (!started && _headOnlyElements.contains(name)) return;
      } else if (node is xml.XmlText || node is xml.XmlCDATA) {
        if (!started && _htmlSpaceOnly.hasMatch(node.value!)) return;
      } else {
        return;
      }
      started = true;
      out.add(node);
    }

    document.children.forEach(visit);
    return out;
  }

  /// 输入是否良构 XML：是就返回文档，不是返回 null（由调用方改走 HTML5 解析）。
  /// [xml.XmlException] 在这里就是「不是良构 XML」这个判定结果本身。
  static xml.XmlDocument? _tryParseXml(String content) {
    try {
      return xml.XmlDocument.parse(
        content,
        entityMapping: const xml.XmlDefaultEntityMapping.html5(),
      );
    } on xml.XmlException {
      return null;
    }
  }

  /// 去掉 body 首尾纯空白文本节点（等价旧实现对 body 内容的 trim）。
  static List<XhtmlNode> _trimEdgeWhitespace(List<XhtmlNode> nodes) {
    bool blank(XhtmlNode n) => n is XhtmlText && n.text.trim().isEmpty;
    int start = 0;
    int end = nodes.length;
    while (start < end && blank(nodes[start])) {
      start++;
    }
    while (end > start && blank(nodes[end - 1])) {
      end--;
    }
    return nodes.sublist(start, end);
  }

  /// 把 [children] 打包成若干段内层 HTML，每段不超过 [budget] 个 UTF-16 码元
  /// （单个空元素本身超长时除外，它无法再切）。先按 `<br/>` 把子节点分成行，
  /// 整行装箱；落在切点上的 `<br/>` 丢弃（行尾由块 / 章边界承担，下一段不以
  /// `<br/>` 开头）。单行本身装不下时才在行内子节点之间切，子节点仍装不下就
  /// 递归切开它（元素按原标签重新包裹，文本按字素簇切）。
  static List<String> _packInner(List<XhtmlNode> children, int budget) {
    final List<List<XhtmlNode>> lines = <List<XhtmlNode>>[<XhtmlNode>[]];
    for (final XhtmlNode child in children) {
      if (child is XhtmlAtom && child.isLineBreak) {
        lines.add(<XhtmlNode>[]);
      } else {
        lines.last.add(child);
      }
    }

    final List<String> pieces = <String>[];
    final StringBuffer cur = StringBuffer();
    // 当前段里是否已经开始过一行：决定下一行前面要不要补回 `<br/>`。
    bool lineOpen = false;

    void flush() {
      if (cur.isNotEmpty) pieces.add(cur.toString());
      cur.clear();
      lineOpen = false;
    }

    void append(String html) {
      if (cur.isNotEmpty && cur.length + html.length > budget) {
        pieces.add(cur.toString());
        cur.clear();
      }
      cur.write(html);
    }

    for (final List<XhtmlNode> line in lines) {
      final int lineLength = line.fold<int>(
        0,
        (int sum, XhtmlNode n) => sum + n.html.length,
      );
      final String sep = lineOpen ? '<br/>' : '';
      if (cur.length + sep.length + lineLength > budget) {
        flush();
      } else {
        cur.write(sep);
      }
      // 切点之后紧跟的空行（连续 `<br/>`）也并入边界，段首不留空行。
      if (lineLength == 0 && cur.isEmpty && pieces.isNotEmpty) continue;
      lineOpen = true;
      if (cur.length + lineLength <= budget) {
        for (final XhtmlNode n in line) {
          cur.write(n.html);
        }
        continue;
      }
      // 单行超过整段预算：在行内子节点之间切，必要时递归切开子节点。
      for (final XhtmlNode n in line) {
        if (n.html.length <= budget) {
          append(n.html);
        } else {
          _splitNode(n, budget).forEach(append);
        }
      }
    }
    flush();
    return pieces;
  }

  /// 把单个超长节点切成若干段，每段不超过 [budget]（空元素无法切，原样返回）。
  static List<String> _splitNode(XhtmlNode node, int budget) {
    switch (node) {
      case final XhtmlAtom atom:
        return <String>[atom.html];
      case final XhtmlText text:
        final List<String> pieces = <String>[];
        final StringBuffer cur = StringBuffer();
        for (final String cluster in text.text.characters) {
          final String escaped = _esc(cluster);
          if (cur.isNotEmpty && cur.length + escaped.length > budget) {
            pieces.add(cur.toString());
            cur.clear();
          }
          cur.write(escaped);
        }
        if (cur.isNotEmpty) pieces.add(cur.toString());
        return pieces;
      case final XhtmlElement element:
        final int inner = budget - element.open.length - element.close.length;
        if (inner <= 0) return <String>[element.html];
        return <String>[
          for (final String piece in _packInner(element.children, inner))
            '${element.open}$piece${element.close}',
        ];
    }
  }

  // ── Chapter XHTML (pre-rendered body; unique to this converter) ───────────

  static String _chapterXhtml({
    required String label,
    required String bodyHtml,
    required String? language,
  }) {
    return '<?xml version="1.0" encoding="utf-8"?>\n'
        '<!DOCTYPE html>\n'
        '<html xmlns="http://www.w3.org/1999/xhtml"'
        '${EpubBuilder.languageAttributes(language)}>\n'
        '<head>\n'
        '  <meta charset="utf-8"/>\n'
        '  <title>${_esc(label)}</title>\n'
        '  <style type="text/css">body{margin:1em 1.5em;line-height:1.8;}p{margin:0.5em 0;}</style>\n'
        '</head>\n'
        '<body>\n'
        '$bodyHtml'
        '</body>\n'
        '</html>\n';
  }

  static String _esc(String s) => EpubBuilder.escXml(s);
}

/// 识别出章节的 TXT 里的一节；[level] 为 null = 第一处标题之前的文字。
typedef _TextSection = ({
  String title,
  TextHeadingLevel? level,
  List<XhtmlNode> blocks,
});
