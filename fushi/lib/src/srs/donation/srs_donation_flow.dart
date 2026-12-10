/// 一次捐赠：导出捐赠文件（`.revlog`）到临时文件 → PUT 上传 → 回服务端状态。界面只管展示阶段与进度。
///
/// [exportSrsDonationFileInBackground] 在一次性后台 isolate 里按句柄号重开一份只读副本导出、写盘
/// （fushi_engine srs_store_background.dart），UI isolate 只等结果。上传头里的复习数 / 卡片数取导出回的数量
/// （与文件内容一致），不依赖页面上的预览，所以「旧格式提示」可以不等预览一键重传。
library;

import 'dart:io';

import 'package:fushi_engine/srs/apkg/srs_donation_export.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';

import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/srs/donation/srs_donation_client.dart';

/// 捐赠进行到哪一步。
enum SrsDonationPhase { exporting, uploading }

/// 导出并上传。成功返回服务端状态；失败抛异常（[SrsDonationHttpException] 或导出错误），
/// 临时文件一律删掉。
Future<SrsDonationStatus> runSrsDonation({
  required SrsDbStore store,
  required SrsDonationClient client,
  required String appVersion,
  required void Function(SrsDonationPhase phase) onPhase,
  SrsDonationProgress? onProgress,
  Future<Directory> Function()? tempRoot,
}) async {
  final ({String donorId, String donorKey}) id = srsDonationIdentity(
    store.profileUid,
  );
  final Directory root = await (tempRoot ?? AppPaths.sessionTempDirectory)();
  final Directory staging = await root.createTemp('fushi_srs_donation_');
  try {
    onPhase(SrsDonationPhase.exporting);
    final File file = File(
      '${staging.path}${Platform.pathSeparator}'
      '${id.donorId}.$srsDonationFileExtension',
    );
    final SrsDonationCounts counts = await exportSrsDonationFileInBackground(
      store: store,
      file: file,
    );
    onPhase(SrsDonationPhase.uploading);
    return await client.upload(
      donorId: id.donorId,
      donorKey: id.donorKey,
      file: file,
      reviews: counts.reviewCount,
      cards: counts.cardCount,
      appVersion: appVersion,
      onProgress: onProgress,
    );
  } finally {
    try {
      await staging.delete(recursive: true);
    } on FileSystemException {
      // 临时目录由系统回收。
    }
  }
}
