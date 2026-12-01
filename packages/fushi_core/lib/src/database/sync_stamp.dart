/// 跨设备时间戳的纪律（BUG-3367「毒戳」）：上报 / 落地的戳截到未来余量内、已存的超限
/// 戳在比较时按 0。凡是「拿对端带来的毫秒戳做 LWW」的地方都只用这一份口径：互联 live
/// （书 / 播放位置 / 章级）、host 写入判定、带戳偏好（`setPrefIfNewer` /
/// `applyStampedIntPrefIfNewer`）、学习事实段与其墓碑、可移植设置、备份合并。
///
/// 放在 fushi_core：LWW 的落库原语（DAO）就在这一层，判据必须与原语同层，引擎与 app
/// 的调用方不再各自比较（架构重构 B7，backup-merge-reimplements-sync）。
library;

import 'package:drift/drift.dart';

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

/// LWW 判据：带戳 [incomingAtMs] 的对端值是否**严格新于**已存戳 [storedAtMs]。两侧都按
/// [trustedStoredSyncStamp] 看——超限毒戳按 0：对端带来的毒戳压不住本机真实的较新值，
/// 本机已存的毒戳也会被下一次正常值盖掉（自愈）。平局保留已存。纯函数。
bool syncStampNewer(int incomingAtMs, int storedAtMs, {required int nowMs}) =>
    trustedStoredSyncStamp(incomingAtMs, nowMs: nowMs) >
    trustedStoredSyncStamp(storedAtMs, nowMs: nowMs);

/// drift DAO 的条件写判据：已存戳列 [stored] 是否**严格旧于**对端戳 [incomingAtMs]
/// （= `syncStampNewer(incomingAtMs, stored)`）。对端戳本身是毒戳（按 0）时恒假；否则
/// 已存值小于它、或已存值本身是毒戳（按 0）时为真。配 [capFutureSyncStamp] 截过的落地值
/// 一起用（`ON CONFLICT DO UPDATE ... WHERE`）。
Expression<bool> storedSyncStampOlderThan(
  Expression<int> stored,
  int incomingAtMs, {
  required int nowMs,
}) {
  final int incoming = trustedStoredSyncStamp(incomingAtMs, nowMs: nowMs);
  if (incoming == 0) return const Constant<bool>(false);
  return stored.isSmallerThanValue(incoming) |
      stored.isBiggerThanValue(nowMs + kSyncFutureStampToleranceMs);
}

/// [syncStampNewer] 的 SQLite 表达式版（[incoming] / [stored] 都是非 NULL 整数表达式）。
String syncStampNewerSql(
  String incoming,
  String stored, {
  required int nowMs,
}) =>
    '${trustedStoredSyncStampSql(incoming, nowMs: nowMs)} > '
    '${trustedStoredSyncStampSql(stored, nowMs: nowMs)}';
