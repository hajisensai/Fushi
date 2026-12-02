import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';

import '../code_visitor.dart';
import '../ledger/preferences_via_prefs_core.dart';
import '../ratchet.dart';
import '../syntactic_receiver.dart';
import 'not_loaded_throws.dart';
import 'sql_text.dart';

/// `preferences` 表只经偏好的单一入口读写，偏好不靠「装载了没有」改道（架构重构 F2 / F4）。
///
/// 进程内偏好只有一份缓存（`PrefsCore`，每条连接一份），它只由整表装载与连接的提交报告
/// 推进。活连接上任何绕开入口的读写都会让缓存与库分叉：不报告地改行 = 缓存留着旧值；
/// 自己扫表装一份 = 第二份会过期的副本；直接订表变化 = 第二条变化通道。入口是
/// `FushiDatabase` 的偏好 API 与 `PrefsCore` 的持久层适配，全在
/// [PreferencesViaPrefsCore.entry] 一个文件里（账本里登记为不计数）。
///
/// 每一类先写它守的不变式，再按已解析元素 / 静态类型 / 局部数据流认，不按写法认：
///
/// * `table`——**不变式：drift 为 `preferences` 生成的表访问器只在入口里被取到。**
///   判引用解析出的 getter 的返回类型是不是生成的表类 `$PreferencesTable` 或它的
///   manager（按声明库认）。`batch` / `all().get()` / `deleteAll()` / `managers` 都得先
///   拿到它；lambda 形参 `(t) => t.key...` 不是 getter，不重复计数。
/// * `sql`——**不变式：交给执行原语的 SQL 文本求值后，没有一个表引用（去掉 schema 限定与
///   引号后的表标识符）是 `preferences`。** 只看值流到执行原语的字符串（[SqlSinks]：
///   drift / sqlite3 里收 SQL 文本的方法的第一个位置实参，按已解析元素认；值经本库的
///   变量、函数返回值、本库函数的形参、条件式分支、集合字面量 + for-in、dart:core 字符串 /
///   `Iterable` 上返回字符串的方法如 `trim` / `join` / `replaceAll` 流过去），报错
///   信息、日志这类散文里的 `from preferences` 不是 SQL。按最外层字符串表达式整串求值（相邻字面量、插值、
///   字符串 `+`；const 变量代入常量值，本文件里有初始化式的 final 变量代入初始化式求值
///   的结果，其余运行期的值换成占位记号），再按 SQL 词法切词：跳过字符串字面量与注释，
///   在 `FROM` / `JOIN` / `INTO` / `UPDATE [OR x]` / `TABLE [IF [NOT] EXISTS]` /
///   `RENAME TO` / `INDEX` 与 `TRIGGER` 语句里的 `ON` 后面读表引用；`FROM` 后面按逗号
///   分隔的表列表逐个读（每个可带 schema 限定与别名），`(` 开头的子查询跳过、由它自己
///   的 `FROM` 计。每个表引用各算一处。
/// * `all-tables`——**不变式：不点名的全表遍历只在登记处。** `allTables` /
///   `allSchemaEntities`（声明在数据库库或 drift 里）。
/// * `seed-rows`——**不变式：不装载就塞缓存的 `PrefsCore.seedRows` 只给测试夹具。**
/// * `ready-check`——**不变式：应用 / 偏好的装载状态每被读成一个值，就是一个「还没就绪
///   走另一条路」的分支点；只有账本里写明生产理由的生命周期门可以有。** 来源按元素上的
///   `@loadState` 标记认（fushi_core 的 `LoadState`，按注解常量的静态类型与声明库认，
///   不按成员名）：
///   - 读带标记的字段 / 成员各算一处；写（赋值左边）不算；`x ?? (throw …)` 与 `x!`
///     是「非空或抛」、不给默认值，不算；带标记成员自己的体里读来源不算（计在使用方）。
///   - 局部数据流：值来自装载状态的局部变量、局部函数，以及本库（含全部 part）里的私有
///     字段 / getter / 方法 / 顶层变量与函数（初始化式、赋值右边、返回值里读到了装载
///     状态——闭包体除外），本身也是来源：流进它们的那次读取不算，读它们的每一处算。
///     闭包体里的读取就地计数（`select((m) => m.isInitialised)`、`ready: () => …`）。
///     集合字面量、条件式、调用实参里的读取都算「值来自装载状态」。
///   - **靠异常问也是问**（不变式：在 `try` 里做一次「没就绪就抛」的访问、并且有 `catch`
///     接得住那个失败，就是一处「没就绪走另一条路」）。「没就绪就抛」按调用图派生、跨库
///     闭合（`not_loaded_throws.dart` 的 [NotLoadedThrows]）：一个可执行体自己的体里有一处
///     没被自己接住的 `throw PrefsNotLoadedError`、对带 `@throwsUntilLoaded` 元素的访问、
///     对外部登记实例 riverpod `ProviderScope.containerOf`（失败类型 `StateError`）的访问，
///     经 riverpod 的 `watch` / `read` / `listen` / `refresh` 读 provider（执行它的创建函数
///     与 `.select` 的选择函数——provider 按变量认，family 调用、`.notifier` / `.future`
///     一并认），
///     或对另一个这类可执行体的访问（读 getter、调方法 / 函数 / 构造函数、写 setter；
///     `async` / 生成器体只在 `await` 它时算），它就是这类可执行体——`AppModel` 上的
///     `bool get x => prefsRepo.x` 转发、`PreferencesRepository` / `ReaderSettings` 的类型化
///     getter、别的库的公开 helper 都由体派生，不靠标记。「接得住」按类型系统判：`catch`
///     子句没有 `on`，或失败类型是 `on` 类型的子类型（`Object` / `Error` / `StateError` /
///     专用类型都算，无关类型不算），按 Dart 语义只看源码顺序里第一个覆盖它的子句，那个子句
///     只经 `rethrow` / `throw` 离开（日志 / 清理后重抛、`on PrefsNotLoadedError { rethrow; }`）
///     就不算接住、失败继续往外走（这样的包装函数本身也派生成「没就绪就抛」）；每次访问只计在
///     最内层接住它的 `try` 上。接住它的子句体只有一句对 `@failureOutlet` 出口的调用、`try` 又是
///     终态（返回 `void` / `Future<void>` 的具名函数体的最后一条语句）时，这个 `try` 按调用方计
///     一处、不按访问计；出口的声明本身不计（见 [_Collector.visitTryStatement]）。
///   - 宿主缺席的另一种问法：按祖先探一下有没有 riverpod 的 `ProviderScope` /
///     `UncontrolledProviderScope`（`BuildContext` 的
///     `getElementForInheritedWidgetOfExactType` / `dependOnInheritedWidgetOfExactType` /
///     `getInheritedWidgetOfExactType` / `findAncestorWidgetOfExactType`，类型实参解析到
///     riverpod 的那两个类）的，每次探计一处；类型实参是带 `@loadState` 的
///     `InheritedWidget`（把已装载状态递给子树的宿主，例如 `ShortcutBindingScope`）同样计，
///     除非结果当必有用（`?? (throw …)` / `!`，宿主缺席就抛、不给默认值）。
///
/// 管不到的（写在这里，靠行为测试守）：表名本身运行期才知道（`'FROM $table'`）、
/// `TableUpdateQuery.onTableName` 这类按字符串点名的 drift API；`@loadState` 的跨库转发——
/// 公开成员读了装载状态，体里那次读取就地计一处，但别的库对这个公开成员的读取看不到
/// （需要它对外暴露时加 `@loadState`，读它的地方就都计）；注入的闭包（构造参数传进来的
/// `bool Function()`）在调用方计一处、被调方看不到；没有带 `@loadState` 的新装载状态
/// 字段（新来源须标记）。「没就绪就抛」的派生：跨库取的是解析树、名字按元素模型解析，
/// 查不出元素的（无类型注解又无初始化式的局部——别的库里 provider 创建函数不写类型的
/// `(ref)` 也在内、动态调用、扩展成员、运算符方法、函数类型的值）不当访问；返回 provider
/// 的函数（`prefProvider(key)`）不经返回值追到 provider，那个函数要带 `@throwsUntilLoaded`；闭包体里的访问不在闭包所在处执行，不算；虚分派只按静态目标派生——
/// 经接口 / 基类的静态类型访问时，看不见别的库里覆盖它的实现（分析器插件的规则同步运行，
/// 拿不到导入闭包以外库的元素模型：`AnalysisSession.getLibraryByUri` 是异步的），这类访问
/// 的后续读取（`host.prefsRepo.x` 的 `.x`）照样由体派生；构造时隐式的 `super()` 不当访问；
/// 别的库里经包装函数传进执行原语的 SQL 文本（sql 只追本库的数据流）看不到；`Future.catchError` /
/// `runZonedGuarded` 这类不经 `catch` 子句的接法看不到；IDE 里只改别的库的函数体时，本库
/// 的诊断要等本库重新分析才更新（命令行 / 门每次都全新分析）。这些靠
/// `prefs_single_cache_guard_test` 的行为用例守（没装载就读抛的是专用类型、不被转成默认
/// 值）。库会话本身的 `DatabaseSession.isOpen` / `isClosed` 是资源作用域的生命周期（登记
/// 被拒），不是装载状态，不标记；`AppModel` 只经带标记的 `isDatabaseReady` 对外暴露「这一代
/// 库开着没有」。
class PreferencesViaPrefsCoreRule extends RatchetedRule {
  PreferencesViaPrefsCoreRule()
    : super(
        PreferencesViaPrefsCore.ledger,
        description: 'preferences 表只经偏好入口读写',
      );

