/// The shards of the PR fast gate (main.yml's affected-tests) that a machine of
/// ours has run green, as commit statuses. Written here, by the trusted
/// scheduler's local_gate.dart --assist-hosted alone, after it read the logs;
/// read by tool/ci_shard_reuse.py in the hosted run, which then leaves that
/// shard out. As with unit_status.dart, only ever success.
///
/// How many shards there are and how their tests are chosen is written once, in
/// the commit's own main.yml ([AffectedPlan.parse]).
library;

import 'dart:convert';

import 'sha256_hex.dart';
import 'unit_status.dart';

const String kAffectedContextPrefix = 'affected-tests/';

/// Also in tool/ci_shard_reuse.py.
const String kAffectedScheme = 'fushi-affected-v1';

final RegExp _inputsField = RegExp(r'(?:^|\s)inputs=([0-9a-f]{16})(?=\s|$)');
final RegExp _hosted = RegExp(r'^affected-tests \((\d+)/(\d+)\)$');

/// What main.yml says of its affected-tests.
class AffectedPlan {
  const AffectedPlan(this.total, this.flags);

  final int total;

  /// Of pre_push_check.dart: the ones that choose the tests.
  final List<String> flags;

  /// Null: a workflow from before its shards could be shared.
  static AffectedPlan? parse(String mainWorkflow) {
    String? value(String name) => RegExp(
      "^ {2}$name: '([^'\\n]+)'\\s*\$",
      multiLine: true,
    ).firstMatch(mainWorkflow)?.group(1);
    final int? total = int.tryParse(value('AFFECTED_SHARDS') ?? '');
    final String? flags = value('AFFECTED_FLAGS');
    if (total == null || total < 1 || flags == null) return null;
    return AffectedPlan(total, flags.trim().split(RegExp(r'\s+')));
  }

  String context(int index) => '$kAffectedContextPrefix$index-of-$total';

  /// See inputs_digest in tool/ci_shard_reuse.py.
  String inputs(Iterable<String> changed) {
    final List<List<int>> paths = <List<int>>[
      for (final String p in changed.map((String p) => p.trim()).toSet())
        if (p.isNotEmpty) utf8.encode(p),
    ]..sort(_byBytes);
    return sha256Hex(<int>[
      ...utf8.encode('$kAffectedScheme\n${flags.join(' ')}\n'),
      for (final List<int> p in paths) ...<int>[...p, 10],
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

  /// The shards the hosted run of [sha] has made and not begun, of the check
  /// runs [checks] (local_gate.dart hostedChecks). A second one of a name that
  /// is further along counts more than a queued copy.
  Set<int> queued(List<Map<String, dynamic>> checks, String sha) =>
      _shards(checks, sha, waiting: true).difference(begun(checks, sha));

  /// The shards a hosted machine runs or ran.
  Set<int> begun(List<Map<String, dynamic>> checks, String sha) =>
      _shards(checks, sha, waiting: false);

  Set<int> _shards(
    List<Map<String, dynamic>> checks,
    String sha, {
    required bool waiting,
  }) => <int>{
    for (final Map<String, dynamic> row in checks)
      if (row['app'] == 'github-actions' &&
          row['head_sha'] == sha &&
          (row['status'] == 'queued') == waiting)
        if (_hosted.firstMatch('${row['name']}') case final RegExpMatch m)
          if (int.parse(m[2]!) == total && int.parse(m[1]!) < total)
            int.parse(m[1]!),
  };
}

int _byBytes(List<int> a, List<int> b) {
  for (int i = 0; i < a.length && i < b.length; i++) {
    if (a[i] != b[i]) return a[i] - b[i];
  }
  return a.length - b.length;
}
