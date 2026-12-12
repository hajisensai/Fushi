/// 开库上下文 [DatabaseHostContext]（第 3 批 P0，设计
/// `docs/specs/2026-12-01-batch3-single-migration.md` §2.3）。
///
/// v183 迁移要判「一个绝对路径属于哪个根」（D2）、要知道偏好键是设置还是状态（F5），
/// 这些事实只有开库的宿主知道。以前开库只给一个目录，迁移拿不到它们，于是路径改写
/// 散在 21 个 rebaser 里、偏好版本号对状态键也抬。现在 `FushiDatabase` 的每个生产构造器
/// 都**必填**本上下文，漏传编译不过：
///
/// | 开库方 | 上下文来源 |
/// |---|---|
/// | app 主进程 / `:popup` / SRS 写入宿主 | `AppPaths` 解析后的根 + app 偏好登记表 |
/// | 服务端 | `ServerPaths` 的根 + 服务端偏好登记表 |
/// | 备份恢复 / 合并打开包内库 | [DatabaseHostContext.forBackupBlob]：包里记录的**源设备**根 |
/// | 数据根迁移、测试 | 显式构造 |
///
/// 只在 v183 段与 F5 写入口用到它；运行期解析 `StoredPath` 走引擎的根注册表，不经它。
/// 根表是**惰性**的（[DatabaseHostContext.resolveRoots]）：只有真要改写路径的 v183 段
/// 才去解析平台目录，普通开库不碰 `path_provider`；上下文本身可跨 isolate 发送。
library;

import 'package:fushi_failures/fushi_failures.dart' show ContractError;
import 'package:meta/meta.dart' show visibleForTesting;
import 'package:path/path.dart' as p;

import '../prefs/pref_key.dart';
import '../storage/managed_area.dart';
import '../storage/storage_root_id.dart';
import '../storage/stored_path.dart';

/// v183 宿主布局步骤把 v182 散在某个根**顶层**、文件名匹配 [names] 的文件收进同一个根下的
/// 目录 [directory]（设计 §2.5 H1 `d2/layout_app` / H2 `d2/layout_server`：本地发音库副本
/// `<support>/local_audio_<n>.db` → `<support>/local_audio/`）。
///
/// 这是 v182 → v183 一跳的「顶层副本 → 库目录」规则本身（[relocate]），**不进 v183 库段**：
/// 改值与搬文件必须在同一个提交点（设计 §2.5 文件步骤纪律），库段却可能由不跑宿主步骤的进程
/// 执行（Android `:popup` 可能先于主进程升级库），段里先改值，文件要等主进程跑完宿主步骤才到，
/// 这个窗口里读者按新值找不到文件。所以由各接收 v182 形态值的入口在文件就位的同一处套用：
/// - 本机库 / 服务端库：宿主步骤的 `apply`（与账本同一个事务），随后 `finish` 搬文件；
/// - 格式 1（v182）备份包内库：包内库迁到 v183 之后（包里的副本随后直接解进库目录）；
/// - 旧版 Profile 文档入站。
///
/// 声明只在一处（两个宿主共用引擎里的同一份，引擎的 `relocateV182LocalAudioCopy` 第一步就是它）。
final class V182TopLevelRelocation {
  /// 见各字段。
  V182TopLevelRelocation({
    required this.root,
    required this.names,
    required this.directory,
  }) {
    if (directory.isEmpty || directory.startsWith('/')) {
      throw ContractError.value(directory, 'directory', 'relative path');
    }
  }

  /// 文件所在的根。
  final StorageRootId root;

  /// v182 落点的文件名（整名匹配）。
  final RegExp names;

  /// 收进去的目录（[root] 下的相对路径，`/` 分隔）。
  final String directory;

  /// [path] 若是 [root] 顶层、名字匹配 [names] 的文件，返回它在 [directory] 里的逻辑路径；
  /// 否则原样。
  StoredPath relocate(StoredPath path) => switch (path) {
    RootedPath(root: final StorageRootId at, :final String rel)
        when at == root && !rel.contains('/') && names.hasMatch(rel) =>
      StoredPath.inRoot(root, '$directory/$rel'),
    _ => path,
  };
}

