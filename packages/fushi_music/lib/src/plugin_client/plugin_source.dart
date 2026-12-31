import 'dart:io';

import 'plugin_manager.dart';
import 'plugin_models.dart';
import 'plugin_result_cache.dart';
import 'plugin_runtime.dart';

/// 登录挑战里 `appUrl` 允许的自定义 scheme：只收各音乐平台 / 其账号体系的官方 App，宿主
/// 只在用户点按钮后外部打开。其它 scheme（file / content / intent / javascript …）一律丢弃。
const Set<String> kMusicPluginAppSchemes = <String>{
  'orpheus',
  'qqmusic',
  'mqqapi',
  'wtloginmqq',
  'kugou',
  'kuwo',
  'migu',
  'snssdk1128',
};

/// 艺人详情（[MusicPluginSource.artist]）。
typedef MusicPluginArtistDetail = ({
  MusicPluginArtist artist,
  List<MusicPluginAlbum> albums,
  List<MusicPluginTrack> tracks,
});

/// 某个插件的类型化能力调用（返回值按契约 §4 解析；形状不对抛 [MusicPluginException]）。
///
/// 插件给的封面 / 流地址都按其网络授权核对（每次结果整批一次 FFI）：越权的封面当没有，越权的
/// 流地址当不可播放。
class MusicPluginSource {
  MusicPluginSource(this._manager, this.pluginId);

  final MusicPluginManager _manager;
  final String pluginId;

  Future<(MusicPluginRuntime, Object?)> _call(
    MusicPluginCapability cap,
    Map<String, Object?> args,
  ) async {
    final MusicPluginRuntime inst = await _manager.runtime(pluginId);
    if (!inst.info.manifest.can(cap)) {
      throw MusicPluginException('插件不支持 ${cap.wire}', pluginId: pluginId);
    }
    final Object? v = await inst.invoke(cap.wire, args);
    // 登录 / 退出可能换了账号：缓存的推荐页、歌单（含「我喜欢」）都是上一个账号的。
    if (cap == MusicPluginCapability.login &&
        const <Object?>{'poll', 'submit', 'logout'}.contains(args['op'])) {
      await _manager.resultCache.clear(pluginId);
    }
    return (inst, v);
  }

  /// 只读能力的结果：先按契约解析（解析不过的不缓存），再写缓存（后台 isolate，几十毫秒；写完才
  /// 返回，不留没收尾的后台写）。写缓存失败只记日志，不影响这次结果。
  Future<T> _fetchAndRemember<T>(
    MusicPluginCapability cap,
    Map<String, Object?> args,
    String key,
    Future<T> Function(MusicPluginRuntime inst, Object? v) parse,
  ) async {
    // 取之前记下缓存代次：取的过程中登录状态变了（缓存被清），这份结果属于旧账号，不写。
    final MusicPluginResultCache cache = _manager.resultCache;
    final int generation = cache.generationOf(pluginId);
    final (MusicPluginRuntime inst, Object? v) = await _call(cap, args);
    final T result = await parse(inst, v);
    // 借用的上锁插件不在本机留结果。
    if (_manager.isGuest(pluginId)) return result;
    try {
      await cache.write(pluginId, key, v, generation: generation);
    } on FileSystemException catch (e) {
      _manager.hostLog(pluginId, 'warn', '写结果缓存失败（$key）：$e');
    }
    return result;
  }

  /// 上次成功的结果（[MusicPluginResultCache]），照常解析与核对封面；没有缓存返回 null。
  /// 插件已不可用（卸载 / 停用）、不再声明该能力时也返回 null。
  Future<T?> _cached<T>(
    MusicPluginCapability cap,
    String key,
    Future<T> Function(MusicPluginRuntime inst, Object? v) parse,
  ) async {
    if (_manager.isGuest(pluginId)) return null;
    final Object? raw = await _manager.resultCache.read(pluginId, key);
    if (raw == null) return null;
    final MusicPluginRuntime inst = await _manager.runtime(pluginId);
    if (!inst.info.manifest.can(cap)) return null;
    return parse(inst, raw);
  }

  Map<String, Object?> _object(Object? v, String what) {
    if (v is Map<Object?, Object?>) return v.cast<String, Object?>();
    throw MusicPluginException('插件 $what 返回值不是对象', pluginId: pluginId);
  }

  /// 整批核对封面地址（授权 + 主机解析不落私网），返回查表函数（越权 / 解析不过 / 缺失 → null）。
  Future<String? Function(String?)> _covers(
    MusicPluginRuntime inst,
    Iterable<String?> urls,
  ) async {
    final Map<String, String> ok = await inst.checkCoverUrls(
      urls.whereType<String>(),
    );
    return (String? url) => url == null ? null : ok[url];
  }

  /// 媒体地址交给播放器前：授权、请求头白名单、解析核对与逐跳重定向核对（见
  /// [MusicPluginRuntime.resolveMediaStream]）；任一不过都报错，不静默放行。
  Future<({String url, Map<String, String> headers})> _media(
    MusicPluginRuntime inst,
    String url,
    Map<String, String> headers,
    String what,
  ) async {
    try {
      return await inst.resolveMediaStream(url, headers);
    } on MusicPluginHttpException catch (e) {
      throw MusicPluginException('$what不可用：${e.message}', pluginId: pluginId);
    }
  }

