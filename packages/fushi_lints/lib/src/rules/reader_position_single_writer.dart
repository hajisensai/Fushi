import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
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
///   `@progressWriter` 的方法 / getter / setter / 顶层函数。注解于是不靠定义处自愿：新写口
///   只要碰到落库路径（直接写库、调内核、委托给已有写口、拿它们的 tear-off），自己就得打
///   注解，外部对它的引用随之进 [ReaderPositionWriters.commitKind] 的账；字段 / 构造函数 / 顶层变量里的
///   落库引用（`_k = _commitInTransaction` 的初始化式）一律报（字段上的注解不跟到隐式
///   getter）。写口里也一样：落库路径的**值**不许离开写口这一次执行——否则在写口里
///   `_escape ??= _commitInTransaction`（或 `_lazy = await Future.value(ws.map((w) =>
///   _commit(w)))`）后，一个不打注解的公开方法调 `_escape!` 就成了没登记的写口。按值的
///   **产生处**判，不追数据流：落库路径的值只有三种产生法——落库成员 / 碰到落库路径的
///   局部函数的 tear-off、碰到落库路径的闭包、表对象 / manager API——每个产生处只许两种
///   位置，**当场调用**，或作为 **drift 事务的 action**（`transaction` 的第一个位置实参，
///   drift 声明的，或 fushi_core 里覆写它的同名方法——信任按声明所在的包认，别处写的覆写
///   不算——且这次调用的 `Future` 在同一处被 await / return）。其余位置——赋给字段 / 变量、放进集合 / record、交给任何别的调用（含
///   `Future.value` / `Future(…)` / `Future.wait` / `Iterable.map` 等 SDK 函数：它们能把
///   函数值经结果原样带回或惰性保留）、return 出去（含注解 getter）——一律报。产生处都
///   守住了，落库路径的值就进不了任何变量、集合、Future / Stream 或别的调用，也就不存在
///   「结果里带出来」的路径；drift 事务只跑一次 action、交回的是 action 的结果，而
///   action 里每个产生处同样受这条约束，所以结果里不会是落库路径的值。表对象 /
///   manager API 在进度仓里没有正当用法（进度仓只经 `upsertReaderPosition` 落库），出现
///   即报：它们向上转型成 `Object` / `TableInfo` 后在写口外再用，按类型就认不出了。
///   companion 是裁决拼整行的正常写法，不在这一类里。生成器（`sync*` / `async*`）体里
///   碰落库路径同样报：函数体由拿着 Iterable / Stream 的人推着跑，不在这一次调用里。
///
///   值不离开写口，写口**这一次执行**仍可能被写口外的人续上：`pump()` 里
///   `while (!_closed) { await …; final w = _pending; … await _commit(w); }`，不打注解的
///   `schedule(w) => _pending = w` 每调一次都等于提交。所以还有一条（[_WriterSources]）：
///   写口让出控制之后（`await` / `await for` 之后、套着 `await` 的循环里、闭包 / 局部函数
///   体里、生成器体里）不许读进度仓状态——进度仓 / 会话的实例字段（final 也算）、任何库
///   的静态字段与顶层变量，读这些状态的本文件成员，带着这些状态的局部量；例外只有 const、
///   类型是 drift 数据库的 final 字段、只当 void 调用接收者的落地广播。写口于是只能把这一次
///   调用定下的东西落库（参数、让出控制前读到的状态、库里的当前行）。
///
///   **「新写口不登记就提交不进来」成立的范围**：待写数据只在进度仓文件内流转时。lint 管
///   不到三种绕出本文件的信道——跨库调用（另一个库的函数读它自己的可变状态再交回来，
///   函数体看不见）、数据库本身（写口外把待写内容写进别的表、写口读出来）、落库调用的
///   结果（按「不带进度仓状态」信任，一个写口把实参原样交回）。兜底是进度仓只有这一个
///   文件、写口改动必经审查，登记在 BUG-5655。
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
    if (storeFile) collector.sites.addAll(_WriterSources(unit).sites());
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

  /// 进度仓里一个通往落库的引用：在 `@progressWriter` 写口里、且它产生的落库路径的值
  /// 只在当场调用 / 交给 drift 事务（[_escapes]）的不报，其余算
  /// [ReaderPositionWriters.unmarkedKind]。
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
    if (_inGenerator(node)) {
      return RuleSite(
        node,
        ReaderPositionWriters.unmarkedKind,
        'a generator body runs whenever its holder iterates it, not in this '
        '@progressWriter call: do not reach the database from sync* / async*.',
      );
    }
    if (_escapes(node)) {
      return RuleSite(
        node,
        ReaderPositionWriters.unmarkedKind,
        'a tear-off or closure reaching the database must not outlive this '
        '@progressWriter call: call it in place or pass it as the action of '
        'a drift transaction whose Future is awaited or returned here.',
      );
    }
    return null;
  }

  /// 表类型的命中。进度仓里的表对象 / manager API 一律报
  /// [ReaderPositionWriters.unmarkedKind]：进度仓只经 `upsertReaderPosition` 落库，表
  /// 对象是能被向上转型带出写口、在写口外按类型认不出的落库路径的值（见类注释）。
  /// companion 是裁决拼整行的正常写法，仍按 [ReaderPositionWriters.tableKind] 计，进度仓
  /// 不计数。
  RuleSite? _tableSite(AstNode node, DartType type) =>
      storeFile && !_isCompanion(type)
      ? RuleSite(
          node,
          ReaderPositionWriters.unmarkedKind,
          'ReaderProgressStore lands only through '
          'FushiDatabase.upsertReaderPosition; a table object / manager can be '
          'upcast and carried out of a @progressWriter call.',
        )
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

