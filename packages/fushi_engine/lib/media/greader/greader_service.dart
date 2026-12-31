/// 自建 RSS 聚合服务（FreshRSS、Miniflux……）的账号：登录、订阅列表、文章列表，以及
/// 已读 / 收藏的双向同步。
///
/// ## 状态同步的规则
///
/// - 用户标的每一下先记进**待发送队列**（落偏好，重启不丢），界面立刻按它显示，再发给
///   服务器。发不出去就留在队列里，下次有机会（再标一条、刷新、打开列表、app 回前台、
///   定时同步）按顺序补发。
/// - 队列里存的是**目标值**（这篇 = 已读），不是动作；同一篇同一个状态只留最后一次。重复
///   提交没有副作用，所以「服务器收到了、应答丢了」直接再发一遍就是对的。
/// - 冲突：协议不给单个状态的修改时间，没法比先后。规则是**还没送达的本机改动赢**，送达
///   之后**服务器赢**——每次联网都先发队列再拉状态，拉回来的整份当真。所以离线期间在别的
///   阅读器上改了同一篇，恢复后以本机这次为准；别的篇各归各的。
/// - 服务器明确拒收（4xx）的留在队列里、不挡后面的，也不当成已生效。
/// - 队列跟着账号（地址 + 用户名）：退出即清空；登录着一个账号时不能直接换另一个
///   （[GReaderFailure.otherAccount]）。
///
/// 联网的操作排成一队依次跑，所以「拉回来的状态」一定不早于「已确认送达」的改动。
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/media/greader/greader_api.dart';
import 'package:fushi_engine/media/greader/greader_models.dart';
import 'package:fushi_engine/utils/net/app_http.dart'
    show createAppHttpIoClient;

export 'package:fushi_engine/media/greader/greader_api.dart'
    show GReaderException, GReaderFailure;
export 'package:fushi_engine/media/greader/greader_models.dart'
    show GReaderEntry, GReaderFlag, GReaderStream, GReaderSubscription;

/// 登录信息（含密码与会话令牌）。登记为设备本地凭据：不进备份 / 同步 / Profile。
const String kGReaderAccountPref = 'web_browser_feeds_account';

/// 离线时能看到的订阅与最近文章（只有标题、链接与状态）。
const String kGReaderCachePref = 'web_browser_feeds_cache';

/// 待发送队列。
const String kGReaderPendingPref = 'web_browser_feeds_pending';

/// 偏好里最多留几篇（新的优先，不分订阅）：偏好整份读写，不当文章库用。
const int kGReaderCachedEntries = 300;

/// 一次取几篇的标题；`edit-tag` 一次也最多这么多篇。
const int kGReaderPageSize = 50;

/// 「未读」「收藏」打开时一次取全 id，最多几页（每页 [GReaderApi.idsPageSize] 条）。
const int _maxEagerPages = 10;

/// 当前登录的账号（不含密码）。
typedef GReaderAccountInfo = ({Uri server, String username});

/// 一个打开着的文章列表：已显示的 [ids] 与怎么接着取。
class GReaderListing {
  GReaderListing._(this.stream);

  /// 哪个流（订阅 id 或 [GReaderStream] 里的固定流）。
  final String stream;
  final List<String> _ids = <String>[];
  final Set<String> _seen = <String>{};
  final Queue<String> _waiting = Queue<String>();
  String? _continuation;
  GReaderFailure? _failure;

  /// 要显示的条目 id（按顺序；内容用 [GReaderService.entry] 取）。
  List<String> get ids => UnmodifiableListView<String>(_ids);

  bool get hasMore => _waiting.isNotEmpty || _continuation != null;

  /// 最近一次取失败的原因。非 null 且是刚打开时，[ids] 是本机留着的旧文章。
  GReaderFailure? get failure => _failure;
}

/// 队列里的一条。按对象身份区分：发送途中同一篇又被标了一次，就是另一个对象，
/// 前一个送达时不能把后一个清掉。
final class _Edit {
  const _Edit(this.value);
  final bool value;
}

typedef _EditKey = (String id, GReaderFlag flag);

typedef _Account = ({
  Uri server,
  String username,
  String password,
  String auth,
});

class GReaderService {
  GReaderService({required PrefStore prefs, http.Client? client})
    : _prefs = prefs,
      _ownClient = client {
    _load();
  }

