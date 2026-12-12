/// 内置引擎 resume 的保留登记：「谁持有这颗种子」由各持有者分别登记，保留集合
/// 由登记派生（并集），不再由调用方手工拼集合。
///
/// 剪枝语义是「resume 目录减去保留集合」，所以保留集合少拼一个持有者、或者某个
/// 持有者还没报就剪，都会静默删掉续传数据。这里把两件事收进结构：
/// - 每个宿主在建登记表时**声明**它有哪些持有者（[TorrentRetentionLedger] 的
///   `holders`）。只要还有声明过的持有者没报过，[TorrentRetention.keep] 就是 null，
///   剪枝 / 恢复一律拒绝——完整性由登记结构保证，不靠启动顺序注释。
/// - 每个持有者每次报的是**它自己的全量**（[TorrentRetentionLedger.report]），撤销
///   与新增一视同仁，不需要「新租约先并进去、撤销等下一轮刷新」这类补丁。
///
/// 新增一种持有者 = 在 [TorrentRetentionHolder] 加一个值，并在声明它的宿主里报。
/// 持久化的持有登记（按 hash 记 owner、release 才删 resume）属于后续的数据迁移。
///
/// 与设计系统无关的纯 Dart 值层（可跨 isolate 传递）。
library;

/// 持有内置引擎种子的一类子系统。
enum TorrentRetentionHolder {
  /// Drift 视频 / 发现下载任务（`loadEmbeddedTorrentResumeIds`）。
  downloadJobs(perDataGeneration: true),

  /// 已配对设备借本机引擎下载时登记的租约（`PeerTorrentLeaseStore`）。进程级，
  /// 不随库换代。
  peerLeases(perDataGeneration: false),

  /// app 侧 v182 留下、还没被下载管线接管的旧 JSON 下载计划（宿主步骤
  /// `n1/legacy_plans_final` 未提交，或内容坏进了隔离区；`pendingLegacyPlanTorrentIds`）。
  /// 旧计划系统本身已删，服务端没有。跟数据根走。
  legacyPlans(perDataGeneration: true);

  const TorrentRetentionHolder({required this.perDataGeneration});

  /// 这类持有者报的集合属于某一代数据（库 / 数据根）：换代时作废，新一代重新
  /// 报过之前登记不完整（[TorrentRetentionLedger.startDataGeneration]）。
  final bool perDataGeneration;
}

/// 某一时刻的保留集合（不可变）。[keep] 为 null = 登记还不完整（有声明过的持有者
/// 没报过）：剪枝与恢复都必须拒绝，与「真的一个都不留」（空集合）区分开。
final class TorrentRetention {
  const TorrentRetention._(this.keep);

  /// 还没有任何完整登记。
  static const TorrentRetention incomplete = TorrentRetention._(null);

  /// 完整登记的保留集合（内部一律小写：info hash 的大小写只是书写差异，调用方
  /// 大小写不一致的后果是「全不匹配 → 全删」，不能靠约定）。
  factory TorrentRetention.of(Iterable<String> hashes) => TorrentRetention._(
    <String>{for (final String hash in hashes) hash.trim().toLowerCase()},
  );

  /// 完整时的保留集合；null = 不完整。
  final Set<String>? keep;

  bool get complete => keep != null;

  @override
  bool operator ==(Object other) {
    if (other is! TorrentRetention) return false;
    final Set<String>? a = keep;
    final Set<String>? b = other.keep;
    if (a == null || b == null) return a == b;
    return a.length == b.length && a.containsAll(b);
  }

  @override
  int get hashCode =>
      keep == null ? null.hashCode : Object.hashAllUnordered(keep!);

  @override
  String toString() => keep == null
      ? 'TorrentRetention.incomplete'
      : 'TorrentRetention(${keep!.length})';
}

/// 一个宿主（app / 服务端）的保留登记表。
final class TorrentRetentionLedger {
  TorrentRetentionLedger(Set<TorrentRetentionHolder> holders)
    : holders = Set<TorrentRetentionHolder>.unmodifiable(holders);

  /// 本宿主声明的持有者。全部报过之后登记才完整。
  final Set<TorrentRetentionHolder> holders;

  final Map<TorrentRetentionHolder, Set<String>> _reported =
      <TorrentRetentionHolder, Set<String>>{};

  /// [holder] 报自己此刻持有的**全部** hash（覆盖它上一次报的）。返回报完之后的
  /// 保留集合。没声明过的持有者报进来是装配错误，直接抛。
  TorrentRetention report(
    TorrentRetentionHolder holder,
    Iterable<String> hashes,
  ) {
    if (!holders.contains(holder)) {
      throw ArgumentError.value(
        holder,
        'holder',
        'not declared by this retention ledger',
      );
    }
    _reported[holder] = <String>{
      for (final String hash in hashes) hash.trim().toLowerCase(),
    };
    return current;
  }

  /// 当前保留集合：有声明过的持有者没报过 → [TorrentRetention.incomplete]。
  TorrentRetention get current {
    if (!holders.every(_reported.containsKey)) {
      return TorrentRetention.incomplete;
    }
    return TorrentRetention.of(<String>{
      for (final Set<String> hashes in _reported.values) ...hashes,
    });
  }

  /// 换一代数据（换库 / 数据根）：作废属于上一代的报告
  /// （[TorrentRetentionHolder.perDataGeneration]），新一代这些持有者重新报过之前
  /// 登记不完整，宿主按旧一代的集合剪枝 / 恢复的路被结构堵死。进程级持有者
  /// （远程租约）的报告不受影响。
  void startDataGeneration() => _reported.removeWhere(
    (TorrentRetentionHolder holder, Set<String> _) => holder.perDataGeneration,
  );
}
