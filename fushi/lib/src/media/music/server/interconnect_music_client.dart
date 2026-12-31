/// 互联共享音乐库的 client 侧（设计 docs/specs/2026-11-23-interconnect-music-library-design.md §5）：
/// 已配对、能力位带 `music.v >= 1` 的 host 作为一台「音乐服务器」（[MusicServerKind.fushiHost]）
/// 出现在服务器列表里，浏览 / 搜索 / 歌单编辑 / 歌词 / MV 都转给 host 的
/// `package:fushi_engine/sync/music_library_host_module.dart`。
///
/// - 曲目 id 就是 host 的 `track_uid`，播放身份同它（design-imusic-q1 选 a）：本机的播放记录、
///   断点、歌词偏移与 host 同键。
/// - 播放路径是占位 `fushi-host-music:///<serverId>/<trackUid>`（[fushiHostMusicTrackPath]），
///   起播时才向 host 签统一流票（[InterconnectMusicHosts.openTrackPath]）；票只留最近几张，
///   更早的主动释放（host 侧还有 6 小时 TTL 与 128 张上限兜底）。
/// - 封面占位 `fushi-host-music-cover:///<serverId>/<ref>`，经同一条钉扎通道取字节
///   （[fushiHostMusicCoverProvider]）。
/// - 修改写回 host（design-imusic-q3 选 c：歌单编辑、歌词偏移 / 换来源、MV 微调）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'package:fushi_engine/sync/interconnect_plugin_relay.dart'
    show kPluginRelaySessionExpired;
import 'package:fushi_engine/sync/host_identity.dart'
    show HostIdIdentity, HostIdentity, HostIdentityBook;
import 'package:flutter/foundation.dart'
    show
        debugPrint,
        immutable,
        visibleForTesting,
        ValueListenable,
        ValueNotifier;
import 'package:fushi_engine/sync/tls/fushi_pinning_http.dart'
    show canonicalSha256Fingerprint;
import 'package:fushi/src/media/privacy/media_visibility.dart'
    show MediaLockSession;
import 'package:flutter/painting.dart' show ImageProvider;
import 'package:fushi/src/sync/interconnect_host_channel.dart';
import 'package:fushi/src/sync/remote_cover_image.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_engine/media/music/server/music_server.dart';
import 'package:fushi_engine/sync/library_media_streams.dart';
import 'package:fushi_engine/sync/remote_music_dto.dart';

/// host 的一次 HTTP 回答。[resolve] 把 host 给的路径拼成本次实际走的那条地址上的绝对 URL。
typedef InterconnectMusicResponse = ({
  int status,
  Uint8List bytes,
  Map<String, Object?>? json,
  Uri? Function(String path, Map<String, String> query) resolve,

  /// 这次走的地址钉扎的证书指纹（https 自签的 host）；明文 / 没有钉扎为 null。在通道之外直接取
  /// host 给的地址（离线副本下载）时，按它钉扎证书。
  String? pin,
});

/// 没有任何地址给出 HTTP 回答（离线 / 不可达 / 证书不符 / 凭据被拒）。
final class InterconnectMusicUnreachable implements Exception {
  const InterconnectMusicUnreachable(this.code);

  final String code;

  @override
  String toString() => 'InterconnectMusicUnreachable($code)';
}

/// host 给了非 2xx 的回答。
final class InterconnectMusicHostError implements Exception {
  const InterconnectMusicHostError(this.status, this.path);

  final int status;
  final String path;

  @override
  String toString() => 'InterconnectMusicHostError($status $path)';
}

/// 一台 host 的请求传输（生产实现 [ChannelInterconnectMusicTransport]；测试注入替身）。
abstract interface class InterconnectMusicTransport {
  Future<InterconnectMusicResponse> send(
    String method,
    String path, {
    Map<String, String> query,
    Object? json,
    required Duration timeout,
  });

  /// 这台 host 的能力表（JSON 对象）；连不上 / 没有能力端点 / 不是对象 → null。生产实现
  /// 读 [InterconnectHostChannel.capabilities]（进程级那一份，带 ETag 重验），这里不另发
  /// 一个能力请求。
  Future<Map<String, Object?>?> capabilities({required Duration timeout});

  void close();
}

/// 经 [InterconnectHostChannel]（选路、per-peer 凭据、证书钉扎、整段超时）发请求。
class ChannelInterconnectMusicTransport implements InterconnectMusicTransport {
  ChannelInterconnectMusicTransport(this._channel) : _secure = false;
  ChannelInterconnectMusicTransport._pinned(this._channel) : _secure = true;
  final bool _secure;

  final InterconnectHostChannel _channel;

  @override
  Future<InterconnectMusicResponse> send(
    String method,
    String path, {
    Map<String, String> query = const <String, String>{},
    Object? json,
    required Duration timeout,
  }) async {
    return request(method, path, query: query, json: json, timeout: timeout);
  }

  Future<InterconnectMusicResponse> request(
    String method,
    String path, {
    Map<String, String> query = const <String, String>{},
    Object? json,
    required Duration timeout,
    String? ticket,
  }) async {
    final InterconnectChannelResponse res;
    try {
      res = await _channel.send(
        method,
        path,
        query: query,
        headers: <String, String>{
          if (ticket != null) 'X-Fushi-Music-Ticket': ticket,
        },
        body: json == null ? null : InterconnectRequestBody.json(json),
        timeout: timeout,
      );
    } on InterconnectChannelException catch (e) {
      throw InterconnectMusicUnreachable(e.code);
    } on InterconnectPinRefused {
      throw const InterconnectMusicUnreachable('certificate_mismatch');
    }
    return (
      status: res.statusCode,
      bytes: res.bodyBytes,
      json: res.jsonObject?.cast<String, Object?>(),
      resolve: (String p, Map<String, String> q) =>
          interconnectRequestUri(res.via.url, p, q),
      pin: res.via.fingerprintSha256,
    );
  }

  @override
  Future<Map<String, Object?>?> capabilities({
    required Duration timeout,
  }) async {
    try {
      final InterconnectChannelResponse res = await _channel.capabilities(
        timeout: timeout,
      );
      if (res.statusCode != 200) return null;
      return res.jsonObject?.cast<String, Object?>();
    } on InterconnectChannelException {
      return null;
    } on InterconnectPinRefused {
      return null;
    }
  }

  @override
  void close() => _channel.close();
}

/// 私密会话能走的地址行：这台 host 的身份是自报的 hostId（[HostIdIdentity]），行自己的
/// 身份就是它（被认领的老地址身份是凭据作用域，不算），别名合并未决的不算，只走 https。
bool _musicUnlockRow(
  FushiClientUrl row,
  InterconnectHostRef host,
  HostIdentityBook<FushiClientUrl> book,
) {
  final HostIdentity? identity = host.resolve(book);
  return identity is HostIdIdentity &&
      book.identityOf(row) == identity &&
      !row.aliasMergePending &&
      Uri.tryParse(row.url)?.scheme == 'https';
}

/// 私密会话另开绑定通道，不让选路回退到明文、别的证书或新配对凭据。
InterconnectHostBinding? musicUnlockBinding(
  InterconnectHostRef host,
  HostIdentityBook<FushiClientUrl> book,
) {
  for (final FushiClientUrl row in book.rows) {
    if (!row.enabled || !_musicUnlockRow(row, host, book)) continue;
    final String? pin = canonicalSha256Fingerprint(row.fingerprintSha256 ?? '');
    final String? token = interconnectTokenFor(row);
    if (pin != null && token != null && token.isNotEmpty) {
      return (token: token, fingerprint: pin);
    }
  }
  return null;
}

ChannelInterconnectMusicTransport _secureTransport(
  SyncRepository repo,
  InterconnectHostRef host,
  InterconnectHostBinding binding, {
  http.Client Function(String pin)? testClient,
}) => ChannelInterconnectMusicTransport._pinned(
  InterconnectHostChannel(
    repo: repo,
    host: host,
    binding: binding,
    pinnedClientFactory: testClient,
    probe: testClient == null
        ? null
        : (FushiClientUrl _, String? _) async => true,
    rowFilter: (FushiClientUrl row, HostIdentityBook<FushiClientUrl> book) =>
        _musicUnlockRow(row, host, book) &&
        canonicalSha256Fingerprint(row.fingerprintSha256 ?? '') ==
            binding.fingerprint &&
        interconnectTokenFor(row) == binding.token,
  ),
);

@visibleForTesting
ChannelInterconnectMusicTransport? musicUnlockTransportForTest(
  SyncRepository repo,
  InterconnectHostRef host,
  HostIdentityBook<FushiClientUrl> book,
  http.Client Function(String pin) client,
) {
  final InterconnectHostBinding? binding = musicUnlockBinding(host, book);
  return binding == null
      ? null
      : _secureTransport(repo, host, binding, testClient: client);
}

/// 一首 host 曲目起播时签到的流：[url] 交给播放器；CUE 虚拟曲目带起止（毫秒）。
typedef InterconnectMusicOpenedTrack = ({String url, int? startMs, int? endMs});

