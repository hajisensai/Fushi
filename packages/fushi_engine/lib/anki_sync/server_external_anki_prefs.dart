/// 服务端「另一台 Anki」（`fushi_server` 的 `ServerExternalAnki`）的偏好键。app 与服务端的
/// 登记表都引用这里的声明。
library;

import 'package:fushi_core/fushi_core.dart';

/// 开没开。
const String kServerExternalAnkiEnabledPref = 'server_external_anki_enabled';

/// 那台 Anki 的全部设置（`AnkiSettings` 的 JSON），里面有 AnkiConnect 密钥。
const String kServerExternalAnkiSettingsPref = 'server_external_anki_settings';

/// 指的是这台服务端够得着的一台 Anki，设置里还有密钥：两项都不随 Profile、不同步、不出境，
/// 控制通道读值打码。
const List<PrefKeyDef> serverExternalAnkiPrefDefs = <PrefKeyDef>[
  PrefKey<bool>(
    kServerExternalAnkiEnabledPref,
    defaultValue: false,
    policy: PrefPolicy.local,
    kind: PrefKind.setting,
  ),
  PrefKey<String>(
    kServerExternalAnkiSettingsPref,
    defaultValue: '',
    policy: PrefPolicy.localCredential,
    kind: PrefKind.setting,
  ),
];
