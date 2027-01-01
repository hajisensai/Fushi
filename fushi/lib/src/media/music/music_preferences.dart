/// 音乐域偏好仓库（#5573：从 `PreferencesRepository` 拆出）。
///
/// 所有读写委托给共用的 [PreferencesStore]（底层共享唯一的 `PrefsCore` 缓存与通知
/// 通道）；本类不持有任何偏好副本，存储键名、默认值与序列化格式逐字保持不变。
library;

import 'dart:convert';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart' show Listenable, VoidCallback;
import 'package:fushi/src/media/music/lyrics/karaoke/karaoke_display_options.dart';
import 'package:fushi/src/media/music/lyrics/karaoke/karaoke_stage_plan.dart'
    show MusicAssRenderPreference;
import 'package:fushi/src/media/music/music_resume.dart';
import 'package:fushi/src/media/music/music_transition.dart';
import 'package:fushi/src/models/preferences_store.dart';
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
import 'package:fushi/src/media/music/music_adopt_offers.dart'
    show MusicAdoptMode;
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_engine/media/music/apple_music/apple_music_catalog_client.dart'
    show appleMusicStorefrontForCountry, normalizeAppleMusicStorefront;
import 'package:fushi_engine/media/music/library/music_playlist_sort.dart';
import 'package:fushi_engine/media/music/server/subsonic_server_config.dart';

/// 音乐播放、音效、歌词显示、可视化、服务器曲库与在线音源偏好。
final class MusicPreferences implements Listenable {
  const MusicPreferences(this._store);

  final PreferencesStore _store;

  @override
  void addListener(VoidCallback listener) => _store.addListener(listener);

  @override
  void removeListener(VoidCallback listener) => _store.removeListener(listener);

  @override
  bool operator ==(Object other) =>
      other is MusicPreferences && identical(_store, other._store);

  @override
  int get hashCode => identityHashCode(_store);

  /// 音乐无缝播放（mpv `gapless-audio=weak` + 预取下一首，设计 §7.2）。默认开。
  bool get musicGapless =>
      _store.getPref('music_gapless', defaultValue: true) == true;

  Future<void> setMusicGapless(bool value) async {
    await _store.setPref('music_gapless', value);
    _store.notifyPreferenceListeners();
  }

  /// 音乐逐曲断点续播（music_resume.dart）。默认只给长曲目续播。
  MusicResumeMode get musicResumeMode => MusicResumeMode.fromWire(
    _store.prefOrNull<String>(
      'music_resume_mode',
      defaultValue: MusicResumeMode.longTracks.wire,
    ),
  );

  Future<void> setMusicResumeMode(MusicResumeMode value) async {
    await _store.setPref('music_resume_mode', value.wire);
    _store.notifyPreferenceListeners();
  }

  /// 音乐 ReplayGain（专辑顺序播 album / 其它 track，设计 §7.2）。默认开。
  bool get musicReplayGain =>
      _store.getPref('music_replaygain', defaultValue: true) == true;

  Future<void> setMusicReplayGain(bool value) async {
    await _store.setPref('music_replaygain', value);
    _store.notifyPreferenceListeners();
  }

  /// 本地没有歌词时去 LRCLIB 精确匹配（设计 §5.4，D3 只装配 LRCLIB）。默认开。
  bool get musicLyricsOnline =>
      _store.getPref('music_lyrics_online', defaultValue: true) == true;

  Future<void> setMusicLyricsOnline(bool value) async {
    await _store.setPref('music_lyrics_online', value);
    _store.notifyPreferenceListeners();
  }

  /// 歌词插件来源列表的原始 JSON（解析 / 与已装插件求并见 `lyrics_provider_list.dart`）。
  String get musicLyricsProvidersRaw =>
      _store.prefOf<String>('music_lyrics_providers', '');

  Future<void> setMusicLyricsProvidersRaw(String value) async {
    await _store.setPref('music_lyrics_providers', value);
    _store.notifyPreferenceListeners();
  }

  /// AcoustID 应用 API key（音乐刮削 §8.1）。本仓不内置任何 key；空 = AcoustID 不可用。
  String get musicAcoustidApiKey =>
      (_store.prefOrNull<String>('music_acoustid_api_key', defaultValue: '')) ??
      '';

  Future<void> setMusicAcoustidApiKey(String value) async {
    await _store.setPref('music_acoustid_api_key', value.trim());
    _store.notifyPreferenceListeners();
  }

  /// 图示均衡器开关（P5，可选；开且不平直时即非 bit-perfect）。默认关。
  bool get musicEqEnabled =>
      _store.getPref('music_eq_enabled', defaultValue: false) == true;

  Future<void> setMusicEqEnabled(bool value) async {
    await _store.setPref('music_eq_enabled', value);
    _store.notifyPreferenceListeners();
  }

  /// 图示均衡器各段增益（dB，逗号分隔，与 `kMusicEqualizerBandsHz` 一一对应）；空 = 平直。
  String get musicEqGains =>
      (_store.prefOrNull<String>('music_eq_gains', defaultValue: '')) ?? '';

