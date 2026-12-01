import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/constant/value.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/nullability_suffix.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/dart/element/type_system.dart';
import 'package:analyzer/error/error.dart';

import '../ledger/raw_pref_access.dart';
import '../ratchet.dart';
import 'ops_gate_reads.dart';

/// 偏好原语读取面由声明处的标记闭合（架构重构 C5 的声明侧）。
///
/// 读取面的**唯一来源**是 `fushi_core` 的 `@rawPrefAccess` 标记
/// （`packages/fushi_core/lib/src/prefs/raw_pref_access.dart`），[isRawPrefAccess] 从它派生，
/// 规则里不写成员名单。`fushi_ops_gate_reads` 认读取面用的也是 [isRawPrefAccess]。
///
/// **不变式**：作用域内的函数 / 方法 / getter / 运算符 / 带初始化式的字段，若它让调用方
/// **按调用方能左右的键**读到偏好值，或把原语读到的**原样整份**交还调用方，它自己就是
/// 原语读取面，必须带标记（或覆写带标记的成员，或本就在门状态读取面上）；标记要打在契约
/// 最上层的声明上（覆写的超类型成员没带 → 红）。于是读取面对「经包装成员转手」闭合：
/// `String? readAny(String k) => prefs.getPref(k)` 红，带上标记后调用它的地方由
/// `fushi_ops_gate_reads` 照样认成偏好直读。
///
/// 全部按解析出的元素与静态类型判：
/// - 一处读 = 引用解析到 [isRawPrefAccess] 的元素（调用、tear-off、取值、`[]` 运算符）。
///   原语的键 = 它的键参数（第一个 `String` 型位置参数，没有就是全部 `String` 型命名
///   参数，[_keyParams]）在调用处的实参；取值型原语（整份快照）紧跟 `[k]` 时键 = `k`。
/// - 键参数的语义由标记声明（[_KeyKind]：`@rawPrefAccess` = 确切的键，
///   `@rawPrefPrefixAccess` = 键族前缀，见 [_KeyDomain]；`@rawPrefOpaqueAccess` = 实参
///   变形后才成为键，每次调用都不受限），规则不按成员名区分。
/// - **键语义沿包装推导、不由作者选**：带标记成员的标记必须等于它体内值流推导出的语义
///   （[_KeySemantics]，种类 `misdeclared`）——形参原样流进前缀原语的键 → 它自己就是前缀
///   原语，必须 `@rawPrefPrefixAccess`；只原样流进确切键原语 → 必须 `@rawPrefAccess`；
///   变形后（插值 / 拼接 / 取字段 / 经调用）才进键、流进 opaque 原语、或流进键却不是调用处
///   会判的键参数 → 必须 `@rawPrefOpaqueAccess`（或改签名让调用方给整个键）。分析器在
///   lint 里拿不到别的库的 AST，所以推导结果落在标记上、由声明处这项检查保证与值流相等；
///   调用处只看签名 + 标记，调用图上任意层包装都按推导出的语义判。最底层原语（体内直接
///   查表）没有可追的原语调用，语义就是它的标记。值流里来源认不出的局部（复合赋值
///   `k += …`、模式声明的变量、实参看不到的局部函数 / 闭包形参）按「未知 = 不安全」推成
///   opaque，与调用处判不受限同一口径。
/// - **键参数必填且非空**（同属 `misdeclared`）：带标记成员的键参数不能有默认值、不能可空，
///   否则省略实参 / 传 `null` 时实际读的键（默认值、体内补上的键）调用处看不到。
/// - 键是几个分支之一（条件 / `??` / switch 表达式）时按各分支的并集判，分支里的常量同样
///   过门状态键判据；选分支的条件不进键值。
/// - 带键的读：键**受限**——常量且不是门状态键（前缀型：非空、且没有门状态键以它开头）；
///   以非空常量前缀开头、且没有门状态键以它开头；枚举值上的构造字段（值域由枚举常量闭合，按常量值判）；经函数调用算出（视为该
///   函数定义的键族）；或只引用局部变量 / 局部函数形参 / 同库 getter，它们的每个来源也都
///   受限——就不算交出（局部函数 / 闭包的可选形参，省略时的来源是默认值）。键来自成员
///   自己的形参、`this` 的实例成员、门状态读取面 → 交出，必须带标记。键来自闭包形参：
///   直接调用的闭包按那次调用的实参追；交给别处调用（`.map(...)`、存进变量再调用、交给
///   别的对象）的闭包实参看不到，与别的认不出的来源一样按不受限算。局部来源的判定
///   （[_Sources]）两遍分析共用一份，「未知 = 不安全」只有一个口径。
/// - **带标记成员体内不由形参决定的读同样要受限**：它有键参数时调用处只按键实参判，体内
///   经别的原语、键是常量门状态键 / 整表 / 实例成员 / 认不出来源的局部的读调用处看不到，
///   按未标注成员的同一判据（形参交给上一条的推导）判出不受限就推成 opaque
///   （`misdeclared`）。只有经 `this` 把自己类上的整表句柄交给 `select` 的是最底层原语、
///   不在此列；经别的接收者直接查表（`db.select(db.preferences)`）照算。
/// - 不带键的读（整份快照 / 整表 / 命名参数传键）、tear-off、整表句柄交给结果为 drift
///   `Selectable` 的调用：读到的值的静态类型能被成员的声明类型接住（去掉
///   `Future` / `FutureOr` / `Stream` 后可赋值，或类型实参里含它）才算交出原样整份；
///   派生成别的类型（`ReaderSettings`、`List<RemoteVideoInfo>`）不算。
/// - 声明类型是 `void` / `Future<void>` / `FutureOr<void>` / `Stream<void>` 的成员不交出值。
/// - **函数字面量与局部函数各自也是交出面**：它的调用方是拿到它的一方（实参、字段、返回
///   值），与外层成员的声明类型、带不带标记都无关——`void` 成员、构造函数（含初始化
///   列表）、带标记成员体内的闭包照样按闭包自己的返回类型判（外层标记只约束外层的调用处，
///   经交出的闭包发生的读调用处数不到）；键的来源走外层声明体的同一张来源表，带标记成员的
///   形参按它的标记算（语义已由上面的推导与标记比对）。
///
/// **边界**（超出静态分析，按行为守）：原语的 tear-off 经实参存进别的对象再经那个对象调用
/// （闭包字面量会按上面判不受限，tear-off 只按声明类型判交出）、最底层原语（经 `this` 查
/// 自己类上整表的带标记成员）直接查表时按什么键查（SQL 构造式，`FushiDatabase` 的前缀
/// 查询由 `fushi/test/database/epub_book_metas_test.dart` 按行为守）、读到的值
/// 先拷进字段再由普通 getter 交出、派生成别的类型后仍按键可查、键函数把参数原样返回、
/// `dynamic` 接收者、`customSelect` 的原始 SQL——引用处都判不出。门的拒绝行为由
/// `fushi/test/ops/route_gate_replies_test.dart` 对 develop 基线逐路由守住。生成文件
/// （`*.g.dart`）不在分析范围内，drift 生成的整表 getter 由偏好表定义类上的标记按类型认。
class RawPrefAccessRule extends RatchetedRule {
  RawPrefAccessRule()
    : super(
        RawPrefAccessLedger.ledger,
        description:
            '按调用方给的键（或整表）读偏好并交还结果的成员必须带标记，'
            '标记的键语义与体内值流一致',
      );

