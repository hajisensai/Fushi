import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/profile/profile_document.dart';
import 'package:test/test.dart';

/// 入站 Profile 设置项的唯一准入判据（[isAcceptedProfileSettingEntry]）：退役键族
/// （`kV183RetiredPrefKeyFamilies`）的 pref 行一律丢弃——旧版导出的 Profile JSON 仍带着
/// 它们，落进 `profile_settings` 后切 Profile 会撞上库写入口的退役拦截。族由各项 PR 追加，
/// 追加后下面按族遍历的用例自动覆盖它。
void main() {
  ProfileSettingEntry pref(String key) => ProfileSettingEntry(
    category: kProfileSettingCategoryPref,
    key: key,
    value: 's:x',
  );

  test('普通 pref 与非 pref 分类照收', () {
    expect(isAcceptedProfileSettingEntry(pref('zz_ordinary_setting')), isTrue);
    expect(
      isAcceptedProfileSettingEntry(
        ProfileSettingEntry(
          category: 'anki',
          key: kObsoleteGalgameUpscalingModePrefKey,
          value: 'x',
        ),
      ),
      isTrue,
    );
  });

  test('旧全局超分键的 pref 行丢弃', () {
    expect(
      isAcceptedProfileSettingEntry(pref(kObsoleteGalgameUpscalingModePrefKey)),
      isFalse,
    );
  });

  for (final PrefKeyFamily<Object?> family in kV183RetiredPrefKeyFamilies) {
    test('退役键族 ${family.staticName} 的 pref 行丢弃', () {
      final String key =
          '${family.prefix}probe${family.marker}probe${family.suffix}';
      expect(isAcceptedProfileSettingEntry(pref(key)), isFalse);
      expect(
        profileSettingCompanions(<ProfileSettingEntry>[pref(key)], 1),
        isEmpty,
      );
    });
  }
}