  static const String ruleName = PreferencesViaPrefsCore.ruleName;

  /// drift 为 `preferences` 生成的、能读写这张表的类（声明在 fushi_core 的库文件里）。
  static const Set<String> tableClasses = <String>{
    r'$PreferencesTable',
    r'$$PreferencesTableTableManager',
  };

  /// 生成表类所在的库（`database.g.dart` 是它的 part）。
  static final Uri databaseLibrary = Uri.parse(
    'package:fushi_core/src/database/database.dart',
  );

  static final Uri prefsCoreLibrary = Uri.parse(
    'package:fushi_core/src/prefs/prefs_core.dart',
  );

  static const LintCode code = LintCode(
    ruleName,
    "Don't touch the preferences table outside the preference entry ({0}): {1}",
    correctionMessage:
        'Read and write preferences through FushiDatabase.getPref / '
        'getPrefsByPrefix / setPref / putPrefStateRow / deletePrefStateRows / '
        'writePrefRowsDirect / watchPref* (database_prefs_media.part.dart), or '
        'through PrefsCore (appPrefsCore(db) / prefsRepo / prefProvider). Read '
        'preferences directly after initialisation instead of branching on the '
        'load state.',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} preferences-table access(es) of kind {0} in this '
        'file but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/preferences_via_prefs_core.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get violationCode => code;

