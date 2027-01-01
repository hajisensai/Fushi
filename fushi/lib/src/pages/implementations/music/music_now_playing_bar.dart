/// 音乐迷你播放条（设计 §11.2）：与有声书「正在听书」条互斥——媒体会话归谁就显示谁
/// （[MediaSessionOwner]）。
///
/// 外壳是与有声书条共用的 [FushiNowPlayingBar]（封面取色色块 + 出血标题大字 +
/// 九角饼干封面外绕波浪进度 + M3E 按钮组；宽屏底部居中浮动色块、窄屏底栏上方
/// 卡片，见该组件文件头）。本文件只把音乐会话接上去：歌名 / 歌手 · 专辑、试听
/// 标记、上一首 / 下一首、队列 · 播放模式 · 音量 · 关闭四个额外动作，窄屏放不下
/// 时收进长按菜单（音质 / 队列 / 信号路径 / 音效 / 停止）。
library;

import 'dart:async';

import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/pages/implementations/music/music_play_mode_face.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart'
    show FushiMenuAnchor;

import 'package:fushi/src/media/music/music_output_backend.dart';
import 'package:fushi/src/media/music/music_player_engine.dart';
import 'package:fushi/src/media/music/music_preferences.dart';
import 'package:fushi/src/media/music/music_session.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/audio_controller.dart';
import 'package:fushi/src/models/audiobook_session_host.dart';
import 'package:fushi/src/models/music_host.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/utils/components/fushi_apple_glyph_button.dart';
import 'package:fushi/src/pages/implementations/music/music_cover.dart';
import 'package:fushi/src/pages/implementations/music/music_preview_badge.dart';
import 'package:fushi/src/pages/implementations/music/music_quality_sheet.dart';
import 'package:fushi/src/pages/implementations/music/music_lyrics_page.dart';
import 'package:fushi/src/pages/implementations/music/music_playback_panels.dart';
import 'package:fushi/src/utils/components/fushi_action_menu.dart';
import 'package:fushi/src/utils/components/fushi_m3e_player.dart';
import 'package:fushi/src/utils/components/fushi_now_playing_bar.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';

/// 纯函数：两条迷你条谁显示。音乐有活动会话、且（音乐持有媒体会话或有声书没有会话）
/// 时显示音乐条；有声书条在音乐持有会话时让位。
bool musicBarVisible({
  required bool musicActive,
  required bool audiobookActive,
  required MediaSessionOwner owner,
}) => musicActive && (owner == MediaSessionOwner.music || !audiobookActive);

class MusicNowPlayingBar extends ConsumerStatefulWidget {
  const MusicNowPlayingBar({super.key});

  @override
  ConsumerState<MusicNowPlayingBar> createState() => _MusicNowPlayingBarState();
}

/// 播放条读到的会话状态的指纹：会话状态修订号（曲目 / 播放态 / 队列 / 播放模式…，
/// 不含位置）+ 听书会话在不在播 + 媒体会话归属。
typedef _MusicBarKey = ({int music, bool audiobook, Object? owner});

class _MusicNowPlayingBarState extends ConsumerState<MusicNowPlayingBar> {
  MusicHost? _music;
  AudiobookSessionHost? _audiobook;
  AudioController? _audioCtrl;
  Listenable? _listenable;

  /// 当前订阅的三个来源（[_attach] 按它们的身份判断要不要重新订阅）。
  List<Listenable> _sources = const <Listenable>[];
  _MusicBarKey? _built;

  _MusicBarKey _keyOf(
    MusicHost music,
    AudiobookSessionHost audiobook,
    AudioController audioCtrl,
  ) => (
    music: music.musicSession.stateRevision,
    audiobook: audiobook.audiobookSession.isActive,
    owner: audioCtrl.sessionOwner.value,
  );

  /// 会话播放中每个位置采样都通知一次；进度环自己按时钟定时读位置，整条只在状态
  /// 指纹变了时才重建（BUG-5897：旧实现每个采样都整条重建，含局部主题、取色、
  /// 封面，音乐页滚动掉帧）。
  void _onChanged() {
    final MusicHost? music = _music;
    final AudiobookSessionHost? audiobook = _audiobook;
    final AudioController? audioCtrl = _audioCtrl;
    if (music == null || audiobook == null || audioCtrl == null || !mounted) {
      return;
    }
    if (_keyOf(music, audiobook, audioCtrl) != _built) setState(() {});
  }

