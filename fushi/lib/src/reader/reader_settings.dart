import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/book_original_layout.dart';
import 'package:fushi_engine/media/media_pref_keys.dart'
    show dbSourcePrefKey, kReaderSourcePersistedKey;
import 'package:fushi/src/pages/implementations/font_preview/font_file_metadata.dart'
    show FontFaceWeight, readFontFaceWeightSync;
import 'package:fushi/src/models/prefs_core_access.dart';
import 'package:fushi/src/reader/continuous_chapter_turn_resistance.dart';
import 'package:fushi/src/reader/font_catalog.dart';
import 'package:fushi/src/reader/font_file_health.dart';
import 'package:fushi/src/reader/font_language_scope.dart';
import 'package:fushi/src/reader/font_variation_axes.dart';
import 'package:fushi/src/reader/highlight_stroke_style.dart';
import 'package:fushi/src/reader/page_turn_animation.dart';
import 'package:fushi/src/reader/reader_page_spread.dart';
import 'package:fushi/src/reader/reader_tap_zones.dart';
import 'package:fushi/src/reader/reader_chrome_floating.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_engine/storage/path_containment.dart';
import 'package:path/path.dart' as p;
import 'package:fushi_engine/epub/reader_resource_host.dart' as engine_host;
import 'package:fushi/src/reader/reader_view_mode.dart';

/// The independent font targets a user can configure (TODO-049 / TODO-864):
/// 软件系统字体 ([appUi]) / 小说正文字体 ([body]) / 词典字体 ([dictionary]) /
/// 视频字幕字体 ([videoSubtitle]) / 游戏查词窗口字体 ([gameLookup]) /
/// 有声书悬浮字幕字体 ([floatingLyric]). Each maps to its own persisted
/// `[{name,path,enabled}]` list; see [ReaderSettings.fontKeyForTarget].
enum FontTarget {
  /// App-wide UI (ThemeData) font — menus, buttons, settings, etc.
  appUi,

  /// Novel/EPUB body text font, injected into the reader WebView CSS.
  body,

  /// Dictionary popup (definition/meaning) font.
  dictionary,

  /// Video subtitle font (Flutter `VideoSubtitleOverlay` `TextStyle.fontFamily`,
  /// not libmpv — Fushi renders text subtitles in the Flutter layer). New in
  /// TODO-864.
  videoSubtitle,

  /// Windows galgame **hook 台词浮窗**（native 分层窗 `FloatingLyricWindow`，
  /// DirectWrite 自绘）的字体。
  ///
  /// ⚠️ 覆盖面只有 hook 台词浮窗这一个表面。**游戏内查词卡不归它管**——那是
  /// `GlobalLookupRoute.galCard`，和 app 内词典弹窗共用 [dictionary]
  /// （`popup_settings_injection.dart` 读 `settings.dictionaryFonts`）。
  /// 旧注释写的 "click-to-lookup overlay" 是错的，别照着它接线；
  /// 守卫 `test/reader/font_targets_wiring_guard_test.dart` 钉死了这条分界。
  ///
  /// native 只吃**第一条可用**的 family/file，且只认 `.ttf/.otf/.ttc`
  /// （DirectWrite 不吃 WOFF/WOFF2，见 [FontTarget] 消费端 `AppFontLoader
  /// .resolveForNativeOverlay`）；缺字回退靠 native 追加的系统字体集，
  /// **不是**用户列表里的第二条。语义与 [appUi] 的整链回退不同。
  gameLookup,

  /// 有声书**悬浮字幕** / 音乐桌面歌词的字体：Windows native 分层窗
  /// `FloatingLyricWindow`（与 [gameLookup] 同一个原生窗类，DirectWrite 自绘）与
  /// macOS `FushiFloatingLyric.swift`（NSPanel + TextKit，CTFontManager 读字体文件）
  /// 与 Linux `floating_lyric_window.cc`（Pango，fontconfig 注册字体文件）。
  ///
  /// 语义与导入格式限制都与 [gameLookup] 相同（平台多 macOS / Linux）：
  /// native 只吃**第一条可用**的 family/file，且只认 `.ttf/.otf/.ttc`；
  /// 缺字回退靠 native 追加的系统字体集。
  floatingLyric,

  /// 复习（SRS）「Fushi 卡片」卡面的字体：卡面是 WebView 渲染，整条字体链按
  /// 字形回落，语义与 [body]（阅读器正文）相同——不是 native 单字体表面。
  /// 五平台通用。
  srsCard,
}

/// 这个用途在当前平台**是否真有消费端**。
///
/// [FontTarget.gameLookup] 只有 Windows 有 native 消费端（分层窗 DirectWrite），
/// [FontTarget.floatingLyric] 是 Windows + macOS + Linux（悬浮字幕原生窗），
/// 其余平台勾上等于写一个永远没人读的偏好键——UI 必须据此隐藏，否则用户会以为
/// 自己已经设好了。其余用途五平台通用。
bool isFontTargetAvailableOnPlatform(FontTarget target) => switch (target) {
  FontTarget.gameLookup => Platform.isWindows,
  FontTarget.floatingLyric =>
    Platform.isWindows || Platform.isMacOS || Platform.isLinux,
  FontTarget.appUi ||
  FontTarget.body ||
  FontTarget.dictionary ||
  FontTarget.videoSubtitle ||
  FontTarget.srsCard => true,
};

/// 字体库读写落在哪一份配置上（[ReaderSettings.fontLibraryState] /
/// [ReaderSettings.saveFontLibraryState]）。
enum FontLibraryScope {
  /// 当前生效的那份：作品级配置会话接管字体时是会话绑定的配置（与阅读器渲染用的同一份）。
  /// 字体库页、控制通道。
  effective,

  /// 全局（激活配置）那一份，不叠本机作品会话：浏览器扩展字体端点、跨设备字体同步。
  global,
}

/// All reader display/behavior settings, decoupled from the media source.
///
/// Reads/writes share the same Drift `preferences` table keys as
/// `ReaderFushiSource` (two writers, one key set).
/// Key format: `src:reader_fushi:<shortKey>`. 存量旧键（`src:reader_ttu:` 命名
/// 空间 + `ttu_` shortKey 前缀）已由 v70 Drift 迁移一次性改写。
///
/// 本类不存偏好副本：它是连接上那份 [PrefsCore]（已叠作品级配置会话）在本源命名空间里的
/// 视图，偏好装载过（[initialise] 会等）就读得到当前生效值，切 Profile / 作品会话进出之后
/// 也不需要谁来通知它重读；没装载就读直接抛（[PrefsCore.rawOf]）。
/// 按**别的配置**的设置读时用 [applyPrefsSnapshot] 换成那份快照。
///
/// 写编码：本源的键写裸 `toString()`（[_set]）与裸 JSON（字体目录），不是 [PrefCodec] 的
/// 带标签格式——双编码是存量持久化格式。统一成标签格式属于持久化格式变化，归架构重构第 3
/// 批的单次迁移（方案 §8），这里不动；读侧 [PrefCodec.decodeUntyped] 两种都认。
class ReaderSettings {
  ReaderSettings(FushiDatabase db) : this.onCore(appPrefsCore(db));

  /// 建在一份偏好缓存上（`AppModel.prefsRepo.core` 与 [appPrefsCore] 取到的是同一个实例）。
  ReaderSettings.onCore(PrefsCore core) : _cache = _ReaderPrefsView(core);

  final _ReaderPrefsView _cache;

  /// TODO-362（PR#3 响应式页边距）：正文左右两侧默认各留白 2%（百分比 = vw），每行
  /// 因此变窄；上下默认 0%（垂直预留由 chrome inset + 字号决定，见
  /// `ReaderContentStyles`）。四个值是「单一真相」默认，被 `ReaderFushiSource`
  /// 的 fallback 默认引用，避免三处来源（settings / source / aggregate）互相矛盾。
  static const double defaultMarginTopPercent = 0;
  static const double defaultMarginBottomPercent = 0;
  static const double defaultMarginLeftPercent = 2;
  static const double defaultMarginRightPercent = 2;

  /// 边距是百分比（vw/vh），CSS padding 不接受负值且过大会吃光正文；统一夹在
  /// `[0, 50]`，非有限值（NaN/∞）落 0。
  static double normalizeMarginPercent(double value) =>
      value.isFinite ? value.clamp(0, 50).toDouble() : 0;

  // ── Core persistence ──────────────────────────────────────────────

  /// 改按 [snapshot]（一份整表偏好快照）里属于本源的行读，不再跟随连接上的 live 偏好。
  ///
  /// 给「按别的配置的设置读」用（浏览器扩展所选配置、Profile 设置视图）：读到的是那份
  /// 快照，不跑迁移、不写盘。此后的写入仍落 live 偏好，并同步进本实例的快照。
  void applyPrefsSnapshot(Map<String, String> snapshot) =>
      _cache.detach(snapshot);

  /// [applyPrefsSnapshot] 后再跑本源的一次性迁移（边距 / 字体目录）。
  Future<void> loadFromPrefsSnapshot(Map<String, String> snapshot) async {
    applyPrefsSnapshot(snapshot);
    await _runMigrations();
  }

  /// 在 live 偏好上跑本源的一次性迁移（边距 / 字体目录，幂等）。连接的偏好必须已由
  /// AppModel 的初始化路径装载好，没装载就抛（不在这里顺手装载）。
  Future<void> initialise() async {
    _cache.requireLoaded();
    await _runMigrations();
  }

  Future<void> _runMigrations() async {
    await _migrateMargins();
    await _ensureResponsiveMarginDefaults();
    await _ensureFontCatalogState();
  }

  /// 回到 live 偏好并整表重读一次（直接改过 `preferences` 行之后用），再跑迁移。
  Future<void> refreshFromDb() async {
    await _cache.reattachAndReload();
    await _runMigrations();
  }

  Future<void> _migrateMargins() async {
    // 旧版本写下的偏好值：按型取，形状不符当没有。
    double? margin(String key) => switch (_cache[key]) {
      final num v => v.toDouble(),
      _ => null,
    };
    final double? first = margin('first_dimension_margin');
    final double? second = margin('second_dimension_margin');
    if (first == null && second == null) return;
    if (!_cache.containsKey('margin_top')) {
      final double topBottom = first ?? 0;
      final double leftRight = second ?? 0;
      await _set<double>('margin_top', topBottom);
      await _set<double>('margin_bottom', topBottom);
      await _set<double>('margin_left', leftRight);
      await _set<double>('margin_right', leftRight);
    }
    await _delete('first_dimension_margin');
    await _delete('second_dimension_margin');
    await _delete('second_dimension_max');
  }

  Future<void> _ensureResponsiveMarginDefaults() async {
    final Map<String, double> defaults = <String, double>{
      'margin_top': defaultMarginTopPercent,
      'margin_bottom': defaultMarginBottomPercent,
      'margin_left': defaultMarginLeftPercent,
      'margin_right': defaultMarginRightPercent,
    };
    for (final MapEntry<String, double> entry in defaults.entries) {
      if (_cache.containsKey(entry.key)) continue;
      await _set<double>(entry.key, entry.value);
    }
  }

  T _get<T>(String key, T defaultValue) {
    final dynamic value = _cache[key];
    if (value is T) return value;
    if (T == double && value is int) return value.toDouble() as T;
    return defaultValue;
  }

  /// 写一个本源键。作品级配置会话接管的键由 [PrefsCore] 改道进会话覆盖层（绑定配置的快照），
  /// 其余写全局偏好。存量格式：裸 `toString()`（读侧 [PrefCodec.decodeUntyped] 兼容）。
  Future<void> _set<T>(String key, T value) async {
    try {
      await _cache.write(key, value.toString());
    } catch (e, stack) {
      ErrorLogService.instance.log('ReaderSettings.write', e, stack);
      debugPrint('[ReaderSettings] write error: $e');
    }
  }

  /// 写一个本源键的原始串（字体表这类已编码的 JSON），判据同 [_set]。
  Future<void> _writeRaw(String key, String raw) => _cache.write(key, raw);

  /// 删掉一个本源键：作品级配置会话期间作品级键删在会话覆盖层（绑定配置的快照），
  /// 否则删全局偏好。
  Future<void> _delete(String key) => _cache.delete(key);

  /// BUG-1116：读侧统一走 [PrefCodec.decodeUntyped]，兼容两种历史写入格式：
  /// MediaSource.setPreference 写入的 PrefCodec 标签值（'b:false' / 'd:22.0'
  /// 等）+ 本类 [_set] 的裸 `toString()` 旧值。decodeUntyped 的非标签分支与
  /// 旧启发式（true/false → int → double → string）逐行等价，是严格超集，
  /// 旧裸值行为逐字节不变。（解码在 [_ReaderPrefsView] 里。）

