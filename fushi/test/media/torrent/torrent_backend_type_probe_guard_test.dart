// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/fushi_engine/lib/**
// tests-for-changes: packages/fushi_server/lib/**
// backend-capability-double-layer：TorrentBackend 只有一层，「这个后端能做什么 /
// 是不是本机内置引擎会话 / 测试连接为什么失败」一律由接口本身回答
// （capabilities、probeConnection 的结果），消费方不认具体实现类型。
//
// 认具体类型的写法一包装就失效：快照总线的写操作包装（trackMutations）只
// implements TorrentBackend，`backend is EmbeddedTorrentBackendProxy` 对它恒为
// false，详情页的网络诊断横幅曾因此在下载任务页整片消失。本守卫钉死：lib 里
// 不得对 TorrentBackend 的具体实现做 is / as / case / whereType 判断。

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../helpers/source_guard.dart';

const List<String> _roots = <String>[
  'fushi/lib',
  'packages/fushi_engine/lib',
  'packages/fushi_server/lib',
];

Map<String, String> _libSources() {
  final Directory repo = Directory.current.parent;
  final Map<String, String> sources = <String, String>{};
  for (final String root in _roots) {
    for (final FileSystemEntity e in Directory(
      p.join(repo.path, root),
    ).listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      sources[p.relative(e.path, from: repo.path).replaceAll(r'\', '/')] =
          maskComments(e.readAsStringSync());
    }
  }
  return sources;
}

/// lib 里 TorrentBackend 的具体实现（直接 implements，以及继承它们的子类）。
Set<String> _implementations(Map<String, String> sources) {
  final RegExp direct = RegExp(
    r'class\s+(\w+)\b[^{;]*?\bimplements\b[^{;]*?\bTorrentBackend\b(?!\w)',
  );
  final Set<String> names = <String>{
    for (final String src in sources.values)
      for (final RegExpMatch m in direct.allMatches(src)) m.group(1)!,
  };
  bool grew = true;
  while (grew) {
    grew = false;
    for (final String src in sources.values) {
      for (final RegExpMatch m in RegExp(
        r'class\s+(\w+)\b[^{;]*?\bextends\s+(\w+)\b',
      ).allMatches(src)) {
        if (names.contains(m.group(2)) && names.add(m.group(1)!)) grew = true;
      }
    }
  }
  return names;
}

void main() {
  final Map<String, String> sources = _libSources();
  final Set<String> impls = _implementations(sources);

  test('扫描面与实现集合非空（防路径漂移 / 正则失效导致的假绿）', () {
    expect(sources, isNotEmpty);
    expect(
      impls,
      containsAll(<String>[
        'QbTorrentBackend',
        'EmbeddedTorrentBackend',
        'EmbeddedTorrentBackendProxy',
        'RemoteFushiTorrentBackend',
      ]),
    );
  });

  test('lib 里不对 TorrentBackend 的具体实现做类型判断', () {
    final String alternation = impls.map(RegExp.escape).join('|');
    final RegExp typeTest = RegExp(
      '(?:\\bis!?\\s+|\\bas\\s+|\\bcase\\s+(?:final\\s+)?|whereType<)'
      '(?:$alternation)\\b',
    );
    final List<String> offenders = <String>[
      for (final MapEntry<String, String> e in sources.entries)
        for (final RegExpMatch m in typeTest.allMatches(e.value))
          '${e.key}: ${m.group(0)}',
    ];
    expect(
      offenders,
      isEmpty,
      reason:
          '能力问 backend.capabilities.has(...)；本机会话诊断问 '
          'TorrentEngineFeature.localSessionDiagnostics；测试连接的失败原因取 '
          'probeConnection() 的 TorrentProbeOutcome.failure。',
    );
  });
}
