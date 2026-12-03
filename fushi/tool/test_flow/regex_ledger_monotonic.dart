// 正则抠 Dart 源码守卫（fushi/test/build/regex_declaration_body_guard_test.dart）的两张表
// ——账本 `regexDartSourceCaptureLedger` 与豁免表 `_notDartSource`——相对基线「只随判据
// 收紧而升」（#4830 第六、七审）。
//
//   cd fushi && dart run tool/test_flow/regex_ledger_monotonic.dart <基线提交> [--head <提交>]
//
// 基线：PR 传 base 分支的提交（github.event.pull_request.base.sha），推 develop / main
// 传推送前的尖端（github.event.before），本机 pre_push_check 传与上游的 merge-base。实际
// 比较点取 `git merge-base <基线> HEAD`：PR 的 HEAD 是合并提交，比的就是 PR 带来的改动；
// push 比的是 before..after（强推时退回两者的共同祖先）。表取提交里的版本
// （`git show`），扫描的是工作树（CI 上就是 HEAD）。要全历史：浅克隆、没有基线提交、
// 基线全 0 一律判红，不放行。
//
// 为什么不在守卫测试里比：守卫跑在 dist worker 的工作树快照与 PR CI 的浅克隆上，拿不到
// 基线；守卫只管「表 == 现状」，这里在 history-guard.yml 的全历史 job 里跑。
//
// 规则：
// 1. HEAD 侧的表按严格形状读（[readLedger] / [readExemptions] 的 strict）：找不到变量、
//    字面量里有展开 / 集合 if / for、键不是单个字符串字面量、值不是整数字面量（豁免表是
//    `(字符串, 整数)` 记录）一律红——表的处数只能是字面量，不能换个写法躲过比较。基线侧
//    宽松读（读不懂的条目跳过）。
// 2. 表里有上调（新键或处数变大）时，在同一棵树（HEAD）上用基线版判据与 HEAD 版判据各扫
//    一遍：只有 HEAD 判据数出来比基线判据多的那部分上调放行（判据收紧带来的）；基线判据在
//    HEAD 树上也数得出来的上调（代码引入的）判红。没有上调不扫。判据 = 扫描器
//    `fushi/test/helpers/dart_source_regex_scan.dart` 及它相对 import 的全部文件（按语法树
//    取闭包），各取对应提交的版本放进 `fushi/.dart_tool/regex_ledger_monotonic/` 下的临时
//    目录、按同一个包解析运行，全树循环、计数与豁免判定都在判据文件里
//    （regexCapturesUnderTest 等），两版一起比。
import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';

/// 账本所在文件（仓库相对路径）。
const String ledgerFile =
    'fushi/test/build/regex_dart_source_capture_ledger.dart';

/// 豁免表 `_notDartSource` 所在文件（守卫本身，仓库相对路径）。
const String guardFile =
    'fushi/test/build/regex_declaration_body_guard_test.dart';

/// 判据的入口文件（仓库相对路径）；判据是它与它相对 import 的闭包。
const String judgeEntry = 'fushi/test/helpers/dart_source_regex_scan.dart';

/// 一张表读出来的条目与（严格读时）形状问题。
typedef TableRead = ({Map<String, int> table, List<String> problems});

/// 两版判据各自在同一棵树上数出来的、两张表形状的计数。
typedef JudgeTally = ({Map<String, int> ledger, Map<String, int> exemptable});

/// 账本源码里 `regexDartSourceCaptureLedger` 的条目。[strict] 时形状不对的都记成问题。
TableRead readLedger(String? source, {required bool strict}) {
  final Map<String, int> out = <String, int>{};
  final List<String> problems = <String>[];
  final List<MapLiteralEntry>? entries = _entriesOf(
    source,
    'regexDartSourceCaptureLedger',
    '账本',
    problems,
  );
  for (final MapLiteralEntry e in entries ?? const <MapLiteralEntry>[]) {
    final String? key = _stringKey(e.key);
    final Expression v = e.value;
    if (key == null || v is! IntegerLiteral || v.value == null) {
      problems.add('账本的条目 `${e.toSource()}`：键要是单个字符串字面量、值要是整数字面量');
      continue;
    }
    _put(out, key, v.value!, '账本', problems);
  }
  return (table: out, problems: strict ? problems : const <String>[]);
}