  // ── Display settings (same Hive keys as old ReaderTtuSource) ──────

  /// 正文字号的出厂值（px）。书里写死的绝对字号以它为 1 倍缩放
  /// （[ReaderContentStyles] 的 `--fushi-font-scale`），所以没调过字号的人看到的不变。
  static const double defaultFontSize = 22;
  double get fontSize => _get<double>('font_size', defaultFontSize);
  Future<void> setFontSize(double v) => _set<double>('font_size', v);

  /// 正文字重（CSS `font-weight` 数值轴 100~900，步进 100）。默认 400 = CSS
  /// `normal`，此时 [ReaderContentStyles] **不发** `font-weight` 声明——书自带
  /// 样式表按原样生效，零行为变化（与 `text_indentation`/`paragraph_spacing`
  /// 的「默认值不注入」同一约定）。存 int 而非 double：字重是整数轴，存 double
  /// 会让 `toString()` 落 `400.0` 并直接生成非法 CSS。
  int get fontWeight => _get<int>('font_weight', 400);
  Future<void> setFontWeight(int v) => _set<int>('font_weight', v);

  double get lyricsFontSize => _get<double>('lyrics_font_size', 24);
  Future<void> setLyricsFontSize(double v) =>
      _set<double>('lyrics_font_size', v);

  /// TODO-368: 歌词字幕文字色，独立于主题色单独可调（参照视频字幕色）。存储为 ARGB
  /// int；`0`（完全透明，作为正文色永远无效）作哨兵 = 「未设置 / 跟随主题」，保持
  /// 向后兼容：未设过的用户落 0 → 消费端回退到主题文字色，与历史行为一致。
  int get lyricsTextColor => _get<int>('lyrics_text_color', 0);
  Future<void> setLyricsTextColor(int v) => _set<int>('lyrics_text_color', v);

  /// 清除自定义歌词色 → 回退跟随主题（哨兵 0）。
  Future<void> clearLyricsTextColor() => _set<int>('lyrics_text_color', 0);

  /// 歌词模式当前行高亮色（BUG：歌词模式高亮颜色无法修改）。ARGB int；`0` 哨兵 =
  /// 未设置，跟随播放器设计系统（MD3 primary / Apple 白）。覆盖层主题下当前行色
  /// 只认 CSS 变量 `--ly-current`，此偏好经 `LyricsModeHtml.themeVars` 的
  /// `currentColorOverride` 写进去，是用户改歌词高亮色的唯一通路。
  int get lyricsHighlightColor => _get<int>('lyrics_highlight_color', 0);
  Future<void> setLyricsHighlightColor(int v) =>
      _set<int>('lyrics_highlight_color', v);

  /// 清除自定义歌词高亮色 → 回退跟随播放器主题（哨兵 0）。
  Future<void> clearLyricsHighlightColor() =>
      _set<int>('lyrics_highlight_color', 0);

  double get lyricsMarginTop => _get<double>('lyrics_margin_top', 0);
  Future<void> setLyricsMarginTop(double v) =>
      _set<double>('lyrics_margin_top', v);

  double get lyricsMarginBottom => _get<double>('lyrics_margin_bottom', 0);
  Future<void> setLyricsMarginBottom(double v) =>
      _set<double>('lyrics_margin_bottom', v);

  double get lyricsMarginLeft => _get<double>('lyrics_margin_left', 0);
  Future<void> setLyricsMarginLeft(double v) =>
      _set<double>('lyrics_margin_left', v);

  double get lyricsMarginRight => _get<double>('lyrics_margin_right', 0);
  Future<void> setLyricsMarginRight(double v) =>
      _set<double>('lyrics_margin_right', v);

  /// TODO-907: 歌词模式竖排开关，**独立**于正文 `writing_mode`（正文默认
  /// vertical-rl，复用会连坐正文）。默认 `false` = 横排，向后兼容历史行为。
  bool get lyricsVerticalWriting =>
      _get<bool>('lyrics_vertical_writing', false);
  Future<void> setLyricsVerticalWriting(bool v) =>
      _set<bool>('lyrics_vertical_writing', v);

  /// TODO-908: 歌词听力沉浸模糊开关，**独立** bool key（不复用视频字幕键）。
  /// 默认 `false` = 不模糊，向后兼容历史行为。开启时仅当前句盖 8px 高斯模糊，
  /// hover / 点击显形。
  bool get lyricsBlur => _get<bool>('lyrics_blur', false);
  Future<void> setLyricsBlur(bool v) => _set<bool>('lyrics_blur', v);

  /// 歌词模式当前行的逐字跟读渐变（按播放进度从已读色扫到未读色）。默认 `true`
  /// = 历史行为；关掉后当前行整行用当前行色，不扫过（封面 / 背景与当前行同色系时
  /// 渐变看久了刺眼）。
  bool get lyricsSweep => _get<bool>('lyrics_sweep', true);
  Future<void> setLyricsSweep(bool v) => _set<bool>('lyrics_sweep', v);

  /// 歌词模式在两句之间灰显没被任何字幕认领的原文（朗读者跳读 / 转录没对上）。
  /// 默认 `true`；纯显示，不影响高亮、计时、统计。
  bool get lyricsShowSkippedText =>
      _get<bool>('lyrics_show_skipped_text', true);
  Future<void> setLyricsShowSkippedText(bool v) =>
      _set<bool>('lyrics_show_skipped_text', v);

  /// 歌词模式宽屏双栏左右互换（默认 `false` = 封面与播放卡在左、歌词在右）。
  bool get lyricsPanelMirrored => _get<bool>('lyrics_panel_mirrored', false);
  Future<void> setLyricsPanelMirrored(bool v) =>
      _set<bool>('lyrics_panel_mirrored', v);

  /// 歌词模式播放控件布局（`LyricsControlsStyle.wire`，MD3 / Apple 都读）：`modern` = 新版
  /// （默认，2026-10-31 用户拍板）/ `classic` = 经典布局。
  String get lyricsControlsStyle =>
      _get<String>('lyrics_controls_style', 'modern');
  Future<void> setLyricsControlsStyle(String v) =>
      _set<String>('lyrics_controls_style', v);

  /// 新版窄屏播放卡展开 / 收起（默认 `false` = 收起成迷你条，之后记住上次状态）。
  bool get lyricsControlsExpanded =>
      _get<bool>('lyrics_controls_expanded', false);
  Future<void> setLyricsControlsExpanded(bool v) =>
      _set<bool>('lyrics_controls_expanded', v);

  /// 歌词模式播放走过插图时的提示方式：`popup` = 弹出插图卡并按「图片暂停」秒数
  /// 停留（默认）/ `dot` = 只把封面位换成缩略图 + 红点，不弹、不停。
  String get lyricsIllustrationCue =>
      _get<String>('lyrics_illustration_cue', 'popup');
  Future<void> setLyricsIllustrationCue(String v) =>
      _set<String>('lyrics_illustration_cue', v);

  /// 歌词模式次要按钮布局 JSON（`LyricsControlLayout`）：宽屏 / 窄屏各一份，
  /// 空串 = 出厂布局。
  String get lyricsControlLayout => _get<String>('lyrics_control_layout', '');
  Future<void> setLyricsControlLayout(String v) =>
      _set<String>('lyrics_control_layout', v);
  String get lyricsCompactControlLayout =>
      _get<String>('lyrics_control_layout_compact', '');
  Future<void> setLyricsCompactControlLayout(String v) =>
      _set<String>('lyrics_control_layout_compact', v);

  /// 有声书正文当前句是否铺底色。默认 `true` = 历史行为；关掉后只靠
  /// [audioHighlightTextColor]（未设时用高亮色本身）给字上色、不加底色。
  bool get audioHighlightBackground =>
      _get<bool>('audio_highlight_background', true);
  Future<void> setAudioHighlightBackground(bool v) =>
      _set<bool>('audio_highlight_background', v);

  /// 有声书正文当前句的文字颜色。ARGB int；`0` 哨兵 = 不改字色（跟随正文）。
  int get audioHighlightTextColor => _get<int>('audio_highlight_text_color', 0);
  Future<void> setAudioHighlightTextColor(int v) =>
      _set<int>('audio_highlight_text_color', v);

  /// 新收藏句的颜色（反馈 fMicnouU6V）：五色之一（`kFavoriteHighlightColors` 的键），
  /// 收藏时写进 `FavoriteSentence.color`；已收藏的句子各自保留原色。
  String get favoriteHighlightColor => normalizeFavoriteHighlightColor(
    _get<String>(
      kFavoriteHighlightColorPrefKey,
      kDefaultFavoriteHighlightColor,
    ),
  );
  Future<void> setFavoriteHighlightColor(String v) => _set<String>(
    kFavoriteHighlightColorPrefKey,
    normalizeFavoriteHighlightColor(v),
  );

  /// 一类高亮的笔触配置：`<前缀>_style` / `_thickness` / `_opacity` / `_cover_ruby` /
  /// `_roughness` / `_animate` / `_underline_form` / `_underline_offset` 八个键，前缀见
  /// [HighlightKind.prefPrefix]（收藏
  /// `favorite_highlight`、查词 `lookup_highlight`、有声书 `audio_highlight`、搜索
  /// `search_highlight`）。没写过的键取 [HighlightKind.defaults]。
  HighlightStrokeConfig highlightStrokeConfig(HighlightKind kind) {
    final String p = kind.prefPrefix;
    final HighlightStrokeConfig d = kind.defaults;
    return HighlightStrokeConfig(
      style: HighlightStrokeStyle.fromWire(
        _get<String>('${p}_style', d.style.wireName),
      ),
      thickness: _get<double>('${p}_thickness', d.thickness),
      opacity: _get<double>('${p}_opacity', d.opacity),
      coverRuby: _get<bool>('${p}_cover_ruby', d.coverRuby),
      roughness: _get<double>('${p}_roughness', d.roughness),
      animate: _get<bool>('${p}_animate', d.animate),
      underlineForm: HighlightUnderlineForm.fromWire(
        _get<String>('${p}_underline_form', d.underlineForm.wireName),
      ),
      underlineOffset: _get<double>('${p}_underline_offset', d.underlineOffset),
    );
  }

  /// 写一类高亮的笔触配置（只写变了的键）。
  Future<void> setHighlightStrokeConfig(
    HighlightKind kind,
    HighlightStrokeConfig next,
  ) async {
    final String p = kind.prefPrefix;
    final HighlightStrokeConfig prev = highlightStrokeConfig(kind);
    if (next.style != prev.style) {
      await _set<String>('${p}_style', next.style.wireName);
    }
    if (next.thickness != prev.thickness) {
      await _set<double>('${p}_thickness', next.thickness);
    }
    if (next.opacity != prev.opacity) {
      await _set<double>('${p}_opacity', next.opacity);
    }
    if (next.coverRuby != prev.coverRuby) {
      await _set<bool>('${p}_cover_ruby', next.coverRuby);
    }
    if (next.roughness != prev.roughness) {
      await _set<double>('${p}_roughness', next.roughness);
    }
    if (next.animate != prev.animate) {
      await _set<bool>('${p}_animate', next.animate);
    }
    if (next.underlineForm != prev.underlineForm) {
      await _set<String>('${p}_underline_form', next.underlineForm.wireName);
    }
    if (next.underlineOffset != prev.underlineOffset) {
      await _set<double>('${p}_underline_offset', next.underlineOffset);
    }
  }

  /// 四类高亮的笔触配置（正文 CSS 生成器读它）。
  Map<HighlightKind, HighlightStrokeConfig> get highlightStrokeConfigs =>
      <HighlightKind, HighlightStrokeConfig>{
        for (final HighlightKind kind in HighlightKind.values)
          kind: highlightStrokeConfig(kind),
      };

  /// 行高的出厂值；书里写死的行高以它为 1 倍缩放（`--fushi-line-scale`）。
  static const double defaultLineHeight = 1.65;
  double get lineHeight => _get<double>('line_height', defaultLineHeight);
  Future<void> setLineHeight(double v) => _set<double>('line_height', v);

  /// **生效**的排版方向：「跟随原书」开着且当前打开的书声明了方向时取书本的
  /// （[bookWritingModeOverride]），否则取用户设置（[storedWritingMode]）。
  /// 渲染 / 分页 / 查词等所有消费点都读这一个 getter，书本覆盖只在这里决定一次。
  String get writingMode => bookWritingModeOverride ?? storedWritingMode;

  /// 用户设置的排版方向（持久化值，不含书本覆盖）。
  String get storedWritingMode => _get<String>('writing_mode', 'vertical-rl');
  Future<void> setWritingMode(String v) => _set<String>('writing_mode', v);

  // ── 跟随原书（反馈 sYPkmtitOM）──────────────────────────────────────