  Future<void> setMusicEqGains(String value) async {
    await _store.setPref('music_eq_gains', value);
    _store.notifyPreferenceListeners();
  }

  /// 选中的均衡预设（`MusicEqPreset.wire`；空 = 没选过，按增益认）。
  String get musicEqPreset =>
      (_store.prefOrNull<String>('music_eq_preset', defaultValue: '')) ?? '';

  Future<void> setMusicEqPreset(String value) async {
    await _store.setPref('music_eq_preset', value);
    _store.notifyPreferenceListeners();
  }

  /// 音效前级（dB，±12）。
  double get musicEqPreampDb =>
      (_store.prefOf<num>('music_eq_preamp_db', 0.0)).toDouble();

  Future<void> setMusicEqPreampDb(double value) async {
    await _store.setPref('music_eq_preamp_db', value);
    _store.notifyPreferenceListeners();
  }

  /// 低音搁架增益（dB，±12）。
  double get musicEffectsBassDb =>
      (_store.prefOf<num>('music_effects_bass_db', 0.0)).toDouble();

  Future<void> setMusicEffectsBassDb(double value) async {
    await _store.setPref('music_effects_bass_db', value);
    _store.notifyPreferenceListeners();
  }

  /// 低音搁架转折频率（Hz）。
  int get musicEffectsBassHz =>
      (_store.prefOf<num>('music_effects_bass_hz', 100)).toInt();

  Future<void> setMusicEffectsBassHz(int value) async {
    await _store.setPref('music_effects_bass_hz', value);
    _store.notifyPreferenceListeners();
  }

  /// 高音搁架增益（dB，±12）。
  double get musicEffectsTrebleDb =>
      (_store.prefOf<num>('music_effects_treble_db', 0.0)).toDouble();

  Future<void> setMusicEffectsTrebleDb(double value) async {
    await _store.setPref('music_effects_treble_db', value);
    _store.notifyPreferenceListeners();
  }

  /// 高音搁架转折频率（Hz）。
  int get musicEffectsTrebleHz =>
      (_store.prefOf<num>('music_effects_treble_hz', 8000)).toInt();

  Future<void> setMusicEffectsTrebleHz(int value) async {
    await _store.setPref('music_effects_treble_hz', value);
    _store.notifyPreferenceListeners();
  }

  /// 声道平衡（−1 左 … 0 居中 … 1 右）。
  double get musicEffectsBalance =>
      (_store.prefOf<num>('music_effects_balance', 0.0)).toDouble();

  Future<void> setMusicEffectsBalance(double value) async {
    await _store.setPref('music_effects_balance', value);
    _store.notifyPreferenceListeners();
  }

  /// 立体声宽度（0 … 2，1 = 原样）。
  double get musicEffectsWidth =>
      (_store.prefOf<num>('music_effects_width', 1.0)).toDouble();

  Future<void> setMusicEffectsWidth(double value) async {
    await _store.setPref('music_effects_width', value);
    _store.notifyPreferenceListeners();
  }

  /// 单声道下混。
  bool get musicEffectsMono =>
      _store.getPref('music_effects_mono', defaultValue: false) == true;

  Future<void> setMusicEffectsMono(bool value) async {
    await _store.setPref('music_effects_mono', value);
    _store.notifyPreferenceListeners();
  }

  /// 左右声道互换。
  bool get musicEffectsSwapChannels =>
      _store.getPref('music_effects_swap_channels', defaultValue: false) ==
      true;

  Future<void> setMusicEffectsSwapChannels(bool value) async {
    await _store.setPref('music_effects_swap_channels', value);
    _store.notifyPreferenceListeners();
  }

  /// 音效防削波限幅器。
  bool get musicEffectsLimiter =>
      _store.getPref('music_effects_limiter', defaultValue: false) == true;

  Future<void> setMusicEffectsLimiter(bool value) async {
    await _store.setPref('music_effects_limiter', value);
    _store.notifyPreferenceListeners();
  }