/// 守卫源码里 `_notDartSource` 的「文件 ⟂ 正则 → 处数」。值是 `(语料, 处数)` 记录；宽松读时
/// 旧格式（值只是语料说明字符串）按 1 处算。[strict] 时形状不对的都记成问题。
TableRead readExemptions(String? source, {required bool strict}) {
  final Map<String, int> out = <String, int>{};
  final List<String> problems = <String>[];
  final List<MapLiteralEntry>? files = _entriesOf(
    source,
    '_notDartSource',
    '豁免表',
    problems,
  );
  for (final MapLiteralEntry f in files ?? const <MapLiteralEntry>[]) {
    final String? file = _stringKey(f.key);
    final Expression inner = f.value;
    if (file == null || inner is! SetOrMapLiteral) {
      problems.add('豁免表的条目 `${_short(f)}`：键要是单个字符串字面量、值要是「正则 → (语料, 处数)」的字面量');
      continue;
    }
    for (final CollectionElement p in inner.elements) {
      if (p is! MapLiteralEntry) {
        problems.add('豁免表 $file 里有展开 / 集合 if / for：`${p.toSource()}`');
        continue;
      }
      final String? pattern = _stringKey(p.key);
      final int? count = switch (p.value) {
        RecordLiteral(
          fields: [
            StringLiteral(:final String? stringValue),
            IntegerLiteral(:final int? value),
          ],
        )
            when stringValue != null =>
          value,
        StringLiteral(:final String? stringValue)
            when !strict && stringValue != null =>
          1,
        _ => null,
      };
      if (pattern == null || count == null) {
        problems.add(
          '豁免表 $file 的条目 `${_short(p)}`：键要是单个字符串字面量、值要是'
          '（字符串字面量, 整数字面量）记录',
        );
        continue;
      }
      _put(out, '$file ⟂ $pattern', count, '豁免表', problems);
    }
  }
  return (table: out, problems: strict ? problems : const <String>[]);
}

/// [now] 里比 [was] 大的键 →（基线处数, 现在处数）。
Map<String, (int, int)> raisesOf(Map<String, int> was, Map<String, int> now) =>
    <String, (int, int)>{
      for (final MapEntry<String, int> e in now.entries)
        if (e.value > (was[e.key] ?? 0)) e.key: (was[e.key] ?? 0, e.value),
    };

/// 上调的归因：键 k 最多可以升到「基线处数 + max(0, HEAD 判据数 − 基线判据数)」，超出的
/// 那部分是基线判据在同一棵树上也数得出来的（代码引入的），判红。
List<String> attributionProblems({
  required String table,
  required Map<String, (int, int)> raises,
  required Map<String, int> baseJudge,
  required Map<String, int> headJudge,
}) => <String>[
  for (final MapEntry<String, (int, int)> r in raises.entries)
    if (r.value.$2 >
        r.value.$1 +
            _positive((headJudge[r.key] ?? 0) - (baseJudge[r.key] ?? 0)))
      '$table 的 ${r.key} ${r.value.$1} → ${r.value.$2}：在同一棵树上基线判据数出 '
          '${baseJudge[r.key] ?? 0}、HEAD 判据数出 ${headJudge[r.key] ?? 0}，判据收紧只'
          '解释得了 ${_positive((headJudge[r.key] ?? 0) - (baseJudge[r.key] ?? 0))} 处上调。'
          '代码引入的正则捕获改走语法树（dart_decl_ast.dart），不许往表里加',
];

int _positive(int n) => n > 0 ? n : 0;

void _put(
  Map<String, int> out,
  String key,
  int value,
  String table,
  List<String> problems,
) {
  if (out.containsKey(key)) problems.add('$table 的 $key 出现了不止一次');
  out[key] = value;
}

String _short(AstNode n) {
  final String s = n.toSource();
  return s.length > 120 ? '${s.substring(0, 117)}...' : s;
}

/// 单个字符串字面量（不是相邻拼接、不带插值）的值，否则 null。
String? _stringKey(Expression e) => e is SimpleStringLiteral ? e.value : null;

