/// 本地 MV 后台自动匹配：音乐来源扫完后，把曲库里还没有 MV 的本机曲目和它们附近的视频
/// （同目录 / MV 目录 / 附近蓝光盘的流），以及同一个下载发布里的特典 / 原盘流（整理后
/// 与 CD 不在一棵目录树里，见 `music_release_videos.dart`）做声纹对齐，过门的自动绑定，
/// 歌词页就能直接放。
///
/// 省的是重复劳动，不是判据：
/// - **按目录收一次候选**：同目录的歌共用一份候选清单（后台 isolate 里列目录 + stat）；
/// - **视频只解码一次**：视频音轨声纹落库（`music_video_prints`，文件大小 / 修改时刻变了才
///   重算），一张盘十首歌只解码一遍，重启也不再解码；
/// - **一对只对一次**：（歌, 视频版本）对过就记（`music_video_match_checks`），没对上也记，
///   文件不变下次直接跳过——所以没有 MV 的 B 面曲不会每次扫描都再对一遍；
/// - **目录没变就不再配对**：候选文件与要找的歌都和上次看完时一样的目录整个跳过，连对齐
///   记录都不读（[_FinishedDir]，只在内存里，重启后第一轮照常看一遍）。
///
/// 读库、列目录、算配对都在后台 isolate（「曲目 × 候选」是几万对），本 isolate 只收到
/// 要对齐的那几对。
///
/// 已有绑定的曲目不找（用户确认过的、在线的、本机文件还在的）；只有本地绑定的文件都已
/// 不在时才重新找。歌词页本身不触发任何解码，只读绑定。手动「找本地 MV」照旧强制重对。
library;

import 'dart:async';
import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_log.dart' show engineLog;
import 'package:fushi_engine/media/media_extensions.dart' show isVideoMediaPath;
import 'package:fushi_engine/media/music/metadata/music_release_videos.dart';
import 'package:fushi_engine/media/music/metadata/music_video_match.dart'
    show MusicVideoKind;
import 'package:fushi_engine/media/music/metadata/music_video_service.dart';
import 'package:fushi_engine/media/music/music_track_path.dart'
    show isMusicLocalFilePath;
import 'package:path/path.dart' as p;