/// 一台 host 的音乐库，按 [MusicServerBrowser] 接进服务器页 / 混排 / 远程曲目。
///
/// 实例由 [InterconnectMusicHosts] 按 host 持有、跨页面复用（服务器页每次「新建浏览器」拿到的是
/// 同一个实例），所以 [close] 不关传输：传输随 host 从配对表消失时由 [InterconnectMusicHosts]
/// 关（[dispose]）。
class InterconnectMusicBrowser
    implements
        MusicServerBrowser,
        MusicServerPlaylistEditing,
        MusicServerLyricsSource,
        MusicServerVideoSource,
        MusicServerDownloading,
        MusicServerCoverBytes {
  InterconnectMusicBrowser({
    required this.serverId,
    required this.displayName,
    required InterconnectMusicTransport transport,
    this.timeout = const Duration(seconds: 15),
    int? Function()? maxBitrateKbps,
    this.canMatchVideos = false,
    ChannelInterconnectMusicTransport? privateTransport,
    Set<String>? transientTracks,
    @visibleForTesting DateTime Function()? now,
  }) : _private = privateTransport?._secure == true ? privateTransport : null,
       _transientTracks = transientTracks ?? <String>{},
       _transport = transport,
       _maxBitrateKbps = maxBitrateKbps ?? _noLimit,
       _now = now ?? DateTime.now;

  static int? _noLimit() => null;

  /// 这台 host 能不能接受远程 MV 匹配 / 绑定（能力位 `videoMatch`，design-imusic-q9）。
  final bool canMatchVideos;

  /// 设置里的码率上限（null = 原样直出）。签票时带给 host，host 按源码率决定转不转（design-imusic-q6）。
  final int? Function() _maxBitrateKbps;

  @override
  MusicServerKind get kind => MusicServerKind.fushiHost;

  /// 配对身份（[InterconnectHostRef.key]）：换 IP 不变，换对端 / 重新配对会变。
  @override
  final String serverId;

  @override
  final String displayName;

  /// 单次请求（建连 → 读完响应体）的上限。
  final Duration timeout;

  final InterconnectMusicTransport _transport;
  final DateTime Function() _now;

  /// 聚合搜索的缓存不随本页会话变化，只读公开视图，避免跨页面留存。
  Future<MusicServerSearchResult> publicSearch(
    String query, {
    required int limit,
  }) => _publicView.search(query, limit: limit);

  /// 整库目录（并进本机曲库显示，`interconnect_music_catalog.dart`）按页取，同样只读公开视图：
  /// 目录会落磁盘缓存，不能带上本次会话解锁的内容。
  Future<RemoteMusicPage<RemoteMusicAlbum>> catalogAlbums(int offset) async =>
      RemoteMusicPage.fromJson<RemoteMusicAlbum>(
        await _publicView._getJson(
          'albums',
          query: <String, String>{
            'offset': '$offset',
            'limit': '$kRemoteMusicPageLimit',
            'sort': MusicServerAlbumSort.name.name,
          },
        ),
        RemoteMusicAlbum.fromJson,
      );

  Future<RemoteMusicPage<RemoteMusicArtist>> catalogArtists(int offset) async =>
      RemoteMusicPage.fromJson<RemoteMusicArtist>(
        await _publicView._getJson(
          'artists',
          query: <String, String>{
            'offset': '$offset',
            'limit': '$kRemoteMusicPageLimit',
          },
        ),
        RemoteMusicArtist.fromJson,
      );

  /// 整库曲目（带署名艺人 id）。旧版本 host 没有这条路由，抛 404 的 [InterconnectMusicHostError]。
  Future<RemoteMusicPage<RemoteMusicTrack>> catalogTracks(int offset) async =>
      RemoteMusicPage.fromJson<RemoteMusicTrack>(
        await _publicView._getJson(
          'tracks',
          query: <String, String>{
            'offset': '$offset',
            'limit': '$kRemoteMusicTrackPageLimit',
          },
        ),
        RemoteMusicTrack.fromJson,
      );

  /// 光盘专辑与盘面图标记。旧版本 host 没有这条路由，当没有。
  Future<RemoteMusicDiscs> catalogDiscs() async {
    try {
      return RemoteMusicDiscs.fromJson(await _publicView._getJson('discs'));
    } on InterconnectMusicHostError catch (e) {
      if (e.status != 404) rethrow;
      return const RemoteMusicDiscs();
    }
  }

  /// 一张专辑的盘面图字节。
  Future<Uint8List> discArtBytes(String albumId) async {
    final String path = '$kRemoteMusicRoutePrefix/discs/${_seg(albumId)}/art';
    final InterconnectMusicResponse res = await _publicView._read(
      'GET',
      path,
      timeout: timeout,
    );
    _check(res, path);
    return res.bytes;
  }

  Future<List<RemoteMusicTrack>> catalogAlbumTracks(String albumId) async =>
      RemoteMusicPage.fromJson<RemoteMusicTrack>(
        await _publicView._getJson('albums/${_seg(albumId)}/tracks'),
        RemoteMusicTrack.fromJson,
      ).items;

  static MusicServerAlbum albumOfWire(RemoteMusicAlbum a) => _album(a);
  static MusicServerArtist artistOfWire(RemoteMusicArtist a) => _artist(a);

  /// 这台 host 给得出这首的字节（给不出的不列）。
  static bool playableOnHost(RemoteMusicTrack t) => _playable(t);

  late final InterconnectMusicBrowser _publicView = InterconnectMusicBrowser(
    serverId: serverId,
    displayName: displayName,
    transport: _transport,
    timeout: timeout,
  );

  final Set<String> _transientTracks;
  final ChannelInterconnectMusicTransport? _private;
  final ValueNotifier<bool> _unlocked = ValueNotifier<bool>(false);
  ValueListenable<bool> get unlocked => _unlocked;
  bool get canUnlock => _private != null && !_disposed;
  bool _disposed = false;
  int _revision = 0;
  Timer? _timer;
  String? _ticket;
  DateTime? _expiry;
  bool _hostHoldsPlayback = false;

  /// 正在听的合集（拍板台 design-music-private-playback）：读票到期后只凭它把这一个合集播完。
  _PlaybackHold? _hold;
  Timer? _holdTimer;

  /// 已经为哪一首 + 哪个合集申请过（每代授权只问一次，失败不在每次播放状态变化时重试）。
  String? _holdAsked;

  /// 多久看一眼还在不在播 / 多久告诉 host 一次还在播 / 停多久就放掉。
  static const Duration _holdCheck = Duration(minutes: 1);
  static const Duration _holdTouch = Duration(minutes: 5);
  static const Duration kPlaybackIdle = Duration(minutes: 30);

  /// 上锁内容里的这一首现在放不放得了：整库还解锁着，或它在正在听的合集里。
  bool canPlay(String trackUid) => _unlocked.value || canHold(trackUid);

  /// 正在放 [trackUid]（从专辑 [albumId] / 歌单 [playlistId] 点开的；都没有 = 只有这一首）。
  /// 读票还有效时请 host 定下这个合集，之后读票到期也能播完。[playing] 现读播放意图。
  Future<void> keepPlaying(
    String trackUid, {
    String? albumId,
    String? playlistId,
    required bool Function() playing,
  }) async {
    final ChannelInterconnectMusicTransport? secure = _private;
    final String? ticket = _ticket;
    if (secure == null || ticket == null || !_hostHoldsPlayback) {
      // 整库已经到期、又放到正在听的合集外面去了：不再留着那个合集。
      if (!canHold(trackUid)) stopPlaying();
      return;
    }
    final String? collection = albumId ?? playlistId;
    if (_hold case final _PlaybackHold h
        when h.collection == collection && h.tracks.contains(trackUid)) {
      return;
    }
    final String asked = jsonEncode(<Object?>[_revision, trackUid, collection]);
    if (asked == _holdAsked) return;
    _holdAsked = asked;
    Future<InterconnectMusicResponse> ask(Map<String, String> from) =>
        secure.request(
          'POST',
          _playbackPath,
          timeout: timeout,
          ticket: ticket,
          json: <String, String>{'trackId': trackUid, ...from},
        );
    final InterconnectMusicResponse reply;
    String? held = collection;
    try {
      InterconnectMusicResponse first = await ask(<String, String>{
        'albumId': ?albumId,
        'playlistId': ?playlistId,
      });
      if (first.status == 404 && collection != null) {
        // 另外排进队列的歌，不在点开的那个合集里：只留它自己。
        held = null;
        first = await ask(const <String, String>{});
      }
      reply = first;
    } on InterconnectMusicUnreachable {
      // 没问到：下次播放状态变化时再问。
      if (asked == _holdAsked) _holdAsked = null;
      return;
    }
    final Object? holdTicket = reply.json?['ticket'];
    if (reply.status != 200 || holdTicket is! String || holdTicket.isEmpty) {
      return;
    }
    if (asked != _holdAsked || _ticket != ticket) {
      // 等回答的时候已经上锁 / 不播了 / 换了合集：这张不要。
      unawaited(_endPlayback(holdTicket));
      return;
    }
    Set<String> strings(String key) => <String>{
      if (reply.json?[key] case final List<Object?> items)
        for (final Object? e in items)
          if (e is String) e,
    };
    final Set<String> tracks = strings('trackIds');
    // 还没轮到的也先记成不留痕的：等整库到期后才播到它，那时已经看不出它是凭授权放的。
    _transientTracks.addAll(tracks);
    _hold = _PlaybackHold(
      ticket: holdTicket,
      collection: held,
      tracks: tracks,
      covers: strings('coverRefs'),
      playing: playing,
      now: _now(),
    );
    _holdTimer?.cancel();
    _holdTimer = Timer.periodic(_holdCheck, (_) => unawaited(checkHold()));
  }

  bool _canReadCover(String ref) =>
      _unlocked.value ||
      (_hold?.covers.contains(musicHostCoverRefWithoutMark(ref)) ?? false);

  /// 正在听的合集里有没有这一首。
  bool canHold(String trackUid) => _hold?.tracks.contains(trackUid) ?? false;

  /// 播完 / 退出播放 / 换到别处去了：放掉正在听的合集。
  void stopPlaying() {
    _holdAsked = null;
    _dropHold(tellHost: true);
  }

  static const String _playbackPath = '$kRemoteMusicRoutePrefix/playback';

  /// 每分钟看一眼：在播就隔几分钟告诉 host 一声（刚停下也说一次，两边从同一刻起算），
  /// 停够 [kPlaybackIdle] 就放掉。
  @visibleForTesting
  Future<void> checkHold() async {
    final _PlaybackHold? hold = _hold;
    if (hold == null) return;
    final DateTime now = _now();
    if (!hold.playing()) {
      if (now.difference(hold.lastPlaying) >= kPlaybackIdle) {
        _dropHold(tellHost: true);
        return;
      }
      if (!hold.lastPlaying.isAfter(hold.lastTouch)) return;
    } else {
      hold.lastPlaying = now;
      if (now.difference(hold.lastTouch) < _holdTouch) return;
    }
    hold.lastTouch = now;
    try {
      final InterconnectMusicResponse r = await _private!.request(
        'PUT',
        _playbackPath,
        timeout: timeout,
        ticket: hold.ticket,
      );
      if ((r.status == 401 || r.status == 403) && identical(_hold, hold)) {
        _dropHold();
      }
    } on InterconnectMusicUnreachable {
      // 一时连不上不算撤权：host 那边到时自己作废，下次再说。
    }
  }

  void _dropHold({bool tellHost = false}) {
    final _PlaybackHold? hold = _hold;
    if (hold == null) return;
    _hold = null;
    _holdTimer?.cancel();
    _holdTimer = null;
    if (tellHost) unawaited(_endPlayback(hold.ticket));
    if (_ticket != null) return;
    // 整库早已到期，靠它放着的那几首也到此为止。
    MediaLockSession.instance.unlocked.removeListener(_localChanged);
    _closeProtected();
    InterconnectMusicHosts.accessRevision.value++;
  }

  Future<void> _endPlayback(String ticket) async {
    try {
      await _private!.request(
        'DELETE',
        _playbackPath,
        timeout: timeout,
        ticket: ticket,
      );
    } on InterconnectMusicUnreachable {
      // 没送到的由 host 按闲置回收。
    }
  }

  /// 收掉不再有权放的流与封面。
  void _closeProtected() {
    ++_revision;
    for (final RemoteCoverImage cover in _covers) {
      unawaited(cover.evict());
    }
    _covers.clear();
    final List<String> gone = <String>[
      for (final MapEntry<String, String?> e in _protectedStreams.entries)
        if (e.value == null || !canHold(e.value!)) e.key,
    ];
    _trackTickets.removeWhere(gone.contains);
    for (final String t in gone) {
      unawaited(_release(t));
    }
  }

  /// 读票到期：整库照常重新藏起来；正在听的合集留着播完。
  Future<void> _expire() async {
    if (_hold == null) return relock();
    if (_ticket == null) return;
    // 读票由 host 按同一个时刻作废，不去收：收回 = 手动上锁，会连正在听的一起收掉。
    _ticket = null;
    _expiry = null;
    _timer?.cancel();
    _unlocked.value = false;
    _closeProtected();
    InterconnectMusicHosts.accessRevision.value++;
  }

  final Set<RemoteCoverImage> _covers = <RemoteCoverImage>{};

  void _localChanged() {
    if (!MediaLockSession.instance.isUnlocked) unawaited(relock());
  }

  Future<bool> unlock(String passcode) async {
    final ChannelInterconnectMusicTransport? secure = _private;
    if (secure == null || _disposed || passcode.isEmpty) return false;
    if (_ticket != null) return true;
    final int revision = ++_revision;
    const String path = '$kRemoteMusicRoutePrefix/unlock';
    try {
      // 先让主机认证设备身份。共享 token 即使能看公开库也不允许提交口令。
      final InterconnectMusicResponse probe = await secure.request(
        'GET',
        path,
        timeout: timeout,
      );
      if (probe.status != 204 || revision != _revision) return false;
      final InterconnectMusicResponse reply = await secure.request(
        'POST',
        path,
        timeout: timeout,
        json: <String, String>{'passcode': passcode},
      );
      final Object? ticket = reply.json?['ticket'];
      final Object? expiry = reply.json?['expiresAt'];
      if (reply.status != 200 ||
          ticket is! String ||
          ticket.isEmpty ||
          expiry is! int) {
        return false;
      }
      _hostHoldsPlayback = reply.json?['playback'] == true;
      final DateTime expires = DateTime.fromMillisecondsSinceEpoch(expiry);
      final Duration remaining = expires.difference(_now());
      if (revision != _revision || remaining <= Duration.zero) {
        await _revoke(ticket);
        return false;
      }
      _ticket = ticket;
      _expiry = expires;
      // 上一次留下的合集还在放时已经听着了，不重复挂。
      MediaLockSession.instance.unlocked
        ..removeListener(_localChanged)
        ..addListener(_localChanged);
      _timer = Timer(
        remaining > const Duration(minutes: 30)
            ? const Duration(minutes: 30)
            : remaining,
        () => unawaited(_expire()),
      );
      _unlocked.value = true;
      InterconnectMusicHosts.accessRevision.value++;
      return true;
    } on InterconnectMusicUnreachable {
      return false;
    } on ArgumentError {
      return false;
    }
  }

  /// 凭读票借用这台 host 上锁的音乐插件（`interconnect_plugin_relay.dart`）。没解锁 / 到期 / 被收回抛
  /// [InterconnectMusicUnreachable]；连不上也当场收回，与浏览曲库同一条规矩。
  Future<InterconnectMusicResponse> guestPluginRequest(
    String method,
    String path, {
    Object? json,
    required Duration timeout,
  }) async {
    if (_expiry case final DateTime expiry when !_now().isBefore(expiry)) {
      unawaited(_expire());
    }
    final String? ticket = _ticket;
    if (ticket == null) {
      throw const InterconnectMusicUnreachable('session_closed');
    }
    try {
      final InterconnectMusicResponse r = await _private!.request(
        method,
        path,
        json: json,
        timeout: timeout,
        ticket: ticket,
      );
      if (r.status == 401 ||
          (r.status == 403 && r.json?['error'] == kPluginRelaySessionExpired)) {
        throw const InterconnectMusicUnreachable('session_expired');
      }
      if (_ticket != ticket) {
        throw const InterconnectMusicUnreachable('session_closed');
      }
      return r;
    } on InterconnectMusicUnreachable {
      if (_ticket == ticket) unawaited(_expire());
      rethrow;
    }
  }

  Future<void> _revoke(String ticket) async {
    try {
      await _private!.request(
        'POST',
        '$kRemoteMusicRoutePrefix/relock',
        timeout: timeout,
        ticket: ticket,
      );
    } on InterconnectMusicUnreachable {
      // 断线先销毁本地授权；未送达的撤销由服务端到期回收。
    }
  }

  /// 上锁：整库与正在听的合集一起收回。
  Future<void> relock() async {
    ++_revision;
    final String? old = _ticket;
    final _PlaybackHold? hold = _hold;
    _ticket = null;
    _expiry = null;
    _hold = null;
    _holdAsked = null;
    _timer?.cancel();
    _holdTimer?.cancel();
    _holdTimer = null;
    MediaLockSession.instance.unlocked.removeListener(_localChanged);
    if (old == null && hold == null) return;
    _unlocked.value = false;
    InterconnectMusicHosts.accessRevision.value++;
    for (final RemoteCoverImage cover in _covers) {
      unawaited(cover.evict());
    }
    _covers.clear();
    final List<String> streams = _protectedStreams.keys.toList();
    _trackTickets.removeWhere(_protectedStreams.containsKey);
    await Future.wait(<Future<void>>[
      if (old != null) _revoke(old),
      if (hold != null) _endPlayback(hold.ticket),
      for (final String t in streams) _release(t),
    ]);
  }

  /// [track] / [cover]：这次读的是哪首曲目 / 哪张封面的东西；读票到期后，正在听的合集里的凭
  /// 播放票读，其余一律走公开视图。
  Future<InterconnectMusicResponse> _read(
    String method,
    String path, {
    Object? json,
    Map<String, String> query = const <String, String>{},
    required Duration timeout,
    String? track,
    String? cover,
  }) async {
    if (_expiry case final DateTime expiry when !_now().isBefore(expiry)) {
      unawaited(_expire());
      if (!(track != null && canHold(track)) &&
          !(cover != null && _canReadCover(cover))) {
        throw const InterconnectMusicUnreachable('session_expired');
      }
    }
    final String? ticket = _ticket;
    final _PlaybackHold? hold = _hold;
    if (ticket == null &&
        hold != null &&
        (hold.tracks.contains(track) || hold.covers.contains(cover))) {
      final InterconnectMusicResponse result = await _private!.request(
        method,
        path,
        query: query,
        json: json,
        timeout: timeout,
        ticket: hold.ticket,
      );
      if (!identical(_hold, hold)) {
        throw const InterconnectMusicUnreachable('session_closed');
      }
      if (result.status == 401 || result.status == 403) {
        _dropHold();
        throw const InterconnectMusicUnreachable('session_expired');
      }
      return result;
    }
    if (ticket == null) {
      return _transport.send(
        method,
        path,
        query: query,
        json: json,
        timeout: timeout,
      );
    }
    final int revision = _revision;
    try {
      final InterconnectMusicResponse result = await _private!.request(
        method,
        path,
        query: query,
        json: json,
        timeout: timeout,
        ticket: ticket,
      );
      if (_expiry case final DateTime expiry when !_now().isBefore(expiry)) {
        unawaited(_expire());
      }
      if (_closedSince(revision, track)) {
        throw const InterconnectMusicUnreachable('session_closed');
      }
      if (result.status == 403 || result.status == 401) {
        throw const InterconnectMusicUnreachable('session_expired');
      }
      return result;
    } on InterconnectMusicUnreachable catch (e) {
      // 读票没用了 / 连不上：整库藏起来；正在听的合集有自己的票，撤没撤权由它自己的请求知道。
      if (revision == _revision) unawaited(_expire());
      if (e.code == 'session_expired' &&
          _ticket == null &&
          track != null &&
          canHold(track)) {
        return _read(
          method,
          path,
          json: json,
          query: query,
          timeout: timeout,
          track: track,
        );
      }
      rethrow;
    }
  }

  /// 从第 [revision] 代授权起到现在，读 [track] 的权已经没了（正在听的合集里的不受到期影响）。
  bool _closedSince(int revision, String? track) =>
      revision != _revision && (track == null || !canHold(track));

  /// 起播签到、还没释放的曲目票（旧 → 新）。
  final List<String> _trackTickets = <String>[];

  /// 凭临时授权签的流票 → 它属于哪首曲目（MV 不知道属于哪首时为 null）。
  final Map<String, String?> _protectedStreams = <String, String?>{};

  /// 列过的 MV → 曲目：MV 的流按它所属的曲目判还能不能放。
  final Map<String, String> _videoTracks = <String, String>{};

  /// 同时留着的曲目票数：当前曲 + 预载的下一首 + 一张余量（快速切歌时上一首可能还在收尾）。
  static const int kHeldTrackTickets = 3;

  @visibleForTesting
  List<String> get heldTrackTickets => List<String>.unmodifiable(_trackTickets);

  // ── 浏览 ──

  @override
  Future<MusicServerPage<MusicServerAlbum>> listAlbums({
    int offset = 0,
    int limit = kMusicServerPageSize,
    MusicServerAlbumSort sort = MusicServerAlbumSort.name,
  }) async {
    final RemoteMusicPage<RemoteMusicAlbum> page =
        RemoteMusicPage.fromJson<RemoteMusicAlbum>(
          await _getJson(
            'albums',
            query: <String, String>{
              'offset': '$offset',
              'limit': '$limit',
              'sort': sort.name,
            },
          ),
          RemoteMusicAlbum.fromJson,
        );
    return MusicServerPage<MusicServerAlbum>(
      items: page.items.map(_album).toList(growable: false),
      nextOffset: page.nextOffset,
      total: page.total,
    );
  }

  @override
  Future<List<MusicServerTrack>> albumTracks(String albumId) async =>
      _tracks(await _getJson('albums/${_seg(albumId)}/tracks'));

  @override
  Future<List<MusicServerArtist>> listArtists() async {
    final List<MusicServerArtist> out = <MusicServerArtist>[];
    int? offset = 0;
    while (offset != null) {
      final RemoteMusicPage<RemoteMusicArtist> page =
          RemoteMusicPage.fromJson<RemoteMusicArtist>(
            await _getJson(
              'artists',
              query: <String, String>{
                'offset': '$offset',
                'limit': '$kRemoteMusicPageLimit',
              },
            ),
            RemoteMusicArtist.fromJson,
          );
      out.addAll(page.items.map(_artist));
      // host 给的下一页必须前进，防止坏 host 把这里拖成死循环。
      final int? next = page.nextOffset;
      offset = next != null && next > offset ? next : null;
    }
    return out;
  }

  @override
  Future<List<MusicServerAlbum>> artistAlbums(String artistId) async =>
      RemoteMusicPage.fromJson<RemoteMusicAlbum>(
        await _getJson('artists/${_seg(artistId)}/albums'),
        RemoteMusicAlbum.fromJson,
      ).items.map(_album).toList(growable: false);

  @override
  Future<MusicServerPage<MusicServerPlaylist>> listPlaylists({
    int offset = 0,
    int limit = kMusicServerPageSize,
  }) async {
    final RemoteMusicPage<RemoteMusicPlaylist> page =
        RemoteMusicPage.fromJson<RemoteMusicPlaylist>(
          await _getJson(
            'playlists',
            query: <String, String>{'offset': '$offset', 'limit': '$limit'},
          ),
          RemoteMusicPlaylist.fromJson,
        );
    return MusicServerPage<MusicServerPlaylist>(
      items: page.items.map(_playlist).toList(growable: false),
      nextOffset: page.nextOffset,
      total: page.total,
    );
  }

  @override
  Future<List<MusicServerTrack>> playlistTracks(String playlistId) async =>
      _tracks(await _getJson('playlists/${_seg(playlistId)}/tracks'));

  @override
  Future<MusicServerSearchResult> search(String query, {int limit = 30}) async {
    if (query.trim().isEmpty) return const MusicServerSearchResult();
    final RemoteMusicSearchResult r = RemoteMusicSearchResult.fromJson(
      await _getJson(
        'search',
        query: <String, String>{'q': query.trim(), 'limit': '$limit'},
      ),
    );
    return MusicServerSearchResult(
      albums: r.albums.map(_album).toList(growable: false),
      artists: r.artists.map(_artist).toList(growable: false),
      tracks: <MusicServerTrack>[
        for (final RemoteMusicTrack t in r.tracks)
          if (_playable(t)) _track(t),
      ],
      playlists: r.playlists.map(_playlist).toList(growable: false),
    );
  }

  /// 占位地址（起播时才签票，[InterconnectMusicHosts.openTrackPath]）。host 原样直出，不转码。
  @override
  MusicServerStream streamFor(MusicServerTrack track, {int? maxBitrateKbps}) =>
      MusicServerStream(
        uri: Uri.parse(fushiHostMusicTrackPath(serverId, track.id)),
        transcoded: false,
        codec: track.codec ?? track.container,
        bitrateKbps: track.bitrateKbps,
      );

  @override
  Uri? coverUri(String? coverRef, {int size = kMusicServerCoverSize}) =>
      coverRef == null || coverRef.isEmpty
      ? null
      : Uri.parse(fushiHostMusicCoverPath(serverId, coverRef));

  /// 实例跨页面共享，页面关掉时不关传输（见类注释）。
  @override
  void close() {}

  /// 释放手里的票、关传输（host 从配对表消失 / 不再提供音乐库时由 [InterconnectMusicHosts] 调）。
  Future<void> dispose() async {
    _disposed = true;
    await relock();
    _private?.close();
    final List<String> tickets = List<String>.of(_trackTickets);
    _trackTickets.clear();
    await Future.wait(<Future<void>>[
      for (final String t in tickets) _release(t),
    ]);
    _transport.close();
  }

  // ── 取流 ──

  /// 签一首曲目的流票（host 的 `track_uid`）。host 截好段（光盘 / CDDA / 转码，回 `segmentApplied`）时
  /// 流就是这一首；否则 CUE 虚拟曲目的起止取 host 的曲目行，由播放器拼 EDL 段。
  ///
  /// [forDownload]：下载到本机（design-imusic-q12）——原样音质（不带码率上限），且要「就是这一首」的
  /// 文件（CUE 虚拟曲目由 host 无损截段）。
  Future<InterconnectMusicOpenedTrack> openTrack(
    String trackUid, {
    bool forDownload = false,
  }) async => (await _open(trackUid, forDownload: forDownload)).opened;

  /// 离线副本下载（design-imusic-q12，与 Jellyfin / Subsonic 同一条离线副本管线）：原样音质、整首
  /// （CUE 虚拟曲目由 host 无损截段），每次开跑 / 续传现签一张票；地址在通道之外直接取，按这次
  /// 走的地址的证书指纹钉扎。
  @override
  Future<MusicServerDownloadSource> downloadSourceFor(
    MusicServerTrack track,
  ) async {
    final ({InterconnectMusicOpenedTrack opened, String? pin}) o = await _open(
      track.id,
      forDownload: true,
    );
    return MusicServerDownloadSource(
      uri: Uri.parse(o.opened.url),
      extensionHint: (track.container ?? track.codec)?.toLowerCase(),
      pinnedFingerprint: o.pin,
    );
  }

  Future<({InterconnectMusicOpenedTrack opened, String? pin})> _open(
    String trackUid, {
    required bool forDownload,
  }) async {
    if (forDownload && (_ticket != null || canHold(trackUid))) {
      throw const InterconnectMusicHostError(403, 'download');
    }
    if (_ticket != null) _transientTracks.add(trackUid);
    final int revision = _revision;
    final Map<String, Object?> meta = await _getJson(
      'tracks/${_seg(trackUid)}',
      track: trackUid,
    );
    if (_closedSince(revision, trackUid)) {
      throw const InterconnectMusicUnreachable('session_closed');
    }
    final int? cap = forDownload ? null : _maxBitrateKbps();
    final ({Uri url, String ticket, Map<String, Object?> info, String? pin})
    stream = await _issue(
      LibraryMediaStreamKind.musicTrack,
      trackUid,
      options: <String, Object?>{
        kMusicStreamOptionMaxBitrate: ?cap,
        if (forDownload) kMusicStreamOptionSegment: true,
      },
    );
    final RemoteMusicTrack? track;
    try {
      if (_closedSince(revision, trackUid)) {
        throw const InterconnectMusicUnreachable('session_closed');
      }
      track = RemoteMusicTrack.fromJson(meta);
    } on Object {
      unawaited(_release(stream.ticket));
      rethrow;
    }
    // 下载的票不进播放的环（切几首歌就会把还在下的票释放掉）；由 host 的 TTL / 上限收。
    if (!forDownload) {
      _trackTickets.add(stream.ticket);
      while (_trackTickets.length > kHeldTrackTickets) {
        unawaited(_release(_trackTickets.removeAt(0)));
      }
    }
    final bool applied = stream.info['segmentApplied'] == true;
    return (
      opened: (
        url: stream.url.toString(),
        startMs: applied ? null : track?.cueStartMs,
        endMs: applied ? null : track?.cueEndMs,
      ),
      pin: stream.pin,
    );
  }

  Future<({Uri url, String ticket, Map<String, Object?> info, String? pin})>
  _issue(
    LibraryMediaStreamKind kind,
    String id, {
    Map<String, Object?>? options,
  }) async {
    final int revision = _revision;
    final String? track = kind == LibraryMediaStreamKind.musicVideo
        ? _videoTracks[id]
        : id;
    final bool protected = _ticket != null || (track != null && canHold(track));
    final InterconnectMusicResponse res = await _read(
      'POST',
      kLibraryMediaStreamUrlPath,
      json: <String, Object?>{
        'kind': kind.wireName,
        'id': id,
        if (options != null && options.isNotEmpty) 'options': options,
      },
      timeout: timeout,
      track: track,
    );
    _check(res, kLibraryMediaStreamUrlPath);
    final Map<String, Object?>? body = res.json;
    final Object? url = body?['url'];
    final Object? ticket = body?['ticket'];
    if (url is! String || ticket is! String) {
      throw const FormatException('streamurl: missing url / ticket');
    }
    // host 回的是它看到的请求地址；按本次实际走的地址重拼（中继 / 换路时 host 看到的不一定可达）。
    final Uri issued = Uri.parse(url);
    final Uri? resolved = res.resolve(issued.path, issued.queryParameters);
    if (resolved == null) throw const FormatException('streamurl: bad url');
    if (protected) {
      if (_closedSince(revision, track) || resolved.scheme != 'https') {
        throw const InterconnectMusicUnreachable('session_closed');
      }
      _protectedStreams[ticket] = track;
    }
    return (url: resolved, ticket: ticket, info: body!, pin: res.pin);
  }

  Future<void> _release(String ticket) async {
    try {
      _protectedStreams.remove(ticket);
      final InterconnectMusicTransport transport = _private ?? _transport;
      await transport.send(
        'POST',
        kLibraryMediaStreamReleasePath,
        query: <String, String>{'ticket': ticket},
        timeout: timeout,
      );
    } on Object catch (e) {
      // 释放是礼貌：host 侧有 TTL 与上限兜底，离线时放弃即可。
      debugPrint('[music-interconnect] release ticket failed: $e');
    }
  }

  // ── 封面 ──

  /// 封面字节（[coverRef] 来自曲目 / 专辑的 `coverRef`）。
  @override
  Future<Uint8List> coverBytes(String coverRef) async {
    final String ref = musicHostCoverRefWithoutMark(coverRef);
    final String path = '$kRemoteMusicRoutePrefix/covers/${_seg(ref)}';
    final InterconnectMusicResponse res = await _read(
      'GET',
      path,
      timeout: timeout,
      cover: ref,
    );
    _check(res, path);
    return res.bytes;
  }

  // ── 歌单编辑（写回 host） ──

  @override
  Future<MusicServerPlaylist> createPlaylist(
    String name, {
    List<String> trackIds = const <String>[],
  }) async {
    final RemoteMusicPlaylist? p = RemoteMusicPlaylist.fromJson(
      await _sendJson('POST', 'playlists', <String, Object?>{
        'name': name,
        'trackIds': trackIds,
      }),
    );
    if (p == null) throw const FormatException('playlist');
    return _playlist(p);
  }

  @override
  Future<void> addToPlaylist(String playlistId, List<String> trackIds) =>
      _sendJson(
        'POST',
        'playlists/${_seg(playlistId)}/tracks',
        <String, Object?>{'trackIds': trackIds},
      );

  @override
  Future<void> removeFromPlaylist(String playlistId, List<String> entryIds) =>
      _sendJson(
        'POST',
        'playlists/${_seg(playlistId)}/entries/remove',
        <String, Object?>{'entryIds': entryIds},
      );

  @override
  Future<void> movePlaylistEntry(
    String playlistId,
    String entryId,
    int newIndex,
  ) => _sendJson(
    'PUT',
    'playlists/${_seg(playlistId)}/entries/${_seg(entryId)}/position',
    <String, Object?>{'index': newIndex},
  );

  @override
  Future<void> renamePlaylist(String playlistId, String name) => _sendJson(
    'PUT',
    'playlists/${_seg(playlistId)}',
    <String, Object?>{'name': name},
  );

  @override
  Future<void> deletePlaylist(String playlistId) =>
      _sendJson('DELETE', 'playlists/${_seg(playlistId)}', null);

  // ── 歌词（host 上生效的那份；修改写回） ──

  @override
  Future<MusicHostLyrics?> lyricsFor(String trackId) async {
    final String path =
        '$kRemoteMusicRoutePrefix/tracks/${_seg(trackId)}/lyrics';
    final InterconnectMusicResponse res = await _read(
      'GET',
      path,
      timeout: timeout,
      track: trackId,
    );
    if (res.status == 204 || res.status == 404) return null;
    _check(res, path);
    final Map<String, Object?>? body = res.json;
    final RemoteMusicLyrics? l = body == null
        ? null
        : RemoteMusicLyrics.fromJson(body);
    if (l == null) return null;
    return MusicHostLyrics(
      source: l.source,
      format: l.format,
      raw: l.raw,
      offsetMs: l.offsetMs,
      isUserEdited: l.isUserEdited,
    );
  }

  @override
  Future<void> setLyricsOffset(
    String trackId, {
    required String source,
    required int offsetMs,
  }) => _sendJson(
    'PUT',
    'tracks/${_seg(trackId)}/lyrics/offset',
    <String, Object?>{
      'source': source,
      'offsetMs': offsetMs,
      // host 按 updatedAt 后写为准（两台设备同时调时谁晚谁赢）。
      'updatedAt': _now().millisecondsSinceEpoch,
    },
  );

  @override
  Future<void> chooseLyrics(
    String trackId, {
    required String format,
    required List<int> raw,
    required int offsetMs,
  }) => _sendJson('PUT', 'tracks/${_seg(trackId)}/lyrics', <String, Object?>{
    'format': format,
    'raw': base64Encode(raw),
    'offsetMs': offsetMs,
  });

  // ── MV（host 上的绑定；画面按需签票取流） ──

  @override
  Future<List<MusicServerVideo>> videosFor(String trackId) async {
    final Map<String, Object?> body = await _getJson(
      'tracks/${_seg(trackId)}/videos',
      track: trackId,
    );
    final Object? items = body['items'];
    final List<MusicServerVideo> videos = <MusicServerVideo>[
      if (items is List)
        for (final Object? e in items)
          if (e is Map<String, Object?>)
            if (RemoteMusicVideo.fromJson(e) case final RemoteMusicVideo v)
              MusicServerVideo(
                id: '${v.videoId}',
                kind: v.kind,
                offsetMs: v.offsetMs,
                isUserBound: v.isUserBound,
                youtubeRef: v.youtubeRef,
                label: v.label,
              ),
    ];
    for (final MusicServerVideo v in videos) {
      _videoTracks[v.id] = trackId;
    }
    return videos;
  }

  /// 曲目本身是 MV 视频时（host 曲目的 `isVideo`），给歌词页背景另签一条「原样」的画面流：音频由引擎
  /// 那条流放（可能转了码），画面读同一个原文件，两条连接（design-imusic-q8 选 a）。[offsetMs] 是 MV 时刻
  /// 相对曲目时刻的偏移（CUE 曲目 = 起点）。不是视频回 null。
  Future<({MusicServerMediaLease lease, int offsetMs})?> openTrackPicture(
    String trackUid,
  ) async {
    final RemoteMusicTrack? t = RemoteMusicTrack.fromJson(
      await _getJson('tracks/${_seg(trackUid)}', track: trackUid),
    );
    if (t == null || !t.isVideo) return null;
    final ({Uri url, String ticket, Map<String, Object?> info, String? pin}) s =
        await _issue(LibraryMediaStreamKind.musicTrack, trackUid);
    return (lease: _lease(s), offsetMs: t.cueStartMs ?? 0);
  }

  MusicServerMediaLease _lease(
    ({Uri url, String ticket, Map<String, Object?> info, String? pin}) s,
  ) {
    bool released = false;
    return MusicServerMediaLease(
      uri: s.url,
      release: () async {
        if (released) return;
        released = true;
        await _release(s.ticket);
      },
    );
  }

  /// 请 host 重新找本机 MV（design-imusic-q9）。回这次绑上的个数。
  Future<int> rematchVideos(String trackId) async {
    final Map<String, Object?> body = await _sendJson(
      'POST',
      'tracks/${_seg(trackId)}/videos/rematch',
      null,
    );
    final Object? n = body['bound'];
    return n is int ? n : 0;
  }

  /// host 给的待确认 MV 候选（[RemoteMusicVideoCandidateSource]）。
  Future<List<RemoteMusicVideoCandidate>> videoCandidates(
    String trackId,
    String source,
  ) async {
    final Map<String, Object?> body = await _getJson(
      'tracks/${_seg(trackId)}/videos/candidates',
      query: <String, String>{'source': source},
    );
    final Object? items = body['items'];
    return <RemoteMusicVideoCandidate>[
      if (items is List)
        for (final Object? e in items)
          if (e is Map<String, Object?>)
            if (RemoteMusicVideoCandidate.fromJson(e)
                case final RemoteMusicVideoCandidate c)
              c,
    ];
  }

  /// 请 host 绑定选定的候选。
  Future<void> bindVideo(String trackId, RemoteMusicVideoCandidate candidate) =>
      _sendJson('POST', 'tracks/${_seg(trackId)}/videos', candidate.toJson());

  /// 请 host 解绑一条 MV。
  Future<void> unbindVideo(String trackId, MusicServerVideo video) => _sendJson(
    'DELETE',
    'tracks/${_seg(trackId)}/videos/${_seg(video.id)}',
    null,
  );

  @override
  Future<MusicServerMediaLease> openVideo(MusicServerVideo video) async {
    if (video.youtubeRef != null) {
      throw StateError('YouTube MV is played by the client YouTube source');
    }
    return _lease(await _issue(LibraryMediaStreamKind.musicVideo, video.id));
  }

  @override
  Future<void> setVideoOffset(MusicServerVideo video, int offsetMs) =>
      _sendJson('PUT', 'videos/${_seg(video.id)}/offset', <String, Object?>{
        'offsetMs': offsetMs,
        'updatedAt': _now().millisecondsSinceEpoch,
      });

  // ── 内部 ──

  static String _seg(String id) => Uri.encodeComponent(id);

  Future<Map<String, Object?>> _getJson(
    String route, {
    Map<String, String> query = const <String, String>{},
    String? track,
  }) async {
    final String path = '$kRemoteMusicRoutePrefix/$route';
    final InterconnectMusicResponse res = await _read(
      'GET',
      path,
      query: query,
      timeout: timeout,
      track: track,
    );
    _check(res, path);
    final Map<String, Object?>? body = res.json;
    if (body == null) throw FormatException('$path: not a JSON object');
    return body;
  }

  Future<Map<String, Object?>> _sendJson(
    String method,
    String route,
    Object? json,
  ) async {
    final String path = '$kRemoteMusicRoutePrefix/$route';
    if (_ticket != null) throw const InterconnectMusicHostError(403, 'write');
    final InterconnectMusicResponse res = await _transport.send(
      method,
      path,
      json: json,
      timeout: timeout,
    );
    _check(res, path);
    return res.json ?? const <String, Object?>{};
  }

  static void _check(InterconnectMusicResponse res, String path) {
    if (res.status < 200 || res.status >= 300) {
      throw InterconnectMusicHostError(res.status, path);
    }
  }

  /// 这台 host 确实给不出字节的才不列（host 已经把网络来源 / 光盘 / CDDA 经自己给出，只剩无头服务端
  /// 没有网络来源解析器、非 Windows host 的 CDDA 这类）。曲目本身是 MV 视频的照常列：音频与画面
  /// 两条连接（design-imusic-q8 选 a）。
  static bool _playable(RemoteMusicTrack t) => t.unplayableReason == null;

  List<MusicServerTrack> _tracks(Map<String, Object?> body) {
    final Object? items = body['items'];
    return <MusicServerTrack>[
      if (items is List)
        for (final Object? e in items)
          if (e is Map<String, Object?>)
            if (RemoteMusicTrack.fromJson(e) case final RemoteMusicTrack t)
              // 这台 host 给不出字节的不列出，与服务器页「放不了的曲目不列出」一致。
              if (_playable(t)) _track(t),
    ];
  }

  MusicServerTrack _track(RemoteMusicTrack t) {
    if (_ticket != null) _transientTracks.add(t.id);
    return MusicServerTrack(
      id: t.id,
      title: t.title,
      artist: t.artist,
      album: t.album,
      albumId: t.albumId,
      discNo: t.discNo,
      trackNo: t.trackNo,
      durationMs: t.durationMs,
      container: t.container,
      codec: t.codec,
      bitrateKbps: t.bitrateKbps,
      sampleRate: t.sampleRate,
      bitDepth: t.bitDepth,
      channels: t.channels,
      sizeBytes: t.sizeBytes,
      coverRef: musicHostCoverRefOf(t.coverRef, nsfw: t.nsfw),
      playlistEntryId: t.playlistEntryId,
    );
  }

  static MusicServerAlbum _album(RemoteMusicAlbum a) => MusicServerAlbum(
    id: a.id,
    title: a.title,
    artist: a.artist,
    artistId: a.artistId,
    year: a.year,
    trackCount: a.trackCount,
    durationMs: a.durationMs,
    coverRef: musicHostCoverRefOf(a.coverRef, nsfw: a.nsfw),
  );

  static MusicServerArtist _artist(RemoteMusicArtist a) => MusicServerArtist(
    id: a.id,
    name: a.name,
    albumCount: a.albumCount,
    coverRef: a.coverRef,
  );

  static MusicServerPlaylist _playlist(RemoteMusicPlaylist p) =>
      MusicServerPlaylist(
        id: p.id,
        title: p.title,
        trackCount: p.trackCount,
        durationMs: p.durationMs,
        coverRef: p.coverRef,
        editable: p.editable,
      );
}

