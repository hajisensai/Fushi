/// 引擎的根注册表 [RootRegistry]（第 3 批 D2-core，设计
/// `docs/specs/2026-12-01-batch3-single-migration.md` §3.1「运行期解析」）。
///
/// 库里的路径列存逻辑路径 [StoredPath]（`fushi-root://` / `fushi-src://` / `fushi-ext:`
/// / URI）。把它变成本机文件路径的**唯一**地方是这里的 [RootRegistry.resolve]；把选择器
/// / 扫描器 / 对端交来的绝对路径写进库前，经 [RootRegistry.toStored] 换成逻辑路径。两个
/// 方向的换算规则只有一份（fushi_core `StoredPathMapper`，v183 迁移用同一份）。
///
/// 宿主在根解析完成后登记（app：`AppPaths` 解析后、开库前；服务端：`ServerPaths`），来源根
/// （`media_sources.root_path`）在开库后登记并随来源表变化更新。每个 isolate 一份：没登记
/// 就解析是编程错误，直接抛 [StateError]，不静默兜底（落错目录比抛异常更难查）。
library;

import 'dart:async';

import 'package:drift/drift.dart' show SimpleSelectStatement;
import 'package:fushi_core/fushi_core.dart';
import 'package:meta/meta.dart' show visibleForTesting;

/// 根注册表（见库文档）。
final class RootRegistry {
  RootRegistry._();

  StorageRootTable? _roots;
  Map<int, String> _sources = const <int, String>{};
  StoredPathMapper? _mapper;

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

  /// 登记（或在数据根迁移 / 下载根变更后重新登记）本宿主的受管根。
  void registerRoots(StorageRootTable roots) {
    _roots = roots;
    _rebuild();
  }

  /// 登记本地来源根（`media_sources.id` → `root_path`），整表替换。
  void registerSources(Map<int, String> sources) {
    _sources = Map<int, String>.unmodifiable(sources);
    if (_roots != null) _rebuild();
  }

  void _rebuild() {
    _mapper = StoredPathMapper(roots: _roots!, sources: _sources);
  }

  /// [path] 在本机上的绝对路径（[UriPath] 原样）。根 / 来源没登记时抛
  /// [UnresolvableStoredPathException]。
  String resolve(StoredPath path) => mapper.resolve(path);

  /// [path] 为 null 时 null，否则同 [resolve]。
  String? resolveNullable(StoredPath? path) =>
      path == null ? null : mapper.resolve(path);

  /// 同 [resolve]，解析不了（来源已删、宿主没有该根）时 null。
  String? tryResolve(StoredPath path) => mapper.tryResolve(path);

  /// 把一个本机绝对路径（或 URI、或已是逻辑路径的文本）换成要写进库的 [StoredPath]。
  /// [value] 不得为空。
  StoredPath toStored(String value) => mapper.classify(value);

  /// [value] 为 null 或空串时 null，否则同 [toStored]。
  StoredPath? toStoredNullable(String? value) =>
      value == null || value.isEmpty ? null : mapper.classify(value);

  /// 回到没登记的状态（测试用）。
  @visibleForTesting
  void reset() {
    _roots = null;
    _sources = const <int, String>{};
    _mapper = null;
  }
}

/// 本 isolate 的根注册表。
final RootRegistry rootRegistry = RootRegistry._();

/// 把 [db] 里的本地来源根登记进 [rootRegistry]，并跟着 `media_sources` 的变化更新。
/// 返回的订阅在这一代连接关闭时取消。网络来源（`transport != 'local'`）的根不是本机
/// 路径，不登记。
Future<StreamSubscription<List<MediaSourceRow>>> bindMediaSourceRoots(
  FushiDatabase db,
) async {
  void apply(List<MediaSourceRow> rows) =>
      rootRegistry.registerSources(localMediaSourceRoots(rows));
  final SimpleSelectStatement<$MediaSourcesTable, MediaSourceRow> query = db
      .select(db.mediaSources);
  apply(await query.get());
  return query.watch().listen(apply);
}
