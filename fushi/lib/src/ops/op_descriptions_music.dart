import 'package:fushi_cli/fushi_cli.dart';

import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/src/media/music/music_output_backend.dart';
import 'package:fushi/src/media/source_library/source_library_removal.dart';
import 'package:fushi/src/ops/ctl_music_routes.dart';
import 'package:fushi/src/ops/op_database_restore.dart';
import 'package:fushi/src/ops/op_describe_kit.dart';

/// 音乐库：列表、刮削、手动指定录音、歌单、扫描根、播放遥控的操作描述（spec §4）。
///
/// 撤销由播放器和主库各自执行条件恢复：
/// - 播放遥控（续播 / 暂停 / 上一首 / 下一首 / 跳到第 N 首 / 换队列播放）= 执行前记下
///   队列、位置与播放状态，撤销时还原（换回原队列、跳回原曲、恢复播放 / 暂停）；之后
///   队列 / 曲目 / 播放状态被手动改过 = superseded；
/// - 加扫描根 = 移除刚加的那个根（连同它扫进来的曲目，磁盘文件不动）。
///
/// irreversible：
/// - 识别单曲 / 整库：覆盖识别结论，专辑身份与封面只补空、补上的值与原值无从区分，
///   还会把音频声纹发给 AcoustID（已指派 LLM 以外的第三方）；
/// - 取消整库识别：已识别的不回滚，停下的进度也恢复不了原状；
/// - 移除扫描根：曲目软删、来源行删除（与 library 域移除来源同一形态）；
/// - 重新扫描：按磁盘现状增删曲目，没有前态可写回。
List<OpDescription> describeMusicOps(
  OpDescribeKit kit, {
  MusicCtlPlayer Function()? player,
}) {
  return <OpDescription>[
    ..._describeLibraryOps(),
    ..._describeScrapeOps(kit),
    ..._describeSourceOps(kit),
    ..._describePlayerOps(
      kit,
      player ??
          () => EngineMusicCtlPlayer(kit.context.music.musicSession.engine),
    ),
  ];
}

const String _root = '/api/admin/music';
const String _player = '$_root/player';

const OpParam _searchParam = OpParam.string(
  'search',
  description: 'Keyword (title, artist, album; width / kana insensitive).',
);
const OpParam _limitParam = OpParam.integer(
  'limit',
  description: 'Max rows to return.',
);
const OpParam _trackUidParam = OpParam.string(
  'uid',
  description: 'Track uid from music.track.list.',
  required: true,
  inPath: true,
);

List<OpDescription> _describeLibraryOps() => <OpDescription>[
  OpDescription(
    id: 'music.album.list',
    method: 'GET',
    pattern: '$_root/albums',
    summary: 'List / search albums in the music library.',
    params: const <OpParam>[_searchParam, _limitParam],
  ),
  OpDescription(
    id: 'music.album.get',
    method: 'GET',
    pattern: '$_root/albums/:uid',
    summary: 'One album with its tracks in disc / track order.',
    params: const <OpParam>[
      OpParam.string(
        'uid',
        description: 'Album uid from music.album.list.',
        required: true,
        inPath: true,
      ),
    ],
  ),
  OpDescription(
    id: 'music.artist.list',
    method: 'GET',
    pattern: '$_root/artists',
    summary: 'List / search artists credited on library tracks.',
    params: const <OpParam>[_searchParam, _limitParam],
  ),
  OpDescription(
    id: 'music.track.list',
    method: 'GET',
    pattern: '$_root/tracks',
    summary: 'List / search tracks, optionally only one album or one artist.',
    params: const <OpParam>[
      _searchParam,
      OpParam.string('album', description: 'Album uid filter.'),
      OpParam.string('artist', description: 'Artist uid filter.'),
      _limitParam,
    ],
  ),
  OpDescription(
    id: 'music.track.get',
    method: 'GET',
    pattern: '$_root/tracks/:uid',
    summary:
        'One track with its identification (MusicBrainz match, method, '
        'confidence) and the candidate recordings to pick from.',
    params: const <OpParam>[_trackUidParam],
  ),
  OpDescription(
    id: 'music.playlist.list',
    method: 'GET',
    pattern: '$_root/playlists',
    summary:
        'List the local playlists in the order the app shows them, with the '
        'sort in use (change it with music.playlist.sort).',
  ),
];