  Future<(MusicPluginRuntime, Map<String, Object?>)> _search(
    MusicPluginSearchType type,
    String query,
    int page,
    int pageSize,
  ) async {
    final (MusicPluginRuntime inst, Object? v) = await _call(
      MusicPluginCapability.search,
      <String, Object?>{
        'query': query,
        'type': type.wire,
        'page': page,
        'pageSize': pageSize,
      },
    );
    final Map<String, Object?> r = _object(v, 'search');
    if (r['items'] is! List<Object?>) {
      throw MusicPluginException('插件 search 返回值缺 items', pluginId: pluginId);
    }
    return (inst, r);
  }

  MusicPluginPage<T> _page<T>(Map<String, Object?> r, List<T> items) =>
      MusicPluginPage<T>(
        items: items,
        hasMore: r['hasMore'] == true,
        total: (r['total'] as num?)?.toInt(),
      );

  Future<MusicPluginPage<MusicPluginTrack>> searchTracks(
    String query, {
    int page = 0,
    int pageSize = 30,
  }) async {
    final (MusicPluginRuntime inst, Map<String, Object?> r) = await _search(
      MusicPluginSearchType.song,
      query,
      page,
      pageSize,
    );
    final List<MusicPluginTrack> tracks = MusicPluginTrack.listFrom(r['items']);
    final String? Function(String?) cover = await _covers(
      inst,
      tracks.map((MusicPluginTrack t) => t.coverUrl),
    );
    return _page(r, _withTrackCovers(tracks, cover));
  }

  Future<MusicPluginPage<MusicPluginAlbum>> searchAlbums(
    String query, {
    int page = 0,
    int pageSize = 30,
  }) async {
    final (MusicPluginRuntime inst, Map<String, Object?> r) = await _search(
      MusicPluginSearchType.album,
      query,
      page,
      pageSize,
    );
    final List<MusicPluginAlbum> albums = MusicPluginAlbum.listFrom(r['items']);
    final String? Function(String?) cover = await _covers(
      inst,
      albums.map((MusicPluginAlbum a) => a.coverUrl),
    );
    return _page(r, _withAlbumCovers(albums, cover));
  }

  Future<MusicPluginPage<MusicPluginArtist>> searchArtists(
    String query, {
    int page = 0,
    int pageSize = 30,
  }) async {
    final (MusicPluginRuntime inst, Map<String, Object?> r) = await _search(
      MusicPluginSearchType.artist,
      query,
      page,
      pageSize,
    );
    final List<MusicPluginArtist> artists = MusicPluginArtist.listFrom(
      r['items'],
    );
    final String? Function(String?) cover = await _covers(
      inst,
      artists.map((MusicPluginArtist a) => a.coverUrl),
    );
    return _page(r, <MusicPluginArtist>[
      for (final MusicPluginArtist a in artists) a.withCover(cover(a.coverUrl)),
    ]);
  }

  Future<MusicPluginPage<MusicPluginPlaylist>> searchPlaylists(
    String query, {
    int page = 0,
    int pageSize = 30,
  }) async {
    final (MusicPluginRuntime inst, Map<String, Object?> r) = await _search(
      MusicPluginSearchType.playlist,
      query,
      page,
      pageSize,
    );
    final List<MusicPluginPlaylist> lists = MusicPluginPlaylist.listFrom(
      r['items'],
    );
    final String? Function(String?) cover = await _covers(
      inst,
      lists.map((MusicPluginPlaylist p) => p.coverUrl),
    );
    return _page(r, <MusicPluginPlaylist>[
      for (final MusicPluginPlaylist p in lists) _withPlaylistCover(p, cover),
    ]);
  }

  /// 推荐页：整批核对全部封面一次。空段、未知种类的段丢弃。
  /// [refresh] = 用户点了「换一批」：插件可以借此换掉可替换的段（推荐歌单等），
  /// 每日推荐这类按天固定的内容照旧。
  Future<List<MusicPluginHomeSection>> home({bool refresh = false}) =>
      _fetchAndRemember(
        MusicPluginCapability.home,
        <String, Object?>{if (refresh) 'refresh': true},
        MusicPluginResultCache.keyOf('home'),
        _parseHome,
      );

  /// 上次的推荐页（见 [_cached]）。
  Future<List<MusicPluginHomeSection>?> cachedHome() => _cached(
    MusicPluginCapability.home,
    MusicPluginResultCache.keyOf('home'),
    _parseHome,
  );

