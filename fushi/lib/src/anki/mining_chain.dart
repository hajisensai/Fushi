/// 制卡装饰链的层序声明与唯一拼装处（架构重构 K2 修正方案 (b)）。
///
/// 此前 `ankiRepositoryProvider` / `hostMiningAnkiRepositoryProvider` / `_withSrsMining` /
/// `SyncHostAssembly.hostMiningRepositoryForView` / `_hostReviewMiningRepository` / 视频页遥控制卡的
/// `_localAutoRepositionAnkiRepository` / 来源回看的「iOS AnkiMobile 外包一层互联转发」各自手拼
/// 一条链，层序（复习层在待发队列外面、自动重排不套在复习层外面、离线已制卡缓存最里层）只写在
/// 注释里，「卡落在哪」还要靠剥装饰器去猜。现在：
///
/// - 底座（本机后端 / 互联转发）由 [miningChainBase] 按目标给出；
/// - 层序是 [MiningChainLayer] 的枚举顺序，每种 [MiningDestination] × [MiningChainRole] 该有
///   哪几层由 [miningChainLayers] 一处给出；
/// - [buildMiningChain] 是**唯一**实例化装饰层与转发底座的地方：五个类的构造器都要一张
///   [MiningChainLicense]，它只能在本库里造出来（测试经 [MiningChainLicense.forTesting]），
///   别处手拼链编译期就过不去（`.new` tear-off、typedef 别名同样要许可）。
///
/// 形状由 `mining_chain_test.dart` 逐个钉住。
library;

import 'package:fushi_anki/fushi_anki.dart' show BaseAnkiRepository;
import 'package:fushi_core/fushi_core.dart' show ContractError, InvariantError;
import 'package:fushi_engine/mining/mining_destination.dart';
import 'package:meta/meta.dart' show visibleForTesting;

import 'package:fushi/src/anki/anki_auto_reposition.dart'
    show AnkiAutoRepositionScheduler;
import 'package:fushi/src/anki/auto_reposition_anki_repository.dart';
import 'package:fushi/src/anki/mined_expression_cache.dart';
import 'package:fushi/src/anki/mining_loudness.dart';
import 'package:fushi/src/anki/mining_sentence_tts_repository.dart';
import 'package:fushi/src/anki/mining_destination_choice_anki_repository.dart';
import 'package:fushi/src/anki/pending_mining/pending_mine_store.dart';
import 'package:fushi/src/anki/pending_mining/pending_mining_anki_repository.dart';
import 'package:fushi/src/anki/remote_mining_anki_repository.dart';
import 'package:fushi/src/srs/srs_mining.dart';
import 'package:fushi/src/sync/fushi_remote_mining_client.dart'
    show RemoteMineSender;

/// 装饰层 / 转发底座的构造许可。
///
/// [MinedExpressionCacheAnkiRepository]、[AutoRepositionAnkiRepository]、
/// [PendingMiningAnkiRepository]、[SrsMiningAnkiRepository]、[RemoteMiningAnkiRepository]、
/// [MiningDestinationChoiceAnkiRepository] 的构造器都要它；生产代码只能经 [buildMiningChain] 拿到这些对象。
final class MiningChainLicense {
  const MiningChainLicense._();

  /// 单测直接构造单个装饰层用。生产代码引用它 analyzer 报
  /// `invalid_use_of_visible_for_testing_member`（`flutter analyze` 判红）。
  @visibleForTesting
  static const MiningChainLicense forTesting = MiningChainLicense._();
}

const MiningChainLicense _license = MiningChainLicense._();

/// 装饰链的层，**枚举顺序 = 从内到外的包装顺序**。
enum MiningChainLayer {
  /// 离线已制卡缓存（反馈 JAEwvc6Lmr）：包在本机 Anki 后端最里层——待发队列补发、自动重排
  /// 都经过它，补发进 Anki 的卡同样落进缓存；Anki 连不上时查词照样画 ✓。
  minedCache,

  /// 制卡后自动重排：包在待发队列里面，补发进去的卡同样会触发自动重排。
  autoReposition,

  /// 待发制卡队列：后端不可达 / 批量模式时把卡冻结进队列而不是丢掉，之后补发。
  pendingQueue,

  /// Fushi 复习层：复习是本机写入，不该因为 Anki 连不上被冻进队列；外面也不套自动
  /// 重排（复习的自动重排是独立开关，挂在写入执行方上，见 `srs_auto_reposition.dart`）。
  review,

