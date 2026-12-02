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
///   体里、生成器体里）不许用写口外的人能改的东西——进度仓 / 会话实例上的字段（final 也
///   算，声明在它们的父类 / mixin 里的也算）、任何库的静态字段与顶层变量，读这些状态的
///   本文件成员；`await` 来的值（落库调用与数据库读除外）与 `await for` 的元素；写口自己
///   交出去过的局部量（从交出去那一刻起）；以及带着上面这些的局部量。例外只有 const、
///   类型是 drift 数据库的 final 字段、只当 void 调用接收者的落地广播。写口于是只能把这一次
///   调用定下的东西落库（参数、让出控制前读到的状态、库里的当前行）。
///
///   **「新写口不登记就提交不进来」成立的范围**：待写数据只在进度仓文件内流转时。lint 管
///   不到三种绕出本文件的信道——跨库调用（另一个库的函数读它自己的可变状态再交回来，
///   或结果被用到的跨库调用把实参存进它自己的全局；函数体看不见）、数据库本身（写口外把待写内容写进别的表、写口读出来）、落库调用的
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

/// 进度仓写口的**数据来源**（BUG-5655 第 8、9 轮）：写口这一次调用让出控制之后，不许
/// 再用写口外的人能改的东西。
///
/// 被守住的那类问题：写口这一次执行可以一直不结束（`while (!_closed) { await …; }`），
/// 也可以晚些才落库（等一个 `Completer`、`await for` 一条流），写口外的人就能续上它——
/// 一个不打注解的 `schedule(w) => _pending = w`、`feed(w) => _waiter?.complete(w)`、
/// `feed(w) => _boxes.last.add(w)` 每被调一次都等于向进度仓提交，却不进账本。函数值不
/// 离开写口（[_escapes]）管不到这条路：值没离开，是「这一次执行」被写口外的人续上了。
///
/// 写口外的人能改的东西有两个来路，都按类认：
/// - **进度仓自己持有的状态**：写口从它那里读。
/// - **写口交出去的东西**：写口新建一个容器 / `Completer`，交给写口外能存住它的地方，
///   之后从这个引用读回来；或者干脆 `await` 一个写口外的人来完成的 `Future`。
///
/// 判据：写口（进度仓文件里打了 `@progressWriter` 的成员）在**让出控制之后**的位置——
/// 某个 `await` / `await for` 之后、套着 `await` 的循环里、闭包 / 局部函数体里（它们何时
/// 被调用不由这一次调用决定，一律按之后算）、生成器函数体里——不许出现：
/// - **读进度仓状态**（[_WriterSources._readsState]）：进度仓 / 会话实例上的字段——按
///   「这个字段是不是进度仓 / 会话实例的成员」认（[_WriterSources.stateHolders]：声明
///   了写口的类、它们的全部父类型（父类、mixin、接口），以及本文件里它们的子类），不按
///   字段声明在哪个类认，把字段挪进 mixin / 父类照样算——任何库的静态字段与顶层变量；
///   final 也算（`final List<…> _queue` 照样能被写口外的人填）。const 不算；类型是 drift
///   数据库的 final 字段不算（从库里读当前行就是裁决的依据，落库路径本来就经它）；只当
///   返回 void 的调用的接收者（`_landings.add(…)`，落地广播只往外送、不往回给）不算。
/// - **调用会读进度仓状态的本文件成员**（[_WriterSources._stateReading]：方法、getter、
///   构造函数、顶层函数，按函数体求不动点）：`_dequeue()` 换个名字读字段同样是这条路。
/// - **用 `await` 来的值**（[_isExternalAwait]）：被 await 的不是落库调用、也不是数据库
///   调用（fushi_core / drift 声明的、在数据库对象上的方法），它的结果就是写口外的输入——
///   局部 `Completer` 的 `future`、参数传进来的 `Future`、本文件 helper 交回的 `Future`
///   一样。值被丢掉的 `await`（`await alongside();`、`await Future.delayed(…)`）只是等，
///   不算用。`await for` 的元素同理。
/// - **用写口交出去过的局部量 / 形参**（[_Publication]），从交出去那一刻起（套着那一处
///   的循环里也算）：作为实参交给结果被丢掉 / 返回 void 的调用（含「落地广播」例外里的
///   实参，`_boxes.add(q)`）、交给接收者带着进度仓状态的调用、交给会把这个形参交出去的
///   本文件成员（形参摘要按函数体求不动点）；被取了成员 tear-off（`box.add`）；赋给
///   字段 / 顶层变量 / 下标 / 别的对象的属性；被会离开写口的闭包 / 局部函数捕获。交出去
///   的量被别的量装着（初值、赋值、作为接收者 / 实参放进去）的，那些量跟着算交出去。
///   落库调用与数据库调用的实参不算交出去（数据库是落库路径本身）；值只来自落库调用与
///   数据库调用结果的局部量不跟踪（交回的是库里的当前行与裁决结论）。结果被用到的调用
///   （构造、`readerPositionOfRow(current)`）按「实参流进结果」处理：结果再被交出去，
///   实参跟着算。
/// - **用带着上面这些的局部量**（[_WriterSources._taintOf]）：初值 / 赋值 / 模式匹配 /
///   for-in 的来源里有上面几种引用（`final q = _queue;` 在让出控制前拿到的容器，之后
///   `q.removeLast()` 读到的是写口外的人放进去的）；或者在声明它的函数之外被赋值（闭包
///   `listen((w) => p = w)` 往回写）。落库调用（写口 / 内核 / 数据库写入 API）的结果
///   不算带着：它交回的是库里的当前行与裁决结论。
///
/// 让出控制之前读状态照常（会话 `commit` 读 `_base` 拼写入：那是被登记的调用方此刻的
/// 状态，这一次调用之内定下）。写口于是只能把**这一次调用**定下的东西落库——参数、开头
/// 读到的状态、自己没交出去过的局部量、库里的当前行——每一次提交都对应一个登记在账的
/// 调用。
///
/// **边界**（不在本判据里，见类注释与 BUG-5655）：跨库调用看不见函数体（另一个库的函数
/// 读它自己的可变状态再交回来；结果被用到的跨库调用把实参存进它自己的全局）；数据库本身
/// 当信道（写口外把待写内容写进别的表、写口读出来）；落库调用的结果按「不带进度仓状态」
/// 信任（一个写口把实参原样交回）。
class _WriterSources {
  _WriterSources(CompilationUnit unit) {
    final _Declarations d = _Declarations();
    unit.accept(d);
    stateHolders = _stateHolders(d.owners, d.classes);
    executables = d.executables;
    callables = <Element, AstNode>{...d.executables, ...d.localFunctions};
    writers = d.writers;
    _stateReading = _computeStateReading();
    _computePublishingParams();
  }