  final PrefStore _prefs;
  http.Client? _ownClient;
  final StreamController<void> _changes = StreamController<void>.broadcast();

  /// 用到才建：没登录的用户不该为它付一个客户端。
  http.Client get _client => _ownClient ??= createAppHttpIoClient(
    connectionTimeout: const Duration(seconds: 10),
  );

  _Account? _account;
  GReaderApi? _api;
  List<GReaderSubscription> _subscriptions = const <GReaderSubscription>[];
  Map<String, int> _unread = <String, int>{};

  /// 服务器那边的状态（不含待发送的改动）。
  final Map<String, GReaderEntry> _entries = <String, GReaderEntry>{};
  final Map<_EditKey, _Edit> _pending = <_EditKey, _Edit>{};
  GReaderFailure? _problem;
  Future<void> _tail = Future<void>.value();

  /// 排着队、还没开始的一次补发。它开始时发的是当时的整条队列，所以在那之前的改动都
  /// 搭这一趟——离线时连标十篇不会排出十次各自等超时的请求。
  Future<void>? _queuedSubmit;

  /// 任何可见状态变了（账号、订阅、未读数、条目状态、队列长度、[problem]）。
  Stream<void> get changes => _changes.stream;

  GReaderAccountInfo? get account => switch (_account) {
    null => null,
    final _Account a => (server: a.server, username: a.username),
  };

  List<GReaderSubscription> get subscriptions =>
      UnmodifiableListView<GReaderSubscription>(_subscriptions);

  /// 还没送达服务器的改动数。
  int get pendingCount => _pending.length;

  /// 最近一次联网的结果；null = 正常。
  GReaderFailure? get problem => _problem;

  /// 条目的当前状态：待发送的改动盖在服务器状态之上。
  GReaderEntry? entry(String id) {
    GReaderEntry? result = _entries[id];
    if (result == null) return null;
    for (final GReaderFlag flag in GReaderFlag.values) {
      final _Edit? edit = _pending[(id, flag)];
      if (edit != null) result = result!.withFlag(flag, edit.value);
    }
    return result;
  }

  /// [stream]（订阅 id 或 [GReaderStream.all]）的未读数，已计入待发送的改动；服务器不
  /// 提供时为 null。
  int? unreadCount(String stream) {
    int? count = _unread[stream];
    if (count == null) return null;
    for (final MapEntry<_EditKey, _Edit> e in _pending.entries) {
      final (String id, GReaderFlag flag) = e.key;
      final GReaderEntry? known = _entries[id];
      if (flag == GReaderFlag.read &&
          known != null &&
          (stream == GReaderStream.all || known.streamId == stream)) {
        count = count! + _unreadDelta(known.read, e.value.value);
      }
    }
    return count! < 0 ? 0 : count;
  }

  /// 登录。成功后这台设备记住账号；同一账号重新登录（改了密码）保留待发送的改动。
  Future<void> signIn({
    required String server,
    required String username,
    required String password,
  }) => _serial(tracksProblem: false, () async {
    final ({Uri base, String auth}) session = await greaderSignIn(
      client: _client,
      bases: greaderBaseCandidates(server),
      username: username,
      password: password,
    );
    final _Account next = (
      server: session.base,
      username: username,
      password: password,
      auth: session.auth,
    );
    final _Account? current = _account;
    if (current != null && _keyOf(current) != _keyOf(next)) {
      throw const GReaderException(GReaderFailure.otherAccount);
    }
    await _saveAccount(next);
  });

  /// 退出：清掉本机的登录信息、缓存与还没发出去的改动。服务器上的不动。
  Future<void> signOut() => _serial(() async {
    _account = null;
    _api = null;
    _subscriptions = const <GReaderSubscription>[];
    _unread = <String, int>{};
    _entries.clear();
    _pending.clear();
    _problem = null;
    await _prefs.setPref(kGReaderAccountPref, '');
    await _prefs.setPref(kGReaderPendingPref, '');
    await _prefs.setPref(kGReaderCachePref, '');
  });