  static const String ruleName = RawPrefAccessLedger.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    'Undeclared raw preference read surface ({0}): {1}',
    correctionMessage:
        'Annotate the member (package:fushi_core) with the marker its body '
        'derives: @rawPrefAccess when its key parameter is forwarded as one '
        'exact key, @rawPrefPrefixAccess when it is forwarded as a key-family '
        'prefix, @rawPrefOpaqueAccess when callers\' arguments only become '
        'the key after a transformation; so fushi_ops_gate_reads counts every '
        'caller. Or read a fixed key / a constant-prefixed key family instead.',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} {0} site(s) in this file but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/raw_pref_access.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get violationCode => code;

  @override
  LintCode get staleCode => stale;

  @override
  List<RuleSite> collect(CompilationUnit unit, RuleContext context) =>
      rawPrefAccessSites(unit, <CompilationUnit>[
        for (final RuleContextUnit u in context.allUnits) u.unit,
      ]);
}

/// 标记声明处：标记是这个库里 `RawPrefAccess` 类型的常量（按常量值的**类型**认，不按
/// 标记名）。
const String _markerLibrary =
    'package:fushi_core/src/prefs/raw_pref_access.dart';
const String _markerType = 'RawPrefAccess';

/// 标记上声明键参数语义的字段（`RawPrefKey` 枚举，见 [_KeyKind]）。
const String _keyField = 'key';

/// [element] 在偏好原语读取面上：自己带标记；或覆写 / 实现了某个超类型里带标记的同名成员；
/// 或是取值型成员、值的类型（含其超类型）带标记（drift 的整表句柄）。
bool isRawPrefAccess(Element element) =>
    _isRawPrefMember(element) || _isRawPrefHandle(element);

/// 自己带标记，或覆写 / 实现了超类型里带标记的同名成员。
bool _isRawPrefMember(Element element) => _memberMarker(element) != null;

/// 原语成员 [element] 的键参数语义：它（或它覆写的超类型成员）上的标记声明的那种；没有
/// 标记时按确切的键。
_KeyKind _keyKind(Element element) {
  final int? index = _memberMarker(element)
      ?.getField(_keyField)
      ?.getField('index')
      ?.toIntValue();
  return index == null || index < 0 || index >= _KeyKind.values.length
      ? _KeyKind.exact
      : _KeyKind.values[index];
}

/// 原语键参数的语义，与 `fushi_core` 的 `RawPrefKey` 按声明顺序一一对应。
enum _KeyKind {
  /// 一个确切的键（`@rawPrefAccess`）。
  exact,

  /// 一族键的前缀（`@rawPrefPrefixAccess`）。
  prefix,

  /// 实参变形后才成为键，调用处判不了（`@rawPrefOpaqueAccess`）：每次调用都不受限。
  opaque,
}

/// [element] 自己的标记，或它覆写 / 实现的超类型同名成员上的标记；都没有为 null。
DartObject? _memberMarker(Element element) {
  final DartObject? own = _markerOf(element);
  if (own != null) return own;
  final Element? owner = element.enclosingElement;
  final String? name = element.name;
  if (owner is InterfaceElement &&
      name != null &&
      element is! ConstructorElement) {
    for (final InterfaceType t in owner.allSupertypes) {
      final InterfaceElement s = t.element;
      for (final Element? m in <Element?>[
        s.getMethod(name),
        s.getGetter(name),
        s.getField(name),
      ]) {
        final DartObject? inherited = m == null ? null : _markerOf(m);
        if (inherited != null) return inherited;
      }
    }
  }
  return null;
}

/// 取值型成员，值的类型（含其超类型）带标记：整表读取句柄。
bool _isRawPrefHandle(Element element) {
  final DartType? valueType = switch (element) {
    GetterElement(:final DartType returnType) => returnType,
    PropertyInducingElement(:final DartType type) => type,
    _ => null,
  };
  if (valueType is InterfaceType) {
    final InterfaceElement type = valueType.element;
    if (_hasMarker(type)) return true;
    for (final InterfaceType s in type.allSupertypes) {
      if (_hasMarker(s.element)) return true;
    }
  }
  return false;
}

bool _marked(Element element) => _markerOf(element) != null;

/// [element]（取值器连同它的字段）上的标记常量。
DartObject? _markerOf(Element element) =>
    _ownMarker(element) ??
    (element is PropertyAccessorElement ? _ownMarker(element.variable) : null);

bool _hasMarker(Element element) => _ownMarker(element) != null;

DartObject? _ownMarker(Element element) {
  for (final ElementAnnotation a in element.metadata.annotations) {
    final DartObject? value = _markerValue(a);
    if (value != null) return value;
  }
  return null;
}

/// 注解 [a] 是标记时它的常量值：值的类型是标记库里的 [_markerType]。
DartObject? _markerValue(ElementAnnotation a) {
  final DartObject? value = a.computeConstantValue();
  final DartType? type = value?.type;
  if (type is InterfaceType &&
      type.element.name == _markerType &&
      type.element.library.uri.toString() == _markerLibrary) {
    return value;
  }
  return null;
}

/// [unit] 里没带标记、却按不受限的键读原语并交还结果的每一处读。[libraryUnits] 是同库的
/// 全部编译单元（主文件与 part），用来展开同库里 getter 的取值式。
List<RuleSite> rawPrefAccessSites(
  CompilationUnit unit, [
  List<CompilationUnit>? libraryUnits,
]) {
  final _Declarations visitor = _Declarations(
    gateStateKeysFor(unit.declaredFragment?.element),
    _valueExpressions(libraryUnits ?? <CompilationUnit>[unit]),
  );
  unit.accept(visitor);
  return visitor.sites;
}

/// 同库里取值式能直接看到的 getter / 字段：getter 元素 → 它交出的那个表达式（`=>` 体、
/// 只有一条 `return` 的块体、带初始化式的 final 字段）。
Map<Element, Expression> _valueExpressions(List<CompilationUnit> units) {
  final _ValueExpressions v = _ValueExpressions();
  for (final CompilationUnit u in units) {
    u.accept(v);
  }
  return v.values;
}

class _ValueExpressions extends RecursiveAstVisitor<void> {
  final Map<Element, Expression> values = <Element, Expression>{};

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    final ExecutableElement? element = node.declaredFragment?.element;
    if (!node.isGetter || element == null) return;
    final FunctionBody body = node.body;
    final Expression? value = switch (body) {
      ExpressionFunctionBody(:final Expression expression) => expression,
      BlockFunctionBody(:final Block block)
          when block.statements.length == 1 &&
              block.statements.single is ReturnStatement =>
        (block.statements.single as ReturnStatement).expression,
      _ => null,
    };
    if (value != null) values[element.baseElement] = value;
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {}

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    final Expression? initializer = node.initializer;
    final Element? element = node.declaredFragment?.element;
    if (initializer == null ||
        element is! PropertyInducingElement ||
        !element.isFinal) {
      return;
    }
    final GetterElement? getter = element.getter;
    if (getter != null) values[getter.baseElement] = initializer;
  }
}

/// 逐个声明（方法、顶层函数、带初始化式的字段 / 顶层变量）检查；声明里嵌套的函数与闭包
/// 算在外层声明里（它们的形参同样是外层交出的「调用方给的键」）。
class _Declarations extends RecursiveAstVisitor<void> {
  _Declarations(this.stateKeys, this.values);

