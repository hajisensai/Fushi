/// 互联共享音乐库的 host 模块（设计 docs/specs/2026-11-23-interconnect-music-library-design.md §4，第一个
/// 按统一模块层写的功能，§3.5）。
///
/// 与视频库、书库同级（拍板 design-imusic-q2：不另设开关，跟着互联总开关走）：任何已过 Basic 的已配对
/// 设备都能读。路由全在 [kRemoteMusicRoutePrefix] 下，取流用统一流票（`musicTrack` / `musicVideo`），
/// 原样直出、不转码。客户端上的修改（歌词偏移 / 换来源、MV 微调、歌单编辑）写回 host
/// （design-imusic-q3：照合集的做法）。
///
/// | 路由 | 说明 |
/// |---|---|
/// | `GET albums?offset&limit&sort` | 专辑页 |
/// | `GET albums/<uid>/tracks` | 专辑曲目 |
/// | `GET artists?offset&limit`、`GET artists/<uid>/albums` | 艺人 |
/// | `GET playlists?offset&limit`、`POST playlists {name, trackIds}` | 歌单 / 新建 |
/// | `GET playlists/<uid>/tracks`、`POST playlists/<uid>/tracks {trackIds}` | 歌单曲目 / 加歌 |
/// | `POST playlists/<uid>/entries/remove {entryIds}` | 删条目 |
/// | `PUT playlists/<uid>/entries/<entryId>/position {index}` | 挪条目 |
/// | `PUT playlists/<uid> {name}`、`DELETE playlists/<uid>` | 改名 / 删除 |
/// | `GET search?q&limit` | 搜索 |
/// | `GET tracks?offset&limit` | 整库曲目页（每页上限 [kRemoteMusicTrackPageLimit]，带署名艺人 id） |
/// | `GET tracks/<uid>` | 单曲 |
/// | `GET tracks/<uid>/lyrics`（204 = 没有）、`PUT tracks/<uid>/lyrics {format, raw, offsetMs}` | 歌词 / 换来源 |
/// | `PUT tracks/<uid>/lyrics/offset {source, offsetMs, updatedAt}` | 整首偏移 |
/// | `GET tracks/<uid>/videos`、`PUT videos/<id>/offset {offsetMs, updatedAt}` | MV 绑定 / 微调 |
/// | `POST tracks/<uid>/videos/rematch`、`GET tracks/<uid>/videos/candidates?source=anime|online` | 请 host 重新匹配 / 候选（q9） |
/// | `POST tracks/<uid>/videos {kind, ref, …}`、`DELETE tracks/<uid>/videos/<id>` | 手动绑定 / 解绑（q9） |
/// | `GET covers/<ref>` | 封面 |
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:fushi_engine/media/music/host/engine_music_library_host.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart'
    show serveFileWithRange;
import 'package:fushi_engine/sync/interconnect_module.dart';
import 'package:fushi_engine/sync/library_media_streams.dart';
import 'package:fushi_engine/sync/remote_music_dto.dart';
import 'package:shelf/shelf.dart' as shelf;

class MusicLibraryHostModule extends InterconnectHostModule {
  MusicLibraryHostModule(
    this.host, {
    Future<bool> Function(String)? isOwner,
    bool Function()? usesTls,
    DateTime Function()? now,
  }) : _isOwner = isOwner ?? _deny,
       _usesTls = usesTls ?? _plain,
       _now = now ?? DateTime.now;

  static Future<bool> _deny(String _) async => false;
  static bool _plain() => false;
  final Future<bool> Function(String) _isOwner;
  final bool Function() _usesTls;
  final DateTime Function() _now;
  static const String ticketHeader = 'x-fushi-music-ticket';
  final Map<String, _ReadSession> _sessions = <String, _ReadSession>{};
  bool _verifying = false;

  late final InterconnectFeature<EngineMusicLibraryHost> unlockFeature =
      InterconnectFeature<EngineMusicLibraryHost>('musicUnlock', () {
        final EngineMusicLibraryHost? h = feature.resolve();
        return h?.verifyPasscode == null ? null : h;
      }, tlsRequired: true);