/// [node] 外面（到所在成员为止）有一层 `sync*` / `async*` 函数体：那段代码由拿着
/// Iterable / Stream 的人推着跑，不在写口这一次调用里——和落库路径的函数值离开写口是
/// 同一类出口。
bool _inGenerator(AstNode node) {
  for (AstNode? n = node.parent; n != null; n = n.parent) {
    if (n is FunctionBody && n.isGenerator) return true;
    if (n is ClassMember ||
        (n is CompilationUnitMember && n.parent is CompilationUnit)) {
      return false;
    }
  }
  return false;
}

/// [node]（写口里一个通往落库的引用）产生的落库路径的**值**离开写口这一次执行：它
/// 本身是 tear-off（落库成员、碰到落库路径的局部函数、交出函数的写口 getter）、或它
/// 外面套着的闭包，有一个不在许可位置（[_valueEscapes]）。局部函数的函数体不在这里判，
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

/// 一个落库路径的函数值 [f] 不在许可位置：许可的只有当场调用，和作为 drift 事务的
/// action（[_isTransactionAction]）。别的位置一概不许，包括交给 SDK 函数——
/// `Future.value(f)` / `Future.sync(() => f)` 的结果、`ws.map((w) => …)` 的惰性
/// `Iterable` 都能把函数值原样带回来，「结果被 await 了」不等于「函数已经丢掉」。
bool _valueEscapes(Expression f) {
  final (Expression e, AstNode? p) = _unparen(f);
  if (p is FunctionExpressionInvocation && p.function == e) return false;
  return !_isTransactionAction(e, p);
}

/// [e]（父节点 [p]）是一次 drift 事务调用的 action（第一个位置实参），且这次调用的
/// `Future` 在同一处被 await / return。事务把 action 跑一次、交回 action 的结果，不保留
/// action；action 自己 return 的东西里若有落库路径的值，那个产生处本身就不在许可位置，
/// 已经报了。
bool _isTransactionAction(Expression e, AstNode? p) {
  if (p is! ArgumentList ||
      p.arguments.isEmpty ||
      !identical(p.arguments.first, e)) {
    return false;
  }
  final AstNode? call = p.parent;
  if (call is! MethodInvocation) return false;
  final Element? callee = call.methodName.element;
  if (callee is! ExecutableElement ||
      !_isDriftTransaction(callee.baseElement)) {
    return false;
  }
  final (Expression c, AstNode? cp) = _unparen(call);
  return _isFuture(c.staticType) &&
      (cp is AwaitExpression ||
          cp is ReturnStatement ||
          cp is ExpressionFunctionBody);
}

