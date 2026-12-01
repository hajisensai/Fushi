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

/// 对称 LWW（两份知识互相合并、与顺序无关）的戳全序：先比 [trustedStoredSyncStamp]
/// 看过的可信值（毒戳按 0），平手再比原始值。正 = [a] 新，0 = 相同。
///
/// 与 [syncStampNewer] 的差别只在「可信值平手」时：单向的「对端是否严格新于已存」平手
/// 保留已存；对称合并要与顺序无关，平手必须有确定的胜者（毒戳对 0 / 对毒戳），胜者落地
/// 时再截到 [capFutureSyncStamp]。纯函数。
int compareSyncStamps(int a, int b, {required int nowMs}) {
  final int byTrusted = trustedStoredSyncStamp(
    a,
    nowMs: nowMs,
  ).compareTo(trustedStoredSyncStamp(b, nowMs: nowMs));
  return byTrusted != 0 ? byTrusted : a.compareTo(b);
}

/// 成对时钟（设 / 取消、加入 / 移除）里一只戳的合并：两只里按 [compareSyncStamps] 取新，
/// 落地值是胜者的 [trustedStoredSyncStamp]——毒戳落成 0。两只都为 null 时为 null。与参数
/// 顺序无关、重放幂等。纯函数。
///
/// 为什么不像单值 LWW 那样截到 [capFutureSyncStamp]：成对时钟的含义是在读路径上拿同一条
/// 记录的两只戳裸比较（`isPrivateByClock` 等）。截过的毒戳是「现在 + 余量」，会压住此前
/// 所有真实的设 / 取消；落成 0 则保留「发生过」这件事，又让任何真实的反向事件胜过它——
/// 与比较时「毒戳按 0」是同一个意思（BUG-3367）。
int? mergeSyncClockStamps(int? a, int? b, {required int nowMs}) {
  final int? winner = newerSyncStamp(a, b, nowMs: nowMs);
  return winner == null ? null : trustedStoredSyncStamp(winner, nowMs: nowMs);
}

/// [a] / [b] 里按 [compareSyncStamps] 较新的那只**原始**戳（不截）；一侧为 null 取另一侧。
/// 给「先取新、再拿胜者去跟别的戳比、最后才落地」的合并用：截过 / 归零过的戳丢了「它是
/// 毒戳」这条信息。纯函数。
int? newerSyncStamp(int? a, int? b, {required int nowMs}) => a == null
    ? b
    : (b == null || compareSyncStamps(a, b, nowMs: nowMs) >= 0 ? a : b);

/// 「对端那只可空戳 [remote] 已经覆盖本机 [local]」：本机没有这只戳，或对端按
/// [compareSyncStamps] 不比本机旧。清单类同步判「要不要把本机知识推给对端」时用，与
/// 落地同一口径——对端存着毒戳、本机是截过 / 真实的戳时判「没覆盖」，
/// 推过去让对端按同一判据自愈。纯函数。
bool syncStampCovers(int? remote, int? local, {required int nowMs}) =>
    local == null ||
    (remote != null && compareSyncStamps(remote, local, nowMs: nowMs) >= 0);
