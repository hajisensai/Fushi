import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/sync/kinds/sync_kind.dart';
import 'package:fushi_engine/sync/kinds/sync_plan.dart';

/// 架构重构 B1 / B4 / B6 的结构守卫。
///
/// 1. 编排器（`sync_orchestrator.dart` 及其 part）不再自己判「这是不是互联后端」：按通道
///    分叉只来自 [SyncPlan]（登记表按通道排出的阶段序列）与对 `SyncRemoteChannel` 的穷尽
///    `switch`。
/// 2. 整个 `fushi/lib` 里对 `InterconnectSyncBackend` 的类型判定按文件记账（只许减不许增）。
///    `lib/src/sync` 里手上是 `SyncBackend` 的代码一律走 `SyncRemoteChannel.of` /
///    `liveHostOf`；账本里剩下的是「手上是 `RemoteBookClient` / `RemoteVideoClient` 这类
///    远端库接口、要用互联专属端点」的向下转型，等 client 类层次拆分（拍板台
///    `sync-interconnect-client-hierarchy`）后清零。
/// 3. 编排器没有绕过执行器的「测试入口」：单个种类经 `runKinds` 走同一份计划。
/// 4. 互联 client 的传输只有 `InterconnectHostChannel` 一份；能力表只有它那一份缓存；
///    `liveLibrary` 能力位只在 `HostCapability` 一处解析。
void main() {
  // 类型判定的全部写法：`is` / `is!` / `as`、对象模式 `InterconnectSyncBackend()` /
  // `InterconnectSyncBackend(:…)`、`case [final] InterconnectSyncBackend x`、
  // `runtimeType == InterconnectSyncBackend`、`whereType<InterconnectSyncBackend>`。
  final RegExp typeTest = RegExp(
    r'\b(?:is!?|as)\s+InterconnectSyncBackend\b'
    r'|\bInterconnectSyncBackend\s*\(\s*[:)]'
    r'|\bcase\s+(?:final\s+)?InterconnectSyncBackend\b'
    r'|\bruntimeType\s*==\s*InterconnectSyncBackend\b'
    r'|\bwhereType<InterconnectSyncBackend>',
  );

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

  /// 去掉注释行后的源码（守卫只看代码）。
  String codeOf(File file) => file
      .readAsLinesSync()
      .where((String line) => !line.trimLeft().startsWith('//'))
      .join('\n');

  test('类型判定的正则认得每一种写法', () {
    for (final String hit in <String>[
      'if (x is InterconnectSyncBackend) {}',
      'if (x is! InterconnectSyncBackend) {}',
      '(x as InterconnectSyncBackend).foo()',
      'InterconnectSyncBackend() => 1,',
      'InterconnectSyncBackend(:final a) => a,',
      'if (x case InterconnectSyncBackend b) {}',
      'if (x case final InterconnectSyncBackend b) {}',
      'x.runtimeType == InterconnectSyncBackend',
      'xs.whereType<InterconnectSyncBackend>()',
    ]) {
      expect(typeTest.hasMatch(hit), isTrue, reason: hit);
    }
    for (final String miss in <String>[
      'final InterconnectSyncBackend host = channel.host;',
      'InterconnectSyncBackend.instance.signOut()',
      'InterconnectSyncBackend.withProbe(probe)',
      'LiveHostChannel(:final InterconnectSyncBackend host) => host,',
      'InterconnectSyncBackend? liveHostOf(SyncBackend backend) =>',
    ]) {
      expect(typeTest.hasMatch(miss), isFalse, reason: miss);
    }
  });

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
          '不要在编排器里再写对 InterconnectSyncBackend 的类型判定',
    );
  });

  test('fushi/lib 里对 InterconnectSyncBackend 的类型判定只减不增', () {
    // 文件 → 允许的命中数。改少了就把这里一起改小；清零了就删掉那一行。
    const Map<String, int> ledger = <String, int>{
      // ── lib/src/sync：只剩登记点与一处远端库接口的向下转型 ──
      // 唯一允许的「SyncBackend → 通道分型」判定点：SyncRemoteChannel.of。
      'lib/src/sync/sync_remote_channel.dart': 1,
      // 后端类型 → 通道记账槽位的反查表（与 resolveSyncBackend 互为两个方向）。
      'lib/src/sync/sync_backend.dart': 1,
      // RemoteBookClient → 互联专属端点。
      'lib/src/sync/remote_book_source_host.dart': 1,
      // ── lib/src/sync 之外：远端库接口（RemoteBookClient / RemoteVideoClient /
      //    SyncAssetStore）→ 互联专属端点的向下转型 ──
      'lib/src/media/video/remote_video_resume.dart': 2,
      'lib/src/pages/implementations/home_video_page.dart': 3,
      'lib/src/pages/implementations/reader_history/remote.part.dart': 13,
      'lib/src/pages/implementations/video_fushi/lookup_mining.part.dart': 2,
      'lib/src/pages/implementations/video_fushi/quality.part.dart': 5,
      'lib/src/pages/implementations/video_fushi/subtitle.part.dart': 2,
      'lib/src/pages/implementations/video_fushi_page.dart': 2,
      'lib/src/srs/srs_app_runtime.dart': 2,
      'lib/src/srs/srs_directory_key.dart': 2,
    };
    final Map<String, int> actual = <String, int>{
      for (final File f in dartFilesUnder('lib'))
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

  // 架构重构 B4：互联 client 的传输只有一份。此前同步后端自带一套（自己的 WebDavOps、
  // 自己的超时与换地址）、跨 host 的查词 / 制卡另一套（InterconnectPostTransport），与
  // InterconnectHostChannel 三份并存，钉扎 / 401 / 换地址各抄各的。
  test('互联 client 文件不自建传输：一律经 InterconnectHostChannel', () {
    final RegExp ownTransport = RegExp(
      r'\bHttpClient\(|\bhttp\.Client\(|\bIOClient\(|\bcreatePinnedHttpClient\('
      r'|\bcreatePinnedHttpPackageClient\(|\bWebDavOps\(|\.openUrl\(',
    );
    // 允许自建 client 的文件 → 理由。
    const Map<String, String> allowed = <String, String>{
      'lib/src/sync/interconnect_host_channel.dart':
          '通道本体，以及给后台 isolate / 配对前探测用的单地址数据面 InterconnectRoute',
      'lib/src/sync/interconnect_host_client.dart':
          '给通道注入的钉扎 client 工厂（测试缝的生产默认值），请求仍经通道发出',
      'lib/src/sync/interconnect_peer_addresses.dart':
          '选路阶段的 /api/ping 身份探测：通道选路的前置，不带同步凭据',
      'lib/src/sync/interconnect_assistant_client.dart':
          '交给通道的明文 client（多条通道复用连接）；请求仍经通道发出',
      'lib/src/sync/interconnect_download_client.dart':
          '交给通道的明文 client（多条通道复用连接）；请求仍经通道发出',
      'lib/src/sync/interconnect_subscription_client.dart':
          '交给通道的明文 client（多条通道复用连接）；请求仍经通道发出',
    };
    final List<File> files = <File>[
      for (final File f in dartFilesUnder('lib/src/sync'))
        if (RegExp(
          r'/(interconnect_[^/]*|fushi_remote_[^/]*|game_stream_client'
          r'|remote_dictionary_catalog_service)\.dart$|/interconnect_sync_backend/',
        ).hasMatch(rel(f)))
          f,
    ];
    expect(files.length, greaterThan(30));
    final Map<String, int> hits = <String, int>{
      for (final File f in files)
        if (!allowed.containsKey(rel(f)) &&
            ownTransport.allMatches(codeOf(f)).isNotEmpty)
          rel(f): ownTransport.allMatches(codeOf(f)).length,
    };
    expect(
      hits,
      isEmpty,
      reason:
          '互联请求经 InterconnectHostChannel（跨 host 用 InterconnectHostFanout）发出',
    );
    for (final String path in allowed.keys) {
      expect(File(path).existsSync(), isTrue, reason: '$path 已不存在，删掉这一行');
    }
    expect(
      File('lib/src/sync/interconnect_post_transport.dart').existsSync(),
      isFalse,
    );
  });

  test('host 能力表只有通道那一份缓存，同步后端不另存', () {
    final List<File> backend = <File>[
      File('lib/src/sync/interconnect_sync_backend.dart'),
      ...dartFilesUnder('lib/src/sync/interconnect_sync_backend'),
    ];
    expect(backend.length, greaterThan(5));
    for (final File f in backend) {
      final String src = codeOf(f);
      expect(
        RegExp(
          r'_\w*[cC]apabilit\w*(?:Cache|Slot|Flight|Etag)\b',
        ).hasMatch(src),
        isFalse,
        reason: '${rel(f)}：能力表缓存在 InterconnectHostChannel.capabilities',
      );
      expect(
        RegExp(
          r'^\s+(?:late\s+)?(?:final\s+)?(?:String|bool|Map<[^>]*>|HostCapabilities)\?'
          r' _\w*[cC]apabilit\w*\s*[;=]',
          multiLine: true,
        ).hasMatch(src),
        isFalse,
        reason: '${rel(f)}：不按功能各存一份能力位',
      );
    }
    // 发能力请求的只有通道。
    final Map<String, int> requesters = <String, int>{
      for (final File f in dartFilesUnder('lib'))
        if (RegExp(r'''['"]/api/capabilities['"]''').hasMatch(codeOf(f)))
          rel(f): RegExp(
            r'''['"]/api/capabilities['"]''',
          ).allMatches(codeOf(f)).length,
    };
    expect(requesters, <String, int>{
      // 请求本身。
      'lib/src/sync/interconnect_host_channel.dart': 1,
      // 把通道的失败翻成同步错误时的上下文 URI（不发请求）。
      'lib/src/sync/interconnect_sync_backend.dart': 1,
    });
  });

  test('liveLibrary 能力位只在 HostCapability 一处解析', () {
    final RegExp manualParse = RegExp(
      r'''\[['"]liveLibrary['"]\]|\[kHostCapabilityGroup\]''',
    );
    final Map<String, int> hits = <String, int>{
      for (final String dir in <String>[
        'lib',
        '../packages/fushi_engine/lib',
        '../packages/fushi_server/lib',
      ])
        for (final File f in dartFilesUnder(dir))
          if (manualParse.hasMatch(codeOf(f)))
            rel(f): manualParse.allMatches(codeOf(f)).length,
    };
    expect(hits, <String, int>{
      '../packages/fushi_engine/lib/sync/kinds/host_capability.dart': 1,
    });
    for (final String path in <String>[
      'lib/src/sync/sync_peer_gap.dart',
      'lib/src/sync/sync_orchestrator/peer_gaps.part.dart',
      'lib/src/sync/sync_orchestrator/books.part.dart',
      'lib/src/sync/sync_orchestrator/local_audio.part.dart',
    ]) {
      expect(
        File(path).readAsStringSync().contains('capabilityKey'),
        isFalse,
        reason: '$path：能力位按 HostCapability 枚举读',
      );
    }
  });

  // 架构重构 B1：有专属端点的种类，路径只在登记表里写一次。host 的路由分派、app 的互联
  // client、`fushi_server sync` 都从 syncLiveEndpointPath 取。
  test('live 端点路径只写在登记表里', () {
    final List<String> paths = <String>[
      for (final SyncLiveEndpoint e in kSyncLiveEndpoints.values) e.path,
    ];
    expect(paths.length, greaterThan(8));
    final RegExp literal = RegExp(
      '(?:${paths.map(RegExp.escape).join('|')})(?![A-Za-z0-9_-])',
    );
    final Map<String, int> hits = <String, int>{
      for (final String dir in <String>['lib', '../packages/fushi_server/lib'])
        for (final File f in dartFilesUnder(dir))
          if (literal.hasMatch(codeOf(f)))
            rel(f): literal.allMatches(codeOf(f)).length,
    };
    expect(
      hits,
      isEmpty,
      reason: '端点路径取 syncLiveEndpointPath(SyncKindId.x)，不写字面量',
    );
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