/// 顶层变量 [variable] 的 map 字面量条目；找不到或字面量里有非条目元素时记问题（返回
/// 能读出的条目，变量缺失为 null）。
List<MapLiteralEntry>? _entriesOf(
  String? source,
  String variable,
  String table,
  List<String> problems,
) {
  if (source == null) {
    problems.add('$table 所在文件不存在');
    return null;
  }
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  for (final CompilationUnitMember d in unit.declarations) {
    if (d is! TopLevelVariableDeclaration) continue;
    for (final VariableDeclaration v in d.variables.variables) {
      if (v.name.lexeme != variable) continue;
      final Expression? init = v.initializer;
      if (init is! SetOrMapLiteral) {
        problems.add('$table 的 $variable 不是 map 字面量');
        return null;
      }
      final List<MapLiteralEntry> out = <MapLiteralEntry>[];
      for (final CollectionElement e in init.elements) {
        if (e is MapLiteralEntry) {
          out.add(e);
        } else {
          problems.add('$table 里有展开 / 集合 if / for：`${_short(e)}`');
        }
      }
      return out;
    }
  }
  problems.add('找不到 $table 的顶层变量 $variable（改名了就把本脚本一起改）');
  return null;
}

/// 判据（[judgeEntry] 及它相对 import / export / part 的文件）在 [show] 读到的那一版里
/// 的全部文件：仓库相对路径 → 原文。
Map<String, String> judgeClosure(String? Function(String path) show) {
  final Map<String, String> out = <String, String>{};
  final List<String> todo = <String>[judgeEntry];
  while (todo.isNotEmpty) {
    final String path = todo.removeLast();
    if (out.containsKey(path)) continue;
    final String? text = show(path);
    if (text == null) throw StateError('判据文件 $path 读不到');
    out[path] = text;
    final CompilationUnit unit = parseString(
      content: text,
      throwIfDiagnostics: false,
    ).unit;
    for (final Directive d in unit.directives) {
      final String? uri = switch (d) {
        UriBasedDirective(:final StringLiteral uri) => uri.stringValue,
        _ => null,
      };
      if (uri == null || uri.contains(':')) continue;
      todo.add(_join(path, uri));
    }
  }
  return out;
}

/// 判据源码是否带稳定入口（[regexCapturesUnderTest] 一族，#4830 起）。
bool hasStableEntry(String judgeSource) {
  final Set<String> names = <String>{
    for (final CompilationUnitMember d in parseString(
      content: judgeSource,
      throwIfDiagnostics: false,
    ).unit.declarations)
      if (d is FunctionDeclaration) d.name.lexeme,
  };
  return names.containsAll(<String>[
    'regexCapturesUnderTest',
    'regexLedgerCounts',
    'regexExemptableCounts',
  ]);
}

String _join(String from, String rel) {
  final List<String> parts = from.split('/')..removeLast();
  for (final String seg in rel.split('/')) {
    if (seg == '..') {
      parts.removeLast();
    } else if (seg != '.') {
      parts.add(seg);
    }
  }
  return parts.join('/');
}

const String _tallyMarker = 'REGEX_LEDGER_TALLY ';

const String _stableDriver =
    '''
import 'dart:convert';
import 'dart:io';

import '$judgeEntry';

Future<void> main(List<String> args) async {
  final Map<String, List<RegexCapture>> found =
      await regexCapturesUnderTest(args.single);
  stdout.writeln('$_tallyMarker\${jsonEncode(<String, Object>{
    'ledger': regexLedgerCounts(found),
    'exemptable': regexExemptableCounts(found),
  })}');
}
''';

