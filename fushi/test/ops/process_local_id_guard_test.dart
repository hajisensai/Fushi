// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*

// 整仓源码解析进语法树，单个 tester 就占数 GB：按重型套件切批（dist_plan.dart
// kDistMemHeavyTag，BUG-5993）。
@Tags(<String>['mem-heavy'])
library;

import 'dart:io';

import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:test/test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/declaration_name.dart';
import '../helpers/product_source_roots.dart';
import '../helpers/source_corpus.dart';
import 'process_local_id_guard_registry.dart';

/// 进程内对象对外发的 id 只有一个来源。
///
/// 任务、搜索结果、候选、待确认项、回执这些只活在进程内存里的对象，id 会被进程
/// 之外的人记下来（存档的 AI 对话、CLI 用户、MCP 客户端）。各处自己数出来的 id
/// （`'r${++_next}'`、`_next = _next + 1`、`'r${_byId.length + 1}'`……）在 app
/// 重启后会把旧 id 发给另一个对象——这类 bug 已经在任务登记表、结果暂存、待确认项、
/// 词典任务上各出过一轮。
///
/// 三层，互相补位（哪一层都不替代另一层）：
///
/// 1. **类型收口**（[_definitionProblems]）：`ProcessLocalId` 是 final class、构造
///    器库私有，全仓唯一的构造点在 `ProcessLocalTable` 的登记口里（没有单独的发号
///    函数）；表只有这一个写入口。库外由语言保证（final class 出了库不能继承 / 实现 /
///    混入，私有构造器出了库叫不到）。库内语言不管——Dart 的私有按库算，同库的子类
///    （`super._`）、`implements`、别名（`typedef`）、扩展都拿得到私有成员——所以守的
///    是「定义库就是登记的这几个声明」：[_declarationSet] 把定义文件按结构切成顶层
///    声明与各类型的成员，整份清单必须与 [_definitionDeclarations] 逐条相同（新增任何
///    类 / mixin / 扩展 / extension type / typedef / 函数 / 顶层变量 / 成员 / import，
///    或给现有类型加 extends / implements / with，都要改这份登记）。清单内的声明再
///    逐个守函数体：私有构造器只被叫一次（含 tear-off、静态工厂），`_byId` 的每一处
///    引用都是认得的读 / 删 / 唯一的那次写（`putIfAbsent` / `addAll` / `update` /
///    起别名都算开第二个口）。
/// 2. **发号动作**（按语法树认，[_counterHits] / [_flowHits] / [_lengthIdHits]）：
///    - 操作层：私有计数器的自增 / 自加（`++_x`、`_x++`、`_x += 1`、`_x = _x + 1`），
///      以及任何自增的值被拿去用；
///    - 整个扫描面：私有计数器的值流进身份（拼进字符串、赋给名叫 `id` / `…Id` 的
///      变量 / 参数 / 回包键），和「字母前缀 + 集合长度」形状的字符串
///      （`'r${_results.length}'`）。
/// 3. **承载形态**（问来源，[_shapeHits]）：操作层的每个 id 字段（不管什么类型，自己
///    包一层 `extension type` 也算）、每张按字符串 / 整数键存东西的表（类成员、顶层、
///    组路由的函数与方法里被闭包捕获的局部变量、含 `Map<String, Object?>` 的空表）；
///    扫描面其余文件里每张按字符串 / 整数键存对象的成员表。
///
/// 命中的要么换成 `ProcessLocalId` / `ProcessLocalTable`，要么在
/// `process_local_id_guard_registry.dart` 里逐个登记「它不是进程内发的对外 id」的
/// 来源；登记是棘轮，不再命中的条目会红。
///
/// **扫描面按可达性定**，不看文件里有没有提到这些类型：操作层（app
/// `lib/src/ops`、服务端 `lib/src/admin`）的文件，加上它们沿 `import` / `export` /
/// `part` **传递**可达的全部仓内文件（`lib/` 与 `packages/*/lib/`，[_surface]）。
/// 登记表搬出操作层、改回字符串 id、不再提到这些类型，或者发号的代码拆进操作层只
/// 间接依赖的文件（例：AI wire adapter 里的 `call_${calls.length}`，操作层经 AI 会话
/// 才用到它），都还在面内。
///
/// 只认操作层**直接** import 的旧扫描面漏的就是最后一种：代码往下拆一层就看不见。
/// 传递闭包实测几乎覆盖全仓（操作层经 `AppModel` 能走到绝大多数文件），这是如实的
/// 可达性，不是放大——id 经任何一跳出进程都算。面外只剩没有任何操作层文件能 import
/// 到的文件（[_surface] 的单测钉着），以及 `dart:` / 第三方包。
///
/// 语法树判不了的部分：操作层里 id 只放在局部变量、对象存进 `List` 且字段不叫
/// `id` / `…Id`、号又不是靠自增 / 自加 / 集合长度算出来的写法。
const List<String> _opsRoots = <String>[
  'lib/src/ops/',
  '../packages/fushi_server/lib/src/admin/',
];

/// 商店受限能力的实现经登记槽（`RestrictedSlot`）接到操作层，两边没有 import 边
/// （`docs/agent/ios-store-split.md`）；装配目录另作扫描面的起点，否则那些实现会从面里
/// 消失。它们不是操作层本身，不套操作层专用的判据。
const String _restrictedInstallRoot = 'lib/src/restricted/full/';

const String _definingFile =
    '../packages/fushi_cli/lib/src/process_local_id.dart';

const String _syntheticSnippet = '__processLocalIdGuardSnippet__';

// ── AST 原语 ─────────────────────────────────────────────────────────────

class _NodeCollector<T extends AstNode> extends GeneralizingAstVisitor<void> {
  final List<T> found = <T>[];

  @override
  void visitNode(AstNode node) {
    if (node is T) found.add(node);
    super.visitNode(node);
  }
}

List<T> _nodesOf<T extends AstNode>(AstNode scope) {
  final _NodeCollector<T> collector = _NodeCollector<T>();
  scope.accept(collector);
  return collector.found;
}

/// 解析 Dart 源码；整文件无错解析时直接返回，单测里传进来的裸语句 / 裸表达式 /
/// 未闭合块头按需包进合成函数体再解析。
CompilationUnit _parseUnit(String source) {
  final ParseStringResult direct = parseString(
    content: source,
    throwIfDiagnostics: false,
  );
  if (direct.errors.isEmpty) return direct.unit;
  for (final String wrapped in <String>[
    'void $_syntheticSnippet() {\n$source\n}',
    'void $_syntheticSnippet() {\n$source;\n}',
    'void $_syntheticSnippet() {\n$source\n}\n}',
  ]) {
    final ParseStringResult attempt = parseString(
      content: wrapped,
      throwIfDiagnostics: false,
    );
    if (attempt.errors.isEmpty) return attempt.unit;
  }
  return direct.unit;
}

String _normalizeCode(String code) =>
    code.replaceAll(RegExp(r'\s+'), '').replaceAll(RegExp(r',(?=[)\]}])'), '');

bool _sameCode(String a, String b) => _normalizeCode(a) == _normalizeCode(b);

int _lineOf(CompilationUnit unit, AstNode node) =>
    unit.lineInfo.getLocation(node.offset).lineNumber;

String? _typeNameOf(AstNode node) => switch (node) {
  ClassDeclaration() => node.namePart.typeName.lexeme,
  MixinDeclaration() => node.name.lexeme,
  EnumDeclaration() => node.namePart.typeName.lexeme,
  ExtensionTypeDeclaration() => node.namePart.typeName.lexeme,
  ExtensionDeclaration() => node.name?.lexeme,
  _ => null,
};

List<ClassMember> _membersOfType(AstNode type) => switch (type) {
  ClassDeclaration() => type.body.members,
  MixinDeclaration() => type.body.members,
  EnumDeclaration() => type.body.members,
  ExtensionDeclaration() => type.body.members,
  ExtensionTypeDeclaration() => type.body.members,
  _ => const <ClassMember>[],
};

// ── 源码与扫描面 ─────────────────────────────────────────────────────────

/// 全部被扫的源码：路径（相对 `fushi/`）→ 内容。
Map<String, String> _loadSources() {
  final Map<String, String> sources = <String, String>{};
  expect(
    Directory('lib/src/ops').existsSync(),
    isTrue,
    reason: '守卫要在 fushi/ 下跑',
  );
  for (final SourceFile src in productDartSources()) {
    sources[src.path] = src.text;
  }
  return sources;
}

String _normalize(String path) {
  final List<String> out = <String>[];
  for (final String part in path.split('/')) {
    if (part == '.' || part.isEmpty) continue;
    if (part == '..' && out.isNotEmpty && out.last != '..') {
      out.removeLast();
    } else {
      out.add(part);
    }
  }
  return out.join('/');
}

String? _resolve(String from, String uri) {
  if (uri.startsWith('dart:')) return null;
  if (uri.startsWith('package:')) {
    final int slash = uri.indexOf('/');
    if (slash < 0) return null;
    final String package = uri.substring('package:'.length, slash);
    final String rest = uri.substring(slash + 1);
    return package == 'fushi' ? 'lib/$rest' : '../packages/$package/lib/$rest';
  }
  final int dir = from.lastIndexOf('/');
  return _normalize('${from.substring(0, dir + 1)}$uri');
}

bool _isOpsLayer(String path) => _opsRoots.any(path.startsWith);

final Map<String, (String, List<String>)> _directiveCache =
    <String, (String, List<String>)>{};

/// [source] 里 import / export / part 指令的 URI（不保留 AST，省内存）。
List<String> _directiveUris(String path, String source) {
  final (String, List<String>)? cached = _directiveCache[path];
  if (cached != null && identical(cached.$1, source)) return cached.$2;
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final List<String> uris = <String>[
    for (final Directive d in unit.directives)
      if (d is ImportDirective || d is ExportDirective || d is PartDirective)
        if ((d as UriBasedDirective).uri.stringValue case final String uri) uri,
  ];
  _directiveCache[path] = (source, uris);
  return uris;
}

/// 扫描面：操作层文件与受限能力的装配文件，加上沿 import / export / part 传递可达的全部仓内文件
/// （[sources] 只含 `lib/` 与 `packages/*/lib/`，`dart:` 与第三方包解析不到、不进面）。
Set<String> _surface(Map<String, String> sources) {
  final Set<String> surface = <String>{};
  final List<String> pending = <String>[];
  for (final String path in sources.keys.where(
    (String p) => _isOpsLayer(p) || p.startsWith(_restrictedInstallRoot),
  )) {
    if (surface.add(path)) pending.add(path);
  }
  while (pending.isNotEmpty) {
    final String path = pending.removeLast();
    for (final String uri in _directiveUris(path, sources[path]!)) {
      final String? target = _resolve(path, uri);
      if (target != null &&
          sources.containsKey(target) &&
          surface.add(target)) {
        pending.add(target);
      }
    }
  }
  return surface;
}

// ── 命中 ─────────────────────────────────────────────────────────────────

/// [counter] 是操作层的「自增 / 自加」本身（[_counterHits]），[counterFlow] 是计数器的
/// 值流进身份（[_flowHits]）。两种分开认：只为防过期回调登记过的自增，不顺带放过同一
/// 个声明里后来新加的「拿它拼 id」。
enum _Kind { idField, table, counter, counterFlow, lengthId }

class _Hit {
  const _Hit(
    this.file,
    this.line,
    this.name,
    this.kind,
    this.rule,
    this.text, {
    this.site,
    this.slot,
  });

  final String file;
  final int line;
  final String name;
  final _Kind kind;
  final String rule;
  final String text;

  /// 计数器命中所在的声明（[_declarationOf]）：计数器按「声明 + 计数器名」登记，同一个
  /// 计数器在别的声明里再被拿去拼串 / 当 id 是新的一处，不被已有登记顺带放行。
  final String? site;

  /// 计数器命中的规则与序号（[_counterSlot]）：`counter`、`value`、`self-add`、
  /// `interpolated`、`id`，同一个声明里同一个计数器按同一规则第 n 处记 `<规则> #n`。
  /// 键里带它，登记就是「这一处、这一种用法」，不是「这个声明里这个计数器的一切用法」。
  final String? slot;

  String get key => site == null ? '$file#$name' : '$file#$site:$name($slot)';

