import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_online_services_banner.dart';
import 'package:fushi/src/media/video/video_online_services_preferences.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_config.dart';
import 'package:fushi_engine/media/video/subtitle/open_subtitles_client.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/profile/profile_keys.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_core/fushi_core.dart';
import '../../helpers/glass_unwrap.dart';

void main() {
  late FushiDatabase db;
  late PreferencesRepository preferences;

  late String embeddedKeyBackup;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    await db.prefsCore.load();
    preferences = PreferencesRepository(db);
    // 内置密钥是**构建期注入**的：本机 worktree 是空桩、CI 注入真值。
    // 而 `effectiveApiKey` 在用户没填 key 时会回落到它 —— 不钉死的话，
    // 「OpenSubtitles 是否就绪」在两个环境里结论相反，本用例本机绿、CI 红。
    // 这里要钉的是「四项配齐才收起提醒」的逻辑，与本机有没有内置密钥无关。
    embeddedKeyBackup = OpenSubtitlesConfig.embeddedApiKey;
    OpenSubtitlesConfig.embeddedApiKey = '';
  });
  tearDown(() async {
    OpenSubtitlesConfig.embeddedApiKey = embeddedKeyBackup;
    preferences.dispose();
    await db.close();
  });

  test(
    'reminder hides only when the optional video services are configured',
    () async {
      expect(shouldShowVideoOnlineServicesReminder(preferences), isTrue);
      await preferences.setPref(kVideoAniDbHashEnabledPref, true);
      expect(shouldShowVideoOnlineServicesReminder(preferences), isTrue);
      await preferences.setPref(kVideoAniDbUsernamePref, 'tester');
      expect(shouldShowVideoOnlineServicesReminder(preferences), isTrue);
      await preferences.setPref(kVideoAniDbPasswordPref, 'password');
      await preferences.setPref(kVideoAniDbUdpApiKeyPref, 'udp-key');
      expect(shouldShowVideoOnlineServicesReminder(preferences), isTrue);
      await preferences.setJimakuApiKey('jimaku-key');
      expect(shouldShowVideoOnlineServicesReminder(preferences), isTrue);
      await preferences.setVideoSubtitleOpenSubtitlesConfig(
        OpenSubtitlesConfig(apiKey: 'subtitle-key'),
      );
      expect(shouldShowVideoOnlineServicesReminder(preferences), isFalse);
      await preferences.setJimakuEnabled(false);
      expect(shouldShowVideoOnlineServicesReminder(preferences), isTrue);
      await preferences.setJimakuEnabled(true);
      await preferences.setVideoSubtitleOpenSubtitlesConfig(
        OpenSubtitlesConfig(apiKey: 'subtitle-key', enabled: false),
      );
      expect(shouldShowVideoOnlineServicesReminder(preferences), isTrue);
      await preferences.setVideoSubtitleOpenSubtitlesConfig(
        OpenSubtitlesConfig(apiKey: 'subtitle-key'),
      );
      await preferences.setPref(kVideoAniDbHashEnabledPref, false);
      expect(shouldShowVideoOnlineServicesReminder(preferences), isTrue);
    },
  );

  // BUG-2586：AniDB 就绪与设置页状态、协调器同一判据——自定义客户端名不合规
  // 时登录根本发不出去，不能只看账号密码填没填。
  test(
    'reminder stays while a custom AniDB client identity is unusable',
    () async {
      await preferences.setPref(kVideoAniDbHashEnabledPref, true);
      await preferences.setPref(kVideoAniDbUsernamePref, 'tester');
      await preferences.setPref(kVideoAniDbPasswordPref, 'password');
      await preferences.setPref(kVideoAniDbUdpApiKeyPref, 'udp-key');
      await preferences.setJimakuApiKey('jimaku-key');
      await preferences.setVideoSubtitleOpenSubtitlesConfig(
        OpenSubtitlesConfig(apiKey: 'subtitle-key'),
      );
      expect(
        shouldShowVideoOnlineServicesReminder(preferences),
        isFalse,
        reason: '客户端留空走内置 fushiplayer，账号齐即就绪',
      );
      await preferences.setPref(kVideoMetadataAniDbClientNamePref, 'customapp');
      expect(
        shouldShowVideoOnlineServicesReminder(preferences),
        isTrue,
        reason: '自定义客户端没填版本，UDP 配置不可用',
      );
      await preferences.setPref(kVideoMetadataAniDbClientVersionPref, '2');
      expect(shouldShowVideoOnlineServicesReminder(preferences), isFalse);
    },
  );

  test(
    'permanent dismissal survives reload and excludes profile snapshots',
    () async {
      await preferences.setPref(kVideoAniDbHashEnabledPref, true);
      await preferences.setPref(kVideoAniDbUsernamePref, 'tester');
      await preferences.setPref(kVideoAniDbPasswordPref, ' password ');
      await preferences.setPref(kVideoAniDbUdpApiKeyPref, 'udp-key');
      await preferences.setJimakuApiKey('jimaku-key');
      await preferences.setVideoSubtitleOpenSubtitlesConfig(
        OpenSubtitlesConfig(apiKey: 'subtitle-key'),
      );
      await dismissVideoOnlineServicesReminder(preferences);
      final PreferencesRepository reloaded = PreferencesRepository(db);
      addTearDown(reloaded.dispose);
      await reloaded.loadFromDb();
      expect(shouldShowVideoOnlineServicesReminder(reloaded), isFalse);
      expect(
        reloaded.getPref(kVideoAniDbHashEnabledPref, defaultValue: false),
        isTrue,
      );
      expect(
        reloaded.getPref(kVideoAniDbUsernamePref, defaultValue: ''),
        'tester',
      );
      expect(
        reloaded.getPref(kVideoAniDbPasswordPref, defaultValue: ''),
        ' password ',
      );
      expect(reloaded.jimakuApiKey, 'jimaku-key');
      expect(reloaded.jimakuEnabled, isTrue);
      expect(reloaded.videoSubtitleOpenSubtitlesConfig.apiKey, 'subtitle-key');
      expect(reloaded.videoSubtitleOpenSubtitlesConfig.enabled, isTrue);
      expect(
        ProfileKeys.isExcludedPref(kVideoOnlineServicesSetupDismissedPref),
        isTrue,
      );
      await reloaded.setPref(kVideoAniDbHashEnabledPref, false);
      expect(shouldShowVideoOnlineServicesReminder(reloaded), isFalse);
    },
  );

  testWidgets('narrow banner actions and dismissal survive widget recreation', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    int registrations = 0;
    Widget buildBanner() => MaterialApp(
      home: Scaffold(
        body: VideoOnlineServicesBanner(
          preferences: preferences,
          onRegister: () async {
            registrations++;
          },
          onOpenSettings: () async {},
        ),
      ),
    );
    await tester.pumpWidget(buildBanner());
    expect(tester.takeException(), isNull);
    await tester.tap(find.text(t.video_online_services_setup_register));
    expect(registrations, 1);
    final TextButton dismiss = tester.widget<TextButton>(
      glassUnwrap<TextButton>(
        find.ancestor(
          of: find.text(t.video_online_services_setup_dismiss),
          matching: find.byType(TextButton),
        ),
      ),
    );
    await tester.runAsync(() async {
      await (dismiss.onPressed! as Future<void> Function())();
    });
    await tester.pumpAndSettle();
    expect(find.text(t.video_online_services_setup_title), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(buildBanner());
    expect(find.text(t.video_online_services_setup_title), findsNothing);
  });

  testWidgets('dismissal updates every mounted video section immediately', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Column(
              children: <Widget>[
                for (final String section in <String>['home', 'series'])
                  VideoOnlineServicesBanner(
                    key: ValueKey<String>(section),
                    preferences: preferences,
                    onRegister: () async {},
                    onOpenSettings: () async {},
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    expect(find.text(t.video_online_services_setup_title), findsNWidgets(2));
    await tester.runAsync(
      () => dismissVideoOnlineServicesReminder(preferences),
    );
    await tester.pumpAndSettle();
    expect(find.text(t.video_online_services_setup_title), findsNothing);
  });

  testWidgets('returning from settings immediately hides configured reminder', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VideoOnlineServicesBanner(
            preferences: preferences,
            onRegister: () async {},
            onOpenSettings: () async {
              await preferences.setPref(kVideoAniDbUsernamePref, 'tester');
              await preferences.setPref(kVideoAniDbPasswordPref, 'password');
              await preferences.setPref(kVideoAniDbUdpApiKeyPref, 'udp-key');
              await preferences.setPref(kVideoAniDbHashEnabledPref, true);
              await preferences.setJimakuApiKey('jimaku-key');
              await preferences.setVideoSubtitleOpenSubtitlesConfig(
                OpenSubtitlesConfig(apiKey: 'subtitle-key'),
              );
            },
          ),
        ),
      ),
    );
    final FilledButton settings = tester.widget<FilledButton>(
      glassUnwrap<FilledButton>(
        find.ancestor(
          of: find.text(t.video_online_services_setup_settings),
          matching: find.byType(FilledButton),
        ),
      ),
    );
    await tester.runAsync(() async {
      await (settings.onPressed! as Future<void> Function())();
    });
    await tester.pumpAndSettle();
    expect(find.text(t.video_online_services_setup_title), findsNothing);
  });
}
