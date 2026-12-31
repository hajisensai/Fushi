/// 远程复习的代际协商（docs/specs/2026-11-11-srs-generation-break.md；G7–G11 总规划 §1.8、拍板 D31；
/// docs/specs/2026-11-01-srs-remote-review-design.md §3「线格式的代」）。
///
/// 远程复习的线格式换过两次代，两端先按 `GET /api/capabilities` 判定对方的代，对不上就明确提示该升级哪一边，
/// 不把对不上的主机悄悄滤掉，也不连上去再静默失败：
/// - V1（协议 3 及以前）：搬物化输入，客户端用同一个内核重算视图。端点前缀 `/api/srs/remote/`。
/// - V2 第 4 代（复习库换到协议 4 时）：搬内核 `entity_views` 的原料加每实体版本标签，客户端仍自己物化。端点前缀
///   `/api/srs/remote2/`，请求体带 `g: 4`。
/// - V2 第 5 代（2026-11-29 架构重构 K1 / K3，本构建）：实体搬内核读命令算好的视图（`SrsKernelView`），握手回报主机
///   支持的操作集合（`ops`），客户端不再物化、不再有「老主机只有哪些操作」的退路。前缀不变，请求体带 `g: 5`，
///   主机另在能力位里声明自己的线格式代号（[kSrsRemoteWireGenerationCapability]）。
///
/// 新旧互拒的方向：
/// - 新客户端 → V1 主机 / 第 4 代主机：探测判 [SrsRemoteHostCompat.hostNeedsUpgrade]，界面标「主机需要升级」，不发
///   调用；绕过探测直接调，V1 主机不认前缀（404，客户端报成 [SrsRemoteStoreError.upgradeRequired]），第 4 代主机
///   按代号回 426。
/// - 旧客户端 → 本代主机：V1 请求一律 426（[kSrsRemoteV1RefusedOnGen4]）；第 4 代请求（`g: 4`）按代号 426
///   （[srsRemoteGenerationError]）。旧客户端都认得这个机读码。
/// - 主机比本机新（声明的代号更大）：[SrsRemoteHostCompat.clientNeedsUpgrade]。
///
/// 不依赖 Flutter：app 与无头服务端共用。
library;

import 'package:fushi_engine/srs/srs_remote_store.dart'
    show SrsRemoteStoreError, kSrsRemoteStoreCapability;

/// 协议 4 起的主机在 `GET /api/capabilities` 声明的能力位：它的远程复习走 V2 端点。
///
/// 按拍板 D31，这样的主机同时保留 [kSrsRemoteStoreCapability]（V1）当拒绝桩：V1 客户端照旧探到 V1、发请求，
/// 主机一律回 426 [SrsRemoteStoreError.upgradeRequired]，旧客户端因此能显示出机读码，而不是看不到主机。
const String kSrsRemoteStoreCapabilityV2 = 'srsRemoteStoreV2';

/// 主机在 `GET /api/capabilities` 声明的线格式代号（整数，[kSrsRemoteWireGeneration]）。第 4 代主机没有这个键：
/// 声明了 V2 而没有它 = 第 4 代。
const String kSrsRemoteWireGenerationCapability = 'srsRemoteStoreWire';

/// V2 端点前缀（`POST <前缀>call`、`GET <前缀>media/<名字>`）。换前缀而不是沿用 V1 的：V1 主机不认这个前缀，
/// 收到 V2 请求走 404，不会把它当成 V1 请求来答。
const String kSrsRemoteStoreV2PathPrefix = '/api/srs/remote2/';

/// 请求体里线格式代号的键。
const String kSrsRemoteGenerationKey = 'g';

/// 本构建说的线格式代号（请求体的 `g`、能力位 [kSrsRemoteWireGenerationCapability] 的值）。
const int kSrsRemoteWireGeneration = 5;

/// V2 调用的端点（`POST`，请求体见 [srsRemoteCallBody]）。
const String kSrsRemoteCallPath = '${kSrsRemoteStoreV2PathPrefix}call';

/// 远程永久删除「已删除的笔记」的专用端点（拍板 design-srs-remote-purge 选 c），不在操作表里：`GET` 问这台设备有没有
/// 授权，`POST` 清除。门与授权见 `SrsRemoteStoreService.purge`。
const String kSrsRemotePurgePath = '${kSrsRemoteStoreV2PathPrefix}purge';

