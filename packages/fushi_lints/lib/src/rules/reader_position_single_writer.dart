import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';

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
/// - [ReaderPositionWriters.commitKind]：引用解析到 fushi_audio 进度仓上打了
///   `@progressWriter` 的写口（`ReaderProgressStore.commit` / `commitAll`、
///   `ReaderProgressSession.commit`，及子类覆写的同名成员）；按注解认，不按方法名。
/// - [ReaderPositionWriters.kernelKind]（只在进度仓文件里）：进度仓内部通往落库的每个
///   引用——调落库内核（同样打 `@progressWriter` 的私有 `_commit` /
///   `_commitInTransaction`）、调数据库写入 API、碰表对象或 manager API。公开写口靠注解
///   认，可注解是定义处自愿加的；这一类把守口放在一定会经过的地方：进度仓里新加一个
///   公开写口，不管打没打注解、走内核还是直接写库，进度仓文件的计数都会超额。
///   companion 是裁决拼整行的正常写法，不在这一类里。
/// - [ReaderPositionWriters.ownerKind]（只在页面层）：新建 `ReadingPositionMachine` /
///   `ReadingPositionDriver`（只认这两个类本身，fushi_engine / fushi app 里的定义）。
/// - [ReaderPositionWriters.mirrorKind]（只在页面层）：非 final 的字段 / 顶层变量，声明
///   类型（含可空、泛型实参、record 字段）里有位置机的值类型或落库模型 `ReaderPosition`。
///
/// 放行只在账本：进度仓本身不计写入与表；每个向进度仓提交的地方各一行额度；页面的位置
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

class _Collector extends RecursiveAstVisitor<void> {
  _Collector({
    required this.pageLayer,
    required this.storeFile,
    required this.sqlText,
    required this.sinks,
  });

  /// 文件在页面层（位置所有者 / 镜像字段只在这里判）。
  final bool pageLayer;

  /// 文件是进度仓本身：通往落库的引用一律算 [ReaderPositionWriters.kernelKind]。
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
  void visitComment(Comment node) {}

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (!node.inDeclarationContext()) {
      if (_isDatabaseWrite(node.element)) {
        sites.add(
          storeFile
              ? _kernel(node)
              : RuleSite(
                  node,
                  ReaderPositionWriters.writeKind,
                  'reader_positions is written only by ReaderProgressStore; '
                  'commit a ReaderProgressWrite (or the reader session) '
                  'instead.',
                ),
        );
      } else if (_isStoreCommit(node.element)) {
        sites.add(
          storeFile
              ? _kernel(node)
              : RuleSite(
                  node,
                  ReaderPositionWriters.commitKind,
                  'every ReaderProgressStore committer is registered in the '
                  'ledger.',
                ),
        );
      } else if (_isTableType(node.staticType)) {
        sites.add(_tableSite(node, node.staticType!));
      }
    }
    super.visitSimpleIdentifier(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    final DartType? type = node.staticType;
    if (_isTableType(type)) {
      sites.add(_tableSite(node.constructorName, type!));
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

  /// 进度仓里一个通往落库的引用。
  RuleSite _kernel(AstNode node) => RuleSite(
    node,
    ReaderPositionWriters.kernelKind,
    'every path to the database inside ReaderProgressStore is registered: a '
    'new committer goes through the existing public writers.',
  );

  /// 表类型的命中：进度仓里的表对象 / manager API 是通往落库的引用（companion 是裁决
  /// 拼整行的正常写法，仍按 [ReaderPositionWriters.tableKind] 计，进度仓不计数）。
  RuleSite _tableSite(AstNode node, DartType type) =>
      storeFile && !_isCompanion(type)
      ? _kernel(node)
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
/// 标记）的成员，或子类里覆写它的同名成员。不按方法名认——进度仓新加的批量写口
/// （`commitAll`）也打同一个标记，不登记就向进度仓提交写不出来。私有的落库内核
/// （`_commit` / `_commitInTransaction`）同样带标记，进度仓文件里对它们的引用算
/// [ReaderPositionWriters.kernelKind]。
bool _isStoreCommit(Element? element) {
  if (element is! ExecutableElement) return false;
  final ExecutableElement base = element.baseElement;
  final String? name = base.name;
  final Element? owner = base.enclosingElement;
  if (name == null || owner is! InterfaceElement) return false;
  for (final InterfaceType t in <InterfaceType>[
    owner.thisType,
    ...owner.thisType.allSupertypes,
  ]) {
    final MethodElement? declared = t.element.getMethod(name);
    if (declared != null && _isProgressWriter(declared)) return true;
  }
  return false;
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
