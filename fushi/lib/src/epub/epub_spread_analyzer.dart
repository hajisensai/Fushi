import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi/src/epub/epub_edge_matcher.dart';
import 'package:fushi_core/fushi_core.dart';

/// Analyzes adjacent image-only EPUB chapters for spread pairing.
///
/// Runs edge-pixel comparison in an isolate and caches results in the
/// `epub_spread_cache` table so subsequent opens are instant.
class EpubSpreadAnalyzer {
  EpubSpreadAnalyzer._();

  /// Load cached results. Returns `null` if no cache exists.
  static Future<Map<int, bool>?> loadCached(
    FushiDatabase db,
    String bookId,
  ) async {
    final String? raw = await db.getEpubSpreadCache(bookId);
    if (raw == null) return null;
    try {
      final Map<String, dynamic> decoded =
          jsonDecode(raw) as Map<String, dynamic>;
      return decoded.map(
        (String k, dynamic v) => MapEntry<int, bool>(int.parse(k), v as bool),
      );
    } catch (_) {
      return null;
    }
  }

  /// Analyze all adjacent image-only chapter pairs and return a map of
  /// `{chapterIndex: matchesNext}`.
  ///
  /// The heavy image decoding runs in a background isolate via [compute].
  static Future<Map<int, bool>> analyze(EpubBook book) async {
    final List<_EdgePair> pairs = <_EdgePair>[];

    for (int i = 0; i < book.chapters.length - 1; i++) {
      if (!book.isImageOnlyChapter(i) || !book.isImageOnlyChapter(i + 1)) {
        continue;
      }
      // Already paired by OPF metadata — skip.
      if (book.chapters[i].spreadProperty != null &&
          book.chapters[i + 1].spreadProperty != null) {
        continue;
      }

      final String? leftPath = _resolveImagePath(book, i);
      final String? rightPath = _resolveImagePath(book, i + 1);
      if (leftPath == null || rightPath == null) continue;

      pairs.add(
        _EdgePair(chapterIndex: i, leftPath: leftPath, rightPath: rightPath),
      );
    }

    if (pairs.isEmpty) return <int, bool>{};

    return computeWithRoots(_analyzeInIsolate, pairs);
  }

  /// Save results to Drift preferences.
  static Future<void> saveCache(
    FushiDatabase db,
    String bookId,
    Map<int, bool> results,
  ) async {
    final Map<String, bool> stringKeyed = results.map(
      (int k, bool v) => MapEntry<String, bool>(k.toString(), v),
    );
    await db.setEpubSpreadCache(bookId, jsonEncode(stringKeyed));
  }

  static String? _resolveImagePath(EpubBook book, int index) {
    final String? imgSrc = book.chapterImageSrc(index);
    if (imgSrc == null) return null;
    // 书里的 src 是不可信数据：与资源服务同一个越界解析器，`../` 逃出解压根的不读。
    // src 相对章节解析并解码只经 [resolveImageHref]（BUG-6206）。
    final File? file = book.extractRoot
        ?.resolve(resolveImageHref(book.chapters[index].href, imgSrc))
        ?.file;
    return file?.path;
  }
}

class _EdgePair {
  const _EdgePair({
    required this.chapterIndex,
    required this.leftPath,
    required this.rightPath,
  });

  final int chapterIndex;
  final String leftPath;
  final String rightPath;
}

Map<int, bool> _analyzeInIsolate(List<_EdgePair> pairs) {
  final Map<int, bool> results = <int, bool>{};
  for (final _EdgePair pair in pairs) {
    final File left = File(pair.leftPath);
    final File right = File(pair.rightPath);
    // 图不在盘上的那一对没有结论（不记 false：图补回来以后还能重新判）。
    if (!left.existsSync() || !right.existsSync()) continue;
    try {
      final Uint8List leftBytes = left.readAsBytesSync();
      final Uint8List rightBytes = right.readAsBytesSync();
      final double score = EpubEdgeMatcher.compareEdges(leftBytes, rightBytes);
      results[pair.chapterIndex] = score >= EpubEdgeMatcher.spreadThreshold;
    } on NativeLibraryUnavailableError {
      rethrow;
    } catch (_) {
      results[pair.chapterIndex] = false;
    }
  }
  return results;
}