  Future<shelf.Response> _unlock(
    InterconnectRequest request,
    InterconnectOwnerCaller caller,
    EngineMusicLibraryHost h,
  ) => _translating(() async {
    if (!_usesTls()) return shelf.Response(403);
    if (request.method == 'GET') return shelf.Response(204);
    if (_verifying) return shelf.Response(429);
    final String passcode = _string(await _body(request), 'passcode');
    if (passcode.isEmpty || passcode.length > 1024) return shelf.Response(400);
    if (_verifying) return shelf.Response(429);
    _verifying = true;
    try {
      final MusicReadLease? lease = await h.unlockForPeer(passcode);
      if (lease == null || !await _isOwner(caller.peerToken)) {
        return shelf.Response(403);
      }
      final Random random = Random.secure();
      final String ticket = base64Url.encode(
        List<int>.generate(32, (int _) => random.nextInt(256)),
      );
      final DateTime expires = _now().add(const Duration(minutes: 30));
      _sessions.removeWhere(
        (String _, _ReadSession s) =>
            s.peer == caller.peerIdentity || !s.expires.isAfter(_now()),
      );
      _sessions[ticket] = _ReadSession(
        caller.peerIdentity,
        caller.credentialFingerprint,
        expires,
        lease,
      );
      return _json(<String, Object>{
        'ticket': ticket,
        'expiresAt': expires.millisecondsSinceEpoch,
      }).change(headers: const <String, String>{'cache-control': 'no-store'});
    } finally {
      _verifying = false;
    }
  });

  Future<shelf.Response> _relock(
    InterconnectRequest request,
    InterconnectOwnerCaller caller,
    EngineMusicLibraryHost h,
  ) async {
    final String? ticket = request.raw.headers[ticketHeader];
    if (_sessions[ticket]?.issuer == caller.credentialFingerprint) {
      _sessions.remove(ticket);
    }
    return shelf.Response(204);
  }

  Future<EngineMusicLibraryHost?> _view(
    String ticket,
    InterconnectCaller caller,
  ) async {
    final _ReadSession? s = _sessions[ticket];
    if (!_usesTls() || s == null || s.issuer != caller.credentialFingerprint) {
      return null;
    }
    final InterconnectPairedCaller? peer = await caller.asPairedPeer();
    if (peer == null ||
        peer.peerIdentity != s.peer ||
        !await _isOwner(peer.peerToken)) {
      _sessions.remove(ticket);
      return null;
    }
    final EngineMusicLibraryHost? view = await s.lease.readView();
    if (view == null ||
        !s.expires.isAfter(_now()) ||
        !identical(_sessions[ticket], s)) {
      _sessions.remove(ticket);
      return null;
    }
    return view;
  }

  /// 流票只保存服务器构造的解析器。每次 Range 重新核验，客户端 options 不能授予权限。
  LibraryMediaResolver sessionResolver(
    String ticket,
    InterconnectCaller caller,
    LibraryMediaStreamKind kind,
  ) => (LibraryMediaRequest request) async {
    final EngineMusicLibraryHost? view = await _view(ticket, caller);
    if (view == null) {
      throw const LibraryMediaUnavailable(403, 'Session expired');
    }
    if (kind == LibraryMediaStreamKind.musicTrack) {
      return view.trackSource(request);
    }
    if (kind != LibraryMediaStreamKind.musicVideo) return null;
    final File? file = await view.videoFile(request.id);
    return file == null ? null : LibraryMediaFile(file);
  };

  /// null = 这台 host 不提供音乐库（能力位无 `music`，路由 404）。
  final EngineMusicLibraryHost? host;

  @override
  String get name => kRemoteMusicCapability;

  @override
  List<InterconnectCapability> get capabilities => <InterconnectCapability>[
    InterconnectCapability(kRemoteMusicCapability, capability),
    InterconnectCapability.feature(
      const <String>['musicUnlock'],
      unlockFeature,
      encode: (bool on) => on ? true : null,
    ),
  ];

  /// 能力值；null = 本 host 此刻不提供（键不出现）。
  Future<Object?> capability() async {
    final EngineMusicLibraryHost? h = feature.resolve();
    if (h == null) return null;
    return <String, Object?>{
      'v': kRemoteMusicWireVersion,
      'lyrics': true,
      'videos': true,
      'writeback': RemoteMusicWriteback.all,
      // 签票可带码率上限（design-imusic-q6）；光盘 / CDDA / 网络来源经 host 给（q4 / q5）。
      'transcode': true,
      'relay': true,
      'discs': true,
      // 能不能请这台 host 重新匹配 / 手动绑定 MV（design-imusic-q9；无头服务端没有匹配器）。
      'videoMatch': videoMatch.isAvailable,
    };
  }

