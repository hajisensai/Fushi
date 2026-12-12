// tests-for-changes: .github/workflows/**
// tests-for-changes: .github/actions/**
// tests-for-changes: fushi/.fvmrc
// tests-for-changes: rust-toolchain.toml
// tests-for-changes: tool/linux/**

import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/git_bash.dart' show resolveBash;
import '../../tool/test_flow/heavy_sdk_check.dart'
    show readPinnedFlutterVersion;
import '../helpers/workflow_yaml.dart';

const String _flutter = './.github/actions/setup-fushi-flutter';
const String _rust = './.github/actions/setup-fushi-rust';
const String _store = './.github/actions/native-store-names';

/// Inspect direct steps of every workflow (including workflow_call targets) and
/// every composite once. IDs only resolve inside their own job or composite.
Iterable<String> _violations(
  String file,
  Iterable<YamlMap> steps, {
  required bool composite,
}) sync* {
  final Map<String, String> producers = <String, String>{};
  YamlMap? checkout;
  for (final YamlMap step in steps) {
    final String uses = step['uses'] as String? ?? '';
    final YamlMap? inputs = step['with'] as YamlMap?;
    if (uses.startsWith('actions/checkout@')) checkout = step;
    if (!composite && <String>{_flutter, _rust, _store}.contains(uses)) {
      final String condition = step['if'] as String? ?? '';
      if (checkout == null ||
          (condition.contains('!cancelled()') &&
              !condition.contains(
                "steps.${checkout['id']}.outcome == 'success'",
              ))) {
        yield '$uses must run after successful checkout';
      }
      final String? sparse = checkout?['with']?['sparse-checkout'] as String?;
      if (sparse != null && !sparse.contains(uses.substring(2))) {
        yield 'sparse checkout misses $uses';
      }
    }
    final bool installer = uses.startsWith('subosito/flutter-action@');
    if (installer || inputs?.containsKey('flutter-version') == true) {
      if (file != '$_flutter/action.yml' ||
          !installer ||
          inputs?['flutter-version'] != r'${{ steps.pin.outputs.version }}') {
        yield 'use $_flutter for Flutter';
      }
    }
    if (uses.startsWith('dtolnay/rust-toolchain@') ||
        inputs?.containsKey('toolchain') == true) {
      if (inputs?['toolchain'] !=
              r'${{ steps.native_store.outputs.p2p_rust }}' ||
          producers['native_store'] != _store) {
        yield 'use $_rust or the native store Rust output';
      }
    }
    final String tool = inputs?['tool']?.toString() ?? '';
    if (tool.startsWith('cargo-ndk') &&
        !producers.entries.any(
          (MapEntry<String, String> e) =>
              <String>{_rust, _store}.contains(e.value) &&
              tool == 'cargo-ndk@\${{ steps.${e.key}.outputs.cargo_ndk }}',
        )) {
      yield 'cargo-ndk must use its installer or native store output';
    }
    if (step['id'] != null) producers[step['id'] as String] = uses;
  }
}

