/// 服务端偏好存储：直接落 `preferences` 表（与 app 的 `PreferencesRepository`
/// 同一张表、同一编码 `PrefCodec`），实现引擎的 [PrefStore]。
///
/// 也是服务端进程里统计日界镜像 [FushiDatabase.statDayResetHour] 的唯一写入方：
/// [warmUp] 后与写 [kStatDayResetHourPrefKey] 时同步过去。app 由
/// `AppModel._applyStatDayResetHour` 做同一件事。dateKey 由 DB 层按这份镜像派生
/// （`addActivityEvent` / `insertGalgameSession` / `recordReadingSession`），所以
/// serve / import / 库扫描 / `stats show` 任何一个服务端进程只要经
/// `withServerRuntime` 开库（它紧接着 [warmUp]），写进的日键与读侧切的统计日就是
/// 同一个日界——不靠各命令自己记得镜像。
library;

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/pref_store.dart';

class ServerPrefs implements PrefStore {
  ServerPrefs(this._db);

  final FushiDatabase _db;
  final Map<String, Object?> _cache = <String, Object?>{};

  Future<void> warmUp() async {
    for (final PreferenceRow row in await _db.getAllPrefRows()) {
      _cache[row.key] = PrefCodec.decodeUntyped(row.value);
    }
    _mirrorStatDayResetHour();
  }

  @override
  dynamic getPref(String key, {dynamic defaultValue}) {
    if (!_cache.containsKey(key)) return defaultValue;
    return _cache[key] ?? defaultValue;
  }

  @override
  Future<void> setPref(String key, dynamic value) async {
    _cache[key] = value;
    await _db.setPref(key, PrefCodec.encode(value));
    if (key == kStatDayResetHourPrefKey) _mirrorStatDayResetHour();
  }

  /// 偏好 → [FushiDatabase.statDayResetHour]；缺省 / 类型不对按 0（本地午夜），
  /// 越界由 setter 夹到 0..23。
  void _mirrorStatDayResetHour() {
    final Object? raw = getPref(kStatDayResetHourPrefKey, defaultValue: 0);
    FushiDatabase.statDayResetHour = raw is int ? raw : 0;
  }

  /// 读原始字符串（不经 PrefCodec；给 token / id 这类裸字符串键）。
  Future<String?> getRaw(String key) => _db.getPref(key);

  Future<void> setRaw(String key, String value) => _db.setPref(key, value);
}