List<OpDescription> _describeScrapeOps(OpDescribeKit kit) => <OpDescription>[
  OpDescription(
    id: 'music.track.scrape',
    method: 'POST',
    pattern: '$_root/tracks/:uid/scrape',
    summary:
        'Identify one track online (MusicBrainz; audio fingerprint goes to '
        'AcoustID) and overwrite its identification. Give recordingId to pin '
        'a specific recording (e.g. a candidate from music.track.get).',
    risk: OpRisk.irreversible,
    params: const <OpParam>[
      _trackUidParam,
      OpParam.string(
        'recordingId',
        description: 'MusicBrainz recording MBID to use instead of matching.',
      ),
    ],
  ),
  OpDescription(
    id: 'music.album.dlsite',
    method: 'POST',
    pattern: '$_root/albums/:uid/dlsite',
    summary:
        'Fetch (or refresh) DLsite work info for a voice / ASMR album, keyed '
        'by the DLsite work number (RJ...) found in the album title, catalog '
        'number or track folders: circle, voice actors, tags, DLsite rating, '
        'downloads; fills the album cover from DLsite when it has none. '
        'Adult (R-18) works mark the album NSFW (cover blurred under the '
        '"blur NSFW covers" setting) unless its NSFW flag was ever set or '
        'cleared before. Fails with 400 when no work number is found.',
    risk: OpRisk.irreversible,
    params: const <OpParam>[
      OpParam.string(
        'uid',
        description: 'Album uid from music.album.list.',
        required: true,
        inPath: true,
      ),
    ],
  ),
  OpDescription(
    id: 'music.scrape.status',
    method: 'GET',
    pattern: '$_root/scrape',
    summary: 'Progress / result of the latest whole-library identification.',
  ),
  OpDescription(
    id: 'music.scrape.start',
    method: 'POST',
    pattern: '$_root/scrape',
    summary:
        'Identify every track without a current identification, in the '
        'background (MusicBrainz 1 req/s; fingerprints go to AcoustID). '
        'First fetches DLsite work info for albums whose title / catalog '
        'number / folder carries a DLsite work number (RJ...) and have none '
        'yet. Returns taskId; progress via music.scrape.status.',
    risk: OpRisk.irreversible,
    longRunning: true,
    taskStatus: (String taskId) => _scrapeTaskStatus(kit, taskId),
  ),
  OpDescription(
    id: 'music.scrape.cancel',
    method: 'POST',
    pattern: '$_root/scrape/cancel',
    summary:
        'Stop the running whole-library identification after the current '
        'track (already identified tracks stay identified).',
    risk: OpRisk.irreversible,
  ),
];

Future<OpTaskStatus> _scrapeTaskStatus(OpDescribeKit kit, String taskId) async {
  final Object? raw = await kit.callRoute('GET', '$_root/scrape');
  final Map<Object?, Object?> job = raw is Map
      ? raw
      : const <Object?, Object?>{};
  if (job['id'] != taskId) {
    return OpTaskStatus(
      terminal: true,
      summary: 'task $taskId is no longer tracked',
      data: raw,
    );
  }
  final String status = '${job['status']}';
  final Object? report = job['report'];
  return OpTaskStatus(
    terminal: status != 'running',
    succeeded: status == 'done',
    summary: report is Map
        ? '$status: ${report['matched']}/${report['total']} matched'
        : '$status: ${job['done']}/${job['total']}',
    data: raw,
  );
}

