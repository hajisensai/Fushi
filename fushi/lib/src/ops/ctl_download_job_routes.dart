import 'package:fushi_cli/fushi_cli.dart';
import 'package:path/path.dart' as p;
import 'package:fushi_engine/media/torrent/download_relocate_service.dart'
    show RelocateOutcome, RelocateStatus;
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart';

import 'package:fushi/src/models/store_compliance.dart';
import 'package:fushi/src/ops/op_describe_kit.dart';

/// 下载任务（下载管线）的操作实现（声明见
/// `packages/fushi_cli/lib/src/ops/specs/download_job_ops.dart`）：任务行「改名 / 移动」背后的
/// [VideoDownloadPipelineService.relocateJob]。下载中心属于 iOS 上架去掉的能力（判据只认
/// [StoreRestrictedCapability]）。
///
/// CLI 侧是 `fushi_cli dl relocate <jobId> (--to <目录> | --file <下标> --name <新名>)`。
List<FushiOp> buildDownloadJobOps(OpDescribeKit kit) => buildDownloadJobOpsFor(
  () => StoreRestrictedCapability.downloads.isAvailable
      ? kit.context.appModel.videoDownloadPipelineService
      : null,
  availability: kit.whenStoreAllows(StoreRestrictedCapability.downloads),
);

/// 操作本体：管线按回调注入；null = 不可用（合规门 / 下载中心还没起）。
List<FushiOp> buildDownloadJobOpsFor(
  VideoDownloadPipelineService? Function() pipeline, {
  OpAvailability Function()? availability,
}) => <FushiOp>[
  DownloadJobOps.relocate.bind(
    availability: availability,
    handler: (OpArgs args) async {
      final VideoDownloadPipelineService? service = pipeline();
      if (service == null) {
        throw const CtlFailure.unsupported('本机下载中心不可用或还没起来');
      }
      final String id = args.requiredText(DownloadJobOps.id);
      final VideoDownloadJobRelocation request = _relocationOf(args);
      final RelocateOutcome outcome;
      try {
        outcome = await service.relocateJob(id, request);
      } on VideoDownloadPipelineActionRequired catch (e) {
        throw CtlFailure.conflict(e.message);
      }
      return switch (outcome.status) {
        RelocateStatus.success => <String, Object?>{
          'id': id,
          'status': 'relocated',
          'newPath': outcome.newPath,
          'libraryRows': outcome.rowsMigrated,
        },
        RelocateStatus.unchanged => <String, Object?>{
          'id': id,
          'status': 'unchanged',
        },
        // 引擎没动：磁盘与库都没变。
        RelocateStatus.engineFailed => throw CtlFailure(
          502,
          'engine_failed',
          '下载引擎没能改名 / 移动，磁盘与库都没动：${outcome.error ?? ''}',
        ),
        // 磁盘已经动了，库还指着旧路径：必须如实报告，不当成功。
        RelocateStatus.libraryFailed => throw CtlFailure(
          500,
          'library_failed',
          '文件已改名 / 移动到 ${outcome.newPath ?? ''}，但库仍指向旧路径：'
              '${outcome.error ?? ''}',
        ),
      };
    },
  ),
];

/// 参数 → 请求：`moveTo` 与 `fileIndex + name` 恰好给一组。
VideoDownloadJobRelocation _relocationOf(OpArgs args) {
  final String? moveTo = args.text(DownloadJobOps.moveTo);
  final int? fileIndex = args.integer(DownloadJobOps.fileIndex);
  final String? name = args.text(DownloadJobOps.name);
  final bool rename = fileIndex != null || name != null;
  if ((moveTo != null) == rename) {
    throw const CtlFailure.badRequest(
      '要么给 moveTo（移动），要么给 fileIndex + name（改名）',
    );
  }
  if (moveTo != null) {
    // 目标目录由调用方原样给出（CLI 可能连着另一台设备，不替这台设备解析相对路径）：
    // 只认这台设备上的绝对路径。
    if (!p.isAbsolute(moveTo)) {
      throw CtlFailure.badRequest('moveTo 要是这台设备上的绝对路径：$moveTo');
    }
    return VideoDownloadJobMove(p.normalize(moveTo));
  }
  if (fileIndex == null || name == null) {
    throw const CtlFailure.badRequest('改名要同时给 fileIndex 与 name');
  }
  // 当前种子内路径由管线向后端现取：调用方只给下标与新名字。
  return VideoDownloadJobRename(fileIndex: fileIndex, newRelativePath: name);
}
