import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';

import '../ledger/boundary_failures_are_exceptions.dart';
import '../ratchet.dart';
import 'not_loaded_throws.dart';

/// `on Exception` 错误边界接得住它下游的运行期失败（BUG-5657）。
///
/// **不变式：一个 `on Exception` 错误边界的 `try` 体里，没有一次访问会以运行期 `Error` 失败、
/// 穿过这个边界。** 2026-11-30 起，接得住「没装载」的 catch-all 错误边界一律收窄成
/// `on Exception`（编程错误 `Error` 不再被吞，见 `fushi_preferences_via_prefs_core` 的
/// ready-check）；收窄之后，边界下游以 `Error` 抛出的**运行期**失败（网络 / 文件 / 源数据不符合
/// 预期——本该被边界收住、给用户错误态的）会穿过边界、变成没人接的未处理异常。
///
/// 「会以运行期 `Error` 失败」按调用图派生、跨库闭合，复用 `not_loaded_throws.dart` 的派生
/// （[DerivedFailure.runtime]），来源有两种：
/// * 显式：`throw` 一个 `Error` 子类型、又不在编程错误白名单里的值（[isRuntimeError]）。白名单
///   按**类型**认（声明库 + 类名），不按类名：装载状态 `PrefsNotLoadedError`、原生库加载失败
///   `NativeLibraryUnavailableError`（fushi_ffi_view）的子类型、`UnimplementedError`、
///   `AssertionError`；
/// * 隐式：不可信数据上会以 `Error` 失败的操作——`dynamic` / `Object` 上 `as` 成具体类型，以及
///   外部数据决定形状的 SDK 操作（[isUntrustedShapeOp]：`dynamic` 上的 `!`、JSON 形状映射 /
///   进程外映射查表结果上的 `!`、`tryParse` / `firstMatch` 结果上的 `!`、`split` 结果上可能
///   越界的定位访问）。有类型的集合上的一般访问（`l[i]`、`l.first`、值有类型的映射查表 `!`、
///   `firstWhere`）不算：它们是本进程的不变式，失败是编程错误，收窄的边界就该放它过去。
///
/// 边界：`try` 有一个 `on Exception` 子句（只经 `rethrow` / `throw` 离开的不算），而且没有
/// 子句接得住 `Error`。边界 `try` 体里（闭包体不算）的每次访问 / 抛出 / 强转，只要会抛运行期
/// `Error`、又没被边界里面的 `try` 接住，也没被同一函数里边界外面的 `try` 接住（那样失败有人
/// 处理），就计一处；嵌套的边界只计在最内层。诊断消息带派生的证据链（`[source: …]`：经过的
/// 可执行体与来源的位置），告诉改的人去哪里改。
///
/// 改法（不是放宽）：下游表达运行期状态的 `StateError` / `ArgumentError` 改抛领域
/// `Exception`；不可信数据经一层类型化解析，形状不符抛 `FormatException`（范式：
/// `packages/fushi_engine/lib/srs/srs_remote_store.dart` 的 `guard`、
/// `fushi/lib/src/srs/srs_write_relay_channel.dart` 的 `decodeSrsWriteRelayMessage`）。
///
/// 管不到的：没写 `as` 的隐式下转型（`final String s = json['k'];`，`dynamic` 赋给具体类型）——
/// 分析器的已解析 AST 里没有这个节点，要靠 `strict-casts` 把它们变成显式 `as`（BUG-5710）；
/// 解析树世界（别的库）没有静态类型，强转只认查得出操作数类型的，或操作数是下标的；
/// 虚分派只按静态目标派生；闭包体（`Future.then` 回调等）不在调用处执行，不算。
class BoundaryFailuresAreExceptions extends RatchetedRule {
  BoundaryFailuresAreExceptions()
    : super(
        BoundaryFailures.ledger,
        description: 'on Exception 错误边界接得住下游的运行期失败',
      );

