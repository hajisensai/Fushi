/// 写操作把结论如实标进响应体（BUG-6326）。
///
/// 命令行与 AI 只认顶层 `ok`：没有这个键就按成功退出。所以没做成的必须带 `ok: false`；
/// 做成了一部分的带 `partial: true`（失败明细在各自的 `failed` / `errors` 里），退出码
/// 仍是成功。全成时原样返回，不多加键。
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
