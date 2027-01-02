// tests-for-changes: .github/workflows/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/native_registry.dart' show resolvePython3;
import '../helpers/workflow_yaml.dart';
import '../helpers/source_guard.dart';

/// TODO-2721 守卫：GitHub Actions 缓存必须留在 10 GB 配额里。
///
/// 2026-08-02 实测 `gh api repos/hajisensai/fushi/actions/cache/usage` =
/// 10.65 GB / 14 条，超配额，GitHub 一直在 LRU 驱逐。驱逐不是「洁癖问题」：
/// 桌面发布 run 30729229450 变红的最后一环就是 vcpkg 缓存被驱逐后冷编 + 拉网失败。
///
/// 超配额是三条规则叠出来的，本守卫逐条钉死：
///
/// 1. **同一份 pub cache 被存了两遍。** `subosito/flutter-action@v2` 的
///    `cache: true` 自己就会把 `~/.pub-cache` 存成
///    `flutter-pub-<os>-<channel>-<ver>-<arch>-<pubspec.lock hash>`；workflow 里
///    再挂一个 `actions/cache` 存同一个目录，只是换了个 key 名。实测
///    `flutter-pub-linux-...-3fa29c49` = 149,357,387 B 与
///    `Linux-pubcache-3fa29c49` = 149,365,205 B——同一批字节，两条记录，
///    三平台合计白占 447 MB，且每个作业还要多花 6~32 s 重复解压一次。
///    ⇒ 任何 workflow 都不许再为 pub cache 目录挂 `actions/cache`。
///
/// 2. **同一份 Gradle 缓存被存了两遍。** `main.yml` / `release.yml` 在缓存步骤
///    **之前**用 `sed -i` 删掉了 `build.gradle` / `settings.gradle` 里的 aliyun
///    镜像行，而 `build-multiplatform.yml` 的同名 sed 在缓存步骤**之后**。
///    两边 `hashFiles('fushi/android/**/*.gradle*')` 因此算在不同内容上，
///    产出两条 key：`Linux-gradle-6facc6ed…`（2,901,298,096 B）与
///    `Linux-gradle-5709404c…`（2,901,388,049 B）——差 89,953 B，实质同一份，
///    白占 2.7 GB。⇒ 三个 workflow 的 Gradle 缓存 path + key 必须逐字相同，
///    且缓存步骤必须排在那些 sed **前面**。
///
/// 3. **Gradle 缓存里塞了派生产物。** `~/.gradle/caches` 全量含
///    `<ver>/transforms`（解包 AAR / jetify / desugar 的输出）。本机实测
///    `~/.gradle/caches/8.14.2/transforms` = 5,073.7 MB，是
///    `~/.gradle/caches/modules-2`（1,937.2 MB）的 2.6 倍，而它完全可以从
///    modules-2 重算。⇒ 只缓存下载物（`modules-2` / `wrapper/dists`）
///    加一个记账用的 `journal-1`，不缓存整个 `~/.gradle/caches`。
void main() {
  final Directory workflowsDir = Directory('../.github/workflows');

  test('platform PRs restore large Rust and vcpkg caches without publishing', () {
    // build-multiplatform's platform jobs call the reusable builds, which
    // build their native libraries and libtorrent in composite actions. A
    // composite only restores; the job saves after the gates that prove the
    // artifact (an action cannot see the caller's later steps).
    const String file = 'build-multiplatform.yml';
    final YamlMap jobs = workflowYaml(file)['jobs'] as YamlMap;
    int rust = 0;
    final Map<String, int> vcpkg = <String, int>{};
    for (final String job in jobs.keys.cast<String>()) {
      for (final YamlMap step in workflowSteps(file, job)) {
        if ((step['uses'] as String? ?? '').startsWith(
          'Swatinem/rust-cache@',
        )) {
          rust++;
          expect(
            (step['with'] as YamlMap)['save-if'],
            r"${{ github.event_name != 'pull_request' }}",
            reason: '$job: ${step['name']}',
          );
        }
      }
      final List<YamlMap> direct = workflowDirectSteps(file, job);
      // (restore step, the expression its primary key / hit reach this job as)
      final List<(YamlMap, String, String)> restores =
          <(YamlMap, String, String)>[];
      for (final YamlMap step in direct) {
        final String uses = step['uses'] as String? ?? '';
        final String? key = (step['with'] as YamlMap?)?['key'] as String?;
        if (key != null && key.contains('-vcpkg-')) {
          restores.add((
            step,
            'steps.${step['id']}.outputs.cache-primary-key',
            'steps.${step['id']}.outputs.cache-hit',
          ));
        }
        if (!uses.startsWith('./.github/actions/')) continue;
        final YamlMap outputs =
            actionYaml(uses)['outputs'] as YamlMap? ?? YamlMap();
        String exposed(String inner) =>
            outputs.entries
                    .singleWhere(
                      (MapEntry<dynamic, dynamic> e) =>
                          (e.value as YamlMap)['value'] == '\${{ $inner }}',
                    )
                    .key
                as String;
        for (final YamlMap inner in actionDirectSteps(uses, null)) {
          final String? k = (inner['with'] as YamlMap?)?['key'] as String?;
          if (k == null || !k.contains('-vcpkg-')) continue;
          final String id = inner['id'] as String;
          restores.add((
            inner,
            'steps.${step['id']}.outputs.${exposed('steps.$id.outputs.cache-primary-key')}',
            'steps.${step['id']}.outputs.${exposed('steps.$id.outputs.cache-hit')}',
          ));
        }
      }
      for (final (YamlMap restore, String primary, String hit) in restores) {
        expect(restore['uses'], startsWith('actions/cache/restore@'));
        final YamlMap save = direct.singleWhere(
          (YamlMap s) => (s['with'] as YamlMap?)?['key'] == '\${{ $primary }}',
        );
        final String condition = save['if'] as String;
        expect(save['uses'], startsWith('actions/cache/save@'));
        expect(
          (save['with'] as YamlMap)['path'],
          (restore['with'] as YamlMap)['path'],
        );
        expect(condition, contains("github.event_name != 'pull_request'"));
        expect(condition, contains("$primary != ''"));
        expect(condition, contains("$hit != 'true'"));
        for (final String id in <String>[
          'torrent_build',
          if (job == 'macos') 'macos_debug_build',
          'torrent_ffi',
          if (job == 'linux-server') ...<String>['server_smoke', 'glibc_check'],
        ]) {
          final int at = direct.indexWhere((YamlMap s) => s['id'] == id);
          expect(at, greaterThanOrEqualTo(0), reason: '$job: $id');
          expect(condition, contains("steps.$id.outcome == 'success'"));
          expect(direct.indexOf(save), greaterThan(at));
        }
        vcpkg[job] = (vcpkg[job] ?? 0) + 1;
      }
    }
    // 展开 reusable build 与 composite 后的 rust-cache 合计：本文件直接写的 4 个、
    // android 的 android-native-libs、macOS / Windows 各一个 setup-fushi-native、
    // iOS 的 umbrella。低于这个数说明展开漏了一层，守卫在跑空（复用构建把各 crate 的
    // 内联缓存收进 composite 之前是 15 个）。
    expect(rust, greaterThanOrEqualTo(8));
    expect(vcpkg, <String, int>{'linux-server': 2, 'macos': 2, 'windows': 2});
  });

  test('Android arm64 只从 develop 写入已核验的库，命中仍走 ELF 和 ABI 检查', () {
    final List<YamlMap> steps = actionDirectSteps(
      './.github/actions/android-native-libs',
      null,
    );
    YamlMap step(String id) => steps.singleWhere((YamlMap s) => s['id'] == id);
    final YamlMap restore = step('candidates');
    expect(step('binary')['if'], contains("inputs.abis == 'arm64-v8a'"));
    expect(restore['uses'], startsWith('actions/cache/restore@'));
    expect(
      restore['with']['restore-keys'],
      r'${{ steps.binary.outputs.prefix }}',
    );
    expect(step('reuse')['run'], contains('arm64_cache.py restore'));
    expect(
      step('rust')['if'],
      contains("steps.reuse.outputs.complete != 'true'"),
    );
    final YamlMap verify = steps.singleWhere(
      (YamlMap s) => (s['run'] ?? '').contains('verify_abi.sh'),
    );
    expect(
      step('reuse')['if'],
      contains("steps.candidates.outcome == 'success'"),
    );
    expect(
      verify['if'],
      contains(
        "steps.reuse.outcome == 'success' && steps.reuse.outputs.complete == 'true'",
      ),
    );
    expect(verify['if'], contains("steps.ndk.outcome == 'success'"));
    expect(steps.indexOf(verify), greaterThan(steps.indexOf(step('reuse'))));
    expect(steps.indexOf(verify), lessThan(steps.indexOf(step('stage'))));
    final YamlMap save = workflowDirectSteps(
      'release.yml',
      'build',
    ).namedStep('Save verified develop Android arm64 libraries');
    expect(save['uses'], startsWith('actions/cache/save@'));
    expect(save['with']['path'], restore['with']['path']);
    expect(save['with']['key'], r'${{ steps.native_build.outputs.arm64-key }}');
    for (final String condition in <String>[
      "github.event_name == 'push'",
      "github.ref == 'refs/heads/develop'",
    ]) {
      expect(save['if'], contains(condition));
    }
    for (final String condition in <String>[
      "github.event_name != 'pull_request'",
      "github.ref == 'refs/heads/develop'",
    ]) {
      expect(step('stage')['if'], contains(condition));
    }
    // 调试版暂停时上面那个写入者整段跳过，预热的这个照写，两边是同一条。
    final YamlMap warm = workflowDirectSteps(
      'actions-cache-warm.yml',
      'android-arm64-libs',
    ).namedStep('Save verified develop Android arm64 libraries');
    expect(warm['uses'], save['uses']);
    expect(warm['with']['path'], restore['with']['path']);
    expect(warm['with']['key'], r'${{ steps.libs.outputs.arm64-key }}');
    expect(warm['if'], contains("github.ref == 'refs/heads/develop'"));
    expect(save['if'], contains("steps.native_build.outcome == 'success'"));
    expect(
      workflowDirectSteps(
        'main.yml',
        'build',
      ).any((YamlMap s) => s['name'] == save['name']),
      isFalse,
    );
  });

  test('Android 缓存按源码闭包失效，拒绝损坏的库和未知工具链', () {
    final List<String> python = resolvePython3();
    final ProcessResult result = Process.runSync(python.first, <String>[
      ...python.skip(1),
      '../.github/actions/android-native-libs/arm64_cache_test.py',
    ]);
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    expect(result.stderr, matches(RegExp(r'Ran [1-9]\d* tests')));
  });

  test('develop 上有同一份缓存时，PR 只读不存', () {
    // PR 存的缓存只有同一条 PR 读得到，却和 develop 的条目抢同一个 10 GB。
    // rust-cache 默认就存，所以 PR 与 develop push 都会跑的 workflow 必须写明 save-if。
    final List<String> offenders = <String>[];
    int checked = 0;
    for (final FileSystemEntity f in workflowsDir.listSync()) {
      final String file = f.uri.pathSegments.last;
      if (!file.endsWith('.yml')) continue;
      final Object? on = workflowYaml(file)['on'];
      if (on is! YamlMap ||
          !on.containsKey('pull_request') ||
          !on.containsKey('push')) {
        continue;
      }
      for (final YamlMap step in allWorkflowSteps(file)) {
        if (!(step['uses'] as String? ?? '').startsWith(
          'Swatinem/rust-cache@',
        )) {
          continue;
        }
        checked++;
        final String save = '${(step['with'] as YamlMap?)?['save-if'] ?? ''}';
        if (!save.contains("github.event_name != 'pull_request'") &&
            !save.contains("github.event_name == 'push'")) {
          offenders.add('$file: ${step['name']}');
        }
      }
    }
    expect(checked, greaterThanOrEqualTo(2));
    expect(offenders, isEmpty);
  });

  test('macOS 不缓存 Flutter SDK（一条 2 GB，命中只省约半分钟）', () {
    final YamlMap install = actionDirectSteps(
      './.github/actions/setup-fushi-flutter',
      null,
    ).last;
    expect(install['uses'], startsWith('subosito/flutter-action@'));
    expect(
      (install['with'] as YamlMap)['cache'],
      r"${{ inputs.cache == 'true' && runner.os != 'macOS' }}",
    );
  });

  test('workflows 目录存在', () {
    expect(
      workflowsDir.existsSync(),
      isTrue,
      reason: 'expected ${workflowsDir.absolute.path}',
    );
  });

  test(
    'only verified host library pairs are reused and only develop populates the cache',
    () {
      final String action = File(
        '../.github/actions/host-test-libs/action.yml',
      ).readAsStringSync();
      final String key = File(
        '../.github/actions/host-test-libs/cache_manifest.py',
      ).readAsStringSync();
      final List<YamlMap> steps = actionDirectSteps(
        './.github/actions/host-test-libs',
        null,
      );
      YamlMap step(String id) =>
          steps.singleWhere((YamlMap s) => s['id'] == id);
      final YamlMap outputs =
          actionYaml('./.github/actions/host-test-libs')['outputs'] as YamlMap;
      expect(
        (outputs['restored-artifact'] as YamlMap)['value'],
        contains(
          "steps.restored.outputs.ready == 'true' && steps.upload.outcome == 'success' && steps.verify.outcome == 'success'",
        ),
      );
      // restore-only: a miss leaves compilation (toolchain, C++ compiler,
      // Rust cache, build) to the shared producer; a complete hit still
      // stages the restored libraries.
      for (final String name in <String>[
        'Install pinned Rust toolchain on a cache miss',
        'Install the C++ toolchain (non-Rust host test libraries, Linux)',
        'Cache Rust build (host test libraries)',
      ]) {
        final String condition =
            steps.singleWhere((YamlMap s) => s['name'] == name)['if'] as String;
        expect(condition, contains("inputs.restore-only != 'true'"));
        expect(condition, contains("steps.restored.outputs.ready != 'true'"));
      }
      expect(
        step('build')['if'],
        contains(
          "(steps.restored.outputs.ready == 'true' || (inputs.restore-only != 'true' && steps.rust.outcome == 'success'))",
        ),
      );
      expect(
        step('upload')['if'],
        contains(
          "inputs.upload-artifact != '' && steps.stage.outcome == 'success'",
        ),
      );
      expect(
        steps.indexOf(step('restored')),
        lessThan(steps.indexOf(step('rust'))),
      );
      expect(action, contains('actions/cache/restore@'));
      expect(
        step('cached')['with']['restore-keys'],
        r"${{ inputs.restore-only != 'true' && steps.plan.outputs.cache_prefix || '' }}",
      );
      expect(action, isNot(contains('actions/cache/save@')));
      expect(action, contains('steps.cached.outputs.cache-hit'));
      final String compile = step('build')['run'] as String;
      expect(
        step('plan')['run'],
        contains(r"""cargo_root=${rust_libs%%$'\n'*}"""),
      );
      expect(
        step('build')['env']['CARGO_ROOT'],
        r'${{ steps.plan.outputs.cargo_root }}',
      );
      expect(
        compile,
        contains(
          r'export CARGO_BUILD_BUILD_DIR="$GITHUB_WORKSPACE/native/$CARGO_ROOT/target"',
        ),
      );
      expect(
        steps.where(
          (s) => s['run'].toString().contains('CARGO_BUILD_BUILD_DIR'),
        ),
        hasLength(1),
      );
      expect(compile, isNot(contains('GITHUB_ENV')));
      expect(compile, isNot(contains('CARGO_TARGET_DIR=')));
      expect(step('restored')['run'], contains('cache_manifest.py restore'));
      expect(
        step('build')['env']['VERIFIED_CRATES'],
        r'${{ steps.restored.outputs.crates }}',
      );
      expect(
        step('build')['run'],
        contains(
          r'if [ "$RESTORED" = true ] || [[ " $VERIFIED_CRATES " == *" $crate "* ]]; then',
        ),
      );
      expect(
        action.indexOf(r'if [ "$RESTORED" = true ]'),
        lessThan(action.indexOf(r'verify_abi.sh" "$plain" nm')),
      );
      final YamlMap record = steps.singleWhere(
        (s) => s['run'].toString().contains('cache_manifest.py record'),
      );
      expect(steps.indexOf(record), greaterThan(steps.indexOf(step('verify'))));
      expect(steps.indexOf(record), greaterThan(steps.indexOf(step('upload'))));
      expect(record['if'], contains("github.ref == 'refs/heads/develop'"));
      expect(record['if'], contains("steps.verify.outcome == 'success'"));
      for (final String input in <String>[
        'registry.host_test_libs',
        'registry.crate_key',
        'registry.tree_key',
        'native/crates.json',
        '.github/actions/host-test-libs',
        'ImageOS',
        'ImageVersion',
        'RUNNER_ARCH',
        'pin',
        'RUSTFLAGS',
        'lib.is_symlink()',
        'saved.get("key") != entry["key"]',
        'checksums(directory, entry["paths"])',
      ]) {
        expect(key, contains(input), reason: input);
      }
      for (final String workflow in <String>['release', 'golden-tests']) {
        final String yaml = File(
          '../.github/workflows/$workflow.yml',
        ).readAsStringSync();
        final int start = yaml.indexOf(
          '- name: Save verified develop host test build',
        );
        expect(start, greaterThan(0));
        final String save = yaml
            .substring(start)
            .split('uses: actions/cache/save@')
            .first;
        expect(save, contains("github.event_name == 'push'"));
        expect(save, contains("github.ref == 'refs/heads/develop'"));
        expect(save, contains("steps.hostlibs.outcome == 'success'"));
        expect(save, contains("steps.hostlibs.outputs.cache-key != ''"));
        if (workflow == 'golden-tests') {
          expect(save, contains("steps.golden.outcome == 'success'"));
        }
      }
    },
  );

  final List<File> workflows = workflowsDir.existsSync()
      ? (workflowsDir
            .listSync()
            .whereType<File>()
            .where(
              (File f) => f.path.endsWith('.yml') || f.path.endsWith('.yaml'),
            )
            .toList()
          ..sort((File a, File b) => a.path.compareTo(b.path)))
      : <File>[];

  test(
    'multiple Rust caches in one job must not clean each other’s Cargo tools',
    () {
      // GitHub job 153707868406: the first post action removed cargo/bin.
      // Three subsequent cargo metadata calls failed, saving 2.5 KB caches
      // that were still reported as exact hits on future runs. A job's
      // caches include the ones its reusable build and composite actions
      // run (workflowSteps expands both), since they share one runner.
      int checkedJobs = 0;
      for (final File workflow in workflows) {
        final String name = workflow.uri.pathSegments.last;
        if (isBuildWorkflow(name)) continue;
        final YamlMap jobs = workflowYaml(name)['jobs'] as YamlMap;
        for (final String job in jobs.keys.cast<String>()) {
          final List<YamlMap> caches = workflowSteps(name, job)
              .where(
                (YamlMap s) => (s['uses'] as String? ?? '').startsWith(
                  'Swatinem/rust-cache@',
                ),
              )
              .toList();
          if (caches.length < 2) continue;
          checkedJobs++;
          for (final YamlMap cache in caches) {
            expect(
              (cache['with'] as YamlMap)['cache-bin'],
              'false',
              reason: '$name/$job: ${cache['name']}',
            );
          }
        }
      }
      expect(checkedJobs, greaterThanOrEqualTo(3));
    },
  );

  final List<_CacheStep> allCacheSteps = <_CacheStep>[];
  final Map<String, int> earliestGradleSed = <String, int>{};
  final RegExp gradleSed = RegExp(r'\bsed\b[^\n]*\b(build|settings)\.gradle\b');

  for (final File workflow in workflows) {
    final String name = workflow.uri.pathSegments.last;
    if (isBuildWorkflow(name)) continue;
    final List<YamlMap> steps = allWorkflowSteps(name);
    for (int i = 0; i < steps.length; i++) {
      final YamlMap step = steps[i];
      if (gradleSed.hasMatch(maskHashComments(step['run'] as String? ?? ''))) {
        earliestGradleSed.putIfAbsent(name, () => i);
      }
      final String uses = step['uses'] as String? ?? '';
      final bool restoreOnly = uses.startsWith('actions/cache/restore@');
      if (!restoreOnly && !uses.startsWith('actions/cache@')) continue;
      final YamlMap inputs = step['with'] as YamlMap;
      List<String> lines(String key) => (inputs[key] as String? ?? '')
          .split('\n')
          .map((String line) => line.trim())
          .where((String line) => line.isNotEmpty)
          .toList();
      allCacheSteps.add(
        _CacheStep(
          workflow: name,
          line: i + 1,
          header: step['name'] as String? ?? uses,
          paths: lines('path'),
          key: inputs['key'] as String,
          restoreKeys: lines('restore-keys'),
          restoreOnly: restoreOnly,
        ),
      );
    }
  }

  test('扫描到了 actions/cache 步骤（守卫没跑空）', () {
    expect(
      allCacheSteps,
      isNotEmpty,
      reason:
          '一个 actions/cache 步骤都没扫到，说明块切分坏了或 workflow 改版了；'
          '本守卫的其余断言此时全部无意义。',
    );
  });

  test('没有 workflow 再为 pub cache 目录挂第二个 actions/cache', () {
    // flutter-action 的 `cache: true` 已经存过这两个目录（Linux/macOS 是
    // ~/.pub-cache，Windows 是 %LOCALAPPDATA%\Pub\Cache）。
    bool isPubCachePath(String p) {
      final String v = p.toLowerCase().replaceAll(r'\', '/');
      return v.contains('.pub-cache') ||
          (v.contains('appdata/local/pub/cache'));
    }

    final List<String> offenders = allCacheSteps
        .where((_CacheStep s) => s.paths.any(isPubCachePath))
        .map(
          (_CacheStep s) =>
              '${s.workflow}:${s.line} ${s.header} '
              '(path: ${s.paths.join(", ")})',
        )
        .toList();

    expect(
      offenders,
      isEmpty,
      reason:
          'subosito/flutter-action@v2 的 `cache: true` 已经把 pub cache 存成 '
          '`flutter-pub-<os>-...-<pubspec.lock hash>` 了；再挂一个 actions/cache 只是'
          '把同一批字节换个 key 名存第二遍，白占 GitHub 那 10 GB 配额（三平台 447 MB）'
          '并让每个作业多解压一次。删掉这些步骤：\n${offenders.join("\n")}',
    );
  });

  group('Gradle 缓存', () {
    final List<_CacheStep> gradleSteps = allCacheSteps
        .where((_CacheStep s) => s.key.contains('-gradle-'))
        .toList();

    test('三个 Android workflow 各有且仅有一个 Gradle 缓存步骤', () {
      final List<String> owners =
          gradleSteps.map((_CacheStep s) => s.workflow).toList()..sort();
      expect(
        owners,
        equals(<String>['build-multiplatform.yml', 'main.yml', 'release.yml']),
        reason:
            'Gradle 缓存步骤的归属变了。多一个 workflow 存 Gradle 缓存就多一条 '
            '2.7 GB 级记录，改动前先算配额；少一个则说明本守卫已失去锚点。'
            '实际扫到：$owners',
      );
    });

    test('三处的 path + key + restore-keys 逐字相同', () {
      final Set<String> shapes = gradleSteps
          .map(
            (_CacheStep s) =>
                'path=${s.paths.join("|")} key=${s.key} '
                'restore=${s.restoreKeys.join("|")}',
          )
          .toSet();
      expect(
        shapes.length,
        1,
        reason:
            'Gradle 缓存 key 只要有一处不同，同一份 2.7 GB 内容就会被存成两条。'
            'develop 上真发生过：`Linux-gradle-6facc6ed…` 与 '
            '`Linux-gradle-5709404c…` 只差 89,953 B。当前形状：\n'
            '${gradleSteps.map((_CacheStep s) => "${s.workflow}:${s.line} "
                "path=${s.paths} key=${s.key}").join("\n")}',
      );
    });

    // 2026-09-30 实测：缓存 10.8 GB > 10 GB 配额、约一小时整体轮换一遍，最大的搅动是
    // 每个 PR ref 各存一份约 1.7 GB 的 `Linux-gradle-v2`。PR 本来就能读到基线分支
    // （develop）的条目，精确命中时不会再存；可一旦 develop 那份被挤掉，每个 PR 都
    // miss、都各存一份，再把更多条目挤掉——恶性循环。所以只让 push develop/main 的
    // release.yml 写，PR 侧的 main.yml / build-multiplatform.yml 只读。
    test('只有 release.yml 写 Gradle 缓存，PR 侧只读', () {
      final List<String> writers = gradleSteps
          .where((_CacheStep s) => !s.restoreOnly)
          .map((_CacheStep s) => s.workflow)
          .toList();
      expect(
        writers,
        equals(<String>['release.yml']),
        reason:
            '每个 PR ref 各存一份 1.7 GB Gradle 缓存会把整个配额冲掉；'
            'PR 侧请用 actions/cache/restore@。实际写入方：$writers',
      );
    });

    test('只缓存下载物，不缓存 transforms 之类的派生产物', () {
      final List<String> offenders = <String>[];
      for (final _CacheStep step in gradleSteps) {
        for (final String p in step.paths) {
          final String v = p.trim();
          // 整个 ~/.gradle/caches（或 ~/.gradle）会把 <ver>/transforms 一起吞进来。
          if (v == '~/.gradle' ||
              v == '~/.gradle/' ||
              v == '~/.gradle/caches' ||
              v == '~/.gradle/caches/') {
            offenders.add('${step.workflow}:${step.line} path 含 "$v"');
          }
        }
      }
      expect(
        offenders,
        isEmpty,
        reason:
            '`~/.gradle/caches` 全量里 `<ver>/transforms` 是可从 modules-2 '
            '重算的构建产物（本机实测 5,073.7 MB vs modules-2 的 1,937.2 MB）。'
            '缓存它是拿配额换 CPU，而配额才是本仓的瓶颈。只列 '
            '`~/.gradle/caches/modules-2` / `~/.gradle/caches/journal-1` / '
            '`~/.gradle/wrapper/dists`：\n${offenders.join("\n")}',
      );
    });

    test('Gradle 缓存步骤必须排在改写 build.gradle/settings.gradle 的 sed 前面', () {
      // 反向锚：那些 sed 还在，才说明这条排序断言仍有对象可查。
      expect(
        earliestGradleSed.keys.toSet(),
        containsAll(<String>[
          'build-multiplatform.yml',
          'main.yml',
          'release.yml',
        ]),
        reason:
            '三个 workflow 里删 aliyun 镜像的 sed 消失了？若注入方式改版请同步'
            '更新本守卫，别让它空转。实际：${earliestGradleSed.keys.toList()..sort()}',
      );

      final List<String> offenders = <String>[];
      for (final _CacheStep step in gradleSteps) {
        final int? sedLine = earliestGradleSed[step.workflow];
        if (sedLine == null) continue;
        if (sedLine + 1 < step.line) {
          offenders.add(
            '${step.workflow}: sed 在第 ${sedLine + 1} 步，'
            'Gradle 缓存步骤在第 ${step.line} 步',
          );
        }
      }
      expect(
        offenders,
        isEmpty,
        reason:
            'hashFiles() 算的是**当时磁盘上**的内容。sed 改过 build.gradle / '
            'settings.gradle 之后再算 key，得到的哈希与「没改过」的 workflow 不同，'
            '同一份 Gradle 缓存就被存成两条 2.7 GB 记录。把 sed 步骤挪到缓存步骤'
            '之后（gradle 真正跑起来之前即可）：\n${offenders.join("\n")}',
      );
    });
  });

  test('PR 关闭后回收 PR 作用域缓存的 workflow 还在，且不碰发布', () {
    // refs/pull/<N>/merge 桶还给配额的入口：合并的 PR 在 push 到 develop 时由
    // supersede-develop-releases.yml 清（fork PR 也覆盖），同仓 PR 未合并就关由
    // cache-cleanup.yml 清；两者共用 tool/cleanup_pr_ci.sh。GitHub 自己要等
    // 7 天无访问才回收。
    final File script = File('../tool/cleanup_pr_ci.sh');
    expect(script.existsSync(), isTrue);
    final String sh = script.readAsStringSync();
    expect(
      sh,
      contains(r'gh api -X DELETE "repos/$REPO/actions/caches/$id"'),
      reason: '清理必须真的调 DELETE /actions/caches',
    );
    final List<String> texts = <String>[sh];
    for (final String name in <String>[
      'cache-cleanup.yml',
      'supersede-develop-releases.yml',
    ]) {
      final File wf = File('../.github/workflows/$name');
      expect(wf.existsSync(), isTrue, reason: '$name 不见了');
      final String masked = maskHashComments(wf.readAsStringSync());
      expect(
        masked,
        contains('bash tool/cleanup_pr_ci.sh'),
        reason: '$name 必须真的跑清理脚本',
      );
      texts.add(masked);
    }
    // 回收链路绝不能长出发布动作（CLAUDE.md 发布通道硬规则）。
    for (final String text in texts) {
      for (final String forbidden in <String>[
        'softprops/action-gh-release',
        'gh release create',
        'make_latest',
      ]) {
        expect(
          text.contains(forbidden),
          isFalse,
          reason: 'PR 缓存回收链路不得触碰发布链路，发现：$forbidden',
        );
      }
    }
  });
}

/// 一个 `actions/cache` 步骤的规范化形状。
class _CacheStep {
  const _CacheStep({
    required this.workflow,
    required this.line,
    required this.header,
    required this.paths,
    required this.key,
    required this.restoreKeys,
    required this.restoreOnly,
  });

  final String workflow;

  /// 从 1 起算的展开步骤序号。
  final int line;
  final String header;
  final List<String> paths;
  final String key;
  final List<String> restoreKeys;

  /// `actions/cache/restore@`：只读，不写配额。
  final bool restoreOnly;
}
