import 'dart:convert';
import 'dart:ui' show PlatformDispatcher;

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/music/lyrics/karaoke/karaoke_display_options.dart';
import 'package:fushi/src/media/music/lyrics/karaoke/karaoke_stage_plan.dart'
    show MusicAssRenderPreference;
import 'package:fushi/src/media/music/music_adopt_offers.dart'
    show MusicAdoptMode;
import 'package:fushi/src/media/music/music_preferences.dart';
import 'package:fushi/src/media/music/music_transition.dart';
import 'package:fushi/src/media/music/music_resume.dart';
import 'package:fushi/src/models/preference_keys.dart'
    show kKnownPreferenceKeys;
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/prefs/app_pref_keys.dart'
    show
        kMusicDeviceLibraryHiddenPref,
        kMusicLyricsAlignPref,
        kMusicLyricsBackdropBlurPref,
        kMusicLyricsFontScalePref,
        kMusicLyricsInactiveLinesPref,
        kMusicLyricsLineSweepPref,
        kMusicLyricsSyllableHighlightPref,
        kMusicPlayOpensPlayerPref,
        kMusicAdoptDiscoveredPref;
import 'package:fushi/src/prefs/fushi_pref_registry.dart'
    show isKnownPreferenceKey, kFushiPrefRegistry;
import 'package:fushi/src/profile/profile_keys.dart' show ProfileKeys;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/music/apple_music/apple_music_catalog_client.dart'
    show appleMusicStorefrontForCountry;
import 'package:fushi_engine/media/music/library/music_playlist_sort.dart';
import 'package:fushi_engine/media/music/server/subsonic_server_config.dart';

import '../helpers/pref_defaults.dart';

/// #5573 契约测试：钉住 `MusicPreferences` 全部存储键名、默认值、序列化格式、
/// 只读快照拦截、单缓存通知与 Profile / 同步 / 备份通道策略，防止拆分过程中发生任何漂移。
const Set<String> kExpectedMusicPreferenceKeys = <String>{
  'music_acoustid_api_key',
  'music_adopt_discovered',
  'music_apple_music_connected',
  'music_apple_music_enabled',
  'music_apple_music_storefront',
  'music_audio_device',
  'music_crossfade_continuous',
  'music_crossfade_ms',
  'music_desktop_lyrics',
  'music_device_library_hidden',
  'music_dsd_pcm_rate',
  'music_effects_balance',
  'music_effects_bass_db',
  'music_effects_bass_hz',
  'music_effects_limiter',
  'music_effects_mono',
  'music_effects_swap_channels',
  'music_effects_treble_db',
  'music_effects_treble_hz',
  'music_effects_width',
  'music_eq_enabled',
  'music_eq_gains',
  'music_eq_preamp_db',
  'music_eq_preset',
  'music_exclusive_output',
  'music_gapless',
  'music_karaoke_ass_render',
  'music_listening_counts_as_study',
  'music_loudness_scan',
  'music_lyrics_align',
  'music_lyrics_backdrop_animate',
  'music_lyrics_backdrop_blur',
  'music_lyrics_backdrop_saturation',
  'music_lyrics_backdrop_style',
  'music_lyrics_blur_inactive',
  'music_lyrics_font_scale',
  'music_lyrics_inactive_lines',
  'music_lyrics_layout',
  'music_lyrics_line_sweep',
  'music_lyrics_lookup_pause',
  'music_lyrics_media_session',
  'music_lyrics_mv_backdrop',
  'music_lyrics_online',
  'music_lyrics_providers',
  'music_lyrics_show_romanization',
  'music_lyrics_show_ruby',
  'music_lyrics_show_translation',
  'music_lyrics_syllable_highlight',
  'music_online_sources',
  'music_play_opens_player',
  'music_playlist_sort',
  'music_plugin_quality',
  'music_replaygain',
  'music_replaygain_preamp_db',
  'music_resume_mode',
  'music_server_library_mix',
  'music_server_max_bitrate',
  'music_speed',
  'music_subsonic_servers',
  'music_subtitle_vocal_separation',
  'music_transition_mode',
  'music_vgmdb_enabled',
  'music_visualizer_ai_theme_auto',
  'music_visualizer_background',
  'music_visualizer_font_scale',
  'music_visualizer_intensity',
  'music_visualizer_mode',
  'music_visualizer_random',
  'music_visualizer_subtitle_content',
  'music_visualizer_subtitle_font',
  'music_visualizer_subtitle_font_scale',
  'music_visualizer_subtitle_hide',
  'music_visualizer_tunings',
  'music_volume',
  'music_youtube_enabled',
};