// 临时兼容层：基线判据早于稳定入口（#4830 合入 develop 之前的版本，没有
// regexCapturesUnderTest、扫描器是逐文件的 dartSourceRegexCaptures(源码, path:)）。照那一版
// 守卫的全树循环复刻计数（只扫 test/、跳过守卫与扫描器自身、值捕获不分是否已证明）。
// 影响范围：基线落在 #4830 合入之前的分支。清理条件：#4830 合入 develop 后，没有开着的 PR
// 的 merge-base 早于它时删掉这一段与 [hasStableEntry] 的分流。
const String _legacyDriver =
    '''
import 'dart:convert';
import 'dart:io';

import '$judgeEntry';

void main() {
  const Set<String> self = <String>{
    'test/build/regex_declaration_body_guard_test.dart',
    'test/helpers/dart_source_regex_scan.dart',
  };
  final Map<String, int> ledger = <String, int>{};
  final Map<String, int> exemptable = <String, int>{};
  for (final FileSystemEntity e in Directory('test').listSync(recursive: true)) {
    if (e is! File || !e.path.endsWith('.dart')) continue;
    final String path = e.path.replaceAll(r'\\', '/');
    if (self.contains(path)) continue;
    final List<RegexCapture> hits =
        dartSourceRegexCaptures(e.readAsStringSync(), path: path);
    final int n = hits.where((RegexCapture c) => !c.valueCapture).length;
    if (n > 0) ledger[path] = n;
    for (final RegexCapture c in hits) {
      if (!c.valueCapture) continue;
      for (final String p in c.patterns.toSet()) {
        exemptable['\$path ⟂ \$p'] = (exemptable['\$path ⟂ \$p'] ?? 0) + 1;
      }
    }
  }
  stdout.writeln('$_tallyMarker\${jsonEncode(<String, Object>{
    'ledger': ledger,
    'exemptable': exemptable,
  })}');
}
''';

Future<void> main(List<String> args) async {
  // `--head <提交>`：表与 HEAD 版判据取那个提交（默认 HEAD）；扫描的仍是工作树。只供
  // 不动工作树地核验变异（判据 / 表的改动不改变被扫的 test/ 树时）。
  final int headFlag = args.indexOf('--head');
  final String head = headFlag >= 0 && headFlag + 1 < args.length
      ? args[headFlag + 1]
      : 'HEAD';
  final List<String> positional = <String>[
    for (int i = 0; i < args.length; i++)
      if (i != headFlag && i != headFlag + 1 || headFlag < 0) args[i],
  ];
  if (positional.length != 1 || positional.single.trim().isEmpty) {
    _fail(
      '用法：cd fushi && dart run tool/test_flow/regex_ledger_monotonic.dart <基线提交> '
      '[--head <提交>]（CI：PR 的 base.sha / push 的 before；本机：与上游的 merge-base）',
    );
  }
  final String requested = positional.single.trim();
  if (RegExp(r'^0+$').hasMatch(requested)) {
    _fail(
      '基线是全 0（新建分支的第一次推送）：没有可比的基线，不放行。'
      '先把分支推上去、再走 PR，或给出一个真实的基线提交。',
    );
  }
  final ProcessResult top = _git(<String>[
    'rev-parse',
    '--show-toplevel',
  ], Directory.current.path);
  if (top.exitCode != 0) _fail('不在 git 仓库里：${top.stderr}');
  final String root = '${top.stdout}'.trim();
  final ProcessResult known = _git(<String>[
    'cat-file',
    '-e',
    '$requested^{commit}',
  ], root);
  final ProcessResult mb = known.exitCode == 0
      ? _git(<String>['merge-base', requested, head], root)
      : known;
  if (mb.exitCode != 0) {
    _fail(
      '拿不到基线 $requested 与 HEAD 的共同祖先（${'${mb.stderr}'.trim()}）。'
      '这道检查要全历史：先 `git fetch origin develop`；浅克隆先补全历史'
      '（CI 的 checkout 要 fetch-depth: 0）。',
    );
  }
  final String base = '${mb.stdout}'.trim();
  String? at(String rev, String path) {
    final ProcessResult r = _git(<String>['show', '$rev:$path'], root);
    return r.exitCode == 0 ? '${r.stdout}' : null;
  }

  final String range = '${base.substring(0, 10)}..$head';
  final TableRead ledger = readLedger(at(head, ledgerFile), strict: true);
  final TableRead exemptions = readExemptions(
    at(head, guardFile),
    strict: true,
  );
  final List<String> shape = <String>[
    ...ledger.problems,
    ...exemptions.problems,
  ];
  if (shape.isNotEmpty) {
    _report('$range 的表形状不对（处数只能是字面量）', shape);
  }
  final Map<String, (int, int)> ledgerRaises = raisesOf(
    readLedger(at(base, ledgerFile), strict: false).table,
    ledger.table,
  );
  final Map<String, (int, int)> exemptionRaises = raisesOf(
    readExemptions(at(base, guardFile), strict: false).table,
    exemptions.table,
  );
  if (ledgerRaises.isEmpty && exemptionRaises.isEmpty) {
    stdout.writeln('regex_ledger_monotonic：$range 账本 / 豁免表没有上调');
    return;
  }
  stdout.writeln(
    'regex_ledger_monotonic：$range 有 '
    '${ledgerRaises.length + exemptionRaises.length} 处上调，用两版判据各扫一遍 HEAD 树归因',
  );
  final String fushi = '$root/fushi';
  final Directory work = Directory(
    '$fushi/.dart_tool/regex_ledger_monotonic/$pid',
  );
  try {
    final JudgeTally baseTally = await _runJudge(
      'base',
      (String path) => at(base, path),
      work,
      root,
    );
    final JudgeTally headTally = await _runJudge(
      'HEAD',
      (String path) => at(head, path),
      work,
      root,
    );
    final List<String> problems = <String>[
      ...attributionProblems(
        table: '账本',
        raises: ledgerRaises,
        baseJudge: baseTally.ledger,
        headJudge: headTally.ledger,
      ),
      ...attributionProblems(
        table: '_notDartSource',
        raises: exemptionRaises,
        baseJudge: baseTally.exemptable,
        headJudge: headTally.exemptable,
      ),
    ];
    if (problems.isNotEmpty) {
      _report('$range 有代码引入的上调', problems);
    }
    stdout.writeln('regex_ledger_monotonic：$range 的上调都由判据收紧带来');
  } finally {
    if (work.existsSync()) work.deleteSync(recursive: true);
  }
}

