/// 下载任务的操作实现（架构重构 C3「跨宿主能力只写一份」）：app 控制通道、服务端
/// admin、互联 host 三个宿主挂的是这同一份实现。
///
/// 声明（id、路径、参数、风险）在 `packages/fushi_cli/lib/src/ops/specs/download_ops.dart`
/// （[DownloadOps]），这里按声明 `bind` 实现、撤销与长任务读数，得到 [FushiOp]；宿主只
/// 注入任务门面（[DownloadOpFacade]）：
///
/// - 服务端 / 互联 host：[HostDownloadOpFacade] 包一个 [HostDownloadHost]
///   （`ServerDownloadHost` / `AppDownloadHost`，二者共用 [PipelineHostDownloadJobs]）；
/// - app 控制通道：`fushi/lib/src/ops/ctl_download_job_routes.dart` 按 `device` 选门面——
///   本机（管线任务 + `direct:` 直链队列，按任务 id 前缀分流）或代下载的互联 host。
///   特例全在 app 的门面里，这份实现不认识直链或远端。
///
/// 三个面同一套语义（以前各写一份时分叉过：服务端删一个不存在的任务静默回 ok、互联
/// 拒 `..` 而 admin 不拒、新建撤销一边只取消一边连数据删、回包各一个形状）：
/// - 参数按声明在进实现之前校验完（[OpArgs.parse]）；任务 id 一律过 [_validId]
///   （空、`..`、`/` 都 400）；
/// - 回包取三家的并集，只增不减：列表 = 能力位 + 任务表；新建 = 任务行 + `jobId` /
///   `title` / `subtitlePolicy` / `priority`；暂停 / 重试 `{ok}`；恢复 / 优先级 = 任务行；
///   删除 `{ok, jobId, deletedFiles, undeletedFiles, retainedTorrent?}`；由互联 host 代办的
///   另带 `device` / `remote`。删除是「部分成功」时（任务已删、但部分已下载文件被占用
///   没删掉，或种子没能从下载后端摘掉，[VideoDownloadJobDeleteIncomplete]）三个面都回
///   200：`undeletedFiles` 列出没删掉的文件（非空时 `deletedFiles: false`，BUG-5864）、
///   `retainedTorrent` 是可能仍在下载后端里的种子 info hash、`message` 说明——任务已经
///   不在了，回 500 会让调用方以为没删、重试又 404；
/// - 错误统一成 [CtlFailure]，各宿主按自己的错误体编码：任务不存在 404 `not_found`，
///   状态不对 409 `conflict`，这台机器没有下载能力 400 `unsupported`（列表回
///   `supported: false`）；门面与下载管线抛的下载域异常（已入队、下载后端要用户先处理 /
///   没配好、参数不合格）按全仓唯一一张表换码（[downloadCtlFailure]，接在每条操作的路由
///   上，见 `download_failures.dart`）；
/// - 撤销读得出每一代旧载荷（操作记录是冻结的持久化数据，[_payloadJobId]）。
library;

import 'dart:convert';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart'
    show
        VideoDownloadJobDeleteIncomplete,
        VideoDownloadSubtitlePolicy,
        downloadJobWrites;
import 'package:fushi_engine/sync/downloads/download_failures.dart';
import 'package:fushi_engine/sync/downloads/host_download_host.dart';

/// 远端撤销是单次条件命令。客户端不先列远端任务再据此发普通写入。
enum DownloadRestoreAction { discard, reopen, cancel }

/// 远端只有生命周期类的条件命令（作废新建 / 带回暂停的 / 再暂停）；远端协议没有优先级
/// 等写入，撤销也就没有对应的条件命令（[DownloadOpsImpl] 对远端门面直接判 failed，
/// 不在客户端「先读再写」）。
abstract interface class RemoteDownloadRestore {
  /// [createdAt]：凭据里记的任务创建时刻，host 在同一次条件命令里核对（id 被复用 =
  /// superseded）；凭据里没有就不核对。
  Future<OpUndoOutcome> restoreLifecycle(
    String id,
    DownloadRestoreAction action, {
    int? createdAt,
  });
}

/// 一次操作背后的任务门面（宿主注入，见库文档）。按任务 id 取不到的一律抛 404
/// [CtlFailure]；状态不允许的操作抛 409；这个门面做不了的操作抛 400（带原因）。
abstract interface class DownloadOpFacade {
  /// 回包里标注的执行设备：null = 不标（服务端 / 互联 host 回自己的任务）；app 的本机
  /// 门面是 `local`，互联 host 的门面是它的设备名。
  String? get device;

  /// 任务由互联 host 代办（回包带 `remote: true`）。
  bool get remote;

  /// 能力位（`supported` / `backend` / `kinds` …），并进列表回包。
  Future<Map<String, Object?>> capability();

  Future<List<Map<String, Object?>>> listJobs();

  Future<Map<String, Object?>> getJob(String id);