/// 正在听的合集：host 定下的曲目与封面，凭 [ticket] 读。
class _PlaybackHold {
  _PlaybackHold({
    required this.ticket,
    required this.collection,
    required this.tracks,
    required this.covers,
    required this.playing,
    required DateTime now,
  }) : lastPlaying = now,
       lastTouch = now;

  final String ticket;

  /// 专辑 / 歌单 id；只留单独一首时为 null。
  final String? collection;
  final Set<String> tracks;
  final Set<String> covers;
  final bool Function() playing;
  DateTime lastPlaying;
  DateTime lastTouch;
}

/// 一台已配对设备的探测结果。
@immutable
class InterconnectMusicHostStatus {
  const InterconnectMusicHostStatus({
    required this.hostId,
    required this.displayName,
    required this.reachable,
    this.browser,
  });

  /// 配对身份（[InterconnectHostRef.key]）。
  final String hostId;
  final String displayName;

  /// 拿到了能力表；false = 离线 / 不可达 / 凭据被拒。
  final bool reachable;

  /// 提供音乐库时的浏览器；[reachable] 却为 null = 这台设备不（再）提供音乐库。
  final InterconnectMusicBrowser? browser;
}

/// 还没探到（或离线）的设备用的传输：真的要发请求时才去找这台 host，找不到抛
/// [InterconnectMusicUnreachable]。封面占位、专辑页打开走的是同一个浏览器接口，不用另写离线分支。
class _OnDemandHostTransport implements InterconnectMusicTransport {
  const _OnDemandHostTransport(this._hosts, this._hostId);

