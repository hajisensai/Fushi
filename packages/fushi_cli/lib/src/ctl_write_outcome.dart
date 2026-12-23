/// 写操作的结论怎么标进响应体、又怎么变成退出码——两件事只在这里定（BUG-6326 与拍板
/// `design-cli-partial-exit-code`）。
///
/// 命令行与 AI 只认顶层标记：没做成的带 `ok: false`；做成了一部分的带 `partial: true`
/// （失败明细在各自的 `failed` / `errors` 里）；全成时原样返回，不多加键。
library;

import 'package:fushi_cli/src/cli_output.dart';

Map<String, Object?> ctlWriteOutcome(
  Map<String, Object?> body, {
  required bool failed,
  bool partial = false,
}) => <String, Object?>{
  ...body,
  if (failed) 'ok': false,
  if (partial && !failed) 'partial': true,
};

/// 一批里做成 [done] 项、失败 [failed] 项：一项都没成算失败，有成有败算部分失败。
Map<String, Object?> ctlBatchOutcome(
  Map<String, Object?> body, {
  required int done,
  required int failed,
}) =>
    ctlWriteOutcome(body, failed: failed > 0 && done == 0, partial: failed > 0);

/// 响应体上的结论 → 退出码：全部成功才是 0，部分成功是 [kExitPartial]，没做成是
/// [kExitFailure]。不是对象、没有标记的响应算成功。
ExitCode writeOutcomeExitCode(Object? response) => switch (response) {
  {'ok': false} => kExitFailure,
  {'partial': true} => kExitPartial,
  _ => kExitOk,
};

/// 离线批量命令的退出码：与在线命令同一套分类（[ctlBatchOutcome]）。
ExitCode batchExitCode({required int done, required int failed}) =>
    writeOutcomeExitCode(
      ctlBatchOutcome(const <String, Object?>{}, done: done, failed: failed),
    );