  /// 制卡去向选择层（最外，拍板台 pr5045a）：只在本机制卡链、去向待选
  /// （[ChoicePendingDestination]）时出现。本机没有 Anki 时先问用户去向，再按选好的去向
  /// 重新取链落卡（[MiningDestinationChoiceAnkiRepository]）。
  destinationChoice,
}

/// 哪一条制卡链。
enum MiningChainRole {
  /// 本机制卡（查词 / 阅读器 / 视频）：带待发队列、跟着本机作品会话。
  local,

  /// 替浏览器扩展（`/api/mine`）/ 游戏串流接收端等**无本地制卡链的对端**制卡：裸本机后端，
  /// 不套待发队列（对端有自己的队列，主机再排一次会让「送没送到」不确定），只按目标加复习层，
  /// 并走媒体制备（例句 TTS 兜底 + 响度统一）。
  host,

  /// 替已配对 Fushi 设备落转发卡（`/api/mine/forward`）：底座与层同 [host]，但来源设备已在
  /// 自己的 [local] 链上完成例句 TTS 与响度统一，主机跳过媒体制备，避免重复合成与二次重编码。
  forwarded,

  /// 手机遥控本机视频页制卡：卡落在**本机**（不转发给已配对设备——遥控的就是这台），跟着本机
  /// 作品会话、带自动重排，但不进待发队列（失败要当场报回手机），按目标加复习层。目标由
  /// `localMiningDestinationProvider`（不转发的解析）给出，到不了 [PairedHostDestination]。
  remoteControl,

  /// 卡片来源回看（读 / 比对 / 回写出处笔记，不制新卡）：只要「出处笔记住在哪」那一层。
  /// 目标是复习 → 本机复习层（复习里没有再问底座）；底座是本机后端，后端读不了出处笔记
  /// （AnkiMobile）时改由已配对设备代读写（[miningChainBase]）；目标是已配对设备 → 转发。
  /// 某条出处笔记在哪台设备读到由读回的句柄自己带着（[AnkiSourceNote.location]）。
  sourceReview,
}

/// 链的底座。
enum MiningChainBase {
  /// 本机后端（AnkiConnect / AnkiDroid / AnkiMobile，按平台编译期选择）。
  localBackend,

  /// 互联转发（[RemoteMiningAnkiRepository]）：查重 / 落卡 / 出处笔记都在已配对的主机上，配置类
  /// 方法仍委派本机后端。
  pairedHost,
}

