import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/preference_keys.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/prefs/app_pref_keys.dart';
import 'package:fushi/src/prefs/fushi_pref_registry.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/sync_channel_scope.dart';

/// 架构重构 F5 第一步在 app 登记表上的落点：写偏好抬不抬跨进程水位 `prefs_version` 按
/// 键类别（`PrefKeyRegistry.signalsOtherProcesses`）。别的进程（`:popup`、悬浮词典、
/// 第二块屏面板）只靠这个水位决定要不要整表重载偏好缓存，所以：
/// * 它们从**自己的缓存**读的状态键必须声明成跨进程状态（漏了 = 弹窗拿着过期值）；
/// * 高频写的状态键必须声明成状态（漏了 = 每写一次别的进程整表重读，F5 想消掉的代价）。
void main() {
  bool signals(String key) => kFushiPrefRegistry.signalsOtherProcesses(key);

  test('弹窗进程从缓存镜像的作品会话：写入抬水位', () {
    expect(signals(kWorkProfileSessionPrefKey), isTrue);
  });

  test('播放进度 / 带戳状态：写入不抬水位', () {
    for (final String key in <String>[
      'audiobook_pos_book',
      'audiobook_pos_at_book',
      'video_remote_position_host/item',
      'video_remote_position_at_host/item',
      'video_duration_ms_host/item',
      'tts_resume_book',
    ]) {
      expect(signals(key), isFalse, reason: key);
    }
  });

  test('每轮同步都写的按通道游标 / 目录缓存：写入不抬水位', () {
    for (final SyncChannelScope scope in SyncChannelScope.all) {
      for (final String base in <String>[
        'sync_last_sync_ms',
        'sync_root_folder_id',
        'sync_folder_cache',
        'sync_content_sniff_cache',
        'sync_collections_baseline_ms',
      ]) {
        final String key = scope.key(base);
        expect(kFushiPrefRegistry.isDeclared(key), isTrue, reason: key);
        expect(signals(key), isFalse, reason: key);
      }
    }
  });

  test('用户设置与未登记的键：写入抬水位', () {
    expect(signals('nobody_registered_me'), isTrue);
    expect(signals(kDesktopCloseToTrayPref.name), isTrue);
  });

  test('版本键自己登记为状态（写库入口另外排除它，不在自己的值上再抬）', () {
    expect(signals(PreferencesRepository.prefsVersionKey), isFalse);
  });
}