  @override
  LintCode get staleCode => stale;

  @override
  List<RuleSite> collect(CompilationUnit unit, RuleContext context) {
    final List<CompilationUnit> units = <CompilationUnit>[
      for (final RuleContextUnit u in context.allUnits) u.unit,
    ];
    final LibraryElement? library = context.libraryElement;
    return sitesIn(
      unit,
      repoRelativePath(context)!,
      libraryUnits: units.isEmpty ? <CompilationUnit>[unit] : units,
      throws: library == null
          ? null
          : NotLoadedThrows.of(library, context.typeSystem, units),
    );
  }

  /// [unit]（仓库相对路径 [path]）里的全部命中，豁免前（不计数的位置已排除）。
  /// [libraryUnits] 是它所在库的全部编译单元（局部数据流按整个库求）；[throws] 是这个
  /// 库上的「没就绪就抛」派生（没有元素模型时为 null，靠异常问的那几类不查）。
  static List<RuleSite> sitesIn(
    CompilationUnit unit,
    String path, {
    required List<CompilationUnit> libraryUnits,
    required NotLoadedThrows? throws,
  }) {
    final FinalInitializers finals = FinalInitializers();
    unit.accept(finals);
    final _LoadStateFlow flow = _LoadStateFlow.of(libraryUnits);
    final _Collector collector = _Collector(
      path,
      SqlTextEvaluator(finals.map),
      flow,
      throws,
      SqlSinks(libraryUnits),
    );
    unit.accept(collector);
    return collector.sites;
  }

  /// [type] 是不是生成的 `preferences` 表类 / manager（按声明库认）。
  static bool isTableType(DartType? type) {
    if (type is! InterfaceType) return false;
    final InterfaceElement element = type.element;
    return tableClasses.contains(element.name) &&
        element.library.uri == databaseLibrary;
  }

  /// [text]（求值后的 SQL）里表标识符是 `preferences` 的表引用个数。
  static int preferencesTableRefs(String text) =>
      SqlTables(sqlTokens(text), 'preferences').count();
}

// ── ready-check：装载状态的局部数据流 ─────────────────────────────────────

/// 一个编译单元里由装载状态派生出来的局部值（见规则文档 ready-check）。
final class _LoadStateFlow {
  _LoadStateFlow._();

  final Set<Element> derived = <Element>{};

