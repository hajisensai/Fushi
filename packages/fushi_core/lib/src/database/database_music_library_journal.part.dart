// 音乐库的「变了哪些行」日志：喂 `MusicLibraryProjection`（曲库页 / 专辑页 / 歌单页共用
// 的读缓存）与上锁 / NSFW / 语料库这些只要「变了什么」信号的订阅方。机制见
// `database_row_journal.part.dart`。
//
// 与视频库日志的两处不同：
// - UPDATE 只在列值**真变了**时才记（重扫把整行原样 upsert 一遍不算变化），并把曲目的
//   响度列（测响度逐首写）与其余展示列分成两个种类；
// - 认别的 sqlite 连接写过（`data_version`）：那些写入不经过本连接的触发器。
part of 'database.dart';

/// 自某个游标以来音乐库相关表写入碰到的键（已去重）。
class MusicLibraryDelta {
  const MusicLibraryDelta({
    required this.cursor,
    required this.trackUids,
    required this.loudnessTrackUids,
    required this.memberTrackUids,
    required this.albumUids,
    required this.artistUids,
    required this.playlistUids,
    required this.playlistsChanged,
    required this.discsChanged,
    required this.remoteTracksChanged,
    required this.playEventsChanged,
  });

  /// 读完这批增量后的新游标。
  final RowJournalCursor cursor;

  /// 新增 / 删除、或响度以外的列变了的曲目（含软删 / 恢复）。
  final Set<String> trackUids;

  /// 响度列（ReplayGain / R128 测量时刻）变了的曲目。
  final Set<String> loudnessTrackUids;

  /// [trackUids] 里「归属」变了的：新增 / 删除 / 软删，或所属专辑、来源、文件路径变了。
  final Set<String> memberTrackUids;

  /// 自身的行变了、或在库曲目的归属变了（专辑「还有没有在库曲目」要重判）的专辑。
  final Set<String> albumUids;

  /// 自身的行变了、或署名 / 署名曲目在不在库变了的艺人。
  final Set<String> artistUids;

  /// 条目变了的歌单。
  final Set<String> playlistUids;

  /// 歌单行（名字 / 新增 / 删除）变了。
  final bool playlistsChanged;
  final bool discsChanged;

  /// 远程曲目行（在不在音乐库里都算）变了。
  final bool remoteTracksChanged;

  /// 播放事件新增 / 删除，或曲目、时刻、身份快照变了；只推进已听时长不算。
  final bool playEventsChanged;

  /// 曲库页面画得出来的东西变了（响度与播放事件不算）。
  bool get libraryChanged =>
      trackUids.isNotEmpty ||
      albumUids.isNotEmpty ||
      artistUids.isNotEmpty ||
      playlistUids.isNotEmpty ||
      playlistsChanged ||
      discsChanged ||
      remoteTracksChanged;

  bool get isEmpty =>
      !libraryChanged && loudnessTrackUids.isEmpty && !playEventsChanged;
}

abstract final class _MusicJournalKind {
  static const int track = 1;
  static const int loudness = 2;
  static const int member = 3;
  static const int album = 4;
  static const int artist = 5;
  static const int playlistEntries = 6;
  static const int playlists = 7;
  static const int discs = 8;
  static const int remoteTracks = 9;
  static const int playEvents = 10;
}

const String _kMusicJournalTable = 'fushi_music_library_journal';