  final InterconnectMusicHosts _hosts;
  final String _hostId;

  @override
  Future<InterconnectMusicResponse> send(
    String method,
    String path, {
    Map<String, String> query = const <String, String>{},
    Object? json,
    required Duration timeout,
  }) async {
    final InterconnectMusicBrowser? b = await _hosts.browserFor(_hostId);
    if (b == null) throw const InterconnectMusicUnreachable('no_host');
    return b._transport.send(
      method,
      path,
      query: query,
      json: json,
      timeout: timeout,
    );
  }

  @override
  Future<Map<String, Object?>?> capabilities({
    required Duration timeout,
  }) async => null;

  @override
  void close() {}
}

/// 本机已配对 host 里提供音乐库的那些（按配对表顺序）。每台 host 一个 [InterconnectMusicBrowser]，
/// 跨页面复用；能力探测按 [cacheTtl] 缓存（服务器页 / 混排 / 起播都会问，不能每次都探每台 host）。
///
/// 进程级实例 [instance] 由 `AppModel` 建音乐会话时装上；起播（[openTrackPath]）与封面
/// （[fetchRemoteCover]）经它找到 host。
class InterconnectMusicHosts implements RemoteCoverFetcher {
  InterconnectMusicHosts(
    this._repository, {
    this.cacheTtl = const Duration(minutes: 1),
    this.probeTimeout = const Duration(seconds: 6),
    int? Function()? maxBitrateKbps,
    @visibleForTesting
    InterconnectMusicTransport Function(InterconnectHostRef host)?
    transportFactory,
    @visibleForTesting DateTime Function()? now,
  }) : _transportFactory = transportFactory,
       _maxBitrateKbps = maxBitrateKbps,
       _now = now ?? DateTime.now;