List<OpDescription> _describeSourceOps(OpDescribeKit kit) => <OpDescription>[
  OpDescription(
    id: 'music.source.list',
    method: 'GET',
    pattern: '$_root/sources',
    summary: 'List music library folders (scan roots).',
  ),
  OpDescription(
    id: 'music.source.add',
    method: 'POST',
    pattern: '$_root/sources',
    summary:
        'Add a local folder to the music library and scan it (like "Add '
        'folder" on the music page). Undo removes the folder and its tracks '
        '(files on disk are kept).',
    risk: OpRisk.write,
    params: const <OpParam>[
      OpParam.readPath(
        'path',
        description: 'Absolute folder path.',
        required: true,
      ),
    ],
    undo: opCustomUndo(
      payloadOf: (CtlCall call, Map<String, Object?> before, Object? result) =>
          <String, Object?>{
            'added': result is Map && result['added'] == true,
            'id': result is Map ? result['id'] : null,
            'sourceStamp': result is Map ? result['sourceStamp'] : null,
          },
      describe: (Map<String, Object?> p) => 'music source ${p['id']}',
      ownedFields: _musicFolderFields,
      // 来源本来就在（added 不为真）：这次没有新建，没有可撤销的。
      affectedFields: opUndoFieldsWhen(
        (Map<String, Object?> p) => p['added'] == true,
        _musicFolderFields,
      ),
      restore: databaseRestore(kit, (
        FushiDatabase db,
        Map<String, Object?> payload,
        Set<String> ownedFields,
      ) async {
        if (!ownedFields.containsAll(_musicFolderFields)) {
          return const OpUndoOutcome.superseded();
        }
        final Object? id = payload['id'];
        if (id is! int) return const OpUndoOutcome.superseded();
        final MediaSourceRow? source = await db.getMediaSourceById(id);
        if (source == null ||
            SourceLibraryKind.tryParse(source.mediaKind) !=
                SourceLibraryKind.music ||
            !isLocalSourceTransport(source.transport) ||
            musicSourceStamp(source) != payload['sourceStamp']) {
          return const OpUndoOutcome.superseded();
        }
        await removeSourceLibrary(
          database: db,
          prefs: kit.context.preferences,
          sourceId: id,
        );
        return const OpUndoOutcome.done();
      }),
    ),
  ),
  OpDescription(
    id: 'music.source.remove',
    method: 'DELETE',
    pattern: '$_root/sources/:id',
    summary:
        'Remove a music library folder: its tracks leave the library (files '
        'on disk are kept).',
    risk: OpRisk.irreversible,
    params: const <OpParam>[
      OpParam.string(
        'id',
        description: 'Folder id from music.source.list.',
        required: true,
        inPath: true,
      ),
      OpParam.userGate(
        'confirm',
        description: 'User confirmed removing the folder.',
      ),
    ],
  ),
  OpDescription(
    id: 'music.scan',
    method: 'POST',
    pattern: '$_root/scan',
    summary:
        'Rescan music folders for new / changed / missing files (like '
        '"Rescan" on the music page).',
    risk: OpRisk.irreversible,
    params: const <OpParam>[
      OpParam.integer(
        'source',
        description: 'Only this folder id (music.source.list).',
      ),
    ],
  ),
];

/// 播放器状态的比较投影：队列、当前曲、位置下标、是否在放。
Map<String, Object?> _playerState(Object? raw) {
  final Map<Object?, Object?> s = raw is Map ? raw : const <Object?, Object?>{};
  final Object? track = s['track'];
  return <String, Object?>{
    'queue': opUndoStrings(s['queue']),
    'track': track is Map ? track['uid'] : null,
    'index': s['index'],
    'playing': (s['playIntent'] ?? s['playing']) == true,
  };
}

/// 撤销载荷里已投影过的状态（JSON 往返后类型会松）→ 与 [_playerState] 同形。
Map<String, Object?> _storedState(Object? raw) {
  final Map<Object?, Object?> s = raw is Map ? raw : const <Object?, Object?>{};
  final Object? index = s['index'];
  return <String, Object?>{
    'queue': opUndoStrings(s['queue']),
    'track': s['track'],
    'index': index is num ? index.toInt() : null,
    'playing': s['playing'] == true,
  };
}

