/// 一次捐赠：导出捐赠文件（`.revlog`）与附加文件到临时目录 → PUT 上传 `.revlog` → PUT 上传附加文件 → 回服务端状态。
/// 界面只管展示阶段与进度。
///
/// [exportSrsDonationFileInBackground] 在一次性后台 isolate 里按句柄号重开一份只读副本导出、写盘
/// （fushi_engine srs_store_background.dart），UI isolate 只等结果。上传头里的复习数 / 卡片数取导出回的数量
/// （与文件内容一致），不依赖页面上的预览，所以「旧格式提示」可以不等预览一键重传。
///
/// 附加文件（`.revlog` 放不下的数字，逐条按 revlog id 对齐那份 `.revlog`）是可选的：它上传失败不算捐赠失败，
/// 文件留在支持目录的 `srs_donation_pending/` 里（文件名带它对齐的 `.revlog` 的 updatedAt），下次查服务端状态时
/// [retrySrsDonationPendingExtras] 补传；对齐的 `.revlog` 已被重传 / 撤回的，作废删掉。
library;

import 'dart:io';

import 'package:fushi_engine/srs/apkg/srs_donation_export.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';

import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/srs/donation/srs_donation_client.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 捐赠进行到哪一步。
enum SrsDonationPhase { exporting, uploading }

/// 待补传附加文件的目录名（支持目录下）。
const String kSrsDonationPendingDirName = 'srs_donation_pending';

/// 待补传附加文件的根（测试覆盖）。
Future<Directory> srsDonationPendingRoot() async => Directory(
  '${(await AppPaths.supportRootDirectory()).path}'
  '${Platform.pathSeparator}$kSrsDonationPendingDirName',
);

/// 导出并上传。成功返回服务端状态；失败抛异常（[SrsDonationHttpException] 或导出错误），
/// 临时文件一律删掉。只有 `.revlog` 的失败算捐赠失败；附加文件没传上的留给 [retrySrsDonationPendingExtras]。
Future<SrsDonationStatus> runSrsDonation({
  required SrsDbStore store,
  required SrsDonationClient client,
  required String appVersion,
  required void Function(SrsDonationPhase phase) onPhase,
  SrsDonationProgress? onProgress,
  Future<Directory> Function()? tempRoot,
  Future<Directory> Function()? pendingRoot,
}) async {
  final ({String donorId, String donorKey}) id = srsDonationIdentity(
    store.profileUid,
  );
  final Directory root = await (tempRoot ?? AppPaths.sessionTempDirectory)();
  final Directory staging = await root.createTemp('fushi_srs_donation_');
  try {
    onPhase(SrsDonationPhase.exporting);
    final String base = '${staging.path}${Platform.pathSeparator}${id.donorId}';
    final File file = File('$base.$srsDonationFileExtension');
    final File extras = File('$base.$srsDonationExtrasFileSuffix');
    final SrsDonationCounts counts = await exportSrsDonationFileInBackground(
      store: store,
      file: file,
      extrasFile: extras,
      appVersion: appVersion,
    );
    onPhase(SrsDonationPhase.uploading);
    return await uploadSrsDonationFiles(
      client: client,
      donorId: id.donorId,
      donorKey: id.donorKey,
      file: file,
      extras: extras,
      counts: counts,
      appVersion: appVersion,
      onProgress: onProgress,
      pendingRoot: pendingRoot,
    );
  } finally {
    try {
      await staging.delete(recursive: true);
    } on FileSystemException {
      // 临时目录由系统回收。
    }
  }
}

/// [runSrsDonation] 的上传一半：PUT `.revlog`（失败抛出 = 捐赠失败）→ 作废旧的待补传 → PUT 附加文件
/// （失败不抛：留到待补传目录、回 `.revlog` 的状态；409 说明对齐的 `.revlog` 已变，直接丢弃）。
Future<SrsDonationStatus> uploadSrsDonationFiles({
  required SrsDonationClient client,
  required String donorId,
  required String donorKey,
  required File file,
  required File extras,
  required SrsDonationCounts counts,
  required String appVersion,
  SrsDonationProgress? onProgress,
  Future<Directory> Function()? pendingRoot,
}) async {
  final SrsDonationStatus status = await client.upload(
    donorId: donorId,
    donorKey: donorKey,
    file: file,
    reviews: counts.reviewCount,
    cards: counts.cardCount,
    appVersion: appVersion,
    onProgress: onProgress,
  );
  // 新 .revlog 已就位：旧的待补传附加文件对齐的是旧 .revlog，作废。
  final Directory pending = await (pendingRoot ?? srsDonationPendingRoot)();
  await _discardPending(pending, donorId);
  final DateTime? at = status.donation?.updatedAt;
  if (at == null) return status;
  try {
    return await client.uploadExtras(
      donorId: donorId,
      donorKey: donorKey,
      file: extras,
      revlogUpdatedAt: at,
    );
  } on SrsDonationHttpException catch (e, stack) {
    ErrorLogService.instance.log('runSrsDonation.extras', e, stack);
    if (!_dropExtras(e.statusCode)) {
      await _keepPending(pending, donorId, extras, at);
    }
    return status;
  }
}