  final int? Function()? _maxBitrateKbps;

  /// 进程级装配点（`AppModel` 装）；未装配（测试 / 无头入口）时没有互联音乐库。
  static InterconnectMusicHosts? instance;
  static final ValueNotifier<int> accessRevision = ValueNotifier<int>(0);

  final SyncRepository Function() _repository;
  final InterconnectMusicTransport Function(InterconnectHostRef host)?
  _transportFactory;
  final DateTime Function() _now;

  final Duration cacheTtl;
  final Duration probeTimeout;

  final Map<String, InterconnectMusicBrowser> _browsers =
      <String, InterconnectMusicBrowser>{};
  List<InterconnectMusicBrowser>? _available;
  DateTime? _probedAt;
  Future<List<InterconnectMusicBrowser>>? _probing;

  final Map<String, Set<String>> _transient = <String, Set<String>>{};
  bool isTransientUid(String uid) =>
      _guestTrackUids.contains(uid) ||
      _transient.values.any((Set<String> ids) => ids.contains(uid));

  // ── 借用的上锁插件（拍板台 tDyEtCXue1，目录在 `plugin_client/music_plugin_relay_client.dart`）──

  /// 本机自己装着这个插件：同名时用本机的，不算借用。由音乐域装配。
  static bool Function(String pluginId)? hasLocalPlugin;

