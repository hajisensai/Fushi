import 'dart:collection';

import 'package:fushi/src/reader/reader_resource_sanitizer.dart';
import 'package:fushi_compute/fushi_compute.dart' show ChapterTextMap;
import 'package:fushi_engine/epub/epub_book.dart';

/// 还没下发给 WebView 的章节的坐标映射表（有声书跨章换算、开书按 cue 定起点）。已下发
/// 的章直接用 `ReaderChapterContentCache` 里随 HTML 一起建的那份，不经这里。
///
/// 建一章要扫整章 DOM，长章十几毫秒：调用方在用到之前经 [warm] 让后台 isolate 先建好；
/// [of] 同步取，没备好时当场建——坐标换算的结果从不因为「还在建」而缺席。条目随章节
/// 内容版本（[EpubChapter.contentVersion]）失效。
final class ReaderChapterTextMaps {
  ReaderChapterTextMaps({
    Future<ChapterTextMap?> Function(EpubChapter chapter)? buildInBackground,
  }) : _buildInBackground =
           buildInBackground ?? ReaderResourceSanitizer.chapterTextMapOffUi;

  /// 当前章与相邻章就够，长有声书一路播下去不该攒下整本书的逐字表。
  static const int limit = 3;

  final Future<ChapterTextMap?> Function(EpubChapter chapter)
  _buildInBackground;

  final LinkedHashMap<EpubChapter, ({int version, ChapterTextMap? map})> _maps =
      LinkedHashMap<
        EpubChapter,
        ({int version, ChapterTextMap? map})
      >.identity();

  final Map<EpubChapter, ({int version, Future<void> done})> _warming =
      Map<EpubChapter, ({int version, Future<void> done})>.identity();

  bool _has(EpubChapter chapter) =>
      _maps[chapter]?.version == chapter.contentVersion;

  /// [chapter] 的映射表（解析不了的章为 null）；没备好就当场建。
  ChapterTextMap? of(EpubChapter chapter) {
    final ({int version, ChapterTextMap? map})? cached = _maps.remove(chapter);
    final ChapterTextMap? map =
        cached != null && cached.version == chapter.contentVersion
        ? cached.map
        : ReaderResourceSanitizer.chapterTextMap(chapter.transientHtml);
    _put(chapter, chapter.contentVersion, map);
    return map;
  }

  /// 后台备好 [chapter] 的映射表；已备好 / 同一版本已在建时不重复建。建不出来只是没
  /// 预热到，[of] 照旧当场建并把错误抛给真正要用它的人。
  Future<void> warm(EpubChapter chapter) {
    if (_has(chapter)) return Future<void>.value();
    final int version = chapter.contentVersion;
    final ({int version, Future<void> done})? running = _warming[chapter];
    if (running != null && running.version == version) return running.done;
    final Future<void> done = _buildInBackground(chapter).then<void>((
      ChapterTextMap? map,
    ) {
      _finish(chapter, version);
      if (chapter.contentVersion == version && !_has(chapter)) {
        _put(chapter, version, map);
      }
    }, onError: (Object _, StackTrace _) => _finish(chapter, version));
    _warming[chapter] = (version: version, done: done);
    return done;
  }

  void _finish(EpubChapter chapter, int version) {
    if (_warming[chapter]?.version == version) _warming.remove(chapter);
  }

  void _put(EpubChapter chapter, int version, ChapterTextMap? map) {
    _maps[chapter] = (version: version, map: map);
    while (_maps.length > limit) {
      _maps.remove(_maps.keys.first);
    }
  }
}
