/// 音乐库曲目 / 专辑 / 来源 → 「生成日语字幕」的目标（[AppVideoSubtitleTarget]）。
///
/// 与视频同一个服务、同一条管线、同一个面板（`AppVideoSubtitleService` /
/// `VideoSubtitlePipeline` / `showVideoSubtitleGenerateSheet`），只把产物落点换成
/// [MusicAsrSubtitleSink]。因此与视频生成共用「进程内同一时刻只跑一个任务」（识别占满
/// GPU / CPU），整张专辑批量时视频页会看到「已有任务在跑」。
///
/// 解析规则：
/// - 按**文件**去重成「集」：CUE 整轨多曲共用一个音频文件，只转写一次，登记时再按曲目
///   区间切（[MusicAsrTrackSlot]）；
/// - 曲库表里不是本机文件的曲目（网络音乐来源的 sftp / http 条目等）→ 不可处理（remote）；
///   文件不在 → missingFile。不在曲库表里的曲目走 [MusicSubtitleTargets.forRemoteTracks]：
///   歌词页对**正在播放的在线音源插件曲目**、媒体服务器（Jellyfin / Subsonic）曲目的单曲 /
///   专辑入口，调用方先把音频取到本机（`MusicPluginAsrAudioStager`），这里按那份副本建目标、
///   登记到那首的 uid（服务器曲目即 `musicServerTrackUid`，从服务器页与音乐库播都认）；
/// - 批量（专辑 / 来源）时已有生成字幕（`asr` 行）的曲目跳过，整个文件的曲目都有了就不
///   排这个文件；文件已转写导出过、只是还有曲目没登记的，管线跳过转写、由落点直接用已有
///   导出补登（[AppSubtitleOutputSink.registersSkippedExisting]）；单曲入口总是重新生成
///   （覆盖）；面板按曲目计数（[AppVideoSubtitleTarget.trackCounts]）；
/// - 作品上下文（专名表的键）：专辑 `album:<albumUid>`，同一张广播剧 CD 各轨共用一张表。
library;

import 'dart:io';

import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_glossary.dart'
    show SubtitleWorkContext;
import 'package:fushi_engine/media/video/video_local_files.dart'
    show isLocalVideoFilePath;
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/music/asr/music_asr_subtitle_sink.dart';
import 'package:fushi/src/media/music/lyrics/music_lyrics_service.dart';
import 'package:fushi/src/media/music/music_output_backend.dart'
    show MusicPlayItem;
import 'package:fushi/src/media/music/plugin_client/music_plugins.dart'
    show parseMusicPluginTrackPath;
import 'package:fushi/src/media/video/subtitle/app_video_subtitle_types.dart';
import 'package:fushi/src/storage/app_paths.dart';

/// 一首不在曲库表里的曲目的转写输入：播放项身份 + 本机音频（[staged] = 取到本机的副本，
/// 登记完删）。
typedef MusicRemoteAsrTrack = ({MusicPlayItem item, File audio, bool staged});

/// 纯函数：这首曲目是不是本机能转写的文件（插件 URI / 服务器流 / 相对路径都不是）。
bool isMusicTrackLocallyTranscribable(String path) =>
    parseMusicPluginTrackPath(path) == null && isLocalVideoFilePath(path);

/// 解析批量目标时一次并发问几个文件在不在。
const int _kExistsBatch = 16;

class MusicSubtitleTargets {
  MusicSubtitleTargets({
    required this.database,
    required this.lyrics,
    Future<Directory> Function()? outRoot,
    Future<bool> Function(String path)? fileExists,
  }) : _outRoot =
           outRoot ??
           (() async => musicSubtitleOutRootUnder(
             await AppPaths.supportRootDirectory(),
           )),
       _fileExists = fileExists ?? ((String path) => File(path).exists());

  final FushiDatabase database;
  final MusicLyricsService lyrics;
  final Future<Directory> Function() _outRoot;
  final Future<bool> Function(String path) _fileExists;

