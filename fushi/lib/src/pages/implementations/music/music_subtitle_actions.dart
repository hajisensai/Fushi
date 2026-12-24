/// 音乐库「生成日语字幕」与「搜索歌词」的界面接线（歌词页 / 专辑页 / 曲目详情页 / 来源页
/// 共用，不在各页各写一套）。
///
/// - 生成：解析音乐目标（[MusicSubtitleTargets]）后打开视频同一个面板
///   （[showVideoSubtitleGenerateSheet]：模型下载、分段、AI 校对、进度、取消都在里面）。
///   入口只在 [musicSubtitleGenerationAvailable] 时出现：没有本地 ONNX Runtime 的平台 /
///   架构（[isAsrSupported]）不显示，而不是点了才报错。
/// - 在线音源插件曲目（歌词页当前曲目，反馈 NXOjldMQZd）：先在进度对话框里把这首的音频
///   取到本机（[MusicPluginAsrAudioStager]，可取消），再按那份副本打开同一个面板
///   （[openMusicPluginSubtitleGenerateSheet]）；生成的字幕登记成这首的 `asr` 歌词行。
/// - 媒体服务器曲目（Jellyfin / Subsonic：歌词页当前曲目、服务器页曲目菜单、服务器专辑页
///   批量）同样先从服务器取音频再开面板（[openMusicServerSubtitleGenerateSheet]）。
/// - 曲内搜索：在当前歌词 / 字幕行里做子串搜索（与有声书歌词模式同一个
///   [searchLyricsCueTextsOffUi] 与归一化口径），点结果跳到那一行的时间。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha1;
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi_engine/media/music/server/music_server.dart'
    show MusicServerBrowser, MusicServerTrack;
import 'package:fushi_music/fushi_music.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/asr_host/asr_host.dart' show isAsrSupported;
import 'package:fushi/src/media/music/asr/music_plugin_asr_audio.dart';
import 'package:fushi/src/media/music/asr/music_server_asr_audio.dart';
import 'package:fushi/src/media/music/asr/music_subtitle_target.dart';
import 'package:fushi/src/media/music/music_library_data.dart'
    show MusicLibraryEntry, MusicLocalEntry, MusicRemoteEntry;
import 'package:fushi/src/media/music/music_output_backend.dart'
    show MusicPlayItem;
import 'package:fushi/src/media/music/music_remote_tracks.dart'
    show
        MusicServerBindingLoader,
        musicServerBindingLoader,
        musicServerKindStorable;
import 'package:fushi/src/media/music/server/music_server_play_item.dart'
    show musicServerPlayItem;
import 'package:fushi/src/media/music/plugin_client/music_plugins.dart'
    show isMusicPluginPath, musicPluginPlaybackHost;
import 'package:fushi/src/media/video/subtitle/app_video_subtitle_service.dart';
import 'package:fushi/src/media/video/subtitle/app_video_subtitle_service_entry.dart'
    show appVideoSubtitleService;
import 'package:fushi/src/media/video/subtitle/video_subtitle_generate_sheet.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/music/music_track_actions.dart'
    show MusicMenuAction;
import 'package:fushi/src/pages/implementations/ai_settings_route.dart'
    show pushAiSettingsPage;
import 'package:fushi/src/reader/lyrics_cue_search.dart';
import 'package:fushi/src/reader/reader_panel_chrome_kit.dart'
    show ReaderQuoteCard;
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart'
    show FushiProgressDialogHandle, showFushiProgressDialog;
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_search.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// 平台闸门（测试可覆盖）：本机能不能跑设备端转录。
@visibleForTesting
bool Function() musicSubtitleAsrSupported = () => isAsrSupported;

/// 本机能不能出「生成日语字幕」入口（不看具体曲目：来源批量入口用）。
bool musicSubtitleGenerationSupported() => musicSubtitleAsrSupported();

