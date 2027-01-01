// tests-for-changes: .github/workflows/**
// tests-for-changes: .github/actions/**
// Reads what tool/pre_push_check.dart needs out of .github/workflows/*.yml:
// which workflows run on every push to a pull request, for which changed
// paths, which jobs / `run:` steps they have, and for each step where and
// under which shell / environment / condition its script runs.
//
// The workflows are the single source: pre_push_check decides whether a
// local gate runs by asking the workflow's own `paths` filter, and
// fushi/test/tools/pre_push_ci_gate_parity_guard_test.dart holds the
// registry (pre_push_ci_gates.dart) against the jobs and steps read here.
//
// A line-based reader on purpose (no YAML package in a tool that must start
// in a bare checkout): GitHub workflows here are block-style with two-space
// indentation, and the guard test fails loudly when one stops parsing.
import 'dart:convert';
import 'dart:io';

/// One step of a job: a `run:` step ([isRun]) or a `uses:` step.
class CiStep {
  const CiStep(
    this.name,
    this.script, {
    this.id,
    this.singleLaneConditions = const <String>{},
    this.uses,
    this.workingDirectory,
    this.shell,
    this.condition,
    this.continueOnError = false,
    this.env = const <String, String>{},
    this.ownEnv = const <String, String>{},
    this.secrets = const <String>{},
    this.inputs = const <String, String>{},
  });

  /// The step's `name:`, or `run: <first line>` / `uses: <action>` for an
  /// unnamed one.
  final String name;

  /// The step's `id:`; null when it has none.
  final String? id;

  /// The action of a `uses:` step; null for a `run:` step.
  final String? uses;

  /// The script's lines (comments and blank lines left out); empty for a
  /// `uses:` step.
  final List<String> script;

  /// Where the script runs, relative to the repository root: the step's
  /// `working-directory:`, else the job's / the workflow's
  /// `defaults.run.working-directory`; null for the root.
  final String? workingDirectory;

  /// The step's `shell:`, else the job's / the workflow's default; null for
  /// the runner's own default.
  final String? shell;

  /// The step's `if:` as written; null when it has none.
  final String? condition;

  /// A `uses:` step's `with:` inputs (one level, as written).
  final Map<String, String> inputs;

  /// `continue-on-error:` set to anything but a literal `false` (`true`,
  /// `${{ true }}`, `${{ matrix.x }}`): its failure may not fail the job.
  final bool continueOnError;

  /// The environment the script sees on top of the runner's: the
  /// workflow's, the job's and the step's `env:`, the later one winning.
  final Map<String, String> env;

  /// The step's own `env:` only (not what the job / workflow hands down):
  /// where a step declares facts about itself (`FUSHI_CI_EFFECT`).
  final Map<String, String> ownEnv;

  /// The `secrets.<NAME>` the step can read: named in its own keys
  /// (`env:`, `with:`, `run:`, `if:`) or in the job's / workflow's `env:`.
  final Set<String> secrets;

  bool get isRun => uses == null;

  /// Numeric matrix comparisons proved to select exactly one copy of a
  /// command. Local replay already runs that command once.
  final Set<String> singleLaneConditions;

  /// The part of [condition] that selects whether the step applies at all
  /// (the event, the plan, the matrix), without the conjuncts that only
  /// order it after other steps of its job (`!cancelled()`, `always()`,
  /// `steps.<id>.outcome == 'success'`, `steps.reuse`: [kCiRunOrderConjunct]):
  /// those say nothing about a local
  /// run of the step's own command. Null when nothing is left.
  String? get selection {
    final String? selector = ciConditionSelection(condition);
    return singleLaneConditions.contains(selector) ? null : selector;
  }

  /// The commands of a script that is nothing but commands: its lines
  /// without the shell options line (`set -euo pipefail`).
  List<String> get commands => <String>[
    for (final String line in script)
      if (!line.startsWith('set -')) line,
  ];
}

/// The top-level `&&` operands of a step condition, its `${{ }}` wrapper
/// removed (parentheses and quoted strings are not split).
List<String> ciConditionConjuncts(String condition) {
  String c = condition.trim();
  if (c.startsWith(r'${{') && c.endsWith('}}')) {
    c = c.substring(3, c.length - 2).trim();
  }
  final List<String> out = <String>[];
  int depth = 0;
  bool quoted = false;
  int start = 0;
  for (int i = 0; i < c.length; i++) {
    final String ch = c[i];
    if (ch == "'") quoted = !quoted;
    if (quoted) continue;
    if (ch == '(') depth++;
    if (ch == ')') depth--;
    if (depth == 0 && c.startsWith('&&', i)) {
      out.add(c.substring(start, i).trim());
      start = i + 2;
      i++;
    }
  }
  out.add(c.substring(start).trim());
  return <String>[
    for (final String part in out)
      if (part.isNotEmpty) part,
  ];
}