  /// 用户自配的 OpenSubsonic 服务器清单（服务器曲库，音乐方案 §13 P5；设备本地，条目里
  /// 带 base64 的密码 / API key）。坏条目逐条丢弃（`decodeSubsonicServerConfigs`）。
  List<SubsonicServerConfig> get musicSubsonicServers {
    final String raw = _store.prefOf<String>('music_subsonic_servers', '');
    if (raw.trim().isEmpty) return const <SubsonicServerConfig>[];
    try {
      return decodeSubsonicServerConfigs(raw);
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'MusicPreferences.musicSubsonicServers.decode',
        error,
        stack,
      );
      return const <SubsonicServerConfig>[];
    }
  }

  Future<void> setMusicSubsonicServers(
    Iterable<SubsonicServerConfig> servers,
  ) async {
    await _store.setPref(
      'music_subsonic_servers',
      encodeSubsonicServerConfigs(servers),
    );
    _store.notifyPreferenceListeners();
  }

  /// 混排进本地曲库的服务器（`MusicServerBrowser.serverId` 集合）：显式 opt-in，与视频
  /// `jellyfin_show_in_library` 同模式。设备本地（服务器配置本身就是设备本地的）。
  Set<String> get musicServerLibraryMix {
    final Object? raw = _store.getPref(
      'music_server_library_mix',
      defaultValue: '',
    );
    if (raw is! String || raw.trim().isEmpty) return const <String>{};
    try {
      final Object? list = jsonDecode(raw);
      return <String>{
        if (list is List<Object?>)
          for (final Object? id in list)
            if (id is String && id.isNotEmpty) id,
      };
    } on FormatException {
      return const <String>{};
    }
  }

  Future<void> setMusicServerLibraryMix(Set<String> serverIds) async {
    await _store.setPref(
      'music_server_library_mix',
      jsonEncode((serverIds.toList()..sort())),
    );
    _store.notifyPreferenceListeners();
  }

  /// 不并进本机曲库的已配对设备（配对身份集合，默认空 = 全部并入）。
  Set<String> get musicDeviceLibraryHidden {
    final String raw = _store.get(kMusicDeviceLibraryHiddenPref);
    if (raw.trim().isEmpty) return const <String>{};
    try {
      final Object? list = jsonDecode(raw);
      return <String>{
        if (list is List<Object?>)
          for (final Object? id in list)
            if (id is String && id.isNotEmpty) id,
      };
    } on FormatException {
      return const <String>{};
    }
  }

  Future<void> setMusicDeviceLibraryHidden(Set<String> hostIds) async {
    await _store.set(
      kMusicDeviceLibraryHiddenPref,
      jsonEncode((hostIds.toList()..sort())),
    );
    _store.notifyPreferenceListeners();
  }

  /// 点播放时直接打开播放页（默认关）。
  bool get musicPlayOpensPlayer => _store.get(kMusicPlayOpensPlayerPref);

  Future<void> setMusicPlayOpensPlayer(bool value) async {
    await _store.set(kMusicPlayOpensPlayerPref, value);
    _store.notifyPreferenceListeners();
  }

  /// 视频来源里发现音乐时怎么办（默认先问）。
  MusicAdoptMode get musicAdoptMode =>
      MusicAdoptMode.fromWire(_store.get(kMusicAdoptDiscoveredPref));

  Future<void> setMusicAdoptMode(MusicAdoptMode value) async {
    await _store.set(kMusicAdoptDiscoveredPref, value.wire);
    _store.notifyPreferenceListeners();
  }

  /// 本地歌单列表的排序（默认按名称）；手动次序本身在 `music_playlists.sort_order`。
  MusicPlaylistSort get musicPlaylistSort =>
      MusicPlaylistSort.fromWire(_store.get(kMusicPlaylistSortPref));

  Future<void> setMusicPlaylistSort(MusicPlaylistSort value) async {
    await _store.set(kMusicPlaylistSortPref, value.wire);
    _store.notifyPreferenceListeners();
  }

  /// 音乐库生成字幕前「先分离人声」按条目记住的选择（拍板 W_wrz-ZPU8）：条目身份
  /// （`AppVideoSubtitleTarget.settingScopes` 里的一项）→ 开 / 关。没记过的条目不在
  /// map 里（按默认开）。解析失败回退空 map。设备本地。
  Map<String, bool> get musicSubtitleVocalSeparation {
    final Object? raw = _store.getPref(
      'music_subtitle_vocal_separation',
      defaultValue: '',
    );
    if (raw is! String || raw.trim().isEmpty) return <String, bool>{};
    try {
      final Object? decoded = jsonDecode(raw);
      return <String, bool>{
        if (decoded is Map<String, Object?>)
          for (final MapEntry<String, Object?> e in decoded.entries)
            if (e.value case final bool on) e.key: on,
      };
    } on FormatException {
      return <String, bool>{};
    }
  }

  /// 记下条目 [scope] 的「先分离人声」选择（读改写整 map）。
  Future<void> setMusicSubtitleVocalSeparation(String scope, bool on) async {
    final Map<String, bool> map = musicSubtitleVocalSeparation;
    if (map[scope] == on) return;
    map[scope] = on;
    await _store.setPref('music_subtitle_vocal_separation', jsonEncode(map));
    _store.notifyPreferenceListeners();
  }

  /// 服务器曲库的码率上限（kbps）：0 = 原样直出（direct play，缺省），其余请服务器转码。
  int get musicServerMaxBitrate {
    final Object? raw = _store.getPref(
      'music_server_max_bitrate',
      defaultValue: 0,
    );
    final int v = raw is num ? raw.toInt() : 0;
    return v < 0 ? 0 : v;
  }

  Future<void> setMusicServerMaxBitrate(int kbps) async {
    await _store.setPref('music_server_max_bitrate', kbps < 0 ? 0 : kbps);
    _store.notifyPreferenceListeners();
  }

  /// 在线插件取流音质档（`MusicPluginQuality.wire`：standard / high / lossless / hires）。
  /// null = 没单独设过，由 [musicServerMaxBitrate] 反推（两者以前共用一个设置）。
  String? get musicPluginQualityWire {
    final Object? raw = _store.getPref(
      'music_plugin_quality',
      defaultValue: null,
    );
    return raw is String && raw.isNotEmpty ? raw : null;
  }

  Future<void> setMusicPluginQualityWire(String wire) async {
    await _store.setPref('music_plugin_quality', wire);
    _store.notifyPreferenceListeners();
  }

  /// 服务器曲库里显示 Apple Music catalog 来源（只浏览 + 30 秒试听）。默认关（显式 opt-in：
  /// 开了才会向 Worker 取 developer token、向 Apple 发请求）。
  bool get musicAppleMusicEnabled =>
      _store.getPref('music_apple_music_enabled', defaultValue: false) == true;

  Future<void> setMusicAppleMusicEnabled(bool value) async {
    await _store.setPref('music_apple_music_enabled', value);
    _store.notifyPreferenceListeners();
  }

  /// 在线来源里显示 YouTube 内置音源（反馈 0tRY-D2JgG）。默认关（显式 opt-in：开了统一搜索才会
  /// 向 YouTube 发请求）；iOS 上不论取值都不存在（合规门 `isYoutubeMusicSourceAvailable`）。
  bool get musicYoutubeEnabled =>
      _store.getPref('music_youtube_enabled', defaultValue: false) == true;

  Future<void> setMusicYoutubeEnabled(bool value) async {
    await _store.setPref('music_youtube_enabled', value);
    _store.notifyPreferenceListeners();
  }

  /// 本机已把 Apple Music 账号连接到 Fushi（整曲播放 + 资料库）。设备本地。
  bool get musicAppleMusicConnected =>
      _store.getPref('music_apple_music_connected', defaultValue: false) ==
      true;

  Future<void> setMusicAppleMusicConnected(bool value) async {
    await _store.setPref('music_apple_music_connected', value);
    _store.notifyPreferenceListeners();
  }

  /// Apple Music catalog 的 storefront（两位小写国家码，缺省 `jp`）。
  String get musicAppleMusicStorefront {
    final Object? raw = _store.getPref(
      'music_apple_music_storefront',
      defaultValue: '',
    );
    // 没选过：跟系统地区（不在可选表里就落 jp）。
    if (raw is! String || raw.trim().isEmpty) {
      return appleMusicStorefrontForCountry(
        PlatformDispatcher.instance.locale.countryCode,
      );
    }
    return normalizeAppleMusicStorefront(raw);
  }

  /// 音乐在线来源（插件音源 + 服务器）的顺序与「推荐 / 搜索里显示」开关（JSON `[{id, enabled}]`）。
  String get musicOnlineSourcesRaw =>
      _store.prefOf<String>('music_online_sources', '');

  Future<void> setMusicOnlineSourcesRaw(String value) async {
    await _store.setPref('music_online_sources', value);
    _store.notifyPreferenceListeners();
  }

  Future<void> setMusicAppleMusicStorefront(String storefront) async {
    await _store.setPref(
      'music_apple_music_storefront',
      normalizeAppleMusicStorefront(storefront),
    );
    _store.notifyPreferenceListeners();
  }

  /// VGMdb 补充开关（社区镜像，无官方 API）。默认关。
  bool get musicVgmdbEnabled =>
      _store.getPref('music_vgmdb_enabled', defaultValue: false) == true;

  Future<void> setMusicVgmdbEnabled(bool value) async {
    await _store.setPref('music_vgmdb_enabled', value);
    _store.notifyPreferenceListeners();
  }

  /// 歌词页查词时自动暂停（设计 §6.1「查词时自动暂停可配」）。默认开。
  bool get musicLyricsLookupPause =>
      _store.getPref('music_lyrics_lookup_pause', defaultValue: true) == true;

  Future<void> setMusicLyricsLookupPause(bool value) async {
    await _store.setPref('music_lyrics_lookup_pause', value);
    _store.notifyPreferenceListeners();
  }

  /// 歌词非当前行清晰 / 模糊 / 隐藏（[KaraokeInactiveLines]，默认模糊）。取代存量布尔
  /// `music_lyrics_blur_inactive`（GitHub #3354 的「模糊非当前行」开关）：新键没有行时按
  /// 旧布尔读——旧版关掉模糊的用户升级后仍是「清晰」。旧键名冻结、只读不写：新键一旦
  /// 写过就以新键为准。
  KaraokeInactiveLines get musicLyricsInactiveLines {
    if (_store.containsKey(kMusicLyricsInactiveLinesPref.name)) {
      return KaraokeInactiveLines.fromPref(
        _store.get(kMusicLyricsInactiveLinesPref),
      );
    }
    return _store.getPref('music_lyrics_blur_inactive', defaultValue: true) ==
            true
        ? KaraokeInactiveLines.blur
        : KaraokeInactiveLines.clear;
  }

  Future<void> setMusicLyricsInactiveLines(KaraokeInactiveLines value) async {
    await _store.set(kMusicLyricsInactiveLinesPref, value.prefValue);
    _store.notifyPreferenceListeners();
  }

  /// 歌词主行字号倍数（规整进 [kMusicLyricsFontScaleMin]–[kMusicLyricsFontScaleMax]）。
  double get musicLyricsFontScale =>
      normalizeMusicLyricsFontScale(_store.get(kMusicLyricsFontScalePref));

  Future<void> setMusicLyricsFontScale(double value) async {
    await _store.set(
      kMusicLyricsFontScalePref,
      normalizeMusicLyricsFontScale(value),
    );
    _store.notifyPreferenceListeners();
  }

  /// 歌词对齐（[KaraokeLyricsAlign]，默认靠左）。
  KaraokeLyricsAlign get musicLyricsAlign =>
      KaraokeLyricsAlign.fromPref(_store.get(kMusicLyricsAlignPref));

  Future<void> setMusicLyricsAlign(KaraokeLyricsAlign value) async {
    await _store.set(kMusicLyricsAlignPref, value.prefValue);
    _store.notifyPreferenceListeners();
  }

  /// 逐字高亮（有逐字时间轴时按字擦色；关 = 整行一起亮）。默认开。
  bool get musicLyricsSyllableHighlight =>
      _store.get(kMusicLyricsSyllableHighlightPref);

  Future<void> setMusicLyricsSyllableHighlight(bool value) async {
    await _store.set(kMusicLyricsSyllableHighlightPref, value);
    _store.notifyPreferenceListeners();
  }

  bool get musicLyricsLineSweep => _store.get(kMusicLyricsLineSweepPref);

  Future<void> setMusicLyricsLineSweep(bool value) async {
    await _store.set(kMusicLyricsLineSweepPref, value);
    _store.notifyPreferenceListeners();
  }

  /// 歌词显示偏好的一份快照：歌词页 / MV 页 / 卡拉 OK 页 / 设置页预览都经
  /// `KaraokeLyricsAppearance.withDisplay` 消费它，不各自读单项。
  KaraokeLyricsDisplay get musicLyricsDisplay => KaraokeLyricsDisplay(
    fontScale: musicLyricsFontScale,
    align: musicLyricsAlign,
    inactiveLines: musicLyricsInactiveLines,
    syllableHighlight: musicLyricsSyllableHighlight,
    lineLevelSweep: musicLyricsLineSweep,
    showTranslation: musicLyricsShowTranslation,
    showRomanization: musicLyricsShowRomanization,
    showRuby: musicLyricsShowRuby,
  );

  /// 歌词翻译副行（双语 / 单语，[KaraokeLyricsAppearance.showTranslation]）。默认开。
  bool get musicLyricsShowTranslation =>
      _store.getPref('music_lyrics_show_translation', defaultValue: true) ==
      true;

  Future<void> setMusicLyricsShowTranslation(bool value) async {
    await _store.setPref('music_lyrics_show_translation', value);
    _store.notifyPreferenceListeners();
  }

  /// 歌词罗马音副行（[KaraokeLyricsAppearance.showRomanization]）。默认开。
  bool get musicLyricsShowRomanization =>
      _store.getPref('music_lyrics_show_romanization', defaultValue: true) ==
      true;

  Future<void> setMusicLyricsShowRomanization(bool value) async {
    await _store.setPref('music_lyrics_show_romanization', value);
    _store.notifyPreferenceListeners();
  }

  /// 歌词注音（音节 ruby，[KaraokeLyricsAppearance.showRuby]）。默认开。
  bool get musicLyricsShowRuby =>
      _store.getPref('music_lyrics_show_ruby', defaultValue: true) == true;

  Future<void> setMusicLyricsShowRuby(bool value) async {
    await _store.setPref('music_lyrics_show_ruby', value);
    _store.notifyPreferenceListeners();
  }

  /// 桌面歌词（设计 §6.2：Android 悬浮窗 / Windows 置顶穿透窗）。默认关。
  bool get musicDesktopLyrics =>
      _store.getPref('music_desktop_lyrics', defaultValue: false) == true;

  Future<void> setMusicDesktopLyrics(bool value) async {
    await _store.setPref('music_desktop_lyrics', value);
    _store.notifyPreferenceListeners();
  }

  /// 锁屏 / 媒体通知副标题显示当前歌词行（设计 §6.2）。默认开。
  bool get musicLyricsMediaSession =>
      _store.getPref('music_lyrics_media_session', defaultValue: true) == true;

  Future<void> setMusicLyricsMediaSession(bool value) async {
    await _store.setPref('music_lyrics_media_session', value);
    _store.notifyPreferenceListeners();
  }

  /// 「听歌计入学习」（决策 D4）：关着时只有歌词页上的学习动作之后才计时。默认关。
  bool get musicListeningCountsAsStudy =>
      _store.getPref('music_listening_counts_as_study', defaultValue: false) ==
      true;

  Future<void> setMusicListeningCountsAsStudy(bool value) async {
    await _store.setPref('music_listening_counts_as_study', value);
    _store.notifyPreferenceListeners();
  }

  /// 卡拉 OK 字幕页里 ASS 歌词的默认显示：`auto`（按特效检测）/ `original`（libass 原样）/
  /// `structured`（逐字歌词）。默认 `auto`（音乐 P3，设计 §6.3）。
  MusicAssRenderPreference get musicKaraokeAssRender =>
      MusicAssRenderPreference.fromPref(
        (_store.prefOrNull<String>(
              'music_karaoke_ass_render',
              defaultValue: 'auto',
            )) ??
            'auto',
      );

  Future<void> setMusicKaraokeAssRender(MusicAssRenderPreference value) async {
    await _store.setPref('music_karaoke_ass_render', value.prefValue);
    _store.notifyPreferenceListeners();
  }

  /// 歌词页流体背景是否动态流动（false = 静态，只渲染一次），默认 true。
  bool get musicLyricsBackdropAnimate =>
      _store.getPref('music_lyrics_backdrop_animate', defaultValue: true) ==
      true;

  Future<void> setMusicLyricsBackdropAnimate(bool value) async {
    await _store.setPref('music_lyrics_backdrop_animate', value);
    _store.notifyPreferenceListeners();
  }

  /// 曲目有本机 MV（绑定的 MV 或曲目本身是 MV 视频）时，歌词页与全屏歌词动画的背景放
  /// MV 画面（静音，跟曲库音轨按偏移对齐），默认 true；false = 始终用动画背景。
  bool get musicLyricsMvBackdrop =>
      _store.getPref('music_lyrics_mv_backdrop', defaultValue: true) == true;

  Future<void> setMusicLyricsMvBackdrop(bool value) async {
    await _store.setPref('music_lyrics_mv_backdrop', value);
    _store.notifyPreferenceListeners();
  }

  /// 歌词页流体背景算法（`pixi` / `mesh` / `classic`），默认 `pixi`（反馈
  /// l1ERGmWxjF）。只在用户手选时落库：没有行 = 跟着出厂默认走，所以默认从 `mesh`
  /// 改成 `pixi` 后，没手选过的老用户自动切过去，手选过 `mesh` 的保持不变。
  String get musicLyricsBackdropStyle =>
      (_store.prefOrNull<String>(
        'music_lyrics_backdrop_style',
        defaultValue: 'pixi',
      )) ??
      'pixi';

  Future<void> setMusicLyricsBackdropStyle(String value) async {
    await _store.setPref('music_lyrics_backdrop_style', value);
    _store.notifyPreferenceListeners();
  }

  /// 库里是否存着显式选择（手选过，哪怕选的正是出厂默认）；没存 = 跟出厂默认走。
  bool get hasStoredMusicLyricsBackdropStyle =>
      _store.containsKey('music_lyrics_backdrop_style');

  /// 「恢复默认」：删掉这一行回到「跟着出厂默认走」，而不是把此刻的默认值钉死成
  /// 显式选择（钉死后再改出厂默认就分不清「手选」与「默认」，BUG-5167）。
  Future<void> clearMusicLyricsBackdropStyle() async {
    await _store.removePref('music_lyrics_backdrop_style');
    _store.notifyPreferenceListeners();
  }

  /// 歌词页流体背景饱和度倍数（0.5–2.0），默认 1.0。
  double get musicLyricsBackdropSaturation =>
      (_store.prefOf<num>('music_lyrics_backdrop_saturation', 1.0)).toDouble();

  Future<void> setMusicLyricsBackdropSaturation(double value) async {
    await _store.setPref('music_lyrics_backdrop_saturation', value);
    _store.notifyPreferenceListeners();
  }

  /// 歌词页静态铺图背景（封面 / 自选图片）的模糊强度倍数（0–2），默认 1.0。
  double get musicLyricsBackdropBlur =>
      _store.get(kMusicLyricsBackdropBlurPref);

  Future<void> setMusicLyricsBackdropBlur(double value) async {
    await _store.set(kMusicLyricsBackdropBlurPref, value);
    _store.notifyPreferenceListeners();
  }

  /// 歌词页布局（`split` / `stage` / `disc`），默认 `split`。
  String get musicLyricsLayout =>
      (_store.prefOrNull<String>(
        'music_lyrics_layout',
        defaultValue: 'split',
      )) ??
      'split';

  Future<void> setMusicLyricsLayout(String value) async {
    await _store.setPref('music_lyrics_layout', value);
    _store.notifyPreferenceListeners();
  }

  /// 全屏歌词动画样式（`LyricVisualizerMode.prefValue`），默认 `classic`（流光）。
  String get musicVisualizerMode =>
      (_store.prefOrNull<String>(
        'music_visualizer_mode',
        defaultValue: 'classic',
      )) ??
      'classic';

  Future<void> setMusicVisualizerMode(String value) async {
    await _store.setPref('music_visualizer_mode', value);
    _store.notifyPreferenceListeners();
  }

  /// 每首歌随机换一个全屏歌词动画样式，默认关。
  bool get musicVisualizerRandom =>
      _store.getPref('music_visualizer_random', defaultValue: false) == true;

  Future<void> setMusicVisualizerRandom(bool value) async {
    await _store.setPref('music_visualizer_random', value);
    _store.notifyPreferenceListeners();
  }

  /// 打开全屏歌词动画时给还没有 AI 主题的歌自动生成（`AiFeature.musicVisualizerTheme`），默认关。
  bool get musicVisualizerAiThemeAuto =>
      _store.getPref('music_visualizer_ai_theme_auto', defaultValue: false) ==
      true;

  Future<void> setMusicVisualizerAiThemeAuto(bool value) async {
    await _store.setPref('music_visualizer_ai_theme_auto', value);
    _store.notifyPreferenceListeners();
  }

  /// 全屏歌词动画字号倍数（0.6–2.0），默认 1.0。
  double get musicVisualizerFontScale =>
      (_store.prefOf<num>('music_visualizer_font_scale', 1.0)).toDouble();

  Future<void> setMusicVisualizerFontScale(double value) async {
    await _store.setPref('music_visualizer_font_scale', value);
    _store.notifyPreferenceListeners();
  }

  /// 全屏歌词动画强度（`LyricVisualizerIntensity.prefValue`），默认 `normal`。
  String get musicVisualizerIntensity =>
      (_store.prefOrNull<String>(
        'music_visualizer_intensity',
        defaultValue: 'normal',
      )) ??
      'normal';

  Future<void> setMusicVisualizerIntensity(String value) async {
    await _store.setPref('music_visualizer_intensity', value);
    _store.notifyPreferenceListeners();
  }

  /// 全屏歌词动画的副字幕内容（`LyricVisualizerSubtitleContent.prefValue`），默认 `translation`。
  String get musicVisualizerSubtitleContent =>
      (_store.prefOrNull<String>(
        'music_visualizer_subtitle_content',
        defaultValue: 'translation',
      )) ??
      'translation';

  Future<void> setMusicVisualizerSubtitleContent(String value) async {
    await _store.setPref('music_visualizer_subtitle_content', value);
    _store.notifyPreferenceListeners();
  }

  /// 全屏歌词动画隐藏副字幕（folia `hideTranslationSubtitle`），默认关。
  bool get musicVisualizerSubtitleHide =>
      _store.getPref('music_visualizer_subtitle_hide', defaultValue: false) ==
      true;

  Future<void> setMusicVisualizerSubtitleHide(bool value) async {
    await _store.setPref('music_visualizer_subtitle_hide', value);
    _store.notifyPreferenceListeners();
  }

  /// 全屏歌词动画副字幕字号倍数（0.6–2.0），默认 1.0。
  double get musicVisualizerSubtitleFontScale => (_store.prefOf<num>(
    'music_visualizer_subtitle_font_scale',
    1.0,
  )).toDouble();

  Future<void> setMusicVisualizerSubtitleFontScale(double value) async {
    await _store.setPref('music_visualizer_subtitle_font_scale', value);
    _store.notifyPreferenceListeners();
  }

  /// 全屏歌词动画副字幕字体（`LyricVisualizerSubtitleFont.prefValue`），默认 `inherit`。
  String get musicVisualizerSubtitleFont =>
      (_store.prefOrNull<String>(
        'music_visualizer_subtitle_font',
        defaultValue: 'inherit',
      )) ??
      'inherit';

  Future<void> setMusicVisualizerSubtitleFont(String value) async {
    await _store.setPref('music_visualizer_subtitle_font', value);
    _store.notifyPreferenceListeners();
  }

  /// 全屏歌词动画的共享背景（`LyricVisualizerBackgroundEntry.id`），默认 `fluid`（歌词页背景）。
  String get musicVisualizerBackground =>
      (_store.prefOrNull<String>(
        'music_visualizer_background',
        defaultValue: 'fluid',
      )) ??
      'fluid';

  Future<void> setMusicVisualizerBackground(String value) async {
    await _store.setPref('music_visualizer_background', value);
    _store.notifyPreferenceListeners();
  }

  /// 各样式的可调参数：`{样式 prefValue: {参数 key: 值}}`（JSON 串）。只存用户改过的项，
  /// 读时按样式声明规整、缺的取默认。坏 JSON 当空表。
  Map<String, Map<String, Object?>> get musicVisualizerTunings {
    final Object? raw = _store.getPref(
      'music_visualizer_tunings',
      defaultValue: '',
    );
    if (raw is! String || raw.isEmpty) {
      return const <String, Map<String, Object?>>{};
    }
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! Map) return const <String, Map<String, Object?>>{};
      return <String, Map<String, Object?>>{
        for (final MapEntry<Object?, Object?> e in decoded.entries)
          if (e.key is String && e.value is Map)
            e.key! as String: Map<String, Object?>.from(e.value! as Map),
      };
    } on FormatException {
      return const <String, Map<String, Object?>>{};
    }
  }

  /// 改某个样式的参数；[values] 为空 = 恢复该样式默认。
  Future<void> setMusicVisualizerTuning(
    String mode,
    Map<String, Object?> values,
  ) async {
    final Map<String, Map<String, Object?>> all =
        <String, Map<String, Object?>>{...musicVisualizerTunings};
    if (values.isEmpty) {
      all.remove(mode);
    } else {
      all[mode] = values;
    }
    await _store.setPref('music_visualizer_tunings', jsonEncode(all));
    _store.notifyPreferenceListeners();
  }

  /// ReplayGain 预放大（dB，-15…+15，设计 §7.3）。默认 0。
  double get musicReplayGainPreampDb =>
      (_store.prefOf<num>('music_replaygain_preamp_db', 0.0)).toDouble();

  Future<void> setMusicReplayGainPreampDb(double value) async {
    await _store.setPref('music_replaygain_preamp_db', value);
    _store.notifyPreferenceListeners();
  }

  /// 缺 ReplayGain 标签时后台用 EBU R128 测响度写曲库（设计 §7.3，不改文件）。默认开。
  bool get musicLoudnessScan =>
      _store.getPref('music_loudness_scan', defaultValue: true) == true;

  Future<void> setMusicLoudnessScan(bool value) async {
    await _store.setPref('music_loudness_scan', value);
    _store.notifyPreferenceListeners();
  }

  /// 独占 / bit-perfect 输出（设计 §7.4）。默认关：独占会让别的程序在播放期间没有声音。
  bool get musicExclusiveOutput =>
      _store.getPref('music_exclusive_output', defaultValue: false) == true;

  Future<void> setMusicExclusiveOutput(bool value) async {
    await _store.setPref('music_exclusive_output', value);
    _store.notifyPreferenceListeners();
  }

  /// 音乐输出设备（mpv `audio-device` 名，`auto` = 系统默认）。
  String get musicAudioDevice =>
      _store.prefOf<String>('music_audio_device', 'auto');

  Future<void> setMusicAudioDevice(String value) async {
    await _store.setPref('music_audio_device', value);
    _store.notifyPreferenceListeners();
  }

  /// 音乐软件音量（0–100；100 = 不改样本，bit-perfect 的前提）。
  double get musicVolume =>
      (_store.prefOf<num>('music_volume', 100.0)).toDouble();

  Future<void> setMusicVolume(double value) async {
    await _store.setPref('music_volume', value);
    _store.notifyPreferenceListeners();
  }

  /// 音乐播放速度（变速不变调，scaletempo2）。
  double get musicSpeed => (_store.prefOf<num>('music_speed', 1.0)).toDouble();

  Future<void> setMusicSpeed(double value) async {
    await _store.setPref('music_speed', value);
    _store.notifyPreferenceListeners();
  }

  /// DSD → PCM 目标采样率（Hz，176400 / 352800，设计 §7.1）。
  int get musicDsdPcmRate => _store.prefOf<int>('music_dsd_pcm_rate', 176400);

  Future<void> setMusicDsdPcmRate(int value) async {
    await _store.setPref('music_dsd_pcm_rate', value);
    _store.notifyPreferenceListeners();
  }

  /// 歌曲衔接：关 / 交叉淡入 / 智能衔接（默认关）。没存过时按旧的交叉淡入时长推
  /// （[MusicTransitionMode.fromPrefs]）。
  MusicTransitionMode get musicTransitionMode => MusicTransitionMode.fromPrefs(
    _store.prefOrNull<String>('music_transition_mode'),
    legacyMs: _store.prefOf<int>('music_crossfade_ms', 0),
  );

  Future<void> setMusicTransitionMode(MusicTransitionMode value) async {
    await _store.setPref('music_transition_mode', value.wire);
    _store.notifyPreferenceListeners();
  }

  /// 交叉淡入时长（毫秒，设计 §7.2）：只表示长度，开没开看 [musicTransitionMode]。没设过（或
  /// 旧值 0 = 关）为 [kMusicDefaultCrossfadeMs]。
  int get musicCrossfadeMs {
    final int ms = _store.prefOf<int>('music_crossfade_ms', 0);
    return ms > 0 ? ms : kMusicDefaultCrossfadeMs;
  }

  Future<void> setMusicCrossfadeMs(int value) async {
    await _store.setPref('music_crossfade_ms', value);
    _store.notifyPreferenceListeners();
  }

  /// 专辑连续曲目 / CUE 拆轨也交叉淡入（默认关：真无缝优先，设计 §7.2）。
  bool get musicCrossfadeContinuous =>
      _store.prefOf<bool>('music_crossfade_continuous', false);

  Future<void> setMusicCrossfadeContinuous(bool value) async {
    await _store.setPref('music_crossfade_continuous', value);
    _store.notifyPreferenceListeners();
  }
}
