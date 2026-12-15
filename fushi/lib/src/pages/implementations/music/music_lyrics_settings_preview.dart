/// 设置 › 音乐 › 歌词的实时预览（[SettingsDestination.preview]，设计稿 lyrics_settings.html
/// A 节右栏）。
///
/// 内容来源：音乐会话已经在放一首有同步歌词的歌 → 用那首的当前歌词与播放时钟（「正在
/// 播放」）；否则用内置示例歌词循环播（「示例歌词」）。不为预览去建音乐会话。
///
/// 外观与歌词页同源：背景是同一个 [MusicLyricsBackdrop]（样式 / 动效 / 饱和度读同一组偏好），
/// 歌词是同一个 [KaraokeLyricsView]，外观 = 各设计系统的基准外观
/// `.withDisplay(prefs.musicLyricsDisplay)`——歌词页怎么画，这里就怎么画。「全屏动画」页签
/// 换成同一个 [MusicLyricVisualizerView] 的动画小窗（不接输入）。
library;

import 'package:fushi_music/fushi_music.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/music/lyrics/karaoke/karaoke_lyrics_view.dart';
import 'package:fushi/src/media/music/lyrics/music_lyrics_clock.dart';
import 'package:fushi/src/media/music/lyrics/music_lyrics_live.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer.dart';
import 'package:fushi/src/media/music/music_output_backend.dart'
    show MusicPlayItem;
import 'package:fushi/src/media/music/music_player_engine.dart';
import 'package:fushi/src/models/music_host.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/music/music_lyric_visualizer_view.dart';
import 'package:fushi/src/pages/implementations/music/music_lyrics_backdrop.dart';
import 'package:fushi/src/pages/implementations/music/music_lyrics_appearance.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_m3e_player.dart'
    show FushiPlaybackClock;
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// 预览画什么（由当前页签决定）。
enum MusicLyricsPreviewMode {
  /// 背景 + 歌词（「显示」「来源与行为」页签）。
  lyrics,

  /// 同上，选了 MV 背景时注明「有 MV 的曲目这里会放 MV」（「背景」页签）。
  backdrop,

  /// 全屏歌词动画小窗（「全屏动画」页签）。
  visualizer,
}

class MusicLyricsSettingsPreview extends StatefulWidget {
  const MusicLyricsSettingsPreview({
    required this.prefs,
    required this.music,
    required this.mode,
    super.key,
  });

  /// 歌词显示 / 背景 / 全屏动画偏好（与歌词页同一份）。
  final PreferencesRepository prefs;

  /// 音乐宿主：只用来看会话是否已在放歌，不为预览建会话。
  final MusicHost music;
  final MusicLyricsPreviewMode mode;

  @override
  State<MusicLyricsSettingsPreview> createState() =>
      _MusicLyricsSettingsPreviewState();
}

