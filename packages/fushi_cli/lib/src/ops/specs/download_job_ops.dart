/// 只在 app 本机下载管线上的任务操作声明（改名 / 移动，[relocate]）。实现在 app
/// `fushi/lib/src/ops/ctl_download_job_routes.dart`（`bind`），CLI 命令在
/// `commands/data_commands.dart` 的 `dl` 组，都引用这里的同一个对象。
///
/// 三个宿主共有的下载任务操作（列 / 查 / 新建 / 取消 / 删除…）声明在
/// `download_ops.dart`（[AppDownloadOps] 等）；本操作背后是本机管线的
/// `relocateJob`，服务端与互联面没有，所以不进那张按挂载面分的表，但 op id 与路由根
/// 跟它们同一套（`downloads.job.*`、`/api/admin/downloads`）。
library;

import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';
import 'package:fushi_cli/src/ops/specs/download_ops.dart';

abstract final class DownloadJobOps {
  /// 路由根（与 [AppDownloadOps] 同根）。
  static const String root = DownloadOps.adminRoot;

  static const OpParam id = OpParam.string(
    'id',
    description: 'Download job id (see `dl ls`).',
    required: true,
    inPath: true,
  );

  static const OpParam moveTo = OpParam.string(
    'moveTo',
    description:
        'Move the whole task to this folder on this device (absolute path). '
        'Give either moveTo, or fileIndex + name.',
  );

  static const OpParam fileIndex = OpParam.integer(
    'fileIndex',
    description: 'Rename: index of the file inside the torrent (`dl detail`).',
    min: 0,
  );

  static const OpParam name = OpParam.string(
    'name',
    description:
        'Rename: new path of that file inside the torrent (`/`-separated, '
        'may add sub-folders; cannot leave the torrent).',
  );

  /// 改名 / 移动一个已完成任务下好的内容（TODO-1961-c+d）：经下载引擎改（做种不断），
  /// 库与任务表的路径同一事务跟过去。动的是用户磁盘上的文件，没有一键撤销（要改回
  /// 就再改 / 移一次），所以先确认。
  static const OpSpec relocate = OpSpec(
    id: 'downloads.job.relocate',
    method: 'POST',
    pattern: '$root/:id/relocate',
    summary:
        'Rename or move what a completed download job downloaded, through the '
        'download engine so seeding keeps working; library entries follow the '
        'new paths. Either moveTo (folder), or fileIndex + name (one file). '
        'Only completed video jobs whose torrent is still in its client.',
    risk: OpRisk.irreversible,
    params: <OpParam>[id, moveTo, fileIndex, name],
  );
}
