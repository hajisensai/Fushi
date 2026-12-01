import 'package:fushi/src/sync/sync_file_ref.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/register/register_semantics.dart';
import 'package:fushi_engine/sync/register/register_sync_kernel.dart';

/// 云文件箱书进度的寄存器语义：值就是进度的时间戳（本端 `reader_positions.updatedAt`、
/// 远端 `progress_<ts>.json` 文件名里的戳），null = 该端无记录；基线是上次两端一致时的
/// 那个戳（`sync_baselines` 的 `progress` 维度，存法冻结不迁）。
///
/// 云盘文件箱只有「读 + 无条件写」，没有带前置条件的写与回执，接不进
/// `RegisterSyncKernel` 的推送状态机（BUG-4431 的 confirmed / superseded 在这里没有对应
/// 原语，类型上就接不进去）。它复用寄存器内核的另外三样：
/// - 纯三方判定 [decideRegisterThreeWay]（[decideFileBoxProgress]）——与互联 live 的书 /
///   播放位置是同一份「无记录 / 同位 / 无基线 / 单边偏离 / 双边偏离」规则，只是「位置」
///   就是时间戳本身；
/// - 基线槽的读与记 [RegisterBaselineStore]（[fileBoxProgressBaselines]，无待确认维度）；
/// - 落地截戳 [registerWithCappedStamp]（[landedFileBoxProgressStamp]，BUG-3367）。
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

/// 云文件箱进度在 [storageDimension]（`progress` 挂上远端作用域后缀，冻结不迁）上的
/// 基线槽。云文件箱没有「待确认」语义。
RegisterBaselineStore<int?, int> fileBoxProgressBaselines(
  FushiDatabase db,
  String storageDimension,
) => RegisterBaselineStore<int?, int>(
  db: db,
  semantics: kFileBoxProgressStampRegister,
  baseDimension: storageDimension,
);

/// 远端进度文件名里的时间戳 [remoteStamp] 落到本端 `reader_positions.updatedAt` 时的值：
/// 截到未来余量内（[registerWithCappedStamp]，与互联 live 的落地同一口径，BUG-3367）。
/// 时钟走快的设备导出的毒戳不进本端——否则本端再经互联 live / host LWW 扩散出去。
///
/// 基线照记远端原值（与 `RegisterSyncKernel.applyRemote` 记 `baselineOf(remote)` 同理）：
/// 被截过的这一轮之后本端偏离基线、远端停在基线，下一轮判 pushLocal，把本端可信戳导出
/// 覆盖远端的毒戳，就此自愈。若基线记截后的值，下一轮本端停在基线、远端偏离，又判
/// applyRemote，每轮重复导入。
int landedFileBoxProgressStamp(int remoteStamp, {required int nowMs}) =>
    registerWithCappedStamp(
      kFileBoxProgressStampRegister,
      remoteStamp,
      nowMs: nowMs,
    )!;
