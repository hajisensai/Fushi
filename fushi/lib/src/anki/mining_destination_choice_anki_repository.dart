/// 制卡去向选择层（拍板台 pr5045a）：本机制卡链（`MiningChainRole.local`）在
/// [ChoicePendingDestination] 下的最外层。
///
/// 没选过去向的互联 client 每次制卡先问本机后端「Anki 在不在」
/// （[BaseAnkiRepository.probeLocalAnkiPresent]）：
/// - 在：照 [ChoicePendingDestination.fallback] 那条链落卡，不问——与没有这道选择时一致；
/// - 不在：交给 [MiningDestinationChoiceLayerDeps.choose] 让用户选（能弹窗时弹窗；问不了时
///   记下「下次打开 app 时问」）。选了就按新去向重新取整条链（[MiningDestinationChoiceLayerDeps.current]）
///   把这张卡落下去；没选成返回带 [AnkiErrorCode.miningDestinationUnchosen] 的失败，卡不保存、
///   不悄悄替用户选一个。
///
/// 为什么在链上而不在制卡调用点：查词弹窗、阅读器、视频、漫画、悬浮窗、galgame、操作目录……
/// 全都读同一条本机制卡链（`ankiRepositoryProvider` / `AppModel.miningAnkiRepository`），在链上
/// 问一次就覆盖全部入口，新入口也绕不过去。
library;

import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_core/fushi_core.dart' show InvariantError;
import 'package:fushi_engine/mining/mining_destination.dart'
    show ChoicePendingDestination;

import 'package:fushi/src/anki/delegating_anki_repository.dart';
import 'package:fushi/src/anki/mining_chain.dart' show MiningChainLicense;

/// 一次「问去向」的结果。
enum MiningDestinationChoiceOutcome {
  /// 用户选了，偏好已写好：按新去向重新取链落卡。
  chosen,

  /// 弹了窗，用户关掉了：这张卡不保存，下次制卡再问。
  dismissed,

  /// 这个入口没法弹窗（应用外悬浮窗、后台、操作目录、没有前台 UI 的进程）：已记下
  /// 「下次打开 app 时问」，这张卡不保存。
  cannotAsk,
}

/// [MiningDestinationChoiceAnkiRepository] 的依赖。
final class MiningDestinationChoiceLayerDeps {
  const MiningDestinationChoiceLayerDeps({
    required this.choose,
    required this.current,
    this.reportProbeError,
  });

  /// 本机没有 Anki 时问用户去向（同一进程同一时刻只问一次，并发的制卡共用答案）。
  final Future<MiningDestinationChoiceOutcome> Function() choose;

  /// 选完之后重新解析出的本机制卡链。去向已选，它不再含本层。
  final BaseAnkiRepository Function() current;

  /// 探测本机 Anki 时抛了（native 通道异常等）：留痕。探测失败按「不在」处理——结果是问用户，
  /// 而不是把卡送进一个连不上的后端。
  final void Function(Object error, StackTrace stack)? reportProbeError;
}

/// 见库文档。
class MiningDestinationChoiceAnkiRepository extends DelegatingAnkiRepository {
  MiningDestinationChoiceAnkiRepository({
    // 只能经 `buildMiningChain` 构造（[MiningChainLicense]）。
    required MiningChainLicense license,
    required super.inner,
    required BaseAnkiRepository localBackend,
    required MiningDestinationChoiceLayerDeps deps,
  }) : _localBackend = localBackend,
       _deps = deps;

  final BaseAnkiRepository _localBackend;
  final MiningDestinationChoiceLayerDeps _deps;

  /// 本层实例的寿命内探到过本机 Anki：之后不再探（这条链会在去向 / 偏好变化时整条重建）。
  bool _localAnkiSeen = false;

  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    if (await _localAnkiPresent()) {
      return inner.mineEntry(rawPayloadJson: rawPayloadJson, context: context);
    }
    switch (await _deps.choose()) {
      case MiningDestinationChoiceOutcome.chosen:
        final BaseAnkiRepository next = _deps.current();
        if (_containsChoiceLayer(next)) {
          // 选完偏好已写，重新解析必然不再是 [ChoicePendingDestination]；还拿到本层说明
          // 装配处没随偏好重建链。
          throw InvariantError(
            'mining chain still asks for a destination after one was chosen',
          );
        }
        return next.mineEntry(rawPayloadJson: rawPayloadJson, context: context);
      case MiningDestinationChoiceOutcome.dismissed:
      case MiningDestinationChoiceOutcome.cannotAsk:
        return const MineOutcome(
          MineResult.error,
          errorCode: AnkiErrorCode.miningDestinationUnchosen,
          errorDetail: 'Where cards from this device go has not been chosen.',
        );
    }
  }

  Future<bool> _localAnkiPresent() async {
    if (_localAnkiSeen) return true;
    bool present;
    try {
      present = await _localBackend.probeLocalAnkiPresent();
    } on Exception catch (e, st) {
      _deps.reportProbeError?.call(e, st);
      present = false;
    }
    if (present) _localAnkiSeen = true;
    return present;
  }

  static bool _containsChoiceLayer(BaseAnkiRepository repo) {
    BaseAnkiRepository cur = repo;
    while (true) {
      if (cur is MiningDestinationChoiceAnkiRepository) return true;
      if (cur is! DelegatingAnkiRepository) return false;
      cur = cur.inner;
    }
  }
}
