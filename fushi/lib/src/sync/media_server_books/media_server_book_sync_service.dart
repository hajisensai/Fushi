/// 什么时候跑书类进度同步（[MediaServerBookProgressSync]）：
///
/// - 本机位置变了（阅读器翻页、有声书存档、别的同步落地）：攒 [kMediaServerBookPushDelay] 推一次；
/// - 打开一本书：只拉这一本，落进来后阅读器按外部落地的规则跟过去；有声书在读取续播点
///   之前等它（[refreshBeforePlayback]）；
/// - 启动、回到前台、登录 / 修改服务器：全部对一遍；
/// - 上一轮有没推上去的：按 [_kRetryDelays] 逐次拉长再试，补传断网期间读到的位置。
library;

import 'dart:async';

import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/src/sync/jellyfin_video_client.dart' show JellyfinApi;
import 'package:fushi/src/sync/media_server_books/jellyfin_account_apis.dart';
import 'package:fushi/src/sync/media_server_books/jellyfin_book_gateway.dart';
import 'package:fushi/src/sync/media_server_books/media_server_book_link.dart';
import 'package:fushi/src/sync/media_server_books/media_server_book_progress_sync.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 本机位置变动后攒多久推一次：播放中每几秒就存一次档，不逐次发请求。
const Duration kMediaServerBookPushDelay = Duration(seconds: 15);

/// 有声书起播前最多等服务器多久；超过就从本机位置开始（结果照样落库，下次生效）。
const Duration kMediaServerBookOpenTimeout = Duration(seconds: 3);

/// 回前台对账的最短间隔。
const Duration _kResumeInterval = Duration(minutes: 1);

const List<Duration> _kRetryDelays = <Duration>[
  Duration(minutes: 1),
  Duration(minutes: 2),
  Duration(minutes: 5),
  Duration(minutes: 15),
];

class MediaServerBookSyncService {
  MediaServerBookSyncService({
    required FushiDatabase db,
    required PrefsCore prefs,
    required JellyfinAccountApis jellyfin,
    required bool Function(String progressKey) isPlaying,
    MediaServerBookGateway? Function(MediaServerBookLink link)? gatewayFor,
  }) : _db = db,
       _prefs = prefs,
       _jellyfin = jellyfin {
    _sync = MediaServerBookProgressSync(
      db: db,
      gatewayFor: gatewayFor ?? _gatewayFor,
      isPlaying: isPlaying,
      onError: (Object error, StackTrace stack) =>
          ErrorLogService.instance.log('MediaServerBookSync', error, stack),
    );
  }

  final FushiDatabase _db;
  final PrefsCore _prefs;
  final JellyfinAccountApis _jellyfin;
  late final MediaServerBookProgressSync _sync;

  /// 账号 → 建在当前接口实例上的网关（它记着这台服务器认哪条写路径）。
  final Map<String, JellyfinBookGateway> _gateways =
      <String, JellyfinBookGateway>{};

  StreamSubscription<void>? _tables;
  StreamSubscription<String>? _opened;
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
    _opened = ReaderProgressStore(_db).sessionsOpened.listen(
      (String bookUid) => unawaited(
        _run(<String>{'${MediaServerLinkHost.book.dbValue}:$bookUid'}),
      ),
    );
    _lifecycle = AppLifecycleListener(onResume: _onResume);
    _prefs.addKeyListener(SyncRepository.mediaServersPrefKey, _onServers);
    unawaited(sweep());
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _prefs.removeKeyListener(SyncRepository.mediaServersPrefKey, _onServers);
    unawaited(_tables?.cancel());
    unawaited(_opened?.cancel());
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

  /// 有声书起播前把服务器上更新的位置取回来；没有归属、断网、太慢都直接放行。
  Future<void> refreshBeforePlayback(String srtBookUid) => _run(<String>{
    '${MediaServerLinkHost.audiobook.dbValue}:$srtBookUid',
  }).timeout(kMediaServerBookOpenTimeout, onTimeout: () {});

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
      unawaited(_pushDirty());
    });
  }

  Future<void> _pushDirty() async {
    if (_closed) return;
    final Set<String> dirty = await _sync.dirtyKeys();
    if (dirty.isNotEmpty) await _run(dirty);
  }

  Future<void> _run(Set<String>? onlyKeys) {
    final Future<void> run = _reconcile(onlyKeys);
    _running.add(run);
    return run.whenComplete(() => _running.remove(run));
  }

  Future<void> _reconcile(Set<String>? onlyKeys) async {
    if (_closed) return;
    final MediaServerBookSyncReport report = await _sync.reconcile(
      onlyKeys: onlyKeys,
    );
    if (_closed) return;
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
