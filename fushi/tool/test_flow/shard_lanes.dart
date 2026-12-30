// Several batches of one CI test shard at the same time, each in a checkout
// of its own.
//
// Why: a batch is one `flutter test --experimental-faster-testing
// --concurrency=1` process whose suites share one UI thread, so on a four-core
// runner most of the machine stood idle while the shard's batches ran one after
// another. Two `flutter test` runs cannot share a directory: both write
// build/unit_test_assets, build/native_assets and .dart_tool/hooks_runner, and
// suites write beside their sources too (sched/sched_local_checkouts.dart has
// the same finding for local batches). A runner is thrown away after the job,
// so a plain copy of the prepared checkout is enough here: no lock, no
// clean-up, no second `pub get`.
import 'dart:async';
import 'dart:io';

/// A checkout batches run in, one at a time.
class ShardLane {
  const ShardLane({
    required this.number,
    required this.directory,
    this.checkout,
    this.copy,
  });

  /// 0: the checkout this tool was started in.
  final int number;

  /// The package directory a batch runs in.
  final String directory;

  /// The original and the copy this lane runs in; null for lane 0.
  final String? checkout;
  final String? copy;

  String get label => copy == null ? '' : '[lane $number] ';

  /// [line] of a test process with this copy's paths as the original's: what
  /// reads the log (suite timings, failure summary) knows one checkout.
  String asCheckout(String line) {
    final String? from = copy;
    return from == null ? line : line.replaceAll('$from/', '$checkout/');
  }
}

/// Where lane [number] of [checkout] is: beside it, so relative paths out of
/// the checkout mean the same.
String shardLanePath(String checkout, int number) => '$checkout.lane$number';

/// The lanes for [batches] processes: at most [wanted], never more than there
/// are batches, and one anywhere but on a hosted Linux runner. Copies are made before anything runs, since a running batch
/// writes the original.
Future<List<ShardLane>> openShardLanes({
  required int wanted,
  required int batches,
  required String? checkout,
  required void Function(String line) log,
}) async {
  final String here = Directory.current.path;
  final List<ShardLane> lanes = <ShardLane>[
    ShardLane(number: 0, directory: here),
  ];
  final int count = wanted < batches ? wanted : batches;
  if (count < 2) return lanes;
  if (!Platform.isLinux || Platform.environment['GITHUB_ACTIONS'] != 'true') {
    // A copy is left behind, and the memory for two processes is the runner's
    // swap. Elsewhere the scheduler runs batches in checkouts of its own.
    log('--lanes=$wanted: one lane, this is no hosted Linux runner');
    return lanes;
  }
  if (checkout == null || !here.startsWith('$checkout/')) {
    throw StateError('--lanes: $here is not inside a checkout ($checkout)');
  }
  final Stopwatch took = Stopwatch()..start();
  lanes.addAll(
    await Future.wait(<Future<ShardLane>>[
      for (int n = 1; n < count; n++) _copy(checkout, here, n),
    ]),
  );
  log('$count lanes ready in ${took.elapsed.inSeconds} s');
  return lanes;
}

Future<ShardLane> _copy(String checkout, String here, int number) async {
  final String copy = shardLanePath(checkout, number);
  final ProcessResult r = await Process.run('cp', <String>[
    '-a',
    '--reflink=auto',
    '--no-target-directory',
    checkout,
    copy,
  ]);
  if (r.exitCode != 0) {
    throw ProcessException(
      'cp',
      <String>[checkout, copy],
      '${r.stderr}',
      r.exitCode,
    );
  }
  return ShardLane(
    number: number,
    directory: here.replaceFirst(checkout, copy),
    checkout: checkout,
    copy: copy,
  );
}

/// Runs batches `0..count-1` in order, each in the first lane that is free.
/// Every batch runs, whatever an earlier one came to; an error thrown by
/// [run] is rethrown once all lanes are done.
Future<void> runInLanes(
  List<ShardLane> lanes,
  int count,
  Future<void> Function(ShardLane lane, int batch) run,
) async {
  int next = 0;
  Future<void> serve(ShardLane lane) async {
    while (next < count) {
      await run(lane, next++);
    }
  }

  await Future.wait(lanes.map(serve));
}