  final Map<String, String> stateKeys;
  final Map<Element, Expression> values;
  final List<RuleSite> sites = <RuleSite>[];

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    final ExecutableElement? element = node.declaredFragment?.element;
    if (element != null) {
      _contract(element, node.metadata);
      _conform(element, node.parameters, node.body);
      _check(element, element.returnType, node.body, element.displayName);
    }
  }

  /// 带标记的成员：键参数必须是调用处一定写出的非空实参（[_KeySemantics._signature]），
  /// 标记声明的键语义必须与体内的实际值流一致（[_KeySemantics]）。
  void _conform(
    ExecutableElement element,
    FormalParameterList? parameters,
    AstNode body,
  ) {
    if (!_isRawPrefMember(element)) return;
    final (AstNode, String)? signature = _KeySemantics._signature(
      element,
      parameters,
      body,
    );
    if (signature != null) {
      sites.add(
        RuleSite(signature.$1, RawPrefAccessLedger.misdeclared, signature.$2),
      );
    }
    final _Sources sources = _collectSources(body);
    final _KeySemantics semantics = _KeySemantics(element, sources);
    body.accept(semantics);
    // 调用处只按键实参判它（有键参数）时，体内经别的原语、键不由形参决定的读（常量门状态
    // 键、整表、实例成员、认不出来源的局部）调用处永远看不到：按未标注成员的同一判据
    // （[_Reads]，形参留给上面的值流推导）找出来，有就推成 opaque。没有键参数的成员调用处
    // 本来就按整份交出判，不受这条约束；经 `this` 直接查自己类上整表句柄的是最底层原语，
    // 语义就是它的标记（[_Reads.bottomPrimitive]）。体内函数字面量另按各自的交出面判
    // （[_check] → [_literalSurfaces]）。
    final LibraryElement? library = element.library;
    if (semantics._checked.isNotEmpty && library != null) {
      final _Reads reads = _Reads(
        stateKeys,
        values,
        sources,
        element.returnType,
        library.typeSystem,
        declared: semantics.params,
        bottomPrimitive: true,
      );
      body.accept(reads);
      reads.unbounded.forEach(semantics._unbounded);
    }
    final (AstNode, String)? mismatch = semantics.mismatch();
    if (mismatch != null) {
      sites.add(
        RuleSite(mismatch.$1, RawPrefAccessLedger.misdeclared, mismatch.$2),
      );
    }
  }

  /// 标记打在实现上、它覆写 / 实现的超类型成员却没带：经接口类型调用时引用解析到的是
  /// 超类型那个成员，`fushi_ops_gate_reads` 认不出。原语读取面是契约的性质，标记要打在
  /// 最上层的声明上。
  void _contract(ExecutableElement element, NodeList<Annotation> metadata) {
    if (!_marked(element)) return;
    final Element? owner = element.enclosingElement;
    final String? name = element.name;
    if (owner is! InterfaceElement || name == null) return;
    for (final InterfaceType t in owner.allSupertypes) {
      for (final Element? m in <Element?>[
        t.element.getMethod(name),
        t.element.getGetter(name),
      ]) {
        if (m == null || _isRawPrefMember(m)) continue;
        final Annotation at =
            metadata.where((Annotation a) {
              final ElementAnnotation? e = a.elementAnnotation;
              return e != null && _markerValue(e) != null;
            }).firstOrNull ??
            metadata.first;
        sites.add(
          RuleSite(
            at,
            RawPrefAccessLedger.undeclared,
            '${element.displayName} is a raw preference read but the member it '
            'overrides in ${t.element.displayName} is not annotated: calls '
            'through that type would not be counted.',
          ),
        );
        return;
      }
    }
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    if (node.parent is! CompilationUnit) return;
    final ExecutableElement? element = node.declaredFragment?.element;
    if (element != null) {
      _conform(
        element,
        node.functionExpression.parameters,
        node.functionExpression.body,
      );
      _check(
        element,
        element.returnType,
        node.functionExpression.body,
        element.displayName,
      );
    }
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    final Expression? initializer = node.initializer;
    final AstNode? list = node.parent;
    final AstNode? holder = list?.parent;
    if (initializer == null ||
        (holder is! FieldDeclaration &&
            holder is! TopLevelVariableDeclaration)) {
      return;
    }
    final Element? element = node.declaredFragment?.element;
    if (element is VariableElement) {
      _check(element, element.type, initializer, element.displayName);
    }
  }

  /// 构造函数不把值交还调用方（读到的值拷进字段是规则文档写明的边界），只查它体内
  /// （含初始化列表、形参默认值）的函数字面量。
  @override
  void visitConstructorDeclaration(ConstructorDeclaration node) {
    final ConstructorElement? element = node.declaredFragment?.element;
    if (element != null) _check(element, null, node, element.displayName);
  }

  /// 声明 [member]（声明类型 [type]；null = 不交还值，如构造函数）体内交出的不受限读，
  /// 分两种交出面、同一套判据（[_Reads]）：
  /// - 成员自己按声明类型交还的值：只查未标注成员；带标记成员交还的值由调用处按键实参判，
  ///   标记与体内值流是否一致由 [_conform] 推导。
  /// - 体内每个函数字面量 / 局部函数（[_literalSurfaces]）：它的调用方是拿到它的那一方
  ///   （实参、字段、返回值），与外层成员声明成什么类型（含 `void`、构造函数）、**带不带
  ///   标记**都无关——外层的标记只约束外层自己的调用处，`fushi_ops_gate_reads` 数不到经
  ///   交出的闭包发生的读。所以带标记成员体内的字面量同样逐个判，外层形参作 `declared`
  ///   （它们流进键的语义已由 [_conform] 推导并与标记比对）。
  /// 偏好以外的门状态读取面（平台 / 模块门等）不归本规则管；偏好原语本身
  /// （[opsGateSurfaceKind] 对它回 `pref`）照查字面量。
  void _check(Element member, DartType? type, AstNode body, String name) {
    final bool marked = isRawPrefAccess(member);
    if (!marked && opsGateSurfaceKind(member) != null) return;
    final LibraryElement? library = member.library;
    if (library == null) return;
    final _Sources sources = _collectSources(body);
    if (!marked && type != null && !_isVoidLike(type)) {
      _report(
        _unboundedReads(body, sources, type, library.typeSystem),
        '$name hands its caller a raw preference read whose key the caller '
        'controls (or the whole table).',
      );
    }
    _report(
      _literalSurfaces(
        body,
        sources,
        marked && member is ExecutableElement
            ? <Element>{
                for (final FormalParameterElement p in member.formalParameters)
                  p.baseElement,
              }
            : const <Element>{},
        library.typeSystem,
      ),
      'a function literal in $name hands whoever receives it a raw preference '
      'read whose key the receiver controls (or the whole table).',
    );
  }

  /// [body] 里每个函数字面量 / 局部函数各自作为交出面，按它自己的返回类型判出的不受限读。
  /// 键来源走外层声明体的同一张来源表 [sources]；[declared] 是外层带标记成员的形参（未标注
  /// 成员为空：外层形参 = 调用方给的键）。
  List<AstNode> _literalSurfaces(
    AstNode body,
    _Sources sources,
    Set<Element> declared,
    TypeSystem types,
  ) {
    final _FunctionLiterals literals = _FunctionLiterals();
    body.accept(literals);
    return <AstNode>[
      for (final FunctionExpression f in literals.found)
        if (f.staticType case final FunctionType fn
            when !_isVoidLike(fn.returnType))
          ..._unboundedReads(
            f.body,
            sources,
            fn.returnType,
            types,
            declared: declared,
          ),
    ];
  }

  /// 同一处读只报一次（外层与字面量两种交出面可能判到同一处）。
  final Set<AstNode> _reported = <AstNode>{};

  void _report(List<AstNode> reads, String message) {
    for (final AstNode read in reads) {
      if (!_reported.add(read)) continue;
      sites.add(RuleSite(read, RawPrefAccessLedger.undeclared, message));
    }
  }

  List<AstNode> _unboundedReads(
    AstNode body,
    _Sources sources,
    DartType type,
    TypeSystem types, {
    Set<Element> declared = const <Element>{},
  }) {
    final _Reads reads = _Reads(
      stateKeys,
      values,
      sources,
      type,
      types,
      declared: declared,
    );
    body.accept(reads);
    return reads.unbounded;
  }
}

