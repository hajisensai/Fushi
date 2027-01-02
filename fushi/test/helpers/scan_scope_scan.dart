/// 「这个测试文件列了仓库里哪些目录」的静态盘点（`scan_scope_declaration_guard_test.dart`
/// 的判据）。纯 Dart，不 import flutter_test，守卫与盘点脚本共用同一份判据。
///
/// 为什么要它：选测（`tool/pre_push_check.dart`，PR CI 的 affected-tests 用同一份实现）
/// 按「测试源码里的路径字面量」挑测试，目录字面量下的文件多于预算（60 个）时不触发。扫大树
/// 的守卫原先靠 `docs/agent/fast-workflow.md` 里一张手写表兜底，表漏登记就选不中
/// （2026-12-02 `regex_declaration_body_guard_test.dart`）。现在扫描面由守卫在自己文件里用
/// `// tests-for-changes: <glob>` 声明，本判据找出「列了仓库目录、却没声明覆盖它」的测试。
///
/// **fail-closed**：被扫文件（测试与它经相对 import / export / part 可传递拉进来的本仓文件）
/// 里每一处「列目录」都要有结论——
/// - `<dir>.listSync(…)` / `<dir>.list(…)` / `Glob(<pattern>).listSync(…)`；
/// - `git ls-files`：任何含 `'ls-files'` 元素的列表字面量（`Process.run('git', [...])` 或
///   `git([...])` 这类 helper），`--` 之后 / 非 `-` 开头的元素当 pathspec，
///   `workingDirectory:` 定基准目录（不给即 `fushi/`）。
///
/// 接收者 / 路径按数据流求值（[_Val]）：追到仓库目录的记成 [DirectoryScan.root]；只追到临时
/// 目录来源（`Directory.systemTemp`、`createTemp*`）的不算扫描；**其余一律记成追不到**
/// （[DirectoryScan.root] 为 null），守卫要求它们进账本，不再默认放行。
///
/// 求值认的写法：字符串字面量 / 相邻字符串 / 插值 / `+`、`path` 包（任意前缀别名或不带前缀）
/// 的 `join` / `normalize` / `absolute` / `canonicalize` / `dirname`、`Directory(x)` /
/// `Directory.fromUri(Uri.directory|file(x))` / `File(x).parent`、`.path` / `.absolute` /
/// `.parent` / `.uri`、`Directory.current`（= 测试工作目录 `fushi/`）、`await`、级联、`as`、
/// `??`、三元；标识符追到：调用点实参（带着本调用点的绑定进函数体，块体 `return` 与表达式体都算）、
/// 集合方法回调形参与 `map(Directory.new)`、for-in（含 `await for`）的集合元素（列表 / 集合 /
/// map 的 `.values` / `.keys`、`where` / `toList` / `whereType`）、局部变量的初值与赋值（含
/// `late`）、类字段的初值 / 赋值 / `this.x` 构造形参在构造调用点的实参、类静态常量
/// （`R.lib`）、顶层常量 / getter / 函数（含 `import … as h` 的 `h.x`）。
library;

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

import '../../tool/tests_for_changes.dart' show globBody, kIcaseGlobMagic;
import 'ast_receiver.dart';

/// 按路径（仓库根相对、`/` 分隔）读文件原文；读不到返回 null。
typedef RepoSourceReader = String? Function(String repoPath);

/// 仓库目录视图：判断一个仓库根相对路径是不是真实存在的目录（`''` 是仓库根）。
typedef RepoDirProbe = bool Function(String repoPath);

/// 一处列目录：所在文件、行号、列的仓库目录（仓库根相对，`''` 为仓库根；追不到为 null）、
/// 是否递归、按模式列时的完整模式（`Glob` / `git ls-files` 的 pathspec，仓库根相对；
/// 列目录为 null）、模式是不是 git pathspec（它的 `*` 跨目录匹配）、写出根的路径字面量
/// 所在文件 origin（声明写在那里）。
typedef DirectoryScan = ({
  String file,
  int line,
  String? root,
  bool recursive,
  String? pattern,
  bool pathspec,
  String origin,
  bool filesOnly,
});

/// 一个测试文件 [testPath]（仓库根相对）连同它经相对 import / export / part（可传递）拉进来
/// 的本仓文件里的全部列目录。盘点整棵测试树时传同一个 [parsed]。
List<DirectoryScan> repoDirectoryScans(
  String testPath, {
  required RepoSourceReader read,
  required RepoDirProbe isDir,
  Map<String, CompilationUnit?>? parsed,
  ListingSummaries summaries = const <String, List<ListingSummary>>{},
}) {
  final Map<String, CompilationUnit?> cache =
      parsed ?? <String, CompilationUnit?>{};
  final (Map<String, CompilationUnit> units, bool truncated) = _closure(
    testPath,
    read,
    cache,
  );
  final List<DirectoryScan> scans =
      (_Resolver(units, isDir)
            ..summaries = summaries
            ..visibleLibs = summaries.isEmpty
                ? const <String>{}
                : _visibleLibs(units, read, cache))
          .scans();
  // 闭包大到截断：没读进来的文件里的列目录看不见，整体记一处追不到，不当成没有。
  if (truncated) {
    scans.add((
      file: testPath,
      line: 0,
      root: null,
      recursive: true,
      pattern: null,
      pathspec: false,
      origin: testPath,
      filesOnly: false,
    ));
  }
  return scans;
}

/// 程序 [units] 的命名空间里看得见的本仓库产品代码：各文件 `package:` 直接 import 的库，
/// 连同它们经 export / part 可传递带出来的文件（Dart 只把直接 import 的库与其 export 放进
/// 命名空间）。
Set<String> _visibleLibs(
  Map<String, CompilationUnit> units,
  RepoSourceReader read,
  Map<String, CompilationUnit?> cache,
) {
  final Set<String> out = <String>{};
  final List<String> queue = <String>[
    for (final MapEntry<String, CompilationUnit> e in units.entries)
      for (final (Directive d, String uri) in _directiveUris(e.value))
        if (d is ImportDirective && uri.startsWith('package:'))
          ?_repoPathOf(e.key, uri),
  ];
  while (queue.isNotEmpty) {
    final String path = queue.removeLast();
    if (!out.add(path)) continue;
    final CompilationUnit? unit = _parsed(path, read, cache);
    if (unit == null) continue;
    for (final (Directive d, String uri) in _directiveUris(unit)) {
      if (d is! ImportDirective) {
        final String? r = _repoPathOf(path, uri);
        if (r != null) queue.add(r);
      }
    }
  }
  return out;
}

/// [unit] 的 import / export / part 指令与各自的 URI（语法树里取，注释里的不算）。
Iterable<(Directive, String)> _directiveUris(CompilationUnit unit) sync* {
  for (final Directive d in unit.directives) {
    final String? uri = switch (d) {
      NamespaceDirective(:final StringLiteral uri) => uri.stringValue,
      PartDirective(:final StringLiteral uri) => uri.stringValue,
      _ => null,
    };
    if (uri != null) yield (d, uri);
  }
}

/// 文件 [from] 里的指令 URI [uri] 指向的本仓文件（仓库根相对）：相对路径，或本仓库包的
/// `package:`（`fushi` 在 `fushi/lib/`，其余在 `packages/<包>/lib/`）；`dart:` 等返回 null。
String? _repoPathOf(String from, String uri) {
  if (uri.startsWith('package:')) {
    final String rest = uri.substring('package:'.length);
    final int cut = rest.indexOf('/');
    if (cut < 0) return null;
    final String pkg = rest.substring(0, cut);
    final String file = rest.substring(cut + 1);
    return pkg == 'fushi' ? 'fushi/lib/$file' : 'packages/$pkg/lib/$file';
  }
  return uri.contains(':') ? null : joinRepoPath(_dirOf(from), uri);
}

/// 读并解析 [path]（缓存进 [cache]）；读不到返回 null。
CompilationUnit? _parsed(
  String path,
  RepoSourceReader read,
  Map<String, CompilationUnit?> cache,
) => cache.putIfAbsent(path, () {
  final String? text = read(path);
  return text == null
      ? null
      : parseString(content: text, path: path, throwIfDiagnostics: false).unit;
});

/// [path] 连同经相对 import / export / part 可传递拉进来的本仓文件；超过 400 个就截断
/// （第二项为真）。
(Map<String, CompilationUnit>, bool) _closure(
  String path,
  RepoSourceReader read,
  Map<String, CompilationUnit?> cache,
) {
  final String testPath = path;
  final Map<String, CompilationUnit> units = <String, CompilationUnit>{};
  final List<String> queue = <String>[testPath];
  while (queue.isNotEmpty && units.length < 400) {
    final String path = queue.removeLast();
    if (units.containsKey(path)) continue;
    final CompilationUnit? unit = _parsed(path, read, cache);
    if (unit == null) continue;
    units[path] = unit;
    for (final (Directive _, String uri) in _directiveUris(unit)) {
      if (uri.contains(':')) continue;
      queue.add(joinRepoPath(_dirOf(path), uri));
    }
  }
  return (units, queue.any((String p) => !units.containsKey(p)));
}

/// 产品代码里「形参决定根」的一处列目录：哪个函数 / 构造的哪个形参（[key]，
/// `f:<函数或方法名>#<位置序号或命名形参名>` / `c:<类>[.<命名构造>]#…`）流到列目录的接收者，
/// 流过去之后的路径模板（形参处是 [summarySentinel]）。[templates] 为空表示形参流进去了但
/// 算不出路径（经过了追不到的运算），测试按它传仓库路径就记追不到。
typedef ListingSummary = ({
  String key,
  List<String> templates,
  bool recursive,
  bool pattern,
  String site,
});

/// [ListingSummary] 按 [ListingSummary.key] 的 `#` 前一段索引。
typedef ListingSummaries = Map<String, List<ListingSummary>>;

/// 摘要模板里代表形参 [key] 的占位。
String summarySentinel(String key) => '\u0001$key\u0001';

/// 给 [libFiles]（`package:` 引进来的本仓库产品代码）里每一处列目录生成形参摘要：形参先
/// 换成占位求接收者，占位留在结果里的就是模板。测试侧调用这些函数 / 构造时，按摘要把实参
/// 的根算出来（[repoDirectoryScans] 的 `summaries`）——不必把整段产品代码并进每个测试。
ListingSummaries listingSummaries(
  Iterable<String> libFiles, {
  required RepoSourceReader read,
  required RepoDirProbe isDir,
  Map<String, CompilationUnit?>? parsed,
}) {
  final Map<String, CompilationUnit?> cache =
      parsed ?? <String, CompilationUnit?>{};
  final ListingSummaries out = <String, List<ListingSummary>>{};
  final Set<String> seen = <String>{};
  // 新增成功返回真。
  bool add(ListingSummary s) {
    if (!seen.add(
      '${s.key}|${s.site}|${s.recursive}|${s.pattern}|'
      '${s.templates.join('\u0002')}',
    )) {
      return false;
    }
    (out[s.key.substring(0, s.key.indexOf('#'))] ??= <ListingSummary>[]).add(s);
    return true;
  }

  final Map<String, _Resolver> resolvers = <String, _Resolver>{};
  final Map<String, Set<String>> visible = <String, Set<String>>{};
  Set<String> changed = <String>{};
  for (final String lib in libFiles) {
    final (Map<String, CompilationUnit> units, _) = _closure(lib, read, cache);
    final CompilationUnit? own = units[lib];
    if (own == null) continue;
    final _Resolver r = _Resolver(units, isDir)
      ..summary = true
      ..summaries = out;
    resolvers[lib] = r;
    // 调得到的别的文件：闭包里的（相对 import）与 `package:` 引进来的。
    visible[lib] = r.visibleLibs = <String>{
      ...units.keys,
      ..._visibleLibs(units, read, cache),
    }..remove(lib);
    final _Sites sites = _Sites.of(own);
    for (final MethodInvocation call in sites.lists) {
      final Expression? recv = receiverOf(call);
      if (recv == null) continue;
      final Expression x = recv.unParenthesized;
      final Expression? glob = r._globPattern(x);
      r._touched.clear();
      final List<_Val> vals = r._eval(glob ?? x, null, 0).toList();
      final bool recursive =
          r._recursiveArg(call.argumentList) || r._inRecursion(call);
      final String site =
          '$lib:${own.lineInfo.getLocation(call.offset).lineNumber}';
      for (final String key in r._touched.toList()) {
        final String mark = summarySentinel(key);
        if (add((
          key: key,
          templates: <String>{
            for (final _Val v in vals)
              if (v is _Path && v.text.contains(mark)) v.text,
          }.toList(),
          recursive: recursive,
          pattern: glob != null,
          site: site,
        ))) {
          changed.add(lib);
        }
      }
    }
  }
  // 沿产品代码的调用往上推到不动点：形参交给有摘要的函数，就得到对应的摘要
  // （`a(r) => b(r)`，跨文件也算）。每轮只重算调到上一轮新摘要的调用点。
  Set<String> heads = <String>{
    for (final String lib in changed)
      for (final List<ListingSummary> l in out.values)
        for (final ListingSummary s in l)
          if (s.site.startsWith('$lib:'))
            s.key.substring(0, s.key.indexOf('#')),
  };
  final Map<String, List<(AstNode, List<String>, String)>> invocations =
      <String, List<(AstNode, List<String>, String)>>{};
  for (int round = 0; changed.isNotEmpty; round++) {
    final List<(String, ListingSummary)> fresh = <(String, ListingSummary)>[];
    for (final MapEntry<String, _Resolver> e in resolvers.entries) {
      if (!visible[e.key]!.any(changed.contains)) continue;
      final CompilationUnit own = e.value.units[e.key]!;
      final List<(AstNode, List<String>, String)>
      calls = invocations.putIfAbsent(e.key, () {
        return <(AstNode, List<String>, String)>[
          for (final AstNode call in _Sites.of(own).calls)
            (
              call,
              _callHeads(call),
              '${e.key}:${own.lineInfo.getLocation(call.offset).lineNumber}',
            ),
        ];
      });
      for (final (AstNode call, List<String> h, String site) in calls) {
        if (!h.any(heads.contains)) continue;
        for (final ListingSummary s in e.value._propagate(site, call)) {
          fresh.add((e.key, s));
        }
      }
    }
    final Set<String> next = <String>{};
    final Set<String> nextHeads = <String>{};
    for (final (String lib, ListingSummary s) in fresh) {
      // 推了很多轮还在长（自己拼自己的递归转交）：再长出来的一律当算不出路径。
      final ListingSummary kept = round < 16
          ? s
          : (
              key: s.key,
              templates: const <String>[],
              recursive: true,
              pattern: s.pattern,
              site: s.site,
            );
      if (add(kept)) {
        next.add(lib);
        nextHeads.add(s.key.substring(0, s.key.indexOf('#')));
      }
    }
    changed = next;
    heads = nextHeads;
  }
  return out;
}

/// 调用点 [call] 可能命中的摘要头（与 `_Resolver._summaryMatches` 认的同一套）。
List<String> _callHeads(AstNode call) => switch (call) {
  MethodInvocation(
    :final SimpleIdentifier methodName,
    :final Expression? realTarget,
  ) =>
    <String>[
      'f:${methodName.name}',
      'c:${methodName.name}',
      if (realTarget is SimpleIdentifier)
        'c:${realTarget.name}.${methodName.name}',
      if (realTarget is PrefixedIdentifier)
        'c:${realTarget.identifier.name}.${methodName.name}',
    ],
  final InstanceCreationExpression c => <String>[
    switch (constructedNameOf(c)) {
      (:final String type, constructor: null) => 'c:$type',
      (:final String type, :final String? constructor) =>
        'c:$type.$constructor',
    },
  ],
  _ => const <String>[],
};

/// glob 的通配段。
bool _isWildSegment(String s) =>
    s.contains('*') || s.contains('?') || s.contains('[');

String _dirOf(String repoPath) {
  final int slash = repoPath.lastIndexOf('/');
  return slash < 0 ? '' : repoPath.substring(0, slash);
}