  /// 种子详情（任务行 + 文件清单 + 种子快照 + 落盘位置）。
  Future<Map<String, Object?>> details(String id);

  Future<List<Map<String, Object?>>> subtitles(String id);

  /// 新建。[values] 是这一面声明过、调用方给了的新建字段（按名字，已按声明转换）。
  /// 回包至少带 `jobId` 与 `title`。
  Future<Map<String, Object?>> add(Map<String, Object?> values);

  /// 暂停 / 取消（已下数据保留）。
  Future<void> cancel(String id);

  Future<void> retry(String id);

  /// 恢复已暂停的任务，回任务行。
  Future<Map<String, Object?>> resume(String id);

  /// 调排队优先级，回任务行。
  Future<Map<String, Object?>> setPriority(String id, int priority);

  /// 删除任务。[deleteFiles] null = 调用方没表态（各门面按自己的缺省）。
  Future<DownloadDeleteOutcome> delete(String id, {bool? deleteFiles});

  /// 撤销一次「暂停」：把已暂停 / 已取消的任务带回来（管线任务 resume；没有暂停态的
  /// 门面 retry 续传）。
  Future<void> reopen(String id);

  /// 撤销一次「新建」：任务连同还没下完的数据一起移除（已完成的任务调用方先挡掉）。
  /// 结果与 [delete] 同一形状：被占用没删掉的已下载文件、没能从下载后端摘掉的种子
  /// 都在里面，撤销据此报部分完成。
  Future<DownloadDeleteOutcome> discard(String id);

  /// 用完即调（互联 host 的门面要关连接）；其余门面什么也不做。
  void release();
}

/// [DownloadOpFacade.delete] 的结果：实际删没删文件（null = 由对端决定、这里分不出），
/// 任务已删但没删掉的已下载文件（被占用；非空时 [deletedFiles] 为 false），任务已删但
/// 可能仍留在下载后端里的种子（info hash；null = 没有遗留），外加给人看的说明。
/// 后两者都来自 [VideoDownloadJobDeleteIncomplete]。
typedef DownloadDeleteOutcome = ({
  bool? deletedFiles,
  List<String> undeletedFiles,
  String? retainedTorrent,
  String? message,
});

/// 部分成功的删除（任务行已删、但有文件被占用没删掉 / 种子没能从下载后端摘掉）在门面层
/// 的唯一结果形状：不是错误（任务已经不在了），是没删掉的文件清单（BUG-5864）+ 留在
/// 后端的种子，各带说明。
DownloadDeleteOutcome downloadDeleteOutcomeOfIncomplete(
  VideoDownloadJobDeleteIncomplete error,
) => (
  deletedFiles: error.deleteFiles && error.paths.isEmpty,
  undeletedFiles: error.paths,
  retainedTorrent: error.retainedTorrent?.torrentId,
  message: <String>[
    if (error.paths.isNotEmpty)
      'the download job was deleted, but ${error.paths.length} downloaded '
          'file(s) are still in use and were not deleted: '
          '${error.paths.join(', ')}',
    if (error.retainedTorrent case final retained?)
      'the download job was deleted, but its torrent ${retained.torrentId} '
          'may still be in the download backend (${retained.reason}); '
          'remove it there',
  ].join('; '),
);

/// 删除没有任何遗留（没有被占用的文件，也没有留在下载后端的种子）。
bool downloadDeleteOutcomeComplete(DownloadDeleteOutcome outcome) =>
    outcome.undeletedFiles.isEmpty && outcome.retainedTorrent == null;

/// 部分成功的删除结果（[downloadDeleteOutcomeComplete] 为 false）交给界面当失败提示时
/// 用的异常：任务卡按失败报，文案就是回包的说明。
final class DownloadDeleteIncompleteReport implements Exception {
  const DownloadDeleteIncompleteReport(this.outcome);

  final DownloadDeleteOutcome outcome;

  @override
  String toString() =>
      outcome.message ??
      'the download job was deleted, but '
          '${outcome.undeletedFiles.length} downloaded file(s) were not '
          'deleted${outcome.retainedTorrent == null ? '' : ' and its torrent '
                    '${outcome.retainedTorrent} may still be in the download '
                    'backend'}';
}

/// 从删除回包（[DownloadOpKind.delete] 的线上形状）读回 [DownloadDeleteOutcome]：互联
/// 客户端代办删除时用它，与三个面的回包同一份字段。老 host 不回 `undeletedFiles`，
/// 按空清单读。
DownloadDeleteOutcome downloadDeleteOutcomeFromWire(Map<String, Object?> json) {
  final Object? deleted = json['deletedFiles'];
  final Object? undeleted = json['undeletedFiles'];
  final Object? retained = json['retainedTorrent'];
  final Object? message = json['message'];
  return (
    deletedFiles: deleted is bool ? deleted : null,
    undeletedFiles: undeleted is List
        ? List<String>.unmodifiable(undeleted.whereType<String>())
        : const <String>[],
    retainedTorrent: retained is String && retained.isNotEmpty
        ? retained
        : null,
    message: message is String ? message : null,
  );
}