void main() {
  late FushiDatabase db;
  late PreferencesRepository repo;
  late MusicPreferences music;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    repo = PreferencesRepository(db);
    await repo.loadFromDb();
    music = MusicPreferences(repo);
  });

  tearDown(() async {
    repo.dispose();
    await db.close();
  });

  group('MusicPreferences key-name & default-value contract', () {
    test('typed PrefKey names and defaults stay frozen', () {
      expect(kMusicDeviceLibraryHiddenPref.name, 'music_device_library_hidden');
      expect(kMusicDeviceLibraryHiddenPref.defaultValue, '');
      expect(kMusicPlayOpensPlayerPref.name, 'music_play_opens_player');
      expect(kMusicPlayOpensPlayerPref.defaultValue, isFalse);
      expect(kMusicAdoptDiscoveredPref.name, 'music_adopt_discovered');
      expect(kMusicAdoptDiscoveredPref.defaultValue, 'ask');
      expect(kMusicPlaylistSortPref.name, 'music_playlist_sort');
      expect(kMusicPlaylistSortPref.defaultValue, MusicPlaylistSort.name.wire);
      expect(kMusicLyricsInactiveLinesPref.name, 'music_lyrics_inactive_lines');
      expect(kMusicLyricsInactiveLinesPref.defaultValue, 'blur');
      expect(kMusicLyricsFontScalePref.name, 'music_lyrics_font_scale');
      expect(kMusicLyricsFontScalePref.defaultValue, 1.0);
      expect(kMusicLyricsAlignPref.name, 'music_lyrics_align');
      expect(kMusicLyricsAlignPref.defaultValue, 'start');
      expect(
        kMusicLyricsSyllableHighlightPref.name,
        'music_lyrics_syllable_highlight',
      );
      expect(kMusicLyricsSyllableHighlightPref.defaultValue, isTrue);
      expect(kMusicLyricsLineSweepPref.name, 'music_lyrics_line_sweep');
      expect(kMusicLyricsLineSweepPref.defaultValue, isTrue);
      expect(kMusicLyricsBackdropBlurPref.name, 'music_lyrics_backdrop_blur');
      expect(kMusicLyricsBackdropBlurPref.defaultValue, 1.0);
    });

    test('empty store returns exact documented defaults for every getter', () {
      final MusicPreferences empty = MusicPreferences(emptyPrefsView());
      for (final MusicPreferences target in <MusicPreferences>[music, empty]) {
        expect(target.musicGapless, isTrue);
        expect(target.musicResumeMode, MusicResumeMode.longTracks);
        expect(target.musicReplayGain, isTrue);
        expect(target.musicLyricsOnline, isTrue);
        expect(target.musicLyricsProvidersRaw, '');
        expect(target.musicAcoustidApiKey, '');
        expect(target.musicEqEnabled, isFalse);
        expect(target.musicEqGains, '');
        expect(target.musicEqPreset, '');
        expect(target.musicEqPreampDb, 0.0);
        expect(target.musicEffectsBassDb, 0.0);
        expect(target.musicEffectsBassHz, 100);
        expect(target.musicEffectsTrebleDb, 0.0);
        expect(target.musicEffectsTrebleHz, 8000);
        expect(target.musicEffectsBalance, 0.0);
        expect(target.musicEffectsWidth, 1.0);
        expect(target.musicEffectsMono, isFalse);
        expect(target.musicEffectsSwapChannels, isFalse);
        expect(target.musicEffectsLimiter, isFalse);
        expect(target.musicSubsonicServers, isEmpty);
        expect(target.musicServerLibraryMix, isEmpty);
        expect(target.musicDeviceLibraryHidden, isEmpty);
        expect(target.musicPlayOpensPlayer, isFalse);
        expect(target.musicPlaylistSort, MusicPlaylistSort.name);
        expect(target.musicSubtitleVocalSeparation, isEmpty);
        expect(target.musicServerMaxBitrate, 0);
        expect(target.musicPluginQualityWire, isNull);
        expect(target.musicAppleMusicEnabled, isFalse);
        expect(target.musicYoutubeEnabled, isFalse);
        expect(target.musicAppleMusicConnected, isFalse);
        expect(
          target.musicAppleMusicStorefront,
          appleMusicStorefrontForCountry(
            PlatformDispatcher.instance.locale.countryCode,
          ),
        );
        expect(target.musicOnlineSourcesRaw, '');
        expect(target.musicVgmdbEnabled, isFalse);
        expect(target.musicLyricsLookupPause, isTrue);
        expect(target.musicLyricsInactiveLines, KaraokeInactiveLines.blur);
        expect(target.musicLyricsFontScale, 1.0);
        expect(target.musicLyricsAlign, KaraokeLyricsAlign.start);
        expect(target.musicLyricsSyllableHighlight, isTrue);
        expect(target.musicLyricsLineSweep, isTrue);
        expect(target.musicLyricsDisplay, const KaraokeLyricsDisplay());
        expect(target.musicLyricsShowTranslation, isTrue);
        expect(target.musicLyricsShowRomanization, isTrue);
        expect(target.musicLyricsShowRuby, isTrue);
        expect(target.musicDesktopLyrics, isFalse);
        expect(target.musicLyricsMediaSession, isTrue);
        expect(target.musicListeningCountsAsStudy, isFalse);
        expect(target.musicKaraokeAssRender, MusicAssRenderPreference.auto);
        expect(target.musicLyricsBackdropAnimate, isTrue);
        expect(target.musicLyricsMvBackdrop, isTrue);
        expect(target.musicLyricsBackdropStyle, 'pixi');
        expect(target.hasStoredMusicLyricsBackdropStyle, isFalse);
        expect(target.musicLyricsBackdropSaturation, 1.0);
        expect(target.musicLyricsBackdropBlur, 1.0);
        expect(target.musicLyricsLayout, 'split');
        expect(target.musicVisualizerMode, 'classic');
        expect(target.musicVisualizerRandom, isFalse);
        expect(target.musicVisualizerAiThemeAuto, isFalse);
        expect(target.musicVisualizerFontScale, 1.0);
        expect(target.musicVisualizerIntensity, 'normal');
        expect(target.musicVisualizerSubtitleContent, 'translation');
        expect(target.musicVisualizerSubtitleHide, isFalse);
        expect(target.musicVisualizerSubtitleFontScale, 1.0);
        expect(target.musicVisualizerSubtitleFont, 'inherit');
        expect(target.musicVisualizerBackground, 'fluid');
        expect(target.musicVisualizerTunings, isEmpty);
        expect(target.musicReplayGainPreampDb, 0.0);
        expect(target.musicLoudnessScan, isTrue);
        expect(target.musicExclusiveOutput, isFalse);
        expect(target.musicAudioDevice, 'auto');
        expect(target.musicVolume, 100.0);
        expect(target.musicSpeed, 1.0);
        expect(target.musicDsdPcmRate, 176400);
        expect(target.musicTransitionMode, MusicTransitionMode.off);
        expect(target.musicCrossfadeMs, kMusicDefaultCrossfadeMs);
        expect(target.musicCrossfadeContinuous, isFalse);
      }
    });

    test(
      'every setter writes the exact frozen key name & round-trips across reload',
      () async {
        final SubsonicServerConfig server = SubsonicServerConfig(
          id: 'srv1',
          name: 'Navidrome',
          serverUrl: Uri.parse('https://music.example.com'),
          username: 'alice',
          apiKey: 'secret-key',
        );

        await music.setMusicGapless(false);
        await music.setMusicResumeMode(MusicResumeMode.all);
        await music.setMusicReplayGain(false);
        await music.setMusicLyricsOnline(false);
        await music.setMusicLyricsProvidersRaw(
          '[{"id":"lrclib","enabled":true}]',
        );
        await music.setMusicAcoustidApiKey('  acoustid-token  ');
        await music.setMusicEqEnabled(true);
        await music.setMusicEqGains('1,2,3,0,0,0,0,0,0,0');
        await music.setMusicEqPreset('rock');
        await music.setMusicEqPreampDb(-2.5);
        await music.setMusicEffectsBassDb(3.5);
        await music.setMusicEffectsBassHz(80);
        await music.setMusicEffectsTrebleDb(-1.5);
        await music.setMusicEffectsTrebleHz(10000);
        await music.setMusicEffectsBalance(0.25);
        await music.setMusicEffectsWidth(1.5);
        await music.setMusicEffectsMono(true);
        await music.setMusicEffectsSwapChannels(true);
        await music.setMusicEffectsLimiter(true);
        await music.setMusicSubsonicServers(<SubsonicServerConfig>[server]);
        await music.setMusicServerLibraryMix(<String>{'s2', 's1'});
        await music.setMusicDeviceLibraryHidden(<String>{'h2', 'h1'});
        await music.setMusicPlayOpensPlayer(true);
        await music.setMusicAdoptMode(MusicAdoptMode.always);
        await music.setMusicPlaylistSort(MusicPlaylistSort.manual);
        await music.setMusicSubtitleVocalSeparation('music:track:1', false);
        await music.setMusicServerMaxBitrate(320);
        await music.setMusicPluginQualityWire('hires');
        await music.setMusicAppleMusicEnabled(true);
        await music.setMusicYoutubeEnabled(true);
        await music.setMusicAppleMusicConnected(true);
        await music.setMusicAppleMusicStorefront('US');
        await music.setMusicOnlineSourcesRaw(
          '[{"id":"apple-music","enabled":true}]',
        );
        await music.setMusicVgmdbEnabled(true);
        await music.setMusicLyricsLookupPause(false);
        await music.setMusicLyricsInactiveLines(KaraokeInactiveLines.hidden);
        await music.setMusicLyricsFontScale(1.3);
        await music.setMusicLyricsAlign(KaraokeLyricsAlign.center);
        await music.setMusicLyricsSyllableHighlight(false);
        await music.setMusicLyricsLineSweep(false);
        await music.setMusicLyricsShowTranslation(false);
        await music.setMusicLyricsShowRomanization(false);
        await music.setMusicLyricsShowRuby(false);
        await music.setMusicDesktopLyrics(true);
        await music.setMusicLyricsMediaSession(false);
        await music.setMusicListeningCountsAsStudy(true);
        await music.setMusicKaraokeAssRender(MusicAssRenderPreference.original);
        await music.setMusicLyricsBackdropAnimate(false);
        await music.setMusicLyricsMvBackdrop(false);
        await music.setMusicLyricsBackdropStyle('mesh');
        await music.setMusicLyricsBackdropSaturation(1.4);
        await music.setMusicLyricsBackdropBlur(0.5);
        await music.setMusicLyricsLayout('stage');
        await music.setMusicVisualizerMode('diorama');
        await music.setMusicVisualizerRandom(true);
        await music.setMusicVisualizerAiThemeAuto(true);
        await music.setMusicVisualizerFontScale(1.2);
        await music.setMusicVisualizerIntensity('chaotic');
        await music.setMusicVisualizerSubtitleContent('both');
        await music.setMusicVisualizerSubtitleHide(true);
        await music.setMusicVisualizerSubtitleFontScale(1.1);
        await music.setMusicVisualizerSubtitleFont('serif');
        await music.setMusicVisualizerBackground('nebula');
        await music.setMusicVisualizerTuning('classic', <String, Object?>{
          'speed': 2,
        });
        await music.setMusicReplayGainPreampDb(4.0);
        await music.setMusicLoudnessScan(false);
        await music.setMusicExclusiveOutput(true);
        await music.setMusicAudioDevice('wasapi/dac');
        await music.setMusicVolume(75.0);
        await music.setMusicSpeed(1.25);
        await music.setMusicDsdPcmRate(352800);
        await music.setMusicTransitionMode(MusicTransitionMode.smart);
        await music.setMusicCrossfadeMs(3000);
        await music.setMusicCrossfadeContinuous(true);

        // Every written DB row matches the exact expected key set (all 74 writable keys;
        // the 75th key `music_lyrics_blur_inactive` is legacy read-only).
        final Map<String, String> allRows = await db.getAllPrefs();
        final Set<String> writtenMusicKeys = allRows.keys
            .where((String k) => k.startsWith('music_'))
            .toSet();
        expect(
          writtenMusicKeys,
          kExpectedMusicPreferenceKeys.difference(const <String>{
            'music_lyrics_blur_inactive',
          }),
        );

        // Verify exact serialized formats on key storage values.
        expect(
          PrefCodec.decode<String>(allRows['music_acoustid_api_key']!, ''),
          'acoustid-token',
        );
        expect(
          PrefCodec.decode<String>(allRows['music_server_library_mix']!, ''),
          '["s1","s2"]',
        );
        expect(
          PrefCodec.decode<String>(allRows['music_device_library_hidden']!, ''),
          '["h1","h2"]',
        );
        expect(
          jsonDecode(
            PrefCodec.decode<String>(
              allRows['music_subtitle_vocal_separation']!,
              '',
            ),
          ),
          <String, Object?>{'music:track:1': false},
        );
        expect(
          jsonDecode(
            PrefCodec.decode<String>(allRows['music_visualizer_tunings']!, ''),
          ),
          <String, Object?>{
            'classic': <String, Object?>{'speed': 2},
          },
        );

        // Reload into a fresh repository and verify full round-trip parity.
        final PreferencesRepository freshRepo = PreferencesRepository(db);
        addTearDown(freshRepo.dispose);
        await freshRepo.loadFromDb();
        final MusicPreferences fresh = MusicPreferences(freshRepo);

        expect(fresh.musicGapless, isFalse);
        expect(fresh.musicResumeMode, MusicResumeMode.all);
        expect(fresh.musicReplayGain, isFalse);
        expect(fresh.musicLyricsOnline, isFalse);
        expect(
          fresh.musicLyricsProvidersRaw,
          '[{"id":"lrclib","enabled":true}]',
        );
        expect(fresh.musicAcoustidApiKey, 'acoustid-token');
        expect(fresh.musicEqEnabled, isTrue);
        expect(fresh.musicEqGains, '1,2,3,0,0,0,0,0,0,0');
        expect(fresh.musicEqPreset, 'rock');
        expect(fresh.musicEqPreampDb, -2.5);
        expect(fresh.musicEffectsBassDb, 3.5);
        expect(fresh.musicEffectsBassHz, 80);
        expect(fresh.musicEffectsTrebleDb, -1.5);
        expect(fresh.musicEffectsTrebleHz, 10000);
        expect(fresh.musicEffectsBalance, 0.25);
        expect(fresh.musicEffectsWidth, 1.5);
        expect(fresh.musicEffectsMono, isTrue);
        expect(fresh.musicEffectsSwapChannels, isTrue);
        expect(fresh.musicEffectsLimiter, isTrue);
        expect(fresh.musicSubsonicServers, hasLength(1));
        expect(fresh.musicSubsonicServers.single.id, 'srv1');
        expect(fresh.musicServerLibraryMix, <String>{'s1', 's2'});
        expect(fresh.musicDeviceLibraryHidden, <String>{'h1', 'h2'});
        expect(fresh.musicPlayOpensPlayer, isTrue);
        expect(fresh.musicAdoptMode, MusicAdoptMode.always);
        expect(fresh.musicPlaylistSort, MusicPlaylistSort.manual);
        expect(fresh.musicSubtitleVocalSeparation, <String, bool>{
          'music:track:1': false,
        });
        expect(fresh.musicServerMaxBitrate, 320);
        expect(fresh.musicPluginQualityWire, 'hires');
        expect(fresh.musicAppleMusicEnabled, isTrue);
        expect(fresh.musicYoutubeEnabled, isTrue);
        expect(fresh.musicAppleMusicConnected, isTrue);
        expect(fresh.musicAppleMusicStorefront, 'us');
        expect(
          fresh.musicOnlineSourcesRaw,
          '[{"id":"apple-music","enabled":true}]',
        );
        expect(fresh.musicVgmdbEnabled, isTrue);
        expect(fresh.musicLyricsLookupPause, isFalse);
        expect(fresh.musicLyricsInactiveLines, KaraokeInactiveLines.hidden);
        expect(fresh.musicLyricsFontScale, 1.3);
        expect(fresh.musicLyricsAlign, KaraokeLyricsAlign.center);
        expect(fresh.musicLyricsSyllableHighlight, isFalse);
        expect(fresh.musicLyricsLineSweep, isFalse);
        expect(fresh.musicLyricsShowTranslation, isFalse);
        expect(fresh.musicLyricsShowRomanization, isFalse);
        expect(fresh.musicLyricsShowRuby, isFalse);
        expect(
          fresh.musicLyricsDisplay,
          const KaraokeLyricsDisplay(
            fontScale: 1.3,
            align: KaraokeLyricsAlign.center,
            inactiveLines: KaraokeInactiveLines.hidden,
            syllableHighlight: false,
            lineLevelSweep: false,
            showTranslation: false,
            showRomanization: false,
            showRuby: false,
          ),
        );
        expect(fresh.musicDesktopLyrics, isTrue);
        expect(fresh.musicLyricsMediaSession, isFalse);
        expect(fresh.musicListeningCountsAsStudy, isTrue);
        expect(fresh.musicKaraokeAssRender, MusicAssRenderPreference.original);
        expect(fresh.musicLyricsBackdropAnimate, isFalse);
        expect(fresh.musicLyricsMvBackdrop, isFalse);
        expect(fresh.musicLyricsBackdropStyle, 'mesh');
        expect(fresh.hasStoredMusicLyricsBackdropStyle, isTrue);
        expect(fresh.musicLyricsBackdropSaturation, 1.4);
        expect(fresh.musicLyricsBackdropBlur, 0.5);
        expect(fresh.musicLyricsLayout, 'stage');
        expect(fresh.musicVisualizerMode, 'diorama');
        expect(fresh.musicVisualizerRandom, isTrue);
        expect(fresh.musicVisualizerAiThemeAuto, isTrue);
        expect(fresh.musicVisualizerFontScale, 1.2);
        expect(fresh.musicVisualizerIntensity, 'chaotic');
        expect(fresh.musicVisualizerSubtitleContent, 'both');
        expect(fresh.musicVisualizerSubtitleHide, isTrue);
        expect(fresh.musicVisualizerSubtitleFontScale, 1.1);
        expect(fresh.musicVisualizerSubtitleFont, 'serif');
        expect(fresh.musicVisualizerBackground, 'nebula');
        expect(fresh.musicVisualizerTunings, <String, Map<String, Object?>>{
          'classic': <String, Object?>{'speed': 2},
        });
        expect(fresh.musicReplayGainPreampDb, 4.0);
        expect(fresh.musicLoudnessScan, isFalse);
        expect(fresh.musicExclusiveOutput, isTrue);
        expect(fresh.musicAudioDevice, 'wasapi/dac');
        expect(fresh.musicVolume, 75.0);
        expect(fresh.musicSpeed, 1.25);
        expect(fresh.musicDsdPcmRate, 352800);
        expect(fresh.musicTransitionMode, MusicTransitionMode.smart);
        expect(fresh.musicCrossfadeMs, 3000);
        expect(fresh.musicCrossfadeContinuous, isTrue);
      },
    );

    test(
      'edge cases: negative bitrate clamp, legacy inactive fallback, empty tuning removal, malformed JSON',
      () async {
        await music.setMusicServerMaxBitrate(-100);
        expect(music.musicServerMaxBitrate, 0);

        // Legacy `music_lyrics_blur_inactive` read-only fallback when new key absent.
        await repo.setPref('music_lyrics_blur_inactive', false);
        expect(music.musicLyricsInactiveLines, KaraokeInactiveLines.clear);
        await music.setMusicLyricsInactiveLines(KaraokeInactiveLines.hidden);
        expect(music.musicLyricsInactiveLines, KaraokeInactiveLines.hidden);
        expect(repo.getPref('music_lyrics_blur_inactive'), false);

        // Removing a visualizer mode tuning with empty map removes only that mode.
        await music.setMusicVisualizerTuning('a', <String, Object?>{'x': 1});
        await music.setMusicVisualizerTuning('b', <String, Object?>{'y': 2});
        await music.setMusicVisualizerTuning('a', const <String, Object?>{});
        expect(music.musicVisualizerTunings, <String, Map<String, Object?>>{
          'b': <String, Object?>{'y': 2},
        });

        // Clearing backdrop style deletes the row.
        await music.setMusicLyricsBackdropStyle('mesh');
        expect(music.hasStoredMusicLyricsBackdropStyle, isTrue);
        await music.clearMusicLyricsBackdropStyle();
        expect(music.hasStoredMusicLyricsBackdropStyle, isFalse);
        expect(music.musicLyricsBackdropStyle, 'pixi');

        // Malformed JSON safely degrades to empty collections.
        await repo.setPref('music_server_library_mix', '{not-json');
        await repo.setPref('music_device_library_hidden', '{not-json');
        await repo.setPref('music_subtitle_vocal_separation', '{not-json');
        await repo.setPref('music_visualizer_tunings', '{not-json');
        expect(music.musicServerLibraryMix, isEmpty);
        expect(music.musicDeviceLibraryHidden, isEmpty);
        expect(music.musicSubtitleVocalSeparation, isEmpty);
        expect(music.musicVisualizerTunings, isEmpty);
      },
    );
  });

  group('PreferencesStore shared foundation & read-only snapshot contract', () {
    test(
      'MusicPreferences shares PrefsCore cache and notifies both repo and domain listeners',
      () async {
        final MusicPreferences secondView = MusicPreferences(repo);
        expect(music, equals(secondView));
        expect(music.hashCode, secondView.hashCode);

        int repoHits = 0;
        int musicHits = 0;
        void onRepo() => repoHits++;
        void onMusic() => musicHits++;
        repo.addListener(onRepo);
        music.addListener(onMusic);
        addTearDown(() {
          repo.removeListener(onRepo);
          music.removeListener(onMusic);
        });

        await music.setMusicVolume(62.5);
        expect(secondView.musicVolume, 62.5);
        expect(repoHits, 1);
        expect(musicHits, 1);
      },
    );

    test('老用户的歌曲衔接：没存过三选一时按旧的交叉淡入时长推，不改写存储', () async {
      final MusicPreferences music = MusicPreferences(repo);
      expect(music.musicTransitionMode, MusicTransitionMode.off);
      await repo.setPref('music_crossfade_ms', 6000);
      expect(music.musicTransitionMode, MusicTransitionMode.crossfade);
      expect(music.musicCrossfadeMs, 6000);
      await repo.setPref('music_crossfade_ms', 0);
      expect(music.musicTransitionMode, MusicTransitionMode.off);
      // 选了「关」之后，留着的时长不再把它推回「交叉淡入」。
      await repo.setPref('music_crossfade_ms', 6000);
      await music.setMusicTransitionMode(MusicTransitionMode.off);
      expect(music.musicTransitionMode, MusicTransitionMode.off);
      // 认不出的值（以后的版本写的）按没存过处理。
      await repo.setPref('music_transition_mode', 'something_new');
      expect(music.musicTransitionMode, MusicTransitionMode.crossfade);
    });

    test(
      'read-only snapshot allows reads and rejects writes with InvariantError',
      () async {
        final PreferencesRepository ro =
            PreferencesRepository.readOnlySnapshot(db, <String, String>{
              'music_gapless': PrefCodec.encode(false),
              'music_volume': PrefCodec.encode(42.0),
            });
        addTearDown(ro.dispose);
        final MusicPreferences roMusic = MusicPreferences(ro);
        expect(roMusic.musicGapless, isFalse);
        expect(roMusic.musicVolume, 42.0);
        await expectLater(
          () => roMusic.setMusicVolume(80.0),
          throwsA(isA<InvariantError>()),
        );
        await expectLater(
          () => roMusic.setMusicPlayOpensPlayer(true),
          throwsA(isA<InvariantError>()),
        );
      },
    );
  });

  group('Preference key inventory & Profile / Sync / Backup policy contract', () {
    test(
      'every MusicPreferences key is registered and inventory invariants hold',
      () {
        expect(kExpectedMusicPreferenceKeys, hasLength(75));
        for (final String key in kExpectedMusicPreferenceKeys) {
          expect(
            isKnownPreferenceKey(key),
            isTrue,
            reason:
                '$key must stay registered in kFushiPrefRegistry or kKnownPreferenceKeys',
          );
        }
        // Overall inventory sanity: registry and legacy name set stay disjoint.
        final Set<String> registryKeyNames = <String>{
          for (final PrefKey<Object?> k in kFushiPrefRegistry.keys) k.name,
        };
        expect(registryKeyNames, isNotEmpty);
        expect(kKnownPreferenceKeys, isNotEmpty);
        expect(registryKeyNames.intersection(kKnownPreferenceKeys), isEmpty);
      },
    );

    test(
      'device-local & credential music keys stay excluded from Profile snapshots while portable keys follow Profile',
      () {
        const Set<String> expectedExcluded = <String>{
          'music_acoustid_api_key',
          'music_apple_music_connected',
          'music_audio_device',
          'music_device_library_hidden',
          'music_exclusive_output',
          'music_server_library_mix',
          'music_subsonic_servers',
          'music_subtitle_vocal_separation',
        };
        for (final String key in expectedExcluded) {
          expect(
            ProfileKeys.isExcludedPref(key),
            isTrue,
            reason:
                '$key is device-local / credential and must not enter Profile snapshots',
          );
        }
        const Set<String> expectedPortable = <String>{
          'music_gapless',
          'music_replaygain',
          'music_lyrics_font_scale',
          'music_lyrics_inactive_lines',
          'music_lyrics_backdrop_style',
          'music_volume',
          'music_speed',
          'music_crossfade_ms',
          'music_transition_mode',
          'music_eq_enabled',
          'music_play_opens_player',
          'music_adopt_discovered',
          'music_playlist_sort',
        };
        for (final String key in expectedPortable) {
          expect(
            ProfileKeys.isExcludedPref(key),
            isFalse,
            reason: '$key must remain Profile-scoped',
          );
        }
        // Credentials must stay flagged as credential in registry.
        expect(
          kFushiPrefRegistry.has(
            'music_acoustid_api_key',
            PrefTrait.credential,
          ),
          isTrue,
        );
        expect(
          kFushiPrefRegistry.has(
            'music_subsonic_servers',
            PrefTrait.credential,
          ),
          isTrue,
        );
      },
    );
  });
}