  @override
  List<InterconnectRoute<Object?>> get routes => <InterconnectRoute<Object?>>[
    InterconnectRoute.on<InterconnectOwnerCaller, EngineMusicLibraryHost>(
      const InterconnectPath.exact('$kRemoteMusicRoutePrefix/unlock'),
      methods: const <String>{'GET', 'POST'},
      feature: unlockFeature,
      gate: InterconnectGate.ownerDevice(isOwner: _isOwner),
      handler: _unlock,
    ),
    InterconnectRoute.on<InterconnectOwnerCaller, EngineMusicLibraryHost>(
      const InterconnectPath.exact('$kRemoteMusicRoutePrefix/relock'),
      methods: const <String>{'POST'},
      feature: unlockFeature,
      gate: InterconnectGate.ownerDevice(isOwner: _isOwner),
      handler: _relock,
    ),
    // 远程 MV 匹配 / 绑定（q9）：host 装了匹配器才有，没装由端点表回 404（能力位 `videoMatch` 读同一份
    // 声明）。重新匹配与候选各只有一个方法；手动绑定与「列出绑定」同路径，GET 落到下面的子树路由。
    InterconnectRoute.on<InterconnectCaller, MusicHostVideoMatching>(
      const InterconnectPath.where(kRemoteMusicRoutePrefix, _isVideoRematch),
      methods: const <String>{'POST'},
      feature: videoMatch,
      gate: InterconnectGate.credential(),
      handler: _rematchVideos,
    ),
    InterconnectRoute.otherMethods(
      const InterconnectPath.where(kRemoteMusicRoutePrefix, _isVideoRematch),
    ),
    InterconnectRoute.on<InterconnectCaller, MusicHostVideoMatching>(
      const InterconnectPath.where(kRemoteMusicRoutePrefix, _isVideoCandidates),
      methods: const <String>{'GET'},
      feature: videoMatch,
      gate: InterconnectGate.credential(),
      handler: _videoCandidates,
    ),
    InterconnectRoute.otherMethods(
      const InterconnectPath.where(kRemoteMusicRoutePrefix, _isVideoCandidates),
    ),
    InterconnectRoute.on<InterconnectCaller, MusicHostVideoMatching>(
      const InterconnectPath.where(kRemoteMusicRoutePrefix, _isTrackVideos),
      methods: const <String>{'POST'},
      feature: videoMatch,
      gate: InterconnectGate.credential(),
      handler: _bindVideo,
    ),
    InterconnectRoute.on<InterconnectCaller, EngineMusicLibraryHost>(
      const InterconnectPath.subtree(kRemoteMusicRoutePrefix),
      feature: feature,
      gate: InterconnectGate.credential(),
      handler: handle,
    ),
  ];

  /// 「此刻提不提供音乐库」只在这里声明一遍（没给 host，或 host 说自己此刻不可用）：能力位与路由都读它，
  /// 不提供时由端点表回 404，[handle] 收到的 host 恒可用。
  late final InterconnectFeature<EngineMusicLibraryHost> feature =
      InterconnectFeature<EngineMusicLibraryHost>(kRemoteMusicCapability, () {
        final EngineMusicLibraryHost? h = host;
        return h != null && h.available ? h : null;
      });

  /// 远程 MV 匹配 / 绑定「装没装」只在这里声明一遍：音乐库此刻提供，且 host 装了匹配器。
  late final InterconnectFeature<MusicHostVideoMatching> videoMatch =
      InterconnectFeature<MusicHostVideoMatching>(
        '$kRemoteMusicCapability.videoMatch',
        () => feature.resolve()?.videoMatching,
      );

  @override
  Map<LibraryMediaStreamKind, LibraryMediaResolver> get streamResolvers {
    final EngineMusicLibraryHost? h = host;
    if (h == null) {
      return const <LibraryMediaStreamKind, LibraryMediaResolver>{};
    }
    return <LibraryMediaStreamKind, LibraryMediaResolver>{
      LibraryMediaStreamKind.musicTrack: h.trackSource,
      LibraryMediaStreamKind.musicVideo: (LibraryMediaRequest r) async {
        final File? f = await h.videoFile(r.id);
        return f == null ? null : LibraryMediaFile(f);
      },
    };
  }

