import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/sync/kinds/sync_kind.dart';
import 'package:fushi_engine/sync/kinds/sync_plan.dart';

/// 架构重构 B1 / B6 的结构守卫。
///
/// 1. 编排器（`sync_orchestrator.dart` 及其 part）不再自己判「这是不是互联后端」：按通道
///    分叉只来自 [SyncPlan]（登记表按通道排出的阶段序列）与对 `SyncRemoteChannel` 的穷尽
///    `switch`。再写一处 `is InterconnectSyncBackend` 就红。
/// 2. `lib/src/sync` 其余文件里存量的类型判定按文件记账（只许减不许增）：新代码要按通道
///    分叉，用 `SyncRemoteChannel.of(backend)`。
/// 3. 编排器没有绕过执行器的「测试入口」：单个种类经 `runKinds` 走同一份计划。
void main() {
  final RegExp typeTest = RegExp(r'\bis!?\s+InterconnectSyncBackend\b');

  int countIn(File file) {
    int n = 0;
    for (final String line in file.readAsLinesSync()) {
      final String trimmed = line.trimLeft();
      if (trimmed.startsWith('//')) continue;
      n += typeTest.allMatches(line).length;
    }
    return n;
  }

  List<File> dartFilesUnder(String dir) => <File>[
    for (final FileSystemEntity e in Directory(dir).listSync(recursive: true))
      if (e is File && e.path.endsWith('.dart')) e,
  ];

  String rel(File f) => f.path.replaceAll(r'\', '/');

  test('编排器不自己判通道类型', () {
    final List<File> files = <File>[
      File('lib/src/sync/sync_orchestrator.dart'),
      ...dartFilesUnder('lib/src/sync/sync_orchestrator'),
    ];
    expect(files.length, greaterThan(10));
    final Map<String, int> hits = <String, int>{
      for (final File f in files)
        if (countIn(f) > 0) rel(f): countIn(f),
    };
    expect(
      hits,
      isEmpty,
      reason:
          '按通道分叉走 SyncPlan 的阶段绑定，或对 SyncRemoteChannel 做穷尽 switch，'
          '不要在编排器里再写 `is InterconnectSyncBackend`',
    );
  });

  test('lib/src/sync 其余文件的存量类型判定只减不增', () {
    // 文件 → 允许的命中数。改少了就把这里一起改小；清零了就删掉那一行。
    const Map<String, int> ledger = <String, int>{
      'lib/src/sync/book_change_gate.dart': 1,
      'lib/src/sync/playback_position_conflict_dialog.dart': 1,
      'lib/src/sync/remote_book_source_host.dart': 1,
      'lib/src/sync/sync_auto_trigger.dart': 2,
      'lib/src/sync/sync_baseline_scope.dart': 1,
      'lib/src/sync/sync_compare_dialog.dart': 11,
      'lib/src/sync/sync_manager.dart': 1,
      // 唯一允许的判定点：SyncRemoteChannel.of。
      'lib/src/sync/sync_remote_channel.dart': 1,
    };
    final Map<String, int> actual = <String, int>{
      for (final File f in dartFilesUnder('lib/src/sync'))
        if (countIn(f) > 0) rel(f): countIn(f),
    };
    expect(actual, ledger);
  });

  test('编排器没有绕过阶段执行器的测试入口', () {
    final String src = File(
      'lib/src/sync/sync_orchestrator.dart',
    ).readAsStringSync();
    expect(RegExp(r'Future<void> sync\w+ForTest\(').hasMatch(src), isFalse);
    // 三条入口都是「执行一份计划」。
    expect('SyncPlan.sweep('.allMatches(src).length, 1);
    expect(src.contains('isInterconnect'), isFalse);
  });

  // 架构重构 B4：互联后端读 host 能力只有一个读取点、一份缓存，`liveLibrary` 的能力位一律
  // 按 HostCapability 枚举读。此前同一个文件里有四份各自发请求、各自缓存、各写键名字面量
  // 的解析。
  test('互联后端的能力读取只有一处，能力位不写字面量', () {
    final String src = File(
      'lib/src/sync/interconnect_sync_backend.dart',
    ).readAsStringSync();
    expect(
      r"'$_apiBase/api/capabilities'".allMatches(src).length,
      1,
      reason: '读 host 能力只走 readHostCapabilities 这一处',
    );
    expect(
      RegExp(r"""\[['"]liveLibrary['"]\]""").hasMatch(src),
      isFalse,
      reason: 'liveLibrary 分组经 HostCapabilities 读，不在后端里手拆',
    );
    expect(
      RegExp(r'_capabilityCache\b').allMatches(src).length,
      greaterThan(1),
    );
    expect(
      RegExp(
        r'^\s+(?:String|bool|Map<[^>]*>)\? _\w*[cC]apabilit\w*;',
        multiLine: true,
      ).hasMatch(src),
      isFalse,
      reason: '能力缓存只有 _capabilityCache 一份，不再按功能各存一份',
    );
    for (final String path in <String>[
      'lib/src/sync/sync_peer_gap.dart',
      'lib/src/sync/sync_orchestrator/peer_gaps.part.dart',
      'lib/src/sync/sync_orchestrator/books.part.dart',
      'lib/src/sync/sync_orchestrator/local_audio.part.dart',
    ]) {
      final String s = File(path).readAsStringSync();
      expect(
        s.contains('liveLibraryCapabilityState') ||
            s.contains('interconnectHostReportsLocalAudioContentId') ||
            s.contains('capabilityKey'),
        isFalse,
        reason: '$path：能力位按 HostCapability 枚举读',
      );
    }
  });

  test('轻量路径是同一张登记表上的另一份选集', () {
    const Set<SyncKindId> collectionsOnly = <SyncKindId>{
      SyncKindId.collections,
      SyncKindId.tags,
      SyncKindId.mediaLinks,
    };
    expect(
      SyncPlan.build(
        channel: SyncChannelSemantics.liveHost,
        kinds: collectionsOnly,
      ).stageIds,
      <SyncStageId>[
        SyncStageId.collectionsLive,
        SyncStageId.tagsLive,
        SyncStageId.mediaLinksLive,
      ],
    );
    // 文件箱：同步根按需拉入，标签在这条通道上不同步。
    final SyncPlan cloud = SyncPlan.build(
      channel: SyncChannelSemantics.fileStore,
      kinds: collectionsOnly,
    );
    expect(cloud.stageIds, <SyncStageId>[
      SyncStageId.remoteRoot,
      SyncStageId.collectionsCloud,
      SyncStageId.mediaLinksCloud,
    ]);
    expect(cloud.skipped[SyncKindId.tags], isA<SyncKindUnsupportedOnChannel>());
    // 显式的单类资产动作：互联的词典直打 live 端点，不为它解析同步根。
    expect(
      SyncPlan.build(
        channel: SyncChannelSemantics.liveHost,
        kinds: const <SyncKindId>{SyncKindId.dictionaries},
      ).stageIds,
      <SyncStageId>[SyncStageId.dictionariesLive],
    );
    expect(
      SyncPlan.build(
        channel: SyncChannelSemantics.liveHost,
        kinds: const <SyncKindId>{SyncKindId.fonts},
      ).stageIds,
      <SyncStageId>[SyncStageId.remoteRoot, SyncStageId.fonts],
    );
  });
}
