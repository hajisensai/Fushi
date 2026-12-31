/// 已配对设备的音乐并进本机曲库显示（反馈 OS0rqfT2Yf，拍板选 a）：把每台设备的公开曲库目录
/// （专辑 / 艺人 / 曲目的元数据）取一份，曲库页据此把它们与本机曲目排在一起。
///
/// - **不落库、不产生本机文件**：曲目只在内存里现造成远程曲目行（[MusicDeviceLibrary]），播放照旧
///   走占位路径、起播时才向设备签票取流；用户自己点「加入音乐库 / 下载」才写库；
/// - 目录的磁盘缓存是可清理的缓存区（[AppStorageArea.musicDeviceCatalogTemp]，每台设备一个
///   JSON，只有元数据）：设备离线时照样列得出来（标成离线），清掉后下次连上重新取；
/// - 「光盘」与盘面图（拍板台 gY3P4b3h5q）：哪些专辑算光盘随目录一起取，盘面图要画时才下到同一缓存区；
///   旧版本设备没有这个接口就当没有，设备离线时只画已经下过的；
/// - 只读公开视图（上锁内容 host 不给，本次会话解锁的也不进来）；
/// - 设备取消配对、不再提供音乐库、或用户在设置里关掉它时，连缓存一起删。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart' show sha1;
import 'package:flutter/foundation.dart';
import 'package:fushi_core/fushi_core.dart'
    show MusicRemoteTrackRow, runIsolateWithRoots;
import 'package:fushi_engine/media/music/server/music_server.dart';
import 'package:fushi_engine/sync/remote_music_dto.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/music/music_disc_art.dart'
    show MusicDiscArtIndex, MusicRemoteDiscArt;
import 'package:fushi/src/media/music/music_remote_tracks.dart'
    show MusicRemoteTrackKind;
import 'package:fushi/src/media/music/server/interconnect_music_client.dart';
import 'package:fushi/src/media/music/server/music_device_library.dart';
import 'package:fushi/src/mining/serial_job_queue.dart' show BoundedJobLimiter;
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 一台设备最多并进多少首 / 多少张（再多的去这台设备自己的页面里翻）。
const int kMusicDeviceCatalogTrackLimit = 20000;
const int kMusicDeviceCatalogAlbumLimit = 5000;

/// 旧版本设备没有整库曲目接口，只能逐张专辑取：最多取这么多张，同时最多 4 个请求。
const int kMusicDeviceCatalogFallbackAlbumLimit = 500;
const int _kFallbackConcurrency = 4;

/// 磁盘缓存的格式版本；不认识的当没有缓存。
const int _kCacheVersion = 1;

/// 一台设备的目录（host 给的元数据原样）。
class _Catalog {
  const _Catalog({
    required this.name,
    required this.fetchedAt,
    required this.albums,
    required this.artists,
    required this.tracks,
    this.discs = const RemoteMusicDiscs(),
  });

  final String name;
  final int fetchedAt;
  final List<RemoteMusicAlbum> albums;
  final List<RemoteMusicArtist> artists;
  final List<RemoteMusicTrack> tracks;
  final RemoteMusicDiscs discs;

  _Catalog withDiscs(RemoteMusicDiscs discs) => _Catalog(
    name: name,
    fetchedAt: fetchedAt,
    albums: albums,
    artists: artists,
    tracks: tracks,
    discs: discs,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'v': _kCacheVersion,
    'name': name,
    'fetchedAt': fetchedAt,
    'albums': <Object?>[for (final RemoteMusicAlbum a in albums) a.toJson()],
    'artists': <Object?>[for (final RemoteMusicArtist a in artists) a.toJson()],
    'tracks': <Object?>[for (final RemoteMusicTrack t in tracks) t.toJson()],
    'discs': discs.toJson(),
  };

