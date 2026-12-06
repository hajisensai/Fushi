import 'package:drift/native.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:flutter_test/flutter_test.dart' show addTearDown;

/// 一份**没写过任何偏好**的只读偏好视图：断言「默认值」时读它的 getter，测的是读取路径
/// 真正给出的默认，不按源码文本匹配某种调用写法（读法从 `getPref(...) as T` 改成
/// `prefOf<T>(key, 默认值)` 时，钉写法的断言全成了假红 / 假绿，PR #4738 复审）。
PreferencesRepository emptyPrefsView() {
  final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  return PreferencesRepository.readOnlySnapshot(db, const <String, String>{});
}
