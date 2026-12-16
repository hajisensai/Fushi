// tests-for-changes: fushi/test/**
// tests-for-changes: fushi/tool/**
// tests-for-changes: fushi/integration_test/**

/// 「拿正则从 Dart 源码原文里抠值」扫描（`regex_declaration_body_guard_test.dart` 的判据）。
///
/// 纯 Dart，不 import flutter_test，守卫与临时变异 / 盘点脚本共用同一份判据。
///
/// 判据认**用途**，不认 pattern 怎么写：一处 `<re>.firstMatch(s)` / `allMatches(s)` /
/// `matchAsPrefix(s)`（含级联 `re..firstMatch(s)` 与 tear-off `xs.map(re.firstMatch)`，
/// 后者的文本是 `xs` 的元素），或 `s.replaceAllMapped(<re>, …)` / `replaceFirstMapped` /
/// `splitMapJoin`（回调拿到捕获组，正则在实参、文本在 target），
/// - `<re>` 的 pattern 里有捕获组——pattern 按数据流追到定义：字面量、插值、相邻字符串、
///   `+` 拼接、变量 / 常量的初值、类的 static 成员（`_P.decl`）、函数返回值（带着本调用点
///   的实参走进去）、集合字面量的元素（for-in 逐个取、`xs.join(…)`、`m['k']`、`m.entries`
///   的 `.key` / `.value`、`m.forEach((k, v) …)`）、形参（追到调用点的实参）、正则对象的
///   `.pattern`、已知字符串上的 `replaceAll` / `replaceFirst`（照算一遍）都算。口径保守：
///   只有能证明不含组的片段（字符串字面量、`RegExp.escape(x)`、整数字面量、不含 `(` 的串
///   上的 `substring` / `trim` / 改大小写）按「不含组」算，其余追不到的片段（外部函数的
///   返回值、接收者或实参追不到的 SDK 变换、追不到调用方的形参）按「可能有组」算，与整个
///   `<re>` 追不到 pattern（外部导入的正则对象）同一口径；拿字符串当 Pattern 的没有组；
/// - 被匹配的文本 `s` 是 **Dart 源码**——同样按数据流追来源（变量初值、赋值（含
///   `this.x = …`）、往里写的调用（`buf.writeln(x)`、`xs.add(x)`）、形参到调用点、for-in 的
///   迭代对象与循环体里的过滤条件、模式解构（record for-in、`final (a, b) = …`、
///   `if (x case …)`、`switch` 分支）的被解构值、类字段经构造器（`this.x` 形参绑到构造调用点
///   的实参、初始化列表）、static 成员，函数体（进函数时形参绑定到本调用点的实参，不串到别的
///   调用点）；程序里（本文件与相对 import 进来的文件）声明的类 / mixin / extension 的实例
///   方法与 getter 同样当函数追进去：接收者是构造调用（或初值是构造调用的变量）时字段只绑
///   那一处构造的实参，extension 成员的 `this` 绑到接收者）：来源里有 `.dart` 路径字面量即
///   是；只有别的文件扩展名（`.css` / `.cpp` / `.rs` / `.pbxproj` …，正则里转义过的 `\.css`
///   不算路径）即不是；列目录再按扩展名过滤的（`dir.listSync().where((f) =>
///   f.path.endsWith('.patch'))`，中间只经过 `whereType` / `toList` 这类不换元素的方法；谓词
///   按逻辑取保证：`&&` 任一边、`||` 两边都要、否定不算）由过滤条件里的扩展名直接定：`.dart`
///   即是，别的扩展名即不是（不看名单）；看不出扩展名的，来源里读了文件、调了追不进去的函数（`package:` /
///   SDK 导入的函数，实参里的路径照记）、或是追不到调用方的入口形参 / 构造器字段，保守算
///   是；程序里解析不到声明的方法（SDK 的 `String` / `List` 方法）结果按内容随 target 走；
///   纯内存字符串（字面量、构造器包起来的字面量）不是。
///
/// 数据流跨文件：被扫文件用相对路径 import / export 进来的文件（`test/helpers/**`、
/// `test/pages/*_corpus.dart` 这类语料 helper）一并解析，它们的公开顶层函数 / getter /
/// 变量、类的 static 成员、带前缀的导入（`h.readX()`）与本文件的一样追进去：读 `.dart` 的
/// 语料 helper（`readVideoFushiSource()`）自然判成 Dart，拼 CSS / 生成文本的 helper 追进去
/// 看不到 `.dart` 路径自然不算。`package:` / `dart:` 导入追不进去，按上面「追不进去」处理。
///
/// 形参的来源按一条不变量取（fail-closed）：入口（顶层 / static / 实例方法、构造器、闭包、
/// 存函数值的变量 / 字段 / 形参）的形参，只有当入口的**全部引用**都逐个归类成「已解析的
/// 直接调用点」或「按闭包算」时，才取这些调用点的实参（没传取默认值）与闭包的接收者；只要
/// 有一处引用归不了类（交出去的 tear-off、getter / return 外泄、放进集合、复合赋值、流进
/// 函数体不在树里的形参、隐式 `super()`、重定向工厂……），该形参即「来源未知」
/// （[_Origin.unknown]），压过别的来源里的非 Dart 路径、按 Dart 算。
/// - 引用按 analyzer 元素身份在整棵树（守卫给 `test/`、`integration_test/`、`tool/`）里收
///   （`dart_resolved_tree.dart`）：遮蔽、带前缀 / `show` / `hide` 的导入、子类接收者
///   （`T().k(x)` 解析到父类的 `k`）、级联、`super.m(x)` 都由解析器定，不按名字猜；
/// - 函数值（tear-off、闭包、存函数值的变量 / 字段读出来）按去向归类：当场调用
///   （`g(x)`、`r.cb(x)`、`g.call(x)`）是直接调用点；作为实参流进树里的形参（`this.字段` 追
///   字段，`super.x` 追超类构造器形参），再按那个形参 / 字段的全部引用归类；流进树外（SDK /
///   `package:` / `lib/`）的形参，按类型判：方法声明上那个形参的函数类型的参数类型全是接收者
///   所属类的类型参数（`Iterable<E>.map`、`Stream<T>.listen`、`Map<K, V>.forEach`）时按闭包
///   `xs.map((x) => g(x))` 算、形参来自接收者，别的（`List<Fn>.add`、`Function.apply`、
///   `addListener`、`MockClient(handler)`、`testWidgets` 回调）由树外代码决定拿什么调，归不了
///   类；树外的 `recv[k] = g` 同样归不了类；变量初值、`=` 右侧追那个变量的全部引用；return /
///   getter 交出去的追函数的调用结果；放进集合字面量、async 返回等归不了类；
/// - 变量（及它的成员链 `c.sink`、`c.future`）的来源除初值与 `=` 赋值外，还有同作用域里往
///   它写的东西：对它带实参的调用都算潜在写入（不按方法名、也不按返回类型认：`add`、
///   `complete`、`sink.add`、`writeln`、`putIfAbsent`……），每个实参都算来源；唯一例外是
///   元素回调（形参类型正是接收者类型参数、返回的不是元素：`map` / `where` / `forEach` /
///   `listen` 是读），交给别的回调的闭包取它的返回值（`putIfAbsent(k, () => x)`）；成员
///   赋值 `c.value = x`、下标赋值 `m[k] = x` / `xs[i] = x` 的右侧同样算；
/// - 子类构造器的隐式 `super(…)` 把 `super.x` 形参转过来：来源取子类构造器那个形参的来源；
/// - 实例成员还可能经 `dynamic` 接收者按名字调到：同名、解析不到元素、实参形状对得上的成员
///   访问归不了类；
/// - 实例方法还经接口分派被调：运行时落到它的每个类（所在类与没再覆写它的子类型）的每个
///   超类型里的同名成员，引用一并归类（`final I i = S(); i.k(x)`）；那个成员声明在树外的
///   （覆写 SDK / `lib/` 接口的替身），实例可能被交给树外代码按接口调，归不了类；
/// - 入口所在库（或传递导入它的文件）是条件 import / export 的分支之一的：分析器选的分支与
///   VM 加载的可能不同，归不了类；
/// - 覆写方法一处引用都没有、又没覆写树外成员的，不取来源；
/// - 一处引用都没有的别的入口留下形参本身：没有别的来源时算 Dart。
///
/// 不带捕获组的整段匹配（`group(0)` / `stringMatch`）与存在性断言（`hasMatch`）不在判据内
/// （守卫文件头写明口径，BUG-5766 跟踪）。
///
/// 结果分两档：[RegexCapture.valueCapture] 为真的是「抠声明 / 实参的值」（锚点
/// `=` / `=>` / `{` / `label:` 后紧跟捕获组，见 [capturesValue]），守卫要求清零；其余捕获
/// 也是同一类（拿原文的正则结果断言，注释掉的诱饵照样命中），存量按文件冻结在账本里，
/// 只减不增。
library;

import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/syntactic_entity.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';

import 'ast_receiver.dart';
import 'dart_resolved_tree.dart';

/// 数据流的绑定：进函数 / 方法 / 构造器时，声明 → 本调用点的 [ArgumentList]；进
/// extension 成员时，extension 声明 → 接收者表达式（`this`）。
typedef _Bound = Map<AstNode, AstNode>;

/// pattern 取值里「追不到、可能含组」的片段标记（Unicode 私用区字符，正则原文里不会出现）。
const String _unknown = '\u{E000}';

/// pattern 可能有捕获组：已知文本里有组，或含追不到的片段（[_unknown]）。
bool _mayHaveGroup(String pattern) =>
    pattern.contains(_unknown) || hasCaptureGroup(pattern);

/// 入口（具名函数 / 方法 / 构造器、闭包）或函数值的全部引用逐个归类的结果
/// （[_Flow._sitesOf]）：直接调用点的实参表、按闭包算时形参的来源（接收者）、有没有归不了
/// 类的引用、有没有任何引用。
class _Sites {
  final List<ArgumentList> calls = <ArgumentList>[];
  final List<Expression> targets = <Expression>[];

  /// 把自己的 `super.x` 形参转给本构造器的子类构造器（隐式 `super(…)`）。
  final List<ConstructorDeclaration> forwards = <ConstructorDeclaration>[];
  bool unknown = false;
  bool referenced = false;
}

/// 一处「对 Dart 源码原文做正则捕获」。[proven]：至少一个调用点绑定下文本追到了 `.dart`
/// 路径（已证明是 Dart）；为假时只是来源判不了（经过来源未知的形参，或读文件的路径看不出
/// 扩展名），按 Dart 算（fail-closed）。[evidence]：判成这样的证据（已证明时是追到的 `.dart`
/// 路径，判不了时是判不了的原因）。
typedef RegexCapture = ({
  int line,
  List<String> patterns,
  bool valueCapture,
  bool proven,
  String evidence,
});

/// 源节点链的一跳：被引用的名字 [name] 在 [file]（树根相对路径）第 [line] 行声明（变量 /
/// 字段的名字、for-in 的循环变量、`=` 赋值的左侧、函数 / 方法名；形参时 [callFile] /
/// [callLine] 是取实参的那个调用点的 `(` 所在处，否则为空 / 0）。链从捕获那一行的用途节点
/// 出发，每一跳的名字在上一处的取值（用途节点 / 上一跳声明的值）里被引用，声明的值里再引用
/// 下一跳，最后一跳的值里就是证据的那段字面量。链里的 null 是判据追过去了、但这一步说不出
/// 可核对的声明（成员读取、闭包值、写进对象……），整条链即核对不了。
typedef RegexLink = ({
  String name,
  String file,
  int line,
  String callFile,
  int callLine,
});

/// 证据里的一段源码字面量：原文 [text]，出现在 [file]（树根相对路径）的第 [line] 行，
/// [chain] 是从捕获点到它的源节点链（[RegexLink]；空表即字面量就在用途节点里）。正则原文
/// 的 [line] 为 0：链的终点是那条 `RegExp(...)` 本身。
typedef RegexProofItem = ({
  String text,
  String file,
  int line,
  List<RegexLink?> chain,
});

/// 一个调用点绑定下「不算捕获」的结构化证据。[kind]：
/// - `noGroup`：正则不含捕获组，[items] 是候选正则原文；
/// - `nonDartLiteral`：文本判成非 Dart，[items] 是定下来的字面量（列目录按扩展名过滤的
///   `'.patch'`、追到的非 Dart 路径）及其位置；
/// - `memory`（纯内存字符串）、`noBinding`（没有调用点绑定）：说得出、但判据之外核验不了。
/// 判据只负责报；能不能拿来放行由账本检查（regex_ledger_monotonic.dart）用它自己的小检查
/// 逐条核验（[kind] 判据之外核验不了的、核验不过的，一律不算证据）。
typedef RegexProof = ({String kind, List<RegexProofItem> items});

/// 一处拿正则匹配文本、但判据**不算**捕获的用途（[line] 是同一处用途的行号，与
/// [RegexCapture.line] 同一口径）：[proofs] 是每个调用点绑定下不算的证据（[RegexProof]），
/// [evidence] 是给人看的摘要。判据变准让某处捕获不再计数时，账本检查按它逐处核验。
typedef RegexClearance = ({int line, String evidence, List<RegexProof> proofs});

/// [tree] 里路径 [path]（相对树根、`/` 分隔）的文件里对 Dart 源码原文做正则捕获的调用，
/// 源码顺序。数据流在整棵树上追（文件头），树按需解析（[ResolvedDartTree.settle]）。
///
/// [cleared] 不为 null 时，判据不算捕获的用途连同证据追加进去（[RegexClearance]）。
Future<List<RegexCapture>> dartSourceRegexCaptures(
  ResolvedDartTree tree,
  String path, {
  List<RegexClearance>? cleared,
}) async {
  // _uses 只认下方两组方法名。只做子串排除，不假设调用语法或正则的来源；
  // 被略过的文件仍留在 tree 中，参与反向引用与跨文件数据流。
  final String source = tree.text(path);
  if (!_matchCalls.any(source.contains) &&
      !_mappedMatchCalls.any(source.contains)) {
    return const <RegexCapture>[];
  }
  final CompilationUnit? parsed = tree.parsed(path);
  if (parsed == null) throw StateError('读不到 $path');
  // _uses 只读不变的语法树。后续每次补解析都重建 _Program 和 _Flow，
  // 与第一次取到的节点共享 tree.parsed(path)，不复用上一次的判定。
  final List<(AstNode, Expression, Expression)> uses = _uses(parsed);
  if (uses.isEmpty) return const <RegexCapture>[];
  // [ResolvedDartTree.settle] 可能把查询跑好几遍（缺文件时结果作废重跑）：证据按每一遍
  // 单独收，只取最后那一遍（完整的那一遍），不跨遍累加。
  final (List<RegexCapture>, List<RegexClearance>) done = await tree.settle(() {
    final List<RegexClearance> attempt = <RegexClearance>[];
    return (_captures(tree, path, uses, attempt), attempt);
  });
  cleared?.addAll(done.$2);
  return done.$1;
}

/// 合成语料：[files]（路径 → 原文，路径相对一个不落盘的树根，在当前包的 `test/` 下）组成
/// 一棵树，扫其中的 [path]。
Future<List<RegexCapture>> dartSourceRegexCapturesIn(
  Map<String, String> files,
  String path, {
  List<RegexClearance>? cleared,
}) => dartSourceRegexCaptures(
  ResolvedDartTree.open(
    root: '${Directory.current.path}/test/zz_synth_${pid}_${_synthCount++}',
    paths: const <String>[],
    overlays: files,
  ),
  path,
  cleared: cleared,
);

int _synthCount = 0;

/// 本守卫与扫描器自身（样例都在字符串里，不是调用）：全树扫描不扫它们。
const Set<String> regexScanSelf = <String>{
  'test/build/regex_declaration_body_guard_test.dart',
  'test/helpers/dart_source_regex_scan.dart',
};

