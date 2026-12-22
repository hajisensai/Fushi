import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/utils/misc/safe_file_name.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/novel/online_book/lnreader_epub_assembler.dart';
import 'package:fushi/src/media/novel/online_book/lnreader_missing_images.dart';

/// 占位章正文上的标记属性：解压树里的章节文件带它 = 还没取过正文。
const String kLnReaderPendingChapterAttribute = 'data-fushi-lnreader-pending';

/// 占位章正文（`<section>` 内部）。[text] 是给读者看的说明（联网失败时就停在
/// 这一页）。
String lnReaderPendingChapterBody(String text) =>
    '<p $kLnReaderPendingChapterAttribute="1">${_escXml(text)}</p>';

String _escXml(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

/// 就地重建时从旧解压树搬已取过的章：旧树位置、旧描述符的章节路径（第 i 项
/// 就是旧树里的 `chapter-(i+1).xhtml`）、旧封面（相对 [extractDir]）。
typedef LnReaderOnlineEpubReuse = ({
  String extractDir,
  List<String> previousChapterPaths,
  String? coverPath,
});

/// 建 / 重建在线书 EPUB 的全部输入。只含可跨 isolate 的值（字符串、列表、
/// 记录、字节），交给 [buildLnReaderOnlineEpubInBackground]。
@immutable
class LnReaderOnlineEpubRequest {
  const LnReaderOnlineEpubRequest({
    required this.title,
    required this.languageTag,
    required this.identifier,
    required this.chapters,
    required this.pendingText,
    this.author,
    this.description,
    this.cover,
    this.reuse,
  });

  final String title;
  final String languageTag;
  final String identifier;
  final String? author;
  final String? description;

  /// 新章节列表（spine 顺序）。
  final List<({String name, String path})> chapters;

  /// 占位页上给读者看的说明。
  final String pendingText;

  /// 首次建书时取回的封面；就地重建时为 null，封面从 [reuse] 的旧树读。
  final LnReaderEpubImage? cover;

  /// null = 首次建书（全章占位）。
  final LnReaderOnlineEpubReuse? reuse;
}

/// 按 [request] 组装在线书 EPUB（同步）。就地重建时已取过的章按章节路径从旧
/// 解压树原样搬过去，其余章是占位页。
Uint8List buildLnReaderOnlineEpub(LnReaderOnlineEpubRequest request) {
  final LnReaderOnlineEpubReuse? reuse = request.reuse;
  final Map<String, int> oldIndexByPath = <String, int>{
    if (reuse != null)
      for (int i = 0; i < reuse.previousChapterPaths.length; i++)
        reuse.previousChapterPaths[i]: i,
  };
  final LnReaderEpubImage? cover =
      request.cover ??
      (reuse == null
          ? null
          : _readLnReaderCover(reuse.extractDir, reuse.coverPath));
  return LnReaderEpubAssembler.build(
    title: request.title,
    languageTag: request.languageTag,
    identifier: request.identifier,
    author: request.author,
    description: request.description,
    cover: cover,
    chapters: <LnReaderEpubChapter>[
      for (final ({String name, String path}) chapter in request.chapters)
        () {
          final int? oldIndex = oldIndexByPath[chapter.path];
          final ({String body, List<LnReaderEpubImage> images})? loaded =
              reuse == null || oldIndex == null
              ? null
              : readLnReaderLoadedChapter(reuse.extractDir, oldIndex);
          return (
            title: chapter.name,
            xhtmlBody:
                loaded?.body ?? lnReaderPendingChapterBody(request.pendingText),
            images: loaded?.images ?? const <LnReaderEpubImage>[],
          );
        }(),
    ],
  );
}

/// [buildLnReaderOnlineEpub] 放进一次性后台 isolate；产物经 `Isolate.exit` 交回。
///
/// 顶层函数：闭包只捕获 [request]，不把调用方（持有数据库句柄的
/// `LnReaderOnlineLibrary`）带过 isolate 边界。
Future<Uint8List> buildLnReaderOnlineEpubInBackground(
  LnReaderOnlineEpubRequest request,
) => runIsolateWithRoots<Uint8List>(
  () => buildLnReaderOnlineEpub(request),
  debugName: 'LnReaderOnlineEpub.build',
);

LnReaderEpubImage? _readLnReaderCover(String extractDir, String? coverPath) {
  if (coverPath == null || coverPath.isEmpty) return null;
  final File file = File(p.join(extractDir, coverPath));
  if (!file.existsSync()) return null;
  final Uint8List bytes = file.readAsBytesSync();
  final String? mediaType = sniffLnReaderImageMediaType(bytes);
  if (mediaType == null) return null;
  return (fileName: p.basename(coverPath), bytes: bytes, mediaType: mediaType);
}

/// 解压树里第 [index] 章（0 基）的正文文件。
File lnReaderOnlineChapterFile(String extractDir, int index) =>
    File(p.join(extractDir, 'OEBPS', 'chapter-${index + 1}.xhtml'));

/// 读一章已取过的正文（`<section>` 内部）与它引用的插图；占位章 / 读不到返回
/// null。在线书与网页小说书就地重建解压树时用它把已取过的章原样搬过去。
({String body, List<LnReaderEpubImage> images})? readLnReaderLoadedChapter(
  String extractDir,
  int index,
) {
  final File file = lnReaderOnlineChapterFile(extractDir, index);
  if (!file.existsSync()) return null;
  final String xhtml = file.readAsStringSync();
  if (xhtml.contains(kLnReaderPendingChapterAttribute)) return null;
  final int start = xhtml.indexOf('<section>\n');
  final int end = xhtml.lastIndexOf('\n</section>');
  if (start < 0 || end <= start) return null;
  final String body = xhtml.substring(start + '<section>\n'.length, end);
  final List<LnReaderEpubImage> images = <LnReaderEpubImage>[];
  for (final RegExpMatch match in RegExp(
    r'src="(images/[^"]+)"',
  ).allMatches(body)) {
    final String name = match.group(1)!;
    // 正文来自站点，src 名字不可信：只认生成规则下、在本书图片目录里的文件
    // （HBK-AUDIT-002）。
    final File? image = lnReaderBookImageFile(extractDir, name);
    if (image == null || !image.existsSync()) continue;
    final Uint8List bytes = image.readAsBytesSync();
    final String? mediaType = sniffLnReaderImageMediaType(bytes);
    if (mediaType == null) continue;
    images.add((fileName: name, bytes: bytes, mediaType: mediaType));
  }
  return (body: body, images: images);
}

/// EPUB `dc:identifier`：同一插件的同一部作品恒同一个值（下载与在线阅读共用）。
String lnReaderBookIdentifier(String pluginId, String novelPath) =>
    'lnreader:$pluginId:$novelPath';

/// 书名 → 导入用文件名（去 Windows 非法字符、限长）。
String lnReaderSafeFileName(String title) {
  final String cleaned = safeWindowsFileName(title).trim();
  if (cleaned.isEmpty) return 'novel';
  return cleaned.length > 120 ? cleaned.substring(0, 120) : cleaned;
}

/// 简介里常见的 HTML 片段 → 纯文本（EPUB `dc:description` 与详情页用）。
String stripLnReaderHtml(String html) => html
    .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
    .replaceAll(RegExp(r'</p\s*>', caseSensitive: false), '\n')
    .replaceAll(RegExp(r'<[^>]+>'), '')
    .replaceAll('&nbsp;', ' ')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&amp;', '&')
    .replaceAll(RegExp(r'\n{3,}'), '\n\n')
    .trim();
