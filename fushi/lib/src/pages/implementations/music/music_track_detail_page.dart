/// 曲目详情（音乐方案 §11.2「曲目详情」的动画出处部分 + 作品图谱区块）。
///
/// 作品图谱 L2（docs/specs/2026-10-24-cross-media-links.md §2）：列出这首歌经声纹识别
/// 「出现在：第 1–12 集 OP」，点一集直接从那一集的 OP 起点播放；「识别出现位置」按钮
/// 对这首歌的全部主题曲连接跑一轮（缓存有效的集跳过）。「同一作品」区块在右栏，主题曲
/// 连接就在这里建。版式与专辑页同一套三栏（`music_detail_layout.dart`），中栏先是歌词预览。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/media/detail/book_detail_layout.dart';
import 'package:fushi/src/media/detail/book_detail_sections.dart'
    show BookDetailSectionTitle;
import 'package:fushi/src/media/detail/media_detail_kit.dart'
    show MediaDetailMenuItem;
import 'package:fushi/src/media/detail/media_poster_detail.dart'
    show MediaPosterFactList;
import 'package:fushi/src/media/detail/music_detail_data.dart';
import 'package:fushi/src/media/music/lyrics/music_lyrics_service.dart'
    show MusicLyricsTrackRef;
import 'package:fushi/src/media/links/media_link_entries.dart';
import 'package:fushi/src/media/links/media_link_inference_host.dart'
    show mediaLinkInferCallback;
import 'package:fushi/src/media/links/media_link_opener.dart';
import 'package:fushi/src/media/links/media_links_section.dart';
import 'package:fushi/src/media/links/theme_song/theme_song_detector.dart';
import 'package:fushi/src/media/links/theme_song/theme_song_plan.dart';
import 'package:fushi/src/media/music/music_library_data.dart';
import 'package:fushi/src/media/people/person_entry_sections.dart'
    show MusicTrackPeopleSection;
import 'package:fushi/src/media/music/music_output_backend.dart';
import 'package:fushi/src/media/music/music_player_engine.dart';
import 'package:fushi/src/media/music/music_resume_points_watch.dart';
import 'package:fushi/src/media/music/music_session.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/media/music/asr/music_subtitle_target.dart'
    show MusicSubtitleTargets;
import 'package:fushi/src/pages/implementations/music/music_playlist_actions.dart'
    show musicAddLocalTracksToPlaylist;
import 'package:fushi/src/pages/implementations/music/music_subtitle_actions.dart';
import 'package:fushi/src/pages/implementations/music/music_cover.dart';
import 'package:fushi/src/pages/implementations/music/music_album_page.dart'
    show musicAlbumBadges;
import 'package:fushi/src/pages/implementations/music/music_detail_layout.dart';
import 'package:fushi/src/pages/implementations/music/music_track_list.dart'
    show musicTrackResumeOf, watchMusicResumeMode;
import 'package:fushi/src/pages/implementations/music/music_track_scrape_sections.dart';
import 'package:fushi/src/pages/implementations/music/music_now_playing_bar.dart'
    show openMusicPlayerIfPreferred, openMusicPlayerPage;
import 'package:fushi/src/pages/implementations/video_fushi_page.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_hover_lift.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_section_title.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_chips.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_byte_format.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/music/music_cover_source.dart';
import 'package:fushi_music/fushi_music.dart' show LyricTimeline;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

import 'package:fushi/src/utils/components/fushi_skin.dart';

/// 角色在「出现在」里的短标签（OP / ED / 插入曲 / 主题曲）；没写角色返回 null。
String? themeSongRoleLabel(ThemeSongRole? role) => switch (role) {
  ThemeSongRole.op => t.music_theme_song_role_op,
  ThemeSongRole.ed => t.music_theme_song_role_ed,
  ThemeSongRole.insert => t.music_theme_song_role_insert,
  ThemeSongRole.theme => t.music_theme_song_role_theme,
  null => null,
};

/// 「第 1–12 集 OP」。
String themeSongAppearanceLabel(ThemeSongAppearance a) {
  final String episodes = t.music_track_appears_episodes(
    episodes: a.episodeLabel,
  );
  final String? role = themeSongRoleLabel(a.role);
  return role == null ? episodes : '$episodes $role';
}