class _MusicLyricsSettingsPreviewState extends State<MusicLyricsSettingsPreview>
    with StateResourceScope<MusicLyricsSettingsPreview> {
  /// 音乐会话已建好时的歌词当前行 / 引擎；没建为 null（不为预览去建）。
  MusicLyricsLive? _live;
  MusicPlayerEngine? _engine;
  MusicLyricsClock? _liveClock;
  final _SampleClock _sampleClock = _SampleClock();

  /// 示例歌词只建一次：时间轴身份变了歌词视图会整页重排、滚动从头来。
  late final LyricTimeline _sample = musicLyricsSampleTimeline();

  PreferencesRepository get _prefs => widget.prefs;

  @override
  void initState() {
    super.initState();
    _live = widget.music.musicLyricsLiveIfStarted;
    if (_live != null) {
      final MusicPlayerEngine engine = widget.music.musicSession.engine;
      _engine = engine;
      _liveClock = MusicLyricsClock(engine);
      onTeardown(_liveClock!.dispose);
    }
  }

  /// 正在放、且这首已解析出同步歌词时的时间轴；否则 null（用示例歌词）。
  LyricTimeline? _liveTimeline() {
    final MusicPlayItem? item = _engine?.current;
    if (item == null) return null;
    final LyricTimeline? t = _live?.timelineFor(item.trackUid);
    if (t == null || !t.isSynced || t.lines.isEmpty) return null;
    return t;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable?>[_prefs, _live, _engine]),
      builder: (BuildContext context, Widget? _) => _build(context),
    );
  }

  Widget _build(BuildContext context) {
    final LyricTimeline? live = _liveTimeline();
    final LyricTimeline timeline = live ?? _sample;
    final FushiPlaybackClock clock = live != null ? _liveClock! : _sampleClock;
    final MusicPlayItem? item = live != null ? _engine?.current : null;
    final bool playing = live == null || (_engine?.isPlaying ?? false);
    final String tag = live != null
        ? t.music_lyrics_preview_now_playing
        : t.music_lyrics_preview_sample;
    final Widget content = switch (widget.mode) {
      MusicLyricsPreviewMode.visualizer => _visualizer(
        timeline: timeline,
        clock: clock,
        playing: playing,
        item: item,
      ),
      MusicLyricsPreviewMode.lyrics ||
      MusicLyricsPreviewMode.backdrop => _lyrics(
        context,
        timeline: timeline,
        clock: clock,
        playing: playing,
        item: item,
      ),
    };
    final bool mvNote =
        widget.mode == MusicLyricsPreviewMode.backdrop &&
        _prefs.musicLyricsMvBackdrop;
    return Stack(
      key: const ValueKey<String>('music_lyrics_settings_preview'),
      fit: StackFit.expand,
      children: <Widget>[
        content,
        Positioned(
          top: 12,
          right: 12,
          child: _PreviewTag(
            key: const ValueKey<String>('music_lyrics_preview_tag'),
            label: tag,
          ),
        ),
        if (mvNote)
          Positioned(
            left: 12,
            bottom: 12,
            child: _PreviewTag(
              key: const ValueKey<String>('music_lyrics_preview_mv_note'),
              label: t.music_lyrics_preview_mv_note,
            ),
          ),
      ],
    );
  }

  Widget _lyrics(
    BuildContext context, {
    required LyricTimeline timeline,
    required FushiPlaybackClock clock,
    required bool playing,
    required MusicPlayItem? item,
  }) {
    Widget view(KaraokeLyricsAppearance base) => IgnorePointer(
      child: KaraokeLyricsView(
        key: ValueKey<int>(identityHashCode(timeline)),
        timeline: timeline,
        clock: clock,
        playing: playing,
        offsetMs: timeline.offsetMs,
        appearance: base.withDisplay(_prefs.musicLyricsDisplay),
      ),
    );
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        MusicLyricsBackdrop(
          coverPath: item?.coverPath,
          embeddedFromPath: item?.embeddedCoverPath,
          style: MusicLyricsBackdropStyle.fromPref(
            _prefs.musicLyricsBackdropStyle,
          ),
          animate: _prefs.musicLyricsBackdropAnimate,
          saturation: _prefs.musicLyricsBackdropSaturation,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 40, 24, 0),
          child: FushiSkinSwitch(
            apple: (BuildContext context) =>
                view(musicAppleLyricsAppearance(appleColorsOf(context))),
            material: (BuildContext context) =>
                view(const KaraokeLyricsAppearance()),
          ),
        ),
      ],
    );
  }

  Widget _visualizer({
    required LyricTimeline timeline,
    required FushiPlaybackClock clock,
    required bool playing,
    required MusicPlayItem? item,
  }) {
    final PreferencesRepository prefs = _prefs;
    return musicLyricVisualizerPreviewView(
      key: const ValueKey<String>('music_lyrics_preview_visualizer'),
      prefs: prefs,
      mode: LyricVisualizerMode.fromPref(prefs.musicVisualizerMode),
      tunings: prefs.musicVisualizerTunings,
      timeline: timeline,
      clock: clock,
      playing: playing,
      item: item,
    );
  }
}

/// 全屏歌词动画的预览小窗（不接输入）。设置页「全屏动画」预览与样式 / 背景参数面板的
/// 实时预览共用这一处：全局偏好（字号 / 强度 / 背景 / 字幕）取 [prefs]，样式与参数取
/// 调用方给的 [mode] / [tunings]（参数面板传「还没确定的工作值」，不必先落库）。
Widget musicLyricVisualizerPreviewView({
  required PreferencesRepository prefs,
  required LyricVisualizerMode mode,
  required Map<String, Map<String, Object?>> tunings,
  required LyricTimeline timeline,
  required FushiPlaybackClock clock,
  required bool playing,
  required MusicPlayItem? item,
  Key? key,
}) {
  return MusicLyricVisualizerView(
    key: key,
    interactive: false,
    mode: mode,
    timeline: timeline,
    clock: clock,
    offsetMs: timeline.offsetMs,
    playing: playing,
    trackUid: item?.trackUid ?? 'music_lyrics_settings_preview',
    tunings: tunings,
    fontScale: prefs.musicVisualizerFontScale,
    intensity: LyricVisualizerIntensity.fromPref(
      prefs.musicVisualizerIntensity,
    ),
    backgroundId: prefs.musicVisualizerBackground,
    subtitle: LyricVisualizerSubtitleSettings(
      content: LyricVisualizerSubtitleContent.fromPref(
        prefs.musicVisualizerSubtitleContent,
      ),
      hideTranslation: prefs.musicVisualizerSubtitleHide,
      fontScale: prefs.musicVisualizerSubtitleFontScale,
      font: LyricVisualizerSubtitleFont.fromPref(
        prefs.musicVisualizerSubtitleFont,
      ),
    ),
    coverPath: item?.coverPath,
    title: item?.title ?? t.music_lyrics_preview_sample,
    artist: item?.artist,
    album: item?.album,
    onExit: () {},
    onPickStyle: () {},
  );
}

/// 样式 / 背景参数面板里的实时预览：内置示例歌词循环播，画面随 [tunings] 即时变。
/// 参数面板的滑杆、开关、颜色等每一项一动，这里同帧重画，不用点确定才看得到。
class MusicVisualizerTuningPreview extends StatefulWidget {
  const MusicVisualizerTuningPreview({
    required this.prefs,
    required this.mode,
    required this.tunings,
    super.key,
  });

