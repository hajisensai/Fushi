import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/error/error.dart';
// 分析服务器过滤插件诊断用的就是这个类（analysis_server_plugin 的
// plugin_server.dart：`IgnoreInfo.forDart(unit, content).ignored(...)`）。门用同
// 一个解析器，不另写一份正则去猜它认哪些写法。
// ignore: implementation_imports
import 'package:analyzer/src/ignore_comments/ignore_info.dart';

import '../ratchet.dart';
import 'repo_checks.dart';

/// `// ignore: type=<类型>` 能按类型整批压掉的诊断类型名（与 analyzer 的
/// `IgnoredDiagnosticType` 同一张对应表）；不能按类型压的返回 null。
String? _ignorableTypeName(DiagnosticType type) => switch (type) {
  DiagnosticType.HINT => 'hint',
  DiagnosticType.LINT => 'lint',
  DiagnosticType.STATIC_WARNING => 'warning',
  _ => null,
};

/// 能把插件诊断整批压掉的 `type=` 取值：从各规则的诊断 code 现算。
Set<String> pluginIgnorableTypes(List<RatchetedRule> rules) => <String>{
  for (final RatchetedRule rule in rules)
    for (final DiagnosticCode code in rule.diagnosticCodes)
      ?_ignorableTypeName(code.type),
};

/// 一个作用域内的源文件里，能压掉插件诊断的 ignore 注释，每处一句话。
///
/// 规则的放行只有账本一条路。`// ignore:` / `// ignore_for_file:` 是另一条不经过
/// 账本的路——分析服务器会照着它丢掉插件诊断，analyze 零诊断，门的额度比较也
/// 看不见。三种写法都拒：
/// - `fushi_lints/<任何名字>`（插件诊断的正式写法）；
/// - 不带插件前缀、但名字是插件的诊断名；
/// - `type=lint` 这类按类型整批压的（[ignorableTypes]）：它不点名，却连插件的
///   诊断一起压掉。要压别的 lint 就写出那条 lint 的名字。
///
/// [repoPath] 只用于报告；[codeNames] 见 [pluginCodeNames]。
List<String> suppressionProblems(
  String repoPath,
  String content, {
  required Set<String> codeNames,
  required Set<String> ignorableTypes,
}) {
  // IgnoreInfo 只认含 `ignore:` / `ignore_for_file:` 的注释；没有这个词就不用解析。
  if (!content.contains('ignore')) return <String>[];
  final ParseStringResult parsed = parseString(
    content: content,
    path: repoPath,
    throwIfDiagnostics: false,
  );
  final IgnoreInfo info = IgnoreInfo.forDart(parsed.unit, content);
  final List<String> problems = <String>[];
  void check(IgnoredElement element, String form) {
    final (int offset, String? what) = switch (element) {
      IgnoredDiagnosticName(:final int offset, :final String name) => (
        offset,
        element.pluginName == pluginName
            ? '$pluginName/$name'
            : codeNames.contains(name)
            ? name
            : null,
      ),
      IgnoredDiagnosticType(:final int offset, :final String type) => (
        offset,
        ignorableTypes.contains(type) ? 'type=$type' : null,
      ),
      IgnoredDiagnosticComment(:final int offset) => (offset, null),
    };
    if (what == null) return;
    final int line = parsed.lineInfo.getLocation(offset).lineNumber;
    problems.add(
      '$repoPath:$line: `// $form: $what` 会压掉 $pluginName 的诊断——规则不许用 '
      'ignore 注释绕过，现存违规只进账本的豁免表'
      '${what.startsWith('type=') ? '；要压别的 lint 请写出它的名字' : ''}',
    );
  }

  for (final IgnoredElement element in info.ignoredForFile) {
    check(element, 'ignore_for_file');
  }
  for (final List<IgnoredElement> elements in info.ignoredOnLine.values) {
    for (final IgnoredElement element in elements) {
      check(element, 'ignore');
    }
  }
  return problems;
}