/// [base]（仓库根相对目录）下的相对路径 [rel] 归一成仓库根相对；越出仓库根以 `..` 开头。
String joinRepoPath(String base, String rel) {
  final List<String> out = base.isEmpty ? <String>[] : base.split('/');
  for (final String s in rel.replaceAll(r'\', '/').split('/')) {
    if (s.isEmpty || s == '.') continue;
    if (s == '..') {
      if (out.isEmpty || out.last == '..') {
        out.add('..');
      } else {
        out.removeLast();
      }
    } else {
      out.add(s);
    }
  }
  return out.join('/');
}

/// 求值结果：路径（[prefixUnknown] 为真表示开头一段追不到）、临时目录、追不到。
sealed class _Val {
  const _Val();
}

final class _Path extends _Val {
  const _Path(this.text, {this.prefixUnknown = false, this.origin});
  final String text;
  final bool prefixUnknown;
  final String? origin;
}

final class _Temp extends _Val {
  const _Temp();
}

final class _Unknown extends _Val {
  const _Unknown();
}

/// 确定不是路径的对象（别的类的构造调用）：在它上面调 `list()` 不是列目录。
final class _Other extends _Val {
  const _Other([this.named, this.args, this.env, this.cls]);

  /// 构造调用的命名构造名、实参与解析出的类声明：取 `.字段` 时按 `this.字段` 形参绑定回
  /// 实参，且只看本构造实际指向的那个类。
  final String? named;
  final ArgumentList? args;
  final _Env? env;
  final ClassDeclaration? cls;
}

const _Val _unknown = _Unknown();
const _Val _temp = _Temp();

/// 一个取值来源：表达式（连同求值时的形参绑定），或已经算好的值（列目录得到的子项）。
sealed class _Src {
  const _Src();
}

final class _ExprSrc extends _Src {
  const _ExprSrc(this.expr, this.env);
  final Expression expr;
  final _Env? env;
}

final class _ValSrc extends _Src {
  const _ValSrc(this.val);
  final _Val val;
}

/// 求值递归的深度上限（环由 `_active` 截断，这里只防组合爆炸）。
///
/// 预算按「守卫 → 共享语料 `dartSourcesUnder(root)` → 列目录」这条最深的常见链定：语料层本身
/// 吃掉两级（形参 → 调用点实参），所以比语料层出现前各高 2；再低，`root` 经局部函数形参、
/// 局部变量、另一函数的 collection-for 才到 `productSourceRoots()` 的守卫就会被判成追不到。
const int _kEvalDepth = 16;

/// [_kEvalDepth] 的集合元素版（元素来源比值求值少走一级）。
const int _kElementsDepth = 14;

/// 形参绑定：进函数体时形参声明节点 → 本调用点的实参（连同实参自己的绑定）。
/// 按 AST 节点身份而不是按名字索引，内层同名局部变量 / 嵌套闭包形参不会误吃外层实参。
class _Env {
  _Env(
    this.bindings, {
    this.receiver,
    this.narrowed = const <AstNode, List<_Val>>{},
  });
  final Map<FormalParameter, List<_Src>> bindings;

  /// 通过外部接收者（非 `this` / `super`）进入实例方法或 getter 时绑定的 `this` 接收者：
  /// 方法体里的裸实例字段与 `this` 都按该接收者求值，不串进类的全部构造调用点，也不在
  /// 摘要模式下给接收者所属类凭空捏造 `c:<类>#<字段>` 摘要。
  final _Src? receiver;

  /// 条件表达式分支内按路径守卫收窄后的局部 / 形参取值。
  final Map<AstNode, List<_Val>> narrowed;
}

class _Resolver {
  _Resolver(this.units, this.isDir);

  final Map<String, CompilationUnit> units;
  final RepoDirProbe isDir;
  final Set<Object> _active = <Object>{};
  late final _Index _index = _Index(units);

  /// 产品代码摘要模式（[listingSummaries]）：没有绑定的形参与 `this.x` 构造形参除了
  /// 程序里调用点的实参，再给一个占位，并记进 [_touched]。
  bool summary = false;
  final Set<String> _touched = <String>{};

  /// 测试侧：`package:` 引进来的产品代码里列目录函数的形参摘要。
  ListingSummaries summaries = const <String, List<ListingSummary>>{};

  /// 测试侧：命名空间里看得见的产品代码文件（[_visibleLibs]），只按这些文件里的摘要匹配。
  Set<String> visibleLibs = const <String>{};

  String? _pathOf(AstNode n) => _index.pathOf(n);

  /// 列目录的结果直接 `.whereType<File>()`：只取文件，子目录的增删看不见。
  static bool _filesOnly(MethodInvocation call) {
    final AstNode? p = call.parent;
    if (p is! MethodInvocation ||
        !identical(receiverOf(p), call) ||
        p.methodName.name != 'whereType') {
      return false;
    }
    final List<TypeAnnotation>? ta = p.typeArguments?.arguments.toList();
    return ta != null &&
        ta.length == 1 &&
        ta.single is NamedType &&
        (ta.single as NamedType).name.lexeme == 'File';
  }

  List<DirectoryScan> scans() {
    final List<DirectoryScan> out = <DirectoryScan>[];
    for (final MapEntry<String, CompilationUnit> e in units.entries) {
      final _Sites sites = _Sites.of(e.value);
      int lineOf(AstNode n) =>
          e.value.lineInfo.getLocation(n.offset).lineNumber;
      for (final MethodInvocation call in sites.lists) {
        final Expression? recv = receiverOf(call);
        if (recv == null) continue;
        final Expression r = recv.unParenthesized;
        final Expression? glob = _globPattern(r);
        out.addAll(
          _emit(
            e.key,
            lineOf(call),
            (glob == null ? _eval(r, null, 0) : _eval(glob, null, 0)).toList(),
            recursive: _recursiveArg(call.argumentList) || _inRecursion(call),
            pattern: glob != null,
            pathspec: false,
            filesOnly: glob == null && _filesOnly(call),
          ),
        );
      }
      for (final ListLiteral list in sites.lsFiles) {
        out.addAll(_lsFiles(e.key, lineOf(list), list));
      }
      if (summaries.isNotEmpty) {
        for (final AstNode call in sites.calls) {
          out.addAll(_summaryScans(e.key, lineOf(call), call));
        }
      }
    }
    return out;
  }

  /// 调用点 [call] 命中的摘要与对应的实参。测试侧：调到 `package:` 产品代码（程序里没有
  /// 同名声明）。摘要模式：调到闭包里别的文件或 `package:` 引进来的函数（本文件里有同名
  /// 声明就是调本文件的，本文件的列目录直接求值）。只认 [visibleLibs] 里文件的摘要。
  Iterable<(ListingSummary, Expression)> _summaryMatches(AstNode call) sync* {
    final List<String> heads = <String>[];
    final ArgumentList args;
    if (call is MethodInvocation) {
      args = call.argumentList;
      final String name = call.methodName.name;
      final Expression? t = call.realTarget;
      // 先看有没有同名摘要：绝大多数调用点到这里就结束，不必去程序里找声明。
      if (!summaries.containsKey('f:$name') &&
          !summaries.containsKey('c:$name') &&
          !(t is SimpleIdentifier &&
              summaries.containsKey('c:${t.name}.$name')) &&
          !(t is PrefixedIdentifier &&
              summaries.containsKey('c:${t.identifier.name}.$name'))) {
        return;
      }
      final bool prefixTarget =
          t is SimpleIdentifier &&
          !_isShadowedLocally(call, t.name) &&
          _index.isImportPrefix(call, t.name);
      final String? prefix = prefixTarget ? t.name : null;
      final bool bare = t == null || prefixTarget;
      if (bare &&
          _resolveCallTargets(
            call,
          ).any((_Callable c) => !summary || _sameUnit(c.node, call))) {
        return;
      }
      if (bare && _looksLikeTypeName(name)) {
        if (_declaresClass(name, call, prefix: prefix)) return;
        heads.add('c:$name');
      } else {
        heads.add('f:$name');
        if (t is SimpleIdentifier &&
            !prefixTarget &&
            !_isShadowedLocally(call, t.name) &&
            _looksLikeTypeName(t.name) &&
            !_declaresClass(t.name, call)) {
          heads.add('c:${t.name}.$name');
        } else if (t is PrefixedIdentifier &&
            !_isShadowedLocally(call, t.prefix.name) &&
            _index.isImportPrefix(call, t.prefix.name) &&
            _looksLikeTypeName(t.identifier.name) &&
            !_declaresClass(t.identifier.name, call, prefix: t.prefix.name)) {
          heads.add('c:${t.identifier.name}.$name');
        }
      }
    } else if (call is InstanceCreationExpression) {
      args = call.argumentList;
      final String type = constructedNameOf(call).type;
      final String? named = constructedNameOf(call).constructor;
      final String head = named == null ? 'c:$type' : 'c:$type.$named';
      if (!summaries.containsKey(head) ||
          _declaresClass(type, call, prefix: _ctorImportPrefix(call))) {
        return;
      }
      heads.add(head);
    } else {
      return;
    }
    for (final String head in heads) {
      for (final ListingSummary sum in summaries[head] ?? <ListingSummary>[]) {
        if (!visibleLibs.contains(
          sum.site.substring(0, sum.site.lastIndexOf(':')),
        )) {
          continue;
        }
        final Expression? arg = _argumentFor(
          args,
          sum.key.substring(sum.key.indexOf('#') + 1),
        );
        if (arg != null) yield (sum, arg);
      }
    }
  }

  /// 类 [name] 在 [at] 的声明作用域里由程序声明（测试侧：当前作用域可见的声明；摘要模式：
  /// [at] 所在文件）。
  bool _declaresClass(String name, AstNode at, {String? prefix}) {
    final ClassDeclaration? c = _index.resolveClass(name, at, prefix: prefix);
    return c != null && (!summary || _sameUnit(c, at));
  }

  static bool _sameUnit(AstNode a, AstNode b) => identical(
    a.thisOrAncestorOfType<CompilationUnit>(),
    b.thisOrAncestorOfType<CompilationUnit>(),
  );

  /// 测试里调到 `package:` 产品代码的调用点 [call]：按摘要把实参的根代进模板。实参追到
  /// 仓库路径而摘要算不出路径的，记追不到。
  Iterable<DirectoryScan> _summaryScans(
    String file,
    int line,
    AstNode call,
  ) sync* {
    {
      for (final (ListingSummary sum, Expression arg) in _summaryMatches(
        call,
      )) {
        // 空串不是路径（`overrideDir: ''` 表示「不指定」），不当成列 fushi/。
        final List<_Path> repo = <_Path>[
          for (final _Val v in _eval(arg, null, 0))
            if (v is _Path && v.text.isNotEmpty && _normalize(v) != null) v,
        ];
        final List<_Src> els = _elements(arg, null, 0) ?? <_Src>[];
        final bool repoElements = _srcVals(els, 0).any(
          (_Val v) => v is _Path && v.text.isNotEmpty && _normalize(v) != null,
        );
        final String mark = summarySentinel(sum.key);
        if (sum.templates.isEmpty) {
          if (repo.isNotEmpty || repoElements) {
            yield* _emit(
              file,
              line,
              <_Val>[_unknown],
              recursive: sum.recursive,
              pattern: sum.pattern,
              pathspec: false,
            );
          }
          continue;
        }
        for (final String template in sum.templates) {
          final List<_Val> vals = <_Val>[
            for (final _Path v in repo)
              if (template.replaceAll(mark, v.text).contains('\u0001'))
                _unknown
              else
                _Path(
                  template.replaceAll(mark, v.text),
                  prefixUnknown: v.prefixUnknown,
                  origin: v.origin ?? file,
                ),
          ];
          if (vals.isEmpty) continue;
          yield* _emit(
            file,
            line,
            vals,
            recursive: sum.recursive,
            pattern: sum.pattern,
            pathspec: false,
          );
        }
      }
    }
  }

  /// 摘要模式：本文件 [call] 把自己导出形参（原样或拼接后）交给已有摘要的函数时，得到
  /// 这个形参的摘要（模板代入被调方的模板）；交过去的值算不出路径就是模板为空的摘要。
  Iterable<ListingSummary> _propagate(String site, AstNode call) sync* {
    for (final (ListingSummary sum, Expression arg) in _summaryMatches(call)) {
      _touched.clear();
      final List<_Val> vals = _eval(arg, null, 0).toList();
      final List<String> keys = _touched.toList();
      if (keys.isEmpty) continue;
      final bool recursive = sum.recursive || _inRecursion(call);
      final String callee = summarySentinel(sum.key);
      for (final String key in keys) {
        final String mark = summarySentinel(key);
        final List<String> flows = <String>[
          for (final _Val v in vals)
            if (v is _Path && v.text.contains(mark)) v.text,
        ];
        yield (
          key: key,
          templates: <String>{
            for (final String t in sum.templates)
              for (final String f in flows) t.replaceAll(callee, f),
          }.toList(),
          recursive: recursive,
          pattern: sum.pattern,
          site: site,
        );
      }
    }
  }

  /// 摘要里的形参（位置序号或命名形参名）对应 [args] 里的实参；没传返回 null。
  static Expression? _argumentFor(ArgumentList args, String param) {
    final int? index = int.tryParse(param);
    int i = 0;
    for (final Argument a in args.arguments) {
      if (a is NamedArgument) {
        if (index == null && a.name.lexeme == param) {
          return a.argumentExpression;
        }
      } else {
        if (index == i) return a.argumentExpression;
        i++;
      }
    }
    return null;
  }

  /// 形参 [name] 在 [params] 里的摘要键尾：位置形参是序号，命名形参是名字。
  static String _paramKey(FormalParameterList? params, String name) {
    int i = 0;
    for (final FormalParameter p in params?.parameters ?? <FormalParameter>[]) {
      if (p.isNamed) {
        if (p.name?.lexeme == name) return name;
      } else {
        if (p.name?.lexeme == name) return '$i';
        i++;
      }
    }
    return name;
  }

  /// 摘要模式：[e] 里字面提到的、库外调得到的形参（与 `this.x` 构造形参对应的字段）都记进
  /// [_touched]。求值在追不到的运算（`d.toUpperCase()`）处就停了、不会再去取形参，只靠
  /// 求值时记，形参流进去却算不出路径的列目录会漏成「与形参无关」。
  void _touchMentions(Expression e, _Env? env) {
    final _Mentions m = _Mentions();
    e.accept(m);
    for (final SimpleIdentifier id in m.found) {
      final String name = id.name;
      final AstNode? local = _resolveLocalDecl(id, name);
      if (local is FormalParameter) {
        if (env?.bindings[local] != null) continue;
        final _ParamSite? site = _paramSiteFor(local);
        if (site != null && site.exported) _touched.add(_siteKey(site));
        continue;
      }
      if (local != null) continue;
      if (env?.receiver != null) continue;
      final ClassDeclaration? cls = id.thisOrAncestorOfType<ClassDeclaration>();
      final ClassBody? body = cls?.body;
      if (cls == null || body is! BlockClassBody) continue;
      final String className = cls.namePart.typeName.lexeme;
      if (className.startsWith('_')) continue;
      for (final ClassMember c in body.members) {
        if (c is! ConstructorDeclaration) continue;
        final String? ctor = c.name?.lexeme;
        if (ctor?.startsWith('_') ?? false) continue;
        for (final FormalParameter f in c.parameters.parameters) {
          if (f is FieldFormalParameter && f.name.lexeme == name) {
            _touched.add(
              'c:$className${ctor == null ? '' : '.$ctor'}#'
              '${_paramKey(c.parameters, name)}',
            );
          }
        }
      }
    }
  }

  /// 形参 [site] 的摘要键。
  static String _siteKey(_ParamSite site) {
    final String pk = _paramKey(site.params, site.name);
    return site.function != null
        ? 'f:${site.function}#$pk'
        : 'c:${site.className}${site.ctorName == null ? '' : '.${site.ctorName}'}#$pk';
  }

  /// 摘要模式下给形参 / 构造形参一个占位并记下。
  _Src _sentinel(String key) {
    _touched.add(key);
    return _ValSrc(_Path(summarySentinel(key), prefixUnknown: true));
  }

  /// 一处列目录的各个取值记成 [DirectoryScan]。[pattern] 为真时取值是 glob / pathspec：
  /// 非通配前缀是根，整条记进 [DirectoryScan.pattern]；不带通配的 pathspec 是目录就当递归
  /// 列目录、是文件就以文件本身为模式。
  Iterable<DirectoryScan> _emit(
    String file,
    int line,
    List<_Val> vals, {
    required bool recursive,
    required bool pattern,
    required bool pathspec,
    bool filesOnly = false,
  }) sync* {
    if (vals.isEmpty) vals = <_Val>[_unknown];
    final Set<String> seen = <String>{};
    DirectoryScan untraced() => (
      file: file,
      line: line,
      root: null,
      recursive: recursive || pattern,
      pattern: null,
      pathspec: pathspec,
      origin: file,
      filesOnly: filesOnly,
    );
    for (final _Val v in vals) {
      switch (v) {
        case _Temp() || _Other():
          continue;
        case _Unknown():
          if (seen.add('?')) yield untraced();
        case _Path():
          final String? full = _normalize(v, pattern: pattern);
          if (full == null) {
            if (v.prefixUnknown && seen.add('?')) yield untraced();
            continue;
          }
          String root = full;
          String? glob;
          bool rec = recursive;
          if (pattern) {
            final List<String> segs = full.split('/');
            final int wild = segs.indexWhere(_isWildSegment);
            if (wild >= 0) {
              root = segs.take(wild).join('/');
              glob = full;
            } else if (full.isEmpty || isDir(full)) {
              rec = true;
            } else {
              root = segs.take(segs.length - 1).join('/');
              glob = full;
            }
          }
          final String origin = v.origin ?? file;
          if (!seen.add('$root|$glob|$rec|$origin')) continue;
          yield (
            file: file,
            line: line,
            root: root,
            recursive: rec,
            pattern: glob,
            pathspec: pathspec,
            origin: origin,
            filesOnly: filesOnly,
          );
      }
    }
  }

  /// `git ls-files` 的列表字面量：pathspec 推根。
  Iterable<DirectoryScan> _lsFiles(
    String file,
    int line,
    ListLiteral list,
  ) sync* {
    // 基准目录：外层 Process.run/runSync/start 的 workingDirectory，不给即 fushi/；
    // 列表不直接交给 Process.*（helper 包装）时追不到。
    List<_Val> base = <_Val>[_unknown];
    final AstNode? args = list.parent;
    final AstNode? call = args?.parent;
    if (args is ArgumentList &&
        call is MethodInvocation &&
        const <String>{
          'run',
          'runSync',
          'start',
        }.contains(call.methodName.name) &&
        _isProcess(receiverOf(call))) {
      base = <_Val>[const _Path('')];
      for (final Argument a in args.arguments) {
        if (a is NamedArgument && a.name.lexeme == 'workingDirectory') {
          base = _eval(a.argumentExpression, null, 0).toList();
        }
      }
    }
    final List<CollectionElement> els = list.elements.toList();
    final int at = els.indexWhere(
      (CollectionElement el) =>
          el is SimpleStringLiteral && el.value == 'ls-files',
    );
    // `git -C <目录> ls-files`：pathspec 相对那个目录（它本身相对工作目录）。
    for (int i = 0; i + 1 < at; i++) {
      final CollectionElement c = els[i];
      final CollectionElement d = els[i + 1];
      if (c is! SimpleStringLiteral || c.value != '-C') continue;
      final List<_Val> dirs = d is Expression
          ? _eval(d, null, 0).toList()
          : <_Val>[_unknown];
      base = <_Val>[
        for (final _Val b in base)
          for (final _Val x in dirs)
            if (b is _Path &&
                x is _Path &&
                !b.prefixUnknown &&
                !x.prefixUnknown)
              _Path(b.text.isEmpty ? x.text : '${b.text}/${x.text}')
            else
              b is _Temp || x is _Temp ? _temp : _unknown,
      ];
    }
    final List<List<_Val>> specs = <List<_Val>>[];
    bool afterDashes = false;
    for (final CollectionElement el in els.skip(at + 1)) {
      if (el is SimpleStringLiteral) {
        if (el.value == '--') {
          afterDashes = true;
          continue;
        }
        if (!afterDashes && el.value.startsWith('-')) continue;
        // 排除用的 pathspec（`:!x` / `:(exclude)x`）只会缩小列出的范围。
        if (el.value.startsWith(':!') || el.value.startsWith(':(exclude)')) {
          continue;
        }
        specs.add(<_Val>[_Path(el.value, origin: file)]);
      } else if (el is Expression) {
        specs.add(_eval(el, null, 0).toList());
      } else if (el is SpreadElement) {
        // `...roots`：集合里每个元素各是一条 pathspec；元素算不出就是追不到。
        final List<_Src>? els = _elements(el.expression, null, 0);
        if (els == null) {
          specs.add(<_Val>[_unknown]);
        } else {
          for (final _Src s in els) {
            specs.add(_srcVals(<_Src>[s], 0).toList());
          }
        }
      } else {
        specs.add(<_Val>[_unknown]);
      }
    }
    // 不给 pathspec：列基准目录下的全部文件。
    if (specs.isEmpty) specs.add(<_Val>[_Path('**', origin: file)]);
    for (final List<_Val> spec in specs) {
      // `:(icase)` 不区分大小写：去掉再拼基准目录，列出的模式再带回去（探针与声明据此
      // 要求不区分大小写的 glob）。
      for (final bool icase in <bool>[false, true]) {
        final List<_Val> vals = <_Val>[];
        for (final _Val b in base) {
          for (final _Val s in spec.isEmpty ? <_Val>[_unknown] : spec) {
            if (s is _Path && s.text.startsWith(kIcaseGlobMagic) != icase) {
              continue;
            }
            if (b is _Path &&
                s is _Path &&
                !b.prefixUnknown &&
                !s.prefixUnknown) {
              final String body = globBody(s.text);
              vals.add(
                _Path(
                  b.text.isEmpty ? body : '${b.text}/$body',
                  origin: s.origin ?? file,
                ),
              );
            } else if (!icase) {
              vals.add(b is _Temp || s is _Temp ? _temp : _unknown);
            }
          }
        }
        // 这一组（区分 / 不区分大小写）没有 pathspec：不是一处列目录。
        if (vals.isEmpty) continue;
        for (final DirectoryScan d in _emit(
          file,
          line,
          vals,
          recursive: true,
          pattern: true,
          pathspec: true,
        )) {
          final String? p = d.pattern;
          yield icase && p != null
              ? (
                  file: d.file,
                  line: d.line,
                  root: d.root,
                  recursive: d.recursive,
                  pattern: '$kIcaseGlobMagic$p',
                  pathspec: d.pathspec,
                  origin: d.origin,
                  filesOnly: d.filesOnly,
                )
              : d;
        }
      }
    }
  }

  bool _isProcess(Expression? e) =>
      (e is SimpleIdentifier &&
          e.name == 'Process' &&
          !_isShadowedLocally(e, 'Process')) ||
      (e is PrefixedIdentifier &&
          e.identifier.name == 'Process' &&
          !_isShadowedLocally(e, e.prefix.name) &&
          _index.isIoPrefix(e, e.prefix.name));

  /// 测试的工作目录是 `fushi/`：相对路径按它归一；追不到前缀的按仓库根归一（至少两段、首段
  /// 是仓库顶层目录才认）。越出仓库或（通配之前那段）不存在的返回 null。
  String? _normalize(_Path v, {bool pattern = false}) {
    final String raw = v.text.replaceAll(r'\', '/');
    if (v.prefixUnknown) {
      final String rel = joinRepoPath('', raw);
      final List<String> segs = rel.split('/');
      if (rel.startsWith('..') || segs.length < 2 || !isDir(segs.first)) {
        return null;
      }
      return _exists(rel, pattern) ? rel : null;
    }
    if (raw.startsWith('/') || RegExp(r'^[A-Za-z]:').hasMatch(raw)) {
      return null;
    }
    final String rel = joinRepoPath('fushi', raw);
    if (rel.startsWith('..')) return null;
    return _exists(rel, pattern) ? rel : null;
  }

  /// 仓库路径是否存在；含通配段（glob，或列目录得到的子项 `*`）的看第一个通配段之前那段，
  /// 不含通配的看它自己或它所在目录（pathspec 可以是文件）。
  bool _exists(String rel, bool pattern) {
    final List<String> segs = rel.split('/');
    final int wild = segs.indexWhere(_isWildSegment);
    if (wild < 0) {
      return rel.isEmpty || isDir(rel) || (pattern && isDir(_dirOf(rel)));
    }
    final String fixed = segs.take(wild).join('/');
    return fixed.isEmpty || isDir(fixed);
  }

  /// 列目录所在的函数在调用图的环上（自己调自己，或经别的函数绕回来）：手写的递归遍历，
  /// 按递归列目录算。求值时递归调用点的实参（子项）会撞上环而被截掉，不这样认就只看得见
  /// 第一层。
  bool _inRecursion(AstNode at) {
    for (AstNode? n = at.parent; n != null; n = n.parent) {
      if ((n is FunctionDeclaration || n is MethodDeclaration) &&
          _reaches(n, n)) {
        return true;
      }
    }
    return false;
  }

  /// 从 [from] 的函数体出发，沿按声明作用域解析到的调用（含 tear-off）能不能走到声明 [target]。
  bool _reaches(AstNode from, AstNode target) {
    final Set<AstNode> seen = <AstNode>{};
    final List<AstNode> todo = <AstNode>[from];
    while (todo.isNotEmpty) {
      final AstNode f = todo.removeLast();
      if (!seen.add(f)) continue;
      final _CallSites calls = _CallSites();
      f.accept(calls);
      for (final MethodInvocation call in calls.invocations) {
        for (final _Callable c in _resolveCallTargets(call)) {
          if (identical(c.node, target)) return true;
          todo.add(c.node);
        }
      }
      for (final SimpleIdentifier tearOff in calls.bareTearOffs) {
        for (final _Callable c in _resolveBareCallable(tearOff, tearOff.name)) {
          if (identical(c.node, target)) return true;
          todo.add(c.node);
        }
      }
      for (final PrefixedIdentifier tearOff in calls.prefixedTearOffs) {
        for (final _Callable c in _resolvePrefixedTearOff(tearOff)) {
          if (identical(c.node, target)) return true;
          todo.add(c.node);
        }
      }
    }
    return false;
  }

  bool _recursiveArg(ArgumentList args) {
    for (final Argument a in args.arguments) {
      if (a is NamedArgument && a.name.lexeme == 'recursive') {
        final Expression x = a.argumentExpression;
        return x is! BooleanLiteral || x.value;
      }
    }
    return false;
  }

  Expression? _globPattern(Expression x) {
    if (x is MethodInvocation &&
        x.methodName.name == 'Glob' &&
        x.argumentList.arguments.isNotEmpty) {
      final Expression? t = x.realTarget;
      if (t == null ||
          (t is SimpleIdentifier &&
              !_isShadowedLocally(x, t.name) &&
              _index.isImportPrefix(x, t.name))) {
        return x.argumentList.arguments.first.argumentExpression;
      }
    }
    if (x is InstanceCreationExpression &&
        constructedNameOf(x).type == 'Glob' &&
        x.argumentList.arguments.isNotEmpty) {
      return x.argumentList.arguments.first.argumentExpression;
    }
    return null;
  }

  // ---- 求值 -----------------------------------------------------------------

  Iterable<_Val> _eval(Expression e, _Env? env, int depth) sync* {
    if (summary) _touchMentions(e, env);
    if (depth > _kEvalDepth) {
      yield _unknown;
      return;
    }
    final Object key = (e, env);
    if (!_active.add(key)) return;
    try {
      // 纯语法外层节点（括号 / await / as / ! / 级联 / `.path` / `Directory(x)` 等）
      // 严格下钻到同一有限表达式的更小子节点，不消耗数据流跳转深度预算；真正跨声明 /
      // 跨调用的跳转（标识符、函数返回、对象字段、静态/顶层值、集合元素）再递增 depth。
      yield* _evalInner(e.unParenthesized, env, depth);
    } finally {
      _active.remove(key);
    }
  }

  Iterable<_Val> _evalInner(Expression x, _Env? env, int depth) sync* {
    switch (x) {
      case SimpleStringLiteral():
        yield _Path(x.value, origin: _pathOf(x));
      case AdjacentStrings():
        yield* _concat(<Expression>[...x.strings], env, depth);
      case StringInterpolation():
        yield* _interpolation(x, env, depth);
      case BinaryExpression(operator: final op) when op.lexeme == '+':
        yield* _concat(<Expression>[x.leftOperand, x.rightOperand], env, depth);
      case BinaryExpression(operator: final op) when op.lexeme == '??':
        yield* _eval(x.leftOperand, env, depth);
        yield* _eval(x.rightOperand, env, depth);
      case ConditionalExpression():
        yield* _conditional(x, env, depth);
      case AwaitExpression():
        yield* _eval(x.expression, env, depth);
      case AsExpression():
        yield* _eval(x.expression, env, depth);
      case PostfixExpression(operator: final op) when op.lexeme == '!':
        yield* _eval(x.operand, env, depth);
      case CascadeExpression():
        yield* _eval(receiverOf(x)!, env, depth);
      case ThisExpression():
        final _Src? recv = env?.receiver;
        if (recv != null) {
          yield* _srcVals(<_Src>[recv], depth + 1);
        } else {
          yield _unknown;
        }
      case InstanceCreationExpression():
        yield* _creation(
          constructedNameOf(x).type,
          constructedNameOf(x).constructor,
          x.argumentList,
          env,
          depth,
          at: x,
          prefix: _ctorImportPrefix(x),
        );
      case MethodInvocation():
        yield* _invocation(x, env, depth);
      case PrefixedIdentifier():
        yield* _member(x.prefix, x.identifier.name, env, depth);
      case PropertyAccess():
        yield* _member(x.realTarget, x.propertyName.name, env, depth);
      case SimpleIdentifier():
        yield* _identifier(x, env, depth);
      case IndexExpression():
        // `xs[i]`：集合的任一元素；算不出元素就是追不到。
        final List<_Src>? els = _elements(x.realTarget, env, depth + 1);
        if (els == null || els.isEmpty) {
          yield _unknown;
        } else {
          yield* _srcVals(els, depth + 1);
        }
      default:
        yield _unknown;
    }
  }

  /// 条件表达式：若条件是针对单个局部 / 形参的纯路径谓词（如 `p.isAbsolute(x)`、
  /// `x.startsWith('/') || ...` 或等价单参谓词函数），对已知具体路径按真假值分别收窄进
  /// 两支；追不到或 `prefixUnknown` 的取值仍同时进入两支（fail-closed）。
  Iterable<_Val> _conditional(
    ConditionalExpression x,
    _Env? env,
    int depth,
  ) sync* {
    final ({AstNode decl, SimpleIdentifier ref})? target =
        _conditionNarrowTarget(x.condition);
    if (target != null) {
      final List<_Val> vals = _eval(target.ref, env, depth).toList();
      if (vals.isNotEmpty) {
        final List<_Val> whenTrue = <_Val>[];
        final List<_Val> whenFalse = <_Val>[];
        bool narrowedAny = false;
        for (final _Val v in vals) {
          final bool? verdict = v is _Path && !v.prefixUnknown
              ? _evalPathPredicate(x.condition, target.decl, v)
              : null;
          if (verdict == true) {
            whenTrue.add(v);
            narrowedAny = true;
          } else if (verdict == false) {
            whenFalse.add(v);
            narrowedAny = true;
          } else {
            whenTrue.add(v);
            whenFalse.add(v);
          }
        }
        if (narrowedAny) {
          if (whenTrue.isNotEmpty) {
            yield* _eval(
              x.thenExpression,
              _withNarrowed(env, target.decl, whenTrue),
              depth,
            );
          }
          if (whenFalse.isNotEmpty) {
            yield* _eval(
              x.elseExpression,
              _withNarrowed(env, target.decl, whenFalse),
              depth,
            );
          }
          return;
        }
      }
    }
    yield* _eval(x.thenExpression, env, depth);
    yield* _eval(x.elseExpression, env, depth);
  }

  static _Env _withNarrowed(_Env? env, AstNode decl, List<_Val> vals) => _Env(
    env?.bindings ?? const <FormalParameter, List<_Src>>{},
    receiver: env?.receiver,
    narrowed: <AstNode, List<_Val>>{...?env?.narrowed, decl: vals},
  );

  static bool _isAbsPath(String text) =>
      text.startsWith('/') ||
      text.startsWith(r'\') ||
      RegExp(r'^[A-Za-z]:[\\/]').hasMatch(text);

  bool _isPathIsAbsoluteCall(MethodInvocation call) {
    if (call.methodName.name != 'isAbsolute' ||
        call.argumentList.arguments.length != 1) {
      return false;
    }
    final Expression? t = call.realTarget;
    final String? fromLib = _index.libOf(call);
    return (t is SimpleIdentifier &&
            !_isShadowedLocally(call, t.name) &&
            _index.isPathPrefix(call, t.name)) ||
        (t == null &&
            !_isShadowedLocally(call, 'isAbsolute') &&
            fromLib != null &&
            !_index.libDeclaresTopLevel(fromLib, 'isAbsolute') &&
            _index.importsPathUnprefixed(call, 'isAbsolute'));
  }

  static String? _simpleRegExpPattern(Expression e) {
    final Expression x = e.unParenthesized;
    final (String type, ArgumentList args)? call = switch (x) {
      InstanceCreationExpression() => (
        constructedNameOf(x).type,
        x.argumentList,
      ),
      MethodInvocation() => (x.methodName.name, x.argumentList),
      _ => null,
    };
    if (call == null) return null;
    final (String type, ArgumentList args) = call;
    if (type != 'RegExp' || args.arguments.length != 1) return null;
    final Argument only = args.arguments.single;
    if (only is NamedArgument) return null;
    final Expression a = only.argumentExpression.unParenthesized;
    return a is SimpleStringLiteral ? a.value : null;
  }

  ({AstNode decl, SimpleIdentifier ref})? _localNarrowTarget(Expression? e) {
    final Expression? x = e?.unParenthesized;
    if (x is! SimpleIdentifier) return null;
    final AstNode? decl = _resolveLocalDecl(x, x.name);
    return switch (decl) {
      FormalParameter() => (decl: decl, ref: x),
      VariableDeclaration() => (decl: decl, ref: x),
      _ => null,
    };
  }

  ({AstNode decl, SimpleIdentifier ref})? _conditionNarrowTarget(
    Expression cond, {
    int depth = 0,
  }) {
    if (depth > 4) return null;
    final Expression c = cond.unParenthesized;
    if (c is PrefixExpression && c.operator.lexeme == '!') {
      return _conditionNarrowTarget(c.operand, depth: depth + 1);
    }
    if (c is BinaryExpression &&
        (c.operator.lexeme == '||' || c.operator.lexeme == '&&')) {
      final ({AstNode decl, SimpleIdentifier ref})? l = _conditionNarrowTarget(
        c.leftOperand,
        depth: depth + 1,
      );
      if (l == null) return null;
      final ({AstNode decl, SimpleIdentifier ref})? r = _conditionNarrowTarget(
        c.rightOperand,
        depth: depth + 1,
      );
      return r != null && identical(l.decl, r.decl) ? l : null;
    }
    if (c is PropertyAccess && c.propertyName.name == 'isAbsolute') {
      final Expression recv = c.realTarget.unParenthesized;
      if (recv is MethodInvocation &&
          recv.realTarget == null &&
          const <String>{'Directory', 'File'}.contains(recv.methodName.name) &&
          recv.argumentList.arguments.length == 1 &&
          recv.argumentList.arguments.single is! NamedArgument) {
        return _localNarrowTarget(
          recv.argumentList.arguments.single.argumentExpression,
        );
      }
    }
    if (c is MethodInvocation) {
      final String m = c.methodName.name;
      final NodeList<Argument> args = c.argumentList.arguments;
      if (args.length == 1 && args.single is! NamedArgument) {
        final Expression arg = args.single.argumentExpression;
        if ((m == 'startsWith' || m == 'endsWith') &&
            c.realTarget != null &&
            arg.unParenthesized is SimpleStringLiteral) {
          return _localNarrowTarget(c.realTarget);
        }
        if (m == 'hasMatch' &&
            c.realTarget != null &&
            _simpleRegExpPattern(c.realTarget!) != null) {
          return _localNarrowTarget(arg);
        }
        if (_isPathIsAbsoluteCall(c)) {
          return _localNarrowTarget(arg);
        }
        final List<_Callable> decls = _resolveCallTargets(c);
        if (decls.length == 1) {
          final _Callable fn = decls.single;
          final List<FormalParameter> ps =
              fn.params?.parameters.toList() ?? const <FormalParameter>[];
          if (ps.length == 1 && !ps.single.isNamed && fn.returns.length == 1) {
            final ({AstNode decl, SimpleIdentifier ref})? body =
                _conditionNarrowTarget(fn.returns.single, depth: depth + 1);
            if (body != null && identical(body.decl, ps.single)) {
              return _localNarrowTarget(arg);
            }
          }
        }
      }
    }
    return null;
  }

  bool? _evalPathPredicate(
    Expression cond,
    AstNode decl,
    _Path v, {
    int depth = 0,
  }) {
    if (depth > 4) return null;
    final Expression c = cond.unParenthesized;
    if (c is PrefixExpression && c.operator.lexeme == '!') {
      final bool? inner = _evalPathPredicate(
        c.operand,
        decl,
        v,
        depth: depth + 1,
      );
      return inner == null ? null : !inner;
    }
    if (c is BinaryExpression && c.operator.lexeme == '||') {
      final bool? l = _evalPathPredicate(
        c.leftOperand,
        decl,
        v,
        depth: depth + 1,
      );
      if (l == true) return true;
      final bool? r = _evalPathPredicate(
        c.rightOperand,
        decl,
        v,
        depth: depth + 1,
      );
      if (r == true) return true;
      return l == false && r == false ? false : null;
    }
    if (c is BinaryExpression && c.operator.lexeme == '&&') {
      final bool? l = _evalPathPredicate(
        c.leftOperand,
        decl,
        v,
        depth: depth + 1,
      );
      if (l == false) return false;
      final bool? r = _evalPathPredicate(
        c.rightOperand,
        decl,
        v,
        depth: depth + 1,
      );
      if (r == false) return false;
      return l == true && r == true ? true : null;
    }
    if (c is PropertyAccess && c.propertyName.name == 'isAbsolute') {
      final Expression recv = c.realTarget.unParenthesized;
      if (recv is MethodInvocation &&
          recv.realTarget == null &&
          const <String>{'Directory', 'File'}.contains(recv.methodName.name) &&
          recv.argumentList.arguments.length == 1 &&
          recv.argumentList.arguments.single is! NamedArgument) {
        final ({AstNode decl, SimpleIdentifier ref})? target =
            _localNarrowTarget(
              recv.argumentList.arguments.single.argumentExpression,
            );
        if (target != null && identical(target.decl, decl)) {
          return _isAbsPath(v.text);
        }
      }
    }
    if (c is MethodInvocation) {
      final String m = c.methodName.name;
      final NodeList<Argument> args = c.argumentList.arguments;
      if (args.length == 1 && args.single is! NamedArgument) {
        final Expression arg = args.single.argumentExpression;
        if ((m == 'startsWith' || m == 'endsWith') && c.realTarget != null) {
          final ({AstNode decl, SimpleIdentifier ref})? target =
              _localNarrowTarget(c.realTarget);
          final Expression lit = arg.unParenthesized;
          if (target != null &&
              identical(target.decl, decl) &&
              lit is SimpleStringLiteral) {
            return m == 'startsWith'
                ? v.text.startsWith(lit.value)
                : v.text.endsWith(lit.value);
          }
        }
        if (m == 'hasMatch' && c.realTarget != null) {
          final String? pat = _simpleRegExpPattern(c.realTarget!);
          final ({AstNode decl, SimpleIdentifier ref})? target =
              _localNarrowTarget(arg);
          if (pat != null && target != null && identical(target.decl, decl)) {
            try {
              return RegExp(pat).hasMatch(v.text);
            } on FormatException {
              return null;
            }
          }
        }
        if (_isPathIsAbsoluteCall(c)) {
          final ({AstNode decl, SimpleIdentifier ref})? target =
              _localNarrowTarget(arg);
          if (target != null && identical(target.decl, decl)) {
            return _isAbsPath(v.text);
          }
        }
        final List<_Callable> decls = _resolveCallTargets(c);
        if (decls.length == 1) {
          final _Callable fn = decls.single;
          final List<FormalParameter> ps =
              fn.params?.parameters.toList() ?? const <FormalParameter>[];
          final ({AstNode decl, SimpleIdentifier ref})? target =
              _localNarrowTarget(arg);
          if (ps.length == 1 &&
              !ps.single.isNamed &&
              fn.returns.length == 1 &&
              target != null &&
              identical(target.decl, decl)) {
            return _evalPathPredicate(
              fn.returns.single,
              ps.single,
              v,
              depth: depth + 1,
            );
          }
        }
      }
    }
    return null;
  }

  /// 只改写字符串形态的透传（`.toString()` / `.trim()` / `.toFilePath()` …）：路径照传；
  /// 别的类的实例（[_Other]）的字符串形态不是它的哪个字段，一律追不到。
  Iterable<_Val> _passthrough(Expression target, _Env? env, int depth) sync* {
    for (final _Val v in _eval(target, env, depth)) {
      yield v is _Other ? _unknown : v;
    }
  }

  Iterable<_Val> _creation(
    String type,
    String? named,
    ArgumentList args,
    _Env? env,
    int depth, {
    required AstNode at,
    String? prefix,
  }) sync* {
    final ClassDeclaration? cls = _index.resolveClass(type, at, prefix: prefix);
    if (args.arguments.isEmpty) {
      yield const <String>{'Directory', 'File', 'Uri', 'Glob'}.contains(type) &&
              cls == null
          ? _unknown
          : _Other(named, args, env, cls);
      return;
    }
    final Expression first = args.arguments.first.argumentExpression;
    if (cls == null &&
        type == 'Directory' &&
        (named == null || named == 'fromUri')) {
      yield* _eval(first, env, depth);
    } else if (cls == null && type == 'File' && named == null) {
      yield* _eval(first, env, depth);
    } else if (cls == null &&
        type == 'Uri' &&
        (named == 'directory' || named == 'file' || named == 'parse')) {
      yield* _eval(first, env, depth);
    } else if (cls == null &&
        (type == 'Directory' || type == 'File' || type == 'Uri')) {
      yield _unknown;
    } else {
      // 别的类的实例：不是路径（取字段时按构造实参追）。
      yield _Other(named, args, env, cls);
    }
  }

  Iterable<_Val> _invocation(MethodInvocation x, _Env? env, int depth) sync* {
    final String name = x.methodName.name;
    final Expression? target = x.realTarget;
    final ArgumentList args = x.argumentList;
    // 构造调用（未解析树里 `Directory('x')`、`io.Directory('x')` 是方法调用）。
    if (target == null &&
        const <String>{'Directory', 'File', 'Glob'}.contains(name) &&
        !_isShadowedLocally(x, name) &&
        _index.resolveTypeDecl(name, x) == null) {
      yield* _creation(name, null, args, env, depth, at: x);
      return;
    }
    if (target is SimpleIdentifier &&
        !_isShadowedLocally(x, target.name) &&
        _index.isIoPrefix(x, target.name) &&
        const <String>{'Directory', 'File'}.contains(name)) {
      yield* _creation(name, null, args, env, depth, at: x);
      return;
    }
    if (target is SimpleIdentifier &&
        const <String>{'Directory', 'File', 'Uri'}.contains(target.name) &&
        !_isShadowedLocally(x, target.name) &&
        _index.resolveTypeDecl(target.name, x) == null) {
      yield* _creation(target.name, name, args, env, depth, at: x);
      return;
    }
    if (target is PrefixedIdentifier &&
        !_isShadowedLocally(x, target.prefix.name) &&
        _index.isIoPrefix(x, target.prefix.name) &&
        const <String>{
          'Directory',
          'File',
          'Uri',
        }.contains(target.identifier.name)) {
      yield* _creation(target.identifier.name, name, args, env, depth, at: x);
      return;
    }
    // path 包：任意前缀别名或不带前缀（被局部声明或本库顶层声明遮住的除外）。
    final String? fromLib = _index.libOf(x);
    final bool pathCall =
        (target is SimpleIdentifier &&
            !_isShadowedLocally(x, target.name) &&
            _index.isPathPrefix(x, target.name)) ||
        (target == null &&
            !_isShadowedLocally(x, name) &&
            fromLib != null &&
            !_index.libDeclaresTopLevel(fromLib, name) &&
            _index.importsPathUnprefixed(x, name));
    if (pathCall) {
      final List<Expression> a = <Expression>[
        for (final Argument arg in args.arguments)
          if (arg is! NamedArgument) arg.argumentExpression,
      ];
      switch (name) {
        case 'join':
          yield* _join(a, env, depth);
          return;
        case 'normalize' || 'absolute' || 'canonicalize':
          if (a.isNotEmpty) yield* _eval(a.first, env, depth);
          return;
        case 'dirname':
          if (a.isNotEmpty) yield* _parent(_eval(a.first, env, depth));
          return;
        case 'relative':
          if (a.isNotEmpty) yield* _relative(a.first, args, env, depth);
          return;
      }
    }
    if (target != null &&
        const <String>{'createTemp', 'createTempSync'}.contains(name)) {
      yield _temp;
      return;
    }
    // 只换分隔符的字符串改写：`.replaceAll(r'\', '/')`。
    if (target != null &&
        (name == 'replaceAll' || name == 'replaceFirst') &&
        args.arguments.isNotEmpty &&
        args.arguments.first.argumentExpression is SimpleStringLiteral &&
        (args.arguments.first.argumentExpression as SimpleStringLiteral)
                .value ==
            r'\') {
      yield* _passthrough(target, env, depth);
      return;
    }
    if (target != null &&
        const <String>{
          'trim',
          'resolveSymbolicLinksSync',
          'resolveSymbolicLinks',
          'toFilePath',
          'toString',
        }.contains(name)) {
      yield* _passthrough(target, env, depth);
      return;
    }
    // 按声明作用域解析程序里声明的函数 / 方法：带着本调用点的绑定进函数体取 return。
    final List<_Callable> decls = _resolveCallTargets(x);
    if (decls.isEmpty) {
      // 构造调用（未解析树里不带 const/new 的构造调用是 MethodInvocation）：不是路径。
      if (target == null && _looksLikeTypeName(name)) {
        yield _Other(null, args, env, _index.resolveClass(name, x));
        return;
      }
      if (target is SimpleIdentifier && !_isShadowedLocally(x, target.name)) {
        if (_index.isImportPrefix(x, target.name) && _looksLikeTypeName(name)) {
          yield _Other(
            null,
            args,
            env,
            _index.resolveClass(name, x, prefix: target.name),
          );
          return;
        }
        final ClassDeclaration? cls = _index.resolveClass(target.name, x);
        if (cls != null && _index.hasConstructor(cls, name)) {
          yield _Other(name, args, env, cls);
          return;
        }
      }
      if (target is PrefixedIdentifier &&
          !_isShadowedLocally(x, target.prefix.name) &&
          _index.isImportPrefix(x, target.prefix.name)) {
        final ClassDeclaration? cls = _index.resolveClass(
          target.identifier.name,
          x,
          prefix: target.prefix.name,
        );
        if (cls != null && _index.hasConstructor(cls, name)) {
          yield _Other(name, args, env, cls);
          return;
        }
      }
      yield _unknown;
      return;
    }
    for (final _Callable c in decls) {
      final AstNode node = c.node;
      final _Src? callReceiver = node is MethodDeclaration && !node.isStatic
          ? (target == null ||
                    target is ThisExpression ||
                    target is SuperExpression
                ? env?.receiver
                : _ExprSrc(target, env))
          : null;
      final _Env bound = _bind(c.params, args, env, receiver: callReceiver);
      final List<Expression> returns = c.returns;
      if (returns.isEmpty) {
        yield _unknown;
        continue;
      }
      for (final Expression r in returns) {
        yield* _eval(r, bound, depth + 1);
      }
    }
  }

  /// `p.relative(x, from: f)`：只认 `f` 是仓库根或 `fushi/`（工作目录）的写法；其余追不到。
  Iterable<_Val> _relative(
    Expression x,
    ArgumentList args,
    _Env? env,
    int depth,
  ) sync* {
    Expression? from;
    for (final Argument arg in args.arguments) {
      if (arg is NamedArgument && arg.name.lexeme == 'from') {
        from = arg.argumentExpression;
      }
    }
    final List<_Val> bases = from == null
        ? <_Val>[const _Path('')]
        : _eval(from, env, depth).toList();
    for (final _Val base in bases) {
      for (final _Val v in _eval(x, env, depth)) {
        if (base is _Path && !base.prefixUnknown && v is _Path) {
          final String b = joinRepoPath('fushi', base.text);
          final String r = v.prefixUnknown
              ? joinRepoPath('', v.text)
              : joinRepoPath('fushi', v.text);
          if (b.isEmpty && !r.startsWith('..')) {
            // 仓库根相对：记成「前缀追不到 + 尾巴」，再接回仓库根（`p.join(repo, rel)`）
            // 或单独使用都按仓库根解读。
            yield _Path(r, prefixUnknown: true, origin: v.origin);
            continue;
          }
          if (b == 'fushi' && r.startsWith('fushi/')) {
            yield _Path(r.substring('fushi/'.length), origin: v.origin);
            continue;
          }
        }
        yield v is _Temp ? _temp : _unknown;
      }
    }
  }

  _Env _bind(
    FormalParameterList? params,
    ArgumentList args,
    _Env? env, {
    _Src? receiver,
  }) {
    final Map<FormalParameter, List<_Src>> b = <FormalParameter, List<_Src>>{};
    final List<Expression> positional = <Expression>[
      for (final Argument a in args.arguments)
        if (a is! NamedArgument) a.argumentExpression,
    ];
    int i = 0;
    for (final FormalParameter p in params?.parameters ?? <FormalParameter>[]) {
      final String? n = p.name?.lexeme;
      if (n == null) continue;
      if (p.isNamed) {
        for (final Argument a in args.arguments) {
          if (a is NamedArgument && a.name.lexeme == n) {
            b[p] = <_Src>[_ExprSrc(a.argumentExpression, env)];
          }
        }
        if (!b.containsKey(p)) {
          final Expression? dv = _defaultValue(p);
          if (dv != null) b[p] = <_Src>[_ExprSrc(dv, null)];
        }
      } else {
        if (i < positional.length) {
          b[p] = <_Src>[_ExprSrc(positional[i], env)];
        } else {
          final Expression? dv = _defaultValue(p);
          if (dv != null) b[p] = <_Src>[_ExprSrc(dv, null)];
        }
        i++;
      }
    }
    return _Env(b, receiver: receiver);
  }

  Expression? _defaultValue(FormalParameter p) => p.defaultClause?.value;

  Iterable<_Val> _parent(Iterable<_Val> vals) sync* {
    for (final _Val v in vals) {
      if (v is _Path) {
        yield _Path(
          v.text.isEmpty ? '..' : '${v.text}/..',
          prefixUnknown: v.prefixUnknown,
          origin: v.origin,
        );
      } else {
        yield v;
      }
    }
  }

  /// `a.b`：属性 / 静态成员 / 导入前缀成员。
  Iterable<_Val> _member(
    Expression target,
    String name,
    _Env? env,
    int depth,
  ) sync* {
    // `x.split(<分隔符>).last`：路径的最后一段。
    if (name == 'last' &&
        target is MethodInvocation &&
        target.methodName.name == 'split' &&
        target.realTarget != null &&
        target.argumentList.arguments.length == 1 &&
        _isSeparator(target.argumentList.arguments.single.argumentExpression)) {
      for (final _Val v in _eval(target.realTarget!, env, depth)) {
        yield _basename(v);
      }
      return;
    }
    if (target is SimpleIdentifier &&
        !_isShadowedLocally(target, target.name)) {
      if (target.name == 'Platform' && name == 'pathSeparator') {
        yield const _Path('/');
        return;
      }
      if (target.name == 'Directory') {
        if (name == 'current') {
          yield const _Path('.');
        } else if (name == 'systemTemp') {
          yield _temp;
        } else {
          yield _unknown;
        }
        return;
      }
      if (_index.isImportPrefix(target, target.name)) {
        final _VarSources vs = _prefixedTopLevelSources(
          target,
          target.name,
          name,
        );
        if (vs.values.isEmpty || vs.opaque) {
          yield _unknown;
        } else {
          for (final Expression f in vs.values) {
            yield* _eval(f, null, depth + 1);
          }
        }
        return;
      }
      final AstNode? typeDecl = _index.resolveTypeDecl(target.name, target);
      if (typeDecl != null) {
        if (name.startsWith('_') &&
            _index.libOf(typeDecl) != _index.libOf(target)) {
          yield _unknown;
          return;
        }
        final _VarSources vs = _staticFieldSources(typeDecl, name);
        if (!vs.isEmpty) {
          if (vs.opaque) {
            yield _unknown;
            return;
          }
          for (final Expression f in vs.values) {
            yield* _eval(f, null, depth + 1);
          }
          return;
        }
      }
    } else if (target is PrefixedIdentifier &&
        !_isShadowedLocally(target, target.prefix.name) &&
        _index.isImportPrefix(target, target.prefix.name)) {
      if (_index.isIoPrefix(target, target.prefix.name)) {
        if (target.identifier.name == 'Platform' && name == 'pathSeparator') {
          yield const _Path('/');
          return;
        }
        if (target.identifier.name == 'Directory') {
          if (name == 'current') {
            yield const _Path('.');
          } else if (name == 'systemTemp') {
            yield _temp;
          } else {
            yield _unknown;
          }
          return;
        }
      }
      final AstNode? typeDecl = _index.resolveTypeDecl(
        target.identifier.name,
        target,
        prefix: target.prefix.name,
      );
      if (typeDecl != null) {
        if (name.startsWith('_') &&
            _index.libOf(typeDecl) != _index.libOf(target)) {
          yield _unknown;
          return;
        }
        final _VarSources vs = _staticFieldSources(typeDecl, name);
        if (!vs.isEmpty) {
          if (vs.opaque) {
            yield _unknown;
            return;
          }
          for (final Expression f in vs.values) {
            yield* _eval(f, null, depth + 1);
          }
          return;
        }
      }
    }
    for (final _Val v in _eval(target, env, depth)) {
      if (v is _Other) {
        // 别的类的实例：字段按构造调用的 `this.字段` 实参追，追不到就是追不到。
        yield* _objectField(v, name, depth + 1);
      } else if (name == 'path' || name == 'absolute' || name == 'uri') {
        yield v;
      } else if (name == 'parent') {
        yield* _parent(<_Val>[v]);
      } else {
        yield v is _Temp ? _temp : _unknown;
      }
    }
  }

  /// 构造调用 [obj] 的字段 [name]：本程序里声明的类、构造函数有 `this.name` 形参的，取那个
  /// 实参（没传取默认值）；字段有初值的取初值。
  Iterable<_Val> _objectField(_Other obj, String name, int depth) sync* {
    final ArgumentList? args = obj.args;
    final ClassDeclaration? cls = obj.cls;
    if (cls == null || args == null || cls.body is! BlockClassBody) {
      yield _unknown;
      return;
    }
    bool found = false;
    for (final ClassMember m in (cls.body as BlockClassBody).members) {
      if (m is ConstructorDeclaration && m.name?.lexeme == obj.named) {
        for (final FormalParameter p in m.parameters.parameters) {
          if (p is FieldFormalParameter && p.name.lexeme == name) {
            found = true;
            final List<_Src>? bound = _bind(
              m.parameters,
              args,
              obj.env,
            ).bindings[p];
            if (bound == null) {
              yield _unknown;
            } else {
              yield* _srcVals(bound, depth);
            }
          }
        }
      }
    }
    if (found) return;
    final _VarSources init = _fieldValues(cls, name);
    if (init.values.isEmpty || init.opaque) {
      yield _unknown;
      return;
    }
    final _Env fieldEnv = _Env(
      const <FormalParameter, List<_Src>>{},
      receiver: _ValSrc(obj),
    );
    for (final Expression e in init.values) {
      final _Env? eEnv =
          identical(e.thisOrAncestorOfType<ClassDeclaration>(), cls)
          ? fieldEnv
          : null;
      yield* _eval(e, eEnv, depth);
    }
  }

  bool _hasInstanceFieldOrGetter(ClassDeclaration cls, String name) {
    final Set<AstNode> seen = <AstNode>{};
    final List<AstNode> queue = <AstNode>[cls];
    while (queue.isNotEmpty) {
      final AstNode cur = queue.removeAt(0);
      if (!seen.add(cur)) continue;
      for (final ClassMember m in _typeDeclMembers(cur)) {
        if (m is FieldDeclaration &&
            !m.isStatic &&
            m.fields.variables.any(
              (VariableDeclaration v) => v.name.lexeme == name,
            )) {
          return true;
        }
        if (m is MethodDeclaration &&
            !m.isStatic &&
            m.isGetter &&
            m.name.lexeme == name) {
          return true;
        }
      }
      queue.addAll(_index.supertypesOf(cur));
    }
    return false;
  }

  Iterable<_Val> _receiverField(_Src receiver, String name, int depth) sync* {
    if (depth > _kEvalDepth) {
      yield _unknown;
      return;
    }
    final Object key = switch (receiver) {
      _ExprSrc(:final Expression expr, :final _Env? env) => (
        'recvField',
        expr,
        env,
        name,
      ),
      _ValSrc(:final _Val val) => ('recvFieldVal', val, name),
    };
    if (!_active.add(key)) return;
    try {
      for (final _Val v in _srcVals(<_Src>[receiver], depth)) {
        if (v is _Other) {
          yield* _objectField(v, name, depth + 1);
        } else {
          yield _unknown;
        }
      }
    } finally {
      _active.remove(key);
    }
  }

  Iterable<_Val> _interpolation(
    StringInterpolation x,
    _Env? env,
    int depth,
  ) sync* {
    final List<Expression> parts = <Expression>[];
    final List<String?> texts = <String?>[];
    for (final InterpolationElement el in x.elements) {
      if (el is InterpolationString) {
        parts.add(x);
        texts.add(el.value);
      } else if (el is InterpolationExpression) {
        parts.add(el.expression);
        texts.add(null);
      }
    }
    List<_Val> acc = <_Val>[_Path('', origin: _pathOf(x))];
    for (int i = 0; i < parts.length; i++) {
      final List<_Val> vals = texts[i] != null
          ? <_Val>[_Path(texts[i]!)]
          : _eval(parts[i], env, depth).toList();
      acc = _combine(acc, vals, (String a, String b) => a + b);
    }
    yield* acc;
  }

  Iterable<_Val> _concat(List<Expression> parts, _Env? env, int depth) sync* {
    List<_Val> acc = <_Val>[const _Path('')];
    for (final Expression part in parts) {
      acc = _combine(
        acc,
        _eval(part, env, depth).toList(),
        (String a, String b) => a + b,
      );
    }
    yield* acc;
  }

  Iterable<_Val> _join(List<Expression> parts, _Env? env, int depth) sync* {
    List<_Val> acc = <_Val>[const _Path('')];
    for (final Expression part in parts) {
      acc = _combine(
        acc,
        _eval(part, env, depth).toList(),
        (String a, String b) => a.isEmpty ? b : (b.isEmpty ? a : '$a/$b'),
        resetOnAbs: true,
      );
    }
    yield* acc;
  }

  /// 逐段拼接：临时目录污染整条路径；中间追不到的段让结果变成「前缀追不到」。
  List<_Val> _combine(
    List<_Val> acc,
    List<_Val> vals,
    String Function(String, String) cat, {
    bool resetOnAbs = false,
  }) {
    if (vals.isEmpty) vals = <_Val>[_unknown];
    final List<_Val> out = <_Val>[];
    for (final _Val a in acc) {
      for (final _Val v in vals) {
        if (a is _Temp || v is _Temp) {
          out.add(_temp);
        } else if (resetOnAbs &&
            v is _Path &&
            !v.prefixUnknown &&
            _isAbsPath(v.text)) {
          out.add(v);
        } else if (a is _Other || v is _Other) {
          out.add(_unknown);
        } else if (a is _Path && v is _Path) {
          out.add(
            v.prefixUnknown
                ? v
                : _Path(
                    cat(a.text, v.text),
                    prefixUnknown: a.prefixUnknown,
                    origin: v.origin ?? a.origin,
                  ),
          );
        } else if (a is _Path && a.text.isEmpty && !a.prefixUnknown) {
          // 开头就追不到：记成「前缀追不到」，后面的字面量尾巴还能认。
          out.add(const _Path('', prefixUnknown: true));
        } else if (a is _Path) {
          // 已有内容后面接一段追不到的：整条追不到。
          out.add(_unknown);
        } else {
          out.add(_unknown);
        }
      }
    }
    final Set<String> seen = <String>{};
    return <_Val>[
      for (final _Val v in out)
        if (seen.add(switch (v) {
          _Path() => 'p${v.prefixUnknown}|${v.text}|${v.origin}',
          _Temp() => 't',
          _Unknown() => 'u',
          _Other() => 'o',
        }))
          v,
    ];
  }

  // ---- 标识符 ---------------------------------------------------------------

  Iterable<_Val> _identifier(SimpleIdentifier id, _Env? env, int depth) sync* {
    final String name = id.name;
    final AstNode? localDecl = _resolveLocalDecl(id, name);
    final List<_Val>? narrowed = localDecl == null
        ? null
        : env?.narrowed[localDecl];
    if (narrowed != null) {
      yield* narrowed;
      return;
    }
    switch (localDecl) {
      case FormalParameter():
        final List<_Src>? bound = env?.bindings[localDecl];
        if (bound != null) {
          yield* _srcVals(bound, depth + 1);
          return;
        }
        // 集合方法回调形参：被迭代集合的元素。
        final Expression? over = _closureIterableFor(localDecl);
        if (over != null) {
          yield* _elementsVals(over, env, depth + 1);
          return;
        }
        // 函数 / 方法 / 构造形参：按声明作用域取全部调用点的实参。
        final _ParamSite? param = _paramSiteFor(localDecl);
        if (param != null) {
          yield* _paramValues(param, depth + 1);
          return;
        }
        yield _unknown;
        return;
      case DeclaredIdentifier():
        final AstNode? parent = localDecl.parent;
        if (parent is ForEachPartsWithDeclaration) {
          yield* _elementsVals(parent.iterable, env, depth + 1);
        } else {
          yield _unknown;
        }
        return;
      case VariableDeclaration():
        final _VarSources local = _localSourcesFor(localDecl);
        if (local.values.isEmpty || local.opaque) {
          yield _unknown;
          return;
        }
        // 单一初值且无写回的局部别名分支因子为 1，且受同一函数体有限声明数与 `_active` 约束，
        // 不消耗跨过程递归预算，避免长链临时目录包装被提前截断成 `_unknown`。
        final int nextDepth =
            local.values.length == 1 &&
                (local.writes == null || local.writes!.values.isEmpty) &&
                !local.mutated
            ? depth
            : depth + 1;
        for (final Expression l in local.values) {
          yield* _eval(l, env, nextDepth);
        }
        return;
      case CatchClauseParameter() || FunctionDeclaration():
        yield _unknown;
        return;
      case null:
        break;
      default:
        yield _unknown;
        return;
    }
    // 所在类 / mixin / enum / extension 的字段：初值、类内赋值、`this.x` 构造形参在构造调用点的实参。
    final AstNode? enc = _enclosingTypeDecl(id);
    if (enc != null) {
      final bool staticOnly = _inStaticMember(id);
      if (enc is ClassDeclaration && !staticOnly) {
        final _Src? boundReceiver = env?.receiver;
        if (boundReceiver != null && _hasInstanceFieldOrGetter(enc, name)) {
          yield* _receiverField(boundReceiver, name, depth + 1);
          return;
        }
        final _VarSources fields = _fieldValues(enc, name);
        final List<_Src> ctor = _fieldFormalSources(enc, name);
        if (!fields.isEmpty || ctor.isNotEmpty) {
          if (fields.opaque) {
            yield _unknown;
            return;
          }
          for (final Expression f in fields.values) {
            yield* _eval(f, null, depth + 1);
          }
          yield* _srcVals(ctor, depth + 1);
          return;
        }
      }
      final _VarSources statics = _staticFieldSources(enc, name);
      if (!statics.isEmpty) {
        if (statics.opaque) {
          yield _unknown;
          return;
        }
        for (final Expression f in statics.values) {
          yield* _eval(f, null, depth + 1);
        }
        return;
      }
      if (_index.typeDeclHasMember(enc, name, staticOnly: staticOnly)) {
        yield _unknown;
        return;
      }
    }
    // 顶层常量 / 变量 / getter / 零参函数（按本库与无前缀 import 的可见性解析）。
    final _VarSources top = _topLevelSources(id, name);
    if (top.values.isEmpty || top.opaque) {
      yield _unknown;
      return;
    }
    for (final Expression t in top.values) {
      yield* _eval(t, null, depth + 1);
    }
  }

  Iterable<_Val> _srcVals(List<_Src> srcs, int depth) sync* {
    for (final _Src src in srcs) {
      switch (src) {
        case _ExprSrc(:final Expression expr, :final _Env? env):
          yield* _eval(expr, env, depth);
        case _ValSrc(:final _Val val):
          yield val;
      }
    }
  }

  /// 在 [at] 的声明作用域里无前缀访问顶层 [name]：本库优先（含 part 文件；即使无初值也遮住
  /// 外部导入），其次是无前缀 import 放行的公开顶层声明。
  _VarSources _topLevelSources(AstNode at, String name) {
    final String? fromLib = _index.libOf(at);
    if (fromLib == null) return _VarSources.of(const <Expression>[], null);
    if (_index.libDeclaresTopLevel(fromLib, name)) {
      return _index.libDeclaresTopValue(fromLib, name)
          ? _topLevelSourcesForLib(fromLib, name)
          : _VarSources.of(const <Expression>[], null);
    }
    if (name.startsWith('_')) return _VarSources.of(const <Expression>[], null);
    final List<String> declLibs = <String>[
      for (final String lib in _index.importedLibs(fromLib, null, name))
        if (_index.libDeclaresTopValue(lib, name)) lib,
    ];
    return _mergeTopLevelSources(declLibs, name);
  }

  /// 通过 import 前缀 `prefix.name` 访问公开顶层变量 / getter / 零参函数。
  _VarSources _prefixedTopLevelSources(AstNode at, String prefix, String name) {
    final String? fromLib = _index.libOf(at);
    if (fromLib == null || name.startsWith('_')) {
      return _VarSources.of(const <Expression>[], null);
    }
    final List<String> declLibs = <String>[
      for (final String lib in _index.importedLibs(fromLib, prefix, name))
        if (_index.libDeclaresTopValue(lib, name)) lib,
    ];
    return _mergeTopLevelSources(declLibs, name);
  }

  _VarSources _mergeTopLevelSources(List<String> declLibs, String name) {
    if (declLibs.isEmpty) return _VarSources.of(const <Expression>[], null);
    if (declLibs.length == 1) {
      return _topLevelSourcesForLib(declLibs.single, name);
    }
    final List<Expression> init = <Expression>[];
    final _Writes w = _Writes(name);
    for (final String lib in declLibs) {
      init.addAll(_index.topLevelValuesInLib(lib, name));
      w.absorb(_topWritesFor(lib, name));
    }
    return _VarSources.of(init, w);
  }

  _VarSources _topLevelSourcesForLib(String declLib, String name) =>
      _VarSources.of(
        _index.topLevelValuesInLib(declLib, name),
        _topWritesFor(declLib, name),
      );

  /// 声明库 [declLib] 的顶层变量 [name] 在所有可见使用方里的写（无前缀裸写与 `prefix.name` 写，
  /// 跳过被局部变量 / 形参 / 所在类成员 / 别库同名顶层声明遮住的写）。
  _Writes _topWritesFor(String declLib, String name) =>
      _topWrites.putIfAbsent('$declLib|$name', () {
        final _Writes out = _Writes(name);
        for (final _Consumer c in _index.visibleConsumers(declLib, name)) {
          final List<CompilationUnit> libUnits = _index.unitsOfLib(c.libId);
          if (c.unprefixed &&
              (c.libId == declLib ||
                  !_index.libDeclaresTopLevel(c.libId, name))) {
            final _Writes bare = _Writes(
              name,
              skip: (SimpleIdentifier site) => _isShadowedLocally(site, name),
            );
            for (final CompilationUnit u in libUnits) {
              u.accept(bare);
            }
            out.absorb(bare);
          }
          for (final String prefix in c.prefixes) {
            final _Writes pref = _Writes(
              name,
              qualifier: prefix,
              skip: (SimpleIdentifier site) => _isShadowedLocally(site, prefix),
            );
            for (final CompilationUnit u in libUnits) {
              u.accept(pref);
            }
            out.absorb(pref);
          }
        }
        return out;
      });

  final Map<String, _Writes> _topWrites = <String, _Writes>{};
  final Map<String, _Writes> _staticWritesCache = <String, _Writes>{};
  final Map<String, _Writes> _memberWritesCache = <String, _Writes>{};

  /// 类型声明 [typeDecl] 的静态字段 / getter [name] 的初值与所有可见使用方对它的写。
  _VarSources _staticFieldSources(AstNode typeDecl, String name) {
    final (bool declared, List<Expression> init) = _index.staticFieldsOf(
      typeDecl,
      name,
    );
    if (!declared) return _VarSources.of(const <Expression>[], null);
    return _VarSources.of(init, _staticWritesFor(typeDecl, name));
  }

  /// 类型 [typeDecl] 的静态字段 [name] 的写：类体里未遮蔽的裸写，以及所有可见使用方的
  /// `Cls.name` / `prefix.Cls.name` 写。
  _Writes _staticWritesFor(AstNode typeDecl, String name) {
    final String? declLib = _index.libOf(typeDecl);
    final String? className = _typeDeclName(typeDecl);
    final String key =
        '${declLib ?? ''}|${className ?? ''}|${typeDecl.offset}|$name';
    return _staticWritesCache.putIfAbsent(key, () {
      final _Writes out = _Writes(name);
      final _Writes inner = _Writes(
        name,
        skip: (SimpleIdentifier site) => _resolveLocalDecl(site, name) != null,
      );
      typeDecl.accept(inner);
      out.absorb(inner);
      if (declLib == null || className == null) return out;
      final List<_Consumer> consumers =
          (className.startsWith('_') || name.startsWith('_'))
          ? <_Consumer>[
              (libId: declLib, unprefixed: true, prefixes: const <String>{}),
            ]
          : _index.visibleConsumers(declLib, className);
      for (final _Consumer c in consumers) {
        final List<CompilationUnit> libUnits = _index.unitsOfLib(c.libId);
        if (c.unprefixed &&
            (c.libId == declLib ||
                !_index.libDeclaresTopLevel(c.libId, className))) {
          final _Writes qual = _Writes(
            name,
            qualifier: className,
            skip: (SimpleIdentifier site) =>
                _isShadowedLocally(site, className),
          );
          for (final CompilationUnit u in libUnits) {
            u.accept(qual);
          }
          out.absorb(qual);
        }
        for (final String prefix in c.prefixes) {
          final _Writes prefQual = _Writes(
            name,
            qualifier: className,
            qualifierPrefix: prefix,
            skip: (SimpleIdentifier site) => _isShadowedLocally(site, prefix),
          );
          for (final CompilationUnit u in libUnits) {
            u.accept(prefQual);
          }
          out.absorb(prefQual);
        }
      }
      return out;
    });
  }

  /// 类 [cls] 里实例字段 [name] 的初值、类内赋值（跳过被局部声明遮蔽的裸写）与类外实例写
  /// （私有类 / 私有字段只扫同库，公开字段排除 import 前缀、静态类与不兼容接收者类型）。
  _VarSources _fieldValues(ClassDeclaration cls, String name) {
    final List<Expression> out = <Expression>[];
    if (cls.body is! BlockClassBody) return _VarSources.of(out, null);
    bool isField = false;
    for (final ClassMember c in (cls.body as BlockClassBody).members) {
      if (c is FieldDeclaration && !c.isStatic) {
        for (final VariableDeclaration v in c.fields.variables) {
          if (v.name.lexeme == name) {
            isField = true;
            if (v.initializer != null) out.add(v.initializer!);
          }
        }
      } else if (c is MethodDeclaration &&
          !c.isStatic &&
          c.name.lexeme == name &&
          c.isGetter) {
        isField = true;
        out.addAll(_returnsOf(c.body));
      }
    }
    if (!isField) return _VarSources.of(out, null);
    final _Writes w = _Writes(
      name,
      fieldsToo: true,
      skip: (SimpleIdentifier site) {
        final AstNode? p = site.parent;
        if (p is PropertyAccess &&
            identical(p.propertyName, site) &&
            p.realTarget is ThisExpression) {
          return false;
        }
        return _resolveLocalDecl(site, name) != null;
      },
    );
    cls.accept(w);
    w.absorb(_memberWritesFor(cls, name));
    return _VarSources.of(out, w);
  }

  _Writes _memberWritesFor(ClassDeclaration cls, String name) {
    final String? declLib = _index.libOf(cls);
    final String clsName = cls.namePart.typeName.lexeme;
    final bool libPrivate = clsName.startsWith('_') || name.startsWith('_');
    final String key = '${declLib ?? ''}|$clsName|${cls.offset}|$name';
    return _memberWritesCache.putIfAbsent(key, () {
      final _Writes m = _Writes(
        name,
        memberOnly: true,
        skip: (SimpleIdentifier site) => _skipMemberWrite(site, cls),
      );
      final Iterable<CompilationUnit> targetUnits =
          libPrivate && declLib != null
          ? _index.unitsOfLib(declLib)
          : units.values;
      for (final CompilationUnit u in targetUnits) {
        u.accept(m);
      }
      return m;
    });
  }

  bool _skipMemberWrite(SimpleIdentifier site, ClassDeclaration cls) {
    final AstNode? p = site.parent;
    if (p is PrefixedIdentifier && identical(p.identifier, site)) {
      if (!_isShadowedLocally(p, p.prefix.name)) {
        if (_index.isImportPrefix(p, p.prefix.name)) return true;
        if (_index.resolveTypeDecl(p.prefix.name, p) != null) return true;
      }
      final ({AstNode? decl, String name})? known = _knownReceiverType(
        p.prefix,
      );
      if (known != null && !_typeCompatibleWithOwner(known, cls)) return true;
    } else if (p is PropertyAccess && identical(p.propertyName, site)) {
      final Expression recv = p.realTarget;
      if (recv is PrefixedIdentifier &&
          !_isShadowedLocally(p, recv.prefix.name) &&
          _index.isImportPrefix(p, recv.prefix.name) &&
          _index.resolveTypeDecl(
                recv.identifier.name,
                p,
                prefix: recv.prefix.name,
              ) !=
              null) {
        return true;
      }
      final ({AstNode? decl, String name})? known = _knownReceiverType(recv);
      if (known != null && !_typeCompatibleWithOwner(known, cls)) return true;
    }
    return false;
  }

  /// 类 [cls] 的 `this.name` 构造形参在可见构造调用点的实参（与默认值）。
  List<_Src> _fieldFormalSources(ClassDeclaration cls, String name) {
    final List<_Src> out = <_Src>[];
    final String className = cls.namePart.typeName.lexeme;
    final ClassBody body = cls.body;
    if (body is! BlockClassBody) return out;
    for (final ClassMember m in body.members) {
      if (m is! ConstructorDeclaration) continue;
      for (final FormalParameter p in m.parameters.parameters) {
        if (p is FieldFormalParameter && p.name.lexeme == name) {
          for (final ArgumentList args in _constructorCallsFor(
            cls,
            m.name?.lexeme,
          )) {
            out.addAll(
              _bind(m.parameters, args, null).bindings[p] ?? const <_Src>[],
            );
          }
          final Expression? dv = _defaultValue(p);
          if (dv != null) out.add(_ExprSrc(dv, null));
          if (summary &&
              !className.startsWith('_') &&
              !(m.name?.lexeme.startsWith('_') ?? false)) {
            final String? ctor = m.name?.lexeme;
            out.add(
              _sentinel(
                'c:$className${ctor == null ? '' : '.$ctor'}#'
                '${_paramKey(m.parameters, name)}',
              ),
            );
          }
        }
      }
    }
    return out;
  }

  /// 形参 [site] 在可见调用点的实参；函数以 tear-off 交给集合方法（`roots.expand(_scan)`、
  /// `roots.expand(h.scan)`）的，第一个位置形参取那个集合的元素。
  List<_Src> _paramSources(_ParamSite site, int depth) {
    final List<_Src> out = <_Src>[
      for (final ArgumentList args in _callsForParamSite(site))
        ...?_bind(site.params, args, null).bindings[site.param],
    ];
    final List<FormalParameter> ps = site.params.parameters.toList();
    if (ps.isNotEmpty && identical(ps.first, site.param)) {
      for (final MethodInvocation call in _tearOffsForParamSite(site)) {
        final Expression? over = receiverOf(call);
        final List<_Src>? els = over == null
            ? null
            : _elements(over, null, depth + 1);
        out.addAll(els ?? <_Src>[const _ValSrc(_unknown)]);
      }
    }
    if (summary && site.exported) out.add(_sentinel(_siteKey(site)));
    return out;
  }

  Iterable<_Val> _paramValues(_ParamSite site, int depth) sync* {
    final List<_Src> srcs = _paramSources(site, depth);
    if (srcs.isEmpty) {
      yield _unknown;
      return;
    }
    yield* _srcVals(srcs, depth);
  }

  /// 集合表达式的元素取值。
  Iterable<_Val> _elementsVals(Expression e, _Env? env, int depth) sync* {
    final List<_Src>? els = _elements(e, env, depth);
    if (els == null) {
      yield _unknown;
      return;
    }
    yield* _srcVals(els, depth);
  }

  /// 列目录调用得到的子项：`<目录>/*`。
  /// 路径 [v] 的最后一段（`packages/*` → `*`）；不是具体一段的（空、`.`、`..`）追不到。
  _Val _basename(_Val v) {
    if (v is! _Path) return _unknown;
    final String last = v.text.split('/').last;
    return last.isEmpty || last == '.' || last == '..'
        ? _unknown
        : _Path(last, origin: v.origin);
  }

  /// `split` 的实参只按路径分隔符切：`'/'`、`r'\'`、`Platform.pathSeparator`、只含 `/` `\`
  /// 的字符类 `RegExp(r'[/\\]')`。
  static bool _isSeparator(Expression e) {
    final Expression x = e.unParenthesized;
    if (x is SimpleStringLiteral) return x.value == '/' || x.value == r'\';
    if (x is PrefixedIdentifier) {
      return x.prefix.name == 'Platform' &&
          x.identifier.name == 'pathSeparator';
    }
    if (x is InstanceCreationExpression || x is MethodInvocation) {
      final ArgumentList args = x is InstanceCreationExpression
          ? x.argumentList
          : (x as MethodInvocation).argumentList;
      final String type = x is InstanceCreationExpression
          ? constructedNameOf(x).type
          : (x as MethodInvocation).methodName.name;
      if (type != 'RegExp' || args.arguments.length != 1) return false;
      final Expression a = args.arguments.single.argumentExpression;
      return a is SimpleStringLiteral &&
          RegExp(r'^\[[/\\]+\]$').hasMatch(a.value);
    }
    return false;
  }

  _Val _child(_Val v) => switch (v) {
    _Path() => _Path(
      v.text.isEmpty ? '*' : '${v.text}/*',
      prefixUnknown: v.prefixUnknown,
      origin: v.origin,
    ),
    _Temp() => _temp,
    _ => _unknown,
  };

  /// 集合表达式的元素来源；追不到返回 null。
  List<_Src>? _elements(Expression e, _Env? env, int depth) {
    if (depth > _kElementsDepth) return null;
    final Expression x = e.unParenthesized;
    switch (x) {
      case AwaitExpression():
        return _elements(x.expression, env, depth + 1);
      case AsExpression():
        return _elements(x.expression, env, depth + 1);
      case CascadeExpression():
        // `<T>[…]..add(e)..addAll(xs)`：初值的元素加上级联写进去的。
        final Expression target = receiverOf(x)!;
        final List<_Src>? base = _elements(target, env, depth + 1);
        if (base == null) return null;
        final _Writes w = _Writes.exact(target);
        for (final Expression s in x.cascadeSections) {
          s.accept(w);
        }
        return _withWrites(base, w, env, depth);
      case ConditionalExpression():
        final List<_Src>? a = _elements(x.thenExpression, env, depth + 1);
        final List<_Src>? b = _elements(x.elseExpression, env, depth + 1);
        return a == null || b == null ? null : <_Src>[...a, ...b];
      case ListLiteral():
        return _collectionElements(x.elements, env, depth);
      case SetOrMapLiteral():
        return _collectionElements(x.elements, env, depth);
      case SimpleIdentifier():
        final String name = x.name;
        final AstNode? localDecl = _resolveLocalDecl(x, name);
        // 局部 / 顶层集合变量：初值与赋值之外，作用域里对它的写（`add` / `addAll` /
        // `insert` / `[i] = e` / 级联）也是元素；复合赋值等算不出的写就是追不到。
        _VarSources? vars;
        _Env? varEnv;
        final List<_Src> srcs;
        if (localDecl is FormalParameter) {
          final List<_Src>? bound = env?.bindings[localDecl];
          if (bound != null) {
            srcs = bound;
          } else {
            final Expression? over = _closureIterableFor(localDecl);
            if (over != null) {
              final List<_Src>? els = _elements(over, env, depth + 1);
              if (els == null) return null;
              srcs = els;
            } else {
              final _ParamSite? param = _paramSiteFor(localDecl);
              if (param == null) return null;
              srcs = _paramSources(param, depth);
            }
          }
        } else if (localDecl is DeclaredIdentifier) {
          final AstNode? p = localDecl.parent;
          if (p is! ForEachPartsWithDeclaration) return null;
          final List<_Src>? els = _elements(p.iterable, env, depth + 1);
          if (els == null) return null;
          srcs = els;
        } else if (localDecl is VariableDeclaration) {
          varEnv = env;
          vars = _localSourcesFor(localDecl);
          if (vars.opaque) return null;
          srcs = <_Src>[
            for (final Expression s in vars.values) _ExprSrc(s, varEnv),
          ];
        } else if (localDecl != null) {
          return null;
        } else {
          final AstNode? enc = _enclosingTypeDecl(x);
          final bool staticOnly = _inStaticMember(x);
          final ClassDeclaration? cls = enc is ClassDeclaration && !staticOnly
              ? enc
              : null;
          final _VarSources? field = cls == null
              ? null
              : _fieldValues(cls, name);
          final List<_Src> ctor = cls == null
              ? const <_Src>[]
              : _fieldFormalSources(cls, name);
          final _VarSources? statics = enc == null
              ? null
              : _staticFieldSources(enc, name);
          varEnv = null;
          if (field != null && (!field.isEmpty || ctor.isNotEmpty)) {
            vars = field;
            if (vars.opaque) return null;
            srcs = <_Src>[
              for (final Expression s in vars.values) _ExprSrc(s, null),
              ...ctor,
            ];
          } else if (statics != null && !statics.isEmpty) {
            vars = statics;
            if (vars.opaque) return null;
            srcs = <_Src>[
              for (final Expression s in vars.values) _ExprSrc(s, null),
            ];
          } else if (enc != null &&
              _index.typeDeclHasMember(enc, name, staticOnly: staticOnly)) {
            return null;
          } else {
            vars = _topLevelSources(x, name);
            if (vars.opaque) return null;
            srcs = <_Src>[
              for (final Expression s in vars.values) _ExprSrc(s, null),
            ];
          }
        }
        return _expandElementSources(srcs, vars?.writes, varEnv, depth);
      case PrefixedIdentifier():
        final String pName = x.prefix.name;
        final String idName = x.identifier.name;
        if (!_isShadowedLocally(x, pName)) {
          if (_index.isImportPrefix(x, pName)) {
            final _VarSources vars = _prefixedTopLevelSources(x, pName, idName);
            if (vars.opaque) return null;
            final List<_Src> srcs = <_Src>[
              for (final Expression s in vars.values) _ExprSrc(s, null),
            ];
            return _expandElementSources(srcs, vars.writes, null, depth);
          }
          final AstNode? typeDecl = _index.resolveTypeDecl(pName, x);
          if (typeDecl != null) {
            if (idName.startsWith('_') &&
                _index.libOf(typeDecl) != _index.libOf(x)) {
              return null;
            }
            final _VarSources vars = _staticFieldSources(typeDecl, idName);
            if (!vars.isEmpty) {
              if (vars.opaque) return null;
              final List<_Src> srcs = <_Src>[
                for (final Expression s in vars.values) _ExprSrc(s, null),
              ];
              return _expandElementSources(srcs, vars.writes, null, depth);
            }
          }
        }
        if (idName == 'values' || idName == 'keys') {
          return _mapEntries(x.prefix, idName);
        }
        return null;
      case MethodInvocation():
        return _invocationElements(x, env, depth);
      default:
        return null;
    }
  }

  List<_Src>? _expandElementSources(
    List<_Src> srcs,
    _Writes? writes,
    _Env? varEnv,
    int depth,
  ) {
    // 一个来源都没找到：只凭别处的写不能当成完整（初值可能在看不见的地方）。
    if (srcs.isEmpty) return null;
    final List<_Src> out = <_Src>[];
    for (final _Src s in srcs) {
      if (s is! _ExprSrc) return null;
      final List<_Src>? sub = _elements(s.expr, s.env, depth + 1);
      if (sub == null) return null;
      out.addAll(sub);
    }
    return writes == null ? out : _withWrites(out, writes, varEnv, depth);
  }

  List<_Src>? _invocationElements(MethodInvocation x, _Env? env, int depth) {
    final Expression? t = x.realTarget;
    final String n = x.methodName.name;
    final List<Argument> args = x.argumentList.arguments.toList();
    if (t != null && _isDirectoryListing(x)) {
      // 列目录：子项是 `<目录>/*`。
      return <_Src>[
        for (final _Val v in _eval(t, env, depth)) _ValSrc(_child(v)),
      ];
    }
    if (t != null &&
        const <String>{
          'toList',
          'toSet',
          'where',
          'whereType',
          'skip',
          'take',
          'cast',
        }.contains(n)) {
      return _elements(t, env, depth + 1);
    }
    if (t != null &&
        (n == 'map' || n == 'expand') &&
        args.length == 1 &&
        args.first is! NamedArgument) {
      final List<_Src>? base = _elements(t, env, depth + 1);
      if (base == null) return null;
      final Expression f = args.first.argumentExpression;
      // map(Directory.new) / map(File.new)：元素取值不变。
      if (n == 'map' &&
          ((f is PrefixedIdentifier &&
                  const <String>{'Directory', 'File'}.contains(f.prefix.name) &&
                  f.identifier.name == 'new') ||
              f is ConstructorReference)) {
        return base;
      }
      // 回调：函数字面量，或本程序里按声明作用域可见的函数 tear-off（`map(_rootOf)` / `map(h.rootOf)`）。
      final FormalParameterList? params;
      final List<Expression> bodies;
      if (f is FunctionExpression) {
        params = f.parameters;
        bodies = _returnsOf(f.body);
      } else if (f is SimpleIdentifier) {
        final List<_Callable> fns = _resolveBareCallable(f, f.name);
        if (fns.length != 1) return null;
        params = fns.single.params;
        bodies = fns.single.returns;
      } else if (f is PrefixedIdentifier) {
        final List<_Callable> fns = _resolvePrefixedTearOff(f);
        if (fns.length != 1) return null;
        params = fns.single.params;
        bodies = fns.single.returns;
      } else {
        return null;
      }
      final List<FormalParameter> ps =
          params?.parameters.toList() ?? <FormalParameter>[];
      final FormalParameter? firstParam = ps.isNotEmpty ? ps.first : null;
      if (firstParam == null || bodies.isEmpty) return null;
      final List<_Src> out = <_Src>[];
      for (final _Src el in base) {
        final _Env bound = _Env(<FormalParameter, List<_Src>>{
          ...?env?.bindings,
          firstParam: <_Src>[el],
        });
        for (final Expression b in bodies) {
          if (n == 'map') {
            out.add(_ExprSrc(b, bound));
          } else {
            final List<_Src>? sub = _elements(b, bound, depth + 1);
            if (sub == null) return null;
            out.addAll(sub);
          }
        }
      }
      return out;
    }
    final List<_Callable> decls = _resolveCallTargets(x);
    if (decls.isEmpty) return null;
    final List<_Src> out = <_Src>[];
    for (final _Callable c in decls) {
      final _Env bound = _bind(c.params, x.argumentList, env);
      if (c.returns.isEmpty) return null;
      for (final Expression r in c.returns) {
        final List<_Src>? sub = _elements(r, bound, depth + 1);
        if (sub == null) return null;
        out.addAll(sub);
      }
    }
    return out;
  }

  List<_Src>? _mapEntries(Expression mapExpr, String which) {
    Expression m = mapExpr.unParenthesized;
    if (m is SimpleIdentifier) {
      final AstNode? localDecl = _resolveLocalDecl(m, m.name);
      final _VarSources srcs;
      if (localDecl is VariableDeclaration) {
        srcs = _localSourcesFor(localDecl);
      } else if (localDecl != null) {
        return null;
      } else {
        final AstNode? enc = _enclosingTypeDecl(m);
        if (enc is ClassDeclaration && !_inStaticMember(m)) {
          final _VarSources field = _fieldValues(enc, m.name);
          srcs = field.isEmpty ? _topLevelSources(m, m.name) : field;
        } else {
          srcs = _topLevelSources(m, m.name);
        }
      }
      final _Writes? w = srcs.writes;
      if (srcs.mutated ||
          (w != null && _mayBeRewritten(w)) ||
          srcs.values.length != 1) {
        return null;
      }
      m = srcs.values.single.unParenthesized;
    }
    if (m is! SetOrMapLiteral) return null;
    return <_Src>[
      for (final CollectionElement el in m.elements)
        if (el is MapLiteralEntry)
          _ExprSrc(which == 'keys' ? el.key : el.value, null),
    ];
  }

  /// 局部变量声明 [decl] 的初值与作用域内写（跳过被内层同名变量 / 形参 / 闭包遮蔽的写）。
  _VarSources _localSourcesFor(VariableDeclaration decl) {
    final String name = decl.name.lexeme;
    AstNode? scope;
    for (AstNode? n = decl.parent; n != null; n = n.parent) {
      if (n is Block ||
          n is SwitchMember ||
          n is ForStatement ||
          n is ForElement) {
        scope = n;
        break;
      }
    }
    if (scope == null) {
      return _VarSources.of(<Expression>[?decl.initializer], null);
    }
    final _Writes w = _Writes(
      name,
      local: true,
      skip: (SimpleIdentifier site) =>
          !identical(_resolveLocalDecl(site, name), decl),
    );
    scope.accept(w);
    return _VarSources.of(<Expression>[?decl.initializer], w);
  }

  /// 集合变量除了 [w] 记下的写，还可能在别处被改：算不出的写、别名（赋给别的变量 / 字段、
  /// 放进别的集合、非局部变量被 return 出去）、交给不确定只读的调用。
  bool _mayBeRewritten(_Writes w) =>
      w.opaque ||
      w.aliased ||
      w.escapes.any((Expression u) => !_readOnlyUse(u, <Object>{}));

  /// [use]（一处实参）交给的调用只读不写：已知只读的名字（`expect`、`List.of`、
  /// `other.addAll(xs)` …），或程序里声明的函数且对应形参在函数体里不被写、不再外传
  /// （可传递；环上的调用各自查到自己的写）。
  bool _readOnlyUse(Expression use, Set<Object> seen) {
    final AstNode? p = use.parent;
    final ArgumentList? al = p is ArgumentList
        ? p
        : (p is NamedArgument && p.parent is ArgumentList
              ? p.parent! as ArgumentList
              : null);
    if (al == null) return false;
    final AstNode? call = al.parent;
    if (call is InstanceCreationExpression) {
      return _readOnlyCallees.contains(
        constructedNameOf(call).constructor ?? constructedNameOf(call).type,
      );
    }
    if (call is! MethodInvocation) return false;
    final String name = call.methodName.name;
    if (_readOnlyCallees.contains(name)) return true;
    final List<_Callable> decls = _resolveCallTargets(call);
    if (decls.isEmpty) return false;
    for (final _Callable c in decls) {
      final FormalParameter? param = _paramFor(c.params, al, use);
      final String? paramName = param?.name?.lexeme;
      if (param == null || paramName == null) return false;
      if (!seen.add((c.node, param))) continue;
      final _Writes w = _Writes(
        paramName,
        skip: (SimpleIdentifier site) =>
            !identical(_resolveLocalDecl(site, paramName), param),
      );
      c.node.accept(w);
      if (w.opaque || w.aliased || w.elems.isNotEmpty || w.iters.isNotEmpty) {
        return false;
      }
      if (w.escapes.any((Expression u) => !_readOnlyUse(u, seen))) return false;
    }
    return true;
  }

  /// [use] 在 [args] 里对应 [params] 的哪个形参节点。
  static FormalParameter? _paramFor(
    FormalParameterList? params,
    ArgumentList args,
    Expression use,
  ) {
    final List<FormalParameter> ps =
        params?.parameters.toList() ?? <FormalParameter>[];
    final AstNode? p = use.parent;
    if (p is NamedArgument) {
      final String n = p.name.lexeme;
      for (final FormalParameter f in ps) {
        if (f.isNamed && f.name?.lexeme == n) return f;
      }
      return null;
    }
    int i = 0;
    for (final Argument a in args.arguments) {
      if (a is NamedArgument) continue;
      if (identical(a, use)) break;
      i++;
    }
    final List<FormalParameter> positional = <FormalParameter>[
      for (final FormalParameter f in ps)
        if (!f.isNamed) f,
    ];
    return i < positional.length ? positional[i] : null;
  }

  /// [base] 加上 [w] 写进集合的元素；有算不出的写返回 null（追不到）。
  List<_Src>? _withWrites(List<_Src> base, _Writes w, _Env? env, int depth) {
    if (_mayBeRewritten(w)) return null;
    final List<_Src> out = <_Src>[
      ...base,
      for (final Expression e in w.elems) _ExprSrc(e, env),
    ];
    for (final Expression it in w.iters) {
      final List<_Src>? sub = _elements(it, env, depth + 1);
      if (sub == null) return null;
      out.addAll(sub);
    }
    return out;
  }

  List<_Src>? _collectionElements(
    Iterable<CollectionElement> elements,
    _Env? env,
    int depth,
  ) {
    final List<_Src> out = <_Src>[];
    for (final CollectionElement el in elements) {
      switch (el) {
        case MapLiteralEntry():
          out.add(_ExprSrc(el.value, env));
        case Expression():
          out.add(_ExprSrc(el, env));
        case IfElement():
          final List<_Src>? sub = _collectionElements(
            <CollectionElement>[el.thenElement, ?el.elseElement],
            env,
            depth,
          );
          if (sub == null) return null;
          out.addAll(sub);
        case ForElement():
          final List<_Src>? sub = _collectionElements(
            <CollectionElement>[el.body],
            env,
            depth,
          );
          if (sub == null) return null;
          out.addAll(sub);
        case SpreadElement():
          final List<_Src>? sub = _elements(el.expression, env, depth + 1);
          if (sub == null) return null;
          out.addAll(sub);
        default:
          return null;
      }
    }
    return out;
  }

  // ---- 词法作用域与声明解析 -------------------------------------------------

  /// 从使用点 [at] 沿词法作用域向上找名为 [name] 的最近局部声明（局部变量、for 循环变量、
  /// catch 变量、闭包/函数/方法/构造形参、局部函数声明）；到顶层或类成员边界时返回 null。
  AstNode? _resolveLocalDecl(AstNode at, String name) {
    for (AstNode n = at; n.parent != null; n = n.parent!) {
      final AstNode parent = n.parent!;
      if (parent is Block || parent is SwitchMember) {
        final List<Statement> statements = parent is Block
            ? parent.statements
            : (parent as SwitchMember).statements;
        AstNode? decl;
        for (final Statement st in statements) {
          if (st is FunctionDeclarationStatement &&
              st.functionDeclaration.name.lexeme == name) {
            decl = st.functionDeclaration;
          }
          if (identical(st, n)) {
            if (st is VariableDeclarationStatement) {
              for (final VariableDeclaration v in st.variables.variables) {
                if (_isWithinNode(at, v)) break;
                if (v.name.lexeme == name) decl = v;
              }
            }
            break;
          }
          if (st is VariableDeclarationStatement) {
            for (final VariableDeclaration v in st.variables.variables) {
              if (v.name.lexeme == name) decl = v;
            }
          }
        }
        if (decl != null) return decl;
      } else if (parent is ForStatement) {
        final ForLoopParts parts = parent.forLoopParts;
        if (parts is ForPartsWithDeclarations) {
          for (final VariableDeclaration v in parts.variables.variables) {
            if (v.name.lexeme == name &&
                (!identical(n, parts) ||
                    v.initializer == null ||
                    !_isWithinNode(at, v.initializer!))) {
              return v;
            }
          }
        } else if (parts is ForEachPartsWithDeclaration &&
            !identical(n, parts) &&
            parts.loopVariable.name.lexeme == name) {
          return parts.loopVariable;
        }
      } else if (parent is ForElement) {
        final ForLoopParts parts = parent.forLoopParts;
        if (parts is ForPartsWithDeclarations && !identical(n, parts)) {
          for (final VariableDeclaration v in parts.variables.variables) {
            if (v.name.lexeme == name) return v;
          }
        } else if (parts is ForEachPartsWithDeclaration &&
            !identical(n, parts) &&
            parts.loopVariable.name.lexeme == name) {
          return parts.loopVariable;
        }
      } else if (parent is CatchClause && identical(n, parent.body)) {
        if (parent.exceptionParameter?.name.lexeme == name) {
          return parent.exceptionParameter;
        }
        if (parent.stackTraceParameter?.name.lexeme == name) {
          return parent.stackTraceParameter;
        }
      } else if (parent is FunctionExpression) {
        if (!identical(n, parent.parameters)) {
          for (final FormalParameter p
              in parent.parameters?.parameters ?? const <FormalParameter>[]) {
            if (p.name?.lexeme == name) return p;
          }
        }
      } else if (parent is MethodDeclaration) {
        if (!identical(n, parent.parameters)) {
          for (final FormalParameter p
              in parent.parameters?.parameters ?? const <FormalParameter>[]) {
            if (p.name?.lexeme == name) return p;
          }
        }
      } else if (parent is ConstructorDeclaration) {
        if (!identical(n, parent.parameters)) {
          for (final FormalParameter p in parent.parameters.parameters) {
            if (p.name?.lexeme == name) return p;
          }
        }
      } else if (parent is CompilationUnit ||
          parent is ClassDeclaration ||
          parent is MixinDeclaration ||
          parent is EnumDeclaration ||
          parent is ExtensionDeclaration) {
        return null;
      }
    }
    return null;
  }

  /// [at] 所在的类 / mixin / enum / extension 声明。
  AstNode? _enclosingTypeDecl(AstNode at) {
    for (AstNode? n = at.parent; n != null; n = n.parent) {
      if (n is ClassDeclaration ||
          n is MixinDeclaration ||
          n is EnumDeclaration ||
          n is ExtensionDeclaration) {
        return n;
      }
    }
    return null;
  }

  /// [at] 是否在静态方法 / 静态字段体内（实例成员不在作用域内）。
  bool _inStaticMember(AstNode at) {
    for (AstNode? n = at.parent; n != null; n = n.parent) {
      if (n is MethodDeclaration) return n.isStatic;
      if (n is FieldDeclaration) return n.isStatic;
      if (n is ConstructorDeclaration ||
          n is ClassDeclaration ||
          n is MixinDeclaration ||
          n is EnumDeclaration ||
          n is ExtensionDeclaration) {
        return false;
      }
    }
    return false;
  }

  /// 名字 [name] 在 [at] 处是否被局部声明或所在类型成员遮蔽（因而不是 import 前缀 / 顶层名 / 类名）。
  bool _isShadowedLocally(AstNode at, String name) {
    if (_resolveLocalDecl(at, name) != null) return true;
    final AstNode? enc = _enclosingTypeDecl(at);
    return enc != null &&
        _index.typeDeclHasMember(enc, name, staticOnly: _inStaticMember(at));
  }

  /// 闭包形参 [param] 作为集合方法回调参数时对应的被迭代集合。
  Expression? _closureIterableFor(FormalParameter param) {
    final AstNode? params = param.parent;
    final AstNode? fn = params?.parent;
    if (fn is! FunctionExpression || fn.parent is FunctionDeclaration) {
      return null;
    }
    final AstNode? list = fn.parent;
    final AstNode? call = list?.parent;
    if (list is ArgumentList &&
        call is MethodInvocation &&
        const <String>{
          'expand',
          'map',
          'forEach',
          'where',
          'any',
          'every',
          'fold',
        }.contains(call.methodName.name)) {
      return receiverOf(call);
    }
    return null;
  }

  /// 将函数 / 方法 / 构造的形参节点 [param] 包装成 [_ParamSite]（附带精确声明节点）。
  _ParamSite? _paramSiteFor(FormalParameter param) {
    final String? name = param.name?.lexeme;
    final AstNode? params = param.parent;
    if (name == null || params is! FormalParameterList) return null;
    final AstNode? owner = params.parent;
    if (owner is FunctionExpression) {
      final AstNode? decl = owner.parent;
      if (decl is FunctionDeclaration) {
        final String fnName = decl.name.lexeme;
        final bool exported =
            decl.parent is CompilationUnit && !fnName.startsWith('_');
        return _ParamSite.function(decl, fnName, params, param, name)
          ..exported = exported;
      }
      return null;
    }
    if (owner is MethodDeclaration) {
      final String fnName = owner.name.lexeme;
      final AstNode? typeDecl = _enclosingTypeDecl(owner);
      final String? typeName = typeDecl == null
          ? null
          : _typeDeclName(typeDecl);
      final bool exported =
          !fnName.startsWith('_') &&
          typeName != null &&
          !typeName.startsWith('_');
      return _ParamSite.function(owner, fnName, params, param, name)
        ..exported = exported;
    }
    if (owner is ConstructorDeclaration) {
      final ClassDeclaration? cls = owner
          .thisOrAncestorOfType<ClassDeclaration>();
      if (cls == null) return null;
      final String className = cls.namePart.typeName.lexeme;
      final String? ctorName = owner.name?.lexeme;
      final bool exported =
          !className.startsWith('_') && !(ctorName?.startsWith('_') ?? false);
      return _ParamSite.constructor(
        owner,
        cls,
        className,
        ctorName,
        params,
        param,
        name,
      )..exported = exported;
    }
    return null;
  }

  /// 无接收者裸调用 / 裸 tear-off `name` 在 [at] 的声明作用域里解析到的目标声明。
  List<_Callable> _resolveBareCallable(AstNode at, String name) {
    final AstNode? local = _resolveLocalDecl(at, name);
    if (local is FunctionDeclaration) {
      return <_Callable>[_callableOf(local)];
    }
    if (local != null) return const <_Callable>[];
    final AstNode? enc = _enclosingTypeDecl(at);
    if (enc != null) {
      final bool staticOnly = _inStaticMember(at);
      final List<_Callable> methods = staticOnly
          ? _index.staticMethodsOf(enc, name)
          : _index.methodsInHierarchy(enc, name);
      if (methods.isNotEmpty) return methods;
      if (_index.typeDeclHasMember(enc, name, staticOnly: staticOnly)) {
        return const <_Callable>[];
      }
    }
    final String? fromLib = _index.libOf(at);
    if (fromLib == null) return const <_Callable>[];
    if (_index.libDeclaresTopLevel(fromLib, name)) {
      return _index.topCallablesInLib(fromLib, name);
    }
    if (name.startsWith('_')) return const <_Callable>[];
    return <_Callable>[
      for (final String lib in _index.importedLibs(fromLib, null, name))
        ..._index.topCallablesInLib(lib, name),
    ];
  }

  /// 带前缀 tear-off（`h.fn` 或 `Cls.staticFn`）解析到的目标声明。
  List<_Callable> _resolvePrefixedTearOff(PrefixedIdentifier ref) {
    final String prefix = ref.prefix.name;
    final String name = ref.identifier.name;
    if (_isShadowedLocally(ref, prefix)) return const <_Callable>[];
    final String? fromLib = _index.libOf(ref);
    if (fromLib == null) return const <_Callable>[];
    if (_index.isImportPrefix(ref, prefix)) {
      if (name.startsWith('_')) return const <_Callable>[];
      return <_Callable>[
        for (final String lib in _index.importedLibs(fromLib, prefix, name))
          ..._index.topCallablesInLib(lib, name),
      ];
    }
    final AstNode? typeDecl = _index.resolveTypeDecl(prefix, ref);
    if (typeDecl != null) {
      if (name.startsWith('_') && _index.libOf(typeDecl) != fromLib) {
        return const <_Callable>[];
      }
      return _index.staticMethodsOf(typeDecl, name);
    }
    return const <_Callable>[];
  }

  /// 调用点 [call] 按声明作用域解析到的目标可调用声明（绝不把对象方法调用串进顶层 / 局部函数）。
  List<_Callable> _resolveCallTargets(MethodInvocation call) {
    final String name = call.methodName.name;
    final Expression? t = call.realTarget;
    if (t == null) return _resolveBareCallable(call, name);
    if (t is ThisExpression) {
      final AstNode? enc = _enclosingTypeDecl(call);
      return enc == null
          ? const <_Callable>[]
          : _index.instanceMethodsOf(enc, name);
    }
    if (t is SuperExpression) {
      final AstNode? enc = _enclosingTypeDecl(call);
      if (enc == null) return const <_Callable>[];
      return <_Callable>[
        for (final AstNode sup in _index.supertypesOf(enc))
          ..._index.instanceMethodsOf(sup, name),
      ];
    }
    if (t is SimpleIdentifier && !_isShadowedLocally(call, t.name)) {
      final String? fromLib = _index.libOf(call);
      if (fromLib != null && _index.isImportPrefix(call, t.name)) {
        if (name.startsWith('_')) return const <_Callable>[];
        return <_Callable>[
          for (final String lib in _index.importedLibs(fromLib, t.name, name))
            ..._index.topCallablesInLib(lib, name),
        ];
      }
      final AstNode? typeDecl = _index.resolveTypeDecl(t.name, call);
      if (typeDecl != null) {
        if (name.startsWith('_') && _index.libOf(typeDecl) != fromLib) {
          return const <_Callable>[];
        }
        return _index.staticMethodsOf(typeDecl, name);
      }
    } else if (t is PrefixedIdentifier &&
        !_isShadowedLocally(call, t.prefix.name) &&
        _index.isImportPrefix(call, t.prefix.name)) {
      final AstNode? typeDecl = _index.resolveTypeDecl(
        t.identifier.name,
        call,
        prefix: t.prefix.name,
      );
      if (typeDecl != null) {
        if (name.startsWith('_') &&
            _index.libOf(typeDecl) != _index.libOf(call)) {
          return const <_Callable>[];
        }
        return _index.staticMethodsOf(typeDecl, name);
      }
    }
    return _resolveInstanceCallTargets(t, name, call);
  }

  List<_Callable> _resolveInstanceCallTargets(
    Expression recv,
    String name,
    AstNode at,
  ) {
    final ({AstNode? decl, String name})? known = _knownReceiverType(recv);
    final AstNode? decl = known?.decl;
    if (decl == null) return const <_Callable>[];
    if (name.startsWith('_') && _index.libOf(decl) != _index.libOf(at)) {
      return const <_Callable>[];
    }
    return _index.instanceMethodsOf(decl, name);
  }

  /// 按声明作用域找形参 [site] 所属声明的全部实际调用点。
  List<ArgumentList> _callsForParamSite(_ParamSite site) {
    final AstNode decl = site.decl;
    if (decl is FunctionDeclaration) {
      if (decl.parent is! CompilationUnit) {
        return _localFunctionCalls(decl);
      }
      return _topFunctionCalls(decl);
    }
    if (decl is MethodDeclaration) {
      return _methodCalls(decl);
    }
    if (decl is ConstructorDeclaration && site.cls != null) {
      return _constructorCallsFor(site.cls!, site.ctorName);
    }
    return const <ArgumentList>[];
  }

  /// 按声明作用域找形参 [site] 所属声明以 tear-off 交给集合方法的全部调用。
  List<MethodInvocation> _tearOffsForParamSite(_ParamSite site) {
    final AstNode decl = site.decl;
    if (decl is FunctionDeclaration) {
      if (decl.parent is! CompilationUnit) {
        return _localFunctionTearOffs(decl);
      }
      return _topFunctionTearOffs(decl);
    }
    if (decl is MethodDeclaration) {
      return _methodTearOffs(decl);
    }
    return const <MethodInvocation>[];
  }

  List<ArgumentList> _localFunctionCalls(FunctionDeclaration decl) {
    final AstNode? scope = decl.parent?.parent;
    final CompilationUnit? unit = decl.thisOrAncestorOfType<CompilationUnit>();
    if (scope == null || unit == null) return const <ArgumentList>[];
    final String name = decl.name.lexeme;
    final List<ArgumentList> out = <ArgumentList>[];
    for (final MethodInvocation call
        in _UnitIndex.of(unit).bareCalls[name] ?? const <MethodInvocation>[]) {
      if (call.offset < scope.offset || call.end > scope.end) continue;
      if (_resolveBareCallable(
        call,
        name,
      ).any((_Callable c) => identical(c.node, decl))) {
        out.add(call.argumentList);
      }
    }
    return out;
  }

  List<MethodInvocation> _localFunctionTearOffs(FunctionDeclaration decl) {
    final AstNode? scope = decl.parent?.parent;
    final CompilationUnit? unit = decl.thisOrAncestorOfType<CompilationUnit>();
    if (scope == null || unit == null) return const <MethodInvocation>[];
    final String name = decl.name.lexeme;
    final List<MethodInvocation> out = <MethodInvocation>[];
    for (final (MethodInvocation call, SimpleIdentifier id)
        in _UnitIndex.of(unit).bareTearOffs[name] ??
            const <(MethodInvocation, SimpleIdentifier)>[]) {
      if (id.offset < scope.offset || id.end > scope.end) continue;
      if (_resolveBareCallable(
        id,
        name,
      ).any((_Callable c) => identical(c.node, decl))) {
        out.add(call);
      }
    }
    return out;
  }

  List<ArgumentList> _topFunctionCalls(FunctionDeclaration decl) {
    final String? declLib = _index.libOf(decl);
    if (declLib == null) return const <ArgumentList>[];
    final String name = decl.name.lexeme;
    final List<ArgumentList> out = <ArgumentList>[];
    for (final _Consumer c in _index.visibleConsumers(declLib, name)) {
      for (final CompilationUnit u in _index.unitsOfLib(c.libId)) {
        final _UnitIndex ui = _UnitIndex.of(u);
        if (c.unprefixed &&
            (c.libId == declLib ||
                !_index.libDeclaresTopLevel(c.libId, name))) {
          for (final MethodInvocation call
              in ui.bareCalls[name] ?? const <MethodInvocation>[]) {
            if (_resolveBareCallable(
              call,
              name,
            ).any((_Callable x) => identical(x.node, decl))) {
              out.add(call.argumentList);
            }
          }
        }
        for (final String prefix in c.prefixes) {
          for (final MethodInvocation call
              in ui.namedTargetCalls[prefix]?[name] ??
                  const <MethodInvocation>[]) {
            if (!_isShadowedLocally(call, prefix)) {
              out.add(call.argumentList);
            }
          }
        }
      }
    }
    return out;
  }

  List<MethodInvocation> _topFunctionTearOffs(FunctionDeclaration decl) {
    final String? declLib = _index.libOf(decl);
    if (declLib == null) return const <MethodInvocation>[];
    final String name = decl.name.lexeme;
    final List<MethodInvocation> out = <MethodInvocation>[];
    for (final _Consumer c in _index.visibleConsumers(declLib, name)) {
      for (final CompilationUnit u in _index.unitsOfLib(c.libId)) {
        final _UnitIndex ui = _UnitIndex.of(u);
        if (c.unprefixed &&
            (c.libId == declLib ||
                !_index.libDeclaresTopLevel(c.libId, name))) {
          for (final (MethodInvocation call, SimpleIdentifier id)
              in ui.bareTearOffs[name] ??
                  const <(MethodInvocation, SimpleIdentifier)>[]) {
            if (_resolveBareCallable(
              id,
              name,
            ).any((_Callable x) => identical(x.node, decl))) {
              out.add(call);
            }
          }
        }
        for (final String prefix in c.prefixes) {
          for (final (MethodInvocation call, PrefixedIdentifier id)
              in ui.prefixedTearOffs[prefix]?[name] ??
                  const <(MethodInvocation, PrefixedIdentifier)>[]) {
            if (!_isShadowedLocally(id, prefix)) {
              out.add(call);
            }
          }
        }
      }
    }
    return out;
  }

  List<ArgumentList> _methodCalls(MethodDeclaration decl) {
    final AstNode? owner = _enclosingTypeDecl(decl);
    final String? declLib = _index.libOf(decl);
    if (owner == null || declLib == null) return const <ArgumentList>[];
    final String name = decl.name.lexeme;
    final String? ownerName = _typeDeclName(owner);
    final List<ArgumentList> out = <ArgumentList>[];
    if (decl.isStatic) {
      if (ownerName == null) return out;
      final CompilationUnit? ownerUnit = owner
          .thisOrAncestorOfType<CompilationUnit>();
      if (ownerUnit != null) {
        for (final MethodInvocation call
            in _UnitIndex.of(ownerUnit).bareCalls[name] ??
                const <MethodInvocation>[]) {
          if (call.offset < owner.offset || call.end > owner.end) continue;
          if (_resolveBareCallable(
            call,
            name,
          ).any((_Callable x) => identical(x.node, decl))) {
            out.add(call.argumentList);
          }
        }
      }
      final List<_Consumer> consumers =
          (ownerName.startsWith('_') || name.startsWith('_'))
          ? <_Consumer>[
              (libId: declLib, unprefixed: true, prefixes: const <String>{}),
            ]
          : _index.visibleConsumers(declLib, ownerName);
      for (final _Consumer c in consumers) {
        for (final CompilationUnit u in _index.unitsOfLib(c.libId)) {
          final _UnitIndex ui = _UnitIndex.of(u);
          if (c.unprefixed &&
              (c.libId == declLib ||
                  !_index.libDeclaresTopLevel(c.libId, ownerName))) {
            for (final MethodInvocation call
                in ui.namedTargetCalls[ownerName]?[name] ??
                    const <MethodInvocation>[]) {
              if (!_isShadowedLocally(call, ownerName)) {
                out.add(call.argumentList);
              }
            }
          }
          for (final String prefix in c.prefixes) {
            for (final MethodInvocation call
                in ui.prefixedNamedCalls[prefix]?[ownerName]?[name] ??
                    const <MethodInvocation>[]) {
              if (!_isShadowedLocally(call, prefix)) {
                out.add(call.argumentList);
              }
            }
          }
        }
      }
      return out;
    }
    // 实例方法：
    // 1. 裸调用只认所在类型（及其子类 / mixin）体内未遮蔽的调用；类外裸调用绝不算。
    final bool libOnly =
        name.startsWith('_') ||
        ownerName == null ||
        (ownerName.startsWith('_') && !_index.hasPublicSubtype(owner));
    final Iterable<CompilationUnit> candidateUnits = libOnly
        ? _index.unitsOfLib(declLib)
        : units.values;
    for (final CompilationUnit u in candidateUnits) {
      final _UnitIndex ui = _UnitIndex.of(u);
      for (final MethodInvocation call
          in ui.bareCalls[name] ?? const <MethodInvocation>[]) {
        final AstNode? enc = _enclosingTypeDecl(call);
        if (enc == null || !_index.isSubtypeOrSame(enc, owner)) continue;
        if (_resolveBareCallable(
          call,
          name,
        ).any((_Callable x) => identical(x.node, decl))) {
          out.add(call.argumentList);
        }
      }
      // 2. 带接收者的调用：跳过 import 前缀、静态类、不兼容类型的接收者。
      for (final MethodInvocation call
          in ui.targetCalls[name] ?? const <MethodInvocation>[]) {
        final Expression recv = call.realTarget!;
        if (recv is ThisExpression) {
          final AstNode? enc = _enclosingTypeDecl(call);
          if (enc == null || !_index.typesCompatible(enc, owner)) continue;
          out.add(call.argumentList);
          continue;
        }
        if (recv is SuperExpression) {
          final AstNode? enc = _enclosingTypeDecl(call);
          if (enc == null || !_index.isSubtypeOrSame(enc, owner)) continue;
          out.add(call.argumentList);
          continue;
        }
        if (recv is SimpleIdentifier && !_isShadowedLocally(call, recv.name)) {
          if (_index.isImportPrefix(call, recv.name)) continue;
          if (_index.resolveTypeDecl(recv.name, call) != null) continue;
        } else if (recv is PrefixedIdentifier &&
            !_isShadowedLocally(call, recv.prefix.name) &&
            _index.isImportPrefix(call, recv.prefix.name) &&
            _index.resolveTypeDecl(
                  recv.identifier.name,
                  call,
                  prefix: recv.prefix.name,
                ) !=
                null) {
          continue;
        }
        final ({AstNode? decl, String name})? known = _knownReceiverType(recv);
        if (known != null && !_typeCompatibleWithOwner(known, owner)) continue;
        out.add(call.argumentList);
      }
    }
    return out;
  }

  List<MethodInvocation> _methodTearOffs(MethodDeclaration decl) {
    final AstNode? owner = _enclosingTypeDecl(decl);
    final String? declLib = _index.libOf(decl);
    if (owner == null || declLib == null) return const <MethodInvocation>[];
    final String name = decl.name.lexeme;
    final String? ownerName = _typeDeclName(owner);
    final List<MethodInvocation> out = <MethodInvocation>[];
    final CompilationUnit? ownerUnit = owner
        .thisOrAncestorOfType<CompilationUnit>();
    if (ownerUnit != null) {
      for (final (MethodInvocation call, SimpleIdentifier id)
          in _UnitIndex.of(ownerUnit).bareTearOffs[name] ??
              const <(MethodInvocation, SimpleIdentifier)>[]) {
        if (id.offset < owner.offset || id.end > owner.end) continue;
        if (_resolveBareCallable(
          id,
          name,
        ).any((_Callable x) => identical(x.node, decl))) {
          out.add(call);
        }
      }
    }
    if (decl.isStatic && ownerName != null) {
      final List<_Consumer> consumers =
          (ownerName.startsWith('_') || name.startsWith('_'))
          ? <_Consumer>[
              (libId: declLib, unprefixed: true, prefixes: const <String>{}),
            ]
          : _index.visibleConsumers(declLib, ownerName);
      for (final _Consumer c in consumers) {
        for (final CompilationUnit u in _index.unitsOfLib(c.libId)) {
          final _UnitIndex ui = _UnitIndex.of(u);
          if (c.unprefixed &&
              (c.libId == declLib ||
                  !_index.libDeclaresTopLevel(c.libId, ownerName))) {
            for (final (MethodInvocation call, PrefixedIdentifier id)
                in ui.prefixedTearOffs[ownerName]?[name] ??
                    const <(MethodInvocation, PrefixedIdentifier)>[]) {
              if (!_isShadowedLocally(id, ownerName)) out.add(call);
            }
          }
        }
      }
    }
    return out;
  }

  /// 类 [cls] 的构造函数（[ctorName] 为 null 表示默认构造）在所有可见使用方里的构造调用。
  List<ArgumentList> _constructorCallsFor(
    ClassDeclaration cls,
    String? ctorName,
  ) {
    final String? declLib = _index.libOf(cls);
    if (declLib == null) return const <ArgumentList>[];
    final String className = cls.namePart.typeName.lexeme;
    final List<_Consumer> consumers =
        (className.startsWith('_') || (ctorName?.startsWith('_') ?? false))
        ? <_Consumer>[
            (libId: declLib, unprefixed: true, prefixes: const <String>{}),
          ]
        : _index.visibleConsumers(declLib, className);
    final List<ArgumentList> out = <ArgumentList>[];
    for (final _Consumer c in consumers) {
      final bool allowUnprefixed =
          c.unprefixed &&
          (c.libId == declLib ||
              !_index.libDeclaresTopLevel(c.libId, className));
      for (final CompilationUnit u in _index.unitsOfLib(c.libId)) {
        final _UnitIndex ui = _UnitIndex.of(u);
        if (ctorName == null) {
          for (final InstanceCreationExpression ice
              in ui.unnamedCtors[className] ??
                  const <InstanceCreationExpression>[]) {
            final String? pref = _ctorImportPrefix(ice);
            if ((pref == null && allowUnprefixed) ||
                (pref != null && c.prefixes.contains(pref))) {
              out.add(ice.argumentList);
            }
          }
          if (allowUnprefixed) {
            for (final MethodInvocation call
                in ui.bareCalls[className] ?? const <MethodInvocation>[]) {
              if (!_isShadowedLocally(call, className)) {
                out.add(call.argumentList);
              }
            }
          }
          for (final String prefix in c.prefixes) {
            for (final MethodInvocation call
                in ui.namedTargetCalls[prefix]?[className] ??
                    const <MethodInvocation>[]) {
              if (!_isShadowedLocally(call, prefix)) {
                out.add(call.argumentList);
              }
            }
          }
        } else {
          for (final InstanceCreationExpression ice
              in ui.namedCtors[className]?[ctorName] ??
                  const <InstanceCreationExpression>[]) {
            final String? pref = _ctorImportPrefix(ice);
            if ((pref == null && allowUnprefixed) ||
                (pref != null && c.prefixes.contains(pref))) {
              out.add(ice.argumentList);
            }
          }
          if (allowUnprefixed) {
            for (final MethodInvocation call
                in ui.namedTargetCalls[className]?[ctorName] ??
                    const <MethodInvocation>[]) {
              if (!_isShadowedLocally(call, className)) {
                out.add(call.argumentList);
              }
            }
          }
          for (final String prefix in c.prefixes) {
            for (final MethodInvocation call
                in ui.prefixedNamedCalls[prefix]?[className]?[ctorName] ??
                    const <MethodInvocation>[]) {
              if (!_isShadowedLocally(call, prefix)) {
                out.add(call.argumentList);
              }
            }
          }
        }
      }
    }
    return out;
  }

  /// 表达式 [recv] 从语法声明即可确定的静态类型（声明节点与类型名）；无法确定返回 null。
  ({AstNode? decl, String name})? _knownReceiverType(Expression recv) {
    final Expression x = recv.unParenthesized;
    if (x is ThisExpression) {
      final AstNode? enc = _enclosingTypeDecl(x);
      final String? n = enc == null ? null : _typeDeclName(enc);
      return n == null ? null : (decl: enc, name: n);
    }
    if (x is SuperExpression) {
      final AstNode? enc = _enclosingTypeDecl(x);
      if (enc == null) return null;
      final List<AstNode> sups = _index.supertypesOf(enc);
      if (sups.isEmpty) return null;
      final String? n = _typeDeclName(sups.first);
      return n == null ? null : (decl: sups.first, name: n);
    }
    if (x is InstanceCreationExpression) {
      final String type = constructedNameOf(x).type;
      return (
        decl: _index.resolveTypeDecl(type, x, prefix: _ctorImportPrefix(x)),
        name: type,
      );
    }
    if (x is CascadeExpression) {
      final Expression? target = receiverOf(x);
      return target == null ? null : _knownReceiverType(target);
    }
    if (x is AsExpression) {
      return _typeAnnotationInfo(x.type, x);
    }
    if (x is PostfixExpression && x.operator.lexeme == '!') {
      return _knownReceiverType(x.operand);
    }
    if (x is MethodInvocation) {
      return _directConstructedType(x);
    }
    if (x is SimpleIdentifier) {
      final String name = x.name;
      final AstNode? local = _resolveLocalDecl(x, name);
      if (local != null) return _declTypeInfo(local);
      final AstNode? enc = _enclosingTypeDecl(x);
      if (enc != null) {
        final ({AstNode? decl, String name})? memberType = _memberTypeInfo(
          enc,
          name,
          staticOnly: _inStaticMember(x),
        );
        if (memberType != null) return memberType;
      }
      final String? fromLib = _index.libOf(x);
      if (fromLib != null) {
        return _topVarTypeInfo(fromLib, name);
      }
    }
    return null;
  }

  ({AstNode? decl, String name})? _directConstructedType(Expression expr) {
    final Expression x = expr.unParenthesized;
    if (x is InstanceCreationExpression) {
      final String type = constructedNameOf(x).type;
      return (
        decl: _index.resolveTypeDecl(type, x, prefix: _ctorImportPrefix(x)),
        name: type,
      );
    }
    if (x is CascadeExpression) {
      final Expression? target = receiverOf(x);
      return target == null ? null : _directConstructedType(target);
    }
    if (x is AsExpression) {
      return _typeAnnotationInfo(x.type, x);
    }
    if (x is MethodInvocation) {
      final Expression? t = x.realTarget;
      final String m = x.methodName.name;
      if (t == null && _looksLikeTypeName(m)) {
        return (decl: _index.resolveTypeDecl(m, x), name: m);
      }
      if (t is SimpleIdentifier && !_isShadowedLocally(x, t.name)) {
        if (_index.isImportPrefix(x, t.name) && _looksLikeTypeName(m)) {
          return (decl: _index.resolveTypeDecl(m, x, prefix: t.name), name: m);
        }
        if (_looksLikeTypeName(t.name)) {
          final AstNode? d = _index.resolveTypeDecl(t.name, x);
          if (d != null && _index.hasConstructor(d, m)) {
            return (decl: d, name: t.name);
          }
        }
      }
      if (t is PrefixedIdentifier &&
          !_isShadowedLocally(x, t.prefix.name) &&
          _index.isImportPrefix(x, t.prefix.name) &&
          _looksLikeTypeName(t.identifier.name)) {
        final AstNode? d = _index.resolveTypeDecl(
          t.identifier.name,
          x,
          prefix: t.prefix.name,
        );
        if (d != null && _index.hasConstructor(d, m)) {
          return (decl: d, name: t.identifier.name);
        }
      }
    }
    return null;
  }

  ({AstNode? decl, String name})? _typeAnnotationInfo(
    TypeAnnotation? type,
    AstNode at,
  ) {
    if (type is! NamedType) return null;
    final String n = type.name.lexeme;
    if (const <String>{'dynamic', 'Object', 'Never', 'void'}.contains(n)) {
      return null;
    }
    return (
      decl: _index.resolveTypeDecl(
        n,
        at,
        prefix: type.importPrefix?.name.lexeme,
      ),
      name: n,
    );
  }

  ({AstNode? decl, String name})? _declTypeInfo(AstNode decl) {
    if (decl is VariableDeclaration) {
      final AstNode? list = decl.parent;
      final TypeAnnotation? type = list is VariableDeclarationList
          ? list.type
          : null;
      final ({AstNode? decl, String name})? ann = _typeAnnotationInfo(
        type,
        decl,
      );
      if (ann != null) return ann;
      final Expression? init = decl.initializer;
      return init == null ? null : _directConstructedType(init);
    }
    if (decl is DeclaredIdentifier) {
      return _typeAnnotationInfo(decl.type, decl);
    }
    if (decl is FormalParameter) {
      final ({AstNode? decl, String name})? ann = _typeAnnotationInfo(
        decl.type,
        decl,
      );
      if (ann != null) return ann;
      if (decl is FieldFormalParameter) {
        final AstNode? enc = _enclosingTypeDecl(decl);
        if (enc != null) {
          return _memberTypeInfo(enc, decl.name.lexeme, staticOnly: false);
        }
      }
      return null;
    }
    return null;
  }

  ({AstNode? decl, String name})? _memberTypeInfo(
    AstNode typeDecl,
    String name, {
    required bool staticOnly,
  }) {
    for (final ClassMember m in _typeDeclMembers(typeDecl)) {
      if (m is FieldDeclaration) {
        if (staticOnly && !m.isStatic) continue;
        for (final VariableDeclaration v in m.fields.variables) {
          if (v.name.lexeme == name) {
            return _typeAnnotationInfo(m.fields.type, v) ??
                (v.initializer == null
                    ? null
                    : _directConstructedType(v.initializer!));
          }
        }
      } else if (m is MethodDeclaration &&
          m.isGetter &&
          m.name.lexeme == name) {
        if (staticOnly && !m.isStatic) continue;
        return _typeAnnotationInfo(m.returnType, m);
      }
    }
    if (!staticOnly) {
      for (final AstNode sup in _index.supertypesOf(typeDecl)) {
        final ({AstNode? decl, String name})? hit = _memberTypeInfo(
          sup,
          name,
          staticOnly: false,
        );
        if (hit != null) return hit;
      }
    }
    return null;
  }

  ({AstNode? decl, String name})? _topVarTypeInfo(String fromLib, String name) {
    List<String> libs;
    if (_index.libDeclaresTopLevel(fromLib, name)) {
      libs = <String>[fromLib];
    } else if (name.startsWith('_')) {
      return null;
    } else {
      libs = _index.importedLibs(fromLib, null, name);
    }
    for (final String lib in libs) {
      for (final CompilationUnit u in _index.unitsOfLib(lib)) {
        final _UnitIndex ui = _UnitIndex.of(u);
        for (final VariableDeclaration v
            in ui.topVariables[name] ?? const <VariableDeclaration>[]) {
          final ({AstNode? decl, String name})? info = _declTypeInfo(v);
          if (info != null) return info;
        }
        for (final FunctionDeclaration f
            in ui.topFunctions[name] ?? const <FunctionDeclaration>[]) {
          if (f.isGetter) {
            final ({AstNode? decl, String name})? info = _typeAnnotationInfo(
              f.returnType,
              f,
            );
            if (info != null) return info;
          }
        }
      }
    }
    return null;
  }

  bool _typeCompatibleWithOwner(
    ({AstNode? decl, String name}) known,
    AstNode owner,
  ) {
    if (owner is ExtensionDeclaration) {
      final TypeAnnotation? onType = owner.onClause?.extendedType;
      if (onType is! NamedType) return true;
      final String onName = onType.name.lexeme;
      if (onName == 'dynamic' || onName == 'Object') return true;
      final AstNode? onDecl = _index.resolveTypeDecl(
        onName,
        owner,
        prefix: onType.importPrefix?.name.lexeme,
      );
      if (known.decl != null && onDecl != null) {
        return _index.typesCompatible(known.decl!, onDecl);
      }
      if (known.decl != null) {
        return _index.typeNameCompatible(known.decl!, onName);
      }
      return known.name == onName;
    }
    if (known.decl != null) {
      return _index.typesCompatible(known.decl!, owner);
    }
    return _index.typeNameCompatible(owner, known.name);
  }
}

class _ParamSite {
  _ParamSite.function(
    this.decl,
    this.function,
    this.params,
    this.param,
    this.name,
  ) : cls = null,
      className = null,
      ctorName = null;
  _ParamSite.constructor(
    this.decl,
    this.cls,
    this.className,
    this.ctorName,
    this.params,
    this.param,
    this.name,
  ) : function = null;

  /// 所属的声明节点（`FunctionDeclaration` / `MethodDeclaration` / `ConstructorDeclaration`）。
  final AstNode decl;
  final ClassDeclaration? cls;
  final String? function;
  final String? className;
  final String? ctorName;
  final FormalParameterList params;
  final FormalParameter param;
  final String name;

  /// 库外调得到（摘要只给这种形参出占位）。
  bool exported = false;
}

/// 一个可调用声明：形参表与 return 表达式。
class _Callable {
  _Callable(this.params, this.returns, this.node);
  final FormalParameterList? params;
  final List<Expression> returns;

  /// 声明本身（函数 / 方法）。
  final AstNode node;
}

_Callable _callableOf(AstNode d) => switch (d) {
  FunctionDeclaration() => _Callable(
    d.functionExpression.parameters,
    _returnsOf(d.functionExpression.body),
    d,
  ),
  MethodDeclaration() => _Callable(d.parameters, _returnsOf(d.body), d),
  _ => throw StateError('unexpected declaration $d'),
};

class _Returns extends RecursiveAstVisitor<void> {
  final List<Expression> found = <Expression>[];

  @override
  void visitReturnStatement(ReturnStatement node) {
    final Expression? e = node.expression;
    if (e != null) found.add(e);
    super.visitReturnStatement(node);
  }

  // 内层函数的 return 不算本函数的。
  @override
  void visitFunctionExpression(FunctionExpression node) {}
}

List<Expression> _returnsOf(FunctionBody body) {
  if (body is ExpressionFunctionBody) return <Expression>[body.expression];
  final _Returns r = _Returns();
  body.visitChildren(r);
  return r.found;
}

/// 构造表达式 [node] 的 import 前缀（`const h.Box()` / `const h.Box.named()` → `'h'`；
/// 无前缀或 `const Box.named()` 里的类名段返回 null）。
String? _ctorImportPrefix(InstanceCreationExpression node) {
  final ConstructorName ctor = node.constructorName;
  final String? prefix = ctor.type.importPrefix?.name.lexeme;
  if (prefix == null) return null;
  if (ctor.name == null && _looksLikeTypeName(prefix)) return null;
  return prefix;
}

bool _looksLikeTypeName(String name) {
  for (final int unit in name.codeUnits) {
    if (unit == 0x5F || unit == 0x24) continue;
    return unit >= 0x41 && unit <= 0x5A;
  }
  return false;
}

/// 类 / mixin / enum / extension 声明的类型名（匿名 extension 返回 null）。
String? _typeDeclName(AstNode node) => switch (node) {
  ClassDeclaration() => node.namePart.typeName.lexeme,
  MixinDeclaration() => node.name.lexeme,
  EnumDeclaration() => node.namePart.typeName.lexeme,
  ExtensionDeclaration() => node.name?.lexeme,
  _ => null,
};

/// 类 / mixin / enum / extension 声明的成员列表。
List<ClassMember> _typeDeclMembers(AstNode node) => switch (node) {
  ClassDeclaration(:final ClassBody body) when body is BlockClassBody =>
    body.members,
  MixinDeclaration() => node.body.members,
  EnumDeclaration() => node.body.members,
  ExtensionDeclaration() => node.body.members,
  _ => const <ClassMember>[],
};

/// `show` / `hide` 组合子是否放行公开符号 [name]（私有名一律不跨库导出/导入）。
bool _combinatorsAllow(NodeList<Combinator> combinators, String name) {
  if (name.startsWith('_')) return false;
  for (final Combinator c in combinators) {
    if (c is ShowCombinator) {
      if (!c.shownNames.any((SimpleIdentifier id) => id.name == name)) {
        return false;
      }
    } else if (c is HideCombinator) {
      if (c.hiddenNames.any((SimpleIdentifier id) => id.name == name)) {
        return false;
      }
    }
  }
  return true;
}

/// [node] 是否位于 [ancestor] 子树内（含自身）。
bool _isWithinNode(AstNode node, AstNode ancestor) {
  for (AstNode? n = node; n != null; n = n.parent) {
    if (identical(n, ancestor)) return true;
  }
  return false;
}

typedef _ImportEdge = ({
  String targetLib,
  String? prefix,
  NodeList<Combinator> combinators,
});

typedef _ExportEdge = ({String targetLib, NodeList<Combinator> combinators});

typedef _Consumer = ({String libId, bool unprefixed, Set<String> prefixes});

/// 全部被扫文件上的声明与库可见性索引（按库、`part`/`part of`、`import`/`export` 与
/// `show`/`hide`/`as` 建图，不再把整个 import 闭包揉成一个全局平表）。
class _Index {
  _Index(this.units) {
    final Map<String, String> libNameToPath = <String, String>{};
    final Map<String, String> partParent = <String, String>{};
    for (final MapEntry<String, CompilationUnit> e in units.entries) {
      _pathOfUnit[e.value] = e.key;
      for (final Directive d in e.value.directives) {
        if (d is LibraryDirective) {
          final String? name = d.name?.toSource();
          if (name != null && name.isNotEmpty) libNameToPath[name] = e.key;
        } else if (d is PartDirective) {
          final String? uri = d.uri.stringValue;
          if (uri != null && !uri.contains(':')) {
            final String p = joinRepoPath(_dirOf(e.key), uri);
            if (units.containsKey(p)) partParent[p] = e.key;
          }
        }
      }
    }
    for (final MapEntry<String, CompilationUnit> e in units.entries) {
      if (partParent.containsKey(e.key)) continue;
      for (final Directive d in e.value.directives) {
        if (d is PartOfDirective) {
          final String? uri = d.uri?.stringValue;
          if (uri != null && !uri.contains(':')) {
            final String owner = joinRepoPath(_dirOf(e.key), uri);
            if (units.containsKey(owner)) partParent[e.key] = owner;
          } else if (d.libraryName != null) {
            final String? owner = libNameToPath[d.libraryName!.toSource()];
            if (owner != null) partParent[e.key] = owner;
          }
        }
      }
    }
    String rootLibOf(String path) {
      String cur = path;
      final Set<String> seen = <String>{cur};
      while (partParent.containsKey(cur)) {
        final String next = partParent[cur]!;
        if (!seen.add(next)) break;
        cur = next;
      }
      return cur;
    }

    for (final String path in units.keys) {
      final String libId = rootLibOf(path);
      _libOfPath[path] = libId;
      final List<CompilationUnit> list = _libUnits.putIfAbsent(
        libId,
        () => <CompilationUnit>[],
      );
      if (path == libId) {
        list.insert(0, units[path]!);
      } else {
        list.add(units[path]!);
      }
    }
    for (final MapEntry<String, List<CompilationUnit>> e in _libUnits.entries) {
      final String libId = e.key;
      final List<_ImportEdge> imps = _imports[libId] = <_ImportEdge>[];
      final List<_ExportEdge> exps = _exports[libId] = <_ExportEdge>[];
      final Set<String> prefixes = _allPrefixes[libId] = <String>{};
      final Set<String> pathPrefs = _pathPrefixes[libId] = <String>{};
      final List<NodeList<Combinator>> pathUnpref = _pathUnprefixed[libId] =
          <NodeList<Combinator>>[];
      final Set<String> ioPrefs = _ioPrefixes[libId] = <String>{};
      for (final CompilationUnit u in e.value) {
        final String uPath = _pathOfUnit[u]!;
        for (final Directive d in u.directives) {
          if (d is ImportDirective) {
            final String? uri = d.uri.stringValue;
            final String? prefix = d.prefix?.name;
            if (prefix != null) prefixes.add(prefix);
            if (uri == 'package:path/path.dart') {
              if (prefix != null) {
                pathPrefs.add(prefix);
              } else {
                pathUnpref.add(d.combinators);
              }
            } else if (uri == 'dart:io' && prefix != null) {
              ioPrefs.add(prefix);
            }
            if (uri != null && !uri.contains(':')) {
              final String targetPath = joinRepoPath(_dirOf(uPath), uri);
              final String? targetLib = _libOfPath[targetPath];
              if (targetLib != null) {
                imps.add((
                  targetLib: targetLib,
                  prefix: prefix,
                  combinators: d.combinators,
                ));
                (_directImporters[targetLib] ??= <String>{}).add(libId);
              }
            }
          } else if (d is ExportDirective) {
            final String? uri = d.uri.stringValue;
            if (uri != null && !uri.contains(':')) {
              final String targetPath = joinRepoPath(_dirOf(uPath), uri);
              final String? targetLib = _libOfPath[targetPath];
              if (targetLib != null) {
                exps.add((targetLib: targetLib, combinators: d.combinators));
                (_directExporters[targetLib] ??= <String>{}).add(libId);
              }
            }
          }
        }
      }
    }
  }

  final Map<String, CompilationUnit> units;
  final Map<CompilationUnit, String> _pathOfUnit =
      Map<CompilationUnit, String>.identity();
  final Map<String, String> _libOfPath = <String, String>{};
  final Map<String, List<CompilationUnit>> _libUnits =
      <String, List<CompilationUnit>>{};
  final Map<String, List<_ImportEdge>> _imports = <String, List<_ImportEdge>>{};
  final Map<String, List<_ExportEdge>> _exports = <String, List<_ExportEdge>>{};
  final Map<String, Set<String>> _directImporters = <String, Set<String>>{};
  final Map<String, Set<String>> _directExporters = <String, Set<String>>{};
  final Map<String, Set<String>> _allPrefixes = <String, Set<String>>{};
  final Map<String, Set<String>> _pathPrefixes = <String, Set<String>>{};
  final Map<String, List<NodeList<Combinator>>> _pathUnprefixed =
      <String, List<NodeList<Combinator>>>{};
  final Map<String, Set<String>> _ioPrefixes = <String, Set<String>>{};
  final Map<String, List<_Consumer>> _consumerCache =
      <String, List<_Consumer>>{};
  final Map<AstNode, List<AstNode>> _supertypesCache =
      Map<AstNode, List<AstNode>>.identity();
  final Map<AstNode, bool> _publicSubtypeCache = Map<AstNode, bool>.identity();

  String? pathOf(AstNode node) {
    final CompilationUnit? u = node.thisOrAncestorOfType<CompilationUnit>();
    return u == null ? null : _pathOfUnit[u];
  }

  String? libOf(AstNode node) {
    final String? p = pathOf(node);
    return p == null ? null : _libOfPath[p];
  }

  List<CompilationUnit> unitsOfLib(String libId) =>
      _libUnits[libId] ?? const <CompilationUnit>[];

  bool isImportPrefix(AstNode at, String name) {
    final String? lib = libOf(at);
    return lib != null && (_allPrefixes[lib]?.contains(name) ?? false);
  }

  bool isPathPrefix(AstNode at, String name) {
    final String? lib = libOf(at);
    return lib != null && (_pathPrefixes[lib]?.contains(name) ?? false);
  }

  bool importsPathUnprefixed(AstNode at, String symbol) {
    final String? lib = libOf(at);
    if (lib == null) return false;
    final List<NodeList<Combinator>>? combs = _pathUnprefixed[lib];
    if (combs == null || combs.isEmpty) return false;
    return combs.any((NodeList<Combinator> c) => _combinatorsAllow(c, symbol));
  }

  bool isIoPrefix(AstNode at, String name) {
    final String? lib = libOf(at);
    return lib != null && (_ioPrefixes[lib]?.contains(name) ?? false);
  }

  bool libDeclaresTopLevel(String libId, String name) => unitsOfLib(
    libId,
  ).any((CompilationUnit u) => _UnitIndex.of(u).topNames.contains(name));

  bool libDeclaresTopValue(String libId, String name) {
    for (final CompilationUnit u in unitsOfLib(libId)) {
      final _UnitIndex ui = _UnitIndex.of(u);
      if (ui.topVariables.containsKey(name)) return true;
      for (final FunctionDeclaration f
          in ui.topFunctions[name] ?? const <FunctionDeclaration>[]) {
        if (!f.isSetter &&
            (f.isGetter ||
                (f.functionExpression.parameters?.parameters.isEmpty ??
                    true))) {
          return true;
        }
      }
    }
    return false;
  }

  /// 从 [fromLib] 经指定 [prefix]（null 表示无前缀 import）能看到公开符号 [name] 的库列表
  /// （沿 `export` 链传递，遵守沿途所有 `show` / `hide` 组合子与导出遮蔽）。
  List<String> importedLibs(String fromLib, String? prefix, String name) {
    if (name.startsWith('_')) return const <String>[];
    final List<String> out = <String>[];
    final Set<String> seen = <String>{};
    final List<String> queue = <String>[
      for (final _ImportEdge edge in _imports[fromLib] ?? const <_ImportEdge>[])
        if (edge.prefix == prefix && _combinatorsAllow(edge.combinators, name))
          edge.targetLib,
    ];
    while (queue.isNotEmpty) {
      final String lib = queue.removeLast();
      if (!seen.add(lib)) continue;
      out.add(lib);
      if (!libDeclaresTopLevel(lib, name)) {
        for (final _ExportEdge exp in _exports[lib] ?? const <_ExportEdge>[]) {
          if (_combinatorsAllow(exp.combinators, name)) {
            queue.add(exp.targetLib);
          }
        }
      }
    }
    return out;
  }

  /// 声明库 [declLib] 里的符号 [name] 对哪些库可见（私有名只对同库可见；公开名按反向
  /// `export` + `import` 链核对 `show` / `hide` / `as`）。
  List<_Consumer> visibleConsumers(
    String declLib,
    String name,
  ) => _consumerCache.putIfAbsent('$declLib|$name', () {
    if (name.startsWith('_')) {
      return <_Consumer>[
        (libId: declLib, unprefixed: true, prefixes: const <String>{}),
      ];
    }
    final Set<String> exportedBy = <String>{};
    final List<String> expQueue = <String>[declLib];
    while (expQueue.isNotEmpty) {
      final String cur = expQueue.removeLast();
      if (!exportedBy.add(cur)) continue;
      for (final String exporter in _directExporters[cur] ?? const <String>{}) {
        expQueue.add(exporter);
      }
    }
    final Set<String> candidates = <String>{
      declLib,
      for (final String expLib in exportedBy) ...?_directImporters[expLib],
    };
    final List<_Consumer> out = <_Consumer>[];
    for (final String cand in candidates) {
      final bool unprefixed =
          cand == declLib || importedLibs(cand, null, name).contains(declLib);
      final Set<String> prefixes = <String>{
        for (final String p in _allPrefixes[cand] ?? const <String>{})
          if (importedLibs(cand, p, name).contains(declLib)) p,
      };
      if (unprefixed || prefixes.isNotEmpty) {
        out.add((libId: cand, unprefixed: unprefixed, prefixes: prefixes));
      }
    }
    return out;
  });

  List<AstNode> _typeDeclsInLib(String libId, String name) => <AstNode>[
    for (final CompilationUnit u in unitsOfLib(libId))
      ...?_UnitIndex.of(u).typeDecls[name],
  ];

  /// 在 [at] 的声明作用域里解析类型声明 [name]（无前缀或经 import 前缀 [prefix]）。
  AstNode? resolveTypeDecl(String name, AstNode at, {String? prefix}) {
    final String? fromLib = libOf(at);
    if (fromLib == null) return null;
    if (prefix == null) {
      final List<AstNode> own = _typeDeclsInLib(fromLib, name);
      if (own.isNotEmpty) return own.first;
      if (libDeclaresTopLevel(fromLib, name)) return null;
      if (name.startsWith('_')) return null;
      for (final String lib in importedLibs(fromLib, null, name)) {
        final List<AstNode> found = _typeDeclsInLib(lib, name);
        if (found.isNotEmpty) return found.first;
      }
      return null;
    }
    if (name.startsWith('_')) return null;
    for (final String lib in importedLibs(fromLib, prefix, name)) {
      final List<AstNode> found = _typeDeclsInLib(lib, name);
      if (found.isNotEmpty) return found.first;
    }
    return null;
  }

  ClassDeclaration? resolveClass(String name, AstNode at, {String? prefix}) {
    final AstNode? d = resolveTypeDecl(name, at, prefix: prefix);
    return d is ClassDeclaration ? d : null;
  }

  List<_Callable> topCallablesInLib(String libId, String name) => <_Callable>[
    for (final CompilationUnit u in unitsOfLib(libId))
      for (final FunctionDeclaration f
          in _UnitIndex.of(u).topFunctions[name] ??
              const <FunctionDeclaration>[])
        if (!f.isSetter) _callableOf(f),
  ];

  List<Expression> topLevelValuesInLib(String libId, String name) {
    final List<Expression> out = <Expression>[];
    for (final CompilationUnit u in unitsOfLib(libId)) {
      final _UnitIndex ui = _UnitIndex.of(u);
      for (final VariableDeclaration v
          in ui.topVariables[name] ?? const <VariableDeclaration>[]) {
        if (v.initializer != null) out.add(v.initializer!);
      }
      for (final FunctionDeclaration f
          in ui.topFunctions[name] ?? const <FunctionDeclaration>[]) {
        if (!f.isSetter &&
            (f.isGetter ||
                (f.functionExpression.parameters?.parameters.isEmpty ??
                    true))) {
          out.addAll(_returnsOf(f.functionExpression.body));
        }
      }
    }
    return out;
  }

  /// 类型声明 [typeDecl] 的静态字段 / 静态 getter [name]：(是否声明, 初值 / return 列表)。
  (bool, List<Expression>) staticFieldsOf(AstNode typeDecl, String name) {
    bool declared = false;
    final List<Expression> out = <Expression>[];
    for (final ClassMember c in _typeDeclMembers(typeDecl)) {
      if (c is FieldDeclaration && c.isStatic) {
        for (final VariableDeclaration v in c.fields.variables) {
          if (v.name.lexeme == name) {
            declared = true;
            if (v.initializer != null) out.add(v.initializer!);
          }
        }
      } else if (c is MethodDeclaration &&
          c.isStatic &&
          c.isGetter &&
          c.name.lexeme == name) {
        declared = true;
        out.addAll(_returnsOf(c.body));
      }
    }
    return (declared, out);
  }

  List<_Callable> staticMethodsOf(AstNode typeDecl, String name) => <_Callable>[
    for (final ClassMember c in _typeDeclMembers(typeDecl))
      if (c is MethodDeclaration &&
          c.isStatic &&
          !c.isGetter &&
          !c.isSetter &&
          c.name.lexeme == name)
        _callableOf(c),
  ];

  List<_Callable> instanceMethodsOf(AstNode typeDecl, String name) {
    final Set<AstNode> seen = <AstNode>{};
    final List<AstNode> queue = <AstNode>[typeDecl];
    while (queue.isNotEmpty) {
      final AstNode cur = queue.removeAt(0);
      if (!seen.add(cur)) continue;
      final List<_Callable> found = <_Callable>[
        for (final ClassMember c in _typeDeclMembers(cur))
          if (c is MethodDeclaration &&
              !c.isStatic &&
              !c.isGetter &&
              !c.isSetter &&
              c.name.lexeme == name)
            _callableOf(c),
      ];
      if (found.isNotEmpty) return found;
      queue.addAll(supertypesOf(cur));
    }
    return const <_Callable>[];
  }

  /// 实例成员体内裸调用 [name]：本类型自身的实例/静态方法优先，其次继承链上的实例方法。
  List<_Callable> methodsInHierarchy(AstNode typeDecl, String name) {
    final List<_Callable> own = <_Callable>[
      for (final ClassMember c in _typeDeclMembers(typeDecl))
        if (c is MethodDeclaration &&
            !c.isGetter &&
            !c.isSetter &&
            c.name.lexeme == name)
          _callableOf(c),
    ];
    if (own.isNotEmpty) return own;
    for (final AstNode sup in supertypesOf(typeDecl)) {
      final List<_Callable> inherited = instanceMethodsOf(sup, name);
      if (inherited.isNotEmpty) return inherited;
    }
    return const <_Callable>[];
  }

  bool typeDeclHasMember(
    AstNode typeDecl,
    String name, {
    required bool staticOnly,
  }) {
    final Set<AstNode> seen = <AstNode>{};
    final List<AstNode> queue = <AstNode>[typeDecl];
    while (queue.isNotEmpty) {
      final AstNode cur = queue.removeAt(0);
      if (!seen.add(cur)) continue;
      final bool isSelf = identical(cur, typeDecl);
      for (final ClassMember c in _typeDeclMembers(cur)) {
        if (c is FieldDeclaration) {
          if (staticOnly && !c.isStatic) continue;
          if (!isSelf && c.isStatic) continue;
          if (c.fields.variables.any(
            (VariableDeclaration v) => v.name.lexeme == name,
          )) {
            return true;
          }
        } else if (c is MethodDeclaration && c.name.lexeme == name) {
          if (staticOnly && !c.isStatic) continue;
          if (!isSelf && c.isStatic) continue;
          return true;
        }
      }
      if (!staticOnly) queue.addAll(supertypesOf(cur));
    }
    return false;
  }

  bool hasConstructor(AstNode typeDecl, String ctorName) =>
      _typeDeclMembers(typeDecl).any(
        (ClassMember c) =>
            c is ConstructorDeclaration && c.name?.lexeme == ctorName,
      );

  List<NamedType> _supertypeNodes(AstNode typeDecl) => switch (typeDecl) {
    ClassDeclaration() => <NamedType>[
      ?typeDecl.extendsClause?.superclass,
      ...?typeDecl.withClause?.mixinTypes,
      ...?typeDecl.implementsClause?.interfaces,
    ],
    MixinDeclaration() => <NamedType>[
      ...?typeDecl.onClause?.superclassConstraints,
      ...?typeDecl.implementsClause?.interfaces,
    ],
    EnumDeclaration() => <NamedType>[
      ...?typeDecl.withClause?.mixinTypes,
      ...?typeDecl.implementsClause?.interfaces,
    ],
    _ => const <NamedType>[],
  };

  List<AstNode> supertypesOf(AstNode typeDecl) =>
      _supertypesCache.putIfAbsent(typeDecl, () {
        final List<AstNode> out = <AstNode>[];
        for (final NamedType nt in _supertypeNodes(typeDecl)) {
          final AstNode? sup = resolveTypeDecl(
            nt.name.lexeme,
            typeDecl,
            prefix: nt.importPrefix?.name.lexeme,
          );
          if (sup != null) out.add(sup);
        }
        return out;
      });

  bool isSubtypeOrSame(AstNode sub, AstNode sup) {
    if (identical(sub, sup)) return true;
    final Set<AstNode> seen = <AstNode>{sub};
    final List<AstNode> queue = <AstNode>[...supertypesOf(sub)];
    while (queue.isNotEmpty) {
      final AstNode cur = queue.removeLast();
      if (identical(cur, sup)) return true;
      if (!seen.add(cur)) continue;
      queue.addAll(supertypesOf(cur));
    }
    return false;
  }

  bool typesCompatible(AstNode a, AstNode b) =>
      isSubtypeOrSame(a, b) || isSubtypeOrSame(b, a);

  /// 类型 [typeDecl] 自己或其任一超类型链节点是否名为 [typeName]（用于外部 / SDK 类型如
  /// `Directory` 与 `_FullDirectory implements Directory` 的兼容判定）。
  bool typeNameCompatible(AstNode typeDecl, String typeName) {
    final Set<AstNode> seen = <AstNode>{};
    final List<AstNode> queue = <AstNode>[typeDecl];
    while (queue.isNotEmpty) {
      final AstNode cur = queue.removeLast();
      if (!seen.add(cur)) continue;
      if (_typeDeclName(cur) == typeName) return true;
      for (final NamedType nt in _supertypeNodes(cur)) {
        if (nt.name.lexeme == typeName) return true;
      }
      queue.addAll(supertypesOf(cur));
    }
    return false;
  }

  /// 私有类型 [typeDecl] 在程序里是否存在公开子类型（无公开子类型时，其方法只在同库可见）。
  bool hasPublicSubtype(AstNode typeDecl) =>
      _publicSubtypeCache.putIfAbsent(typeDecl, () {
        for (final CompilationUnit u in units.values) {
          for (final List<AstNode> decls in _UnitIndex.of(u).typeDecls.values) {
            for (final AstNode d in decls) {
              if (identical(d, typeDecl)) continue;
              final String? n = _typeDeclName(d);
              if (n != null &&
                  !n.startsWith('_') &&
                  isSubtypeOrSame(d, typeDecl)) {
                return true;
              }
            }
          }
        }
        return false;
      });
}

/// 一个编译单元里按种类与名字归好的顶层声明与调用：一遍遍历建成、按单元缓存（[of]）。
///
/// 为什么要它：追根时每遇到一个名字都要问「哪些文件调了它」「哪些文件把它当 tear-off 交给
/// 集合方法」。单元按种类建一次索引（顶层函数 / 顶层变量 / 类型声明与裸调用 / 接收者调用 /
/// 构造调用分桶，局部函数与类方法不再混进顶层表），各次查询按声明作用域只扫可见桶。
final class _UnitIndex {
  _UnitIndex._();

  /// [unit] 的索引（第一次用到时建，之后同一个单元对象复用）。
  static _UnitIndex of(CompilationUnit unit) =>
      _cache[unit] ??= (_UnitIndexBuilder()..visitCompilationUnit(unit)).out;
  static final Expando<_UnitIndex> _cache = Expando<_UnitIndex>();

  /// 顶层函数 / getter 声明（不含局部函数与类方法）：名字 → 声明列表。
  final Map<String, List<FunctionDeclaration>> topFunctions =
      <String, List<FunctionDeclaration>>{};

  /// 顶层变量声明（含无初值的 `late`）：名字 → 声明列表。
  final Map<String, List<VariableDeclaration>> topVariables =
      <String, List<VariableDeclaration>>{};

  /// 顶层类 / mixin / enum / 具名 extension 声明：名字 → 声明列表。
  final Map<String, List<AstNode>> typeDecls = <String, List<AstNode>>{};

  /// 本单元所有顶层声明的名字（用于判定是否遮蔽外部导入）。
  final Set<String> topNames = <String>{};

  /// 无接收者（bare）调用（`realTarget == null`）：名字 → 调用列表。
  final Map<String, List<MethodInvocation>> bareCalls =
      <String, List<MethodInvocation>>{};

  /// 带接收者调用（`realTarget != null`）：名字 → 调用列表。
  final Map<String, List<MethodInvocation>> targetCalls =
      <String, List<MethodInvocation>>{};

  /// `id.method(…)`（`realTarget is SimpleIdentifier`）：目标名 → 方法名 → 调用列表。
  final Map<String, Map<String, List<MethodInvocation>>> namedTargetCalls =
      <String, Map<String, List<MethodInvocation>>>{};

  /// `p.Cls.method(…)`（`realTarget is PrefixedIdentifier`）：前缀 → 类型名 → 方法名 → 调用列表。
  final Map<String, Map<String, Map<String, List<MethodInvocation>>>>
  prefixedNamedCalls =
      <String, Map<String, Map<String, List<MethodInvocation>>>>{};

  /// `const/new Cls(…)` / `const/new p.Cls(…)`：类型名 → 构造调用列表。
  final Map<String, List<InstanceCreationExpression>> unnamedCtors =
      <String, List<InstanceCreationExpression>>{};

  /// `const/new Cls.named(…)` / `const/new p.Cls.named(…)`：类型名 → 构造名 → 构造调用列表。
  final Map<String, Map<String, List<InstanceCreationExpression>>> namedCtors =
      <String, Map<String, List<InstanceCreationExpression>>>{};

  /// 裸 tear-off 交给集合方法（`roots.expand(_scan)`）：名字 → `(集合调用, 实参标识符)`。
  final Map<String, List<(MethodInvocation, SimpleIdentifier)>> bareTearOffs =
      <String, List<(MethodInvocation, SimpleIdentifier)>>{};

  /// 带前缀 tear-off 交给集合方法（`roots.expand(h.scan)`）：前缀 → 名字 → `(集合调用, 实参)`。
  final Map<String, Map<String, List<(MethodInvocation, PrefixedIdentifier)>>>
  prefixedTearOffs =
      <String, Map<String, List<(MethodInvocation, PrefixedIdentifier)>>>{};
}

class _UnitIndexBuilder extends RecursiveAstVisitor<void> {
  final _UnitIndex out = _UnitIndex._();

  @override
  void visitCompilationUnit(CompilationUnit node) {
    for (final CompilationUnitMember d in node.declarations) {
      switch (d) {
        case TopLevelVariableDeclaration():
          for (final VariableDeclaration v in d.variables.variables) {
            final String name = v.name.lexeme;
            (out.topVariables[name] ??= <VariableDeclaration>[]).add(v);
            out.topNames.add(name);
          }
        case FunctionDeclaration():
          final String name = d.name.lexeme;
          (out.topFunctions[name] ??= <FunctionDeclaration>[]).add(d);
          out.topNames.add(name);
        case ClassDeclaration():
          final String name = d.namePart.typeName.lexeme;
          (out.typeDecls[name] ??= <AstNode>[]).add(d);
          out.topNames.add(name);
        case MixinDeclaration():
          final String name = d.name.lexeme;
          (out.typeDecls[name] ??= <AstNode>[]).add(d);
          out.topNames.add(name);
        case EnumDeclaration():
          final String name = d.namePart.typeName.lexeme;
          (out.typeDecls[name] ??= <AstNode>[]).add(d);
          out.topNames.add(name);
        case ExtensionDeclaration():
          final String? name = d.name?.lexeme;
          if (name != null) {
            (out.typeDecls[name] ??= <AstNode>[]).add(d);
            out.topNames.add(name);
          }
        case GenericTypeAlias():
          out.topNames.add(d.name.lexeme);
        case FunctionTypeAlias():
          out.topNames.add(d.name.lexeme);
        default:
          break;
      }
    }
    super.visitCompilationUnit(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final String m = node.methodName.name;
    final Expression? t = node.realTarget;
    if (t == null) {
      (out.bareCalls[m] ??= <MethodInvocation>[]).add(node);
    } else {
      (out.targetCalls[m] ??= <MethodInvocation>[]).add(node);
      if (t is SimpleIdentifier) {
        ((out.namedTargetCalls[t.name] ??=
                    <String, List<MethodInvocation>>{})[m] ??=
                <MethodInvocation>[])
            .add(node);
      } else if (t is PrefixedIdentifier) {
        (((out.prefixedNamedCalls[t.prefix.name] ??=
                        <String, Map<String, List<MethodInvocation>>>{})[t
                        .identifier
                        .name] ??=
                    <String, List<MethodInvocation>>{})[m] ??=
                <MethodInvocation>[])
            .add(node);
      }
    }
    final List<Argument> args = node.argumentList.arguments.toList();
    if (const <String>{
          'map',
          'expand',
          'forEach',
          'where',
          'any',
          'every',
        }.contains(m) &&
        args.length == 1) {
      final Expression a = args.single.argumentExpression;
      if (a is SimpleIdentifier) {
        (out.bareTearOffs[a.name] ??= <(MethodInvocation, SimpleIdentifier)>[])
            .add((node, a));
      } else if (a is PrefixedIdentifier) {
        ((out.prefixedTearOffs[a.prefix.name] ??=
                    <String, List<(MethodInvocation, PrefixedIdentifier)>>{})[a
                    .identifier
                    .name] ??=
                <(MethodInvocation, PrefixedIdentifier)>[])
            .add((node, a));
      }
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    final String type = constructedNameOf(node).type;
    final String? ctor = constructedNameOf(node).constructor;
    if (ctor == null) {
      (out.unnamedCtors[type] ??= <InstanceCreationExpression>[]).add(node);
    } else {
      ((out.namedCtors[type] ??=
                  <String, List<InstanceCreationExpression>>{})[ctor] ??=
              <InstanceCreationExpression>[])
          .add(node);
    }
    super.visitInstanceCreationExpression(node);
  }
}

/// `<x>.listSync(…)` / `<x>.list(…)`。`Directory.list` / `listSync` 只有命名参数
/// recursive / followLinks；带位置参数或别的命名参数的（`service.list(section: …)`、
/// `Scaffold.list(child: …)`）不是列目录。`Directory.list()`（与 `Glob.list()`）返回
/// `Stream`，结果被直接 `await` 的 `list()` 返回的是 `Future`（`await subscriptions.list()`），
/// 接收者不是目录。
bool _isDirectoryListing(MethodInvocation node) {
  final String m = node.methodName.name;
  if (m == 'list' && node.parent is AwaitExpression) return false;
  return (m == 'listSync' || m == 'list') &&
      node.realTarget != null &&
      node.argumentList.arguments.every(
        (Argument a) =>
            a is NamedArgument &&
            const <String>{'recursive', 'followLinks'}.contains(a.name.lexeme),
      );
}

/// 单次遍历收集列目录、`ls-files` 和可能命中跨文件摘要的调用点。
class _Sites extends RecursiveAstVisitor<void> {
  // 同一个解析单元会出现在许多入口的闭包里。只复用语法位置，
  // 每个入口的可见声明、调用实参和路径仍按自己的上下文求值。
  static final Expando<_Sites> _cache = Expando<_Sites>();
  static _Sites of(CompilationUnit unit) =>
      _cache[unit] ??= (_Sites()..visitCompilationUnit(unit));

  final List<MethodInvocation> lists = <MethodInvocation>[];
  final List<ListLiteral> lsFiles = <ListLiteral>[];
  final List<AstNode> calls = <AstNode>[];

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    calls.add(node);
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    calls.add(node);
    if (_isDirectoryListing(node)) lists.add(node);
    super.visitMethodInvocation(node);
  }

  @override
  void visitListLiteral(ListLiteral node) {
    if (node.elements.any(
      (CollectionElement e) =>
          e is SimpleStringLiteral && e.value == 'ls-files',
    )) {
      lsFiles.add(node);
    }
    super.visitListLiteral(node);
  }
}

/// 从磁盘读：[repoRoot] 下的仓库根相对路径。
RepoSourceReader diskReader(String repoRoot) => (String repoPath) {
  final File f = File('$repoRoot/$repoPath');
  return f.existsSync() ? f.readAsStringSync() : null;
};

/// 从磁盘判目录（`''` 是仓库根）。
///
/// 路径要与磁盘上的真名逐字相同：Windows 的路径归一化会让 `existsSync` 认下并不存在的名字
/// （大小写不同的 `Fushi`、末尾带空格 / 点的 `fushi/   `），同一份源码在 Windows 与 POSIX 上
/// 就追出不同的根，守卫的判定随平台变。真名取 `resolveSymbolicLinksSync`（Windows 上给出磁盘
/// 上的大小写、去掉被归一化吞掉的尾部），不列目录：探测本身不是对仓库树的扫描。仓库里没有入库
/// 的符号链接（`git ls-files -s` 无 120000 项），解析前后只差归一化。
RepoDirProbe diskDirProbe(String repoRoot) {
  final Map<String, bool> cache = <String, bool>{};
  String slashes(String path) => path.replaceAll(r'\', '/');
  final String? rootReal = () {
    try {
      return slashes(Directory(repoRoot).resolveSymbolicLinksSync());
    } on FileSystemException {
      return null;
    }
  }();

  /// [repoPath] 消掉 `.` / `..` 后的段；`..` 越出仓库根时为 null（不在仓库里，不比真名）。
  List<String>? normalized(String repoPath) {
    final List<String> out = <String>[];
    for (final String seg in repoPath.split('/')) {
      if (seg.isEmpty || seg == '.') continue;
      if (seg == '..') {
        if (out.isEmpty) return null;
        out.removeLast();
      } else {
        out.add(seg);
      }
    }
    return out;
  }

  bool probe(String repoPath) {
    try {
      final Directory dir = Directory(
        repoPath.isEmpty ? repoRoot : '$repoRoot/$repoPath',
      );
      if (!dir.existsSync()) return false;
      final List<String>? segs = normalized(repoPath);
      if (segs == null || segs.isEmpty || rootReal == null) return true;
      return slashes(dir.resolveSymbolicLinksSync()) ==
          '$rootReal/${segs.join('/')}';
    } on FileSystemException {
      // 不是合法路径的字符串（`Deck::Sub` 这种在 Windows 上 existsSync 直接抛）：不是目录。
      return false;
    }
  }

  return (String repoPath) =>
      cache.putIfAbsent(repoPath, () => probe(repoPath));
}

/// 一个变量的全部来源：初值 / 零参 getter 的 return 与赋值右值（[values]），加上作用域里
/// 对它的集合写（[writes]，见 [_Writes]）。
final class _VarSources {
  _VarSources.of(List<Expression> base, this.writes)
    : values = <Expression>[...base, ...?writes?.values];

  final List<Expression> values;
  final _Writes? writes;

  /// 有算不出写了什么的写（复合赋值、`fillRange` …）。
  bool get opaque => writes?.opaque ?? false;

  /// 集合被增过元素或有算不出的写。
  bool get mutated {
    final _Writes? w = writes;
    return w != null && (w.elems.isNotEmpty || w.iters.isNotEmpty || w.opaque);
  }

  bool get isEmpty => values.isEmpty && !mutated;
}

/// 对变量 [name] 的全部写：`=` / `??=` 的右值进 [values]；集合增单个元素（`add` /
/// `insert` / `[i] = e`，含级联）进 [elems]，整批加入（`addAll` / `insertAll` /
/// `setAll`）进 [iters]；复合赋值（`+=` 等）、`++` / `--` 与算不出加了什么的集合写
/// （`fillRange` / `putIfAbsent` …）记 [opaque]，取值方据此判追不到。
///
/// [fieldsToo] 让 `this.name` 也算；[qualifier] 只认 `qualifier.name`（静态字段）；
/// [skip] 判掉被同名局部变量 / 形参遮住的写；[_Writes.exact] 只认与给定接收者同一个
/// 节点的写（级联段）。
class _Writes extends RecursiveAstVisitor<void> {
  _Writes(
    this.name, {
    this.fieldsToo = false,
    this.qualifier,
    this.qualifierPrefix,
    this.skip,
    this.local = false,
    this.memberOnly = false,
  }) : exact = null;

  _Writes.exact(Expression this.exact)
    : name = '',
      fieldsToo = false,
      qualifier = null,
      qualifierPrefix = null,
      skip = null,
      local = true,
      memberOnly = false;

  /// 只认任意对象上的同名成员（`r.name` / `a.b.name`，不含 `this.name`）：别处经实例
  /// 写类字段。
  final bool memberOnly;

  /// 局部变量：每次进函数都是新的对象，被 return 出去不算别名。
  final bool local;

  /// 变量作为实参交出去的地方（是否只读由取值方判，见 `_readOnlyUse`）。
  final List<Expression> escapes = <Expression>[];

  /// 变量有了别名：赋给别的变量 / 字段、放进别的集合 / record、非局部变量被 return。
  bool aliased = false;

  final String name;
  final bool fieldsToo;
  final String? qualifier;
  final String? qualifierPrefix;
  final Expression? exact;
  final bool Function(SimpleIdentifier site)? skip;
  final List<Expression> values = <Expression>[];
  final List<Expression> elems = <Expression>[];
  final List<Expression> iters = <Expression>[];
  bool opaque = false;

  void absorb(_Writes other) {
    values.addAll(other.values);
    elems.addAll(other.elems);
    iters.addAll(other.iters);
    escapes.addAll(other.escapes);
    opaque = opaque || other.opaque;
    aliased = aliased || other.aliased;
  }

  /// 变量被读到的一处 [node]：按它所在的位置判是不是交出去了。
  void _use(Expression node) {
    if (exact != null) return;
    AstNode n = node;
    while (true) {
      final AstNode? p = n.parent;
      if (p is ParenthesizedExpression ||
          p is AsExpression ||
          p is AwaitExpression ||
          (p is ConditionalExpression && !identical(p.condition, n)) ||
          (p is BinaryExpression && p.operator.lexeme == '??') ||
          (p is PostfixExpression && p.operator.lexeme == '!') ||
          (p is CascadeExpression && identical(receiverOf(p), n))) {
        n = p!;
        continue;
      }
      break;
    }
    final AstNode? p = n.parent;
    // 增元素的方法被当 tear-off 取走（`forEach(out.add)`、`final f = out.add`）：之后
    // 加进去什么看不见。
    final String? member = switch (p) {
      PrefixedIdentifier(:final SimpleIdentifier prefix)
          when identical(prefix, n) =>
        p.identifier.name,
      PropertyAccess(:final Expression? realTarget)
          when identical(realTarget, n) =>
        p.propertyName.name,
      _ => null,
    };
    if (member != null) {
      if (_growingMethods.contains(member)) opaque = true;
      return;
    }
    if (n is Expression && (p is ArgumentList || p is NamedArgument)) {
      escapes.add(n);
    } else if ((p is VariableDeclaration && identical(p.initializer, n)) ||
        (p is AssignmentExpression && identical(p.rightHandSide, n)) ||
        (p is ConstructorFieldInitializer && identical(p.expression, n)) ||
        p is ListLiteral ||
        p is SetOrMapLiteral ||
        p is MapLiteralEntry ||
        p is IfElement ||
        p is ForElement ||
        p is RecordLiteral ||
        p is RecordLiteralNamedField) {
      aliased = true;
    } else if (p is ReturnStatement ||
        p is ExpressionFunctionBody ||
        p is YieldStatement) {
      if (!local) aliased = true;
    }
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final AstNode? p = node.parent;
    // 写的左值、调用的接收者、成员名本身由各自的 visit 处理。
    final bool member =
        (p is PrefixedIdentifier && identical(p.identifier, node)) ||
        (p is PropertyAccess && identical(p.propertyName, node)) ||
        (p is MethodInvocation && identical(p.methodName, node));
    if (!member && !memberOnly && _isVar(node)) _use(node);
    super.visitSimpleIdentifier(node);
  }

  @override
  void visitPropertyAccess(PropertyAccess node) {
    if ((fieldsToo || memberOnly || qualifierPrefix != null) && _isVar(node)) {
      _use(node);
    }
    super.visitPropertyAccess(node);
  }

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    if ((qualifier != null || memberOnly) &&
        qualifierPrefix == null &&
        _isVar(node)) {
      _use(node);
    }
    super.visitPrefixedIdentifier(node);
  }

  @override
  void visitConstructorFieldInitializer(ConstructorFieldInitializer node) {
    if (fieldsToo && exact == null && node.fieldName.name == name) {
      values.add(node.expression);
    }
    super.visitConstructorFieldInitializer(node);
  }

  bool _isVar(Expression? e) {
    if (e == null) return false;
    final Expression? only = exact;
    if (only != null) return identical(e, only);
    final Expression x = e.unParenthesized;
    final SimpleIdentifier? site = switch (x) {
      SimpleIdentifier()
          when qualifier == null &&
              qualifierPrefix == null &&
              !memberOnly &&
              x.name == name =>
        x,
      PropertyAccess(:final Expression? realTarget)
          when x.propertyName.name == name &&
              ((fieldsToo && realTarget is ThisExpression) ||
                  (memberOnly && realTarget is! ThisExpression) ||
                  (qualifierPrefix != null &&
                      qualifier != null &&
                      realTarget is PrefixedIdentifier &&
                      realTarget.prefix.name == qualifierPrefix &&
                      realTarget.identifier.name == qualifier)) =>
        x.propertyName,
      PrefixedIdentifier()
          when x.identifier.name == name &&
              qualifierPrefix == null &&
              (memberOnly ||
                  (qualifier != null && x.prefix.name == qualifier)) =>
        x.identifier,
      _ => null,
    };
    return site != null && !(skip?.call(site) ?? false);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final Expression l = node.leftHandSide;
    final String op = node.operator.lexeme;
    final bool plain = op == '=' || op == '??=';
    if (_isVar(l)) {
      if (plain) {
        values.add(node.rightHandSide);
      } else {
        opaque = true;
      }
    } else if (l is IndexExpression && _isVar(l.realTarget)) {
      if (plain) {
        elems.add(node.rightHandSide);
      } else {
        opaque = true;
      }
    }
    super.visitAssignmentExpression(node);
  }

  @override
  void visitPrefixExpression(PrefixExpression node) {
    final String op = node.operator.lexeme;
    if ((op == '++' || op == '--') && _isVar(node.operand)) opaque = true;
    super.visitPrefixExpression(node);
  }

  @override
  void visitPostfixExpression(PostfixExpression node) {
    final String op = node.operator.lexeme;
    if ((op == '++' || op == '--') && _isVar(node.operand)) opaque = true;
    super.visitPostfixExpression(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (_isVar(node.realTarget)) {
      final List<Expression> a = <Expression>[
        for (final Argument x in node.argumentList.arguments)
          x.argumentExpression,
      ];
      switch (node.methodName.name) {
        case 'add' when a.length == 1:
          elems.add(a[0]);
        case 'insert' when a.length == 2:
          elems.add(a[1]);
        case 'addAll' when a.length == 1:
          iters.add(a[0]);
        case 'insertAll' || 'setAll' when a.length == 2:
          iters.add(a[1]);
        case final String m when _growingMethods.contains(m):
          opaque = true;
      }
    }
    super.visitMethodInvocation(node);
  }
}

/// 给集合加元素的方法：被当 tear-off 取走时加了什么看不见。
const Set<String> _growingMethods = <String>{
  'add',
  'insert',
  'addAll',
  'insertAll',
  'setAll',
  'fillRange',
  'replaceRange',
  'setRange',
  'putIfAbsent',
  'update',
  'updateAll',
  'addEntries',
  'addFirst',
  'addLast',
};

/// 函数体里的调用点与作为实参的 tear-off（保留完整节点，供按声明作用域解析目标）。
class _CallSites extends RecursiveAstVisitor<void> {
  final List<MethodInvocation> invocations = <MethodInvocation>[];
  final List<SimpleIdentifier> bareTearOffs = <SimpleIdentifier>[];
  final List<PrefixedIdentifier> prefixedTearOffs = <PrefixedIdentifier>[];

  @override
  void visitMethodInvocation(MethodInvocation node) {
    invocations.add(node);
    super.visitMethodInvocation(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final AstNode? p = node.parent;
    if (p is ArgumentList ||
        (p is NamedArgument && identical(p.argumentExpression, node))) {
      bareTearOffs.add(node);
    }
    super.visitSimpleIdentifier(node);
  }

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    final AstNode? p = node.parent;
    if (p is ArgumentList ||
        (p is NamedArgument && identical(p.argumentExpression, node))) {
      prefixedTearOffs.add(node);
    }
    super.visitPrefixedIdentifier(node);
  }
}

/// 把集合当实参交给它们只读不写：测试断言与 matcher、拷贝构造、拿它当数据源的集合方法、
/// 进程参数、序列化。
const Set<String> _readOnlyCallees = <String>{
  'expect',
  'expectLater',
  'print',
  'identical',
  'fail',
  'reason',
  'equals',
  'orderedEquals',
  'unorderedEquals',
  'containsAll',
  'containsAllInOrder',
  'isIn',
  'hasLength',
  'same',
  'isNot',
  'contains',
  'everyElement',
  'anyElement',
  'of',
  'from',
  'unmodifiable',
  'UnmodifiableListView',
  'UnmodifiableSetView',
  'UnmodifiableMapView',
  'addAll',
  'addEntries',
  'insertAll',
  'setAll',
  'difference',
  'intersection',
  'union',
  'followedBy',
  'join',
  'joinAll',
  'jsonEncode',
  'encode',
  'run',
  'runSync',
  'start',
  'listEquals',
  'setEquals',
  'mapEquals',
};

/// 表达式里字面出现的标识符（成员名、命名实参名不算）。
class _Mentions extends RecursiveAstVisitor<void> {
  final List<SimpleIdentifier> found = <SimpleIdentifier>[];

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final AstNode? p = node.parent;
    final bool member =
        (p is PrefixedIdentifier && identical(p.identifier, node)) ||
        (p is PropertyAccess && identical(p.propertyName, node)) ||
        (p is MethodInvocation && identical(p.methodName, node));
    if (!member) found.add(node);
    super.visitSimpleIdentifier(node);
  }
}

/// 从 [tests]（仓库根相对）出发，沿 import / export / part 指令（相对路径与本仓库包的
/// `package:`，可传递）到得了的本仓库产品代码：`fushi/lib/**` 与 `packages/<包>/lib/**`。
///
/// [repoDirectoryScans] 只沿相对指令收程序，`package:` 引进来的代码里的列目录它看不见；
/// 守卫拿这个集合逐个求一遍，断言里面没有追得到仓库目录的列目录。
Set<String> packageReachableLibs(
  Iterable<String> tests,
  RepoSourceReader read, {
  Map<String, CompilationUnit?>? parsed,
}) {
  final Map<String, CompilationUnit?> cache =
      parsed ?? <String, CompilationUnit?>{};
  final Set<String> seen = <String>{};
  final Set<String> libs = <String>{};
  final List<String> queue = <String>[...tests];
  while (queue.isNotEmpty) {
    final String path = queue.removeLast();
    if (!seen.add(path)) continue;
    final CompilationUnit? unit = _parsed(path, read, cache);
    if (unit == null) continue;
    if (path.startsWith('fushi/lib/') ||
        RegExp(r'^packages/[^/]+/lib/').hasMatch(path)) {
      libs.add(path);
    }
    for (final (Directive _, String uri) in _directiveUris(unit)) {
      final String? r = _repoPathOf(path, uri);
      if (r != null) queue.add(r);
    }
  }
  return libs;
}

/// 根里的通配段换成具体的占位名。
String concreteGlob(String pattern) => pattern
    .split('/')
    .map(
      (String s) => s == '**'
          ? s
          : s
                .replaceAll(RegExp(r'\[[^\]]*\]'), 'x')
                .replaceAll('*', '__any__')
                .replaceAll('?', 'x'),
    )
    .join('/');

/// 按模式列（glob / `ls-files` pathspec）的 [scan]：照模式本身造的探针路径（通配段换成
/// 占位名；`**` 取零到两层；git pathspec 的 `*` 跨目录，另取前面再深两层）。
List<String> patternProbes(DirectoryScan scan) {
  final String raw = scan.pattern!;
  final String pattern = globBody(raw);
  final List<String> probes = _patternProbes(pattern, scan.pathspec);
  // 不区分大小写列的：再要一份大写的探针，只有不区分大小写的声明盖得住。
  return raw == pattern
      ? probes
      : <String>[...probes, for (final String p in probes) p.toUpperCase()];
}

List<String> _patternProbes(String pattern, bool pathspec) {
  List<String> acc = <String>[''];
  for (final String seg in pattern.split('/')) {
    // git pathspec 的 `*` 也匹配 `/`：带 `*` 的段另取「前面再深两层」。
    final List<String> options = seg == '**'
        ? <String>['', '__d1__', '__d1__/__d2__']
        : <String>[
            concreteGlob(seg),
            if (pathspec && seg.contains('*')) ...<String>[
              '__d1__/${concreteGlob(seg)}',
              '__d1__/__d2__/${concreteGlob(seg)}',
            ],
          ];
    acc = <String>[
      for (final String a in acc)
        for (final String o in options)
          o.isEmpty ? a : (a.isEmpty ? o : '$a/$o'),
    ];
    if (acc.length > 16) acc = acc.take(16).toList();
  }
  // 末段是 `**` 时「零层」得到的是目录本身，补一个文件名。
  return <String>{
    for (final String a in acc)
      pattern.endsWith('**')
          ? (a.isEmpty ? '__scope_probe__' : '$a/__scope_probe__')
          : a,
  }.toList();
}

/// 测试 [test]（仓库根相对）的全部列目录：程序本身的，连同经 `package:` 引进的产品代码按
/// 形参摘要算出来的。`// tests-for-changes-ignore:` 也作用在列目录的根上、声明也要盖住按模式
/// 列的探针（scan_scope_check 的 checkScanScopes），两种声明的活性要对着引用与这里两边一起判。
List<DirectoryScan> tracedScans(
  String test, {
  required RepoSourceReader read,
  required RepoDirProbe isDir,
}) => repoDirectoryScans(
  test,
  read: read,
  isDir: isDir,
  summaries: listingSummaries(
    packageReachableLibs(<String>[test], read),
    read: read,
    isDir: isDir,
  ),
);