  /// 先发队列，再取订阅列表与未读数。
  Future<void> refresh() => _serial(() async {
    await _submit();
    final List<GReaderSubscription> subscriptions = await _authorized(
      (GReaderApi api) => api.subscriptions(),
    );
    final Map<String, int>? unread = await _authorized(
      (GReaderApi api) => api.unreadCounts(),
    );
    _subscriptions = subscriptions;
    _unread = unread ?? <String, int>{};
    await _saveCache();
  });

  /// 打开一个文章列表（先发队列）。联网失败不抛：给出本机留着的那部分，原因在
  /// [GReaderListing.failure]。
  Future<GReaderListing> open(String stream) async {
    final GReaderListing listing = GReaderListing._(stream);
    try {
      await _serial(() async {
        await _submit();
        await _fetchIds(listing);
        await _fetchEntries(listing);
      });
    } on GReaderException catch (e) {
      return GReaderListing._(stream)
        .._failure = e.failure
        .._ids.addAll(_cachedIds(stream));
    }
    return listing;
  }

  /// 往下取一页，接在 [GReaderListing.ids] 后面。失败同 [open]，可以再调一次重试。
  Future<void> more(GReaderListing listing) async {
    if (!listing.hasMore) return;
    try {
      await _serial(() async {
        if (listing._waiting.isEmpty) await _fetchIds(listing);
        await _fetchEntries(listing);
      });
      listing._failure = null;
    } on GReaderException catch (e) {
      listing._failure = e.failure;
    }
  }

  /// 标已读 / 未读、收藏 / 取消收藏。返回时已经落盘；随后自动发给服务器，发送结果看
  /// [problem] 与 [pendingCount]（要等结果就接着 `await` [submitPending]）。
  Future<void> mark(
    Iterable<String> ids, {
    required GReaderFlag flag,
    required bool value,
  }) async {
    if (_account == null) {
      throw const GReaderException(GReaderFailure.signInRejected);
    }
    bool changed = false;
    for (final String id in ids) {
      if (entry(id)?.flag(flag) == value) continue;
      _pending[(id, flag)] = _Edit(value);
      changed = true;
    }
    if (!changed) return;
    _notify();
    await _savePending();
    unawaited(submitPending());
  }

  /// 补发队列。没有账号、队列为空时什么也不做；失败留在队列里，不抛。
  ///
  /// 登录已被拒绝时不再自动拿同一个密码去试（会触发服务器的封禁），等用户刷新或重新登录。
  Future<void> submitPending() {
    if (_pending.isEmpty || _problem == GReaderFailure.signInRejected) {
      return Future<void>.value();
    }
    return _queuedSubmit ??= _submitQueued();
  }

  Future<void> _submitQueued() async {
    try {
      await _serial(() async {
        _queuedSubmit = null;
        // 排队期间前一件事发现登录被拒。
        if (_problem == GReaderFailure.signInRejected) {
          throw const GReaderException(GReaderFailure.signInRejected);
        }
        await _submit();
      });
    } on GReaderException {
      // 原因已经记进 [problem]。
    }
  }

  void dispose() {
    _ownClient?.close();
    unawaited(_changes.close());
  }

  // ── 联网 ─────────────────────────────────────────────────────────────

  /// 排队跑一件联网的事，结果记进 [problem]。[tracksProblem] 为 false 时失败不记：登录
  /// 对话框里输错密码说明不了已登录的账号有问题。
  Future<T> _serial<T>(Future<T> Function() job, {bool tracksProblem = true}) {
    final Future<void> previous = _tail;
    final Completer<void> done = Completer<void>();
    _tail = done.future;
    return () async {
      await previous;
      try {
        final T result = await job();
        _problem = null;
        return result;
      } on GReaderException catch (e) {
        if (tracksProblem) _problem = e.failure;
        rethrow;
      } finally {
        done.complete();
        _notify();
      }
    }();
  }

  /// 用当前会话调一次；令牌失效就用保存的密码换新令牌，再调一次。
  Future<T> _authorized<T>(Future<T> Function(GReaderApi api) call) async {
    final _Account? account = _account;
    if (account == null) {
      throw const GReaderException(GReaderFailure.signInRejected);
    }
    try {
      return await call(_api ??= _apiFor(account));
    } on GReaderUnauthorized {
      final ({Uri base, String auth}) session = await greaderSignIn(
        client: _client,
        bases: <Uri>[account.server],
        username: account.username,
        password: account.password,
      );
      await _saveAccount((
        server: account.server,
        username: account.username,
        password: account.password,
        auth: session.auth,
      ));
      try {
        return await call(_api!);
      } on GReaderUnauthorized {
        throw const GReaderException(GReaderFailure.signInRejected, 401);
      }
    }
  }

