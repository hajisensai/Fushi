/// 进度类数据（单值寄存器）的跨设备判定：值的语义只声明一次（[RegisterSemantics]），
/// 三方判定（[decideRegisterThreeWay]）、「待确认」提升（[effectiveRegisterBaseline]）、
/// LWW 次序（[compareRegisterLww] / [registerLwwReplaces]）与按条目批量 LWW 计划
/// （[planRegisterMapLww]）对所有寄存器种类只有这一份实现。
///
/// 种类：书阅读位置（`BookProgressRegister`）、视频 / 有声书播放位置
/// （`PlaybackPositionRegister`）、章级漫画进度（`MangaChapterRegister`，按章 LWW）、
/// 云文件箱进度时间戳（app 侧 `FileBoxProgressStampRegister`，只复用判定）。新增一种
/// 可续读的数据只写一个 [RegisterSemantics] 与它的 IO 适配
/// （`register_sync_kernel.dart`），不再另写一套 decide / push / align。
library;

import 'package:fushi_core/fushi_core.dart';

/// 进度类三方同步的结论（BUG-2506）。四个结论对所有寄存器种类含义相同。
///
/// 只看时间戳的 LWW 没有冲突概念：一端哪怕只是重开一次、位置没动，时间戳也会刷新，
/// 下一轮就把另一端读到的位置静默盖掉。三方判定用**位置基线**（上次两端达成一致的
/// 值）：只有两端都偏离基线、且互不相同，才算真分叉。
enum RegisterSyncAction {
  /// 两端位置一致（时间戳可不同）：只需把时间戳对齐到较新者并记基线。
  synced,

  /// 只有本端偏离基线：把本端推给远端。
  pushLocal,

  /// 只有远端偏离基线：把远端落回本端。
  applyRemote,

  /// 两端都偏离基线且互不相同：真分叉，谁都不覆盖，交冲突弹窗让用户选。
  conflict,
}

/// 一种寄存器值 [V]（带时间戳）的次序语义：时间戳、同位 / 同值、同戳时的确定性次序。
/// LWW（[compareRegisterLww]、[planRegisterMapLww]）与时间戳纪律只需要这一层；不记
/// 三方基线的寄存器（章级漫画进度，按章后写者胜）只实现它。纯函数集合，无 IO。
abstract base class RegisterOrder<V> {
  const RegisterOrder();

  /// [v] 的时间戳（epoch 毫秒）。
  int stampOf(V v);

  /// [v] 是否「无时间戳」（无记录 / 旧数据）：默认戳 <= 0。
  bool isStampless(V v) => stampOf(v) <= 0;

  /// [v] 换成时间戳 [stamp]，其余字段原样。
  V withStamp(V v, int stamp);

  /// 两个值是否指向同一位置（判定 [RegisterSyncAction.synced] 的口径）。
  bool samePosition(V a, V b);

  /// 除时间戳外逐字段相同（同一位置上更精确的锚也算不同）。
  bool sameValue(V a, V b);

  /// 同戳时的确定性次序：> 0 = [a] 胜。两端用同一个次序，同戳不同内容只朝一个方向收敛。
  int compareContent(V a, V b);

  /// host 收到上报时的规范化（负坐标夹到 0 等）；时间戳不动。
  V normalized(V v) => v;
}

/// 带三方基线的寄存器语义：在 [RegisterOrder] 之上加位置基线 [B]。
///
/// 基线落库形态是 `sync_baselines.baseVersion` 一个 int（[encodeBaseline] /
/// [decodeBaseline]）；各种类的维度键与存法冻结不迁（`progress_live`、
/// `video_position_live`、`audiobook_position_live`、云 `progress` 照旧）。
abstract base class RegisterSemantics<V, B> extends RegisterOrder<V> {
  const RegisterSemantics();

  /// 两端都无时间戳时值本身是否还有意义：书进度无戳 = 无记录（两端都空 = 已一致）；
  /// 播放位置无戳 = 旧数据仍带位置（按 [compareContent] 取较远者）。
  bool get stamplessCarriesValue;

  /// [v] 的位置基线。
  B baselineOf(V v);

  /// [v] 是否仍停在基线 [base] 上。契约：两个值都停在同一基线上 ⇒ 它们 [samePosition]
  /// （[decideRegisterThreeWay] 依赖这一点）。
  bool atBaseline(B base, V v);

  /// 基线落库形态（非负 int）。
  int encodeBaseline(B base);

  /// [encodeBaseline] 的逆；[raw] 已保证非负。
  B decodeBaseline(int raw);

  /// 落库的基线：null / 负数 = 没有基线。
  B? baselineFromStored(int? raw) =>
      raw == null || raw < 0 ? null : decodeBaseline(raw);
}

