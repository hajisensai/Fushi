@Tags(<String>['chrome'])
library;

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_content_styles.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi_core/fushi_core.dart';

import '../helpers/node_runtime.dart';
import '../helpers/reader_engine_sources.dart';

void main() {
  final NodeTestRuntime runtime = NodeTestRuntime.probe(needsChrome: true);
  for (final ReaderViewMode mode in ReaderViewMode.values) {
    test(
      '${mode.storedName} retains position across docked insets',
      skip: runtime.skipReason,
      () async {
        final String node = runtime.requireNode();
        final FushiDatabase db = FushiDatabase.forTesting(
          DatabaseConnection(NativeDatabase.memory()),
        );
        addTearDown(db.close);
        final ReaderSettings settings = ReaderSettings(db);
        await settings.refreshFromDb();
        await settings.setViewMode(mode);
        final Map<String, String> styles = <String, String>{};
        for (final String writing in <String>['horizontal-tb', 'vertical-rl']) {
          await settings.setWritingMode(writing);
          styles[writing] = ReaderContentStyles.css(settings: settings);
        }
        final NodeHarnessResult result = await runNodeHarness(
          node,
          'test/reader/reader_docked_toolbar_reanchor_harness.mjs',
          <String, Object>{
            'mode': mode.storedName,
            'engine': readerEngineShellScript(mode),
            'styles': styles,
          },
          timeout: const Duration(seconds: 90),
        );
        expect(
          result.exitCode,
          0,
          reason: '${result.stdout}\n${result.stderr}',
        );
        expect(result.stdout, contains('PASS both writing modes'));
      },
    );
  }
}