  Future<shelf.Response> handle(
    InterconnectRequest request,
    InterconnectCaller caller,
    EngineMusicLibraryHost h,
  ) async {
    final List<String> seg = _segments(request.path);
    final String method = request.method.toUpperCase();
    final Map<String, String> q = request.raw.url.queryParameters;
    final String? ticket = request.raw.headers[ticketHeader];
    if (ticket == null) {
      return _translating(() => _route(h, request, method, seg, q));
    }
    if (method != 'GET' && method != 'HEAD') return shelf.Response(403);
    final EngineMusicLibraryHost? view = await _view(ticket, caller);
    if (view == null) return shelf.Response(403);
    final shelf.Response response = await _translating(
      () => _route(view, request, method, seg, q),
    );
    return response.change(
      headers: const <String, String>{'cache-control': 'no-store'},
    );
  }

  /// host 抛的写入错误 / 坏请求体翻成回包（各条路由共用）。
  static Future<shelf.Response> _translating(
    Future<shelf.Response> Function() run,
  ) async {
    try {
      return await run();
    } on MusicHostWriteError catch (e) {
      return shelf.Response(e.status, body: e.message);
    } on FormatException catch (e) {
      return shelf.Response(400, body: e.message);
    }
  }

  /// `POST tracks/<uid>/videos/rematch`。
  Future<shelf.Response> _rematchVideos(
    InterconnectRequest request,
    InterconnectCaller caller,
    MusicHostVideoMatching matching,
  ) => _translating(
    () async => _json(<String, Object?>{
      'bound': await matching.rematch(_segments(request.path)[1]),
    }),
  );

  /// `GET tracks/<uid>/videos/candidates?source=anime|online`。
  Future<shelf.Response> _videoCandidates(
    InterconnectRequest request,
    InterconnectCaller caller,
    MusicHostVideoMatching matching,
  ) => _translating(
    () async => _json(<String, Object?>{
      'items': <Object?>[
        for (final RemoteMusicVideoCandidate c in await matching.candidates(
          _segments(request.path)[1],
          request.raw.url.queryParameters['source'] ?? '',
        ))
          c.toJson(),
      ],
    }),
  );

  /// `POST tracks/<uid>/videos {kind, ref, …}`：手动绑定。
  Future<shelf.Response> _bindVideo(
    InterconnectRequest request,
    InterconnectCaller caller,
    MusicHostVideoMatching matching,
  ) => _translating(() async {
    final RemoteMusicVideoCandidate? c = RemoteMusicVideoCandidate.fromJson(
      await _body(request),
    );
    if (c == null) return shelf.Response(400, body: 'Bad candidate');
    return _json(<String, Object?>{
      'items': <Object?>[
        for (final RemoteMusicVideo v in await matching.bind(
          _segments(request.path)[1],
          c,
        ))
          v.toJson(),
      ],
    });
  });