/// 一次 V2 调用的请求体：[fields]（`op` / `args` / `profile` / `request` / `col` / `tz`）补上本构建的线格式代号
/// （[kSrsRemoteGenerationKey] = [kSrsRemoteWireGeneration]）。
///
/// 客户端（`srs_remote_store_client.dart`）与测试夹具（`packages/fushi_engine/test/srs/support/srs_remote_wire.dart`）
/// 都只经这一处构造请求体：换代只改 [kSrsRemoteWireGeneration]，不会留下一处手写的请求体还落在旧代上。代号不由调用方
/// 给——[fields] 里带了代号键就抛 [ArgumentError]（模拟旧客户端走测试夹具里明确的旧端构造）。
Map<String, Object?> srsRemoteCallBody(Map<String, Object?> fields) {
  if (fields.containsKey(kSrsRemoteGenerationKey)) {
    throw ArgumentError.value(
      fields[kSrsRemoteGenerationKey],
      kSrsRemoteGenerationKey,
      '线格式代号只取本构建的 kSrsRemoteWireGeneration',
    );
  }
  return <String, Object?>{
    ...fields,
    kSrsRemoteGenerationKey: kSrsRemoteWireGeneration,
  };
}

/// 一台主机按能力位判定出的远程复习代。
enum SrsRemoteHostGeneration {
  /// 没有声明远程复习（复习模块没开、或主机太旧没有这个功能）。
  none,

  /// 只声明 V1：协议 3 的主机。
  v1Only,

  /// 声明了 V2，线格式代号比本构建旧（第 4 代：没有代号键）。
  v2Older,

  /// 声明了 V2，线格式代号与本构建相同（它可能同时声明 V1，那只是拒绝桩）。
  v2,

  /// 声明了 V2，线格式代号比本构建新。
  v2Newer,
}

/// 按 `GET /api/capabilities` 的回包判定主机的代：声明了 V2 就按线格式代号（[kSrsRemoteWireGenerationCapability]，
/// 只认整数；没有 / 不是整数 = 第 4 代）与本构建的比，只声明 V1 是 [SrsRemoteHostGeneration.v1Only]，都没有是
/// [SrsRemoteHostGeneration.none]。能力位只认字面 `true`（与 `declaresCapability` 同一口径）。
SrsRemoteHostGeneration srsRemoteHostGenerationOf(
  Map<Object?, Object?> capabilities,
) {
  if (capabilities[kSrsRemoteStoreCapabilityV2] == true) {
    final Object? wire = capabilities[kSrsRemoteWireGenerationCapability];
    if (wire is! int || wire < kSrsRemoteWireGeneration) {
      return SrsRemoteHostGeneration.v2Older;
    }
    return wire == kSrsRemoteWireGeneration
        ? SrsRemoteHostGeneration.v2
        : SrsRemoteHostGeneration.v2Newer;
  }
  if (capabilities[kSrsRemoteStoreCapability] == true) {
    return SrsRemoteHostGeneration.v1Only;
  }
  return SrsRemoteHostGeneration.none;
}

/// 本机与一台主机的远程复习能不能接上。
enum SrsRemoteHostCompat {
  /// 主机没有远程复习：不列。
  unavailable,

  /// 两边说同一代线格式：正常连。
  ready,

  /// 主机比本机旧：列出来，标「主机需要升级」，不发调用。
  hostNeedsUpgrade,

  /// 本机比主机旧：列出来，标「本机需要升级」，不发调用（连过去也只会拿到 426
  /// [SrsRemoteStoreError.upgradeRequired]）。
  clientNeedsUpgrade,
}

/// [host] 这一代的主机与本机这个构建（V2 第 [kSrsRemoteWireGeneration] 代，客户端没有别的线格式实现）能不能接上。
SrsRemoteHostCompat srsRemoteHostCompat(SrsRemoteHostGeneration host) =>
    switch (host) {
      SrsRemoteHostGeneration.none => SrsRemoteHostCompat.unavailable,
      SrsRemoteHostGeneration.v1Only ||
      SrsRemoteHostGeneration.v2Older => SrsRemoteHostCompat.hostNeedsUpgrade,
      SrsRemoteHostGeneration.v2 => SrsRemoteHostCompat.ready,
      SrsRemoteHostGeneration.v2Newer => SrsRemoteHostCompat.clientNeedsUpgrade,
    };

/// 主机收到一份 V2 请求体时对代号的判定：[g] 不是 [kSrsRemoteWireGeneration] 就回 426
/// [SrsRemoteStoreError.upgradeRequired]（缺键、类型不对（含 `5.0`）、别的代——第 4 代的旧客户端——一律如此）；
/// 对得上返回 null。
SrsRemoteStoreError? srsRemoteGenerationError(Object? g) =>
    g is int && g == kSrsRemoteWireGeneration
    ? null
    : const SrsRemoteStoreError(426, SrsRemoteStoreError.upgradeRequired);

/// 协议 4 起的主机对 V1 端点（[kSrsRemoteStorePathPrefix] 下的一切请求）的统一回答：426
/// [SrsRemoteStoreError.upgradeRequired]，不碰库。
const SrsRemoteStoreError kSrsRemoteV1RefusedOnGen4 = SrsRemoteStoreError(
  426,
  SrsRemoteStoreError.upgradeRequired,
);
