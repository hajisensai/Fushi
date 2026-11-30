import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/dart/element/type_system.dart';
import 'package:analyzer/error/error.dart';

import '../ledger/preferences_via_prefs_core.dart';
import '../ratchet.dart';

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
/// * `sql`——**不变式：求值后的 SQL 文本里，没有一个表引用（去掉 schema 限定与引号后的
///   表标识符）是 `preferences`。** 按最外层字符串表达式整串求值（相邻字面量、插值、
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
///   - 局部数据流：值来自装载状态的局部变量、局部函数，以及单文件库里的私有字段 /
///     getter / 方法 / 顶层变量与函数（初始化式、赋值右边、返回值里读到了装载状态——
///     闭包体除外），本身也是来源：流进它们的那次读取不算，读它们的每一处算。闭包体里
///     的读取就地计数（`select((m) => m.isInitialised)`、`ready: () => …`）。集合
///     字面量、条件式、调用实参里的读取都算「值来自装载状态」。
///   - **靠异常问也是问**（不变式：在 `try` 里读一个「没就绪就抛」的访问器、并且有
///     `catch` 接得住那个失败，就是一处「没就绪走另一条路」）。「没就绪就抛」的访问器
///     按元素上的 `@throwsUntilLoaded` 认（fushi_core 的 `ThrowsUntilLoaded`，同样按注解
///     常量的静态类型与声明库认），它抛的失败类型是同一个库里的 `PrefsNotLoadedError`；
///     改不了源码的外部访问器只有一个实例登记在规则里：riverpod 的
///     `ProviderScope.containerOf`（取不到宿主抛 `StateError`）。局部数据流同样传播：
///     局部函数与单文件库里的私有成员，体里有一次没被自己的 `try` 接住的这类访问，本身
///     就是这类访问器（失败类型随之传过去）。「接得住」按类型系统判：`catch` 子句没有
///     `on`，或失败类型是 `on` 类型的子类型（`Object` / `Error` / `StateError` / 专用
///     类型都算，无关类型不算）；每次访问只计在最内层接得住它的 `try` 上。
///   - 宿主缺席的另一种问法：按祖先探一下有没有 riverpod 的 `ProviderScope` /
///     `UncontrolledProviderScope`（`BuildContext` 的
///     `getElementForInheritedWidgetOfExactType` / `dependOnInheritedWidgetOfExactType` /
///     `getInheritedWidgetOfExactType` / `findAncestorWidgetOfExactType`，类型实参解析到
///     riverpod 的那两个类）的，每次探计一处。
/// * `unmarked-thrower`——**不变式：直接抛 `PrefsNotLoadedError` 的成员都带
///   `@throwsUntilLoaded`。** 按抛出表达式的静态类型认（是 `PrefsNotLoadedError` 或它的
///   子类型）；经局部函数 / 单文件库私有成员抛的，算在把它带出去的那个不做传播的成员上；
///   被同一函数里接得住的 `try` 接住的不算。标记集合因此由抛出类型闭合，不靠手写名单。
///
/// 管不到的（写在这里，靠行为测试守）：表名本身运行期才知道（`'FROM $table'`）、
/// `TableUpdateQuery.onTableName` 这类按字符串点名的 drift API；跨库的转发——公开成员
/// 读了装载状态，体里那次读取就地计一处，但别的库对这个公开成员的读取看不到（需要它
/// 对外暴露时加 `@loadState`，读它的地方就都计）；多文件库（有 `part`）里的私有成员
/// 不做传播，体里的读取就地计；注入的闭包（构造参数传进来的 `bool Function()`）在
/// 调用方计一处、被调方看不到；没有带 `@loadState` 的新装载状态字段（新来源须标记）；
/// 「没就绪就抛」只认带 `@throwsUntilLoaded` 的元素与它的局部派生——别的库里转读了
/// 带标记访问器的公开成员（`AppModel` 上成百个 `bool get x => prefsRepo.x` 一类的转发）
/// 不带标记，对它的 `try`/`catch` 看不到（`unmarked-thrower` 只要求**直接抛**的成员带
/// 标记），闭包体里的访问、`Future.catchError` / `runZonedGuarded` 这类不经 `catch`
/// 子句的接法也看不到；这些靠 `prefs_single_cache_guard_test` 的行为用例守（没装载就读
/// 抛的是专用类型、不被转成默认值）。库会话本身的 `DatabaseSession.isOpen` / `isClosed`
/// 是资源作用域的生命周期（登记被拒），不是装载状态，不标记；`AppModel` 只经带标记的
/// `isDatabaseReady` 对外暴露「这一代库开着没有」。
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

  /// 装载状态标记 `LoadState`、`ThrowsUntilLoaded` 与失败类型 `PrefsNotLoadedError` 的
  /// 声明库。
  static final Uri loadStateLibrary = Uri.parse(
    'package:fushi_core/src/prefs/load_state.dart',
  );

  /// 求值时代替运行期值的占位记号（源码里的 SQL 不会含 NUL）。
  static const String runtimeValue = '\u0000';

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
    return sitesIn(unit, repoRelativePath(context)!);
  }

  /// [unit]（仓库相对路径 [path]）里的全部命中，豁免前（不计数的位置已排除）。
  static List<RuleSite> sitesIn(CompilationUnit unit, String path) {
    final _FinalInitializers finals = _FinalInitializers();
    unit.accept(finals);
    final _LoadStateFlow flow = _LoadStateFlow.of(unit);
    final _ThrowFlow throws = _ThrowFlow.of(unit);
    final _Collector collector = _Collector(path, finals.map, flow, throws);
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
      _SqlTables(_sqlTokens(text)).count();
}