  /// 键里 `#` 之后的部分（登记名）。序号本身也写成 `#n`，所以按文件路径长度切，不按
  /// 最后一个 `#` 切。
  String get entry => key.substring(file.length + 1);

  @override
  String toString() => '$file:$line [$rule] $entry  ← $text';
}

Map<String, String> _registry(_Kind kind) => switch (kind) {
  _Kind.idField => processLocalIdGuardIdSources,
  _Kind.table => processLocalIdGuardTableKeys,
  _Kind.counter || _Kind.counterFlow => processLocalIdGuardCounters,
  _Kind.lengthId => processLocalIdGuardLengthIds,
};

// ── 2. 发号动作 ──────────────────────────────────────────────────────────

/// 自增 / 赋值左值的末段标识符名（`a.b._c` → `_c`；下标访问等返回 null）。
String? _targetIdentifier(Expression expr) => switch (expr) {
  SimpleIdentifier() => expr.name,
  PrefixedIdentifier() => expr.identifier.name,
  PropertyAccess() => expr.propertyName.name,
  ParenthesizedExpression() => _targetIdentifier(expr.expression),
  _ => null,
};

/// 自增表达式 [expr] 的值未被使用（单独语句、for 更新子句、或作为语句的三目分支）。
bool _isVoidIncrement(Expression expr) {
  Expression cur = expr;
  while (cur.parent is ParenthesizedExpression) {
    cur = cur.parent! as ParenthesizedExpression;
  }
  final AstNode? parent = cur.parent;
  if (parent is ExpressionStatement) return true;
  if (parent is ForParts &&
      parent.updaters.any((Expression u) => identical(u, cur))) {
    return true;
  }
  if (parent is ConditionalExpression &&
      (identical(parent.thenExpression, cur) ||
          identical(parent.elseExpression, cur)) &&
      parent.parent is ExpressionStatement) {
    return true;
  }
  return false;
}

/// 赋值节点 [node] 是否是私有标识符的自加（`_x = _x + …` 或 `_x = … + _x`）。
String? _selfAddIdentifier(AssignmentExpression node) {
  if (node.operator.lexeme != '=') return null;
  final String? name = _targetIdentifier(node.leftHandSide);
  if (name == null || !name.startsWith('_')) return null;
  final Expression rhs = node.rightHandSide.unParenthesized;
  if (rhs is! BinaryExpression || rhs.operator.lexeme != '+') return null;
  final String lhsCode = node.leftHandSide.toSource();
  if (_sameCode(rhs.leftOperand.toSource(), lhsCode) ||
      _sameCode(rhs.rightOperand.toSource(), lhsCode)) {
    return name;
  }
  return null;
}

/// [unit] 里一处自增 / 自加命中的结构化描述。
typedef _IncrementSite = ({
  AstNode node,
  String name,
  String rule,
  String tag,
  bool inForHeader,
});

List<_IncrementSite> _incrementSitesIn(CompilationUnit unit) {
  final List<_IncrementSite> out = <_IncrementSite>[];
  for (final Expression expr in _nodesOf<Expression>(unit)) {
    switch (expr) {
      case PrefixExpression() when expr.operator.lexeme == '++':
        final String? name = _targetIdentifier(expr.operand);
        if (name == null) continue;
        final bool inFor = expr.thisOrAncestorOfType<ForParts>() != null;
        if (name.startsWith('_')) {
          out.add((
            node: expr,
            name: name,
            rule: 'private counter',
            tag: 'counter',
            inForHeader: inFor,
          ));
        } else if (!_isVoidIncrement(expr)) {
          out.add((
            node: expr,
            name: name,
            rule: 'increment used as a value',
            tag: 'value',
            inForHeader: inFor,
          ));
        }
      case PostfixExpression() when expr.operator.lexeme == '++':
        final String? name = _targetIdentifier(expr.operand);
        if (name == null) continue;
        final bool inFor = expr.thisOrAncestorOfType<ForParts>() != null;
        if (name.startsWith('_')) {
          out.add((
            node: expr,
            name: name,
            rule: 'private counter',
            tag: 'counter',
            inForHeader: inFor,
          ));
        } else if (!_isVoidIncrement(expr)) {
          out.add((
            node: expr,
            name: name,
            rule: 'increment used as a value',
            tag: 'value',
            inForHeader: inFor,
          ));
        }
      case AssignmentExpression() when expr.operator.lexeme == '+=':
        final Expression rhs = expr.rightHandSide.unParenthesized;
        if (rhs is! IntegerLiteral || rhs.value != 1) continue;
        final String? name = _targetIdentifier(expr.leftHandSide);
        if (name == null || !name.startsWith('_')) continue;
        out.add((
          node: expr,
          name: name,
          rule: 'private counter',
          tag: 'counter',
          inForHeader: expr.thisOrAncestorOfType<ForParts>() != null,
        ));
      case AssignmentExpression() when expr.operator.lexeme == '=':
        final String? name = _selfAddIdentifier(expr);
        if (name == null) continue;
        out.add((
          node: expr,
          name: name,
          rule: 'private counter (self-add)',
          tag: 'self-add',
          inForHeader: expr.thisOrAncestorOfType<ForParts>() != null,
        ));
      default:
        break;
    }
  }
  return out;
}

/// 操作层：私有计数器的自增 / 自加（不管值用没用），和任何自增的值被拿去用。
List<_Hit> _counterHits(String file, String source, {CompilationUnit? unit}) {
  if (!source.contains('++') &&
      !source.contains('+=') &&
      !source.contains('+')) {
    return const <_Hit>[];
  }
  final CompilationUnit parsed = unit ?? _parseUnit(source);
  final List<_Hit> hits = <_Hit>[];
  final Map<String, int> ordinals = <String, int>{};
  for (final _IncrementSite inc in _incrementSitesIn(parsed)) {
    final String site = _declarationOf(inc.node);
    hits.add(
      _Hit(
        file,
        _lineOf(parsed, inc.node),
        inc.name,
        _Kind.counter,
        inc.rule,
        inc.node.toSource(),
        site: site,
        slot: _counterSlot(ordinals, site, inc.name, inc.tag),
      ),
    );
  }
  return hits;
}

bool _isDartIdName(String name) =>
    name == 'id' || (name.length >= 3 && name.endsWith('Id'));

bool _isMapIdKey(String key) =>
    key == 'id' ||
    (key.length >= 3 && key.endsWith('Id')) ||
    (key.length >= 4 && key.endsWith('_id'));

Set<String> _referencedCounters(AstNode scope, Set<String> counters) {
  final Set<String> found = <String>{};
  for (final SimpleIdentifier id in _nodesOf<SimpleIdentifier>(scope)) {
    if (id.thisOrAncestorOfType<Comment>() != null) continue;
    if (counters.contains(id.name)) found.add(id.name);
  }
  return found;
}

/// 扫描面：私有计数器（本文件里被自增 / 自加过的私有标识符）的值流进身份——拼进
/// 字符串，或赋给名叫 `id` / `…Id` 的变量 / 具名参数 / 回包键。
List<_Hit> _flowHits(String file, String source, {CompilationUnit? unit}) {
  if (!source.contains('++') &&
      !source.contains('+=') &&
      !source.contains('+')) {
    return const <_Hit>[];
  }
  final CompilationUnit parsed = unit ?? _parseUnit(source);
  final Set<String> counters = <String>{
    for (final _IncrementSite inc in _incrementSitesIn(parsed))
      if (!inc.inForHeader && inc.name.startsWith('_')) inc.name,
  };
  if (counters.isEmpty) return const <_Hit>[];

  // 先收每行的插值与 id 赋值用途；同一行同一个计数器同时触发时插值优先，与旧判据一致。
  final List<({int line, String name, String site, bool isText, String text})>
  events = <({int line, String name, String site, bool isText, String text})>[];
  final Set<(int, String)> textSeen = <(int, String)>{};
  final Set<(int, String)> idSeen = <(int, String)>{};

  for (final StringInterpolation interp in _nodesOf<StringInterpolation>(
    parsed,
  )) {
    final Set<String> used = <String>{};
    for (final InterpolationElement elem in interp.elements) {
      if (elem is InterpolationExpression) {
        used.addAll(_referencedCounters(elem.expression, counters));
      }
    }
    if (used.isEmpty) continue;
    final int line = _lineOf(parsed, interp);
    final String site = _declarationOf(interp);
    final String text = interp.toSource();
    for (final String name in used) {
      if (textSeen.add((line, name))) {
        events.add((
          line: line,
          name: name,
          site: site,
          isText: true,
          text: text,
        ));
      }
    }
  }

  void noteIntoId(AstNode anchor, AstNode valueScope) {
    final Set<String> used = _referencedCounters(valueScope, counters);
    if (used.isEmpty) return;
    final int line = _lineOf(parsed, anchor);
    final String site = _declarationOf(anchor);
    final String text = anchor.toSource();
    for (final String name in used) {
      if (textSeen.contains((line, name))) continue;
      if (idSeen.add((line, name))) {
        events.add((
          line: line,
          name: name,
          site: site,
          isText: false,
          text: text,
        ));
      }
    }
  }

  for (final AstNode node in _nodesOf<AstNode>(parsed)) {
    switch (node) {
      case VariableDeclaration(:final Expression? initializer)
          when initializer != null && _isDartIdName(node.name.lexeme):
        noteIntoId(node, initializer);
      case AssignmentExpression() when node.operator.lexeme == '=':
        final String? target = _targetIdentifier(node.leftHandSide);
        if (target != null && _isDartIdName(target)) {
          noteIntoId(node, node.rightHandSide);
        }
      case NamedArgument() when _isDartIdName(node.name.lexeme):
        noteIntoId(node, node.argumentExpression);
      case MapLiteralEntry():
        final Expression key = node.key;
        if (key is SimpleStringLiteral && _isMapIdKey(key.value)) {
          noteIntoId(node, node.value);
        }
      default:
        break;
    }
  }

  events.sort((
    ({int line, String name, String site, bool isText, String text}) a,
    ({int line, String name, String site, bool isText, String text}) b,
  ) {
    final int byLine = a.line.compareTo(b.line);
    if (byLine != 0) return byLine;
    return a.name.compareTo(b.name);
  });

  final List<_Hit> hits = <_Hit>[];
  final Map<String, int> ordinals = <String, int>{};
  for (final ({int line, String name, String site, bool isText, String text}) e
      in events) {
    hits.add(
      _Hit(
        file,
        e.line,
        e.name,
        _Kind.counterFlow,
        e.isText
            ? 'counter interpolated into a string'
            : 'counter used as an id',
        e.text,
        site: e.site,
        slot: _counterSlot(
          ordinals,
          e.site,
          e.name,
          e.isText ? 'interpolated' : 'id',
        ),
      ),
    );
  }
  return hits;
}

/// 计数器命中的 [_Hit.slot]：规则 [tag]，同一个声明 [site] 里同一个计数器 [name] 按
/// 同一规则第 n（≥2）处记 `<规则> #n`（[ordinals] 是本文件里已数过的处数）。
String _counterSlot(
  Map<String, int> ordinals,
  String site,
  String name,
  String tag,
) {
  final String at = '$site:$name($tag)';
  final int ordinal = ordinals[at] = (ordinals[at] ?? 0) + 1;
  return ordinal == 1 ? tag : '$tag #$ordinal';
}

bool _isIdPrefixText(String prefix) {
  if (prefix.isEmpty) return false;
  final int first = prefix.codeUnitAt(0);
  final bool startsLetter =
      (first >= 0x41 && first <= 0x5A) || (first >= 0x61 && first <= 0x7A);
  if (!startsLetter) return false;
  for (int i = 1; i < prefix.length; i++) {
    final int c = prefix.codeUnitAt(i);
    final bool ok =
        (c >= 0x41 && c <= 0x5A) ||
        (c >= 0x61 && c <= 0x7A) ||
        (c >= 0x30 && c <= 0x39) ||
        c == 0x5F ||
        c == 0x2D;
    if (!ok) return false;
  }
  return true;
}

const Set<String> _comparisonOperators = <String>{
  '<',
  '<=',
  '>',
  '>=',
  '==',
  '!=',
};

