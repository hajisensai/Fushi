/// 制卡装饰链的层序声明与唯一拼装函数（架构重构 K2 修正方案 (b)）。
///
/// 此前 `ankiRepositoryProvider` / `hostMiningAnkiRepositoryProvider` / `_withSrsMining` /
/// `AppModel.hostMiningRepositoryForView` / `_hostReviewMiningRepository` / 视频页遥控制卡的
/// `_localAutoRepositionAnkiRepository` 各自手拼一条链，
/// 层序（复习层在待发队列外面、自动重排不套在复习层外面、离线已制卡缓存最里层）只写在注释里。
/// 现在层序是 [MiningChainLayer] 的枚举顺序，每种 [MiningDestination] × [MiningChainRole]
/// 该有哪几层由 [miningChainLayers] 一处给出，[assembleMiningChain] 按声明顺序从内到外包；
/// 形状由 `mining_chain_test.dart` 逐个钉住。
library;

import 'package:fushi_anki/fushi_anki.dart' show BaseAnkiRepository;
import 'package:fushi_engine/mining/mining_destination.dart';

/// 装饰链的层，**枚举顺序 = 从内到外的包装顺序**。
enum MiningChainLayer {
  /// 离线已制卡缓存（反馈 JAEwvc6Lmr）：包在本机 Anki 后端最里层——待发队列补发、自动重排
  /// 都经过它，补发进 Anki 的卡同样落进缓存；Anki 连不上时查词照样画 ✓。
  minedCache,

  /// 制卡后自动重排：包在待发队列里面，补发进去的卡同样会触发自动重排。
  autoReposition,

  /// 待发制卡队列：后端不可达 / 批量模式时把卡冻结进队列而不是丢掉，之后补发。
  pendingQueue,

  /// Fushi 复习层（最外）：复习是本机写入，不该因为 Anki 连不上被冻进队列；外面也不套自动
  /// 重排（复习出卡直接按词频名次排）。
  review,
}

/// 哪一条制卡链。
enum MiningChainRole {
  /// 本机制卡（查词 / 阅读器 / 视频）：带待发队列、跟着本机作品会话。
  local,

  /// 替别的设备 / 浏览器扩展 / 游戏串流接收端制卡：裸本机后端，不套待发队列（对端有自己的
  /// 队列，主机再排一次会让「送没送到」不确定），只按目标加复习层。
  host,

  /// 手机遥控本机视频页制卡：卡落在**本机**（不转发给已配对设备——遥控的就是这台），跟着本机
  /// 作品会话、带自动重排，但不进待发队列（失败要当场报回手机），按目标加复习层。目标由
  /// `localMiningDestinationProvider`（不转发的解析）给出，到不了 [PairedHostDestination]。
  remoteControl,
}

/// [destination] 在 [role] 这条链上的层（从内到外）。唯一的形状来源。
List<MiningChainLayer> miningChainLayers(
  MiningDestination destination,
  MiningChainRole role,
) => switch (role) {
  MiningChainRole.local => switch (destination) {
    AnkiDestination() => const <MiningChainLayer>[
      MiningChainLayer.minedCache,
      MiningChainLayer.autoReposition,
      MiningChainLayer.pendingQueue,
    ],
    ReviewDestination() => const <MiningChainLayer>[
      MiningChainLayer.minedCache,
      MiningChainLayer.autoReposition,
      MiningChainLayer.pendingQueue,
      MiningChainLayer.review,
    ],
    // 底座是转发仓库（查重与落卡都在主机），不套本机缓存与复习层；自动重排在远端仓库上
    // `supportsAutoReposition` 为 false 会自动跳过，包上只为两条链形状一致。
    PairedHostDestination() => const <MiningChainLayer>[
      MiningChainLayer.autoReposition,
      MiningChainLayer.pendingQueue,
    ],
  },
  MiningChainRole.host => switch (destination) {
    ReviewDestination() => const <MiningChainLayer>[MiningChainLayer.review],
    // 主机侧解析恒不转发（[MiningInputs.forwardToPairedHost] = false），PairedHost 到不了这里；
    // 万一到了按裸本机后端处理。
    AnkiDestination() || PairedHostDestination() => const <MiningChainLayer>[],
  },
  MiningChainRole.remoteControl => switch (destination) {
    ReviewDestination() => const <MiningChainLayer>[
      MiningChainLayer.minedCache,
      MiningChainLayer.autoReposition,
      MiningChainLayer.review,
    ],
    // 不转发的解析到不了 PairedHost；万一到了按本机 Anki 处理。
    AnkiDestination() || PairedHostDestination() => const <MiningChainLayer>[
      MiningChainLayer.minedCache,
      MiningChainLayer.autoReposition,
    ],
  },
};

/// 按 [layers]（必须是 [MiningChainLayer] 的严格递增子序列）从内到外给 [base] 包层，
/// 每层由 [wrap] 构造。
BaseAnkiRepository assembleMiningChain(
  BaseAnkiRepository base,
  List<MiningChainLayer> layers,
  BaseAnkiRepository Function(MiningChainLayer layer, BaseAnkiRepository inner)
  wrap,
) {
  BaseAnkiRepository repo = base;
  MiningChainLayer? previous;
  for (final MiningChainLayer layer in layers) {
    if (previous != null && layer.index <= previous.index) {
      throw ArgumentError.value(
        layers,
        'layers',
        'must follow the MiningChainLayer order',
      );
    }
    repo = wrap(layer, repo);
    previous = layer;
  }
  return repo;
}