  /// 单曲（歌词页 / 曲目详情页）：总是重新生成。
  Future<AppVideoSubtitleTarget> forTrack(String trackUid) async {
    final MusicTrackRow? row =
        await (database.select(database.musicTracks)
              ..where(($MusicTracksTable t) => t.trackUid.equals(trackUid)))
            .getSingleOrNull();
    if (row == null || row.deletedAt != null) {
      throw AppVideoSubtitleTargetNotFound('track $trackUid');
    }
    final MusicAlbumRow? album = await _album(row.albumUid);
    final String key = 'music:track:$trackUid';
    return _build(
      rows: <MusicTrackRow>[row],
      title: row.title,
      key: key,
      batch: false,
      work: _work(album, fallbackTitle: row.title, fallbackKey: trackUid),
      // 专辑 / 来源上记过的选择（如整个来源都是广播、关了人声分离）单曲也沿用。
      settingScopes: <String>[
        key,
        if (row.albumUid case final String albumUid) 'music:album:$albumUid',
        if (row.sourceId case final int sourceId) 'music:source:$sourceId',
      ],
    );
  }

  /// 在线音源插件曲目（歌词页对当前曲目）：插件曲目不进曲库表，身份与元数据取自播放项；
  /// [audio] 是已取到本机的音频副本（`MusicPluginAsrAudioStager.stage`），转写它、产物
  /// 登记成 [item] 的 `asr` 歌词行，登记完删掉副本。总是重新生成（与 [forTrack] 同）。
  Future<AppVideoSubtitleTarget> forPluginTrack(
    MusicPlayItem item,
    File audio,
  ) => forRemoteTracks(
    tracks: <MusicRemoteAsrTrack>[(item: item, audio: audio, staged: true)],
    title: item.title,
    key: 'music:track:${item.trackUid}',
  );

  /// 不在曲库表里的曲目（插件曲目、媒体服务器曲目）：身份与元数据取自播放项，每首的音频已在
  /// 本机（[MusicRemoteAsrTrack.audio]：取到本机的副本 staged = true，登记完删；离线副本
  /// staged = false，不删）。产物登记成各自 `item.trackUid` 的 `asr` 歌词行。
  ///
  /// 单曲（一首）总是重新生成；多首（服务器专辑批量）按专辑建作品上下文、面板按批量显示，
  /// 已有生成字幕的曲目由调用方在取音频前就滤掉（[MusicLyricsService.tracksWithGenerated]）。
  Future<AppVideoSubtitleTarget> forRemoteTracks({
    required List<MusicRemoteAsrTrack> tracks,
    required String title,
    required String key,
    List<AppVideoSubtitleUnavailable> unavailable =
        const <AppVideoSubtitleUnavailable>[],
    int skipped = 0,
  }) async {
    final MusicPlayItem? first = tracks.isEmpty ? null : tracks.first.item;
    final String? albumUid = first?.albumUid;
    final bool batch = tracks.length > 1 || skipped > 0;
    final String albumScope = 'music:album:$albumUid';
    return AppVideoSubtitleTarget(
      title: title,
      work: albumUid == null || first == null
          ? SubtitleWorkContext(
              workKey: 'music-track:${first?.trackUid ?? key}',
              title: title,
            )
          : SubtitleWorkContext(
              workKey: 'album:$albumUid',
              title: first.album ?? title,
            ),
      episodes: <AppVideoSubtitleEpisode>[
        for (final MusicRemoteAsrTrack t in tracks)
          AppVideoSubtitleEpisode(videoPath: t.audio.path, title: t.item.title),
      ],
      unavailable: unavailable,
      trackCounts: (pending: tracks.length, skipped: skipped),
      sink: MusicAsrSubtitleSink(
        outRoot: await _outRoot(),
        lyrics: lyrics,
        slotsByPath: <String, List<MusicAsrTrackSlot>>{
          for (final MusicRemoteAsrTrack t in tracks)
            t.audio.path: <MusicAsrTrackSlot>[
              MusicAsrTrackSlot(trackUid: t.item.trackUid),
            ],
        },
        stagedAudio: <String>{
          for (final MusicRemoteAsrTrack t in tracks)
            if (t.staged) t.audio.path,
        },
      ),
      wholeSeason: batch,
      key: key,
      settingScopes: <String>[
        key,
        if (albumUid != null && albumScope != key) albumScope,
      ],
    );
  }

  /// 整张专辑（专辑页「为本专辑生成字幕」）。
  Future<AppVideoSubtitleTarget> forAlbum(String albumUid) async {
    final MusicAlbumRow? album = await _album(albumUid);
    if (album == null) throw AppVideoSubtitleTargetNotFound('album $albumUid');
    final List<MusicTrackRow> rows =
        await (database.select(database.musicTracks)
              ..where(
                ($MusicTracksTable t) =>
                    t.albumUid.equals(albumUid) & t.deletedAt.isNull(),
              )
              ..orderBy(<OrderClauseGenerator<$MusicTracksTable>>[
                ($MusicTracksTable t) => OrderingTerm.asc(t.discNo),
                ($MusicTracksTable t) => OrderingTerm.asc(t.trackNo),
                ($MusicTracksTable t) => OrderingTerm.asc(t.path),
              ]))
            .get();
    return _build(
      rows: rows,
      title: album.title,
      key: 'music:album:$albumUid',
      batch: true,
      work: _work(album, fallbackTitle: album.title, fallbackKey: albumUid),
    );
  }

