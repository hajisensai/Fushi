// Writes what derives from the list of heavy commands
// (test_flow/heavy_commands.dart, and test_flow/heavy_dart_test.dart for the
// other ways to start Dart tests):
//
//   dart tool/gen_heavy_commands.dart           (from fushi/)
//   dart tool/gen_heavy_commands.dart --check   exits 1 when one is stale
//
//   * tool/claude_hooks/heavy_commands.json, read by the Claude Code hook
//     require_heavy_lease.mjs and its runner heavy_exec.mjs;
//   * the table between the `heavy-commands` marks of
//     docs/agent/heavy-lease.md.
import 'dart:convert';
import 'dart:io';

import 'test_flow/heavy_budget.dart' show HeavyKind;
import 'test_flow/heavy_commands.dart';
import 'test_flow/heavy_dart_test.dart';

const String kHeavyCommandsJson = 'tool/claude_hooks/heavy_commands.json';
const String kHeavyCommandsDoc = 'docs/agent/heavy-lease.md';
const String _begin =
    '<!-- heavy-commands:begin（由 fushi/tool/gen_heavy_commands.dart 生成，勿手改） -->';
const String _end = '<!-- heavy-commands:end -->';

/// The hook's file: the commands it reroutes, and the scripts it does (one
/// that enters by itself needs no hook).
String heavyCommandsJson() {
  const JsonEncoder encoder = JsonEncoder.withIndent('  ');
  return '${encoder.convert(<String, Object?>{
    'generated': 'by fushi/tool/gen_heavy_commands.dart from fushi/tool/test_flow/heavy_commands.dart',
    'commands': <Object?>[for (final HeavyCommand c in kHeavyCommands)
      if (c.hook) c.toJson()],
    'scripts': <Object?>[for (final HeavyScript s in kHeavyScripts)
      if (s.entry == HeavyScriptEntry.inner && s.kind != null) s.toJson()],
    'known': <String>[for (final HeavyScript s in kHeavyScripts) s.path],
    'dartTests': heavyDartTestsJson(),
    'workspace': kHeavyWorkspaceCommands,
    'endless': <String, Object?>{'tasks': kHeavyEndlessTasks, 'options': kHeavyEndlessOptions},
    'goals': <String, Object?>{for (final MapEntry<String, HeavyGoalTool> e in kHeavyGoalTools.entries) e.key: e.value.toJson()},
    'projects': kHeavyProjectCommands,
    'workspaceScripts': kHeavyWorkspaceScripts.toList()..sort(),
    'clients': kHeavyDartClients.toList()..sort(),
    'self': <Object?>[for (final HeavyScript s in kHeavyScripts)
      if (s.entry == HeavyScriptEntry.self) s.toJson()],
    'guests': <Object?>[for (final HeavyGuestRepo g in kHeavyGuestRepos) g.toJson()],
  })}\n';
}

String _code(List<String> words) =>
    words.isEmpty ? '—' : words.map((String s) => '`$s`').join('、');