  /// 本次运行里借用过的插件 → 它所在的 host。到期后仍记着：队列里剩下的曲目照样不留痕。
  final Map<String, String> _guestPlugins = <String, String>{};
  final Set<String> _guestTrackUids = <String>{};
  final Set<String> _guestCovers = <String>{};

  /// 整库解锁着的 host。
  List<InterconnectMusicBrowser> get unlockedHosts =>
      <InterconnectMusicBrowser>[
        for (final InterconnectMusicBrowser b in _browsers.values)
          if (b.unlocked.value) b,
      ];

  void noteGuestPlugin(String pluginId, String hostId) =>
      _guestPlugins[pluginId] = hostId;

  /// 这个插件改由别的途径正常可用（主人取消了上锁）：不再按借用算。
  void forgetGuestPlugin(String pluginId) => _guestPlugins.remove(pluginId);

  bool isGuestPlugin(String pluginId) =>
      _guestPlugins.containsKey(pluginId) &&
      hasLocalPlugin?.call(pluginId) != true;

  bool isGuestPluginOpen(String pluginId) =>
      isUnlocked(_guestPlugins[pluginId] ?? '');

  /// 借用插件的曲目 / 封面：歌词不入库、封面不落磁盘缓存。
  void noteGuestTrack(String pluginId, String trackUid) {
    if (isGuestPlugin(pluginId)) _guestTrackUids.add(trackUid);
  }

