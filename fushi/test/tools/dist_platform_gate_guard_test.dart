// 守卫：一个测试文件里按用例限定平台的测试，派发层一定把文件排到它能跑的平台上；
// 不许再出现「整文件钉在 A 平台、只在 B 平台跑的用例零覆盖」。
//
// 起因（2026-12-02）：dist_worker_watch_test.dart 里 Linux / macOS 内存采样器的用例写着
// `skip: <isWindows> ? '…' : null`（只在非 Windows 跑），但派发层见到文件里任何一处平台检查
// 就把整文件钉到那个平台，于是文件只在 Windows 上跑、这些用例恰好全部跳过，macOS 的采样器实现
// 在任何地方都没跑过。现在 tool/test_flow/dist_plan.dart 的 scanSuiteRequirement 按用例读
// `testOn:` / `skip:`（distTestGates，对每个宿主平台求值），把文件排到每个用例能跑的
// Windows / macOS 上。本守卫管两件事：
// - 每个用例的平台门派发层都读得懂（`testOn:` 必须是一个字符串字面量；`skip:` 只能由平台检查、
//   字面量、`! && || ?: ()` 与其它任意子表达式组成），读不懂的门会退回整文件钉法；
// - `skip: x` / `testOn: x` 的 x 是本文件声明的变量时，派发层到它的初始化处去读；藏进函数、
//   getter 或变量套变量的平台条件读不到（派发层只看到定义处的平台检查、按整文件钉），一律不许，
//   条件写在用例的 `skip:` / `testOn:` 上或一个变量的初始化里；
// - 每个按用例限定的测试，它能跑的 Windows / macOS 都在文件的排布里。
// 判据与派发层是同一份代码（distTestGates / scanSuiteRequirement），这里不另写求值。

import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/dist_plan.dart';

/// test/ 下全部 *_test.dart（相对 fushi/，正斜杠）。
List<String> _testFiles() => <String>[
  for (final FileSystemEntity e in Directory(
    'test',
  ).listSync(recursive: true, followLinks: false))
    if (e is File && e.path.endsWith('_test.dart'))
      e.path.replaceAll(r'\', '/'),
]..sort();

/// 初始化表达式里有平台检查的变量 / getter / 函数名。
Set<String> _platformNames(String source) => <String>{
  for (final RegExpMatch m in RegExp(
    r'(\w+)\s*(?:\([^)]*\)\s*)?(?:=>|=(?!=))[^;]*?\bPlatform\s*\.\s*is[A-Z]\w*',
  ).allMatches(source))
    m.group(1)!,
};

void main() {
  final List<String> files = _testFiles();

  test('找得到测试文件', () => expect(files.length, greaterThan(100)));

  test('每个用例的平台门派发层都读得懂', () {
    final List<String> bad = <String>[
      for (final String path in files)
        for (final DistTestGate g in distTestGates(
          File(path).readAsStringSync(),
        ))
          if (g.admits == null) '$path: ${g.text}',
    ];
    expect(
      bad,
      isEmpty,
      reason:
          '这些门派发层读不懂，只能按整文件钉平台：把条件直接写在 skip: / testOn: 上'
          '（testOn: 用一个字符串字面量）',
    );
  });

  test('平台条件不藏进函数 / getter / 套娃变量再交给 skip: / testOn:', () {
    final List<String> bad = <String>[];
    for (final String path in files) {
      final String src = File(path).readAsStringSync();
      final Set<String> names = _platformNames(src);
      if (names.isEmpty) continue;
      for (final DistTestGate g in distTestGates(src)) {
        final Set<String> words = g.text.split(' ').toSet();
        for (final String n in names.intersection(words)) {
          bad.add('$path: $n (${g.text})');
        }
      }
    }
    expect(bad.toSet().toList(), isEmpty);
  });

  test('按用例限定平台的测试，它能跑的 Windows / macOS 都在文件的排布里', () {
    final List<String> bad = <String>[];
    for (final String path in files) {
      final String src = File(path).readAsStringSync();
      final Set<DistPlatform> placed = scanSuiteRequirement(src).platforms;
      for (final DistTestGate g in distTestGates(src)) {
        final Set<DistPlatform>? runs = g.admits;
        if (runs == null || runs.length == DistPlatform.values.length) continue;
        final Set<DistPlatform> missing = runs
            .where(kDistPinnablePlatforms.contains)
            .toSet()
            .difference(placed);
        if (missing.isNotEmpty) {
          bad.add(
            '$path: ${g.text} runs on ${missing.map((p) => p.name)}, '
            'placed on ${placed.map((p) => p.name)}',
          );
        }
      }
    }
    expect(bad, isEmpty);
  });
}
