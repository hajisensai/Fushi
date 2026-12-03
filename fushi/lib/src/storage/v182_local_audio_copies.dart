/// app 上 v182 本地发音库登记值的 v183 换算（第 3 批 D2-app）：引擎规则
/// [relocateV182LocalAudioCopy] 接上本机磁盘事实（本机有哪些副本、值在原处是不是真文件）。
///
/// 所有接收 v182 形态本地发音库登记的入口都经这里，换算只有这一份（v183 库段不碰这些值）：
/// - 宿主步骤 `d2/layout_app` 的 `AppLayoutStep.apply`（本机主库：与搬文件同一个提交点）；
/// - 格式 1（v182）备份包的包内库迁到 v183 之后（`_migrateBackupBlob`：覆盖恢复、合并、合并
///   预览同一处；包里的副本随后直接解进库目录）；
/// - 旧版 Profile 文档入站（`ProfileRepository.importProfileFromJson`，Profile JSON 导入与
///   旧版对端经互联传来的配置）。
///
/// 先套「support 顶层副本 → 库目录」那条确定规则，再按 v182 `resolveInternalPath` 的语义处理
/// 别处记的同名副本。
library;

import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/storage_area.dart'
    show EngineStorageArea, StorageAreaPath;
import 'package:fushi_engine/sync/local_audio_library_store.dart'
    show kLocalAudioCopyDbName, relocateV182LocalAudioCopy;
import 'package:path/path.dart' as p;

/// app 里记本地发音库路径的偏好键（清单、类型化音频来源配置、旧单库路径）。
const Set<String> kLocalAudioPathPrefKeys = <String>{
  'local_audio_dbs',
  'audio_source_configs',
  'local_audio_db_path',
};

/// 本机的本地发音库副本快照与按 v182 语义的换算（见库文档）。
final class V182LocalAudioCopies {
  /// 扫 [supportDirectory] 顶层（v182 落点）与库目录
  /// （[EngineStorageArea.localAudioLibraries]）里现有的副本；[incoming] 是即将落进库目录的
  /// 副本名（备份包里带着的 `localAudio/<名>`：换算在解包之前做）。
  V182LocalAudioCopies.scan(
    Directory supportDirectory, {
    Iterable<String> incoming = const <String>[],
  }) : _copies = <String>{
         ...incoming,
         for (final Directory dir in <Directory>[
           supportDirectory,
           Directory(
             EngineStorageArea.localAudioLibraries.pathUnder(
               supportDirectory.path,
             ),
           ),
         ])
           if (dir.existsSync())
             for (final FileSystemEntity e in dir.listSync(followLinks: false))
               if (e is File &&
                   kLocalAudioCopyDbName.hasMatch(p.basename(e.path)))
                 p.basename(e.path),
       };

  final Set<String> _copies;

  /// 一个逻辑路径（已判根）在 v183 里指哪（[relocateV182LocalAudioCopy]）。
  StoredPath relocate(StoredPath stored) => relocateV182LocalAudioCopy(
    stored,
    hasCopy: _copies.contains,
    existsInPlace: (StoredPath value) {
      final String? local = rootRegistry.tryResolve(value);
      return local != null && File(local).existsSync();
    },
  );

  /// 把 [db] 里两张偏好表（`preferences` / `profile_settings`）的本地发音库登记
  /// （[kLocalAudioPathPrefKeys]，形态取库的偏好登记表）逐个路径 [relocate]。返回改了几行。
  /// 调用方负责事务（宿主步骤在账本事务里调）。
  Future<int> rewritePrefRows(FushiDatabase db) async {
    final Map<String, PathValueShape> shapes = <String, PathValueShape>{
      for (final MapEntry<String, PathValueShape> e in pathPrefShapesOf(
        db.prefRegistry,
      ).entries)
        if (kLocalAudioPathPrefKeys.contains(e.key)) e.key: e.value,
    };
    final PathElementMapper elements = MappingStoredPathElements(relocate);
    int rewritten = 0;
    for (final PathPrefTable table in PathPrefTable.values) {
      rewritten += (await rewritePathPrefRows(
        db,
        table,
        shapes,
        elementsFor: (PathValueShape _) => elements,
        live: true,
      )).rewritten;
    }
    return rewritten;
  }

  /// 本机绝对路径形态的 [relocate]（旧包导入时偏好已按本机形态读出）：判根 → 换算 → 解析回
  /// 本机路径；解析不了（不该发生：换算结果只会是本机的根）原样返回。
  String relocateLocalPath(String path) {
    if (path.isEmpty) return path;
    return rootRegistry.tryResolve(relocate(rootRegistry.toStored(path))) ??
        path;
  }

  /// 扫根注册表里登记的 support 根（运行期入站用：宿主已 `registerRoots`）。
  factory V182LocalAudioCopies.scanRegisteredSupport() =>
      V182LocalAudioCopies.scan(
        Directory(rootRegistry.resolve(RootedPath(StorageRootId.support, ''))),
      );

  /// v182 形态的本地发音库偏好原始值（带 `PrefCodec` 标签，[kLocalAudioPathPrefKeys] 之一）
  /// → v183 库内形态：值里 [shape] 位置的每个路径先经写入边界判根（[storePrefPathValue]：本机
  /// 绝对路径 → 逻辑路径，已是逻辑路径的原样），再 [relocate]。解不开的值抛
  /// [UnstorablePathValueException]（不把没换算的值写进库）。
  String storeV182PrefValue(PathValueShape shape, String raw) =>
      rewritePrefPathValue(
        storePrefPathValue(shape, raw),
        shape,
        MappingStoredPathElements(relocate),
      );
}