  Future<List<MusicPluginHomeSection>> _parseHome(
    MusicPluginRuntime inst,
    Object? v,
  ) async {
    // 段的「查看全部」条件只对声明了 browse 的插件有意义（列表靠 browse 的 list 取）。
    final bool canBrowse = inst.info.manifest.can(MusicPluginCapability.browse);
    final Object? raw = _object(v, 'home')['sections'];
    if (raw is! List<Object?>) {
      throw MusicPluginException('插件 home 返回值缺 sections', pluginId: pluginId);
    }
    final List<MusicPluginHomeSection> parsed = <MusicPluginHomeSection>[];
    for (final Object? e in raw) {
      if (parsed.length >= MusicPluginHomeSection.maxSections) break;
      if (e is! Map<Object?, Object?>) continue;
      final Object? id = e['id'];
      final Object? title = e['title'];
      final MusicPluginHomeKind? kind = MusicPluginHomeKind.parse(e['kind']);
      if (id is! String || title is! String || kind == null) continue;
      final List<Object> items = switch (kind) {
        MusicPluginHomeKind.tracks => MusicPluginTrack.listFrom(e['items']),
        MusicPluginHomeKind.playlists => MusicPluginPlaylist.listFrom(
          e['items'],
        ),
        MusicPluginHomeKind.albums => MusicPluginAlbum.listFrom(e['items']),
      };
      if (items.isEmpty) continue;
      final Object? subtitle = e['subtitle'];
      final Object? more = e['more'];
      parsed.add(
        MusicPluginHomeSection(
          id: id,
          title: title,
          subtitle: subtitle is String && subtitle.isNotEmpty ? subtitle : null,
          kind: kind,
          items: items.take(MusicPluginHomeSection.maxItems).toList(),
          more: canBrowse && more is Map<Object?, Object?>
              ? MusicPluginBrowseQuery.fromJson(more)
              : null,
        ),
      );
    }
    final String? Function(String?) cover = await _covers(inst, <String?>[
      for (final MusicPluginHomeSection s in parsed)
        for (final Object x in s.items)
          switch (x) {
            MusicPluginTrack t => t.coverUrl,
            MusicPluginPlaylist p => p.coverUrl,
            MusicPluginAlbum a => a.coverUrl,
            _ => null,
          },
    ]);
    return <MusicPluginHomeSection>[
      for (final MusicPluginHomeSection s in parsed)
        MusicPluginHomeSection(
          id: s.id,
          title: s.title,
          subtitle: s.subtitle,
          kind: s.kind,
          more: s.more,
          items: switch (s.kind) {
            MusicPluginHomeKind.tracks => _withTrackCovers(
              s.items.cast<MusicPluginTrack>(),
              cover,
            ),
            MusicPluginHomeKind.playlists => <MusicPluginPlaylist>[
              for (final MusicPluginPlaylist p
                  in s.items.cast<MusicPluginPlaylist>())
                _withPlaylistCover(p, cover),
            ],
            MusicPluginHomeKind.albums => _withAlbumCovers(
              s.items.cast<MusicPluginAlbum>(),
              cover,
            ),
          },
        ),
    ];
  }

  /// 已登录账号的歌单（自建 + 收藏）；未登录时插件返回空页。
  Future<MusicPluginPage<MusicPluginPlaylist>> library({
    int page = 0,
    int pageSize = 50,
  }) async {
    final (MusicPluginRuntime inst, Object? v) = await _call(
      MusicPluginCapability.library,
      <String, Object?>{'page': page, 'pageSize': pageSize},
    );
    final Map<String, Object?> r = _object(v, 'library');
    final List<MusicPluginPlaylist> lists = MusicPluginPlaylist.listFrom(
      r['items'],
    );
    final String? Function(String?) cover = await _covers(
      inst,
      lists.map((MusicPluginPlaylist p) => p.coverUrl),
    );
    return _page(r, <MusicPluginPlaylist>[
      for (final MusicPluginPlaylist p in lists) _withPlaylistCover(p, cover),
    ]);
  }

  Future<({MusicPluginAlbum album, List<MusicPluginTrack> tracks})> album(
    String id,
  ) => _fetchAndRemember(
    MusicPluginCapability.album,
    <String, Object?>{'id': id},
    MusicPluginResultCache.keyOf('album', id),
    _parseAlbum,
  );

  /// 上次的专辑详情（见 [_cached]）。
  Future<({MusicPluginAlbum album, List<MusicPluginTrack> tracks})?>
  cachedAlbum(String id) => _cached(
    MusicPluginCapability.album,
    MusicPluginResultCache.keyOf('album', id),
    _parseAlbum,
  );

  Future<({MusicPluginAlbum album, List<MusicPluginTrack> tracks})> _parseAlbum(
    MusicPluginRuntime inst,
    Object? v,
  ) async {
    final Map<String, Object?> r = _object(v, 'album');
    final MusicPluginAlbum? album = MusicPluginAlbum.detailFromJson(r['album']);
    if (album == null) {
      throw MusicPluginException('插件 album 返回值缺 album', pluginId: pluginId);
    }
    final List<MusicPluginTrack> tracks = MusicPluginTrack.listFrom(
      r['tracks'],
    );
    final String? Function(String?) cover = await _covers(inst, <String?>[
      album.coverUrl,
      ...tracks.map((MusicPluginTrack t) => t.coverUrl),
      ...album.related.map((MusicPluginRelatedAlbum r) => r.album.coverUrl),
    ]);
    final MusicPluginAlbum clean = album.withCover(
      cover(album.coverUrl),
      related: <MusicPluginRelatedAlbum>[
        for (final MusicPluginRelatedAlbum r in album.related)
          MusicPluginRelatedAlbum(
            album: r.album.withCover(cover(r.album.coverUrl)),
            label: r.label,
          ),
      ],
    );
    return (
      album: clean,
      tracks: _withTrackCovers(
        tracks,
        cover,
        albumId: clean.id,
        albumTitle: clean.title,
        albumCover: clean.coverUrl,
      ),
    );
  }

  Future<({MusicPluginPlaylist playlist, List<MusicPluginTrack> tracks})>
  playlist(String id) => _fetchAndRemember(
    MusicPluginCapability.playlist,
    <String, Object?>{'id': id},
    MusicPluginResultCache.keyOf('playlist', id),
    _parsePlaylist,
  );

