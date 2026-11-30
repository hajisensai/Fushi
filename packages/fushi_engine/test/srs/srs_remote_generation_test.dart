import 'package:fushi_engine/srs/srs_remote_generation.dart';
import 'package:fushi_engine/srs/srs_remote_store.dart';
import 'package:test/test.dart';

void main() {
  group('主机的代按能力位判定', () {
    test('只认字面 true；声明了 V2 再按线格式代号分（V1 拒绝桩不影响）', () {
      expect(
        srsRemoteHostGenerationOf(const <Object?, Object?>{}),
        SrsRemoteHostGeneration.none,
      );
      expect(
        srsRemoteHostGenerationOf(const <Object?, Object?>{
          kSrsRemoteStoreCapability: 'true',
          kSrsRemoteStoreCapabilityV2: 1,
        }),
        SrsRemoteHostGeneration.none,
      );
      expect(
        srsRemoteHostGenerationOf(const <Object?, Object?>{
          kSrsRemoteStoreCapability: true,
        }),
        SrsRemoteHostGeneration.v1Only,
      );
      // 声明了 V2 而没有线格式代号键：第 4 代主机（那一代没有这个键）。代号只认整数。
      for (final Object? wire in <Object?>[null, 4, '5', 5.5, true]) {
        expect(
          srsRemoteHostGenerationOf(<Object?, Object?>{
            kSrsRemoteStoreCapability: true,
            kSrsRemoteStoreCapabilityV2: true,
            kSrsRemoteWireGenerationCapability: ?wire,
          }),
          SrsRemoteHostGeneration.v2Older,
          reason: '$wire',
        );
      }
      expect(
        srsRemoteHostGenerationOf(const <Object?, Object?>{
          kSrsRemoteStoreCapability: true,
          kSrsRemoteStoreCapabilityV2: true,
          kSrsRemoteWireGenerationCapability: kSrsRemoteWireGeneration,
        }),
        SrsRemoteHostGeneration.v2,
      );
      expect(
        srsRemoteHostGenerationOf(const <Object?, Object?>{
          kSrsRemoteStoreCapabilityV2: true,
          kSrsRemoteWireGenerationCapability: kSrsRemoteWireGeneration,
        }),
        SrsRemoteHostGeneration.v2,
      );
      expect(
        srsRemoteHostGenerationOf(const <Object?, Object?>{
          kSrsRemoteStoreCapabilityV2: true,
          kSrsRemoteWireGenerationCapability: kSrsRemoteWireGeneration + 1,
        }),
        SrsRemoteHostGeneration.v2Newer,
      );
      // 代号键单独出现（没声明 V2）不算远程复习主机。
      expect(
        srsRemoteHostGenerationOf(const <Object?, Object?>{
          kSrsRemoteWireGenerationCapability: kSrsRemoteWireGeneration,
        }),
        SrsRemoteHostGeneration.none,
      );
    });

    test('能力位与前缀的字面值（线上契约，改了旧版本就认不出）', () {
      expect(kSrsRemoteStoreCapability, 'srsRemoteStoreV1');
      expect(kSrsRemoteStoreCapabilityV2, 'srsRemoteStoreV2');
      expect(kSrsRemoteStoreV2PathPrefix, '/api/srs/remote2/');
      expect(kSrsRemoteGenerationKey, 'g');
      expect(kSrsRemoteWireGenerationCapability, 'srsRemoteStoreWire');
      // 换代 = 改这个数（同时改线格式金样，srs_collection_ops_test.dart）。第 4 代搬 entity_views 原料、
      // 握手不回报操作集合；第 5 代搬内核视图、握手必带 ops。
      expect(kSrsRemoteWireGeneration, 5);
      // 路由按 startsWith 分派：V2 前缀不能落进 V1 前缀，旧主机才会对 V2 请求回 404。
      expect(
        kSrsRemoteStoreV2PathPrefix.startsWith(kSrsRemoteStorePathPrefix),
        isFalse,
      );
      expect(
        kSrsRemoteStorePathPrefix.startsWith(kSrsRemoteStoreV2PathPrefix),
        isFalse,
      );
    });
  });

  group('主机代 × 本机（V2 第 5 代）的配对', () {
    test('V1 主机与第 4 代主机都判「主机需要升级」，同代照常连，更新的判「本机需要升级」，没有远程复习的不列', () {
      const Map<SrsRemoteHostGeneration, SrsRemoteHostCompat>
      want = <SrsRemoteHostGeneration, SrsRemoteHostCompat>{
        SrsRemoteHostGeneration.none: SrsRemoteHostCompat.unavailable,
        SrsRemoteHostGeneration.v1Only: SrsRemoteHostCompat.hostNeedsUpgrade,
        SrsRemoteHostGeneration.v2Older: SrsRemoteHostCompat.hostNeedsUpgrade,
        SrsRemoteHostGeneration.v2: SrsRemoteHostCompat.ready,
        SrsRemoteHostGeneration.v2Newer: SrsRemoteHostCompat.clientNeedsUpgrade,
      };
      expect(want.keys.toSet(), SrsRemoteHostGeneration.values.toSet());
      for (final SrsRemoteHostGeneration host
          in SrsRemoteHostGeneration.values) {
        expect(srsRemoteHostCompat(host), want[host], reason: '$host');
      }
    });
  });

  group('请求体只有一处构造', () {
    test('srsRemoteCallBody 补本构建的代号；调用方不能自带代号', () {
      expect(kSrsRemoteCallPath, '/api/srs/remote2/call');
      expect(
        srsRemoteCallBody(const <String, Object?>{'op': 'hello'}),
        <String, Object?>{'op': 'hello', kSrsRemoteGenerationKey: 5},
      );
      for (final Object? g in <Object?>[null, 4, 5]) {
        expect(
          () => srsRemoteCallBody(<String, Object?>{
            'op': 'hello',
            kSrsRemoteGenerationKey: g,
          }),
          throwsArgumentError,
          reason: 'g = $g',
        );
      }
      // 主机按同一个代号收：本构建构造的请求体过得了代号闸。
      expect(
        srsRemoteGenerationError(
          srsRemoteCallBody(const <String, Object?>{})[kSrsRemoteGenerationKey],
        ),
        isNull,
      );
    });
  });

  group('机读码', () {
    test('字面值与 HTTP 状态', () {
      expect(SrsRemoteStoreError.upgradeRequired, 'upgrade_required');
      expect(SrsRemoteStoreError.migrating, 'migrating');
      expect(SrsRemoteStoreError.migrationFailed, 'migration_failed');
      expect(kSrsRemoteV1RefusedOnGen4.status, 426);
      expect(
        kSrsRemoteV1RefusedOnGen4.code,
        SrsRemoteStoreError.upgradeRequired,
      );
    });

    test('V2 请求体的代号：只有本代（5）放行，其余（含第 4 代的旧客户端）一律 426 upgrade_required', () {
      expect(srsRemoteGenerationError(5), isNull);
      for (final Object? g in <Object?>[null, 3, 4, 6, '5', 5.0, -1]) {
        final SrsRemoteStoreError? e = srsRemoteGenerationError(g);
        expect(e, isNotNull, reason: '$g');
        expect((e!.status, e.code), (426, SrsRemoteStoreError.upgradeRequired));
      }
    });
  });
}
