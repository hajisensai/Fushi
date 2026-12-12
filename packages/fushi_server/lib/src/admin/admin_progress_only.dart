/// admin API 的 progress-only 记录端点（[AdminEndpoints.progressOnlyList] /
/// [AdminEndpoints.progressOnlyDelete]）：互联 host 替已配对设备记着的、本机库里**没有**的书 /
/// 有声书 / 视频的进度，以及在线源章节式漫画的每章状态（设计稿
/// `docs/specs/2026-11-28-progress-only-books-design.md` §8 / §7）。
///
/// - `GET    /api/admin/progress-only`               全部记录（新改的在前）+ 条数 + 上限：
///                                                    `{"supported": true, "count": n, "limit": 20000,
///                                                    "records": [ProgressOnlyRecordInfo.toJson()…]}`；
/// - `DELETE /api/admin/progress-only/<kind>/<key>`  删一条（`kind` = book / audiobook / video /
///                                                    manga_chapters（一部作品连同全部章）；
///                                                    `key` 整段 URL 编码，可含 `/`、空格、CJK）：
///                                                    删了回 `{"ok": true}`，没有这条回 404，
///                                                    不认识的 kind 回 400。
///
/// 记录不过期，只有这里显式删除或真条目入库后的收养会让它消失。删除由管理员在 WebUI / `ctl` 里
/// 确认过；还留着这个条目的设备下次推进度时会重新建一条（设计如此，§5.4），所以不进远端 AI
/// 助手的操作目录（端点声明 `exposeToAgent: false`）。
///
/// 库服务的模块表里没装 `progressOnly`（[ProgressOnlyHost]）时：列表回 `supported: false` 的空表（同
/// 下载 / 订阅没装配时的口径），删除回 409 [kAdminProgressOnlyUnsupported]。
library;

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/library_host_modules.dart';
import 'package:fushi_server/src/admin/admin_endpoints.dart';
import 'package:fushi_server/src/admin/admin_wire.dart';

/// 库服务不支持 progress-only 记录时删除端点的错误短码。
const String kAdminProgressOnlyUnsupported = 'progress_only_unsupported';

class AdminProgressOnly {
  /// [progressOnly] 取互联 host 库服务模块表里的 `progressOnly` 槽位（生产是
  /// `HeadlessHost.libraryService.modules.progressOnly`）；每次请求现取，与互联端点读同一个槽位。
  AdminProgressOnly(this._progressOnly);

  final HostSlot<ProgressOnlyHost> Function() _progressOnly;

  /// 把两条端点挂进 admin 路由表。
  void register(AdminRouteTable t) {
    t
      ..json(
        AdminEndpoints.progressOnlyList,
        AdminBody.none,
        (CtlCall c) => _list(),
      )
      ..json(
        AdminEndpoints.progressOnlyDelete,
        AdminBody.none,
        (CtlCall c) => _delete(c.params['kind']!, c.params['key']!),
      );
  }

  Future<CtlReply> _list() async {
    final ProgressOnlyHost? host = _progressOnly().valueOrNull;
    if (host == null) {
      return const CtlReply(200, <String, Object?>{
        'supported': false,
        'count': 0,
        'limit': 0,
        'records': <Object?>[],
      });
    }
    final List<ProgressOnlyRecordInfo> records = await host
        .listProgressOnlyRecords();
    return CtlReply(200, <String, Object?>{
      'supported': true,
      'count': records.length,
      'limit': host.progressOnlyRecordLimit,
      'records': <Map<String, Object?>>[
        for (final ProgressOnlyRecordInfo r in records) r.toJson(),
      ],
    });
  }

  Future<CtlReply> _delete(String kindWire, String key) async {
    final ProgressOnlyRecordKind? kind = ProgressOnlyRecordKind.fromWire(
      kindWire,
    );
    if (kind == null) {
      return CtlReply(400, <String, Object?>{
        'error':
            'kind must be one of '
            '${ProgressOnlyRecordKind.values.map((ProgressOnlyRecordKind k) => k.wireValue).join(' / ')}',
      });
    }
    final ProgressOnlyHost? host = _progressOnly().valueOrNull;
    if (host == null) {
      return const CtlReply(409, <String, Object?>{
        'error': kAdminProgressOnlyUnsupported,
      });
    }
    if (!await host.deleteProgressOnlyRecord(kind, key)) {
      return const CtlReply(404, <String, Object?>{'error': 'not found'});
    }
    return const CtlReply(200, <String, Object?>{'ok': true});
  }
}