  static _Catalog? fromJson(Object? j) {
    if (j is! Map<String, Object?> || j['v'] != _kCacheVersion) return null;
    final Object? name = j['name'];
    final Object? at = j['fetchedAt'];
    if (name is! String || at is! int) return null;
    List<T> list<T>(String key, T? Function(Map<String, Object?>) parse) {
      final Object? raw = j[key];
      return <T>[
        if (raw is List<Object?>)
          for (final Object? e in raw)
            if (e is Map<String, Object?>) ?parse(e),
      ];
    }

    return _Catalog(
      name: name,
      fetchedAt: at,
      albums: list<RemoteMusicAlbum>('albums', RemoteMusicAlbum.fromJson),
      artists: list<RemoteMusicArtist>('artists', RemoteMusicArtist.fromJson),
      tracks: list<RemoteMusicTrack>('tracks', RemoteMusicTrack.fromJson),
      discs: switch (j['discs']) {
        final Map<String, Object?> d => RemoteMusicDiscs.fromJson(d),
        _ => const RemoteMusicDiscs(),
      },
    );
  }
}

/// 后台 isolate 里读 + 解析（几万首的 JSON 不占 UI isolate）。读不出 / 坏数据回 null。
_Catalog? _readCatalog(String path) {
  try {
    final File f = File(path);
    if (!f.existsSync()) return null;
    return _Catalog.fromJson(jsonDecode(f.readAsStringSync()));
  } on FileSystemException {
    return null;
  } on FormatException {
    return null;
  }
}

// 顶层函数里开 isolate：闭包只带参数，不会把目录对象（监听者、页面）一起捕获过去。
Future<_Catalog?> _readInBackground(String path) =>
    runIsolateWithRoots(() => _readCatalog(path));

Future<void> _writeInBackground(String path, _Catalog catalog) =>
    runIsolateWithRoots(() => _writeCatalog(path, catalog));

void _writeCatalog(String path, _Catalog catalog) {
  final File target = File(path);
  target.parent.createSync(recursive: true);
  File('$path.tmp')
    ..writeAsStringSync(jsonEncode(catalog.toJson()), flush: true)
    ..renameSync(target.path);
}

/// 已配对设备的音乐目录。变化时通知（曲库页据此重并快照）。
class InterconnectMusicCatalog extends ChangeNotifier {
  InterconnectMusicCatalog(
    this._hosts, {
    Set<String> Function()? hidden,
    Future<Directory> Function()? directory,
    this.catalogTtl = const Duration(minutes: 10),
    @visibleForTesting DateTime Function()? now,
  }) : _hidden = hidden ?? _noneHidden,
       _directory = directory ?? _defaultDirectory,
       _now = now ?? DateTime.now;

  static Set<String> _noneHidden() => const <String>{};

  static Future<Directory> _defaultDirectory() async =>
      AppPaths.areaDirectory(AppStorageArea.musicDeviceCatalogTemp);

  /// 进程级装配点（`AppModel` 建音乐会话时装）；未装配（测试 / 无头入口）时没有设备曲库。
  static InterconnectMusicCatalog? instance;

  final InterconnectMusicHosts _hosts;

  /// 用户在设置里关掉的设备（配对身份）。
  final Set<String> Function() _hidden;
  final Future<Directory> Function() _directory;
  final DateTime Function() _now;

  /// 目录多久内不重取（探测在线与否按 [InterconnectMusicHosts.cacheTtl]）。
  final Duration catalogTtl;

  final Map<String, _Catalog> _catalogs = <String, _Catalog>{};
  final Set<String> _cacheChecked = <String>{};
  List<MusicDeviceLibrary> _devices = const <MusicDeviceLibrary>[];
  Future<void>? _refreshing;
  bool _again = false;
  bool _forceAgain = false;

  /// 当前列得出的设备曲库，按配对顺序。
  List<MusicDeviceLibrary> get devices => _devices;

  /// 重新探测设备、按需重取目录。[force] = 不用探测缓存（点了离线设备的条目、配对 / 设置变了）。
  /// 同时只跑一轮；跑着时来的请求（设置 / 配对可能刚变过，在跑的那轮用的是旧的）在这一轮之后
  /// 补一轮，没过期的探测结果与目录照样复用。
  Future<void> refresh({bool force = false}) {
    final Future<void>? running = _refreshing;
    if (running != null) {
      _again = true;
      _forceAgain = _forceAgain || force;
      return running;
    }
    return _refreshing = _run(force).whenComplete(() {
      _refreshing = null;
    });
  }

