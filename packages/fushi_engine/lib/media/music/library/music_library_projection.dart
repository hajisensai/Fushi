// 音乐库的行读缓存（与视频库的 `VideoLibraryProjection` 同一套做法）。
//
// 曲库页、专辑页、歌单页、控制通道、伴屏都要「库里现在有哪些曲目 / 专辑 / 艺人 / 歌单」。
// 从前每个消费方各自监听七八张表、任一写入就整库重读：后台测响度一首一写、播放一首一写，
// 每次都读回两千来行，页面藏着也照读。
//
// 这里只维护一份按 uid 增量 patch 的行缓存：
// - 输入是 SQLite 层的逐行变更日志（`readMusicLibraryDelta`，任何写入路径都逃不掉）；
//   日志不完整（连接重开 / 裁剪 / 别的 sqlite 连接写过）或一次碰到太多行时整表重读，
//   结果与整表读逐项相同；
// - 单飞 + 尾沿：在途期间来的写入并成一轮；
// - 没有活跃订阅（没人听，或都 `pause` 了）时连表级通知都不挂，只由日志记着；下一次
//   订阅 / `resume` / [current] 时一次补齐；
// - 响度与播放事件各走各的版本号：只有响度变了时行照常换新、[MusicLibraryRows.libraryRevision]
//   不动，页面据此不重建。
//
// 每个库连接一份（[MusicLibraryProjection.of]）。
import 'dart:async';

import 'package:collection/collection.dart';
import 'package:drift/drift.dart'
    show ResultSetImplementation, TableUpdate, TableUpdateQuery;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:meta/meta.dart';

/// 音乐库的一份不可变行快照（不含任何可见性过滤：上锁由消费方按当下的会话判）。
@immutable
final class MusicLibraryRows {
  MusicLibraryRows._({
    required this.tracks,
    required this.albums,
    required this.artists,
    required this.playlists,
    required this.playlistEntryTrackUids,
    required this.discs,
    required this.remoteTracks,
    required this.recentTrackUids,
    required this.revision,
    required this.libraryRevision,
    required this.recentRevision,
  });

  /// 在库曲目，排序同 `listMusicTracks`。
  final List<MusicTrackRow> tracks;

  /// 有在库曲目的专辑与光盘专辑，排序同 `listMusicAlbums`。
  final List<MusicAlbumRow> albums;

  /// 有在库署名的艺人，排序同 `listMusicArtists`。
  final List<MusicArtistRow> artists;
  final List<MusicPlaylistRow> playlists;

  /// 歌单 uid → 按位置排的条目曲目 uid（没有条目的歌单不在里面）。
  final Map<String, List<String>> playlistEntryTrackUids;
  final List<MusicDiscSourceRow> discs;

  /// 在音乐库里的远程曲目，排序同 `listMusicRemoteLibraryTracks`。
  final List<MusicRemoteTrackRow> remoteTracks;

  /// 最近播放过的在库曲目 uid，新的在前，最多
  /// [MusicLibraryProjection.recentTrackLimit] 首。
  final List<String> recentTrackUids;

  /// 每发布一份 +1。
  final int revision;

  /// 曲库页面画得出来的东西变过几次：响度与播放事件不动它。软删曲目的行、不在音乐库里的
  /// 远程曲目（歌单条目会解析到它们）变了也算，读这些行的消费方只看它就够。
  final int libraryRevision;

  /// [recentTrackUids] 变过几次。
  final int recentRevision;

  late final Map<String, MusicTrackRow> trackByUid =
      Map<String, MusicTrackRow>.unmodifiable(<String, MusicTrackRow>{
        for (final MusicTrackRow t in tracks) t.trackUid: t,
      });

  late final Map<String, MusicAlbumRow> albumByUid =
      Map<String, MusicAlbumRow>.unmodifiable(<String, MusicAlbumRow>{
        for (final MusicAlbumRow a in albums) a.albumUid: a,
      });

  /// 最近播放过的曲目行，新的在前。
  List<MusicTrackRow> get recentTracks => <MusicTrackRow>[
    for (final String uid in recentTrackUids) ?trackByUid[uid],
  ];
}

/// 音乐库行读缓存，见文件头。
final class MusicLibraryProjection {
  MusicLibraryProjection._(this._db);

  /// [db] 这条连接的投影（首次取时建）。
  static MusicLibraryProjection of(FushiDatabase db) =>
      _byDatabase[db] ??= MusicLibraryProjection._(db);

