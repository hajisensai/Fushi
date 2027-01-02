// tests-for-changes: .github/scripts/server_smoke_status.sh .github/scripts/server_smoke_status_test.sh .github/workflows/** fushi/tool/**/*.dart fushi/integration_test/** fushi/test_driver/** fushi/test/helpers/**

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:test/test.dart';

import '../../tool/test_flow/ci_workflows.dart' as ci;
import '../../tool/test_flow/git_bash.dart' show resolveBash;
import '../../tool/tests_for_changes.dart' show relativeImportClosure;
import '../helpers/native_registry.dart';
import '../helpers/workflow_yaml.dart';

/// 守卫（2026-09-30）：build-multiplatform.yml 的 PR 路径门。
///
/// 所有者拍板两件事：① 不再在 CI 构建 Linux **app**，Linux 只剩无头服务端随包原生库的
/// `linux-server` job；② PR 上的平台 job 只在改到该平台的原生 / 打包输入时才跑
/// （upstream 09-20..09-30 的 232 条 PR 里，153 条只改 Dart / 文档的 PR 吃掉平台 job
/// 约 62% 的分钟数、零真拦截；3 次真拦截全在改原生代码的 PR 上）。
///
/// 路径门的失效全是静默的：
/// * job 多读了一个目录，却没进它的路由正则——改那个目录的 PR 从此不编这个平台，全绿；
/// * workflow 级 `paths:` 把某条路由的输入挡在外面（例：`!packages/fushi_server/**`
///   会让只改服务端的 PR 连 changes job 都走不到）；
/// * 有人把 `needs: changes` / `if:` 从某个平台 job 上删掉，或让 push / dispatch 也吃路径门。
///
/// 从入口节点检查触发器、依赖和条件，按实际 mode 展开复用 job 与本地动作。
/// 从 changes job 的 classify 脚本里取出真正生效的正则与路由，用 Dart RegExp
/// 回放（这几条正则只用 `^ $ | () [^/] \.`，ERE 与 Dart 语义一致），再对账每个平台
/// job 正文调用到的仓库路径、它 restore 的持久库件的输入目录（names.sh），以及它编 / 核对的
/// 原生 crate 的派生输入（nativeCrateInputs：Cargo path 依赖、verify_abi.sh 经 native_crates.py
/// abi-verify 读的登记表与 abi-inputs）。
void main() {
  const String file = 'build-multiplatform.yml';
  final File namesScript = File(
    '../.github/actions/native-store-names/names.sh',
  );
  final YamlMap on = workflowYaml(file)['on'] as YamlMap;
  final Map<String, NativeWorkflowJob> jobs = nativeWorkflowJobs(file);
  final NativeWorkflowJob changes = jobs['changes']!;
  final YamlMap checkout = changes.steps.singleWhere(
    (YamlMap step) =>
        (step['uses'] as String? ?? '').startsWith('actions/checkout@'),
  );
  final String changesJob =
      changes.steps.singleWhere(
            (YamlMap step) => step['id'] == 'classify',
          )['run']
          as String;
  // 服务端路由的 Dart 包段由 .github/scripts/server_path_filter.py 从 fushi_server 的传递依赖
  // 派生（workflow 里拼进 server_only），这里跑同一个脚本；原生库段由 native_route 推（见下）。
  final String serverDeps = _derivedServerDeps();
  final String script = namesScript.existsSync()
      ? namesScript.readAsStringSync().replaceAll('\r\n', '\n')
      : '';
  // names.sh 的输入数组：非 crate 输入写成字面量数组；crate 的输入取自登记表
  // （`X=($(crate_paths <crate>))` → tool/native_crates.py paths <crate>）。
  final Map<String, List<String>> arrays = <String, List<String>>{};
  for (final String line in script.split('\n')) {
    if (!RegExp(r'^[A-Z0-9_]+=\(.*\)$').hasMatch(line)) continue;
    final List<String> parts = line.split('=(');
    final String body = parts.last.substring(0, parts.last.length - 1);
    if (RegExp(r'^\$\(crate_paths [a-z0-9_]+\)$').hasMatch(body)) {
      arrays[parts.first] = nativeCrates(_repo, <String>[
        'paths',
        body.split(' ').last.replaceFirst(')', ''),
      ]);
    } else if (!body.contains(r'$')) {
      arrays[parts.first] = body.trim().split(RegExp(r'\s+'));
    }
  }
  final Map<String, Map<String, List<String>>> inputs =
      <String, Map<String, List<String>>>{};
  Map<String, List<String>> inputsFor(String platform) => inputs.putIfAbsent(
    platform,
    () => _namesInputsByKey(script, platform, {
      ...arrays,
      if (platform == 'windows' || platform == 'macos')
        'PACKAGED': [
          for (final crate in nativeCrates(_repo, [
            'list',
            '--host-build',
            platform,
          ]))
            if (crate != 'fushi_p2p') ...nativeCrates(_repo, ['paths', crate]),
        ],
    }),
  );
  Iterable<String> allInputs(String platform) =>
      inputsFor(platform).values.expand((List<String> paths) => paths);
  // changes job 里现场推出来的原生路由（`native_<x>="$(native_route <目标> <names.sh 平台>)"`）：
  // 用 CI 调的同一个实现 `tool/native_crates.py route-regex` 算，names.sh 的 `--inputs` 按它
  // 分支里 tree_hash 的实参回放。
  final Map<String, (String, String)> derivedRoutes =
      <String, (String, String)>{};
  for (final String line
      in changesJob.split('\n').map((String line) => line.trim())) {
    if (!RegExp(
      r'^native_[a-z]+="\$\(native_route [a-z]+ [a-z]+\)"$',
    ).hasMatch(line)) {
      continue;
    }
    final List<String> parts = line.split(' ');
    derivedRoutes[parts.first.split('=').first] = (
      parts[1],
      parts[2].replaceFirst(')"', ''),
    );
  }
  final Map<String, String> regexSources = <String, String>{
    ..._regexDefinitions(
      changesJob,
      splices: <String, String>{'server_deps': serverDeps},
    ),
    for (final MapEntry<String, (String, String)> d in derivedRoutes.entries)
      d.key: nativeCrates(_repo, <String>[
        'route-regex',
        d.value.$1,
        ...allInputs(d.value.$2),
      ]).single,
  };
  final Map<String, List<String>> routeVars = _routeDefinitions(changesJob);
  final Map<String, RegExp> routes = <String, RegExp>{
    for (final MapEntry<String, List<String>> r in routeVars.entries)
      r.key: RegExp(
        r.value.map((String v) => regexSources[v] ?? '(?!)').join('|'),
      ),
  };

  /// 路由输出名 -> 被它门控的 job。
  const Map<String, String> gatedJobs = <String, String>{
    'windows': 'windows',
    'macos': 'macos',
    'ios': 'ios',
    'server': 'linux-server',
  };

  Set<String> routed(String path) => <String>{
    for (final MapEntry<String, RegExp> r in routes.entries)
      if (r.value.hasMatch(path)) r.key,
  };

  test('前置：解析到 changes job、六组正则与四条路由（守卫没跑空）', () {
    expect(
      serverDeps,
      allOf(startsWith('packages/(fushi_'), isNot(contains('native/'))),
      reason:
          '.github/scripts/server_path_filter.py 没跑出服务端依赖段（缺 Python 3.8+？），'
          '或又抄了原生库段（原生输入只由 native_route 推）',
    );
    expect(
      changesJob,
      contains(
        r'server_deps="$(python3 .github/scripts/server_path_filter.py .)"',
      ),
      reason: 'server_only 的包段必须由脚本派生，不手抄',
    );
    expect(
      changesJob,
      isNotEmpty,
      reason: 'build-multiplatform.yml 没有 changes job',
    );
    expect(
      regexSources.keys.toSet(),
      containsAll(<String>[
        'app_common',
        'sdk_inputs',
        'smoke',
        'windows_only',
        'macos_only',
        'ios_only',
        'server_only',
      ]),
    );
    expect(routeVars.keys.toSet(), gatedJobs.keys.toSet());
    for (final MapEntry<String, List<String>> r in routeVars.entries) {
      for (final String v in r.value) {
        expect(
          regexSources.containsKey(v),
          isTrue,
          reason: 'route ${r.key} 引用了未定义的正则变量 $v',
        );
      }
    }
  });

  test('每条路由都带上现场推出来的原生输入；字面量正则不手抄原生库目录', () {
    // 路由 -> route-regex 目标与 names.sh 平台（linux-server restore 的是 names.sh linux 分支）。
    const Map<String, (String, String)> expected = <String, (String, String)>{
      'windows': ('windows', 'windows'),
      'macos': ('macos', 'macos'),
      'ios': ('ios', 'ios'),
      'server': ('server', 'linux'),
    };
    for (final MapEntry<String, (String, String)> e in expected.entries) {
      final List<String> derived = <String>[
        for (final String v in routeVars[e.key] ?? <String>[])
          if (derivedRoutes.containsKey(v)) v,
      ];
      expect(
        derived.map((String v) => derivedRoutes[v]),
        <(String, String)>[e.value],
        reason:
            'route ${e.key} 必须恰好带一个 native_route ${e.value.$1} ${e.value.$2} 推出来的变量',
      );
    }
    // 推导要读的文件都在 changes job 的稀疏检出里，且检出不再只在 PR 上跑（变量每次都要算）。
    for (final String pattern in <String>[
      '/.github/actions/native-store-names/',
      '/.github/actions/setup-fushi-rust/',
      '/rust-toolchain.toml',
      '/tool/native_crates.py',
      '/native/crates.json',
      '/native/*/Cargo.toml',
    ]) {
      expect(
        (checkout['with']['sparse-checkout'] as String).split('\n'),
        contains(pattern),
      );
    }
    expect(checkout['with']['sparse-checkout-cone-mode'], false);
    expect(checkout['if'], isNull, reason: 'native_route 每个事件都要读登记表与 names.sh');
    expect(
      changesJob,
      contains(
        r'inputs="$(bash .github/actions/native-store-names/names.sh --inputs "$2")"',
      ),
    );
    expect(
      changesJob,
      contains(r'python3 tool/native_crates.py route-regex "$1" $inputs'),
    );

    // 字面量正则里不许再出现任何原生库输入：登记表各目标的全部输入加 names.sh 各平台的输入。
    final Set<String> nativeInputs = <String>{
      for (final (String, String) d in expected.values) ...<String>[
        ...nativeCrates(_repo, <String>['route-paths', d.$1]),
        ...allInputs(d.$2),
      ],
    };
    expect(nativeInputs, contains('native/fushi_ffi_core'));
    final List<String> copied = <String>[
      for (final MapEntry<String, String> r in _regexDefinitions(
        changesJob,
      ).entries)
        for (final String input in nativeInputs)
          if (RegExp(r.value).hasMatch('$input/x') ||
              RegExp(r.value).hasMatch(input))
            '${r.key} 手抄了 $input',
    ];
    expect(
      copied,
      isEmpty,
      reason:
          '原生库输入由 native_route 现场推（登记表 + names.sh），字面量正则里抄一份就会'
          '和登记表漂移（native/fushi_ffi_core 就是这么漏掉 iOS 的）：\n${copied.join('\n')}',
    );
  });

  test('PR 上每个平台 job 都挂在 changes job 的对应输出上', () {
    for (final MapEntry<String, String> g in gatedJobs.entries) {
      final YamlMap header = jobs[g.value]!.caller;
      expect(
        header['needs'],
        'changes',
        reason: '${g.value} 没挂 needs: changes',
      );
      expect(
        header['if'],
        "needs.changes.outputs.${g.key} == 'true'",
        reason:
            '${g.value} 的 if 必须恰好是 changes 的 ${g.key} 输出'
            '（别加 always() / 别换成别的输出）',
      );
    }
    // changes job 必须声明这四个输出。
    for (final String key in gatedJobs.keys) {
      expect(
        changes.caller['outputs'][key],
        '\${{ steps.classify.outputs.$key }}',
      );
    }
  });

  test('push / workflow_dispatch / schedule 整轮全开；PR 按 merge commit 取改动', () {
    final String prArm = _caseArm(changesJob, 'pull_request');
    final String defaultArm = _caseArm(changesJob, '*');
    expect(
      prArm,
      contains('git diff --name-only --no-renames HEAD^1 HEAD'),
      reason: 'PR 的改动清单 = merge commit 对它的第一个父提交（与平台 job 构建同一提交）',
    );
    expect(prArm, isNot(contains('all=true')));
    expect(
      changesJob,
      isNot(matches(RegExp(r'^\s*schedule\)', multiLine: true))),
      reason: '默认分支是 develop，夜间 schedule 就是 develop 上的整轮兜底，不能落进不构建的分支',
    );
    expect(
      defaultArm,
      contains('all=true'),
      reason: 'push（main）、手动 dispatch 与夜间 schedule 必须整轮全开',
    );
    expect(checkout['with']['fetch-depth'], 2);
    expect(
      changesJob,
      contains(r'''if [ "$all" = true ] || grep -Eq "$re" "$files"; then'''),
    );

    expect(
      jobs.containsKey('nightly-develop'),
      isFalse,
      reason: '默认分支已是 develop，定时 run 就地整轮跑，不再需要派发器',
    );
    expect(on['schedule'], isNotEmpty);

    // Android appSmoke 仍只在人手动 dispatch 时跑，夜间整轮与 PR 都不带它；PR 上只有
    // changes 点名了集成测试才开这个 job，跑的也只是那几份。
    expect(
      jobs['android']!.caller['if'],
      "needs.changes.outputs.itests_android != '' || "
      "(github.event_name == 'workflow_dispatch' && "
      "(github.event.inputs.platform == 'all' || "
      "github.event.inputs.platform == 'android'))",
    );
  });

  test('点名的集成测试只在相关文件变了时跑，点到的文件都在、桌面那几份进了清单', () {
    final RegExp trigger = RegExp(regexSources['advanced_mining_itests']!);
    final Map<String, Object?> manifest =
        (jsonDecode(File('tool/test_flow/dist_itests.json').readAsStringSync())
                as Map<String, Object?>)['itests']!
            as Map<String, Object?>;
    for (final String platform in <String>['windows', 'android']) {
      final RegExpMatch named = RegExp(
        "itests_$platform='([^'\\n]+)'",
      ).firstMatch(changesJob)!;
      for (final String name in named[1]!.split(' ')) {
        final String path = 'integration_test/$name';
        expect(File(path).existsSync(), isTrue, reason: path);
        expect(manifest.keys, contains(path));
        expect(trigger.hasMatch('fushi/$path'), isTrue, reason: path);
      }
    }
    for (final String path in <String>[
      'fushi/lib/src/mining/advanced_mining/advanced_mining_dialog.dart',
      'fushi/lib/src/mining/advanced_mining/advanced_mining_controller.dart',
      'fushi/lib/src/mining/advanced_mining/advanced_mining_capabilities.dart',
      'fushi/lib/src/pages/implementations/confirm_mine_round_trip.dart',
      'fushi/integration_test/helpers/advanced_mining_driver.dart',
      'fushi/integration_test/support/fake_ankiconnect.dart',
    ]) {
      expect(File('../$path').existsSync(), isTrue, reason: path);
      expect(trigger.hasMatch(path), isTrue, reason: path);
    }
    for (final String path in <String>[
      'fushi/lib/main.dart',
      'fushi/lib/src/pages/implementations/dictionary_popup_webview.dart',
      '.github/workflows/build-multiplatform.yml',
    ]) {
      expect(trigger.hasMatch(path), isFalse, reason: path);
    }
  });

  test('手动触发可以只编一个平台；默认、push、夜间与 PR 不受影响', () {
    final YamlMap input =
        (on['workflow_dispatch'] as YamlMap)['inputs']['platform'] as YamlMap;
    expect(input['default'], 'all');
    expect((input['options'] as YamlList).toSet(), <String>{
      'all',
      'android',
      ...gatedJobs.keys,
    }, reason: '每个平台都能单独挑，挑得到的都有 job');
    final YamlMap classify = changes.steps.singleWhere(
      (YamlMap step) => step['id'] == 'classify',
    );
    expect(
      classify['env']['ONLY'],
      r'${{ github.event.inputs.platform }}',
      reason: '别的触发方式没有 inputs，这里为空 = 不挑',
    );
    expect(
      changesJob,
      contains(r"""case "$ONLY" in ''|all|"$key") ;; *) on=false ;; esac"""),
    );
  });

  test('Linux server routes the bundled tests and their relative imports', () {
    final String workflow = File(
      '../.github/workflows/build-multiplatform.yml',
    ).readAsStringSync();
    final ci.CiJob job = ci
        .parseCiWorkflow('build-multiplatform.yml', workflow)
        .jobs
        .singleWhere((ci.CiJob j) => j.id == 'linux-server');
    final Set<String> checked = <String>{};
    String? read(String name) {
      final File file = File('../$name');
      return file.existsSync() ? file.readAsStringSync() : null;
    }

    for (final step in job.sequence) {
      for (final line in step.script) {
        if (!RegExp(r'\b(?:dart|flutter) test\b').hasMatch(line)) continue;
        // `cd packages/<名> && …` 里的那个目录（取整段匹配再拆词，不用捕获组）。
        final String? dir =
            RegExp(
              r'\bcd packages/[\w.-]+ &&',
            ).firstMatch(line)?[0]!.split(' ')[1] ??
            step.workingDirectory;
        expect(dir, startsWith('packages/'), reason: line);
        final targets = RegExp(r'\btest/[\w./-]+\.dart\b').allMatches(line);
        if (targets.isEmpty) {
          expect(
            routed('$dir/test/example_test.dart'),
            contains('server'),
            reason: line,
          );
          checked.add('$dir/test/');
        }
        for (final target in targets) {
          final String file = '$dir/${target.group(0)}';
          expect(read(file), isNotNull, reason: line);
          checked.add(file);
          expect(routed(file), contains('server'), reason: file);
          for (final input in relativeImportClosure(file, read)) {
            expect(routed(input), contains('server'), reason: input);
          }
        }
      }
    }
    expect(
      checked,
      contains('packages/fushi_server/test/dictionary_host_test.dart'),
    );
    expect(checked.length, greaterThanOrEqualTo(6));
    for (final file in <String>[
      'packages/fushi_server/test/server_data_lock_test.dart',
      'packages/fushi_server/test/support/built_cli.dart',
      'packages/fushi_engine/test/srs/srs_optimizer_test.dart',
    ]) {
      expect(routed(file), isNot(contains('server')), reason: file);
    }
  });

  test(
    'desktop routes cover the complete relative appSmoke dependency graph',
    () {
      String? source(String name) {
        final File file = File('../$name');
        return file.existsSync() ? file.readAsStringSync() : null;
      }

      final Set<String> inputs = <String>{};
      for (final String entry in <String>[
        'fushi/integration_test/app_smoke_test.dart',
        'fushi/test_driver/integration_test.dart',
        'fushi/tool/comprehensive_test_runner.dart',
        'fushi/tool/generate_test_fixtures.dart',
      ]) {
        expect(source(entry), isNotNull, reason: entry);
        inputs.addAll(relativeImportClosure(entry, source));
      }
      expect(
        inputs,
        containsAll(<String>[
          'fushi/tool/test_flow/comprehensive_test_matrix.dart',
          'fushi/integration_test/helpers/focus_driver.dart',
          'fushi/tool/test_flow/flutter_sdk_executables.dart',
          'fushi/tool/test_flow/flutter_sdk_paths.dart',
        ]),
      );
      // SDK preparation still runs on every platform independently of appSmoke.
      final Set<String> sdkInputs = relativeImportClosure(
        'fushi/tool/flutter_sdk_store.dart',
        source,
      ).toSet();
      expect(
        sdkInputs,
        containsAll(<String>[
          'fushi/tool/flutter_sdk_store.dart',
          'fushi/tool/test_flow/flutter_sdk_paths.dart',
          'fushi/tool/test_flow/sha256_hex.dart',
          'fushi/tool/patched_pub.dart',
        ]),
      );
      for (final String path in sdkInputs) {
        expect(routed(path), gatedJobs.keys.toSet(), reason: path);
      }
      for (final String input in inputs) {
        expect(
          routed(input),
          containsAll(<String>['windows', 'macos']),
          reason: input,
        );
      }
    },
  );

  test('路由回放：样例路径开对了 job', () {
    const Set<String> all = <String>{'windows', 'macos', 'ios', 'server'};
    const Set<String> apps = <String>{'windows', 'macos', 'ios'};
    final Map<String, Set<String>> cases = <String, Set<String>>{
      // 只改 Dart / 文档 / 版本号：一个平台 job 都不开（数据里零真拦截的那一类）。
      'fushi/lib/main.dart': <String>{},
      'fushi/lib/src/pages/implementations/reader_fushi_page.dart': <String>{},
      'fushi/test/build/some_guard_test.dart': <String>{},
      'fushi/integration_test/some_feature_itest.dart': <String>{},
      'fushi/pubspec.yaml': <String>{},
      'fushi/linux/CMakeLists.txt': <String>{},
      'docs/agent/build.md': <String>{},
      // 平台目录。
      'fushi/windows/runner/flutter_window.cpp': <String>{'windows'},
      'fushi/macos/Runner/AppDelegate.swift': <String>{'macos'},
      'fushi/ios/Runner/AppDelegate.swift': <String>{'ios'},
      'fushi/apple/FushiSystemOcr.swift': <String>{'macos', 'ios'},
      'packages/flutter_inappwebview_windows/windows/in_app_webview.cpp':
          <String>{'windows'},
      'packages/gamepads_windows/lib/gamepads_windows.dart': <String>{
        'windows',
      },
      // 原生库：进哪个包就开哪个。
      'native/fushi_p2p/src/lib.rs': all,
      'packages/fushi_p2p/lib/src/ffi/fushi_p2p_bindings.dart': all,
      // SRS 排程内核（fsrs-rs）：三个 app 随包 + 服务端随包；verify_abi.sh 读 Dart 绑定。
      'native/fushi_fsrs/src/lib.rs': all,
      'packages/fushi_srs/lib/src/ffi/fushi_fsrs_bindings.dart': all,
      // 网页广告拦截内核（adblock-rust）：只随三个 app，无头服务端不带；verify_abi.sh 读 Dart 绑定。
      'native/fushi_web_core/src/lib.rs': apps,
      'packages/fushi_web_core/lib/src/ffi/fushi_web_core_bindings.dart': apps,
      // 计算内核（硬依赖）：同 fushi_fsrs，三个 app 随包 + 服务端随包；verify_abi.sh 递归读
      // packages/fushi_compute/lib 下各域的 Dart 绑定。
      'native/fushi_compute/src/lib.rs': all,
      'native/fushi_compute/build_linux_so.sh': all,
      'packages/fushi_compute/lib/src/fushi_compute_library.dart': all,
      'packages/fushi_compute/lib/src/hash/ffc_hash.dart': all,
      // crate 的派生输入（Cargo path 依赖如 fushi_ffi_core、verify_abi.sh 读的绑定 / 公共脚本）不在
      // 这里逐条列：由「每个平台 job 编 / 核对的原生 crate，其派生输入都被它的路由覆盖」统一派生对账。
      // RWKV-Instant 排程推理（硬依赖，AGPL）：同 fushi_compute，三个 app 随包 + 服务端随包；
      // verify_abi.sh 递归读 packages/fushi_rwkv/lib 下的 Dart 绑定。
      'native/fushi_rwkv/src/lib.rs': all,
      'native/fushi_rwkv/build_linux_so.sh': all,
      'packages/fushi_rwkv/lib/src/fushi_rwkv_library.dart': all,
      // 共用 FFI 核心：不是库，是五个 crate 的 Cargo path 依赖（登记表按 Cargo.toml 推出来）——
      // 编这些 crate 的平台都要开，iOS 经伞形库同样读它。
      'native/fushi_ffi_core/src/lib.rs': all,
      // iOS 伞形静态库（fushi_p2p + fushi_fsrs + fushi_compute + fushi_web_core + fushi_rwkv 合一）只有 iOS job 编。
      'native/fushi_ios_umbrella/src/lib.rs': <String>{'ios'},
      // fushidicts 编进三个 app，也随无头服务端包（linux-server 编 .so + 冒烟）。
      'native/fushidicts/src/fushidicts.cpp': all,
      'native/fushidicts/build_linux_so.sh': all,
      // 去屈折变形表随服务端包（bundle/share/fushi/transforms）；app 侧是 Dart 资产。
      'fushi/assets/transforms/ja.json': <String>{'server'},
      'native/galgame_hook/src/hook.cpp': <String>{'windows'},
      'native/fushi_torrent/fushi_torrent_ffi.cpp': <String>{
        'windows',
        'macos',
        'server',
      },
      'packages/fushi_torrent/lib/src/embedded_torrent_engine.dart': <String>{
        'windows',
        'macos',
        'server',
      },
      'native/fushi_anki_sync/src/main.rs': <String>{
        'windows',
        'macos',
        'server',
      },
      // 无头服务端的 Dart 依赖闭包（从 fushi_server 的 pubspec 传递依赖派生，手抄清单曾漏过
      // fushi_ffi_view / fushi_music）。
      'packages/fushi_server/lib/src/cli.dart': <String>{'server'},
      'packages/fushi_ffi_view/lib/fushi_ffi_view.dart': <String>{'server'},
      'packages/fushi_failures/lib/fushi_failures.dart': <String>{'server'},
      '.github/scripts/server_path_filter.py': <String>{'server'},
      'packages/fushi_engine/lib/sync/fushi_sync_server.dart': <String>{
        'server',
      },
      'packages/fushi_core/lib/src/database/tables.dart': <String>{'server'},
      // vendored 插件：按平台子目录 / 平台名包 / pubspec。
      'third_party/media_kit_video/macos/media_kit_video.podspec': <String>{
        'macos',
      },
      'third_party/media_kit_libs_windows_video/windows/CMakeLists.txt':
          <String>{'windows'},
      'third_party/ffmpeg_kit_next_flutter/ios/ffmpeg_kit_next_flutter.podspec':
          <String>{'ios'},
      'third_party/media_kit_video/pubspec.yaml': apps,
      'third_party/media_kit_video/lib/media_kit_video.dart': <String>{},
      'third_party/media_kit_libs_android_video/android/build.gradle':
          <String>{},
      'third_party/m_extension_server/overlay/Server.kt': <String>{
        'windows',
        'macos',
      },
      'tool/mihon/build_desktop_runtime.sh': <String>{'windows', 'macos'},
      'tools/build_magpie_slim.ps1': <String>{'windows'},
      // appSmoke 装置。
      'fushi/tool/test_flow/pre_push_selection.dart': <String>{},
      'fushi/tool/test_flow/ci_workflows.dart': <String>{},
      'fushi/tool/test_flow/test_file_shards.dart': <String>{},
      'fushi/test_driver/integration_test.dart': <String>{'windows', 'macos'},
      // 冒烟闭包已不经过它（焦点驱动只读公共外壳），不再开桌面 job。
      'fushi/test/helpers/glass_unwrap.dart': <String>{},
      'fushi/integration_test/app_smoke_test.dart': <String>{
        'windows',
        'macos',
      },
      'fushi/tool/test_flow/comprehensive_test_matrix.dart': <String>{
        'windows',
        'macos',
      },
      // 基建：全开。
      'pubspec.lock': all,
      'pubspec.yaml': all,
      'ci/apply-patches.sh': all,
      // 打过补丁的第三方包在 pub get 之前由它链到按内容寻址的副本（ci/apply-patches.sh 调它）。
      'fushi/tool/patched_pub.dart': all,
      'ci/patches/hosted.sha256': all,
      '.github/workflows/build-multiplatform.yml': all,
      'rust-toolchain.toml': all,
      'fushi/.fvmrc': all,
      '.github/actions/setup-fushi-rust/pins.sh': all,
      '.github/actions/setup-fushi-flutter/action.yml': all,
      '.github/actions/setup-fushi-native/action.yml': <String>{
        'windows',
        'macos',
      },
      '.github/scripts/run_windows_only_tests.sh': <String>{'windows'},
      '.github/scripts/windows_only_tests.sh': <String>{'windows'},
      for (final String platform in apps)
        '.github/workflows/_build-$platform.yml': <String>{platform},
      for (final String platform in <String>['macos', 'windows'])
        for (final String action in <String>['libtorrent', 'mihon'])
          '.github/actions/build-$action-$platform/action.yml': <String>{
            platform,
          },
      '.github/actions/build-galgame-helper/action.yml': <String>{'windows'},
      '.github/actions/native-store-names/names.sh': all,
      '.github/actions/jammy-gcc14/action.yml': <String>{'server'},
      '.github/actions/native-artifact-store/action.yml': all,
      '.github/actions/provide-baked-secrets/action.yml': apps,
      '.github/scripts/verify_torrent_abi.sh': <String>{'macos', 'server'},
      '.github/scripts/check_glibc_baseline.sh': <String>{'server'},
      '.github/scripts/server_smoke_status.sh': <String>{'server'},
      // 原生库登记表与它的读取实现：每个平台 job 的随包清单 / 缺库语义 / 持久库件名都从它派生。
      'native/crates.json': all,
      'tool/native_crates.py': all,
      'tool/native_atomic.ps1': <String>{'windows'},
      '.github/actions/host-test-libs/verify_abi.py': <String>{
        'windows',
        'macos',
      },
      '.cargo/config.toml': <String>{'windows', 'macos'},
      // Windows runner 的 CMake 读登记表的实现（Linux app 不在 CI 构建）。
      'native/fushi_native_libs.cmake': <String>{'windows'},
      // strings.g.dart 不入库：三个 app job 编译前跑 gen-i18n action → fushi/tool/gen_i18n.dart，
      // 改生成器 / action 要在三个平台上真跑一次（Windows runner 的 bash / dart 路径不同）。
      // linux-server 不编 app（fushi_server 闭包不依赖 package:fushi），不跑生成。
      '.github/actions/gen-i18n/action.yml': apps,
      'fushi/tool/gen_i18n.dart': apps,
      'fushi/tool/i18n_source.dart': apps,
      // i18n 源文件 / slang 配置只改 Dart 生成物，同「只改 Dart」：main.yml 的 analyze + 全量测试兜底。
      'fushi/i18n_src/video/en.json': <String>{},
      'fushi/slang.yaml': <String>{},
    };
    final List<String> wrong = <String>[
      for (final MapEntry<String, Set<String>> c in cases.entries)
        if (!_sameSet(routed(c.key), c.value))
          '${c.key}: 期望 ${c.value.toList()..sort()}，'
              '实际 ${routed(c.key).toList()..sort()}',
    ];
    expect(wrong, isEmpty, reason: wrong.join('\n'));
  });

  test('desktop reuse is per crate and needs a verified develop producer', () {
    const action = './.github/actions/setup-fushi-native';
    final List<YamlMap> direct = actionDirectSteps(action, null);
    final YamlMap plan = direct.singleWhere((YamlMap s) => s['id'] == 'plan');
    // 合并请求可以用 develop 编好的；发布只收核实过生产方的那份，手动发版也收
    // （键就是源码，和 push 现编的是同一份输入）。
    expect(
      plan['env']['MAY_REUSE'],
      r"${{ inputs.mode == 'pr' || inputs.desktop-push == 'true' }}",
    );
    expect(plan['env']['PACKAGED_HIT'], r'${{ inputs.packaged-hit }}');
    expect(
      plan['run'],
      contains(
        r'if [ "$PACKAGED_HIT" = true ] && [ "$MAY_REUSE" = true ]; then',
      ),
    );
    expect(
      plan['run'],
      contains(r'tool/native_release_store.py restore "$PLATFORM" "$store"'),
    );
    final YamlMap build = direct.namedStep(
      'Build and verify the packaged libraries',
    );
    final String body = build['run'] as String;
    expect(build['env']['REUSED'], r'${{ steps.plan.outputs.reused }}');
    expect(body, contains(r'if [[ "$REUSED" == *" $crate "* ]]; then'));
    expect(body, contains(r'host-test-checks "$PLATFORM"'));
    expect(body, contains(r'bash "$verify" "$plain" absent'));
    // 入库排在全部校验之后，且只收发布编译参数编出的库。
    final int verified = body.indexOf(r'verify_abi.py "$PLATFORM" --packaged');
    final int staged = body.indexOf(
      r'tool/native_release_store.py stage "$PLATFORM" "$STORE"',
    );
    expect(verified, greaterThan(0));
    expect(staged, greaterThan(verified));
    expect(
      body,
      contains(
        r'if [ "$failed" = 0 ] && [ "$compiled" = true ] && [ "$BUILD_MODE" = release ]; then',
      ),
    );
    expect(script, contains(r'list --host-build "$platform"'));
    expect(script, contains(r'paths="$(crate_paths "$crate")"'));
    for (final platform in ['windows', 'macos']) {
      final paths = inputsFor(platform)['packaged']!;
      expect(
        paths,
        containsAll([
          'native/crates.json',
          'tool/native_crates.py',
          'rust-toolchain.toml',
          '.cargo',
          '.github/actions/setup-fushi-native',
        ]),
      );
      expect(paths, isNot(contains('native/fushi_p2p')));
      for (final crate in nativeCrates(_repo, [
        'list',
        '--host-build',
        platform,
      ])) {
        if (crate != 'fushi_p2p') {
          expect(paths, containsAll(nativeCrates(_repo, ['paths', crate])));
        }
      }
      for (final flow in [file, 'release-desktop.yml']) {
        final steps = workflowDirectSteps(flow, platform);
        final use = steps.singleWhere((s) => s['uses'] == action);
        final store = steps.singleWhere((s) => s['id'] == 'packaged_store');
        expect(
          store['with']['require-desktop-push'],
          r"${{ inputs.mode == 'release' }}",
        );
        expect(
          use['with']['desktop-push'],
          r'${{ steps.packaged_store.outputs.desktop-push }}',
        );
        expect(steps.indexOf(store), lessThan(steps.indexOf(use)));
        expect(
          use['with']['packaged-hit'],
          r'${{ steps.packaged_store.outputs.hit }}',
        );
        expect(
          store['with']['name'],
          r'${{ steps.native_store.outputs.packaged }}',
        );
        final saves = steps.where(
          (s) =>
              s['with']?['mode'] == 'save' &&
              s['with']?['name'] == store['with']['name'],
        );
        if (flow == file) {
          expect(saves, isEmpty);
        } else {
          // 调试版暂停时没有 push 会走到这里：手动发版也得存，否则每个测试版都从头编。
          expect(
            ci.ciConditionConjuncts(saves.single['if'] as String),
            contains(
              "(github.ref == 'refs/heads/develop' || startsWith(github.ref, 'refs/tags/ship-'))",
            ),
          );
          expect(
            saves.single['if'],
            isNot(contains("github.event_name == 'push'")),
          );
          expect(
            saves.single['if'],
            contains("steps.native_build.outputs.packaged-new == 'true'"),
          );
          expect(saves.single['with']['path'], store['with']['path']);
        }
      }
    }
  });

  test('the packaged entry keeps its name when one crate changes', () {
    // 名字里带源码键时，改一个 crate 就整组重编；源码键只在件里的 KEYS.json 逐个比。
    for (final String platform in <String>['windows', 'macos']) {
      final List<String> shared = nativeStoreNameInputs(script);
      expect(shared, isNotEmpty);
      for (final String crate in nativeCrates(_repo, <String>[
        'list',
        '--host-build',
        platform,
      ])) {
        expect(shared, isNot(contains('native/$crate')), reason: crate);
      }
    }
  });

  test(
    'desktop release restore rejects a wrong origin or incomplete manifest',
    () {
      const store = './.github/actions/native-artifact-store';
      final restore = actionDirectSteps(
        store,
        null,
      ).singleWhere((s) => s['id'] == 'restore');
      final body = restore['run'] as String;
      for (final predicate in [
        r'"$REPO/.github/workflows/release-desktop.yml"',
        '.repository.full_name + "/" + .path',
        '.head_repository.id == .repository.id',
      ]) {
        expect(body, contains(predicate));
      }
      final tmp = Directory.systemTemp.createTempSync('fushi-desktop-check-');
      addTearDown(() => tmp.deleteSync(recursive: true));
      File('${tmp.path}/restore.sh').writeAsStringSync(
        r'''
# Only the metadata transport and archive unpack are fixtures.
gh() {
  case "$*" in
    *actions/runs/66*) printf 'workflow_dispatch\tship-9\tc9\t%s\n' "$PRODUCER" ;;
    *actions/runs/77*) [ -n "$PRODUCER" ] && printf '%s\t%s\tc1\t%s\n' "$EVENT" "$BRANCH" "$PRODUCER" ;;
    *compare/develop...c1*) echo "$ANCESTRY" ;;
    *compare/develop...c9*) echo diverged ;;
    *artifacts/11/zip*) echo zip ;;
    # The newest entry is of a commit develop never had: passed over, not trusted, no dead end.
    *actions/artifacts*) printf '10\t123\t123\tship-9\t66\n11\t123\t%s\t%s\t77\n' "$OWNER" "$BRANCH" ;;
    *) exit 1 ;;
  esac
}
unzip() {
  local dir="$4"
  mkdir -p "$dir/payload"
  echo original > "$dir/payload/lib"
  if command -v sha256sum >/dev/null 2>&1; then
    (cd "$dir/payload" && sha256sum ./lib) > "$dir/SHA256SUMS"
  else
    (cd "$dir/payload" && shasum -a 256 ./lib) > "$dir/SHA256SUMS"
  fi
  case "$PAYLOAD" in
    corrupt) echo changed > "$dir/payload/lib" ;;
    extra) echo unlisted > "$dir/payload/more" ;;
  esac
  return 0
}
''' +
            body,
      );
      for (final scenario in [
        'hit',
        'foreign',
        'branch',
        'other-workflow',
        'untrusted-run',
        'pull-request',
        'manual',
        'tag',
        'made-by-hand',
        'made-on-ship-tag',
        'ship-tag-off-develop',
        'made-by-a-release',
        'corrupt',
        'extra',
      ]) {
        final hit = <String>{
          'hit',
          'manual',
          'tag',
          'made-by-hand',
          'made-on-ship-tag',
        }.contains(scenario);
        final result = Process.runSync(
          resolveBash(),
          ['restore.sh'],
          workingDirectory: tmp.path,
          environment: {
            'RUNNER_TEMP': '.',
            'STORE_NAME': 'libs',
            'STORE_PATH': 'dest-$scenario',
            'GITHUB_OUTPUT': 'output-$scenario',
            'REPO': 'fixture/repo',
            'REPO_ID': '123',
            'PR_HEAD_REF': '',
            'PR_HEAD_REPO_ID': '',
            'REQUIRE_DESKTOP_PUSH': 'true',
            'GITHUB_EVENT_NAME': scenario == 'manual'
                ? 'workflow_dispatch'
                : scenario == 'pull-request'
                ? 'pull_request'
                : 'push',
            'GITHUB_REF': scenario == 'tag'
                ? 'refs/tags/v1'
                : 'refs/heads/develop',
            'OWNER': scenario == 'foreign' ? '456' : '123',
            'BRANCH': scenario == 'branch'
                ? 'main'
                : scenario.contains('ship-tag')
                ? 'ship-1'
                : 'develop',
            'EVENT': scenario == 'made-by-a-release'
                ? 'release'
                : scenario.contains('ship-tag') || scenario == 'made-by-hand'
                ? 'workflow_dispatch'
                : 'push',
            'ANCESTRY': scenario == 'ship-tag-off-develop' ? 'ahead' : 'behind',
            'PRODUCER': scenario == 'other-workflow'
                ? 'fixture/repo/.github/workflows/main.yml'
                : scenario == 'untrusted-run'
                ? ''
                : 'fixture/repo/.github/workflows/release-desktop.yml',
            'PAYLOAD': scenario,
          },
        );
        expect(result.exitCode, 0, reason: '$scenario: ${result.stderr}');
        final out = File('${tmp.path}/output-$scenario').readAsLinesSync();
        expect(
          out,
          hit ? ['desktop-push=true', 'hit=true'] : ['hit=false'],
          reason: scenario,
        );
        expect(
          File('${tmp.path}/dest-$scenario/lib').existsSync(),
          hit,
          reason: scenario,
        );
      }
    },
  );

  test('fast linking is scoped to disposable desktop libraries only', () {
    const String action = './.github/actions/setup-fushi-native';
    final List<YamlMap> steps = actionDirectSteps(action, null);
    final YamlMap cache = steps.singleWhere(
      (YamlMap s) => s['uses'].toString().startsWith('Swatinem/rust-cache@'),
    );
    expect(
      cache['with']['save-if'],
      r"${{ github.event_name != 'pull_request' }}",
    );
    expect(
      cache['with']['key'],
      contains(r"${{ inputs.mode == 'pr' && 'smoke-cgu32' || 'release' }}"),
    );
    final YamlMap build = steps.namedStep(
      'Build and verify the packaged libraries',
    );
    expect(build['env']['BUILD_MODE'], r'${{ inputs.mode }}');
    final String script = build['run'] as String;
    expect(
      script,
      contains(
        r'''overrides=()
            if [ "$BUILD_MODE" = pr ] && [ "$crate" != fushi_p2p ]; then
              overrides=(CARGO_PROFILE_RELEASE_LTO=off CARGO_PROFILE_RELEASE_CODEGEN_UNITS=32)
            fi'''
            .replaceAll('            ', '    '),
      ),
    );
    expect(
      script,
      contains(r'env $settings ${overrides[@]+"${overrides[@]}"} "${cmd[@]}"'),
    );
    for (final String platform in ['windows', 'macos']) {
      final YamlMap use = workflowDirectSteps(
        file,
        platform,
      ).singleWhere((YamlMap s) => s['uses'] == action);
      expect(use['with']['mode'], r'${{ inputs.mode }}');
      expect(workflowYaml(file)['jobs'][platform]['with']['mode'], 'pr');
      final List<String> crates = nativeCrates(_repo, [
        'list',
        '--host-build',
        platform,
      ]);
      expect(crates, contains('fushi_p2p'));
      expect(crates.length, greaterThanOrEqualTo(7));
    }
  });

  test('每个平台 job 调用到的仓库路径都被它的路由覆盖', () {
    final List<String> offenders = <String>[];
    int checked = 0;
    for (final MapEntry<String, String> g in gatedJobs.entries) {
      final RegExp? route = routes[g.key];
      final String body = jobs[g.value]!.references;
      for (final String ref in _referencedRepoPaths(body)) {
        checked++;
        final String probe = _looksLikeFile(ref) ? ref : '$ref/x';
        if (route == null || !route.hasMatch(probe)) {
          offenders.add('${g.value}：$ref（路由 ${g.key} 不覆盖）');
        }
      }
    }
    expect(
      checked,
      greaterThanOrEqualTo(40),
      reason: '只对账了 $checked 个路径引用；提取正则失效了？',
    );
    expect(
      offenders,
      isEmpty,
      reason:
          '这些路径被 job 读到，但改它们的 PR 不会开这个 job——把它们加进 '
          'changes job 里对应的正则：\n${offenders.join('\n')}',
    );
  });

  test('每个平台 job 间接读到的原生库登记表都被它的路由覆盖', () {
    // 上一条只看得见 job 正文里写出来的路径。登记表是间接读的：`flutter build` 的 CMake / Xcode
    // 构建阶段、names.sh（持久库件名）、bootstrap 类脚本都经 tool/native_crates.py 读
    // native/crates.json——只改登记表（某个库 always → optional、换产物名）的 PR 会改变随包行为，
    // 却在 job 正文里找不到一个字。所以按「读登记表的文件」的传递闭包判定每个 job 读不读它。
    final Set<String> readers = nativeRegistryReaders(_repo);
    final List<String> offenders = <String>[];
    int reading = 0;
    for (final MapEntry<String, String> g in gatedJobs.entries) {
      final String body = jobs[g.value]!.references;
      if (!readsNativeRegistry(body, readers)) continue;
      reading++;
      final Set<String> builds = nativeAppBuildPlatforms(body);
      for (final String input in <String>[
        ...nativeRegistryFiles,
        if (builds.contains('windows') || builds.contains('linux'))
          nativeRegistryCmakeModule,
      ]) {
        if (!(routes[g.key]?.hasMatch(input) ?? false)) {
          offenders.add('${g.value}：$input（路由 ${g.key} 不覆盖）');
        }
      }
    }
    expect(
      reading,
      gatedJobs.length,
      reason: '四个平台 job 都经 native-store-names 读登记表；闭包判定失效了？',
    );
    expect(
      offenders,
      isEmpty,
      reason: '这些 job 读原生库登记表，但只改登记表的 PR 不会开它们：\n${offenders.join('\n')}',
    );
  });

  test('每个平台 job restore 的持久库件，其输入目录（names.sh）都被它的路由覆盖', () {
    expect(arrays.keys, containsAll(<String>['TORRENT', 'P2P', 'ANKI_SYNC']));
    final List<String> offenders = <String>[];
    int checked = 0;
    for (final MapEntry<String, String> g in gatedJobs.entries) {
      final String body = jobs[g.value]!.references;
      final YamlMap resolver = jobs[g.value]!.uses('native-store-names').single;
      expect(resolver['id'], 'native_store');
      final String platform = resolver['with']['platform'] as String;
      final Map<String, List<String>> byKey = inputsFor(platform);
      final Set<String> keys = <String>{
        for (final String ref
            in body.split('steps.native_store.outputs.').skip(1))
          ref.split(RegExp(r'[^a-z0-9_]')).first,
      }..remove('p2p_rust');
      expect(keys, isNotEmpty, reason: '${g.value} 未引用任何持久库件');
      for (final String key in keys) {
        expect(byKey, contains(key), reason: 'names.sh $platform 分支里没有 $key');
        for (final String dir in byKey[key]!) {
          checked++;
          if (!(routes[g.key]?.hasMatch('$dir/x') ?? false)) {
            offenders.add('${g.value}：$key 的输入 $dir（路由 ${g.key} 不覆盖）');
          }
        }
      }
    }
    expect(checked, greaterThanOrEqualTo(8));
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });

  test('每个平台 job 编 / 核对的原生 crate，其派生输入都被它的路由覆盖', () {
    // 上面两条只看得见 job 正文里写出来的路径与 names.sh 的数组。crate 的输入还有派生的一层：
    // Cargo path 依赖（compute / rwkv / music / corpus 都依赖 native/fushi_ffi_core）、#[path] 外部
    // 源码、verify_abi.sh 的判定输入（它交 tool/native_crates.py abi-verify 核对：登记表本身，加
    // `abi-inputs <crate>` 列出的绑定包 lib/、fushi_ffi_view 的 native_call.dart 等）。这些在 job 正文里一个字都没有，只改它们的 PR 却会改变该 job 编出的产物
    // 或 ABI 核对结果。所以：job 正文提到 `native/<crate>/`（编 / 测 / 核对 / restore 它）的每个登记
    // crate，都取 nativeCrateInputs（native-<crate>-gate 守卫用的同一个实现），要求路由全部覆盖。
    final Set<String> registered = nativeCrates(_repo, <String>[
      'list',
    ]).toSet();
    final List<String> offenders = <String>[];
    int crates = 0;
    int verified = 0;
    int checked = 0;
    for (final MapEntry<String, String> g in gatedJobs.entries) {
      // 判据与 native-<crate>-gate 守卫共用（nativeCratesUsedBy）。
      final NativeWorkflowJob job = jobs[g.value]!;
      final Map<String, bool> used = nativeCratesUsedBy(
        job.references,
        registered,
      );
      for (final String crate in job.registryBuilds(_repo)) {
        // macOS 在打包前按登记表核对导出符号，打包后逐件核对实际入包的 dylib。
        used[crate] = g.value == 'macos' || (used[crate] ?? false);
      }
      for (final MapEntry<String, bool> u in used.entries) {
        final String crate = u.key;
        final bool verifyAbi = u.value;
        crates++;
        if (verifyAbi) verified++;
        for (final String input in nativeCrateInputs(
          _repo,
          crate,
          verifyAbi: verifyAbi,
        )) {
          checked++;
          if (!(routes[g.key]?.hasMatch(pathFilterProbe(_repo, input)) ??
              false)) {
            offenders.add('${g.value}：$crate 的输入 $input（路由 ${g.key} 不覆盖）');
          }
        }
      }
    }
    expect(
      crates,
      greaterThanOrEqualTo(30),
      reason: '只认出 $crates 个 job×crate；提取失效了？',
    );
    expect(
      verified,
      greaterThanOrEqualTo(7),
      reason: '只认出 $verified 处 verify_abi.sh 调用；提取失效了？',
    );
    expect(checked, greaterThan(crates));
    expect(
      offenders,
      isEmpty,
      reason:
          '这些输入改了会改变 job 编出的产物 / ABI 核对结果，但改它们的 PR 不会开这个 job——'
          '把它们加进 changes job 里对应的正则：\n${offenders.join('\n')}',
    );
  });

  test('workflow 级 paths 不会在 changes job 之前就把路由的输入挡掉', () {
    final YamlList paths = on['push']['paths'] as YamlList;
    final List<String> filter = paths.cast<String>();
    expect(filter, isNotEmpty);
    expect(
      on['pull_request']['paths'],
      same(paths),
      reason: 'pull_request 必须复用同一份 paths 锚点',
    );
    final List<String> blocked = <String>[
      for (final String p in <String>[
        'packages/fushi_server/lib/src/cli.dart',
        'packages/fushi_engine/lib/sync/fushi_sync_server.dart',
        'native/fushi_p2p/src/lib.rs',
        'native/galgame_hook/src/hook.cpp',
        'fushi/windows/runner/flutter_window.cpp',
        'fushi/apple/FushiSystemOcr.swift',
        'third_party/m_extension_server/overlay/Server.kt',
        'tool/mihon/build_desktop_runtime.sh',
        'tools/build_magpie_slim.ps1',
        'ci/apply-patches.sh',
        'pubspec.lock',
        '.github/actions/native-store-names/names.sh',
        '.github/scripts/verify_torrent_abi.sh',
        '.github/scripts/check_glibc_baseline.sh',
        '.github/scripts/server_path_filter.py',
        '.github/workflows/build-multiplatform.yml',
        '.github/scripts/server_path_filter.py',
        'rust-toolchain.toml',
        'fushi/.fvmrc',
        for (final String id in gatedJobs.values)
          for (final String ref in _referencedRepoPaths(jobs[id]!.references))
            if (ref.startsWith('.github/'))
              _looksLikeFile(ref) ? ref : '$ref/action.yml',
        ...nativeRegistryFiles,
        nativeRegistryCmakeModule,
        // 现场推出来的原生输入（新 crate / path 依赖不用回来改这份清单）。
        for (final (String, String) d in derivedRoutes.values) ...<String>[
          for (final String input in <String>[
            ...nativeCrates(_repo, <String>['route-paths', d.$1]),
            ...allInputs(d.$2),
          ])
            File(path.join(_repo, input)).existsSync() ? input : '$input/x.rs',
        ],
      ])
        if (routed(p).isNotEmpty && !githubPathFilterMatches(filter, p)) p,
    ];
    expect(
      blocked,
      isEmpty,
      reason:
          '这些路径会开某个平台 job，但 workflow 级 paths 过滤把整条 workflow 挡掉了'
          '（GitHub 对此零诊断）：\n${blocked.join('\n')}',
    );
  });

  test('Linux app 构建不回来；服务端随包原生库冒烟留在 linux-server', () {
    // 任何 workflow 都不再编 Linux app（所有者 2026-09-30：很长时间内不做 Linux app）。
    final List<String> linuxAppBuilds = <String>[];
    for (final File f in Directory(
      '../.github/workflows',
    ).listSync().whereType<File>()) {
      if (!f.path.endsWith('.yml') && !f.path.endsWith('.yaml')) continue;
      final List<String> lines = f.readAsLinesSync();
      for (int i = 0; i < lines.length; i++) {
        if (lines[i].trimLeft().startsWith('#')) continue;
        if (lines[i].contains('flutter build linux')) {
          linuxAppBuilds.add('${f.uri.pathSegments.last}:${i + 1}');
        }
      }
    }
    expect(linuxAppBuilds, isEmpty, reason: linuxAppBuilds.join('\n'));
    expect(jobs.containsKey('linux'), isFalse);

    final NativeWorkflowJob linux = jobs['linux-server']!;
    final String server = linux.runs;
    expect(
      linux.steps.map((YamlMap step) => step['working-directory']),
      contains('packages/fushi_torrent'),
    );
    for (final String key in <String>['FUSHI_TORRENT_LIB', 'FUSHI_P2P_LIB']) {
      expect(
        linux.steps.any((YamlMap step) => step['env']?[key] != null),
        isTrue,
        reason: key,
      );
    }
    expect(
      linux.steps.any(
        (YamlMap step) =>
            (step['uses'] as String? ?? '').startsWith(
              'actions/upload-artifact@',
            ) &&
            step['with']?['name'] == 'fushi_server-linux-x64',
      ),
      isTrue,
    );
    for (final String needle in <String>[
      'native/fushi_torrent/build_linux_so.sh',
      '.github/scripts/verify_torrent_abi.sh',
      'native/fushi_p2p/verify_abi.sh',
      'native/fushi_anki_sync/build.sh --debug --install-dir build/fushi_server_linux/bundle/bin',
      'dart build cli --target packages/fushi_server/bin/fushi_server.dart',
      '.github/scripts/fetch_onnxruntime_nuget.py "\$ORT_VERSION" linux-x64',
      'bash native/fushidicts/build_linux_so.sh',
      'build/fushi_server_linux/bundle/lib/libfushidicts_ffi.so',
      'lib.fushidicts_create.restype',
      'cp -a fushi/assets/transforms',
      'fushi_server dict add',
      // #4998：冒烟判据按 JSON 结构判（jq -e），不按 CLI 的紧凑排版 grep。
      "jq -e '.lookup.dictionary == true'",
      'fushi_server serve --config',
      'source .github/scripts/server_smoke_status.sh',
      "jq -e '.downloads.backend == \"embedded\"'",
    ]) {
      expect(server, contains(needle), reason: 'linux-server 丢了：$needle');
    }
    for (final String appOnly in <String>[
      'libgtk-3-dev',
      'provide-baked-secrets',
      'fushi/build/linux',
    ]) {
      expect(
        linux.references,
        isNot(contains(appOnly)),
        reason: 'linux-server 只做服务端，不该再有 Linux app 的 $appOnly',
      );
    }

    // server-gate.yml 仍是服务端的轻量门（analyze / 包测试 / 裸 build + --help），
    // 与 linux-server 互补：两者缺一，只改服务端的 PR 就少一层。
    final String gate = File(
      '../.github/workflows/server-gate.yml',
    ).readAsStringSync();
    expect(gate, contains('dart analyze'));
    expect(gate, contains('fushi_server --help'));
  });

  test('服务端冒烟：任何阶段失败都保留退出码，并输出进程状态与日志（BUG-6398）', () {
    final ProcessResult result = Process.runSync(resolveBash(), <String>[
      '../.github/scripts/server_smoke_status_test.sh',
    ]);
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    expect(result.stdout, contains('prints the server log once'));
  });

  test('起服务端的冒烟步骤：失败诊断只在退出处理一处，请求都有时限（BUG-6398）', () {
    // 诊断写在各判据分支里时，`x="$(curl …)"` 这类直接退出的语句会绕过它。
    // 从全部 CI YAML 枚举，新增的冒烟步骤没接上共用处理就红。
    final RegExp serve = RegExp(r"\bserve\b[', ]+--config");
    int linux = 0;
    int windows = 0;
    for (final String file in ciYamlFiles()) {
      final YamlMap document =
          loadYaml(ciYamlFile(file).readAsStringSync()) as YamlMap;
      final Iterable<YamlMap> steps = <Object?>[
        document['runs']?['steps'],
        for (final Object? job
            in (document['jobs'] as YamlMap?)?.values ?? const <Object?>[])
          (job! as YamlMap)['steps'],
      ].whereType<YamlList>().expand((YamlList list) => list.cast<YamlMap>());
      for (final YamlMap step in steps) {
        final String run = step['run'] as String? ?? '';
        if (!serve.hasMatch(run)) continue;
        final String where = '$file「${step['name']}」';
        final List<String> lines = run.split('\n');
        if (step['shell'] == 'pwsh') {
          windows++;
          final Iterable<String> diagnostics = lines
              .skipWhile((String line) => line != '} catch {')
              .skip(1)
              .takeWhile((String line) => !line.startsWith('}'));
          expect(diagnostics, isNotEmpty, reason: '$where：没有共用的 catch');
          for (final String needle in <String>[
            r'$proc.HasExited',
            r'$cfg/serve.log',
            r'$cfg/serve.err',
          ]) {
            expect(diagnostics.join('\n'), contains(needle), reason: where);
          }
          expect(diagnostics.last, '  throw', reason: where);
          expect(
            lines
                .takeWhile((String line) => line != '} catch {')
                .where((String line) => line.contains('Get-Content')),
            isEmpty,
            reason: '$where：日志只由 catch 输出',
          );
          expect(
            lines.where(
              (String line) =>
                  RegExp(r'Invoke-(WebRequest|RestMethod)').hasMatch(line) &&
                  !line.contains('-TimeoutSec '),
            ),
            isEmpty,
            reason: '$where：请求没有时限',
          );
          continue;
        }
        linux++;
        expect(
          run,
          contains('source .github/scripts/server_smoke_status.sh'),
          reason: where,
        );
        expect(
          run,
          contains(r'server_smoke_watch "$pid" "$cfg/serve.log"'),
          reason: where,
        );
        expect(
          lines.where(
            (String line) =>
                RegExp(r'\bcurl\b|^\s*trap\b').hasMatch(line) ||
                line.contains('serve.log') && line.contains('exit 1'),
          ),
          isEmpty,
          reason: '$where：请求走 server_smoke_get，日志由退出处理输出',
        );
      }
    }
    expect(linux, isNonZero);
    expect(windows, isNonZero);
  });

  test('macOS 包带内置 torrent 引擎 dylib（BUG-2865）', () {
    // macOS 曾经从没编过 libfushi_torrent_ffi.dylib：app 把 macOS 算作支持内置引擎的
    // 平台，加载失败后内置引擎恒不可用。PR 门与发布构建都得编、出包后都得核对。
    for (final NativeWorkflowJob mac in <NativeWorkflowJob>[
      jobs['macos']!,
      NativeWorkflowJob('release-desktop.yml', 'macos'),
    ]) {
      for (final String needle in <String>[
        'native/fushi_torrent/build_macos_dylib.sh',
        '.github/scripts/verify_torrent_abi.sh',
        'Contents/Frameworks/libfushi_torrent_ffi.dylib',
      ]) {
        expect(mac.runs, contains(needle), reason: '${mac.file} 丢了：$needle');
      }
      expect(
        mac.uses('build-libtorrent-macos').single['with']['store-name'],
        r'${{ steps.native_store.outputs.torrent }}',
      );
    }
    final YamlMap ffi = jobs['macos']!.steps.singleWhere(
      (YamlMap step) => step['working-directory'] == 'packages/fushi_torrent',
    );
    expect(
      ffi['env']['FUSHI_TORRENT_LIB'],
      endsWith('/fushi.app/Contents/Frameworks/libfushi_torrent_ffi.dylib'),
    );
    expect(
      ffi['run'],
      contains('dart test'),
      reason: 'PR 门要拿包里那份 dylib 跑 fushi_torrent 的真 FFI 测试',
    );
    final String pbxproj = File(
      'macos/Runner.xcodeproj/project.pbxproj',
    ).readAsStringSync();
    expect(pbxproj, contains('bundle_native_libs.sh'));
    expect(File('macos/bundle_native_libs.sh').existsSync(), isTrue);
  });
}

