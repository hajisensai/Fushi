import 'package:fushi_engine/foundation/pref_store.dart';

/// 测试用的内存偏好库：读写都落在 [values] 上（调用方持有同一个 Map，可以直接看 / 改）。
/// 被测对象按 [PrefStore] 注入，不用起 AppModel。
class MemoryPrefStore implements PrefStore {
  MemoryPrefStore([Map<String, Object?>? values])
    : values = values ?? <String, Object?>{};

  final Map<String, Object?> values;

  @override
  dynamic getPref(String key, {dynamic defaultValue}) =>
      values.containsKey(key) ? values[key] : defaultValue;

  @override
  Future<void> setPref(String key, dynamic value) async => values[key] = value;
}