/// 这首（路径）能不能出「生成日语字幕」入口：本机有转录能力，且是本机文件。
bool musicSubtitleGenerationAvailable(String trackPath) =>
    musicSubtitleAsrSupported() && isMusicTrackLocallyTranscribable(trackPath);

/// 插件取流是否已装配（合规门没过 / 未装配时插件曲目放不了，也取不到音频；测试可覆盖）。
@visibleForTesting
bool Function() musicPluginAsrStreamReady = () =>
    musicPluginPlaybackHost != null;

/// 正在播放的这一首（歌词页）能不能出「生成日语字幕」入口：本机文件同
/// [musicSubtitleGenerationAvailable]；在线音源插件曲目在插件取流可用时、媒体服务器
/// （Jellyfin / Subsonic）曲目也能（先取音频到本机再转写）。网络音乐来源 / Apple Music /
/// YouTube 等其余远端曲目仍不出。
bool musicSubtitleGenerationAvailableForItem(MusicPlayItem item) =>
    musicSubtitleGenerationAvailable(item.path) ||
    (musicSubtitleAsrSupported() &&
        ((isMusicPluginPath(item.path) && musicPluginAsrStreamReady()) ||
            musicItemIsTranscribableServerTrack(item)));

/// 一批曲目里有没有能生成的（专辑 / 来源批量入口）。
bool musicSubtitleGenerationAvailableForAny(Iterable<String> trackPaths) =>
    musicSubtitleAsrSupported() &&
    trackPaths.any(isMusicTrackLocallyTranscribable);

/// 解析目标并打开生成面板。批量目标里全部曲目都已有生成字幕时只提示一句。
Future<void> openMusicSubtitleGenerateSheet({
  required BuildContext context,
  required AppModel appModel,
  required Future<AppVideoSubtitleTarget> Function(MusicSubtitleTargets t)
  resolve,
}) async {
  final AppVideoSubtitleTarget target;
  try {
    target = await resolve(
      MusicSubtitleTargets(
        database: appModel.database,
        lyrics: appModel.musicHost.musicLyrics,
      ),
    );
  } on AppVideoSubtitleTargetNotFound {
    FushiToast.show(
      msg: t.video_subtitle_ai_no_local_episodes,
      severity: ToastSeverity.error,
    );
    return;
  }
  if (target.episodes.isEmpty && target.unavailable.isEmpty) {
    FushiToast.show(msg: t.music_subtitle_all_generated);
    return;
  }
  if (!context.mounted) return;
  await showVideoSubtitleGenerateSheet(
    context: context,
    service: appVideoSubtitleService(appModel),
    target: target,
    prefs: PrefsRepoVideoSubtitleGeneratePrefs(appModel.prefsRepo),
    openAiSettings: pushAiSettingsPage,
  );
}

/// 在线音源插件曲目（[item] 必须是插件曲目）：进度对话框里把音频取到本机（可取消），
/// 再按那份副本打开生成面板。取不到（插件报错 / 只给试听 / 解码失败）时提示原因。
///
/// [stager] 仅供测试注入；缺省副本放 `<数据根>/asr_jobs/music_subtitles/plugin_audio`。
Future<void> openMusicPluginSubtitleGenerateSheet({
  required BuildContext context,
  required AppModel appModel,
  required MusicPlayItem item,
  MusicPluginAsrAudioStager? stager,
}) async {
  final MusicPluginAsrAudioStager s = stager ?? await _defaultAsrStager();
  if (!context.mounted) return;
  await _stageAndOpenRemote(
    context: context,
    appModel: appModel,
    items: <MusicPlayItem>[item],
    resolve: _remoteTarget(item.title, 'music:track:${item.trackUid}'),
    stage:
        (
          MusicPlayItem it,
          void Function(double?) onProgress,
          Future<void> cancel,
        ) async => (
          audio: await s.stage(it, onProgress: onProgress, cancel: cancel),
          staged: true,
        ),
  );
}