  GReaderApi _apiFor(_Account a) =>
      GReaderApi(client: _client, base: a.server, auth: a.auth);

  /// 发完队列。拒收的一批不挡后面的批，最后再报；连不上 / 登录失效立即停。
  Future<void> _submit() async {
    if (_account == null || _pending.isEmpty) return;
    GReaderException? refused;
    final Map<(GReaderFlag, bool), List<MapEntry<_EditKey, _Edit>>> groups =
        <(GReaderFlag, bool), List<MapEntry<_EditKey, _Edit>>>{};
    for (final MapEntry<_EditKey, _Edit> e in _pending.entries) {
      groups
          .putIfAbsent((e.key.$2, e.value.value), () => [])
          .add(MapEntry<_EditKey, _Edit>(e.key, e.value));
    }
    for (final MapEntry<(GReaderFlag, bool), List<MapEntry<_EditKey, _Edit>>>
        group
        in groups.entries) {
      final (GReaderFlag flag, bool value) = group.key;
      for (int i = 0; i < group.value.length; i += kGReaderPageSize) {
        final List<MapEntry<_EditKey, _Edit>> batch = group.value
            .skip(i)
            .take(kGReaderPageSize)
            .toList();
        try {
          await _authorized(
            (GReaderApi api) => api.setFlag(
              <String>[
                for (final MapEntry<_EditKey, _Edit> e in batch) e.key.$1,
              ],
              flag,
              value: value,
            ),
          );
        } on GReaderException catch (e) {
          if (e.failure != GReaderFailure.refused) rethrow;
          refused = e;
          continue;
        }
        await _delivered(batch);
      }
    }
    if (refused != null) throw refused;
  }

  /// [batch] 已被服务器接受：并进服务器状态，从队列里拿掉（途中又改过的留着）。先写
  /// 缓存再写队列，中间断掉只会多发一遍。
  Future<void> _delivered(List<MapEntry<_EditKey, _Edit>> batch) async {
    for (final MapEntry<_EditKey, _Edit> e in batch) {
      final (String id, GReaderFlag flag) = e.key;
      final bool value = e.value.value;
      final GReaderEntry? known = _entries[id];
      if (known != null) {
        if (flag == GReaderFlag.read) {
          final int delta = _unreadDelta(known.read, value);
          for (final String stream in <String>[
            GReaderStream.all,
            known.streamId,
          ]) {
            final int? count = _unread[stream];
            if (count != null) _unread[stream] = count + delta;
          }
        }
        _entries[id] = known.withFlag(flag, value);
      }
      if (identical(_pending[e.key], e.value)) _pending.remove(e.key);
    }
    await _saveCache();
    await _savePending();
  }

  /// 取下一批 id。「未读」「收藏」一次取全：标过的文章会离开这两个流，Miniflux 的
  /// continuation 是偏移量，边标边翻会漏掉同样多篇。订阅自己的流不随标记变，翻到再取。
  Future<void> _fetchIds(GReaderListing listing) async {
    final bool eager =
        listing.stream == GReaderStream.unread ||
        listing.stream == GReaderStream.starred;
    int pages = 0;
    do {
      final String? from = listing._continuation;
      final ({List<String> ids, String? continuation}) page = await _authorized(
        (GReaderApi api) => api.itemIds(listing.stream, continuation: from),
      );
      final List<String> fresh = page.ids.where(listing._seen.add).toList();
      listing._waiting.addAll(fresh);
      // 没有新的，或给回同一个续传标记：再要也是这一页。
      listing._continuation = fresh.isEmpty || page.continuation == from
          ? null
          : page.continuation;
      pages++;
    } while (listing._continuation != null &&
        (eager ? pages < _maxEagerPages : listing._waiting.isEmpty));
  }

  Future<void> _fetchEntries(GReaderListing listing) async {
    final List<String> ids = listing._waiting.take(kGReaderPageSize).toList();
    if (ids.isEmpty) return;
    final List<GReaderEntry> entries = await _authorized(
      (GReaderApi api) => api.entries(ids),
    );
    for (final GReaderEntry e in entries) {
      _entries[e.id] = e;
      listing._ids.add(e.id);
    }
    for (int i = 0; i < ids.length; i++) {
      listing._waiting.removeFirst();
    }
    await _saveCache();
  }

