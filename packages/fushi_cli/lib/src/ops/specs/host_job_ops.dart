/// 宿主后台任务（ASR / OCR 等，互联设计 §3.4「通用任务协议」）的操作声明（架构重构 C3
/// 「跨宿主能力只写一份」）。
///
/// 同一组任务操作挂在两个宿主上：无头服务端的 admin API（`/api/admin/jobs`：WebUI、
/// `fushi_server ctl`、服务端 AI 助手）与互联 host 的 `/api/jobs`（已配对设备把输入传上来、
/// 让 host 跑、取回产物）。参数、风险与说明只在这里写一份，实现只在 engine 写一份
/// （`packages/fushi_engine/lib/sync/host_jobs/host_job_ops.dart` 的 `buildHostJobOps`），
/// 宿主只注入任务管理器。
///
/// 每个挂载面一组声明（[HostJobOpMount]）：差别是路由根、路径风格（admin 既有的按字面
/// 匹配 / 互联的按段）与操作 id（服务端的 id 已持久化进操作记录，沿用不改；互联面的
/// 操作不进任何操作目录，id 只作诊断）。admin 面只挂「看 / 删」：建任务要先传输入文件，
/// 只有互联面有上传与取产物的原始端点（[HostJobOps.input] / [HostJobOps.result] /
/// [HostJobOps.resultNamed]）。
library;

import 'package:fushi_cli/src/ctl_routes.dart'
    show CtlCall, CtlPathStyle, CtlRoute;
import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

/// 任务能力的 JSON 操作种类（每个挂载面各一条 [OpSpec]，没挂的为 null）。
enum HostJobOpKind {
  /// 全部任务（新的在前）。
  list,

  /// 新建（只登记 kind + params，输入另走上传）。
  create,

  /// 一个任务（轮询）。
  get,

  /// 按内容哈希认领 host 本地已有的输入。
  match,

  /// 输入齐了，开跑。
  start,

  /// 取消 + 清理（记录与产物一起删）。
  delete,
}

/// 一个挂载面上的任务操作声明。
final class HostJobOpMount {
  const HostJobOpMount._({
    required this.surface,
    required this.root,
    required this.list,
    required this.delete,
    this.create,
    this.getOne,
    this.match,
    this.start,
  });

  /// 服务端 admin（id 是服务端操作记录里既有的那一组）。
  static const HostJobOpMount server = HostJobOpMount._(
    surface: 'server',
    root: HostJobOps.adminRoot,
    list: ServerHostJobOps.list,
    delete: ServerHostJobOps.delete,
  );

  /// 互联 host（已配对设备）：整套任务协议。
  static const HostJobOpMount interconnect = HostJobOpMount._(
    surface: 'interconnect',
    root: HostJobOps.interconnectRoot,
    list: InterconnectHostJobOps.list,
    create: InterconnectHostJobOps.create,
    getOne: InterconnectHostJobOps.getOne,
    match: InterconnectHostJobOps.match,
    start: InterconnectHostJobOps.start,
    delete: InterconnectHostJobOps.delete,
  );

  /// 诊断用的挂载面名。
  final String surface;

  /// 路由根。
  final String root;

  final OpSpec list;
  final OpSpec? create;
  final OpSpec? getOne;
  final OpSpec? match;
  final OpSpec? start;
  final OpSpec delete;

  /// [kind] 的声明；这一面没挂它返回 null。
  OpSpec? operator [](HostJobOpKind kind) => switch (kind) {
    HostJobOpKind.list => list,
    HostJobOpKind.create => create,
    HostJobOpKind.get => getOne,
    HostJobOpKind.match => match,
    HostJobOpKind.start => start,
    HostJobOpKind.delete => delete,
  };

  /// 这一面挂了哪些操作（按 [HostJobOpKind] 顺序）。
  Iterable<HostJobOpKind> get kinds =>
      HostJobOpKind.values.where((HostJobOpKind k) => this[k] != null);
}

/// 两个面共用的路由根与参数对象。
abstract final class HostJobOps {
  /// 服务端 admin 的路由根。
  static const String adminRoot = '/api/admin/jobs';

  /// 互联 host 的路由根。
  static const String interconnectRoot = '/api/jobs';

  /// 任务 id（路径段）。实现另拒绝空 id、`..` 与 `/`（两个面同一条判据）。
  static const OpParam id = OpParam.string(
    'id',
    description: 'Id from the matching list operation.',
    required: true,
    inPath: true,
  );

  /// 不可逆操作的表态（只约束模型发起的调用；人手调用由各自的界面确认）。服务端的删除
  /// 一直带这个参数（与服务端其它不可逆操作同一个参数对象）。
  static const OpParam confirm = OpParam.userGate(
    'confirm',
    description: 'The user confirmed this irreversible operation in the app.',
  );

  static const OpParam kind = OpParam.string(
    'kind',
    description: 'Job kind the host announces in its jobs capability.',
    required: true,
  );

  static const OpParam params = OpParam.object(
    'params',
    description: 'Kind-specific job parameters.',
  );

  /// 值是上传清单（名字 + 摘要），不是文件系统路径（[OpParamRole.entityRef]）。
  static const OpParam files = OpParam(
    'files',
    OpParamType.objectList,
    role: OpParamRole.entityRef,
    description:
        'Inputs the client would upload: [{name, sha256, size}]; the host '
        'claims the ones it already has.',
    required: true,
  );

