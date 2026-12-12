// The commit-status side of the full unit-test suite's work units
// (test_flow/unit_status.dart has the design): the hosted main.yml jobs and
// the local gate (tool/local_gate.dart, which runs `partition` inside the
// gated commit's own checkout) call it. Only dart:* imports: the CI runs it
// with a bare Dart SDK and no pub get.
//
//   dart tool/unit_status_ci.dart pin --picked=<artifact id or empty> [--read-only]
//       main.yml unit-plan: the table the units of HEAD_SHA are partitioned
//       by. Adopts the oldest `unit-tests/table` pin; without one, pins
//       --picked (suite_timings_ci.sh pick) and adopts the oldest after
//       re-reading. Writes `suite_timings=<id or empty>` and `table=<label>`
//       to $GITHUB_OUTPUT. --read-only (fork PR): neither reads nor writes,
//       the pick as before.
//   dart tool/unit_status_ci.dart check --file-shard=<i>/<n> --suite-timings=<table.json>
//       --table=<label> [--read-only]
//       [--setup-anyway=true|false]
//       A hosted shard, before its setup: writes `digest=`, `run=true|false`
//       (false: the unit is already success for this digest) and `setup=`
//       (run, or --setup-anyway) to $GITHUB_OUTPUT.
//       --read-only (fork PR): run=true without reading.
//   dart tool/unit_status_ci.dart post --file-shard=<i>/<n> --suite-timings=<table.json>
//       --table=<label> --digest=<d> [--target-url=URL]
//       A hosted shard whose tests passed: recomputes the digest (it must be
//       --digest: the tree did not change under the job) and posts the unit
//       success.
//   dart tool/unit_status_ci.dart gate --workflow=<main.yml>
//       main.yml units-green: exit 0 when every unit of HEAD_SHA is success
//       for one digest, else 1. The unit count is the workflow's unit-tests
//       matrix (parseUnitShardCount), never written a second time.
//   dart tool/unit_status_ci.dart partition --total=<n> [--suite-timings=<table.json>]
//       Prints {"digest": d, "shards": [[paths]...]} of the suites under
//       test/ (run from fushi/).
//
// Environment for the status commands: GITHUB_REPOSITORY (owner/name),
// HEAD_SHA (the commit the statuses live on), GH_TOKEN for gh.
import 'dart:convert';
import 'dart:io';

import 'test_flow/local_gate_status.dart' show runGh;
import 'test_flow/suite_timings.dart';
import 'test_flow/test_file_shards.dart';
import 'test_flow/unit_status.dart';

const String _usage =
    'usage: dart tool/unit_status_ci.dart '
    '(pin --picked=<id> | check --file-shard=i/n --suite-timings=F --table=L | '
    'post --file-shard=i/n --suite-timings=F --table=L --digest=D | '
    'gate --workflow=main.yml | partition --total=n [--suite-timings=F]) [--read-only]';

Future<void> main(List<String> args) async {
  if (args.isEmpty) _fail(_usage, 64);
  final String command = args.first;
  final Map<String, String> o = <String, String>{};
  final Set<String> flags = <String>{};
  for (final String a in args.skip(1)) {
    final int eq = a.indexOf('=');
    if (a.startsWith('--') && eq > 2) {
      o[a.substring(2, eq)] = a.substring(eq + 1);
    } else if (a == '--read-only') {
      flags.add('read-only');
    } else {
      _fail('unknown argument $a\n$_usage', 64);
    }
  }
  final bool readOnly = flags.contains('read-only');
  switch (command) {
    case 'pin':
      await _pin(o['picked'] ?? '', readOnly: readOnly);
    case 'check':
      await _check(o, readOnly: readOnly);
    case 'post':
      await _post(o);
    case 'gate':
      final String? workflow = o['workflow'];
      if (workflow == null) _fail('gate needs --workflow=<main.yml>', 64);
      final int? total = parseUnitShardCount(File(workflow).readAsStringSync());
      if (total == null) {
        _fail('no unit-tests shard matrix in $workflow', 65);
      }
      await _gate(total);
    case 'partition':
      final ({String digest, List<List<String>> shards}) p = _partition(
        _int(o, 'total'),
        o['suite-timings'],
      );
      stdout.writeln(
        jsonEncode(<String, Object>{'digest': p.digest, 'shards': p.shards}),
      );
    default:
      _fail(_usage, 64);
  }
}

({String digest, List<List<String>> shards}) _partition(
  int total,
  String? timingsPath,
) {
  if (timingsPath != null && !File(timingsPath).existsSync()) {
    _fail('no such timing table: $timingsPath', 64);
  }
  final TestFilePartition p = appTestFilePartition(
    total: total,
    timingsPath: timingsPath,
  );
  if (p.shards.any((List<String> s) => s.isEmpty)) {
    _fail('a shard of $total is empty (${p.weights.length} suites)', 64);
  }
  return (digest: partitionDigest(p.shards), shards: p.shards);
}

Future<void> _pin(String picked, {required bool readOnly}) async {
  final String pickedLabel = tableLabel(picked);
  if (readOnly) {
    stdout.writeln(
      'Units: fork PR, table $pickedLabel (no pin read or written)',
    );
    _output(<String, String>{
      'suite_timings': picked.trim(),
      'table': pickedLabel,
    });
    return;
  }
  final String repo = _env('GITHUB_REPOSITORY');
  final String sha = _env('HEAD_SHA');
  String? label = pinnedTable(await _statuses(repo, sha));
  if (label == null) {
    await _gh(
      tablePinCommand(repo: repo, sha: sha, table: pickedLabel, by: 'hosted'),
    );
    // Re-read: a side that pinned first (the local gate) wins.
    label = pinnedTable(await _statuses(repo, sha)) ?? pickedLabel;
  }
  stdout.writeln(
    'Units of $sha: table $label'
    '${label == pickedLabel ? '' : ' (pinned earlier; the newest pick was $pickedLabel)'}',
  );
  _output(<String, String>{
    'suite_timings': tableArtifactId(label)!,
    'table': label,
  });
}