/// 全树扫描：[root]（`fushi/`）下 `test/` 里每个文件（[regexScanSelf] 除外）的捕获，文件 →
/// 捕获。调用方可能在任何能相对 import test/helpers 的根里（集成测试、tool/ 脚本）：三个根
/// 组成一棵按需解析的树，入口的引用按元素身份在整棵树里找。
///
/// 这个函数连同下面的计数（[regexLedgerCounts]、[regexExemptableCounts]）与豁免判定
/// （[regexValueCaptureProblems]）都是判据：账本只减不增的检查
/// （`tool/test_flow/regex_ledger_monotonic.dart`）在同一棵树上拿基线版与 HEAD 版判据各调
/// 一次它们比计数与逐处捕获，改名或改签名时那边按基线是否带这几个函数分流。[cleared] 不为
/// null 时收判据不算捕获的用途与证据（文件 → [RegexClearance]，[regexClearedProofs]）。
Future<Map<String, List<RegexCapture>>> regexCapturesUnderTest(
  String root, {
  Map<String, List<RegexClearance>>? cleared,
}) async {
  final ResolvedDartTree tree = ResolvedDartTree.open(
    root: root,
    paths: ResolvedDartTree.dartFilesUnder(root, <String>[
      'test',
      'integration_test',
      'tool',
    ]),
  );
  final Map<String, List<RegexCapture>> found = <String, List<RegexCapture>>{};
  for (final String path in tree.paths) {
    if (!path.startsWith('test/') || regexScanSelf.contains(path)) continue;
    final List<RegexClearance> clear = <RegexClearance>[];
    final List<RegexCapture> hits = await dartSourceRegexCaptures(
      tree,
      path,
      cleared: cleared == null ? null : clear,
    );
    if (hits.isNotEmpty) found[path] = hits;
    if (clear.isNotEmpty) cleared?[path] = clear;
  }
  return found;
}

/// 逐处捕获的键：`文件:行` → 该行的捕获处数（值捕获与否都算）。
Map<String, int> regexCaptureKeys(Map<String, List<RegexCapture>> found) {
  final Map<String, int> out = <String, int>{};
  for (final MapEntry<String, List<RegexCapture>> f in found.entries) {
    for (final RegexCapture c in f.value) {
      final String key = '${f.key}:${c.line}';
      out[key] = (out[key] ?? 0) + 1;
    }
  }
  return out;
}

/// 判据不算捕获的用途的键：`文件:行` → 每处用途的证据（同一行多处按处列；每处是各调用点
/// 绑定的 [RegexProof] 的 JSON 形状：`{kind, items: [{text, file, line}]}`）。
Map<String, List<List<Map<String, Object>>>> regexClearedProofs(
  Map<String, List<RegexClearance>> cleared,
) {
  final Map<String, List<List<Map<String, Object>>>> out =
      <String, List<List<Map<String, Object>>>>{};
  for (final MapEntry<String, List<RegexClearance>> f in cleared.entries) {
    for (final RegexClearance c in f.value) {
      (out['${f.key}:${c.line}'] ??= <List<Map<String, Object>>>[]).add(
        <Map<String, Object>>[
          for (final RegexProof p in c.proofs)
            <String, Object>{
              'kind': p.kind,
              'items': <Map<String, Object>>[
                for (final RegexProofItem i in p.items)
                  <String, Object>{
                    'text': i.text,
                    'file': i.file,
                    'line': i.line,
                    'chain': <Object?>[
                      for (final RegexLink? l in i.chain)
                        l == null
                            ? null
                            : <String, Object>{
                                'name': l.name,
                                'file': l.file,
                                'line': l.line,
                                'callFile': l.callFile,
                                'callLine': l.callLine,
                              },
                    ],
                  },
              ],
            },
        ],
      );
    }
  }
  return out;
}

/// 账本的形状：文件 → 不是值捕获的处数。
Map<String, int> regexLedgerCounts(Map<String, List<RegexCapture>> found) =>
    <String, int>{
      for (final MapEntry<String, List<RegexCapture>> f in found.entries)
        if (f.value.any((RegexCapture c) => !c.valueCapture))
          f.key: f.value.where((RegexCapture c) => !c.valueCapture).length,
    };

/// 豁免表的形状：「文件 ⟂ 正则」→ 判不了来源（[RegexCapture.proven] 为假）的值捕获里，
/// 候选正则含它的处数。
Map<String, int> regexExemptableCounts(Map<String, List<RegexCapture>> found) {
  final Map<String, int> out = <String, int>{};
  for (final MapEntry<String, List<RegexCapture>> f in found.entries) {
    for (final RegexCapture c in f.value) {
      if (!c.valueCapture || c.proven) continue;
      for (final String p in c.patterns.toSet()) {
        final String key = '${f.key} ⟂ $p';
        out[key] = (out[key] ?? 0) + 1;
      }
    }
  }
  return out;
}

/// 不许有的值捕获：已证明是 Dart 的，或候选正则没有一个登记在 [exempt]（文件 → 正则）里的。
List<String> regexValueCaptureProblems(
  Map<String, List<RegexCapture>> found,
  Map<String, Set<String>> exempt,
) => <String>[
  for (final MapEntry<String, List<RegexCapture>> f in found.entries)
    for (final RegexCapture c in f.value)
      if (c.valueCapture &&
          (c.proven ||
              !c.patterns.any(
                (String p) => exempt[f.key]?.contains(p) ?? false,
              )))
        '${f.key}:${c.line} ${c.patterns.join(' | ')} —— 抠 Dart 源码里的值，'
            '改用 dart_decl_ast.dart（initializer / namedArgumentNodes / '
            'callsNamed / namedArgumentOf / body）',
];

List<RegexCapture> _captures(
  ResolvedDartTree tree,
  String path,
  List<(AstNode, Expression, Expression)> uses,
  List<RegexClearance>? cleared,
) {
  final _Program program = _Program(tree);
  final _Unit? main = program.load(path);
  if (main == null) throw StateError('读不到 $path');
  final _Flow flow = _Flow(program, main);
  final List<RegexCapture> out = <RegexCapture>[];
  for (final (AstNode at, Expression re, Expression subject) in uses) {
    if (identical(re, subject)) continue;
    // 正则与文本都可能是所在函数的形参：逐个调用点绑定实参分别判，不把 A 处的正则
    // 与 B 处的文本拼在一起。
    final Set<String> patterns = <String>{};
    final Set<String> evidence = <String>{};
    final Set<String> clearance = <String>{};
    final List<RegexProof> proofs = <RegexProof>[];
    bool hit = false;
    bool value = false;
    bool proven = false;
    for (final _Bound bound in flow.callSiteBindings(at)) {
      final List<String>? ps = flow.patternsOf(re, bound);
      if (ps != null && !ps.any(_mayHaveGroup)) {
        clearance.add('正则不含捕获组：${ps.join(' | ')}');
        final List<RegexLink?> chain = flow.patternChain(re, bound);
        proofs.add((
          kind: 'noGroup',
          items: <RegexProofItem>[
            for (final String p in ps)
              (text: p, file: path, line: 0, chain: chain),
          ],
        ));
        continue;
      }
      final (_Verdict? verdict, String why, RegexProof? proof) = flow
          .dartEvidence(subject, bound);
      if (verdict == null) {
        clearance.add(why);
        proofs.add(proof!);
        continue;
      }
      evidence.add(why);
      hit = true;
      proven = proven || verdict == _Verdict.proven;
      final List<String> known = <String>[
        for (final String p in ps ?? const <String>[])
          p.replaceAll(_unknown, ''),
      ];
      patterns.addAll(known);
      value = value || known.any(capturesValue);
    }
    final int line = main.cu.lineInfo.getLocation(at.offset).lineNumber;
    if (!hit) {
      cleared?.add((
        line: line,
        evidence: clearance.isEmpty
            ? '没有调用点绑定（入口没被调用）'
            : (clearance.toList()..sort()).join('；'),
        proofs: proofs.isEmpty
            ? const <RegexProof>[(kind: 'noBinding', items: <RegexProofItem>[])]
            : proofs,
      ));
      continue;
    }
    out.add((
      line: line,
      patterns: patterns.toList(),
      valueCapture: value,
      proven: proven,
      evidence: (evidence.toList()..sort()).join('；'),
    ));
  }
  return out;
}

/// [unit] 里拿正则匹配文本的用途：`(位置, 正则, 文本)`，源码顺序。
///
/// - `<re>.firstMatch(<text>)` 一类（含级联 `<re>..firstMatch(<text>)`）：正则是 target；
/// - `<text>.replaceAllMapped(<re>, …)` 一类：正则是第 1 个实参、文本是 target；
/// - tear-off `<xs>.map(<re>.firstMatch)`：正则是 tear-off 的接收者，文本是外层调用的
///   target（逐个元素匹配）。`replaceAllMapped` 一类的 tear-off 拿不到正则（正则在之后
///   那次调用的实参里），不在此列。
List<(AstNode, Expression, Expression)> _uses(CompilationUnit unit) {
  final List<(AstNode, Expression, Expression)> out =
      <(AstNode, Expression, Expression)>[];
  for (final AstNode n in _all<AstNode>(unit)) {
    switch (n) {
      case MethodInvocation(:final Expression realTarget?)
          when n.argumentList.arguments.isNotEmpty:
        final Expression first =
            n.argumentList.arguments.first.argumentExpression;
        if (_matchCalls.contains(n.methodName.name)) {
          out.add((n, realTarget, first));
        } else if (_mappedMatchCalls.contains(n.methodName.name)) {
          out.add((n, first, realTarget));
        }
      case PrefixedIdentifier() when _matchCalls.contains(n.identifier.name):
        final Expression? subject = _tearOffSubject(n);
        if (subject != null) out.add((n, n.prefix, subject));
      case PropertyAccess(:final Expression realTarget)
          when _matchCalls.contains(n.propertyName.name):
        final Expression? subject = _tearOffSubject(n);
        if (subject != null) out.add((n, realTarget, subject));
    }
  }
  return out;
}

/// tear-off [e] 作为实参传给 `<xs>.<call>(…)` 时，被逐个匹配的 `<xs>`。
Expression? _tearOffSubject(Expression e) {
  final AstNode? args = e.parent;
  final AstNode? call = args?.parent;
  return args is ArgumentList && call is MethodInvocation
      ? call.realTarget
      : null;
}

/// `<re>.<call>(<text>)`：正则在 target，文本是第 1 个实参。
const Set<String> _matchCalls = <String>{
  'firstMatch',
  'allMatches',
  'matchAsPrefix',
};

/// `<text>.<call>(<re>, (m) => …)`：回调拿到每个匹配（含捕获组），正则是第 1 个实参、
/// 文本是 target。
const Set<String> _mappedMatchCalls = <String>{
  'replaceAllMapped',
  'replaceFirstMapped',
  'splitMapJoin',
};

class _All<T extends AstNode> extends GeneralizingAstVisitor<void> {
  final List<T> found = <T>[];

  @override
  void visitNode(AstNode node) {
    if (node is T) found.add(node);
    super.visitNode(node);
  }
}

/// [scope] 子树里（含它自己）类型为 [T] 的节点，源码顺序；只读。
///
/// 按 (节点, 类型) 记住结果：语法树建好后不再变，数据流在同一个作用域上会反复问同一种
/// 节点（每个名字的定义、每处写入都从作用域重新收一遍），不记的话全树扫描大半时间花在
/// 重复遍历同一棵子树上。记在节点上（[Expando]），语法树被回收时一起回收。
List<T> _all<T extends AstNode>(AstNode scope) {
  final Map<Type, List<AstNode>> byType = _allMemo[scope] ??=
      <Type, List<AstNode>>{};
  return (byType[T] ??= () {
        final _All<T> v = _All<T>();
        scope.accept(v);
        return List<T>.unmodifiable(v.found);
      }())
      as List<T>;
}

final Expando<Map<Type, List<AstNode>>> _allMemo =
    Expando<Map<Type, List<AstNode>>>('_all');

/// `.dart` 路径（正则原文里转义过的 `\.dart` 不算）。
final RegExp _dartPath = RegExp(r'(?<!\\)\.dart\b');
final RegExp _otherPath = RegExp(
  r'(?<!\\)\.(?:css|s[ac]ss|js|mjs|cjs|ts|html?|h|hpp|hh|cc|cpp|cxx|c|mm|m|rs|kt|kts|'
  r'java|swift|pbxproj|xcconfig|plist|lock|podspec|gradle|yaml|yml|json|md|txt|'
  r'cmake|xml|toml|gitmodules|ps1|sh|py|arb|ini|entitlements|props|vcxproj|svg|'
  r'rc|def|manifest|iss|nsi|desktop|proto|sql|glsl|frag|vert|wgsl|metal|cs|go|'
  r'rb|bat|cmd|csv|tsv|log)\b|Podfile|CMakeLists|Makefile|Dockerfile|'
  r'\.gitattributes|\.gitignore',
);

/// 读文件内容的调用：来源里出现它们，说明文本出自磁盘。列目录（`listSync`）只给出路径，
/// 不是内容——列出来的文件再 `readAsStringSync()` 时由这里收，路径追到列目录与扩展名过滤。
const Set<String> _reads = <String>{
  'readAsStringSync',
  'readAsString',
  'readAsLinesSync',
  'readAsLines',
  'readAsBytesSync',
  'readAsBytes',
};

/// 文本按 Dart 源码算的理由（[_Flow.dartEvidence]）。
enum _Verdict { proven, undetermined }

/// [_Flow.dartEvidence] 的追踪状态。
class _Origin {
  final Set<String> paths = <String>{};
  final Set<(AstNode, int, bool)> seen = <(AstNode, int, bool)>{};

  /// 文本出自读文件、追不进去的函数，或追不到调用方的形参（看不出扩展名时保守算 Dart）。
  bool opaque = false;

  /// 文本（或被读文件的路径）经过了来源判不了的形参（[_Flow._unknownParams]）：不管别的
  /// 来源里有没有非 Dart 路径，都按 Dart 算（fail-closed）。
  bool unknown = false;

  /// 列目录再按扩展名过滤（`dir.listSync().where((f) => f.path.endsWith('.patch'))`）保证
  /// 了的扩展名，小写、带点（[_listedExts]）。`.dart` 即已证明是 Dart；别的扩展名即非 Dart，
  /// 不靠 [_otherPath] 的名单。
  final Set<String> filterExts = <String>{};

  /// 定下 [filterExts] 的过滤字面量（`'.patch'`）→ 位置（文件, 行）。
  final Map<String, (String, int)> filterLiterals = <String, (String, int)>{};

  /// [paths] 里各字面量首次出现的位置（文件, 行）。
  final Map<String, (String, int)> pathAt = <String, (String, int)>{};

  /// 正在追的源节点链（[RegexLink]；null 是说不出可核对声明的一步）。
  final List<RegexLink?> trail = <RegexLink?>[];

  /// 字面量（[paths] / [filterLiterals] 的键）首次被收到时的 [trail]。
  final Map<String, List<RegexLink?>> chainOf = <String, List<RegexLink?>>{};
}

/// 谓词 [e] 为真时保证的扩展名 → 定下它的字面量；保证不了（否定、比较、别的调用）为 null。
/// `a && b` 取任一边的保证，`a || b` 要两边都有保证、取并集，`x.endsWith('lit')` 取字面量的
/// 扩展名。
Map<String, SimpleStringLiteral>? _filterExts(Expression e) {
  final Expression x = e.unParenthesized;
  if (x is BinaryExpression) {
    final Map<String, SimpleStringLiteral>? l = _filterExts(x.leftOperand);
    final Map<String, SimpleStringLiteral>? r = _filterExts(x.rightOperand);
    return switch (x.operator.lexeme) {
      '&&' => l ?? r,
      '||' =>
        l != null && r != null
            ? <String, SimpleStringLiteral>{...l, ...r}
            : null,
      _ => null,
    };
  }
  final Expression? arg =
      x is MethodInvocation &&
          x.methodName.name == 'endsWith' &&
          x.argumentList.arguments.length == 1
      ? x.argumentList.arguments.single.argumentExpression
      : null;
  if (arg case final SimpleStringLiteral lit) {
    final int dot = lit.value.lastIndexOf('.');
    final String ext = dot < 0 ? '' : lit.value.substring(dot).toLowerCase();
    return RegExp(r'^\.\w+$').hasMatch(ext)
        ? <String, SimpleStringLiteral>{ext: lit}
        : null;
  }
  return null;
}

/// 只保留 / 重排元素、不换元素的 Iterable 方法：列目录的结果经过它们仍是列出来的文件。
const Set<String> _elementPreserving = <String>{
  'where',
  'whereType',
  'toList',
  'toSet',
  'skip',
  'take',
  'skipWhile',
  'takeWhile',
  'cast',
};