  /// 原始端点的输入名（上传）。
  static const OpParam inputName = OpParam.string(
    'name',
    description: 'Input file name (only the file-name segment is kept).',
    required: true,
    inPath: true,
  );

  /// 原始端点的产物名（取产物；不给 = 主产物）。
  static const OpParam outputName = OpParam.string(
    'name',
    description: 'Output file name.',
    required: true,
    inPath: true,
  );

  /// 上传一份输入（请求体 = 文件字节）→ 任务行。
  static const OpSpec input = OpSpec.raw(
    id: 'interconnect.job.input',
    method: 'PUT',
    pattern: '$interconnectRoot/:id/input/:name',
    summary: 'Upload one input file of a pending job (body = bytes).',
    params: <OpParam>[id, inputName],
  );

  /// 取主产物（`GET` / `HEAD`；任务没完成回 409 `not_done`）。
  static const OpSpec result = OpSpec.raw(
    id: 'interconnect.job.result',
    method: CtlRoute.anyMethod,
    pattern: '$interconnectRoot/:id/result',
    summary: 'Download the primary output of a finished job (GET / HEAD).',
    params: <OpParam>[id],
  );

  /// 取一份具名产物。
  static const OpSpec resultNamed = OpSpec.raw(
    id: 'interconnect.job.result-named',
    method: CtlRoute.anyMethod,
    pattern: '$interconnectRoot/:id/result/:name',
    summary: 'Download one named output of a finished job (GET / HEAD).',
    params: <OpParam>[id, outputName],
  );
}

abstract final class _Shape {
  static const String listSummary =
      'List background jobs (ASR / OCR / subtitle) on this host.';
  static const String createSummary =
      'Register a job (kind + params); inputs are uploaded separately, then '
      'the job is started. Undo deletes it.';
  static const List<OpParam> createParams = <OpParam>[
    HostJobOps.kind,
    HostJobOps.params,
  ];
  static const String getSummary = 'One background job (state, progress).';
  static const List<OpParam> byId = <OpParam>[HostJobOps.id];
  static const String matchSummary =
      'Claim inputs the host already has by content hash so they need not be '
      'uploaded; pending = the host is still hashing cold files.';
  static const List<OpParam> matchParams = <OpParam>[
    HostJobOps.id,
    HostJobOps.files,
  ];
  static const String startSummary = 'Start a job whose inputs are complete.';
  static const String deleteSummary =
      'Delete a background job record and its output.';
  static const List<OpParam> deleteParams = <OpParam>[
    HostJobOps.id,
    HostJobOps.confirm,
  ];
}

/// 服务端 admin 上的任务操作。
abstract final class ServerHostJobOps {
  static const String _root = HostJobOps.adminRoot;

  static const OpSpec list = OpSpec(
    id: 'server.job.list',
    method: 'GET',
    pattern: _root,
    paths: CtlPathStyle.span,
    summary: _Shape.listSummary,
  );

  /// admin 的删除按字面匹配、id 原样不解码（既有契约，`admin_route_table_guard_test`）。
  static const OpSpec delete = OpSpec(
    id: 'server.job.delete',
    method: 'DELETE',
    pattern: '$_root/:id',
    paths: CtlPathStyle.spanRaw,
    summary: _Shape.deleteSummary,
    risk: OpRisk.irreversible,
    params: _Shape.deleteParams,
  );
}

/// 互联 host 上的任务操作（已配对设备；不进任何操作目录）。不同版本的对端之间的 wire：
/// 新版客户端多带的字段，老 host 照旧忽略——经 HTTP 进来的调用一律告警不拒绝
/// （[CtlCall.ignoredParams]），不写在单条声明上。
abstract final class InterconnectHostJobOps {
  static const String _root = HostJobOps.interconnectRoot;

  static const OpSpec list = OpSpec(
    id: 'interconnect.job.list',
    method: 'GET',
    pattern: _root,
    summary: _Shape.listSummary,
  );

  static const OpSpec create = OpSpec(
    id: 'interconnect.job.create',
    method: 'POST',
    pattern: _root,
    summary: _Shape.createSummary,
    risk: OpRisk.write,
    params: _Shape.createParams,
  );

  static const OpSpec getOne = OpSpec(
    id: 'interconnect.job.get',
    method: 'GET',
    pattern: '$_root/:id',
    summary: _Shape.getSummary,
    params: _Shape.byId,
  );

  static const OpSpec match = OpSpec(
    id: 'interconnect.job.match',
    method: 'POST',
    pattern: '$_root/:id/inputs/match',
    summary: _Shape.matchSummary,
    params: _Shape.matchParams,
  );

  /// 开跑之后收不回（取消只是中止，任务回不到待上传）。
  static const OpSpec start = OpSpec(
    id: 'interconnect.job.start',
    method: 'POST',
    pattern: '$_root/:id/start',
    summary: _Shape.startSummary,
    risk: OpRisk.irreversible,
    params: _Shape.byId,
  );

  static const OpSpec delete = OpSpec(
    id: 'interconnect.job.delete',
    method: 'DELETE',
    pattern: '$_root/:id',
    summary: _Shape.deleteSummary,
    risk: OpRisk.irreversible,
    params: _Shape.deleteParams,
  );
}