  /// 每次 build 都按三个来源的身份核对：会话对象被换掉（宿主重建会话）时跟着换订阅，
  /// 与旧实现每次 build 重建 `Listenable.merge` 同一口径。
  void _attach(
    MusicHost music,
    AudiobookSessionHost audiobook,
    AudioController audioCtrl,
  ) {
    final List<Listenable> sources = <Listenable>[
      music.musicSession,
      audioCtrl.sessionOwner,
      audiobook.audiobookSession,
    ];
    _music = music;
    _audiobook = audiobook;
    _audioCtrl = audioCtrl;
    if (sources.length == _sources.length &&
        Iterable<int>.generate(
          sources.length,
        ).every((int i) => identical(sources[i], _sources[i]))) {
      return;
    }
    _listenable?.removeListener(_onChanged);
    _sources = sources;
    _listenable = Listenable.merge(sources)..addListener(_onChanged);
  }

  @override
  void dispose() {
    _listenable?.removeListener(_onChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final MusicHost music = ref.watch(musicHostProvider);
    final AudiobookSessionHost audiobook = ref.watch(audiobookHostProvider);
    final AudioController audioCtrl = ref.watch(audioControllerProvider);
    _attach(music, audiobook, audioCtrl);
    final MusicSession session = music.musicSession;
    _built = _keyOf(music, audiobook, audioCtrl);
    final MusicPlayItem? item = session.engine.current;
    if (item == null ||
        !musicBarVisible(
          musicActive: session.isActive,
          audiobookActive: audiobook.audiobookSession.isActive,
          owner: audioCtrl.sessionOwner.value,
        )) {
      return const SizedBox.shrink();
    }
    return _musicBar(context, session, item);
  }
}

/// 正在播放曲目的副行「歌手 · 专辑」（缺的项不列，都缺为空串）。播放条与侧栏音乐
/// 速览共用：只看播放项本身，服务器 / 插件 / Apple Music 这些不在曲库表里的曲目
/// 也有。
String musicNowPlayingByline(MusicPlayItem item) => <String?>[
  item.artist,
  item.album,
].whereType<String>().where((String v) => v.isNotEmpty).join(' · ');

/// 把音乐会话接到共用的 [FushiNowPlayingBar] 上。
Widget _musicBar(
  BuildContext context,
  MusicSession session,
  MusicPlayItem item,
) {
  final MusicPlayerEngine engine = session.engine;
  final String byline = musicNowPlayingByline(item);
  return FushiNowPlayingBar(
    barKey: const ValueKey<String>('music_bar_open_player'),
    playButtonKey: const ValueKey<String>('music_bar_play_pause'),
    title: item.title,
    subtitle: byline.isEmpty ? t.music_now_playing : byline,
    titleTrailing: MusicPreviewBadgeSwitcher(visible: item.isPreview),
    coverBuilder: (BuildContext context, double size) => MusicCover(
      coverPath: item.coverPath,
      embeddedFromPath: item.embeddedCoverPath,
      size: size,
    ),
    tintImage: musicCoverImageProvider(
      item.coverPath,
      size: 128,
      embeddedFromPath: item.embeddedCoverPath,
    ),
    clock: MusicEngineClock(engine),
    isPlaying: engine.isPlaying,
    onPlayPause: () => unawaited(engine.togglePlayPause()),
    previous: FushiNowPlayingSkip(
      icon: FushiIcons.skipPrevious,
      tooltip: t.shortcut_action_music_previous_track,
      onPressed: engine.canSkipPrevious
          ? () => unawaited(engine.skipPrevious())
          : null,
    ),
    next: FushiNowPlayingSkip(
      icon: FushiIcons.skipNext,
      tooltip: t.shortcut_action_music_next_track,
      onPressed: () => unawaited(engine.skipNext()),
    ),
    actions: <Widget>[
      _musicQueueButton(context),
      musicPlayModeButton(
        context,
        engine,
        appleExtent: kFushiNowPlayingAppleGlyphExtent,
      ),
      // 音量滑杆浮在条外：开着时让宽屏色块保持展开。
      Builder(
        builder: (BuildContext context) => MusicVolumeButton(
          onOpenChanged: FushiNowPlayingBar.holdExpandedOf(context),
          appleExtent: kFushiNowPlayingAppleGlyphExtent,
        ),
      ),
      _musicBarCloseButton(context, session),
    ],
    onMore: () => unawaited(_musicBarMoreMenu(context, session)),
    onTap: () => openMusicPlayerPage(context),
  );
}

/// 打开播放页（歌词 / 唱片 / 封面视图）。底部播放条点按、专辑与 CD 详情的「播放全部 /
/// 随机播放」都走这里：开始播放一张专辑就直接进播放页。
void openMusicPlayerPage(BuildContext context) => unawaited(
  Navigator.of(context).push<void>(
    adaptivePageRoute<void>(
      context: context,
      builder: (_) => const MusicLyricsPage(),
    ),
  ),
);

/// 设置「点播放直接进播放页」（反馈 OS0rqfT2Yf，默认关）：界面上每个「点了就开始播」的入口在交给
/// 引擎之后都调这一个，开着才打开播放页。恒进播放页的入口（专辑「播放全部」、继续收听）直接用
/// [openMusicPlayerPage]。
void openMusicPlayerIfPreferred(BuildContext context) {
  final PreferencesRepository prefs = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(preferencesRepositoryProvider);
  if (MusicPreferences(prefs).musicPlayOpensPlayer) {
    openMusicPlayerPage(context);
  }
}

/// 窄屏播放条「更多」菜单的选项。
enum _MusicBarMore { quality, queue, signalPath, effects, stop }

/// 窄屏放不下额外动作时的长按 / 右键菜单：动作清单交 [showFushiActionMenu]，右键在指针处
/// 弹统一右键菜单，长按 / 键盘走面板（容器分流只在那一处）。
Future<void> _musicBarMoreMenu(
  BuildContext context,
  MusicSession session,
) async {
  final bool signalPath = session.engine.capabilities.signalPath;
  final _MusicBarMore? choice = await showFushiActionMenu<_MusicBarMore>(
    context: context,
    title: t.music_queue_title,
    actions: <FushiMenuAction<_MusicBarMore>>[
      if (musicItemQualitySelectable(session.engine.current))
        FushiMenuAction<_MusicBarMore>(
          key: const ValueKey<String>('music_bar_quality'),
          value: _MusicBarMore.quality,
          icon: FushiIcons.highQuality,
          label: t.music_quality_title,
        ),
      FushiMenuAction<_MusicBarMore>(
        key: const ValueKey<String>('music_bar_menu_queue'),
        value: _MusicBarMore.queue,
        icon: FushiIcons.playlist,
        label: t.music_queue_title,
      ),
      if (signalPath)
        FushiMenuAction<_MusicBarMore>(
          value: _MusicBarMore.signalPath,
          icon: FushiIcons.highQuality,
          label: t.music_signal_path_title,
        ),
      // 音效：托管播放的后端（Apple Music 等）拿不到信号，效果器对它无效，不给入口。
      if (signalPath)
        FushiMenuAction<_MusicBarMore>(
          value: _MusicBarMore.effects,
          icon: FushiIcons.barChart,
          label: t.music_effects_title,
        ),
      FushiMenuAction<_MusicBarMore>(
        value: _MusicBarMore.stop,
        icon: FushiIcons.stop,
        label: t.music_stop,
      ),
    ],
  );
  if (choice == null || !context.mounted) return;
  switch (choice) {
    case _MusicBarMore.quality:
      _openPlaybackPanel(context, kMusicPanelSound, MusicSoundTab.quality);
    case _MusicBarMore.queue:
      _openPlaybackPanel(context, kMusicPanelQueue);
    case _MusicBarMore.signalPath:
      _openPlaybackPanel(context, kMusicPanelSound, MusicSoundTab.signal);
    case _MusicBarMore.effects:
      _openPlaybackPanel(context, kMusicPanelSound, MusicSoundTab.effects);
    case _MusicBarMore.stop:
      unawaited(session.stop());
  }
}

/// 点开才读服务：播放条本身不订阅偏好仓库，改哪个偏好都不该让整条重建。
void _openPlaybackPanel(
  BuildContext context,
  String initial, [
  MusicSoundTab? soundTab,
]) {
  final ProviderContainer services = ProviderScope.containerOf(
    context,
    listen: false,
  );
  unawaited(
    showMusicPlaybackPanel(
      context,
      host: services.read(musicHostProvider),
      prefs: services.read(preferencesRepositoryProvider),
      initial: initial,
      soundTab: soundTab,
    ),
  );
}

/// 播放引擎的位置读口（波浪进度条用；播放条与歌词页共用）。
class MusicEngineClock implements FushiPlaybackClock {
  const MusicEngineClock(this.engine);