/// [m] 是「列目录（`listSync` / `list`），经只保留元素的方法，再
/// `where((f) => f.path.endsWith('.ext'))`」时，谓词保证的扩展名；别的为 null。谓词里的
/// `endsWith` 要落在闭包形参（列出来的那个文件）上，扩展名按 [_filterExts] 的谓词逻辑取。
Map<String, SimpleStringLiteral>? _listedExts(MethodInvocation m) {
  if (m.methodName.name != 'where' || m.argumentList.arguments.length != 1) {
    return null;
  }
  final Expression arg = m.argumentList.arguments.single.argumentExpression;
  if (arg is! FunctionExpression) return null;
  final List<FormalParameter> ps =
      arg.parameters?.parameters ?? const <FormalParameter>[];
  final String? element = ps.length == 1 ? ps.single.name?.lexeme : null;
  final Expression? predicate = switch (arg.body) {
    ExpressionFunctionBody(:final Expression expression) => expression,
    BlockFunctionBody(
      block: Block(
        statements: [ReturnStatement(:final Expression? expression)],
      ),
    ) =>
      expression,
    _ => null,
  };
  if (element == null || predicate == null) return null;
  for (final MethodInvocation e in _all<MethodInvocation>(predicate)) {
    if (e.methodName.name == 'endsWith' &&
        _Flow._rootName(e.realTarget) != element) {
      return null;
    }
  }
  Expression? t = m.realTarget;
  while (t != null) {
    t = t.unParenthesized;
    if (t is! MethodInvocation) return null;
    final String name = t.methodName.name;
    if (name == 'listSync' || name == 'list') break;
    if (!_elementPreserving.contains(name)) return null;
    t = t.realTarget;
  }
  return t == null ? null : _filterExts(predicate);
}

/// 一份参与数据流的文件：被扫文件本身，或它相对 import / export 进来的文件。
class _Unit {
  _Unit(this.program, this.path, this.cu);

  final _Program program;
  final String path;
  final CompilationUnit cu;

  /// `part` 文件所属的库（作用域取库的 import）；库文件自己为 null。
  _Unit? partOf;

  /// 作用域所在的库文件：`part` 文件取 [partOf]，其余是自己。
  _Unit get scope => partOf ?? this;

  /// 本库的 `part` 文件。
  late final List<_Unit> parts = <_Unit>[
    for (final Directive d in cu.directives)
      if (d is PartDirective)
        if (_load(d) case final _Unit u) u..partOf ??= this,
  ];
  late final List<FunctionDeclaration> functions = _all<FunctionDeclaration>(
    cu,
  );
  late final List<MethodDeclaration> methods = _all<MethodDeclaration>(cu);
  late final List<MethodInvocation> calls = _all<MethodInvocation>(cu);
  late final List<SimpleIdentifier> identifiers = _all<SimpleIdentifier>(cu);
  late final List<InstanceCreationExpression> creations =
      _all<InstanceCreationExpression>(cu);

  /// 不带前缀的相对 import 的文件。
  late final List<_Unit> imports = <_Unit>[
    for (final Directive d in cu.directives)
      if (d is ImportDirective && d.prefix == null) ?_load(d),
  ];

  /// 带前缀的相对 import：前缀 → 文件。
  late final Map<String, _Unit> prefixed = <String, _Unit>{
    for (final Directive d in cu.directives)
      if (d is ImportDirective && d.prefix != null)
        if (_load(d) case final _Unit u) d.prefix!.name: u,
  };

  /// 本文件对导入方可见的文件：自己与 export 出去的（传递）。
  late final List<_Unit> exported = <_Unit>[
    this,
    for (final Directive d in cu.directives)
      if (d is ExportDirective)
        if (_load(d) case final _Unit u) ...u.exported,
  ];

  /// 本文件里不带前缀能看到的其它文件（import 进来的及其 export）。
  late final List<_Unit> visible = <_Unit>{
    for (final _Unit u in imports) ...u.exported,
  }.toList();

  _Unit? _load(UriBasedDirective d) {
    final String? uri = d.uri.stringValue;
    if (uri == null || uri.contains(':')) return null;
    return program.load(_resolvePath(path, uri));
  }

  /// 顶层声明：函数 / getter、变量、类。[public] 时只取不带 `_` 的。
  Iterable<AstNode> topLevel(String name, {required bool public}) sync* {
    if (public && name.startsWith('_')) return;
    for (final CompilationUnitMember d in cu.declarations) {
      if (d is FunctionDeclaration && d.name.lexeme == name) yield d;
      if (d is TopLevelVariableDeclaration) {
        for (final VariableDeclaration v in d.variables.variables) {
          if (v.name.lexeme == name) yield v;
        }
      }
      if (d is ClassDeclaration && d.namePart.typeName.lexeme == name) yield d;
    }
  }
}

