import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';

import '../code_visitor.dart';
import '../ledger/reader_position_single_writer.dart';
import '../ratchet.dart';
import 'sql_text.dart';

/// `reader_positions` 只经单一进度仓写入（BUG-5655），阅读器页面里阅读位置只有一个所有者
/// （架构重构 G1）。
///
/// 被守住的那类问题：又多出一个写阅读位置的地方。库层是又一个绕开进度仓直接写表的
/// 写者——以前同步 / 互联 / Kavita / 重置 / 导入 / 远程回填 / 三个阅读器各写各的、各自判
/// 「新旧谁赢」，阅读器开着时别的写者落进来，关书 flush 又盖回去。页面层是又一个镜像
/// 字段、又一个位置所有者（「退出再进回章首」一族 BUG-210/418/587/2207/2399/2652/2744/
/// 3431 都是这么来的）。
///
/// 判据全部按**解析出的元素与静态类型**认，不按写法：
/// - [ReaderPositionWriters.writeKind]：引用（调用、tear-off、级联、前缀导入、子类继承来的
///   同一成员）解析到 fushi_core 数据库的 `upsertReaderPosition`。
/// - [ReaderPositionWriters.tableKind]：静态类型是 drift 为这张表生成的类——表对象
///   （`$ReaderPositionsTable`）、companion（`ReaderPositionsCompanion`），以及 manager API
///   的一族（名字以 `$$ReaderPositionsTable` 开头：`TableManager` / `FilterComposer` /
///   `OrderingComposer` 等）——的新建或引用，按声明库（fushi_core）认。drift 的 `into` /
///   `update` / `delete` / `batch` 要拿表对象或 companion，`db.managers.readerPositions`
///   的 `create` / `update` / `delete` 要先拿到 manager，所以「绕开写入 API 直接写表」一定
///   命中这一条，不用枚举 drift 的方法名。
/// - [ReaderPositionWriters.sqlKind]：值流到 drift / sqlite3 执行原语的 SQL 文本（求值后）
///   里，会改 `reader_positions` 的表引用（`INSERT` / `REPLACE INTO`、`UPDATE`、
///   `DELETE FROM`、DDL），每处各算一个。识别口径与 `fushi_preferences_via_prefs_core` 的
///   sql 类共用一份（`sql_text.dart`）；只读的 `SELECT … FROM reader_positions` 不算。
/// - [ReaderPositionWriters.commitKind]：引用解析到 fushi_audio 里打了
///   `@progressWriter` 的成员（`ReaderProgressStore.commit` / `commitAll`、
///   `ReaderProgressSession.commit`，及子类覆写的同名成员；方法、getter、setter、顶层
///   函数、扩展成员都认）；按注解认，不按方法名。
/// - [ReaderPositionWriters.unmarkedKind]（只在进度仓文件里，额度恒为 0）：通往落库的
///   引用——调数据库写入 API、碰表对象或 manager API、引用打了 `@progressWriter` 的成员
///   （含私有落库内核 `_commit` / `_commitInTransaction`）——所在的成员不是打了
///   `@progressWriter` 的方法 / getter / setter / 顶层函数。注解于是不靠定义处自愿：新写口只要碰到落库路径
///   （直接写库、调内核、委托给已有写口、拿它们的 tear-off），自己就得打注解，外部对它的
///   引用随之进 [ReaderPositionWriters.commitKind] 的账；字段 / 构造函数 / 顶层变量里的
///   落库引用（`_k = _commitInTransaction` 的初始化式）一律报（字段上的注解不跟到隐式
///   getter）。写口里也一样：落库路径的**函数值**——落库成员的 tear-off、碰到落库路径的
///   闭包 / 局部函数——不许离开写口这一次执行，只许当场调用，或作为实参交给 SDK / drift
///   的调用、且这次调用的 `Future` 结果在同一写口里被 await / return（`_db.transaction(
///   () => …)`、`Future.wait(ws.map(…))`）。赋给字段 / 变量、存进集合（`_queue.add(…)`
///   的结果没人等）、交给本库或函数值形参、在不是注解 getter 的地方 return 出去，一律报
///   ——否则在写口里 `_escape ??= _commitInTransaction` 后，一个不打注解的公开方法调
///   `_escape!` 就成了没登记的写口。companion 是裁决拼整行的正常写法，不在这一类里。
/// - [ReaderPositionWriters.ownerKind]（只在页面层）：新建 `ReadingPositionMachine` /
///   `ReadingPositionDriver`（只认这两个类本身，fushi_engine / fushi app 里的定义）。
/// - [ReaderPositionWriters.mirrorKind]（只在页面层）：非 final 的字段 / 顶层变量，声明
///   类型（含可空、泛型实参、record 字段）里有位置机的值类型或落库模型 `ReaderPosition`。
///
/// 放行只在账本：进度仓写口里的写入与表不报；每个向进度仓提交的地方各一行额度；页面的位置
/// 所有者额度 1；手写 SQL 只有备份导出时清空副本里的进度（不是本库的进度写者）。额度按
/// 文件计，同一文件里多出一处就整文件报。
///
/// **边界**：账本按文件计数，小说阅读器那一处提交具体在哪个方法里由
/// `fushi/test/reader/reading_position_single_owner_guard_test.dart` 钉（写口在
/// `_persistPosition`、它只被位置驱动器调用）。用 `int` / `double` 存的位置镜像静态类型上
/// 与别的数无从区分，lint 管不到；位置只经位置机流动由三种 view mode 的行为测
/// （`reading_position_view_modes_test.dart`）兜底。手写 SQL 里表名运行期才知道的
/// （`'DELETE FROM $table'`）看不见：作用域里这样写的只有备份恢复按表复制（整库替换）。
/// 备份合并不是整库替换，它的进度分支经进度仓逐行提交（BUG-5655 复审）。
class ReaderPositionSingleWriter extends RatchetedRule {
  ReaderPositionSingleWriter()
    : super(
        ReaderPositionWriters.ledger,
        description: 'reader_positions 只经单一进度仓写入，阅读位置只有一个所有者',
      );

