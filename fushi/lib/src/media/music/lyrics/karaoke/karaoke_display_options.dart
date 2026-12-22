/// 歌词显示偏好的值类型（设置 › 音乐 › 歌词 与歌词页快捷面板读写的同一组偏好，经
/// `PreferencesRepository.musicLyricsDisplay` 读成 [KaraokeLyricsDisplay]，再由
/// `KaraokeLyricsAppearance.withDisplay` 落到渲染层）。纯 Dart：偏好仓库与渲染层都依赖它，
/// 它不依赖任何一方。
library;

/// 非当前行怎么显示（取代旧的「模糊非当前行」开关，旧布尔值的兼容读取见
/// `PreferencesRepository.musicLyricsInactiveLines`）。
enum KaraokeInactiveLines {
  /// 上一句 / 下一句保持清晰，只按距离变淡。
  clear('clear'),

  /// 离当前行越远越糊、越淡（出厂默认）。高对比度 / 减弱动态效果下自动变清晰。
  blur('blur'),

  /// 只显示当前行（拖动预览、手柄查词光标所在行照常显示）。
  hidden('hidden');

  const KaraokeInactiveLines(this.prefValue);

  /// 偏好里存的值（`music_lyrics_inactive_lines`）。
  final String prefValue;

  static const KaraokeInactiveLines defaultValue = KaraokeInactiveLines.blur;

  static KaraokeInactiveLines fromPref(String? value) =>
      KaraokeInactiveLines.values
          .where((KaraokeInactiveLines v) => v.prefValue == value)
          .firstOrNull ??
      defaultValue;
}

/// 歌词对齐。
enum KaraokeLyricsAlign {
  /// 靠左；对唱歌词按演唱者分左右（TTML agent 的 start / end）。出厂默认。
  start('start'),

  /// 每一行都居中（对唱的左右分边随之取消）。
  center('center');

  const KaraokeLyricsAlign(this.prefValue);

  /// 偏好里存的值（`music_lyrics_align`）。
  final String prefValue;

  static const KaraokeLyricsAlign defaultValue = KaraokeLyricsAlign.start;

  static KaraokeLyricsAlign fromPref(String? value) =>
      KaraokeLyricsAlign.values
          .where((KaraokeLyricsAlign v) => v.prefValue == value)
          .firstOrNull ??
      defaultValue;
}

/// 歌词字号倍数的范围与默认（乘在各布局自己的基准字号上）。
const double kMusicLyricsFontScaleMin = 0.7;
const double kMusicLyricsFontScaleMax = 1.6;
const double kMusicLyricsFontScaleDefault = 1.0;

/// 把存下来的字号倍数规整进可调范围（坏值 / 越界值不让歌词变得不可读）。
double normalizeMusicLyricsFontScale(double value) => value.isFinite
    ? value.clamp(kMusicLyricsFontScaleMin, kMusicLyricsFontScaleMax)
    : kMusicLyricsFontScaleDefault;

/// 用户的歌词显示偏好（一份快照）。歌词页、MV 页、卡拉 OK 页与设置页实时预览都从它
/// 派生外观，不各自读偏好。
class KaraokeLyricsDisplay {
  const KaraokeLyricsDisplay({
    this.fontScale = kMusicLyricsFontScaleDefault,
    this.align = KaraokeLyricsAlign.defaultValue,
    this.inactiveLines = KaraokeInactiveLines.defaultValue,
    this.syllableHighlight = true,
    this.lineLevelSweep = true,
    this.showTranslation = true,
    this.showRomanization = true,
    this.showRuby = true,
  });

  /// 主行字号倍数（[kMusicLyricsFontScaleMin]–[kMusicLyricsFontScaleMax]）。
  final double fontScale;
  final KaraokeLyricsAlign align;
  final KaraokeInactiveLines inactiveLines;

  /// 有逐字时间轴时按字擦色；false = 当前行到点整行一起亮。只有行时间的歌词不受影响。
  final bool syllableHighlight;
  final bool lineLevelSweep;
  final bool showTranslation;
  final bool showRomanization;
  final bool showRuby;

  @override
  bool operator ==(Object other) =>
      other is KaraokeLyricsDisplay &&
      other.fontScale == fontScale &&
      other.align == align &&
      other.inactiveLines == inactiveLines &&
      other.syllableHighlight == syllableHighlight &&
      other.lineLevelSweep == lineLevelSweep &&
      other.showTranslation == showTranslation &&
      other.showRomanization == showRomanization &&
      other.showRuby == showRuby;

  @override
  int get hashCode => Object.hash(
    fontScale,
    align,
    inactiveLines,
    syllableHighlight,
    lineLevelSweep,
    showTranslation,
    showRomanization,
    showRuby,
  );
}
