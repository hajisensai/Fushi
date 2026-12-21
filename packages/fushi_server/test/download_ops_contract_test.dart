import 'dart:convert';
import 'dart:io';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/download/video_download_backend_identity.dart'
    show VideoDownloadBackendUnavailable;
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart'
    show
        VideoDownloadAlreadyQueued,
        VideoDownloadPipelineActionRequired,
        downloadJobWrites;
import 'package:fushi_engine/sync/downloads/download_failures.dart';
import 'package:fushi_engine/sync/downloads/download_ops.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_server/src/admin/admin_wire.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';

import '../../fushi_engine/test/support/host_test_assembly.dart';
import 'support/fake_download_host.dart';

/// 下载任务能力三个宿主（app 控制通道、服务端 admin、互联 host）挂的是同一份实现
/// （engine `download_ops.dart`，架构重构 C3）。同一个假 host、同一组用例从三个宿主各自
/// 真实的 HTTP 入口打进去（互联走 [FushiSyncServer] 的整条请求管线：端点表、凭据门、
/// 子树匹配；admin 走 admin 路由表；app 走控制通道的 HTTP 监听，门面是 app 本机管线
/// 任务用的同一个 [HostDownloadOpFacade]）：状态码与回包字段必须一致——以前三份手写
/// 外壳分叉过（服务端删一个不存在的任务静默回 ok、互联拒 `..` 而 admin 不拒、新建的撤销
/// 一边只取消一边连数据删、回包各一个形状）。
/// [ignored]：回包头 `kCtlIgnoredParamsHeader`（被忽略的未声明参数），没有为 null。
typedef _Reply = ({int status, Object? body, String? ignored});

class _Surface {
  _Surface(this.name, this.root, this.target, this.send);

  final String name;

  /// 这一面的路由根。
  final String root;

  /// 新建任务时磁链放在哪个字段（app 收 `target`：磁链 / 种子路径 / 直链）。
  final String target;

  final Future<_Reply> Function(
    String method,
    String path, {
    Map<String, Object?>? body,
    Map<String, String>? query,
  })
  send;
}

Object? _decode(String text) {
  if (text.isEmpty) return null;
  try {
    return jsonDecode(text);
  } on FormatException {
    return text;
  }
}

Future<_Reply> _shelf(
  Future<shelf.Response> Function(shelf.Request) handler,
  String method,
  String path,
  Map<String, Object?>? body,
  Map<String, String>? query, {
  String? authorization,
}) async {
  final shelf.Response r = await handler(
    shelf.Request(
      method,
      Uri.parse('http://127.0.0.1$path').replace(queryParameters: query),
      body: body == null ? null : jsonEncode(body),
      headers: <String, String>{
        'content-type': 'application/json',
        'authorization': ?authorization,
      },
    ),
  );
  return (
    status: r.statusCode,
    body: _decode(await r.readAsString()),
    ignored: r.headers[kCtlIgnoredParamsHeader],
  );
}

class _AppHandler implements CtlDesktopHandler {
  _AppHandler(this.routes);

  @override
  final List<CtlRoute> routes;

  @override
  CtlAppStatus status() =>
      const CtlAppStatus(pid: 1, platform: 'test', initialised: true);

  @override
  Future<CtlOpenResult> open(String target) => throw UnimplementedError();

  @override
  Future<void> lookup(String word) => throw UnimplementedError();

  @override
  Future<void> quit() => throw UnimplementedError();
}

/// app 本机管线任务的门面：与 `ctl_download_job_routes.dart` 的本机门面同一条路径——
/// app 面的新建收 `target`（磁链 / 种子路径 / 直链），磁链交给同一个
/// [HostDownloadOpFacade]。直链队列与种子文件读取是 app 自己的事，不在这份契约里。
class _AppLocalFacade extends HostDownloadOpFacade {
  _AppLocalFacade(super.host) : super(device: 'local');

  @override
  Future<Map<String, Object?>> add(Map<String, Object?> values) => super.add(
    <String, Object?>{...values, 'magnet': values['target']}..remove('target'),
  );
}

const String _magnet =
    'magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&dn=Frieren';

