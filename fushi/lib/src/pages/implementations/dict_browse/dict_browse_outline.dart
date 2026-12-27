/// 词典自带的付録目录：MDX 里那张「目次」页（`:about`、`付録（目次）`、`目次`）解析成
/// 「分组标题 + 条目」，索引栏照原书的层次列，不再把几千个特殊键平铺出来。
///
/// 纯函数、不认任何一本词典的私有命名：只看 HTML 列表（`ul` / `ol` / `li`）和词条链接。
library;

import 'package:flutter/foundation.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' show parseFragment;

import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_entry_link.dart';

/// 目录里的一条。
@immutable
class DictBrowseOutlineItem {
  const DictBrowseOutlineItem({
    required this.label,
    required this.key,
    this.anchor,
  });

  /// 目录上写的名字。
  final String label;

  /// 指向的原始键。
  final String key;
  final String? anchor;
}

/// 目录里的一组；[title] 为空 = 原书这几条没有分组标题。
@immutable
class DictBrowseOutlineSection {
  const DictBrowseOutlineSection({required this.title, required this.items});

  final String title;
  final List<DictBrowseOutlineItem> items;
}

/// 解析一张目录页。只收列表项里的词条链接；列表外的（版权、全部页面）不是付録条目。
/// 同一个目标只列第一次出现的。一条都没有时返回空表。
List<DictBrowseOutlineSection> parseDictBrowseOutline(String html) {
  final List<DictBrowseOutlineSection> sections = <DictBrowseOutlineSection>[];
  final Set<(String, String?)> seen = <(String, String?)>{};
  List<DictBrowseOutlineItem> items = <DictBrowseOutlineItem>[];
  String title = '';

  void close() {
    if (items.isNotEmpty) {
      sections.add(DictBrowseOutlineSection(title: title, items: items));
    }
    items = <DictBrowseOutlineItem>[];
    title = '';
  }

  void walkList(dom.Element list) {
    for (final dom.Element li in list.children) {
      if (li.localName != 'li') continue;
      final List<dom.Element> nested = <dom.Element>[
        for (final dom.Element e in li.querySelectorAll('ul, ol'))
          if (_enclosingList(e) == list) e,
      ];
      final dom.Element? link = <dom.Element?>[
        for (final dom.Element a in li.querySelectorAll('a[href]'))
          if (_enclosingList(a) == list) a,
      ].firstOrNull;
      final DictBrowseLink? target = link == null
          ? null
          : DictBrowseLink.parse(link.attributes['href']!);
      final String label = _text(li, skipLists: true);
      if (target is DictBrowseEntryLink && label.isNotEmpty) {
        if (seen.add((target.key, target.anchor))) {
          items.add(
            DictBrowseOutlineItem(
              label: label,
              key: target.key,
              anchor: target.anchor,
            ),
          );
        }
      } else if (nested.isNotEmpty) {
        // 自己不是链接、底下带着一层：分组标题。
        close();
        title = label;
      }
      for (final dom.Element e in nested) {
        walkList(e);
      }
      if (nested.isNotEmpty && target is! DictBrowseEntryLink) close();
    }
  }

  for (final dom.Element list in parseFragment(
    html,
  ).querySelectorAll('ul, ol')) {
    if (_enclosingList(list) == null) walkList(list);
  }
  close();
  return sections;
}

/// 只是一张清单的页面（目录的下一层）：返回它的条目；还有别的正文就返回 null。
List<DictBrowseOutlineItem>? dictBrowseListPageItems(List<String> records) {
  final String html = records.join();
  // 清单页都很小；几百 KB 的是词条索引或正文，不必解析。
  if (html.length > 65536) return null;
  final List<DictBrowseOutlineItem> items = <DictBrowseOutlineItem>[
    for (final DictBrowseOutlineSection s in parseDictBrowseOutline(html))
      ...s.items,
  ];
  if (items.isEmpty) return null;
  final dom.DocumentFragment page = parseFragment(html);
  for (final dom.Element h in page.querySelectorAll('h1, h2, h3, h4')) {
    h.remove();
  }
  final int labels = items.fold(
    0,
    (int n, DictBrowseOutlineItem i) => n + i.label.length,
  );
  return _text(page, skipLists: false).length <= labels + items.length
      ? items
      : null;
}

/// 正文开头的标题（第一个 `h1`～`h4`）：没有词头的内部页面拿它当名字。
String? dictBrowseHeadingOf(List<String> records) {
  for (final String html in records) {
    // 标题都在页首；整页索引可能有几百 KB，不为一个标题全解析。
    final String head = html.length > 8192 ? html.substring(0, 8192) : html;
    final dom.Element? h = parseFragment(head).querySelector('h1, h2, h3, h4');
    final String label = h == null ? '' : _text(h, skipLists: false);
    if (label.isNotEmpty) return label;
  }
  return null;
}

dom.Element? _enclosingList(dom.Element e) {
  for (dom.Element? p = e.parent; p != null; p = p.parent) {
    if (p.localName == 'ul' || p.localName == 'ol') return p;
  }
  return null;
}

String _text(dom.Node node, {required bool skipLists}) {
  final StringBuffer out = StringBuffer();
  void visit(dom.Node n) {
    if (n is dom.Text) {
      out.write(n.data);
    } else if (n is dom.Element) {
      final String? tag = n.localName;
      // 注音不进名字；样式 / 脚本不是文字。
      if (tag == 'rt' || tag == 'rp' || tag == 'style' || tag == 'script') {
        return;
      }
      if (skipLists && (tag == 'ul' || tag == 'ol')) return;
      n.nodes.forEach(visit);
    }
  }

  node.nodes.forEach(visit);
  return out.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
}