/// [callee] 是 drift 声明的 `transaction`，或 fushi_core 里覆写它的同名方法
/// （`FushiDatabase.transaction`：契约仍是「在这次调用里跑完 action、不留着它」，已核对）。
/// 信任边界按**声明所在的包**认，与第 6 轮按包认的口径一致：进度仓所在包或别的包里写的
/// 覆写（进度仓文件里自写一个 `FushiDatabase` 子类覆写 `transaction`、把 action 存起来）
/// 一律不算——那个覆写的函数体不在信任边界里，「跑一次、不留着」无从担保。别处叫
/// `transaction` 的方法同样不算。
bool _isDriftTransaction(ExecutableElement callee) {
  const String name = 'transaction';
  if (callee is! MethodElement || callee.name != name) return false;
  if (_inPackage(callee, 'drift')) return true;
  if (!_inPackage(callee, 'fushi_core')) return false;
  final Element? owner = callee.enclosingElement;
  if (owner is! InterfaceElement) return false;
  return owner.thisType.allSupertypes.any((InterfaceType t) {
    final MethodElement? declared = t.element.getMethod(name);
    return declared != null && _inPackage(declared, 'drift');
  });
}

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

/// 进度仓写口的**数据来源**（BUG-5655 第 8 轮）：写口这一次调用让出控制之后，不许再从
/// 进度仓自己持有的状态里取东西。
///
/// 被守住的那类问题：写口这一次执行可以一直不结束（`while (!_closed) { await …; }`），
/// 也可以晚些才落库（等一个 `Completer`、`await for` 一条流），写口外的可变状态就能喂
/// 给它——一个不打注解的 `schedule(w) => _pending = w` 每被调一次都等于向进度仓提交，却
/// 不进账本。函数值不离开写口（[_escapes]）管不到这条路：值没离开，是「这一次执行」被
/// 写口外的人续上了。
///
/// 判据：写口（进度仓文件里打了 `@progressWriter` 的成员）在**让出控制之后**的位置——
/// 某个 `await` / `await for` 之后、套着 `await` 的循环里、闭包 / 局部函数体里（它们何时
/// 被调用不由这一次调用决定，一律按之后算）、生成器函数体里——不许出现：
/// - **读进度仓状态**（[_WriterSources._readsState]）：进度仓 / 会话（本文件里声明了写口
///   的类，[_WriterSources.owners]）的实例字段，任何库的静态字段与顶层变量；final 也算
///   （`final List<…> _queue` 照样能被写口外的人填）。const 不算；类型是 drift 数据库的
///   final 字段不算（从库里读当前行就是裁决的依据，落库路径本来就经它）；只当返回 void
///   的调用的接收者（`_landings.add(…)`，落地广播只往外送、不往回给）不算。
/// - **调用会读进度仓状态的本文件成员**（[_WriterSources._stateReading]：方法、getter、
///   构造函数、顶层函数，按函数体求不动点）：`_dequeue()` 换个名字读字段同样是这条路。
/// - **用带着进度仓状态的局部量**（[_WriterSources._tainted]）：初值 / 赋值 / 模式匹配 /
///   for-in 的来源里有上面两种引用（`final q = _queue;` 在让出控制前拿到的容器，之后
///   `q.removeLast()` 读到的是写口外的人放进去的）；或者在声明它的函数之外被赋值（闭包
///   `listen((w) => p = w)` 往回写）。落库调用（写口 / 内核 / 数据库写入 API）的结果
///   不算带着：它交回的是库里的当前行与裁决结论。
///
/// 让出控制之前读状态照常（会话 `commit` 读 `_base` 拼写入：那是被登记的调用方此刻的
/// 状态，这一次调用之内定下）。写口于是只能把**这一次调用**定下的东西落库——参数、开头
/// 读到的状态、库里的当前行——每一次提交都对应一个登记在账的调用。
///
/// **边界**（不在本判据里，见类注释与 BUG-5655）：跨库调用看不见函数体（另一个库的函数
/// 读它自己的可变状态再交回来）；数据库本身当信道（写口外把待写内容写进别的表、写口读
/// 出来）；落库调用的结果按「不带进度仓状态」信任（一个写口把实参原样交回）。
class _WriterSources {
  _WriterSources(CompilationUnit unit) {
    final _Declarations d = _Declarations();
    unit.accept(d);
    owners = d.owners;
    executables = d.executables;
    writers = d.writers;
    _stateReading = _computeStateReading();
  }