/// 声明体里的全部函数字面量（闭包）与局部函数（它们的 [FunctionExpression]）。
class _FunctionLiterals extends RecursiveAstVisitor<void> {
  final List<FunctionExpression> found = <FunctionExpression>[];

  @override
  void visitFunctionExpression(FunctionExpression node) {
    found.add(node);
    super.visitFunctionExpression(node);
  }
}

bool _isVoidLike(DartType type) {
  if (type is VoidType) return true;
  if (type is InterfaceType &&
      (type.isDartAsyncFuture ||
          type.isDartAsyncFutureOr ||
          type.isDartAsyncStream) &&
      type.typeArguments.length == 1) {
    return type.typeArguments.single is VoidType;
  }
  return false;
}

/// 调用处按哪些形参判键：原语 / 包装成员 [element] 的第一个 `String` 型位置参数；没有位置
/// 的就是全部 `String` 型命名参数（`runIfIntPrefUnchanged(stampKey: …)`）。按参数的
/// **类型**认，不看参数名；没有 `String` 型参数时为空（不带键）。带标记成员的实际值流必须
/// 落在这组形参里（[_KeySemantics]），所以调用处只看签名也不会漏判。
Set<Element> _keyParams(ExecutableElement element) {
  final List<FormalParameterElement> params = element.formalParameters;
  final FormalParameterElement? positional = params
      .where(
        (FormalParameterElement p) => p.isPositional && p.type.isDartCoreString,
      )
      .firstOrNull;
  return <Element>{
    if (positional != null)
      positional.baseElement
    else
      for (final FormalParameterElement p in params)
        if (p.isNamed && p.type.isDartCoreString) p.baseElement,
  };
}

/// 原语 [element] 的键参数（[_keyParams]）在 [call] 里的实参；原语不带键时为 null。
List<Expression>? _keyArgumentsOf(MethodInvocation call, Element element) {
  if (element is! ExecutableElement) return null;
  final Set<Element> keyParams = _keyParams(element);
  if (keyParams.isEmpty) return null;
  return <Expression>[
    for (final Argument a in call.argumentList.arguments)
      if (keyParams.contains(a.correspondingParameter?.baseElement))
        a.argumentExpression,
  ];
}

/// 表达式的值来自哪些「整值」子表达式：去掉括号 / `!` / `as`，条件表达式取两个分支、
/// `??` 取两侧、switch 表达式取各分支体（递归展开）。别的形状就是它自己（单元素）。
/// 条件、switch 的匹配对象、守卫只决定选哪一个，不进值。
List<Expression> _valueLeaves(Expression e) => switch (e) {
  ParenthesizedExpression(:final Expression expression) => _valueLeaves(
    expression,
  ),
  PostfixExpression(:final Expression operand, :final Token operator)
      when operator.type == TokenType.BANG =>
    _valueLeaves(operand),
  AsExpression(:final Expression expression) => _valueLeaves(expression),
  ConditionalExpression(
    :final Expression thenExpression,
    :final Expression elseExpression,
  ) =>
    <Expression>[
      ..._valueLeaves(thenExpression),
      ..._valueLeaves(elseExpression),
    ],
  BinaryExpression(
    :final Expression leftOperand,
    :final Token operator,
    :final Expression rightOperand,
  )
      when operator.type == TokenType.QUESTION_QUESTION =>
    <Expression>[..._valueLeaves(leftOperand), ..._valueLeaves(rightOperand)],
  SwitchExpression(:final NodeList<SwitchExpressionCase> cases) => <Expression>[
    for (final SwitchExpressionCase c in cases) ..._valueLeaves(c.expression),
  ],
  _ => <Expression>[e],
};

/// 带标记成员 [member] 的**实际键语义**：沿声明体的值流（局部变量、局部函数 / 闭包形参、
/// 分支）追它的形参流进了哪些原语调用的键实参、以什么形态。被调的原语按它自己的键语义
/// （[_keyParams] + 标记的 [_KeyKind]）算——包装链逐层由各自声明处的这项检查保证标记与
/// 值流一致，所以调用图上任意深的包装都能只看签名 + 标记判对。
///
/// 推导出的语义（[required]）：
/// - 有形参变形后才进键（插值 / 拼接 / 取字段 / 经调用），或流进 opaque 原语的任一实参，
///   或原样流进键却不是调用处会判的键参数（[_keyParams]）→ [_KeyKind.opaque]；
/// - 否则有形参原样流进前缀原语的键 → [_KeyKind.prefix]；
/// - 否则有形参原样流进确切键原语的键 → [_KeyKind.exact]；
/// - 没有形参流进任何原语键 → 不约束（最底层原语体内直接查表，语义就是它声明的那种；
///   不当键用的 `String` 形参被调用处当键判只会更严）。
///
/// 标记必须等于推导结果，否则报 `misdeclared`。
final class _KeySemantics extends RecursiveAstVisitor<void> {
  _KeySemantics(this.member, this._sources)
    : params = <Element>{
        for (final FormalParameterElement p in member.formalParameters)
          p.baseElement,
      },
      _checked = _keyParams(member);

  final ExecutableElement member;
  final Set<Element> params;
  final Set<Element> _checked;
  final _Sources _sources;

  /// 推导出的每种语义第一次出现的位置与原因。
  final Map<_KeyKind, (AstNode, String)> _evidence =
      <_KeyKind, (AstNode, String)>{};

  @override
  void visitMethodInvocation(MethodInvocation node) {
    super.visitMethodInvocation(node);
    final Element? element = node.methodName.element;
    if (element == null || !_isRawPrefMember(element)) return;
    final _KeyKind kind = _keyKind(element);
    if (kind == _KeyKind.opaque) {
      // 调用处判不了 opaque 原语读的键：形参流进它的任何实参都让本成员同样判不了。
      for (final Argument a in node.argumentList.arguments) {
        _trace(
          a.argumentExpression,
          kind,
          a.argumentExpression,
          verbatim: false,
        );
      }
      return;
    }
    final List<Expression>? keys = _keyArgumentsOf(node, element);
    if (keys == null) return;
    for (final Expression k in keys) {
      _trace(k, kind, k, verbatim: true);
    }
  }

  @override
  void visitIndexExpression(IndexExpression node) {
    super.visitIndexExpression(node);
    final Element? element = node.element;
    if (element != null && _isRawPrefMember(element)) {
      final _KeyKind kind = _keyKind(element);
      _trace(node.index, kind, node.index, verbatim: kind != _KeyKind.opaque);
      return;
    }
    // 取值型原语（整份快照）紧跟 `[k]`：k 是确切键。
    final Expression? target = node.target;
    final SimpleIdentifier? name = switch (target) {
      SimpleIdentifier() => target,
      PrefixedIdentifier(:final SimpleIdentifier identifier) => identifier,
      PropertyAccess(:final SimpleIdentifier propertyName) => propertyName,
      _ => null,
    };
    final Element? read = name?.element;
    if (read is PropertyAccessorElement && _isRawPrefMember(read)) {
      _trace(node.index, _KeyKind.exact, node.index, verbatim: true);
    }
  }

