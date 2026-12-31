/// `fushi_server ctl` 的契约：动词 → admin API 请求的映射、Bearer 鉴权、
/// 输出与退出码，以及主 CLI 入口确实把 `ctl` 接到了运行中的服务上。
///
/// 用一个假的 admin HTTP 服务记录收到的请求，不起真 host（ctl 本来就只发 HTTP）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:args/args.dart';
import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_server/src/cli.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/ctl/admin_client.dart';
import 'package:fushi_server/src/ctl/ctl_commands.dart';
import 'package:fushi_server/src/ctl/ctl_download_commands.dart';
import 'package:fushi_engine/media/torrent/torrent_metainfo.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'command_harness.dart';

class _Seen {
  _Seen(this.method, this.path, this.query, this.auth, this.body, this.raw);

  final String method;
  final String path;
  final Map<String, String> query;
  final String? auth;
  final Object? body;

  /// 原始请求体（上传类请求核对字节用）。
  final List<int> raw;
}

class _FakeAdmin {
  _FakeAdmin._(this._server);

  static Future<_FakeAdmin> start() async {
    final _FakeAdmin admin = _FakeAdmin._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    admin._listen();
    return admin;
  }

  final HttpServer _server;
  final List<_Seen> seen = <_Seen>[];

  /// 下一次请求回什么；缺省 `{"ok": true}`。
  int nextStatus = 200;
  Object? nextBody = const <String, Object?>{'ok': true};

  int get port => _server.port;
  Uri get uri => Uri.parse('http://127.0.0.1:$port');

  void _listen() {
    _server.listen((HttpRequest request) async {
      final List<int> raw = <int>[
        for (final List<int> c in await request.toList()) ...c,
      ];
      final bool isJson =
          request.headers.contentType?.mimeType == 'application/json';
      final String text = isJson ? utf8.decode(raw) : '';
      seen.add(
        _Seen(
          request.method,
          request.uri.path,
          request.uri.queryParameters,
          request.headers.value(HttpHeaders.authorizationHeader),
          text.isEmpty ? null : jsonDecode(text),
          raw,
        ),
      );
      request.response
        ..statusCode = nextStatus
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(nextBody));
      await request.response.close();
    });
  }

  Future<void> close() => _server.close(force: true);
}

