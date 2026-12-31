// 用户在设置里**开启** Fushi API 服务器那一刻，空 key 自动播种一枚。
//
// 动机：复习模块开着时，Fushi API 根路径同时是 AnkiConnect v6 兼容端点，它在 key 为空时
// 只收回环请求（非本机 403），别的设备（手机上的 Fushi、局域网 Yomitan）连它必须带 key。
// 契约：
//  1. 关 → 开 且 key 为空：播种非空 key。
//  2. 关 → 开 但 key 非空：原样保留（覆盖会让已配好的客户端 401）。
//  3. 已开着（存量用户）+ 空 key：再置 true 不播种——主 Fushi API 一旦有 key，本机回环
//     请求也要带 key，静默生成会让不带 key 的本机客户端突然 401。
//  4. 关闭不播种。
//  5. 生产接线：设置开关走 setFushiApiServerEnabledByUser，「当前谁能连接」行的「生成密钥」
//     只在空 key 时出现（本机服务分类）。
//  6. 生产接线：app 起的 server 接了词典图片供给器（status 报 `dictionaryMediaKey`）。
import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart' as ast;
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/sync/fushi_api_access_policy.dart';
import 'package:fushi_core/fushi_core.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/test_platform_services.dart';

class _TestAppModel extends AppModel {
  _TestAppModel() : super(testPlatformServices());
}

Future<AppModel> _prefsBackedAppModel() async {
  final FushiDatabase db = FushiDatabase.forTesting(
    DatabaseConnection(NativeDatabase.memory()),
  );
  addTearDown(db.close);
  final PreferencesRepository prefsRepo = PreferencesRepository(db);
  await prefsRepo.loadFromDb();
  final Directory tempDir = Directory.systemTemp.createTempSync(
    'fushi_api_key_seed_',
  );
  addTearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });
  final AppModel appModel = _TestAppModel();
  return appModel
    ..wireLocalAudioForTesting(prefsRepo: prefsRepo, databaseDirectory: tempDir)
    ..wireDatabaseForTesting(db);
}

