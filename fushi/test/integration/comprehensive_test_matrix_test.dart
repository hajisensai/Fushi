import 'dart:io';

import 'package:test/test.dart';

import '../helpers/workflow_yaml.dart';
import '../../tool/test_flow/comprehensive_test_executor.dart';
import '../../tool/test_flow/comprehensive_test_matrix.dart';
import '../../tool/test_flow/comprehensive_test_reporter.dart';
import '../../tool/test_flow/test_fixture_generator.dart';

void main() {
  group('comprehensive test matrix', () {
    test(
      'emulator drive runner preserves installed app after every target',
      () {
        // BUG-2500: inspect the executable invocation, not a nearby comment.
        final String script = File(
          '../ci/integration-test.sh',
        ).readAsStringSync();
        final RegExpMatch? drive = RegExp(
          r'^\s*if heavy_run "\$FLUTTER" drive ([\s\S]*?)&& grep',
          multiLine: true,
        ).firstMatch(script);
        expect(drive, isNotNull);
        final List<String> args = drive!
            .group(1)!
            .replaceAll(RegExp(r'\\\r?\n'), ' ')
            .split(RegExp(r'\s+'));
        expect(
          args.where((String arg) => arg == '--keep-app-running'),
          hasLength(1),
        );
        expect(args, isNot(contains('--no-keep-app-running')));
      },
    );

    test('covers android, windows, and macos', () {
      final List<PlatformPlan> matrix = buildComprehensiveMatrix();

      expect(
        matrix.map((PlatformPlan plan) => plan.platform).toSet(),
        <TestPlatformId>{
          TestPlatformId.android,
          TestPlatformId.windows,
          TestPlatformId.macos,
        },
      );
    });

    test('every platform has every required scenario', () {
      final List<PlatformPlan> matrix = buildComprehensiveMatrix();
      const Set<ScenarioId> required = <ScenarioId>{
        ScenarioId.appSmoke,
        ScenarioId.dictionaryImportSearch,
        ScenarioId.fontImportApply,
        ScenarioId.syncSettingsEffect,
        ScenarioId.syncP2pRoundtrip,
        ScenarioId.bookImportOpen,
        ScenarioId.readerPagination,
        ScenarioId.readerPageTurnLookup,
        ScenarioId.settingsControlsEffect,
        ScenarioId.regressionOpenBugs,
      };

      for (final PlatformPlan plan in matrix) {
        expect(
          plan.scenarios.map((TestScenario scenario) => scenario.id).toSet(),
          required,
          reason: '${plan.platform.name} must not drift from the shared matrix',
        );
      }
    });

    test('every scenario declares commands, assertions, and evidence', () {
      final List<PlatformPlan> matrix = buildComprehensiveMatrix();

      for (final PlatformPlan plan in matrix) {
        for (final TestScenario scenario in plan.scenarios) {
          expect(
            scenario.commands,
            isNotEmpty,
            reason: '${plan.platform.name}/${scenario.id.name} commands',
          );
          expect(
            scenario.assertions,
            isNotEmpty,
            reason: '${plan.platform.name}/${scenario.id.name} assertions',
          );
          expect(
            scenario.evidence,
            isNotEmpty,
            reason: '${plan.platform.name}/${scenario.id.name} evidence',
          );
          expect(
            scenario.outputExpectations,
            isNotEmpty,
            reason: '${plan.platform.name}/${scenario.id.name} output matches',
          );
        }
      }
    });

    test('host compatibility blocks impossible desktop targets', () {
      final ComprehensiveReport report = buildDryRunReport(
        matrix: buildComprehensiveMatrix(),
        selectedPlatforms: const <TestPlatformId>{TestPlatformId.windows},
        selectedScenarios: const <ScenarioId>{ScenarioId.appSmoke},
        hostPlatform: HostPlatformId.linux,
      );

      final ScenarioReport entry = report.entries.single;
      expect(entry.status, ScenarioStatus.blocked);
      expect(entry.blockedReason, contains('Windows'));
      expect(report.hasFailures, isTrue);
    });

    test('non-macos host blocks macos instead of silently passing it', () {
      final PlatformPlan macos = buildComprehensiveMatrix().singleWhere(
        (PlatformPlan plan) => plan.platform == TestPlatformId.macos,
      );

      if (!Platform.isMacOS) {
        expect(macos.blockedWhenHostMissing, isTrue);
        expect(macos.hostMissingMessage, contains('macOS'));
      }
    });

    test(
      'dry-run report writes json and markdown with blocked macos status',
      () async {
        final Directory dir = await Directory.systemTemp.createTemp(
          'fushi_comprehensive_',
        );
        addTearDown(() {
          if (dir.existsSync()) {
            dir.deleteSync(recursive: true);
          }
        });

        final ComprehensiveReport report = buildDryRunReport(
          matrix: buildComprehensiveMatrix(),
          selectedPlatforms: const <TestPlatformId>{
            TestPlatformId.android,
            TestPlatformId.windows,
            TestPlatformId.macos,
          },
          selectedScenarios: ScenarioId.values.toSet(),
          hostPlatform: HostPlatformId.windows,
        );

        writeComprehensiveReport(report, dir.path);

        final File json = File('${dir.path}/report.json');
        final File markdown = File('${dir.path}/report.md');
        expect(json.existsSync(), isTrue);
        expect(markdown.existsSync(), isTrue);
        expect(json.readAsStringSync(), contains('"platform":"macos"'));
        expect(json.readAsStringSync(), contains('"status":"blocked"'));
        expect(markdown.readAsStringSync(), contains('macOS'));
        expect(markdown.readAsStringSync(), contains('blocked'));
      },
    );

    test('desktop drive command adds a concrete target device', () {
      final CommandInvocation invocation = buildCommandInvocation(
        'flutter drive --target=integration_test/comprehensive_imports_test.dart',
        platform: TestPlatformId.windows,
      );

      expect(invocation.executable, isNotEmpty);
      expect(
        invocation.args,
        containsAllInOrder(<String>[
          'drive',
          '--target=integration_test/comprehensive_imports_test.dart',
          '--driver=test_driver/integration_test.dart',
          '-d',
          'windows',
        ]),
      );
    });

    test('only the Windows smoke driver uses the test build', () {
      const String target =
          'flutter drive --target=integration_test/app_smoke_test.dart';
      const String binary = r'C:\work tree\Debug\fushi.exe';
      final CommandInvocation command = buildCommandInvocation(
        target,
        platform: TestPlatformId.windows,
        windowsSmokeBinary: binary,
      );
      expect(
        command.args,
        containsAllInOrder(<String>[
          'drive',
          '--target=integration_test/app_smoke_test.dart',
          '--no-pub',
          '--use-application-binary=$binary',
          '--driver=test_driver/integration_test.dart',
          '-d',
          'windows',
        ]),
      );
      for (final TestPlatformId platform in TestPlatformId.values) {
        expect(
          () => buildCommandInvocation(
            platform == TestPlatformId.windows
                ? 'flutter drive --target=integration_test/comprehensive_imports_test.dart'
                : target,
            platform: platform,
            windowsSmokeBinary: binary,
          ),
          throwsArgumentError,
        );
      }
      final String launcher = File(
        '../ci/comprehensive-test.ps1',
      ).readAsStringSync();
      expect(
        launcher,
        contains(
          'flutter build windows --debug --no-pub --target=integration_test/app_smoke_test.dart',
        ),
      );
      expect(launcher, contains(r'--windows-smoke-binary=$binary'));
    });

    test('drive command keeps explicit driver when one is provided', () {
      final CommandInvocation invocation = buildCommandInvocation(
        'flutter drive --driver=test_driver/custom.dart --target=integration_test/comprehensive_imports_test.dart',
        platform: TestPlatformId.windows,
      );

      expect(
        invocation.args.where((String arg) => arg.startsWith('--driver')),
        <String>['--driver=test_driver/custom.dart'],
      );
    });

    test(
      'execution report records pass fail statuses and log evidence',
      () async {
        final Directory dir = await Directory.systemTemp.createTemp(
          'fushi_comprehensive_exec_',
        );
        addTearDown(() {
          if (dir.existsSync()) {
            dir.deleteSync(recursive: true);
          }
        });

        final ComprehensiveReport report = await buildExecutionReport(
          matrix: buildComprehensiveMatrix(),
          selectedPlatforms: const <TestPlatformId>{TestPlatformId.windows},
          selectedScenarios: const <ScenarioId>{
            ScenarioId.syncP2pRoundtrip,
            ScenarioId.readerPagination,
          },
          hostPlatform: HostPlatformId.windows,
          outputDir: dir.path,
          commandRunner: (CommandRequest request) async {
            final bool shouldPass =
                request.scenario == ScenarioId.syncP2pRoundtrip;
            return CommandResult(
              exitCode: shouldPass ? 0 : 1,
              stdout: shouldPass
                  ? '+1: All tests passed! stdout for ${request.scenario.name}'
                  : 'stdout for ${request.scenario.name}',
              stderr: shouldPass ? '' : 'failure for ${request.scenario.name}',
              duration: const Duration(milliseconds: 7),
            );
          },
        );

        final ScenarioReport passed = report.entries.singleWhere(
          (ScenarioReport entry) =>
              entry.scenario == ScenarioId.syncP2pRoundtrip,
        );
        final ScenarioReport failed = report.entries.singleWhere(
          (ScenarioReport entry) =>
              entry.scenario == ScenarioId.readerPagination,
        );

        expect(passed.status, ScenarioStatus.passed);
        expect(failed.status, ScenarioStatus.failed);
        expect(failed.exitCode, 1);
        expect(
          failed.evidence,
          contains(endsWith('windows_readerPagination_stderr.log')),
        );
        expect(
          File(
            '${dir.path}/windows_readerPagination_stderr.log',
          ).readAsStringSync(),
          contains('failure for readerPagination'),
        );
        expect(report.hasFailures, isTrue);
      },
    );

    test('execution report keeps child output quiet by default', () async {
      final Directory dir = await Directory.systemTemp.createTemp(
        'fushi_comprehensive_quiet_exec_',
      );
      addTearDown(() {
        if (dir.existsSync()) {
          dir.deleteSync(recursive: true);
        }
      });

      bool? streamOutput;
      await buildExecutionReport(
        matrix: buildComprehensiveMatrix(),
        selectedPlatforms: const <TestPlatformId>{TestPlatformId.windows},
        selectedScenarios: const <ScenarioId>{ScenarioId.appSmoke},
        hostPlatform: HostPlatformId.windows,
        outputDir: dir.path,
        commandRunner: (CommandRequest request) async {
          streamOutput = request.streamOutput;
          return const CommandResult(
            exitCode: 0,
            stdout: '+1: All tests passed!',
            stderr: '',
            duration: Duration(milliseconds: 3),
          );
        },
      );

      expect(streamOutput, isFalse);
    });

    test('execution report can opt into verbose child output', () async {
      final Directory dir = await Directory.systemTemp.createTemp(
        'fushi_comprehensive_verbose_exec_',
      );
      addTearDown(() {
        if (dir.existsSync()) {
          dir.deleteSync(recursive: true);
        }
      });

      bool? streamOutput;
      await buildExecutionReport(
        matrix: buildComprehensiveMatrix(),
        selectedPlatforms: const <TestPlatformId>{TestPlatformId.windows},
        selectedScenarios: const <ScenarioId>{ScenarioId.appSmoke},
        hostPlatform: HostPlatformId.windows,
        outputDir: dir.path,
        streamOutput: true,
        commandRunner: (CommandRequest request) async {
          streamOutput = request.streamOutput;
          return const CommandResult(
            exitCode: 0,
            stdout: '+1: All tests passed!',
            stderr: '',
            duration: Duration(milliseconds: 3),
          );
        },
      );

      expect(streamOutput, isTrue);
    });

    test(
      'execution fails when a zero-exit command lacks required output',
      () async {
        final Directory dir = await Directory.systemTemp.createTemp(
          'fushi_comprehensive_missing_output_',
        );
        addTearDown(() {
          if (dir.existsSync()) {
            dir.deleteSync(recursive: true);
          }
        });

        final ComprehensiveReport report = await buildExecutionReport(
          matrix: buildComprehensiveMatrix(),
          selectedPlatforms: const <TestPlatformId>{TestPlatformId.windows},
          selectedScenarios: const <ScenarioId>{ScenarioId.appSmoke},
          hostPlatform: HostPlatformId.windows,
          outputDir: dir.path,
          commandRunner: (_) async {
            return const CommandResult(
              exitCode: 0,
              stdout: 'process exited without a test verdict',
              stderr: '',
              duration: Duration(milliseconds: 3),
            );
          },
        );

        final ScenarioReport entry = report.entries.single;
        expect(entry.status, ScenarioStatus.failed);
        expect(entry.failureReason, contains('Missing required output'));
        expect(entry.failureReason, contains('All tests passed'));
      },
    );

    test('an empty report is a failure, not a pass (BUG-1157)', () {
      const ComprehensiveReport report = ComprehensiveReport(
        entries: <ScenarioReport>[],
      );

      expect(report.entries, isEmpty);
      expect(report.hasFailures, isTrue);
    });

    test(
      'console failure summary only includes failed and blocked scenarios',
      () {
        const ComprehensiveReport report = ComprehensiveReport(
          entries: <ScenarioReport>[
            ScenarioReport(
              platform: TestPlatformId.windows,
              scenario: ScenarioId.syncP2pRoundtrip,
              status: ScenarioStatus.passed,
              commands: <String>['dart test passing.dart'],
              assertions: <String>['passing assertion'],
              evidence: <String>['passed.log'],
            ),
            ScenarioReport(
              platform: TestPlatformId.windows,
              scenario: ScenarioId.readerPagination,
              status: ScenarioStatus.failed,
              commands: <String>['flutter test failing.dart'],
              assertions: <String>['failing assertion'],
              evidence: <String>[
                'windows_readerPagination_stdout.log',
                'windows_readerPagination_stderr.log',
              ],
              failureReason: 'Command exited with 1',
              exitCode: 1,
            ),
            ScenarioReport(
              platform: TestPlatformId.macos,
              scenario: ScenarioId.appSmoke,
              status: ScenarioStatus.blocked,
              commands: <String>['flutter drive app_smoke.dart'],
              assertions: <String>['smoke assertion'],
              evidence: <String>['app_smoke.md'],
              blockedReason: 'macOS runner required',
            ),
          ],
        );

        final String summary = renderComprehensiveFailureSummary(report);

        expect(summary, contains('windows/readerPagination'));
        expect(summary, contains('Command exited with 1'));
        expect(summary, contains('windows_readerPagination_stderr.log'));
        expect(summary, contains('macos/appSmoke'));
        expect(summary, contains('macOS runner required'));
        expect(summary, isNot(contains('syncP2pRoundtrip')));
        expect(summary, isNot(contains('passed.log')));
      },
    );

    test('app smoke is the shared android windows macos runtime scenario', () {
      for (final PlatformPlan plan in buildComprehensiveMatrix()) {
        final TestScenario scenario = plan.scenarios.singleWhere(
          (TestScenario scenario) => scenario.id == ScenarioId.appSmoke,
        );

        expect(
          scenario.commands.single,
          'flutter drive --target=integration_test/app_smoke_test.dart',
        );
        expect(
          scenario.outputExpectations.map((OutputExpectation expectation) {
            return expectation.text;
          }),
          contains('All tests passed'),
        );
      }
    });

    test(
      'github workflow runs comprehensive automation on android windows macos',
      () {
        const String file = 'build-multiplatform.yml';
        final YamlMap android = workflowSteps(
          file,
          'android',
        ).namedStep('Run Android comprehensive automation contract');
        expect(
          android['uses'],
          startsWith('reactivecircus/android-emulator-runner@'),
        );
        expect(
          android['with']['script'],
          contains(
            'ci/comprehensive-test.sh --platform=android --only=appSmoke',
          ),
        );
        expect(
          workflowRuns(file, 'windows'),
          contains(
            r'.\ci\comprehensive-test.ps1 -Platform windows -Only appSmoke',
          ),
        );
        expect(
          workflowRuns(file, 'macos'),
          contains('ci/comprehensive-test.sh --platform=macos --only=appSmoke'),
        );
      },
    );

    test(
      'fixture generator writes required comprehensive test files',
      () async {
        final Directory dir = await Directory.systemTemp.createTemp(
          'fushi_comprehensive_fx_',
        );
        addTearDown(() {
          if (dir.existsSync()) {
            dir.deleteSync(recursive: true);
          }
        });

        final FixtureGenerationResult result =
            await generateComprehensiveFixtures(outputDir: dir.path);

        expect(result.markerEpub.existsSync(), isTrue);
        expect(result.dictionaryZip.existsSync(), isTrue);
        expect(result.fontFile.existsSync(), isTrue);
        expect(result.markerEpub.lengthSync(), greaterThan(1024));
        expect(result.dictionaryZip.readAsBytesSync(), isNotEmpty);
        expect(result.fontFile.lengthSync(), greaterThan(64));
      },
    );
  });
}