void main() {
  test('local tools and installers read the same pins as the native cache', () {
    expect(readPinnedFlutterVersion('..'), matches(r'^\d+\.\d+\.\d+$'));
    final String toml = File('../rust-toolchain.toml').readAsStringSync();
    expect(
      toml,
      matches(RegExp(r'^channel\s*=\s*"\d+\.\d+\.\d+"', multiLine: true)),
    );
    expect(toml, isNot(matches(RegExp(r'^targets\s*=', multiLine: true))));
    expect(toml, contains('"rustfmt"'));
    const String reader = 'source .github/actions/setup-fushi-rust/pins.sh';
    expect(File('../$_store/names.sh').readAsStringSync(), contains(reader));
    expect(
      File('../$_rust/pins.sh').readAsStringSync(),
      contains('rust_channel rust-toolchain.toml'),
    );
    YamlList installer(String path) =>
        actionYaml(path)['runs']['steps'] as YamlList;
    expect(installer(_rust).single['run'], contains(reader));
    final YamlList flutter = installer(_flutter);
    expect(flutter.first['id'], 'pin');
    expect(flutter.first['run'], contains('fushi/.fvmrc'));
    expect(flutter.last['uses'], startsWith('subosito/flutter-action@'));
    expect(
      flutter.last['with']['flutter-version'],
      r'${{ steps.pin.outputs.version }}',
    );
  });

  test(
    'Linux CI and local Docker builds send only the Dockerfile and its pins',
    () {
      final String run = workflowDirectSteps(
        'release-desktop.yml',
        'linux',
      ).stepRun('Build Linux bundle');
      expect(run, contains('bash tool/linux/build_image.sh fushi-linux-build'));
      expect(
        File('../tool/linux/build_in_docker.sh').readAsStringSync(),
        contains(r'bash "$ROOT/tool/linux/build_image.sh" "$IMAGE"'),
      );
      // Exercise the real tar pipeline. Inspect stdin in place of a Docker daemon.
      final ProcessResult result = Process.runSync(resolveBash(), <String>[
        '-c',
        r'''
docker() {
  [[ "$*" == "build -t test-tag -f tool/linux/Dockerfile -" ]] || return 1
  tar -tf -
}
source tool/linux/build_image.sh test-tag
''',
      ], workingDirectory: '..');
      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(
        (result.stdout as String).trim().split(RegExp(r'\r?\n')),
        unorderedEquals(<String>[
          'tool/linux/Dockerfile',
          'rust-toolchain.toml',
          'native/fushi_anki_sync/rust-toolchain.toml',
          'fushi/.fvmrc',
        ]),
      );
    },
  );

  test(
    'a same-repository PR can test a head older than the Flutter installer',
    () {
      final List<YamlMap> steps = workflowDirectSteps('main.yml', 'unit-tests');
      final int setup = steps.indexWhere((YamlMap s) => s['uses'] == _flutter);
      expect(setup, greaterThan(0));
      final YamlMap prepare = steps[setup - 1];
      expect(prepare['id'], 'old_head_flutter');
      expect(prepare['if'], contains("github.event_name == 'pull_request'"));
      expect(
        prepare['if'],
        contains(
          'github.event.pull_request.head.repo.full_name == github.repository',
        ),
      );
      expect(
        prepare['if'],
        contains(
          "hashFiles('.github/actions/setup-fushi-flutter/action.yml') == ''",
        ),
      );
      expect(prepare['env']['WORKFLOW_SHA'], r'${{ github.workflow_sha }}');
      expect(
        prepare['run'],
        contains(r'bash tool/git_fetch_commit.sh origin "$WORKFLOW_SHA"'),
      );
      expect(
        prepare['run'],
        contains(
          r'git show "$WORKFLOW_SHA:.github/actions/setup-fushi-flutter/action.yml"',
        ),
      );
      expect(prepare['run'], isNot(contains('.fvmrc')));
      final YamlMap cleanup = steps[setup + 1];
      expect(
        cleanup['if'],
        contains("steps.old_head_flutter.outcome == 'success'"),
      );
      expect(
        cleanup['run'],
        contains('rmdir .github/actions/setup-fushi-flutter'),
      );
    },
  );

  test(
    'server builds of older source tags borrow tooling from the workflow commit',
    () {
      for (final String platform in <String>['linux', 'windows']) {
        final List<YamlMap> steps = workflowDirectSteps(
          'release-server.yml',
          platform,
        );
        final YamlMap prepare = steps.namedStep(
          'Provide toolchain files for older source tags',
        );
        expect(
          steps.indexOf(prepare),
          lessThan(steps.indexWhere((YamlMap s) => s['uses'] == _flutter)),
        );
        expect(
          prepare['env']['WORKFLOW_SHA'],
          r'${{ needs.channel.outputs.workflow_sha }}',
        );
        expect(
          prepare['run'],
          contains(r'bash tool/git_fetch_commit.sh origin "$WORKFLOW_SHA"'),
        );
        expect(
          prepare['run'],
          contains(
            r'git restore --source="$WORKFLOW_SHA" --worktree -- rust-toolchain.toml',
          ),
        );
        expect(prepare['run'], isNot(contains('.fvmrc')));
      }
    },
  );

  test('workflows and composite actions cannot select their own version', () {
    final List<String> errors = <String>[];
    final Set<String> seen = <String>{};
    void check(String file, YamlList list, {required bool composite}) {
      final Iterable<YamlMap> steps = list.cast<YamlMap>();
      seen.addAll(steps.map((YamlMap s) => s['uses']).whereType<String>());
      for (final String issue in _violations(
        file,
        steps,
        composite: composite,
      )) {
        errors.add('$file — $issue');
      }
    }

    for (final File file in Directory(
      '../.github/workflows',
    ).listSync().whereType<File>()) {
      final String name = file.uri.pathSegments.last;
      if (!RegExp(r'\.ya?ml$').hasMatch(name)) continue;
      final YamlMap jobs = workflowYaml(name)['jobs'] as YamlMap;
      for (final String id in jobs.keys.cast<String>()) {
        final YamlList? steps = jobs[id]['steps'] as YamlList?;
        if (steps != null) check('$name/$id', steps, composite: false);
      }
    }
    for (final File file in Directory(
      '../.github/actions',
    ).listSync(recursive: true).whereType<File>()) {
      if (!RegExp(r'^action\.ya?ml$').hasMatch(file.uri.pathSegments.last)) {
        continue;
      }
      final YamlMap runs = loadYaml(file.readAsStringSync())['runs'] as YamlMap;
      if (runs['using'] == 'composite') {
        check(
          file.path.replaceAll('\\', '/').replaceFirst('../', './'),
          runs['steps'] as YamlList,
          composite: true,
        );
      }
    }
    expect(seen, containsAll(<String>[_flutter, _rust, _store]));
    expect(errors, isEmpty, reason: errors.join('\n'));
  });

  test('a copied pin still fails even while the version matches', () {
    final YamlList bad =
        loadYaml(r'''
- uses: ./.github/actions/setup-fushi-flutter
- uses: subosito/flutter-action@pinned
  with: {flutter-version: "1.2.3"}
- uses: dtolnay/rust-toolchain@pinned
  with: {toolchain: "1.2.3"}
- uses: taiki-e/install-action@pinned
  with: {tool: "cargo-ndk@1.2.3"}
''')
            as YamlList;
    expect(
      _violations('bad.yml', bad.cast<YamlMap>(), composite: false),
      hasLength(4),
    );
  });
}