  /// 带标记成员 [member] 的键参数（[_keyParams]）必须是**必填且非空**的：调用处只按写出的
  /// 实参判键，可省略的键参数在省略时读的是默认值（`[String p = '']` 整表、
  /// `{String k = 'module_video_enabled'}` 门状态键），可空的键参数传 `null` 时体内补上的
  /// 键（`p ?? ''`）调用处同样看不到。违反时回 (位置, 说明)，否则 null。
  static (AstNode, String)? _signature(
    ExecutableElement member,
    FormalParameterList? parameters,
    AstNode body,
  ) {
    final Set<Element> keys = _keyParams(member);
    for (final FormalParameterElement p in member.formalParameters) {
      if (!keys.contains(p.baseElement)) continue;
      final bool optional = !p.isRequired;
      final bool nullable = p.type.nullabilitySuffix != NullabilitySuffix.none;
      if (!optional && !nullable) continue;
      final AstNode at =
          parameters?.parameters.where((FormalParameter f) {
            return f.declaredFragment?.element.baseElement == p.baseElement;
          }).firstOrNull ??
          parameters ??
          body;
      final String what = optional && nullable
          ? 'optional and nullable'
          : optional
          ? 'optional'
          : 'nullable';
      return (
        at,
        '${member.displayName} takes its key parameter `${p.displayName}` as '
            '$what, so a call that omits it (or passes null) reads a key call '
            'sites never see (its default, or what the body substitutes for '
            'null): make it a required, non-nullable String.',
      );
    }
    return null;
  }

  void _trace(
    Expression key,
    _KeyKind kind,
    AstNode at, {
    required bool verbatim,
    Set<(Element, bool)>? visited,
  }) {
    final Set<(Element, bool)> seen = visited ?? <(Element, bool)>{};
    for (final Expression leaf in _valueLeaves(key)) {
      final Element? element = leaf is SimpleIdentifier ? leaf.element : null;
      if (element != null && params.contains(element.baseElement)) {
        _param(element.baseElement, kind, at, verbatim: verbatim);
        continue;
      }
      if (element != null && _sources.isLocal(element)) {
        _follow(element, kind, at, verbatim: verbatim, visited: seen);
        continue;
      }
      // 变形后的键：里面引用到的形参（直接或经局部变量）都按变形算。
      leaf.accept(_Referenced(this, kind, at, seen));
    }
  }

  /// 局部来源 [local] 流进了键：逐个来源接着追。同一局部按「原样 / 变形」两种上下文各
  /// 追一次（`k = p; k = '${k}_x'` 里 k 先原样、再在变形式里出现，后者要把 p 算成变形）。
  /// 来源认不出（复合赋值 `k += …`、模式声明、tear-off 出去的局部函数 / 没被直接调用的
  /// 闭包的形参，或根本没有来源记录）按「未知 = 不安全」算：与 [_Reads] 判不受限同一口径。
  void _follow(
    Element local,
    _KeyKind kind,
    AstNode at, {
    required bool verbatim,
    required Set<(Element, bool)> visited,
  }) {
    if (!visited.add((local.baseElement, verbatim))) return;
    final List<Expression>? sources = _sources.of(local);
    if (sources == null) {
      _unknown(local, at);
      return;
    }
    for (final Expression from in sources) {
      _trace(from, kind, at, verbatim: verbatim, visited: visited);
    }
  }

  /// 流进键的局部 [local] 来源认不出：它可能来自本成员的任一形参，也可能经过了变形，
  /// 调用处判不了 → [_KeyKind.opaque]。成员没有形参时调用方左右不了它，不约束。
  void _unknown(Element local, AstNode at) {
    if (params.isEmpty) return;
    _evidence.putIfAbsent(
      _KeyKind.opaque,
      () => (
        at,
        'builds its key from `${local.displayName}`, whose value cannot be '
            'traced (compound assignment, pattern, or a function parameter '
            'whose arguments are not visible), so it may be a transformed '
            'parameter (callers cannot be checked against the key actually '
            'read)',
      ),
    );
  }

  /// 体内一处读 [read] 的键不由形参决定、却不受限（[_Reads] 判出）：调用处按键实参判不到
  /// 它 → [_KeyKind.opaque]。
  void _unbounded(AstNode read) {
    _evidence.putIfAbsent(
      _KeyKind.opaque,
      () => (
        read,
        'also reads through a key its parameters do not decide (a gate state '
            'key, the whole table, an instance member, or an untraceable '
            'local), so every call is unbounded whatever key the caller passes',
      ),
    );
  }

  /// 形参 [param] 以 [kind] 原语的键（[verbatim] = 原样作为整个键）流进了 [at]。
  void _param(
    Element param,
    _KeyKind kind,
    AstNode at, {
    required bool verbatim,
  }) {
    final String p = '`${param.displayName}`';
    final (_KeyKind, String) derived = !verbatim || kind == _KeyKind.opaque
        ? (
            _KeyKind.opaque,
            'turns its parameter $p into a different key before reading '
                '(callers cannot be checked against the key actually read)',
          )
        : !_checked.contains(param)
        ? (
            _KeyKind.opaque,
            'forwards $p as a key, but callers are only checked on its first '
                'positional String parameter (or all named String parameters '
                'when it has no positional one)',
          )
        : kind == _KeyKind.prefix
        ? (_KeyKind.prefix, 'forwards $p as a key-family prefix')
        : (_KeyKind.exact, 'forwards $p as one exact key');
    _evidence.putIfAbsent(derived.$1, () => (at, derived.$2));
  }

  /// 推导出的键语义；没有形参流进任何原语键时为 null（不约束）。
  _KeyKind? get required {
    for (final _KeyKind k in <_KeyKind>[
      _KeyKind.opaque,
      _KeyKind.prefix,
      _KeyKind.exact,
    ]) {
      if (_evidence.containsKey(k)) return k;
    }
    return null;
  }

  /// 标记与推导结果不一致时的 (位置, 说明)；一致为 null。
  (AstNode, String)? mismatch() {
    final _KeyKind? want = required;
    if (want == null || want == _keyKind(member)) return null;
    final (AstNode at, String why) = _evidence[want]!;
    final String marker = switch (want) {
      _KeyKind.exact => '@rawPrefAccess',
      _KeyKind.prefix => '@rawPrefPrefixAccess',
      _KeyKind.opaque =>
        '@rawPrefOpaqueAccess (or take the whole key as a checked parameter)',
    };
    return (
      at,
      '${member.displayName} $why, so its key semantics are '
          '${want.name}: annotate it with $marker.',
    );
  }
}

/// 变形键里引用到的 [_KeySemantics.member] 形参与局部来源。
class _Referenced extends RecursiveAstVisitor<void> {
  _Referenced(this.owner, this.kind, this.at, this.visited);

  final _KeySemantics owner;
  final _KeyKind kind;
  final AstNode at;
  final Set<(Element, bool)> visited;

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final Element? element = node.element;
    if (element == null) return;
    if (owner.params.contains(element.baseElement)) {
      owner._param(element.baseElement, kind, at, verbatim: false);
    } else if (owner._sources.isLocal(element)) {
      owner._follow(element, kind, at, verbatim: false, visited: visited);
    }
  }
}

/// 一个声明体里交还调用方的原语读。
class _Reads extends RecursiveAstVisitor<void> {
  _Reads(
    this.stateKeys,
    this.values,
    this._sources,
    this.memberType,
    this.types, {
    this.declared = const <Element>{},
    this.bottomPrimitive = false,
  });

  final Map<String, String> stateKeys;
  final Map<Element, Expression> values;

  /// 带标记成员自己的形参：它们流进键的语义由 [_KeySemantics] 推导、与标记比对，这里不当
  /// 不受限。未标注成员为空。
  final Set<Element> declared;

  /// 在判带标记成员自己（[_conform] 那遍）：它经 `this`（隐式或显式）把自己类上的整表
  /// 句柄交给 `select`，就是最底层原语——按什么键查写在 SQL 构造式里（`t.key.like(…)`），
  /// 静态判不了，语义就是它的标记（规则文档的边界，行为由数据库层的用例守），不算一处读。
  /// 经别的接收者直接查表（`db.select(db.preferences)`）、未标注成员与函数字面量里的直接
  /// 查表一律照算。
  final bool bottomPrimitive;

