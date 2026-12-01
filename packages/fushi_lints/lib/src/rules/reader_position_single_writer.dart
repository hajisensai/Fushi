import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';

import '../code_visitor.dart';
import '../ledger/reader_position_single_writer.dart';
import '../ratchet.dart';

/// 阅读位置只有一个所有者、`reader_positions` 只有一个写口（架构重构 G1）。
///
/// 被守住的那类问题：阅读器里又多出一处写位置的地方——又一个镜像字段、又一条直接写库
/// 的旁路（「退出再进回章首」一族 BUG-210/418/587/2207/2399/2652/2744/3431 都是这么来
/// 的）。以前的文本守卫只认 `.save(bookUid:` 这一种调用形状，换成
/// `appModel.database.upsertReaderPosition(...)` 就漏过去了。
///
/// 判据全部按**解析出的元素与静态类型**认，不按写法：
/// - [ReaderPositionWriters.writeKind]：引用（调用、tear-off、级联、前缀导入、子类继承来的
///   同一成员）解析到 `reader_positions` 的写入 API——fushi_audio 的
///   `ReaderPositionRepository`（及其子类）的 `save` / `delete`，fushi_core 数据库的
///   `upsertReaderPosition` / `upsertReaderPositionIfUnchanged` / `deleteReaderPosition`。
/// - [ReaderPositionWriters.tableKind]：静态类型是这张表的 drift 表对象
///   （`$ReaderPositionsTable`）或 companion（`ReaderPositionsCompanion`）的新建或引用。
///   drift 的 `into` / `update` / `delete` / `batch` 都要拿表对象或 companion，所以「绕开
///   写入 API 直接写表」一定命中这一条，不用枚举 drift 的方法名。
/// - [ReaderPositionWriters.ownerKind]：新建 `ReadingPositionMachine` /
///   `ReadingPositionDriver`（只认这两个类本身，fushi_engine / fushi app 里的定义）。
/// - [ReaderPositionWriters.mirrorKind]：非 final 的字段 / 顶层变量，声明类型（含可空、
///   泛型实参、record 字段）里有位置机的值类型或落库模型 `ReaderPosition`。
///
/// 放行只在账本：小说阅读器的写口 `_persistPosition` 所在文件额度 1、页面的位置所有者
/// 额度 1；别处一处都没有。额度按文件计，同一文件里多出第二处就整文件报。
///
/// **边界**：账本按文件计数，额度那一处具体在哪个方法里由
/// `fushi/test/reader/reading_position_single_owner_guard_test.dart` 钉（写口在
/// `_persistPosition`、它只被位置驱动器调用）。用 `int` / `double` 存的位置镜像（例如
/// 一个叫 `_lastProgress` 的 double）静态类型上与别的数无从区分，lint 管不到；位置只经
/// 位置机流动由三种 view mode 的行为测（`reading_position_view_modes_test.dart`）兜底，
/// 旧镜像字段名由同一份守卫列名禁止。`customStatement` 手写 SQL 写这张表也看不见
/// （作用域里没有这种写法；备份恢复在作用域外）。
class ReaderPositionSingleWriter extends RatchetedRule {
  ReaderPositionSingleWriter()
    : super(
        ReaderPositionWriters.ledger,
        description: '阅读位置只有一个所有者，reader_positions 只有一个写口',
      );

  static const String ruleName = ReaderPositionWriters.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    "Don't add another reading-position {0}: {1}",
    correctionMessage:
        'Feed position changes to the reader\'s ReadingPositionDriver '
        '(_dispatchPosition); reader_positions is written only by its '
        'writePosition host callback.',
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
    final _Collector collector = _Collector(
      countOwners: !ReaderPositionWriters.ledger.isUncounted(
        path,
        ReaderPositionWriters.ownerKind,
      ),
    );
    unit.accept(collector);
    return collector.sites;
  }
}

const Set<String> _repositoryWrites = <String>{'save', 'delete'};
const Set<String> _databaseWrites = <String>{
  'upsertReaderPosition',
  'upsertReaderPositionIfUnchanged',
  'deleteReaderPosition',
};
const Set<String> _tableTypes = <String>{
  r'$ReaderPositionsTable',
  'ReaderPositionsCompanion',
};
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
  _Collector({required this.countOwners});

  final bool countOwners;
  final List<RuleSite> sites = <RuleSite>[];

  @override
  void visitComment(Comment node) {}

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (!node.inDeclarationContext()) {
      if (_isWriteApi(node.element)) {
        sites.add(
          RuleSite(
            node,
            ReaderPositionWriters.writeKind,
            'reader_positions has a single writer per reader; send the '
            'position to the position machine instead.',
          ),
        );
      } else if (_isTableType(node.staticType)) {
        sites.add(
          RuleSite(
            node,
            ReaderPositionWriters.tableKind,
            'pages reach reader_positions only through ReaderPositionRepository.',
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
      sites.add(
        RuleSite(
          node.constructorName,
          ReaderPositionWriters.tableKind,
          'pages reach reader_positions only through ReaderPositionRepository.',
        ),
      );
    } else if (countOwners && _isOwnerType(type)) {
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
    if (list.isFinal || list.isConst) return;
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

/// [element] 解析到 `reader_positions` 的写入 API。
bool _isWriteApi(Element? element) {
  if (element is! ExecutableElement) return false;
  final String? name = element.name;
  if (name == null) return false;
  final Element? owner = element.enclosingElement;
  if (_repositoryWrites.contains(name) && owner is InterfaceElement) {
    bool isRepository(InterfaceType t) =>
        t.element.name == 'ReaderPositionRepository' &&
        _inPackage(t.element, 'fushi_audio');
    if (isRepository(owner.thisType) ||
        owner.thisType.allSupertypes.any(isRepository)) {
      return true;
    }
  }
  return _databaseWrites.contains(name) && _inPackage(element, 'fushi_core');
}

bool _isTableType(DartType? type) =>
    type is InterfaceType &&
    _tableTypes.contains(type.element.name) &&
    _inPackage(type.element, 'fushi_core');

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