/// A conjunct that only orders a step after others of its job: it runs
/// after an earlier failure (`!cancelled()`, `always()`) or only when all of
/// them succeeded (`success()`), and only once the steps it needs succeeded.
/// Or that it is not done twice: `steps.reuse.outputs.run` is false once one of
/// our own machines did the same on this commit (tool/ci_shard_reuse.py).
final RegExp kCiRunOrderConjunct = RegExp(
  r"^(!cancelled\(\)|always\(\)|success\(\)|steps\.[A-Za-z0-9_-]+\.(outcome|conclusion) == 'success'"
  r"|steps\.reuse\.outputs\.run (== 'true'|!= 'false'))$",
);

/// [condition] without its run-order conjuncts ([kCiRunOrderConjunct]);
/// null when nothing is left.
String? ciConditionSelection(String? condition) {
  if (condition == null) return null;
  final List<String> rest = <String>[
    for (final String part in ciConditionConjuncts(condition))
      if (!kCiRunOrderConjunct.hasMatch(part)) part,
  ];
  return rest.isEmpty ? null : rest.join(' && ');
}

/// One job of a workflow.
class CiJob {
  const CiJob(
    this.id,
    this.sequence, {
    this.runsOn,
    this.inputDefaults = const <String, String>{},
    this.condition,
    this.needs = const <String>[],
    this.permissions,
    this.scopeEnv = const <String, String>{},
    this.isComposite = false,
    this.continueOnError = false,
    this.outputs = const <String, String>{},
  });

  final String id;

  /// Job-level `continue-on-error:` set to anything but a literal `false`.
  /// A job that fails under it reports `needs.<id>.result == 'success'` to
  /// the jobs that need it (actions/runner#1161; the service, not the
  /// runner, applies it).
  final bool continueOnError;

  /// The job's `outputs:` as written (`name: ${{ steps.x.outputs.y }}`).
  final Map<String, String> outputs;

  /// The job's `if:` as written; null when it has none.
  final String? condition;

  /// The job's `needs:` (a single id or a list).
  final List<String> needs;

  /// The token permissions the job runs with: its own `permissions:`, else
  /// the workflow's; null when neither sets them (the repository default,
  /// which for this repository is write: `gh api
  /// repos/<repo>/actions/permissions/workflow`). A scalar
  /// (`read-all` / `write-all` / `{}`) is stored under the key `*`.
  final Map<String, String>? permissions;

  /// The `env:` the workflow and the job hand down to every step.
  final Map<String, String> scopeEnv;

  /// A composite action's `runs.steps`, not a workflow job.
  final bool isComposite;

  /// The job's token can write something (any `write` scope, `write-all`,
  /// or no `permissions:` anywhere: the repository default).
  bool get tokenWrites {
    final Map<String, String>? p = permissions;
    if (p == null) return true;
    return p.values.any((String v) => v == 'write' || v == 'write-all');
  }

  /// For a composite action: its `inputs.<name>.default` values.
  final Map<String, String> inputDefaults;

  /// The job's `runs-on:` as written (`windows-latest`, `${{ matrix.os }}`);
  /// null for a job that calls another workflow.
  final String? runsOn;

  /// All its steps in order, `uses:` steps included.
  final List<CiStep> sequence;

  /// Its `run:` steps in order (`uses:` steps set things up and check
  /// nothing by themselves).
  List<CiStep> get steps => <CiStep>[
    for (final CiStep s in sequence)
      if (s.isRun) s,
  ];
}

/// One workflow file.
class CiWorkflow {
  const CiWorkflow({
    required this.file,
    required this.pullRequest,
    required this.types,
    required this.paths,
    required this.pathsIgnore,
    required this.jobs,
  });

  /// File name under .github/workflows/.
  final String file;

  /// It has a `pull_request` / `pull_request_target` trigger.
  final bool pullRequest;

  /// That trigger's `types:`; null for the default (opened, synchronize,
  /// reopened).
  final List<String>? types;

  /// That trigger's `paths:` / `paths-ignore:`; null when absent.
  final List<String>? paths;
  final List<String>? pathsIgnore;

  final List<CiJob> jobs;

  /// It runs again for every push to an open pull request.
  bool get runsOnEveryPush =>
      pullRequest && (types == null || types!.contains('synchronize'));

  /// Whether a pull request changing [changed] (repo-relative paths) starts
  /// this workflow, by GitHub's path filter rules.
  bool triggeredBy(Iterable<String> changed) {
    if (!runsOnEveryPush) return false;
    if (paths != null) {
      return changed.any((String c) => ciPathFilterMatches(paths!, c));
    }
    if (pathsIgnore != null) {
      return changed.any((String c) => !ciPathFilterMatches(pathsIgnore!, c));
    }
    return true;
  }
}

/// GitHub's filter rule: the last pattern that matches decides, a pattern
/// starting with `!` excludes.
bool ciPathFilterMatches(List<String> patterns, String path) {
  bool matched = false;
  for (final String pattern in patterns) {
    final bool negated = pattern.startsWith('!');
    if (ciPathGlob(negated ? pattern.substring(1) : pattern).hasMatch(path)) {
      matched = !negated;
    }
  }
  return matched;
}