/// 媒体服务器曲目（Jellyfin / Subsonic，每项都带 [MusicPlayItem.serverTrack]）：进度对话框里
/// 逐首把音频从服务器取到本机（可取消），再按这些副本打开生成面板，产物登记成各首的服务器
/// 曲目 uid（从服务器页与音乐库播都认）。一首是单曲入口（总是重新生成）；多首是专辑批量：
/// 已有生成字幕的先滤掉、不下载，全都有了只提示一句。
///
/// [title] / [key] 是面板标题与任务键；[servers] / [stager] 仅供测试注入。
Future<void> openMusicServerSubtitleGenerateSheet({
  required BuildContext context,
  required AppModel appModel,
  required List<MusicPlayItem> items,
  required String title,
  required String key,
  MusicServerBindingLoader? servers,
  MusicPluginAsrAudioStager? stager,
}) async {
  final MusicServerBindingLoader? loader = servers ?? musicServerBindingLoader;
  final List<MusicPlayItem> candidates = <MusicPlayItem>[
    for (final MusicPlayItem i in items)
      if (musicItemIsTranscribableServerTrack(i)) i,
  ];
  if (loader == null || candidates.isEmpty) return;
  final Set<String> done = candidates.length > 1
      ? await appModel.musicHost.musicLyrics.tracksWithGenerated(<String>[
          for (final MusicPlayItem i in candidates) i.trackUid,
        ])
      : const <String>{};
  final List<MusicPlayItem> pending = <MusicPlayItem>[
    for (final MusicPlayItem i in candidates)
      if (!done.contains(i.trackUid)) i,
  ];
  if (pending.isEmpty) {
    FushiToast.show(msg: t.music_subtitle_all_generated);
    return;
  }
  final MusicPluginAsrAudioStager s = stager ?? await _defaultAsrStager();
  if (!context.mounted) return;
  await _stageAndOpenRemote(
    context: context,
    appModel: appModel,
    items: pending,
    resolve: _remoteTarget(title, key, skipped: done.length),
    stage: _serverStage(loader, s),
  );
}

/// 这一批条目（多选 / 歌单）里有没有能批量生成字幕的：本机文件，或媒体服务器曲目。
bool musicSubtitleGenerationAvailableForEntries(
  Iterable<MusicLibraryEntry> entries,
) =>
    musicSubtitleAsrSupported() &&
    entries.any(
      (MusicLibraryEntry e) => switch (e) {
        MusicLocalEntry(:final MusicTrackRow track) =>
          isMusicTrackLocallyTranscribable(
            rootRegistry.localPathOrEmpty(track.path),
          ),
        final MusicRemoteEntry r => _serverSubtitleItemOf(r) != null,
      },
    );

MusicPlayItem? _serverSubtitleItemOf(MusicRemoteEntry entry) {
  final MusicPlayItem? item = entry.playItem(const <String, MusicAlbumRow>{});
  return item != null && musicItemIsTranscribableServerTrack(item)
      ? item
      : null;
}

