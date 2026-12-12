// 「取决于这台设备有什么」的偏好（拍板台 pr5045b）：一类登记、按类守卫。
//
// 1. 登记清单里的每个键：不随 Profile、不跨设备同步、不进备份（导入保留本机值），但 ctl 照常
//    能读（不打码），且不再留在只登记了名字的 `kKnownPreferenceKeys`。
// 2. 按名字找同类：登记表与名字清单里所有名字带引擎 / 硬件 / 并行度 / 能力探测切词的键，都
//    必须是同样的设备本地出口，或在下面的豁免表里写明为什么不是——新加一个
//    `xxx_engine` / `xxx_hardware_yyy` 不登记成设备本地就在这里红。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/preference_keys.dart';
import 'package:fushi/src/prefs/device_capability_pref_keys.dart';
import 'package:fushi/src/prefs/fushi_pref_registry.dart';
import 'package:fushi/src/profile/profile_keys.dart';
import 'package:fushi/src/sync/pref_redaction_policy.dart';
import 'package:fushi/src/sync/settings_sync.dart';
import 'package:fushi_core/fushi_core.dart';

/// 名字里出现即视为「取决于本机能力」的切词（按 `[^a-z0-9]+` 切词逐词比较）。
const Set<String> _capabilityTokens = <String>{
  'engine',
  'engines',
  'hardware',
  'acceleration',
  'hwdec',
  'gpu',
  'hdr',
  'parallel',
  'concurrency',
  'threads',
  'capability',
  'memory',
  'backend',
};

/// 名字形似、但不是本机能力的键，逐条写明理由。
const Map<String, String> _exempt = <String, String>{
  'web_browser_search_engine': '用哪个搜索网站是口味，各设备都能用',
  'web_browser_custom_search_engines': '用户自建的搜索网站清单，各设备都能用',
  'sync_interconnect_backend_migrated': '一次性迁移标记（设备通道形状已管，不同步不随 Profile）',
};

bool _isDeviceLocalOutlet(String key) =>
    kFushiPrefRegistry.has(key, PrefTrait.outsideProfile) &&
    kFushiPrefRegistry.has(key, PrefTrait.unsyncable) &&
    kFushiPrefRegistry.has(key, PrefTrait.notBackedUp);

bool _looksLikeCapability(String key) {
  final List<String> parts = key.toLowerCase().split(RegExp(r'[^a-z0-9]+'));
  if (parts.any(_capabilityTokens.contains)) return true;
  for (int i = 0; i + 1 < parts.length; i++) {
    if (parts[i] == 'local' && parts[i + 1] == 'model') return true;
  }
  return false;
}

void main() {
  final List<String> registered = <String>[
    for (final PrefKeyDef def in kDeviceCapabilityPrefKeyDefs)
      (def as PrefKey<Object?>).name,
  ];

  test('登记清单覆盖拍板项点名的键', () {
    expect(
      registered,
      containsAll(<String>[
        'manga_ocr_engine_preference',
        'screen_ocr.engine',
        'manga_ocr_local_model',
        'manga_ocr_parallel_tasks',
        'player_hardware_acceleration',
        'video_hdr_output',
        'low_memory_mode',
      ]),
    );
  });

  test('每个键：设备本地出口（不随 Profile / 不同步 / 不进备份），ctl 不打码', () {
    for (final String key in registered) {
      expect(_isDeviceLocalOutlet(key), isTrue, reason: key);
      expect(ProfileKeys.isExcludedPref(key), isTrue, reason: key);
      expect(PortableSettingsPolicy.isPortable(key), isFalse, reason: key);
      expect(
        PrefRedactionPolicy.isDeviceLocalOrCredential(key),
        isFalse,
        reason: '$key 不是机密，ctl / AI 助手要能读',
      );
      expect(kKnownPreferenceKeys, isNot(contains(key)), reason: key);
    }
  });

  test('按类：名字带本机能力切词的键都是设备本地出口（或写明豁免）', () {
    final Set<String> all = <String>{
      for (final PrefKey<Object?> k in kFushiPrefRegistry.keys) k.name,
      ...kKnownPreferenceKeys,
    };
    final List<String> candidates = <String>[
      for (final String key in all)
        if (_looksLikeCapability(key)) key,
    ]..sort();
    expect(
      candidates,
      containsAll(<String>[
        'manga_ocr_engine_preference',
        'player_hardware_acceleration',
        'low_memory_mode',
      ]),
      reason: '扫描面塌了守卫就是假绿',
    );
    for (final String key in _exempt.keys) {
      expect(candidates, contains(key), reason: '豁免表里的 $key 已不存在，删掉这条');
    }
    final List<String> leaks = <String>[
      for (final String key in candidates)
        if (!_exempt.containsKey(key) && !_isDeviceLocalOutlet(key)) key,
    ];
    expect(
      leaks,
      isEmpty,
      reason:
          '这些键的值取决于本机的引擎 / 硬件，却会随 Profile / 设置同步 / 备份带到别的设备：'
          '登记进 device_capability_pref_keys.dart（或所属域的设备本地登记），'
          '确实不是本机能力就在 _exempt 里写明理由',
    );
  });
}
