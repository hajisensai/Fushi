import 'dart:io';

import 'package:test/test.dart';

/// Guards the BUG-959 fix: the local video/book shelf first paint must stay fast.
///
/// Collection grouping ran an N+1: `_loadLibraryMaps` / `_loadShelfMaps` called
/// `getCollectionItems(c.id)` once PER collection just to compute the in-group
/// sortIndex, gating the collection-row render on a serial chain. The fix reads the
/// membership with one query + in-memory grouping.
///
/// The other half of BUG-959 — local covers must be decoded with a size cap — is held
/// for the whole of `lib/` by `local_cover_decode_guard_test.dart`.
///
/// Source-level guard is the strongest landing layer: these live on private methods
/// of ~7300-line page states that cannot be stood up in a widget test without a
/// controller + DB + real files. The DB equivalence of `getAllCollectionItems` is
/// covered behaviorally in `test/database/media_collections_dao_test.dart`.
void main() {
  // God 拆分（2026-08）后合集 DAO 居 library part。
  final String dbSrc = File(
    '../packages/fushi_core/lib/src/database/database_library.part.dart',
  ).readAsStringSync();
  final String videoPageSrc = File(
    'lib/src/pages/implementations/home_video_page.dart',
  ).readAsStringSync();
  final String historyPageSrc = File(
    'lib/src/pages/implementations/reader_fushi_history_page.dart',
  ).readAsStringSync();

  /// Extracts a method body from `source` starting at `signatureNeedle`, up to the
  /// next top-level (2-space-indented) member declaration.
  String methodBody(String source, String signatureNeedle) {
    final int start = source.indexOf(signatureNeedle);
    expect(
      start,
      greaterThanOrEqualTo(0),
      reason: 'Method "$signatureNeedle" must exist.',
    );
    final RegExp nextMember = RegExp(
      r'\n  (Future|void|Widget|String|bool|List|int|Map)\b',
    );
    final Match? next = nextMember.firstMatch(
      source.substring(start + signatureNeedle.length),
    );
    final int end = next == null
        ? source.length
        : start + signatureNeedle.length + next.start;
    return source.substring(start, end);
  }

  /// 预取链上所有**存在的**方法体并集。
  ///
  /// 本组守卫的主体是「库页排序/分组映射的预取路径」，不是某一个方法名。
  /// 视频页后来把 `_loadLibraryMaps` 拆成「代次薄壳 + `_loadLibraryMapsInner`
  /// 真身」，N+1 收敛随之搬进 Inner——只盯外层名字会把一次纯重构报成回归。
  /// 取并集后，拆分/合并都不会假红；而整条链被改名则 [parts] 为空、响亮地红出来。
  String chainBody(String source, List<String> signatures) {
    final List<String> parts = <String>[
      for (final String signature in signatures)
        if (source.contains(signature)) methodBody(source, signature),
    ];
    expect(parts, isNotEmpty, reason: '预取链上的方法全部消失（改名？）：$signatures');
    return parts.join('\n');
  }

  group('BUG-959 · 合集 N+1 收敛为单查询', () {
    test('database.dart 提供 getAllCollectionItems 批量查询', () {
      expect(
        dbSrc.contains(
          'Future<List<MediaCollectionItemRow>> getAllCollectionItems()',
        ),
        isTrue,
      );
    });

    test('_loadLibraryMaps 预取链一次取齐归属，不再逐合集 getCollectionItems', () {
      final String body = chainBody(videoPageSrc, <String>[
        'Future<void> _loadLibraryMaps() async {',
        'Future<void> _loadLibraryMapsInner(int requestGeneration) async {',
      ]);
      expect(
        body.contains('loadVideoLibraryMembership('),
        isTrue,
        reason: '视频页合集分组必须一次取齐归属，否则合集行渲染被 N+1 gate（BUG-959）。',
      );
      expect(
        body.contains('getAllCollectionItems()'),
        isFalse,
        reason: '不把整张成员表搬进 UI isolate（BUG-5595：媒体服务器镜像让它达数万行）。',
      );
      expect(
        body.contains('getCollectionItems('),
        isFalse,
        reason: '不得再逐合集查询（N+1）。',
      );
    });

    test('_loadShelfMaps 一次查书架种类的成员，不再逐合集 getCollectionItems', () {
      final String body = chainBody(historyPageSrc, <String>[
        'Future<void> _loadShelfMaps() async {',
        'Future<void> _loadShelfMapsInner(int requestGeneration) async {',
      ]);
      expect(
        body.contains('getCollectionItemsOfKinds(shelfKinds)'),
        isTrue,
        reason:
            '书架页合集分组必须一次查全部书 / 字幕书成员（BUG-959），且不读别的'
            '种类：媒体服务器镜像的视频成员可达数万行（BUG-5595）。',
      );
      expect(
        body.contains('getCollectionItems('),
        isFalse,
        reason: '不得再逐合集查询（N+1）。',
      );
    });
  });
}
