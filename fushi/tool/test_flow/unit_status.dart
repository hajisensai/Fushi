/// The full unit-test suite as work units shared by the hosted CI shards and
/// the local merge gate, recorded as commit statuses.
///
/// A full run splits `fushi/test` into `n` file shards ([appTestFilePartition],
/// the same function the hosted shards and `dart tool/test_file_shard.dart`
/// use). Shard `i` of `n` of a commit is one **unit**; it is done when the
/// commit carries a success status `unit-tests/<i>-of-<n>` whose description
/// names the partition's [partitionDigest]. Either side -- a hosted
/// `unit-tests (i/n)` job (main.yml) or the local gate (tool/local_gate.dart)
/// -- skips a unit that is already done and posts success after running one
/// green, so the two split the suite instead of each running all of it.
/// `gate` (the one status the develop ruleset requires) is set by either side
/// only when every unit is success for one digest ([fullyGreenDigest]).
///
/// Rules every writer keeps (statuses of a context are "latest wins"):
/// * A unit status is only ever written as success ([unitStatusCommand] has
///   no state parameter). A red unit stays the responsibility of whoever ran
///   it (its job is red / its local-gate item is red); a failure or pending
///   would hide the other side's green.
/// * The digest is over the partition itself (every shard's file list), so a
///   unit greened under another timing table, shard count or test tree can
///   never count for this one.
/// * Both sides must partition by the same timing table. The first side to
///   need it pins the table in [kUnitTableContext] ([tablePinCommand]); a
///   later side adopts the oldest pin ([pinnedTable]). Two sides racing to pin
///   both re-read after writing and converge on the oldest; if they still
///   diverge, their digests differ and they just do not share (never mix).
///
/// Trust: only the existing trusted writers post statuses (main.yml's
/// GITHUB_TOKEN on same-repository runs; `gh` of a user with push rights
/// locally). A fork PR's token is read-only: its hosted shards neither skip
/// nor post.
///
/// Only dart:* imports (and tool libraries with only dart:* imports): the CI
/// runs it with a bare Dart SDK and no pub get.
library;

import 'dart:convert';

import '../patched_pub.dart' show sha256Hex;

/// Prefix of every unit status context.
const String kUnitContextPrefix = 'unit-tests/';

/// The context that pins the timing table of a commit's units.
const String kUnitTableContext = 'unit-tests/table';

/// The tags both sides exclude from a unit (`--exclude-tags`): golden image
/// tests only match on the reference platform (fushi/dart_test.yaml). Part of
/// the digest, so changing what a unit runs changes what it is.
const String kUnitExcludeTags = 'golden';

/// Bumped when the meaning of a unit changes in a way the file lists do not
/// show (how a unit is run, how the digest is taken).
const String kUnitDigestScheme = 'fushi-unit-v1';

/// Hex digits of a digest.
const int kUnitDigestLength = 16;

/// The table label of the checked-in fushi/tool/test_flow/suite_timings.json.
const String kCheckedInTable = 'checked-in';

/// GitHub rejects a status description over 140 characters.
const int kUnitDescriptionMax = 140;

final RegExp _sha = RegExp(r'^[0-9a-f]{40}$');
final RegExp _unitContext = RegExp(r'^unit-tests/(\d+)-of-(\d+)$');
final RegExp _digestField = RegExp(r'(?:^|\s)digest=([0-9a-f]{16})(?=\s|$)');
final RegExp _tableField = RegExp(r'(?:^|\s)table=(\S+)(?=\s|$)');
final RegExp _artifactLabel = RegExp(r'^artifact:(\d+)$');

/// The status context of unit [index] of [total].
String unitContext(int index, int total) {
  if (total < 1 || index < 0 || index >= total) {
    throw RangeError('unit $index of $total');
  }
  return '$kUnitContextPrefix$index-of-$total';
}

/// `(index, total)` of a unit context, or null for any other context
/// (including [kUnitTableContext]).
({int index, int total})? parseUnitContext(String context) {
  final RegExpMatch? m = _unitContext.firstMatch(context);
  if (m == null) return null;
  final int index = int.parse(m.group(1)!);
  final int total = int.parse(m.group(2)!);
  if (total < 1 || index >= total) return null;
  return (index: index, total: total);
}

