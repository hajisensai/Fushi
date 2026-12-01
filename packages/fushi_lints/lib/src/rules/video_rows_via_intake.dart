import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';

import '../ledger/video_rows_via_intake.dart';
import '../ratchet.dart';

/// 视频条目表的新建 / 覆盖只经入库单一入口 `VideoLibraryIntake`（架构重构 E4）。
///
/// 被守住的那类问题：「一个视频进库」此前没有唯一原语，十几个入口各自拼 uid、各自
/// 查重、各自写行，搬家识别（BUG-2979 / BUG-4820 / BUG-5530）修在一个入口上，别的入口
/// 照样带着旧的身份缺陷。身份规则现在只在入口里，这条规则让绕开它的写法写不出来：
///
/// - 调用 / tear-off fushi_core `FushiDatabase.upsertVideoBook`（按解析出的方法元素判：
///   声明在 `package:fushi_core/` 里名叫 `upsertVideoBook` 的实例方法）；
/// - 对视频条目表的 drift 新建 / 整行覆盖写入（按已解析的方法元素 + 静态类型判，
///   不看方法名形状之外的写法）：方法声明在 `package:drift/` 里、名字是 `into` 或以
///   `insert` / `replace` 开头，且接收者或任一实参的静态类型「指向视频条目表」——即
///   fushi_core 生成的 `$VideoBooksTable`（含其子类型），或类型实参里带它的 drift
///   类型（`TableInfo<$VideoBooksTable, …>`、`UpdateStatement<$VideoBooksTable, …>`）。
///   覆盖 `into(videoBooks)`、Batch 的 `insert / insertAll /
///   insertAllOnConflictUpdate / replace / replaceAll`、`TableStatements` 扩展的
///   `insert / insertOne / insertOnConflictUpdate / insertReturning* / replaceOne`、
///   `update(videoBooks).replace(row)`；级联（`videoBooks..insertOne(row)`）与扩展
///   显式覆盖（`TableStatements(videoBooks).insertOne(row)`，表在覆盖的实参里）同样
///   计入。`InsertStatement` 上的方法不另计：拿到它只能经 `into(...)` /
///   `table.insert()`，那一步已经计过；
/// - 字符串字面量里的 `INSERT … INTO video_books` 裸 SQL。
///
/// 改已在库的行的某几列（进度、封面、字幕选择）走 `update(videoBooks).write`，删行走
/// `delete`，都不是新建 / 整行覆盖，不归这条规则管。
///
/// 静态分析的边界（判不出来的三种写法）：drift 写入 API 的 tear-off（`final f =
/// batch.insert; f(videoBooks, …)`）；把表先擦成 `Object` / `dynamic` 再传；表经泛型
/// 类型参数传进帮手再调 drift 写入 API（`put<T extends Table, D>(TableInfo<T, D> t) =>
/// into(t).insert(…)`，调用处 `put(videoBooks)`——帮手里的静态类型只是类型参数，调用处
/// 又不是 drift 方法）。这三种写法仓库里没有，入口的身份语义由
/// `video_library_intake_test.dart` 的行为测试兜底。
class VideoRowsViaIntakeRule extends RatchetedRule {
  VideoRowsViaIntakeRule()
    : super(VideoRowsViaIntake.ledger, description: '视频条目只经入库单一入口写入');

  static const String ruleName = VideoRowsViaIntake.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    'Video rows are created only by VideoLibraryIntake ({0}): {1}',
    correctionMessage:
        'Admit the video through VideoLibraryIntake.admitLocalFiles / '
        'admitDiscTitles / admitRemoteReferences '
        '(packages/fushi_engine/lib/media/video/video_library_intake.dart); '
        'update existing rows through the column-specific update methods.',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} direct video row write(s) ({0}) in this file but '
        'found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/video_rows_via_intake.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get violationCode => code;

  @override
  LintCode get staleCode => stale;

  @override
  List<RuleSite> collect(CompilationUnit unit, RuleContext context) {
    final _Collector collector = _Collector(repoRelativePath(context)!);
    unit.accept(collector);
    return collector.sites;
  }
}

class _Collector extends RecursiveAstVisitor<void> {
  _Collector(this.path);

  final String path;
  final List<RuleSite> sites = <RuleSite>[];

