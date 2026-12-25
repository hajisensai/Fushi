import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_server/src/admin/admin_api.dart';
import 'package:fushi_server/src/admin/admin_context.dart';
import 'package:fushi_server/src/admin/admin_ops.dart';
import 'package:fushi_server/src/admin/web_ui.dart';
import 'package:fushi_server/src/config/server_ai_config.dart';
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

/// admin API 的 AI 提供商设置：读写往返、API key 不回显、留空不改、预设置空即关、
/// 配错整单 400 不落半截、写回 yaml。
void main() {
  late Directory tmp;
  late FushiDatabase db;
  late File configFile;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_admin_ai_');
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    configFile = File(p.join(tmp.path, 'fushi_server.yaml'));
  });

  tearDown(() async {
    await db.close();
    await tmp.delete(recursive: true);
  });

  Future<({AdminApi api, AdminContext ctx})> build() async {
    final ServerConfig config = ServerConfig.defaults(
      dataDir: p.join(tmp.path, 'data'),
    ).copyWith(adminToken: 'tok');
    await config.save(configFile);
    final ServerPrefs prefs = await ServerPrefs.open(db);
    final ServerIdentity identity = await ServerIdentity.loadOrCreate(prefs);
    final ServerPaths paths = ServerPaths(config.dataDir);
    final HeadlessHost host = HeadlessHost(
      srsRwkvHttpClient: noNetworkHttpClient,
      config: config,
      paths: paths,
      db: db,
      prefs: prefs,
      identity: identity,
    );
    final AdminContext ctx = AdminContext(
      config: config,
      configFile: configFile,
      paths: paths,
      log: ServerLog(file: File(p.join(tmp.path, 'server.log'))),
      db: db,
      identity: identity,
      host: host,
      startedAt: DateTime.now(),
    );
    return (api: AdminApi(ctx), ctx: ctx);
  }

  Future<({int status, String text})> call(
    AdminApi api,
    String method, [
    Object? body,
  ]) async {
    final shelf.Response r = await api.handle(
      shelf.Request(
        method,
        Uri.parse('http://localhost/api/admin/settings'),
        body: body == null ? null : jsonEncode(body),
      ),
    );
    return (status: r.statusCode, text: await r.readAsString());
  }

  Map<String, dynamic>? aiOf(String text) =>
      (jsonDecode(text) as Map<String, dynamic>)['ai'] as Map<String, dynamic>?;

  test('images（模型能看图）：缺省关；打开后写进 yaml、提供商带图片输入', () async {
    final (:AdminApi api, :AdminContext ctx) = await build();
    final ({int status, String text}) set = await call(
      api,
      'PUT',
      <String, Object?>{
        'ai': <String, Object?>{'preset': 'openai', 'apiKey': 'sk-secret'},
      },
    );
    expect(set.status, 200, reason: set.text);
    expect(aiOf(set.text)!['images'], isFalse);
    expect(ctx.config.ai!.provider()!.acceptsImages, isFalse);

    final ({int status, String text}) on = await call(
      api,
      'PUT',
      <String, Object?>{
        'ai': <String, Object?>{
          'preset': 'openai',
          'apiKey': null,
          'images': true,
        },
      },
    );
    expect(on.status, 200, reason: on.text);
    expect(aiOf(on.text)!['images'], isTrue);
    expect(ctx.config.ai!.provider()!.acceptsImages, isTrue);
    expect(await configFile.readAsString(), contains('images: true'));
    expect((await ServerConfig.load(configFile)).ai!.images, isTrue);
  });

  test('默认没有 AI；设上 → key 只报 apiKeySet、写进 yaml；留空不改；预设置空即关', () async {
    final (:AdminApi api, :AdminContext ctx) = await build();
    final ({int status, String text}) initial = await call(api, 'GET');
    expect(initial.status, 200);
    expect(aiOf(initial.text), isNull);
    expect(
      (jsonDecode(initial.text) as Map<String, dynamic>)['aiPresets'],
      contains('openai'),
    );

    final ({int status, String text}) set = await call(
      api,
      'PUT',
      <String, Object?>{
        'ai': <String, Object?>{
          'preset': 'openai',
          'apiKey': 'sk-secret',
          'model': null,
          'baseUrl': null,
          'webKnowledge': true,
        },
      },
    );
    expect(set.status, 200, reason: set.text);
    expect(set.text, isNot(contains('sk-secret')), reason: 'API key 不回显');
    expect(aiOf(set.text)!['apiKeySet'], isTrue);
    expect(aiOf(set.text)!['status'], 'ready');
    expect(
      aiOf(set.text)!['effectiveModel'],
      isNotEmpty,
      reason: '空模型 = 预设起点模型',
    );
    expect(ctx.config.ai!.apiKey, 'sk-secret');
    expect(await configFile.readAsString(), contains('api_key: "sk-secret"'));

    // WebUI 保存整张表单：key 输入框留空 = 不改。
    final ({int status, String text}) keep = await call(
      api,
      'PUT',
      <String, Object?>{
        'ai': <String, Object?>{
          'preset': 'openai',
          'apiKey': null,
          'model': 'gpt-x',
        },
      },
    );
    expect(keep.status, 200, reason: keep.text);
    expect(ctx.config.ai!.apiKey, 'sk-secret');
    expect(ctx.config.ai!.model, 'gpt-x');

    // 不带 ai 的保存不动它。
    expect(
      (await call(api, 'PUT', <String, Object?>{'deviceName': 'box'})).status,
      200,
    );
    expect(ctx.config.ai, isNotNull);

    final ({int status, String text}) off = await call(
      api,
      'PUT',
      <String, Object?>{
        'ai': <String, Object?>{'preset': null},
      },
    );
    expect(off.status, 200);
    expect(aiOf(off.text), isNull);
    expect(ctx.config.ai, isNull);
    expect(await configFile.readAsString(), isNot(contains('sk-secret')));
  });

  test('配错（未知预设 / 明文 HTTP 远端）整单 400 且不落半截；只缺 key 照存但未就绪', () async {
    final (:AdminApi api, :AdminContext ctx) = await build();
    for (final Map<String, Object?> bad in <Map<String, Object?>>[
      <String, Object?>{'preset': 'nope'},
      <String, Object?>{
        'preset': 'custom',
        'baseUrl': 'http://example.com/v1',
        'model': 'm',
        'apiKey': 'k',
      },
      <String, Object?>{'preset': 'openai', 'protocol': 'smoke'},
    ]) {
      final ({int status, String text}) r = await call(
        api,
        'PUT',
        <String, Object?>{'deviceName': 'changed', 'ai': bad},
      );
      expect(r.status, 400, reason: '$bad → ${r.text}');
      expect(ctx.config.ai, isNull);
      expect(ctx.config.deviceName, isNot('changed'), reason: '不落半截');
    }
    final ({int status, String text}) partial = await call(
      api,
      'PUT',
      <String, Object?>{
        'ai': <String, Object?>{'preset': 'deepseek'},
      },
    );
    expect(partial.status, 200, reason: partial.text);
    expect(aiOf(partial.text)!['status'], 'incomplete');
    expect(aiOf(partial.text)!['apiKeySet'], isFalse);
    expect(
      ctx.config.ai!.provider(),
      isNull,
      reason: '没 key 的提供商不可用 → 能力位 no_provider',
    );
  });

  test('AI 助手移除停用的扫描根再撤销：仍是停用；升级前记下的凭据照样能撤销（BUG-6859）', () async {
    final (:AdminApi api, :AdminContext ctx) = await build();
    final LibraryRootConfig root = LibraryRootConfig(
      id: 'old',
      path: p.join(tmp.path, 'media'),
      kind: SourceLibraryKind.book,
      enabled: false,
    );
    await ctx.updateConfig(
      ctx.config.copyWith(libraries: <LibraryRootConfig>[root]),
    );
    final OpInvoker ops = OpInvoker(
      OpCatalog(buildServerAdminOps(() => api.invoke)),
    );
    final OpUndo undo = ops.catalog['server.library.remove']!.undo!;

    final OpInvocation removed = await ops.invoke(
      'server.library.remove',
      <String, Object?>{'id': 'old'},
      captureUndo: true,
    );
    expect(ctx.config.libraries, isEmpty);
    final Map<String, Object?> payload = Map<String, Object?>.from(
      jsonDecode(jsonEncode(removed.undo!.storagePayload)) as Map,
    );
    expect((await undo.revert(payload)).status, OpUndoStatus.done);
    expect(ctx.config.libraries.single.toYamlMap(), root.toYamlMap());
    expect(
      (await ServerConfig.load(configFile)).libraries.single.enabled,
      isFalse,
    );

    // 旧记录：没有 enabled，字段范围也只冻结了三项。
    await ctx.updateConfig(
      ctx.config.copyWith(libraries: const <LibraryRootConfig>[]),
    );
    final Map<String, Object?> legacy = <String, Object?>{
      for (final MapEntry<String, Object?> e in payload.entries)
        if (e.key != 'enabled')
          e.key: e.value is List
              ? <Object?>[
                  for (final Object? f in e.value! as List)
                    if (f != 'libraries.enabled') f,
                ]
              : e.value,
    };
    expect((await undo.revert(legacy)).status, OpUndoStatus.done);
    expect(ctx.config.libraries.single.id, 'old');
  });

  group('换了要发去的主机就不沿用旧 key（BUG-6859）', () {
    const Map<String, Object?> custom = <String, Object?>{
      'preset': 'custom',
      'baseUrl': 'https://llm.example.com/v1',
      'model': 'm',
      'apiKey': 'sk-old',
    };

    /// 先存 [first]，再以 [change] 保存；回保存后的 key。
    Future<String?> keyAfter(
      Map<String, Object?> first,
      Map<String, Object?> change,
    ) async {
      final (:AdminApi api, :AdminContext ctx) = await build();
      final ({int status, String text}) a = await call(
        api,
        'PUT',
        <String, Object?>{'ai': first},
      );
      expect(a.status, 200, reason: a.text);
      expect(ctx.config.ai!.apiKey, 'sk-old');
      final ({int status, String text}) b = await call(
        api,
        'PUT',
        <String, Object?>{'ai': change},
      );
      expect(b.status, 200, reason: b.text);
      final ServerConfig saved = await ServerConfig.load(configFile);
      expect(saved.ai!.apiKey, ctx.config.ai!.apiKey, reason: '文件与内存一致');
      return ctx.config.ai!.apiKey;
    }

    test('只换预设：清掉，状态报没配全、不再可用', () async {
      final (:AdminApi api, :AdminContext ctx) = await build();
      await call(api, 'PUT', <String, Object?>{
        'ai': <String, Object?>{'preset': 'openai', 'apiKey': 'sk-old'},
      });
      // WebUI 保存整张表单：没重填的 key 是 null。
      final ({int status, String text}) r = await call(
        api,
        'PUT',
        <String, Object?>{
          'ai': <String, Object?>{
            'preset': 'deepseek',
            'apiKey': null,
            'baseUrl': null,
            'model': null,
          },
        },
      );
      expect(r.status, 200, reason: r.text);
      expect(aiOf(r.text)!['apiKeySet'], isFalse);
      expect(aiOf(r.text)!['status'], 'incomplete');
      expect(ctx.config.ai!.provider(), isNull);
      expect(await configFile.readAsString(), isNot(contains('sk-old')));
    });

    test('地址换了主机 / 端口：清掉', () async {
      expect(
        await keyAfter(custom, <String, Object?>{
          'baseUrl': 'https://other.example.net/v1',
        }),
        isNull,
      );
      expect(
        await keyAfter(custom, <String, Object?>{
          'baseUrl': 'https://llm.example.com:8443/v1',
        }),
        isNull,
      );
    });

    test('同一主机只改路径、只改模型、预设换成写着同一地址的自定义：保留', () async {
      expect(
        await keyAfter(custom, <String, Object?>{
          'baseUrl': 'https://LLM.example.com/openai/v1',
        }),
        'sk-old',
      );
      expect(
        await keyAfter(custom, <String, Object?>{'model': 'm2'}),
        'sk-old',
      );
      expect(
        await keyAfter(
          <String, Object?>{'preset': 'openai', 'apiKey': 'sk-old'},
          <String, Object?>{
            'preset': 'custom',
            'baseUrl': 'https://api.openai.com/v1',
            'model': 'm',
          },
        ),
        'sk-old',
      );
    });

    test('换主机的同时给了新 key：用新的', () async {
      expect(
        await keyAfter(custom, <String, Object?>{
          'preset': 'deepseek',
          'baseUrl': null,
          'apiKey': 'sk-new',
        }),
        'sk-new',
      );
    });
  });

  test('qBittorrent 换了主机 / 端口 / 协议又没给新密码：清掉旧密码；同一处照留（BUG-6859）', () async {
    final (:AdminApi api, :AdminContext ctx) = await build();
    Future<String> passwordAfter(Map<String, Object?> change) async {
      for (final Map<String, Object?> qb in <Map<String, Object?>>[
        <String, Object?>{
          'url': 'http://nas:8080',
          'username': 'u',
          'password': 'old',
        },
        change,
      ]) {
        final ({int status, String text}) r = await call(
          api,
          'PUT',
          <String, Object?>{'qbittorrent': qb},
        );
        expect(r.status, 200, reason: r.text);
      }
      final String now = ctx.config.qbittorrentPassword ?? '';
      expect(
        (await ServerConfig.load(configFile)).qbittorrentPassword ?? '',
        now,
      );
      return now;
    }

    for (final String url in <String>[
      'http://evil:8080',
      'http://nas:9090',
      'https://nas:8080',
      'nas:8080',
    ]) {
      expect(
        await passwordAfter(<String, Object?>{'url': url, 'password': ''}),
        isEmpty,
        reason: url,
      );
    }
    expect(
      await passwordAfter(<String, Object?>{'url': 'http://NAS:8080/qb/'}),
      'old',
    );
    expect(await passwordAfter(<String, Object?>{'username': 'v'}), 'old');
    expect(
      await passwordAfter(<String, Object?>{
        'url': 'http://evil:8080',
        'password': 'new',
      }),
      'new',
    );
  });

  // 执行 WebUI 页面里真正的提示函数（node）：提示说「留空不改」时服务端必须真的不改。
  // 每组情形一条用例：在 Linux 上每次写配置都要另起几个进程核对属主与权限，全挤在一条里
  // 会撞上单条用例的时限。
  const String kept = '(已设置，留空不改)';
  const String cleared = '(地址变了，留空会清掉旧的)';
  const String off = '(不用 AI：保存会清掉已设置的 key)';
  Map<String, Object?> savedAi(String preset, String? baseUrl) =>
      <String, Object?>{
        'preset': preset,
        'apiKey': 'sk',
        'model': 'm',
        'baseUrl': baseUrl,
      };
  final Map<String, Object?> openai = savedAi('openai', null);
  final Map<String, Object?> custom = savedAi('custom', 'https://x.test/v1');
  for (final (
        Map<String, Object?> saved,
        String preset,
        String baseUrl,
        String qbUrl,
      )
      in <(Map<String, Object?>, String, String, String)>[
        // 不用 AI：整段设置（含 key）被删，存着自定义地址而地址没动时也一样。
        (openai, '', '', 'http://nas:8080'),
        (custom, '', 'https://x.test/v1', 'http://nas:8080'),
        (custom, 'custom', 'https://x.test/v2', 'http://nas:8080'),
        (openai, 'openai', '', 'http://nas:8080'),
        (
          openai,
          'openai',
          'https://other.example.net/v1',
          'http://nas:8080/qb',
        ),
        (openai, 'openai', 'https://api.openai.com/v2', 'http://nas:9090'),
        (openai, 'custom', 'https://api.openai.com/v1', ''),
        (openai, 'deepseek', '', 'https://nas:8080'),
        (openai, 'deepseek', 'https://api.openai.com/v1', 'nas:8080'),
      ]) {
    test('WebUI：key / 密码旁的提示与服务端留不留一致：'
        '${saved['preset']} → $preset / $baseUrl / $qbUrl（BUG-6859）', () async {
      if (!_hasNode()) {
        markTestSkipped('node not found on PATH');
        return;
      }
      final (:AdminApi api, :AdminContext ctx) = await build();
      final ({int status, String text}) before = await call(
        api,
        'PUT',
        <String, Object?>{
          'ai': saved,
          'qbittorrent': <String, Object?>{
            'url': 'http://nas:8080',
            'username': 'u',
            'password': 'pw',
          },
        },
      );
      expect(before.status, 200, reason: before.text);
      final Map<String, String> notes = await _secretNotes(
        before.text,
        <String, String>{
          'f-ai-preset': preset,
          'f-ai-baseUrl': baseUrl,
          'f-qbittorrent-url': qbUrl,
        },
      );
      String? orNull(String v) => v.isEmpty ? null : v;
      final ({int status, String text}) after = await call(
        api,
        'PUT',
        <String, Object?>{
          'ai': <String, Object?>{
            'preset': orNull(preset),
            'baseUrl': orNull(baseUrl),
            'model': 'm',
          },
          // 页面把清空的地址交成空串（清掉），不是 null（不改）。
          'qbittorrent': <String, Object?>{'url': qbUrl},
        },
      );
      expect(after.status, 200, reason: after.text);
      final String where = '$preset / $baseUrl / $qbUrl';
      expect(notes['ai'], switch (ctx.config.ai) {
        null => off,
        final ServerAiConfig ai => ai.apiKey == null ? cleared : kept,
      }, reason: where);
      expect(
        notes['qb'],
        (ctx.config.qbittorrentPassword ?? '').isEmpty ? cleared : kept,
        reason: where,
      );
    });
  }

  test('设置里带 WebUI 下拉用的选项：预设显示名 + 起点模型、字幕 / 资料语言母语名', () async {
    final (:AdminApi api, ctx: _) = await build();
    final ({int status, String text}) r = await call(api, 'GET');
    expect(r.status, 200);
    final Map<String, dynamic> json =
        jsonDecode(r.text) as Map<String, dynamic>;

    final List<dynamic> presets = json['aiPresetOptions'] as List<dynamic>;
    final Map<String, dynamic> openai = presets
        .cast<Map<String, dynamic>>()
        .firstWhere((Map<String, dynamic> o) => o['id'] == 'openai');
    expect(openai['name'], isNotEmpty);
    expect(openai['name'], isNot('openai'), reason: '显示名而不是 id');
    expect(openai.containsKey('model'), isTrue);
    expect(
      presets.map((dynamic o) => (o as Map<String, dynamic>)['id']),
      everyElement(isIn(json['aiPresets'] as List<dynamic>)),
      reason: '与 aiPresets 同一份清单',
    );

    final List<dynamic> subs = json['subtitleLanguageOptions'] as List<dynamic>;
    expect(subs.first, <String, String>{'code': 'ja', 'name': '日本語'});

    final List<dynamic> locales =
        json['metadataLocaleOptions'] as List<dynamic>;
    expect(
      locales.map((dynamic o) => (o as Map<String, dynamic>)['code']),
      contains(ServerConfig.defaultMetadataLocale),
      reason: '默认值必须能在下拉里直接选中',
    );
  });
}

