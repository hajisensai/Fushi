/// app 上 v182 本地发音库登记值的 v183 换算（第 3 批 D2-app）：引擎规则
/// [relocateV182LocalAudioCopy] 接上本机磁盘事实（本机有哪些副本、值在原处是不是真文件）。
///
/// 所有接收 v182 形态本地发音库登记的入口都经这里，换算只有这一份：
/// - 宿主步骤 `d2/layout_app` 的 `AppLayoutStep.apply`（本机主库，v183 库段之后）；
/// - 旧版 Profile 文档入站（`ProfileRepository.importProfileFromJson`，Profile JSON 导入与
///   旧版对端经互联传来的配置）；
/// - 旧版备份包导入后按文件名重挂副本（`backup_path_rebase.dart`）。
///
/// support 顶层的副本由 v183 `d2/*` 段在开库时就换好了（开库上下文的 `v182Relocations`），
/// 这里同样先套那条规则（入站的值不经库段），再按 v182 `resolveInternalPath` 的语义处理别处
/// 记的同名副本。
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
  /// （[EngineStorageArea.localAudioLibraries]）里现有的副本。调用方在副本都落好之后
  /// （例如备份恢复解出 `localAudio/` 之后）再建。
  V182LocalAudioCopies.scan(Directory supportDirectory)
    : _copies = <String>{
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