  Iterable<String> _cachedIds(String stream) =>
      (_entries.keys
              .map((String id) => entry(id)!)
              .where(
                (GReaderEntry e) => switch (stream) {
                  GReaderStream.unread => !e.read,
                  GReaderStream.starred => e.starred,
                  GReaderStream.all => true,
                  _ => e.streamId == stream,
                },
              )
              .toList()
            ..sort(_newestFirst))
          .map((GReaderEntry e) => e.id);

  // ── 落盘 ─────────────────────────────────────────────────────────────

  void _load() {
    if (_decodeJson(_prefs.getPref(kGReaderAccountPref)) case {
      'server': final String server,
      'username': final String username,
      'password': final String password,
      'auth': final String auth,
    }) {
      final Uri? uri = Uri.tryParse(server);
      if (uri == null) return;
      _account = (
        server: uri,
        username: username,
        password: password,
        auth: auth,
      );
    } else {
      return;
    }
    final String key = _keyOf(_account!);
    if (_decodeJson(_prefs.getPref(kGReaderCachePref)) case {
      'account': final String owner,
      'subscriptions': final List<Object?> subscriptions,
      'unread': final Map<String, Object?> unread,
      'entries': final List<Object?> entries,
    } when owner == key) {
      _subscriptions = subscriptions
          .map(GReaderSubscription.fromJson)
          .nonNulls
          .toList();
      _unread = <String, int>{
        for (final MapEntry<String, Object?> e in unread.entries)
          if (e.value case final int count) e.key: count,
      };
      for (final GReaderEntry e
          in entries.map(GReaderEntry.fromJson).nonNulls) {
        _entries[e.id] = e;
      }
    }
    if (_decodeJson(_prefs.getPref(kGReaderPendingPref)) case {
      'account': final String owner,
      'edits': final List<Object?> edits,
    } when owner == key) {
      for (final Object? row in edits) {
        if (row case {
          'id': final String id,
          'flag': final String name,
          'value': final bool value,
        }) {
          final GReaderFlag? flag = GReaderFlag.values.asNameMap()[name];
          if (flag != null) _pending[(id, flag)] = _Edit(value);
        }
      }
    }
  }

  static Object? _decodeJson(Object? raw) {
    if (raw is! String || raw.isEmpty) return null;
    try {
      return jsonDecode(raw);
    } on FormatException {
      return null;
    }
  }

  Future<void> _saveAccount(_Account next) async {
    _account = next;
    _api = _apiFor(next);
    await _prefs.setPref(
      kGReaderAccountPref,
      jsonEncode(<String, String>{
        'server': next.server.toString(),
        'username': next.username,
        'password': next.password,
        'auth': next.auth,
      }),
    );
  }

  Future<void> _saveCache() {
    final List<GReaderEntry> newest = _entries.values.toList()
      ..sort(_newestFirst);
    return _prefs.setPref(
      kGReaderCachePref,
      jsonEncode(<String, Object?>{
        'account': _keyOf(_account!),
        'subscriptions': _subscriptions,
        'unread': _unread,
        'entries': newest.take(kGReaderCachedEntries).toList(),
      }),
    );
  }

  Future<void> _savePending() => _prefs.setPref(
    kGReaderPendingPref,
    jsonEncode(<String, Object?>{
      'account': _keyOf(_account!),
      'edits': <Object?>[
        for (final MapEntry<_EditKey, _Edit> e in _pending.entries)
          <String, Object?>{
            'id': e.key.$1,
            'flag': e.key.$2.name,
            'value': e.value.value,
          },
      ],
    }),
  );

  void _notify() {
    if (!_changes.isClosed) _changes.add(null);
  }
}

String _keyOf(_Account a) => '${a.server}\n${a.username}';

int _newestFirst(GReaderEntry a, GReaderEntry b) => b.published != a.published
    ? b.published.compareTo(a.published)
    : b.id.compareTo(a.id);

/// 已读从 [from] 变成 [to]，未读数变多少。
int _unreadDelta(bool from, bool to) => from == to ? 0 : (to ? -1 : 1);
