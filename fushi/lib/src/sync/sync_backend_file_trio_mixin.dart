import 'package:fushi_engine/sync/remote_json.dart';
import 'package:fushi_engine/sync/ttu_models.dart';

/// 共享 [SyncBackend] 家族 7 个后端（ftp/sftp/webdav/dropbox/onedrive/
/// interconnect + GoogleDriveHandler）的 progress/statistics/audioBook **读取**
/// 三件套。原本每个后端逐字重复三个 get* 方法，唯一区别是取回已解码 JSON 用的传输
/// 原语。此处把三个 get* 实现一次，各后端只保留一个 [readJsonById] 原语。
///
/// 只合并**读取**：写入三件套（updateProgressFile/updateStatsFile/
/// updateAudioBookFile）各后端一律先传新文件、成功后才删被取代的旧文件（HBK-AUDIT-048，
/// GoogleDriveHandler 是按 id 原地更新的单调用），但删除原语与加锁前置不同（ftp 走
/// `_opLock.withLock`、sftp 走 `_guarded` 且删除要连接句柄），弥合需要 3 个以上钩子会
/// 看不懂，故写入侧保留各后端 override。
///
/// 无 `on` 约束，因此非 [SyncBackend] 子类的 [GoogleDriveHandler] 也能 mix in。
mixin SyncBackendFileTrioMixin {
  /// 取回 [fileId] 指向的已解码 JSON（`Map` 或 `List`）。各后端用自己的下载原语实现
  /// （webdav=`_ops!.downloadJson`、ftp/sftp/gdrive=`_downloadJson`、
  /// dropbox=`_downloadFileJson`、onedrive=`_downloadItemJson`）。
  ///
  /// 远端 JSON 原语：结果只直接交给 [parseRemoteJson]（形状不符 → `FormatException`，
  /// 不以 `TypeError` 冲出），fushi_lints `fushi_remote_json_parse` 钉住。
  Future<Object?> readJsonById(String fileId);

  Future<TtuProgress> getProgressFile(String fileId) async => parseRemoteJson(
    'progress $fileId',
    await readJsonById(fileId),
    (Object? json) => TtuProgress.fromJson(json as Map<String, dynamic>),
  );

  Future<List<TtuStatistics>> getStatsFile(String fileId) async =>
      parseRemoteJson(
        'statistics $fileId',
        await readJsonById(fileId),
        (Object? json) => (json as List)
            .cast<Map<String, dynamic>>()
            .map(TtuStatistics.fromJson)
            .toList(),
      );

  Future<TtuAudioBook> getAudioBookFile(String fileId) async => parseRemoteJson(
    'audiobook $fileId',
    await readJsonById(fileId),
    (Object? json) => TtuAudioBook.fromJson(json as Map<String, dynamic>),
  );
}