Future<void> _check(Map<String, String> o, {required bool readOnly}) async {
  final TestFileShard shard = _shard(o);
  final String table = _table(o);
  final ({String digest, List<List<String>> shards}) p = _partition(
    shard.total,
    _required(o, 'suite-timings'),
  );
  final bool run = readOnly
      ? true
      : unitShouldRun(
          await _statuses(_env('GITHUB_REPOSITORY'), _env('HEAD_SHA')),
          index: shard.index,
          total: shard.total,
          digest: p.digest,
          trusted: true,
        );
  stdout.writeln(
    'Unit ${unitContext(shard.index, shard.total)}: digest ${p.digest}, table '
    '$table, ${p.shards[shard.index].length} suites; '
    '${run ? 'not green yet, running it' : 'already success for this digest, skipping it'}',
  );
  if (!run) {
    stdout.writeln(
      '::notice title=Unit already green::${unitContext(shard.index, shard.total)} '
      'is success for digest ${p.digest} on this commit; not running it again',
    );
  }
  _output(<String, String>{
    'digest': p.digest,
    'run': '$run',
    // The job prepares (pub get, native libs) when it runs the unit or has
    // other tests to run anyway (--setup-anyway=true: shard 0's GPU tests).
    'setup': '${run || o['setup-anyway'] == 'true'}',
  });
}

Future<void> _post(Map<String, String> o) async {
  final TestFileShard shard = _shard(o);
  final String table = _table(o);
  final String expected = _required(o, 'digest');
  final ({String digest, List<List<String>> shards}) p = _partition(
    shard.total,
    _required(o, 'suite-timings'),
  );
  if (p.digest != expected) {
    _fail(
      'the partition changed under the job: digest ${p.digest}, the unit ran '
      'with $expected; not posting',
      1,
    );
  }
  final String repo = _env('GITHUB_REPOSITORY');
  final String sha = _env('HEAD_SHA');
  await _gh(
    unitStatusCommand(
      repo: repo,
      sha: sha,
      index: shard.index,
      total: shard.total,
      description: unitDescription(
        digest: p.digest,
        table: table,
        by: 'hosted',
        detail: '${p.shards[shard.index].length} suites green',
      ),
      targetUrl: o['target-url'],
    ),
  );
  stdout.writeln(
    '${unitContext(shard.index, shard.total)}: success (${p.digest})',
  );
}

Future<void> _gate(int total) async {
  final List<CommitStatus> statuses = await _statuses(
    _env('GITHUB_REPOSITORY'),
    _env('HEAD_SHA'),
  );
  final String? digest = fullyGreenDigest(statuses, total: total);
  if (digest != null) {
    stdout.writeln('Every unit of $total is success for digest $digest.');
    return;
  }
  final Set<String> seen = <String>{
    for (final CommitStatus s in statuses)
      if (parseUnitContext(s.context)?.total == total && s.digest != null)
        s.digest!,
  };
  final String detail = seen.isEmpty
      ? 'no unit status at all'
      : <String>[
          for (final String d in seen)
            '$d missing ${unitsNotGreen(statuses, total: total, digest: d).join(',')}',
        ].join('; ');
  stdout.writeln(
    '::error title=Units not green::not every unit-tests/<i>-of-$total is '
    'success for one digest ($detail); gate is not set',
  );
  exit(1);
}

Future<List<CommitStatus>> _statuses(String repo, String sha) async =>
    parseStatusLines(await _gh(statusListCommand(repo: repo, sha: sha)));

Future<String> _gh(List<String> args) async {
  final ProcessResult r = await runGh(args);
  if (r.exitCode != 0) {
    _fail(
      'gh ${args.take(4).join(' ')} failed (${r.exitCode}): ${r.stderr}',
      1,
    );
  }
  return '${r.stdout}';
}

void _output(Map<String, String> values) {
  final String? path = Platform.environment['GITHUB_OUTPUT'];
  final String lines = values.entries
      .map((MapEntry<String, String> e) => '${e.key}=${e.value}\n')
      .join();
  if (path == null || path.isEmpty) {
    stdout.write(lines);
  } else {
    File(path).writeAsStringSync(lines, mode: FileMode.append);
  }
}

TestFileShard _shard(Map<String, String> o) {
  final TestFileShard? s = TestFileShard.tryParse(_required(o, 'file-shard'));
  if (s == null) _fail('invalid --file-shard=${o['file-shard']}', 64);
  return s;
}

String _table(Map<String, String> o) {
  final String label = _required(o, 'table');
  if (tableArtifactId(label) == null) _fail('invalid --table=$label', 64);
  return label;
}

int _int(Map<String, String> o, String name) {
  final int? v = int.tryParse(_required(o, name));
  if (v == null || v < 1) _fail('invalid --$name=${o[name]}', 64);
  return v;
}

String _required(Map<String, String> o, String name) {
  final String? v = o[name];
  if (v == null || v.isEmpty) _fail('--$name is required\n$_usage', 64);
  return v;
}

String _env(String name) {
  final String? v = Platform.environment[name];
  if (v == null || v.isEmpty) _fail('\$$name is not set', 64);
  return v;
}

Never _fail(String message, int code) {
  stderr.writeln(message);
  exit(code);
}