void main() {
  late _FakeAdmin admin;
  late AdminClient client;
  late StringBuffer out;
  late StringBuffer err;

  setUp(() async {
    admin = await _FakeAdmin.start();
    client = AdminClient(baseUri: admin.uri, token: 'secret-token=');
    out = StringBuffer();
    err = StringBuffer();
  });

  tearDown(() async {
    client.close();
    await admin.close();
  });

  String? secret;
  Future<int> ctl(List<String> args) => _jsonChecked(
    buildCtlParser().parse(args),
    out,
    (ArgResults command) => runCtlAction(
      client,
      command,
      out: out,
      err: err,
      readSecret: (String _) => secret,
    ),
  );

  group('动词 → 请求', () {
    final Map<List<String>, (String, String)>
    cases = <List<String>, (String, String)>{
      <String>['status']: ('GET', '/api/admin/status'),
      <String>['logs']: ('GET', '/api/admin/logs'),
      <String>['pairing']: ('GET', '/api/admin/pairing'),
      <String>['pairing', 'link']: ('POST', '/api/admin/pairing/link'),
      <String>['pairing', 'revoke', 'peer 1', '--yes']: (
        'DELETE',
        '/api/admin/pairing/peers/peer%201',
      ),
      <String>['pairing', 'owner', 'peer 1', 'on']: (
        'PUT',
        '/api/admin/pairing/peers/peer%201/owner',
      ),
      <String>['pairing', 'extensions']: (
        'GET',
        '/api/admin/pairing/extensions',
      ),
      <String>['pairing', 'extensions', 'add']: (
        'POST',
        '/api/admin/pairing/extensions',
      ),
      <String>[
        'pairing',
        'extensions',
        'revoke',
        'legacy-extension-1',
        '--yes',
      ]: (
        'DELETE',
        '/api/admin/pairing/extensions/legacy-extension-1',
      ),
      <String>['libraries', 'ls']: ('GET', '/api/admin/libraries'),
      <String>['libraries', 'contents']: ('GET', '/api/admin/library/contents'),
      <String>['libraries', 'contents', 'rm', 'book', 'Some Book', '--yes']: (
        'DELETE',
        '/api/admin/library/contents/books/Some%20Book',
      ),
      <String>['libraries', 'contents', 'rm', 'video', 'video/a.mkv', '--yes']:
          ('DELETE', '/api/admin/library/contents/videos/video%2Fa.mkv'),
      <String>['jobs', 'rm', 'j1', '--yes']: ('DELETE', '/api/admin/jobs/j1'),
      <String>['tasks']: ('GET', '/api/admin/tasks'),
      <String>['tasks', 'get', 't 1']: ('GET', '/api/admin/tasks/t%201'),
      <String>['downloads']: ('GET', '/api/admin/downloads'),
      <String>['downloads', 'cancel', 'd1']: (
        'POST',
        '/api/admin/downloads/d1/cancel',
      ),
      <String>['downloads', 'retry', 'd1']: (
        'POST',
        '/api/admin/downloads/d1/retry',
      ),
      <String>['downloads', 'rm', 'd1', '--yes']: (
        'DELETE',
        '/api/admin/downloads/d1',
      ),
      <String>['subscriptions', 'check']: (
        'POST',
        '/api/admin/subscriptions/check',
      ),
      <String>['subscriptions', 'check', 's1']: (
        'POST',
        '/api/admin/subscriptions/s1/check',
      ),
      <String>['subscriptions', 'rm', 's1', '--yes']: (
        'DELETE',
        '/api/admin/subscriptions/s1',
      ),
      <String>['models']: ('GET', '/api/admin/models'),
      <String>['settings']: ('GET', '/api/admin/settings'),
      <String>['word-audio', 'get']: ('GET', '/api/admin/word-audio'),
      <String>['resource-indexers', 'get']: (
        'GET',
        '/api/admin/resource-indexers',
      ),
      <String>['anki', 'sync']: ('POST', '/api/admin/anki/sync'),
      <String>['profiles', 'share', '3']: (
        'POST',
        '/api/admin/profiles/3/share',
      ),
      <String>['p2p']: ('GET', '/api/admin/p2p'),
    };
    cases.forEach((List<String> args, (String, String) expected) {
      test(args.join(' '), () async {
        expect(await ctl(args), 0, reason: err.toString());
        expect(admin.seen, hasLength(1));
        expect(admin.seen.single.method, expected.$1);
        // Uri.path 保留百分号编码：id 里的空格必须编码成 %20 而不是拆路径。
        expect(admin.seen.single.path, expected.$2);
        expect(admin.seen.single.auth, 'Bearer secret-token=');
      });
    });

    test('libraries add 带上 kind / id', () async {
      expect(
        await ctl(<String>[
          'libraries',
          'add',
          '/srv/books',
          '--kind',
          'book',
          '--id',
          'b1',
        ]),
        0,
      );
      expect(admin.seen.single.body, <String, Object?>{
        'path': '/srv/books',
        'kind': 'book',
        'id': 'b1',
      });
    });

    test('libraries add 给 --url 连远端：相对路径报用法、不发请求；别的系统的绝对路径原样发出', () async {
      for (final String path in <String>['./Videos', 'Videos', '..']) {
        expect(await ctl(<String>['lib', 'add', path]), 64, reason: path);
      }
      expect(admin.seen, isEmpty);
      for (final String path in <String>[r'D:\Media\Anime', '/mnt/media']) {
        expect(await ctl(<String>['lib', 'add', path]), 0, reason: path);
        expect((admin.seen.last.body! as Map)['path'], path);
      }
    });

    test('libraries contents rm 只收 book / video，其它种类报用法', () async {
      expect(
        await ctl(<String>['libraries', 'contents', 'rm', 'game', 'x']),
        64,
      );
      expect(await ctl(<String>['libraries', 'contents', 'rm', 'book']), 64);
      expect(admin.seen, isEmpty);
    });

    test('libraries rm --purge 走 query', () async {
      expect(
        await ctl(<String>['libraries', 'rm', 'lib1', '--purge', '--yes']),
        0,
      );
      expect(admin.seen.single.query, <String, String>{'purge': 'true'});
    });

    test('不可撤销的删除要 --yes，确认随声明的表态参数发出；没给就不发请求', () async {
      for (final List<String> args in <List<String>>[
        <String>['jobs', 'rm', 'j1'],
        <String>['downloads', 'rm', 'd1'],
        <String>['subscriptions', 'rm', 's1'],
      ]) {
        expect(await ctl(args), 64, reason: args.join(' '));
        expect('$err', contains('--yes'));
        expect(admin.seen, isEmpty);
        expect(await ctl(<String>[...args, '--yes']), 0, reason: '$err');
        expect(admin.seen.single.query, <String, String>{'confirm': 'true'});
        admin.seen.clear();
      }
    });

    test('端点声明不可逆的删除：没给 --yes 退 64、不发请求', () async {
      for (final List<String> args in <List<String>>[
        <String>['pairing', 'revoke', 'p1'],
        <String>['pairing', 'extensions', 'revoke', 'e1'],
        <String>['libraries', 'rm', 'lib1', '--purge'],
        <String>['libraries', 'contents', 'rm', 'book', 'b'],
        <String>['backup', 'rm', 'b.zip'],
        <String>['profiles', 'rm', '2'],
        <String>['videos', 'rm', 'v1'],
        <String>['anki', 'logout', '--discard-unsynced'],
        <String>['raw', 'DELETE', '/api/admin/profiles/2'],
        <String>['host', 'DELETE', 'library/videos/v1'],
      ]) {
        expect(await ctl(args), 64, reason: args.join(' '));
        expect('$err', contains('--yes'));
        expect(admin.seen, isEmpty, reason: args.join(' '));
      }
      expect(await ctl(<String>['libraries', 'rm', 'lib1']), 0);
      expect(await ctl(<String>['anki', 'logout']), 0);
    });

    test('scan 的 prune 三态：不给就不发，给了按值发', () async {
      await ctl(<String>['scan']);
      await ctl(<String>['scan', '--no-prune']);
      await ctl(<String>['scan', '--prune']);
      expect(admin.seen.map((_Seen s) => s.body).toList(), <Object?>[
        null,
        <String, Object?>{'prune': false},
        <String, Object?>{'prune': true},
      ]);
    });

    test('downloads add 要求 --title', () async {
      expect(await ctl(<String>['downloads', 'add', 'magnet:?xt=x']), 64);
      expect(admin.seen, isEmpty);
      expect(
        await ctl(<String>[
          'downloads',
          'add',
          'magnet:?xt=x',
          '--title',
          'T',
          '--media-kind',
          'tv',
        ]),
        0,
      );
      expect(admin.seen.single.body, <String, Object?>{
        'magnet': 'magnet:?xt=x',
        'title': 'T',
        'mediaKind': 'tv',
      });
    });

    test('subscriptions enable / disable', () async {
      await ctl(<String>['subscriptions', 'enable', 's1']);
      await ctl(<String>['subscriptions', 'disable', 's1']);
      expect(admin.seen.map((_Seen s) => s.path).toSet(), <String>{
        '/api/admin/subscriptions/s1/enable',
      });
      expect(admin.seen.map((_Seen s) => s.body).toList(), <Object?>[
        <String, Object?>{'enabled': true},
        <String, Object?>{'enabled': false},
      ]);
    });

    test('settings set 传 JSON 对象；非法 JSON 不发请求', () async {
      expect(await ctl(<String>['settings', 'set', '{"deviceName":"nas"}']), 0);
      expect(admin.seen.single.method, 'PUT');
      expect(admin.seen.single.body, <String, Object?>{'deviceName': 'nas'});
      expect(await ctl(<String>['settings', 'set', '[1]']), 64);
      expect(await ctl(<String>['settings', 'set', '{oops']), 64);
      expect(admin.seen, hasLength(1));
    });

    test('raw 只放行 /api/admin/ 下的路径', () async {
      expect(await ctl(<String>['raw', 'get', '/api/admin/jobs?x=1']), 0);
      expect(admin.seen.single.method, 'GET');
      expect(admin.seen.single.path, '/api/admin/jobs');
      expect(admin.seen.single.query, <String, String>{'x': '1'});
      expect(await ctl(<String>['raw', 'GET', '/api/sync/books']), 64);
      expect(admin.seen, hasLength(1));
    });

    test('短别名与规范名走同一个接口', () async {
      await ctl(<String>['lib']);
      await ctl(<String>['dl', 'rm', 'd1', '--yes']);
      await ctl(<String>['sub']);
      await ctl(<String>['pair', 'revoke', 'p1', '--yes']);
      await ctl(<String>['indexers']);
      await ctl(<String>['config', 'get']);
      await ctl(<String>['profile', 'rm', '2', '--yes']);
      expect(
        admin.seen.map((_Seen s) => '${s.method} ${s.path}').toList(),
        <String>[
          'GET /api/admin/libraries',
          'DELETE /api/admin/downloads/d1',
          'GET /api/admin/subscriptions',
          'DELETE /api/admin/pairing/peers/p1',
          'GET /api/admin/resource-indexers',
          'GET /api/admin/settings',
          'DELETE /api/admin/profiles/2',
        ],
      );
    });

    test('anki login 的密码只经 readSecret，不经 argv', () async {
      secret = null;
      expect(await ctl(<String>['anki', 'login', '--user', 'me']), 64);
      expect(admin.seen, isEmpty, reason: '没有密码不得发请求');
      secret = 'pw';
      expect(
        await ctl(<String>[
          'anki',
          'login',
          '--user',
          'me',
          '--endpoint',
          'https://sync.local',
        ]),
        0,
      );
      expect(admin.seen.single.path, '/api/admin/anki/login');
      expect(admin.seen.single.body, <String, Object?>{
        'username': 'me',
        'password': 'pw',
        'endpoint': 'https://sync.local',
      });
    });

    test('anki logout / landing / config', () async {
      await ctl(<String>['anki', 'logout', '--discard-unsynced', '--yes']);
      await ctl(<String>['anki', 'landing', 'off']);
      await ctl(<String>['anki', 'config', '{"deck":"Mining"}']);
      expect(
        admin.seen.map((_Seen s) => '${s.method} ${s.path}').toList(),
        <String>[
          'POST /api/admin/anki/logout',
          'POST /api/admin/anki/landing',
          'PUT /api/admin/anki/settings',
        ],
      );
      expect(admin.seen.map((_Seen s) => s.body).toList(), <Object?>[
        <String, Object?>{'discardUnsynced': true},
        <String, Object?>{'enabled': false},
        <String, Object?>{'deck': 'Mining'},
      ]);
      expect(await ctl(<String>['anki', 'landing', 'maybe']), 64);
    });

    test('anki external：地址走选项，密钥只经 readSecret', () async {
      secret = null;
      expect(await ctl(<String>['anki', 'external', 'on', '--with-key']), 64);
      expect(admin.seen, isEmpty);
      secret = 'k';
      await ctl(<String>[
        'anki',
        'external',
        'on',
        '--address',
        'http://pc:8765',
        '--with-key',
      ]);
      await ctl(<String>['anki', 'external', 'off']);
      expect(
        admin.seen.map((_Seen s) => '${s.method} ${s.path}').toSet(),
        <String>{'PUT /api/admin/anki/external'},
      );
      expect(admin.seen.map((_Seen s) => s.body).toList(), <Object?>[
        <String, Object?>{
          'enabled': true,
          'url': 'http://pc:8765',
          'apiKey': 'k',
        },
        <String, Object?>{'enabled': false},
      ]);
    });

    test('srs：状态 / 选 profile / 同步 / AnkiConnect', () async {
      const String uid = '01928c3e-0000-7000-8000-00000000a0a0';
      await ctl(<String>['srs']);
      await ctl(<String>['srs', 'profiles']);
      await ctl(<String>['srs', 'add', uid]);
      await ctl(<String>['srs', 'remove', uid]);
      await ctl(<String>['srs', 'default', uid]);
      await ctl(<String>['srs', 'off']);
      await ctl(<String>['srs', 'sync']);
      await ctl(<String>['srs', 'sync', uid]);
      await ctl(<String>['srs', 'ankiconnect', 'on']);
      await ctl(<String>['srs', 'config', '{"rolloverHour":5}']);
      expect(
        admin.seen.map((_Seen s) => '${s.method} ${s.path}').toList(),
        <String>[
          'GET /api/admin/srs',
          'GET /api/admin/srs/profiles',
          'PUT /api/admin/srs',
          'PUT /api/admin/srs',
          'PUT /api/admin/srs',
          'PUT /api/admin/srs',
          'POST /api/admin/srs/sync',
          'POST /api/admin/srs/sync',
          'PUT /api/admin/srs',
          'PUT /api/admin/srs',
        ],
      );
      expect(admin.seen.skip(2).map((_Seen s) => s.body).toList(), <Object?>[
        <String, Object?>{
          'addProfiles': <Object?>[uid],
        },
        <String, Object?>{
          'removeProfiles': <Object?>[uid],
        },
        <String, Object?>{'defaultProfile': uid},
        <String, Object?>{'profiles': <Object?>[]},
        null,
        <String, Object?>{'profile': uid},
        <String, Object?>{
          'ankiConnect': <String, Object?>{'enabled': true},
        },
        <String, Object?>{'rolloverHour': 5},
      ]);
      expect(await ctl(<String>['srs', 'add']), 64);
      expect(await ctl(<String>['srs', 'ankiconnect', 'maybe']), 64);
    });

    test('srs：列出 / 信任 / 拒绝待确认的复习同步设备', () async {
      const String uid = '01928c3e-0000-7000-8000-00000000a0a0';
      const String dev = '01928c3e-0000-7000-8000-00000000d0d0';
      await ctl(<String>['srs', 'devices']);
      await ctl(<String>['srs', 'devices', uid]);
      await ctl(<String>['srs', 'trust', dev]);
      await ctl(<String>['srs', 'reject', dev, uid]);
      expect(
        admin.seen.map((_Seen s) => '${s.method} ${s.path}').toList(),
        <String>[
          'GET /api/admin/srs/devices',
          'GET /api/admin/srs/devices',
          'POST /api/admin/srs/devices/trust',
          'POST /api/admin/srs/devices/trust',
        ],
      );
      expect(admin.seen[0].query, isEmpty);
      expect(admin.seen[1].query, <String, String>{'profile': uid});
      expect(admin.seen.skip(2).map((_Seen s) => s.body).toList(), <Object?>[
        <String, Object?>{'device': dev, 'trust': true},
        <String, Object?>{'device': dev, 'trust': false, 'profile': uid},
      ]);
      expect(await ctl(<String>['srs', 'trust']), 64);
      expect(await ctl(<String>['srs', 'reject']), 64);
    });

    test('srs migration：状态 / 开始 / 叫停（G10-3）', () async {
      await ctl(<String>['srs', 'migration']);
      await ctl(<String>['srs', 'migration', 'status']);
      await ctl(<String>['srs', 'migration', 'start']);
      await ctl(<String>['srs', 'migration', 'cancel']);
      expect(
        admin.seen.map((_Seen s) => '${s.method} ${s.path}').toList(),
        <String>[
          'GET /api/admin/srs/migration',
          'GET /api/admin/srs/migration',
          'POST /api/admin/srs/migration/start',
          'POST /api/admin/srs/migration/cancel',
        ],
      );
      expect(await ctl(<String>['srs', 'migration', 'nope']), 64);
    });

    test('srs 内容命令按 profile 路由，批量写直接请求服务器且保留原文空白', () async {
      expect(
        await ctl(<String>[
          'srs',
          'notes',
          '魚',
          '--field',
          'Term',
          '--srs-profile',
          ' ja ',
          '--deck',
          'JP',
          '--limit',
          '05',
          '--offset',
          '2',
          '--cards',
        ]),
        0,
      );
      expect(admin.seen.single.query, <String, String>{
        'q': '魚',
        'field': 'Term',
        'profile': 'ja',
        'deck': 'JP',
        // 两端同一套校验：整数选项先校验再规整后发出。
        'limit': '5',
        'offset': '2',
        'mode': 'cards',
      });
      // 查找串全空白是用法错误（与桌面端同一条校验），不发请求。
      final int sent = admin.seen.length;
      expect(
        await ctl(<String>['srs', 'find-replace', ' ', '', '-q', 'tag:N5']),
        64,
      );
      expect(admin.seen, hasLength(sent));
      expect(
        await ctl(<String>[
          'srs',
          'find-replace',
          ' a ',
          '',
          '-q',
          'tag:N5',
          '--srs-profile',
          'ja',
          '--in-field',
          'Front',
          '--ignore-case',
          '--regex',
        ]),
        0,
      );
      expect(admin.seen.last.path, '/api/admin/srs/notes/batch/find-replace');
      expect(admin.seen.last.query, isEmpty);
      expect(admin.seen.last.body, <String, Object?>{
        'profile': 'ja',
        'q': 'tag:N5',
        'find': ' a ',
        'replace': '',
        'targetField': 'Front',
        'regex': true,
        'caseSensitive': false,
      });
      expect(
        await ctl(<String>[
          'srs',
          'conflict-keep',
          'a/b',
          '-y',
          '--srs-profile',
          'zh',
        ]),
        0,
      );
      expect(admin.seen.last.path, '/api/admin/srs/conflicts/held/a%2Fb/keep');
      expect(admin.seen.last.body, <String, Object?>{
        'profile': 'zh',
        'confirm': true,
      });
    });

    test('srs 帮助和错误随语言切换，错误和桌面专属命令不发请求', () async {
      final String previous = outputLanguage;
      addTearDown(() {
        outputLanguage = previous;
      });
      for (final String language in <String>['zh', 'en']) {
        outputLanguage = language;
        err.clear();
        expect(await ctl(<String>['srs', 'help']), 64);
        expect(
          '$err',
          contains(
            language == 'zh'
                ? 'find-replace <查找> <替换为>'
                : 'find-replace <find> <replace>',
          ),
        );
        expect('$err', contains('--query'));
        expect('$err', contains('--srs-profile'));
        expect('$err', contains('retained delete --yes'));
        expect('$err', isNot(contains('import-mined')));
        err.clear();
        expect(await ctl(<String>['srs', 'notes', '--offset=-1']), 64);
        expect('$err', contains(language == 'zh' ? '不能为负' : 'non-negative'));
      }
      expect(await ctl(<String>['srs', 'import-mined', '--yes']), 64);
      expect(await ctl(<String>['srs', 'retained-delete', '--yes']), 64);
      expect(admin.seen, isEmpty);
    });

    test('srs retained：状态 / 删除要 --yes 才发、带 confirm（第六波服务端收尾）', () async {
      admin.nextBody = const <String, Object?>{
        'copy': 'sealed',
        'bytes': 4096,
        'dueAtMs': null,
        'error': null,
      };
      expect(await ctl(<String>['srs', 'retained']), 0);
      expect(
        await ctl(<String>['srs', 'retained', 'status', '--srs-profile', 'ja']),
        0,
      );
      expect(admin.seen.last.query, isEmpty);
      expect('$out', contains('4096'));
      // 没有 --yes：用法错误，不发请求。
      expect(await ctl(<String>['srs', 'retained', 'delete']), 64);
      expect(await ctl(<String>['srs', 'retained', 'nope']), 64);
      admin.nextBody = const <String, Object?>{
        'deleted': true,
        'freedBytes': 4096,
        'reason': null,
      };
      expect(
        await ctl(<String>[
          'srs',
          'retained',
          'delete',
          '--yes',
          '--srs-profile',
          'ja',
        ]),
        0,
      );
      expect(
        admin.seen.map((_Seen s) => '${s.method} ${s.path}').toList(),
        <String>[
          'GET /api/admin/srs/retained',
          'GET /api/admin/srs/retained',
          'POST /api/admin/srs/retained/delete',
        ],
      );
      expect(admin.seen.last.body, <String, Object?>{'confirm': true});
    });

    test('progress-only：列出 / 删除要 --yes 才发，kind 与 key 都编码进路径', () async {
      admin.nextBody = const <String, Object?>{
        'supported': true,
        'count': 2,
        'limit': 20000,
        'records': <Object?>[
          <String, Object?>{
            'kind': 'video',
            'key': 'video/ep01',
            'updatedAtMs': 1700000000000,
            'createdAtMs': 1690000000000,
            'positionMs': 3723000,
          },
          <String, Object?>{
            'kind': 'book',
            'key': '吾輩 上',
            'updatedAtMs': 1690000000000,
            'createdAtMs': 1690000000000,
            'sectionIndex': 3,
            'normCharOffset': 1200,
          },
          <String, Object?>{
            'kind': 'manga_chapters',
            'key': 'mihon-abc',
            'title': '作品 A',
            'updatedAtMs': 1690000000000,
            'createdAtMs': 1690000000000,
            'chapterCount': 3,
            'readChapterCount': 1,
          },
        ],
      };
      expect(await ctl(<String>['progress-only']), 0, reason: '$err');
      expect('$out', contains('2 / 20000'));
      expect('$out', contains('video/ep01  1:02:03'));
      expect('$out', contains('吾輩 上  §4 +1200'));
      expect('$out', contains('manga_chapters  mihon-abc  「作品 A」  3 '));
      // 没有 --yes / 缺 key：用法错误，不发请求。
      expect(
        await ctl(<String>['progress-only', 'rm', 'video', 'video/ep01']),
        64,
      );
      expect(await ctl(<String>['progress-only', 'rm', 'video', '--yes']), 64);
      expect(await ctl(<String>['progress-only', 'nope']), 64);
      admin.nextBody = const <String, Object?>{'ok': true};
      expect(
        await ctl(<String>[
          'progress-only',
          'rm',
          'video',
          'video/ep01',
          '--yes',
        ]),
        0,
      );
      expect(
        admin.seen.map((_Seen s) => '${s.method} ${s.path}').toList(),
        <String>[
          'GET /api/admin/progress-only',
          'DELETE /api/admin/progress-only/video/video%2Fep01',
        ],
      );
    });

    test('progress-only 位置格式：书节序号从 1 数，媒体不足一小时 m:ss', () {
      expect(
        progressOnlyPositionText(<String, Object?>{
          'kind': 'book',
          'sectionIndex': 0,
          'normCharOffset': 0,
        }),
        '§1 +0',
      );
      expect(
        progressOnlyPositionText(<String, Object?>{
          'kind': 'audiobook',
          'positionMs': 61000,
        }),
        '1:01',
      );
      expect(progressOnlyPositionText(<String, Object?>{'kind': 'video'}), '-');
      final String manga = progressOnlyPositionText(<String, Object?>{
        'kind': 'manga_chapters',
        'chapterCount': 12,
        'readChapterCount': 9,
      });
      expect(manga, anyOf('12 章 · 已读 9', '12 ch · 9 read'));
    });

    test('未知动作 / 空动作 = 用法错误，不发请求', () async {
      expect(await ctl(<String>[]), 64);
      expect(await ctl(<String>['nope']), 64);
      expect(await ctl(<String>['jobs', 'rm']), 64);
      expect(await ctl(<String>['tasks', 'get']), 64);
      expect(admin.seen, isEmpty);
    });

    test('多给的、空的位置参数 = 用法错误，不发请求（BUG-6840）', () async {
      for (final List<String> args in <List<String>>[
        <String>['pairing', 'revoke', 'phone', 'tablet', '--yes'],
        <String>['pairing', 'revoke', '', '--yes'],
        <String>['downloads', 'rm', '12', '13', '14', '--yes'],
        <String>['backup', 'rm', ' ', '--yes'],
        <String>['raw', 'DELETE', '/api/admin/x', '', '--yes'],
        <String>['srs', 'rebuild-discard', '', '--yes'],
        <String>['status', 'x'],
        // 多请求命令：在连接之前拦下。
        <String>['logs', '-f', 'x'],
        <String>['jobs', 'get', 'j1', 'j2'],
        <String>['jobs', 'result', 'j1', 'out.srt', 'x'],
        <String>['downloads', 'add', 'm', 'n', '--title', 't'],
        <String>[
          'downloads',
          'add',
          '--torrent',
          'x.torrent',
          'y',
          '--list-files',
        ],
      ]) {
        expect(await ctl(args), 64, reason: '$args');
      }
      expect(admin.seen, isEmpty);
    });
  });

  group('输出与退出码', () {
    test('列表渲染成一行一条', () async {
      admin.nextBody = <String, Object?>{
        'libraries': <Object?>[
          <String, Object?>{
            'id': 'lib1',
            'kind': 'video',
            'path': '/srv/video',
          },
        ],
      };
      expect(await ctl(<String>['libraries']), 0);
      expect(out.toString(), contains('lib1  [video]  /srv/video'));
    });

    test('pairing extensions add：名字进 body，token 单独一行；列表给出连不上的原因', () async {
      admin.nextBody = <String, Object?>{
        'id': 'legacy-extension-1',
        'name': 'Chrome',
        'createdAtMs': 1,
        'token': 'one-time-token',
      };
      expect(
        await ctl(<String>['pairing', 'extensions', 'add', 'Chrome']),
        0,
        reason: '$err',
      );
      expect(admin.seen.single.body, <String, Object?>{'name': 'Chrome'});
      final List<String> lines = const LineSplitter().convert('$out');
      expect(lines.first, 'one-time-token');
      expect(lines[1], contains('legacy-extension-1'));
      // 只给 token 不给地址就连不上：说去哪看。
      expect(lines[2], contains('ctl pairing extensions'));

      out.clear();
      admin.nextBody = <String, Object?>{
        'tokens': <Object?>[
          <String, Object?>{
            'id': 'legacy-extension-1',
            'name': 'Chrome',
            'createdAtMs': 1,
          },
        ],
        'connection': <String, Object?>{
          'running': true,
          'tls': true,
          'publicUrls': <Object?>[],
        },
      };
      expect(await ctl(<String>['pairing', 'extensions']), 0);
      expect('$out', contains('legacy-extension-1'));
      final RegExp selfSigned = RegExp('自签证书|self-signed');
      expect('$out', contains(selfSigned));
      out.clear();
      admin.nextBody = <String, Object?>{
        'tokens': <Object?>[],
        'connection': <String, Object?>{
          'running': true,
          'tls': true,
          'publicUrls': <Object?>['https://nas.example.com'],
        },
      };
      expect(await ctl(<String>['pairing', 'extensions']), 0);
      expect('$out', contains('https://nas.example.com'));
      expect('$out', isNot(contains(selfSigned)));
    });

    test('pairing extensions：没在跑 / 只听本机 / 明文 / 用不了的公网地址 / 卡片去哪都说', () async {
      Future<String> show(
        Map<String, Object?> connection, {
        Map<String, Object?>? mining,
      }) async {
        out.clear();
        admin.nextBody = <String, Object?>{
          'tokens': <Object?>[],
          'connection': <String, Object?>{
            'running': true,
            'tls': false,
            'loopbackOnly': false,
            'port': 38765,
            'inContainer': false,
            'publicUrls': <Object?>[],
            'ignoredUrls': <Object?>[],
            ...connection,
          },
          'mining': mining,
        };
        expect(await ctl(<String>['pairing', 'extensions']), 0, reason: '$err');
        return '$out';
      }

      final RegExp notRunning = RegExp('没在运行|is not running');
      final RegExp localOnly = RegExp('只监听本机|only listens on this machine');
      final String down = await show(<String, Object?>{'running': false});
      expect(down, contains(notRunning));
      expect(down, isNot(contains('http://')));

      final String plain = await show(<String, Object?>{});
      expect(plain, contains(RegExp(r'http://<[^>]+>:38765')));
      expect(plain, contains(RegExp('不加密|not encrypted')));
      expect(plain, isNot(contains(localOnly)));
      expect(plain, isNot(contains(notRunning)));

      final String local = await show(<String, Object?>{'loopbackOnly': true});
      expect(local, contains('http://127.0.0.1:38765'));
      expect(local, contains(localOnly));

      expect(
        await show(<String, Object?>{'inContainer': true}),
        contains('FUSHI_SYNC_PORT'),
      );
      final String ignored = await show(<String, Object?>{
        'tls': true,
        'ignoredUrls': <Object?>[
          <String, Object?>{
            'url': 'https://example.com/fushi',
            'reason': 'path',
          },
        ],
      });
      expect(ignored, contains('https://example.com/fushi'));
      expect(ignored, contains(RegExp('不带路径|without a path')));

      for (final (String? kind, bool ready, RegExp says)
          in <(String?, bool, RegExp)>[
            ('anki', true, RegExp('桌面 Anki|desktop Anki')),
            ('anki', false, RegExp('还没登录|not signed in')),
            ('review', true, RegExp('Fushi 复习|Fushi review')),
            ('review', false, RegExp('正在升级|being upgraded')),
            (null, false, RegExp('没有地方放|nowhere to go')),
          ]) {
        final String text = await show(
          <String, Object?>{},
          mining: <String, Object?>{'destination': kind, 'ready': ready},
        );
        expect(text, contains(says), reason: '$kind $ready');
        final List<String> lines = const LineSplitter().convert(text.trim());
        expect(lines.last.startsWith('!'), !ready, reason: '$kind $ready');
      }
    });

    test('布尔状态渲染成词', () async {
      admin.nextBody = <String, Object?>{
        'asr': <Object?>[
          <String, Object?>{'tag': 'ja', 'name': '日本語', 'ready': false},
        ],
        'ocrModels': <Object?>[
          <String, Object?>{
            'key': 'manga_ocr',
            'name': 'manga-ocr',
            'ready': true,
          },
        ],
      };
      expect(await ctl(<String>['models']), 0);
      expect(out.toString(), contains('ja  [missing]  日本語'));
      expect(out.toString(), contains('manga_ocr  [ready]  manga-ocr'));
    });

    test('--json 原样输出', () async {
      admin.nextBody = <String, Object?>{'deviceName': 'nas', 'videos': 3};
      expect(await ctl(<String>['status', '--json']), 0);
      expect(jsonDecode(out.toString()), <String, Object?>{
        'deviceName': 'nas',
        'videos': 3,
      });
    });

    test('ok:false → 1', () async {
      admin.nextBody = <String, Object?>{'ok': false};
      expect(await ctl(<String>['pairing', 'revoke', 'ghost', '--yes']), 1);
    });

    test('4xx 透出服务端 error，401 → 77', () async {
      admin
        ..nextStatus = 400
        ..nextBody = <String, Object?>{'error': 'magnet and title required'};
      expect(await ctl(<String>['downloads', 'add', 'm', '--title', 't']), 1);
      expect(err.toString(), contains('magnet and title required'));
      admin.nextStatus = 401;
      expect(await ctl(<String>['status']), 77);
      admin.nextStatus = 409;
      expect(await ctl(<String>['anki', 'logout']), 75);
    });

    test('连不上 → 69', () async {
      await admin.close();
      expect(await ctl(<String>['status']), 69);
      expect(err.toString(), contains('Cannot connect to'));
    });
  });

  group('AdminClient.fromConfig', () {
    ServerConfig config({
      String bind = '0.0.0.0',
      int port = 38780,
      bool tls = false,
      String? token = 't',
    }) => ServerConfig.defaults(
      dataDir: Directory.systemTemp.path,
    ).copyWith(adminBind: bind, adminPort: port, tls: tls, adminToken: token);

    test('通配 bind 换成回环地址', () async {
      final AdminClient c = await AdminClient.fromConfig(config());
      expect(c.baseUri.toString(), 'http://127.0.0.1:38780');
      c.close();
      expect(adminLoopbackHost('::'), '::1');
      expect(adminLoopbackHost('192.168.1.5'), '192.168.1.5');
    });

    test('--url / --token 覆盖配置', () async {
      final AdminClient c = await AdminClient.fromConfig(
        config(),
        url: 'http://nas:9000',
        token: 'override',
      );
      expect(c.baseUri.toString(), 'http://nas:9000');
      expect(c.token, 'override');
      c.close();
    });

    test('admin 端口关闭 / 无 token / tls 无证书时明确报错', () async {
      await expectLater(
        AdminClient.fromConfig(config(port: 0)),
        throwsA(isA<AdminApiException>()),
      );
      await expectLater(
        AdminClient.fromConfig(config(token: null)),
        throwsA(isA<AdminApiException>()),
      );
      final Directory empty = await Directory.systemTemp.createTemp(
        'fushi_ctl_',
      );
      addTearDown(() => empty.delete(recursive: true));
      await expectLater(
        AdminClient.fromConfig(
          ServerConfig.defaults(
            dataDir: empty.path,
          ).copyWith(tls: true, adminToken: 't'),
        ),
        throwsA(
          isA<AdminApiException>().having(
            (AdminApiException e) => e.message,
            'message',
            contains('TLS certificate'),
          ),
        ),
      );
    });
  });

  test('主 CLI 入口把 ctl 接到配置里的 admin 端口', () async {
    final Directory dir = await Directory.systemTemp.createTemp(
      'fushi_ctl_cli_',
    );
    addTearDown(() => dir.delete(recursive: true));
    final File configFile = File('${dir.path}/fushi_server.yaml');
    await ServerConfig.defaults(dataDir: '${dir.path}/data')
        .copyWith(
          adminBind: '127.0.0.1',
          adminPort: admin.port,
          adminToken: 'cfg-token',
          tls: false,
        )
        .save(configFile);
    admin.nextBody = <String, Object?>{'jobs': <Object?>[]};
    expect(
      await runFushiServerCli(<String>['-c', configFile.path, 'ctl', 'jobs']),
      0,
    );
    expect(admin.seen.single.path, '/api/admin/jobs');
    expect(admin.seen.single.auth, 'Bearer cfg-token');
    // 不经 _withRuntime：ctl 不得建数据目录 / 开数据库。
    expect(Directory('${dir.path}/data').existsSync(), isFalse);
  });

  test('连本机（地址取自配置）：libraries add 的相对路径按当前目录补全（BUG-6850）', () async {
    final Directory dir = await Directory.systemTemp.createTemp(
      'fushi_ctl_lib_',
    );
    addTearDown(() => dir.delete(recursive: true));
    final File configFile = File(p.join(dir.path, 'fushi_server.yaml'));
    await ServerConfig.defaults(dataDir: p.join(dir.path, 'data'))
        .copyWith(
          adminBind: '127.0.0.1',
          adminPort: admin.port,
          adminToken: 'cfg-token',
          tls: false,
        )
        .save(configFile);
    admin.nextBody = <String, Object?>{'libraries': <Object?>[]};
    Future<int> add(String path, [List<String> flags = const <String>[]]) =>
        runFushiServerCli(<String>[
          '-c',
          configFile.path,
          'ctl',
          ...flags,
          'lib',
          'add',
          path,
        ]);
    // 目录名里可以有冒号，不当成带 scheme 的地址。
    for (final String path in <String>['./Videos', 'Anime: Season 1', '..']) {
      expect(await add(path), 0);
      expect(
        (admin.seen.last.body! as Map)['path'],
        p.normalize(p.join(p.current, path)),
      );
    }
    admin.seen.clear();
    expect(await add('./Videos', <String>['--url', '${admin.uri}']), 64);
    expect(admin.seen, isEmpty);
  });

  group('经互联代理的动作', () {
    final Map<List<String>, (String, String)> cases =
        <List<String>, (String, String)>{
          <String>['books']: ('GET', '/api/admin/host/library/books'),
          <String>['books', 'progress', 'k 1']: (
            'GET',
            '/api/admin/host/library/books/k%201/progress',
          ),
          <String>['videos', 'rm', 'v1', '--yes']: (
            'DELETE',
            '/api/admin/host/library/videos/v1',
          ),
          <String>['videos', 'playback', 'v1']: (
            'GET',
            '/api/admin/host/library/videos/v1/playback',
          ),
          <String>['audiobooks', 'delay', 'a1']: (
            'GET',
            '/api/admin/host/library/audiobooks/a1/delay',
          ),
          <String>['manga', 'manifest', 'm1']: (
            'GET',
            '/api/admin/host/library/manga/m1/manifest',
          ),
          <String>['dict']: ('GET', '/api/admin/host/library/dictionaries'),
          <String>['metadata']: ('GET', '/api/admin/host/library/metadata'),
          <String>['activity']: ('GET', '/api/admin/host/library/activity'),
          <String>['tombstones']: ('GET', '/api/admin/host/tombstones'),
          <String>['scrape', 'pending']: ('GET', '/api/admin/scrape/pending'),
          <String>['scrape', 'sweep']: ('POST', '/api/admin/scrape/sweep'),
          <String>['scrape', 'ai-identify', 'book:u1']: (
            'POST',
            '/api/admin/scrape/ai-identify',
          ),
          <String>['assistant', 'stop', 's1']: (
            'DELETE',
            '/api/admin/host/assistant/sessions/s1',
          ),
          <String>['host', 'get', '/api/library/tags']: (
            'GET',
            '/api/admin/host/library/tags',
          ),
        };
    cases.forEach((List<String> args, (String, String) expected) {
      test(args.join(' '), () async {
        expect(await ctl(args), 0, reason: err.toString());
        expect(
          '${admin.seen.single.method} ${admin.seen.single.path}',
          '${expected.$1} ${expected.$2}',
        );
      });
    });

    test('--set 把读变成写', () async {
      expect(
        await ctl(<String>[
          'videos',
          'position',
          'v1',
          '--set',
          '{"positionMs":5}',
        ]),
        0,
      );
      expect(admin.seen.single.method, 'PUT');
      expect(admin.seen.single.body, <String, Object?>{'positionMs': 5});
    });

    test('scrape search / identify 的作品键与 lookup', () async {
      expect(await ctl(<String>['scrape', 'search', 'uid1', '-q', '葬送']), 0);
      expect(admin.seen.last.body, <String, Object?>{
        'key': <String, Object?>{'bookUid': 'uid1'},
        'query': '葬送',
      });
      expect(
        await ctl(<String>[
          'scrape',
          'identify',
          '--collection',
          'Frieren',
          '--collection-type',
          'series', //
          '--provider', 'anidb', '--external-id', '17617',
        ]),
        0,
      );
      expect(admin.seen.last.path, '/api/admin/host/library/metadata/scrape');
      expect(admin.seen.last.body, <String, Object?>{
        'key': <String, Object?>{
          'collection': <String, Object?>{
            'name': 'Frieren',
            'collectionType': 'series',
          },
        },
        'lookup': <String, Object?>{
          'provider': 'anidb',
          'externalId': '17617',
          'mediaKind': 'tv',
        },
      });
    });

    test('scrape 缺参数 = 64 不发请求（合集键缺 collectionType 也算缺）', () async {
      expect(await ctl(<String>['scrape', 'search', 'uid1']), 64);
      expect(
        await ctl(<String>[
          'scrape',
          'identify',
          'uid1',
          '--provider',
          'anidb',
        ]),
        64,
      );
      expect(
        await ctl(<String>['scrape', 'episode-groups', '--collection', 'X']),
        64,
      );
      expect(admin.seen, isEmpty);
    });

    test('顶层列表响应一行一条', () async {
      admin.nextBody = <Object?>[
        <String, Object?>{'id': 'b1', 'title': '本好きの下剋上'},
      ];
      expect(await ctl(<String>['books']), 0);
      expect(out.toString(), contains('b1  本好きの下剋上'));
    });
  });

  group('jobs submit asr', () {
    late Directory tmp;
    setUp(
      () async =>
          tmp = await Directory.systemTemp.createTemp('fushi_ctl_jobs_'),
    );
    tearDown(() => tmp.delete(recursive: true));

    test('创建 → 上传输入 → 启动，不等则打印 jobId', () async {
      final File audio = File('${tmp.path}/a.mp3')
        ..writeAsBytesSync(<int>[1, 2, 3]);
      admin.nextBody = <String, Object?>{'jobId': 'j9', 'state': 'pending'};
      expect(
        await ctl(<String>['jobs', 'submit', 'asr', audio.path, '-l', 'en']),
        0,
        reason: '$err',
      );
      expect(
        admin.seen.map((_Seen s) => '${s.method} ${s.path}').toList(),
        <String>[
          'POST /api/admin/host/jobs',
          'PUT /api/admin/host/jobs/j9/input/audio',
          'POST /api/admin/host/jobs/j9/start',
        ],
      );
      expect(admin.seen[1].raw, <int>[1, 2, 3]);
      expect(admin.seen.first.body, <String, Object?>{
        'kind': 'asr',
        // 素材档位在本地按文件名定好再带过去（上传后的输入名没有扩展名）。
        'params': <String, Object?>{
          'language': 'en',
          'input': 'audio',
          'audioProfile': 'cleanSpeech',
        },
      });
      expect(out.toString().trim(), 'j9');
    });

    test('video_subtitle：上传视频（输入名保留原文件名）+ 选项映射到任务参数', () async {
      final File video = File('${tmp.path}/ep01.mkv')
        ..writeAsBytesSync(<int>[1, 2, 3]);
      admin.nextBody = <String, Object?>{'jobId': 'j7', 'state': 'pending'};
      expect(
        await ctl(<String>[
          'jobs', 'submit', 'video_subtitle', video.path, //
          '--no-ai',
          '--segmenter',
          'moss',
          '--moss-backend',
          'vulkan',
          '--regen-glossary',
        ]),
        0,
        reason: '$err',
      );
      expect(
        admin.seen.map((_Seen s) => '${s.method} ${s.path}').toList(),
        <String>[
          'POST /api/admin/host/jobs',
          'PUT /api/admin/host/jobs/j7/input/ep01.mkv',
          'POST /api/admin/host/jobs/j7/start',
        ],
      );
      // 视频按文件流式上传（不整读进内存），落到对端的字节与源文件逐字节一致。
      expect(admin.seen[1].raw, <int>[1, 2, 3]);
      expect(admin.seen.first.body, <String, Object?>{
        'kind': 'video_subtitle',
        'params': <String, Object?>{
          'proofread': false,
          'segmenter': 'moss',
          'mossBackend': 'vulkan',
          'suffix': 'ja',
          'regenerateGlossary': true,
          'input': 'ep01.mkv',
        },
      });
    });

    test('video_subtitle：库视频不上传；参数不合法本地就 64、不发请求', () async {
      admin.nextBody = <String, Object?>{'jobId': 'j8', 'state': 'pending'};
      expect(
        await ctl(<String>[
          'jobs',
          'submit',
          'video_subtitle',
          '--video-id',
          'v1',
        ]),
        0,
        reason: '$err',
      );
      expect(
        admin.seen.map((_Seen s) => '${s.method} ${s.path}').toList(),
        <String>[
          'POST /api/admin/host/jobs',
          'POST /api/admin/host/jobs/j8/start',
        ],
      );
      admin.seen.clear();
      expect(
        await ctl(<String>[
          'jobs',
          'submit',
          'video_subtitle',
          '--video-id',
          'v1',
          '--segmenter',
          'whisper',
        ]),
        64,
      );
      expect(await ctl(<String>['jobs', 'submit', 'video_subtitle']), 64);
      // --episode 只跟 --video-id 一起、必须是非负整数：本地就拒。
      expect(
        await ctl(<String>[
          'jobs',
          'submit',
          'video_subtitle',
          '--collection-id',
          '3',
          '--episode',
          '1',
        ]),
        64,
      );
      expect(
        await ctl(<String>[
          'jobs',
          'submit',
          'video_subtitle',
          '--video-id',
          'v1',
          '--episode=-1',
        ]),
        64,
      );
      expect(admin.seen, isEmpty);
    });

    test('video_subtitle：--episode 映射成任务参数 episode（播放列表第 N 集）', () async {
      admin.nextBody = <String, Object?>{'jobId': 'j9', 'state': 'pending'};
      expect(
        await ctl(<String>[
          'jobs',
          'submit',
          'video_subtitle',
          '--video-id',
          'v1',
          '--episode',
          '2',
        ]),
        0,
        reason: '$err',
      );
      final Map<String, Object?> params =
          (admin.seen.first.body! as Map<String, Object?>)['params']!
              as Map<String, Object?>;
      expect(params['videoId'], 'v1');
      expect(params['episode'], '2');
    });

    test(
      'video_subtitle：--disc-title / --audio-track 映射成任务参数 discTitle / audioTrack',
      () async {
        admin.nextBody = <String, Object?>{'jobId': 'j10', 'state': 'pending'};
        expect(
          await ctl(<String>[
            'jobs',
            'submit',
            'video_subtitle',
            '--video-id',
            'disc-main',
            '--disc-title',
            'BDMV/PLAYLIST/00001.a2.mpls',
            '--audio-track',
            '1',
          ]),
          0,
          reason: '$err',
        );
        final Map<String, Object?> params =
            (admin.seen.first.body! as Map<String, Object?>)['params']!
                as Map<String, Object?>;
        expect(params['videoId'], 'disc-main');
        expect(params['discTitle'], 'BDMV/PLAYLIST/00001.a2.mpls');
        expect(params['audioTrack'], '1');
        expect(params.containsKey('episode'), isFalse);
        admin.seen.clear();
        // 音轨与集可组合。
        admin.nextBody = <String, Object?>{'jobId': 'j11', 'state': 'pending'};
        expect(
          await ctl(<String>[
            'jobs',
            'submit',
            'video_subtitle',
            '--video-id',
            'v1',
            '--episode',
            '2',
            '--audio-track',
            '0',
          ]),
          0,
          reason: '$err',
        );
        final Map<String, Object?> combined =
            (admin.seen.first.body! as Map<String, Object?>)['params']!
                as Map<String, Object?>;
        expect((combined['episode'], combined['audioTrack']), ('2', '0'));
        admin.seen.clear();
        // 不合法的组合本地就 64、不发请求：--disc-title / --audio-track 只跟 --video-id，
        // --disc-title 不与 --episode 同给，--audio-track 是非负整数。
        for (final List<String> bad in <List<String>>[
          <String>['--disc-title', 'BDMV/PLAYLIST/00005.mpls'],
          <String>['--collection-id', '3', '--audio-track', '1'],
          <String>[
            '--video-id',
            'v1',
            '--episode',
            '1',
            '--disc-title',
            'BDMV/PLAYLIST/00005.mpls',
          ],
          <String>['--video-id', 'v1', '--audio-track=-1'],
          <String>['--video-id', 'v1', '--audio-track', 'x'],
        ]) {
          expect(
            await ctl(<String>['jobs', 'submit', 'video_subtitle', ...bad]),
            64,
            reason: '$bad',
          );
        }
        expect(admin.seen, isEmpty);
      },
    );

    test('音频不存在 = 66', () async {
      expect(
        await ctl(<String>['jobs', 'submit', 'asr', '${tmp.path}/none.mp3']),
        66,
      );
      expect(admin.seen, isEmpty);
    });

    test('-o：已存在没 --force 时不提交 / 不取结果；指向输入 --force 也拒绝', () async {
      final File audio = File('${tmp.path}/a.mp3')..writeAsStringSync('x');
      final File out0 = File('${tmp.path}/a.srt')..writeAsStringSync('mine');
      admin.nextBody = <String, Object?>{'jobId': 'j9', 'state': 'done'};
      for (final List<String> args in <List<String>>[
        <String>['submit', 'asr', audio.path, '-o', out0.path],
        <String>['submit', 'video_subtitle', audio.path, '-o', out0.path],
        <String>['result', 'j9', '-o', out0.path],
      ]) {
        expect(await ctl(<String>['jobs', ...args]), 1, reason: '$args');
      }
      expect(
        await ctl(<String>[
          'jobs', 'submit', 'asr', audio.path, '-o', audio.path, '--force', //
        ]),
        64,
      );
      expect(admin.seen, isEmpty);
      expect(out0.readAsStringSync(), 'mine');
      expect(
        await ctl(<String>['jobs', 'result', 'j9', '-o', out0.path, '--force']),
        0,
      );
      expect(jsonDecode(out0.readAsStringSync()), admin.nextBody);
    });

    test('--json：提交、写文件、文本结果、失败都是一个 JSON 对象（BUG-6842）', () async {
      Future<Map<String, Object?>> json(int code, List<String> args) async {
        out.clear();
        expect(await ctl(<String>['jobs', ...args, '--json']), code);
        return jsonDecode(out.toString()) as Map<String, Object?>;
      }

      final File audio = File('${tmp.path}/a.mp3')..writeAsStringSync('x');
      final String srt = '${tmp.path}/a.srt';
      admin.nextBody = <String, Object?>{'jobId': 'j9', 'state': 'done'};
      expect(await json(0, <String>['submit', 'asr', audio.path]), {
        'jobId': 'j9',
      });
      expect(await json(0, <String>['submit', 'asr', audio.path, '-o', srt]), {
        'jobId': 'j9',
        'file': srt,
      });
      final String srt2 = '${tmp.path}/b.srt';
      expect(await json(0, <String>['result', 'j9', '-o', srt2]), {
        'jobId': 'j9',
        'file': srt2,
      });
      // 结构化结果照旧原样。
      expect(await json(0, <String>['result', 'j9']), admin.nextBody);
      admin.nextBody = '1\n00:00:00,000 --> 00:00:01,000\nhi\n';
      expect(await json(0, <String>['result', 'j9']), {
        'jobId': 'j9',
        'result': admin.nextBody,
      });
      admin.nextBody = <String, Object?>{'jobId': 'j9', 'state': 'error'};
      final Map<String, Object?> failed = await json(1, <String>[
        'submit', 'asr', audio.path, '--wait', //
      ]);
      expect(failed['ok'], isFalse);
      expect('${failed['error']}', startsWith('Job error'));
    });

    test('jobs ls / rm 仍走 admin 自己的接口', () async {
      await ctl(<String>['jobs']);
      await ctl(<String>['jobs', 'rm', 'j1', '--yes']);
      expect(admin.seen.map((_Seen s) => s.path).toList(), <String>[
        '/api/admin/jobs',
        '/api/admin/jobs/j1',
      ]);
    });
  });

  group('upload', () {
    late _FakeUploadServer up;
    late AdminClient upClient;
    late Directory tmp;

    setUp(() async {
      up = await _FakeUploadServer.start();
      upClient = AdminClient(baseUri: up.uri, token: 't');
      tmp = await Directory.systemTemp.createTemp('fushi_ctl_up_');
    });

    tearDown(() async {
      upClient.close();
      await up.close();
      await tmp.delete(recursive: true);
    });

    Future<int> upload(List<String> args) => _jsonChecked(
      buildCtlParser().parse(args),
      out,
      (ArgResults command) => runCtlAction(
        upClient,
        command,
        out: out,
        err: err,
        uploadChunkBytes: 4,
      ),
    );

    test('分块上传，字节与 Content-Range 正确', () async {
      final File f = File('${tmp.path}/ep01.mkv')
        ..writeAsBytesSync(List<int>.generate(10, (int i) => i));
      expect(
        await upload(<String>[
          'upload',
          f.path,
          '--lib',
          'v',
          '--path',
          '/Season1/',
        ]),
        0,
        reason: '$err',
      );
      expect(
        up.stored['v:Season1/ep01.mkv'],
        List<int>.generate(10, (int i) => i),
      );
      expect(up.ranges, <String>[
        'bytes 0-3/10',
        'bytes 4-7/10',
        'bytes 8-9/10',
      ]);
    });

    test('断点续传：从服务端已收字节数接着传', () async {
      final File f = File('${tmp.path}/a.bin')
        ..writeAsBytesSync(List<int>.generate(10, (int i) => i));
      up.stored['v:a.bin'] = <int>[0, 1, 2, 3, 4, 5];
      expect(
        await upload(<String>['upload', f.path, '--lib', 'v']),
        0,
        reason: '$err',
      );
      expect(up.ranges, <String>['bytes 6-9/10']);
      expect(up.stored['v:a.bin'], List<int>.generate(10, (int i) => i));
    });

    test('空文件发 0-0/0；已完整的文件跳过', () async {
      final File empty = File('${tmp.path}/empty.txt')
        ..writeAsBytesSync(<int>[]);
      final File full = File('${tmp.path}/full.bin')
        ..writeAsBytesSync(<int>[1, 2]);
      up.stored['v:full.bin'] = <int>[1, 2];
      expect(
        await upload(<String>['upload', empty.path, full.path, '--lib', 'v']),
        0,
        reason: '$err',
      );
      expect(up.ranges, <String>['bytes 0-0/0']);
    });

    test('传到一半：鉴权失效 / 暂不可用保留原因码，服务端拒了这个文件才是 11；已传的都列出', () async {
      final File a = File('${tmp.path}/a.bin')..writeAsBytesSync(<int>[1]);
      final File b = File('${tmp.path}/b.bin')..writeAsBytesSync(<int>[2]);
      for (final (int status, int code) in <(int, int)>[
        (401, 77),
        (409, 75),
        (500, 11),
      ]) {
        up.stored.clear();
        up.failPath = ('b.bin', status);
        out.clear();
        expect(
          await upload(<String>[
            '--json',
            'upload',
            a.path,
            b.path,
            '--lib',
            'v',
          ]),
          code,
          reason: '$status $err',
        );
        final Map<String, Object?> json =
            jsonDecode('$out') as Map<String, Object?>;
        expect(json['exitCode'], code);
        expect(json['uploaded'], hasLength(1));
        up.failPath = ('a.bin', status);
        up.stored.clear();
        expect(
          await upload(<String>['upload', a.path, '--lib', 'v']),
          code == 11 ? 1 : code,
          reason: '一个都没传成',
        );
      }
    });

    test('缺 --lib = 64，文件不存在 = 66，都不发请求', () async {
      expect(await upload(<String>['upload', '${tmp.path}/x']), 64);
      expect(
        await upload(<String>['upload', '${tmp.path}/missing', '--lib', 'v']),
        66,
      );
      expect(up.ranges, isEmpty);
    });
  });

  group('logs --follow', () {
    test('newLogLines 只取窗口滑动后的新行', () {
      expect(newLogLines(<String>[], <String>['a', 'b']), <String>['a', 'b']);
      expect(newLogLines(<String>['a', 'b'], <String>['a', 'b', 'c']), <String>[
        'c',
      ]);
      expect(
        newLogLines(<String>['a', 'b', 'c'], <String>['b', 'c', 'd', 'e']),
        <String>['d', 'e'],
      );
      expect(newLogLines(<String>['a', 'b'], <String>['a', 'b']), isEmpty);
      expect(newLogLines(<String>['a'], <String>['x', 'y']), <String>[
        'x',
        'y',
      ]);
    });

    test('轮询时不重复打印旧行', () async {
      final List<Object?> bodies = <Object?>[
        <String, Object?>{
          'lines': <String>['l1', 'l2'],
        },
        <String, Object?>{
          'lines': <String>['l1', 'l2', 'l3'],
        },
        <String, Object?>{
          'lines': <String>['l2', 'l3', 'l4'],
        },
      ];
      int polls = 0;
      admin.nextBody = bodies[0];
      final int code = await runCtlAction(
        client,
        buildCtlParser().parse(<String>['logs', '-f']),
        out: out,
        err: err,
        followInterval: Duration.zero,
        keepFollowing: () {
          polls++;
          if (polls < bodies.length) admin.nextBody = bodies[polls];
          return polls < bodies.length;
        },
      );
      expect(code, 0);
      expect(out.toString().trim().split('\n'), <String>[
        'l1',
        'l2',
        'l3',
        'l4',
      ]);
    });
  });

  test('logs -f --json：一行一个事件，断开时最后一行是失败文档（BUG-6842）', () async {
    admin.nextBody = <String, Object?>{
      'lines': <String>['l1', 'l"2'],
    };
    int polls = 0;
    final int code = await runCtlAction(
      client,
      buildCtlParser().parse(<String>['logs', '-f', '--json']),
      out: out,
      err: err,
      followInterval: Duration.zero,
      keepFollowing: () {
        if (++polls == 2) {
          admin
            ..nextStatus = 401
            ..nextBody = <String, Object?>{'error': 'no'};
        }
        return true;
      },
    );
    expect(code, 77);
    final List<Object?> events = out
        .toString()
        .trim()
        .split('\n')
        .map(jsonDecode)
        .toList();
    expect(events.take(2), <Object?>[
      <String, Object?>{'line': 'l1'},
      <String, Object?>{'line': 'l"2'},
    ]);
    expect(events, hasLength(3));
    expect((events.last! as Map<String, Object?>)['exitCode'], 77);
  });

  group('互联模式（--interconnect：直连运行中的 Fushi app）', () {
    late AdminClient ic;
    setUp(
      () => ic = AdminClient.interconnect(
        baseUri: admin.uri,
        password: 'host-pw',
      ),
    );
    tearDown(() => ic.close());

    Future<int> ictl(List<String> args, {CtlTorrentFetcher? fetch}) =>
        _jsonChecked(
          buildCtlParser().parse(args),
          out,
          (ArgResults command) => runCtlAction(
            ic,
            command,
            out: out,
            err: err,
            fetchTorrent: fetch,
          ),
        );

    test('admin 路径翻成互联路径；fushi_server 独有的接口本地拒绝', () {
      expect(
        interconnectPathFor('/api/admin/host/library/videos/v%201'),
        '/api/library/videos/v%201',
      );
      expect(interconnectPathFor('/api/admin/downloads'), '/api/downloads');
      expect(
        interconnectPathFor('/api/admin/downloads/d1/subtitles'),
        '/api/downloads/d1/subtitles',
      );
      expect(
        () => interconnectPathFor('/api/admin/status'),
        throwsA(isA<AdminApiException>()),
      );
      expect(
        () => interconnectPathFor('/api/admin/downloadsX'),
        throwsA(isA<AdminApiException>()),
      );
    });

    final Map<List<String>, (String, String)> cases =
        <List<String>, (String, String)>{
          <String>['downloads']: ('GET', '/api/downloads'),
          <String>['dl', 'cancel', 'd1']: ('POST', '/api/downloads/d1/cancel'),
          <String>['downloads', 'retry', 'd1']: (
            'POST',
            '/api/downloads/d1/retry',
          ),
          <String>['downloads', 'rm', 'd1', '--yes']: (
            'DELETE',
            '/api/downloads/d1',
          ),
          <String>['downloads', 'subtitles', 'd1']: (
            'GET',
            '/api/downloads/d1/subtitles',
          ),
          <String>['videos']: ('GET', '/api/library/videos'),
          <String>['videos', 'rm', 'video/x', '--yes']: (
            'DELETE',
            '/api/library/videos/video%2Fx',
          ),
          <String>['videos', 'subtitle', 'clear', 'video/x']: (
            'DELETE',
            '/api/library/videos/video%2Fx/subtitle',
          ),
          <String>[
            'videos', 'subtitle', 'backfill', 'v1', '--ai-route', 'api', //
          ]: (
            'POST',
            '/api/library/videos/v1/subtitle/backfill',
          ),
        };
    cases.forEach((List<String> args, (String, String) expected) {
      test(args.join(' '), () async {
        admin.nextBody = <String, Object?>{
          'ok': true,
          'jobs': <Object?>[],
          'subtitles': <Object?>[],
        };
        expect(await ictl(args), 0, reason: err.toString());
        expect(
          '${admin.seen.single.method} ${admin.seen.single.path}',
          '${expected.$1} ${expected.$2}',
        );
        expect(
          admin.seen.single.auth,
          'Basic ${base64Encode(utf8.encode('fushi:host-pw'))}',
        );
      });
    });

    test('只有 fushi_server 才有的动作 = 64，不发请求', () async {
      expect(await ictl(<String>['status']), 64);
      expect(await ictl(<String>['libraries']), 64);
      expect(admin.seen, isEmpty);
      expect(err.toString(), contains('--interconnect'));
    });

    test('videos subtitle clear / backfill 的参数', () async {
      expect(
        await ictl(<String>[
          'videos',
          'subtitle',
          'clear',
          'v1',
          '--which',
          'all',
          '--all-sidecars',
        ]),
        0,
      );
      expect(admin.seen.last.query, <String, String>{
        'which': 'all',
        'sidecars': 'all',
      });
      expect(await ictl(<String>['videos', 'subtitle', 'clear', 'v1']), 0);
      expect(admin.seen.last.query, <String, String>{'which': 'primary'});
      expect(
        await ictl(<String>[
          'videos',
          'subtitle',
          'backfill',
          'v1',
          '--lang',
          'ja',
          '--ai-route',
          'api',
        ]),
        0,
      );
      expect(admin.seen.last.body, <String, Object?>{'language': 'ja'});
      expect(
        await ictl(<String>[
          'videos', 'subtitle', 'backfill', 'v1', '--ai-route', 'api', //
        ]),
        0,
      );
      expect(admin.seen.last.body, <String, Object?>{});
      expect(
        await ictl(<String>[
          'videos',
          'subtitle',
          'clear',
          'v1',
          '--which',
          'both',
        ]),
        64,
      );
      expect(admin.seen, hasLength(4));
    });

    test('videos ls --grep 只留匹配的行', () async {
      admin.nextBody = <Object?>[
        <String, Object?>{'id': 'video/a', 'title': 'Doraemon Movie 10'},
        <String, Object?>{'id': 'video/b', 'title': 'Frieren'},
        <String, Object?>{
          'id': 'video/c',
          'title': 'x',
          'fileName': '[Fabre-RAW] DORAEMON Movie 11.mkv',
        },
      ];
      expect(await ictl(<String>['videos', 'ls', '--grep', 'doraemon']), 0);
      expect(out.toString(), contains('video/a'));
      expect(out.toString(), contains('video/c'));
      expect(out.toString(), isNot(contains('Frieren')));
    });

    test('downloads subtitles 一行一条', () async {
      admin.nextBody = <String, Object?>{
        'subtitles': <Object?>[
          <String, Object?>{
            'provider': 'jimaku',
            'status': 'placed',
            'language': 'ja',
            'originalFileName': 'wrong.srt',
            'finalPath': '/v/movie.ja.srt',
          },
        ],
      };
      expect(await ictl(<String>['downloads', 'subtitles', 'd1']), 0);
      expect(
        out.toString(),
        contains('jimaku  [placed]  ja  wrong.srt  → /v/movie.ja.srt'),
      );
    });

    test('runCtl 从环境变量取 host 地址与密码（不需要配置文件）', () async {
      admin.nextBody = <String, Object?>{'jobs': <Object?>[]};
      final ArgResults command = buildCtlParser().parse(<String>['downloads']);
      final int code = await runCtl(
        File(
          '${Directory.systemTemp.path}/no-such-dir-${DateTime.now().microsecondsSinceEpoch}/fushi_server.yaml',
        ),
        command,
        io: CommandIo.forCommand(command, out: out, err: err),
        environment: <String, String>{
          'FUSHI_HOST_URL': admin.uri.toString(),
          'FUSHI_HOST_PASSWORD': 'env-pw',
        },
      );
      expect(code, 0, reason: err.toString());
      expect(admin.seen.single.path, '/api/downloads');
      expect(
        admin.seen.single.auth,
        'Basic ${base64Encode(utf8.encode('fushi:env-pw'))}',
      );
    });

    test('缺密码 = 64', () async {
      final ArgResults command = buildCtlParser().parse(<String>[
        'downloads',
        '--interconnect',
        admin.uri.toString(),
      ]);
      final int code = await runCtl(
        File('${Directory.systemTemp.path}/nope/fushi_server.yaml'),
        command,
        io: CommandIo.forCommand(command, out: out, err: err),
        environment: const <String, String>{},
      );
      expect(code, 64);
      expect(admin.seen, isEmpty);
    });
  });

  group('远程的 admin_token 走环境变量（BUG-6859）', () {
    Future<int> run(
      List<String> args,
      Map<String, String> environment, {
      File? config,
    }) {
      final ArgResults command = buildCtlParser().parse(<String>[
        'status',
        ...args,
      ]);
      return runCtl(
        config ?? File('${Directory.systemTemp.path}/nope/fushi_server.yaml'),
        command,
        io: CommandIo.forCommand(command, out: out, err: err),
        environment: environment,
      );
    }

    test('--url + FUSHI_ADMIN_TOKEN：不要本机配置，也不写 --token', () async {
      expect(
        await run(
          <String>['--url', admin.uri.toString()],
          <String, String>{kAdminTokenEnv: ' env-tok '},
        ),
        0,
        reason: err.toString(),
      );
      expect(admin.seen.single.auth, 'Bearer env-tok');
    });

    test('--token 压过环境变量；都没给又没配置 = 66，提示里先说环境变量', () async {
      expect(
        await run(
          <String>['--url', admin.uri.toString(), '--token', 'flag-tok'],
          <String, String>{kAdminTokenEnv: 'env-tok'},
        ),
        0,
      );
      expect(admin.seen.single.auth, 'Bearer flag-tok');
      expect(
        await run(<String>[
          '--url',
          admin.uri.toString(),
        ], const <String, String>{}),
        66,
      );
      expect(admin.seen, hasLength(1));
      expect(err.toString(), contains(kAdminTokenEnv));
    });

    test('本机有配置：--url 用环境变量的令牌；不带 --url 仍用配置里的', () async {
      final CommandHarness h = await CommandHarness.create();
      addTearDown(h.dispose);
      await ServerConfig.defaults(dataDir: h.dataDir)
          .copyWith(
            adminToken: 'local-tok',
            tls: false,
            adminBind: '127.0.0.1',
            adminPort: admin.port,
          )
          .save(h.configFile);
      const Map<String, String> env = <String, String>{
        kAdminTokenEnv: 'remote-tok',
      };
      expect(
        await run(
          <String>['--url', admin.uri.toString()],
          env,
          config: h.configFile,
        ),
        0,
      );
      expect(await run(<String>[], env, config: h.configFile), 0);
      expect(admin.seen.map((_Seen s) => s.auth), <String>[
        'Bearer remote-tok',
        'Bearer local-tok',
      ]);
    });
  });

  group('downloads add（.torrent / 文件选择 / 年份 / 作品身份）', () {
    late Directory dir;
    late File torrent;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('fushi_ctl_torrent_');
      torrent = File('${dir.path}/pack.torrent')
        ..writeAsBytesSync(_doraemonPack());
    });
    tearDown(() => dir.delete(recursive: true));

    Future<int> add(List<String> args, {CtlTorrentFetcher? fetch}) =>
        _jsonChecked(
          buildCtlParser().parse(<String>['downloads', 'add', ...args]),
          out,
          (ArgResults command) => runCtlAction(
            client,
            command,
            out: out,
            err: err,
            fetchTorrent: fetch,
          ),
        );

    test('--json 失败（连不上）：stdout 是 {ok:false,exitCode:69}（BUG-5646）', () async {
      await admin.close();
      expect(await add(<String>['magnet:?xt=x', '--title', 't', '--json']), 69);
      expect(jsonDecode(out.toString()), <String, Object?>{
        'ok': false,
        'exitCode': 69,
        'error': contains('POST downloads failed'),
      });
      expect(err.toString(), contains('POST downloads failed'));
    });

    test('--json 失败（服务端回 4xx）：服务端 body 进 response，不原样顶替结果', () async {
      admin
        ..nextStatus = 400
        ..nextBody = <String, Object?>{'error': 'magnet and title required'};
      expect(await add(<String>['magnet:?xt=x', '--title', 't', '--json']), 1);
      final Map<Object?, Object?> doc =
          jsonDecode(out.toString()) as Map<Object?, Object?>;
      expect(doc['ok'], false);
      expect(doc['exitCode'], 1);
      expect(doc['response'], <String, Object?>{
        'error': 'magnet and title required',
      });
    });

    test('--list-files 只列清单，不发请求', () async {
      expect(await add(<String>['--torrent', torrent.path, '--list-files']), 0);
      expect(admin.seen, isEmpty);
      final String text = out.toString();
      expect(
        text,
        contains(
          '0    1.0 KiB  [Fabre-RAW] Doraemon Movie 09 (1988) [1080p].mkv',
        ),
      );
      expect(
        text,
        contains(
          '1    2.0 MiB  [Fabre-RAW] Doraemon Movie 10 (1989) [1080p].mkv',
        ),
      );
    });

    test('--select 正则只选中那一个文件，连同年份 / TMDB 身份 / 字幕策略投递', () async {
      admin.nextBody = <String, Object?>{'jobId': 'j1'};
      expect(
        await add(<String>[
          '--torrent', torrent.path, '--title', 'ドラえもん のび太の日本誕生', //
          '--select', r'Movie 10 \(1989\)', '--year', '1989',
          '--provider',
          'tmdb',
          '--external-id',
          '12345',
          '--subtitle-policy',
          'bestEffort',
        ]),
        0,
        reason: err.toString(),
      );
      final Map<Object?, Object?> body =
          admin.seen.single.body! as Map<Object?, Object?>;
      expect(admin.seen.single.path, '/api/admin/downloads');
      expect(base64Decode(body['torrent']! as String), _doraemonPack());
      expect(body['files'], <int>[1]);
      expect(body['year'], 1989);
      expect(body['metadataProvider'], 'tmdb');
      expect(body['externalId'], '12345');
      expect(body['subtitlePolicy'], 'bestEffort');
      expect(body['mediaKind'], 'movie');
      expect(body.containsKey('magnet'), isFalse);
      expect(out.toString(), contains('jobId: j1'));
      expect(
        out.toString(),
        contains('[1] [Fabre-RAW] Doraemon Movie 10 (1989) [1080p].mkv'),
      );
    });

    test('--torrent 是 URL 时下载（经 fetch），--index 与 --select 取并集', () async {
      final List<Uri> fetched = <Uri>[];
      Future<Uint8List> fetch(Uri url) async {
        fetched.add(url);
        return Uint8List.fromList(_doraemonPack());
      }

      expect(
        await add(<String>[
          '--torrent',
          'https://nyaa.si/download/1498115.torrent',
          '--title',
          't', //
          '--index', '2', '--select', 'Movie 09',
        ], fetch: fetch),
        0,
        reason: err.toString(),
      );
      expect(fetched, <Uri>[
        Uri.parse('https://nyaa.si/download/1498115.torrent'),
      ]);
      expect((admin.seen.single.body! as Map<Object?, Object?>)['files'], <int>[
        0,
        2,
      ]);
    });

    test('用法错误一律 64 且不发请求', () async {
      final List<List<String>> bad = <List<String>>[
        <String>['--torrent', torrent.path], // 缺 --title
        <String>[
          '--torrent',
          torrent.path,
          '--title',
          't',
          '--select',
          'nothing-matches',
        ],
        <String>[
          '--torrent',
          torrent.path,
          '--title',
          't',
          '--select',
          '(unclosed',
        ],
        <String>['--torrent', torrent.path, '--title', 't', '--index', '9'],
        <String>['--torrent', torrent.path, '--title', 't', '--year', 'soon'],
        <String>[
          '--torrent',
          torrent.path,
          '--title',
          't',
          '--provider',
          'tmdb',
        ],
        <String>['magnet:?xt=x', '--title', 't', '--select', 'a'],
        <String>['magnet:?xt=x', '--torrent', torrent.path, '--title', 't'],
        <String>['--title', 't'],
      ];
      for (final List<String> args in bad) {
        expect(await add(args), 64, reason: args.join(' '));
      }
      expect(admin.seen, isEmpty);
    });

    test('.torrent 文件不存在 66、不是 torrent 65、下载失败 69', () async {
      expect(
        await add(<String>[
          '--torrent',
          '${dir.path}/missing.torrent',
          '--title',
          't',
        ]),
        66,
      );
      final File junk = File('${dir.path}/junk.torrent')
        ..writeAsStringSync('hello');
      expect(await add(<String>['--torrent', junk.path, '--title', 't']), 65);
      expect(
        await add(
          <String>[
            '--torrent',
            'https://example.invalid/x.torrent',
            '--title',
            't',
          ],
          fetch: (Uri url) async =>
              throw HttpException('HTTP 404 Not Found', uri: url),
        ),
        69,
      );
      outputLanguage = 'en';
      expect(
        await add(<String>[
          '--torrent',
          'https://example.invalid/x',
          '--title',
          't',
        ], fetch: (Uri url) async => throw TimeoutException('slow')),
        69,
      );
      expect(err.toString(), contains('Timed out downloading .torrent'));
      expect(admin.seen, isEmpty);
    });

    test('selectTorrentFiles：正则不区分大小写', () {
      final List<InspectedTorrentFile> files = inspectTorrentMetainfo(
        Uint8List.fromList(_doraemonPack()),
      ).files;
      expect(selectTorrentFiles(files, patterns: <String>['movie 10']), <int>{
        1,
      });
      expect(selectTorrentFiles(files, indexes: <String>['0', '2']), <int>{
        0,
        2,
      });
    });
  });

  test('ctl 参数表能独立解析（cli.dart 复用同一份）', () {
    final ArgResults r = buildCtlParser().parse(<String>[
      'downloads',
      'add',
      'm',
      '--title',
      't',
    ]);
    expect(r.rest, <String>['downloads', 'add', 'm']);
    expect(r['title'], 't');
  });
}