/// 服务端状态说这份 `.revlog` 还缺附加文件（[SrsDonationStatus.needsExtras]）时，补传本机留着的那份；
/// 回最新状态。待补传的对不上服务端那份 `.revlog`（已重传 / 撤回），或服务端已有附加文件，删掉不传；
/// 网络失败留着下次再试。不抛异常（补传是尽力而为，不打扰界面）。
Future<SrsDonationStatus> retrySrsDonationPendingExtras({
  required SrsDonationClient client,
  required String donorId,
  required String donorKey,
  required SrsDonationStatus status,
  Future<Directory> Function()? pendingRoot,
}) async {
  try {
    final Directory pending = await (pendingRoot ?? srsDonationPendingRoot)();
    final (File, int)? kept = _findPending(pending, donorId);
    if (kept == null) return status;
    final (File file, int forUpdatedAt) = kept;
    final DateTime? at = status.donation?.updatedAt;
    if (!status.needsExtras ||
        at == null ||
        at.millisecondsSinceEpoch != forUpdatedAt) {
      await _discardPending(pending, donorId);
      return status;
    }
    try {
      final SrsDonationStatus next = await client.uploadExtras(
        donorId: donorId,
        donorKey: donorKey,
        file: file,
        revlogUpdatedAt: at,
      );
      await _discardPending(pending, donorId);
      return next;
    } on SrsDonationHttpException catch (e) {
      if (_dropExtras(e.statusCode)) await _discardPending(pending, donorId);
      return status;
    }
  } on FileSystemException catch (e, stack) {
    ErrorLogService.instance.log('retrySrsDonationPendingExtras', e, stack);
    return status;
  }
}

/// 撤回后删掉本机待补传的附加文件（服务端那边一并删了）。
Future<void> discardSrsDonationPendingExtras(
  String donorId, {
  Future<Directory> Function()? pendingRoot,
}) async {
  try {
    await _discardPending(
      await (pendingRoot ?? srsDonationPendingRoot)(),
      donorId,
    );
  } on FileSystemException catch (e, stack) {
    ErrorLogService.instance.log('discardSrsDonationPendingExtras', e, stack);
  }
}

/// 这份附加文件再传也没用：409 = 对齐的 `.revlog` 已重传 / 撤回，413 / 415 = 文件本身被拒。其余（网络、5xx、
/// 429、还没升级的服务端回的 400）留着下次补传。
bool _dropExtras(int? statusCode) =>
    statusCode == kSrsDonationExtrasStaleStatus ||
    statusCode == HttpStatus.requestEntityTooLarge ||
    statusCode == HttpStatus.unsupportedMediaType;

/// 待补传文件名：`<donorId>-<对齐的 .revlog 的 updatedAt 毫秒>.extras.json.gz`。
String _pendingName(String donorId, int forUpdatedAt) =>
    '$donorId-$forUpdatedAt.$srsDonationExtrasFileSuffix';

(File, int)? _findPending(Directory pending, String donorId) {
  if (!pending.existsSync()) return null;
  final RegExp re = RegExp(
    '^${RegExp.escape(donorId)}-(\\d{1,15})\\.'
    '${RegExp.escape(srsDonationExtrasFileSuffix)}\$',
  );
  for (final FileSystemEntity e in pending.listSync()) {
    if (e is! File) continue;
    final RegExpMatch? m = re.firstMatch(e.uri.pathSegments.last);
    if (m != null) return (e, int.parse(m.group(1)!));
  }
  return null;
}

Future<void> _discardPending(Directory pending, String donorId) async {
  if (!pending.existsSync()) return;
  final String prefix = '$donorId-';
  for (final FileSystemEntity e in pending.listSync()) {
    if (e is File && e.uri.pathSegments.last.startsWith(prefix)) {
      try {
        await e.delete();
      } on FileSystemException {
        // 删不掉的下次补传时按 updatedAt 对不上再删。
      }
    }
  }
}

Future<void> _keepPending(
  Directory pending,
  String donorId,
  File extras,
  DateTime forUpdatedAt,
) async {
  try {
    await pending.create(recursive: true);
    await extras.copy(
      '${pending.path}${Platform.pathSeparator}'
      '${_pendingName(donorId, forUpdatedAt.millisecondsSinceEpoch)}',
    );
  } on FileSystemException catch (e, stack) {
    // 留不住就算了：这次捐赠只少了附加文件，下次捐赠会重新带上。
    ErrorLogService.instance.log('runSrsDonation.keepPending', e, stack);
  }
}