  /// [units]：一个库的全部编译单元（私有成员在整个库里传播，含全部 part）。
  static _LoadStateFlow of(List<CompilationUnit> units) {
    final _LoadStateFlow flow = _LoadStateFlow._();
    final _FlowTargets targets = _FlowTargets();
    for (final CompilationUnit unit in units) {
      unit.accept(targets);
    }
    bool changed = true;
    while (changed) {
      changed = false;
      for (final (Element, AstNode) t in targets.items) {
        final Element target = t.$1;
        if (flow.derived.contains(target) || !flow._propagates(target)) {
          continue;
        }
        if (flow.dependsOn(t.$2)) {
          flow.derived.add(target);
          changed = true;
        }
      }
    }
    return flow;
  }

  /// [target] 能不能当传播目标：局部变量 / 局部函数，以及库私有的成员与顶层声明（库外
  /// 看不到它们，读它们的地方全在这个库里）。
  bool _propagates(Element target) {
    if (target is LocalVariableElement || target is LocalFunctionElement) {
      return true;
    }
    if (target is FormalParameterElement) return false;
    final String? name = target.name;
    return name != null && name.startsWith('_');
  }

  /// [node] 是不是装载状态的一次读取（来源或派生值；写、非空或抛不算）。
  bool isObservation(SimpleIdentifier node) {
    final Element? element = node.element;
    // 类上的 `@loadState` 标的是宿主（[_ProviderScopeProbe]），类名 / 构造函数名不是值。
    if (element is InterfaceElement || element is ConstructorElement) {
      return false;
    }
    final Element? canon = canonElement(element);
    final bool source = hasLoadState(element);
    if (!source && (canon == null || !derived.contains(canon))) return false;
    if (!node.inGetterContext()) return false;
    if (source && _nonNullOrThrow(node)) return false;
    return true;
  }

  /// [expr] 的值来不来自装载状态：子树里（闭包体除外）有一次读取，且从它到 [expr]
  /// 一路都是「值的流动」（[valueFlows]）——经过条件位置就是在那里分支了，不再往下传。
  bool dependsOn(AstNode expr) {
    final _Finder finder = _Finder(this);
    expr.accept(finder);
    for (final SimpleIdentifier site in finder.sites) {
      AstNode child = site;
      AstNode? p = site.parent;
      bool flows = true;
      while (!identical(child, expr) && p != null) {
        if (!valueFlows(child, p)) {
          flows = false;
          break;
        }
        child = p;
        p = p.parent;
      }
      if (flows) return true;
    }
    return false;
  }

  /// [child] 的值是不是原样（或变换后）成了 [parent] 的值的一部分：成员访问、取反、
  /// 比较、算术、集合 / 记录元素、条件式的两个分支、`??` 的右边、字符串插值……
  /// 条件位置（`?:` / `if` / `switch` 的判断、`&&` / `||` 的操作数、`??` 的左边）与
  /// 调用实参不是：值在那里被分支 / 交给别人了。
  static bool valueFlows(AstNode child, AstNode parent) {
    if (parent is ParenthesizedExpression ||
        parent is PrefixedIdentifier ||
        parent is PropertyAccess ||
        parent is PrefixExpression ||
        parent is PostfixExpression ||
        parent is AsExpression ||
        parent is IsExpression ||
        parent is AwaitExpression ||
        parent is ListLiteral ||
        parent is SetOrMapLiteral ||
        parent is MapLiteralEntry ||
        parent is RecordLiteral ||
        parent is RecordLiteralNamedField ||
        parent is SpreadElement ||
        parent is InterpolationExpression ||
        parent is StringInterpolation ||
        parent is CascadeExpression) {
      return true;
    }
    if (parent is MethodInvocation) {
      return identical(child, syntacticReceiver(parent)) ||
          identical(child, parent.methodName);
    }
    if (parent is FunctionExpressionInvocation) {
      return identical(child, parent.function);
    }
    if (parent is ConditionalExpression) {
      return !identical(child, parent.condition);
    }
    if (parent is IfElement) return !identical(child, parent.expression);
    if (parent is SwitchExpressionCase) {
      return identical(child, parent.expression);
    }
    if (parent is SwitchExpression) {
      return !identical(child, parent.expression);
    }
    if (parent is BinaryExpression) {
      final String op = parent.operator.lexeme;
      if (op == '&&' || op == '||') return false;
      if (op == '??') return identical(child, parent.rightOperand);
      return true;
    }
    return false;
  }

