// tests-for-changes: fushi/lib/src/ops/**
// tests-for-changes: packages/fushi_cli/lib/** packages/fushi_server/lib/**

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart' show Token, TokenType;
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
import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_corpus.dart';

/// 写操作的失败要如实标进响应体（BUG-6326）：没做成带 `ok: false`，做成一部分带
/// `partial: true`。
///
/// 守卫扫控制通道源码里所有写出 `failed` / `undelivered` / `errors` 键的地方：不在登记表
/// 里的，外层函数必须调 [ctlWriteOutcome] / [ctlBatchOutcome] 或自己写 `ok`。登记表只收
/// 只读查询与嵌套在别处的状态投影，过时条目会红。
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
  group('BUG-6326：ctlWriteOutcome 与写操作响应投影', () {
    test('全成不加键；全败 ok:false；有成有败 partial:true 且不算失败', () {
      expect(
        ctlBatchOutcome(<String, Object?>{'n': 2}, done: 2, failed: 0),
        <String, Object?>{'n': 2},
      );
      expect(
        ctlBatchOutcome(<String, Object?>{'n': 0}, done: 0, failed: 1),
        <String, Object?>{'n': 0, 'ok': false},
      );
      expect(
        ctlBatchOutcome(<String, Object?>{'n': 1}, done: 1, failed: 1),
        <String, Object?>{'n': 1, 'partial': true},
      );
      // 什么都没得做不是失败。
      expect(
        ctlBatchOutcome(<String, Object?>{'n': 0}, done: 0, failed: 0),
        <String, Object?>{'n': 0},
      );
    });

    test('补发待制卡：一张没送成算失败，送成一部分算部分失败，等确认不算', () {
      Map<String, Object?> marks(PendingFlushReport report) =>
          <String, Object?>{
            for (final MapEntry<String, Object?> e in ctlFlushReportJson(
              report,
            ).entries)
              if (e.key == 'ok' || e.key == 'partial') e.key: e.value,
          };
      expect(marks(const PendingFlushReport(delivered: 2)), isEmpty);
      expect(
        marks(const PendingFlushReport(awaitingConfirmation: true)),
        isEmpty,
      );
      expect(marks(const PendingFlushReport(failed: 1)), <String, Object?>{
        'ok': false,
      });
      expect(
        marks(const PendingFlushReport(unreachable: true)),
        <String, Object?>{'ok': false},
      );
      expect(
        marks(const PendingFlushReport(delivered: 1, failed: 1)),
        <String, Object?>{'partial': true},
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

    test('videoSeriesRelationRefreshJson：补成员全失败且什么也没补上才算失败，否则标部分失败', () {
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
        ))['partial'],
        isTrue,
      );
      expect(
        videoSeriesRelationRefreshJson((
          tmdb: (missing: 1, refreshed: 0, requests: 1, failed: 1),
          backfill: (works: 1, worksWithRelations: 0, rows: 0, bound: 0),
        ))['ok'],
        isFalse,
      );
    });
  });

  group('批量结论只由 ctl_write_outcome.dart 定（部分成功的退出码是 11）', () {
    List<String> hitsIn(String source) {
      final _AdHocBatchVerdict v = _AdHocBatchVerdict();
      parseString(content: source).unit.accept(v);
      return v.hits;
    }

    test('探测器认得出旧写法，放过别的判定', () {
      for (final String bad in <String>[
        "f(r) => {if (r.any((e) => e['ok'] == false)) 'ok': false};",
        "f(r) => {'ok': r.every((e) => e['ok'] == true)};",
        'f(n) => failures == 0 ? kExitOk : kExitFailure;',
        'f(r) => r.failed > 0 ? kExitFailure : kExitOk;',
        'f(s) => s.errors.isEmpty ? kExitOk : kExitFailure;',
        'f(anyFailed) => anyFailed ? kExitFailure : kExitOk;',
      ]) {
        expect(hitsIn(bad), hasLength(1), reason: bad);
      }
      expect(
        hitsIn('f(titles) => titles.isEmpty ? kExitFailure : kExitOk;'),
        isEmpty,
      );
    });

    test('在线路由与离线命令都没有自己算的', () {
      final Map<String, List<String>> hits = <String, List<String>>{};
      for (final String root in <String>[
        'lib/src/ops',
        '../packages/fushi_cli/lib',
        '../packages/fushi_server/lib',
      ]) {
        final List<SourceFile> files = dartSourcesUnder(root).toList();
        expect(files, isNotEmpty, reason: root);
        for (final SourceFile f in files) {
          final List<String> found = hitsIn(f.text);
          if (found.isNotEmpty) hits[f.path] = found;
        }
      }
      expect(
        hits,
        isEmpty,
        reason: '响应体用 ctlBatchOutcome / ctlWriteOutcome，离线命令用 batchExitCode',
      );
    });
  });

  test('静态守卫：ctl_*.dart 写路由产出 failed/undelivered/errors 时必须标出结论', () {
    final List<SourceFile> files = <SourceFile>[
      for (final SourceFile f in dartSourcesUnder('lib/src/ops'))
        if (f.path.split('/').last.startsWith(RegExp('ctl_|settings_flow_ops')))
          f,
    ];
    expect(files, isNotEmpty);

    final Set<String> unguarded = <String>{};
    final Set<String> allowlistHits = <String>{};

    for (final SourceFile file in files) {
      final String name = file.path.split('/').last;
      final CompilationUnit unit = parseString(
        content: file.text,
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
          'ctlWriteOutcome / ctlBatchOutcome 或显式写 \'ok\'（BUG-6326）；若是只读查询或嵌套'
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

/// 自己从一批结果里算结论的写法：
/// - 响应体：`if (results.any(…)) 'ok': false`、`'ok': results.every(…)`；
/// - 退出码：`失败数 == 0 ? kExitOk : kExitFailure`（以及 `errors.isEmpty`、`anyFailed`）。
class _AdHocBatchVerdict extends RecursiveAstVisitor<void> {
  final List<String> hits = <String>[];

  static bool _aggregates(Expression e) {
    final _AggregateFinder finder = _AggregateFinder();
    e.accept(finder);
    return finder.found;
  }

  static bool _isOkKey(CollectionElement e) =>
      e is MapLiteralEntry &&
      e.key is SimpleStringLiteral &&
      (e.key as SimpleStringLiteral).value == 'ok';

  @override
  void visitIfElement(IfElement node) {
    if (_isOkKey(node.thenElement) && _aggregates(node.expression)) {
      hits.add('$node');
    }
    super.visitIfElement(node);
  }

  @override
  void visitMapLiteralEntry(MapLiteralEntry node) {
    if (_isOkKey(node) && _aggregates(node.value)) hits.add('$node');
    super.visitMapLiteralEntry(node);
  }

  @override
  void visitConditionalExpression(ConditionalExpression node) {
    final Set<String> branches = <String>{
      '${node.thenExpression}',
      '${node.elseExpression}',
    };
    if (branches.containsAll(<String>{'kExitOk', 'kExitFailure'}) &&
        _countsFailures(node.condition)) {
      hits.add('$node');
    }
    super.visitConditionalExpression(node);
  }

  static final RegExp _failureName = RegExp('fail|error', caseSensitive: false);

  static bool _countsFailures(Expression condition) => switch (condition) {
    BinaryExpression(:final Token operator, :final Expression leftOperand) =>
      <TokenType>{
            TokenType.EQ_EQ,
            TokenType.BANG_EQ,
            TokenType.GT,
          }.contains(operator.type) &&
          _failureName.hasMatch('$leftOperand'),
    PrefixedIdentifier(:final SimpleIdentifier identifier) ||
    PropertyAccess(propertyName: final SimpleIdentifier identifier) =>
      const <String>{'isEmpty', 'isNotEmpty'}.contains(identifier.name) &&
          _failureName.hasMatch('$condition'),
    SimpleIdentifier(:final String name) => name.startsWith('anyFail'),
    _ => _aggregates(condition),
  };
}

class _AggregateFinder extends RecursiveAstVisitor<void> {
  bool found = false;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (const <String>{'any', 'every'}.contains(node.methodName.name)) {
      found = true;
    }
    super.visitMethodInvocation(node);
  }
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
    if (const <String>{
      'ctlWriteOutcome',
      'ctlBatchOutcome',
    }.contains(node.methodName.name)) {
      found = true;
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitMapLiteralEntry(MapLiteralEntry node) {
    final Expression key = node.key;
    if (key is SimpleStringLiteral && key.value == 'ok') found = true;
    super.visitMapLiteralEntry(node);
  }
}
