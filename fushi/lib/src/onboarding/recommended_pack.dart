import 'dart:convert';
import 'dart:io';

import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:path/path.dart' as p;

/// 落盘用的推荐包文件名。推荐包已下线（拍板 pr5087-minibar-import），app 不再下载
/// 也不再导入它；这个名字只剩一个用途：认出老用户磁盘上遗留的包，让首页迷你条
/// 能报出占用并提供删除入口。
const String kRecommendedPackFileName = 'fushi-recommended.fushi.zip';

/// 老版本曾把清单线路的包落成 URL 尾段 `download` 一族；认残留 / 删除都要覆盖它。
const String _kLegacyPackFileName = 'download';

/// 推荐包目录的**磁盘事实**（`<appDirectory>/recommended_pack`）。
///
/// 推荐包（9.5 GB 的词典 + 发音库整包）已下线：下载、续传、导入都不在了，剩下的只是
/// 老用户盘上可能遗留的下完 / 半截文件。本类只回答「盘上还有什么」与「把它删干净」，
/// 全部是目录级静态方法，不持有状态。
///
/// 旧版导入成功后会落 `imported.flag` 再重启，重启后由 [cleanupIfImported]（
/// `AppModel` 初始化调，启动必经路径）删整个目录。导入入口没了，但升级前已落 flag
/// 的用户仍靠它收尾，所以保留。
class RecommendedPackDisk {
  const RecommendedPackDisk._();

  static const List<String> _suffixes = <String>[
    '',
    '.part',
    '.part.etag',
    '.mpart',
    '.mpart.json',
  ];

  /// 包目录里那个下好的完整包（可能尚不存在）。
  static File packFileIn(Directory packDir) =>
      File(p.join(packDir.path, kRecommendedPackFileName));

  static bool hasCompletedFileIn(Directory packDir) =>
      packFileIn(packDir).existsSync();

  static File _importedFlagFileIn(Directory packDir) =>
      File(p.join(packDir.path, 'imported.flag'));

  /// 已下字节（半截）。分片路的 `.mpart` 是**预分配**的完整大小，长度不代表进度，
  /// 必须读进度文件 `.mpart.json`；单流路的 `.part` 长度就是进度。
  static int partialBytesIn(Directory packDir) {
    try {
      final File progressFile = File(
        p.join(packDir.path, '$kRecommendedPackFileName.mpart.json'),
      );
      if (progressFile.existsSync()) {
        return _receivedFromProgressFile(progressFile);
      }
      final File partFile = File(
        p.join(packDir.path, '$kRecommendedPackFileName.part'),
      );
      return partFile.existsSync() ? partFile.lengthSync() : 0;
    } on FileSystemException {
      return 0;
    }
  }

  /// 盘上有没有任何推荐包相关文件（含旧落盘名 `download` 一族）。删除失败留下的孤儿
  /// 文件或元数据仍必须提供清理入口，所以与已收字节分开判。
  static bool hasArtifactsIn(Directory packDir) {
    for (final String name in <String>[
      kRecommendedPackFileName,
      _kLegacyPackFileName,
    ]) {
      for (final String suffix in _suffixes) {
        if (File(p.join(packDir.path, '$name$suffix')).existsSync()) {
          return true;
        }
      }
    }
    return false;
  }

  static int _receivedFromProgressFile(File progressFile) {
    try {
      final Object? decoded = json.decode(progressFile.readAsStringSync());
      if (decoded is! Map<String, dynamic>) return 0;
      final Object? parts = decoded['parts'];
      if (parts is! Map<String, dynamic>) return 0;
      int sum = 0;
      for (final Object? value in parts.values) {
        if (value is int && value > 0) sum += value;
      }
      return sum;
    } catch (_) {
      return 0;
    }
  }

  /// 仅旧版成功标记 completed 允许删包；旧值 1 只证明启动过导入，必须保留。
  /// 一律走**异步** FS 调用：`packDir` 派生自数据根，而数据根可能是掉线的外置
  /// 盘 / 网络盘。同步 `existsSync()` 会把 isolate 整个阻住，调用方叠的超时护栏
  /// （TODO-1260）连触发的机会都没有 —— 那正是这条护栏要防的 hang。
  static Future<void> cleanupIfImported(Directory packDir) async {
    final File marker = _importedFlagFileIn(packDir);
    try {
      if (await marker.readAsString() != 'completed') return;
    } on FileSystemException {
      // 不存在或无法确认成功时保留包，避免失去用户自己的数据。
      return;
    }
    await deletePackDirectory(packDir, reason: 'cleanupIfImported');
  }

  /// 删除整个包目录（best-effort）。「导入完的残包」与「用户主动删除」删的是同一批
  /// 文件、担的是同一种失败，所以是同一条路：判据（要不要删）留给调用方，这里只负责
  /// 删干净并留痕。
  ///
  /// 返回是否删成功（目录本来就不在也算成功）。用户删除那条路要靠它决定阶段能不能
  /// 落回 idle —— 谎报成功会让 UI 说「已删除」而磁盘上那几 GB 纹丝不动。
  static Future<bool> deletePackDirectory(
    Directory packDir, {
    required String reason,
  }) async {
    try {
      if (await packDir.exists()) await packDir.delete(recursive: true);
      return true;
    } on FileSystemException catch (e, s) {
      // 占用/权限问题不阻断启动；下次启动再试。但**要留痕**：删不掉的
      // 9.5 GB 是用户直接感知的（存储页数字不降），静默吞掉等于没修。
      ErrorLogService.instance.log('RecommendedPackDisk.$reason', e, s);
      return false;
    }
  }
}