/// A workflow path glob as a RegExp: `**` crosses directories (`**/` also
/// matches none), `*` and `?` stay inside one path segment.
RegExp ciPathGlob(String glob) {
  final StringBuffer out = StringBuffer('^');
  for (int i = 0; i < glob.length; i++) {
    final String c = glob[i];
    if (c == '*' && i + 1 < glob.length && glob[i + 1] == '*') {
      if (i + 2 < glob.length && glob[i + 2] == '/') {
        out.write('(?:.*/)?');
        i += 2;
      } else {
        out.write('.*');
        i++;
      }
    } else if (c == '*') {
      out.write('[^/]*');
    } else if (c == '?') {
      out.write('[^/]');
    } else {
      out.write(RegExp.escape(c));
    }
  }
  out.write(r'$');
  return RegExp(out.toString());
}

/// The steps of a composite action (`runs.steps` of an action.yml) as a job
/// whose id is [name]; a job without steps for any other kind of action.
CiJob parseCiCompositeAction(String name, String text) {
  final List<String> lines = text.replaceAll('\r\n', '\n').split('\n');
  final int runs = lines.indexWhere((String l) => l.trimRight() == 'runs:');
  if (runs < 0) return CiJob(name, const <CiStep>[]);
  final Map<String, String> defaults = <String, String>{};
  final int inputs = lines.indexWhere((String l) => l.trimRight() == 'inputs:');
  if (inputs >= 0) {
    final List<String> body = _block(lines, inputs);
    for (int i = 0; i < body.length; i++) {
      if (_indent(body[i]) != 2) continue;
      final String key = body[i].trim();
      final String value = _map(body, i, comments: true)['default'] ?? '';
      defaults[key.substring(0, key.length - 1)] = value;
    }
  }
  return CiJob(
    name,
    inputDefaults: defaults,
    isComposite: true,
    _steps(
      <String>[lines[runs], ..._block(lines, runs)],
      const _RunScope(),
      stepsKey: '  steps:',
    ),
  );
}

/// Every composite action under [repoRoot]/.github/actions, by directory
/// name (`./.github/actions/<name>`).
Map<String, CiJob> readCiCompositeActions(String repoRoot) => <String, CiJob>{
  for (final String path in _ciActionPaths(repoRoot))
    _actionName(path): parseCiCompositeAction(
      _actionName(path),
      File('$repoRoot/$path').readAsStringSync(),
    ),
};

/// `.github/actions/<name>/action.yml` -> `<name>`.
String _actionName(String path) => path.split('/')[2];

/// The two trees GitHub Actions executes YAML from in this repository.
const String kCiWorkflowsDir = '.github/workflows';
const String kCiActionsDir = '.github/actions';

/// Repository-relative paths of the workflows (entry and reusable), sorted.
List<String> _ciWorkflowPaths(String repoRoot) {
  final Directory dir = Directory('$repoRoot/$kCiWorkflowsDir');
  return <String>[
    for (final File f in dir.listSync().whereType<File>())
      if (RegExp(r'\.ya?ml$').hasMatch(f.uri.pathSegments.last))
        '$kCiWorkflowsDir/${f.uri.pathSegments.last}',
  ]..sort();
}

/// Repository-relative paths of the local composite actions
/// (`.github/actions/<name>/action.yml`), sorted.
List<String> _ciActionPaths(String repoRoot) {
  final Directory dir = Directory('$repoRoot/$kCiActionsDir');
  return <String>[
    for (final Directory d in dir.listSync().whereType<Directory>())
      if (File('${d.path}/action.yml').existsSync())
        '$kCiActionsDir/${d.uri.pathSegments.where((String p) => p.isNotEmpty).last}/action.yml',
  ]..sort();
}

/// Every YAML file GitHub Actions executes from this repository, as sorted
/// repository-relative paths: the workflows under `.github/workflows/`
/// (entry and reusable `_build-*`) followed by the local composite actions
/// (`.github/actions/<name>/action.yml`).
///
/// Steps move freely between the two trees (the reusable builds moved whole
/// jobs into composites), so this is the one enumeration for every guard
/// over step text — shells, `pwsh`, `powershell -File`, sed, apt, exit codes.
/// A guard that lists `.github/workflows` alone goes blind the moment a step
/// moves into a composite action (BUG-1208's galgame packaging script did).
List<String> ciYamlSourcePaths(String repoRoot) => <String>[
  ..._ciWorkflowPaths(repoRoot),
  ..._ciActionPaths(repoRoot),
];

/// One mode per call site. Only prune a branch proved unreachable by a
/// top-level input comparison. Keep all run-time conditions for the guards.
bool ciModeSelected(String condition, String mode) =>
    _modeTerms(condition, mode) != null;

List<String>? _modeTerms(String condition, String mode) {
  final List<String> terms = <String>[];
  for (final String part in ciConditionConjuncts(condition)) {
    if (!part.contains('inputs.mode')) {
      terms.add(part);
      continue;
    }
    final RegExpMatch? m = RegExp(
      r"^(?:inputs\.mode\s*(==|!=)\s*'([^']+)'|\(inputs\.mode == '([^']+)' \|\| (.+)\))$",
    ).firstMatch(part);
    if (m == null) throw FormatException('无法判断 mode 分支：$part');
    if (m[3] != null) {
      if (mode != m[3]) terms.add(m[4]!.contains('||') ? '(${m[4]})' : m[4]!);
    } else if ((mode == m[2]) != (m[1] == '==')) {
      return null;
    }
  }
  return terms;
}

