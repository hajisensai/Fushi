import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/constant/value.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/error/error.dart';

import '../ledger/process_entry_claims_scratch_session.dart';
import '../ratchet.dart';

/// 每个进程 / 根 isolate 的入口都在专属临时根的进程会话上挂持有锁（架构重构 D5）。
///
/// 被守住的那类问题：入口集合是钉死的名单（以前只有 `main()` 与服务端 `serve` 认领），
/// 新入口——Android `:popup` / `:second_screen` 进程的 `popupMain` / `secondScreenMain`、
/// 主进程里的无界面引擎、workmanager 的后台引擎、服务端的离线子命令——从不经过名单里
/// 的那几处，它们的在途文件就落在没有锁保护的地方。
///
/// 入口按机制枚举，不按名单：
///
/// - `@pragma('vm:entry-point')` 的顶层函数（kind [ProcessEntries.entryPointKind]）：
///   engine / 插件按名字找来起根 isolate 的入口；
/// - `main`（kind [ProcessEntries.mainKind]）：`fushi/lib/**` 里的（`flutter run -t`
///   可以指任何一个）与各包 `bin/` 下的。
///
/// 每个入口的函数体里要调：app（`fushi/lib/`）的调宿主装配
/// `installEntryPointHostBindings()`（它第一件事就是认领，见 fushi
/// `test/build/entry_point_host_bindings_guard_test.dart`）；别处的调 fushi_core 的
/// `claimScratchSession()`。函数体里有 `runApp(` 的，要在它之前调。只有一句「转调另一个
/// 入口」的（`main.dart` 里为了让引擎在根库找到入口而写的 `x.popupMain();`）不算：被转调
/// 的那个自己也是入口，在它自己那里查。
///
/// 调用按解析出的元素判（函数名 + 声明它的库），不按文本。
class ProcessEntryClaimsScratchSession extends RatchetedRule {
  ProcessEntryClaimsScratchSession()
    : super(ProcessEntries.ledger, description: '进程入口必经会话认领');

  static const String ruleName = ProcessEntries.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    'This {0} entry does not claim a scratch session: {1}',
    correctionMessage:
        'Call installEntryPointHostBindings() (app) or claimScratchSession() '
        '(packages) at the start of the entry, before runApp.',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} unclaimed {0} entr(y/ies) in this file but found '
        '{2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/'
        'process_entry_claims_scratch_session.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get violationCode => code;

  @override
  LintCode get staleCode => stale;

  @override
  List<RuleSite> collect(CompilationUnit unit, RuleContext context) {
    final String path = repoRelativePath(context)!;
    final bool app = path.startsWith(ProcessEntries.appScope);
    final bool mainFile = app || path.contains('/bin/');
    // app 的宿主装配在 app 包自己的库里：按当前库所在的包拼出它的 URI。
    final Uri? self = context.libraryElement?.uri;
    final String appPackage = self != null && self.isScheme('package')
        ? self.pathSegments.first
        : '';
    final (String library, String function) = app
        ? (
            'package:$appPackage/${ProcessEntries.appInstallerPath}',
            ProcessEntries.appInstaller,
          )
        : (ProcessEntries.claimLibrary, ProcessEntries.claim);
    final List<RuleSite> sites = <RuleSite>[];
    for (final CompilationUnitMember member in unit.declarations) {
      if (member is! FunctionDeclaration) continue;
      final Annotation? pragma = _entryPointPragma(member.metadata);
      final String? kind = pragma != null
          ? ProcessEntries.entryPointKind
          : (mainFile && member.name.lexeme == 'main'
                ? ProcessEntries.mainKind
                : null);
      if (kind == null) continue;
      final FunctionBody body = member.functionExpression.body;
      if (_isForwarder(body)) continue;
      final _Calls calls = _Calls(library, function);
      body.accept(calls);
      final String? problem = calls.claim == null
          ? 'it never calls $function().'
          : (calls.runApp != null && calls.runApp! < calls.claim!
                ? '$function() comes after runApp.'
                : null);
      if (problem == null) continue;
      sites.add(
        RuleSite(
          pragma ?? member.functionExpression.parameters ?? member,
          kind,
          problem,
        ),
      );
    }
    return sites;
  }

  /// [metadata] 里的 `@pragma('vm:entry-point')`（`dart:core` 的 `pragma`）。
  static Annotation? _entryPointPragma(NodeList<Annotation> metadata) {
    for (final Annotation annotation in metadata) {
      final Element? element = annotation.element;
      final Element? owner = element is ConstructorElement
          ? element.enclosingElement
          : element;
      if (owner is! InterfaceElement ||
          owner.name != 'pragma' ||
          owner.library.uri.toString() != 'dart:core') {
        continue;
      }
      final List<Argument>? arguments = annotation.arguments?.arguments;
      final Argument? first = arguments == null || arguments.isEmpty
          ? null
          : arguments.first;
      if (first is StringLiteral && first.stringValue == 'vm:entry-point') {
        return annotation;
      }
    }
    return null;
  }

  /// 函数体只有一句「调另一个 `@pragma('vm:entry-point')` 顶层函数」。
  static bool _isForwarder(FunctionBody body) {
    final Expression? only = switch (body) {
      ExpressionFunctionBody(:final Expression expression) => expression,
      BlockFunctionBody(:final Block block)
          when block.statements.length == 1 &&
              block.statements.single is ExpressionStatement =>
        (block.statements.single as ExpressionStatement).expression,
      _ => null,
    };
    if (only is! MethodInvocation) return false;
    final Element? target = only.methodName.element;
    return target is TopLevelFunctionElement &&
        target.metadata.annotations.any((ElementAnnotation a) {
          final DartObject? value = a.computeConstantValue();
          return value != null &&
              value.type?.element?.name == 'pragma' &&
              value.getField('name')?.toStringValue() == 'vm:entry-point';
        });
  }
}

/// 函数体里第一处认领调用与第一处 `runApp(` 的偏移。
class _Calls extends RecursiveAstVisitor<void> {
  _Calls(this.library, this.function);

  final String library;
  final String function;
  int? claim;
  int? runApp;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final Element? element = node.methodName.element;
    if (element is TopLevelFunctionElement) {
      if (element.name == function &&
          element.library.uri.toString() == library) {
        claim ??= node.offset;
      } else if (element.name == 'runApp') {
        runApp ??= node.offset;
      }
    }
    super.visitMethodInvocation(node);
  }
}
