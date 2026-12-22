import 'package:fushi_audio/fushi_audio_core.dart' show EpubBuilder;
import 'package:html/dom.dart' as dom;
import 'package:xml/xml.dart' as xml;

/// HTML / XML → well-formed XHTML, as a small node tree.
///
/// The single place that re-serializes parsed (X)HTML into XHTML for a
/// generated EPUB: `TextToEpub` packs these nodes into size-bounded chapters,
/// `rebuildTtuBookAsEpub` writes a ッツ book's sections back out as spine
/// documents. Comments and processing instructions are dropped; void elements
/// self-close; text and attribute values are XML-escaped.
sealed class XhtmlNode {
  const XhtmlNode();

  /// This node serialized as well-formed XHTML.
  String get html;
}

/// Output verbatim and never split (a void element). [isLineBreak] marks
/// `<br/>`: the chapter packer prefers to cut there and folds that one break
/// into the block boundary.
final class XhtmlAtom extends XhtmlNode {
  const XhtmlAtom(this.html, {this.isLineBreak = false});

  @override
  final String html;
  final bool isLineBreak;
}

/// Unescaped text; when too long it is cut at grapheme clusters, so entities
/// and surrogate pairs are never split.
final class XhtmlText extends XhtmlNode {
  XhtmlText(this.text);

  final String text;

  @override
  late final String html = EpubBuilder.escXml(text);
}

/// Children wrapped in a tag pair; when cut, every piece is re-wrapped in the
/// same [open] / [close].
final class XhtmlElement extends XhtmlNode {
  XhtmlElement(this.open, this.close, this.children);

  final String open;
  final String close;
  final List<XhtmlNode> children;

  @override
  late final String html =
      '$open${children.map((XhtmlNode c) => c.html).join()}$close';
}

/// Elements whose text content is code, not something a reader sees.
const Set<String> _codeElements = <String>{'script', 'style', 'template'};

final RegExp _openTagName = RegExp(r'^<(?:[^\s:<>/]+:)?([^\s:<>/]+)');

/// The readable text of [nodes] in document order, one text node at a time
/// (lazy: a caller that needs a sample stops early). Skips elements whose
/// content is code: their text says nothing about the document's language.
Iterable<String> xhtmlReadableText(Iterable<XhtmlNode> nodes) sync* {
  for (final XhtmlNode node in nodes) {
    switch (node) {
      case XhtmlAtom():
        break;
      case XhtmlText(:final String text):
        yield text;
      case XhtmlElement(:final String open, :final List<XhtmlNode> children):
        final String? name = _openTagName.firstMatch(open)?[1]?.toLowerCase();
        if (!_codeElements.contains(name)) yield* xhtmlReadableText(children);
    }
  }
}

const Set<String> _voidElements = <String>{
  'area', 'base', 'br', 'col', 'embed', 'hr', 'img', 'input', //
  'link', 'meta', 'param', 'source', 'track', 'wbr',
};

String _attrs(Iterable<MapEntry<String, String>> attributes) {
  final StringBuffer buf = StringBuffer();
  for (final MapEntry<String, String> a in attributes) {
    buf.write(' ${a.key}="${EpubBuilder.escXml(a.value)}"');
  }
  return buf.toString();
}

XhtmlNode _element(String name, String attrs, List<XhtmlNode> children) {
  if (_voidElements.contains(name.toLowerCase())) {
    return XhtmlAtom('<$name$attrs/>', isLineBreak: name.toLowerCase() == 'br');
  }
  return XhtmlElement('<$name$attrs>', '</$name>', children);
}

/// A node of a parsed XML document; null for comments / processing
/// instructions.
XhtmlNode? xhtmlNodeFromXml(xml.XmlNode node) {
  if (node is xml.XmlText) return XhtmlText(node.value);
  if (node is xml.XmlCDATA) return XhtmlText(node.value);
  if (node is! xml.XmlElement) return null;
  return _element(
    node.name.qualified,
    _attrs(<MapEntry<String, String>>[
      for (final xml.XmlAttribute a in node.attributes)
        MapEntry<String, String>(a.name.qualified, a.value),
    ]),
    <XhtmlNode>[
      for (final xml.XmlNode c in node.children) ?xhtmlNodeFromXml(c),
    ],
  );
}

/// A node of an HTML5 DOM (`package:html`); null for comments and the like.
/// Namespaced attributes keep their prefix (`xlink:href`, `xmlns:xlink`).
XhtmlNode? xhtmlNodeFromDom(dom.Node node) {
  if (node is dom.Text) return XhtmlText(node.data);
  if (node is! dom.Element) return null;
  return _element(
    node.localName!,
    _attrs(<MapEntry<String, String>>[
      for (final MapEntry<Object, String> a in node.attributes.entries)
        MapEntry<String, String>(a.key.toString(), a.value),
    ]),
    <XhtmlNode>[for (final dom.Node c in node.nodes) ?xhtmlNodeFromDom(c)],
  );
}