/// 按 README「上传协议」实现的最小假上传端：追加到内存，校验 Content-Range 起点。
class _FakeUploadServer {
  _FakeUploadServer._(this._server);

  static Future<_FakeUploadServer> start() async {
    final _FakeUploadServer s = _FakeUploadServer._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    s._server.listen(s._handle);
    return s;
  }

  final HttpServer _server;
  final Map<String, List<int>> stored = <String, List<int>>{};
  final List<String> ranges = <String>[];

  /// 传到这个路径就回这个状态码。
  (String, int)? failPath;

  Uri get uri => Uri.parse('http://127.0.0.1:${_server.port}');

  Future<void> _handle(HttpRequest request) async {
    if (failPath case (
      final String path,
      final int status,
    ) when request.uri.queryParameters['path'] == path) {
      await request.drain<void>();
      request.response
        ..statusCode = status
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(<String, Object?>{'error': 'refused'}));
      await request.response.close();
      return;
    }
    final String key =
        '${request.uri.queryParameters['library']}:${request.uri.queryParameters['path']}';
    final List<int> have = stored.putIfAbsent(key, () => <int>[]);
    Map<String, Object?> body;
    int status = 200;
    if (request.method == 'GET') {
      body = <String, Object?>{'received': have.length};
    } else {
      final String range = request.headers.value('content-range') ?? '';
      ranges.add(range);
      final RegExpMatch m = RegExp(
        r'bytes (\d+)-(\d+)/(\d+)',
      ).firstMatch(range)!;
      final int start = int.parse(m.group(1)!);
      final int total = int.parse(m.group(3)!);
      final List<int> chunk = <int>[
        for (final List<int> c in await request.toList()) ...c,
      ];
      if (start != have.length) {
        status = 409;
        body = <String, Object?>{'error': 'offset mismatch'};
      } else {
        have.addAll(chunk);
        body = <String, Object?>{
          'received': have.length,
          'complete': have.length >= total,
        };
      }
    }
    request.response
      ..statusCode = status
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(body));
    await request.response.close();
  }

  Future<void> close() => _server.close(force: true);
}