  /// 本文件里声明了 `@progressWriter` 成员的类（进度仓、会话）：它们的实例字段是
  /// 写口外的人能改的状态。
  late final Set<InterfaceElement> owners;

  /// 本文件里的可执行声明（方法、getter / setter、构造函数、顶层函数）。
  late final Map<Element, AstNode> executables;

  /// 本文件里打了 `@progressWriter` 的成员的函数体。
  late final List<FunctionBody> writers;

  late final Set<Element> _stateReading;

  List<RuleSite> sites() {
    final List<RuleSite> out = <RuleSite>[];
    for (final FunctionBody body in writers) {
      body.accept(
        _PostSuspensionReads(this, _Suspensions(body), _tainted(body), out.add),
      );
    }
    return out;
  }

  /// [id] 读进度仓状态（判据见 [_WriterSources] 类注释）。
  bool _readsState(SimpleIdentifier id) {
    if (id.inDeclarationContext()) return false;
    final Expression ref = _referenceOf(id);
    final AstNode? parent = ref.parent;
    Element? read = id.element;
    if (parent is AssignmentExpression && identical(parent.leftHandSide, ref)) {
      if (parent.operator.type == TokenType.EQ) return false;
      read = parent.readElement;
    } else if (parent is PrefixExpression && identical(parent.operand, ref)) {
      read = parent.readElement ?? read;
    } else if (parent is PostfixExpression && identical(parent.operand, ref)) {
      read = parent.readElement ?? read;
    }
    final Element? base = read?.baseElement;
    if (base is! PropertyAccessorElement || !base.isOriginVariable) {
      return false;
    }
    final PropertyInducingElement v = base.variable;
    if (v.isConst) return false;
    if (v is FieldElement && !v.isStatic) {
      final Element owner = v.enclosingElement;
      if (owner is! InterfaceElement || !owners.contains(owner)) {
        return false;
      }
    }
    if (v.isFinal && _isDatabase(v.type)) return false;
    return !(parent is MethodInvocation &&
        identical(parent.target, ref) &&
        parent.staticType is VoidType);
  }

  /// [element] 是会读进度仓状态的本文件成员。
  bool _readsStateVia(Element? element) {
    final Element? base = element?.baseElement;
    return base != null && _stateReading.contains(base);
  }

  /// [id] 是读进度仓状态的引用：直接读，或引用会读的本文件成员。
  bool _stateful(SimpleIdentifier id) =>
      _readsState(id) ||
      (!id.inDeclarationContext() && _readsStateVia(id.element));

  Set<Element> _computeStateReading() {
    final Set<Element> reading = <Element>{};
    bool grew = true;
    while (grew) {
      grew = false;
      for (final MapEntry<Element, AstNode> e in executables.entries) {
        if (reading.contains(e.key)) continue;
        final _StateProbe probe = _StateProbe(this, reading);
        e.value.accept(probe);
        if (probe.found) {
          reading.add(e.key);
          grew = true;
        }
      }
    }
    return reading;
  }

