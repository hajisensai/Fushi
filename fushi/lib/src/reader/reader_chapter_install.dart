import 'dart:async';

import 'package:fushi/src/reader/reader_injection_batch.dart';
import 'package:fushi/src/reader/reading_position_driver.dart';
import 'package:fushi_engine/epub/reading_position_machine.dart';

/// 往章节文档里装正文引擎（[runReaderChapterInstall] 的 `installEngine`）的结果。
enum ReaderEngineInstallOutcome {
  /// 整批注入已执行、恢复链上没有段报失败：恢复由引擎的异步回执落定。
  installed,

  /// 装之前已被新导航顶掉：这一代不再是当前代，什么都不做。
  superseded,

  /// 恢复链上的段（发送口 / 引擎源码 / boot）在 JS 里抛错：这一代的恢复回执永远
  /// 不会来。
  failed,
}

/// 装章那一次注入（[ReaderInjectionBatch]）的成败表 → [ReaderEngineInstallOutcome]。
///
/// 只有恢复链上的段（[ReaderInjectionSegment.onRestoreChain]）决定恢复会不会开始；
/// 光标、有声书桥、高亮是旁路，各自经 `onInjectionSegmentFailed` 回报、只记日志。
/// 成败表读不出来（evaluate 返回值异常）时说不出是哪一段失败，不在这里归因——引擎
/// 若真没装上，回执不来由位置机的看门狗收尾。
ReaderEngineInstallOutcome readerEngineInstallOutcomeOf(
  ReaderInjectionResult injected,
) => injected.failedRestoreChain.isEmpty
    ? ReaderEngineInstallOutcome.installed
    : ReaderEngineInstallOutcome.failed;

/// 章节文档装载完成之后的一步旁路注入（光标重锚、有声书桥、高亮、预取、歌词恢复…）。
final class ReaderChapterSideStep {
  const ReaderChapterSideStep(this.name, this.run);

  /// 进日志的名字。
  final String name;

  final FutureOr<void> Function() run;
}

/// 章节文档装载完成（`onLoadStop`）之后的注入流水线，失败归因只在这里写一次。
///
/// 恢复链只有一环：**往文档里装正文引擎**（[installEngine]：准备数据 + 一次
/// `evaluateJavascript` 发整批注入，引擎装上后自己按 config 恢复、异步回执
/// `onRestoreComplete`）。这一环抛错、或成败表上恢复链的段失败
/// （[ReaderEngineInstallOutcome.failed]）= 这一代的恢复回执永远不会来，立刻按
/// [RestoreAbandonCause.engineInstallFailed] 收尾（只认 [generation] 这一代，期间被新
/// 导航顶掉的旧装载由位置机的代际判据丢弃），不等看门狗。
///
/// 引擎装好之后的 [sideSteps] 不在恢复链上：JS 的恢复是异步回执的（setTimeout + 等
/// 图片），这些步骤抛错时回执通常还没到、位置机仍在恢复态。把它们也记成恢复失败，会
/// 撤遮罩、弹「恢复失败」、解开导航（丢账本单元、清精确定位队列），而 JS 还在滚向
/// 锚点——这段时间的视口样本被当成可信位置落库，正是「回章首」那一类问题。所以每步
/// 各自兜住、只记日志（[logFailure]），一步失败不拦后面的步骤，恢复照常由回执落定。
///
/// [isCurrent] 在每一步之前问一次：页面还挂着、导航代际仍是 [generation]。不是就停。
Future<void> runReaderChapterInstall({
  required ReadingPositionDriver position,
  required int generation,
  required bool Function() isCurrent,
  required Future<ReaderEngineInstallOutcome> Function() installEngine,
  required List<ReaderChapterSideStep> sideSteps,
  required void Function(String step, Object error, StackTrace stack)
  logFailure,
}) async {
  ReaderEngineInstallOutcome outcome;
  try {
    outcome = await installEngine();
  } on Exception catch (e, stack) {
    logFailure('installEngine', e, stack);
    outcome = ReaderEngineInstallOutcome.failed;
  }
  switch (outcome) {
    case ReaderEngineInstallOutcome.installed:
      break;
    // 没装（装之前已被新导航顶掉）：这一代已经不是当前代，后面的步骤也不属于它。
    case ReaderEngineInstallOutcome.superseded:
      return;
    case ReaderEngineInstallOutcome.failed:
      if (position.hostActive) {
        position.dispatch(
          RestoreAbandoned(
            cause: RestoreAbandonCause.engineInstallFailed,
            reportedGeneration: generation,
          ),
        );
      }
      return;
  }
  for (final ReaderChapterSideStep step in sideSteps) {
    if (!isCurrent()) return;
    try {
      await step.run();
    } on Exception catch (e, stack) {
      logFailure(step.name, e, stack);
    }
  }
}
