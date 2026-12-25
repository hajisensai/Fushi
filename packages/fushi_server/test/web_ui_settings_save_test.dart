import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/anki_sync/anki_sync_session.dart';
import 'package:fushi_engine/anki_sync/fushi_anki_sync_client.dart';
import 'package:fushi_engine/media/torrent/bt_site_config.dart';
import 'package:fushi_server/src/admin/admin_context.dart';
import 'package:fushi_server/src/admin/admin_server.dart';
import 'package:fushi_server/src/anki_landing.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/headless_host.dart';
import 'package:fushi_server/src/server_identity.dart';
import 'package:fushi_server/src/server_log.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_server/src/server_prefs.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/fake_rwkv.dart';
import 'support/web_ui_browser.dart';

/// 只够登录和列牌组的 Anki 同步 helper。
class _AnkiHelper implements FushiAnkiSyncClient {
  @override
  bool isDead = false;

  @override
  Future<String> login({
    String? endpoint,
    required String username,
    required String password,
  }) async => 'hkey';

  @override
  Future<bool> open(String path) async => true;

  @override
  Future<void> fullDownload({required String hkey, String? endpoint}) async {}

  @override
  Future<AnkiSyncMeta> listMeta() async => const AnkiSyncMeta(
    decks: <String>['Default', 'Mining'],
    notetypes: <AnkiSyncNotetype>[
      AnkiSyncNotetype(name: 'Vocab', fields: <String>['Word', 'Meaning']),
    ],
  );

  @override
  Future<Set<int>> existingNotes(List<(int, String)> notes) async =>
      const <int>{};

  @override
  Future<AnkiSyncResult> sync({required String hkey, String? endpoint}) async =>
      const AnkiSyncResult(status: AnkiSyncStatus.ok);

  @override
  Future<void> close() async {}

  @override
  Future<void> dispose() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 不起互联监听也带着 Anki 落地的 host。
class _HostWithAnki extends HeadlessHost {
  _HostWithAnki({
    required this.anki,
    required super.config,
    required super.paths,
    required super.db,
    required super.prefs,
    required super.identity,
  }) : super(srsRwkvHttpClient: noNetworkHttpClient);