// ── sql：SQL 词法 ───────────────────────────────────────────────────────────

enum _Tok { ident, placeholder, dot, comma, open, close, other }

final class _SqlToken {
  const _SqlToken(this.kind, this.text);

  final _Tok kind;

  /// 标识符去掉引号后的原文（关键字比较时转大写）。
  final String text;

  String get upper => text.toUpperCase();
}

final RegExp _sqlLexeme = RegExp(
  r"\s+|--[^\n]*|/\*[\s\S]*?\*/|'(?:[^']|'')*'?|"
  r'"(?:[^"]|"")*"?|`[^`]*`?|\[[^\]]*\]?|\u0000|[A-Za-z_$][\w$]*|\d+|[\s\S]',
);

List<_SqlToken> _sqlTokens(String text) {
  final List<_SqlToken> out = <_SqlToken>[];
  for (final RegExpMatch m in _sqlLexeme.allMatches(text)) {
    final String s = m[0]!;
    final String c = s[0];
    if (s.trim().isEmpty || s.startsWith('--') || s.startsWith('/*')) continue;
    if (c == "'") continue; // 字符串字面量：里面的词不是表引用。
    if (c == '"' || c == '`' || c == '[') {
      final String close = c == '[' ? ']' : c;
      final String body = s.length >= 2 && s.endsWith(close)
          ? s.substring(1, s.length - 1)
          : s.substring(1);
      out.add(_SqlToken(_Tok.ident, body));
    } else if (s == PreferencesViaPrefsCoreRule.runtimeValue) {
      out.add(const _SqlToken(_Tok.placeholder, ''));
    } else if (RegExp(r'^[A-Za-z_$]').hasMatch(s)) {
      out.add(_SqlToken(_Tok.ident, s));
    } else {
      out.add(
        _SqlToken(switch (s) {
          '.' => _Tok.dot,
          ',' => _Tok.comma,
          '(' => _Tok.open,
          ')' => _Tok.close,
          _ => _Tok.other,
        }, s),
      );
    }
  }
  return out;
}

/// 在词法单元上找表引用：表关键字后面读一个（`FROM` 后面按逗号读一串）表引用，
/// 表引用 = 可选 schema 限定（标识符或占位后跟 `.`）+ 表标识符 + 可选别名。
final class _SqlTables {
  _SqlTables(this.tokens);