bool _sameSet(Set<String> a, Set<String> b) =>
    a.length == b.length && a.containsAll(b);

/// changes job 脚本里的 `name='^...'` 正则定义。单引号里拼进的 shell 变量
/// （`'…|'"$server_deps"'|…'`）按 [splices] 换成它的值。
Map<String, String> _regexDefinitions(
  String job, {
  Map<String, String> splices = const <String, String>{},
}) {
  final Map<String, String> out = <String, String>{};
  for (final String line in job.split('\n').map((String line) => line.trim())) {
    if (!RegExp(r"""^[a-z_]+='\^(?:[^']|'"\$\w+"')*'$""").hasMatch(line)) {
      continue;
    }
    final List<String> definition = line.split("='");
    final String pattern = definition.last;
    out[definition.first] = pattern
        .substring(0, pattern.length - 1)
        .replaceAllMapped(
          RegExp(r"""'"\$\w+"'"""),
          (Match variable) =>
              splices[variable[0]!.replaceAll(RegExp(r'[^\w]'), '')] ?? '(?!)',
        );
  }
  return out;
}

/// 跑 `.github/scripts/server_path_filter.py`（CI 的 changes job 跑的同一个脚本）拿服务端
/// 依赖段。Python 3.8+ 是这套构建脚本的硬依赖（tool/native_crates.py 同），缺了就红。
String _derivedServerDeps() {
  for (final String candidate in <String>['python3', 'python']) {
    try {
      final ProcessResult r = Process.runSync(candidate, <String>[
        '.github/scripts/server_path_filter.py',
        '.',
      ], workingDirectory: '..');
      if (r.exitCode == 0) return (r.stdout as String).trim();
    } on ProcessException {
      continue;
    }
  }
  return '';
}