/// 从某一集的 [startMs] 开始播放（主题曲的出现位置）。
Future<void> openThemeSongEpisode({
  required BuildContext context,
  required FushiDatabase db,
  required ThemeSongEpisode episode,
  required int startMs,
}) async {
  final NavigatorState navigator = Navigator.of(context);
  final VideoBookRepository repo = VideoBookRepository(db);
  final VideoBookRow? row = await repo.getByBookUid(episode.bookUid);
  if (row == null) return;
  // 旧式「一行多集」播放列表：先把当前集切到这一集（与剧集面板选集同一条持久化），
  // 起播位置才落在这一集上。
  if (episode.episodeIndex != row.currentEpisode &&
      themeSongFilesOf(row).length > 1) {
    await repo.updateCurrentEpisode(episode.bookUid, episode.episodeIndex);
  }
  final Map<String, int> primary = await db.getPrimaryCollectionIdByEntry();
  if (!navigator.mounted) return;
  unawaited(
    navigator.push<void>(
      adaptivePageRoute<void>(
        context: navigator.context,
        builder: (_) => VideoFushiPage.neutralized(
          bookUid: episode.bookUid,
          repo: repo,
          playlistCollectionId:
              primary[MediaKind.video.compositeKey(episode.bookUid)],
          initialCueStartMs: startMs,
        ),
      ),
    ),
  );
}

typedef _TrackData = ({
  MusicTrackRow? track,
  MusicAlbumRow? album,
  String? cover,
});
typedef _TrackVersions = ({
  MusicScrapeMetaRow? meta,
  Map<String, MusicTrackRow> local,
});

class MusicTrackDetailPage extends ConsumerStatefulWidget {
  const MusicTrackDetailPage({super.key, required this.trackUid});

  final String trackUid;

  @override
  ConsumerState<MusicTrackDetailPage> createState() =>
      _MusicTrackDetailPageState();
}

