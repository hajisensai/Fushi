import 'package:fushi/src/sync/sync_file_ref.dart';
import 'package:fushi_engine/sync/register/register_semantics.dart';

/// 云文件箱书进度的寄存器语义：值就是进度的时间戳（本端 `reader_positions.updatedAt`、
/// 远端 `progress_<ts>.json` 文件名里的戳），null = 该端无记录；基线是上次两端一致时的
/// 那个戳（`sync_baselines` 的 `progress` 维度，存法冻结不迁）。
///
/// 云盘文件箱只有「读 + 无条件写」，没有带前置条件的写与回执，接不进
/// `RegisterSyncKernel` 的推送状态机（BUG-4431 的 confirmed / superseded 在这里没有对应
/// 原语）；它只复用寄存器内核的纯三方判定 [decideRegisterThreeWay]——与互联 live 的书 /
/// 播放位置是同一份「无记录 / 同位 / 无基线 / 单边偏离 / 双边偏离」规则，只是「位置」就是
/// 时间戳本身。
final class FileBoxProgressStampRegister extends RegisterSemantics<int?, int> {
  const FileBoxProgressStampRegister();

  @override
  int stampOf(int? v) => v ?? 0;

  /// 只有「没有这一端」才算无记录；时间戳 0 也是一个值。
  @override
  bool isStampless(int? v) => v == null;

  @override
  int? withStamp(int? v, int stamp) => stamp;

  @override
  bool get stamplessCarriesValue => false;

  @override
  bool samePosition(int? a, int? b) => a == b;

  @override
  bool sameValue(int? a, int? b) => a == b;

  @override
  int compareContent(int? a, int? b) => 0;

  @override
  int baselineOf(int? v) => v ?? 0;

  @override
  bool atBaseline(int base, int? v) => v == base;

  @override
  int encodeBaseline(int base) => base;

  @override
  int decodeBaseline(int raw) => raw;
}

/// [FileBoxProgressStampRegister] 的唯一实例。
const FileBoxProgressStampRegister kFileBoxProgressStampRegister =
    FileBoxProgressStampRegister();

/// 云文件箱进度的三方判定（纯函数，全部输入为毫秒时间戳，null = 该端无记录）：
/// 单边存在 / 单边偏离 [base] → 自动方向（与历史 last-write-wins 在这些场景一致）；
/// 双边都偏离且彼此不等，或无 [base] 而双边不等 → [RegisterSyncAction.conflict]。
RegisterSyncAction decideFileBoxProgress({
  required int? local,
  required int? remote,
  required int? base,
}) => decideRegisterThreeWay(
  kFileBoxProgressStampRegister,
  local: local,
  remote: remote,
  base: base,
);

/// 非冲突结论对应的文件箱传输方向（冲突没有方向，返回 [SyncDirection.synced]，调用方
/// 先判冲突）。
SyncDirection fileBoxDirectionOf(RegisterSyncAction action) => switch (action) {
  RegisterSyncAction.pushLocal => SyncDirection.exportToTtu,
  RegisterSyncAction.applyRemote => SyncDirection.importFromTtu,
  RegisterSyncAction.synced ||
  RegisterSyncAction.conflict => SyncDirection.synced,
};