  static const String followBookLayoutKey = 'follow_book_layout';
  static const bool defaultFollowBookLayout = true;

  /// 「跟随原书排版」：开着时，书本元数据（EPUB `page-progression-direction` /
  /// `primary-writing-mode`，两项都没写时退到 `dc:language` 推只横排书写的语言）
  /// 给出的排版方向与翻页方向优先于全局设置；推不出的项照旧用全局设置。默认开。
  bool get followBookLayout =>
      _get<bool>(followBookLayoutKey, defaultFollowBookLayout);
  Future<void> setFollowBookLayout(bool v) =>
      _set<bool>(followBookLayoutKey, v);

  /// 打开中的书各自登记的书本排版（不持久化）。按登记顺序排，最后登记的生效；
  /// 一本书关闭时只撤自己那条，叠在下面的阅读器（若有）自动恢复它的书本排版。
  final Map<Object, BookOriginalLayout> _bookLayouts =
      <Object, BookOriginalLayout>{};

  /// 阅读器打开一本书时登记它的 [BookOriginalLayout]；同一 [owner] 重复登记会移到
  /// 最上层并替换旧值。
  void enterBookLayout(Object owner, BookOriginalLayout layout) {
    _bookLayouts.remove(owner);
    _bookLayouts[owner] = layout;
  }

  /// 撤销 [owner] 的登记（阅读器关闭时调用）。不是自己登记的不受影响。
  void leaveBookLayout(Object owner) {
    _bookLayouts.remove(owner);
  }

  /// 当前生效的书本排版（最后登记的那本）；没有打开的书为 null。
  BookOriginalLayout? get activeBookLayout =>
      _bookLayouts.isEmpty ? null : _bookLayouts.values.last;

  /// 「跟随原书」开着且当前书声明了排版方向时为书本值，否则 null。
  String? get bookWritingModeOverride =>
      followBookLayout ? activeBookLayout?.writingMode : null;

  /// 「跟随原书」开着且当前书声明了翻页方向时为书本值，否则 null。
  String? get bookSpreadDirectionOverride =>
      followBookLayout ? activeBookLayout?.spreadDirection : null;

  /// 偏好 `view_mode` 存冻结字符串（'paginated' / 'continuous' / 'vn'），编解码见
  /// [ReaderViewMode.readPreference]。
  ReaderViewMode get viewMode => ReaderViewMode.readPreference(_get<String>);
  Future<void> setViewMode(ReaderViewMode v) =>
      ReaderViewMode.writePreference(v, _set<String>);

  /// `true` only in the legacy native-scroll (连续) mode. VN mode is a
  /// distinct page-flip stage, NOT continuous — keep this strict so the
  /// continuous-only reanchor/scroll-zero guards (chrome/navigation parts) do
  /// NOT fire for VN. TODO-909.
  bool get isContinuousMode => viewMode == ReaderViewMode.continuous;

  /// TODO-909: VN (Visual-Novel) is the third book view-mode, alongside
  /// `'paginated'` / `'continuous'`. It detaches the chapter and renders one
  /// Block/sentence screen at a time on its own stage.
  bool get isVnMode => viewMode == ReaderViewMode.vn;

  // ── VN (Visual-Novel) settings (TODO-909) ──────────────────────────────
  // Defaults copied from hoshi a ReaderSettings.kt (🔒③). per-Profile global,
  // same `src:reader_fushi:` Drift mechanism as view_mode. All six values are
  // exposed by the reading settings schema and consumed by the VN shell.

  /// Typewriter reveal speed in chars/sec (0 = instant). hoshi default 45.
  int get visualNovelRevealSpeed =>
      _get<int>('vn_reveal_speed', 45).clamp(0, 120);
  Future<void> setVisualNovelRevealSpeed(int v) =>
      _set<int>('vn_reveal_speed', v.clamp(0, 120));

  /// `'block'` (one Block per screen) or `'sentences'` (group N sentences).
  String get visualNovelScreenMode {
    final String raw = _get<String>('vn_screen_mode', 'block').toLowerCase();
    return raw == 'sentence' || raw == 'sentences' ? 'sentences' : 'block';
  }

  Future<void> setVisualNovelScreenMode(String v) {
    final String norm = v.toLowerCase() == 'sentences' ? 'sentences' : 'block';
    return _set<String>('vn_screen_mode', norm);
  }

  /// Sentences per screen in `'sentences'` mode (1-12). hoshi default 1.
  int get visualNovelSentencesPerScreen =>
      _get<int>('vn_sentences_per_screen', 1).clamp(1, 12);
  Future<void> setVisualNovelSentencesPerScreen(int v) =>
      _set<int>('vn_sentences_per_screen', v.clamp(1, 12));

  /// Keep 「」/『』 dialogue brackets intact when splitting sentences.
  bool get visualNovelPreserveDialogueBubbles =>
      _get<bool>('vn_preserve_dialogue', false);
  Future<void> setVisualNovelPreserveDialogueBubbles(bool v) =>
      _set<bool>('vn_preserve_dialogue', v);

  /// Advance to the next screen on a blank tap. hoshi default false
  /// (commit `42c0bab`).
  bool get visualNovelClickAdvance => _get<bool>('vn_click_advance', false);
  Future<void> setVisualNovelClickAdvance(bool v) =>
      _set<bool>('vn_click_advance', v);

  /// Merge Sasayaki cues that straddle a screen boundary.
  bool get visualNovelMergeCrossScreenSentenceAudioCues =>
      _get<bool>('vn_merge_cross_screen_cues', false);
  Future<void> setVisualNovelMergeCrossScreenSentenceAudioCues(bool v) =>
      _set<bool>('vn_merge_cross_screen_cues', v);

  String get theme => _get<String>('theme', 'light-theme');
  Future<void> setTheme(String v) => _set<String>('theme', v);

  /// 振假名显示形态，四态（前三态对齐 Hoshi Reader iOS `FuriganaMode`，
  /// 2026-09-11 用户拍板；`dimmed` 是 2026-09-12 用户追加的第四态）：
  ///  * `off`    —— 原样显示（历史值 `show`）；
  ///  * `toggle` —— 默认隐藏（`visibility:hidden`，注音轨占位保留、行高不抖），
  ///                点一个 `<ruby>` 揭示一个，且那一下不查词（历史值 `partial`；
  ///                历史 `toggle` 是「双击整页切换」，并入此态，整页揭示改由
  ///                `readerToggleFurigana` 快捷键承担）；
  ///  * `hidden` —— `display:none`（历史值 `hide`）；
  ///  * `dimmed` —— 照常显示但淡显（`opacity`，不改颜色，深浅主题都成立），
  ///                `readerToggleFurigana` 快捷键在此态是「临时恢复全亮」。
  /// 持久化键 `furigana_mode` 不变，旧值经 [normalizeFuriganaMode] 归一化。
  String get furiganaMode {
    final dynamic raw = _cache['hide_furigana'];
    final bool? legacy = raw is bool ? raw : null;
    if (legacy != null) {
      final String oldStyle = _get<String>(
        'furigana_style',
        'partial',
      ).toLowerCase();
      final String mode = legacy ? 'hidden' : 'off';
      final String merged = normalizeFuriganaMode(
        (legacy && (oldStyle == 'partial' || oldStyle == 'toggle'))
            ? oldStyle
            : mode,
      );
      _set<String>('furigana_mode', merged);
      _delete('hide_furigana');
      _delete('furigana_style');
      return merged;
    }
    return normalizeFuriganaMode(_get<String>('furigana_mode', 'off'));
  }

  Future<void> setFuriganaMode(String v) =>
      _set<String>('furigana_mode', normalizeFuriganaMode(v));

  double get textIndentation => _get<double>('text_indentation', 0);
  Future<void> setTextIndentation(double v) =>
      _set<double>('text_indentation', v);

  /// TODO-861①（移植 Hoshi `ebf5423`）：段落间距（em）。>0 时给 `<p>` 注入主轴方向
  /// 的 margin（横排 top/bottom、竖排 left/right，见 `ReaderContentStyles.css`）。
  /// 默认 `0` = 无段间距，向后兼容历史行为。
  double get paragraphSpacing => _get<double>('paragraph_spacing', 0);
  Future<void> setParagraphSpacing(double v) =>
      _set<double>('paragraph_spacing', v);

  /// TODO-861④（移植 Hoshi `f286108`）：图片防剧透模糊。开启时大图（block-img，
  /// 含 svg 封面）盖 24px 高斯模糊，点击一次揭开。默认 `false` = 不模糊，向后兼容。
  bool get blurImages => _get<bool>('blur_images', false);
  Future<void> setBlurImages(bool v) => _set<bool>('blur_images', v);

  double get marginTop => _get<double>('margin_top', defaultMarginTopPercent);
  Future<void> setMarginTop(double v) =>
      _set<double>('margin_top', normalizeMarginPercent(v));

  double get marginBottom =>
      _get<double>('margin_bottom', defaultMarginBottomPercent);
  Future<void> setMarginBottom(double v) =>
      _set<double>('margin_bottom', normalizeMarginPercent(v));

  double get marginLeft =>
      _get<double>('margin_left', defaultMarginLeftPercent);
  Future<void> setMarginLeft(double v) =>
      _set<double>('margin_left', normalizeMarginPercent(v));

  double get marginRight =>
      _get<double>('margin_right', defaultMarginRightPercent);
  Future<void> setMarginRight(double v) =>
      _set<double>('margin_right', normalizeMarginPercent(v));

  /// 单双页（[ReaderPageSpread]）。持久化键沿用旧「每页列数」的 `page_columns`
  /// （冻结不改名）：0 = 自动、1 = 单页、≥ 2 = 双页（旧版的 3、4 栏读出来是双页）。
  ReaderPageSpread get pageSpread =>
      ReaderPageSpread.fromStored(_get<int>('page_columns', 0));
  Future<void> setPageSpread(ReaderPageSpread v) =>
      _set<int>('page_columns', v.storedValue);

  /// 「中缝折痕」显示风格：翻页模式一屏两栏时在两页之间画书脊阴影（见
  /// [ReaderContentStyles.pageCreaseCss]）。默认关：不改变既有书面观感。
  bool get pageCrease => _get<bool>('page_crease', false);
  Future<void> setPageCrease(bool v) => _set<bool>('page_crease', v);

  /// `off`, `on`, or `auto`.
  ///
  /// BUG-1280：默认从 `auto` 改为 `off`。`auto` 会在打开书时按 OPF 元数据 /
  /// 边缘匹配**自动**把相邻整页图章节配对成双页展开，用户没主动选过就被切进一种
  /// 手势契约完全不同的独立文档（[buildSpreadPageHtml]，无正文 fushiReader）。
  /// 双页展开保留为显式选项（阅读器快捷设置里的 off/on/auto 三选一），只是不再
  /// 是没设置过的用户的默认落点。已显式设过本键的用户读到的是自己的存值，不受影响。
  String get spreadMode => _get<String>('spread_mode', 'off');
  Future<void> setSpreadMode(String v) => _set<String>('spread_mode', v);

  /// **生效**的页序，`ltr` or `rtl`：「跟随原书」开着且书声明了
  /// `page-progression-direction` 时取书本的（[bookSpreadDirectionOverride]），
  /// 否则取用户设置（[storedSpreadDirection]）。
  String get spreadDirection =>
      bookSpreadDirectionOverride ?? storedSpreadDirection;

  /// 用户设置的页序（持久化值，不含书本覆盖）。
  String get storedSpreadDirection => _get<String>('spread_direction', 'rtl');
  Future<void> setSpreadDirection(String v) =>
      _set<String>('spread_direction', v);

  /// TODO-1128: when true, the reader folds each run of trailing standalone
  /// single-image (0-char) chapters into the preceding text chapter's
  /// continuous flow instead of paging to each illustration separately.
  /// A structural layout key. Now defaults to true: the conservative
  /// first-ship default (false) made every illustration steal a page turn,
  /// which is the wrong reading rhythm for the light novels this targets.
  /// Users who explicitly turned it off keep their stored `false` — `_get`
  /// never persists a default, so only an explicit `_set` wins over this.
  bool get mergeImagePages => _get<bool>('merge_image_pages', true);
  Future<void> setMergeImagePages(bool v) => _set<bool>('merge_image_pages', v);

  /// EPUB 阅读器渲染引擎：`'fushi_layout'`（试用，自研多语种规范引擎）或 `'webview'`（默认 WebView）。
  String get readerRenderEngine {
    final String raw = _get<String>('reader_render_engine', 'webview');
    return raw == 'fushi_layout' ? 'fushi_layout' : 'webview';
  }

  Future<void> setReaderRenderEngine(String v) => _set<String>(
    'reader_render_engine',
    v == 'fushi_layout' ? 'fushi_layout' : 'webview',
  );