  /// 上次的歌单详情（见 [_cached]）。
  Future<({MusicPluginPlaylist playlist, List<MusicPluginTrack> tracks})?>
  cachedPlaylist(String id) => _cached(
    MusicPluginCapability.playlist,
    MusicPluginResultCache.keyOf('playlist', id),
    _parsePlaylist,
  );

  Future<({MusicPluginPlaylist playlist, List<MusicPluginTrack> tracks})>
  _parsePlaylist(MusicPluginRuntime inst, Object? v) async {
    final Map<String, Object?> r = _object(v, 'playlist');
    final MusicPluginPlaylist? p = MusicPluginPlaylist.fromJson(r['playlist']);
    if (p == null) {
      throw MusicPluginException(
        '插件 playlist 返回值缺 playlist',
        pluginId: pluginId,
      );
    }
    final List<MusicPluginTrack> tracks = MusicPluginTrack.listFrom(
      r['tracks'],
    );
    final String? Function(String?) cover = await _covers(inst, <String?>[
      p.coverUrl,
      ...tracks.map((MusicPluginTrack t) => t.coverUrl),
    ]);
    return (
      playlist: _withPlaylistCover(p, cover),
      tracks: _withTrackCovers(tracks, cover),
    );
  }

  Future<MusicPluginArtistDetail> artist(String id) => _fetchAndRemember(
    MusicPluginCapability.artist,
    <String, Object?>{'id': id},
    MusicPluginResultCache.keyOf('artist', id),
    _parseArtist,
  );

  /// 上次的艺人详情（见 [_cached]）。
  Future<MusicPluginArtistDetail?> cachedArtist(String id) => _cached(
    MusicPluginCapability.artist,
    MusicPluginResultCache.keyOf('artist', id),
    _parseArtist,
  );

  Future<MusicPluginArtistDetail> _parseArtist(
    MusicPluginRuntime inst,
    Object? v,
  ) async {
    final Map<String, Object?> r = _object(v, 'artist');
    final MusicPluginArtist? a = MusicPluginArtist.fromJson(r['artist']);
    if (a == null) {
      throw MusicPluginException('插件 artist 返回值缺 artist', pluginId: pluginId);
    }
    final List<MusicPluginAlbum> albums = MusicPluginAlbum.listFrom(
      r['albums'],
    );
    final List<MusicPluginTrack> tracks = MusicPluginTrack.listFrom(
      r['tracks'],
    ).take(maxArtistHotTracks).toList();
    final String? Function(String?) cover = await _covers(inst, <String?>[
      a.coverUrl,
      ...albums.map((MusicPluginAlbum x) => x.coverUrl),
      ...tracks.map((MusicPluginTrack t) => t.coverUrl),
    ]);
    return (
      artist: a.withCover(cover(a.coverUrl)),
      albums: _withAlbumCovers(albums, cover),
      tracks: _withTrackCovers(tracks, cover),
    );
  }

  /// 艺人热门曲上限（契约 §4：`artist` 的 tracks）。
  static const int maxArtistHotTracks = 50;

  /// 艺人专辑分页（`artistAlbums`）。
  Future<MusicPluginPage<MusicPluginAlbum>> artistAlbums(
    String artistId, {
    int page = 0,
    int pageSize = 30,
  }) async {
    final (MusicPluginRuntime inst, Object? v) = await _call(
      MusicPluginCapability.artistAlbums,
      <String, Object?>{'id': artistId, 'page': page, 'pageSize': pageSize},
    );
    final Map<String, Object?> r = _pageObject(v, 'artistAlbums');
    final List<MusicPluginAlbum> albums = MusicPluginAlbum.listFrom(r['items']);
    final String? Function(String?) cover = await _covers(
      inst,
      albums.map((MusicPluginAlbum a) => a.coverUrl),
    );
    return _page(r, _withAlbumCovers(albums, cover));
  }

  /// 艺人 MV 分页（`artistMvs`）。
  Future<MusicPluginPage<MusicPluginMv>> artistMvs(
    String artistId, {
    int page = 0,
    int pageSize = 30,
  }) async {
    final (MusicPluginRuntime inst, Object? v) = await _call(
      MusicPluginCapability.artistMvs,
      <String, Object?>{'id': artistId, 'page': page, 'pageSize': pageSize},
    );
    final Map<String, Object?> r = _pageObject(v, 'artistMvs');
    final List<MusicPluginMv> mvs = MusicPluginMv.listFrom(r['items']);
    final String? Function(String?) cover = await _covers(
      inst,
      mvs.map((MusicPluginMv m) => m.coverUrl),
    );
    return _page(r, <MusicPluginMv>[
      for (final MusicPluginMv m in mvs) m.withCover(cover(m.coverUrl)),
    ]);
  }

  /// MV 取流（`mvStream`）：地址同样必须在插件网络授权内（`purpose = media`）。
  Future<MusicPluginMvStream> mvStream(
    String mvId, {
    MusicPluginQuality quality = MusicPluginQuality.high,
  }) async {
    final (MusicPluginRuntime inst, Object? v) = await _call(
      MusicPluginCapability.mvStream,
      <String, Object?>{'id': mvId, 'quality': quality.wire},
    );
    final MusicPluginMvStream? s = MusicPluginMvStream.fromJson(v);
    if (s == null) {
      throw MusicPluginException('插件没有给出 MV 播放地址', pluginId: pluginId);
    }
    final ({String url, Map<String, String> headers}) m = await _media(
      inst,
      s.url,
      s.headers,
      'MV 地址',
    );
    return MusicPluginMvStream(
      url: m.url,
      headers: m.headers,
      expiresAt: s.expiresAt,
      width: s.width,
      height: s.height,
    );
  }