  Future<void> _run(bool force) async {
    bool forced = force;
    do {
      _again = false;
      _forceAgain = false;
      try {
        await _refresh(force: forced);
      } on Object catch (e, st) {
        // 配对表读不出来 / 缓存目录不可用：保持现状，下次再试；不影响本机曲库。
        ErrorLogService.instance.log('InterconnectMusicCatalog.refresh', e, st);
      }
      forced = _forceAgain;
    } while (_again);
  }

  Future<void> _refresh({required bool force}) async {
    final Map<String, String>? paired = await _hosts.pairedHosts();
    if (paired == null) {
      // 互联总开关关着：不显示，缓存留着，打开后接着用。
      _publish(const <MusicDeviceLibrary>[]);
      MusicDiscArtIndex.instance.publishRemote(
        const <String, MusicRemoteDiscArt>{},
      );
      return;
    }
    final Set<String> hidden = _hidden();
    final Map<String, String> wanted = <String, String>{
      for (final MapEntry<String, String> e in paired.entries)
        if (!hidden.contains(e.key)) e.key: e.value,
    };
    final Directory dir = await _directory();
    await _dropExcept(dir, wanted.keys.toSet());

    // 1. 先用缓存把列表画出来，不等网络。
    for (final String id in wanted.keys) {
      if (_catalogs.containsKey(id) || !_cacheChecked.add(id)) continue;
      final String path = _fileOf(dir, id);
      final _Catalog? cached = await _readInBackground(path);
      if (cached != null) _catalogs[id] = cached;
    }
    final Map<String, bool> known = <String, bool>{
      for (final MusicDeviceLibrary d in _devices)
        d.device.hostKey: d.device.online,
    };
    _publish(<MusicDeviceLibrary>[
      for (final MapEntry<String, String> e in wanted.entries)
        // 还没探完时按上次的结论；从没探过的先当在线（点了走既有的播放失败提示）。
        ?_library(e.key, e.value, online: known[e.key] ?? true),
    ]);
    await _publishDiscArt(dir);
    if (wanted.isEmpty) return;

    // 2. 探测；连得上且目录过期的重取。
    final List<InterconnectMusicHostStatus> statuses = await _hosts.statuses(
      force: force,
    );
    final Map<String, bool> online = <String, bool>{};
    for (final InterconnectMusicHostStatus s in statuses) {
      if (!wanted.containsKey(s.hostId)) continue;
      online[s.hostId] = s.reachable;
      final InterconnectMusicBrowser? browser = s.browser;
      if (!s.reachable) continue;
      if (browser == null) {
        // 连得上但不再提供音乐库：不是「离线」，直接撤下。
        await _drop(dir, s.hostId);
        continue;
      }
      final _Catalog? old = _catalogs[s.hostId];
      final int now = _now().millisecondsSinceEpoch;
      final bool current =
          old != null && now - old.fetchedAt < catalogTtl.inMilliseconds;
      // 目录没过期就不重取；上次对方还在认盘面图的，单独再问一次光盘。
      if (current && !old.discs.pending) continue;
      try {
        final _Catalog fresh = current
            ? old.withDiscs(await browser.catalogDiscs())
            : await _fetch(browser, old);
        _catalogs[s.hostId] = fresh;
        await _persist(_fileOf(dir, s.hostId), fresh);
      } on InterconnectMusicUnreachable {
        // 取到一半断了：按离线显示上一份。
        online[s.hostId] = false;
      } on InterconnectMusicHostError catch (e, st) {
        ErrorLogService.instance.log('InterconnectMusicCatalog.fetch', e, st);
      } on FormatException catch (e, st) {
        ErrorLogService.instance.log('InterconnectMusicCatalog.fetch', e, st);
      }
    }
    _publish(<MusicDeviceLibrary>[
      for (final MapEntry<String, String> e in wanted.entries)
        ?_library(e.key, e.value, online: online[e.key] ?? false),
    ]);
    await _publishDiscArt(dir);
  }

  /// 盘面图同时最多下几张（唱片墙一屏几十张）。
  final BoundedJobLimiter _discArtJobs = BoundedJobLimiter(4);

  static Directory _discDirOf(Directory dir, String hostId) => Directory(
    p.join(dir.path, 'discs', '${sha1.convert(utf8.encode(hostId))}'),
  );