/// nyaa 上那种「一颗种子装多部剧场版」的 v1 多文件 .torrent（3 个文件）。
List<int> _doraemonPack() {
  String str(String v) => '${utf8.encode(v).length}:$v';
  String file(String name, int length) =>
      'd6:lengthi${length}e4:pathl${str(name)}ee';
  return utf8.encode(
    'd4:infod5:filesl'
    '${file('[Fabre-RAW] Doraemon Movie 09 (1988) [1080p].mkv', 1024)}'
    '${file('[Fabre-RAW] Doraemon Movie 10 (1989) [1080p].mkv', 2 * 1024 * 1024)}'
    '${file('[Fabre-RAW] Doraemon Movie 11 (1990) [1080p].mkv', 3)}'
    'e4:name${str('Doraemon Movies')}12:piece lengthi16384e6:pieces20:aaaaaaaaaaaaaaaaaaaaee',
  );
}

/// 跑一条 ctl 动作，顺带验 BUG-5646 的约定：`--json` 且非 0 时这次写出的 stdout 必须是
/// 一份 JSON 对象（[expectJsonFailureDocument]，与模块夹具同一条判据）。
Future<int> _jsonChecked(
  ArgResults command,
  StringBuffer out,
  Future<int> Function(ArgResults command) run,
) async {
  final int start = out.length;
  final int code = await run(command);
  expectJsonFailureDocument(
    json: commandChainWantsJson(command),
    code: code,
    out: out.toString().substring(start),
  );
  return code;
}