bool _isLengthIdInterpolation(StringInterpolation interp) {
  if (interp.isMultiline) return false;
  if (interp.elements.length != 3) return false;
  final InterpolationElement first = interp.elements[0];
  final InterpolationElement middle = interp.elements[1];
  final InterpolationElement last = interp.elements[2];
  if (first is! InterpolationString ||
      middle is! InterpolationExpression ||
      last is! InterpolationString) {
    return false;
  }
  if (last.value.isNotEmpty || !_isIdPrefixText(first.value)) return false;
  for (final Expression expr in _nodesOf<Expression>(middle.expression)) {
    final bool isLength =
        (expr is PrefixedIdentifier && expr.identifier.name == 'length') ||
        (expr is PropertyAccess && expr.propertyName.name == 'length');
    if (!isLength) continue;
    final AstNode? parent = expr.parent;
    if (parent is BinaryExpression &&
        _comparisonOperators.contains(parent.operator.lexeme)) {
      continue;
    }
    return true;
  }
  return false;
}

/// 扫描面：「字母前缀 + 集合长度」形状的字符串——按表长 / 下标发号。
/// 长度拿去**比较**的（`'x-${s.length > 8 ? s.substring(0, 8) : s}'`，按长度
/// 截断）不是拿长度当号，不算。
List<_Hit> _lengthIdHits(String file, String source, {CompilationUnit? unit}) {
  if (!source.contains('.length')) return const <_Hit>[];
  final CompilationUnit parsed = unit ?? _parseUnit(source);
  final List<_Hit> hits = <_Hit>[];
  final Map<String, int> perDeclaration = <String, int>{};
  for (final StringInterpolation interp in _nodesOf<StringInterpolation>(
    parsed,
  )) {
    if (!_isLengthIdInterpolation(interp)) continue;
    // 登记键按结构认：所在声明 + 它里面第几处按长度发号，不按字面量原文、也不带
    // 被量长度的集合名——前缀改名、`+ 1` 换成 `1 +`、换行重排、集合变量改名都不让
    // 登记过期；挪进别的声明、同一个声明里再多一处才算新的一处。
    final String declaration = _declarationOf(interp);
    final int ordinal = perDeclaration[declaration] =
        (perDeclaration[declaration] ?? 0) + 1;
    hits.add(
      _Hit(
        file,
        _lineOf(parsed, interp),
        ordinal == 1
            ? '$declaration(length id)'
            : '$declaration(length id #$ordinal)',
        _Kind.lengthId,
        'id-shaped string built from a collection length',
        interp.toSource(),
      ),
    );
  }
  return hits;
}

/// [node] 所在的声明：类型里的成员记 `类型名.成员名`，顶层的只有名字。
String _declarationOf(AstNode node) {
  ClassMember? enclosingMember;
  VariableDeclaration? enclosingVar;
  for (AstNode? p = node; p != null; p = p.parent) {
    if (enclosingVar == null && p is VariableDeclaration) {
      enclosingVar = p;
    }
    if (enclosingMember == null && p is ClassMember) {
      enclosingMember = p;
    }
    final String? owner = _typeNameOf(p);
    if (owner != null) {
      final ClassMember? m = enclosingMember;
      if (m == null) return owner;
      return switch (m) {
        MethodDeclaration() =>
          '$owner.${m.isOperator ? 'operator${m.name.lexeme}' : m.name.lexeme}',
        ConstructorDeclaration() =>
          m.name == null ? '$owner.$owner' : '$owner.$owner.${m.name!.lexeme}',
        FieldDeclaration() =>
          '$owner.${enclosingVar?.name.lexeme ?? m.fields.variables.first.name.lexeme}',
        PrimaryConstructorBody() => '$owner.$owner',
      };
    }
    if (p is FunctionDeclaration && p.parent is CompilationUnit) {
      final String name = p.name.lexeme;
      return name == _syntheticSnippet ? '(anonymous)' : name;
    }
    if (p is TopLevelVariableDeclaration) {
      return enclosingVar?.name.lexeme ??
          p.variables.variables.first.name.lexeme;
    }
  }
  return '(anonymous)';
}

// ── 3. 承载形态 ──────────────────────────────────────────────────────────

const Set<String> _mapTypeNames = <String>{
  'Map',
  'LinkedHashMap',
  'HashMap',
  'SplayTreeMap',
};

const Set<String> _freshMapNames = <String>{
  'Map',
  'HashMap',
  'TreeMap',
  'LinkedMap',
  'LinkedHashMap',
  'LinkedTreeMap',
  'SplayMap',
  'SplayHashMap',
  'SplayTreeMap',
};

const Set<String> _plainLeafTypes = <String>{
  'String',
  'int',
  'num',
  'double',
  'bool',
  'Object',
  'dynamic',
  'DateTime',
  'Duration',
  'Uri',
  'Uint8List',
  'void',
  'Null',
  'Timer',
};

const Set<String> _plainGenericAnyArgTypes = <String>{
  'Future',
  'Completer',
  'StreamSubscription',
};

const Set<String> _plainMapValueTypes = <String>{
  'String',
  'int',
  'num',
  'double',
  'bool',
  'Object',
  'dynamic',
};

const Set<String> _expandoIdValueTypes = <String>{
  'String',
  'int',
  'num',
  'Object',
  'dynamic',
};

bool _isBuilderReturnType(TypeAnnotation? type) {
  if (type is! NamedType) return false;
  final String name = type.name.lexeme;
  if (name == 'CtlRoute' || name == 'FushiOp' || name == 'OpDescription') {
    return true;
  }
  if (name == 'Future' || name == 'List' || name == 'Iterable') {
    final List<TypeAnnotation>? args = type.typeArguments?.arguments;
    if (args != null && args.length == 1) {
      return _isBuilderReturnType(args.single);
    }
  }
  return false;
}

bool _isIdFieldName(String name) =>
    name == 'id' || name == '_id' || (name.length >= 3 && name.endsWith('Id'));

bool _containsProcessLocalId(TypeAnnotation? type) {
  if (type == null) return false;
  for (final NamedType t in _nodesOf<NamedType>(type)) {
    if (t.thisOrAncestorOfType<Comment>() != null) continue;
    if (t.name.lexeme == 'ProcessLocalId') return true;
  }
  return false;
}

bool _isKeyType(TypeAnnotation type) {
  if (type is! NamedType) return false;
  final String name = type.name.lexeme;
  if (name == 'String' ||
      name == 'int' ||
      name == 'num' ||
      name == 'Object' ||
      name == 'dynamic') {
    if (type.question != null && name != 'Object') return false;
    return true;
  }
  return type.question == null && name.length >= 3 && name.endsWith('Id');
}

/// 值不是对象的表（计数、标志、文本、按键串行 / 去重的在途操作）：扫描面里操作层
/// 之外的文件不问这些——它们存的不是会被发 id 的任务 / 结果对象。
bool _isPlainValueType(TypeAnnotation type) {
  if (type is! NamedType) return false;
  final String name = type.name.lexeme;
  if (_plainLeafTypes.contains(name) && type.typeArguments == null) {
    return true;
  }
  if (_plainGenericAnyArgTypes.contains(name)) return true;
  final List<TypeAnnotation>? args = type.typeArguments?.arguments;
  if (args == null) return false;
  if ((name == 'List' || name == 'Set' || name == 'Iterable') &&
      args.length == 1) {
    return _isPlainValueType(args.single);
  }
  if (name == 'Map' && args.length == 2) {
    final TypeAnnotation val = args[1];
    return _isPlainValueType(args[0]) &&
        val is NamedType &&
        val.typeArguments == null &&
        _plainMapValueTypes.contains(val.name.lexeme);
  }
  return false;
}

bool _isConstInit(Expression? init) {
  if (init is SetOrMapLiteral && init.constKeyword != null) return true;
  if (init is InstanceCreationExpression && init.keyword?.lexeme == 'const') {
    return true;
  }
  return false;
}

bool _isEmptyMapLiteral(Expression? init) =>
    init is SetOrMapLiteral && init.elements.isEmpty;

/// 就地建一张空表：`= <K, V>{};` / `= {};` / `= HashMap<K, V>();`。
bool _isFreshMap(Expression? init) {
  if (_isEmptyMapLiteral(init)) return true;
  if (init is MethodInvocation &&
      isBareCall(init) &&
      init.argumentList.arguments.isEmpty &&
      _freshMapNames.contains(init.methodName.name)) {
    return true;
  }
  if (init is InstanceCreationExpression &&
      init.argumentList.arguments.isEmpty &&
      _freshMapNames.contains(constructedNameOf(init).type)) {
    return true;
  }
  return false;
}

/// 从变量声明类型或无类型初始化式里抽出「表的值类型 + 是否 Expando」。
(TypeAnnotation, bool)? _extractTableShape(
  TypeAnnotation? declaredType,
  Expression? initializer,
) {
  if (declaredType is NamedType) {
    final String name = declaredType.name.lexeme;
    final List<TypeAnnotation>? args = declaredType.typeArguments?.arguments;
    if (_mapTypeNames.contains(name) &&
        args != null &&
        args.length == 2 &&
        _isKeyType(args[0])) {
      return (args[1], false);
    }
    if (name == 'Expando' && args != null && args.length == 1) {
      return (args.single, true);
    }
    return null;
  }
  if (declaredType != null || initializer == null) return null;
  if (initializer is SetOrMapLiteral) {
    final List<TypeAnnotation>? args = initializer.typeArguments?.arguments;
    if (args != null && args.length == 2 && _isKeyType(args[0])) {
      return (args[1], false);
    }
  } else if (initializer is MethodInvocation && isBareCall(initializer)) {
    final String name = initializer.methodName.name;
    final List<TypeAnnotation>? args = initializer.typeArguments?.arguments;
    if (_mapTypeNames.contains(name) &&
        args != null &&
        args.length == 2 &&
        _isKeyType(args[0])) {
      return (args[1], false);
    }
    if (name == 'Expando' && args != null && args.length == 1) {
      return (args.single, true);
    }
  } else if (initializer is InstanceCreationExpression) {
    final NamedType type = initializer.constructorName.type;
    final String name = type.name.lexeme;
    final List<TypeAnnotation>? args = type.typeArguments?.arguments;
    if (_mapTypeNames.contains(name) &&
        args != null &&
        args.length == 2 &&
        _isKeyType(args[0])) {
      return (args[1], false);
    }
    if (name == 'Expando' && args != null && args.length == 1) {
      return (args.single, true);
    }
  }
  return null;
}

