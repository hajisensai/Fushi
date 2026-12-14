import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/video/video_settings_actions.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/metadata/anidb_udp_file_client.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_config.dart';

/// 「测试 AniDB 登录」缺项提示要点名真正缺的栏位：曾经一律提示「用户名、密码及
/// 已注册的客户端名称/版本」，用户只缺 UDP API Key 时被引去填本该留空的客户端。
void main() {
  Future<PreferencesRepository> openPrefs() async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    await db.prefsCore.load();
    addTearDown(db.close);
    final PreferencesRepository prefs = PreferencesRepository(db);
    addTearDown(prefs.dispose);
    return prefs;
  }

  AnidbUdpConfig udpOf(PreferencesRepository prefs) =>
      VideoSourceScrapeGlobalConfig.fromPreferences(
        prefs,
        resolvedTmdbApiKey: '',
        uiLocaleTag: 'en-US',
      ).anidbUdpConfig;

  test(
    'only the UDP API key missing names just the key, not the client',
    () async {
      final PreferencesRepository prefs = await openPrefs();
      await prefs.setPref(kVideoAniDbUsernamePref, 'tester');
      await prefs.setPref(kVideoAniDbPasswordPref, 'secret');
      // 客户端名称 / 版本留空 = 随包身份，本身是完整的。
      final AnidbUdpConfig udp = udpOf(prefs);

      expect(udp.credentialGaps, <AnidbUdpCredentialGap>[
        AnidbUdpCredentialGap.apiKey,
      ]);
      expect(udp.isAvailable, isFalse);
      final String message = aniDbLoginMissingMessage(udp.credentialGaps);
      expect(message, contains(t.video_anidb_udp_api_key));
      expect(message, isNot(contains(t.video_anidb_login_test_missing_client)));
      expect(message, isNot(contains(t.video_anidb_username)));
    },
  );

  test('empty settings list every user field in page order', () async {
    final PreferencesRepository prefs = await openPrefs();
    final AnidbUdpConfig udp = udpOf(prefs);

    expect(udp.credentialGaps, <AnidbUdpCredentialGap>[
      AnidbUdpCredentialGap.username,
      AnidbUdpCredentialGap.password,
      AnidbUdpCredentialGap.apiKey,
    ]);
    expect(
      aniDbLoginMissingMessage(udp.credentialGaps),
      t.video_anidb_login_test_missing(
        fields: <String>[
          t.video_anidb_username,
          t.video_anidb_password,
          t.video_anidb_udp_api_key,
        ].join(t.video_anidb_login_test_missing_separator),
      ),
    );
  });

  test(
    'custom client name without a version is reported as the client',
    () async {
      final PreferencesRepository prefs = await openPrefs();
      await prefs.setPref(kVideoAniDbUsernamePref, 'tester');
      await prefs.setPref(kVideoAniDbPasswordPref, 'secret');
      await prefs.setPref(kVideoAniDbUdpApiKeyPref, 'udp-key');
      await prefs.setPref(kVideoMetadataAniDbClientNamePref, 'myclient');
      final AnidbUdpConfig udp = udpOf(prefs);

      expect(udp.credentialGaps, <AnidbUdpCredentialGap>[
        AnidbUdpCredentialGap.client,
      ]);
    },
  );

  test('complete credentials have no gaps and are available', () async {
    final PreferencesRepository prefs = await openPrefs();
    await prefs.setPref(kVideoAniDbUsernamePref, 'tester');
    await prefs.setPref(kVideoAniDbPasswordPref, 'secret');
    await prefs.setPref(kVideoAniDbUdpApiKeyPref, 'udp-key');
    final AnidbUdpConfig udp = udpOf(prefs);

    expect(udp.credentialGaps, isEmpty);
    expect(udp.isAvailable, isTrue);
  });
}