  /// 任意一批曲目（多选 / 歌单），按 [trackUids] 的次序；已有生成字幕的跳过。不在曲库表里的
  /// 已软删曲目不排。[remote] 是同一批里已取到本机的服务器曲目，[unavailable] 是这批里没法
  /// 批量转写的远程曲目，[skipped] 是调用方取音频前就滤掉的已生成曲目数。
  ///
  /// 作品上下文（专名表）：整批同属一张专辑时用那张专辑的，否则按 [key] 单独一份。
  Future<AppVideoSubtitleTarget> forTracks({
    required List<String> trackUids,
    required String title,
    required String key,
    List<MusicRemoteAsrTrack> remote = const <MusicRemoteAsrTrack>[],
    List<AppVideoSubtitleUnavailable> unavailable =
        const <AppVideoSubtitleUnavailable>[],
    int skipped = 0,
  }) async {
    final Map<String, MusicTrackRow> byUid = await database
        .listMusicTracksByUid(trackUids.toSet());
    final List<MusicTrackRow> rows = <MusicTrackRow>[
      for (final String uid in <String>{...trackUids})
        if (byUid[uid] case final MusicTrackRow row when row.deletedAt == null)
          row,
    ];
    final Set<String?> albums = <String?>{
      for (final MusicTrackRow r in rows) r.albumUid,
      for (final MusicRemoteAsrTrack r in remote) r.item.albumUid,
    };
    final String? onlyAlbum = albums.length == 1 ? albums.single : null;
    final MusicAlbumRow? album = await _album(onlyAlbum);
    return _build(
      rows: rows,
      title: title,
      key: key,
      batch: true,
      work: album == null
          ? SubtitleWorkContext(workKey: key, title: title)
          : _work(album, fallbackTitle: title, fallbackKey: key),
      settingScopes: <String>[
        key,
        if (onlyAlbum != null) 'music:album:$onlyAlbum',
      ],
      remote: remote,
      remoteUnavailable: unavailable,
      remoteSkipped: skipped,
    );
  }

  /// 整个音乐来源（来源页「为此来源生成字幕」）。
  Future<AppVideoSubtitleTarget> forSource(int sourceId, String title) async {
    final List<MusicTrackRow> rows =
        await (database.select(database.musicTracks)
              ..where(
                ($MusicTracksTable t) =>
                    t.sourceId.equals(sourceId) & t.deletedAt.isNull(),
              )
              ..orderBy(<OrderClauseGenerator<$MusicTracksTable>>[
                ($MusicTracksTable t) => OrderingTerm.asc(t.path),
              ]))
            .get();
    return _build(
      rows: rows,
      title: title,
      key: 'music:source:$sourceId',
      batch: true,
      work: SubtitleWorkContext(
        workKey: 'music-source:$sourceId',
        title: title,
      ),
    );
  }

  Future<MusicAlbumRow?> _album(String? albumUid) async => albumUid == null
      ? null
      : await (database.select(database.musicAlbums)
              ..where(($MusicAlbumsTable a) => a.albumUid.equals(albumUid)))
            .getSingleOrNull();

  SubtitleWorkContext _work(
    MusicAlbumRow? album, {
    required String fallbackTitle,
    required String fallbackKey,
  }) => album == null
      ? SubtitleWorkContext(
          workKey: 'music-track:$fallbackKey',
          title: fallbackTitle,
        )
      : SubtitleWorkContext(
          workKey: 'album:${album.albumUid}',
          title: album.title,
        );

