// 已删除的外观偏好（2026-12-22 所有者拍板：库页布局 / 色块摆放 / 侧栏样式 / 平滑圆角 /
// 底栏样式 / 页面标题三项都是规范定值）。存量库、备份、Profile 里仍带着这些行：旧值
// 不许影响外观、不许让载入 / 导入出错；键名冻结，登记与各通道策略和删除前一致。
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/prefs/app_pref_keys.dart'
    show kRetiredPageTitlePrefKeys;
import 'package:fushi/src/prefs/fushi_pref_registry.dart';
import 'package:fushi/src/profile/combo/fushi_settings_tree.dart';
import 'package:fushi/src/profile/profile_keys.dart';
import 'package:fushi/src/profile/profile_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/profile/combo/settings_tree.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/fake_anki_repository.dart';

/// 老用户库里可能存着的值（每项都取与定值不同的一档，外加认不出的值）。
final Map<String, String> _legacyRows = <String, String>{
  'shell_content_layout': PrefCodec.encode('collage'),
  'shell_content_layout_install_default': PrefCodec.encode('fresh'),
  'shell_block_arrangement': PrefCodec.encode('scattered'),
  'shell_rail_style': PrefCodec.encode('standard'),
  'shell_smooth_corners': PrefCodec.encode(false),
  'nav_bar_style': PrefCodec.encode('dial'),
  'page_title_font_scale': PrefCodec.encode(0.6),
  'page_title_weight': PrefCodec.encode('regular'),
  'page_title_color': PrefCodec.encode('accent'),
};

/// 跟着 Profile 走的那些（库页布局出厂判定描述本安装，设备本地）。
final Set<String> _profileKeys = _legacyRows.keys
    .where((String k) => k != 'shell_content_layout_install_default')
    .toSet();

/// 主题里由外壳样式决定过的部分：圆角族与标题字阶、扩展集合。
List<Object?> _look(ThemeData theme) => <Object?>[
  theme.cardTheme.shape,
  theme.dialogTheme.shape,
  theme.bottomSheetTheme.shape,
  theme.colorScheme,
  theme.textTheme,
  theme.extensions.keys.toSet(),
];

void main() {
  late FushiDatabase db;

  setUp(() => db = FushiDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<ThemeNotifier> load(FushiDatabase database) async {
    final ThemeNotifier notifier = ThemeNotifier(
      database,
      () => const TextTheme(),
    );
    addTearDown(notifier.dispose);
    await notifier.refreshFromDb();
    return notifier;
  }

  test('存着旧值的库：外观与没存过的库一样，圆角是连续曲率，旧行原样留着', () async {
    final FushiDatabase clean = FushiDatabase.forTesting(
      NativeDatabase.memory(),
    );
    addTearDown(clean.close);
    final Map<String, String> base = <String, String>{
      'design_system': PrefCodec.encode('material'),
      'brightness_mode': PrefCodec.encode('light'),
    };
    await clean.setPrefs(base);
    await db.setPrefs(<String, String>{...base, ..._legacyRows});

    final ThemeNotifier fresh = await load(clean);
    final ThemeNotifier legacy = await load(db);

    expect(_look(legacy.theme), _look(fresh.theme));
    expect(_look(legacy.darkTheme), _look(fresh.darkTheme));
    expect(legacy.theme.cardTheme.shape, isA<RoundedSuperellipseBorder>());

    final Map<String, String> stored = await db.getAllPrefs();
    for (final MapEntry<String, String> row in _legacyRows.entries) {
      expect(stored[row.key], row.value, reason: row.key);
    }
  });

  test('键名仍登记在案，随 Profile / 备份 / 同步的策略与删除前一致', () {
    for (final String key in _legacyRows.keys) {
      expect(isKnownPreferenceKey(key), isTrue, reason: key);
      final bool local = !_profileKeys.contains(key);
      expect(
        kFushiPrefRegistry.has(key, PrefTrait.outsideProfile),
        local,
        reason: key,
      );
      expect(
        kFushiPrefRegistry.has(key, PrefTrait.deviceLocal),
        local,
        reason: key,
      );
      expect(
        kFushiPrefRegistry.has(key, PrefTrait.unsyncable),
        local,
        reason: key,
      );
      expect(
        kFushiPrefRegistry.has(key, PrefTrait.notBackedUp),
        local,
        reason: key,
      );
    }
    // 页面标题三项从来不是作品级主题键；外壳样式四项是。
    for (final String key in kRetiredPageTitlePrefKeys) {
      expect(ThemeNotifier.isProfileThemePrefKey(key), isFalse, reason: key);
      expect(
        fushiSettingsTree.leafOf(SettingKey(ProfileKeys.categoryPref, key)),
        fushiSettingsTree.leafOf(
          const SettingKey(ProfileKeys.categoryPref, 'app_theme_key'),
        ),
        reason: '$key 的存量行留在主题叶子，不漂到「其他设置」',
      );
    }
    for (final String key in _legacyRows.keys.where(
      (String k) => k.startsWith('shell_') && _profileKeys.contains(k),
    )) {
      expect(ThemeNotifier.isProfileThemePrefKey(key), isTrue, reason: key);
    }
  });

  test('导入并切到带旧值的 Profile：照常成功，旧行往返，外观不变', () async {
    final ProfileRepository repo = ProfileRepository(db, FakeAnkiRepository());
    await repo.ensureDefaultProfile();
    final int home = await repo.getActiveProfileId();

    final int source = await repo.createProfile('Legacy');
    await repo.setActiveProfileId(source);
    await db.setPrefs(<String, String>{
      'design_system': PrefCodec.encode('material'),
      ..._legacyRows,
    });
    final String json = await repo.exportProfileToJson(source);
    await repo.setActiveProfileId(home);
    await repo.deleteProfile(source);
    for (final String key in _legacyRows.keys) {
      await db.deletePref(key);
    }

    final ThemeNotifier notifier = await load(db);
    final List<Object?> before = _look(notifier.theme);

    final int imported = await repo.importProfileFromJson(json);
    await repo.applyProfile(imported);
    await notifier.refreshFromDb();

    final Map<String, String> stored = await db.getAllPrefs();
    for (final String key in _profileKeys) {
      expect(stored[key], _legacyRows[key], reason: key);
    }
    expect(stored['shell_content_layout_install_default'], isNull);
    expect(_look(notifier.theme), before);
  });
}