/// 宿主注入的依赖。
class DownloadOpHost {
  const DownloadOpHost({required this.facade, this.targets, this.availability});

  /// 包一个 [HostDownloadHost]（服务端 / 互联 host）：没有 `device` 可选，现取的 host 为
  /// null = 这台机器此刻没有下载能力。
  DownloadOpHost.single(
    HostDownloadHost? Function() host, {
    OpAvailability Function()? availability,
  }) : this(
         facade:
             (
               String? device, {
               required bool forAdd,
               required bool undoable,
             }) async {
               final HostDownloadHost? h = host();
               return h == null ? null : HostDownloadOpFacade(h);
             },
         availability: availability,
       );

  /// 按执行设备取门面。[device] 是调用方给的 `device`（只有 app 面声明它）；[forAdd]：
  /// 这是新建任务（app 缺省按「下载执行设备」偏好，任务操作缺省本机）。返回 null =
  /// 这台机器此刻没有下载能力。
  ///
  /// [undoable]：这次调用要撤销凭据（[OpArgs.undoReceipt] 非空——AI 助手与
  /// `/api/admin/ops/call` 的可撤销写操作）。门面背后的执行设备做不到条件撤销时
  /// （版本太旧的互联 host，没有 `conditionalRestore` 能力位）必须在任何写入之前抛
  /// [DownloadUndoUnsupportedByHost]：写操作必须可回滚，不留一笔撤销不了的写入。这个
  /// 要求是调用的显式参数，由处理器从 [OpArgs.undoReceipt] 读出来逐层传下去，门面不从
  /// 环境里（Zone 等）暗中取。读操作、撤销执行、不记撤销的直连调用一律 false。
  final Future<DownloadOpFacade?> Function(
    String? device, {
    required bool forAdd,
    required bool undoable,
  })
  facade;

  /// 落点清单（[DownloadOpKind.targets]，只有 app 面挂它）。
  final Future<Map<String, Object?>> Function()? targets;

  /// 宿主的模块门（app：下载中心）；null = 一直可用。
  final OpAvailability Function()? availability;
}

/// 按 [mount] 这一面声明的操作逐条 `bind`（[DownloadOpMount.kinds] 的顺序）。[views]：
/// 带不带只进操作目录的收窄视图（[DownloadOpMount.routeKinds] 之外的那些）——挂路由表
/// 时传 false，同一条端点不挂两遍。
List<FushiOp> buildDownloadOps(
  DownloadOpMount mount,
  DownloadOpHost opHost, {
  bool views = true,
}) {
  final _DownloadOps impl = _DownloadOps(opHost);
  final OpAvailability Function()? gate = opHost.availability;
  return mapDownloadFailures(<FushiOp>[
    for (final DownloadOpKind kind in views ? mount.kinds : mount.routeKinds)
      switch (kind) {
        DownloadOpKind.list => mount.list.bind(
          availability: gate,
          handler: impl.list,
        ),
        DownloadOpKind.targets => mount.targets!.bind(
          availability: gate,
          handler: (OpArgs args) => impl.targets(),
        ),
        DownloadOpKind.details => mount.details!.bind(
          availability: gate,
          handler: (OpArgs args) =>
              impl.on(args, (DownloadOpFacade f, String id) => f.details(id)),
        ),
        DownloadOpKind.subtitles => mount.subtitles.bind(
          availability: gate,
          handler: (OpArgs args) => impl.on(
            args,
            (DownloadOpFacade f, String id) async => <String, Object?>{
              'subtitles': await f.subtitles(id),
            },
          ),
        ),
        DownloadOpKind.get => mount.getOne!.bind(
          availability: gate,
          handler: (OpArgs args) =>
              impl.on(args, (DownloadOpFacade f, String id) => f.getJob(id)),
        ),
        DownloadOpKind.add => mount.add.bind(
          availability: gate,
          handler: impl.add,
          undo: impl.addUndo,
          taskStatus: mount.add.longRunning ? impl.taskStatus : null,
          taskIdOf: _DownloadOps.taskIdOf,
        ),
        DownloadOpKind.addWithTrackers => mount.addWithTrackers!.bind(
          availability: gate,
          handler: impl.add,
          undo: impl.addUndo,
          taskStatus: impl.taskStatus,
          taskIdOf: _DownloadOps.taskIdOf,
          gates: <OpParam, OpGateRule>{
            DownloadOps.trustMagnetAddresses: OpGateRule(
              modelOnly: true,
              neededFor: (OpArgs args) => magnetHasAddressParams(
                args.rawText(DownloadOps.magnetWithAddresses) ?? '',
              ),
              refusal: () => magnetWithoutAddressesForModel('magnet:?tr=')!,
            ),
          },
        ),
        DownloadOpKind.cancel => mount.cancel.bind(
          availability: gate,
          handler: (OpArgs args) => impl.conditional(
            args,
            impl.cancelAgainUndo,
            () => impl.on(args, (DownloadOpFacade f, String id) async {
              await f.cancel(id);
              return _ok;
            }),
          ),
          undo: impl.cancelUndo,
        ),
        DownloadOpKind.retry => mount.retry.bind(
          availability: gate,
          handler: (OpArgs args) => impl.conditional(
            args,
            impl.cancelUndo,
            () => impl.on(args, (DownloadOpFacade f, String id) async {
              await f.retry(id);
              return _ok;
            }),
          ),
          undo: impl.cancelAgainUndo,
        ),
        DownloadOpKind.resume => mount.resume!.bind(
          availability: gate,
          handler: (OpArgs args) =>
              impl.on(args, (DownloadOpFacade f, String id) => f.resume(id)),
          undo: impl.cancelAgainUndo,
        ),
        DownloadOpKind.priority => mount.priority!.bind(
          availability: gate,
          handler: (OpArgs args) =>
              impl.on(args, (DownloadOpFacade f, String id) async {
                final Map<String, Object?> prior = await f.getJob(id);
                final Map<String, Object?> result = await f.setPriority(
                  id,
                  args.integer(DownloadOps.priority)!,
                );
                return <String, Object?>{
                  ...result,
                  'previousPriority': prior['priority'],
                };
              }),
          undo: impl.priorityUndo,
        ),
        DownloadOpKind.delete => mount.delete.bind(
          availability: gate,
          handler: (OpArgs args) =>
              impl.conditional(args, impl.addUndo, () => impl.delete(args)),
          gates: <OpParam, OpGateRule>{
            DownloadOps.confirm: OpGateRule(
              modelOnly: !mount.deleteConfirmsEveryCaller,
              refusal: () => const CtlFailure.rejected('confirmation_required'),
            ),
          },
        ),
      },
  ]);
}