  /// 成员的声明类型（交出值的类型）。
  final DartType memberType;
  final TypeSystem types;
  final List<AstNode> unbounded = <AstNode>[];

  /// 声明体里局部来源的来源表；认不出的来源按不受限算（[_Sources.of]）。
  final _Sources _sources;

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final Element? element = node.element;
    if (element == null) return;
    if (_isRawPrefMember(element)) {
      if (_handsOut(node, element)) unbounded.add(node);
    } else if (_isRawPrefHandle(element) &&
        !(bottomPrimitive && _viaThis(node, element))) {
      final DartType? row = _selectedRow(node);
      if (row != null && _escapes(row)) unbounded.add(node);
    }
  }

  @override
  void visitIndexExpression(IndexExpression node) {
    super.visitIndexExpression(node);
    final Element? element = node.element;
    if (element == null || !_isRawPrefMember(element)) return;
    final _KeyKind kind = _keyKind(element);
    if (kind == _KeyKind.opaque ||
        _keyHandsOut(node.index, _KeyDomain(stateKeys, kind))) {
      unbounded.add(node);
    }
  }

  /// [node]（解析到原语 [element]）这次读是否把值交给了调用方。
  bool _handsOut(SimpleIdentifier node, Element element) {
    final AstNode? parent = node.parent;
    if (parent is MethodInvocation && identical(parent.methodName, node)) {
      final _KeyKind kind = _keyKind(element);
      // opaque：实参变形后才成为键，判不了实际读哪个键 → 每次调用都不受限。
      if (kind == _KeyKind.opaque) return true;
      final List<Expression>? keys = _keyArguments(parent, element);
      if (keys != null) {
        final _KeyDomain domain = _KeyDomain(stateKeys, kind);
        return keys.any((Expression k) => _keyHandsOut(k, domain));
      }
      final DartType? value = parent.staticType;
      return value == null || _escapes(value);
    }
    if (element is ExecutableElement && element is! PropertyAccessorElement) {
      final DartType? tearOff = node.staticType;
      return tearOff == null || _escapes(tearOff);
    }
    // 取值型原语：紧跟 `[k]` 时按键 k 判，否则按整份的类型判。
    AstNode value = node;
    final AstNode? up = node.parent;
    if ((up is PrefixedIdentifier && identical(up.identifier, node)) ||
        (up is PropertyAccess && identical(up.propertyName, node))) {
      value = up!;
    }
    final AstNode? indexed = value.parent;
    if (indexed is IndexExpression && identical(indexed.target, value)) {
      return _keyHandsOut(indexed.index, _KeyDomain(stateKeys, _KeyKind.exact));
    }
    final DartType? whole = node.staticType;
    return whole == null || _escapes(whole);
  }

  List<Expression>? _keyArguments(MethodInvocation call, Element element) =>
      _keyArgumentsOf(call, element);

  bool _keyHandsOut(Expression key, _KeyDomain domain) =>
      _unboundedKey(key, domain, <Element>{});

  /// 键 [key] 不受限：调用方能左右、读得到门状态键或整表、或来源认不出。
  bool _unboundedKey(Expression key, _KeyDomain domain, Set<Element> visited) {
    final String? constant = key.computeConstantValue()?.value?.toStringValue();
    if (constant != null) return domain.overlaps(constant);
    // 整体不是常量、但值是几个分支之一（条件 / `??` / switch 表达式）：键的取值集合就是
    // 各分支的并集，逐个分支判（分支里的常量同样过 [_KeyDomain.overlaps]）；选哪个分支的
    // 条件不进键值，不看。
    final List<Expression> leaves = _valueLeaves(key);
    if (leaves.length != 1 || !identical(leaves.single, key)) {
      return leaves.any(
        (Expression leaf) => _unboundedKey(leaf, domain, visited),
      );
    }
    final bool? partial = domain.partialOverlaps(
      _constantPrefix(key),
      _constantSuffix(key),
    );
    if (partial != null) return partial;
    final _KeySources sources = _KeySources(domain, values, _sources, declared);
    key.accept(sources);
    if (sources.caller) return true;
    for (final Element local in sources.deferred) {
      if (!visited.add(local.baseElement)) continue;
      final Expression? value = values[local.baseElement];
      // 局部来源与 [_KeySemantics] 走同一张来源表、同一个「认不出」判据（[_Sources.of]）。
      final List<Expression>? from = value != null
          ? <Expression>[value]
          : _sources.of(local);
      if (from == null) return true;
      if (from.any((Expression e) => _unboundedKey(e, domain, visited))) {
        return true;
      }
    }
    return false;
  }

  /// 读到的值（静态类型 [value]）能被成员的声明类型原样接住。
  bool _escapes(DartType value) {
    final DartType out = _unwrapAsync(memberType);
    if (out is DynamicType ||
        out.isDartCoreObject ||
        out is InvalidType ||
        out is TypeParameterType) {
      return true;
    }
    final DartType v = _unwrapAsync(value);
    return types.isAssignableTo(v, out) || _mentions(out, v);
  }

  bool _mentions(DartType outer, DartType inner) {
    if (outer is! InterfaceType) return false;
    for (final DartType arg in outer.typeArguments) {
      if (types.isAssignableTo(inner, arg) && !arg.isDartCoreObject) {
        if (arg is! DynamicType) return true;
      }
      if (_mentions(arg, inner)) return true;
    }
    return false;
  }
}

/// 原语键参数的取值语义（由原语标记的 [_KeyKind] 声明；opaque 在调用处直接判不受限）连同门状态键：判一个值代表的键
/// 集合与门状态键是否重叠。
///
/// - 确切的键：值本身就是那一个键。
/// - 键族前缀：值代表以它开头的全部键。空串 = 整表（与 `getAllPrefs` 等价，恒不受限）；
///   有门状态键以它开头（`'module_'`）= 读得到门状态。常量开头的非常量值（`'p_$x'`）代表
///   「以那段常量开头」的子族，按那段常量判；结尾的常量对前缀不构成约束（键族里的键后面
///   还能接任何东西）。
final class _KeyDomain {
  const _KeyDomain(this.stateKeys, _KeyKind kind)
    : prefix = kind == _KeyKind.prefix;

  final Map<String, String> stateKeys;
  final bool prefix;

  /// 常量值 [value] 代表的键（族）与门状态键重叠，或是整表。
  bool overlaps(String value) => prefix
      ? value.isEmpty || stateKeys.keys.any((String k) => k.startsWith(value))
      : stateKeys.containsKey(value);

  /// 非常量值以常量 [head] 开头、以常量 [tail] 结尾时，它代表的键（族）是否与门状态键
  /// 重叠；两头的常量不足以界定时为 null（交给数据流追来源）。
  bool? partialOverlaps(String head, String tail) {
    if (prefix) {
      if (head.isEmpty) return null;
      return stateKeys.keys.any((String k) => k.startsWith(head));
    }
    if (head.isEmpty && tail.isEmpty) return null;
    return stateKeys.keys.any(
      (String k) => k.startsWith(head) && k.endsWith(tail),
    );
  }
}

DartType _unwrapAsync(DartType type) {
  if (type is InterfaceType &&
      (type.isDartAsyncFuture ||
          type.isDartAsyncFutureOr ||
          type.isDartAsyncStream) &&
      type.typeArguments.length == 1) {
    return type.typeArguments.single;
  }
  return type;
}

