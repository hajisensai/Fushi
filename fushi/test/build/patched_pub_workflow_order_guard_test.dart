import 'dart:io';

import 'package:test/test.dart';

/// 根 pubspec 用 path override 把打过补丁的第三方包指到 `.dart_tool/fushi_patched/`
/// 下的链接，链接由 `bash ci/apply-patches.sh`（fushi/tool/patched_pub.dart）建。
/// 所以 workspace 里**任何会解析依赖的命令**之前都必须先跑它：缺了解析直接报
/// 「找不到 path 依赖」，跑在后面则是旧机制的顺序（补丁在 pub get 之后打进全局
/// pub cache）。
///
/// 「会解析」不只是显式的 `pub get`：`flutter test|build|analyze|run|drive` 不带
/// `--no-pub` 时先隐式 pub get，`dart run|test|build` 先查解析是否最新、过期就自己
/// 解析，melos 的命令（含 `dart run melos ...`）读 workspace 之前先解析。
/// 这里逐个 CI job（本地 composite action `uses: ./.github/actions/<名>` 展开成它
/// 自己的步骤）、逐个本地入口核对顺序；每个真实 job 再做一次变异（拿掉 apply）
/// 确认它真的会红。
void main() {
  /// 测试 cwd 恒为 `fushi/`。
  final String root = Directory.current.parent.path;

  String read(String rel) =>
      File('$root/$rel').readAsStringSync().replaceAll('\r\n', '\n');

  Map<String, List<CiStep>> actions() => <String, List<CiStep>>{
    for (final Directory d in Directory(
      '$root/.github/actions',
    ).listSync().whereType<Directory>())
      if (File('${d.path}/action.yml').existsSync())
        './.github/actions/${d.path.replaceAll(r'\', '/').split('/').last}':
            actionSteps(File('${d.path}/action.yml').readAsStringSync()),
  };

  group('解析器自检', () {
    test('隐式解析：flutter 不带 --no-pub、dart run/test/build、melos 都算', () {
      for (final String cmd in <String>[
        'flutter pub get',
        'dart pub get',
        'flutter pub upgrade',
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

    test('同 job 先 apply 后解析算对；反过来、缺失、藏在 action 里都算错', () {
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
      expect(jobsResolvingBeforePatches(wf, fake), <String>[
        'late',
        'implicit',
        'viaaction',
        'missing',
        'melos',
      ]);
    });
  });

  test('每个 CI job：workspace 第一次解析依赖之前先备补丁包（变异：拿掉 apply 必红）', () {
    final Map<String, List<CiStep>> acts = actions();
    final List<String> bad = <String>[];
    final List<String> unkillable = <String>[];
    int resolvingJobs = 0;
    for (final File f in Directory(
      '$root/.github/workflows',
    ).listSync().whereType<File>().where((File f) => f.path.endsWith('.yml'))) {
      final String text = f.readAsStringSync().replaceAll('\r\n', '\n');
      final String name = f.path.replaceAll(r'\', '/').split('/').last;
      final Map<String, List<CiStep>> jobs = workflowJobs(text);
      for (final MapEntry<String, List<CiStep>> job in jobs.entries) {
        final List<String> flat = expandSteps(job.value, acts);
        if (!flat.any((String s) => firstResolve(s) != null)) continue;
        resolvingJobs++;
        if (!resolvesAfterPatches(flat)) {
          bad.add('$name/${job.key}');
          continue;
        }
        // 变异：同一个 job 去掉备补丁的那一步，守卫必须报它。
        final List<String> mutated = <String>[
          for (final String s in flat) s.replaceAll(_patches, 'true'),
        ];
        if (resolvesAfterPatches(mutated)) unkillable.add('$name/${job.key}');
      }
    }
    expect(resolvingJobs, greaterThan(20), reason: '扫描面空了，这条守卫等于没跑');
    expect(
      bad,
      isEmpty,
      reason:
          '这些 job 在备补丁包（ci/apply-patches.sh / build_*_bundle prepare）之前（或根本没备）'
          '就解析了 workspace 依赖（pub get，或不带 --no-pub 的 flutter test/build/analyze、'
          'dart run/test/build、melos）：\n${bad.join('\n')}\n'
          '在第一个会解析的命令之前加一步 `bash ci/apply-patches.sh`。',
    );
    expect(unkillable, isEmpty, reason: '变异后仍判绿，判据失效：$unkillable');
  });

  test('本地 composite action 自己不解析 workspace（要解析就在 action 里先备补丁包）', () {
    final List<String> bad = <String>[
      for (final MapEntry<String, List<CiStep>> a in actions().entries)
        if (!resolvesAfterPatches(expandSteps(a.value, actions()))) a.key,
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
      expect(
        prepare,
        contains('fushi/tool/patched_pub.dart | git hash-object'),
        reason: 'pub.key 要随补丁机制本身变',
      );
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
      ordered(
        'build_windows_bundle.ps1 Invoke-Prepare',
        win.substring(win.indexOf('function Invoke-Prepare')),
        'ci/apply-patches.sh',
        r'& $flutter pub get',
      );
      expect(
        win,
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
  RegExp(r'\b(?:flutter|dart)\s+pub\s+(?:get|upgrade|downgrade|add|remove)\b'),
  RegExp(r'\bflutter\s+(?:test|build|analyze|run|drive|gen-l10n)\b'),
  RegExp(r'\bdart\s+(?:run|test|build)\b'),
  RegExp(
    r'\bmelos\s+(?:bootstrap|bs|run|exec|test|analyze|list|clean|format|version|publish)\b',
  ),
];

/// [script] as the shell sees the commands: comments dropped, `\`-continued
/// lines joined.
String _shell(String script) => script
    .split('\n')
    .map((String l) {
      final int hash = l.indexOf(RegExp(r'(^|\s)#'));
      return hash < 0 ? l : l.substring(0, hash);
    })
    .join('\n')
    .replaceAll(RegExp(r'\\\n'), ' ');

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

/// True when no script resolves the workspace before the patched packages are
/// prepared (by an earlier script, or earlier in the same one).
bool resolvesAfterPatches(List<String> scripts) {
  for (final String s in scripts) {
    final String text = _shell(s);
    final int? get = _firstResolveIn(text);
    final int apply = _patches.firstMatch(text)?.start ?? -1;
    if (get != null) return apply >= 0 && apply < get;
    if (apply >= 0) return true;
  }
  return true;
}

/// One workflow / action step: its `run:` script, or the local action it `uses:`.
class CiStep {
  CiStep({this.run = '', this.uses});
  final String run;
  final String? uses;
}

/// The run scripts of [steps], local actions replaced by their own steps.
List<String> expandSteps(
  List<CiStep> steps,
  Map<String, List<CiStep>> actions, [
  int depth = 0,
]) {
  final List<String> out = <String>[];
  for (final CiStep s in steps) {
    final String? uses = s.uses;
    if (uses != null && uses.startsWith('./') && depth < 5) {
      final List<CiStep>? inner = actions[uses.replaceAll(RegExp(r'/$'), '')];
      if (inner == null) {
        throw StateError('local action $uses has no action.yml');
      }
      out.addAll(expandSteps(inner, actions, depth + 1));
    } else {
      out.add(s.run);
    }
  }
  return out;
}

/// Jobs of [workflow] that resolve the workspace before preparing the patched packages.
List<String> jobsResolvingBeforePatches(
  String workflow,
  Map<String, List<CiStep>> actions,
) => <String>[
  for (final MapEntry<String, List<CiStep>> j in workflowJobs(workflow).entries)
    if (!resolvesAfterPatches(expandSteps(j.value, actions))) j.key,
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

/// The `run:` script (inline or block scalar) and `uses:` of one step item.
CiStep _step(List<String> item) {
  // Make the `- ` item marker a plain key indent, so every key has the same indent.
  final List<String> ls = <String>[
    item.first.replaceFirst('- ', '  '),
    ...item.skip(1),
  ];
  final int keyIndent = _indent(ls.first);
  String run = '';
  String? uses;
  for (int i = 0; i < ls.length; i++) {
    final String l = ls[i];
    if (_indent(l) != keyIndent) continue;
    final RegExpMatch? u = RegExp(r'^\s*uses:\s*(\S+)').firstMatch(l);
    if (u != null) uses = u.group(1);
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
  return CiStep(run: run, uses: uses);
}