bool _hasNode() {
  try {
    return Process.runSync('node', <String>['--version']).exitCode == 0;
  } on ProcessException {
    return false;
  }
}

/// 取出页面脚本里的提示逻辑，在「存着 [settingsJson]、表单里填着 [fields]」时执行一次；
/// 回 AI key（`ai`）与 qBittorrent 密码（`qb`）旁的提示文字。
Future<Map<String, String>> _secretNotes(
  String settingsJson,
  Map<String, String> fields,
) async {
  final String page = renderAdminWebUi(ServerConfig.languageChinese);
  final String script = <String>[
    for (final String pattern in <String>[
      r'^const credHost = .*$',
      r'^const credMoved = .*$',
      r'^const secretNote = .*$',
      r'^const AI_PRESET_URLS = .*$',
      r'^function syncSecretNotes\(\)\{.*?^\}$',
    ])
      RegExp(
        pattern,
        multiLine: true,
        dotAll: pattern.startsWith('^function'),
      ).firstMatch(page)![0]!,
  ].join('\n');
  final ProcessResult r = await Process.run(
    'node',
    <String>[
      '-e',
      '''
const fields = ${jsonEncode(fields)};
const notes = {ai: {}, qb: {}};
const \$ = (q) => q === '#note-ai-apiKey' ? notes.ai : q === '#note-qbittorrent-password' ? notes.qb
  : q.slice(1) in fields ? {value: fields[q.slice(1)]} : null;
const T = (s) => s, tag = (tone, text) => text;
const settingsCache = $settingsJson;
const changedSettings = () => [['ai.preset', 'f-ai-preset', settingsCache.ai.preset], ['ai.baseUrl', 'f-ai-baseUrl', settingsCache.ai.baseUrl], ['qbittorrent.url', 'f-qbittorrent-url', settingsCache.qbittorrent.url]]
  .map(([k, id, was]) => [k, k, fields[id] || null, was || null]).filter(([,, v, was]) => v !== was);
$script
syncSecretNotes();
console.log(JSON.stringify({ai: notes.ai.innerHTML, qb: notes.qb.innerHTML}));
''',
    ],
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  expect(r.exitCode, 0, reason: '${r.stderr}');
  return Map<String, String>.from(jsonDecode('${r.stdout}') as Map);
}