class _MusicTrackDetailPageState extends ConsumerState<MusicTrackDetailPage>
    with StateResourceScope<MusicTrackDetailPage> {
  late final MusicListeningStatsWatch _listening = MusicListeningStatsWatch(
    _db,
  );
  LyricTimeline? _lyrics;

  @override
  void initState() {
    super.initState();
    onTeardown(_listening.dispose);
    listenTo(_listening.hasStats, () {
      if (mounted) setState(() {});
    });
    _listening.watch(<String>{widget.trackUid});
    unawaited(_loadLyrics());
  }

  /// 本机现有的歌词；读不出（文件坏了、解析失败）就不出预览，播放页会说明原因。
  Future<void> _loadLyrics() async {
    final MusicTrackRow? track = (await _track).track;
    if (track == null || !mounted) return;
    final LyricTimeline? lyrics;
    try {
      lyrics = await ref
          .read(musicHostProvider)
          .musicLyrics
          .offlineTimeline(
            MusicLyricsTrackRef(
              trackUid: track.trackUid,
              path: rootRegistry.localPathOrEmpty(track.path),
              title: track.title,
              artist: track.artistCredit,
              durationMs: track.durationMs,
              cueStartMs: track.cueStartMs,
            ),
          );
    } on Object catch (e, st) {
      ErrorLogService.instance.log('music_track_detail', 'lyrics: $e', st);
      return;
    }
    if (mounted && lyrics != null && lyrics.lines.isNotEmpty) {
      setState(() => _lyrics = lyrics);
    }
  }

  late final Future<
    ({MusicTrackRow? track, MusicAlbumRow? album, String? cover})
  >
  _track = _loadTrack();
  late Future<List<ThemeSongAppearance>> _appearances = _loadAppearances();
  late Future<({MusicScrapeMetaRow? meta, Map<String, MusicTrackRow> local})>
  _versions = _loadVersions();
  bool _detecting = false;

  /// 识别结论 + 「其它版本」里本地有的曲目（按录音 MBID）。
  Future<({MusicScrapeMetaRow? meta, Map<String, MusicTrackRow> local})>
  _loadVersions() async {
    final MusicScrapeMetaRow? meta = await _db.getMusicScrapeMeta(
      widget.trackUid,
    );
    final Set<String> ids = <String>{
      if (meta?.originalRecordingId != null) meta!.originalRecordingId!,
      for (final MusicStoredRecording r in decodeMusicStoredRecordings(
        meta?.versionsJson,
      ))
        r.id,
    };
    final Map<String, MusicTrackRow> local = <String, MusicTrackRow>{
      for (final MusicTrackRow t in await _db.listMusicTracksByRecordingIds(
        ids,
      ))
        if (t.trackUid != widget.trackUid && t.mbRecordingId != null)
          t.mbRecordingId!: t,
    };
    return (meta: meta, local: local);
  }

  FushiDatabase get _db => ref.read(appProvider).database;

  Future<({MusicTrackRow? track, MusicAlbumRow? album, String? cover})>
  _loadTrack() async {
    final MusicTrackRow? track = await _db.getMusicTrack(widget.trackUid);
    final String? albumUid = track?.albumUid;
    final MusicAlbumRow? album = albumUid == null
        ? null
        : await _db.getMusicAlbum(albumUid);
    final String? cover = await musicAlbumEmbeddedCoverPath(_db, album);
    return (track: track, album: album, cover: cover);
  }

  Future<List<ThemeSongAppearance>> _loadAppearances() =>
      loadThemeSongAppearances(_db, widget.trackUid);

  Future<void> _detect() async {
    if (_detecting) return;
    setState(() => _detecting = true);
    try {
      final ThemeSongDetectionReport report = await themeSongDetectorFor(
        _db,
      ).detect(onlyTrackUid: widget.trackUid);
      if (!mounted) return;
      FushiToast.show(
        msg: report.decodeFailures > 0
            ? t.music_theme_song_detect_partial(
                hits: report.hits,
                failed: report.decodeFailures,
              )
            : t.music_theme_song_detect_done(hits: report.hits),
        severity: report.decodeFailures > 0
            ? ToastSeverity.warning
            : ToastSeverity.success,
      );
      setState(() {
        _appearances = _loadAppearances();
      });
    } finally {
      if (mounted) setState(() => _detecting = false);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<_TrackData>(
    future: _track,
    builder: (BuildContext context, AsyncSnapshot<_TrackData> snap) {
      final MusicTrackRow? track = snap.data?.track;
      final MusicAlbumRow? album = snap.data?.album;
      final MusicCoverSource? art = track == null
          ? null
          : musicCoverSourceOf(
              track: track,
              album: album,
              albumEmbeddedPath: snap.data?.cover,
            );
      return MusicDetailScaffold(
        title: track?.title ?? '',
        coverPath: art?.coverPath,
        embeddedFromPath: art?.embeddedFromPath,
        body: (BuildContext context) => track == null || art == null
            ? const SizedBox.shrink()
            : _layout(context, track, album, art, snap.data?.cover),
      );
    },
  );

  Future<void> _play(
    MusicTrackRow track,
    MusicAlbumRow? album,
    String? embeddedCover,
  ) =>
      ref.read(musicHostProvider).musicSession.engine.playQueue(<MusicPlayItem>[
        musicPlayItemOf(track, album: album, trackPathOf: (_) => embeddedCover),
      ], context: MusicQueueContext.mixed);

  List<MediaDetailMenuItem> _actions(MusicTrackRow track) =>
      <MediaDetailMenuItem>[
        MediaDetailMenuItem(
          key: const ValueKey<String>('music_track_add_to_playlist'),
          icon: FushiIcons.playlist,
          label: t.music_action_add_to_playlist,
          onSelected: () => unawaited(
            musicAddLocalTracksToPlaylist(context, <String>[track.trackUid]),
          ),
        ),
        if (musicSubtitleGenerationAvailable(
          rootRegistry.localPathOrEmpty(track.path),
        ))
          MediaDetailMenuItem(
            key: const ValueKey<String>('music_track_generate_subtitles'),
            icon: FushiIcons.subtitles,
            label: t.music_subtitle_generate,
            onSelected: () => unawaited(
              openMusicSubtitleGenerateSheet(
                context: context,
                appModel: ref.read(appProvider),
                resolve: (MusicSubtitleTargets targets) =>
                    targets.forTrack(track.trackUid),
              ),
            ),
          ),
        MediaDetailMenuItem(
          key: const ValueKey<String>('music_track_detect_theme_song'),
          icon: FushiIcons.search,
          label: _detecting
              ? t.music_theme_song_detecting
              : t.music_theme_song_detect,
          enabled: !_detecting,
          onSelected: () => unawaited(_detect()),
        ),
      ];

  Widget _layout(
    BuildContext context,
    MusicTrackRow track,
    MusicAlbumRow? album,
    MusicCoverSource art,
    String? embeddedCover,
  ) {
    final MusicPlayerEngine engine = ref
        .read(musicHostProvider)
        .musicSession
        .engine;
    final ({List<String> badges, bool hiRes}) fmt = musicAlbumBadges(
      <MusicTrackRow>[track],
    );
    final ({int bytes, String? folder}) files = musicTrackFiles(<MusicTrackRow>[
      track,
    ]);
    final String? date = album?.releaseDate;
    final List<(String, String)> facts = <(String, String)>[
      if (album != null) (t.music_detail_kind_album, album.title),
      if (date != null && date.isNotEmpty) (t.music_detail_info_released, date),
      if (files.bytes > 0)
        (t.music_detail_info_size, FushiByteFormat.bytes(files.bytes)),
      if (files.folder case final String folder)
        (t.music_detail_info_location, folder),
    ];
    final LyricTimeline? lyrics = _lyrics;
    Widget box(Widget child) => SliverToBoxAdapter(child: child);
    return BookDetailLayout(
      title: track.title,
      subtitle:
          track.artistCredit ??
          album?.albumArtistCredit ??
          t.music_artist_unknown,
      coverShape: BookDetailCoverShape.album,
      coverImage: null,
      cover: MusicCover(
        coverPath: art.coverPath,
        embeddedFromPath: art.embeddedFromPath,
        title: track.title,
        borderRadius: BorderRadius.zero,
      ),
      meta: <BookDetailMeta>[
        BookDetailMeta(t.music_detail_kind_song),
        if (track.durationMs case final int ms when ms > 0)
          BookDetailMeta(musicDetailDuration(ms)),
        if (album != null) BookDetailMeta(album.title),
        for (final String b in fmt.badges) BookDetailMeta(b),
        if (fmt.hiRes) BookDetailMeta('', strong: t.music_hi_res_badge),
      ],
      primaryAction: MusicDetailPlayButtons(
        playKey: const ValueKey<String>('music_track_play'),
        shuffle: false,
        onPlay: () {
          unawaited(_play(track, album, embeddedCover));
          openMusicPlayerIfPreferred(context);
        },
      ),
      belowPrimary: _TrackResumeActions(
        key: ValueKey<String>('music-track-resume-actions-${track.trackUid}'),
        track: track,
        album: album,
        coverTrackPath: embeddedCover,
      ),
      actions: _actions(track),
      sections: <Widget>[
        if (lyrics != null)
          box(
            MusicDetailLyricsPreview(
              timeline: lyrics,
              trackUid: track.trackUid,
              engine: engine,
              onOpenPlayer: () {
                // 播放页显示正在放的那首：放的不是这首就先放它。
                if (engine.current?.trackUid != track.trackUid) {
                  unawaited(_play(track, album, embeddedCover));
                }
                openMusicPlayerPage(context);
              },
            ),
          ),
        box(_appearancesSection()),
        box(
          MusicTrackIdentificationSection(
            database: _db,
            track: track,
            service: ref.read(musicHostProvider).musicScrape,
            onChanged: () => setState(() {
              _versions = _loadVersions();
            }),
          ),
        ),
        box(_versionsSection()),
        box(MusicTrackVideosSection(database: _db, track: track)),
        // 署名（作品图谱 L5）：点演唱者 / 艺人进人物聚合页；没有署名数据时不渲染。
        box(MusicTrackPeopleSection(database: _db, trackUid: track.trackUid)),
      ],
      aside: <Widget>[
        if (_listening.hasStats.value)
          MusicDetailListeningCard(watch: _listening),
        if (facts.isNotEmpty)
          MediaPosterFactList(
            heading: t.book_detail_info_heading,
            facts: facts,
          ),
        MediaLinksSection(
          embedded: true,
          remoteVideoSources: mediaLinkRemoteVideoSources(ref: ref),
          database: _db,
          self: (kind: MediaLinkKind.musicTrack, key: track.trackUid),
          onOpen: (MediaLinkEntry e) =>
              openMediaLinkEntry(context: context, ref: ref, entry: e),
          searchActionFor: (MediaLinkKind k) =>
              mediaLinkSearchAction(context: context, ref: ref, kind: k),
          // 「查找相关作品」：曲目 → 动画合集 / 游戏（本机刮削数据与声纹缓存）。
          onInfer: mediaLinkInferCallback(
            ref: ref,
            self: (kind: MediaLinkKind.musicTrack, key: track.trackUid),
          ),
        ),
      ],
    );
  }

  Widget _appearancesSection() => FutureBuilder<List<ThemeSongAppearance>>(
    future: _appearances,
    builder:
        (BuildContext context, AsyncSnapshot<List<ThemeSongAppearance>> s) {
          final List<ThemeSongAppearance> list =
              s.data ?? const <ThemeSongAppearance>[];
          if (list.isEmpty) return const SizedBox.shrink();
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              BookDetailSectionTitle(t.music_track_appears_in),
              for (int i = 0; i < list.length; i++)
                ThemeSongAppearanceTile(
                  key: ValueKey<String>('music-track-appearance-$i'),
                  appearance: list[i],
                  index: i,
                  count: list.length,
                  onOpenEpisode:
                      (({ThemeSongEpisode episode, int startMs}) e) =>
                          unawaited(
                            openThemeSongEpisode(
                              context: context,
                              db: _db,
                              episode: e.episode,
                              startMs: e.startMs,
                            ),
                          ),
                ),
            ],
          );
        },
  );

  Widget _versionsSection() => FutureBuilder<_TrackVersions>(
    future: _versions,
    builder: (BuildContext context, AsyncSnapshot<_TrackVersions> v) {
      final MusicScrapeMetaRow? meta = v.data?.meta;
      if (meta == null || meta.status != 'matched') {
        return const SizedBox.shrink();
      }
      return MusicTrackVersionsSection(
        meta: meta,
        localByRecording: v.data!.local,
        onOpenLocal: (MusicTrackRow other) => unawaited(
          Navigator.of(context).push<void>(
            adaptivePageRoute<void>(
              context: context,
              zoomFromCard: true,
              builder: (_) => MusicTrackDetailPage(trackUid: other.trackUid),
            ),
          ),
        ),
      );
    },
  );
}