/// 本次开库用来判「绝对路径属于哪个根」的根表：根 id → 该宿主上的绝对路径。
///
/// 宿主没有的根（app 的 `hostData`、服务端的 `platformSupport` …）不登记。
///
/// [pathAliases] 是本宿主上「同一处的另一种写法」（Android `/data/data/<包名>` 与
/// `/data/user/0/<包名>`）：它是宿主文件系统的事实，不是「旧」的提示，所以挂在根表上——
/// v183 迁移与运行期根注册表用的都是同一张根表，判根口径因此逐字节一致。
final class StorageRootTable {
  /// [roots] 的值必须是非空绝对路径（构造期只校验非空：平台差异由宿主负责）。
  ///
  /// [managedAreas] 是本宿主的受管区域表（受管文件账本 D3 用它判「这个文件是不是自家
  /// 放进区域里的」）；不登记账本的场合（备份包内库、内存测试库）留空。
  StorageRootTable(
    Map<StorageRootId, String> roots, {
    List<PathPrefixAlias> pathAliases = const <PathPrefixAlias>[],
    Map<StorageRootId, Set<String>> scopes =
        const <StorageRootId, Set<String>>{},
    ManagedAreaTable? managedAreas,
  }) : _roots = Map<StorageRootId, String>.unmodifiable(roots),
       pathAliases = List<PathPrefixAlias>.unmodifiable(pathAliases),
       _scopes = <StorageRootId, Set<String>>{
         for (final MapEntry<StorageRootId, Set<String>> e in scopes.entries)
           e.key: Set<String>.unmodifiable(<String>{
             for (final String name in e.value) name.toLowerCase(),
           }),
       },
       managedAreas = managedAreas ?? ManagedAreaTable.none {
    for (final MapEntry<StorageRootId, String> e in _roots.entries) {
      if (e.value.isEmpty) {
        throw ContractError.value(roots, 'roots', '${e.key.name} is empty');
      }
    }
  }

  /// 同一处的别名写法（见类文档）。
  final List<PathPrefixAlias> pathAliases;

  final Map<StorageRootId, Set<String>> _scopes;

  /// 本宿主的受管区域表（见构造器）。
  final ManagedAreaTable managedAreas;

  /// 同样的别名、作用域与区域、根换成 [roots]（`downloads` 这类由库里偏好决定的根补进来时用）。
  StorageRootTable withRoots(Map<StorageRootId, String> roots) =>
      StorageRootTable(
        roots,
        pathAliases: pathAliases,
        scopes: _scopes,
        managedAreas: managedAreas,
      );

  /// [root] 只覆盖的顶层项（小写基名）；null = 整个根。
  ///
  /// 逻辑路径 `fushi-root://<root>/<rel>` 的含义是「随根走」：根换位置（数据根迁移、换下载
  /// 根、散书并回）时只搬文件、库不动。所以一个根只能覆盖**会随它一起搬走**的那些顶层项：
  /// - 老安装扁平布局的 documents 根就是用户自己的 Documents（app 只搬自有顶层项），宿主
  ///   登记自有项作用域；
  /// - Android 落选书库根只并回自有项，宿主同样登记；
  /// - 下载根只有在线漫画 / 音乐插件两个域随根搬（torrent 做种不搬、发现页下载是暂存），
  ///   这是根本身的事实（[kDownloadsRootTopLevelEntries]），不由宿主决定。
  ///
  /// 作用域外的文件落在根目录下也不归这个根：换算器（`StoredPathMapper`）把它们交给更短的
  /// 根（例如默认下载根里的种子落到 documents 根）或落成 `fushi-ext:`。
  Set<String>? scopeOf(StorageRootId root) =>
      _scopes[root] ??
      (root == StorageRootId.downloads ? kDownloadsRootTopLevelEntries : null);

  /// 没有任何根（只用于不跑 v183 改写的场合：内存测试库、纯 schema 探针）。
  static final StorageRootTable none = StorageRootTable(
    const <StorageRootId, String>{},
  );

  final Map<StorageRootId, String> _roots;

  /// 已登记的根。
  Map<StorageRootId, String> get roots => _roots;

  /// [root] 在本宿主上的绝对路径；宿主没有这个根时为 null。
  String? pathOf(StorageRootId root) => _roots[root];
}

/// 宿主上同一处的两种写法：以 [alias] 开头的绝对路径等同于把这段前缀换成 [canonical]
/// （POSIX 形，不带尾 `/`）。
final class PathPrefixAlias {
  /// 见字段。
  const PathPrefixAlias(this.alias, this.canonical);

  /// 别名前缀（例如 `/data/data/app.fushi.reader`）。
  final String alias;

  /// 规范前缀（例如 `/data/user/0/app.fushi.reader`）。
  final String canonical;
}

/// 一个旧根别名：[root] 曾经落在 [path]（沙盒重定位台账里的旧根、旧数据根……）。
final class LegacyRootAlias {
  /// 见字段。
  const LegacyRootAlias(this.root, this.path);

  /// 别名指向的根。
  final StorageRootId root;

  /// 旧的绝对路径。
  final String path;
}