  /// 浏览的筛选项定义（分类目录 / 排序 / 开关 / 单选）。插件没给的部分为空。
  Future<MusicPluginBrowseSchema> browseSchema() async {
    final (MusicPluginRuntime _, Object? v) = await _call(
      MusicPluginCapability.browse,
      const <String, Object?>{'op': 'schema'},
    );
    return MusicPluginBrowseSchema.fromJson(_object(v, 'browse schema'));
  }

  /// 按 [query] 取浏览列表的第 [page] 页（0 起）。条目种类由插件的 `kind` 决定（缺省专辑），
  /// 坏条目丢弃；封面整批核对一次。
  Future<MusicPluginBrowseResult> browseList(
    MusicPluginBrowseQuery query, {
    int page = 0,
    int pageSize = 30,
  }) async {
    final (MusicPluginRuntime inst, Object? v) = await _call(
      MusicPluginCapability.browse,
      <String, Object?>{
        'op': 'list',
        'query': query.toJson(),
        'page': page,
        'pageSize': pageSize,
      },
    );
    final Map<String, Object?> r = _object(v, 'browse list');
    if (r['items'] is! List<Object?>) {
      throw MusicPluginException(
        '插件 browse list 返回值缺 items',
        pluginId: pluginId,
      );
    }
    final MusicPluginHomeKind kind = r['kind'] == null
        ? MusicPluginHomeKind.albums
        : MusicPluginHomeKind.parse(r['kind']) ??
              (throw MusicPluginException(
                '插件 browse list 的 kind 不认识',
                pluginId: pluginId,
              ));
    final List<Object> items = switch (kind) {
      MusicPluginHomeKind.tracks => MusicPluginTrack.listFrom(r['items']),
      MusicPluginHomeKind.playlists => MusicPluginPlaylist.listFrom(r['items']),
      MusicPluginHomeKind.albums => MusicPluginAlbum.listFrom(r['items']),
    };
    final String? Function(String?) cover = await _covers(inst, <String?>[
      for (final Object x in items)
        switch (x) {
          MusicPluginTrack t => t.coverUrl,
          MusicPluginPlaylist p => p.coverUrl,
          MusicPluginAlbum a => a.coverUrl,
          _ => null,
        },
    ]);
    return MusicPluginBrowseResult(
      kind: kind,
      items: switch (kind) {
        MusicPluginHomeKind.tracks => _withTrackCovers(
          items.cast<MusicPluginTrack>(),
          cover,
        ),
        MusicPluginHomeKind.playlists => <MusicPluginPlaylist>[
          for (final MusicPluginPlaylist p in items.cast<MusicPluginPlaylist>())
            _withPlaylistCover(p, cover),
        ],
        MusicPluginHomeKind.albums => _withAlbumCovers(
          items.cast<MusicPluginAlbum>(),
          cover,
        ),
      },
      // 续页只认插件的 hasMore：空页（插件过滤 / 宿主丢掉坏条目）不等于到头，见 MusicPluginPager。
      hasMore: r['hasMore'] == true,
      total: _countOf(r['total']),
    );
  }

  /// 分类目录 [facet]（schema 的 facets 之一）的第 [page] 页；[query] 非空时按名字过滤。
  /// 条目的 facet 一律按请求的 [facet] 记（插件给别的也不认）。
  Future<MusicPluginPage<MusicPluginCatalogEntry>> browseCatalog(
    String facet, {
    String? query,
    int page = 0,
    int pageSize = 60,
  }) async {
    final (
      MusicPluginRuntime _,
      Object? v,
    ) = await _call(MusicPluginCapability.browse, <String, Object?>{
      'op': 'catalog',
      'facet': facet,
      if (query != null && query.trim().isNotEmpty) 'query': query.trim(),
      'page': page,
      'pageSize': pageSize,
    });
    final Map<String, Object?> r = _object(v, 'browse catalog');
    final Object? raw = r['items'];
    if (raw is! List<Object?>) {
      throw MusicPluginException(
        '插件 browse catalog 返回值缺 items',
        pluginId: pluginId,
      );
    }
    final List<MusicPluginCatalogEntry> entries = <MusicPluginCatalogEntry>[];
    final Set<String> seen = <String>{};
    for (final Object? e in raw) {
      if (e is! Map<Object?, Object?>) continue;
      final MusicPluginTag? tag = MusicPluginTag.fromJson(<String, Object?>{
        'facet': facet,
        'id': e['id'],
        'name': e['name'],
      });
      if (tag == null || !seen.add(tag.id)) continue;
      entries.add(
        MusicPluginCatalogEntry(tag: tag, count: _countOf(e['count'])),
      );
    }
    return MusicPluginPage<MusicPluginCatalogEntry>(
      items: entries,
      hasMore: r['hasMore'] == true,
      total: _countOf(r['total']),
    );
  }

  static int? _countOf(Object? v) =>
      v is num && v.isFinite && v >= 0 ? v.toInt() : null;

