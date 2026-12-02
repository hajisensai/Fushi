/// 根注册表 [RootRegistry]（第 3 批 D2-core，设计
/// `docs/specs/2026-12-01-batch3-single-migration.md` §3.1「运行期解析」）。
///
/// 设计稿把它放在 fushi_engine；这里放在 fushi_core，因为读写路径列的不只是引擎：
/// `fushi_audio`（有声书 / 字幕书仓库）等只依赖 fushi_core 的包同样要在仓库边界换算，
/// 依赖方向不允许它们反向引用引擎。它是纯 Dart（只做字符串换算），放哪一层都不碰平台。
///
/// 库里的路径列存逻辑路径 [StoredPath]（`fushi-root://` / `fushi-src://` / `fushi-ext:`
/// / URI）。把它变成本机文件路径的**唯一**地方是这里的 [RootRegistry.resolve]；把选择器
/// / 扫描器 / 对端交来的绝对路径写进库前，经 [RootRegistry.toStored] 换成逻辑路径。两个
/// 方向的换算规则只有一份（fushi_core `StoredPathMapper`，v183 迁移用同一份）。
///
/// 宿主在根解析完成后登记（app：`AppPaths` 解析后、开库前；服务端：`ServerPaths`）；库里定义
/// 的根（来源根 `media_sources.root_path`、下载根偏好 `download_save_root`）在开库后登记并随
/// 库变化更新（[bindDatabaseDefinedRoots]）。每个 isolate 一份：没登记
/// 就解析是编程错误，直接抛 [StateError]，不静默兜底（落错目录比抛异常更难查）。
library;

import 'dart:async';

import 'package:drift/drift.dart' show ResultSetImplementation;
import 'package:meta/meta.dart' show visibleForTesting;

import '../database/database.dart';
import '../database/database_host_context.dart';
import '../database/stored_path_roots.dart';
import '../utils/fushi_debug_print.dart';
import 'stored_path.dart';
import 'stored_path_mapper.dart';
import 'stored_path_shape.dart';

/// 根注册表（见库文档）。
final class RootRegistry {
  RootRegistry._();

  StorageRootTable? _roots;
  DatabaseDefinedRoots _databaseRoots = DatabaseDefinedRoots.none;
  StoredPathMapper? _mapper;
  StoredPathMapper? _rootDefinitionMapper;

  /// 宿主登记过受管根没有。
  bool get isRegistered => _roots != null;

  /// 当前的换算器（根或来源变了就换新的）。
  StoredPathMapper get mapper =>
      _mapper ??
      (throw StateError(
        'RootRegistry: storage roots are not registered in this isolate; the '
        'host must call rootRegistry.registerRoots(...) before resolving '
        'stored paths',
      ));

  /// 登记（或在数据根迁移后重新登记）本宿主的受管根（含同一处的别名写法与默认下载根）。
  void registerRoots(StorageRootTable roots) {
    _roots = roots;
    _rebuild();
  }

  /// 登记库里定义的根（本地来源根、下载根偏好），整体替换。
  void registerDatabaseRoots(DatabaseDefinedRoots roots) {
    _databaseRoots = roots;
    if (_roots != null) _rebuild();
  }

  void _rebuild() {
    // 与 v183 `d2/*` 段同一个拼法（fushi_core `buildStoredPathMapper`）；运行期没有旧根
    // 提示（iOS 旧容器只在迁移时认）。
    _mapper = buildStoredPathMapper(_roots!, _databaseRoots);
    _rootDefinitionMapper = rootDefinitionMapper(_roots!, _databaseRoots);
  }

  /// [path] 在本机上的绝对路径（[UriPath] 原样）。根 / 来源没登记时抛
  /// [UnresolvableStoredPathException]。
  String resolve(StoredPath path) => mapper.resolve(path);

  /// [path] 为 null 时 null，否则同 [resolve]。
  String? resolveNullable(StoredPath? path) =>
      path == null ? null : mapper.resolve(path);

  /// 同 [resolve]，解析不了（来源已删、宿主没有该根）时 null。
  String? tryResolve(StoredPath path) => mapper.tryResolve(path);

  /// [path] 为 null 或解析不了时 null，否则同 [resolve]。
  String? tryResolveNullable(StoredPath? path) =>
      path == null ? null : mapper.tryResolve(path);

  /// 把一个本机绝对路径（或 URI、或已是逻辑路径的文本）换成要写进库的 [StoredPath]。
  /// [value] 不得为空。
  StoredPath toStored(String value) => mapper.classify(value);

  /// 把一个**根的定义**（下载根偏好与它的历史）换成 [StoredPath]：不能相对 `downloads`
  /// 根自己表达（见 fushi_core `rootDefinitionMapper`）。
  StoredPath toStoredRootDefinition(String value) {
    mapper; // 没登记就抛 StateError（同 [mapper]）。
    return _rootDefinitionMapper!.classify(value);
  }

  /// [value] 为 null 或空串时 null，否则同 [toStored]。
  StoredPath? toStoredNullable(String? value) =>
      value == null || value.isEmpty ? null : mapper.classify(value);

