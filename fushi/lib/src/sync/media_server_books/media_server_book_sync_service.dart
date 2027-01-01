/// 什么时候跑书类进度同步（[MediaServerBookProgressSync]）：
///
/// - 本机位置变了（阅读器翻页、有声书存档、别的同步落地）：攒 [kMediaServerBookPushDelay] 推一次；
/// - 打开一本书：读存档 / 续播点之前先拉这一本，最多等 [kMediaServerBookOpenTimeout]
///   （[ReaderProgressStore.refreshBeforeOpening]、[refreshBeforePlayback]）；来晚的结果照样
///   落地，阅读器按外部落地的规则跟过去，播放器跳过去；
/// - 一本书刚记下归属：当场单本对一次（[refreshClaimed]）；
/// - 启动、回到前台、登录 / 修改服务器：全部对一遍；
/// - 上一轮有没推上去的：按 [_kRetryDelays] 逐次拉长再试，补传断网期间读到的位置。登录失效的
///   账号不在其列：停到重新登录。
///
/// 两种停下来、用户不做点什么就不会恢复的情况（登录失效、条目在服务器上找不到了）各提示
/// 一次（[MediaServerBookSyncNotice]）。
library;

import 'dart:async';

import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/sync/jellyfin_video_client.dart'
    show JellyfinApi, JellyfinServerConfig;
import 'package:fushi/src/sync/media_server_books/jellyfin_account_apis.dart';
import 'package:fushi/src/sync/media_server_books/jellyfin_book_gateway.dart';
import 'package:fushi/src/sync/media_server_books/media_server_book_link.dart';
import 'package:fushi/src/sync/media_server_books/media_server_book_progress_sync.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 本机位置变动后攒多久推一次：播放中每几秒就存一次档，不逐次发请求。
const Duration kMediaServerBookPushDelay = Duration(seconds: 15);

/// 开书 / 起播前最多等服务器多久；超过就从本机位置开始，来晚的结果再跟过去。
const Duration kMediaServerBookOpenTimeout = Duration(seconds: 3);

/// 回前台对账的最短间隔。
const Duration _kResumeInterval = Duration(minutes: 1);

const List<Duration> _kRetryDelays = <Duration>[
  Duration(minutes: 1),
  Duration(minutes: 2),
  Duration(minutes: 5),
  Duration(minutes: 15),
];

/// 要让用户知道的同步状况。
sealed class MediaServerBookSyncNotice {
  const MediaServerBookSyncNotice();
}

/// [serverName] 那台服务器不认登录凭据了。
final class MediaServerBookSignInExpired extends MediaServerBookSyncNotice {
  const MediaServerBookSignInExpired(this.serverName);

  final String serverName;
}

/// [titles] 这些书在服务器上找不到了，进度不再同步。
final class MediaServerBooksGone extends MediaServerBookSyncNotice {
  const MediaServerBooksGone(this.titles);

  final List<String> titles;
}

/// 提示的文字。
String mediaServerBookSyncNoticeText(MediaServerBookSyncNotice notice) =>
    switch (notice) {
      MediaServerBookSignInExpired(:final String serverName) =>
        t.jellyfin_book_sync_sign_in_expired(server: serverName),
      MediaServerBooksGone(titles: <String>[final String title]) =>
        t.jellyfin_book_sync_gone_one(title: title),
      MediaServerBooksGone(:final List<String> titles) =>
        t.jellyfin_book_sync_gone_many(n: titles.length, title: titles.first),
    };

class MediaServerBookSyncService {
  MediaServerBookSyncService({
    required FushiDatabase db,
    required PrefsCore prefs,
    required JellyfinAccountApis jellyfin,
    required bool Function(String progressKey) isPlaying,
    required Future<bool> Function(String progressKey, int positionMs)
    seekPlaying,
    required void Function(MediaServerBookSyncNotice notice) onNotice,
    MediaServerBookGateway? Function(MediaServerBookLink link)? gatewayFor,
  }) : _db = db,
       _onNotice = onNotice,
       _prefs = prefs,
       _jellyfin = jellyfin {
    _sync = MediaServerBookProgressSync(
      db: db,
      gatewayFor: gatewayFor ?? _gatewayFor,
      isPlaying: isPlaying,
      seekPlaying: seekPlaying,
      onError: (Object error, StackTrace stack) =>
          ErrorLogService.instance.log('MediaServerBookSync', error, stack),
    );
  }

  final FushiDatabase _db;
  final PrefsCore _prefs;
  final void Function(MediaServerBookSyncNotice notice) _onNotice;
  final JellyfinAccountApis _jellyfin;
  late final MediaServerBookProgressSync _sync;

  /// 账号 → 建在当前接口实例上的网关（它记着这台服务器认哪条写路径）。
  final Map<String, JellyfinBookGateway> _gateways =
      <String, JellyfinBookGateway>{};

