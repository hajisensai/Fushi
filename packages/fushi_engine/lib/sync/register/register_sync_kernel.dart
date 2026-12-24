/// 进度类寄存器的跨设备三方同步内核（register-three-way-kernel）：待确认行、前置条件
/// 写、抬戳、比较后写入、按 host 分槽的基线，对所有寄存器种类只有这一份实现。
///
/// 协议的每一次加固（BUG-3528 写入落地确认丢失、BUG-3537 比较后写入、BUG-4431 只认
/// host 确认、BUG-4432 前置条件、BUG-4434 基线按 host 分槽、BUG-3367 毒戳）都只改
/// 这里，书 / 视频 / 有声书一起生效；此前每种值各写一份 decide / pushLocal /
/// alignSynced，修一处要逐份移植，漏移植就成了下一个 BUG。
///
/// IO 注入：
/// - [RegisterLocalStore]：本端读、比较后写入（落地 / 只抬戳）；
/// - [PreconditionedRegisterRemote]：远端读、带前置条件的写（回执 [LivePushStatus]）、
///   绑定作用域（给出基线槽 [RegisterSlot]）。
///
/// - [RegisterEntryLock]：条目资源锁（BUG-4432），内核自己持锁的入口（[RegisterSyncKernel.reportLive]）
///   与调用方要在同一把锁里跑的整段（[RegisterSyncKernel.withEntryLock]）都走它。
///
/// 只有支持「带前置条件的写」的远端能驱动本内核：云文件箱只有「读 + 无条件写」，它
/// 复用纯判定（[decideRegisterThreeWay]）、基线槽的读与记（[RegisterBaselineStore]）与
/// 落地截戳（[registerWithCappedStamp]），不接这里的推送状态机——类型上就接不进来，不靠
/// 运行时开关。
library;

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/register/register_semantics.dart';
import 'package:meta/meta.dart';

/// 一次带前置条件的远端写入的结局（BUG-4431）。
enum LivePushStatus {
  /// 远端确认停在上报值：调用方可以记基线。
  confirmed,

  /// 远端没采纳（较新戳胜出 / 回执不可识别）：不记基线。
  rejected,

  /// 远端没有这个条目、也没有它的 progress-only 记录，这次也没建（没请求
  /// `createProgressOnly`，或远端不认识这项能力）：同 [rejected] 处理（不记基线），
  /// 调用方据此判断「对端缺这本书」而不是「对端拒收了旧值」。
  hostMissing,

  /// 请求了 `createProgressOnly`，但远端的 progress-only 记录已到上限
  /// （`progressOnlyLimitReached`）：同 [rejected] 处理，并在同步报告里提示。
  hostLimitReached,

  /// 远端此刻的值已不是判定时读到的那份（对端在判定后又写过）：不写、不记基线，
  /// 交给下一轮按新事实重新判定。
  superseded,
}

/// 实时上报（[RegisterSyncKernel.reportLive]）的结局（BUG-4431）。
enum LiveReportResult {
  /// 远端确认停在上报值，基线已推进。
  confirmed,

  /// 远端没采纳或已被别的设备改写：基线不动，交给下一轮 sweep 判定。
  held,
}

/// 一个内核实例绑定的基线槽：`sync_baselines` 里的**存储**维度（逻辑维度挂上远端作用域
/// 后缀，BUG-4434）。维度键与存法冻结，由适配层按既有规则算出。
final class RegisterSlot {
  const RegisterSlot({
    required this.baseDimension,
    required this.pendingDimension,
  });

  /// 「上次两端达成一致的值」的存储维度。
  final String baseDimension;

  /// 「已发出、尚未确认」的推送值的存储维度（BUG-3528）。
  final String pendingDimension;
}

/// 一轮 sweep 开头一次读齐的基线与「待确认」基线（assetKey → 落库形态）。
typedef RegisterBaselineSnapshot = ({
  Map<String, int> baselines,
  Map<String, int> pending,
});

/// 一个基线槽（`sync_baselines` 里一个存储维度，外加可选的「待确认」维度）的读与记。
/// 寄存器的基线只经这里落库：互联 live 的 [RegisterSyncKernel] 与云文件箱进度共用，
/// 「记基线即作废待确认行」这类纪律只写一次。
final class RegisterBaselineStore<V, B> {
  const RegisterBaselineStore({
    required FushiDatabase db,
    required this.semantics,
    required this.baseDimension,
    this.pendingDimension,
  }) : _db = db;