const Map<String, Object?> _ok = <String, Object?>{'ok': true};

/// 「新建了一个下载任务」的撤销，全仓唯一一份（[_DownloadOps.addUndo]）：任务写锁内读
/// 任务，已下完 / 已不在判 `superseded`，否则连同未下完的数据一起移除。`downloads.job.add`
/// 用的就是它；别的入口新建的任务（app 发现页入队 `video.discovery.acquire`）回包带上
/// `jobId`（最好连 `createdAt`）后直接挂这一份，不各写一遍「取消任务」的撤销——那样
/// 就得自己再按类型认一次下载域异常（BUG-5854 的第二份映射）。
OpUndo downloadJobAddUndo(DownloadOpHost opHost) =>
    _DownloadOps(opHost).addUndo;

/// 任务 id 的唯一判据：不能为空、不能带 `..` 或 `/`（三个面同一条）。
String _validId(String id) {
  if (id.trim().isEmpty || id.contains('..') || id.contains('/')) {
    throw CtlFailure.badRequest('bad download job id: $id');
  }
  return id;
}

/// 撤销载荷里的任务 id。载荷存在操作记录（`ai_agent_actions`）里，是冻结的持久化数据，
/// 每一代格式都要读得出：
/// - 现行格式与新建 / 服务端的旧格式：`{jobId, …}`；
/// - app 迁移前的暂停 / 重试 / 恢复（`inverseRouteUndo`）：`{id, device}`；
/// - app 迁移前的优先级（`snapshotUndo`）：`{params: {id}, old, new}`。
String? _payloadJobId(Map<String, Object?> payload) {
  for (final Object? id in <Object?>[payload['jobId'], payload['id']]) {
    if (id is String && id.isNotEmpty) return id;
  }
  final Object? params = payload['params'];
  if (params is Map && params['id'] is String) return params['id'] as String;
  return null;
}

/// 已经下完：撤销不再动它（文件可能已入库）。
bool _finished(Map<String, Object?> job) =>
    job['lifecycle'] == VideoDownloadJobLifecycle.completed ||
    job['lifecycle'] == 'done';

class _DownloadOps {
  _DownloadOps(this._opHost);

  final DownloadOpHost _opHost;

  /// 调用方给的执行设备（只有声明了 `device` 的面有）。
  static String? _device(OpArgs args) =>
      args.spec.params.any((OpParam p) => identical(p, DownloadOps.device))
      ? args.text(DownloadOps.device)
      : null;

  /// [undoable] 见 [DownloadOpHost.facade]。
  Future<DownloadOpFacade> _facade(
    String? device, {
    bool forAdd = false,
    required bool undoable,
  }) async =>
      await _opHost.facade(device, forAdd: forAdd, undoable: undoable) ??
      (throw const CtlFailure(400, 'unsupported', 'downloads not available'));

  /// 回包标上执行设备（互联 host 代办的另带 `remote: true`）。
  static Map<String, Object?> _decorate(
    DownloadOpFacade f,
    Map<String, Object?> reply,
  ) => <String, Object?>{
    ...reply,
    'device': ?f.device,
    if (f.remote) 'remote': true,
  };