  /// 写口 [body] 里带着进度仓状态的局部量 / 形参（求到不动点）。
  Set<Element> _tainted(FunctionBody body) {
    final _LocalSources sources = _LocalSources(body);
    body.accept(sources);
    final Set<Element> tainted = <Element>{...sources.assignedElsewhere};
    bool grew = true;
    while (grew) {
      grew = false;
      for (final MapEntry<Element, List<Expression>> e
          in sources.sources.entries) {
        if (tainted.contains(e.key)) continue;
        if (e.value.any((Expression x) => _carries(x, tainted))) {
          tainted.add(e.key);
          grew = true;
        }
      }
    }
    return tainted;
  }

  /// [e] 的值可能带着进度仓状态：子树里（含闭包体）有读状态的引用或带着状态的局部量；
  /// 落库调用的接收者与实参不看（它交回的是库里的当前行与裁决结论）。
  bool _carries(Expression e, Set<Element> tainted) {
    final _CarryProbe probe = _CarryProbe(this, tainted);
    e.accept(probe);
    return probe.found;
  }
}

/// [id] 是普通赋值（`=`）的左侧：只写不读。
bool _isPlainWriteTarget(SimpleIdentifier id) {
  final AstNode? parent = id.parent;
  return parent is AssignmentExpression &&
      identical(parent.leftHandSide, id) &&
      parent.operator.type == TokenType.EQ;
}

/// 类型是（或继承自）drift 的数据库连接（`DatabaseConnectionUser`）。
bool _isDatabase(DartType type) {
  if (type is! InterfaceType) return false;
  return <InterfaceType>[type, ...type.allSupertypes].any(
    (InterfaceType t) =>
        t.element.name == 'DatabaseConnectionUser' &&
        _inPackage(t.element, 'drift'),
  );
}

/// 落库调用：写口、内核、数据库写入 API。
bool _isLandingCall(MethodInvocation node) {
  final Element? e = node.methodName.element;
  return _isDatabaseWrite(e) || _isStoreCommit(e);
}

class _Declarations extends CodeVisitor {
  final Set<InterfaceElement> owners = <InterfaceElement>{};
  final Map<Element, AstNode> executables = <Element, AstNode>{};
  final List<FunctionBody> writers = <FunctionBody>[];

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    final ExecutableElement? e = node.declaredFragment?.element;
    if (e != null) {
      executables[e.baseElement] = node;
      if (_isProgressWriter(e)) {
        writers.add(node.body);
        final Element? owner = e.enclosingElement;
        if (owner is InterfaceElement) owners.add(owner);
      }
    }
    super.visitMethodDeclaration(node);
  }

  @override
  void visitConstructorDeclaration(ConstructorDeclaration node) {
    final Element? e = node.declaredFragment?.element;
    if (e != null) executables[e.baseElement] = node;
    super.visitConstructorDeclaration(node);
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    if (node.parent is CompilationUnit) {
      final ExecutableElement? e = node.declaredFragment?.element;
      if (e != null) {
        executables[e.baseElement] = node;
        if (_isProgressWriter(e)) writers.add(node.functionExpression.body);
      }
    }
    super.visitFunctionDeclaration(node);
  }
}

/// 子树里有读进度仓状态的引用，或引用了 [reading] 里的成员。
class _StateProbe extends CodeVisitor {
  _StateProbe(this.sources, this.reading);

  final _WriterSources sources;
  final Set<Element> reading;
  bool found = false;

  bool _in(Element? e) {
    final Element? base = e?.baseElement;
    return base != null && reading.contains(base);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (sources._readsState(node) ||
        (!node.inDeclarationContext() && _in(node.element))) {
      found = true;
    }
    super.visitSimpleIdentifier(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    if (_in(node.constructorName.element)) found = true;
    super.visitInstanceCreationExpression(node);
  }
}

/// [_WriterSources._carries] 的探针。
class _CarryProbe extends CodeVisitor {
  _CarryProbe(this.sources, this.tainted);