  final List<_SqlToken> tokens;

  static const Set<String> _aliasStops = <String>{
    'WHERE', 'JOIN', 'LEFT', 'RIGHT', 'INNER', 'OUTER', 'CROSS', 'FULL', //
    'NATURAL', 'ON', 'USING', 'GROUP', 'ORDER', 'LIMIT', 'UNION', 'EXCEPT',
    'INTERSECT', 'SET', 'VALUES', 'SELECT', 'DEFAULT', 'AS', 'HAVING',
    'WINDOW', 'RETURNING', 'ADD', 'RENAME', 'DROP', 'INDEXED', 'NOT', 'DO',
  };

  int count() {
    int n = 0;
    bool indexOrTrigger = false;
    for (int i = 0; i < tokens.length; i++) {
      final _SqlToken t = tokens[i];
      if (t.text == ';') indexOrTrigger = false;
      if (t.kind != _Tok.ident) continue;
      final String k = t.upper;
      if (k == 'INDEX' || k == 'TRIGGER') indexOrTrigger = true;
      if (k == 'FROM') {
        n += _tableList(i + 1);
      } else if (k == 'JOIN' || k == 'INTO') {
        n += _isPreferences(i + 1) ? 1 : 0;
      } else if (k == 'UPDATE') {
        int j = i + 1;
        if (_word(j) == 'OR') j += 2;
        // 触发器的 `AFTER UPDATE ON t` / `UPDATE OF col ON t` 由 ON 计。
        if (_word(j) != 'ON' && _word(j) != 'OF') {
          n += _isPreferences(j) ? 1 : 0;
        }
      } else if (k == 'TABLE') {
        int j = i + 1;
        if (_word(j) == 'IF') {
          j += 1;
          if (_word(j) == 'NOT') j += 1;
          if (_word(j) == 'EXISTS') j += 1;
        }
        n += _isPreferences(j) ? 1 : 0;
      } else if (k == 'TO' && i > 0 && tokens[i - 1].upper == 'RENAME') {
        n += _isPreferences(i + 1) ? 1 : 0;
      } else if (k == 'ON' && indexOrTrigger) {
        n += _isPreferences(i + 1) ? 1 : 0;
      }
    }
    return n;
  }

  String? _word(int i) => i < tokens.length && tokens[i].kind == _Tok.ident
      ? tokens[i].upper
      : null;

  /// `FROM` 后面的表列表：逗号分隔，每项一个表引用或子查询。
  int _tableList(int start) {
    int n = 0;
    int i = start;
    while (i < tokens.length) {
      if (tokens[i].kind == _Tok.open) {
        i = _skipParens(i);
      } else {
        if (_isPreferences(i)) n++;
        i = _afterTableRef(i);
      }
      // 别名：`AS x` 或紧跟的一个非关键字标识符。
      if (_word(i) == 'AS') i += 2;
      if (i < tokens.length &&
          (tokens[i].kind == _Tok.ident &&
                  !_aliasStops.contains(tokens[i].upper) ||
              tokens[i].kind == _Tok.placeholder)) {
        i++;
      }
      if (i < tokens.length && tokens[i].kind == _Tok.comma) {
        i++;
        continue;
      }
      break;
    }
    return n;
  }

  int _skipParens(int open) {
    int depth = 0;
    for (int i = open; i < tokens.length; i++) {
      if (tokens[i].kind == _Tok.open) depth++;
      if (tokens[i].kind == _Tok.close && --depth == 0) return i + 1;
    }
    return tokens.length;
  }

  /// [i] 起的表引用结束后的下标（`schema . table` 或 `table`）。
  int _afterTableRef(int i) {
    if (i + 2 < tokens.length &&
        _isName(tokens[i]) &&
        tokens[i + 1].kind == _Tok.dot &&
        _isName(tokens[i + 2])) {
      return i + 3;
    }
    return i < tokens.length && _isName(tokens[i]) ? i + 1 : i;
  }