/// 整表句柄 [node] 交给结果为 drift `Selectable` 的调用时，选出的行类型；否则 null。
DartType? _selectedRow(SimpleIdentifier node) {
  final InterfaceType? selectable = _feedsSelectable(node);
  if (selectable == null || selectable.typeArguments.isEmpty) return null;
  return selectable.typeArguments.first;
}

/// 整表句柄 [node] 直接作为实参交给一个结果类型是 drift `Selectable` 的调用（`select(t)` /
/// `selectOnly(t)`）：这才是读行。交给写入（`into` / `update` / `delete`）、改表结构
/// （`addColumn`）、变更通知（`TableUpdateQuery`）的不是读。按调用结果的**类型**认，不按
/// 方法名；`customSelect` 的原始 SQL 字符串认不出（边界）。
InterfaceType? _feedsSelectable(SimpleIdentifier node) {
  AstNode value = node;
  final AstNode? up = node.parent;
  if ((up is PrefixedIdentifier && identical(up.identifier, node)) ||
      (up is PropertyAccess && identical(up.propertyName, node))) {
    value = up!;
  }
  AstNode? list = value.parent;
  if (list is NamedArgument) list = list.parent;
  final AstNode? call = list is ArgumentList ? list.parent : null;
  final DartType? type = call is Expression ? call.staticType : null;
  if (type is! InterfaceType) return null;
  if (_isDriftSelectable(type)) return type;
  for (final InterfaceType s in type.element.allSupertypes) {
    if (_isDriftSelectable(s)) {
      return type.asInstanceOf(s.element) ?? s;
    }
  }
  return null;
}

bool _isDriftSelectable(InterfaceType t) =>
    t.element.name == 'Selectable' &&
    t.element.library.uri.toString().startsWith('package:drift/');

/// 键是枚举值上的实例字段（`kind.prefKey`，字段由枚举构造参数给）时，它在各枚举常量上的
/// 全部取值；不是这种形状、或有常量取不出字符串时为 null。值域由枚举类型闭合，按声明处
/// 的常量值判，不看写法。枚举上的计算型 getter 取不出值，不在此列（按不受限算）。
List<String>? _enumFieldValues(Expression key) {
  final (Expression? target, SimpleIdentifier? property) = switch (key) {
    PrefixedIdentifier(:final prefix, :final identifier) => (
      prefix,
      identifier,
    ),
    PropertyAccess(:final target, :final propertyName) => (
      target,
      propertyName,
    ),
    _ => (null, null),
  };
  final DartType? type = target?.staticType;
  final Element? element = property?.element;
  if (type is! InterfaceType ||
      type.element is! EnumElement ||
      element is! GetterElement) {
    return null;
  }
  final PropertyInducingElement field = element.variable;
  if (field is! FieldElement || !element.isOriginVariable || field.isStatic) {
    return null;
  }
  final String? name = field.name;
  if (name == null) return null;
  final List<String> values = <String>[];
  for (final FieldElement constant in (type.element as EnumElement).constants) {
    final String? v = constant
        .computeConstantValue()
        ?.getField(name)
        ?.toStringValue();
    if (v == null) return null;
    values.add(v);
  }
  return values;
}

/// 字符串表达式结尾那段能静态算出的常量（插值的后几段、`+` 的右侧）。
String _constantSuffix(Expression key) {
  if (key is ParenthesizedExpression) return _constantSuffix(key.expression);
  if (key is StringInterpolation) {
    final List<String> parts = <String>[];
    for (final InterpolationElement e in key.elements.reversed) {
      if (e is InterpolationString) {
        parts.add(e.value);
        continue;
      }
      if (e is InterpolationExpression) {
        final String? v = e.expression
            .computeConstantValue()
            ?.value
            ?.toStringValue();
        if (v == null) break;
        parts.add(v);
      }
    }
    return parts.reversed.join();
  }
  if (key is BinaryExpression && key.operator.type == TokenType.PLUS) {
    final String? right = key.rightOperand
        .computeConstantValue()
        ?.value
        ?.toStringValue();
    return right ?? _constantSuffix(key.rightOperand);
  }
  return '';
}

/// 字符串表达式开头那段能静态算出的常量（插值的前几段、`+` 的左侧）。
String _constantPrefix(Expression key) {
  if (key is ParenthesizedExpression) return _constantPrefix(key.expression);
  if (key is StringInterpolation) {
    final StringBuffer out = StringBuffer();
    for (final InterpolationElement e in key.elements) {
      if (e is InterpolationString) {
        out.write(e.value);
        continue;
      }
      if (e is InterpolationExpression) {
        final String? v = e.expression
            .computeConstantValue()
            ?.value
            ?.toStringValue();
        if (v == null) break;
        out.write(v);
      }
    }
    return out.toString();
  }
  if (key is BinaryExpression && key.operator.type == TokenType.PLUS) {
    final String? left = key.leftOperand
        .computeConstantValue()
        ?.value
        ?.toStringValue();
    return left ?? _constantPrefix(key.leftOperand);
  }
  return '';
}

/// 键表达式引用到的来源：成员形参（[declared] 里的除外）、`this` 的实例成员、门状态读取面
/// → 调用方能左右（[caller]）；局部来源（[_Sources.isLocal]：局部变量、局部函数 / 闭包的
/// 形参）与同库里取值式看得到的 getter 留给调用方追来源（[deferred]，认不出的来源按不受限
/// 算）；枚举值上的字段按各枚举常量的取值判；经函数调用算出的键视为那个函数定义的键族。
class _KeySources extends RecursiveAstVisitor<void> {
  _KeySources(this.domain, this.values, this.sources, this.declared);

  final _KeyDomain domain;
  final Map<Element, Expression> values;
  final _Sources sources;
  final Set<Element> declared;
  bool caller = false;
  final Set<Element> deferred = <Element>{};

  @override
  void visitThisExpression(ThisExpression node) => caller = true;

  @override
  void visitSuperExpression(SuperExpression node) => caller = true;

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    if (!_property(node, node.identifier)) super.visitPrefixedIdentifier(node);
  }

  @override
  void visitPropertyAccess(PropertyAccess node) {
    if (!_property(node, node.propertyName)) super.visitPropertyAccess(node);
  }

  /// `x.p`：p 是门状态读取面、枚举字段或同库里取值式看得到的 getter 时按 p 判、不再看
  /// 接收者 x，回 true。
  bool _property(Expression node, SimpleIdentifier property) {
    final Element? element = property.element;
    if (element == null) return false;
    if (opsGateSurfaceKind(element) != null) {
      caller = true;
      return true;
    }
    final List<String>? enumValues = _enumFieldValues(node);
    if (enumValues != null) {
      if (enumValues.any(domain.overlaps)) caller = true;
      return true;
    }
    if (values.containsKey(element.baseElement)) {
      deferred.add(element);
      return true;
    }
    return false;
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final Element? element = node.element;
    if (element == null) return;
    if (sources.isLocal(element)) {
      deferred.add(element);
    } else if (element is FormalParameterElement) {
      if (!declared.contains(element.baseElement)) caller = true;
    } else if (opsGateSurfaceKind(element) != null) {
      caller = true;
    } else if (values.containsKey(element.baseElement)) {
      deferred.add(element);
    } else if (_implicitThisMember(node, element)) {
      caller = true;
    }
  }

  @override
  void visitFunctionExpression(FunctionExpression node) => caller = true;

  /// 键经函数 / 方法调用算出：视为那个函数定义的键族，不进实参追数据流（边界见规则
  /// 文档）。调用的是门状态读取面（`moduleKeyOf(m)` 之类）时仍不受限。
  @override
  void visitMethodInvocation(MethodInvocation node) {
    final Element? element = node.methodName.element;
    if (element != null && opsGateSurfaceKind(element) != null) {
      caller = true;
    }
  }

  @override
  void visitFunctionExpressionInvocation(FunctionExpressionInvocation node) {}

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {}
}