  final FushiDatabase _db;

  /// 值语义（基线的编解码）。
  final RegisterSemantics<V, B> semantics;

  /// 「上次两端达成一致的值」的存储维度。
  final String baseDimension;

  /// 「已发出、尚未确认」的推送值的存储维度；远端没有待确认语义（云文件箱）时为 null。
  final String? pendingDimension;

  /// [assetKey] 的基线（没有 → null）。
  Future<B?> read(String assetKey) async => semantics.baselineFromStored(
    await _db.getSyncBaseline(assetKey, baseDimension),
  );

  /// [assetKey] 的「待确认」值（没有，或本槽无待确认维度 → null）。
  Future<B?> readPending(String assetKey) async {
    final String? dim = pendingDimension;
    if (dim == null) return null;
    return semantics.baselineFromStored(
      await _db.getSyncBaseline(assetKey, dim),
    );
  }

  /// 记下两端此刻达成一致的基线；同时作废「待确认」行（两端已对齐，它不再携带信息）。
  Future<void> record(String assetKey, B agreed) async {
    await _db.setSyncBaseline(
      assetKey,
      baseDimension,
      semantics.encodeBaseline(agreed),
    );
    await dropPending(assetKey);
  }

  /// 批量补上还没有基线的条目（assetKey → 两端一致的值），一次写完；已有基线的不动。
  /// 不碰「待确认」行：它对应的推送是否到达，仍由下一次判定按远端的值核对。
  Future<void> recordMissing(Map<String, B> agreed) =>
      _db.insertMissingSyncBaselines(baseDimension, <String, int>{
        for (final MapEntry<String, B> e in agreed.entries)
          e.key: semantics.encodeBaseline(e.value),
      });

  /// 记下「待确认」值。本槽没有待确认维度时是编程错误。
  Future<void> recordPending(String assetKey, B value) => _db.setSyncBaseline(
    assetKey,
    pendingDimension!,
    semantics.encodeBaseline(value),
  );

  /// 删「待确认」行。
  Future<void> dropPending(String assetKey) async {
    final String? dim = pendingDimension;
    if (dim != null) await _db.deleteSyncBaseline(assetKey, dim);
  }

  /// 一次读齐本槽全部条目的基线与「待确认」基线（两条查询）。
  Future<RegisterBaselineSnapshot> snapshot() async {
    final String? dim = pendingDimension;
    return (
      baselines: await _db.getSyncBaselinesForDimension(baseDimension),
      pending: dim == null
          ? const <String, int>{}
          : await _db.getSyncBaselinesForDimension(dim),
    );
  }
}

/// 一个条目的资源锁（BUG-4432）：同一条目的「读基线 / 本端 → 判定 → 写远端 / 本端 →
/// 记基线」必须原子，锁罩住网络往返。由适配层按既有资源键实现（书锁 / 播放位置锁）。
abstract interface class RegisterEntryLock<K> {
  /// 拿到 [key] 的条目锁后跑 [body]，结束（含抛错）时释放。不可重入。
  Future<T> withEntryLock<T>(K key, Future<T> Function() body);
}

/// 一条寄存器一次完整同步的结局（[RegisterSyncKernel.syncOne]）。
///
/// [local] / [remote] 是判定用的两端值；[localChanged] = 本端是否被改写（落地远端值或
/// 对齐时间戳）；[push] = 推送了本端时远端的结论（未推送为 null）。
typedef RegisterSyncStep<V> = ({
  RegisterSyncAction action,
  V local,
  V remote,
  bool localChanged,
  LivePushStatus? push,
});

/// 本端存储适配：键 [K] 的本端值 [V] 的读与比较后写入。
abstract interface class RegisterLocalStore<K, V> {
  /// [key] 在 `sync_baselines` 里的 assetKey（冻结的 wire / 资产键）。
  String assetKeyOf(K key);

  /// 本端当前值（无记录 = 时间戳为 0 的值）。
  Future<V> read(K key);

  /// 远端值落到本端：仅当本端时间戳仍是判定时读到的 [expected] 的时间戳才写
  /// （读-比较-写同一事务，BUG-3537）。返回是否真的写了。
  Future<bool> landIfUnchanged(K key, V value, {required V expected});