  /// 盘面图的缓存文件名：专辑 + 版本标记，对方换了图就是另一个文件。
  static String _discFileOf(RemoteMusicDisc d) =>
      '${sha1.convert(utf8.encode('${d.albumId}\u0000${d.art}'))}';

  /// 把各设备的盘面图交给 [MusicDiscArtIndex]；离线设备只给已经下过的。换掉 / 撤下的图顺手删。
  Future<void> _publishDiscArt(Directory dir) async {
    final Map<String, MusicRemoteDiscArt> out = <String, MusicRemoteDiscArt>{};
    for (final MusicDeviceLibrary d in _devices) {
      final String hostId = d.device.hostKey;
      final Map<String, RemoteMusicDisc> wanted = <String, RemoteMusicDisc>{
        for (final RemoteMusicDisc r
            in _catalogs[hostId]?.discs.items ?? const [])
          if (r.art != null) _discFileOf(r): r,
      };
      final Directory folder = _discDirOf(dir, hostId);
      final Set<String> have = <String>{};
      if (await folder.exists()) {
        await for (final FileSystemEntity e in folder.list()) {
          final String name = p.basename(e.path);
          if (wanted.containsKey(name)) {
            have.add(name);
          } else if (e is File && p.extension(name) != '.tmp') {
            await _delete(e);
          }
        }
      }
      for (final MapEntry<String, RemoteMusicDisc> e in wanted.entries) {
        if (!d.device.online && !have.contains(e.key)) continue;
        final String path = p.join(folder.path, e.key);
        out.putIfAbsent(
          e.value.albumId,
          () => (
            path: path,
            fetch: () => _fetchDiscArt(d.device, e.value.albumId, path),
          ),
        );
      }
    }
    MusicDiscArtIndex.instance.publishRemote(out);
  }

  Future<bool> _fetchDiscArt(
    MusicDeviceSource device,
    String albumId,
    String path,
  ) => _discArtJobs.run(() async {
    try {
      final Uint8List bytes = await _hosts
          .browserHandle(device.hostKey, device.name)
          .discArtBytes(albumId);
      // 取图期间取消了配对 / 关掉了显示：不留它的图。
      if (bytes.isEmpty || !_catalogs.containsKey(device.hostKey)) return false;
      final File tmp = File('$path.tmp');
      await tmp.parent.create(recursive: true);
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(path);
      return true;
    } on InterconnectMusicUnreachable {
      return false;
    } on InterconnectMusicHostError catch (e, st) {
      ErrorLogService.instance.log('InterconnectMusicCatalog.discArt', e, st);
      return false;
    } on FileSystemException catch (e, st) {
      ErrorLogService.instance.log('InterconnectMusicCatalog.discArt', e, st);
      return false;
    }
  });

  Future<_Catalog> _fetch(
    InterconnectMusicBrowser browser,
    _Catalog? old,
  ) async {
    final List<RemoteMusicAlbum> albums = await _pages<RemoteMusicAlbum>(
      browser.catalogAlbums,
      kMusicDeviceCatalogAlbumLimit,
    );
    final List<RemoteMusicArtist> artists = await _pages<RemoteMusicArtist>(
      browser.catalogArtists,
      kMusicDeviceCatalogTrackLimit,
    );
    List<RemoteMusicTrack> tracks;
    try {
      tracks = await _pages<RemoteMusicTrack>(
        browser.catalogTracks,
        kMusicDeviceCatalogTrackLimit,
      );
    } on InterconnectMusicHostError catch (e) {
      if (e.status != 404) rethrow;
      tracks = await _tracksByAlbum(browser, albums, old);
    }
    return _Catalog(
      name: browser.displayName,
      fetchedAt: _now().millisecondsSinceEpoch,
      albums: albums,
      artists: artists,
      tracks: <RemoteMusicTrack>[
        for (final RemoteMusicTrack t in tracks)
          if (InterconnectMusicBrowser.playableOnHost(t)) t,
      ],
      discs: await browser.catalogDiscs(),
    );
  }

