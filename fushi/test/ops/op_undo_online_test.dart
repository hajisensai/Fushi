import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_audio/fushi_audio.dart' show AudioCue;
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/ctl_playback_routes.dart'
    show ctlAudiobookPlaybackJson;
import 'package:fushi/src/ops/op_catalog_assembly.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_routes.dart';
import 'package:fushi/src/models/preferences_repository.dart';

import '../helpers/fake_just_audio.dart';
import '../helpers/memory_prefs.dart';

/// 在线源 / 下载域撤销往返（spec §11）：真实描述 + 真实目录装配，路由 handler 换成
/// 内存替身（同 METHOD + pattern），验证「执行 → 撤销 → 回到执行前」与
/// 「执行后被手动改过 → 撤销报 superseded 且不覆盖」。

class _FakeApp implements AppModel {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('撤销测试不应访问 AppModel.${invocation.memberName}');

  @override
  late final PreferencesRepository prefsRepo = _FakeAppPrefs(fixedTestPrefs());
}

/// [_FakeApp] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _FakeAppPrefs extends PreferencesRepository {
  _FakeAppPrefs(super.base) : super.sharing();

  @override
  bool moduleEnabled(ModuleId module) => true;
}

class _FakeRef implements WidgetRef {
  final _FakeApp app = _FakeApp();

  @override
  T read<T>(ProviderListenable<T> provider) => app as T;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('撤销测试不应访问 ref.${invocation.memberName}');
}

typedef _Handler = Future<Object?> Function(CtlCall call);

/// 内存里的在线源 / 下载 / 书架 / 播放状态，外加按 `METHOD pattern` 的替身 handler。
class _World {
  final Map<String, Object?> source = <String, Object?>{
    'id': '42',
    'enabled': true,
    'pinned': false,
  };
  final List<Map<String, Object?>> sourceChanges = <Map<String, Object?>>[];
  final Map<String, List<Map<String, Object?>>> repos =
      <String, List<Map<String, Object?>>>{
        'manga': <Map<String, Object?>>[
          <String, Object?>{'url': 'http://old.example/index.json'},
        ],
      };
  final Map<String, Map<String, Object?>> installed =
      <String, Map<String, Object?>>{
        'eu.ext.a': <String, Object?>{
          'id': 'eu.ext.a',
          'version': '1.0',
          'enabled': true,
        },
      };

  /// 仓库目录（`available=true` 时列出）。
  final List<Map<String, Object?>> available = <Map<String, Object?>>[
    <String, Object?>{
      'id': 'eu.ext.a',
      'version': '1.0',
      'repo': 'https://repo.example/index.min.json',
    },
  ];

  /// 每次调安装路由的 body（撤销重装不该替用户信任签名者）。
  final List<Map<String, Object?>> installBodies = <Map<String, Object?>>[];

  /// 扩展数据（源偏好 / 插件存储）：卸载默认保留，clearData 才删。
  final Map<String, Map<String, Object?>> extensionData =
      <String, Map<String, Object?>>{
        'eu.ext.a': <String, Object?>{'token': 'secret-login'},
      };
  final List<Map<String, Object?>> preferences = <Map<String, Object?>>[
    <String, Object?>{
      'key': 'quality',
      'kind': 'list',
      'value': 0,
      'entries': <String>['Low', 'High', 'Max'],
    },
  ];
  final Map<String, Map<String, Object?>> shelf =
      <String, Map<String, Object?>>{};
  final Map<String, Map<String, Object?>> mangaJobs =
      <String, Map<String, Object?>>{};
  final Map<String, Map<String, Object?>> episodes =
      <String, Map<String, Object?>>{};
  Map<String, Object?> playback = <String, Object?>{
    'active': true,
    'kind': 'video',
    'ready': true,
    'bookUid': 'video/1',
    'playing': true,
    'positionMs': 10000,
    'speed': 1.0,
  };

  /// 非空时播放遥控的是这台真控制器，快照走生产的 wire 映射。
  AudiobookPlayerController? audiobook;

  Map<String, Object?> _audiobookSnapshot(AudiobookPlayerController c) =>
      ctlAudiobookPlaybackJson(c, bookKey: 'book', title: 'Book');

  int _nextJob = 0;
  final List<String> deletedBooks = <String>[];
  final Map<String, Object?> novelTask = <String, Object?>{
    'id': 'novel-task',
    'status': 'done',
    'kind': 'novel',
    'resultKey': 'm1',
    'created': true,
    'bookUid': 'uid-m1',
    'importedAt': 1212,
  };

  Map<String, Object?> addBook() {
    final bool created = !shelf.containsKey('book:m1');
    final Map<String, Object?> row = shelf.putIfAbsent(
      'book:m1',
      () => <String, Object?>{
        'key': 'book:m1',
        'percent': 0,
        'bookUid': 'uid-m1',
        'importedAt': 1212,
      },
    );
    return <String, Object?>{
      'bookKey': 'm1',
      'title': 'Manga',
      'created': created,
      if (created) 'bookUid': row['bookUid'],
      if (created) 'importedAt': row['importedAt'],
    };
  }