String heavyCommandsTable() {
  final StringBuffer out = StringBuffer()
    ..writeln('| 命令 | 记账类别 | 直接敲原命令时 |')
    ..writeln('|---|---|---|');
  for (final HeavyCommand c in kHeavyCommands) {
    final String verbs = c.verbs.isEmpty
        ? (c.firstArg ?? '')
        : c.verbs.join(' / ');
    final List<String> alone = <String>[
      if (c.devVerbs.isNotEmpty)
        '${c.devVerbs.join(' / ')} 不带 ${c.releaseOptions.join(' / ')}',
      if (c.targetedVerbs.isNotEmpty)
        '${c.targetedVerbs.join(' / ')} 带名字过滤且不带 ${c.releaseOptions.first}',
      if (c.targetedOptions.isNotEmpty) '带 ${c.targetedOptions.first} 等定向参数',
    ];
    out.writeln(
      '| `${c.exe.join(' / ')}${verbs.isEmpty ? '' : ' $verbs'}` | ${c.kind.name} | '
      '${!c.hook
          ? '不改写'
          : alone.isEmpty
          ? '改写进调度器'
          : '改写进调度器；${alone.join('、')}的不动'} |',
    );
  }
  for (final HeavyTestForm f in kHeavyTestForms) {
    out.writeln(
      '| `${f.exe} ${f.words.join(' ')}` | ${f.kind.name} | 改写进调度器'
      '${f.isDartTest ? '；换成同参数的 `dart test` 再跑（Flutter 包里会提示改用 `flutter test`）' : ''} |',
    );
  }
  out
    ..writeln(
      '| `dart [run] <文件>$kHeavyTestFileSuffix`（${kHeavyDartClients.where(_namedLikeATest).map((String c) => '`$c`').join('、')} 是工具，不算） '
      '| ${HeavyKind.test.name} | 改写进调度器；原样执行、不记绿 |',
    )
    ..writeln()
    ..writeln(
      '上表的命令站在这些后面也认：包装 ${kHeavyWrappers.keys.map((String w) => '`$w`').join('、')}；'
      '交给 shell 的文本 ${kHeavyShells.entries.map((MapEntry<String, HeavyShell> e) => e.value.text.map((String o) => '`${e.key} $o`').join(' / ')).join('、')}'
      '（${kHeavyShells.entries.where((MapEntry<String, HeavyShell> e) => e.value.reads).map((MapEntry<String, HeavyShell> e) => '`${e.key}`').join('、')} 还认合写的选项 `-xec`、'
      'heredoc、`<<<` 和 `echo … |`）；'
      '以及 `fvm`、命令替换 `\$(…)` 与反引号、PowerShell 的 `(…)` 与 `{…}`。'
      '`dart` 或测试文件的文件名写在变量里的，运行时展开后再判。',
    )
    ..writeln()
    ..writeln('| 脚本 | 怎么进调度器 | 说明 |')
    ..writeln('|---|---|---|');
  const Map<HeavyScriptEntry, String> how = <HeavyScriptEntry, String>{
    HeavyScriptEntry.self: '自己进',
    HeavyScriptEntry.inner: '由外层带进；单独敲时 hook 改写',
    HeavyScriptEntry.elsewhere: '只在没有调度器的地方跑',
  };
  for (final HeavyScript s in kHeavyScripts) {
    if (how[s.entry] case final String h) {
      out.writeln('| `${s.path}` | $h | ${s.why} |');
    }
  }
  out
    ..writeln()
    ..writeln('| 所有项目的本机队列 | 任务（* 为任务名后缀） |')
    ..writeln('|---|---|');
  for (final MapEntry<String, List<String>> e
      in kHeavyWorkspaceCommands.entries) {
    out.writeln(
      '| `${e.key}` | ${e.value.isEmpty ? '直接调用' : e.value.map((String s) => '`$s`').join('、')} |',
    );
  }
  out
    ..writeln()
    ..writeln('其中不会自己结束的（监听、开发服务器、交互界面）不进队列，照原样直接跑。带数字或 `false` 的选项不算。')
    ..writeln()
    ..writeln('| 范围 | 任务名里的词（按 `:`、`-` 切开）或子命令 | 选项 |')
    ..writeln('|---|---|---|');
  for (final String key in <String>{
    ...kHeavyEndlessTasks.keys,
    ...kHeavyEndlessOptions.keys,
    ...kHeavyGoalTools.keys,
  }) {
    final List<String> tasks = <String>[
      ...?kHeavyEndlessTasks[key],
      ...?kHeavyGoalTools[key]?.endless,
    ];
    final List<String> options = kHeavyEndlessOptions[key] ?? const <String>[];
    if (tasks.isEmpty && options.isEmpty) continue;
    final String scope = switch (key) {
      '*' => '全部',
      'script' => '包管理器的脚本',
      _ => '`$key`',
    };
    out.writeln('| $scope | ${_code(tasks)} | ${_code(options)} |');
  }
  out.writeln();
  for (final MapEntry<String, HeavyGoalTool> e in kHeavyGoalTools.entries) {
    if (e.value.idle.isEmpty) continue;
    out.writeln(
      '`${e.key}` 只有 ${_code(e.value.idle)} 这些目标，或带 '
      '${_code(e.value.idleOptions)} 时，不算重活。',
    );
  }
  out
    ..writeln()
    ..writeln(
      '其他检出的本机构建与检查脚本包括 ${kHeavyWorkspaceScripts.map((String s) => '`$s`').join('、')}。',
    )
    ..writeln()
    ..writeln('| 未登记项目可申请上云的命令 | 仍需通过参数、依赖和快照检查 |')
    ..writeln('|---|---|');
  for (final MapEntry<String, List<String>> e
      in kHeavyProjectCommands.entries) {
    out.writeln(
      '| `${e.key}` | ${e.value.isEmpty ? '测试' : e.value.map((String s) => '`$s`').join('、')} |',
    );
  }
  out
    ..writeln()
    ..writeln('| 可上云的外部仓库 | 登记的命令 | 认仓库的标志文件 |')
    ..writeln('|---|---|---|');
  for (final HeavyGuestRepo g in kHeavyGuestRepos) {
    final List<String> commands = <String>[
      if (g.cargo.isNotEmpty) '`cargo ${g.cargo.join(' / ')}`（带名字过滤的也算）',
      for (final String s in g.scripts) '`node $s`',
      for (final String v in g.dart) '`dart $v`',
      for (final String s in g.npm) '`npm run $s`',
    ];
    out.writeln(
      '| ${g.id} | ${commands.join('、')} | '
      '${g.markers.map((String m) => '`$m`').join('、')} |',
    );
  }
  return out.toString();
}

bool _namedLikeATest(String file) => file.endsWith(kHeavyTestFileSuffix);

/// [doc] with the table between its marks current.
String heavyCommandsDoc(String doc) {
  final int from = doc.indexOf(_begin);
  final int to = doc.indexOf(_end);
  if (from < 0 || to < from) {
    throw StateError('$kHeavyCommandsDoc has no $_begin ... $_end');
  }
  return '${doc.substring(0, from + _begin.length)}\n\n'
      '${heavyCommandsTable()}\n${doc.substring(to)}';
}

void main(List<String> args) {
  final String repo = File.fromUri(Platform.script).parent.parent.parent.path;
  final File doc = File('$repo/$kHeavyCommandsDoc');
  final Map<File, String> want = <File, String>{
    File('$repo/$kHeavyCommandsJson'): heavyCommandsJson(),
    doc: heavyCommandsDoc(doc.readAsStringSync()),
  };
  bool stale = false;
  want.forEach((File f, String text) {
    if (f.existsSync() && f.readAsStringSync() == text) return;
    stale = true;
    if (args.contains('--check')) {
      stderr.writeln('stale: ${f.path}');
    } else {
      f.writeAsStringSync(text);
      stdout.writeln('wrote ${f.path}');
    }
  });
  if (stale && args.contains('--check')) exitCode = 1;
}
