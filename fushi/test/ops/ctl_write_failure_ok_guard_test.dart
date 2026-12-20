// tests-for-changes: fushi/lib/src/ops/**

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:fushi/src/anki/pending_mining/pending_mining_anki_repository.dart'
    show PendingFlushReport;
import 'package:fushi/src/media/collections/collection_ai_order.dart'
    show CollectionAiOrderOutcome, CollectionAiOrderStatus;
import 'package:fushi/src/ops/ctl_collection_routes.dart'
    show collectionAiOutcomeJson;
import 'package:fushi/src/ops/ctl_dictionary_json.dart' show ctlFlushReportJson;
import 'package:fushi/src/ops/ctl_video_routes.dart'
    show videoSeriesRelationRefreshJson;
import 'package:fushi/src/ops/ctl_write_outcome.dart';
import 'package:test/test.dart';

/// 写操作路由的局部 / 整体失败必须带顶层 `'ok': false`（BUG-6248）。
///
/// 静态守卫扫描 `lib/src/ops/ctl_*.dart` 里所有返回 `'failed'` / `'undelivered'` /
/// `'errors'` 键的响应构造处：如果不是登记在册的只读查询 / 任务状态投影，外层函数体
/// 必须调 [ctlWriteOutcome] 或显式写 `'ok':`。登记表是棘轮，过时条目会红。
const Map<String, String> _readOnlyOrNestedAllowlist = <String, String>{
  'ctl_music_routes.dart#MusicScrapeJob.toJson:failed':
      '只读后台任务状态投影（GET /api/admin/music/scrape 与异步启动快照）',
  'ctl_url_import_routes.dart#probeImportUrl:errors':
      '只读 YouTube 链接探测（GET /api/admin/library/url/inspect）',
  'ctl_video_routes.dart#_VideoCtl.scrapeStatus:failed':
      '只读刮削历史状态列表（GET /api/admin/video/scrape）',
  'ctl_video_support.dart#ctlVideoReportJson:errors':
      '嵌套在 _awaitReport 返回的 {ok: ..., report: ...} 内部',
};

const Set<String> _failureKeys = <String>{'failed', 'undelivered', 'errors'};

void main() {
  group('BUG-6248：ctlWriteOutcome 与写操作响应投影', () {
    test('ctlWriteOutcome：失败补 ok: false，成功不改写既有键集合', () {
      final Map<String, Object?> ok = ctlWriteOutcome(<String, Object?>{
        'renamed': 2,
      }, failed: false);
      expect(ok, <String, Object?>{'renamed': 2});
      expect(ok.containsKey('ok'), isFalse);

      final Map<String, Object?> fail = ctlWriteOutcome(<String, Object?>{
        'renamed': 0,
        'failed': 1,
      }, failed: true);
      expect(fail['ok'], isFalse);
      expect(fail['failed'], 1);
    });

    test('ctlFlushReportJson：failed > 0 或 unreachable 标 ok: false，等待确认不标', () {
      expect(
        ctlFlushReportJson(
          const PendingFlushReport(delivered: 2),
        ).containsKey('ok'),
        isFalse,
      );
      expect(
        ctlFlushReportJson(
          const PendingFlushReport(awaitingConfirmation: true),
        ).containsKey('ok'),
        isFalse,
      );
      expect(
        ctlFlushReportJson(
          const PendingFlushReport(delivered: 1, failed: 1),
        )['ok'],
        isFalse,
      );
      expect(
        ctlFlushReportJson(const PendingFlushReport(unreachable: true))['ok'],
        isFalse,
      );
    });

    test(
      'collectionAiOutcomeJson：failed / invalidReply 标 ok: false，正常结论不标',
      () {
        expect(
          collectionAiOutcomeJson(
            1,
            const CollectionAiOrderOutcome(CollectionAiOrderStatus.aiOrdered),
            dryRun: false,
          ).containsKey('ok'),
          isFalse,
        );
        expect(
          collectionAiOutcomeJson(
            1,
            const CollectionAiOrderOutcome(
              CollectionAiOrderStatus.failed,
              failure: 'network_error',
            ),
            dryRun: false,
          )['ok'],
          isFalse,
        );
        expect(
          collectionAiOutcomeJson(
            1,
            const CollectionAiOrderOutcome(
              CollectionAiOrderStatus.invalidReply,
            ),
            dryRun: false,
          )['ok'],
          isFalse,
        );
      },
    );

    test('videoSeriesRelationRefreshJson：tmdb.failed > 0 标 ok: false，否则不标', () {
      expect(
        videoSeriesRelationRefreshJson((
          tmdb: null,
          backfill: (works: 3, worksWithRelations: 1, rows: 2, bound: 1),
        )).containsKey('ok'),
        isFalse,
      );
      expect(
        videoSeriesRelationRefreshJson((
          tmdb: (missing: 1, refreshed: 1, requests: 1, failed: 0),
          backfill: (works: 1, worksWithRelations: 1, rows: 1, bound: 1),
        )).containsKey('ok'),
        isFalse,
      );
      expect(
        videoSeriesRelationRefreshJson((
          tmdb: (missing: 2, refreshed: 1, requests: 2, failed: 1),
          backfill: (works: 2, worksWithRelations: 1, rows: 1, bound: 1),
        ))['ok'],
        isFalse,
      );
    });
  });

  test('静态守卫：ctl_*.dart 写路由产出 failed/undelivered/errors 时必须标 ok: false', () {
    final Directory opsDir = Directory('lib/src/ops');
    expect(opsDir.existsSync(), isTrue, reason: '守卫要在 fushi/ 下跑');

    final List<File> files =
        opsDir
            .listSync()
            .whereType<File>()
            .where(
              (File f) =>
                  f.uri.pathSegments.last.startsWith('ctl_') &&
                  f.path.endsWith('.dart'),
            )
            .toList()
          ..sort((File a, File b) => a.path.compareTo(b.path));

    final Set<String> unguarded = <String>{};
    final Set<String> allowlistHits = <String>{};

    for (final File file in files) {
      final String name = file.uri.pathSegments.last;
      final CompilationUnit unit = parseString(
        content: file.readAsStringSync(),
        path: file.path,
      ).unit;
      final _FailureKeyScanner scanner = _FailureKeyScanner(name);
      unit.accept(scanner);
      for (final String hit in scanner.unguardedHits) {
        if (_readOnlyOrNestedAllowlist.containsKey(hit)) {
          allowlistHits.add(hit);
        } else {
          unguarded.add(hit);
        }
      }
    }

    expect(
      unguarded,
      isEmpty,
      reason:
          '以下控制通道写路由返回了 failed / undelivered / errors 键，但外层函数没有调 '
          'ctlWriteOutcome(...) 或显式设置 \'ok\': false（BUG-6248）；若是只读查询或嵌套'
          '投影，请在 _readOnlyOrNestedAllowlist 中登记原因。',
    );
    final Set<String> stale = _readOnlyOrNestedAllowlist.keys
        .toSet()
        .difference(allowlistHits);
    expect(
      stale,
      isEmpty,
      reason: '_readOnlyOrNestedAllowlist 中存在已不再命中的过时条目，请清理。',
    );
  });
}