  static const String ruleName = ReaderPositionWriters.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    "Don't add another reading-position {0}: {1}",
    correctionMessage:
        'Commit through ReaderProgressStore (readers: their progress '
        'session, fed by the position driver); a new committer is '
        'registered in '
        'packages/fushi_lints/lib/src/ledger/reader_position_single_writer.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} {0} site(s) in this file but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/reader_position_single_writer.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get violationCode => code;

  @override
  LintCode get staleCode => stale;

  @override
  List<RuleSite> collect(CompilationUnit unit, RuleContext context) {
    final String path = repoRelativePath(context)!;
    final List<CompilationUnit> units = <CompilationUnit>[
      for (final RuleContextUnit u in context.allUnits) u.unit,
    ];
    final FinalInitializers finals = FinalInitializers();
    unit.accept(finals);
    final bool storeFile = path == ReaderPositionWriters.storeEntry;
    final _Collector collector = _Collector(
      pageLayer: ReaderPositionWriters.pagePrefixes.any(path.startsWith),
      storeFile: storeFile,
      landingLocals: storeFile ? _landingLocals(unit) : <Element>{},
      sqlText: SqlTextEvaluator(finals.map),
      sinks: SqlSinks(units.isEmpty ? <CompilationUnit>[unit] : units),
    );
    unit.accept(collector);
    return <RuleSite>[
      for (final RuleSite site in collector.sites)
        if (!ReaderPositionWriters.ledger.isUncounted(path, site.kind)) site,
    ];
  }
}

/// 进度仓写口的标记注解类（fushi_audio，`@progressWriter`）。
const String _writerMarker = 'ProgressWriter';
const String _databaseWrite = 'upsertReaderPosition';
const String _companionType = 'ReaderPositionsCompanion';
const Set<String> _tableTypes = <String>{
  r'$ReaderPositionsTable',
  _companionType,
};

/// drift manager API 为这张表生成的一族类的名字前缀（`TableManager`、`FilterComposer`、
/// `OrderingComposer`、`AnnotationComposer`、`ProcessedTableManager` 的 typedef 等）。
const String _managerPrefix = r'$$ReaderPositionsTable';

/// SQL 里的表标识符。
const String _tableName = 'reader_positions';
const Set<String> _ownerTypes = <String>{
  'ReadingPositionMachine',
  'ReadingPositionDriver',
};
const Set<String> _valueTypes = <String>{
  'ReadingAnchor',
  'ReaderRestoreAnchor',
  'ReadingPositionState',
  'ReaderPosition',
};

/// `PositionSampleToken` 是 record typedef：认别名。
const String _tokenAlias = 'PositionSampleToken';

class _Collector extends CodeVisitor {
  _Collector({
    required this.pageLayer,
    required this.storeFile,
    required this.landingLocals,
    required this.sqlText,
    required this.sinks,
  });