  /// 回到没登记的状态（测试用）。
  @visibleForTesting
  void reset() {
    _roots = null;
    _databaseRoots = DatabaseDefinedRoots.none;
    _mapper = null;
    _rootDefinitionMapper = null;
  }
}

/// 本 isolate 的根注册表。
final RootRegistry rootRegistry = RootRegistry._();

/// 把 [db] 里定义的根（本地来源根、下载根偏好，fushi_core [readDatabaseDefinedRoots]）登记进
/// [rootRegistry]，并跟着 `media_sources` / `preferences` 的变化更新。返回的订阅在这一代
/// 连接关闭时取消。
Future<StreamSubscription<DatabaseDefinedRoots>> bindDatabaseDefinedRoots(
  FushiDatabase db,
) async {
  rootRegistry.registerDatabaseRoots(await readDatabaseDefinedRoots(db));
  return db
      .watchPrefRowsOrTablesChanged(<ResultSetImplementation<dynamic, dynamic>>[
        db.mediaSources,
      ])
      .asyncMap((void _) => readDatabaseDefinedRoots(db))
      .listen(rootRegistry.registerDatabaseRoots);
}

/// 写入边界遇到解不开的值（值本该是 JSON 却解不开）：路径类值落库前必须经形态换算，换不了
/// 就不写——把未换算的绝对路径写进库会绕开类型守卫（设计 §3.1）。这是调用方的编程错误
/// （写入方自己产出的值），不是数据损坏，所以抛出、不吞。
final class UnstorablePathValueException implements Exception {
  /// 见字段。
  const UnstorablePathValueException(this.shape, this.value, this.cause);

  /// 值的形态。
  final PathValueShape shape;

  /// 解不开的值。
  final String value;

  /// 形态换算抛出的原因。
  final FormatException cause;

  @override
  String toString() =>
      'UnstorablePathValueException(${shape.runtimeType}): ${cause.message}';
}

/// 读取边界上容忍的坏值的计数（只增不减，诊断用）。
///
/// 读出方向遇到库里解不开的路径值（v183 `d2/*` 段已把它们计进 `detail_json` 原样保留：
/// 它们在改写前后一样读不出来）时把原值交给读者——读者自己的解码同样会失败、走它的
/// 「没有」分支——但**不静默**：每次计一笔、打一行诊断。
abstract final class PathValueReadDiagnostics {
  static int _undecodable = 0;

  /// 读出方向遇到的解不开的值的次数。
  static int get undecodable => _undecodable;

  static void _record(PathValueShape shape, FormatException cause) {
    _undecodable++;
    fushiDebugPrint(
      'RootRegistry: undecodable ${shape.runtimeType} value passed through '
      'unresolved (${cause.message}); total $_undecodable',
    );
  }

  /// 归零（测试用）。
  @visibleForTesting
  static void reset() => _undecodable = 0;
}

/// 写入边界：值 [value] 里按形态 [shape] 找到的每个本机路径换成逻辑路径文本（`StoredPath`
/// 编码）。编码 / JSON 列与路径类偏好值落库前调；JSON 解不开时抛
/// [UnstorablePathValueException]（不把未换算的值写进库）。
String storePathValue(PathValueShape shape, String value) {
  try {
    return shape.rewrite(value, _storing(shape));
  } on FormatException catch (e) {
    throw UnstorablePathValueException(shape, value, e);
  }
}

/// 读取边界：[storePathValue] 的逆（逻辑路径文本 → 本机路径）。解析不了的单个元素（来源已删、
/// 宿主没有该根）保留逻辑路径文本：它不可能等于任何本机路径，读者照常走「文件不在」分支，
/// 写回时还原成同一个逻辑路径（无损）。整个值解不开时原值交回并计数
/// （[PathValueReadDiagnostics]）。
String resolvePathValue(PathValueShape shape, String value) {
  try {
    return shape.rewrite(value, _resolving);
  } on FormatException catch (e) {
    PathValueReadDiagnostics._record(shape, e);
    return value;
  }
}

/// 偏好原始值（带 `PrefCodec` 标签）的 [storePathValue]。
String storePrefPathValue(PathValueShape shape, String raw) {
  try {
    return rewritePrefPathValue(raw, shape, _storing(shape));
  } on FormatException catch (e) {
    throw UnstorablePathValueException(shape, raw, e);
  }
}

/// 偏好原始值（带 `PrefCodec` 标签）的 [resolvePathValue]。
String resolvePrefPathValue(PathValueShape shape, String raw) {
  try {
    return rewritePrefPathValue(raw, shape, _resolving);
  } on FormatException catch (e) {
    PathValueReadDiagnostics._record(shape, e);
    return raw;
  }
}

PathElementMapper _storing(PathValueShape shape) => StoringPathElements(
  shape is RootDefinitionShape
      ? rootRegistry.toStoredRootDefinition
      : rootRegistry.toStored,
);

const PathElementMapper _resolving = ResolvingPathElements(_tryResolve);

String? _tryResolve(StoredPath path) => rootRegistry.tryResolve(path);