  final MusicPlayerEngine engine;

  @override
  Duration get position => engine.position;

  @override
  Duration get duration => engine.duration ?? Duration.zero;
}

/// 有音乐在播时正文底部额外让出的高度：悬浮播放条（含上下外边距）的占位，
/// 列表最后一行能滚到条的上方。
const double kMusicFloatingBarReserve = 88;

/// 悬浮播放条宿主（用户 2026-10-29：「需要所有界面都是浮起来的」）：正文铺满，
/// 播放条叠在底部、不占一行。条贴在原底部安全区之上（玻璃移动布局的悬浮标签栏
/// 让位也走这个 padding）。结构恒定：有无音乐都是同一个 Stack，正文不重挂。
///
/// [reserveSpace]：有音乐在播时给正文底部让出 [kMusicFloatingBarReserve]（见
/// [MusicBarReserve]）。首页传 false——它的各个 tab（设置、书架 …）有用 SafeArea
/// 截视口的，整页加高会把列表截短、底下空一截；音乐页自己再包 [MusicBarReserve]。
class MusicFloatingBarHost extends StatefulWidget {
  const MusicFloatingBarHost({
    super.key,
    required this.child,
    this.reserveSpace = true,
  });

  final Widget child;
  final bool reserveSpace;

  @override
  State<MusicFloatingBarHost> createState() => _MusicFloatingBarHostState();
}

class _MusicFloatingBarHostState extends State<MusicFloatingBarHost> {
  /// 正文往下滚 → 收起，往上滚 → 展开（用户 2026-10-29：所有页面、窄宽屏都要）。
  bool _collapsed = false;

