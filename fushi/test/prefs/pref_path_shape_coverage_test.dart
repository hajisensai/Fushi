import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/prefs/fushi_pref_registry.dart';
import 'package:fushi/src/storage/path_rebase_coverage.dart';
import 'package:fushi_core/fushi_core.dart';

/// 第 3 批 D2：路径类偏好的值形态登记在 `PrefKey.pathShape` 上（设计 §3.1「清单」），v183
/// `d2/preferences` / `d2/profile_settings` 与偏好读写边界只按它换算。
///
/// 旧的数据根改写清单（`path_rebase_coverage.dart`，随 D2-app 删除）里每个要改写的偏好
/// （documentsRooted / supportRooted）都必须在登记表里带形态：漏一个，它的存量值在 v183
/// 不会被改写、运行期也不换算，iOS 换容器 UUID 后照样悬空。
void main() {
  test('旧清单里要改写的偏好全部在 PrefKey 上带 pathShape', () {
    final List<String> missing = <String>[
      for (final PathRebasePref pref in kPathRebasePrefs)
        if (pref.mustRebase &&
            kFushiPrefRegistry.keyNamed(pref.key)?.pathShape == null)
          pref.key,
    ];
    expect(missing, isEmpty);
  });

  test('带 pathShape 的键都是旧清单里要改写的偏好（不多登记）', () {
    final Set<String> mustRebase = <String>{
      for (final PathRebasePref pref in kPathRebasePrefs)
        if (pref.mustRebase) pref.key,
    };
    final List<String> extra = <String>[
      for (final PrefKey<Object?> key in kFushiPrefRegistry.pathKeys)
        if (!mustRebase.contains(key.name)) key.name,
    ];
    expect(extra, isEmpty);
  });

  test('下载根两键按根定义换算（不能相对 downloads 根自己表达）', () {
    for (final String key in <String>[
      'download_save_root',
      'download_save_root_history',
    ]) {
      expect(
        kFushiPrefRegistry.keyNamed(key)?.pathShape,
        isA<RootDefinitionShape>(),
        reason: key,
      );
    }
  });
}