  /// 本文件里有函数体可看的可调用声明：[executables] 加上局部函数。调它们的地方按形参
  /// 摘要（[_publishingParams]）判实参交没交出去。
  late final Map<Element, AstNode> callables;

  /// 实例字段算进度仓状态的类：本文件里声明了 `@progressWriter` 成员的类（进度仓、
  /// 会话）、它们的全部父类型（父类、mixin、接口——字段挪进 mixin / 父类后仍是进度仓
  /// 实例的成员），以及本文件里它们的子类。
  late final Set<InterfaceElement> stateHolders;

  /// 本文件里的可执行声明（方法、getter / setter、构造函数、顶层函数）。
  late final Map<Element, AstNode> executables;

  /// 本文件里打了 `@progressWriter` 的成员的函数体。
  late final List<FunctionBody> writers;

  late final Set<Element> _stateReading;

  /// 本文件成员里会把实参交出去的形参（[_Publication]；按函数体求不动点）。
  final Set<Element> _publishingParams = <Element>{};

  List<RuleSite> sites() {
    final List<RuleSite> out = <RuleSite>[];
    for (final FunctionBody body in writers) {
      body.accept(
        _PostSuspensionReads(this, _Suspensions(body), _taintOf(body), out.add),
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
    if (!_isStateVariable(read)) return false;
    final PropertyInducingElement v =
        (read!.baseElement as PropertyAccessorElement).variable;
    if (v.isFinal && _isDatabase(v.type)) return false;
    return !(parent is MethodInvocation &&
        identical(parent.target, ref) &&
        parent.staticType is VoidType);
  }

  /// [accessor] 是进度仓状态的访问器：[stateHolders] 实例上的字段，或任何库的静态字段
  /// / 顶层变量（const 除外）。
  bool _isStateVariable(Element? accessor) {
    final Element? base = accessor?.baseElement;
    if (base is! PropertyAccessorElement || !base.isOriginVariable) {
      return false;
    }
    final PropertyInducingElement v = base.variable;
    if (v.isConst) return false;
    if (v is FieldElement && !v.isStatic) {
      final Element owner = v.enclosingElement;
      return owner is InterfaceElement && stateHolders.contains(owner);
    }
    return true;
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

  /// [e] 的子树里有读进度仓状态的引用（交给它的东西写口外的人拿得到）。
  bool _hasState(AstNode e) {
    final _CarryProbe probe = _CarryProbe(this, _Taint.none);
    e.accept(probe);
    return probe.found;
  }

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

  /// 本文件成员的形参摘要：函数体把这个形参交出去（[_Publication]）。调用它的地方把
  /// 对应的实参算交出去。
  void _computePublishingParams() {
    bool grew = true;
    while (grew) {
      grew = false;
      for (final AstNode declaration in callables.values) {
        final FunctionBody? body = _bodyOfDeclaration(declaration);
        if (body == null) continue;
        final _Publication pub = _publication(declaration, body);
        for (final Element p in pub.at.keys) {
          final AstNode? at = pub.sources.declaredAt[p];
          if (p is FormalParameterElement &&
              at != null &&
              _bodyOf(at) == body &&
              _publishingParams.add(p)) {
            grew = true;
          }
        }
      }
    }
  }

  /// [node]（一个可执行声明或写口函数体，[body] 是它的函数体）里交出去的局部量 / 形参。
  _Publication _publication(AstNode node, FunctionBody body) {
    final _LocalSources sources = _LocalSources(body);
    node.accept(sources);
    final _Publication pub = _Publication(sources, _trustedLocals(sources));
    node.accept(
      _PublishProbe(
        this,
        pub,
        node,
        node is ConstructorDeclaration
            ? node.declaredFragment?.element.enclosingElement
            : null,
      ),
    );
    // 局部量装着它的初值 / 赋值里的局部量（`final wrap = [q]`）。for-in 的元素、模式
    // 拆出来的部分是从容器里取出来的，不装着容器，不记边。
    for (final MapEntry<Element, List<Expression>> e
        in sources.sources.entries) {
      for (final Expression x in e.value) {
        final AstNode? p = x.parent;
        if (p is! VariableDeclaration && p is! AssignmentExpression) continue;
        for (final SimpleIdentifier l in _localRefs(x, sources)) {
          pub.edges.add((e.key, l.element!.baseElement, l));
        }
      }
    }
    pub.spread(const <Element>{});
    return pub;
  }

  /// 写口 [body] 里带着写口外可改的东西的局部量 / 形参（求到不动点）。
  _Taint _taintOf(FunctionBody body) {
    final _Publication pub = _publication(body, body);
    final _LocalSources sources = pub.sources;
    final _Taint taint = _Taint(sources.declaredAt, pub.at)
      ..whole.addAll(sources.assignedElsewhere)
      ..whole.addAll(sources.external);
    bool grew = true;
    while (grew) {
      grew = false;
      for (final MapEntry<Element, List<Expression>> e
          in sources.sources.entries) {
        if (taint.whole.contains(e.key)) continue;
        if (e.value.any((Expression x) => _carries(x, taint))) {
          taint.whole.add(e.key);
          grew = true;
        }
      }
      if (pub.spread(taint.whole)) grew = true;
    }
    return taint;
  }

  /// [e] 的值可能带着写口外可改的东西：子树里（含闭包体）有读状态的引用、带着的局部
  /// 量、用到值的外部 `await`；落库调用的接收者与实参不看（它交回的是库里的当前行与
  /// 裁决结论）。
  bool _carries(Expression e, _Taint taint) {
    final _CarryProbe probe = _CarryProbe(this, taint);
    e.accept(probe);
    return probe.found;
  }
}

/// 实例字段算进度仓状态的类（[_WriterSources.stateHolders]）。
Set<InterfaceElement> _stateHolders(
  Set<InterfaceElement> owners,
  List<InterfaceElement> declared,
) {
  final Set<InterfaceElement> holders = <InterfaceElement>{...owners};
  for (final InterfaceElement o in owners) {
    for (final InterfaceType t in o.allSupertypes) {
      holders.add(t.element);
    }
  }
  for (final InterfaceElement c in declared) {
    if (c.allSupertypes.any((InterfaceType t) => owners.contains(t.element))) {
      holders.add(c);
    }
  }
  return holders;
}

FunctionBody? _bodyOfDeclaration(AstNode declaration) => switch (declaration) {
  final MethodDeclaration m => m.body,
  final FunctionDeclaration f => f.functionExpression.body,
  final ConstructorDeclaration c => c.body,
  _ => null,
};

/// 写口里带着写口外可改的东西的局部量 / 形参。
class _Taint {
  _Taint(this.declaredAt, this.publishedAt);

  /// 什么都不带（只看进度仓状态时用）。
  static final _Taint none = _Taint(
    <Element, AstNode>{},
    <Element, Set<AstNode>>{},
  );

  /// 局部量 / 形参的声明处。
  final Map<Element, AstNode> declaredAt;

  /// 整个都算带着：值来自进度仓状态、来自外部 `await` / `await for`，或在声明它的函数
  /// 之外被赋值。
  final Set<Element> whole = <Element>{};

  /// 交出去的位置（[_Publication.at]）：从这些位置起算带着。
  final Map<Element, Set<AstNode>> publishedAt;

  /// [id] 读到一个带着的局部量。
  bool reads(SimpleIdentifier id) {
    if (id.inDeclarationContext() || _isPlainWriteTarget(id)) return false;
    final Element? e = id.element?.baseElement;
    if (e == null) return false;
    if (whole.contains(e)) return true;
    final Set<AstNode>? at = publishedAt[e];
    return at != null && at.any((AstNode p) => _readAfter(p, id, e));
  }

  /// [read] 在交出去的位置 [p] 之后：文本上在后（闭包捕获从闭包结束处算：闭包自己就是
  /// 拿着它的那个人），或同在一个循环里、而 [local] 声明在循环外（上一轮交出去的）。
  bool _readAfter(AstNode p, AstNode read, Element local) {
    if (identical(p, read)) return false;
    final int from = p is FunctionExpression ? p.end : p.offset;
    if (from < read.offset) return true;
    final AstNode? declared = declaredAt[local];
    for (AstNode? n = read.parent; n != null; n = n.parent) {
      if ((n is ForStatement || n is WhileStatement || n is DoStatement) &&
          _within(p, n) &&
          (declared == null || !_within(declared, n))) {
        return true;
      }
    }
    return false;
  }
}

bool _within(AstNode inner, AstNode outer) =>
    inner.offset >= outer.offset && inner.end <= outer.end;

/// 一段代码（写口或本文件成员）里交出去的局部量 / 形参（判据见 [_WriterSources] 类
/// 注释）。
class _Publication {
  _Publication(this.sources, this.trusted);

  final _LocalSources sources;

  /// 值只来自落库调用 / 数据库调用结果的局部量（[_trustedLocals]）：不跟踪。
  final Set<Element> trusted;

  /// 局部量 / 形参 → 交出去的位置。
  final Map<Element, Set<AstNode>> at = <Element, Set<AstNode>>{};

  /// `(holder, held, where)`：[holder] 装着 [held]（[held] 在 `where` 处放进去）。
  /// [holder] 交出去了，[held] 从两处里靠后的那一处起也算交出去；[holder] 带着进度仓
  /// 状态（往状态里放），[held] 从 `where` 起算交出去。
  final List<(Element, Element, AstNode)> edges =
      <(Element, Element, AstNode)>[];

  void publish(Element e, AstNode where) {
    if (!trusted.contains(e)) (at[e] ??= <AstNode>{}).add(where);
  }

  /// 沿 [edges] 把交出去传开，[stateful] 是带着进度仓状态的局部量（求到不动点）。返回
  /// 有没有新增。
  bool spread(Set<Element> stateful) {
    bool any = false;
    bool grew = true;
    while (grew) {
      grew = false;
      for (final (Element holder, Element held, AstNode where) in edges) {
        if (trusted.contains(held)) continue;
        final Set<AstNode> from = <AstNode>{
          for (final AstNode p in at[holder] ?? const <AstNode>{})
            p.offset > where.offset ? p : where,
          if (stateful.contains(holder)) where,
        };
        if (from.isEmpty) continue;
        final Set<AstNode> into = at[held] ??= <AstNode>{};
        final int before = into.length;
        into.addAll(from);
        if (into.length != before) {
          grew = true;
          any = true;
        }
      }
    }
    return any;
  }
}

/// 值只来自落库调用 / 数据库调用结果（或这样的局部量、对它们的模式匹配 / for-in）的
/// 局部量（求到不动点）。
Set<Element> _trustedLocals(_LocalSources sources) {
  final Set<Element> trusted = <Element>{};
  bool grew = true;
  while (grew) {
    grew = false;
    for (final MapEntry<Element, List<Expression>> e
        in sources.sources.entries) {
      if (trusted.contains(e.key) || sources.external.contains(e.key)) {
        continue;
      }
      if (e.value.every((Expression x) => _isTrustedValue(x, trusted))) {
        trusted.add(e.key);
        grew = true;
      }
    }
  }
  return trusted;
}

bool _isTrustedValue(Expression x, Set<Element> trusted) =>
    switch (x.unParenthesized) {
      AwaitExpression(:final Expression expression) => _isTrustedValue(
        expression,
        trusted,
      ),
      final MethodInvocation m => _isLandingCall(m) || _isDatabaseCall(m),
      final SimpleIdentifier id => trusted.contains(id.element?.baseElement),
      PostfixExpression(:final Expression operand) => _isTrustedValue(
        operand,
        trusted,
      ),
      NullLiteral() => true,
      _ => false,
    };

/// [sub] 里引用的局部量 / 形参（不含 [sub] 里自己声明的；落库调用与数据库调用的实参里
/// 的不算——流到那里的是调用的结果）。
List<SimpleIdentifier> _localRefs(AstNode sub, _LocalSources sources) {
  final _LocalRefs refs = _LocalRefs(sub, sources);
  sub.accept(refs);
  return refs.found;
}

class _LocalRefs extends CodeVisitor {
  _LocalRefs(this.sub, this.sources);

  final AstNode sub;
  final _LocalSources sources;
  final List<SimpleIdentifier> found = <SimpleIdentifier>[];

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (_isLandingCall(node) || _isDatabaseCall(node)) return;
    super.visitMethodInvocation(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (!node.inDeclarationContext()) {
      final Element? e = node.element?.baseElement;
      if (e is LocalVariableElement || e is FormalParameterElement) {
        final AstNode? declared = sources.declaredAt[e];
        if (declared == null || !_within(declared, sub)) found.add(node);
      }
    }
    super.visitSimpleIdentifier(node);
  }
}

/// 找出交出去的位置（[_Publication]）。[root] 是被看的那段代码；[constructed] 是构造
/// 函数所在的类：构造函数里往这个新对象自己的字段里放，是流进结果，不算交出去。
class _PublishProbe extends CodeVisitor {
  _PublishProbe(this.sources, this.pub, this.root, this.constructed);

  final _WriterSources sources;
  final _Publication pub;
  final AstNode root;
  final Element? constructed;

  void _publishAll(AstNode sub) {
    for (final SimpleIdentifier l in _localRefs(sub, pub.sources)) {
      pub.publish(l.element!.baseElement, l);
    }
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (!_isLandingCall(node) && !_isDatabaseCall(node)) {
      _call(node, node.realTarget, node.argumentList);
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitFunctionExpressionInvocation(FunctionExpressionInvocation node) {
    _call(node, null, node.argumentList);
    super.visitFunctionExpressionInvocation(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    _call(node, null, node.argumentList);
    super.visitInstanceCreationExpression(node);
  }

  /// 一次调用的实参。被调的是本文件里有函数体可看的（[_WriterSources.callables]）：
  /// 只按形参摘要算，函数体交出去的形参对应的实参算交出去。别的（跨库、经函数值调）：
  /// 结果被丢掉 / 返回 void（`_boxes.add(q)`）、接收者带着进度仓状态
  /// （`_registry.register(q)`）的一律算交出去，其余按「接收者里的局部量装着实参」记边，
  /// 结果另由来源记边。
  void _call(Expression call, Expression? target, ArgumentList args) {
    final Element? callee = switch (call) {
      final MethodInvocation m => m.methodName.element,
      final InstanceCreationExpression c => c.constructorName.element,
      final FunctionExpressionInvocation f => f.element,
      _ => null,
    }?.baseElement;
    final bool seen = callee != null && sources.callables.containsKey(callee);
    if (!seen &&
        (call.staticType is VoidType ||
            _discarded(call) ||
            (target != null && sources._hasState(target)))) {
      _publishAll(args);
      return;
    }
    final List<SimpleIdentifier> holders = target == null
        ? const <SimpleIdentifier>[]
        : _localRefs(target, pub.sources);
    for (final Argument a in args.arguments) {
      final Element? p = a.correspondingParameter?.baseElement;
      if (p != null && sources._publishingParams.contains(p)) {
        _publishAll(a);
        continue;
      }
      if (seen) continue;
      for (final SimpleIdentifier h in holders) {
        for (final SimpleIdentifier l in _localRefs(a, pub.sources)) {
          pub.edges.add((h.element!.baseElement, l.element!.baseElement, l));
        }
      }
    }
  }

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    if (node.identifier.element is MethodElement) _publishAll(node.prefix);
    super.visitPrefixedIdentifier(node);
  }

  @override
  void visitPropertyAccess(PropertyAccess node) {
    if (node.propertyName.element is MethodElement) {
      _publishAll(node.realTarget);
    }
    super.visitPropertyAccess(node);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final Expression lhs = node.leftHandSide;
    final Element? written = node.writeElement?.baseElement;
    final bool toLocal =
        lhs is SimpleIdentifier &&
        (written is LocalVariableElement || written is FormalParameterElement);
    if (!toLocal && !_ownField(lhs, written)) _intoObject(lhs, node);
    super.visitAssignmentExpression(node);
  }

  /// 往一个对象的属性 / 下标里放：对象是这里新建的（`ReaderPosition()..x = r.x`），
  /// 是流进结果，结果另由来源记边；对象在局部量里，记「它装着」的边；其余（字段、
  /// 顶层变量、别处来的对象）算交出去。
  void _intoObject(Expression lhs, AssignmentExpression node) {
    final Expression? holder = switch (lhs) {
      final PropertyAccess p => p.realTarget,
      final PrefixedIdentifier p => p.prefix,
      final IndexExpression i => i.realTarget,
      _ => null,
    }?.unParenthesized;
    if (holder is InstanceCreationExpression || holder is TypedLiteral) return;
    final Element? local = holder is SimpleIdentifier
        ? holder.element?.baseElement
        : null;
    if (local is LocalVariableElement || local is FormalParameterElement) {
      for (final SimpleIdentifier l in _localRefs(
        node.rightHandSide,
        pub.sources,
      )) {
        pub.edges.add((local!, l.element!.baseElement, l));
      }
      return;
    }
    _publishAll(node.rightHandSide);
  }

  /// 构造函数里给新对象自己的实例字段赋值。
  bool _ownField(Expression lhs, Element? written) {
    if (constructed == null ||
        !(lhs is SimpleIdentifier ||
            (lhs is PropertyAccess && lhs.target is ThisExpression))) {
      return false;
    }
    if (written is! PropertyAccessorElement) return false;
    final PropertyInducingElement v = written.variable;
    return v is FieldElement &&
        !v.isStatic &&
        v.enclosingElement == constructed;
  }

  /// 会离开这一次执行的闭包 / 局部函数：闭包不在许可位置（[_valueEscapes]）；局部
  /// 函数有一处引用是不在许可位置的 tear-off。
  @override
  void visitFunctionExpression(FunctionExpression node) {
    final AstNode? parent = node.parent;
    final bool leaves = parent is FunctionDeclaration
        ? parent.parent is FunctionDeclarationStatement &&
              _tornOffAndLeaves(parent.declaredFragment?.element)
        : _valueEscapes(node);
    if (leaves) {
      for (final SimpleIdentifier l in _localRefs(node, pub.sources)) {
        pub.publish(l.element!.baseElement, node);
      }
    }
    super.visitFunctionExpression(node);
  }
}

/// 局部函数 [fn] 在 [_PublishProbe.root] 里有一处引用不是当场调用、也不在许可位置。
extension on _PublishProbe {
  bool _tornOffAndLeaves(Element? fn) {
    if (fn == null) return false;
    final _RefsTo refs = _RefsTo(fn);
    root.accept(refs);
    return refs.found.any((SimpleIdentifier ref) {
      final AstNode? parent = ref.parent;
      if (parent is MethodInvocation && identical(parent.methodName, ref)) {
        return false;
      }
      return _valueEscapes(ref);
    });
  }
}

class _RefsTo extends CodeVisitor {
  _RefsTo(this.target);

  final Element target;
  final List<SimpleIdentifier> found = <SimpleIdentifier>[];

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (!node.inDeclarationContext() && node.element == target) found.add(node);
    super.visitSimpleIdentifier(node);
  }
}

/// [e] 的值被丢掉：表达式语句（可以隔着括号 / `await`）、级联的一节、for 的更新部分。
bool _discarded(Expression e) {
  AstNode cur = e;
  while (true) {
    final AstNode? p = cur.parent;
    if (p is ParenthesizedExpression || p is AwaitExpression) {
      cur = p!;
      continue;
    }
    if (p is ExpressionStatement) return true;
    if (p is CascadeExpression) return !identical(p.target, cur);
    if (p is ForParts) return p.updaters.contains(cur);
    return false;
  }
}

/// 数据库调用：fushi_core / drift 声明的、在数据库对象上的方法（读当前行、开事务、写入
/// API）。进度仓文件里自写的覆写不算（同 [_isDriftTransaction]）。
bool _isDatabaseCall(MethodInvocation node) {
  final Element? callee = node.methodName.element;
  if (callee == null ||
      !(_inPackage(callee, 'fushi_core') || _inPackage(callee, 'drift'))) {
    return false;
  }
  final DartType? target = node.realTarget?.staticType;
  if (target != null && _isDatabase(target)) return true;
  final Element? owner = callee.enclosingElement;
  return owner is InterfaceElement && _isDatabase(owner.thisType);
}

/// `await` 写口外的输入：被 await 的不是落库调用、也不是数据库调用。
bool _isExternalAwait(AwaitExpression node) {
  final Expression x = node.expression.unParenthesized;
  return !(x is MethodInvocation && (_isLandingCall(x) || _isDatabaseCall(x)));
}

/// [node] 是一个局部量的初值 / 赋值 / 模式匹配来源：它的值经那个局部量判。
bool _bindsLocal(AwaitExpression node) {
  final (Expression e, AstNode? p) = _unparen(node);
  if (p is VariableDeclaration) return identical(p.initializer, e);
  if (p is PatternVariableDeclaration) return identical(p.expression, e);
  if (p is AssignmentExpression &&
      identical(p.rightHandSide, e) &&
      p.operator.type == TokenType.EQ &&
      p.leftHandSide is SimpleIdentifier) {
    final Element? w = p.writeElement?.baseElement;
    return w is LocalVariableElement || w is FormalParameterElement;
  }
  return false;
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
  final List<InterfaceElement> classes = <InterfaceElement>[];

  @override
  void visitClassDeclaration(ClassDeclaration node) {
    final InterfaceElement? e = node.declaredFragment?.element;
    if (e != null) classes.add(e);
    super.visitClassDeclaration(node);
  }

  @override
  void visitMixinDeclaration(MixinDeclaration node) {
    final InterfaceElement? e = node.declaredFragment?.element;
    if (e != null) classes.add(e);
    super.visitMixinDeclaration(node);
  }

  final Map<Element, AstNode> executables = <Element, AstNode>{};
  final Map<Element, AstNode> localFunctions = <Element, AstNode>{};
  final List<FunctionBody> writers = <FunctionBody>[];

  @override
  void visitFunctionDeclarationStatement(FunctionDeclarationStatement node) {
    final Element? e = node.functionDeclaration.declaredFragment?.element;
    if (e != null) localFunctions[e] = node.functionDeclaration;
    super.visitFunctionDeclarationStatement(node);
  }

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
  _CarryProbe(this.sources, this.taint);

  final _WriterSources sources;
  final _Taint taint;
  bool found = false;

  @override
  void visitAwaitExpression(AwaitExpression node) {
    if (_isExternalAwait(node)) found = true;
    super.visitAwaitExpression(node);
  }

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
    if (sources._stateful(node) || taint.reads(node)) found = true;
    super.visitSimpleIdentifier(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    if (sources._readsStateVia(node.constructorName.element)) found = true;
    super.visitInstanceCreationExpression(node);
  }
}

/// 写口函数体里每个局部量 / 形参的值从哪儿来；在声明它的函数体之外被赋值的另记
/// （[assignedElsewhere]：闭包往回写，何时写不由这一次调用决定）；`await for` 的元素
/// 另记（[external]：写口外的人往流里放的）。
class _LocalSources extends CodeVisitor {
  _LocalSources(this.writer);

  /// 写口自己的函数体：写口的形参算在这里声明。
  final FunctionBody writer;
  final Map<Element, List<Expression>> sources = <Element, List<Expression>>{};
  final Set<Element> assignedElsewhere = <Element>{};

  /// `await for` 的元素（被迭代的不是数据库调用）。
  final Set<Element> external = <Element>{};

  /// 局部量 / 形参的声明处。
  final Map<Element, AstNode> declaredAt = <Element, AstNode>{};
  final Map<Element, FunctionBody?> _declaredIn = <Element, FunctionBody?>{};

  void _add(Element? e, Expression? source) {
    if (e == null || source == null) return;
    (sources[e] ??= <Expression>[]).add(source);
  }

  void _declare(Element? e, AstNode node) {
    if (e == null) return;
    _declaredIn[e] = _bodyOf(node);
    declaredAt[e] = node;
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
    if (parts is ForEachPartsWithDeclaration) {
      _add(e, parts.iterable);
      if (e != null && _isAwaitFor(parts)) external.add(e);
    }
    super.visitDeclaredIdentifier(node);
  }

  @override
  void visitForEachPartsWithIdentifier(ForEachPartsWithIdentifier node) {
    _assigned(node.identifier.element, node.iterable, node);
    final Element? e = node.identifier.element?.baseElement;
    if (e != null && _isAwaitFor(node)) external.add(e);
    super.visitForEachPartsWithIdentifier(node);
  }

  @override
  void visitDeclaredVariablePattern(DeclaredVariablePattern node) {
    final Element? e = node.declaredFragment?.element;
    _declare(e, node);
    _add(e, _matchedBy(node));
    final ForEachPartsWithPattern? parts = _forEachOf(node);
    if (e != null && parts != null && _isAwaitFor(parts)) external.add(e);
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

/// [parts] 是 `await for` 的循环头，且被迭代的不是数据库调用 / 落库调用（库里的流）。
bool _isAwaitFor(ForEachParts parts) {
  final Token? keyword = switch (parts.parent) {
    ForStatement(:final Token? awaitKeyword) => awaitKeyword,
    ForElement(:final Token? awaitKeyword) => awaitKeyword,
    _ => null,
  };
  if (keyword == null) return false;
  final Expression it = parts.iterable.unParenthesized;
  return !(it is MethodInvocation &&
      (_isLandingCall(it) || _isDatabaseCall(it)));
}

/// 模式变量所在的带模式 for-in 循环头。
ForEachPartsWithPattern? _forEachOf(DartPattern pattern) {
  for (AstNode? n = pattern.parent; n != null; n = n.parent) {
    if (n is ForEachPartsWithPattern) return n;
    if (n is Statement || n is FunctionBody || n is Expression) return null;
  }
  return null;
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

/// 写口里让出控制之后用写口外可改的东西的位置，各报一处：读进度仓状态、读带着的局部
/// 量、用到值的外部 `await`（值进了局部量的，按那个局部量报）。
class _PostSuspensionReads extends CodeVisitor {
  _PostSuspensionReads(this.sources, this.suspensions, this.taint, this.report);

  final _WriterSources sources;
  final _Suspensions suspensions;
  final _Taint taint;
  final void Function(RuleSite site) report;

  static const String _message =
      'a @progressWriter call must not pick up what it lands, after it '
      'suspends (after an await, in a loop around one, in a callback or a '
      'generator), from anything an unmarked member can change: store state, '
      'an awaited value that is not a database call, or a local it handed '
      'out. An unmarked member could feed it and commit without being '
      'registered. Land only what this call fixed: its parameters, the state '
      'read before suspending, its own unshared locals, and the database.';

  void _site(AstNode node) =>
      report(RuleSite(node, ReaderPositionWriters.unmarkedKind, _message));

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (!node.inDeclarationContext() &&
        (sources._stateful(node) || taint.reads(node)) &&
        suspensions.isAfter(node)) {
      _site(node);
    }
    super.visitSimpleIdentifier(node);
  }

  @override
  void visitAwaitExpression(AwaitExpression node) {
    if (_isExternalAwait(node) && !_discarded(node) && !_bindsLocal(node)) {
      _site(node);
    }
    super.visitAwaitExpression(node);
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
