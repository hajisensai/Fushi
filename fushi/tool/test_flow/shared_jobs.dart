// tests-for-changes: .github/workflows/main.yml
/// The jobs of the PR fast gate (main.yml) that a machine of ours may do, each
/// cut into one or more parts, as commit statuses `<job>/<i>-of-<n>`. Written
/// here, by the trusted scheduler's local_gate.dart --assist-hosted alone,
/// after it read the logs; read by tool/ci_shard_reuse.py in the hosted run,
/// which then leaves that part out. As with unit_status.dart, only ever
/// success.
///
/// How a job is cut and what it runs is written once, in the commit's own
/// main.yml, and read from there ([SharedJob.affected] and the others). A
/// commit whose main.yml says it in another way shares nothing.
library;

import 'dart:convert';
import 'dart:io';

import 'hosted_queue.dart' show LibraryQueue;
import 'sha256_hex.dart';
import 'unit_status.dart';

/// Also in tool/ci_shard_reuse.py.
const String kSharedScheme = 'fushi-shared-v2';

const String kAffectedJob = 'affected-tests';
const String kPackageJob = 'package-tests';
const String kExtensionJob = 'browser-extension';

/// Every job that is shared (test_flow/ci_job_placement.dart).
const Set<String> kSharedJobs = <String>{
  kAffectedJob,
  kPackageJob,
  kExtensionJob,
};

/// Whether a check run of this name is a part of one of [kSharedJobs], or the
/// whole of it. How many parts there are is the commit's to say, not asked here.
bool isSharedCheck(String name) =>
    kSharedJobs.any((String j) => name == j || name.startsWith('$j ('));

final RegExp _inputsField = RegExp(r'(?:^|\s)inputs=([0-9a-f]{16})(?=\s|$)');

class SharedJob {
  const SharedJob(
    this.name, {
    required this.parts,
    required this.checks,
    this.flags = '',
    this.libraries = true,
  });

  /// Its id in main.yml and the prefix of its statuses.
  final String name;

  /// What it is cut into, as the hosted matrix names them.
  final List<String> parts;

  /// The names of the check runs of [parts].
  final List<String> checks;

  /// How its tests are chosen, besides by the files.
  final String flags;

  /// Its hosted machines are only asked for once host-test-libs is there.
  final bool libraries;

  int get total => parts.length;
  String context(int index) => '$name/$index-of-$total';

  /// The parts worth doing here, of the check runs [rows]: those that wait for
  /// a hosted machine, or all while the libraries they need still do (GitHub
  /// makes them only after that).
  Set<int> candidates(List<Map<String, dynamic>> rows, String sha) =>
      libraries && queuedLibraryJobs(rows, sha).isNotEmpty
      ? <int>{for (int i = 0; i < total; i++) i}
      : queued(rows, sha);

  static SharedJob? affected(String mainWorkflow) {
    final List<String>? shards = _list(mainWorkflow, 'AFFECTED_SHARDS');
    final String? flags = _value(mainWorkflow, 'AFFECTED_FLAGS');
    if (shards == null || flags == null) return null;
    return SharedJob(
      kAffectedJob,
      parts: shards,
      checks: <String>[
        for (final String s in shards) '$kAffectedJob ($s/${shards.length})',
      ],
      flags: flags,
    );
  }

  /// [changed]: the packages the plan names (its changed_packages).
  static SharedJob? packages(String mainWorkflow, String changed) {
    final List<String>? groups = _list(mainWorkflow, 'PACKAGE_GROUPS');
    if (groups == null) return null;
    return SharedJob(
      kPackageJob,
      parts: groups,
      checks: <String>[for (final String g in groups) '$kPackageJob ($g)'],
      flags: changed,
    );
  }

  /// Its [inputs] are of [extensionFiles], not of what changed.
  static SharedJob? extension(String mainWorkflow) =>
      _sparse(mainWorkflow) == null
      ? null
      : const SharedJob(
          kExtensionJob,
          parts: <String>['all'],
          checks: <String>[kExtensionJob],
          libraries: false,
        );

  /// Of [files] and how the job is cut and chooses: see inputs_digest in
  /// tool/ci_shard_reuse.py.
  String inputs(Iterable<String> files) {
    final List<List<int>> sorted = <List<int>>[
      for (final String f in files.map((String f) => f.trim()).toSet())
        if (f.isNotEmpty) utf8.encode(f),
    ]..sort(_byBytes);
    final String how = flags.trim().split(RegExp(r'\s+')).join(' ');
    return sha256Hex(<int>[
      ...utf8.encode('$kSharedScheme\n${parts.join(',')}\n$how\n'),
      for (final List<int> f in sorted) ...<int>[...f, 10],
    ]).substring(0, kUnitDigestLength);
  }

  bool green(List<CommitStatus> statuses, int index, String inputs) =>
      statuses.any(
        (CommitStatus s) =>
            s.context == context(index) &&
            s.state == 'success' &&
            _inputsField.firstMatch(s.description)?.group(1) == inputs,
      );

  List<String> statusCommand({
    required String repo,
    required String sha,
    required int index,
    required String inputs,
    required String detail,
  }) => <String>[
    'api',
    '--method',
    'POST',
    'repos/$repo/statuses/$sha',
    '-f',
    'state=success',
    '-f',
    'context=${context(index)}',
    '-f',
    'description=${clipUnitDescription('inputs=$inputs $detail')}',
  ];

  /// The parts the hosted run of [sha] has made and not begun, of the check
  /// runs [rows] (local_gate.dart hostedChecks). A second one of a name that
  /// is further along counts more than a queued copy.
  Set<int> queued(List<Map<String, dynamic>> rows, String sha) =>
      _seen(rows, sha, waiting: true).difference(begun(rows, sha));