class _FailureKeyScanner extends RecursiveAstVisitor<void> {
  _FailureKeyScanner(this.fileName);

  final String fileName;
  final Set<String> unguardedHits = <String>{};

  @override
  void visitMapLiteralEntry(MapLiteralEntry node) {
    final String? key = _stringLiteral(node.key);
    if (key != null && _failureKeys.contains(key)) {
      _checkEnclosing(node, key);
    }
    super.visitMapLiteralEntry(node);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final Expression lhs = node.leftHandSide;
    if (lhs is IndexExpression) {
      final String? key = _stringLiteral(lhs.index);
      if (key != null && _failureKeys.contains(key)) {
        _checkEnclosing(node, key);
      }
    }
    super.visitAssignmentExpression(node);
  }

  void _checkEnclosing(AstNode node, String key) {
    final FunctionBody? body = _enclosingFunctionBody(node);
    if (body == null) return;
    final _OutcomeSignalFinder finder = _OutcomeSignalFinder();
    body.accept(finder);
    if (!finder.found) {
      unguardedHits.add('$fileName#${_ownerName(body)}:$key');
    }
  }

  static String? _stringLiteral(Expression expr) =>
      expr is SimpleStringLiteral ? expr.value : null;

  static FunctionBody? _enclosingFunctionBody(AstNode node) {
    AstNode? cur = node.parent;
    while (cur != null) {
      if (cur is FunctionBody) return cur;
      cur = cur.parent;
    }
    return null;
  }

  static String _ownerName(FunctionBody body) {
    AstNode? cur = body.parent;
    while (cur != null) {
      if (cur is MethodDeclaration) {
        AstNode? anc = cur.parent;
        String prefix = '';
        while (anc != null) {
          if (anc is ClassDeclaration) {
            prefix = '${anc.namePart.typeName.lexeme}.';
            break;
          }
          anc = anc.parent;
        }
        return '$prefix${cur.name.lexeme}';
      }
      if (cur is FunctionDeclaration) {
        return cur.name.lexeme;
      }
      cur = cur.parent;
    }
    return '<top>';
  }
}

class _OutcomeSignalFinder extends RecursiveAstVisitor<void> {
  bool found = false;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (node.methodName.name == 'ctlWriteOutcome') found = true;
    super.visitMethodInvocation(node);
  }

  @override
  void visitMapLiteralEntry(MapLiteralEntry node) {
    final Expression key = node.key;
    if (key is SimpleStringLiteral && key.value == 'ok') found = true;
    super.visitMapLiteralEntry(node);
  }
}