void main() {
  late FakeDownloadHost host;
  late List<_Surface> surfaces;
  late Directory tmp;
  late CtlServer app;
  late HttpClient http;

  setUp(() async {
    host = FakeDownloadHost();
    tmp = await Directory.systemTemp.createTemp('fushi-dl-contract-');
    http = HttpClient();

    const String token = 'contract-token';
    final FushiSyncServer interconnect = partialSyncServer(
      syncDataDir: tmp.path,
      port: 0,
      token: token,
      downloads: host,
    );
    final String credential =
        'Basic ${base64Encode(utf8.encode('peer:$token'))}';

    final AdminRouteTable admin =
        AdminRouteTable(
          onError:
              (Object error, StackTrace stack, String method, String path) =>
                  Error.throwWithStackTrace(error, stack),
        )..engineOps(
          buildDownloadOps(
            DownloadOpMount.server,
            DownloadOpHost.single(() => host),
            views: false,
          ),
        );

    app = CtlServer(
      handler: _AppHandler(<CtlRoute>[
        for (final FushiOp op in buildDownloadOps(
          DownloadOpMount.app,
          DownloadOpHost(
            facade:
                (
                  String? device, {
                  required bool forAdd,
                  required bool undoable,
                }) async => _AppLocalFacade(host),
          ),
        ))
          op.route,
      ]),
      stateDir: tmp.path,
    );
    final CtlEndpoint endpoint = await app.start();

    surfaces = <_Surface>[
      _Surface(
        'interconnect',
        DownloadOps.interconnectRoot,
        'magnet',
        (
          String method,
          String path, {
          Map<String, Object?>? body,
          Map<String, String>? query,
        }) => _shelf(
          interconnect.handleInProcess,
          method,
          path,
          body,
          query,
          authorization: credential,
        ),
      ),
      _Surface(
        'admin',
        DownloadOps.adminRoot,
        'magnet',
        (
          String method,
          String path, {
          Map<String, Object?>? body,
          Map<String, String>? query,
        }) => _shelf(admin.handle, method, path, body, query),
      ),
      _Surface('app', DownloadOps.adminRoot, 'target', (
        String method,
        String path, {
        Map<String, Object?>? body,
        Map<String, String>? query,
      }) async {
        final HttpClientRequest req = await http.openUrl(
          method,
          Uri.parse(
            'http://127.0.0.1:${endpoint.port}$path',
          ).replace(queryParameters: query),
        );
        req.headers.set('authorization', 'Bearer ${endpoint.token}');
        if (body != null) {
          req.headers.contentType = ContentType.json;
          req.write(jsonEncode(body));
        }
        final HttpClientResponse res = await req.close();
        return (
          status: res.statusCode,
          body: _decode(await utf8.decodeStream(res)),
          ignored: res.headers.value(kCtlIgnoredParamsHeader),
        );
      }),
    ];
  });

  tearDown(() async {
    http.close(force: true);
    await app.stop();
    await tmp.delete(recursive: true);
  });

  /// 在每个宿主上各跑一遍 [body]（每个宿主前清空假 host）。
  Future<void> onEach(Future<void> Function(_Surface s) body) async {
    for (final _Surface s in surfaces) {
      host.reset();
      await body(s);
    }
  }

  Map<String, Object?> obj(_Reply r) =>
      (r.body! as Map).cast<String, Object?>();

  test('互联条件撤销在 host 判状态，保留已完成任务和重新开始的任务', () async {
    final _Surface peer = surfaces.first;
    const Map<String, String> condition = <String, String>{'ifCurrent': 'true'};
    host.put('j1', lifecycle: VideoDownloadJobLifecycle.completed);
    final _Reply remove = await peer.send(
      'DELETE',
      '${peer.root}/j1',
      query: const <String, String>{...condition, 'deleteFiles': 'true'},
    );
    expect(obj(remove)['restoreStatus'], 'superseded');
    expect(host.jobs, contains('j1'));
    host.put('j2');
    final _Reply retry = await peer.send(
      'POST',
      '${peer.root}/j2/retry',
      query: condition,
    );
    expect(obj(retry)['restoreStatus'], 'superseded');
    expect(host.calls, isEmpty);
    host.setLifecycle('j2', VideoDownloadJobLifecycle.cancelled);
    final _Reply restored = await peer.send(
      'POST',
      '${peer.root}/j2/retry',
      query: condition,
    );
    expect(obj(restored)['restoreStatus'], 'done');
    expect(host.calls, <String>['resume j2']);
  });

  test('互联条件撤销带 ifCreatedAt：同 id 不是那一次创建的任务就判 superseded、不动它', () async {
    final _Surface peer = surfaces.first;
    host.put('j3', lifecycle: VideoDownloadJobLifecycle.cancelled);
    // 假宿主的任务行 createdAt 是 1：凭据里记的是另一次创建（id 被复用）。
    final _Reply reused = await peer.send(
      'POST',
      '${peer.root}/j3/retry',
      query: const <String, String>{'ifCurrent': 'true', 'ifCreatedAt': '7'},
    );
    expect(obj(reused)['restoreStatus'], 'superseded');
    expect(host.calls, isEmpty);
    final _Reply same = await peer.send(
      'POST',
      '${peer.root}/j3/retry',
      query: const <String, String>{'ifCurrent': 'true', 'ifCreatedAt': '1'},
    );
    expect(obj(same)['restoreStatus'], 'done');
    expect(host.calls, <String>['resume j3']);
  });

  test('列表：三个面同一个形状（能力位 + 任务表，任务行字段同名）', () async {
    await onEach((_Surface s) async {
      host.put('j1', title: 'Frieren');
      final _Reply r = await s.send('GET', s.root);
      expect(r.status, 200, reason: s.name);
      final Map<String, Object?> body = obj(r);
      expect(body['supported'], isTrue, reason: s.name);
      expect(body['backend'], 'embedded', reason: s.name);
      final Map<Object?, Object?> job = (body['jobs']! as List).single as Map;
      expect(job['jobId'], 'j1', reason: s.name);
      expect(job['title'], 'Frieren', reason: s.name);
      expect(job['lifecycle'], 'active', reason: s.name);
    });
  });

  test(
    '新建：标题缺省取磁链的 dn；回包 = 任务行 + jobId / title / subtitlePolicy / priority',
    () async {
      await onEach((_Surface s) async {
        final _Reply r = await s.send(
          'POST',
          s.root,
          body: <String, Object?>{s.target: _magnet},
        );
        expect(r.status, 200, reason: '${s.name} ${r.body}');
        final Map<String, Object?> body = obj(r);
        expect(body['jobId'], 'j1', reason: s.name);
        expect(body['title'], 'Frieren', reason: s.name);
        expect(body['lifecycle'], 'active', reason: s.name);
        expect(body['subtitlePolicy'], 'none', reason: s.name);
        expect(body['priority'], 0, reason: s.name);
        expect(host.added.single.magnetUri, _magnet, reason: s.name);
      });
    },
  );

  test('新建：参数错误 400 且不进 host', () async {
    await onEach((_Surface s) async {
      for (final Map<String, Object?> bad in <Map<String, Object?>>[
        <String, Object?>{s.target: _magnet, 'year': 19},
        <String, Object?>{s.target: _magnet, 'subtitlePolicy': 'always'},
        <String, Object?>{s.target: _magnet, 'metadataProvider': 'tmdb'},
      ]) {
        final _Reply r = await s.send('POST', s.root, body: bad);
        expect(r.status, 400, reason: '${s.name} $bad ${r.body}');
      }
      expect(host.added, isEmpty, reason: s.name);
    });
  });

  test('作品资料源大小写不敏感（互联老对端发 TMDB），三个面一致', () async {
    await onEach((_Surface s) async {
      final _Reply r = await s.send(
        'POST',
        s.root,
        body: <String, Object?>{
          s.target: _magnet,
          'metadataProvider': 'TMDB',
          'externalId': '0042',
        },
      );
      expect(r.status, 200, reason: '${s.name} ${r.body}');
      expect(host.added.single.metadataProvider, 'tmdb', reason: s.name);
      expect(host.added.single.externalId, '42', reason: s.name);
    });
  });

  test('HTTP 多带的未声明字段：三个面都告警不拒绝（仍 200，回包头列出被忽略的键）', () async {
    await onEach((_Surface s) async {
      final _Reply r = await s.send(
        'POST',
        s.root,
        body: <String, Object?>{s.target: _magnet, 'fieldFromTheFuture': 1},
      );
      expect(r.status, 200, reason: '${s.name} ${r.body}');
      expect(r.ignored, 'fieldFromTheFuture', reason: s.name);
      expect(host.added, hasLength(1), reason: s.name);
      // 声明过的参数不进告警。
      final _Reply clean = await s.send(
        'POST',
        s.root,
        body: <String, Object?>{s.target: _magnet},
      );
      expect(clean.ignored, isNull, reason: s.name);
    });
  });

  test('旧字段名照收：app 新建的 magnet（= target）；新旧名同给 400', () async {
    final _Surface appSurface = surfaces.singleWhere(
      (_Surface s) => s.name == 'app',
    );
    _Reply r = await appSurface.send(
      'POST',
      appSurface.root,
      body: <String, Object?>{'magnet': _magnet},
    );
    expect(r.status, 200, reason: '${r.body}');
    expect(r.ignored, isNull);
    expect(host.added.single.magnetUri, _magnet);
    r = await appSurface.send(
      'POST',
      appSurface.root,
      body: <String, Object?>{'magnet': _magnet, 'target': _magnet},
    );
    expect(r.status, 400, reason: '${r.body}');
    expect(
      obj(r)['message'],
      'give either target or magnet (legacy alias), not both',
    );
    expect(host.added, hasLength(1));
  });

  test('长任务读数按执行设备取门面：互联 host 代办的任务 id 带设备名，不拿远端 jobId 问本机', () async {
    final List<String?> asked = <String?>[];
    final FushiOp add = buildDownloadOps(
      DownloadOpMount.app,
      DownloadOpHost(
        facade:
            (
              String? device, {
              required bool forAdd,
              required bool undoable,
            }) async {
              asked.add(device);
              return _AppLocalFacade(host);
            },
      ),
    ).singleWhere((FushiOp op) => op.id == AppDownloadOps.add.id);
    expect(
      add.taskIdFrom(<String, Object?>{
        'jobId': 'j1',
        'device': 'living-room-pc',
        'remote': true,
      }),
      'living-room-pc/j1',
    );
    expect(
      add.taskIdFrom(<String, Object?>{'jobId': 'j1', 'device': 'local'}),
      'j1',
      reason: '本机任务的 id 与会话存档里已有的一致',
    );
    final OpInvocation inv = await OpInvoker(
      OpCatalog(<FushiOp>[add]),
    ).invoke(add.id, <String, Object?>{'target': _magnet});
    final String jobId = add.taskIdFrom(inv.result)!;
    asked.clear();
    await add.taskStatus!('living-room-pc/$jobId');
    await add.taskStatus!(jobId);
    expect(asked, <String?>['living-room-pc', null]);
  });

  test('暂停 / 重试：成功 {ok}；任务不存在 404 且不碰 host', () async {
    await onEach((_Surface s) async {
      host.put('j1');
      _Reply r = await s.send('POST', '${s.root}/j1/cancel');
      expect((r.status, obj(r)['ok']), (200, true), reason: s.name);
      expect(host.jobs['j1']!.lifecycle, 'cancelled', reason: s.name);
      r = await s.send('POST', '${s.root}/j1/retry');
      expect((r.status, obj(r)['ok']), (200, true), reason: s.name);
      expect(host.jobs['j1']!.lifecycle, 'active', reason: s.name);
      for (final String action in <String>['cancel', 'retry']) {
        r = await s.send('POST', '${s.root}/ghost/$action');
        expect(r.status, 404, reason: '${s.name} $action');
      }
      expect(host.calls, <String>['cancel j1', 'retry j1'], reason: s.name);
    });
  });

  test('字幕：已知任务 {subtitles: []}；未知任务 404', () async {
    await onEach((_Surface s) async {
      host.put('j1');
      final _Reply r = await s.send('GET', '${s.root}/j1/subtitles');
      expect(r.status, 200, reason: s.name);
      expect(obj(r)['subtitles'], isEmpty, reason: s.name);
      expect(
        (await s.send('GET', '${s.root}/ghost/subtitles')).status,
        404,
        reason: s.name,
      );
    });
  });

  test(
    '删除：deleteFiles 按字面、缺省按 host；回 {ok, jobId, deletedFiles}；未知任务 404',
    () async {
      await onEach((_Surface s) async {
        // app 控制通道上每个调用方都要表态（CLI `--yes`）；admin / 互联的人手调用不要。
        final Map<String, String> confirm = s.name == 'app'
            ? <String, String>{'confirm': 'true'}
            : <String, String>{};
        host
          ..put('j1')
          ..put('j2');
        _Reply r = await s.send(
          'DELETE',
          '${s.root}/j1',
          query: <String, String>{...confirm, 'deleteFiles': 'false'},
        );
        expect(r.status, 200, reason: '${s.name} ${r.body}');
        expect(obj(r)['ok'], isTrue, reason: s.name);
        expect(obj(r)['jobId'], 'j1', reason: s.name);
        expect(obj(r)['deletedFiles'], isFalse, reason: s.name);
        expect(obj(r)['undeletedFiles'], isEmpty, reason: s.name);
        r = await s.send('DELETE', '${s.root}/j2', query: confirm);
        expect(obj(r)['deletedFiles'], isTrue, reason: s.name);
        expect(obj(r)['undeletedFiles'], isEmpty, reason: s.name);
        r = await s.send('DELETE', '${s.root}/ghost', query: confirm);
        expect(r.status, 404, reason: s.name);
        expect(host.calls, <String>[
          'delete j1 files=false',
          'delete j2 files=true',
        ], reason: s.name);
      });
    },
  );

  test(
    '删除时种子没能从下载后端摘掉（任务已删）：三个面同一个 200 回包——'
    'retainedTorrent 是留在后端的种子 + 说明；文件照删（deletedFiles: true）（BUG-6242）',
    () async {
      final String hash = 'b' * 40;
      final List<Map<String, Object?>> bodies = <Map<String, Object?>>[];
      await onEach((_Surface s) async {
        final Map<String, String> confirm = s.name == 'app'
            ? <String, String>{'confirm': 'true'}
            : <String, String>{};
        host
          ..put('j1')
          ..retainedTorrents['j1'] = hash;
        final _Reply r = await s.send(
          'DELETE',
          '${s.root}/j1',
          query: <String, String>{...confirm, 'deleteFiles': 'true'},
        );
        expect(r.status, 200, reason: '${s.name} ${r.body}');
        final Map<String, Object?> body = obj(r);
        expect(body['ok'], isTrue, reason: s.name);
        expect(body['deletedFiles'], isTrue, reason: s.name);
        expect(body['undeletedFiles'], isEmpty, reason: s.name);
        expect(body['retainedTorrent'], hash, reason: s.name);
        expect(body['message'], contains(hash), reason: s.name);
        expect(host.jobs, isNot(contains('j1')), reason: s.name);
        bodies.add(<String, Object?>{
          for (final String k in <String>[
            'ok',
            'jobId',
            'deletedFiles',
            'undeletedFiles',
            'retainedTorrent',
            'message',
          ])
            k: body[k],
        });
      });
      for (final Map<String, Object?> b in bodies.skip(1)) {
        expect(b, bodies.first);
      }
    },
  );

  test(
    '删除时文件被占用（任务已删、部分文件没删掉）：三个面同一个 200 回包——'
    'deletedFiles: false + undeletedFiles 列出没删掉的文件 + 说明；不回 500（BUG-5864）',
    () async {
      const List<String> locked = <String>[
        '/downloads/Frieren/E01.mkv',
        '/downloads/Frieren/E02.mkv',
      ];
      final List<Map<String, Object?>> bodies = <Map<String, Object?>>[];
      await onEach((_Surface s) async {
        final Map<String, String> confirm = s.name == 'app'
            ? <String, String>{'confirm': 'true'}
            : <String, String>{};
        host
          ..put('j1')
          ..lockedFiles['j1'] = locked;
        final _Reply r = await s.send(
          'DELETE',
          '${s.root}/j1',
          query: <String, String>{...confirm, 'deleteFiles': 'true'},
        );
        expect(r.status, 200, reason: '${s.name} ${r.body}');
        final Map<String, Object?> body = obj(r);
        expect(body['ok'], isTrue, reason: s.name);
        expect(body['jobId'], 'j1', reason: s.name);
        expect(body['deletedFiles'], isFalse, reason: s.name);
        expect(body['undeletedFiles'], locked, reason: s.name);
        expect(body['message'], contains('E01.mkv'), reason: s.name);
        expect(host.jobs, isNot(contains('j1')), reason: s.name);
        bodies.add(<String, Object?>{
          for (final String k in <String>[
            'ok',
            'jobId',
            'deletedFiles',
            'undeletedFiles',
            'message',
          ])
            k: body[k],
        });
      });
      // 三个面的删除回包逐字段一致（同一份门面结果，不各自拼）。
      for (final Map<String, Object?> b in bodies.skip(1)) {
        expect(b, bodies.first);
      }
    },
  );

  test('删除的表态：app 控制通道不带 confirm → 422，host 不动', () async {
    final _Surface s = surfaces.firstWhere((_Surface s) => s.name == 'app');
    host.put('j1');
    final _Reply r = await s.send('DELETE', '${s.root}/j1');
    expect(r.status, 422);
    expect(host.jobs, contains('j1'));
  });

  test('新建碰到下载域异常：三个面同一个状态码，取自唯一一张映射表（BUG-5854）', () async {
    for (final Exception error in <Exception>[
      const VideoDownloadBackendUnavailable('Set the qBittorrent address.'),
      const VideoDownloadPipelineActionRequired('no managed video source'),
      const VideoDownloadAlreadyQueued('already queued'),
    ]) {
      final CtlFailure expected = downloadCtlFailure(error)!;
      await onEach((_Surface s) async {
        host.addError = error;
        final _Reply r = await s.send(
          'POST',
          s.root,
          body: <String, Object?>{s.target: _magnet},
        );
        expect(r.status, expected.status, reason: '${s.name} $error ${r.body}');
        expect(host.jobs, isEmpty, reason: s.name);
        if (s.name == 'interconnect') {
          expect(obj(r)['code'], expected.code, reason: '$error');
        }
      });
    }
  });

  test('路径里的任务 id 带 .. → 400，不碰 host', () async {
    await onEach((_Surface s) async {
      final _Reply r = await s.send('POST', '${s.root}/a..b/cancel');
      expect(r.status, 400, reason: '${s.name} ${r.body}');
      expect(host.calls, isEmpty, reason: s.name);
    });
  });

  group('要撤销凭据的调用落到做不到条件撤销的执行设备（拍板 pr5159c）', () {
    late List<({String? device, bool forAdd, bool undoable})> asked;
    late OpInvoker app;

    setUp(() {
      asked = <({String? device, bool forAdd, bool undoable})>[];
      app = OpInvoker(
        OpCatalog(
          buildDownloadOps(
            DownloadOpMount.app,
            DownloadOpHost(
              facade:
                  (
                    String? device, {
                    required bool forAdd,
                    required bool undoable,
                  }) async {
                    asked.add((
                      device: device,
                      forAdd: forAdd,
                      undoable: undoable,
                    ));
                    // 与 app 的互联门面同一条契约：旧 host 在任何写入之前拒绝。
                    if (undoable && device == 'old-nas') {
                      throw const DownloadUndoUnsupportedByHost('old-nas');
                    }
                    return _AppLocalFacade(host);
                  },
            ),
          ),
        ),
      );
    });

    test('新建 / 暂停 / 重试带撤销 → 422 undo_unsupported，host 没被碰；说明里有出路', () async {
      host.put('j1');
      for (final (String id, Map<String, Object?> args)
          in <(String, Map<String, Object?>)>[
            (
              AppDownloadOps.add.id,
              <String, Object?>{'target': _magnet, 'device': 'old-nas'},
            ),
            (
              AppDownloadOps.cancel.id,
              <String, Object?>{'id': 'j1', 'device': 'old-nas'},
            ),
            (
              AppDownloadOps.retry.id,
              <String, Object?>{'id': 'j1', 'device': 'old-nas'},
            ),
          ]) {
        await expectLater(
          app.invoke(id, args, caller: OpCaller.model, captureUndo: true),
          throwsA(
            isA<CtlFailure>()
                .having((CtlFailure f) => f.status, 'status', 422)
                .having(
                  (CtlFailure f) => f.code,
                  'code',
                  kDownloadUndoUnsupportedCode,
                )
                .having(
                  (CtlFailure f) => f.message,
                  'message',
                  allOf(contains('old-nas'), contains('device=local')),
                ),
          ),
          reason: id,
        );
        expect(asked.last.undoable, isTrue, reason: id);
      }
      expect(host.calls, isEmpty);
      expect(host.jobs['j1']!.lifecycle, 'active');
    });

    test('同一调用不要撤销凭据（下载页、CLI 直连）→ 照常执行；要求是显式参数', () async {
      await app.invoke(AppDownloadOps.add.id, <String, Object?>{
        'target': _magnet,
        'device': 'old-nas',
      });
      expect(asked.single, (device: 'old-nas', forAdd: true, undoable: false));
      expect(host.calls, <String>['add j1']);
      await app.invoke(AppDownloadOps.cancel.id, <String, Object?>{
        'id': 'j1',
        'device': 'old-nas',
      });
      expect(asked.last, (device: 'old-nas', forAdd: false, undoable: false));
    });

    test('做得到条件撤销的设备：带撤销照常执行并给出凭据', () async {
      final OpInvocation added = await app.invoke(
        AppDownloadOps.add.id,
        <String, Object?>{'target': _magnet},
        caller: OpCaller.model,
        captureUndo: true,
      );
      expect(asked.single, (device: null, forAdd: true, undoable: true));
      expect(added.undo, isNotNull);
      expect(host.calls, <String>['add j1']);
    });

    test('读操作与撤销执行从不要求条件撤销（undoable 恒 false）', () async {
      final OpInvocation added = await app.invoke(
        AppDownloadOps.add.id,
        <String, Object?>{'target': _magnet},
        caller: OpCaller.model,
        captureUndo: true,
      );
      asked.clear();
      await app.invoke(AppDownloadOps.list.id, const <String, Object?>{});
      expect(
        (await added.op.undo!.revert(added.undo!.storagePayload)).status,
        OpUndoStatus.done,
      );
      expect(asked.map((r) => r.undoable), everyElement(isFalse));
      expect(asked, hasLength(2));
    });
  });

  group('撤销（同一份 engine 撤销，app 与服务端操作目录都用它）', () {
    late OpCatalog server;
    late OpCatalog appCatalog;
    late OpInvoker invoker;

    setUp(() {
      server = OpCatalog(
        buildDownloadOps(
          DownloadOpMount.server,
          DownloadOpHost.single(() => host),
        ),
      );
      appCatalog = OpCatalog(
        buildDownloadOps(
          DownloadOpMount.app,
          DownloadOpHost(
            facade:
                (
                  String? device, {
                  required bool forAdd,
                  required bool undoable,
                }) async => _AppLocalFacade(host),
          ),
        ),
      );
      invoker = OpInvoker(server);
    });

    Future<OpUndoRecord> run(String id, Map<String, Object?> args) async {
      final OpInvocation inv = await invoker.invoke(
        id,
        args,
        caller: OpCaller.model,
        captureUndo: true,
      );
      final Map<String, Object?> payload = inv.undo!.payload;
      expect(jsonDecode(jsonEncode(payload)), payload);
      return inv.undo!;
    }

    Future<OpUndoStatus> revert(
      OpCatalog catalog,
      String id,
      Map<String, Object?> payload,
    ) async => (await catalog[id]!.undo!.revert(
      (jsonDecode(jsonEncode(payload)) as Map).cast<String, Object?>(),
    )).status;

    test('新建 → 撤销连数据移除；已下完 → superseded（文件保留）', () async {
      OpUndoRecord r = await run('server.download.add', <String, Object?>{
        'magnet': _magnet,
      });
      expect(
        await revert(server, 'server.download.add', r.storagePayload),
        OpUndoStatus.done,
      );
      expect(host.jobs, isEmpty);
      expect(host.calls, <String>[
        'add j1',
        'cancel j1',
        'delete j1 files=true',
      ]);

      r = await run('server.download.add', <String, Object?>{
        'magnet': _magnet,
      });
      host.setLifecycle('j2', VideoDownloadJobLifecycle.completed);
      expect(
        await revert(server, 'server.download.add', r.storagePayload),
        OpUndoStatus.superseded,
      );
      expect(host.jobs, contains('j2'));
    });

    test('新建 → 撤销时文件被占用：任务已移除，撤销报部分完成（BUG-5864）', () async {
      final OpUndoRecord r = await run('server.download.add', <String, Object?>{
        'magnet': _magnet,
      });
      host.lockedFiles['j1'] = <String>['/downloads/Frieren/E01.mkv.part'];
      expect(
        await revert(server, 'server.download.add', r.storagePayload),
        OpUndoStatus.partial,
      );
      expect(host.jobs, isEmpty);
    });

    test('新建 → 撤销时种子没能从下载后端摘掉：任务已移除，撤销报部分完成（BUG-6242）', () async {
      final OpUndoRecord r = await run('server.download.add', <String, Object?>{
        'magnet': _magnet,
      });
      host.retainedTorrents['j1'] = 'a' * 40;
      expect(
        await revert(server, 'server.download.add', r.payload),
        OpUndoStatus.partial,
      );
      expect(host.jobs, isEmpty);
    });

    test('暂停 → 撤销恢复；已被别处恢复 → superseded', () async {
      host.put('j1');
      OpUndoRecord r = await run('server.download.cancel', <String, Object?>{
        'id': 'j1',
      });
      expect(
        await revert(server, 'server.download.cancel', r.storagePayload),
        OpUndoStatus.done,
      );
      expect(host.jobs['j1']!.lifecycle, 'active');
      r = await run('server.download.cancel', <String, Object?>{'id': 'j1'});
      await host.resumeJob('j1');
      expect(
        await revert(server, 'server.download.cancel', r.storagePayload),
        OpUndoStatus.superseded,
      );
    });

    test('同任务优先级写入已排队时，撤销在锁内重新读取，不覆盖新值', () async {
      host.put('j1');
      final OpUndoRecord record = await run(
        'server.download.priority',
        <String, Object?>{'id': 'j1', 'priority': 1},
      );
      late Future<OpUndoStatus> outcome;
      final Future<void> changing = downloadJobWrites.run('j1', () async {
        outcome = revert(
          server,
          'server.download.priority',
          record.storagePayload,
        );
        await host.setJobPriority('j1', -1);
      });
      await changing;
      expect(await outcome, OpUndoStatus.superseded);
      expect(host.jobs['j1']!.priority, -1);
    });

    test('优先级 → 撤销写回旧值；之后又被改过 → superseded', () async {
      host.put('j1', priority: 0);
      OpUndoRecord r = await run('server.download.priority', <String, Object?>{
        'id': 'j1',
        'priority': 1,
      });
      expect(host.jobs['j1']!.priority, 1);
      expect(
        await revert(server, 'server.download.priority', r.storagePayload),
        OpUndoStatus.done,
      );
      expect(host.jobs['j1']!.priority, 0);
      r = await run('server.download.priority', <String, Object?>{
        'id': 'j1',
        'priority': 1,
      });
      await host.setJobPriority('j1', -1);
      expect(
        await revert(server, 'server.download.priority', r.storagePayload),
        OpUndoStatus.superseded,
      );
    });

    // 操作记录是冻结的持久化数据：迁移前各宿主写进去的载荷形状照样能撤销。
    test('旧格式载荷：服务端 {jobId} / {jobId, lifecycle}', () async {
      host.put('j1');
      expect(
        await revert(server, 'server.download.add', <String, Object?>{
          'jobId': 'j1',
        }),
        OpUndoStatus.done,
      );
      host.put('j2', lifecycle: VideoDownloadJobLifecycle.cancelled);
      expect(
        await revert(server, 'server.download.cancel', <String, Object?>{
          'jobId': 'j2',
        }),
        OpUndoStatus.done,
      );
      expect(host.jobs['j2']!.lifecycle, 'active');
      expect(
        await revert(server, 'server.download.retry', <String, Object?>{
          'jobId': 'j2',
          'lifecycle': 'failed',
        }),
        OpUndoStatus.done,
      );
      expect(host.jobs['j2']!.lifecycle, 'cancelled');
    });

    test(
      '旧格式载荷：app {jobId, device} / {id, device} / snapshotUndo {params: {id}, old, new}',
      () async {
        host.put('j1');
        expect(
          await revert(appCatalog, 'downloads.job.add', <String, Object?>{
            'jobId': 'j1',
            'device': null,
          }),
          OpUndoStatus.done,
        );
        expect(host.jobs, isNot(contains('j1')));
        host.put('j2', lifecycle: VideoDownloadJobLifecycle.cancelled);
        expect(
          await revert(appCatalog, 'downloads.job.cancel', <String, Object?>{
            'id': 'j2',
            'device': null,
          }),
          OpUndoStatus.done,
        );
        expect(host.jobs['j2']!.lifecycle, 'active');
        host.put('j3', priority: 1);
        expect(
          await revert(appCatalog, 'downloads.job.priority', <String, Object?>{
            'params': <String, Object?>{'id': 'j3'},
            'old': -1,
            'new': 1,
          }),
          OpUndoStatus.done,
        );
        expect(host.jobs['j3']!.priority, -1);
      },
    );

    test('任务记录已不在 → superseded；载荷里没有任务 id → failed', () async {
      expect(
        await revert(server, 'server.download.cancel', <String, Object?>{
          'jobId': 'gone',
        }),
        OpUndoStatus.superseded,
      );
      expect(
        await revert(server, 'server.download.cancel', <String, Object?>{}),
        OpUndoStatus.failed,
      );
    });

    test('删除是不可逆操作：模型没表态就拒绝，host 不动', () async {
      host.put('j1');
      await expectLater(
        invoker.invoke('server.download.delete', <String, Object?>{
          'id': 'j1',
        }, caller: OpCaller.model),
        throwsA(isA<CtlFailure>()),
      );
      expect(host.jobs, contains('j1'));
    });
  });

  test('三个面共有的操作：方法、路径后缀、风险一致，参数对象取自同一份 DownloadOps', () {
    String suffix(OpSpec spec) => spec.pattern.startsWith(DownloadOps.adminRoot)
        ? spec.pattern.substring(DownloadOps.adminRoot.length)
        : spec.pattern.substring(DownloadOps.interconnectRoot.length);
    for (final DownloadOpMount mount in <DownloadOpMount>[
      DownloadOpMount.server,
      DownloadOpMount.interconnect,
    ]) {
      for (final DownloadOpKind kind in mount.kinds) {
        final OpSpec? a = DownloadOpMount.app[kind];
        if (a == null) continue;
        final OpSpec other = mount[kind]!;
        expect(other.method, a.method, reason: '${mount.surface} $kind');
        expect(other.risk, a.risk, reason: '${mount.surface} $kind');
        expect(suffix(other), suffix(a), reason: '${mount.surface} $kind');
      }
    }
    // 互联面只挂代下载协议既有的那几条；服务端是 app 的超集（外加收窄视图）。
    expect(
      DownloadOpMount.interconnect.kinds.toSet().difference(
        DownloadOpMount.server.kinds.toSet(),
      ),
      isEmpty,
    );
    expect(
      DownloadOpMount.app.kinds.toSet().difference(
        DownloadOpMount.server.kinds.toSet(),
      ),
      <DownloadOpKind>{DownloadOpKind.targets},
    );
  });
}