/// 为任意一批条目（多选 / 歌单）生成字幕：本地曲目直接排，媒体服务器曲目先取音频到本机再
/// 排进同一个任务；已有生成字幕的都跳过。在线插件等其余远程曲目不能批量取，列进面板的
/// 「不可处理」。[playlistUid] 给了就按歌单记住选项，否则按这批曲目本身。
Future<void> openMusicEntriesSubtitleGenerateSheet({
  required BuildContext context,
  required AppModel appModel,
  required List<MusicLibraryEntry> entries,
  required String title,
  String? playlistUid,
  MusicServerBindingLoader? servers,
  MusicPluginAsrAudioStager? stager,
}) async {
  final List<String> local = <String>[];
  final Map<String, MusicPlayItem> server = <String, MusicPlayItem>{};
  final Map<String, AppVideoSubtitleUnavailable> unavailable =
      <String, AppVideoSubtitleUnavailable>{};
  final MusicServerBindingLoader? loader = servers ?? musicServerBindingLoader;
  for (final MusicLibraryEntry e in entries) {
    switch (e) {
      case MusicLocalEntry():
        local.add(e.trackUid);
      case final MusicRemoteEntry r:
        final MusicPlayItem? item = loader == null
            ? null
            : _serverSubtitleItemOf(r);
        if (item != null) {
          server[item.trackUid] = item;
        } else {
          unavailable[e.trackUid] = AppVideoSubtitleUnavailable(
            title: e.title,
            reason: AppVideoSubtitleUnavailableReason.remote,
          );
        }
    }
  }
  final Set<String> done = await appModel.musicHost.musicLyrics
      .tracksWithGenerated(server.keys.toList());
  final List<MusicPlayItem> pending = <MusicPlayItem>[
    for (final MusicPlayItem i in server.values)
      if (!done.contains(i.trackUid)) i,
  ];
  final String key = playlistUid != null
      ? 'music:playlist:$playlistUid'
      : 'music:tracks:${musicTrackSetKey(<String>[for (final MusicLibraryEntry e in entries) e.trackUid])}';
  if (!context.mounted) return;
  Future<AppVideoSubtitleTarget> resolve(
    MusicSubtitleTargets targets,
    List<MusicRemoteAsrTrack> staged,
  ) => targets.forTracks(
    trackUids: local,
    title: title,
    key: key,
    remote: staged,
    unavailable: unavailable.values.toList(),
    skipped: done.length,
  );
  if (pending.isEmpty) {
    await openMusicSubtitleGenerateSheet(
      context: context,
      appModel: appModel,
      resolve: (MusicSubtitleTargets targets) =>
          resolve(targets, const <MusicRemoteAsrTrack>[]),
    );
    return;
  }
  final MusicPluginAsrAudioStager s = stager ?? await _defaultAsrStager();
  if (!context.mounted) return;
  await _stageAndOpenRemote(
    context: context,
    appModel: appModel,
    items: pending,
    stage: _serverStage(loader!, s),
    resolve: resolve,
  );
}

/// 一批曲目的稳定短键（与次序无关）：面板按它认「同一批」，记住的选项也挂在它上面。
@visibleForTesting
String musicTrackSetKey(List<String> trackUids) => sha1
    .convert(utf8.encode((trackUids.toSet().toList()..sort()).join('\n')))
    .toString();

typedef _AsrStage =
    Future<({File audio, bool staged})> Function(
      MusicPlayItem item,
      void Function(double? fraction) onProgress,
      Future<void> cancel,
    );

/// 从媒体服务器（或离线副本）取一首的音频。
_AsrStage _serverStage(
  MusicServerBindingLoader loader,
  MusicPluginAsrAudioStager stager,
) =>
    (
      MusicPlayItem it,
      void Function(double?) onProgress,
      Future<void> cancel,
    ) async => musicAsrAudioFileOf(
      await musicServerAsrAudioInput(it.serverTrack!, servers: loader),
      item: it,
      stager: stager,
      onProgress: onProgress,
      cancel: cancel,
    );

/// 服务器页曲目菜单里的「生成日语字幕」（Jellyfin / Subsonic，本机有转录能力时才有）。
List<MusicMenuAction> musicServerSubtitleMenuActions(
  AppModel app,
  MusicServerBrowser browser,
  MusicServerTrack track, {
  String? albumTitle,
}) {
  if (!musicSubtitleGenerationSupported() ||
      !musicServerKindStorable(browser.kind)) {
    return const <MusicMenuAction>[];
  }
  return <MusicMenuAction>[
    MusicMenuAction(
      id: 'generateSubtitles',
      label: t.music_subtitle_generate,
      icon: FushiIcons.subtitles,
      run: (BuildContext c) {
        final MusicPlayItem item = musicServerPlayItem(
          browser,
          track,
          albumTitle: albumTitle,
        );
        return openMusicServerSubtitleGenerateSheet(
          context: c,
          appModel: app,
          items: <MusicPlayItem>[item],
          title: item.title,
          key: 'music:track:${item.trackUid}',
        );
      },
    ),
  ];
}

