/// 同步种类登记表与同步计划的守卫（架构重构 B1 / B6）。
///
/// 1. 登记表本身：每个种类恰好一项、两条通道都表态（绑定或带原因的「不支持」）、阶段与通道
///    对得上、基础设施阶段不被种类绑定。
/// 2. host 派生：登记表里每个专属端点都能在 host 的端点表里查到路由，它声明的能力位就是
///    `liveLibrary` 分组里的成员；清单类种类（[kManifestKinds]）挂在表上，端点取自表。
/// 3. 计划：两条通道的全量阶段序列逐项钉住（重构前 `SyncOrchestrator.run()` 的语句顺序）；
///    轻量计划是全量计划的子序列；成环在构建时就报错。
library;

import 'dart:io';

import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/interconnect_module.dart';
import 'package:fushi_engine/sync/kinds/host_capability.dart';
import 'package:fushi_engine/sync/kinds/manifest_kind.dart';
import 'package:fushi_engine/sync/kinds/sync_kind.dart';
import 'package:fushi_engine/sync/kinds/sync_plan.dart';
import 'package:fushi_engine/sync/sync_manifest_codec.dart';
import 'package:test/test.dart';

import '../../support/host_test_assembly.dart';

void main() {
  group('登记表', () {
    test('每个种类恰好一项，顺序与枚举一致', () {
      expect(<SyncKindId>[
        for (final SyncKind kind in kSyncKinds) kind.id,
      ], SyncKindId.values);
      for (final SyncKindId id in SyncKindId.values) {
        expect(syncKindOf(id).id, id);
      }
    });

    test('两条通道都表态：不支持必须写明原因', () {
      for (final SyncKind kind in kSyncKinds) {
        for (final SyncChannelSemantics channel
            in SyncChannelSemantics.values) {
          switch (kind.bindingOn(channel)) {
            case SyncUnsupported(:final String reason):
              expect(
                reason.trim().length,
                greaterThan(20),
                reason: '${kind.id.name} on ${channel.name}: 原因要说清楚',
              );
            case SyncBound():
              break;
          }
        }
        expect(
          kind.liveHost is SyncBound || kind.fileStore is SyncBound,
          isTrue,
          reason: '${kind.id.name} 两条通道都不同步，就不该在表里',
        );
      }
    });

    test('每个非基础设施阶段至少被一个种类绑定，基础设施阶段不被绑定，阶段不跨通道混用', () {
      final Map<SyncStageId, Set<SyncChannelSemantics>> boundOn =
          <SyncStageId, Set<SyncChannelSemantics>>{};
      for (final SyncKind kind in kSyncKinds) {
        for (final SyncChannelSemantics channel
            in SyncChannelSemantics.values) {
          if (kind.bindingOn(channel) case SyncBound(
            :final SyncStageId stage,
          )) {
            (boundOn[stage] ??= <SyncChannelSemantics>{}).add(channel);
          }
        }
      }
      for (final SyncStageId stage in SyncStageId.values) {
        if (stage.infrastructure) {
          expect(boundOn[stage], isNull, reason: stage.name);
        } else {
          expect(boundOn[stage], isNotNull, reason: '${stage.name} 没有种类用它');
        }
      }
      // 名字带通道后缀的阶段只出现在那条通道上；不带后缀的是两条通道共用的资产层阶段。
      boundOn.forEach((SyncStageId stage, Set<SyncChannelSemantics> channels) {
        if (stage.name.endsWith('Live')) {
          expect(channels, <SyncChannelSemantics>{
            SyncChannelSemantics.liveHost,
          }, reason: stage.name);
        } else if (stage.name.endsWith('Cloud') ||
            stage == SyncStageId.fileBoxBooks) {
          expect(channels, <SyncChannelSemantics>{
            SyncChannelSemantics.fileStore,
          }, reason: stage.name);
        } else {
          expect(
            channels,
            SyncChannelSemantics.values.toSet(),
            reason: stage.name,
          );
        }
      });
    });

    test('专属端点只属于 liveHost 绑定，路径互不相同', () {
      final Set<String> paths = <String>{};
      for (final SyncKind kind in kSyncKinds) {
        if (kind.fileStore case SyncBound(:final SyncLiveEndpoint? endpoint)) {
          expect(endpoint, isNull, reason: '${kind.id.name}: 文件箱没有 host 端点');
        }
        final SyncLiveEndpoint? endpoint = kind.liveEndpoint;
        if (endpoint == null) continue;
        expect(endpoint.path, startsWith('/api/'));
        expect(paths.add(endpoint.path), isTrue, reason: endpoint.path);
      }
    });
  });

  group('能力位', () {
    test('键名互不相同', () {
      expect(
        HostCapability.wireKeys.toSet().length,
        HostCapability.values.length,
      );
    });

    test('三态：true / 键在但不是 true / 缺键、缺分组、老 host', () {
      final HostCapabilities caps = HostCapabilities.fromDecoded(
        <String, Object?>{
          kHostCapabilityGroup: <String, Object?>{
            'tags': true,
            'pdfBooks': false,
          },
        },
      );
      expect(caps.stateOf(HostCapability.tags), HostCapabilityState.supported);
      expect(caps.has(HostCapability.tags), isTrue);
      expect(
        caps.stateOf(HostCapability.pdfBooks),
        HostCapabilityState.declaredOff,
      );
      expect(
        caps.stateOf(HostCapability.mediaLinks),
        HostCapabilityState.undeclared,
      );
      expect(caps.endpointPresent, isTrue);
      for (final HostCapabilities none in <HostCapabilities>[
        HostCapabilities.fromDecoded(const <String, Object?>{}),
        HostCapabilities.fromDecoded(null),
        HostCapabilities.legacyHost,
      ]) {
        expect(
          none.stateOf(HostCapability.tags),
          HostCapabilityState.undeclared,
        );
      }
      expect(HostCapabilities.legacyHost.endpointPresent, isFalse);
    });

    test('fromDocument：读不到能力端点（null）= 老 host，读到了就按内容判', () {
      expect(HostCapabilities.fromDocument(null).endpointPresent, isFalse);
      final HostCapabilities caps = HostCapabilities.fromDocument(
        const <String, Object?>{
          kHostCapabilityGroup: <String, Object?>{'tags': true},
        },
      );
      expect(caps.endpointPresent, isTrue);
      expect(caps.has(HostCapability.tags), isTrue);
      expect(caps.has(HostCapability.mediaLinks), isFalse);
    });

    test('顶层模块声明：值非 null 才算声明；老 host / 非对象一律没声明', () {
      final HostCapabilities caps = HostCapabilities.fromDecoded(
        <String, Object?>{
          'mangaChapterProgress': <String, Object?>{'v': 1},
          'aiRelay': false,
          'gone': null,
        },
      );
      expect(caps.declaresModule('mangaChapterProgress'), isTrue);
      expect(caps.declaresModule('aiRelay'), isTrue);
      expect(caps.declaresModule('gone'), isFalse);
      expect(caps.declaresModule('missing'), isFalse);
      expect(HostCapabilities.legacyHost.declaresModule('aiRelay'), isFalse);
      expect(HostCapabilities.fromDecoded('junk').declaresModule('x'), isFalse);
    });
  });

  group('host 派生', () {
    late Directory dir;
    late FushiSyncServer server;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('fushi_sync_kind_registry_');
      server = partialSyncServer(syncDataDir: dir.path, port: 0, token: 't');
    });

    tearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    test('每个专属端点都在 host 的端点表里（不落进 WebDAV 文件树）', () {
      kSyncLiveEndpoints.forEach((SyncKindId kind, SyncLiveEndpoint endpoint) {
        expect(
          server.endpointTable.lookup(endpoint.path, 'GET'),
          isNot(isA<InterconnectRouteMiss>()),
          reason: '${kind.name}: ${endpoint.path} 在 host 上没有路由',
        );
      });
    });

    test('能力表的 liveLibrary 分组键序 = HostCapability 的声明顺序', () async {
      final Map<String, Object?> caps = await server.endpointTable.capabilities(
        tlsEnabled: true,
      );
      final Object? live = caps[kHostCapabilityGroup];
      expect(live, isA<Map<Object?, Object?>>());
      final List<Object?> keys = (live! as Map<Object?, Object?>).keys.toList();
      // 要 TLS 才声明、且没装的功能在最小装配下缺键；出现的键必须是枚举成员且保持枚举顺序。
      final List<String> wire = HostCapability.wireKeys;
      expect(keys.every(wire.contains), isTrue, reason: '$keys');
      expect(keys, <String>[
        for (final String key in wire)
          if (keys.contains(key)) key,
      ]);
    });

    test('清单类种类挂在表上、端点路径取自表、文件名前缀互不相交', () {
      final Set<SyncKindId> seen = <SyncKindId>{};
      for (final ManifestKind<CanonicalJsonManifest> kind in kManifestKinds) {
        final SyncKind entry = syncKindOf(kind.id);
        expect(identical(entry.manifest, kind), isTrue, reason: kind.fileStem);
        expect(kind.liveEndpointPath, entry.liveEndpoint!.path);
        expect(seen.add(kind.id), isTrue, reason: kind.fileStem);
        // 清单内核两条通道都跑：清单类种类没有「这条通道不同步」。
        expect(entry.liveHost, isA<SyncBound>(), reason: kind.fileStem);
        expect(entry.fileStore, isA<SyncBound>(), reason: kind.fileStem);
        for (final ManifestKind<CanonicalJsonManifest> other
            in kManifestKinds) {
          if (identical(other, kind)) continue;
          expect(
            other.isFileName(kind.fileNameFor('devA')),
            isFalse,
            reason: '${other.fileStem} misreads ${kind.fileStem}',
          );
        }
      }
      expect(seen, <SyncKindId>{
        SyncKindId.onlineLibrary,
        SyncKindId.collections,
        SyncKindId.tags,
        SyncKindId.mediaLinks,
        SyncKindId.bookFinishMarks,
        SyncKindId.noticeStates,
        SyncKindId.videoArchiveMarks,
      });
    });
  });

  group('计划', () {
    const Set<SyncToggle> allOn = <SyncToggle>{...SyncToggle.values};

    test('互联全量：阶段序列', () {
      expect(
        SyncPlan.sweep(
          channel: SyncChannelSemantics.liveHost,
          enabled: allOn,
        ).stageIds,
        <SyncStageId>[
          SyncStageId.remoteRoot,
          SyncStageId.rootSpillPrune,
          SyncStageId.serviceConfigLive,
          SyncStageId.sourceShareLive,
          SyncStageId.bookRecoveryLive,
          SyncStageId.bookContentLive,
          SyncStageId.bookProgressLive,
          SyncStageId.mangaChapterProgressLive,
          SyncStageId.dictionariesLive,
          SyncStageId.audiobookFilesLive,
          SyncStageId.videoFilesLive,
          SyncStageId.videoProgressLive,
          SyncStageId.audiobookProgressLive,
          SyncStageId.aggregateLive,
          SyncStageId.settings,
          SyncStageId.onlineLibraryLive,
          SyncStageId.collectionsLive,
          SyncStageId.tagsLive,
          SyncStageId.mediaLinksLive,
          SyncStageId.bookFinishMarksLive,
          SyncStageId.noticeStatesLive,
          SyncStageId.videoArchiveMarksLive,
          SyncStageId.videoMetadataLive,
          SyncStageId.deletionTombstonesLive,
          SyncStageId.pendingMines,
        ],
      );
    });

    test('文件箱全量：阶段序列', () {
      final SyncPlan plan = SyncPlan.sweep(
        channel: SyncChannelSemantics.fileStore,
        enabled: allOn,
      );
      expect(plan.stageIds, <SyncStageId>[
        SyncStageId.remoteRoot,
        SyncStageId.remoteListing,
        SyncStageId.rootSpillPrune,
        SyncStageId.cloudTombstoneScan,
        SyncStageId.bookRecoveryCloud,
        SyncStageId.fileBoxBooks,
        SyncStageId.dictionariesCloud,
        SyncStageId.audiobookPackagesCloud,
        SyncStageId.videoAssetsCloud,
        SyncStageId.aggregateCloud,
        SyncStageId.settings,
        SyncStageId.onlineLibraryCloud,
        SyncStageId.collectionsCloud,
        SyncStageId.tagsCloud,
        SyncStageId.mediaLinksCloud,
        SyncStageId.bookFinishMarksCloud,
        SyncStageId.noticeStatesCloud,
        SyncStageId.videoArchiveMarksCloud,
        SyncStageId.deletionTombstonesCloud,
        SyncStageId.pendingMines,
      ]);
      // 文件箱书阶段一趟替三个种类干活。
      expect(
        plan.stages
            .singleWhere(
              (SyncPlannedStage s) => s.stage == SyncStageId.fileBoxBooks,
            )
            .kinds,
        <SyncKindId>{
          SyncKindId.bookContent,
          SyncKindId.bookProgress,
          SyncKindId.audiobookProgress,
        },
      );
      // 这条通道不同步的种类都带着原因出现在 skipped 里，没有一个是静默缺失。
      expect(
        <SyncKindId>{
          for (final MapEntry<SyncKindId, SyncKindSkip> e
              in plan.skipped.entries)
            if (e.value is SyncKindUnsupportedOnChannel) e.key,
        },
        <SyncKindId>{
          SyncKindId.serviceConfig,
          SyncKindId.sourceShare,
          SyncKindId.mangaChapterProgress,
          SyncKindId.videoProgress,
          SyncKindId.videoMetadata,
        },
      );
    });

    test('开关全关：只剩没有开关的阶段，被关掉的种类记为 disabled', () {
      final SyncPlan live = SyncPlan.sweep(
        channel: SyncChannelSemantics.liveHost,
        enabled: const <SyncToggle>{},
      );
      expect(live.stageIds, isNot(contains(SyncStageId.bookContentLive)));
      expect(live.stageIds, isNot(contains(SyncStageId.aggregateLive)));
      expect(live.stageIds, isNot(contains(SyncStageId.videoFilesLive)));
      // 视频断点不依赖视频文件阶段在不在计划里。
      expect(live.stageIds, contains(SyncStageId.videoProgressLive));
      expect(live.skipped[SyncKindId.aggregate], isA<SyncKindDisabled>());
      // 任一开关打开即放行。
      expect(
        SyncPlan.sweep(
          channel: SyncChannelSemantics.liveHost,
          enabled: const <SyncToggle>{SyncToggle.mangaFiles},
        ).stageIds,
        contains(SyncStageId.bookContentLive),
      );
      // 云通道收藏独立放行聚合（BUG-2421：不再绑死统计开关）。
      expect(
        SyncPlan.sweep(
          channel: SyncChannelSemantics.fileStore,
          enabled: const <SyncToggle>{SyncToggle.favorites},
        ).stageIds,
        contains(SyncStageId.aggregateCloud),
      );
    });

    test('只随显式动作跑的种类不进全量', () {
      for (final SyncChannelSemantics channel in SyncChannelSemantics.values) {
        final List<SyncStageId> ids = SyncPlan.sweep(
          channel: channel,
          enabled: allOn,
        ).stageIds;
        expect(ids, isNot(contains(SyncStageId.fonts)));
        expect(ids, isNot(contains(SyncStageId.localAudioLive)));
        expect(ids, isNot(contains(SyncStageId.localAudioCloud)));
      }
    });

    test('轻量计划：基础设施阶段按需拉入，且是全量计划（并上显式种类）的子序列', () {
      List<SyncStageId> plan(
        SyncChannelSemantics channel,
        Set<SyncKindId> kinds,
      ) => SyncPlan.build(channel: channel, kinds: kinds).stageIds;

      const Set<SyncKindId> collections = <SyncKindId>{
        SyncKindId.collections,
        SyncKindId.tags,
        SyncKindId.mediaLinks,
      };
      expect(plan(SyncChannelSemantics.liveHost, collections), <SyncStageId>[
        SyncStageId.collectionsLive,
        SyncStageId.tagsLive,
        SyncStageId.mediaLinksLive,
      ]);
      // 云路径的命名空间依赖同步根已解析。
      expect(plan(SyncChannelSemantics.fileStore, collections), <SyncStageId>[
        SyncStageId.remoteRoot,
        SyncStageId.collectionsCloud,
        SyncStageId.tagsCloud,
        SyncStageId.mediaLinksCloud,
      ]);
      // 显式动作不看开关。
      expect(
        plan(SyncChannelSemantics.liveHost, <SyncKindId>{
          SyncKindId.dictionaries,
        }),
        <SyncStageId>[SyncStageId.dictionariesLive],
      );
      expect(
        plan(SyncChannelSemantics.fileStore, <SyncKindId>{
          SyncKindId.dictionaries,
        }),
        <SyncStageId>[SyncStageId.remoteRoot, SyncStageId.dictionariesCloud],
      );
      // 字体两条通道都走同步根下的命名空间。
      for (final SyncChannelSemantics channel in SyncChannelSemantics.values) {
        expect(plan(channel, <SyncKindId>{SyncKindId.fonts}), <SyncStageId>[
          SyncStageId.remoteRoot,
          SyncStageId.fonts,
        ]);
      }

      // 任意子选集排出来的顺序，都与「全部种类」那份计划里的相对顺序一致。
      for (final SyncChannelSemantics channel in SyncChannelSemantics.values) {
        final List<SyncStageId> full = plan(channel, SyncKindId.values.toSet());
        for (final SyncKindId a in SyncKindId.values) {
          for (final SyncKindId b in SyncKindId.values) {
            final List<SyncStageId> light = plan(channel, <SyncKindId>{a, b});
            int cursor = -1;
            for (final SyncStageId stage in light) {
              final int at = full.indexOf(stage);
              expect(at, greaterThan(cursor), reason: '$channel $a $b: $light');
              cursor = at;
            }
          }
        }
      }
    });

    test('依赖成环：构建时报错并点名', () {
      const List<SyncKind> cyclic = <SyncKind>[
        SyncKind(
          SyncKindId.collections,
          dependsOn: <SyncKindId>{SyncKindId.tags},
          liveHost: SyncBound(SyncStageId.collectionsLive),
          fileStore: SyncUnsupported('test table: live host only, not synced'),
        ),
        SyncKind(
          SyncKindId.tags,
          dependsOn: <SyncKindId>{SyncKindId.collections},
          liveHost: SyncBound(SyncStageId.tagsLive),
          fileStore: SyncUnsupported('test table: live host only, not synced'),
        ),
      ];
      expect(
        () => SyncPlan.build(
          channel: SyncChannelSemantics.liveHost,
          kinds: <SyncKindId>{SyncKindId.collections, SyncKindId.tags},
          table: cyclic,
        ),
        throwsA(
          isA<SyncPlanError>().having(
            (SyncPlanError e) => e.message,
            'message',
            allOf(contains('collectionsLive'), contains('tagsLive')),
          ),
        ),
      );
    });

    test('必需的产物没有阶段产出：构建时报错并点名', () {
      // 换一份数据流：合集阶段要一个谁都不产出的产物（基础设施阶段也不产出）。
      SyncStageFlow flowOf(SyncStageId stage) => switch (stage) {
        SyncStageId.collectionsLive => const SyncStageFlow(
          requires: <SyncProduct>{SyncProduct.hostVideoList},
        ),
        SyncStageId.videoFilesLive => const SyncStageFlow(),
        _ => stage.flow,
      };
      expect(
        () => SyncPlan.build(
          channel: SyncChannelSemantics.liveHost,
          kinds: <SyncKindId>{SyncKindId.collections},
          flowOf: flowOf,
        ),
        throwsA(
          isA<SyncPlanError>().having(
            (SyncPlanError e) => e.message,
            'message',
            allOf(
              contains('collectionsLive'),
              contains('requires hostVideoList'),
            ),
          ),
        ),
      );
    });

    test('必需的产物由基础设施阶段产出：按需拉入并排在前面', () {
      SyncStageFlow flowOf(SyncStageId stage) => switch (stage) {
        SyncStageId.collectionsLive => const SyncStageFlow(
          requires: <SyncProduct>{SyncProduct.remoteListing},
        ),
        _ => stage.flow,
      };
      expect(
        SyncPlan.build(
          channel: SyncChannelSemantics.liveHost,
          kinds: <SyncKindId>{SyncKindId.collections},
          flowOf: flowOf,
        ).stageIds,
        <SyncStageId>[
          SyncStageId.remoteRoot,
          SyncStageId.remoteListing,
          SyncStageId.collectionsLive,
        ],
      );
    });

    test('uses 的产物由种类阶段产出、那个种类没进计划：不拉入，照跑', () {
      // 生产声明：视频进度 uses 视频文件阶段产出的 host 视频清单。
      expect(SyncStageId.videoProgressLive.uses, <SyncProduct>{
        SyncProduct.hostVideoList,
      });
      expect(
        SyncPlan.build(
          channel: SyncChannelSemantics.liveHost,
          kinds: <SyncKindId>{SyncKindId.videoProgress},
        ).stageIds,
        <SyncStageId>[SyncStageId.videoProgressLive],
      );
    });

    test('同一个产物有两个产出者：构建时报错并点名', () {
      SyncStageFlow flowOf(SyncStageId stage) => switch (stage) {
        SyncStageId.collectionsLive ||
        SyncStageId.tagsLive => const SyncStageFlow(
          produces: <SyncProduct>{SyncProduct.hostVideoList},
        ),
        _ => stage.flow,
      };
      expect(
        () => SyncPlan.build(
          channel: SyncChannelSemantics.liveHost,
          kinds: <SyncKindId>{SyncKindId.collections, SyncKindId.tags},
          flowOf: flowOf,
        ),
        throwsA(
          isA<SyncPlanError>().having(
            (SyncPlanError e) => e.message,
            'message',
            allOf(
              contains('hostVideoList is produced by more than one stage'),
              contains('collectionsLive'),
              contains('tagsLive'),
            ),
          ),
        ),
      );
    });

    test('通道专属依赖（after）只在那条通道生效', () {
      // 有声书断点在互联上排在有声书文件之后；文件箱上两者没有这层先后（断点随书那一趟走，
      // 有声书包反过来要用书阶段的列举产物）。
      final List<SyncStageId> live = SyncPlan.sweep(
        channel: SyncChannelSemantics.liveHost,
        enabled: allOn,
      ).stageIds;
      expect(
        live.indexOf(SyncStageId.audiobookFilesLive),
        lessThan(live.indexOf(SyncStageId.audiobookProgressLive)),
      );
      final List<SyncStageId> cloud = SyncPlan.sweep(
        channel: SyncChannelSemantics.fileStore,
        enabled: allOn,
      ).stageIds;
      expect(
        cloud.indexOf(SyncStageId.fileBoxBooks),
        lessThan(cloud.indexOf(SyncStageId.audiobookPackagesCloud)),
      );
    });
  });
}