/// changes job 脚本里的 `route <output> <var>...` 行。
Map<String, List<String>> _routeDefinitions(String job) {
  final Map<String, List<String>> routes = <String, List<String>>{};
  for (final String line in job.split('\n')) {
    final List<String> words = line.trim().split(RegExp(r'\s+'));
    if (words.first == 'route' && words.length >= 3) {
      routes[words[1]] = words.sublist(2);
    }
  }
  return routes;
}

/// bash `case` 里某个分支（`label)` 到它的 `;;`）的文本。
String _caseArm(String job, String label) {
  final List<String> lines = job.split('\n');
  final int at = lines.indexWhere((String l) => l.trim() == '$label)');
  if (at == -1) return '';
  final int end = lines.indexWhere((String l) => l.trim() == ';;', at);
  return lines.sublist(at, end == -1 ? lines.length : end).join('\n');
}

/// `names.sh --inputs <platform>` 打印的路径：该平台分支里每个 `tree_hash "<身份>" <参数>...`
/// 的参数，`"${X[@]}"` 展开成数组 X（[arrays]），其余照字面。
Map<String, List<String>> _namesInputsByKey(
  String script,
  String platform,
  Map<String, List<String>> arrays,
) {
  final String branch = _caseBranch(script, platform) ?? '';
  final Map<String, List<String>> inputs = <String, List<String>>{};
  for (final String line
      in branch.split('\n').map((String line) => line.trim())) {
    if (!line.startsWith('"') || !line.contains(r'$(tree_hash ')) continue;
    final String key = line.split('=').first.substring(1);
    final List<String> args = line.split(RegExp(r'\$\(tree_hash "[^"]*" '));
    if (args.length != 2) throw StateError('无法解析 $platform 的 $key：$line');
    final List<String> paths = <String>[];
    for (final String token
        in args.last.split(')').first.trim().split(RegExp(r'\s+'))) {
      if (!RegExp(r'^"\$\{[A-Z0-9_]+\[@\]\}"$').hasMatch(token)) {
        paths.add(token);
        continue;
      }
      final String array = token.substring(3, token.length - 5);
      final List<String>? items = arrays[array];
      if (items == null) {
        throw StateError('names.sh $platform 分支用到未定义的数组 $array');
      }
      paths.addAll(items);
    }
    inputs[key] = paths;
  }
  if (inputs.isEmpty) throw StateError('names.sh $platform 分支没有 tree_hash 调用');
  return inputs;
}