  /// 搜索最佳匹配（`searchBest`）；插件不支持或返回 null 时为 [MusicPluginSearchBest.none]。
  Future<MusicPluginSearchBest> searchBest(String query) async {
    final MusicPluginRuntime probe = await _manager.runtime(pluginId);
    if (!probe.info.manifest.can(MusicPluginCapability.searchBest)) {
      return MusicPluginSearchBest.none;
    }
    final (MusicPluginRuntime inst, Object? v) = await _call(
      MusicPluginCapability.searchBest,
      <String, Object?>{'query': query},
    );
    if (v == null) return MusicPluginSearchBest.none;
    final Map<String, Object?> r = _object(v, 'searchBest');
    final MusicPluginArtist? artist = MusicPluginArtist.fromJson(r['artist']);
    final MusicPluginPlaylist? playlist = MusicPluginPlaylist.fromJson(
      r['playlist'],
    );
    final MusicPluginAlbum? album = MusicPluginAlbum.fromJson(r['album']);
    final String? Function(String?) cover = await _covers(inst, <String?>[
      artist?.coverUrl,
      playlist?.coverUrl,
      album?.coverUrl,
    ]);
    return MusicPluginSearchBest(
      artist: artist?.withCover(cover(artist.coverUrl)),
      playlist: playlist == null ? null : _withPlaylistCover(playlist, cover),
      album: album?.withCover(cover(album.coverUrl)),
    );
  }

  /// 已登录账号的喜欢集合（`like` 的 `op: 'list'`）；未登录时插件返回 null，这里也返回 null。
  /// 歌单封面照常按网络授权核对。
  Future<MusicPluginLikes?> likes() async {
    final (MusicPluginRuntime inst, Object? v) = await _call(
      MusicPluginCapability.like,
      const <String, Object?>{'op': 'list'},
    );
    if (v == null) return null;
    final MusicPluginLikes? r = MusicPluginLikes.fromJson(v);
    if (r == null) {
      throw MusicPluginException('插件 like 返回值缺 ids', pluginId: pluginId);
    }
    final MusicPluginPlaylist? p = r.playlist;
    if (p == null) return r;
    return MusicPluginLikes(
      trackIds: r.trackIds,
      playlist: _withPlaylistCover(
        p,
        await _covers(inst, <String?>[p.coverUrl]),
      ),
    );
  }

  /// 在平台上喜欢 / 取消喜欢一首（`like` 的 `op: 'set'`）。失败（含未登录）抛
  /// [MusicPluginException]，消息给用户看。
  Future<void> setLiked(String trackId, {required bool liked}) async {
    await _call(MusicPluginCapability.like, <String, Object?>{
      'op': 'set',
      'id': trackId,
      'liked': liked,
    });
  }

  /// 新建歌单（`playlistEdit` 的 `op: 'create'`），可顺带放入 [trackIds]。返回新歌单，封面照常
  /// 按网络授权核对。失败（含未登录）抛 [MusicPluginException]，消息给用户看。
  Future<MusicPluginPlaylist> createPlaylist(
    String name, {
    String? description,
    List<String> trackIds = const <String>[],
  }) async {
    final (
      MusicPluginRuntime inst,
      Object? v,
    ) = await _call(MusicPluginCapability.playlistEdit, <String, Object?>{
      'op': 'create',
      'name': name,
      'description': ?description,
      if (trackIds.isNotEmpty) 'trackIds': trackIds,
    });
    final Map<String, Object?> r = _object(v, 'playlistEdit');
    final MusicPluginPlaylist? p = MusicPluginPlaylist.fromJson(r['playlist']);
    if (p == null) {
      throw MusicPluginException(
        '插件 playlistEdit 返回值缺 playlist',
        pluginId: pluginId,
      );
    }
    return _withPlaylistCover(p, await _covers(inst, <String?>[p.coverUrl]));
  }

  /// 往歌单里加歌（`playlistEdit` 的 `op: 'add'`）。失败抛 [MusicPluginException]。
  Future<void> addToPlaylist(String playlistId, List<String> trackIds) async {
    await _call(MusicPluginCapability.playlistEdit, <String, Object?>{
      'op': 'add',
      'playlistId': playlistId,
      'trackIds': trackIds,
    });
  }

  /// 从歌单里删歌（`playlistEdit` 的 `op: 'remove'`）。失败抛 [MusicPluginException]。
  Future<void> removeFromPlaylist(
    String playlistId,
    List<String> trackIds,
  ) async {
    await _call(MusicPluginCapability.playlistEdit, <String, Object?>{
      'op': 'remove',
      'playlistId': playlistId,
      'trackIds': trackIds,
    });
  }

  /// 删除歌单（`playlistEdit` 的 `op: 'delete'`）。失败抛 [MusicPluginException]。
  Future<void> deletePlaylist(String playlistId) async {
    await _call(MusicPluginCapability.playlistEdit, <String, Object?>{
      'op': 'delete',
      'playlistId': playlistId,
    });
  }