  final _WriterSources sources;
  final Set<Element> tainted;
  bool found = false;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (_isLandingCall(node)) {
      if (sources._readsStateVia(node.methodName.element)) found = true;
      return;
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (sources._stateful(node) ||
        (!node.inDeclarationContext() &&
            tainted.contains(node.element) &&
            !_isPlainWriteTarget(node))) {
      found = true;
    }
    super.visitSimpleIdentifier(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    if (sources._readsStateVia(node.constructorName.element)) found = true;
    super.visitInstanceCreationExpression(node);
  }
}

/// 写口函数体里每个局部量 / 形参的值从哪儿来；在声明它的函数体之外被赋值的另记
/// （[assignedElsewhere]：闭包往回写，何时写不由这一次调用决定）。
class _LocalSources extends CodeVisitor {
  _LocalSources(this.writer);

  /// 写口自己的函数体：写口的形参算在这里声明。
  final FunctionBody writer;
  final Map<Element, List<Expression>> sources = <Element, List<Expression>>{};
  final Set<Element> assignedElsewhere = <Element>{};
  final Map<Element, FunctionBody?> _declaredIn = <Element, FunctionBody?>{};

  void _add(Element? e, Expression? source) {
    if (e == null || source == null) return;
    (sources[e] ??= <Expression>[]).add(source);
  }

  void _declare(Element? e, AstNode node) {
    if (e != null) _declaredIn[e] = _bodyOf(node);
  }

  @override
  void visitRegularFormalParameter(RegularFormalParameter node) {
    _declare(node.declaredFragment?.element, node);
    super.visitRegularFormalParameter(node);
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    final Element? e = node.declaredFragment?.element;
    _declare(e, node);
    _add(e, node.initializer);
    super.visitVariableDeclaration(node);
  }

  @override
  void visitDeclaredIdentifier(DeclaredIdentifier node) {
    final Element? e = node.declaredFragment?.element;
    _declare(e, node);
    final AstNode? parts = node.parent;
    if (parts is ForEachPartsWithDeclaration) _add(e, parts.iterable);
    super.visitDeclaredIdentifier(node);
  }

  @override
  void visitForEachPartsWithIdentifier(ForEachPartsWithIdentifier node) {
    _assigned(node.identifier.element, node.iterable, node);
    super.visitForEachPartsWithIdentifier(node);
  }

  @override
  void visitDeclaredVariablePattern(DeclaredVariablePattern node) {
    final Element? e = node.declaredFragment?.element;
    _declare(e, node);
    _add(e, _matchedBy(node));
    super.visitDeclaredVariablePattern(node);
  }

  @override
  void visitAssignedVariablePattern(AssignedVariablePattern node) {
    _assigned(node.element, _matchedBy(node), node);
    super.visitAssignedVariablePattern(node);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    if (node.leftHandSide is SimpleIdentifier) {
      _assigned(node.writeElement, node.rightHandSide, node);
    }
    super.visitAssignmentExpression(node);
  }

