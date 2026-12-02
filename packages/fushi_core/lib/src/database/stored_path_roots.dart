/// 由**库里的数据**定义的根（第 3 批 D2-core，设计 §3.1「根」）：本地来源根
/// （`media_sources.root_path`，`fushi-src://<id>/` 的根）与下载根（偏好
/// `download_save_root`，`fushi-root://downloads/` 的根）。
///
/// 宿主根表（`StorageRootTable`，`AppPaths` / `ServerPaths` 解析）只给平台目录；这两类根
/// 的定义存在库里，v183 `d2/*` 段与运行期根注册表都从这里读、用 [buildStoredPathMapper]
/// 拼出同一个换算器——判根口径只有一份。
library;

import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;

import '../storage/storage_root_id.dart';
import '../storage/stored_path.dart';
import '../storage/stored_path_mapper.dart';
import 'database.dart';
import 'database_host_context.dart';
import 'pref_codec.dart';

/// 下载根偏好键（值：下载根本身，`fushi-ext:` / `fushi-root://<非 downloads 根>/…` /
/// v182 的裸绝对路径；空串 = 用宿主给的默认下载根）。
const String kDownloadSaveRootPrefKey = 'download_save_root';

/// 库里定义的根（见库文档）。
final class DatabaseDefinedRoots {
  /// 见字段。
  const DatabaseDefinedRoots({
    this.sources = const <int, String>{},
    this.rejectedSources = const <int, String>{},
    this.downloadSaveRoot,
  });

  /// 没有任何库里定义的根。
  static const DatabaseDefinedRoots none = DatabaseDefinedRoots();

  /// 本地来源 `id → root_path`（只收能规范化的绝对路径）。
  final Map<int, String> sources;

  /// 本地来源里 `root_path` 不是绝对路径的（数据问题：不当根用，计入 v183 诊断）。
  final Map<int, String> rejectedSources;

  /// `download_save_root` 的原值（已去掉偏好编码）；没设 / 空串时 null。
  final String? downloadSaveRoot;
}

/// [path] 是不是可当根的绝对路径（POSIX 绝对、Windows 盘符或 UNC）。
bool isAbsoluteRootPath(String path) =>
    path.isNotEmpty && (p.posix.isAbsolute(path) || p.windows.isAbsolute(path));

/// 从来源行与下载根偏好原值拼出 [DatabaseDefinedRoots]。网络来源
/// （`transport != 'local'`）的根不是本机路径，不登记。
DatabaseDefinedRoots databaseDefinedRootsFrom({
  required Iterable<MediaSourceRow> sources,
  String? downloadSaveRootPref,
}) {
  final Map<int, String> ok = <int, String>{};
  final Map<int, String> rejected = <int, String>{};
  for (final MediaSourceRow row in sources) {
    if (row.transport != 'local' || row.rootPath.isEmpty) continue;
    if (isAbsoluteRootPath(row.rootPath)) {
      ok[row.id] = row.rootPath;
    } else {
      rejected[row.id] = row.rootPath;
    }
  }
  final String? download = downloadSaveRootPref?.trim();
  return DatabaseDefinedRoots(
    sources: ok,
    rejectedSources: rejected,
    downloadSaveRoot: download == null || download.isEmpty ? null : download,
  );
}

/// 偏好表里 [kDownloadSaveRootPrefKey] 的行（解码后的字符串；没有这行 / 不是字符串时 null）。
String? decodeDownloadSaveRootPref(String? rawPrefValue) {
  if (rawPrefValue == null) return null;
  final Object? decoded = PrefCodec.decode<Object?>(rawPrefValue, null);
  return decoded is String ? decoded : null;
}

/// 读 [db] 里的来源行与下载根偏好。
Future<DatabaseDefinedRoots> readDatabaseDefinedRoots(FushiDatabase db) async {
  final List<MediaSourceRow> sources = await db.select(db.mediaSources).get();
  final QueryRow? pref = await db
      .customSelect(
        'SELECT value FROM preferences WHERE key = ?1',
        variables: <Variable<Object>>[
          const Variable<String>(kDownloadSaveRootPrefKey),
        ],
        readsFrom: <ResultSetImplementation<dynamic, dynamic>>{db.preferences},
      )
      .getSingleOrNull();
  return databaseDefinedRootsFrom(
    sources: sources,
    downloadSaveRootPref: decodeDownloadSaveRootPref(
      pref?.read<String>('value'),
    ),
  );
}

/// 宿主根表 [hostRoots] + 库里定义的根 [dbRoots] → 换算器。
///
/// 下载根：偏好有值且换算得出绝对路径时取它，否则用宿主根表里的默认下载根（宿主没给就
/// 没有这个根）。下载根偏好本身是根的**定义**，用**不含** `downloads` 的换算器解析（不能
/// 相对自己表达），见 [rootDefinitionMapper]。
StoredPathMapper buildStoredPathMapper(
  StorageRootTable hostRoots,
  DatabaseDefinedRoots dbRoots, {
  LegacyRootHints legacyHints = LegacyRootHints.none,
}) {
  final StoredPathMapper base = rootDefinitionMapper(
    hostRoots,
    dbRoots,
    legacyHints: legacyHints,
  );
  final Map<StorageRootId, String> roots = <StorageRootId, String>{
    ...hostRoots.roots,
  };
  final String? configured = dbRoots.downloadSaveRoot;
  if (configured != null) {
    final String? resolved = _resolveRootDefinition(base, configured);
    if (resolved != null) roots[StorageRootId.downloads] = resolved;
  }
  return StoredPathMapper(
    roots: hostRoots.withRoots(roots),
    sources: dbRoots.sources,
    legacyHints: legacyHints,
  );
}

/// 换算**根定义**值（下载根偏好与它的历史）用的换算器：同 [buildStoredPathMapper]，但没有
/// `downloads` 根。
StoredPathMapper rootDefinitionMapper(
  StorageRootTable hostRoots,
  DatabaseDefinedRoots dbRoots, {
  LegacyRootHints legacyHints = LegacyRootHints.none,
}) => StoredPathMapper(
  roots: hostRoots.withRoots(<StorageRootId, String>{
    for (final MapEntry<StorageRootId, String> e in hostRoots.roots.entries)
      if (e.key != StorageRootId.downloads) e.key: e.value,
  }),
  sources: dbRoots.sources,
  legacyHints: legacyHints,
);

String? _resolveRootDefinition(StoredPathMapper base, String value) {
  final StoredPath stored;
  try {
    stored = base.classify(value);
  } on FormatException {
    return null;
  }
  if (stored is UriPath) return null;
  final String? resolved = base.tryResolve(stored);
  return resolved != null && isAbsoluteRootPath(resolved) ? resolved : null;
}
