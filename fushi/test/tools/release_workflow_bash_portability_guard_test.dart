// 守卫：release-desktop.yml 的 prune 步骤必须 bash 3.2 可移植。
//
// 背景（BUG-542）：GitHub Actions 的 macOS runner 自带 /bin/bash 仍是 bash 3.2
// （Apple 因 GPLv3 从未升级），没有 bash 4+ 的 `mapfile`/`readarray` builtin。
// 之前 apple job 的「Prune stale assets from rolling debug release」步骤用
// `mapfile -t VAR < <(cmd)`，在 macOS runner 上稳定 `mapfile: command not found`
// (exit 127)。修复是换成 `while IFS= read -r line; do VAR+=("$line"); done < <(cmd)`。
// 本守卫锁定：release-desktop.yml 里绝不能再出现 mapfile/readarray，否则 apple
// 发布任务会再次崩。
//
// 纯 dart:io，不依赖 Flutter 运行时；从 fushi/ 向上找仓库根。
//
// flock(1) 那条递归列下面四棵树：
// tests-for-changes: fushi/test/tools/**
// tests-for-changes: fushi/tool/dist_test/**
// tests-for-changes: fushi/tool/sched/**
// tests-for-changes: fushi/tool/test_flow/**

import 'dart:io';

import 'package:test/test.dart';

import '../helpers/workflow_yaml.dart';

/// 从当前 cwd 向上找含 .github/workflows/release-desktop.yml 的仓库根。
Directory _repoRoot() {
  var dir = Directory.current;
  for (var i = 0; i < 6; i++) {
    if (File(
      '${dir.path}/.github/workflows/release-desktop.yml',
    ).existsSync()) {
      return dir;
    }
    final parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }
  fail(
    '找不到含 .github/workflows/release-desktop.yml 的仓库根'
    '（从 ${Directory.current.path} 向上）',
  );
}

// 单词边界匹配 mapfile / readarray（避免误伤注释里恰好含子串的单词）。
final RegExp _bashOnlyBuiltinRe = RegExp(r'\b(mapfile|readarray)\b');

// 终端位置的 test-then-emit 惯用法：`[ ... ] && echo`/`[ ... ] && printf`。
// 当它是 pipefail 管道 / brace-group 的最后一条命令、且 test 为假时整条返回 1，
// pipefail 传播 + set -e 静默杀脚本（TODO-1129）。改用无 else 的 `if` 消除特例。
// 只匹配向 stdout 发射的 echo/printf（这才是会进 brace-group 供 sort 的危险形式），
// 不误伤 in_keep 里安全的 `[ "$k" = "$target" ] && return 0`（函数末尾非管道）。
// 逐行剥掉注释（`#` 后内容）再匹配，避免误伤本注释块里引用的惯用法字面量。
final RegExp _terminalTestEmitRe = RegExp(r'\]\s*&&\s*(echo|printf)\b');

/// 命令位置上的 flock(1)：行首、引号或 `;` `&` `|` 之后，带参数。perl 的 `flock($f, …)` 不是。
final RegExp _flockCommandRe = RegExp(
  r'''(?:^|[;&|({'"`])\s*flock\s+(?:-|\d|["'$])''',
);

/// 这份测试只在 Linux 上加载。
final RegExp _linuxOnlyRe = RegExp(
  r'''^@TestOn\(['"]linux['"]\)''',
  multiLine: true,
);