  /// 查词弹窗渲染引擎：`'fushi_layout'`（试用，自研交互排版引擎）或 `'webview'`（默认 WebView）。
  String get popupRenderEngine {
    final String raw = _get<String>('popup_render_engine', 'webview');
    return raw == 'fushi_layout' ? 'fushi_layout' : 'webview';
  }

  Future<void> setPopupRenderEngine(String v) => _set<String>(
    'popup_render_engine',
    v == 'fushi_layout' ? 'fushi_layout' : 'webview',
  );

  /// JLREQ §2.2 / §4.2 基本版面行网格（含注音行与正文行锁定统一网格步长）。
  bool get typographyKihonHanmen => _get<bool>('typography_kihon_hanmen', true);
  Future<void> setTypographyKihonHanmen(bool v) =>
      _set<bool>('typography_kihon_hanmen', v);

  /// JLREQ / CLREQ 段落首尾标点悬挂（`hanging-punctuation: first allow-end`）。
  bool get typographyHangingPunctuation =>
      _get<bool>('typography_hanging_punctuation', true);
  Future<void> setTypographyHangingPunctuation(bool v) =>
      _set<bool>('typography_hanging_punctuation', v);

  /// 跨语种回退字体视觉字高协调（`-fl-font-harmonize: auto`）。
  bool get typographyHarmonizeFonts =>
      _get<bool>('typography_harmonize_fonts', true);
  Future<void> setTypographyHarmonizeFonts(bool v) =>
      _set<bool>('typography_harmonize_fonts', v);

  /// 东亚标点宽度制度：`'normal'`（标准挤压）、`'kaiming'`（开明制）或 `'fullwidth'`（全角制）。
  String get typographyPunctuationStyle {
    final String raw = _get<String>('typography_punctuation_style', 'normal');
    if (raw == 'kaiming' || raw == 'fullwidth') return raw;
    return 'normal';
  }

  Future<void> setTypographyPunctuationStyle(String v) => _set<String>(
    'typography_punctuation_style',
    (v == 'kaiming' || v == 'fullwidth') ? v : 'normal',
  );

  bool get enableVerticalFontKerning => _get<bool>('vert_kerning', false);
  Future<void> setEnableVerticalFontKerning(bool v) =>
      _set<bool>('vert_kerning', v);

  bool get enableFontVPAL => _get<bool>('font_vpal', false);
  Future<void> setEnableFontVPAL(bool v) => _set<bool>('font_vpal', v);

  String get verticalTextOrientation =>
      _get<String>('vert_text_orient', 'mixed');
  Future<void> setVerticalTextOrientation(String v) =>
      _set<String>('vert_text_orient', v);

  /// 中文竖排时把弯引号 “ ” 画成直角引号（见 `ReaderVerticalQuoteFont`）。
  bool get verticalCornerQuotes => _get<bool>('vert_corner_quotes', true);
  Future<void> setVerticalCornerQuotes(bool v) =>
      _set<bool>('vert_corner_quotes', v);

  bool get enableTextJustification => _get<bool>('text_justify', false);
  Future<void> setEnableTextJustification(bool v) =>
      _set<bool>('text_justify', v);

  /// 「优先书籍样式」。书写死的字号始终按用户字号的倍率缩放；关掉时书写死的字体换成用户选的
  /// 正文字体、行高按倍率缩放（[ReaderContentStyles] 的 `_authorTypeCss` + 引擎的
  /// author_styles.js，反馈 faNr7qYulV / y638RgXk6b）。
  ///
  /// When true the reader stops stamping `!important` on the image-sizing and
  /// link-colour declarations it generates, so the book's own stylesheet wins.
  /// Defaults to true: publisher CSS is authored for the illustrations it ships
  /// with, and overriding it by default distorted spreads and full-bleed art.
  /// Same persistence rule as [mergeImagePages] — an explicit user `false` wins.
  bool get prioritizeReaderStyles => _get<bool>('reader_styles', true);
  Future<void> setPrioritizeReaderStyles(bool v) =>
      _set<bool>('reader_styles', v);

  // ── Behavior settings ─────────────────────────────────────────────

  bool get autoReadOnLookup => _get<bool>('auto_read_on_lookup', true);
  Future<void> toggleAutoReadOnLookup() =>
      _set<bool>('auto_read_on_lookup', !autoReadOnLookup);

  static int normalizeLookupAudioVolume(num value) =>
      value.round().clamp(0, 100).toInt();

  int get lookupAudioVolume =>
      _get<int>('lookup_audio_volume', 100).clamp(0, 100).toInt();
  Future<void> setLookupAudioVolume(num value) =>
      _set<int>('lookup_audio_volume', normalizeLookupAudioVolume(value));

  double get dismissSwipeSensitivity =>
      _get<double>('dismiss_swipe_sensitivity', 0.6);
  Future<void> setDismissSwipeSensitivity(double v) =>
      _set<double>('dismiss_swipe_sensitivity', v);

  /// TODO-407②：查词弹窗是否允许"水平滑动关闭"（[SwipeDismissWrapper]）。桌面端
  /// （Windows/Linux）鼠标左键框选正文与滑动手势的位移序列同形，默认关闭滑动关闭、
  /// 用顶栏 X 兜底；触摸为主的平台（macOS/iOS/Android）默认开启。未持久化覆盖时
  /// 回退到 [defaultSwipeToClose]，让"换平台即取该平台默认"成立。
  bool get enableSwipeToClose => _get<bool>(
    'enable_swipe_to_close',
    defaultSwipeToClose(defaultTargetPlatform),
  );
  Future<void> setEnableSwipeToClose(bool v) =>
      _set<bool>('enable_swipe_to_close', v);

  /// 纯函数：某平台下查词弹窗"滑动关闭"的默认开关。Windows/Linux 默认 false
  /// （鼠标框选易误触），其余（macOS/iOS/Android/fuchsia）默认 true。
  static bool defaultSwipeToClose(TargetPlatform platform) =>
      !(platform == TargetPlatform.windows || platform == TargetPlatform.linux);

  /// 翻页滑动**灵敏度**（TODO-113 / BUG-2563）。1.0 = 默认手感；**值越大越灵敏**
  /// （更短的滑动即可翻页），越小越迟钝（需滑得更远）。阈值取 `base / 灵敏度`，
  /// 见 [swipePageTurnDistThresholds] 与 webview.part.dart `_buildReaderEngineConfig`。
  ///
  /// BUG-2563：旧语义是**阈值倍数**（值越大阈值越大 = 越迟钝），但 UI 上这条 slider
  /// 的标题是「滑动翻页灵敏度」且没有读数（见 settings_schema_reading.dart），于是
  /// 「想更灵敏 → 往右拖」得到的恰恰是**更迟钝**，且用户无从发现自己拖反了。语义在此
  /// 翻正：持久化的值就是灵敏度本身，与标题一致，slider 往右恒为更灵敏。
  static const double minSwipePageTurnSensitivity = 0.5;
  static const double maxSwipePageTurnSensitivity = 3.0;

  static double normalizeSwipePageTurnSensitivity(num value) => value
      .toDouble()
      .clamp(minSwipePageTurnSensitivity, maxSwipePageTurnSensitivity)
      .toDouble();

  /// 灵敏度系数的默认值（1.0 = 默认「轻快」手感）。提成常量是因为 BUG-1426 之后
  /// 它有了**第二个**读取方：spread 独立文档在 settings 尚未就绪时也要算滑动阈值，
  /// 那里若各写一个字面量 1.0，改默认手感只会改到其中一半。
  static const double defaultSwipePageTurnSensitivity = 1.0;

  /// 语义翻正后的持久化 key。**刻意换了新 key**：旧 key 存的是「阈值倍数」，与新
  /// 语义互为倒数，同一个 key 无法区分「旧值 2.0（最迟钝）」与「新值 2.0（很灵敏）」，
  /// 沿用会把老用户的设置整个翻反。
  static const String swipeSensitivityKey = 'swipe_page_turn_sensitivity_v2';

  /// 旧「阈值倍数」key。只读、不再写入；[swipePageTurnSensitivity] 读不到新 key 时
  /// 取它的**倒数**换算出等效灵敏度（倍数 2.0 = 迟钝一倍 = 灵敏度 0.5）。
  static const String legacySwipeSensitivityMultiplierKey =
      'swipe_page_turn_sensitivity';

  /// 读时换算而非写盘迁移：[applyPrefsSnapshot] 是**不跑迁移、不写盘**的只读旁路
  /// （`ReaderFushiSource.resolveEffectiveReaderSettings` 走它），写盘迁移只挂在
  /// `loadFromPrefsSnapshot` 上会让两条路径读出不同的手感。
  double get swipePageTurnSensitivity {
    final dynamic stored = _cache[swipeSensitivityKey];
    if (stored is num) return normalizeSwipePageTurnSensitivity(stored);
    final dynamic legacyMultiplier =
        _cache[legacySwipeSensitivityMultiplierKey];
    if (legacyMultiplier is num && legacyMultiplier > 0) {
      return normalizeSwipePageTurnSensitivity(
        1.0 / legacyMultiplier.toDouble(),
      );
    }
    return defaultSwipePageTurnSensitivity;
  }

  Future<void> setSwipePageTurnSensitivity(double v) =>
      _set<double>(swipeSensitivityKey, normalizeSwipePageTurnSensitivity(v));

  /// 基础滑动翻页阈值：纯距离触发 [baseSwipeDistPx]，配合速度的快速短滑触发
  /// [baseSwipeFastDistPx] + [baseSwipeFastVelocityPxPerSec]。灵敏度 1.0 = 24 / 12 / 300。
  ///
  /// BUG-手机翻页迟钝：最早的 72 / 36 是照桌面鼠标手感定的，手机上「要滑很长才翻」，
  /// 一度降到 44 / 22。
  ///
  /// BUG-2563：44 仍明显钝于参考实现。Hoshi-Reader-Android 的
  /// `SwipePageTouchListener.kt` 只有一个判据——`|dx| >= 72` **原始设备像素**且
  /// `|dx| >= |dy|`，且那个 72 **不做 density 换算**，因此在 3x 屏手机上的有效阈值
  /// 只有 **24 CSS px**（2.75x 屏约 26），本仓的 44 差不多是它的 1.8 倍。对齐到 24。
  ///
  /// 速度门同理：Hoshi 没有任何自定义速度阈值，只靠 Android `GestureDetector` 内部
  /// 的 fling 下限（`scaledMinimumFlingVelocity`，平台默认 50 dp/s）。本仓原先要
  /// 900 px/s——比 Android `ViewPager` 的 400 dp/s 还高一倍多，「快速短滑」这条路
  /// 实际上几乎从不触发。降到 300 px/s（仍高于平台 fling 下限，不至于把惯性滚动
  /// 的尾巴误判成翻页）。
  static const int baseSwipeDistPx = 24;
  static const int baseSwipeFastDistPx = 12;
  static const int baseSwipeFastVelocityPxPerSec = 300;

  /// 查词「原地轻点」的触摸轨迹半径（CSS px）。**固定值、不随灵敏度系数缩放**——
  /// 它是「点」与「滑」的意图判据，不是翻页距离。
  ///
  /// BUG-手机翻短了会查词：旧实现把查词框上界直接取成翻页距离阈值（72px），于是任何
  /// 够不到翻页阈值的横滑都落进查词分支被当成点词。
  ///
  /// BUG-iPhone 滑动误查词：只比较按下/松手坐标且放宽到 28px，短促滚动、惯性滚动，
  /// 以及手指移出后回到起点都会伪装成 tap。现在以完整触摸轨迹的最大径向位移判定，
  /// 10px 内保留自然手指抖动；一旦越界，本次手势永久归为 pan，即便松手又回到起点也
  /// 不查词。TODO-971 的慢点词由去掉 500ms 时限保证，不需要宽松的 28px 框。
  static const int tapSlopPx = 10;

  /// 把 [sensitivity] 解析成 JS `_gestureEnd` 用的三个阈值。**灵敏度越大阈值越小**
  /// （越灵敏，更短/更慢的滑动即可翻页）。这是 reader 注入脚本与守卫测试共用的单一
  /// 真相，保证「改灵敏度→阈值变」在 UI 与 JS 两侧一致（TODO-113）。
  ///
  /// [dist] 的下界是 `tapSlopPx + 1`，不是一个随手定的小数：低于它，一次净位移不到
  /// 查词轨迹半径的横向抖动就会翻页，「点词」会被翻页整片吃掉。tap 判的是**轨迹**
  /// 半径、swipe 判的是**净位移**，而轨迹半径恒 ≥ 净位移，所以只要 `dist > tapSlopPx`
  /// 两者就不可能同时命中。
  static ({int dist, int fastDist, int fastVelocity})
  swipePageTurnDistThresholds(double sensitivity) {
    final double s = normalizeSwipePageTurnSensitivity(sensitivity);
    return (
      dist: (baseSwipeDistPx / s).round().clamp(tapSlopPx + 1, 600),
      fastDist: (baseSwipeFastDistPx / s).round().clamp(8, 600),
      fastVelocity: (baseSwipeFastVelocityPxPerSec / s).round().clamp(80, 4000),
    );
  }