/// 不带 `--inputs` 时进入 packaged 名字的路径：脚本把 PACKAGED 收成共享输入的那一行，加上
/// PACKAGED_INPUTS。那一行没了就是又把源码哈希进名字。
List<String> nativeStoreNameInputs(String script) {
  final RegExpMatch? narrowed = RegExp(
    r'^  \[ "\$inputs_only" = true \] \|\| PACKAGED=\(([^)]*)\)$',
    multiLine: true,
  ).firstMatch(script);
  final RegExpMatch? common = RegExp(
    r'^PACKAGED_INPUTS=\(([^)]*)\)$',
    multiLine: true,
  ).firstMatch(script);
  if (narrowed == null || common == null) return <String>[];
  return '${common[1]} ${narrowed[1]}'.split(' ');
}

/// `names.sh` 里 `  <platform>)` 到下一个 `;;` 之间的文本。
String? _caseBranch(String script, String platform) {
  final List<String> lines = script.split('\n');
  final int start = lines.indexOf('  $platform)');
  if (start == -1) return null;
  final List<String> out = <String>[''];
  for (int i = start; i < lines.length; i++) {
    final String line = lines[i];
    if (line.contains(';;')) {
      out.add(line.split(';;').first);
      return out.join('\n');
    }
    out.add(line);
  }
  return null;
}

