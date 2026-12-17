// tests-for-changes: .github/actions/**
// tests-for-changes: .github/workflows/**

import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/ci_workflows.dart' as ci;

/// 根 pubspec 用 path override 把打过补丁的第三方包指到 `.dart_tool/fushi_patched/`
/// 下的链接，链接由 `bash ci/apply-patches.sh`（fushi/tool/patched_pub.dart）建。
/// 所以 workspace 里**任何会解析依赖的命令**之前都必须先跑它：缺了解析直接报
/// 「找不到 path 依赖」，跑在后面则是旧机制的顺序（补丁在 pub get 之后打进全局
/// pub cache）。
///
/// 「会解析」不只是显式的 `pub get`：`pub upgrade|downgrade|deps|outdated|add|remove|run`
/// 同样先解析，`flutter test|build|analyze|run|drive` 不带 `--no-pub` 时先隐式 pub get，
/// `dart run|test|build` 先查解析是否最新、过期就自己解析，melos 的命令（含
/// `dart run melos ...`）读 workspace 之前先解析。
///
/// 这里逐个 CI job 核对顺序：本地 composite action（`uses: ./.github/actions/<名>`）
/// 展开成它自己的步骤；`run:` 里调起的仓库内脚本（`bash|sh|source x.sh`、
/// `pwsh|powershell [-File] x.ps1`、`./x.sh`）就地展开、递归往里看；带 `if:` 的备补丁
/// 步骤只对同一条件下的后续步骤算数（条件不成立时它被跳过）。边界：经 Dart / Python
/// 工具、变量拼出的路径、make 调起的脚本不往里看。每个真实 job 再做两种变异（拿掉
/// 备补丁、给备补丁加一个别的条件），确认它真的会红。最后核对各本地入口的顺序。
void main() {
  /// 测试 cwd 恒为 `fushi/`。
  final String root = Directory.current.parent.path;

  String read(String rel) =>
      File('$root/$rel').readAsStringSync().replaceAll('\r\n', '\n');

  String? repoFile(String rel) {
    final File f = File('$root/$rel');
    return f.existsSync()
        ? f.readAsStringSync().replaceAll('\r\n', '\n')
        : null;
  }

  Map<String, List<CiStep>> actions() => <String, List<CiStep>>{
    for (final Directory d in Directory(
      '$root/.github/actions',
    ).listSync().whereType<Directory>())
      if (File('${d.path}/action.yml').existsSync())
        './.github/actions/${d.path.replaceAll(r'\', '/').split('/').last}':
            actionSteps(File('${d.path}/action.yml').readAsStringSync()),
  };

  group('解析器自检', () {
    test('隐式解析：pub 各子命令、flutter 不带 --no-pub、dart run/test/build、melos 都算', () {
      for (final String cmd in <String>[
        'flutter pub get',
        'dart pub get',
        'flutter pub upgrade',
        'flutter pub deps --style=compact',
        'dart pub outdated',
        'flutter pub downgrade',
        'flutter test test/a_test.dart',
        'flutter build windows --release',
        'flutter analyze',
        'flutter run -d windows',
        'dart run slang',
        'dart test',
        'dart build cli --target x.dart',
        'dart run melos bootstrap',
        'melos exec -- "dart analyze"',
        'cd fushi && flutter \\\n  test test/x_test.dart',
        // 合并写的 shell 选项（-lc / -ec）后面的单引号串也是要执行的命令。
        "bash -lc 'cd fushi && flutter pub get'",
        "sh -ec 'dart test'",
      ]) {
        expect(firstResolve(cmd), isNotNull, reason: cmd);
      }
      for (final String cmd in <String>[
        'flutter analyze --no-pub',
        'flutter test --no-pub test/a_test.dart',
        'flutter \\\n  test \\\n  --no-pub',
        'dart analyze --fatal-infos',
        'dart format --set-exit-if-changed .',
        'dart fushi/tool/patched_pub.dart sync',
        'dart pub global activate melos',
        'true # flutter build',
        'echo "::error::flutter build ipa produced no .ipa"',
        'bash tool/pub_get_standalone.sh --enforce-lockfile',
      ]) {
        expect(firstResolve(cmd), isNull, reason: cmd);
      }
    });

    test('同 job 先 apply 后解析算对；反过来、缺失、藏在 action / 脚本里、条件不同都算错', () {
      const String wf = '''
jobs:
  good:
    runs-on: x
    steps:
      - uses: actions/checkout@v4
      - name: flutter test (name lines are not commands)
        run: bash ci/apply-patches.sh
      - name: get
        working-directory: fushi
        run: flutter pub get
  bundle:
    runs-on: x
    steps:
      - run: bash packages/fushi_server/tool/build_linux_bundle.sh prepare
      - run: |
          cd packages/fushi_p2p
          dart test
  winbundle:
    runs-on: x
    steps:
      - shell: pwsh
        run: ./packages/fushi_server/tool/build_windows_bundle.ps1 prepare
      - run: dart build cli --target a.dart
  late:
    runs-on: x
    steps:
      # bash ci/apply-patches.sh in a comment does not count
      - run: flutter pub get
      - run: bash ci/apply-patches.sh
  implicit:
    runs-on: x
    steps:
      - run: flutter analyze
      - run: bash ci/apply-patches.sh
  deps:
    runs-on: x
    steps:
      - run: flutter pub deps --style=compact
      - run: bash ci/apply-patches.sh
  nopub:
    runs-on: x
    steps:
      - run: flutter analyze --no-pub
  viaaction:
    runs-on: x
    steps:
      - uses: ./.github/actions/resolves
      - run: bash ci/apply-patches.sh
  actionapplies:
    runs-on: x
    steps:
      - uses: ./.github/actions/applies
      - run: flutter test
  conditional:
    runs-on: x
    steps:
      - if: github.event_name == 'push'
        run: bash ci/apply-patches.sh
      - run: flutter pub get
  samecondition:
    runs-on: x
    steps:
      - if: steps.c.outputs.go == 'true'
        run: bash ci/apply-patches.sh
      - if: steps.c.outputs.go == 'true'
        run: flutter pub get
  conditionalaction:
    runs-on: x
    steps:
      - uses: ./.github/actions/applies
        if: runner.os == 'Linux'
      - run: flutter test
  viascript:
    runs-on: x
    steps:
      - run: bash tool/ci/resolve.sh
      - run: bash ci/apply-patches.sh
  viascriptwd:
    runs-on: x
    steps:
      - working-directory: fushi
        run: pwsh -NoProfile -File ../tool/ci/nested.ps1
      - run: bash ci/apply-patches.sh
  scriptapplies:
    runs-on: x
    steps:
      - run: ./tool/ci/prepare.sh
      - run: flutter test
  missing:
    runs-on: x
    steps:
      - run: |
          dart pub get
          dart test
  melos:
    runs-on: x
    steps:
      - run: dart run melos bootstrap
  standalone:
    runs-on: x
    steps:
      - run: bash tool/pub_get_standalone.sh --enforce-lockfile
''';
      final Map<String, List<CiStep>> fake = <String, List<CiStep>>{
        './.github/actions/resolves': actionSteps('''
runs:
  using: composite
  steps:
    - shell: bash
      run: dart run tool/x.dart
'''),
        './.github/actions/applies': actionSteps('''
runs:
  using: composite
  steps:
    - shell: bash
      run: |
        bash ci/apply-patches.sh
'''),
      };
      final Map<String, String> scripts = <String, String>{
        'tool/ci/resolve.sh':
            '#!/bin/sh\n# flutter test in a comment\nflutter pub get\n',
        'tool/ci/nested.ps1': '& bash tool/ci/resolve.sh\n',
        'tool/ci/prepare.sh': 'bash ci/apply-patches.sh\nflutter pub get\n',
      };
      expect(
        jobsResolvingBeforePatches(wf, fake, (String p) => scripts[p]),
        <String>[
          'late',
          'implicit',
          'deps',
          'viaaction',
          'conditional',
          'conditionalaction',
          'viascript',
          'viascriptwd',
          'missing',
          'melos',
        ],
      );
    });
  });

  test('每个 CI job：workspace 第一次解析依赖之前先备补丁包（变异：拿掉 / 加条件必红）', () {
    final Map<String, List<CiStep>> acts = actions();
    final List<String> bad = <String>[];
    final List<String> unkillable = <String>[];
    int resolvingJobs = 0;
    int inlinedScripts = 0;
    for (final File f in Directory(
      '$root/.github/workflows',
    ).listSync().whereType<File>().where((File f) => f.path.endsWith('.yml'))) {
      final String text = f.readAsStringSync().replaceAll('\r\n', '\n');
      final String name = f.path.replaceAll(r'\', '/').split('/').last;
      final Map<String, List<CiStep>> jobs = workflowJobs(text);
      for (final MapEntry<String, List<CiStep>> job in jobs.entries) {
        final List<FlatStep> flat = expandSteps(job.value, acts, repoFile);
        if (!flat.any((FlatStep s) => firstResolve(s.script) != null)) continue;
        resolvingJobs++;
        for (final CiStep s in job.value) {
          if (inlineScripts(s.run, s.workDir, repoFile).length >
              _shell(s.run).length + 1) {
            inlinedScripts++;
          }
        }
        if (!resolvesAfterPatches(flat)) {
          bad.add('$name/${job.key}');
          continue;
        }
        // 变异 1：同一个 job 去掉备补丁（含被调起脚本里的），守卫必须报它。
        final List<FlatStep> stripped = <FlatStep>[
          for (final FlatStep s in flat)
            FlatStep(s.script.replaceAll(_patches, 'true'), s.cond),
        ];
        // 变异 2：备补丁的步骤换成一个别的条件（可能被跳过），守卫也必须报它。
        final List<FlatStep> skipped = <FlatStep>[
          for (final FlatStep s in flat)
            _patches.hasMatch(_shell(s.script))
                ? FlatStep(s.script, '__mutant_${s.cond}')
                : s,
        ];
        if (resolvesAfterPatches(stripped) || resolvesAfterPatches(skipped)) {
          unkillable.add('$name/${job.key}');
        }
      }
    }
    expect(resolvingJobs, greaterThan(20), reason: '扫描面空了，这条守卫等于没跑');
    expect(inlinedScripts, greaterThan(5), reason: '没有展开任何被调起的仓库脚本');
    expect(
      bad,
      isEmpty,
      reason:
          '这些 job 在备补丁包（ci/apply-patches.sh / build_*_bundle prepare）之前（或根本没备、'
          '或只在别的 if: 条件下备）就解析了 workspace 依赖（pub get/upgrade/deps/outdated…，'
          '或不带 --no-pub 的 flutter test/build/analyze、dart run/test/build、melos，'
          '含它调起的仓库脚本里的）：\n${bad.join('\n')}\n'
          '在第一个会解析的命令之前加一步无条件的 `bash ci/apply-patches.sh`。',
    );
    expect(unkillable, isEmpty, reason: '变异后仍判绿，判据失效：$unkillable');
  });

  test('本地 composite action 自己不解析 workspace（要解析就在 action 里先备补丁包）', () {
    final Map<String, List<CiStep>> acts = actions();
    final List<String> bad = <String>[
      for (final MapEntry<String, List<CiStep>> a in acts.entries)
        if (!resolvesAfterPatches(expandSteps(a.value, acts, repoFile))) a.key,
    ];
    expect(bad, isEmpty, reason: bad.join('\n'));
  });

  test(
    '本地入口：bootstrap.sh / bootstrap.ps1 / dist prepare / melos / server bundle',
    () {
      void ordered(String where, String text, String first, String then) {
        final int a = text.indexOf(first);
        final int b = text.indexOf(then);
        expect(a, greaterThanOrEqualTo(0), reason: '$where 找不到 $first');
        expect(b, greaterThan(a), reason: '$where 必须先 $first 再 $then');
      }

      ordered(
        'tool/bootstrap.sh',
        _code(read('tool/bootstrap.sh')),
        'bash ci/apply-patches.sh',
        'flutter pub get',
      );
      ordered(
        'tool/bootstrap.ps1',
        _code(read('tool/bootstrap.ps1')),
        'ci/apply-patches.sh',
        r'& $flutter pub get',
      );
      ordered(
        'fushi/tool/dist_test/worker_prepare.sh',
        _code(read('fushi/tool/dist_test/worker_prepare.sh')),
        'bash ci/apply-patches.sh',
        'flutter pub get',
      );
      final String prepare = read('fushi/tool/dist_test/worker_prepare.sh');
      // pub_key=$(git ls-files -s -- … | git hash-object --stdin)：取这条命令
      // 本身（可跨行续写），看它把两套补丁机制的实现都算进去。
      final RegExpMatch? keyMatch = RegExp(
        r'pub_key=\$\(git ls-files(?:(?!git hash-object).)*git hash-object',
        dotAll: true,
      ).firstMatch(prepare);
      expect(
        keyMatch,
        isNotNull,
        reason: 'worker_prepare.sh 的 pub_key 要经 git hash-object 算',
      );
      final String keyCmd = keyMatch![0]!;
      for (final String mechanism in <String>[
        'fushi/tool/patched_pub.dart',
        'fushi/tool/flutter_sdk_store.dart',
        'fushi/tool/test_flow/flutter_sdk_paths.dart',
        'fushi/tool/test_flow/sha256_hex.dart',
      ]) {
        expect(
          keyCmd,
          contains(mechanism),
          reason: 'pub.key 要随补丁机制本身变（$mechanism）',
        );
      }
      final String bundle = _code(
        read('packages/fushi_server/tool/build_linux_bundle.sh'),
      );
      ordered(
        'build_linux_bundle.sh cmd_prepare',
        bundle.substring(bundle.indexOf('cmd_prepare()')),
        'bash ci/apply-patches.sh',
        'flutter pub get',
      );
      final String win = _code(
        read('packages/fushi_server/tool/build_windows_bundle.ps1'),
      );
      // 只取 Invoke-Prepare 的函数体：verify 读原生登记表（python
      // tool/native_crates.py artifacts windows --server）是对的方向，
      // 「prepare 不依赖 python」的约束不能外溢到整份脚本。
      final int prepareStart = win.indexOf('function Invoke-Prepare');
      expect(prepareStart, greaterThanOrEqualTo(0), reason: '缺 Invoke-Prepare');
      final RegExpMatch? prepareEnd = RegExp(
        r'^(function |switch )',
        multiLine: true,
      ).firstMatch(win.substring(prepareStart + 1));
      expect(prepareEnd, isNotNull, reason: 'Invoke-Prepare 之后应还有函数或 switch');
      final String winPrepare = win.substring(
        prepareStart,
        prepareStart + 1 + prepareEnd!.start,
      );
      ordered(
        'build_windows_bundle.ps1 Invoke-Prepare',
        winPrepare,
        'ci/apply-patches.sh',
        r'& $flutter pub get',
      );
      expect(
        winPrepare,
        isNot(contains('python')),
        reason: 'Windows prepare 不依赖 python / 原生登记表',
      );
      final String pubspec = _code(read('pubspec.yaml'));
      final int pre = pubspec.indexOf('pre: |');
      final int post = pubspec.indexOf('post: |');
      expect(pre, greaterThan(0), reason: 'melos bootstrap 缺 pre 钩子');
      expect(
        pubspec.substring(pre, post),
        contains('bash ci/apply-patches.sh'),
        reason: 'melos bootstrap 在 pub get 之前（pre 钩子）备补丁包',
      );
      expect(pubspec.substring(post), isNot(contains('apply-patches')));
      // 新 worktree 还没解析时 `dart run melos` 自己就先解析、到不了 pre 钩子：
      // post-checkout 钩子先建链接，文档写明新 clone 先跑 apply-patches。
      final String hook = _code(read('tool/git_hooks/gen_i18n.sh'));
      ordered(
        'tool/git_hooks/gen_i18n.sh',
        hook,
        '"\$patched" link',
        'workspace not resolved yet',
      );
    },
  );
}

String _code(String text) => text
    .split('\n')
    .where((String l) => !l.trimLeft().startsWith('#'))
    .join('\n');

/// What prepares the patched packages: the script itself, or a source-tree entry
/// that runs it before its own pub get.
final RegExp _patches = RegExp(
  r'ci/apply-patches\.sh|build_linux_bundle\.sh prepare|build_windows_bundle\.ps1 prepare',
);

final List<RegExp> _resolvers = <RegExp>[
  // Every pub subcommand that resolves (or reads a resolution it refreshes first).
  RegExp(
    r'\b(?:flutter|dart)\s+pub\s+(?:get|upgrade|downgrade|add|remove|deps|outdated|run|publish|unpack)\b',
  ),
  RegExp(r'\bflutter\s+(?:test|build|analyze|run|drive|gen-l10n)\b'),
  RegExp(r'\bdart\s+(?:run|test|build)\b'),
  RegExp(
    r'\bmelos\s+(?:bootstrap|bs|run|exec|test|analyze|list|clean|format|version|publish)\b',
  ),
];

/// [script] as the shell sees the commands: comments dropped, `\`-continued
/// lines joined, single-quoted strings (literal data in sh and PowerShell, e.g.
/// a policy script's `'flutter build windows --release'` needle) emptied unless
/// they are the command of `sh -c` / `pwsh -Command`.
String _shell(String script) => script
    .split('\n')
    .map((String l) {
      final int hash = l.indexOf(RegExp(r'(^|\s)#'));
      return hash < 0 ? l : l.substring(0, hash);
    })
    .join('\n')
    .replaceAll(RegExp(r'\\\n'), ' ')
    .replaceAllMapped(
      RegExp(r"(\s-[A-Za-z]*c\s+|\s-Command\s+)?'[^'\n]*'"),
      (Match m) => m.group(1) != null ? m.group(0)! : "''",
    );

/// Offset (in [_shell] of [script]) of the first command that resolves the
/// workspace, or null. A `flutter` command with `--no-pub` in its own segment
/// (up to `&&` / `||` / `;` / `|` / end of line) does not resolve.
int? firstResolve(String script) => _firstResolveIn(_shell(script));

int? _firstResolveIn(String text) {
  int? best;
  for (final RegExp r in _resolvers) {
    for (final RegExpMatch m in r.allMatches(text)) {
      final String rest = text.substring(m.start);
      final int end = rest.indexOf(RegExp(r'&&|\|\||;|\||\n'));
      final String segment = end < 0 ? rest : rest.substring(0, end);
      if (m.group(0)!.startsWith('flutter') && segment.contains('--no-pub')) {
        continue;
      }
      // A message that names a command (`echo "... flutter build ipa ..."`).
      final String before = text.substring(0, m.start);
      final int segStart = <int>[
        before.lastIndexOf('&&'),
        before.lastIndexOf('||'),
        before.lastIndexOf(';'),
        before.lastIndexOf('|'),
        before.lastIndexOf('\n'),
      ].reduce((int a, int b) => a > b ? a : b);
      if (RegExp(
        r'^\s*[|&;]*\s*(echo|printf|Write-(Host|Output|Warning|Error))\b',
      ).hasMatch(before.substring(segStart + 1))) {
        continue;
      }
      if (best == null || m.start < best) best = m.start;
      break;
    }
  }
  return best;
}

/// One step after expansion: its script (repo scripts it calls inlined) and
/// the `if:` it runs under ('' = always; a local action's steps inherit the
/// `uses:` step's condition).
class FlatStep {
  FlatStep(this.script, this.cond);
  final String script;
  final String cond;
}

/// True when every command that resolves the workspace runs after the patched
/// packages were prepared: by an earlier step that always runs or runs under
/// the same `if:`, or earlier in the same script. A preparing step under
/// another condition does not count -- it may have been skipped.
bool resolvesAfterPatches(List<FlatStep> steps) {
  final Set<String> prepared = <String>{};
  for (final FlatStep s in steps) {
    final String text = _shell(s.script);
    final int? get = _firstResolveIn(text);
    final int apply = _patches.firstMatch(text)?.start ?? -1;
    if (get != null &&
        !prepared.contains('') &&
        !prepared.contains(s.cond) &&
        !(apply >= 0 && apply < get)) {
      return false;
    }
    if (apply >= 0) prepared.add(s.cond);
  }
  return true;
}

/// One workflow / action step: its `run:` script, or the local action it
/// `uses:`, its `if:` and `working-directory:`.
class CiStep {
  CiStep({this.run = '', this.uses, this.cond = '', this.workDir = ''});
  final String run;
  final String? uses;
  final String cond;
  final String workDir;
}

/// Reads a repo file by its repo-relative path, or null when there is none.
typedef RepoReader = String? Function(String relativePath);

/// The steps of [steps] as they execute: local actions replaced by their own
/// steps, and every repo script a `run:` calls (`bash|sh|source|. x.sh`,
/// `pwsh|powershell [-File] x.ps1`, `./x.sh`) inlined right after the call,
/// recursively. Boundary: scripts reached any other way (a Dart / Python tool,
/// a path built from a variable, `make`) are not followed.
List<FlatStep> expandSteps(
  List<CiStep> steps,
  Map<String, List<CiStep>> actions,
  RepoReader repo, [
  String parentCond = '',
  int depth = 0,
]) {
  final List<FlatStep> out = <FlatStep>[];
  for (final CiStep s in steps) {
    final String cond = <String>[
      parentCond,
      s.cond,
    ].where((String c) => c.isNotEmpty).join(' && ');
    final String? uses = s.uses;
    if (uses != null && uses.startsWith('./') && depth < 5) {
      final List<CiStep>? inner = actions[uses.replaceAll(RegExp(r'/$'), '')];
      if (inner == null) {
        throw StateError('local action $uses has no action.yml');
      }
      out.addAll(expandSteps(inner, actions, repo, cond, depth + 1));
    } else {
      out.add(FlatStep(inlineScripts(s.run, s.workDir, repo), cond));
    }
  }
  return out;
}

final RegExp _scriptCall = RegExp(
  r'(?:^|[\s;&|(])(?:(?:bash|sh|source|\.|pwsh|powershell(?:\.exe)?)(?:\s+-[A-Za-z]+(?:\s+(?!-)\S+)?)*\s+)?'
  r'''["']?((?:\.{1,2}/)?[\w.\-/]+\.(?:sh|ps1))["']?''',
);

/// [script] with each repo script it calls inlined after the call.
String inlineScripts(
  String script,
  String workDir,
  RepoReader repo, [
  Set<String>? seen,
]) {
  final Set<String> visiting = seen ?? <String>{};
  final StringBuffer out = StringBuffer();
  for (final String line in _shell(script).split('\n')) {
    out.writeln(line);
    for (final RegExpMatch m in _scriptCall.allMatches(line)) {
      final String rel = _normalize(
        workDir.isEmpty ? m.group(1)! : '$workDir/${m.group(1)!}',
      );
      if (visiting.contains(rel)) continue;
      final String? body = repo(rel);
      if (body == null) continue;
      final String dir = rel.contains('/')
          ? rel.substring(0, rel.lastIndexOf('/'))
          : '';
      // Inside a script, relative calls are from the repo root or the
      // script's own directory; scripts here cd to the root first.
      out.writeln(
        inlineScripts(
          body,
          '',
          (String p) => repo(p) ?? repo('$dir/$p'),
          <String>{...visiting, rel},
        ),
      );
    }
  }
  return out.toString();
}

String _normalize(String path) {
  final List<String> parts = <String>[];
  for (final String p in path.replaceAll(r'\', '/').split('/')) {
    if (p.isEmpty || p == '.') continue;
    if (p == '..') {
      if (parts.isNotEmpty) parts.removeLast();
      continue;
    }
    parts.add(p);
  }
  return parts.join('/');
}

/// Jobs of [workflow] that resolve the workspace before preparing the patched packages.
List<String> jobsResolvingBeforePatches(
  String workflow,
  Map<String, List<CiStep>> actions, [
  RepoReader? repo,
]) => <String>[
  for (final MapEntry<String, List<CiStep>> j in workflowJobs(workflow).entries)
    if (!resolvesAfterPatches(
      expandSteps(j.value, actions, repo ?? (String _) => null),
    ))
      j.key,
];

/// `jobs:` of a workflow: job id -> steps.
Map<String, List<CiStep>> workflowJobs(String workflow) {
  final Map<String, List<CiStep>> jobs = <String, List<CiStep>>{};
  final List<String> lines = workflow.replaceAll('\r\n', '\n').split('\n');
  bool inJobs = false;
  String? job;
  for (int i = 0; i < lines.length; i++) {
    final String line = lines[i];
    if (RegExp(r'^jobs:\s*$').hasMatch(line)) {
      inJobs = true;
      continue;
    }
    if (!inJobs) continue;
    if (RegExp(r'^\S').hasMatch(line) && !line.startsWith('#')) {
      inJobs = false;
      continue;
    }
    final RegExpMatch? j = RegExp(r'^  ([A-Za-z0-9_-]+):\s*$').firstMatch(line);
    if (j != null) {
      job = j.group(1);
      jobs[job!] = <CiStep>[];
      continue;
    }
    if (job != null && RegExp(r'^    steps:\s*$').hasMatch(line)) {
      final (List<CiStep> steps, int next) = _steps(lines, i + 1, 4);
      jobs[job]!.addAll(steps);
      i = next - 1;
    }
  }
  return jobs;
}

/// `runs: steps:` of a composite action.
List<CiStep> actionSteps(String action) {
  final List<String> lines = action.replaceAll('\r\n', '\n').split('\n');
  for (int i = 0; i < lines.length; i++) {
    if (RegExp(r'^  steps:\s*$').hasMatch(lines[i])) {
      return _steps(lines, i + 1, 2).$1;
    }
  }
  return <CiStep>[];
}

int _indent(String l) => l.length - l.trimLeft().length;

/// Step items below a `steps:` key indented [keyIndent]; returns them and the
/// index of the first line past the list.
(List<CiStep>, int) _steps(List<String> lines, int from, int keyIndent) {
  final List<List<String>> items = <List<String>>[];
  int i = from;
  int? itemIndent;
  for (; i < lines.length; i++) {
    final String l = lines[i];
    if (l.trim().isEmpty || l.trimLeft().startsWith('#')) {
      if (items.isNotEmpty) items.last.add(l);
      continue;
    }
    final int ind = _indent(l);
    if (ind <= keyIndent && !l.trimLeft().startsWith('- ')) break;
    if (ind < keyIndent) break;
    if (l.trimLeft().startsWith('- ') &&
        (itemIndent == null || ind == itemIndent)) {
      itemIndent ??= ind;
      items.add(<String>[l]);
      continue;
    }
    if (itemIndent != null && ind <= itemIndent) break;
    if (items.isNotEmpty) items.last.add(l);
  }
  return (<CiStep>[for (final List<String> it in items) _step(it)], i);
}

/// The `run:` script (inline or block scalar), `uses:`, `if:` and
/// `working-directory:` of one step item.
CiStep _step(List<String> item) {
  // Make the `- ` item marker a plain key indent, so every key has the same indent.
  final List<String> ls = <String>[
    item.first.replaceFirst('- ', '  '),
    ...item.skip(1),
  ];
  final int keyIndent = _indent(ls.first);
  String run = '';
  String? uses;
  String cond = '';
  String workDir = '';
  for (int i = 0; i < ls.length; i++) {
    final String l = ls[i];
    if (_indent(l) != keyIndent) continue;
    final RegExpMatch? u = RegExp(r'^\s*uses:\s*(\S+)').firstMatch(l);
    if (u != null) uses = u.group(1);
    final RegExpMatch? c = RegExp(r'^\s*if:\s*(.*)$').firstMatch(l);
    // 只认 if 的「选择」部分：`!cancelled()` / `success()` /
    // `steps.<id>.outcome == 'success'` 只管 job 内先后
    // （tool/test_flow/ci_step_independence.dart），备补丁步与解析步点名同一条
    // 先后链时仍是「同一个条件」。
    if (c != null) cond = ci.ciConditionSelection(c.group(1)!.trim()) ?? '';
    final RegExpMatch? w = RegExp(
      r'^\s*working-directory:\s*(\S+)',
    ).firstMatch(l);
    if (w != null) {
      workDir = w.group(1)!.replaceAll(RegExp(r'''^["']|["']$'''), '');
    }
    final RegExpMatch? r = RegExp(r'^\s*run:\s*(.*)$').firstMatch(l);
    if (r == null) continue;
    final String head = r.group(1)!.trim();
    if (head.isNotEmpty && !RegExp(r'^[|>][-+0-9]*$').hasMatch(head)) {
      run = head;
      continue;
    }
    final List<String> body = <String>[];
    for (int k = i + 1; k < ls.length; k++) {
      if (ls[k].trim().isNotEmpty && _indent(ls[k]) <= keyIndent) break;
      body.add(ls[k]);
    }
    run = body.join('\n');
  }
  return CiStep(run: run, uses: uses, cond: cond, workDir: workDir);
}
