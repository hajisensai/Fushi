// admin API 的复习端点（docs/specs/2026-11-05-server-srs-design.md §4.1 / §4.5）：选哪几份 profile、默认那份、
// 立即同步、AnkiConnect 开关与 key（key 只报设没设，不回显）；改动写回配置文件、即时生效。
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_server/src/admin/admin_api.dart';
import 'package:fushi_server/src/admin/admin_context.dart';
import 'package:fushi_server/src/admin/web_ui.dart' show adminWebUiHtml;
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/headless_host.dart';
import 'package:fushi_server/src/server_identity.dart';
import 'package:fushi_server/src/server_log.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_server/src/server_prefs.dart';
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';

import 'support/fake_rwkv.dart';

const String kJa = '01928c3e-0000-7000-8000-00000000a0a0';
const String kZh = '01928c3e-0000-7000-8000-00000000b0b0';

void main() {
  late Directory tmp;
  late FushiDatabase db;
  late HeadlessHost host;
  late AdminApi api;
  late File configFile;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_admin_srs_');
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    configFile = File(p.join(tmp.path, 'fushi_server.yaml'));
    final ServerConfig config = ServerConfig.defaults(
      dataDir: p.join(tmp.path, 'data'),
    ).copyWith(port: 0, bind: '127.0.0.1', tls: false, adminToken: 'tok');
    await config.save(configFile);
    final ServerPrefs prefs = await ServerPrefs.open(db);
    final ServerIdentity identity = await ServerIdentity.loadOrCreate(prefs);
    final ServerPaths paths = ServerPaths(config.dataDir);
    await paths.ensureLayout();
    host = HeadlessHost(
      // RWKV 权重不联网下载（下载当场失败 = RWKV 没就绪）。
      srsRwkvHttpClient: noNetworkHttpClient,
      config: config,
      paths: paths,
      db: db,
      prefs: prefs,
      identity: identity,
    );
    await host.start();
    api = AdminApi(
      AdminContext(
        config: config,
        configFile: configFile,
        paths: paths,
        log: ServerLog(file: File(p.join(tmp.path, 'server.log'))),
        db: db,
        identity: identity,
        host: host,
        startedAt: DateTime.now(),
      ),
    );
  });

  tearDown(() async {
    await host.stop();
    await db.close();
    try {
      await tmp.delete(recursive: true);
    } on FileSystemException {
      // Windows 句柄晚释放：留给系统清理。
    }
  });

  Future<(int, Map<String, dynamic>)> call(
    String method,
    String path, [
    Object? body,
  ]) async {
    final shelf.Response r = await api.handle(
      shelf.Request(
        method,
        Uri.parse('http://localhost/api/admin/$path'),
        body: body == null ? null : jsonEncode(body),
      ),
    );
    return (
      r.statusCode,
      Map<String, dynamic>.from(jsonDecode(await r.readAsString()) as Map),
    );
  }

  test('默认关：没有 profile，AnkiConnect 不监听', () async {
    final (int code, Map<String, dynamic> st) = await call('GET', 'srs');
    expect(code, 200);
    expect(st['enabled'], isFalse);
    expect(st['profiles'], isEmpty);
    expect((st['ankiConnect'] as Map)['enabled'], isFalse);
    expect((st['ankiConnect'] as Map)['listening'], isFalse);
  });

  test(
    '换代迁移端点（G10-3）：没有协议 3 库时状态 ready、开始回 not_needed、叫停回 not_running',
    () async {
      var (int code, Map<String, dynamic> st) = await call(
        'GET',
        'srs/migration',
      );
      expect(code, 200, reason: '$st');
      expect((st['generation'] as Map)['state'], 'ready');
      expect((st['generation'] as Map)['advice'], isA<String>());
      (code, st) = await call('GET', 'srs');
      expect((st['generation'] as Map)['state'], 'ready');
      (code, st) = await call('POST', 'srs/migration/start');
      expect((code, st['reason']), (409, 'srs_migration_not_needed'));
      (code, st) = await call('POST', 'srs/migration/cancel');
      expect((code, st['reason']), (409, 'srs_migration_not_running'));
    },
  );

  test('加 / 设默认 / 去掉 profile：即时生效并写回配置文件', () async {
    var (int code, Map<String, dynamic> st) = await call(
      'PUT',
      'srs',
      <String, Object?>{
        'addProfiles': <String>[kJa, kZh],
      },
    );
    expect(code, 200, reason: '$st');
    expect(st['enabled'], isTrue);
    await host.srs!.syncNow();
    expect(host.srs!.storeFor(kZh), isNotNull);

    (code, st) = await call('PUT', 'srs', <String, Object?>{
      'defaultProfile': kZh,
    });
    expect(st['defaultProfile'], kZh);
    expect((await ServerConfig.load(configFile)).srs.defaultProfile, kZh);

    // 同步目录里没有这两份（没有设备同步过来）：照样列出、标成 missing，管理员能取消。
    final (_, Map<String, dynamic> found) = await call('GET', 'srs/profiles');
    expect(
      (found['profiles'] as List).map((Object? e) => (e! as Map)['uid']),
      containsAll(<String>[kJa, kZh]),
    );

    expect(
      (await call('POST', 'srs/sync', <String, Object?>{'profile': kJa})).$1,
      200,
    );
    expect(
      (await call('POST', 'srs/sync', <String, Object?>{
        'profile': '01928c3e-0000-7000-8000-00000000dead',
      })).$1,
      404,
    );

    (code, st) = await call('PUT', 'srs', <String, Object?>{
      'removeProfiles': <String>[kZh],
    });
    expect((st['config'] as Map)['profiles'], <String>[kJa]);
    expect(
      (st['config'] as Map)['defaultProfile'],
      '',
      reason: '默认那份被取消了：清空，回到列表第一份',
    );
    expect(st['defaultProfile'], kJa);
    expect(host.srs!.storeFor(kZh), isNull);
  });

  test('制卡牌组：miningDecks 整份替换；miningDecksPatch 只改给了的那几份，空串删掉那一项', () async {
    var (int code, Map<String, dynamic> st) = await call(
      'PUT',
      'srs',
      <String, Object?>{
        'addProfiles': <String>[kJa, kZh],
        'miningDecks': <String, String>{kJa: 'JA', kZh: 'ZH'},
      },
    );
    expect(code, 200, reason: '$st');

    (code, st) = await call('PUT', 'srs', <String, Object?>{
      'miningDecksPatch': <String, String>{kJa: ' JA::New '},
    });
    expect(code, 200, reason: '$st');
    expect((st['config'] as Map)['miningDecks'], <String, String>{
      kJa: 'JA::New',
      kZh: 'ZH',
    });

    (code, st) = await call('PUT', 'srs', <String, Object?>{
      'miningDecksPatch': <String, String>{kZh: ''},
    });
    expect((st['config'] as Map)['miningDecks'], <String, String>{
      kJa: 'JA::New',
    });
    expect(
      (await ServerConfig.load(configFile)).srs.miningDecks,
      <String, String>{kJa: 'JA::New'},
      reason: '写回配置文件',
    );

    // 两个都给：patch 合到这次的整份上。
    (code, st) = await call('PUT', 'srs', <String, Object?>{
      'miningDecks': <String, String>{kZh: 'ZH2'},
      'miningDecksPatch': <String, String>{kJa: 'JA3'},
    });
    expect((st['config'] as Map)['miningDecks'], <String, String>{
      kZh: 'ZH2',
      kJa: 'JA3',
    });

    // 整份替换照旧（WebUI 那条）。
    (code, st) = await call('PUT', 'srs', <String, Object?>{
      'miningDecks': <String, String>{kZh: 'Only'},
    });
    expect((st['config'] as Map)['miningDecks'], <String, String>{kZh: 'Only'});

    expect(
      (await call('PUT', 'srs', <String, Object?>{
        'miningDecksPatch': <String, String>{'not-a-uid': 'X'},
      })).$1,
      400,
    );
    expect(
      (await call('PUT', 'srs', <String, Object?>{
        'miningDecksPatch': <String>['x'],
      })).$1,
      400,
    );
  });

  test(
    'profile 名字：profileNames 整份替换、写回配置文件；空串 = 不起名；超长 / 控制字符 / 坏 uid 400',
    () async {
      var (int code, Map<String, dynamic> st) = await call(
        'PUT',
        'srs',
        <String, Object?>{
          'addProfiles': <String>[kJa, kZh],
          'profileNames': <String, String>{kJa: ' 日本語 ', kZh: ''},
        },
      );
      expect(code, 200, reason: '$st');
      expect((st['config'] as Map)['profileNames'], <String, String>{
        kJa: '日本語',
      });
      expect(
        (await ServerConfig.load(configFile)).srs.profileNames,
        <String, String>{kJa: '日本語'},
        reason: '写回配置文件',
      );

      for (final Object? bad in <Object?>[
        <String, String>{kJa: 'x' * 101},
        <String, String>{kJa: 'a\nb'},
        <String, String>{'not-a-uid': 'X'},
        <String>['x'],
      ]) {
        (code, st) = await call('PUT', 'srs', <String, Object?>{
          'profileNames': bad,
        });
        expect(code, 400, reason: '$bad');
      }
      expect(
        (await ServerConfig.load(configFile)).srs.profileNames,
        <String, String>{kJa: '日本語'},
        reason: '被拒的请求不改配置',
      );
    },
  );

  test('profileNamesPatch 只改给了的那几份，空串删掉那一项；名字规则与整份相同', () async {
    await call('PUT', 'srs', <String, Object?>{
      'addProfiles': <String>[kJa, kZh],
      'profileNames': <String, String>{kJa: 'JA', kZh: 'ZH'},
    });
    var (int code, Map<String, dynamic> st) = await call(
      'PUT',
      'srs',
      <String, Object?>{
        'profileNamesPatch': <String, String>{kJa: ' JA2 '},
      },
    );
    expect(code, 200, reason: '$st');
    expect((st['config'] as Map)['profileNames'], <String, String>{
      kJa: 'JA2',
      kZh: 'ZH',
    });
    (code, st) = await call('PUT', 'srs', <String, Object?>{
      'profileNamesPatch': <String, String>{kZh: ''},
    });
    expect((st['config'] as Map)['profileNames'], <String, String>{kJa: 'JA2'});
    for (final Object? bad in <Object?>[
      <String, String>{kJa: 'x' * 101},
      <String, String>{kJa: 'a\nb'},
      <String, String>{'not-a-uid': 'X'},
    ]) {
      expect(
        (await call('PUT', 'srs', <String, Object?>{
          'profileNamesPatch': bad,
        })).$1,
        400,
        reason: '$bad',
      );
    }
    expect(
      (await ServerConfig.load(configFile)).srs.profileNames,
      <String, String>{kJa: 'JA2'},
    );
  });

  // 执行 WebUI 页面里真正的保存处理器（node），拿它发出的请求体打真 API。
  test('WebUI 复习页保存制卡落点 / 名字：已停止提供的配置文件的牌组与名字不丢（BUG-6492）', () async {
    if (!_hasNode()) {
      markTestSkipped('node not found on PATH');
      return;
    }
    await call('PUT', 'srs', <String, Object?>{
      'addProfiles': <String>[kJa, kZh],
      'miningDecks': <String, String>{kJa: 'JA', kZh: 'ZH'},
      'profileNames': <String, String>{kJa: 'Ja name', kZh: 'Zh name'},
    });
    // 暂时停掉中文那份：页面上只剩日文那份的输入框。
    await call('PUT', 'srs', <String, Object?>{
      'removeProfiles': <String>[kZh],
    });
    for (final (String button, String attr, String value)
        in <(String, String, String)>[
          ('btn-srs-save', 'srsDeck', 'JA::New'),
          ('btn-srs-names', 'srsName', ''),
        ]) {
      final Map<String, Object?> sent = await _clickSave(
        button,
        attr,
        <String, String>{kJa: value},
      );
      final (int code, Map<String, dynamic> st) = await call(
        'PUT',
        'srs',
        sent,
      );
      expect(code, 200, reason: '$sent → $st');
    }
    final ServerConfig saved = await ServerConfig.load(configFile);
    expect(saved.srs.miningDecks, <String, String>{kJa: 'JA::New', kZh: 'ZH'});
    expect(saved.srs.profileNames, <String, String>{
      kZh: 'Zh name',
    }, reason: '显示着的那份清空 = 去掉名字');
    expect(saved.srs.rolloverHour, 5);
  });

  test('参数不对：400；默认那份不在列表里：400', () async {
    expect(
      (await call('PUT', 'srs', <String, Object?>{
        'profiles': <String>['not-a-uid'],
      })).$1,
      400,
    );
    expect(
      (await call('PUT', 'srs', <String, Object?>{
        'profiles': <String>[kJa],
        'defaultProfile': kZh,
      })).$1,
      400,
    );
    expect(
      (await call('PUT', 'srs', <String, Object?>{'rolloverHour': 30})).$1,
      400,
    );
    expect(
      (await call('PUT', 'srs', <String, Object?>{'miningTarget': 'x'})).$1,
      400,
    );
  });

  test('AnkiConnect：局域网地址没 key 拒绝（409）；设了 key 只报设没设，不回显', () async {
    final (int refused, Map<String, dynamic> why) = await call(
      'PUT',
      'srs',
      <String, Object?>{
        'ankiConnect': <String, Object?>{'enabled': true, 'bind': '0.0.0.0'},
      },
    );
    expect(refused, 409);
    expect(why['reason'], 'ankiconnect_invalid');
    expect(host.config.ankiConnect.enabled, isFalse, reason: '被拒的改动不落地');

    final ServerSocket probe = await ServerSocket.bind('127.0.0.1', 0);
    final int freePort = probe.port;
    await probe.close();
    final (int ok, Map<String, dynamic> st) = await call(
      'PUT',
      'srs',
      <String, Object?>{
        'addProfiles': <String>[kJa],
        'ankiConnect': <String, Object?>{
          'enabled': true,
          'port': freePort,
          'apiKey': 'secret-key',
          'profileKeys': <String, String>{kJa: 'ja-key'},
        },
      },
    );
    expect(ok, 200, reason: '$st');
    final Map<dynamic, dynamic> ac = st['ankiConnect'] as Map;
    expect(ac['apiKeySet'], isTrue);
    expect((ac['profileKeysSet'] as Map)[kJa], isTrue);
    expect(jsonEncode(st), isNot(contains('secret-key')));
    expect(jsonEncode(st), isNot(contains('ja-key')));
    expect(host.ankiConnect!.listening, isTrue);

    // 空串 = 清掉共用 key；不给 = 不动。
    final (_, Map<String, dynamic> cleared) = await call(
      'PUT',
      'srs',
      <String, Object?>{
        'ankiConnect': <String, Object?>{'apiKey': ''},
      },
    );
    expect((cleared['ankiConnect'] as Map)['apiKeySet'], isFalse);
    expect(host.config.ankiConnect.profileKeys[kJa], 'ja-key');
  });

  test('牌组建议：没提供的 profile → 404', () async {
    final (int status, Map<String, dynamic> body) = await call(
      'GET',
      'srs/decks?profile=$kJa',
    );
    expect(status, 404);
    expect(body['error'], 'profile_not_served');
  });
}