/// 寄存器的 LWW 次序：> 0 = [a] 较新。两侧的戳都按 [trustedStoredSyncStamp] 看（超出
/// 未来余量的毒戳按 0，BUG-3367），可信戳相等按 [RegisterOrder.compareContent]。
///
/// 这是寄存器值之间比戳的唯一入口，且只给可信戳视图：调用方拿不到「按原始戳比」的口子，
/// 毒戳永远胜出这类问题写不出来（[nowMs] 是判定毒戳的此刻）。
int compareRegisterLww<V>(
  RegisterOrder<V> sem,
  V a,
  V b, {
  required int nowMs,
}) {
  final int sa = trustedStoredSyncStamp(sem.stampOf(a), nowMs: nowMs);
  final int sb = trustedStoredSyncStamp(sem.stampOf(b), nowMs: nowMs);
  if (sa != sb) return sa > sb ? 1 : -1;
  return sem.compareContent(a, b);
}

/// [incoming] 是否该盖掉已存的 [current]（null = 没有）。两边的戳都按
/// [trustedStoredSyncStamp] 看：超限毒戳按 0，不会永远胜出（BUG-3367）。
bool registerLwwReplaces<V>(
  RegisterOrder<V> sem, {
  required V? current,
  required V incoming,
  required int nowMs,
}) {
  if (current == null) return true;
  return compareRegisterLww(sem, incoming, current, nowMs: nowMs) > 0;
}

/// [v] 的时间戳截到 [capFutureSyncStamp]；未超限时原样返回。
V registerWithCappedStamp<V>(RegisterOrder<V> sem, V v, {required int nowMs}) {
  final int capped = capFutureSyncStamp(sem.stampOf(v), nowMs: nowMs);
  return capped == sem.stampOf(v) ? v : sem.withStamp(v, capped);
}

/// [v] 的时间戳换成 [trustedStoredSyncStamp]（超限毒戳按 0）；可信时原样返回。
V registerWithTrustedStamp<V>(RegisterOrder<V> sem, V v, {required int nowMs}) {
  final int trusted = trustedStoredSyncStamp(sem.stampOf(v), nowMs: nowMs);
  return trusted == sem.stampOf(v) ? v : sem.withStamp(v, trusted);
}