  Future<shelf.Response> _route(
    EngineMusicLibraryHost h,
    InterconnectRequest request,
    String method,
    List<String> seg,
    Map<String, String> q,
  ) async {
    if (seg.isEmpty) return shelf.Response.notFound('Not found');
    final int offset = int.tryParse(q['offset'] ?? '') ?? 0;
    final int limit = int.tryParse(q['limit'] ?? '') ?? kRemoteMusicPageLimit;
    switch (seg) {
      case <String>['albums']:
        if (method != 'GET') return shelf.Response(405);
        return _json(
          (await h.listAlbums(
            offset: offset,
            limit: limit,
            sort: q['sort'] ?? 'name',
          )).toJson((RemoteMusicAlbum a) => a.toJson()),
        );
      case <String>['albums', final String uid, 'tracks']:
        if (method != 'GET') return shelf.Response(405);
        return _tracks(await h.albumTracks(uid));
      case <String>['artists']:
        if (method != 'GET') return shelf.Response(405);
        return _json(
          (await h.listArtists(
            offset: offset,
            limit: limit,
          )).toJson((RemoteMusicArtist a) => a.toJson()),
        );
      case <String>['artists', final String uid, 'albums']:
        if (method != 'GET') return shelf.Response(405);
        return _json(<String, Object?>{
          'items': <Object?>[
            for (final RemoteMusicAlbum a in await h.artistAlbums(uid))
              a.toJson(),
          ],
        });
      case <String>['playlists']:
        if (method == 'GET') {
          return _json(
            (await h.listPlaylists(
              offset: offset,
              limit: limit,
            )).toJson((RemoteMusicPlaylist p) => p.toJson()),
          );
        }
        if (method != 'POST') return shelf.Response(405);
        final Map<String, Object?> body = await _body(request);
        return _json(
          (await h.createPlaylist(
            _string(body, 'name'),
            trackUids: _strings(body, 'trackIds'),
          )).toJson(),
        );
      case <String>['playlists', final String uid]:
        if (method == 'PUT') {
          await h.renamePlaylist(uid, _string(await _body(request), 'name'));
          return shelf.Response(204);
        }
        if (method == 'DELETE') {
          await h.deletePlaylist(uid);
          return shelf.Response(204);
        }
        return shelf.Response(405);
      case <String>['playlists', final String uid, 'tracks']:
        if (method == 'GET') return _tracks(await h.playlistTracks(uid));
        if (method != 'POST') return shelf.Response(405);
        await h.addToPlaylist(uid, _strings(await _body(request), 'trackIds'));
        return shelf.Response(204);
      case <String>['playlists', final String uid, 'entries', 'remove']:
        if (method != 'POST') return shelf.Response(405);
        await h.removeFromPlaylist(
          uid,
          _strings(await _body(request), 'entryIds'),
        );
        return shelf.Response(204);
      case <String>[
        'playlists',
        final String uid,
        'entries',
        final String entry,
        'position',
      ]:
        if (method != 'PUT') return shelf.Response(405);
        final Object? index = (await _body(request))['index'];
        if (index is! int) throw const FormatException('index');
        await h.movePlaylistEntry(uid, entry, index);
        return shelf.Response(204);
      case <String>['search']:
        if (method != 'GET') return shelf.Response(405);
        return _json(
          (await h.search(
            q['q'] ?? '',
            limit: int.tryParse(q['limit'] ?? '') ?? 30,
          )).toJson(),
        );
      case <String>['tracks']:
        if (method != 'GET') return shelf.Response(405);
        return _json(
          (await h.listTracks(
            offset: offset,
            limit: limit,
          )).toJson((RemoteMusicTrack t) => t.toJson()),
        );
      case <String>['tracks', final String uid]:
        if (method != 'GET') return shelf.Response(405);
        final RemoteMusicTrack? t = await h.track(uid);
        return t == null
            ? shelf.Response.notFound('Track not found')
            : _json(t.toJson());
      case <String>['tracks', final String uid, 'lyrics']:
        if (method == 'GET') {
          final RemoteMusicLyrics? l = await h.lyrics(uid);
          return l == null ? shelf.Response(204) : _json(l.toJson());
        }
        if (method != 'PUT') return shelf.Response(405);
        final Map<String, Object?> body = await _body(request);
        final Uint8List raw;
        try {
          raw = base64Decode(_string(body, 'raw'));
        } on FormatException {
          throw const FormatException('raw');
        }
        final bool ok = await h.chooseLyrics(
          uid,
          format: _string(body, 'format'),
          raw: raw,
          offsetMs: _intOr(body, 'offsetMs', 0),
        );
        return ok
            ? shelf.Response(204)
            : shelf.Response.notFound('Track not found');
      case <String>['tracks', final String uid, 'lyrics', 'offset']:
        if (method != 'PUT') return shelf.Response(405);
        final Map<String, Object?> body = await _body(request);
        final int? applied = await h.setLyricsOffset(
          uid,
          source: _string(body, 'source'),
          offsetMs: _intOr(body, 'offsetMs', 0),
          updatedAt: _intOr(body, 'updatedAt', 0),
        );
        return applied == null
            ? shelf.Response.notFound('Lyrics not found')
            : _json(<String, Object?>{'offsetMs': applied});
      // 同路径的 POST（手动绑定）与 `…/videos/rematch`、`…/videos/candidates` 是端点表上单独的路由
      // （[videoMatch] 功能），到不了这里。
      case <String>['tracks', final String uid, 'videos']:
        if (method != 'GET') return shelf.Response(405);
        return _json(<String, Object?>{
          'items': <Object?>[
            for (final RemoteMusicVideo v in await h.videos(uid)) v.toJson(),
          ],
        });
      case <String>['tracks', final String uid, 'videos', final String id]:
        if (method != 'DELETE') return shelf.Response(405);
        final int? videoId = int.tryParse(id);
        if (videoId == null || !await h.unbindVideo(uid, videoId)) {
          return shelf.Response.notFound('Video not found');
        }
        return shelf.Response(204);
      case <String>['videos', final String id, 'offset']:
        if (method != 'PUT') return shelf.Response(405);
        final int? videoId = int.tryParse(id);
        if (videoId == null) return shelf.Response.notFound('Video not found');
        final Map<String, Object?> body = await _body(request);
        final int? applied = await h.setVideoOffset(
          videoId,
          offsetMs: _intOr(body, 'offsetMs', 0),
          updatedAt: _intOr(body, 'updatedAt', 0),
        );
        return applied == null
            ? shelf.Response.notFound('Video not found')
            : _json(<String, Object?>{'offsetMs': applied});
      case <String>['covers', final String ref]:
        if (method != 'GET' && method != 'HEAD') return shelf.Response(405);
        final MusicHostCover? cover = await h.cover(ref);
        if (cover == null) return shelf.Response.notFound('No cover');
        final File? file = cover.file;
        if (file != null) return serveFileWithRange(file, request.raw);
        final Uint8List bytes = cover.bytes!;
        return shelf.Response.ok(
          bytes,
          headers: <String, String>{
            'Content-Type': _imageMime(bytes),
            'Content-Length': '${bytes.length}',
            'Cache-Control': 'private, max-age=3600',
          },
        );
    }
    return shelf.Response.notFound('Not found');
  }

