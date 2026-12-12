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
    final _Sites sites = _Sites();
    own.accept(sites);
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
        final _Invocations v = _Invocations();
        own.accept(v);
        return <(AstNode, List<String>, String)>[
          for (final AstNode call in v.found)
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
    ],
  InstanceCreationExpression(:final ConstructorName constructorName) => <String>[
    constructorName.name == null
        ? 'c:${constructorName.type.name.lexeme}'
        : 'c:${constructorName.type.name.lexeme}.${constructorName.name!.name}',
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
  const _Other([this.type, this.named, this.args, this.env]);

  /// 构造调用的类名、命名构造名与实参：取 `.字段` 时按 `this.字段` 形参绑定回实参。
  final String? type;
  final String? named;
  final ArgumentList? args;
  final _Env? env;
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

/// 形参绑定：进函数体时形参名 → 本调用点的实参（连同实参自己的绑定）。
class _Env {
  _Env(this.bindings);
  final Map<String, List<_Src>> bindings;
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

  String? _pathOf(AstNode n) {
    final CompilationUnit? unit = n.thisOrAncestorOfType<CompilationUnit>();
    for (final MapEntry<String, CompilationUnit> e in units.entries) {
      if (identical(e.value, unit)) return e.key;
    }
    return null;
  }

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
      final _Sites sites = _Sites();
      e.value.accept(sites);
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
        final _Invocations calls = _Invocations();
        e.value.accept(calls);
        for (final AstNode call in calls.found) {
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
      final List<CompilationUnit>? pref = t is SimpleIdentifier
          ? _nonEmpty(_prefixedUnits(t.name, call))
          : null;
      final bool bare = t == null || pref != null;
      // 先看有没有同名摘要：绝大多数调用点到这里就结束，不必去程序里找声明。
      if (!summaries.containsKey('f:$name') &&
          !summaries.containsKey('c:$name') &&
          !(t is SimpleIdentifier &&
              summaries.containsKey('c:${t.name}.$name'))) {
        return;
      }
      if (bare &&
          _index
              .callables(name, at: call, prefixUnits: pref)
              .any((_Callable c) => !summary || _sameUnit(c.node, call))) {
        return;
      }
      if (bare && RegExp(r'^_*[A-Z]').hasMatch(name)) {
        if (_declaresClass(name, call)) return;
        heads.add('c:$name');
      } else {
        heads.add('f:$name');
        if (t is SimpleIdentifier &&
            RegExp(r'^_*[A-Z]').hasMatch(t.name) &&
            !_declaresClass(t.name, call)) {
          heads.add('c:${t.name}.$name');
        }
      }
    } else if (call is InstanceCreationExpression) {
      args = call.argumentList;
      final String type = call.constructorName.type.name.lexeme;
      final String? named = call.constructorName.name?.name;
      final String head = named == null ? 'c:$type' : 'c:$type.$named';
      if (!summaries.containsKey(head) || _declaresClass(type, call)) {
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

  /// 类 [name] 由程序声明（测试侧：程序里任一文件；摘要模式：[at] 所在文件）。
  bool _declaresClass(String name, AstNode at) {
    final ClassDeclaration? c = _index.classNamed(name);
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

  static List<CompilationUnit>? _nonEmpty(List<CompilationUnit> l) =>
      l.isEmpty ? null : l;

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
      if (env?.bindings[name] != null) continue;
      if (_localSources(id, name) != null) continue;
      final _ParamSite? site = _enclosingParam(id, name);
      if (site != null) {
        if (site.exported) _touched.add(_siteKey(site));
        continue;
      }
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
          if (!seen.add('$root|$glob|$rec')) continue;
          yield (
            file: file,
            line: line,
            root: root,
            recursive: rec,
            pattern: glob,
            pathspec: pathspec,
            origin: v.origin ?? file,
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
      e is SimpleIdentifier && e.name == 'Process';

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

  /// 从 [from] 的函数体出发，沿调用（按名字，含 tear-off）能不能走到声明 [target]。
  bool _reaches(AstNode from, AstNode target) {
    final Set<AstNode> seen = <AstNode>{};
    final List<AstNode> todo = <AstNode>[from];
    while (todo.isNotEmpty) {
      final AstNode f = todo.removeLast();
      if (!seen.add(f)) continue;
      final _CallNames calls = _CallNames();
      f.accept(calls);
      for (final (String name, AstNode site) in calls.found) {
        // 作为实参的名字是局部变量 / 形参时不是 tear-off。
        if (site is SimpleIdentifier &&
            (_localSources(site, name) != null ||
                _enclosingParam(site, name) != null)) {
          continue;
        }
        for (final _Callable c in _index.callables(name, at: site)) {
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
        x.realTarget == null &&
        x.methodName.name == 'Glob' &&
        x.argumentList.arguments.isNotEmpty) {
      return x.argumentList.arguments.first.argumentExpression;
    }
    if (x is InstanceCreationExpression &&
        x.constructorName.type.name.lexeme == 'Glob' &&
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
      yield* _evalInner(e.unParenthesized, env, depth + 1);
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
        yield* _eval(x.thenExpression, env, depth);
        yield* _eval(x.elseExpression, env, depth);
      case AwaitExpression():
        yield* _eval(x.expression, env, depth);
      case AsExpression():
        yield* _eval(x.expression, env, depth);
      case PostfixExpression(operator: final op) when op.lexeme == '!':
        yield* _eval(x.operand, env, depth);
      case CascadeExpression():
        yield* _eval(receiverOf(x)!, env, depth);
      case InstanceCreationExpression():
        yield* _creation(
          x.constructorName.type.name.lexeme,
          x.constructorName.name?.name,
          x.argumentList,
          env,
          depth,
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
          yield* _srcVals(els, depth);
        }
      default:
        yield _unknown;
    }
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
    int depth,
  ) sync* {
    if (args.arguments.isEmpty) {
      yield const <String>{'Directory', 'File', 'Uri', 'Glob'}.contains(type)
          ? _unknown
          : _Other(type, named, args, env);
      return;
    }
    final Expression first = args.arguments.first.argumentExpression;
    if (type == 'Directory' && (named == null || named == 'fromUri')) {
      yield* _eval(first, env, depth);
    } else if (type == 'File' && named == null) {
      yield* _eval(first, env, depth);
    } else if (type == 'Uri' &&
        (named == 'directory' || named == 'file' || named == 'parse')) {
      yield* _eval(first, env, depth);
    } else if (type == 'Directory' || type == 'File' || type == 'Uri') {
      yield _unknown;
    } else {
      // 别的类的实例：不是路径（取字段时按构造实参追）。
      yield _Other(type, named, args, env);
    }
  }

  bool _isPathPrefix(String name, AstNode at) {
    final CompilationUnit? unit = at.thisOrAncestorOfType<CompilationUnit>();
    if (unit == null) return false;
    for (final Directive d in unit.directives) {
      if (d is ImportDirective &&
          d.uri.stringValue == 'package:path/path.dart' &&
          d.prefix?.name == name) {
        return true;
      }
    }
    return false;
  }

  bool _importsPathUnprefixed(AstNode at) {
    final CompilationUnit? unit = at.thisOrAncestorOfType<CompilationUnit>();
    if (unit == null) return false;
    return unit.directives.any(
      (Directive d) =>
          d is ImportDirective &&
          d.uri.stringValue == 'package:path/path.dart' &&
          d.prefix == null,
    );
  }

  /// `import … as h` 拉进来的那份文件（及其 export）。
  List<CompilationUnit> _prefixedUnits(String prefix, AstNode at) {
    final CompilationUnit? unit = at.thisOrAncestorOfType<CompilationUnit>();
    final String? from = unit == null ? null : _pathOf(unit);
    if (unit == null || from == null) return <CompilationUnit>[];
    final List<CompilationUnit> out = <CompilationUnit>[];
    for (final Directive d in unit.directives) {
      if (d is ImportDirective && d.prefix?.name == prefix) {
        final String? uri = d.uri.stringValue;
        if (uri == null || uri.contains(':')) continue;
        final String target = joinRepoPath(_dirOf(from), uri);
        final List<String> todo = <String>[target];
        final Set<String> seen = <String>{};
        while (todo.isNotEmpty) {
          final String p = todo.removeLast();
          if (!seen.add(p)) continue;
          final CompilationUnit? u = units[p];
          if (u == null) continue;
          out.add(u);
          for (final Directive x in u.directives) {
            if (x is ExportDirective) {
              final String? xu = x.uri.stringValue;
              if (xu != null && !xu.contains(':')) {
                todo.add(joinRepoPath(_dirOf(p), xu));
              }
            }
          }
        }
      }
    }
    return out;
  }

  Iterable<_Val> _invocation(MethodInvocation x, _Env? env, int depth) sync* {
    final String name = x.methodName.name;
    final Expression? target = x.realTarget;
    final ArgumentList args = x.argumentList;
    // 构造调用（未解析树里 `Directory('x')` 是方法调用）。
    if (target == null &&
        const <String>{'Directory', 'File', 'Glob'}.contains(name)) {
      yield* _creation(name, null, args, env, depth);
      return;
    }
    if (target is SimpleIdentifier &&
        const <String>{'Directory', 'File', 'Uri'}.contains(target.name)) {
      yield* _creation(target.name, name, args, env, depth);
      return;
    }
    // path 包：任意前缀别名或不带前缀。
    final bool pathCall =
        (target is SimpleIdentifier && _isPathPrefix(target.name, x)) ||
        (target == null && _importsPathUnprefixed(x));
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
    // 程序里声明的函数 / 方法：带着本调用点的绑定进函数体取 return。
    final List<_Callable> decls = _index.callables(
      name,
      at: x,
      prefixUnits: target is SimpleIdentifier
          ? _prefixedUnits(target.name, x)
          : null,
    );
    if (decls.isEmpty) {
      // 不带接收者、大写开头又不是本程序里的函数：别的类的构造调用，不是路径。
      final bool ctor = target == null && RegExp(r'^_*[A-Z]').hasMatch(name);
      yield ctor ? _Other(name, null, args, env) : _unknown;
      return;
    }
    for (final _Callable c in decls) {
      final _Env bound = _bind(c.params, args, env);
      final List<Expression> returns = c.returns;
      if (returns.isEmpty) {
        yield _unknown;
        continue;
      }
      for (final Expression r in returns) {
        yield* _eval(r, bound, depth);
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

  _Env _bind(FormalParameterList? params, ArgumentList args, _Env? env) {
    final Map<String, List<_Src>> b = <String, List<_Src>>{};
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
            b[n] = <_Src>[_ExprSrc(a.argumentExpression, env)];
          }
        }
        if (!b.containsKey(n)) {
          final Expression? dv = _defaultValue(p);
          if (dv != null) b[n] = <_Src>[_ExprSrc(dv, null)];
        }
      } else {
        if (i < positional.length) {
          b[n] = <_Src>[_ExprSrc(positional[i], env)];
        } else {
          final Expression? dv = _defaultValue(p);
          if (dv != null) b[n] = <_Src>[_ExprSrc(dv, null)];
        }
        i++;
      }
    }
    return _Env(b);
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
    if (target is SimpleIdentifier) {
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
      final List<CompilationUnit> pref = _prefixedUnits(target.name, target);
      if (pref.isNotEmpty) {
        final List<Expression> found = <Expression>[
          for (final CompilationUnit u in pref)
            ..._index.topLevelValues(u, name),
        ];
        if (found.isEmpty) {
          yield _unknown;
        } else {
          for (final Expression f in found) {
            yield* _eval(f, null, depth);
          }
        }
        return;
      }
      final List<Expression> statics = _index.staticFields(target.name, name);
      if (statics.isNotEmpty) {
        final _VarSources vs = _VarSources.of(
          statics,
          _staticWrites(target.name, name),
        );
        if (vs.opaque) {
          yield _unknown;
          return;
        }
        for (final Expression f in vs.values) {
          yield* _eval(f, null, depth);
        }
        return;
      }
    }
    for (final _Val v in _eval(target, env, depth)) {
      if (v is _Other) {
        // 别的类的实例：字段按构造调用的 `this.字段` 实参追，追不到就是追不到。
        yield* _objectField(v, name, depth);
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
    final ClassDeclaration? cls = obj.type == null
        ? null
        : _index.classNamed(obj.type!);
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
            ).bindings[name];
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
    final _VarSources init = _index.fieldValues(cls, name);
    if (init.values.isEmpty || init.opaque) {
      yield _unknown;
      return;
    }
    for (final Expression e in init.values) {
      yield* _eval(e, null, depth);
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
      );
    }
    yield* acc;
  }

  /// 逐段拼接：临时目录污染整条路径；中间追不到的段让结果变成「前缀追不到」。
  List<_Val> _combine(
    List<_Val> acc,
    List<_Val> vals,
    String Function(String, String) cat,
  ) {
    if (vals.isEmpty) vals = <_Val>[_unknown];
    final List<_Val> out = <_Val>[];
    for (final _Val a in acc) {
      for (final _Val v in vals) {
        if (a is _Temp || v is _Temp) {
          out.add(_temp);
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
    final List<_Src>? bound = env?.bindings[name];
    if (bound != null) {
      yield* _srcVals(bound, depth);
      return;
    }
    // 集合方法回调形参：被迭代集合的元素。
    final Expression? over = _closureIterable(id, name);
    if (over != null) {
      yield* _elementsVals(over, env, depth);
      return;
    }
    // for-in 循环变量。
    final ForEachPartsWithDeclaration? loop = _enclosingLoopOver(id, name);
    if (loop != null) {
      yield* _elementsVals(loop.iterable, env, depth);
      return;
    }
    // 形参：全部调用点的实参。
    final _ParamSite? param = _enclosingParam(id, name);
    if (param != null) {
      yield* _paramValues(param, depth);
      return;
    }
    // 局部变量：初值 + 赋值。
    final _VarSources? local = _localSources(id, name);
    if (local != null) {
      if (local.values.isEmpty || local.opaque) {
        yield _unknown;
        return;
      }
      for (final Expression l in local.values) {
        yield* _eval(l, env, depth);
      }
      return;
    }
    // 所在类的字段：初值、类内赋值、`this.x` 构造形参在构造调用点的实参。
    final ClassDeclaration? cls = id.thisOrAncestorOfType<ClassDeclaration>();
    if (cls != null) {
      final _VarSources fields = _index.fieldValues(cls, name);
      final List<_Src> ctor = _fieldFormalSources(cls, name);
      if (!fields.isEmpty || ctor.isNotEmpty) {
        if (fields.opaque) {
          yield _unknown;
          return;
        }
        for (final Expression f in fields.values) {
          yield* _eval(f, null, depth);
        }
        yield* _srcVals(ctor, depth);
        return;
      }
    }
    // 顶层常量 / 变量 / getter / 零参函数（本文件与闭包里的文件）。
    final _VarSources top = _topLevelSources(id, name);
    if (top.values.isEmpty || top.opaque) {
      yield _unknown;
      return;
    }
    for (final Expression t in top.values) {
      yield* _eval(t, null, depth);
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

  /// 顶层 [name] 的初值 / 零参函数的 return，加上程序里任何地方对它的写（没被同名局部
  /// 变量或形参遮住的赋值、集合增元素）。
  _VarSources _topLevelSources(AstNode at, String name) {
    final CompilationUnit? own = at.thisOrAncestorOfType<CompilationUnit>();
    List<Expression> top = <Expression>[
      if (own != null) ..._index.topLevelValues(own, name),
    ];
    if (top.isEmpty) {
      top = <Expression>[
        for (final CompilationUnit u in units.values)
          if (!identical(u, own)) ..._index.topLevelValues(u, name),
      ];
    }
    final _Writes w = _topWrites.putIfAbsent(name, () {
      final _Writes w = _Writes(
        name,
        skip: (SimpleIdentifier site) =>
            _localSources(site, name) != null ||
            _enclosingParam(site, name) != null,
      );
      for (final CompilationUnit u in units.values) {
        u.accept(w);
      }
      return w;
    });
    return _VarSources.of(top, w);
  }

  final Map<String, _Writes> _topWrites = <String, _Writes>{};

  /// 静态字段 `Cls.name` 的写：别处的 `Cls.name = …` / `Cls.name.add(…)`，类体里不带
  /// 前缀的同名写。
  _Writes _staticWrites(String className, String name) {
    final _Writes w = _Writes(name, qualifier: className);
    for (final CompilationUnit u in units.values) {
      for (final CompilationUnitMember m in u.declarations) {
        if (m is ClassDeclaration && m.namePart.typeName.lexeme == className) {
          final _Writes inner = _Writes(name, fieldsToo: true);
          m.accept(inner);
          w.absorb(inner);
        } else {
          m.accept(w);
        }
      }
    }
    return w;
  }

  /// 类 [cls] 的 `this.name` 构造形参在各构造调用点的实参（与默认值）。
  List<_Src> _fieldFormalSources(ClassDeclaration cls, String name) {
    final List<_Src> out = <_Src>[];
    final String className = cls.namePart.typeName.lexeme;
    final ClassBody body = cls.body;
    if (body is! BlockClassBody) return out;
    for (final ClassMember m in body.members) {
      if (m is! ConstructorDeclaration) continue;
      for (final FormalParameter p in m.parameters.parameters) {
        if (p is FieldFormalParameter && p.name.lexeme == name) {
          for (final ArgumentList args in _index.constructorCalls(
            className,
            m.name?.lexeme,
          )) {
            out.addAll(
              _bind(m.parameters, args, null).bindings[name] ?? const <_Src>[],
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

  /// 形参 [site] 在全部调用点的实参；函数以 tear-off 交给集合方法（`roots.expand(_scan)`）
  /// 的，第一个位置形参取那个集合的元素。
  List<_Src> _paramSources(_ParamSite site, int depth) {
    final List<_Src> out = <_Src>[
      for (final ArgumentList args in site.calls(_index))
        ...?_bind(site.params, args, null).bindings[site.name],
    ];
    final String? fn = site.function;
    final List<FormalParameter> ps = site.params.parameters.toList();
    if (fn != null && ps.isNotEmpty && ps.first.name?.lexeme == site.name) {
      for (final MethodInvocation call in _index.tearOffs(fn)) {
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
          ? x.constructorName.type.name.lexeme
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
        final List<_Src>? bound = env?.bindings[x.name];
        final _ParamSite? param = bound == null
            ? _enclosingParam(x, x.name)
            : null;
        // 局部 / 顶层集合变量：初值与赋值之外，作用域里对它的写（`add` / `addAll` /
        // `insert` / `[i] = e` / 级联）也是元素；复合赋值等算不出的写就是追不到。
        _VarSources? vars;
        _Env? varEnv;
        final List<_Src> srcs;
        if (bound != null) {
          srcs = bound;
        } else if (param != null) {
          srcs = _paramSources(param, depth);
        } else {
          final _VarSources? local = _localSources(x, x.name);
          final ClassDeclaration? cls = local == null
              ? x.thisOrAncestorOfType<ClassDeclaration>()
              : null;
          final _VarSources? field = cls == null
              ? null
              : _index.fieldValues(cls, x.name);
          final List<_Src> ctor = cls == null
              ? const <_Src>[]
              : _fieldFormalSources(cls, x.name);
          // 局部变量与使用点同一帧，沿用当前绑定；字段与顶层的不带绑定。
          varEnv = local != null ? env : null;
          vars =
              local ??
              (field != null && (!field.isEmpty || ctor.isNotEmpty)
                  ? field
                  : _topLevelSources(x, x.name));
          if (vars.opaque) return null;
          srcs = <_Src>[
            for (final Expression s in vars.values) _ExprSrc(s, varEnv),
            if (identical(vars, field)) ...ctor,
          ];
        }
        // 一个来源都没找到：只凭别处的写不能当成完整（初值可能在看不见的地方）。
        if (srcs.isEmpty) return null;
        final List<_Src> out = <_Src>[];
        for (final _Src s in srcs) {
          if (s is! _ExprSrc) return null;
          final List<_Src>? sub = _elements(s.expr, s.env, depth + 1);
          if (sub == null) return null;
          out.addAll(sub);
        }
        final _Writes? writes = vars?.writes;
        return writes == null ? out : _withWrites(out, writes, varEnv, depth);
      case PrefixedIdentifier(:final SimpleIdentifier identifier)
          when identifier.name == 'values' || identifier.name == 'keys':
        return _mapEntries(x.prefix, identifier.name);
      case MethodInvocation():
        return _invocationElements(x, env, depth);
      default:
        return null;
    }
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
      // 回调：函数字面量，或本程序里声明的函数的 tear-off（`map(_rootOf)`）。
      final FormalParameterList? params;
      final List<Expression> bodies;
      if (f is FunctionExpression) {
        params = f.parameters;
        bodies = _returnsOf(f.body);
      } else if (f is SimpleIdentifier) {
        final List<_Callable> fns = _index.callables(f.name, at: f);
        if (fns.length != 1) return null;
        params = fns.single.params;
        bodies = fns.single.returns;
      } else {
        return null;
      }
      final List<FormalParameter> ps =
          params?.parameters.toList() ?? <FormalParameter>[];
      final String? pn = ps.isNotEmpty ? ps.first.name?.lexeme : null;
      if (pn == null || bodies.isEmpty) return null;
      final List<_Src> out = <_Src>[];
      for (final _Src el in base) {
        final _Env bound = _Env(<String, List<_Src>>{
          ...?env?.bindings,
          pn: <_Src>[el],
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
    if (t == null ||
        (t is SimpleIdentifier && _prefixedUnits(t.name, x).isNotEmpty)) {
      final List<_Callable> decls = _index.callables(
        n,
        at: x,
        prefixUnits: t is SimpleIdentifier ? _prefixedUnits(t.name, x) : null,
      );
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
    return null;
  }

  List<_Src>? _mapEntries(Expression mapExpr, String which) {
    Expression m = mapExpr.unParenthesized;
    if (m is SimpleIdentifier) {
      final _VarSources srcs =
          _localSources(m, m.name) ?? _topLevelSources(m, m.name);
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

  /// 局部变量 [name] 的初值与赋值：按词法作用域找到使用点之前、包住它的那条声明
  /// （同一函数体里别处同名的变量不算），再加上声明所在块里对它的赋值（`late` 变量在
  /// `setUp` 闭包里赋值也算）。不是局部变量返回 null。
  _VarSources? _localSources(AstNode at, String name) {
    for (AstNode n = at; n.parent != null; n = n.parent!) {
      final AstNode parent = n.parent!;
      if (parent is Block) {
        VariableDeclaration? decl;
        for (final Statement st in parent.statements) {
          if (identical(st, n)) break;
          if (st is VariableDeclarationStatement) {
            for (final VariableDeclaration v in st.variables.variables) {
              if (v.name.lexeme == name) decl = v;
            }
          }
        }
        if (decl != null) {
          final _Writes w = _Writes(name, local: true);
          parent.accept(w);
          return _VarSources.of(<Expression>[?decl.initializer], w);
        }
      } else if (parent is ForStatement &&
          parent.forLoopParts is ForPartsWithDeclarations) {
        final ForPartsWithDeclarations parts =
            parent.forLoopParts as ForPartsWithDeclarations;
        for (final VariableDeclaration v in parts.variables.variables) {
          if (v.name.lexeme == name) {
            final _Writes w = _Writes(name, local: true);
            parent.accept(w);
            return _VarSources.of(<Expression>[?v.initializer], w);
          }
        }
      } else if (parent is CompilationUnit || parent is ClassBody) {
        return null;
      }
    }
    return null;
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
        call.constructorName.name?.name ??
            call.constructorName.type.name.lexeme,
      );
    }
    if (call is! MethodInvocation) return false;
    final String name = call.methodName.name;
    if (_readOnlyCallees.contains(name)) return true;
    final Expression? t = call.realTarget;
    final List<_Callable> decls = _index.callables(
      name,
      at: call,
      prefixUnits: t is SimpleIdentifier
          ? _nonEmpty(_prefixedUnits(t.name, call))
          : null,
    );
    if (decls.isEmpty) return false;
    for (final _Callable c in decls) {
      final String? param = _paramFor(c.params, al, use);
      if (param == null) return false;
      if (!seen.add((c.node, param))) continue;
      final _Writes w = _Writes(param);
      c.node.accept(w);
      if (w.opaque || w.aliased || w.elems.isNotEmpty || w.iters.isNotEmpty) {
        return false;
      }
      if (w.escapes.any((Expression u) => !_readOnlyUse(u, seen))) return false;
    }
    return true;
  }

  /// [use] 在 [args] 里对应 [params] 的哪个形参。
  static String? _paramFor(
    FormalParameterList? params,
    ArgumentList args,
    Expression use,
  ) {
    final List<FormalParameter> ps =
        params?.parameters.toList() ?? <FormalParameter>[];
    final AstNode? p = use.parent;
    if (p is NamedArgument) {
      final String n = p.name.lexeme;
      return ps.any((FormalParameter f) => f.isNamed && f.name?.lexeme == n)
          ? n
          : null;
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
    return i < positional.length ? positional[i].name?.lexeme : null;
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

  Expression? _closureIterable(SimpleIdentifier id, String name) {
    for (AstNode? n = id.parent; n != null; n = n.parent) {
      if (n is FunctionDeclaration || n is MethodDeclaration) return null;
      if (n is! FunctionExpression || n.parent is FunctionDeclaration) continue;
      final List<FormalParameter> params =
          n.parameters?.parameters ?? <FormalParameter>[];
      if (!params.any((FormalParameter p) => p.name?.lexeme == name)) continue;
      final AstNode? list = n.parent;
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
    return null;
  }

  ForEachPartsWithDeclaration? _enclosingLoopOver(
    SimpleIdentifier id,
    String name,
  ) {
    for (AstNode? n = id.parent; n != null; n = n.parent) {
      final ForLoopParts? parts = switch (n) {
        ForStatement() => n.forLoopParts,
        ForElement() => n.forLoopParts,
        _ => null,
      };
      if (parts is ForEachPartsWithDeclaration &&
          parts.loopVariable.name.lexeme == name) {
        return parts;
      }
    }
    return null;
  }

  _ParamSite? _enclosingParam(SimpleIdentifier id, String name) {
    for (AstNode? n = id.parent; n != null; n = n.parent) {
      final (String?, FormalParameterList?, String?, String?) fn = switch (n) {
        FunctionDeclaration() => (
          n.name.lexeme,
          n.functionExpression.parameters,
          null,
          null,
        ),
        MethodDeclaration() => (n.name.lexeme, n.parameters, null, null),
        ConstructorDeclaration() => (
          null,
          n.parameters,
          n.thisOrAncestorOfType<ClassDeclaration>()?.namePart.typeName.lexeme,
          n.name?.lexeme,
        ),
        _ => (null, null, null, null),
      };
      final FormalParameterList? params = fn.$2;
      if (params == null) continue;
      final bool has = params.parameters.any(
        (FormalParameter p) => p.name?.lexeme == name,
      );
      if (!has) continue;
      // 库外调得到：顶层函数 / 类成员，名字与所在类都不是私有的。
      final ClassDeclaration? cls = n.thisOrAncestorOfType<ClassDeclaration>();
      final bool exported =
          (n is! FunctionDeclaration || n.parent is CompilationUnit) &&
          !(fn.$1 ?? fn.$4 ?? '').startsWith('_') &&
          !(cls?.namePart.typeName.lexeme.startsWith('_') ?? false);
      if (fn.$1 != null) {
        return _ParamSite.function(fn.$1!, params, name)..exported = exported;
      }
      if (fn.$3 != null) {
        return _ParamSite.constructor(fn.$3!, fn.$4, params, name)
          ..exported = exported;
      }
      return null;
    }
    return null;
  }
}

class _ParamSite {
  _ParamSite.function(this.function, this.params, this.name)
    : className = null,
      ctorName = null;
  _ParamSite.constructor(this.className, this.ctorName, this.params, this.name)
    : function = null;

  final String? function;
  final String? className;
  final String? ctorName;
  final FormalParameterList params;
  final String name;

  /// 库外调得到（摘要只给这种形参出占位）。
  bool exported = false;

  List<ArgumentList> calls(_Index index) => function != null
      ? index.callsTo(function!)
      : index.constructorCalls(className!, ctorName);
}

/// 一个可调用声明：形参表与 return 表达式。
class _Callable {
  _Callable(this.params, this.returns, this.node);
  final FormalParameterList? params;
  final List<Expression> returns;

  /// 声明本身（函数 / 方法）。
  final AstNode node;
}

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

/// 全部被扫文件上的声明索引。
class _Index {
  _Index(this.units);

  final Map<String, _Writes> _memberWrites = <String, _Writes>{};
  final Map<String, CompilationUnit> units;

  final Map<String, List<ArgumentList>> _calls = <String, List<ArgumentList>>{};

  List<ArgumentList> callsTo(String name) => _calls.putIfAbsent(name, () {
    final List<ArgumentList> out = <ArgumentList>[];
    for (final CompilationUnit u in units.values) {
      out.addAll(_UnitIndex.of(u).callsTo(name, null));
    }
    return out;
  });

  List<ArgumentList> constructorCalls(String className, String? ctorName) {
    final List<ArgumentList> out = <ArgumentList>[];
    for (final CompilationUnit u in units.values) {
      out.addAll(_UnitIndex.of(u).callsTo(className, ctorName));
    }
    return out;
  }

  /// 名为 [name] 的函数 / 方法。[at] 所在文件里有的只取那里的（就近的声明遮住别处同名的；
  /// `_` 开头的私有名只在本文件找）。
  List<_Callable> callables(
    String name, {
    AstNode? at,
    List<CompilationUnit>? prefixUnits,
  }) {
    final CompilationUnit? own = at?.thisOrAncestorOfType<CompilationUnit>();
    if (prefixUnits == null && own != null) {
      final List<_Callable> local = _UnitIndex.of(own).callables(name);
      if (local.isNotEmpty || name.startsWith('_')) return local;
    }
    final List<_Callable> out = <_Callable>[];
    for (final CompilationUnit u in prefixUnits ?? units.values) {
      out.addAll(_UnitIndex.of(u).callables(name));
    }
    return out;
  }

  /// 顶层同名变量初值、零参函数 / getter 的 return。
  List<Expression> topLevelValues(CompilationUnit u, String name) {
    final List<Expression> out = <Expression>[];
    for (final CompilationUnitMember m in u.declarations) {
      if (m is TopLevelVariableDeclaration) {
        for (final VariableDeclaration v in m.variables.variables) {
          if (v.name.lexeme == name && v.initializer != null) {
            out.add(v.initializer!);
          }
        }
      } else if (m is FunctionDeclaration &&
          m.name.lexeme == name &&
          (m.functionExpression.parameters?.parameters.isEmpty ?? true)) {
        out.addAll(_returnsOf(m.functionExpression.body));
      }
    }
    return out;
  }

  /// 函数 [name] 以 tear-off 交给集合方法的调用（`roots.expand(_scan)`）。
  List<MethodInvocation> tearOffs(String name) => <MethodInvocation>[
    for (final CompilationUnit u in units.values)
      ...?_UnitIndex.of(u)._tearOffs[name],
  ];

  /// 本程序里名为 [name] 的类。
  ClassDeclaration? classNamed(String name) {
    for (final CompilationUnit u in units.values) {
      for (final CompilationUnitMember m in u.declarations) {
        if (m is ClassDeclaration && m.namePart.typeName.lexeme == name) {
          return m;
        }
      }
    }
    return null;
  }

  /// 类 [className] 的静态字段 / getter [name]。
  List<Expression> staticFields(String className, String name) {
    final List<Expression> out = <Expression>[];
    for (final CompilationUnit u in units.values) {
      for (final CompilationUnitMember m in u.declarations) {
        if (m is! ClassDeclaration || m.namePart.typeName.lexeme != className) {
          continue;
        }
        if (m.body is! BlockClassBody) continue;
        for (final ClassMember c in (m.body as BlockClassBody).members) {
          if (c is FieldDeclaration) {
            for (final VariableDeclaration v in c.fields.variables) {
              if (v.name.lexeme == name && v.initializer != null) {
                out.add(v.initializer!);
              }
            }
          } else if (c is MethodDeclaration &&
              c.name.lexeme == name &&
              c.isGetter) {
            out.addAll(_returnsOf(c.body));
          }
        }
      }
    }
    return out;
  }

  /// 类 [cls] 里字段 [name] 的初值与类内赋值（`x = …` / `this.x = …`）。
  _VarSources fieldValues(ClassDeclaration cls, String name) {
    final List<Expression> out = <Expression>[];
    if (cls.body is! BlockClassBody) return _VarSources.of(out, null);
    bool isField = false;
    for (final ClassMember c in (cls.body as BlockClassBody).members) {
      if (c is FieldDeclaration) {
        for (final VariableDeclaration v in c.fields.variables) {
          if (v.name.lexeme == name) {
            isField = true;
            if (v.initializer != null) out.add(v.initializer!);
          }
        }
      } else if (c is MethodDeclaration &&
          c.name.lexeme == name &&
          c.isGetter) {
        isField = true;
        out.addAll(_returnsOf(c.body));
      }
    }
    if (!isField) return _VarSources.of(out, null);
    final _Writes w = _Writes(name, fieldsToo: true);
    cls.accept(w);
    // 别处经实例写（`r.name = …` / `r.name.add(…)`）、交出去、取 tear-off 也算。
    w.absorb(
      _memberWrites.putIfAbsent(name, () {
        final _Writes m = _Writes(name, memberOnly: true);
        for (final CompilationUnit u in units.values) {
          u.accept(m);
        }
        return m;
      }),
    );
    return _VarSources.of(out, w);
  }
}

/// 一个编译单元里按名字归好的声明与调用：一遍遍历建成、按单元缓存（[of]）。
///
/// 为什么要它：追根时每遇到一个名字都要问「程序里叫这个名字的函数 / 方法有哪些」「谁调了它」
/// 「谁把它当 tear-off 交给集合方法」。逐名字把闭包里每个单元整棵语法树走一遍，全仓一次检查就
/// 是几百万次整树遍历（实测本守卫九成的时间都在这里）。单元按名字建一次索引，各次查询只取桶。
///
/// 桶里的顺序就是语法树前序遍历的顺序（与逐名字遍历时 `found.add` 的先后一致），查询结果与
/// 逐名字遍历逐项相同。
final class _UnitIndex {
  _UnitIndex._();

  /// [unit] 的索引（第一次用到时建，之后同一个单元对象复用）。
  static _UnitIndex of(CompilationUnit unit) =>
      _cache[unit] ??= (_UnitIndexBuilder()..visitCompilationUnit(unit)).out;
  static final Expando<_UnitIndex> _cache = Expando<_UnitIndex>();

  /// 名字 → 同名的函数声明 / 方法声明（含局部函数）。
  final Map<String, List<AstNode>> _declarations = <String, List<AstNode>>{};

  /// 名字 → 以它为方法名的调用，与以它为类型、不带命名构造的构造调用。
  final Map<String, List<ArgumentList>> _calls = <String, List<ArgumentList>>{};

  /// `类.名字(…)`（接收者是简单标识符）与 `类.名字` 命名构造的构造调用：类 → 名字 → 实参表。
  final Map<String, Map<String, List<ArgumentList>>> _namedCalls =
      <String, Map<String, List<ArgumentList>>>{};

  /// 名字 → 把它当唯一实参 tear-off 交给 `map` / `expand` / … 的调用。
  final Map<String, List<MethodInvocation>> _tearOffs =
      <String, List<MethodInvocation>>{};

  /// 名为 [name] 的函数 / 方法（[ctorName] 为 null）的调用，或类 [name] 的命名构造 [ctorName]
  /// 的调用（`C.x(…)` 在未解析的语法树里也可能是方法调用）。
  List<ArgumentList> callsTo(String name, String? ctorName) =>
      (ctorName == null ? _calls[name] : _namedCalls[name]?[ctorName]) ??
      const <ArgumentList>[];

  /// 名为 [name] 的可调用声明（每次新建 [_Callable]，与逐名字遍历时一样）。
  List<_Callable> callables(String name) => <_Callable>[
    for (final AstNode d in _declarations[name] ?? const <AstNode>[])
      switch (d) {
        FunctionDeclaration() => _Callable(
          d.functionExpression.parameters,
          _returnsOf(d.functionExpression.body),
          d,
        ),
        MethodDeclaration() => _Callable(d.parameters, _returnsOf(d.body), d),
        _ => throw StateError('unexpected declaration $d'),
      },
  ];
}

class _UnitIndexBuilder extends RecursiveAstVisitor<void> {
  final _UnitIndex out = _UnitIndex._();

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final String m = node.methodName.name;
    (out._calls[m] ??= <ArgumentList>[]).add(node.argumentList);
    final Expression? t = node.realTarget;
    if (t is SimpleIdentifier) {
      ((out._namedCalls[t.name] ??= <String, List<ArgumentList>>{})[m] ??=
              <ArgumentList>[])
          .add(node.argumentList);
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
        (out._tearOffs[a.name] ??= <MethodInvocation>[]).add(node);
      }
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    final String type = node.constructorName.type.name.lexeme;
    final String? ctor = node.constructorName.name?.name;
    if (ctor == null) {
      (out._calls[type] ??= <ArgumentList>[]).add(node.argumentList);
    } else {
      ((out._namedCalls[type] ??= <String, List<ArgumentList>>{})[ctor] ??=
              <ArgumentList>[])
          .add(node.argumentList);
    }
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    (out._declarations[node.name.lexeme] ??= <AstNode>[]).add(node);
    super.visitFunctionDeclaration(node);
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    (out._declarations[node.name.lexeme] ??= <AstNode>[]).add(node);
    super.visitMethodDeclaration(node);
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

/// 列目录的调用与 `ls-files` 列表字面量。
class _Sites extends RecursiveAstVisitor<void> {
  final List<MethodInvocation> lists = <MethodInvocation>[];
  final List<ListLiteral> lsFiles = <ListLiteral>[];

  @override
  void visitMethodInvocation(MethodInvocation node) {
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
    this.skip,
    this.local = false,
    this.memberOnly = false,
  }) : exact = null;

  _Writes.exact(Expression this.exact)
    : name = '',
      fieldsToo = false,
      qualifier = null,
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
    if ((fieldsToo || memberOnly) && _isVar(node)) _use(node);
    super.visitPropertyAccess(node);
  }

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    if ((qualifier != null || memberOnly) && _isVar(node)) _use(node);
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
          when qualifier == null && !memberOnly && x.name == name =>
        x,
      PropertyAccess(:final Expression? realTarget)
          when x.propertyName.name == name &&
              ((fieldsToo && realTarget is ThisExpression) ||
                  (memberOnly && realTarget is! ThisExpression)) =>
        x.propertyName,
      PrefixedIdentifier()
          when x.identifier.name == name &&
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

/// 函数体里调到的名字：方法 / 函数调用（不论接收者），以及作为实参的 tear-off。
class _CallNames extends RecursiveAstVisitor<void> {
  final List<(String, AstNode)> found = <(String, AstNode)>[];

  @override
  void visitMethodInvocation(MethodInvocation node) {
    found.add((node.methodName.name, node));
    super.visitMethodInvocation(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final AstNode? p = node.parent;
    if (p is ArgumentList || p is NamedArgument) found.add((node.name, node));
    super.visitSimpleIdentifier(node);
  }
}

/// 一个编译单元里的全部方法调用与构造调用（测试侧按摘要查 `package:` 产品代码）。
class _Invocations extends RecursiveAstVisitor<void> {
  final List<AstNode> found = <AstNode>[];

  @override
  void visitMethodInvocation(MethodInvocation node) {
    found.add(node);
    super.visitMethodInvocation(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    found.add(node);
    super.visitInstanceCreationExpression(node);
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
