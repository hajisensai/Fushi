/// 服务端后台动作任务的操作声明。实现在
/// `packages/fushi_server/lib/src/admin/admin_ops.dart`（转给 admin API 的
/// `GET /api/admin/tasks/<id>`）。
///
/// 服务端的库扫描、补刮、AI 识别、拉模型是「启动就返回、在后台跑」的动作：启动的
/// 回包带 `taskId`，按它读这里的状态。任务表只在服务端进程内，重启后旧 id 读出来是
/// 404（任务视为已结束）。
library;

import 'package:fushi_cli/src/ctl_routes.dart' show CtlPathStyle;
import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

abstract final class ServerTaskOps {
  /// 路由根。
  static const String root = '/api/admin/tasks';

  static const OpParam id = OpParam.string(
    'id',
    description:
        'Task id: taskId in the result of the operation that started the '
        'background action.',
    required: true,
    inPath: true,
  );

  /// 读一个后台动作任务的状态。
  static const OpSpec get = OpSpec(
    id: 'server.task.get',
    method: 'GET',
    pattern: '$root/:id',
    paths: CtlPathStyle.span,
    summary:
        'State of one server background task (library scan, metadata sweep, '
        'AI identify, model download): running / succeeded / failed, with '
        'its summary, error and result. Tasks live in server memory only: '
        'after a server restart an old id is not found.',
    params: <OpParam>[id],
  );
}