bool _listEquals<T>(List<T> a, List<T> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// 按目录收候选（真 app 在后台 isolate 里跑 [collectMusicVideoFilesNear]；测试注入替身）。
/// 键是曲目目录，值是这个目录所属下载发布里的候选（[musicReleaseVideosForDir]，可空）。
typedef MusicVideoNearbyCollector =
    Future<Map<String, MusicVideoNearbyFiles>> Function(
      Map<String, List<MusicReleaseVideoCandidate>> dirs,
    );

Future<Map<String, MusicVideoNearbyFiles>> _collectInBackground(
  Map<String, List<MusicReleaseVideoCandidate>> dirs,
) => runIsolateWithRoots(
  () => <String, MusicVideoNearbyFiles>{
    for (final MapEntry<String, List<MusicReleaseVideoCandidate>> d
        in dirs.entries)
      d.key: collectMusicVideoFilesNear(d.key, release: d.value),
  },
);

/// 一首还没有 MV 的本机曲目，和拿来挑候选的标签。
typedef _WantedTrack = ({String uid, String title, String? artist});

/// 一个曲目目录这一轮要看的东西。
typedef _WantedDir = ({
  List<_WantedTrack> tracks,
  List<MusicReleaseVideoCandidate> release,
});

/// 一个看完了的目录：候选里没有还要对的。下一轮两样都没变就跳过。
typedef _FinishedDir = ({
  MusicVideoNearbyFiles files,
  List<_WantedTrack> tracks,
});

/// 要对齐的一首歌与它的候选视频（按次序，对上一个就停）。
typedef _TrackPairs = ({String uid, List<MusicVideoFileStamp> videos});

/// 本库还没有 MV 的本机曲目，按目录分组，连同各目录所属下载发布里的候选。
Future<Map<String, _WantedDir>> _wantedDirsInBackground(
  FushiSharedConnection connection,
) => runIsolateWithRoots(() async {
  final FushiDatabase db = await connection.open();
  try {
    final Map<String, List<MusicVideoRow>> bound = await db
        .musicVideosByTrack();
    final Map<String, List<_WantedTrack>> byDir =
        <String, List<_WantedTrack>>{};
    for (final MusicTrackRow t in await db.listMusicTracks()) {
      if (!musicTrackWantsAutoVideoMatch(t)) continue;
      final List<MusicVideoRow>? rows = bound[t.trackUid];
      if (rows != null && musicVideoBindingsSatisfied(rows)) continue;
      (byDir[p.dirname(rootRegistry.localPathOrEmpty(t.path))] ??=
              <_WantedTrack>[])
          .add((uid: t.trackUid, title: t.title, artist: t.artistCredit));
    }
    if (byDir.isEmpty) return const <String, _WantedDir>{};
    final List<MusicRelease> releases = await loadMusicReleases(db);
    return <String, _WantedDir>{
      for (final MapEntry<String, List<_WantedTrack>> e in byDir.entries)
        e.key: (
          tracks: e.value,
          release: musicReleaseVideosForDir(e.key, releases),
        ),
    };
  } finally {
    await db.close();
  }
}, debugName: 'music-mv-wanted');

/// [dirs] 里还没对过的（歌, 视频版本），按目录、曲目次序；没有要对的歌不在里面。
/// 连同对过、但文件已经不在的视频行编号（[near] 是这一轮列到的全部文件，不用再查）。
Future<({Map<String, List<_TrackPairs>> pairs, List<int> gone})>
_pairsInBackground(
  FushiSharedConnection connection,
  Map<String, _FinishedDir> dirs,
  List<MusicVideoNearbyFiles> near,
) => runIsolateWithRoots(() async {
  final FushiDatabase db = await connection.open();
  try {
    // 同一个视频是整个目录（往往好几个目录）每首歌的候选：路径换算、认版本只做一次。
    final Map<String, StoredPath> stored = <String, StoredPath>{
      for (final MusicVideoNearbyFiles files in near)
        for (final MusicVideoFileStamp video in files.all)
          video.path: rootRegistry.toStored(video.path),
    };
    final Map<StoredPath, MusicVideoCheckedFile> known = await db
        .musicVideoCheckedFiles(<StoredPath>{
          for (final _FinishedDir d in dirs.values)
            for (final MusicVideoFileStamp video in d.files.all)
              stored[video.path]!,
        });
    final Map<MusicVideoFileStamp, Set<String>> checked =
        <MusicVideoFileStamp, Set<String>>{};
    Set<String> checkedTracksOf(MusicVideoFileStamp video) =>
        checked[video] ??= switch (known[stored[video.path]!]) {
          final MusicVideoCheckedFile f
              when f.fileSizeBytes == video.size &&
                  f.fileModifiedAt == video.mtimeMs =>
            f.trackUids,
          _ => const <String>{},
        };
    final Map<String, List<_TrackPairs>> pairs = <String, List<_TrackPairs>>{
      for (final MapEntry<String, _FinishedDir> d in dirs.entries)
        d.key: <_TrackPairs>[
          for (final _WantedTrack t in d.value.tracks)
            if (musicVideoPairsToCheck(
                  d.value.files,
                  trackUid: t.uid,
                  title: t.title,
                  artist: t.artist,
                  checkedTracksOf: checkedTracksOf,
                )
                case final List<MusicVideoFileStamp> videos
                when videos.isNotEmpty)
              (uid: t.uid, videos: videos),
        ],
    };
    return (
      pairs: pairs,
      gone: <int>[
        for (final ({int id, StoredPath path, bool hasLiveTrack}) f
            in await db.musicVideoMatchFilesNotIn(stored.values.toSet()))
          if (_isGone(f.path, hasLiveTrack: f.hasLiveTrack)) f.id,
      ],
    );
  } finally {
    await db.close();
  }
}, debugName: 'music-mv-pairs');

/// 记过配对的视频文件是不是真的没了（改名 / 移走 / 删除）。所在目录也不在时可能只是盘没
/// 插上：还有在库曲目和它对过就留着，否则插回来又要全部重对。
bool _isGone(StoredPath path, {required bool hasLiveTrack}) {
  final String local = rootRegistry.localPathOrEmpty(path);
  if (local.isEmpty) return !hasLiveTrack;
  if (File(local).existsSync()) return false;
  return !hasLiveTrack || Directory(p.dirname(local)).existsSync();
}

/// 这首曲目参不参加后台匹配：本机文件、本身不是视频。纯函数。
bool musicTrackWantsAutoVideoMatch(MusicTrackRow track) =>
    track.deletedAt == null &&
    isMusicLocalFilePath(rootRegistry.localPathOrEmpty(track.path)) &&
    !isVideoMediaPath(rootRegistry.localPathOrEmpty(track.path));

/// 已有的绑定还算不算数（算数就不再自动找）：用户确认过的、非本地的（在线 / 动画集）都
/// 算；本地绑定只在文件还在时算。
bool musicVideoBindingsSatisfied(List<MusicVideoRow> rows) => rows.any(
  (MusicVideoRow r) =>
      r.isUserBound ||
      r.kind != MusicVideoKind.local ||
      File(r.ref).existsSync(),
);

/// 后台自动匹配（纯 Dart 引擎实现）：同一时刻只跑一轮（对齐本身经识别器串行）；
/// 跑的时候再来的请求合并成「跑完再看一遍」。
class EngineMusicVideoAutoMatcher {
  EngineMusicVideoAutoMatcher({
    required FushiDatabase? Function() database,
    required bool Function() enabled,
    MusicVideoService Function(FushiDatabase db)? service,
    MusicVideoNearbyCollector? collect,
    void Function()? onChanged,
  }) : _database = database,
       _enabled = enabled,
       _service =
           service ?? ((FushiDatabase db) => MusicVideoService(database: db)),
       _collect = collect ?? _collectInBackground,
       _onChanged = onChanged;

  final FushiDatabase? Function() _database;
  final bool Function() _enabled;
  final MusicVideoService Function(FushiDatabase db) _service;
  final MusicVideoNearbyCollector _collect;
  final void Function()? _onChanged;

  /// 上次看完的目录，只对 [_finishedOf] 这一个库有效。
  final Map<String, _FinishedDir> _finished = <String, _FinishedDir>{};
  FushiDatabase? _finishedOf;

  /// [_finishedOf] 开库以来有没有清过一次「对过、但文件已不在」的视频行；之后只有哪个目录
  /// 列到的东西变了才再清。
  bool _swept = false;

  bool _running = false;
  bool _again = false;
  int _boundThisRun = 0;

  bool get isRunning => _running;

  /// 本轮新绑定的曲目数。
  int get boundThisRun => _boundThisRun;

  /// 请求一轮匹配（音乐来源扫描完 / 打开「有 MV 时背景放 MV」）。
  Future<void> schedule() async {
    if (!_enabled()) return;
    if (_running) {
      _again = true;
      return;
    }
    _running = true;
    _boundThisRun = 0;
    _onChanged?.call();
    try {
      do {
        _again = false;
        await _runOnce();
      } while (_again && _enabled());
    } on Object catch (e, st) {
      engineLog.log('MusicVideoAutoMatcher', e, st);
    } finally {
      _running = false;
      _onChanged?.call();
    }
  }

  /// 一轮绑定在**开轮时的那一个库**上（与响度扫描同一做法，BUG-5387）：换库 / 关库时
  /// 被取消，对到一半的那对不再等，旧库读出的曲目不会写进换上来的新库。
  Future<void> _runOnce() async {
    final FushiDatabase? db = _database();
    if (db == null) return;
    try {
      await db.runBackgroundWork<void>(
        'music.videoAutoMatch',
        (DatabaseWorkToken work) => _runOnceOn(db, work),
      );
    } on DatabaseWorkCancelledException {
      // 库要关了：没对的配对仍缺 match_check，下次开库启动那一轮再对。
      _again = false;
    }
  }

  Future<void> _runOnceOn(FushiDatabase db, DatabaseWorkToken work) async {
    if (!identical(_finishedOf, db)) {
      _finished.clear();
      _finishedOf = db;
      _swept = false;
    }
    final Map<String, _WantedDir> wanted = await _wantedDirsInBackground(
      await db.backgroundConnection(),
    );
    _finished.removeWhere((String dir, _) => !wanted.containsKey(dir));
    if (wanted.isEmpty && _swept) return;
    final Map<String, MusicVideoNearbyFiles> near = wanted.isEmpty
        ? const <String, MusicVideoNearbyFiles>{}
        : await _collect(<String, List<MusicReleaseVideoCandidate>>{
            for (final MapEntry<String, _WantedDir> d in wanted.entries)
              d.key: d.value.release,
          });
    final Map<String, _FinishedDir> changed = <String, _FinishedDir>{};
    for (final MapEntry<String, _WantedDir> d in wanted.entries) {
      final MusicVideoNearbyFiles? files = near[d.key];
      // 没有候选也算一种状态：上次列到的视频被删光了，对过的记录要跟着回收。
      if (files == null) continue;
      final _FinishedDir? last = _finished[d.key];
      if (last != null &&
          _listEquals(last.tracks, d.value.tracks) &&
          last.files.sameAs(files)) {
        continue;
      }
      changed[d.key] = (files: files, tracks: d.value.tracks);
    }
    if (changed.isEmpty && _swept) return;
    work.throwIfCancelled();
    final ({Map<String, List<_TrackPairs>> pairs, List<int> gone}) found =
        await _pairsInBackground(
          await db.backgroundConnection(),
          changed,
          near.values.toList(),
        );
    if (found.gone.isNotEmpty) await db.pruneMusicVideoMatchFiles(found.gone);
    _swept = true;
    final MusicVideoService service = _service(db);
    for (final MapEntry<String, _FinishedDir> dir in changed.entries) {
      final Set<String> bound = <String>{};
      bool complete = true;
      for (final _TrackPairs t in found.pairs[dir.key]!) {
        if (!_enabled()) return;
        final MusicTrackRow? track = await db.getMusicTrack(t.uid);
        // 前面的歌对了很久：这期间被移除、或被手动绑好的不再找。
        if (track == null ||
            track.deletedAt != null ||
            musicVideoBindingsSatisfied(await db.listMusicVideos(t.uid))) {
          complete = false;
          continue;
        }
        for (final MusicVideoFileStamp video in t.videos) {
          if (!_enabled()) return;
          work.throwIfCancelled();
          final bool? aligned = await _alignPair(service, track, video, work);
          if (aligned == null) complete = false;
          if (aligned ?? false) {
            _boundThisRun++;
            bound.add(t.uid);
            _onChanged?.call();
            break;
          }
        }
      }
      if (complete) {
        _finished[dir.key] = (
          files: dir.value.files,
          tracks: <_WantedTrack>[
            for (final _WantedTrack t in dir.value.tracks)
              if (!bound.contains(t.uid)) t,
          ],
        );
      }
    }
  }

  /// 对一对（歌, 视频）。一对出错只影响这一对：记日志、不记「已对过」（下一轮再试），
  /// 本轮接着对后面的——不能让一个读不了的文件把整轮、以及之后每一轮都挡在同一处。
  /// 起止各记一条诊断（带耗时），卡住时能从诊断环看出卡在哪一对。返回绑上了没有；出错
  /// 为 null。
  Future<bool?> _alignPair(
    MusicVideoService service,
    MusicTrackRow track,
    MusicVideoFileStamp video,
    DatabaseWorkToken work,
  ) async {
    final Stopwatch watch = Stopwatch()..start();
    engineLog.logDiagnostic(
      'MusicVideoAutoMatcher',
      'align start: ${rootRegistry.localPathOrEmpty(track.path)} <-> ${video.path}',
    );
    try {
      final bool bound = (await work.guard(
        service.alignLocal(track, video),
      )).bound;
      engineLog.logDiagnostic(
        'MusicVideoAutoMatcher',
        'align done in ${watch.elapsedMilliseconds} ms (bound=$bound): '
            '${rootRegistry.localPathOrEmpty(track.path)} <-> ${video.path}',
      );
      return bound;
    } on DatabaseWorkCancelledException {
      rethrow;
    } on Object catch (e, st) {
      engineLog.log(
        'MusicVideoAutoMatcher.align',
        'Failed after ${watch.elapsedMilliseconds} ms: '
            '${rootRegistry.localPathOrEmpty(track.path)} <-> ${video.path}: $e',
        st,
      );
      return null;
    }
  }
}

/// 一首歌这一轮还要对齐的候选（纯函数）：[musicVideoCandidatesFor] 的候选里去掉「这个
/// 视频版本已经对过」的。
List<MusicVideoFileStamp> musicVideoPairsToCheck(
  MusicVideoNearbyFiles files, {
  required String trackUid,
  required String title,
  required String? artist,
  required Set<String> Function(MusicVideoFileStamp video) checkedTracksOf,
}) => <MusicVideoFileStamp>[
  for (final ({MusicVideoFileStamp file, double score}) c
      in musicVideoCandidatesFor(files, title: title, artist: artist))
    if (!checkedTracksOf(c.file).contains(trackUid)) c.file,
];