  static final RegExp _sqlInsert = RegExp(
    r'\bINSERT\b[^;]*?\bINTO\s+["`]?video_books["`]?(?![\w])',
    caseSensitive: false,
  );

  void _add(AstNode node, String kind, String detail) {
    if (VideoRowsViaIntake.ledger.isUncounted(path, kind)) return;
    sites.add(RuleSite(node, kind, detail));
  }

  @override
  void visitComment(Comment node) {}

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final Element? element = node.element;
    if (element is MethodElement &&
        element.name == VideoRowsViaIntake.upsertKind &&
        _inFushiCore(element.library)) {
      _add(
        node,
        VideoRowsViaIntake.upsertKind,
        'this bypasses identity resolution (path / uid dedup, move detection, '
        'content fingerprint).',
      );
    }
    super.visitSimpleIdentifier(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (_isVideoRowDriftWrite(node)) {
      _add(
        node,
        VideoRowsViaIntake.tableInsertKind,
        'only the single write primitive inserts into / replaces rows of the '
        'video row table.',
      );
    }
    super.visitMethodInvocation(node);
  }

  /// drift 的新建 / 整行覆盖写入，且对象是视频条目表。
  static bool _isVideoRowDriftWrite(MethodInvocation node) {
    final Element? method = node.methodName.element;
    if (method is! ExecutableElement || !_inPackage(method.library, 'drift')) {
      return false;
    }
    final String name = node.methodName.name;
    if (name != 'into' &&
        !name.startsWith('insert') &&
        !name.startsWith('replace')) {
      return false;
    }
    final Expression? target = node.realTarget;
    final DartType? receiver = target?.staticType;
    if (_isInsertStatement(receiver)) return false;
    if (_refersToVideoBooks(receiver)) return true;
    // 扩展显式覆盖 `TableStatements(videoBooks).insertOne(…)`：覆盖本身没有静态类型，
    // 真正的接收者是它的实参。
    final List<Argument> receivers = target is ExtensionOverride
        ? target.argumentList.arguments
        : const <Argument>[];
    for (final Argument argument in <Argument>[
      ...receivers,
      ...node.argumentList.arguments,
    ]) {
      if (_refersToVideoBooks(argument.argumentExpression.staticType)) {
        return true;
      }
    }
    return false;
  }

  @override
  void visitSimpleStringLiteral(SimpleStringLiteral node) {
    _checkSql(node, node.value);
    super.visitSimpleStringLiteral(node);
  }

  @override
  void visitStringInterpolation(StringInterpolation node) {
    final String text = <String>[
      for (final InterpolationElement e in node.elements)
        if (e is InterpolationString) e.value else r'$',
    ].join();
    _checkSql(node, text);
    super.visitStringInterpolation(node);
  }

  void _checkSql(StringLiteral node, String text) {
    if (!_sqlInsert.hasMatch(text)) return;
    _add(
      node,
      VideoRowsViaIntake.sqlInsertKind,
      'raw SQL inserting video rows skips the single intake.',
    );
  }

  static bool _inFushiCore(LibraryElement? library) =>
      _inPackage(library, 'fushi_core');

  static bool _inPackage(LibraryElement? library, String package) {
    final Uri? uri = library?.uri;
    return uri != null &&
        uri.isScheme('package') &&
        uri.pathSegments.isNotEmpty &&
        uri.pathSegments.first == package;
  }

  static bool _isVideoBooksTable(DartType? type) {
    if (type is! InterfaceType) return false;
    return <InterfaceType>[type, ...type.element.allSupertypes].any(
      (InterfaceType t) =>
          t.element.name == r'$VideoBooksTable' &&
          _inFushiCore(t.element.library),
    );
  }

  /// 本身是视频条目表，或类型实参里带视频条目表的类型（`TableInfo<$VideoBooksTable,
  /// …>`、`UpdateStatement<$VideoBooksTable, …>`）。
  static bool _refersToVideoBooks(DartType? type) =>
      _isVideoBooksTable(type) ||
      (type is InterfaceType && type.typeArguments.any(_isVideoBooksTable));

  static bool _isInsertStatement(DartType? type) =>
      type is InterfaceType &&
      type.element.name == 'InsertStatement' &&
      _inPackage(type.element.library, 'drift');
}