/// 进度类寄存器的三方判定（BUG-2506 书、BUG-3367 播放位置、云文件箱进度戳同一份）。
/// 纯函数。
///
/// - 两端都无时间戳：值无意义的种类判已一致；带值的旧数据取 [compareContent] 较远者；
/// - 一端无时间戳 → 另一端直接胜出（不是分叉）；
/// - 两端位置相同 → [RegisterSyncAction.synced]（调用方只对齐时间戳）；
/// - 没有基线且两端位置不同 → [RegisterSyncAction.conflict] 交用户（BUG-4435：不比较
///   两台设备各自的墙钟，时钟偏快的一端会静默盖掉另一端）；
/// - 有基线：只一端偏离 → 那端胜出；两端都偏离 → 冲突。
RegisterSyncAction decideRegisterThreeWay<V, B>(
  RegisterSemantics<V, B> sem, {
  required V local,
  required V remote,
  required B? base,
}) {
  final bool localEmpty = sem.isStampless(local);
  final bool remoteEmpty = sem.isStampless(remote);
  if (localEmpty && remoteEmpty) {
    if (!sem.stamplessCarriesValue || sem.samePosition(local, remote)) {
      return RegisterSyncAction.synced;
    }
    return sem.compareContent(local, remote) > 0
        ? RegisterSyncAction.pushLocal
        : RegisterSyncAction.applyRemote;
  }
  if (remoteEmpty) return RegisterSyncAction.pushLocal;
  if (localEmpty) return RegisterSyncAction.applyRemote;
  if (sem.samePosition(local, remote)) return RegisterSyncAction.synced;
  if (base == null) return RegisterSyncAction.conflict;
  final bool localMoved = !sem.atBaseline(base, local);
  final bool remoteMoved = !sem.atBaseline(base, remote);
  if (localMoved && remoteMoved) return RegisterSyncAction.conflict;
  if (localMoved) return RegisterSyncAction.pushLocal;
  if (remoteMoved) return RegisterSyncAction.applyRemote;
  // 两端都停在同一基线上却位置不同：语义的 [RegisterSemantics.atBaseline] 与
  // [RegisterOrder.samePosition] 不一致，是语义实现违约（各种类都按同一组字段判，构造上
  // 不可达）。不拿两端的戳兜底猜一个方向。
  throw InvariantError(
    '${sem.runtimeType}: atBaseline holds for both sides but samePosition '
    'does not (local: $local, remote: $remote, base: $base)',
  );
}

/// 「已发出、尚未确认」的推送值 [pending] 是否其实已在远端提交（写入落地、确认丢失，
/// BUG-3528）：远端正停在它上面、而记下的基线 [base] 没有。纯函数。
bool registerPendingLanded<V, B>(
  RegisterSemantics<V, B> sem, {
  required B? base,
  required B? pending,
  required V remote,
}) =>
    pending != null &&
    !sem.isStampless(remote) &&
    sem.atBaseline(pending, remote) &&
    (base == null || !sem.atBaseline(base, remote));

/// 三方判定实际用的基线：记下的基线 [base]，或已在远端提交的「待确认」值 [pending]
/// （[registerPendingLanded]）。纯函数；判定（`RegisterSyncKernel.decide`）与只读展示
/// 共用，两处不会各算各的。
B? effectiveRegisterBaseline<V, B>(
  RegisterSemantics<V, B> sem, {
  required B? base,
  required B? pending,
  required V remote,
}) => registerPendingLanded(sem, base: base, pending: pending, remote: remote)
    ? pending
    : base;

/// 一组按键的寄存器一次 LWW 的计划：[pull] = 远端较新、要落到本端的（戳已截），
/// [push] = 本端较新、要推给远端的（原样，远端收到时自己截）。两端相同的键两边都不出现。
typedef RegisterMapLwwPlan<V> = ({Map<String, V> pull, Map<String, V> push});

/// 按键比较 [local] 与 [remote]（[registerLwwReplaces]），给出 [RegisterMapLwwPlan]。
/// 纯函数。用于不记三方基线、按条目后写者胜的寄存器组（章级漫画进度）。
RegisterMapLwwPlan<V> planRegisterMapLww<V>(
  RegisterOrder<V> sem, {
  required Map<String, V> local,
  required Map<String, V> remote,
  required int nowMs,
}) {
  final Map<String, V> pull = <String, V>{};
  final Map<String, V> push = <String, V>{};
  for (final MapEntry<String, V> e in remote.entries) {
    if (registerLwwReplaces(
      sem,
      current: local[e.key],
      incoming: e.value,
      nowMs: nowMs,
    )) {
      pull[e.key] = registerWithCappedStamp(sem, e.value, nowMs: nowMs);
    }
  }
  for (final MapEntry<String, V> e in local.entries) {
    if (pull.containsKey(e.key)) continue;
    if (registerLwwReplaces(
      sem,
      current: remote[e.key],
      incoming: e.value,
      nowMs: nowMs,
    )) {
      push[e.key] = e.value;
    }
  }
  return (pull: pull, push: push);
}