/// A matrix may only assign work, without selecting whether a check runs.
/// Recognize a single axis passed straight through to a reusable workflow.
/// Extra axes, include/exclude or unknown expressions leave all conditions intact.
List<List<String>> _partChoices(List<String> job, Map<String, String> inputs) {
  const List<List<String>> unknown = <List<String>>[];
  if (inputs['part'] != r'${{ matrix.part }}') return unknown;
  final int strategy = job.indexOf('    strategy:');
  if (strategy < 0) return unknown;
  final List<String> body = _block(job, strategy);
  final int matrix = body.indexOf('      matrix:');
  if (matrix < 0) return unknown;
  final List<String> axes = _block(body, matrix);
  if (axes.length != 1) return unknown;
  final RegExpMatch? match = RegExp(
    r"""^        part: \$\{\{ fromJSON\(needs\.[\w-]+\.outputs\.[\w-]+ == 'true' && '(\[[^']+\])' \|\| '(\[[^']+\])'\) \}\}$""",
  ).firstMatch(axes.single);
  if (match == null) return unknown;
  return <List<String>>[
    for (final int group in <int>[1, 2])
      (jsonDecode(match[group]!) as List<dynamic>).cast<String>(),
  ];
}

/// Remove a routing term only if *every* possible matrix runs the step
/// exactly once. In particular, a second constraint can make it unreachable.
void _resolvePart(List<String> terms, List<List<String>> choices) {
  if (choices.isEmpty) return;
  final List<String> selectors = terms
      .where((String term) => term.contains('inputs.part'))
      .toList();
  if (selectors.length != 1) return;
  final RegExpMatch? match = RegExp(
    r"^inputs\.part != '([\w-]+)'$",
  ).firstMatch(selectors.single);
  if (match == null) return;
  if (choices.every(
    (List<String> parts) =>
        parts
            .where(
              (String part) => part.toLowerCase() != match[1]!.toLowerCase(),
            )
            .length ==
        1,
  )) {
    terms.remove(selectors.single);
  }
}

/// Read the files separately so mutation tests can replace either side of
/// a call and resolve the whole graph again.
Map<String, String> readCiWorkflowSources(String repoRoot) => <String, String>{
  for (final String path in _ciWorkflowPaths(repoRoot))
    path.substring(kCiWorkflowsDir.length + 1): File(
      '$repoRoot/$path',
    ).readAsStringSync(),
};

/// Check a local single-job reusable workflow in each caller's context:
/// its triggers, permissions, needs and artifact consumers are all there.
/// Also keep standalone workflows (including the externally called server).
Map<String, CiWorkflow> readCiWorkflows(String repoRoot) =>
    resolveCiWorkflows(readCiWorkflowSources(repoRoot));

Map<String, CiWorkflow> resolveCiWorkflows(Map<String, String> sources) {
  final Set<String> called = <String>{};
  CiJob resolve(String path, String? mode, List<List<String>> parts) {
    const String prefix = './.github/workflows/';
    if (!path.startsWith(prefix)) throw FormatException('无法解析 $path');
    final String file = path.substring(prefix.length);
    final String? source = sources[file];
    if (source == null) throw FormatException('找不到 $path');
    if (mode == null) {
      // An entry workflow another one also calls (release.yml calls
      // release-desktop.yml for a push): it stays in the result and its jobs
      // are held to every rule there, so the call itself has no steps.
      if (!_isCallableEntry(source)) {
        throw FormatException('$path: 必须显式指定 pr 或 release');
      }
      return CiJob('call', const <CiStep>[]);
    }
    called.add(file);
    final CiWorkflow workflow = parseCiWorkflow(
      file,
      source,
      mode: mode,
      parts: parts,
    );
    return workflow.jobs.single;
  }

  final Map<String, CiWorkflow> result = <String, CiWorkflow>{
    for (final MapEntry<String, String> entry in sources.entries)
      entry.key: parseCiWorkflow(entry.key, entry.value, resolve: resolve),
  };
  result.removeWhere((String file, CiWorkflow _) => called.contains(file));
  return result;
}

/// Whether [source] is called by others and also starts on its own.
bool _isCallableEntry(String source) {
  final List<String> lines = const LineSplitter().convert(source);
  final int on = lines.indexWhere(
    (String l) => RegExp(r'''^['"]?on['"]?:''').hasMatch(l),
  );
  if (on < 0) return false;
  final Set<String> triggers = <String>{
    for (final String l in _block(lines, on))
      if (_indent(l) == 2 && !_blank(l)) l.trim().split(':').first,
  };
  return triggers.contains('workflow_call') && triggers.length > 1;
}

int _indent(String line) => line.length - line.trimLeft().length;