  @override
  final ServerAnkiLanding anki;
}

/// 设置页「保存」交上去的必须恰好是用户改过的东西（BUG-6851）：真 AdminServer + 真 Chrome。
void main() {
  test(
    '设置页保存：不改回别处改过的项、清得掉路径、空数字框不当 0、关 WebUI 要确认',
    () async {
      final Directory tmp = await Directory.systemTemp.createTemp(
        'fushi_web_ui_settings_',
      );
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      final ServerConfig config =
          ServerConfig.defaults(dataDir: p.join(tmp.path, 'data')).copyWith(
            adminToken: 'tok',
            adminBind: '127.0.0.1',
            adminPort: 0,
            tls: false,
          );
      final File configFile = File(p.join(tmp.path, 'fushi_server.yaml'));
      await config.save(configFile);
      final ServerPrefs prefs = await ServerPrefs.open(db);
      final ServerIdentity identity = await ServerIdentity.loadOrCreate(prefs);
      final ServerPaths paths = ServerPaths(config.dataDir);
      final AnkiSyncSession session = AnkiSyncSession(
        root: () async => Directory(p.join(tmp.path, 'anki')),
        startClient: () async => _AnkiHelper(),
      );
      final ServerAnkiLanding anki = ServerAnkiLanding(
        prefs: prefs,
        db: db,
        support: tmp,
        syncData: tmp,
        deviceId: 'nas',
        deviceName: 'NAS',
        session: session,
      );
      await session.signIn(
        endpoint: 'http://nas:8080/',
        username: 'u',
        password: 'p',
      );
      await anki.refreshMeta();
      await writeBtSiteConfigs(prefs, <BtSiteConfig>[
        BtSiteConfig(
          id: 'site1',
          name: 'Site',
          baseUrl: Uri.parse('https://bt.example.com'),
          format: BtSiteFormat.knaben,
          domains: const <BtSiteDomain>{BtSiteDomain.movie, BtSiteDomain.tv},
        ),
      ]);
      final AdminContext ctx = AdminContext(
        config: config,
        configFile: configFile,
        paths: paths,
        log: ServerLog(file: File(p.join(tmp.path, 'server.log'))),
        db: db,
        identity: identity,
        host: _HostWithAnki(
          anki: anki,
          config: config,
          paths: paths,
          db: db,
          prefs: prefs,
          identity: identity,
        ),
        startedAt: DateTime.now(),
        environment: const <String, String>{},
      );
      final AdminServer admin = AdminServer(ctx: ctx, token: 'tok');
      await admin.start();
      addTearDown(() async {
        await admin.stop();
        await anki.stop();
        await db.close();
        await tmp.delete(recursive: true);
      });
      await ctx.updateConfig(config.copyWith(adminPort: admin.port));

      final ({int exitCode, String stdout, String stderr}) r =
          await runWebUiHarness(
            'test/support/web_ui_settings_harness.mjs',
            <String, Object?>{
              'url': 'http://127.0.0.1:${admin.port}/',
              'token': 'tok',
            },
          );
      final String reason = '${r.stdout}\n${r.stderr}';
      final Map<String, dynamic> out =
          jsonDecode(r.stdout.trim().split('\n').last) as Map<String, dynamic>;
      expect(out['stale'], <String, Object?>{
        'deviceName': 'renamed',
        'scanPrune': false,
        'uploadLimitKbps': 77,
      }, reason: reason);
      expect(out['filled'], everyElement(isNotEmpty), reason: reason);
      expect(out['cleared'], everyElement(isEmpty), reason: reason);
      // 密码旁的提示与真正保存的结果一致：清空地址会清掉密码；没改地址就留着。
      expect(out['qbNotes'], <Matcher>[
        contains('leave empty to keep'),
        contains('address changed'),
        contains('leave empty to keep'),
      ], reason: reason);
      expect(out['qbPasswordAfterClear'], isFalse, reason: reason);
      final Map<String, dynamic> rejected =
          out['rejected'] as Map<String, dynamic>;
      expect(rejected, hasLength(5), reason: reason);
      rejected.forEach((String id, Object? v) {
        expect((v! as Map<String, dynamic>)['unchanged'], isTrue, reason: '$v');
        expect(
          (v as Map<String, dynamic>)['message'],
          contains('cannot be empty'),
          reason: id,
        );
      });
      expect(out['cards'], <String, Object?>{
        'publicUrls': <String>['https://nas.example.com'],
        'p2pRelays': <String>['https://relay.example.com'],
        'username': 'me',
        'jimaku': false,
      }, reason: reason);
      expect(out['reentered'], isTrue, reason: reason);
      expect(out['reenteredCard'], 'https://two.example.com', reason: reason);
      expect(out['keptEdit'], 'typing', reason: reason);
      expect(out['keptSave'], <String, Object?>{
        'deviceName': 'typing',
        'subtitleLanguage': 'ja',
        'qbittorrent': 'http://qb2:8080',
        'qbPasswordSet': true,
      }, reason: reason);
      expect(out['indexersMerged'], <List<Object>>[
        <Object>['A2', 7, true],
        <Object>['B', 100, true],
        <Object>['D', 100, false],
      ], reason: reason);
      expect(out['indexersReentered'], isTrue, reason: reason);
      expect(out['indexersKept'], isTrue, reason: reason);
      expect(out['indexersKeptSave'], <List<Object>>[
        <Object>['typing', 9, true],
        <Object>['B2', 100, true],
        <Object>['D', 100, false],
      ], reason: reason);
      expect(out['indexerLost'], contains('response lost'), reason: reason);
      expect(out['indexerResent'], <List<Object>>[
        <Object>['typing', 9, true],
        <Object>['B2', 100, true],
        <Object>['D', 100, false],
        <Object>['E', 5, true],
      ], reason: reason);
      expect(out['btSite'], <String, Object?>{
        'name': 'Renamed',
        'enabled': false,
        'domains': <String>['tv'],
      }, reason: reason);
      expect(out['ankiMerged'], <String, Object?>{
        'deck': 'Mining',
        'tags': 'mine',
        'Word': '{expression}',
        'Meaning': '{sentence}',
      }, reason: reason);
      expect(out['ankiReentered'], isTrue, reason: reason);
      expect(out['ankiKept'], 'typing', reason: reason);
      expect(out['ankiKeptSave'], <String, Object?>{
        'deck': 'Default',
        'tags': 'typing',
        'Word': '{reading}',
        'Meaning': '{glossary}',
      }, reason: reason);
      expect(out['ankiUnknownField'], 400, reason: reason);
      expect(out['asked'], isTrue, reason: reason);
      expect(out['cancelled'], isTrue, reason: reason);
      expect(out['confirmed'], 0, reason: reason);
      expect(r.exitCode, 0, reason: reason);
    },
    skip: webUiBrowserSkipReason(),
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