/// The digest of a partition: [shards] are the sorted file lists of every
/// shard, in shard order. Anyone holding the same partition computes the same
/// digest on any platform (paths use `/`).
String partitionDigest(List<List<String>> shards) {
  if (shards.isEmpty) throw ArgumentError.value(shards, 'shards', 'empty');
  final StringBuffer b = StringBuffer()
    ..writeln(kUnitDigestScheme)
    ..writeln('exclude-tags=$kUnitExcludeTags')
    ..writeln('shards=${shards.length}');
  for (int i = 0; i < shards.length; i++) {
    b.writeln('[$i]');
    for (final String path in shards[i]) {
      if (path.contains('\n') || path.contains(r'\')) {
        throw ArgumentError.value(path, 'path', 'not a /-separated path');
      }
      b.writeln(path);
    }
  }
  return sha256Hex(utf8.encode(b.toString())).substring(0, kUnitDigestLength);
}

/// The label of a timing table: [kCheckedInTable], or `artifact:<id>` of a
/// `suite-timings` artifact (main.yml plan / suite_timings_ci.sh pick).
String tableLabel(String? artifactId) {
  final String id = (artifactId ?? '').trim();
  if (id.isEmpty) return kCheckedInTable;
  if (!RegExp(r'^\d+$').hasMatch(id)) {
    throw ArgumentError.value(artifactId, 'artifactId', 'not an artifact id');
  }
  return 'artifact:$id';
}

/// The artifact id of a [tableLabel] (empty for the checked-in table), or
/// null when [label] is neither.
String? tableArtifactId(String label) {
  if (label == kCheckedInTable) return '';
  return _artifactLabel.firstMatch(label)?.group(1);
}

/// One commit status, as `gh api repos/<r>/commits/<sha>/statuses` lists it.
class CommitStatus {
  const CommitStatus({
    required this.id,
    required this.context,
    required this.state,
    required this.description,
  });

  /// Throws [FormatException] when [json] is not a status object.
  factory CommitStatus.fromJson(Map<String, dynamic> json) {
    final Object? id = json['id'];
    final Object? context = json['context'];
    final Object? state = json['state'];
    if (id is! int || context is! String || state is! String) {
      throw FormatException('not a commit status: $json');
    }
    return CommitStatus(
      id: id,
      context: context,
      state: state,
      description: (json['description'] as String?) ?? '',
    );
  }

  /// Increases with every status the API creates: orders writes even within
  /// one second (`created_at` has second granularity).
  final int id;
  final String context;
  final String state;
  final String description;

  /// The partition digest this status names, if any.
  String? get digest => _digestField.firstMatch(description)?.group(1);

  /// The timing table label this status names, if any.
  String? get table => _tableField.firstMatch(description)?.group(1);
}

/// The `gh api` arguments that list every status of [sha], one JSON object
/// per line ([parseStatusLines]).
List<String> statusListCommand({required String repo, required String sha}) {
  _checkSha(sha);
  return <String>[
    'api',
    '--paginate',
    'repos/$repo/commits/$sha/statuses?per_page=100',
    '--jq',
    '.[] | {id, context, state, description} | @json',
  ];
}

/// The statuses of [statusListCommand]'s output. Blank lines are skipped; a
/// line that is not a status object throws [FormatException] (a reader that
/// silently drops what it cannot parse would misjudge what is green).
List<CommitStatus> parseStatusLines(String output) {
  final List<CommitStatus> out = <CommitStatus>[];
  for (final String raw in const LineSplitter().convert(output)) {
    final String line = raw.trim();
    if (line.isEmpty) continue;
    Object? decoded = jsonDecode(line);
    // An older gh prints a string result quoted.
    if (decoded is String) decoded = jsonDecode(decoded);
    if (decoded is! Map<String, dynamic>) {
      throw FormatException('not a status line: $line');
    }
    out.add(CommitStatus.fromJson(decoded));
  }
  return out;
}

/// Whether unit [index] of [total] is done for [digest]: some success status
/// of its context names [digest]. Any one counts, not only the latest: a later
/// success for another digest (another table) does not undo this one, and
/// nothing ever writes a non-success to a unit.
bool unitGreen(
  List<CommitStatus> statuses, {
  required int index,
  required int total,
  required String digest,
}) {
  final String context = unitContext(index, total);
  return statuses.any(
    (CommitStatus s) =>
        s.context == context && s.state == 'success' && s.digest == digest,
  );
}

/// Whether a hosted shard runs its unit: always when it cannot trust the
/// statuses ([trusted] false: a fork PR, whose behaviour is unchanged), else
/// only when the unit is not done yet for [digest].
bool unitShouldRun(
  List<CommitStatus> statuses, {
  required int index,
  required int total,
  required String digest,
  required bool trusted,
}) {
  if (!trusted) return true;
  return !unitGreen(statuses, index: index, total: total, digest: digest);
}

/// A digest for which every unit `0..total-1` is done, or null. [prefer] is
/// returned when it qualifies (the caller's own partition); otherwise the
/// smallest qualifying digest, so the answer does not depend on status order.
String? fullyGreenDigest(
  List<CommitStatus> statuses, {
  required int total,
  String? prefer,
}) {
  bool covers(String d) => <int>[
    for (int i = 0; i < total; i++) i,
  ].every((int i) => unitGreen(statuses, index: i, total: total, digest: d));
  if (prefer != null && covers(prefer)) return prefer;
  final String first = unitContext(0, total);
  final List<String> candidates = <String>{
    for (final CommitStatus s in statuses)
      if (s.context == first && s.state == 'success' && s.digest != null)
        s.digest!,
  }.toList()..sort();
  for (final String d in candidates) {
    if (covers(d)) return d;
  }
  return null;
}

/// The units of `0..total-1` not done for [digest].
List<int> unitsNotGreen(
  List<CommitStatus> statuses, {
  required int total,
  required String digest,
}) => <int>[
  for (int i = 0; i < total; i++)
    if (!unitGreen(statuses, index: i, total: total, digest: digest)) i,
];

/// The pinned table label of the commit: the oldest (lowest id) success
/// status of [kUnitTableContext] whose table label is well formed, or null.
/// The oldest, not the latest, so that two sides that raced to pin converge
/// once each has re-read after its own write.
String? pinnedTable(List<CommitStatus> statuses) {
  CommitStatus? oldest;
  for (final CommitStatus s in statuses) {
    if (s.context != kUnitTableContext || s.state != 'success') continue;
    final String? label = s.table;
    if (label == null || tableArtifactId(label) == null) continue;
    if (oldest == null || s.id < oldest.id) oldest = s;
  }
  return oldest?.table;
}

/// [description] as one line within what the statuses API accepts.
String clipUnitDescription(String description) {
  final String oneLine = description.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (oneLine.length <= kUnitDescriptionMax) return oneLine;
  return '${oneLine.substring(0, kUnitDescriptionMax - 1)}…';
}

/// A unit status description: the digest and table first (they must survive
/// [clipUnitDescription]), then who ran it and a free-form [detail].
String unitDescription({
  required String digest,
  required String table,
  required String by,
  String detail = '',
}) {
  if (!RegExp('^[0-9a-f]{$kUnitDigestLength}\$').hasMatch(digest)) {
    throw ArgumentError.value(digest, 'digest');
  }
  if (tableArtifactId(table) == null) throw ArgumentError.value(table, 'table');
  return clipUnitDescription('digest=$digest table=$table $by $detail');
}

/// The `gh api` arguments that mark unit [index] of [total] of [sha] green.
/// There is deliberately no state parameter: a unit is only ever written
/// success (see the library comment).
List<String> unitStatusCommand({
  required String repo,
  required String sha,
  required int index,
  required int total,
  required String description,
  String? targetUrl,
}) {
  _checkSha(sha);
  final String d = clipUnitDescription(description);
  if (_digestField.firstMatch(d) == null) {
    throw ArgumentError.value(description, 'description', 'names no digest');
  }
  return <String>[
    'api',
    '--method',
    'POST',
    'repos/$repo/statuses/$sha',
    '-f',
    'state=success',
    '-f',
    'context=${unitContext(index, total)}',
    '-f',
    'description=$d',
    if (targetUrl != null) ...<String>['-f', 'target_url=$targetUrl'],
  ];
}

/// The `gh api` arguments that pin [table] as the timing table of [sha]'s
/// units (success only, like every unit status).
List<String> tablePinCommand({
  required String repo,
  required String sha,
  required String table,
  required String by,
}) {
  _checkSha(sha);
  if (tableArtifactId(table) == null) throw ArgumentError.value(table, 'table');
  return <String>[
    'api',
    '--method',
    'POST',
    'repos/$repo/statuses/$sha',
    '-f',
    'state=success',
    '-f',
    'context=$kUnitTableContext',
    '-f',
    'description=${clipUnitDescription('table=$table pinned by $by')}',
  ];
}

/// The unit shard count of main.yml's `unit-tests` matrix -- the one place
/// it is written (the job's name, `--file-shard` and the unit contexts all
/// take `strategy.job-total`): the `shard: [0, 1, ...]` list right above the
/// job's `name: unit-tests (` line. Null when absent (a commit from before
/// units, or a malformed workflow) or not `0..n-1`.
int? parseUnitShardCount(String mainWorkflow) {
  final RegExpMatch? m = RegExp(
    r'^\s*shard: \[([\d,\s]*)\]\s*\n\s*name: unit-tests \(',
    multiLine: true,
  ).firstMatch(mainWorkflow);
  if (m == null) return null;
  final List<int?> shards = <int?>[
    for (final String e in m.group(1)!.split(','))
      if (e.trim().isNotEmpty) int.tryParse(e.trim()),
  ];
  for (int i = 0; i < shards.length; i++) {
    if (shards[i] != i) return null;
  }
  return shards.isEmpty ? null : shards.length;
}

void _checkSha(String sha) {
  if (!_sha.hasMatch(sha)) {
    throw ArgumentError.value(sha, 'sha', 'a full 40-hex commit id');
  }
}