  /// 互联 host 复用本地撤销的状态机，老 host 会忽略新参数，客户端发送前先检查能力位。
  Future<Map<String, Object?>> conditional(
    OpArgs args,
    OpUndo undo,
    Future<Map<String, Object?>> Function() normal,
  ) async {
    if (!args.spec.params.contains(DownloadOps.ifCurrent) ||
        args.boolean(DownloadOps.ifCurrent) != true) {
      return normal();
    }
    if (identical(undo, addUndo) &&
        args.boolean(DownloadOps.deleteFiles) != true) {
      throw const CtlFailure.badRequest('discard requires deleteFiles=true');
    }
    final OpUndoOutcome outcome = await undo.revert(<String, Object?>{
      'jobId': _validId(args.requiredText(DownloadOps.id)),
      if (args.spec.params.contains(DownloadOps.ifCreatedAt))
        'createdAt': ?args.integer(DownloadOps.ifCreatedAt),
    });
    return <String, Object?>{
      'restoreStatus': outcome.status.name,
      'message': ?outcome.message,
    };
  }

  /// 按 `device` 取门面、按路径取任务 id，跑 [body]，用完释放门面。
  Future<Map<String, Object?>> on(
    OpArgs args,
    Future<Map<String, Object?>> Function(DownloadOpFacade f, String id) body,
  ) async {
    final String id = _validId(args.requiredText(DownloadOps.id));
    final DownloadOpFacade f = await _facade(
      _device(args),
      undoable: args.undoReceipt != null,
    );
    try {
      return _decorate(
        f,
        await downloadJobWrites.runReentrant(id, () => body(f, id)),
      );
    } finally {
      f.release();
    }
  }

  Future<Map<String, Object?>> list(OpArgs args) async {
    final DownloadOpFacade? f = await _opHost.facade(
      _device(args),
      forAdd: false,
      undoable: false,
    );
    if (f == null) {
      return const <String, Object?>{'supported': false, 'jobs': <Object?>[]};
    }
    try {
      return _decorate(f, <String, Object?>{
        ...await f.capability(),
        'jobs': await f.listJobs(),
      });
    } finally {
      f.release();
    }
  }

  Future<Map<String, Object?>> targets() => _opHost.targets!.call();

  Future<Map<String, Object?>> add(OpArgs args) async {
    final Map<String, Object?> values = Map<String, Object?>.of(
      args.declaredValues,
    )..remove(DownloadOps.device.name);
    final DownloadOpFacade f = await _facade(
      _device(args),
      forAdd: true,
      undoable: args.undoReceipt != null,
    );
    try {
      return _decorate(f, await f.add(values));
    } finally {
      f.release();
    }
  }

  Future<Map<String, Object?>> delete(OpArgs args) => downloadJobWrites
      .runReentrant(_validId(args.requiredText(DownloadOps.id)), () async {
        final String id = _validId(args.requiredText(DownloadOps.id));
        final DownloadOpFacade f = await _facade(
          _device(args),
          undoable: args.undoReceipt != null,
        );
        try {
          final DownloadDeleteOutcome outcome = await f.delete(
            id,
            deleteFiles: args.boolean(DownloadOps.deleteFiles),
          );
          return _decorate(f, <String, Object?>{
            'ok': true,
            'jobId': id,
            'deletedFiles': outcome.deletedFiles,
            'undeletedFiles': outcome.undeletedFiles,
            'retainedTorrent': ?outcome.retainedTorrent,
            'message': ?outcome.message,
          });
        } finally {
          f.release();
        }
      });

  /// 新建的长任务 id（[taskStatus] 读它）：本机任务就是 `jobId`（会话存档里已有的
  /// 格式）；由互联 host 代办的（回包 `remote: true`，「下载执行设备」偏好或调用方给了
  /// `device`）写成 `<设备名>/<jobId>`——任务 id 不含 `/`（[_validId]），读数时按设备名
  /// 取回同一个门面，而不是拿远端的 jobId 去问本机。
  static String? taskIdOf(Object? result) {
    if (result is! Map) return null;
    final Object? jobId = result['jobId'];
    if (jobId is! String || jobId.isEmpty) return null;
    final Object? device = result['device'];
    return result['remote'] == true && device is String && device.isNotEmpty
        ? '$device/$jobId'
        : jobId;
  }

  /// 长任务读数：按 [taskIdOf] 给的任务 id 取门面（带设备名的去那台互联 host），读一次
  /// 任务。
  Future<OpTaskStatus> taskStatus(String taskId) =>
      guardDownloadFailures(() async {
        final int slash = taskId.lastIndexOf('/');
        final String jobId = taskId.substring(slash + 1);
        final DownloadOpFacade f = await _facade(
          slash > 0 ? taskId.substring(0, slash) : null,
          undoable: false,
        );
        try {
          return downloadJobTaskStatus(await f.getJob(jobId), jobId);
        } finally {
          f.release();
        }
      });