void main() {
  final root = _repoRoot();
  final workflow = File('${root.path}/.github/workflows/release-desktop.yml');

  test('release-desktop.yml 不得使用 bash4+ only 的 mapfile/readarray', () {
    expect(workflow.existsSync(), isTrue, reason: '缺 ${workflow.path}');
    final content = workflowRuns('release-desktop.yml');
    final hits = _bashOnlyBuiltinRe
        .allMatches(content)
        .map((m) => m.group(0))
        .toList();
    expect(
      hits,
      isEmpty,
      reason:
          'release-desktop.yml 出现 bash 4+ builtin ${hits.toSet()}：GitHub '
          'Actions 的 macOS runner 是 bash 3.2（无 mapfile/readarray），apple '
          '发布 job 会 `command not found` (exit 127)。请改用可移植的 '
          'while-read 循环：VAR=(); while IFS= read -r line; do VAR+=("\$line"); '
          'done < <(cmd)（见 BUG-542）。',
    );
  });

  test('release-desktop.yml prune 步骤不得用 `] && echo/printf` 终端惯用法', () {
    expect(workflow.existsSync(), isTrue, reason: '缺 ${workflow.path}');
    // 逐行剥掉 `#` 起的注释，只扫真正会执行的脚本正文。
    final hits = <String>[];
    for (final rawLine in workflowRuns('release-desktop.yml').split('\n')) {
      final hashIdx = rawLine.indexOf('#');
      final code = hashIdx >= 0 ? rawLine.substring(0, hashIdx) : rawLine;
      if (_terminalTestEmitRe.hasMatch(code)) {
        hits.add(rawLine.trim());
      }
    }
    expect(
      hits,
      isEmpty,
      reason:
          'release-desktop.yml 出现 `[ ... ] && echo/printf` 惯用法：$hits。'
          '当它处于 pipefail 管道 / brace-group 末尾且 test 为假时（空 CURRENT_SEQ '
          '或末尾无 -debug.<seq> 的 legacy 资产），整条返回 1，pipefail 传播、'
          'set -e 静默杀掉 prune 步骤（apple/windows 发布 job 无输出退 1）。请改用无 '
          'else 的 if：if [ -n "\$X" ]; then echo "\$X"; fi（见 TODO-1129）。',
    );
  });

  // TODO-1131：per-platform prune 过滤后，把本平台资产从 PLATFORM_ASSETS 中转回
  // ASSET_NAMES 用 `ASSET_NAMES=("${PLATFORM_ASSETS[@]}")`。当本平台在 rolling
  // release 上暂无资产（掉队 / 首发场景，正是本 fix 目标）时 PLATFORM_ASSETS 为
  // 空数组，`("${empty[@]}")` 在 macOS bash 3.2（apple job）+ set -u 下报
  // unbound variable 退 1。必须在该重赋值之前先用 `${#PLATFORM_ASSETS[@]}`（求长对
  // 空数组安全）判空早退。本守卫锁定：两个 workflow 里每个 ASSET_NAMES 重赋值前
  // 都得有对应的长度判空，防 3.2 复崩。
  final releaseYml = File('${root.path}/.github/workflows/release.yml');
  final reassignRe = RegExp(r'ASSET_NAMES=\("\$\{PLATFORM_ASSETS\[@\]\}"\)');
  final guardRe = RegExp(r'\$\{#PLATFORM_ASSETS\[@\]\}"?\s*-eq\s*0');
  for (final wf in [releaseYml, workflow]) {
    test('${wf.uri.pathSegments.last} 的 PLATFORM_ASSETS 重赋值前必须先判空（防 macOS '
        'bash 3.2 空数组 set -u 崩）', () {
      expect(wf.existsSync(), isTrue, reason: '缺 ${wf.path}');
      final content = workflowRuns(wf.uri.pathSegments.last);
      final reassigns = reassignRe.allMatches(content).toList();
      // 有 per-platform 过滤才需要守卫；无则跳过（不强制存在，避免过度耦合）。
      if (reassigns.isEmpty) return;
      for (final m in reassigns) {
        // 只看重赋值之前一小段窗口（同一 prune 块内），避免上一块的判空替下一块
        // 背书造成漏检。
        final windowStart = m.start - 600 < 0 ? 0 : m.start - 600;
        final before = content.substring(windowStart, m.start);
        expect(
          guardRe.hasMatch(before),
          isTrue,
          reason:
              '${wf.path} 在 `ASSET_NAMES=("\${PLATFORM_ASSETS[@]}")`（偏移 '
              '${m.start}）之前没有 `[ "\${#PLATFORM_ASSETS[@]}" -eq 0 ]` 判空早退：'
              '本平台在 rolling 上暂无资产时 PLATFORM_ASSETS 为空，`("\${empty[@]}")` '
              '在 macOS bash 3.2（apple job）+ set -u 下报 unbound variable 退 1，'
              '正好在本 fix 目标场景（掉队 / 首发平台）反向引入新崩点。请先 '
              'if [ "\${#PLATFORM_ASSETS[@]}" -eq 0 ]; then echo ...; exit 0; fi '
              '再重赋值（见 TODO-1131 / BUG-542）。',
        );
      }
    });
  }

  test('所有跑在 macOS runner 上的 job 与其 composite action 不得在 set -u 下裸展开空数组', () {
    // 2026-12-17：setup-fushi-native 在 set -euo pipefail 下 `overrides=()` 后直接
    // `"${overrides[@]}"`，在 Linux / Windows Git Bash（bash 5+）全绿，但在 macOS
    // runner（/bin/bash 3.2）上稳定报 `overrides[@]: unbound variable` 导致连续 4 轮
    // macOS 发布全红。本守卫扫 macOS / iOS / TestFlight 全部展开步骤。
    const List<(String, String)> macosJobs = <(String, String)>[
      ('release-desktop.yml', 'macos'),
      ('release-desktop.yml', 'ios'),
      ('release-desktop.yml', 'testflight'),
      ('build-multiplatform.yml', 'macos'),
      ('build-multiplatform.yml', 'ios'),
      // 「Run package tests」由自己的 Mac 代跑（tool/test_flow/shared_jobs.dart）。
      ('main.yml', 'package-tests'),
    ];
    final RegExp setU = RegExp(r'^\s*set\s+-[a-zA-Z]*u', multiLine: true);
    final RegExp emptyArrayInit = RegExp(r'\b([A-Za-z_][A-Za-z0-9_]*)=\(\)');
    final List<String> violations = <String>[];
    int scannedSteps = 0;

    for (final (String file, String job) in macosJobs) {
      for (final YamlMap step in workflowSteps(file, job)) {
        final String? run = step['run'] as String?;
        if (run == null || run.isEmpty) continue;
        scannedSteps++;
        // 剥掉整行注释，只看可执行脚本。
        final String code = run
            .split('\n')
            .map((String l) => l.trimLeft().startsWith('#') ? '' : l)
            .join('\n');
        if (_bashOnlyBuiltinRe.hasMatch(code)) {
          violations.add(
            '$file/$job/${step['name']}: 使用了 bash 4+ 专有 builtin (mapfile/readarray)',
          );
        }
        if (!setU.hasMatch(code)) continue;
        for (final RegExpMatch init in emptyArrayInit.allMatches(code)) {
          final String name = init.group(1)!;
          // 裸 `"${name[@]}"`（排除 `${#name[@]}` 测长与 `${name[@]+"${name[@]}"}` 防护写法）。
          final RegExp bareExpand = RegExp(
            '(?<!\\+)\\"\\\$\\{$name\\[@\\]\\}\\"',
          );
          final RegExp emptyGuard = RegExp(
            '\\\$\\{#$name\\[@\\]\\}"?\\s*(?:-eq\\s*0|-gt\\s*0|-ne\\s*0)',
          );
          for (final RegExpMatch use in bareExpand.allMatches(code)) {
            if (use.start < init.end) continue;
            final String between = code.substring(init.end, use.start);
            if (!emptyGuard.hasMatch(between)) {
              violations.add(
                '$file/$job/${step['name']}: 数组 `$name=()` 在 set -u 下未经判空就裸展开 '
                '`"\${$name[@]}"`（macOS bash 3.2 会报 unbound variable）；请改用 '
                '`\${$name[@]+"\${$name[@]}"}` 或先判 `[ "\${#$name[@]}" -gt 0 ]`',
              );
            }
          }
        }
      }
    }
    expect(scannedSteps, greaterThan(20), reason: '扫描规模哨兵：macOS/iOS 步骤枚举塌陷');
    expect(violations, isEmpty, reason: violations.join('\n'));
  });

  test(
    'release-desktop.yml 的 rolling debug 清理必须按平台独立保留 KEEP_SEQS（防掉队平台资产被删空）',
    () {
      final YamlMap pruneStep = workflowSteps(
        'release-desktop.yml',
        'publish',
      ).namedStep('Prune stale assets from rolling debug release');
      final String script = pruneStep['run'] as String;
      final YamlMap env = pruneStep['env'] as YamlMap;
      for (final String key in <String>[
        'WIN_OK',
        'MAC_OK',
        'IOS_OK',
        'LINUX_OK',
      ]) {
        expect(
          env.containsKey(key),
          isTrue,
          reason: 'publish prune 必须传入 $key，避免失败平台把 CURRENT_SEQ 算进保留集合并清掉自身旧包',
        );
      }
      for (final String platform in <String>[
        'windows',
        'macos',
        'ios',
        'linux',
      ]) {
        expect(
          script,
          contains('collect_stale_for_platform $platform '),
          reason: 'publish prune 必须对 $platform 独立计算 KEEP_SEQS',
        );
      }
    },
  );

  // BUG-7115：macOS 没有 flock(1)，脚本没查退出码时不锁也照样往下跑。
  test('调度器 / 派发 / 测试流程和它们的用例不得调用 flock(1)', () {
    for (final String bad in <String>[
      r'exec 9>"$0"; flock 9; touch x',
      r'flock -n "$lock" true',
    ]) {
      expect(_flockCommandRe.hasMatch(bad), isTrue, reason: bad);
    }
    expect(_flockCommandRe.hasMatch(r'exit(flock($f, LOCK_EX))'), isFalse);
    final List<String> bad = <String>[];
    int scanned = 0;
    for (final String dir in <String>[
      'tool/sched',
      'tool/test_flow',
      'tool/dist_test',
      'test/tools',
    ]) {
      for (final FileSystemEntity e in Directory(
        '${root.path}/fushi/$dir',
      ).listSync(recursive: true)) {
        final String path = e.path.replaceAll(r'\', '/');
        if (e is! File || !RegExp(r'\.(?:dart|sh)$').hasMatch(path)) continue;
        // 本文件里的是样例。
        if (path.endsWith(
          'release_workflow_bash_portability_guard_test.dart',
        )) {
          continue;
        }
        final String source = e.readAsStringSync();
        if (_linuxOnlyRe.hasMatch(source)) continue;
        scanned++;
        for (final String line in source.split('\n')) {
          if (line.trimLeft().startsWith(RegExp('//|#'))) continue;
          if (_flockCommandRe.hasMatch(line)) bad.add('$path: ${line.trim()}');
        }
      }
    }
    expect(scanned, greaterThan(100));
    expect(
      bad,
      isEmpty,
      reason: '用 perl 的 flock(2)，写法见 tool/dist_test/worker_slot.sh 的 take.lock',
    );
  });
}