  static Future<List<T>> _pages<T>(
    Future<RemoteMusicPage<T>> Function(int offset) page,
    int limit,
  ) async {
    final List<T> out = <T>[];
    int? offset = 0;
    while (offset != null && out.length < limit) {
      final RemoteMusicPage<T> r = await page(offset);
      out.addAll(r.items);
      // 下一页必须前进，防止坏 host 把这里拖成死循环。
      final int? next = r.nextOffset;
      offset = next != null && next > offset ? next : null;
    }
    return out.length > limit ? out.sublist(0, limit) : out;
  }

  /// 旧版本设备：逐张专辑取曲目；专辑没变（条目逐字段相同）的沿用上一份。
  Future<List<RemoteMusicTrack>> _tracksByAlbum(
    InterconnectMusicBrowser browser,
    List<RemoteMusicAlbum> albums,
    _Catalog? old,
  ) async {
    final Map<String, String> oldAlbums = <String, String>{
      for (final RemoteMusicAlbum a in old?.albums ?? const [])
        a.id: jsonEncode(a.toJson()),
    };
    final Map<String, List<RemoteMusicTrack>> oldTracks =
        <String, List<RemoteMusicTrack>>{};
    for (final RemoteMusicTrack t in old?.tracks ?? const []) {
      final String? album = t.albumId;
      if (album != null) (oldTracks[album] ??= <RemoteMusicTrack>[]).add(t);
    }
    final List<RemoteMusicAlbum> wanted = albums
        .take(kMusicDeviceCatalogFallbackAlbumLimit)
        .toList();
    final List<List<RemoteMusicTrack>> out = <List<RemoteMusicTrack>>[
      for (final RemoteMusicAlbum _ in wanted) const <RemoteMusicTrack>[],
    ];
    int next = 0;
    Future<void> worker() async {
      while (next < wanted.length) {
        final int i = next++;
        final RemoteMusicAlbum a = wanted[i];
        final List<RemoteMusicTrack>? kept =
            oldAlbums[a.id] == jsonEncode(a.toJson()) ? oldTracks[a.id] : null;
        out[i] = kept ?? await browser.catalogAlbumTracks(a.id);
      }
    }

    await Future.wait(<Future<void>>[
      for (int i = 0; i < math.min(_kFallbackConcurrency, wanted.length); i++)
        worker(),
    ]);
    return <RemoteMusicTrack>[
      for (final List<RemoteMusicTrack> l in out) ...l,
    ].take(kMusicDeviceCatalogTrackLimit).toList();
  }

  MusicDeviceLibrary? _library(
    String hostId,
    String name, {
    required bool online,
  }) {
    final _Catalog? c = _catalogs[hostId];
    if (c == null) return null;
    final MusicDeviceSource device = MusicDeviceSource(
      hostKey: hostId,
      name: name,
      online: online,
    );
    final InterconnectMusicBrowser? connected = _hosts.connectedBrowser(hostId);
    for (final MusicDeviceLibrary d in _devices) {
      // 目录、状态、连着的浏览器都没变就还是同一个对象，页面不必重并。
      if (d.device == device &&
          identical(_built[hostId], c) &&
          (connected == null || identical(d.browser, connected))) {
        return d;
      }
    }
    _built[hostId] = c;
    return musicDeviceLibraryOf(
      device: device,
      browser: _hosts.browserHandle(hostId, name),
      albums: c.albums,
      artists: c.artists,
      tracks: c.tracks,
      discAlbumIds: <String>{
        for (final RemoteMusicDisc d in c.discs.items) d.albumId,
      },
    );
  }

  /// 各设备当前那份 [MusicDeviceLibrary] 是由哪份目录生成的。
  final Map<String, _Catalog> _built = <String, _Catalog>{};

  void _publish(List<MusicDeviceLibrary> next) {
    if (listEquals(next, _devices)) return;
    _devices = List<MusicDeviceLibrary>.unmodifiable(next);
    notifyListeners();
  }

  static String _fileOf(Directory dir, String hostId) =>
      p.join(dir.path, '${sha1.convert(utf8.encode(hostId))}.json');

  Future<void> _persist(String path, _Catalog catalog) async {
    try {
      await _writeInBackground(path, catalog);
    } on FileSystemException catch (e, st) {
      // 磁盘满 / 没权限：只是离线时列不出来，本次照常显示。
      ErrorLogService.instance.log('InterconnectMusicCatalog.persist', e, st);
    }
  }