  /// 鼠标滚轮翻页的节流间隔（毫秒）：滚一下翻一页后，此时长内忽略后续滚轮事件。
  /// 越大翻页越慢。默认 450ms（旧实现写死 250ms，偏快）。
  int get wheelPageTurnInterval => _get<int>('wheel_page_turn_interval', 450);
  Future<void> setWheelPageTurnInterval(int v) =>
      _set<int>('wheel_page_turn_interval', v);

  // ── 翻页动画（只在翻页 / paginated 模式生效）────────────────────────
  // 值域与降级规则唯一出处 page_turn_animation.dart（与漫画阅读器共用）；小说默认卷页。

  static const String pageTurnAnimationKey = 'page_turn_animation';
  static const String pageTurnAnimationSpeedKey = 'page_turn_animation_speed';
  static const String pageTurnFollowDragKey = 'page_turn_follow_drag';

  /// 小说阅读器翻页效果的出厂默认（用户 2026-11-06 拍板：卷页，原为淡入淡出）。
  static const PageTurnAnimation defaultPageTurnAnimation =
      PageTurnAnimation.curl;
  static const PageTurnAnimationSpeed defaultPageTurnAnimationSpeed =
      PageTurnAnimationSpeed.normal;
  static const bool defaultPageTurnFollowDrag = true;

  /// 用户选的翻页效果（未经墨水屏 / 减弱动态效果降级，降级见
  /// [effectivePageTurnAnimation]）。存字符串 key，未知值回落默认。
  PageTurnAnimation get pageTurnAnimation => PageTurnAnimation.fromKey(
    _cache[pageTurnAnimationKey]?.toString(),
    fallback: defaultPageTurnAnimation,
  );
  Future<void> setPageTurnAnimation(PageTurnAnimation v) =>
      _set<String>(pageTurnAnimationKey, v.key);

  PageTurnAnimationSpeed get pageTurnAnimationSpeed {
    final dynamic stored = _cache[pageTurnAnimationSpeedKey];
    return stored == null
        ? defaultPageTurnAnimationSpeed
        : PageTurnAnimationSpeed.fromKey(stored.toString());
  }

  Future<void> setPageTurnAnimationSpeed(PageTurnAnimationSpeed v) =>
      _set<String>(pageTurnAnimationSpeedKey, v.key);

  /// 拖动跟手（只对平移 / 覆盖两种有位移的效果有意义）。
  bool get pageTurnFollowDrag =>
      _get<bool>(pageTurnFollowDragKey, defaultPageTurnFollowDrag);
  Future<void> setPageTurnFollowDrag(bool v) =>
      _set<bool>(pageTurnFollowDragKey, v);

  // ── 点击翻页区域（indZkg2A0I）：三种 view mode 共用，语义见 reader_tap_zones.dart。
  static const String tapZoneLayoutKey = 'tap_zone_layout';

  /// 出厂默认关闭：保持「点空白只管工具栏」的旧行为。
  static const ReaderTapZoneLayout defaultTapZoneLayout =
      ReaderTapZoneLayout.disabled;

  ReaderTapZoneLayout get tapZoneLayout =>
      ReaderTapZoneLayout.fromKey(_cache[tapZoneLayoutKey]?.toString());
  Future<void> setTapZoneLayout(ReaderTapZoneLayout v) =>
      _set<String>(tapZoneLayoutKey, v.key);

  /// 连续（滚动）模式拉过章首 / 章末切章的阻尼档（反馈 R7k887yaJI）。语义见
  /// [ContinuousChapterTurnResistance]；只在连续模式的触摸手势上生效。
  static const String continuousChapterTurnResistanceKey =
      'continuous_chapter_turn_resistance';

  ContinuousChapterTurnResistance get continuousChapterTurnResistance =>
      ContinuousChapterTurnResistance.fromKey(
        _cache[continuousChapterTurnResistanceKey]?.toString(),
      );
  Future<void> setContinuousChapterTurnResistance(
    ContinuousChapterTurnResistance v,
  ) => _set<String>(continuousChapterTurnResistanceKey, v.key);

  /// 连续（滚动）模式章节无缝衔接（反馈 R7k887yaJI ③，默认关）：前后章挂在同一文档里
  /// 一起滚动，滚过章界不再整章重载。设计见
  /// `docs/specs/2026-11-07-continuous-seamless-chapters-design.md`。
  static const String continuousSeamlessChaptersKey =
      'continuous_seamless_chapters';

  bool get continuousSeamlessChapters =>
      _get<bool>(continuousSeamlessChaptersKey, false);
  Future<void> setContinuousSeamlessChapters(bool v) =>
      _set<bool>(continuousSeamlessChaptersKey, v);

  bool get highlightOnTap => _get<bool>('highlight_on_tap', true);
  Future<void> toggleHighlightOnTap() =>
      _set<bool>('highlight_on_tap', !highlightOnTap);

  bool get showTopProgressBar => _get<bool>('show_top_progress_bar', true);
  Future<void> toggleShowTopProgressBar() =>
      _set<bool>('show_top_progress_bar', !showTopProgressBar);

  /// 底部状态行左段「阅读计时器」（计时器图标 + 字/时 + 本次时长）是否显示
  /// （per-reader，每本书各自记忆）。默认 true = 现状。与 [showTopProgressBar]
  /// 正交；两个都关时整条状态行不画也不占预留（见 `readerStatusFooterEnabled`）。
  /// 只关显示，不停表——计时账仍在 `StudyClock` 照记。
  bool get showReadingTimer => _get<bool>('show_reading_timer', true);
  Future<void> toggleShowReadingTimer() =>
      _set<bool>('show_reading_timer', !showReadingTimer);

  /// 读数胶囊里的「本次字数」段是否显示（per-reader）。默认 false（反馈 9BZA2runry
  /// 拍板：字数 / 阅读速度读数做成开关、默认关，想看的人在阅读设置里打开）。
  bool get showSessionChars => _get<bool>('show_session_chars', false);
  Future<void> toggleShowSessionChars() =>
      _set<bool>('show_session_chars', !showSessionChars);

  /// 读数胶囊里的「本次字每时」段是否显示（per-reader）。默认 false（同上，9BZA2runry）。
  bool get showCharsPerHour => _get<bool>('show_chars_per_hour', false);
  Future<void> toggleShowCharsPerHour() =>
      _set<bool>('show_chars_per_hour', !showCharsPerHour);

  /// 悬浮控制栏收起后读数胶囊是否留在屏上（per-reader）。默认 true；false = 读数
  /// 随控制栏一起收起、屏底只剩细进度线（此前行为）。
  bool get statusFooterPersistent =>
      _get<bool>('status_footer_persistent', true);
  Future<void> toggleStatusFooterPersistent() =>
      _set<bool>('status_footer_persistent', !statusFooterPersistent);

  /// 常驻页眉 / 页脚的槽位布局 JSON（per-reader，`ReaderStatusBarLayout.encode`）。
  /// 空串 = 默认（页眉页脚都不放内容，反馈 JONk4qmF8V 拍板默认不显示）。
  String get statusBarLayout => _get<String>('reader_status_bar_layout', '');
  Future<void> setStatusBarLayout(String value) =>
      _set<String>('reader_status_bar_layout', value);

  /// 页眉 / 页脚分区手势绑定 JSON（per-reader，`ReaderStatusBarActions.encode`）。
  /// 空串 = 都没绑（点按仍是唤出 / 收起控制栏）。
  String get statusBarActions => _get<String>('reader_status_bar_actions', '');
  Future<void> setStatusBarActions(String value) =>
      _set<String>('reader_status_bar_actions', value);

  bool get keepScreenAwake => _get<bool>('keep_screen_awake', true);
  Future<void> toggleKeepScreenAwake() =>
      _set<bool>('keep_screen_awake', !keepScreenAwake);
  Future<void> setKeepScreenAwake(bool value) =>
      _set<bool>('keep_screen_awake', value);

  // TODO-728②：有声书底栏是否显示「当前句子」cue 文本（per-reader，每本书各自
  // 记忆）。默认 true = 现状（始终显示）；false = 隐藏 cue 文本但保留布局占位，
  // 底栏其它控件位置不动。
  bool get showBottomBarCue => _get<bool>('show_bottom_bar_cue', true);
  Future<void> toggleShowBottomBarCue() =>
      _set<bool>('show_bottom_bar_cue', !showBottomBarCue);

  // TODO-728: top reading-progress position (per-reader). One of
  // 'left' | 'center' | 'right'; default 'center' = current behavior
  // (centered between left/right 96px insets). Normalized on read so an
  // unexpected stored value degrades to 'center'.
  static String normalizeTopProgressPosition(String value) => switch (value) {
    'left' || 'center' || 'right' => value,
    _ => 'center',
  };

  String get topProgressPosition => normalizeTopProgressPosition(
    _get<String>('top_progress_position', 'center'),
  );
  Future<void> setTopProgressPosition(String v) =>
      _set<String>('top_progress_position', normalizeTopProgressPosition(v));

  // TODO-975 决策#3：「点空白处隐藏控制栏」开启 ⟺ 底栏进入悬浮模式（点击唤出、
  // 计时自动收起、不占正文位置）。复用此既有 key 作为底栏悬浮开关，不新增独立偏好
  // （单一真相源、消除并列开关的特例分支）。默认 true = 底栏悬浮（点击唤出、自动收起）。
  bool get tapEmptyToHideChrome => _get<bool>('tap_empty_hide_chrome', true);
  Future<void> toggleTapEmptyToHideChrome() =>
      _set<bool>('tap_empty_hide_chrome', !tapEmptyToHideChrome);

  /// TODO-975 决策#2：顶部阅读进度悬浮开关（与底栏悬浮独立，时长共用）。开启时顶部
  /// 进度变成「点击唤出、计时自动收起、不占正文位置」。默认 true = 悬浮（不占 18px
  /// 预留）。与 [showTopProgressBar] 正交：进度关时本开关在 UI 隐藏。
  bool get topProgressFloating => _get<bool>('top_progress_floating', true);
  Future<void> toggleTopProgressFloating() =>
      _set<bool>('top_progress_floating', !topProgressFloating);

  /// TODO-975 决策#1：悬浮 chrome（顶部进度 / 底栏）唤出后自动收起的时长（毫秒），
  /// 顶部与底栏共用同一个值。默认 [kDefaultAutoHideChromeMillis]（3000ms），可调滑块
  /// 1000–10000，越界值经 [normalizeAutoHideChromeMillis] 归一。
  int get autoHideChromeMillis => normalizeAutoHideChromeMillis(
    _get<int>('auto_hide_chrome_millis', kDefaultAutoHideChromeMillis),
  );
  Future<void> setAutoHideChromeMillis(int v) =>
      _set<int>('auto_hide_chrome_millis', normalizeAutoHideChromeMillis(v));

  /// 关掉顶栏和底栏，由应用内悬浮球接管（返回 / 设置 / 开回栏的键固定在球上）。
  /// 默认 false。只在应用内悬浮球开着时生效，判据见 `readerToolbarsHidden`。
  bool get hideToolbars => _get<bool>('hide_toolbars', false);
  Future<void> setHideToolbars(bool v) => _set<bool>('hide_toolbars', v);

  bool get invertSwipeDirection => _get<bool>('invert_swipe_direction', true);
  Future<void> toggleInvertSwipeDirection() =>
      _set<bool>('invert_swipe_direction', !invertSwipeDirection);

  // TODO-120: 反转键盘方向键翻页方向（仅键盘方向键，与滑动反转独立）。
  // 默认 false = 现有行为（方向键跟随阅读方向）；true = 在最终方向上整体取反。
  bool get reverseArrowPageTurn => _get<bool>('reverse_arrow_page_turn', false);
  Future<void> toggleReverseArrowPageTurn() =>
      _set<bool>('reverse_arrow_page_turn', !reverseArrowPageTurn);

  // TODO-830: 反转有声书底栏 ⏮⏭ 前进/后退按钮的功能方向（per-reader，每本书
  // 各自记忆，与 invert_swipe_direction / reverse_arrow_page_turn 一致）。
  // 默认 false = 现有行为（左=上一句/快退、右=下一句/快进）；true = 左右功能互换。
  // 这是「功能反转」维度，与 reverseReaderBottomBar 的「位置镜像」维度严格正交。
  bool get invertAudiobookSkipDirection =>
      _get<bool>('invert_audiobook_skip_direction', false);
  Future<void> toggleInvertAudiobookSkipDirection() => _set<bool>(
    'invert_audiobook_skip_direction',
    !invertAudiobookSkipDirection,
  );