  static Never _missing(String what) => throw CtlFailure.notFound(what);

  Map<String, _Handler> handlers() => <String, _Handler>{
    'GET /api/admin/extensions/repos': (CtlCall c) async => <String, Object?>{
      'repos': repos[c.optString('kind')] ?? <Map<String, Object?>>[],
    },
    'POST /api/admin/extensions/repos': (CtlCall c) async {
      final String url = c.requireString('url');
      if (url.startsWith('http:') && c.optBool('allowInsecure') != true) {
        throw const CtlFailure.rejected('plain http');
      }
      final List<Map<String, Object?>> list = repos.putIfAbsent(
        c.optString('kind')!,
        () => <Map<String, Object?>>[],
      );
      if (!list.any((Map<String, Object?> r) => r['url'] == url)) {
        list.add(<String, Object?>{'url': url});
      }
      return <String, Object?>{'url': url};
    },
    'DELETE /api/admin/extensions/repos': (CtlCall c) async {
      expect(c.optBool('confirm'), isTrue);
      final List<Map<String, Object?>> list =
          repos[c.optString('kind')] ?? <Map<String, Object?>>[];
      final int before = list.length;
      list.removeWhere(
        (Map<String, Object?> r) => r['url'] == c.requireString('url'),
      );
      if (list.length == before) _missing('repo');
      return null;
    },
    'GET /api/admin/extensions': (CtlCall c) async => <String, Object?>{
      'installed': installed.values.toList(),
      if (c.optBool('available') == true) 'available': available,
    },
    'POST /api/admin/extensions/install': (CtlCall c) async {
      final String id = c.requireString('id');
      installBodies.add(Map<String, Object?>.of(c.body));
      final String version =
          available
                  .where((Map<String, Object?> e) => e['id'] == id)
                  .firstOrNull?['version']
              as String? ??
          '2.0';
      installed[id] = <String, Object?>{
        'id': id,
        'version': version,
        'enabled': true,
      };
      return <String, Object?>{'id': id, 'version': version};
    },
    'DELETE /api/admin/extensions/:id': (CtlCall c) async {
      expect(c.optBool('confirm'), isTrue);
      expect(c.optBool('clearData'), isNot(true));
      if (installed.remove(c.params['id']) == null) _missing('ext');
      return null;
    },
    'POST /api/admin/extensions/:id/enabled': (CtlCall c) async {
      final Map<String, Object?> row =
          installed[c.params['id']] ?? _missing('ext');
      row['enabled'] = c.optBool('enabled');
      return <String, Object?>{'id': c.params['id'], 'enabled': row['enabled']};
    },
    'GET /api/admin/sources': (CtlCall c) async => <String, Object?>{
      'sources': <Map<String, Object?>>[source],
    },
    'POST /api/admin/sources/:sourceId/settings': (CtlCall c) async {
      sourceChanges.add(c.body);
      for (final String key in <String>['enabled', 'pinned']) {
        if (c.body.containsKey(key)) source[key] = c.body[key];
      }
      return Map<String, Object?>.of(source);
    },
    'GET /api/admin/sources/:sourceId/preferences': (CtlCall c) async =>
        <String, Object?>{'preferences': preferences},
    'POST /api/admin/sources/:sourceId/preferences': (CtlCall c) async {
      final Map<String, Object?> pref = preferences.firstWhere(
        (Map<String, Object?> p) => p['key'] == c.requireString('key'),
      );
      final String raw = '${c.body['value']}';
      final List<String> entries = pref['entries']! as List<String>;
      pref['value'] = raw.startsWith('#')
          ? int.parse(raw.substring(1)) - 1
          : entries.indexOf(raw);
      return <String, Object?>{'preferences': preferences};
    },
    'POST /api/admin/sources/:sourceId/library': (CtlCall c) async => addBook(),
    'GET /api/admin/online/tasks/:id': (CtlCall c) async => novelTask,
    'POST /api/admin/sources/:sourceId/downloads': (CtlCall c) async {
      final Map<String, Object?> book = addBook();
      if (c.body['kind'] == 'novel') {
        return <String, Object?>{'id': 'novel-task', 'status': 'running'};
      }
      final List<String> jobIds = <String>[];
      for (int i = 0; i < 2; i++) {
        final String id = 'j${++_nextJob}';
        jobIds.add(id);
        mangaJobs[id] = <String, Object?>{
          'id': id,
          'bookKey': 'm1',
          'status': 'queued',
        };
      }
      return <String, Object?>{...book, 'queued': 2, 'jobIds': jobIds};
    },
    'GET /api/admin/library/items': (CtlCall c) async => <String, Object?>{
      'items': <Map<String, Object?>>[
        for (final Map<String, Object?> item in shelf.values)
          if (item['paired'] != true) item,
      ],
    },
    'GET /api/admin/library/items/:key': (CtlCall c) async =>
        shelf[c.params['key']] ?? _missing('item'),
    'DELETE /api/admin/library/items/:key': (CtlCall c) async {
      expect(c.optBool('confirm'), isTrue);
      expect(c.optBool('deleteFiles'), isNot(true));
      expect(c.optBool('ifUnread'), isTrue);
      expect(c.optString('ifBookUid'), shelf[c.params['key']]?['bookUid']);
      expect(c.optInt('ifImportedAt'), shelf[c.params['key']]?['importedAt']);
      if (shelf.remove(c.params['key']) == null) _missing('item');
      deletedBooks.add(c.params['key']!);
      return null;
    },
    'GET /api/admin/online/manga-downloads': (CtlCall c) async =>
        <String, Object?>{
          'jobs': <Map<String, Object?>>[
            for (final Map<String, Object?> j in mangaJobs.values)
              if (c.optString('book') == null ||
                  j['bookKey'] == c.optString('book'))
                j,
          ],
        },
    'POST /api/admin/online/manga-downloads/:id/cancel': (CtlCall c) async {
      final Map<String, Object?> job =
          mangaJobs[c.params['id']] ?? _missing('job');
      if (job['status'] != 'queued' &&
          job['status'] != 'running' &&
          job['status'] != 'paused') {
        throw const CtlFailure.conflict('finished');
      }
      job['status'] = 'cancelled';
      return job;
    },
    'POST /api/admin/online/manga-downloads/:id/pause': (CtlCall c) async {
      final Map<String, Object?> job =
          mangaJobs[c.params['id']] ?? _missing('job');
      if (job['status'] != 'queued' && job['status'] != 'running') {
        throw const CtlFailure.conflict('not pausable');
      }
      job['status'] = 'paused';
      return job;
    },
    'POST /api/admin/online/manga-downloads/:id/resume': (CtlCall c) async {
      final Map<String, Object?> job =
          mangaJobs[c.params['id']] ?? _missing('job');
      if (job['status'] != 'paused') {
        throw const CtlFailure.conflict('not paused');
      }
      job['status'] = 'queued';
      return job;
    },
    'POST /api/admin/online/manga-downloads/:id/retry': (CtlCall c) async {
      final Map<String, Object?> job =
          mangaJobs[c.params['id']] ?? _missing('job');
      if (job['status'] != 'failed' && job['status'] != 'cancelled') {
        throw const CtlFailure.conflict('not retryable');
      }
      job['status'] = 'queued';
      return job;
    },
    'DELETE /api/admin/online/manga-downloads/:id': (CtlCall c) async {
      expect(c.optBool('confirm'), isTrue);
      if (mangaJobs.remove(c.params['id']) == null) _missing('job');
      return null;
    },
    'POST /api/admin/online/episode-downloads/:id/pause': (CtlCall c) async {
      final Map<String, Object?> task =
          episodes[c.params['id']] ?? _missing('task');
      if (task['status'] != 'running') throw const CtlFailure.conflict('no');
      task['status'] = 'paused';
      return task;
    },
    'POST /api/admin/online/episode-downloads/:id/resume': (CtlCall c) async {
      final Map<String, Object?> task =
          episodes[c.params['id']] ?? _missing('task');
      if (task['status'] != 'paused') throw const CtlFailure.conflict('no');
      task['status'] = 'running';
      return task;
    },
    'GET /api/admin/playback': (CtlCall c) async =>
        audiobook == null ? playback : _audiobookSnapshot(audiobook!),
    'POST /api/admin/playback/seek': (CtlCall c) async {
      final num seconds = c.body['seconds']! as num;
      final int ms = (seconds * 1000).round();
      playback = <String, Object?>{
        ...playback,
        'positionMs': c.optBool('relative') == true
            ? (playback['positionMs']! as int) + ms
            : ms,
      };
      return playback;
    },
    'POST /api/admin/playback/control': (CtlCall c) async {
      playback = <String, Object?>{
        ...playback,
        'playing': switch (c.requireString('action')) {
          'pause' => false,
          'resume' => true,
          'toggle' => playback['playing'] != true,
          _ => playback['playing'],
        },
      };
      return playback;
    },
    'POST /api/admin/playback/rate': (CtlCall c) async {
      final AudiobookPlayerController? player = audiobook;
      if (player != null) {
        await player.setSpeed((c.body['rate']! as num).toDouble());
        return _audiobookSnapshot(player);
      }
      playback = <String, Object?>{...playback, 'speed': c.body['rate']};
      return playback;
    },
  };
}

