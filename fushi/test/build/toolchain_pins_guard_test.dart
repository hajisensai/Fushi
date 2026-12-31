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
    // 只有不带 path 的 checkout 填仓库根；带 path 的（如旧源码借安装文件的
    // .ci-toolchain）是旁路副本，不决定后面 ./.github/actions/* 从哪来。
    if (uses.startsWith('actions/checkout@') && inputs?['path'] == null) {
      checkout = step;
    }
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

/// 旧源码借安装文件：先用一次带 path 的稀疏 checkout 取运行这份 workflow 的确切提交里的
/// [files]，下一步只做复制并删掉副本——不调用被构建源码树里的任何脚本（旧源码里未必有）。
void _expectToolchainBorrowedFromWorkflowCommit(
  List<YamlMap> steps,
  YamlMap prepare, {
  required String ref,
  required List<String> files,
}) {
  final YamlMap fetch = steps[steps.indexOf(prepare) - 1];
  expect(fetch['uses'], startsWith('actions/checkout@'));
  expect(fetch['if'], prepare['if'], reason: '两步必须同条件，否则会复制不存在的副本');
  final YamlMap inputs = fetch['with'] as YamlMap;
  expect(inputs['ref'], ref);
  expect(inputs['path'], '.ci-toolchain');
  expect(inputs['persist-credentials'], isFalse);
  expect(inputs['sparse-checkout-cone-mode'], isFalse);
  expect((inputs['sparse-checkout'] as String).trim().split('\n'), files);
  final String run = prepare['run'] as String;
  expect(run, contains('.ci-toolchain/'));
  expect(run, contains('rm -rf .ci-toolchain'));
  expect(run, isNot(contains('git ')), reason: '复制步骤不再 fetch / restore');
  expect(run, isNot(contains('tool/')), reason: '不依赖被构建源码树里的脚本');
}

