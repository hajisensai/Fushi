// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/fushi_engine/lib/**
// tests-for-changes: packages/fushi_server/lib/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/sync/kinds/sync_kind.dart';
import 'package:fushi_engine/sync/kinds/sync_plan.dart';

import '../helpers/source_corpus.dart';
import '../helpers/source_guard.dart';

/// 架构重构 B1 / B4 / B6 的结构守卫。
///
/// 1. 编排器（`sync_orchestrator.dart` 及其 part）不再自己判「这是不是互联后端」：按通道
///    分叉只来自 [SyncPlan]（登记表按通道排出的阶段序列）与对 `SyncRemoteChannel` 的穷尽
///    `switch`。
/// 2. 整个 `fushi/lib` 里对 `InterconnectSyncBackend` 的类型判定只有
///    `sync_remote_channel.dart` 的 `interconnectHostOf` 一处：手上是 `SyncRemote` 的同步
///    代码走 `SyncRemoteChannel.of` / `liveHostOf` / `fileStoreOf`，手上是
///    `RemoteBookClient` / `RemoteVideoClient` 这类远端库接口的页面代码走
///    `interconnectHostOf`。互联后端是 `SyncRemote`（鉴权 + 资产层），在类型上就不是
///    文件箱 `SyncBackend`，没有书文件夹 / 三件套那一半。
/// 3. 编排器没有绕过执行器的「测试入口」：单个种类经 `runKinds` 走同一份计划。
/// 4. 互联 client 的传输只有 `InterconnectHostChannel` 一份（按**文件内容**在整个
///    `fushi/lib` 里查，不按文件名）；能力表只有它那一份缓存；`liveLibrary` 能力位只在
///    `HostCapability` 一处解析。
///
/// 远端 JSON 只在形状边界里取值（互联 host 应答只在 `_decodeRemoteJson` 解码、结果只交给
/// `parseRemoteJson`，取值入口不交出原始 JSON）不在这里守：按已解析元素与推断类型由
/// fushi_lints 规则 `fushi_remote_json_parse` 判。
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

  /// 掩掉注释（行注释、块注释、文档注释）后的源码（守卫只看代码）。
  String codeOf(File file) => maskComments(file.readAsStringSync());

  int countIn(File file) => typeTest.allMatches(codeOf(file)).length;

  List<File> dartFilesUnder(String dir) => <File>[
    for (final FileSystemEntity e in Directory(dir).listSync(recursive: true))
      if (e is File && e.path.endsWith('.dart')) e,
  ];

  String rel(File f) => f.path.replaceAll(r'\', '/');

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

  test(
    'fushi/lib 里对 InterconnectSyncBackend 的类型判定只有 interconnectHostOf 一处',
    () {
      const Map<String, int> ledger = <String, int>{
        'lib/src/sync/sync_remote_channel.dart': 1,
      };
      final Map<String, int> actual = <String, int>{
        for (final SourceFile f in dartSourcesUnder('lib'))
          if (typeTest.allMatches(f.masked).isNotEmpty)
            f.path: typeTest.allMatches(f.masked).length,
      };
      expect(actual, ledger);
    },
  );

  // 架构重构 B1：互联后端只到「鉴权 + 资产层」这一层（SyncRemote）。此前它实现整份
  // 文件箱接口（书文件夹 / 三件套 / 内容文件 / 文件夹缓存），那一半生产里永远走不到，
  // 却让 SyncManager 之类的文件箱代码要靠运行时判断「这是不是互联」来绕开。
  test('互联后端不是文件箱：类型上没有书文件夹 / 三件套那一半', () {
    final String main = codeOf(
      File('lib/src/sync/interconnect_sync_backend.dart'),
    );
    expect(
      main.contains('abstract class _InterconnectSession extends SyncRemote'),
      isTrue,
    );
    final RegExp fileBox = RegExp(
      r'\b(?:listBooks|ensureBookFolder|listSyncFiles|getProgressFile|getStatsFile'
      r'|getAudioBookFile|updateProgressFile|updateStatsFile|updateAudioBookFile'
      r'|uploadContentFile|findContentFile|restoreCache|cachedRootFolderId'
      r'|cachedFolderIds|cacheBookFolderIds|evictFolderId|snapshotListing'
      r'|SyncFolderCache|SyncBackendFileTrioMixin|WebDavPathBackendMixin'
      r'|SyncAssetStoreDefaults|RemoteListingCapable)\b',
    );
    final Map<String, int> hits = <String, int>{
      for (final File f in <File>[
        File('lib/src/sync/interconnect_sync_backend.dart'),
        ...dartFilesUnder('lib/src/sync/interconnect_sync_backend'),
      ])
        if (fileBox.hasMatch(codeOf(f)))
          rel(f): fileBox.allMatches(codeOf(f)).length,
    };
    expect(
      hits,
      isEmpty,
      reason: '文件箱操作只在 FileStoreChannel.store（SyncBackend）上',
    );
    // 文件箱代码收不到互联后端：SyncManager 只收 SyncBackend，不再自己判通道。
    final String manager = codeOf(File('lib/src/sync/sync_manager.dart'));
    expect(manager.contains('required SyncBackend backend'), isTrue);
    expect(manager.contains('fushiServer'), isFalse);
    expect(manager.contains('Interconnect'), isFalse);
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
  //
  // 按**内容**查整个 `fushi/lib`，不按文件名：凡是碰互联凭据 / 地址 / 通道的文件
  // （`interconnect`），都不许自己造 HTTP client。按文件名圈范围时，起个别的名字、
  // 放到别的目录的互联 client 就绕过去了。
  test('碰互联的文件不自建传输：一律经 InterconnectHostChannel', () {
    final RegExp ownTransport = RegExp(
      r'\bHttpClient\(|\bcreateTrustedHttpClient\(|\bhttp\.Client\(|\bIOClient\('
      r'|\bcreatePinnedHttpClient\('
      r'|\bcreatePinnedHttpPackageClient\(|\bWebDavOps\(|\.openUrl\('
      r'|\bcreateAppHttpClient\(|\bcreateAppHttpIoClient\(',
    );
    final RegExp touchesInterconnect = RegExp(
      r'\b(?:FushiClientUrl|InterconnectHostChannel|InterconnectRoute'
      r'|InterconnectSyncBackend|InterconnectHostFanout|interconnectAuthHeaders'
      r'|getFushiClientUrls|interconnectPlaintextAllowed)\b',
    );
    // 允许自建 client 的文件 → 理由。
    const Map<String, String> allowed = <String, String>{
      'lib/src/sync/interconnect_host_channel.dart':
          '通道本体：进程级共享明文 client、钉扎 client，以及给后台 isolate / '
          '配对前探测用的单地址数据面 InterconnectRoute',
      'lib/src/sync/interconnect_host_client.dart':
          '给通道注入的钉扎 client 工厂（测试缝的生产默认值），请求仍经通道发出',
      'lib/src/sync/interconnect_peer_addresses.dart':
          '选路阶段的 /api/ping 身份探测：通道选路的前置，不带同步凭据',
      'lib/src/models/app_model.dart':
          'app 的普通出站 client（下载 / 更新检查 / 远程发音源字节），不发互联请求',
    };
    final List<SourceFile> files = <SourceFile>[
      for (final SourceFile f in dartSourcesUnder('lib'))
        if (touchesInterconnect.hasMatch(f.masked)) f,
    ];
    expect(files.length, greaterThan(60));
    final Map<String, int> hits = <String, int>{
      for (final SourceFile f in files)
        if (!allowed.containsKey(f.path) &&
            ownTransport.allMatches(f.masked).isNotEmpty)
          f.path: ownTransport.allMatches(f.masked).length,
    };
    expect(
      hits,
      isEmpty,
      reason:
          '互联请求经 InterconnectHostChannel（跨 host 用 InterconnectHostFanout）发出',
    );
    for (final String path in allowed.keys) {
      final File f = File(path);
      expect(f.existsSync(), isTrue, reason: '$path 已不存在，删掉这一行');
      expect(
        ownTransport.hasMatch(codeOf(f)),
        isTrue,
        reason: '$path 已不自建 client，删掉这一行',
      );
    }
    // 明文连接只有通道层那一个进程级共享 client：别处不再各持一个。
    final Map<String, int> plainOwners = <String, int>{
      for (final SourceFile f in files)
        if (RegExp(r'\b_ownedPlain\b|\bplainClient:').hasMatch(f.masked))
          f.path: 1,
    };
    expect(plainOwners, isEmpty, reason: '明文 client 由通道层共享池持有');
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
      for (final SourceFile f in dartSourcesUnder('lib'))
        if (RegExp(r'''['"]/api/capabilities['"]''').hasMatch(f.masked))
          f.path: RegExp(
            r'''['"]/api/capabilities['"]''',
          ).allMatches(f.masked).length,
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
      for (final SourceFile f in <SourceFile>[
        for (final String corpusRoot in const <String>[
          'lib',
          '../packages/fushi_engine/lib',
          '../packages/fushi_server/lib',
        ])
          ...dartSourcesUnder(corpusRoot),
      ])
        if (manualParse.hasMatch(f.masked))
          f.path: manualParse.allMatches(f.masked).length,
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

  // 架构重构 B1：有专属端点的种类，路径字面量全仓只写一次——写在登记表里，或写在登记表
  // 引用的那个域常量上（`kOnlineLibraryItemsPath` 这类，定义在它的协议文件里）。host 的
  // 路由分派、app 的互联 client、`fushi_server sync` 都从 syncLiveEndpointPath / 那个常量
  // 取，不再各写一份。子路径（`<端点>/candidates`）是另一条路由，不算。
  test('live 端点路径全仓只写一次', () {
    final List<String> paths = <String>[
      for (final SyncLiveEndpoint e in kSyncLiveEndpoints.values) e.path,
    ];
    expect(paths.length, greaterThan(8));
    expect(paths.toSet().length, paths.length, reason: '两个种类登记了同一条路径');
    final List<SourceFile> files = <SourceFile>[
      for (final String corpusRoot in const <String>[
        'lib',
        '../packages/fushi_engine/lib',
        '../packages/fushi_server/lib',
      ])
        ...dartSourcesUnder(corpusRoot),
    ];
    expect(files.length, greaterThan(500));
    final Map<String, List<String>> writtenIn = <String, List<String>>{
      for (final String path in paths) path: <String>[],
    };
    for (final SourceFile f in files) {
      final String code = f.masked;
      if (!code.contains('/api/')) continue;
      for (final String path in paths) {
        final RegExp literal = RegExp(
          '${RegExp.escape(path)}(?![A-Za-z0-9_/-])',
        );
        for (int n = literal.allMatches(code).length; n > 0; n--) {
          writtenIn[path]!.add(f.path);
        }
      }
    }
    for (final MapEntry<String, List<String>> e in writtenIn.entries) {
      expect(
        e.value,
        hasLength(1),
        reason:
            '${e.key}：端点路径取 syncLiveEndpointPath(SyncKindId.x)'
            '（或登记表引用的那个域常量），不另写字面量',
      );
      expect(
        e.value.single,
        startsWith('../packages/fushi_engine/lib/sync/'),
        reason: '${e.key}：路径定义在引擎的同步协议层',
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
    // 文件箱：同步根按需拉入；标签按设备分文件同步（拍板 cloud-tags）。
    final SyncPlan cloud = SyncPlan.build(
      channel: SyncChannelSemantics.fileStore,
      kinds: collectionsOnly,
    );
    expect(cloud.stageIds, <SyncStageId>[
      SyncStageId.remoteRoot,
      SyncStageId.collectionsCloud,
      SyncStageId.tagsCloud,
      SyncStageId.mediaLinksCloud,
    ]);
    expect(cloud.skipped, isEmpty);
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
