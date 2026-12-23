import 'dart:async';

import 'package:fushi/src/reader/reader_engine_bundle.dart';
import 'package:fushi/src/reader/reader_injection_batch.dart';
import 'package:fushi/src/reader/reading_position_driver.dart';
import 'package:fushi_engine/epub/reading_position_machine.dart';

/// 往章节文档里装正文引擎（[runReaderChapterInstall] 的 `installEngine`）的结果。
enum ReaderEngineInstallOutcome {
  /// 提交了的恢复链段（发送口 / 引擎源码 / boot）都在成败表上确认执行成功：恢复由
  /// 引擎的异步回执落定。
  installed,

  /// 装之前已被新导航顶掉：这一代不再是当前代，什么都不做。
  superseded,

  /// 引擎没装上：恢复链上的段在 JS 里抛错、整批没执行（任一段语法错误）、或成败表
  /// 读不出来。这一代的恢复回执永远不会来。
  failed,
}

/// 装章那一次注入（[ReaderInjectionBatch]）的成败表 → [ReaderEngineInstallOutcome]。
///
/// [submitted] 是这一批提交的段。发送口与 boot 每批都有；引擎源码段只在文档没有自己经
/// `<script src>` 装上引擎时才提交（[injectReaderChapterEngine]）。判据是「恢复链上（[ReaderInjectionSegment.onRestoreChain]）
/// 该执行的段都在成败表上确认 succeeded 才算 installed」，其余一律 failed：
///  * 某段报了失败 → 回执不会来；
///  * 成败表缺失 / 读不出来 → 整批根本没执行。段只隔离**运行时**异常，任一段（包括
///    有声书桥、高亮这类旁路段）有语法错误时整份脚本解析失败、一段都不执行，
///    `evaluateJavascript` 此时返回 null 而不抛——发送口、引擎、boot 一样没装上。
/// 光标、有声书桥、高亮的运行时失败是旁路，各自经 `onInjectionSegmentFailed` 回报、
/// 只记日志，不影响这里。被新导航顶掉的旧代由位置机的代际判据丢弃，不误伤当前导航。
ReaderEngineInstallOutcome readerEngineInstallOutcomeOf(
  ReaderInjectionResult injected, {
  required Iterable<ReaderInjectionSegment> submitted,
}) =>
    <ReaderInjectionSegment>{
      ReaderInjectionSegment.bridge,
      ReaderInjectionSegment.boot,
      ...submitted.where((ReaderInjectionSegment s) => s.onRestoreChain),
    }.every(injected.succeeded)
    ? ReaderEngineInstallOutcome.installed
    : ReaderEngineInstallOutcome.failed;

/// 往章节文档里发装章那一批（发送口 + [segments]），返回结局与成败表。
///
/// 引擎在不在以**文档自己**为准：第一次带着 [ReaderInjectionBatch.requiredEngine] 发，
/// `<head>` 引用的 [engine] 已执行完就当场装好，一次往返；没就位（脚本 404 / 空响应 / 语法
/// 错、不是我们下发的文档、下发后换了 view mode）时整批不执行，再发一次带引擎源码的。
/// 期间被新导航顶掉（[isCurrent] 为假）就不再补发。[onEngineMissing] 供记日志，`referenced`
/// 说明 `<head>` 有没有引用过引擎脚本（引用了却没就位 = 下发或执行出了问题）。
Future<({ReaderEngineInstallOutcome outcome, ReaderInjectionResult injected})>
injectReaderChapterEngine({
  required String bridge,
  required ReaderEngineScript engine,
  required Map<ReaderInjectionSegment, String> segments,
  required Future<Object?> Function(String script) evaluate,
  required bool Function() isCurrent,
  required void Function({required bool referenced}) onEngineMissing,
}) async {
  ReaderInjectionResult injected = ReaderInjectionResult.parse(
    await evaluate(
      ReaderInjectionBatch(<ReaderInjectionSegment, String>{
        ReaderInjectionSegment.bridge: bridge,
        ...segments,
      }, requiredEngine: engine).script,
    ),
  );
  Iterable<ReaderInjectionSegment> submitted = segments.keys;
  if (injected.engineMissing) {
    if (!isCurrent()) {
      return (
        outcome: ReaderEngineInstallOutcome.superseded,
        injected: injected,
      );
    }
    onEngineMissing(referenced: injected.engineReferenced);
    final Map<ReaderInjectionSegment, String> withEngine =
        <ReaderInjectionSegment, String>{
          ReaderInjectionSegment.bridge: bridge,
          ReaderInjectionSegment.engine: engine.source,
          ...segments,
        };
    injected = ReaderInjectionResult.parse(
      await evaluate(ReaderInjectionBatch(withEngine).script),
    );
    submitted = withEngine.keys;
  }
  return (
    outcome: readerEngineInstallOutcomeOf(injected, submitted: submitted),
    injected: injected,
  );
}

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
/// 导航顶掉的旧装载由位置机的代际判据丢弃），不等看门狗。同时 [revealDocument] 摘掉
/// 文档自带的遮罩：它平时由引擎摘，引擎没装上就没人摘。这一步不看位置机还在不在恢复态——
/// 看门狗先到点、文档随后才装完又装失败时，位置机不会再发一次失败，遮罩照样要摘。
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
  required Future<void> Function() revealDocument,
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
      if (isCurrent()) {
        try {
          await revealDocument();
        } on Exception catch (e, stack) {
          logFailure('revealDocument', e, stack);
        }
      }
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