  /// `x ?? (throw …)` / `x!`：拿不到就抛，不给默认值。
  static bool _nonNullOrThrow(SimpleIdentifier node) {
    AstNode full = node;
    final AstNode? parent = node.parent;
    if (parent is PrefixedIdentifier && parent.identifier == node) {
      full = parent;
    } else if (parent is PropertyAccess && parent.propertyName == node) {
      full = parent;
    }
    AstNode? up = full.parent;
    while (up is ParenthesizedExpression) {
      full = up;
      up = up.parent;
    }
    if (up is PostfixExpression && up.operator.lexeme == '!') return true;
    return up is BinaryExpression &&
        up.operator.lexeme == '??' &&
        up.leftOperand == full &&
        up.rightOperand.unParenthesized is ThrowExpression;
  }
}

/// 传播目标与流进它的表达式：变量的初始化式、赋值右边、函数的返回值。
class _FlowTargets extends CodeVisitor {
  final List<(Element, AstNode)> items = <(Element, AstNode)>[];

  void _add(Element? target, AstNode expr) {
    final Element? canon = canonElement(target);
    if (canon != null) items.add((canon, expr));
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    final Expression? init = node.initializer;
    if (init != null) _add(node.declaredFragment?.element, init);
    super.visitVariableDeclaration(node);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    _add(node.writeElement, node.rightHandSide);
    super.visitAssignmentExpression(node);
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    _addBody(node.declaredFragment?.element, node.body);
    super.visitMethodDeclaration(node);
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    _addBody(node.declaredFragment?.element, node.functionExpression.body);
    super.visitFunctionDeclaration(node);
  }

  void _addBody(Element? target, FunctionBody body) {
    if (body is ExpressionFunctionBody) {
      _add(target, body.expression);
      return;
    }
    final _Returns returns = _Returns();
    body.accept(returns);
    for (final Expression e in returns.values) {
      _add(target, e);
    }
  }
}

/// 一个函数体自己的 `return e`（闭包与局部函数的不算）。
class _Returns extends CodeVisitor {
  final List<Expression> values = <Expression>[];

  @override
  void visitFunctionExpression(FunctionExpression node) {}

  @override
  void visitReturnStatement(ReturnStatement node) {
    final Expression? e = node.expression;
    if (e != null) values.add(e);
  }
}

class _Finder extends CodeVisitor {
  _Finder(this.flow);

  final _LoadStateFlow flow;
  final List<SimpleIdentifier> sites = <SimpleIdentifier>[];

  @override
  void visitFunctionExpression(FunctionExpression node) {}

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (flow.isObservation(node)) sites.add(node);
  }
}

class _Collector extends CodeVisitor {
  _Collector(this.path, this.sqlText, this.flow, this.throws, this.sinks);

  final String path;
  final SqlTextEvaluator sqlText;
  final _LoadStateFlow flow;
  final NotLoadedThrows? throws;
  final SqlSinks sinks;
  final List<RuleSite> sites = <RuleSite>[];

  void _add(AstNode node, String kind, String detail) {
    if (PreferencesViaPrefsCore.ledger.isUncounted(path, kind)) return;
    sites.add(RuleSite(node, kind, detail));
  }

  @override
  void visitComment(Comment node) {}

  /// `@throwsUntilLoaded` 只补派生看不见的地方：抽象 / external 成员（没有体）与返回
  /// riverpod provider 的函数（不经返回值追到 provider）。有体的成员由体派生，再标就是
  /// 与派生漂移的第二份真相（复审 wave1i nit），一律报、不吃额度。
  @override
  void visitAnnotation(Annotation node) {
    final DartType? type = node.elementAnnotation?.computeConstantValue()?.type;
    // 失败出口（fushi_core 的 `FailureOutlet`）：计数在每个把失败交给它的 `try` 上（见
    // [visitTryStatement]），声明本身不计。只有方法 / 函数能当出口（catch 体对它的调用才认得出来），
    // 标在别处一律报、不吃额度。
    if (type is InterfaceType &&
        type.element.name == 'FailureOutlet' &&
        type.element.library.uri == loadStateLibrary) {
      final AstNode? declaration = node.parent;
      if (declaration is! MethodDeclaration &&
          declaration is! FunctionDeclaration) {
        sites.add(
          RuleSite(
            node,
            PreferencesViaPrefsCore.readyCheck,
            '@failureOutlet only marks a method or function: a catch clause '
            'hands its failure to an outlet by calling it',
            allowable: false,
          ),
        );
      }
    }
    if (type is InterfaceType &&
        type.element.name == 'ThrowsUntilLoaded' &&
        type.element.library.uri == loadStateLibrary &&
        !_markerNeeded(node.parent)) {
      sites.add(
        RuleSite(
          node,
          PreferencesViaPrefsCore.readyCheck,
          '@throwsUntilLoaded on a member with a body duplicates what the '
          'derivation reads from the body; keep it only on abstract / external '
          'members and on functions that return a riverpod provider',
          allowable: false,
        ),
      );
    }
    super.visitAnnotation(node);
  }