  static bool _isName(_SqlToken t) =>
      t.kind == _Tok.ident || t.kind == _Tok.placeholder;

  /// [i] 起的表引用的表标识符是不是 `preferences`。
  bool _isPreferences(int i) {
    final int end = _afterTableRef(i);
    if (end == i) return false;
    final _SqlToken table = tokens[end - 1];
    return table.kind == _Tok.ident &&
        table.text.toLowerCase() == 'preferences';
  }
}

// ── ready-check：装载状态的局部数据流 ─────────────────────────────────────

/// [element] 上类名为 [marker] 的 fushi_core 标记注解的类型（注解常量的静态类型按类名与
/// 声明库认）；没有 = null。显式 getter 的标记在 getter 上，字段的标记在字段上：两边都看。
InterfaceType? _markerOn(Element? element, String marker) {
  final List<Element?> candidates = <Element?>[
    element,
    if (element is PropertyAccessorElement) element.variable,
    if (element is PropertyInducingElement) element.getter,
  ];
  for (final Element? e in candidates) {
    if (e == null) continue;
    for (final ElementAnnotation a in e.metadata.annotations) {
      final DartType? type = a.computeConstantValue()?.type;
      if (type is InterfaceType &&
          type.element.name == marker &&
          type.element.library.uri ==
              PreferencesViaPrefsCoreRule.loadStateLibrary) {
        return type;
      }
    }
  }
  return null;
}

/// [element] 带不带 `@loadState`（fushi_core 的 `LoadState`）。
bool _hasLoadState(Element? element) => _markerOn(element, 'LoadState') != null;

/// [element] 带 `@throwsUntilLoaded` 时它抛的失败类型（标记声明库里的
/// `PrefsNotLoadedError`）；不带 = null。
DartType? _throwsUntilLoaded(Element? element) {
  final InterfaceType? marker = _markerOn(element, 'ThrowsUntilLoaded');
  if (marker == null) return null;
  final LibraryElement library = marker.element.library;
  return library.getClass('PrefsNotLoadedError')?.thisType ??
      library.typeProvider.objectType;
}

/// [type] 是不是 fushi_core 的 `PrefsNotLoadedError`（或它的子类型）。
bool _isPrefsNotLoaded(DartType? type) {
  if (type is! InterfaceType) return false;
  bool named(InterfaceType t) =>
      t.element.name == 'PrefsNotLoadedError' &&
      t.element.library.uri == PreferencesViaPrefsCoreRule.loadStateLibrary;
  return named(type) || type.allSupertypes.any(named);
}

/// 引用 / 声明归一：getter / setter 归到它们的变量，别的原样。
Element? _canon(Element? element) =>
    element is PropertyAccessorElement ? element.variable : element;

/// 一个编译单元里由装载状态派生出来的局部值（见规则文档 ready-check）。
final class _LoadStateFlow {
  _LoadStateFlow._(this.propagatePrivate);

  /// 单文件库（没有 `part` / `part of`）才对私有成员做传播。
  final bool propagatePrivate;

  final Set<Element> derived = <Element>{};