mixin _FushiDbMusicLibraryJournal on _$FushiDatabase {
  static const _RowJournal _musicJournal = _RowJournal(
    table: _kMusicJournalTable,
    triggerSql: _musicJournalTriggerSql,
    tracksOtherConnections: true,
  );

  /// 当前日志尾部的游标（没装就先装）；**先取游标再读表**，见 [_RowJournal.cursor]。
  Future<RowJournalCursor> musicLibraryJournalCursor() =>
      _musicJournal.cursor(this);

  /// 本连接上的日志是否已安装（测试 / 诊断用）。
  Future<bool> musicLibraryJournalInstalled() => _musicJournal.installed(this);

  /// 自 [since] 以来的增量；增量不完整（日志重装 / 裁剪过、别的连接写过）时返回 null，
  /// 消费方必须整表重读。
  Future<MusicLibraryDelta?> readMusicLibraryDelta(
    RowJournalCursor since,
  ) => _musicJournal.readSince(this, since, (RowJournalCursor head) async {
    final Map<int, Set<String>> byKind = <int, Set<String>>{};
    for (final QueryRow row in await _musicJournal.keys(this, since, head)) {
      (byKind[row.read<int>('kind')] ??= <String>{}).add(
        row.readNullable<String>('text_key') ?? '',
      );
    }
    Set<String> of(int kind) => byKind[kind] ?? const <String>{};
    return MusicLibraryDelta(
      cursor: head,
      trackUids: of(_MusicJournalKind.track),
      loudnessTrackUids: of(_MusicJournalKind.loudness),
      memberTrackUids: of(_MusicJournalKind.member),
      albumUids: of(_MusicJournalKind.album),
      artistUids: of(_MusicJournalKind.artist),
      playlistUids: of(_MusicJournalKind.playlistEntries),
      playlistsChanged: byKind.containsKey(_MusicJournalKind.playlists),
      discsChanged: byKind.containsKey(_MusicJournalKind.discs),
      remoteTracksChanged: byKind.containsKey(_MusicJournalKind.remoteTracks),
      playEventsChanged: byKind.containsKey(_MusicJournalKind.playEvents),
    );
  });

  static List<String> _musicJournalTriggerSql(_$FushiDatabase db) {
    final List<String> out = <String>[];

    String differs(Iterable<String> columns) => <String>[
      for (final String c in columns) 'OLD."$c" IS NOT NEW."$c"',
    ].join(' OR ');
    // NULL 归属不记（`IS NOT NULL`）；[when] 为 null = 无条件。
    String note(int kind, String textExpr, {String? when}) =>
        'INSERT INTO temp.$_kMusicJournalTable (kind, text_key) '
        'SELECT $kind, $textExpr WHERE $textExpr IS NOT NULL'
        '${when == null ? '' : ' AND ($when)'};';
    // 某首曲目在不在库变了：它署名的艺人要重判。
    String artistsOf(String trackUid, {String? when}) =>
        'INSERT INTO temp.$_kMusicJournalTable (kind, text_key) '
        'SELECT DISTINCT ${_MusicJournalKind.artist}, artist_uid '
        'FROM music_track_credits WHERE track_uid = $trackUid'
        '${when == null ? '' : ' AND ($when)'};';
    void trigger(
      TableInfo<Table, Object?> table,
      String op,
      List<String> body, {
      String? when,
    }) => out.add(
      'CREATE TEMP TRIGGER IF NOT EXISTS '
      'fushi_mlj_${table.actualTableName}_${op.toLowerCase()} '
      'AFTER $op ON ${table.actualTableName} '
      '${when == null ? '' : 'WHEN $when '}BEGIN ${body.join(' ')} END',
    );
    List<String> columnsOf(
      TableInfo<Table, Object?> table, {
      Set<String> except = const <String>{},
    }) => <String>[
      for (final GeneratedColumn<Object> c in table.$columns)
        if (!except.contains(c.name)) c.name,
    ];

    final Set<String> loudness = <String>{
      db.musicTracks.rgTrackGain.name,
      db.musicTracks.rgTrackPeak.name,
      db.musicTracks.rgAlbumGain.name,
      db.musicTracks.rgAlbumPeak.name,
      db.musicTracks.r128ScannedAt.name,
    };
    for (final (String op, String row) in const <(String, String)>[
      ('INSERT', 'NEW'),
      ('DELETE', 'OLD'),
    ]) {
      trigger(db.musicTracks, op, <String>[
        note(_MusicJournalKind.track, '$row.track_uid'),
        note(_MusicJournalKind.member, '$row.track_uid'),
        note(_MusicJournalKind.album, '$row.album_uid'),
        artistsOf('$row.track_uid'),
      ]);
    }
    final String member = differs(<String>[
      'track_uid',
      'album_uid',
      'source_id',
      'path',
      'deleted_at',
    ]);
    final String albumMember = differs(<String>[
      'track_uid',
      'album_uid',
      'deleted_at',
    ]);
    final String liveness = differs(<String>['track_uid', 'deleted_at']);
    final String display = differs(columnsOf(db.musicTracks, except: loudness));
    trigger(db.musicTracks, 'UPDATE', <String>[
      note(
        _MusicJournalKind.loudness,
        'NEW.track_uid',
        when: differs(loudness),
      ),
      note(_MusicJournalKind.track, 'NEW.track_uid', when: display),
      note(
        _MusicJournalKind.track,
        'OLD.track_uid',
        when: 'OLD.track_uid IS NOT NEW.track_uid',
      ),
      note(_MusicJournalKind.member, 'NEW.track_uid', when: member),
      note(
        _MusicJournalKind.member,
        'OLD.track_uid',
        when: 'OLD.track_uid IS NOT NEW.track_uid',
      ),
      note(_MusicJournalKind.album, 'NEW.album_uid', when: albumMember),
      note(
        _MusicJournalKind.album,
        'OLD.album_uid',
        when: 'OLD.album_uid IS NOT NEW.album_uid',
      ),
      artistsOf('NEW.track_uid', when: liveness),
      artistsOf('OLD.track_uid', when: 'OLD.track_uid IS NOT NEW.track_uid'),
    ]);

    // 其余的表：任一列真变了就记；[key] 是归属键列（null = 只要知道「这张表变了」）。
    void table(
      TableInfo<Table, Object?> t,
      int kind, {
      String? key,
      Set<String> except = const <String>{},
    }) {
      String of(String row) => key == null ? "''" : '$row.$key';
      trigger(t, 'INSERT', <String>[note(kind, of('NEW'))]);
      trigger(t, 'DELETE', <String>[note(kind, of('OLD'))]);
      trigger(t, 'UPDATE', <String>[
        note(kind, of('NEW')),
        if (key != null)
          note(kind, of('OLD'), when: 'OLD.$key IS NOT NEW.$key'),
      ], when: differs(columnsOf(t, except: except)));
    }

    table(db.musicAlbums, _MusicJournalKind.album, key: 'album_uid');
    table(db.musicArtists, _MusicJournalKind.artist, key: 'artist_uid');
    table(db.musicTrackCredits, _MusicJournalKind.artist, key: 'artist_uid');
    table(
      db.musicPlaylistEntries,
      _MusicJournalKind.playlistEntries,
      key: 'playlist_uid',
    );
    table(db.musicPlaylists, _MusicJournalKind.playlists);
    table(db.musicDiscSources, _MusicJournalKind.discs);
    table(db.musicRemoteTracks, _MusicJournalKind.remoteTracks);
    table(
      db.musicPlayEvents,
      _MusicJournalKind.playEvents,
      except: <String>{
        db.musicPlayEvents.listenedMs.name,
        db.musicPlayEvents.completed.name,
      },
    );
    return out;
  }
}