  /// 撤销的共同骨架：从载荷取任务 id 与执行设备，读一次任务，交给 [body]。任务已经
  /// 不在了（404）= 被别的操作抢先了（superseded）。
  Future<OpUndoOutcome> _restore(
    Map<String, Object?> payload,
    Set<String> fields,
    DownloadRestoreAction? action,
    Future<OpUndoOutcome> Function(
      DownloadOpFacade f,
      Map<String, Object?> job,
      String id,
    )
    body,
  ) async {
    final String? id = _payloadJobId(payload);
    if (id == null) return const OpUndoOutcome.failed('撤销记录里没有任务 id');
    final Object? device = payload['device'];
    try {
      return await guardDownloadFailures(() async {
        final DownloadOpFacade f = await _facade(
          device is String && device.isNotEmpty ? device : null,
          undoable: false,
        );
        try {
          if (f.remote) {
            // 远端任务只能经 host 的单次条件命令还原（比较与写入在 host 的任务写锁内）；
            // 没有条件命令的写入（优先级）不在客户端先读再写。
            if (action == null) {
              return const OpUndoOutcome.failed('远端协议没有这项操作的条件撤销');
            }
            if (f case final RemoteDownloadRestore remote) {
              final Object? createdAt = payload['createdAt'];
              return await remote.restoreLifecycle(
                id,
                action,
                createdAt: createdAt is int ? createdAt : null,
              );
            }
            return const OpUndoOutcome.failed('远端不支持条件撤销');
          }
          return await downloadJobWrites.runReentrant(id, () async {
            final Map<String, Object?> current = await f.getJob(id);
            final Map<String, Object?> owned = <String, Object?>{
              for (final String field in fields) field: current[field],
            };
            if (payload['createdAt'] != null &&
                payload['createdAt'] != current['createdAt']) {
              return const OpUndoOutcome.superseded();
            }
            return body(f, owned, id);
          });
        } finally {
          f.release();
        }
      });
    } on CtlFailure catch (failure) {
      return failure.status == 404
          ? OpUndoOutcome.superseded(failure.message)
          : OpUndoOutcome.failed(failure.message ?? failure.code);
    }
  }

  /// 撤销载荷里记的执行设备：调用方给的选择器，没给而任务落在互联 host 上（「下载执行
  /// 设备」偏好）时取回包里的设备名。本机任务不记。
  static String? _undoDevice(OpArgs args, Object? result) {
    final String? given = _device(args);
    if (given != null && given != 'local') return given;
    if (result is Map &&
        result['remote'] == true &&
        result['device'] is String) {
      return result['device'] as String;
    }
    return null;
  }

  /// 新建的撤销：没下完的连同数据一起移除；已经下完的不动（文件可能已入库）。
  late final OpUndo addUndo = OpUndo(
    ownedFields: const <String>{'lifecycle', 'jobId'},
    record: (OpArgs args, Map<String, Object?> before, Object? result) {
      final Map<Object?, Object?> map = result is Map
          ? result
          : const <Object?, Object?>{};
      return OpUndoRecord(
        payload: <String, Object?>{
          'jobId': map['jobId'],
          'createdAt': ?map['createdAt'],
          'device': _undoDevice(args, result),
        },
        after: map['title'] is String ? map['title'] as String : null,
      );
    },
    restore: ConditionalRestore(
      (Map<String, Object?> payload, Set<String> fields) => _restore(
        payload,
        fields,
        DownloadRestoreAction.discard,
        (DownloadOpFacade f, Map<String, Object?> job, String id) async {
          if (_finished(job)) {
            return const OpUndoOutcome.superseded(
              'download already finished; files are kept',
            );
          }
          final DownloadDeleteOutcome outcome = await f.discard(id);
          return downloadDeleteOutcomeComplete(outcome)
              ? const OpUndoOutcome.done()
              // 任务已移除，但部分已下载文件被占用没删掉（BUG-5864）/ 种子没能从下载
              // 后端摘掉：如实报部分完成。
              : OpUndoOutcome.partial(
                  outcome.message ??
                      'download job removed; ${outcome.undeletedFiles.length} '
                          'downloaded file(s) are still in use and were not '
                          'deleted: ${outcome.undeletedFiles.join(', ')}',
                );
        },
      ),
    ),
  );

  OpUndoRecord _byIdRecord(
    OpArgs args,
    Map<String, Object?> before,
    Object? result,
  ) => OpUndoRecord(
    payload: <String, Object?>{
      'jobId': args.requiredText(DownloadOps.id),
      if (result is Map) 'createdAt': ?result['createdAt'],
      'device': _undoDevice(args, result),
    },
  );

  /// 暂停的撤销：任务还停着就带回来，已经被别处恢复 / 删掉就算了。
  late final OpUndo cancelUndo = OpUndo(
    ownedFields: const <String>{'lifecycle'},
    record: _byIdRecord,
    restore: ConditionalRestore(
      (Map<String, Object?> payload, Set<String> fields) => _restore(
        payload,
        fields,
        DownloadRestoreAction.reopen,
        (DownloadOpFacade f, Map<String, Object?> job, String id) async {
          if (job['lifecycle'] != VideoDownloadJobLifecycle.cancelled) {
            return const OpUndoOutcome.superseded();
          }
          await f.reopen(id);
          return const OpUndoOutcome.done();
        },
      ),
    ),
  );

