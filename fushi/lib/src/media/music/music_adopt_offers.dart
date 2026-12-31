/// 视频来源里发现的音乐（BD 附带的 CD / OST / 特典 CD）收进音乐库之前先问一次
/// （拍板台 GOQq6K6NOE）：用户选的处理方式与还没答的询问。
///
/// 询问只活在内存里：每次扫描都会把「还没登记、也没被回绝」的目录重新规划出来，没答的
/// 下次扫描自然再问，不需要落库。「不加入」落在既有的「不再登记」清单
/// （`music_auto_source_dismissals`）。
///
/// 按数据库分账（[MusicAdoptOffers.of]）：询问里的来源 id 只在它那个库里有意义。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:fushi_core/fushi_core.dart'
    show FushiDatabase, musicTrackPathKey;

import 'package:fushi/src/prefs/app_pref_keys.dart'
    show kMusicAdoptDiscoveredPref;

/// 后台发现音乐的系统通知点击回传的载荷。
const String kMusicAdoptNotificationPayload = 'fushi-music-adopt';

/// 视频来源里发现音乐时怎么办（偏好 [kMusicAdoptDiscoveredPref]）。
enum MusicAdoptMode {
  /// 先问（默认）。
  ask('ask'),

  /// 直接加入音乐库。
  always('always'),

  /// 不加入，也不问。
  never('never');

  const MusicAdoptMode(this.wire);

  final String wire;

  static MusicAdoptMode fromWire(String? wire) => values.firstWhere(
    (MusicAdoptMode m) => m.wire == wire,
    orElse: () => ask,
  );

  /// 交接层没有偏好仓库（扫描 / 下载管线只拿到库），直接读库。
  static Future<MusicAdoptMode> read(FushiDatabase db) async {
    final String? raw = await db.getPref(kMusicAdoptDiscoveredPref.name);
    return raw == null ? ask : fromWire(kMusicAdoptDiscoveredPref.decode(raw));
  }
}

/// 一处等用户决定的音乐目录。
@immutable
class MusicAdoptOffer {
  const MusicAdoptOffer({
    required this.ownerSourceId,
    required this.ownerLabel,
    required this.rootPath,
    required this.recursive,
    required this.trackCount,
    this.remote = false,
    this.oneShot = false,
  });

  /// 发现它的视频来源。[oneShot] 时那一行已经随一次性导入删掉。
  final int ownerSourceId;
  final String ownerLabel;

  /// 音乐目录（来源根的写法；网络来源是传输原生的根）。
  final String rootPath;
  final bool recursive;

  /// 目录里这次扫到的纯音频文件数。
  final int trackCount;

  /// 在视频来源那台服务器上，不是本机目录。
  final bool remote;

  /// 视频是「仅此一次」导入的：答应后同样一次性导入，不登记常驻来源。
  final bool oneShot;

  /// 同一处音乐的身份。一次性导入的临时来源 id 每次都不同，不计入。
  String get key => <Object>[
    if (oneShot) 'once' else ownerSourceId,
    if (remote) rootPath else musicTrackPathKey(rootPath),
  ].join('|');
}

/// 一个库里还没答的询问。
///
/// 两种问法共用这一份：用户自己点的扫描（[scanAsking]）收尾时当场合并问一次；其余
/// （定时扫描、下载入库、控制通道）只在 [background] 上报一声，由外壳发通知，不弹窗。
class MusicAdoptOffers extends ChangeNotifier {
  MusicAdoptOffers._();

  static final Expando<MusicAdoptOffers> _byDatabase =
      Expando<MusicAdoptOffers>('musicAdoptOffers');

  static MusicAdoptOffers of(FushiDatabase db) =>
      _byDatabase[db] ??= MusicAdoptOffers._();

  final Map<String, MusicAdoptOffer> _pending = <String, MusicAdoptOffer>{};

  /// 还没答的，按发现顺序。
  List<MusicAdoptOffer> get pending =>
      List<MusicAdoptOffer>.unmodifiable(_pending.values);

  bool get isEmpty => _pending.isEmpty;

  final StreamController<void> _background = StreamController<void>.broadcast();

  /// 后台发现了还没提过的音乐。
  Stream<void> get background => _background.stream;

  int _asking = 0;
  bool _foundWhileAsking = false;

  /// 一次交接的结果：[ownerSourceId] 名下现在等答复的是 [offers]。[complete] = 这次看到了
  /// 来源的全貌，名下不在 [offers] 里的旧询问已经不成立；否则只增不减。
  void report(
    int ownerSourceId,
    List<MusicAdoptOffer> offers, {
    required bool complete,
  }) {
    final Set<String> keys = <String>{
      for (final MusicAdoptOffer o in offers) o.key,
    };
    final int before = _pending.length;
    if (complete) {
      _pending.removeWhere(
        (String key, MusicAdoptOffer o) =>
            !o.oneShot &&
            o.ownerSourceId == ownerSourceId &&
            !keys.contains(key),
      );
    }
    bool changed = _pending.length != before;
    bool found = false;
    for (final MusicAdoptOffer o in offers) {
      found = found || !_pending.containsKey(o.key);
      _pending[o.key] = o;
      changed = true;
    }
    if (changed) notifyListeners();
    if (offers.isEmpty) return;
    if (_asking > 0) {
      // 用户自己点的扫描：早先没答的也算，收尾时一起再问一次。
      _foundWhileAsking = true;
    } else if (found) {
      _background.add(null);
    }
  }

  /// 答过了（加入 / 不加入 / 已经由别的路径登记）。
  void settle(Iterable<MusicAdoptOffer> offers) {
    bool changed = false;
    for (final MusicAdoptOffer o in offers) {
      changed = _pending.remove(o.key) != null || changed;
    }
    if (changed) notifyListeners();
  }

  /// 跑用户自己点的扫描 [scan]；期间发现的音乐攒到最外层收尾时交给 [ask] 合并问一次。
  /// [ask] 返回 false = 问不了（页面已经走了），改走后台那条路提醒。
  Future<T> scanAsking<T>(
    Future<T> Function() scan, {
    required bool Function() ask,
  }) async {
    _asking++;
    try {
      return await scan();
    } finally {
      _asking--;
      if (_asking == 0 && _foundWhileAsking) {
        _foundWhileAsking = false;
        if (_pending.isNotEmpty && !ask()) _background.add(null);
      }
    }
  }
}