  void noteGuestCovers(Iterable<String> urls) => _guestCovers.addAll(urls);

  bool isGuestCover(String url) => _guestCovers.contains(url);
  bool isTransient(String hostId, String trackUid) =>
      isUnlocked(hostId) || (_transient[hostId]?.contains(trackUid) ?? false);

  bool isUnlocked(String hostId) => _browsers[hostId]?.unlocked.value == true;

  /// 上锁内容里的这一首现在放不放得了（[InterconnectMusicBrowser.canPlay]）。
  bool canPlay(String hostId, String trackUid) =>
      isUnlocked(hostId) || _browsers[hostId]?.canHold(trackUid) == true;

  /// 音乐会话此刻在放的是什么：在放某台 host 的曲目时，请它定下正在听的合集（整库没解锁时什么
  /// 也不做）；别的 host（没在放互联曲目时是全部）放掉手里的。合集里公开的曲目也算在内，夹在
  /// 中间放到它时不能把后面上锁的丢了。
  void playbackChanged({
    ({String hostId, String trackUid})? track,
    String? albumId,
    String? playlistId,
    required bool Function() playing,
  }) {
    for (final InterconnectMusicBrowser b in _browsers.values.toList()) {
      if (track != null && b.serverId == track.hostId) {
        unawaited(
          b.keepPlaying(
            track.trackUid,
            albumId: albumId,
            playlistId: playlistId,
            playing: playing,
          ),
        );
      } else {
        b.stopPlaying();
      }
    }
  }

  /// 提供音乐库的 host（能力位 `music.v >= 1`）。离线 / 关了互联 / 老版本的 host 不出现。
  Future<List<InterconnectMusicBrowser>> browsers({bool force = false}) {
    final DateTime? at = _probedAt;
    final List<InterconnectMusicBrowser>? cached = _available;
    if (!force &&
        cached != null &&
        at != null &&
        _now().difference(at) < cacheTtl) {
      return Future<List<InterconnectMusicBrowser>>.value(cached);
    }
    return _probing ??= _probe().whenComplete(() => _probing = null);
  }

  List<InterconnectMusicHostStatus> _statuses =
      const <InterconnectMusicHostStatus>[];

  /// 每台已配对设备（含离线、不提供音乐库的）的探测结果，与 [browsers] 同一次探测。
  Future<List<InterconnectMusicHostStatus>> statuses({
    bool force = false,
  }) async {
    await browsers(force: force);
    return _statuses;
  }

  /// 已配对设备（id → 展示名），不发网络请求；互联总开关关着为 null。
  Future<Map<String, String>?> pairedHosts() async {
    final SyncRepository repo = _repository();
    if (!await repo.isInterconnectEnabled()) return null;
    final HostIdentityBook<FushiClientUrl> book = await repo
        .getHostIdentityBook();
    return <String, String>{
      for (final InterconnectHostRef h in interconnectPairedHostRefs(book))
        h.key: interconnectHostLabel(book, h),
    };
  }

  /// [hostId] 现在连着的浏览器；没连上为 null。
  InterconnectMusicBrowser? connectedBrowser(String hostId) =>
      _browsers[hostId];

  /// [hostId] 的浏览器句柄，不发请求：已连上的回真浏览器，否则回一个用到时才去找这台 host 的。
  InterconnectMusicBrowser browserHandle(String hostId, String displayName) =>
      _browsers[hostId] ??
      InterconnectMusicBrowser(
        serverId: hostId,
        displayName: displayName,
        transport: _OnDemandHostTransport(this, hostId),
      );

  /// [serverId] 那台 host 的浏览器；先看缓存，没有再探一次。
  Future<InterconnectMusicBrowser?> browserFor(String serverId) async {
    return _browserOf(serverId, _available ?? const []) ??
        _browserOf(serverId, await browsers(force: true));
  }

  static InterconnectMusicBrowser? _browserOf(
    String serverId,
    List<InterconnectMusicBrowser> among,
  ) => among
      .where((InterconnectMusicBrowser b) => b.serverId == serverId)
      .firstOrNull;

  /// 起播：占位路径 → 签好票的流地址（+ CUE 起止）。host 不在 / 不再提供音乐库时抛
  /// [InterconnectMusicUnreachable]，走播放器既有的播放失败路径。
  Future<InterconnectMusicOpenedTrack> openTrackPath(String path) async {
    final ({String hostId, String trackUid})? id = parseFushiHostMusicTrackPath(
      path,
    );
    if (id == null) throw ArgumentError.value(path, 'path');
    final InterconnectMusicBrowser? b = await browserFor(id.hostId);
    if (b == null) throw const InterconnectMusicUnreachable('no_host');
    return b.openTrack(id.trackUid);
  }