bool _blank(String line) =>
    line.trim().isEmpty || line.trimLeft().startsWith('#');

/// A scalar with a trailing ` # comment` removed, unquoted.
/// A scalar as written, without a trailing ` # comment` (a quoted scalar
/// keeps what is inside its quotes).
String _value(String value) {
  final String v = value.trim();
  if (v.startsWith("'") || v.startsWith('"')) {
    final int close = v.indexOf(v[0], 1);
    if (close > 0) return v.substring(1, close);
  }
  final int comment = v.indexOf(' #');
  return (comment < 0 ? v : v.substring(0, comment)).trim();
}

String _unquote(String value) {
  final String v = value.trim();
  if (v.length >= 2 &&
      ((v.startsWith("'") && v.endsWith("'")) ||
          (v.startsWith('"') && v.endsWith('"')))) {
    return v.substring(1, v.length - 1);
  }
  return v;
}

/// The lines of the block under `lines[at]` (deeper indentation).
List<String> _block(List<String> lines, int at) {
  final int own = _indent(lines[at]);
  final List<String> out = <String>[];
  for (int i = at + 1; i < lines.length; i++) {
    if (_blank(lines[i])) continue;
    if (_indent(lines[i]) <= own) break;
    out.add(lines[i]);
  }
  return out;
}

/// A list value: the flow form on the key's own line (`[a, b]`) or the
/// `- item` lines below it.
List<String> _list(List<String> lines, int at) {
  final String own = lines[at].substring(lines[at].indexOf(':') + 1).trim();
  final RegExpMatch? flow = RegExp(r'^\[(.*)\]$').firstMatch(own);
  if (flow != null) {
    return <String>[
      for (final String item in flow.group(1)!.split(','))
        if (item.trim().isNotEmpty) _unquote(item),
    ];
  }
  return <String>[
    for (final String line in _block(lines, at))
      if (line.trimLeft().startsWith('- '))
        _unquote(line.trimLeft().substring(2)),
  ];
}

/// Whether a `continue-on-error:` value can be true: anything but a literal
/// `false` (an expression is decided only at run time).
bool _continuesOnError(String value) => _unquote(value) != 'false';

/// A `KEY: value` map: the lines of the block under `lines[at]` that are one
/// level deeper than it.
/// [comments]: drop trailing ` # comment`s ([_value]); `env:` keeps the
/// value as written.
Map<String, String> _map(List<String> lines, int at, {bool comments = false}) {
  final List<String> body = _block(lines, at);
  if (body.isEmpty) return const <String, String>{};
  final int indent = _indent(body.first);
  return <String, String>{
    for (final String line in body)
      if (_indent(line) == indent && line.contains(':'))
        line.substring(0, line.indexOf(':')).trim(): (comments
            ? _value
            : _unquote)(line.substring(line.indexOf(':') + 1)),
  };
}

/// What a scope (the workflow, a job) hands down to its `run:` steps: its
/// `env:` and its `defaults.run`.
class _RunScope {
  const _RunScope({
    this.env = const <String, String>{},
    this.shell,
    this.workingDirectory,
  });

  final Map<String, String> env;
  final String? shell;
  final String? workingDirectory;

  /// This scope with what [inner] (the scope inside it) says on top.
  _RunScope over(_RunScope inner) => _RunScope(
    env: <String, String>{...env, ...inner.env},
    shell: inner.shell ?? shell,
    workingDirectory: inner.workingDirectory ?? workingDirectory,
  );
}

/// The scope a block's own keys (at [indent]) declare.
_RunScope _scopeOf(List<String> lines, int indent) {
  Map<String, String> env = const <String, String>{};
  String? shell;
  String? workingDirectory;
  final String pad = ' ' * indent;
  for (int i = 0; i < lines.length; i++) {
    if (_blank(lines[i]) || _indent(lines[i]) != indent) continue;
    if (lines[i].startsWith('${pad}env:')) env = _map(lines, i);
    if (lines[i].startsWith('${pad}defaults:')) {
      final List<String> body = _block(lines, i);
      final int run = body.indexWhere((String l) => l.trim() == 'run:');
      if (run < 0) continue;
      final Map<String, String> defaults = _map(body, run);
      shell = defaults['shell'];
      workingDirectory = defaults['working-directory'];
    }
  }
  return _RunScope(env: env, shell: shell, workingDirectory: workingDirectory);
}

/// The `permissions:` a block's own keys (at [indent]) declare; null when
/// it has none. A scalar value is stored under `*`.
Map<String, String>? _permissionsOf(List<String> lines, int indent) {
  final String key = '${' ' * indent}permissions:';
  for (int i = 0; i < lines.length; i++) {
    if (_blank(lines[i]) || _indent(lines[i]) != indent) continue;
    if (!lines[i].startsWith(key)) continue;
    final String own = _value(lines[i].substring(key.length));
    if (own.isNotEmpty) {
      return <String, String>{'*': own == '{}' ? 'none' : own};
    }
    return _map(lines, i, comments: true);
  }
  return null;
}