/// [destination] 在 [role] 这条链上的底座。唯一的「卡 / 出处笔记落在哪台设备」判据。
///
/// [localBackendReadsSourceNotes]：本机后端的 [BaseAnkiRepository.supportsSourceNotes]，只有
/// [MiningChainRole.sourceReview] 看它。
MiningChainBase miningChainBase(
  MiningDestination destination,
  MiningChainRole role, {
  required bool localBackendReadsSourceNotes,
}) => switch (role) {
  MiningChainRole.local => switch (destination) {
    PairedHostDestination() => MiningChainBase.pairedHost,
    AnkiDestination() ||
    ReviewDestination() ||
    ChoicePendingDestination() => MiningChainBase.localBackend,
  },
  // 替对端制卡与遥控本机制卡的目标解析恒不转发；万一到了 PairedHost 也按本机处理。
  MiningChainRole.host ||
  MiningChainRole.forwarded ||
  MiningChainRole.remoteControl => MiningChainBase.localBackend,
  // 复习目标的底座同样要能读出处笔记：复习层在复习里找不到时回退底座（切换前制进 Anki 的
  // 卡），本机后端读不了（AnkiMobile）就由已配对设备代读写，复习层仍包在外面。
  MiningChainRole.sourceReview => switch (destination) {
    PairedHostDestination() => MiningChainBase.pairedHost,
    // 来源回看不制新卡、不问去向：按选之前照旧落卡的那个本机去向找出处笔记。
    ChoicePendingDestination(:final MiningDestination fallback) =>
      miningChainBase(
        fallback,
        role,
        localBackendReadsSourceNotes: localBackendReadsSourceNotes,
      ),
    AnkiDestination() || ReviewDestination() =>
      localBackendReadsSourceNotes
          ? MiningChainBase.localBackend
          : MiningChainBase.pairedHost,
  },
};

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
    // 去向待选：本机有 Anki 时照 fallback 落卡，最外再套去向选择层。
    ChoicePendingDestination(:final MiningDestination fallback) =>
      <MiningChainLayer>[
        ...miningChainLayers(fallback, role),
        MiningChainLayer.destinationChoice,
      ],
  },
  MiningChainRole.host || MiningChainRole.forwarded => switch (destination) {
    ReviewDestination() => const <MiningChainLayer>[MiningChainLayer.review],
    // 主机侧解析恒不转发（[MiningInputs.forwardToPairedHost] = false），PairedHost 到不了这里；
    // 万一到了按裸本机后端处理。
    AnkiDestination() || PairedHostDestination() => const <MiningChainLayer>[],
    // 主机侧解析（[MiningInputs.landingHere]）不待选；万一到了按 fallback 处理，不问。
    ChoicePendingDestination(:final MiningDestination fallback) =>
      miningChainLayers(fallback, role),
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
    // 遥控本机制卡的解析（[MiningInputs.landingHere]）不待选；万一到了按 fallback 处理。
    ChoicePendingDestination(:final MiningDestination fallback) =>
      miningChainLayers(fallback, role),
  },
  // 来源回看不制新卡：缓存 / 自动重排 / 待发队列都管不到出处笔记，只留决定「出处笔记在哪」的
  // 复习层。出处笔记读在哪台设备由读回的句柄带着（[AnkiSourceNote.location]），续草稿绑主机
  // 走整条链的 `bindSourcePeer`（装饰层透传），不看最外层类型。
  MiningChainRole.sourceReview => switch (destination) {
    ReviewDestination() => const <MiningChainLayer>[MiningChainLayer.review],
    AnkiDestination() || PairedHostDestination() => const <MiningChainLayer>[],
    ChoicePendingDestination(:final MiningDestination fallback) =>
      miningChainLayers(fallback, role),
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
      // 层序由 [miningChainLayers] 派生；传进乱序的是调用方违约。
      throw ContractError.value(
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

/// 复习层（[SrsMiningAnkiRepository]）的依赖。
final class ReviewLayerDeps {
  const ReviewLayerDeps({
    required this.miner,
    required this.openNote,
    required this.writer,
    this.backgroundMining,
    this.onBackgroundOutcome,
  });

  final SrsMinerResolver miner;
  final SrsNoteOpener openNote;

  /// 只读打开复习库的辅助进程里，写入转交主进程执行（BUG-5542）；主进程本地写。
  final SrsNoteWriter writer;

  /// 「后台制卡」开关（每次制卡现读）。null = 恒同步：替对端制卡要确定的结果。
  final bool Function()? backgroundMining;
  final SrsBackgroundMineReporter? onBackgroundOutcome;
}

/// 待发队列层（[PendingMiningAnkiRepository]）的依赖。
final class PendingQueueLayerDeps {
  const PendingQueueLayerDeps({required this.store, this.openUrl});

  final PendingMineStore store;
  final PendingMineUrlOpener? openUrl;
}

/// 互联转发底座（[RemoteMiningAnkiRepository]）的依赖。
final class PairedHostBaseDeps {
  const PairedHostBaseDeps({
    required this.client,
    this.targetResetNotice,
    this.onAuthRejected,
  });

  /// 用到转发时才建客户端。
  final RemoteMineSender Function() client;
  final String Function()? targetResetNotice;
  final RemoteMiningAuthReporter? onAuthRejected;
}

/// [buildMiningChain] 各层 / 底座的依赖。某条链的形状用不到的给 null；形状要了却没给是装配错误
/// （[InvariantError]）。
final class MiningLayerDeps {
  const MiningLayerDeps({
    this.audioPolicy,
    this.sentenceTts,
    this.autoRepositionScheduler,
    this.pendingQueue,
    this.review,
    this.pairedHost,
    this.destinationChoice,
  });

  /// 给被包装的仓库建自动重排调度器（调度器的生命周期归调用方）。
  final AnkiAutoRepositionScheduler Function(BaseAnkiRepository inner)?
  autoRepositionScheduler;
  final MiningAudioPolicy Function()? audioPolicy;

  /// 没有原声的例句用所选声音生成音频（[MiningSentenceTtsRepository]）；null = 不接。
  final MiningSentenceTtsDeps? sentenceTts;
  final PendingQueueLayerDeps? pendingQueue;
  final ReviewLayerDeps? review;
  final PairedHostBaseDeps? pairedHost;
  final MiningDestinationChoiceLayerDeps? destinationChoice;
}

/// 按 [miningChainBase] / [miningChainLayers] 的声明拼一条链：**唯一**实例化装饰层与转发底座的
/// 地方（Riverpod 侧与 AppModel 侧共用）。
BaseAnkiRepository buildMiningChain({
  required MiningDestination destination,
  required MiningChainRole role,
  required BaseAnkiRepository localBackend,
  required MiningLayerDeps deps,
}) {
  final BaseAnkiRepository base = switch (miningChainBase(
    destination,
    role,
    localBackendReadsSourceNotes: localBackend.supportsSourceNotes,
  )) {
    MiningChainBase.localBackend => localBackend,
    MiningChainBase.pairedHost => _pairedHostBase(
      localBackend,
      _require(deps.pairedHost, 'pairedHost', role),
    ),
  };
  final MiningAudioPolicy Function()? policy = deps.audioPolicy;
  BaseAnkiRepository prepare(BaseAnkiRepository inner) {
    // Forwarded cards arrive with their media prepared on the source device;
    // sourceReview only reads/patches existing source notes.
    if (role == MiningChainRole.forwarded ||
        role == MiningChainRole.sourceReview) {
      return inner;
    }
    final BaseAnkiRepository leveled = policy == null
        ? inner
        : MiningLoudnessRepository(inner: inner, policy: policy);
    // 生成的例句音频同样过一遍响度统一，所以包在它外面。
    final MiningSentenceTtsDeps? sentenceTts = deps.sentenceTts;
    return sentenceTts == null
        ? leveled
        : MiningSentenceTtsRepository(inner: leveled, deps: sentenceTts);
  }

  final BaseAnkiRepository chain = assembleMiningChain(
    base,
    miningChainLayers(destination, role),
    (MiningChainLayer layer, BaseAnkiRepository inner) => _layer(
      layer,
      layer == MiningChainLayer.destinationChoice ? prepare(inner) : inner,
      localBackend,
      deps,
      role,
    ),
  );
  // Keep the chooser outermost: dismissed cards are held as-is, resolved
  // destinations run through the chosen chain exactly once.
  return role == MiningChainRole.local &&
          destination is ChoicePendingDestination
      ? chain
      : prepare(chain);
}

/// 某角色的链要的依赖没交进来：是装配处（[MiningLayerDeps] 的构造方）漏接线，不是运行期状态，
/// 按不变式被破坏抛 [InvariantError]（编程错误穿过 `on Exception` 边界进未处理异常报告）。
T _require<T extends Object>(T? dep, String name, MiningChainRole role) =>
    dep ?? (throw InvariantError('$role chain needs $name deps'));

RemoteMiningAnkiRepository _pairedHostBase(
  BaseAnkiRepository local,
  PairedHostBaseDeps deps,
) => RemoteMiningAnkiRepository(
  license: _license,
  local: local,
  client: deps.client(),
  targetResetNotice: deps.targetResetNotice,
  onAuthRejected: deps.onAuthRejected,
);

BaseAnkiRepository _layer(
  MiningChainLayer layer,
  BaseAnkiRepository inner,
  BaseAnkiRepository localBackend,
  MiningLayerDeps deps,
  MiningChainRole role,
) {
  switch (layer) {
    case MiningChainLayer.minedCache:
      return MinedExpressionCacheAnkiRepository(
        license: _license,
        inner: inner,
      );
    case MiningChainLayer.autoReposition:
      return AutoRepositionAnkiRepository(
        license: _license,
        inner: inner,
        scheduler: _require(
          deps.autoRepositionScheduler,
          'autoReposition',
          role,
        )(inner),
      );
    case MiningChainLayer.pendingQueue:
      final PendingQueueLayerDeps queue = _require(
        deps.pendingQueue,
        'pendingQueue',
        role,
      );
      return PendingMiningAnkiRepository(
        license: _license,
        inner: inner,
        store: queue.store,
        openUrl: queue.openUrl,
      );
    case MiningChainLayer.review:
      final ReviewLayerDeps review = _require(deps.review, 'review', role);
      return SrsMiningAnkiRepository(
        license: _license,
        inner: inner,
        miner: review.miner,
        openNote: review.openNote,
        writer: review.writer,
        backgroundMining: review.backgroundMining,
        onBackgroundOutcome: review.onBackgroundOutcome,
      );
    case MiningChainLayer.destinationChoice:
      // 没选成去向的卡冻结进同一条链上的待发队列（[miningChainLayers]：本机制卡链恒有它）。
      final PendingMiningAnkiRepository queue =
          pendingQueueLayerOf(inner) ??
          (throw InvariantError(
            '$role chain asks for a destination but has no pending queue',
          ));
      return MiningDestinationChoiceAnkiRepository(
        license: _license,
        inner: inner,
        localBackend: localBackend,
        hold: queue.holdAwaitingDestination,
        deps: _require(deps.destinationChoice, 'destinationChoice', role),
      );
  }
}