/// 加载旧队列可能挂起，比较放在加载之后。比较、切队列 / 跳转、恢复播放意图
/// 在同一同步段发给引擎，后续 UI 命令由引擎已有的意图版本裁决，绝不再补发 pause。
OpUndo _playerUndo(
  OpDescribeKit kit,
  MusicCtlPlayer Function() player, {
  required Set<String> ownedFields,
}) => opCustomUndo(
  ownedFields: ownedFields,
  capture: (CtlCall call) async => <String, Object?>{
    'before': _playerState(musicPlayerStateJson(player())),
  },
  payloadOf: (CtlCall call, Map<String, Object?> before, Object? result) =>
      <String, Object?>{
        'before': before['before'],
        'after': _playerState(result),
      },
  describe: (Map<String, Object?> p) {
    final Object? after = p['after'];
    return after is Map ? 'track ${after['track']}' : null;
  },
  restore: ConditionalRestore((
    Map<String, Object?> payload,
    Set<String> ownedFields,
  ) async {
    final Map<String, Object?> before = _storedState(payload['before']);
    final Map<String, Object?> after = _storedState(payload['after']);
    final List<String> oldQueue = opUndoStrings(before['queue']);
    final bool replaceQueue = !OpDescribeKit.sameJson(oldQueue, after['queue']);
    if (replaceQueue && !ownedFields.contains('queue')) {
      return const OpUndoOutcome.superseded();
    }
    final FushiDatabase db = kit.context.appModel.database;
    final List<MusicPlayItem>? items = replaceQueue && oldQueue.isNotEmpty
        ? musicQueueForTracks(await loadMusicCtlSnapshot(db), oldQueue)
        : null;
    final MusicCtlPlayer p = player();
    if (!identical(db, kit.context.appModel.database) ||
        !OpDescribeKit.sameJson(_playerState(musicPlayerStateJson(p)), after)) {
      return const OpUndoOutcome.superseded();
    }
    final bool play = oldQueue.isNotEmpty && before['playing'] == true;
    final int? index = before['index'] as int?;
    if (items != null) {
      await applyMusicPlayback(p, items: items, index: index, play: play);
    } else if (index != null && index != after['index']) {
      if (!ownedFields.contains('index')) {
        return const OpUndoOutcome.superseded();
      }
      await applyMusicPlayback(p, index: index, play: play);
    } else if (play != p.playIntent) {
      await applyMusicPlayback(p, play: play);
    }
    return const OpUndoOutcome.done();
  }),
);

List<OpDescription> _describePlayerOps(
  OpDescribeKit kit,
  MusicCtlPlayer Function() player,
) {
  const Set<String> position = <String>{'index', 'playing'};
  const String needsQueue = 'Needs something queued (music.player.status).';
  return <OpDescription>[
    OpDescription(
      id: 'music.player.status',
      method: 'GET',
      pattern: _player,
      summary:
          'Now playing: current track, playing / paused, position, queue '
          '(track uids). active=false when nothing is queued.',
    ),
    OpDescription(
      id: 'music.player.play',
      method: 'POST',
      pattern: '$_player/play',
      summary:
          'Play music. Without album / tracks: resume the current queue. With '
          'album: play the whole album; with tracks: play that list starting '
          'at index. A track the user stopped partway through continues from '
          'its saved position (per the Resume playback setting). Undo restores '
          'the previous queue and play state.',
      risk: OpRisk.write,
      params: const <OpParam>[
        OpParam.string('album', description: 'Album uid to play.'),
        OpParam.stringList(
          'tracks',
          description: 'Track uids to play as the queue, in order.',
        ),
        OpParam.integer(
          'index',
          description:
              'Start position in the album / tracks (0-based). Omit to start '
              'from the first track, or from a random one when shuffling.',
        ),
        OpParam.boolean('shuffle', description: 'Shuffle the new queue.'),
      ],
      undo: _playerUndo(
        kit,
        player,
        ownedFields: const <String>{'queue', ...position},
      ),
    ),
    OpDescription(
      id: 'music.player.pause',
      method: 'POST',
      pattern: '$_player/pause',
      summary: 'Pause music playback. $needsQueue',
      risk: OpRisk.write,
      undo: _playerUndo(kit, player, ownedFields: const <String>{'playing'}),
    ),
    OpDescription(
      id: 'music.player.next',
      method: 'POST',
      pattern: '$_player/next',
      summary: 'Skip to the next track in the queue. $needsQueue',
      risk: OpRisk.write,
      undo: _playerUndo(kit, player, ownedFields: position),
    ),
    OpDescription(
      id: 'music.player.previous',
      method: 'POST',
      pattern: '$_player/previous',
      summary:
          'Previous track (or restart the current one if past the first '
          'seconds). $needsQueue',
      risk: OpRisk.write,
      undo: _playerUndo(kit, player, ownedFields: position),
    ),
    OpDescription(
      id: 'music.player.jump',
      method: 'POST',
      pattern: '$_player/jump',
      summary: 'Jump to queue position index (0-based) and play it.',
      risk: OpRisk.write,
      params: const <OpParam>[
        OpParam.integer(
          'index',
          description: 'Queue position (0-based).',
          required: true,
        ),
      ],
      undo: _playerUndo(kit, player, ownedFields: position),
    ),
  ];
}

/// 以下后端命令必须整组还原，字段授权不足时不能执行其中一部分。
const Set<String> _musicFolderFields = <String>{'sourceId', 'deletedAt'};