/// [node] 经 `this` 引用实例成员：隐式（[_implicitThisMember]）或显式 `this.x`。
bool _viaThis(SimpleIdentifier node, Element element) {
  final AstNode? parent = node.parent;
  return _implicitThisMember(node, element) ||
      (parent is PropertyAccess &&
          identical(parent.propertyName, node) &&
          parent.target is ThisExpression);
}

/// [node] 是不带显式接收者引用的实例成员（隐式 `this`）。
bool _implicitThisMember(SimpleIdentifier node, Element element) {
  final Element? owner = element is PropertyAccessorElement
      ? element.variable.enclosingElement
      : element.enclosingElement;
  if (owner is! InstanceElement) return false;
  final bool isStatic = switch (element) {
    ExecutableElement(:final bool isStatic) => isStatic,
    FieldElement(:final bool isStatic) => isStatic,
    _ => true,
  };
  if (isStatic) return false;
  final AstNode? parent = node.parent;
  final bool hasTarget = switch (parent) {
    MethodInvocation(:final SimpleIdentifier methodName, :final target)
        when identical(methodName, node) =>
      target != null,
    PropertyAccess(:final SimpleIdentifier propertyName)
        when identical(propertyName, node) =>
      true,
    PrefixedIdentifier(:final SimpleIdentifier identifier)
        when identical(identifier, node) =>
      true,
    _ => false,
  };
  return !hasTarget;
}

/// 声明体里的来源表：局部变量 / 局部函数形参 / 闭包形参 → 来源；以及体内全部闭包（匿名
/// 函数）。两遍分析（[_KeySemantics] 推导键语义、[_Reads] 判不受限）的局部来源判定**只走
/// 这里**（[isLocal] + [of]），「来源认不出 = 不安全」的口径因此只有一份。
final class _Sources {
  _Sources(this.byElement, this.closures);

  /// null 来源 = 认不出（没被直接调用的闭包 / tear-off 出去的局部函数的形参、复合赋值、
  /// 模式声明）。
  final Map<Element, List<Expression?>> byElement;
  final Set<Element> closures;

  /// [element] 是局部来源：局部变量、局部函数形参、体内闭包的形参——值来自声明体里看得到
  /// 的来源。
  bool isLocal(Element element) =>
      element is LocalVariableElement ||
      (element is FormalParameterElement &&
          (element.enclosingElement is LocalFunctionElement ||
              closures.contains(element.enclosingElement?.baseElement)));

  /// 局部来源 [local] 的全部来源表达式；有任一来源认不出、或根本没有来源记录时为 null
  /// （按不安全处理：键语义推成 opaque、读判不受限）。闭包交给别处调用（`.map(...)`、存进
  /// 变量再调用）时形参的实参看不到，就落在这里。
  List<Expression>? of(Element local) {
    final List<Expression?>? from = byElement[local.baseElement];
    if (from == null || from.contains(null)) return null;
    return <Expression>[for (final Expression? e in from) e!];
  }
}

_Sources _collectSources(AstNode body) {
  final _SourceCollector c = _SourceCollector();
  body.accept(c);
  return _Sources(c.sources, c.closures);
}

class _SourceCollector extends RecursiveAstVisitor<void> {
  final Map<Element, List<Expression?>> sources =
      <Element, List<Expression?>>{};
  final Set<Element> closures = <Element>{};

  /// 闭包（匿名函数）：直接调用（`((String k) => …)(p)`）时形参的来源是这次调用的实参，
  /// 按位置 / 名字对上；交给别处调用（`.map((k) => …)`、存进变量）时实参看不到 → null。
  @override
  void visitFunctionExpression(FunctionExpression node) {
    super.visitFunctionExpression(node);
    if (node.parent is FunctionDeclaration) return;
    final Element? element = node.declaredFragment?.element;
    if (element != null) closures.add(element.baseElement);
    final List<FormalParameter> params =
        node.parameters?.parameters ?? const <FormalParameter>[];
    AstNode child = node;
    AstNode? up = node.parent;
    while (up is ParenthesizedExpression) {
      child = up;
      up = up.parent;
    }
    if (up is FunctionExpressionInvocation && identical(up.function, child)) {
      final List<FormalParameter> positional = <FormalParameter>[
        for (final FormalParameter p in params)
          if (p.isPositional) p,
      ];
      int index = 0;
      for (final Argument a in up.argumentList.arguments) {
        final FormalParameter? target = a is NamedArgument
            ? params
                  .where(
                    (FormalParameter p) =>
                        p.isNamed && p.name?.lexeme == a.name.lexeme,
                  )
                  .firstOrNull
            : (index < positional.length ? positional[index++] : null);
        _add(target?.declaredFragment?.element, a.argumentExpression);
      }
    } else {
      for (final FormalParameter p in params) {
        _add(p.declaredFragment?.element, null);
      }
    }
  }

  /// 局部函数 / 闭包的可选形参：调用处省略时值是默认值（来源），没有默认值时是 null
  /// （没有来源，但来源已知）。
  @override
  void visitFormalParameterList(FormalParameterList node) {
    super.visitFormalParameterList(node);
    final AstNode? owner = node.parent;
    if (owner is! FunctionExpression) return;
    for (final FormalParameter p in node.parameters) {
      if (!p.isOptional) continue;
      final Element? element = p.declaredFragment?.element;
      if (element == null) continue;
      final Expression? fallback = p.defaultClause?.value;
      if (fallback != null) {
        _add(element, fallback);
      } else {
        sources[element.baseElement] ??= <Expression?>[];
      }
    }
  }

  void _add(Element? element, Expression? source) {
    if (element == null) return;
    (sources[element.baseElement] ??= <Expression?>[]).add(source);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    super.visitMethodInvocation(node);
    if (node.methodName.element is! LocalFunctionElement) return;
    for (final Argument a in node.argumentList.arguments) {
      _add(a.correspondingParameter, a.argumentExpression);
    }
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final Element? element = node.element;
    if (element is! LocalFunctionElement) return;
    final AstNode? parent = node.parent;
    if (parent is MethodInvocation && identical(parent.methodName, node)) {
      return;
    }
    if (parent is FunctionDeclaration) return;
    // tear-off：形参的来源认不出。
    for (final FormalParameterElement p in element.formalParameters) {
      _add(p, null);
    }
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    super.visitVariableDeclaration(node);
    final Element? element = node.declaredFragment?.element;
    if (element is LocalVariableElement && node.initializer != null) {
      _add(element, node.initializer);
    }
  }

  @override
  void visitForEachPartsWithDeclaration(ForEachPartsWithDeclaration node) {
    super.visitForEachPartsWithDeclaration(node);
    _add(node.loopVariable.declaredFragment?.element, node.iterable);
  }

  @override
  void visitForEachPartsWithIdentifier(ForEachPartsWithIdentifier node) {
    super.visitForEachPartsWithIdentifier(node);
    _add(node.identifier.element, node.iterable);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    super.visitAssignmentExpression(node);
    final Expression left = node.leftHandSide;
    if (left is SimpleIdentifier) {
      final Element? element = node.writeElement;
      if (element is LocalVariableElement) {
        _add(
          element,
          node.operator.type == TokenType.EQ ? node.rightHandSide : null,
        );
      }
    }
  }

  @override
  void visitDeclaredVariablePattern(DeclaredVariablePattern node) {
    super.visitDeclaredVariablePattern(node);
    _add(node.declaredFragment?.element, null);
  }
}