  /// 标记放在 [declaration] 上是不是派生的边界（见 [visitAnnotation]）。
  static bool _markerNeeded(AstNode? declaration) {
    bool returnsProvider(ExecutableElement? e) {
      final DartType? ret = e?.returnType;
      return ret is InterfaceType && isRiverpodLibrary(ret.element.library.uri);
    }

    return switch (declaration) {
      // 没有体（抽象 / external）的体是 EmptyFunctionBody。
      MethodDeclaration() =>
        declaration.body is EmptyFunctionBody ||
            returnsProvider(declaration.declaredFragment?.element),
      FunctionDeclaration() =>
        declaration.functionExpression.body is EmptyFunctionBody ||
            returnsProvider(declaration.declaredFragment?.element),
      FieldDeclaration() =>
        declaration.abstractKeyword != null ||
            declaration.externalKeyword != null,
      _ => false,
    };
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (flow.isObservation(node) && !_flowsIntoDerived(node)) {
      if (!_insideLoadStateMember(node)) {
        _add(
          node,
          PreferencesViaPrefsCore.readyCheck,
          'branching on the load state outside a registered lifecycle gate '
          'serves defaults as if they were user settings',
        );
      }
      return;
    }
    final Element? element = node.element;
    if (element is GetterElement) {
      if (PreferencesViaPrefsCoreRule.isTableType(element.returnType)) {
        _add(
          node,
          PreferencesViaPrefsCore.table,
          'drift access to the preferences table bypasses the preference '
          'cache and its commit reports',
        );
        return;
      }
      if ((element.name == 'allTables' ||
              element.name == 'allSchemaEntities') &&
          _isDatabaseMember(element)) {
        _add(
          node,
          PreferencesViaPrefsCore.allTables,
          'iterating every table reaches preferences without naming it',
        );
      }
      return;
    }
    if (element is MethodElement && element.name == 'seedRows') {
      final Element? owner = element.enclosingElement;
      if (owner is! ClassElement ||
          owner.name != 'PrefsCore' ||
          owner.library.uri != PreferencesViaPrefsCoreRule.prefsCoreLibrary) {
        return;
      }
      _add(
        node,
        PreferencesViaPrefsCore.seedRows,
        'seedRows marks a live cache loaded without reading the table '
        '(test fixtures only)',
      );
    }
  }

  /// [node] 这次读取是不是作为值流进了一个派生值（变量初始化式 / 赋值右边 / 派生函数
  /// 的返回值，一路 [_LoadStateFlow.valueFlows]）：那样计在读派生值的地方，这里不算。
  bool _flowsIntoDerived(SimpleIdentifier node) {
    AstNode child = node;
    AstNode? p = node.parent;
    while (p != null) {
      if (p is VariableDeclaration && identical(p.initializer, child)) {
        return _isDerived(p.declaredFragment?.element);
      }
      if (p is AssignmentExpression && identical(p.rightHandSide, child)) {
        return _isDerived(p.writeElement);
      }
      if (p is ExpressionFunctionBody || p is ReturnStatement) {
        return _isDerived(_functionOf(p));
      }
      if (!_LoadStateFlow.valueFlows(child, p)) return false;
      child = p;
      p = p.parent;
    }
    return false;
  }

  bool _isDerived(Element? element) {
    final Element? canon = canonElement(element);
    return canon != null && flow.derived.contains(canon);
  }

  /// [node] 所在函数体属于哪个具名函数（闭包返回 null）。
  static Element? _functionOf(AstNode node) {
    final FunctionBody? body = node.thisOrAncestorOfType<FunctionBody>();
    final AstNode? owner = body?.parent;
    if (owner is MethodDeclaration) return owner.declaredFragment?.element;
    if (owner is FunctionExpression) {
      final AstNode? decl = owner.parent;
      if (decl is FunctionDeclaration) return decl.declaredFragment?.element;
    }
    return null;
  }

