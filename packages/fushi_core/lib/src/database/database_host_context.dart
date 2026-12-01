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

import 'package:meta/meta.dart' show visibleForTesting;

import '../prefs/pref_key.dart';
import '../storage/storage_root_id.dart';

/// 本次开库用来判「绝对路径属于哪个根」的根表：根 id → 该宿主上的绝对路径。
///
/// 宿主没有的根（app 的 `hostData`、服务端的 `platformSupport` …）不登记。
final class StorageRootTable {
  /// [roots] 的值必须是非空绝对路径（构造期只校验非空：平台差异由宿主负责）。
  StorageRootTable(Map<StorageRootId, String> roots)
    : _roots = Map<StorageRootId, String>.unmodifiable(roots) {
    for (final MapEntry<StorageRootId, String> e in _roots.entries) {
      if (e.value.isEmpty) {
        throw ArgumentError.value(roots, 'roots', '${e.key.name} is empty');
      }
    }
  }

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
/// iOS 容器 UUID（升级本身就会换）与 Android `/data/user/0/<pkg>` ↔ `/data/data/<pkg>`
/// 两类是**按模式**认的，由 v183 的 D2 段实现；这里只带模式需要的参数与显式登记的旧根。
final class LegacyRootHints {
  /// 见字段。
  const LegacyRootHints({
    this.aliases = const <LegacyRootAlias>[],
    this.matchIosContainers = false,
    this.androidPackageName,
  });

  /// 没有任何提示。
  static const LegacyRootHints none = LegacyRootHints();

  /// 显式登记的旧根（沙盒重定位台账、数据根迁移记下的旧根）。
  final List<LegacyRootAlias> aliases;

  /// 是否按 iOS 应用容器模式（不论 UUID）把旧容器路径映射到对应根。
  final bool matchIosContainers;

  /// Android 包名：`/data/user/0/<pkg>/` 与 `/data/data/<pkg>/` 互为别名。null = 不认。
  final String? androidPackageName;
}

/// v183 迁移与宿主文件步骤里可注入故障的位置（只给测试用，见 [MigrationFaultInjector]）。
enum MigrationFaultPoint {
  /// 升级前快照：已持锁、`VACUUM INTO` 未执行（注入 `SQLITE_FULL` 等写失败）。
  beforeSnapshotWrite,

  /// 段事务内、提交前（数据改动与账本行已写，事务未提交）。
  beforeSegmentCommit,

  /// 段事务已提交、下一段开始前。
  afterSegmentCommit,

  /// 段实现自己报告的中途检查点（如 D2 的某个批次之后），见 `V183SegmentContext.checkpoint`。
  segmentCheckpoint,

  /// 宿主文件步骤：暂存件已就位、库事务未开始。
  hostStepAfterPrepare,

  /// 宿主文件步骤：库事务（改值 + 账本）已提交、收尾（转正暂存件 / 删源）未做。
  hostStepAfterCommit,

  /// 宿主文件步骤：暂存件已转正、删源 / 改名留档未做（首次完成与每次启动补跑收尾都经过）。
  hostStepBeforeSourceDelete,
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
  /// 升级到 v183 前会在库旁做一份 `fushi.db.pre-v183` 快照（设计 §2.4）。
  const DatabaseHostContext({
    required this.resolveRoots,
    required this.prefRegistry,
    required this.legacyHints,
  }) : faults = null,
       snapshotBeforeV183 = true,
       allowPendingV183Segments = false;

  /// 备份恢复 / 合并时打开包内库：[roots] 是包里记录的**源设备**根（设计 §4.1）。
  ///
  /// 包内库是临时副本，不做升级前快照。
  const DatabaseHostContext.forBackupBlob({
    required this.resolveRoots,
    required this.prefRegistry,
    required this.legacyHints,
  }) : faults = null,
       snapshotBeforeV183 = false,
       allowPendingV183Segments = false;

  /// 测试开库。默认不做快照、**允许未实现的 v183 段**（按空操作跳过、不记账本）——
  /// 集成分支上段实现陆续落地期间，既有的旧版本迁移测试照样能把夹具迁到当前版本。
  /// 验 `PendingSegment` / `PendingHostStep` 拦截本身的测试传
  /// `allowPendingV183Segments: false`。
  /// 生产构造器没有这个开关；本构造器标 `@visibleForTesting`，生产代码拿不到它，也就
  /// 绕不过 `PendingSegment` 门。
  @visibleForTesting
  DatabaseHostContext.forTests({
    StorageRootResolver? resolveRoots,
    PrefKeyRegistry? prefRegistry,
    this.legacyHints = LegacyRootHints.none,
    this.faults,
    this.snapshotBeforeV183 = false,
    this.allowPendingV183Segments = true,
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

  /// 升级到 v183 前是否在库文件旁做 `fushi.db.pre-v183` 快照（按文件开的库才做得到）。
  final bool snapshotBeforeV183;

  /// 仅测试：存在未实现的 v183 库段（`PendingSegment`）或宿主文件步骤（`PendingHostStep`）
  /// 时是否放行（生产恒 false：升级门拒绝升级，宿主执行器要求步骤清单与登记一致）。
  final bool allowPendingV183Segments;
}