/// 把 [show] 那一版的判据放进 [work]/[label]，按同一个包解析，在工作树上全树扫一遍。
Future<JudgeTally> _runJudge(
  String label,
  String? Function(String path) show,
  Directory work,
  String root,
) async {
  final Map<String, String> files = judgeClosure(show);
  final Directory dir = Directory('${work.path}/${label.toLowerCase()}');
  for (final MapEntry<String, String> f in files.entries) {
    File('${dir.path}/${f.key}')
      ..createSync(recursive: true)
      ..writeAsStringSync(f.value);
  }
  final bool stable = hasStableEntry(files[judgeEntry]!);
  final File driver = File('${dir.path}/driver.dart')
    ..writeAsStringSync(stable ? _stableDriver : _legacyDriver);
  final Stopwatch watch = Stopwatch()..start();
  final ProcessResult r = Process.runSync(
    Platform.resolvedExecutable,
    <String>[
      '--packages=$root/.dart_tool/package_config.json',
      driver.path,
      '$root/fushi',
    ],
    workingDirectory: '$root/fushi',
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  watch.stop();
  stdout.writeln(
    'regex_ledger_monotonic：$label 判据（${stable ? '稳定入口' : '旧版兼容'}）'
    '全树扫描 ${(watch.elapsedMilliseconds / 1000).toStringAsFixed(1)} s',
  );
  final String? line = '${r.stdout}'
      .split('\n')
      .map((String l) => l.trim())
      .where((String l) => l.startsWith(_tallyMarker))
      .lastOrNull;
  if (r.exitCode != 0 || line == null) {
    _fail('$label 判据跑不起来（exit ${r.exitCode}）：\n${r.stdout}\n${r.stderr}');
  }
  final Object? json = jsonDecode(line.substring(_tallyMarker.length));
  Map<String, int> counts(String key) {
    final Object? m = json is Map<String, Object?> ? json[key] : null;
    if (m is! Map<String, Object?>) _fail('$label 判据的输出缺 $key：$line');
    return <String, int>{
      for (final MapEntry<String, Object?> e in m.entries)
        if (e.value case final int n) e.key: n,
    };
  }

  return (ledger: counts('ledger'), exemptable: counts('exemptable'));
}

// 表里有中文：按 UTF-8 读 git 的输出，不用系统代码页（Windows 上是 GBK 一类，读坏了
// 语法树取不到条目，两边都成空表、上调就漏过去）。
ProcessResult _git(List<String> args, String root) => Process.runSync(
  'git',
  args,
  workingDirectory: root,
  stdoutEncoding: utf8,
  stderrEncoding: utf8,
);

Never _report(String title, List<String> problems) {
  stderr.writeln('regex_ledger_monotonic：$title（${problems.length} 处）');
  problems.forEach(stderr.writeln);
  exit(1);
}

Never _fail(String message) {
  stderr.writeln('regex_ledger_monotonic：$message');
  exit(2);
}
