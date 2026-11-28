/// admin API 的 progress-only 记录端点（`/api/admin/progress-only`）：互联 host 替已配对设备
/// 记着的、本机库里**没有**的书 / 有声书 / 视频的进度，以及在线源章节式漫画的每章状态（设计稿
/// `docs/specs/2026-11-28-progress-only-books-design.md` §8 / §7.7）。
///
/// - `GET    /api/admin/progress-only`               全部记录（新改的在前）+ 条数 + 上限：
///                                                    `{"supported": true, "count": n, "limit": 20000,
///                                                    "records": [ProgressOnlyRecordInfo.toJson()…]}`；
/// - `DELETE /api/admin/progress-only/<kind>/<key>`  删一条（`kind` = book / audiobook / video /
///                                                    manga_chapters（一部作品连同全部章）；
///                                                    `key` 整段 URL 编码，可含 `/`、空格、CJK）：
///                                                    删了回 `{"ok": true}`，没有这条回 404。
///
/// 记录不过期，只有这里显式删除或真条目入库收养会让它消失。删除由管理员在 WebUI / `ctl` 里确认过；
/// 还留着这个条目的设备下次推进度时会重新建一条（设计如此，§5.4），所以不进远端 AI 助手的操作目录
/// （见 admin_ops.dart「不描述」）。
///
/// 库服务不是 [ProgressOnlyHost] 时（不支持这项能力）：列表回 `supported: false` 的空表（同下载 /
/// 订阅没装配时的口径），删除回 409 `progress_only_unsupported`。
library;

import 'dart:convert';

import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:shelf/shelf.dart' as shelf;

const String kAdminProgressOnlyPath = '/api/admin/progress-only';

/// 库服务不支持 progress-only 记录时删除端点的错误短码。
const String kAdminProgressOnlyUnsupported = 'progress_only_unsupported';

class AdminProgressOnly {
  /// [libraryService] 取互联 host 的库服务（生产是 `HeadlessHost.libraryService`）；每次请求现取，
  /// 用 `is` 协商能力，同互联端点对 [ProgressOnlyHost] 的协商方式。
  AdminProgressOnly(this._libraryService);

  final FushiLibraryHostService Function() _libraryService;

  Future<shelf.Response?> route(
    String method,
    String path,
    shelf.Request request,
  ) async {
    if (path == kAdminProgressOnlyPath) {
      return method == 'GET' ? _list() : null;
    }
    if (!path.startsWith('$kAdminProgressOnlyPath/') || method != 'DELETE') {
      return null;
    }
    // `<kind>/<key>`：key 可能含 `/`（如 `video/ep01`），只按第一个 `/` 切；各段各自解码。
    final String rest = path.substring(kAdminProgressOnlyPath.length + 1);
    final int slash = rest.indexOf('/');
    if (slash <= 0 || slash == rest.length - 1) {
      return _jsonResponse(<String, Object?>{'error': 'not found'}, 404);
    }
    final String kindWire = Uri.decodeComponent(rest.substring(0, slash));
    final String key = Uri.decodeComponent(rest.substring(slash + 1));
    final ProgressOnlyRecordKind? kind = ProgressOnlyRecordKind.fromWire(
      kindWire,
    );
    if (kind == null) {
      throw FormatException(
        'kind must be one of '
        '${ProgressOnlyRecordKind.values.map((ProgressOnlyRecordKind k) => k.wireValue).join(' / ')}',
      );
    }
    final FushiLibraryHostService svc = _libraryService();
    if (svc is! ProgressOnlyHost) {
      return _jsonResponse(<String, Object?>{
        'error': kAdminProgressOnlyUnsupported,
      }, 409);
    }
    final bool deleted = await (svc as ProgressOnlyHost)
        .deleteProgressOnlyRecord(kind, key);
    if (!deleted) {
      return _jsonResponse(<String, Object?>{'error': 'not found'}, 404);
    }
    return _jsonResponse(const <String, Object?>{'ok': true});
  }

  Future<shelf.Response> _list() async {
    final FushiLibraryHostService svc = _libraryService();
    if (svc is! ProgressOnlyHost) {
      return _jsonResponse(const <String, Object?>{
        'supported': false,
        'count': 0,
        'limit': 0,
        'records': <Object?>[],
      });
    }
    final ProgressOnlyHost host = svc as ProgressOnlyHost;
    final List<ProgressOnlyRecordInfo> records = await host
        .listProgressOnlyRecords();
    return _jsonResponse(<String, Object?>{
      'supported': true,
      'count': records.length,
      'limit': host.progressOnlyRecordLimit,
      'records': <Map<String, Object?>>[
        for (final ProgressOnlyRecordInfo r in records) r.toJson(),
      ],
    });
  }
}

shelf.Response _jsonResponse(Map<String, Object?> body, [int status = 200]) =>
    shelf.Response(
      status,
      body: jsonEncode(body),
      headers: const <String, String>{
        'Content-Type': 'application/json; charset=utf-8',
      },
    );