bool _hasNode() {
  try {
    return Process.runSync('node', <String>['--version']).exitCode == 0;
  } on ProcessException {
    return false;
  }
}

/// 从页面脚本里取出 [button] 的点击处理器执行一次，页面上只有 [fields]（uid → 输入框里的值，
/// 属性名 [attr]）；回它 PUT 出去的请求体。
Future<Map<String, Object?>> _clickSave(
  String button,
  String attr,
  Map<String, String> fields,
) async {
  final String handler = RegExp(
    "\\\$\\('#$button'\\)\\.onclick = guard\\((async\\(\\)=>\\{.*?\\n\\s*\\})\\);",
    dotAll: true,
  ).firstMatch(adminWebUiHtml)!.group(1)!;
  final String helper =
      RegExp(
        r'^const srsFieldPatch = .*$',
        multiLine: true,
      ).firstMatch(adminWebUiHtml)?.group(0) ??
      '';
  final String selector =
      '[data-${attr.replaceAllMapped(RegExp('[A-Z]'), (Match m) => '-${m[0]!.toLowerCase()}')}]';
  final ProcessResult r = await Process.run('node', <String>[
    '-e',
    '''
const fields = ${jsonEncode(fields)};
const document = {querySelectorAll: (q) => q === ${jsonEncode(selector)}
  ? Object.entries(fields).map(([k, value]) => ({dataset: {${jsonEncode(attr)}: k}, value})) : []};
const \$ = (q) => ({value: q === '#srs-rollover' ? '5' : 'auto'});
let sent = null, srsFormKey = '';
const put = async (path, body) => { sent = body; };
const toast = () => {}, T = (s) => s, loadSrs = () => {};
$helper
(async () => { await ($handler)(); console.log(JSON.stringify(sent)); })();
''',
  ]);
  expect(r.exitCode, 0, reason: '${r.stderr}');
  return Map<String, Object?>.from(jsonDecode(r.stdout as String) as Map);
}
