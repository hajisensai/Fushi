/// 书类作品（有声书会话）在 app 窗口外的隐私口径：系统媒体卡、桌面小组件、实时活动都从
/// `AudiobookSession.hiddenFromSurfaces` / `surfaceCover` 取，那两个判定由本类给。
///
/// 与 `MusicSession.hiddenFromSurfaces` / `surfaceCover` 同一口径：
/// - 上锁的作品不露在窗口外，**即使本次会话已解锁**——窗口外是别人看得到的地方；
/// - 「模糊 NSFW 封面」开着时 NSFW 作品不给封面（系统控件上没法打模糊）；
/// - 快照还没读完时按要藏处理（fail-closed），读完立刻通知一次。
///
/// 上锁标记、NSFW 标记、模糊开关任一变化都会 [notifyListeners]，窗口外的界面据此重取——
/// 没有活动会话时也一样（桌面小组件此时仍显示最近播放与「继续」列表）。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:fushi/src/media/nsfw/media_nsfw_cover.dart'
    show watchMediaNsfwSnapshot;
import 'package:fushi/src/media/privacy/media_visibility.dart'
    show MediaLockSession, watchMediaLockSnapshot;
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/privacy/media_lock.dart';
import 'package:fushi_engine/privacy/media_nsfw.dart';

class MediaSurfacePrivacy extends ChangeNotifier {
  MediaSurfacePrivacy({
    required FushiDatabase? Function() database,
    required ValueListenable<bool> blurNsfwCovers,
    Stream<MediaLockSnapshot> Function(FushiDatabase db) watchLocks =
        watchMediaLockSnapshot,
    Stream<MediaNsfwSnapshot> Function(FushiDatabase db) watchNsfw =
        watchMediaNsfwSnapshot,
  }) : _database = database,
       _blurNsfwCovers = blurNsfwCovers,
       _watchLocks = watchLocks,
       _watchNsfw = watchNsfw {
    // 「继续」列表按本次会话是否解锁过滤（[MediaVisibility.load]），重新上锁也要重取。
    MediaLockSession.instance.unlocked.addListener(notifyListeners);
  }

  final FushiDatabase? Function() _database;
  final ValueListenable<bool> _blurNsfwCovers;
  final Stream<MediaLockSnapshot> Function(FushiDatabase db) _watchLocks;
  final Stream<MediaNsfwSnapshot> Function(FushiDatabase db) _watchNsfw;

  /// 正在订阅的那一代连接（换库后重新订阅）。
  FushiDatabase? _watched;
  bool _watchingBlur = false;
  StreamSubscription<MediaLockSnapshot>? _locksSub;
  StreamSubscription<MediaNsfwSnapshot>? _nsfwSub;
  MediaLockSnapshot? _locks;
  MediaNsfwSnapshot? _nsfw;

  /// 库开着就开始监听（幂等）。库与偏好都在本对象建好之后才装载，所以由用到判定的一方调，
  /// 构造时一样都不读。
  void ensureWatching() {
    final FushiDatabase? db = _database();
    if (db == null || identical(db, _watched)) return;
    _cancel();
    if (!_watchingBlur) {
      _watchingBlur = true;
      _blurNsfwCovers.addListener(notifyListeners);
    }
    _watched = db;
    _locksSub = _watchLocks(db).listen(
      (MediaLockSnapshot next) {
        _locks = next;
        notifyListeners();
      },
      onError: (Object e, StackTrace st) {
        _locks = null;
        ErrorLogService.instance.log('MediaSurfacePrivacy.locks', e, st);
        notifyListeners();
      },
    );
    _nsfwSub = _watchNsfw(db).listen(
      (MediaNsfwSnapshot next) {
        _nsfw = next;
        notifyListeners();
      },
      onError: (Object e, StackTrace st) {
        _nsfw = null;
        ErrorLogService.instance.log('MediaSurfacePrivacy.nsfw', e, st);
        notifyListeners();
      },
    );
  }

  /// 身份键 [keys]（书的 bookKey、字幕书的 uid，任一命中就算）指的作品不该露在窗口外。
  bool hides(Iterable<String> keys) {
    ensureWatching();
    final MediaLockSnapshot? locks = _locks;
    return locks == null || keys.any(locks.isSourceKeyLocked);
  }

  /// [keys] 指的作品的封面不该给窗口外的界面。
  bool hidesCover(Iterable<String> keys) {
    if (!_blurNsfwCovers.value) return false;
    ensureWatching();
    final MediaNsfwSnapshot? nsfw = _nsfw;
    return nsfw == null ||
        keys.any((String k) => nsfw.isBookNsfw(k) || nsfw.isSrtBookNsfw(k));
  }

  void _cancel() {
    unawaited(_locksSub?.cancel());
    unawaited(_nsfwSub?.cancel());
    _locksSub = null;
    _nsfwSub = null;
    _locks = null;
    _nsfw = null;
    _watched = null;
  }

  @override
  void dispose() {
    if (_watchingBlur) _blurNsfwCovers.removeListener(notifyListeners);
    MediaLockSession.instance.unlocked.removeListener(notifyListeners);
    _cancel();
    super.dispose();
  }
}