/// [from] 所在目录下的相对路径 [rel]（`/` 分隔，消掉 `.` / `..`）。
String _resolvePath(String from, String rel) {
  final List<String> out = from.replaceAll(r'\', '/').split('/')..removeLast();
  for (final String s in rel.split('/')) {
    if (s == '.' || s.isEmpty) continue;
    if (s == '..' && out.isNotEmpty && out.last != '..') {
      out.removeLast();
    } else {
      out.add(s);
    }
  }
  return out.join('/');
}

/// 参与数据流的文件，按路径缓存。数据流走按原文解析（不解析元素）的语法树，原文取自
/// [tree]（树外的相对 import 按磁盘读）；入口的引用归类在 [tree] 的解析树上做，结果按源码
/// 范围映射回来（[_Flow._sitesOf]）。
class _Program {
  _Program(this.tree);

  final ResolvedDartTree tree;
  final Map<String, _Unit?> _byPath = <String, _Unit?>{};
  final Map<CompilationUnit, _Unit> _byUnit = <CompilationUnit, _Unit>{};

  _Unit? load(String path) {
    if (_byPath.containsKey(path)) return _byPath[path];
    _byPath[path] = null;
    final CompilationUnit? cu = tree.parsed(path);
    if (cu == null) return null;
    final _Unit u = _Unit(this, path, cu);
    _byPath[path] = u;
    _byUnit[cu] = u;
    // `part` 文件：载入它所属的库，库的 [_Unit.parts] 给它挂上 [_Unit.partOf]。
    for (final Directive d in cu.directives) {
      if (d is PartOfDirective) {
        final String? uri = d.uri?.stringValue;
        if (uri != null) load(_resolvePath(path, uri))?.parts;
      }
    }
    return u;
  }

  /// [n] 所在的文件。
  _Unit unitOf(AstNode n) => _byUnit[n.root]!;
}

/// 数据流：按名字解析标识符的定义（本文件，再到 import 进来的文件），进函数时把形参
/// 绑到本调用点的实参。
class _Flow {
  _Flow(this.program, this.main);

  final _Program program;
  final _Unit main;

  /// [name] 在 [at] 处的定义来源，按词法作用域从里往外找最近的声明：块里排在前面的
  /// 局部变量、`for` 的循环变量（for-in 取迭代对象与循环体里 `if` 条件中的
  /// `endsWith(...)` 扩展名过滤）、形参、字段、顶层变量，本文件没有的再找 import 进来的
  /// 公开顶层变量；取它的初值，再加上该作用域里对它的 `=` 赋值右侧与往它里面写的东西
  /// （[_writesInto]）。形参追到调用点实参（[bound] 里的函数是从某个调用点走进来的，形参只取
  /// 那个调用点的实参，不串到别的调用点）。
  List<AstNode> _definitions(
    String name,
    AstNode at, [
    _Bound bound = const <AstNode, AstNode>{},
  ]) {
    AstNode child = at;
    for (AstNode? p = at.parent; p != null; child = p, p = p.parent) {
      final List<AstNode>? found = _declaredIn(p, child, name, bound);
      if (found == null) continue;
      return <AstNode>[
        ...found,
        for (final AssignmentExpression a in _all<AssignmentExpression>(p))
          if (a.operator.lexeme == '=' && _assigns(a.leftHandSide, name))
            a.rightHandSide,
        ..._writesInto(p, name),
      ];
    }
    return <AstNode>[
      for (final _Unit u in program.unitOf(at).visible)
        for (final AstNode d in u.topLevel(name, public: true))
          if (d is VariableDeclaration) ?d.initializer,
    ];
  }

  /// 作用域 [scope] 里往名为 [name] 的对象（或它的成员链 `name.sink`）写的东西，不按方法名
  /// 也不按返回类型认：对它带实参的调用都算潜在写入（[_written]）；成员赋值
  /// `name.value = x`、下标赋值 `name[k] = x` 的右侧。
  List<AstNode> _writesInto(AstNode scope, String name) => <AstNode>[
    for (final MethodInvocation m in _all<MethodInvocation>(scope))
      if (_rootName(m.realTarget) == name) ..._written(m),
    for (final AssignmentExpression a in _all<AssignmentExpression>(scope))
      if (switch (a.leftHandSide) {
        PrefixedIdentifier(:final SimpleIdentifier prefix) =>
          prefix.name == name,
        PropertyAccess(:final Expression? realTarget) =>
          _rootName(realTarget) == name,
        IndexExpression(:final Expression realTarget) =>
          _rootName(realTarget) == name,
        _ => false,
      })
        a.rightHandSide,
  ];

  /// 成员链 `a.b.c` 最左边的标识符名。
  static String? _rootName(Expression? e) => switch (e) {
    SimpleIdentifier(:final String name) => name,
    PrefixedIdentifier(:final SimpleIdentifier prefix) => prefix.name,
    PropertyAccess(:final Expression? realTarget) => _rootName(realTarget),
    IndexExpression(:final Expression realTarget) => _rootName(realTarget),
    _ => null,
  };

  /// 对象上的调用 [m] 可能写进对象的东西：每个实参都算，回调例外——吃接收者元素、又不产出
  /// 元素的回调（`map` / `where` / `forEach` / `listen` / `then` 的，[_fedByReceiver]）是读，
  /// 不算；别的回调（`putIfAbsent` 的 `ifAbsent`、`update` 的 `update`、`addListener`）的
  /// 返回值可能被存进对象，闭包取它的返回值，别的函数值取它本身。
  List<AstNode> _written(MethodInvocation m) {
    final MethodInvocation? call = _resolved<MethodInvocation>(m);
    final List<Argument> args = m.argumentList.arguments;
    final List<Argument>? resolved = call?.argumentList.arguments;
    final List<AstNode> out = <AstNode>[];
    for (int i = 0; i < args.length; i++) {
      final Expression e = args[i].argumentExpression;
      final Argument? r = resolved != null && i < resolved.length
          ? resolved[i]
          : null;
      final FormalParameterElement? param = switch (r) {
        NamedArgument() => r.correspondingParameter,
        null => null,
        _ => r.argumentExpression.correspondingParameter,
      };
      final bool callback =
          e is FunctionExpression ||
          r?.argumentExpression.staticType is FunctionType;
      if (!callback) {
        out.add(e);
      } else if (call != null &&
          param != null &&
          _fedByReceiver(call, param) &&
          !_returnsElement(call, param)) {
        continue;
      } else {
        out.addAll(e is FunctionExpression ? _returnsOf(e) : <AstNode>[e]);
      }
    }
    return out;
  }

  /// `name = …` 或 `this.name = …` 的左侧。
  static bool _assigns(Expression lhs, String name) =>
      lhs is SimpleIdentifier && lhs.name == name ||
      lhs is PropertyAccess &&
          receiverOf(lhs) is ThisExpression &&
          lhs.propertyName.name == name;

  /// 模式 [pattern] 里声明了变量 [name]（`final (String p, String src)`、`case Foo(:final x)`）。
  static bool _declaresIn(AstNode? pattern, String name) =>
      pattern != null &&
      _all<DeclaredVariablePattern>(
        pattern,
      ).any((DeclaredVariablePattern v) => v.name.lexeme == name);

  /// 类 [cls] 的字段 [name] 经构造器得到的来源：初始化列表里的 `name = …`；`this.name`
  /// 形参绑到构造调用点的实参（调用点没传取默认值）。一个调用点都没有的（调用方在追不到
  /// 的文件）留下形参本身，按「来源未知」算。构造器体 / 方法里的 `this.name = …` 由
  /// [_definitions] 的赋值扫描收。[bound] 里绑了某个构造器（实例成员是从一处构造调用
  /// 的接收者走进来的）时只取那一处构造：别的构造器不参与，`this.name` 形参只取那一处
  /// 的实参。
  List<AstNode> _constructorSources(AstNode cls, String name, _Bound bound) {
    final List<ConstructorDeclaration> ctors = _all<ConstructorDeclaration>(
      cls,
    );
    final ConstructorDeclaration? only = ctors
        .where((ConstructorDeclaration c) => bound[c] is ArgumentList)
        .firstOrNull;
    final List<AstNode> out = <AstNode>[];
    for (final ConstructorDeclaration c in ctors) {
      if (only != null && !identical(c, only)) continue;
      for (final ConstructorInitializer i in c.initializers) {
        if (i is ConstructorFieldInitializer && i.fieldName.name == name) {
          out.add(i.expression);
        }
      }
      final NodeList<FormalParameter> ps = c.parameters.parameters;
      for (int i = 0; i < ps.length; i++) {
        final FormalParameter fp = ps[i];
        if (fp is! FieldFormalParameter || fp.name.lexeme != name) continue;
        if (bound[c] case final ArgumentList site) {
          out.add(_argumentAt(site, i, fp) ?? fp.defaultClause?.value ?? fp);
        } else {
          out.addAll(_paramSources(c, i, fp));
        }
      }
    }
    return out;
  }

  /// [scope] 这一层声明了 [name] 时返回它的定义来源（没有初值的为空表），没声明返回
  /// null。[child] 是 [scope] 里包着引用点的那个直接子节点。
  List<AstNode>? _declaredIn(
    AstNode scope,
    AstNode child,
    String name,
    _Bound bound,
  ) {
    List<AstNode>? found;
    void variable(VariableDeclaration v) {
      if (v.name.lexeme != name) return;
      found = <AstNode>[?v.initializer];
    }

    void loop(ForLoopParts parts, AstNode body) {
      if (parts is ForPartsWithDeclarations) {
        parts.variables.variables.forEach(variable);
      }
      if (parts is ForPartsWithPattern &&
          _declaresIn(parts.variables.pattern, name)) {
        found = <AstNode>[parts.variables.expression];
      }
      if (parts is ForEachPartsWithDeclaration &&
              parts.loopVariable.name.lexeme == name ||
          parts is ForEachPartsWithPattern &&
              _declaresIn(parts.pattern, name)) {
        found = <AstNode>[
          (parts as ForEachParts).iterable,
          for (final AstNode c in <AstNode>[
            for (final IfStatement s in _all<IfStatement>(body)) s.expression,
            for (final IfElement e in _all<IfElement>(body)) e.expression,
          ])
            for (final MethodInvocation m in _all<MethodInvocation>(c))
              if (m.methodName.name == 'endsWith') m,
        ];
      }
    }

    FormalParameterList? params;
    switch (scope) {
      case Block():
        for (final Statement s in scope.statements) {
          if (identical(s, child)) break;
          if (s is VariableDeclarationStatement) {
            s.variables.variables.forEach(variable);
          }
          if (s is PatternVariableDeclarationStatement &&
              _declaresIn(s.declaration.pattern, name)) {
            found = <AstNode>[s.declaration.expression];
          }
        }
      // `if (x case P)` / `switch (x) { case P: … }` 里模式声明的变量来自被匹配的那个
      // 表达式（只在 then 分支与 `when` 里可见）。
      case IfStatement(:final CaseClause caseClause)
          when (identical(child, scope.thenStatement) ||
                  identical(child, caseClause)) &&
              _declaresIn(caseClause.guardedPattern.pattern, name):
        found = <AstNode>[scope.expression];
      case IfElement(:final CaseClause caseClause)
          when (identical(child, scope.thenElement) ||
                  identical(child, caseClause)) &&
              _declaresIn(caseClause.guardedPattern.pattern, name):
        found = <AstNode>[scope.expression];
      case SwitchPatternCase(:final SwitchStatement parent)
          when _declaresIn(scope.guardedPattern.pattern, name):
        found = <AstNode>[parent.expression];
      case SwitchExpressionCase(:final SwitchExpression parent)
          when _declaresIn(scope.guardedPattern.pattern, name):
        found = <AstNode>[parent.expression];
      case ForStatement():
        loop(scope.forLoopParts, scope.body);
      case ForElement():
        loop(scope.forLoopParts, scope.body);
      case FunctionExpression():
        params = scope.parameters;
      case MethodDeclaration():
        params = scope.parameters;
      case ConstructorDeclaration():
        params = scope.parameters;
      case ClassDeclaration() ||
          MixinDeclaration() ||
          EnumDeclaration() ||
          ExtensionDeclaration():
        for (final FieldDeclaration f in _all<FieldDeclaration>(scope)) {
          for (final VariableDeclaration v in f.fields.variables) {
            if (v.name.lexeme != name) continue;
            found = <AstNode>[
              ?v.initializer,
              ..._constructorSources(scope, name, bound),
            ];
          }
        }
      case CompilationUnit():
        for (final CompilationUnitMember d in scope.declarations) {
          if (d is TopLevelVariableDeclaration) {
            d.variables.variables.forEach(variable);
          }
        }
    }
    for (int i = 0; i < (params?.parameters.length ?? 0); i++) {
      final FormalParameter fp = params!.parameters[i];
      if (fp.name?.lexeme != name) continue;
      final AstNode fn = _functionOf(scope);
      if (identical(bound[fn], fn)) {
        // 当值追的闭包（[_source]）：形参只取默认值。
        found = <AstNode>[?fp.defaultClause?.value];
        continue;
      }
      final ArgumentList? call = switch (bound[fn]) {
        final ArgumentList a => a,
        _ => null,
      };
      final Expression? given = call == null ? null : _argumentAt(call, i, fp);
      found = <AstNode>[
        // 不是从某个调用点走进来的：按入口的全部引用取（[_paramSources]）。
        if (call == null) ..._paramSources(fn, i, fp),
        ?given,
        // 调用点没传时取默认值。
        if (call != null && given == null) ?fp.defaultClause?.value,
      ];
    }
    return found;
  }

  /// [node] 所在具名函数 / 方法 / 构造器的每个直接调用点（[_sitesOf]）各给一份形参绑定；
  /// 还有按闭包算的、归不了类的引用，或一处引用都没有时，再给一份空绑定（形参走
  /// [_paramSources]）。不在具名函数里只给一份空绑定。
  List<_Bound> callSiteBindings(AstNode node) {
    for (AstNode? p = node.parent; p != null; p = p.parent) {
      if (p is FunctionExpression && p.parent is! FunctionDeclaration) break;
      if (p is! FunctionDeclaration &&
          p is! MethodDeclaration &&
          p is! ConstructorDeclaration) {
        continue;
      }
      final _Sites s = _sitesOf(p);
      final List<_Bound> out = <_Bound>[
        for (final ArgumentList a in s.calls) <AstNode, AstNode>{p: a},
        if (s.targets.isNotEmpty ||
            s.forwards.isNotEmpty ||
            s.unknown ||
            !s.referenced)
          const <AstNode, AstNode>{},
      ];
      return out.isEmpty ? <_Bound>[const {}] : out;
    }
    return <_Bound>[const {}];
  }

  /// [fn] 的第 [i] 个形参 [fp] 不经某个调用点走进来时的来源（文件头的不变量）：[fn] 的全部
  /// 引用逐个归类（[_sitesOf]），直接调用点取实参（没传取默认值），按闭包算的取接收者；有
  /// 一处归不了类，形参即按来源未知（[_unknownParams]）。一处引用都没有的：覆写方法（经接口
  /// 分派进来，那部分引用看不到）不取来源；别的留下形参本身（调用方不在树里）。
  List<AstNode> _paramSources(AstNode fn, int i, FormalParameter fp) {
    final _Sites s = _sitesOf(fn);
    final Expression? fallback = fp.defaultClause?.value;
    return <AstNode>[
      for (final ArgumentList a in s.calls)
        ?(_argumentAt(a, i, fp) ?? fallback),
      ...s.targets,
      for (final ConstructorDeclaration d in s.forwards)
        ..._forwardedSources(d, fn, i, fp),
      if (s.unknown) _unknownParams[fp] = fp,
      if (!s.referenced && !_isOverride(fn)) fp,
    ];
  }

  /// 子类构造器 [d] 经隐式 `super(…)` 把自己的 `super.x` 形参转给 [fn] 的第 [i] 个形参
  /// [fp]：来源是 [d] 那个形参的来源；[d] 没转这个形参的，取默认值。
  List<AstNode> _forwardedSources(
    ConstructorDeclaration d,
    AstNode fn,
    int i,
    FormalParameter fp,
  ) {
    final List<FormalParameter> own = switch (fn) {
      ConstructorDeclaration(:final FormalParameterList parameters) =>
        parameters.parameters,
      _ => const <FormalParameter>[],
    };
    final int k = own.take(i).where((FormalParameter p) => !p.isNamed).length;
    final List<FormalParameter> ps = d.parameters.parameters;
    int positional = 0;
    for (int j = 0; j < ps.length; j++) {
      final FormalParameter p = ps[j];
      if (p is! SuperFormalParameter) continue;
      final bool same = fp.isNamed
          ? p.isNamed && p.name.lexeme == fp.name?.lexeme
          : !p.isNamed && positional++ == k;
      if (same) return _paramSources(d, j, p);
    }
    return <AstNode>[?fp.defaultClause?.value];
  }

  static bool _isOverride(AstNode fn) =>
      fn is MethodDeclaration &&
      fn.metadata.any((Annotation a) => a.name.name == 'override');

  /// 入口 [fn]（具名函数 / 方法 / 构造器、闭包）的全部引用归类，按 analyzer 元素身份从
  /// 整棵树收（[ResolvedDartTree.referencesTo]）。
  _Sites _sitesOf(AstNode fn) => _sitesCache[fn] ??= () {
    // 在解析树里找同一段源码的声明，引用按元素归类，再把调用点 / 接收者映射回按原文解析
    // 的语法树。
    final AstNode? twin = switch (fn) {
      FunctionExpression() => _resolved<FunctionExpression>(fn),
      FunctionDeclaration() => _resolved<FunctionDeclaration>(fn),
      MethodDeclaration() => _resolved<MethodDeclaration>(fn),
      ConstructorDeclaration() => _resolved<ConstructorDeclaration>(fn),
      _ => null,
    };
    final _Sites r = _Sites();
    final Element? e = switch (twin) {
      FunctionDeclaration() => twin.declaredFragment?.element,
      MethodDeclaration() => twin.declaredFragment?.element,
      ConstructorDeclaration() => twin.declaredFragment?.element,
      _ => null,
    };
    if (twin is FunctionExpression) {
      _value(twin, r, <Object>{});
    } else if (e == null ||
        fn is MethodDeclaration && (fn.isOperator || fn.isSetter) ||
        fn is FunctionDeclaration && fn.isSetter) {
      // 解析不出元素（树外的文件），或 operator / setter（引用不在标识符上，收不全）：按
      // 来源未知。
      r
        ..referenced = true
        ..unknown = true;
    } else {
      final Set<Object> seen = <Object>{};
      _refs(e, r, seen);
      if (e is MethodElement && !e.isStatic) _dispatched(e, r, seen);
      // 声明它的库是条件 import / export 的分支：分析器解析到别的分支上的调用，VM 上可能
      // 调到它。
      if (program.tree.conditionallyReached(e)) {
        r
          ..referenced = true
          ..unknown = true;
      }
    }
    final _Sites s = _Sites()
      ..referenced = r.referenced
      ..unknown = r.unknown;
    for (final ArgumentList a in r.calls) {
      final ArgumentList? parsed = _parsed<ArgumentList>(a);
      parsed == null ? s.unknown = true : s.calls.add(parsed);
    }
    for (final Expression t in r.targets) {
      final Expression? parsed = _parsed<Expression>(t);
      parsed == null ? s.unknown = true : s.targets.add(parsed);
    }
    for (final ConstructorDeclaration d in r.forwards) {
      final ConstructorDeclaration? parsed = _parsed<ConstructorDeclaration>(d);
      parsed == null ? s.unknown = true : s.forwards.add(parsed);
    }
    return s;
  }();

  /// 实例方法 [m] 还经接口分派被调：树里每个运行时会落到 [m] 的类（[m] 所在的类，及没再
  /// 覆写它的子类型），它的每个超类型里同名的成员，引用全集一并归类（`final I i = S();
  /// i.k(x)` 解析到 `I.k`）。那个成员声明在树外（SDK / `package:` / `lib/` 的接口）的，实例
  /// 可能被交给树外代码按那个接口调，来源未知。
  void _dispatched(MethodElement m, _Sites s, Set<Object> seen) {
    final Element self = canonicalElement(m);
    final Element? owner = m.enclosingElement;
    final String? name = m.name;
    if (owner is! InterfaceElement || name == null) return;
    for (final InterfaceElement x in program.tree.subtypesOf(owner)) {
      if (canonicalElement(x) != canonicalElement(owner)) {
        final MethodElement? impl = x.lookUpConcreteMethod(name, x.library);
        if (impl == null || canonicalElement(impl) != self) continue;
      }
      for (final InterfaceType t in x.allSupertypes) {
        final MethodElement? sup = t.element.getMethod(name);
        if (sup == null || sup.isStatic || canonicalElement(sup) == self) {
          continue;
        }
        if (program.tree.declares(sup)) {
          _refs(sup, s, seen);
        } else {
          s
            ..referenced = true
            ..unknown = true;
        }
      }
    }
  }

  /// 解析树里与 [n]（按原文解析的节点）同一段源码、类型为 [T] 的节点；文件不在树里或还没
  /// 解析（[ResolvedDartTree.pending]）为 null。
  T? _resolved<T extends AstNode>(AstNode n) {
    final CompilationUnit? cu = program.tree.unit(program.unitOf(n).path);
    return cu == null ? null : _sameRange<T>(cu, n.offset, n.end);
  }

  /// 按原文解析的语法树里与 [n]（解析树的节点）同一段源码、类型为 [T] 的节点。
  T? _parsed<T extends AstNode>(AstNode n) {
    final String? path = program.tree.pathOf(n.root as CompilationUnit);
    final _Unit? u = path == null ? null : program.load(path);
    return u == null ? null : _sameRange<T>(u.cu, n.offset, n.end);
  }

  /// [cu] 里恰好覆盖 [offset, end) 的最外层 [T] 节点（`C(x)` 解析前是方法调用、解析后是
  /// 构造调用，范围不变）。
  static T? _sameRange<T extends AstNode>(
    CompilationUnit cu,
    int offset,
    int end,
  ) {
    final List<AstNode> chain = <AstNode>[cu];
    descend:
    while (true) {
      for (final SyntacticEntity c in chain.last.childEntities) {
        if (c is AstNode && c.offset <= offset && c.end >= end) {
          chain.add(c);
          continue descend;
        }
      }
      break;
    }
    for (final AstNode n in chain) {
      if (n is T && n.offset == offset && n.end == end) return n;
    }
    return null;
  }

  final Map<AstNode, _Sites> _sitesCache = <AstNode, _Sites>{};

  /// 元素 [e]（入口，或存着函数值的变量 / 字段 / 形参）在树里的全部引用逐个归类进 [s]。
  void _refs(Element e, _Sites s, Set<Object> seen) {
    if (!seen.add(canonicalElement(e))) return;
    for (final AstNode r in program.tree.referencesTo(e)) {
      s.referenced = true;
      _ref(r, s, seen);
    }
    // 实例成员还可能经 `dynamic` 接收者按名字调到：同名的、解析不到元素的成员访问归不了类
    // （实参个数 / 具名实参对不上这个方法的调用，运行时进不了它的体，不算）。
    final Element c = canonicalElement(e);
    final bool instance = switch (c) {
      MethodElement(:final bool isStatic) => !isStatic,
      FieldElement(:final bool isStatic) => !isStatic,
      _ => false,
    };
    if (instance &&
        program.tree
            .unresolvedMembersNamed(c)
            .any((SimpleIdentifier u) => _mayReach(u, c))) {
      s
        ..referenced = true
        ..unknown = true;
    }
  }

  /// 解析不到元素的成员访问 [u] 运行时可能落到实例成员 [c]：方法调用要求实参形状对得上
  /// （位置实参个数在必填与总数之间、具名实参都有、必填具名都传了）；别的（读成员、tear-off、
  /// 类型不是函数类型的字段）都可能。
  static bool _mayReach(SimpleIdentifier u, Element c) {
    final AstNode? p = u.parent;
    // 方法按它的形参，存函数值的字段按字段的函数类型。
    final List<FormalParameterElement>? ps = switch (c) {
      MethodElement(:final List<FormalParameterElement> formalParameters) =>
        formalParameters,
      FieldElement(:final FunctionType type) => type.formalParameters,
      _ => null,
    };
    if (ps == null || p is! MethodInvocation || !identical(p.methodName, u)) {
      return true;
    }
    final int positional = p.argumentList.arguments
        .where((Argument a) => a is! NamedArgument)
        .length;
    final Set<String> named = <String>{
      for (final Argument a in p.argumentList.arguments)
        if (a is NamedArgument) a.name.lexeme,
    };
    return positional >=
            ps
                .where((FormalParameterElement x) => x.isRequiredPositional)
                .length &&
        positional <=
            ps.where((FormalParameterElement x) => x.isPositional).length &&
        named.every(
          (String n) =>
              ps.any((FormalParameterElement x) => x.isNamed && x.name == n),
        ) &&
        ps.every(
          (FormalParameterElement x) =>
              !x.isRequiredNamed || named.contains(x.name),
        );
  }

  /// 一处引用 [r]：直接调用（`f(x)`、`x.m(x)`、`C(x)`、`super(x)`、`this(x)`、`cb(x)`、
  /// 隐式 `call`）记调用点；子类构造器的隐式 `super(…)` 记转发（[_forwardedSources]）；
  /// 写入（`x = …`、初始化列表的字段名）不带出值；别的当函数值看去向（[_value]）；重定向
  /// 工厂这类实参不在调用点上的，归不了类。
  void _ref(AstNode r, _Sites s, Set<Object> seen) {
    switch (r) {
      case ConstructorName(:final AstNode? parent):
        if (parent is InstanceCreationExpression) {
          s.calls.add(parent.argumentList);
        } else if (parent is ConstructorReference) {
          _value(parent, s, seen);
        } else {
          s.unknown = true;
        }
      case SuperConstructorInvocation(:final ArgumentList argumentList) ||
          RedirectingConstructorInvocation(:final ArgumentList argumentList) ||
          FunctionExpressionInvocation(:final ArgumentList argumentList):
        s.calls.add(argumentList);
      case ConstructorDeclaration():
        s.forwards.add(r);
      case SimpleIdentifier(:final AstNode? parent):
        // 初始化列表 `f = …` 的字段名是写入。
        if (parent is ConstructorFieldInitializer &&
            identical(parent.fieldName, r)) {
          return;
        }
        if (parent is MethodInvocation && identical(parent.methodName, r)) {
          s.calls.add(parent.argumentList);
          return;
        }
        final Expression e = switch (parent) {
          PrefixedIdentifier(:final SimpleIdentifier identifier)
              when identical(identifier, r) =>
            parent,
          PropertyAccess(:final SimpleIdentifier propertyName)
              when identical(propertyName, r) =>
            parent,
          _ => r,
        };
        final AstNode? up = e.parent;
        if (up is AssignmentExpression && identical(up.leftHandSide, e)) {
          // 写入不把值带出去；复合赋值读了它，归不了类。
          if (up.operator.lexeme != '=') s.unknown = true;
          return;
        }
        _value(e, s, seen);
      default:
        s.unknown = true;
    }
  }

  /// 函数值 [v]（tear-off、闭包、存函数值的变量 / 字段 / 形参被读出来）流向哪里：
  /// - 当场调用（`f(x)`、`f!(x)`、`f.call(x)`、`f?.call(x)`）：直接调用点；
  /// - 作为实参：形参在树里的，追那个形参的全部引用（`this.字段` 追字段，`super.x` 追超类
  ///   构造器的形参；抽象 / external 方法与函数类型的形参，函数体不在树里，归不了类）；形参
  ///   在树外的，按 [_fedByReceiver] 判：吃接收者元素的回调按闭包 `recv.m((x) => g(x))` 算
  ///   （形参来自接收者），别的归不了类；
  /// - 变量初值、`=` 右侧、初始化列表 `f = …`：追那个变量 / 字段的全部引用；`recv[k] = g`
  ///   按 `recv.[]=(k, g)` 的实参算（树外的 `[]=` 归不了类）；
  /// - return 出去：追函数的调用结果（[_returned]）；
  /// - 与 null 比较、`is` 检查：不带出值；
  /// - 别的（放进集合字面量、当接收者调别的方法……）：归不了类。
  void _value(Expression v, _Sites s, Set<Object> seen) {
    s.referenced = true;
    if (!seen.add(v)) return;
    Expression e = v;
    while (true) {
      final AstNode? p = e.parent;
      if (p is ParenthesizedExpression ||
          p is AsExpression ||
          p is PostfixExpression && p.operator.lexeme == '!' ||
          p is ConditionalExpression && !identical(p.condition, e) ||
          p is BinaryExpression && p.operator.lexeme == '??') {
        e = p! as Expression;
        continue;
      }
      break;
    }
    final AstNode? p = e.parent;
    if (p is ArgumentList || p is NamedArgument) {
      final FormalParameterElement? param = p is NamedArgument
          ? p.correspondingParameter
          : e.correspondingParameter;
      if (param != null && program.tree.declares(param)) {
        _param(param, s, seen);
        return;
      }
      final AstNode? call = (p is NamedArgument ? p.parent : p)?.parent;
      // 树外的形参：按类型判。它的函数类型的参数类型全是接收者所属类的类型参数
      // （`Iterable<E>.map(T f(E e))`、`Stream<T>.listen(void f(T))`、`Map<K, V>.forEach`）
      // 时，回调吃的是接收者的元素，来源取接收者；别的（`List<Fn>.add`、`Function.apply`、
      // `addListener`、`MockClient(handler)`、自定义存储）由树外代码决定拿什么调，来源未知。
      if (call is MethodInvocation &&
          call.realTarget != null &&
          param != null &&
          _fedByReceiver(call, param)) {
        s.targets.add(call.realTarget!);
      } else {
        s.unknown = true;
      }
      return;
    }
    switch (p) {
      case FunctionExpressionInvocation(:final Expression function)
          when identical(function, e):
        s.calls.add(p.argumentList);
      case MethodInvocation()
          when identical(receiverOf(p), e) && p.methodName.name == 'call':
        s.calls.add(p.argumentList);
      case VariableDeclaration(:final Expression? initializer)
          when identical(initializer, e):
        final Element? variable = p.declaredFragment?.element;
        variable == null ? s.unknown = true : _refs(variable, s, seen);
      case AssignmentExpression(
            leftHandSide: IndexExpression(),
            :final Expression rightHandSide,
          )
          when identical(rightHandSide, e) && p.operator.lexeme == '=':
        // `recv[k] = g` 即 `recv.[]=(k, g)`：树里的 `operator []=` 追它的形参；树外的
        // （`Map`、`List`）把函数存起来，谁拿出来怎么调看不到，来源未知。
        final Element? w = p.writeElement;
        if (w is MethodElement &&
            program.tree.declares(w) &&
            w.formalParameters.length == 2) {
          _param(w.formalParameters[1], s, seen);
        } else {
          s.unknown = true;
        }
      case ReturnStatement(:final Expression? expression)
          when identical(expression, e):
        _returned(p, s, seen);
      case ExpressionFunctionBody(:final Expression expression)
          when identical(expression, e):
        _returned(p, s, seen);
      case AssignmentExpression(:final Expression rightHandSide)
          when identical(rightHandSide, e) && p.operator.lexeme == '=':
        final Element? w = p.writeElement;
        w != null && program.tree.declares(w)
            ? _refs(w, s, seen)
            : s.unknown = true;
      case ConstructorFieldInitializer(:final Expression expression)
          when identical(expression, e):
        final Element? field = p.fieldName.element;
        field == null ? s.unknown = true : _refs(field, s, seen);
      case BinaryExpression(:final Token operator)
          when operator.lexeme == '==' || operator.lexeme == '!=':
        break;
      case IsExpression():
        break;
      default:
        s.unknown = true;
    }
  }

  /// 树外方法调用 [call] 的形参 [param] 是「吃接收者元素」的回调：在方法的声明上（泛型方法
  /// 的实参化形参认不回声明，按名字到声明的形参表里找）它是函数类型、至少一个参数、每个参数
  /// 的类型都是声明这个方法的类的类型参数。
  static bool _fedByReceiver(
    MethodInvocation call,
    FormalParameterElement param,
  ) {
    final Element? invoked = call.methodName.element;
    if (invoked is! MethodElement || invoked.isStatic) return false;
    final MethodElement method = invoked.baseElement;
    final Element? owner = method.enclosingElement;
    final FormalParameterElement? decl = method.formalParameters
        .where((FormalParameterElement x) => x.name == param.name)
        .firstOrNull;
    final DartType? type = decl?.type;
    if (type is! FunctionType ||
        owner is! InterfaceElement ||
        type.formalParameters.isEmpty) {
      return false;
    }
    final Set<Element> own = <Element>{
      for (final TypeParameterElement t in owner.typeParameters)
        canonicalElement(t),
    };
    return type.formalParameters.every(
      (FormalParameterElement x) => switch (x.type) {
        TypeParameterType(:final TypeParameterElement element) => own.contains(
          canonicalElement(element),
        ),
        _ => false,
      },
    );
  }

  /// 树外方法调用 [call] 的回调形参 [param] 在声明上返回接收者所属类的类型参数（`Map<K, V>`
  /// 的 `putIfAbsent(K, V ifAbsent())`、`update(K, V update(V))`）：它的返回值是存进对象的
  /// 元素。
  static bool _returnsElement(
    MethodInvocation call,
    FormalParameterElement param,
  ) {
    final Element? invoked = call.methodName.element;
    if (invoked is! MethodElement) return false;
    final MethodElement method = invoked.baseElement;
    final Element? owner = method.enclosingElement;
    final DartType? type = method.formalParameters
        .where((FormalParameterElement x) => x.name == param.name)
        .firstOrNull
        ?.type;
    if (type is! FunctionType || owner is! InterfaceElement) return false;
    final DartType ret = type.returnType;
    return ret is TypeParameterType &&
        owner.typeParameters.any(
          (TypeParameterElement t) =>
              canonicalElement(t) == canonicalElement(ret.element),
        );
  }

  /// 函数值经 return（[at] 是 return 语句或箭头函数体）交出去：交给具名函数 / 方法 / getter
  /// 的每个调用点，调用结果（getter 的读取）接着看去向（[_value]）；它被当值引用（tear-off）、
  /// 是闭包（调用方在树外）、或是 async / 生成器（值包在 Future / Stream 里），归不了类。
  void _returned(AstNode at, _Sites s, Set<Object> seen) {
    final FunctionBody? body = at is FunctionBody
        ? at
        : at.thisOrAncestorOfType<FunctionBody>();
    final AstNode? owner = switch (body?.parent) {
      final FunctionExpression f when f.parent is FunctionDeclaration =>
        f.parent,
      final AstNode? other => other,
    };
    final Element? f = switch (owner) {
      FunctionDeclaration() => owner.declaredFragment?.element,
      MethodDeclaration() => owner.declaredFragment?.element,
      _ => null,
    };
    if (f == null || body!.isAsynchronous || body.isGenerator) {
      s.unknown = true;
      return;
    }
    if (!seen.add((#returned, canonicalElement(f)))) return;
    final bool getter =
        owner is FunctionDeclaration && owner.isGetter ||
        owner is MethodDeclaration && owner.isGetter;
    for (final AstNode r in program.tree.referencesTo(f)) {
      switch (r) {
        case FunctionExpressionInvocation():
          _value(r, s, seen);
        case SimpleIdentifier(:final AstNode? parent)
            when parent is MethodInvocation && identical(parent.methodName, r):
          _value(parent, s, seen);
        case SimpleIdentifier(:final AstNode? parent) when getter:
          final Expression e = switch (parent) {
            PrefixedIdentifier(:final SimpleIdentifier identifier)
                when identical(identifier, r) =>
              parent,
            PropertyAccess(:final SimpleIdentifier propertyName)
                when identical(propertyName, r) =>
              parent,
            _ => r,
          };
          _value(e, s, seen);
        default:
          s.unknown = true;
      }
    }
  }

  /// 函数值作为实参流进树里的形参 [param]。
  void _param(FormalParameterElement param, _Sites s, Set<Object> seen) {
    switch (param) {
      case FieldFormalParameterElement(:final FieldElement? field):
        field == null ? s.unknown = true : _refs(field, s, seen);
      case SuperFormalParameterElement(
        :final FormalParameterElement? superConstructorParameter,
      ):
        superConstructorParameter == null
            ? s.unknown = true
            : _param(superConstructorParameter, s, seen);
      default:
        final Element? owner = param.enclosingElement;
        if (owner is! ExecutableElement ||
            owner.isAbstract ||
            owner.isExternal) {
          s.unknown = true;
        } else {
          _refs(param, s, seen);
        }
    }
  }

  /// 来源判不了的形参（[_paramSources]）：数据流到它就按 Dart 算（[_Origin.unknown]）。
  final Map<FormalParameter, FormalParameter> _unknownParams =
      <FormalParameter, FormalParameter>{};

  /// 形参列表的属主：具名函数的 [FunctionExpression] 归到 [FunctionDeclaration]。
  AstNode _functionOf(AstNode p) {
    final AstNode? parent = p.parent;
    return p is FunctionExpression && parent is FunctionDeclaration
        ? parent
        : p;
  }

  Expression? _argumentAt(ArgumentList args, int i, FormalParameter fp) {
    if (fp.isNamed) {
      for (final Argument a in args.arguments) {
        if (a is NamedArgument && a.name.lexeme == fp.name?.lexeme) {
          return a.argumentExpression;
        }
      }
      return null;
    }
    final List<Expression> positional = <Expression>[
      for (final Argument a in args.arguments)
        if (a is! NamedArgument) a.argumentExpression,
    ];
    return i < positional.length ? positional[i] : null;
  }

  /// 调用 / 引用 [name]（接收者 [target]）在 [at] 处能追进去的函数、方法、getter：
  /// - 所在文件里同名的方法（不看接收者）与函数（只认不带接收者的调用）；
  /// - 所在文件没有时：不带接收者的找 import 进来的公开顶层函数；接收者是导入前缀的找
  ///   那个文件的公开顶层函数；接收者是类名（所在文件或 import 进来的）的找它的 static
  ///   方法。
  List<AstNode> _functions(String name, AstNode at, [Expression? target]) {
    final _Unit here = program.unitOf(at);
    final _Unit unit = here.scope;
    final List<_Unit> library = <_Unit>{here, unit, ...unit.parts}.toList();
    final List<AstNode> own = <AstNode>[
      // 带接收者的调用（`xs.add(x)`）不是对本文件顶层 / 局部函数的调用。
      if (target == null)
        for (final _Unit u in library)
          for (final FunctionDeclaration f in u.functions)
            if (f.name.lexeme == name) f,
      // 不带接收者时，方法只在它自己的类 / mixin / extension 体里遮蔽同名函数。
      for (final _Unit u in library)
        for (final MethodDeclaration m in u.methods)
          if (m.name.lexeme == name &&
              (target != null || _encloses(_ownerOf(m), at)))
            m,
    ];
    if (own.isNotEmpty) return own;
    if (target is! SimpleIdentifier?) return const <AstNode>[];
    final _Unit? lib = target == null ? null : unit.prefixed[target.name];
    if (target == null || lib != null) {
      return <AstNode>[
        for (final _Unit u in lib?.exported ?? unit.visible)
          for (final AstNode d in u.topLevel(name, public: true))
            if (d is FunctionDeclaration) d,
      ];
    }
    return <AstNode>[
      for (final ClassDeclaration c in _classes(target.name, at))
        for (final MethodDeclaration m in _all<MethodDeclaration>(c))
          if (m.isStatic && m.name.lexeme == name) m,
    ];
  }

  /// [at] 处能看到的类 [name]：所在库（含 `part`）的，或 import 进来的公开类。
  List<ClassDeclaration> _classes(String name, AstNode at) {
    final _Unit here = program.unitOf(at);
    final _Unit unit = here.scope;
    final Set<_Unit> library = <_Unit>{here, unit, ...unit.parts};
    return <ClassDeclaration>[
      for (final _Unit u in <_Unit>{...library, ...unit.visible})
        for (final AstNode d in u.topLevel(name, public: !library.contains(u)))
          if (d is ClassDeclaration) d,
    ];
  }

  /// [owner]（类 / mixin / extension 声明）的体包着 [at]。
  static bool _encloses(AstNode? owner, AstNode at) {
    if (owner == null) return false;
    for (AstNode? p = at; p != null; p = p.parent) {
      if (identical(p, owner)) return true;
    }
    return false;
  }

  /// 调用 / 读取成员 [name]（接收者 [target]，在 [at] 处）能追进去的声明，各带进它时的
  /// 绑定（在 [bound] 上追加）：
  /// - 先按 [_functions]（[getter] 时只取 getter）；
  /// - 没有的、带接收者的，再找程序里（所在文件与 import 进来的文件）类 / mixin /
  ///   extension 的实例方法（[getter] 时是实例 getter）。接收者追得到构造调用的只取那个类
  ///   的成员；
  /// - 进类的实例成员时，接收者是那个类的构造调用的，把构造器绑到那一处实参（字段只取
  ///   那一处构造的来源）；进 extension 成员时，把 extension 绑到接收者（`this`）。
  ///
  /// 解析不到声明的（SDK 的 `String` / `List` 方法等）返回空表，由调用方按内容随 target 走。
  List<(AstNode, _Bound)> _callees(
    String name,
    AstNode at,
    Expression? target,
    _Bound bound, {
    required bool getter,
  }) {
    final (ClassDeclaration, ConstructorDeclaration?, ArgumentList)? recv =
        target == null ? null : _construction(target, bound, 0);
    // 带接收者的：解析器定了调到哪个声明就只追它（接收者类型决定，不按名字撞同名方法）。
    final List<AstNode>? exact = target == null ? null : _resolvedCallees(at);
    List<AstNode> found = <AstNode>[
      for (final AstNode f in exact ?? _functions(name, at, target))
        if (!getter || _isGetter(f)) f,
    ];
    if (exact == null && found.isEmpty && target != null) {
      final _Unit unit = program.unitOf(at);
      found = <AstNode>[
        for (final _Unit u in <_Unit>{unit, ...unit.visible})
          if (identical(u, unit) || !name.startsWith('_'))
            for (final MethodDeclaration m in u.methods)
              if (!m.isStatic &&
                  m.name.lexeme == name &&
                  (getter ? m.isGetter : !m.isGetter && !m.isSetter) &&
                  (recv == null || identical(_ownerOf(m), recv.$1)))
                m,
      ];
    }
    return <(AstNode, _Bound)>[
      for (final AstNode f in found)
        (
          f,
          <AstNode, AstNode>{
            ...bound,
            if (_ownerOf(f) case final ExtensionDeclaration ext
                when target != null)
              ext: target,
            if (recv case (
              final ClassDeclaration cls,
              final ConstructorDeclaration ctor,
              final ArgumentList args,
            ) when identical(_ownerOf(f), cls))
              ctor: args,
          },
        ),
    ];
  }

  /// 带接收者的调用 / 读取 [at]（`x.m(…)` 的 [MethodInvocation]，或 `x.g` 的成员名）在解析树
  /// 里解析到的声明：树里的函数 / 方法 / getter 映射回按原文解析的语法树；树外的（SDK /
  /// `package:`）、字段与变量的隐式 getter、调字段里存的函数值（`r.cb(x)`）给空表。文件不在
  /// 树里、解析树里对不上节点、接收者是 `dynamic`（解析不出元素）的为 null，由调用方按名字找。
  List<AstNode>? _resolvedCallees(AstNode at) {
    final CompilationUnit? cu = program.tree.unit(program.unitOf(at).path);
    if (cu == null) return null;
    final AstNode? twin = switch (at) {
      MethodInvocation() =>
        _sameRange<MethodInvocation>(cu, at.offset, at.end) ??
            _sameRange<FunctionExpressionInvocation>(cu, at.offset, at.end),
      SimpleIdentifier() => _sameRange<SimpleIdentifier>(cu, at.offset, at.end),
      _ => null,
    };
    final Element? e = switch (twin) {
      MethodInvocation(:final SimpleIdentifier methodName) =>
        methodName.element,
      FunctionExpressionInvocation() => null,
      SimpleIdentifier() => twin.element,
      _ => null,
    };
    if (twin is FunctionExpressionInvocation) return const <AstNode>[];
    if (e == null) return null;
    final Element base = e.baseElement;
    if (base is! ExecutableElement) return const <AstNode>[];
    final String? path = program.tree.pathOfElement(base);
    final _Unit? u = path == null ? null : program.load(path);
    if (u == null) return const <AstNode>[];
    final int? offset = base.firstFragment.nameOffset;
    return <AstNode>[
      for (final FunctionDeclaration f in u.functions)
        if (f.name.offset == offset) f,
      for (final MethodDeclaration m in u.methods)
        if (m.name.offset == offset) m,
    ];
  }

  /// [e] 追得到的构造调用：`C(…)` / `new C(…)` / `C.named(…)`，或初值唯一且是构造调用的
  /// 变量。返回（类、被调的构造器（隐式构造器为 null）、实参）；追不到或类不唯一返回 null。
  (ClassDeclaration, ConstructorDeclaration?, ArgumentList)? _construction(
    Expression e,
    _Bound bound,
    int depth,
  ) {
    if (depth > 4) return null;
    final Expression x = e.unParenthesized;
    final Expression? chainTarget = chainReceiverOf(x);
    final (String, String?, ArgumentList)? call = switch (x) {
      InstanceCreationExpression(:final ConstructorName constructorName) => (
        constructorName.type.name.lexeme,
        constructorName.name?.name,
        x.argumentList,
      ),
      MethodInvocation(realTarget: null) => (
        x.methodName.name,
        null,
        x.argumentList,
      ),
      // `C.named(…)`：选择子链上一环（[chainReceiverOf]）是类名。级联段 `C..named(…)`
      // 是对 `C` 求值后调 `named`，不是具名构造。
      MethodInvocation() when chainTarget is SimpleIdentifier => (
        chainTarget.name,
        x.methodName.name,
        x.argumentList,
      ),
      _ => null,
    };
    if (call == null) {
      if (x is! SimpleIdentifier) return null;
      final List<Expression> defs = <Expression>[
        for (final AstNode d in _definitions(x.name, x, bound))
          if (d is Expression) d,
      ];
      return defs.length == 1
          ? _construction(defs.single, bound, depth + 1)
          : null;
    }
    final (String cls, String? ctor, ArgumentList args) = call;
    final List<ClassDeclaration> classes = _classes(cls, x);
    if (classes.length != 1) return null;
    final ConstructorDeclaration? c = _all<ConstructorDeclaration>(
      classes.single,
    ).where((ConstructorDeclaration c) => c.name?.lexeme == ctor).firstOrNull;
    if (ctor != null && c == null) return null;
    return (classes.single, c, args);
  }

  /// [n] 所在的类 / mixin / enum / extension 声明；不在其中返回 null。
  static AstNode? _ownerOf(AstNode n) {
    for (AstNode? p = n.parent; p != null; p = p.parent) {
      if (p is ClassDeclaration ||
          p is MixinDeclaration ||
          p is EnumDeclaration ||
          p is ExtensionDeclaration ||
          p is ExtensionTypeDeclaration) {
        return p;
      }
    }
    return null;
  }

  /// extension 成员里的 `this`（[t]）：绑到了接收者的取接收者；没绑到（从别处进来的）
  /// 返回 null。不在 extension 里的 `this` 不追（类的 `this.x` 由字段的来源收）。
  AstNode? _thisReceiver(ThisExpression t, _Bound bound) {
    final AstNode? owner = _ownerOf(t);
    return owner is ExtensionDeclaration ? bound[owner] : null;
  }

  /// `X.name`（[p]）的定义：X 是导入前缀时取那个文件的公开顶层变量初值与 getter 返回值；
  /// X 是类名时取它 static 字段的初值与 static getter 的返回值。
  List<AstNode> _memberDefinitions(PrefixedIdentifier p) {
    final String name = p.identifier.name;
    final _Unit? lib = program.unitOf(p).prefixed[p.prefix.name];
    if (lib != null) {
      return <AstNode>[
        for (final _Unit u in lib.exported)
          for (final AstNode d in u.topLevel(name, public: true))
            ...switch (d) {
              VariableDeclaration(:final Expression initializer?) => <AstNode>[
                initializer,
              ],
              FunctionDeclaration() when d.isGetter => _returnsOf(d),
              _ => const <AstNode>[],
            },
      ];
    }
    return <AstNode>[
      for (final ClassDeclaration c in _classes(p.prefix.name, p)) ...<AstNode>[
        for (final FieldDeclaration f in _all<FieldDeclaration>(c))
          if (f.isStatic)
            for (final VariableDeclaration v in f.fields.variables)
              if (v.name.lexeme == name) ?v.initializer,
        for (final MethodDeclaration m in _all<MethodDeclaration>(c))
          if (m.isStatic && m.isGetter && m.name.lexeme == name)
            ..._returnsOf(m),
      ],
    ];
  }

  /// 函数 [f] 的返回值表达式（箭头体，或块体里各条 `return` 的表达式，不含闭包里的
  /// `return`）：数据流只沿返回值走，不把函数体里别的字面量当成来源。
  List<AstNode> _returnsOf(AstNode f) {
    final FunctionBody body = switch (f) {
      FunctionDeclaration() => f.functionExpression.body,
      FunctionExpression() => f.body,
      _ => (f as MethodDeclaration).body,
    };
    if (body is ExpressionFunctionBody) return <AstNode>[body.expression];
    return <AstNode>[
      for (final ReturnStatement r in _all<ReturnStatement>(body))
        if (r.expression != null && _enclosingFunctionBody(r) == body)
          r.expression!,
      // 生成器（`sync*` / `async*`）的值是 `yield` 出去的元素（`yield (rel: …, text:
      // f.readAsStringSync())`）：调用方 for-in 取的就是它们，不收就把读盘的文本判成纯内存。
      for (final YieldStatement y in _all<YieldStatement>(body))
        if (_enclosingFunctionBody(y) == body) y.expression,
    ];
  }

  FunctionBody? _enclosingFunctionBody(AstNode n) {
    for (AstNode? p = n.parent; p != null; p = p.parent) {
      if (p is FunctionBody) return p;
    }
    return null;
  }

  /// [subject] 按 Dart 源码文本算的理由（判法见文件头）：追到了 `.dart` 路径为
  /// [_Verdict.proven]；经过来源未知的形参、或读文件的路径看不出扩展名为
  /// [_Verdict.undetermined]；不是 Dart 为 null。
  ///
  /// 连同证据返回：已证明时是追到的 `.dart` 路径 / 过滤扩展名，判不了时是原因，非 Dart 时是
  /// 按扩展名过滤出的扩展名、追到的非 Dart 路径，或「纯内存字符串」。
  /// 非 Dart 时另给结构化证据（[RegexProof]，供判据之外核验）。
  (_Verdict?, String, RegexProof?) dartEvidence(
    Expression subject,
    _Bound bound,
  ) {
    final _Origin o = _Origin();
    _source(subject, bound, 0, o);
    final List<String> dart = <String>[
      ...o.paths.where(_dartPath.hasMatch),
      if (o.filterExts.contains('.dart')) '列目录按扩展名过滤 .dart',
    ]..sort();
    if (dart.isNotEmpty) {
      return (_Verdict.proven, '已证明 Dart：${dart.join(', ')}', null);
    }
    if (o.unknown) {
      return (_Verdict.undetermined, '来源判不了：经过来源未知的形参', null);
    }
    RegexProof literals(
      Map<String, (String, int)> at,
      Iterable<String> texts,
    ) => (
      kind: 'nonDartLiteral',
      items: <RegexProofItem>[
        for (final String t in texts)
          (
            text: t,
            file: at[t]?.$1 ?? '',
            line: at[t]?.$2 ?? 0,
            chain: o.chainOf[t] ?? const <RegexLink?>[null],
          ),
      ],
    );
    if (o.filterExts.isNotEmpty) {
      final List<String> lits = o.filterLiterals.keys.toList()..sort();
      return (
        null,
        '非 Dart：列目录按扩展名过滤 ${(o.filterExts.toList()..sort()).join(', ')}',
        literals(o.filterLiterals, lits),
      );
    }
    final List<String> other = o.paths.where(_otherPath.hasMatch).toList()
      ..sort();
    if (other.isNotEmpty) {
      return (null, '非 Dart：路径 ${other.join(', ')}', literals(o.pathAt, other));
    }
    return o.opaque
        ? (_Verdict.undetermined, '来源判不了：读了文件或调了追不进去的函数，看不出扩展名', null)
        : (
            null,
            '非 Dart：纯内存字符串（没有读文件、没有追不进去的调用）',
            (kind: 'memory', items: const <RegexProofItem>[]),
          );
  }

  /// [n] 所在的文件与行（树根相对路径；不在程序里的节点为 `('', 0)`）。
  (String, int) _at(AstNode n) {
    final _Unit? u = program._byUnit[n.root];
    if (u == null) return ('', 0);
    return (u.path, u.cu.lineInfo.getLocation(n.offset).lineNumber);
  }

  void _addPath(_Origin o, String text, AstNode at, {bool onChain = true}) {
    o.paths.add(text);
    o.pathAt.putIfAbsent(text, () => _at(at));
    _chain(o, text, <RegexLink?>[...o.trail, if (!onChain) null]);
  }

  /// 记下字面量 [text] 的链：先到先记，后到的能核对（不含 null）而先记的不能时换掉。
  static void _chain(_Origin o, String text, List<RegexLink?> chain) {
    final List<RegexLink?>? old = o.chainOf[text];
    if (old == null || old.contains(null) && !chain.contains(null)) {
      o.chainOf[text] = chain;
    }
  }

  /// 沿 [link] 这一步追（[f]），追完退回：链记在 [_Origin.trail] 上。
  void _via(_Origin o, RegexLink? link, void Function() f) {
    o.trail.add(link);
    f();
    o.trail.removeLast();
  }

  /// [inUnit] 所在文件里偏移 [offset] 的行号。
  int _lineAt(AstNode inUnit, int offset) =>
      program._byUnit[inUnit.root]?.cu.lineInfo
          .getLocation(offset)
          .lineNumber ??
      0;

  RegexLink? _link(String name, AstNode decl, int offset, [AstNode? call]) {
    final String file = _at(decl).$1;
    if (file.isEmpty) return null;
    return (
      name: name,
      file: file,
      line: _lineAt(decl, offset),
      callFile: call == null ? '' : _at(call).$1,
      callLine: call == null ? 0 : _lineAt(call, call.offset),
    );
  }

  /// 引用 [id] 的定义取到的值 [d] 对应的链上一步：变量 / 字段初值、for-in 迭代对象、`=`
  /// 赋值右侧、调用点实参（形参）；别的（写进对象、过滤条件……）说不出可核对的声明，null。
  RegexLink? _linkTo(SimpleIdentifier id, AstNode d) {
    final AstNode? p = d.parent;
    if (p is VariableDeclaration && identical(p.initializer, d)) {
      return _link(id.name, p, p.name.offset);
    }
    if (p is ForEachPartsWithDeclaration && identical(p.iterable, d)) {
      return _link(id.name, p, p.loopVariable.name.offset);
    }
    if (p is ForEachPartsWithIdentifier && identical(p.iterable, d)) {
      return _link(id.name, p, p.identifier.offset);
    }
    if (p is AssignmentExpression &&
        identical(p.rightHandSide, d) &&
        p.operator.lexeme == '=') {
      return _link(id.name, p, p.leftHandSide.offset);
    }
    final AstNode? list = p is NamedArgument ? p.parent : p;
    if (list is ArgumentList) {
      for (AstNode? a = id.parent; a != null; a = a.parent) {
        final FormalParameterList? ps = switch (a) {
          FunctionExpression(:final FormalParameterList? parameters) =>
            parameters,
          MethodDeclaration(:final FormalParameterList? parameters) =>
            parameters,
          ConstructorDeclaration(:final FormalParameterList parameters) =>
            parameters,
          _ => null,
        };
        for (final FormalParameter f
            in ps?.parameters ?? const <FormalParameter>[]) {
          if (f.name?.lexeme == id.name) {
            return _link(id.name, f, f.name!.offset, list);
          }
        }
      }
    }
    return null;
  }

  /// 调用 [name] 走进函数 / 方法 [f] 取返回值的那一步：声明在函数名处。
  RegexLink? _returnLink(String name, AstNode f) => switch (f) {
    FunctionDeclaration() => _link(name, f, f.name.offset),
    MethodDeclaration() => _link(name, f, f.name.offset),
    _ => null,
  };

  /// 正则 [re] 到它的 `RegExp('字面量')` 的链：直接就是为空表，经一个变量 / 字段为一步；
  /// 别的说不出（null）。
  List<RegexLink?> patternChain(Expression re, _Bound bound) {
    final Expression x = re.unParenthesized;
    if (_regExpLiteral(x)) return const <RegexLink?>[];
    if (x is SimpleIdentifier) {
      final List<AstNode> defs = _definitions(x.name, x, bound);
      if (defs.length == 1 && _regExpLiteral(defs.single)) {
        return <RegexLink?>[_linkTo(x, defs.single)];
      }
    }
    return const <RegexLink?>[null];
  }

  static bool _regExpLiteral(AstNode n) {
    final AstNode x = n is Expression ? n.unParenthesized : n;
    final ArgumentList? args = switch (x) {
      InstanceCreationExpression(
        constructorName: ConstructorName(type: NamedType(:final name)),
      )
          when name.lexeme == 'RegExp' =>
        x.argumentList,
      MethodInvocation(
        realTarget: null,
        methodName: SimpleIdentifier(:final name),
      )
          when name == 'RegExp' =>
        x.argumentList,
      _ => null,
    };
    return args != null &&
        args.arguments.isNotEmpty &&
        args.arguments.first.argumentExpression is SimpleStringLiteral;
  }

  /// 按「文本」追 [n] 的来源：读文件的调用记下路径（[_path]）并记为 opaque；追得进去的
  /// 函数（本文件或 import 进来的）带着本调用点的实参走进函数体；追不进去的函数 / 方法
  /// 记为 opaque、实参里的路径照记。
  void _source(AstNode n, _Bound bound, int depth, _Origin o) {
    // 闭包字面量当值追（没从调用点进来）：形参不在这个上下文里取值——被当场调用的由调用点
    // 带着实参进（[_closureValues]），交给 SDK 的（`xs.map(f)`）内容随接收者走、接收者另外
    // 追；不把它别处调用点的实参合并进来。
    if (n is FunctionExpression &&
        n.parent is! FunctionDeclaration &&
        bound[n] == null) {
      bound = <AstNode, AstNode>{...bound, n: n};
    }
    if (depth > 12 || !o.seen.add((n, bound.length, false))) return;
    _guardPaths(n, o);
    for (final SimpleIdentifier id in _all<SimpleIdentifier>(n)) {
      final AstNode? parent = id.parent;
      if (parent is MethodInvocation && identical(parent.methodName, id)) {
        if (_reads.contains(id.name)) {
          o.opaque = true;
          final Expression? receiver = receiverOf(parent);
          if (receiver != null) {
            _path(receiver, bound, depth + 1, o, read: true);
          }
          continue;
        }
        final List<(AstNode, _Bound)> fns = _callees(
          id.name,
          parent,
          receiverOf(parent),
          bound,
          getter: false,
        );
        for (final (AstNode f, _Bound b) in fns) {
          for (final AstNode r in _returnsOf(f)) {
            _via(
              o,
              _returnLink(id.name, f),
              () => _source(
                r,
                <AstNode, AstNode>{...b, f: parent.argumentList},
                depth + 1,
                o,
              ),
            );
          }
        }
        if (fns.isNotEmpty) continue;
        // 调的是变量 / 形参里的函数值（`final load = () => …; load()`、`git(args)` 的 `git`
        // 来自 `gitIn(root)` 返回的闭包）：追得到闭包字面量的，带着本调用点的实参进它的返回值
        // （闭包形参只取这一处实参）；追不到的照旧追那个定义。
        if (isBareCall(parent)) {
          final List<AstNode> closures = _definitions(id.name, id, bound);
          o.trail.add(null);
          for (final AstNode d in closures) {
            final List<(FunctionExpression, _Bound)> fns = _closureValues(
              d,
              bound,
              depth + 1,
            );
            if (fns.isEmpty) _source(d, bound, depth + 1, o);
            for (final (FunctionExpression fe, _Bound b) in fns) {
              for (final AstNode r in _returnsOf(fe)) {
                _source(
                  r,
                  <AstNode, AstNode>{...b, fe: parent.argumentList},
                  depth + 1,
                  o,
                );
              }
            }
          }
          o.trail.removeLast();
          if (closures.isNotEmpty) continue;
        }
        if (_isExternalReceiver(receiverOf(parent), bound)) {
          // 追不进去的函数 / 外部类型或对象的方法（`package:` / SDK 导入、外部类型的
          // `SourceReader.read(…)`）：结果随实参走——实参里的标识符由本循环逐个追，实参
          // 里的路径字面量（`readRepoFile('lib/x.dart')`）照记。本身不算 opaque：test/ 导入
          // 的 `package:` 库里没有读 Dart 源码的函数（会读的 `fushi_lints` 不被 test/ 导入），
          // 产品代码里同名的多是拼 CSS / JS / 协议报文的生成函数（`buildCss(...)`）。
          // target 是追得到的值的（`src.replaceAll(…)`、`lines.map(…)`），结果取决于
          // target，target 作为标识符另外追，实参不当路径。
          for (final Argument a in parent.argumentList.arguments) {
            _path(a.argumentExpression, bound, depth + 1, o);
          }
        }
        continue;
      }
      if (_memberValues(id, bound) case final List<(AstNode, _Bound)> values) {
        for (final (AstNode v, _Bound b) in values) {
          _via(o, null, () => _source(v, b, depth + 1, o));
        }
        continue;
      }
      if (_isMemberName(id)) continue;
      for (final AstNode d in _definitions(id.name, id, bound)) {
        if (d is FormalParameter) {
          o.opaque = true;
          if (_unknownParams.containsKey(d)) o.unknown = true;
        } else {
          _via(o, _linkTo(id, d), () => _source(d, bound, depth + 1, o));
        }
      }
      for (final AstNode f in _functions(id.name, id)) {
        if (!_isGetter(f)) continue;
        for (final AstNode r in _returnsOf(f)) {
          _via(
            o,
            _returnLink(id.name, f),
            () => _source(r, bound, depth + 1, o),
          );
        }
      }
    }
    // extension 成员里的 `this` 是接收者；没绑到接收者的按「来源未知」算。
    for (final ThisExpression t in _all<ThisExpression>(n)) {
      if (_ownerOf(t) is! ExtensionDeclaration) continue;
      final AstNode? receiver = _thisReceiver(t, bound);
      if (receiver == null) {
        o.opaque = true;
      } else {
        _via(o, null, () => _source(receiver, bound, depth + 1, o));
      }
    }
  }

  /// 函数值 [d] 追得到的闭包字面量（各带进它时的绑定）：闭包本身、调用返回闭包的函数（带着
  /// 那一处实参进它的返回值）、初值 / 赋值是这些的变量。有一支追不到闭包字面量（形参没绑到
  /// 调用点、外部函数的返回值……）就返回空表，由调用方照旧追定义。
  List<(FunctionExpression, _Bound)> _closureValues(
    AstNode d,
    _Bound bound,
    int depth,
  ) {
    if (depth > 12) return const <(FunctionExpression, _Bound)>[];
    final AstNode x = d is Expression ? d.unParenthesized : d;
    switch (x) {
      case FunctionExpression() when x.parent is! FunctionDeclaration:
        return <(FunctionExpression, _Bound)>[(x, bound)];
      case MethodInvocation(:final SimpleIdentifier methodName):
        final List<(AstNode, _Bound)> fns = _callees(
          methodName.name,
          x,
          receiverOf(x),
          bound,
          getter: false,
        );
        final List<(FunctionExpression, _Bound)> out =
            <(FunctionExpression, _Bound)>[];
        for (final (AstNode f, _Bound b) in fns) {
          for (final AstNode r in _returnsOf(f)) {
            final List<(FunctionExpression, _Bound)> inner = _closureValues(
              r,
              <AstNode, AstNode>{...b, f: x.argumentList},
              depth + 1,
            );
            if (inner.isEmpty) return const <(FunctionExpression, _Bound)>[];
            out.addAll(inner);
          }
        }
        return out;
      case SimpleIdentifier():
        final List<AstNode> defs = _definitions(x.name, x, bound);
        final List<(FunctionExpression, _Bound)> out =
            <(FunctionExpression, _Bound)>[];
        for (final AstNode def in defs) {
          if (def is FormalParameter) {
            return const <(FunctionExpression, _Bound)>[];
          }
          final List<(FunctionExpression, _Bound)> inner = _closureValues(
            def,
            bound,
            depth + 1,
          );
          if (inner.isEmpty) return const <(FunctionExpression, _Bound)>[];
          out.addAll(inner);
        }
        return out;
      default:
        return const <(FunctionExpression, _Bound)>[];
    }
  }

  /// 成员读取 `x.name` / `X.name` 的名字 [id] 的取值来源（各带绑定）：导入前缀的顶层
  /// 变量 / getter 与类的 static 成员（[_memberDefinitions]），否则程序里的实例 getter /
  /// extension getter 的返回值（[_callees]）。[id] 不是成员读取的名字时返回 null；追不到
  /// 声明时返回空表（按内容随 target 走，target 作为标识符另外追）。
  List<(AstNode, _Bound)>? _memberValues(SimpleIdentifier id, _Bound bound) {
    final AstNode? parent = id.parent;
    final Expression? target = switch (parent) {
      PrefixedIdentifier() when identical(parent.identifier, id) =>
        parent.prefix,
      PropertyAccess() when identical(parent.propertyName, id) =>
        parent.realTarget,
      _ => null,
    };
    if (target == null) return null;
    if (parent is PrefixedIdentifier) {
      final List<AstNode> defs = _memberDefinitions(parent);
      if (defs.isNotEmpty) {
        return <(AstNode, _Bound)>[for (final AstNode d in defs) (d, bound)];
      }
    }
    return <(AstNode, _Bound)>[
      for (final (AstNode f, _Bound b) in _callees(
        id.name,
        id,
        target,
        bound,
        getter: true,
      ))
        for (final AstNode r in _returnsOf(f)) (r, b),
      for (final Expression init in _instanceFieldInitializers(id))
        (init, bound),
    ];
  }

  /// 实例字段读取 `x.f` 的名字 [id] 经解析树落到树里声明的非 static 字段时，那个字段的初值
  /// （`late final String text = File(path).readAsStringSync()` 这类按需读盘的语料字段：
  /// 字段的隐式 getter 不是函数，[_callees] 找不到，不补这一支就会把读盘的文本判成纯内存
  /// 字符串）。初值里的同类字段（`path`）按类体里的定义继续追到构造调用点。没有初值的字段、
  /// 解析不到元素的给空表（内容随 target 走）。
  List<Expression> _instanceFieldInitializers(SimpleIdentifier id) {
    final CompilationUnit? cu = program.tree.unit(program.unitOf(id).path);
    if (cu == null) return const <Expression>[];
    final Element? e = _sameRange<SimpleIdentifier>(
      cu,
      id.offset,
      id.end,
    )?.element;
    if (e == null) return const <Expression>[];
    final Element field = canonicalElement(e);
    if (field is! FieldElement || field.isStatic) return const <Expression>[];
    final String? path = program.tree.pathOfElement(field);
    final _Unit? u = path == null ? null : program.load(path);
    if (u == null) return const <Expression>[];
    final int? offset = field.firstFragment.nameOffset;
    return <Expression>[
      for (final FieldDeclaration f in _all<FieldDeclaration>(u.cu))
        if (!f.isStatic)
          for (final VariableDeclaration v in f.fields.variables)
            if (v.name.offset == offset) ?v.initializer,
    ];
  }

  /// [n] 外层 `if` / `?:` 的 then 分支条件里的扩展名过滤（`if (name.endsWith('.pbxproj'))`）：
  /// 过滤用的字面量记成候选路径，与 for-in 循环体里的过滤同一口径。
  void _guardPaths(AstNode n, _Origin o) {
    AstNode child = n;
    for (AstNode? p = n.parent; p != null; child = p, p = p.parent) {
      final Expression? condition = switch (p) {
        IfStatement() when identical(child, p.thenStatement) => p.expression,
        IfElement() when identical(child, p.thenElement) => p.expression,
        ConditionalExpression() when identical(child, p.thenExpression) =>
          p.condition,
        _ => null,
      };
      if (condition == null) continue;
      for (final MethodInvocation m in _all<MethodInvocation>(condition)) {
        if (m.methodName.name != 'endsWith') continue;
        for (final StringLiteral s in _all<StringLiteral>(m.argumentList)) {
          if (s is SimpleStringLiteral) {
            _addPath(o, s.value, s, onChain: false);
          }
        }
      }
    }
  }

  /// 按「路径」追 [n]：来源里的字符串字面量都记成候选路径。
  ///
  /// [read] 为真时追的是被读文件的路径：路径经过来源判不了的形参，读出来的内容同样判不了
  /// （[_Origin.unknown]）。外部调用的实参（[read] 为假）只是顺带记路径，不在此列。
  void _path(
    AstNode n,
    _Bound bound,
    int depth,
    _Origin o, {
    bool read = false,
  }) {
    if (depth > 12 || !o.seen.add((n, bound.length, true))) return;
    // 函数值（闭包字面量）不是路径：它被调用时的结果由调用点追（带着那一处实参），闭包体里
    // 的形参不当路径来源。
    if (n is FunctionExpression && n.parent is! FunctionDeclaration) return;
    // 列目录再按扩展名过滤（`dir.listSync().where((f) => f.path.endsWith('.patch'))`）：
    // 元素的扩展名就是过滤条件里的字面量。
    for (final MethodInvocation m in _all<MethodInvocation>(n)) {
      for (final MapEntry<String, SimpleStringLiteral> f
          in (_listedExts(m) ?? const <String, SimpleStringLiteral>{})
              .entries) {
        o.filterExts.add(f.key);
        o.filterLiterals.putIfAbsent(f.value.value, () => _at(f.value));
        _chain(o, f.value.value, <RegexLink?>[...o.trail]);
      }
    }
    for (final StringLiteral s in _all<StringLiteral>(n)) {
      if (s is SimpleStringLiteral) _addPath(o, s.value, s);
      if (s is StringInterpolation) {
        for (final InterpolationElement e in s.elements) {
          if (e is InterpolationString) _addPath(o, e.value, e);
        }
      }
    }
    for (final SimpleIdentifier id in _all<SimpleIdentifier>(n)) {
      final AstNode? parent = id.parent;
      if (parent is MethodInvocation && identical(parent.methodName, id)) {
        for (final (AstNode f, _Bound b) in _callees(
          id.name,
          parent,
          receiverOf(parent),
          bound,
          getter: false,
        )) {
          for (final AstNode r in _returnsOf(f)) {
            _via(
              o,
              _returnLink(id.name, f),
              () => _path(
                r,
                <AstNode, AstNode>{...b, f: parent.argumentList},
                depth + 1,
                o,
                read: read,
              ),
            );
          }
        }
        continue;
      }
      if (_memberValues(id, bound) case final List<(AstNode, _Bound)> values) {
        for (final (AstNode v, _Bound b) in values) {
          _via(o, null, () => _path(v, b, depth + 1, o, read: read));
        }
        continue;
      }
      if (_isMemberName(id)) continue;
      for (final AstNode d in _definitions(id.name, id, bound)) {
        if (d is! FormalParameter) {
          _via(
            o,
            _linkTo(id, d),
            () => _path(d, bound, depth + 1, o, read: read),
          );
        } else if (read && _unknownParams.containsKey(d)) {
          o.unknown = true;
        }
      }
      for (final AstNode f in _functions(id.name, id)) {
        if (!_isGetter(f)) continue;
        for (final AstNode r in _returnsOf(f)) {
          _via(
            o,
            _returnLink(id.name, f),
            () => _path(r, bound, depth + 1, o, read: read),
          );
        }
      }
    }
    for (final ThisExpression t in _all<ThisExpression>(n)) {
      final AstNode? receiver = _thisReceiver(t, bound);
      if (receiver != null) {
        _via(o, null, () => _path(receiver, bound, depth + 1, o, read: read));
      }
    }
  }

  /// [target] 是外部的接收者：没有 target（顶层 / 外部函数），或是追不到定义的名字
  /// （外部类型 `SourceReader.read`、导入的对象、导入前缀）。
  bool _isExternalReceiver(Expression? target, _Bound bound) =>
      target == null ||
      target is SimpleIdentifier &&
          _definitions(target.name, target, bound).isEmpty &&
          _functions(target.name, target).isEmpty;

  bool _isMemberName(SimpleIdentifier id) {
    final AstNode? parent = id.parent;
    return parent is PropertyAccess && identical(parent.propertyName, id) ||
        parent is PrefixedIdentifier && identical(parent.identifier, id) ||
        parent is Label;
  }

  bool _isGetter(AstNode f) =>
      f is MethodDeclaration && f.isGetter ||
      f is FunctionDeclaration && f.isGetter;

  /// [re] 可能的 pattern 文本；追不到正则对象的返回 null。
  List<String>? patternsOf(Expression re, _Bound bound) {
    final List<String> out = <String>[];
    bool resolved = false;
    void walk(Expression e, _Bound bound, int depth) {
      if (depth > 10) return;
      final Expression x = e.unParenthesized;
      final ArgumentList? args = switch (x) {
        InstanceCreationExpression(
          constructorName: ConstructorName(type: NamedType(:final name)),
        )
            when name.lexeme == 'RegExp' =>
          x.argumentList,
        MethodInvocation(
          realTarget: null,
          methodName: SimpleIdentifier(:final name),
        )
            when name == 'RegExp' =>
          x.argumentList,
        _ => null,
      };
      if (args != null && args.arguments.isNotEmpty) {
        resolved = true;
        out.addAll(_strings(args.arguments.first.argumentExpression, bound, 0));
      } else if (x is StringLiteral) {
        // 拿字符串当 Pattern（`'a'.allMatches(s)`、`s.splitMapJoin(',', …)`）：没有组。
        resolved = true;
      } else if (x is SimpleIdentifier) {
        for (final AstNode d in _definitions(x.name, x, bound)) {
          if (d is Expression) walk(d, bound, depth + 1);
        }
        for (final AstNode f in _functions(x.name, x)) {
          if (!_isGetter(f)) continue;
          for (final AstNode r in _returnsOf(f)) {
            if (r is Expression) walk(r, bound, depth + 1);
          }
        }
      } else if (x is PrefixedIdentifier) {
        // 类的 static 成员 / 带前缀导入的顶层变量（`_P.re`、`h.re`）。
        for (final AstNode d in _memberDefinitions(x)) {
          if (d is Expression) walk(d, bound, depth + 1);
        }
      } else if (x is MethodInvocation) {
        // 返回正则的函数（`RegExp _re(String k) => RegExp(…)`）：带着本调用点的实参走进去。
        for (final AstNode f in _functions(
          x.methodName.name,
          x,
          receiverOf(x),
        )) {
          for (final AstNode r in _returnsOf(f)) {
            if (r is Expression) {
              walk(r, <AstNode, AstNode>{
                ...bound,
                f: x.argumentList,
              }, depth + 1);
            }
          }
        }
      } else if (x is ConditionalExpression) {
        walk(x.thenExpression, bound, depth + 1);
        walk(x.elseExpression, bound, depth + 1);
      } else if (x is TypedLiteral) {
        // 正则装在集合里、for-in 逐个取（`for (final RegExp p in <RegExp>[_a, _b])`）：
        // 循环变量的定义是迭代对象，元素逐个追。
        final Iterable<CollectionElement> elements = switch (x) {
          ListLiteral() => x.elements,
          SetOrMapLiteral() => x.elements,
        };
        for (final CollectionElement el in elements) {
          if (el is Expression) walk(el, bound, depth + 1);
          if (el is MapLiteralEntry) walk(el.value, bound, depth + 1);
        }
      }
    }

    walk(re, bound, 0);
    return resolved ? out : null;
  }

  /// 字符串表达式 [e] 可能的取值（最多 32 种）。
  ///
  /// 能证明不含组的片段原样给出：字符串字面量、整数字面量、`RegExp.escape(x)`（文本按
  /// 源码转义后留着，括号不当成组）。集合按元素取（for-in 的循环变量、`xs.join(…)`、
  /// `m['k']`、`m.entries` 的 `.key` / `.value`、`m.forEach((k, v) …)`，[part] 选 map 的
  /// 键或值），正则对象的 `.pattern` 取它的 pattern。其余追不到的片段标上 [_unknown]
  /// （可能含组），与整个正则对象追不到时同一口径。
  List<String> _strings(
    Expression e,
    _Bound bound,
    int depth, [
    _Part part = _Part.all,
  ]) {
    final Expression x = e.unParenthesized;
    String opaque() => _unknown + RegExp.escape('\${${x.toSource()}}');
    List<String> cap(Iterable<String> values) {
      final List<String> all = values.toList();
      if (all.isEmpty) return <String>[opaque()];
      final List<String> kept = all.take(32).toList();
      // 截断不丢「可能含组」：被截掉的里有 [_unknown]，留下的里也要有。
      if (!kept.any((String s) => s.contains(_unknown)) &&
          all.any((String s) => s.contains(_unknown))) {
        kept.add(_unknown);
      }
      return kept;
    }

    if (depth > 16) return <String>[opaque()];
    List<String> sub(Expression y, [_Part p = _Part.all]) =>
        _strings(y, bound, depth + 1, p);
    List<String> product(List<String> a, List<String> b) => cap(<String>[
      for (final String l in a)
        for (final String r in b) l + r,
    ]);
    // 集合元素（map 按 [part] 取键 / 值）；空集合没有取值。
    List<String> elements(Iterable<CollectionElement> els) => els.isEmpty
        ? <String>[]
        : cap(<String>[
            for (final CollectionElement el in els)
              ...switch (el) {
                Expression() => sub(el),
                MapLiteralEntry() => <String>[
                  if (part != _Part.vals) ...sub(el.key),
                  if (part != _Part.keys) ...sub(el.value),
                ],
                SpreadElement() => sub(el.expression, part),
                IfElement() => elements(<CollectionElement>[
                  el.thenElement,
                  ?el.elseElement,
                ]),
                ForElement() => elements(<CollectionElement>[el.body]),
                _ => <String>[opaque()],
              },
          ]);
    // `x.<member>`：map / entry 的键值、正则对象的 pattern；别的追不到。
    List<String>? member(Expression target, String name) => switch (name) {
      'pattern' => patternsOf(target, bound) ?? <String>[opaque()],
      'key' || 'keys' => sub(target, _Part.keys),
      'value' || 'values' => sub(target, _Part.vals),
      'entries' => sub(target, part),
      _ => null,
    };
    return switch (x) {
      SimpleStringLiteral() => <String>[x.value],
      IntegerLiteral() => <String>[x.literal.lexeme],
      StringInterpolation() => x.elements.fold(
        <String>[''],
        (List<String> acc, InterpolationElement el) => product(
          acc,
          el is InterpolationExpression
              ? sub(el.expression)
              : <String>[(el as InterpolationString).value],
        ),
      ),
      AdjacentStrings() => x.strings.fold(<String>[
        '',
      ], (List<String> acc, StringLiteral s) => product(acc, sub(s))),
      BinaryExpression() when x.operator.lexeme == '+' => product(
        sub(x.leftOperand),
        sub(x.rightOperand),
      ),
      BinaryExpression() when x.operator.lexeme == '??' => cap(<String>[
        ...sub(x.leftOperand, part),
        ...sub(x.rightOperand, part),
      ]),
      ConditionalExpression() => cap(<String>[
        ...sub(x.thenExpression, part),
        ...sub(x.elseExpression, part),
      ]),
      PostfixExpression() when x.operator.lexeme == '!' => sub(x.operand, part),
      IndexExpression(:final Expression realTarget) => sub(
        realTarget,
        _Part.vals,
      ),
      ListLiteral() => elements(x.elements),
      SetOrMapLiteral() => elements(x.elements),
      SimpleIdentifier() => cap(<String>[
        for (final AstNode d in _definitions(x.name, x, bound))
          // for-in 循环体里的扩展名过滤（`endsWith`）只是路径来源，不是取值。
          if (d is Expression &&
              !(d is MethodInvocation && d.methodName.name == 'endsWith'))
            ...sub(d, _forEachPart(d, x.name) ?? part),
        for (final AstNode f in _functions(x.name, x))
          if (_isGetter(f))
            for (final AstNode r in _returnsOf(f))
              if (r is Expression) ...sub(r, part),
      ]),
      // 类的 static 常量 / 带前缀导入的顶层常量（`_P.decl`），否则按成员名取。
      PrefixedIdentifier() =>
        _memberDefinitions(x).isNotEmpty
            ? cap(<String>[
                for (final AstNode d in _memberDefinitions(x))
                  if (d is Expression) ...sub(d, part),
              ])
            : member(x.prefix, x.identifier.name) ?? <String>[opaque()],
      PropertyAccess(:final Expression realTarget) =>
        member(realTarget, x.propertyName.name) ?? <String>[opaque()],
      // `RegExp.escape(x)`：结果是转义过的字面文本，不含组。
      MethodInvocation(methodName: SimpleIdentifier(name: 'escape'))
          when switch (chainReceiverOf(x)) {
            SimpleIdentifier(name: 'RegExp') => true,
            _ => false,
          } =>
        <String>[RegExp.escape('\${${x.argumentList.toSource()}}')],
      // 截取 / 去空白 / 改大小写：结果里的字符都出自原串，原串没有 `(` 就不可能有组。
      MethodInvocation(
        methodName: SimpleIdentifier(
          name: 'substring' ||
              'trim' ||
              'trimLeft' ||
              'trimRight' ||
              'toLowerCase' ||
              'toUpperCase',
        ),
        realTarget: final Expression target?,
      ) =>
        () {
          final List<String> from = sub(target);
          return from.any((String v) => v.contains('(') || v.contains(_unknown))
              ? <String>[opaque()]
              : from;
        }(),
      // 字符串替换：接收者、被替换串、替换串都是已知字符串时照算一遍；被替换的是正则
      // （`replaceAll(RegExp(…), …)`）或任一侧追不到，按追不到算。
      MethodInvocation(
        methodName: SimpleIdentifier(name: 'replaceAll' || 'replaceFirst'),
        realTarget: final Expression target?,
      )
          when x.argumentList.arguments.length == 2 =>
        () {
          final Expression from =
              x.argumentList.arguments[0].argumentExpression;
          final Expression to = x.argumentList.arguments[1].argumentExpression;
          final List<String> ts = sub(target);
          final List<String> fs = sub(from);
          final List<String> rs = sub(to);
          if (<String>[
            ...ts,
            ...fs,
            ...rs,
          ].any((String v) => v.contains(_unknown))) {
            return <String>[opaque()];
          }
          return cap(<String>[
            for (final String t in ts)
              for (final String f in fs)
                for (final String r in rs)
                  x.methodName.name == 'replaceAll'
                      ? t.replaceAll(f, r)
                      : t.replaceFirst(f, r),
          ]);
        }(),
      // 集合拼成一段：元素间隔着分隔符（分隔符取第一种取值）。
      MethodInvocation(methodName: SimpleIdentifier(name: 'join')) => () {
        final Expression? target = x.realTarget;
        if (target == null) return <String>[opaque()];
        final List<Argument> args = x.argumentList.arguments;
        final String sep = args.isEmpty
            ? ''
            : sub(args.first.argumentExpression).first;
        return <String>[sub(target).join(sep)];
      }(),
      // 拼 pattern 的函数（`_pat('label')`）：带着本调用点的实参走进返回值。
      MethodInvocation() => cap(<String>[
        for (final AstNode f in _functions(x.methodName.name, x, receiverOf(x)))
          for (final AstNode r in _returnsOf(f))
            if (r is Expression)
              ..._strings(r, <AstNode, AstNode>{
                ...bound,
                f: x.argumentList,
              }, depth + 1),
      ]),
      _ => <String>[opaque()],
    };
  }

  /// [d] 是 `m.forEach((k, v) …)` 的接收者、[name] 是那个闭包的形参时，按形参位置取
  /// map 的键（第 1 个）或值（第 2 个）；其余返回 null。
  static _Part? _forEachPart(AstNode d, String name) {
    final AstNode? call = d.parent;
    if (call is! MethodInvocation ||
        call.methodName.name != 'forEach' ||
        !identical(call.realTarget, d)) {
      return null;
    }
    for (final Argument a in call.argumentList.arguments) {
      final NodeList<FormalParameter>? ps = switch (a.argumentExpression) {
        FunctionExpression(:final FormalParameterList parameters?) =>
          parameters.parameters,
        _ => null,
      };
      if (ps == null || ps.length != 2) continue;
      if (ps[0].name?.lexeme == name) return _Part.keys;
      if (ps[1].name?.lexeme == name) return _Part.vals;
    }
    return null;
  }
}

/// map 取值时取哪一侧：键、值，或两侧都算（不知道取哪侧时）。
enum _Part { all, keys, vals }

/// 正则原文切成词元：转义（`\x`）、字符类（`[...]`，含 `[^...]`）、其余单字符。
/// 括号配对、「锚点后是不是捕获组」都在词元上判，转义的 `\(` 与字符类里的 `(` / `)`
/// 不会被当成组边界。
List<String> regexTokens(String pattern) {
  final List<String> tokens = <String>[];
  int i = 0;
  while (i < pattern.length) {
    final String c = pattern[i];
    if (c == r'\' && i + 1 < pattern.length) {
      tokens.add(pattern.substring(i, i + 2));
      i += 2;
    } else if (c == '[') {
      int j = i + 1;
      if (j < pattern.length && pattern[j] == '^') j++;
      while (j < pattern.length && pattern[j] != ']') {
        if (pattern[j] == r'\') j++;
        j++;
      }
      final int end = j < pattern.length ? j + 1 : pattern.length;
      tokens.add(pattern.substring(i, end));
      i = end;
    } else {
      tokens.add(c);
      i++;
    }
  }
  return tokens;
}

/// [pattern] 里有捕获组（`(` 不跟 `?`，或命名组 `(?<name>`）。
bool hasCaptureGroup(String pattern) {
  final List<String> t = regexTokens(pattern);
  for (int i = 0; i < t.length; i++) {
    if (t[i] != '(') continue;
    if (i + 1 >= t.length || t[i + 1] != '?') return true;
    if (i + 3 < t.length &&
        t[i + 2] == '<' &&
        RegExp('[A-Za-z]').hasMatch(t[i + 3])) {
      return true;
    }
  }
  return false;
}

/// 空白词元。
const Set<String> _spaceTokens = <String>{' ', r'\s', r'\n', r'\t', r'\r'};

/// 锚点与捕获组之间允许隔开的词元（后面可带 `* + ?` 量词）：空白、引号，以及值表达式
/// 开头的前缀运算符 / 左括号。`=\s*'(...)'` 抠的是字符串初值，`label:\s*!\((...)\)`、
/// `tables:\s*\[(...)\]` 抠的是命名实参取值里的表达式 / 列表元素，同样是值。
const Set<String> _gapTokens = <String>{
  ..._spaceTokens,
  "'",
  '"',
  r"\'",
  r'\"',
  '!',
  '-',
  '~',
  r'\(',
  r'\[',
};

const Set<String> _quantifiers = <String>{'*', '+', '?'};

/// 能跨过空白 / 任意字符的词元：组里有它，组才可能装下一段声明体。
bool _spansText(String token) =>
    token == '.' ||
    token == r'\s' ||
    token == r'\S' ||
    token == r'\n' ||
    (token.startsWith('[') &&
        (token.startsWith('[^') ||
            token.contains(r'\s') ||
            token.contains(r'\n')));

/// 命名实参 / map 键的 `:` 前一个词元：标识符字符、`\w`（及其量词）、引号。
bool _labelEnd(List<String> t, int colon) {
  if (colon == 0) return false;
  String prev = t[colon - 1];
  if (_quantifiers.contains(prev) && colon >= 2) prev = t[colon - 2];
  return prev == r'\w' ||
      prev == "'" ||
      prev == '"' ||
      RegExp(r'^[A-Za-z0-9_]$').hasMatch(prev);
}

/// [pattern] 是「抠值」的写法：锚点（可隔 [_gapTokens]）后紧跟一个捕获组。
///
/// - 初值 / 箭头体：锚点是 `=`（不是 `==` / `<=` / `>=` / `!=` / `(?=` / `(?<=` 里的
///   那个）或 `=>`。`=` 至少一侧挨着空白词元（Dart 声明 `x = v` 两边有空格；
///   `bytes=(\d+)` 这类协议文本 `key=value` 不在此列），`=>` 不要求。组里是什么、组后
///   是不是 `;` 都不管。
/// - 命名实参 / map 键：锚点是前面挨着标识符字符 / `\w` / 引号的 `:`（不是 `(?:` 里的
///   那个），`label:\s*([^,]+)`、`'key':\s*(\d+)` 都算。
/// - 花括号体：锚点是 `\{`（或不构成量词的裸 `{`），但 `${` / `\$(?:\{` 是字符串插值，
///   不是体；组里含能跨空白 / 任意字符的成分（`.`、`\s`、`[^...]`、`[\s\S]`）才算，
///   `\{(\w+)\}` 这种占位符不算。
///
/// 组的边界按词元上的括号配对找。
bool capturesValue(String pattern) {
  final List<String> t = regexTokens(pattern);
  for (int i = 0; i < t.length; i++) {
    final bool brace = t[i] == r'\{' || t[i] == '{';
    final bool eq =
        t[i] == '=' &&
        (i == 0 || !const <String>{'<', '>', '!', '=', '?'}.contains(t[i - 1]));
    final bool label =
        t[i] == ':' &&
        !(i >= 2 && t[i - 1] == '?' && t[i - 2] == '(') &&
        _labelEnd(t, i);
    if (!brace && !eq && !label) continue;
    if (brace) {
      int b = i - 1;
      if (b >= 2 && t[b] == ':' && t[b - 1] == '?' && t[b - 2] == '(') b -= 3;
      if (b >= 0 && (t[b] == r'\$' || t[b] == r'$')) continue;
    }
    int j = i + 1;
    bool arrow = false;
    if (eq && j < t.length && t[j] == '>') {
      arrow = true;
      j++;
      if (j < t.length && t[j] == '?') j++;
    }
    final int gapStart = j;
    while (j < t.length &&
        (_gapTokens.contains(t[j]) ||
            (j > gapStart && _quantifiers.contains(t[j])))) {
      j++;
    }
    // `=` 两侧都没有空白（`bytes=(\d+)`、HTML 属性 `on="(...)"`）是 key=value 文本，
    // 不是 Dart 声明。
    final bool spaceBefore =
        i > 0 &&
        (_spaceTokens.contains(t[i - 1]) ||
            (i > 1 &&
                _quantifiers.contains(t[i - 1]) &&
                _spaceTokens.contains(t[i - 2])));
    final bool spaceAfter = t.sublist(gapStart, j).any(_spaceTokens.contains);
    if (eq && !arrow && !spaceBefore && !spaceAfter) continue;
    if (j >= t.length || t[j] != '(') continue;
    if (j + 1 < t.length && t[j + 1] == '?') continue;
    int depth = 0;
    int k = j;
    for (; k < t.length; k++) {
      if (t[k] == '(') depth++;
      if (t[k] == ')' && --depth == 0) break;
    }
    if (eq || label || t.sublist(j + 1, k).any(_spansText)) return true;
  }
  return false;
}