/// job 正文（去掉注释行、反斜杠归一）里引用到的仓库路径，取到能决定路由的前两段：
/// `native/fushi_p2p`、`tool/mihon`、`tools/bundle_7za.ps1`、`.github/actions/x` ……
/// `fushi/...` 这类 app 内相对路径（构建产物、working-directory 下的相对路径）不在此列。
Set<String> _referencedRepoPaths(String job) {
  final String code = job
      .split('\n')
      .where((String l) => !l.trimLeft().startsWith('#'))
      .join('\n')
      .replaceAll(r'\', '/');
  final RegExp ref = RegExp(
    r'''(?<=(?:^|[\s"'(=:,])(?:\.\.?/|\$GITHUB_WORKSPACE/|\$\{\{ github\.workspace \}\}/)?)'''
    r'(?:(?:native|packages|tool|tools|ci|third_party)/[A-Za-z0-9_.-]+'
    r'|\.github/(?:actions|scripts|workflows)/[A-Za-z0-9_.-]+)',
    multiLine: true,
  );
  return <String>{for (final RegExpMatch m in ref.allMatches(code)) m[0]!};
}

bool _looksLikeFile(String path) =>
    RegExp(r'\.(sh|ps1|py|dart|ya?ml|json)$').hasMatch(path);

/// 仓库根（测试 cwd 是 `fushi/`）。登记表里一个原生 crate 的输入路径经 `nativeCrates(_repo, ['paths', …])`
/// 取（names.sh 用的同一个实现 tool/native_crates.py，不在 Dart 里再算一遍）。
final String _repo = path.normalize(path.absolute('..'));