  // ── Custom fonts (catalog + per-target refs) ─────────────────────
  //
  // TODO-225 / TODO-221A: fonts now persist as a shared `font_catalog` plus
  // `font_targets` membership/order/enabled rows. The public list-shaped API is
  // intentionally kept stable for the current UI/rendering call sites.

  /// Persistence key for the legacy/body font list. Kept verbatim so existing
  /// user data migrates automatically.
  static const String fontKeyBody = 'custom_fonts';

  /// Persistence key for the app-wide UI (ThemeData) font list. New in TODO-049.
  static const String fontKeyAppUi = 'app_ui_fonts';

  /// Persistence key for the dictionary popup font list. New in TODO-049.
  static const String fontKeyDictionary = 'dict_fonts';

  /// Persistence key for the video subtitle font list. New in TODO-864.
  /// Sibling of the other `*_fonts` keys; backs [FontTarget.videoSubtitle].
  static const String fontKeyVideoSubtitle = 'video_sub_fonts';

  /// Persistence key for the Windows galgame Hook text / lookup overlay font.
  static const String fontKeyGameLookup = 'game_lookup_fonts';

  /// Persistence key for the Windows audiobook floating-subtitle overlay font.
  /// Backs [FontTarget.floatingLyric].
  static const String fontKeyFloatingLyric = 'floating_lyric_fonts';

  /// Persistence key for the SRS "Fushi Card" card-face font chain.
  /// Backs [FontTarget.srsCard].
  static const String fontKeySrsCard = 'srs_card_fonts';

  /// Persistence key for the shared font catalog.
  static const String fontCatalogKey = 'font_catalog';

  /// Persistence key for target membership/order/enabled state.
  static const String fontTargetsKey = 'font_targets';

  static const List<String> _fontTargetKeys = <String>[
    fontKeyBody,
    fontKeyAppUi,
    fontKeyDictionary,
    fontKeyVideoSubtitle,
    fontKeyGameLookup,
    fontKeyFloatingLyric,
    fontKeySrsCard,
  ];

  /// 全部字体持久化短键（目录 + 各用途成员表 + 旧列表键）：「组合」设置树把它们整组归到
  /// 「外观 › 字体」叶子（`fushi_settings_tree.dart`），与其余阅读样式分开继承。
  static const List<String> fontPersistenceKeys = <String>[
    fontCatalogKey,
    fontTargetsKey,
    ..._fontTargetKeys,
  ];

  /// 值里带字体文件路径的短键（目录 + 各用途旧列表；`font_targets` 只有 id）：都是路径类
  /// 偏好（`PrefKey.pathShape`），库里存逻辑路径。
  static const List<String> fontPathPersistenceKeys = <String>[
    fontCatalogKey,
    ..._fontTargetKeys,
  ];

  bool get _hasAnyFontPrefs =>
      _cache.containsKey(fontCatalogKey) ||
      _cache.containsKey(fontTargetsKey) ||
      _fontTargetKeys.any(_cache.containsKey);

  /// Parses a legacy list stored under [key]. Malformed/missing data degrades
  /// to an empty list (logged), never throws.
  List<Map<String, dynamic>> _legacyFontListForKey(String key) {
    final dynamic value = _cache[key];
    if (value is! String) return <Map<String, dynamic>>[];
    try {
      return <Map<String, dynamic>>[
        for (final dynamic row in jsonDecode(value) as List<dynamic>)
          if (row is Map<dynamic, dynamic>) row.cast<String, dynamic>(),
      ];
    } catch (e, stack) {
      ErrorLogService.instance.log('ReaderSettings.fontList:$key', e, stack);
      return <Map<String, dynamic>>[];
    }
  }

  Map<String, List<Map<String, dynamic>>> _legacyFontListsByTarget() {
    return <String, List<Map<String, dynamic>>>{
      if (_cache.containsKey(fontKeyBody))
        fontKeyBody: _legacyFontListForKey(fontKeyBody),
      if (_cache.containsKey(fontKeyAppUi))
        fontKeyAppUi: _legacyFontListForKey(fontKeyAppUi),
      if (_cache.containsKey(fontKeyDictionary))
        fontKeyDictionary: _legacyFontListForKey(fontKeyDictionary),
      if (_cache.containsKey(fontKeyVideoSubtitle))
        fontKeyVideoSubtitle: _legacyFontListForKey(fontKeyVideoSubtitle),
      if (_cache.containsKey(fontKeyGameLookup))
        fontKeyGameLookup: _legacyFontListForKey(fontKeyGameLookup),
      if (_cache.containsKey(fontKeyFloatingLyric))
        fontKeyFloatingLyric: _legacyFontListForKey(fontKeyFloatingLyric),
      if (_cache.containsKey(fontKeySrsCard))
        fontKeySrsCard: _legacyFontListForKey(fontKeySrsCard),
    };
  }

  FontCatalogState? _readFontCatalogState() {
    final dynamic catalog = _cache[fontCatalogKey];
    final dynamic targets = _cache[fontTargetsKey];
    if (catalog is! String || targets is! String) return null;
    final FontCatalogState? state = FontCatalogState.tryParse(
      catalogJson: catalog,
      targetsJson: targets,
      targetKeys: _fontTargetKeys,
    );
    if (state == null) {
      ErrorLogService.instance.log(
        'ReaderSettings.fontCatalog',
        const FormatException('Invalid font_catalog/font_targets JSON'),
        StackTrace.current,
      );
    }
    return state;
  }

  /// 当前生效的字体目录：每次从偏好现读现算，本实例不留副本——切 Profile / 作品会话进出
  /// 之后读到的自然是新配置的（BUG 类：留一份「已算出来还没落盘」的目录，会在切换后把旧
  /// 配置的字体写进新配置）。
  FontCatalogState _fontCatalogState() => _withBodySeed(
    _readFontCatalogState() ??
        FontCatalogState.fromLegacy(_legacyFontListsByTarget()),
  );

  /// Historical body-seed compat (TODO-049): ONLY appUi/dictionary with no
  /// stored row inherit the body list so the split didn't change visuals for
  /// users who'd only set the legacy `custom_fonts` list. New targets (video
  /// subtitle and game lookup) must stay empty when unset, preserving their
  /// pre-target platform defaults. 纯计算：读时只算不存；下一次真正保存字体
  /// （[setFontsForTarget]）时补出来的两张表随目录一起落盘。
  static FontCatalogState _withBodySeed(FontCatalogState state) {
    if (!state.hasTarget(fontKeyBody)) return state;
    FontCatalogState seeded = state;
    for (final String key in const <String>[fontKeyAppUi, fontKeyDictionary]) {
      if (seeded.hasTarget(key)) continue;
      seeded = seeded.withTargetFonts(
        key,
        seeded.fontListForTarget(fontKeyBody),
      );
    }
    return seeded;
  }

  /// 一次性迁移：有旧的按用途字体键、还没有字体目录时，把目录算出来落盘。
  Future<void> _ensureFontCatalogState() async {
    if (_readFontCatalogState() != null || !_hasAnyFontPrefs) return;
    await _persistFontCatalogState(
      FontCatalogState.fromLegacy(_legacyFontListsByTarget()),
    );
  }