  /// 关库 / 换库时撤掉 [db] 的投影（停监听、关流）。之后再 [of] 会建新的。
  static void release(FushiDatabase db) {
    final MusicLibraryProjection? projection = _byDatabase[db];
    if (projection == null) return;
    _byDatabase[db] = null;
    projection._dispose();
  }

  static final Expando<MusicLibraryProjection> _byDatabase =
      Expando<MusicLibraryProjection>('MusicLibraryProjection');

  /// 一次变更碰到的同类行多于此数时，那一类整表重读。
  @visibleForTesting
  static const int maxPatchRows = 500;

  /// 「最近播放」留多少首（曲库页按专辑去重后只画十来张）。
  static const int recentTrackLimit = 40;

  final FushiDatabase _db;
  final StreamController<MusicLibraryRows> _published =
      StreamController<MusicLibraryRows>.broadcast(sync: true);

  StreamSubscription<Set<TableUpdate>>? _rowUpdates;
  int _activeListeners = 0;
  MusicLibraryRows? _rows;
  RowJournalCursor? _cursor;
  Future<void>? _running;
  bool _dirty = false;
  bool _disposed = false;

  late final StreamController<MusicLibraryDelta?> _signals =
      StreamController<MusicLibraryDelta?>.broadcast(
        sync: true,
        onListen: _startSignals,
        onCancel: _stopSignals,
      );
  StreamSubscription<Set<TableUpdate>>? _signalUpdates;
  RowJournalCursor? _signalCursor;
  bool _signalRunning = false;
  bool _signalDirty = false;

  /// 影响本投影的全部表（曲库页面画的 + 播放事件）。
  List<ResultSetImplementation<dynamic, dynamic>> get _tables =>
      <ResultSetImplementation<dynamic, dynamic>>[
        _db.musicTracks,
        _db.musicAlbums,
        _db.musicArtists,
        _db.musicTrackCredits,
        _db.musicPlaylists,
        _db.musicPlaylistEntries,
        _db.musicDiscSources,
        _db.musicRemoteTracks,
        _db.musicPlayEvents,
      ];

  /// 最近一份已发布的快照（还没加载过为 null）；没有活跃订阅时可能落后于库。
  MusicLibraryRows? get latest => _rows;

  /// 与库对齐后的当前快照：先把此刻之前的全部写入补进来再返回（读到自己刚写的）。
  Future<MusicLibraryRows> current() async {
    await _sync();
    return _rows!;
  }

  /// 订阅快照：先发一份与库对齐过的，之后每次变化发一份新的。投影被撤时流结束；加载
  /// 失败经错误事件送达，下一次写入 / [current] 会再试。
  ///
  /// `pause()` = 这个订阅方暂时看不见（页面被盖住 / 切到别的 tab）：不再为它读库，也不攒
  /// 事件；`resume()` 时补齐，期间变过才发**一份**最新的。
  Stream<MusicLibraryRows> watch() {
    late final StreamController<MusicLibraryRows> out;
    StreamSubscription<MusicLibraryRows>? inner;
    bool active = false;
    int sent = -1;
    void send(MusicLibraryRows rows) {
      if (!active || rows.revision == sent || out.isClosed) return;
      sent = rows.revision;
      out.add(rows);
    }

    void activate() {
      if (active) return;
      active = true;
      _addActive();
      _sync().then((_) {
        // 补齐后没有新变化时不会再发布：把现有的这份（暂停期间别人推进过的）补给它。
        if (_rows case final MusicLibraryRows rows) send(rows);
      }).ignore();
    }

    void deactivate() {
      if (!active) return;
      active = false;
      _removeActive();
    }

    // 手动 controller（不用 async*）：订阅取消必须能收敛（BUG-834）。
    out = StreamController<MusicLibraryRows>(
      onListen: () {
        inner = _published.stream.listen(
          send,
          onError: (Object error, StackTrace stack) {
            if (active) out.addError(error, stack);
          },
          onDone: out.close,
        );
        activate();
      },
      onPause: deactivate,
      onResume: activate,
      onCancel: () async {
        deactivate();
        await inner?.cancel();
      },
    );
    return out.stream;
  }