  Future<void> _drop(Directory dir, String hostId) async {
    _catalogs.remove(hostId);
    _built.remove(hostId);
    await _delete(File(_fileOf(dir, hostId)));
    await _deleteTree(_discDirOf(dir, hostId));
  }

  /// 不再要的设备（取消配对 / 关掉显示）：内存与缓存文件都删，不留别的设备的曲库信息。
  Future<void> _dropExcept(Directory dir, Set<String> keep) async {
    for (final String id in _catalogs.keys.toList()) {
      if (keep.contains(id)) continue;
      _catalogs.remove(id);
      _built.remove(id);
    }
    _cacheChecked.removeWhere((String id) => !keep.contains(id));
    if (!await dir.exists()) return;
    final Set<String> files = <String>{
      for (final String id in keep) p.basename(_fileOf(dir, id)),
    };
    await for (final FileSystemEntity e in dir.list()) {
      if (e is File && !files.contains(p.basename(e.path))) await _delete(e);
    }
    final Directory discs = Directory(p.join(dir.path, 'discs'));
    if (!await discs.exists()) return;
    final Set<String> folders = <String>{
      for (final String id in keep) p.basename(_discDirOf(dir, id).path),
    };
    await for (final FileSystemEntity e in discs.list()) {
      if (e is Directory && !folders.contains(p.basename(e.path))) {
        await _deleteTree(e);
      }
    }
  }

  static Future<void> _deleteTree(Directory d) async {
    try {
      await d.delete(recursive: true);
    } on FileSystemException {
      // 本来就没有 / 正被占用：下一轮再删。
    }
  }

  static Future<void> _delete(File f) async {
    try {
      await f.delete();
    } on FileSystemException {
      // 本来就没有 / 正被占用：下一轮再删。
    }
  }
}

/// host 的元数据 → 曲库页用的形状。曲目是现造的远程曲目行，uid 就是 host 的 `track_uid`
/// （design-imusic-q1 选 a），与从这台设备的页面直接播时同一首。
MusicDeviceLibrary musicDeviceLibraryOf({
  required MusicDeviceSource device,
  required MusicServerBrowser browser,
  required List<RemoteMusicAlbum> albums,
  required List<RemoteMusicArtist> artists,
  required List<RemoteMusicTrack> tracks,
  Set<String> discAlbumIds = const <String>{},
}) {
  // 旧版本设备的曲目不带署名艺人 id：按专辑艺人、再按署名与艺人名全等归类。
  final Map<String, String> artistOfAlbum = <String, String>{
    for (final RemoteMusicAlbum a in albums) a.id: ?a.artistId,
  };
  final Map<String, String> artistByName = <String, String>{
    for (final RemoteMusicArtist a in artists) a.name: a.id,
  };
  List<String> artistIdsOf(RemoteMusicTrack t) => t.artistIds.isNotEmpty
      ? t.artistIds
      : <String>{
          ?artistOfAlbum[t.albumId],
          ?artistByName[t.artist],
        }.toList(growable: false);
  return MusicDeviceLibrary(
    device: device,
    browser: browser,
    discAlbumIds: discAlbumIds,
    albums: albums
        .map(InterconnectMusicBrowser.albumOfWire)
        .toList(growable: false),
    artists: artists
        .map(InterconnectMusicBrowser.artistOfWire)
        .toList(growable: false),
    tracks: <MusicDeviceTrack>[
      for (final RemoteMusicTrack t in tracks)
        (
          row: MusicRemoteTrackRow(
            trackUid: t.id,
            kind: MusicRemoteTrackKind.fushiHost.wire,
            sourceKey: device.hostKey,
            itemId: t.id,
            title: t.title,
            artist: t.artist,
            album: t.album,
            durationMs: t.durationMs,
            coverRef: musicHostCoverRefOf(t.coverRef, nsfw: t.nsfw),
            albumId: t.albumId,
            createdAt: 0,
            updatedAt: 0,
          ),
          artistIds: artistIdsOf(t),
        ),
    ],
  );
}
