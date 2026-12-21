/// 只供 Fushi 的连续流 ReaderContentStyles.css 使用。
/// 在宿主生成这张样式表时追加，别应用到普通 EPUB 或分页多栏样式。
/// 连续模式用 body::after 留出触摸板惯性滚动空间，原生分页不需要这段距离。
/// 保留正文、书内分页符、插图和显式空白块。
const String fushiNativePageCss = 'body::after { content: none !important; }';

/// 已装配的 Fushi 静态连续章节可用此入口生成独立分页输入。
/// 仅接受宿主自己生成的净化文档，不对任意书籍 HTML 做替换。
String fushiNativePageDocument(String continuousHtml) =>
    _appendReaderStyle(continuousHtml, fushiNativePageCss);

/// 章节由独立会话拼接时，仅在书末保留惯性滚动空间。短章按正文实际高度衔接。
String fushiJoinedDocument(String continuousHtml, {required bool last}) =>
    _appendReaderStyle(
      continuousHtml,
      "body { min-height: 0 !important; }\n${last ? '' : fushiNativePageCss}",
    );

String _appendReaderStyle(String continuousHtml, String css) {
  const marker = '<style id="fushi-reader-style">';
  if (marker.allMatches(continuousHtml).length != 1) {
    throw const FormatException('缺少唯一的阅读器宿主样式');
  }
  final start = continuousHtml.indexOf(marker) + marker.length;
  final end = continuousHtml.indexOf('</style>', start);
  if (end < start ||
      !continuousHtml.substring(start, end).contains('body::after')) {
    throw const FormatException('非连续阅读器样式');
  }
  return continuousHtml.replaceRange(end, end, '\n$css\n');
}