  static _LoadStateFlow of(CompilationUnit unit) {
    final bool multiUnit = unit.directives.any(
      (Directive d) => d is PartDirective || d is PartOfDirective,
    );
    final _LoadStateFlow flow = _LoadStateFlow._(!multiUnit);
    final _FlowTargets targets = _FlowTargets();
    unit.accept(targets);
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

  /// [target] 能不能当传播目标：局部变量 / 局部函数恒可以；私有成员与私有顶层声明
  /// 只在单文件库里可以（多文件库里别的 part 看不到这次传播）。
  bool _propagates(Element target) {
    if (target is LocalVariableElement || target is LocalFunctionElement) {
      return true;
    }
    if (target is FormalParameterElement) return false;
    final String? name = target.name;
    return propagatePrivate && name != null && name.startsWith('_');
  }

  /// [node] 是不是装载状态的一次读取（来源或派生值；写、非空或抛不算）。
  bool isObservation(SimpleIdentifier node) {
    final Element? element = node.element;
    final Element? canon = _canon(element);
    final bool source = _hasLoadState(element);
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
      return identical(child, parent.target) ||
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
class _FlowTargets extends RecursiveAstVisitor<void> {
  final List<(Element, AstNode)> items = <(Element, AstNode)>[];

  void _add(Element? target, AstNode expr) {
    final Element? canon = _canon(target);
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
class _Returns extends RecursiveAstVisitor<void> {
  final List<Expression> values = <Expression>[];

  @override
  void visitFunctionExpression(FunctionExpression node) {}

  @override
  void visitReturnStatement(ReturnStatement node) {
    final Expression? e = node.expression;
    if (e != null) values.add(e);
  }
}

class _Finder extends RecursiveAstVisitor<void> {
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

/// 本文件里声明的 final（非 late、非 const）变量 → 初始化式：数据流上它的值就是这个
/// 表达式（const 变量直接取常量值，不走这里）。
class _FinalInitializers extends RecursiveAstVisitor<void> {
  final Map<Element, Expression> map = <Element, Expression>{};

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    final Element? element = node.declaredFragment?.element;
    final Expression? init = node.initializer;
    if (element is VariableElement &&
        init != null &&
        element.isFinal &&
        !element.isLate &&
        !element.isConst) {
      map[element] = init;
    }
    super.visitVariableDeclaration(node);
  }
}

class _Collector extends RecursiveAstVisitor<void> {
  _Collector(this.path, this.finals, this.flow, this.throws);

  final String path;
  final Map<Element, Expression> finals;
  final _LoadStateFlow flow;
  final _ThrowFlow throws;
  final List<RuleSite> sites = <RuleSite>[];

  void _add(AstNode node, String kind, String detail) {
    if (PreferencesViaPrefsCore.ledger.isUncounted(path, kind)) return;
    sites.add(RuleSite(node, kind, detail));
  }

  @override
  void visitComment(Comment node) {}

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    _checkThrowingAccess(node);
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
    final Element? canon = _canon(element);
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
        return _hasLoadState(p.declaredFragment?.element);
      }
      if (p is FunctionDeclaration && p.parent is CompilationUnit) {
        return _hasLoadState(p.declaredFragment?.element);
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

  /// 「没就绪就抛」的访问被同一函数里接得住的 `try` 接住 = 靠异常问了一次装载状态；
  /// 经局部派生的直接抛出者把失败带出不做传播的成员 = 那个成员必须带标记。
  void _checkThrowingAccess(SimpleIdentifier node) {
    final DartType? failure = throws.failureOf(node);
    if (failure != null && throws.escape(node, failure) is TryStatement) {
      _add(
        node,
        PreferencesViaPrefsCore.readyCheck,
        'catching the not-loaded failure to take another path serves defaults '
        'as if they were user settings; read after loading instead',
      );
    }
    final DartType? thrown = throws.directFailureOf(node);
    if (thrown != null) _checkUnmarked(node, thrown);
  }

  @override
  void visitThrowExpression(ThrowExpression node) {
    final DartType? type = node.expression.staticType;
    if (type != null && _isPrefsNotLoaded(type)) _checkUnmarked(node, type);
    super.visitThrowExpression(node);
  }

  /// [site] 抛出的 [failure] 没被接住、带出了一个不做传播的成员，而它没带
  /// `@throwsUntilLoaded`：记一处 `unmarked-thrower`。
  void _checkUnmarked(AstNode site, DartType failure) {
    final AstNode at = throws.escape(site, failure);
    if (at is! FunctionBody) return;
    final Element? owner = _ThrowFlow.declarationOf(at);
    if (owner == null || throws.propagates(owner)) return;
    if (_throwsUntilLoaded(owner) != null) return;
    _add(
      site,
      PreferencesViaPrefsCore.unmarkedThrower,
      'a member that throws PrefsNotLoadedError must carry @throwsUntilLoaded '
      'so that callers catching it are recognised',
    );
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
    if (_isConcat(node)) _sqlRoot(node);
    super.visitBinaryExpression(node);
  }

  /// [node] 是最外层的字符串表达式时，整串求值后切词计数一次；它的片段（相邻字面量的
  /// 一段、插值里的表达式、`+` 的操作数）不是最外层，不会再算。
  void _sqlRoot(Expression node) {
    AstNode? parent = node.parent;
    while (parent is ParenthesizedExpression) {
      parent = parent.parent;
    }
    if (parent is AdjacentStrings ||
        parent is InterpolationExpression ||
        (parent is BinaryExpression && _isConcat(parent))) {
      return;
    }
    final int n = PreferencesViaPrefsCoreRule.preferencesTableRefs(
      _text(node, <Element>{}),
    );
    for (int i = 0; i < n; i++) {
      _add(
        node,
        PreferencesViaPrefsCore.sql,
        'raw SQL on the preferences table bypasses the preference cache',
      );
    }
  }

  static bool _isConcat(BinaryExpression node) =>
      node.operator.lexeme == '+' &&
      (node.staticType?.isDartCoreString ?? false);

  /// [node] 求值后的字符串；运行期才知道的部分换成占位记号。
  String _text(Expression node, Set<Element> visiting) {
    final Expression e = node.unParenthesized;
    if (e is SimpleStringLiteral) return e.value;
    if (e is AdjacentStrings) {
      return <String>[
        for (final StringLiteral s in e.strings) _text(s, visiting),
      ].join();
    }
    if (e is StringInterpolation) {
      return <String>[
        for (final InterpolationElement part in e.elements)
          switch (part) {
            InterpolationString() => part.value,
            InterpolationExpression() => _text(part.expression, visiting),
          },
      ].join();
    }
    if (e is BinaryExpression && _isConcat(e)) {
      return _text(e.leftOperand, visiting) + _text(e.rightOperand, visiting);
    }
    return _variableText(e, visiting) ??
        PreferencesViaPrefsCoreRule.runtimeValue;
  }

  /// [e] 引用的变量的字符串值：const 取常量值，本文件里有初始化式的 final 取初始化式
  /// 求值的结果。别的（参数、可变变量、调用……）返回 null。
  String? _variableText(Expression e, Set<Element> visiting) {
    final Element? referenced = switch (e) {
      Identifier() => e.element,
      PropertyAccess() => e.propertyName.element,
      _ => null,
    };
    final Element? variable = referenced is PropertyAccessorElement
        ? referenced.variable
        : referenced;
    if (variable is! VariableElement) return null;
    if (variable.isConst) {
      return variable.computeConstantValue()?.toStringValue();
    }
    final Expression? init = finals[variable];
    if (init == null || !visiting.add(variable)) return null;
    try {
      return _text(init, visiting);
    } finally {
      visiting.remove(variable);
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

/// riverpod 的库（`ProviderScope` 系列只认从这里解析到的）。
bool _isRiverpodLibrary(Uri uri) =>
    uri.isScheme('package') &&
    uri.pathSegments.isNotEmpty &&
    const <String>{
      'riverpod',
      'flutter_riverpod',
      'hooks_riverpod',
    }.contains(uri.pathSegments.first);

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
          _isRiverpodLibrary(element.library.uri)) {
        return true;
      }
    }
    return false;
  }
}

// ── ready-check：靠异常问（「没就绪就抛」的访问与接住它的 try） ─────────────────

/// 一个编译单元里「没就绪就抛」的访问（见规则文档 ready-check / unmarked-thrower）。
///
/// 两条派生，同一套局部数据流（局部函数、单文件库里的私有成员；闭包体不算——闭包不在
/// 这里执行）：
/// * [derived]：体里有一次没被自己接住的「没就绪就抛」访问（带 `@throwsUntilLoaded` 的
///   元素、外部登记的 `ProviderScope.containerOf`、已派生的成员）或直接抛出 → 本身就是
///   这类访问器。
/// * [directThrowers]：体里有一次没被自己接住的 `throw PrefsNotLoadedError`（或调了已派生
///   的直接抛出者）→ 把它带出去的非私有成员须带标记。
final class _ThrowFlow {
  _ThrowFlow._(this.propagatePrivate, this.typeSystem, this.stateError);

  /// 单文件库（没有 `part` / `part of`）才对私有成员做传播。
  final bool propagatePrivate;

  final TypeSystem? typeSystem;

  /// `dart:core` 的 `StateError`（外部登记实例 `ProviderScope.containerOf` 的失败类型）。
  final DartType? stateError;

  final Map<Element, DartType> derived = <Element, DartType>{};
  final Map<Element, DartType> directThrowers = <Element, DartType>{};

  static _ThrowFlow of(CompilationUnit unit) {
    final bool multiUnit = unit.directives.any(
      (Directive d) => d is PartDirective || d is PartOfDirective,
    );
    final LibraryElement? library = unit.declaredFragment?.element;
    final InterfaceType? object = library?.typeProvider.objectType;
    final _ThrowFlow flow = _ThrowFlow._(
      !multiUnit,
      library?.typeSystem,
      // 找不到 StateError（精简的 SDK）时按 Object 算：只有 catch-all / on Object 接得住。
      object?.element.library.getClass('StateError')?.thisType ?? object,
    );
    final _Executables executables = _Executables();
    unit.accept(executables);
    final List<(Element, FunctionBody)> targets = <(Element, FunctionBody)>[
      for (final (Element, FunctionBody) e in executables.items)
        if (flow.propagates(e.$1)) e,
    ];
    bool changed = true;
    while (changed) {
      changed = false;
      for (final (Element, FunctionBody) t in targets) {
        final _BodySites sites = _BodySites(flow);
        t.$2.accept(sites);
        for (final (AstNode, DartType, bool) site in sites.sites) {
          // 直接抛出者同时也是「没就绪就抛」的访问器。
          final List<Map<Element, DartType>> into = <Map<Element, DartType>>[
            flow.derived,
            if (site.$3) flow.directThrowers,
          ];
          if (into.every((Map<Element, DartType> m) => m.containsKey(t.$1))) {
            continue;
          }
          if (!identical(flow.escape(site.$1, site.$2), t.$2)) continue;
          for (final Map<Element, DartType> m in into) {
            if (m.containsKey(t.$1)) continue;
            m[t.$1] = site.$2;
            changed = true;
          }
        }
      }
    }
    return flow;
  }

  /// [target] 能不能当传播目标：局部函数恒可以；私有成员与私有顶层函数只在单文件库里
  /// 可以（多文件库里别的 part 看不到这次传播）。
  bool propagates(Element target) {
    if (target is LocalFunctionElement) return true;
    if (target is FormalParameterElement || target is LocalVariableElement) {
      return false;
    }
    final String? name = target.name;
    return propagatePrivate && name != null && name.startsWith('_');
  }

  /// [node] 是不是一次「没就绪就抛」的访问；是的话返回它抛的失败类型。
  DartType? failureOf(SimpleIdentifier node) {
    if (!_isAccess(node)) return null;
    final Element? element = node.element;
    final DartType? marked = _throwsUntilLoaded(element);
    if (marked != null) return marked;
    if (_isContainerOf(element)) return stateError;
    return derived[_canon(element)];
  }

  /// [node] 是不是对一个直接抛出者（经局部派生）的访问；是的话返回失败类型。
  DartType? directFailureOf(SimpleIdentifier node) {
    if (!_isAccess(node)) return null;
    return directThrowers[_canon(node.element)];
  }

  /// 读（getter 语境）或调用；方法 / 函数的 tear-off 不算（没执行就不会抛）。
  static bool _isAccess(SimpleIdentifier node) {
    if (!node.inGetterContext()) return false;
    final Element? element = node.element;
    if (element is MethodElement ||
        element is TopLevelFunctionElement ||
        element is LocalFunctionElement) {
      final AstNode? parent = node.parent;
      return parent is MethodInvocation && identical(parent.methodName, node) ||
          parent is FunctionExpressionInvocation &&
              identical(parent.function, node);
    }
    return true;
  }

  /// riverpod 的 `ProviderScope.containerOf`（外部访问器，改不了源码加标记）。
  static bool _isContainerOf(Element? element) {
    if (element is! MethodElement || !element.isStatic) return false;
    final Element? owner = element.enclosingElement;
    return element.name == 'containerOf' &&
        owner is InterfaceElement &&
        owner.name == 'ProviderScope' &&
        _isRiverpodLibrary(element.library.uri);
  }

  /// 从 [site] 往外走：碰到接得住 [failure] 的 `try`（[site] 在它的 `try` 体里）就返回
  /// 那个 `try`；先碰到函数体就返回函数体（失败带出了这个函数）。
  AstNode escape(AstNode site, DartType failure) {
    AstNode child = site;
    for (AstNode? p = site.parent; p != null; p = p.parent) {
      if (p is FunctionBody) return p;
      if (p is TryStatement &&
          identical(p.body, child) &&
          p.catchClauses.any((CatchClause c) => _catches(c, failure))) {
        return p;
      }
      child = p;
    }
    return child;
  }

  /// [clause] 接不接得住 [failure]：没有 `on`，或失败类型是 `on` 类型的子类型。
  bool _catches(CatchClause clause, DartType failure) {
    final DartType? type = clause.exceptionType?.type;
    if (type == null) return true;
    final TypeSystem? system = typeSystem;
    if (system == null) return true;
    return system.isSubtypeOf(failure, type);
  }

  /// 函数体所属的声明元素：方法 / getter、顶层或局部函数、构造函数；闭包体归到最近的
  /// 外层声明（变量 / 字段的初始化式、方法、函数）。
  static Element? declarationOf(FunctionBody body) {
    for (AstNode? p = body.parent; p != null; p = p.parent) {
      if (p is MethodDeclaration) return p.declaredFragment?.element;
      if (p is ConstructorDeclaration) return p.declaredFragment?.element;
      if (p is FunctionDeclaration) return p.declaredFragment?.element;
      if (p is VariableDeclaration) return _canon(p.declaredFragment?.element);
    }
    return null;
  }
}

/// 一个编译单元里的具名函数体：方法 / getter、顶层与局部函数、构造函数。
class _Executables extends RecursiveAstVisitor<void> {
  final List<(Element, FunctionBody)> items = <(Element, FunctionBody)>[];

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    final Element? element = node.declaredFragment?.element;
    if (element != null) items.add((element, node.body));
    super.visitMethodDeclaration(node);
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    final Element? element = node.declaredFragment?.element;
    if (element != null) items.add((element, node.functionExpression.body));
    super.visitFunctionDeclaration(node);
  }
}

/// 一个函数体里（闭包与嵌套的局部函数声明除外——它们各自是传播目标）的抛出点：
/// `(节点, 失败类型, 是不是直接抛出)`。
class _BodySites extends RecursiveAstVisitor<void> {
  _BodySites(this.flow);

  final _ThrowFlow flow;
  final List<(AstNode, DartType, bool)> sites = <(AstNode, DartType, bool)>[];

  @override
  void visitFunctionExpression(FunctionExpression node) {}

  @override
  void visitFunctionDeclarationStatement(FunctionDeclarationStatement node) {}

  @override
  void visitThrowExpression(ThrowExpression node) {
    final DartType? type = node.expression.staticType;
    if (_isPrefsNotLoaded(type)) sites.add((node, type!, true));
    super.visitThrowExpression(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final DartType? failure = flow.failureOf(node);
    if (failure != null) sites.add((node, failure, false));
    final DartType? direct = flow.directFailureOf(node);
    if (direct != null) sites.add((node, direct, true));
  }
}
