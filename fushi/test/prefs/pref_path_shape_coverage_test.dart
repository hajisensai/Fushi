import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/prefs/fushi_pref_registry.dart';
import 'package:fushi_engine/media/media_pref_keys.dart';
import 'package:fushi_core/fushi_core.dart';

/// 第 3 批 D2：路径类偏好的值形态登记在 `PrefKey.pathShape` 上（设计 §3.1「清单」），v183
/// `d2/preferences` / `d2/profile_settings` 与偏好读写边界只按它换算。
///
/// 路径类偏好键的全集（原数据根迁移登记表里 documentsRooted / supportRooted 的偏好，
/// 那份登记随 D2-app 删除时冻结到这里）：每个都必须在登记表里带形态——漏一个，它的存量值
/// 在 v183 不会被改写、运行期也不换算，根换位置后照样悬空；登记表里多出来的带形态键要先
/// 在这里登记（新增路径类偏好是有意的决定，不是顺手）。
final Set<String> _kPathPrefKeys = <String>{
  for (final String name in <String>[
    'font_catalog',
    'custom_fonts',
    'app_ui_fonts',
    'dict_fonts',
    'video_sub_fonts',
    'game_lookup_fonts',
    'floating_lyric_fonts',
    'srs_card_fonts',
  ])
    dbSourcePrefKey(kReaderSourcePersistedKey, name),
  'local_audio_dbs',
  'audio_source_configs',
  'local_audio_db_path',
  'galgame_library',
  'video_remote_subtitle',
  'video_remote_subtitle_files',
  'download_save_root',
  'download_save_root_history',
};

void main() {
  test('路径类偏好全部在 PrefKey 上带 pathShape', () {
    final List<String> missing = <String>[
      for (final String key in _kPathPrefKeys)
        if (kFushiPrefRegistry.keyNamed(key)?.pathShape == null) key,
    ];
    expect(missing, isEmpty);
  });

  test('带 pathShape 的键都在路径类偏好全集里（不多登记）', () {
    final List<String> extra = <String>[
      for (final PrefKey<Object?> key in kFushiPrefRegistry.pathKeys)
        if (!_kPathPrefKeys.contains(key.name)) key.name,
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