/// 扫一个文件的 id 字段与表（按语法树认顶层声明、类型成员与组路由函数 / 方法里的第一层
/// 局部变量）。[opsLayer] = 操作层文件：问全部 id 字段、全部表（含组路由的函数 /
/// 方法里的局部表）；否则只问成员 / 顶层的、值是对象的表。
List<_Hit> _shapeHits(
  String file,
  String source, {
  required bool opsLayer,
  CompilationUnit? unit,
}) {
  final CompilationUnit parsed = unit ?? _parseUnit(source);
  final List<_Hit> hits = <_Hit>[];

  void checkVariables(
    VariableDeclarationList list,
    AstNode declNode, {
    required String? scopePrefix,
    required bool isMember,
  }) {
    if (list.isConst) return;
    for (final VariableDeclaration v in list.variables) {
      final String varName = v.name.lexeme;
      final String fullName = scopePrefix == null
          ? varName
          : '$scopePrefix.$varName';
      if (opsLayer &&
          isMember &&
          _isIdFieldName(varName) &&
          !_containsProcessLocalId(list.type)) {
        hits.add(
          _Hit(
            file,
            _lineOf(parsed, v),
            fullName,
            _Kind.idField,
            'id field',
            declNode.toSource(),
          ),
        );
      }
      if (!opsLayer && !isMember) continue;
      final (TypeAnnotation, bool)? table = _extractTableShape(
        list.type,
        v.initializer,
      );
      if (table == null) continue;
      final TypeAnnotation valueType = table.$1;
      final bool isExpando = table.$2;
      // Expando 没有键：只有「给对象配一个字符串 / 整数」的那种才是在发 id。
      if (isExpando) {
        if (valueType is! NamedType ||
            valueType.typeArguments != null ||
            !_expandoIdValueTypes.contains(valueType.name.lexeme)) {
          continue;
        }
      }
      // 不可变的静态目录：初始化式是 const。
      if (_isConstInit(v.initializer)) continue;
      final bool isDynamicOrNullableObject =
          valueType is NamedType &&
          valueType.typeArguments == null &&
          ((valueType.name.lexeme == 'Object' && valueType.question != null) ||
              valueType.name.lexeme == 'dynamic');
      if (isDynamicOrNullableObject) {
        // JSON 载荷不是按 id 存对象的表；操作层里初始化成空表的那种是（往里攒东西）。
        if (!opsLayer || !_isEmptyMapLiteral(v.initializer)) continue;
      } else if (!opsLayer) {
        if (_isPlainValueType(valueType)) continue;
        // 公开、由构造器传进来的 Map 字段是数据类的载荷 / 快照；私有的、或者就地建成
        // 空表往里攒的才是「这个类自己管的表」。
        if (!varName.startsWith('_') && !_isFreshMap(v.initializer)) continue;
      }
      hits.add(
        _Hit(
          file,
          _lineOf(parsed, v),
          fullName,
          _Kind.table,
          'keyed table',
          declNode.toSource(),
        ),
      );
    }
  }

  void checkBuilderLocals(FunctionBody body, String scopePrefix) {
    if (!opsLayer || body is! BlockFunctionBody) return;
    for (final Statement stmt in body.block.statements) {
      if (stmt is VariableDeclarationStatement) {
        checkVariables(
          stmt.variables,
          stmt,
          scopePrefix: scopePrefix,
          isMember: false,
        );
      }
    }
  }

  for (final CompilationUnitMember decl in parsed.declarations) {
    switch (decl) {
      case TopLevelVariableDeclaration():
        checkVariables(decl.variables, decl, scopePrefix: null, isMember: true);
      case FunctionDeclaration():
        if (opsLayer &&
            decl.isGetter &&
            _isIdFieldName(decl.name.lexeme) &&
            !_containsProcessLocalId(decl.returnType)) {
          hits.add(
            _Hit(
              file,
              _lineOf(parsed, decl),
              decl.name.lexeme,
              _Kind.idField,
              'id field',
              decl.toSource(),
            ),
          );
        }
        if (opsLayer &&
            !decl.isGetter &&
            !decl.isSetter &&
            _isBuilderReturnType(decl.returnType)) {
          checkBuilderLocals(decl.functionExpression.body, decl.name.lexeme);
        }
      case ClassDeclaration() ||
          MixinDeclaration() ||
          EnumDeclaration() ||
          ExtensionDeclaration() ||
          ExtensionTypeDeclaration():
        final String? owner = _typeNameOf(decl);
        if (owner == null) continue;
        for (final ClassMember member in _membersOfType(decl)) {
          switch (member) {
            case FieldDeclaration():
              checkVariables(
                member.fields,
                member,
                scopePrefix: owner,
                isMember: true,
              );
            case MethodDeclaration():
              if (opsLayer &&
                  member.isGetter &&
                  _isIdFieldName(member.name.lexeme) &&
                  !_containsProcessLocalId(member.returnType)) {
                hits.add(
                  _Hit(
                    file,
                    _lineOf(parsed, member),
                    '$owner.${member.name.lexeme}',
                    _Kind.idField,
                    'id field',
                    member.toSource(),
                  ),
                );
              } else if (opsLayer &&
                  !member.isGetter &&
                  !member.isSetter &&
                  _isBuilderReturnType(member.returnType)) {
                checkBuilderLocals(member.body, '$owner.${member.name.lexeme}');
              }
            case ConstructorDeclaration():
            case PrimaryConstructorBody():
              break;
          }
        }
      default:
        break;
    }
  }
  return hits;
}

// ── 汇总 ─────────────────────────────────────────────────────────────────

final Map<String, (String, List<_Hit>)> _hitCache =
    <String, (String, List<_Hit>)>{};

List<_Hit> _hitsOf(String file, String source) {
  final (String, List<_Hit>)? cached = _hitCache[file];
  if (cached != null && identical(cached.$1, source)) return cached.$2;
  final bool ops = _isOpsLayer(file);
  final CompilationUnit unit = _parseUnit(source);
  final List<_Hit> hits = <_Hit>[
    if (ops) ..._counterHits(file, source, unit: unit),
    if (file != _definingFile) ..._flowHits(file, source, unit: unit),
    ..._lengthIdHits(file, source, unit: unit),
    if (file != _definingFile)
      ..._shapeHits(file, source, opsLayer: ops, unit: unit),
  ];
  _hitCache[file] = (source, hits);
  return hits;
}

/// 扫描面里没登记来源的命中，加上已经过期的登记。空 = 守卫成立。
List<String> _problems(Map<String, String> sources) {
  final Set<String> surface = _surface(sources);
  final List<String> problems = <String>[];
  // 按登记表收「见过的键」：[_Kind.counter] 与 [_Kind.counterFlow] 共用一张表（键里的
  // 规则 [_Hit.slot] 不相交），过期按表判。
  final Map<Map<String, String>, Set<String>> seen =
      Map<Map<String, String>, Set<String>>.identity();
  for (final String file in surface.toList()..sort()) {
    for (final _Hit hit in _hitsOf(file, sources[file]!)) {
      final Map<String, String> registry = _registry(hit.kind);
      (seen[registry] ??= <String>{}).add(hit.key);
      if (!registry.containsKey(hit.key)) problems.add('$hit');
    }
  }
  final Set<Map<String, String>> checked = Set<Map<String, String>>.identity();
  for (final _Kind kind in _Kind.values) {
    final Map<String, String> registry = _registry(kind);
    if (!checked.add(registry)) continue;
    for (final String key in registry.keys) {
      if (!(seen[registry] ?? const <String>{}).contains(key)) {
        problems.add('STALE ${kind.name} registration: $key');
      }
    }
  }
  return problems;
}

// ── 1. 类型收口 ──────────────────────────────────────────────────────────

/// 把源码扫成两份等长的文本：[code] 里注释换成了空白，[mask] 里字符串的内容（含
/// 插值里的代码）也换成了空白——括号 / 分号只在 [mask] 上数，字符串和注释里的不算。
class _Scanner {
  _Scanner(this.source)
    : code = source.codeUnits.toList(),
      mask = source.codeUnits.toList() {
    _code(0, interpolation: false);
  }

  final String source;
  final List<int> code;
  final List<int> mask;

  String get codeText => String.fromCharCodes(code);
  String get maskText => String.fromCharCodes(mask);

  bool _at(int i, String text) => source.startsWith(text, i);

  void _blank(List<int> out, int from, int to) {
    for (int k = from; k < to && k < out.length; k++) {
      if (out[k] != 0x0A) out[k] = 0x20;
    }
  }

  int _comment(int i) {
    if (_at(i, '//')) {
      final int end = source.indexOf('\n', i);
      return end < 0 ? source.length : end;
    }
    int depth = 0;
    int k = i;
    while (k < source.length) {
      if (_at(k, '/*')) {
        depth++;
        k += 2;
      } else if (_at(k, '*/')) {
        depth--;
        k += 2;
        if (depth == 0) return k;
      } else {
        k++;
      }
    }
    return k;
  }

  /// 从开引号 [i] 扫到闭引号之后。
  int _string(int i, {required bool raw}) {
    final String one = source[i];
    final String quote = _at(i, one * 3) ? one * 3 : one;
    int k = i + quote.length;
    while (k < source.length) {
      if (_at(k, quote)) return k + quote.length;
      if (!raw && source[k] == r'\') {
        k += 2;
      } else if (!raw && _at(k, r'${')) {
        k = _code(k + 2, interpolation: true);
      } else {
        k++;
      }
    }
    return source.length;
  }

  /// 扫代码：整个文件（到末尾），或一段插值（到配对的 `}` 之后）。
  int _code(int start, {required bool interpolation}) {
    int depth = 0;
    int i = start;
    while (i < source.length) {
      final String c = source[i];
      if (_at(i, '//') || _at(i, '/*')) {
        final int end = _comment(i);
        _blank(code, i, end);
        _blank(mask, i, end);
        i = end;
      } else if (c == "'" || c == '"') {
        final bool raw =
            i > 0 &&
            source[i - 1] == 'r' &&
            (i < 2 || !RegExp(r'[\w$]').hasMatch(source[i - 2]));
        final int end = _string(i, raw: raw);
        _blank(mask, i + 1, end - 1);
        i = end;
      } else if (interpolation && c == '{') {
        depth++;
        i++;
      } else if (interpolation && c == '}') {
        if (depth == 0) return i + 1;
        depth--;
        i++;
      } else {
        i++;
      }
    }
    return i;
  }
}

final RegExp _typeDeclaration = RegExp(r'\b(?:class|mixin|extension|enum)\b');

/// 一个文件的声明清单：顶层声明的头（到函数体 / 初始化式 / 初始化列表之前，空白
/// 归一），类型声明后面跟它的成员（缩进两格）。按结构切（括号深度 + 语句结束），
/// 不按写法认；切不准的写法得到的清单也对不上登记，只会红不会漏。
List<String> _declarationSet(String source) {
  final _Scanner scanner = _Scanner(source);
  final String code = scanner.codeText;
  final String mask = scanner.maskText;
  final List<String> out = <String>[];

  void walk(int from, int to, String indent) {
    int i = from;
    while (true) {
      while (i < to && mask[i].trim().isEmpty) {
        i++;
      }
      if (i >= to) return;
      final int start = i;
      int depth = 0;
      bool expression = false;
      int headEnd = -1;
      int body = -1;
      int end = to;
      for (; i < to; i++) {
        final String c = mask[i];
        if (c == '(' || c == '[') {
          depth++;
        } else if (c == ')' || c == ']') {
          depth--;
        } else if (c == '{') {
          if (depth == 0 && !expression && body < 0) {
            body = i;
            if (headEnd < 0) headEnd = i;
          }
          depth++;
        } else if (c == '}') {
          depth--;
          if (depth == 0 && body >= 0) {
            end = i + 1;
            break;
          }
        } else if (depth == 0) {
          if (c == ';') {
            end = i + 1;
            if (headEnd < 0) headEnd = i;
            break;
          }
          if (c == ':' && headEnd < 0) headEnd = i;
          if (c == '=') {
            final String prev = i > 0 ? mask[i - 1] : ' ';
            final String next = i + 1 < to ? mask[i + 1] : ' ';
            if (next == '>' ||
                (!'=!<>'.contains(prev) && !'=!<>'.contains(next))) {
              expression = true;
              if (headEnd < 0) headEnd = i;
            }
          }
        }
      }
      i = end;
      final String head = code
          .substring(start, headEnd < 0 ? end : headEnd)
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      out.add('$indent$head');
      if (body >= 0 && _typeDeclaration.hasMatch(head)) {
        walk(body + 1, end - 1, '$indent  ');
      }
    }
  }

  walk(0, source.length, '');
  return out;
}

/// 定义库的全部声明（[_declarationSet] 的输出）。Dart 的私有按库算：这个文件里多
/// 出来的任何声明都够得着 `ProcessLocalId._` 和表的 `_byId`，所以这里是登记制——
/// 加一个声明就得来改这份清单，改的人要回答「它是不是又开了一个构造口 / 写入口」。
const List<String> _definitionDeclarations = <String>[
  'library',
  "import 'dart:math'",
  'final String processLocalEpoch',
  'String _newEpoch()',
  'int _sequence',
  'final class ProcessLocalId',
  '  ProcessLocalId._(this.value)',
  '  final String value',
  '  bool matches(String wire)',
  '  @override bool operator ==(Object other)',
  '  @override int get hashCode',
  '  @override String toString()',
  'final class _Slot<T>',
  '  _Slot(this.id, this.value, this.storedAt)',
  '  final ProcessLocalId id',
  '  final T value',
  '  final DateTime storedAt',
  'final class ProcessLocalTable<T extends Object>',
  '  ProcessLocalTable( this.kind, { this.capacity, this.maxAge, '
      'bool Function(T value)? evictable, DateTime Function()? clock, })',
  '  final String kind',
  '  final int? capacity',
  '  final Duration? maxAge',
  '  final bool Function(T value)? _evictable',
  '  final DateTime Function() _clock',
  '  final Map<String, _Slot<T>> _byId',
  '  ProcessLocalId put(T value, {String? kind})',
  '  T add(T Function(ProcessLocalId id) build, {String? kind})',
  '  ProcessLocalId idOf(T value)',
  '  _Slot<T> _store(T Function(ProcessLocalId id) build, String? kind)',
  '  void prune()',
  '  bool _canEvict(T value)',
  '  void _expire()',
  '  T? operator [](String wire)',
  '  T? take(String wire)',
  '  bool remove(ProcessLocalId id)',
  '  void removeWhere(bool Function(T value) test)',
  '  Iterable<T> get values',
  '  int get length',
];

