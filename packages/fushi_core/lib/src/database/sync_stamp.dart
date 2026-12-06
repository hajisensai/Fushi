/// 跨设备时间戳的纪律（BUG-3367「毒戳」）：上报 / 落地的戳截到未来余量内、已存的超限
/// 戳在比较时按 0。凡是「拿对端带来的毫秒戳做 LWW」的地方都只用这一份口径：互联 live
/// （书 / 播放位置 / 章级）、host 写入判定、带戳偏好（`setPrefIfNewer`）、带戳状态表的
/// 落地原语（[syncStampToLand] / [localSyncStampAfter]：有声书位置 / 调轴、视频进度、跨设备
/// 状态表字段）、学习事实段与其墓碑、可移植设置、备份合并。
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

/// 落地对端带戳值的**唯一判定**（带戳状态表的落地原语共用：有声书位置 / 调轴、视频进度、
/// 跨设备状态表字段……）：对端戳 [incomingAtMs] 按 [syncStampNewer] 严格新于已存戳
/// [storedAtMs] 时返回要写下的戳（[capFutureSyncStamp] 截过），否则 null（不落）。
///
/// 只拿到「要写的戳」才能写：调用方没有别的途径得到落地戳，比较与截断不会只做一半
/// （BUG-3367 / BUG-5716：状态从偏好表搬进专用表后，防护曾随偏好原语一起丢掉）。纯函数。
int? syncStampToLand(int incomingAtMs, int storedAtMs, {required int nowMs}) =>
    syncStampNewer(incomingAtMs, storedAtMs, nowMs: nowMs)
    ? capFutureSyncStamp(incomingAtMs, nowMs: nowMs)
    : null;

/// 本机发起的写（值真的变了）要盖的戳：`max(now, 已存戳 + 1)`——已存戳可能来自时钟略快
/// 的对端（未来余量内），本机这次写入在因果上晚于它，必须严格更新；已存的毒戳（超出余量）
/// 按 0 看（[trustedStoredSyncStamp]），不拿它 +1 把毒戳续下去（BUG-2328 / BUG-3367）。
/// 纯函数。
int localSyncStampAfter(int storedAtMs, {required int nowMs}) {
  final int stored = trustedStoredSyncStamp(storedAtMs, nowMs: nowMs);
  return nowMs > stored ? nowMs : stored + 1;
}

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
/// 记录的两只戳互比（`isPrivateByClock` 等，按 [compareSyncStamps]）。截过的毒戳是
/// 「现在 + 余量」，在它变旧之前会压住此前所有真实的设 / 取消；落成 0 则保留「发生过」
/// 这件事，又让任何真实的反向事件胜过它——与比较时「毒戳按 0」是同一个意思（BUG-3367）。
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

/// 清单类同步「对端那只戳 [remote] 相对本机 [local] 的覆盖序」（正 = 对端严格覆盖本机，
/// 0 = 对端已覆盖、不必推，负 = 要推）：先比 [trustedStoredSyncStamp] 看过的可信值；可信值
/// 平手时，**对端原始值是毒戳就算没覆盖**——不论本机那只是 0（已经落过地的毒戳）还是另一只
/// 毒戳，推过去对端都会按 [mergeSyncClockStamps] / [compareSyncStamps] 同一判据把它落成 0
/// 自愈；对端落成 0 之后再比就是平手、不再推，收敛。
///
/// 与 [compareSyncStamps] 的差别只在「可信值平手、对端是毒戳」：那里按原始值取大（对称
/// 合并要与顺序无关），这里判「没覆盖」——否则本机落过地的 0 会被对端的毒戳原始值判成
/// 「已覆盖」，对端永远没有机会自愈。纯函数。
int compareSyncStampCoverage(int remote, int local, {required int nowMs}) {
  final int byTrusted = trustedStoredSyncStamp(
    remote,
    nowMs: nowMs,
  ).compareTo(trustedStoredSyncStamp(local, nowMs: nowMs));
  if (byTrusted != 0) return byTrusted;
  return trustedStoredSyncStamp(remote, nowMs: nowMs) == remote ? 0 : -1;
}

/// 「对端那只可空戳 [remote] 已经覆盖本机 [local]」：本机没有这只戳，或对端按
/// [compareSyncStampCoverage] 不比本机旧。清单类同步判「要不要把本机知识推给对端」时用，
/// 与落地同一口径——对端存着毒戳时判「没覆盖」（本机是真实戳、截过的戳或已落成 0 的戳
/// 都一样），推过去让对端按同一判据自愈。纯函数。
bool syncStampCovers(int? remote, int? local, {required int nowMs}) =>
    local == null ||
    (remote != null &&
        compareSyncStampCoverage(remote, local, nowMs: nowMs) >= 0);

/// 「对端那只戳 [remote] 严格压过本机 [local]」（如对端的加入戳压过本机的移除墓碑）：
/// [compareSyncStampCoverage] 为正。可信值平手一律不算压过（对端是毒戳时同样要推过去
/// 让它自愈）。纯函数。
bool syncStampSupersedes(int remote, int local, {required int nowMs}) =>
    compareSyncStampCoverage(remote, local, nowMs: nowMs) > 0;
