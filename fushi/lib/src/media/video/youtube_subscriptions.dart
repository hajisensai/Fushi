import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/store_compliance.dart';
import 'package:fushi/src/prefs/app_pref_keys.dart';
import 'package:fushi_engine/media/video/youtube_subscription_feed.dart';

export 'package:fushi_engine/media/video/youtube_subscription_feed.dart'
    show YoutubeSubscriptionFeed, YoutubeSubscriptionVideo;

/// 视频库持有一个实例。订阅与最近一次拉取到的条目同键落盘，离线仍可查看。
/// 刷新只替换发起时仍存在的订阅，不回写旧观看状态或已被用户删除的频道。
class YoutubeSubscriptions extends ChangeNotifier {
  YoutubeSubscriptions(
    this._prefs, {
    Future<YoutubeSubscriptionFeed> Function(String) load =
        YoutubeSubscriptionFeed.load,
    DateTime Function() now = DateTime.now,
  }) : _load = load,
       _now = now,
       _stored = _prefs.listenable(kYoutubeSubscriptionsPref) {
    _stored.addListener(_read);
    _read();
  }

  final PreferencesRepository _prefs;
  final ValueListenable<String> _stored;
  final Future<YoutubeSubscriptionFeed> Function(String) _load;
  final DateTime Function() _now;
  static const Duration _interval = Duration(hours: 1);
  int _nextGeneration = 0;
  final Map<String, int> _generation = <String, int>{};
  Set<String> _knownUrls = <String>{};
  final Set<String> _failed = <String>{};
  Map<String, YoutubeSubscriptionFeed> _feeds =
      <String, YoutubeSubscriptionFeed>{};

  int _generationOf(String url) => _generation[url] ?? 0;
  Set<String> _watched = <String>{};
  Timer? _timer;
  Future<void>? _refresh;
  bool _closed = false;
  bool _cacheInvalid = false;
  bool get cacheInvalid => _cacheInvalid;

  /// 仅在用户显式确认后丢弃损坏的原值，不把坏数据当作首次订阅覆盖。
  Future<void> resetInvalidCache() async {
    if (_available && cacheInvalid) {
      await _prefs.set(kYoutubeSubscriptionsPref, '');
    }
  }

  DateTime? _lastRefresh;

  bool get _available =>
      !_closed && StoreRestrictedCapability.onlineVideoSource.isAvailable;

  List<YoutubeSubscriptionFeed> get feeds =>
      List<YoutubeSubscriptionFeed>.unmodifiable(_feeds.values);
  bool get refreshing => _refresh != null;
  Set<String> get failedUrls => Set<String>.unmodifiable(_failed);
  bool isWatched(String id) => _watched.contains(id);

  List<YoutubeSubscriptionVideo> videos({String? url}) {
    final Map<String, YoutubeSubscriptionVideo> merged =
        <String, YoutubeSubscriptionVideo>{};
    for (final YoutubeSubscriptionFeed feed in _feeds.values) {
      if (url != null && feed.url != url) continue;
      for (final YoutubeSubscriptionVideo video in feed.videos) {
        final YoutubeSubscriptionVideo? old = merged[video.id];
        if (old == null || old.published.isBefore(video.published)) {
          merged[video.id] = video;
        }
      }
    }
    return merged.values.toList()
      ..sort((YoutubeSubscriptionVideo a, YoutubeSubscriptionVideo b) {
        final int date = b.published.compareTo(a.published);
        return date == 0 ? a.id.compareTo(b.id) : date;
      });
  }

  void _read() {
    if (!_available) return;
    final Map<String, YoutubeSubscriptionFeed> next =
        <String, YoutubeSubscriptionFeed>{};
    try {
      final String raw = _stored.value;
      if (raw.isEmpty) {
        _watched = <String>{};
        _lastRefresh = null;
      } else {
        final Map<String, dynamic> data =
            jsonDecode(raw) as Map<String, dynamic>;
        for (final Object? item in data['feeds'] as List<Object?>) {
          final YoutubeSubscriptionFeed feed = YoutubeSubscriptionFeed.fromJson(
            item as Map<String, Object?>,
          );
          next[feed.url] = feed;
        }
        _watched = (data['watched'] as List<Object?>).cast<String>().toSet();
        _lastRefresh = DateTime.tryParse(data['refreshed'] as String? ?? '');
      }
      _cacheInvalid = false;
    } on Object catch (error) {
      if (error is! FormatException &&
          error is! TypeError &&
          error is! ArgumentError) {
        rethrow;
      }
      _cacheInvalid = true;
      next.clear();
      _watched = <String>{};
      _lastRefresh = null;
    }
    final Set<String> nextUrls = next.keys.toSet();
    for (final String removed in _knownUrls) {
      if (!nextUrls.contains(removed)) {
        _generation[removed] = ++_nextGeneration;
      }
    }
    for (final String added in nextUrls) {
      if (!_knownUrls.contains(added)) {
        _generation[added] = ++_nextGeneration;
      }
    }
    _knownUrls = nextUrls;
    _feeds = next;
    _failed.retainAll(next.keys);
    if (next.isEmpty) {
      _timer?.cancel();
      _timer = null;
    } else if (_timer == null && !refreshing) {
      final Duration age = _lastRefresh == null
          ? _interval
          : _now().difference(_lastRefresh!);
      // 缓存只决定距离下一轮刷新还剩多久。Timer 将负延时按零处理，
      // 已过期立即调度；系统时钟回拨时也立即刷新，避免等到未来。
      _schedule(age.isNegative ? Duration.zero : _interval - age);
    }
    notifyListeners();
  }