  /// 把字体目录写进偏好：目录、用途指派与各用途的旧表是**一个**逻辑设置，一次写下（同事务
  /// 落盘）。反馈 kEFPY4cuKZ：字体随作品级配置走，会话期间改字体写进作品配置的快照。
  Future<void> _persistFontCatalogState(FontCatalogState state) async {
    try {
      await _cache.writeMany(<String, String>{
        fontCatalogKey: jsonEncode(state.toCatalogJson()),
        fontTargetsKey: jsonEncode(state.toTargetsJson()),
        for (final String key in _fontTargetKeys)
          if (state.hasTarget(key))
            key: jsonEncode(state.fontListForTarget(key)),
      });
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'ReaderSettings.fontCatalog.write',
        e,
        stack,
      );
      debugPrint('[ReaderSettings] write error: $e');
    }
  }

  /// 字体库（字体库页、控制通道、浏览器扩展字体端点、字体同步）读写的目录状态：存下的 v2
  /// 目录 + 用途指派；解析不出来就从各用途的旧列表合成。
  ///
  /// 字体目录只有这一个读口：值经连接的 [PrefsCore] 读出，路径类键（`font_catalog` 与各
  /// 用途旧列表）在那里换回本机路径、作品级配置会话接管时读会话的值。直接按键读
  /// `preferences` 行拿到的是库内形态（`fushi-root://…` 逻辑路径），文件全都「打不开」。
  ///
  /// [scope] 为 [FontLibraryScope.global] 时读全局（激活配置）那一份，不叠本机作品会话：
  /// 给替浏览器扩展 / 别的设备干活的链路用（本机此刻打开着哪部作品与对端无关）。
  FontCatalogState fontLibraryState({
    FontLibraryScope scope = FontLibraryScope.effective,
  }) => _inScope(
    scope,
    () =>
        _readFontCatalogState() ??
        FontCatalogState.fromLegacy(<String, List<Map<String, dynamic>>>{
          for (final FontTarget target in FontTarget.values)
            fontKeyForTarget(target): fontsForTarget(target),
        }),
  );

  /// 把字体库的目录状态写进偏好：目录、用途指派与 [legacy] 各用途旧列表一次写下（同事务
  /// 落盘、一批信号）。经 [PrefsCore] 写：作品级配置会话接管时写进会话绑定的配置
  /// （[FontLibraryScope.global] 时一律写全局）。失败照样抛给调用方。
  Future<void> saveFontLibraryState(
    FontCatalogState state,
    Map<String, List<Map<String, dynamic>>> legacy, {
    FontLibraryScope scope = FontLibraryScope.effective,
  }) {
    final Map<String, String> rows = <String, String>{
      fontCatalogKey: jsonEncode(state.toCatalogJson()),
      fontTargetsKey: jsonEncode(state.toTargetsJson()),
      for (final MapEntry<String, List<Map<String, dynamic>>> entry
          in legacy.entries)
        entry.key: jsonEncode(entry.value),
    };
    // 叠加层改不改道在 setRawMany 被调用时同步决定，所以 withoutOverlay 包住调用即可。
    return _inScope(scope, () => _cache.writeMany(rows));
  }

  T _inScope<T>(FontLibraryScope scope, T Function() body) =>
      scope == FontLibraryScope.global ? _cache.withoutOverlay(body) : body();

  /// TODO-1393 startup self-heal: recovers custom-font entries whose stored
  /// absolute path no longer resolves by relocating them onto a same-basename
  /// file under [currentFontsDir] (the current `<documents>/custom_fonts`). Heals
  /// BOTH the canonical `font_catalog` pref and the 4 legacy shadow lists, keeping
  /// them consistent, and persists every changed value so the repair is a one-time
  /// write (idempotent: a no-op when all paths already resolve). Returns the total
  /// number of relocated entries (for diagnostics).
  ///
  /// Covers font paths orphaned by a data-root move, a pre-fix backup restore (the
  /// shadow-only window that never rebased `font_catalog`), an iOS reinstall's new
  /// container UUID, or a profile-import stripped path — cases the forward rebase at
  /// move/import time did not (or could not) fix. [fileExists] is injectable for
  /// tests; production checks the real filesystem.
  Future<int> healMissingFontFilePaths(
    String currentFontsDir, {
    bool Function(String path)? fileExists,
  }) async {
    final bool Function(String) exists =
        fileExists ?? ((String path) => File(path).existsSync());
    int healed = 0;

    final dynamic catalog = _cache[fontCatalogKey];
    if (catalog is String) {
      final ({String json, int relocated}) r = relocateMissingFontCatalogPaths(
        catalog,
        currentFontsDir,
        exists,
      );
      if (r.relocated > 0) {
        await _writeRaw(fontCatalogKey, r.json);
        healed += r.relocated;
      }
    }

    for (final String key in _fontTargetKeys) {
      final dynamic raw = _cache[key];
      if (raw is! String) continue;
      final ({String json, int relocated}) r = relocateMissingFontListPaths(
        raw,
        currentFontsDir,
        exists,
      );
      if (r.relocated > 0) {
        await _writeRaw(key, r.json);
        healed += r.relocated;
      }
    }

    return healed;
  }

  List<Map<String, dynamic>> _fontListForTargetKey(String key) =>
      _fontCatalogState().fontListForTarget(key);

  /// Body (novel text) font list -- legacy `custom_fonts` key, unchanged.
  List<Map<String, dynamic>> get customFonts =>
      _fontListForTargetKey(fontKeyBody);

  /// App-wide UI (ThemeData) font list.
  List<Map<String, dynamic>> get appUiFonts =>
      _fontListForTargetKey(fontKeyAppUi);

  /// Dictionary popup font list.
  List<Map<String, dynamic>> get dictionaryFonts =>
      _fontListForTargetKey(fontKeyDictionary);

  /// Video subtitle font list (TODO-864). Empty when unset -> overlay falls
  /// back to the platform default + CJK fallback chain.
  List<Map<String, dynamic>> get videoSubtitleFonts =>
      _fontListForTargetKey(fontKeyVideoSubtitle);

  /// Windows galgame Hook text / click-to-lookup overlay font list. Empty when
  /// unset so the native renderer keeps its historical Yu Gothic UI default.
  List<Map<String, dynamic>> get gameLookupFonts =>
      _fontListForTargetKey(fontKeyGameLookup);

  /// Windows audiobook floating-subtitle overlay font list. Empty when unset so
  /// the native renderer keeps its default family.
  List<Map<String, dynamic>> get floatingLyricFonts =>
      _fontListForTargetKey(fontKeyFloatingLyric);

  /// SRS "Fushi Card" card-face font chain (WebView, glyph-fallback order).
  List<Map<String, dynamic>> get srsCardFonts =>
      _fontListForTargetKey(fontKeySrsCard);

  /// Resolves the persisted font list for a [FontTarget].
  List<Map<String, dynamic>> fontsForTarget(FontTarget target) =>
      switch (target) {
        FontTarget.body => customFonts,
        FontTarget.appUi => appUiFonts,
        FontTarget.dictionary => dictionaryFonts,
        FontTarget.videoSubtitle => videoSubtitleFonts,
        FontTarget.gameLookup => gameLookupFonts,
        FontTarget.floatingLyric => floatingLyricFonts,
        FontTarget.srsCard => srsCardFonts,
      };

  /// CSS font-family string and @font-face declarations for the BODY fonts.
  ///
  /// 正文与歌词视图按本书的内容语言 [contentLanguage] 建链：语言范围不含它的字体
  /// （[FontLanguageScope]）不进链；null = 语言未知，只有不限语言的字体进链。
  ReaderFontCss buildCustomFontCss({required String? contentLanguage}) =>
      customFontCssForEntries(
        customFonts,
        language: FontChainLanguage.content(contentLanguage),
      );

  /// 四态 `off` / `toggle` / `hidden` / `dimmed`（见 [furiganaMode]）。历史值
  /// 映射：`show`→`off`、`partial`→`toggle`、`toggle`→`toggle`、`hide`→`hidden`；
  /// 其余一律 `off`。
  static String normalizeFuriganaMode(String mode) =>
      switch (mode.toLowerCase().trim()) {
        'off' || 'show' => 'off',
        'toggle' || 'partial' => 'toggle',
        'hidden' || 'hide' => 'hidden',
        'dimmed' => 'dimmed',
        _ => 'off',
      };

  static String furiganaModeToStyle(String mode) =>
      switch (normalizeFuriganaMode(mode)) {
        'hidden' => 'Hide',
        'toggle' => 'Toggle',
        'dimmed' => 'Dimmed',
        _ => 'Show',
      };

  static ReaderFontCss customFontCssForEntries(
    Iterable<Map<String, dynamic>> fonts, {
    Iterable<String> allowedDirectories = const <String>[],
    String Function(String path) fontUrlBuilder = ReaderCustomFontCss.fontUrl,
    FontChainLanguage language = FontChainLanguage.anyContent,
  }) {
    return ReaderCustomFontCss.build(
      fonts,
      allowedDirectories: allowedDirectories,
      fontUrlBuilder: fontUrlBuilder,
      language: language,
    );
  }

  /// Resolves the persistence key backing a [FontTarget].
  static String fontKeyForTarget(FontTarget target) => switch (target) {
    FontTarget.body => fontKeyBody,
    FontTarget.appUi => fontKeyAppUi,
    FontTarget.dictionary => fontKeyDictionary,
    FontTarget.videoSubtitle => fontKeyVideoSubtitle,
    FontTarget.gameLookup => fontKeyGameLookup,
    FontTarget.floatingLyric => fontKeyFloatingLyric,
    FontTarget.srsCard => fontKeySrsCard,
  };

  /// Persists the whole list for [target]. The body convenience overload
  /// [setCustomFonts] preserves the pre-split call sites unchanged.
  Future<void> setFontsForTarget(
    FontTarget target,
    List<Map<String, dynamic>> fonts,
  ) async {
    await _persistFontCatalogState(
      _fontCatalogState().withTargetFonts(fontKeyForTarget(target), fonts),
    );
  }

  Future<void> setCustomFonts(List<Map<String, dynamic>> fonts) =>
      setFontsForTarget(FontTarget.body, fonts);

  /// 目录里 [name] / [path] 这款字体手动设定的可变轴值（轴标签 → 值）；没设过或
  /// 目录里没有这款字体时为空。
  Map<String, double> fontAxesFor({required String name, String? path}) {
    final String identity = FontCatalogEntry.identityOf(name, path);
    for (final FontCatalogEntry font in _fontCatalogState().fonts) {
      if (font.identity == identity) return font.axes;
    }
    return const <String, double>{};
  }

  /// 整份替换 [name] / [path] 这款字体的手动可变轴值（按字体保存，各用途共享）。
  /// 从表里拿掉一根轴 = 交还给字体默认值（`opsz` 则回到按字号自动）。
  Future<void> setFontAxes({
    required String name,
    String? path,
    required Map<String, double> axes,
  }) async {
    await _persistFontCatalogState(
      _fontCatalogState().withFontAxes(
        FontCatalogEntry.identityOf(name, path),
        parseFontAxisValues(axes),
      ),
    );
  }

  Future<void> addFontForTarget(
    FontTarget target, {
    required String name,
    String? path,
  }) async {
    final List<Map<String, dynamic>> list = List<Map<String, dynamic>>.from(
      fontsForTarget(target),
    );
    list.add(<String, dynamic>{'name': name, 'path': path, 'enabled': true});
    await setFontsForTarget(target, list);
  }

  Future<void> removeFontForTarget(FontTarget target, int index) async {
    final List<Map<String, dynamic>> list = List<Map<String, dynamic>>.from(
      fontsForTarget(target),
    );
    if (index < 0 || index >= list.length) return;
    list.removeAt(index);
    await setFontsForTarget(target, list);
  }

  Future<void> toggleFontForTarget(FontTarget target, int index) async {
    final List<Map<String, dynamic>> list = List<Map<String, dynamic>>.from(
      fontsForTarget(target),
    );
    if (index < 0 || index >= list.length) return;
    list[index]['enabled'] = !(switch (list[index]['enabled']) {
      final bool v => v,
      _ => true,
    });
    await setFontsForTarget(target, list);
  }

  Future<void> reorderFontsForTarget(
    FontTarget target,
    int oldIndex,
    int newIndex,
  ) async {
    final List<Map<String, dynamic>> list = List<Map<String, dynamic>>.from(
      fontsForTarget(target),
    );
    if (newIndex > oldIndex) newIndex--;
    if (oldIndex < 0 ||
        oldIndex >= list.length ||
        newIndex < 0 ||
        newIndex > list.length) {
      return;
    }
    final Map<String, dynamic> item = list.removeAt(oldIndex);
    list.insert(newIndex, item);
    await setFontsForTarget(target, list);
  }

  // Body-target convenience overloads kept for existing reader call sites.
  Future<void> addCustomFont({required String name, String? path}) =>
      addFontForTarget(FontTarget.body, name: name, path: path);

  Future<void> removeCustomFont(int index) =>
      removeFontForTarget(FontTarget.body, index);

  Future<void> toggleCustomFont(int index) =>
      toggleFontForTarget(FontTarget.body, index);

  Future<void> reorderCustomFonts(int oldIndex, int newIndex) =>
      reorderFontsForTarget(FontTarget.body, oldIndex, newIndex);
}

/// 一条字体链落成的 CSS 三件套：`font-family` 值、`@font-face` 声明、以及链上字体
/// 手动设定的可变轴（`font-variation-settings` 值，没有手动轴时为空串）。
typedef ReaderFontCss = ({
  String fontFamily,
  String fontFaces,
  String fontVariationSettings,
});

/// 字体链解析后的一项（[ReaderCustomFontCss.resolveChain]）。
typedef FontChainFace = ({
  /// 渲染用家族名（裸名，未加引号），由 [fontEntryFamilyName] 派生。
  String family,

  /// 该家族在链里第一次出现（家族名只进 `font-family` 链一次）。
  bool firstOfFamily,

  /// 导入文件的判定（规范路径、容器格式、内容版本）；系统字体为 null。
  FontFileHealth? file,

  /// 文件字面声明的字重（读不出为 null）；系统字体为 null。
  FontFaceWeight? weight,

  /// 这款字体的内容语言范围（[FontLanguageScope]，空 = 所有语言）。
  FontLanguageScope languages,

  /// 原始条目（`{name, path, enabled, axes?}`）。
  Map<String, dynamic> entry,
});

class ReaderCustomFontCss {
  /// 值住在引擎（`EpubBook.resolveInternalLink` 也按它识别内链），这里只是别名。
  static const String kReaderResourceHost = engine_host.kReaderResourceHost;
  static const String kReaderResourceScheme = 'fushi-reader';

  /// 把一个用途的字体列表解析成进 CSS / 引擎的有序字体链——阅读器正文、歌词、复习卡面
  /// （[build]）与查词弹窗（`DictionaryFontCss.build`）共用这**一份**过滤与命名。
  ///
  /// - 停用 / 无名条目跳过；
  /// - 导入文件必须在 [allowedDirectories] 内（给了的话）且 [FontFileHealth] 判定能用
  ///   （BUG-6284：坏文件不进 `@font-face`，链才保持正确——否则 Chromium 拒掉它后
  ///   静默掉到下一位）；[acceptFile] 是调用方的额外门槛（词典内联模式的大小上限等）；
  /// - 家族名由 [fontEntryFamilyName] 按文件身份派生（BUG-6285），同名但不相干的两个
  ///   文件不会被合成一个家族；
  /// - 只有「显示名相同 + 字体 `name` 表家族相同 + 字重不重叠」的文件才并进同一个家族
  ///   （Klee One Regular + SemiBold 导入后同名），每个文件各一条声明真实字重的
  ///   `@font-face`，浏览器按请求字重挑。
  /// - [language]：按内容语言建链时，语言范围（[FontLanguageScope]）不含这种内容语言的
  ///   字体不进链（同时读中日文的用户把中文字体限定给中文，日文书不被它接管）。
  ///   [FontChainLanguage.anyContent] 不看范围。查词弹窗要一次产出多条分语言规则，用
  ///   [FontChainLanguage.anyContent] 解析整链、再按 [FontChainFace.languages] 分（见
  ///   `dictionaryLanguageFontCss`），判据仍是 [FontLanguageScope.admits] 这一份。
  static List<FontChainFace> resolveChain(
    Iterable<Map<String, dynamic>> fonts, {
    Iterable<String> allowedDirectories = const <String>[],
    bool Function(FontFileHealth file)? acceptFile,
    FontChainLanguage language = FontChainLanguage.anyContent,
  }) {
    final List<String> allowedRoots = allowedDirectories
        .where((String path) => path.isNotEmpty)
        .map(p.canonicalize)
        .toSet()
        .toList();
    final List<FontChainFace> chain = <FontChainFace>[];
    final Set<String> families = <String>{};
    final Set<String> seenPaths = <String>{};
    final List<_FontWeightGroup> groups = <_FontWeightGroup>[];
    for (final Map<String, dynamic> e in fonts) {
      if (!_isEnabled(e)) continue;
      final FontLanguageScope languages = FontLanguageScope.ofEntry(e);
      if (!language.admits(languages)) continue;
      final String? rawName = switch (e['name']) {
        final String v => v,
        _ => null,
      };
      if (rawName == null) continue;
      final String? fontPath = switch (e['path']) {
        final String v => v,
        _ => null,
      };
      if (fontPath == null) {
        final String? family = fontEntryFamilyName(name: rawName, file: null);
        if (family == null) continue;
        chain.add((
          family: family,
          firstOfFamily: families.add(family),
          file: null,
          weight: null,
          languages: languages,
          entry: e,
        ));
        continue;
      }
      final String display = normalizeFontDisplayName(rawName);
      if (display.isEmpty) continue;
      final String? safePath = safeFontPath(
        fontPath,
        allowedRoots: allowedRoots,
      );
      if (safePath == null) continue;
      final FontFileHealth file = FontFileHealth.of(safePath);
      if (!file.isOk || !seenPaths.add(file.path)) continue;
      if (acceptFile != null && !acceptFile(file)) continue;
      final FontFaceWeight? weight = _cachedFaceWeight(file.path);
      _FontWeightGroup? group;
      for (final _FontWeightGroup candidate in groups) {
        if (candidate.accepts(display, file.faceFamily, weight)) {
          group = candidate;
          break;
        }
      }
      final String family;
      if (group != null) {
        group.weights.add(weight!);
        family = group.family;
      } else {
        family = fontEntryFamilyName(name: display, file: file)!;
        groups.add(
          _FontWeightGroup(
            display: display,
            faceFamily: file.faceFamily,
            family: family,
            weights: <FontFaceWeight>[?weight],
            groupable: weight != null && file.faceFamily != null,
          ),
        );
      }
      chain.add((
        family: family,
        firstOfFamily: families.add(family),
        file: file,
        weight: weight,
        languages: languages,
        entry: e,
      ));
    }
    return chain;
  }

