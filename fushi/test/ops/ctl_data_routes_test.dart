// tests-for-changes: fushi/lib/src/ops/*
import 'dart:io';

import 'package:fushi/src/ops/ctl_download_wire.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_engine/sync/host_identity.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart'
    show
        kRestorePointArchiveFileName,
        ReceivedDeviceBackup,
        ReceivedDeviceBackupGroup,
        RestorePoint,
        RestorePointDatabase,
        RestorePointFile,
        RestorePointKind;
import 'package:fushi_engine/media/discovery/discovery_download_queue.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart'
    show TorrentFileEntry, TorrentPhase, TorrentSnapshot;
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart'
    show VideoDownloadJobDetails, VideoDownloadLiveDataAbsence;
import 'package:fushi_engine/sync/downloads/host_download_host.dart'
    show
        HostDownloadAddRequest,
        downloadJobDetailsToWire,
        hostDownloadAddRequestOf,
        magnetDisplayName;
import 'package:fushi_engine/sync/sync_backend_type.dart';
import 'package:fushi/src/media/discovery/direct_link_download.dart';
import 'package:fushi/src/media/video/media_server/media_server_browser.dart';
import 'package:fushi/src/media/video/media_server/media_server_config.dart';
import 'package:fushi/src/ops/ctl_data_routes.dart';
import 'package:fushi/src/ops/ctl_download_job_routes.dart';
import 'package:fushi/src/ops/ctl_data_wire.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/sync/backup_service.dart';
import 'package:fushi/src/sync/interconnect_download_client.dart'
    show HostDownloadJob, HostDownloadTarget;
import 'package:fushi/src/sync/interconnect_peer_addresses.dart'
    show withoutInterconnectHost;
import 'package:fushi/src/sync/jellyfin_video_client.dart'
    show JellyfinServerConfig;
import 'package:fushi/src/sync/sync_activity.dart';
import 'package:fushi/src/sync/sync_auto_trigger.dart'
    show SyncAssetChannelScope, SyncChannel;
import 'package:fushi/src/sync/sync_backend.dart' show SyncBackend;
import 'package:fushi/src/sync/sync_module_gate.dart'
    show resetSyncModuleGateForTest, syncModuleGate;
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/sync_settings_schema.dart'
    show
        BackupImportMode,
        BackupImportPreset,
        backupImportCategoriesFor,
        backupImportPresetCategories,
        importSelectableCategories;
import 'package:path/path.dart' as p;

/// 只用来造 [SyncChannel]，任何成员被碰到就是测试假设错了。
class _NoBackend implements SyncBackend {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('unexpected ${invocation.memberName}');
}

/// 路由表构造期不读 ref（全部在处理器闭包里才读），给个占位即可。
class _UnusedRef implements WidgetRef {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('构造路由表时不应访问 ref');
}

