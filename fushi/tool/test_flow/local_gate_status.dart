// Writing the merge gate's commit statuses so that GitHub ends up showing
// what the gate concluded (tool/local_gate.dart, 2026-12-08).
//
// Why: a status POST lost its connection (EOF); that item stayed `pending`
// on GitHub while the gate had judged it green here, and only stderr said
// so. The final `gate` POST can hit the same. A status write is an
// idempotent POST (the newest status of a context wins), so after a network
// failure it is retried, a bounded number of times. Then, before the gate
// exits, what GitHub shows for every context this run wrote is read back and
// compared with what the run meant it to show; a difference is written again.
// A status that is still not what it should be makes the gate exit
// [kLocalGateStatusNotWritten] naming the context -- never a silent green
// here and pending there.
//
// Pure apart from the runner it is given; unit-tested in
// test/tools/local_gate_status_test.dart.
import 'dart:convert';
import 'dart:io';

/// local_gate's exit code when a status could not be brought to what the
/// gate concluded (EX_IOERR). Distinct from every other exit of the gate.
const int kLocalGateStatusNotWritten = 74;

/// How many times one status write is tried.
const int kStatusWriteAttempts = 4;

/// Runs `gh` with these arguments.
typedef GhRunner = Future<ProcessResult> Function(List<String> args);

/// Runs `gh [args]` with its output decoded as UTF-8 -- what gh writes on
/// every platform. The default ([systemEncoding]) is the ANSI code page on
/// Windows (GBK here), which mangles any non-ASCII byte in the JSON gh
/// returns (a status description with `…` broke `jsonDecode` and the gate
/// crashed before writing `gate`). Every gh call under fushi/tool goes
/// through this or [runGhSync]; local_gate_status_test keeps it that way.
Future<ProcessResult> runGh(List<String> args) =>
    Process.run('gh', args, stdoutEncoding: utf8, stderrEncoding: utf8);

/// [runGh], synchronously.
ProcessResult runGhSync(List<String> args) =>
    Process.runSync('gh', args, stdoutEncoding: utf8, stderrEncoding: utf8);

/// The wait before try [n] (n >= 2): 2 s, 4 s, 8 s ...
Duration statusRetryDelay(int n) => Duration(seconds: 1 << (n - 1));

/// What one context should show: its state and the `gh` arguments that
/// write it.
typedef GateStatusWant = ({String state, List<String> command});

/// Every status this run wrote, the newest wanted state of each context, and
/// which writes failed for good.
class GateStatusBook {
  GateStatusBook(
    this._gh, {
    this.attempts = kStatusWriteAttempts,
    Duration Function(int n) delay = statusRetryDelay,
    void Function(String line)? log,
  }) : _delay = delay,
       _log = log ?? stderr.writeln;

  final GhRunner _gh;
  final int attempts;
  final Duration Function(int n) _delay;
  final void Function(String line) _log;

  final Map<String, GateStatusWant> _want = <String, GateStatusWant>{};

  /// The contexts whose newest write failed every try.
  final Set<String> failed = <String>{};

  /// The newest wanted state per context.
  Map<String, String> get wanted => <String, String>{
    for (final MapEntry<String, GateStatusWant> e in _want.entries)
      e.key: e.value.state,
  };

  /// Writes [context] = [state] with [command] (a `gh api ... statuses`
  /// call), trying up to [attempts] times. Whether it was written.
  Future<bool> write(String context, String state, List<String> command) async {
    _want[context] = (state: state, command: command);
    final bool ok = await _tryRun(command, 'write $context=$state');
    if (ok) {
      failed.remove(context);
    } else {
      failed.add(context);
    }
    return ok;
  }

  Future<bool> _tryRun(List<String> command, String what) async =>
      (await _tryOutput(command, what)) != null;

  /// The command's stdout, or null when every try failed.
  Future<String?> _tryOutput(List<String> command, String what) async {
    for (int n = 1; n <= attempts; n++) {
      if (n > 1) await Future<void>.delayed(_delay(n));
      final ProcessResult r;
      try {
        r = await _gh(command);
      } on ProcessException catch (e) {
        _log('local_gate: $what, try $n/$attempts: $e');
        continue;
      }
      if (r.exitCode == 0) return '${r.stdout}';
      _log(
        'local_gate: $what, try $n/$attempts: exit ${r.exitCode} '
        '${'${r.stderr}'.trim()}',
      );
    }
    return null;
  }

  /// Reads back what GitHub shows on [sha] of [repo] for every context this
  /// run wrote and writes again each that differs. Returns the contexts that
  /// still do not show what this run concluded (empty: all agree), or null
  /// when GitHub could not be read at all.
  Future<List<String>?> reconcile({
    required String repo,
    required String sha,
  }) async {
    if (_want.isEmpty) return const <String>[];
    final List<String> read = <String>[
      'api',
      'repos/$repo/commits/$sha/status?per_page=100',
    ];
    final String? first = await _tryOutput(read, 'read back the statuses');
    if (first == null) return null;
    final List<String> differ = statusMismatches(
      wanted,
      parseCombinedStatuses(first),
    );
    if (differ.isEmpty) return const <String>[];
    for (final String c in differ) {
      _log(
        'local_gate: GitHub does not show $c = ${_want[c]!.state}; '
        'writing it again',
      );
      await write(c, _want[c]!.state, _want[c]!.command);
    }
    final String? again = await _tryOutput(read, 'read back the statuses');
    if (again == null) return null;
    return statusMismatches(wanted, parseCombinedStatuses(again));
  }
}

/// Context -> state of `GET repos/<repo>/commits/<sha>/status` (the newest
/// status of each context).
Map<String, String> parseCombinedStatuses(String json) {
  final Object? j = jsonDecode(json);
  final Object? list = j is Map<String, Object?> ? j['statuses'] : null;
  return <String, String>{
    if (list is List<Object?>)
      for (final Object? s in list)
        if (s is Map<String, Object?>) '${s['context']}': '${s['state']}',
  };
}

/// The contexts of [want] that [got] does not show in that state, sorted.
List<String> statusMismatches(
  Map<String, String> want,
  Map<String, String> got,
) => <String>[
  for (final MapEntry<String, String> e in want.entries)
    if (got[e.key] != e.value) e.key,
]..sort();
