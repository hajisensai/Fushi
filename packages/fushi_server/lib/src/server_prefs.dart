/// 服务端偏好存储：直接落 `preferences` 表（与 app 的 `PreferencesRepository`
/// 同一张表、同一编码 `PrefCodec`），实现引擎的 [PrefStore]。
///
/// 不存偏好副本：它是连接上那份 [PrefsCore] 的视图（与 app 的偏好仓库是同一个类的两个
/// 实例，各进程各一份，跨进程一致性靠 `prefs_version`）。
library;

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/pref_store.dart';

class ServerPrefs implements PrefStore {
  ServerPrefs._(this._db) : _core = _db.prefsCore;

  /// 唯一的构造口：装载偏好并登记本进程的镜像之后才交出实例。没装载就读会抛
  /// （[PrefsCore]），所以不留「先 new、记得再装载」的两步——拿得到实例就读得了。
  /// 同一条连接上开几次都是同一份缓存的视图。
  static Future<ServerPrefs> open(FushiDatabase db) async {
    final ServerPrefs prefs = ServerPrefs._(db);
    await prefs._warmUp();
    return prefs;
  }

  final FushiDatabase _db;
  final PrefsCore _core;

  /// 本连接的偏好缓存（按键订阅、[PrefMirror] 登记在它上面）。
  PrefsCore get core => _core;

  Future<void> _warmUp() async {
    await _core.load();
    if (!_core.mirrorNames.contains(_statDayBoundaryMirror)) {
      // 统计日界：dateKey 派生的唯一输入是进程级静态。登记成镜像，装载、写入、别的进程
      // 改过之后都自动跟上，不靠某一条命令记得先推一次。
      _core.registerMirror(
        PrefMirror(
          name: _statDayBoundaryMirror,
          keys: const <String>{kStatDayResetHourPrefKey},
          causes: PrefsSnapshotCause.all,
          apply: (_) {
            final Object? raw = _core.getUntyped(kStatDayResetHourPrefKey);
            FushiDatabase.statDayResetHour = raw is int ? raw : 0;
          },
        ),
      );
    }
  }

  static const String _statDayBoundaryMirror = 'stats.dayBoundary';

  @override
  dynamic getPref(String key, {dynamic defaultValue}) =>
      _core.getUntyped(key) ?? defaultValue;

  @override
  Future<void> setPref(String key, dynamic value) =>
      _core.setRaw(key, PrefCodec.encode(value));

  /// 读原始字符串（不经 PrefCodec；给 token / id 这类裸字符串键）。
  @rawPrefAccess
  Future<String?> getRaw(String key) => _db.getPref(key);

  Future<void> setRaw(String key, String value) => _db.setPref(key, value);
}