  /// 重试 / 恢复的撤销：再暂停；已经下完的不动，已经停着的算撤销完成。
  late final OpUndo cancelAgainUndo = OpUndo(
    ownedFields: const <String>{'lifecycle'},
    record: _byIdRecord,
    restore: ConditionalRestore(
      (Map<String, Object?> payload, Set<String> fields) => _restore(
        payload,
        fields,
        DownloadRestoreAction.cancel,
        (DownloadOpFacade f, Map<String, Object?> job, String id) async {
          if (_finished(job)) {
            return const OpUndoOutcome.superseded(
              'download already finished; files are kept',
            );
          }
          if (job['lifecycle'] == VideoDownloadJobLifecycle.cancelled) {
            return const OpUndoOutcome.done();
          }
          if (!const <String>{
            'active',
            'queued',
            'running',
            'waitingRetry',
          }.contains(job['lifecycle'])) {
            return const OpUndoOutcome.superseded();
          }
          await f.cancel(id);
          return const OpUndoOutcome.done();
        },
      ),
    ),
  );

  /// 优先级的撤销：当前值还是这次设的才写回旧值（被别处改过 = superseded）。
  late final OpUndo priorityUndo = OpUndo(
    ownedFields: const <String>{'priority'},
    record: (OpArgs args, Map<String, Object?> before, Object? result) {
      final Map job = result! as Map;
      final Object? after = job['priority'];
      return OpUndoRecord(
        payload: <String, Object?>{
          'jobId': args.requiredText(DownloadOps.id),
          'createdAt': ?job['createdAt'],
          'device': _undoDevice(args, result),
          'old': job['previousPriority'],
          'new': after,
        },
        before: '${job['previousPriority']}',
        after: '$after',
      );
    },
    restore: ConditionalRestore(
      (Map<String, Object?> payload, Set<String> fields) => _restore(
        payload,
        fields,
        null,
        (DownloadOpFacade f, Map<String, Object?> job, String id) async {
          if (jsonEncode(job['priority']) != jsonEncode(payload['new'])) {
            return const OpUndoOutcome.superseded();
          }
          final Object? old = payload['old'];
          if (old is! int) return const OpUndoOutcome.failed('缺少原优先级');
          await f.setPriority(id, old);
          return const OpUndoOutcome.done();
        },
      ),
    ),
  );
}

/// 一个下载任务的状态 → [OpTaskStatus]（新建操作的长任务读数；app 的「发现页下载」等
/// 别的长任务也按 jobId 读同一份）。种子任务的 `lifecycle` 是
/// `VideoDownloadJobLifecycle`（active / needsAttention / completed / failed /
/// cancelled），app 直链任务是 `DiscoveryDownloadStatus`（queued / running /
/// waitingRetry / done / failed / cancelled）。`needsAttention` = 流水线停下等人处理，
/// 不会自己再推进，对轮询而言是终点：报告未成功并带上 `lastError`。
OpTaskStatus downloadJobTaskStatus(Map<String, Object?> job, String jobId) {
  final String lifecycle = '${job['lifecycle']}';
  final String label = 'download ${_text(job['title']) ?? jobId}';
  if (lifecycle == VideoDownloadJobLifecycle.completed || lifecycle == 'done') {
    final String? detail = _text(job['imported']) ?? _basename(job['filePath']);
    return OpTaskStatus(
      terminal: true,
      succeeded: true,
      summary: detail == null
          ? '$label $lifecycle'
          : '$label $lifecycle: $detail',
      data: job,
    );
  }
  if (lifecycle == VideoDownloadJobLifecycle.needsAttention ||
      lifecycle == VideoDownloadJobLifecycle.failed ||
      lifecycle == VideoDownloadJobLifecycle.cancelled) {
    final String? error = _text(job['lastError']);
    return OpTaskStatus(
      terminal: true,
      summary: error == null
          ? '$label $lifecycle'
          : '$label $lifecycle: $error',
      data: job,
    );
  }
  return OpTaskStatus(terminal: false, summary: '$label $lifecycle', data: job);
}

String? _text(Object? raw) {
  final String? value = raw?.toString().trim();
  return value == null || value.isEmpty ? null : value;
}

String? _basename(Object? path) {
  final String? value = _text(path);
  if (value == null) return null;
  final List<String> parts = value.split(RegExp(r'[\\/]'));
  return parts.lastWhere((String s) => s.isNotEmpty, orElse: () => value);
}

/// 一个 [HostDownloadHost] 当门面（服务端、互联 host，以及 app 本机的管线任务）。
class HostDownloadOpFacade implements DownloadOpFacade {
  HostDownloadOpFacade(this.host, {this.device});