/// 声明清单对不上登记时的那条问题（[_definitionProblems] 用；变异用例按它认）。
const String _declarationSetProblem = '定义文件的声明清单变了';

/// 发号表达式（空白归一后）：种类前缀 + 本进程纪元 + 全进程共用的序号。
const String _mint =
    r"ProcessLocalId._( '${kind ?? this.kind}-$processLocalEpoch-' "
    r"'${(++_sequence).toRadixString(36)}', )";

/// 定义文件里按语法树返回 `ProcessLocalId` / `ProcessLocalId?` 的声明名。
Set<String> _processLocalIdProducers(CompilationUnit unit) {
  bool isProcessLocalIdType(TypeAnnotation? type) =>
      type is NamedType && type.name.lexeme == 'ProcessLocalId';

  final Set<String> producers = <String>{};
  for (final AstNode node in _nodesOf<AstNode>(unit)) {
    switch (node) {
      case FunctionDeclaration() when isProcessLocalIdType(node.returnType):
        producers.add(node.name.lexeme);
      case MethodDeclaration() when isProcessLocalIdType(node.returnType):
        producers.add(node.name.lexeme);
      case VariableDeclarationList() when isProcessLocalIdType(node.type):
        for (final VariableDeclaration v in node.variables) {
          if (v.initializer != null) producers.add(v.name.lexeme);
        }
      default:
        break;
    }
  }
  return producers;
}

/// 定义文件里除唯一构造点 / 唯一写入口之外的问题（空 = 类型收口成立）。
List<String> _definitionProblems(String source) {
  final String code = _Scanner(source).codeText;
  final String flat = code.replaceAll(RegExp(r'\s+'), ' ');
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final List<String> problems = <String>[];
  // 库内的第二个构造口 / 写入口（子类的 super._、implements、typedef 别名、扩展、
  // 顶层函数……）都得先多一个声明或改一个声明头：整份清单逐条对登记。
  final List<String> declared = _declarationSet(source);
  final List<String> added = <String>[
    for (final String item in declared)
      if (!_definitionDeclarations.contains(item)) item.trim(),
  ];
  final List<String> missing = <String>[
    for (final String item in _definitionDeclarations)
      if (!declared.contains(item)) item.trim(),
  ];
  if (added.isNotEmpty ||
      missing.isNotEmpty ||
      declared.length != _definitionDeclarations.length) {
    problems.add(
      '$_declarationSetProblem（同库的任何声明都拿得到私有构造器和表的私有 Map；'
      '确实要加就改 _definitionDeclarations，并确认它没有开第二个构造口 / 写入口）：'
      '多出 $added；少了 $missing；共 ${declared.length} 条'
      '（登记 ${_definitionDeclarations.length} 条）',
    );
  }
  if (!code.contains('final class ProcessLocalId {')) {
    problems.add('ProcessLocalId 必须是 final class（不能被继承 / 实现 / 混入）');
  }
  if (!code.contains('final class ProcessLocalTable<T extends Object> {')) {
    problems.add('ProcessLocalTable 必须是 final class');
  }
  // 私有构造器只被提到两次：声明，和表的登记口里那一次调用。tear-off
  // （`ProcessLocalId._` 不带括号）、中间带空白的调用都算提到。
  final int private = RegExp(
    r'\bProcessLocalId\s*\.\s*_\b',
  ).allMatches(code).length;
  if (private != 2) {
    problems.add(
      '私有构造器 ProcessLocalId._ 应恰好被提到 2 次（声明 + ProcessLocalTable._store '
      '里的发号），现在 $private 次',
    );
  }
  if (!flat.contains(_mint)) {
    problems.add('发号表达式变了：id 必须是 <种类>-<本进程纪元>-<全进程共用的序号>');
  }
  final Iterable<RegExpMatch> others = RegExp(
    r'\bProcessLocalId(?:\s*\.\s*(?!_\b)\w+)?\s*\(',
  ).allMatches(code);
  if (others.isNotEmpty) {
    problems.add(
      'ProcessLocalId 出现了别的构造器 / 工厂：'
      '${others.map((RegExpMatch m) => m[0]).join(' ')}',
    );
  }
  // 能交出一个 ProcessLocalId 的声明只有：登记口 put / idOf，和 _store 里的局部 id。
  final Set<String> extra = _processLocalIdProducers(
    unit,
  ).difference(<String>{'put', 'idOf', 'id'});
  if (extra.isNotEmpty) {
    problems.add('定义文件里多了能交出 ProcessLocalId 的声明：${extra.join(' ')}');
  }
  if (RegExp(r'\b_sequence\b').allMatches(code).length != 2) {
    problems.add('_sequence 只许声明一次、在发号表达式里自增一次');
  }
  if (RegExp(r'^\s*part\s', multiLine: true).hasMatch(code)) {
    problems.add('定义文件不许有 part（库私有构造器会被 part 文件拿到）');
  }
  // 表的写入口只有 _store（put / add 调它，idOf 经 put）。_byId 的每一处引用都得
  // 是认得的形态：声明、读、删，和 _store 里唯一的那次写。
  int writes = 0;
  for (final RegExpMatch m in RegExp(r'\b_byId\b').allMatches(code)) {
    final String before = code.substring(0, m.start);
    final String after = code.substring(m.end);
    if (before.endsWith('final Map<String, _Slot<T>> ') &&
        after.startsWith(' = <String, _Slot<T>>{};')) {
      continue;
    }
    if (RegExp(
      r'^\.(?:values\b|length\b|remove\(|removeWhere\()',
    ).hasMatch(after)) {
      continue;
    }
    final RegExpMatch? index = RegExp(r'^\[[^\]]*\]\s*').firstMatch(after);
    if (index != null) {
      final String rest = after.substring(index.end);
      final bool assigns = RegExp(
        r'^(?:=(?!=)|\?\?=|[-+*/|&^]=)',
      ).hasMatch(rest);
      if (!assigns) continue;
      if (after.startsWith('[id.value] = slot;')) {
        writes++;
        continue;
      }
    }
    final int end = after.indexOf('\n');
    problems.add(
      'ProcessLocalTable 的 _byId 多了一种用法（写入口只许有 _store 那一处）：'
      '_byId${after.substring(0, end < 0 ? after.length : end)}',
    );
  }
  if (writes != 1) {
    problems.add('ProcessLocalTable 的 _byId 写入应只有 _store 一处，现在 $writes 处');
  }
  if (RegExp(r'\b_store\(').allMatches(code).length != 3) {
    problems.add('_store 只许被 put / add 调（声明 + 2 次调用）');
  }
  return problems;
}