  /// 推送被远端确认后把本端对齐到远端写后的时间戳 [landed]（位置与本端相同）：同样
  /// 比较后写入；只抬戳的种类不得把这次对齐当成一次新的使用写进别的列（BUG-1542）。
  Future<void> restampIfUnchanged(K key, V landed, {required V expected});
}

/// 支持带前置条件写入的远端（互联 host live 端点；老 host 由传输层兼容层模拟）。
abstract interface class PreconditionedRegisterRemote<K, V, B> {
  /// 绑定到此刻的远端（不发请求），给出基线槽；一个内核实例一生只调一次。
  Future<RegisterSlot> bind();

  /// 远端当前值（无记录 = 时间戳为 0 的值）；会话已换远端时抛。
  Future<V> read(K key);

  /// 同步核对会话仍连着绑定的远端（不发请求），否则抛。
  void checkBound();

  /// 核对会话仍连着绑定的远端（会话未解析时可能发请求），否则抛。
  Future<void> verifyBound();

  /// 带前置条件的写：远端此刻的值须停在 [expected] 某个基线上。网络错误 / 超时照常抛
  /// （调用方保留「待确认」行，BUG-3528）。[hostNow] = 远端写后的值（读不到为 null）。
  Future<({LivePushStatus status, V? hostNow})> write(
    K key,
    V value, {
    required List<B> expected,
  });
}

