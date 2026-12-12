import 'dart:collection';
import 'dart:typed_data';

import 'package:fushi_engine/epub/epub_extract_root.dart';

import 'package:fushi/src/reader/reader_chapter_path_index.dart';
import 'package:fushi/src/reader/reader_resource_sanitizer.dart';

/// 小说阅读器「下发给正文 WebView 的章节内容」缓存子域（G6 从阅读器 State 拆出）。
///
/// 持有四样东西，全部按书 / 按样式代际失效：
///
/// - 章节 HTML LRU（BUG-270 / TODO-296 B）：净化 + 注入样式后的整章字节连同坐标映射
///   表，键 = 解析后的绝对路径。styleTag 烤进每条缓存，所以任何样式失效都必须整表
///   清掉（[invalidateStyle]）。前后翻页与预取都命中这里，重访一章是一次 map 查找。
/// - 书自带 CSS 的净化结果（拦截器热路径）。与 HTML 侧对称封顶：超多 CSS 的书翻遍
///   全书后不再按路径无限累积。CSS 不随主题 / 字号变，逐出后重算无正确性影响。
/// - 正文 `<style>` 标签与样式代际（[styleEpoch]）：真异步预取据代际丢弃跨样式失效
///   的过期结果（旧代际结果入缓存 = 用户刚换的字号 / 主题被预取章悄悄换回旧样式）。
/// - 章节文档路径 → 章号反查表（novel-17e）与在飞预取的去重标记。
///
/// 只做缓存与失效判据；读盘、净化、在线章占位判定由页面装配时完成。
final class ReaderChapterContentCache {
  /// 章节 HTML LRU 上限。
  static const int htmlLimit = 6;

  /// 书自带 CSS 净化缓存上限。
  static const int cssLimit = 24;

  final LinkedHashMap<EpubResolvedPath, SanitizedChapterHtml> _html =
      LinkedHashMap<EpubResolvedPath, SanitizedChapterHtml>();
  final LinkedHashMap<EpubResolvedPath, Uint8List> _css =
      LinkedHashMap<EpubResolvedPath, Uint8List>();

  ReaderChapterPathIndex? _pathIndex;

  /// BUG-270：正在后台预热的章节文件，落到它上面的导航不再与之抢读第二遍。
  EpubResolvedPath? _prefetching;

  String? _styleTag;
  int _styleEpoch = 0;

  /// 样式代际：[invalidateStyle] 每次自增。
  int get styleEpoch => _styleEpoch;

  /// 当前样式的 `<style>` 标签（按需用 [compute] 建一次，样式失效后重建）。
  String styleTag(String Function() compute) => _styleTag ??= compute();

  /// 任何影响正文样式的变化：丢 styleTag、代际自增、整表丢章节 HTML（styleTag
  /// 烤进了每条缓存），下一次下发的章用新标签重建。
  void invalidateStyle() {
    _styleTag = null;
    _styleEpoch++;
    _html.clear();
  }

  /// 整体重载（`_reloadWithCurrentSettings`）：连同 CSS 缓存一起清。
  void invalidateAll() {
    _css.clear();
    invalidateStyle();
  }

  /// LRU 命中路径：命中的条目挪到最近使用。下发之前先查（novel-17d：命中不读盘）。
  SanitizedChapterHtml? takeHtml(EpubResolvedPath path) {
    final SanitizedChapterHtml? cached = _html.remove(path);
    if (cached != null) _html[path] = cached;
    return cached;
  }

  /// 只读不挪位：取已下发那份的坐标映射表（与运行时 DOM 同源）。
  SanitizedChapterHtml? servedHtml(EpubResolvedPath path) => _html[path];

  /// 这一章的 HTML 已在缓存里。
  bool hasHtml(EpubResolvedPath path) => _html.containsKey(path);

  /// 写入 LRU，超上限按最久未用逐出。
  void putHtml(EpubResolvedPath path, SanitizedChapterHtml chapter) {
    _html.remove(path);
    _html[path] = chapter;
    while (_html.length > htmlLimit) {
      _html.remove(_html.keys.first);
    }
  }

  /// 丢一章（在线书取回正文后，占位页那份不能再下发）。
  void dropHtml(EpubResolvedPath path) => _html.remove(path);

  /// 丢一组章（补取到插图、文件已写回）。
  void dropHtmlWhere(bool Function(EpubResolvedPath path) test) =>
      _html.removeWhere(
        (EpubResolvedPath path, SanitizedChapterHtml _) => test(path),
      );

  /// 书自带 CSS 的净化结果。
  Uint8List? css(EpubResolvedPath path) => _css[path];

  /// 记下一份净化后的 CSS；按插入序逐出最老条目（[cssLimit] 封顶）。
  void putCss(EpubResolvedPath path, Uint8List sanitized) {
    while (_css.length >= cssLimit && !_css.containsKey(path)) {
      _css.remove(_css.keys.first);
    }
    _css[path] = sanitized;
  }

  /// 章节文档路径反查章号（不是章节文档时 -1）。表按书建一次，章节列表换了（网文
  /// 追加章节）或解包目录变了才重建，见 [ReaderChapterPathIndex]。
  int chapterIndexOf(
    EpubResolvedPath path, {
    required Object chapters,
    required int count,
    required String dir,
    required EpubResolvedPath? Function(int index) pathOf,
  }) {
    ReaderChapterPathIndex? index = _pathIndex;
    if (index == null ||
        !index.describes(source: chapters, count: count, dir: dir)) {
      index = ReaderChapterPathIndex.build(
        source: chapters,
        count: count,
        dir: dir,
        pathOf: pathOf,
      );
      _pathIndex = index;
    }
    return index.indexOf(path);
  }

  /// 预取开始：已缓存或已在飞时返回 false（不重复读）。
  bool beginPrefetch(EpubResolvedPath path) {
    if (_html.containsKey(path)) return false;
    if (_prefetching == path) return false;
    _prefetching = path;
    return true;
  }

  /// 预取结束（成功 / 失败 / 丢弃都要调）。
  void endPrefetch(EpubResolvedPath path) {
    if (_prefetching == path) _prefetching = null;
  }
}