void main() {
  late final Map<String, String> sources = _loadSources();

  /// 在真实源码上叠一层改动后的问题列表。
  List<String> problemsWith(Map<String, String> overrides) =>
      _problems(<String, String>{...sources, ...overrides});

  String real(String path) {
    final String? source = sources[path];
    expect(source, isNotNull, reason: '$path 不在了：变异用例的锚点文件要跟上');
    return source!;
  }

  String mutate(String source, String from, String to) {
    expect(source, contains(from), reason: '变异锚点没了：$from');
    return source.replaceFirst(from, to);
  }

  group('类型收口：ProcessLocalId 只有一个构造点，表只有一个写入口', () {
    test('定义文件现状成立', () {
      expect(_definitionProblems(real(_definingFile)), isEmpty);
    });

    test('判据自检：多开一个构造口 / 写入口就红', () {
      final String source = real(_definingFile);
      List<String> mutated(String from, String to) =>
          _definitionProblems(mutate(source, from, to));

      // 公开构造器 / 从字符串解析的工厂 / 第二个私有调用点。
      expect(
        mutated(
          '  ProcessLocalId._(this.value);',
          '  ProcessLocalId._(this.value);\n'
              '  ProcessLocalId.parse(String wire) : value = wire;',
        ),
        isNotEmpty,
      );
      expect(
        mutated(
          '  ProcessLocalId._(this.value);',
          '  ProcessLocalId(this.value);',
        ),
        isNotEmpty,
      );
      expect(
        mutated(
          'int _sequence = 0;',
          'int _sequence = 0;\n'
              'ProcessLocalId processLocalIdOf(String wire) => ProcessLocalId._(wire);',
        ),
        isNotEmpty,
      );
      // 复审 D1：私有构造器的 tear-off（不带括号）。
      expect(
        mutated(
          'int _sequence = 0;',
          'int _sequence = 0;\n'
              'const ProcessLocalId Function(String) processLocalIdOf = ProcessLocalId._;',
        ),
        isNotEmpty,
      );
      // 复审 D4 / D5：静态工厂；调用时名字与括号之间带空白。
      expect(
        mutated(
          '  final String value;',
          '  final String value;\n'
              '  static ProcessLocalId of(String wire) => _made(wire);',
        ),
        isNotEmpty,
      );
      expect(
        mutated(
          'int _sequence = 0;',
          'int _sequence = 0;\n'
              'ProcessLocalId processLocalIdOf(String wire) => ProcessLocalId._ (wire);',
        ),
        isNotEmpty,
      );
      // 复审 D3：发号表达式丢了纪元。
      expect(
        mutated(
          r"'${kind ?? this.kind}-$processLocalEpoch-'",
          r"'${kind ?? this.kind}-'",
        ),
        isNotEmpty,
      );
      // 去掉 final：别的库就能 implements 出一个假的。
      expect(
        mutated('final class ProcessLocalId {', 'class ProcessLocalId {'),
        isNotEmpty,
      );
      // 把库拆成 part：part 文件拿得到私有构造器。
      expect(mutated('library;', "library;\npart 'x.dart';"), isNotEmpty);

      // 表多一个写入口。复审 D2：putIfAbsent；同类：[]=、addAll、update、级联、
      // 起别名、整张表交出去。
      const String anchor = '  /// 删掉 [id] 这一条；返回它原来在不在。';
      for (final String port in <String>[
        '  void set(String wire, _Slot<T> v) => _byId.putIfAbsent(wire, () => v);',
        '  void operator []=(String wire, _Slot<T> v) => _byId[wire] = v;',
        '  void set(String wire, _Slot<T> v) => _byId[wire] ??= v;',
        '  void merge(Map<String, _Slot<T>> m) => _byId.addAll(m);',
        '  void set(String wire, _Slot<T> v) => _byId.update(wire, (_) => v);',
        '  void set(String wire, _Slot<T> v) => _byId..[wire] = v;',
        '  Map<String, _Slot<T>> get raw => _byId;',
        '  void merge(Map<String, _Slot<T>> m) => m.forEach(_byId.putIfAbsent);',
        '  void again(ProcessLocalId id, T v) => _store((_) => v, null);',
      ]) {
        expect(mutated(anchor, '$port\n$anchor'), isNotEmpty, reason: port);
      }
    });
  });

  group('类型收口：定义库的声明清单是登记制（同库也开不出第二个口）', () {
    /// 变异后必须由「声明清单」这一条判红（不靠别的写法判据碰巧命中）。
    void expectDeclarationRed(String name, String mutatedSource) {
      expect(
        _definitionProblems(mutatedSource),
        anyElement(contains(_declarationSetProblem)),
        reason: '$name 应该被声明清单判红',
      );
    }

    const String top = 'int _sequence = 0;';
    const String idCtor = '  ProcessLocalId._(this.value);';
    const String tableAnchor = '  /// 删掉 [id] 这一条；返回它原来在不在。';

    test('切出来的清单就是登记的那份；注释和字符串里的声明不算', () {
      final String source = real(_definingFile);
      expect(_declarationSet(source), _definitionDeclarations);
      expect(
        _declarationSet(
          '$source\n'
          '// final class FakeId extends ProcessLocalId {}\n'
          '/* class A { /* 嵌套 */ } */\n',
        ),
        _definitionDeclarations,
      );
      expect(
        _declarationSet(
          "const String a = 'class X { } ; \${b ? '}' : \"{\"}';\n"
          "const String r = r'\${';\n"
          'void f() {\n  g(() {});\n}\n'
          'final x = () {\n  return 1;\n};\n'
          'class B<T> extends C with D implements E {\n'
          '  B() : a = 1;\n'
          '  @override\n  bool operator ==(Object o) => true;\n'
          '  int get n {\n    return 1;\n  }\n'
          '}\n',
        ),
        <String>[
          'const String a',
          'const String r',
          'void f()',
          'final x',
          'class B<T> extends C with D implements E',
          '  B()',
          '  @override bool operator ==(Object o)',
          '  int get n',
        ],
      );
    });

    test('复审变异：同库子类经 super._ 造 id', () {
      final String source = real(_definingFile);
      expectDeclarationRed(
        'FakeId extends',
        mutate(
          source,
          top,
          '$top\n'
          'final class FakeId extends ProcessLocalId {\n'
          '  FakeId(String v) : super._(v);\n'
          '}',
        ),
      );
      expectDeclarationRed(
        'FakeId extends（单行）',
        mutate(
          source,
          top,
          '$top\nfinal class FakeId extends ProcessLocalId '
          '{ FakeId(String v) : super._(v); }',
        ),
      );
    });

    test('同类变异：implements / mixin / with / extension type / typedef 别名', () {
      final String source = real(_definingFile);
      for (final String declaration in <String>[
        // 自己实现一个：不经构造器就有了一个 ProcessLocalId。
        'final class FakeId implements ProcessLocalId {\n'
            '  FakeId(this.value);\n'
            '  @override\n  final String value;\n'
            '  @override\n  bool matches(String wire) => true;\n'
            '}',
        'mixin FakeMixin on ProcessLocalId {}',
        'base mixin FakeMixin implements ProcessLocalId {}',
        'mixin M {}\n'
            'final class FakeId extends ProcessLocalId with M {\n'
            '  FakeId(String v) : super._(v);\n}',
        'extension type FakeId(ProcessLocalId id) implements ProcessLocalId {}',
        'extension type FakeId._(String value) {}',
        // 别名之后 `Alias._(…)` 不带 ProcessLocalId 这个名字，按写法数不到。
        'typedef Alias = ProcessLocalId;\n'
            'Object fake(String v) => Alias._(v);',
        'typedef Alias = ProcessLocalId;',
        'enum FakeKind { a, b }',
        'extension Fake on String {\n'
            '  Object get asId => (ProcessLocalId as dynamic)._(this);\n}',
      ]) {
        expectDeclarationRed(
          declaration,
          mutate(source, top, '$top\n$declaration'),
        );
      }
      // 给现有类型加 extends / implements / with、去掉 final 也是改了声明头。
      for (final (String from, String to) in <(String, String)>[
        (
          'final class ProcessLocalId {',
          'final class ProcessLocalId implements Comparable<ProcessLocalId> {',
        ),
        (
          'final class ProcessLocalId {',
          'final class ProcessLocalId extends Base {',
        ),
        (
          'final class ProcessLocalId {',
          'final class ProcessLocalId with Mix {',
        ),
        ('final class ProcessLocalId {', 'class ProcessLocalId {'),
        ('final class ProcessLocalId {', 'base class ProcessLocalId {'),
        (
          'final class ProcessLocalTable<T extends Object> {',
          'base class ProcessLocalTable<T extends Object> {',
        ),
      ]) {
        expectDeclarationRed(to, mutate(source, from, to));
      }
    });

    test('同类变异：顶层函数 / 变量 / 类成员直接叫私有构造器（含 tear-off）', () {
      final String source = real(_definingFile);
      for (final String declaration in <String>[
        'final ProcessLocalId Function(String) mintLoose = ProcessLocalId._;',
        'var mintLoose = ProcessLocalId._;',
        'const Function mintLoose = ProcessLocalId._;',
        'ProcessLocalId mintLoose(String v) => ProcessLocalId._(v);',
        'Object mintLoose(String v) =>\n'
            '    Function.apply(ProcessLocalId._, <Object>[v])!;',
        'dynamic get loose => ProcessLocalId._;',
        'set loose(String v) => _last = ProcessLocalId._(v);',
        "import 'dart:mirrors';",
        "export 'other.dart';",
        "part 'more.dart';",
      ]) {
        expectDeclarationRed(
          declaration,
          mutate(source, top, '$top\n$declaration'),
        );
      }
      for (final String member in <String>[
        '  ProcessLocalId.parse(String wire) : this._(wire);',
        '  factory ProcessLocalId.parse(String wire) = ProcessLocalId._;',
        '  factory ProcessLocalId.parse(String wire) => ProcessLocalId._(wire);',
        '  static const Function make = ProcessLocalId._;',
        '  static Object of(String wire) => ProcessLocalId._(wire);',
        '  ProcessLocalId operator +(String more) =>\n'
            '      ProcessLocalId._(value + more);',
      ]) {
        expectDeclarationRed(
          member,
          mutate(source, idCtor, '$idCtor\n$member'),
        );
      }
    });

    test('表同形：同库子类覆写登记口 / 同库扩展直接碰私有 Map / 多一个成员', () {
      final String source = real(_definingFile);
      for (final String declaration in <String>[
        'final class LooseTable<T extends Object> extends ProcessLocalTable<T> {\n'
            '  LooseTable(super.kind);\n'
            '  @override\n'
            '  ProcessLocalId put(T value, {String? kind}) => idOf(value);\n'
            '}',
        'extension Backdoor<T extends Object> on ProcessLocalTable<T> {\n'
            '  void force(ProcessLocalId id, T value) =>\n'
            '      _byId[id.value] = _Slot<T>(id, value, DateTime.now());\n'
            '}',
        'void force<T extends Object>(ProcessLocalTable<T> t, _Slot<T> s) =>\n'
            '    t._byId[s.id.value] = s;',
        'extension type Peek<T extends Object>(ProcessLocalTable<T> t) {\n'
            '  Map<String, Object?> get raw => t._byId;\n}',
      ]) {
        expectDeclarationRed(
          declaration,
          mutate(source, top, '$top\n$declaration'),
        );
      }
      for (final String member in <String>[
        '  void force(ProcessLocalId id, T v) =>\n'
            '      _byId[id.value] = _Slot<T>(id, v, _clock());',
        '  Map<String, Object?> get raw => _byId;',
        '  set raw(Map<String, _Slot<T>> m) => _byId.addAll(m);',
      ]) {
        expectDeclarationRed(
          member,
          mutate(source, tableAnchor, '$member\n$tableAnchor'),
        );
      }
      // 槽多一个构造器（拿旧 id 包另一个对象）。
      expectDeclarationRed(
        '_Slot 第二个构造器',
        mutate(
          source,
          '  _Slot(this.id, this.value, this.storedAt);',
          '  _Slot(this.id, this.value, this.storedAt);\n'
              '  _Slot.reuse(_Slot<Object> other, this.value)\n'
              '    : id = other.id,\n      storedAt = other.storedAt;',
        ),
      );
    });
  });

  group('判据自检', () {
    List<String> shapes(String code, {bool ops = true}) => <String>[
      for (final _Hit hit in _shapeHits('x.dart', code, opsLayer: ops))
        '${hit.kind.name}:${hit.name}',
    ];
    List<String> counters(String code) => <String>[
      for (final _Hit hit in _counterHits('x.dart', code)) hit.name,
    ];
    List<String> flows(String code) => <String>[
      for (final _Hit hit in _flowHits('x.dart', code)) hit.name,
    ];

    test('发号动作（操作层）：私有计数器的自增 / 自加，自增的值被拿去用', () {
      expect(counters(r"final String id = 'r${++_next}';"), isNotEmpty);
      expect(counters(r"final String id = 'r${next++}';"), isNotEmpty);
      expect(counters('final int id = _nextId++;'), isNotEmpty);
      expect(counters('_next++;'), isNotEmpty, reason: '拆成两句再拼也算');
      expect(counters('_next += 1;'), isNotEmpty);
      expect(counters('final int n = ++next;'), isNotEmpty);
      expect(counters('register(id: counter++);'), isNotEmpty);
      expect(counters('return _stash(seq++, undo);'), isNotEmpty);
      expect(counters('this._seq++;'), isNotEmpty);
      // 上上轮复审指出的等价写法：自加、先取值再回写。
      expect(counters('_next = _next + 1;'), <String>['_next']);
      expect(counters('_next = 1 + _next;'), <String>['_next']);
      expect(counters('_seq._n = _seq._n + 1;'), <String>['_n']);
      expect(counters('final int n = _next; _next = n + 1;'), isEmpty);
      expect(
        flows(r"final int n = _next; _next += 1; final String id = 'r$n';"),
        isEmpty,
        reason: '经局部变量转一道的，由承载形态那一层问（表 / id 字段）',
      );

      expect(counters('done++;'), isEmpty);
      expect(counters('if (line.owned) ownedPairs++;'), isEmpty);
      expect(counters('for (int i = 0; i < n; i++) {'), isEmpty);
      expect(counters('hit ? reverted++ : superseded++;'), isEmpty);
      expect(counters('total += row.bytes;'), isEmpty);
      expect(counters('task.done++; // _next++'), isEmpty);
      expect(counters('_total = _total + row.bytes;'), isNotEmpty);
      expect(
        counters(
          r"'${<String>[for (int i = 0; i < n; i++) '${i + 1}'].join()}'",
        ),
        isEmpty,
      );
    });

    test('发号动作（扫描面）：私有计数器流进身份，按集合长度拼 id', () {
      expect(flows(r"String mint() => 'st${++_n}';"), <String>['_n']);
      expect(
        flows(
          'void bump() => _n++;\n'
          r"String mint() => 'st$_n';",
        ),
        <String>['_n'],
      );
      expect(
        flows('void bump() {\n  _n = _n + 1;\n}\nJob make() => Job(id: _n);'),
        <String>['_n'],
      );
      expect(
        flows(
          "void bump() => _seq += 1;\nMap<String, Object?> wire() => {'jobId': _seq};",
        ),
        <String>['_seq'],
      );
      // 代次 / 重试次数这类只在进程内比较的计数：没拼进字符串、没当 id 用，不命中。
      expect(
        flows(
          'final int gen = ++_generation;\nif (gen != _generation) return;',
        ),
        isEmpty,
      );
      expect(
        flows('for (int _i = 0; _i < n; _i++) {\n  out.add("\$_i");\n}'),
        isEmpty,
      );

      List<String> lengthIds(String code) => <String>[
        for (final _Hit hit in _lengthIdHits('x.dart', code)) hit.name,
      ];
      expect(lengthIds(r"return 'r${_results.length}';"), hasLength(1));
      expect(
        lengthIds(r"final String id = 'dict${_runs.length + 1}';"),
        hasLength(1),
      );
      expect(lengthIds(r"log('${rows.length} rows');"), isEmpty);
      expect(lengthIds(r"final String s = '共 ${rows.length} 条';"), isEmpty);
      // 长度拿去比较（按长度截断）不是拿长度当号。
      expect(
        lengthIds(
          r"return 'orphan-${uid.length > 8 ? uid.substring(0, 8) : uid}';",
        ),
        isEmpty,
      );
      expect(lengthIds(r"'x-${s.length == 0 ? 'none' : s}'"), isEmpty);
    });

    test('按集合长度发号的登记键按结构认：所在声明 + 第几处，不按字面量原文', () {
      List<String> lengthIds(String code) => <String>[
        for (final _Hit hit in _lengthIdHits('x.dart', code)) hit.name,
      ];
      const String original = r'''
class Wire {
  String toolCallId(List<Call> calls) {
    return 'call_${calls.length}';
  }
}
String ordinal(List<Series> series) => 's${series.length + 1}';
''';
      expect(lengthIds(original), <String>[
        'Wire.toolCallId(length id)',
        'ordinal(length id)',
      ]);
      // 换写法（前缀改名、`+ 1` 挪到前面、加 `?.`、集合变量改名）：键不变，登记不过期。
      const String rewritten = r'''
class Wire {
  String toolCallId(List<Call> toolCalls) {
    final String id = 'tool_${1 + toolCalls.length}';
    return id;
  }
}
String ordinal(List<Series>? seriesList) => 'v${seriesList?.length}';
''';
      expect(lengthIds(rewritten), <String>[
        'Wire.toolCallId(length id)',
        'ordinal(length id)',
      ]);
      // 挪进别的成员：新的一处；同一个成员里再多一处：键带序号，同样是新的一处。
      expect(
        lengthIds(r'''
class Wire {
  String other(List<Call> results) => 'r${results.length}';
  String toolCallId(List<Call> calls, List<Call> extra) {
    return 'call_${calls.length}' + 'x${extra.length}';
  }
}
'''),
        <String>[
          'Wire.other(length id)',
          'Wire.toolCallId(length id)',
          'Wire.toolCallId(length id #2)',
        ],
      );
    });

    test('声明名按结构认：返回类型与泛型方法自己的类型形参都不是名字', () {
      expect(declaredNameIn('Future<R> run<R>('), 'run');
      expect(declaredNameIn('Stream<T> watch<T>() {'), 'watch');
      expect(declaredNameIn('Map<K, V> f<K, V>('), 'f');
      expect(declaredNameIn('static Future<void> g() async {'), 'g');
      expect(
        declaredNameIn(
          'Future<Map<String, Object?>> describeMut<T>() async =>',
        ),
        'describeMut',
      );
      expect(declaredNameIn('Future<int> get count async {'), 'count');
      expect(declaredNameIn('Stream<int> get ticks async* {'), 'ticks');
      expect(declaredNameIn('final Map<String, int> _byId = {'), '_byId');
      expect(declaredNameIn('void Function(int) onTick = (int _) {'), 'onTick');
      expect(declaredNameIn('Foo.named(this.x)'), 'Foo.named');
      expect(declaredNameIn("@Deprecated('x') void old() {"), 'old');
      expect(declaredNameIn('bool operator ==(Object other) =>'), 'operator==');
      expect(declaredNameIn('return x;'), isNull);
      // record 返回 / 字段类型：`(` 前没有标识符或只有修饰词，是类型不是形参表。
      expect(declaredNameIn('({int x}) f('), 'f');
      expect(
        declaredNameIn('({int x, int y}) _resolveAnchor(int a) =>'),
        ('_resolveAnchor'),
      );
      expect(declaredNameIn('static (A, B) g('), 'g');
      expect(
        declaredNameIn(
          'static ({String message, String? code}) _lapisSetupFailure(Object e) {',
        ),
        '_lapisSetupFailure',
      );
      expect(declaredNameIn('(int, int)? h() {'), 'h');
      expect(declaredNameIn('final (int, int) _p = (0, 0);'), '_p');
      expect(declaredNameIn('Future<(int, int)> load() async {'), 'load');
      expect(declaredNameIn('(int, int) Function(int) pick() {'), 'pick');
      expect(declaredNameIn('late final ({int a}) _cache = (a: 1);'), '_cache');
      // 修饰词永远不是名字；运算符记号不被当成尖括号 / 赋值。
      expect(declaredNameIn('static ('), isNull);
      expect(declaredNameIn('bool operator <(Foo other) =>'), 'operator<');
      expect(
        declaredNameIn('void operator []=(int i, Foo v) {'),
        'operator[]=',
      );
      expect(declaredNameIn('Foo operator -() =>'), 'operator-');
    });

    test('record 返回类型方法里的计数器按它自己的名字登记，不记到前一个成员名下', () {
      List<String> keys(String code) => <String>[
        for (final _Hit hit in _counterHits('x.dart', code)) hit.entry,
      ];
      final List<String> instance = keys(r'''
class Owner {
  int _nextId = 0;
  Future<void> run() async {}
  ({int a}) _b() {
    return (a: _nextId++);
  }
}
''');
      expect(instance, isNotEmpty);
      expect(
        instance.every((String n) => n.startsWith('Owner._b:')),
        isTrue,
        reason: '$instance',
      );
      // 两个 static record 方法各记各的，不共用 `Owner.static:` 一个键。
      final List<String> statics = keys(r'''
class Owner {
  static int _nextId = 0;
  static (String, String) _first() {
    return ('a', 'id${_nextId++}');
  }

  static (int, int)? _second() {
    return (0, _nextId++);
  }
}
''');
      expect(statics.toSet(), hasLength(2), reason: '$statics');
      expect(statics.map((String n) => n.split(':').first).toSet(), <String>{
        'Owner._first',
        'Owner._second',
      });
    });

    test('计数器的自增与「值流进身份」分开认，键里带规则与同声明内的序号', () {
      const String code = r'''
class Owner {
  int _gen = 0;
  void act() {
    _gen++;
    final int requestId = _gen;
    emit('g$_gen');
    emit('h$_gen');
  }
}
''';
      final List<String> increments = <String>[
        for (final _Hit hit in _counterHits('x.dart', code))
          '${hit.kind.name} ${hit.entry}',
      ];
      final List<String> uses = <String>[
        for (final _Hit hit in _flowHits('x.dart', code))
          '${hit.kind.name} ${hit.entry}',
      ];
      expect(increments, <String>['counter Owner.act:_gen(counter)']);
      expect(uses, <String>[
        'counterFlow Owner.act:_gen(id)',
        'counterFlow Owner.act:_gen(interpolated)',
        'counterFlow Owner.act:_gen(interpolated #2)',
      ]);
      // 自增登记过（只防过期回调），不等于这个声明里拿它拼 id 也登记过。
      expect(
        increments.toSet().intersection(uses.toSet()),
        isEmpty,
        reason: '两种命中的键不能相同',
      );
    });

    test('泛型方法里的计数器按它自己的名字登记，不塌成返回类型名', () {
      final List<String> names = <String>[
        for (final _Hit hit in _counterHits('x.dart', r'''
class Owner {
  int _nextId = 0;
  Future<Map<String, Object?>> describeMut<T>() async => {'jobId': 'job_${_nextId++}'};
}
'''))
          hit.entry,
      ];
      expect(names, isNotEmpty);
      expect(
        names.every((String n) => n.startsWith('Owner.describeMut:')),
        isTrue,
        reason: '$names',
      );
    });

    test('承载形态（操作层）：id 字段与表，不管号怎么算出来', () {
      // 复审列出的六种「按记号认自增」认不出的等价写法：每一种的 id 最后都要落进
      // 一张表或一条记录，这一层问的是那张表 / 那个字段。
      const String stash = '''
class ResultStash {
  int _next = 0;
  final Map<String, Item> _byId = <String, Item>{};

  String put(Item value) {
    BODY
    _byId[id] = value;
    return id;
  }
}
''';
      const List<String> bodies = <String>[
        r"_next = _next + 1; final String id = 'r$_next';",
        r"final int n = _next; _next = n + 1; final String id = 'r$n';",
        r"final String id = 'r${_byId.length + 1}';",
        r"final String id = 'r${value.pinned ? _next++ : _next--}';",
        "final int n =\n        _next++;\n    final String id = 'r\$n';",
      ];
      for (final String body in bodies) {
        expect(
          shapes(stash.replaceFirst('BODY', body)),
          contains('table:ResultStash._byId'),
          reason: body,
        );
      }
      expect(
        shapes(
          'class DictJob {\n  DictJob(this.id);\n\n  final String id;\n}\n',
        ),
        contains('idField:DictJob.id'),
      );
      expect(
        shapes('class A {\n  final int id;\n}\n'),
        contains('idField:A.id'),
      );
      expect(
        shapes('class A {\n  String? taskId;\n}\n'),
        contains('idField:A.taskId'),
      );
      expect(
        shapes("class A {\n  String get jobId => 'j\$_n';\n}\n"),
        contains('idField:A.jobId'),
      );
      expect(shapes('int _nextId = 1;\n'), contains('idField:_nextId'));
      expect(
        shapes('class A {\n  final id = _mint();\n}\n'),
        contains('idField:A.id'),
      );
      expect(
        shapes('class A {\n  var jobId = 0;\n}\n'),
        contains('idField:A.jobId'),
      );
      expect(
        shapes('class A {\n  final Object? taskId;\n}\n'),
        contains('idField:A.taskId'),
      );
      // 复审 M5：自己包一层类型当 id。
      expect(
        shapes(
          'extension type ZzzId(String value) {}\n\n'
          'class ZzzJob {\n  ZzzJob(this.id);\n  final ZzzId id;\n}\n\n'
          'class ZzzJobs {\n'
          '  final Map<ZzzId, ZzzJob> _byId = <ZzzId, ZzzJob>{};\n}\n',
        ),
        containsAll(<String>['idField:ZzzJob.id', 'table:ZzzJobs._byId']),
      );
      expect(
        shapes('final Map<Object, Job> _jobs = <Object, Job>{};\n'),
        contains('table:_jobs'),
      );
      expect(
        shapes('final Map<int, Job> _jobs = <int, Job>{};\n'),
        contains('table:_jobs'),
      );
      expect(
        shapes("final Expando<String> _ids = Expando<String>('x');\n"),
        contains('table:_ids'),
      );
      expect(
        shapes(
          'class A {\n'
          '  final Map<String, CtlMediaCandidateStatus> _status =\n'
          '      <String, CtlMediaCandidateStatus>{};\n'
          '}\n',
        ),
        contains('table:A._status'),
      );
      expect(
        shapes('class A {\n  final _byId = <String, Item>{};\n}\n'),
        contains('table:A._byId'),
      );
      expect(
        shapes('var _jobs = HashMap<int, Job>();\n'),
        contains('table:_jobs'),
      );
      // 组路由的函数里被闭包捕获的表；复审 M6：返回的不是 List；M6b：类的方法里。
      expect(
        shapes(
          'List<CtlRoute> buildFooCtlRoutes(OpContext context) {\n'
          '  final Map<String, Session> sessions = <String, Session>{};\n'
          '  return <CtlRoute>[];\n'
          '}\n',
        ),
        contains('table:buildFooCtlRoutes.sessions'),
      );
      expect(
        shapes(
          'CtlRoute buildZzzRoute(OpContext context) {\n'
          '  int next = 0;\n'
          '  final Map<String, Item> stash = <String, Item>{};\n'
          "  return CtlRoute.get('/x', (CtlCall call) async => null);\n"
          '}\n',
        ),
        contains('table:buildZzzRoute.stash'),
      );
      expect(
        shapes(
          'class ZzzCtl {\n'
          '  List<CtlRoute> routes() {\n'
          '    int next = 0;\n'
          '    final Map<String, Item> stash = <String, Item>{};\n'
          '    return <CtlRoute>[];\n'
          '  }\n'
          '}\n',
        ),
        contains('table:ZzzCtl.routes.stash'),
      );
      // 复审 M6c / M6d：撤销回执式的表（值是 JSON 载荷 / 载荷的表）。
      expect(
        shapes('final Map<String, Object?> _ledger = <String, Object?>{};\n'),
        contains('table:_ledger'),
      );
      expect(
        shapes(
          'final Map<String, Map<String, Object?>> _ledger =\n'
          '    <String, Map<String, Object?>>{};\n',
        ),
        contains('table:_ledger'),
      );
    });

    test('承载形态：走类型的、不是进程内对象的不命中', () {
      expect(shapes('class A {\n  final ProcessLocalId id;\n}\n'), isEmpty);
      expect(
        shapes('class A {\n  final ProcessLocalId? taskId;\n}\n'),
        isEmpty,
      );
      expect(
        shapes(
          "final ProcessLocalTable<Item> _items = ProcessLocalTable<Item>('r');\n",
        ),
        isEmpty,
      );
      expect(
        shapes(
          'final Expando<ProcessLocalId> _ids = Expando<ProcessLocalId>();\n',
        ),
        isEmpty,
      );
      // 函数里的局部变量（一次调用内的汇总）、参数、JSON 载荷、const 目录。
      expect(
        shapes(
          'Map<String, Object?> wire(Row row) {\n'
          '  final String id = row.key;\n'
          '  final Map<String, int> counts = <String, int>{};\n'
          '  return <String, Object?>{};\n'
          '}\n',
        ),
        isEmpty,
      );
      expect(
        shapes('class A {\n  Map<String, Object?>? result;\n}\n'),
        isEmpty,
      );
      expect(
        shapes('class A {\n  final Map<String, Object?> payload;\n}\n'),
        isEmpty,
      );
      expect(
        shapes(
          'const Map<String, HomeTab> kNames = <String, HomeTab>{};\n'
          'final Map<String, HomeTab> _names = const <String, HomeTab>{};\n',
        ),
        isEmpty,
      );
      expect(
        shapes('class A {\n  final String kind;\n  int done = 0;\n}\n'),
        isEmpty,
      );
      // 操作层之外：只问成员 / 顶层的、值是对象的表。
      expect(
        shapes(
          'class A {\n'
          '  final String id;\n'
          '  final Map<String, int> _counts = <String, int>{};\n'
          '  final Map<String, Future<void>> _chains = <String, Future<void>>{};\n'
          '  final Map<String, FooTask> _byId = <String, FooTask>{};\n'
          '}\n',
          ops: false,
        ),
        <String>['table:A._byId'],
      );
    });
  });

  group('扫描面按可达性定', () {
    test('操作层传递可达的文件都在面内（import / export / part）', () {
      final Set<String> surface = _surface(sources);
      expect(
        sources.keys.where(_isOpsLayer).length,
        greaterThan(50),
        reason: '没扫到操作层源码',
      );
      // 操作层目录之外的进程内登记表（由操作层路由读）。
      expect(
        surface,
        containsAll(<String>[
          'lib/src/settings/settings_cli_tasks.dart',
          'lib/src/media/manga/audio/manga_audio_package_tasks.dart',
          'lib/src/media/video/video_playback_remote.dart',
          '../packages/fushi_engine/lib/media/discovery/discovery_download_queue.dart',
          // 经 `package:fushi_cli/fushi_cli.dart` 的 export 展开。
          _definingFile,
        ]),
      );
      expect(surface.length, lessThan(sources.length), reason: '面不是全仓');
      // 操作层只间接依赖的文件（经 AI 会话才用到的 wire adapter）：旧的「只认直接
      // import」扫描面漏的正是这一类。
      expect(
        surface,
        containsAll(<String>[
          '../packages/fushi_engine/lib/ai/wire/anthropic_wire_adapter.dart',
          '../packages/fushi_engine/lib/ai/wire/gemini_wire_adapter.dart',
          '../packages/fushi_engine/lib/ai/wire/openai_wire_adapter.dart',
        ]),
      );
    });

    test('新文件被操作层传递 import 到就进面；没人 import 的不在面内（如实）', () {
      const String route = 'lib/src/ops/ctl_zzz_routes.dart';
      const String registry = 'lib/src/media/foo/foo_tasks.dart';
      final Map<String, String> orphan = <String, String>{
        ...sources,
        registry: 'class FooTasks {}\n',
      };
      expect(_surface(orphan), isNot(contains(registry)));
      final Map<String, String> wired = <String, String>{
        ...orphan,
        route: "import 'package:fushi/src/media/foo/foo_tasks.dart';\n",
      };
      expect(_surface(wired), contains(registry));
      // 经桶文件 export 出来的也算。
      final Map<String, String> barrel = <String, String>{
        ...orphan,
        'lib/src/media/foo/foo.dart': "export 'foo_tasks.dart';\n",
        route: "import '../media/foo/foo.dart';\n",
      };
      expect(_surface(barrel), contains(registry));
      // 隔两跳 import（操作层 → 中间层 → 登记表）的也在面内：代码往下拆一层不该
      // 让它从扫描面里消失。
      final Map<String, String> indirect = <String, String>{
        ...orphan,
        'lib/src/media/foo/foo_service.dart':
            "import 'foo_tasks.dart';\nclass FooService {}\n",
        route: "import 'package:fushi/src/media/foo/foo_service.dart';\n",
      };
      expect(_surface(indirect), contains(registry));
    });
  });

  group('全扫描面', () {
    test('没有来历不明的发号动作 / id 字段 / 表（登记不许过期）', () {
      final List<String> problems = _problems(sources);
      expect(
        problems,
        isEmpty,
        reason:
            '只活在进程内存里、id 会出进程的对象：登记进 ProcessLocalTable'
            '（packages/fushi_cli/lib/src/process_local_id.dart），记录的 id 字段用 '
            'ProcessLocalId。确实不是进程内发的对外 id 的，在 '
            'test/ops/process_local_id_guard_registry.dart 里登记来源：\n'
            '${problems.join('\n')}',
      );
    });

    // 复审做过的变异：每一种都必须让守卫变红。
    const String dictPath = 'lib/src/ops/ctl_dictionary_routes.dart';
    const String newOps = 'lib/src/ops/ctl_zzz_routes.dart';
    const String dictClass = 'class _CtlDictionaryUpdateJobs {\n';
    const String dictId = "'id': id.value,";

    void expectRed(String name, Map<String, String> overrides, String needle) {
      expect(
        problemsWith(overrides),
        anyElement(contains(needle)),
        reason: '$name 应该红',
      );
    }

    test('变异 M1 / M2 / M2b：词典任务 id 改回自己数的', () {
      final String dict = real(dictPath);
      expectRed('M1 计数器换个不带 Id 的名字', <String, String>{
        dictPath: mutate(
          mutate(dict, dictClass, '$dictClass  int _next = 1;\n'),
          dictId,
          "'id': _next++,",
        ),
      }, '$dictPath:');
      expectRed('M2 原样改回 _nextId', <String, String>{
        dictPath: mutate(
          mutate(dict, dictClass, '$dictClass  int _nextId = 1;\n'),
          dictId,
          "'id': _nextId++,",
        ),
      }, '_nextId');
      expectRed('M2b 没有计数器字段，按表长发号', <String, String>{
        dictPath: mutate(dict, dictId, r"'id': 'dict${_runs.length + 1}',"),
      }, 'collection length');
    });

    test('变异 M11：已登记的计数器在同一个声明里多出一种 / 一处用法', () {
      // 复审 nit：键不带规则时，「只防过期回调」登记过的代次在同一个方法里被拿去拼
      // id，键与已登记的完全相同，守卫不红。
      const String session = 'lib/src/ops/ctl_ai_download_session.dart';
      const String cancel = '  void _cancel() {\n    _generation++;\n';
      expectRed('M11 代次拼进字符串', <String, String>{
        session: mutate(
          real(session),
          cancel,
          "$cancel    _stage = 'cancel-\$_generation';\n",
        ),
      }, 'CtlMediaAcquisitionSession._cancel:_generation(interpolated)');
      expectRed('M11 代次当 id', <String, String>{
        session: mutate(
          real(session),
          cancel,
          '$cancel    final int requestId = _generation;\n',
        ),
      }, 'CtlMediaAcquisitionSession._cancel:_generation(id)');
      // 已按「拼进调试日志」登记过的，同一个声明里再拼一处是新的一处。
      const String gal = 'lib/src/lookup/gal_attached_text_controller.dart';
      const String logLine = "        'textGeneration=\$_textGeneration '\n";
      expectRed('M11 同声明第二处拼串', <String, String>{
        gal: mutate(
          real(gal),
          logLine,
          "$logLine        'id=g\$_textGeneration '\n",
        ),
      }, '_logCalibrationState:_textGeneration(interpolated #2)');
    });

    test('变异 M3：操作层目录之外新写一张按字符串键的登记表 + 计数器', () {
      const String registry = 'lib/src/media/foo/foo_tasks.dart';
      final Map<String, String> files = <String, String>{
        registry: r'''
class FooTask {
  FooTask(this.id);
  final String id;
}

class FooTasks {
  int _next = 0;
  final Map<String, FooTask> _byId = <String, FooTask>{};
  FooTask start() => _byId['f${++_next}'] = FooTask('f$_next');
}
''',
        newOps: "import 'package:fushi/src/media/foo/foo_tasks.dart';\n",
      };
      final List<String> problems = problemsWith(files);
      expect(problems, anyElement(contains('FooTasks._byId')));
      expect(problems, anyElement(contains('counter interpolated')));
    });

    test('变异 M10：操作层目录之外的现有登记表整个退回 String id + 自写计数器', () {
      const String path = 'lib/src/settings/settings_cli_tasks.dart';
      expect(_surface(sources), contains(path));
      // 不再提到 ProcessLocalId / ProcessLocalTable 的版本：照样在面内。
      for (final String mint in <String>[
        r"'st${++_n}'",
        r"'st${_tasks.length + 1}'",
      ]) {
        expectRed('M10 $mint', <String, String>{
          path:
              '''
class SettingsCliTask {
  SettingsCliTask(this.id);
  final String id;
}

class SettingsCliTaskRegistry {
  int _n = 0;
  final List<SettingsCliTask> _tasks = <SettingsCliTask>[];

  SettingsCliTask? byId(String id) {
    for (final SettingsCliTask task in _tasks) {
      if (task.id == id) return task;
    }
    return null;
  }

  SettingsCliTask start() {
    final SettingsCliTask task = SettingsCliTask($mint);
    _tasks.add(task);
    return task;
  }
}
''',
        }, '$path:');
      }
      // 拆成两句（先自加、再拼）的也红。
      expectRed('M10 拆成两句', <String, String>{
        path: r'''
class SettingsCliTaskRegistry {
  int _n = 0;
  String mint() {
    _n = _n + 1;
    return 'st$_n';
  }
}
''',
      }, '$path:');
    });

    test('变异 M4：操作层 List 登记 + 字段不叫 id + 自加发号', () {
      expectRed('M4', <String, String>{
        newOps: r'''
class ZzzJob {
  ZzzJob(this.token);
  final String token;
}

class ZzzJobs {
  int _next = 0;
  final List<ZzzJob> _jobs = <ZzzJob>[];
  ZzzJob start() {
    _next = _next + 1;
    final ZzzJob job = ZzzJob('z$_next');
    _jobs.add(job);
    return job;
  }
}
''',
      }, '$newOps:');
    });

    test('变异 M5：操作层自己包一层 id 类型', () {
      expectRed('M5', <String, String>{
        newOps: '''
extension type ZzzId(String value) {}

class ZzzJob {
  ZzzJob(this.id);
  final ZzzId id;
}

class ZzzJobs {
  int _next = 0;
  final Map<ZzzId, ZzzJob> _byId = <ZzzId, ZzzJob>{};
}
''',
      }, 'ZzzJob.id');
    });

    test('变异 M6 / M6b：闭包捕获的表在非 List 构建函数 / 类方法里', () {
      expectRed('M6', <String, String>{
        newOps: r'''
CtlRoute buildZzzRoute(OpContext context) {
  int next = 0;
  final Map<String, Item> stash = <String, Item>{};
  return CtlRoute.get('/x', (CtlCall call) async {
    stash['z${++next}'] = Item();
    return null;
  });
}
''',
      }, 'buildZzzRoute.stash');
      expectRed('M6 自增被当值用', <String, String>{
        newOps: r'''
Object? handle(Map<String, Item> stash, Counter c) {
  stash['z${++c.next}'] = Item();
  return null;
}
''',
      }, 'increment used as a value');
      expectRed('M6b', <String, String>{
        newOps: '''
class ZzzCtl {
  List<CtlRoute> routes() {
    int next = 0;
    final Map<String, Item> stash = <String, Item>{};
    return <CtlRoute>[];
  }
}
''',
      }, 'ZzzCtl.routes.stash');
    });

    test('变异 M6c / M6d / M6e：载荷值的表、载荷的表、按下标发号的 List', () {
      expectRed('M6c', <String, String>{
        newOps: r'''
int _n = 0;
final Map<String, Object?> _ledger = <String, Object?>{};
String stash(Object? undo) {
  _n = _n + 1;
  _ledger['vo$_n'] = undo;
  return 'vo$_n';
}
''',
      }, '_ledger');
      expectRed('M6d', <String, String>{
        newOps: '''
final Map<String, Map<String, Object?>> _ledger = <String, Map<String, Object?>>{};
''',
      }, '_ledger');
      expectRed('M6e', <String, String>{
        newOps: r'''
final List<Item> _results = <Item>[];
String put(Item item) {
  _results.add(item);
  return 'r${_results.length}';
}
''',
      }, 'collection length');
    });
  });
}