  /// 「音乐库变了什么」的轻信号：只读日志、不读行，给不要快照的常驻订阅方（上锁 / NSFW /
  /// 在线状态隐私 / 语料库对账）按自己关心的键决定要不要重算。
  ///
  /// 事件 null = 不知道变了什么（日志不完整），按全变了处理。订阅后先发一次 null：日志从
  /// 那一刻起才记，之前的写入由订阅方据此补读一遍。
  Stream<MusicLibraryDelta?> deltas() {
    StreamSubscription<MusicLibraryDelta?>? inner;
    late final StreamController<MusicLibraryDelta?> out;
    out = StreamController<MusicLibraryDelta?>(
      onListen: () {
        inner = _signals.stream.listen(out.add, onDone: out.close);
        // 别的订阅方已经把日志游标推起来了：这一位的「从此刻起」就是现在。
        if (_signalCursor != null) out.add(null);
      },
      onCancel: () async => inner?.cancel(),
    );
    return out.stream;
  }

  void _addActive() {
    if (_activeListeners++ > 0 || _disposed) return;
    _rowUpdates = _db
        .tableUpdates(TableUpdateQuery.onAllTables(_tables))
        .listen((_) => _sync().ignore());
  }

  void _removeActive() {
    if (--_activeListeners > 0) return;
    unawaited(_rowUpdates?.cancel());
    _rowUpdates = null;
  }

  Future<void> _sync() {
    if (_disposed) {
      return Future<void>.error(
        StateError('MusicLibraryProjection used after release'),
      );
    }
    _dirty = true;
    return _running ??= _drain();
  }

  /// 单飞：在途期间来的请求只置脏，在途这轮结束前再补一轮。
  Future<void> _drain() async {
    try {
      while (_dirty && !_disposed) {
        _dirty = false;
        await _step();
      }
      if (_rows == null) {
        throw StateError('MusicLibraryProjection released while loading');
      }
    } catch (error, stack) {
      if (!_disposed) {
        engineLog.log('MusicLibraryProjection.load', error, stack);
        _published.addError(error, stack);
      }
      rethrow;
    } finally {
      _running = null;
    }
  }

  Future<void> _step() async {
    final RowJournalCursor? since = _cursor;
    final MusicLibraryRows? base = _rows;
    if (since == null || base == null) return _reload();
    final MusicLibraryDelta? delta = await _db.readMusicLibraryDelta(since);
    if (delta == null) return _reload();
    if (!delta.isEmpty) await _patch(base, delta);
    if (!_disposed) _cursor = delta.cursor;
  }

  /// 整表重读。游标先于读取取：读到的快照至少包含游标之前的全部写入，之后的由下一轮
  /// 增量补上（重读一次已包含的行是幂等的）。
  Future<void> _reload() async {
    final RowJournalCursor cursor = await _db.musicLibraryJournalCursor();
    final MusicLibraryRows? base = _rows;
    final List<MusicTrackRow> tracks = await _db.listMusicTracks();
    final List<MusicAlbumRow> albums = await _db.listMusicAlbums();
    final List<MusicArtistRow> artists = await _db.listMusicArtists();
    final List<MusicPlaylistRow> playlists = await _db.listMusicPlaylists();
    final Map<String, List<String>> entries = await _db
        .musicPlaylistEntryTrackUids();
    final List<MusicDiscSourceRow> discs = await _db.listMusicDiscSources();
    final List<MusicRemoteTrackRow> remote = await _db
        .listMusicRemoteLibraryTracks();
    final List<String> recent = await _db.recentlyPlayedMusicTrackUids(
      limit: recentTrackLimit,
    );
    if (_disposed) return;
    _cursor = cursor;
    _publish(
      MusicLibraryRows._(
        tracks: List<MusicTrackRow>.unmodifiable(tracks),
        albums: List<MusicAlbumRow>.unmodifiable(albums),
        artists: List<MusicArtistRow>.unmodifiable(artists),
        playlists: List<MusicPlaylistRow>.unmodifiable(playlists),
        playlistEntryTrackUids: _freezeEntries(entries),
        discs: List<MusicDiscSourceRow>.unmodifiable(discs),
        remoteTracks: List<MusicRemoteTrackRow>.unmodifiable(remote),
        recentTrackUids: List<String>.unmodifiable(recent),
        revision: (base?.revision ?? 0) + 1,
        libraryRevision: (base?.libraryRevision ?? 0) + 1,
        recentRevision: (base?.recentRevision ?? 0) + 1,
      ),
    );
  }