  /// 文件在页面层（位置所有者 / 镜像字段只在这里判）。
  final bool pageLayer;

  /// 文件是进度仓本身：通往落库的引用只许出现在 `@progressWriter` 写口里，写口外的算
  /// [ReaderPositionWriters.unmarkedKind]。
  final bool storeFile;

  /// 进度仓里碰到落库路径的局部函数（[_landingLocals]）：对它们的引用也是通往落库的引用。
  final Set<Element> landingLocals;
  final SqlTextEvaluator sqlText;
  final SqlSinks sinks;
  final List<RuleSite> sites = <RuleSite>[];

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

  /// 最外层字符串表达式整串求值，流到执行原语的才算 SQL；里面每个改这张表的引用各计一处。
  void _sqlRoot(Expression node) {
    if (!SqlTextEvaluator.isRoot(node)) return;
    final int n = SqlTables(
      sqlTokens(sqlText.text(node)),
      _tableName,
    ).count(writesOnly: true);
    if (n == 0 || !sinks.reaches(node)) return;
    for (int i = 0; i < n; i++) {
      sites.add(
        RuleSite(
          node,
          ReaderPositionWriters.sqlKind,
          'raw SQL writing reader_positions bypasses ReaderProgressStore '
          '(its arbitration and landing broadcast).',
        ),
      );
    }
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (!node.inDeclarationContext()) {
      if (_isDatabaseWrite(node.element)) {
        _add(
          storeFile
              ? _landing(node)
              : RuleSite(
                  node,
                  ReaderPositionWriters.writeKind,
                  'reader_positions is written only by ReaderProgressStore; '
                  'commit a ReaderProgressWrite (or the reader session) '
                  'instead.',
                ),
        );
      } else if (_isStoreCommit(node.element)) {
        _add(
          storeFile
              ? _landing(node)
              : RuleSite(
                  node,
                  ReaderPositionWriters.commitKind,
                  'every ReaderProgressStore committer is registered in the '
                  'ledger.',
                ),
        );
      } else if (_isTableType(node.staticType)) {
        _add(_tableSite(node, node.staticType!));
      } else if (landingLocals.contains(node.element)) {
        _add(_landing(node));
      }
    }
    super.visitSimpleIdentifier(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    final DartType? type = node.staticType;
    if (_isTableType(type)) {
      _add(_tableSite(node.constructorName, type!));
    } else if (pageLayer && _isOwnerType(type)) {
      sites.add(
        RuleSite(
          node.constructorName,
          ReaderPositionWriters.ownerKind,
          'a reader page owns exactly one position driver.',
        ),
      );
    }
    super.visitInstanceCreationExpression(node);
  }

  void _add(RuleSite? site) {
    if (site != null) sites.add(site);
  }

  /// 进度仓里一个通往落库的引用：在 `@progressWriter` 写口里、且它所在的函数值不离开
  /// 这一次执行（[_escapes]）的不报，其余算 [ReaderPositionWriters.unmarkedKind]。
  RuleSite? _landing(AstNode node) {
    if (!_inProgressWriter(node)) {
      return RuleSite(
        node,
        ReaderPositionWriters.unmarkedKind,
        'a ReaderProgressStore member that reaches the database (directly, '
        'through another writer, or by holding its tear-off) must itself be '
        'a @progressWriter method, so every caller is registered.',
      );
    }
    if (_escapes(node)) {
      return RuleSite(
        node,
        ReaderPositionWriters.unmarkedKind,
        'a tear-off or closure reaching the database must not outlive this '
        '@progressWriter call: call it in place or hand it to an SDK / drift '
        'call whose Future is awaited or returned here.',
      );
    }
    return null;
  }

  /// 表类型的命中：进度仓里的表对象 / manager API 是通往落库的引用（companion 是裁决
  /// 拼整行的正常写法，仍按 [ReaderPositionWriters.tableKind] 计，进度仓不计数）。
  RuleSite? _tableSite(AstNode node, DartType type) =>
      storeFile && !_isCompanion(type)
      ? _landing(node)
      : RuleSite(
          node,
          ReaderPositionWriters.tableKind,
          'reader_positions is read through FushiDatabase read APIs and '
          'written only by ReaderProgressStore.',
        );

  @override
  void visitFieldDeclaration(FieldDeclaration node) {
    _checkVariables(node.fields);
    super.visitFieldDeclaration(node);
  }

  @override
  void visitTopLevelVariableDeclaration(TopLevelVariableDeclaration node) {
    _checkVariables(node.variables);
    super.visitTopLevelVariableDeclaration(node);
  }

  void _checkVariables(VariableDeclarationList list) {
    if (!pageLayer || list.isFinal || list.isConst) return;
    for (final VariableDeclaration v in list.variables) {
      final DartType? type = v.declaredFragment?.element.type;
      if (type != null && _mentionsValueType(type, <DartType>{})) {
        sites.add(
          RuleSite(
            v,
            ReaderPositionWriters.mirrorKind,
            'a mutable copy of the reading position; read '
            '_position.state instead.',
          ),
        );
      }
    }
  }
}

/// [element] 解析到 fushi_core 数据库的 `reader_positions` 写入 API。
bool _isDatabaseWrite(Element? element) =>
    element is ExecutableElement &&
    element.name == _databaseWrite &&
    _inPackage(element, 'fushi_core');

/// [element] 解析到进度仓的写口：fushi_audio 里打了 `@progressWriter`（`ProgressWriter`
/// 标记）的成员（方法、getter、setter、顶层函数、扩展成员），或子类里覆写它的同名成员。
/// 不按方法名认。进度仓里碰到落库路径的成员必须打这个标记
/// （[ReaderPositionWriters.unmarkedKind]），所以新写口不登记就向进度仓提交写不出来。
bool _isStoreCommit(Element? element) {
  if (element is! ExecutableElement || element is ConstructorElement) {
    return false;
  }
  final ExecutableElement base = element.baseElement;
  if (_isProgressWriter(base)) return true;
  final String? name = base.name;
  final Element? owner = base.enclosingElement;
  if (name == null || owner is! InterfaceElement) return false;
  for (final InterfaceType t in owner.thisType.allSupertypes) {
    final InterfaceElement s = t.element;
    final ExecutableElement? declared = switch (base) {
      GetterElement() => s.getGetter(name),
      SetterElement() => s.getSetter(name),
      _ => s.getMethod(name),
    };
    if (declared != null && _isProgressWriter(declared)) return true;
  }
  return false;
}

/// [node] 所在的成员是打了 `@progressWriter` 的方法 / getter / setter / 顶层函数（局部
/// 函数、闭包算在外层成员里；它们作为函数值能不能离开写口另由 [_escapes] 判）。字段、
/// 顶层变量、构造函数不算写口：持有落库路径的 tear-off 不能让外部对它的引用逃出
/// [ReaderPositionWriters.commitKind] 的账。
bool _inProgressWriter(AstNode node) {
  for (AstNode? n = node.parent; n != null; n = n.parent) {
    if (n is MethodDeclaration) return _isMarked(n.declaredFragment?.element);
    if (n is FunctionDeclaration) {
      // 局部函数的 AST 也是 FunctionDeclaration（包在 FunctionDeclarationStatement
      // 里）：它算在外层成员里，接着往上找。
      if (n.parent is! CompilationUnit) continue;
      return _isMarked(n.declaredFragment?.element);
    }
    if (n is ClassMember || n is CompilationUnitMember) return false;
  }
  return false;
}

bool _isMarked(Element? member) => member != null && _isProgressWriter(member);

/// [node]（写口里一个通往落库的引用）所在的落库路径**函数值**离开写口这一次执行：
/// 它本身是 tear-off（落库成员、碰到落库路径的局部函数、交出函数的写口 getter）、或它
/// 外面套着的闭包，有一个不是就地用掉（[_valueEscapes]）。局部函数的函数体不在这里判，
/// 它被引用的每一处都是通往落库的引用（[_landingLocals]），各自判。
bool _escapes(AstNode node) {
  if (node is SimpleIdentifier) {
    final Expression ref = _referenceOf(node);
    final AstNode? parent = ref.parent;
    final bool invoked =
        parent is MethodInvocation && parent.methodName == node;
    final bool assigned =
        parent is AssignmentExpression && parent.leftHandSide == ref;
    if (!invoked &&
        !assigned &&
        ref.staticType is FunctionType &&
        _valueEscapes(ref)) {
      return true;
    }
  }
  for (AstNode? n = node.parent; n != null; n = n.parent) {
    if (n is FunctionExpression &&
        n.parent is! FunctionDeclaration &&
        _valueEscapes(n)) {
      return true;
    }
    if (n is ClassMember ||
        (n is CompilationUnitMember && n.parent is CompilationUnit)) {
      break;
    }
  }
  return false;
}

/// 标识符所在的整个引用表达式（`_db.upsertReaderPosition`、`this._commit`）。
Expression _referenceOf(SimpleIdentifier node) => switch (node.parent) {
  final PrefixedIdentifier p when p.identifier == node => p,
  final PropertyAccess p when p.propertyName == node => p,
  _ => node,
};

/// 一个函数值 [f] 没有就地用掉：不是当场调用、不是交给一次结果被 await / return 的
/// SDK / drift 调用（[_handedToCall]）、也不是注解 getter 交出去的返回值。
bool _valueEscapes(Expression f) {
  final (Expression e, AstNode? p) = _unparen(f);
  if (p is FunctionExpressionInvocation && p.function == e) return false;
  if (p is ReturnStatement || p is ExpressionFunctionBody) {
    final AstNode? owner = e.thisOrAncestorOfType<FunctionBody>()?.parent;
    return !(owner is MethodDeclaration &&
        owner.isGetter &&
        _isMarked(owner.declaredFragment?.element));
  }
  final Expression? call = _callTaking(e, p);
  return call == null || !_handedToCall(call);
}

/// [e]（父节点 [p]）作为实参（位置或命名）交给的那次调用；不是实参返回 null。
Expression? _callTaking(Expression e, AstNode? p) {
  final AstNode? list = p is NamedArgument ? p.parent : p;
  if (list is! ArgumentList) return null;
  final AstNode? call = list.parent;
  return call is MethodInvocation || call is InstanceCreationExpression
      ? call as Expression
      : null;
}

/// [call] 调的是契约由 SDK / drift 定下的函数（[_isConsumerContract]；本库、本包自己
/// 声明的函数、函数值形参能把拿到的函数存起来，一律不算），且它的 `Future` 结果在同一
/// 写口里被 await / return，或接着交给 / 链到下一次这样的调用
/// （`Future.wait(ws.map(…))`）。
bool _handedToCall(Expression call) {
  final Element? callee = switch (call) {
    final MethodInvocation c => c.methodName.element,
    final InstanceCreationExpression c => c.constructorName.element,
    _ => null,
  };
  if (callee is! ExecutableElement ||
      !_isConsumerContract(callee.baseElement)) {
    return false;
  }
  final (Expression e, AstNode? p) = _unparen(call);
  if (p is AwaitExpression ||
      p is ReturnStatement ||
      p is ExpressionFunctionBody) {
    return _isFuture(e.staticType);
  }
  if (p is MethodInvocation && p.target == e) return _handedToCall(p);
  final Expression? next = _callTaking(e, p);
  return next != null && _handedToCall(next);
}

/// [callee] 在 SDK / drift 里声明，或覆写的是那里声明的同名方法（`FushiDatabase`
/// 覆写 drift 的 `transaction`：契约仍是「在这次调用里跑完 action」）。
bool _isConsumerContract(ExecutableElement callee) {
  if (_inConsumerLibrary(callee)) return true;
  final String? name = callee.name;
  final Element? owner = callee.enclosingElement;
  if (callee is! MethodElement || name == null || owner is! InterfaceElement) {
    return false;
  }
  return owner.thisType.allSupertypes.any((InterfaceType t) {
    final MethodElement? declared = t.element.getMethod(name);
    return declared != null && _inConsumerLibrary(declared);
  });
}

bool _inConsumerLibrary(Element element) {
  final Uri uri = element.library?.uri ?? Uri();
  return uri.isScheme('dart') ||
      (uri.isScheme('package') &&
          _consumerPackages.contains(uri.pathSegments.first));
}

/// 落库路径的函数值可以交给的包（执行完就丢，不把函数存起来）：drift 的事务。SDK
/// （`dart:`）另算。
const Set<String> _consumerPackages = <String>{'drift'};

bool _isFuture(DartType? type) =>
    type != null && (type.isDartAsyncFuture || type.isDartAsyncFutureOr);

/// 跳过括号：返回最外层的括号表达式和它的父节点。
(Expression, AstNode?) _unparen(Expression e) {
  Expression cur = e;
  while (cur.parent is ParenthesizedExpression) {
    cur = cur.parent! as Expression;
  }
  return (cur, cur.parent);
}

/// 进度仓文件里碰到落库路径的局部函数（函数体里有通往落库的引用，或引用了这样的
/// 局部函数；求到不动点）。对它们的引用与对落库成员的引用同等看待。
Set<Element> _landingLocals(CompilationUnit unit) {
  final _LocalFunctions locals = _LocalFunctions();
  unit.accept(locals);
  final Set<Element> landing = <Element>{};
  bool grew = true;
  while (grew) {
    grew = false;
    for (final MapEntry<Element, FunctionDeclaration> e
        in locals.byElement.entries) {
      if (landing.contains(e.key)) continue;
      final _ReachesLanding probe = _ReachesLanding(landing);
      e.value.functionExpression.body.accept(probe);
      if (probe.found) {
        landing.add(e.key);
        grew = true;
      }
    }
  }
  return landing;
}

class _LocalFunctions extends CodeVisitor {
  final Map<Element, FunctionDeclaration> byElement =
      <Element, FunctionDeclaration>{};