  /// [node] 在带 `@loadState` 的成员（原样暴露装载状态的那几个）体里。
  static bool _insideLoadStateMember(AstNode node) {
    for (AstNode? p = node.parent; p != null; p = p.parent) {
      if (p is MethodDeclaration) {
        return hasLoadState(p.declaredFragment?.element);
      }
      if (p is FunctionDeclaration && p.parent is CompilationUnit) {
        return hasLoadState(p.declaredFragment?.element);
      }
    }
    return false;
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (_ProviderScopeProbe.isProbe(node)) {
      _add(
        node.methodName,
        PreferencesViaPrefsCore.readyCheck,
        'probing for a ProviderScope to fall back when there is none serves '
        'defaults as if they were user settings; hosts always have one',
      );
    }
    super.visitMethodInvocation(node);
  }

  /// 靠异常问：`try` 体里（闭包体不算）一次会抛的访问，最内层接得住它的就是这个 `try`，
  /// 计一处（两种失败任一种算，同一处不重复计）。
  ///
  /// 例外是「交给失败出口」（fushi_core 的 `@failureOutlet`）：接住它的子句体只有一句对出口的调用、
  /// 并且这个 `try` 是终态（[_terminal]：catch 之后控制流直接落到函数结束、函数不返回值），失败在
  /// 出口落成用户看得见的终态，没有一条路能把默认值带出去——这个 `try` 按调用方计**一处**（报在
  /// 对出口的调用上），不按访问计。不是终态的（catch 之后还有语句、函数有返回值）照常按访问计：
  /// 交给出口之后再 `return v` 就是拿默认值冒充用户设置。
  @override
  void visitTryStatement(TryStatement node) {
    final NotLoadedThrows? t = throws;
    if (t != null && node.catchClauses.isNotEmpty) {
      final bool terminal = _terminal(node);
      AstNode? handOff;
      for (final ThrowSite site in t.sitesOf(node.body)) {
        bool asked = false;
        for (final DerivedFailure f in DerivedFailure.notLoaded) {
          if (!identical(t.escape(site.node, f), node) ||
              !t.throwsAt(site, f)) {
            continue;
          }
          final Block handler = t.catchingClause(node, f)!.body;
          if (terminal && handlerHandsToOutlet(handler)) {
            handOff ??= handler.statements.single;
          } else {
            asked = true;
          }
        }
        if (asked) {
          _add(
            site.node,
            PreferencesViaPrefsCore.readyCheck,
            'catching the not-loaded failure to take another path serves '
            'defaults as if they were user settings; read after loading instead',
          );
        }
      }
      if (handOff != null) {
        _add(
          handOff,
          PreferencesViaPrefsCore.readyCheck,
          'handing the not-loaded failure to a failure outlet is a lifecycle '
          'gate: register the terminal state the user sees (never defaults)',
        );
      }
    }
    super.visitTryStatement(node);
  }

  /// [node] 是不是终态的 `try`：它是具名方法 / 函数块体的最后一条语句（catch 之后没有可达语句，
  /// 直接落到函数结束），那个函数返回 `void` / `Future<void>`（没有返回值能把默认值带给调用方）。
  /// 闭包、嵌套在别的语句里的 `try` 都不是。
  static bool _terminal(TryStatement node) {
    final AstNode? block = node.parent;
    if (block is! Block || !identical(block.statements.last, node)) {
      return false;
    }
    final AstNode? body = block.parent;
    if (body is! BlockFunctionBody || body.isGenerator) return false;
    final AstNode? owner = body.parent;
    final ExecutableElement? element = switch (owner) {
      MethodDeclaration() => owner.declaredFragment?.element,
      FunctionExpression(parent: final FunctionDeclaration declaration) =>
        declaration.declaredFragment?.element,
      _ => null,
    };
    final DartType? ret = element?.returnType;
    if (ret is VoidType) return true;
    return ret is InterfaceType &&
        ret.isDartAsyncFuture &&
        ret.typeArguments.length == 1 &&
        ret.typeArguments.single is VoidType;
  }

  @override
  void visitSimpleStringLiteral(SimpleStringLiteral node) {
    _sqlRoot(node);
    super.visitSimpleStringLiteral(node);
  }

  @override
  void visitAdjacentStrings(AdjacentStrings node) {
    _sqlRoot(node);
    super.visitAdjacentStrings(node);
  }

  @override
  void visitStringInterpolation(StringInterpolation node) {
    _sqlRoot(node);
    super.visitStringInterpolation(node);
  }