Future<MusicPluginAsrAudioStager> _defaultAsrStager() async =>
    MusicPluginAsrAudioStager(
      root: musicPluginAsrAudioRootUnder(await AppPaths.supportRootDirectory()),
    );

typedef _StagedTarget =
    Future<AppVideoSubtitleTarget> Function(
      MusicSubtitleTargets targets,
      List<MusicRemoteAsrTrack> staged,
    );

/// 只有取到本机的这几首（没有曲库曲目）的目标。
_StagedTarget _remoteTarget(String title, String key, {int skipped = 0}) =>
    (MusicSubtitleTargets targets, List<MusicRemoteAsrTrack> staged) =>
        targets.forRemoteTracks(
          tracks: staged,
          title: title,
          key: key,
          skipped: skipped,
        );

/// 不在曲库表里的曲目（插件 / 服务器）共用的取音频 → 开面板：一个可取消的进度对话框里
/// 逐首 [stage]（多首时进度按总量折算、消息写第几首），任何一首取不到就提示原因并停下
/// （已取到的副本留着，下次直接用、不重下）。
Future<void> _stageAndOpenRemote({
  required BuildContext context,
  required AppModel appModel,
  required List<MusicPlayItem> items,
  required _AsrStage stage,
  required _StagedTarget resolve,
}) async {
  final int n = items.length;
  final Completer<void> cancel = Completer<void>();
  final FushiProgressDialogHandle dialog = showFushiProgressDialog(
    context: context,
    title: t.music_subtitle_plugin_fetch_title,
    message: n > 1
        ? t.music_subtitle_server_fetch_hint_batch
        : t.music_subtitle_plugin_fetch_hint,
    onCancel: () {
      if (!cancel.isCompleted) cancel.complete();
    },
  );
  final List<MusicRemoteAsrTrack> staged = <MusicRemoteAsrTrack>[];
  try {
    for (int i = 0; i < n; i++) {
      final MusicPlayItem item = items[i];
      if (n > 1) {
        dialog.message.value = t.music_subtitle_server_fetch_progress(
          i: i + 1,
          n: n,
          title: item.title,
        );
      }
      final ({File audio, bool staged}) got = await stage(
        item,
        (double? f) => dialog.progress.value = n == 1 ? f : (i + (f ?? 0)) / n,
        cancel.future,
      );
      staged.add((item: item, audio: got.audio, staged: got.staged));
    }
  } on MusicPluginAsrAudioCancelled {
    return;
  } on MusicPluginAsrAudioUnavailable catch (e) {
    FushiToast.show(
      msg: t.music_subtitle_plugin_fetch_failed(reason: e.message),
      severity: ToastSeverity.error,
    );
    return;
  } finally {
    dialog.close();
  }
  // 取完之前用户已点了取消：不再开面板（副本留着，下次直接用）。
  if (cancel.isCompleted) return;
  // 等进度对话框真正出栈再推面板，免得面板被压在正在退场的对话框下面。
  await dialog.done;
  if (!context.mounted) return;
  await openMusicSubtitleGenerateSheet(
    context: context,
    appModel: appModel,
    resolve: (MusicSubtitleTargets targets) => resolve(targets, staged),
  );
}

/// 曲内搜索面板：搜 [timeline] 的行文本，点结果回调 [onJump]（行起点，毫秒）。
Future<void> showMusicLyricsSearchSheet({
  required BuildContext context,
  required LyricTimeline timeline,
  required Future<void> Function(int startMs) onJump,
  Future<LyricsCueTextSearch> Function(List<String> texts, String query)?
  search,
}) => adaptiveModalSheet<void>(
  context: context,
  showDragHandle: true,
  builder: (BuildContext ctx) => MusicLyricsSearchSheet(
    timeline: timeline,
    onJump: onJump,
    search: search ?? searchLyricsCueTextsOffUi,
  ),
);

