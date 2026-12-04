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
///   同一成员）解析到 fushi_core 数据库的书级进度写入 API：落库原语 `putBookPosition`（按
///   书的进度形态写 `reader_positions` 或单章漫画那一章的章状态）与它文字书分支的后端
///   `upsertReaderPosition`。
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
///   `ReaderProgressSession.commit`；方法、getter、setter、顶层函数、扩展成员都认）；按
///   注解认，不按方法名。
/// - [ReaderPositionWriters.unmarkedKind]（只在进度仓文件里，额度恒为 0）：进度仓里通往
///   落库的引用——数据库写入 API、`@progressWriter` 成员（含私有落库内核 `_commit` /
///   `_commitInTransaction`）——不是「打了 `@progressWriter` 的方法 / getter / setter /
///   顶层函数自己函数体里的当场调用」；以及进度仓里出现表对象 / manager API。
/// - [ReaderPositionWriters.ownerKind]（只在页面层）：新建 `ReadingPositionMachine` /
///   `ReadingPositionDriver`（只认这两个类本身，fushi_engine / fushi app 里的定义）。
/// - [ReaderPositionWriters.mirrorKind]（只在页面层）：非 final 的字段 / 顶层变量，声明
///   类型（含可空、泛型实参、record 字段）里有位置机的值类型或落库模型 `ReaderPosition`。
///
/// **落库函数值靠结构收口，不靠数据流判据**（BUG-5655 第 10 轮，集成方拍板）。第 6～9 轮
/// 曾按数据流追「落库路径的函数值 / 待写数据离开写口」，每轮复审都能找到新绕法（`Future`
/// 带出、参数 / 接收者持有者、跨库调用结果……），那些判据已整体删除。现在的结构：
/// - **进度仓外拿不到落库函数**：落库内核 `_commit` / `_commitInTransaction` 是进度仓库
///   的私有成员，库外引用编译不过；`ReaderProgressStore` / `ReaderProgressSession` 是
///   `final class`、会话构造函数私有，库外继承 / 实现 / 覆写写口编译不过。库外能做的只有
///   拿着进度快照（`ReaderProgressWrite` / 会话的位置）调写口，每处引用（含 tear-off：
///   它与写一个转调的包装函数同义，登记的都是写它的那个文件）进 commitKind 的账。
/// - **进度仓里不产生落库函数值**：落库引用只许当场调用、只许写在写口自己的函数体里，
///   外面除了 drift 事务的 action（drift 声明的 `transaction`，或 fushi_core 里覆写它的
///   同名方法——信任按声明所在的包认）不套闭包 / 局部函数，生成器体里、`late` 变量的
///   初始化式里（第一次读时才求值）都不许。于是进度仓
///   里能落库的函数值只有写口成员本身，而它们只能被调用、不能被取成值：字段、变量、
///   集合、`Future`、record 都装不下落库函数，「写口外拿到它再调」写不出来。这几条都是
///   语法位置上的判断（节点在哪、被调还是被取值），不追值往哪儿流。
/// - **新写口登记不靠自愿**：进度仓里碰到落库路径的成员自己必须打注解，外部对它的引用
///   随之进账；字段 / 构造函数 / 顶层变量不能当写口（字段上的注解不跟到隐式 getter）。
///
/// **信任边界**：进度仓文件本身是受审的唯一写者，lint 不验证它内部的行为——正如裁决
/// 规则写得对不对由进度仓的行为测试守，不由 lint 守。写口执行期间读进度仓自己的状态
/// （一个长驻写口被同文件里不打注解的方法喂数据）属于进度仓内部行为，不在本规则里；
/// 进度仓的公开写口集合由注解 + 本规则 + 评审守。lint 同样管不到跨库调用的函数体。登记在
/// BUG-5655。
///
/// **事务 action 的运行期截获**：本规则按静态 callee 信任 `transaction`，运行期分派由类型
/// 结构和进度仓自己堵：`FushiDatabase` 是 `base class`（库外 `implements` 编译不过），它的
/// `transaction` 是 `@nonVirtual`（库外子类覆写它截留 action 是分析错误）；进度仓交出去的
/// action 带一次性票据（只能跑一次、事务调用返回后作废，重放抛
/// `ReaderProgressActionReplayed`，`reader_progress_store_test.dart` 守）。剩下的是库外
/// 子类压掉 `@nonVirtual` 后在事务外**只跑一次** action：写入照常裁决、照常广播，丢的
/// 只是原子性；`FushiDatabase` 改 `final` 才能编译期堵死，见 BUG-5778。
///
/// **dynamic 调用**：判据按解析出的元素认，`dynamic` 接收者上的成员访问没有元素。进度仓
/// 文件里一律不许 dynamic 成员访问（[ReaderPositionWriters.unmarkedKind]：
/// `(this as dynamic)._commit(w)` 在同库里运行期能解析到私有落库内核）；进度仓外故意
/// 转成 `dynamic` 再调写口 / 写入 API 本规则看不见——这是所有按元素判的规则共有的盲区，
/// 由 `fushi_no_dynamic_calls`（`avoid_dynamic_calls` 的棘轮版，全部挂载包的 lib/，
/// 存量登记在账、新增一律报）按类堵住（BUG-5765）。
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
    final _Collector collector = _Collector(
      pageLayer: ReaderPositionWriters.pagePrefixes.any(path.startsWith),
      storeFile: path == ReaderPositionWriters.storeEntry,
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

/// fushi_core 数据库的书级进度写入 API（落库原语与它文字书分支的后端）。
const Set<String> _databaseWrites = <String>{
  'putBookPosition',
  'upsertReaderPosition',
};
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
    required this.sqlText,
    required this.sinks,
  });

  /// 文件在页面层（位置所有者 / 镜像字段只在这里判）。
  final bool pageLayer;

  /// 文件是进度仓本身：通往落库的引用只许出现在 `@progressWriter` 写口里，写口外的算
  /// [ReaderPositionWriters.unmarkedKind]。
  final bool storeFile;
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
                  'book-level progress is written only by ReaderProgressStore; '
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
      } else if (storeFile && _isDynamicMemberAccess(node)) {
        sites.add(
          RuleSite(
            node,
            ReaderPositionWriters.unmarkedKind,
            'a dynamic member access is invisible to this rule (it can reach '
            'the landing kernel at run time): use a typed receiver in '
            'ReaderProgressStore.',
          ),
        );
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

  /// 进度仓里一个通往落库的引用（数据库写入 API、`@progressWriter` 成员）：只许写成
  /// 打了注解的成员自己函数体里的当场调用（[_landingSiteProblem]），否则算
  /// [ReaderPositionWriters.unmarkedKind]。
  RuleSite? _landing(SimpleIdentifier node) {
    final String? problem = _landingSiteProblem(node);
    return problem == null
        ? null
        : RuleSite(node, ReaderPositionWriters.unmarkedKind, problem);
  }

  /// 表类型的命中。进度仓里的表对象 / manager API 一律报
  /// [ReaderPositionWriters.unmarkedKind]：进度仓只经 `putBookPosition` 落库，表
  /// 对象是能被向上转型带出写口、在写口外按类型认不出的落库路径的值（见类注释）。
  /// companion 是裁决拼整行的正常写法，仍按 [ReaderPositionWriters.tableKind] 计，进度仓
  /// 不计数。
  RuleSite? _tableSite(AstNode node, DartType type) =>
      storeFile && !_isCompanion(type)
      ? RuleSite(
          node,
          ReaderPositionWriters.unmarkedKind,
          'ReaderProgressStore lands only through '
          'FushiDatabase.putBookPosition; a table object / manager can be '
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
    _databaseWrites.contains(element.name) &&
    _inPackage(element, 'fushi_core');

/// [element] 解析到进度仓的写口：fushi_audio 里打了 `@progressWriter`（`ProgressWriter`
/// 标记）的成员（方法、getter、setter、顶层函数、扩展成员）。按注解认，不按方法名。
///
/// 子类覆写不另认：进度仓的类都是 `final`，库外继承 / 实现编译不过；库内的覆写只要碰到
/// 落库路径（`super.commit(…)`），它自己就得打注解（[_landingSiteProblem]）。
bool _isStoreCommit(Element? element) =>
    element is ExecutableElement &&
    element is! ConstructorElement &&
    _isProgressWriter(element.baseElement);

/// 进度仓文件里一个通往落库的引用 [node]（数据库写入 API、`@progressWriter` 成员）的
/// 位置问题；`null` = 合法。
///
/// 合法的写法只有一种：在打了 `@progressWriter` 的方法 / getter / setter / 顶层函数
/// **自己的函数体里当场调用**——不取 tear-off；外面除了「drift 事务的 action」
/// （[_isTransactionAction]）不套别的闭包 / 局部函数；函数体不是生成器；不写在 `late`
/// 变量的初始化式里（它要到第一次读这个变量时才求值，是隐式的 thunk）。能把执行推迟
/// 的语法位置就这四类：闭包 / 局部函数、生成器体、`late` 初始化式——字段 / 顶层变量
/// 的初始化式不在任何写口成员里，已按「不是写口」报。
///
/// 这是结构上的收口，不是数据流判据：进度仓里落库路径的函数值于是只有写口成员本身，
/// 而写口成员只能被调用、不能被取成值，没有任何变量、字段、集合、`Future`、record 装得
/// 下它，「写口外拿到落库函数再调」在进度仓里写不出来；进度仓外更拿不到——落库内核是
/// 库私有成员（库外引用编译不过），进度仓的类是 `final`（库外继承 / 覆写编译不过），对外
/// 只有写口的调用，每处调用进 [ReaderPositionWriters.commitKind] 的账。
String? _landingSiteProblem(SimpleIdentifier node) {
  final AstNode? member = _enclosingMember(node);
  if (member == null || !_isMarked(_declaredElement(member))) {
    return 'a ReaderProgressStore member that reaches the database must '
        'itself be a @progressWriter method, so every caller is registered.';
  }
  if (!_invokedInPlace(node)) {
    return 'a @progressWriter member or the database write is only ever '
        'called in place, never taken as a function value.';
  }
  for (
    AstNode? n = node.parent;
    n != null && !identical(n, member);
    n = n.parent
  ) {
    if (n is FunctionBody && n.isGenerator) {
      return 'a generator body runs whenever its holder iterates it: do not '
          'reach the database from sync* / async*.';
    }
    if (n is FunctionExpression &&
        !identical(n.parent, member) &&
        !_isTransactionAction(n)) {
      return 'reach the database directly in the @progressWriter body (or in '
          'the action of a drift transaction), not inside a closure or local '
          'function that can be kept and called later.';
    }
    if (n is VariableDeclarationList && n.isLate) {
      return 'a late variable initializer runs whenever the variable is first '
          'read, not in this call: do not reach the database from one.';
    }
  }
  return null;
}

/// [node] 是 `dynamic` 接收者上的成员名（方法调用、属性读写，含级联）：没有解析出的
/// 元素，运行期按名字查找，按元素判的规则看不见它。
bool _isDynamicMemberAccess(SimpleIdentifier node) {
  if (node.element != null) return false;
  final AstNode? parent = node.parent;
  final Expression? receiver = switch (parent) {
    final MethodInvocation m when identical(m.methodName, node) => m.realTarget,
    final PropertyAccess p when identical(p.propertyName, node) => p.realTarget,
    final PrefixedIdentifier p when identical(p.identifier, node) => p.prefix,
    _ => null,
  };
  return receiver != null && receiver.staticType is DynamicType;
}

/// [node] 所在的成员：类 / mixin / 扩展的成员，或顶层声明（局部函数不算，它在外层成员
/// 里）。
AstNode? _enclosingMember(AstNode node) {
  for (AstNode? n = node.parent; n != null; n = n.parent) {
    if (n is ClassMember) return n;
    if (n is CompilationUnitMember && n.parent is CompilationUnit) return n;
  }
  return null;
}

/// 能当写口的成员（方法 / getter / setter / 顶层函数）声明的元素；字段、构造函数、顶层
/// 变量不能当写口（字段上的注解不跟到隐式 getter），返回 null。
Element? _declaredElement(AstNode member) => switch (member) {
  final MethodDeclaration m => m.declaredFragment?.element,
  final FunctionDeclaration f => f.declaredFragment?.element,
  _ => null,
};

bool _isMarked(Element? member) => member != null && _isProgressWriter(member);

/// [node] 是当场调用：方法 / 函数是 [MethodInvocation] 的被调者（含级联）；getter /
/// setter 的引用本身就是调用。
bool _invokedInPlace(SimpleIdentifier node) {
  final Element? element = node.element;
  if (element is! MethodElement && element is! TopLevelFunctionElement) {
    return true;
  }
  final AstNode? parent = node.parent;
  return parent is MethodInvocation && identical(parent.methodName, node);
}

/// [f] 是一次 drift 事务调用的 action（`transaction` 的第一个位置实参）。事务在这次
/// 调用里把 action 跑一次、交回它的结果，不留着它（[_isDriftTransaction]）；action 里
/// 每个落库引用同样只能当场调用，所以结果里也不会是落库路径的函数值。
bool _isTransactionAction(FunctionExpression f) {
  final (Expression e, AstNode? p) = _unparen(f);
  if (p is! ArgumentList ||
      p.arguments.isEmpty ||
      !identical(p.arguments.first, e)) {
    return false;
  }
  final AstNode? call = p.parent;
  if (call is! MethodInvocation) return false;
  final Element? callee = call.methodName.element;
  return callee is ExecutableElement && _isDriftTransaction(callee.baseElement);
}

/// [callee] 是 drift 声明的 `transaction`，或 fushi_core 里覆写它的同名方法
/// （`FushiDatabase.transaction`：契约仍是「在这次调用里跑完 action、不留着它」，已核对）。
/// 信任按**声明所在的包**认：进度仓所在包或别的包里写的覆写（进度仓文件里自写一个
/// `FushiDatabase` 子类覆写 `transaction`、把 action 存起来）不算，别处叫 `transaction`
/// 的方法也不算。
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

/// 跳过括号：返回最外层的括号表达式和它的父节点。
(Expression, AstNode?) _unparen(Expression e) {
  Expression cur = e;
  while (cur.parent is ParenthesizedExpression) {
    cur = cur.parent! as Expression;
  }
  return (cur, cur.parent);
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
