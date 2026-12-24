import 'package:flutter/foundation.dart';
import 'package:fushi/src/reader/vertical_glyph_features.dart';

// 词典翻阅与查词结果 WebView 之间交换的纯数据（spec `docs/specs/2026-12-10-mdx-browse-mode.md`
// §6.1 / §7.2）。单独成文件、只依赖 foundation 与同样只依赖它的 VerticalGlyphFeatures：翻阅（dict_browse/）与查词弹窗那一簇
// （dictionary_popup_webview / layer / page_mixin）都用它，翻阅不必为了这两个类型
// import 查词弹窗那一簇（那会把 dict_browse 卷进 import 大环，见 import_cycle_guard_test）。

/// 词典翻阅阅读区的「整条阅读」呈现（spec `docs/specs/2026-12-10-mdx-browse-mode.md`
/// §6.1）：同一套 popup.html / popup.js，只是不画词头卡片头与词典折叠、该词典强制展开、
/// 正文链接交原始 href（`DictionaryPopupWebView.onEntryLink`），竖排时整屏高、横向翻页。
@immutable
class DictionaryArticlePresentation {
  const DictionaryArticlePresentation({
    required this.dictionary,
    this.vertical = false,
    this.scale = 1.0,
    this.emptyLabel = '',
  });

  /// 阅读区这一本的真名。
  final String dictionary;

  /// 竖排整屏、右→左（spec §6.3）。
  final bool vertical;

  /// 阅读区字号倍数（工具栏「Aa」，独立于查词弹窗字号）。
  final double scale;

  /// 这条词条的记录全被判空收起时（BUG-6046 同一判据）阅读区显示的一行提示。
  final String emptyLabel;

  Map<String, Object?> toJson() => <String, Object?>{
    'dictionary': dictionary,
    'vertical': vertical,
    'scale': scale,
    'emptyLabel': emptyLabel,
    if (vertical) 'verticalFeatures': VerticalGlyphFeatures.value(),
  };

  @override
  bool operator ==(Object other) =>
      other is DictionaryArticlePresentation &&
      other.dictionary == dictionary &&
      other.vertical == vertical &&
      other.scale == scale &&
      other.emptyLabel == emptyLabel;

  @override
  int get hashCode => Object.hash(dictionary, vertical, scale, emptyLabel);
}

/// 查词结果里通往翻阅的桥（spec §7.2）：哪些词典可翻阅、按钮上的字。只有查词页结果区
/// 给；弹窗、扩展不给，popup.js 就什么都不画。
@immutable
class DictionaryBrowseBridge {
  const DictionaryBrowseBridge({
    required this.dictionaries,
    required this.displayNames,
    required this.openLabel,
    required this.openShortLabel,
    required this.alsoHereLabel,
    required this.moreLabel,
  });

  /// 可翻阅（索引就绪）的词典真名。
  final List<String> dictionaries;
  final Map<String, String> displayNames;

  /// 含 `{name}` 占位。
  final String openLabel;
  final String openShortLabel;
  final String alsoHereLabel;

  /// 含 `{count}` 占位。
  final String moreLabel;

  /// 页面（popup.js 的 `openInBrowse`）发来的「在 X 中翻阅」请求：只认本桥推过去的可翻阅
  /// 词典、且键非空——页面脚本不能拿任意词典名驱动翻阅。不认返回 null。
  ({String dictionary, String key})? acceptOpenRequest(List<Object?> args) {
    if (args.length < 2) return null;
    final String dictionary = '${args[0] ?? ''}';
    final String key = '${args[1] ?? ''}';
    if (key.isEmpty || !dictionaries.contains(dictionary)) return null;
    return (dictionary: dictionary, key: key);
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'dicts': dictionaries,
    'displayNames': displayNames,
    'labels': <String, String>{
      'open': openLabel,
      'openShort': openShortLabel,
      'alsoHere': alsoHereLabel,
      'more': moreLabel,
    },
  };
}