class MusicLyricsSearchSheet extends StatefulWidget {
  const MusicLyricsSearchSheet({
    super.key,
    required this.timeline,
    required this.onJump,
    required this.search,
  });

  final LyricTimeline timeline;
  final Future<void> Function(int startMs) onJump;
  final Future<LyricsCueTextSearch> Function(List<String> texts, String query)
  search;

  @override
  State<MusicLyricsSearchSheet> createState() => _MusicLyricsSearchSheetState();
}

class _MusicLyricsSearchSheetState extends State<MusicLyricsSearchSheet> {
  late final List<String> _texts = <String>[
    for (final LyricLine l in widget.timeline.lines) l.text,
  ];
  LyricsCueTextSearch _found = LyricsCueTextSearch.empty;
  String _query = '';
  int _generation = 0;

  Future<void> _onQuery(String query) async {
    final int generation = ++_generation;
    final String q = query.trim();
    if (q.isEmpty) {
      setState(() {
        _query = '';
        _found = LyricsCueTextSearch.empty;
      });
      return;
    }
    final LyricsCueTextSearch found = await widget.search(_texts, q);
    if (!mounted || generation != _generation) return;
    setState(() {
      _query = q;
      _found = found;
    });
  }

  String _clock(int ms) {
    final Duration d = Duration(milliseconds: ms < 0 ? 0 : ms);
    final String s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '${d.inMinutes}:$s';
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return FushiModalSheetFrame(
      title: t.music_lyrics_search_in_track,
      leadingIcon: FushiIcons.search,
      bodyPadding: EdgeInsets.symmetric(horizontal: tokens.spacing.card),
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          FushiSearchBar(
            key: const ValueKey<String>('music_lyrics_search_field'),
            hintText: t.music_lyrics_search_hint,
            autofocus: true,
            debounce: const Duration(milliseconds: 200),
            onQueryChanged: (String q) => unawaited(_onQuery(q)),
          ),
          SizedBox(height: tokens.spacing.gap),
          if (_query.isNotEmpty && _found.hits.isEmpty)
            Padding(
              padding: EdgeInsets.all(tokens.spacing.card),
              child: Text(
                t.music_lyrics_search_none,
                key: const ValueKey<String>('music_lyrics_search_none'),
                textAlign: TextAlign.center,
              ),
            ),
          Flexible(
            child: FushiEntranceScope(
              child: ListView.separated(
                key: const ValueKey<String>('music_lyrics_search_results'),
                shrinkWrap: true,
                itemCount: _found.hits.length,
                separatorBuilder: (_, _) =>
                    SizedBox(height: tokens.spacing.gap),
                itemBuilder: fushiStaggeredItemBuilder((
                  BuildContext ctx,
                  int i,
                ) {
                  final LyricsCueTextHit hit = _found.hits[i];
                  final LyricLine line = widget.timeline.lines[hit.cueIndex];
                  return ReaderQuoteCard(
                    key: ValueKey<String>('music_lyrics_search_result_$i'),
                    overline: _clock(line.startMs - widget.timeline.offsetMs),
                    text: line.text,
                    highlight: TextRange(
                      start: hit.matchStart,
                      end: hit.matchEnd,
                    ),
                    maxLines: 3,
                    focusIdPrefix: 'music-lyrics-search-result',
                    onTap: () async {
                      Navigator.of(context).pop();
                      // 行时间按整首偏移折回音频时间（正 = 歌词提前）。
                      await widget.onJump(
                        line.startMs - widget.timeline.offsetMs,
                      );
                    },
                  );
                }),
              ),
            ),
          ),
          SizedBox(height: tokens.spacing.gap),
        ],
      ),
    );
  }
}
