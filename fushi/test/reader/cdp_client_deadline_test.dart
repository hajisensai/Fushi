@Tags(<String>['chrome'])
library;

import 'package:flutter_test/flutter_test.dart';

import '../helpers/node_runtime.dart';

/// The browser driver (tool/reader_pitch_headless/cdp_client.mjs) has one time
/// limit, that of its whole process, and no answer that cannot come any more is
/// waited for. A command had 30 s of its own, which a busy machine used up with
/// Chrome at work (release run 53103587807).
void main() {
  final NodeTestRuntime runtime = NodeTestRuntime.probe(needsChrome: true);

  Future<(NodeHarnessResult, Duration)> run(
    String how, {
    required Duration timeout,
  }) async {
    final Stopwatch watch = Stopwatch()..start();
    final NodeHarnessResult r = await runNodeHarness(
      runtime.requireNode(),
      'test/reader/cdp_client_deadline_harness.mjs',
      null,
      arguments: <String>[how],
      timeout: timeout,
    );
    printOnFailure('${r.exitCode} ${r.stdout}\n${r.stderr}');
    return (r, watch.elapsed);
  }

  test(
    'at the end of its time the process says what it waited for, before its '
    'owner kills it',
    () async {
      final (NodeHarnessResult r, _) = await run(
        'never',
        timeout: const Duration(seconds: 25),
      );
      expect(r.exitCode, 1);
      expect(r.stderr, contains('HARNESS TIMEOUT: not done 20000 ms'));
      expect(r.stderr, contains('waiting for Runtime.evaluate for '));
    },
    timeout: const Timeout(Duration(seconds: 60)),
    skip: runtime.skipReason,
  );

  for (final (String how, String says) in <(String, String)>[
    ('Browser.close', 'waiting for Runtime.evaluate'),
    ('Page.crash', 'the renderer of the page crashed'),
  ]) {
    test(
      '$how: what waits for an answer fails at once',
      () async {
        final (NodeHarnessResult r, Duration took) = await run(
          how,
          timeout: const Duration(seconds: 80),
        );
        expect(r.exitCode, 1);
        expect(r.stderr, contains(says));
        expect(r.stderr, isNot(contains('HARNESS TIMEOUT')));
        expect(took, lessThan(const Duration(seconds: 70)));
      },
      timeout: const Timeout(Duration(seconds: 90)),
      skip: runtime.skipReason,
    );
  }
}