/// 进度类寄存器的三方同步内核。一个实例一生只绑一台远端（[bind]），基线读写都落那台
/// 远端的槽，远端读写都钉住它；sweep 每轮、弹窗每次加载各建新实例。
///
/// 条目锁（BUG-4432）：「读基线 / 本端 → 判定 → 写远端 / 本端 → 记基线」必须原子。
/// 内核自己发起的整段（[reportLive]）在内核里拿 [RegisterEntryLock]；sweep、开播、弹窗
/// 这类「读远端 → [syncOne] / [pushLocal] / [applyRemote] / [alignSynced]」的整段由调用方
/// 用 [withEntryLock]（同一把锁）罩住——锁不可重入，那几个步骤本身不再拿锁。
base class RegisterSyncKernel<K, V, B> {
  RegisterSyncKernel({
    required FushiDatabase db,
    required this.semantics,
    required RegisterLocalStore<K, V> local,
    required PreconditionedRegisterRemote<K, V, B> remote,
    required RegisterEntryLock<K> lock,
  }) : _db = db,
       _local = local,
       _remote = remote,
       _lock = lock;

  final FushiDatabase _db;

  /// 值语义。
  final RegisterSemantics<V, B> semantics;
  final RegisterLocalStore<K, V> _local;
  final PreconditionedRegisterRemote<K, V, B> _remote;
  final RegisterEntryLock<K> _lock;

  Future<void>? _binding;
  RegisterBaselineStore<V, B>? _store;

  /// 绑到会话此刻所连的远端（BUG-4434）。同一实例只绑一次（并发调用 await 同一个）；
  /// 失败下次重试。不发请求。
  Future<void> bind() => _binding ??= _remote.bind().then(
    (RegisterSlot slot) {
      _store = RegisterBaselineStore<V, B>(
        db: _db,
        semantics: semantics,
        baseDimension: slot.baseDimension,
        pendingDimension: slot.pendingDimension,
      );
    },
    onError: (Object e, StackTrace st) {
      _binding = null;
      Error.throwWithStackTrace(e, st);
    },
  );

  /// 在 [key] 的条目锁里跑 [body]（BUG-4432）。锁不可重入：[body] 里不能再调
  /// [reportLive]。
  Future<T> withEntryLock<T>(K key, Future<T> Function() body) =>
      _lock.withEntryLock(key, body);

  /// 测试入口：绑定后的基线存储维度。
  @visibleForTesting
  Future<String> storageDimensionForTest() async {
    await bind();
    return _store!.baseDimension;
  }

  /// 测试入口：绑定后的「待确认」存储维度。
  @visibleForTesting
  Future<String> pendingStorageDimensionForTest() async {
    await bind();
    return _store!.pendingDimension!;
  }

  RegisterBaselineStore<V, B> get _baselines => _store!;

  /// 本端当前值。
  Future<V> localValue(K key) => _local.read(key);

  /// 绑定的远端当前值；会话已换远端时抛。
  Future<V> remoteValue(K key) async {
    await bind();
    return _remote.read(key);
  }

  /// 核对会话仍连着绑定的远端，否则抛。会话已解析时不发请求。
  Future<void> verifyBoundHost() async {
    await bind();
    await _remote.verifyBound();
  }

  /// 与绑定的远端上次达成一致的基线（没有 → null）。
  Future<B?> baseline(K key) async {
    await bind();
    return _baselines.read(_local.assetKeyOf(key));
  }

  Future<B?> _pending(K key) => _baselines.readPending(_local.assetKeyOf(key));

  /// 一次读齐全部条目的基线与「待确认」基线（两条查询），供 sweep 在内存里判定
  /// [isSettled]，免逐条读。
  Future<RegisterBaselineSnapshot> loadBaselineSnapshot() async {
    await bind();
    return _baselines.snapshot();
  }

  /// 两端已完全收敛、这一轮无事可做：两端值与时间戳都相同、基线已等于该值、没有
  /// 「待确认」推送（无值种类两端都空也算）。
  ///
  /// 此时原路径是 [decide] → synced → [alignSynced]：不写远端、不落本端，只把同一个
  /// 基线重写一遍——净效果为零。任何一项不成立都不算收敛，调用方回到原路径逐条重读、
  /// 判定、落地。
  bool isSettled(
    K key, {
    required V local,
    required V remote,
    required RegisterBaselineSnapshot snapshot,
  }) {
    if (!semantics.stamplessCarriesValue &&
        semantics.isStampless(local) &&
        semantics.isStampless(remote)) {
      return true;
    }
    return _agree(key, local: local, remote: remote, snapshot: snapshot) &&
        snapshot.baselines[_local.assetKeyOf(key)] ==
            semantics.encodeBaseline(semantics.baselineOf(local));
  }

  /// 两端值与时间戳都相同、没有「待确认」推送。
  bool _agree(
    K key, {
    required V local,
    required V remote,
    required RegisterBaselineSnapshot snapshot,
  }) =>
      !snapshot.pending.containsKey(_local.assetKeyOf(key)) &&
      semantics.stampOf(local) == semantics.stampOf(remote) &&
      semantics.samePosition(local, remote) &&
      semantics.sameValue(local, remote);

  /// 两端已经一致，只差这台远端的基线从没记过（首次配对、换了 host、升级前的库）。
  ///
  /// 此时原路径是逐条重读远端 → [decide] → synced → [alignSynced]：不写远端、不落本端，
  /// 唯一的效果是记下这份双方都有的值——攒起来经 [backfillBaselines] 一次写完即可，
  /// 不值得每条一次往返。毒戳（远在未来）不算：原路径会把截过的戳推给远端。
  ///
  /// [remote] 必须是**绑定的那台远端**给的（BUG-4434）：清单取自绑定之前时，由调用方
  /// 核对会话自那时起没换过远端。
  bool lacksOnlyBaseline(
    K key, {
    required V local,
    required V remote,
    required RegisterBaselineSnapshot snapshot,
  }) =>
      snapshot.baselines[_local.assetKeyOf(key)] == null &&
      _agree(key, local: local, remote: remote, snapshot: snapshot) &&
      trustedStoredSyncStamp(
            semantics.stampOf(local),
            nowMs: DateTime.now().millisecondsSinceEpoch,
          ) ==
          semantics.stampOf(local);

  /// 一次补齐 [agreed]（[lacksOnlyBaseline] 判定为真的条目 → 两端一致的值）的基线。
  ///
  /// 不拿条目锁也安全：只插入缺的行，判定之后实时上报 / 弹窗已记下的基线原样保留；
  /// 期间两端任何一边又动过，「双方曾在这个值上一致」仍然成立，下一次三方判定正是
  /// 要拿它当起点。写之前核对会话仍连着绑定的远端，换了就抛、一条都不写。
  Future<void> backfillBaselines(Map<K, V> agreed) async {
    if (agreed.isEmpty) return;
    await bind();
    _remote.checkBound();
    await _baselines.recordMissing(<String, B>{
      for (final MapEntry<K, V> e in agreed.entries)
        _local.assetKeyOf(e.key): semantics.baselineOf(e.value),
    });
  }

  /// 三方判定的唯一入口：sweep、开播与冲突弹窗都走这里，不各自读基线。
  ///
  /// 「写入落地、确认丢失」（BUG-3528）：远端慢时写入在远端已经提交，客户端却等到
  /// 超时，基线停在更早的值；下一轮两端都偏离旧基线——远端那份其实是本机自己的写入
  /// ——被判成冲突。所以推送前先记一条「待确认」值；这里发现远端正停在它上面，说明
  /// 那次写入确实到了，把它提升为基线再判定（[effectiveRegisterBaseline]）。
  Future<RegisterSyncAction> decide(
    K key, {
    required V local,
    required V remote,
  }) async {
    final B? recorded = await baseline(key);
    final B? pending = await _pending(key);
    final bool landed = registerPendingLanded(
      semantics,
      base: recorded,
      pending: pending,
      remote: remote,
    );
    if (landed) await recordBaseline(key, semantics.baselineOf(remote));
    return decideRegisterThreeWay(
      semantics,
      local: local,
      remote: remote,
      base: landed ? pending : recorded,
    );
  }

  /// 一条的完整三方同步：重读本端 → [decide] → 推送 / 落地 / 对齐。[remote] 是调用方
  /// 刚从绑定的远端读到的值，同时作推送的前置条件（BUG-4432）。冲突时两端都不写，
  /// 由调用方上报。
  Future<RegisterSyncStep<V>> syncOne(K key, {required V remote}) async {
    final V local = await _local.read(key);
    final RegisterSyncAction action = await decide(
      key,
      local: local,
      remote: remote,
    );
    final List<B> expected = <B>[semantics.baselineOf(remote)];
    bool localChanged = false;
    LivePushStatus? push;
    switch (action) {
      case RegisterSyncAction.synced:
        // BUG-686：只对齐时间戳的拉取也要让调用方刷新（书架进度条）。
        localChanged = await alignSynced(
          key,
          local: local,
          remote: remote,
          expected: expected,
        );
      case RegisterSyncAction.pushLocal:
        push = (await pushLocal(
          key,
          local: local,
          remote: remote,
          expected: expected,
        )).status;
      case RegisterSyncAction.applyRemote:
        // BUG-3537：判定后本地被改写则不落地（比较后写入），不计「已拉取」。
        localChanged = await applyRemote(key, remote, local: local);
      case RegisterSyncAction.conflict:
        break;
    }
    return (
      action: action,
      local: local,
      remote: remote,
      localChanged: localChanged,
      push: push,
    );
  }

  /// 记下两端此刻达成一致的基线；同时作废「待确认」推送（两端已对齐，它不再携带信息）。
  Future<void> recordBaseline(K key, B agreed) async {
    await bind();
    await _baselines.record(_local.assetKeyOf(key), agreed);
  }

  /// 推送前记下「待确认」值（见 [decide]）。先核对会话仍连着绑定的远端：换了远端就
  /// 不在这台远端的槽里留一条注定不会发出的「待确认」行（BUG-4434）。
  Future<void> _recordPending(K key, V value) {
    _remote.checkBound();
    return _baselines.recordPending(
      _local.assetKeyOf(key),
      semantics.baselineOf(value),
    );
  }

  /// 删「待确认」行：这次推送远端明确没采纳（BUG-4431），它不再携带信息。
  Future<void> _dropPending(K key) =>
      _baselines.dropPending(_local.assetKeyOf(key));

  /// 本端胜出：推给远端，**远端确认**后本端对齐到远端写后的时间戳、记基线（BUG-4431）。
  /// 返回推送结局与落定的值（确认时带远端写后的戳）。
  ///
  /// 时间戳纪律：远端 PUT 是防御性的「较新时间戳者胜」，所以本端戳不新于远端时抬到
  /// `max(远端可信戳 + 1, now)`，抬的是「决定时刻」，位置一字不改。远端已存的超限毒戳按
  /// 0 比较，结果截到 [capFutureSyncStamp]——否则 `毒戳 + 1` 会写进本端、扩散到各端
  /// （BUG-3367）。
  ///
  /// 前置条件「远端仍停在判定时读到的 [remote]」：确认 → 对齐 + 记基线；rejected /
  /// superseded → 删「待确认」行，不动本端、不记基线；抛异常 → 「待确认」行保留
  /// （BUG-3528）。[expected] 是写者「判定时看到的远端值」的基线，省略 =
  /// `[baselineOf(remote)]`；对比弹窗传加载时展示给用户的那份（BUG-4432）。
  Future<({LivePushStatus status, V agreed})> pushLocal(
    K key, {
    required V local,
    required V remote,
    List<B>? expected,
    int? nowMs,
  }) async {
    await bind();
    final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final int remoteTs = trustedStoredSyncStamp(
      semantics.stampOf(remote),
      nowMs: now,
    );
    int ts = semantics.stampOf(local);
    if (ts <= remoteTs) {
      ts = remoteTs + 1;
      if (now > ts) ts = now;
    }
    ts = capFutureSyncStamp(ts, nowMs: now);
    final V agreed = semantics.withStamp(local, ts);
    await _recordPending(key, agreed);
    final ({LivePushStatus status, V? hostNow}) pushed = await _remote.write(
      key,
      agreed,
      expected: expected ?? <B>[semantics.baselineOf(remote)],
    );
    if (pushed.status != LivePushStatus.confirmed) {
      await _dropPending(key);
      return (status: pushed.status, agreed: agreed);
    }
    // 远端可能把戳再抬过（前置条件命中时取 max(上报戳, 已存戳 + 1)），本端对齐到远端
    // 写后的戳，下一轮两端戳相同、不再重复对齐。
    final V? hostNow = pushed.hostNow;
    final int hostTs = capFutureSyncStamp(
      hostNow == null ? ts : semantics.stampOf(hostNow),
      nowMs: now,
    );
    final V landed = semantics.withStamp(agreed, hostTs);
    if (hostTs != semantics.stampOf(local)) {
      // 比较后写入（BUG-3537）：推送期间本端若已被改写，抬戳对齐作废——本端留着更新的
      // 那份，下一轮它偏离基线、照常再推。远端已确认停在 [agreed]，基线照记。
      await _local.restampIfUnchanged(key, landed, expected: local);
    }
    await recordBaseline(key, semantics.baselineOf(agreed));
    return (status: LivePushStatus.confirmed, agreed: landed);
  }

  /// 远端胜出：落回本端，记基线。返回是否真的落地。
  ///
  /// 落地是「比较后写入」（BUG-3537）：判定与这里之间本端可能已被本机写进更新的值；
  /// 时间戳一变这次判定作废——不落地、不记基线，交给下一轮按新的本地事实重新判定。
  /// 落到本端的时间戳截到 [capFutureSyncStamp]：远端的超限毒戳不进本端；之后两端戳
  /// 不同，下一轮 [alignSynced] 把本端可信戳推回远端，毒戳就此自愈。
  Future<bool> applyRemote(K key, V remote, {required V local}) async {
    await bind();
    final bool landed = await _local.landIfUnchanged(
      key,
      registerWithCappedStamp(
        semantics,
        remote,
        nowMs: DateTime.now().millisecondsSinceEpoch,
      ),
      expected: local,
    );
    if (landed) await recordBaseline(key, semantics.baselineOf(remote));
    return landed;
  }

  /// 两端位置一致、只是时间戳（或同一位置上的精确锚）不同：把较新的一份对齐到另一端，
  /// 记基线。返回本端是否被改写。
  ///
  /// 比较按两端的可信戳（[compareRegisterLww]）：任一端的超限毒戳都按 0。远端的毒戳输给
  /// 本端真实的戳、把本端戳推给远端；本端的毒戳输给远端真实的戳，本端被对齐到远端——
  /// 落到本端的是远端的可信戳（[registerWithTrustedStamp]），本端不会被对齐成毒戳。同戳时本端胜；同戳而本端带着远端没有的
  /// 精确锚，也推给远端。远端判定后被改写（superseded）则这次判定作废，不记基线；
  /// 远端拒收（rejected）不影响「两端位置一致」这一事实，基线照记。[expected] 同
  /// [pushLocal]。
  Future<bool> alignSynced(
    K key, {
    required V local,
    required V remote,
    List<B>? expected,
  }) async {
    if (!semantics.stamplessCarriesValue &&
        semantics.isStampless(local) &&
        semantics.isStampless(remote)) {
      return false;
    }
    await bind();
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    final V trustedRemote = registerWithTrustedStamp(
      semantics,
      remote,
      nowMs: nowMs,
    );
    final bool remoteWins =
        compareRegisterLww(semantics, trustedRemote, local, nowMs: nowMs) > 0;
    final V winner = remoteWins ? trustedRemote : local;
    if (!remoteWins &&
        (semantics.stampOf(local) > semantics.stampOf(trustedRemote) ||
            !semantics.sameValue(local, trustedRemote))) {
      final ({LivePushStatus status, V? hostNow}) pushed = await _remote.write(
        key,
        local,
        expected: expected ?? <B>[semantics.baselineOf(remote)],
      );
      if (pushed.status == LivePushStatus.superseded) {
        await _dropPending(key);
        return false;
      }
    }
    bool localChanged = false;
    if (remoteWins) {
      // 比较后写入（BUG-3537）：本地在判定后被改写就不对齐，下一轮再说。位置一致
      // 这件事在判定时成立、远端也停在这个位置，基线照记。
      localChanged = await _local.landIfUnchanged(key, winner, expected: local);
    }
    await recordBaseline(key, semantics.baselineOf(winner));
    return localChanged;
  }

  /// 本端实时上报（播放页节流回调）：本端值 [live] 已写进本地，这里推给远端，**远端
  /// 确认**后把基线推进到上报值（BUG-4431）。同时带回最后读到的基线（held 时调用方记下
  /// 它，基线被 sweep / 弹窗改写后才恢复上报）。
  ///
  /// 实时上报本身就是「两端在这个值达成一致」，不推进基线的话，A 串流到 600（远端 600、
  /// 基线仍停在旧的 100）→ B 从 600 接着看到 900 → A 下轮 sweep 见两端都偏离基线，会把
  /// 顺序接力误判成分叉而弹冲突（BUG-3367）。
  ///
  /// 前置条件 = 基线与「待确认」值里非空的那些：远端仍停在两端上次一致的值（或本机上一次
  /// 已发出的值）上，说明期间没有别的设备写过，上报可以接续推进——即使远端的戳因时钟差
  /// 比本机新。远端已被第三台设备改写 → 不写、不记基线，返回 held。
  ///
  /// 两者都没有（从未同步过）：现读远端跑一次 [decide]——synced 只记基线，pushLocal 以
  /// 读到的远端值为前置条件推送，applyRemote / conflict 不写（使用中不把远端值落到本端），
  /// 返回 held。
  ///
  /// 整段在该条目的条目锁里跑（[RegisterEntryLock]，BUG-4432）：锁罩住网络往返，远端的
  /// 写入顺序与基线的写入顺序一致——否则先确认的写可能后记基线，把基线倒退；sweep /
  /// 弹窗也不会拿各自的旧判定与它交错落地。锁由内核自己拿，不靠调用方约定；已持该条目
  /// 锁的调用方（锁不可重入）不能调它。
  Future<({LiveReportResult result, B? baseline})> reportLive(K key, V live) =>
      _lock.withEntryLock(key, () => _reportLiveUnderLock(key, live));

  Future<({LiveReportResult result, B? baseline})> _reportLiveUnderLock(
    K key,
    V live,
  ) async {
    final B? base = await baseline(key);
    final B? pending = await _pending(key);
    final List<B> expected = <B>[
      if (base != null) base,
      if (pending != null &&
          (base == null ||
              semantics.encodeBaseline(pending) !=
                  semantics.encodeBaseline(base)))
        pending,
    ];
    if (expected.isEmpty) {
      final V remote = await remoteValue(key);
      switch (await decide(key, local: live, remote: remote)) {
        case RegisterSyncAction.synced:
          final B agreed = semantics.baselineOf(live);
          await recordBaseline(key, agreed);
          return (result: LiveReportResult.confirmed, baseline: agreed);
        case RegisterSyncAction.pushLocal:
          expected.add(semantics.baselineOf(remote));
        case RegisterSyncAction.applyRemote:
        case RegisterSyncAction.conflict:
          // decide 可能刚把「待确认」提升成基线：held 记的是此刻的基线。
          return (result: LiveReportResult.held, baseline: await baseline(key));
      }
    }
    await _recordPending(key, live);
    final ({LivePushStatus status, V? hostNow}) pushed = await _remote.write(
      key,
      live,
      expected: expected,
    );
    if (pushed.status != LivePushStatus.confirmed) {
      await _dropPending(key);
      return (result: LiveReportResult.held, baseline: base);
    }
    final B agreed = semantics.baselineOf(live);
    await recordBaseline(key, agreed);
    return (result: LiveReportResult.confirmed, baseline: agreed);
  }
}