  @override
  void visitBinaryExpression(BinaryExpression node) {
    if (SqlTextEvaluator.isConcat(node)) _sqlRoot(node);
    super.visitBinaryExpression(node);
  }

  /// [node] 是最外层的字符串表达式时，整串求值后切词计数一次；它的片段（相邻字面量的
  /// 一段、插值里的表达式、`+` 的操作数）不是最外层，不会再算。
  void _sqlRoot(Expression node) {
    if (!SqlTextEvaluator.isRoot(node)) return;
    final int n = PreferencesViaPrefsCoreRule.preferencesTableRefs(
      sqlText.text(node),
    );
    if (n == 0 || !sinks.reaches(node)) return;
    for (int i = 0; i < n; i++) {
      _add(
        node,
        PreferencesViaPrefsCore.sql,
        'raw SQL on the preferences table bypasses the preference cache',
      );
    }
  }

  /// [getter] 声明在 drift 的数据库基类或 fushi_core 的数据库库里。
  static bool _isDatabaseMember(GetterElement getter) {
    final Uri uri = getter.library.uri;
    return uri == PreferencesViaPrefsCoreRule.databaseLibrary ||
        (uri.isScheme('package') &&
            uri.pathSegments.isNotEmpty &&
            uri.pathSegments.first == 'drift');
  }
}

bool _isPackage(Uri uri, String package) =>
    uri.isScheme('package') &&
    uri.pathSegments.isNotEmpty &&
    uri.pathSegments.first == package;

/// 按祖先探 riverpod 宿主在不在：`BuildContext` 上按类型找继承组件 / 祖先组件的那几个
/// 方法，类型实参解析到 riverpod 的 `ProviderScope` / `UncontrolledProviderScope`。
final class _ProviderScopeProbe {
  static const Set<String> _lookups = <String>{
    'getElementForInheritedWidgetOfExactType',
    'dependOnInheritedWidgetOfExactType',
    'getInheritedWidgetOfExactType',
    'findAncestorWidgetOfExactType',
  };

  static const Set<String> _scopes = <String>{
    'ProviderScope',
    'UncontrolledProviderScope',
  };

  /// [node] 是不是一次「按祖先探宿主在不在」：四种按类型找祖先的方法，类型实参是
  /// riverpod 的两个宿主类，或带 `@loadState` 的 `InheritedWidget`（应用把已装载的进程
  /// 状态递给子树的宿主，例如快捷键注册表的 `ShortcutBindingScope`，BUG-5644）。
  /// `probe ?? (throw …)` / `probe!` 是「宿主必在、缺席就抛」，不给默认值，不算。
  static bool isProbe(MethodInvocation node) {
    if (!_lookups.contains(node.methodName.name)) return false;
    final Element? method = node.methodName.element;
    final Element? owner = method?.enclosingElement;
    if (owner is! InterfaceElement ||
        owner.name != 'BuildContext' ||
        !_isPackage(owner.library.uri, 'flutter')) {
      return false;
    }
    final List<DartType> args = node.typeArgumentTypes ?? const <DartType>[];
    for (final DartType type in args) {
      final Element? element = type.element;
      if (element is InterfaceElement &&
          _scopes.contains(element.name) &&
          isRiverpodLibrary(element.library.uri)) {
        return true;
      }
      if (type is InterfaceType &&
          hasLoadState(type.element) &&
          _isInheritedWidget(type) &&
          !_hostRequired(node)) {
        return true;
      }
    }
    return false;
  }

  /// [type] 是不是 Flutter 的 `InheritedWidget`（或子类型）。
  static bool _isInheritedWidget(InterfaceType type) =>
      <InterfaceType>[type, ...type.allSupertypes].any(
        (InterfaceType t) =>
            t.element.name == 'InheritedWidget' &&
            _isPackage(t.element.library.uri, 'flutter'),
      );

  /// `probe ?? (throw …)` / `probe!`（中间可隔括号）。
  static bool _hostRequired(MethodInvocation node) {
    AstNode full = node;
    AstNode? up = node.parent;
    while (up is ParenthesizedExpression) {
      full = up;
      up = up.parent;
    }
    if (up is PostfixExpression && up.operator.lexeme == '!') return true;
    return up is BinaryExpression &&
        up.operator.lexeme == '??' &&
        identical(up.leftOperand, full) &&
        up.rightOperand.unParenthesized is ThrowExpression;
  }
}