/// 「出现在」的一行：视频标题 + 「第 1–12 集 OP」，下面一排集号，点一集从 OP 起点播。
/// 点整行 = 第一集。
class ThemeSongAppearanceTile extends StatelessWidget {
  const ThemeSongAppearanceTile({
    super.key,
    required this.appearance,
    required this.onOpenEpisode,
    this.index = 0,
    this.count = 1,
  });

  final ThemeSongAppearance appearance;
  final ValueChanged<({ThemeSongEpisode episode, int startMs})> onOpenEpisode;
  final int index;
  final int count;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return FushiPressScale(
      child: FushiGroupedListItem(
        index: index,
        count: count,
        onTap: () => onOpenEpisode(appearance.episodes.first),
        child: Padding(
          padding: EdgeInsets.only(bottom: tokens.spacing.gap / 2),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              FushiListItem(
                leading: const FushiListLeadingIcon(FushiIcons.video),
                title: Text(
                  appearance.videoTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(themeSongAppearanceLabel(appearance)),
              ),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: tokens.spacing.gap),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: <Widget>[
                    for (final ({ThemeSongEpisode episode, int startMs}) e
                        in appearance.episodes)
                      _EpisodeChip(
                        key: ValueKey<String>(
                          'music-appearance-episode-${e.episode.episodeNumber}',
                        ),
                        label: '${e.episode.episodeNumber}',
                        tooltip: t.music_theme_song_open_episode(
                          n: e.episode.episodeNumber,
                        ),
                        onTap: () => onOpenEpisode(e),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EpisodeChip extends StatelessWidget {
  const _EpisodeChip({
    super.key,
    required this.label,
    required this.tooltip,
    required this.onTap,
  });

  final String label;
  final String tooltip;
  final VoidCallback onTap;

  /// M3E 是 48 高的 tonal 胶囊；Apple 是系统实色标签（命中区照旧 48）。
  @override
  Widget build(BuildContext context) => FushiSkinSwitch(
    material: (BuildContext context) =>
        _buildMaterialChip(context, const StadiumBorder()),
    apple: (BuildContext context) => FushiTouchTargetPadding(
      minWidth: kMinInteractiveDimension,
      child: FushiActionChipControl(
        tooltip: tooltip,
        onPressed: onTap,
        label: Text(label),
      ),
    ),
  );

  Widget _buildMaterialChip(BuildContext context, ShapeBorder shape) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return FushiTooltip(
      message: tooltip,
      child: FushiHoverLift(
        scale: kMusicHoverLiftScale,
        builder: (BuildContext context, bool hovering) => FushiPressScale(
          child: Material(
            color: cs.secondaryContainer,
            shape: shape,
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              customBorder: shape,
              onTap: onTap,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                child: Center(
                  widthFactor: 1,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Text(
                      label,
                      style: TextStyle(color: cs.onSecondaryContainer),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 有没听完的断点（「播放」会接着放）时平铺的两个动作：这一次从头放（断点留着，真放
/// 起来后被新位置覆盖）/ 清掉断点。只看这一首的断点改动（[MusicResumePointsWatch]），
/// 设置里切续播模式时跟着重建。
class _TrackResumeActions extends ConsumerStatefulWidget {
  const _TrackResumeActions({
    super.key,
    required this.track,
    required this.album,
    required this.coverTrackPath,
  });

  final MusicTrackRow track;
  final MusicAlbumRow? album;

  /// 专辑选定的内嵌封面曲目的路径（播放项封面，见 [musicPlayItemOf]）。
  final String? coverTrackPath;

  @override
  ConsumerState<_TrackResumeActions> createState() =>
      _TrackResumeActionsState();
}

class _TrackResumeActionsState extends ConsumerState<_TrackResumeActions>
    with StateResourceScope<_TrackResumeActions> {
  late final MusicSession session = ref.read(musicHostProvider).musicSession;
  late final MusicResumePointsWatch _resume;

  @override
  void initState() {
    super.initState();
    _resume = session.watchResumePoints(<String>[widget.track.trackUid]);
    // 先登记 dispose、后挂监听：撤销逆序 = 先摘监听、再 dispose。
    onTeardown(_resume.dispose);
    listenTo(_resume, _onResumeChanged);
  }

  @override
  void didUpdateWidget(_TrackResumeActions oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.track.trackUid != widget.track.trackUid) {
      _resume.watch(<String>[widget.track.trackUid]);
    }
  }

  void _onResumeChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final MusicTrackRow track = widget.track;
    final MusicAlbumRow? album = widget.album;
    final Duration? resume = musicTrackResumeOf(
      track,
      _resume[track.trackUid],
      watchMusicResumeMode(ref),
    );
    if (resume == null) return const SizedBox.shrink();
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return FushiStaggeredEntrance(
      index: 0,
      child: Padding(
        padding: EdgeInsets.only(top: tokens.spacing.gap),
        child: Wrap(
          spacing: tokens.spacing.gap,
          runSpacing: tokens.spacing.gap,
          children: <Widget>[
            FushiPressScale(
              child: FushiFilledButton.tonalIcon(
                size: FushiButtonSize.m,
                key: const ValueKey<String>('music_track_play_from_start'),
                onPressed: () {
                  unawaited(
                    session.engine.playQueue(
                      <MusicPlayItem>[
                        musicPlayItemOf(
                          track,
                          album: album,
                          trackPathOf: (_) => widget.coverTrackPath,
                        ),
                      ],
                      context: MusicQueueContext.mixed,
                      resume: false,
                    ),
                  );
                  openMusicPlayerIfPreferred(context);
                },
                icon: const FushiIcon(FushiIcons.restart),
                label: Text(t.music_action_play_from_start),
              ),
            ),
            FushiPressScale(
              child: FushiFilledButton.tonalIcon(
                size: FushiButtonSize.m,
                key: const ValueKey<String>('music_track_clear_resume_point'),
                onPressed: () =>
                    unawaited(session.clearResumePoint(track.trackUid)),
                icon: const FushiIcon(FushiIcons.close),
                label: Text(t.music_action_clear_resume_point),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