  /// The parts a hosted machine runs or ran.
  Set<int> begun(List<Map<String, dynamic>> rows, String sha) =>
      _seen(rows, sha, waiting: false);

  Set<int> _seen(
    List<Map<String, dynamic>> rows,
    String sha, {
    required bool waiting,
  }) => <int>{
    for (final Map<String, dynamic> row in rows)
      if (row['app'] == 'github-actions' &&
          row['head_sha'] == sha &&
          (row['status'] == 'queued') == waiting)
        if (checks.indexOf('${row['name']}') case final int i when i >= 0) i,
  };
}

/// The jobs making the libraries the tests need that still wait for a machine,
/// none once anything after them is there.
Set<String> queuedLibraryJobs(List<Map<String, dynamic>> checks, String sha) {
  final queue = LibraryQueue();
  for (final row in checks) {
    if (row['app'] != 'github-actions' || row['head_sha'] != sha) continue;
    final name = row['name'];
    if (name is String) queue.add(name, row['status'], row['conclusion']);
  }
  return queue.jobs;
}

/// The value of a variable of the workflow's own `env:`.
String? _value(String workflow, String name) => RegExp(
  "^ {2}$name: '([^'\\n]+)'\\s*\$",
  multiLine: true,
).firstMatch(workflow)?.group(1);

/// The same, a JSON list, as text; null when it is none.
List<String>? _list(String workflow, String name) {
  try {
    final Object? list = jsonDecode(_value(workflow, name) ?? 'null');
    if (list is! List<Object?> || list.isEmpty) return null;
    return <String>[for (final Object? e in list) '$e'];
  } on FormatException {
    return null;
  }
}

/// The text of the first `[key]: |` of [job], from its step named [step] on
/// (null: from its start), as the runner gets it; null: there is none.
String? workflowText(
  String workflow, {
  required String job,
  required String key,
  String? step,
}) {
  final List<String> lines = const LineSplitter().convert(workflow);
  final int from = lines.indexOf('  $job:') + 1;
  if (from == 0) return null;
  final int next = lines.indexWhere(RegExp(r'^ {0,2}[^ #]').hasMatch, from);
  final List<String> body = lines.sublist(from, next < 0 ? null : next);
  final int at = step == null
      ? 0
      : body.indexWhere((String l) => l.trim() == '- name: $step');
  final int start = at < 0
      ? -1
      : body.indexWhere((String l) => l.trim() == '$key: |', at);
  if (start < 0 || start + 1 == body.length) return null;
  int indent(String l) => l.length - l.trimLeft().length;
  final int own = indent(body[start]);
  final int cut = indent(body[start + 1]);
  final List<String> text = body
      .skip(start + 1)
      .takeWhile((String l) => l.trim().isEmpty || indent(l) > own)
      .map((String l) => l.length < cut ? '' : l.substring(cut))
      .toList();
  return '${text.join('\n').trimRight()}\n';
}

/// What the hosted plan calls changed_packages (main.yml "Decide fast gate vs
/// full suite", the fast gate): '' for every package, null when it runs no
/// package tests. Should this ever say something else than the plan does, the
/// inputs differ and the hosted job runs. [every]: the plan's own patterns for
/// changes that concern all of them; null: not found.
String? hostedChangedPackages(List<String> changed, List<RegExp?> every) {
  if (every.any((RegExp? p) => p == null || changed.any(p.hasMatch))) return '';
  final Set<String> names = <String>{};
  for (final String path in changed) {
    if (!path.startsWith('packages/')) continue;
    final List<String> parts = path.split('/');
    if (parts.length < 3 || !RegExp(r'^[a-z_][a-z_0-9]*$').hasMatch(parts[1])) {
      return '';
    }
    names.add(parts[1]);
  }
  return names.isEmpty ? null : (names.toList()..sort()).join(' ');
}

String? _sparse(String mainWorkflow) =>
    workflowText(mainWorkflow, job: kExtensionJob, key: 'sparse-checkout');

/// The files of the checkout at [root] that the hosted browser-extension job
/// gets of it, with their contents, as its own step lists them.
String extensionFiles(String root, String mainWorkflow, Directory scratch) {
  final File patterns = File('${scratch.path}/extension-files.txt')
    ..writeAsStringSync(_sparse(mainWorkflow)!);
  final ProcessResult r = Process.runSync(
    'git',
    <String>[
      '-c',
      'core.quotePath=true',
      'ls-files',
      '-s',
      '-i',
      '-c',
      '-X',
      patterns.absolute.path,
    ],
    workingDirectory: root,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  if (r.exitCode != 0) throw StateError('git ls-files: ${r.stderr}');
  return '${r.stdout}';
}

/// The hosted step's script, for Git Bash on Windows too: Python ends its lines
/// with \r\n there. Null: this commit's step cannot list.
String? packageListScript(String mainWorkflow) {
  final String? script = workflowText(
    mainWorkflow,
    job: kPackageJob,
    step: 'Run package tests',
    key: 'run',
  );
  if (script == null || !script.contains(kPackageListEnv)) return null;
  return 'set -eo pipefail\n'
      "python3() { command python3 \"\$@\" | tr -d '\\r'; }\n"
      '$script';
}

/// The variable that has "Run package tests" write what it would run, a line
/// `<package> <test file>...` each, instead of running it.
const String kPackageListEnv = 'PACKAGE_LIST';

int _byBytes(List<int> a, List<int> b) {
  for (int i = 0; i < a.length && i < b.length; i++) {
    if (a[i] != b[i]) return a[i] - b[i];
  }
  return a.length - b.length;
}