  Future<void> _patch(MusicLibraryRows base, MusicLibraryDelta delta) async {
    final List<MusicTrackRow> tracks = await _patchRows<MusicTrackRow>(
      base.tracks,
      <String>{...delta.trackUids, ...delta.loudnessTrackUids},
      read: (Set<String>? uids) => _db.listMusicTracks(trackUids: uids),
      uidOf: (MusicTrackRow t) => t.trackUid,
      compare: _compareTracks,
    );
    final List<MusicAlbumRow> albums = await _patchRows<MusicAlbumRow>(
      base.albums,
      delta.albumUids,
      read: (Set<String>? uids) => _db.listMusicAlbums(albumUids: uids),
      uidOf: (MusicAlbumRow a) => a.albumUid,
      compare: (MusicAlbumRow a, MusicAlbumRow b) =>
          compareSqliteText(a.titleSort ?? a.title, b.titleSort ?? b.title),
    );
    final List<MusicArtistRow> artists = await _patchRows<MusicArtistRow>(
      base.artists,
      delta.artistUids,
      read: (Set<String>? uids) => _db.listMusicArtists(artistUids: uids),
      uidOf: (MusicArtistRow a) => a.artistUid,
      compare: (MusicArtistRow a, MusicArtistRow b) =>
          compareSqliteText(a.sortName ?? a.name, b.sortName ?? b.name),
    );
    // 其余几类都是几十行的小表，变了就整段重读。
    final List<MusicPlaylistRow> playlists = delta.playlistsChanged
        ? List<MusicPlaylistRow>.unmodifiable(await _db.listMusicPlaylists())
        : base.playlists;
    final Map<String, List<String>> entries = delta.playlistUids.isEmpty
        ? base.playlistEntryTrackUids
        : _freezeEntries(<String, List<String>>{
            for (final MapEntry<String, List<String>> e
                in base.playlistEntryTrackUids.entries)
              if (!delta.playlistUids.contains(e.key)) e.key: e.value,
            ...await _db.musicPlaylistEntryTrackUids(
              playlistUids: delta.playlistUids,
            ),
          });
    final List<MusicDiscSourceRow> discs = delta.discsChanged
        ? List<MusicDiscSourceRow>.unmodifiable(
            await _db.listMusicDiscSources(),
          )
        : base.discs;
    final List<MusicRemoteTrackRow> remote = delta.remoteTracksChanged
        ? List<MusicRemoteTrackRow>.unmodifiable(
            await _db.listMusicRemoteLibraryTracks(),
          )
        : base.remoteTracks;
    // 播放过的曲目被软删 / 恢复也会改「最近播放」。
    final List<String> recent =
        delta.playEventsChanged || delta.memberTrackUids.isNotEmpty
        ? List<String>.unmodifiable(
            await _db.recentlyPlayedMusicTrackUids(limit: recentTrackLimit),
          )
        : base.recentTrackUids;
    final bool recentChanged = !const ListEquality<String>().equals(
      recent,
      base.recentTrackUids,
    );
    if (_disposed) return;
    if (!delta.libraryChanged &&
        !recentChanged &&
        identical(tracks, base.tracks)) {
      return;
    }
    _publish(
      MusicLibraryRows._(
        tracks: tracks,
        albums: albums,
        artists: artists,
        playlists: playlists,
        playlistEntryTrackUids: entries,
        discs: discs,
        remoteTracks: remote,
        recentTrackUids: recent,
        revision: base.revision + 1,
        libraryRevision: base.libraryRevision + (delta.libraryChanged ? 1 : 0),
        recentRevision: base.recentRevision + (recentChanged ? 1 : 0),
      ),
    );
  }

  /// [touched] 这些行换成库里现在的（没了就去掉、新来的按 [compare] 插进去），其余原样；
  /// 太多时整表重读。[read] 收到 null = 读全部。
  static Future<List<T>> _patchRows<T>(
    List<T> base,
    Set<String> touched, {
    required Future<List<T>> Function(Set<String>? uids) read,
    required String Function(T row) uidOf,
    required int Function(T a, T b) compare,
  }) async {
    if (touched.isEmpty) return base;
    if (touched.length > maxPatchRows) {
      return List<T>.unmodifiable(await read(null));
    }
    // 读回来的已按同一排序排好；LinkedHashMap 保住这个顺序。
    final Map<String, T> fresh = <String, T>{
      for (final T row in await read(touched)) uidOf(row): row,
    };
    // 排序键没变的留在原位（键相同的几行之间次序不抖）。
    final List<T> kept = <T>[];
    for (final T row in base) {
      final String uid = uidOf(row);
      if (!touched.contains(uid)) {
        kept.add(row);
        continue;
      }
      final T? now = fresh[uid];
      if (now == null || compare(row, now) != 0) continue;
      fresh.remove(uid);
      kept.add(now);
    }
    if (fresh.isEmpty) return List<T>.unmodifiable(kept);
    final List<T> out = <T>[];
    int i = 0;
    for (final T row in fresh.values) {
      while (i < kept.length && compare(kept[i], row) <= 0) {
        out.add(kept[i++]);
      }
      out.add(row);
    }
    return List<T>.unmodifiable(out..addAll(kept.skip(i)));
  }