  Future<AppVideoSubtitleTarget> _build({
    required List<MusicTrackRow> rows,
    required String title,
    required String key,
    required bool batch,
    required SubtitleWorkContext work,
    List<String>? settingScopes,
    List<MusicRemoteAsrTrack> remote = const <MusicRemoteAsrTrack>[],
    List<AppVideoSubtitleUnavailable> remoteUnavailable =
        const <AppVideoSubtitleUnavailable>[],
    int remoteSkipped = 0,
  }) async {
    final Set<String> done = batch
        ? await lyrics.tracksWithGenerated(<String>[
            for (final MusicTrackRow r in rows) r.trackUid,
          ])
        : const <String>{};
    final Map<String, List<MusicTrackRow>> byPath =
        <String, List<MusicTrackRow>>{};
    for (final MusicTrackRow r in rows) {
      byPath
          .putIfAbsent(
            rootRegistry.localPathOrEmpty(r.path),
            () => <MusicTrackRow>[],
          )
          .add(r);
    }
    final List<AppVideoSubtitleEpisode> episodes = <AppVideoSubtitleEpisode>[];
    final List<AppVideoSubtitleUnavailable> unavailable =
        <AppVideoSubtitleUnavailable>[];
    final Map<String, List<MusicAsrTrackSlot>> slots =
        <String, List<MusicAsrTrackSlot>>{};
    // 存在性 async 判（音乐常在网络盘上，BUG-3756 同理），整个来源几千个文件时逐个等
    // 太慢：按批并发问，结果按路径取。
    final List<String> probe = <String>[
      for (final MapEntry<String, List<MusicTrackRow>> e in byPath.entries)
        if (isMusicTrackLocallyTranscribable(e.key) &&
            e.value.any((MusicTrackRow r) => !done.contains(r.trackUid)))
          e.key,
    ];
    final Set<String> present = <String>{};
    for (int i = 0; i < probe.length; i += _kExistsBatch) {
      final List<String> batch = probe.sublist(
        i,
        i + _kExistsBatch > probe.length ? probe.length : i + _kExistsBatch,
      );
      final List<bool> ok = await Future.wait(<Future<bool>>[
        for (final String path in batch) _fileExists(path),
      ]);
      for (int j = 0; j < batch.length; j++) {
        if (ok[j]) present.add(batch[j]);
      }
    }
    for (final MapEntry<String, List<MusicTrackRow>> e in byPath.entries) {
      final String path = e.key;
      final List<MusicTrackRow> pending = <MusicTrackRow>[
        for (final MusicTrackRow r in e.value)
          if (!done.contains(r.trackUid)) r,
      ];
      if (pending.isEmpty) continue;
      // 一个文件多首（CUE 整轨）时这一集以文件名示人，单首用曲名。
      final String episodeTitle = e.value.length > 1
          ? p.basenameWithoutExtension(path)
          : e.value.single.title;
      if (!isMusicTrackLocallyTranscribable(path)) {
        unavailable.add(
          AppVideoSubtitleUnavailable(
            title: episodeTitle,
            reason: AppVideoSubtitleUnavailableReason.remote,
          ),
        );
        continue;
      }
      if (!present.contains(path)) {
        unavailable.add(
          AppVideoSubtitleUnavailable(
            title: episodeTitle,
            reason: AppVideoSubtitleUnavailableReason.missingFile,
          ),
        );
        continue;
      }
      episodes.add(
        AppVideoSubtitleEpisode(videoPath: path, title: episodeTitle),
      );
      slots[path] = <MusicAsrTrackSlot>[
        for (final MusicTrackRow r in pending)
          MusicAsrTrackSlot(
            trackUid: r.trackUid,
            cueStartMs: r.cueStartMs,
            cueEndMs: r.cueStartMs == null ? null : r.cueEndMs,
          ),
      ];
    }
    for (final MusicRemoteAsrTrack r in remote) {
      episodes.add(
        AppVideoSubtitleEpisode(videoPath: r.audio.path, title: r.item.title),
      );
      slots[r.audio.path] = <MusicAsrTrackSlot>[
        MusicAsrTrackSlot(trackUid: r.item.trackUid),
      ];
    }
    unavailable.addAll(remoteUnavailable);
    return AppVideoSubtitleTarget(
      title: title,
      work: work,
      episodes: episodes,
      unavailable: unavailable,
      trackCounts: (
        pending: <MusicAsrTrackSlot>[
          for (final List<MusicAsrTrackSlot> s in slots.values) ...s,
        ].length,
        skipped:
            remoteSkipped +
            <MusicTrackRow>[
              for (final MusicTrackRow r in rows)
                if (done.contains(r.trackUid)) r,
            ].length,
      ),
      sink: MusicAsrSubtitleSink(
        outRoot: await _outRoot(),
        lyrics: lyrics,
        slotsByPath: slots,
        stagedAudio: <String>{
          for (final MusicRemoteAsrTrack r in remote)
            if (r.staged) r.audio.path,
        },
      ),
      wholeSeason: batch,
      key: key,
      settingScopes: settingScopes,
    );
  }
}