/// A secret reference, unless it only tests whether the secret is set
/// (`secrets.X != ''` / `secrets.X == ''`): that hands the step a boolean,
/// never the credential.
final RegExp _secretRef = RegExp(
  r"(?<![\w.])secrets\.([A-Za-z0-9_]+)\b(?!\s*(?:==|!=)\s*'')",
);

/// An expression (`${{ … }}`).
final RegExp _expression = RegExp(r'\$\{\{(.*?)\}\}');

/// Inside an expression: the whole secrets context (`toJSON(secrets)`, a
/// bare `secrets`) or a dynamic lookup (`secrets[...]`), which can be any
/// secret whatever its name.
final RegExp _allSecretsRef = RegExp(r'(?<![\w.])secrets(?![\w.])');

/// What [ciSecretsIn] reports for [_allSecretsRef]: not a secret name, so no
/// read-only list can hold it.
const String kCiAllSecrets = 'secrets[*]';

/// The secrets [text] reads (`secrets.<NAME>`), presence tests excepted;
/// [kCiAllSecrets] when an expression reads the whole context or indexes it.
Set<String> ciSecretsIn(Iterable<String> text) => <String>{
  for (final String line in text) ...<String>{
    for (final RegExpMatch m in _secretRef.allMatches(line)) m.group(1)!,
    for (final RegExpMatch e in _expression.allMatches(line))
      if (_allSecretsRef.hasMatch(e.group(1)!)) kCiAllSecrets,
  },
};

/// Parses one workflow's text. Throws [FormatException] for a shape this
/// reader does not know (a trigger whose `paths:` alias has no anchor).
CiWorkflow parseCiWorkflow(
  String file,
  String text, {
  CiJob Function(String path, String? mode, List<List<String>> parts)? resolve,
  List<List<String>> parts = const <List<String>>[],
  String? mode,
}) {
  final List<String> lines = text.replaceAll('\r\n', '\n').split('\n');
  bool pullRequest = false;
  List<String>? types;
  List<String>? paths;
  List<String>? pathsIgnore;

  List<String> pathList(List<String> scope, int at) {
    final String own = scope[at].substring(scope[at].indexOf(':') + 1).trim();
    if (!own.startsWith('*')) return _list(scope, at);
    // `paths: *name`: the list sits under the `&name` anchor elsewhere.
    final String anchor = '&${own.substring(1)}';
    final int source = lines.indexWhere(
      (String l) => !_blank(l) && l.trimRight().endsWith(anchor),
    );
    if (source < 0) throw FormatException('$file: no anchor for $own');
    return _list(lines, source);
  }

  final int on = lines.indexWhere(
    (String l) => RegExp(r'''^['"]?on['"]?:''').hasMatch(l),
  );
  if (mode != null &&
      (on < 0 ||
          _block(lines, on)
                  .where((String line) => _indent(line) == 2)
                  .map((String line) => line.trim())
                  .single !=
              'workflow_call:')) {
    throw FormatException('$file 必须只通过 workflow_call 调用');
  }
  if (on >= 0) {
    final List<String> triggers = _block(lines, on);
    for (int i = 0; i < triggers.length; i++) {
      if (_indent(triggers[i]) != 2 ||
          !RegExp(r'^  pull_request(_target)?:').hasMatch(triggers[i])) {
        continue;
      }
      pullRequest = true;
      final List<String> body = _block(triggers, i);
      for (int j = 0; j < body.length; j++) {
        final String key = body[j].trim();
        if (_indent(body[j]) != 4) continue;
        if (key.startsWith('types:')) types = _list(body, j);
        if (key.startsWith('paths:')) paths = pathList(body, j);
        if (key.startsWith('paths-ignore:')) pathsIgnore = pathList(body, j);
      }
    }
  }

  // A workflow that carries a required check cannot have a trigger-level
  // `paths:` (a filtered-out pull request gets no run, so the required check
  // waits forever). main.yml therefore runs on every pull request and its plan
  // job applies the same list, `FUSHI_PATH_FILTER: |` (one glob per line, `#`
  // lines are comments), skipping every job that does work when nothing in it
  // changed. For "is this workflow's work due" that list is the path filter.
  if (paths == null && pathsIgnore == null) paths = _inJobPathFilter(lines);

  final List<CiJob> jobs = <CiJob>[];
  final int jobsAt = lines.indexWhere((String l) => l.startsWith('jobs:'));
  final Map<String, String>? workflowPermissions = _permissionsOf(lines, 0);
  if (jobsAt >= 0) {
    final _RunScope workflowScope = _scopeOf(lines, 0);
    final List<String> body = _block(lines, jobsAt);
    for (int i = 0; i < body.length; i++) {
      final RegExpMatch? job = RegExp(
        r'^  ([A-Za-z0-9_-]+):\s*(#.*)?$',
      ).firstMatch(body[i]);
      if (job == null) continue;
      final List<String> jobBody = _block(body, i);
      final int runsOn = jobBody.indexWhere(
        (String l) => l.startsWith('    runs-on:'),
      );
      final int jobIf = jobBody.indexWhere(
        (String l) => l.startsWith('    if:'),
      );
      final int needs = jobBody.indexWhere(
        (String l) => l.startsWith('    needs:'),
      );
      final int jobContinue = jobBody.indexWhere(
        (String l) => l.startsWith('    continue-on-error:'),
      );
      final int outputs = jobBody.indexWhere(
        (String l) => l.trimRight() == '    outputs:',
      );
      final _RunScope scope = workflowScope.over(_scopeOf(jobBody, 4));
      final int uses = jobBody.indexWhere(
        (String l) => l.startsWith('    uses:'),
      );
      final int withAt = jobBody.indexWhere(
        (String l) => l.trimRight() == '    with:',
      );
      final Map<String, String>? permissions =
          _permissionsOf(jobBody, 4) ?? workflowPermissions;
      // Local build workflows deliberately leave these properties to the
      // caller. Refuse new shapes instead of silently dropping their gates.
      if (mode != null &&
          (uses >= 0 || needs >= 0 || permissions != null || runsOn < 0)) {
        throw FormatException('$file: 复用构建必须由入口声明 needs / permissions');
      }
      CiJob? implementation;
      if (uses >= 0 && resolve != null) {
        final String path = _value(jobBody[uses].substring('    uses:'.length));
        final Map<String, String> arguments = withAt < 0
            ? const <String, String>{}
            : _map(jobBody, withAt, comments: true);
        final String? selected = arguments['mode'];
        if (selected != null && selected != 'pr' && selected != 'release') {
          throw FormatException('$file/$path: 必须显式指定 pr 或 release');
        }
        implementation = resolve(
          path,
          selected,
          _partChoices(jobBody, arguments),
        );
      }
      jobs.add(
        CiJob(
          job.group(1)!,
          implementation?.sequence ??
              _steps(jobBody, scope, mode: mode, parts: parts),
          runsOn: runsOn < 0
              ? implementation?.runsOn
              : _unquote(jobBody[runsOn].substring('    runs-on:'.length)),
          condition: jobIf < 0
              ? null
              : jobBody[jobIf].trim() == 'if: >-'
              ? _block(
                  jobBody,
                  jobIf,
                ).map((String line) => line.trim()).join(' ')
              : _unquote(jobBody[jobIf].substring('    if:'.length)),
          needs: needs < 0
              ? const <String>[]
              : jobBody[needs].substring('    needs:'.length).trim().isEmpty ||
                    jobBody[needs].contains('[')
              ? _list(jobBody, needs)
              : <String>[_value(jobBody[needs].substring('    needs:'.length))],
          permissions: permissions,
          scopeEnv: implementation?.scopeEnv ?? scope.env,
          continueOnError:
              implementation?.continueOnError == true ||
              jobContinue >= 0 &&
                  _continuesOnError(
                    jobBody[jobContinue].substring(
                      '    continue-on-error:'.length,
                    ),
                  ),
          outputs: outputs < 0
              ? const <String, String>{}
              : _map(jobBody, outputs, comments: true),
        ),
      );
    }
  }
  return CiWorkflow(
    file: file,
    pullRequest: pullRequest,
    types: types,
    paths: paths,
    pathsIgnore: pathsIgnore,
    jobs: jobs,
  );
}