  @override
  Future<Uint8List> fetchRemoteCover(String coverUrl) async {
    final ({String hostId, String trackUid})? id = parseFushiHostMusicCoverPath(
      coverUrl,
    );
    if (id == null) throw ArgumentError.value(coverUrl, 'coverUrl');
    // 封面不强制重探：离线设备的一整屏专辑每张封面都强探一次，会把 host 探测刷满（每次等到
    // 超时）。探测结果按 [cacheTtl] 复用，设备回来后由目录的探测更新它。
    final InterconnectMusicBrowser? b = _browserOf(id.hostId, await browsers());
    if (b == null) throw const InterconnectMusicUnreachable('no_host');
    return b._publicView.coverBytes(id.trackUid);
  }

  /// 封面占位里已经带着 serverId（配对身份），命名空间只需区分来源种类。
  @override
  String get coverCacheNamespace => 'fushi-host-music';

  Future<List<InterconnectMusicBrowser>> _probe() async {
    final SyncRepository repo = _repository();
    final HostIdentityBook<FushiClientUrl> book = await repo
        .getHostIdentityBook();
    final List<InterconnectHostRef> hosts = interconnectPairedHostRefs(book);
    final List<InterconnectMusicHostStatus> found = await Future.wait(
      <Future<InterconnectMusicHostStatus>>[
        for (final InterconnectHostRef h in hosts) _probeHost(repo, book, h),
      ],
    );
    final List<InterconnectMusicBrowser> available = <InterconnectMusicBrowser>[
      for (final InterconnectMusicHostStatus s in found) ?s.browser,
    ];
    // 从配对表消失的 host：释放票、关传输。探测失败（离线）的留着实例，下次在线时复用。
    final Set<String> paired = <String>{
      for (final InterconnectHostRef h in hosts) h.key,
    };
    for (final String key in _browsers.keys.toList()) {
      if (!paired.contains(key)) {
        unawaited(_browsers.remove(key)!.dispose());
      } else if (!available.contains(_browsers[key])) {
        // 一时连不上：整库重新藏起来，正在听的合集留着；host 还在但不提供了 = 撤权，全收回。
        final bool reachable = found.any(
          (InterconnectMusicHostStatus s) => s.hostId == key && s.reachable,
        );
        unawaited(
          reachable ? _browsers[key]!.relock() : _browsers[key]!._expire(),
        );
      }
    }
    _available = available;
    _statuses = found;
    _probedAt = _now();
    return available;
  }

  Future<InterconnectMusicHostStatus> _probeHost(
    SyncRepository repo,
    HostIdentityBook<FushiClientUrl> book,
    InterconnectHostRef host,
  ) async {
    final String label = interconnectHostLabel(book, host);
    InterconnectMusicHostStatus status({
      required bool reachable,
      InterconnectMusicBrowser? browser,
    }) => InterconnectMusicHostStatus(
      hostId: host.key,
      displayName: label,
      reachable: reachable,
      browser: browser,
    );
    final InterconnectMusicTransport Function(InterconnectHostRef)? factory =
        _transportFactory;
    final InterconnectMusicTransport transport = factory != null
        ? factory(host)
        : ChannelInterconnectMusicTransport(
            InterconnectHostChannel(repo: repo, host: host),
          );
    final Map<String, Object?>? music;
    final bool reachable;
    InterconnectHostBinding? binding;
    try {
      final Map<String, Object?>? caps = await transport.capabilities(
        timeout: probeTimeout,
      );
      reachable = caps != null;
      music = _musicCaps(caps);
      if (caps?['musicUnlock'] == true && factory == null) {
        binding = musicUnlockBinding(host, book);
      }
    } on Object {
      transport.close();
      return status(reachable: false);
    }
    if (music == null) {
      transport.close();
      return status(reachable: reachable);
    }
    final InterconnectMusicBrowser? existing = _browsers[host.key];
    if (existing != null) {
      if (existing._private?._channel.binding == binding) {
        transport.close();
        return status(reachable: true, browser: existing);
      }
      unawaited(existing.dispose());
    }
    final InterconnectMusicBrowser browser = _browsers[host.key] =
        InterconnectMusicBrowser(
          serverId: host.key,
          transientTracks: _transient.putIfAbsent(host.key, () => <String>{}),
          displayName: label,
          transport: transport,
          maxBitrateKbps: _maxBitrateKbps,
          canMatchVideos: music['videoMatch'] == true,
          privateTransport: binding == null
              ? null
              : _secureTransport(repo, host, binding),
        );
    return status(reachable: true, browser: browser);
  }

  /// 能力位里的音乐对象（`v >= 1` 才算提供音乐库）；不提供为 null。
  static Map<String, Object?>? _musicCaps(Map<String, Object?>? caps) {
    final Object? music = caps?[kRemoteMusicCapability];
    if (music is! Map) return null;
    final Object? v = music['v'];
    return v is int && v >= 1 ? music.cast<String, Object?>() : null;
  }

  /// 关掉全部 host 的传输（进程收尾 / 测试）。
  Future<void> dispose() async {
    final List<InterconnectMusicBrowser> all = _browsers.values.toList();
    _browsers.clear();
    _available = null;
    _statuses = const <InterconnectMusicHostStatus>[];
    await Future.wait(<Future<void>>[
      for (final InterconnectMusicBrowser b in all) b.dispose(),
    ]);
  }
}

/// 解锁前创建的封面任务始终走公开视图，解锁后创建的任务只在本代授权中有效。
final class _SessionCovers implements RemoteCoverFetcher {
  _SessionCovers(this.browser) : revision = browser._revision;
  final InterconnectMusicBrowser browser;
  final int revision;

  @override
  String get coverCacheNamespace =>
      'fushi-host-session-${identityHashCode(browser)}-$revision';

  @override
  Future<Uint8List> fetchRemoteCover(String coverUrl) async {
    final String? ref = parseFushiHostMusicCoverPath(coverUrl)?.trackUid;
    if (ref == null ||
        revision != browser._revision ||
        !browser._canReadCover(ref)) {
      throw const InterconnectMusicUnreachable('session_closed');
    }
    return browser.coverBytes(ref);
  }
}

/// 互联 host 封面占位 → 经钉扎通道取图的 provider；不是这种占位 / 没装配时回 null。
ImageProvider? fushiHostMusicCoverProvider(String? coverPath) {
  final InterconnectMusicHosts? hosts = InterconnectMusicHosts.instance;
  if (hosts == null || coverPath == null) return null;
  final String? id = parseFushiHostMusicCoverPath(coverPath)?.hostId;
  if (id == null) return null;
  final InterconnectMusicBrowser? browser = hosts._browsers[id];
  final String? ref = parseFushiHostMusicCoverPath(coverPath)?.trackUid;
  if (browser != null && ref != null && browser._canReadCover(ref)) {
    final RemoteCoverImage provider = RemoteCoverImage(
      coverPath,
      _SessionCovers(browser),
    );
    browser._covers.add(provider);
    return provider;
  }
  return RemoteCoverImage(coverPath, hosts, cacheKey: coverPath);
}

/// 歌词服务的互联 host 层：按播放占位找到 host，转给它的歌词路由。
class InterconnectMusicHostLyrics implements MusicHostLyricsLayer {
  const InterconnectMusicHostLyrics(this._hosts);

  final InterconnectMusicHosts? Function() _hosts;

  @override
  bool handles(String path) =>
      _hosts() != null && parseFushiHostMusicTrackPath(path) != null;

  Future<({InterconnectMusicBrowser browser, String trackUid})?> _target(
    String path,
  ) async {
    final InterconnectMusicHosts? hosts = _hosts();
    final ({String hostId, String trackUid})? id = parseFushiHostMusicTrackPath(
      path,
    );
    if (hosts == null || id == null) return null;
    final InterconnectMusicBrowser? b = await hosts.browserFor(id.hostId);
    return b == null ? null : (browser: b, trackUid: id.trackUid);
  }

  @override
  Future<MusicHostLyrics?> lyricsFor(String path) async {
    final ({InterconnectMusicBrowser browser, String trackUid})? t =
        await _target(path);
    return t?.browser.lyricsFor(t.trackUid);
  }

  @override
  Future<void> setLyricsOffset(
    String path, {
    required String source,
    required int offsetMs,
  }) async {
    final ({InterconnectMusicBrowser browser, String trackUid})? t =
        await _target(path);
    await t?.browser.setLyricsOffset(
      t.trackUid,
      source: source,
      offsetMs: offsetMs,
    );
  }

  @override
  Future<void> chooseLyrics(
    String path, {
    required String format,
    required List<int> raw,
    required int offsetMs,
  }) async {
    final ({InterconnectMusicBrowser browser, String trackUid})? t =
        await _target(path);
    await t?.browser.chooseLyrics(
      t.trackUid,
      format: format,
      raw: raw,
      offsetMs: offsetMs,
    );
  }
}