  void _assigned(Element? e, Expression? source, AstNode at) {
    final Element? base = e?.baseElement;
    if (base is! LocalVariableElement && base is! FormalParameterElement) {
      return;
    }
    _add(base, source);
    final FunctionBody? declaredIn = _declaredIn.containsKey(base)
        ? _declaredIn[base]
        : writer;
    if (declaredIn != _bodyOf(at)) assignedElsewhere.add(base!);
  }
}

/// 模式变量的值来自的那个被匹配的表达式。
Expression? _matchedBy(DartPattern pattern) {
  for (AstNode? n = pattern.parent; n != null; n = n.parent) {
    switch (n) {
      case SwitchStatement(:final Expression expression):
      case SwitchExpression(:final Expression expression):
      case PatternVariableDeclaration(:final Expression expression):
      case PatternAssignment(:final Expression expression):
        return expression;
      case CaseClause():
        final AstNode? owner = n.parent;
        if (owner is IfStatement) return owner.expression;
        if (owner is IfElement) return owner.expression;
        return null;
      case ForEachPartsWithPattern(:final Expression iterable):
        return iterable;
      case FunctionBody():
        return null;
      default:
        continue;
    }
  }
  return null;
}

/// [node] 所在的函数体（形参算在它所属函数的函数体里）。
FunctionBody? _bodyOf(AstNode node) {
  for (AstNode? n = node.parent; n != null; n = n.parent) {
    if (n is FunctionBody) return n;
    if (n is FormalParameterList) {
      return switch (n.parent) {
        final FunctionExpression f => f.body,
        final MethodDeclaration m => m.body,
        final ConstructorDeclaration c => c.body,
        _ => null,
      };
    }
  }
  return null;
}

/// 写口函数体自己的让出控制点（`await`、`await for`；不含闭包 / 局部函数里的）。
class _Suspensions extends CodeVisitor {
  _Suspensions(this.body) {
    body.accept(this);
  }

  final FunctionBody body;

  /// 每个让出点之后的第一个偏移：`await e` 在 `e` 求完之后，`await for` 在被迭代的流
  /// 求完之后。
  final List<int> after = <int>[];

  /// 含让出点的循环。
  final Set<AstNode> loops = <AstNode>{};

  @override
  void visitFunctionExpression(FunctionExpression node) {}

  @override
  void visitAwaitExpression(AwaitExpression node) {
    _suspend(node, node.end);
    super.visitAwaitExpression(node);
  }

  @override
  void visitForStatement(ForStatement node) {
    final ForLoopParts parts = node.forLoopParts;
    if (node.awaitKeyword != null && parts is ForEachParts) {
      _suspend(node, parts.iterable.end);
    }
    super.visitForStatement(node);
  }

  void _suspend(AstNode at, int end) {
    after.add(end);
    for (AstNode? n = at; n != null && n != body; n = n.parent) {
      if (n is ForStatement || n is WhileStatement || n is DoStatement) {
        loops.add(n);
      }
    }
  }

  /// [node] 在写口这一次调用让出控制之后才可能执行。
  bool isAfter(AstNode node) {
    if (body.isGenerator) return true;
    if (_bodyOf(node) != body) return true;
    if (after.any((int a) => a <= node.offset)) return true;
    for (AstNode? n = node.parent; n != null && n != body; n = n.parent) {
      if (loops.contains(n)) return true;
    }
    return false;
  }
}

/// 写口里让出控制之后读进度仓状态的位置，各报一处。
class _PostSuspensionReads extends CodeVisitor {
  _PostSuspensionReads(
    this.sources,
    this.suspensions,
    this.tainted,
    this.report,
  );

  final _WriterSources sources;
  final _Suspensions suspensions;
  final Set<Element> tainted;
  final void Function(RuleSite site) report;

  static const String _message =
      'a @progressWriter call must not pick up what it lands from store state '
      'after it suspends (after an await, in a loop around one, in a callback '
      'or a generator): an unmarked member could feed it and commit without '
      'being registered. Land only what this call fixed: its parameters, the '
      'state read before suspending, and the database.';

  void _site(AstNode node) =>
      report(RuleSite(node, ReaderPositionWriters.unmarkedKind, _message));

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (!node.inDeclarationContext() &&
        (sources._stateful(node) ||
            (tainted.contains(node.element) && !_isPlainWriteTarget(node))) &&
        suspensions.isAfter(node)) {
      _site(node);
    }
    super.visitSimpleIdentifier(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    if (sources._readsStateVia(node.constructorName.element) &&
        suspensions.isAfter(node)) {
      _site(node.constructorName);
    }
    super.visitInstanceCreationExpression(node);
  }
}