void main() {
  test('fushi/.fvmrc 不低于 3.50.2（BUG-5625：Linux Wayland 子表面死锁）', () {
    final String pinned = readPinnedFlutterVersion('..')!;
    final List<int>? have = _parseVersion(pinned);
    expect(have, isNotNull, reason: 'fushi/.fvmrc 的 "$pinned" 不是 x.y.z 版本号');
    const List<int> floor = <int>[3, 50, 2];
    expect(
      _compareVersions(have!, floor) >= 0,
      isTrue,
      reason:
          'fushi/.fvmrc 钉 $pinned，低于 3.50.2。3.50.0 / 3.50.1 的 Linux 嵌入层在 Wayland 上'
          '用 FlViewRendererSubsurface，raster 线程拿着 frame_mutex 做 eglSwapBuffers，'
          'Niri / labwc + 硬件 Mesa 下与 GTK 主线程互等，启动即卡死（BUG-5625，'
          'docs/bugs/BUG-5625-linux-home-screen-freeze.md）。上游修复 flutter/flutter#196945'
          '（present 前先放锁）经 #197353 进了 3.50.2 / 3.50.3，不要降回去。',
    );
  });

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
    // 显式安装 rust-toolchain.toml 的工具链；不靠 rustup 已弃用的「缺了就自动装」。
    expect(
      installer(_rust).single['run'],
      matches(RegExp(r'^rustup toolchain install$', multiLine: true)),
    );
    final YamlList flutter = installer(_flutter);
    expect(flutter.first['id'], 'pin');
    expect(flutter.first['run'], contains('fushi/.fvmrc'));
    expect(flutter.last['uses'], startsWith('subosito/flutter-action@'));
    expect(
      flutter.last['with']['flutter-version'],
      r'${{ steps.pin.outputs.version }}',
    );
  });

  test('Linux release only reclaims SDKs when a phase needs space', () {
    final steps = workflowDirectSteps('release-desktop.yml', 'linux');
    for (final entry in const {
      'Build Linux image': 'image',
      'Build Linux bundle': 'bundle',
      'Build Flatpak': 'flatpak',
    }.entries) {
      final step = steps.singleWhere((s) => s['name'] == entry.key);
      expect(
        step['env']['FUSHI_RUNNER_ENVIRONMENT'],
        r'${{ runner.environment }}',
      );
      final run = step['run'] as String;
      final check = run.indexOf(
        'bash tool/linux/ci_disk_space.sh ${entry.value}',
      );
      expect(check, greaterThanOrEqualTo(0));
      expect(
        check,
        lessThan(
          run.indexOf(
            entry.value == 'image'
                ? 'bash tool/linux/build_image.sh'
                : 'docker ',
          ),
        ),
      );
    }
    // The test shell never runs sudo. Simulate the runner's filesystem
    // and assert each decision, including a failed df and a partial hit.
    final result = Process.runSync(resolveBash(), <String>[
      '-c',
      r'''
set -euo pipefail
sudo() { echo reclaimed; }
df() {
  if [[ "$1" == -h ]]; then return 0; fi
  if [[ "$free" == unknown ]]; then return 1; fi
  printf 'header\nroot 0 0 %s 0 /\n' "$(( free * 1024 * 1024 ))"
}
verify() {
  local free=$1 phase=$2 expected=$3 text
  text="$(source tool/linux/ci_disk_space.sh "$phase")"
  if [[ "$text" == *reclaimed* ]]; then actual=yes; else actual=no; fi
  [[ "$actual" == "$expected" ]] || { echo "$text"; exit 1; }
}
GITHUB_ACTIONS=true RUNNER_OS=Linux FUSHI_RUNNER_ENVIRONMENT=self-hosted
verify 1 image no
FUSHI_RUNNER_ENVIRONMENT=github-hosted
verify 64 image no
verify 63 image yes
verify unknown image yes
verify 32 flatpak no
verify 31 flatpak yes
FUSHI_LINUX_CACHE=true FUSHI_LINUX_RUST_HIT=true FUSHI_LINUX_TORRENT_HIT=true FUSHI_LINUX_ANKI_HIT=false
verify 48 bundle yes
FUSHI_LINUX_ANKI_HIT=true
verify 48 bundle no
verify 39 bundle yes
echo ok
''',
    ], workingDirectory: '..');
    expect(result.exitCode, 0, reason: '${result.stdout} ${result.stderr}');
    expect(result.stdout.toString().trim(), 'ok');
  });

  test(
    'Linux bootstraps the pinned vcpkg revision even when upstream advances',
    () async {
      final pin = File('../tool/linux/vcpkg.commit').readAsStringSync().trim();
      expect(pin, matches(RegExp(r'^[0-9a-f]{40}$')));
      final dockerfile = File(
        '../tool/linux/Dockerfile',
      ).readAsStringSync().replaceAll('\r\n', '\n');
      const copy = 'COPY tool/linux/vcpkg.commit /pins/vcpkg.commit';
      expect(dockerfile, contains(copy));
      final run = dockerfile.split(copy).last.trimLeft().split('\n\n').first;
      expect(run, startsWith('RUN '));
      // Replay the Docker layer with a local two-commit repository. Only the
      // older revision has a working bootstrap. No GitHub access is required.
      final tmp = Directory.systemTemp.createTempSync('vcpkg_pin_');
      addTearDown(() => tmp.delete(recursive: true));
      final command = run
          .substring(4)
          .replaceAll('/pins/vcpkg.commit', 'pin')
          .replaceAll('https://github.com/microsoft/vcpkg.git', 'upstream');
      final result = await Process.run(resolveBash(), <String>[
        '-c',
        r'''
set -eu
export GIT_ALLOW_PROTOCOL=file
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
git init -q upstream
printf '#!/bin/sh\necho pinned > ran\n' > upstream/bootstrap-vcpkg.sh
git -C upstream add --chmod=+x bootstrap-vcpkg.sh
git -C upstream -c commit.gpgsign=false commit -qm pin
git -C upstream rev-parse HEAD > pin
echo 'exit 1' >> upstream/bootstrap-vcpkg.sh
git -C upstream add --chmod=+x bootstrap-vcpkg.sh
git -C upstream -c commit.gpgsign=false commit -qm advance
VCPKG_ROOT=checkout
''' +
            command +
            r'''
test "$(cat ran)" = pinned
test "$(git -C checkout rev-parse HEAD)" = "$(cat pin)"
test "$(git -C checkout rev-parse HEAD)" != "$(git -C upstream rev-parse HEAD)"
echo verified
''',
      ], workingDirectory: tmp.path);
      expect(result.exitCode, 0, reason: '${result.stdout} ${result.stderr}');
      expect(result.stdout.toString(), contains('verified'));
    },
  );

  test(
    'Linux CI and local Docker builds send only the Dockerfile and its pins',
    () {
      final String run = workflowDirectSteps(
        'release-desktop.yml',
        'linux',
      ).stepRun('Build Linux image');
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
          'tool/linux/vcpkg.commit',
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
      final String condition = prepare['if'] as String;
      expect(condition, contains("github.event_name == 'pull_request'"));
      expect(
        condition,
        contains(
          'github.event.pull_request.head.repo.full_name == github.repository',
        ),
      );
      expect(
        condition,
        contains(
          "hashFiles('.github/actions/setup-fushi-flutter/action.yml') == ''",
        ),
      );
      _expectToolchainBorrowedFromWorkflowCommit(
        steps,
        prepare,
        ref: r'${{ github.workflow_sha }}',
        files: <String>['/.github/actions/setup-fushi-flutter/action.yml'],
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
        _expectToolchainBorrowedFromWorkflowCommit(
          steps,
          prepare,
          ref: r'${{ needs.channel.outputs.workflow_sha }}',
          files: <String>[
            '/rust-toolchain.toml',
            '/.github/actions/setup-fushi-rust/',
            '/.github/actions/setup-fushi-flutter/',
            // setup-fushi-flutter 在 Windows 上先跑 ensure-unzip（BUG-6148），早于它的源码
            // 标签里没有这个 action。
            '/.github/actions/ensure-unzip/',
            if (platform == 'linux') '/.github/scripts/server_smoke_status.sh',
          ],
        );
        if (platform == 'linux') {
          expect(
            prepare['if'],
            contains(
              "hashFiles('.github/scripts/server_smoke_status.sh') == ''",
            ),
          );
          expect(
            prepare['run'],
            contains('if [[ ! -f rust-toolchain.toml ]]; then'),
          );
          expect(
            prepare['run'],
            contains(
              'cp .ci-toolchain/.github/scripts/server_smoke_status.sh .github/scripts/',
            ),
          );
          expect(
            steps.namedStep('Smoke (serve + embedded engine + models)')['run'],
            contains('source .github/scripts/server_smoke_status.sh'),
          );
        }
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

/// `x.y.z`（可带 `-pre` / `+build` 后缀，比较时忽略）解析成三段整数；不是就返回 null。
List<int>? _parseVersion(String version) {
  final String core = version.trim().split('-').first.split('+').first;
  final List<String> parts = core.split('.');
  if (parts.length != 3 ||
      parts.any((String v) => !RegExp(r'^[0-9]+$').hasMatch(v))) {
    return null;
  }
  return parts.map(int.parse).toList();
}

/// 逐段比较两个三段版本号：a < b 为负，相等为 0，a > b 为正。
int _compareVersions(List<int> a, List<int> b) {
  for (int i = 0; i < 3; i++) {
    final int c = a[i].compareTo(b[i]);
    if (c != 0) return c;
  }
  return 0;
}