  bool _onScroll(UserScrollNotification n) {
    if (n.metrics.axis != Axis.vertical) return false;
    final bool? next = switch (n.direction) {
      ScrollDirection.reverse => true,
      ScrollDirection.forward => false,
      ScrollDirection.idle => null,
    };
    if (next != null && next != _collapsed) {
      setState(() => _collapsed = next);
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final Widget content = widget.reserveSpace
        ? MusicBarReserve(child: widget.child)
        : widget.child;
    // 嵌在别的宿主下面（首页 tab 里推入的页面）：外层已经在画条，不再叠一条，
    // 但正文仍要给条让位。
    if (context.dependOnInheritedWidgetOfExactType<_MusicFloatingBarScope>() !=
        null) {
      return content;
    }
    final double bottom = MediaQuery.paddingOf(context).bottom;
    return _MusicFloatingBarScope(
      child: Stack(
        children: <Widget>[
          Positioned.fill(
            child: NotificationListener<UserScrollNotification>(
              onNotification: _onScroll,
              child: content,
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: bottom,
            child: FushiNowPlayingCollapse(
              collapsed: _collapsed,
              child: const MusicNowPlayingBar(),
            ),
          ),
        ],
      ),
    );
  }
}

/// 有音乐在播时把 [kMusicFloatingBarReserve] 加进子树的底部 MediaQuery padding
/// （`withBottomSafeInset` 等按它留白），列表最后一行能滚到悬浮条上方。
class MusicBarReserve extends ConsumerStatefulWidget {
  const MusicBarReserve({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<MusicBarReserve> createState() => _MusicBarReserveState();
}

class _MusicBarReserveState extends ConsumerState<MusicBarReserve>
    with StateResourceScope<MusicBarReserve> {
  MusicSession? _session;
  bool _active = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final MusicSession session = ref.read(musicHostProvider).musicSession;
    if (!identical(session, _session)) {
      _session = session;
      listenTo(session, _onSession, slot: #session);
      _active = session.isActive;
    }
  }

  /// 会话频繁通知（位置等），只在「有没有在播」翻转时才重建。
  void _onSession() {
    final bool active = _session?.isActive ?? false;
    if (active != _active && mounted) setState(() => _active = active);
  }

  @override
  Widget build(BuildContext context) {
    final MediaQueryData media = MediaQuery.of(context);
    return MediaQuery(
      data: _active
          ? media.copyWith(
              padding: media.padding.copyWith(
                bottom: media.padding.bottom + kMusicFloatingBarReserve,
              ),
            )
          : media,
      child: widget.child,
    );
  }
}

/// 标记「上面已经有一个悬浮播放条宿主」。
class _MusicFloatingBarScope extends InheritedWidget {
  const _MusicFloatingBarScope({required super.child});

  @override
  bool updateShouldNotify(_MusicFloatingBarScope oldWidget) => false;
}

/// 播放模式按钮（循环切：顺序 → 列表循环 → 单曲循环 → 随机 → 顺序）；歌词页按钮行
/// 与底部播放条共用。
Widget musicPlayModeButton(
  BuildContext context,
  MusicPlayerEngine engine, {
  double? iconSize,
  double? appleExtent,
}) {
  final MusicRepeatMode repeat = engine.repeatMode;
  final bool shuffled = engine.shuffled;
  final (icon: IconData glyph, label: String tip) = shuffled
      ? musicShuffleFace()
      : musicRepeatModeFace(repeat);
  final bool on = shuffled || repeat != MusicRepeatMode.off;
  Future<void> cycle() async {
    if (shuffled) {
      await engine.setShuffle(false);
      await engine.setRepeatMode(MusicRepeatMode.off);
    } else {
      switch (repeat) {
        case MusicRepeatMode.off:
          await engine.setRepeatMode(MusicRepeatMode.all);
        case MusicRepeatMode.all:
          await engine.setRepeatMode(MusicRepeatMode.one);
        case MusicRepeatMode.one:
          await engine.setRepeatMode(MusicRepeatMode.all);
          await engine.setShuffle(true);
      }
    }
  }

  // Apple：Apple Music 式裸字形，开着时实心 + label 色，关着 secondaryLabel 描边，
  // 不再画玻璃选中圆钮（[appleExtent] = 命中区直径，null 取 bar button 口径）。
  return FushiSkinSwitch(
    apple: (BuildContext context) {
      return FushiAppleGlyphButton(
        key: const ValueKey<String>('music_lyrics_play_mode'),
        icon: glyph,
        tooltip: tip,
        selected: on,
        glyphSize: iconSize,
        extent: appleExtent,
        onPressed: engine.canShuffleOrRepeat ? () => unawaited(cycle()) : null,
      );
    },
    material: (BuildContext context) {
      return FushiIconButtonControl(
        key: const ValueKey<String>('music_lyrics_play_mode'),
        iconSize: iconSize,
        isSelected: on,
        tooltip: tip,
        // 电台由 MusicKit 排队，随机 / 循环无意义。
        onPressed: engine.canShuffleOrRepeat ? () => unawaited(cycle()) : null,
        icon: AnimatedSwitcher(
          duration: fushiMotionDuration(context, FushiMotion.short),
          child: FushiIcon(glyph, key: ValueKey<IconData>(glyph)),
        ),
      );
    },
  );
}

/// 播放队列按钮（迷你条 / 停靠条，纯图标）：打开播放界面侧边栏的队列
/// （[showMusicPlaybackPanel]）。Apple 下是 label 色裸字形（Apple Music 迷你播放器）。
Widget _musicQueueButton(BuildContext context) => FushiSkinSwitch(
  apple: (BuildContext context) => FushiAppleGlyphButton(
    key: const ValueKey<String>('music_bar_queue'),
    icon: FushiIcons.playlist,
    tooltip: t.music_queue_title,
    secondary: false,
    extent: kFushiNowPlayingAppleGlyphExtent,
    onPressed: () => _openPlaybackPanel(context, kMusicPanelQueue),
  ),
  material: (BuildContext context) => FushiPressScale(
    child: FushiIconButtonControl(
      key: const ValueKey<String>('music_bar_queue'),
      tooltip: t.music_queue_title,
      onPressed: () => _openPlaybackPanel(context, kMusicPanelQueue),
      icon: const FushiIcon(FushiIcons.playlist),
    ),
  ),
);

/// 音量：点开一条横向滑杆（0–100，写偏好并即时下发给后端）。
/// 关闭迷你条：停止音乐并释放媒体会话（条随之消失）。用户 2026-10-30「底部栏
/// 提供个按钮关闭」——原来只藏在长按菜单的「停止音乐」里。
Widget _musicBarCloseButton(BuildContext context, MusicSession session) =>
    FushiSkinSwitch(
      apple: (BuildContext context) => FushiAppleGlyphButton(
        key: const ValueKey<String>('music_bar_close'),
        icon: FushiIcons.close,
        tooltip: t.music_stop,
        extent: kFushiNowPlayingAppleGlyphExtent,
        onPressed: () => unawaited(session.stop()),
      ),
      material: (BuildContext context) => FushiIconButtonControl(
        key: const ValueKey<String>('music_bar_close'),
        tooltip: t.music_stop,
        onPressed: () => unawaited(session.stop()),
        icon: const FushiIcon(FushiIcons.close),
      ),
    );

/// 音量弹层里的一行：图标 + 滑杆，左右留一样的边距。滑杆的轨道画满自己的宽度
/// （两套设计系统都不自带内距），边距由这里给。
class MusicVolumePanel extends StatelessWidget {
  const MusicVolumePanel({
    required this.volume,
    required this.onChanged,
    required this.onChangeEnd,
    super.key,
  });

  static const double width = 264;
  static const double inset = 20;

  final double volume;
  final ValueChanged<double> onChanged;
  final VoidCallback onChangeEnd;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: inset),
    child: Row(
      children: <Widget>[
        FushiIcon(
          volume <= 0 ? FushiIcons.volumeOff : FushiIcons.volumeUp,
          size: 20,
        ),
        const SizedBox(width: 12),
        Expanded(
          child: adaptiveSlider(
            context: context,
            value: volume.clamp(0, 100),
            max: 100,
            onChanged: onChanged,
            onChangeEnd: (_) => onChangeEnd(),
          ),
        ),
      ],
    ),
  );
}

/// 音量按钮：点开弹出音量滑杆（迷你条与播放页共用，读写 [AppModel.musicVolume]）。
class MusicVolumeButton extends ConsumerStatefulWidget {
  const MusicVolumeButton({
    super.key,
    this.onOpenChanged,
    this.iconSize,
    this.appleExtent,
    this.appleSecondary = false,
  });

  /// Apple 下的命中区直径；null = bar button 口径。
  final double? appleExtent;

  /// Apple 下静止时取 secondaryLabel（播放页底部工具排）；false = label（迷你条）。
  final bool appleSecondary;

  /// 图标尺寸；null = 按钮默认（迷你条）。播放页按钮行传自己的统一尺寸。
  final double? iconSize;

  /// 滑杆展开 / 收起（宿主据此保持展开，见 [FushiNowPlayingBar.holdExpandedOf]）。
  final ValueChanged<bool>? onOpenChanged;

  @override
  ConsumerState<MusicVolumeButton> createState() => _MusicVolumeButtonState();
}

class _MusicVolumeButtonState extends ConsumerState<MusicVolumeButton> {
  final MenuController _menu = MenuController();
  double? _dragging;

  @override
  Widget build(BuildContext context) {
    final AppModel appModel = ref.watch(appProvider.notifier);
    // 自己订音量：放它的播放条 / 播放页不必为音量变化重建。
    final double saved = ref.watch(
      preferencesRepositoryProvider.select(
        (PreferencesRepository p) => MusicPreferences(p).musicVolume,
      ),
    );
    final double volume = _dragging ?? saved;
    return FushiMenuAnchor(
      controller: _menu,
      alignmentOffset: const Offset(-96, 8),
      onOpen: () => widget.onOpenChanged?.call(true),
      onClose: () => widget.onOpenChanged?.call(false),
      menuChildren: <Widget>[
        StatefulBuilder(
          builder: (BuildContext context, StateSetter setInner) {
            final double v =
                _dragging ?? MusicPreferences(appModel.prefsRepo).musicVolume;
            // 最外层必须是带宽度的 [SizedBox]：自由内容弹层按它定宽。
            return SizedBox(
              width: MusicVolumePanel.width,
              child: MusicVolumePanel(
                volume: v,
                onChanged: (double next) {
                  setInner(() => _dragging = next);
                  setState(() {});
                  unawaited(appModel.musicHost.setMusicVolume(next));
                },
                onChangeEnd: () => setState(() => _dragging = null),
              ),
            );
          },
        ),
      ],
      builder: (BuildContext context, MenuController menu, Widget? _) =>
          FushiSkinSwitch(
            // Apple：裸字形，滑杆展开时实心 + label 色，不画玻璃选中圆钮。
            apple: (BuildContext context) => FushiAppleGlyphButton(
              key: const ValueKey<String>('music_bar_volume'),
              icon: volume <= 0 ? FushiIcons.volumeOff : FushiIcons.volumeUp,
              tooltip: t.music_volume_title,
              selected: menu.isOpen ? true : null,
              secondary: widget.appleSecondary,
              glyphSize: widget.iconSize,
              extent: widget.appleExtent,
              onPressed: () => menu.isOpen ? menu.close() : menu.open(),
            ),
            material: (BuildContext context) => FushiIconButtonControl(
              key: const ValueKey<String>('music_bar_volume'),
              tooltip: t.music_volume_title,
              isSelected: menu.isOpen,
              iconSize: widget.iconSize,
              onPressed: () => menu.isOpen ? menu.close() : menu.open(),
              icon: FushiIcon(
                volume <= 0 ? FushiIcons.volumeOff : FushiIcons.volumeUp,
              ),
            ),
          ),
    );
  }
}
