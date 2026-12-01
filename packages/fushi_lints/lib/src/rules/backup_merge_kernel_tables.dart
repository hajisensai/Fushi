import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/error/error.dart';

import '../code_visitor.dart';
import '../ledger/backup_merge_kernel_tables.dart';
import '../ratchet.dart';
import 'sync_kernel_ast.dart';

/// 备份合并不碰同步内核的表（架构重构 B7，backup-merge-reimplements-sync）。
///
/// 合集、标签、作品图谱在备份合并里与在线同步走同一个内核：读备份库用清单 loader，落地
/// 只经 `applyCollectionLocalChanges` / `applyTagManifest` / `applyMediaLinkManifest`。
/// 备份合并代码（`fushi/lib/src/sync/backup_merge/`）再自己写一份 SQL / 直接摆弄
/// drift 表 / 调写这些表的 DAO，就是又长出一份与内核分叉的合并语义。
///
/// 三种命中，各按解析结果认，不按变量名认：
/// - [BackupMergeKernelTables.sqlKind]：任何字符串表达式先做常量求值——相邻字面量、
///   `+` 拼接、插值都并起来；插值 / 拼接里引用的 `const` 变量取常量值，同单元里带
///   初始化式的 `final` 局部变量 / 顶层变量 / 字段按初始化式求；求不出的段当通配——
///   再看能不能拼出内核表的 SQL 名（词边界上、至少
///   [BackupMergeKernelTables.minLiteralChars] 个字符落在已知片段上）。`'media_' + 'links'`、
///   `'${t}_links'` 都算。
/// - [BackupMergeKernelTables.tableObjectKind]：静态类型是内核表的 drift 表类（含生成的
///   `$<名>Table`）或它的 Companion 的表达式，不论经什么变量 / 别名拿到。
/// - [BackupMergeKernelTables.daoKind]：引用（调用 / 拆下 / 级联）带 `@writesSyncKernelTable`
///   标注的声明——写内核表的 DAO。标注从定义处派生：`fushi_sync_kernel_write_marked` 逼着
///   fushi_core 里每个写内核表的声明（含间接经别的带标注声明写的）都带上，所以不按方法名、
///   不按接收者类型猜；子类覆盖了带标注的成员也算（[marksKernelWrite]），构造函数、
///   带标注字段的隐式访问器同样算。给通用写入 helper 的表名形参（`@writtenTableName`）
///   传运行时才定的表名也算（拼得出内核表名的串已按 [BackupMergeKernelTables.sqlKind] 报）。
///
/// **边界**：经函数类型变量 / 动态调用间接拿到的 DAO、fushi_engine 里写好再被调用的写法，
/// 规则看不见（lint 拿不到别的库的解析结果；fushi_core 之外的声明不归标注规则管）——
/// 落地入口本身在 fushi_engine，由那边的对拍测试守语义。
class BackupMergeKernelTablesRule extends RatchetedRule {
  BackupMergeKernelTablesRule()
    : super(BackupMergeKernelTables.ledger, description: '备份合并不碰同步内核的表');

  static const String ruleName = BackupMergeKernelTables.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    "Backup merge mustn't touch sync-kernel table {0} directly: {1}",
    correctionMessage:
        'Read the backup through the manifest loaders and land through '
        'applyCollectionLocalChanges / applyTagManifest / '
        'applyMediaLinkManifest.',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} {0} reference(s) in this file but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/backup_merge_kernel_tables.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get violationCode => code;

  @override
  LintCode get staleCode => stale;

  @override
  List<RuleSite> collect(CompilationUnit unit, RuleContext context) {
    final _Collector collector = _Collector(StringEvaluator(unit));
    unit.accept(collector);
    return collector.sites;
  }
}

class _Collector extends CodeGeneralizingVisitor {
  _Collector(this.strings);

  final StringEvaluator strings;
  final List<RuleSite> sites = <RuleSite>[];

  @override
  void visitDirective(Directive node) {}

  @override
  void visitExpression(Expression node) {
    if (isStringExpression(node) && !insideStringExpression(node)) {
      final String? table = spelledKernelTable(strings.evaluate(node));
      if (table != null) {
        sites.add(
          RuleSite(
            node,
            BackupMergeKernelTables.sqlKind,
            'the string spells the table name "$table"',
          ),
        );
      }
    }
    final KernelTableType? kernel = kernelTableOfType(node.staticType);
    if (kernel != null && !parentHasSameKernelType(node)) {
      sites.add(
        RuleSite(
          node,
          BackupMergeKernelTables.tableObjectKind,
          'this expression is the drift table / companion of '
          '"${kernel.table}"',
        ),
      );
    }
    super.visitExpression(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (!node.inDeclarationContext() && marksKernelWrite(node.element)) {
      _dao(node, '${node.name} is marked @writesSyncKernelTable');
    }
    super.visitSimpleIdentifier(node);
  }

  /// `Foo()` / `Foo.new` / 重定向工厂的目标：构造函数不经 [SimpleIdentifier] 引用。
  @override
  void visitConstructorName(ConstructorName node) {
    if (marksKernelWrite(node.element)) {
      _dao(node, '${node.type} is marked @writesSyncKernelTable');
    }
    super.visitConstructorName(node);
  }

  @override
  void visitSuperConstructorInvocation(SuperConstructorInvocation node) {
    if (marksKernelWrite(node.element)) {
      _dao(node, 'the super constructor is marked @writesSyncKernelTable');
    }
    super.visitSuperConstructorInvocation(node);
  }

  @override
  void visitArgumentList(ArgumentList node) {
    for (final (
          :Argument argument,
          :FormalParameterElement parameter,
          :Expression value,
        )
        in writtenTableNameArguments(node)) {
      final String text = strings.evaluate(value);
      if (spelledKernelTable(text) == null && text.contains(wildcard)) {
        _dao(
          argument,
          'passes a run-time table name to ${parameter.name} '
          '(@writtenTableName)',
        );
      }
    }
    super.visitArgumentList(node);
  }

  void _dao(AstNode node, String detail) {
    sites.add(RuleSite(node, BackupMergeKernelTables.daoKind, detail));
  }
}