void main() {
  // 改端口 / 密钥的收尾会把新真值写进本机已解压的浏览器扩展副本（经 path_provider
  // 找 appSupport）。给一个空临时目录：没装过扩展 → 不落盘，但整条链路真实走一遍。
  TestWidgetsFlutterBinding.ensureInitialized();
  final Directory supportDir = Directory.systemTemp.createTempSync(
    'fushi_api_support_',
  );
  tearDownAll(() => supportDir.deleteSync(recursive: true));
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (MethodCall call) async => supportDir.path,
      );

  test('关 → 开且 key 为空：播种一枚非空 key', () async {
    final AppModel appModel = await _prefsBackedAppModel();
    expect(appModel.prefsRepo.fushiApiServerEnabled, isFalse);
    expect(appModel.prefsRepo.fushiApiKey, isEmpty);

    await appModel.browserExtensionHost.setFushiApiServerEnabledByUser(true);

    expect(appModel.prefsRepo.fushiApiServerEnabled, isTrue);
    expect(appModel.prefsRepo.fushiApiKey, isNotEmpty);
  });

  test('关 → 开但 key 非空：原样保留，绝不覆盖', () async {
    final AppModel appModel = await _prefsBackedAppModel();
    await appModel.prefsRepo.setFushiApiKey('user-existing-key');

    await appModel.browserExtensionHost.setFushiApiServerEnabledByUser(true);

    expect(appModel.prefsRepo.fushiApiServerEnabled, isTrue);
    expect(appModel.prefsRepo.fushiApiKey, 'user-existing-key');
  });

  test('已开着 + 空 key 的存量用户：不播种', () async {
    final AppModel appModel = await _prefsBackedAppModel();
    await appModel.prefsRepo.setFushiApiServerEnabled(true);

    await appModel.browserExtensionHost.setFushiApiServerEnabledByUser(true);

    expect(appModel.prefsRepo.fushiApiServerEnabled, isTrue);
    expect(
      appModel.prefsRepo.fushiApiKey,
      isEmpty,
      reason: '已开着的空 key 用户不动，否则其不带 key 的本机客户端会突然 401',
    );
  });

  test('关闭不播种', () async {
    final AppModel appModel = await _prefsBackedAppModel();
    await appModel.prefsRepo.setFushiApiServerEnabled(true);

    await appModel.browserExtensionHost.setFushiApiServerEnabledByUser(false);

    expect(appModel.prefsRepo.fushiApiServerEnabled, isFalse);
    expect(appModel.prefsRepo.fushiApiKey, isEmpty);
  });

  test('seedFushiApiKeyIfEmpty：空才播种，非空返回 false 且不改', () async {
    final AppModel appModel = await _prefsBackedAppModel();

    expect(
      await appModel.browserExtensionHost.seedFushiApiKeyIfEmpty(),
      isTrue,
    );
    final String seeded = appModel.prefsRepo.fushiApiKey;
    expect(seeded, isNotEmpty);

    expect(
      await appModel.browserExtensionHost.seedFushiApiKeyIfEmpty(),
      isFalse,
    );
    expect(appModel.prefsRepo.fushiApiKey, seeded);
  });

  test('生产接线：设置开关走 ByUser 入口，生成密钥按钮只在空 key 时出现', () {
    final DartSource source = DartSource.library(
      'lib/src/settings/settings_schema_local_services.dart',
    );
    final ast.FunctionBody destination = source.body(
      'buildLocalServicesDestination',
    );
    Map<String, ast.Expression> item(String id) =>
        source.namedArgumentsOfCallWith(destination, 'id', "'$id'");

    expect(
      callsNamed(
        item('local_services.fushi_api_server')['onChanged']!,
        'setFushiApiServerEnabledByUser',
      ),
      isNotEmpty,
      reason: '设置开关必须走「从关到开时空 key 播种」的入口',
    );

    final Map<String, ast.Expression> reach = item(
      'local_services.fushi_api_reach',
    );
    expect(
      callsNamed(reach['onAction']!, 'seedFushiApiKeyIfEmpty'),
      isNotEmpty,
    );
    expect(
      reach['actionVisible']?.toSource(),
      '(SettingsContext c) => c.appModel.prefsRepo.fushiApiKey.isEmpty',
      reason: '「生成密钥」只在空 key 时出现',
    );
  });

  test('访问范围：缺省局域网（老用户不断连），白名单非法条目只丢弃不放宽', () async {
    final AppModel appModel = await _prefsBackedAppModel();
    expect(appModel.prefsRepo.fushiApiAccessMode, FushiApiAccessMode.lan);

    await appModel.prefsRepo.setFushiApiAccessMode(
      FushiApiAccessMode.allowList,
    );
    await appModel.prefsRepo.setFushiApiAllowedNetworks(
      '192.168.1.0/24\nbogus',
    );
    final FushiApiAccessPolicy policy = appModel.prefsRepo.fushiApiAccessPolicy;
    expect(policy.mode, FushiApiAccessMode.allowList);
    expect(policy.allowedNetworks.map((FushiIpNetwork n) => n.source), <String>[
      '192.168.1.0/24',
    ]);
  });

  test('改端口撞占用：回滚到旧端口并在旧端口重新拉起，返回 false', () async {
    final AppModel appModel = await _prefsBackedAppModel();
    final ServerSocket probe = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    final int oldPort = probe.port;
    await probe.close();
    final ServerSocket blocker = await ServerSocket.bind(
      InternetAddress.anyIPv4,
      0,
    );
    addTearDown(blocker.close);
    addTearDown(appModel.browserExtensionHost.stopFushiApiServer);

    await appModel.prefsRepo.setFushiApiPort(oldPort);
    await appModel.prefsRepo.setFushiApiServerEnabled(true);
    await appModel.browserExtensionHost.startFushiApiServer();

    expect(
      await appModel.browserExtensionHost.changeFushiApiPort(blocker.port),
      isFalse,
    );
    expect(appModel.prefsRepo.fushiApiPort, oldPort);
    expect(appModel.prefsRepo.fushiApiServerEnabled, isTrue);
    final Socket s = await Socket.connect(
      InternetAddress.loopbackIPv4,
      oldPort,
    );
    await s.close();
  });

  test('app 起的 server 接了词典图片供给器：status 报 fmk1 能力位', () async {
    final AppModel appModel = await _prefsBackedAppModel();
    final ServerSocket probe = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    final int port = probe.port;
    await probe.close();
    addTearDown(appModel.browserExtensionHost.stopFushiApiServer);
    await appModel.prefsRepo.setFushiApiPort(port);
    await appModel.prefsRepo.setFushiApiServerEnabled(true);
    await appModel.browserExtensionHost.startFushiApiServer();

    // 测试绑定把 HttpClient 换成恒回 400 的假件；这里要真连本机端口。
    final HttpOverrides? overrides = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = overrides);
    final HttpClient client = HttpClient()..findProxy = (Uri _) => 'DIRECT';
    addTearDown(() => client.close(force: true));
    final HttpClientRequest req = await client.postUrl(
      Uri.parse('http://127.0.0.1:$port/api/extension/status'),
    );
    req.write('{}');
    final HttpClientResponse res = await req.close();
    final Map<String, dynamic> status =
        jsonDecode(await utf8.decodeStream(res)) as Map<String, dynamic>;
    expect(status['dictionaryMediaKey'], 'fmk1');
  });
}