  /// 电台的下一批（`radio` 的 `op: 'next'`）：无 [seedTrackId] 是个人电台，有则以它为种子；
  /// [count] 只是建议值。曲目最多 [MusicPluginRadioBatch.maxTracks] 首、坏项丢弃，封面按网络
  /// 授权核对；空批表示没有更多。
  Future<MusicPluginRadioBatch> radioNext({
    String? seedTrackId,
    int? count,
  }) async {
    final (MusicPluginRuntime inst, Object? v) = await _call(
      MusicPluginCapability.radio,
      <String, Object?>{
        'op': 'next',
        'seedTrackId': ?seedTrackId,
        'count': ?count,
      },
    );
    final MusicPluginRadioBatch? b = MusicPluginRadioBatch.fromJson(v);
    if (b == null) {
      throw MusicPluginException('插件 radio 返回值缺 tracks', pluginId: pluginId);
    }
    final String? Function(String?) cover = await _covers(
      inst,
      b.tracks.map((MusicPluginTrack t) => t.coverUrl),
    );
    return MusicPluginRadioBatch(
      title: b.title,
      tracks: _withTrackCovers(b.tracks, cover),
    );
  }

  /// 不再推荐这首（`radio` 的 `op: 'trash'`）。失败（含未登录）抛 [MusicPluginException]。
  Future<void> radioTrash(String trackId) async {
    await _call(MusicPluginCapability.radio, <String, Object?>{
      'op': 'trash',
      'id': trackId,
    });
  }

  /// 相似艺人（`artistSimilar`），最多 [maxSimilarArtists] 位，坏项丢弃，封面按网络授权核对。
  Future<List<MusicPluginArtist>> similarArtists(String artistId) async {
    final (MusicPluginRuntime inst, Object? v) = await _call(
      MusicPluginCapability.artistSimilar,
      <String, Object?>{'id': artistId},
    );
    final Map<String, Object?> r = _pageObject(v, 'artistSimilar');
    final List<MusicPluginArtist> artists = MusicPluginArtist.listFrom(
      r['items'],
    ).take(maxSimilarArtists).toList();
    final String? Function(String?) cover = await _covers(
      inst,
      artists.map((MusicPluginArtist a) => a.coverUrl),
    );
    return <MusicPluginArtist>[
      for (final MusicPluginArtist a in artists) a.withCover(cover(a.coverUrl)),
    ];
  }

  /// 相似艺人上限（契约 §4：`artistSimilar`）。
  static const int maxSimilarArtists = 50;

  /// 收藏 / 取消收藏歌单、专辑，关注 / 取消关注艺人（`collect` 的 `op: 'set'`）。失败（含未登录）
  /// 抛 [MusicPluginException]，消息给用户看。
  Future<void> setCollected(
    MusicPluginCollectType type,
    String id, {
    required bool on,
  }) async {
    await _call(MusicPluginCapability.collect, <String, Object?>{
      'op': 'set',
      'type': type.wire,
      'id': id,
      'on': on,
    });
  }

  /// 分页返回值：必须是带 items 数组的对象。
  Map<String, Object?> _pageObject(Object? v, String what) {
    final Map<String, Object?> r = _object(v, what);
    if (r['items'] is! List<Object?>) {
      throw MusicPluginException('插件 $what 返回值缺 items', pluginId: pluginId);
    }
    return r;
  }

  /// 取流：地址必须在插件网络授权内（`purpose = media`），否则当不可播放。
  Future<MusicPluginStream> stream(
    String trackId, {
    MusicPluginQuality quality = MusicPluginQuality.high,
  }) async {
    final (MusicPluginRuntime inst, Object? v) = await _call(
      MusicPluginCapability.stream,
      <String, Object?>{'id': trackId, 'quality': quality.wire},
    );
    final MusicPluginStream? s = MusicPluginStream.fromJson(v);
    if (s == null) {
      throw MusicPluginException('插件没有给出播放地址', pluginId: pluginId);
    }
    final ({String url, Map<String, String> headers}) m = await _media(
      inst,
      s.url,
      s.headers,
      '播放地址',
    );
    return MusicPluginStream(
      url: m.url,
      headers: m.headers,
      expiresAt: s.expiresAt,
      codec: s.codec,
      bitrateKbps: s.bitrateKbps,
      sampleRate: s.sampleRate,
      bitDepth: s.bitDepth,
      sizeBytes: s.sizeBytes,
      trialStartMs: s.trialStartMs,
      trialEndMs: s.trialEndMs,
    );
  }

  /// 歌词；没有返回 null。
  Future<MusicPluginLyrics?> lyrics(String trackId) async {
    final (_, Object? v) = await _call(
      MusicPluginCapability.lyrics,
      <String, Object?>{'id': trackId},
    );
    return v == null ? null : MusicPluginLyrics.fromJson(v);
  }

  /// 歌词来源：按曲目信息搜候选（最多前 20 条，坏项丢弃）。[query] 由宿主生成，插件愿意
  /// 可忽略自拼。空列表 = 没有。
  Future<List<MusicPluginLyricsCandidate>> lyricsSearch(
    String title, {
    String? artist,
    String? album,
    int? durationMs,
    String? query,
  }) async {
    final (
      _,
      Object? v,
    ) = await _call(MusicPluginCapability.lyricsSearch, <String, Object?>{
      'query': query ?? (artist == null ? title : '$title $artist'),
      'title': title,
      'artist': ?artist,
      'album': ?album,
      'durationMs': ?durationMs,
    });
    if (v == null) return const <MusicPluginLyricsCandidate>[];
    return MusicPluginLyricsCandidate.listFrom(
      _object(v, 'lyricsSearch')['items'],
    );
  }