void main() {
  final OpContext context = OpContext(
    ref: _UnusedRef(),
    focusMainWindow: () async {},
  );
  // data 域的手写路由 + 下载任务操作（声明在 fushi_cli 的 DownloadOps，实现是 engine
  // 的同一份，见 ctl_download_job_routes.dart）+ 还原点 / 自动备份 / 收到的设备备份
  // （RestorePointOps，路由由绑定派生）。
  final List<CtlRoute> routes = <CtlRoute>[
    ...buildDataCtlRoutes(context),
    for (final FushiOp op in buildDownloadJobOps(context)) op.route,
    for (final FushiOp op in buildRestorePointOps(context)) op.route,
  ];

  group('路由表', () {
    test('全部在 /api/admin/ 下，method + path 不重复', () {
      expect(routes, isNotEmpty);
      final Set<String> seen = <String>{};
      for (final CtlRoute r in routes) {
        expect(r.pattern, startsWith('/api/admin/'));
        expect(seen.add('${r.method} ${r.pattern}'), isTrue, reason: r.pattern);
      }
    });

    test('CLI 用到的每个 method + path 都有路由接住', () {
      final List<(String, String)> calls = <(String, String)>[
        ('GET', '/api/admin/backups'),
        ('GET', '/api/admin/backups/info'),
        ('POST', '/api/admin/backups'),
        ('POST', '/api/admin/backups/restore'),
        ('GET', '/api/admin/sync'),
        ('POST', '/api/admin/sync/run'),
        ('GET', '/api/admin/downloads'),
        ('GET', '/api/admin/downloads/j1'),
        ('POST', '/api/admin/downloads'),
        ('POST', '/api/admin/downloads/j1/cancel'),
        ('POST', '/api/admin/downloads/j1/retry'),
        ('DELETE', '/api/admin/downloads/j1'),
        ('GET', '/api/admin/downloads/direct%3A3'),
        ('POST', '/api/admin/downloads/direct%3A3/cancel'),
        ('GET', '/api/admin/media-servers'),
        ('GET', '/api/admin/media-servers/jellyfin%3Ahttp%3A%2F%2Fh/items'),
        ('GET', '/api/admin/media-servers/1/search'),
        ('GET', '/api/admin/peers'),
        ('GET', '/api/admin/peers/host'),
        ('POST', '/api/admin/peers/host/start'),
        ('POST', '/api/admin/peers/host/stop'),
        ('POST', '/api/admin/peers/pair'),
        ('GET', '/api/admin/storage/root'),
        ('GET', '/api/admin/storage/usage'),
        // 第二轮：完整参数 / 长任务进度 / 互联管理 / 数据目录迁移。
        ('GET', '/api/admin/backups/status'),
        ('POST', '/api/admin/downloads/j1/resume'),
        ('POST', '/api/admin/downloads/j1/priority'),
        ('GET', '/api/admin/downloads/j%2F1/details'),
        ('GET', '/api/admin/downloads/j1/subtitles'),
        ('GET', '/api/admin/download-targets'),
        ('POST', '/api/admin/peers/pair-link'),
        ('DELETE', '/api/admin/peers/pair-link'),
        ('DELETE', '/api/admin/peers/clients/p1'),
        ('DELETE', '/api/admin/peers/hosts/https%3A%2F%2Fh%3A7000'),
        ('POST', '/api/admin/storage/migrate'),
        ('GET', '/api/admin/storage/migrate'),
        // 还原点：本机当互联 host 时收到的别的设备的备份。
        ('GET', '/api/admin/restore-points/received'),
        ('POST', '/api/admin/restore-points/received/delete'),
      ];
      for (final (String method, String path) in calls) {
        final List<CtlRoute> hits = <CtlRoute>[
          for (final CtlRoute r in routes)
            if (r.method == method && r.match(path) != null) r,
        ];
        expect(hits, hasLength(1), reason: '$method $path');
      }
    });

    test('媒体服务器 id 路径参数按段解码', () {
      final CtlRoute r = routes.firstWhere(
        (CtlRoute r) => r.pattern == '/api/admin/media-servers/:id/items',
      );
      expect(
        r.match('/api/admin/media-servers/jellyfin%3Ahttp%3A%2F%2Fh%2Fu/items'),
        <String, String>{'id': 'jellyfin:http://h/u'},
      );
    });

    test('破坏性路由缺 confirm 直接 400，不碰 app', () async {
      final CtlRoute restore = routes.firstWhere(
        (CtlRoute r) => r.pattern == '/api/admin/backups/restore',
      );
      await expectLater(
        restore.invoke(
          const CtlCall(
            method: 'POST',
            path: '/api/admin/backups/restore',
            body: <String, Object?>{'path': '/x.zip'},
          ),
        ),
        throwsA(
          isA<CtlFailure>().having((CtlFailure f) => f.status, 'status', 400),
        ),
      );
    });
  });

  group('收到的设备备份（本机当互联 host）', () {
    final CtlRoute delete = routes.firstWhere(
      (CtlRoute r) =>
          r.method == 'POST' &&
          r.pattern == '/api/admin/restore-points/received/delete',
    );

    Future<void> expect400(Map<String, Object?> body) => expectLater(
      delete.invoke(
        CtlCall(
          method: 'POST',
          path: '/api/admin/restore-points/received/delete',
          body: body,
        ),
      ),
      throwsA(
        isA<CtlFailure>().having((CtlFailure f) => f.status, 'status', 400),
      ),
    );

    test('删除缺 confirm、设备键 / id 不合格都 400，不碰 app', () async {
      await expect400(<String, Object?>{'device': '0123456789abcdef'});
      await expect400(<String, Object?>{
        'device': '0123456789abcdef',
        'id': '20261120-030000-000-fushi-scheduled',
        'confirm': false,
      });
      await expect400(<String, Object?>{'device': '../etc', 'confirm': true});
      await expect400(<String, Object?>{
        'device': '0123456789abcdef',
        'id': '../../x',
        'confirm': true,
      });
      await expect400(<String, Object?>{'confirm': true});
    });

    test('导出：设备键 / id 不合格、目标不是绝对路径、缺参数都 400，不碰 app', () async {
      final CtlRoute export = routes.firstWhere(
        (CtlRoute r) =>
            r.method == 'POST' &&
            r.pattern == '/api/admin/restore-points/received/export',
      );
      Future<void> bad(Map<String, Object?> body) => expectLater(
        export.invoke(
          CtlCall(
            method: 'POST',
            path: '/api/admin/restore-points/received/export',
            body: body,
          ),
        ),
        throwsA(
          isA<CtlFailure>().having((CtlFailure f) => f.status, 'status', 400),
        ),
      );
      final String abs = p.absolute('out');
      const String id = '20261120-030000-000-fushi-scheduled';
      await bad(<String, Object?>{'device': '0123456789abcdef', 'id': id});
      await bad(<String, Object?>{'device': '../etc', 'id': id, 'to': abs});
      await bad(<String, Object?>{
        'device': '0123456789abcdef',
        'id': '../../x',
        'to': abs,
      });
      await bad(<String, Object?>{
        'device': '0123456789abcdef',
        'id': id,
        'to': 'relative/out',
      });
    });

    test('列表出参：分组 + 设备目录与每份的目录、zip', () {
      final String root = p.join('inbox', '__backups__');
      final String dir = p.join(
        root,
        '0123456789abcdef',
        '20261120-030000-000-fushi-scheduled',
      );
      final ReceivedDeviceBackupGroup group = ReceivedDeviceBackupGroup(
        deviceKey: '0123456789abcdef',
        deviceName: 'Pixel',
        copies: <ReceivedDeviceBackup>[
          ReceivedDeviceBackup(
            deviceKey: '0123456789abcdef',
            point: RestorePoint(
              id: '20261120-030000-000-fushi-scheduled',
              directory: dir,
              kind: RestorePointKind.scheduled,
              database: RestorePointDatabase.fushi,
              createdAtMs: 1000,
              fromSchema: 180,
              toSchema: 180,
              files: const <RestorePointFile>[
                RestorePointFile(name: kRestorePointArchiveFileName, size: 3),
              ],
              appVersion: '1.2.3',
            ),
            bytes: 3,
          ),
        ],
        totalBytes: 5,
        incomplete: 1,
      );
      final Map<String, Object?> wire = receivedDeviceBackupGroupToWire(
        group,
        root,
      );
      expect(wire['device'], '0123456789abcdef');
      expect(wire['name'], 'Pixel');
      expect(wire['count'], 1);
      expect(wire['bytes'], 5);
      expect(wire['incomplete'], 1);
      expect(wire['newestAtMs'], 1000);
      expect(wire['path'], p.join(root, '0123456789abcdef'));
      final Map<String, Object?> copy =
          (wire['copies']! as List<Object?>).single! as Map<String, Object?>;
      expect(copy['id'], '20261120-030000-000-fushi-scheduled');
      expect(copy['appVersion'], '1.2.3');
      expect(copy['path'], dir);
      expect(copy['archive'], p.join(dir, kRestorePointArchiveFileName));
    });
  });

  group('第二轮：参数先于 app 校验', () {
    Future<void> expect400(String pattern, Map<String, Object?> body) =>
        expectLater(
          routes
              .firstWhere(
                (CtlRoute r) => r.pattern == pattern && r.method == 'POST',
              )
              .invoke(CtlCall(method: 'POST', path: pattern, body: body)),
          throwsA(
            isA<CtlFailure>().having((CtlFailure f) => f.status, 'status', 400),
          ),
        );

    test('sync run 未知通道名 400', () async {
      await expect400('/api/admin/sync/run', <String, Object?>{
        'channels': <String>['webDav'],
      });
    });

    test('sync run 未知冲突策略 400', () async {
      await expect400('/api/admin/sync/run', <String, Object?>{
        'conflicts': 'local',
      });
    });

    test('sync run 在「同步与备份」模块关着时 422，不开跑（与 UI 入口同一道门）', () async {
      syncModuleGate.setOpen(false);
      addTearDown(resetSyncModuleGateForTest);
      const String pattern = '/api/admin/sync/run';
      await expectLater(
        routes
            .firstWhere(
              (CtlRoute r) => r.pattern == pattern && r.method == 'POST',
            )
            .invoke(
              CtlCall(method: 'POST', path: pattern, body: <String, Object?>{}),
            ),
        throwsA(
          isA<CtlFailure>()
              .having((CtlFailure f) => f.status, 'status', 422)
              .having((CtlFailure f) => f.message, 'message', contains('模块')),
        ),
      );
    });

    test('storage migrate：相对路径 / 缺 confirm 都 400（dryRun 不要 confirm）', () async {
      await expect400('/api/admin/storage/migrate', <String, Object?>{
        'path': 'rel/dir',
        'dryRun': true,
      });
      await expect400('/api/admin/storage/migrate', <String, Object?>{
        'path': p.join(p.separator, 'new', 'root'),
      });
    });

    test('backup restore 未知模式 / 非法组合 400', () async {
      await expect400('/api/admin/backups/restore', <String, Object?>{
        'path': '/x.zip',
        'confirm': true,
        'mode': 'nuke',
      });
      await expect400('/api/admin/backups/restore', <String, Object?>{
        'path': '/x.zip',
        'confirm': true,
        'categories': <String>['books'],
      });
    });
  });

  group('互联吊销 / 忘记 host 缺 confirm 直接 400', () {
    for (final (String pattern, String path) in <(String, String)>[
      ('/api/admin/peers/clients/:peerId', '/api/admin/peers/clients/p1'),
      ('/api/admin/peers/hosts/:host', '/api/admin/peers/hosts/h1'),
    ]) {
      test(pattern, () async {
        final CtlRoute r = routes.firstWhere(
          (CtlRoute r) => r.pattern == pattern && r.method == 'DELETE',
        );
        await expectLater(
          r.invoke(
            CtlCall(method: 'DELETE', path: path, params: r.match(path)!),
          ),
          throwsA(
            isA<CtlFailure>().having((CtlFailure f) => f.status, 'status', 400),
          ),
        );
      });
    }
  });

  group('下载第二轮：参数解析', () {
    test('新建字段：mediaKind 给发现页类型 = 按域入库的非视频任务；目标库单独带', () {
      final HostDownloadAddRequest request = hostDownloadAddRequestOf(
        <String, Object?>{
          'magnet': 'magnet:?xt=urn:btih:abc&dn=Game',
          'mediaKind': 'game',
        },
      );
      expect(request.mediaKind, 'movie');
      expect(request.discoveryKind, 'game');
      final HostDownloadAddRequest video = hostDownloadAddRequestOf(
        <String, Object?>{
          'magnet': 'magnet:?xt=urn:btih:abc&dn=Show',
          'mediaKind': 'tv',
          'source': 7,
        },
      );
      expect(video.mediaKind, 'tv');
      expect(video.discoveryKind, isNull);
      expect(video.targetSourceId, 7);
      expect(
        () => hostDownloadAddRequestOf(<String, Object?>{
          'magnet': 'magnet:?xt=urn:btih:abc&dn=X',
          'mediaKind': 'anime',
        }),
        throwsFormatException,
      );
    });

    test('matchDownloadHost：hostId 认整台 host 的任一地址，其次地址、设备名', () {
      const HostDownloadTarget pc = HostDownloadTarget(
        baseUrl: 'https://10.0.0.2:7000',
        deviceName: 'PC',
        backend: 'embedded',
        peerUrls: <String>{'https://10.0.0.2:7000', 'https://[fd00::2]:7000'},
      );
      const HostDownloadTarget nas = HostDownloadTarget(
        baseUrl: 'https://10.0.0.9:7000',
        deviceName: 'NAS',
        backend: 'qbittorrent',
      );
      final HostIdentityBook<FushiClientUrl> paired =
          HostIdentityBook<FushiClientUrl>(const <FushiClientUrl>[
            FushiClientUrl(url: 'https://[fd00::2]:7000', hostId: 'h-pc'),
            FushiClientUrl(url: 'https://10.0.0.9:7000', hostId: 'h-nas'),
          ]);
      final List<HostDownloadTarget> targets = <HostDownloadTarget>[pc, nas];
      expect(matchDownloadHost(targets, paired, 'h-pc'), same(pc));
      expect(matchDownloadHost(targets, paired, 'h-nas'), same(nas));
      expect(
        matchDownloadHost(targets, paired, 'https://[fd00::2]:7000'),
        same(pc),
      );
      expect(matchDownloadHost(targets, paired, 'NAS'), same(nas));
      expect(matchDownloadHost(targets, paired, 'nope'), isNull);
      // hostId 认得但那台 host 此刻不在线：不退到别的设备。
      expect(
        matchDownloadHost(<HostDownloadTarget>[nas], paired, 'h-pc'),
        isNull,
      );
      expect(downloadHostToWire(pc, paired), <String, Object?>{
        'device': 'PC',
        'url': 'https://10.0.0.2:7000',
        'hostId': 'h-pc',
        'backend': 'embedded',
        'kinds': <String>['video'],
        'deleteFilesParam': false,
        // 旧版本 host 没有条件撤销命令：清单如实标出（拍板 pr5159c）。
        'conditionalRestore': false,
      });
      expect(
        downloadHostToWire(
          const HostDownloadTarget(
            baseUrl: 'https://10.0.0.2:7000',
            deviceName: 'PC',
            backend: 'embedded',
            conditionalRestore: true,
          ),
          paired,
        )['conditionalRestore'],
        isTrue,
      );
    });

    test('远端任务：出参与动作判据同下载页「远端任务」卡', () {
      HostDownloadJob job(String lifecycle) => HostDownloadJob(
        jobId: 'r1',
        title: 'T',
        lifecycle: lifecycle,
        stage: 'download',
        stageProgress: 0.5,
        updatedAt: 1,
        lastError: 'GET https://h/x?token=s3cr3t 500',
      );
      final Map<String, Object?> wire = hostDownloadJobToWire(
        job('active'),
        device: 'PC',
      );
      expect(wire['device'], 'PC');
      expect(wire['remote'], isTrue);
      expect(wire.toString(), isNot(contains('s3cr3t')));
      expect(hostDownloadJobFinished(job('active')), isFalse);
      expect(hostDownloadJobFinished(job('completed')), isTrue);
      expect(hostDownloadJobFinished(job('cancelled')), isTrue);
      expect(hostDownloadJobRetryable(job('failed')), isTrue);
      expect(hostDownloadJobRetryable(job('needsAttention')), isTrue);
      expect(hostDownloadJobRetryable(job('active')), isFalse);
    });

    test('downloadJobDetailsToWire：文件清单与位置', () {
      final Map<String, Object?> wire = downloadJobDetailsToWire((
        details: const VideoDownloadJobDetails(
          snapshot: TorrentSnapshot(
            hash: 'abc',
            name: 'Show',
            progress: 0.5,
            phase: TorrentPhase.downloading,
            savePath: '/dl',
            contentPath: '/dl/Show',
            amountLeft: 5,
          ),
          files: <TorrentFileEntry>[
            TorrentFileEntry(name: 'e1.mkv', size: 10, progress: 1, index: 0),
          ],
          liveDataAbsence: VideoDownloadLiveDataAbsence.notHandedOff,
        ),
        location: '/dl/Show',
      ));
      expect(wire['liveData'], 'notHandedOff');
      expect(wire['location'], '/dl/Show');
      expect((wire['files']! as List<Object?>).single, <String, Object?>{
        'index': 0,
        'name': 'e1.mkv',
        'bytes': 10,
        'progress': 1.0,
      });
    });

    test('downloadJobDetailsToWire：无实时快照的已完成任务，旧 state 键不为空', () {
      // buildPersistedVideoDownloadJobDetails 的形状：phase 由持久化阶段推出，
      // 没有后端原词。
      final Map<String, Object?> wire = downloadJobDetailsToWire((
        details: const VideoDownloadJobDetails(
          snapshot: TorrentSnapshot(
            hash: 'abc',
            name: 'Show',
            progress: 1,
            phase: TorrentPhase.finished,
            savePath: '/dl',
            contentPath: '/dl/Show',
            amountLeft: 0,
          ),
          files: <TorrentFileEntry>[],
          liveDataAbsence: VideoDownloadLiveDataAbsence.backendOffline,
        ),
        location: null,
      ));
      final Map<String, Object?> torrent =
          wire['torrent']! as Map<String, Object?>;
      expect(torrent['phase'], 'finished');
      expect(torrent['state'], 'finished');
    });
  });

  group('互联第二轮', () {
    const List<FushiClientUrl> urls = <FushiClientUrl>[
      FushiClientUrl(
        url: 'https://10.0.0.2:7000',
        hostId: 'h1',
        deviceName: 'PC',
      ),
      FushiClientUrl(
        url: 'https://[fd00::2]:7000',
        hostId: 'h1',
        learned: true,
      ),
      FushiClientUrl(url: 'http://legacy:7000', deviceName: 'Old'),
    ];

    test('resolveForgetHost：hostId 优先，其次地址、设备名', () {
      expect(resolveForgetHost(urls, 'h1'), (
        url: 'https://10.0.0.2:7000',
        hostId: 'h1',
      ));
      expect(resolveForgetHost(urls, 'https://[fd00::2]:7000'), (
        url: 'https://[fd00::2]:7000',
        hostId: 'h1',
      ));
      expect(resolveForgetHost(urls, 'Old'), (
        url: 'http://legacy:7000',
        hostId: null,
      ));
      expect(
        () => resolveForgetHost(urls, 'nope'),
        throwsA(
          isA<CtlFailure>().having((CtlFailure f) => f.status, 'status', 404),
        ),
      );
    });

    test('withoutInterconnectHost：有 hostId 删整台 host，老条目只删一行', () {
      expect(
        withoutInterconnectHost(
          urls,
          url: 'https://[fd00::2]:7000',
        ).map((FushiClientUrl u) => u.url),
        <String>['http://legacy:7000'],
      );
      expect(
        withoutInterconnectHost(
          urls,
          url: 'http://legacy:7000',
        ).map((FushiClientUrl u) => u.url),
        <String>['https://10.0.0.2:7000', 'https://[fd00::2]:7000'],
      );
    });

    test('withoutInterconnectHost：显式 hostId 时那一行已不在也照删同一 hostId 的其余地址', () {
      // 控制通道先 resolveForgetHost 解析出 learned 地址那一行的 hostId，写入前那一行被
      // 后台地址学习删掉：仍按解析出的 hostId 删整台。
      final List<FushiClientUrl> withoutLearned = <FushiClientUrl>[
        for (final FushiClientUrl u in urls)
          if (u.url != 'https://[fd00::2]:7000') u,
      ];
      expect(
        withoutInterconnectHost(
          withoutLearned,
          url: 'https://[fd00::2]:7000',
          hostId: 'h1',
        ).map((FushiClientUrl u) => u.url),
        <String>['http://legacy:7000'],
      );
    });

    // 批 3 B5 复审 / pr4751a：删除粒度是「行上记的 hostId」。认领不在读时算，由配对
    // 列表写口实体化成行上 hostId（[materializeHostClaims]）：实体化之前的手输老地址
    // （失效的 DDNS 别名）只删它自己、删 h1 也不连带它；实体化之后它就是 h1 的一行，
    // 删 h1 一起删。
    group('有证据的手输老地址', () {
      const List<FushiClientUrl> claimed = <FushiClientUrl>[
        FushiClientUrl(
          url: 'http://10.0.0.2:7000',
          hostId: 'h1',
          token: 'T',
          deviceName: 'PC',
        ),
        FushiClientUrl(url: 'http://dead-ddns:7000', token: 'T'),
      ];

      List<FushiClientUrl> materialized() => materializeHostClaims(
        claimed,
        withHostId: (FushiClientUrl row, String hostId) =>
            row.copyWith(hostId: hostId),
      );

      test('前提：读时不认领；写口实体化后老地址行上记 h1', () {
        final HostIdentityBook<FushiClientUrl> book =
            HostIdentityBook<FushiClientUrl>(claimed);
        expect(book.identityOf(claimed[1]), isA<CredentialScopeIdentity>());
        expect(materialized()[1].hostId, 'h1');
      });

      test('实体化之后：删 h1 连同被认领的老地址一起删', () {
        expect(
          withoutInterconnectHost(materialized(), url: 'http://10.0.0.2:7000'),
          isEmpty,
        );
      });

      test('实体化之前：删老地址只删那一行', () {
        expect(
          withoutInterconnectHost(
            claimed,
            url: 'http://dead-ddns:7000',
          ).map((FushiClientUrl u) => u.url),
          <String>['http://10.0.0.2:7000'],
        );
        expect(resolveForgetHost(claimed, 'http://dead-ddns:7000'), (
          url: 'http://dead-ddns:7000',
          hostId: null,
        ));
      });

      test('实体化之前：删 h1 的行不连带删老地址', () {
        expect(
          withoutInterconnectHost(
            claimed,
            url: 'http://10.0.0.2:7000',
          ).map((FushiClientUrl u) => u.url),
          <String>['http://dead-ddns:7000'],
        );
        expect(resolveForgetHost(claimed, 'h1'), (
          url: 'http://10.0.0.2:7000',
          hostId: 'h1',
        ));
      });
    });
  });

  group('sync run 通道', () {
    test('parseSyncChannelScopes：空 → null（全部通道），逗号分隔，未知 400', () {
      expect(parseSyncChannelScopes(const <String>[]), isNull);
      expect(
        parseSyncChannelScopes(const <String>['cloud, interconnect']),
        <SyncAssetChannelScope>{
          SyncAssetChannelScope.cloud,
          SyncAssetChannelScope.interconnect,
        },
      );
      expect(
        () => parseSyncChannelScopes(const <String>['webDav']),
        throwsA(isA<CtlFailure>()),
      );
    });

    test('syncChannelToWire 出通道名与后端名，不出后端实例', () {
      expect(
        syncChannelToWire(
          SyncChannel(_NoBackend(), type: SyncBackendType.webDav),
        ),
        <String, Object?>{'id': 'cloud', 'backend': 'webDav'},
      );
      expect(
        syncChannelToWire(
          SyncChannel(_NoBackend(), type: SyncBackendType.fushiServer),
        )['id'],
        'interconnect',
      );
    });
  });

  group('backup restore 预设', () {
    test('没给模式 → null（走 app 确认框）', () {
      expect(
        parseBackupImportPreset(
          mode: null,
          categories: const <String>[],
          importSettings: false,
        ),
        isNull,
      );
    });

    test('merge / replace 与分类、设置开关', () {
      final BackupImportPreset merge = parseBackupImportPreset(
        mode: 'merge',
        categories: const <String>['books,fonts'],
        importSettings: false,
      )!;
      expect(merge.mode, BackupImportMode.merge);
      expect(merge.categories, <BackupCategory>{
        BackupCategory.books,
        BackupCategory.fonts,
      });
      final BackupImportPreset replace = parseBackupImportPreset(
        mode: 'replace',
        categories: const <String>[],
        importSettings: true,
      )!;
      expect(replace.mode, BackupImportMode.overwrite);
      expect(replace.categories, isNull);
      expect(replace.importSettings, isTrue);
    });

    test('合并带 --import-settings、挑恒恢复分类都 400', () {
      expect(
        () => parseBackupImportPreset(
          mode: 'merge',
          categories: const <String>[],
          importSettings: true,
        ),
        throwsA(isA<CtlFailure>()),
      );
      final BackupCategory fixed = BackupCategory.values.firstWhere(
        (BackupCategory c) => !importSelectableCategories.contains(c),
      );
      expect(
        () => parseBackupImportPreset(
          mode: 'replace',
          categories: <String>[fixed.name],
          importSettings: false,
        ),
        throwsA(isA<CtlFailure>()),
      );
    });

    test('预设分类与确认框同一规则：只保留备份里有的可勾选分类', () {
      const BackupContentSummary summary = BackupContentSummary(
        present: <BackupCategory>{BackupCategory.books, BackupCategory.fonts},
      );
      // null 预设 = 确认框默认（备份里有的全勾）。
      expect(
        backupImportPresetCategories(
          const BackupImportPreset(mode: BackupImportMode.overwrite),
          summary,
        ),
        backupImportCategoriesFor(BackupImportMode.overwrite, <BackupCategory>{
          BackupCategory.books,
          BackupCategory.fonts,
        }),
      );
      // 只勾 books：fonts 被去掉；备份里没有的 games 即便点名也不选。
      final Set<BackupCategory> picked = backupImportPresetCategories(
        const BackupImportPreset(
          mode: BackupImportMode.merge,
          categories: <BackupCategory>{
            BackupCategory.books,
            BackupCategory.games,
          },
        ),
        summary,
      );
      expect(picked, contains(BackupCategory.books));
      expect(picked, isNot(contains(BackupCategory.fonts)));
      expect(picked, isNot(contains(BackupCategory.games)));
      for (final BackupCategory c in BackupCategory.values) {
        if (!importSelectableCategories.contains(c)) {
          expect(picked, contains(c), reason: '不可勾选的 ${c.name} 恒恢复');
        }
      }
    });
  });

  group('dl add 直链', () {
    test('任务 id 前缀与内容类型解析', () {
      // 前缀后面是直链队列的任务 id（带进程纪元的不透明串），不按形状解析。
      expect(
        parseDirectDownloadTaskId('direct:dl-0k3f9x2a-c'),
        'dl-0k3f9x2a-c',
      );
      expect(parseDirectDownloadTaskId('j1'), isNull);
      expect(parseDirectDownloadKind('game'), DiscoveryMediaKind.game);
      expect(() => parseDirectDownloadKind(null), throwsA(isA<CtlFailure>()));
      expect(
        () => parseDirectDownloadKind('movie'),
        throwsA(isA<CtlFailure>()),
      );
    });

    test('buildDirectLinkDiscoveryItem：标题取文件名，payload 已物化', () {
      final DiscoveryResourceItem item = buildDirectLinkDiscoveryItem(
        url: 'https://h.example/files/%E5%B0%8F%E8%AA%AC.epub?sig=abc',
        kind: DiscoveryMediaKind.novel,
      );
      expect(item.sourceId, kDirectLinkDiscoverySourceId);
      expect(item.title, '小説.epub');
      expect(item.payloadKind, DiscoveryPayloadKind.httpFile);
      expect(
        directLinkPayloadOf(item)?.url,
        'https://h.example/files/%E5%B0%8F%E8%AA%AC.epub?sig=abc',
      );
      expect(
        buildDirectLinkDiscoveryItem(
          url: 'https://h.example/',
          kind: DiscoveryMediaKind.game,
          title: ' T ',
        ).title,
        'T',
      );
      expect(
        buildDirectLinkDiscoveryItem(
          url: 'https://h.example/',
          kind: DiscoveryMediaKind.game,
        ).title,
        'h.example',
      );
      expect(
        () => buildDirectLinkDiscoveryItem(
          url: 'ftp://h/x',
          kind: DiscoveryMediaKind.game,
        ),
        throwsFormatException,
      );
    });

    test('发现源条目不被当成直链（resolver 照旧问发现源）', () {
      const DiscoveryResourceItem item = DiscoveryResourceItem(
        sourceId: 'alist',
        title: 'x',
        id: 'x',
        kind: DiscoveryMediaKind.novel,
        payloadKind: DiscoveryPayloadKind.httpFile,
        payload: DiscoveryHttpPayload(url: 'https://h/x'),
      );
      expect(directLinkPayloadOf(item), isNull);
    });

    test('directDownloadTaskToWire 不出完整地址，错误先抹凭据', () {
      final DiscoveryDownloadTask task = DiscoveryDownloadTask.forTesting(
        item: buildDirectLinkDiscoveryItem(
          url: 'https://cdn.example/a.zip?token=s3cr3t',
          kind: DiscoveryMediaKind.game,
        ),
        status: DiscoveryDownloadStatus.failed,
        receivedBytes: 50,
        totalBytes: 200,
      )..error = 'GET https://cdn.example/a.zip?token=s3cr3t 403';
      final Map<String, Object?> wire = directDownloadTaskToWire(task);
      expect(wire['jobId'], 'direct:${task.taskId}');
      expect(wire['host'], 'cdn.example');
      expect(wire['lifecycle'], 'failed');
      expect(wire['stageProgress'], 0.25);
      expect(wire.toString(), isNot(contains('s3cr3t')));
    });
  });

  group('凭据不出终端', () {
    test('redactCtlSecrets 抹掉查询参数与 Authorization 里的令牌', () {
      final String out = redactCtlSecrets(
        'GET http://h/Items?api_key=abc123&x=1 failed; '
        'X-Plex-Token=zzz; Authorization: Bearer eyJ.abc-def',
      );
      expect(out, isNot(contains('abc123')));
      expect(out, isNot(contains('zzz')));
      expect(out, isNot(contains('eyJ.abc-def')));
      expect(out, contains('api_key=***'));
      expect(out, contains('x=1'));
    });

    test('redactCtlSecrets 抹掉地址里的 用户名:口令@ 与 username 参数', () {
      final String out = redactCtlSecrets(
        'http://bob:pw@h/get.php?username=alice&type=m3u',
      );
      expect(out, 'http://***@h/get.php?username=***&type=m3u');
    });

    test('redactCtlSecrets：口令里带 @、Xtream 播放地址路径里的账号口令', () {
      expect(
        redactCtlSecrets('读不到列表：http://bob:p@w@h:8080/list.m3u'),
        '读不到列表：http://***@h:8080/list.m3u',
      );
      expect(
        redactCtlSecrets('http://h:8080/live/alice/s3cret/12.ts'),
        'http://h:8080/live/***/12.ts',
      );
    });

    test('ctlVideoLocation：IPTV 频道只留主机，别的网络地址抹凭据，本机路径原样', () {
      const String iptv = 'video/iptv/aa-bb';
      for (final (String uid, String? from, String? to)
          in <(String, String?, String?)>[
            (iptv, 'http://h:8080/alice/s3cret/12', 'http://h:8080/***'),
            (iptv, 'http://u:p@h/x.m3u8?token=1', 'http://h/***'),
            (iptv, '/tv/local.ts', '/tv/local.ts'),
            (
              'v1',
              'https://h/a.mp4?token=1&x=2',
              'https://h/a.mp4?token=***&x=2',
            ),
            ('v1', r'C:\v\a.mkv', r'C:\v\a.mkv'),
            ('v1', null, null),
          ]) {
        expect(ctlVideoLocation(from, bookUid: uid), to, reason: '$from');
      }
    });

    test('凡是印视频路径的操作都走脱敏的那一个口', () {
      // 响应里的 videoPath / path 直接取库里的地址 = IPTV 账号口令原样印出去。
      final RegExp raw = RegExp(
        r"'(?:videoPath|path|url)':\s*rootRegistry\.\w+\(\s*\w+\.videoPath",
      );
      final List<String> leaks = <String>[
        for (final FileSystemEntity f in Directory('lib/src/ops').listSync())
          if (f is File && raw.hasMatch(f.readAsStringSync())) f.path,
      ];
      expect(leaks, isEmpty);
    });

    test('peerHostUrlToWire 只报有没有令牌 / 指纹', () {
      final Map<String, Object?> wire = peerHostUrlToWire(
        const FushiClientUrl(
          url: 'https://192.168.1.2:7000',
          token: 'secret-token',
          fingerprintSha256: 'ab:cd',
          deviceName: 'PC',
          hostId: 'h1',
        ),
      );
      expect(wire.values, isNot(contains('secret-token')));
      expect(wire.values, isNot(contains('ab:cd')));
      expect(wire['paired'], isTrue);
      expect(wire['pinned'], isTrue);
      expect(wire['deviceName'], 'PC');
    });

    test('媒体服务器配置只出地址与用户名，不出令牌', () {
      final MediaServerConfig config = JellyfinServerConfig(
        serverUrl: 'http://media.local:8096',
        username: 'alice',
        userId: 'u1',
        accessToken: 'tok-123',
      );
      final Map<String, Object?> wire = mediaServerConfigToWire(
        config,
        index: 1,
      );
      expect(wire.toString(), isNot(contains('tok-123')));
      expect(wire['index'], 1);
      expect(wire['account'], 'alice');
      expect(wire['kind'], 'jellyfin');
    });

    test('syncBackendToWire 只有状态位', () {
      expect(
        syncBackendToWire(
          type: SyncBackendType.webDav,
          selected: true,
          configured: false,
        ),
        <String, Object?>{
          'id': 'webDav',
          'selected': true,
          'configured': false,
        },
      );
    });
  });

  group('参数解析', () {
    test('parseBackupCategories：空 → null，逗号分隔，未知名 400', () {
      expect(parseBackupCategories(const <String>[]), isNull);
      expect(
        parseBackupCategories(const <String>['books, fonts', 'games']),
        <BackupCategory>{
          BackupCategory.books,
          BackupCategory.fonts,
          BackupCategory.games,
        },
      );
      expect(
        () => parseBackupCategories(const <String>['nope']),
        throwsA(isA<CtlFailure>()),
      );
    });

    test('resolveBackupOutputPath：目录接默认文件名，相对路径拒绝', () {
      final String dir = p.join(p.separator, 'tmp', 'out');
      expect(
        resolveBackupOutputPath(
          dir,
          isDirectory: true,
          defaultFilename: 'fushi-backup-1.fushi.zip',
        ),
        p.join(dir, 'fushi-backup-1.fushi.zip'),
      );
      expect(
        resolveBackupOutputPath(
          p.join(dir, 'a.zip'),
          isDirectory: false,
          defaultFilename: 'x',
        ),
        p.join(dir, 'a.zip'),
      );
      expect(
        () => resolveBackupOutputPath(
          'rel.zip',
          isDirectory: false,
          defaultFilename: 'x',
        ),
        throwsA(isA<CtlFailure>()),
      );
    });

    test('classifyDownloadTarget / magnetDisplayName', () {
      expect(
        classifyDownloadTarget('magnet:?xt=urn:btih:abc'),
        CtlDownloadTargetKind.magnet,
      );
      expect(
        classifyDownloadTarget('/a/b.TORRENT'),
        CtlDownloadTargetKind.torrentFile,
      );
      expect(
        classifyDownloadTarget('https://x/y.torrent'),
        CtlDownloadTargetKind.url,
      );
      expect(
        () => classifyDownloadTarget('/a/b.mkv'),
        throwsA(isA<CtlFailure>()),
      );
      expect(
        magnetDisplayName('magnet:?xt=urn:btih:a&dn=Foo%20Bar'),
        'Foo Bar',
      );
      expect(magnetDisplayName('magnet:?xt=urn:btih:a'), isNull);
    });

    test('resolveMediaServerConfig：序号或 sourceId，找不到 404', () {
      final List<MediaServerConfig> configs = <MediaServerConfig>[
        JellyfinServerConfig(
          serverUrl: 'http://a:8096',
          username: 'u',
          userId: 'u1',
          accessToken: 't',
        ),
        JellyfinServerConfig(
          serverUrl: 'http://b:8096',
          username: 'u',
          userId: 'u2',
          accessToken: 't',
        ),
      ];
      expect(resolveMediaServerConfig(configs, '2'), same(configs[1]));
      expect(
        resolveMediaServerConfig(configs, configs[0].sourceId),
        same(configs[0]),
      );
      expect(
        () => resolveMediaServerConfig(configs, '3'),
        throwsA(
          isA<CtlFailure>().having((CtlFailure f) => f.status, 'status', 404),
        ),
      );
    });
  });

  group('出参', () {
    test('mediaServerPageToWire 带翻页信息', () {
      final Map<String, Object?> wire = mediaServerPageToWire(
        const MediaServerPage(
          items: <MediaServerItem>[
            MediaServerItem(
              id: 'e1',
              name: 'Ep',
              type: MediaServerItemType.episode,
              seriesName: 'S',
              seasonNumber: 1,
              episodeNumber: 2,
            ),
          ],
          totalCount: 10,
          startIndex: 0,
        ),
      );
      expect(wire['hasMore'], isTrue);
      expect(wire['nextStartIndex'], 1);
      final Map<String, Object?> item =
          (wire['items']! as List<Object?>).single! as Map<String, Object?>;
      expect(item['episode'], 'S01E02');
      expect(item['playable'], isTrue);
    });

    test('syncOutcomeToWire', () {
      expect(syncOutcomeToWire(null), isNull);
      expect(
        syncOutcomeToWire(
          const SyncRunOutcome(
            kind: SyncActivityKind.fullSweep,
            reason: SyncOutcomeReason.completed,
            channelsRun: 2,
            finishedAt: 5,
          ),
        ),
        <String, Object?>{
          'kind': 'fullSweep',
          'reason': 'completed',
          'channelsRun': 2,
          'finishedAt': 5,
        },
      );
    });
  });
}
