// tests-for-changes: .github/workflows/**

import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/ci_workflows.dart' show ciConditionConjuncts;
import '../helpers/workflow_yaml.dart';

/// 守卫：原生产物持久库（`.github/actions/native-artifact-store`）的名字只有一种算法，
/// 且 PR 门读的每一份件在可信 ref（develop）上都有生产方。
///
/// 持久库按**名字精确匹配**取件，只信 develop / main 的 run。两类失效都是静默的：
///
/// * 生产方和消费方各算一遍名字，一边多哈希一个目录 / 少一个工具链钉版，两边就永远
///   对不上——PR 照常冷编、全绿，只是持久库形同虚设；反过来少哈希一个输入，则会把
///   旧输入编出的件喂给新源码。所以名字只许由 `.github/actions/native-store-names`
///   （`names.sh`）算，workflow 里不得再内联拼名字。
/// * build-multiplatform.yml 在 develop push 上不跑，它读的件若没有别的 workflow 在
///   develop 上存，每条新 PR 首跑都 miss（2026-09-30 的「信任缺口」）。所以 PR 门
///   restore 的每个（平台, 件）都必须由 release-desktop.yml 或 native-cache-warm.yml
///   在**同一种 runner、同样的 CC/CXX** 下 save。
///
/// 从入口按 mode 选中实际执行的步骤。复合动作内部的 restore 须将命中结果
/// 按原样导出到调用步骤，外层 save 才能使用同一条 key 对应的命中判定。
void main() {
  final Directory workflowsDir = Directory('../.github/workflows');
  final File namesScript = File(
    '../.github/actions/native-store-names/names.sh',
  );
  final File namesAction = File(
    '../.github/actions/native-store-names/action.yml',
  );

  final Map<String, List<_Job>> jobsByWorkflow = <String, List<_Job>>{};
  if (workflowsDir.existsSync()) {
    for (final File f in workflowsDir.listSync().whereType<File>()) {
      if (!f.path.endsWith('.yml') && !f.path.endsWith('.yaml')) continue;
      final String name = f.uri.pathSegments.last;
      if (isBuildWorkflow(name)) continue;
      jobsByWorkflow[name] = <_Job>[
        for (final String id
            in (workflowYaml(name)['jobs'] as YamlMap).keys.cast<String>())
          _Job(name, id),
      ];
    }
  }
  final List<_Job> allJobs = jobsByWorkflow.values
      .expand((List<_Job> j) => j)
      .toList();
  final List<_Job> storeJobs = allJobs
      .where((_Job j) => j.storeSteps.isNotEmpty)
      .toList();

  test('前置：脚本、action 与持久库步骤都扫到了（守卫没跑空）', () {
    expect(namesScript.existsSync(), isTrue, reason: namesScript.path);
    expect(namesAction.existsSync(), isTrue, reason: namesAction.path);
    final int steps = storeJobs.fold<int>(
      0,
      (int n, _Job j) => n + j.storeSteps.length,
    );
    expect(
      steps,
      greaterThanOrEqualTo(30),
      reason: '只扫到 $steps 个 native-artifact-store 步骤；入口或复合动作解析失效了？',
    );
    for (final String wf in <String>[
      'build-multiplatform.yml',
      'release-desktop.yml',
      'native-cache-warm.yml',
    ]) {
      expect(
        (jobsByWorkflow[wf] ?? <_Job>[]).any(
          (_Job j) => j.storeSteps.isNotEmpty,
        ),
        isTrue,
        reason: '$wf 里一个持久库步骤都没扫到',
      );
    }
  });

  test('持久库步骤的 name 一律取自 native-store-names 的输出', () {
    final List<String> offenders = <String>[];
    for (final _Job job in storeJobs) {
      for (final _StoreStep s in job.storeSteps) {
        if (s.key == null) {
          offenders.add('${job.where}：${s.rawName}');
        }
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '持久库名字必须是 `\${{ steps.native_store.outputs.<key> }}`，'
          '不许在 workflow 里内联拼：\n${offenders.join('\n')}',
    );
  });

  test('每个用持久库的 job 都由 native-store-names action 算名字（不内联）', () {
    final List<String> offenders = <String>[];
    for (final _Job job in storeJobs) {
      final List<YamlMap> resolvers = job.steps
          .where((YamlMap s) => s['id'] == 'native_store')
          .toList();
      if (resolvers.length != 1) {
        offenders.add(
          '${job.where}：id: native_store 的步骤有 ${resolvers.length} 个',
        );
        continue;
      }
      final YamlMap r = resolvers.single;
      if (r['uses'] != _resolver || job.platform == null) {
        offenders.add(
          '${job.where}：native_store 步骤没有 uses '
          './.github/actions/native-store-names + platform',
        );
      }
    }
    // 任何地方都不许再有别的「native_store」式内联计算。
    for (final _Job job in allJobs) {
      for (final YamlMap s in job.steps) {
        if (s['id'] == 'native_store' && s['uses'] != _resolver) {
          offenders.add('${job.where}：内联计算的 native_store 步骤');
        }
      }
    }
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });

  test('用到的每个 key 都由 names.sh 在对应平台分支里产出', () {
    final String script = namesScript.readAsStringSync();
    final List<String> offenders = <String>[];
    for (final _Job job in storeJobs) {
      final String? platform = job.platform;
      if (platform == null) continue;
      final String? branch = _caseBranch(script, platform);
      if (branch == null) {
        offenders.add('${job.where}：names.sh 没有 `$platform)` 分支');
        continue;
      }
      for (final _StoreStep s in job.storeSteps) {
        final String? key = s.key;
        if (key == null) continue;
        if (!branch.contains('"$key=')) {
          offenders.add(
            '${job.where}：key `$key` 不在 names.sh 的 $platform 分支里'
            '（输出会是空串，restore 永远 miss）',
          );
        }
      }
    }
    final YamlMap outputs = actionYaml(_resolver)['outputs'] as YamlMap;
    for (final String key in _allKeys(storeJobs)) {
      if (outputs[key]?['value'] != '\${{ steps.names.outputs.$key }}') {
        offenders.add('action.yml 没有转发 names 步骤的输出 `$key`');
      }
    }
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });

  test('名字哈希不吃 Markdown：改 README 不得让各端原生件全部重编', () {
    final String script = namesScript.readAsStringSync();
    // 源码部分交给本机 / dist worker 共用的那一个实现（tool/native_crates.py tree-key）；它滤掉 .md
    // （2026-10-07 一次 README 改动让四端 libtorrent 冷编），由 tool/native_crates_test.py 的
    // test_markdown_does_not_change_key 钉住行为。
    expect(
      script,
      contains(r'"$py" tool/native_crates.py tree-key "$@"'),
      reason:
          'tree_hash 的源码键必须走 tool/native_crates.py tree-key，不在 names.sh 里另算',
    );
    expect(
      RegExp(r'^[^#\n]*git ls-tree', multiLine: true).hasMatch(script),
      isFalse,
      reason: 'names.sh 不另写一份源码哈希',
    );
  });

  test('持久库构建取与名字哈希同源的 Rust 版本', () {
    final List<String> offenders = <String>[];
    for (final _Job job in storeJobs) {
      for (final YamlMap s in job.steps) {
        if (!(s['uses'] as String? ?? '').startsWith(
          'dtolnay/rust-toolchain@',
        )) {
          continue;
        }
        if (s['with']?['toolchain'] !=
            r'${{ steps.native_store.outputs.p2p_rust }}') {
          offenders.add('${job.where}：${s['name']}');
        }
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '用持久库的 job 里，Rust 工具链必须读 native_store.outputs.p2p_rust：'
          '写死的钉版改了不会让名字变，旧工具链编的件会被当成新的复用。\n'
          '${offenders.join('\n')}',
    );
  });

  test('save 只在 restore 未命中之后发生（同 job、同 key）', () {
    final List<String> offenders = <String>[];
    for (final _Job job in storeJobs) {
      final Map<String, String> restoreIdByKey = <String, String>{};
      for (final _StoreStep s in job.storeSteps) {
        final String? key = s.key;
        if (key == null) continue;
        if (s.mode == 'restore') {
          if (s.step['id'] == null) {
            offenders.add('${job.where}：restore `$key` 没有 id，save 无从判断命中');
          } else {
            restoreIdByKey[key] = s.step['id'] as String;
          }
        } else if (s.mode == 'save') {
          final String? rid = restoreIdByKey[key];
          if (rid == null) {
            offenders.add('${job.where}：save `$key` 之前没有同 key 的 restore');
            continue;
          }
          final List<String> terms = ciConditionConjuncts(
            s.step['if'] as String? ?? '',
          );
          // packaged 是整组库、逐 crate 复用（tool/native_release_store.py）：命中了也可能有
          // 一个 crate 要重编，所以它的「没命中」是「这次编出了新的一份」。
          final bool missed = key == 'packaged'
              ? terms.any(
                  RegExp(
                    r"^steps\.\w+\.outputs\.packaged-new == 'true'$",
                  ).hasMatch,
                )
              : terms.contains("steps.$rid.outputs.hit != 'true'");
          if (!missed) {
            offenders.add(
              '${job.where}：save `$key` 没挂 '
              "`if: steps.$rid.outputs.hit != 'true'`",
            );
          }
        } else {
          offenders.add('${job.where}：未知 mode ${s.mode}');
        }
      }
    }
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });

  test('PR 门读的每份件都在 develop 上有同环境的生产方（信任缺口）', () {
    final List<_Job> producers = <_Job>[
      ...?jobsByWorkflow['release-desktop.yml'],
      ...?jobsByWorkflow['native-cache-warm.yml'],
    ];
    final List<String> offenders = <String>[];
    int checked = 0;
    for (final _Job consumer
        in jobsByWorkflow['build-multiplatform.yml'] ?? <_Job>[]) {
      for (final _StoreStep s in consumer.storeSteps) {
        if (s.mode != 'restore' || s.key == null) continue;
        checked++;
        final bool produced = producers.any(
          (_Job p) =>
              p.platform == consumer.platform &&
              p.runsOn == consumer.runsOn &&
              p.compilerEnv == consumer.compilerEnv &&
              p.storeSteps.any(
                (_StoreStep ps) => ps.mode == 'save' && ps.key == s.key,
              ),
        );
        if (!produced) {
          offenders.add(
            '${consumer.where}：(${consumer.platform}, ${s.key}) '
            'runs-on=${consumer.runsOn} env=${consumer.compilerEnv}',
          );
        }
      }
    }
    expect(
      checked,
      greaterThanOrEqualTo(8),
      reason: 'build-multiplatform.yml 只扫到 $checked 个 restore',
    );
    expect(
      offenders,
      isEmpty,
      reason:
          '这些 PR 门读的件在 develop 上没有生产方（或生产方的 runner / CC/CXX '
          '与消费方不同，名字对不上）：每条新 PR 首跑都会冷编。在 '
          'native-cache-warm.yml 里补上同环境的 restore→build→verify→save：\n'
          '${offenders.join('\n')}',
    );
  });

  test('native-cache-warm 在 develop push 上跑，且路径覆盖所有名字输入', () {
    final String warm = File(
      '${workflowsDir.path}/native-cache-warm.yml',
    ).readAsStringSync();
    expect(warm, contains("branches: ['develop']"));
    expect(
      warm,
      contains('schedule:'),
      reason: '名字带 runner 镜像版本，镜像换代与 push 无关，要靠定时补齐',
    );
    // names.sh 哈希的每个目录 + 基建本身，改了都必须触发预热。
    for (final String path in <String>[
      'native/fushi_torrent/**',
      'native/fushi_p2p/**',
      'native/fushi_anki_sync/**',
      '.github/actions/setup-fushi-anki-sync/**',
      '.github/actions/setup-fushi-rust/**',
      'rust-toolchain.toml',
      '.github/actions/native-artifact-store/**',
      '.github/actions/native-store-names/**',
    ]) {
      expect(warm, contains("- '$path'"), reason: '缺 push path $path');
    }
  });
}

/// `names.sh` 里 `  <platform>)` 到下一个 `;;` 之间的文本。
String? _caseBranch(String script, String platform) {
  final List<String> lines = script.split('\n');
  final int start = lines.indexWhere(
    (String line) => line.trim() == '$platform)',
  );
  if (start < 0) return null;
  final int end = lines.indexWhere(
    (String line) => line.trim() == ';;',
    start + 1,
  );
  return end < 0 ? null : lines.getRange(start, end).join('\n');
}

Set<String> _allKeys(List<_Job> jobs) => <String>{
  for (final _Job j in jobs)
    for (final _StoreStep s in j.storeSteps)
      if (s.key != null) s.key!,
  'p2p_rust',
};

const String _resolver = './.github/actions/native-store-names';
const String _store = './.github/actions/native-artifact-store';
const String _vendored = './.github/actions/fetch-vendored-binaries';

class _Job {
  _Job(this.workflow, this.name);

  final String workflow;
  final String name;
  late final YamlMap job = workflowJob(workflow, name);
  late final String? profile =
      workflowYaml(workflow)['jobs'][name]['with']?['mode'] as String?;
  late final List<YamlMap> steps = workflowDirectSteps(workflow, name);
  late final List<_StoreStep> storeSteps = _readStoreSteps().toList();

  String get where => '$workflow#$name';
  Object? get runsOn => job['runs-on'];

  /// 两个变量都参与名字哈希，缺省值也要相同。
  (Object?, Object?) get compilerEnv => (job['env']?['CC'], job['env']?['CXX']);

  String? get platform {
    for (final YamlMap step in steps) {
      if (step['id'] == 'native_store') {
        return step['with']?['platform'] as String?;
      }
    }
    return null;
  }

  Iterable<_StoreStep> _readStoreSteps() sync* {
    // vendored 的名字来自 manifest（vendored_binaries_manifest_guard_test）。
    // 只认本作用域真实的 fetch 步骤或从它转发的输出，不按后缀一概放行。
    final Set<String> vendoredNames = <String>{};
    for (final YamlMap step in steps) {
      final String uses = step['uses'] as String? ?? '';
      if (!uses.startsWith('./.github/actions/')) continue;
      final String? id = step['id'] as String?;
      if (uses == _vendored) {
        if (id != null) {
          vendoredNames.add('\${{ steps.$id.outputs.store-name }}');
        }
      } else if (uses == _store) {
        final String key = step['with']?['name'] as String? ?? '';
        if (!vendoredNames.contains(key)) {
          yield _StoreStep(
            step,
            key,
            step['with']?['mode'] as String?,
            profile,
          );
        }
      } else {
        final YamlMap action = actionYaml(uses);
        for (final YamlMap inner in actionDirectSteps(
          uses,
          step['with']?['mode'] as String?,
        )) {
          if (inner['uses'] == _vendored &&
              id != null &&
              action['outputs']?['kit-name']?['value'] ==
                  '\${{ steps.${inner['id']}.outputs.store-name }}') {
            vendoredNames.add('\${{ steps.$id.outputs.kit-name }}');
          }
          if (inner['uses'] != _store) continue;
          // restore 在动作内、save 在 job 内。步骤 id 只在自己的作用域可见。
          if (inner['with']?['mode'] != 'restore' ||
              inner['with']?['name'] != r'${{ inputs.store-name }}' ||
              inner['id'] == null ||
              action['outputs']?['hit']?['value'] !=
                  '\${{ steps.${inner['id']}.outputs.hit }}') {
            throw StateError(
              '$where：$uses 必须原样传入 store-name 并导出 restore 的 hit',
            );
          }
          yield _StoreStep(
            step,
            step['with']?['store-name'] as String? ?? '',
            'restore',
            profile,
          );
        }
      }
    }
  }
}

class _StoreStep {
  _StoreStep(this.step, this.rawName, this.mode, this.profile);

  final YamlMap step;
  final String rawName;
  final String? mode;

  final String? profile;

  // 只接受同一件的 release / debug 两个真实输出。按入口求值，避免把
  // PR 的 debug restore 与 release save 误配成同一个生产者。
  String? get key {
    const String prefix = 'steps.native_store.outputs.';
    const String branch = "inputs.mode == 'release' && ";
    if (!rawName.startsWith(r'${{ ') || !rawName.endsWith(' }}')) return null;
    final String expr = rawName.substring(4, rawName.length - 3);
    String? output(String value) {
      if (!value.startsWith(prefix)) return null;
      final String key = value.substring(prefix.length);
      return RegExp(r'^[a-z0-9_]+$').hasMatch(key) ? key : null;
    }

    if (!expr.startsWith(branch)) return output(expr);
    final List<String> choices = expr.substring(branch.length).split(' || ');
    if (choices.length != 2) return null;
    final String? release = output(choices.first);
    final String? debug = output(choices.last);
    if (release == null ||
        !release.endsWith('_release') ||
        debug != release.replaceFirst(RegExp(r'_release$'), '_debug')) {
      return null;
    }
    return switch (profile) {
      'release' => release,
      'pr' => debug,
      _ => null,
    };
  }
}