  /// 歌词来源：按候选的 [ref] 取词（原文必有，译文可选）。插件返回 null / 没有可用原文 =
  /// null（「没有」）；插件抛错照常抛 [MusicPluginException]。
  Future<MusicPluginLyrics?> lyricsFetch(Object ref) async {
    final (_, Object? v) = await _call(
      MusicPluginCapability.lyricsFetch,
      <String, Object?>{'ref': ref},
    );
    return v == null ? null : MusicPluginLyrics.fromJson(v);
  }

  /// 当前账号状态；插件不支持登录时恒为未登录。
  Future<MusicPluginAccount> account() async {
    final MusicPluginRuntime inst = await _manager.runtime(pluginId);
    if (!inst.info.manifest.can(MusicPluginCapability.account)) {
      return MusicPluginAccount.anonymous;
    }
    final (_, Object? v) = await _call(
      MusicPluginCapability.account,
      const <String, Object?>{},
    );
    return MusicPluginAccount.fromJson(v);
  }

  /// 插件提供的登录方式（[platform] = `windows` / `macos` / `linux` / `android`）。
  Future<List<MusicPluginLoginMethod>> loginMethods(String platform) async {
    final (_, Object? v) = await _call(
      MusicPluginCapability.login,
      <String, Object?>{'op': 'methods', 'platform': platform},
    );
    return MusicPluginLoginMethod.listFrom(v);
  }

  Future<MusicPluginLoginChallenge> loginBegin(
    String method,
    String platform,
  ) => _challenge(<String, Object?>{
    'op': 'begin',
    'method': method,
    'platform': platform,
  });

  Future<MusicPluginLoginChallenge> loginPoll(
    String method,
    String? session,
    String platform,
  ) => _challenge(<String, Object?>{
    'op': 'poll',
    'method': method,
    'platform': platform,
    'session': ?session,
  });

  Future<MusicPluginLoginChallenge> loginSubmit(
    String method,
    String? session,
    String platform, {
    required String action,
    required Map<String, String> inputs,
  }) => _challenge(<String, Object?>{
    'op': 'submit',
    'method': method,
    'platform': platform,
    'session': ?session,
    'action': action,
    'inputs': inputs,
  });

  Future<void> logout() async {
    await _call(MusicPluginCapability.login, const <String, Object?>{
      'op': 'logout',
    });
  }

  /// 解析一步登录，并按宿主规则清洗：
  /// - `web` 需要 `webAuth` 权限，登录页与 Cookie 地址都必须在插件网络授权内，否则去掉；
  /// - `appUrl` 只收网络授权内的 https，或 [kMusicPluginAppSchemes] 里的官方 App scheme。
  Future<MusicPluginLoginChallenge> _challenge(
    Map<String, Object?> args,
  ) async {
    final (MusicPluginRuntime inst, Object? v) = await _call(
      MusicPluginCapability.login,
      args,
    );
    final MusicPluginLoginChallenge c = MusicPluginLoginChallenge.fromJson(v);
    bool webOk = false;
    if (c.hasWeb && inst.info.manifest.permissions.contains('webAuth')) {
      final Map<String, String> ok = inst.checkRequestUrls(<String>[
        c.webUrl!,
        c.webCookieUrl!,
      ]);
      webOk = ok.containsKey(c.webUrl) && ok.containsKey(c.webCookieUrl);
    }
    String? appUrl = c.appUrl;
    if (appUrl != null) {
      final Uri? u = Uri.tryParse(appUrl);
      final bool allowed =
          u != null &&
          (kMusicPluginAppSchemes.contains(u.scheme) ||
              (u.scheme == 'https' &&
                  inst.checkRequestUrls(<String>[appUrl]).isNotEmpty));
      if (!allowed) appUrl = null;
    }
    return MusicPluginLoginChallenge(
      state: c.state,
      session: c.session,
      message: c.message,
      qrContent: c.qrContent,
      qrImageBase64: c.qrImageBase64,
      qrScanned: c.qrScanned,
      pollMs: c.pollMs,
      appUrl: appUrl,
      fields: c.fields,
      actions: c.actions,
      webUrl: webOk ? c.webUrl : null,
      webCookieUrl: webOk ? c.webCookieUrl : null,
      webDoneCookie: webOk ? c.webDoneCookie : null,
      account: c.account,
    );
  }

  static MusicPluginPlaylist _withPlaylistCover(
    MusicPluginPlaylist p,
    String? Function(String?) cover,
  ) => p.withCover(cover(p.coverUrl));

  static List<MusicPluginTrack> _withTrackCovers(
    List<MusicPluginTrack> tracks,
    String? Function(String?) cover, {
    String? albumId,
    String? albumTitle,
    String? albumCover,
  }) => <MusicPluginTrack>[
    for (final MusicPluginTrack t in tracks)
      MusicPluginTrack(
        id: t.id,
        title: t.title,
        artists: t.artists,
        albumId: t.albumId ?? albumId,
        albumTitle: t.albumTitle ?? albumTitle,
        durationMs: t.durationMs,
        coverUrl: cover(t.coverUrl) ?? albumCover,
        trackNo: t.trackNo,
        discNo: t.discNo,
        isrc: t.isrc,
        playable: t.playable,
        note: t.note,
        mvId: t.mvId,
        group: t.group,
      ),
  ];

  static List<MusicPluginAlbum> _withAlbumCovers(
    List<MusicPluginAlbum> albums,
    String? Function(String?) cover,
  ) => <MusicPluginAlbum>[
    for (final MusicPluginAlbum a in albums) a.withCover(cover(a.coverUrl)),
  ];
}