  @override
  void visitFunctionDeclarationStatement(FunctionDeclarationStatement node) {
    final Element? element = node.functionDeclaration.declaredFragment?.element;
    if (element != null) byElement[element] = node.functionDeclaration;
    super.visitFunctionDeclarationStatement(node);
  }
}

/// 子树里有通往落库的引用（数据库写入 API、写口、表对象 / manager API，或 [landing]
/// 里的局部函数）。
class _ReachesLanding extends CodeVisitor {
  _ReachesLanding(this.landing);

  final Set<Element> landing;
  bool found = false;

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (!node.inDeclarationContext()) {
      final Element? element = node.element;
      final DartType? type = node.staticType;
      if (_isDatabaseWrite(element) ||
          _isStoreCommit(element) ||
          landing.contains(element) ||
          (_isTableType(type) && !_isCompanion(type!))) {
        found = true;
      }
    }
    super.visitSimpleIdentifier(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    final DartType? type = node.staticType;
    if (_isTableType(type) && !_isCompanion(type!)) found = true;
    super.visitInstanceCreationExpression(node);
  }
}

/// [member] 带 fushi_audio 的 `ProgressWriter` 标记注解。
bool _isProgressWriter(Element member) =>
    member.metadata.annotations.any((ElementAnnotation a) {
      final DartType? type = a.computeConstantValue()?.type;
      return type is InterfaceType &&
          type.element.name == _writerMarker &&
          _inPackage(type.element, 'fushi_audio');
    });

bool _isTableType(DartType? type) {
  if (type is! InterfaceType) return false;
  final String? name = type.element.name;
  return name != null &&
      (_tableTypes.contains(name) || name.startsWith(_managerPrefix)) &&
      _inPackage(type.element, 'fushi_core');
}

bool _isCompanion(DartType type) =>
    type is InterfaceType && type.element.name == _companionType;

bool _isOwnerType(DartType? type) =>
    type is InterfaceType &&
    _ownerTypes.contains(type.element.name) &&
    (_inPackage(type.element, 'fushi_engine') ||
        _inPackagePath(type.element, _driverLibrary));

/// 位置驱动器所在的库（app 包里的包内路径；不写包名，规则单测的测试包不叫 fushi）。
const String _driverLibrary = 'src/reader/reading_position_driver.dart';

bool _inPackagePath(Element element, String path) {
  final Uri uri = element.library?.uri ?? Uri();
  return uri.isScheme('package') && uri.pathSegments.skip(1).join('/') == path;
}

/// [type]（含可空、泛型实参、record 字段、函数签名）里有位置值类型。
bool _mentionsValueType(DartType type, Set<DartType> seen) {
  if (!seen.add(type)) return false;
  if (type.alias?.element.name == _tokenAlias) return true;
  switch (type) {
    case InterfaceType():
      if (_valueTypes.contains(type.element.name) &&
          (_inPackage(type.element, 'fushi_engine') ||
              _inPackage(type.element, 'fushi_audio'))) {
        return true;
      }
      return type.typeArguments.any(
        (DartType t) => _mentionsValueType(t, seen),
      );
    case RecordType():
      return <DartType>[
        for (final RecordTypePositionalField f in type.positionalFields) f.type,
        for (final RecordTypeNamedField f in type.namedFields) f.type,
      ].any((DartType t) => _mentionsValueType(t, seen));
    case FunctionType():
      return _mentionsValueType(type.returnType, seen) ||
          type.formalParameters.any(
            (FormalParameterElement p) => _mentionsValueType(p.type, seen),
          );
    default:
      return false;
  }
}

bool _inPackage(Element element, String package) {
  final Uri uri = element.library?.uri ?? Uri();
  return uri.isScheme('package') && uri.pathSegments.first == package;
}
