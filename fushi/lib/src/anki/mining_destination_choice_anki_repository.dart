/// 制卡去向选择层（拍板台 pr5045a）：本机制卡链（`MiningChainRole.local`）在
/// [ChoicePendingDestination] 下的最外层。
///
/// 没选过去向的互联 client 每次制卡先问本机后端「Anki 在不在」
/// （[BaseAnkiRepository.probeLocalAnkiPresent]）：
/// - 在：照 [ChoicePendingDestination.fallback] 那条链落卡，不问——与没有这道选择时一致；
/// - 不在：交给 [MiningDestinationChoiceLayerDeps.choose] 让用户选（能弹窗时弹窗；问不了时
///   记下「下次打开 app 时问」）。选了就按新去向重新取整条链（[MiningDestinationChoiceLayerDeps.current]）
///   把这张卡落下去；没选成（问不了 / 用户关掉了）既不悄悄替用户选一个、也不丢卡：经
///   [MiningDestinationHold] 冻结进待发队列的「待定去向」（拍板台 pr5205b），去向定了以后由
///   队列放行（`PendingMiningAnkiRepository.flush`）。只有冻结本身失败才返回带
///   [AnkiErrorCode.miningDestinationUnchosen] 的失败。
///
/// 为什么在链上而不在制卡调用点：查词弹窗、阅读器、视频、漫画、悬浮窗、galgame、操作目录……
/// 全都读同一条本机制卡链（`ankiRepositoryProvider` / `AppModel.miningAnkiRepository`），在链上
/// 问一次就覆盖全部入口，新入口也绕不过去。
library;

import 'dart:async';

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

  /// 弹了窗，用户关掉了：这张卡冻结成「待定去向」，下次制卡再问。
  dismissed,

  /// 这个入口没法弹窗（应用外悬浮窗、后台、操作目录、没有前台 UI 的进程）：已记下
  /// 「下次打开 app 时问」，这张卡冻结成「待定去向」。
  cannotAsk,
}

/// 把一张去向没定的卡冻结进待发队列的「待定去向」（生产由 `buildMiningChain` 接到同一条链上的
/// 待发队列层 `PendingMiningAnkiRepository.holdAwaitingDestination`）。[unsaved] 是冻结本身
/// 失败时返回的结果。
typedef MiningDestinationHold =
    Future<MineOutcome> Function({
      required String rawPayloadJson,
      required AnkiMiningContext context,
      required MineOutcome unsaved,
      String? notice,
    });

/// 制卡链 [repo] 上有没有去向选择层（= 这条链的去向还没定）。
bool asksMiningDestination(BaseAnkiRepository repo) {
  BaseAnkiRepository cur = repo;
  while (true) {
    if (cur is MiningDestinationChoiceAnkiRepository) return true;
    if (cur is! DelegatingAnkiRepository) return false;
    cur = cur.inner;
  }
}

/// [MiningDestinationChoiceAnkiRepository] 的依赖。
final class MiningDestinationChoiceLayerDeps {
  const MiningDestinationChoiceLayerDeps({
    required this.choose,
    required this.current,
    this.heldNotice,
    this.reportProbeError,
  });

  /// 本机没有 Anki 时问用户去向（同一进程同一时刻只问一次，并发的制卡共用答案）。
  final Future<MiningDestinationChoiceOutcome> Function() choose;

  /// 选完之后重新解析出的本机制卡链。去向已选，它不再含本层。
  final BaseAnkiRepository Function() current;

  /// 卡被冻结成「待定去向」时随结果告诉用户的话（已本地化的整句，[MineOutcome.notice]）。
  final String Function()? heldNotice;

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
    required MiningDestinationHold hold,
    required MiningDestinationChoiceLayerDeps deps,
  }) : _localBackend = localBackend,
       _hold = hold,
       _deps = deps;

  final BaseAnkiRepository _localBackend;
  final MiningDestinationHold _hold;
  final MiningDestinationChoiceLayerDeps _deps;

  /// 本层实例的寿命内探到过本机 Anki：之后不再探（这条链会在去向 / 偏好变化时整条重建）。
  bool _localAnkiSeen = false;

  // 一次请求的选择。null 也是明确的答案（待定去向），不能到落卡时再问一次。
  // 标记下次询问的偏好写入也可能重建外层仓库，选择应随请求而非仓库实例。
  static final Object _choiceKey = Object();

  Future<T> withMiningDestination<T>(
    Future<T> Function(BaseAnkiRepository? target) run,
  ) async {
    final BaseAnkiRepository? target = await _chooseDestination();
    return runZoned(
      () => run(target),
      zoneValues: <Object, Object>{_choiceKey: (target: target)},
    );
  }

  Future<BaseAnkiRepository?> _chooseDestination() async {
    if (await _localAnkiPresent()) return inner;
    switch (await _deps.choose()) {
      case MiningDestinationChoiceOutcome.chosen:
        final BaseAnkiRepository next = _deps.current();
        if (asksMiningDestination(next)) {
          // 选完偏好已写，重新解析必然不再是 [ChoicePendingDestination]；还拿到本层说明
          // 装配处没随偏好重建链。
          throw InvariantError(
            'mining chain still asks for a destination after one was chosen',
          );
        }
        return next;
      case MiningDestinationChoiceOutcome.dismissed:
      case MiningDestinationChoiceOutcome.cannotAsk:
        return null;
    }
  }

  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    final decision =
        Zone.current[_choiceKey] as ({BaseAnkiRepository? target})?;
    final BaseAnkiRepository? target = decision == null
        ? await _chooseDestination()
        : decision.target;
    if (target != null) {
      return target.mineEntry(rawPayloadJson: rawPayloadJson, context: context);
    }
    return _hold(
      rawPayloadJson: rawPayloadJson,
      context: context,
      unsaved: const MineOutcome(
        MineResult.error,
        errorCode: AnkiErrorCode.miningDestinationUnchosen,
        errorDetail: 'Where cards from this device go has not been chosen.',
      ),
      notice: _deps.heldNotice?.call(),
    );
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
}
