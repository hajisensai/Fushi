// tests-for-changes: .github/workflows/**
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
import 'dart:io';

/// One `run:` step of a job.
class CiStep {
  const CiStep(
    this.name,
    this.script, {
    this.workingDirectory,
    this.shell,
    this.condition,
    this.env = const <String, String>{},
  });

  /// The step's `name:`, or `run: <first line>` for an unnamed one.
  final String name;

  /// The script's lines (comments and blank lines left out).
  final List<String> script;

  /// Where the script runs, relative to the repository root: the step's
  /// `working-directory:`, else the job's / the workflow's
  /// `defaults.run.working-directory`; null for the root.
  final String? workingDirectory;

  /// The step's `shell:`, else the job's / the workflow's default; null for
  /// the runner's own default.
  final String? shell;

  /// The step's `if:`; null when it always runs.
  final String? condition;

  /// The environment the script sees on top of the runner's: the
  /// workflow's, the job's and the step's `env:`, the later one winning.
  final Map<String, String> env;

  /// The commands of a script that is nothing but commands: its lines
  /// without the shell options line (`set -euo pipefail`).
  List<String> get commands => <String>[
    for (final String line in script)
      if (!line.startsWith('set -')) line,
  ];
}

/// One job of a workflow.
class CiJob {
  const CiJob(this.id, this.steps, {this.runsOn});

  final String id;

  /// The job's `runs-on:` as written (`windows-latest`, `${{ matrix.os }}`);
  /// null for a job that calls another workflow.
  final String? runsOn;

  /// Its `run:` steps in order (`uses:` steps set things up and check
  /// nothing by themselves).
  final List<CiStep> steps;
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

/// Every workflow under [repoRoot]/.github/workflows, by file name.
Map<String, CiWorkflow> readCiWorkflows(String repoRoot) {
  final Directory dir = Directory('$repoRoot/.github/workflows');
  final List<File> files =
      dir
          .listSync()
          .whereType<File>()
          .where((File f) => f.path.endsWith('.yml'))
          .toList()
        ..sort((File a, File b) => a.path.compareTo(b.path));
  return <String, CiWorkflow>{
    for (final File f in files)
      f.uri.pathSegments.last: parseCiWorkflow(
        f.uri.pathSegments.last,
        f.readAsStringSync(),
      ),
  };
}

int _indent(String line) => line.length - line.trimLeft().length;

bool _blank(String line) =>
    line.trim().isEmpty || line.trimLeft().startsWith('#');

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

/// A `KEY: value` map: the lines of the block under `lines[at]` that are one
/// level deeper than it.
Map<String, String> _map(List<String> lines, int at) {
  final List<String> body = _block(lines, at);
  if (body.isEmpty) return const <String, String>{};
  final int indent = _indent(body.first);
  return <String, String>{
    for (final String line in body)
      if (_indent(line) == indent && line.contains(':'))
        line.substring(0, line.indexOf(':')).trim(): _unquote(
          line.substring(line.indexOf(':') + 1),
        ),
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

/// Parses one workflow's text. Throws [FormatException] for a shape this
/// reader does not know (a trigger whose `paths:` alias has no anchor).
CiWorkflow parseCiWorkflow(String file, String text) {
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

  final List<CiJob> jobs = <CiJob>[];
  final int jobsAt = lines.indexWhere((String l) => l.startsWith('jobs:'));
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
      jobs.add(
        CiJob(
          job.group(1)!,
          _steps(jobBody, workflowScope.over(_scopeOf(jobBody, 4))),
          runsOn: runsOn < 0
              ? null
              : _unquote(jobBody[runsOn].substring('    runs-on:'.length)),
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

List<CiStep> _steps(List<String> job, _RunScope scope) {
  final int stepsAt = job.indexWhere(
    (String l) => RegExp(r'^    steps:\s*$').hasMatch(l),
  );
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
  for (int i = 0; i < body.length; i++) {
    if (_indent(body[i]) != dash) continue;
    final List<String> step = <String>[
      // The dash line as a plain key line of the step.
      '$keyIndent${body[i].substring(dash + 2)}',
      ..._block(body, i),
    ];
    String? name;
    List<String>? script;
    String? condition;
    String? shell;
    String? workingDirectory;
    Map<String, String> env = const <String, String>{};
    for (int j = 0; j < step.length; j++) {
      if (_indent(step[j]) != dash + 2) continue;
      final String key = step[j].trim();
      if (key.startsWith('name:')) name = _unquote(key.substring(5));
      if (key.startsWith('if:')) condition = _unquote(key.substring(3));
      if (key.startsWith('shell:')) shell = _unquote(key.substring(6));
      if (key.startsWith('working-directory:')) {
        workingDirectory = _unquote(key.substring(18));
      }
      if (key.startsWith('env:')) env = _map(step, j);
      if (key.startsWith('run:')) {
        final String inline = key.substring(4).trim();
        script = RegExp(r'^[|>][+-]?$').hasMatch(inline)
            ? _block(step, j).map((String l) => l.trim()).toList()
            : <String>[inline];
      }
    }
    if (script != null) {
      final _RunScope own = scope.over(
        _RunScope(env: env, shell: shell, workingDirectory: workingDirectory),
      );
      out.add(
        CiStep(
          name ?? 'run: ${script.firstOrNull ?? ''}',
          script,
          workingDirectory: own.workingDirectory,
          shell: own.shell,
          condition: condition,
          env: own.env,
        ),
      );
    }
  }
  return out;
}