  static const String ruleName = BoundaryFailures.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    'This on-Exception boundary lets a {0} escape: {1}',
    correctionMessage:
        'Throw a domain Exception for runtime failures downstream, and decode '
        'untrusted data through a typed parser that throws FormatException.',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} {0} site(s) in this file but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/boundary_failures_are_exceptions.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get violationCode => code;

  @override
  LintCode get staleCode => stale;

  @override
  List<RuleSite> collect(CompilationUnit unit, RuleContext context) {
    final LibraryElement? library = context.libraryElement;
    if (library == null) return const <RuleSite>[];
    final List<CompilationUnit> units = <CompilationUnit>[
      for (final RuleContextUnit u in context.allUnits) u.unit,
    ];
    final _Boundaries visitor = _Boundaries(
      NotLoadedThrows.of(
        library,
        context.typeSystem,
        units.isEmpty ? <CompilationUnit>[unit] : units,
      ),
    );
    unit.accept(visitor);
    return visitor.sites;
  }

  /// [node] 是不是 `on Exception` 错误边界：有一个 `on Exception` 子句（体不是只经
  /// `rethrow` / `throw` 离开），而且没有子句接得住运行期 `Error`。
  static bool isBoundary(TryStatement node, NotLoadedThrows throws) {
    if (throws.catchingClause(node, DerivedFailure.runtime) != null) {
      return false;
    }
    return node.catchClauses.any((CatchClause c) {
      final DartType? type = c.exceptionType?.type;
      return type is InterfaceType &&
          type.element.name == 'Exception' &&
          type.element.library.isDartCore &&
          !handlerAlwaysThrows(c.body);
    });
  }
}

class _Boundaries extends RecursiveAstVisitor<void> {
  _Boundaries(this.throws);

  final NotLoadedThrows throws;
  final List<RuleSite> sites = <RuleSite>[];

  @override
  void visitComment(Comment node) {}

  @override
  void visitTryStatement(TryStatement node) {
    if (BoundaryFailuresAreExceptions.isBoundary(node, throws)) {
      for (final ThrowSite site in throws.sitesOf(node.body)) {
        if (!throws.throwsAt(site, DerivedFailure.runtime)) continue;
        // 边界里面的 try 接住了，或同一函数里边界外面的 try 接住了：有人处理。
        if (throws.escape(site.node, DerivedFailure.runtime) is TryStatement) {
          continue;
        }
        if (!identical(_innermostBoundary(site.node), node)) continue;
        sites.add(
          RuleSite(
            site.node,
            BoundaryFailures.runtimeError,
            _detail(site, throws.explain(site, DerivedFailure.runtime)),
          ),
        );
      }
    }
    super.visitTryStatement(node);
  }

  /// 包着 [node] 的最内层边界（[node] 在它的 `try` 体里）。
  TryStatement? _innermostBoundary(AstNode node) {
    AstNode child = node;
    for (AstNode? p = node.parent; p != null; p = p.parent) {
      if (p is FunctionBody) return null;
      if (p is TryStatement &&
          identical(p.body, child) &&
          BoundaryFailuresAreExceptions.isBoundary(p, throws)) {
        return p;
      }
      child = p;
    }
    return null;
  }

  /// 违规说明；[chain] 是派生的证据链（经过的可执行体与来源位置），告诉改的人去哪里改。
  static String _detail(ThrowSite site, String? chain) {
    final String why = _why(site);
    return chain == null ? why : '$why [source: $chain]';
  }

  static String _why(ThrowSite site) {
    final AstNode node = site.node;
    if (node is ThrowExpression) {
      return 'it throws an Error for a runtime failure; throw a domain '
          'Exception instead';
    }
    if (site.direct != null) {
      return 'this operation on untrusted data throws an Error when the '
          'shape is wrong; decode it through a typed parser';
    }
    final Object? target = site.target;
    final String name = target is Element ? (target.displayName) : 'this call';
    return "'$name' can fail with a runtime Error downstream (an Error-typed "
        'throw, or an operation on untrusted data)';
  }
}