  static Map<String, List<String>> _freezeEntries(
    Map<String, List<String>> entries,
  ) => Map<String, List<String>>.unmodifiable(<String, List<String>>{
    for (final MapEntry<String, List<String>> e in entries.entries)
      e.key: List<String>.unmodifiable(e.value),
  });

  void _publish(MusicLibraryRows rows) {
    _rows = rows;
    if (!_published.isClosed) _published.add(rows);
  }

  void _startSignals() {
    if (_disposed) return;
    _signalUpdates = _db
        .tableUpdates(TableUpdateQuery.onAllTables(_tables))
        .listen((_) => unawaited(_pumpSignals()));
    unawaited(_pumpSignals());
  }

  void _stopSignals() {
    unawaited(_signalUpdates?.cancel());
    _signalUpdates = null;
    _signalCursor = null;
  }

  /// 单飞 + 尾沿，同 [_drain]。
  Future<void> _pumpSignals() async {
    if (_signalRunning) {
      _signalDirty = true;
      return;
    }
    _signalRunning = true;
    try {
      do {
        _signalDirty = false;
        await _signalStep();
      } while (_signalDirty && _signalUpdates != null);
    } catch (error, stack) {
      // 读不到日志：游标作废、报「不知道变了什么」，订阅方照旧自己重读一遍，不漏刷新。
      _signalCursor = null;
      if (_signalUpdates != null) {
        engineLog.log('MusicLibraryProjection.signals', error, stack);
        if (!_signals.isClosed) _signals.add(null);
      }
    } finally {
      _signalRunning = false;
    }
  }

  Future<void> _signalStep() async {
    final RowJournalCursor? since = _signalCursor;
    final MusicLibraryDelta? delta = since == null
        ? null
        : await _db.readMusicLibraryDelta(since);
    final RowJournalCursor cursor =
        delta?.cursor ?? await _db.musicLibraryJournalCursor();
    if (_signalUpdates == null) return;
    _signalCursor = cursor;
    if (delta == null || !delta.isEmpty) _signals.add(delta);
  }

  void _dispose() {
    _disposed = true;
    unawaited(_rowUpdates?.cancel());
    _rowUpdates = null;
    _stopSignals();
    unawaited(_published.close());
    unawaited(_signals.close());
  }
}

int _compareTracks(MusicTrackRow a, MusicTrackRow b) {
  final int byAlbum = _nullsFirst(a.albumUid, b.albumUid, compareSqliteText);
  if (byAlbum != 0) return byAlbum;
  int compareInt(int a, int b) => a.compareTo(b);
  final int byDisc = _nullsFirst(a.discNo, b.discNo, compareInt);
  if (byDisc != 0) return byDisc;
  final int byNo = _nullsFirst(a.trackNo, b.trackNo, compareInt);
  return byNo != 0 ? byNo : compareSqliteText(a.title, b.title);
}

/// SQLite 升序里 NULL 最小。
int _nullsFirst<T extends Object>(T? a, T? b, int Function(T a, T b) compare) =>
    a == null
    ? (b == null ? 0 : -1)
    : b == null
    ? 1
    : compare(a, b);

/// SQLite 默认排序规则（BINARY，按 UTF-8 字节）。UTF-8 字节序 = 码点序；Dart 的
/// `compareTo` 比 UTF-16 码元，只在「代理对」对上 U+E000–U+FFFF 时次序相反。
@visibleForTesting
int compareSqliteText(String a, String b) {
  final int n = a.length < b.length ? a.length : b.length;
  for (int i = 0; i < n; i++) {
    final int x = a.codeUnitAt(i);
    final int y = b.codeUnitAt(i);
    if (x == y) continue;
    final bool xSurrogate = x & 0xF800 == 0xD800;
    final bool ySurrogate = y & 0xF800 == 0xD800;
    return xSurrogate == ySurrogate ? x - y : (xSurrogate ? 1 : -1);
  }
  return a.length - b.length;
}
