/// 侧边栏里与「正在播」有关、歌词页与迷你播放条共用的两块面板：播放队列；声音（音效 /
/// 音质 / 信号路径三页）。入口只管落在哪一块、哪一页。
library;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/music/music_player_engine.dart';
import 'package:fushi/src/models/music_host.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/music/music_audio_effects_page.dart';
import 'package:fushi/src/pages/implementations/music/music_quality_sheet.dart';
import 'package:fushi/src/pages/implementations/music/music_queue_panel.dart';
import 'package:fushi/src/pages/implementations/music/music_side_panel.dart';
import 'package:fushi/src/pages/implementations/music/music_signal_path_panel.dart';
import 'package:fushi/src/reader/reader_desktop_chrome.dart'
    show ReaderSideSheet;
import 'package:fushi/src/utils/fushi_icons.dart';

const String kMusicPanelQueue = 'queue';
const String kMusicPanelSound = 'sound';

/// 「声音」面板的页。
enum MusicSoundTab { effects, quality, signal }

/// 这首、这个后端下「声音」有哪些页：托管播放的后端（Apple Music 等）拿不到信号，没有音效
/// 与信号路径；音质只对在线插件曲目有意义。
List<MusicSoundTab> musicSoundTabs(MusicPlayerEngine engine) => <MusicSoundTab>[
  if (engine.capabilities.signalPath) MusicSoundTab.effects,
  if (musicItemQualitySelectable(engine.current)) MusicSoundTab.quality,
  if (engine.capabilities.signalPath) MusicSoundTab.signal,
];

/// 队列 +（有可调的才有）声音。[soundTab]：声音面板先落在哪一页。
List<MusicSidePanel> musicPlaybackPanels({
  required MusicHost host,
  required PreferencesRepository prefs,
  MusicSoundTab? soundTab,
}) {
  final MusicPlayerEngine engine = host.musicSession.engine;
  final List<MusicSoundTab> opened = musicSoundTabs(engine);
  return <MusicSidePanel>[
    MusicSidePanel(
      id: kMusicPanelQueue,
      icon: FushiIcons.playlist,
      label: t.music_queue_title,
      builder: (BuildContext _) => MusicPanelSheet.single(
        title: t.music_queue_title,
        icon: FushiIcons.playlist,
        builder: (BuildContext _) => MusicQueuePanel(engine: engine),
      ),
    ),
    if (opened.isNotEmpty)
      MusicSidePanel(
        id: kMusicPanelSound,
        icon: FushiIcons.barChart,
        label: t.music_sound_title,
        builder: (BuildContext _) => ListenableBuilder(
          listenable: engine,
          builder: (BuildContext context, Widget? _) {
            // 面板开着时切到没有可调项的曲目：留着打开时的那几页，不让面板变空。
            final List<MusicSoundTab> now = musicSoundTabs(engine);
            return MusicPanelSheet(
              title: t.music_sound_title,
              icon: FushiIcons.barChart,
              subtitle: engine.current?.title,
              initialTab: soundTab?.name,
              tabs: <MusicPanelTab>[
                for (final MusicSoundTab tab in now.isEmpty ? opened : now)
                  _soundTab(host, prefs, tab),
              ],
            );
          },
        ),
      ),
  ];
}

MusicPanelTab _soundTab(
  MusicHost host,
  PreferencesRepository prefs,
  MusicSoundTab tab,
) {
  final (String label, WidgetBuilder body) = switch (tab) {
    MusicSoundTab.effects => (
      t.music_effects_title,
      (BuildContext _) => MusicAudioEffectsPanel(host: host),
    ),
    MusicSoundTab.quality => (
      t.music_quality_title,
      (BuildContext _) => MusicQualitySheet(host: host),
    ),
    MusicSoundTab.signal => (
      t.music_signal_path_title,
      (BuildContext _) => MusicSignalPathPanel(host: host, prefs: prefs),
    ),
  };
  return MusicPanelTab(
    id: tab.name,
    label: label,
    builder: (BuildContext context, ValueChanged<String> _) =>
        SingleChildScrollView(
          padding: ReaderSideSheet.defaultPadding,
          child: body(context),
        ),
  );
}

/// 迷你播放条的入口：没有歌词页的那几块，只切队列与声音。
Future<void> showMusicPlaybackPanel(
  BuildContext context, {
  required MusicHost host,
  required PreferencesRepository prefs,
  required String initial,
  MusicSoundTab? soundTab,
}) => showMusicSidePanel(
  context: context,
  initial: initial,
  panels: musicPlaybackPanels(host: host, prefs: prefs, soundTab: soundTab),
);
