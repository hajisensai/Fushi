/// 进度类数据的时间戳纪律（BUG-3367「毒戳」）：外来戳截到未来余量内、已存的超限戳在
/// 比较时按 0。互联 live 的寄存器内核（书 / 播放位置 / 章级的推送与落地）、host 写入
/// 判定、备份合并、阅读进度仓（`ReaderProgressStore` 的外来写入裁决）共用这一份，口径只
/// 在这里定义一次。放在 fushi_core：进度仓（fushi_audio）与寄存器内核（fushi_engine）
/// 都在它之上。
library;

/// host 接收对端时间戳时允许的「未来」余量：超过 host 当前时刻 + 本值的时间戳视为
/// 设备时钟错误。不截断的话，一台时钟走快的设备写下的戳会在所有 LWW 比较里永远
/// 胜出，之后任何端的正常写入都盖不过它（BUG-3367）。
const int kSyncFutureStampToleranceMs = 5 * 60 * 1000;

/// 把对端上报的时间戳 [atMs] 截到 `nowMs + kSyncFutureStampToleranceMs`。纯函数。
int capFutureSyncStamp(int atMs, {required int nowMs}) {
  final int cap = nowMs + kSyncFutureStampToleranceMs;
  return atMs > cap ? cap : atMs;
}

/// host 已存时间戳 [storedAtMs] 在比较时的有效值：超出未来余量的旧毒戳（截断规则
/// 上线前写入的）不可信，按 0（「无时间戳」）参与比较，让下一次正常上报直接覆盖、
/// 自愈；正常戳原样返回。纯函数。
int trustedStoredSyncStamp(int storedAtMs, {required int nowMs}) =>
    storedAtMs > nowMs + kSyncFutureStampToleranceMs ? 0 : storedAtMs;

/// [capFutureSyncStamp] 的 SQLite 表达式版：[expr] 是一个非 NULL 整数列 / 表达式，
/// 结果与 Dart 版逐值相同（同一个 [kSyncFutureStampToleranceMs]）。给只能写成
/// SQL 的 LWW 合并用（备份合并，BUG-5612），口径不另定义。
String capFutureSyncStampSql(String expr, {required int nowMs}) =>
    'MIN($expr, ${nowMs + kSyncFutureStampToleranceMs})';

/// [trustedStoredSyncStamp] 的 SQLite 表达式版：超出未来余量的毒戳按 0，其余原样。
/// [expr] 是一个非 NULL 整数列 / 表达式。
String trustedStoredSyncStampSql(String expr, {required int nowMs}) =>
    '(CASE WHEN $expr > ${nowMs + kSyncFutureStampToleranceMs} '
    'THEN 0 ELSE $expr END)';