void main() {
  late _World world;
  late OpCatalog catalog;
  late OpInvoker invoker;

  setUp(() {
    world = _World();
    final OpContext context = OpContext(ref: _FakeRef());
    final Map<String, _Handler> fakes = world.handlers();
    final List<CtlRoute> routes = <CtlRoute>[
      for (final CtlRoute route in buildDomainOpRoutes(context))
        if (fakes['${route.method} ${route.pattern}'] case final _Handler fake)
          CtlRoute(route.method, route.pattern, fake)
        else
          route,
    ];
    final Set<String> registered = <String>{
      for (final CtlRoute r in routes) '${r.method} ${r.pattern}',
    };
    expect(
      fakes.keys.where((String k) => !registered.contains(k)),
      isEmpty,
      reason: '替身对应的路由必须真实存在',
    );
    catalog = buildAppOpCatalog(context, routes);
    invoker = OpInvoker(catalog);
  });

  Future<OpUndoRecord> run(
    String id,
    Map<String, Object?> args, {
    Set<String> gates = const <String>{},
  }) async {
    final FushiOp op = catalog[id]!;
    final OpInvocation invocation = await invoker.invoke(
      id,
      args,
      caller: OpCaller.model,
      // 可逆操作：运行时直接注入全部表态参数（spec §5.2）。
      grantedGates: <String>{
        for (final OpParam p in op.params)
          if (p.userGate && gates.contains(p.name)) p.name,
      },
      captureUndo: true,
    );
    expect(invocation.undo, isNotNull, reason: '$id 应返回撤销载荷');
    // 载荷要能持久化进 ai_agent_actions：JSON 往返不变。
    final Map<String, Object?> payload = invocation.undo!.storagePayload;
    expect(jsonDecode(jsonEncode(payload)), payload);
    return invocation.undo!;
  }

  Future<OpUndoOutcome> revert(String id, OpUndoRecord record) =>
      catalog[id]!.undo!.revert(
        (jsonDecode(jsonEncode(record.storagePayload)) as Map)
            .cast<String, Object?>(),
      );

  group('扩展仓库', () {
    test('添加仓库 → 撤销删掉新仓库', () async {
      final OpUndoRecord r = await run('online.repo.add', <String, Object?>{
        'kind': 'manga',
        'url': 'https://new.example/index.json',
      });
      expect(world.repos['manga'], hasLength(2));
      expect((await revert('online.repo.add', r)).status, OpUndoStatus.done);
      expect(
        world.repos['manga']!.map((Map<String, Object?> e) => e['url']),
        <Object?>['http://old.example/index.json'],
      );
    });

    test('已被删掉的仓库不再按列表差集猜测，保留后来添加的另一个仓库', () async {
      final OpUndoRecord record = await run(
        'online.repo.add',
        <String, Object?>{
          'kind': 'manga',
          'url': 'https://new.example/index.json',
        },
      );
      world.repos['manga']!.last['url'] = 'https://other.example/index.json';
      expect(
        (await revert('online.repo.add', record)).status,
        OpUndoStatus.superseded,
      );
      expect(
        world.repos['manga']!.last['url'],
        'https://other.example/index.json',
      );
    });
    test('添加的是已有仓库 → 撤销不删', () async {
      final OpUndoRecord r = await run(
        'online.repo.add',
        <String, Object?>{
          'kind': 'manga',
          'url': 'http://old.example/index.json',
        },
        gates: <String>{'allowInsecure'},
      );
      expect((await revert('online.repo.add', r)).status, OpUndoStatus.done);
      expect(world.repos['manga'], hasLength(1));
    });

    test('删除明文仓库 → 撤销按原 scheme 放行加回', () async {
      final OpUndoRecord r = await run(
        'online.repo.remove',
        <String, Object?>{
          'kind': 'manga',
          'url': 'http://old.example/index.json',
        },
        gates: <String>{'confirm'},
      );
      expect(world.repos['manga'], isEmpty);
      expect((await revert('online.repo.remove', r)).status, OpUndoStatus.done);
      expect(world.repos['manga'], hasLength(1));
    });

    test('删除后用户手动加回 → 撤销 superseded', () async {
      final OpUndoRecord r = await run(
        'online.repo.remove',
        <String, Object?>{
          'kind': 'manga',
          'url': 'http://old.example/index.json',
        },
        gates: <String>{'confirm'},
      );
      world.repos['manga']!.add(<String, Object?>{
        'url': 'http://old.example/index.json',
      });
      expect(
        (await revert('online.repo.remove', r)).status,
        OpUndoStatus.superseded,
      );
      expect(world.repos['manga'], hasLength(1));
    });
  });

  group('扩展', () {
    test('安装新扩展 → 撤销卸载（不清数据）', () async {
      final OpUndoRecord r = await run(
        'online.extension.install',
        <String, Object?>{'kind': 'manga', 'id': 'eu.ext.b'},
        gates: <String>{'trustSigner'},
      );
      expect(world.installed, contains('eu.ext.b'));
      expect(
        (await revert('online.extension.install', r)).status,
        OpUndoStatus.done,
      );
      expect(world.installed.keys, <String>['eu.ext.a']);
    });

    test('扩展安装后又升级时不卸载新版本', () async {
      final OpUndoRecord record = await run(
        'online.extension.install',
        <String, Object?>{'kind': 'manga', 'id': 'eu.ext.b'},
        gates: <String>{'trustSigner'},
      );
      world.installed['eu.ext.b']!['version'] = '3.0';
      expect(
        (await revert('online.extension.install', record)).status,
        OpUndoStatus.superseded,
      );
      expect(world.installed, contains('eu.ext.b'));
    });
    test('覆盖安装已装扩展 → 撤销拒绝卸载', () async {
      final OpUndoRecord r = await run(
        'online.extension.install',
        <String, Object?>{'kind': 'manga', 'id': 'eu.ext.a'},
      );
      expect(
        (await revert('online.extension.install', r)).status,
        OpUndoStatus.failed,
      );
      expect(world.installed, contains('eu.ext.a'));
    });

    test('卸载 → 数据保留；撤销 = 从同一仓库重装同一版本，回到列表、数据仍在', () async {
      world.installed['eu.ext.a']!['enabled'] = false;
      final OpUndoRecord r = await run(
        'online.extension.remove',
        <String, Object?>{'kind': 'manga', 'id': 'eu.ext.a'},
        gates: <String>{'confirm'},
      );
      expect(world.installed, isEmpty);
      expect(world.extensionData['eu.ext.a'], <String, Object?>{
        'token': 'secret-login',
      });
      expect(r.payload['repo'], 'https://repo.example/index.min.json');
      expect(r.payload['version'], '1.0');
      expect(
        (await revert('online.extension.remove', r)).status,
        OpUndoStatus.done,
      );
      expect(world.installed['eu.ext.a']!['version'], '1.0');
      expect(
        world.installBodies.single.containsKey('trustSigner'),
        isFalse,
        reason: '撤销重装不替用户信任签名者（签名没变时信任表里本来就有）',
      );
      expect(
        world.installed['eu.ext.a']!['enabled'],
        isFalse,
        reason: '停用的停回去',
      );
      expect(world.extensionData['eu.ext.a'], <String, Object?>{
        'token': 'secret-login',
      });
      // 已经装回来了 → 再撤销是 superseded。
      expect(
        (await revert('online.extension.remove', r)).status,
        OpUndoStatus.superseded,
      );
    });

    test('卸载后仓库不再提供 / 版本变了 → 撤销如实失败、不乱装', () async {
      OpUndoRecord r = await run(
        'online.extension.remove',
        <String, Object?>{'kind': 'manga', 'id': 'eu.ext.a'},
        gates: <String>{'confirm'},
      );
      world.available.single['version'] = '1.1';
      expect(
        (await revert('online.extension.remove', r)).status,
        OpUndoStatus.failed,
      );
      expect(world.installed, isEmpty);

      world.available.single['version'] = '1.0';
      await revert('online.extension.remove', r);
      r = await run(
        'online.extension.remove',
        <String, Object?>{'kind': 'manga', 'id': 'eu.ext.a'},
        gates: <String>{'confirm'},
      );
      world.available.clear();
      final OpUndoOutcome gone = await revert('online.extension.remove', r);
      expect(gone.status, OpUndoStatus.failed);
      expect(gone.message, contains('no longer offers'));
      expect(world.installed, isEmpty);
    });

    test('AI 侧卸载不声明 clearData：可撤销的 write；清数据是独立的不可逆操作', () async {
      final FushiOp remove = catalog['online.extension.remove']!;
      expect(remove.risk, OpRisk.write);
      expect(remove.undo, isNotNull);
      expect(
        remove.params.map((OpParam p) => p.name),
        isNot(contains('clearData')),
      );
      await expectLater(
        invoker.invoke('online.extension.remove', <String, Object?>{
          'kind': 'manga',
          'id': 'eu.ext.a',
          'clearData': true,
        }, caller: OpCaller.model),
        throwsA(isA<CtlFailure>()),
      );
      expect(world.installed, contains('eu.ext.a'));
      expect(catalog['online.source.clear-data']!.risk, OpRisk.irreversible);
    });

    test('启停 → 撤销恢复；之后被手动改过 → superseded 不覆盖', () async {
      OpUndoRecord r = await run(
        'online.extension.set-enabled',
        <String, Object?>{'kind': 'manga', 'id': 'eu.ext.a', 'enabled': false},
      );
      expect(world.installed['eu.ext.a']!['enabled'], isFalse);
      expect(
        (await revert('online.extension.set-enabled', r)).status,
        OpUndoStatus.done,
      );
      expect(world.installed['eu.ext.a']!['enabled'], isTrue);

      r = await run('online.extension.set-enabled', <String, Object?>{
        'kind': 'manga',
        'id': 'eu.ext.a',
        'enabled': false,
      });
      world.installed['eu.ext.a']!['enabled'] = true; // 用户手动又打开
      expect(
        (await revert('online.extension.set-enabled', r)).status,
        OpUndoStatus.superseded,
      );
      expect(world.installed['eu.ext.a']!['enabled'], isTrue);
    });
  });

  group('源偏好', () {
    test('撤销置顶只回写置顶，保留之后手动停用的源', () async {
      final OpUndoRecord record = await run(
        'online.source.set',
        <String, Object?>{'kind': 'manga', 'sourceId': '42', 'pinned': true},
      );
      world.source['enabled'] = false;
      expect(
        (await revert('online.source.set', record)).status,
        OpUndoStatus.done,
      );
      expect(world.source['enabled'], isFalse);
      expect(world.source['pinned'], isFalse);
      expect(world.sourceChanges.last, isNot(contains('enabled')));
    });
    test('一次改两个字段后手动改回一个，撤销其余项并报告 partial', () async {
      final OpUndoRecord record = await run(
        'online.source.set',
        <String, Object?>{
          'kind': 'manga',
          'sourceId': '42',
          'pinned': true,
          'enabled': false,
        },
      );
      world.source['pinned'] = false;
      expect(
        (await revert('online.source.set', record)).status,
        OpUndoStatus.partial,
      );
      expect(world.source['enabled'], isTrue);
      expect(world.source['pinned'], isFalse);
      expect(world.sourceChanges.last, isNot(contains('pinned')));
    });
    test('改 list 偏好 → 撤销按 #N 写回旧下标', () async {
      final OpUndoRecord r = await run(
        'online.source.set-pref',
        <String, Object?>{
          'kind': 'manga',
          'sourceId': '42',
          'key': 'quality',
          'value': 'High',
        },
      );
      expect(world.preferences.single['value'], 1);
      expect(
        (await revert('online.source.set-pref', r)).status,
        OpUndoStatus.done,
      );
      expect(world.preferences.single['value'], 0);
    });

    test('改完用户又改 → superseded 不覆盖', () async {
      final OpUndoRecord r = await run(
        'online.source.set-pref',
        <String, Object?>{
          'kind': 'manga',
          'sourceId': '42',
          'key': 'quality',
          'value': 'High',
        },
      );
      world.preferences.single['value'] = 2; // 用户在偏好弹窗里又改了
      expect(
        (await revert('online.source.set-pref', r)).status,
        OpUndoStatus.superseded,
      );
      expect(world.preferences.single['value'], 2);
    });
  });

  group('入书架 / 下载', () {
    const Map<String, Object?> novel = <String, Object?>{
      'kind': 'novel',
      'sourceId': '42',
      'url': '/n',
    };
    test('已有未读小说折叠到字幕卡后再加入，撤销保留原书', () async {
      world.shelf['book:m1'] = <String, Object?>{
        'key': 'book:m1',
        'bookUid': 'old',
        'importedAt': 99,
        'paired': true,
        'percent': 0,
      };
      final OpUndoRecord record = await run('online.source.add', novel);
      expect(record.payload['created'], isFalse);
      expect(
        (await revert('online.source.add', record)).status,
        OpUndoStatus.done,
      );
      expect(world.deletedBooks, isEmpty);
      expect(world.shelf['book:m1']!['bookUid'], 'old');
    });

    test('历史小说记录无创建凭据，或同键同时间已换 uid 均不删除', () async {
      final OpUndoRecord record = await run('online.source.add', novel);
      // 升级前写下的记录：落盘的就是这份载荷本身（没有字段范围键）。
      const Map<String, Object?> legacy = <String, Object?>{
        'kind': 'novel',
        'bookKey': 'm1',
        'before': <String>[],
      };
      expect(
        (await catalog['online.source.add']!.undo!.revert(legacy)).status,
        OpUndoStatus.superseded,
      );
      world.shelf['book:m1']!['bookUid'] = 'replacement';
      expect(
        (await revert('online.source.add', record)).status,
        OpUndoStatus.superseded,
      );
      expect(world.deletedBooks, isEmpty);
    });

    test('整本小说下载完成后仅在回执版本完整且仍匹配时删除', () async {
      final OpUndoRecord record = await run('online.source.download', novel);
      world.novelTask.remove('importedAt');
      expect(
        (await revert('online.source.download', record)).status,
        OpUndoStatus.superseded,
      );
      world.novelTask['importedAt'] = 333;
      expect(
        (await revert('online.source.download', record)).status,
        OpUndoStatus.superseded,
      );
      expect(world.deletedBooks, isEmpty);
      world.novelTask['importedAt'] = 1212;
      expect(
        (await revert('online.source.download', record)).status,
        OpUndoStatus.done,
      );
      expect(world.deletedBooks, <String>['book:m1']);
    });

    test('加入书架 → 撤销删掉新建的书架条目', () async {
      final OpUndoRecord r = await run('online.source.add', <String, Object?>{
        'kind': 'manga',
        'sourceId': '42',
        'url': '/m/1',
      });
      expect(world.shelf, contains('book:m1'));
      expect((await revert('online.source.add', r)).status, OpUndoStatus.done);
      expect(world.shelf, isEmpty);
    });

    test('加入书架后读过 → superseded 保留', () async {
      final OpUndoRecord r = await run('online.source.add', <String, Object?>{
        'kind': 'manga',
        'sourceId': '42',
        'url': '/m/1',
      });
      world.shelf['book:m1']!['percent'] = 12;
      expect(
        (await revert('online.source.add', r)).status,
        OpUndoStatus.superseded,
      );
      expect(world.shelf, contains('book:m1'));
    });

    test('书执行前就在书架 → 撤销不删', () async {
      world.shelf['book:m1'] = <String, Object?>{'key': 'book:m1'};
      final OpUndoRecord r = await run('online.source.add', <String, Object?>{
        'kind': 'manga',
        'sourceId': '42',
        'url': '/m/1',
      });
      expect((await revert('online.source.add', r)).status, OpUndoStatus.done);
      expect(world.shelf, contains('book:m1'));
    });

    test('漫画下载 → 撤销取消并删除新入队任务与新书架条目，旧任务不动', () async {
      world.mangaJobs['old'] = <String, Object?>{
        'id': 'old',
        'bookKey': 'm1',
        'status': 'done',
      };
      final OpUndoRecord r = await run(
        'online.source.download',
        <String, Object?>{'kind': 'manga', 'sourceId': '42', 'url': '/m/1'},
      );
      expect(world.mangaJobs, hasLength(3));
      expect(
        (await revert('online.source.download', r)).status,
        OpUndoStatus.done,
      );
      expect(world.mangaJobs.keys, <String>['old']);
      expect(world.shelf, isEmpty);
    });

    test('漫画下载 → 撤销只动这一批：同一本书后来再入队的批次不取消、不删', () async {
      world.shelf['book:m1'] = <String, Object?>{'key': 'book:m1'};
      final OpUndoRecord first = await run(
        'online.source.download',
        <String, Object?>{'kind': 'manga', 'sourceId': '42', 'url': '/m/1'},
      );
      final List<String> firstBatch = world.mangaJobs.keys.toList();
      // 第二批（另一场对话 / 用户在作品页点的）：同一本书、不在第一批的回包里。
      await run('online.source.download', <String, Object?>{
        'kind': 'manga',
        'sourceId': '42',
        'url': '/m/1',
      });
      final List<String> secondBatch = <String>[
        for (final String id in world.mangaJobs.keys)
          if (!firstBatch.contains(id)) id,
      ];
      expect(secondBatch, hasLength(2));
      expect(
        (await revert('online.source.download', first)).status,
        OpUndoStatus.done,
      );
      expect(world.mangaJobs.keys, secondBatch);
      expect(
        world.mangaJobs.values.map((Map<String, Object?> j) => j['status']),
        everyElement('queued'),
      );
    });

    test('anime 加入媒体库不可追踪 → 撤销如实失败', () async {
      final OpUndoRecord r = await run('online.source.add', <String, Object?>{
        'kind': 'anime',
        'sourceId': '42',
        'url': '/a/1',
      });
      expect(
        (await revert('online.source.add', r)).status,
        OpUndoStatus.failed,
      );
    });
  });

  group('下载队列（反向路由）', () {
    test('取消漫画任务 → 撤销重新入队；被手动重试过 → superseded', () async {
      world.mangaJobs['j'] = <String, Object?>{'id': 'j', 'status': 'queued'};
      OpUndoRecord r = await run(
        'online.manga-download.cancel',
        <String, Object?>{'id': 'j'},
      );
      expect(world.mangaJobs['j']!['status'], 'cancelled');
      expect(
        (await revert('online.manga-download.cancel', r)).status,
        OpUndoStatus.done,
      );
      expect(world.mangaJobs['j']!['status'], 'queued');

      r = await run('online.manga-download.cancel', <String, Object?>{
        'id': 'j',
      });
      world.mangaJobs['j']!['status'] = 'done'; // 用户手动重试且已下完
      expect(
        (await revert('online.manga-download.cancel', r)).status,
        OpUndoStatus.superseded,
      );
      expect(world.mangaJobs['j']!['status'], 'done');
    });

    test('暂停漫画任务 → 撤销恢复；恢复 → 撤销暂停；已下完 → superseded', () async {
      world.mangaJobs['m'] = <String, Object?>{'id': 'm', 'status': 'running'};
      final OpUndoRecord paused = await run(
        'online.manga-download.pause',
        <String, Object?>{'id': 'm'},
      );
      expect(world.mangaJobs['m']!['status'], 'paused');
      expect(
        (await revert('online.manga-download.pause', paused)).status,
        OpUndoStatus.done,
      );
      expect(world.mangaJobs['m']!['status'], 'queued');

      world.mangaJobs['m']!['status'] = 'paused';
      final OpUndoRecord resumed = await run(
        'online.manga-download.resume',
        <String, Object?>{'id': 'm'},
      );
      expect(world.mangaJobs['m']!['status'], 'queued');
      world.mangaJobs['m']!['status'] = 'done'; // 恢复后已经下完
      expect(
        (await revert('online.manga-download.resume', resumed)).status,
        OpUndoStatus.superseded,
      );
      expect(world.mangaJobs['m']!['status'], 'done');
    });

    test('暂停剧集 → 撤销继续；继续 → 撤销暂停', () async {
      world.episodes['e'] = <String, Object?>{'id': 'e', 'status': 'running'};
      final OpUndoRecord paused = await run(
        'online.episode-download.pause',
        <String, Object?>{'id': 'e'},
      );
      expect(world.episodes['e']!['status'], 'paused');
      expect(
        (await revert('online.episode-download.pause', paused)).status,
        OpUndoStatus.done,
      );
      expect(world.episodes['e']!['status'], 'running');

      world.episodes['e']!['status'] = 'paused';
      final OpUndoRecord resumed = await run(
        'online.episode-download.resume',
        <String, Object?>{'id': 'e'},
      );
      expect(
        (await revert('online.episode-download.resume', resumed)).status,
        OpUndoStatus.done,
      );
      expect(world.episodes['e']!['status'], 'paused');
    });
  });

  group('播放', () {
    test('撤销暂停不覆盖手动跳转，撤销跳转不覆盖后一次跳转', () async {
      final OpUndoRecord pause = await run(
        'playback.control',
        <String, Object?>{'action': 'pause'},
      );
      final OpUndoRecord seek = await run('playback.seek', <String, Object?>{
        'seconds': 90,
      });
      world.playback = <String, Object?>{...world.playback, 'positionMs': 5000};
      expect(
        (await revert('playback.seek', seek)).status,
        OpUndoStatus.superseded,
      );
      expect(
        (await revert('playback.control', pause)).status,
        OpUndoStatus.done,
      );
      expect(world.playback['positionMs'], 5000);
      expect(world.playback['playing'], isTrue);
    });
    test('跳转 → 撤销回到原位置', () async {
      final OpUndoRecord r = await run('playback.seek', <String, Object?>{
        'seconds': 90,
      });
      expect(world.playback['positionMs'], 90000);
      expect((await revert('playback.seek', r)).status, OpUndoStatus.done);
      expect(world.playback['positionMs'], 10000);
    });

    test('暂停 → 撤销恢复播放；换了视频 → superseded', () async {
      OpUndoRecord r = await run('playback.control', <String, Object?>{
        'action': 'pause',
      });
      expect(world.playback['playing'], isFalse);
      expect((await revert('playback.control', r)).status, OpUndoStatus.done);
      expect(world.playback['playing'], isTrue);

      r = await run('playback.control', <String, Object?>{'action': 'pause'});
      world.playback = <String, Object?>{
        ...world.playback,
        'bookUid': 'video/2',
      };
      expect(
        (await revert('playback.control', r)).status,
        OpUndoStatus.superseded,
      );
      expect(world.playback['playing'], isFalse);
    });

    test('倍速 → 撤销恢复；之后被手动改过 → superseded', () async {
      OpUndoRecord r = await run('playback.rate', <String, Object?>{
        'rate': 1.5,
      });
      expect((await revert('playback.rate', r)).status, OpUndoStatus.done);
      expect(world.playback['speed'], 1.0);

      r = await run('playback.rate', <String, Object?>{'rate': 1.5});
      world.playback = <String, Object?>{...world.playback, 'speed': 2.0};
      expect(
        (await revert('playback.rate', r)).status,
        OpUndoStatus.superseded,
      );
      expect(world.playback['speed'], 2.0);
    });

    test('有声书重听的临时 1× 不进倍速撤销：恢复 / 判取代都按用户选定的倍速', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final AudiobookPlayerController c = await loadFakeAudiobookController(
        initialPositionMs: 60000,
      );
      addTearDown(c.dispose);
      c.relistenAtNormalSpeed = () => true;
      c.setAllBookCues(<AudioCue>[
        for (int ms = 0; ms < 90000; ms += 5000)
          AudioCue()
            ..bookKey = 'book'
            ..chapterHref = ''
            ..sentenceIndex = ms ~/ 5000
            ..textFragmentId = ''
            ..text = 'x'
            ..startMs = ms
            ..endMs = ms + 4500
            ..audioFileIndex = 0,
      ]);
      await c.setSpeed(1.95);
      final List<double> persisted = <double>[];
      c.onSpeedPersist = (double v) async => persisted.add(v);
      world.audiobook = c;

      // 重听中调速，再撤销：回到 1.95×，不是 1×。
      await c.seekGlobalMs(50000);
      expect(c.actualSpeed, 1.0);
      OpUndoRecord r = await run('playback.rate', <String, Object?>{
        'rate': 1.5,
      });
      expect((await revert('playback.rate', r)).status, OpUndoStatus.done);
      expect(c.selectedSpeed, 1.95);
      expect(persisted, <double>[1.5, 1.95]);

      // 调速后往回跳进重听，再撤销：没被别人改过，照样恢复。
      r = await run('playback.rate', <String, Object?>{'rate': 1.5});
      await c.seekGlobalMs(40000);
      expect(c.actualSpeed, 1.0);
      expect((await revert('playback.rate', r)).status, OpUndoStatus.done);
      expect(c.selectedSpeed, 1.95);
      expect(persisted.last, 1.95);
    });
  });

  test('本域装扩展类操作都强制确认，表态参数不进模型 schema', () {
    for (final String id in <String>[
      'online.repo.add',
      'online.extension.install',
      'online.extension.update',
    ]) {
      final FushiOp op = catalog[id]!;
      expect(op.spec.needsConfirmation, isTrue, reason: id);
      final Map<String, Object?> properties =
          (op.spec.modelSchema()['properties']! as Map).cast<String, Object?>();
      for (final OpParam gate in op.params.where((OpParam p) => p.userGate)) {
        expect(properties.containsKey(gate.name), isFalse, reason: id);
      }
    }
    expect(catalog['online.repo.add']!.undo, isNotNull);
    expect(catalog['online.extension.install']!.undo, isNotNull);
  });
}