/// 认旧容器 / 旧根的提示（设计 §3.1 改写规则第 4 步）。
///
/// iOS 容器 UUID（升级本身就会换）是**按模式**认的，由 v183 的 D2 段实现；这里只带模式
/// 开关与显式登记的旧根。Android `/data/user/0/<pkg>` ↔ `/data/data/<pkg>` 不是「旧」，是
/// 宿主上同一处的两种写法，登记在根表的 [StorageRootTable.pathAliases] 上（运行期同样要认）。
final class LegacyRootHints {
  /// 见字段。
  const LegacyRootHints({
    this.aliases = const <LegacyRootAlias>[],
    this.matchIosContainers = false,
    this.readsSandboxLedger = false,
  });

  /// 没有任何提示。
  static const LegacyRootHints none = LegacyRootHints();

  /// 显式登记的旧根（数据根迁移记下的旧根等宿主已知的旧位置）。
  final List<LegacyRootAlias> aliases;

  /// 是否按 iOS 应用容器模式（不论 UUID）把旧容器路径映射到对应根。
  final bool matchIosContainers;

  /// 被迁移的库里可能记着 v182 的沙盒重定位台账（app：上次启动时的 documents / support
  /// 根；键是 v183 迁移自己登记的常量）。台账跟库同生共死（恢复到别的设备、容器被系统挪走
  /// 后它仍是写库那台的根），v183 开库时从被迁移的库里现读，与当前根不同、也不互相嵌套时
  /// 作为 [LegacyRootAlias] 加进旧根提示（[withDatabaseLedger]）。没有这份台账的宿主（服务端）
  /// 为 false。
  final bool readsSandboxLedger;

  /// 本提示加上 [ledger]（根 → 库里台账记的旧位置）里与 [current] 不同的旧根。值为空、不是绝对
  /// 路径、与当前根相同或与当前根互相嵌套（数据根迁移把数据收进旧根内部 / 搬到旧根外层：
  /// 那条路径当时已整库改写，台账停在旧根，按它认会把根外的东西误认成根内）时不加。
  LegacyRootHints withDatabaseLedger(
    Map<StorageRootId, String?> ledger,
    StorageRootTable current,
  ) {
    final List<LegacyRootAlias> extra = <LegacyRootAlias>[
      for (final MapEntry<StorageRootId, String?> e in ledger.entries)
        if (_ledgerAlias(e.key, e.value, current.pathOf(e.key))
            case final LegacyRootAlias alias)
          alias,
    ];
    if (extra.isEmpty) return this;
    return LegacyRootHints(
      aliases: <LegacyRootAlias>[...aliases, ...extra],
      matchIosContainers: matchIosContainers,
      readsSandboxLedger: readsSandboxLedger,
    );
  }

  static LegacyRootAlias? _ledgerAlias(
    StorageRootId root,
    String? recorded,
    String? current,
  ) {
    if (recorded == null || recorded.isEmpty) return null;
    final p.Context ctx =
        RegExp(r'^[A-Za-z]:[\\/]').hasMatch(recorded) ||
            recorded.startsWith(r'\\')
        ? p.windows
        : p.posix;
    if (!ctx.isAbsolute(recorded)) return null;
    if (current != null &&
        (ctx.equals(recorded, current) ||
            ctx.isWithin(recorded, current) ||
            ctx.isWithin(current, recorded))) {
      return null;
    }
    return LegacyRootAlias(root, recorded);
  }
}

/// v183 迁移与宿主文件步骤里可注入故障的位置（只给测试用，见 [MigrationFaultInjector]）。
enum MigrationFaultPoint {
  /// 更新前还原点：已持升级锁、`VACUUM INTO` 未执行（注入 `SQLITE_FULL` 等写失败）。
  beforeSnapshotWrite,

  /// 段事务内、提交前（数据改动与账本行已写，事务未提交）。
  beforeSegmentCommit,

  /// 段事务已提交、下一段开始前。
  afterSegmentCommit,

  /// 段实现自己报告的中途检查点（如 D2 的某个批次之后），见 `V183SegmentContext.checkpoint`。
  segmentCheckpoint,

  /// 宿主文件步骤：暂存件已就位、库事务未开始。
  hostStepAfterPrepare,

  /// 宿主文件步骤：库事务（改值 + 账本）已提交、收尾（提交暂存件 / 删源）未做。
  hostStepAfterCommit,
}

/// 测试用的故障注入：在 [point] 抛异常即模拟该处崩溃。生产上下文里恒为 null。
abstract interface class MigrationFaultInjector {
  /// 到达 [point]（[stepId] 是段 / 步骤 id，[label] 是检查点自带的标签，可为空）。
  void reached(MigrationFaultPoint point, String stepId, {String? label});
}

/// 解析本次开库用的根表（惰性，见库文档）。
typedef StorageRootResolver = Future<StorageRootTable> Function();

Future<StorageRootTable> _noRoots() async => StorageRootTable.none;