/// The `FUSHI_PATH_FILTER: |` block of [lines], or null when there is none.
List<String>? _inJobPathFilter(List<String> lines) {
  final RegExp key = RegExp(r'^(\s*)FUSHI_PATH_FILTER:\s*\|\s*$');
  for (int i = 0; i < lines.length; i++) {
    final RegExpMatch? m = key.firstMatch(lines[i]);
    if (m == null) continue;
    final int indent = m.group(1)!.length;
    final List<String> out = <String>[];
    for (int j = i + 1; j < lines.length; j++) {
      final String l = lines[j];
      if (l.trim().isEmpty) continue;
      if (l.length - l.trimLeft().length <= indent) break;
      if (l.trimLeft().startsWith('#')) continue;
      out.add(l.trim());
    }
    return out;
  }
  return null;
}

/// Only prove the literal, single-axis, non-fail-fast case. Extra axes,
/// include/exclude, expressions and duplicate values stay CI-only.
Set<String> _singleLaneConditions(List<String> job) {
  final int at = job.indexWhere((String l) => l.trimRight() == '    strategy:');
  if (at < 0) return const <String>{};
  final List<String> strategy = _block(job, at);
  if (strategy.length != 3 ||
      strategy[0].trimRight() != '      fail-fast: false' ||
      strategy[1].trimRight() != '      matrix:') {
    return const <String>{};
  }
  final RegExpMatch? axis = RegExp(
    r'^        ([a-zA-Z_][a-zA-Z0-9_]*): \[([0-9]+(?:, *[0-9]+)*)\]$',
  ).firstMatch(strategy.last.trimRight());
  if (axis == null || const {'include', 'exclude'}.contains(axis[1])) {
    return const <String>{};
  }
  final Set<String> result = <String>{};
  for (final String value in axis[2]!.split(',')) {
    final String id = value.trim();
    if (!RegExp(r'^(0|[1-9][0-9]{0,2})$').hasMatch(id) ||
        !result.add('matrix.${axis[1]} == $id')) {
      return const <String>{};
    }
  }
  return result;
}