  void _schedule(Duration delay) {
    _timer?.cancel();
    _timer = Timer(delay, () => unawaited(_backgroundRefresh()));
  }

  Future<void> _backgroundRefresh() async {
    try {
      await refresh();
    } on Object catch (error, stack) {
      // 网络错误已按订阅隔离；持久化失败要通知用户，后台计时器没有 await 的 UI 调用者。
      if (_available) {
        _failed.addAll(_feeds.keys);
        notifyListeners();
      }
      debugPrint(
        'YouTube subscription refresh failed: ${error.runtimeType}\n$stack',
      );
    }
  }

  // PrefsCore 在同步前缀写入并通知此键，真正落盘由它串行化，写失败时还会回滚。
  Future<void> _save(
    Map<String, YoutubeSubscriptionFeed> next,
    Set<String> watched,
    DateTime? refreshed,
  ) {
    final Set<String> retained = <String>{
      for (final YoutubeSubscriptionFeed feed in next.values)
        for (final YoutubeSubscriptionVideo video in feed.videos)
          if (watched.contains(video.id)) video.id,
    };
    return _prefs.set(
      kYoutubeSubscriptionsPref,
      jsonEncode(<String, Object?>{
        'feeds': next.values
            .map((YoutubeSubscriptionFeed feed) => feed.toJson())
            .toList(),
        'watched': retained.toList(),
        'refreshed': refreshed?.toUtc().toIso8601String(),
      }),
    );
  }

  Future<YoutubeSubscriptionFeed> subscribe(String input) async {
    if (!_available || cacheInvalid) {
      throw StateError('Subscriptions unavailable');
    }
    // 输入可能是 @handle，下载后才能确定频道。用按 URL 单调递增、永不清除的代数
    // 比较（BUG-6263）：避免两次并发添加都看到「尚未订阅（0）」，第一次落盘并被
    // 用户退订后，第二次迟到响应因 ABA 误判仍属同一代而将已退订频道复活。
    final Map<String, int> started = Map<String, int>.of(_generation);
    final YoutubeSubscriptionFeed feed = await _load(input.trim());
    if (!_available || cacheInvalid) {
      throw StateError('Subscription owner unavailable');
    }
    if ((started[feed.url] ?? 0) != _generationOf(feed.url)) {
      throw StateError('Subscription changed during lookup');
    }
    _generation[feed.url] = ++_nextGeneration;
    _failed.remove(feed.url);
    await _save(
      <String, YoutubeSubscriptionFeed>{..._feeds, feed.url: feed},
      _watched,
      _feeds.isEmpty ? _now() : _lastRefresh,
    );
    return feed;
  }

  Future<void> unsubscribe(String url) async {
    if (!_available || !_feeds.containsKey(url)) return;
    await _save(
      Map<String, YoutubeSubscriptionFeed>.of(_feeds)..remove(url),
      _watched,
      _lastRefresh,
    );
  }

  Future<void> markWatched(String id) => setWatched(id, true);

  Future<void> setWatched(String id, bool watched) async {
    if (!_available || cacheInvalid || _watched.contains(id) == watched) return;
    final Set<String> next = Set<String>.of(_watched);
    if (watched) {
      next.add(id);
    } else {
      next.remove(id);
    }
    await _save(_feeds, next, _lastRefresh);
  }

  Future<void> refresh() {
    if (!_available || _feeds.isEmpty) return Future<void>.value();
    if (_refresh case final Future<void> active) return active;
    _timer?.cancel();
    _timer = null;
    final Future<void> pending = _fetch().whenComplete(() {
      _refresh = null;
      if (!_available) return;
      if (_feeds.isNotEmpty) _schedule(_interval);
      notifyListeners();
    });
    _refresh = pending;
    notifyListeners();
    return pending;
  }

  Future<void> _fetch() async {
    final Map<String, int> snapshot = <String, int>{
      for (final String url in _feeds.keys) url: _generationOf(url),
    };
    final Map<String, YoutubeSubscriptionFeed> updates =
        <String, YoutubeSubscriptionFeed>{};
    final Set<String> failed = <String>{};
    for (final String url in snapshot.keys) {
      if (!_available) return;
      if (_generationOf(url) != snapshot[url]) continue;
      try {
        final YoutubeSubscriptionFeed feed = await _load(url);
        if (feed.url != url) {
          throw const FormatException('Unexpected YouTube feed');
        }
        updates[url] = feed;
      } on Exception {
        failed.add(url);
      }
    }
    if (!_available || _feeds.isEmpty) return;
    final Map<String, YoutubeSubscriptionFeed> next =
        Map<String, YoutubeSubscriptionFeed>.of(_feeds);
    for (final String url in snapshot.keys) {
      if (_generationOf(url) != snapshot[url]) continue;
      if (failed.contains(url)) {
        _failed.add(url);
      } else if (updates[url] case final YoutubeSubscriptionFeed feed) {
        _failed.remove(url);
        next[url] = feed;
      }
    }
    await _save(next, _watched, _now());
  }

  @override
  void dispose() {
    _closed = true;
    _timer?.cancel();
    _stored.removeListener(_read);
    super.dispose();
  }
}