  StreamSubscription<void>? _tables;
  AppLifecycleListener? _lifecycle;
  Timer? _push;
  Timer? _retry;
  int _failures = 0;
  DateTime? _sweptAt;
  bool _closed = false;

  /// 在飞的对账；关库前要等它们收尾（请求随接口关闭立刻失败）。
  final Set<Future<void>> _running = <Future<void>>{};

  void start() {
    _tables = _db.mediaServerBookProgressChanges().listen(
      (_) => _schedulePush(),
    );
    ReaderProgressStore(_db).refreshBeforeOpening = _refreshBeforeOpening;
    _lifecycle = AppLifecycleListener(onResume: _onResume);
    _prefs.addKeyListener(SyncRepository.mediaServersPrefKey, _onServers);
    unawaited(sweep());
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _prefs.removeKeyListener(SyncRepository.mediaServersPrefKey, _onServers);
    unawaited(_tables?.cancel());
    ReaderProgressStore(_db).refreshBeforeOpening = null;
    _lifecycle?.dispose();
    _push?.cancel();
    _retry?.cancel();
    // 接口一关，在飞的请求立刻失败。
    _jellyfin.close();
    await Future.wait(_running.toList());
  }

  /// 全部归属对一遍。
  Future<void> sweep() {
    _sweptAt = DateTime.now();
    return _run(null);
  }

  Future<void> _refreshBeforeOpening(String bookUid) =>
      _waitFor(MediaServerBookLink.keyOf(MediaServerLinkHost.book, bookUid));

  /// 有声书起播前把服务器上更新的位置取回来；没有归属、断网、太慢都直接放行。
  Future<void> refreshBeforePlayback(String srtBookUid) async {
    if (_closed) return;
    await _sync.noteOpening(srtBookUid);
    await _waitFor(
      MediaServerBookLink.keyOf(MediaServerLinkHost.audiobook, srtBookUid),
    );
  }

  /// 单本对一次，最多等 [kMediaServerBookOpenTimeout]；来晚的结果照样落地。
  Future<void> _waitFor(String linkKey) => _run(<String>{
    linkKey,
  }).timeout(kMediaServerBookOpenTimeout, onTimeout: () {});

  /// 刚记下归属的书当场对一次。不看本机有没有动过：没读过的书本机没有位置，等用户打开它
  /// 才对，本机的戳就已经是新的了。没连上由重试的整轮对账接手。
  void refreshClaimed(MediaServerBookLink link) =>
      unawaited(_run(<String>{link.key}));

  void _onResume() {
    final DateTime? last = _sweptAt;
    if (last != null && DateTime.now().difference(last) < _kResumeInterval) {
      return;
    }
    unawaited(sweep());
  }

  /// 偏好监听在写入的调用栈里触发，不当场去读写。
  void _onServers() => scheduleMicrotask(() => unawaited(sweep()));

  void _schedulePush() {
    if (_closed || _push != null) return;
    _push = Timer(kMediaServerBookPushDelay, () {
      _push = null;
      unawaited(_track(_pushDirty()));
    });
  }

  Future<void> _pushDirty() async {
    if (_closed) return;
    final Set<String> dirty = await _sync.dirtyKeys();
    if (dirty.isNotEmpty) await _reconcile(dirty);
  }

  Future<void> _run(Set<String>? onlyKeys) => _track(_reconcile(onlyKeys));

  Future<void> _track(Future<void> run) {
    _running.add(run);
    return run.whenComplete(() => _running.remove(run));
  }

  Future<void> _reconcile(Set<String>? onlyKeys) async {
    if (_closed) return;
    final MediaServerBookSyncReport report = await _sync.reconcile(
      onlyKeys: onlyKeys,
    );
    if (_closed) return;
    for (final String accountId in report.signInRejected) {
      final JellyfinServerConfig? server = _jellyfin.configOf(accountId);
      _onNotice(
        MediaServerBookSignInExpired(
          server?.serverName ?? server?.serverUrl ?? 'Jellyfin',
        ),
      );
    }
    if (report.goneTitles.isNotEmpty) {
      _onNotice(MediaServerBooksGone(report.goneTitles));
    }
    if (!report.pending) {
      // 只有整轮都没剩下的才算恢复；单本顺利不代表别的账号也通了。
      if (onlyKeys == null) _failures = 0;
      return;
    }
    if (_retry?.isActive ?? false) return;
    _retry = Timer(
      _kRetryDelays[_failures.clamp(0, _kRetryDelays.length - 1)],
      () => unawaited(sweep()),
    );
    _failures++;
  }

  MediaServerBookGateway? _gatewayFor(MediaServerBookLink link) {
    if (_closed) return null;
    if (link.provider != MediaServerBookLink.providerJellyfin) return null;
    final JellyfinApi? api = _jellyfin.apiOf(link.accountId);
    if (api == null) return null;
    final JellyfinBookGateway? held = _gateways[link.accountId];
    if (held != null && identical(held.api, api)) return held;
    return _gateways[link.accountId] = JellyfinBookGateway(link.accountId, api);
  }
}
