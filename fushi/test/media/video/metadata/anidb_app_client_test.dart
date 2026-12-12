import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/media/video/metadata/anidb_app_client.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_config.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi_core/fushi_core.dart';

void main() {
  test('bundled registration supplies only the application identity', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    await db.prefsCore.load();
    addTearDown(db.close);
    final PreferencesRepository prefs = PreferencesRepository(db);
    addTearDown(prefs.dispose);
    final VideoSourceScrapeGlobalConfig config =
        VideoSourceScrapeGlobalConfig.fromPreferences(
          prefs,
          resolvedTmdbApiKey: '',
          uiLocaleTag: 'en-US',
        );
    expect(config.anidbClientName, 'fushiplayer');
    expect(config.anidbClientVersion, 1);
    // BUG-2623：HTTP 使用独立登记的随包身份，不需要个人登录。
    expect(config.anidbHttpClientName, 'fushiplayerhttp');
    expect(config.anidbHttpClientVersion, 1);
    expect(config.anidbHttpClientConfigured, isTrue);
    expect(config.anidbUsername, isEmpty);
    expect(config.anidbPassword, isEmpty);
    expect(config.hashEnabled, isTrue, reason: 'UDP 已加密，哈希识别默认开');
    expect(config.anidbUdpConfig.isAvailable, isFalse);
    await prefs.setPref(kVideoAniDbUsernamePref, 'myaccount');
    await prefs.setPref(kVideoAniDbPasswordPref, ' my password ');
    await prefs.setPref(kVideoAniDbUdpApiKeyPref, 'udp-key');
    final VideoSourceScrapeGlobalConfig personal =
        VideoSourceScrapeGlobalConfig.fromPreferences(
          prefs,
          resolvedTmdbApiKey: '',
          uiLocaleTag: 'en-US',
        );
    expect(personal.anidbUdpConfig.isAvailable, isTrue);
    expect(personal.anidbPassword, ' my password ');
    expect(personal.hashEnabled, isTrue);
    expect(personal.anidbHashReady, isTrue);
  });

  test(
    'custom identity overrides the pair and never borrows bundled version',
    () {
      final AniDbAppClientIdentity custom = resolveAniDbAppClient(
        customName: ' customclient ',
        customVersion: 7,
      );
      expect(custom.name, 'customclient');
      expect(custom.version, 7);
      expect(
        resolveAniDbAppClient(
          customName: 'customclient',
          customVersion: null,
        ).version,
        isNull,
      );
      final AniDbAppClientIdentity reset = resolveAniDbAppClient(
        customName: '',
        customVersion: 999,
      );
      expect(reset.name, kBundledAniDbClient.name);
      expect(reset.version, kBundledAniDbClient.version);
    },
  );

  test('bundled UDP identity is never borrowed for the HTTP API', () {
    final AniDbAppClients bundled = resolveAniDbAppClients(
      customName: '  ',
      customVersion: 5,
    );
    expect(bundled.udp.name, kBundledAniDbClient.name);
    expect(bundled.udp.version, kBundledAniDbClient.version);
    expect(bundled.http.name, kBundledAniDbHttpClient.name);
    expect(bundled.http.version, kBundledAniDbHttpClient.version);
    expect(bundled.http.isUsable, isTrue);
    expect(bundled.http.name, isNot(bundled.udp.name));

    final AniDbAppClients custom = resolveAniDbAppClients(
      customName: 'customapp',
      customVersion: 4,
    );
    expect(custom.udp.name, 'customapp');
    expect(custom.http.name, 'customapp');
    expect(custom.http.version, 4);
    expect(custom.http.isComplete, isTrue);

    // 注入 HTTP 身份不能改变 UDP 身份。
    final AniDbAppClients registered = resolveAniDbAppClients(
      customName: '',
      customVersion: null,
      bundledHttp: const AniDbAppClientIdentity(name: 'fushihttp', version: 1),
    );
    expect(registered.http.name, 'fushihttp');
    expect(registered.udp.name, kBundledAniDbClient.name);
  });

  test(
    'Shoko client names are never usable, in settings or in the provider gate',
    () async {
      for (final String reserved in <String>['AnimePlugin', ' ommserver ']) {
        final AniDbAppClientIdentity identity = AniDbAppClientIdentity(
          name: reserved,
          version: 1,
        );
        expect(identity.isComplete, isTrue, reason: reserved);
        expect(identity.isUsable, isFalse, reason: reserved);
      }
      expect(
        const AniDbAppClientIdentity(name: 'customapp', version: 1).isUsable,
        isTrue,
      );

      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      await db.prefsCore.load();
      addTearDown(db.close);
      final PreferencesRepository prefs = PreferencesRepository(db);
      addTearDown(prefs.dispose);
      await prefs.setPref(kVideoMetadataAniDbClientNamePref, 'animeplugin');
      await prefs.setPref(kVideoMetadataAniDbClientVersionPref, '1');
      final VideoSourceScrapeGlobalConfig config =
          VideoSourceScrapeGlobalConfig.fromPreferences(
            prefs,
            resolvedTmdbApiKey: '',
            uiLocaleTag: 'en-US',
          );
      // 设置页状态行与 provider 发请求前的闸同一判据：冒用 Shoko 名 = 未登记。
      expect(config.anidbHttpClientName, 'animeplugin');
      expect(config.anidbHttpClientConfigured, isFalse);
    },
  );

  test('an unregistered build cannot invent a client identity', () {
    final AniDbAppClientIdentity pending = resolveAniDbAppClient(
      customName: '',
      customVersion: 1,
      bundled: const AniDbAppClientIdentity.unregistered(),
    );
    expect(pending.name, isEmpty);
    expect(pending.version, isNull);
  });
}