  final PreferencesRepository prefs;
  final LyricVisualizerMode mode;

  /// 全部样式 / 背景的参数（含面板里正在改的那一份）。
  final Map<String, Map<String, Object?>> tunings;

  @override
  State<MusicVisualizerTuningPreview> createState() =>
      _MusicVisualizerTuningPreviewState();
}

class _MusicVisualizerTuningPreviewState
    extends State<MusicVisualizerTuningPreview> {
  late final LyricTimeline _sample = musicLyricsSampleTimeline();
  final _SampleClock _clock = _SampleClock();

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        musicLyricVisualizerPreviewView(
          prefs: widget.prefs,
          mode: widget.mode,
          tunings: widget.tunings,
          timeline: _sample,
          clock: _clock,
          playing: true,
          item: null,
        ),
        Positioned(
          top: 8,
          right: 8,
          child: _PreviewTag(label: t.music_lyrics_preview_sample),
        ),
      ],
    );
  }
}

/// 预览角标（「实时预览 · 正在播放」）：半透明深底白字，压在任何背景上都看得清。
class _PreviewTag extends StatelessWidget {
  const _PreviewTag({required this.label, super.key});

  final String label;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: const Color(0x66000000),
        borderRadius: FushiDesignTokens.of(context).radii.chipRadius,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
        child: Text(
          label,
          style: context.fushiType.labelSmall.copyWith(
            color: const Color(0xFFE6EEF5),
          ),
        ),
      ),
    );
  }
}

/// 示例歌词的循环时钟：按墙钟走、到尾从头再来；从第二句中段起播，一打开就看得到
/// 已唱 / 当前 / 未唱三种行。
class _SampleClock implements FushiPlaybackClock {
  _SampleClock() : _watch = Stopwatch()..start();

  final Stopwatch _watch;

  static const int _startMs = 5200;

  @override
  Duration get position => Duration(
    milliseconds: (_startMs + _watch.elapsedMilliseconds) % _kSampleTotalMs,
  );

  @override
  Duration get duration => const Duration(milliseconds: _kSampleTotalMs);
}

/// 示例歌词每句时长与总长（毫秒）。
const int _kSampleLineMs = 4000;
const int _kSampleTotalMs = _kSampleLineMs * 4;

/// 内置示例歌词（原创句子）：逐字时间轴 + 注音 + 罗马音 + 译文（译文随界面语言），
/// 字号 / 对齐 / 非当前行 / 逐字高亮 / 三条副行的每一项改动都看得出来。
LyricTimeline musicLyricsSampleTimeline() {
  const List<(List<(String, String?)>, String)> source =
      <(List<(String, String?)>, String)>[
        (
          <(String, String?)>[
            ('夜明', 'よあ'),
            ('けの', null),
            ('空', 'そら'),
            ('に ', null),
            ('声', 'こえ'),
            ('を', null),
            ('重', 'かさ'),
            ('ねて', null),
          ],
          'yoake no sora ni koe o kasanete',
        ),
        (
          <(String, String?)>[
            ('遠', 'とお'),
            ('い', null),
            ('街', 'まち'),
            ('まで ', null),
            ('歌', 'うた'),
            ('を', null),
            ('届', 'とど'),
            ('けよう', null),
          ],
          'tooi machi made uta o todokeyou',
        ),
        (
          <(String, String?)>[
            ('何度', 'なんど'),
            ('でも ', null),
            ('夢', 'ゆめ'),
            ('を', null),
            ('描', 'えが'),
            ('いて', null),
          ],
          'nando demo yume o egaite',
        ),
        (
          <(String, String?)>[
            ('明日', 'あした'),
            ('の', null),
            ('光', 'ひかり'),
            ('を ', null),
            ('追', 'お'),
            ('いかけて', null),
          ],
          'ashita no hikari o oikakete',
        ),
      ];
  final List<String> translations = <String>[
    t.music_lyrics_sample_translation_1,
    t.music_lyrics_sample_translation_2,
    t.music_lyrics_sample_translation_3,
    t.music_lyrics_sample_translation_4,
  ];
  final List<LyricLine> lines = <LyricLine>[];
  for (int i = 0; i < source.length; i++) {
    final (List<(String, String?)> parts, String romaji) = source[i];
    final int start = i * _kSampleLineMs;
    // 唱的部分占每句前 80%，留一点句间空隙。
    final int step = (_kSampleLineMs * 0.8 ~/ parts.length);
    lines.add(
      LyricLine(
        startMs: start,
        endMs: start + _kSampleLineMs,
        syllables: <LyricSyllable>[
          for (int k = 0; k < parts.length; k++)
            LyricSyllable(
              text: parts[k].$1,
              ruby: parts[k].$2,
              startMs: start + k * step,
              endMs: start + (k + 1) * step,
            ),
        ],
        romanization: romaji,
        translations: <LyricTranslation>[LyricTranslation('', translations[i])],
      ),
    );
  }
  return LyricTimeline(
    format: 'sample',
    lines: lines,
    timingQuality: LyricTimingQuality.syllable,
  );
}
