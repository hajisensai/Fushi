import 'dart:io';

import 'test_flow/comprehensive_test_executor.dart';
import 'test_flow/comprehensive_test_matrix.dart';
import 'test_flow/comprehensive_test_reporter.dart';
import 'test_flow/heavy_job.dart' show locateCheckoutRoot;
import 'test_flow/host_native_libs.dart';

Future<void> main(List<String> args) async {
  final _RunnerOptions options = _RunnerOptions.parse(args);
  final HostPlatformId host = _hostPlatform();
  final Set<TestPlatformId> platforms = options.platforms;
  final Set<ScenarioId> scenarios = options.scenarios;
  final String outputDir =
      options.reportDir ??
      '../.codex-test/comprehensive/${DateTime.now().toIso8601String().replaceAll(':', '-')}';

  final ComprehensiveReport report;
  if (options.dryRun) {
    report = buildDryRunReport(
      matrix: buildComprehensiveMatrix(),
      selectedPlatforms: platforms,
      selectedScenarios: scenarios,
      hostPlatform: host,
    );
  } else {
    // The scenarios start `flutter test` / `flutter drive` here: the prebuilt
    // native libraries must be what this source builds first
    // (test_flow/host_native_libs.dart).
    final String? checkout = locateCheckoutRoot();
    if (checkout != null) {
      final HostNativeLibsResult native = await ensureHostNativeLibs(
        repoRoot: checkout,
        prepare: runHostNativeStreamed,
      );
      if (!native.ok) {
        stderr.writeln(native.message);
        exit(69);
      }
    }
    report = await buildExecutionReport(
      matrix: buildComprehensiveMatrix(),
      selectedPlatforms: platforms,
      selectedScenarios: scenarios,
      hostPlatform: host,
      outputDir: outputDir,
      streamOutput: options.verboseOutput,
      windowsSmokeBinary: options.windowsSmokeBinary,
    );
  }
  writeComprehensiveReport(report, outputDir);

  stdout.writeln('Comprehensive test report: $outputDir');
  if (report.hasFailures) {
    if (report.entries.isEmpty) {
      stderr.writeln(
        'No scenario matched the selected platforms/scenarios, so nothing '
        'was executed. An empty run is a failure, not a pass.',
      );
    }
    final String summary = renderComprehensiveFailureSummary(report);
    if (summary.isNotEmpty) {
      stderr.writeln(summary);
    }
    exitCode = 1;
  }
}

HostPlatformId _hostPlatform() {
  if (Platform.isLinux) return HostPlatformId.linux;
  if (Platform.isWindows) return HostPlatformId.windows;
  if (Platform.isMacOS) return HostPlatformId.macos;
  throw UnsupportedError(
    'Unsupported host platform: ${Platform.operatingSystem}',
  );
}

class _RunnerOptions {
  const _RunnerOptions({
    required this.platforms,
    required this.scenarios,
    required this.dryRun,
    required this.reportDir,
    required this.verboseOutput,
    this.windowsSmokeBinary,
  });

  final Set<TestPlatformId> platforms;
  final Set<ScenarioId> scenarios;
  final bool dryRun;
  final String? reportDir;
  final bool verboseOutput;
  final String? windowsSmokeBinary;

  static _RunnerOptions parse(List<String> args) {
    Set<TestPlatformId> platforms = TestPlatformId.values.toSet();
    Set<ScenarioId> scenarios = ScenarioId.values.toSet();
    bool dryRun = false;
    String? reportDir;
    bool verboseOutput = false;
    String? windowsSmokeBinary;

    for (final String arg in args) {
      if (arg == '--dry-run') {
        dryRun = true;
      } else if (arg.startsWith('--platform=')) {
        platforms = _parsePlatforms(arg.substring('--platform='.length));
      } else if (arg.startsWith('--only=')) {
        scenarios = _parseScenarios(arg.substring('--only='.length));
      } else if (arg.startsWith('--report-dir=')) {
        reportDir = arg.substring('--report-dir='.length);
      } else if (arg.startsWith('--windows-smoke-binary=')) {
        windowsSmokeBinary = arg.substring('--windows-smoke-binary='.length);
      } else if (arg == '--verbose-output') {
        verboseOutput = true;
      } else {
        stderr.writeln('Unknown argument: $arg');
        exit(64);
      }
    }

    return _RunnerOptions(
      platforms: platforms,
      scenarios: scenarios,
      dryRun: dryRun,
      reportDir: reportDir,
      verboseOutput: verboseOutput,
      windowsSmokeBinary: windowsSmokeBinary,
    );
  }

  static Set<TestPlatformId> _parsePlatforms(String raw) {
    if (raw == 'all') return TestPlatformId.values.toSet();
    return raw.split(',').map((String value) {
      return TestPlatformId.values.singleWhere(
        (TestPlatformId platform) => platform.name == value.trim(),
        orElse: () => throw FormatException('Unknown platform: $value'),
      );
    }).toSet();
  }

  static Set<ScenarioId> _parseScenarios(String raw) {
    if (raw == 'all') return ScenarioId.values.toSet();
    return raw.split(',').map((String value) {
      return ScenarioId.values.singleWhere(
        (ScenarioId scenario) => scenario.name == value.trim(),
        orElse: () => throw FormatException('Unknown scenario: $value'),
      );
    }).toSet();
  }
}