/// 开库上下文（见库文档）。
final class DatabaseHostContext {
  /// 生产开库（app 主进程 / `:popup` / SRS 写入宿主 / 服务端 / 数据根迁移）。
  ///
  /// 每次升级前都在库旁的 `restore_points/` 拍一份更新前还原点（`restore_points.dart`）。
  const DatabaseHostContext({
    required this.resolveRoots,
    required this.prefRegistry,
    required this.legacyHints,
  }) : faults = null,
       snapshotBeforeUpgrade = true,
       allowPendingV183Segments = false,
       pendingV183StepsOverride = null,
       migrateToVersion = null;

  /// 备份恢复 / 合并时打开包内库：[roots] 是包里记录的**源设备**根（设计 §4.1）。
  ///
  /// 包内库是临时副本，不拍更新前还原点。
  const DatabaseHostContext.forBackupBlob({
    required this.resolveRoots,
    required this.prefRegistry,
    required this.legacyHints,
  }) : faults = null,
       snapshotBeforeUpgrade = false,
       allowPendingV183Segments = false,
       pendingV183StepsOverride = null,
       migrateToVersion = null;

  /// 测试开库。默认不做快照、**允许未实现的 v183 段**（按空操作跳过、不记账本）——
  /// 集成分支上段实现陆续落地期间，既有的旧版本迁移测试照样能把夹具迁到当前版本。
  /// 验 `PendingSegment` / `PendingHostStep` 拦截本身的测试传
  /// `allowPendingV183Segments: false`，并用 [pendingV183StepsOverride] 自带一份未实现
  /// 清单——不借段表「当前恰好还有未实现段」这个随实现进度消失的事实（BUG-5828）。
  /// 生产构造器没有这个开关；本构造器标 `@visibleForTesting`，生产代码拿不到它，也就
  /// 绕不过 `PendingSegment` 门。
  @visibleForTesting
  DatabaseHostContext.forTests({
    StorageRootResolver? resolveRoots,
    PrefKeyRegistry? prefRegistry,
    this.legacyHints = LegacyRootHints.none,
    this.faults,
    this.snapshotBeforeUpgrade = false,
    this.allowPendingV183Segments = true,
    this.pendingV183StepsOverride,
    this.migrateToVersion,
  }) : resolveRoots = resolveRoots ?? _noRoots,
       prefRegistry = prefRegistry ?? PrefKeyRegistry(const <PrefKeyDef>[]);

  /// 解析判「绝对路径属于哪个根」的根表（惰性：只有改写路径的 v183 段调用）。
  final StorageRootResolver resolveRoots;

  /// 偏好键登记表：F5 的键类别、D2 的路径类键值形态。
  final PrefKeyRegistry prefRegistry;

  /// 旧容器 / 旧根提示。
  final LegacyRootHints legacyHints;

  /// 仅测试：故障注入。
  final MigrationFaultInjector? faults;

  /// 升级前是否在库旁拍更新前还原点（按文件开的库才做得到；测试上下文默认不拍）。
  final bool snapshotBeforeUpgrade;

  /// 仅测试：存在未实现的 v183 库段（`PendingSegment`）或宿主文件步骤（`PendingHostStep`）
  /// 时是否放行（生产恒 false：升级门拒绝升级，宿主执行器要求步骤清单与登记一致）。
  final bool allowPendingV183Segments;

  /// 仅测试：升级门（`checkV183Implemented`）用这份未实现清单（`<id> (<负责 PR>)`）
  /// 代替登记表算出的 `pendingV183Segments()`。null（生产构造器恒为 null）＝ 按登记表。
  final List<String>? pendingV183StepsOverride;

  /// 仅测试：把升级阶梯只跑到这一版（含）就停，库的 `user_version` 停在这一版
  /// （drift 的 `schemaVersion` 取它）。null（生产构造器恒为 null）＝ 升到当前版
  /// [kFushiDbSchemaVersion]。
  ///
  /// 旧版本阶梯测试（`migration_vNN_*_test.dart`）用它只验自己守的那一步：夹具是 vN-1 的
  /// 形状（手写局部 schema、或当前库退回去的近似形状），整条阶梯走到当前版时会撞上只认
  /// 真实 v182 形状的 v183 段（BUG-5790）。停在目标版时开库收尾里「按当前 schema
  /// 对账形状 / 建已声明索引 / 修 profiles 错位 / 绑库里定义的根」都不做——那些只对
  /// 当前版形状成立；断言按目标版的形状用原始 SQL 读。取值范围由库的 `schemaVersion`
  /// 校验（`[kMinSupportedSchemaVersion, kFushiDbSchemaVersion]`，越界抛 [ContractError]）。
  final int? migrateToVersion;
}