  static bool _isEnabled(Map<String, dynamic> e) => switch (e['enabled']) {
    final bool v => v,
    _ => true,
  };

  /// 字体 URL 带上内容版本（`v=<mtimeUs>-<size>`）：文件一变 URL 就变，拦截器的长缓存
  /// （`kCustomFontResponseHeaders`）才不会继续用旧字节。所有用途的字体 URL 都由
  /// [build] / `DictionaryFontCss.build` 经这里加版本，各 URL 构造器只管路径。
  static String versionedFontUrl(String url, FontFileHealth file) =>
      '$url${url.contains('?') ? '&' : '?'}v=${file.version}';

  /// [language] 见 [resolveChain]。
  static ReaderFontCss build(
    Iterable<Map<String, dynamic>> fonts, {
    Iterable<String> allowedDirectories = const <String>[],
    String Function(String path) fontUrlBuilder = fontUrl,
    FontChainLanguage language = FontChainLanguage.anyContent,
  }) {
    final List<String> families = <String>[];
    final List<String> faces = <String>[];
    // 进了字体链的条目各自保存的可变轴值，按链顺序（靠前的优先，见
    // [fontVariationSettingsValue]）。被过滤掉的条目不贡献。
    final List<Map<String, double>> chainAxes = <Map<String, double>>[];
    for (final FontChainFace face in resolveChain(
      fonts,
      allowedDirectories: allowedDirectories,
      language: language,
    )) {
      final String family = cssFontFamilyName(face.family);
      if (face.firstOfFamily) families.add(family);
      chainAxes.add(parseFontAxisValues(face.entry[kFontAxesKey]));
      final FontFileHealth? file = face.file;
      if (file == null) continue;
      final String uri = versionedFontUrl(fontUrlBuilder(file.path), file);
      faces.add(
        '@font-face { font-family: $family; '
        'src: url("$uri"); ${_weightDescriptorOf(face.weight)}'
        'font-display: swap; }',
      );
    }
    return (
      fontFamily: families.join(', '),
      fontFaces: faces.join('\n'),
      fontVariationSettings: fontVariationSettingsValue(chainAxes),
    );
  }

  static String _weightDescriptorOf(FontFaceWeight? weight) {
    final String? value = _weightValueOf(weight);
    return value == null ? '' : 'font-weight: $value; ';
  }

  static String? _weightValueOf(FontFaceWeight? weight) {
    if (weight == null) return null;
    return weight.min == weight.max
        ? '${weight.min}'
        : '${weight.min} ${weight.max}';
  }

  /// 关闭字重合成的声明：**只**给查词弹窗用（它的粗体是纯装饰性的词头 / 标签强调，
  /// 没有用户可调的字重设置）。导入字体只有常规字重时，WebView 会把粗体请求
  /// 合成加粗，而合成加粗对轮廓自相交的字形（Klee One 的「費」）会描成中空——
  /// 关掉后没有粗体文件就按常规字重显示，有粗体文件则按 [fontWeightDescriptor]
  /// 声明的真实字重选中它，本来就不需要合成。
  ///
  /// 阅读器正文 / 歌词**不**套用：正文有用户可调的字重设置，导入字体只有常规字面时
  /// 那个设置正是靠合成加粗生效的，关掉就是把用户的设置静默作废。
  ///
  /// 先写简写 `font-synthesis: style`（iOS 15 WKWebView 只认简写），再写长写。
  static const String noWeightSynthesisDeclarations =
      'font-synthesis: style; font-synthesis-weight: none;';

  /// 导入字体文件的 `@font-face` 字重描述符（带尾随空格），读不出字重时为空串
  /// （= CSS 默认 `normal`，与改动前逐字节相同）。
  ///
  /// 静态字体声明 `OS/2.usWeightClass`（如 SemiBold 文件声明 600，浏览器才会在粗体
  /// 请求时选中它）；可变字体声明 `wght` 轴范围（否则描述符默认只覆盖 400，粗体
  /// 请求会被夹回 400 再叠一层合成加粗）。
  static String fontWeightDescriptor(String safePath) {
    final String? value = fontWeightValue(safePath);
    return value == null ? '' : 'font-weight: $value; ';
  }

  /// [fontWeightDescriptor] 的值部分（`400` / `100 900`），读不出为 null。浏览器扩展
  /// 用 `new FontFace(family, buffer, {weight})` 注册时要的就是这个串。
  static String? fontWeightValue(String safePath) =>
      _weightValueOf(_cachedFaceWeight(safePath));

  /// [FontChainFace.weight] 的 CSS 值形态（`400` / `100 900`），读不出为 null。
  static String? weightValueOf(FontChainFace face) =>
      _weightValueOf(face.weight);

  /// (mtime, size) 内容键的进程内缓存：阅读器每次重建样式都会走 [build]，
  /// 同一文件只读一次表头。文件原地覆盖时 mtime/size 变，自动失效。
  static final Map<String, ({int mtimeUs, int size, FontFaceWeight? weight})>
  _faceWeightCache =
      <String, ({int mtimeUs, int size, FontFaceWeight? weight})>{};

  static FontFaceWeight? _cachedFaceWeight(String path) {
    final FileStat stat;
    try {
      stat = FileStat.statSync(path);
    } catch (_) {
      return null;
    }
    if (stat.type == FileSystemEntityType.notFound) return null;
    final int mtimeUs = stat.modified.microsecondsSinceEpoch;
    final ({int mtimeUs, int size, FontFaceWeight? weight})? cached =
        _faceWeightCache[path];
    if (cached != null &&
        cached.mtimeUs == mtimeUs &&
        cached.size == stat.size) {
      return cached.weight;
    }
    final FontFaceWeight? weight = readFontFaceWeightSync(path);
    _faceWeightCache[path] = (
      mtimeUs: mtimeUs,
      size: stat.size,
      weight: weight,
    );
    return weight;
  }

  static String normalizedFontFamilyName(String name) =>
      normalizeFontDisplayName(name);

  static String cssFontFamilyName(String name) {
    final String normalized = normalizedFontFamilyName(name);
    final String escaped = normalized
        .replaceAll('\\', r'\\')
        .replaceAll('"', r'\"');
    return '"$escaped"';
  }

  static String? safeFontPath(
    String fontPath, {
    Iterable<String> allowedRoots = const <String>[],
  }) {
    final String canonicalPath = p.canonicalize(fontPath);
    final List<PathContainment> roots = allowedRoots
        .where((String root) => root.isNotEmpty)
        .map(PathContainment.local)
        .toList();
    if (roots.isNotEmpty &&
        !roots.any((PathContainment root) => root.containsOrIs(fontPath))) {
      return null;
    }
    return canonicalPath;
  }

  // WKWebView 与 Linux 的 WPE WebKit 只能注册自定义 scheme、拦不到 https，
  // 与 `webViewUsesCustomSchemeTransport` 同一判据（这里用 defaultTargetPlatform
  // 以便测试覆写平台）。
  static String fontUrl(String path) =>
      resourceUrl('/fonts/${Uri.encodeComponent(path)}');

  /// 阅读器资源 URL：[urlPath] 以 `/` 开头，走与 [fontUrl] 相同的 scheme / host，
  /// 由阅读器的请求拦截器下发。
  static String resourceUrl(String urlPath) =>
      '${switch (defaultTargetPlatform) {
        TargetPlatform.macOS || TargetPlatform.iOS || TargetPlatform.linux => kReaderResourceScheme,
        _ => 'https',
      }}'
      '://$kReaderResourceHost$urlPath';
}

/// [ReaderCustomFontCss.resolveChain] 里一个可以并入字重文件的家族。
final class _FontWeightGroup {
  _FontWeightGroup({
    required this.display,
    required this.faceFamily,
    required this.family,
    required this.weights,
    required this.groupable,
  });

  final String display;
  final String? faceFamily;
  final String family;
  final List<FontFaceWeight> weights;

  /// 首个文件读得出 `name` 表家族与字重时才可能并入别的文件。
  final bool groupable;

  /// 另一个文件是不是这个家族的另一档字重：显示名相同、`name` 表家族相同（不分大小写）、
  /// 字重读得出且与已有各档不重叠。任一读不出就不并——宁可多一个家族，不让两个不相干
  /// 的文件同名混字形。
  bool accepts(
    String otherDisplay,
    String? otherFaceFamily,
    FontFaceWeight? w,
  ) {
    if (!groupable || w == null || otherFaceFamily == null) return false;
    if (otherDisplay != display) return false;
    if (otherFaceFamily.toLowerCase() != faceFamily!.toLowerCase()) {
      return false;
    }
    for (final FontFaceWeight existing in weights) {
      if (existing.min <= w.max && w.min <= existing.max) return false;
    }
    return true;
  }
}

/// [ReaderSettings] 读写偏好的视图：本源命名空间（`src:reader_fushi:`）在连接的
/// [PrefsCore] 上的窗口。读到的是解码后的生效值，键是命名空间内的短键。
///
/// 唯一不跟 live 偏好走的状态是 [_detached]：调用方显式换上的一份别的配置的快照
/// （[ReaderSettings.applyPrefsSnapshot]）。除此之外本视图不持有任何偏好值——「算出来还没
/// 落盘」的值也不留（守卫 `prefs_single_cache_guard_test` 钉住）。
final class _ReaderPrefsView {
  _ReaderPrefsView(this._core);

  static final String _prefix = dbSourcePrefKey(kReaderSourcePersistedKey, '');

  final PrefsCore _core;

  Map<String, String>? _detached;

  /// 断言连接的偏好已装载（没装载就抛 `PrefsNotLoadedError`）：装载由 AppModel 的初始化
  /// 路径负责，阅读器设置不问「装载了没有」、不自己另装载一遍。
  void requireLoaded() => _core.requireLoaded();

  void detach(Map<String, String> snapshot) {
    _detached = <String, String>{
      ...?_detached,
      for (final MapEntry<String, String> e in snapshot.entries)
        if (e.key.startsWith(_prefix)) e.key: e.value,
    };
  }

  Future<void> reattachAndReload() {
    _detached = null;
    return _core.load();
  }

  dynamic operator [](String shortKey) {
    final String dbKey = '$_prefix$shortKey';
    final Map<String, String>? detached = _detached;
    if (detached == null) return _core.getUntyped(dbKey);
    final String? raw = detached[dbKey];
    // 快照里是库内形态（路径类键是逻辑路径），读出换算与 live 读同一个（[PrefsCore.rawOf]）。
    return raw == null
        ? null
        : PrefCodec.decodeUntyped(_core.liveValueOf(dbKey, raw));
  }

  bool containsKey(String shortKey) {
    final String dbKey = '$_prefix$shortKey';
    final Map<String, String>? detached = _detached;
    return detached == null
        ? _core.containsKey(dbKey)
        : detached.containsKey(dbKey);
  }

  Future<void> write(String shortKey, String raw) =>
      writeMany(<String, String>{shortKey: raw});

  /// 一个逻辑设置的多个本源键一次写下（同事务落盘、一批信号）。
  Future<void> writeMany(Map<String, String> rawByShortKey) {
    final Map<String, String> rows = <String, String>{
      for (final MapEntry<String, String> e in rawByShortKey.entries)
        '$_prefix${e.key}': e.value,
    };
    _detached?.addAll(rows);
    return _core.setRawMany(rows);
  }

  /// 同步执行 [body]，期间读写都落全局值、不叠作品会话（[PrefsCore.withoutOverlay]）。
  T withoutOverlay<T>(T Function() body) => _core.withoutOverlay(body);

  Future<void> delete(String shortKey) {
    final String dbKey = '$_prefix$shortKey';
    _detached?.remove(dbKey);
    return _core.remove(dbKey);
  }
}