List<CiStep> _steps(
  List<String> job,
  _RunScope scope, {
  String stepsKey = '    steps:',
  List<List<String>> parts = const <List<String>>[],
  String? mode,
}) {
  final Set<String> singleLaneConditions = _singleLaneConditions(job);
  final int stepsAt = job.indexWhere((String l) => l.trimRight() == stepsKey);
  if (stepsAt < 0 || stepsAt + 1 >= job.length) return const <CiStep>[];
  // The list's dashes sit either deeper than `steps:` or at its own column
  // (main.yml); both are YAML for the same list.
  final int dash = _indent(job[stepsAt + 1]);
  if (!job[stepsAt + 1].trimLeft().startsWith('- ')) return const <CiStep>[];
  final List<String> body = <String>[];
  for (int i = stepsAt + 1; i < job.length; i++) {
    final int indent = _indent(job[i]);
    if (indent < dash ||
        (indent == dash && !job[i].trimLeft().startsWith('- '))) {
      break;
    }
    body.add(job[i]);
  }
  final String keyIndent = ' ' * (dash + 2);
  final List<CiStep> out = <CiStep>[];
  final Set<String> skipped = <String>{};
  for (int i = 0; i < body.length; i++) {
    if (_indent(body[i]) != dash) continue;
    final List<String> step = <String>[
      // The dash line as a plain key line of the step.
      '$keyIndent${body[i].substring(dash + 2)}',
      ..._block(body, i),
    ];
    String? name;
    String? id;
    String? uses;
    List<String>? script;
    String? condition;
    String? shell;
    String? workingDirectory;
    bool continueOnError = false;
    Map<String, String> env = const <String, String>{};
    Map<String, String> inputs = const <String, String>{};
    for (int j = 0; j < step.length; j++) {
      if (_indent(step[j]) != dash + 2) continue;
      final String key = step[j].trim();
      if (key.startsWith('name:')) name = _unquote(key.substring(5));
      if (key.startsWith('id:')) id = _unquote(key.substring(3));
      if (key.startsWith('uses:')) uses = _value(key.substring(5));
      if (key.startsWith('if:')) condition = _unquote(key.substring(3));
      if (key.startsWith('continue-on-error:')) {
        continueOnError = _continuesOnError(key.substring(18));
      }
      if (key.startsWith('shell:')) shell = _unquote(key.substring(6));
      if (key.startsWith('working-directory:')) {
        workingDirectory = _unquote(key.substring(18));
      }
      if (key.startsWith('env:')) env = _map(step, j);
      if (key.startsWith('with:')) inputs = _map(step, j, comments: true);
      if (key.startsWith('run:')) {
        final String inline = key.substring(4).trim();
        script = RegExp(r'^[|>][+-]?$').hasMatch(inline)
            ? _block(step, j).map((String l) => l.trim()).toList()
            : <String>[inline];
      }
    }
    if (script == null && uses == null) continue;
    if (mode != null) {
      if (condition != null) {
        final List<String>? remaining = _modeTerms(condition, mode);
        if (remaining == null) {
          if (id != null) skipped.add(id);
          continue;
        }
        _resolvePart(remaining, parts);
        // A shared check may depend on either of two mutually exclusive
        // builds. Only eliminate success of an earlier, proven-skipped step.
        // Unknown, forward, and solely skipped dependencies still fail rule 8.
        final String selected = remaining.join(' && ').replaceAllMapped(
          RegExp(
            r"\((steps\.[\w-]+\.outcome == 'success'(?: \|\| steps\.[\w-]+\.outcome == 'success')+)\)",
          ),
          (Match m) {
            final List<String> choices = m[1]!
                .split(' || ')
                .where(
                  (String choice) => !skipped.contains(choice.split('.')[1]),
                )
                .toList();
            return choices.length == 1 ? choices.single : m[0]!;
          },
        );
        condition = selected.isEmpty ? null : selected;
      }
      inputs = inputs.map((String key, String value) {
        final RegExpMatch? test = RegExp(
          r"^\$\{\{ inputs\.mode == '([^']+)' \}\}$",
        ).firstMatch(value);
        return MapEntry<String, String>(
          key,
          test == null ? value : (mode == test[1]).toString(),
        );
      });
    }
    final _RunScope own = scope.over(
      _RunScope(env: env, shell: shell, workingDirectory: workingDirectory),
    );
    out.add(
      CiStep(
        singleLaneConditions: singleLaneConditions,
        ownEnv: env,
        secrets: ciSecretsIn(<String>[...step, ...own.env.values]),
        name ??
            (script != null
                ? 'run: ${script.firstOrNull ?? ''}'
                : 'uses: $uses'),
        script ?? const <String>[],
        id: id,
        uses: script == null ? uses : null,
        workingDirectory: own.workingDirectory,
        shell: own.shell,
        condition: condition,
        continueOnError: continueOnError,
        env: own.env,
        inputs: inputs,
      ),
    );
  }
  return out;
}