  final HostDownloadHost host;

  @override
  final String? device;

  @override
  bool get remote => false;

  Future<VideoDownloadJobRow> _job(String id) async =>
      await host.getJob(id) ??
      (throw CtlFailure.notFound('no such download job: $id'));

  @override
  Future<Map<String, Object?>> capability() => host.capability();

  @override
  Future<List<Map<String, Object?>>> listJobs() async => <Map<String, Object?>>[
    for (final VideoDownloadJobRow row in await host.listJobs())
      videoDownloadJobToWire(row),
  ];

  @override
  Future<Map<String, Object?>> getJob(String id) async =>
      videoDownloadJobToWire(await _job(id));

  @override
  Future<Map<String, Object?>> details(String id) async {
    final HostDownloadJobDetails details =
        await host.jobDetails(id) ??
        (throw CtlFailure.notFound('no such download job: $id'));
    return <String, Object?>{
      ...videoDownloadJobToWire(await _job(id)),
      ...downloadJobDetailsToWire(details),
    };
  }

  @override
  Future<List<Map<String, Object?>>> subtitles(String id) async {
    final List<VideoDownloadJobSubtitleRow> rows =
        await host.listJobSubtitles(id) ??
        (throw CtlFailure.notFound('unknown download job: $id'));
    return <Map<String, Object?>>[
      for (final VideoDownloadJobSubtitleRow row in rows)
        videoDownloadJobSubtitleToWire(row),
    ];
  }

  @override
  Future<Map<String, Object?>> add(Map<String, Object?> values) async {
    final HostDownloadAddRequest request = hostDownloadAddRequestOf(values);
    final String jobId = await host.add(request);
    final Object? priority = values[DownloadOps.addPriority.name];
    if (priority is int && priority != 0) {
      await host.setJobPriority(jobId, priority);
    }
    final VideoDownloadJobRow? row = await host.getJob(jobId);
    final Set<int>? files = request.selectedFileIndexes;
    return <String, Object?>{
      if (row != null) ...videoDownloadJobToWire(row),
      'jobId': jobId,
      'title': request.title,
      'targetSourceId': ?row?.targetSourceId,
      'subtitlePolicy':
          (request.subtitlePolicy ?? VideoDownloadSubtitlePolicy.none).name,
      if (files != null) 'files': files.toList()..sort(),
      'priority': row?.priority ?? (priority is int ? priority : 0),
    };
  }

  @override
  Future<void> cancel(String id) async {
    await _job(id);
    await host.cancelJob(id);
  }

  @override
  Future<void> retry(String id) async {
    await _job(id);
    await host.retryJob(id);
  }

  @override
  Future<Map<String, Object?>> resume(String id) async {
    final VideoDownloadJobRow job = await _job(id);
    if (!videoDownloadJobCanResume(job)) {
      throw CtlFailure.conflict(
        'only a paused job can be resumed (now: ${job.lifecycle})',
      );
    }
    await host.resumeJob(id);
    return videoDownloadJobToWire(await _job(id));
  }

  @override
  Future<Map<String, Object?>> setPriority(String id, int priority) async {
    final VideoDownloadJobRow job = await _job(id);
    if (!videoDownloadJobCanSetPriority(job)) {
      throw CtlFailure.conflict(
        'only a queued / running job has a priority (now: ${job.lifecycle})',
      );
    }
    await host.setJobPriority(id, priority);
    return videoDownloadJobToWire(await _job(id));
  }

  @override
  Future<DownloadDeleteOutcome> delete(String id, {bool? deleteFiles}) async {
    await _job(id);
    try {
      return (
        deletedFiles: await host.deleteJob(id, deleteFiles: deleteFiles),
        undeletedFiles: const <String>[],
        retainedTorrent: null,
        message: null,
      );
    } on VideoDownloadJobDeleteIncomplete catch (error) {
      return downloadDeleteOutcomeOfIncomplete(error);
    }
  }

  @override
  Future<void> reopen(String id) => host.resumeJob(id);

  @override
  Future<DownloadDeleteOutcome> discard(String id) async {
    final VideoDownloadJobRow job = await _job(id);
    if (job.lifecycle == VideoDownloadJobLifecycle.completed) {
      throw const CtlFailure.notFound('任务已下载完成');
    }
    if (job.lifecycle == VideoDownloadJobLifecycle.active) {
      await host.cancelJob(id);
      if ((await _job(id)).lifecycle != VideoDownloadJobLifecycle.cancelled) {
        throw const CtlFailure.notFound('任务状态已变');
      }
    }
    try {
      return (
        deletedFiles: await host.deleteJob(id, deleteFiles: true),
        undeletedFiles: const <String>[],
        retainedTorrent: null,
        message: null,
      );
    } on VideoDownloadJobDeleteIncomplete catch (error) {
      return downloadDeleteOutcomeOfIncomplete(error);
    }
  }

  @override
  void release() {}
}