  static shelf.Response _json(Object? body) => shelf.Response.ok(
    jsonEncode(body),
    headers: const <String, String>{'Content-Type': 'application/json'},
  );

  static shelf.Response _tracks(List<RemoteMusicTrack> tracks) =>
      _json(<String, Object?>{
        'items': <Object?>[for (final RemoteMusicTrack t in tracks) t.toJson()],
      });

  static Future<Map<String, Object?>> _body(InterconnectRequest r) async {
    final Object? decoded = jsonDecode(await r.raw.readAsString());
    if (decoded is! Map<String, Object?>) {
      throw const FormatException('body must be a JSON object');
    }
    return decoded;
  }

  static String _string(Map<String, Object?> body, String key) {
    final Object? v = body[key];
    if (v is! String) throw FormatException(key);
    return v;
  }

  static List<String> _strings(Map<String, Object?> body, String key) {
    final Object? v = body[key];
    if (v is! List) throw FormatException(key);
    return <String>[
      for (final Object? e in v)
        if (e is String && e.isNotEmpty) e,
    ];
  }

  static int _intOr(Map<String, Object?> body, String key, int fallback) {
    final Object? v = body[key];
    return v is num ? v.toInt() : fallback;
  }

  static String _imageMime(Uint8List b) {
    if (b.length > 3 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4e) {
      return 'image/png';
    }
    if (b.length > 3 && b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46) {
      return 'image/webp';
    }
    return 'image/jpeg';
  }
}

/// [kRemoteMusicRoutePrefix] 之下的路径段（已解码的规范化路径）。
List<String> _segments(String path) => path
    .substring(kRemoteMusicRoutePrefix.length)
    .split('/')
    .where((String s) => s.isNotEmpty)
    .toList();

/// `tracks/<uid>/videos`（端点表登记手动绑定路由用的路径谓词）。
bool _isTrackVideos(String path) => switch (_segments(path)) {
  <String>['tracks', _, 'videos'] => true,
  _ => false,
};

/// `tracks/<uid>/videos/rematch`。
bool _isVideoRematch(String path) => switch (_segments(path)) {
  <String>['tracks', _, 'videos', 'rematch'] => true,
  _ => false,
};

/// `tracks/<uid>/videos/candidates`。
bool _isVideoCandidates(String path) => switch (_segments(path)) {
  <String>['tracks', _, 'videos', 'candidates'] => true,
  _ => false,
};

final class _ReadSession {
  const _ReadSession(this.peer, this.issuer, this.expires, this.lease);
  final String peer;
  final String issuer;
  final DateTime expires;
  final MusicReadLease lease;
}
